--[[
	Pacing simulation: how long each rebirth takes, for a free player and for
	one with the 2x Cash pass, using the game's real rules (Logic, Catalog and
	Config). Run it after changing prices, rebirths or the Slime Lab:

	    lune run tests/pacing.luau        -- the tables, and the checks below
	    lune run tests/pacing.luau -v     -- also what the bot buys in the Lab

	The bot plays actively and sensibly: it buys every machine as soon as it
	can pay for it (cheapest first, a couple of seconds' walk between
	buttons), rebirths the moment it can, and spends its Goo in the Slime Lab
	on what helps its income most. No gifts, codes, boosts or offline cash.

	It fails (exit code 1) when the pacing leaves these limits:
	* the first rebirth takes 15 to 25 minutes (as it always has);
	* rebirths 2 to 4 take 10 to 25 minutes each;
	* every later rebirth, up to rebirth 30, takes 10 to 25 minutes free;
	* 2x Cash is always quicker, by a fifth or more from rebirth 5 on;
	* at rebirths 1 to 3, buying the newly opened machines gets a player to
	  the next rebirth sooner than skipping them.
]]

local process = require("@lune/process")

local Harness = require("./harness")
local Catalog = Harness.Shared("Catalog")
local Config = Harness.Shared("Config")
local Format = Harness.Shared("Format")
local Logic = Harness.Shared("Logic")

local VERBOSE = table.find(process.args, "-v") ~= nil
local REBIRTHS = 30 -- how many rebirths the bot plays
local WALK_SECONDS = 2 -- between two buttons

type Run = {
	Minutes: number, -- from the rebirth before to this one
	BuiltMinutes: number, -- until every machine was bought
	Goo: number, -- Goo this rebirth gave
	Income: number, -- cash per second with everything built
	Price: number,
	Lab: string, -- the Lab levels after spending
}

local function context(doubleCash: boolean): any
	local ctx = Logic.NewContext()
	ctx.DoubleCash = doubleCash
	return ctx
end

-- How much one more level helps, for each Goo it costs. Income is what
-- counts: more cash (CashBoost), more from conveyors (DropperSpeed) and more
-- Goo for later levels (GooBoost). The comfort upgrades are bought when they
-- are cheap next to the others.
local function labScore(data: any, ctx: any, key: string): number
	local info = Config.Lab.Upgrades[key]
	local level = Logic.UpgradeLevel(data, key)
	if info.MaxLevel > 0 and level >= info.MaxLevel then
		return 0
	end
	local cost = Logic.UpgradeCost(key, level)
	local gain
	if key == "CashBoost" then
		gain = math.log(1 + info.Step)
	elseif key == "DropperSpeed" then
		-- Measured on a complete factory: the share conveyors have of it.
		local full = table.clone(data)
		full.Owned = {}
		for _, item in Catalog.Items do
			if item.MinRebirth <= data.Rebirths then
				full.Owned[item.Id] = true
			end
		end
		full.Upgrades = table.clone(data.Upgrades)
		local before = Logic.IncomePerSecond(full, ctx, false)
		full.Upgrades[key] = level + 1
		gain = math.log(Logic.IncomePerSecond(full, ctx, false) / before)
	elseif key == "GooBoost" then
		gain = 0.8 * math.log((1 + info.Step * (level + 1)) / (1 + info.Step * level))
	else
		gain = 0.03
	end
	return gain / cost
end

local function spendGoo(data: any, ctx: any)
	while true do
		local best, bestScore = nil, 0
		for key in Config.Lab.Upgrades do
			local score = labScore(data, ctx, key)
			if score > bestScore then
				best, bestScore = key, score
			end
		end
		-- (It saves up for the best one rather than buy a worse one now.)
		if not best or not Logic.TryBuyUpgrade(data, best) then
			return
		end
	end
end

local function labLevels(data: any): string
	local parts = {}
	for _, key in { "CashBoost", "DropperSpeed", "GooBoost", "HeadStart", "KeepDecor" } do
		table.insert(parts, tostring(Logic.UpgradeLevel(data, key)))
	end
	return table.concat(parts, "/")
end

