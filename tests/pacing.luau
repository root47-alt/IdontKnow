--[[
	Pacing simulation: how long each rebirth takes for different kinds of
	players, using the game's real rules (Logic, Catalog and Config). Run it
	after changing prices, rebirths or the Slime Lab:

	    lune run tests/pacing.luau        -- the tables, and the checks below
	    lune run tests/pacing.luau -v     -- every check, passed or not

	Every bot plays actively: it buys every machine as soon as it can pay for
	it (cheapest first, a couple of seconds' walk between buttons) and
	rebirths the moment it can. No gifts, codes, boosts or offline cash. They
	differ in what they do with their Goo in the Slime Lab:

	* best: buys what adds most income for its Goo, counting more Goo as
	  income to come, and the comfort rows when they are cheap;
	* 2x Cash: the same, with the 2x Cash pass;
	* none: never opens the Lab;
	* turns: one level of each row in turn, whatever it does;
	* star: only the row the Lab window marks "Best value";
	* comfort: the comfort rows first (Head Start, Slime-proof Decor, then
	  Fast Drip) to their top levels, and only then the others.

	It fails (exit code 1) when the pacing leaves these limits:
	* the first rebirth takes 15 to 25 minutes (as it always has);
	* best: every rebirth up to rebirth 30 takes 10 to 25 minutes;
	* 2x Cash: every rebirth is at least a third quicker than without;
	* none: reaches each of rebirths 2 to 10 no later than in the game before
	  the Slime Lab (OLD_GAME below), and no rebirth up to rebirth 15 takes
	  over 45 minutes;
	* turns, comfort and star: no rebirth up to rebirth 20 takes over 35
	  minutes;
	* best and none: from rebirth 3 on, buying machines fills at least 40% of
	  each rebirth's minutes (the rest is waiting for the rebirth's price);
	* at rebirths 1 and 3, buying the newly opened machines gets a player to
	  the next rebirth sooner than skipping them;
	* every machine of the third conveyor pays for itself within 3 minutes.
]]

local process = require("@lune/process")

local Harness = require("./harness")
local Catalog = Harness.Shared("Catalog")
local Config = Harness.Shared("Config")
local Format = Harness.Shared("Format")
local Logic = Harness.Shared("Logic")

local VERBOSE = table.find(process.args, "-v") ~= nil
local REBIRTHS = 30 -- how many rebirths each bot plays
local WALK_SECONDS = 2 -- between two buttons

-- Minutes of play to reach rebirths 1 to 10 in the game before the Slime Lab
-- (commit f3691cf: rebirth prices 300K x 2.5^n, no Lab), for this same bot.
local OLD_GAME = { 20.4, 41.9, 59.5, 74.6, 87.7, 100.0, 112.9, 129.4, 155.6, 204.8 }

local COMFORT_ROWS = { "HeadStart", "KeepDecor", "DropperSpeed" }
local ALL_ROWS = { "CashBoost", "DropperSpeed", "GooBoost", "HeadStart", "KeepDecor" }

type Run = {
	Minutes: number, -- from the rebirth before to this one
	BuiltMinutes: number, -- until the last machine was bought
	Goo: number, -- Goo this rebirth gave
	Price: number,
	Lab: string, -- the Lab levels after spending
}

local function atTop(data: any, key: string): boolean
	local info = Config.Lab.Upgrades[key]
	return info.MaxLevel > 0 and Logic.UpgradeLevel(data, key) >= info.MaxLevel
end

-- best: what one more level adds to the income, for each Goo it costs. More
-- Goo counts as income to come. The comfort rows count for a little.
local function bestScore(data: any, key: string): number
	if atTop(data, key) then
		return 0
	end
	local info = Config.Lab.Upgrades[key]
	local level = Logic.UpgradeLevel(data, key)
	local gain = Logic.UpgradeIncomeGain(data.Rebirths, data.Upgrades, key)
	if key == "GooBoost" then
		gain = 0.5 * info.Step / (1 + info.Step * level)
	elseif gain <= 0 then
		gain = 0.01
	end
	return gain / Logic.UpgradeCost(key, level)
end

local function spendBest(data: any)
	while true do
		local best, bestScoreSoFar = nil, 0
		for _, key in ALL_ROWS do
			local score = bestScore(data, key)
			if score > bestScoreSoFar then
				best, bestScoreSoFar = key, score
			end
		end
		-- (It saves up for the best one rather than buy a worse one now.)
		if not best or not Logic.TryBuyUpgrade(data, best) then
			return
		end
	end
end

