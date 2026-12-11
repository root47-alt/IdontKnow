--!strict
--[[
	RewardsService
	==============
	Daily login streak, redeemable codes and offline earnings.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Format = require(Shared:WaitForChild("Format"))
local Logic = require(Shared:WaitForChild("Logic"))
local Net = require(Shared:WaitForChild("Net"))

local Services = script.Parent
local Codes = require(Services.Parent:WaitForChild("Codes"))
local DataService = require(Services:WaitForChild("DataService"))
local MarketService = require(Services:WaitForChild("MarketService"))
local TycoonService = require(Services:WaitForChild("TycoonService"))

local RewardsService = {}

-- Passes that change the offline payout: Night Shift and the income passes.
local OFFLINE_PASSES: { TycoonService.PassKey } = table.clone(MarketService.IncomePasses)
table.insert(OFFLINE_PASSES, "NightShift" :: TycoonService.PassKey)

local lastCall: { [Player]: { [string]: number } } = {}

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
	TycoonService.Refresh(player)
	return true, "Day " .. tostring(data.DailyStreak) .. " reward: " .. describe(reward) .. "!"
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
	TycoonService.Refresh(player)
	return true, "Code redeemed: " .. describe(reward) .. "!"
end

local function onDataLoaded(player: Player, data: Logic.PlayerData)
	updateDailyAttributes(player)
	-- Offline earnings depend on the player's passes, so first wait until
	-- Roblox has said which ones they own: normally a moment, longer while
	-- Roblox is having trouble. Until then saves keep the time away unpaid
	-- (see DataService), so a player who leaves first loses nothing.
	if not MarketService.WaitForPassStatus(player, OFFLINE_PASSES) or DataService.Get(player) ~= data then
		return
	end
	local ctx = TycoonService.GetContext(player)
	local income = Logic.RewardIncome(data, ctx)
	-- The time away is from when the player was last seen to when this
	-- session's save was loaded (saves since then have changed Data.LastSeen).
	local amount, seconds = Logic.OfflineEarnings(
		DataService.GetLastSeenAtLoad(player),
		DataService.GetLoadedAt(player),
		income,
		TycoonService.HasPass(player, "NightShift")
	)
	data.LastSeen = os.time()
	DataService.MarkOfflinePaid(player)
	if amount >= 1 then
		data.Bank += amount
		data.TotalEarned += amount
		TycoonService.Refresh(player)
		Net.Event("OfflineEarnings"):FireClient(player, amount, seconds)
	end
end

function RewardsService.Start()
	Net.Function("ClaimDaily").OnServerInvoke = onClaimDaily
	Net.Function("RedeemCode").OnServerInvoke = onRedeemCode
	DataService.OnLoaded(onDataLoaded)
	Players.PlayerRemoving:Connect(function(player)
		lastCall[player] = nil
	end)
	-- Keep the "daily reward ready" indicators fresh.
	task.spawn(function()
		while true do
			task.wait(10)
			for _, player in Players:GetPlayers() do
				local ok, err = pcall(updateDailyAttributes, player)
				if not ok then
					warn("[RewardsService] " .. tostring(err))
				end
			end
		end
	end)
end

return RewardsService
