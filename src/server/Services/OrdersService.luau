--!strict
--[[
	OrdersService
	=============
	Factory Orders on the server: counts what players do toward their orders,
	tells each client where its orders stand (the "Orders" attribute, read by
	the goals strip) and pays an order's reward when the player claims it.

	The orders themselves and their rules are in Shared.Orders.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Format = require(Shared:WaitForChild("Format"))
local Logic = require(Shared:WaitForChild("Logic"))
local Net = require(Shared:WaitForChild("Net"))
local Orders = require(Shared:WaitForChild("Orders"))

local Services = script.Parent
local Analytics = require(Services:WaitForChild("Analytics"))
local DataService = require(Services:WaitForChild("DataService"))
local MarketService = require(Services:WaitForChild("MarketService"))
local RewardsService = require(Services:WaitForChild("RewardsService"))
local TycoonService = require(Services:WaitForChild("TycoonService"))

local OrdersService = {}

local CLAIM_SECONDS = 0.3 -- a player can claim this often

local lastClaim: { [Player]: number } = {}

-- Picks today's daily orders if the day has changed, and tells the client
-- where every order stands.
local function publish(player: Player, data: Logic.PlayerData)
	local income = Logic.RewardIncome(data, MarketService.RewardContext(player))
	Orders.Roll(data, os.time(), income)
	local text = Orders.Encode(Orders.View(data))
	if player:GetAttribute("Orders") ~= text then
		player:SetAttribute("Orders", text)
	end
end

-- Never lets a problem here stop what called it (the income loop, a
-- purchase): orders are an extra.
local function safePublish(player: Player, data: Logic.PlayerData)
	local ok, err = pcall(publish, player, data)
	if not ok then
		warn("[OrdersService] " .. tostring(err))
	end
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

local function onClaimOrder(player: Player, slot: unknown): (boolean, string)
	local now = os.clock()
	local last = lastClaim[player]
	if last and now - last < CLAIM_SECONDS then
		return false, "Slow down!"
	end
	lastClaim[player] = now
	local data = DataService.Get(player)
	if not data then
		return false, "Your save is still loading."
	end
	local income = Logic.RewardIncome(data, MarketService.RewardContext(player))
	-- (Logic.ClaimOrder checks the slot, which comes from the client.)
	local reward, label = Logic.ClaimOrder(data, slot, os.time(), income)
	if not reward then
		return false, label
	end
	Analytics.OrderClaimed(player, data, label, reward.Cash)
	-- Cash worked out from the income is topped up if Roblox says later that
	-- the player owns a pass that raises it (as for the other rewards).
	local size = reward.Size
	local minutes = size and size.IncomeMinutes
	if size and minutes and reward.Cash > 0 then
		local minimum = size.Minimum
		MarketService.TopUpLater(player, {
			Passes = MarketService.IncomePasses,
			Basis = data,
			Paid = reward.Cash,
			AmountFor = function(rate: number): number
				return Logic.IncomeReward(rate, minutes, minimum)
			end,
			Label = "your order reward",
			Report = { Transaction = "Gameplay", Sku = if string.sub(label, 1, 5) == "Daily" then "DailyOrder" else "Order" },
		})
	end
	TycoonService.Refresh(player) -- (which also publishes the next order)
	return true, "Order done: " .. describe(reward) .. "!"
end

function OrdersService.Start()
	Net.Function("ClaimOrder").OnServerInvoke = onClaimOrder
	TycoonService.OnCollected = function(_player: Player, data: Logic.PlayerData)
		Orders.NoteCollect(data)
	end
	RewardsService.OnGiftClaimed = function(_player: Player, data: Logic.PlayerData)
		Orders.NoteGift(data)
	end
	-- Every change to a player's numbers goes through Refresh (at least once
	-- a second, with the income), so the orders follow from there.
	TycoonService.OnRefresh = safePublish
	DataService.OnLoaded(function(player: Player, data: Logic.PlayerData)
		safePublish(player, data)
	end)
	Players.PlayerRemoving:Connect(function(player)
		lastClaim[player] = nil
	end)
end

return OrdersService
