--!strict
--[[
	Orders
	======
	Factory Orders: small goals with a reward, shown in the strip under the
	cash counter.

	* The chain: a one-time list of orders, done one after another, that takes
	  a new player through their first couple of hours.
	* Daily orders: from the first rebirth on, three orders that change every
	  day (UTC), with a bonus for finishing all three.

	Every order reads something the save already counts (items owned, total
	cash earned, rebirths...), never "do X from now on", so a rebirth or a
	missed moment can't leave one stuck: whatever was already done counts.

	Plain functions over the save data, like Logic (which pays the rewards:
	see Logic.ClaimOrder). No Roblox APIs: the unit tests read this file too.
]]

local Catalog = require(script.Parent.Catalog)
local Format = require(script.Parent.Format)

export type Reward = {
	BoostSeconds: number?, -- seconds of 2x cash
	IncomeMinutes: number?, -- cash worth this many minutes of income...
	Minimum: number?, -- ...and at least this much
}

-- What an order counts:
--   Own       the player owns Item (1 when owned)
--   Droppers  droppers owned right now
--   Earned    cash earned in total
--   Income    cash the factory made while the player was playing (not
--             offline earnings or rewards)
--   Built     items bought in total
--   Collects  times cash was collected
--   Gifts     free gifts opened
--   Rebirths  rebirths
--   Daily     daily rewards claimed (1 once any was)
--   PlayTime  seconds played
export type Kind =
	"Own"
	| "Droppers"
	| "Earned"
	| "Income"
	| "Built"
	| "Collects"
	| "Gifts"
	| "Rebirths"
	| "Daily"
	| "PlayTime"

export type ChainDef = {
	Title: string,
	Kind: Kind,
	Item: string?,
	Goal: number,
	Reward: Reward,
}

export type DailyDef = {
	Id: string,
	Kind: Kind,
	Reward: Reward,
}

-- The part of a save the orders keep (PlayerData.Orders).
export type State = {
	Index: number, -- the chain order being worked on (#Chain + 1 once all are done)
	Collects: number,
	Gifts: number,
	Income: number, -- cash the factory made while the player was playing
	-- Today's daily orders. Day is the UTC day they were picked on (0: none
	-- yet); Base is what each one's counter was then, Goal how far it must go.
	Day: number,
	Picks: { string },
	Base: { number },
	Goal: { number },
	Claimed: { boolean },
	Bonus: boolean, -- the bonus for all three was claimed
}

-- A save: Logic.PlayerData, which this file can't name (Logic requires this
-- file). The orders read its Owned, TotalEarned, Rebirths, LastDailyClaim,
-- Stats and Orders.
export type Data = any

-- One order as the client shows it.
export type Entry = {
	Slot: number, -- what to claim it with: 0 chain, 1-3 daily, 4 the daily bonus
	Key: string, -- the chain order's number, a daily order's id, or "Bonus"
	Progress: number,
	Goal: number,
	Claimed: boolean,
}

local Orders = {}

Orders.CHAIN_SLOT = 0
Orders.DAILY_SLOTS = 3
Orders.BONUS_SLOT = 4
Orders.DAY_SECONDS = 86400

local function boost(seconds: number): Reward
	return { BoostSeconds = seconds }
end

local function cash(minutes: number, minimum: number): Reward
	return { IncomeMinutes = minutes, Minimum = minimum }
end

