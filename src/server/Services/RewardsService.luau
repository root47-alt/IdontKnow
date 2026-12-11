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
local Codes = require(Services.Parent:WaitForChild("Codes"))
local Analytics = require(Services:WaitForChild("Analytics"))
local DataService = require(Services:WaitForChild("DataService"))
local MarketService = require(Services:WaitForChild("MarketService"))
local TycoonService = require(Services:WaitForChild("TycoonService"))

local RewardsService = {}

-- Passes that change the offline payout: Night Shift and the income passes.
local OFFLINE_PASSES: { TycoonService.PassKey } = table.clone(MarketService.IncomePasses)
table.insert(OFFLINE_PASSES, "NightShift" :: TycoonService.PassKey)

local lastCall: { [Player]: { [string]: number } } = {}

type PendingOffline = {
	Basis: Logic.PlayerData, -- the factory that ran while the player was away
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
-- (`transaction` and `sku`: how the reward was reported to Analytics.)
local function topUpReward(
	player: Player,
	data: Logic.PlayerData,
	reward: Logic.Reward,
	label: string,
	transaction: Analytics.Transaction,
	sku: string
)
	local minutes = reward.IncomeMinutes
	if not minutes or reward.Cash <= 0 then
		return
	end
	local minimum = reward.Minimum
	MarketService.TopUpLater(player, {
		Passes = MarketService.IncomePasses,
		Basis = data,
		Paid = reward.Cash,
		AmountFor = function(income: number): number
			return Logic.IncomeReward(income, minutes, minimum)
		end,
		Label = label,
		Report = { Transaction = transaction, Sku = sku },
	})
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
	local ctx = TycoonService.GetContext(player)
	local reward, reason = Logic.ClaimDaily(data, os.time(), Logic.RewardIncome(data, ctx))
	updateDailyAttributes(player)
	if not reward then
		return false, reason or "Not ready yet."
	end
	Analytics.DailyReward(player, data, reward.Cash)
	topUpReward(player, data, reward, "your daily reward", "TimedReward", "DailyReward")
	TycoonService.Refresh(player)
	return true, "Day " .. tostring(data.DailyStreak) .. " reward: " .. describe(reward) .. "!"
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

local function onClaimGift(player: Player, index: unknown): (boolean, string)
	if not rateLimit(player, "Gift", 0.3) then
		return false, "Slow down!"
	end
	local data = DataService.Get(player)
	local session = gifts[player]
	if not data or not session then
		return false, "Your save is still loading."
	end
	local ctx = TycoonService.GetContext(player)
	local played = os.clock() - session.Started
	local reward, reason = Logic.ClaimGift(data, session.Claimed, index, played, Logic.RewardIncome(data, ctx))
	updateGiftAttributes(player)
	if not reward then
		return false, reason or "That gift isn't open yet."
	end
	Analytics.FreeGift(player, data, index :: any, reward.Cash)
	topUpReward(player, data, reward, "your free gift", "TimedReward", "FreeGift")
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
	local ctx = TycoonService.GetContext(player)
	local reward, reason = Logic.RedeemCode(data, code, os.time(), Logic.RewardIncome(data, ctx), Codes)
	if not reward then
		return false, reason or "That code is not valid."
	end
	local name = Logic.NormalizeCode(code) or "?"
	Analytics.CodeRedeemed(player, data, name, reward.Cash)
	topUpReward(player, data, reward, "your code reward", "Code", name)
	TycoonService.Refresh(player)
	return true, "Code redeemed: " .. describe(reward) .. "!"
end

-- Pays the offline earnings for the time before this session, with the passes
-- Roblox has confirmed so far (passes it confirms later top them up). Also
-- runs when the player leaves first, before their save is written.
local function payOffline(player: Player, data: Logic.PlayerData, leaving: boolean)
	local pending = pendingOffline[player]
	if not pending then
		return
	end
	pendingOffline[player] = nil
	if leaving and MarketService.AwaitingPasses(player, OFFLINE_PASSES) then
		-- Roblox has not said which passes the player owns, and they won't be
		-- here when it does. Nothing is paid now: data.OfflineFrom stays, so
		-- their next visit pays the whole time away with the right passes.
		return
	end
	data.OfflineFrom = 0
	local income = Logic.RewardIncome(pending.Basis, MarketService.RewardContext(player))
	local nightShift = MarketService.HasConfirmedPass(player, "NightShift")
	local amount, seconds = Logic.OfflineEarnings(pending.From, pending.To, income, nightShift)
	if amount >= 1 then
		data.Bank += amount
		data.TotalEarned += amount
	end
	if leaving then
		return
	end
	if amount >= 1 then
		TycoonService.Refresh(player)
		Net.Event("OfflineEarnings"):FireClient(player, amount, seconds)
	end
	if seconds > 0 then
		MarketService.TopUpLater(player, {
			Passes = OFFLINE_PASSES,
			Basis = pending.Basis,
			Paid = amount,
			AmountFor = function(rate: number, owns: (TycoonService.PassKey) -> boolean): number
				return (Logic.OfflineEarnings(pending.From, pending.To, rate, owns("NightShift")))
			end,
			ToBank = true,
			Label = "your offline earnings",
		})
	end
end

local function onDataLoaded(player: Player, data: Logic.PlayerData)
	updateDailyAttributes(player)
	gifts[player] = { Started = os.clock(), Claimed = {} }
	updateGiftAttributes(player)
	-- Offline earnings a previous visit left unpaid (the player left before
	-- Roblox said which passes they own) count from back then.
	local from = if data.OfflineFrom > 0 then data.OfflineFrom else DataService.GetLastSeenAtLoad(player)
	-- Saved until they are paid, so they aren't lost if this visit ends first.
	data.OfflineFrom = from
	pendingOffline[player] = {
		Basis = Logic.IncomeBasis(data),
		From = from,
		To = DataService.GetLoadedAt(player),
	}
	-- Offline earnings depend on the player's passes: give Roblox a moment to
	-- say which ones they own.
	if MarketService.WaitForPassChecks(player) and DataService.Get(player) == data then
		payOffline(player, data, false)
	end
end

function RewardsService.Start()
	Net.Function("ClaimDaily").OnServerInvoke = onClaimDaily
	Net.Function("ClaimGift").OnServerInvoke = onClaimGift
	Net.Function("RedeemCode").OnServerInvoke = onRedeemCode
	DataService.OnLoaded(onDataLoaded)
	-- A player who leaves before their offline earnings are paid gets them in
	-- the save written as they leave (or on their next visit: see payOffline).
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
				end)
				if not ok then
					warn("[RewardsService] " .. tostring(err))
				end
			end
		end
	end)
end

return RewardsService
