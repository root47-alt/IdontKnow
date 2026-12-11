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

test("Turbo droppers boost conveyors but not generators", function()
	local d = Logic.NewData(0)
	d.Owned.A_Dropper1 = true
	d.Owned.SlimePump = true
	near(Logic.IncomePerSecond(d, ctx(), true), 1501)
	near(Logic.IncomePerSecond(d, ctx({ TurboDroppers = true }), true), 1501.5)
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
	eq(Logic.RebirthPrice(1), 750000)
	d.Owned.A_Dropper1 = true
	d.Cash = 299999
	eq(Logic.Rebirth(d), false)
	d.Cash = 300000
	d.Bank = 50
	truthy(Logic.Rebirth(d))
	eq(d.Rebirths, 1)
	eq(d.Cash, 0)
	eq(d.Bank, 0)
	eq(d.Owned.A_Dropper1, nil)
	truthy(d.Owned.A_Line)
	near(Logic.RebirthMultiplier(1), 1.5)
	truthy(Logic.IsUnlocked(d, Catalog.Get("A_Dropper1")))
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
	eq(reward.Cash, 100, "minimum for day 1")
	eq(d.Cash, 100)
	local again, reason = Logic.ClaimDaily(d, t + 60, 0)
	eq(again, nil)
	truthy(reason)
	ready, wait, day = Logic.DailyStatus(d, t + 3600)
	eq(ready, false)
	eq(wait, 19 * 3600)
	eq(day, 2)
	local r2 = Logic.ClaimDaily(d, t + 21 * 3600, 100)
	eq(r2.Cash, 100 * 5 * 60, "5 minutes of income on day 2")
	eq(d.DailyStreak, 2)
	-- The reward says how it was worked out (for topping it up later).
	eq(r2.IncomeMinutes, 5)
	eq(r2.Minimum, 250)
	eq(Logic.IncomeReward(200, r2.IncomeMinutes, r2.Minimum), 200 * 5 * 60)
	eq(Logic.IncomeReward(0, r2.IncomeMinutes, r2.Minimum), 250)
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
	eq(reward.IncomeMinutes, 5)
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
	eq(Logic.OfflineEarnings(0, 1000, 10, false), 0, "never saved before")
	local seen = 1000
	eq(Logic.OfflineEarnings(seen, 1060, 10, false), 0, "too short")
	local amount, seconds = Logic.OfflineEarnings(seen, 1000 + 3600, 10, false)
	eq(seconds, 3600)
	eq(amount, math.floor(10 * 3600 * 0.25))
	local capped, cappedSeconds = Logic.OfflineEarnings(seen, 1000 + 10 * 3600, 10, false)
	eq(cappedSeconds, 2 * 3600)
	eq(capped, math.floor(10 * 7200 * 0.25))
	local night = Logic.OfflineEarnings(seen, 1000 + 10 * 3600, 10, true)
	eq(night, math.floor(10 * 36000 * 0.6))
	local _, nightCap = Logic.OfflineEarnings(seen, 1000 + 30 * 3600, 10, true)
	eq(nightCap, 12 * 3600)
	eq(Logic.OfflineEarnings(seen, 900, 10, true), 0, "clock skew never pays negative")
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
	eq((reward :: any).Cash, first.Minimum)
	eq(d.Cash, first.Minimum)
	truthy(claimed[1])
	local again, againReason = Logic.ClaimGift(d, claimed, 1, 99999, 0)
	eq(again, nil)
	truthy(againReason and string.find(againReason, "already", 1, true))
	-- A rich factory gets minutes of its income.
	local rich = Logic.ClaimGift(d, {}, 1, 99999, 1000)
	eq((rich :: any).Cash, math.floor(1000 * (first.IncomeMinutes :: number) * 60))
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
			truthy((def.Minimum or 0) > 0, "gift " .. index .. " has a minimum")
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

test("Simulated playthrough to rebirth 4", function()
	local d = Logic.NewData(0)
	local c = ctx()
	local summary = {}
	for r = 0, 3 do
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
		truthy(rebirthAt < 90 * 60, "each rebirth should take under 90 minutes of play")
		-- OwnsEverything covers rebirth-gated items, so by rebirth 3 the bot has bought the rocket.
		if r == 3 then
			truthy(d.Owned.SlimeRocket, "rocket bought at rebirth 3")
		end
		truthy(Logic.Rebirth(d), "rebirth " .. tostring(r))
	end
	eq(d.Rebirths, 4)
	eq(d.Owned.SlimeRocket, nil, "rebirth resets the factory")
	for _, line in summary do
		print("      " .. line)
	end
end)

print(string.format("\n%d passed, %d failed", passed, failed))
if failed > 0 then
	process.exit(1)
end
