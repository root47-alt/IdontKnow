--[[
	Unit tests for the game's rules. Run from the repository root:
	    lune run tests/run.luau
]]

local process = require("@lune/process")

local Harness = require("./harness")

local Catalog = Harness.Shared("Catalog")
local Config = Harness.Shared("Config")
local Codes = Harness.Server("Codes")
local Format = Harness.Shared("Format")
local Logic = Harness.Shared("Logic")

local passed, failed = 0, 0
local current = ""

local function test(name: string, fn: () -> ())
	current = name
	local ok, err = pcall(fn)
	if ok then
		passed += 1
	else
		failed += 1
		print("FAIL  " .. name .. "\n      " .. tostring(err))
	end
end

local function eq(actual: any, expected: any, label: string?)
	if actual ~= expected then
		error(
			string.format("%s: expected %s, got %s", label or current, tostring(expected), tostring(actual)),
			2
		)
	end
end

local function near(actual: number, expected: number, tolerance: number?, label: string?)
	local tol = tolerance or 1e-6
	if math.abs(actual - expected) > tol * math.max(1, math.abs(expected)) then
		error(
			string.format("%s: expected ~%s, got %s", label or current, tostring(expected), tostring(actual)),
			2
		)
	end
end

local function truthy(value: any, label: string?)
	if not value then
		error((label or current) .. ": expected a truthy value", 2)
	end
end

local function ctx(overrides: { [string]: any }?): any
	local c = Logic.NewContext()
	for k, v in overrides or {} do
		c[k] = v
	end
	return c
end

---------------------------------------------------------------------------
-- Format
---------------------------------------------------------------------------

test("Format.Number", function()
	eq(Format.Number(0), "0")
	eq(Format.Number(7.9), "7")
	eq(Format.Number(999), "999")
	eq(Format.Number(1000), "1K")
	eq(Format.Number(1234), "1.23K")
	eq(Format.Number(1230), "1.23K")
	eq(Format.Number(12345), "12.3K")
	eq(Format.Number(999999), "999K")
	eq(Format.Number(1500000), "1.5M")
	eq(Format.Number(15600000), "15.6M")
	eq(Format.Number(2e9), "2B")
	eq(Format.Number(1e15), "1Qa")
	eq(Format.Number(-1500), "-1.5K")
	eq(Format.Number(0 / 0), "0")
	eq(Format.Number(math.huge), "∞")
end)

test("Format.Money / Commas / Time / Multiplier", function()
	eq(Format.Money(2500), "$2.5K")
	eq(Format.Money(15), "$15")
	eq(Format.Commas(1234567), "1,234,567")
	eq(Format.Commas(999), "999")
	eq(Format.Commas(1000), "1,000")
	eq(Format.Time(45), "45s")
	eq(Format.Time(75), "1m 15s")
	eq(Format.Time(7200), "2h 0m")
	eq(Format.Multiplier(1.5), "x1.5")
	eq(Format.Multiplier(2), "x2")
	eq(Format.Multiplier(1.25), "x1.25")
end)

test("Format.Translatable: words yes, cash amounts and times no", function()
	for _, text in { "CLAIM!", "Earn 2x cash forever!", "+10% cash forever!", "Your Day 3 reward is ready!", "♻️ Rebirth 3", "15 min\nof cash" } do
		eq(Format.Translatable(text), true, text)
	end
	for _, text in { Format.Money(1500), "+$5/s", " R$ 99", "37%  ($50K)", "🚀 2x CASH " .. Format.Time(299), Format.Time(45), Format.Time(7200), "Next in 4:59" } do
		eq(Format.Translatable(text), false, text)
	end
end)

---------------------------------------------------------------------------
-- Catalog integrity
---------------------------------------------------------------------------

test("Catalog ids are unique and requirements exist", function()
	local seen = {}
	for _, item in Catalog.Items do
		truthy(not seen[item.Id], "duplicate id " .. item.Id)
		seen[item.Id] = true
	end
	for _, item in Catalog.Items do
		for _, req in item.Requires do
			truthy(seen[req], item.Id .. " requires unknown item " .. req)
		end
	end
end)

test("Catalog requirements form a DAG with sane rebirth gates", function()
	local state: { [string]: number } = {}
	local function visit(id: string)
		if state[id] == 2 then
			return
		end
		truthy(state[id] ~= 1, "cycle through " .. id)
		state[id] = 1
		local item = Catalog.Get(id)
		for _, req in item.Requires do
			visit(req)
			truthy(Catalog.Get(req).MinRebirth <= item.MinRebirth, id .. " needs a higher-rebirth item " .. req)
		end
		state[id] = 2
	end
	for _, item in Catalog.Items do
		visit(item.Id)
	end
end)

test("Catalog item fields are complete", function()
	local slots = {}
	for _, item in Catalog.Items do
		truthy(item.Price >= 0, item.Id .. " price")
		if item.DefaultOwned then
			eq(item.Button, nil, item.Id .. " default items have no button")
		else
			truthy(item.Button ~= nil, item.Id .. " needs a button")
		end
		if item.Kind == "Dropper" or item.Kind == "Upgrader" then
			truthy(item.Line and Catalog.Lines[item.Line], item.Id .. " line")
			truthy(type(item.Slot) == "number", item.Id .. " slot")
			local key = item.Line .. ":" .. tostring(item.Slot)
			truthy(not slots[key], item.Id .. " shares a slot with " .. tostring(slots[key]))
			slots[key] = item.Id
			truthy(item.Color ~= nil, item.Id .. " color")
		end
		if item.Kind == "Dropper" then
			truthy(item.Value > 0 and item.Interval > 0, item.Id .. " value/interval")
		elseif item.Kind == "Upgrader" then
			truthy(item.Multiplier > 1, item.Id .. " multiplier")
		elseif item.Kind == "Generator" then
			truthy(item.Income > 0 and item.Position ~= nil, item.Id .. " income/position")
		elseif item.Kind == "Line" then
			truthy(item.Line and Catalog.Lines[item.Line], item.Id .. " line")
		end
	end
end)

test("Every line item depends on its conveyor", function()
	local lineItem = {}
	for _, item in Catalog.Items do
		if item.Kind == "Line" then
			lineItem[item.Line] = item.Id
		end
	end
	local function dependsOn(id: string, target: string): boolean
		if id == target then
			return true
		end
		for _, req in Catalog.Get(id).Requires do
			if dependsOn(req, target) then
				return true
			end
		end
		return false
	end
	for _, item in Catalog.Items do
		if (item.Kind == "Dropper" or item.Kind == "Upgrader") and item.Line then
			truthy(dependsOn(item.Id, lineItem[item.Line]), item.Id .. " must require " .. lineItem[item.Line])
		end
	end
end)

test("Config passes and products are well formed", function()
	local orders = {}
	for key, info in Config.GamePasses do
		truthy(type(info.Id) == "number" and info.Name ~= "" and info.Icon ~= "", key)
		truthy(not orders["p" .. info.Order], "duplicate pass order " .. key)
		orders["p" .. info.Order] = true
	end
	for key, info in Config.Products do
		truthy(type(info.Id) == "number" and info.Name ~= "", key)
		truthy(info.IncomeMinutes or info.BoostSeconds, key .. " grants nothing")
	end
	for code in Codes do
		eq(Logic.NormalizeCode(code), code, "code keys must be upper-case alphanumerics")
	end
end)

---------------------------------------------------------------------------
-- Save data
---------------------------------------------------------------------------

test("NewData defaults", function()
	local d = Logic.NewData(1000)
	eq(d.Cash, 0)
	eq(d.Rebirths, 0)
	truthy(d.Owned.A_Line, "starts with conveyor A")
	eq(d.FirstJoin, 1000)
	eq(d.Settings.Music, true)
	eq(d.Funnel, 0)
end)

