--!strict
--[[
	Analytics
	=========
	Reports what players do to Roblox's analytics, so the Creator Dashboard
	(your game > Analytics) shows where new players stop playing and how cash
	moves through the game:

	* Onboarding funnel: a new player's first steps, from joining to their
	  first rebirth. Roblox counts each step once for each player.
	* Economy: every way cash comes in (income, rewards, codes, cash packs) and
	  goes out (items, rebirths), as the currency "Cash".
	* Custom events: rebirths (with the play time each took), daily rewards,
	  free gifts and codes.

	Only a published game reports anything: in Studio these calls do nothing.
	Roblox takes at most 120 + 20 x players events a minute from a server, so
	cash flows are added up and sent once a minute, and when the player leaves.
]]

local AnalyticsService = game:GetService("AnalyticsService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Catalog = require(Shared:WaitForChild("Catalog"))
local Logic = require(Shared:WaitForChild("Logic"))

local Services = script.Parent
local DataService = require(Services:WaitForChild("DataService"))

type PlayerData = Logic.PlayerData

-- How cash came in or went out (the dashboard's transaction types).
-- Gameplay, TimedReward, IAP and Shop are Roblox's own
-- (Enum.AnalyticsEconomyTransactionType); the others are this game's.
export type Transaction = "Gameplay" | "TimedReward" | "IAP" | "Shop" | "Code" | "AdReward" | "Rebirth"

local Analytics = {}

local CURRENCY = "Cash"
local FLUSH_SECONDS = 60
local FIELD = Enum.AnalyticsCustomFieldKeys.CustomField01.Name

-- The onboarding funnel, in order, named as the dashboard shows the steps.
local STEPS = {
	"Joined",
	"Built a dropper", -- the free one the guide arrow points to first
	"Collected cash",
	"Bought an item", -- the first one paid for
	"Bought an upgrader",
	"Opened conveyor 2",
	"Can rebirth",
	"Rebirthed",
}
local JOINED, DROPPER, COLLECTED, PURCHASE, UPGRADER, CONVEYOR, CAN_REBIRTH, REBIRTHED = 1, 2, 3, 4, 5, 6, 7, 8

-- Cash that came in or went out one way and isn't reported yet.
type Flow = {
	Source: boolean, -- came in (or went out)
	Transaction: Transaction,
	Sku: string, -- what exactly: an item, a product, a code
	Amount: number,
	Balance: number, -- the player's cash after the latest of it
}
local flows: { [Player]: { [string]: Flow } } = {}
-- Funnel steps reported this session. Roblox only counts a player's first,
-- but every one counts toward the limit.
local stepsSent: { [Player]: { [number]: boolean } } = {}

-- Roblox's limit is 120 + 20 x players events a minute. A bucket of tokens
-- keeps inside it over any minute: it refills at 3/4 of the limit and holds
-- at most 1/4 of it.
local tokens = 30
local refilledAt = os.clock()

-- Takes a token for one event. `force`: when the player is leaving, their
-- last cash flows go anyway (the bucket then refills before the next ones).
local function take(force: boolean?): boolean
	local limit = 120 + 20 * #Players:GetPlayers()
	local now = os.clock()
	tokens = math.min(limit / 4, tokens + (now - refilledAt) * limit * 0.75 / 60)
	refilledAt = now
	if tokens < 1 and not force then
		return false
	end
	tokens -= 1
	return true
end

local warnedAt = -math.huge

local function send(call: () -> ())
	local ok, err = pcall(call)
	if not ok and os.clock() - warnedAt >= 60 then
		warnedAt = os.clock()
		warn("[Analytics] " .. tostring(err))
	end
end

local function step(player: Player, index: number)
	local sent = stepsSent[player]
	if sent and sent[index] then
		return
	end
	-- Over the limit, the step is reported the next time the player does it.
	if player.Parent ~= Players or not take() then
		return
	end
	if not sent then
		sent = {}
		stepsSent[player] = sent
	end
	sent[index] = true
	send(function()
		AnalyticsService:LogOnboardingFunnelStepEvent(player, index, STEPS[index])
	end)
end

local function event(player: Player, name: string, value: number, field: string)
	if player.Parent ~= Players or not take() then
		return
	end
	send(function()
		AnalyticsService:LogCustomEvent(player, name, value, { [FIELD] = field })
	end)
end

local function flow(player: Player, data: PlayerData, source: boolean, transaction: Transaction, sku: string, amount: number)
	if not (amount > 0 and amount < math.huge) or player.Parent ~= Players then
		return
	end
	local list = flows[player]
	if not list then
		list = {}
		flows[player] = list
	end
	local key = (if source then "+" else "-") .. transaction .. "/" .. sku
	local entry = list[key]
	if not entry then
		entry = { Source = source, Transaction = transaction, Sku = sku, Amount = 0, Balance = 0 }
		list[key] = entry
	end
	entry.Amount += amount
	entry.Balance = data.Cash
end

-- Reports the player's cash flows (whole dollars: the cents wait for more).
local function flush(player: Player, force: boolean?)
	local list = flows[player]
	if not list then
		return
	end
	for _, entry in list do
		local amount = math.floor(entry.Amount)
		if amount >= 1 then
			if not take(force) then
				return -- the rest goes with the next flush
			end
			entry.Amount -= amount
			local flowType = if entry.Source then Enum.AnalyticsEconomyFlowType.Source else Enum.AnalyticsEconomyFlowType.Sink
			local balance = math.max(0, math.floor(entry.Balance))
			send(function()
				AnalyticsService:LogEconomyEvent(player, flowType, CURRENCY, amount, balance, entry.Transaction, entry.Sku)
			end)
		end
	end
end

-- "Rebirth 3", ..., "Rebirth 20+": a few dozen values at most, so the
-- dashboard can break the numbers down by them.
local function label(prefix: string, n: number, cap: number): string
	return prefix .. " " .. (if n >= cap then tostring(cap) .. "+" else tostring(n))
end

---------------------------------------------------------------------------
-- What the game reports
---------------------------------------------------------------------------

-- Cash the player was given (already added to `data`): a reward, a cash
-- pack, or the extra for one.
function Analytics.Earned(player: Player, data: PlayerData, transaction: Transaction, sku: string, amount: number)
	flow(player, data, true, transaction, sku, amount)
end

-- The player collected their factory's cash (`auto`: the Auto Collect pass).
function Analytics.Collected(player: Player, data: PlayerData, amount: number, auto: boolean)
	flow(player, data, true, "Gameplay", if auto then "AutoCollect" else "Collect", amount)
	if not auto and data.Rebirths == 0 then
		step(player, COLLECTED)
	end
end

-- The player bought an item from their factory's buttons.
function Analytics.ItemBought(player: Player, data: PlayerData, itemId: string)
	local item = Catalog.Get(itemId)
	if not item then
		return
	end
	flow(player, data, false, "Shop", itemId, item.Price)
	if data.Rebirths > 0 then
		return
	end
	if item.Kind == "Dropper" then
		step(player, DROPPER)
	end
	if item.Price > 0 then
		step(player, PURCHASE)
	end
	if item.Kind == "Upgrader" then
		step(player, UPGRADER)
	end
	if item.Kind == "Line" and item.Price > 0 then
		step(player, CONVEYOR)
	end
end

-- The player's numbers changed (see TycoonService.Refresh).
function Analytics.Updated(player: Player, data: PlayerData)
	if data.Rebirths == 0 and data.Cash >= Logic.RebirthPrice(0) then
		step(player, CAN_REBIRTH)
	end
end

-- The player rebirthed, which took all their cash (`wallet`).
function Analytics.Rebirthed(player: Player, data: PlayerData, wallet: number)
	flow(player, data, false, "Rebirth", "Rebirth", wallet)
	if data.Rebirths == 1 then
		step(player, REBIRTHED)
	end
	-- The play time it took, in minutes: the dashboard averages it by level.
	event(player, "Rebirth", math.floor(data.Stats.PlayTime / 60 + 0.5), label("Rebirth", data.Rebirths, 20))
end

function Analytics.DailyReward(player: Player, data: PlayerData, cash: number)
	flow(player, data, true, "TimedReward", "DailyReward", cash)
	event(player, "DailyReward", 1, label("Day", data.DailyStreak, 30))
end

function Analytics.FreeGift(player: Player, data: PlayerData, index: number, cash: number)
	flow(player, data, true, "TimedReward", "FreeGift", cash)
	event(player, "FreeGift", 1, "Gift " .. tostring(index))
end

function Analytics.CodeRedeemed(player: Player, data: PlayerData, code: string, cash: number)
	flow(player, data, true, "Code", code, cash)
	event(player, "CodeRedeemed", 1, code)
end

function Analytics.Start()
	DataService.OnLoaded(function(player: Player, data: PlayerData)
		-- A new player: their first visit, with no rebirths yet.
		if data.Stats.Joins == 1 and data.Rebirths == 0 then
			step(player, JOINED)
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		-- After the other PlayerRemoving handlers, which can still pay out.
		task.defer(function()
			flush(player, true)
			flows[player] = nil
			stepsSent[player] = nil
		end)
	end)
	game:BindToClose(function()
		for player in flows do
			flush(player, true)
		end
	end)
	task.spawn(function()
		while true do
			task.wait(FLUSH_SECONDS)
			for player in flows do
				local ok, err = pcall(flush, player, false)
				if not ok then
					warn("[Analytics] " .. tostring(err))
				end
				if player.Parent ~= Players then
					flows[player] = nil
					stepsSent[player] = nil
				end
			end
		end
	end)
end

return Analytics
