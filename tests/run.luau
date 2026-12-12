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
local Guide = Harness.Shared("Guide")
local Logic = Harness.Shared("Logic")
local Orders = Harness.Shared("Orders")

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
		error(string.format("%s: expected %s, got %s", label or current, tostring(expected), tostring(actual)), 2)
	end
end

local function near(actual: number, expected: number, tolerance: number?, label: string?)
	local tol = tolerance or 1e-6
	if math.abs(actual - expected) > tol * math.max(1, math.abs(expected)) then
		error(string.format("%s: expected ~%s, got %s", label or current, tostring(expected), tostring(actual)), 2)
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
	-- Past the last suffix (Dc, 1e33): scientific notation, never garbage.
	eq(Format.Number(999e33), "999Dc")
	eq(Format.Number(1e36), "1e36")
	eq(Format.Number(1.239e40), "1.23e40")
	eq(Format.Number(-5e60), "-5e60")
	eq(Format.Number(1e300), "1e300")
end)

test("Format.Money / Commas / Time / Multiplier", function()
	eq(Format.Money(2500), "$2.5K")
	eq(Format.Money(15), "$15")
	eq(Format.Commas(1234567), "1,234,567")
	eq(Format.Commas(999), "999")
	eq(Format.Commas(1000), "1,000")
	eq(Format.Commas(-1234), "-1,234")
	eq(Format.Commas(1e33), "1Dc")
	eq(Format.Commas(1e100), "1e100")
	eq(Format.Time(45), "45s")
	eq(Format.Time(75), "1m 15s")
	eq(Format.Time(7200), "2h 0m")
	eq(Format.Multiplier(1.5), "x1.5")
	eq(Format.Multiplier(2), "x2")
	eq(Format.Multiplier(1.25), "x1.25")
	eq(Format.Multiplier(999.994), "x999.99")
	eq(Format.Multiplier(1000), "x1K", "big multipliers get the short forms of cash amounts")
	eq(Format.Multiplier(6_077_163.36), "x6.07M")
end)

