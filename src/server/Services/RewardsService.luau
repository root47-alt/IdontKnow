--!strict
--[[
	RewardsService
	==============
	Daily login streak, free gifts for playing, redeemable codes and offline
	earnings.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Format = require(Shared:WaitForChild("Format"))
local Logic = require(Shared:WaitForChild("Logic"))
local Net = require(Shared:WaitForChild("Net"))

local Services = script.Parent
-- The code list is edited by hand, and this service is needed by most of
-- the others: a slip in that file must switch off codes only, not the daily
-- rewards, gifts, orders and leaderboards with them.
local Codes: { [string]: Config.CodeReward } = {}
do
	local module = Services.Parent:WaitForChild("Codes")
	local loaded, list = pcall(require, module)
	if not loaded then
		warn(
			"[RewardsService] ServerScriptService > Server > Codes has a mistake in it, so NO codes work until it is fixed (the rest of the game is fine): "
				.. tostring(list)
				.. "  Tip: a code that starts with a digit is written with brackets and quotes, like [\"1000VISITS\"] = { ... }."
		)
	else
		local problems
		Codes, problems = Logic.CheckCodes(list)
		for _, problem in problems do
			warn("[RewardsService] Codes: " .. problem .. ". This code is switched off; the others work.")
		end
	end
end
local Analytics = require(Services:WaitForChild("Analytics"))
local DataService = require(Services:WaitForChild("DataService"))
local MarketService = require(Services:WaitForChild("MarketService"))
local TycoonService = require(Services:WaitForChild("TycoonService"))

local RewardsService = {}

-- Set by OrdersService: called when a player opens a free gift.
RewardsService.OnGiftClaimed = nil :: ((player: Player, data: Logic.PlayerData) -> ())?

-- Passes that change the offline payout: Night Shift and the income passes.
local OFFLINE_PASSES: { TycoonService.PassKey } = table.clone(MarketService.IncomePasses)
table.insert(OFFLINE_PASSES, "NightShift" :: TycoonService.PassKey)

-- The longest offline earnings wait for the group check (after the save loaded).
local GROUP_WAIT_SECONDS = 10

local lastCall: { [Player]: { [string]: number } } = {}

type PendingOffline = {
	Basis: Logic.PlayerData, -- the factory offline earnings are worked out from
	From: number, -- when they were last seen
	To: number, -- when this session's save was loaded
}
-- Offline earnings not paid yet (waiting a moment for Roblox to say which
-- passes the player owns).
local pendingOffline: { [Player]: PendingOffline } = {}

type GiftSession = {
	Started: number, -- os.clock() when the save was loaded
	Claimed: { [number]: boolean },
}
-- This session's free gifts (they start again when the player rejoins).
local gifts: { [Player]: GiftSession } = {}

local function rateLimit(player: Player, key: string, seconds: number): boolean
	local map = lastCall[player]
	if not map then
		map = {}
		lastCall[player] = map
	end
	local now = os.clock()
	if map[key] and now - map[key] < seconds then
		return false
	end
	map[key] = now
	return true
end

local function describe(reward: Logic.Reward): string
	local parts = {}
	if reward.Cash > 0 then
		table.insert(parts, Format.Money(reward.Cash))
	end
	if reward.BoostSeconds > 0 then
		table.insert(parts, Format.Time(reward.BoostSeconds) .. " of 2x cash")
	end
	return table.concat(parts, " + ")
end

-- A reward worth minutes of income was paid before Roblox said which passes
-- the player owns: pay the difference if it turns out they own income passes.
-- (MarketService forgets it if the player rebirths first: a rebirth resets
-- the cash the reward was part of.)
-- `basis`: the Logic.ReturnBasis the reward was worked out from.
-- (`transaction` and `sku`: how the reward was reported to Analytics.)
local function topUpReward(
	player: Player,
	basis: Logic.PlayerData,
	reward: Logic.Reward,
	label: string,
	transaction: Analytics.Transaction,
	sku: string
)
	local size = reward.Size
	if not size or not size.IncomeMinutes or reward.Cash <= 0 then
		return
	end
	local rebirths = reward.Rebirths
	MarketService.TopUpLater(player, {
		Passes = MarketService.IncomePasses,
		Basis = basis,
		Paid = reward.Cash,
		AmountFor = function(income: number): number
			return Logic.ReturnReward(size, income, rebirths)
		end,
		Label = label,
		Report = { Transaction = transaction, Sku = sku },
	})
end

-- The cash each daily reward and free gift is worth right now, for the
-- Daily and Gifts windows ("150,300,..."; 0 for a gift with no cash in it).
local function updateAmountAttributes(player: Player)
	local data = DataService.Get(player)
	if not data then
		return
	end
	local income = Logic.ReturnIncome(data, MarketService.RewardContext(player))
	local daily, gift = {}, {}
	for day in Config.Daily.Rewards do
		daily[day] = tostring(Logic.DailyCash(day, income, data.Rebirths))
	end
	for index in Config.Gifts do
		gift[index] = tostring(Logic.GiftCash(index, income, data.Rebirths))
	end
	player:SetAttribute("DailyCash", table.concat(daily, ","))
	player:SetAttribute("GiftCash", table.concat(gift, ","))
end

local function updateDailyAttributes(player: Player)
	local data = DataService.Get(player)
	if not data then
		return
	end
	local ready, wait, day = Logic.DailyStatus(data, os.time())
	player:SetAttribute("DailyReady", ready)
	player:SetAttribute("DailyWait", math.ceil(wait))
	player:SetAttribute("DailyDay", day)
end

local function onClaimDaily(player: Player): (boolean, string)
	if not rateLimit(player, "Daily", 1) then
		return false, "Slow down!"
	end
	local data = DataService.Get(player)
	if not data then
		return false, "Your save is still loading."
	end
	local ctx = MarketService.RewardContext(player)
	local basis = Logic.ReturnBasis(data)
	-- The day of the 7-day cycle this claim is for (the streak itself keeps
	-- counting past 7).
	local _, _, day = Logic.DailyStatus(data, os.time())
	local reward, reason = Logic.ClaimDaily(data, os.time(), Logic.RewardIncome(basis, ctx))
	updateDailyAttributes(player)
	updateAmountAttributes(player)
	if not reward then
		return false, reason or "Not ready yet."
	end
	Analytics.DailyReward(player, data, reward.Cash)
	topUpReward(player, basis, reward, "your daily reward", "TimedReward", "DailyReward")
	TycoonService.Refresh(player)
	return true, "Day " .. tostring(day) .. " reward: " .. describe(reward) .. "!"
end

-- The client counts play time on from GiftsPlayed, so it is re-sent now and
-- then rather than every second.
local function updateGiftAttributes(player: Player)
	local session = gifts[player]
	if not session then
		return
	end
	local claimed = {}
	for index in Config.Gifts do
		if session.Claimed[index] then
			table.insert(claimed, tostring(index))
		end
	end
	player:SetAttribute("GiftsPlayed", math.floor(os.clock() - session.Started))
	player:SetAttribute("GiftsClaimed", table.concat(claimed, ","))
end

-- How many free gifts the player can still open this visit (opened or not
-- yet open). All of them before their visit's gifts have started.
function RewardsService.GiftsLeft(player: Player): number
	local session = gifts[player]
	local left = 0
	for index in Config.Gifts do
		if not (session and session.Claimed[index]) then
			left += 1
		end
	end
	return left
end

local function onClaimGift(player: Player, index: unknown): (boolean, string)
	if not rateLimit(player, "Gift", 0.3) then
		return false, "Slow down!"
	end
	local data = DataService.Get(player)
	local session = gifts[player]
	if not data or not session then
		return false, "Your save is still loading."
	end
	local ctx = MarketService.RewardContext(player)
	local played = os.clock() - session.Started
	local basis = Logic.ReturnBasis(data)
	local reward, reason = Logic.ClaimGift(data, session.Claimed, index, played, Logic.RewardIncome(basis, ctx))
	updateGiftAttributes(player)
	updateAmountAttributes(player)
	if not reward then
		return false, reason or "That gift isn't open yet."
	end
	Analytics.FreeGift(player, data, index :: any, reward.Cash)
	local onGiftClaimed = RewardsService.OnGiftClaimed
	if onGiftClaimed then
		onGiftClaimed(player, data)
	end
	topUpReward(player, basis, reward, "your free gift", "TimedReward", "FreeGift")
	TycoonService.Refresh(player)
	return true, "Free gift: " .. describe(reward) .. "!"
end

local function onRedeemCode(player: Player, code: unknown): (boolean, string)
	if not rateLimit(player, "Code", 2) then
		return false, "Wait a moment before trying another code."
	end
	local data = DataService.Get(player)
	if not data then
		return false, "Your save is still loading."
	end
	local ctx = MarketService.RewardContext(player)
	local basis = Logic.ReturnBasis(data)
	local reward, reason = Logic.RedeemCode(data, code, os.time(), Logic.RewardIncome(basis, ctx), Codes)
	if not reward then
		return false, reason or "That code is not valid."
	end
	local name = Logic.NormalizeCode(code) or "?"
	Analytics.CodeRedeemed(player, data, name, reward.Cash)
	topUpReward(player, basis, reward, "your code reward", "Code", name)
	TycoonService.Refresh(player)
	return true, "Code redeemed: " .. describe(reward) .. "!"
end

-- The player's bonuses for offline earnings: the passes, the group and
-- Premium, but not the friends who are in the server now (none of them were
-- there while the player was away).
local function offlineContext(player: Player): Logic.Context
	local ctx = table.clone(MarketService.RewardContext(player))
	ctx.FriendsInServer = 0
	return ctx
end

-- The offline earnings for `pending` with these bonuses and passes. Returns
-- the amount and the number of seconds paid for.
local function offlineAmount(
	pending: PendingOffline,
	ctx: Logic.Context,
	owns: (TycoonService.PassKey) -> boolean
): (number, number)
	ctx = table.clone(ctx)
	ctx.DoubleCash = ctx.DoubleCash or owns("DoubleCash")
	ctx.TurboDroppers = ctx.TurboDroppers or owns("TurboDroppers")
	ctx.VIP = ctx.VIP or owns("VIP")
	local income = Logic.RewardIncome(pending.Basis, ctx)
	return Logic.OfflineEarnings(pending.From, pending.To, income, owns("NightShift"), pending.Basis.Rebirths)
end

-- Pays the offline earnings for the time before this session, with the passes
-- Roblox has confirmed so far (passes it confirms later top them up). Also
-- runs when the player leaves first, before their save is written: what
-- passes Roblox has not answered about would add is then noted in the save
-- (MarketService.TopUpLater), and paid on a later visit once it has.
local function payOffline(player: Player, data: Logic.PlayerData, leaving: boolean)
	local pending = pendingOffline[player]
	if not pending then
		return
	end
	pendingOffline[player] = nil
	local ctx = offlineContext(player)
	local amount, seconds = offlineAmount(pending, ctx, function(key)
		return MarketService.HasConfirmedPass(player, key)
	end)
	if amount >= 1 then
		data.Bank += amount
		data.TotalEarned += amount
	end
	if amount >= 1 and not leaving then
		TycoonService.Refresh(player)
		-- What Night Shift would have paid, for players who are sure not to own
		-- it and are past their first minutes in the game. The welcome-back
		-- pop-up says so once, with a button to the shop.
		local withNightShift: number? = nil
		if
			not TycoonService.HasPass(player, "NightShift")
			and Config.GamePasses.NightShift.Id ~= 0
			and MarketService.PassKnown(player, "NightShift")
			and data.Stats.PlayTime >= Config.Offers.MinMinutesPlayed * 60
		then
			local better = offlineAmount(pending, ctx, function(key)
				return key == "NightShift" or MarketService.HasConfirmedPass(player, key)
			end)
			if better > amount then
				withNightShift = better
			end
		end
		Net.Event("OfflineEarnings"):FireClient(player, amount, seconds, withNightShift)
	end
	if seconds > 0 then
		MarketService.TopUpLater(player, {
			Passes = OFFLINE_PASSES,
			Basis = pending.Basis,
			Paid = amount,
			-- (worked out from `ctx`, which leaves the friends bonus out, and
			-- not from the income MarketService passes in, which has it)
			-- (MarketService forgets it if the player rebirths first, emptying
			-- the plot they were paid onto.)
			AmountFor = function(_income: number, owns: (TycoonService.PassKey) -> boolean): number
				return (offlineAmount(pending, ctx, owns))
			end,
			ToBank = true,
			Label = "your offline earnings",
		})
	end
end

-- A rebirth empties the plot, so offline earnings still waiting to be paid
-- go onto it first, as they would have if Roblox had answered at once.
-- Otherwise cash earned by the old factory would land in the new one's bank.
local function settleBeforeRebirth(player: Player, data: Logic.PlayerData)
	local pending = pendingOffline[player]
	if not pending then
		return
	end
	pendingOffline[player] = nil
	local amount = offlineAmount(pending, offlineContext(player), function(key)
		return MarketService.HasConfirmedPass(player, key)
	end)
	if amount >= 1 then
		data.Bank += amount
		data.TotalEarned += amount
	end
end

-- Waits a moment for BonusService's check of the player's group membership
-- (it sets the GroupMember attribute once Roblox has answered), so the group
-- bonus is not missing from offline earnings when that check is slower than
-- the pass checks.
local function waitForGroupCheck(player: Player, started: number)
	if Config.GroupId <= 0 then
		return
	end
	while
		player.Parent == Players
		and player:GetAttribute("GroupMember") == nil
		and os.clock() - started < GROUP_WAIT_SECONDS
	do
		task.wait(0.2)
	end
end

local function onDataLoaded(player: Player, data: Logic.PlayerData)
	local started = os.clock()
	updateDailyAttributes(player)
	gifts[player] = { Started = started, Claimed = {} }
	updateGiftAttributes(player)
	updateAmountAttributes(player)
	pendingOffline[player] = {
		Basis = Logic.ReturnBasis(data),
		From = DataService.GetLastSeenAtLoad(player),
		To = DataService.GetLoadedAt(player),
	}
	-- Offline earnings depend on the player's passes and group: give Roblox a
	-- moment to say which passes they own and whether they are a member.
	if not MarketService.WaitForPassChecks(player) then
		return
	end
	waitForGroupCheck(player, started)
	if player.Parent == Players and DataService.Get(player) == data then
		payOffline(player, data, false)
	end
end

function RewardsService.Start()
	Net.Function("ClaimDaily").OnServerInvoke = onClaimDaily
	Net.Function("ClaimGift").OnServerInvoke = onClaimGift
	Net.Function("RedeemCode").OnServerInvoke = onRedeemCode
	DataService.OnLoaded(onDataLoaded)
	TycoonService.OnBeforeRebirth(settleBeforeRebirth)
	-- A player who leaves before their offline earnings are paid gets them in
	-- the save written as they leave.
	DataService.OnReleasing(function(player, data)
		payOffline(player, data, true)
	end)
	Players.PlayerRemoving:Connect(function(player)
		lastCall[player] = nil
		gifts[player] = nil
		-- Normally paid by the leave-save above; this only tidies up after a
		-- save that was already given up (taken over by another server).
		if not DataService.Get(player) then
			pendingOffline[player] = nil
		end
	end)
	-- Keep the "daily reward ready" indicators and gift timers fresh.
	task.spawn(function()
		while true do
			task.wait(10)
			for _, player in Players:GetPlayers() do
				local ok, err = pcall(function()
					updateDailyAttributes(player)
					updateGiftAttributes(player)
					updateAmountAttributes(player)
				end)
				if not ok then
					warn("[RewardsService] " .. tostring(err))
				end
			end
		end
	end)
end

return RewardsService
