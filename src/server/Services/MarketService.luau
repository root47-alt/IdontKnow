--!strict
--[[
	MarketService
	=============
	Game passes (checked on join and when bought) and developer products
	(ProcessReceipt). Product grants are recorded in the save and saved before
	Roblox is told the purchase went through, so nobody can lose or duplicate
	a purchase if a server crashes.

	Rewards worth minutes of income (cash packs, daily rewards, codes, offline
	earnings) depend on the passes the player owns. They wait a moment for
	Roblox to say which ones (never more than PASS_WAIT_SECONDS), then pay with
	what it has confirmed; a pass it confirms later tops them up.

	A rewarded video ad's reward (see AdRewardService) comes through
	ProcessReceipt too, as a developer product, and is granted the same way.
]]

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Format = require(Shared:WaitForChild("Format"))
local Logic = require(Shared:WaitForChild("Logic"))
local Net = require(Shared:WaitForChild("Net"))

local Services = script.Parent
local AdRewardService = require(Services:WaitForChild("AdRewardService"))
local Analytics = require(Services:WaitForChild("Analytics"))
local DataService = require(Services:WaitForChild("DataService"))
local TycoonService = require(Services:WaitForChild("TycoonService"))

local MarketService = {}

-- A reward paid while Roblox had not yet said whether the player owns some
-- game passes that would make it bigger. Once Roblox says they do, the player
-- gets the difference (see MarketService.TopUpLater).
export type TopUpRequest = {
	Passes: { TycoonService.PassKey }, -- the passes that change the amount
	Basis: Logic.PlayerData, -- the save the amount was worked out from
	Paid: number,
	-- The amount at this income, with these passes.
	AmountFor: (income: number, owns: (TycoonService.PassKey) -> boolean) -> number,
	ToBank: boolean?, -- paid onto the plot (like offline earnings) instead of into Cash
	Label: string, -- "your daily reward"
	-- How the reward was reported to Analytics: the difference is reported the
	-- same way. (Not for ToBank: cash on the plot is reported when collected.)
	Report: { Transaction: Analytics.Transaction, Sku: string }?,
}

type TopUp = {
	Request: TopUpRequest,
	Basis: Logic.PlayerData,
	Context: Logic.Context,
	Had: { [string]: boolean }, -- passes that were on when it was paid
	Waiting: { [string]: boolean }, -- passes Roblox has not answered about yet
	Owned: { [string]: boolean }, -- passes Roblox has since said the player owns
	Paid: number,
}