local strategies: { [string]: (data: any, state: any) -> () } = {
	best = spendBest,
	none = function() end,
	turns = function(data: any, state: any)
		state.Next = state.Next or 1
		for _ = 1, 1000 do
			local key = ALL_ROWS[state.Next]
			if not atTop(data, key) and not Logic.TryBuyUpgrade(data, key) then
				return -- saves up for its turn
			end
			state.Next = state.Next % #ALL_ROWS + 1
		end
	end,
	-- Buys only what the Lab window marks "Best value".
	star = function(data: any)
		for _ = 1, 1000 do
			local key = Logic.BestValueUpgrade(data.Rebirths, data.Upgrades)
			if not key or not Logic.TryBuyUpgrade(data, key) then
				return
			end
		end
	end,
	comfort = function(data: any)
		for _, key in COMFORT_ROWS do
			while Logic.TryBuyUpgrade(data, key) do
			end
			if not atTop(data, key) then
				return -- saves up for the next comfort level
			end
		end
		spendBest(data)
	end,
}

local function labLevels(data: any): string
	local parts = {}
	for _, key in ALL_ROWS do
		table.insert(parts, tostring(Logic.UpgradeLevel(data, key)))
	end
	return table.concat(parts, "/")
end

-- Plays one rebirth. `skip`: item ids the bot never buys.
local function playRebirth(data: any, ctx: any, spend: (any, any) -> (), state: any, skip: { [string]: boolean }?): Run
	local t = 0
	local price = Logic.RebirthPrice(data.Rebirths)
	local function waitFor(cost: number)
		if data.Cash < cost then
			local income = Logic.IncomePerSecond(data, ctx, false)
			assert(income > 0, "stuck with no income")
			local seconds = (cost - data.Cash) / income
			t += seconds
			data.TotalEarned += cost - data.Cash
			data.Cash = cost
		end
	end
	local built = 0
	while true do
		local pick = nil
		for _, item in Logic.UnlockedItems(data) do
			if not (skip and skip[item.Id]) and (pick == nil or item.Price < pick.Price) then
				pick = item
			end
		end
		if not pick then
			break
		end
		local before = t
		waitFor(Logic.ItemPrice(data.Rebirths, pick))
		-- Walking to the button takes time too, and the factory earns meanwhile.
		local walk = math.max(0, WALK_SECONDS - (t - before))
		data.Cash += Logic.IncomePerSecond(data, ctx, false) * walk
		t += walk
		assert(Logic.TryPurchase(data, pick.Id))
		built = t
	end
	waitFor(price)
	local ok, _, result = Logic.Rebirth(data)
	assert(ok and result, "rebirth failed")
	spend(data, state)
	return { Minutes = t / 60, BuiltMinutes = built / 60, Goo = result.Goo, Price = price, Lab = labLevels(data) }
end

local function play(strategy: string, doubleCash: boolean): { Run }
	local data = Logic.NewData(0)
	local ctx = Logic.NewContext()
	ctx.DoubleCash = doubleCash
	local state = {}
	local runs = {}
	for _ = 1, REBIRTHS do
		table.insert(runs, playRebirth(data, ctx, strategies[strategy], state))
	end
	return runs
end

-- Minutes for the rebirth after rebirth `level` with and without the
-- machines that rebirth opened, for a best player who played normally until
-- then.
local function newMachinesPayOff(level: number): (number, number)
	local times = {}
	for index, skipNew in { false, true } do
		local data = Logic.NewData(0)
		local ctx = Logic.NewContext()
		for _ = 1, level do
			playRebirth(data, ctx, spendBest, {})
		end
		local skip = {}
		if skipNew then
			for _, item in Catalog.Items do
				if item.MinRebirth == level and item.Kind ~= "Decor" then
					skip[item.Id] = true
					-- (and what can only be bought after it)
					for _, other in Catalog.Items do
						if table.find(other.Requires, item.Id) then
							skip[other.Id] = true
						end
					end
				end
			end
		end
		times[index] = playRebirth(data, ctx, spendBest, {}, skip).Minutes
	end
	return times[1], times[2]
end

local failed = 0
local function check(ok: boolean, text: string)
	if not ok then
		failed += 1
	end
	if not ok or VERBOSE then
		print((if ok then "  ok: " else "  FAIL: ") .. text)
	end
end

local best = play("best", false)
local double = play("best", true)
local none = play("none", false)
local turns = play("turns", false)
local comfort = play("comfort", false)
local star = play("star", false)

print("Minutes of active play for each rebirth. In brackets: the minutes until the last machine was bought.")
print("")
print("| Rebirth | Price | best | 2x Cash | none | turns | comfort | star | Goo (best) | Lab levels after (best) |")
print("| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |")
local totals = { 0, 0, 0, 0, 0, 0 }
for i = 1, REBIRTHS do
	local row = { best[i], double[i], none[i], turns[i], comfort[i], star[i] }
	local cells = {}
	for column, run in row do
		totals[column] += run.Minutes
		table.insert(cells, string.format("%.1f (%.1f)", run.Minutes, run.BuiltMinutes))
	end
	print(
		string.format("| %d | %s | %s | %s | %s |", i, Format.Money(best[i].Price), table.concat(cells, " | "), Format.Number(best[i].Goo), best[i].Lab)
	)
