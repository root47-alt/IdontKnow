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

-- "$180 + 1.5 min of 2x cash": what a reward paid, with the boost written as
-- the strip and the window write it.
local function describe(reward: Logic.Reward): string
	local parts = {}
	if reward.Cash > 0 then
		table.insert(parts, Format.Money(reward.Cash))
	end
	if reward.BoostSeconds > 0 then
		table.insert(parts, Orders.Span(reward.BoostSeconds) .. " of 2x cash")
	end
	return table.concat(parts, " + ")
end

-- Reports an order's reward (already paid by Logic) to analytics, and
-- arranges its top-up: cash worked out from the income is topped up if
-- Roblox says later that the player owns a pass that raises it (as for the
-- other rewards). `basis`: the Logic.ReturnBasis it was worked out from.
local function paid(
	player: Player,
	data: Logic.PlayerData,
	basis: Logic.PlayerData,
	reward: Logic.Reward,
	label: string
)
	Analytics.OrderClaimed(player, data, label, reward.Cash)
	local size = reward.Size
	if size and size.IncomeMinutes and reward.Cash > 0 then
		local rebirths = reward.Rebirths
		MarketService.TopUpLater(player, {
			Passes = MarketService.IncomePasses,
			Basis = basis,
			Paid = reward.Cash,
			AmountFor = function(rate: number): number
				return Logic.ReturnReward(size, rate, rebirths)
			end,
			Label = "your order reward",
			Report = {
				Transaction = "Gameplay",
				Sku = if string.sub(label, 1, 5) == "Daily" then "DailyOrder" else "Order",
			},
		})
	end
end

-- Picks today's daily orders if the day (UTC) has changed. Orders the player
-- finished yesterday but never claimed are paid now, and they are told.
-- Returns whether anything was paid.
local function roll(player: Player, data: Logic.PlayerData): boolean
	if not Orders.NeedsRoll(data, os.time()) then
		return false
	end
	local ctx = MarketService.RewardContext(player)
	local basis = Logic.ReturnBasis(data)
	local income = Logic.RewardIncome(basis, ctx)
	local late = Logic.RollOrders(data, os.time(), income, function(): number
		return income
	end, RewardsService.GiftsLeft(player))
	if #late == 0 then
		return false
	end
	local total: Logic.Reward = { Cash = 0, BoostSeconds = 0, Rebirths = data.Rebirths }
	for _, order in late do
		paid(player, data, basis, order.Reward, order.Label)
		total.Cash += order.Reward.Cash
		total.BoostSeconds += order.Reward.BoostSeconds
	end
	TycoonService.Notify(
		player,
		"New daily orders are here! Yesterday's finished orders paid " .. describe(total) .. ".",
		"reward"
	)
	return true
end

-- Tells the client where every order stands (after picking today's daily
-- orders if the day has changed).
local function publish(player: Player, data: Logic.PlayerData)
	if roll(player, data) then
		-- (Late rewards changed the player's cash: Refresh shows it, and
		-- comes back here with nothing left to roll.)
		TycoonService.Refresh(player)
		return
	end
	-- A daily order that can't be finished in this visit any more (free
	-- gifts run out) makes way for another, so the strip never sticks on it.
	Orders.Repair(data, RewardsService.GiftsLeft(player), function(): number
		return Logic.RewardIncome(Logic.ReturnBasis(data), MarketService.RewardContext(player))
	end)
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
	-- A claim that arrives just after midnight (UTC): yesterday's finished
	-- orders are paid by the roll, and the player is told.
	if roll(player, data) then
		TycoonService.Refresh(player)
	end
	-- Sized from the better of this factory and the one from before the last
	-- rebirth: an order finished before a rebirth and claimed after it pays
	-- what it would have paid before.
	local basis = Logic.ReturnBasis(data)
	local income = Logic.RewardIncome(basis, MarketService.RewardContext(player))
	-- (Logic.ClaimOrder checks the slot, which comes from the client.)
	local reward, label = Logic.ClaimOrder(data, slot, os.time(), income)
	if not reward then
		return false, label
	end
	paid(player, data, basis, reward, label)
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