test("Reconcile repairs corrupt saves", function()
	local d = Logic.Reconcile({
		Cash = "lots",
		Bank = -50,
		TotalEarned = 0 / 0,
		Rebirths = 2.7,
		Owned = { A_Dropper1 = true, Bogus = true, A_Dropper2 = "yes" },
		Settings = { Music = "loud", Sounds = false },
		Stats = { Joins = 3, PlayTime = -1 },
		Receipts = { "a", 5, "b" },
		RedeemedCodes = { SLIME = true, BAD = 1 },
		Funnel = 6.5,
	}, 5)
	eq(d.Cash, 0)
	eq(d.Bank, 0)
	eq(d.TotalEarned, 0)
	eq(d.Rebirths, 2)
	truthy(d.Owned.A_Dropper1)
	eq(d.Owned.Bogus, nil)
	eq(d.Owned.A_Dropper2, nil)
	truthy(d.Owned.A_Line, "defaults kept")
	eq(d.Settings.Music, true)
	eq(d.Settings.Sounds, false)
	eq(d.Stats.Joins, 3)
	eq(d.Stats.PlayTime, 0)
	eq(#d.Receipts, 2)
	truthy(d.RedeemedCodes.SLIME)
	eq(d.RedeemedCodes.BAD, nil)
	eq(d.Funnel, 6)
	eq(Logic.Reconcile({ Funnel = -3 }, 1).Funnel, 0)
	eq(Logic.Reconcile(nil, 1).Cash, 0)
	eq(Logic.Reconcile("garbage", 1).Rebirths, 0)
end)

test("IsNewerSave spots saves from a newer version only", function()
	eq(Logic.IsNewerSave({ Version = Logic.DATA_VERSION + 1 }), true)
	eq(Logic.IsNewerSave({ Version = Logic.DATA_VERSION + 0.5 }), true)
	eq(Logic.IsNewerSave({ Version = Logic.DATA_VERSION }), false)
	eq(Logic.IsNewerSave({ Version = 0 }), false)
	eq(Logic.IsNewerSave({ Version = 0 / 0 }), false)
	eq(Logic.IsNewerSave({ Version = "9" }), false)
	eq(Logic.IsNewerSave({}), false)
	eq(Logic.IsNewerSave(nil), false)
	eq(Logic.IsNewerSave("garbage"), false)
	eq(Logic.IsNewerSave(Logic.NewData(1)), false)
	eq(Logic.IsNewerSave(Logic.Reconcile({ Version = 99 }, 1)), false)
end)

test("Reconcile keeps good values", function()
	local original = Logic.NewData(10)
	original.Cash = 1234.5
	original.Rebirths = 3
	original.Owned.A_Dropper1 = true
	original.DailyStreak = 4
	original.Funnel = 0x7F
	local d = Logic.Reconcile(original, 20)
	eq(d.Cash, 1234.5)
	eq(d.Rebirths, 3)
	truthy(d.Owned.A_Dropper1)
	eq(d.DailyStreak, 4)
	eq(d.Funnel, 0x7F)
end)

test("Reconcile keeps owed top-ups and drops broken ones", function()
	local good = { Passes = { "DoubleCash", "VIP" }, Amounts = { 200, 150, 300 }, Paid = 100, Label = "your daily reward", ToBank = false, Transaction = "TimedReward", Sku = "DailyReward" }
	local d = Logic.Reconcile({
		OfflineFrom = 1234,
		PendingTopUps = {
			good,
			"garbage",
			{ Passes = { "DoubleCash" }, Amounts = { 0 / 0 }, Paid = 1, Label = "x" }, -- not a number
			{ Passes = { "DoubleCash" }, Amounts = { 5, 6 }, Paid = 1, Label = "x" }, -- too many amounts
			{ Passes = { "NoSuchPass" }, Amounts = { 5 }, Paid = 1, Label = "x" },
			{ Passes = { "VIP", "VIP" }, Amounts = { 5, 5, 5 }, Paid = 1, Label = "x" }, -- the same pass twice
			{ Passes = {}, Amounts = {}, Paid = 1, Label = "x" },
			{ Passes = { "VIP" }, Amounts = { 5 }, Paid = -1, Label = "x" },
			{ Passes = { "VIP" }, Amounts = { 5 }, Paid = 1, Label = string.rep("x", 500) },
			{ Passes = { "NightShift" }, Amounts = { 7 }, Paid = 2, Label = "your offline earnings", ToBank = true, Sku = {} },
		},
	}, 5)
	eq(d.OfflineFrom, 1234)
	eq(#d.PendingTopUps, 2)
	local first, second = d.PendingTopUps[1], d.PendingTopUps[2]
	eq(first.Passes[2], "VIP")
	eq(first.Amounts[3], 300)
	eq(first.Paid, 100)
	eq(first.Label, "your daily reward")
	eq(first.ToBank, false)
	eq(first.Transaction, "TimedReward")
	eq(first.Sku, "DailyReward")
	eq(second.ToBank, true)
	eq(second.Transaction, nil)
	eq(second.Sku, nil)
	eq(#Logic.NewData(0).PendingTopUps, 0)
	eq(Logic.NewData(0).OfflineFrom, 0)
	eq(#Logic.Reconcile({ PendingTopUps = 7 }, 1).PendingTopUps, 0)
	eq(Logic.Reconcile({ OfflineFrom = -5 }, 1).OfflineFrom, 0)
	-- A save can't grow without bound: only the newest records are kept.
	local many = {}
	for i = 1, Logic.MAX_PENDING_TOPUPS + 15 do
		many[i] = { Passes = { "VIP" }, Amounts = { i }, Paid = 0, Label = "x" }
	end
	local kept = Logic.Reconcile({ PendingTopUps = many }, 1).PendingTopUps
	eq(#kept, Logic.MAX_PENDING_TOPUPS)
	eq(kept[#kept].Amounts[1], Logic.MAX_PENDING_TOPUPS + 15)
end)

---------------------------------------------------------------------------
-- Purchases & income
---------------------------------------------------------------------------

test("First purchases", function()
	local d = Logic.NewData(0)
	truthy(Logic.IsUnlocked(d, Catalog.Get("A_Dropper1")), "free dropper unlocked")
	eq(Logic.IsUnlocked(d, Catalog.Get("A_Dropper2")), false)
	eq(Logic.IsUnlocked(d, Catalog.Get("A_Line")), false, "default item has no button")
	truthy(Logic.TryPurchase(d, "A_Dropper1"))
	local ok, reason = Logic.TryPurchase(d, "A_Dropper2")
	eq(ok, false)
	eq(reason, "Not enough cash!")
	d.Cash = 15
	truthy(Logic.TryPurchase(d, "A_Dropper2"))
	eq(d.Cash, 0)
	local again = Logic.TryPurchase(d, "A_Dropper2")
	eq(again, false)
	eq(d.Stats.ItemsBought, 2)
	d.Cash = 1e12
	eq(Logic.TryPurchase(d, "C_Line"), false, "rebirth-gated item")
	eq(Logic.TryPurchase(d, "Nope"), false)
end)

test("Base income and line multipliers", function()
	local owned = Catalog.DefaultOwned()
	owned.A_Dropper1 = true
	local conveyors, generators = Logic.BaseIncome(owned)
	near(conveyors, 1)
	eq(generators, 0)
	owned.A_Upgrader1 = true
	conveyors = Logic.BaseIncome(owned)
	near(conveyors, 1.5)
	owned.SlimePump = true
	local _, gen = Logic.BaseIncome(owned)
	eq(gen, 1500)
	near(Logic.LineMultiplier(owned, "A"), 1.5)
	near(Logic.LineMultiplier(owned, "B"), 1)
end)

test("Multipliers stack correctly", function()
	local d = Logic.NewData(0)
	near(Logic.Multiplier(d, ctx(), true), 1)
	d.Rebirths = 2
	near(Logic.Multiplier(d, ctx(), true), 2)
	near(Logic.Multiplier(d, ctx({ DoubleCash = true }), true), 4)
	near(Logic.Multiplier(d, ctx({ VIP = true }), true), 2.4)
	near(Logic.Multiplier(d, ctx({ FriendsInServer = 3 }), true), 2.6)
	near(Logic.Multiplier(d, ctx({ FriendsInServer = 20 }), true), 3, nil, "friend bonus capped at +50%")
	near(Logic.Multiplier(d, ctx({ InGroup = true, Premium = true }), true), 2.4)
	d.BoostSeconds = 10
	near(Logic.Multiplier(d, ctx(), true), 4)
	near(Logic.Multiplier(d, ctx(), false), 2, nil, "boost excluded")
end)

test("Turbo droppers boost conveyors and generators", function()
	local d = Logic.NewData(0)
	d.Owned.A_Dropper1 = true
	d.Owned.SlimePump = true
	near(Logic.IncomePerSecond(d, ctx(), true), 1501)
	near(Logic.IncomePerSecond(d, ctx({ TurboDroppers = true }), true), 1501 * 1.5)
	-- With a complete factory too, where generators make most of the cash.
	for _, item in Catalog.Items do
		d.Owned[item.Id] = true
	end
	local plain = Logic.IncomePerSecond(d, ctx(), true)
	near(Logic.IncomePerSecond(d, ctx({ TurboDroppers = true }), true), plain * 1.5, 1e-6)
	eq(Config.GamePasses.TurboDroppers.Description, "+50% cash from all your machines. Faster droppers too!")
end)

test("Tick, bank and collecting", function()
	local d = Logic.NewData(0)
	d.Owned.A_Dropper1 = true
	local earned = Logic.Tick(d, ctx(), 2, false)
	near(earned, 2)
	near(d.Bank, 2)
	eq(d.Cash, 0)
	near(d.TotalEarned, 2)
	near(Logic.Collect(d), 2)
	near(d.Cash, 2)
	eq(d.Bank, 0)
	eq(Logic.Collect(d), 0)
	d.Bank = 5
	Logic.Tick(d, ctx(), 1, true)
	near(d.Cash, 8, nil, "auto collect empties bank and adds income")
	eq(d.Bank, 0)
	d.BoostSeconds = 1.5
	Logic.Tick(d, ctx(), 1, false)
	near(d.Bank, 2, nil, "boost doubles income")
	near(d.BoostSeconds, 0.5)
	Logic.Tick(d, ctx(), 1, false)
	eq(d.BoostSeconds, 0)
end)

test("Rebirth", function()
	local d = Logic.NewData(0)
	eq(Logic.RebirthPrice(0), 300000)
	d.Owned.A_Dropper1 = true
	d.Cash = 299999
	eq(Logic.Rebirth(d), false)
	d.Cash = 300000
	d.Bank = 50
	local ok, reason, result = Logic.Rebirth(d)
	truthy(ok)
	eq(reason, nil)
	eq(d.Rebirths, 1)
	eq(d.Cash, 0)
	eq(d.Bank, 0)
	eq(d.Owned.A_Dropper1, nil)
	truthy(d.Owned.A_Line)
	near(Logic.RebirthMultiplier(1), 1.5)
	truthy(Logic.IsUnlocked(d, Catalog.Get("A_Dropper1")))
	eq(result.Goo, Config.Lab.GooBase, "the first rebirth gives the base Goo")
	eq(result.StartCash, 0)
	eq(result.Kept, 0)
	eq(d.Goo, Config.Lab.GooBase)
end)

test("Rebirth prices: set for the first rebirths, then growing steadily", function()
	local econ = Config.Economy
	eq(Logic.RebirthPrice(0), econ.RebirthBasePrice)
	for r, price in econ.RebirthEarlyPrices do
		eq(Logic.RebirthPrice(r), price)
	end
	local early = #econ.RebirthEarlyPrices
	for r = 0, 60 do
		local price, nextPrice = Logic.RebirthPrice(r), Logic.RebirthPrice(r + 1)
		truthy(price == math.floor(price) and price > 0 and price < math.huge, "whole and finite at " .. r)
		truthy(nextPrice > price, "prices rise at rebirth " .. r)
		if r >= early then
			-- Past the set prices: the growth, times the rebirth multiplier's.
			local expected = econ.RebirthPriceGrowth * Logic.RebirthMultiplier(r + 1) / Logic.RebirthMultiplier(r)
			near(nextPrice / price, expected, 1e-6, "growth at rebirth " .. r)
		end
	end
	truthy(Logic.RebirthPrice(early + 1) / Logic.RebirthPrice(early) < 2, "no more price walls after the set prices")
end)

test("The third conveyor is cheap enough to pay off at Rebirth 1", function()
	local total = 0
	for _, item in Catalog.Items do
		if item.Line == "C" then
			total += item.Price
		end
	end
	truthy(total < Logic.RebirthPrice(1) / 3, "the whole line costs under a third of the next rebirth")
end)

---------------------------------------------------------------------------
-- The Slime Lab
---------------------------------------------------------------------------

test("Lab: upgrade costs and effects", function()
	for key, info in Config.Lab.Upgrades do
		truthy(info.Name ~= "" and info.Icon ~= "", key .. " has a name and an icon")
		truthy(info.BaseCost >= 1 and info.CostGrowth > 1 and info.Step > 0, key .. " has a cost that grows")
		eq(Logic.UpgradeCost(key, 0), info.BaseCost)
		for level = 0, 30 do
			local cost = Logic.UpgradeCost(key, level)
			truthy(cost == math.floor(cost) and cost >= 1, key .. " costs whole Goo")
			truthy(Logic.UpgradeCost(key, level + 1) > cost, key .. " costs more each level")
			truthy(Logic.UpgradeEffect(key, level + 1) > Logic.UpgradeEffect(key, level), key .. " does more each level")
		end
	end
	near(Logic.UpgradeEffect("CashBoost", 0), 1)
	near(Logic.UpgradeEffect("CashBoost", 2), 1.25 * 1.25)
	near(Logic.UpgradeEffect("DropperSpeed", 3), 1.3)
	near(Logic.UpgradeEffect("GooBoost", 2), 1.2)
	eq(Logic.UpgradeEffect("KeepDecor", 2), 8)
	eq(Logic.UpgradeEffect("Nope", 2), 0)
	eq(Logic.UpgradeCost("Nope", 0), math.huge)
end)

test("Lab: buying upgrades", function()
	local d = Logic.NewData(0)
	local ok, reason = Logic.TryBuyUpgrade(d, "CashBoost")
	eq(ok, false)
	eq(reason, "Not enough Goo! Rebirth to get more.")
	d.Goo = 11
	truthy(Logic.TryBuyUpgrade(d, "CashBoost"))
	eq(d.Goo, 6)
	eq(Logic.UpgradeLevel(d, "CashBoost"), 1)
	truthy(Logic.TryBuyUpgrade(d, "CashBoost"))
	eq(d.Goo, 0, "the second level costs 6")
	eq(Logic.TryBuyUpgrade(d, "CashBoost"), false)
	eq(Logic.UpgradeLevel(d, "CashBoost"), 2)
	-- Anything a client could send.
	for _, key in { "Nope", "", 5, true, {}, 0 / 0, "Upgrades", "__index" } do
		local bought, why = Logic.TryBuyUpgrade(d, key)
		eq(bought, false)
		eq(why, "That upgrade does not exist.")
	end
	eq(Logic.TryBuyUpgrade(d, nil), false)
	-- Top level.
	d.Goo = 1e9
	local top = Config.Lab.Upgrades.KeepDecor.MaxLevel
	for _ = 1, top do
		truthy(Logic.TryBuyUpgrade(d, "KeepDecor"))
	end
	local more, full = Logic.TryBuyUpgrade(d, "KeepDecor")
	eq(more, false)
	eq(full, "That upgrade is at its top level!")
	eq(Logic.UpgradeLevel(d, "KeepDecor"), top)
	-- Broken Goo never buys anything.
	d.Goo = 0 / 0
	eq(Logic.TryBuyUpgrade(d, "GooBoost"), false)
end)

test("Lab: upgrades change the income", function()
	local d = Logic.NewData(0)
	d.Owned.A_Dropper1 = true
	d.Owned.SlimePump = true
	near(Logic.IncomePerSecond(d, ctx(), true), 1501)
	d.Upgrades.DropperSpeed = 5
	near(Logic.IncomePerSecond(d, ctx(), true), 1501.5, nil, "Fast Drip speeds up droppers only")
	near(Logic.DropperSpeed(d), 1.5)
	d.Upgrades.CashBoost = 2
	near(Logic.Multiplier(d, ctx(), true), 1.5625)
	near(Logic.IncomePerSecond(d, ctx(), true), 1501.5 * 1.5625)
	near(Logic.IncomePerSecond(d, ctx({ DoubleCash = true }), true), 1501.5 * 1.5625 * 2, nil, "2x Cash still doubles it")
	near(Logic.RewardIncome(d, ctx()), 1501.5 * 1.5625, nil, "rewards follow the upgraded income")
end)

test("Lab: Goo from a rebirth grows with rebirths, spare cash and Goo Culture", function()
	local lab = Config.Lab
	local d = Logic.NewData(0)
	eq(Logic.RebirthGoo(d), lab.GooBase, "before the price is reached: what the rebirth will give")
	d.Cash = Logic.RebirthPrice(0)
	eq(Logic.RebirthGoo(d), lab.GooBase)
	d.Cash = Logic.RebirthPrice(0) * 4
	eq(Logic.RebirthGoo(d), lab.GooBase * 2, "4x the price doubles the Goo")
	d.Cash = Logic.RebirthPrice(0)
	d.Bank = Logic.RebirthPrice(0) * 8
	eq(Logic.RebirthGoo(d), lab.GooBase * 3, "cash on the collector pad counts too")
	d.Upgrades.GooBoost = 5
	eq(Logic.RebirthGoo(d), math.floor(lab.GooBase * 3 * 1.5 + 1e-6))
	local ok, _, result = Logic.Rebirth(d)
	truthy(ok)
	eq(result.Goo, math.floor(lab.GooBase * 3 * 1.5 + 1e-6), "the rebirth gives what was promised")
	eq(d.Goo, result.Goo)
	eq(d.Cash, 0)
	eq(d.Bank, 0)
	eq(Logic.UpgradeLevel(d, "GooBoost"), 5, "upgrades survive the rebirth")
	-- Later rebirths give more.
	d.Upgrades = {}
	local last = 0
	for r = 0, 40 do
		d.Rebirths = r
		d.Cash = Logic.RebirthPrice(r)
		d.Bank = 0
		local goo = Logic.RebirthGoo(d)
		truthy(goo > last, "more Goo at rebirth " .. r)
		last = goo
	end
	-- Broken numbers never give Goo (or errors).
	d.Cash = math.huge
	eq(Logic.RebirthGoo(d), 0)
	d.Cash = 0 / 0
	truthy(Logic.RebirthGoo(d) >= 0)
end)

test("Lab: Head Start and Slime-proof Decor", function()
	local d = Logic.NewData(0)
	d.Rebirths = 4
	local price = Logic.RebirthPrice(4)
	d.Cash = price
	for _, id in { "Floor", "Fence", "Lamps", "LeftWall", "RightWall", "A_Dropper1", "A_Upgrader1" } do
		d.Owned[id] = true
	end
	d.Upgrades.HeadStart = 3
	d.Upgrades.KeepDecor = 1
	local share = Config.Lab.Upgrades.HeadStart.Step * 3
	eq(Logic.HeadStartCash(d), math.floor(price * share))
	local earnedBefore = d.TotalEarned
	local ok, _, result = Logic.Rebirth(d)
	truthy(ok)
	eq(result.StartCash, math.floor(price * share))
	eq(d.Cash, result.StartCash, "the new factory starts with the Head Start cash")
	eq(d.TotalEarned, earnedBefore + result.StartCash)
	eq(result.Kept, 4)
	truthy(d.Owned.Floor and d.Owned.Fence and d.Owned.Lamps and d.Owned.LeftWall, "the four cheapest decorations stay")
	eq(d.Owned.RightWall, nil, "the fifth goes")
	eq(d.Owned.A_Dropper1, nil, "machines always go")
	eq(d.Owned.A_Upgrader1, nil)
	truthy(d.Owned.A_Line)
	truthy(Logic.IsUnlocked(d, Catalog.Get("A_Dropper1")), "and can be bought again")
	truthy(Logic.IsUnlocked(d, Catalog.Get("RightWall")), "the next decoration can be bought straight away")
	eq(Logic.IsUnlocked(d, Catalog.Get("Floor")), false, "kept decorations have no button")
	-- Every level of Slime-proof Decor together covers every decoration.
	local decor = 0
	for _, item in Catalog.Items do
		if item.Kind == "Decor" then
			decor += 1
		end
	end
	local info = Config.Lab.Upgrades.KeepDecor
	truthy(info.Step * info.MaxLevel >= decor, "the top level keeps every decoration")
	truthy(info.Step * (info.MaxLevel - 1) < decor, "and no level is wasted")
end)

test("Lab: saved, and repaired when corrupt", function()
	local fresh = Logic.NewData(0)
	eq(fresh.Goo, 0)
	eq(next(fresh.Upgrades), nil)
	local d = Logic.Reconcile({ Goo = 41.9, Upgrades = { CashBoost = 3, GooBoost = 2.9, KeepDecor = 99, HeadStart = -4, Bogus = 5 } }, 1)
	eq(d.Goo, 41)
	eq(d.Upgrades.CashBoost, 3)
	eq(d.Upgrades.GooBoost, 2)
	eq(d.Upgrades.KeepDecor, Config.Lab.Upgrades.KeepDecor.MaxLevel, "capped at the top level")
	eq(d.Upgrades.HeadStart, nil)
	eq(d.Upgrades.Bogus, nil)
	d = Logic.Reconcile({ Goo = "lots", Upgrades = { CashBoost = "max", DropperSpeed = 0 / 0, GooBoost = math.huge } }, 1)
	eq(d.Goo, 0)
	eq(next(d.Upgrades), nil)
	eq(Logic.Reconcile({ Goo = -5, Upgrades = "all" }, 1).Goo, 0)
	eq(next(Logic.Reconcile({ Upgrades = 7 }, 1).Upgrades), nil)
	-- An old save without the Lab loads with an empty one.
	d = Logic.Reconcile({ Cash = 5, Rebirths = 2 }, 1)
	eq(d.Goo, 0)
	eq(Logic.IncomePerSecond(d, ctx(), true), 0)
	near(Logic.Multiplier(d, ctx(), true), 2)
end)

test("Lab: IncomeBasis keeps the upgrades as they were", function()
	local d = Logic.NewData(0)
	d.Owned.A_Dropper1 = true
	d.Goo = 100
	local basis = Logic.IncomeBasis(d)
	local before = Logic.RewardIncome(d, ctx())
	truthy(Logic.TryBuyUpgrade(d, "CashBoost"))
	truthy(Logic.RewardIncome(d, ctx()) > before)
	eq(Logic.RewardIncome(basis, ctx()), before)
end)

---------------------------------------------------------------------------
-- Rewards
---------------------------------------------------------------------------

test("Daily rewards streak, cooldown, reset and boost", function()
	local d = Logic.NewData(0)
	local t = 1_000_000
	local ready, wait, day = Logic.DailyStatus(d, t)
	eq(ready, true)
	eq(wait, 0)
	eq(day, 1)
	local reward = Logic.ClaimDaily(d, t, 0)
	truthy(reward)
	local price = Logic.RebirthPrice(0)
	local day1 = Config.Daily.Rewards[1]
	eq(reward.Cash, math.floor(day1.FloorShare * price), "the floor for day 1")
	eq(d.Cash, reward.Cash)
	local again, reason = Logic.ClaimDaily(d, t + 60, 0)
	eq(again, nil)
	-- The wait is shown as the Daily window shows it (hours, not "1199 minutes").
	eq(reason, "Come back in 19h 59m!")
	ready, wait, day = Logic.DailyStatus(d, t + 3600)
	eq(ready, false)
	eq(wait, 19 * 3600)
	eq(day, 2)
	local r2 = Logic.ClaimDaily(d, t + 21 * 3600, 100)
	eq(r2.Cash, 100 * 5 * 60, "5 minutes of income on day 2")
	eq(d.DailyStreak, 2)
	-- The reward says how it was worked out (for topping it up later).
	local day2 = Config.Daily.Rewards[2]
	eq(r2.Size, day2)
	eq(r2.Rebirths, 0)
	eq(Logic.ReturnReward(r2.Size, 120, r2.Rebirths), 120 * 5 * 60)
	eq(Logic.ReturnReward(r2.Size, 0, r2.Rebirths), math.floor(day2.FloorShare * price))
	eq(Logic.ReturnReward(r2.Size, 1e9, r2.Rebirths), math.floor(day2.CapShare * price), "never more than its share")
	eq(Logic.DailyCash(2, 120, 0), 120 * 5 * 60)
	-- Miss more than 48h -> back to day 1.
	local _, _, dayAfterBreak = Logic.DailyStatus(d, t + 21 * 3600 + 49 * 3600)
	eq(dayAfterBreak, 1)
	-- Day 7 gives a boost, then the cycle repeats.
	local e = Logic.NewData(0)
	local time = t
	for _ = 1, 6 do
		Logic.ClaimDaily(e, time, 0)
		time += 21 * 3600
	end
	local r7 = Logic.ClaimDaily(e, time, 0)
	eq(r7.BoostSeconds, 15 * 60)
	truthy(e.BoostSeconds >= 15 * 60)
	time += 21 * 3600
	local _, _, wrapped = Logic.DailyStatus(e, time)
	eq(wrapped, 1)
end)

test("Codes", function()
	local d = Logic.NewData(0)
	local reward = Logic.RedeemCode(d, "  slime ", 0, 10, Codes)
	truthy(reward, "case/whitespace insensitive")
	eq(reward.Cash, 3000, "5 minutes of $10/s")
	eq(reward.Size, Codes.SLIME)
	-- A code is kept between its shares of the next rebirth's price too.
	local rich = Logic.NewData(0)
	rich.Rebirths = 2
	eq(Logic.RedeemCode(rich, "SLIME", 0, 1e9, Codes).Cash, math.floor(Codes.SLIME.CapShare * Logic.RebirthPrice(2)))
	eq(Logic.RedeemCode(rich, "RELEASE", 0, 0, Codes).Cash, math.floor(Codes.RELEASE.FloorShare * Logic.RebirthPrice(2)))
	-- (a code can still give a fixed amount of cash)
	eq(Logic.RedeemCode(rich, "FIXED", 0, 1e9, { FIXED = { Minimum = 500 } }).Cash, 500)
	local again, reason = Logic.RedeemCode(d, "SLIME", 0, 10, Codes)
	eq(again, nil)
	eq(reason, "You already used this code.")
	eq(Logic.RedeemCode(d, "NOPE", 0, 10, Codes), nil)
	eq(Logic.RedeemCode(d, 42, 0, 10, Codes), nil)
	eq(Logic.RedeemCode(d, string.rep("A", 100), 0, 10, Codes), nil)
	eq(Logic.RedeemCode(d, "drop table;", 0, 10, Codes), nil)
	local boost = Logic.RedeemCode(d, "gooey", 0, 10, Codes)
	eq(boost.BoostSeconds, 600)
	eq(boost.Cash, 0)
	eq(d.BoostSeconds, 600)
	local withOld = table.clone(Codes)
	withOld.OLDCODE = { Minimum = 5, ExpiresAt = 100 }
	local _, expired = Logic.RedeemCode(d, "oldcode", 200, 10, withOld)
	eq(expired, "That code has expired.")
	-- Codes stay on the server: the shared config (sent to every player) has none.
	eq((Config :: any).Codes, nil)
end)

test("Offline earnings", function()
	eq(Logic.OfflineEarnings(0, 1000, 10, false, 0), 0, "never saved before")
	local seen = 1000
	eq(Logic.OfflineEarnings(seen, 1060, 10, false, 0), 0, "too short")
	local amount, seconds = Logic.OfflineEarnings(seen, 1000 + 3600, 10, false, 0)
	eq(seconds, 3600)
	eq(amount, math.floor(10 * 3600 * 0.25))
	local capped, cappedSeconds = Logic.OfflineEarnings(seen, 1000 + 10 * 3600, 10, false, 0)
	eq(cappedSeconds, 2 * 3600)
	eq(capped, math.floor(10 * 7200 * 0.25))
	local night = Logic.OfflineEarnings(seen, 1000 + 10 * 3600, 10, true, 0)
	eq(night, math.floor(10 * 36000 * 0.6))
	local _, nightCap = Logic.OfflineEarnings(seen, 1000 + 30 * 3600, 10, true, 0)
	eq(nightCap, 12 * 3600)
	eq(Logic.OfflineEarnings(seen, 900, 10, true, 0), 0, "clock skew never pays negative")
end)

test("Offline earnings stay between two shares of the next rebirth", function()
	local cfg = Config.Offline
	local seen = 1000
	for _, rebirths in { 0, 1, 4 } do
		local price = Logic.RebirthPrice(rebirths)
		-- A big factory: a night away is worth 40% of the rebirth, not dozens of rebirths.
		local night = Logic.OfflineEarnings(seen, seen + 16 * 3600, 1e9, false, rebirths)
		near(night, cfg.CapSharePerHour * cfg.FreeMaxHours * price, 1e-6)
		near(night / price, 0.4, 1e-6)
		-- Night Shift: more hours, so more, but a few rebirths at most.
		local shift = Logic.OfflineEarnings(seen, seen + 16 * 3600, 1e9, true, rebirths)
		near(shift, cfg.CapSharePerHour * cfg.NightShiftMaxHours * price, 1e-6)
		truthy(shift > night and shift <= 3 * price)
		-- No factory at all: a small floor.
		local floor = Logic.OfflineEarnings(seen, seen + 16 * 3600, 0, false, rebirths)
		near(floor, cfg.FloorSharePerHour * cfg.FreeMaxHours * price, 1e-6)
		-- Both limits grow with the time away.
		local short = Logic.OfflineEarnings(seen, seen + 600, 1e9, false, rebirths)
		near(short, math.floor(cfg.CapSharePerHour * price / 6), 1e-6) -- (paid in whole dollars)
		-- Night Shift never pays less than going without it.
		for _, income in { 0, 1, 50, 2000, 1e9 } do
			for _, away in { 120, 3600, 7200, 5 * 3600, 20 * 3600 } do
				local free = Logic.OfflineEarnings(seen, seen + away, income, false, rebirths)
				local withPass = Logic.OfflineEarnings(seen, seen + away, income, true, rebirths)
				truthy(withPass >= free, "Night Shift pays at least as much")
			end
		end
	end
	eq(Logic.OfflineEarnings(seen, seen + 3600, 0 / 0, false, 0), math.floor(cfg.FloorSharePerHour * 300000))
end)

-- A full factory at this rebirth level.
local function fullFactory(rebirths: number): any
	local d = Logic.NewData(0)
	d.Rebirths = rebirths
	for _, item in Catalog.Items do
		if item.MinRebirth <= rebirths then
			d.Owned[item.Id] = true
		end
	end
	return d
end

test("Rewards for coming back are worth having right after a rebirth", function()
	local c = ctx()
	for _, rebirths in { 0, 1, 3 } do
		local d = fullFactory(rebirths)
		local before = Logic.ReturnIncome(d, c)
		eq(before, Logic.RewardIncome(d, c), "a growing factory is its own best")
		d.Cash = Logic.RebirthPrice(rebirths)
		truthy(Logic.Rebirth(d))
		-- The new factory makes nothing yet...
		eq(Logic.RewardIncome(d, c), 0)
		eq(Logic.CashPackAmount(Config.Products.CashSmall, Logic.RewardIncome(d, c)), Config.Products.CashSmall.Minimum, "cash packs are not changed")
		-- ...but rewards are sized from the factory of the rebirth before.
		local income = Logic.ReturnIncome(d, c)
		truthy(income > before, "the old factory, at the new rebirth multiplier")
		local price = Logic.RebirthPrice(d.Rebirths)
		local offline = Logic.OfflineEarnings(1000, 1000 + 16 * 3600, income, false, d.Rebirths)
		truthy(offline >= 0.15 * price and offline <= 0.4 * price + 1, "a night away: 15-40% of the next rebirth")
		d.DailyStreak = 1
		d.LastDailyClaim = 1000
		local daily = Logic.ClaimDaily(d, 1000 + 21 * 3600, income)
		truthy(daily.Cash >= 0.05 * price and daily.Cash <= 0.15 * price + 1, "day 2: a real step towards the rebirth")
		-- Buying the factory back never lowers them.
		d.Owned.A_Dropper1 = true
		eq(Logic.ReturnIncome(d, c), income)
		-- Passes still count.
		near(Logic.ReturnIncome(d, ctx({ DoubleCash = true })), 2 * income)
		-- The copy rewards are topped up from keeps its factory.
		local basis = Logic.ReturnBasis(d)
		d.Cash = Logic.RebirthPrice(d.Rebirths)
		truthy(Logic.Rebirth(d))
		eq(Logic.RewardIncome(basis, c), income)
	end
	-- Day 7 is worth about a rebirth; the week together, a few.
	local week = 0
	for day, def in Config.Daily.Rewards do
		truthy(def.FloorShare > 0 and def.FloorShare < def.CapShare and def.CapShare <= 1, "day " .. day .. " shares")
		week += def.CapShare
	end
	eq(Config.Daily.Rewards[7].CapShare, 1)
	truthy(week <= 3.5, "a week of daily rewards is worth a few rebirths at most")
	-- The saved factory survives a save and load, and garbage is dropped.
	local saved = Logic.Reconcile({ LastFactory = { A_Dropper1 = true, Bogus = true, A_Dropper2 = 1 }, BadgesOwed = { FullFactory = true, Nope = true, Welcome = "yes" } }, 5)
	eq(saved.LastFactory.A_Dropper1, true)
	eq(saved.LastFactory.Bogus, nil)
	eq(saved.LastFactory.A_Dropper2, nil)
	eq(saved.BadgesOwed.FullFactory, true)
	eq(saved.BadgesOwed.Nope, nil)
	eq(saved.BadgesOwed.Welcome, nil)
	eq(next(Logic.Reconcile({ LastFactory = "junk", BadgesOwed = 5 }, 5).LastFactory), nil)
	eq(next(Logic.NewData(0).LastFactory), nil)
end)

-- What an hour is worth to a player who stays, and to one who leaves and
-- rejoins over and over: `play` seconds in the game (opening the free gifts
-- that open in that time), then `away` seconds out of it.
local function hourOfStaying(income: number, rebirths: number): (number, number)
	local gifts = 0
	for index, def in Config.Gifts do
		if def.Minutes <= 60 then
			gifts += Logic.GiftCash(index, income, rebirths)
		end
	end
	return gifts, income * 3600
end

local function hourOfRejoining(income: number, rebirths: number, play: number, away: number, nightShift: boolean): number
	local total, t = 0, 0
	while t + play + away <= 3600 do
		for index, def in Config.Gifts do
			if def.Minutes * 60 <= play then
				total += Logic.GiftCash(index, income, rebirths)
			end
		end
		total += income * play
		total += (Logic.OfflineEarnings(1000, 1000 + away, income, nightShift, rebirths))
		t += play + away
	end
	return total
end

test("Leaving and rejoining over and over earns less than staying", function()
	local minAway = Config.Offline.MinSecondsAway
	for _, rebirths in { 0, 1, 3, 6 } do
		local price = Logic.RebirthPrice(rebirths)
		-- From no factory at all (where only the floors pay) to a huge one
		-- (where only the caps do).
		for _, income in { 0, price * 1e-7, price * 1e-5, price * 2e-4, price * 1e-3, price * 0.02, price } do
			local gifts, earned = hourOfStaying(income, rebirths)
			local staying = gifts + earned
			for _, nightShift in { false, true } do
				for _, play in { 1, 30, 121, 301, 601, 901, 1201, 1801, 2701 } do
					for _, away in { 1, minAway - 1, minAway, 300, 900 } do
						local rejoining = hourOfRejoining(income, rebirths, play, away, nightShift)
						truthy(
							rejoining < staying,
							string.format(
								"R%d, $%.3g/s: playing %ds and leaving for %ds earns %.6g an hour; staying earns %.6g",
								rebirths,
								income,
								play,
								away,
								rejoining,
								staying
							)
						)
					end
				end
				-- Away the whole hour, in one go or in many short trips: less
				-- than the free gifts alone pay for staying.
				local once = Logic.OfflineEarnings(1000, 1000 + 3600, income, nightShift, rebirths)
				local trips = 0
				for _ = 1, 3600 / minAway do
					trips += (Logic.OfflineEarnings(1000, 1000 + minAway, income, nightShift, rebirths))
				end
				truthy(trips <= once, "many short trips away pay no more than one long one")
				truthy(once < staying, "an hour away pays less than an hour of playing")
			end
			-- Gifts alone: opening the first ones again and again never beats
			-- staying for the later ones.
			for _, play in { 121, 301, 601, 1201, 1801, 2701 } do
				local again = 0
				for _ = 1, 3600 // play do
					for index, def in Config.Gifts do
						if def.Minutes * 60 <= play then
							again += Logic.GiftCash(index, income, rebirths)
						end
					end
				end
				truthy(again < gifts, string.format("rejoining every %ds for the first gifts pays %d; staying pays %d", play, again, gifts))
			end
		end
		-- With no factory, only the floors pay: an hour away is worth less
		-- than the gifts for an hour of play.
		local floorGifts = hourOfStaying(0, rebirths)
		truthy(Config.Offline.FloorSharePerHour * price < floorGifts, "the offline floor is below the gift floors")
	end
end)

---------------------------------------------------------------------------
-- Scheduled events, referrals and the leaderboard's numbers
---------------------------------------------------------------------------

test("Scheduled events: before, during and after", function()
	local events = {
		{ Name = "Slime Weekend", StartsAt = 1000, EndsAt = 2000, CashMultiplier = 2 },
		{ Name = "Late Show", StartsAt = 5000, EndsAt = 5600, CashMultiplier = 3 },
	}
	eq(Logic.ActiveEvent(999, events), nil, "before")
	eq(Logic.ActiveEvent(1000, events), events[1], "from the first second")
	eq(Logic.ActiveEvent(1999, events), events[1], "to the last second")
	eq(Logic.ActiveEvent(2000, events), nil, "after")
	eq(Logic.ActiveEvent(5300, events), events[2])
	eq(Logic.ActiveEvent(1500), nil, "no events are planned by default")
	eq(#Config.Events, 0)

	-- The teaser: the next event, from a day before it starts.
	eq(Logic.UpcomingEvent(1000 - 86401, 86400, events), nil)
	eq(Logic.UpcomingEvent(1000 - 86400, 86400, events), events[1])
	eq(Logic.UpcomingEvent(999, 86400, events), events[1])
	eq(Logic.UpcomingEvent(1000, 86400, events), events[2], "(once it runs, the one after it)")
	eq(Logic.UpcomingEvent(5000, 86400, events), nil)

	-- The income follows the event; rewards sized by income do not.
	local d = Logic.NewData(0)
	d.Owned.A_Dropper1 = true
	local c = ctx()
	local base = Logic.IncomePerSecond(d, c, true)
	truthy(base > 0)
	for _, case in { { 999, 1 }, { 1000, 2 }, { 1999, 2 }, { 2000, 1 }, { 5000, 3 }, { 5600, 1 } } do
		local event = Logic.ActiveEvent(case[1], events)
		c.EventMultiplier = if event then event.CashMultiplier else 1
		near(Logic.IncomePerSecond(d, c, true), base * case[2], nil, "income at " .. case[1])
		near(Logic.Multiplier(d, c, true), case[2], nil, "multiplier at " .. case[1])
		near(Logic.RewardIncome(d, c), base, nil, "reward income at " .. case[1])
		local bank = d.Bank
		Logic.Tick(d, c, 1, false)
		near(d.Bank - bank, base * case[2], nil, "a tick at " .. case[1])
	end
	-- It stacks with the 2x boost.
	c.EventMultiplier = 2
	d.BoostSeconds = 60
	near(Logic.Multiplier(d, c, true), 4)
	near(Logic.RewardIncome(d, c), base)
end)

test("Scheduled events: broken entries are named and skipped", function()
	eq(Logic.EventProblem({ Name = "Ok", StartsAt = 10, EndsAt = 20, CashMultiplier = 2 }), nil)
	local backwards = { Name = "Backwards", StartsAt = 20, EndsAt = 10, CashMultiplier = 2 }
	eq(Logic.EventProblem(backwards), "EndsAt must be after StartsAt")
	truthy(Logic.EventProblem({ Name = "Same", StartsAt = 20, EndsAt = 20, CashMultiplier = 2 }))
	truthy(Logic.EventProblem({ Name = "", StartsAt = 10, EndsAt = 20, CashMultiplier = 2 }))
	truthy(Logic.EventProblem({ Name = "Text", StartsAt = "10", EndsAt = 20, CashMultiplier = 2 }))
	truthy(Logic.EventProblem({ Name = "Half", StartsAt = 10, EndsAt = 20, CashMultiplier = 0.5 }))
	truthy(Logic.EventProblem({ Name = "Huge", StartsAt = 10, EndsAt = 20, CashMultiplier = math.huge }))
	truthy(Logic.EventProblem({ Name = "NaN", StartsAt = 0 / 0, EndsAt = 20, CashMultiplier = 2 }))
	truthy(Logic.EventProblem({ Name = "None", StartsAt = 10, EndsAt = 20 }))
	truthy(Logic.EventProblem("Slime Weekend"))
	local events: any = { backwards, "junk", { Name = "Good", StartsAt = 0, EndsAt = 100, CashMultiplier = 2 } }
	eq(Logic.ActiveEvent(15, events), events[3], "a broken entry never runs")
	eq(Logic.UpcomingEvent(-5, 100, events), events[3])
	-- Overlapping events don't stack: the bigger one wins.
	table.insert(events, { Name = "Bigger", StartsAt = 10, EndsAt = 50, CashMultiplier = 3 })
	eq(Logic.ActiveEvent(15, events).Name, "Bigger")
	eq(Logic.ActiveEvent(60, events).Name, "Good")
end)

test("Referrals: who invited, the milestone and the cap", function()
	eq(Logic.ReferrerFrom({ ReferredByPlayerId = 123 }, 55), 123)
	eq(Logic.ReferrerFrom({ ReferredByPlayerId = 0 }, 55), 0)
	eq(Logic.ReferrerFrom({ ReferredByPlayerId = 55 }, 55), 0, "a self-referral")
	eq(Logic.ReferrerFrom({ ReferredByPlayerId = -4 }, 55), 0)
	eq(Logic.ReferrerFrom({ ReferredByPlayerId = 1.5 }, 55), 0)
	eq(Logic.ReferrerFrom({ ReferredByPlayerId = 0 / 0 }, 55), 0)
	eq(Logic.ReferrerFrom({ ReferredByPlayerId = math.huge }, 55), 0)
	eq(Logic.ReferrerFrom({ ReferredByPlayerId = "123" }, 55), 0)
	eq(Logic.ReferrerFrom({}, 55), 0)
	eq(Logic.ReferrerFrom(nil, 55), 0)

	local d = Logic.NewData(0)
	eq(Logic.ReferralMilestone(d), false, "joining is not enough")
	truthy(Logic.TryPurchase(d, "A_Dropper1"))
	eq(Logic.ReferralMilestone(d), false, "nor is the free dropper")
	d.Cash = 1e6
	local paidFor = nil
	for _, item in Logic.UnlockedItems(d) do
		if item.Price > 0 then
			paidFor = item
			break
		end
	end
	truthy(Logic.TryPurchase(d, paidFor.Id))
	eq(Logic.ReferralMilestone(d), true, "the first machine paid for")
	local reborn = Logic.NewData(0)
	reborn.Rebirths = 1
	eq(Logic.ReferralMilestone(reborn), true)

	-- The inviter: a boost for each friend, up to the cap, ever.
	local cfg = Config.Referral
	local inviter = Logic.NewData(0)
	eq(Logic.PayReferrals(inviter, 1), 1)
	eq(inviter.BoostSeconds, cfg.InviterBoostSeconds)
	eq(Logic.PayReferrals(inviter, 0), 0)
	eq(Logic.PayReferrals(inviter, -3), 0)
	eq(Logic.PayReferrals(inviter, 100), cfg.MaxRewards - 1, "the cap")
	eq(inviter.Referral.Rewards, cfg.MaxRewards)
	eq(inviter.BoostSeconds, cfg.MaxRewards * cfg.InviterBoostSeconds)
	eq(Logic.PayReferrals(inviter, 1), 0, "nothing past the cap")
	eq(inviter.BoostSeconds, cfg.MaxRewards * cfg.InviterBoostSeconds)
end)

test("Referrals are saved, and garbage in a save is repaired", function()
	local fresh = Logic.NewData(0)
	eq(fresh.Referral.By, 0)
	eq(fresh.Referral.Welcomed, false)
	eq(fresh.Referral.Credited, false)
	eq(fresh.Referral.Rewards, 0)
	local kept = Logic.Reconcile({ Referral = { By = 77, Welcomed = true, Credited = true, Rewards = 3 } }, 0)
	eq(kept.Referral.By, 77)
	eq(kept.Referral.Welcomed, true)
	eq(kept.Referral.Credited, true)
	eq(kept.Referral.Rewards, 3)
	for _, junk in { "x", 5, true, {}, { By = "7", Welcomed = 1, Credited = "yes", Rewards = -2 }, { By = 0 / 0, Rewards = math.huge } } do
		local d = Logic.Reconcile({ Referral = junk }, 0)
		eq(d.Referral.By, 0)
		eq(d.Referral.Welcomed, false)
		eq(d.Referral.Credited, false)
		eq(d.Referral.Rewards, 0)
	end
	eq(Logic.Reconcile({}, 0).Referral.By, 0, "(a save from before referrals)")
end)

test("Leaderboard earnings come back as the amount that went in", function()
	-- Round amounts used to come back a hair short: "$999" for $1,000.
	local expected = { [1000] = "$1K", [1e6] = "$1M", [1e9] = "$1B", [1e12] = "$1T", [1e15] = "$1Qa" }
	for exponent = 0, 33 do
		local amount = 10 ^ exponent
		local shown = Logic.DecodeEarned(Logic.EncodeEarned(amount))
		eq(Format.Money(shown), Format.Money(amount), "10^" .. exponent)
		if expected[amount] then
			eq(Format.Money(shown), expected[amount])
		end
		-- Also what an older server stored (rounded down).
		local old = math.floor(math.log10(amount + 1) * 1e7)
		eq(Format.Money(Logic.DecodeEarned(old)), Format.Money(amount), "10^" .. exponent .. " stored rounded down")
	end
	for _, amount in { 1, 5, 12, 999, 1234, 1500, 2500, 12_300, 250_000, 999_000, 1_230_000, 15_600_000, 7.5e8, 3.21e14 } do
		eq(Format.Money(Logic.DecodeEarned(Logic.EncodeEarned(amount))), Format.Money(amount), tostring(amount))
	end
	-- Never off by more than the 6 digits it keeps, and the order is kept.
	local last = -1
	for i = 0, 400 do
		local amount = 1.37 ^ (i / 2)
		local encoded = Logic.EncodeEarned(amount)
		truthy(encoded % 1 == 0 and encoded >= last, "an integer that never goes down")
		last = encoded
		near(Logic.DecodeEarned(encoded), amount, 6e-6)
	end
	eq(Logic.EncodeEarned(0), 0)
	eq(Logic.DecodeEarned(0), 0)
	eq(Logic.EncodeEarned(-5), 0)
	eq(Logic.EncodeEarned(0 / 0), 0)
	eq(Logic.EncodeEarned(math.huge), 0)
end)

test("Receipts are idempotent and bounded", function()
	local d = Logic.NewData(0)
	Logic.RecordReceipt(d, "r1")
	Logic.RecordReceipt(d, "r1")
	eq(#d.Receipts, 1)
	truthy(Logic.HasReceipt(d, "r1"))
	for i = 1, 80 do
		Logic.RecordReceipt(d, "x" .. tostring(i))
	end
	eq(#d.Receipts, Config.Data.MaxReceiptsKept)
	eq(Logic.HasReceipt(d, "r1"), false, "oldest dropped")
	truthy(Logic.HasReceipt(d, "x80"))
	Logic.ForgetReceipt(d, "x80")
	eq(Logic.HasReceipt(d, "x80"), false)
end)

test("Cash packs scale with income but respect minimums", function()
	local small = Config.Products.CashSmall
	eq(Logic.CashPackAmount(small, 0), 1000)
	eq(Logic.CashPackAmount(small, 100), 60000)
	local boost = Config.Products.Boost30
	eq(Logic.CashPackAmount(boost, 100), 0)
end)

test("Cash packs say how far they go towards the next rebirth", function()
	eq(Format.RebirthCover(1000, 300000), "Less than 1% of your next rebirth")
	eq(Format.RebirthCover(3000, 300000), "Covers 1% of your next rebirth")
	eq(Format.RebirthCover(27000, 300000), "Covers 9% of your next rebirth")
	eq(Format.RebirthCover(132000, 300000), "Covers 40% of your next rebirth", "rounded down to a step of 5%")
	eq(Format.RebirthCover(299999, 300000), "Covers 95% of your next rebirth", "never rounded up to a whole rebirth")
	eq(Format.RebirthCover(300000, 300000), "Covers 100% of your next rebirth")
	eq(Format.RebirthCover(300001, 300000), "More than your next rebirth")
	eq(Format.RebirthCover(0, 300000), "")
	eq(Format.RebirthCover(1000, 0), "", "no rebirth price known yet")
	eq(Format.RebirthCover(0 / 0, 300000), "")
	eq(Format.Translatable(Format.RebirthCover(132000, 300000)), true)
end)

test("The Starter Pack is offered late, once, and survives a bad save", function()
	local pack = Config.Products.StarterPack
	truthy(pack.OneTime and pack.BoostSeconds == 30 * 60 and (pack.Minimum or 0) >= 10000, "what the Starter Pack holds")
	eq(pack.IncomeMinutes, Config.Products.CashSmall.IncomeMinutes, "its cash is a Bucket's worth of income")
	for key, info in Config.Products do
		truthy(key == "StarterPack" or not info.OneTime, key .. " is not a one-time product")
	end
	local d = Logic.NewData(0)
	eq(d.StarterPack, false)
	eq(Logic.StarterPackOffered(d), false, "not to a brand-new player")
	d.Stats.PlayTime = Config.Offers.StarterPackMinutes * 60
	eq(Logic.StarterPackOffered(d), true, "after 15 minutes of play")
	d.Stats.PlayTime = 0
	d.Rebirths = 1
	eq(Logic.StarterPackOffered(d), true, "or after the first rebirth")
	d.StarterPack = true
	eq(Logic.StarterPackOffered(d), false, "never once bought")
	eq(Logic.Reconcile({ StarterPack = true }, 0).StarterPack, true)
	for _, garbage in { "yes", 1, {}, 0 / 0 } do
		eq(Logic.Reconcile({ StarterPack = garbage }, 0).StarterPack, false, "garbage is not a purchase")
	end
	eq(Logic.Reconcile({}, 0).StarterPack, false, "an older save")
end)

test("Monetization settings keep to Roblox's rules", function()
	-- A video ad's reward must be a product the shop also sells, and must not
	-- unbalance the economy: no more than a third of the income it stands for.
	local reward = Config.Products[Config.Ads.Reward]
	truthy(reward and reward.IncomeMinutes and not reward.OneTime, "the ad reward is a cash pack")
	truthy(Config.Ads.CooldownSeconds >= 3 * reward.IncomeMinutes * 60, "an ad's cash is at most a third of the income in its wait")
	-- A free gift opens when a visit reaches 10 minutes, the play time Roblox's
	-- Daily Engagement Reward counts. (The biggest ones still come later, so
	-- staying beats rejoining for the early gifts again.)
	local atTen = false
	for _, gift in Config.Gifts do
		atTen = atTen or gift.Minutes == 10
	end
	truthy(atTen, "a gift opens at 10 minutes")
	-- VIP gives the least cash of the cash passes, so it isn't the dearest.
	truthy(Config.GamePasses.VIP.SuggestedPrice < Config.GamePasses.DoubleCash.SuggestedPrice, "VIP costs less than 2x Cash")
	truthy(Config.Offers.MinMinutesPlayed >= 5, "no offers in the first 5 minutes")
end)

test("Badges", function()
	local d = Logic.NewData(0)
	truthy(Logic.BadgeEarned("Welcome", d))
	eq(Logic.BadgeEarned("FirstRebirth", d), false)
	d.Rebirths = 1
	truthy(Logic.BadgeEarned("FirstRebirth", d))
	eq(Logic.BadgeEarned("Rebirth5", d), false)
	d.TotalEarned = 1_000_000
	truthy(Logic.BadgeEarned("Millionaire", d))
	eq(Logic.BadgeEarned("FullFactory", d), Logic.OwnsEverything(d))
	eq(Logic.BadgeEarned("Nope", d), false)
	-- Every badge in Config has a milestone (a typo would never be awarded).
	local e = Logic.NewData(0)
	e.Rebirths = 99
	e.TotalEarned = math.huge
	for _, item in Catalog.Items do
		e.Owned[item.Id] = true
	end
	for key, info in Config.Badges do
		truthy(Logic.BadgeEarned(key, e), key .. " can be earned")
		eq(type(info.Id), "number")
		truthy(#info.Name > 0 and #info.Name <= 50, key .. " name length")
		truthy(#info.Description > 0 and #info.Description <= 1000, key .. " description length")
	end
end)

test("Free gifts", function()
	local d = Logic.NewData(0)
	local claimed = {}
	local first = Config.Gifts[1]
	-- Not open yet, then open; worth minutes of income, at least the minimum.
	local early, reason = Logic.ClaimGift(d, claimed, 1, first.Minutes * 60 - 1, 10)
	eq(early, nil)
	truthy(reason and string.find(reason, "1 s", 1, true), reason)
	local ready, nextWait = Logic.GiftStatus(claimed, first.Minutes * 60 - 30)
	eq(ready, 0)
	eq(nextWait, 30)
	local reward = Logic.ClaimGift(d, claimed, 1, first.Minutes * 60, 0)
	truthy(reward)
	local floor = math.floor(first.FloorShare * Logic.RebirthPrice(0))
	eq((reward :: any).Cash, floor)
	eq(d.Cash, floor)
	truthy(claimed[1])
	local again, againReason = Logic.ClaimGift(d, claimed, 1, 99999, 0)
	eq(again, nil)
	truthy(againReason and string.find(againReason, "already", 1, true))
	-- A bigger factory gets minutes of its income, up to the gift's share
	-- of the next rebirth.
	local better = Logic.ClaimGift(d, {}, 1, 99999, 10)
	eq((better :: any).Cash, math.floor(10 * (first.IncomeMinutes :: number) * 60))
	local rich = Logic.ClaimGift(d, {}, 1, 99999, 1e6)
	eq((rich :: any).Cash, math.floor(first.CapShare * Logic.RebirthPrice(0)))
	-- Made-up gifts are refused.
	for _, bad in { 0, -1, 1.5, "1", 99, math.huge, 0 / 0 } do
		eq((Logic.ClaimGift(d, {}, bad :: any, 99999, 10)), nil)
	end
	-- Gifts open in order, each with something in it, and a boost is added.
	local last = 0
	for index, def in Config.Gifts do
		truthy(def.Minutes > last, "gift " .. index .. " opens after the one before")
		last = def.Minutes
		truthy((def.IncomeMinutes or 0) > 0 or (def.BoostSeconds or 0) > 0, "gift " .. index .. " gives something")
		if def.IncomeMinutes then
			truthy((def.FloorShare or 0) > 0, "gift " .. index .. " has a floor")
			truthy((def.CapShare or 0) > (def.FloorShare or 0), "gift " .. index .. " has a cap above it")
		end
	end
	local all = {}
	local e = Logic.NewData(0)
	for index in Config.Gifts do
		truthy(Logic.ClaimGift(e, all, index, last * 60, 5))
	end
	local boosts = 0
	for _, def in Config.Gifts do
		boosts += def.BoostSeconds or 0
	end
	eq(e.BoostSeconds, boosts)
	eq(select(1, Logic.GiftStatus(all, last * 60)), 0)
	eq(select(2, Logic.GiftStatus(all, last * 60)), math.huge)
end)

test("IncomeBasis keeps the income as it was after buying more", function()
	local d = Logic.NewData(0)
	d.Owned.A_Dropper1 = true
	d.Cash = 1e15
	local ctx = Logic.NewContext()
	local basis = Logic.IncomeBasis(d)
	local before = Logic.RewardIncome(basis, ctx)
	-- Buying changes the save in place; the snapshot must not follow it.
	local bought = 0
	for _ = 1, 10 do -- items unlock in turn
		for _, item in Catalog.Items do
			if Logic.TryPurchase(d, item.Id) then
				bought += 1
			end
		end
	end
	truthy(bought > 0, "something was bought")
	truthy(Logic.RewardIncome(d, ctx) > before, "the factory earns more now")
	eq(Logic.RewardIncome(basis, ctx), before)
end)

test("IncomeBasis keeps the income as it was", function()
	local d = Logic.NewData(0)
	d.Owned.A_Dropper1 = true
	d.Rebirths = 2
	local ctx = Logic.NewContext()
	local before = Logic.RewardIncome(d, ctx)
	local basis = Logic.IncomeBasis(d)
	d.Cash = Logic.RebirthPrice(d.Rebirths)
	truthy(Logic.Rebirth(d))
	truthy(Logic.RewardIncome(d, ctx) ~= before, "(the rebirth changed the income)")
	eq(Logic.RewardIncome(basis, ctx), before)
	eq(basis.Rebirths, 2)
	eq(basis.Owned.A_Dropper1, true)
end)

---------------------------------------------------------------------------
-- Whole-game simulation: a bot plays through four rebirths using only the
-- real rules. Catches dead ends and broken pacing.
---------------------------------------------------------------------------

local milestones: { [string]: number } = {}

local function playUntilRebirth(d: any, c: any, collectEvery: number): (number, number)
	local t = 0
	local boughtAll = nil
	while t < 6 * 3600 do
		Logic.Tick(d, c, 1, false)
		t += 1
		if t % collectEvery == 0 then
			Logic.Collect(d)
		end
		-- Buy the cheapest unlocked item we can afford (repeat until none).
		while true do
			local best = nil
			for _, item in Logic.UnlockedItems(d) do
				if item.Price <= d.Cash and (best == nil or item.Price < best.Price) then
					best = item
				end
			end
			if not best then
				break
			end
			assert(Logic.TryPurchase(d, best.Id))
			if d.Rebirths == 0 and best.Kind == "Line" and not milestones[best.Id] then
				milestones[best.Id] = t
			end
		end
		if boughtAll == nil and Logic.OwnsEverything(d) then
			boughtAll = t
		end
		if Logic.CanRebirth(d) and boughtAll then
			return boughtAll, t
		end
		assert(Logic.IncomePerSecond(d, c, true) > 0 or Logic.UnlockedItems(d)[1].Price == 0, "stuck with no income")
	end
	error("could not rebirth within 6 hours (rebirth " .. tostring(d.Rebirths) .. ")")
end

-- Spends Goo as a careful player would: on more cash first.
local function spendGoo(d: any)
	while Logic.TryBuyUpgrade(d, "CashBoost") do
	end
end

test("Simulated playthrough to rebirth 6", function()
	local d = Logic.NewData(0)
	local c = ctx()
	local summary = {}
	for r = 0, 5 do
		local allAt, rebirthAt = playUntilRebirth(d, c, 10)
		table.insert(
			summary,
			string.format("R%d: everything in %.1f min, rebirth at %.1f min", r, allAt / 60, rebirthAt / 60)
		)
		if r == 0 then
			truthy(rebirthAt > 8 * 60 and rebirthAt < 45 * 60, "first rebirth should take 8-45 minutes")
			local second = milestones["B_Line"]
			truthy(second and second < 15 * 60, "the second conveyor should open within 15 minutes")
			table.insert(summary, string.format("R0: second conveyor at %.1f min", (second or 0) / 60))
		end
		-- (tests/pacing.luau holds the pacing to 10-25 minutes, through rebirth 30.)
		truthy(rebirthAt > 8 * 60 and rebirthAt < 30 * 60, "each rebirth should take 8-30 minutes of play")
		-- OwnsEverything covers rebirth-gated items, so by rebirth 3 the bot has bought the rocket.
		if r == 3 then
			truthy(d.Owned.SlimeRocket, "rocket bought at rebirth 3")
		end
		local ok, _, result = Logic.Rebirth(d)
		truthy(ok, "rebirth " .. tostring(r))
		truthy(result.Goo >= Logic.UpgradeCost("CashBoost", Logic.UpgradeLevel(d, "CashBoost")), "every rebirth buys an upgrade")
		spendGoo(d)
	end
	eq(d.Rebirths, 6)
	eq(d.Owned.SlimeRocket, nil, "rebirth resets the factory")
	for _, line in summary do
		print("      " .. line)
	end
end)

print(string.format("\n%d passed, %d failed", passed, failed))
if failed > 0 then
	process.exit(1)
end