-- Plays one rebirth. `skip`: item ids the bot never buys.
local function playRebirth(data: any, ctx: any, skip: { [string]: boolean }?): Run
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
		waitFor(pick.Price)
		-- Walking to the button takes time too, and the factory earns meanwhile.
		local walk = math.max(0, WALK_SECONDS - (t - before))
		data.Cash += Logic.IncomePerSecond(data, ctx, false) * walk
		t += walk
		assert(Logic.TryPurchase(data, pick.Id))
		built = t
	end
	waitFor(price)
	local income = Logic.IncomePerSecond(data, ctx, false)
	local ok, _, result = Logic.Rebirth(data)
	assert(ok and result, "rebirth failed")
	spendGoo(data, ctx)
	return { Minutes = t / 60, BuiltMinutes = built / 60, Goo = result.Goo, Income = income, Price = price, Lab = labLevels(data) }
end

local function play(doubleCash: boolean): { Run }
	local data = Logic.NewData(0)
	local ctx = context(doubleCash)
	local runs = {}
	for _ = 1, REBIRTHS do
		table.insert(runs, playRebirth(data, ctx))
	end
	return runs
end

-- Minutes for rebirth `rebirth` (1 = the first) with and without the items
-- that rebirth level opened, for a free player who played normally until then.
local function newMachinesPayOff(level: number): (number, number)
	local times = {}
	for index, skipNew in { false, true } do
		local data = Logic.NewData(0)
		local ctx = context(false)
		for _ = 1, level do
			playRebirth(data, ctx)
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
		times[index] = playRebirth(data, ctx, skip).Minutes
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

local free = play(false)
local double = play(true)

print("Minutes of active play for each rebirth (and until every machine is bought):")
print("")
print("| Rebirth | Price | Free | (built) | 2x Cash | (built) | Goo | Lab levels after |")
print("| --- | --- | --- | --- | --- | --- | --- | --- |")
local freeTotal, doubleTotal = 0, 0
for i = 1, REBIRTHS do
	local f, d = free[i], double[i]
	freeTotal += f.Minutes
	doubleTotal += d.Minutes
	print(
		string.format(
			"| %d | %s | %.1f | %.1f | %.1f | %.1f | %s | %s |",
			i,
			Format.Money(f.Price),
			f.Minutes,
			f.BuiltMinutes,
			d.Minutes,
			d.BuiltMinutes,
			Format.Number(f.Goo),
			f.Lab
		)
	)
end
print("")
print(string.format("Total: %.1f hours free, %.1f hours with 2x Cash.", freeTotal / 60, doubleTotal / 60))
print("(Lab levels: Richer Slime / Fast Drip / Goo Culture / Head Start / Slime-proof Decor.)")
print("")

check(free[1].Minutes >= 15 and free[1].Minutes <= 25, string.format("the first rebirth takes 15-25 minutes (%.1f)", free[1].Minutes))
for i = 2, REBIRTHS do
	local f, d = free[i], double[i]
	check(f.Minutes >= 10 and f.Minutes <= 25, string.format("rebirth %d takes 10-25 minutes free (%.1f)", i, f.Minutes))
	check(d.Minutes < f.Minutes, string.format("rebirth %d is quicker with 2x Cash (%.1f, %.1f)", i, d.Minutes, f.Minutes))
	if i >= 5 then
		check(d.Minutes <= f.Minutes * 0.8, string.format("rebirth %d is a fifth quicker with 2x Cash (%.1f, %.1f)", i, d.Minutes, f.Minutes))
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
	local ctx = context(false)
	local parts = {}
	local carried = 0 -- a conveyor earns nothing until its first dropper
	for _, item in Catalog.Items do
		if item.Line == "C" then
			local before = Logic.IncomePerSecond(data, ctx, false)
			data.Owned[item.Id] = true
			local gain = Logic.IncomePerSecond(data, ctx, false) - before
			if gain <= 0 then
				carried += item.Price
			else
				local seconds = (item.Price + carried) / gain
				carried = 0
				table.insert(parts, string.format("%s %.0fs", item.Name, seconds))
				check(seconds <= 180, string.format("%s pays for itself within 3 minutes at Rebirth 1 (%.0fs)", item.Name, seconds))
			end
		end
	end
	print("Third conveyor payback at Rebirth 1: " .. table.concat(parts, ", "))
end

print("")
if failed > 0 then
	print(string.format("%d pacing check(s) failed", failed))
	process.exit(1)
end
print("Pacing checks passed.")
