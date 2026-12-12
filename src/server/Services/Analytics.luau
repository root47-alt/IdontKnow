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
	* Custom events: rebirths (with the minutes of play since the rebirth
	  before, or since the first visit for Rebirth 1), Slime Lab
	  upgrades, daily rewards, free gifts, codes, referral rewards and Factory
	  Orders claimed. (Goo, the Lab's currency, is not cash and is not reported
	  as one.)

	Only a published game reports anything (Roblox takes no events from Studio).
	Roblox allows 120 + 20 x CCU (players) analytics requests a minute, so cash
	flows are added up and sent once a minute, and when the player leaves: a
	few events a minute for each player.

	When a player leaves, everything they have waiting goes at once: Roblox
	takes events while PlayerRemoving runs, even once the player is out of
	Players (as with deferred events, Workspace.SignalBehavior = Deferred).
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
local MAX_WAITING = 50 -- funnel steps and events a player can have waiting

-- The onboarding funnel, in order, named as the dashboard shows the steps.
-- (After changing them in a published game, set the dashboard's date range
-- to after the update to see the new funnel.)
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
	Order: number, -- when the latest of it came (see `changes`)
}
-- What a player has still to report.
type Pending = {
	Flows: { [string]: Flow },
	-- Funnel steps and events waiting for the limit, oldest first.
	Calls: { () -> () },
}
local pending: { [Player]: Pending } = {}
local changes = 0 -- cash flow changes so far, to put flows in order

local function pendingFor(player: Player): Pending
	local p = pending[player]
	if not p then
		p = { Flows = {}, Calls = {} }
		pending[player] = p
	end
	return p
end

-- Roblox's limit is 120 + 20 x CCU requests a minute. Its docs don't say
-- whether for each server or the whole game (play makes far fewer either
-- way), nor which player count: the most players in that minute is assumed.
-- A bucket of tokens keeps this server's play inside 3/4 of 120 + 20 x its
-- players over any minute (it refills at half that and holds a quarter),
-- which leaves room for the last events of players who leave: those go at
-- once. (If Roblox counted only the players still in the server, a shutdown
-- right after a very busy minute could lose its last few events.)
local tokens = 30
local refilledAt = os.clock()

-- Takes a token for one event. `force`: the player is leaving, so it goes
-- anyway (and the bucket refills before the next ones).
local function take(force: boolean?): boolean
	local limit = 120 + 20 * #Players:GetPlayers()
	local now = os.clock()
	tokens = math.min(limit / 4, tokens + (now - refilledAt) * limit / 2 / 60)
	refilledAt = now
	if tokens < 1 and not force then
		return false
	end
	tokens -= 1
	return true
end

local warnedAt = -math.huge

-- Roblox checks an event's arguments as it takes it, so an event it refuses
-- would be refused again: it isn't sent twice.
local function send(fn: () -> ())
	local ok, err = pcall(fn)
	if not ok and os.clock() - warnedAt >= 60 then
		warnedAt = os.clock()
		warn("[Analytics] " .. tostring(err))
	end
end

-- A funnel step or event goes at once if the limit allows, otherwise (or if
-- others are already waiting) with the next flush.
local function sendSoon(player: Player, fn: () -> ())
	local p = pendingFor(player)
	if #p.Calls == 0 and take() then
		send(fn)
	elseif #p.Calls < MAX_WAITING then
		table.insert(p.Calls, fn)
	end
end