test("Format.Translatable: words yes, cash amounts and times no", function()
	for _, text in
		{
			"CLAIM!",
			"Earn 2x cash forever!",
			"+10% cash forever!",
			"Your Day 3 reward is ready!",
			"♻️ Rebirth 3",
			"15 min\nof cash",
		}
	do
		eq(Format.Translatable(text), true, text)
	end
	for _, text in
		{
			Format.Money(1500),
			"+$5/s",
			" R$ 99",
			"37%  ($50K)",
			"🚀 2x CASH " .. Format.Time(299),
			Format.Time(45),
			Format.Time(7200),
			"Next in 4:59",
		}
	do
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
	-- Roblox's fonts draw these two as a blank (seen in Studio): the arrow
	-- U+279C and the bucket U+1FAA3.
	local function drawn(key: string, icon: string)
		truthy(
			not string.find(icon, utf8.char(0x279C), 1, true) and not string.find(icon, utf8.char(0x1FAA3), 1, true),
			key .. "'s icon is blank on Roblox"
		)
	end
	for key, info in Config.GamePasses do
		drawn(key, info.Icon)
	end
	for key, info in Config.Products do
		truthy(type(info.Id) == "number" and info.Name ~= "", key)
		truthy(info.IncomeMinutes or info.BoostSeconds, key .. " grants nothing")
		drawn(key, info.Icon)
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
	local good = {
		Passes = { "DoubleCash", "VIP" },
		Amounts = { 200, 150, 300 },
		Paid = 100,
		Label = "your daily reward",
		ToBank = false,
		Transaction = "TimedReward",
		Sku = "DailyReward",
	}
	local d = Logic.Reconcile({
		OfflineFrom = 1234, -- (a field saves no longer have: ignored)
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
			{
				Passes = { "NightShift" },
				Amounts = { 7 },
				Paid = 2,
				Label = "your offline earnings",
				ToBank = true,
				Sku = {},
			},
		},
	}, 5)
	eq(d.OfflineFrom, nil)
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
	eq(#Logic.Reconcile({ PendingTopUps = 7 }, 1).PendingTopUps, 0)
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
	near(Logic.Multiplier(d, ctx({ VIP = true }), true), 2 * Config.Economy.VipMultiplier)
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

test("Rebirth tells how long it took, counted from the rebirth before", function()
	local d = Logic.NewData(0)
	d.Stats.PlayTime = 1200
	d.Cash = Logic.RebirthPrice(0)
	local _, _, first = Logic.Rebirth(d)
	eq(first.PlaySeconds, 1200, "the first counts from the first visit")
	eq(d.Stats.RebirthAt, 1200)
	d.Stats.PlayTime = 2100
	d.Cash = Logic.RebirthPrice(1)
	local _, _, second = Logic.Rebirth(d)
	eq(second.PlaySeconds, 900, "later ones from the rebirth before")
	eq(d.Stats.RebirthAt, 2100)
	-- A damaged save can't make it negative or put it in the future.
	local r = Logic.Reconcile({ Stats = { PlayTime = 100, RebirthAt = 5000 } }, 1)
	eq(r.Stats.RebirthAt, 100)
	eq(Logic.Reconcile({ Stats = { PlayTime = 100, RebirthAt = "x" } }, 1).Stats.RebirthAt, 0)
	eq(Logic.Reconcile({ Stats = { PlayTime = 100 } }, 1).Stats.RebirthAt, 0)
end)

test("Reconcile caps what would make income or prices infinite", function()
	for _, huge in { 5000, 2 ^ 53, 1e18, 1e308 } do
		local d = Logic.Reconcile({
			Rebirths = huge,
			Upgrades = { CashBoost = huge, GooBoost = huge, DropperSpeed = huge, HeadStart = huge, KeepDecor = huge },
			Referral = { Rewards = huge },
			FunnelHeld = 6.5,
			Owned = { A_Dropper1 = true, A_Upgrader1 = true },
		}, 1)
		truthy(d.Rebirths <= 10000)
		eq(d.Upgrades.CashBoost, Logic.MAX_UPGRADE_LEVEL, "an upgrade with no top level is capped")
		for key, info in Config.Lab.Upgrades do
			if info.MaxLevel > 0 then
				eq(d.Upgrades[key], info.MaxLevel)
			end
			local cost = Logic.UpgradeCost(key, d.Upgrades[key])
			truthy(cost == cost and cost < math.huge, key .. "'s next level has a finite cost")
		end
		eq(d.Referral.Rewards, Config.Referral.MaxRewards)
		eq(d.FunnelHeld, 6)
		local ctx = Logic.NewContext()
		ctx.DoubleCash, ctx.VIP = true, true
		local income = Logic.IncomePerSecond(d, ctx, true)
		truthy(income == income and income > 0 and income < math.huge, "income stays finite")
		local price = Logic.RebirthPrice(d.Rebirths)
		truthy(price == price and price < math.huge, "the rebirth price stays finite")
		local head = Logic.HeadStartCash(d)
		truthy(head == head and head < math.huge)
		-- The capped level can't be bought past.
		d.Goo = math.huge
		eq(Logic.TryBuyUpgrade(d, "CashBoost"), false)
	end
	eq(Logic.NewData(1).FunnelHeld, 0)
end)

test("Rebirth and machine prices: set for the first rebirths, then growing together", function()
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
		truthy(nextPrice / price < 2 or r < early, "no price walls after the set prices, at rebirth " .. r)
	end
	-- Machines cost their catalog price up to the last set rebirth price...
	local pump = Catalog.Get("SlimePump")
	for r = 0, early do
		eq(Logic.PriceScale(r), 1)
		eq(Logic.ItemPrice(r, pump), pump.Price)
	end
	-- ...and then machines and rebirths cost more by the same factor: the
	-- rebirth multiplier's growth, and RebirthPriceStep more each rebirth.
	local last = econ.RebirthEarlyPrices[early]
	for r = early + 1, 60 do
		local past = r - early
		local expected = Logic.RebirthMultiplier(r)
			/ Logic.RebirthMultiplier(early)
			* (1 + econ.RebirthPriceStep * past)
		near(Logic.PriceScale(r), expected, 1e-9)
		truthy(Logic.PriceScale(r) > Logic.PriceScale(r - 1), "prices rise at rebirth " .. r)
		eq(Logic.RebirthPrice(r), math.floor(last * expected))
		eq(Logic.ItemPrice(r, pump), math.floor(pump.Price * expected + 0.5))
		-- So a factory is as much work to build as the rebirth is to pay.
		near(Logic.RebirthPrice(r) / Logic.ItemPrice(r, pump), last / pump.Price, 1e-3)
	end
	eq(Logic.ItemPrice(40, Catalog.Get("A_Dropper1")), 0, "the free dropper stays free")
	-- Broken rebirth counts cost the catalog price, not nothing.
	eq(Logic.PriceScale(0 / 0), 1)
	eq(Logic.PriceScale(-3), 1)
end)

test("Buying a machine after many rebirths takes the higher price", function()
	local d = Logic.NewData(0)
	d.Rebirths = 6
	d.Owned.A_Dropper1 = true
	local item = Catalog.Get("A_Dropper2")
	local price = Logic.ItemPrice(6, item)
	truthy(price > item.Price, "costs more than in the catalog")
	d.Cash = price - 1
	local ok, reason = Logic.TryPurchase(d, "A_Dropper2")
	eq(ok, false, "the catalog price is not enough")
	eq(reason, "Not enough cash!")
	d.Cash = price + 5
	truthy(Logic.TryPurchase(d, "A_Dropper2"))
	eq(d.Cash, 5)
end)

test("The third conveyor is cheap enough to pay off at Rebirth 1", function()
	local total = 0
	for _, item in Catalog.Items do
		if item.Line == "C" then
			total += item.Price
		end
	end
	truthy(total < Logic.RebirthPrice(1) / 2, "the whole line costs under half of the next rebirth")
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
			truthy(
				Logic.UpgradeEffect(key, level + 1) > Logic.UpgradeEffect(key, level),
				key .. " does more each level"
			)
		end
	end
	near(Logic.UpgradeEffect("CashBoost", 0), 1)
	local cashStep = Config.Lab.Upgrades.CashBoost.Step
	near(Logic.UpgradeEffect("CashBoost", 2), 1 + 2 * cashStep, nil, "levels add up, they don't multiply")
	near(Logic.UpgradeEffect("CashBoost", 100), 1 + 100 * cashStep)
	near(Logic.UpgradeEffect("DropperSpeed", 3), 1.09)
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
	d.Goo = 16
	truthy(Logic.TryBuyUpgrade(d, "CashBoost"))
	eq(d.Goo, 10)
	eq(Logic.UpgradeLevel(d, "CashBoost"), 1)
	truthy(Logic.TryBuyUpgrade(d, "CashBoost"))
	eq(d.Goo, 0, "the second level costs 10")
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
	near(Logic.IncomePerSecond(d, ctx(), true), 1501.15, nil, "Fast Drip speeds up droppers only")
	near(Logic.DropperSpeed(d), 1.15)
	d.Upgrades.CashBoost = 10
	near(Logic.Multiplier(d, ctx(), true), 1.3)
	near(Logic.IncomePerSecond(d, ctx(), true), 1501.15 * 1.3)
	near(Logic.IncomePerSecond(d, ctx({ DoubleCash = true }), true), 1501.15 * 1.3 * 2, nil, "2x Cash still doubles it")
	near(Logic.RewardIncome(d, ctx()), 1501.15 * 1.3, nil, "rewards follow the upgraded income")
end)

test("Lab: the income each upgrade adds, and the best value", function()
	local upgrades = Config.Lab.Upgrades
	-- Richer Slime: one more level on top of the levels owned.
	near(Logic.UpgradeIncomeGain(1, {}, "CashBoost"), 0.03)
	near(Logic.UpgradeIncomeGain(1, { CashBoost = 10 }, "CashBoost"), 0.03 / 1.3)
	-- Fast Drip only speeds up conveyors, so it adds less than its step to
	-- a factory with generators, and is checked against the real income.
	for _, rebirths in { 0, 1, 3, 12 } do
		local d = Logic.NewData(0)
		d.Rebirths = rebirths
		for _, item in Catalog.Items do
			if item.MinRebirth <= rebirths then
				d.Owned[item.Id] = true
			end
		end
		d.Upgrades.DropperSpeed = 2
		local before = Logic.IncomePerSecond(d, ctx(), false)
		local gain = Logic.UpgradeIncomeGain(rebirths, d.Upgrades, "DropperSpeed")
		d.Upgrades.DropperSpeed = 3
		near(
			Logic.IncomePerSecond(d, ctx(), false) / before - 1,
			gain,
			1e-9,
			"Fast Drip's gain at rebirth " .. rebirths
		)
		truthy(gain > 0 and gain < upgrades.DropperSpeed.Step, "less than its step")
	end
	eq(
		Logic.UpgradeIncomeGain(1, { DropperSpeed = upgrades.DropperSpeed.MaxLevel }, "DropperSpeed"),
		0,
		"nothing at the top level"
	)
	for _, key in { "GooBoost", "HeadStart", "KeepDecor", "Nope" } do
		eq(Logic.UpgradeIncomeGain(5, {}, key), 0, key .. " doesn't change the income")
	end
	-- The mark goes to the most income for a Goo.
	local function value(owned: { [string]: number }, key: string): number
		return Logic.UpgradeIncomeGain(4, owned, key) / Logic.UpgradeCost(key, owned[key] or 0)
	end
	for _, owned in { {}, { CashBoost = 3 }, { CashBoost = 9, DropperSpeed = 2 }, { DropperSpeed = 4 } } do
		local best = Logic.BestValueUpgrade(4, owned)
		local other = if best == "CashBoost" then "DropperSpeed" else "CashBoost"
		truthy(best == "CashBoost" or best == "DropperSpeed", "an income row")
		truthy(value(owned, best) >= value(owned, other), "the better of the two")
	end
	eq(
		Logic.BestValueUpgrade(4, { CashBoost = 9, DropperSpeed = 0 }),
		"DropperSpeed",
		"a cheap Fast Drip beats a dear Richer Slime"
	)
	eq(Logic.BestValueUpgrade(4, { DropperSpeed = upgrades.DropperSpeed.MaxLevel }), "CashBoost")
end)

test("Turbo Droppers is in the generators' multiplier", function()
	local d = Logic.NewData(0)
	d.Rebirths = 2
	d.Upgrades.CashBoost = 10
	near(
		Logic.GeneratorMultiplier(d, ctx(), true),
		Logic.Multiplier(d, ctx(), true),
		nil,
		"without the pass: the multiplier"
	)
	local turbo = ctx({ TurboDroppers = true, DoubleCash = true })
	near(Logic.GeneratorMultiplier(d, turbo, true), Logic.Multiplier(d, turbo, true) * 1.5)
	-- A factory of generators earns its catalog income times it.
	d.Owned.SlimePump = true
	near(
		Logic.IncomePerSecond(d, turbo, true),
		Catalog.Get("SlimePump").Income * Logic.GeneratorMultiplier(d, turbo, true)
	)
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
	local d = Logic.Reconcile(
		{ Goo = 41.9, Upgrades = { CashBoost = 3, GooBoost = 2.9, KeepDecor = 99, HeadStart = -4, Bogus = 5 } },
		1
	)
	eq(d.Goo, 41)
	eq(d.Upgrades.CashBoost, 3)
	eq(d.Upgrades.GooBoost, 2)
	eq(d.Upgrades.KeepDecor, Config.Lab.Upgrades.KeepDecor.MaxLevel, "capped at the top level")
	eq(d.Upgrades.HeadStart, nil)
	eq(d.Upgrades.Bogus, nil)
	d = Logic.Reconcile(
		{ Goo = "lots", Upgrades = { CashBoost = "max", DropperSpeed = 0 / 0, GooBoost = math.huge } },
		1
	)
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

test("A mistake in one code switches off that code only", function()
	local codes, problems = Logic.CheckCodes({
		SLIME = { IncomeMinutes = 5, FloorShare = 0.001, CapShare = 0.1 },
		["1000VISITS"] = { BoostSeconds = 600 }, -- how to write a code that starts with a digit
		["BAD-CODE"] = { BoostSeconds = 600 }, -- players can't type a dash
		lower = { BoostSeconds = 600 },
		["TWO WORDS"] = { BoostSeconds = 600 },
		NUMBER = 5,
		TEXT = { Minimum = "lots" },
		NOTHING = { ExpiresAt = 5 },
		ENDLESS = { Minimum = math.huge },
		[7] = { BoostSeconds = 600 },
	})
	truthy(codes.SLIME and codes["1000VISITS"], "the good codes are kept")
	local kept = 0
	for _ in codes do
		kept += 1
	end
	eq(kept, 2)
	eq(#problems, 8, "each broken code is named once")
	for _, problem in problems do
		truthy(string.find(problem, 'code "', 1, true), problem)
	end
	local d = Logic.NewData(0)
	truthy(Logic.RedeemCode(d, "1000visits", 0, 10, codes), "a code that starts with a digit can be redeemed")
	eq(Logic.RedeemCode(d, "BAD-CODE", 0, 10, codes), nil)
	-- Not a list at all (the module returned something else).
	local none, why = Logic.CheckCodes("oops")
	eq(next(none), nil)
	eq(#why, 1)
	-- The game's own list is clean.
	local _, own = Logic.CheckCodes(Codes)
	eq(#own, 0)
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
	eq(
		Logic.RedeemCode(rich, "RELEASE", 0, 0, Codes).Cash,
		math.floor(Codes.RELEASE.FloorShare * Logic.RebirthPrice(2))
	)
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
		-- Night Shift: its limits are higher by as much as its rate, and it
		-- pays for more hours. A few rebirths at most.
		local passRatio = cfg.NightShiftRate / cfg.FreeRate
		local shift = Logic.OfflineEarnings(seen, seen + 16 * 3600, 1e9, true, rebirths)
		near(shift, cfg.CapSharePerHour * passRatio * cfg.NightShiftMaxHours * price, 1e-6)
		truthy(shift > night and shift <= 6 * price)
		-- No factory at all: a small floor.
		local floor = Logic.OfflineEarnings(seen, seen + 16 * 3600, 0, false, rebirths)
		near(floor, cfg.FloorSharePerHour * cfg.FreeMaxHours * price, 1e-6)
		-- Both limits grow with the time away.
		local short = Logic.OfflineEarnings(seen, seen + 600, 1e9, false, rebirths)
		near(short, math.floor(cfg.CapSharePerHour * price / 6), 1e-6) -- (paid in whole dollars)
		-- Night Shift does what its description says for the same time away,
		-- "60%, not 25%": whether the factory is tiny (both at the floor),
		-- in between, or so big that both are at the cap. Past the free
		-- hours it pays for the longer time as well.
		for _, income in { 0, price * 1e-7, price * 1e-5, price * 5e-5, price * 2e-4, price * 0.01, price } do
			for _, away in { 120, 600, 3600, 7200, 5 * 3600, 20 * 3600 } do
				local free = Logic.OfflineEarnings(seen, seen + away, income, false, rebirths)
				local withPass = Logic.OfflineEarnings(seen, seen + away, income, true, rebirths)
				local label = string.format(
					"R%d, $%.3g/s, %ds away: free %d, Night Shift %d",
					rebirths,
					income,
					away,
					free,
					withPass
				)
				truthy(withPass > free, label)
				if away <= cfg.FreeMaxHours * 3600 then
					truthy(math.abs(withPass - passRatio * free) <= passRatio + 1, label)
				else
					truthy(withPass >= passRatio * free - passRatio - 1, label)
				end
			end
		end
		-- A factory far past the cap, an hour away: the case that used to pay the same.
		local freeHour = Logic.OfflineEarnings(seen, seen + 3600, price, false, rebirths)
		local passHour = Logic.OfflineEarnings(seen, seen + 3600, price, true, rebirths)
		near(freeHour, cfg.CapSharePerHour * price, 1e-6)
		near(passHour, passRatio * freeHour, 1e-6)
		-- Splitting the time away into short trips never pays more, with the pass too.
		for _, income in { 0, price * 1e-5, price } do
			local once = Logic.OfflineEarnings(seen, seen + 6 * 3600, income, true, rebirths)
			local trips = 0
			for _ = 1, 6 * 3600 / 600 do
				trips += (Logic.OfflineEarnings(seen, seen + 600, income, true, rebirths))
			end
			truthy(trips <= once, "short trips with Night Shift pay no more than one long one")
		end
	end
	eq(
		Logic.OfflineEarnings(seen, seen + 3600, 0 / 0, false, 0),
		math.floor(cfg.FloorSharePerHour * Logic.RebirthPrice(0))
	)
	-- The pass's own words match the numbers.
	local text = Config.GamePasses.NightShift.Description
	-- (Not "60% instead of 25%": at the cap the pay isn't a share of the
	-- income. What always holds is the ratio of the two.)
	truthy(string.find(text, "x" .. tostring(cfg.NightShiftRate / cfg.FreeRate), 1, true), text)
	truthy(not string.find(text, "%", 1, true), text)
	truthy(string.find(text, tostring(cfg.NightShiftMaxHours) .. " hours", 1, true), text)
	truthy(string.find(text, tostring(cfg.FreeMaxHours) .. " hours", 1, true), text)
end)

test("Rewards stay finite whatever a damaged save says", function()
	local c = ctx()
	for _, rebirths in { 700, 761, 5000, 1e6, 1e300 } do
		local d = Logic.Reconcile({ Rebirths = rebirths, Owned = { A_Dropper1 = true }, LastSeen = 5 }, 10)
		truthy(d.Rebirths <= rebirths and d.Rebirths == math.floor(d.Rebirths))
		local price = Logic.RebirthPrice(d.Rebirths)
		truthy(price == price and price < math.huge and price > 0, "the rebirth price is finite")
		truthy(Logic.RebirthPrice(rebirths) < math.huge, "(also straight from the garbage value)")
		local income = Logic.ReturnIncome(d, c)
		local amounts = {
			(Logic.OfflineEarnings(1000, 1000 + 20 * 3600, income, false, d.Rebirths)),
			(Logic.OfflineEarnings(1000, 1000 + 20 * 3600, income, true, d.Rebirths)),
			(Logic.OfflineEarnings(1000, 1000 + 20 * 3600, math.huge, true, rebirths)),
			Logic.DailyCash(7, income, d.Rebirths),
			Logic.DailyCash(7, math.huge, rebirths),
			Logic.GiftCash(#Config.Gifts, income, d.Rebirths),
			Logic.ReturnReward(Codes.RELEASE, income, d.Rebirths),
		}
		for index, amount in amounts do
			truthy(
				amount == amount and amount >= 0 and amount < math.huge,
				"amount " .. index .. " is finite at " .. rebirths .. " rebirths"
			)
		end
		local claimed = Logic.ClaimDaily(d, 1000, income)
		truthy(claimed and d.Cash < math.huge and d.TotalEarned < math.huge, "claiming keeps the cash finite")
	end
	-- An amount that can't be worked out pays nothing.
	eq(Logic.ReturnReward({ Minimum = math.huge }, 1, 0), 0)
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
		-- ...but rewards are sized from the factory of the rebirth before.
		local income = Logic.ReturnIncome(d, c)
		truthy(income > before, "the old factory, at the new rebirth multiplier")
		local price = Logic.RebirthPrice(d.Rebirths)
		-- Cash packs too: each is worth its full share of the next rebirth.
		for _, key in { "CashSmall", "CashMedium", "CashLarge", "StarterPack" } do
			local product = Config.Products[key]
			eq(
				Logic.CashPackAmount(product, income, d.Rebirths),
				math.floor(product.CapShare * price),
				key .. " right after a rebirth"
			)
		end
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
	local saved = Logic.Reconcile({
		LastFactory = { A_Dropper1 = true, Bogus = true, A_Dropper2 = 1 },
		BadgesOwed = { FullFactory = true, Nope = true, Welcome = "yes" },
	}, 5)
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

local function hourOfRejoining(
	income: number,
	rebirths: number,
	play: number,
	away: number,
	nightShift: boolean
): number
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
				truthy(
					again < gifts,
					string.format(
						"rejoining every %ds for the first gifts pays %d; staying pays %d",
						play,
						again,
						gifts
					)
				)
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
	for _, junk in
		{
			"x",
			5,
			true,
			{},
			{ By = "7", Welcomed = 1, Credited = "yes", Rewards = -2 },
			{ By = 0 / 0, Rewards = math.huge },
		}
	do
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
	for _, amount in
		{ 1, 5, 12, 999, 1234, 1500, 2500, 12_300, 250_000, 999_000, 1_230_000, 15_600_000, 7.5e8, 3.21e14 }
	do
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

test("Cash packs are minutes of income, between two shares of the next rebirth", function()
	local small = Config.Products.CashSmall
	-- A new player: the first rebirth costs $300K.
	eq(Logic.CashPackAmount(small, 0, 0), 1_000, "no income yet: its minimum")
	eq(Logic.CashPackAmount(small, 20, 0), 12_000, "10 minutes of income")
	eq(Logic.CashPackAmount(small, 40, 0), 24_000, "2x Cash doubles it there")
	eq(Logic.CashPackAmount(small, 100, 0), 60_000, "at most 20% of the next rebirth")
	eq(Logic.CashPackAmount(small, 1e9, 0), 60_000)
	eq(Logic.CashPackAmount(small, 0 / 0, 0), 1_000, "a broken income pays the minimum")
	-- Later the floor is a share of the rebirth, so it is never next to
	-- nothing even for a player whose factories never made much.
	eq(Logic.CashPackAmount(small, 0, 6), math.floor(small.FloorShare * Logic.RebirthPrice(6)))
	eq(Logic.CashPackAmount(Config.Products.Boost30, 100, 0), 0, "a boost has no cash in it")
	-- The same shares of a later, dearer rebirth.
	eq(Logic.CashPackAmount(small, 1e9, 6), math.floor(0.2 * Logic.RebirthPrice(6)))
	eq(Logic.CashPackAmount(Config.Products.CashMedium, 1e9, 6), Logic.RebirthPrice(6), "a Barrel: the whole rebirth")
	eq(Logic.CashPackAmount(Config.Products.CashLarge, 1e9, 6), 5 * Logic.RebirthPrice(6), "a Vault: five times it")
	-- The ladder: a dearer pack holds more cash for each Robux and more 2x
	-- time. Its floor is far under its cap, and under its minimum before
	-- the first rebirth (so a new player's pack is minutes of income).
	local ladder = { Config.Products.CashSmall, Config.Products.CashMedium, Config.Products.CashLarge }
	for i, product in ladder do
		truthy(product.FloorShare * 10 <= product.CapShare, product.Name .. ": floor and cap")
		truthy(
			product.FloorShare * Logic.RebirthPrice(0) <= product.Minimum,
			product.Name .. ": the minimum before the first rebirth"
		)
		local smaller = ladder[i - 1]
		if smaller then
			truthy(product.SuggestedPrice > smaller.SuggestedPrice)
			truthy(
				product.CapShare / product.SuggestedPrice > smaller.CapShare / smaller.SuggestedPrice,
				product.Name .. " holds more cash for each Robux than " .. smaller.Name
			)
			truthy((product.BoostSeconds or 0) > (smaller.BoostSeconds or 0), product.Name .. " holds more 2x time")
		end
	end
	-- With a built factory every pack is at its cap from the first rebirth
	-- on, so what the descriptions say is what players get.
	for _, rebirths in { 1, 2, 3, 5, 10, 30 } do
		local d = fullFactory(rebirths)
		local income = Logic.RewardIncome(d, ctx())
		for _, product in ladder do
			eq(
				Logic.CashPackAmount(product, income, rebirths),
				math.floor(product.CapShare * Logic.RebirthPrice(rebirths)),
				product.Name .. " at Rebirth " .. rebirths
			)
		end
	end
end)

test("Cash packs say how far they go towards the next rebirth", function()
	eq(Format.RebirthCover(1000, 300000), "Less than 1% of your next rebirth")
	eq(Format.RebirthCover(3000, 300000), "Covers 1% of your next rebirth")
	eq(Format.RebirthCover(27000, 300000), "Covers 9% of your next rebirth")
	eq(Format.RebirthCover(132000, 300000), "Covers 40% of your next rebirth", "rounded down to a step of 5%")
	eq(Format.RebirthCover(299999, 300000), "Covers 95% of your next rebirth", "never rounded up to a whole rebirth")
	eq(Format.RebirthCover(300000, 300000), "Covers 100% of your next rebirth")
	eq(Format.RebirthCover(300001, 300000), "More than your next rebirth")
	-- A pack's cash is rounded down to whole cash; its card still says its share.
	eq(Logic.RebirthPrice(10), 86_063_999)
	eq(
		Format.RebirthCover(Logic.CashPackAmount(Config.Products.CashSmall, 1e12, 10), Logic.RebirthPrice(10)),
		"Covers 20% of your next rebirth"
	)
	for rebirths = 0, 100 do
		local price = Logic.RebirthPrice(rebirths)
		local function card(key: string): string
			return Format.RebirthCover(Logic.CashPackAmount(Config.Products[key], 1e15, rebirths), price)
		end
		eq(card("CashSmall"), "Covers 20% of your next rebirth", "Bucket at Rebirth " .. rebirths)
		eq(card("CashMedium"), "Covers 100% of your next rebirth", "Barrel at Rebirth " .. rebirths)
		eq(card("StarterPack"), "Covers 100% of your next rebirth", "Starter Pack at Rebirth " .. rebirths)
		eq(card("CashLarge"), "More than your next rebirth", "Vault at Rebirth " .. rebirths)
	end
	eq(Format.RebirthCover(0, 300000), "")
	eq(Format.RebirthCover(1000, 0), "", "no rebirth price known yet")
	eq(Format.RebirthCover(0 / 0, 300000), "")
	eq(Format.Translatable(Format.RebirthCover(132000, 300000)), true)
end)

test("The Starter Pack is offered late, once, and survives a bad save", function()
	local pack = Config.Products.StarterPack
	truthy(pack.OneTime and pack.BoostSeconds == 60 * 60 and pack.CapShare == 1, "what the Starter Pack holds")
	-- It is the best first buy: for the Barrel's price, the Barrel's cash,
	-- more 2x time than the Barrel, and as much as two 2x Boosts that cost
	-- about as much by themselves.
	local barrel, boost = Config.Products.CashMedium, Config.Products.Boost30
	truthy(pack.SuggestedPrice <= barrel.SuggestedPrice, "it costs no more than a Barrel")
	truthy(pack.CapShare >= barrel.CapShare and pack.FloorShare >= barrel.FloorShare, "holds as much cash")
	-- It can be bought only once, so it keeps its promise ("Cash for a whole
	-- rebirth") whenever it is bought: with no income, a broken income, a
	-- huge one, and right after a very early rebirth with a tiny factory.
	truthy(string.find(pack.Description, "Cash for a whole rebirth", 1, true) ~= nil, "what it promises")
	for _, rebirths in { 0, 1, 2, 5, 10, 30, 100 } do
		local price = math.floor(Logic.RebirthPrice(rebirths))
		for _, income in { 0, 1, 50, 1e12, 0 / 0, math.huge, -5 } do
			eq(Logic.CashPackAmount(pack, income, rebirths), price, "a whole rebirth at Rebirth " .. rebirths)
		end
		eq(
			Format.RebirthCover(Logic.CashPackAmount(pack, 0, rebirths), Logic.RebirthPrice(rebirths)),
			"Covers 100% of your next rebirth"
		)
	end
	local early = Logic.NewData(0)
	early.Owned.A_Dropper1 = true
	early.Cash = Logic.RebirthPrice(0)
	truthy(Logic.Rebirth(early, ctx()))
	eq(
		Logic.CashPackAmount(pack, Logic.ReturnIncome(early, ctx()), early.Rebirths),
		math.floor(Logic.RebirthPrice(1)),
		"after an early rebirth"
	)
	truthy(
		Logic.CashPackAmount(barrel, Logic.ReturnIncome(early, ctx()), early.Rebirths) < Logic.RebirthPrice(1) / 2,
		"(where a Barrel is still small: it only promises 'up to')"
	)
	-- The packs that can be bought again say "up to" their share, and no
	-- description is longer than the Starter Pack's (the phone's card fits
	-- the text to its box).
	for _, key in { "CashSmall", "CashMedium", "CashLarge" } do
		local info = Config.Products[key]
		truthy(string.find(string.lower(info.Description), "up to", 1, true) ~= nil, key .. " says 'up to'")
		truthy(#info.Description <= #pack.Description, key .. "'s description fits")
	end
	truthy(pack.BoostSeconds > barrel.BoostSeconds, "and more 2x time")
	truthy(
		pack.BoostSeconds >= 2 * boost.BoostSeconds and pack.SuggestedPrice <= 2 * boost.SuggestedPrice + 1,
		"as much 2x as two Boosts"
	)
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
	truthy(
		Config.Ads.CooldownSeconds >= 3 * reward.IncomeMinutes * 60,
		"an ad's cash is at most a third of the income in its wait"
	)
	truthy(reward.CapShare <= 0.25 and not reward.BoostSeconds, "and at most a quarter of a rebirth, with no 2x time")
	-- A free gift opens when a visit reaches 10 minutes, the play time Roblox's
	-- Daily Engagement Reward counts. (The biggest ones still come later, so
	-- staying beats rejoining for the early gifts again.)
	local atTen = false
	for _, gift in Config.Gifts do
		atTen = atTen or gift.Minutes == 10
	end
	truthy(atTen, "a gift opens at 10 minutes")
	-- VIP gives the least cash of the cash passes, so it is the cheapest of
	-- them, and its cash for each Robux is not far behind Turbo Droppers'
	-- (it has the tags too).
	local passes, econ = Config.GamePasses, Config.Economy
	truthy(passes.VIP.SuggestedPrice < passes.TurboDroppers.SuggestedPrice, "VIP costs less than Turbo Droppers")
	truthy(passes.TurboDroppers.SuggestedPrice < passes.DoubleCash.SuggestedPrice, "which costs less than 2x Cash")
	local function gainPerRobux(multiplier: number, pass: any): number
		return (multiplier - 1) / pass.SuggestedPrice
	end
	local vip = gainPerRobux(econ.VipMultiplier, passes.VIP)
	local turbo = gainPerRobux(econ.TurboDropperMultiplier, passes.TurboDroppers)
	truthy(vip >= 0.75 * turbo and vip <= turbo, "VIP's cash for each Robux is within a quarter of Turbo's")
	-- What a pass says must be what it does.
	local offline = Config.Offline
	near(offline.NightShiftRate / offline.FreeRate, 2.4)
	truthy(string.find(passes.NightShift.Description, "x2.4", 1, true), "Night Shift names its real effect")
	truthy(
		string.find(passes.NightShift.Description, offline.NightShiftMaxHours .. " hours", 1, true)
			and string.find(passes.NightShift.Description, "instead of " .. offline.FreeMaxHours, 1, true),
		"and its hours"
	)
	local free = Logic.OfflineEarnings(1, 1 + 2 * 3600, 1e9, false, 5)
	local night = Logic.OfflineEarnings(1, 1 + 2 * 3600, 1e9, true, 5)
	near(night / free, 2.4, 1e-6, "2.4 times the offline cash for the same time away, at the cap too")
	truthy(
		string.find(passes.VIP.Description, "+" .. math.floor((econ.VipMultiplier - 1) * 100 + 0.5) .. "%", 1, true),
		"VIP names its bonus"
	)
	truthy(string.find(passes.VIP.Description, "name tag", 1, true), "and its name tag")
	-- (Roblox's 2027 chat update ends chat tags that games add.)
	truthy(not string.find(string.lower(passes.VIP.Description), "chat", 1, true), "VIP doesn't promise a chat tag")
	truthy(
		not string.find(passes.DoubleCash.Description, "ALL", 1, true),
		"2x Cash doesn't promise to double capped rewards"
	)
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
-- Factory Orders and the guide
---------------------------------------------------------------------------

local DAY = 86400

test("Orders: the chain is well formed", function()
	truthy(#Orders.Chain >= 20 and #Orders.Chain <= 25, "20 to 25 orders in the chain")
	local rebirthsAsked = 0
	for i, def in Orders.Chain do
		truthy(#def.Title > 0 and #def.Title <= 30, "order " .. i .. " has a short title")
		truthy(def.Goal >= 1, "order " .. i .. " has a goal")
		truthy(def.Reward.BoostSeconds or def.Reward.IncomeMinutes, "order " .. i .. " has a reward")
		truthy(Orders.RewardText(def.Reward) ~= "", "order " .. i .. " can say its reward")
		if def.Kind == "Rebirths" then
			rebirthsAsked = math.max(rebirthsAsked, def.Goal)
		end
		if def.Kind == "Own" then
			local item = Catalog.Get(def.Item)
			truthy(item, "order " .. i .. " names an item that exists: " .. tostring(def.Item))
			-- An earlier order asked for the rebirths the item needs, so the
			-- chain never waits on something the player can't buy yet.
			truthy(
				item.Button ~= nil and item.MinRebirth <= rebirthsAsked,
				"order " .. i .. " can be done when it comes up"
			)
		end
	end
	for id, def in Orders.Daily do
		eq(def.Id, id)
		truthy(Orders.RewardText(def.Reward) ~= "", id .. " can say its reward")
	end
end)

test("Orders: progress follows what the save counts", function()
	local d = Logic.NewData(1000)
	local def, progress, goal = Orders.ChainProgress(d)
	eq(def.Item, "A_Dropper1")
	eq(progress, 0)
	eq(goal, 1)
	eq(Logic.ClaimOrder(d, 0, 1000, 0), nil, "an order that isn't done can't be claimed")
	eq(d.Orders.Index, 1)
	truthy(Logic.TryPurchase(d, "A_Dropper1"))
	_, progress = Orders.ChainProgress(d)
	eq(progress, 1, "owning the item finishes the order")

	-- Claiming pays the reward once and moves on to the next order.
	local reward, label = Logic.ClaimOrder(d, 0, 1000, 0)
	truthy(reward, "a finished order can be claimed")
	eq(label, "Order 1")
	eq(reward.Cash, 10, "the first orders pay a little cash")
	eq(reward.BoostSeconds, 0, "and no boost")
	eq(d.Cash, 10)
	eq(d.BoostSeconds, 0)
	eq(d.Orders.Index, 2)
	reward = Logic.ClaimOrder(d, 0, 1000, 0)
	eq(reward, nil, "claiming again does nothing: the next order isn't done")
	eq(d.Cash, 10)
	eq(d.Orders.Index, 2)

	-- Order 2 counts collects.
	def, progress = Orders.ChainProgress(d)
	eq(def.Kind, "Collects")
	eq(progress, 0)
	Orders.NoteCollect(d)
	_, progress = Orders.ChainProgress(d)
	eq(progress, 1)
	truthy(Logic.ClaimOrder(d, 0, 1000, 0))
	eq(d.Cash, 20)

	-- A boost order adds to the 2x timer.
	d.Orders.Index = 6
	eq(Orders.Chain[6].Kind, "Daily")
	d.LastDailyClaim = 900
	reward = Logic.ClaimOrder(d, 0, 1000, 10)
	eq(reward.BoostSeconds, 30)
	eq(reward.Cash, 0)
	eq(d.BoostSeconds, 30)

	-- A cash order pays seconds of income, at least its minimum, as earned cash.
	d.Orders.Index = 5
	eq(Orders.Chain[5].Kind, "Earned")
	d.TotalEarned = 499
	eq(Logic.ClaimOrder(d, 0, 1000, 10), nil)
	d.TotalEarned = 500
	local cashBefore = d.Cash
	reward = Logic.ClaimOrder(d, 0, 1000, 10)
	eq(reward.Cash, 60, "six seconds of a $10/s income")
	eq(d.Cash, cashBefore + 60)
	eq(d.TotalEarned, 560)
	d.Orders.Index = 5
	reward = Logic.ClaimOrder(d, 0, 1000, 0.5)
	eq(reward.Cash, 40, "never less than the minimum")
end)

test("Orders: whatever was already done counts, and a rebirth can't strand the chain", function()
	local d = Logic.NewData(1000)
	-- A player far ahead of the chain claims one order after another.
	for _, item in Catalog.Items do
		if item.MinRebirth == 0 then
			d.Owned[item.Id] = true
		end
	end
	d.TotalEarned = 400_000
	d.LastDailyClaim = 900
	d.Orders.Collects = 3
	d.Orders.Gifts = 1
	local claimed = 0
	while Logic.ClaimOrder(d, 0, 1000, 100) do
		claimed += 1
	end
	eq(Orders.Chain[d.Orders.Index].Kind, "Rebirths", "everything up to the first rebirth was already done")
	eq(claimed, d.Orders.Index - 1)

	-- They rebirth: the factory is gone, the order for the rebirth is done,
	-- and the orders after it ask for things that can be bought again.
	d.Cash = Logic.RebirthPrice(0)
	truthy(Logic.Rebirth(d))
	truthy(Logic.ClaimOrder(d, 0, 1000, 100), "the rebirth order")
	local stuck = false
	for _ = d.Orders.Index, #Orders.Chain do
		local def = Orders.ChainProgress(d)
		if def.Kind == "Own" then
			local item = Catalog.Get(def.Item)
			-- (Only an order for a rebirth raises the rebirths here.)
			stuck = stuck or item.MinRebirth > d.Rebirths
			d.Owned[def.Item] = true
		elseif def.Kind == "Rebirths" then
			d.Rebirths = math.max(d.Rebirths, def.Goal)
			d.Owned = Catalog.DefaultOwned()
		elseif def.Kind == "PlayTime" then
			d.Stats.PlayTime = def.Goal
		elseif def.Kind == "Gifts" then
			d.Orders.Gifts = def.Goal
		elseif def.Kind == "Earned" then
			d.TotalEarned = def.Goal
		end
		truthy(Logic.ClaimOrder(d, 0, 1000, 100), "order " .. d.Orders.Index .. " can be finished: " .. def.Title)
	end
	truthy(not stuck, "no order needs more than the rebirths the chain asks for")
	eq(d.Orders.Index, #Orders.Chain + 1)
	eq(Orders.ChainProgress(d), nil, "the chain is over")
	local reward, reason = Logic.ClaimOrder(d, 0, 1000, 100)
	eq(reward, nil)
	truthy(string.find(reason, "finished"), "and says so")

	-- An order for an item that is no longer in the game counts as done.
	local gone = Logic.NewData(0)
	local saved = Orders.Chain[1].Item
	Orders.Chain[1].Item = "NoSuchItem"
	local _, progress = Orders.ChainProgress(gone)
	Orders.Chain[1].Item = saved
	eq(progress, 1)
end)

test("Orders: claims only take a real slot", function()
	local d = Logic.NewData(0)
	d.Owned.A_Dropper1 = true
	for _, bad in { -1, 0.5, 5, 99, 0 / 0, math.huge, -math.huge, "0", true, {}, nil :: any } do
		local reward = Logic.ClaimOrder(d, bad, 1000, 10)
		eq(reward, nil, "slot " .. tostring(bad))
	end
	eq(d.Orders.Index, 1)
	eq(d.BoostSeconds, 0)
	-- Daily orders don't exist before the first rebirth.
	for slot = 1, 4 do
		local reward, reason = Logic.ClaimOrder(d, slot, 1000, 10)
		eq(reward, nil)
		truthy(string.find(reason, "first rebirth"), "says when daily orders start")
	end
	eq(#Orders.View(d), 1, "only the chain's order is shown")
end)

test("Orders: daily orders, the bonus, double claims and the day rollover", function()
	local d = Logic.NewData(0)
	local now = 20_000 * DAY + 3600
	eq(Orders.Roll(d, now, 50), false, "no daily orders before the first rebirth")
	eq(#d.Orders.Picks, 0)

	d.Rebirths = 1
	d.TotalEarned = 1_000_000
	d.Stats.PlayTime = 5000
	d.Stats.ItemsBought = 40
	d.Orders.Gifts = 7
	eq(Orders.Roll(d, now, 50), true)
	eq(d.Orders.Day, 20_000)
	eq(table.concat(d.Orders.Picks, ","), "Earn,Build,Play", "day 20000 is the first set")
	eq(Orders.Roll(d, now + 3600, 50), false, "the same day keeps its orders")

	-- Each starts from zero, whatever was done before today.
	local view = Orders.View(d)
	eq(#view, 5, "the chain's order, three daily orders and the bonus")
	for slot = 1, 3 do
		local progress, goal = Orders.DailyProgress(d, slot)
		eq(progress, 0)
		truthy(goal >= 1)
	end
	eq(d.Orders.Goal[1], 30_000, "Earn: ten minutes of a $50/s income")
	eq(d.Orders.Goal[2], 15)
	eq(d.Orders.Goal[3], 600)
	eq(Orders.Title(view[2]), "Earn $30K today")
	eq(Orders.Title(view[3]), "Build 15 things today")
	eq(Orders.Title(view[4]), "Play for 10 minutes today")

	-- "Earn" counts what the factory makes while the player plays: not
	-- rewards, cash packs or offline earnings (which only add to the total).
	Logic.AddCash(d, 1_000_000)
	eq((Orders.DailyProgress(d, 1)), 0, "reward cash doesn't count")
	d.Owned.A_Dropper1 = true
	local made = Logic.Tick(d, ctx(), 3, false)
	truthy(made > 0)
	near((Orders.DailyProgress(d, 1)), made, nil, "income does")
	d.Owned.A_Dropper1 = nil
	d.Orders.Income -= made

	-- Not done: no claim.
	d.Orders.Income += 29_999
	local reward, reason = Logic.ClaimOrder(d, 1, now, 50)
	eq(reward, nil)
	truthy(string.find(reason, "isn't done"))
	eq(Logic.ClaimOrder(d, 4, now, 50), nil, "nor the bonus")

	-- Done: one claim, then never again today.
	d.Orders.Income += 1
	local cashBefore = d.Cash
	local label
	reward, label = Logic.ClaimOrder(d, 1, now, 50)
	truthy(reward)
	eq(label, "Daily Earn")
	eq(reward.Cash, 2000, "half a minute of income, or the minimum")
	eq(d.Cash, cashBefore + 2000)
	reward, reason = Logic.ClaimOrder(d, 1, now, 50)
	eq(reward, nil, "a double claim pays nothing")
	truthy(string.find(reason, "already"))
	eq(d.Cash, cashBefore + 2000)

	-- The bonus needs all three done, and is paid once.
	d.Stats.ItemsBought += 15
	eq(Orders.DailyDone(d), 2)
	eq(Logic.ClaimOrder(d, 4, now, 50), nil, "two of three: no bonus")
	d.Stats.PlayTime += 600
	eq(Orders.DailyDone(d), 3)
	cashBefore = d.Cash
	reward, label = Logic.ClaimOrder(d, 4, now, 200)
	truthy(reward, "the bonus can be claimed before each order is")
	eq(label, "Daily Bonus")
	local bonusCap = math.floor(Orders.CASH_CAP_SHARE * Logic.RebirthPrice(d.Rebirths))
	local bonusCash = math.max(Orders.BonusReward.Minimum, math.min(6_000, bonusCap))
	eq(reward.Cash, bonusCash, "half a minute of income, under the orders' share of the next rebirth")
	eq(reward.BoostSeconds, 45)
	eq(d.Cash, cashBefore + bonusCash)
	eq(Logic.ClaimOrder(d, 4, now, 200), nil, "the bonus is paid once")
	eq(d.Cash, cashBefore + bonusCash)
	truthy(Logic.ClaimOrder(d, 2, now, 50))
	truthy(Logic.ClaimOrder(d, 3, now, 50))
	eq(Orders.Focus(Orders.View(d)).Slot, 0, "with today's orders claimed the strip goes back to the chain")

	-- Midnight UTC: new orders, new baselines, nothing carried over.
	local tomorrow = now + DAY
	eq(Orders.Roll(d, tomorrow, 50), true)
	eq(d.Orders.Day, 20_001)
	eq(table.concat(d.Orders.Picks, ","), "Earn,Gifts,Rebirth")
	eq(d.Orders.Bonus, false)
	for slot = 1, 3 do
		eq(d.Orders.Claimed[slot], false)
		eq((Orders.DailyProgress(d, slot)), 0)
	end
	-- Orders finished yesterday but never claimed are not lost at midnight:
	-- the roll pays them (and the bonus, with all three done).
	local late = Logic.NewData(0)
	late.Rebirths = 1
	Orders.Roll(late, now, 50)
	late.Orders.Income += 1e9
	late.Stats.ItemsBought += 15
	late.Stats.PlayTime += 600
	-- A claim that arrives after midnight changes nothing by itself...
	reward, reason = Logic.ClaimOrder(late, 1, tomorrow, 50)
	eq(reward, nil)
	truthy(string.find(reason, "New daily orders"), "it says there are new orders")
	eq(late.Orders.Day, 20_000)
	eq(late.Cash, 0)
	-- ...the roll, which the server does first, pays.
	local sized = 0
	local function goalIncome(): number
		sized += 1
		return 80
	end
	local paid = Logic.RollOrders(late, tomorrow, 50, goalIncome)
	local labels = {}
	for _, order in paid do
		table.insert(labels, order.Label)
	end
	eq(table.concat(labels, ","), "Daily Earn,Daily Build,Daily Play,Daily Bonus")
	eq(late.Cash, 2000 + 5000, "the Earn order's cash and the bonus's")
	eq(late.BoostSeconds, 30 + 30 + 45)
	eq(late.Orders.Day, 20_001)
	eq(late.Orders.Goal[1], 48_000, "the new Earn order is sized from the income given for it")
	eq(sized, 1)
	eq(#Logic.RollOrders(late, tomorrow, 50, goalIncome), 0, "once")
	eq(sized, 1, "the income for the goal is only worked out for a roll")
	eq(late.Cash, 7000)
	for slot = 1, 3 do
		eq(late.Orders.Claimed[slot], false, "today's orders start unclaimed")
	end
	eq(late.Orders.Bonus, false)
	-- Claimed orders aren't paid again, unfinished ones aren't paid at all,
	-- and two of three is no bonus.
	local part = Logic.NewData(0)
	part.Rebirths = 1
	Orders.Roll(part, now, 50)
	part.Orders.Income += 1e9
	part.Stats.ItemsBought += 15
	truthy(Logic.ClaimOrder(part, 1, now, 50))
	local partCash = part.Cash
	paid = Logic.RollOrders(part, tomorrow, 50, goalIncome)
	eq(#paid, 1)
	eq(paid[1].Label, "Daily Build")
	eq(part.Cash, partCash)
	eq(part.BoostSeconds, 30)
	-- With nothing left over, a roll pays nothing.
	local idle = Logic.NewData(0)
	idle.Rebirths = 1
	eq(#Logic.RollOrders(idle, now, 50, goalIncome), 0, "the first roll has no yesterday")
	eq(#Logic.RollOrders(idle, tomorrow, 50, goalIncome), 0)
	eq(idle.Cash, 0)

	-- A server whose clock is behind doesn't hand the day out again.
	eq(Orders.Roll(d, now, 50), false)
	eq(d.Orders.Day, 20_001)

	-- Rebirthing today finishes the rebirth order.
	d.Rebirths += 1
	eq((Orders.DailyProgress(d, 3)), 1)
	truthy(Logic.ClaimOrder(d, 3, tomorrow, 50))

	-- With nearly everything built, "Build" makes way for another order.
	local full = Logic.NewData(0)
	full.Rebirths = 1
	for _, item in Catalog.Items do
		if item.MinRebirth <= 1 then
			full.Owned[item.Id] = true
		end
	end
	Orders.Roll(full, now, 50)
	eq(table.concat(full.Orders.Picks, ","), "Earn,Play,Gifts", "nothing left to build: another order instead")
	for day = 0, 9 do
		local other = Logic.NewData(0)
		other.Rebirths = 3
		Orders.Roll(other, (20_000 + day) * DAY, 0)
		eq(#other.Orders.Picks, 3, "three orders every day")
		truthy(other.Orders.Goal[1] >= 1 and other.Orders.Goal[2] >= 1 and other.Orders.Goal[3] >= 1)
	end
end)

test("Orders: a daily order for free gifts is only asked while enough gifts are left", function()
	-- Free gifts start again each visit and there are only so many. Late in
	-- a long visit "Open 3 free gifts" could not be finished without
	-- rejoining, so it is only picked while 3 can still be opened.
	local gifts = #Config.Gifts
	local asked = 0
	for day = 0, 4 do
		local now = (20_000 + day) * DAY
		local plenty = Logic.NewData(0)
		plenty.Rebirths = 1
		Orders.Roll(plenty, now, 50, gifts)
		local same = Logic.NewData(0)
		same.Rebirths = 1
		Orders.Roll(same, now, 50)
		eq(
			table.concat(plenty.Orders.Picks, ","),
			table.concat(same.Orders.Picks, ","),
			"all gifts left: the usual orders"
		)
		if table.find(plenty.Orders.Picks, "Gifts") then
			asked += 1
		end
		for left = 0, 3 do
			local d = Logic.NewData(0)
			d.Rebirths = 1
			d.Orders.Gifts = gifts - left
			Orders.Roll(d, now, 50, left)
			eq(#d.Orders.Picks, 3, "three orders whatever is left")
			eq(
				table.find(d.Orders.Picks, "Gifts") ~= nil,
				left >= 3 and table.find(plenty.Orders.Picks, "Gifts") ~= nil,
				"day " .. day .. ", " .. left .. " gifts left"
			)
			local seen = {}
			for slot, id in d.Orders.Picks do
				truthy(not seen[id], "no order twice")
				seen[id] = true
				truthy(d.Orders.Goal[slot] >= 1)
			end
		end
	end
	eq(asked, 3, "the gifts order comes up 3 days in 5")
	-- With nothing left to build either, it stood in on a fourth day.
	local full = Logic.NewData(0)
	full.Rebirths = 1
	for _, item in Catalog.Items do
		if item.MinRebirth <= 1 then
			full.Owned[item.Id] = true
		end
	end
	Orders.Roll(full, 20_000 * DAY, 50, 2)
	eq(table.concat(full.Orders.Picks, ","), "Earn,Play,Rebirth", "neither Build nor Gifts: two others")
	-- Logic.RollOrders passes the count on.
	local viaLogic = Logic.NewData(0)
	viaLogic.Rebirths = 1
	Logic.RollOrders(viaLogic, 20_001 * DAY, 50, function(): number
		return 50
	end, 1)
	eq(table.find(viaLogic.Orders.Picks, "Gifts"), nil)

	-- An order picked before (an older save, an older server) that can't be
	-- finished any more is swapped for another; the rest of the day stays.
	local d = Logic.NewData(0)
	d.Rebirths = 1
	local now = 20_001 * DAY
	Orders.Roll(d, now, 50)
	eq(table.concat(d.Orders.Picks, ","), "Earn,Gifts,Rebirth")
	local sized = 0
	local function income(): number
		sized += 1
		return 50
	end
	eq(Orders.Repair(d, 8, income), false, "enough gifts left: nothing changes")
	eq(Orders.Repair(d, 3, income), false)
	Orders.NoteGift(d)
	eq(Orders.Repair(d, 2, income), false, "one opened, two to go, two left")
	eq(table.concat(d.Orders.Picks, ","), "Earn,Gifts,Rebirth")
	d.Stats.PlayTime = 5000
	eq(Orders.Repair(d, 1, income), true, "two to go with one left: impossible")
	eq(table.concat(d.Orders.Picks, ","), "Earn,Play,Rebirth", "Play stands in, the others stay")
	eq(d.Orders.Goal[2], 600)
	eq((Orders.DailyProgress(d, 2)), 0, "and starts from zero now")
	eq(sized, 0, "(no income needed for Play)")
	eq(Orders.Repair(d, 0, income), false, "nothing more to swap")
	eq(Orders.Focus(Orders.View(d)).Key ~= "Gifts", true)
	-- A finished or claimed gifts order is left alone, with no gifts left.
	local done = Logic.NewData(0)
	done.Rebirths = 1
	Orders.Roll(done, now, 50)
	done.Orders.Gifts += 3
	eq(Orders.Repair(done, 0, income), false, "finished: it only waits to be claimed")
	truthy(Logic.ClaimOrder(done, 2, now, 50))
	eq(Orders.Repair(done, 0, income), false)
	eq(done.Orders.Picks[2], "Gifts")
	-- When Play is already there, the next spare: Earn (sized from the income) or Rebirth.
	local other = Logic.NewData(0)
	other.Rebirths = 1
	Orders.Roll(other, 20_002 * DAY, 50)
	eq(table.concat(other.Orders.Picks, ","), "Build,Play,Gifts")
	eq(Orders.Repair(other, 2, income), true)
	eq(table.concat(other.Orders.Picks, ","), "Build,Play,Earn")
	eq(other.Orders.Goal[3], 30_000)
	eq(sized, 1)
	local last = Logic.NewData(0)
	last.Rebirths = 1
	Orders.Roll(last, 20_004 * DAY, 50)
	eq(table.concat(last.Orders.Picks, ","), "Build,Gifts,Earn")
	last.Orders.Picks[1], last.Orders.Goal[1], last.Orders.Base[1] = "Play", 600, 0
	eq(Orders.Repair(last, 0, income), true)
	eq(table.concat(last.Orders.Picks, ","), "Play,Rebirth,Earn")
	-- No daily orders yet: nothing to repair.
	eq(Orders.Repair(Logic.NewData(0), 0, income), false)
end)

test("Orders: saved, repaired and sent to the client", function()
	local now = 20_000 * DAY
	local d = Logic.NewData(now)
	eq(d.Orders.Index, 1)
	d.Rebirths = 2
	d.Orders.Index = 9
	d.Orders.Collects = 12
	d.Orders.Gifts = 4
	Orders.Roll(d, now, 100)
	d.Orders.Claimed[2] = true
	d.Orders.Bonus = true
	d.Orders.Income = 1234.5
	local back = Logic.Reconcile(d, now)
	eq(back.Orders.Bonus, true, "a claimed bonus stays claimed")
	eq(back.Orders.Income, 1234.5)
	local reclaimed, why = Logic.ClaimOrder(back, 4, now, 100)
	eq(reclaimed, nil)
	truthy(string.find(why, "already"), "and can't be claimed again after a rejoin")
	eq(back.Orders.Index, 9)
	eq(back.Orders.Collects, 12)
	eq(back.Orders.Gifts, 4)
	eq(back.Orders.Day, 20_000)
	eq(table.concat(back.Orders.Picks, ","), table.concat(d.Orders.Picks, ","))
	eq(back.Orders.Goal[1], d.Orders.Goal[1])
	eq(back.Orders.Claimed[2], true)
	eq(back.Orders.Claimed[1], false)

	-- Saves from before orders existed, and garbage.
	eq(Logic.Reconcile({ Cash = 5 }, now).Orders.Index, 1)
	for _, junk in { 5, "x", {}, { Index = "2" }, { Index = 0 / 0 }, { Index = -4, Collects = -1, Gifts = math.huge } } do
		local o = Logic.Reconcile({ Orders = junk }, now).Orders
		eq(o.Index, 1)
		eq(o.Collects, 0)
		eq(o.Gifts, 0)
		eq(o.Income, 0)
		eq(o.Bonus, false)
		eq(o.Day, 0)
		eq(#o.Picks, 0)
	end
	eq(Logic.Reconcile({ Orders = { Index = 1e9 } }, now).Orders.Index, #Orders.Chain + 1)
	eq(Logic.Reconcile({ Orders = { Index = 3.7 } }, now).Orders.Index, 3)
	-- Daily orders that don't add up are dropped (and picked again later).
	local function daily(change: (any) -> ()): any
		local raw = Logic.Reconcile(d, now)
		change(raw.Orders)
		return Logic.Reconcile(raw, now).Orders
	end
	eq(
		daily(function(o)
			o.Picks[2] = "Nope"
		end).Day,
		0,
		"an unknown order"
	)
	eq(
		daily(function(o)
			o.Picks[2] = o.Picks[1]
		end).Day,
		0,
		"the same order twice"
	)
	eq(
		daily(function(o)
			o.Goal[3] = 0
		end).Day,
		0,
		"an order with no goal"
	)
	eq(
		daily(function(o)
			o.Base = nil
		end).Day,
		0,
		"no baselines"
	)
	eq(
		daily(function(o)
			o.Day = 1e12
		end).Day,
		20_001,
		"a day far in the future is pulled back, so the orders change again"
	)
	local repaired = daily(function(o)
		o.Picks[2] = "Nope"
	end)
	local fixed = Logic.NewData(now)
	fixed.Rebirths = 1
	fixed.Orders = repaired
	eq(Orders.Roll(fixed, now, 10), true, "dropped orders are picked afresh")

	-- The view survives the trip to the client.
	local view = Orders.View(d)
	local text = Orders.Encode(view)
	local decoded = Orders.Decode(text)
	eq(#decoded, #view)
	for i, entry in view do
		for _, key in { "Slot", "Key", "Progress", "Goal", "Claimed" } do
			eq(decoded[i][key], entry[key], "entry " .. i .. " " .. key)
		end
	end
	eq(#Orders.Decode(nil), 0)
	eq(#Orders.Decode(42), 0)
	eq(#Orders.Decode("rubbish"), 0)
end)

test("Orders: the strip shows a finished order first, then the one closest to done", function()
	local function entry(slot: number, key: string, progress: number, goal: number, claimed: boolean?): any
		return { Slot = slot, Key = key, Progress = progress, Goal = goal, Claimed = claimed == true }
	end
	eq(Orders.Focus({}), nil)
	eq(Orders.Focus({ entry(0, "7", 1, 4) }).Slot, 0)
	local view = {
		entry(0, "7", 1, 4),
		entry(1, "Earn", 800, 1000),
		entry(2, "Play", 100, 600),
		entry(3, "Gifts", 0, 3),
		entry(4, "Bonus", 0, 3),
	}
	eq(Orders.Focus(view).Slot, 1, "80% done beats 25%")
	view[3].Progress = 600
	eq(Orders.Focus(view).Slot, 2, "a finished order comes first")
	view[3].Claimed = true
	eq(Orders.Focus(view).Slot, 1, "until it is claimed")
	view[2].Progress, view[4].Progress, view[5].Progress = 1000, 3, 3
	view[2].Claimed, view[4].Claimed = true, true
	eq(Orders.Focus(view).Slot, 4, "the bonus shows once all three are done")
	view[5].Claimed = true
	eq(Orders.Focus(view).Slot, 0)
	eq(Orders.Focus({ entry(1, "Earn", 5, 5, true), entry(4, "Bonus", 3, 3, true) }), nil, "nothing left today")

	eq(Orders.RewardText({ BoostSeconds = 45 }), "45 sec of 2x cash")
	eq(Orders.RewardText({ BoostSeconds = 90 }), "1.5 min of 2x cash")
	eq(Orders.RewardText({ BoostSeconds = 180 }), "3 min of 2x cash")
	eq(Orders.RewardText({ IncomeMinutes = 1, Minimum = 100 }), "bonus cash")
	eq(Orders.RewardText(Orders.BonusReward), "bonus cash + 45 sec of 2x cash")
	-- Counters go in labels that aren't translated; what is translated is
	-- a short list of rewards.
	for _, def in Orders.Chain do
		truthy(Format.Translatable(Orders.RewardText(def.Reward)))
	end
	eq(Orders.ProgressText(entry(0, "5", 120, 500)), "$120/$500")
	eq(Orders.ProgressText(entry(0, "7", 3, 4)), "3/4")
	eq(Orders.ProgressText(entry(3, "Play", 250, 600)), "4/10 min")
	eq(Orders.ProgressText(entry(1, "Earn", 1250, 30000)), "$1.25K/$30K")
	-- Late in the game the amounts are huge: they read as cash does
	-- everywhere else, and survive the trip to the client.
	eq(Orders.Title(entry(1, "Earn", 0, 1_019_700_000)), "Earn $1.01B today")
	eq(Orders.Title(entry(1, "Earn", 0, 1.26818e12)), "Earn $1.26T today")
	eq(Orders.ProgressText(entry(1, "Earn", 634_091e6, 1.26818e12)), "$634B/$1.26T")
	for _, goal in { 30_000, 2 ^ 53, 9.3e18, 1.5e25, 3e40 } do
		local text = Orders.Encode({ entry(1, "Earn", goal / 2, goal) })
		truthy(not string.find(text, "[e%-%.]"), "digits only: " .. text)
		local back = Orders.Decode(text)
		eq(#back, 1, "an Earn order of " .. goal .. " reaches the client")
		near(back[1].Goal, goal, 1e-9)
		near(back[1].Progress, goal / 2, 1e-9)
		truthy(not string.find(Orders.Title(back[1]), "e+", 1, true), Orders.Title(back[1]))
	end
	eq(Orders.Encode({ entry(1, "Earn", 0 / 0, math.huge) }), "1:Earn:0:0:0", "broken numbers are sent as 0")
	eq(Orders.Title(entry(0, "4", 0, 1)), "Build the Slime Mixer")
end)

test("Guide: machines before decor, and the collect pad when the wallet buys nothing", function()
	local function choose(buttons: { string }, cash: number, bank: number, income: number): string
		local c = Guide.Choose(buttons, cash, bank, income)
		if not c then
			return "nothing"
		end
		return c.Action .. " " .. (if c.Item then c.Item.Id else "-")
	end
	eq(choose({ "A_Dropper1" }, 0, 0, 0), "Buy A_Dropper1", "the free dropper first")
	-- Just built it: nothing is affordable. The collect pad comes up only
	-- once the cash on the plot pays for what is next (a trip to the pad
	-- for less would buy nothing).
	eq(choose({ "A_Dropper2", "Floor" }, 0, 0, 1), "Wait A_Dropper2")
	eq(choose({ "A_Dropper2", "Floor" }, 0, 1, 1), "Wait A_Dropper2", "$1 on the plot buys nothing yet")
	eq(choose({ "A_Dropper2", "Floor" }, 10, 4, 1), "Wait A_Dropper2")
	eq(Guide.Choose({ "A_Dropper2", "Floor" }, 10, 4, 1).Seconds, 1, "the wait counts the cash on the plot")
	eq(choose({ "A_Dropper2", "Floor" }, 10, 5, 1), "Collect A_Dropper2", "wallet plus plot pays for it: collect")
	eq(choose({ "A_Dropper2", "Floor" }, 0, 15, 1), "Collect A_Dropper2")
	-- As the plot's cash grows the advice goes one way only: wait, collect, buy.
	local order = { ["Wait A_Dropper2"] = 1, ["Collect A_Dropper2"] = 2, ["Buy A_Dropper2"] = 3 }
	local last = 0
	for bank = 0, 30 do
		local now = order[choose({ "A_Dropper2", "Floor" }, 2, bank, 1)]
		truthy(now and now >= last and now < 3, "bank $" .. bank)
		last = now
	end
	eq(last, 2)
	eq(choose({ "A_Dropper2", "Floor" }, 15, 0, 1), "Buy A_Dropper2")
	local wait = Guide.Choose({ "A_Dropper2", "Floor" }, 3, 0, 1)
	eq(wait.Action, "Wait")
	eq(wait.Seconds, 12, "$12 short at $1/s")
	eq(wait.Price, 15, "the price of what the cash is for")
	eq(Guide.Choose({ "A_Dropper2" }, 3, 0, 0).Seconds, math.huge, "no income: no promise")

	-- Decor is cheapest here, but the machine comes first...
	eq(choose({ "Floor", "A_Upgrader1" }, 40, 0, 2), "Wait A_Upgrader1", "the Mixer is 10 s away: wait for it")
	eq(choose({ "Floor", "A_Upgrader1" }, 60, 0, 2), "Buy A_Upgrader1")
	eq(choose({ "Floor", "A_Upgrader1" }, 40, 5, 2), "Wait A_Upgrader1")
	eq(choose({ "Floor", "A_Upgrader1" }, 40, 20, 2), "Collect A_Upgrader1")
	-- ...unless the next machine is a long way off and the decor can be bought now.
	eq(choose({ "Fence", "B_Line" }, 200, 0, 10), "Buy Fence", "the conveyor is 100 s away")
	eq(choose({ "Fence", "B_Line" }, 200, 600, 10), "Wait B_Line", "(40 s away with the cash on the plot)")
	eq(choose({ "Fence", "B_Line" }, 200, 1000, 10), "Collect B_Line")
	eq(choose({ "Fence", "B_Line" }, 20, 200, 1), "Collect Fence", "far from the conveyor: collect for the decor")
	eq(choose({ "Fence", "B_Line" }, 100, 0, 10), "Wait B_Line", "decor that can't be paid for isn't saved up for")
	eq(choose({ "Fence", "B_Line" }, 1200, 0, 10), "Buy B_Line")
	-- With only decor left, the cheapest of it.
	eq(choose({ "Towers", "Fountain" }, 70_000, 0, 10), "Buy Fountain")
	eq(choose({ "Towers", "Fountain" }, 10, 0, 10), "Wait Fountain")
	eq(choose({ "Towers", "Fountain" }, 10, 50, 10), "Wait Fountain")
	-- Nothing left to buy: collect toward the rebirth, or nothing.
	eq(choose({}, 100, 50, 10), "Collect -")
	eq(choose({}, 100, 0.4, 10), "nothing")
	eq(choose({ "NoSuchItem" }, 100, 0, 10), "nothing")

	-- After a few rebirths machines cost more than in the catalog: the guide
	-- goes by the prices it is given.
	local function double(item: any): number
		return item.Price * 2
	end
	eq(Guide.Choose({ "A_Dropper2" }, 15, 0, 1, double).Action, "Wait", "the catalog price isn't enough")
	eq(Guide.Choose({ "A_Dropper2" }, 15, 0, 1, double).Seconds, 15)
	local buy = Guide.Choose({ "A_Dropper2" }, 30, 0, 1, double)
	eq(buy.Action, "Buy")
	eq(buy.Price, 30)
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
				if Logic.ItemPrice(d.Rebirths, item) <= d.Cash and (best == nil or item.Price < best.Price) then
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
		local cheapest = math.huge
		for key, info in Config.Lab.Upgrades do
			local level = Logic.UpgradeLevel(d, key)
			if info.MaxLevel == 0 or level < info.MaxLevel then
				cheapest = math.min(cheapest, Logic.UpgradeCost(key, level))
			end
		end
		truthy(d.Goo >= cheapest, "after every rebirth there is something to buy in the Lab")
		spendGoo(d)
	end
	eq(d.Rebirths, 6)
	eq(d.Owned.SlimeRocket, nil, "rebirth resets the factory")
	for _, line in summary do
		print("      " .. line)
	end
end)

-- The same bot, with or without the Factory Orders: it claims every order the
-- moment it is done (the daily reward at one minute, a free gift every five,
-- the daily orders from the first rebirth). Returns how long each rebirth
-- took, and the seconds of 2x the orders gave before the first one.
local function playWithOrders(claim: boolean, rebirths: number): ({ number }, number)
	local d = Logic.NewData(0)
	local c = ctx()
	local now = 20_000 * DAY
	local times = {}
	local earlyBoost = 0
	for r = 0, rebirths - 1 do
		local t = 0
		while true do
			Logic.Tick(d, c, 1, false)
			t += 1
			now += 1
			assert(t < 6 * 3600, "could not rebirth within 6 hours")
			if t % 10 == 0 and Logic.Collect(d) > 0 then
				Orders.NoteCollect(d)
			end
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
			end
			if claim then
				if t == 60 and r == 0 then
					d.LastDailyClaim = now
				end
				if t % 300 == 0 then
					Orders.NoteGift(d)
				end
				local income = Logic.RewardIncome(d, c)
				Logic.RollOrders(d, now, income, function(): number
					return Logic.ReturnIncome(d, c)
				end)
				for slot = 0, Orders.BONUS_SLOT do
					while true do
						local reward = Logic.ClaimOrder(d, slot, now, income)
						if not reward then
							break
						end
						if r == 0 then
							earlyBoost += reward.BoostSeconds
						end
					end
				end
			end
			if Logic.CanRebirth(d) and Logic.OwnsEverything(d) then
				break
			end
		end
		table.insert(times, t)
		assert(Logic.Rebirth(d))
		spendGoo(d)
	end
	return times, earlyBoost
end

test("Orders are goals, not a second income: claiming them all barely shortens a rebirth", function()
	local plain = playWithOrders(false, 4)
	local with, earlyBoost = playWithOrders(true, 4)
	for r = 1, 4 do
		local saved = 1 - with[r] / plain[r]
		print(
			string.format(
				"      R%d: %.1f min without orders, %.1f min claiming every order (%.0f%% shorter)",
				r - 1,
				plain[r] / 60,
				with[r] / 60,
				saved * 100
			)
		)
		-- (Relative, so it holds whatever the rebirths cost. The first
		-- rebirth is held tighter: later ones can take in a whole day of
		-- daily orders and several of the chain's.)
		local most = if r == 1 then 0.2 else 0.25
		truthy(
			saved <= most,
			string.format(
				"claiming every order shortens Rebirth %d by at most %d%% (%.0f%%)",
				r - 1,
				most * 100,
				saved * 100
			)
		)
		truthy(with[r] <= plain[r], "and never makes it longer")
	end
	truthy(earlyBoost <= 120, "at most two minutes of free 2x before the first rebirth: " .. earlyBoost .. " s")

	-- What the rewards add up to, whatever the pace.
	local chainBoost, beforeRebirth, seenRebirth = 0, 0, false
	for _, def in Orders.Chain do
		seenRebirth = seenRebirth or def.Kind == "Rebirths"
		local boost = def.Reward.BoostSeconds or 0
		chainBoost += boost
		if not seenRebirth then
			beforeRebirth += boost
		end
		truthy(
			(def.Reward.IncomeMinutes or 0) <= 0.5,
			"an order's cash is seconds of income, not minutes: " .. def.Title
		)
	end
	truthy(beforeRebirth <= 120, "the chain gives at most 2 minutes of 2x before the first rebirth order")
	truthy(chainBoost <= 10 * 60, "and at most 10 minutes in all: " .. chainBoost .. " s")
	-- A day of daily orders, bonus included, is a small part of the 30-minute
	-- boost the shop sells.
	local shopBoost = Config.Products.Boost30.BoostSeconds
	for day = 0, 9 do
		local d = Logic.NewData(0)
		d.Rebirths = 3
		Orders.Roll(d, (20_000 + day) * DAY, 100)
		local boost = Orders.BonusReward.BoostSeconds or 0
		for _, id in d.Orders.Picks do
			boost += Orders.Daily[id].Reward.BoostSeconds or 0
		end
		truthy(boost <= shopBoost / 6, "day " .. day .. ": " .. boost .. " s of 2x from daily orders")
	end
end)

test("A quick second rebirth keeps the better factory for sizing rewards", function()
	local c = ctx()
	local d = fullFactory(5)
	local income = Logic.ReturnIncome(d, c)
	d.Cash = Logic.RebirthPrice(5)
	truthy(Logic.Rebirth(d))
	local kept = Logic.ReturnIncome(d, c)
	truthy(kept > income, "(the full factory, at the new multiplier)")
	-- Back after a night away with enough to rebirth at once, with only
	-- the first dropper built.
	d.Owned.A_Dropper1 = true
	d.Cash = Logic.RebirthPrice(6)
	truthy(Logic.Rebirth(d))
	truthy(Logic.ReturnIncome(d, c) > kept, "the full factory still sizes the rewards")
	eq(d.LastFactory.SlimePump, true)
	local price = Logic.RebirthPrice(7)
	eq(Logic.DailyCash(7, Logic.ReturnIncome(d, c), 7), price, "day 7 is still a whole rebirth")
	eq(Logic.CashPackAmount(Config.Products.CashMedium, Logic.ReturnIncome(d, c), 7), price, "and so is a Barrel")
	-- A better factory replaces it, as before.
	local better = fullFactory(7)
	better.LastFactory = { A_Dropper1 = true }
	better.Cash = price
	truthy(Logic.Rebirth(better))
	eq(better.LastFactory.SlimeRocket, true)
end)

test("The basis a reward is topped up from doesn't follow later Lab upgrades", function()
	local c = ctx()
	local d = fullFactory(3)
	d.Upgrades.CashBoost = 2
	local basis = Logic.ReturnBasis(d)
	local income = Logic.RewardIncome(basis, c)
	d.Upgrades.CashBoost = 30
	d.Upgrades.DropperSpeed = 5
	eq(Logic.RewardIncome(basis, c), income, "the copy keeps the levels it was made with")
	eq(basis.Upgrades.CashBoost, 2)
	truthy(Logic.ReturnIncome(d, c) > income, "(the save itself has the new ones)")
end)

test("An order finished before a rebirth and claimed after it is not lost", function()
	local c = ctx()
	-- "Earn $250K in total" is done just as the first rebirth can be paid.
	local d = fullFactory(0)
	d.Orders.Index = 15
	eq(Orders.Chain[15].Title, "Earn $250K in total")
	d.TotalEarned = 300_000
	d.Cash = Logic.RebirthPrice(0)
	local before = table.clone(d)
	before.Orders = table.clone(d.Orders)
	local claimedFirst = Logic.ClaimOrder(before, 0, 1000, Logic.ReturnIncome(before, c))
	truthy(Logic.Rebirth(d))
	eq(Logic.RewardIncome(d, c), 0, "(the new factory makes nothing yet)")
	local claimedAfter = Logic.ClaimOrder(d, 0, 1000, Logic.ReturnIncome(d, c))
	truthy(claimedFirst and claimedAfter)
	truthy(
		claimedAfter.Cash >= claimedFirst.Cash,
		"it pays no less after the rebirth: " .. claimedAfter.Cash .. " and " .. claimedFirst.Cash
	)
	truthy(claimedAfter.Cash > Orders.Chain[15].Reward.Minimum - 1)
	-- And never much: cash is worth most right after a rebirth.
	for _, rebirths in { 1, 3, 8 } do
		local late = fullFactory(rebirths)
		late.Cash = Logic.RebirthPrice(rebirths)
		truthy(Logic.Rebirth(late))
		late.Orders.Index = 17
		late.Owned.C_Line = true
		local reward = Logic.ClaimOrder(late, 0, 1000, Logic.ReturnIncome(late, c))
		local price = Logic.RebirthPrice(late.Rebirths)
		truthy(
			reward and reward.Cash == math.floor(Orders.CASH_CAP_SHARE * price),
			"0.2% of the next rebirth at Rebirth " .. late.Rebirths
		)
	end
end)

test("Look checks: slime in glass, covered signs, flickering faces and hidden floating text are caught", function()
	local B = require("../tools/lib/Build")
	local Visuals = require("../tools/lib/Visuals")
	local V3, CF, Enum = B.Vector3, B.CFrame, B.Enum
	local function entries(model: any, transform: any?): { any }
		local list = {}
		for _, d in model:GetDescendants() do
			if d:IsA("BasePart") then
				table.insert(
					list,
					{ Part = d, CFrame = if transform then transform * d.CFrame else d.CFrame, Owner = "Test" }
				)
			end
		end
		return list
	end
	-- Anywhere on the map, turned: plots face eight ways.
	local turned = CF.new(40, 3, -20) * CF.Angles(0, math.rad(45), 0)

	-- 1. A tank: see-through slime inside glass is hidden, opaque slime is not.
	local tank = B.model(nil, "Tank")
	B.cylinder(
		tank,
		CF.new(0, 5, 0),
		4,
		4,
		B.Palette.Glass,
		{ Name = "Glass", Material = Enum.Material.Glass, Transparency = 0.5 }
	)
	local slime = B.cylinder(tank, CF.new(0, 4.6, 0), 3, 3.4, B.Palette.Slime, { Name = "Slime", Transparency = 0.1 })
	eq(#Visuals.HiddenInGlass(entries(tank, turned)), 1)
	slime.Transparency = 0
	eq(#Visuals.HiddenInGlass(entries(tank, turned)), 0)

	-- 2. A sign: a plate or a ball in front of the text is caught, and one
	-- behind the board or beside the text is fine.
	local sign = B.model(nil, "Sign")
	local board = B.box(sign, CF.new(0, 10, 0), V3.new(20, 4, 0.6), B.Palette.Darker, { Name = "Board" })
	B.surfaceText(board, Enum.NormalId.Back, "HELLO", nil, { Padding = 0.1 })
	local plate = B.box(sign, CF.new(0, 10, 0.35), V3.new(20.6, 4.6, 0.1), B.Palette.Pink, { Name = "Plate" })
	eq(#Visuals.CoveredSigns(entries(sign, turned)), 1)
	plate.CFrame = CF.new(0, 10, -0.35)
	eq(#Visuals.CoveredSigns(entries(sign, turned)), 0)
	local orb = B.ball(sign, CF.new(8.5, 10, 0), 2.4, B.Palette.Slime, { Name = "Orb" })
	eq(#Visuals.CoveredSigns(entries(sign, turned)), 1, "(a ball over the last letter)")
	orb.CFrame = CF.new(8.5, 13, 0)
	eq(#Visuals.CoveredSigns(entries(sign, turned)), 0)
	local guiEntry = entries(sign, turned)[1]
	local normal = Visuals.FaceNormal(guiEntry, board:FindFirstChildOfClass("SurfaceGui"))
	local back = turned:VectorToWorldSpace(V3.new(0, 0, 1))
	truthy((normal - back).Magnitude < 1e-4, "the Back face looks along the part's +Z")

	-- 3. Flush faces of two colours flicker. Not when they look the same,
	-- when one stands proud, or when the shared face is buried in a third part.
	local gate = B.model(nil, "Gate")
	local pillar = B.box(gate, CF.new(0, 4.6, 3.9), V3.new(1.8, 9.2, 1.8), B.Palette.Dark, { Name = "Pillar" })
	local top = B.box(gate, CF.new(0, 9.9, 0), V3.new(3.4, 1.8, 9.6), B.Palette.White, { Name = "Top" })
	eq(#Visuals.CoplanarFaces(entries(gate, turned)), 1)
	pillar.Color = top.Color
	eq(#Visuals.CoplanarFaces(entries(gate, turned)), 0, "(same look)")
	pillar.Color = B.rgb(B.Palette.Dark)
	top.Size = V3.new(3.4, 1.8, 9.9)
	eq(#Visuals.CoplanarFaces(entries(gate, turned)), 0, "(the top overhangs)")
	top.Size = V3.new(3.4, 1.8, 9.6)
	B.box(gate, CF.new(0, 9, 5.8), V3.new(4, 4, 2), B.Palette.Stone, { Name = "Cover" })
	eq(#Visuals.CoplanarFaces(entries(gate, turned)), 0, "(buried)")

	-- 4. Floating text, a 5 x 1.75 card that turns to face the camera, is
	-- hidden by a part it starts in or rises through, or that comes within
	-- half its width of its path, by the part's real shape. Invisible parts
	-- don't count; see-through Glass does.
	local rocket = B.model(nil, "Rocket")
	B.cylinder(rocket, CF.new(0, 8, 0), 12, 4, B.Palette.White, { Name = "Body" })
	B.box(rocket, CF.new(0, 20, 0), V3.new(1, 1, 1), B.Palette.White, { Name = "Anchor", Transparency = 1 })
	local function blockers(x: number, y: number, z: number): { string }
		local from = turned:PointToWorldSpace(V3.new(x, y, z))
		return Visuals.PopupBlockers(entries(rocket, turned), from, 3.5, 2.5, 0.875)
	end
	local inside = blockers(0, 12, 0)
	eq(#inside, 1)
	truthy(string.find(inside[1], "Test.Body", 1, true), "names the part: " .. tostring(inside[1]))
	eq(#blockers(0, -2, 0), 1, "(rises into it)")
	eq(#blockers(4, 6, 0), 1, "(its end reaches the side)")
	eq(#blockers(4, 6, 4), 0, "(clear beside it)")
	eq(#blockers(3.2, 6, 3.2), 0, "(clear of the round side, inside its bounding square)")
	eq(#blockers(0, 18, 0), 0, "(over the invisible part)")
	local plate = B.box(rocket, CF.new(0, 30.33, 0), V3.new(1, 0.06, 1), B.Palette.Dark, { Name = "Plate" })
	eq(#blockers(0, 28, 0), 1, "(a thin plate across its path)")
	plate.Material = Enum.Material.Glass
	plate.Transparency = 0.55
	eq(#blockers(0, 28, 0), 1, "(see-through glass)")
	plate.Transparency = 1
	eq(#blockers(0, 28, 0), 0)
	-- Thin parts anywhere within reach, by their real shape: a pole 2.2 studs
	-- off at an odd angle, a post 1.35 to 1.75 studs off, a pipe lying across
	-- (caught at 2.5 studs off, not at 3.5) and a tilted bar.
	local thin = B.model(nil, "Thin")
	local function thinBlockers(): number
		local from = turned:PointToWorldSpace(V3.new(0, 50, 0))
		return #Visuals.PopupBlockers(entries(thin, turned), from, 3.5, 2.5, 0.875)
	end
	local a = math.rad(11.25)
	local pole = B.cylinder(thin, CF.new(2.2 * math.cos(a), 52, 2.2 * math.sin(a)), 8, 0.7, B.Palette.Dark, {})
	eq(thinBlockers(), 1, "(a pole)")
	pole.Parent = nil
	local post = B.box(thin, CF.new(1.55, 52, 0.3), V3.new(0.4, 8, 0.4), B.Palette.Dark, {})
	eq(thinBlockers(), 1, "(a post)")
	post.Parent = nil
	local wall = B.box(thin, CF.new(0, 52, 2.6), V3.new(6, 8, 0.4), B.Palette.Dark, {})
	eq(thinBlockers(), 1, "(a wall whose middle is out of reach but its face is not)")
	wall.CFrame = CF.new(0, 52, 2.8)
	eq(thinBlockers(), 0, "(a wall just out of reach)")
	wall.Parent = nil
	local pipe = B.cylinderX(thin, CF.new(0, 53, 2.5), 6, 1, B.Palette.Dark, {})
	eq(thinBlockers(), 1, "(a pipe lying across, 2.5 studs off)")
	pipe.CFrame = CF.new(0, 53, 3.5)
	eq(thinBlockers(), 0, "(a pipe lying across, 3.5 studs off)")
	pipe.Parent = nil
	local bar = B.box(
		thin,
		CF.new(1, 52, 1) * CF.Angles(math.rad(30), 0, math.rad(20)),
		V3.new(3, 0.3, 0.3),
		B.Palette.Dark,
		{}
	)
	eq(thinBlockers(), 1, "(a tilted bar)")
	bar.CFrame = CF.new(6, 52, 6) * CF.Angles(math.rad(30), 0, math.rad(20))
	eq(thinBlockers(), 0, "(a tilted bar out of reach)")
end)

test("Look checks: floating text meets leaning, thin and odd-shaped parts by their real shape", function()
	local B = require("../tools/lib/Build")
	local Visuals = require("../tools/lib/Visuals")
	local V3, CF, Enum = B.Vector3, B.CFrame, B.Enum
	local model = B.model(nil, "Probe")
	local function blockers(from: any, rise: number?): { string }
		local list = {}
		for _, d in model:GetDescendants() do
			if d:IsA("BasePart") then
				table.insert(list, { Part = d, CFrame = d.CFrame, Owner = "Probe" })
			end
		end
		return Visuals.PopupBlockers(list, from, rise or 3.5, 2.5, 0.875)
	end
	local function clear()
		for _, child in model:GetChildren() do
			child.Parent = nil
		end
	end
	local from = V3.new(0, 10, 0)

	-- A thin rod leaning through the path, whatever its two thicknesses.
	for _, size in { V3.new(3, 0.06, 0.06), V3.new(3, 0.06, 1), V3.new(3, 1, 0.06) } do
		B.part(model, {
			Name = "Rod",
			Shape = Enum.PartType.Cylinder,
			Size = size,
			CFrame = CF.new(0, 11, 0) * CF.Angles(0, 0, math.rad(45)),
		})
		eq(#blockers(from), 1, "(a leaning rod, " .. tostring(size) .. ")")
		clear()
	end

	-- A tall post leaning 0.8 degrees: leaning towards the path its top
	-- comes 0.23 studs within reach; leaning away it stays 0.11 short.
	local lean = math.rad(0.8)
	B.box(model, CF.new(3.05, 20, 0) * CF.Angles(0, 0, lean), V3.new(1, 40, 1), B.Palette.Dark, {})
	eq(#blockers(V3.new(0, 36, 0)), 1, "(a post leaning towards the path)")
	clear()
	B.box(model, CF.new(2.9, 20, 0) * CF.Angles(0, 0, -lean), V3.new(1, 40, 1), B.Palette.Dark, {})
	eq(#blockers(V3.new(0, 36, 0)), 0, "(a post leaning away)")
	clear()

	-- A rolled block whose upright face is 0.09 studs within reach, and one
	-- just out of it.
	local block =
		B.box(model, CF.new(0, 11, -3.41) * CF.Angles(0, 0, math.rad(30)), V3.new(4, 4, 2), B.Palette.Dark, {})
	eq(#blockers(from), 1, "(a rolled block's face, 0.09 within reach)")
	block.CFrame = CF.new(0, 11, -3.55) * CF.Angles(0, 0, math.rad(30))
	eq(#blockers(from), 0, "(a rolled block's face, 0.05 out of reach)")
	clear()

	-- A pipe lying level 3.4 studs off reaches in only near its middle
	-- height, 1.6 studs up from where the text starts.
	B.cylinderX(model, CF.new(0, 12, 3.4), 6, 2, B.Palette.Dark, { Name = "Pipe" })
	local pipe = blockers(from)
	eq(#pipe, 1)
	truthy(string.find(pipe[1] or "", "1.6 studs up", 1, true), "says where it reaches in: " .. tostring(pipe[1]))
	clear()

	-- Touching doesn't count, for a ball as for anything else.
	local ball = B.ball(model, CF.new(3.4995, 11, 0), 2, B.Palette.Dark, {})
	eq(#blockers(from), 0, "(a ball 0.0005 within reach)")
	ball.CFrame = CF.new(3.49, 11, 0)
	eq(#blockers(from), 1, "(a ball 0.01 within reach)")
	clear()

	-- A round Seat is measured as round, not as its box.
	B.part(model, {
		Class = "Seat",
		Name = "Seat",
		Shape = Enum.PartType.Ball,
		Size = V3.new(4, 4, 4),
		CFrame = CF.new(4.8 / math.sqrt(2), 11, 4.8 / math.sqrt(2)),
	})
	eq(#blockers(from), 0, "(a round seat 0.3 studs out of reach)")
	clear()

	-- Text that would sink instead of rise is simply not checked.
	B.cylinderX(model, CF.new(0, 8.5, 0), 6, 2, B.Palette.Dark, {})
	eq(#blockers(from, -3), 0)
end)

test("Look checks: a sign is hidden only by what really stands in the line of sight", function()
	local B = require("../tools/lib/Build")
	local Visuals = require("../tools/lib/Visuals")
	local V3, CF, Enum = B.Vector3, B.CFrame, B.Enum
	local model = B.model(nil, "Probe")
	local eye, sign = V3.new(0, 8, 60), V3.new(0, 8, -60)
	local function blockers(): { string }
		local list = {}
		for _, d in model:GetDescendants() do
			if d:IsA("BasePart") then
				table.insert(list, { Part = d, CFrame = d.CFrame, Owner = "Probe" })
			end
		end
		return Visuals.SightBlockers(list, eye, sign)
	end
	local function clear()
		for _, child in model:GetChildren() do
			child.Parent = nil
		end
	end

	-- A block across the line hides the sign; one just beside it doesn't,
	-- and nor does one whose top only touches the line.
	local block = B.box(model, CF.new(0, 8, 0), V3.new(2, 2, 2), B.Palette.Dark, { Name = "Block" })
	local hidden = blockers()
	eq(#hidden, 1, "(a block across the line)")
	eq(hidden[1], "Probe.Block")
	block.CFrame = CF.new(1.05, 8, 0)
	eq(#blockers(), 0, "(a block 0.05 beside the line)")
	block.CFrame = CF.new(0, 7, 0)
	eq(#blockers(), 0, "(a block whose top touches the line)")
	clear()

	-- A plank 0.5 thick, tilted 45 degrees, whose middle is 0.3 studs from the
	-- line across its thickness: its box holds the line, the plank doesn't.
	-- At 0.2, 2 studs along its length, the line runs through it.
	local lean = CF.Angles(0, 0, math.rad(-45))
	local plank =
		B.box(model, CF.new(V3.new(0, 8, 0) - lean.UpVector * 0.3) * lean, V3.new(6, 0.5, 2), B.Palette.Dark, {})
	eq(#blockers(), 0, "(a tilted plank whose box holds the line)")
	plank.CFrame = CF.new(V3.new(0, 8, 0) - lean.UpVector * 0.2 - lean.RightVector * 2) * lean
	eq(#blockers(), 1, "(a tilted plank the line runs through)")
	clear()

	-- A ball by its real shape: the line crosses its box 2.26 studs from its
	-- middle (radius 2), then 1.7 studs from it.
	local ball = B.ball(model, CF.new(1.6, 9.6, 0), 4, B.Palette.Dark, {})
	eq(#blockers(), 0, "(a ball whose box the line crosses)")
	ball.CFrame = CF.new(1.2, 9.2, 0)
	eq(#blockers(), 1, "(a ball across the line)")
	clear()

	-- A pipe lying along the line, 1.06 studs off (radius 1), then 0.85.
	local pipe = B.cylinderX(model, CF.new(0.75, 8.75, 0) * CF.Angles(0, math.rad(90), 0), 20, 2, B.Palette.Dark, {})
	eq(#blockers(), 0, "(a pipe beside the line, inside its box)")
	pipe.CFrame = CF.new(0.6, 8.6, 0) * CF.Angles(0, math.rad(90), 0)
	eq(#blockers(), 1, "(a pipe the line runs through)")
	clear()

	-- A post standing up, turned 45 degrees: its box reaches the line 1.2
	-- studs from its axis (radius 1), but the post itself only at 0.9.
	local turn = CF.Angles(0, math.rad(45), 0)
	local post = B.cylinder(model, CF.new(1.2, 8, 0) * turn, 4, 2, B.Palette.Dark, {})
	eq(#blockers(), 0, "(a post whose box the line crosses)")
	post.CFrame = CF.new(0.9, 8, 0) * turn * CF.Angles(0, 0, math.rad(90))
	eq(#blockers(), 1, "(a post the line runs into)")
	clear()

	-- A pipe across the line whose end stops 0.005 studs short of it.
	local stub = B.cylinderX(model, CF.new(1.005, 8, 0), 2, 2, B.Palette.Dark, {})
	eq(#blockers(), 0, "(a pipe ending just short of the line)")
	stub.CFrame = CF.new(0.995, 8, 0)
	eq(#blockers(), 1, "(a pipe reaching just past the line)")
	clear()

	-- A flat disc seen edge-on: the line crosses it 1.5 studs from its
	-- middle (radius 2).
	B.cylinder(model, CF.new(1.5, 8, 0), 0.5, 4, B.Palette.Dark, {})
	eq(#blockers(), 1, "(a disc the line crosses edge-on)")
	clear()

	-- A disc 0.5 thick, tilted 45 degrees, whose middle is 0.3 studs from the
	-- line along its axis: its box holds the line, the disc doesn't. At 0.2,
	-- the line runs through it.
	local tilt = CF.Angles(0, 0, math.rad(-45))
	local axis = tilt.UpVector
	local tilted = B.cylinder(model, CF.new(V3.new(0, 8, 0) - axis * 0.3) * tilt, 0.5, 4, B.Palette.Dark, {})
	eq(#blockers(), 0, "(a tilted disc whose box holds the line)")
	tilted.CFrame = CF.new(V3.new(0, 8, 0) - axis * 0.2) * tilt * CF.Angles(0, 0, math.rad(90))
	eq(#blockers(), 1, "(a tilted disc the line runs through)")
	clear()

	-- Glass hides what is behind it; see-through plastic doesn't.
	local pane = B.box(model, CF.new(0, 8, 0), V3.new(4, 4, 0.2), B.Palette.Glass, {
		Material = Enum.Material.Glass,
		Transparency = 0.5,
	})
	eq(#blockers(), 1, "(a glass pane)")
	pane.Material = Enum.Material.SmoothPlastic
	pane.Transparency = 0.6
	eq(#blockers(), 0, "(a see-through plastic pane)")
	clear()

	-- A line that clips a corner by 0.0004 studs doesn't count; by 0.03 it
	-- does.
	local turned = CF.Angles(0, math.rad(45), 0)
	local corner = B.box(model, CF.new(1.41401, 8, 0) * turned, V3.new(2, 2, 2), B.Palette.Dark, {})
	eq(#blockers(), 0, "(a corner the line only grazes)")
	corner.CFrame = CF.new(1.4, 8, 0) * turned
	eq(#blockers(), 1, "(a corner the line cuts)")
	clear()

	-- The camera never stays inside a part, and the sign's own board, right
	-- behind the lettering, doesn't hide it.
	B.box(model, CF.new(0, 8, 60), V3.new(4, 4, 4), B.Palette.Dark, {})
	B.box(model, CF.new(0, 8, -60.3), V3.new(4, 4, 0.6), B.Palette.Dark, {})
	eq(#blockers(), 0, "(a part around the eye, and the board behind the lettering)")
end)

print(string.format("\n%d passed, %d failed", passed, failed))
if failed > 0 then
	process.exit(1)
end