-- The chain, in order. It runs from the first dropper to about two hours of
-- play.
--
-- Rewards are kept small on purpose: an order is a goal with a thank-you,
-- not a second income. Most pay a little cash (worth some seconds of income,
-- with a minimum that matters to a brand-new player); a few milestones pay
-- a short 2x boost. All of the chain's boosts together come to 8.75 minutes,
-- and to 1.5 minutes before the first rebirth, so the 2x boost stays
-- something worth buying. (tests/run.luau checks that claiming every order
-- shortens the first rebirth only a little.)
Orders.Chain = {
	{ Title = "Build the Slime Dropper", Kind = "Own", Item = "A_Dropper1", Goal = 1, Reward = cash(0.1, 10) },
	{ Title = "Collect your cash", Kind = "Collects", Goal = 1, Reward = cash(0.1, 10) },
	{ Title = "Build Slime Dropper II", Kind = "Own", Item = "A_Dropper2", Goal = 1, Reward = cash(0.1, 15) },
	{ Title = "Build the Slime Mixer", Kind = "Own", Item = "A_Upgrader1", Goal = 1, Reward = cash(0.1, 25) },
	{ Title = "Earn $500 in total", Kind = "Earned", Goal = 500, Reward = cash(0.1, 40) },
	{ Title = "Claim a daily reward", Kind = "Daily", Goal = 1, Reward = boost(30) },
	{ Title = "Own 4 droppers", Kind = "Droppers", Goal = 4, Reward = cash(0.1, 60) },
	{ Title = "Build the Glitter Infuser", Kind = "Own", Item = "A_Upgrader2", Goal = 1, Reward = cash(0.1, 100) },
	{ Title = "Open the Second Conveyor", Kind = "Own", Item = "B_Line", Goal = 1, Reward = boost(30) },
	{ Title = "Open a free gift", Kind = "Gifts", Goal = 1, Reward = cash(0.1, 100) },
	{ Title = "Earn $25K in total", Kind = "Earned", Goal = 25_000, Reward = cash(0.1, 500) },
	{ Title = "Build the Color Blender", Kind = "Own", Item = "B_Upgrader1", Goal = 1, Reward = cash(0.1, 500) },
	{ Title = "Build the Star Charger", Kind = "Own", Item = "B_Upgrader2", Goal = 1, Reward = cash(0.1, 1_000) },
	{ Title = "Build the Slime Pump", Kind = "Own", Item = "SlimePump", Goal = 1, Reward = boost(30) },
	{ Title = "Earn $250K in total", Kind = "Earned", Goal = 250_000, Reward = cash(0.15, 5_000) },
	{ Title = "Rebirth for the first time", Kind = "Rebirths", Goal = 1, Reward = boost(60) },
	{ Title = "Open the Third Conveyor", Kind = "Own", Item = "C_Line", Goal = 1, Reward = cash(0.15, 2_000) },
	{ Title = "Build the Mega Slime Vat", Kind = "Own", Item = "MegaVat", Goal = 1, Reward = cash(0.15, 5_000) },
	{ Title = "Open 5 free gifts", Kind = "Gifts", Goal = 5, Reward = boost(45) },
	{ Title = "Build the Heat Ray", Kind = "Own", Item = "C_Upgrader1", Goal = 1, Reward = cash(0.15, 5_000) },
	{ Title = "Reach Rebirth 2", Kind = "Rebirths", Goal = 2, Reward = boost(60) },
	{
		Title = "Build the Golden Slime Statue",
		Kind = "Own",
		Item = "GoldStatue",
		Goal = 1,
		Reward = cash(0.25, 20_000),
	},
	{ Title = "Reach Rebirth 3", Kind = "Rebirths", Goal = 3, Reward = boost(90) },
	{ Title = "Build the Slime Rocket", Kind = "Own", Item = "SlimeRocket", Goal = 1, Reward = cash(0.25, 50_000) },
	{ Title = "Play for 2 hours", Kind = "PlayTime", Goal = 2 * 3600, Reward = boost(180) },
} :: { ChainDef }

-- The daily orders there are to pick from. A whole day of them, bonus
-- included, gives at most 2.5 minutes of 2x (the shop's boost is 30).
Orders.Daily = {
	Earn = { Id = "Earn", Kind = "Income", Reward = cash(0.25, 2_000) },
	Build = { Id = "Build", Kind = "Built", Reward = boost(30) },
	Play = { Id = "Play", Kind = "PlayTime", Reward = boost(30) },
	Gifts = { Id = "Gifts", Kind = "Gifts", Reward = boost(30) },
	Rebirth = { Id = "Rebirth", Kind = "Rebirths", Reward = boost(45) },
} :: { [string]: DailyDef }

-- Which three come up, by day number. (A rebirth can take a while late in
-- the game, so it is asked for on two days in five.)
local ROTATION = {
	{ "Earn", "Build", "Play" },
	{ "Earn", "Gifts", "Rebirth" },
	{ "Build", "Play", "Gifts" },
	{ "Earn", "Play", "Rebirth" },
	{ "Build", "Gifts", "Earn" },
}
-- What stands in for an order that can't be done today, first that fits.
local SPARES = { "Play", "Gifts", "Earn", "Rebirth" }

-- An order's cash is at most this share of the price of the player's next
-- rebirth, or the order's own small minimum when that is more (a few chain
-- orders: up to $5K before the first rebirth, $20K and $50K at Rebirths 2
-- and 3, at most 1.7% of the rebirth). Order cash is sized from the
-- player's best factory (the one from before their last rebirth counts),
-- so an order finished before a rebirth and claimed after it is not lost.
-- Cash is worth most right after a rebirth, though, so the share is as
-- small as the first free gift's: an order stays a goal with a thank-you.
Orders.CASH_CAP_SHARE = 0.002