local passKeyById: { [number]: TycoonService.PassKey } = {}
local productKeyById: { [number]: string } = {}
-- Purchases granted in memory but not saved yet (purchase id -> user id).
local unsavedReceipts: { [string]: number } = {}
-- Set once the first round of pass checks for a player has finished.
local passChecksDone: { [Player]: boolean } = {}
-- Passes Roblox has not answered about yet (key -> pass id). They are checked
-- again in the background until it does.
local unknownPasses: { [Player]: { [string]: number } } = {}
local topUps: { [Player]: { TopUp } } = {}
-- Purchases whose buyer was told they are on their way (so a repeat delivery
-- of the same purchase doesn't say it again), by buyer.
local toldOnTheWay: { [Player]: { [string]: boolean } } = {}
-- Passes each player has been thanked for, so a repeated purchase event is
-- thanked and announced only once.
local thanked: { [Player]: { [string]: boolean } } = {}
-- Passes each player has a purchase prompt open for (the shop says so just
-- before it opens one), and "owned" answers about them that wait for the
-- purchase event to say whether that prompt bought the pass.
local prompting: { [Player]: { [string]: boolean } } = {}
local held: { [Player]: { [string]: boolean } } = {}
-- Pass purchases being confirmed with Roblox right now. Again: the purchase
-- was reported again meanwhile, so if Roblox doesn't show it yet, it gets one
-- more look. Only one: rewards paid during a confirmation are topped up if it
-- succeeds, so a client repeating a faked report must not keep one going
-- until a real purchase comes along.
type Confirming = { Again: boolean }
local confirming: { [Player]: { [string]: Confirming } } = {}
-- Passes whose Id looked wrong (warned about once per server).
local warnedPasses: { [string]: boolean } = {}

local PASS_CHECK_DELAYS = { 1, 3, 6, 10 } -- seconds between retries when Roblox can't be reached
local PASS_RECHECK_SECONDS = { 30, 60 } -- then in the background: after 30 s, then every minute
-- The longest anything waits for the first round of pass checks.
local PASS_WAIT_SECONDS = 30

-- Passes that raise the factory's income, which sizes cash packs, daily
-- rewards, codes and offline earnings.
MarketService.IncomePasses = { "DoubleCash", "VIP", "TurboDroppers" } :: { TycoonService.PassKey }

-- Asks Roblox whether the player owns a pass, retrying when the request fails.
-- Returns nil if there was no answer; the second result is then true if
-- Roblox said the pass does not exist (a wrong Id in Config.GamePasses).
local function ownsPass(player: Player, passId: number): (boolean?, boolean)
	for attempt = 1, #PASS_CHECK_DELAYS + 1 do
		local ok, result = pcall(function()
			return MarketplaceService:UserOwnsGamePassAsync(player.UserId, passId)
		end)
		if ok then
			return result == true, false
		end
		if string.find(string.lower(tostring(result)), "does not exist", 1, true) then
			return nil, true
		end
		if player.Parent ~= Players then
			return nil, false
		end
		local delay = PASS_CHECK_DELAYS[attempt]
		if not delay then
			warn("[MarketService] Could not check pass " .. tostring(passId) .. ": " .. tostring(result))
			return nil, false
		end
		task.wait(delay)
	end
	return nil, false
end

local function warnOnce(key: string, message: string)
	if not warnedPasses[key] then
		warnedPasses[key] = true
		warn(message)
	end
end

local function topUpAmount(t: TopUp): number
	local function owns(key: TycoonService.PassKey): boolean
		return t.Had[key] == true or t.Owned[key] == true
	end
	local ctx = table.clone(t.Context)
	ctx.DoubleCash = ctx.DoubleCash or owns("DoubleCash")
	ctx.TurboDroppers = ctx.TurboDroppers or owns("TurboDroppers")
	ctx.VIP = ctx.VIP or owns("VIP")
	return t.Request.AmountFor(Logic.RewardIncome(t.Basis, ctx), owns)
end

-- Roblox has answered about these passes (key -> owns): pays the difference
-- on rewards that were waiting for them.
-- Top-ups paid in the last moment and not announced yet, by reward. Passes
-- Roblox answers about together are announced as one top-up per reward.
local unannounced: { [Player]: { [TopUp]: number } } = {}
local ANNOUNCE_DELAY = 0.5

local function announceTopUp(player: Player, t: TopUp, extra: number)
	local pending = unannounced[player]
	if not pending then
		local fresh: { [TopUp]: number } = {}
		pending = fresh
		unannounced[player] = fresh
		task.delay(ANNOUNCE_DELAY, function()
			if unannounced[player] ~= fresh then
				return
			end
			unannounced[player] = nil
			for record, amount in fresh do
				local text = string.format("+%s for %s, now that your passes are on!", Format.Money(amount), record.Request.Label)
				TycoonService.Notify(player, text, "reward")
			end
		end)
	end
	pending[t] = (pending[t] or 0) + extra
end

local function settleTopUps(player: Player, answers: { [string]: boolean })
	local list = topUps[player]
	if not list or next(answers) == nil then
		return
	end
	local data = DataService.Get(player)
	local kept: { TopUp } = {}
	local paidAny = false
	for _, t in list do
		local raised = false
		for key, owns in answers do
			if t.Waiting[key] then
				t.Waiting[key] = nil
				if owns then
					t.Owned[key] = true
					raised = true
				end
			end
		end
		if raised and data then
			local extra = math.floor(topUpAmount(t) - t.Paid)
			if extra >= 1 then
				t.Paid += extra
				if t.Request.ToBank then
					data.Bank += extra
					data.TotalEarned += extra
				else
					Logic.AddCash(data, extra)
					local report = t.Request.Report
					if report then
						Analytics.Earned(player, data, report.Transaction, report.Sku, extra)
					end
				end
				paidAny = true
				announceTopUp(player, t, extra)
			end
		end
		if next(t.Waiting) ~= nil then
			table.insert(kept, t)
		end
	end
	topUps[player] = if #kept > 0 then kept else nil
	if paidAny then
		TycoonService.Refresh(player)
	end
end

-- Settles the rewards waiting on Roblox's answer about a pass. While the
-- player has a purchase prompt open for it, "owned" may mean that very
-- purchase, which must not count for rewards paid before it: the answer waits
-- for the purchase event (see MarketService.Start). That relies on the shop
-- saying when it opens a prompt; a pass bought some other way (from the game's
-- web page, say) still counts for them, as it did before the shop said so.
local function settleAnswer(player: Player, key: string, owns: boolean)
	local open = prompting[player]
	if owns and open and open[key] then
		local waiting = held[player] or {}
		held[player] = waiting
		waiting[key] = true
		return
	end
	settleTopUps(player, { [key] = owns })
end

-- Settles "owned" answers held for these passes as owned before the prompt
-- they waited on: for a prompt Roblox never showed, or one still open when the
-- player left.
local function releaseHeld(player: Player, keys: { string })
	local waiting = held[player]
	if not waiting then
		return
	end
	local answers: { [string]: boolean } = {}
	for _, key in keys do
		if waiting[key] then
			waiting[key] = nil
			answers[key] = true
		end
	end
	settleTopUps(player, answers)
end

-- Roblox drops a purchase prompt asked for while another one is pending (a
-- second Buy tapped before the first prompt shows, say) and never reports
-- back about it. So once a prompt closes, every other prompt the shop asked
-- for until then (all but `except`) never showed: those are closed, and an
-- "owned" answer held for one means the player owned that pass before.
local function closeOtherPrompts(player: Player, except: string?)
	local open = prompting[player]
	if not open then
		return
	end
	local stale: { string } = {}
	for other in open do
		if other ~= except then
			table.insert(stale, other)
		end
	end
	for _, other in stale do
		open[other] = nil
	end
	releaseHeld(player, stale)
end

-- Records Roblox's answer about a pass. Returns false if the pass was settled
-- already (bought in game meanwhile).
local function passAnswered(player: Player, key: string, owns: boolean, late: boolean): boolean
	local unknown = unknownPasses[player]
	if not unknown or not unknown[key] then
		return false
	end
	-- Roblox's answer can lag a purchase, so while one of this pass is being
	-- confirmed "not owned" may be from before it: the confirmation decides.
	local buying = confirming[player]
	if not owns and buying and buying[key] then
		return false
	end
	unknown[key] = nil
	local passKey = key :: TycoonService.PassKey
	if owns and not TycoonService.HasPass(player, passKey) then
		TycoonService.SetPass(player, passKey, true)
		if late then
			local info = (Config.GamePasses :: any)[key] :: Config.GamePassInfo
			TycoonService.Notify(player, "Your " .. info.Name .. " pass is on!", "success")
		end
	end
	return true
end

local function checkPasses(player: Player)
	local unknown: { [string]: number } = {}
	for key, info in Config.GamePasses :: { [string]: Config.GamePassInfo } do
		if info.Id ~= 0 then
			unknown[key] = info.Id
		end
	end
	unknownPasses[player] = unknown
	local inFlight: { [string]: boolean } = {}
	local gotAnswer: { [string]: boolean } = {}
	local answered = 0
	local missing: { [string]: number } = {}
	local roundOver = false
	-- All passes at once (Roblox batches concurrent ownership checks).
	for key, passId in table.clone(unknown) do
		inFlight[key] = true
		task.spawn(function()
			local ok, err = pcall(function()
				local owns, doesNotExist = ownsPass(player, passId)
				if player.Parent ~= Players then
					return
				end
				if owns ~= nil then
					answered += 1
					gotAnswer[key] = true
					-- Rewards waiting on this pass are settled straight away, so a
					-- player who leaves soon after still has them in their save.
					if passAnswered(player, key, owns, roundOver) then
						settleAnswer(player, key, owns)
					end
				elseif doesNotExist then
					missing[key] = passId
				end
			end)
			if not ok then
				warn("[MarketService] Pass check error: " .. tostring(err))
			end
			inFlight[key] = nil
		end)
	end
	-- A check Roblox is slow to answer doesn't hold up the others for long.
	local started = os.clock()
	while next(inFlight) ~= nil and player.Parent == Players and os.clock() - started < PASS_WAIT_SECONDS do
		task.wait(0.1)
	end
	if player.Parent ~= Players then
		return
	end
	roundOver = true
	passChecksDone[player] = true
	if next(unknown) == nil then
		return
	end
	local unreachable = false
	for key, passId in unknown do
		if gotAnswer[key] then
			continue -- answered while it was being bought: its confirmation decides
		elseif inFlight[key] or (not missing[key] and answered == 0) then
			unreachable = true -- Roblox hasn't answered (yet)
		elseif missing[key] then
			warnOnce(key, string.format("[MarketService] Game pass %s (id %d) does not exist. Check its Id in Config.GamePasses.", key, passId))
		else
			-- Roblox answered about the other passes (it checks them together),
			-- so this Id is probably wrong.
			warnOnce(
				key,
				string.format(
					"[MarketService] Game pass %s (id %d) could not be checked while the others could. Is its Id in Config.GamePasses right?",
					key,
					passId
				)
			)
		end
	end
	if unreachable then
		TycoonService.Notify(player, "Roblox is slow right now: game passes you own will turn on as soon as it answers.", "info")
	end
	-- Keep checking for as long as the player stays, so passes they paid for
	-- still turn on this session (and rewards paid meanwhile are topped up).
	-- Each pass is asked about on its own, so one that Roblox is slow to answer
	-- doesn't hold up the others; a pass still waiting for an answer isn't
	-- asked about again until it gets one.
	local asking: { [string]: boolean } = {}
	local round = 0
	while next(unknown) ~= nil do
		round += 1
		task.wait(PASS_RECHECK_SECONDS[math.min(round, #PASS_RECHECK_SECONDS)])
		if player.Parent ~= Players then
			return
		end
		for key, passId in table.clone(unknown) do
			if asking[key] then
				continue
			end
			asking[key] = true
			task.spawn(function()
				local ok, owns = pcall(function()
					return MarketplaceService:UserOwnsGamePassAsync(player.UserId, passId)
				end)
				asking[key] = nil
				if ok and player.Parent == Players and passAnswered(player, key, owns == true, true) then
					settleAnswer(player, key, owns == true)
				end
			end)
		end
	end
end

-- Confirms a pass purchase with Roblox before granting it, so a faked purchase
-- event cannot hand out perks. If Roblox cannot be reached the purchase event
-- is trusted, so paying players are never left waiting. Only if it can't be
-- reached at all: when it says "not owned" to any of the requests, one that
-- fails (which a busy server can cause) doesn't turn a faked report into a
-- free pass.
local function confirmPass(player: Player, passId: number): boolean
	local reached = false
	for attempt = 1, 3 do
		local ok, owns = pcall(function()
			return MarketplaceService:UserOwnsGamePassAsync(player.UserId, passId)
		end)
		if ok and owns then
			return true
		end
		reached = reached or ok
		if player.Parent ~= Players then
			return false
		end
		if attempt < 3 then
			task.wait(attempt * 2)
		end
	end
	return not reached
end

-- Waits until the first check of the player's game passes has finished: a
-- moment normally, at most PASS_WAIT_SECONDS while Roblox is having trouble.
-- onSlow runs once if that takes more than a few seconds. Returns false if
-- the player left first.
function MarketService.WaitForPassChecks(player: Player, onSlow: (() -> ())?): boolean
	local started = os.clock()
	local slow = onSlow
	while player.Parent == Players and not passChecksDone[player] and os.clock() - started < PASS_WAIT_SECONDS do
		if slow and os.clock() - started >= 5 then
			slow()
			slow = nil
		end
		task.wait(0.2)
	end
	return player.Parent == Players
end

-- Call after paying a reward worked out from the player's income. If Roblox
-- has not yet said whether they own some of request.Passes, or a purchase of
-- one is being confirmed, the player is paid the difference once it says they
-- do (or the purchase is confirmed).
function MarketService.TopUpLater(player: Player, request: TopUpRequest)
	local unknown = unknownPasses[player]
	local buying = confirming[player]
	if not unknown and not buying then
		return
	end
	local waiting: { [string]: boolean } = {}
	for _, key in request.Passes do
		local pending = (unknown ~= nil and unknown[key] ~= nil) or (buying ~= nil and buying[key] ~= nil)
		if pending and not TycoonService.HasPass(player, key) then
			waiting[key] = true
		end
	end
	if next(waiting) == nil then
		return
	end
	local had: { [string]: boolean } = {}
	for key in Config.GamePasses :: { [string]: Config.GamePassInfo } do
		had[key] = TycoonService.HasPass(player, key :: TycoonService.PassKey)
	end
	local record: TopUp = {
		Request = request,
		Basis = Logic.IncomeBasis(request.Basis),
		Context = table.clone(TycoonService.GetContext(player)),
		Had = had,
		Waiting = waiting,
		Owned = {},
		Paid = request.Paid,
	}
	local list = topUps[player]
	if list then
		table.insert(list, record)
	else
		topUps[player] = { record }
	end
end

-- Grants a product. Cash packs are worked out from `basis` (the factory as it
-- was when the purchase came in). `fromAd`: the reward for watching a video ad.
-- Must not yield.
local function grantProduct(
	player: Player,
	data: Logic.PlayerData,
	basis: Logic.PlayerData,
	productKey: string,
	fromAd: boolean
): string
	local product = (Config.Products :: any)[productKey] :: Config.ProductInfo
	local parts = {}
	if product.IncomeMinutes or product.Minimum then
		local amount = Logic.CashPackAmount(product, Logic.RewardIncome(basis, TycoonService.GetContext(player)))
		Logic.AddCash(data, amount)
		table.insert(parts, Format.Money(amount))
		local transaction: Analytics.Transaction = if fromAd then "AdReward" else "IAP"
		Analytics.Earned(player, data, transaction, productKey, amount)
		if product.IncomeMinutes then
			MarketService.TopUpLater(player, {
				Passes = MarketService.IncomePasses,
				Basis = basis,
				Paid = amount,
				AmountFor = function(income: number): number
					return Logic.CashPackAmount(product, income)
				end,
				Label = "your " .. product.Name,
				Report = { Transaction = transaction, Sku = productKey },
			})
		end
	end
	if product.BoostSeconds then
		data.BoostSeconds += product.BoostSeconds
		table.insert(parts, Format.Time(product.BoostSeconds) .. " of 2x cash")
	end
	return table.concat(parts, " + ")
end

local function forgetTold(player: Player, purchaseId: string)
	local told = toldOnTheWay[player]
	if told then
		told[purchaseId] = nil
	end
end

local function processReceipt(receipt: { [string]: any }): Enum.ProductPurchaseDecision
	local player = Players:GetPlayerByUserId(receipt.PlayerId)
	if not player then
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	-- Wait for the save however long it takes (a save still locked by the
	-- player's previous server can take about a minute). Roblox only calls this
	-- again on the player's next purchase or rejoin, so giving up early would
	-- leave them without what they paid for this session. If the save can't be
	-- loaded the player is kicked, which ends the wait.
	local loaded = DataService.WaitFor(player, 15 * 60)
	if not loaded or player.Parent ~= Players then
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	local data: Logic.PlayerData = loaded
	local purchaseId = tostring(receipt.PurchaseId)
	local productKey = productKeyById[receipt.ProductId]
	local product = if productKey then (Config.Products :: any)[productKey] :: Config.ProductInfo else nil
	-- The reward for watching a video ad, not a purchase.
	local fromAd = receipt.ProductPurchaseChannel == Enum.ProductPurchaseChannel.AdReward

	-- Cash packs are worth minutes of income, which depends on the player's
	-- passes: give Roblox a moment to say which ones they own (a pass it is
	-- still quiet about tops the pack up later). The factory is noted first, so
	-- the pack is worth what it was when it was bought.
	local basis = Logic.IncomeBasis(data)
	if product and product.IncomeMinutes and not Logic.HasReceipt(data, purchaseId) then
		local function tellBuyer()
			local told = toldOnTheWay[player] or {}
			toldOnTheWay[player] = told
			if not told[purchaseId] then
				told[purchaseId] = true
				local thanks = if fromAd then "Thanks for watching!" else "Thanks!"
				TycoonService.Notify(player, thanks .. " Your " .. product.Name .. " will arrive in a few seconds.", "info")
			end
		end
		if not MarketService.WaitForPassChecks(player, tellBuyer) or DataService.Get(player) ~= data then
			return Enum.ProductPurchaseDecision.NotProcessedYet
		end
	end

	-- No waiting from here on, so the same purchase can't be granted twice.
	if Logic.HasReceipt(data, purchaseId) then
		-- Already granted. Only confirm once that grant is safely saved.
		if unsavedReceipts[purchaseId] then
			if DataService.IsPersistent(player) and not DataService.SaveNow(player) then
				return Enum.ProductPurchaseDecision.NotProcessedYet
			end
			unsavedReceipts[purchaseId] = nil
		end
		forgetTold(player, purchaseId)
		return Enum.ProductPurchaseDecision.PurchaseGranted
	end

	if not productKey or not product then
		warn("[MarketService] Unknown product id " .. tostring(receipt.ProductId) .. " - add it to Config.Products")
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	local what = grantProduct(player, data, basis, productKey, fromAd)
	Logic.RecordReceipt(data, purchaseId)
	if fromAd then
		-- Before the save, so the wait is saved with the reward.
		AdRewardService.ReceiptGranted(player)
	elseif type(receipt.CurrencySpent) == "number" then
		data.Stats.RobuxSpent += receipt.CurrencySpent
	end
	unsavedReceipts[purchaseId] = player.UserId
	TycoonService.Refresh(player)

	if DataService.IsPersistent(player) and not DataService.SaveNow(player) then
		-- The grant stays in memory (so a retry here won't double it) but we
		-- only confirm the purchase after it has been saved.
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	unsavedReceipts[purchaseId] = nil
	forgetTold(player, purchaseId)

	if fromAd then
		TycoonService.Notify(player, "Thanks for watching! You got " .. what .. "!", "reward")
	else
		TycoonService.Notify(player, "Thank you! You got " .. what .. "!", "reward")
		TycoonService.Announce(string.format("%s %s bought %s!", product.Icon, player.DisplayName, product.Name))
	end
	return Enum.ProductPurchaseDecision.PurchaseGranted
end

function MarketService.Start()
	for key, info in Config.GamePasses :: { [string]: Config.GamePassInfo } do
		if info.Id ~= 0 then
			passKeyById[info.Id] = key :: TycoonService.PassKey
		end
	end
	for key, info in Config.Products :: { [string]: Config.ProductInfo } do
		if info.Id ~= 0 then
			productKeyById[info.Id] = key
		end
	end

	MarketplaceService.ProcessReceipt = processReceipt

	-- The shop says so just before it prompts a pass purchase.
	Net.Event("PromptingPass").OnServerEvent:Connect(function(player: Player, key: unknown)
		if type(key) ~= "string" or (Config.GamePasses :: any)[key] == nil then
			return
		end
		local open = prompting[player] or {}
		prompting[player] = open
		open[key] = true
	end)

	-- A developer product's prompt (a cash pack) drops pass prompts asked for
	-- while it is pending in the same way.
	MarketplaceService.PromptProductPurchaseFinished:Connect(function(userId: number)
		local player = Players:GetPlayerByUserId(userId)
		if player then
			closeOtherPrompts(player, nil)
		end
	end)

	MarketplaceService.PromptGamePassPurchaseFinished:Connect(function(player: Player, passId: number, purchased: boolean)
		local key = passKeyById[passId]
		if not key then
			return
		end
		local open = prompting[player]
		if open and open[key] then
			-- (Not for a repeated event about a prompt that has already closed.)
			closeOtherPrompts(player, key)
			open[key] = nil
		end
		local waiting = held[player]
		local wasHeld = waiting ~= nil and waiting[key] == true
		if waiting then
			waiting[key] = nil
		end
		if not purchased then
			if wasHeld then
				-- Roblox said they own it, and this prompt didn't buy it: they
				-- owned it before, so rewards paid earlier are topped up for it.
				settleTopUps(player, { [key] = true })
			end
			return
		end
		-- The same purchase reported again while it is being confirmed: the
		-- first report finishes the job (rewards paid since are topped up
		-- then), and looks once more if Roblox doesn't show the purchase yet.
		local busy = confirming[player]
		local running = busy and busy[key]
		if running then
			running.Again = true
			return
		end
		-- Bought now, so rewards paid earlier were right without it. Settled
		-- before asking Roblox, so a background pass check that sees the new
		-- pass first can't count it for those rewards either.
		local unknown = unknownPasses[player]
		if wasHeld or (unknown and unknown[key]) then
			settleTopUps(player, { [key] = false })
		end
		if not TycoonService.HasPass(player, key) then
			local buying = confirming[player] or {}
			confirming[player] = buying
			local run: Confirming = { Again = false }
			buying[key] = run
			local confirmed = confirmPass(player, passId)
			if not confirmed and run.Again and player.Parent == Players then
				confirmed = confirmPass(player, passId)
			end
			buying[key] = nil
			if next(buying) == nil and confirming[player] == buying then
				confirming[player] = nil
			end
			if not confirmed then
				warn("[MarketService] Could not confirm pass " .. key .. " for " .. player.Name)
				if player.Parent ~= Players then
					return
				end
				-- Roblox says the player doesn't own the pass, and that settles
				-- it: rewards paid while it was being confirmed stay as they
				-- were paid. A purchase reported after this is confirmed afresh,
				-- without topping them up: they may be from before it (if this
				-- report was faked, say).
				if unknown and unknown[key] then
					unknown[key] = nil
				end
				settleTopUps(player, { [key] = false })
				TycoonService.Notify(player, "We could not confirm that purchase yet. If it is not active, please rejoin!", "error")
				return
			end
			if player.Parent ~= Players then
				return
			end
			if not TycoonService.HasPass(player, key) then
				TycoonService.SetPass(player, key, true)
			end
		end
		if unknown and unknown[key] then
			unknown[key] = nil
		end
		-- Rewards paid while the purchase was being confirmed came after it, so
		-- they are topped up for it.
		settleTopUps(player, { [key] = true })
		local done = thanked[player] or {}
		thanked[player] = done
		if done[key] then
			return
		end
		done[key] = true
		local info = (Config.GamePasses :: any)[key] :: Config.GamePassInfo
		TycoonService.Notify(player, "Thank you! " .. info.Name .. " is now active!", "reward")
		TycoonService.Announce(string.format("%s %s bought %s!", info.Icon, player.DisplayName, info.Name))
	end)

	Players.PlayerAdded:Connect(function(player)
		checkPasses(player)
	end)
	for _, player in Players:GetPlayers() do
		task.spawn(checkPasses, player)
	end
	-- A prompt still open when the player leaves never reports back. An "owned"
	-- answer held for it counts as owned before, so a player who owned the pass
	-- all along keeps the top-up (paid into the leave-save). If that prompt
	-- bought the pass, rewards from before it are over-paid instead; that takes
	-- a purchase while Roblox can't check passes and leaving before closing the
	-- purchase message, and costs only in-game cash.
	local function releaseAllHeld(player: Player)
		local waiting = held[player]
		if waiting then
			local keys: { string } = {}
			for key in waiting do
				table.insert(keys, key)
			end
			releaseHeld(player, keys)
		end
		held[player] = nil
		prompting[player] = nil
		confirming[player] = nil
	end
	DataService.OnReleasing(function(player)
		releaseAllHeld(player)
	end)
	Players.PlayerRemoving:Connect(function(player)
		-- Normally done just before the leave-save (above), unless this runs first.
		releaseAllHeld(player)
		passChecksDone[player] = nil
		unknownPasses[player] = nil
		topUps[player] = nil
		thanked[player] = nil
		toldOnTheWay[player] = nil
		unannounced[player] = nil
		-- Anything unsaved is written by the leave-save; if that fails, Roblox
		-- simply offers the receipt again next time.
		for purchaseId, userId in unsavedReceipts do
			if userId == player.UserId then
				unsavedReceipts[purchaseId] = nil
			end
		end
	end)
end

return MarketService
