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
	what it has confirmed; a pass it confirms later tops them up. What is still
	owed is kept in the save, so it is paid on the next visit if the player
	leaves first.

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
	Label: string,
	ToBank: boolean,
	Report: { Transaction: Analytics.Transaction, Sku: string }?,
	Keys: { string }, -- the passes it was waiting for when it was paid
	-- What the reward is worth for each set of Keys the player turns out to
	-- own (worked out when it was paid, from the factory as it was then):
	-- bit i - 1 of the entry number stands for Keys[i].
	Amounts: { number },
	Waiting: { [string]: boolean }, -- passes Roblox has not answered about yet
	Owned: { [string]: boolean }, -- passes Roblox has since said the player owns
	Paid: number,
}

-- A pass purchase the player's client reported that Roblox has not confirmed.
type Reported = {
	-- Switched on on trust, because Roblox could not be reached at all. It is
	-- switched off again if Roblox then says the player doesn't own it.
	Provisional: boolean,
	Since: number, -- os.clock() of the report
	Until: number, -- Roblox is asked about the pass until then (os.clock())
	RefusedAt: number?, -- os.clock() when Roblox last said "not owned"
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
-- Players whose owed top-ups have been read back from their save. Until
-- then the save's list is the only record of them, so nothing may write it.
local restored: { [Player]: boolean } = {}
-- Reads them back, the first time anything touches the player's top-ups
-- (defined further down).
local restoreOnce: (player: Player) -> ()
-- Purchases whose buyer was told they are on their way (so a repeat delivery
-- of the same purchase doesn't say it again), by buyer.
local toldOnTheWay: { [Player]: { [string]: boolean } } = {}
-- Passes each player has been thanked for ("thanked"), and those announced
-- to the server too ("announced"), so each happens only once.
local thanked: { [Player]: { [string]: string } } = {}
-- Reported pass purchases Roblox has not confirmed yet (see Reported).
local reported: { [Player]: { [string]: Reported } } = {}
-- Players whose passes are being checked again in the background.
local watching: { [Player]: boolean } = {}
-- Players a refused purchase report has been warned about (once each: a
-- cheat can send as many faked reports as it likes).
local warnedRefused: { [Player]: boolean } = {}
-- Passes each player has a purchase prompt open for (the shop says so just
-- before it opens one), and "owned" answers about them that wait for the
-- purchase event to say whether that prompt bought the pass.
local prompting: { [Player]: { [string]: boolean } } = {}
local held: { [Player]: { [string]: boolean } } = {}
-- Pass purchases being confirmed with Roblox right now. Again: the purchase
-- was reported again meanwhile, so if Roblox doesn't show it yet, it gets one
-- more look. Only one, and only for the first report: a client repeating a
-- faked report must not keep Roblox busy.
type Confirming = { Again: boolean }
local confirming: { [Player]: { [string]: Confirming } } = {}
-- Passes whose Id looked wrong (warned about once per server).
local warnedPasses: { [string]: boolean } = {}

local PASS_CHECK_DELAYS = { 1, 3, 6, 10 } -- seconds between retries when Roblox can't be reached
-- Seconds to wait before saving a purchase again when the save fails.
local RECEIPT_SAVE_DELAYS = { 2, 4, 8 }
local PASS_RECHECK_SECONDS = { 30, 60 } -- then in the background: after 30 s, then every minute
-- The longest anything waits for the first round of pass checks.
local PASS_WAIT_SECONDS = 30
-- After Roblox says "not owned" about a reported purchase, further reports of
-- that pass from that player are ignored for this long (a faked report costs
-- three requests to Roblox each time it is looked into).
local REPORT_COOLDOWN = 60
-- Roblox's answer can lag a real purchase, so a reported purchase it doesn't
-- show yet is asked about again: soon (after these waits), then with the
-- background checks for this long.
local REFUSED_LOOK_DELAYS = { 10, 20 }
local REPORT_WATCH_SECONDS = 10 * 60
-- How often Roblox is asked again about the passes a player doesn't own: a
-- pass bought on the game's web page or in another game's shop window turns
-- on without rejoining. (Five passes for each player, far inside Roblox's
-- limits.)
local OUTSIDE_PURCHASE_SECONDS = 3 * 60
-- A pass switched on on trust is not switched off by a "not owned" answer
-- that comes sooner than this after the report (it may be from before it).
local PROVISIONAL_GRACE = 15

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

local function isFinite(v: number): boolean
	return v == v and v ~= math.huge and v ~= -math.huge
end

-- What the reward is worth with the passes Roblox has said the player owns
-- (and those in `also`).
local function topUpAmount(t: TopUp, also: { [string]: boolean }?): number
	local entry = 0
	for i, key in t.Keys do
		if t.Owned[key] or (also and also[key]) then
			entry += 2 ^ (i - 1)
		end
	end
	return if entry > 0 then t.Amounts[entry] or t.Paid else t.Paid
end

-- Writes what is still owed into the player's save (see Logic.PendingTopUp),
-- so it survives the player leaving, or the server stopping, before Roblox
-- answers. Called whenever the list changes.
local function saveTopUps(player: Player)
	local data = DataService.Get(player)
	if not data then
		return
	end
	local saved: { Logic.PendingTopUp } = {}
	for _, t in topUps[player] or {} do
		local keys: { string } = {}
		for _, key in t.Keys do
			if t.Waiting[key] then
				table.insert(keys, key)
			end
		end
		local amounts: { number } = {}
		local sound = #keys > 0 and isFinite(t.Paid)
		for entry = 1, 2 ^ #keys - 1 do
			local also: { [string]: boolean } = {}
			for i, key in keys do
				if bit32.btest(entry, 2 ^ (i - 1)) then
					also[key] = true
				end
			end
			local amount = topUpAmount(t, also)
			sound = sound and isFinite(amount)
			amounts[entry] = amount
		end
		-- (A data store can't hold an infinite number.)
		if sound then
			local report = t.Report
			table.insert(saved, {
				Passes = keys,
				Amounts = amounts,
				Paid = t.Paid,
				Label = t.Label,
				ToBank = t.ToBank,
				Transaction = if report then report.Transaction else nil,
				Sku = if report then report.Sku else nil,
			})
		end
	end
	while #saved > Logic.MAX_PENDING_TOPUPS do
		table.remove(saved, 1)
	end
	data.PendingTopUps = saved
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
				local text =
					string.format("+%s for %s, now that your passes are on!", Format.Money(amount), record.Label)
				TycoonService.Notify(player, text, "reward")
			end
		end)
	end
	pending[t] = (pending[t] or 0) + extra
end

local function settleTopUps(player: Player, answers: { [string]: boolean })
	restoreOnce(player)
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
				if t.ToBank then
					data.Bank += extra
					data.TotalEarned += extra
				else
					Logic.AddCash(data, extra)
					local report = t.Report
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
	saveTopUps(player)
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

-- Thanks the player for buying a pass. The whole server is told only once
-- Roblox has confirmed the purchase (a report from the client can be faked).
local function thankFor(player: Player, key: string, confirmed: boolean)
	local done = thanked[player] or {}
	thanked[player] = done
	local info = (Config.GamePasses :: any)[key] :: Config.GamePassInfo
	if not done[key] then
		done[key] = "thanked"
		TycoonService.Notify(player, "Thank you! " .. info.Name .. " is now active!", "reward")
	end
	if confirmed and done[key] ~= "announced" then
		done[key] = "announced"
		TycoonService.Announce(string.format("%s %s bought %s!", info.Icon, player.DisplayName, info.Name))
	end
end

local function warnRefused(player: Player, key: string)
	if not warnedRefused[player] then
		warnedRefused[player] = true
		warn("[MarketService] Could not confirm pass " .. key .. " for " .. player.Name)
	end
end

local function isProvisional(player: Player, key: string): boolean
	local purchases = reported[player]
	local purchase = purchases and purchases[key]
	return purchase ~= nil and purchase.Provisional
end

-- Has Roblox yet to answer about this pass? A pass switched on on trust
-- counts. One Roblox said "not owned" about does not, though Roblox is still
-- asked about it for a while after a purchase report: its answer settled the
-- pass for rewards, so a faked report can't keep them waiting for a real
-- purchase later on.
local function isUnanswered(player: Player, key: string): boolean
	local unknown = unknownPasses[player]
	if not unknown or not unknown[key] then
		return false
	end
	local purchases = reported[player]
	local purchase = purchases and purchases[key]
	return purchase == nil or purchase.Provisional
end

-- Records Roblox's answer about a pass. Returns false if the pass was settled
-- already (bought in game meanwhile), or if the answer doesn't settle it yet.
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
	local passKey = key :: TycoonService.PassKey
	local info = (Config.GamePasses :: any)[key] :: Config.GamePassInfo
	local purchases = reported[player]
	local purchase = purchases and purchases[key]
	if purchase and not owns then
		local now = os.clock()
		if purchase.Provisional then
			if now - purchase.Since < PROVISIONAL_GRACE then
				return false
			end
			-- The pass was switched on on trust while Roblox could not be
			-- reached, and now Roblox says the player doesn't own it. Off it
			-- goes, and rewards that waited for it stay as they were paid.
			-- Roblox is still asked for a while, in case its answer is only
			-- late.
			purchase.Provisional = false
			purchase.RefusedAt = now
			purchase.Until = now + REPORT_WATCH_SECONDS
			local done = thanked[player]
			if done then
				done[key] = nil
			end
			TycoonService.SetPass(player, passKey, false)
			warnRefused(player, key)
			TycoonService.Notify(
				player,
				"Roblox says you don't own "
					.. info.Name
					.. " yet, so it is off for now. If you bought it, it should turn on by itself in a few minutes. If it doesn't, please rejoin.",
				"error"
			)
			return false
		end
		if now < purchase.Until then
			return false -- keep asking: the answer may be late
		end
	end
	if purchases then
		purchases[key] = nil
	end
	unknown[key] = nil
	if owns then
		local had = TycoonService.HasPass(player, passKey)
		if not had then
			TycoonService.SetPass(player, passKey, true)
		end
		if purchase then
			-- The purchase the player reported, confirmed at last.
			thankFor(player, key, true)
		elseif late and not had then
			TycoonService.Notify(player, "Your " .. info.Name .. " pass is on!", "success")
		end
	end
	return true
end

-- Keeps asking Roblox about the passes it has not answered about for as long
-- as the player stays, so passes they paid for still turn on this session
-- (and rewards paid meanwhile are topped up). Each pass is asked about on its
-- own, so one that Roblox is slow to answer doesn't hold up the others; a
-- pass still waiting for an answer isn't asked about again until it gets one.
local function watchPasses(player: Player)
	local unknown = unknownPasses[player]
	if watching[player] or not unknown then
		return
	end
	watching[player] = true
	local asking: { [string]: boolean } = {}
	local round = 0
	while next(unknown) ~= nil do
		round += 1
		task.wait(PASS_RECHECK_SECONDS[math.min(round, #PASS_RECHECK_SECONDS)])
		if player.Parent ~= Players or unknownPasses[player] ~= unknown then
			return -- (PlayerRemoving tidies up)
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
	watching[player] = nil
end

-- Roblox said "not owned" about a purchase the player reported: looks again
-- soon, because its answer can lag a real purchase by a few seconds.
local function lookAgainSoon(player: Player, key: string, passId: number)
	for _, delay in REFUSED_LOOK_DELAYS do
		task.wait(delay)
		local unknown = unknownPasses[player]
		if player.Parent ~= Players or not unknown or not unknown[key] then
			return
		end
		local ok, owns = pcall(function()
			return MarketplaceService:UserOwnsGamePassAsync(player.UserId, passId)
		end)
		if ok and owns and player.Parent == Players and passAnswered(player, key, true, true) then
			settleAnswer(player, key, true)
			return
		end
	end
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
			warnOnce(
				key,
				string.format(
					"[MarketService] Game pass %s (id %d) does not exist. Check its Id in Config.GamePasses.",
					key,
					passId
				)
			)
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
		TycoonService.Notify(
			player,
			"Roblox is slow right now: game passes you own will turn on as soon as it answers.",
			"info"
		)
	end
	watchPasses(player)
end

-- Looks again at the passes Roblox said this player doesn't own (see
-- OUTSIDE_PURCHASE_SECONDS). Passes that are being bought, confirmed or
-- still waiting for their first answer have their own checks.
local function recheckUnowned(player: Player)
	if not passChecksDone[player] then
		return
	end
	for key, info in Config.GamePasses :: { [string]: Config.GamePassInfo } do
		local passKey = key :: TycoonService.PassKey
		local unknown = unknownPasses[player]
		local purchases = reported[player]
		local buying, open = confirming[player], prompting[player]
		if
			info.Id == 0
			or TycoonService.HasPass(player, passKey)
			or (unknown and unknown[key])
			or (purchases and purchases[key])
			or (buying and buying[key])
			or (open and open[key])
		then
			continue
		end
		task.spawn(function()
			local ok, owns = pcall(function()
				return MarketplaceService:UserOwnsGamePassAsync(player.UserId, info.Id)
			end)
			if not ok or owns ~= true or player.Parent ~= Players or not passChecksDone[player] then
				return
			end
			-- (A purchase in the game's own shop may have started meanwhile:
			-- its confirmation thanks the player.)
			local nowBuying, nowReported = confirming[player], reported[player]
			if
				TycoonService.HasPass(player, passKey)
				or (nowBuying and nowBuying[key])
				or (nowReported and nowReported[key])
			then
				return
			end
			TycoonService.SetPass(player, passKey, true)
			TycoonService.Notify(player, "Your " .. info.Name .. " pass is on!", "success")
		end)
	end
end

-- Asks Roblox whether a pass purchase the client reported is real, so a
-- faked purchase event cannot hand out perks. "unreachable" only if Roblox
-- can't be reached at all: when it says "not owned" to any of the requests,
-- one that fails (which a busy server can cause) doesn't count.
local function confirmPass(player: Player, passId: number): "owned" | "refused" | "unreachable" | "left"
	local reached = false
	for attempt = 1, 3 do
		local ok, owns = pcall(function()
			return MarketplaceService:UserOwnsGamePassAsync(player.UserId, passId)
		end)
		if ok and owns then
			return "owned"
		end
		reached = reached or ok
		if player.Parent ~= Players then
			return "left"
		end
		if attempt < 3 then
			task.wait(attempt * 2)
		end
	end
	return if reached then "refused" else "unreachable"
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

-- Whether Roblox has said if the player owns this pass. False while it is
-- quiet about it, so nothing is offered to someone who may already own it.
function MarketService.PassKnown(player: Player, key: string): boolean
	local unknown = unknownPasses[player]
	return unknown ~= nil and unknown[key] == nil
end

-- Call after paying a reward worked out from the player's income. If Roblox
-- has not yet said whether they own some of request.Passes, or a purchase of
-- one is being confirmed, the player is paid the difference once it says they
-- do (or the purchase is confirmed).
function MarketService.TopUpLater(player: Player, request: TopUpRequest)
	-- A reward can be paid while the save's load callbacks are still running
	-- (a late daily order, offline earnings), before this service's own has.
	-- What the last visit left owed is read back first: recording this reward
	-- would otherwise write the save's list without it.
	restoreOnce(player)
	local unknown = unknownPasses[player]
	local buying = confirming[player]
	if not unknown and not buying then
		return
	end
	local function confirmed(key: TycoonService.PassKey): boolean
		return MarketService.HasConfirmedPass(player, key)
	end
	local waiting: { [string]: boolean } = {}
	local keys: { string } = {}
	for _, key in request.Passes do
		local pending = isUnanswered(player, key) or (buying ~= nil and buying[key] ~= nil)
		if pending and not confirmed(key) and not waiting[key] then
			waiting[key] = true
			table.insert(keys, key)
		end
	end
	if #keys == 0 then
		return
	end
	-- What the reward is worth for each set of those passes, worked out now,
	-- from the factory and the bonuses as they are now.
	local basis = Logic.IncomeBasis(request.Basis)
	local base = MarketService.RewardContext(player)
	local amounts: { number } = {}
	for entry = 1, 2 ^ #keys - 1 do
		local also: { [string]: boolean } = {}
		for i, key in keys do
			if bit32.btest(entry, 2 ^ (i - 1)) then
				also[key] = true
			end
		end
		local function owns(key: TycoonService.PassKey): boolean
			return also[key] == true or confirmed(key)
		end
		local ctx = table.clone(base)
		ctx.DoubleCash = owns("DoubleCash")
		ctx.TurboDroppers = owns("TurboDroppers")
		ctx.VIP = owns("VIP")
		amounts[entry] = request.AmountFor(Logic.RewardIncome(basis, ctx), owns)
	end
	local record: TopUp = {
		Label = request.Label,
		ToBank = request.ToBank == true,
		Report = request.Report,
		Keys = keys,
		Amounts = amounts,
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
	saveTopUps(player)
end

-- Does the player own this pass, as far as Roblox has confirmed? (Unlike
-- TycoonService.HasPass, a pass switched on on trust doesn't count.)
function MarketService.HasConfirmedPass(player: Player, key: TycoonService.PassKey): boolean
	return TycoonService.HasPass(player, key) and not isProvisional(player, key)
end

-- The player's bonuses for sizing a reward: as TycoonService.GetContext, but
-- without passes switched on on trust (the reward is topped up if Roblox
-- confirms them: see MarketService.TopUpLater).
function MarketService.RewardContext(player: Player): Logic.Context
	local ctx = table.clone(TycoonService.GetContext(player))
	ctx.DoubleCash = ctx.DoubleCash and not isProvisional(player, "DoubleCash")
	ctx.TurboDroppers = ctx.TurboDroppers and not isProvisional(player, "TurboDroppers")
	ctx.VIP = ctx.VIP and not isProvisional(player, "VIP")
	return ctx
end

-- Is Roblox still to say whether the player owns any of these passes?
function MarketService.AwaitingPasses(player: Player, passes: { TycoonService.PassKey }): boolean
	for _, key in passes do
		if isUnanswered(player, key) and not MarketService.HasConfirmedPass(player, key) then
			return true
		end
	end
	return false
end

-- Top-ups a previous visit left owed in the save: pays those whose passes
-- Roblox has answered about by now, and waits for the rest.
local function restoreTopUps(player: Player, data: Logic.PlayerData)
	if #data.PendingTopUps == 0 then
		return
	end
	local list: { TopUp } = topUps[player] or {}
	topUps[player] = list
	local answers: { [string]: boolean } = {}
	for _, saved in data.PendingTopUps do
		local waiting: { [string]: boolean } = {}
		for _, key in saved.Passes do
			waiting[key] = true
			if not isUnanswered(player, key) then
				answers[key] = TycoonService.HasPass(player, key :: TycoonService.PassKey)
			end
		end
		local transaction, sku = saved.Transaction, saved.Sku
		local record: TopUp = {
			Label = saved.Label,
			ToBank = saved.ToBank,
			Report = if transaction and sku
				then { Transaction = transaction :: Analytics.Transaction, Sku = sku }
				else nil,
			Keys = table.clone(saved.Passes),
			Amounts = table.clone(saved.Amounts),
			Waiting = waiting,
			Owned = {},
			Paid = saved.Paid,
		}
		table.insert(list, record)
	end
	if next(answers) ~= nil then
		settleTopUps(player, answers)
	else
		saveTopUps(player)
	end
end

-- The pass checks start the moment the player joins, or when their save is
-- first used if that comes first (handlers run in no set order, and a load
-- need not wait): whichever it is, once for each player.
local function startPassChecks(player: Player)
	if not unknownPasses[player] and player.Parent == Players then
		checkPasses(player)
	end
end

-- The checks must have started before the owed top-ups are read back: a
-- pass nobody has asked Roblox about would count as "not owned", and
-- everything owed for it would be dropped.
function restoreOnce(player: Player)
	if restored[player] then
		return
	end
	local data = DataService.Get(player)
	if not data then
		return
	end
	restored[player] = true
	-- (checkPasses notes which passes are unanswered before it first waits.)
	task.spawn(startPassChecks, player)
	restoreTopUps(player, data)
end

-- Grants a product. Cash packs are worked out from `basis` (the
-- Logic.ReturnBasis when the purchase came in: the better of the player's
-- factory then and the one from before their last rebirth). `fromAd`: the
-- reward for watching a video ad.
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
	if product.IncomeMinutes then
		local rebirths = basis.Rebirths
		local amount =
			Logic.CashPackAmount(product, Logic.RewardIncome(basis, MarketService.RewardContext(player)), rebirths)
		Logic.AddCash(data, amount)
		table.insert(parts, Format.Money(amount))
		local transaction: Analytics.Transaction = if fromAd then "AdReward" else "IAP"
		Analytics.Earned(player, data, transaction, productKey, amount)
		MarketService.TopUpLater(player, {
			Passes = MarketService.IncomePasses,
			Basis = basis,
			Paid = amount,
			AmountFor = function(income: number): number
				return Logic.CashPackAmount(product, income, rebirths)
			end,
			Label = "your " .. product.Name,
			Report = { Transaction = transaction, Sku = productKey },
		})
	end
	if product.BoostSeconds then
		data.BoostSeconds += product.BoostSeconds
		table.insert(parts, Format.Time(product.BoostSeconds) .. " of 2x cash")
	end
	if product.OneTime then
		-- The Starter Pack: its cash and boost are given each time it is paid
		-- for, the Founder tag once (TycoonService.Refresh shows it).
		if not data.StarterPack then
			table.insert(parts, "the Founder name tag")
		end
		data.StarterPack = true
	end
	return table.concat(parts, " + ")
end

local function forgetTold(player: Player, purchaseId: string)
	local told = toldOnTheWay[player]
	if told then
		told[purchaseId] = nil
	end
end

-- Saves a purchase that has just been granted, trying a few times: Roblox
-- only offers a receipt again on the player's next purchase or visit, so one
-- failed save would otherwise leave the sale unresolved for the whole
-- session. Returns true once it is saved.
local function saveReceipt(player: Player, data: Logic.PlayerData): boolean
	if not DataService.IsPersistent(player) then
		return true
	end
	for attempt = 1, #RECEIPT_SAVE_DELAYS + 1 do
		if DataService.SaveNow(player) then
			return true
		end
		local delay = RECEIPT_SAVE_DELAYS[attempt]
		if not delay or player.Parent ~= Players or DataService.Get(player) ~= data then
			return false
		end
		task.wait(delay)
		-- (A player who left meanwhile is saved by the leave-save.)
		if player.Parent ~= Players or DataService.Get(player) ~= data then
			return false
		end
	end
	return false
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
	local basis = Logic.ReturnBasis(data)
	if product and product.IncomeMinutes and not Logic.HasReceipt(data, purchaseId) then
		local function tellBuyer()
			local told = toldOnTheWay[player] or {}
			toldOnTheWay[player] = told
			if not told[purchaseId] then
				told[purchaseId] = true
				local thanks = if fromAd then "Thanks for watching!" else "Thanks!"
				TycoonService.Notify(
					player,
					thanks .. " Your " .. product.Name .. " will arrive in a few seconds.",
					"info"
				)
			end
		end
		if not MarketService.WaitForPassChecks(player, tellBuyer) or DataService.Get(player) ~= data then
			return Enum.ProductPurchaseDecision.NotProcessedYet
		end
	end

	-- No waiting from here on, so the same purchase can't be granted twice.
	if Logic.HasReceipt(data, purchaseId) then
		-- Already granted. Only confirm once that grant is safely saved. (A
		-- session carried over from a leave-save that could not be written
		-- may hold purchases this table has forgotten: save it first.)
		if unsavedReceipts[purchaseId] or DataService.IsCarriedOver(player) then
			if not saveReceipt(player, data) then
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
	-- Thanked now, once, when the purchase is granted (a later delivery of
	-- the same receipt finds it granted already).
	forgetTold(player, purchaseId)
	if fromAd then
		TycoonService.Notify(player, "Thanks for watching! You got " .. what .. "!", "reward")
	else
		TycoonService.Notify(player, "Thank you! You got " .. what .. "!", "reward")
		TycoonService.Announce(string.format("%s %s bought %s!", product.Icon, player.DisplayName, product.Name))
	end

	-- The grant stays in memory whatever happens (so a retry here won't double
	-- it), but the purchase is only confirmed after it has been saved.
	if not saveReceipt(player, data) then
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	unsavedReceipts[purchaseId] = nil
	return Enum.ProductPurchaseDecision.PurchaseGranted
end

function MarketService.Start()
	TycoonService.RewardContext = MarketService.RewardContext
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

	-- A rebirth resets the cash, and empties the plot, that rewards still
	-- waiting for a top-up were paid into: the top-ups go with them.
	TycoonService.OnBeforeRebirth(function(player: Player, _data: Logic.PlayerData)
		if topUps[player] then
			topUps[player] = nil
			saveTopUps(player)
		end
	end)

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

	MarketplaceService.PromptGamePassPurchaseFinished:Connect(
		function(player: Player, passId: number, purchased: boolean)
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
			local purchases = reported[player] or {}
			reported[player] = purchases
			local earlier = purchases[key]
			if earlier then
				local refusedAt = earlier.RefusedAt
				local ignored = earlier.Provisional -- on already, on trust: Roblox's answer decides the rest
				if not ignored and refusedAt and os.clock() - refusedAt < REPORT_COOLDOWN then
					-- Roblox has just said the player doesn't own this pass. It is
					-- being asked again in the background anyway, so a real purchase
					-- still turns on; a faked report repeated over and over must not
					-- cost a round of requests each time.
					earlier.Until = os.clock() + REPORT_WATCH_SECONDS
					ignored = true
				end
				if ignored then
					if wasHeld then
						settleTopUps(player, { [key] = false })
					end
					return
				end
			end
			-- Bought now, so rewards paid earlier were right without it. Settled
			-- before asking Roblox, so a background pass check that sees the new
			-- pass first can't count it for those rewards either.
			local unknown = unknownPasses[player]
			-- (`earlier`: a pass that was switched on on trust and off again may
			-- still have rewards waiting for it.)
			if wasHeld or earlier or isUnanswered(player, key) then
				settleTopUps(player, { [key] = false })
			end
			if not TycoonService.HasPass(player, key) then
				local buying = confirming[player] or {}
				confirming[player] = buying
				local run: Confirming = { Again = false }
				buying[key] = run
				local result = confirmPass(player, passId)
				if result ~= "owned" and result ~= "left" and run.Again and not earlier then
					result = confirmPass(player, passId)
				end
				buying[key] = nil
				if next(buying) == nil and confirming[player] == buying then
					confirming[player] = nil
				end
				if result == "left" or player.Parent ~= Players then
					return
				end
				if result ~= "owned" then
					-- Roblox is asked about the pass again in the background until
					-- it settles the matter.
					local now = os.clock()
					local trusted = result == "unreachable"
					purchases[key] = {
						Provisional = trusted,
						Since = now,
						Until = now + REPORT_WATCH_SECONDS,
						RefusedAt = if trusted then nil else now,
					}
					if not unknown then
						unknown = {}
						unknownPasses[player] = unknown
					end
					unknown[key] = passId
					task.spawn(watchPasses, player)
					if trusted then
						-- Roblox can't be reached, so the report is trusted for now:
						-- paying players are never left waiting. The pass is on, but
						-- nobody else is told until Roblox confirms it, and it is
						-- switched off again if Roblox says the player doesn't own it.
						-- Rewards paid since the report wait for Roblox's answer too.
						TycoonService.SetPass(player, key, true)
						thankFor(player, key, false)
						return
					end
					-- Roblox says the player doesn't own the pass, and that settles
					-- it for rewards: those paid while it was being confirmed stay
					-- as they were paid (they may be from before a real purchase, if
					-- this report was faked). Its answer can lag a real purchase,
					-- though, so the pass itself gets a few more looks.
					settleTopUps(player, { [key] = false })
					warnRefused(player, key)
					if not earlier then
						task.spawn(lookAgainSoon, player, key, passId)
					end
					TycoonService.Notify(
						player,
						"We could not confirm your "
							.. ((Config.GamePasses :: any)[key] :: Config.GamePassInfo).Name
							.. " purchase yet. The pass should turn on by itself in a few minutes. If it doesn't, please rejoin.",
						"error"
					)
					return
				end
				if not TycoonService.HasPass(player, key) then
					TycoonService.SetPass(player, key, true)
				end
			end
			purchases[key] = nil
			if unknown and unknown[key] then
				unknown[key] = nil
			end
			-- Rewards paid while the purchase was being confirmed came after it, so
			-- they are topped up for it.
			settleTopUps(player, { [key] = true })
			thankFor(player, key, true)
		end
	)

	-- What a previous visit left owed, unless a reward paid by an earlier
	-- load callback has had it read back already.
	DataService.OnLoaded(function(player)
		restoreOnce(player)
	end)

	task.spawn(function()
		while true do
			task.wait(OUTSIDE_PURCHASE_SECONDS)
			for _, player in Players:GetPlayers() do
				recheckUnowned(player)
			end
		end
	end)

	Players.PlayerAdded:Connect(startPassChecks)
	for _, player in Players:GetPlayers() do
		task.spawn(startPassChecks, player)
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
		-- After the other PlayerRemoving handlers (Roblox runs them in no set
		-- order): the offline earnings paid into the leave-save still need to
		-- know which passes Roblox has confirmed, which are only trusted and
		-- which it has not answered about, and what is owed is still recorded.
		task.defer(function()
			passChecksDone[player] = nil
			unknownPasses[player] = nil
			topUps[player] = nil
			restored[player] = nil
			thanked[player] = nil
			reported[player] = nil
			watching[player] = nil
			warnedRefused[player] = nil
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
	end)
end

return MarketService