-- For finishing all three daily orders.
Orders.BonusReward = { IncomeMinutes = 0.5, Minimum = 5_000, BoostSeconds = 45 } :: Reward

local EARN_MINUTES = 10 -- "Earn" asks for this many minutes of income...
local EARN_MINIMUM = 10_000 -- ...and at least this much
local BUILD_GOAL = 15
local BUILD_MINIMUM = 5 -- fewer items than this left to buy: no "Build" order
local PLAY_SECONDS = 10 * 60
local GIFTS_GOAL = 3

local function isFiniteNumber(v: any): boolean
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

function Orders.NewState(): State
	return {
		Index = 1,
		Collects = 0,
		Gifts = 0,
		Income = 0,
		Day = 0,
		Picks = {},
		Base = {},
		Goal = {},
		Claimed = {},
		Bonus = false,
	}
end

-- Repairs the orders part of a loaded save. Daily orders that don't add up
-- are dropped: the next look at them picks today's afresh.
function Orders.Reconcile(raw: any, now: number): State
	local state = Orders.NewState()
	if type(raw) ~= "table" then
		return state
	end
	local function count(key: string, minimum: number, maximum: number): number
		local v = raw[key]
		if isFiniteNumber(v) then
			return math.clamp(math.floor(v), minimum, maximum)
		end
		return minimum
	end
	state.Index = count("Index", 1, #Orders.Chain + 1)
	state.Collects = count("Collects", 0, 2 ^ 52)
	state.Gifts = count("Gifts", 0, 2 ^ 52)
	if isFiniteNumber(raw.Income) then
		state.Income = math.max(0, raw.Income)
	end

	local today = math.floor(math.max(0, now) / Orders.DAY_SECONDS)
	local day = count("Day", 0, today + 1)
	local picks, base, goal, claimed = raw.Picks, raw.Base, raw.Goal, raw.Claimed
	if
		day <= 0
		or type(picks) ~= "table"
		or type(base) ~= "table"
		or type(goal) ~= "table"
		or type(claimed) ~= "table"
	then
		return state
	end
	local seen: { [string]: boolean } = {}
	for slot = 1, Orders.DAILY_SLOTS do
		local id = picks[slot]
		if type(id) ~= "string" or not Orders.Daily[id] or seen[id] then
			return state
		end
		seen[id] = true
		if not isFiniteNumber(base[slot]) or base[slot] < 0 or not isFiniteNumber(goal[slot]) or goal[slot] < 1 then
			return state
		end
	end
	state.Day = day
	for slot = 1, Orders.DAILY_SLOTS do
		state.Picks[slot] = picks[slot]
		state.Base[slot] = base[slot]
		state.Goal[slot] = goal[slot]
		state.Claimed[slot] = claimed[slot] == true
	end
	state.Bonus = raw.Bonus == true
	return state
end

---------------------------------------------------------------------------
-- Progress
---------------------------------------------------------------------------

local function counter(data: Data, kind: Kind, itemId: string?): number
	if kind == "Own" then
		-- (An item that is no longer in the game counts as owned, so its
		-- order can't hold up the chain.)
		return if itemId == nil or data.Owned[itemId] or not Catalog.Get(itemId) then 1 else 0
	elseif kind == "Droppers" then
		local n = 0
		for _, item in Catalog.Items do
			if item.Kind == "Dropper" and data.Owned[item.Id] then
				n += 1
			end
		end
		return n
	elseif kind == "Earned" then
		return data.TotalEarned
	elseif kind == "Income" then
		return data.Orders.Income
	elseif kind == "Built" then
		return data.Stats.ItemsBought
	elseif kind == "Collects" then
		return data.Orders.Collects
	elseif kind == "Gifts" then
		return data.Orders.Gifts
	elseif kind == "Rebirths" then
		return data.Rebirths
	elseif kind == "Daily" then
		return if data.LastDailyClaim > 0 then 1 else 0
	elseif kind == "PlayTime" then
		return data.Stats.PlayTime
	end
	return 0
end

-- The chain order being worked on (nil once all are done), how far along it
-- is, and how far it must go.
function Orders.ChainProgress(data: Data): (ChainDef?, number, number)
	local def = Orders.Chain[data.Orders.Index]
	if not def then
		return nil, 0, 0
	end
	return def, math.clamp(counter(data, def.Kind, def.Item), 0, def.Goal), def.Goal
end

-- How far along today's daily order in `slot` is, and how far it must go.
function Orders.DailyProgress(data: Data, slot: number): (number, number)
	local state = data.Orders
	local def = Orders.Daily[state.Picks[slot]]
	if not def then
		return 0, 0
	end
	local goal = state.Goal[slot]
	return math.clamp(counter(data, def.Kind, nil) - state.Base[slot], 0, goal), goal
end

-- How many of today's daily orders are done (claimed or not).
function Orders.DailyDone(data: Data): number
	local done = 0
	for slot = 1, #data.Orders.Picks do
		local progress, goal = Orders.DailyProgress(data, slot)
		if goal > 0 and progress >= goal then
			done += 1
		end
	end
	return done
end

-- The player collected cash / opened a free gift.
function Orders.NoteCollect(data: Data)
	data.Orders.Collects += 1
end

function Orders.NoteGift(data: Data)
	data.Orders.Gifts += 1
end

-- The factory made `amount` while the player was playing (Logic.Tick).
function Orders.NoteIncome(data: Data, amount: number)
	if isFiniteNumber(amount) and amount > 0 then
		data.Orders.Income += amount
	end
end

---------------------------------------------------------------------------
-- Daily orders
---------------------------------------------------------------------------

-- 12_345 -> 12_000: a round number to aim for.
local function roundDown(n: number): number
	if n < 100 then
		return math.floor(n)
	end
	local unit = 10 ^ (math.floor(math.log10(n)) - 1)
	return math.floor(n / unit) * unit
end

-- How far a daily order asks the player to go, or nil if it can't be done
-- today (nothing much left to build, too few free gifts left to open).
-- `giftsLeft`: the free gifts the player can still open this visit. Free
-- gifts start again with each visit and there are only so many, so late in
-- a long visit (or after midnight, or at a first rebirth) "open 3" could be
-- asked of a player with two left.
local function dailyGoal(data: Data, id: string, income: number, giftsLeft: number): number?
	if id == "Earn" then
		return roundDown(math.max(EARN_MINIMUM, math.max(0, income) * EARN_MINUTES * 60))
	elseif id == "Build" then
		local left = 0
		for _, item in Catalog.Items do
			if item.Button and item.MinRebirth <= data.Rebirths and not data.Owned[item.Id] then
				left += 1
			end
		end
		return if left >= BUILD_MINIMUM then math.min(BUILD_GOAL, left) else nil
	elseif id == "Play" then
		return PLAY_SECONDS
	elseif id == "Gifts" then
		return if giftsLeft >= GIFTS_GOAL then GIFTS_GOAL else nil
	elseif id == "Rebirth" then
		return 1
	end
	return nil
end

-- Whether Orders.Roll would pick new orders now.
function Orders.NeedsRoll(data: Data, now: number): boolean
	local state = data.Orders
	if data.Rebirths < 1 then
		return false
	end
	-- (A save from a server whose clock runs ahead keeps its orders: going
	-- back a day must not hand the same day's rewards out twice.)
	return not (state.Day >= math.floor(now / Orders.DAY_SECONDS) and #state.Picks == Orders.DAILY_SLOTS)
end

-- An order that was finished but not claimed when its day ended.
export type Late = { Reward: Reward, Label: string }

-- Picks today's daily orders if the day (UTC) has changed since the last
-- ones, for a player who has rebirthed. `income` sizes the "Earn" order: use
-- Logic.ReturnIncome, which is not thrown by a rebirth just before.
-- Returns whether new orders were picked, and the old ones that were
-- finished but never claimed (with the bonus, if all three were): they are
-- marked claimed, and the caller pays them, so a claim that comes a moment
-- after midnight loses nothing.
-- `giftsLeft`: the free gifts the player can still open this visit (all of
-- them when left out); with too few, another order stands in for "Gifts".
function Orders.Roll(data: Data, now: number, income: number, giftsLeft: number?): (boolean, { Late })
	local late: { Late } = {}
	if not Orders.NeedsRoll(data, now) then
		return false, late
	end
	local state = data.Orders
	if #state.Picks == Orders.DAILY_SLOTS then
		for slot, id in state.Picks do
			local progress, goal = Orders.DailyProgress(data, slot)
			if goal > 0 and progress >= goal and not state.Claimed[slot] then
				state.Claimed[slot] = true
				table.insert(late, { Reward = Orders.Daily[id].Reward, Label = "Daily " .. id })
			end
		end
		if Orders.DailyDone(data) >= Orders.DAILY_SLOTS and not state.Bonus then
			state.Bonus = true
			table.insert(late, { Reward = Orders.BonusReward, Label = "Daily Bonus" })
		end
	end
	local today = math.floor(now / Orders.DAY_SECONDS)
	local picks: { string } = {}
	local goals: { number } = {}
	local used: { [string]: boolean } = {}
	local function try(id: string)
		if #picks >= Orders.DAILY_SLOTS or used[id] then
			return
		end
		local goal = dailyGoal(data, id, income, giftsLeft or math.huge)
		if goal then
			used[id] = true
			table.insert(picks, id)
			table.insert(goals, goal)
		end
	end
	for _, id in ROTATION[today % #ROTATION + 1] do
		try(id)
	end
	for _, id in SPARES do
		try(id)
	end
	state.Day = today
	state.Picks = picks
	state.Goal = goals
	state.Base = {}
	state.Claimed = {}
	for slot, id in picks do
		state.Base[slot] = counter(data, Orders.Daily[id].Kind, nil)
		state.Claimed[slot] = false
	end
	state.Bonus = false
	return true, late
end

-- Swaps out a daily order that can no longer be finished in this visit: an
-- unfinished "Gifts" order that needs more free gifts than are left to open
-- (`giftsLeft`). Another order takes its slot, starting from zero now; the
-- rest of the day's orders stay as they are. Orders.Roll never picks such
-- an order, so this is for orders picked before it knew better, and a
-- guarantee that the goals strip can't sit on something impossible.
-- `income` sizes an "Earn" order and is only called if one comes in.
-- Returns whether anything changed.
function Orders.Repair(data: Data, giftsLeft: number, income: () -> number): boolean
	local state = data.Orders
	if data.Rebirths < 1 or #state.Picks ~= Orders.DAILY_SLOTS then
		return false
	end
	local changed = false
	for slot, id in state.Picks do
		if id == "Gifts" and not state.Claimed[slot] then
			local progress, goal = Orders.DailyProgress(data, slot)
			if goal - progress > giftsLeft then
				local used: { [string]: boolean } = {}
				for _, other in state.Picks do
					used[other] = true
				end
				for _, spare in SPARES do
					local spareGoal = if used[spare] then nil else dailyGoal(data, spare, 0, giftsLeft)
					if spareGoal then
						if spare == "Earn" then
							spareGoal = dailyGoal(data, spare, income(), giftsLeft) :: number
						end
						state.Picks[slot] = spare
						state.Goal[slot] = spareGoal
						state.Base[slot] = counter(data, Orders.Daily[spare].Kind, nil)
						changed = true
						break
					end
				end
			end
		end
	end
	return changed
end

---------------------------------------------------------------------------
-- Claiming
---------------------------------------------------------------------------

-- Marks the order in `slot` (0 the chain's, 1-3 a daily one, 4 the daily
-- bonus) as claimed if it is done. `slot` comes from the client. Returns its
-- reward and a short name for analytics ("Order 7", "Daily Earn", "Daily
-- Bonus"), or nil and a reason the player can be shown.
-- Roll the daily orders first (Logic.RollOrders): a claim never does.
function Orders.Claim(data: Data, slot: any, now: number): (Reward?, string)
	if not isFiniteNumber(slot) or slot % 1 ~= 0 or slot < 0 or slot > Orders.BONUS_SLOT then
		return nil, "That order doesn't exist."
	end
	local state = data.Orders
	if slot == Orders.CHAIN_SLOT then
		local def, progress, goal = Orders.ChainProgress(data)
		if not def then
			return nil, "You finished every factory order!"
		end
		if progress < goal then
			return nil, "That order isn't done yet."
		end
		local index = state.Index
		state.Index = index + 1
		return def.Reward, "Order " .. tostring(index)
	end
	if data.Rebirths < 1 then
		return nil, "Daily orders start after your first rebirth."
	end
	if Orders.NeedsRoll(data, now) then
		return nil, "New daily orders are here!"
	end
	if slot == Orders.BONUS_SLOT then
		if state.Bonus then
			return nil, "You already claimed today's bonus."
		end
		if Orders.DailyDone(data) < Orders.DAILY_SLOTS then
			return nil, "Finish all three daily orders first."
		end
		state.Bonus = true
		return Orders.BonusReward, "Daily Bonus"
	end
	if state.Claimed[slot] then
		return nil, "You already claimed that order."
	end
	local progress, goal = Orders.DailyProgress(data, slot)
	if progress < goal then
		return nil, "That order isn't done yet."
	end
	state.Claimed[slot] = true
	local def = Orders.Daily[state.Picks[slot]]
	return def.Reward, "Daily " .. def.Id
end

---------------------------------------------------------------------------
-- What the client shows
---------------------------------------------------------------------------

-- Every order the player has right now: the chain's current one, then
-- today's three and their bonus (from the first rebirth on).
function Orders.View(data: Data): { Entry }
	local list: { Entry } = {}
	local def, progress, goal = Orders.ChainProgress(data)
	if def then
		table.insert(list, {
			Slot = Orders.CHAIN_SLOT,
			Key = tostring(data.Orders.Index),
			Progress = math.floor(progress),
			Goal = goal,
			Claimed = false,
		})
	end
	local state = data.Orders
	if #state.Picks == Orders.DAILY_SLOTS then
		for slot, id in state.Picks do
			local p, g = Orders.DailyProgress(data, slot)
			table.insert(
				list,
				{ Slot = slot, Key = id, Progress = math.floor(p), Goal = g, Claimed = state.Claimed[slot] == true }
			)
		end
		table.insert(list, {
			Slot = Orders.BONUS_SLOT,
			Key = "Bonus",
			Progress = Orders.DailyDone(data),
			Goal = Orders.DAILY_SLOTS,
			Claimed = state.Bonus,
		})
	end
	return list
end

-- A counter as digits only, however big it is ("12500000000000").
local function whole(n: number): string
	if not isFiniteNumber(n) or n < 0 then
		return "0"
	end
	return string.format("%.0f", math.floor(n))
end

-- The view as one short string (a player attribute), and back.
function Orders.Encode(view: { Entry }): string
	local parts = {}
	for _, e in view do
		-- ("%.0f": an "Earn" goal late in the game is too big for "%d".)
		table.insert(
			parts,
			string.format("%d:%s:%s:%s:%d", e.Slot, e.Key, whole(e.Progress), whole(e.Goal), if e.Claimed then 1 else 0)
		)
	end
	return table.concat(parts, ";")
end

function Orders.Decode(text: any): { Entry }
	local list: { Entry } = {}
	if type(text) ~= "string" then
		return list
	end
	for slot, key, progress, goal, claimed in string.gmatch(text, "(%d+):(%w+):(%d+):(%d+):(%d)") do
		table.insert(list, {
			Slot = tonumber(slot) :: number,
			Key = key :: string,
			Progress = tonumber(progress) :: number,
			Goal = tonumber(goal) :: number,
			Claimed = claimed == "1",
		})
	end
	return list
end

function Orders.IsDone(entry: Entry): boolean
	return entry.Goal > 0 and entry.Progress >= entry.Goal
end

-- The order the strip shows: one that is done and waiting to be claimed if
-- there is one, otherwise the one closest to done (the chain's on a tie).
-- Nil when there is nothing left to do today.
function Orders.Focus(view: { Entry }): Entry?
	local best: Entry? = nil
	local bestScore = -1
	for _, e in view do
		if not e.Claimed then
			local done = Orders.IsDone(e)
			-- The bonus only counts once it can be claimed: its three orders
			-- are the ones to work on.
			if done or e.Slot ~= Orders.BONUS_SLOT then
				local score = if done then 2 else e.Progress / math.max(1, e.Goal)
				if score > bestScore then
					best, bestScore = e, score
				end
			end
		end
	end
	return best
end

-- Amounts are written as cash is everywhere else ("1.25K", "15.6M", "2.4T").
local function short(n: number): string
	return Format.Number(n)
end

-- "Build the Slime Mixer", "Earn $12K today".
function Orders.Title(entry: Entry): string
	if entry.Slot == Orders.CHAIN_SLOT then
		local def = Orders.Chain[tonumber(entry.Key) or 0]
		return if def then def.Title else "Factory order"
	elseif entry.Slot == Orders.BONUS_SLOT then
		return "Finish all 3 daily orders"
	elseif entry.Key == "Earn" then
		return "Earn $" .. short(entry.Goal) .. " today"
	elseif entry.Key == "Build" then
		return "Build " .. tostring(entry.Goal) .. " things today"
	elseif entry.Key == "Play" then
		return "Play for " .. tostring(math.floor(entry.Goal / 60)) .. " minutes today"
	elseif entry.Key == "Gifts" then
		return "Open " .. tostring(entry.Goal) .. " free gifts today"
	elseif entry.Key == "Rebirth" then
		return "Rebirth today"
	end
	return "Daily order"
end

function Orders.RewardOf(entry: Entry): Reward?
	if entry.Slot == Orders.CHAIN_SLOT then
		local def = Orders.Chain[tonumber(entry.Key) or 0]
		return if def then def.Reward else nil
	elseif entry.Slot == Orders.BONUS_SLOT then
		return Orders.BonusReward
	end
	local def = Orders.Daily[entry.Key]
	return if def then def.Reward else nil
end

-- "45 sec", "1.5 min": how long a boost lasts, written the same way
-- wherever a reward is named.
function Orders.Span(seconds: number): string
	if seconds < 60 then
		return tostring(math.floor(seconds)) .. " sec"
	end
	local minutes = seconds / 60
	return (if minutes % 1 == 0 then tostring(minutes) else string.format("%.1f", minutes)) .. " min"
end

-- "45 sec of 2x cash", "bonus cash + 1 min of 2x cash". (How much cash
-- depends on the player's income: the claim says the amount.)
function Orders.RewardText(reward: Reward): string
	local parts = {}
	if reward.IncomeMinutes or reward.Minimum then
		table.insert(parts, "bonus cash")
	end
	if reward.BoostSeconds then
		table.insert(parts, Orders.Span(reward.BoostSeconds) .. " of 2x cash")
	end
	return table.concat(parts, " + ")
end

-- "3/15", "$1.2K/$25K", "4/10 min". A counter: show it in a label of its own
-- that isn't translated (every value would be another string to translate).
function Orders.ProgressText(entry: Entry): string
	local kind: Kind? = nil
	if entry.Slot == Orders.CHAIN_SLOT then
		local def = Orders.Chain[tonumber(entry.Key) or 0]
		kind = if def then def.Kind else nil
	else
		local def = Orders.Daily[entry.Key]
		kind = if def then def.Kind else nil
	end
	local progress = math.min(entry.Progress, entry.Goal)
	if kind == "Earned" or kind == "Income" then
		return "$" .. short(progress) .. "/$" .. short(entry.Goal)
	elseif kind == "PlayTime" then
		return string.format("%d/%d min", math.floor(progress / 60), math.floor(entry.Goal / 60))
	end
	return string.format("%d/%d", progress, entry.Goal)
end

return Orders