end
print("")
print(
	string.format(
		"Hours for %d rebirths: best %.1f, 2x Cash %.1f, none %.1f, turns %.1f, comfort %.1f, star %.1f.",
		REBIRTHS,
		totals[1] / 60,
		totals[2] / 60,
		totals[3] / 60,
		totals[4] / 60,
		totals[5] / 60,
		totals[6] / 60
	)
)
print("(Lab levels: Richer Slime / Fast Drip / Goo Culture / Head Start / Slime-proof Decor.)")
print("")

check(best[1].Minutes >= 15 and best[1].Minutes <= 25, string.format("the first rebirth takes 15-25 minutes (%.1f)", best[1].Minutes))
local noneTotal = 0
for i = 1, REBIRTHS do
	local b, d, n = best[i], double[i], none[i]
	if i >= 2 then
		check(b.Minutes >= 10 and b.Minutes <= 25, string.format("best: rebirth %d takes 10-25 minutes (%.1f)", i, b.Minutes))
	end
	check(d.Minutes <= b.Minutes * 2 / 3, string.format("2x Cash: rebirth %d is a third quicker (%.1f, %.1f)", i, d.Minutes, b.Minutes))
	noneTotal += n.Minutes
	if i >= 2 and i <= #OLD_GAME then
		check(
			noneTotal <= OLD_GAME[i],
			string.format("none: reaches rebirth %d no later than in the old game (%.1f min, %.1f)", i, noneTotal, OLD_GAME[i])
		)
	end
	if i <= 15 then
		check(n.Minutes <= 45, string.format("none: rebirth %d takes 45 minutes at most (%.1f)", i, n.Minutes))
	end
	if i <= 20 then
		check(turns[i].Minutes <= 35, string.format("turns: rebirth %d takes 35 minutes at most (%.1f)", i, turns[i].Minutes))
		check(comfort[i].Minutes <= 35, string.format("comfort: rebirth %d takes 35 minutes at most (%.1f)", i, comfort[i].Minutes))
		check(star[i].Minutes <= 35, string.format("star: rebirth %d takes 35 minutes at most (%.1f)", i, star[i].Minutes))
	end
	if i >= 3 then
		for name, run in { best = b, none = n } do
			local share = run.BuiltMinutes / run.Minutes
			check(share >= 0.4, string.format("%s: buying machines fills 40%% of rebirth %d or more (%d%%)", name, i, math.floor(share * 100)))
		end
	end
end
for _, level in { 1, 3 } do -- (rebirth 2 opens a decoration)
	local with, without = newMachinesPayOff(level)
	print(string.format("Rebirth %d's new machines: %.1f min to the next rebirth with them, %.1f min without.", level, with, without))
	check(with < without, string.format("rebirth %d's new machines get a player to the next rebirth sooner", level))
end

-- Each machine of the third conveyor pays for itself quickly at Rebirth 1,
-- as the second conveyor's do before the first rebirth.
do
	local data = Logic.NewData(0)
	data.Rebirths = 1
	local ctx = Logic.NewContext()
	local parts = {}
	local carried = 0 -- a conveyor earns nothing until its first dropper
	for _, item in Catalog.Items do
		if item.Line == "C" then
			local before = Logic.IncomePerSecond(data, ctx, false)
			data.Owned[item.Id] = true
			local gain = Logic.IncomePerSecond(data, ctx, false) - before
			local price = Logic.ItemPrice(1, item)
			if gain <= 0 then
				carried += price
			else
				local seconds = (price + carried) / gain
				carried = 0
				table.insert(parts, string.format("%s %.0fs", item.Name, seconds))
				check(seconds <= 180, string.format("%s pays for itself within 3 minutes at Rebirth 1 (%.0fs)", item.Name, seconds))
			end
		end
	end
	print("Third conveyor payback at Rebirth 1: " .. table.concat(parts, ", "))
end

-- No row of the Lab is a trap: at any level a best player meets, a Goo
-- spent on Fast Drip adds at least a third of what it adds in Richer Slime.
do
	local data = Logic.NewData(0)
	local worst = math.huge
	for rebirths = 1, REBIRTHS do
		data.Rebirths = rebirths
		data.Upgrades = {}
		local lab = best[rebirths].Lab
		local levels = string.split(lab, "/")
		for index, key in ALL_ROWS do
			data.Upgrades[key] = tonumber(levels[index])
		end
		if not atTop(data, "DropperSpeed") then
			local drip = Logic.UpgradeIncomeGain(rebirths, data.Upgrades, "DropperSpeed")
				/ Logic.UpgradeCost("DropperSpeed", Logic.UpgradeLevel(data, "DropperSpeed"))
			local cash = Logic.UpgradeIncomeGain(rebirths, data.Upgrades, "CashBoost")
				/ Logic.UpgradeCost("CashBoost", Logic.UpgradeLevel(data, "CashBoost"))
			worst = math.min(worst, drip / cash)
		end
	end
	check(worst >= 1 / 3, string.format("Fast Drip is never under a third of Richer Slime's value for its Goo (worst: %.2f)", worst))
end

print("")
if failed > 0 then
	print(string.format("%d pacing check(s) failed", failed))
	process.exit(1)
end
print("Pacing checks passed.")