-- Reports a funnel step for a player who started the funnel as a new player
-- (step 1), once: Roblox only counts the first, but every one counts toward
-- the limit. (data.Funnel keeps which were reported, from visit to visit.)
--
-- Roblox marks every earlier step as done when a later one arrives. A new
-- player can buy machines with their first daily reward before they ever
-- collect, so a purchase step would hide whether they learned to collect.
-- Steps after "Collected cash" therefore wait (in data.FunnelHeld, which is
-- saved) until that step has been reported, then go in order. A rebirth
-- reports everything that still waits: the funnel ends there.
local function step(player: Player, data: PlayerData, index: number)
	local bit = bit32.lshift(1, index - 1)
	if
		bit32.btest(bit32.bor(data.Funnel, data.FunnelHeld), bit)
		or (index ~= JOINED and not bit32.btest(data.Funnel, 1))
	then
		return
	end
	data.FunnelHeld = bit32.bor(data.FunnelHeld, bit)
	local collected = bit32.btest(bit32.bor(data.Funnel, data.FunnelHeld), bit32.lshift(1, COLLECTED - 1))
	local finished = bit32.btest(data.FunnelHeld, bit32.lshift(1, REBIRTHED - 1))
	for i = 1, #STEPS do
		local held = bit32.lshift(1, i - 1)
		if bit32.btest(data.FunnelHeld, held) and (i <= COLLECTED or collected or finished) then
			data.FunnelHeld = bit32.band(data.FunnelHeld, bit32.bnot(held))
			data.Funnel = bit32.bor(data.Funnel, held)
			sendSoon(player, function()
				AnalyticsService:LogOnboardingFunnelStepEvent(player, i, STEPS[i])
			end)
		end
	end
end

local function event(player: Player, name: string, value: number, field: string)
	sendSoon(player, function()
		AnalyticsService:LogCustomEvent(player, name, value, { [FIELD] = field })
	end)
end

-- `balance`: the player's cash right after this flow, when data.Cash has
-- moved on since (a rebirth's Head Start cash follows its sink at once).
local function flow(
	player: Player,
	data: PlayerData,
	source: boolean,
	transaction: Transaction,
	sku: string,
	amount: number,
	balance: number?
)
	if not (amount > 0 and amount < math.huge) then
		return
	end
	local flows = pendingFor(player).Flows
	local key = (if source then "+" else "-") .. transaction .. "/" .. sku
	local entry = flows[key]
	if not entry then
		entry = { Source = source, Transaction = transaction, Sku = sku, Amount = 0, Balance = 0, Order = 0 }
		flows[key] = entry
	end
	changes += 1
	entry.Amount += amount
	entry.Balance = balance or data.Cash
	entry.Order = changes
end

-- Sends what the player has waiting, as the limit allows: funnel steps and
-- events first, then cash flows in whole dollars (the cents wait for more).
-- Flows go in the order they last changed, so the last balance Roblox gets
-- is the player's latest. `force`: the player is leaving, so all of it goes.
local function flush(player: Player, force: boolean?)
	local p = pending[player]
	if not p then
		return
	end
	while #p.Calls > 0 do
		if not take(force) then
			return -- the rest goes with the next flush
		end
		send(table.remove(p.Calls, 1) :: () -> ())
	end
	local ready: { Flow } = {}
	for _, entry in p.Flows do
		if entry.Amount >= 1 then
			table.insert(ready, entry)
		end
	end
	table.sort(ready, function(a: Flow, b: Flow)
		return a.Order < b.Order
	end)
	for _, entry in ready do
		if not take(force) then
			return
		end
		local amount = math.floor(entry.Amount)
		entry.Amount -= amount
		local flowType = if entry.Source
			then Enum.AnalyticsEconomyFlowType.Source
			else Enum.AnalyticsEconomyFlowType.Sink
		local balance = math.max(0, math.floor(entry.Balance))
		send(function()
			AnalyticsService:LogEconomyEvent(player, flowType, CURRENCY, amount, balance, entry.Transaction, entry.Sku)
		end)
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

-- The player collected their factory's cash (`auto`: the Auto Collect pass
-- did it for them).
function Analytics.Collected(player: Player, data: PlayerData, amount: number, auto: boolean)
	flow(player, data, true, "Gameplay", if auto then "AutoCollect" else "Collect", amount)
	if data.Rebirths == 0 then
		step(player, data, COLLECTED)
	end
end

-- The player bought an item from their factory's buttons.
function Analytics.ItemBought(player: Player, data: PlayerData, itemId: string)
	local item = Catalog.Get(itemId)
	if not item then
		return
	end
	flow(player, data, false, "Shop", itemId, Logic.ItemPrice(data.Rebirths, item))
	if data.Rebirths > 0 then
		return
	end
	if item.Kind == "Dropper" then
		step(player, data, DROPPER)
	end
	if item.Price > 0 then
		step(player, data, PURCHASE)
	end
	if item.Kind == "Upgrader" then
		step(player, data, UPGRADER)
	end
	if item.Kind == "Line" and item.Price > 0 then
		step(player, data, CONVEYOR)
	end
end

-- The player's numbers changed (see TycoonService.Refresh).
function Analytics.Updated(player: Player, data: PlayerData)
	if data.Rebirths == 0 and data.Cash >= Logic.RebirthPrice(0) then
		step(player, data, CAN_REBIRTH)
	end
end

-- The player rebirthed, which took all their cash (`wallet`); `startCash`
-- is what the Head Start upgrade then gave them (already in data.Cash), and
-- `playSeconds` the play time since their previous rebirth.
function Analytics.Rebirthed(player: Player, data: PlayerData, wallet: number, startCash: number, playSeconds: number)
	-- The rebirth left nothing; the Head Start cash came after it.
	flow(player, data, false, "Rebirth", "Rebirth", wallet, math.max(0, data.Cash - startCash))
	flow(player, data, true, "Gameplay", "HeadStart", startCash)
	if data.Rebirths == 1 then
		step(player, data, REBIRTHED)
	end
	-- The minutes of play this rebirth took (since the one before, or since
	-- the first visit): the dashboard averages it by level.
	event(player, "Rebirth", math.floor(playSeconds / 60 + 0.5), label("Rebirth", data.Rebirths, 20))
end

-- The player bought a level of a Slime Lab upgrade (with Goo, not cash).
function Analytics.UpgradeBought(player: Player, data: PlayerData, key: string)
	event(player, "LabUpgrade", Logic.UpgradeLevel(data, key), key)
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

-- A referral reward was paid (a boost, so no cash flow): `role` is who got
-- it, "Invitee" (the new player's welcome reward) or "Inviter".
function Analytics.Referral(player: Player, role: "Invitee" | "Inviter")
	event(player, "Referral", 1, role)
end

-- The player claimed a Factory Order. `name`: "Order 7", "Daily Earn",
-- "Daily Bonus" (a few dozen values). `cash`: the cash part of its reward.
function Analytics.OrderClaimed(player: Player, data: PlayerData, name: string, cash: number)
	flow(player, data, true, "Gameplay", if string.sub(name, 1, 5) == "Daily" then "DailyOrder" else "Order", cash)
	event(player, "OrderClaimed", 1, name)
end

function Analytics.Start()
	DataService.OnLoaded(function(player: Player, data: PlayerData)
		-- A new player: their first visit, with no rebirths yet.
		if data.Stats.Joins == 1 and data.Rebirths == 0 then
			step(player, data, JOINED)
		end
	end)
	-- A leaving player's waiting events go at once, and again once the cash
	-- paid as they leave is in: DataService runs its AfterReleasing callbacks
	-- after the OnReleasing ones, whichever order Roblox runs the
	-- PlayerRemoving handlers in (and for everyone still here when the server
	-- shuts down).
	Players.PlayerRemoving:Connect(function(player)
		flush(player, true)
	end)
	DataService.AfterReleasing(function(player)
		flush(player, true)
	end)
	task.spawn(function()
		while true do
			task.wait(FLUSH_SECONDS)
			for player, _ in pending do
				-- (Anything for a player who has left came after they left:
				-- it goes now, and then they're forgotten.)
				local here = player.Parent == Players
				local ok, err = pcall(flush, player, not here)
				if not ok then
					warn("[Analytics] " .. tostring(err))
				end
				if not here then
					pending[player] = nil
				end
			end
		end
	end)
end

return Analytics
