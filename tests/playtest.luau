--[[
	Headless playtests: the real place file and the game's real server and
	client scripts, run on tests/runtime/Runtime.luau with simulated players.

	    lune run tests/playtest.luau            -- every scenario
	    lune run tests/playtest.luau basic      -- one scenario
	    lune run tests/playtest.luau basic -v   -- with script output
	    lune run tests/playtest.luau screens_pc -- dump the UI for tools/render/gui_preview.py


	Build the place first (tools/build.sh does both).
]]

local fs = require("@lune/fs")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")
local stdio = require("@lune/stdio")

local Runtime = require("./runtime/Runtime")

local Enum = roblox.Enum

local PLACE = "build/SlimeFactoryTycoon.rbxl"
local SAVE_STORE = "SlimeFactory_PlayerData_v1/global"

local scenarios: { [string]: () -> () } = {}
local order: { string } = {}
local failures: { string } = {}
local checks = 0

local function scenario(name: string, fn: () -> ())
	scenarios[name] = fn
	table.insert(order, name)
end

-- Scenarios that only produce files (not part of the normal run).
local EXTRA = {
	screens_pc = true,
	screens_phone = true,
	screens_lab_pc = true,
	screens_lab_phone = true,
	screens_narrow = true,
	screens_ads_pc = true,
	screens_ads_phone = true,
	perf_visuals = true, -- prints measurements only
	ui_small = true,
}

local function expect(condition: any, message: string)
	checks += 1
	if not condition then
		table.insert(failures, message)
		print("  FAIL: " .. message .. string.format("  (t=%.1fs)", Runtime.Now()))
	elseif Runtime.Echo then
		print("  ok: " .. message)
	end
end

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local TEST_IDS = {
	DoubleCash = 101,
	AutoCollect = 102,
	TurboDroppers = 103,
	VIP = 104,
	NightShift = 105,
	CashSmall = 201,
	CashMedium = 202,
	CashLarge = 203,
	Boost30 = 204,
	StarterPack = 205,
	Welcome = 301,
	FullFactory = 302,
	FirstRebirth = 303,
	Millionaire = 304,
	Rebirth5 = 305,
}

-- A saved factory that earns $3 a second: enough for rewards worth minutes
-- of income to be above their floors, and far below their caps.
local SMALL_FACTORY = { A_Dropper1 = true, A_Dropper2 = true, A_Upgrader1 = true }

type StartOptions = {
	TestIds: boolean?,
	GroupId: number?,
	FrameTime: number?,
	Studio: boolean?,
	ApiAccess: boolean?,
	Viewport: any?,
	Touch: boolean?, -- a phone or tablet (touch screen, no keyboard)
	DisplaySize: any?, -- what GuiService.ViewportDisplaySize reports
	Patch: ((source: string) -> string)?, -- changes Config's source before the server starts
	Codes: string?, -- the source of the server's Codes module, in place of the game's
}

local function start(options: StartOptions?): any
	local opts = options or {}
	Runtime.Echo = table.find(process.args, "-v") ~= nil
	Runtime.FrameTime = opts.FrameTime or 1 / 30
	Runtime.IsStudio = opts.Studio == true
	Runtime.StudioApiAccess = opts.ApiAccess
	if opts.Viewport then
		Runtime.ViewportSize = opts.Viewport
	end
	Runtime.TouchDevice = opts.Touch == true
	Runtime.DisplaySize = opts.DisplaySize
	local game = Runtime.Load(PLACE)
	local config = game.ReplicatedStorage.Shared.Config
	local source = config.Source
	if opts.TestIds then
		source = string.gsub(source, "\n\t(%w+) = {\n\t\tId = 0,", function(key)
			local id = TEST_IDS[key]
			assert(id, "no test id for " .. key)
			return "\n\t" .. key .. " = {\n\t\tId = " .. id .. ","
		end)
		for key, id in TEST_IDS do
			Runtime.ProductInfo[id] = { Name = key, PriceInRobux = 99, Description = key }
		end
	end
	if opts.GroupId then
		source = string.gsub(source, "Config.GroupId = 0", "Config.GroupId = " .. opts.GroupId)
	end
	if opts.Patch then
		source = opts.Patch(source)
	end
	config.Source = source
	if opts.Codes then
		game.ServerScriptService.Server.Codes.Source = opts.Codes
	end
	Runtime.StartServer()
	Runtime.Advance(1)
	return game
end

local function plotOf(player: any): any
	local id = player:GetAttribute("PlotId")
	return id and Runtime.Game().Workspace.Plots:FindFirstChild("Plot" .. id)
end

local function button(player: any, itemId: string): any
	local plot = plotOf(player)
	return plot and plot.Buttons:FindFirstChild(itemId)
end

local function hasItem(player: any, itemId: string): boolean
	local plot = plotOf(player)
	return plot ~= nil and plot.Items:FindFirstChild(itemId) ~= nil
end

local function touchButton(player: any, itemId: string): boolean
	local b = button(player, itemId)
	if not b then
		return false
	end
	Runtime.Touch(b.Pad, player)
	Runtime.Advance(0.7)
	return true
end

local function collect(player: any)
	Runtime.Touch(plotOf(player).CollectPad, player)
	Runtime.Advance(0.6)
end

local function cash(player: any): number
	return player:GetAttribute("Cash") or 0
end

local function savedData(userId: number): any
	local store = Runtime.DataStores.Stores[SAVE_STORE]
	local saved = store and store["Player_" .. userId]
	return saved
end

local function remotesTo(player: any, name: string): { any }
	local list = {}
	for _, entry in Runtime.RemoteLog do
		if entry.Remote == name and (entry.Player == player or entry.Direction == "toAll") then
			table.insert(list, entry)
		end
	end
	return list
end

local function gui(player: any): any
	return player:FindFirstChild("PlayerGui")
end

local function findText(root: any, pattern: string, className: string?): any
	for _, d in root:GetDescendants() do
		if
			(className == nil or d:IsA(className)) and (d:IsA("TextLabel") or d:IsA("TextButton") or d:IsA("TextBox"))
		then
			if string.find(d.Text, pattern) then
				return d
			end
		end
	end
	return nil
end

local function panel(player: any, titlePart: string): any
	for _, d in gui(player):GetDescendants() do
		if d:IsA("Frame") and string.find(d.Name, titlePart, 1, true) and string.sub(d.Name, -5) == "Panel" then
			return d
		end
	end
	return nil
end

local function menuButton(player: any, key: string): any
	local hud = gui(player):FindFirstChild("HUD")
	local menu = hud and hud:FindFirstChild("Menu")
	return menu and menu:FindFirstChild(key)
end

local function toastShown(player: any, pattern: string): boolean
	local screen = gui(player):FindFirstChild("Notifications")
	return screen ~= nil and findText(screen, pattern) ~= nil
end

-- How many Notify messages containing `text` the server sent the player.
local function notified(player: any, text: string): number
	local count = 0
	for _, entry in remotesTo(player, "Notify") do
		if string.find(tostring(entry.Args[1]), text, 1, true) then
			count += 1
		end
	end
	return count
end

local function warningsWith(text: string): number
	local count = 0
	for _, w in Runtime.Warnings do
		if string.find(w, text, 1, true) then
			count += 1
		end
	end
	return count
end

-- The analytics events the game reported for a player with `method`.
local function analyticsFor(player: any, method: string): { any }
	local list = {}
	for _, e in Runtime.AnalyticsLog do
		if e.UserId == player.UserId and e.Method == method then
			table.insert(list, e)
		end
	end
	return list
end

-- The onboarding funnel steps reported for a player, in order.
local function funnelOf(player: any): string
	local steps = {}
	for _, e in analyticsFor(player, "LogOnboardingFunnelStepEvent") do
		table.insert(steps, e.Args[1] .. " " .. e.Args[2])
	end
	return table.concat(steps, ", ")
end

-- Cash reported coming in and going out for a player, by "+Transaction/Sku"
-- (in) or "-Transaction/Sku" (out), and the totals in and out.
local function cashFlowsOf(player: any): ({ [string]: number }, number, number)
	local flows: { [string]: number } = {}
	local earned, spent = 0, 0
	for _, e in analyticsFor(player, "LogEconomyEvent") do
		local flowType, currency, amount, _balance, transaction, sku = table.unpack(e.Args)
		assert(currency == "Cash", "unexpected currency " .. tostring(currency))
		local key = (if flowType == "Source" then "+" else "-") .. transaction .. "/" .. tostring(sku)
		flows[key] = (flows[key] or 0) + amount
		if flowType == "Source" then
			earned += amount
		else
			spent += amount
		end
	end
	return flows, earned, spent
end

-- The custom events named `name` reported for a player: "Rebirth 2 = 31"
-- (custom field, then value), in order.
local function customEventsOf(player: any, name: string): { string }
	local list = {}
	for _, e in analyticsFor(player, "LogCustomEvent") do
		if e.Args[1] == name then
			local field = e.Fields and e.Fields.CustomField01 or "?"
			table.insert(list, field .. " = " .. tostring(e.Args[2]))
		end
	end
	return list
end

-- Buys the cheapest button the player can afford. Returns the item id.
local function buyCheapest(player: any): string?
	local plot = plotOf(player)
	local best, bestPrice = nil, math.huge
	for _, b in plot.Buttons:GetChildren() do
		local price = b:GetAttribute("Price")
		if price <= cash(player) and price < bestPrice then
			best, bestPrice = b, price
		end
	end
	if best then
		local id = best.Name
		Runtime.Touch(best.Pad, player)
		Runtime.Advance(0.7)
		return id
	end
	return nil
end

-- Buys up to n items at once, cheapest first, as fast as a player can click
-- (no time passes). Returns how many.
local function buyNow(player: any, n: number): number
	local bought = 0
	for _ = 1, n do
		local best, bestPrice = nil, math.huge
		for _, b in plotOf(player).Buttons:GetChildren() do
			local price = b:GetAttribute("Price")
			if price > 0 and price <= cash(player) and price < bestPrice then
				best, bestPrice = b, price
			end
		end
		if not best then
			break
		end
		Runtime.Touch(best.Pad, player)
		bought += 1
	end
	return bought
end

-- Plays like a sensible player: collect often, buy whatever is cheapest.
local function playUntil(player: any, condition: () -> boolean, maxSeconds: number): boolean
	local deadline = Runtime.Now() + maxSeconds
	while Runtime.Now() < deadline do
		if condition() then
			return true
		end
		collect(player)
		while buyCheapest(player) do
		end
		Runtime.Advance(3)
	end
	return condition()
end

local function report(name: string)
	local errors = Runtime.Errors
	local warnings = Runtime.Warnings
	for _, e in errors do
		print("  SCRIPT ERROR: " .. e)
	end
	for _, w in warnings do
		print("  warning: " .. w)
	end
	expect(#errors == 0, name .. ": scripts raised " .. #errors .. " error(s)")
	-- Analytics stays inside what Roblox takes and shows: past the limits it
	-- drops events, or lumps them together as "Other".
	local seen: { [string]: { [string]: boolean } } =
		{ Currency = {}, Transaction = {}, Sku = {}, Event = {}, Field = {} }
	local counts: { [string]: number } = { Currency = 0, Transaction = 0, Sku = 0, Event = 0, Field = 0 }
	local function note(kind: string, value: any)
		if value ~= nil and not seen[kind][value] then
			seen[kind][value] = true
			counts[kind] += 1
		end
	end
	local afterLeaving = 0
	for _, e in Runtime.AnalyticsLog do
		if e.Phase == "Gone" then
			afterLeaving += 1
		end
		if e.Method == "LogEconomyEvent" then
			note("Currency", e.Args[2])
			note("Transaction", e.Args[5])
			note("Sku", e.Args[6])
		elseif e.Method == "LogCustomEvent" then
			note("Event", e.Args[1])
			note("Field", e.Args[1] .. "/" .. (e.Fields and e.Fields.CustomField01 or ""))
		end
	end
	expect(Runtime.AnalyticsOverLimit == 0, name .. ": analytics keeps under 120 + 20 x players events a minute")
	-- (Roblox takes events while a player leaves, but doesn't say it does after.)
	expect(
		afterLeaving == 0,
		name .. ": analytics sends nothing after a player has left (" .. afterLeaving .. " events)"
	)
	expect(
		counts.Currency <= 5
			and counts.Transaction <= 20
			and counts.Sku <= 100
			and counts.Event <= 100
			and counts.Field <= 8000,
		string.format(
			"%s: analytics keeps to 5 currencies (%d), 20 transaction types (%d), 100 SKUs (%d), 100 custom events (%d), 8000 field values (%d)",
			name,
			counts.Currency,
			counts.Transaction,
			counts.Sku,
			counts.Event,
			counts.Field
		)
	)
	print(string.format("  %s, %d analytics events", Runtime.Stats(), #Runtime.AnalyticsLog))
end

local function noUnexpectedWarnings(name: string, allowed: { string }?)
	for _, w in Runtime.Warnings do
		local ok = false
		for _, pattern in allowed or {} do
			if string.find(w, pattern, 1, true) then
				ok = true
			end
		end
		expect(ok, name .. ": unexpected warning: " .. w)
	end
end

---------------------------------------------------------------------------
-- Scenarios
---------------------------------------------------------------------------

scenario("basic", function()
	-- The game exactly as shipped: no pass/product ids, no group.
	local game = start()
	local alice = Runtime.AddPlayer({ Name = "Alice", Client = true })
	Runtime.Advance(8)

	expect(alice:GetAttribute("DataLoaded") == true, "save loads on join")
	expect(alice:GetAttribute("SavingEnabled") == true, "saving is enabled on a live server")
	expect(plotOf(alice) ~= nil, "player gets a plot")
	expect(hasItem(alice, "A_Line"), "starter conveyor is built")
	expect(button(alice, "A_Dropper1") ~= nil, "free dropper button is shown")
	expect(gui(alice):FindFirstChild("HUD") ~= nil, "HUD is created")
	local leaderstats = alice:FindFirstChild("leaderstats")
	expect(
		leaderstats and leaderstats:FindFirstChild("Cash") and leaderstats:FindFirstChild("Rebirths"),
		"leaderstats exist"
	)
	local sign = plotOf(alice):FindFirstChild("OwnerLabel", true)
	expect(sign and string.find(sign.Text, "Alice", 1, true), "plot sign shows the owner")
	local root = alice.Character and alice.Character.PrimaryPart
	local spawnPad = plotOf(alice):FindFirstChild("Spawn")
	expect(root and (root.CFrame.Position - spawnPad.CFrame.Position).Magnitude < 8, "character is moved to the plot")

	-- A new player first gets to look around: the daily reward window waits
	-- for their first build.
	local daily = panel(alice, "Daily")
	expect(daily and not daily.Visible, "the daily reward window stays closed until a new player's first build")

	-- First purchase: the free dropper.
	touchButton(alice, "A_Dropper1")
	Runtime.Advance(1)
	expect(daily and daily.Visible, "the daily reward window opens by itself right after the first build")
	expect(hasItem(alice, "A_Dropper1"), "free dropper is built after touching its button")
	expect(button(alice, "A_Dropper1") == nil, "bought button disappears")
	expect(button(alice, "A_Dropper2") ~= nil and button(alice, "Floor") ~= nil, "next buttons appear")
	expect(#remotesTo(alice, "ItemBuilt") == 1, "client is told an item was built")

	-- Roblox's automatic translation (once turned on) translates words, but
	-- not player names, cash amounts or times.
	local wrong = {}
	local function translates(what: string, label: any, expected: boolean)
		if not (label and label.AutoLocalize == expected) then
			table.insert(wrong, what .. " (" .. (if label then tostring(label.AutoLocalize) else "missing") .. ")")
		end
	end
	local emptySign
	for _, plot in plotOf(alice).Parent:GetChildren() do
		if plot:GetAttribute("OwnerUserId") == 0 then
			emptySign = plot:FindFirstChild("OwnerLabel", true)
		end
	end
	local pad = button(alice, "A_Dropper2")
	local nameTag = alice.Character and alice.Character:FindFirstChild("NameTag", true)
	translates("the owner's sign", sign, false)
	translates("an empty plot's sign", emptySign, true)
	translates("the cash counter", gui(alice).HUD.Top.Cash.Amount, false)
	translates("a window's title", daily and daily:FindFirstChild("Title", true), true)
	translates("an item's name", pad and pad:FindFirstChild("ItemName", true), true)
	translates("an item's price", pad and pad:FindFirstChild("Price", true), false)
	translates("a name tag's name", nameTag and nameTag:FindFirstChild("PlayerName"), false)
	translates("a name tag's title", nameTag and nameTag:FindFirstChild("Info"), true)
	expect(
		#wrong == 0,
		"automatic translation skips names, cash amounts and times only (wrong: " .. table.concat(wrong, ", ") .. ")"
	)

	-- Income piles up on the plot until collected.
	Runtime.Advance(20)
	local bank = plotOf(alice):GetAttribute("Bank")
	expect(bank and bank >= 15, "income piles up in the plot bank (got " .. tostring(bank) .. ")")
	-- The player sees slime blobs riding the belt (client-side visuals).
	local drops = game.Workspace:FindFirstChild("SlimeDrops")
	local riding, minX, maxX = 0, math.huge, -math.huge
	for _, blob in (if drops then drops:GetChildren() else {}) do
		local p = blob.CFrame.Position
		if p.Y > -300 then -- (unused blobs wait at Y = -400)
			riding += 1
			local x = plotOf(alice):FindFirstChild("Origin").CFrame:PointToObjectSpace(p).X
			minX, maxX = math.min(minX, x), math.max(maxX, x)
		end
	end
	expect(
		riding >= 2 and maxX - minX > 10,
		string.format("slime blobs ride along the belt (%d blobs over %.0f studs)", riding, math.max(0, maxX - minX))
	)
	local padLabel = plotOf(alice).CollectPad.CollectGui.Amount
	expect(string.find(padLabel.Text, "%$"), "collector shows the banked cash: " .. padLabel.Text)
	collect(alice)
	expect(cash(alice) >= 15, "collecting moves the bank into cash")
	-- (income keeps ticking during the collect walk, so allow a little)
	expect((plotOf(alice):GetAttribute("Bank") or 0) < 5, "bank is empty after collecting")
	Runtime.Advance(0.5)
	local amountLabel = gui(alice).HUD.Top.Cash.Amount
	expect(string.find(amountLabel.Text, "%$%d"), "HUD shows cash: " .. amountLabel.Text)

	-- Too poor for an item: nothing happens, player is told why.
	touchButton(alice, "A_Upgrader1")
	expect(not hasItem(alice, "A_Upgrader1"), "cannot buy items that are still locked")

	-- A cheat's fake touches from across the map are ignored.
	Runtime.Advance(15)
	alice.Character:PivotTo(roblox.CFrame.new(0, 10, 0)) -- the hub, far from the factory
	local bankBefore = plotOf(alice):GetAttribute("Bank") or 0
	Runtime.Touch(plotOf(alice).CollectPad, alice, true)
	Runtime.Advance(0.6)
	expect((plotOf(alice):GetAttribute("Bank") or 0) >= bankBefore, "the collector ignores touches from far away")
	local cheap = button(alice, "A_Dropper2")
	if cheap then
		Runtime.Touch(cheap.Pad, alice, true)
		Runtime.Advance(0.7)
	end
	expect(cheap ~= nil and not hasItem(alice, "A_Dropper2"), "buy buttons ignore touches from far away")
	touchButton(alice, "A_Dropper2")
	expect(hasItem(alice, "A_Dropper2"), "walking onto the same button buys it")

	-- Play for a few minutes.
	playUntil(alice, function()
		return hasItem(alice, "B_Line")
	end, 12 * 60)
	expect(hasItem(alice, "B_Line"), "second conveyor reached within 12 minutes of play")

	-- Menus. (The daily window may still be open from joining: close it first.)
	if daily.Visible then
		Runtime.Click(daily:FindFirstChild("Close", true))
		Runtime.Advance(0.5)
	end
	expect(not daily.Visible, "the X button closes a window")
	Runtime.Click(menuButton(alice, "Daily"))
	Runtime.Advance(0.5)
	expect(daily.Visible, "daily menu button opens the panel")
	local before = cash(alice)
	Runtime.Click(findText(daily, "CLAIM!", "TextButton"))
	Runtime.Advance(1)
	expect(cash(alice) > before, "claiming the daily reward pays out")
	expect(alice:GetAttribute("DailyReady") == false, "daily reward can't be claimed twice")
	expect(findText(daily, "Come back later", "TextButton") ~= nil, "claim button changes after claiming")

	-- Free gifts open as the player plays; each opens once per session.
	local Config = Runtime.Require(Runtime.Game().ReplicatedStorage.Shared.Config)
	local giftsButton = menuButton(alice, "Gifts")
	expect(giftsButton and giftsButton.Badge.Visible, "the Gifts button shows a gift is waiting")
	Runtime.Click(giftsButton)
	Runtime.Advance(0.5)
	local gifts = panel(alice, "Gifts")
	expect(gifts and gifts.Visible and not daily.Visible, "the Gifts button opens the gifts window")
	local function giftButton(index: number): any
		local tile = gifts and gifts:FindFirstChild("Gift" .. index, true)
		return tile and tile:FindFirstChild("Open", true)
	end
	local firstGift = giftButton(1)
	expect(firstGift and firstGift.Text == "OPEN!", "the first gift is open after a few minutes of play")
	local lastGift = giftButton(#Config.Gifts)
	expect(
		lastGift and string.find(lastGift.Text, "^%d+:%d%d$"),
		"a later gift counts down: " .. tostring(lastGift and lastGift.Text)
	)
	-- Worth half a minute of what the factory makes, with a running 2x boost
	-- left out. (The Income attribute includes the boost.)
	local services = Runtime.Game().ServerScriptService.Server.Services
	local aliceData = Runtime.Require(services.DataService).Get(alice)
	local aliceTycoon = Runtime.Require(services.TycoonService)
	local boostBefore = aliceData.BoostSeconds
	aliceData.BoostSeconds = 600
	Runtime.Await(function()
		aliceTycoon.Refresh(alice)
	end, 5)
	Runtime.Advance(0.5)
	local unboosted = (alice:GetAttribute("Income") or 0) / Config.Economy.BoostMultiplier
	local aliceLogic = Runtime.Require(Runtime.Game().ReplicatedStorage.Shared.Logic)
	local giftFloor = aliceLogic.GiftCash(1, 0, 0)
	local giftValue = aliceLogic.GiftCash(1, unboosted, 0)
	local aliceFormat = Runtime.Require(Runtime.Game().ReplicatedStorage.Shared.Format)
	local giftLabel = gifts:FindFirstChild("Gift1", true):FindFirstChild("Amount")
	before = cash(alice)
	Runtime.Click(firstGift)
	Runtime.Advance(1)
	local giftPaid = cash(alice) - before
	aliceData.BoostSeconds = boostBefore
	Runtime.Await(function()
		aliceTycoon.Refresh(alice)
	end, 5)
	expect(
		giftValue > giftFloor and math.abs(giftPaid - giftValue) <= 1,
		string.format(
			"opening a gift pays its share of the income, without the 2x boost (%d, expected %d)",
			giftPaid,
			giftValue
		)
	)
	expect(
		giftLabel and giftLabel.Text == aliceFormat.Money(giftValue) and giftLabel.AutoLocalize == false,
		"the Gifts window shows what the gift is worth: " .. tostring(giftLabel and giftLabel.Text)
	)
	expect(firstGift.Text == "✓" and toastShown(alice, "Free gift"), "an opened gift is ticked off")
	local claimGift = Runtime.Game().ReplicatedStorage.Remotes.ClaimGift
	local okAgain, againMessage = claimGift.OnServerInvoke(alice, 1)
	Runtime.Advance(0.5)
	local okEarly, earlyMessage = claimGift.OnServerInvoke(alice, #Config.Gifts)
	Runtime.Advance(0.5)
	expect(okAgain == false and string.find(againMessage, "already", 1, true), "a gift can't be opened twice")
	expect(
		okEarly == false and string.find(earlyMessage, "Keep playing", 1, true),
		"a gift can't be opened before its time"
	)
	for _, bad in { 0, 1.5, "1", 99 } do
		local okBad = claimGift.OnServerInvoke(alice, bad :: any)
		Runtime.Advance(0.5)
		expect(okBad == false, "a made-up gift is refused (" .. tostring(bad) .. ")")
	end
	for index = 2, #Config.Gifts do
		local b = giftButton(index)
		if b and b.Text == "OPEN!" then
			Runtime.Click(b)
			Runtime.Advance(0.5)
		end
	end
	Runtime.Advance(1)
	expect(
		not giftsButton.Badge.Visible and string.find(giftsButton.Caption.Text, "^%d+:%d%d$"),
		"with every open gift taken, the menu button counts down to the next: " .. giftsButton.Caption.Text
	)

	Runtime.Click(menuButton(alice, "Codes"))
	Runtime.Advance(0.5)
	local codes = panel(alice, "Codes")
	expect(codes.Visible and not daily.Visible, "opening a panel closes the other one")
	local box = codes:FindFirstChild("CodeBox", true)
	box.Text = "slime"
	before = cash(alice)
	Runtime.Click(findText(codes, "REDEEM", "TextButton"))
	Runtime.Advance(1)
	expect(cash(alice) > before, "redeeming SLIME pays out")
	Runtime.Advance(2.5) -- the server only allows one redeem every 2 seconds
	box.Text = "SLIME"
	before = cash(alice)
	Runtime.Click(findText(codes, "REDEEM", "TextButton"))
	Runtime.Advance(1)
	expect(cash(alice) == before or cash(alice) > before, "second redeem does not crash")
	expect(toastShown(alice, "already"), "second redeem tells the player the code was used")

	Runtime.Click(menuButton(alice, "Settings"))
	Runtime.Advance(0.5)
	local settings = panel(alice, "Settings")
	Runtime.Click(findText(settings, "Sounds", "TextButton"))
	Runtime.Advance(1)
	expect(alice:GetAttribute("Setting_Sounds") == false, "sound setting is turned off")
	Runtime.Click(findText(settings, "Sounds", "TextButton"))
	Runtime.Advance(1)
	expect(alice:GetAttribute("Setting_Sounds") == true, "sound setting is turned back on")

	Runtime.Click(menuButton(alice, "Shop"))
	Runtime.Advance(1)
	local shop = panel(alice, "Shop")
	expect(shop.Visible, "shop opens")
	local soon = findText(shop, "Soon", "TextButton")
	expect(soon ~= nil, "unconfigured passes say Soon")
	Runtime.Click(soon)
	Runtime.Advance(0.5)
	expect(#Runtime.Prompts == 0, "no purchase prompt for unconfigured items")
	Runtime.Click(shop.Header.Close)
	Runtime.Advance(0.5)
	expect(not shop.Visible, "close button closes the panel")

	Runtime.Click(menuButton(alice, "Rebirth"))
	Runtime.Advance(0.5)
	local rebirthPanel = panel(alice, "Rebirth")
	expect(findText(rebirthPanel, "Need %$", "TextButton") ~= nil, "rebirth button shows how much is missing")

	-- Inviting friends uses Roblox's own invite prompt.
	Runtime.Click(menuButton(alice, "Invite"))
	Runtime.Advance(0.5)
	local invite = Runtime.Prompts[#Runtime.Prompts]
	expect(
		invite
			and invite.Kind == "Invite"
			and invite.Player == alice
			and string.find(invite.Message or "", "+10% cash", 1, true),
		"the Invite button opens the invite prompt, with the friend bonus in its message"
	)
	Runtime.CanInvite = false
	local promptCount = #Runtime.Prompts
	Runtime.Click(menuButton(alice, "Invite"))
	Runtime.Advance(0.5)
	expect(
		#Runtime.Prompts == promptCount and toastShown(alice, "Invites aren't available"),
		"where invites can't be sent, the player is told"
	)
	Runtime.CanInvite = true

	-- Video ads need their reward product's Id, so as shipped there's no video
	-- button and Roblox is never asked for ads.
	expect(menuButton(alice, "Video") == nil, "no video button until its reward product is set up")
	expect(#Runtime.AdAvailabilityCalls == 0, "and Roblox isn't asked for ads")
	local watched = Runtime.Spawn(function()
		return Runtime.Game().ReplicatedStorage.Remotes.WatchAd.OnServerInvoke(alice)
	end)
	Runtime.Advance(0.5)
	expect(watched.Done and watched.Results[2] == false and #Runtime.AdShows == 0, "and the server plays none")

	-- A second player can't use Alice's factory.
	local bob = Runtime.AddPlayer({ Name = "Bob" })
	Runtime.Advance(5)
	expect(plotOf(bob) ~= nil and plotOf(bob) ~= plotOf(alice), "second player gets their own plot")
	local aliceButton = plotOf(alice).Buttons:GetChildren()[1]
	local aliceItems = #plotOf(alice).Items:GetChildren()
	Runtime.Touch(aliceButton.Pad, bob)
	Runtime.Advance(1)
	expect(#plotOf(alice).Items:GetChildren() == aliceItems, "touching someone else's button buys nothing")
	expect(#remotesTo(bob, "Notify") >= 1, "the intruder is told whose factory it is")

	-- Leaving saves the factory and frees the plot.
	local aliceId = alice.UserId
	local rebirthsBefore = alice:GetAttribute("Rebirths")
	local ownedCount = #plotOf(alice).Items:GetChildren()
	local plot = plotOf(alice)
	local aliceCash = cash(alice)
	Runtime.RemovePlayer(alice)
	Runtime.Advance(3)

	-- Everything she did reached Roblox's analytics.
	local aliceFunnel = funnelOf(alice)
	expect(
		aliceFunnel
			== "1 Joined, 2 Built a dropper, 3 Collected cash, 4 Bought an item, 5 Bought an upgrader, 6 Opened conveyor 2",
		"a new player's first steps are reported once each: " .. aliceFunnel
	)
	expect(funnelOf(bob) == "1 Joined", "and so is someone who only joins")
	local flows, earned, spent = cashFlowsOf(alice)
	expect(
		math.abs(earned - spent - aliceCash) < 1,
		string.format(
			"every dollar in and out is reported: %d in - %d out = %d left (%d)",
			earned,
			spent,
			earned - spent,
			aliceCash
		)
	)
	expect(
		(flows["+TimedReward/DailyReward"] or 0) >= aliceLogic.DailyCash(1, 0, 0)
			and (flows["+TimedReward/FreeGift"] or 0) >= giftFloor
			and (flows["+Code/SLIME"] or 0) >= 250,
		"the daily reward, free gifts and code are reported as cash in"
	)
	local giftEvents = customEventsOf(alice, "FreeGift")
	expect(
		table.concat(customEventsOf(alice, "DailyReward"), ", ") == "Day 1 = 1"
			and table.concat(customEventsOf(alice, "CodeRedeemed"), ", ") == "SLIME = 1"
			and giftEvents[1] == "Gift 1 = 1",
		"and as events, the code once though she tried it twice: " .. table.concat(giftEvents, ", ")
	)
	local saved = savedData(aliceId)
	expect(saved and saved.Data and saved.Data.Owned.B_Line, "leaving saves the factory")
	expect(saved and saved.Lock == nil, "leaving releases the session lock")
	expect(#plot.Items:GetChildren() == 0 and #plot.Buttons:GetChildren() == 0, "the plot is cleared")
	expect(plot:GetAttribute("OwnerUserId") == 0, "the plot is free again")

	-- Coming back an hour later: same factory, plus offline earnings.
	Runtime.Advance(3600, 1)
	local again = Runtime.AddPlayer({ Name = "Alice", UserId = aliceId, Client = true })
	Runtime.Advance(8)
	expect(again:GetAttribute("DataLoaded") == true, "save loads again on rejoin")
	expect(
		again:GetAttribute("GiftsClaimed") == "" and (again:GetAttribute("GiftsPlayed") or 99) < 10,
		"free gifts start again on rejoin"
	)
	expect(again:GetAttribute("Rebirths") == rebirthsBefore, "rebirths are kept")
	expect(#plotOf(again).Items:GetChildren() == ownedCount, "the whole factory is rebuilt on rejoin")
	expect(#remotesTo(again, "OfflineEarnings") >= 1, "offline earnings are paid after an hour away")
	expect(
		findText(gui(again), "while you were away") ~= nil
			or findText(gui(again), "offline") ~= nil
			or findText(gui(again), "Welcome back") ~= nil,
		"the player sees an offline earnings message"
	)
	-- She collects them: analytics reports them once, as she collects them
	-- (not as they go into her factory's bank).
	local offlinePaid = remotesTo(again, "OfflineEarnings")[1]
	local offlineCash = if offlinePaid then offlinePaid.Args[1] else 0
	collect(again)

	-- A player who started the funnel on an earlier visit carries on from the
	-- step they got to; one who played before it was reported isn't counted
	-- as a new player.
	local stores = Runtime.DataStores.Stores
	stores[SAVE_STORE] = stores[SAVE_STORE] or {}
	stores[SAVE_STORE]["Player_3101"] =
		{ Data = { Cash = 100, Owned = { A_Dropper1 = true }, Funnel = 7, Stats = { Joins = 1 } } }
	stores[SAVE_STORE]["Player_3102"] = { Data = { Cash = 100, Owned = { A_Dropper1 = true }, Stats = { Joins = 3 } } }
	local carla = Runtime.AddPlayer({ Name = "Carla", UserId = 3101 })
	local vera = Runtime.AddPlayer({ Name = "Vera", UserId = 3102 })
	Runtime.Advance(5)
	touchButton(carla, "A_Dropper2")
	touchButton(vera, "A_Dropper2")
	expect(hasItem(carla, "A_Dropper2") and hasItem(vera, "A_Dropper2"), "(Carla and Vera buy a dropper)")
	expect(
		funnelOf(carla) == "4 Bought an item" and funnelOf(vera) == "",
		string.format(
			"the funnel goes on from visit to visit, for new players only (%q, %q)",
			funnelOf(carla),
			funnelOf(vera)
		)
	)

	-- Server shutdown saves everyone.
	local bobId = bob.UserId
	expect(Runtime.Shutdown(30), "BindToClose finishes in time")
	expect(savedData(bobId) and savedData(bobId).Lock == nil, "shutdown saves and unlocks every player")
	expect(savedData(aliceId).Data.Stats.Joins == 2, "join counter is saved")
	expect(funnelOf(again) == aliceFunnel, "coming back isn't reported as a new player")
	local allFlows, allIn, allOut = cashFlowsOf(again)
	local collectedAgain = (allFlows["+Gameplay/Collect"] or 0) - (flows["+Gameplay/Collect"] or 0)
	local finalCash = savedData(aliceId).Data.Cash
	-- (Cents under a dollar are left out at the end of each visit.)
	expect(
		offlineCash >= 1 and collectedAgain >= offlineCash and math.abs(allIn - allOut - finalCash) < 2,
		string.format(
			"offline earnings are reported once, when collected (%d paid, %d collected; over both visits %d in - %d out, %d saved)",
			offlineCash,
			collectedAgain,
			allIn,
			allOut,
			finalCash
		)
	)
	expect(#Runtime.BadgeCalls == 0, "badges left at id 0 never call Roblox")
	noUnexpectedWarnings("basic")
	report("basic")
end)

-- The goals strip in the HUD, what it is showing ("Buy", "Collect", "Wait",
-- "Claim", "Order", "Done"; nil when hidden) and every word on it.
local function goalsStrip(player: any): (any, string?, string)
	local hud = gui(player) and gui(player):FindFirstChild("HUD")
	local strip = hud and hud:FindFirstChild("Goals")
	if not strip or not strip.Visible then
		return strip, nil, ""
	end
	local texts = {}
	for _, d in strip:GetDescendants() do
		if d:IsA("TextLabel") and d.Visible and (d.Parent == strip or d.Parent.Visible) and d.Text ~= "" then
			table.insert(texts, d.Text)
		end
	end
	return strip, strip:GetAttribute("Showing"), table.concat(texts, " | ")
end

-- Where the guide beam points (nil when it is off).
local function guideTarget(): any
	local beam = Runtime.Game().Workspace.Terrain:FindFirstChild("GuideBeam")
	return if beam and beam.Enabled then beam.Attachment1 else nil
end

scenario("first_minute", function()
	-- A brand-new player who does what the goals strip and the guide beam
	-- say, one action a second at most, for their first minute.
	start()
	type Run = {
		FirstShown: number?,
		FirstBuild: number?,
		DailyOpened: number?,
		DailyBeforeBuild: boolean,
		WorstGap: number,
		Seen: { [string]: string },
		WrongTarget: { string },
		BarShownInIntro: boolean,
		BuiltAt30: number,
		Claims: number,
		BeamAtPad: boolean, -- the beam pointed at the collect pad with nothing affordable
		PadForNothing: { string }, -- sent to the pad for cash that buys nothing
		Backwards: { string }, -- the strip went back to "wait" with nothing built
		Changes: number, -- how often the strip changed what it asks for
		BadWait: { string }, -- a "wait" that didn't name what is next and when
		ClaimHidInstruction: boolean, -- an order to claim took the instruction's place
		BadgeShown: boolean, -- an order to claim showed as a badge beside the instruction
	}
	local function built(player: any): number
		return #remotesTo(player, "ItemBuilt")
	end
	-- One step of doing what the strip and the beam say. Returns whether she
	-- did something.
	-- (`beamOnly`: she never reads the strip, and goes only where the beam points.)
	local function act(player: any, claimDaily: boolean, beamOnly: boolean?): boolean
		local strip, showing = goalsStrip(player)
		local target = guideTarget()
		local daily = gui(player):FindFirstChild("HUD") and panel(player, "Daily")
		if daily and daily.Visible then
			local claimButton = if claimDaily then findText(daily, "CLAIM!", "TextButton") else nil
			Runtime.Click(claimButton or daily:FindFirstChild("Close", true))
		elseif beamOnly then
			if not target then
				return false
			end
			Runtime.Touch(target.Parent, player)
		elseif showing == "Claim" or (showing and strip:GetAttribute("Claimable") == true) then
			Runtime.Click(strip)
		elseif target then
			Runtime.Touch(target.Parent, player)
		elseif showing == "Collect" then
			Runtime.Touch(plotOf(player).CollectPad, player)
		else
			return false
		end
		return true
	end
	local function firstMinute(player: any, claimDaily: boolean, beamOnly: boolean?): Run
		local joined = Runtime.Now()
		local run: Run = {
			DailyBeforeBuild = false,
			WorstGap = 0,
			Seen = {},
			WrongTarget = {},
			BarShownInIntro = false,
			BuiltAt30 = 0,
			Claims = 0,
			BeamAtPad = false,
			PadForNothing = {},
			Backwards = {},
			Changes = 0,
			BadWait = {},
			ClaimHidInstruction = false,
			BadgeShown = false,
		}
		local lastShowing: string? = nil
		local wrongBefore = false
		local builtAtChange = 0
		local lastGuided = joined
		local lastAction = -math.huge
		while Runtime.Now() - joined < 60 do
			Runtime.Advance(0.25)
			local now = Runtime.Now() - joined
			local _, showing, text = goalsStrip(player)
			local target = guideTarget()
			local hud = gui(player):FindFirstChild("HUD")
			local daily = hud and panel(player, "Daily")
			local rebirthBar = hud and hud.Top:FindFirstChild("RebirthProgress")
			-- Guided: the strip says what to do, or the beam points somewhere.
			if showing or target then
				run.FirstShown = run.FirstShown or now
				lastGuided = Runtime.Now()
			else
				run.WorstGap = math.max(run.WorstGap, Runtime.Now() - lastGuided)
			end
			if showing and not run.Seen[showing] then
				run.Seen[showing] = text
			end
			-- What the strip asks for only moves forward: wait, collect,
			-- buy. It goes back to "wait" only for the next thing, after a
			-- build.
			if showing and showing ~= lastShowing then
				run.Changes += 1
				if showing == "Wait" and lastShowing ~= nil and built(player) == builtAtChange then
					table.insert(run.Backwards, string.format("%.1fs %s -> %s", now, tostring(lastShowing), text))
				end
				lastShowing = showing
				builtAtChange = built(player)
			end
			if showing == "Wait" and not string.find(text, "^Next: [%a ]+ %$%d+ | Ready in %d+s") then
				table.insert(run.BadWait, text)
			end
			-- While she is new, the instruction is always there: an order
			-- to claim is a badge beside it.
			local stripNow = gui(player).HUD:FindFirstChild("Goals")
			if not hasItem(player, "A_Upgrader2") and showing == "Claim" then
				run.ClaimHidInstruction = true
			end
			if showing and stripNow:GetAttribute("Claimable") == true then
				local badge = stripNow:FindFirstChild("ClaimBadge")
				if badge and badge.Visible and (showing == "Buy" or showing == "Collect" or showing == "Wait") then
					run.BadgeShown = true
				end
			end
			if built(player) >= 1 and not run.FirstBuild then
				run.FirstBuild = now
			end
			if daily and daily.Visible and not run.DailyOpened then
				run.DailyOpened = now
				run.DailyBeforeBuild = run.FirstBuild == nil
			end
			if rebirthBar and rebirthBar.Visible and not hasItem(player, "A_Upgrader2") then
				run.BarShownInIntro = true
			end
			if now <= 30 then
				run.BuiltAt30 = built(player)
			end
			-- The strip and the beam agree. (The beam follows a moment later.)
			local wrong = false
			if showing == "Buy" and target then
				local item = target.Parent and target.Parent.Parent
				local name = item and item:FindFirstChild("ItemName", true)
				wrong = not (name and string.find(text, name.Text, 1, true))
			elseif showing == "Collect" and target and target.Parent ~= plotOf(player).CollectPad then
				wrong = true
			end
			if wrong and wrongBefore then
				table.insert(run.WrongTarget, text)
			end
			wrongBefore = wrong
			if target and target.Parent == plotOf(player).CollectPad then
				local cheapest = math.huge
				for _, b in plotOf(player).Buttons:GetChildren() do
					cheapest = math.min(cheapest, b:GetAttribute("Price"))
				end
				run.BeamAtPad = run.BeamAtPad or cash(player) < cheapest
			end
			-- The pad is only named when collecting pays for something.
			if showing == "Collect" or (target and target.Parent == plotOf(player).CollectPad) then
				local cheapest = math.huge
				for _, b in plotOf(player).Buttons:GetChildren() do
					cheapest = math.min(cheapest, b:GetAttribute("Price"))
				end
				local bank = plotOf(player):GetAttribute("Bank") or 0
				if cash(player) + bank < cheapest - 0.01 then
					table.insert(
						run.PadForNothing,
						string.format("%.1fs $%.0f + $%.0f < $%.0f", now, cash(player), bank, cheapest)
					)
				end
			end
			if Runtime.Now() - lastAction >= 1 then
				local stripNow2 = gui(player).HUD:FindFirstChild("Goals")
				if
					not beamOnly and (showing == "Claim" or (showing and stripNow2:GetAttribute("Claimable") == true))
				then
					run.Claims += 1
				end
				if act(player, claimDaily, beamOnly) then
					lastAction = Runtime.Now()
				end
			end
		end
		print(
			string.format(
				"  %s: guidance from %.1fs, first build at %.1fs, daily window at %.1fs, %d builds by 30s, %d by 60s, %d orders claimed, longest wait for guidance %.1fs",
				player.Name,
				run.FirstShown or -1,
				run.FirstBuild or -1,
				run.DailyOpened or -1,
				run.BuiltAt30,
				built(player),
				run.Claims,
				run.WorstGap
			)
		)
		return run
	end

	local alice = Runtime.AddPlayer({ Name = "Alice", Client = true })
	local run = firstMinute(alice, true)
	local seen = run.Seen
	expect(run.FirstShown and run.FirstShown <= 5, "the strip or the beam says what to do within 5 s of joining")
	expect(
		seen.Buy and string.find(seen.Buy, "Step on the green button: Slime Dropper (FREE)", 1, true),
		"a new player is told to step on the free dropper's button: " .. tostring(seen.Buy)
	)
	expect(
		seen.Collect and string.find(seen.Collect, "Collect your cash at the gold pad", 1, true),
		"then to collect their cash: " .. tostring(seen.Collect)
	)
	expect(
		seen.Wait and string.find(seen.Wait, "^Next: [%a ]+ %$%d+ | Ready in %d+s") and #run.BadWait == 0,
		"and, every time there is a wait, what comes next and when: "
			.. tostring(seen.Wait)
			.. " "
			.. table.concat(run.BadWait, "; ")
	)
	expect(
		#run.Backwards == 0,
		'the strip never flips back from "collect" to "wait" (' .. table.concat(run.Backwards, "; ") .. ")"
	)
	expect(
		#run.PadForNothing == 0,
		"she is only sent to the collect pad when that pays for what is next ("
			.. table.concat(run.PadForNothing, "; ")
			.. ")"
	)
	expect(
		run.Changes <= 3 * built(alice) + 3,
		string.format(
			"the strip changes what it asks for about three times a build (%d changes, %d builds)",
			run.Changes,
			built(alice)
		)
	)
	expect(
		run.BadgeShown and not run.ClaimHidInstruction,
		"an order to claim shows as a badge beside the instruction, never in its place"
	)
	expect(
		#run.WrongTarget == 0,
		"the guide beam points at what the strip names (" .. table.concat(run.WrongTarget, "; ") .. ")"
	)
	expect(run.BeamAtPad, "with nothing affordable and cash on the plot, the beam points at the collect pad")
	expect(
		run.WorstGap <= 5,
		string.format("she is never more than 5 s without a target or an instruction (%.1fs)", run.WorstGap)
	)
	expect(run.BuiltAt30 >= 3, string.format("following them she has built 3 things within 30 s (%d)", run.BuiltAt30))
	expect(
		run.FirstBuild and run.DailyOpened and not run.DailyBeforeBuild and run.DailyOpened - run.FirstBuild <= 2.5,
		"the daily window opens right after her first build, not before"
	)
	expect(alice:GetAttribute("DailyReady") == false, "(she claimed the daily reward)")
	expect(run.Claims >= 3, "finished orders are claimed on the strip (" .. run.Claims .. ")")
	expect(not run.BarShownInIntro, "the rebirth bar stays out of a new player's way")
	expect(not hasItem(alice, "Floor"), "the guide sends her to machines first, not decor")

	-- She keeps following them: a few minutes in, the intro is over.
	local rebirthBar = gui(alice).HUD.Top.RebirthProgress
	local deadline = Runtime.Now() + 8 * 60
	while Runtime.Now() < deadline and not hasItem(alice, "A_Upgrader2") do
		Runtime.Advance(1)
		act(alice, true)
	end
	Runtime.Advance(1)
	expect(hasItem(alice, "A_Upgrader2"), "following the guide she owns the Glitter Infuser within minutes")
	-- The rebirth bar would cover the signs ahead of her, so it waits until a
	-- rebirth is close. Until then the Rebirth button says what one costs.
	local services = Runtime.Game().ServerScriptService.Server.Services
	local Format = Runtime.Require(Runtime.Game().ReplicatedStorage.Shared.Format)
	local rebirthPrice = alice:GetAttribute("RebirthPrice")
	local caption = menuButton(alice, "Rebirth").Caption
	expect(
		not rebirthBar.Visible and caption.Text == Format.Money(rebirthPrice) and caption.AutoLocalize == false,
		"then the Rebirth button shows what a rebirth costs (" .. caption.Text .. ")"
	)
	Runtime.Await(function()
		Runtime.Require(services.DataService).Get(alice).Cash = math.floor(rebirthPrice * 0.9)
		Runtime.Require(services.TycoonService).Refresh(alice)
	end, 5)
	Runtime.Advance(1)
	expect(rebirthBar.Visible and caption.Text == "Rebirth", "and the rebirth bar shows when she has most of the price")
	local strip, showing, text = goalsStrip(alice)
	expect(
		showing == "Order" or showing == "Claim",
		"and the strip shows a factory order: " .. tostring(showing) .. " " .. text
	)

	-- The strip on a computer sits under the rebirth bar and notices start below it.
	local s = strip.AutoScale.Scale
	local top = gui(alice).HUD.Top
	local barBottom = top.Position.Y.Offset + (rebirthBar.Position.Y.Offset + rebirthBar.Size.Y.Offset) * s
	local stripTop = strip.Position.Y.Offset
	local stripBottom = stripTop + strip.Size.Y.Offset * s
	expect(
		strip.Position.X.Scale == 0.5
			and strip.AnchorPoint.X == 0.5
			and stripTop >= barBottom
			and stripTop - barBottom < 20,
		string.format(
			"on a computer the strip sits just under the rebirth bar (bar to %.0f, strip from %.0f)",
			barBottom,
			stripTop
		)
	)
	local announcements = gui(alice).Notifications.Announcements
	expect(
		announcements.Position.Y.Offset >= stripBottom,
		string.format(
			"announcements start below the strip (%.0f, strip to %.0f)",
			announcements.Position.Y.Offset,
			stripBottom
		)
	)

	-- Tapping the strip with nothing to claim opens the window with every order.
	for _ = 1, 10 do
		_, showing = goalsStrip(alice)
		if showing ~= "Claim" then
			break
		end
		Runtime.Click(strip)
		Runtime.Advance(0.6)
	end
	Runtime.Click(strip)
	Runtime.Advance(0.5)
	local window = panel(alice, "Factory Orders")
	expect(window and window.Visible, "a tap on the strip opens the Factory Orders window")
	local chainRow = window and window:FindFirstChild("Chain", true)
	local chainTitle = chainRow and chainRow:FindFirstChild("Title")
	local chainNumber = chainRow and chainRow:FindFirstChild("Number")
	expect(
		chainTitle and chainNumber and string.find(chainNumber.Text, "^%d+%.$") and string.find(chainTitle.Text, "^%a"),
		"which lists the current order: "
			.. tostring(chainNumber and chainNumber.Text)
			.. " "
			.. tostring(chainTitle and chainTitle.Text)
	)
	-- Counters are kept away from the automatic translation, in labels of
	-- their own: the words beside them are the same for every player.
	local chainCount = chainRow and chainRow:FindFirstChild("Progress", true)
	expect(
		chainNumber
			and chainNumber.AutoLocalize == false
			and chainCount
			and chainCount.AutoLocalize == false
			and chainTitle.AutoLocalize ~= false,
		"the order's number and its counter are not translated, its title is"
	)
	local header = window and window:FindFirstChild("DailyHeader", true)
	expect(
		header and string.find(header.Text, "first rebirth") and not window:FindFirstChild("Daily1", true).Visible,
		"and says daily orders start after the first rebirth"
	)
	Runtime.RemovePlayer(alice)
	Runtime.Advance(3)
	-- The funnel reaches Roblox in step order, even though Alice bought two
	-- machines with her daily reward before she collected anything: Roblox
	-- would otherwise count "Collected cash" as done at her first purchase.
	local function funnelInOrder(player: any): (boolean, string)
		local last, ok = 0, true
		for _, e in analyticsFor(player, "LogOnboardingFunnelStepEvent") do
			ok = ok and e.Args[1] > last
			last = e.Args[1]
		end
		return ok and last >= 5, funnelOf(player)
	end
	local aliceBoughtFirst = false
	for _, e in analyticsFor(alice, "LogEconomyEvent") do
		if e.Args[5] == "Shop" then
			aliceBoughtFirst = true
		elseif e.Args[6] == "Collect" then
			break
		end
	end
	local aliceOrdered, aliceFunnel = funnelInOrder(alice)
	expect(aliceBoughtFirst, "(Alice paid for a machine before she first collected)")
	expect(aliceOrdered, "analytics: her funnel steps still arrive in order, up to the upgrader: " .. aliceFunnel)
	-- (Simulated clients share one world: Alice's beam would still be there.)
	local oldBeam = Runtime.Game().Workspace.Terrain:FindFirstChild("GuideBeam")
	if oldBeam then
		oldBeam:Destroy()
	end

	-- Bea closes the daily window without claiming: the order rewards alone
	-- still get her going.
	local bea = Runtime.AddPlayer({ Name = "Bea", Client = true })
	local beaRun = firstMinute(bea, false)
	expect(
		beaRun.BuiltAt30 >= 2 and built(bea) >= 3,
		string.format(
			"without the daily reward she builds %d things in 30 s and %d in a minute",
			beaRun.BuiltAt30,
			built(bea)
		)
	)
	expect(
		beaRun.WorstGap <= 5,
		string.format("and is never more than 5 s without a target or an instruction (%.1fs)", beaRun.WorstGap)
	)
	expect(
		bea:GetAttribute("DailyReady") == true and menuButton(bea, "Daily").Badge.Visible,
		'the daily reward keeps its "!" for later'
	)
	expect(#beaRun.Backwards == 0 and #beaRun.PadForNothing == 0, "nor sent to the pad for nothing, or back and forth")
	Runtime.RemovePlayer(bea)
	Runtime.Advance(3)
	local beaOrdered, beaFunnel = funnelInOrder(bea)
	expect(beaOrdered, "analytics: Bea's funnel steps arrive in order too: " .. beaFunnel)
	oldBeam = Runtime.Game().Workspace.Terrain:FindFirstChild("GuideBeam")
	if oldBeam then
		oldBeam:Destroy()
	end

	-- Cleo never reads the strip and claims nothing: she only goes where the
	-- beam points. That alone builds as much as buying whatever she can.
	local cleo = Runtime.AddPlayer({ Name = "Cleo", Client = true })
	local cleoRun = firstMinute(cleo, false, true)
	expect(built(cleo) >= 3, string.format("following only the beam she builds 3 things in a minute (%d)", built(cleo)))
	expect(
		#cleoRun.PadForNothing == 0 and cleoRun.BeamAtPad,
		"the beam takes her to the pad when the cash there pays for the next machine ("
			.. table.concat(cleoRun.PadForNothing, "; ")
			.. ")"
	)
	noUnexpectedWarnings("first_minute")
	report("first_minute")
end)

scenario("orders", function()
	-- Factory Orders on the server: progress from real events, claims checked,
	-- rewards paid once, all of it saved and reported.
	start({ FrameTime = 0.1, TestIds = true })
	local game = Runtime.Game()
	local services = game.ServerScriptService.Server.Services
	local DataService = Runtime.Require(services.DataService)
	local TycoonService = Runtime.Require(services.TycoonService)
	local Orders = Runtime.Require(game.ReplicatedStorage.Shared.Orders)
	local Logic = Runtime.Require(game.ReplicatedStorage.Shared.Logic)
	local remotes = game.ReplicatedStorage.Remotes
	local function claim(player: any, slot: any): (boolean, string)
		return Runtime.Await(function()
			return remotes.ClaimOrder.OnServerInvoke(player, slot)
		end, 5)
	end
	local function view(player: any): { any }
		return Orders.Decode(player:GetAttribute("Orders"))
	end
	local function onServer(player: any, change: (any) -> ())
		Runtime.Await(function()
			local data = DataService.Get(player)
			change(data)
			TycoonService.Refresh(player)
		end, 5)
		Runtime.Advance(0.3)
	end

	local alice = Runtime.AddPlayer({ Name = "Alice", Client = true })
	Runtime.Advance(3)
	local first = view(alice)[1]
	expect(
		#view(alice) == 1 and first.Slot == 0 and first.Key == "1" and first.Progress == 0 and first.Goal == 1,
		"a new player starts on the first order: " .. tostring(alice:GetAttribute("Orders"))
	)
	-- The shop is open when she builds her dropper: the daily window doesn't
	-- open over it, only its "!" shows.
	Runtime.Click(menuButton(alice, "Shop"))
	Runtime.Advance(0.5)
	local shop, daily = panel(alice, "Shop"), panel(alice, "Daily")
	local ok, message = claim(alice, 0)
	expect(
		ok == false and string.find(message, "isn't done"),
		"an order that isn't done can't be claimed: " .. tostring(message)
	)
	touchButton(alice, "A_Dropper1")
	Runtime.Advance(4)
	expect(shop.Visible and not daily.Visible, "the daily window doesn't open over another window")
	expect(menuButton(alice, "Daily").Badge.Visible, 'its menu button shows the "!" instead')
	Runtime.Click(shop:FindFirstChild("Close", true))
	Runtime.Advance(8)
	expect(not daily.Visible, "and it doesn't pop up later either")

	-- Order 1 is done: the reward is paid once.
	expect(view(alice)[1].Progress == 1, "building the dropper finishes order 1")
	for _, bad in { -1, 0.5, 5, 1e300, 0 / 0, math.huge, "0", true, {} } do
		Runtime.Advance(0.4)
		ok = claim(alice, bad)
		expect(ok == false, "a claim for slot " .. tostring(bad) .. " is refused")
	end
	Runtime.Advance(0.4)
	expect(cash(alice) == 0 and alice:GetAttribute("BoostSeconds") == 0, "(no reward so far)")
	ok, message = claim(alice, 0)
	expect(
		ok == true and message == "Order done: $10!" and cash(alice) == 10 and alice:GetAttribute("BoostSeconds") == 0,
		"claiming it pays a little cash, and no 2x boost: " .. tostring(message)
	)
	ok, message = claim(alice, 0)
	expect(ok == false and message == "Slow down!", "claims are rate limited")
	Runtime.Advance(0.4)
	ok = claim(alice, 0)
	expect(
		ok == false and cash(alice) == 10 and view(alice)[1].Key == "2",
		"a second claim pays nothing: order 2 isn't done"
	)

	-- Order 2 counts a real collect; order 3 and 4 the machines she owns.
	Runtime.Advance(3)
	collect(alice)
	expect(view(alice)[1].Progress == 1, "collecting cash finishes order 2")
	expect(claim(alice, 0) == true, "(claimed)")
	onServer(alice, function(data)
		data.Cash += 200
	end)
	touchButton(alice, "A_Dropper2")
	Runtime.Advance(0.4)
	expect(claim(alice, 0) == true, "owning Slime Dropper II finishes order 3")
	touchButton(alice, "A_Upgrader1")
	Runtime.Advance(0.4)
	expect(claim(alice, 0) == true, "owning the Slime Mixer finishes order 4")

	-- Order 5 pays cash: some seconds of income, at least $40.
	local entry = view(alice)[1]
	expect(
		entry.Key == "5" and entry.Goal == 500 and entry.Progress > 0 and entry.Progress < 500,
		"order 5 follows the cash earned so far"
	)
	onServer(alice, function(data)
		data.TotalEarned = 500
	end)
	local before = cash(alice)
	ok, message = claim(alice, 0)
	local paid = cash(alice) - before
	expect(ok == true and paid >= 40 and paid <= 100, "a cash order pays into the wallet: " .. tostring(message))

	-- Order 6 (a daily reward claimed) and order 10 (a free gift opened) come
	-- from the real rewards.
	expect(view(alice)[1].Key == "6" and view(alice)[1].Progress == 0, "order 6 waits for a daily reward")
	Runtime.Await(function()
		return remotes.ClaimDaily.OnServerInvoke(alice)
	end, 5)
	Runtime.Advance(0.5)
	expect(view(alice)[1].Progress == 1, "claiming the daily reward finishes it")
	local boost = alice:GetAttribute("BoostSeconds")
	ok, message = claim(alice, 0)
	local gained = alice:GetAttribute("BoostSeconds") - boost
	expect(
		ok == true and message == "Order done: 30 sec of 2x cash!" and gained > 25 and gained <= 30,
		"a milestone order pays a short 2x boost, named as the strip names it: " .. tostring(message)
	)
	onServer(alice, function(data)
		data.Orders.Index = 10
	end)
	expect(view(alice)[1].Key == "10" and view(alice)[1].Progress == 0, "order 10 waits for a free gift")
	Runtime.Advance(125, 0.5)
	Runtime.Await(function()
		return remotes.ClaimGift.OnServerInvoke(alice, 1)
	end, 5)
	Runtime.Advance(0.5)
	expect(view(alice)[1].Progress == 1, "opening a free gift finishes it")
	expect(claim(alice, 0) == true, "(claimed)")

	-- Daily orders start with the first rebirth.
	expect(#view(alice) == 1, "no daily orders before the first rebirth")
	onServer(alice, function(data)
		data.Rebirths = 1
	end)
	local entries = view(alice)
	expect(
		#entries == 5
			and entries[2].Slot == 1
			and entries[4].Slot == 3
			and entries[5].Key == "Bonus"
			and entries[5].Goal == 3,
		"after it there are three daily orders and their bonus: " .. tostring(alice:GetAttribute("Orders"))
	)
	local zero = true
	for slot = 1, 3 do
		zero = zero
			and entries[slot + 1].Progress == 0
			and entries[slot + 1].Goal >= 1
			and not entries[slot + 1].Claimed
	end
	expect(zero, "each starts from zero")
	Runtime.Advance(0.4)
	ok = claim(alice, 1)
	expect(ok == false, "a daily order that isn't done can't be claimed")
	Runtime.Advance(0.4)
	ok = claim(alice, 4)
	expect(ok == false, "nor the bonus")
	-- Cash that isn't the factory's income (a reward, a cash pack, offline
	-- earnings) moves none of them: "Earn" counts what is made while playing.
	onServer(alice, function(data)
		Logic.AddCash(data, 1e7)
	end)
	local still = true
	for slot = 1, 3 do
		local e = view(alice)[slot + 1]
		still = still and e.Progress < 0.05 * e.Goal
	end
	expect(still, "cash from rewards doesn't finish a daily order: " .. tostring(alice:GetAttribute("Orders")))
	local dailyBoost = 0
	local hasEarn = false
	for slot = 1, 3 do
		local def = Orders.Daily[view(alice)[slot + 1].Key]
		dailyBoost += def.Reward.BoostSeconds or 0
		hasEarn = hasEarn or def.Id == "Earn"
	end
	-- Finish all three (as if she had played the day): each pays once, then the bonus.
	onServer(alice, function(data)
		data.Orders.Income += 1e7
		data.Stats.ItemsBought += 20
		data.Stats.PlayTime += 3600
		data.Orders.Gifts += 5
		data.Rebirths += 1
	end)
	entries = view(alice)
	expect(entries[5].Progress == 3, "with all three done the bonus is ready")
	boost = alice:GetAttribute("BoostSeconds")
	for slot = 1, 3 do
		Runtime.Advance(0.4)
		ok = claim(alice, slot)
		expect(ok == true, "daily order " .. slot .. " is claimed")
		Runtime.Advance(0.4)
		local again = claim(alice, slot)
		expect(again == false, "and not twice")
	end
	gained = alice:GetAttribute("BoostSeconds") - boost
	expect(
		gained > dailyBoost - 5 and gained <= dailyBoost and dailyBoost <= 120,
		string.format("(their boosts were added once each: %.0f s of %d)", gained, dailyBoost)
	)
	before = cash(alice)
	boost = alice:GetAttribute("BoostSeconds")
	Runtime.Advance(0.4)
	ok = claim(alice, 4)
	local bonus = cash(alice) - before
	gained = alice:GetAttribute("BoostSeconds") - boost
	expect(
		ok == true and bonus >= 5_000 and gained > 40 and gained <= 45,
		string.format("the bonus for all three pays cash and a short boost: $%s, %.0f s", tostring(bonus), gained)
	)
	Runtime.Advance(0.4)
	ok = claim(alice, 4)
	expect(ok == false and cash(alice) - before < bonus + 100, "once")
	entries = view(alice)
	expect(
		entries[2].Claimed and entries[3].Claimed and entries[4].Claimed and entries[5].Claimed,
		"the client is told they are claimed"
	)

	-- The next day (UTC): new orders, nothing carried over.
	onServer(alice, function(data)
		data.Orders.Day -= 1
	end)
	entries = view(alice)
	local fresh = #entries == 5
	for slot = 1, 3 do
		-- (A moment of income and play time has passed since.)
		fresh = fresh and entries[slot + 1].Progress < 0.05 * entries[slot + 1].Goal and not entries[slot + 1].Claimed
	end
	expect(
		fresh and not entries[5].Claimed and entries[5].Progress == 0,
		"a new day brings three new orders: " .. tostring(alice:GetAttribute("Orders"))
	)
	-- The strip goes for whatever is closest to done.
	local _, showing, text = goalsStrip(alice)
	expect(showing == "Order" or showing == "Claim", "the strip shows an order: " .. tostring(showing) .. " " .. text)
	-- The window lists them, with a countdown to the next ones.
	local strip = goalsStrip(alice)
	local window = panel(alice, "Factory Orders")
	if showing == "Claim" then
		Runtime.Click(strip)
		Runtime.Advance(0.6)
	end
	Runtime.AdvanceUntil(function()
		local _, now = goalsStrip(alice)
		return now == "Order"
	end, 5)
	Runtime.Click(strip)
	Runtime.Advance(1.2)
	local header = window:FindFirstChild("DailyHeader", true)
	expect(
		window.Visible
			and window:FindFirstChild("Daily3", true).Visible
			and window:FindFirstChild("Bonus", true).Visible
			and string.find(header.Text, "New ones in %d+h %d+m"),
		"the window lists today's orders and when new ones come: " .. header.Text
	)
	-- The strip keeps the counter apart from the words: the counter isn't
	-- translated (every value would be a new string), the reward beside it is.
	local count, stripReward = strip.Bar:FindFirstChild("Count"), strip.Bar:FindFirstChild("Reward")
	expect(
		count and count.Visible and count.AutoLocalize == false and string.find(count.Text, "/", 1, true),
		"the strip's counter is a label of its own that isn't translated: " .. tostring(count and count.Text)
	)
	expect(
		stripReward
			and stripReward.Visible
			and stripReward.AutoLocalize ~= false
			and not string.find(stripReward.Text, "/", 1, true),
		"the reward beside it is: " .. tostring(stripReward and stripReward.Text)
	)
	local counters = true
	for _, name in { "Chain", "Daily1", "Daily2", "Daily3", "Bonus" } do
		local progress = window:FindFirstChild(name, true).Bar.Progress
		counters = counters and progress.AutoLocalize == false and string.find(progress.Text, "/", 1, true) ~= nil
	end
	expect(counters, "and so are the window's counters")
	-- A claim from the window's own button.
	onServer(alice, function(data)
		data.Orders.Income += 1e9
		data.Stats.ItemsBought += 20
		data.Stats.PlayTime += 3600
		data.Orders.Gifts += 5
		data.Rebirths += 1
	end)
	local row = window:FindFirstChild("Daily1", true)
	boost = alice:GetAttribute("BoostSeconds")
	before = cash(alice)
	local promised = string.gsub(row.Reward.Text, "^🎁 ", "")
	expect(row.Claim.Visible and row.Claim.Text == "CLAIM!", "a finished order gets a CLAIM! button in the window")
	-- The strip offers the same claim, in words that fit a mouse and a finger.
	_, showing, text = goalsStrip(alice)
	expect(
		showing == "Claim"
			and string.find(text, "Claim: ", 1, true)
			and not string.find(string.lower(text), "tap")
			and not string.find(string.lower(text), "click"),
		'the strip says "Claim", not "tap" or "click": ' .. text
	)
	Runtime.Click(row.Claim)
	Runtime.Advance(1)
	expect(
		(alice:GetAttribute("BoostSeconds") > boost + 20 or cash(alice) >= before + 2000) and row.Claim.Text == "✓",
		"which pays it"
	)
	expect(toastShown(alice, "Order done:"), "and a toast says what it paid")
	-- The same reward is written the same way before and after.
	expect(
		if string.find(promised, "2x cash", 1, true)
			then toastShown(alice, "Order done: " .. promised .. "!")
			else toastShown(alice, "Order done: %$"),
		"in the words the order promised: " .. promised
	)
	Runtime.Click(window:FindFirstChild("Close", true))
	-- The bonus too: it must stay claimed when she comes back.
	Runtime.Advance(0.4)
	local bonusBefore = cash(alice)
	expect(claim(alice, 4) == true, "(today's bonus claimed)")
	local bonus2 = cash(alice) - bonusBefore

	-- It is all saved, and reported.
	local wallet = cash(alice)
	local index = view(alice)[1].Key
	Runtime.RemovePlayer(alice)
	Runtime.Advance(3)
	local saved = savedData(alice.UserId)
	local o = saved and saved.Data.Orders
	expect(
		o
			and tostring(o.Index) == index
			and o.Collects >= 1
			and o.Gifts >= 1
			and #o.Picks == 3
			and o.Claimed[1] == true
			and o.Claimed[2] == false
			and o.Bonus == true
			and o.Income > 1e9,
		"the orders are in the save"
	)
	local events = customEventsOf(alice, "OrderClaimed")
	local names = {}
	for _, e in events do
		table.insert(names, (string.gsub(e, " = 1$", "")))
	end
	local list = table.concat(names, ", ")
	expect(
		string.sub(list, 1, 59) == "Order 1, Order 2, Order 3, Order 4, Order 5, Order 6, Order"
			and string.find(list, "Daily Bonus", 1, true)
			and string.find(list, "Daily Earn", 1, true),
		"every claim is reported to analytics as a custom event, once: " .. list
	)
	local flows, earned, spent = cashFlowsOf(alice)
	expect(
		(flows["+Gameplay/Order"] or 0) >= paid and (flows["+Gameplay/DailyOrder"] or 0) >= bonus + bonus2,
		string.format(
			"cash rewards are reported as cash in (%s, %s)",
			tostring(flows["+Gameplay/Order"]),
			tostring(flows["+Gameplay/DailyOrder"])
		)
	)
	expect(
		math.abs(earned - spent - (wallet - 200 - 1e7)) < 1,
		string.format(
			"every dollar in and out is reported: %d in - %d out = %d (wallet %d, of which 200 and 10M from the test)",
			earned,
			spent,
			earned - spent,
			wallet
		)
	)

	-- She comes back with a slow save (longer than the old 6 s timer): the
	-- daily reward isn't ready, so nothing opens.
	Runtime.DataStores.Latency = 4
	local back = Runtime.AddPlayer({ Name = "Alice", UserId = alice.UserId, Client = true })
	Runtime.AdvanceUntil(function()
		return back:GetAttribute("DataLoaded") == true
	end, 60)
	Runtime.DataStores.Latency = 0.15
	Runtime.Advance(3)
	expect(view(back)[1].Key == index and #view(back) == 5, "the orders are back after rejoining")
	expect(not panel(back, "Daily").Visible, "the daily window stays closed when no reward is ready")
	-- What she claimed stays claimed: the bonus can't be had twice by rejoining.
	entries = view(back)
	expect(
		entries[2].Claimed and not entries[3].Claimed and Orders.IsDone(entries[3]) and entries[5].Claimed,
		"the claimed order and the claimed bonus are still claimed: " .. tostring(back:GetAttribute("Orders"))
	)
	before = cash(back)
	ok, message = claim(back, 4)
	expect(
		ok == false and string.find(message, "already") and cash(back) == before,
		"a second claim of the bonus is refused after a rejoin: " .. tostring(message)
	)
	Runtime.Advance(0.4)
	ok, message = claim(back, 1)
	expect(
		ok == false and string.find(message, "already") and cash(back) == before,
		"and of the order: " .. tostring(message)
	)

	-- Midnight (UTC) comes with two orders finished and not claimed: they
	-- are paid, not lost, and she is told.
	local lateBoost = 0
	local lateCash = false
	for slot = 2, 3 do
		local reward = Orders.Daily[entries[slot + 1].Key].Reward
		lateBoost += reward.BoostSeconds or 0
		lateCash = lateCash or reward.IncomeMinutes ~= nil
	end
	local claimsBefore = #customEventsOf(back, "OrderClaimed")
	boost = back:GetAttribute("BoostSeconds")
	before = cash(back)
	onServer(back, function(data)
		data.Orders.Day -= 1
	end)
	Runtime.Advance(1)
	gained = back:GetAttribute("BoostSeconds") - boost
	expect(
		gained > lateBoost - 5 and gained <= lateBoost and (cash(back) > before) == lateCash,
		string.format(
			"yesterday's finished orders are paid when the new ones come (%.0f s of %d, $%d)",
			gained,
			lateBoost,
			cash(back) - before
		)
	)
	expect(
		notified(back, "Yesterday's finished orders paid") == 1 and toastShown(back, "New daily orders are here!"),
		"and a notice says so, once"
	)
	entries = view(back)
	fresh = #entries == 5 and not entries[5].Claimed
	for slot = 1, 3 do
		fresh = fresh and not entries[slot + 1].Claimed and entries[slot + 1].Progress < 0.05 * entries[slot + 1].Goal
	end
	expect(fresh, "the new orders start unclaimed, from zero: " .. tostring(back:GetAttribute("Orders")))
	before = cash(back)
	boost = back:GetAttribute("BoostSeconds")
	onServer(back, function(_data) end)
	Runtime.Advance(2)
	expect(
		cash(back) == before
			and back:GetAttribute("BoostSeconds") <= boost
			and notified(back, "Yesterday's finished orders paid") == 1,
		"they are paid once"
	)
	local lateEvents = table.concat(customEventsOf(back, "OrderClaimed"), ", ")
	expect(
		#customEventsOf(back, "OrderClaimed") == claimsBefore + 2
			and string.find(lateEvents, "Daily %a+ = 1, Daily %a+ = 1$"),
		"and reported to analytics like any claim: " .. lateEvents
	)
	Runtime.RemovePlayer(back)
	Runtime.Advance(3)

	-- Bob built his dropper yesterday and never claimed: for him the window
	-- opens as soon as his save has loaded, however long that took.
	local bob = Runtime.AddPlayer({ Name = "Bob", Client = true })
	Runtime.Advance(3)
	Runtime.Click(menuButton(bob, "Shop"))
	Runtime.Advance(0.5)
	touchButton(bob, "A_Dropper1")
	Runtime.Advance(5)
	collect(bob)
	Runtime.RemovePlayer(bob)
	Runtime.Advance(3)
	Runtime.DataStores.Latency = 7
	local bobBack = Runtime.AddPlayer({ Name = "Bob", UserId = bob.UserId, Client = true })
	local loadedAt = nil
	local openedAt = nil
	local joinedAt = Runtime.Now()
	for _ = 1, 400 do
		Runtime.Advance(0.1)
		if not loadedAt and bobBack:GetAttribute("DataLoaded") == true then
			loadedAt = Runtime.Now() - joinedAt
		end
		local window2 = gui(bobBack):FindFirstChild("HUD") and panel(bobBack, "Daily")
		if window2 and window2.Visible then
			openedAt = Runtime.Now() - joinedAt
			break
		end
	end
	Runtime.DataStores.Latency = 0.15
	expect(
		loadedAt and openedAt and loadedAt > 6 and openedAt - loadedAt <= 1,
		string.format(
			"a returning player's daily window opens when the save has loaded, even after 6 s (loaded %.1fs, opened %.1fs)",
			loadedAt or -1,
			openedAt or -1
		)
	)
	Runtime.RemovePlayer(bobBack)
	Runtime.Advance(3)

	-- Dana claims a cash order while Roblox can't say that she owns 2x Cash:
	-- the reward is topped up once it can, announced and reported.
	Runtime.PassOutageUntil = math.huge
	Runtime.OwnedPasses[2101] = { [TEST_IDS.DoubleCash] = true }
	-- (Her factory is small: an order's cash is seconds of income, at most a
	-- sliver of the next rebirth, and a big factory is at that limit with
	-- or without the pass.)
	local owned = { A_Dropper1 = true, A_Dropper2 = true, A_Upgrader1 = true, A_Dropper3 = true, A_Dropper4 = true }
	local order5 = Orders.Chain[5].Reward
	Runtime.DataStores.Stores[SAVE_STORE]["Player_2101"] =
		{ Data = { Cash = 0, TotalEarned = 600, Owned = owned, Orders = { Index = 5 } } }
	local dana = Runtime.AddPlayer({ Name = "Dana", UserId = 2101 })
	Runtime.Advance(3)
	local danaOk, danaMessage = claim(dana, 0)
	local danaPaid = cash(dana)
	expect(
		danaOk == true and danaPaid > (order5.Minimum or 0) and dana:GetAttribute("Pass_DoubleCash") ~= true,
		string.format(
			"(Dana's cash order paid at the income Roblox has confirmed: %s, $%d)",
			tostring(danaMessage),
			danaPaid
		)
	)
	Runtime.PassOutageUntil = 0
	Runtime.AdvanceUntil(function()
		return dana:GetAttribute("Pass_DoubleCash") == true
	end, 120)
	Runtime.Advance(1)
	local danaSize =
		{ IncomeMinutes = order5.IncomeMinutes, Minimum = order5.Minimum, CapShare = Orders.CASH_CAP_SHARE }
	local danaFull = Logic.ReturnReward(danaSize, dana:GetAttribute("Income") or 0, 0)
	expect(
		danaFull > danaPaid and cash(dana) == danaFull,
		string.format(
			"an order's cash is topped up for a pass Roblox confirms later (%d, then %d, expected %d)",
			danaPaid,
			cash(dana),
			danaFull
		)
	)
	expect(notified(dana, "for your order reward") == 1, "the top-up is announced once")
	Runtime.RemovePlayer(dana)
	Runtime.Advance(0.5)
	local danaFlows = cashFlowsOf(dana)
	expect(
		danaFlows["+Gameplay/Order"] == danaFull
			and table.concat(customEventsOf(dana, "OrderClaimed"), ", ") == "Order 5 = 1",
		string.format(
			"analytics: the order and its top-up are reported, the claim once (%s)",
			tostring(danaFlows["+Gameplay/Order"])
		)
	)
	local _, danaEarned, danaSpent = cashFlowsOf(dana)
	local danaSaved = savedData(2101).Data.Cash
	expect(
		math.abs(danaEarned - danaSpent - danaSaved) < 1,
		string.format(
			"analytics: every dollar of hers adds up, top-up included (%d in, %d out, %d saved)",
			danaEarned,
			danaSpent,
			danaSaved
		)
	)
	noUnexpectedWarnings("orders")
	report("orders")
end)

scenario("orders_gifts", function()
	-- Free gifts start again each visit, and there are eight. A daily order
	-- that asks for three must never come up, or stay, when fewer are left
	-- to open: it could not be finished without rejoining.
	start({ FrameTime = 0.5 })
	local game = Runtime.Game()
	local services = game.ServerScriptService.Server.Services
	local DataService = Runtime.Require(services.DataService)
	local TycoonService = Runtime.Require(services.TycoonService)
	local RewardsService = Runtime.Require(services.RewardsService)
	local Orders = Runtime.Require(game.ReplicatedStorage.Shared.Orders)
	local Config = Runtime.Require(game.ReplicatedStorage.Shared.Config)
	local remotes = game.ReplicatedStorage.Remotes
	local function view(player: any): { any }
		return Orders.Decode(player:GetAttribute("Orders"))
	end
	local function keys(player: any): string
		local list = {}
		for _, entry in view(player) do
			table.insert(list, entry.Key)
		end
		return table.concat(list, ",")
	end
	local function onServer(player: any, change: (any) -> ())
		Runtime.Await(function()
			local data = DataService.Get(player)
			change(data)
			TycoonService.Refresh(player)
		end, 5)
		Runtime.Advance(1)
	end
	local function openGift(player: any, index: number): boolean
		local ok = Runtime.Await(function()
			return remotes.ClaimGift.OnServerInvoke(player, index)
		end, 5)
		Runtime.Advance(0.5)
		return ok == true
	end
	-- A daily "Gifts" order as an older server would have picked it, whatever
	-- the day: in slot 1, nothing opened for it yet.
	local function giveGiftsOrder(data: any)
		for slot, id in data.Orders.Picks do
			if id == "Gifts" then
				data.Orders.Picks[slot] = if slot == 1 then data.Orders.Picks[2] else data.Orders.Picks[1]
			end
		end
		local spare = nil
		for _, id in { "Earn", "Play", "Rebirth", "Build" } do
			if not table.find(data.Orders.Picks, id) then
				spare = id
			end
		end
		-- (Slots 2 and 3 must stay two different orders that aren't Gifts.)
		if data.Orders.Picks[2] == data.Orders.Picks[3] or data.Orders.Picks[2] == data.Orders.Picks[1] then
			data.Orders.Picks[2] = spare
			data.Orders.Goal[2] = 600
			data.Orders.Base[2] = 0
		end
		data.Orders.Picks[1] = "Gifts"
		data.Orders.Goal[1] = 3
		data.Orders.Base[1] = data.Orders.Gifts
		data.Orders.Claimed[1] = false
	end

	local alice = Runtime.AddPlayer({ Name = "Alice", Client = true })
	Runtime.Advance(3)
	touchButton(alice, "A_Dropper1")
	Runtime.Advance(1)
	expect(RewardsService.GiftsLeft(alice) == #Config.Gifts, "a visit starts with every free gift still to open")
	-- She plays for half an hour and opens the six gifts that come up.
	local opened = 0
	for index = 1, 6 do
		Runtime.AdvanceUntil(function()
			return (alice:GetAttribute("GiftsPlayed") or 0) >= 0 and openGift(alice, index)
		end, Config.Gifts[index].Minutes * 60 + 30)
		opened += 1
	end
	expect(
		opened == 6 and RewardsService.GiftsLeft(alice) == 2,
		"after half an hour two free gifts are left this visit: " .. RewardsService.GiftsLeft(alice)
	)
	-- Her first rebirth starts the daily orders now, mid-visit.
	onServer(alice, function(data)
		data.Rebirths = 1
	end)
	expect(#view(alice) == 5, "the daily orders start: " .. keys(alice))
	expect(
		not string.find(keys(alice), "Gifts", 1, true),
		"with two gifts left, none of them asks for three: " .. keys(alice)
	)
	-- An order from before (an older server's pick) that can't be finished
	-- is swapped out; the other two stay.
	local others = ""
	onServer(alice, function(data)
		giveGiftsOrder(data)
		others = data.Orders.Picks[2] .. "," .. data.Orders.Picks[3]
	end)
	local entries = view(alice)
	expect(
		#entries == 5
			and entries[2].Key ~= "Gifts"
			and entries[2].Progress < 0.05 * entries[2].Goal
			and not entries[2].Claimed,
		"an impossible gifts order makes way for another, from zero: " .. keys(alice)
	)
	expect(
		entries[3].Key .. "," .. entries[4].Key == others,
		"the day's other orders stay as they were: " .. keys(alice) .. " (" .. others .. ")"
	)
	local seen = {}
	local distinct = true
	for slot = 1, 3 do
		distinct = distinct and not seen[entries[slot + 1].Key]
		seen[entries[slot + 1].Key] = true
	end
	expect(distinct, "and no order is there twice")
	-- The strip never names it, now or a little later.
	local stuck = false
	for _ = 1, 20 do
		Runtime.Advance(0.5)
		local _, _, text = goalsStrip(alice)
		stuck = stuck or string.find(text, "free gift", 1, true) ~= nil
	end
	expect(not stuck, "the goals strip never shows an order for free gifts that can't be opened")
	Runtime.RemovePlayer(alice)
	Runtime.Advance(3)
	local oldBeam = Runtime.Game().Workspace.Terrain:FindFirstChild("GuideBeam")
	if oldBeam then
		oldBeam:Destroy()
	end

	-- She comes back: a new visit has all its gifts, so a gifts order is
	-- kept, and can be finished.
	local back = Runtime.AddPlayer({ Name = "Alice", UserId = alice.UserId, Client = true })
	Runtime.AdvanceUntil(function()
		return back:GetAttribute("DataLoaded") == true
	end, 60)
	Runtime.Advance(2)
	onServer(back, function(data)
		giveGiftsOrder(data)
	end)
	expect(
		view(back)[2].Key == "Gifts" and view(back)[2].Goal == 3,
		"in a new visit a gifts order stays: " .. keys(back)
	)
	for index = 1, 2 do
		Runtime.AdvanceUntil(function()
			return openGift(back, index)
		end, Config.Gifts[index].Minutes * 60 + 30)
	end
	expect(
		view(back)[2].Key == "Gifts" and view(back)[2].Progress == 2,
		"and counts the gifts she opens: " .. tostring(back:GetAttribute("Orders"))
	)
	Runtime.AdvanceUntil(function()
		return openGift(back, 3)
	end, Config.Gifts[3].Minutes * 60 + 30)
	local ok = Runtime.Await(function()
		return remotes.ClaimOrder.OnServerInvoke(back, 1)
	end, 5)
	expect(ok == true and view(back)[2].Claimed, "three gifts finish it, and it is claimed")
	-- The rest of the gifts go: the claimed order stays as it is.
	Runtime.Advance(1)
	expect(view(back)[2].Key == "Gifts" and view(back)[2].Claimed, "a claimed gifts order is left alone")
	noUnexpectedWarnings("orders_gifts")
	report("orders_gifts")
end)

scenario("progression", function()
	-- A full playthrough to Rebirth 3 using nothing but buttons and the UI.
	start({ FrameTime = 0.25 })
	local alice = Runtime.AddPlayer({ Name = "Alice", Client = true })
	local joined = Runtime.Now()
	Runtime.Advance(8)
	touchButton(alice, "A_Dropper1")
	local started = Runtime.Now()
	local wallets = 0 -- the cash each rebirth took
	local played = {} -- minutes from joining to each rebirth
	for r = 1, 3 do
		local price = alice:GetAttribute("RebirthPrice")
		local reached = playUntil(alice, function()
			return alice:GetAttribute("OwnsEverything") == true and cash(alice) >= price
		end, 60 * 60)
		expect(reached, string.format("can buy everything and afford rebirth %d within an hour", r))
		print(string.format("  rebirth %d reached after %.1f min", r, (Runtime.Now() - started) / 60))
		wallets += cash(alice)
		table.insert(played, (Runtime.Now() - joined) / 60)
		local rebirthPanel = panel(alice, "Rebirth")
		Runtime.Click(menuButton(alice, "Rebirth"))
		Runtime.Advance(0.5)
		local rebirthButton = findText(rebirthPanel, "REBIRTH!", "TextButton")
		expect(rebirthButton ~= nil, "rebirth button is ready")
		if rebirthButton then
			Runtime.Click(rebirthButton)
		end
		Runtime.Advance(3)
		expect(alice:GetAttribute("Rebirths") == r, "rebirth " .. r .. " happened")
		expect(#plotOf(alice).Items:GetChildren() == 1, "rebirth resets the factory to the starter conveyor")
		expect(button(alice, "A_Dropper1") ~= nil, "after rebirth the first button is back")
		expect(#remotesTo(alice, "Rebirthed") >= r, "everyone is told about the rebirth")
		-- The rebirth gave Goo: she spends it in the Slime Lab on more cash.
		local multiplier = alice:GetAttribute("Multiplier")
		Runtime.Click(menuButton(alice, "Lab"))
		Runtime.Advance(0.5)
		local row = panel(alice, "Slime Lab"):FindFirstChild("CashBoost", true)
		local levels = 0
		local owned = alice:GetAttribute("Upgrade_CashBoost")
		for _ = 1, 10 do
			local before = alice:GetAttribute("Upgrade_CashBoost")
			Runtime.Click(row.Buy)
			Runtime.Advance(0.5)
			if alice:GetAttribute("Upgrade_CashBoost") == before then
				break
			end
			levels += 1
		end
		expect(
			levels >= 1
				and math.abs(
						alice:GetAttribute("Multiplier") / multiplier
							- (1 + 0.03 * (owned + levels)) / (1 + 0.03 * owned)
					)
					< 1e-6,
			string.format("the Goo from rebirth %d buys Richer Slime in the Lab: +3%% cash a level (%d)", r, levels)
		)
		Runtime.Click(menuButton(alice, "Lab"))
		touchButton(alice, "A_Dropper1")
		started = Runtime.Now()
	end
	local saved = savedData(alice.UserId)
	expect(saved and saved.Data.Rebirths == 3, "rebirths are saved straight away")
	-- Rebirth 3 unlocks everything: buy it all once more to prove every item works.
	local reached = playUntil(alice, function()
		return alice:GetAttribute("OwnsEverything") == true
	end, 60 * 60)
	expect(reached, "every item, including the Slime Rocket, can be bought at Rebirth 3")
	-- With nothing left to buy, the next rebirth is all there is to aim for:
	-- the rebirth bar shows, though she is far from 80% of its price.
	Runtime.Advance(0.5)
	local nextPrice = alice:GetAttribute("RebirthPrice")
	expect(
		cash(alice) < nextPrice * 0.8
			and gui(alice).HUD.Top.RebirthProgress.Visible
			and menuButton(alice, "Rebirth").Caption.Text == "Rebirth",
		string.format(
			"owning everything, she sees the rebirth bar with $%d of the $%d a rebirth costs",
			cash(alice),
			nextPrice
		)
	)
	expect(
		hasItem(alice, "SlimeRocket") and hasItem(alice, "GoldStatue") and hasItem(alice, "C_Upgrader2"),
		"late items are built"
	)
	local slime = Runtime.Game().Workspace:FindFirstChild("SlimeDrops")
	local onBelts = 0
	for _, blob in (if slime then slime:GetChildren() else {}) do
		if blob.CFrame.Position.Y > -300 then -- (unused blobs wait at Y = -400)
			onBelts += 1
		end
	end
	expect(onBelts > 0, "the client shows slime blobs on the conveyors (" .. onBelts .. ")")

	-- What she did reached Roblox's analytics.
	local left = cash(alice)
	Runtime.RemovePlayer(alice)
	Runtime.Advance(1)
	local funnel = funnelOf(alice)
	expect(
		funnel
			== "1 Joined, 2 Built a dropper, 3 Collected cash, 4 Bought an item, 5 Bought an upgrader, 6 Opened conveyor 2, 7 Can rebirth, 8 Rebirthed",
		"the onboarding funnel has every step, once each, in order: " .. funnel
	)
	local flows, earned, spent = cashFlowsOf(alice)
	expect(
		math.abs(earned - spent - left) < 1,
		string.format(
			"every dollar in and out is reported: %d in - %d out = %d left (%d)",
			earned,
			spent,
			earned - spent,
			left
		)
	)
	expect(
		flows["-Shop/A_Dropper2"] == 4 * 15
			and flows["-Shop/B_Line"] == 4 * 1_200
			and flows["-Shop/C_Line"] == 3 * 40_000
			and flows["-Shop/SlimeRocket"] == 4_000_000
			and flows["-Shop/A_Dropper1"] == nil,
		"items are reported at their prices, each time bought (and free ones not at all)"
	)
	expect(
		math.abs((flows["-Rebirth/Rebirth"] or 0) - wallets) < 1,
		string.format("rebirths are reported taking all the cash (%d of %d)", flows["-Rebirth/Rebirth"] or 0, wallets)
	)
	expect(
		(flows["+Gameplay/Collect"] or 0) > 0 and flows["+Gameplay/AutoCollect"] == nil,
		"collected cash is reported as income"
	)
	-- Each report says how much cash the player had after it.
	local balancesOk, collects = true, 0
	for _, e in analyticsFor(alice, "LogEconomyEvent") do
		local balance, transaction, sku = e.Args[4], e.Args[5], e.Args[6]
		balancesOk = balancesOk and balance % 1 == 0
		if transaction == "Rebirth" then
			balancesOk = balancesOk and balance == 0
		elseif sku == "Collect" then
			collects += 1
			balancesOk = balancesOk and balance >= 1
		end
	end
	expect(
		balancesOk and collects > 0,
		"the cash left after each is reported: none after a rebirth, some after collecting"
	)
	local economy = analyticsFor(alice, "LogEconomyEvent")
	local lastBalance = if #economy > 0 then economy[#economy].Args[4] else -1
	expect(
		math.abs(lastBalance - left) < 1,
		string.format("the last cash left reported is what she left with (%d, %d)", lastBalance, left)
	)
	local rebirths = customEventsOf(alice, "Rebirth")
	local minutesOk = #rebirths == 3
	for i, text in rebirths do
		local value = tonumber(string.match(text, "^Rebirth " .. i .. " = (%d+)$"))
		-- The minutes that rebirth took: since the one before it.
		local took = played[i] - (played[i - 1] or 0)
		minutesOk = minutesOk and value ~= nil and math.abs(value - took) <= 1
	end
	expect(
		minutesOk,
		"each rebirth is reported with its level and the minutes it took: " .. table.concat(rebirths, ", ")
	)
	expect(
		#played == 3 and played[3] - played[1] > 3,
		string.format(
			"(the later rebirths took minutes of their own: %.1f, %.1f, %.1f)",
			played[1],
			played[2],
			played[3]
		)
	)
	noUnexpectedWarnings("progression")
	report("progression")
end)

scenario("lab", function()
	-- The Slime Lab: Goo from rebirths, permanent upgrades bought through the
	-- window, and what a rebirth keeps. Zoe's cash is put in her save directly
	-- (`injected`) so the playtest doesn't have to play for an hour.
	local game = start({ FrameTime = 0.1 })
	local Config = Runtime.Require(game.ReplicatedStorage.Shared.Config)
	local Logic = Runtime.Require(game.ReplicatedStorage.Shared.Logic)
	local services = game.ServerScriptService.Server.Services
	local DataService = Runtime.Require(services.DataService)
	local TycoonService = Runtime.Require(services.TycoonService)
	local buyUpgrade = game.ReplicatedStorage.Remotes.BuyUpgrade
	local zoe = Runtime.AddPlayer({ Name = "Zoe", UserId = 7001, Client = true })
	Runtime.Advance(8)
	touchButton(zoe, "A_Dropper1")
	local data = DataService.Get(zoe)
	local injected = 0
	local function setCash(amount: number)
		injected += amount - data.Cash
		data.Cash = amount
		Runtime.Await(function()
			TycoonService.Refresh(zoe)
		end, 5)
		Runtime.Advance(0.3)
	end
	-- Asks the server straight from her client, as an exploit could.
	local function invoke(...: any): (any, any)
		local args = table.pack(...)
		local ok, message = Runtime.Await(function()
			return buyUpgrade:InvokeServer(table.unpack(args, 1, args.n))
		end, 5, Runtime.Clients[zoe])
		Runtime.Advance(0.3)
		return ok, message
	end
	local function level(key: string): number
		return zoe:GetAttribute("Upgrade_" .. key)
	end
	local function row(key: string): any
		return panel(zoe, "Slime Lab"):FindFirstChild(key, true)
	end
	local function rebirthThroughTheWindow()
		Runtime.Click(menuButton(zoe, "Rebirth"))
		Runtime.Advance(0.5)
		local ready = findText(panel(zoe, "Rebirth"), "REBIRTH!", "TextButton")
		expect(ready ~= nil, "the rebirth button is ready")
		if ready then
			Runtime.Click(ready)
		end
		Runtime.Advance(2)
	end

	-- A new player has no Goo and no Lab button yet.
	local labButton = menuButton(zoe, "Lab")
	expect(labButton ~= nil and not labButton.Visible, "a new player's menu has no Lab button yet")
	expect(zoe:GetAttribute("Goo") == 0 and level("CashBoost") == 0, "a new player has no Goo and no upgrades")
	local ok, message = invoke("CashBoost")
	expect(
		ok == false and string.find(message, "Not enough Goo", 1, true),
		"an upgrade can't be bought without Goo: " .. tostring(message)
	)
	local refused = 0
	local garbage = { "Nope", "", 5, true, { "CashBoost" }, 0 / 0, string.rep("CashBoost", 500), "Upgrades" }
	for _, key in garbage do
		local bought, why = invoke(key)
		if bought == false and why == "That upgrade does not exist." then
			refused += 1
		end
	end
	local none = invoke()
	expect(
		refused == #garbage and none == false,
		"the server refuses upgrade names that don't exist, and other garbage"
	)
	expect(zoe:GetAttribute("Goo") == 0 and next(data.Upgrades) == nil, "and nothing was bought")

	-- The first rebirth, with four times its price: the cash to spare makes
	-- twice the Goo. The window says so before she rebirths.
	setCash(4_000)
	for _, id in { "Floor", "Fence", "Lamps", "LeftWall", "RightWall" } do
		touchButton(zoe, id)
	end
	expect(hasItem(zoe, "RightWall"), "(she owns five decorations)")
	setCash(Logic.RebirthPrice(0))
	Runtime.Click(menuButton(zoe, "Rebirth"))
	Runtime.Advance(0.5)
	local gooLine = panel(zoe, "Rebirth"):FindFirstChild("Goo", true)
	expect(
		gooLine
			and string.find(gooLine.Text, " " .. Config.Lab.GooBase .. " Goo", 1, true)
			and gooLine.AutoLocalize == false,
		"the rebirth window says how much Goo the rebirth gives: " .. tostring(gooLine and gooLine.Text)
	)
	expect(
		findText(panel(zoe, "Rebirth"), "Spare cash turns into extra Goo", "TextLabel") ~= nil
			and findText(panel(zoe, "Rebirth"), "You keep your Goo, Lab upgrades", "TextLabel") ~= nil,
		"and what a rebirth keeps"
	)
	setCash(Logic.RebirthPrice(0) * 4)
	local promised = zoe:GetAttribute("RebirthGoo")
	expect(
		promised == Config.Lab.GooBase * 2 and string.find(gooLine.Text, " " .. promised .. " Goo", 1, true),
		"with 4x the price it promises twice the Goo: " .. gooLine.Text
	)
	local wallets = data.Cash
	rebirthThroughTheWindow()
	expect(zoe:GetAttribute("Rebirths") == 1 and cash(zoe) == 0, "she rebirths, and her cash is gone")
	expect(
		zoe:GetAttribute("Goo") == promised,
		"the rebirth gave the Goo it promised (" .. tostring(zoe:GetAttribute("Goo")) .. ")"
	)
	expect(notified(zoe, "You got " .. promised .. " Goo for the Slime Lab") == 1, "she is told about her Goo")
	expect(#plotOf(zoe).Items:GetChildren() == 1, "without Slime-proof Decor the rebirth resets every decoration")
	expect(
		labButton.Visible and labButton.Badge.Visible,
		"the Lab button appears, with a badge: she can buy an upgrade"
	)

	-- She buys upgrades through the Lab window.
	Runtime.Click(labButton)
	Runtime.Advance(0.5)
	local lab = panel(zoe, "Slime Lab")
	expect(lab and lab.Visible, "the Lab button opens the Slime Lab")
	local gooLabel = lab.Content.Goo
	expect(
		gooLabel.Text == "🧪 " .. promised .. " Goo" and gooLabel.AutoLocalize == false,
		"the window shows her Goo: " .. gooLabel.Text
	)
	local rows = 0
	for key, info in Config.Lab.Upgrades do
		local r = row(key)
		local priced = r and r.Buy.Text == "🧪 " .. Logic.UpgradeCost(key, 0) and r.Buy.AutoLocalize == false
		local named = false
		for _, d in (if r then r:GetChildren() else {}) do
			named = named or (d:IsA("TextLabel") and d.Text == info.Name and d.AutoLocalize == true)
		end
		if
			priced
			and named
			and r.Level.Text == "Level 0" .. (if info.MaxLevel > 0 then " / " .. info.MaxLevel else "")
		then
			rows += 1
		end
	end
	expect(
		rows == 5,
		"every upgrade has a row with its name (translated), level and cost in Goo (not translated): "
			.. rows
			.. " of 5"
	)
	local cashRow = row("CashBoost")
	expect(
		cashRow.Effect.Text == "Next: +3% cash  (about +3% income)" and cashRow.Effect.AutoLocalize == false,
		"a row says what the next level does, and what that does to her income: " .. cashRow.Effect.Text
	)
	-- The rows that change the income say by how much, one of them is marked
	-- as the best value, and the others are marked as comfort.
	local dripRow = row("DropperSpeed")
	local dripGain = string.match(dripRow.Effect.Text, "^Next: %+3%% drop speed  %(about %+([%d%.]+)%% income%)$")
	expect(
		dripGain ~= nil and tonumber(dripGain) > 0 and tonumber(dripGain) < 3,
		"Fast Drip only speeds up droppers, so it adds a little less: " .. dripRow.Effect.Text
	)
	expect(
		dripRow.Tag.Text == "⭐ Best value"
			and dripRow.Tag.AutoLocalize == true
			and cashRow.Tag.Text == ""
			and row("GooBoost").Tag.Text == "",
		"the row that adds most income for its Goo is marked: Fast Drip, at 4 Goo against 6"
	)
	expect(
		row("HeadStart").Tag.Text == "Comfort"
			and row("KeepDecor").Tag.Text == "Comfort"
			and row("HeadStart").Tag.AutoLocalize == true,
		"Head Start and Slime-proof Decor are marked as comfort"
	)
	expect(
		not string.find(row("HeadStart").Effect.Text, "income", 1, true)
			and not string.find(row("GooBoost").Effect.Text, "income", 1, true),
		"and promise no income"
	)
	local multiplier, income = zoe:GetAttribute("Multiplier"), zoe:GetAttribute("Income")
	Runtime.Click(cashRow.Buy)
	Runtime.Advance(0.5)
	expect(
		level("CashBoost") == 1 and zoe:GetAttribute("Goo") == promised - 6,
		"clicking buys a level of Richer Slime for 6 Goo"
	)
	local toast = findText(gui(zoe).Notifications, "Richer Slime upgraded!")
	expect(
		toast ~= nil and toast.Text == "Richer Slime upgraded!" and not string.find(toast.Text, "%d"),
		"and says so, without a number in it (the toast is translated, and every level would be a new text)"
	)
	expect(
		math.abs(zoe:GetAttribute("Multiplier") - multiplier * 1.03) < 1e-6 and cashRow.Level.Text == "Level 1",
		"all cash is multiplied by 1.03, and the row shows the new level"
	)
	expect(
		cashRow.Buy.Text == "🧪 " .. Logic.UpgradeCost("CashBoost", 1)
			and cashRow.Effect.Text == "+3% cash  ➡  +6% cash  (about +2.9% income)",
		"the next level costs more and adds another 3%: " .. cashRow.Buy.Text .. ", " .. cashRow.Effect.Text
	)
	touchButton(zoe, "A_Dropper1")
	Runtime.Advance(1.5)
	expect(math.abs(zoe:GetAttribute("Income") - 1.5 * 1.03) < 1e-6 and income == 0, "her new factory earns 3% more")

	-- Two requests at once (a cheat, or a double tap): one level.
	local first = Runtime.Spawn(function()
		return buyUpgrade:InvokeServer("CashBoost")
	end, Runtime.Clients[zoe])
	local second = Runtime.Spawn(function()
		return buyUpgrade:InvokeServer("CashBoost")
	end, Runtime.Clients[zoe])
	Runtime.Advance(1)
	expect(
		first.Done
			and second.Done
			and first.Results[2] == true
			and second.Results[2] == false
			and second.Results[3] == "Slow down!",
		"two requests at once: the second is refused"
	)
	expect(
		level("CashBoost") == 2 and zoe:GetAttribute("Goo") == promised - 6 - 10,
		"and one level is bought, for its price"
	)

	-- The server publishes what an upgrade changed before it answers, not
	-- at the next income tick: the window never shows the old numbers.
	data.Goo = 200
	local answered, levelThen, multiplierThen, gooThen = Runtime.Await(function()
		local bought = buyUpgrade:InvokeServer("CashBoost")
		return bought, zoe:GetAttribute("Upgrade_CashBoost"), zoe:GetAttribute("Multiplier"), zoe:GetAttribute("Goo")
	end, 5, Runtime.Clients[zoe])
	expect(
		answered == true
			and levelThen == 3
			and math.abs(multiplierThen - 1.5 * 1.09) < 1e-6
			and gooThen == 200 - Logic.UpgradeCost("CashBoost", 2),
		"when the server answers, her level, multiplier and Goo are already the new ones"
	)
	data.Upgrades.CashBoost = 2 -- (back to two levels for the rest)

	-- More Goo than a rebirth gives yet, to try the other upgrades.
	data.Goo = 200
	setCash(data.Cash)
	Runtime.Click(row("DropperSpeed").Buy)
	Runtime.Advance(0.5)
	expect(
		level("DropperSpeed") == 1 and math.abs(zoe:GetAttribute("DropperSpeed") - 1.03) < 1e-6,
		"Fast Drip makes her droppers 3% faster"
	)
	expect(
		math.abs(zoe:GetAttribute("Income") - 1.5 * 1.06 * 1.03) < 1e-6,
		"and her income follows (" .. tostring(zoe:GetAttribute("Income")) .. ")"
	)
	for _ = 1, 2 do
		Runtime.Click(row("HeadStart").Buy)
		Runtime.Advance(0.5)
	end
	Runtime.Click(row("GooBoost").Buy)
	Runtime.Advance(0.5)
	for _ = 1, 5 do
		Runtime.Click(row("KeepDecor").Buy)
		Runtime.Advance(0.5)
	end
	local keepTop = Config.Lab.Upgrades.KeepDecor.MaxLevel
	expect(level("HeadStart") == 2 and level("GooBoost") == 1, "Head Start and Goo Culture are bought")
	expect(
		level("KeepDecor") == keepTop and row("KeepDecor").Buy.Text == "MAX",
		"an upgrade stops at its top level, and its button says MAX"
	)
	local spent = 4 + 4 + 6 + 10 + 8 + 16 + 32
	expect(
		zoe:GetAttribute("Goo") == 200 - spent,
		"each level took its price in Goo (" .. tostring(zoe:GetAttribute("Goo")) .. " left)"
	)
	data.Upgrades.KeepDecor = 1 -- (one level, to see what it keeps and what it doesn't)
	data.Goo = 3
	setCash(data.Cash)
	expect(not labButton.Badge.Visible, "the Lab button's badge goes when she can afford nothing more")
	Runtime.Click(row("CashBoost").Buy)
	Runtime.Advance(0.5)
	expect(
		level("CashBoost") == 2 and toastShown(zoe, "Not enough Goo"),
		"a level she can't afford is refused, with the reason"
	)

	-- The second rebirth keeps her upgrades and four decorations, and starts
	-- her off with cash.
	setCash(4_000)
	for _, id in { "A_Dropper2", "Floor", "Fence", "Lamps", "LeftWall", "RightWall" } do
		touchButton(zoe, id)
	end
	local price = Logic.RebirthPrice(1)
	setCash(price)
	local headStart = math.floor(price * Config.Lab.Upgrades.HeadStart.Step * 2)
	expect(
		zoe:GetAttribute("HeadStartCash") == headStart and headStart > 0,
		"(Head Start will give $" .. headStart .. ")"
	)
	Runtime.Click(menuButton(zoe, "Lab"))
	Runtime.Advance(0.5)
	expect(
		string.find(row("HeadStart").Effect.Text, "Rebirths start with $" .. headStart, 1, true)
			and row("HeadStart").Effect.AutoLocalize == false,
		"the Lab shows it: " .. row("HeadStart").Effect.Text
	)
	promised = zoe:GetAttribute("RebirthGoo")
	expect(
		promised == math.floor(Config.Lab.GooBase * Config.Lab.GooGrowth * 1.1 + 1e-6),
		"Goo Culture adds 10% to the next rebirth's Goo (" .. promised .. ")"
	)
	wallets += data.Cash
	rebirthThroughTheWindow()
	expect(zoe:GetAttribute("Rebirths") == 2, "she rebirths again")
	expect(cash(zoe) == headStart, "and starts with her Head Start cash ($" .. tostring(cash(zoe)) .. ")")
	expect(zoe:GetAttribute("Goo") == 3 + promised, "her Goo is kept and the new Goo added")
	expect(
		level("CashBoost") == 2
			and level("DropperSpeed") == 1
			and level("HeadStart") == 2
			and level("GooBoost") == 1
			and level("KeepDecor") == 1,
		"her upgrades are kept"
	)
	expect(
		hasItem(zoe, "Floor") and hasItem(zoe, "Fence") and hasItem(zoe, "Lamps") and hasItem(zoe, "LeftWall"),
		"Slime-proof Decor keeps her four cheapest decorations"
	)
	expect(
		not hasItem(zoe, "RightWall") and not hasItem(zoe, "A_Dropper1") and #plotOf(zoe).Items:GetChildren() == 5,
		"and nothing else: no fifth decoration, no machines"
	)
	expect(
		button(zoe, "Floor") == nil and button(zoe, "RightWall") ~= nil and button(zoe, "A_Dropper1") ~= nil,
		"kept decorations have no button; the next one and the first dropper do"
	)
	touchButton(zoe, "A_Dropper1")
	touchButton(zoe, "A_Dropper2")
	expect(
		hasItem(zoe, "A_Dropper2") and cash(zoe) == headStart - 15,
		"the Head Start cash buys her next machine straight away"
	)

	-- Everything is saved, and reported: the cash flows add up, with the Head
	-- Start as cash coming in. Goo is not cash and is not reported as cash.
	local left = cash(zoe)
	Runtime.RemovePlayer(zoe)
	Runtime.Advance(2)
	local saved = savedData(7001)
	expect(saved and saved.Data.Goo == 3 + promised, "her Goo is saved")
	expect(
		saved
			and saved.Data.Upgrades.CashBoost == 2
			and saved.Data.Upgrades.HeadStart == 2
			and saved.Data.Upgrades.KeepDecor == 1,
		"her upgrades are saved"
	)
	local flows, earned, paid = cashFlowsOf(zoe)
	expect(
		math.abs(earned + injected - paid - left) < 1,
		string.format(
			"every dollar in and out is reported: %d in + %d given by the test - %d out = %d left (%d)",
			earned,
			injected,
			paid,
			earned + injected - paid,
			left
		)
	)
	expect(flows["+Gameplay/HeadStart"] == headStart, "the Head Start cash is reported as cash coming in")
	expect(
		math.abs((flows["-Rebirth/Rebirth"] or 0) - wallets) < 1,
		string.format(
			"rebirths are reported taking all the cash, the cash to spare too (%d of %d)",
			flows["-Rebirth/Rebirth"] or 0,
			wallets
		)
	)
	local upgrades = table.concat(customEventsOf(zoe, "LabUpgrade"), ", ")
	expect(
		upgrades
			== "CashBoost = 1, CashBoost = 2, CashBoost = 3, DropperSpeed = 1, HeadStart = 1, HeadStart = 2, GooBoost = 1, KeepDecor = 1, KeepDecor = 2, KeepDecor = 3",
		"each upgrade bought is reported with its new level: " .. upgrades
	)

	-- She comes back: her Lab is as she left it.
	local again = Runtime.AddPlayer({ Name = "Zoe", UserId = 7001, Client = true })
	Runtime.Advance(8)
	expect(again:GetAttribute("Goo") == 3 + promised, "her Goo loads again on rejoin")
	expect(
		again:GetAttribute("Upgrade_CashBoost") == 2
			and again:GetAttribute("Upgrade_KeepDecor") == 1
			and again:GetAttribute("DropperSpeed") == 1.03,
		"and so do her upgrades"
	)
	expect(
		math.abs(again:GetAttribute("Multiplier") - 2 * 1.06) < 1e-6,
		"her cash multiplier counts her rebirths and Richer Slime"
	)
	local againButton = menuButton(again, "Lab")
	expect(againButton and againButton.Visible, "the Lab button is there from the start")
	expect(hasItem(again, "Floor") and hasItem(again, "A_Dropper2"), "her factory is rebuilt")

	-- The "+$" popups over a generator show what it really makes, with the
	-- Turbo Droppers pass too (which the "Multiplier" attribute leaves out).
	local Catalog = Runtime.Require(game.ReplicatedStorage.Shared.Catalog)
	local Format = Runtime.Require(game.ReplicatedStorage.Shared.Format)
	local PlotService = Runtime.Require(services.PlotService)
	local function popups(): { string }
		local texts = {}
		for _, d in game.Workspace.Terrain:GetDescendants() do
			if d:IsA("TextLabel") and string.sub(d.Text, 1, 2) == "+$" then
				table.insert(texts, d.Text)
			end
		end
		return texts
	end
	local againData = DataService.Get(again)

	-- From the 5th rebirth on machines cost more than in the catalog: the
	-- button says the price, and the server takes it.
	againData.Rebirths = 5
	againData.Owned = { A_Dropper1 = true }
	againData.Cash = 15
	PlotService.Rebuild(again, againData)
	TycoonService.Refresh(again)
	Runtime.Advance(0.5)
	local dearer = Logic.ItemPrice(5, Catalog.Get("A_Dropper2"))
	local dropperButton = button(again, "A_Dropper2")
	local priceLabel = dropperButton and dropperButton:FindFirstChild("Price", true)
	expect(
		dearer == 25 and dropperButton:GetAttribute("Price") == dearer and priceLabel.Text == "$25",
		"at Rebirth 5 the $15 dropper's button says $25: " .. tostring(priceLabel and priceLabel.Text)
	)
	local shopBefore = cashFlowsOf(again)["-Shop/A_Dropper2"] or 0
	touchButton(again, "A_Dropper2")
	expect(not hasItem(again, "A_Dropper2") and cash(again) == 15, "its catalog price doesn't buy it")
	againData.Cash = 28
	TycoonService.Refresh(again)
	touchButton(again, "A_Dropper2")
	expect(hasItem(again, "A_Dropper2") and cash(again) == 3, "$25 does, and $25 is taken")
	Runtime.Click(menuButton(again, "Rebirth"))
	Runtime.Advance(0.5)
	expect(
		findText(panel(again, "Rebirth"), "Machines cost more too", "TextLabel") ~= nil,
		"the rebirth window says that machines will cost more"
	)
	Runtime.Click(menuButton(again, "Rebirth"))
	Runtime.Advance(0.3)

	againData.Owned = { SlimePump = true }
	PlotService.Rebuild(again, againData)
	local pump = Catalog.Get("SlimePump").Income
	for _, turbo in { false, true } do
		TycoonService.SetPass(again, "TurboDroppers", turbo)
		TycoonService.Refresh(again)
		Runtime.Advance(1.2) -- (the popups before the change fade)
		local shown = {}
		for _ = 1, 30 do
			Runtime.Advance(0.1)
			for _, text in popups() do
				shown[text] = true
			end
		end
		local real = again:GetAttribute("Income") * 2
		local list = {}
		for text in shown do
			table.insert(list, text)
		end
		expect(
			#list == 1 and list[1] == "+" .. Format.Money(real),
			string.format(
				"%s Turbo Droppers the pump's popup shows what it makes in 2 s, %s: %s",
				if turbo then "with" else "without",
				Format.Money(real),
				table.concat(list, " ")
			)
		)
		expect(
			math.abs(
				again:GetAttribute("GeneratorMultiplier")
					- again:GetAttribute("Multiplier") * (if turbo then 1.5 else 1)
			)
					< 1e-6
				and math.abs(real - pump * again:GetAttribute("GeneratorMultiplier") * 2) < 1e-6,
			"and the server publishes the generators' multiplier"
				.. (if turbo then ", 1.5x the cash multiplier" else "")
		)
	end
	-- (Cash flows are reported in batches: the last one goes as she leaves.)
	Runtime.RemovePlayer(again)
	Runtime.Advance(2)
	local shopAfter = cashFlowsOf(again)["-Shop/A_Dropper2"] or 0
	expect(
		shopAfter - shopBefore == 25,
		"the dearer dropper is reported at the price she paid ($" .. tostring(shopAfter - shopBefore) .. ")"
	)
	-- A rebirth takes all the cash: it reports none left, and the Head Start
	-- cash that follows it is reported after it, as cash that came in.
	local rebirthSinks, rebirthLeft, headStart = 0, 0, 0
	for _, e in analyticsFor(again, "LogEconomyEvent") do
		local flowType, amount, balance, transaction, sku = e.Args[1], e.Args[3], e.Args[4], e.Args[5], e.Args[6]
		if transaction == "Rebirth" then
			rebirthSinks += 1
			rebirthLeft += balance
		elseif sku == "HeadStart" and flowType == "Source" then
			headStart += amount
		end
	end
	expect(headStart > 0, "(Zoe's Head Start cash is reported: $" .. headStart .. ")")
	expect(
		rebirthSinks > 0 and rebirthLeft == 0,
		string.format(
			"analytics: a rebirth reports no cash left after it, Head Start or not (%d left over %d reports)",
			rebirthLeft,
			rebirthSinks
		)
	)
	noUnexpectedWarnings("lab")
	report("lab")
end)

scenario("monetization", function()
	start({ TestIds = true, GroupId = 4242 })
	Runtime.OwnedPasses[2001] = { [TEST_IDS.DoubleCash] = true }
	Runtime.Groups[2001] = { [4242] = 1 }
	local alice = Runtime.AddPlayer({ Name = "Alice", UserId = 2001, Client = true, Premium = true })
	Runtime.Advance(8)
	expect(alice:GetAttribute("Pass_DoubleCash") == true, "owned game pass is detected on join")
	expect(math.abs((alice:GetAttribute("BonusPercent") or 0) - 0.2) < 1e-6, "group + premium bonus = 20%")
	expect(math.abs((alice:GetAttribute("Multiplier") or 0) - 2.4) < 1e-6, "multiplier = 2 x 1.2 = 2.4")

	-- Buying a pass in game.
	Runtime.Click(menuButton(alice, "Shop"))
	Runtime.Advance(1)
	local shop = panel(alice, "Shop")
	local autoCard = shop:FindFirstChild("AutoCollect", true)
	expect(autoCard ~= nil, "shop has an Auto Collect card")
	local priceButton = autoCard and findText(autoCard, "R%$", "TextButton")
	expect(priceButton ~= nil, "pass card shows a Robux price")
	if priceButton then
		Runtime.Click(priceButton)
	end
	Runtime.Advance(0.5)
	local prompt = Runtime.Prompts[#Runtime.Prompts]
	expect(
		prompt and prompt.Kind == "GamePass" and prompt.Id == TEST_IDS.AutoCollect,
		"clicking the card prompts the pass purchase"
	)
	Runtime.OwnedPasses[2001][TEST_IDS.AutoCollect] = true
	local market = Runtime.Game():GetService("MarketplaceService")
	Runtime.GetEvent(market, "PromptGamePassPurchaseFinished"):Fire(alice, TEST_IDS.AutoCollect, true)
	Runtime.Advance(2)
	expect(alice:GetAttribute("Pass_AutoCollect") == true, "bought pass is granted immediately")
	expect(findText(autoCard, "OWNED", "TextButton") ~= nil, "shop card shows OWNED")
	touchButton(alice, "A_Dropper1")
	Runtime.Advance(10)
	expect(cash(alice) > 0 and plotOf(alice):GetAttribute("Bank") == 0, "auto collect puts income straight into cash")

	-- Developer products.
	local processReceipt = market.ProcessReceipt
	expect(type(processReceipt) == "function", "ProcessReceipt is set")
	local function receipt(productId: number, purchaseId: string, userId: number?)
		return Runtime.Await(function()
			return processReceipt({
				PlayerId = userId or 2001,
				ProductId = productId,
				PurchaseId = purchaseId,
				CurrencySpent = 25,
				CurrencyType = Enum.CurrencyType.Robux,
				PlaceIdWherePurchased = 0,
			})
		end, 30)
	end
	local before = cash(alice)
	local decision = receipt(TEST_IDS.CashSmall, "purchase-1")
	Runtime.Advance(0.5)
	expect(decision == Enum.ProductPurchaseDecision.PurchaseGranted, "cash pack purchase is granted")
	expect(cash(alice) >= before + 1000, "cash pack pays at least its minimum")
	local saved = savedData(2001)
	expect(saved and table.find(saved.Data.Receipts, "purchase-1"), "receipt is saved before granting")
	expect(saved and saved.Data.Stats.RobuxSpent == 25, "Robux spent is tracked")
	before = cash(alice)
	decision = receipt(TEST_IDS.CashSmall, "purchase-1")
	Runtime.Advance(0.5)
	expect(decision == Enum.ProductPurchaseDecision.PurchaseGranted, "a repeated receipt is acknowledged")
	expect(cash(alice) < before + 1000, "a repeated receipt does not pay twice")
	decision = receipt(TEST_IDS.CashSmall, "purchase-2", 999999)
	expect(decision == Enum.ProductPurchaseDecision.NotProcessedYet, "receipts for absent players wait")
	decision = receipt(TEST_IDS.Boost30, "purchase-3")
	Runtime.Advance(1)
	expect((alice:GetAttribute("BoostSeconds") or 0) > 1700, "boost product adds 30 minutes of 2x")
	Runtime.DataStores.FailNext = 10
	decision = receipt(TEST_IDS.CashSmall, "purchase-4")
	Runtime.DataStores.FailNext = 0
	expect(decision == Enum.ProductPurchaseDecision.NotProcessedYet, "if the save fails the purchase is retried later")
	decision = receipt(TEST_IDS.CashSmall, "purchase-4")
	expect(decision == Enum.ProductPurchaseDecision.PurchaseGranted, "the retried purchase is granted")

	-- A purchase made while the buyer's save is still locked by their previous
	-- server. Roblox calls ProcessReceipt again only on the next purchase or
	-- rejoin, so this one call has to wait for the save rather than give up.
	local store = Runtime.DataStores.Stores[SAVE_STORE]
	store["Player_2004"] = {
		Data = { Cash = 5, Owned = { A_Dropper1 = true } },
		Lock = { JobId = "another-server", Time = Runtime.Epoch + Runtime.Now() },
	}
	local dave = Runtime.AddPlayer({ Name = "Dave", UserId = 2004 })
	Runtime.Advance(1)
	local started = Runtime.Now()
	decision = Runtime.Await(function()
		return processReceipt({
			PlayerId = 2004,
			ProductId = TEST_IDS.CashSmall,
			PurchaseId = "purchase-while-locked",
			CurrencySpent = 25,
			CurrencyType = Enum.CurrencyType.Robux,
			PlaceIdWherePurchased = 0,
		})
	end, 180)
	expect(
		Runtime.Now() - started > 20,
		"the receipt waited for the locked save (" .. math.floor(Runtime.Now() - started) .. "s)"
	)
	expect(
		decision == Enum.ProductPurchaseDecision.PurchaseGranted,
		"a purchase made while the save is locked is granted once it loads"
	)
	expect((dave:GetAttribute("Cash") or 0) >= 1000, "and its cash is paid")
	local daveSave = savedData(2004)
	expect(
		daveSave and daveSave.Data.Receipts and table.find(daveSave.Data.Receipts, "purchase-while-locked"),
		"and its receipt is saved"
	)

	-- Game pass checks when Roblox's web services are having trouble. Roblox
	-- batches checks made at the same time, so trouble fails all of them.
	local Config = Runtime.Require(Runtime.Game().ReplicatedStorage.Shared.Config)
	local Format = Runtime.Require(Runtime.Game().ReplicatedStorage.Shared.Format)
	local DataService = Runtime.Require(Runtime.Game().ServerScriptService.Server.Services.DataService)
	local function buyPack(userId: number, purchaseId: string): any
		return Runtime.Spawn(function()
			return processReceipt({
				PlayerId = userId,
				ProductId = TEST_IDS.CashSmall,
				PurchaseId = purchaseId,
				CurrencySpent = 25,
				CurrencyType = Enum.CurrencyType.Robux,
				PlaceIdWherePurchased = 0,
			})
		end)
	end
	local function granted(handle: any): boolean
		return handle.Done
			and handle.Results[1] == true
			and handle.Results[2] == Enum.ProductPurchaseDecision.PurchaseGranted
	end
	local remotes = Runtime.Game().ReplicatedStorage.Remotes
	local dailyMinutes = Config.Daily.Rewards[1].IncomeMinutes
	local function claimDaily(player: any): boolean
		return Runtime.Await(function()
			return remotes.ClaimDaily.OnServerInvoke(player)
		end, 5)
	end

	-- A short hiccup: the first tries fail, the retries get through. A daily
	-- reward claimed meanwhile is topped up for the pass Roblox then confirms.
	Runtime.OwnedPasses[2002] = { [TEST_IDS.TurboDroppers] = true }
	store["Player_2002"] = { Data = { Cash = 0, Owned = { A_Dropper1 = true } } }
	Runtime.PassOutageUntil = Runtime.Now() + 2
	local bob = Runtime.AddPlayer({ Name = "Bob", UserId = 2002 })
	Runtime.AdvanceUntil(function()
		return bob:GetAttribute("DataLoaded") == true
	end, 3)
	local bobClaimed = claimDaily(bob)
	local bobDaily = cash(bob)
	Runtime.Advance(6)
	expect(bob:GetAttribute("Pass_TurboDroppers") == true, "a pass check that fails at first is retried")
	expect(bob:GetAttribute("Pass_DoubleCash") ~= true, "retries don't grant passes the player doesn't own")
	expect(notified(bob, "Roblox is slow") == 0, "a short hiccup doesn't bother the player")
	expect(warningsWith("Could not check pass") == 0, "and nothing is logged as failed")
	local bobTopUp = math.floor((bob:GetAttribute("Income") or 0) * dailyMinutes * 60) - bobDaily
	expect(
		bobClaimed == true
			and bobTopUp > 0
			and cash(bob) == bobDaily + bobTopUp
			and notified(bob, "+" .. Format.Money(bobTopUp) .. " for your daily reward") == 1,
		string.format(
			"a daily reward claimed before Roblox answered is topped up once it does (%d + %d)",
			bobDaily,
			bobTopUp
		)
	)

	-- A longer outage. Carol owns 2x Cash and Night Shift and was last here 3
	-- hours ago. Rewards wait a moment for Roblox, then pay with the passes it
	-- has confirmed (none), and are topped up once it answers.
	local AWAY = 3 * 3600
	Runtime.OwnedPasses[2003] = { [TEST_IDS.NightShift] = true, [TEST_IDS.DoubleCash] = true }
	store["Player_2003"] = {
		Data = { Cash = 100, Owned = SMALL_FACTORY, LastSeen = Runtime.Epoch + math.floor(Runtime.Now()) - AWAY },
	}
	Runtime.PassOutageUntil = math.huge
	local carolJoined = Runtime.Now()
	local carol = Runtime.AddPlayer({ Name = "Carol", UserId = 2003 })
	Runtime.Advance(2)
	expect(carol:GetAttribute("DataLoaded") == true, "(Carol's save has loaded)")
	local cashBefore = cash(carol)
	-- Roblox can deliver the same purchase again while the first delivery waits.
	local pack = buyPack(2003, "purchase-during-outage")
	Runtime.Advance(1)
	local packAgain = buyPack(2003, "purchase-during-outage")
	Runtime.Advance(5)
	expect(
		not pack.Done and not packAgain.Done and cash(carol) == cashBefore,
		"a cash pack bought while Roblox is quiet waits a moment for the passes"
	)
	expect(#remotesTo(carol, "OfflineEarnings") == 0, "and so do offline earnings")
	Runtime.AdvanceUntil(function()
		return pack.Done and packAgain.Done
	end, 60)
	local waited = Runtime.Now() - carolJoined
	expect(pack.Done and packAgain.Done and waited <= 32, string.format("but not for long (%ds)", waited))
	expect(granted(pack) and granted(packAgain), "both deliveries are acknowledged")
	expect(notified(carol, "will arrive in a few seconds") == 1, "and the buyer was told once that it was on its way")
	expect(notified(carol, "Roblox is slow") == 1, "the player is told passes they own may take a moment")
	local baseIncome = carol:GetAttribute("Income") or 0
	local packMinutes = Config.Products.CashSmall.IncomeMinutes
	local Logic = Runtime.Require(Runtime.Game().ReplicatedStorage.Shared.Logic)
	local smallPack = Config.Products.CashSmall
	local packBase = Logic.CashPackAmount(smallPack, baseIncome, 0)
	expect(
		baseIncome > 0 and cash(carol) - cashBefore == packBase,
		string.format(
			"the pack is paid once, at the income confirmed so far (paid %d at %.2f/s)",
			cash(carol) - cashBefore,
			baseIncome
		)
	)
	Runtime.Advance(1)
	local offline = remotesTo(carol, "OfflineEarnings")
	local freeSeconds = Config.Offline.FreeMaxHours * 3600
	local offlineBase = math.floor(baseIncome * freeSeconds * Config.Offline.FreeRate)
	local amount, seconds = 0, 0
	if offline[1] then
		amount, seconds = offline[1].Args[1], offline[1].Args[2]
	end
	expect(
		#offline == 1 and seconds == freeSeconds and amount == offlineBase,
		string.format(
			"offline earnings are paid without the passes Roblox hasn't confirmed (%d for %ds)",
			amount,
			seconds
		)
	)
	local claimed = claimDaily(carol)
	local dailyBase = math.floor(baseIncome * dailyMinutes * 60)
	expect(
		claimed == true and cash(carol) - cashBefore == packBase + dailyBase,
		"a daily reward claimed meanwhile is paid at that income too"
	)

	-- Roblox answers again: the passes turn on and every reward is topped up.
	Runtime.PassOutageUntil = 0
	local carolData = DataService.Get(carol)
	local biggestBankJump = 0
	local deadline = Runtime.Now() + 120
	local settled = false
	while Runtime.Now() < deadline do
		local bankBefore = carolData.Bank
		Runtime.Advance(0.1)
		biggestBankJump = math.max(biggestBankJump, carolData.Bank - bankBefore)
		if settled then
			break
		end
		settled = notified(carol, "now that your passes are on") >= 3
	end
	expect(
		carol:GetAttribute("Pass_NightShift") == true and carol:GetAttribute("Pass_DoubleCash") == true,
		"her passes turn on once Roblox answers"
	)
	expect(notified(carol, "pass is on") == 2, "and she is told about each")
	local income = carol:GetAttribute("Income") or 0
	expect(
		income == 2 * baseIncome
			and cash(carol) - cashBefore
				== Logic.CashPackAmount(smallPack, income, 0) + math.floor(income * dailyMinutes * 60),
		string.format("the pack and the daily reward are topped up to the 2x Cash rate (%d)", cash(carol) - cashBefore)
	)
	local away = DataService.GetLoadedAt(carol) - DataService.GetLastSeenAtLoad(carol)
	local offlineTopUp = math.floor(income * away * Config.Offline.NightShiftRate) - offlineBase
	expect(away >= AWAY and away <= AWAY + 2, "(she was away " .. away .. "s)")
	expect(
		-- (an income tick can land in the same tenth of a second)
		biggestBankJump >= offlineTopUp and biggestBankJump <= offlineTopUp + math.ceil(income) + 2,
		string.format(
			"offline earnings are topped up to the whole time away at the Night Shift and 2x Cash rate (+%d, expected %d)",
			biggestBankJump,
			offlineTopUp
		)
	)
	expect(
		notified(carol, "+" .. Format.Money(offlineTopUp) .. " for your offline earnings") == 1,
		"and she is told how much"
	)
	expect(
		notified(carol, "for your " .. Config.Products.CashSmall.Name) == 1
			and notified(carol, "for your daily reward") == 1,
		"each top-up is announced once"
	)

	-- Leaving while Roblox is quiet loses nothing: a purchase still waiting is
	-- left for Roblox to deliver again, and offline earnings go into the save
	-- written as the player leaves, with a note of what passes Roblox has
	-- not answered about would add (see the top_ups_kept scenario).
	Runtime.PassOutageUntil = math.huge
	local now = Runtime.Epoch + math.floor(Runtime.Now())
	store["Player_2005"] = { Data = { Cash = 0, Owned = { A_Dropper1 = true }, LastSeen = now - 10 * 3600 } }
	local erin = Runtime.AddPlayer({ Name = "Erin", UserId = 2005 })
	Runtime.OwnedPasses[2006] = { [TEST_IDS.TurboDroppers] = true }
	store["Player_2006"] = { Data = { Cash = 0, Owned = { A_Dropper1 = true } } }
	local frank = Runtime.AddPlayer({ Name = "Frank", UserId = 2006 })
	-- Kate can afford a rebirth, and does one while her cash pack waits.
	store["Player_2011"] = {
		Data = { Cash = Logic.RebirthPrice(2), Rebirths = 2, Owned = { A_Dropper1 = true }, LastSeen = now - 3600 },
	}
	local kate = Runtime.AddPlayer({ Name = "Kate", UserId = 2011 })
	Runtime.Advance(2)
	local erinPack = buyPack(2005, "purchase-erin")
	local kateIncome = kate:GetAttribute("Income") or 0
	local katePack = buyPack(2011, "purchase-kate")
	Runtime.Advance(0.5)
	local kateData = DataService.Get(kate)
	local kateEarned = kateData.TotalEarned
	local kateAway = DataService.GetLoadedAt(kate) - DataService.GetLastSeenAtLoad(kate)
	local kateOwed = Logic.OfflineEarnings(1, 1 + kateAway, kateIncome, false, 2)
	local reborn = Runtime.Await(function()
		return remotes.RequestRebirth.OnServerInvoke(kate)
	end, 5)
	expect(reborn == true and (kate:GetAttribute("Income") or 0) < kateIncome, "(Kate rebirths while her pack waits)")
	-- Her offline earnings were still waiting for Roblox too. They belong to
	-- the factory she just gave up: they count as earned, and the rebirth
	-- empties the plot they went onto, as it would have had they been paid on time.
	expect(
		kateOwed >= 1 and kateData.TotalEarned - kateEarned >= kateOwed and kateData.Bank < kateOwed,
		string.format(
			"offline earnings still waiting are settled by a rebirth, not paid into the new factory (owed %d, earned +%d, bank %d)",
			kateOwed,
			kateData.TotalEarned - kateEarned,
			kateData.Bank
		)
	)
	-- (and builds her free dropper again: not a new player's first steps)
	touchButton(kate, "A_Dropper1")
	Runtime.Advance(4.8)
	expect(
		not erinPack.Done and #remotesTo(erin, "OfflineEarnings") == 0,
		"(Erin's purchase and offline earnings are waiting)"
	)
	local erinLeft = Runtime.Now()
	Runtime.RemovePlayer(erin)
	Runtime.AdvanceUntil(function()
		return erinPack.Done
	end, 10)
	expect(
		erinPack.Done and erinPack.Results[2] == Enum.ProductPurchaseDecision.NotProcessedYet,
		"a purchase still waiting when the buyer leaves is left for Roblox to deliver again"
	)
	Runtime.Advance(3)
	local erinSave = savedData(2005)
	local erinData = erinSave and erinSave.Data or {}
	expect(
		erinSave and erinSave.Lock == nil and not table.find(erinData.Receipts or {}, "purchase-erin"),
		"and none of it is saved"
	)
	local erinBank = erinData.Bank or 0
	local erinOffline = Logic.OfflineEarnings(1, 1 + 10 * 3600, 1, false, 0)
	local erinOwed = erinData.PendingTopUps or {}
	expect(
		erinBank >= erinOffline and erinBank <= erinOffline + 12,
		"her offline earnings are in the save written as she left (" .. erinBank .. ")"
	)
	expect(
		#erinOwed == 1
			and erinOwed[1].ToBank == true
			and erinOwed[1].Paid == erinOffline
			and erinOwed[1].Label == "your offline earnings",
		"with a note of what they would be worth with passes Roblox has not answered about"
	)
	local erinSeen = (erinData.LastSeen or 0) - Runtime.Epoch
	expect(math.abs(erinSeen - erinLeft) <= 2, "and so is when she left")

	-- Frank owns Turbo Droppers. While Roblox is quiet he claims a daily
	-- reward, then buys 2x Cash. The pass he bought is announced only once,
	-- the background check keeps going for as long as the outage lasts, and
	-- the reward is topped up for Turbo Droppers (owned all along) but not for
	-- 2x Cash (bought after it).
	local frankClaimed = claimDaily(frank)
	local frankDaily = cash(frank)
	Runtime.OwnedPasses[2006][TEST_IDS.DoubleCash] = true
	Runtime.GetEvent(market, "PromptGamePassPurchaseFinished"):Fire(frank, TEST_IDS.DoubleCash, true)
	Runtime.Advance(10)
	expect(frank:GetAttribute("Pass_DoubleCash") == true, "a pass bought during the outage turns on")

	Runtime.AdvanceUntil(function()
		return katePack.Done
	end, 30)
	-- (She had 2 rebirths when she bought it; after the third the same pack
	-- would be worth more.)
	local kateWorth = Logic.CashPackAmount(smallPack, kateIncome, 2)
	expect(
		granted(katePack)
			and kateWorth < Logic.CashPackAmount(smallPack, kate:GetAttribute("Income") or 0, 3)
			and cash(kate) == kateWorth,
		string.format(
			"a cash pack is worth the factory as it was when bought, even after a rebirth while it waited (%d)",
			cash(kate)
		)
	)
	Runtime.Advance(1)
	expect(
		#remotesTo(kate, "OfflineEarnings") == 0 and kateData.Bank < kateOwed,
		string.format("and they are not paid again once Roblox answers (bank %d)", kateData.Bank)
	)
	local kateBuilt = hasItem(kate, "A_Dropper1")
	Runtime.RemovePlayer(kate)

	Runtime.Advance(11 * 60, 0.5)
	expect(frank:GetAttribute("Pass_TurboDroppers") ~= true, "(no answer from Roblox for 11 minutes)")
	local kateFlows = cashFlowsOf(kate)
	expect(
		kateFlows["-Rebirth/Rebirth"] == Logic.RebirthPrice(2)
			and kateFlows["+IAP/CashSmall"] == kateWorth
			and table.concat(customEventsOf(kate, "Rebirth"), ", ") == "Rebirth 3 = 0"
			and kateBuilt
			and funnelOf(kate) == "",
		"analytics: a rebirth reports the cash it took, a cash pack what it paid, and a player with rebirths building a dropper isn't a new player"
	)
	Runtime.PassOutageUntil = 0
	Runtime.Advance(70)
	expect(frank:GetAttribute("Pass_TurboDroppers") == true, "passes still turn on after a long outage")
	expect(
		notified(frank, "2x Cash") == 1,
		"the pass bought during the outage is announced once, not again by the background check"
	)
	local turboOnly = (frank:GetAttribute("Income") or 0) / 2 -- without the 2x Cash bought later
	local frankTopUp = math.floor(turboOnly * dailyMinutes * 60) - frankDaily
	expect(
		frankClaimed == true
			and frankTopUp > 0
			and cash(frank) == frankDaily + frankTopUp
			and notified(frank, "for your daily reward") == 1
			and notified(frank, "+" .. Format.Money(frankTopUp) .. " for your daily reward") == 1,
		string.format(
			"the daily reward is topped up for the pass he owned, not the one he bought later (%d + %d)",
			frankDaily,
			frankTopUp
		)
	)

	-- Wrong pass Ids in Config: Roblox says one pass does not exist and can't
	-- check another while it answers about the rest. That is reported in the
	-- Output (once per server), the player isn't told Roblox is slow, and
	-- nothing waits long.
	Runtime.PassErrors[TEST_IDS.DoubleCash] = "The specified game pass does not exist!"
	Runtime.PassErrors[TEST_IDS.TurboDroppers] = "HTTP 400 (Bad Request)"
	Runtime.OwnedPasses[2008] = { [TEST_IDS.VIP] = true }
	store["Player_2008"] = {
		Data = { Cash = 0, Owned = { A_Dropper1 = true }, LastSeen = Runtime.Epoch + math.floor(Runtime.Now()) - 3600 },
	}
	local hankJoined = Runtime.Now()
	local hank = Runtime.AddPlayer({ Name = "Hank", UserId = 2008 })
	Runtime.Advance(2)
	local hankPack = buyPack(2008, "purchase-hank")
	Runtime.AdvanceUntil(function()
		return hankPack.Done
	end, 60)
	expect(
		granted(hankPack) and Runtime.Now() - hankJoined <= 25,
		"a purchase doesn't wait long for a pass with a wrong Id"
	)
	Runtime.Advance(2)
	expect(hank:GetAttribute("Pass_VIP") == true, "the other passes are checked as usual")
	expect(#remotesTo(hank, "OfflineEarnings") == 1, "offline earnings are paid")
	expect(notified(hank, "Roblox is slow") == 0, "the player isn't told Roblox is slow")
	expect(
		warningsWith("Game pass DoubleCash (id 101) does not exist") == 1,
		"a pass Roblox says does not exist is reported"
	)
	expect(
		warningsWith("Game pass TurboDroppers (id 103) could not be checked while the others could") == 1,
		"and so is one that fails while the others work"
	)
	-- Leaving before Roblox has answered about every pass: the offline earnings
	-- go into the save written as the player leaves, with the passes confirmed
	-- so far, whatever order Roblox runs its leave handlers in.
	Runtime.OwnedPasses[2010] = { [TEST_IDS.VIP] = true }
	store["Player_2010"] = {
		Data = { Cash = 0, Owned = { A_Dropper1 = true }, LastSeen = Runtime.Epoch + math.floor(Runtime.Now()) - 3600 },
	}
	local jill = Runtime.AddPlayer({ Name = "Jill", UserId = 2010 })
	Runtime.Advance(8)
	expect(
		jill:GetAttribute("Pass_VIP") == true and #remotesTo(jill, "OfflineEarnings") == 0,
		"(Jill's VIP is on; her offline earnings wait for the other passes)"
	)
	Runtime.RemovePlayer(jill)
	Runtime.Advance(3)
	local jillSave = savedData(2010)
	local jillBank = jillSave and jillSave.Data.Bank or 0
	local vipOffline = math.floor(Config.Economy.VipMultiplier * 3600 * Config.Offline.FreeRate)
	expect(
		jillBank >= vipOffline and jillBank <= vipOffline + 15,
		string.format(
			"a player who leaves first gets offline earnings with the passes confirmed so far (%d, expected about %d)",
			jillBank,
			vipOffline
		)
	)
	local ivan = Runtime.AddPlayer({ Name = "Ivan", UserId = 2009 })
	Runtime.Advance(25)
	local ivanPack = buyPack(2009, "purchase-ivan")
	Runtime.Advance(0.5)
	expect(granted(ivanPack), "(Ivan's first round of pass checks has finished: his purchase doesn't wait)")
	expect(
		warningsWith("does not exist") == 1 and warningsWith("could not be checked while the others could") == 1,
		"each is reported once per server"
	)
	Runtime.RemovePlayer(ivan)
	Runtime.PassErrors = {}

	-- Gus buys 2x Cash during an outage, and Roblox's background check sees
	-- the new pass before his purchase is confirmed. His daily reward, paid
	-- before he bought it, is not topped up for it, and he is thanked once.
	Runtime.PassOutageUntil = math.huge
	store["Player_2012"] = { Data = { Cash = 0, Owned = { A_Dropper1 = true } } }
	local gus = Runtime.AddPlayer({ Name = "Gus", UserId = 2012 })
	Runtime.Advance(25)
	local gusClaimed = claimDaily(gus)
	local gusDaily = cash(gus)
	local function gusLastCheck(): number
		local last = 0
		for _, call in Runtime.PassCalls do
			if call.UserId == 2012 then
				last = call.Time
			end
		end
		return last
	end
	-- Learn when the background check asks Roblox next (it repeats on a timer).
	local seen = gusLastCheck()
	Runtime.AdvanceUntil(function()
		return gusLastCheck() > seen + 5
	end, 120)
	local first = gusLastCheck()
	Runtime.AdvanceUntil(function()
		return gusLastCheck() > first + 5
	end, 120)
	local second = gusLastCheck()
	Runtime.Advance(second + (second - first) - Runtime.Now() - 1)
	Runtime.OwnedPasses[2012] = { [TEST_IDS.DoubleCash] = true }
	Runtime.GetEvent(market, "PromptGamePassPurchaseFinished"):Fire(gus, TEST_IDS.DoubleCash, true)
	Runtime.Advance(0.5) -- the first try to confirm it fails
	Runtime.PassOutageUntil = 0
	Runtime.Advance(10)
	expect(
		gus:GetAttribute("Pass_DoubleCash") == true and notified(gus, "pass is on") == 1,
		"(the background check turned Gus's pass on first)"
	)
	expect(
		notified(gus, "Thank you! 2x Cash is now active!") == 1,
		"a pass the background check turned on first is still thanked for, once"
	)
	expect(
		gusClaimed == true and gusDaily > 0 and cash(gus) == gusDaily and notified(gus, "for your daily reward") == 0,
		"a reward paid before the pass was bought is not topped up for it"
	)
	-- Roblox can deliver the same purchase event again.
	for _ = 1, 2 do
		Runtime.GetEvent(market, "PromptGamePassPurchaseFinished"):Fire(gus, TEST_IDS.DoubleCash, true)
		Runtime.Advance(1)
	end
	local gusAnnounced = 0
	for _, entry in remotesTo(gus, "Announce") do
		if string.find(tostring(entry.Args[1]), "Gus bought 2x Cash", 1, true) then
			gusAnnounced += 1
		end
	end
	expect(
		notified(gus, "Thank you! 2x Cash is now active!") == 1 and gusAnnounced == 1,
		string.format("a repeated purchase event is thanked for and announced once (%d announcements)", gusAnnounced)
	)
	Runtime.RemovePlayer(gus)

	-- Roblox answers about every pass but one, which it hangs on for ten
	-- minutes. The answers it gave count after 30 seconds at most: a cash pack
	-- doesn't wait longer, and the daily reward claimed meanwhile is topped up
	-- for VIP then, not when the slow answer finally comes.
	Runtime.PassOutageUntil = Runtime.Now() + 2
	Runtime.PassHangUntil[TEST_IDS.TurboDroppers] = Runtime.Now() + 600
	Runtime.OwnedPasses[2013] = { [TEST_IDS.VIP] = true }
	store["Player_2013"] = { Data = { Cash = 0, Owned = { A_Dropper1 = true } } }
	local hugoJoined = Runtime.Now()
	local hugo = Runtime.AddPlayer({ Name = "Hugo", UserId = 2013 })
	Runtime.AdvanceUntil(function()
		return hugo:GetAttribute("DataLoaded") == true
	end, 10)
	local hugoClaimed = claimDaily(hugo)
	local hugoDaily = cash(hugo)
	Runtime.Advance(5)
	expect(hugo:GetAttribute("Pass_VIP") == true, "(Roblox has answered about VIP)")
	expect(
		notified(hugo, "for your daily reward") == 1,
		"a reward is topped up as soon as Roblox answers about a pass, not when the last check ends"
	)
	local hugoPack = buyPack(2013, "purchase-hugo")
	Runtime.AdvanceUntil(function()
		return hugoPack.Done
	end, 60)
	expect(
		granted(hugoPack) and Runtime.Now() - hugoJoined <= 31,
		"a pass check Roblox hangs on holds purchases up for 30 seconds at most"
	)
	Runtime.Advance(1)
	local hugoTopUp = math.floor((hugo:GetAttribute("Income") or 0) * dailyMinutes * 60) - hugoDaily
	expect(
		hugoClaimed == true
			and hugoTopUp > 0
			and notified(hugo, "+" .. Format.Money(hugoTopUp) .. " for your daily reward") == 1,
		"answers Roblox gave are acted on without waiting for the one it hangs on"
	)
	expect(notified(hugo, "Roblox is slow") == 1, "the player is told Roblox is slow")
	Runtime.Advance(600)
	expect(
		hugo:GetAttribute("Pass_TurboDroppers") ~= true and notified(hugo, "for your daily reward") == 1,
		"(the slow answer, not owned, changes nothing)"
	)
	Runtime.RemovePlayer(hugo)
	Runtime.PassHangUntil = {}
	Runtime.PassOutageUntil = 0

	-- Iris leaves while Roblox still can't check one of her passes: the
	-- top-up for the two it confirmed (announced once, as one amount) is in
	-- the save written as she leaves.
	Runtime.PassOutageUntil = Runtime.Now() + 2
	Runtime.PassErrors[TEST_IDS.TurboDroppers] = "HTTP 400 (Bad Request)"
	Runtime.OwnedPasses[2014] = { [TEST_IDS.VIP] = true, [TEST_IDS.DoubleCash] = true }
	store["Player_2014"] = { Data = { Cash = 0, Owned = { A_Dropper1 = true } } }
	local iris = Runtime.AddPlayer({ Name = "Iris", UserId = 2014 })
	Runtime.AdvanceUntil(function()
		return iris:GetAttribute("DataLoaded") == true
	end, 10)
	local irisClaimed = claimDaily(iris)
	local irisDaily = cash(iris)
	Runtime.Advance(6)
	expect(
		iris:GetAttribute("Pass_VIP") == true and iris:GetAttribute("Pass_DoubleCash") == true,
		"(Roblox has answered about Iris's passes)"
	)
	local irisIncome = iris:GetAttribute("Income") or 0
	local irisTopUp = math.floor(irisIncome * dailyMinutes * 60) - irisDaily
	expect(
		notified(iris, "for your daily reward") == 1
			and notified(iris, "+" .. Format.Money(irisTopUp) .. " for your daily reward") == 1,
		"passes Roblox answers about together are announced as one top-up"
	)
	Runtime.RemovePlayer(iris)
	Runtime.Advance(3)
	local irisSave = savedData(2014)
	local irisCash = irisSave and irisSave.Data.Cash or 0
	expect(
		irisClaimed == true and irisCash == math.floor(irisIncome * dailyMinutes * 60) and irisCash > irisDaily,
		string.format(
			"a top-up Roblox made possible is saved even if the player leaves before every pass is checked (%d)",
			irisCash
		)
	)
	Runtime.PassErrors = {}
	Runtime.PassOutageUntil = 0

	-- Mia joins while Roblox can't check passes at all, and once it can again
	-- it hangs on every pass but the 2x Cash she owns. The later checks ask
	-- about each pass on its own, so 2x Cash still turns on at the next one.
	local miaJoined = Runtime.Now()
	Runtime.PassOutageUntil = miaJoined + 40
	for _, key in { "AutoCollect", "TurboDroppers", "VIP", "NightShift" } do
		Runtime.PassHangUntil[TEST_IDS[key]] = miaJoined + 600
	end
	Runtime.OwnedPasses[2015] = { [TEST_IDS.DoubleCash] = true }
	local mia = Runtime.AddPlayer({ Name = "Mia", UserId = 2015 })
	Runtime.AdvanceUntil(function()
		return mia:GetAttribute("Pass_DoubleCash") == true
	end, 120)
	expect(notified(mia, "Roblox is slow") == 1, "(Mia is told Roblox is slow)")
	expect(
		mia:GetAttribute("Pass_DoubleCash") == true and Runtime.Now() - miaJoined <= 75,
		string.format(
			"a pass Roblox answers about turns on even while it hangs on others (after %ds)",
			Runtime.Now() - miaJoined
		)
	)
	Runtime.RemovePlayer(mia)
	Runtime.PassHangUntil = {}
	Runtime.PassOutageUntil = 0

	-- Nora joins while Roblox is slow on every pass check (it batches them),
	-- and the answers come after the 30 seconds the first round waits, before
	-- any later check. The VIP and Turbo Droppers she owns still turn on, and
	-- the daily reward she claimed meanwhile is topped up for both, as one.
	local noraJoined = Runtime.Now()
	for _, key in { "DoubleCash", "AutoCollect", "TurboDroppers", "VIP", "NightShift" } do
		Runtime.PassHangUntil[TEST_IDS[key]] = noraJoined + 45
	end
	Runtime.OwnedPasses[2016] = { [TEST_IDS.VIP] = true, [TEST_IDS.TurboDroppers] = true }
	store["Player_2016"] = { Data = { Cash = 0, Owned = { A_Dropper1 = true } } }
	local nora = Runtime.AddPlayer({ Name = "Nora", UserId = 2016 })
	Runtime.AdvanceUntil(function()
		return nora:GetAttribute("DataLoaded") == true
	end, 10)
	local noraClaimed = claimDaily(nora)
	local noraDaily = cash(nora)
	Runtime.Advance(noraJoined + 50 - Runtime.Now())
	expect(
		nora:GetAttribute("Pass_VIP") == true
			and nora:GetAttribute("Pass_TurboDroppers") == true
			and notified(nora, "pass is on") == 2,
		"(Roblox's slow answers turn Nora's passes on)"
	)
	local noraFull = math.floor((nora:GetAttribute("Income") or 0) * dailyMinutes * 60)
	expect(
		noraClaimed == true
			and noraFull > noraDaily
			and cash(nora) == noraFull
			and notified(nora, "+" .. Format.Money(noraFull - noraDaily) .. " for your daily reward") == 1
			and notified(nora, "for your daily reward") == 1,
		string.format(
			"a reward is topped up when a slow first pass check answers late (%d, expected %d)",
			cash(nora),
			noraFull
		)
	)
	Runtime.RemovePlayer(nora)
	Runtime.PassHangUntil = {}

	-- Pia opens a free gift while Roblox can't confirm the 2x Cash she owns:
	-- the gift is topped up once it can.
	Runtime.PassOutageUntil = math.huge
	Runtime.OwnedPasses[2017] = { [TEST_IDS.DoubleCash] = true }
	store["Player_2017"] = { Data = { Cash = 0, Owned = SMALL_FACTORY } }
	local pia = Runtime.AddPlayer({ Name = "Pia", UserId = 2017 })
	Runtime.Advance(Config.Gifts[1].Minutes * 60 + 5)
	local piaOpened, piaMessage = Runtime.Await(function()
		return remotes.ClaimGift.OnServerInvoke(pia, 1)
	end, 5)
	local piaGift = cash(pia)
	Runtime.PassOutageUntil = 0
	Runtime.AdvanceUntil(function()
		return pia:GetAttribute("Pass_DoubleCash") == true
	end, 120)
	Runtime.Advance(1)
	local piaFull = Logic.GiftCash(1, pia:GetAttribute("Income") or 0, 0)
	expect(
		piaOpened == true and piaGift > Logic.GiftCash(1, 0, 0),
		"(Pia's gift paid out: " .. tostring(piaMessage) .. ")"
	)
	expect(
		pia:GetAttribute("Pass_DoubleCash") == true
			and piaFull > piaGift
			and cash(pia) == piaFull
			and notified(pia, "for your free gift") == 1,
		string.format("a free gift is topped up for a pass Roblox confirms later (%d, expected %d)", cash(pia), piaFull)
	)
	Runtime.RemovePlayer(pia)
	Runtime.PassOutageUntil = 0
	Runtime.Advance(0.5)
	local piaFlows = cashFlowsOf(pia)
	expect(
		piaFlows["+TimedReward/FreeGift"] == piaFull
			and table.concat(customEventsOf(pia, "FreeGift"), ", ") == "Gift 1 = 1",
		string.format(
			"analytics: a gift and its top-up are reported as one amount (%s)",
			tostring(piaFlows["+TimedReward/FreeGift"])
		)
	)

	-- VIP chat tag.
	Runtime.OwnedPasses[2001][TEST_IDS.VIP] = true
	Runtime.GetEvent(market, "PromptGamePassPurchaseFinished"):Fire(alice, TEST_IDS.VIP, true)
	Runtime.Advance(2)
	expect(alice:GetAttribute("VIP") == true, "VIP pass sets the VIP attribute")
	local chat = Runtime.Game():GetService("TextChatService")
	local onMessage = chat.OnIncomingMessage
	expect(type(onMessage) == "function", "chat tag callback is set")
	if type(onMessage) == "function" then
		local message = Runtime.Instance.new("TextChatMessage")
		local sourceObj = Runtime.Instance.new("TextSource")
		sourceObj.UserId = 2001
		message.TextSource = sourceObj
		message.PrefixText = "Alice:"
		local props = Runtime.Await(function()
			return onMessage(message)
		end, 5, Runtime.Clients[alice])
		expect(props and string.find(props.PrefixText, "VIP", 1, true), "VIP players get a [VIP] chat tag")
	end
	-- The shop sells nothing until the buyer's save has loaded. (Alice leaves
	-- first: simulated clients share one world, and each client clears the
	-- slime-drop folder when it starts.)
	local aliceCash = cash(alice)
	Runtime.RemovePlayer(alice)
	Runtime.Advance(2)
	local aliceFlows, aliceIn, aliceOut = cashFlowsOf(alice)
	local aliceFunnel = funnelOf(alice)
	expect(
		string.sub(aliceFunnel, 1, 45) == "1 Joined, 2 Built a dropper, 3 Collected cash",
		"a new player whose cash Auto Collect collects still reaches that funnel step: " .. aliceFunnel
	)
	expect(
		math.abs(aliceIn - aliceOut - aliceCash) < 1
			and (aliceFlows["+Gameplay/AutoCollect"] or 0) > 0
			and (aliceFlows["+IAP/CashSmall"] or 0) >= 2 * Config.Products.CashSmall.Minimum
			and aliceFlows["+Gameplay/Collect"] == nil,
		string.format(
			"analytics: Auto Collect and cash packs are reported as cash in (%d in - %d out, %d left)",
			aliceIn,
			aliceOut,
			aliceCash
		)
	)
	store["Player_2007"] = {
		Data = { Cash = 5, Owned = { A_Dropper1 = true } },
		Lock = { JobId = "another-server", Time = Runtime.Epoch + Runtime.Now() },
	}
	local gina = Runtime.AddPlayer({ Name = "Gina", UserId = 2007, Client = true })
	Runtime.Advance(3)
	expect(gina:GetAttribute("DataLoaded") ~= true, "(Gina's save is still locked)")
	Runtime.Click(menuButton(gina, "Shop"))
	Runtime.Advance(1)
	local ginaShop = panel(gina, "Shop")
	local smallCard = ginaShop and ginaShop:FindFirstChild("CashSmall", true)
	local smallPrice = smallCard and findText(smallCard, "R%$", "TextButton")
	local promptsBefore = #Runtime.Prompts
	if smallPrice then
		Runtime.Click(smallPrice)
	end
	Runtime.Advance(0.5)
	expect(smallPrice ~= nil and #Runtime.Prompts == promptsBefore, "no purchase prompt while the save is loading")
	expect(toastShown(gina, "still loading"), "the buyer is told their save is still loading")
	Runtime.AdvanceUntil(function()
		return gina:GetAttribute("DataLoaded") == true
	end, 120)
	if smallPrice then
		Runtime.Click(smallPrice)
	end
	Runtime.Advance(0.5)
	local lastPrompt = Runtime.Prompts[#Runtime.Prompts]
	expect(
		#Runtime.Prompts == promptsBefore + 1 and lastPrompt.Kind == "Product" and lastPrompt.Id == TEST_IDS.CashSmall,
		"once it has loaded the same click prompts the purchase"
	)

	-- Rewards topped up once Roblox answered are reported as what the player
	-- got in the end (in the minute's report, long since sent).
	local bobFlows = cashFlowsOf(bob)
	local carolFlows = cashFlowsOf(carol)
	expect(
		bobFlows["+TimedReward/DailyReward"] == bobDaily + bobTopUp
			and carolFlows["+IAP/CashSmall"] == Logic.CashPackAmount(Config.Products.CashSmall, 2 * baseIncome, 0)
			and carolFlows["+TimedReward/DailyReward"] == math.floor(2 * baseIncome * dailyMinutes * 60),
		string.format(
			"analytics: rewards and cash packs topped up later are reported with the top-up (%s, %s, %s)",
			tostring(bobFlows["+TimedReward/DailyReward"]),
			tostring(carolFlows["+IAP/CashSmall"]),
			tostring(carolFlows["+TimedReward/DailyReward"])
		)
	)

	noUnexpectedWarnings("monetization", {
		"Save for Alice failed",
		"Could not check pass",
		"Game pass DoubleCash (id 101) does not exist",
		"Game pass TurboDroppers (id 103) could not be checked while the others could",
	})
	report("monetization")
end)

-- Passes bought while Roblox is slow to say which passes the player owns. The
-- Robux go when the player presses Buy, but Roblox's purchase event only comes
-- when they close the "purchase succeeded" message, so a pass check can see
-- the new pass first. It must not count for rewards paid before the purchase.
-- Faked pass purchase reports (an exploit can fire the purchase event), and
-- real purchases Roblox is slow to show.
scenario("fake_pass_reports", function()
	start({ TestIds = true })
	local market = Runtime.Game():GetService("MarketplaceService")
	local processReceipt = market.ProcessReceipt
	local Config = Runtime.Require(Runtime.Game().ReplicatedStorage.Shared.Config)
	local stores = Runtime.DataStores.Stores
	stores[SAVE_STORE] = stores[SAVE_STORE] or {}
	local store = stores[SAVE_STORE]
	local PASSES = { "DoubleCash", "AutoCollect", "TurboDroppers", "VIP", "NightShift" }
	local NOT_CONFIRMED = "We could not confirm your"
	local function finished(player: any, passKey: string)
		Runtime.GetEvent(market, "PromptGamePassPurchaseFinished"):Fire(player, TEST_IDS[passKey], true)
	end
	local function passesOn(player: any): number
		local count = 0
		for _, key in PASSES do
			if player:GetAttribute("Pass_" .. key) == true then
				count += 1
			end
		end
		return count
	end
	-- How many times the whole server was told that the player bought a pass.
	local function announcedBuying(player: any): number
		local count = 0
		for _, entry in remotesTo(player, "Announce") do
			local text = tostring(entry.Args[1])
			local pass = not string.find(text, Config.Products.CashLarge.Name, 1, true)
			if pass and string.find(text, player.Name .. " bought", 1, true) then
				count += 1
			end
		end
		return count
	end
	local function callsSince(userId: number, since: number): number
		local count = 0
		for _, call in Runtime.PassCalls do
			if call.UserId == userId and call.Time >= since then
				count += 1
			end
		end
		return count
	end

	-- Roblox's pass check is down. Cheat fakes a purchase report for every
	-- pass; Paige really buys 2x Cash. Nobody can tell them apart yet, so
	-- both are trusted: the passes are on, but nobody else is told.
	Runtime.PassOutageUntil = math.huge
	store["Player_3002"] = { Data = { Cash = 0, Rebirths = 10, Owned = { A_Dropper1 = true, SlimePump = true } } }
	local cheat = Runtime.AddPlayer({ Name = "Cheat", UserId = 3002 })
	-- (Paige and Rita have the same factory as Cheat. Rita really buys 2x Cash
	-- too, but Roblox will be slow to show her purchase.)
	store["Player_3006"] = { Data = { Cash = 0, Rebirths = 10, Owned = { A_Dropper1 = true, SlimePump = true } } }
	store["Player_3008"] = { Data = { Cash = 0, Rebirths = 10, Owned = { A_Dropper1 = true, SlimePump = true } } }
	local paige = Runtime.AddPlayer({ Name = "Paige", UserId = 3006 })
	local rita = Runtime.AddPlayer({ Name = "Rita", UserId = 3008 })
	Runtime.Advance(3)
	local baseIncome = cheat:GetAttribute("Income") or 0
	for _, key in PASSES do
		finished(cheat, key)
	end
	Runtime.OwnedPasses[3006] = { [TEST_IDS.DoubleCash] = true }
	finished(paige, "DoubleCash")
	finished(rita, "DoubleCash")
	Runtime.Advance(15)
	expect(
		passesOn(cheat) == 5 and paige:GetAttribute("Pass_DoubleCash") == true,
		"while Roblox can't be reached a reported purchase is trusted (paying players never wait)"
	)
	expect(
		notified(paige, "Thank you! 2x Cash is now active!") == 1
			and announcedBuying(paige) == 0
			and announcedBuying(cheat) == 0,
		"the buyer is thanked, but the server isn't told about a purchase Roblox hasn't confirmed"
	)
	-- Repeating the reports changes nothing.
	for _, key in PASSES do
		finished(cheat, key)
	end
	-- A cash pack bought meanwhile is sized without the unconfirmed passes.
	local function buyVault(userId: number): any
		return Runtime.Spawn(function()
			return processReceipt({
				PlayerId = userId,
				ProductId = TEST_IDS.CashLarge,
				PurchaseId = "vault-" .. userId,
				CurrencySpent = 399,
				CurrencyType = Enum.CurrencyType.Robux,
				PlaceIdWherePurchased = 0,
			})
		end)
	end
	local vault, paigeVault, ritaVault = buyVault(3002), buyVault(3006), buyVault(3008)
	Runtime.AdvanceUntil(function()
		return vault.Done and paigeVault.Done and ritaVault.Done
	end, 60)
	Runtime.Advance(1)
	-- (The faked Auto Collect puts a few seconds of income in his cash too.)
	local Logic = Runtime.Require(Runtime.Game().ReplicatedStorage.Shared.Logic)
	local vaultWorth = Logic.CashPackAmount(Config.Products.CashLarge, baseIncome, 10)
	local vaultDouble =
		Logic.CashPackAmount(Config.Products.CashLarge, baseIncome * Config.Economy.DoubleCashMultiplier, 10)
	expect(
		baseIncome > 0
			and vaultDouble > vaultWorth * 1.9
			and cash(cheat) >= vaultWorth
			and cash(cheat) < vaultWorth * 1.05,
		string.format(
			"a cash pack isn't made bigger by passes that are only trusted (%d, expected %d)",
			cash(cheat),
			vaultWorth
		)
	)

	-- Roblox is back. It says Cheat owns nothing: every pass goes off again,
	-- nothing was announced and the pack isn't topped up. Paige's purchase is
	-- confirmed, and only now announced.
	Runtime.PassOutageUntil = 0
	Runtime.Advance(100)
	expect(
		passesOn(cheat) == 0,
		string.format(
			"passes switched on by a faked report are switched off when Roblox says they aren't owned (%d still on)",
			passesOn(cheat)
		)
	)
	expect(
		-- (The Vault's own 2x boost is running; no pass adds to it.)
		(cheat:GetAttribute("Income") or 0) == baseIncome * Config.Economy.BoostMultiplier
			and cash(cheat) < vaultWorth * 1.05
			and notified(cheat, "now that your passes are on") == 0,
		"and nothing is topped up for them"
	)
	expect(announcedBuying(cheat) == 0, "a faked purchase is never announced to the server")
	expect(notified(cheat, "so it is off for now") == 5, "the player is told why each pass went off")
	expect(
		warningsWith("for Cheat") == 1,
		string.format("the server log gets one warning about it, not one per pass (%d)", warningsWith("for Cheat"))
	)
	expect(
		paige:GetAttribute("Pass_DoubleCash") == true
			and announcedBuying(paige) == 1
			and notified(paige, "Thank you! 2x Cash is now active!") == 1
			and notified(paige, "so it is off for now") == 0,
		"a real purchase made while Roblox was down stays on, and is announced once Roblox confirms it"
	)
	expect(
		cash(paige) == vaultDouble and notified(paige, "for your " .. Config.Products.CashLarge.Name) == 1,
		string.format(
			"a cash pack bought while her pass was only trusted is topped up to its 2x Cash value once Roblox confirms it (%d, expected %d)",
			cash(paige),
			vaultDouble
		)
	)
	-- Roblox doesn't show Rita's purchase yet, so her pass went off like
	-- Cheat's. A few minutes later it does: the pass comes back, and the pack
	-- she bought meanwhile is topped up after all.
	local ritaOff = rita:GetAttribute("Pass_DoubleCash") ~= true
		and notified(rita, "please rejoin") == 1
		and cash(rita) == vaultWorth
	Runtime.Advance(120)
	Runtime.OwnedPasses[3008] = { [TEST_IDS.DoubleCash] = true }
	Runtime.Advance(70)
	expect(
		ritaOff,
		"(Rita's trusted pass is switched off while Roblox doesn't show her purchase, and she is told what to do if it stays off)"
	)
	expect(
		rita:GetAttribute("Pass_DoubleCash") == true and announcedBuying(rita) == 1,
		"a real purchase Roblox shows minutes late turns back on"
	)
	expect(
		cash(rita) == vaultDouble and notified(rita, "for your " .. Config.Products.CashLarge.Name) == 1,
		string.format(
			"and the rewards that waited for it are topped up after all (%d, expected %d)",
			cash(rita),
			vaultDouble
		)
	)
	Runtime.RemovePlayer(cheat)
	Runtime.RemovePlayer(paige)
	Runtime.RemovePlayer(rita)
	Runtime.Advance(5)
	local cheatOwed = savedData(3002).Data.PendingTopUps or {}
	local ritaOwed = savedData(3008).Data.PendingTopUps or {}
	expect(#ritaOwed == 0, "(nothing is owed to Rita any more)")

	-- Cheat comes back: what waited for his faked passes is settled as not
	-- owned, and pays nothing.
	cheat = Runtime.AddPlayer({ Name = "Cheat", UserId = 3002 })
	Runtime.Advance(10)
	local cheatCash = cash(cheat)
	Runtime.RemovePlayer(cheat)
	Runtime.Advance(5)
	expect(
		#cheatOwed > 0 and cheatCash < vaultWorth * 1.05 and #(savedData(3002).Data.PendingTopUps or {}) == 0,
		string.format(
			"rewards that waited for a faked pass are never topped up (%d records kept while Roblox was still being asked)",
			#cheatOwed
		)
	)
	Runtime.Advance(3)

	-- Offline earnings aren't made bigger by passes that are only trusted
	-- either. Sly was away for 12 hours, joins while Roblox is down and fakes
	-- a report for every pass. He stays until his offline earnings are paid.
	local Logic = Runtime.Require(Runtime.Game().ReplicatedStorage.Shared.Logic)
	local function awayCheat(name: string, userId: number): any
		store["Player_" .. userId] = {
			Data = {
				Cash = 0,
				Rebirths = 10,
				Owned = { A_Dropper1 = true, SlimePump = true },
				LastSeen = Runtime.Epoch + math.floor(Runtime.Now()) - 12 * 3600,
			},
		}
		local player = Runtime.AddPlayer({ Name = name, UserId = userId })
		Runtime.Advance(3)
		for _, key in PASSES do
			finished(player, key)
		end
		return player
	end
	local fair = Logic.OfflineEarnings(1, 1 + 12 * 3600, baseIncome, false, 10)
	local faked = Logic.OfflineEarnings(1, 1 + 12 * 3600, baseIncome * 2 * 1.5 * 1.2, true, 10)
	Runtime.PassOutageUntil = math.huge
	local sly = awayCheat("Sly", 3030)
	Runtime.AdvanceUntil(function()
		return #remotesTo(sly, "OfflineEarnings") > 0
	end, 60)
	local slyOffline = remotesTo(sly, "OfflineEarnings")
	local slyPaid = if slyOffline[1] then slyOffline[1].Args[1] else -1
	expect(
		passesOn(sly) == 5 and slyPaid == fair and faked > 10 * fair,
		string.format(
			"offline earnings aren't made bigger by passes that are only trusted (%d, fair %d, with the faked passes %d)",
			slyPaid,
			fair,
			faked
		)
	)
	Runtime.RemovePlayer(sly)
	Runtime.Advance(3)
	-- Or he leaves before they are paid: the save written as he leaves gets
	-- the same, whichever order Roblox runs the PlayerRemoving handlers in.
	for i, order in { "connected", "reversed", "rotated", "deferred" } do
		local userId = 3030 + i
		local quick = awayCheat("Sly" .. i, userId)
		Runtime.Advance(8)
		local trusted = passesOn(quick)
		Runtime.ReverseHandlers = order == "reversed"
		Runtime.RotateHandlers = order == "rotated"
		Runtime.DeferredLeave = order == "deferred"
		Runtime.RemovePlayer(quick)
		Runtime.Advance(0.5)
		Runtime.ReverseHandlers = false
		Runtime.RotateHandlers = false
		Runtime.DeferredLeave = false
		Runtime.Advance(5)
		local slySave = savedData(userId).Data
		-- (The faked passes are on for his few seconds here: that income, and
		-- the faked Auto Collect moving it to his cash, are not at stake.)
		local got = slySave.Bank + slySave.Cash
		expect(
			trusted == 5 and got >= fair and got <= fair * 1.01,
			string.format(
				"[%s] a cheat who leaves before offline earnings are paid gets the no-pass amount (%d, fair %d)",
				order,
				got,
				fair
			)
		)
	end
	-- Roblox is back, and says he owns nothing: what was noted as owed for
	-- the passes is dropped, not paid.
	Runtime.PassOutageUntil = 0
	local slyBack = Runtime.AddPlayer({ Name = "Sly1", UserId = 3031 })
	local slyBefore = savedData(3031).Data.Bank + savedData(3031).Data.Cash
	Runtime.Advance(30)
	Runtime.RemovePlayer(slyBack)
	Runtime.Advance(3)
	local slyAfter = savedData(3031).Data
	-- (His factory earned for those 30 seconds; the passes would add far more.)
	expect(
		notified(slyBack, "for your offline earnings") == 0
			and #slyAfter.PendingTopUps == 0
			and slyAfter.Bank + slyAfter.Cash <= slyBefore + 31 * baseIncome,
		string.format("and nothing more on his next visit (%d, was %d)", slyAfter.Bank + slyAfter.Cash, slyBefore)
	)

	-- Roblox is fine. Otto fakes one report and leaves it at that: Roblox is
	-- asked about the pass for ten minutes or so (its answer can lag a real
	-- purchase), then no more.
	local otto = Runtime.AddPlayer({ Name = "Otto", UserId = 3007 })
	Runtime.Advance(5)
	local ottoFaked = Runtime.Now()
	finished(otto, "VIP")

	-- Mal fakes reports for every pass ten times a second for a minute.
	local mal = Runtime.AddPlayer({ Name = "Mal", UserId = 3003 })
	Runtime.Advance(10)
	local malStarted = Runtime.Now()
	for _ = 1, 600 do
		for _, key in PASSES do
			finished(mal, key)
		end
		Runtime.Advance(0.1)
	end
	local malCalls = callsSince(3003, malStarted)
	expect(
		passesOn(mal) == 0 and announcedBuying(mal) == 0,
		"faked reports turn nothing on while Roblox can be reached"
	)
	expect(malCalls <= 50, string.format("a minute of faked reports costs few requests to Roblox (%d)", malCalls))
	expect(
		warningsWith("for Mal") == 1,
		string.format("and one warning in the server log (%d)", warningsWith("for Mal"))
	)
	expect(
		notified(mal, NOT_CONFIRMED) == 5,
		string.format("and one message per pass (%d)", notified(mal, NOT_CONFIRMED))
	)
	Runtime.RemovePlayer(mal)

	-- Real purchases Roblox is slow to show. Lena's shows up 8 seconds after
	-- the purchase (the confirmation has given up by then), Lars's after 45
	-- seconds. Both turn on by themselves, with thanks.
	local lena = Runtime.AddPlayer({ Name = "Lena", UserId = 5001 })
	local lars = Runtime.AddPlayer({ Name = "Lars", UserId = 5002 })
	Runtime.Advance(5)
	finished(lena, "DoubleCash")
	finished(lars, "DoubleCash")
	Runtime.Advance(8)
	local lenaWaiting = lena:GetAttribute("Pass_DoubleCash") ~= true and notified(lena, NOT_CONFIRMED) == 1
	Runtime.OwnedPasses[5001] = { [TEST_IDS.DoubleCash] = true }
	Runtime.Advance(15)
	expect(
		lenaWaiting,
		"(Roblox doesn't show Lena's purchase while it is being confirmed, and she is told it will turn on by itself)"
	)
	expect(
		lena:GetAttribute("Pass_DoubleCash") == true
			and notified(lena, "Thank you! 2x Cash is now active!") == 1
			and announcedBuying(lena) == 1,
		"a purchase Roblox shows a few seconds late turns on soon after, with thanks"
	)
	Runtime.Advance(22)
	local larsWaiting = lars:GetAttribute("Pass_DoubleCash") ~= true
	Runtime.OwnedPasses[5002] = { [TEST_IDS.DoubleCash] = true }
	Runtime.Advance(70)
	expect(larsWaiting, "(Roblox doesn't show Lars's purchase for 45 seconds)")
	expect(
		lars:GetAttribute("Pass_DoubleCash") == true
			and notified(lars, "Thank you! 2x Cash is now active!") == 1
			and announcedBuying(lars) == 1
			and notified(lars, NOT_CONFIRMED) == 1,
		"a purchase Roblox shows later still turns on with the next background check, with thanks"
	)
	Runtime.RemovePlayer(lena)
	Runtime.RemovePlayer(lars)

	Runtime.Advance(math.max(0, ottoFaked + 700 - Runtime.Now()))
	-- (Requests about the pass he reported: the passes he doesn't own are
	-- also looked at every few minutes, in case one was bought on the web.)
	local function ottoVipCalls(): number
		local count = 0
		for _, call in Runtime.PassCalls do
			if call.UserId == 3007 and call.Time >= ottoFaked and call.PassId == TEST_IDS.VIP then
				count += 1
			end
		end
		return count
	end
	local ottoCalls = ottoVipCalls()
	Runtime.Advance(130)
	expect(
		otto:GetAttribute("Pass_VIP") ~= true and ottoCalls >= 8 and ottoCalls <= 20 and ottoVipCalls() <= ottoCalls + 1,
		string.format(
			"a reported purchase Roblox never shows is looked for once a minute for ten minutes, then only with the slow check of every pass (%d requests, then %d)",
			ottoCalls,
			ottoVipCalls() - ottoCalls
		)
	)

	noUnexpectedWarnings("fake_pass_reports", { "Could not check pass", "Could not confirm pass" })
	report("fake_pass_reports")
end)

-- What a player is owed for passes Roblox hasn't confirmed survives them
-- leaving: it is kept in the save and paid on a later visit.
scenario("top_ups_kept", function()
	start({ TestIds = true })
	local market = Runtime.Game():GetService("MarketplaceService")
	local processReceipt = market.ProcessReceipt
	local Config = Runtime.Require(Runtime.Game().ReplicatedStorage.Shared.Config)
	local Logic = Runtime.Require(Runtime.Game().ReplicatedStorage.Shared.Logic)
	local Format = Runtime.Require(Runtime.Game().ReplicatedStorage.Shared.Format)
	local stores = Runtime.DataStores.Stores
	stores[SAVE_STORE] = stores[SAVE_STORE] or {}
	local store = stores[SAVE_STORE]
	local HOURS = 12
	local nightSeconds = math.min(HOURS, Config.Offline.NightShiftMaxHours) * 3600

	-- Olga owns 2x Cash and Night Shift. She comes back after 12 hours while
	-- Roblox's pass check is down, buys a Vault of Cash, and leaves before
	-- Roblox recovers: both were paid as if she owned no passes.
	Runtime.PassOutageUntil = math.huge
	Runtime.OwnedPasses[3001] = { [TEST_IDS.DoubleCash] = true, [TEST_IDS.NightShift] = true }
	local lastSeen = Runtime.Epoch + math.floor(Runtime.Now()) - HOURS * 3600
	store["Player_3001"] =
		{ Data = { Cash = 0, Rebirths = 10, Owned = { A_Dropper1 = true, SlimePump = true }, LastSeen = lastSeen } }
	local olga = Runtime.AddPlayer({ Name = "Olga", UserId = 3001 })
	Runtime.Advance(3)
	local vault = Runtime.Spawn(function()
		return processReceipt({
			PlayerId = 3001,
			ProductId = TEST_IDS.CashLarge,
			PurchaseId = "olga-vault",
			CurrencySpent = 399,
			CurrencyType = Enum.CurrencyType.Robux,
			PlaceIdWherePurchased = 0,
		})
	end)
	Runtime.AdvanceUntil(function()
		return vault.Done and #remotesTo(olga, "OfflineEarnings") > 0
	end, 60)
	Runtime.Advance(2)
	-- (The Vault's 2x boost is running by now; rewards are sized without it.)
	local income = (olga:GetAttribute("Income") or 0) / Config.Economy.BoostMultiplier
	-- (Her Vault is between its two shares of the rebirth, where 2x Cash doubles it.)
	-- (Her factory has a Slime Pump, which keeps paying into the bank while
	-- she is in the game: the bank checks below allow 1% for that.)
	local vaultPaid = Logic.CashPackAmount(Config.Products.CashLarge, income, 10)
	local vaultOwed = Logic.CashPackAmount(Config.Products.CashLarge, income * Config.Economy.DoubleCashMultiplier, 10)
	-- (Offline earnings are kept between two shares of the next rebirth's
	-- price, so they are worked out with the game's own rule.)
	local away = HOURS * 3600
	local offlinePaid = Logic.OfflineEarnings(1000, 1000 + away, income, false, 10)
	local offlineOwed = Logic.OfflineEarnings(1000, 1000 + away, income * Config.Economy.DoubleCashMultiplier, true, 10)
	local offline = remotesTo(olga, "OfflineEarnings")
	expect(
		vault.Results[2] == Enum.ProductPurchaseDecision.PurchaseGranted
			and cash(olga) == vaultPaid
			and vaultOwed > vaultPaid * 1.9,
		string.format("(her Vault is paid without her passes: %d)", cash(olga))
	)
	expect(#offline == 1 and offline[1].Args[1] == offlinePaid, "(and so are her offline earnings)")
	Runtime.RemovePlayer(olga)
	Runtime.Advance(5)
	local saved = savedData(3001).Data
	local owed = saved.PendingTopUps or {}
	expect(
		#owed == 2 and saved.Cash == vaultPaid,
		string.format("what she is still owed is in the save written as she left (%d records)", #owed)
	)
	local vaultRecord
	for _, record in owed do
		if record.Sku == "CashLarge" then
			vaultRecord = record
		end
	end
	expect(
		vaultRecord ~= nil
			and vaultRecord.Paid == vaultPaid
			and vaultRecord.Passes[table.find(vaultRecord.Passes, "DoubleCash") or 0] == "DoubleCash"
			and vaultRecord.Amounts[2 ^ ((table.find(vaultRecord.Passes, "DoubleCash") or 1) - 1)] == vaultOwed
			and vaultRecord.Transaction == "IAP"
			and #vaultRecord.Amounts == 2 ^ #vaultRecord.Passes - 1,
		"a record says what the reward is worth with each pass it waits for, what was paid and how it was reported"
	)

	-- She looks in again while Roblox is still down, and leaves at once.
	olga = Runtime.AddPlayer({ Name = "Olga", UserId = 3001 })
	Runtime.Advance(8)
	expect(
		cash(olga) == vaultPaid and notified(olga, "now that your passes are on") == 0,
		"(nothing is paid while Roblox still can't say)"
	)
	Runtime.RemovePlayer(olga)
	Runtime.Advance(5)
	expect(
		#(savedData(3001).Data.PendingTopUps or {}) == 2,
		"what is owed stays in the save for as long as Roblox can't say which passes she owns"
	)

	-- Roblox is back when she next joins: she is paid the difference.
	Runtime.PassOutageUntil = 0
	olga = Runtime.AddPlayer({ Name = "Olga", UserId = 3001 })
	Runtime.Advance(10)
	local bank = plotOf(olga):GetAttribute("Bank") or 0
	expect(
		olga:GetAttribute("Pass_DoubleCash") == true and olga:GetAttribute("Pass_NightShift") == true,
		"(her passes are on)"
	)
	expect(
		cash(olga) == vaultOwed,
		string.format(
			"her Vault is topped up to what it is worth with 2x Cash (%d, expected %d)",
			cash(olga),
			vaultOwed
		)
	)
	expect(
		bank >= offlineOwed and bank <= offlineOwed * 1.01,
		string.format(
			"her offline earnings are topped up to the Night Shift and 2x Cash rate (%d, expected %d)",
			bank,
			offlineOwed
		)
	)
	expect(
		notified(olga, "+" .. Format.Money(vaultOwed - vaultPaid) .. " for your " .. Config.Products.CashLarge.Name)
				== 1
			and notified(olga, "+" .. Format.Money(offlineOwed - offlinePaid) .. " for your offline earnings") == 1,
		"and she is told about each, once"
	)
	Runtime.RemovePlayer(olga)
	Runtime.Advance(5)
	local flows = cashFlowsOf(olga)
	expect(
		flows["+IAP/CashLarge"] == vaultOwed,
		string.format(
			"the top-up is reported to analytics as part of the Vault (%s)",
			tostring(flows["+IAP/CashLarge"])
		)
	)
	saved = savedData(3001).Data
	expect(#saved.PendingTopUps == 0 and saved.Cash == vaultOwed, "nothing is owed any more, so nothing is paid twice")
	olga = Runtime.AddPlayer({ Name = "Olga", UserId = 3001 })
	Runtime.Advance(10)
	expect(
		cash(olga) == vaultOwed and notified(olga, "now that your passes are on") == 0,
		"(and it isn't, on her next visit)"
	)
	Runtime.RemovePlayer(olga)

	-- Nora owns 2x Cash and Night Shift too. She comes back after 12 hours
	-- while Roblox is down and leaves within seconds, before her offline
	-- earnings are paid. They go into the save written as she leaves, sized
	-- without her passes, with a note of what is owed. Her next visit pays
	-- the rest. And the same whichever order Roblox runs the PlayerRemoving
	-- handlers in, and when it runs them once she's out of Players.
	for i, order in { "connected", "reversed", "rotated", "deferred" } do
		local userId = 3010 + i
		Runtime.PassOutageUntil = math.huge
		Runtime.OwnedPasses[userId] = { [TEST_IDS.DoubleCash] = true, [TEST_IDS.NightShift] = true }
		local noraSeen = Runtime.Epoch + math.floor(Runtime.Now()) - HOURS * 3600
		store["Player_" .. userId] =
			{ Data = { Cash = 0, Rebirths = 10, Owned = { A_Dropper1 = true, SlimePump = true }, LastSeen = noraSeen } }
		local nora = Runtime.AddPlayer({ Name = "Nora" .. i, UserId = userId })
		Runtime.Advance(6)
		Runtime.ReverseHandlers = order == "reversed"
		Runtime.RotateHandlers = order == "rotated"
		Runtime.DeferredLeave = order == "deferred"
		Runtime.RemovePlayer(nora)
		Runtime.Advance(0.5)
		Runtime.ReverseHandlers = false
		Runtime.RotateHandlers = false
		Runtime.DeferredLeave = false
		Runtime.Advance(5)
		saved = savedData(userId).Data
		local noraOwed = saved.PendingTopUps or {}
		expect(
			saved.Bank >= offlinePaid
				and saved.Bank <= offlinePaid * 1.01
				and #remotesTo(nora, "OfflineEarnings") == 0
				and #noraOwed == 1
				and noraOwed[1].ToBank == true
				and noraOwed[1].Paid == offlinePaid,
			string.format(
				"[%s] a player who leaves before Roblox says which passes they own is paid without them, and the rest is noted (bank %d, %d owed)",
				order,
				saved.Bank,
				#noraOwed
			)
		)
		Runtime.PassOutageUntil = 0
		nora = Runtime.AddPlayer({ Name = "Nora" .. i, UserId = userId })
		Runtime.Advance(10)
		expect(
			#remotesTo(nora, "OfflineEarnings") == 0
				and notified(nora, "+" .. Format.Money(offlineOwed - offlinePaid) .. " for your offline earnings")
					== 1,
			string.format("[%s] their next visit pays the rest, once", order)
		)
		Runtime.RemovePlayer(nora)
		Runtime.Advance(5)
		saved = savedData(userId).Data
		expect(
			#saved.PendingTopUps == 0 and saved.Bank >= offlineOwed and saved.Bank <= offlineOwed * 1.01,
			string.format(
				"[%s] so the time away is paid in full with their passes (bank %d, expected %d)",
				order,
				saved.Bank,
				offlineOwed
			)
		)
	end

	-- Two times away are two payments. Pat owns the same passes and Quin owns
	-- none. Both come back after 12 hours while Roblox is down, leave within
	-- seconds, and come back 12 hours later with Roblox answering.
	Runtime.PassOutageUntil = math.huge
	Runtime.OwnedPasses[3021] = { [TEST_IDS.DoubleCash] = true, [TEST_IDS.NightShift] = true }
	for _, userId in { 3021, 3022 } do
		store["Player_" .. userId] = {
			Data = {
				Cash = 0,
				Rebirths = 10,
				Owned = { A_Dropper1 = true, SlimePump = true },
				LastSeen = Runtime.Epoch + math.floor(Runtime.Now()) - HOURS * 3600,
			},
		}
	end
	local pat = Runtime.AddPlayer({ Name = "Pat", UserId = 3021 })
	local quin = Runtime.AddPlayer({ Name = "Quin", UserId = 3022 })
	Runtime.Advance(6)
	Runtime.RemovePlayer(pat)
	Runtime.RemovePlayer(quin)
	Runtime.Advance(5)
	Runtime.PassOutageUntil = 0
	Runtime.Epoch += HOURS * 3600
	pat = Runtime.AddPlayer({ Name = "Pat", UserId = 3021 })
	quin = Runtime.AddPlayer({ Name = "Quin", UserId = 3022 })
	Runtime.Advance(10)
	local patOffline, quinOffline = remotesTo(pat, "OfflineEarnings"), remotesTo(quin, "OfflineEarnings")
	Runtime.RemovePlayer(pat)
	Runtime.RemovePlayer(quin)
	Runtime.Advance(5)
	local patBank, quinBank = savedData(3021).Data.Bank, savedData(3022).Data.Bank
	expect(
		#patOffline == 1
			and patOffline[1].Args[1] == offlineOwed
			and patBank >= 2 * offlineOwed
			and patBank <= 2 * offlineOwed * 1.01,
		string.format(
			"an owner is paid for both times away with their passes (bank %d, expected %d)",
			patBank,
			2 * offlineOwed
		)
	)
	expect(
		#quinOffline == 1
			and quinOffline[1].Args[1] == offlinePaid
			and quinBank >= 2 * offlinePaid
			and quinBank <= 2 * offlinePaid * 1.01
			and notified(quin, "for your offline earnings") == 0
			and #savedData(3022).Data.PendingTopUps == 0,
		string.format(
			"a player with no passes is paid for both too, and nothing more (bank %d, expected %d)",
			quinBank,
			2 * offlinePaid
		)
	)

	noUnexpectedWarnings("top_ups_kept", { "Could not check pass" })
	report("top_ups_kept")
end)

-- A save that fails just as a purchase is granted is tried again, so the sale
-- isn't left unresolved until the player's next purchase or visit.
scenario("receipt_retries", function()
	start({ TestIds = true })
	local market = Runtime.Game():GetService("MarketplaceService")
	local processReceipt = market.ProcessReceipt
	local Config = Runtime.Require(Runtime.Game().ReplicatedStorage.Shared.Config)
	local stores = Runtime.DataStores.Stores
	stores[SAVE_STORE] = stores[SAVE_STORE] or {}
	stores[SAVE_STORE]["Player_3004"] = { Data = { Cash = 0, Owned = { A_Dropper1 = true } } }
	local buyer = Runtime.AddPlayer({ Name = "Buyer", UserId = 3004 })
	Runtime.Advance(5)
	local boost = Config.Products.Boost30.BoostSeconds
	local function buy(purchaseId: string): any
		return Runtime.Spawn(function()
			return processReceipt({
				PlayerId = 3004,
				ProductId = TEST_IDS.Boost30,
				PurchaseId = purchaseId,
				CurrencySpent = 99,
				CurrencyType = Enum.CurrencyType.Robux,
				PlaceIdWherePurchased = 0,
			})
		end)
	end
	local function thanks(): number
		return notified(buyer, "Thank you! You got")
	end
	local function announced(): number
		local count = 0
		for _, entry in remotesTo(buyer, "Announce") do
			if string.find(tostring(entry.Args[1]), "Buyer bought", 1, true) then
				count += 1
			end
		end
		return count
	end
	local function receiptSaved(purchaseId: string): boolean
		return table.find(savedData(3004).Data.Receipts or {}, purchaseId) ~= nil
	end

	-- One failed save: the next try gets through.
	Runtime.DataStores.FailNext = 1
	local started = Runtime.Now()
	local first = buy("boost-1")
	Runtime.Advance(0.5)
	expect(
		thanks() == 1 and announced() == 1 and (buyer:GetAttribute("BoostSeconds") or 0) > 0,
		"the buyer is thanked when the purchase is granted"
	)
	Runtime.AdvanceUntil(function()
		return first.Done
	end, 60)
	expect(
		first.Results[2] == Enum.ProductPurchaseDecision.PurchaseGranted
			and Runtime.Now() - started < 10
			and receiptSaved("boost-1"),
		string.format(
			"a purchase whose save fails once is saved on the next try, and confirmed (after %.1f s)",
			Runtime.Now() - started
		)
	)
	expect(thanks() == 1 and announced() == 1, "and thanked once")

	-- The data store stays down: the purchase isn't confirmed, and Roblox
	-- delivers it again later.
	Runtime.DataStores.FailNext = 100000
	started = Runtime.Now()
	local second = buy("boost-2")
	Runtime.AdvanceUntil(function()
		return second.Done
	end, 60)
	local waited = Runtime.Now() - started
	expect(
		second.Done
			and second.Results[2] == Enum.ProductPurchaseDecision.NotProcessedYet
			and waited >= 10
			and waited < 30,
		string.format(
			"a purchase that can't be saved after several tries is left for Roblox to deliver again (after %.1f s)",
			waited
		)
	)
	expect(thanks() == 2 and announced() == 2, "(the buyer has it meanwhile, and was thanked)")
	Runtime.DataStores.FailNext = 0
	local again = buy("boost-2")
	Runtime.AdvanceUntil(function()
		return again.Done
	end, 60)
	local seconds = buyer:GetAttribute("BoostSeconds") or 0
	expect(
		again.Results[2] == Enum.ProductPurchaseDecision.PurchaseGranted and receiptSaved("boost-2"),
		"the next delivery confirms it once it is saved"
	)
	expect(
		thanks() == 2 and announced() == 2 and seconds > boost and seconds <= 2 * boost,
		string.format("without granting it or thanking for it again (%d s of boost)", seconds)
	)

	-- A buyer who leaves while the save is being retried: the delivery ends,
	-- and the save written as they leave holds the purchase.
	Runtime.DataStores.FailNext = 3
	local third = buy("boost-3")
	Runtime.Advance(1)
	Runtime.RemovePlayer(buyer)
	Runtime.AdvanceUntil(function()
		return third.Done
	end, 30)
	Runtime.Advance(30)
	expect(
		third.Done and third.Results[2] == Enum.ProductPurchaseDecision.NotProcessedYet and receiptSaved("boost-3"),
		"a buyer who leaves meanwhile ends the retries; their purchase is in the save written as they leave"
	)

	noUnexpectedWarnings("receipt_retries", { "Save for Buyer failed" })
	report("receipt_retries")
end)

scenario("pass_prompts", function()
	start({ TestIds = true })
	local stores = Runtime.DataStores.Stores
	stores[SAVE_STORE] = stores[SAVE_STORE] or {}
	local store = stores[SAVE_STORE]
	local market = Runtime.Game():GetService("MarketplaceService")
	local function lastCheck(userId: number): number
		local last = 0
		for _, call in Runtime.PassCalls do
			if call.UserId == userId then
				last = call.Time
			end
		end
		return last
	end
	-- When the background check will next ask Roblox about the player's passes
	-- (it repeats on a timer while some are unknown).
	local function nextCheck(userId: number): number
		local seen = lastCheck(userId)
		Runtime.AdvanceUntil(function()
			return lastCheck(userId) > seen + 5
		end, 120)
		local first = lastCheck(userId)
		Runtime.AdvanceUntil(function()
			return lastCheck(userId) > first + 5
		end, 120)
		local second = lastCheck(userId)
		return second + (second - first)
	end
	-- A player back after 12 hours away, once their offline earnings are paid.
	local function join(name: string, userId: number): any
		local now = Runtime.Epoch + math.floor(Runtime.Now())
		store["Player_" .. userId] = { Data = { Cash = 0, Owned = { A_Dropper1 = true }, LastSeen = now - 12 * 3600 } }
		local player = Runtime.AddPlayer({ Name = name, UserId = userId, Client = true })
		Runtime.AdvanceUntil(function()
			return #remotesTo(player, "OfflineEarnings") > 0
		end, 60)
		return player
	end
	-- Clicks the pass's price in the shop. True if that prompted the purchase.
	local function clickBuy(player: any, passKey: string): boolean
		Runtime.Click(menuButton(player, "Shop"))
		Runtime.Advance(0.5)
		local shop = panel(player, "Shop")
		local card = shop and shop:FindFirstChild(passKey, true)
		local price = card and findText(card, "R%$", "TextButton")
		if price then
			Runtime.Click(price)
		end
		Runtime.Advance(0.5)
		local prompt = Runtime.Prompts[#Runtime.Prompts]
		return price ~= nil and prompt ~= nil and prompt.Kind == "GamePass" and prompt.Id == TEST_IDS[passKey]
	end
	local function finished(player: any, passKey: string, purchased: boolean)
		Runtime.GetEvent(market, "PromptGamePassPurchaseFinished"):Fire(player, TEST_IDS[passKey], purchased)
	end
	-- Taps the price of each pass in turn, in the shop opened once (quicker
	-- than a prompt shows). True if each tap asked for its purchase prompt.
	local function clickBuys(player: any, keys: { string }): boolean
		Runtime.Click(menuButton(player, "Shop"))
		Runtime.Advance(0.5)
		local shop = panel(player, "Shop")
		local all = true
		for _, passKey in keys do
			local card = shop and shop:FindFirstChild(passKey, true)
			local price = card and findText(card, "R%$", "TextButton")
			local count = #Runtime.Prompts
			if price then
				Runtime.Click(price)
			end
			Runtime.Advance(0.2)
			local prompt = Runtime.Prompts[#Runtime.Prompts]
			all = all
				and price ~= nil
				and #Runtime.Prompts == count + 1
				and prompt.Kind == "GamePass"
				and prompt.Id == TEST_IDS[passKey]
		end
		return all
	end
	local function bankOf(player: any): number
		return plotOf(player):GetAttribute("Bank") or 0
	end

	-- Vera joins while Roblox can't check passes, so her offline earnings are
	-- paid at the free rate. Roblox comes back as she buys Night Shift, and
	-- the background check sees it while she is still reading the message.
	Runtime.PassOutageUntil = math.huge
	local vera = join("Vera", 2101)
	Runtime.Advance(nextCheck(2101) - 4 - Runtime.Now())
	Runtime.PassOutageUntil = 0
	local veraPrompted = clickBuy(vera, "NightShift")
	Runtime.OwnedPasses[2101] = { [TEST_IDS.NightShift] = true } -- she pressed Buy
	Runtime.Advance(6)
	local veraOn = vera:GetAttribute("Pass_NightShift") == true
	finished(vera, "NightShift", true)
	Runtime.Advance(10)
	expect(veraPrompted and veraOn, "(the background check sees Vera's new pass before the purchase event)")
	expect(
		notified(vera, "for your offline earnings") == 0,
		"offline earnings from before a pass was bought are not topped up for it"
	)
	expect(
		vera:GetAttribute("Pass_NightShift") == true and notified(vera, "Thank you! Night Shift is now active!") == 1,
		"the pass is on, and she is thanked once"
	)
	Runtime.RemovePlayer(vera)
	Runtime.PassOutageUntil = 0

	-- Otto joins while Roblox hangs on his Night Shift check. It answers after
	-- the 30 seconds the first round waits, just after he has bought the pass.
	local ottoJoined = Runtime.Now()
	Runtime.PassHangUntil[TEST_IDS.NightShift] = ottoJoined + 45
	local otto = join("Otto", 2102)
	Runtime.Advance(ottoJoined + 40 - Runtime.Now())
	local ottoPrompted = clickBuy(otto, "NightShift")
	Runtime.OwnedPasses[2102] = { [TEST_IDS.NightShift] = true }
	Runtime.Advance(ottoJoined + 48 - Runtime.Now())
	local ottoOn = otto:GetAttribute("Pass_NightShift") == true
	finished(otto, "NightShift", true)
	Runtime.Advance(10)
	expect(ottoPrompted and ottoOn, "(the slow first check sees Otto's new pass before the purchase event)")
	expect(
		notified(otto, "for your offline earnings") == 0
			and notified(otto, "Thank you! Night Shift is now active!") == 1,
		"the same when a slow first check sees the purchase"
	)
	Runtime.RemovePlayer(otto)
	Runtime.PassHangUntil = {}

	-- Walt has owned Night Shift for ages, but Roblox couldn't say so when he
	-- joined. He clicks Buy, and Roblox tells him he owns it already: his
	-- offline earnings are topped up for it then.
	Runtime.PassOutageUntil = math.huge
	Runtime.OwnedPasses[2103] = { [TEST_IDS.NightShift] = true }
	local walt = join("Walt", 2103)
	local waltOffline = remotesTo(walt, "OfflineEarnings")[1].Args[1]
	Runtime.Advance(nextCheck(2103) - 4 - Runtime.Now())
	Runtime.PassOutageUntil = 0
	local waltPrompted = clickBuy(walt, "NightShift")
	Runtime.Advance(6)
	local waltOn = walt:GetAttribute("Pass_NightShift") == true
	local waltWaited = notified(walt, "for your offline earnings") == 0
	local bank = plotOf(walt):GetAttribute("Bank") or 0
	finished(walt, "NightShift", false)
	Runtime.Advance(2)
	expect(waltPrompted and waltOn and waltWaited, "(Roblox answers about Walt's pass while his prompt is open)")
	expect(
		notified(walt, "for your offline earnings") == 1
			and (plotOf(walt):GetAttribute("Bank") or 0) > bank + waltOffline,
		"a pass owned before still tops up rewards once the prompt closes without a purchase"
	)
	expect(notified(walt, "Thank you!") == 0, "(and he isn't thanked for a purchase)")
	Runtime.RemovePlayer(walt)
	Runtime.PassOutageUntil = 0

	-- Wade has owned Night Shift for ages too, and closes Roblox's "you already
	-- own this" message straight away, while Roblox still can't check passes.
	-- When it answers later, his offline earnings are topped up.
	Runtime.PassOutageUntil = math.huge
	Runtime.OwnedPasses[2104] = { [TEST_IDS.NightShift] = true }
	local wade = join("Wade", 2104)
	local wadePrompted = clickBuy(wade, "NightShift")
	finished(wade, "NightShift", false)
	Runtime.Advance(2)
	local wadeWaited = notified(wade, "for your offline earnings") == 0
	Runtime.PassOutageUntil = 0
	Runtime.AdvanceUntil(function()
		return wade:GetAttribute("Pass_NightShift") == true
	end, 120)
	Runtime.Advance(2)
	expect(
		wadePrompted and wadeWaited and wade:GetAttribute("Pass_NightShift") == true,
		"(Wade's prompt closes before Roblox answers about his pass)"
	)
	expect(
		notified(wade, "for your offline earnings") == 1,
		"a pass owned before tops up rewards when Roblox answers after its prompt closed"
	)
	Runtime.RemovePlayer(wade)

	-- Xena has owned Night Shift for ages as well. She taps VIP's Buy and then
	-- Night Shift's before the first prompt shows, so Roblox shows only the VIP
	-- one. Roblox answers about Night Shift while it is open, and she closes it:
	-- her offline earnings are topped up for Night Shift then.
	Runtime.PassOutageUntil = math.huge
	Runtime.OwnedPasses[2105] = { [TEST_IDS.NightShift] = true }
	local xena = join("Xena", 2105)
	Runtime.Advance(nextCheck(2105) - 4 - Runtime.Now())
	Runtime.PassOutageUntil = 0
	local xenaPrompted = clickBuys(xena, { "VIP", "NightShift" })
	Runtime.Advance(6)
	local xenaHeld = xena:GetAttribute("Pass_NightShift") == true and notified(xena, "for your offline earnings") == 0
	finished(xena, "VIP", false)
	Runtime.Advance(2)
	expect(xenaPrompted and xenaHeld, "(Roblox answers about Xena's Night Shift while she has asked for two prompts)")
	expect(
		notified(xena, "for your offline earnings") == 1,
		"a pass owned before tops up rewards when Roblox showed another pass's prompt instead of its own"
	)
	Runtime.RemovePlayer(xena)

	-- Yara does the same, but closes the VIP prompt before Roblox answers.
	Runtime.PassOutageUntil = math.huge
	Runtime.OwnedPasses[2106] = { [TEST_IDS.NightShift] = true }
	local yara = join("Yara", 2106)
	Runtime.Advance(nextCheck(2106) - 4 - Runtime.Now())
	Runtime.PassOutageUntil = 0
	local yaraPrompted = clickBuys(yara, { "VIP", "NightShift" })
	finished(yara, "VIP", false)
	Runtime.Advance(6)
	expect(
		yaraPrompted and yara:GetAttribute("Pass_NightShift") == true,
		"(Roblox answers about Yara's Night Shift after the VIP prompt closed)"
	)
	expect(
		notified(yara, "for your offline earnings") == 1,
		"and the same when Roblox answers after the other prompt closed"
	)
	Runtime.RemovePlayer(yara)

	-- Uma owns no passes. She taps VIP's Buy and then Night Shift's while Roblox
	-- can't check passes, and closes the VIP prompt: the Night Shift prompt
	-- Roblox dropped pays nothing, and neither does Roblox's later answer.
	Runtime.PassOutageUntil = math.huge
	local uma = join("Uma", 2120)
	local umaPrompted = clickBuys(uma, { "VIP", "NightShift" })
	finished(uma, "VIP", false)
	Runtime.Advance(5)
	local umaEarly = notified(uma, "for your offline earnings")
	Runtime.PassOutageUntil = 0
	Runtime.Advance(130)
	expect(
		umaPrompted
			and umaEarly == 0
			and notified(uma, "for your offline earnings") == 0
			and uma:GetAttribute("Pass_NightShift") ~= true,
		"a dropped prompt for a pass not owned tops nothing up"
	)
	Runtime.RemovePlayer(uma)

	-- Zoe has owned Night Shift for ages too. She taps its Buy while a cash
	-- pack's prompt is still on its way, so Roblox drops the pass prompt.
	-- Roblox answers about Night Shift, then the cash pack's prompt closes.
	Runtime.PassOutageUntil = math.huge
	Runtime.OwnedPasses[2111] = { [TEST_IDS.NightShift] = true }
	local zoe = join("Zoe", 2111)
	Runtime.Advance(nextCheck(2111) - 4 - Runtime.Now())
	Runtime.PassOutageUntil = 0
	local zoePrompted = clickBuy(zoe, "NightShift")
	Runtime.Advance(6)
	local zoeHeld = zoe:GetAttribute("Pass_NightShift") == true and notified(zoe, "for your offline earnings") == 0
	Runtime.GetEvent(market, "PromptProductPurchaseFinished"):Fire(2111, 201, false)
	Runtime.Advance(2)
	expect(
		zoePrompted and zoeHeld,
		"(Roblox answers about Zoe's Night Shift while its prompt waits behind a cash pack's)"
	)
	expect(
		notified(zoe, "for your offline earnings") == 1,
		"a cash pack's prompt closing also tops up for a pass prompt Roblox dropped"
	)
	Runtime.RemovePlayer(zoe)

	-- Quinn buys VIP while Roblox can't check passes, then buys Night Shift.
	-- A repeated purchase event for VIP while the Night Shift prompt is open
	-- doesn't count as that prompt closing: his offline earnings from before
	-- he bought Night Shift are not topped up for it.
	Runtime.PassOutageUntil = math.huge
	local quinn = join("Quinn", 2112)
	local quinnVip = clickBuy(quinn, "VIP")
	Runtime.OwnedPasses[2112] = { [TEST_IDS.VIP] = true }
	finished(quinn, "VIP", true)
	Runtime.Advance(10)
	Runtime.Advance(nextCheck(2112) - 4 - Runtime.Now())
	Runtime.PassOutageUntil = 0
	local quinnNight = clickBuy(quinn, "NightShift")
	Runtime.OwnedPasses[2112] = { [TEST_IDS.VIP] = true, [TEST_IDS.NightShift] = true }
	finished(quinn, "VIP", true)
	Runtime.Advance(6)
	local quinnHeld = quinn:GetAttribute("Pass_NightShift") == true
		and notified(quinn, "for your offline earnings") == 0
	finished(quinn, "NightShift", true)
	Runtime.Advance(5)
	expect(
		quinnVip and quinnNight and quinnHeld,
		"(Roblox answers about Quinn's new Night Shift while its prompt is open)"
	)
	expect(
		notified(quinn, "for your offline earnings") == 0
			and notified(quinn, "Thank you! Night Shift is now active!") == 1,
		"a repeated purchase event for another pass doesn't release a prompt's answer"
	)
	Runtime.RemovePlayer(quinn)

	-- Yuri has owned Night Shift for ages too. Roblox answers while its "you
	-- already own this" message is open, and he leaves without closing it: the
	-- top-up is in his save.
	Runtime.PassOutageUntil = math.huge
	Runtime.OwnedPasses[2107] = { [TEST_IDS.NightShift] = true }
	local yuri = join("Yuri", 2107)
	local yuriOffline = remotesTo(yuri, "OfflineEarnings")[1].Args[1]
	Runtime.Advance(nextCheck(2107) - 4 - Runtime.Now())
	Runtime.PassOutageUntil = 0
	local yuriPrompted = clickBuy(yuri, "NightShift")
	Runtime.Advance(6)
	local yuriHeld = yuri:GetAttribute("Pass_NightShift") == true and notified(yuri, "for your offline earnings") == 0
	local yuriBank = bankOf(yuri)
	Runtime.RemovePlayer(yuri)
	Runtime.Advance(5)
	local yuriSave = savedData(2107)
	local yuriSaved = yuriSave and yuriSave.Data.Bank or 0
	expect(yuriPrompted and yuriHeld, "(Roblox answers about Yuri's pass while his prompt is open)")
	expect(
		yuriSaved >= yuriBank + 10 * yuriOffline,
		string.format(
			"a top-up held for a prompt still open when the player leaves is saved (bank %d, saved %d)",
			yuriBank,
			yuriSaved
		)
	)

	-- Hal has owned 2x Cash for ages. Roblox answers about it while he has the
	-- Night Shift prompt open: that answer isn't held for the prompt.
	Runtime.PassOutageUntil = math.huge
	Runtime.OwnedPasses[2108] = { [TEST_IDS.DoubleCash] = true }
	local hal = join("Hal", 2108)
	Runtime.Advance(nextCheck(2108) - 4 - Runtime.Now())
	Runtime.PassOutageUntil = 0
	local halPrompted = clickBuy(hal, "NightShift")
	Runtime.Advance(6)
	expect(
		halPrompted and hal:GetAttribute("Pass_DoubleCash") == true,
		"(Roblox answers about Hal's 2x Cash while his Night Shift prompt is open)"
	)
	expect(
		notified(hal, "for your offline earnings") == 1,
		"an answer about another pass isn't held for an open prompt"
	)
	finished(hal, "NightShift", false)
	Runtime.Advance(2)
	expect(notified(hal, "for your offline earnings") == 1, "(and closing that prompt adds nothing)")
	Runtime.RemovePlayer(hal)

	-- Cleo owns no passes. While Roblox can't check them she closes the 2x
	-- Cash prompt without buying, and prompts for the other passes close too,
	-- opened without the shop (an exploit can open prompts itself). Nothing is
	-- topped up, then or once Roblox answers.
	Runtime.PassOutageUntil = math.huge
	local cleo = join("Cleo", 2109)
	local cleoPrompted = clickBuy(cleo, "DoubleCash")
	finished(cleo, "DoubleCash", false)
	for _, key in { "VIP", "TurboDroppers", "NightShift" } do
		finished(cleo, key, false)
	end
	Runtime.Advance(5)
	local cleoEarly = notified(cleo, "now that your passes are on")
	Runtime.PassOutageUntil = 0
	Runtime.Advance(130)
	expect(cleoPrompted, "(Cleo opens a pass prompt while Roblox can't check passes)")
	expect(
		cleoEarly == 0 and notified(cleo, "now that your passes are on") == 0,
		"closing pass prompts without buying tops nothing up (" .. notified(cleo, "now that your passes are on") .. ")"
	)
	-- Junk sent as PromptingPass is ignored.
	local promptingPass = Runtime.Game().ReplicatedStorage.Remotes.PromptingPass
	for _, value in { 1, true, {}, "__index", "NotAPass", string.rep("x", 1000) } do
		Runtime.Spawn(function()
			promptingPass:FireServer(value)
		end, Runtime.Clients[cleo])
	end
	Runtime.Spawn(function()
		promptingPass:FireServer()
	end, Runtime.Clients[cleo])
	Runtime.Advance(2)
	Runtime.RemovePlayer(cleo)

	-- How many times the whole server was told that the player bought a pass.
	local function announcedBuying(player: any): number
		local count = 0
		for _, entry in remotesTo(player, "Announce") do
			local text = tostring(entry.Args[1])
			if string.find(text, player.Name, 1, true) and string.find(text, "bought", 1, true) then
				count += 1
			end
		end
		return count
	end

	-- Ann buys 2x Cash while Roblox can't check passes, and claims her daily
	-- reward while the purchase is still being confirmed. Roblox can't be
	-- reached, so her report is trusted: the pass is on and she is thanked.
	-- The reward is topped up for 2x Cash, and the server is told, only once
	-- Roblox is back and confirms the purchase (a report can be faked).
	Runtime.PassOutageUntil = math.huge
	store["Player_2110"] = { Data = { Cash = 0, Owned = SMALL_FACTORY } }
	local ann = Runtime.AddPlayer({ Name = "Ann", UserId = 2110 })
	Runtime.AdvanceUntil(function()
		return ann:GetAttribute("DataLoaded") == true
	end, 30)
	Runtime.Advance(40)
	Runtime.OwnedPasses[2110] = { [TEST_IDS.DoubleCash] = true }
	finished(ann, "DoubleCash", true)
	Runtime.Advance(1)
	local remotes = Runtime.Game().ReplicatedStorage.Remotes
	local annBefore = cash(ann)
	local claimed = Runtime.Await(function()
		return remotes.ClaimDaily.OnServerInvoke(ann)
	end, 5)
	local annPaid = cash(ann) - annBefore
	local annWaited = ann:GetAttribute("Pass_DoubleCash") ~= true
	Runtime.Advance(10)
	expect(claimed and annPaid > 0 and annWaited, "(Ann claims her daily reward before her new 2x Cash is confirmed)")
	expect(
		ann:GetAttribute("Pass_DoubleCash") == true
			and notified(ann, "Thank you! 2x Cash is now active!") == 1
			and notified(ann, "for your daily reward") == 0
			and cash(ann) - annBefore == annPaid
			and announcedBuying(ann) == 0,
		"a purchase reported while Roblox can't be reached is on at once, but tops up nothing and isn't announced yet"
	)
	Runtime.PassOutageUntil = 0
	Runtime.Advance(70) -- past the next background check
	expect(
		ann:GetAttribute("Pass_DoubleCash") == true
			and notified(ann, "for your daily reward") == 1
			and cash(ann) - annBefore >= 2 * annPaid - 1
			and notified(ann, "Thank you! 2x Cash is now active!") == 1
			and announcedBuying(ann) == 1,
		string.format(
			"a reward claimed while a purchase is being confirmed is topped up for it once Roblox confirms it (paid %d, now %d)",
			annPaid,
			cash(ann) - annBefore
		)
	)
	Runtime.RemovePlayer(ann)
	Runtime.PassOutageUntil = math.huge

	-- Abe does the same, and Roblox reports his purchase again while it is
	-- still being confirmed: his reward is still topped up, and he is thanked
	-- once.
	store["Player_2113"] = { Data = { Cash = 0, Owned = SMALL_FACTORY } }
	local abe = Runtime.AddPlayer({ Name = "Abe", UserId = 2113 })
	Runtime.AdvanceUntil(function()
		return abe:GetAttribute("DataLoaded") == true
	end, 30)
	Runtime.Advance(40)
	Runtime.OwnedPasses[2113] = { [TEST_IDS.DoubleCash] = true }
	finished(abe, "DoubleCash", true)
	Runtime.Advance(1)
	local abeBefore = cash(abe)
	local abeClaimed = Runtime.Await(function()
		return remotes.ClaimDaily.OnServerInvoke(abe)
	end, 5)
	local abePaid = cash(abe) - abeBefore
	Runtime.Advance(0.5)
	local abeWaited = abe:GetAttribute("Pass_DoubleCash") ~= true
	finished(abe, "DoubleCash", true)
	Runtime.Advance(10)
	finished(abe, "DoubleCash", true) -- and once more after it was trusted
	Runtime.PassOutageUntil = 0
	Runtime.Advance(70)
	expect(abeClaimed and abePaid > 0 and abeWaited, "(Abe's purchase is reported again while it is being confirmed)")
	expect(
		abe:GetAttribute("Pass_DoubleCash") == true
			and notified(abe, "for your daily reward") == 1
			and cash(abe) - abeBefore >= 2 * abePaid - 1
			and notified(abe, "Thank you! 2x Cash is now active!") == 1
			and announcedBuying(abe) == 1,
		string.format(
			"a purchase reported twice still tops up a reward claimed meanwhile, once (paid %d, now %d)",
			abePaid,
			cash(abe) - abeBefore
		)
	)
	Runtime.RemovePlayer(abe)
	Runtime.PassOutageUntil = 0

	-- Ivy has owned Auto Collect for ages. Back after 12 hours, her offline
	-- earnings go into her factory's bank and Auto Collect puts them in her
	-- cash: analytics reports them once, as Auto Collect.
	Runtime.OwnedPasses[2131] = { [TEST_IDS.AutoCollect] = true }
	local ivy = join("Ivy", 2131)
	local ivyOffline = remotesTo(ivy, "OfflineEarnings")[1].Args[1]
	Runtime.Advance(10)
	local ivySwept = ivy:GetAttribute("Pass_AutoCollect") == true and bankOf(ivy) == 0
	Runtime.RemovePlayer(ivy)
	Runtime.Advance(2)
	local ivySave = savedData(2131)
	local ivyCash = ivySave and ivySave.Data.Cash or 0
	local ivyFlows, ivyIn, ivyOut = cashFlowsOf(ivy)
	expect(ivySwept and ivyOffline >= 1, "(Auto Collect empties Ivy's bank)")
	expect(
		(ivyFlows["+Gameplay/AutoCollect"] or 0) >= ivyOffline and math.abs(ivyIn - ivyOut - ivyCash) < 1,
		string.format(
			"offline earnings Auto Collect collects are reported once (%d paid; %d in - %d out, %d saved)",
			ivyOffline,
			ivyIn,
			ivyOut,
			ivyCash
		)
	)

	-- Zed has owned 2x Cash for ages. He claims his daily reward while Roblox
	-- can't check passes (paid at 1x; the rest waits for 2x Cash), and Roblox
	-- answers while his 2x Cash prompt is open. He leaves without closing it,
	-- so the rest is paid into his leave-save: analytics reports every dollar
	-- he got, whichever order Roblox runs the PlayerRemoving handlers in, and
	-- when it runs them once he's out of Players (deferred events).
	for i, order in { "connected", "reversed", "rotated", "deferred" } do
		local userId = 2131 + i
		Runtime.PassOutageUntil = math.huge
		Runtime.OwnedPasses[userId] = { [TEST_IDS.DoubleCash] = true }
		local zed = join("Zed" .. i, userId)
		local zedBefore = cash(zed)
		local zedClaimed = Runtime.Await(function()
			return remotes.ClaimDaily.OnServerInvoke(zed)
		end, 5)
		local zedPaid = cash(zed) - zedBefore
		Runtime.Advance(nextCheck(userId) - 4 - Runtime.Now())
		Runtime.PassOutageUntil = 0
		local zedPrompted = clickBuy(zed, "DoubleCash")
		Runtime.Advance(6)
		local zedHeld = zed:GetAttribute("Pass_DoubleCash") == true and notified(zed, "for your daily reward") == 0
		Runtime.ReverseHandlers = order == "reversed"
		Runtime.RotateHandlers = order == "rotated"
		Runtime.DeferredLeave = order == "deferred"
		Runtime.RemovePlayer(zed)
		Runtime.ReverseHandlers = false
		Runtime.RotateHandlers = false
		Runtime.DeferredLeave = false
		Runtime.Advance(5)
		local zedSave = savedData(userId)
		local zedSaved = zedSave and zedSave.Data.Cash or 0
		local _, zedIn, zedOut = cashFlowsOf(zed)
		expect(
			zedClaimed and zedPaid > 0 and zedPrompted and zedHeld,
			"(Roblox answers about Zed's 2x Cash while its prompt is open: " .. order .. ")"
		)
		expect(
			zedSaved >= zedBefore + 2 * zedPaid - 1 and math.abs(zedIn - zedOut - zedSaved) < 1,
			string.format(
				"cash paid as a player leaves is reported (handlers %s: %d in - %d out, %d saved)",
				order,
				zedIn,
				zedOut,
				zedSaved
			)
		)
	end

	-- Bo buys 2x Cash just after joining, while Roblox is slow to answer about
	-- it, and claims his daily reward. Roblox's first answer comes while the
	-- purchase is being confirmed and is from before it ("not owned"): his
	-- reward still waits for the purchase, and is topped up once it is
	-- confirmed (and the late answer isn't taken for a wrong pass Id).
	store["Player_2114"] = { Data = { Cash = 0, Owned = SMALL_FACTORY } }
	local boJoined = Runtime.Now()
	Runtime.PassHangUntil[TEST_IDS.DoubleCash] = boJoined + 8
	local bo = Runtime.AddPlayer({ Name = "Bo", UserId = 2114 })
	Runtime.AdvanceUntil(function()
		return bo:GetAttribute("DataLoaded") == true
	end, 30)
	Runtime.Advance(boJoined + 3 - Runtime.Now())
	finished(bo, "DoubleCash", true)
	Runtime.Advance(1)
	local boBefore = cash(bo)
	local boClaim = Runtime.Spawn(function()
		return remotes.ClaimDaily.OnServerInvoke(bo)
	end)
	Runtime.Advance(boJoined + 9 - Runtime.Now())
	Runtime.OwnedPasses[2114] = { [TEST_IDS.DoubleCash] = true }
	local boPaid = cash(bo) - boBefore
	local boWaited = bo:GetAttribute("Pass_DoubleCash") ~= true
	Runtime.Advance(10)
	Runtime.PassHangUntil = {}
	expect(
		boClaim.Done and boClaim.Results[1] == true and boClaim.Results[2] and boPaid > 0 and boWaited,
		"(Roblox's answer from before Bo's purchase comes while it is being confirmed)"
	)
	expect(
		bo:GetAttribute("Pass_DoubleCash") == true
			and notified(bo, "for your daily reward") == 1
			and cash(bo) - boBefore >= 2 * boPaid - 1,
		string.format(
			"an answer from before a purchase doesn't cancel the top-up for a reward claimed meanwhile (paid %d, now %d)",
			boPaid,
			cash(bo) - boBefore
		)
	)
	Runtime.RemovePlayer(bo)

	-- Purchases Roblox is slow to show. Cal, Dot, Dee and Eve joined when
	-- Roblox could say which passes they own (none), and their 2x Cash
	-- purchases are reported at the same moment. Roblox never shows Dot's:
	-- one confirmation gives up, and she is told. The others' purchases are
	-- reported again while they are being confirmed, so each is checked once
	-- more. Roblox shows Cal's only after the first confirmation gave up: his
	-- pass still turns on, with thanks and no "could not confirm" message.
	-- Roblox never shows Dee's: after the second look it isn't checked any
	-- more, and she is told. Eve's is reported a third time during the second
	-- look, and Roblox shows it only after that: a purchase reported again
	-- gets one more look, not more, so she is told too. Reported once more,
	-- her purchase is confirmed afresh and her pass turns on.
	local function callsSince(userId: number, since: number): number
		local count = 0
		for _, call in Runtime.PassCalls do
			if call.UserId == userId and call.Time >= since then
				count += 1
			end
		end
		return count
	end
	local NOT_CONFIRMED = "We could not confirm your"
	-- (Without the game running on their devices: the simulated players share
	-- one Workspace, and their slime visuals would get in each other's way.)
	local function joinServerOnly(name: string, userId: number): any
		store["Player_" .. userId] = { Data = { Cash = 0, Owned = { A_Dropper1 = true } } }
		local player = Runtime.AddPlayer({ Name = name, UserId = userId })
		Runtime.AdvanceUntil(function()
			return player:GetAttribute("DataLoaded") == true
		end, 30)
		return player
	end
	local cal = joinServerOnly("Cal", 2115)
	local dot = joinServerOnly("Dot", 2121)
	local dee = joinServerOnly("Dee", 2116)
	local eve = joinServerOnly("Eve", 2117)
	Runtime.Advance(5)
	local slowBought = Runtime.Now()
	for _, buyer in { cal, dot, dee, eve } do
		finished(buyer, "DoubleCash", true)
	end
	Runtime.Advance(1.5)
	for _, buyer in { cal, dee, eve } do
		finished(buyer, "DoubleCash", true)
	end
	Runtime.AdvanceUntil(function()
		return notified(dot, NOT_CONFIRMED) > 0
	end, 60)
	Runtime.Advance(0.5)
	local calEarly = cal:GetAttribute("Pass_DoubleCash") ~= true and notified(dot, NOT_CONFIRMED) == 1
	Runtime.OwnedPasses[2115] = { [TEST_IDS.DoubleCash] = true }
	finished(eve, "DoubleCash", true)
	Runtime.AdvanceUntil(function()
		return notified(dee, NOT_CONFIRMED) > 0
	end, 60)
	Runtime.Advance(0.5)
	local eveEarly = eve:GetAttribute("Pass_DoubleCash") ~= true and notified(dee, NOT_CONFIRMED) == 1
	local eveTold = notified(eve, NOT_CONFIRMED) == 1
	Runtime.OwnedPasses[2117] = { [TEST_IDS.DoubleCash] = true }
	finished(eve, "DoubleCash", true)
	Runtime.Advance(30)
	local deeCalls = callsSince(2116, slowBought)
	Runtime.Advance(60)
	expect(calEarly, "(Roblox shows Cal's purchase only after one confirmation has given up)")
	expect(eveEarly, "(and Eve's only after two have)")
	expect(
		dot:GetAttribute("Pass_DoubleCash") ~= true
			and notified(dot, NOT_CONFIRMED) == 1
			and notified(dot, "Thank you!") == 0,
		"a purchase Roblox doesn't show isn't turned on, and the player is told"
	)
	expect(
		cal:GetAttribute("Pass_DoubleCash") == true
			and notified(cal, "Thank you! 2x Cash is now active!") == 1
			and notified(cal, NOT_CONFIRMED) == 0,
		"a purchase Roblox is slow to show still turns on when it was reported again meanwhile"
	)
	expect(
		dee:GetAttribute("Pass_DoubleCash") ~= true
			and deeCalls > callsSince(2121, slowBought)
			and callsSince(2116, slowBought) <= deeCalls + 1
			and notified(dee, NOT_CONFIRMED) == 1
			and notified(dee, "Thank you!") == 0,
		string.format(
			"a purchase reported twice that Roblox never shows is checked once more, then only once a minute in the background (%d checks, then %d)",
			deeCalls,
			callsSince(2116, slowBought)
		)
	)
	expect(
		eveTold
			and eve:GetAttribute("Pass_DoubleCash") == true
			and notified(eve, "Thank you! 2x Cash is now active!") == 1
			and notified(eve, NOT_CONFIRMED) == 1,
		"a purchase gets one more look however often it is reported meanwhile, and is confirmed afresh when reported after that"
	)
	for _, buyer in { cal, dot, dee, eve } do
		Runtime.RemovePlayer(buyer)
	end

	-- Flo buys 2x Cash when Roblox has already said she owns no passes, and
	-- claims her daily reward while the purchase is being confirmed (Roblox
	-- is a moment slow to show it). Once it is confirmed, the reward is
	-- topped up for 2x Cash.
	store["Player_2118"] = { Data = { Cash = 0, Owned = SMALL_FACTORY } }
	local flo = Runtime.AddPlayer({ Name = "Flo", UserId = 2118 })
	Runtime.AdvanceUntil(function()
		return flo:GetAttribute("DataLoaded") == true
	end, 30)
	Runtime.Advance(40)
	finished(flo, "DoubleCash", true)
	Runtime.Advance(1)
	local floBefore = cash(flo)
	local floClaimed = Runtime.Await(function()
		return remotes.ClaimDaily.OnServerInvoke(flo)
	end, 5)
	local floPaid = cash(flo) - floBefore
	local floWaited = flo:GetAttribute("Pass_DoubleCash") ~= true
	Runtime.OwnedPasses[2118] = { [TEST_IDS.DoubleCash] = true }
	Runtime.Advance(15)
	expect(
		floClaimed and floPaid > 0 and floWaited,
		"(Flo claims her daily reward while her purchase is being confirmed)"
	)
	expect(
		flo:GetAttribute("Pass_DoubleCash") == true
			and notified(flo, "for your daily reward") == 1
			and cash(flo) - floBefore >= 2 * floPaid - 1,
		string.format(
			"a reward claimed while a purchase is being confirmed is topped up for it, passes known or not (paid %d, now %d)",
			floPaid,
			cash(flo) - floBefore
		)
	)
	Runtime.RemovePlayer(flo)

	-- Gil joins while Roblox can't check passes. Roblox is back when he buys
	-- 2x Cash and claims his daily reward, but slow to show the purchase: the
	-- confirmation gives up. Roblox then shows the purchase and reports it
	-- again: his pass turns on, with thanks, but the reward stays as it was
	-- paid. (A faked report followed by a real purchase would look the same,
	-- and that reward would be from before the purchase.)
	Runtime.PassOutageUntil = math.huge
	store["Player_2119"] = { Data = { Cash = 0, Owned = SMALL_FACTORY } }
	local gil = Runtime.AddPlayer({ Name = "Gil", UserId = 2119 })
	Runtime.AdvanceUntil(function()
		return notified(gil, "Roblox is slow right now") > 0
	end, 60)
	-- Just after a background pass check (the next one is a minute away).
	Runtime.Advance(nextCheck(2119) + 1 - Runtime.Now())
	Runtime.PassOutageUntil = 0
	finished(gil, "DoubleCash", true)
	Runtime.Advance(2)
	local gilBefore = cash(gil)
	local gilClaimed = Runtime.Await(function()
		return remotes.ClaimDaily.OnServerInvoke(gil)
	end, 5)
	local gilPaid = cash(gil) - gilBefore
	Runtime.AdvanceUntil(function()
		return notified(gil, NOT_CONFIRMED) > 0
	end, 60)
	Runtime.Advance(0.5)
	local gilWaited = gil:GetAttribute("Pass_DoubleCash") ~= true and notified(gil, "for your daily reward") == 0
	Runtime.OwnedPasses[2119] = { [TEST_IDS.DoubleCash] = true }
	finished(gil, "DoubleCash", true)
	Runtime.Advance(70) -- past the next background check too
	expect(
		gilClaimed and gilPaid > 0 and gilWaited,
		"(Gil's purchase is reported again after its confirmation gave up)"
	)
	expect(
		gil:GetAttribute("Pass_DoubleCash") == true
			and notified(gil, "Thank you! 2x Cash is now active!") == 1
			and notified(gil, "for your daily reward") == 0
			and cash(gil) - gilBefore == gilPaid,
		string.format(
			"a purchase reported again after its confirmation gave up turns the pass on, without topping up rewards paid during that confirmation (paid %d, now %d)",
			gilPaid,
			cash(gil) - gilBefore
		)
	)
	Runtime.RemovePlayer(gil)

	-- Faked purchase reports. Kip, back after 12 hours, fakes a Night Shift
	-- purchase report the moment he joins (an exploit can send one), so his
	-- offline earnings are paid while it is being confirmed. Roblox shows no
	-- purchase, and he is told. When he then really buys Night Shift, his
	-- offline earnings (from before that purchase) are not topped up for it.
	local function joinFaking(name: string, userId: number, passKey: string): any
		local now = Runtime.Epoch + math.floor(Runtime.Now())
		store["Player_" .. userId] = { Data = { Cash = 0, Owned = { A_Dropper1 = true }, LastSeen = now - 12 * 3600 } }
		local player = Runtime.AddPlayer({ Name = name, UserId = userId })
		finished(player, passKey, true) -- before Roblox has answered about any pass
		Runtime.AdvanceUntil(function()
			return #remotesTo(player, "OfflineEarnings") > 0
		end, 60)
		return player
	end
	local kip = joinFaking("Kip", 2122, "NightShift")
	local kipOffline = remotesTo(kip, "OfflineEarnings")[1].Args[1]
	local kipEarly = notified(kip, NOT_CONFIRMED) == 0
	Runtime.AdvanceUntil(function()
		return notified(kip, NOT_CONFIRMED) > 0
	end, 60)
	Runtime.Advance(3)
	local kipTold = notified(kip, NOT_CONFIRMED) == 1 and kip:GetAttribute("Pass_NightShift") ~= true
	local kipBank = bankOf(kip)
	Runtime.OwnedPasses[2122] = { [TEST_IDS.NightShift] = true }
	finished(kip, "NightShift", true)
	Runtime.Advance(10)
	expect(
		kipOffline > 0 and kipEarly and kipTold,
		"(Kip's offline earnings are paid while his faked report is being confirmed, and it isn't)"
	)
	expect(
		kip:GetAttribute("Pass_NightShift") == true
			and notified(kip, "Thank you! Night Shift is now active!") == 1
			and notified(kip, "for your offline earnings") == 0
			and bankOf(kip) < kipBank + kipOffline,
		string.format(
			"a real purchase after a faked report doesn't top up rewards paid while that report was being confirmed (offline %d, bank %d, now %d)",
			kipOffline,
			kipBank,
			bankOf(kip)
		)
	)
	Runtime.RemovePlayer(kip)

	-- Lux does the same, and sends the faked report again every 4 seconds. A
	-- confirmation gets one more look however often the purchase is reported
	-- meanwhile, so it gives up, and reports are then ignored for a minute. A
	-- minute later his real purchase turns on with the next background check,
	-- and doesn't top up his offline earnings either.
	local lux = joinFaking("Lux", 2123, "NightShift")
	local luxOffline = remotesTo(lux, "OfflineEarnings")[1].Args[1]
	for _ = 1, 15 do
		Runtime.Advance(4)
		finished(lux, "NightShift", true)
	end
	local luxTold = notified(lux, NOT_CONFIRMED)
	local luxBank = bankOf(lux)
	Runtime.OwnedPasses[2123] = { [TEST_IDS.NightShift] = true }
	finished(lux, "NightShift", true)
	Runtime.Advance(70)
	expect(
		luxOffline > 0 and luxTold == 1,
		string.format("(Lux's faked reports aren't confirmed: told %d times)", luxTold)
	)
	expect(
		lux:GetAttribute("Pass_NightShift") == true
			and notified(lux, "Thank you! Night Shift is now active!") == 1
			and notified(lux, "for your offline earnings") == 0
			and bankOf(lux) < luxBank + luxOffline,
		string.format(
			"repeating a faked report doesn't keep rewards waiting for a real purchase (offline %d, bank %d, now %d)",
			luxOffline,
			luxBank,
			bankOf(lux)
		)
	)
	Runtime.RemovePlayer(lux)

	-- Pip joins while Roblox can answer, so it has said he owns no passes when
	-- he fakes a 2x Cash purchase report. He claims his daily reward while it
	-- is being confirmed; it isn't, and he is told. When he then really buys
	-- 2x Cash, that reward (from before the purchase) isn't topped up.
	store["Player_2126"] = { Data = { Cash = 0, Owned = SMALL_FACTORY } }
	local pip = Runtime.AddPlayer({ Name = "Pip", UserId = 2126 })
	Runtime.AdvanceUntil(function()
		return pip:GetAttribute("DataLoaded") == true
	end, 30)
	Runtime.Advance(5)
	local pipAnswered = callsSince(2126, 0)
	finished(pip, "DoubleCash", true)
	Runtime.Advance(1)
	local pipBefore = cash(pip)
	local pipClaimed = Runtime.Await(function()
		return remotes.ClaimDaily.OnServerInvoke(pip)
	end, 5)
	local pipPaid = cash(pip) - pipBefore
	local pipEarly = notified(pip, NOT_CONFIRMED) == 0
	Runtime.AdvanceUntil(function()
		return notified(pip, NOT_CONFIRMED) > 0
	end, 60)
	Runtime.Advance(5)
	Runtime.OwnedPasses[2126] = { [TEST_IDS.DoubleCash] = true }
	finished(pip, "DoubleCash", true)
	Runtime.Advance(15)
	expect(
		pipAnswered == 5 and pipClaimed and pipPaid > 0 and pipEarly,
		"(Roblox has answered about Pip's passes; he claims his daily reward while his faked report is being confirmed)"
	)
	expect(
		pip:GetAttribute("Pass_DoubleCash") == true
			and notified(pip, "Thank you! 2x Cash is now active!") == 1
			and notified(pip, NOT_CONFIRMED) == 1
			and notified(pip, "for your daily reward") == 0
			and cash(pip) - pipBefore == pipPaid,
		string.format(
			"a real purchase after a faked report doesn't top up rewards paid while that report was being confirmed, passes known or not (paid %d, now %d)",
			pipPaid,
			cash(pip) - pipBefore
		)
	)
	Runtime.RemovePlayer(pip)

	-- Mo fakes a 2x Cash purchase report the moment he joins. Roblox shows no
	-- purchase, which settles 2x Cash for this session: the daily reward he
	-- claims next doesn't wait on it, so buying the pass on the game's web
	-- page then doesn't top that reward up.
	store["Player_2124"] = { Data = { Cash = 0, Owned = SMALL_FACTORY } }
	local mo = Runtime.AddPlayer({ Name = "Mo", UserId = 2124 })
	finished(mo, "DoubleCash", true) -- before Roblox has answered about any pass
	Runtime.AdvanceUntil(function()
		return notified(mo, NOT_CONFIRMED) > 0
	end, 60)
	local moBefore = cash(mo)
	local moClaimed = Runtime.Await(function()
		return remotes.ClaimDaily.OnServerInvoke(mo)
	end, 5)
	local moPaid = cash(mo) - moBefore
	Runtime.OwnedPasses[2124] = { [TEST_IDS.DoubleCash] = true } -- bought on the web page
	Runtime.Advance(130)
	expect(moClaimed and moPaid > 0, "(Mo claims his daily reward after his faked report wasn't confirmed)")
	expect(
		notified(mo, "for your daily reward") == 0 and cash(mo) - moBefore == moPaid,
		string.format(
			"a reward claimed after a faked report wasn't confirmed isn't topped up for a later purchase (paid %d, now %d)",
			moPaid,
			cash(mo) - moBefore
		)
	)
	Runtime.RemovePlayer(mo)

	-- Nell fakes a 2x Cash purchase report just as Roblox has trouble: of the
	-- three requests asking it about the purchase, the first fails and the
	-- other two say "not owned". Roblox could be reached, so the report isn't
	-- trusted. She fakes it again a good minute later (sooner, the report
	-- would be ignored), and this time the first two requests say "not owned"
	-- and the third fails: not trusted either.
	store["Player_2125"] = { Data = { Cash = 0, Owned = { A_Dropper1 = true } } }
	local nell = Runtime.AddPlayer({ Name = "Nell", UserId = 2125 })
	Runtime.AdvanceUntil(function()
		return nell:GetAttribute("DataLoaded") == true
	end, 30)
	Runtime.Advance(2)
	local nellFaked = Runtime.Now()
	Runtime.PassOutageUntil = nellFaked + 1 -- the first request (answered after 0.1 s) fails
	finished(nell, "DoubleCash", true)
	Runtime.Advance(15)
	Runtime.PassOutageUntil = 0
	local nellFirst = callsSince(2125, nellFaked)
	expect(nellFirst == 3, string.format("(Roblox is asked about Nell's purchase 3 times: %d)", nellFirst))
	expect(
		nell:GetAttribute("Pass_DoubleCash") ~= true
			and notified(nell, NOT_CONFIRMED) == 1
			and notified(nell, "Thank you!") == 0,
		"a faked report isn't trusted because Roblox's first answer failed, when the others say the pass isn't owned"
	)
	Runtime.Advance(60)
	local nellAgain = Runtime.Now()
	finished(nell, "DoubleCash", true)
	Runtime.Advance(5) -- after the second request (asked at about +2 s) is answered
	Runtime.PassOutageUntil = nellAgain + 8 -- so the third (asked at about +6 s) fails
	Runtime.Advance(10)
	Runtime.PassOutageUntil = 0
	local nellSecond = callsSince(2125, nellAgain)
	expect(nellSecond == 3, string.format("(Roblox is asked about Nell's second report 3 times: %d)", nellSecond))
	expect(
		nell:GetAttribute("Pass_DoubleCash") ~= true
			and notified(nell, NOT_CONFIRMED) == 2
			and notified(nell, "Thank you!") == 0,
		"nor because its last answer failed, after it said the pass isn't owned"
	)
	Runtime.RemovePlayer(nell)

	noUnexpectedWarnings("pass_prompts", {
		"Could not check pass",
		"Could not confirm pass DoubleCash for Dot",
		"Could not confirm pass DoubleCash for Dee",
		"Could not confirm pass DoubleCash for Eve",
		"Could not confirm pass DoubleCash for Gil",
		"Could not confirm pass NightShift for Kip",
		"Could not confirm pass NightShift for Lux",
		"Could not confirm pass DoubleCash for Pip",
		"Could not confirm pass DoubleCash for Mo",
		"Could not confirm pass DoubleCash for Nell",
	})
	report("pass_prompts")
end)

scenario("rewards", function()
	-- Rewards for coming back: sized from the player's best factory and their
	-- next rebirth, and what they are worth when Roblox answers late.
	start({ TestIds = true, GroupId = 555, FrameTime = 0.1 })
	local game = Runtime.Game()
	local remotes = game.ReplicatedStorage.Remotes
	local shared = game.ReplicatedStorage.Shared
	local Catalog = Runtime.Require(shared.Catalog)
	local Format = Runtime.Require(shared.Format)
	local Logic = Runtime.Require(shared.Logic)
	local DataService = Runtime.Require(game.ServerScriptService.Server.Services.DataService)
	local stores = Runtime.DataStores.Stores
	stores[SAVE_STORE] = stores[SAVE_STORE] or {}
	local store = stores[SAVE_STORE]
	local function now(): number
		return Runtime.Epoch + math.floor(Runtime.Now())
	end
	local function invoke(name: string, player: any, ...: any): (any, any)
		local args = table.pack(...)
		return Runtime.Await(function()
			return remotes[name].OnServerInvoke(player, table.unpack(args, 1, args.n))
		end, 5)
	end
	local function loaded(player: any)
		Runtime.AdvanceUntil(function()
			return player:GetAttribute("DataLoaded") == true
		end, 5)
	end
	local function fullFactory(rebirths: number): { [string]: boolean }
		local owned = {}
		for _, item in Catalog.Items do
			if item.MinRebirth <= rebirths then
				owned[item.Id] = true
			end
		end
		return owned
	end
	local function awayFor(player: any): number
		return DataService.GetLoadedAt(player) - DataService.GetLastSeenAtLoad(player)
	end

	-- Rae rebirthed and left: the natural place to stop. Her new factory makes
	-- nothing yet. Back the next day, her offline earnings and daily reward
	-- are sized from the factory she had, as shares of her next rebirth.
	store["Player_4201"] = {
		Data = {
			Cash = 0,
			Rebirths = 2,
			LastFactory = fullFactory(1),
			LastSeen = now() - 16 * 3600,
			DailyStreak = 1,
			LastDailyClaim = now() - 21 * 3600,
		},
	}
	local rae = Runtime.AddPlayer({ Name = "Rae", UserId = 4201, Client = true })
	Runtime.Advance(8)
	local raeData = DataService.Get(rae)
	local price = Logic.RebirthPrice(2)
	local raeIncome = Logic.ReturnIncome(raeData, Logic.NewContext())
	expect(
		(rae:GetAttribute("Income") or 0) == 0 and raeIncome > 0,
		"(Rae's new factory makes nothing yet; her last one did)"
	)
	local raeOffline = remotesTo(rae, "OfflineEarnings")
	local raeAmount = if raeOffline[1] then raeOffline[1].Args[1] else 0
	expect(
		#raeOffline == 1
			and raeAmount >= 0.15 * price
			and raeAmount <= 0.4 * price
			and raeAmount == Logic.OfflineEarnings(1, 1 + awayFor(rae), raeIncome, false, 2),
		string.format("a night away just after a rebirth pays 15-40%% of the next rebirth (%d of %d)", raeAmount, price)
	)
	local raeDay2 = Logic.DailyCash(2, raeIncome, 2)
	local daily = panel(rae, "Daily")
	local tile = daily and daily:FindFirstChild("Day2", true)
	local shown = tile and tile:FindFirstChild("Amount")
	expect(
		shown and shown.Text == Format.Money(raeDay2) and shown.AutoLocalize == false,
		"the Daily window shows what each day is worth: " .. tostring(shown and shown.Text)
	)
	local seven = daily and daily:FindFirstChild("Day7", true)
	local sevenAmount = seven and seven:FindFirstChild("Amount")
	local sevenText = sevenAmount and sevenAmount.Text
	expect(
		sevenText == Format.Money(Logic.DailyCash(7, raeIncome, 2)) and Logic.DailyCash(7, raeIncome, 2) == price,
		"and day 7 is worth a whole rebirth: " .. tostring(sevenText)
	)
	-- The cash and the words are two labels: the amount stays out of
	-- Roblox's automatic translation, the words are translated.
	local sevenExtra = seven and seven:FindFirstChild("Extra")
	local giftCount = #Runtime.Require(shared.Config).Gifts
	local lastGift = panel(rae, "Gifts"):FindFirstChild("Gift" .. giftCount, true)
	local giftAmount, giftExtra =
		lastGift and lastGift:FindFirstChild("Amount"), lastGift and lastGift:FindFirstChild("Extra")
	expect(
		sevenAmount
			and sevenAmount.AutoLocalize == false
			and sevenExtra
			and sevenExtra.Text == "+2x boost"
			and sevenExtra.AutoLocalize == true
			and tile:FindFirstChild("Extra") == nil,
		'day 7\'s "+2x boost" is its own label, so it is translated: ' .. tostring(sevenExtra and sevenExtra.Text)
	)
	expect(
		giftAmount
			and giftAmount.Text == Format.Money(Logic.GiftCash(giftCount, raeIncome, 2))
			and giftAmount.AutoLocalize == false
			and giftExtra
			and giftExtra.Text == "+ 5 min of 2x cash"
			and giftExtra.AutoLocalize == true,
		"and so are the last gift's words: " .. tostring(giftExtra and giftExtra.Text)
	)
	local raeClaimed, raeMessage = invoke("ClaimDaily", rae)
	expect(
		raeClaimed == true
			and cash(rae) == raeDay2
			and raeDay2 >= 0.05 * price
			and raeMessage == "Day 2 reward: " .. Format.Money(raeDay2) .. "!",
		string.format(
			"her day 2 reward is a real step towards it, not a few dollars (%d): %s",
			cash(rae),
			tostring(raeMessage)
		)
	)
	Runtime.Advance(1.2)
	local raeAgain, raeWait = invoke("ClaimDaily", rae)
	expect(
		raeAgain == false and string.find(tostring(raeWait), "^Come back in 19h %d+m!$") ~= nil,
		"a claim that isn't ready says how long in hours, as the window does: " .. tostring(raeWait)
	)
	-- Leaving and rejoining right away pays next to nothing, and the free
	-- gifts start again from the first.
	Runtime.RemovePlayer(rae)
	Runtime.Advance(60)
	local raeSoon = Runtime.AddPlayer({ Name = "Rae", UserId = 4201 })
	Runtime.Advance(5)
	expect(#remotesTo(raeSoon, "OfflineEarnings") == 0, "a minute away pays no offline earnings")
	Runtime.RemovePlayer(raeSoon)
	Runtime.Advance(150)
	local raeBack = Runtime.AddPlayer({ Name = "Rae", UserId = 4201 })
	Runtime.Advance(5)
	local backOffline = remotesTo(raeBack, "OfflineEarnings")
	local backAmount = if backOffline[1] then backOffline[1].Args[1] else 0
	local backAway = awayFor(raeBack)
	expect(
		#backOffline == 1
			and backAway >= 150
			and backAway <= 160
			and backAmount <= 0.2 * price * backAway / 3600
			and backAmount < raeAmount / 20,
		string.format(
			"a few minutes away pays for a few minutes, however good the factory (%d for %ds)",
			backAmount,
			backAway
		)
	)
	expect(
		raeBack:GetAttribute("GiftsClaimed") == "" and (raeBack:GetAttribute("GiftsPlayed") or 99) < 10,
		"(and the gifts start again)"
	)
	Runtime.RemovePlayer(raeBack)
	Runtime.Advance(2)

	-- Sam claimed seven days in a row. The eighth claim is day 1 of the next
	-- round, and says so.
	store["Player_4202"] =
		{ Data = { Cash = 0, Owned = SMALL_FACTORY, DailyStreak = 7, LastDailyClaim = now() - 21 * 3600 } }
	Runtime.Friends[4202] = { [4203] = true }
	local sam = Runtime.AddPlayer({ Name = "Sam", UserId = 4202 })
	loaded(sam)
	Runtime.Advance(1)
	local samClaimed, samMessage = invoke("ClaimDaily", sam)
	expect(
		samClaimed == true
			and DataService.Get(sam).DailyStreak == 8
			and samMessage == "Day 1 reward: " .. Format.Money(Logic.DailyCash(1, 3, 0)) .. "!",
		"the reward after day 7 is called day 1 again, as it is paid: " .. tostring(samMessage)
	)

	-- Tess is Sam's friend and a member of the group, and was away for an
	-- hour. Roblox takes a few seconds to say she is a member. Her offline
	-- earnings wait for that, and count the group bonus but not the friend
	-- bonus: Sam wasn't with her while she was away.
	Runtime.Friends[4203] = { [4202] = true }
	Runtime.Groups[4203] = { [555] = 1 }
	Runtime.GroupCheckSeconds = 4
	store["Player_4203"] = { Data = { Cash = 0, Owned = SMALL_FACTORY, LastSeen = now() - 3600 } }
	local tess = Runtime.AddPlayer({ Name = "Tess", UserId = 4203 })
	Runtime.Advance(2.5)
	expect(
		tess:GetAttribute("FriendsInServer") == 1
			and tess:GetAttribute("GroupMember") == nil
			and #remotesTo(tess, "OfflineEarnings") == 0,
		"offline earnings wait a moment for Roblox to say whether the player is in the group"
	)
	Runtime.Advance(3)
	Runtime.GroupCheckSeconds = 0.05
	local tessOffline = remotesTo(tess, "OfflineEarnings")
	local tessAmount = if tessOffline[1] then tessOffline[1].Args[1] else 0
	local tessAway = awayFor(tess)
	local withGroup = Logic.OfflineEarnings(1, 1 + tessAway, 3 * 1.1, false, 0)
	local withFriend = Logic.OfflineEarnings(1, 1 + tessAway, 3 * 1.2, false, 0)
	expect(
		math.abs((tess:GetAttribute("BonusPercent") or 0) - 0.2) < 1e-6
			and #tessOffline == 1
			and tessAmount == withGroup
			and withFriend > withGroup,
		string.format(
			"offline earnings count the group bonus but not friends who are here now (%d, expected %d)",
			tessAmount,
			withGroup
		)
	)
	Runtime.RemovePlayer(tess)
	Runtime.RemovePlayer(sam)
	Runtime.Advance(2)

	-- Uma owns 2x Cash and has just rebirthed. She claims her daily reward
	-- while Roblox can't confirm the pass: it is sized from her last factory,
	-- and topped up by the same sum once Roblox answers. (Her last factory
	-- earns 13.5 a second, so three minutes of it beat the day's floor.)
	local umaFactory =
		{ A_Dropper1 = true, A_Dropper2 = true, A_Dropper3 = true, A_Upgrader1 = true, A_Upgrader2 = true }
	Runtime.OwnedPasses[4204] = { [TEST_IDS.DoubleCash] = true }
	store["Player_4204"] = { Data = { Cash = 0, Rebirths = 1, LastFactory = umaFactory } }
	Runtime.PassOutageUntil = math.huge
	local uma = Runtime.AddPlayer({ Name = "Uma", UserId = 4204 })
	loaded(uma)
	local umaClaimed = invoke("ClaimDaily", uma)
	local umaDaily = cash(uma)
	local umaBase = Logic.DailyCash(1, 13.5 * 1.5, 1)
	expect(
		umaClaimed == true and umaDaily == umaBase and umaBase > Logic.DailyCash(1, 0, 1),
		string.format("(Uma's daily reward is paid without the pass: %d)", umaDaily)
	)
	-- Vic owns 2x Cash too. He claims his daily reward, then rebirths: the
	-- reward and his offline earnings belonged to the factory he gave up.
	Runtime.OwnedPasses[4205] = { [TEST_IDS.DoubleCash] = true }
	store["Player_4205"] = { Data = { Cash = Logic.RebirthPrice(0), Owned = SMALL_FACTORY, LastSeen = now() - 3600 } }
	local vic = Runtime.AddPlayer({ Name = "Vic", UserId = 4205 })
	loaded(vic)
	local vicClaimed = invoke("ClaimDaily", vic)
	local vicReborn = invoke("RequestRebirth", vic)
	local vicData = DataService.Get(vic)
	expect(
		vicClaimed == true and vicReborn == true and vicData.Rebirths == 1 and cash(vic) == 0,
		"(Vic claims and rebirths while Roblox is quiet)"
	)
	-- Wes and Xan own Night Shift and were away for three hours. Roblox stays
	-- quiet, so after a while they are paid without the pass, with a top-up
	-- to come. Wes then rebirths: his top-up belonged to the plot he emptied.
	-- Xan doesn't, and gets his.
	for _, userId in { 4206, 4207 } do
		Runtime.OwnedPasses[userId] = { [TEST_IDS.NightShift] = true }
		store["Player_" .. userId] =
			{ Data = { Cash = Logic.RebirthPrice(0), Owned = SMALL_FACTORY, LastSeen = now() - 3 * 3600 } }
	end
	local wes = Runtime.AddPlayer({ Name = "Wes", UserId = 4206 })
	local xan = Runtime.AddPlayer({ Name = "Xan", UserId = 4207 })
	Runtime.AdvanceUntil(function()
		return #remotesTo(wes, "OfflineEarnings") > 0 and #remotesTo(xan, "OfflineEarnings") > 0
	end, 40)
	local wesOffline = remotesTo(wes, "OfflineEarnings")
	local wesPaid = if wesOffline[1] then wesOffline[1].Args[1] else 0
	local wesData = DataService.Get(wes)
	local xanData = DataService.Get(xan)
	local wesIncome = Logic.ReturnIncome(wesData, Logic.NewContext())
	local wesFree = Logic.OfflineEarnings(1, 1 + awayFor(wes), wesIncome, false, 0)
	local wesFull = Logic.OfflineEarnings(1, 1 + awayFor(wes), wesIncome, true, 0)
	expect(
		wesPaid == wesFree and wesFull > wesFree and wes:GetAttribute("Pass_NightShift") ~= true,
		string.format("(Wes is paid offline earnings without his pass for now: %d, %d with it)", wesPaid, wesFull)
	)
	local wesReborn = invoke("RequestRebirth", wes)
	expect(wesReborn == true and wesData.Rebirths == 1 and wesData.Bank == 0, "(Wes rebirths before Roblox answers)")
	local xanBank = xanData.Bank
	Runtime.PassOutageUntil = 0
	Runtime.AdvanceUntil(function()
		return uma:GetAttribute("Pass_DoubleCash") == true and vic:GetAttribute("Pass_DoubleCash") == true
	end, 120)
	Runtime.Advance(2)
	local umaFull = Logic.DailyCash(1, 2 * 13.5 * 1.5, 1)
	expect(
		cash(uma) == umaFull
			and umaFull == 2 * umaBase
			and notified(uma, "+" .. Format.Money(umaFull - umaBase) .. " for your daily reward") == 1,
		string.format(
			"a reward sized from the last factory is topped up by the same sum (%d, expected %d)",
			cash(uma),
			umaFull
		)
	)
	expect(
		cash(vic) == 0
			and vicData.Bank == 0
			and #remotesTo(vic, "OfflineEarnings") == 0
			and notified(vic, "for your daily reward") == 0
			and notified(vic, "for your offline earnings") == 0,
		string.format(
			"rewards from before a rebirth are not paid or topped up after it (cash %d, bank %d)",
			cash(vic),
			vicData.Bank
		)
	)
	Runtime.AdvanceUntil(function()
		return wes:GetAttribute("Pass_NightShift") == true and xan:GetAttribute("Pass_NightShift") == true
	end, 120)
	Runtime.Advance(2)
	expect(
		notified(xan, "+" .. Format.Money(wesFull - wesFree) .. " for your offline earnings") == 1
			and xanData.Bank >= xanBank + wesFull - wesFree,
		string.format("(Xan's offline earnings are topped up for Night Shift: bank %d, was %d)", xanData.Bank, xanBank)
	)
	expect(
		wes:GetAttribute("Pass_NightShift") == true
			and notified(wes, "for your offline earnings") == 0
			and wesData.Bank == 0
			and cash(wes) == 0,
		string.format(
			"an offline top-up still to come does not land in the factory after a rebirth (bank %d)",
			wesData.Bank
		)
	)
	Runtime.RemovePlayer(wes)
	Runtime.RemovePlayer(xan)
	Runtime.Advance(2)

	-- Badges. Roblox can't be reached for a few seconds just as Uma earns her
	-- millionth dollar: the badge is tried again, not lost for the session.
	local function badgeCalls(userId: number, badgeId: number): number
		local count = 0
		for _, call in Runtime.BadgeCalls do
			if call.UserId == userId and call.BadgeId == badgeId then
				count += 1
			end
		end
		return count
	end
	local function hasBadge(userId: number, badgeId: number): boolean
		return (Runtime.Badges[userId] or {})[badgeId] == true
	end
	local umaData = DataService.Get(uma)
	Runtime.BadgeErrors[TEST_IDS.Millionaire] = "HTTP 503 (Service Unavailable)"
	umaData.TotalEarned = 2_000_000
	Runtime.Advance(10)
	Runtime.BadgeErrors[TEST_IDS.Millionaire] = nil
	expect(
		not hasBadge(4204, TEST_IDS.Millionaire) and badgeCalls(4204, TEST_IDS.Millionaire) == 2,
		"(Roblox can't be reached for 10 seconds)"
	)
	Runtime.Advance(35)
	expect(hasBadge(4204, TEST_IDS.Millionaire), "a badge earned during a short outage is awarded once Roblox is back")
	-- A long outage while her factory is full, and she rebirths before it
	-- ends. Roblox is asked less and less often, never given up on, and the
	-- badge is still hers afterwards, though the factory is empty again.
	Runtime.BadgeErrors[TEST_IDS.FullFactory] = "HTTP 503 (Service Unavailable)"
	umaData.Owned = fullFactory(1)
	Runtime.Advance(30 * 60, 0.5)
	local asked = badgeCalls(4204, TEST_IDS.FullFactory)
	expect(
		asked >= 6 and asked <= 10,
		"during a 30 minute outage Roblox is asked about a badge a handful of times (" .. asked .. ")"
	)
	umaData.Owned = Catalog.DefaultOwned()
	Runtime.BadgeErrors[TEST_IDS.FullFactory] = nil
	Runtime.Advance(301, 0.5)
	expect(
		hasBadge(4204, TEST_IDS.FullFactory) and umaData.BadgesOwed.FullFactory == nil,
		"a badge earned during a long outage is awarded after it, even if a rebirth has emptied the factory since"
	)
	-- The same, but Vic leaves before Roblox is back: the badge is waiting
	-- for him in his save.
	Runtime.BadgeErrors[TEST_IDS.FullFactory] = "HTTP 503 (Service Unavailable)"
	vicData.Owned = fullFactory(1)
	Runtime.Advance(3)
	vicData.Owned = Catalog.DefaultOwned()
	Runtime.RemovePlayer(vic)
	Runtime.Advance(3)
	local vicSave = savedData(4205)
	expect(
		vicSave
			and vicSave.Data.BadgesOwed
			and vicSave.Data.BadgesOwed.FullFactory == true
			and not hasBadge(4205, TEST_IDS.FullFactory),
		"a badge Roblox could not award is noted in the save"
	)
	-- Vic's cash: what his save started with and his daily reward came in,
	-- the rebirth took all of it, and nothing from before the rebirth was
	-- reported as cash afterwards.
	local vicFlows, vicEarned, vicSpent = cashFlowsOf(vic)
	expect(
		math.abs(Logic.RebirthPrice(0) + vicEarned - vicSpent - vicSave.Data.Cash) < 1
			and (vicFlows["+TimedReward/DailyReward"] or 0) > 0
			and vicFlows["-Rebirth/Rebirth"] == Logic.RebirthPrice(0) + vicFlows["+TimedReward/DailyReward"],
		string.format(
			"analytics: every dollar of Vic's adds up through the rebirth (%d in, %d out, %d saved)",
			vicEarned,
			vicSpent,
			vicSave.Data.Cash
		)
	)
	Runtime.BadgeErrors[TEST_IDS.FullFactory] = nil
	local vicBack = Runtime.AddPlayer({ Name = "Vic", UserId = 4205 })
	Runtime.Advance(5)
	expect(
		hasBadge(4205, TEST_IDS.FullFactory) and DataService.Get(vicBack).BadgesOwed.FullFactory == nil,
		"and awarded on the player's next visit"
	)
	-- Yan buys the last machine and rebirths at once, between two badge
	-- checks. The full factory still earns its badge.
	store["Player_4208"] = { Data = { Cash = 0, Owned = SMALL_FACTORY } }
	local yan = Runtime.AddPlayer({ Name = "Yan", UserId = 4208 })
	loaded(yan)
	Runtime.Advance(3)
	local yanData = DataService.Get(yan)
	local yanReborn = Runtime.Await(function()
		yanData.Owned = fullFactory(0)
		yanData.Cash = Logic.RebirthPrice(0)
		return remotes.RequestRebirth.OnServerInvoke(yan)
	end, 5)
	expect(
		yanReborn == true
			and yanData.Rebirths == 1
			and not Logic.OwnsEverything(yanData)
			and not hasBadge(4208, TEST_IDS.FullFactory),
		"(Yan completes the factory and rebirths before the next badge check)"
	)
	Runtime.Advance(5)
	expect(
		hasBadge(4208, TEST_IDS.FullFactory) and yanData.BadgesOwed.FullFactory == nil,
		"a factory completed just before a rebirth still earns its badge"
	)
	expect(
		warningsWith("Could not award badge Millionaire") == 1
			and warningsWith("Could not award badge FullFactory") == 1,
		"each badge that could not be awarded is reported once"
	)
	noUnexpectedWarnings(
		"rewards",
		{ "Could not award badge Millionaire", "Could not award badge FullFactory", "Could not check pass" }
	)
	-- Uma's daily reward and its top-up are reported as one source, and her
	-- cash adds up.
	Runtime.RemovePlayer(uma)
	Runtime.Advance(3)
	local umaFlows, umaEarned, umaSpent = cashFlowsOf(uma)
	local umaSaved = savedData(4204).Data.Cash
	expect(
		umaFlows["+TimedReward/DailyReward"] == umaFull and math.abs(umaEarned - umaSpent - umaSaved) < 1,
		string.format(
			"analytics: Uma's reward is reported with its top-up, and every dollar adds up (%d in, %d out, %d saved)",
			umaEarned,
			umaSpent,
			umaSaved
		)
	)
	report("rewards")
end)

scenario("badges", function()
	start({ TestIds = true })
	-- The game opens its stores when the first player joins, so make this one now.
	local stores = Runtime.DataStores.Stores
	stores[SAVE_STORE] = stores[SAVE_STORE] or {}
	local store = stores[SAVE_STORE]
	-- A returning player who has rebirthed once and already owns the Welcome badge.
	Runtime.Badges[3001] = { [TEST_IDS.Welcome] = true }
	store["Player_3001"] = { Data = { Cash = 0, Rebirths = 1, TotalEarned = 900_000, Owned = { A_Dropper1 = true } } }
	local function callsFor(userId: number): number
		local count = 0
		for _, call in Runtime.BadgeCalls do
			if call.UserId == userId then
				count += 1
			end
		end
		return count
	end
	local function awardCalls(userId: number, badgeId: number): number
		local count = 0
		for _, call in Runtime.BadgeCalls do
			if call.Method == "AwardBadgeAsync" and call.UserId == userId and call.BadgeId == badgeId then
				count += 1
			end
		end
		return count
	end
	local awardsBefore = Runtime.BadgeAwards
	local amy = Runtime.AddPlayer({ Name = "Amy", UserId = 3001 })
	Runtime.Advance(3)
	local owned = Runtime.Badges[3001] or {}
	expect(owned[TEST_IDS.FirstRebirth] == true, "a badge for a milestone reached before is awarded on join")
	expect(Runtime.BadgeAwards == awardsBefore + 1, "only that badge is awarded")
	expect(awardCalls(3001, TEST_IDS.Welcome) == 0, "a badge the player already owns is not awarded again")
	expect(
		owned[TEST_IDS.Millionaire] ~= true and owned[TEST_IDS.Rebirth5] ~= true,
		"milestones not reached yet give no badge"
	)
	-- Crossing a milestone while playing.
	local DataService = Runtime.Require(Runtime.Game().ServerScriptService.Server.Services.DataService)
	local data = DataService.Get(amy)
	data.TotalEarned = 1_000_001
	Runtime.Advance(6)
	expect(owned[TEST_IDS.Millionaire] == true, "a milestone reached while playing gives its badge within seconds")
	local awards = Runtime.BadgeAwards
	local calls = callsFor(3001)
	Runtime.Advance(30)
	expect(Runtime.BadgeAwards == awards, "and nothing is awarded twice")
	expect(callsFor(3001) == calls, "Roblox isn't asked again about badges already settled")

	-- A badge with a wrong Id: reported once, and not retried forever.
	Runtime.BadgeErrors[TEST_IDS.Welcome] = "The badge does not exist"
	local ben = Runtime.AddPlayer({ Name = "Ben", UserId = 3002 })
	Runtime.Advance(60)
	local benOwned = Runtime.Badges[3002] or {}
	expect(benOwned[TEST_IDS.Welcome] ~= true, "(the broken badge can't be awarded)")
	expect(
		warningsWith("Could not award badge Welcome (id 301)") == 1,
		"a badge that can't be awarded is reported once"
	)
	expect(ben.Parent ~= nil, "(Ben is still playing)")
	expect(awardCalls(3002, TEST_IDS.Welcome) == 0, "(the broken badge fails before the award)")
	local benAsked = 0
	for _, call in Runtime.BadgeCalls do
		if call.UserId == 3002 and call.BadgeId == TEST_IDS.Welcome then
			benAsked += 1
		end
	end
	expect(
		benAsked >= 1 and benAsked <= 3,
		"and Roblox is asked about it at most 3 times, not every few seconds (" .. benAsked .. ")"
	)

	-- A badge Roblox does not award (a disabled one): reported once, tried only a few times.
	Runtime.BadgesNotAwarded[TEST_IDS.FirstRebirth] = true
	store["Player_3003"] = { Data = { Cash = 0, Rebirths = 1, Owned = { A_Dropper1 = true } } }
	local cara = Runtime.AddPlayer({ Name = "Cara", UserId = 3003 })
	Runtime.Advance(120)
	local caraOwned = Runtime.Badges[3003] or {}
	expect(caraOwned[TEST_IDS.FirstRebirth] ~= true, "(the disabled badge isn't awarded)")
	expect(
		warningsWith("Could not award badge FirstRebirth (id 303): Roblox did not award it") == 1,
		"a badge Roblox did not award is reported once"
	)
	local tries = awardCalls(3003, TEST_IDS.FirstRebirth)
	expect(tries >= 1 and tries <= 3, "and it is tried at most 3 times, not every few seconds (" .. tries .. ")")
	expect(cara.Parent ~= nil, "(Cara is still playing)")
	noUnexpectedWarnings("badges", {
		"Could not award badge Welcome (id 301)",
		"Could not award badge FirstRebirth (id 303)",
	})
	report("badges")
end)

scenario("ads", function()
	-- Rewarded video ads. Roblox decides who sees ads: the button shows once it
	-- has an ad for the player, and a watched ad's reward comes as a receipt.
	start({ TestIds = true })
	local game = Runtime.Game()
	local Config = Runtime.Require(game.ReplicatedStorage.Shared.Config)
	local Format = Runtime.Require(game.ReplicatedStorage.Shared.Format)
	local DataService = Runtime.Require(game.ServerScriptService.Server.Services.DataService)
	local stores = Runtime.DataStores.Stores
	stores[SAVE_STORE] = stores[SAVE_STORE] or {}
	local store = stores[SAVE_STORE]
	local cooldown = Config.Ads.CooldownSeconds
	local watchAd = game.ReplicatedStorage.Remotes.WatchAd
	local market = game:GetService("MarketplaceService")
	local function checksFor(player: any): number
		local count = 0
		for _, call in Runtime.AdAvailabilityCalls do
			if call.Player == player then
				count += 1
			end
		end
		return count
	end
	local function showsFor(player: any): number
		local count = 0
		for _, show in Runtime.AdShows do
			if show.Player == player then
				count += 1
			end
		end
		return count
	end
	local function receiptsFor(player: any): { any }
		local list = {}
		for _, r in Runtime.AdReceipts do
			if r.UserId == player.UserId then
				table.insert(list, r)
			end
		end
		return list
	end
	local function caption(player: any): string
		local video = menuButton(player, "Video")
		local label = video and video:FindFirstChild("Caption")
		return label and label.Text or ""
	end
	local function shown(player: any): boolean
		local video = menuButton(player, "Video")
		return video ~= nil and video.Visible
	end
	-- Asks the server to play an ad straight from the player's client, like an
	-- exploit would, without the button.
	local function invoke(player: any): { Done: boolean, Results: any }
		return Runtime.Spawn(function()
			return watchAd:InvokeServer()
		end, Runtime.Clients[player])
	end

	-- A player Roblox doesn't show ads to never sees the button, and Roblox
	-- isn't asked again.
	Runtime.AdAvailability = "IsAvailable"
	Runtime.AdAvailabilityFor[4001] = "PlayerIneligible"
	local amy = Runtime.AddPlayer({ Name = "Amy", UserId = 4001, Client = true })
	Runtime.Advance(8)
	expect(menuButton(amy, "Video") ~= nil and not shown(amy), "the video button starts hidden")
	expect(checksFor(amy) == 0, "Roblox isn't asked about ads in the first seconds of a visit")
	Runtime.Advance(300)
	expect(not shown(amy), "a player Roblox shows no ads to never sees the video button")
	expect(checksFor(amy) == 1, "Roblox is asked about ads for them once (" .. checksFor(amy) .. ")")
	Runtime.RemovePlayer(amy)
	Runtime.Advance(2)

	-- A player Roblox has an ad for.
	local ben = Runtime.AddPlayer({ Name = "Ben", UserId = 4002, Client = true })
	Runtime.Advance(8)
	expect(not shown(ben), "the button waits a little before it shows")
	Runtime.Advance(42)
	expect(shown(ben), "the video button shows once Roblox has an ad")
	expect(caption(ben) == "Free!", "its caption says Free! (" .. caption(ben) .. ")")
	local video = menuButton(ben, "Video")
	local badge = video and video:FindFirstChild("Badge")
	expect(badge and badge.Visible, "and it has a badge")
	Runtime.Click(video)
	Runtime.Advance(0.5)
	local adPanel = panel(ben, "Free Cash")
	expect(adPanel and adPanel.Visible, "it opens the Free Cash window")
	local rewardLabel = adPanel and adPanel:FindFirstChild("Reward", true)
	local shownReward = rewardLabel and rewardLabel.Text or ""
	expect(string.find(shownReward, "^%+%$"), "the window says what the reward is")
	local watch = adPanel and adPanel:FindFirstChild("Watch", true)
	expect(watch and string.find(watch.Text, "Watch video", 1, true), "and has a Watch video button")
	local before = cash(ben)
	local checks = checksFor(ben)
	Runtime.Click(watch)
	Runtime.Advance(1)
	expect(checksFor(ben) == checks + 1, "Roblox is asked again right before the video plays")
	expect(showsFor(ben) == 1, "the video plays")
	local show = Runtime.AdShows[#Runtime.AdShows]
	expect(show and show.ProductId == 201 and show.PlacementId == nil, "with the reward product and no placement")
	expect(watch and string.find(watch.Text, "Playing", 1, true), "the button says the video is playing")
	Runtime.Advance(Runtime.AdSeconds + 2)
	local got = receiptsFor(ben)
	expect(#got == 1 and got[1].Decision == Enum.ProductPurchaseDecision.PurchaseGranted, "the reward is granted")
	-- Ben's factory makes nothing yet, so he gets the Bucket of Cash's minimum.
	local gained = cash(ben) - before
	expect(gained == 1000, "a watched video pays the Bucket of Cash once (" .. gained .. ")")
	expect(shownReward == "+" .. Format.Money(gained), "exactly what the window said (" .. shownReward .. ")")
	expect(notified(ben, "Thanks for watching! You got") == 1, "and thanks the player once")
	expect(notified(ben, "Thank you!") == 0, "not as if it was bought")
	local announced = 0
	for _, entry in remotesTo(ben, "Announce") do
		if string.find(tostring(entry.Args[1]), "Bucket", 1, true) then
			announced += 1
		end
	end
	expect(announced == 0, "a free reward isn't announced to the server")
	local saved = savedData(4002)
	expect(saved and table.find(saved.Data.Receipts, got[1] and got[1].PurchaseId), "the reward is saved")
	expect(saved and saved.Data.Stats.RobuxSpent == 0, "no Robux is counted as spent")

	-- Then a wait before the next one.
	local readyAt = ben:GetAttribute("AdReadyAt")
	local serverNow = Runtime.Epoch + Runtime.Now()
	expect(
		type(readyAt) == "number" and math.abs(readyAt - (serverNow + cooldown)) < Runtime.AdSeconds + 5,
		"the next video is a cooldown away"
	)
	Runtime.Advance(1.5)
	expect(string.find(caption(ben), "^%d+:%d%d$") ~= nil, "the button counts down (" .. caption(ben) .. ")")
	expect(watch and string.find(watch.Text, "Next in", 1, true), "and so does the window")
	local cheat = invoke(ben)
	Runtime.Advance(2)
	expect(cheat.Done and cheat.Results[2] == false, "the server refuses another video during the wait")
	expect(showsFor(ben) == 1, "and plays none")
	local checksBefore = checksFor(ben)
	Runtime.Advance(cooldown - 30, 0.5)
	expect(checksFor(ben) == checksBefore, "Roblox isn't asked about ads during the wait")
	Runtime.Advance(40)
	expect(caption(ben) == "Free!", "the button is ready again when the wait is over (" .. caption(ben) .. ")")
	-- Roblox asks games to check for an ad close to showing one. It had an ad
	-- last time, so it isn't asked again in the background, however long the
	-- player stays: only when the window opens (and right before a video).
	Runtime.Advance(15 * 60, 0.5)
	expect(
		checksFor(ben) == checksBefore,
		"Roblox isn't asked again in the background once it has had an ad ("
			.. checksFor(ben) - checksBefore
			.. " checks)"
	)
	Runtime.Click(video) -- closes the window
	Runtime.Advance(0.5)
	expect(adPanel and not adPanel.Visible, "(Ben closes the Free Cash window)")
	Runtime.Click(video)
	Runtime.Advance(0.5)
	expect(
		checksFor(ben) == checksBefore + 1,
		"it is asked when the Free Cash window opens (" .. checksFor(ben) - checksBefore .. ")"
	)
	Runtime.Advance(60)
	expect(checksFor(ben) == checksBefore + 1, "and not again while the window stays open")

	-- A video closed before the end gives nothing, and no wait.
	Runtime.AdResult = "ShowInterrupted"
	before = cash(ben)
	Runtime.Click(watch)
	Runtime.Advance(Runtime.AdSeconds + 3)
	expect(showsFor(ben) == 2, "the second video plays")
	expect(#receiptsFor(ben) == 1 and cash(ben) == before, "a video closed early pays nothing")
	expect(toastShown(ben, "before the end"), "and the player is told why")
	-- The server holds the next try for a few seconds, and says so: the button
	-- counts the hold down, and taps during it don't ask Roblox for an ad.
	expect(
		type(ben:GetAttribute("AdRetryAt")) == "number"
			and ben:GetAttribute("AdRetryAt") > Runtime.Epoch + Runtime.Now(),
		"the server tells the player's device how long the next try is held"
	)
	expect(
		watch and string.find(watch.Text, "Try again in %d:%d%d"),
		"the Watch button counts the hold down (" .. (watch and watch.Text or "?") .. ")"
	)
	expect(
		caption(ben) == "Video" and badge and not badge.Visible,
		"and the menu button doesn't say Free! meanwhile (" .. caption(ben) .. ")"
	)
	local heldChecks, heldInvokes = checksFor(ben), #remotesTo(ben, "WatchAd")
	for _ = 1, 3 do
		Runtime.Click(watch)
		Runtime.Advance(0.5)
	end
	expect(
		checksFor(ben) == heldChecks and #remotesTo(ben, "WatchAd") == heldInvokes and showsFor(ben) == 2,
		"taps during the hold ask neither Roblox nor the server for a video"
	)

	-- A try that played no video to the end holds the next one for a few
	-- seconds, so a client asking over and over (200 times in 10 seconds here)
	-- doesn't have the server ask Roblox for an ad every time.
	local early = invoke(ben)
	Runtime.Advance(1)
	expect(
		early.Done
			and early.Results[2] == false
			and showsFor(ben) == 2
			and string.find(tostring(early.Results[3]), "moment", 1, true) ~= nil,
		"right after a video that didn't finish, the server asks the player to wait a moment: "
			.. tostring(early.Results and early.Results[3])
	)
	Runtime.Advance(10)
	expect(
		caption(ben) == "Free!" and watch and string.find(watch.Text, "Watch video", 1, true),
		"after the hold the button is ready again (" .. caption(ben) .. ")"
	)
	local adSeconds = Runtime.AdSeconds
	Runtime.AdSeconds = 0
	Runtime.AdResult = "AdNotReady"
	local showsBefore = showsFor(ben)
	local spam = {}
	for _ = 1, 200 do
		table.insert(spam, invoke(ben))
		Runtime.Advance(0.05)
	end
	Runtime.Advance(1)
	local answered = 0
	for _, call in spam do
		if call.Done and call.Results[2] == false then
			answered += 1
		end
	end
	expect(answered == 200, "200 requests in 10 seconds while Roblox has no ad are all answered (" .. answered .. ")")
	expect(
		showsFor(ben) - showsBefore <= 2,
		"and Roblox is asked to play an ad at most twice, not 200 times (" .. showsFor(ben) - showsBefore .. ")"
	)
	-- Roblox's ad service failing outright holds the next try for longer, and
	-- longer again each time.
	Runtime.Advance(10)
	Runtime.AdResult = "ShowInterrupted"
	Runtime.AdShowError = "AdService request failed"
	local failed = invoke(ben)
	Runtime.Advance(1)
	Runtime.AdShowError = nil
	expect(failed.Done and failed.Results[2] == false, "(Roblox's ad service fails)")
	showsBefore = showsFor(ben)
	Runtime.Advance(15)
	local soon = invoke(ben)
	Runtime.Advance(1)
	expect(
		soon.Done and soon.Results[2] == false and showsFor(ben) == showsBefore,
		"after an error the next try waits longer than a few seconds"
	)
	expect(
		string.find(tostring(soon.Results[3]), "Try again in %d+s") ~= nil
			and watch
			and string.find(watch.Text, "Try again in", 1, true),
		"a long hold is named, by the server and on the button: " .. tostring(soon.Results[3])
	)
	Runtime.Advance(20)
	local later = invoke(ben)
	Runtime.Advance(1)
	expect(showsFor(ben) == showsBefore + 1, "and then plays")
	Runtime.AdSeconds = adSeconds
	Runtime.Advance(10)
	expect(later.Done and ben:GetAttribute("AdReadyAt") == readyAt, "(none of this started a new wait)")
	local benShowsSoFar = showsFor(ben)

	-- Two requests at once play one video.
	Runtime.AdResult = "ShowCompleted"
	local first, second = invoke(ben), invoke(ben)
	Runtime.Advance(Runtime.AdSeconds + 3)
	expect(
		showsFor(ben) == benShowsSoFar + 1,
		"two requests at once play one video (" .. showsFor(ben) - benShowsSoFar .. ")"
	)
	expect(first.Done and second.Done, "both requests are answered")
	local answers = { first.Results and first.Results[2], second.Results and second.Results[2] }
	expect(table.find(answers, true) and table.find(answers, false), "one plays, the other is refused")
	expect(#receiptsFor(ben) == 2, "the played one is rewarded")

	-- The reward can also arrive before Roblox says the video ended.
	Runtime.Advance(cooldown + 10, 0.5)
	Runtime.AdReceiptFirst = true
	local readyBefore = ben:GetAttribute("AdReadyAt")
	local thanked = notified(ben, "Thanks for watching! You got")
	Runtime.Click(watch)
	Runtime.Advance(Runtime.AdSeconds + 3)
	Runtime.AdReceiptFirst = false
	expect(#receiptsFor(ben) == 3, "a reward that arrives first is granted")
	expect(notified(ben, "Thanks for watching! You got") == thanked + 1, "and thanked once")
	local readyNow = ben:GetAttribute("AdReadyAt")
	expect(
		readyNow ~= readyBefore and readyNow - (Runtime.Epoch + Runtime.Now()) > cooldown - 30,
		"and starts one wait"
	)

	-- Roblox says to grant from the receipt, not from how ShowRewardedVideoAdAsync
	-- says the video ended: a reward Roblox sends for a video it reports as
	-- anything else still counts, and starts the wait.
	Runtime.Advance(cooldown + 10, 0.5)
	Runtime.AdResult = "InternalError"
	Runtime.AdRewarded = true
	readyBefore = ben:GetAttribute("AdReadyAt")
	Runtime.Click(watch)
	Runtime.Advance(Runtime.AdSeconds + 3)
	Runtime.AdResult = "ShowCompleted"
	Runtime.AdRewarded = nil
	got = receiptsFor(ben)
	expect(
		#got == 4 and got[4].Decision == Enum.ProductPurchaseDecision.PurchaseGranted,
		"a reward Roblox sends for a video it reports as not completed is granted"
	)
	readyNow = ben:GetAttribute("AdReadyAt")
	expect(
		readyNow ~= readyBefore and readyNow - (Runtime.Epoch + Runtime.Now()) > cooldown - 30,
		"and starts the wait"
	)
	expect((DataService.Get(ben) :: any).AdReadyAt == readyNow, "in the save too")
	expect(savedData(4002).Data.AdReadyAt == readyNow, "which is saved with the reward")

	-- The same when that reward arrives before Roblox says how the video ended:
	-- the wait it started stays, in the save too.
	Runtime.Advance(cooldown + 10, 0.5)
	Runtime.AdResult = "InternalError"
	Runtime.AdRewarded = true
	Runtime.AdReceiptFirst = true
	readyBefore = ben:GetAttribute("AdReadyAt")
	Runtime.Click(watch)
	Runtime.Advance(Runtime.AdSeconds + 3)
	Runtime.AdResult = "ShowCompleted"
	Runtime.AdRewarded = nil
	Runtime.AdReceiptFirst = false
	got = receiptsFor(ben)
	readyNow = ben:GetAttribute("AdReadyAt")
	expect(
		#got == 5
			and got[5].Decision == Enum.ProductPurchaseDecision.PurchaseGranted
			and readyNow ~= readyBefore
			and readyNow - (Runtime.Epoch + Runtime.Now()) > cooldown - 30,
		"a reward that arrives before the video is reported as not completed is granted, and starts the wait"
	)
	expect(
		(DataService.Get(ben) :: any).AdReadyAt == readyNow and savedData(4002).Data.AdReadyAt == readyNow,
		"which the save keeps when the video's end comes after"
	)

	-- Buying the same product still thanks and announces it as a purchase.
	local decision = Runtime.Await(function()
		return market.ProcessReceipt({
			PlayerId = 4002,
			ProductId = 201,
			PurchaseId = "bought-bucket",
			CurrencySpent = 25,
			CurrencyType = Enum.CurrencyType.Robux,
			PlaceIdWherePurchased = 0,
			ProductPurchaseChannel = Enum.ProductPurchaseChannel.InExperience,
		})
	end, 30)
	Runtime.Advance(0.5)
	expect(decision == Enum.ProductPurchaseDecision.PurchaseGranted, "a bought Bucket of Cash is granted")
	expect(notified(ben, "Thank you! You got") == 1, "and thanked as a purchase")
	local purchaseAnnounced = 0
	for _, entry in remotesTo(ben, "Announce") do
		if string.find(tostring(entry.Args[1]), "bought Bucket", 1, true) then
			purchaseAnnounced += 1
		end
	end
	expect(purchaseAnnounced == 1, "and announced")
	-- Whatever price Roblox reports with an ad's reward, it isn't Robux spent.
	local spent = savedData(4002).Data.Stats.RobuxSpent
	decision = Runtime.Await(function()
		return market.ProcessReceipt({
			PlayerId = 4002,
			ProductId = 201,
			PurchaseId = "ad-with-a-price",
			CurrencySpent = 25,
			CurrencyType = Enum.CurrencyType.Robux,
			PlaceIdWherePurchased = 0,
			ProductPurchaseChannel = Enum.ProductPurchaseChannel.AdReward,
		})
	end, 30)
	expect(decision == Enum.ProductPurchaseDecision.PurchaseGranted, "an ad reward reporting a price is granted")
	expect(savedData(4002).Data.Stats.RobuxSpent == spent, "and not counted as Robux spent")

	-- Leaving and coming back doesn't skip the wait.
	local waitEnds = ben:GetAttribute("AdReadyAt")
	local function showsForUser(userId: number): number
		local count = 0
		for _, entry in Runtime.AdShows do
			if entry.Player.UserId == userId then
				count += 1
			end
		end
		return count
	end
	local benShows = showsForUser(4002)
	local benCash = cash(ben)
	Runtime.RemovePlayer(ben)
	Runtime.Advance(5)
	-- Six rewards for videos and one bought Bucket of Cash, all at its minimum.
	local benFlows, benIn, benOut = cashFlowsOf(ben)
	local benLastAd = nil
	for _, e in analyticsFor(ben, "LogEconomyEvent") do
		if e.Args[5] == "AdReward" then
			benLastAd = e
		end
	end
	expect(benLastAd and benLastAd.Args[4] == benCash, "analytics: the last reward reports the cash he had after it")
	expect(
		benFlows["+AdReward/CashSmall"] == 6 * 1000 and benFlows["+IAP/CashSmall"] == 1000 and benIn - benOut == benCash,
		string.format(
			"analytics: rewards for videos are reported apart from purchases (%s from videos, %s bought)",
			tostring(benFlows["+AdReward/CashSmall"]),
			tostring(benFlows["+IAP/CashSmall"])
		)
	)
	ben = Runtime.AddPlayer({ Name = "Ben", UserId = 4002, Client = true })
	Runtime.AdvanceUntil(function()
		return ben:GetAttribute("DataLoaded") == true
	end, 30)
	Runtime.Advance(1)
	expect(
		type(waitEnds) == "number"
			and waitEnds > Runtime.Epoch + Runtime.Now()
			and ben:GetAttribute("AdReadyAt") == waitEnds,
		"a wait still running when the player left goes on when they come back"
	)
	local rejoined = invoke(ben)
	Runtime.Advance(2)
	expect(
		rejoined.Done
			and rejoined.Results[2] == false
			and string.find(tostring(rejoined.Results[3]), "ready in", 1, true) ~= nil
			and showsForUser(4002) == benShows,
		"so the server refuses a video until it is over: " .. tostring(rejoined.Results and rejoined.Results[3])
	)
	Runtime.Advance(60)
	expect(not shown(ben) and checksFor(ben) == 0, "and the button waits too")
	-- The same when the game starts on the player's device only after the save
	-- has loaded: the window reads the wait when it is built.
	Runtime.RemovePlayer(ben)
	Runtime.Advance(5)
	ben = Runtime.AddPlayer({ Name = "Ben", UserId = 4002 })
	Runtime.AdvanceUntil(function()
		return ben:GetAttribute("DataLoaded") == true
	end, 30)
	Runtime.Advance(1)
	Runtime.StartClient(ben)
	Runtime.Advance(60)
	expect(
		ben:GetAttribute("AdReadyAt") == waitEnds
			and menuButton(ben, "Video") ~= nil
			and not shown(ben)
			and checksFor(ben) == 0,
		"and the button waits when the game loads on the device after the save"
	)
	Runtime.Advance(waitEnds - (Runtime.Epoch + Runtime.Now()) + 50, 0.5)
	expect(shown(ben) and caption(ben) == "Free!", "the button is back once the wait is over")
	Runtime.RemovePlayer(ben)
	Runtime.Advance(2)

	-- A reward Roblox delivers again on a later visit (it wasn't confirmed last
	-- time) is paid, but doesn't start a new wait.
	Runtime.AdAvailabilityFor[4006] = "IsAvailable"
	local fay = Runtime.AddPlayer({ Name = "Fay", UserId = 4006, Client = true })
	Runtime.AdvanceUntil(function()
		return fay:GetAttribute("DataLoaded") == true
	end, 30)
	local fayCash = cash(fay)
	local stale = Runtime.Await(function()
		return market.ProcessReceipt({
			PlayerId = 4006,
			ProductId = 201,
			PurchaseId = "ad-reward-from-last-visit",
			CurrencySpent = 0,
			CurrencyType = Enum.CurrencyType.Robux,
			PlaceIdWherePurchased = 0,
			ProductPurchaseChannel = Enum.ProductPurchaseChannel.AdReward,
		})
	end, 60)
	Runtime.Advance(0.5)
	expect(
		stale == Enum.ProductPurchaseDecision.PurchaseGranted
			and cash(fay) >= fayCash + 1000
			and notified(fay, "Thanks for watching!") == 1,
		"a reward Roblox delivers again on a later visit is paid"
	)
	expect(fay:GetAttribute("AdReadyAt") == nil, "but starts no wait")
	Runtime.Advance(50)
	expect(shown(fay) and caption(fay) == "Free!", "so the video button shows as usual")
	Runtime.RemovePlayer(fay)
	Runtime.Advance(2)

	-- Gil leaves just as his video's reward arrives (before Roblox says the
	-- video ended), while the reward is being saved: the wait is saved too.
	Runtime.AdAvailabilityFor[4007] = "IsAvailable"
	local gil = Runtime.AddPlayer({ Name = "Gil", UserId = 4007, Client = true })
	Runtime.Advance(55)
	Runtime.Click(menuButton(gil, "Video"))
	Runtime.Advance(0.5)
	local gilWatch = panel(gil, "Free Cash")
	gilWatch = gilWatch and gilWatch:FindFirstChild("Watch", true)
	local gilCash = cash(gil)
	Runtime.AdReceiptFirst = true
	Runtime.Click(gilWatch)
	Runtime.AdvanceUntil(function()
		return cash(gil) >= gilCash + 1000
	end, 60)
	local gilSaving = #receiptsFor(gil) == 0
	Runtime.RemovePlayer(gil)
	Runtime.Advance(10)
	Runtime.AdReceiptFirst = false
	local gilSave = savedData(4007)
	expect(
		gilSaving and gilSave and gilSave.Data.Cash >= gilCash + 1000,
		"(Gil leaves while his video's reward is being saved; the reward is saved)"
	)
	expect(
		gilSave and gilSave.Data.AdReadyAt > Runtime.Epoch + Runtime.Now() + cooldown - 60,
		"and so is the wait before his next video"
	)
	gil = Runtime.AddPlayer({ Name = "Gil", UserId = 4007, Client = true })
	Runtime.AdvanceUntil(function()
		return gil:GetAttribute("DataLoaded") == true
	end, 30)
	Runtime.Advance(1)
	local gilAgain = invoke(gil)
	Runtime.Advance(2)
	expect(
		gilAgain.Done and gilAgain.Results[2] == false and showsFor(gil) == 0,
		"so when he comes back, his next video still waits"
	)
	Runtime.RemovePlayer(gil)
	Runtime.Advance(2)

	-- A wait saved longer than one cooldown (the setting was lowered since,
	-- say) is cut to one cooldown, in the save too, so it doesn't start over
	-- on every visit.
	local farAway = Runtime.Epoch + math.floor(Runtime.Now()) + 6 * cooldown
	store["Player_4008"] = { Data = { Cash = 0, Owned = { A_Dropper1 = true }, AdReadyAt = farAway } }
	local hugo = Runtime.AddPlayer({ Name = "Hugo", UserId = 4008, Client = true })
	Runtime.AdvanceUntil(function()
		return hugo:GetAttribute("DataLoaded") == true
	end, 30)
	Runtime.Advance(1)
	local hugoJoined = Runtime.Epoch + Runtime.Now()
	local hugoWait = hugo:GetAttribute("AdReadyAt")
	expect(
		type(hugoWait) == "number" and hugoWait <= hugoJoined + cooldown and hugoWait > hugoJoined + cooldown - 10,
		"a wait saved longer than one cooldown is cut to one"
	)
	Runtime.Advance(100)
	Runtime.RemovePlayer(hugo)
	Runtime.Advance(5)
	local hugoSave = savedData(4008)
	expect(
		hugoSave and type(hugoWait) == "number" and math.abs(hugoSave.Data.AdReadyAt - hugoWait) < 1,
		"and saved that way, so coming back doesn't start it over"
	)

	-- Ivy's factory makes money and her 2x boost is running. The window still
	-- says exactly what the video pays: ten minutes of income, without the boost.
	Runtime.AdAvailabilityFor[4009] = "IsAvailable"
	store["Player_4009"] =
		{ Data = { Cash = 0, Rebirths = 20, Owned = { A_Dropper1 = true, SlimePump = true }, BoostSeconds = 1200 } }
	local ivy = Runtime.AddPlayer({ Name = "Ivy", UserId = 4009, Client = true })
	Runtime.Advance(55)
	Runtime.Click(menuButton(ivy, "Video"))
	Runtime.Advance(0.5)
	local ivyPanel = panel(ivy, "Free Cash")
	local ivyLabel = ivyPanel and ivyPanel:FindFirstChild("Reward", true)
	local ivyShown = ivyLabel and ivyLabel.Text or ""
	local ivyIncome = ivy:GetAttribute("Income") or 0
	local ivyCash = cash(ivy)
	Runtime.Click(ivyPanel and ivyPanel:FindFirstChild("Watch", true))
	Runtime.Advance(Runtime.AdSeconds + 3)
	local ivyGained = cash(ivy) - ivyCash
	local bucket = Config.Products[Config.Ads.Reward]
	local Logic = Runtime.Require(Runtime.Game().ReplicatedStorage.Shared.Logic)
	local ivyPrice = Logic.RebirthPrice(20)
	local ivyExpected = Logic.CashPackAmount(bucket, ivyIncome / Config.Economy.BoostMultiplier, 20)
	-- (Her pack is between its two shares of the rebirth, where the boost
	-- would show if it counted.)
	expect(
		(ivy:GetAttribute("BoostSeconds") or 0) > 0
			and ivyExpected > bucket.FloorShare * ivyPrice * 1.5
			and ivyExpected < bucket.CapShare * ivyPrice / 2,
		"(Ivy's factory makes money and her 2x boost is running: $" .. ivyIncome .. "/s)"
	)
	expect(
		math.abs(ivyGained - ivyExpected) <= 1,
		string.format(
			"a video pays the Bucket of Cash's minutes of income, without the boost (%d, expected %d)",
			ivyGained,
			ivyExpected
		)
	)
	expect(ivyShown == "+" .. Format.Money(ivyGained), "and the window said exactly that (" .. ivyShown .. ")")
	Runtime.RemovePlayer(ivy)
	Runtime.Advance(2)

	-- A reward that comes long after its video (more than one wait later)
	-- starts no wait: that video's wait would be over already.
	Runtime.AdAvailabilityFor[4010] = "IsAvailable"
	local jon = Runtime.AddPlayer({ Name = "Jon", UserId = 4010, Client = true })
	Runtime.Advance(55)
	local jonWatch = panel(jon, "Free Cash")
	jonWatch = jonWatch and jonWatch:FindFirstChild("Watch", true)
	-- Jon taps Watch the moment the window opens, while its own check with
	-- Roblox is still running: the tap waits for the answer, then plays.
	local jonChecks = checksFor(jon)
	Runtime.AdResult = "ShowInterrupted"
	Runtime.Click(menuButton(jon, "Video"))
	Runtime.Advance(0.05)
	Runtime.Click(jonWatch)
	expect(
		checksFor(jon) == jonChecks + 1 and showsFor(jon) == 0,
		"(Jon taps Watch while the window's own check is running)"
	)
	Runtime.Advance(1.5)
	expect(
		showsFor(jon) == 1,
		"a tap on Watch while the window's check is running plays one video once Roblox answers ("
			.. showsFor(jon)
			.. ")"
	)
	Runtime.Advance(Runtime.AdSeconds + 3)
	Runtime.AdResult = "ShowCompleted"
	expect(
		showsFor(jon) == 1 and jon:GetAttribute("AdReadyAt") == nil,
		"(Jon closes his video early: no reward and no wait)"
	)
	Runtime.Advance(cooldown + 10, 0.5)
	local straggler = Runtime.Await(function()
		return market.ProcessReceipt({
			PlayerId = 4010,
			ProductId = 201,
			PurchaseId = "ad-reward-jon-late",
			CurrencySpent = 0,
			CurrencyType = Enum.CurrencyType.Robux,
			PlaceIdWherePurchased = 0,
			ProductPurchaseChannel = Enum.ProductPurchaseChannel.AdReward,
		})
	end, 60)
	Runtime.Advance(0.5)
	expect(
		straggler == Enum.ProductPurchaseDecision.PurchaseGranted and jon:GetAttribute("AdReadyAt") == nil,
		"a reward that comes long after its video is paid and starts no wait"
	)
	Runtime.RemovePlayer(jon)
	Runtime.Advance(2)

	-- Leaving while a video plays.
	Runtime.AdAvailabilityFor[4003] = "IsAvailable"
	local cara = Runtime.AddPlayer({ Name = "Cara", UserId = 4003, Client = true })
	Runtime.Advance(55)
	local caraWatch = panel(cara, "Free Cash")
	caraWatch = caraWatch and caraWatch:FindFirstChild("Watch", true)
	Runtime.Click(menuButton(cara, "Video"))
	Runtime.Advance(0.5)
	local caraCashBefore = cash(cara)
	Runtime.Click(caraWatch)
	Runtime.Advance(5)
	expect(showsFor(cara) == 1, "Cara's video plays")
	Runtime.RemovePlayer(cara)
	Runtime.Advance(Runtime.AdSeconds + 5)
	expect(#receiptsFor(cara) == 0, "(Roblox sends no reward for a video the player left)")
	local caraSave = savedData(4003)
	expect(
		caraSave and caraSave.Data.Cash == caraCashBefore and #caraSave.Data.Receipts == 0,
		"leaving during a video ends it without a reward"
	)
	expect(
		caraSave and caraSave.Data.AdReadyAt > Runtime.Epoch + Runtime.Now() + cooldown - 60,
		"but her save counts the video as watched, so its wait holds"
	)
	-- Roblox may still deliver that video's reward on her next visit: it is
	-- paid, and the wait still holds.
	cara = Runtime.AddPlayer({ Name = "Cara", UserId = 4003, Client = true })
	Runtime.AdvanceUntil(function()
		return cara:GetAttribute("DataLoaded") == true
	end, 30)
	local caraCash = cash(cara)
	local late = Runtime.Await(function()
		return market.ProcessReceipt({
			PlayerId = 4003,
			ProductId = 201,
			PurchaseId = "ad-reward-cara-late",
			CurrencySpent = 0,
			CurrencyType = Enum.CurrencyType.Robux,
			PlaceIdWherePurchased = 0,
			ProductPurchaseChannel = Enum.ProductPurchaseChannel.AdReward,
		})
	end, 60)
	Runtime.Advance(0.5)
	local caraAgain = invoke(cara)
	Runtime.Advance(2)
	expect(
		late == Enum.ProductPurchaseDecision.PurchaseGranted and cash(cara) >= caraCash + 1000,
		"a reward Roblox delivers on the next visit is paid"
	)
	expect(caraAgain.Done and caraAgain.Results[2] == false and showsFor(cara) == 0, "and her next video still waits")
	Runtime.RemovePlayer(cara)
	Runtime.Advance(2)

	-- Roblox with no ad to show at first, then one.
	Runtime.AdAvailabilityFor[4004] = "NoFill"
	local dan = Runtime.AddPlayer({ Name = "Dan", UserId = 4004, Client = true })
	Runtime.Advance(60)
	expect(not shown(dan) and checksFor(dan) == 1, "no ad yet: no button")
	Runtime.Advance(200)
	expect(
		checksFor(dan) == 1,
		"with no ad, Roblox is asked again only rarely (" .. checksFor(dan) .. " checks in the first 4 minutes)"
	)
	Runtime.AdAvailabilityFor[4004] = "IsAvailable"
	Runtime.Advance(105)
	expect(
		shown(dan) and checksFor(dan) == 2,
		"the button shows once Roblox has an ad (" .. checksFor(dan) .. " checks)"
	)

	-- Roblox's answer right before the video is what counts: with no ad then,
	-- no video plays, and the player is told.
	Runtime.Click(menuButton(dan, "Video"))
	Runtime.Advance(0.5)
	local danPanel = panel(dan, "Free Cash")
	local danWatch = danPanel and danPanel:FindFirstChild("Watch", true)
	Runtime.AdAvailabilityFor[4004] = "NoFill"
	Runtime.Click(danWatch)
	Runtime.Advance(1)
	expect(
		showsFor(dan) == 0 and toastShown(dan, "No video is ready right now"),
		"with no ad right before the video, none plays and the player is told"
	)
	-- Roblox can also say its ad isn't ready once it comes to show it: no
	-- reward, no wait, and the player is told.
	local danChecks = checksFor(dan)
	Runtime.Click(danWatch)
	Runtime.Advance(1)
	expect(checksFor(dan) == danChecks, "tapping again straight away doesn't ask Roblox again")
	-- The button is showing, so Roblox isn't asked again in the background,
	-- though its last answer was "no ad". Opening the window asks, and brings
	-- the badge back.
	Runtime.AdAvailabilityFor[4004] = "IsAvailable"
	Runtime.Click(menuButton(dan, "Video")) -- closes the window
	Runtime.Advance(11 * 60, 0.5)
	expect(
		shown(dan) and caption(dan) == "Video" and checksFor(dan) == danChecks,
		"with the button showing, Roblox isn't asked in the background after a no-ad answer ("
			.. checksFor(dan) - danChecks
			.. " checks in 11 minutes)"
	)
	Runtime.Click(menuButton(dan, "Video"))
	Runtime.Advance(0.5)
	expect(
		checksFor(dan) == danChecks + 1 and caption(dan) == "Free!",
		"opening the window asks, and the button says Free! again (" .. caption(dan) .. ")"
	)
	Runtime.AdResult = "AdNotReady"
	Runtime.Click(danWatch)
	Runtime.Advance(Runtime.AdSeconds + 3)
	Runtime.AdResult = "ShowCompleted"
	expect(showsFor(dan) == 1 and #receiptsFor(dan) == 0, "(Roblox says its ad isn't ready when it comes to show it)")
	expect(
		dan:GetAttribute("AdReadyAt") == nil
			and (DataService.Get(dan) :: any).AdReadyAt <= Runtime.Epoch + Runtime.Now(),
		"that gives no reward and starts no wait, in the save either"
	)
	expect(toastShown(dan, "Try again in a little while"), "and the player is told")
	-- A video that fails to start says so, and the next try plays.
	Runtime.Advance(10)
	Runtime.AdShowError = "AdService request failed"
	Runtime.Click(danWatch)
	Runtime.Advance(2)
	Runtime.AdShowError = nil
	expect(toastShown(dan, "couldn't play"), "a video that fails to start says so")
	Runtime.Advance(35)
	Runtime.AdResult = "ShowInterrupted"
	Runtime.Click(danWatch)
	Runtime.Advance(Runtime.AdSeconds + 3)
	Runtime.AdResult = "ShowCompleted"
	expect(showsFor(dan) == 2, "and the next try plays (" .. showsFor(dan) .. " videos)")
	Runtime.Advance(10)
	-- Roblox saying it won't show this player ads after all hides the button
	-- and closes the window.
	Runtime.AdAvailabilityFor[4004] = "PlayerIneligible"
	Runtime.Click(danWatch)
	Runtime.Advance(1)
	expect(
		not shown(dan) and danPanel and not danPanel.Visible and showsFor(dan) == 2,
		"Roblox saying it won't show the player ads hides the button and closes the window"
	)

	-- Roblox's ad check failing outright.
	Runtime.AdAvailabilityError = "HTTP 500 (Internal Server Error)"
	local eve = Runtime.AddPlayer({ Name = "Eve", UserId = 4005, Client = true })
	Runtime.Advance(60)
	expect(not shown(eve), "a failing ad check shows no button")
	Runtime.AdAvailabilityError = nil
	Runtime.Advance(305)
	expect(shown(eve), "and the button shows once the check works")

	-- Tia owns 2x Cash, but Roblox can't confirm it while she watches a video
	-- and redeems a code: both pay without it, and are topped up once Roblox
	-- answers. Each top-up is reported like the reward it adds to, with the
	-- cash she has after it. (Alone, and with no simulated client: the
	-- stand-in's clients share one world, so their slime would collide.)
	Runtime.RemovePlayer(dan)
	Runtime.RemovePlayer(eve)
	Runtime.Advance(2)
	Runtime.OwnedPasses[4011] = { [TEST_IDS.DoubleCash] = true }
	store["Player_4011"] = { Data = { Cash = 0, Owned = SMALL_FACTORY } }
	Runtime.PassOutageUntil = math.huge
	local tia = Runtime.AddPlayer({ Name = "Tia", UserId = 4011 })
	Runtime.AdvanceUntil(function()
		return tia:GetAttribute("DataLoaded") == true
	end, 30)
	Runtime.Advance(5)
	local tiaCash = cash(tia)
	local watched = Runtime.Spawn(function()
		return watchAd.OnServerInvoke(tia)
	end)
	Runtime.AdvanceUntil(function()
		return cash(tia) > tiaCash
	end, Runtime.AdSeconds + 90)
	expect(watched.Done and watched.Results[1] == true and watched.Results[2] == true, "(Tia's video plays to the end)")
	local videoPaid = cash(tia) - tiaCash
	tiaCash = cash(tia)
	local redeemed = Runtime.Await(function()
		return game.ReplicatedStorage.Remotes.RedeemCode.OnServerInvoke(tia, "SLIME")
	end, 60)
	Runtime.Advance(1)
	local codePaid = cash(tia) - tiaCash
	tiaCash = cash(tia)
	expect(
		redeemed and videoPaid > 0 and codePaid > 0,
		"(Tia watches a video and redeems a code while Roblox is quiet)"
	)
	Runtime.PassOutageUntil = 0
	Runtime.AdvanceUntil(function()
		return tia:GetAttribute("Pass_DoubleCash") == true and cash(tia) > tiaCash
	end, 180)
	local toppedUp = cash(tia) - tiaCash
	Runtime.Advance(61) -- the next report
	local videoReported, codeReported = 0, 0
	for key, amount in (cashFlowsOf(tia)) do
		if string.sub(key, 1, 10) == "+AdReward/" then
			videoReported += amount
		elseif key == "+Code/SLIME" then
			codeReported += amount
		end
	end
	expect(
		videoReported > videoPaid
			and codeReported > codePaid
			and videoReported + codeReported == videoPaid + codePaid + toppedUp,
		string.format(
			"top-ups are reported like the rewards they add to (video %d, code %d: paid %d + %d, then %d)",
			videoReported,
			codeReported,
			videoPaid,
			codePaid,
			toppedUp
		)
	)
	local tiaEvents = analyticsFor(tia, "LogEconomyEvent")
	local lastBalance = if #tiaEvents > 0 then tiaEvents[#tiaEvents].Args[4] else -1
	expect(
		lastBalance == math.floor(cash(tia)),
		string.format("with the cash she has after them (%d, has %d)", lastBalance, cash(tia))
	)

	noUnexpectedWarnings(
		"ads",
		{ "Could not play a rewarded video ad", "Could not check pass", "Could not confirm pass" }
	)
	report("ads")
end)

-- The shop's honesty and the offers around it: prices come from Roblox only,
-- cash packs say how far they go, the Starter Pack is sold once, and the
-- offers in the moment are capped and never open a purchase by themselves.
scenario("shop_offers", function()
	start({ TestIds = true })
	local game = Runtime.Game()
	local Config = Runtime.Require(game.ReplicatedStorage.Shared.Config)
	local Format = Runtime.Require(game.ReplicatedStorage.Shared.Format)
	local DataService = Runtime.Require(game.ServerScriptService.Server.Services.DataService)
	local MarketService = Runtime.Require(game.ServerScriptService.Server.Services.MarketService)
	local Logic = Runtime.Require(game.ReplicatedStorage.Shared.Logic)
	local market = game:GetService("MarketplaceService")
	local stores = Runtime.DataStores.Stores
	stores[SAVE_STORE] = stores[SAVE_STORE] or {}
	local store = stores[SAVE_STORE]
	local function card(player: any, key: string): any
		local shop = panel(player, "Shop")
		return shop and shop:FindFirstChild(key, true)
	end
	local function priceOf(player: any, key: string): string
		local found = card(player, key)
		local priceButton = found and found:FindFirstChildWhichIsA("TextButton")
		return priceButton and priceButton.Text or "?"
	end
	local function labelOf(player: any, key: string, name: string): string
		local found = card(player, key)
		local label = found and found:FindFirstChild(name)
		return label and label.Text or "?"
	end
	local function receipt(userId: number, productId: number, purchaseId: string): any
		return Runtime.Await(function()
			return market.ProcessReceipt({
				PlayerId = userId,
				ProductId = productId,
				PurchaseId = purchaseId,
				CurrencySpent = 99,
				CurrencyType = Enum.CurrencyType.Robux,
				PlaceIdWherePurchased = 0,
			})
		end, 30)
	end

	-- Roblox's price for every item is 77 R$ here, which is nobody's
	-- suggested price. It can't say what VIP and the Bucket of Cash cost yet.
	for _, id in TEST_IDS do
		if Runtime.ProductInfo[id] then
			Runtime.ProductInfo[id].PriceInRobux = 77
		end
	end
	local vipInfo = Runtime.ProductInfo[TEST_IDS.VIP]
	local bucketInfo = Runtime.ProductInfo[TEST_IDS.CashSmall]
	Runtime.ProductInfo[TEST_IDS.VIP] = nil
	Runtime.ProductInfo[TEST_IDS.CashSmall] = nil
	local nia = Runtime.AddPlayer({ Name = "Nia", UserId = 5001, Client = true })
	Runtime.Advance(8) -- (the daily reward window has opened by then)
	Runtime.Click(menuButton(nia, "Shop"))
	Runtime.Advance(1)
	local shop = panel(nia, "Shop")
	expect(shop and shop.Visible, "(Nia opens the shop)")
	expect(
		priceOf(nia, "DoubleCash") == " R$ 77",
		"a card shows the price Roblox gives (" .. priceOf(nia, "DoubleCash") .. ")"
	)
	expect(
		priceOf(nia, "VIP") == "R$ ...",
		"a price Roblox hasn't given shows a placeholder (" .. priceOf(nia, "VIP") .. ")"
	)
	expect(priceOf(nia, "CashSmall") == "R$ ...", "for a product too (" .. priceOf(nia, "CashSmall") .. ")")
	local invented = {}
	for _, source in { Config.GamePasses, Config.Products } do
		for key in source do
			local text = priceOf(nia, key)
			if text ~= " R$ 77" and text ~= "R$ ..." then
				table.insert(invented, key .. "=" .. text)
			end
		end
	end
	expect(#invented == 0, "no card shows a price Roblox didn't give: " .. table.concat(invented, ", "))
	local prompts = #Runtime.Prompts
	Runtime.Click(card(nia, "VIP"):FindFirstChildWhichIsA("TextButton"))
	Runtime.Advance(0.5)
	local vipPrompt = Runtime.Prompts[#Runtime.Prompts]
	expect(
		#Runtime.Prompts == prompts + 1 and vipPrompt.Kind == "GamePass" and vipPrompt.Id == TEST_IDS.VIP,
		"the card can still be bought: Roblox's own window shows the price"
	)
	-- The lookup is tried again by itself, waiting longer each time.
	Runtime.Advance(10)
	Runtime.ProductInfo[TEST_IDS.VIP] = vipInfo
	Runtime.Advance(25)
	expect(priceOf(nia, "VIP") == " R$ 77", "a failed price lookup is tried again (" .. priceOf(nia, "VIP") .. ")")
	-- After a few tries it stops asking in the background (a wrong ID never
	-- answers), and asks again when the shop opens.
	Runtime.Advance(40, 0.5)
	Runtime.ProductInfo[TEST_IDS.CashSmall] = bucketInfo
	Runtime.Advance(60, 0.5)
	expect(priceOf(nia, "CashSmall") == "R$ ...", "after several failures it stops asking in the background")
	Runtime.Click(shop.Header.Close)
	Runtime.Advance(0.5)
	Runtime.Click(menuButton(nia, "Shop"))
	Runtime.Advance(1)
	expect(
		priceOf(nia, "CashSmall") == " R$ 77",
		"and asks again when the shop opens (" .. priceOf(nia, "CashSmall") .. ")"
	)

	-- Cash packs say how far they go towards the next rebirth, which takes the
	-- cash that is left over. Nia's factory makes nothing yet: packs pay their
	-- minimums, against a first rebirth of $300K.
	local rebirthPrice = nia:GetAttribute("RebirthPrice")
	expect(
		labelOf(nia, "CashSmall", "Cover") == Format.RebirthCover(Config.Products.CashSmall.Minimum, rebirthPrice)
			and labelOf(nia, "CashSmall", "Cover") == "Less than 1% of your next rebirth",
		"a small pack says it covers little of the next rebirth (" .. labelOf(nia, "CashSmall", "Cover") .. ")"
	)
	expect(
		labelOf(nia, "CashLarge", "Cover") == "Covers 30% of your next rebirth",
		"a big pack says what share it covers, rounded down (" .. labelOf(nia, "CashLarge", "Cover") .. ")"
	)
	expect(card(nia, "Boost30") and card(nia, "Boost30"):FindFirstChild("Cover") == nil, "a boost has no such line")

	-- The Starter Pack isn't offered to a brand-new player.
	local starter = card(nia, "StarterPack")
	expect(starter ~= nil and not starter.Visible, "the Starter Pack is hidden from a brand-new player")
	-- Nor is the boost timer's hint shown in the first minutes of a visit.
	local niaData = DataService.Get(nia) :: any
	niaData.BoostSeconds = 50
	Runtime.Advance(3)
	local pill = gui(nia).HUD:FindFirstChild("Boost", true)
	local pillText = pill and pill:FindFirstChildWhichIsA("TextLabel", true)
	expect(
		pill and pill.Visible and pillText and string.find(pillText.Text, "2x CASH", 1, true),
		"(Nia's boost is about to run out)"
	)
	expect(
		pillText and not string.find(pillText.Text, "Tap", 1, true),
		"the boost timer shows no offer in the first minutes of a visit"
	)
	Runtime.Advance(60)
	expect(pill and not pill.Visible, "(her boost ends)")

	-- After 15 minutes of play the Starter Pack appears.
	niaData.Stats.PlayTime = Config.Offers.StarterPackMinutes * 60 - 5
	Runtime.Advance(2)
	expect(not starter.Visible, "(not quite 15 minutes played)")
	Runtime.Advance(8)
	expect(starter.Visible, "the Starter Pack appears after 15 minutes of play")
	expect(priceOf(nia, "StarterPack") == " R$ 77", "with Roblox's price")
	expect(findText(starter, "%d:%d%d") == nil and findText(starter, "OFF") == nil, "and no countdown or discount")

	-- Later in the visit, a boost about to run out says it can be tapped for
	-- more. Tapping opens the shop on the 2x Boost, and nothing else.
	Runtime.Click(shop.Header.Close)
	Runtime.Advance(math.max(0, Config.Offers.MinMinutesPlayed * 60 - Runtime.Now()) + 20, 0.5)
	niaData.BoostSeconds = 55
	Runtime.Advance(3)
	expect(
		pillText and string.find(pillText.Text, "left. Tap for more!", 1, true),
		"later, a boost about to run out says to tap for more (" .. (pillText and pillText.Text or "?") .. ")"
	)
	prompts = #Runtime.Prompts
	Runtime.Click(pill)
	Runtime.Advance(0.5)
	local boostCard = card(nia, "Boost30")
	expect(
		shop.Visible and boostCard and boostCard.Parent.Visible and boostCard.LayoutOrder == -1,
		"tapping the timer opens the shop on the 2x Boost card"
	)
	expect(#Runtime.Prompts == prompts, "and opens no purchase window")
	Runtime.Click(shop.Header.Close)
	Runtime.Advance(0.5)
	Runtime.Click(menuButton(nia, "Shop"))
	Runtime.Advance(0.5)
	expect(boostCard.LayoutOrder ~= -1, "the card goes back to its place the next time the shop opens")
	Runtime.Advance(70)
	niaData.BoostSeconds = 50
	Runtime.Advance(3)
	expect(
		pill.Visible
			and pillText
			and string.find(pillText.Text, "2x CASH", 1, true)
			and not string.find(pillText.Text, "Tap", 1, true),
		"the hint shows once a visit (" .. (pillText and pillText.Text or "?") .. ")"
	)
	niaData.BoostSeconds = 0
	Runtime.Advance(2)

	-- Buying the Starter Pack: cash, an hour of 2x cash and the Founder tag.
	-- (Nia has built nothing, but it can be bought only once: its cash is
	-- always a whole rebirth.)
	local starterCash = math.floor(Logic.RebirthPrice(nia:GetAttribute("Rebirths") or 0))
	local before = cash(nia)
	expect(
		receipt(5001, TEST_IDS.StarterPack, "starter-1") == Enum.ProductPurchaseDecision.PurchaseGranted,
		"the Starter Pack is granted"
	)
	Runtime.Advance(1)
	local pack = Config.Products.StarterPack
	expect(
		cash(nia) - before == starterCash and starterCash >= 300_000,
		"it pays its cash (" .. cash(nia) - before .. ")"
	)
	expect(math.abs(niaData.BoostSeconds - 60 * 60) < 5, "and an hour of 2x cash")
	expect(niaData.StarterPack == true and nia:GetAttribute("Founder") == true, "and marks the player a Founder")
	local tag = nia.Character and nia.Character:FindFirstChild("NameTag", true)
	local tagInfo = tag and tag:FindFirstChild("Info")
	expect(
		tagInfo and string.find(tagInfo.Text, "Founder", 1, true),
		"whose name tag says so (" .. (tagInfo and tagInfo.Text or "?") .. ")"
	)
	expect(notified(nia, "the Founder name tag") == 1, "the thank-you names everything in it")
	expect(not starter.Visible, "the shop hides the Starter Pack once it is bought")
	expect(savedData(5001).Data.StarterPack == true, "which is saved")
	-- The same receipt again gives nothing more. A second payment (Roblox can
	-- still sell it from a window that was already open) gives the cash and
	-- the boost again.
	before = cash(nia)
	receipt(5001, TEST_IDS.StarterPack, "starter-1")
	expect(cash(nia) == before, "the same receipt gives nothing twice")
	local boostBefore = niaData.BoostSeconds
	expect(
		receipt(5001, TEST_IDS.StarterPack, "starter-2") == Enum.ProductPurchaseDecision.PurchaseGranted,
		"a second payment is granted too"
	)
	Runtime.Advance(1)
	expect(
		cash(nia) - before == starterCash and niaData.BoostSeconds - boostBefore > pack.BoostSeconds - 5,
		"and gives its cash and boost again"
	)
	expect(notified(nia, "the Founder name tag") == 1 and niaData.StarterPack == true, "the tag is given once")
	Runtime.RemovePlayer(nia)
	Runtime.Advance(5)
	local niaFlows, niaIn, niaOut = cashFlowsOf(nia)
	expect(
		niaFlows["+IAP/StarterPack"] == 2 * starterCash and niaIn - niaOut == savedData(5001).Data.Cash,
		"analytics: the Starter Pack's cash is reported (" .. tostring(niaFlows["+IAP/StarterPack"]) .. ")"
	)

	-- Otto comes back after 5 hours without Night Shift: the welcome-back
	-- pop-up says what Night Shift would have paid, with a button to the shop.
	local now = Runtime.Epoch + math.floor(Runtime.Now())
	local function away(userId: number, playTime: number)
		store["Player_" .. userId] = {
			Data = {
				Cash = 0,
				Rebirths = 2,
				Owned = { A_Dropper1 = true },
				LastSeen = now - 5 * 3600,
				StarterPack = userId == 5002,
				Stats = { PlayTime = playTime },
			},
		}
	end
	away(5002, 7200)
	local otto = Runtime.AddPlayer({ Name = "Otto", UserId = 5002, Client = true })
	Runtime.AdvanceUntil(function()
		return #remotesTo(otto, "OfflineEarnings") > 0
	end, 30)
	Runtime.Advance(1)
	local sent = remotesTo(otto, "OfflineEarnings")[1]
	local paid, withNightShift = sent and sent.Args[1], sent and sent.Args[3]
	-- Both amounts follow the offline rules for the same factory and time
	-- away; only the Night Shift pass differs.
	local ottoAway = DataService.GetLoadedAt(otto) - DataService.GetLastSeenAtLoad(otto)
	local ottoContext = table.clone(MarketService.RewardContext(otto))
	ottoContext.FriendsInServer = 0
	local ottoIncome = Logic.ReturnIncome(DataService.Get(otto), ottoContext)
	local expectPaid = Logic.OfflineEarnings(1, 1 + ottoAway, ottoIncome, false, 2)
	local expectNightShift = Logic.OfflineEarnings(1, 1 + ottoAway, ottoIncome, true, 2)
	expect(
		paid == expectPaid and withNightShift == expectNightShift and expectNightShift > expectPaid,
		string.format(
			"the server works out what Night Shift would have paid (%s, paid %s; expected %d and %d)",
			tostring(withNightShift),
			tostring(paid),
			expectNightShift,
			expectPaid
		)
	)
	local popup = gui(otto).Notifications:FindFirstChild("Popup")
	expect(
		popup
			and findText(
				popup,
				"With Night Shift this would have been " .. string.gsub(Format.Money(withNightShift or 0), "%p", "%%%0")
			),
		"the welcome-back pop-up says so"
	)
	local see = popup and popup:FindFirstChild("Extra")
	expect(see ~= nil, "and has a button to see Night Shift")
	prompts = #Runtime.Prompts
	Runtime.Click(see)
	Runtime.Advance(0.5)
	local nightCard = card(otto, "NightShift")
	local ottoShop = panel(otto, "Shop")
	expect(
		gui(otto).Notifications:FindFirstChild("Popup") == nil
			and ottoShop.Visible
			and nightCard.Parent.Visible
			and nightCard.LayoutOrder == -1,
		"which closes the pop-up and opens the shop on the Night Shift card"
	)
	expect(#Runtime.Prompts == prompts, "without opening a purchase window")
	expect(
		otto:GetAttribute("Founder") == true and not card(otto, "StarterPack").Visible,
		"(Otto bought the Starter Pack before: he is a Founder, and the shop doesn't offer it again)"
	)
	Runtime.RemovePlayer(otto)
	Runtime.Advance(3)

	-- Not for a player who owns Night Shift, not in a player's first minutes
	-- in the game, and not while Roblox hasn't said whether they own it.
	Runtime.OwnedPasses[5003] = { [TEST_IDS.NightShift] = true }
	away(5003, 7200)
	away(5004, 120)
	local pam = Runtime.AddPlayer({ Name = "Pam", UserId = 5003 })
	local quin = Runtime.AddPlayer({ Name = "Quin", UserId = 5004 })
	Runtime.AdvanceUntil(function()
		return #remotesTo(pam, "OfflineEarnings") > 0 and #remotesTo(quin, "OfflineEarnings") > 0
	end, 30)
	local pamSent = remotesTo(pam, "OfflineEarnings")[1]
	local quinSent = remotesTo(quin, "OfflineEarnings")[1]
	expect(pamSent and pamSent.Args[1] > 0 and pamSent.Args[3] == nil, "an owner of Night Shift gets no offer")
	expect(
		quinSent and quinSent.Args[1] > 0 and quinSent.Args[3] == nil,
		"nor does a player in their first 5 minutes of play"
	)
	away(5005, 7200)
	Runtime.PassOutageUntil = math.huge
	local rae = Runtime.AddPlayer({ Name = "Rae", UserId = 5005 })
	Runtime.AdvanceUntil(function()
		return #remotesTo(rae, "OfflineEarnings") > 0
	end, 120)
	local raeSent = remotesTo(rae, "OfflineEarnings")[1]
	expect(raeSent and raeSent.Args[1] > 0 and raeSent.Args[3] == nil, "nor a player Roblox hasn't said owns it or not")
	Runtime.PassOutageUntil = 0

	-- Right after a rebirth the factory is empty, and the shop is as good as
	-- ever: cash packs are sized from the factory of the rebirth before, to
	-- the price of the next rebirth. Sol has just rebirthed for the 3rd time.
	local Catalog = Runtime.Require(game.ReplicatedStorage.Shared.Catalog)
	local lastFactory = {}
	for _, item in Catalog.Items do
		if item.MinRebirth <= 2 then
			lastFactory[item.Id] = true
		end
	end
	store["Player_5006"] = {
		Data = { Cash = 0, Rebirths = 3, LastFactory = lastFactory, LastSeen = now, Stats = { PlayTime = 7200 } },
	}
	local sol = Runtime.AddPlayer({ Name = "Sol", UserId = 5006, Client = true })
	Runtime.Advance(8)
	local solData = DataService.Get(sol) :: any
	local nextPrice = Logic.RebirthPrice(3)
	expect(
		sol:GetAttribute("Income") == 0
			and sol:GetAttribute("RewardIncome") == Logic.ReturnIncome(solData, MarketService.RewardContext(sol)),
		"(Sol's new factory makes nothing; the server publishes the income it sizes packs with)"
	)
	expect(
		sol:GetAttribute("RewardIncome") > 0 and sol:GetAttribute("RebirthPrice") == nextPrice,
		"(which is his last factory's)"
	)
	Runtime.Click(menuButton(sol, "Shop"))
	Runtime.Advance(1)
	local shown = {
		CashSmall = { 0.2 * nextPrice, "Covers 20% of your next rebirth" },
		CashMedium = { nextPrice, "Covers 100% of your next rebirth" },
		CashLarge = { 5 * nextPrice, "More than your next rebirth" },
		StarterPack = { nextPrice, "Covers 100% of your next rebirth" },
	}
	for key, want in shown do
		expect(
			labelOf(sol, key, "Reward") == "Get " .. Format.Money(want[1]) .. " now!"
				and labelOf(sol, key, "Cover") == want[2],
			string.format(
				"right after a rebirth the %s card says %s: %s, %s",
				key,
				Format.Money(want[1]),
				labelOf(sol, key, "Reward"),
				labelOf(sol, key, "Cover")
			)
		)
	end
	for index, key in { "CashSmall", "CashMedium", "CashLarge", "StarterPack" } do
		local had, boostHad = cash(sol), solData.BoostSeconds
		expect(
			receipt(5006, TEST_IDS[key], "sol-" .. index) == Enum.ProductPurchaseDecision.PurchaseGranted,
			"(Sol buys " .. key .. ")"
		)
		Runtime.Advance(1)
		local got = cash(sol) - had
		expect(
			got == shown[key][1],
			string.format("and %s pays exactly what its card said (%s)", key, Format.Money(got))
		)
		expect(
			math.abs(solData.BoostSeconds - boostHad - (Config.Products[key].BoostSeconds or 0)) < 5,
			key .. " adds its 2x cash time (" .. math.floor((solData.BoostSeconds - boostHad) / 60 + 0.5) .. " min)"
		)
	end
	expect(solData.Cash >= nextPrice, "(a Barrel alone pays for his next rebirth)")

	noUnexpectedWarnings("shop_offers", { "Could not check pass" })
	report("shop_offers")
end)

scenario("datastores", function()
	start()
	-- Temporary DataStore outage: loading retries until it works.
	Runtime.DataStores.FailNext = 2
	local alice = Runtime.AddPlayer({ Name = "Alice", Client = true })
	Runtime.AdvanceUntil(function()
		return alice:GetAttribute("DataLoaded") == true
	end, 30)
	expect(
		alice:GetAttribute("DataLoaded") == true and alice:GetAttribute("SavingEnabled") == true,
		"loading survives DataStore errors"
	)

	-- A save still locked by another server (player just switched servers).
	local store = Runtime.DataStores.Stores[SAVE_STORE]
	store["Player_3001"] = {
		Data = { Cash = 777, Rebirths = 2, Owned = { A_Dropper1 = true } },
		Lock = { JobId = "another-server", Time = Runtime.Epoch + Runtime.Now() },
	}
	local carol = Runtime.AddPlayer({ Name = "Carol", UserId = 3001 })
	Runtime.Advance(5)
	expect(carol:GetAttribute("DataLoaded") ~= true, "a locked save is not opened straight away")
	Runtime.AdvanceUntil(function()
		return carol:GetAttribute("DataLoaded") == true
	end, 120)
	expect(carol:GetAttribute("DataLoaded") == true, "a stale lock is taken over after the retries")
	expect(carol:GetAttribute("Rebirths") == 2, "the locked save's progress is kept")
	expect(#Runtime.Kicks == 0, "nobody was kicked")

	-- Leaving while the save is still loading.
	Runtime.DataStores.Latency = 2
	local dave = Runtime.AddPlayer({ Name = "Dave", UserId = 3002 })
	Runtime.Advance(0.5)
	Runtime.RemovePlayer(dave)
	Runtime.Advance(10)
	Runtime.DataStores.Latency = 0.15
	local daveSave = savedData(3002)
	expect(daveSave == nil or daveSave.Lock == nil, "a player who left during loading does not keep a lock")

	-- A returning player who leaves while the save loads keeps the time away
	-- for next time (the session never started, so it doesn't count as playing).
	local lastSeen = math.floor(Runtime.Epoch + Runtime.Now()) - 3 * 3600
	store["Player_3005"] = { Data = { Cash = 0, Bank = 0, LastSeen = lastSeen, Owned = { A_Dropper1 = true } } }
	Runtime.DataStores.Latency = 2
	local lena = Runtime.AddPlayer({ Name = "Lena", UserId = 3005 })
	Runtime.Advance(0.5)
	Runtime.RemovePlayer(lena)
	Runtime.Advance(10)
	Runtime.DataStores.Latency = 0.15
	local lenaSave = savedData(3005)
	expect(
		lenaSave ~= nil and lenaSave.Lock == nil and lenaSave.Data.LastSeen == lastSeen and lenaSave.Data.Bank == 0,
		"leaving while the save loads keeps the last-seen time"
	)
	lena = Runtime.AddPlayer({ Name = "Lena", UserId = 3005 })
	Runtime.AdvanceUntil(function()
		return lena:GetAttribute("DataLoaded") == true
	end, 60)
	Runtime.Advance(2)
	local DataService = Runtime.Require(Runtime.Game().ServerScriptService.Server.Services.DataService)
	local lenaData = DataService.Get(lena)
	local bank = if lenaData then lenaData.Bank else 0
	-- 2 hours (the free cap) at 25% of $1/s.
	expect(bank >= 1800 and bank < 1830, "so the next visit pays the whole time away (" .. bank .. ")")

	-- Another server takes the save over: this server must stop saving it.
	store["Player_" .. alice.UserId].Lock = { JobId = "thief", Time = Runtime.Epoch + Runtime.Now() }
	Runtime.Advance(100, 0.5) -- autosave runs
	expect(#Runtime.Kicks == 1 and Runtime.Kicks[1].Player == alice, "losing the session lock kicks the player")
	expect(store["Player_" .. alice.UserId].Lock.JobId == "thief", "the other server's save is not overwritten")
	Runtime.Advance(1)
	expect(DataService.GetLoadedAt(alice) == 0, "the kicked player's session is forgotten")

	-- Carol has just claimed her daily reward when another server takes her
	-- save over too. She's kicked, and the reward's cash still reaches
	-- analytics as she leaves (she did get it, though this server no longer
	-- writes her save).
	local remotes = Runtime.Game().ReplicatedStorage.Remotes
	local carolClaimed = Runtime.Await(function()
		return remotes.ClaimDaily.OnServerInvoke(carol)
	end, 5)
	store["Player_3001"].Lock = { JobId = "thief", Time = Runtime.Epoch + Runtime.Now() }
	Runtime.Await(function()
		return DataService.SaveNow(carol)
	end, 10)
	Runtime.Advance(1)
	local carolDaily = 0
	for _, e in analyticsFor(carol, "LogEconomyEvent") do
		if e.Args[6] == "DailyReward" and e.Phase ~= "Gone" then
			carolDaily += e.Args[3]
		end
	end
	expect(
		carolClaimed and #Runtime.Kicks == 2 and Runtime.Kicks[2].Player == carol,
		"(Carol's save is taken over too)"
	)
	expect(carolDaily > 0, "cash a player got just before their save was taken over is reported as they leave")
	noUnexpectedWarnings("datastores", {
		"Load attempt",
		"was taken over by another server",
		"Save for",
	})
	report("datastores")
end)

scenario("save_outage", function()
	-- A DataStore outage that lasts minutes (they happen): nobody who leaves
	-- during it may lose progress while the server stays up.
	start()
	local DataService = Runtime.Require(Runtime.Game().ServerScriptService.Server.Services.DataService)
	Runtime.AddPlayer({ Name = "Bob", UserId = 9102 }) -- keeps the server alive
	local alice = Runtime.AddPlayer({ Name = "Alice", UserId = 9101 })
	Runtime.Advance(5)
	touchButton(alice, "A_Dropper1")
	Runtime.Advance(100, 0.5) -- one autosave has run
	local savedBefore = savedData(9101).Data.Stats.PlayTime

	Runtime.DataStores.FailNext = 1e9
	for _ = 1, 6 do
		Runtime.Advance(10, 0.5)
		collect(alice)
		buyCheapest(alice)
	end
	local data = DataService.Get(alice)
	local leftPlayTime, leftItems, leftCash = data.Stats.PlayTime, data.Stats.ItemsBought, data.Cash
	local leftAt = Runtime.Epoch + Runtime.Now()
	Runtime.RemovePlayer(alice)
	Runtime.Advance(150, 0.5) -- far past the quick tries
	local during = savedData(9101)
	expect(
		during.Lock ~= nil and during.Data.Stats.PlayTime == savedBefore,
		"(the outage kept the leave-save out of the store)"
	)
	expect(leftItems > during.Data.Stats.ItemsBought, "(the player made progress during the outage)")

	Runtime.DataStores.FailNext = 0
	Runtime.Advance(40, 0.5)
	local after = savedData(9101)
	expect(after.Lock == nil, "the leave-save lands once the outage is over, and the lock is given up")
	expect(
		after.Data.Stats.PlayTime >= leftPlayTime
			and after.Data.Stats.ItemsBought == leftItems
			and after.Data.Cash == leftCash,
		string.format(
			"nothing from the outage is lost (play time %.0f of %.0f, items %d of %d)",
			after.Data.Stats.PlayTime,
			leftPlayTime,
			after.Data.Stats.ItemsBought,
			leftItems
		)
	)
	expect(
		math.abs(after.Data.LastSeen - leftAt) <= 2,
		"the time away counts from when the player left, not from when the save landed"
	)

	-- Rejoining the same server while the leave-save is still stuck: the
	-- player carries on from the server's copy, not the older one in the store.
	alice = Runtime.AddPlayer({ Name = "Alice", UserId = 9101 })
	Runtime.AdvanceUntil(function()
		return alice:GetAttribute("DataLoaded") == true
	end, 30)
	Runtime.DataStores.FailNext = 1e9
	Runtime.Advance(10, 0.5)
	collect(alice)
	buyCheapest(alice)
	data = DataService.Get(alice)
	leftItems, leftCash = data.Stats.ItemsBought, data.Cash
	local joins = data.Stats.Joins
	Runtime.RemovePlayer(alice)
	Runtime.Advance(1)
	alice = Runtime.AddPlayer({ Name = "Alice", UserId = 9101 })
	local quick = Runtime.AdvanceUntil(function()
		return alice:GetAttribute("DataLoaded") == true
	end, 10)
	data = DataService.Get(alice)
	expect(quick and data ~= nil, "a rejoin during the quick save tries does not have to wait for them")
	expect(
		data ~= nil and data.Stats.ItemsBought == leftItems and data.Cash >= leftCash and data.Stats.Joins == joins + 1,
		"it carries on from the unsaved progress"
	)
	Runtime.Advance(3)
	expect(hasItem(alice, "A_Dropper1"), "the factory is rebuilt from it")
	buyCheapest(alice)
	Runtime.Advance(5)
	collect(alice)
	data = DataService.Get(alice)
	leftItems, leftCash = data.Stats.ItemsBought, data.Cash
	Runtime.RemovePlayer(alice)
	Runtime.Advance(120, 0.5) -- now in the slow retries
	alice = Runtime.AddPlayer({ Name = "Alice", UserId = 9101 })
	quick = Runtime.AdvanceUntil(function()
		return alice:GetAttribute("DataLoaded") == true
	end, 10)
	data = DataService.Get(alice)
	expect(
		quick and data ~= nil and data.Stats.ItemsBought == leftItems and data.Cash >= leftCash,
		"a rejoin minutes into the outage carries on from the unsaved progress too"
	)
	expect(#Runtime.Kicks == 0, "nobody was kicked during the outage")
	Runtime.DataStores.FailNext = 0
	Runtime.Advance(100, 0.5) -- autosave
	local saved = savedData(9101)
	expect(
		saved.Lock ~= nil and saved.Data.Stats.ItemsBought == leftItems and #Runtime.Kicks == 0,
		"after the outage the carried-over session saves normally"
	)

	-- Another server takes the save over while a leave-save is stuck here:
	-- this server must give up, never overwrite.
	Runtime.DataStores.FailNext = 1e9
	Runtime.RemovePlayer(alice)
	Runtime.Advance(80, 0.5)
	Runtime.DataStores.Stores[SAVE_STORE]["Player_9101"] = {
		Data = { Cash = 1, Owned = { A_Dropper1 = true } },
		Lock = { JobId = "thief", Session = "theirs", Time = Runtime.Epoch + Runtime.Now() },
	}
	Runtime.DataStores.FailNext = 0
	Runtime.Advance(70, 0.5)
	local taken = savedData(9101)
	expect(
		taken.Lock ~= nil and taken.Lock.JobId == "thief" and taken.Data.Cash == 1,
		"a stuck leave-save never overwrites another server's save"
	)
	local requests = Runtime.DataStores.Requests
	Runtime.RemovePlayer(Runtime.Game().Players:FindFirstChild("Bob"))
	Runtime.Advance(5)
	requests = Runtime.DataStores.Requests
	Runtime.Advance(80, 0.5)
	expect(Runtime.DataStores.Requests == requests, "and it stops trying once the save belongs to someone else")
	noUnexpectedWarnings("save_outage", {
		"Save for",
		"Load attempt",
		"Could not save",
		"was taken over by another server",
		"Leaderboard",
	})
	report("save_outage")
end)

scenario("save_version", function()
	-- A server still running the old build after an update must not open (and
	-- strip) a save written by the new build.
	start()
	Runtime.DataStores.Stores[SAVE_STORE] = Runtime.DataStores.Stores[SAVE_STORE] or {}
	local store = Runtime.DataStores.Stores[SAVE_STORE]
	local function newer(lock: any): any
		return {
			Data = {
				Version = 2,
				Cash = 500,
				Gems = 40,
				Owned = { A_Dropper1 = true, D_NewMachine = true },
				Pets = { "slime_cat" },
			},
			Lock = lock,
		}
	end
	local function untouched(userId: number): boolean
		local d = store["Player_" .. userId].Data
		return d.Version == 2
			and d.Cash == 500
			and d.Gems == 40
			and d.Owned.D_NewMachine == true
			and d.Owned.A_Line == nil
			and type(d.Pets) == "table"
			and d.Pets[1] == "slime_cat"
			and d.Stats == nil
	end
	store["Player_8002"] = newer(nil)
	local p = Runtime.AddPlayer({ Name = "Newer", UserId = 8002 })
	Runtime.Advance(5)
	expect(p:GetAttribute("DataLoaded") ~= true, "a save from a newer version is not opened")
	expect(untouched(8002) and store["Player_8002"].Lock == nil, "it is left exactly as it was, without a lock")
	local kick = Runtime.Kicks[1]
	expect(
		kick ~= nil
			and kick.Player == p
			and string.find(kick.Message, "old version", 1, true) ~= nil
			and string.find(kick.Message, "progress is safe", 1, true) ~= nil
			and string.find(kick.Message, "rejoin", 1, true) ~= nil,
		"the player is told this server is older and asked to rejoin"
	)

	-- The same while the newer server still holds the lock: no waiting for a
	-- lock this server could never use.
	local lock = { JobId = "newer-server", Session = "theirs", Time = Runtime.Epoch + Runtime.Now() }
	store["Player_8003"] = newer(lock)
	local q = Runtime.AddPlayer({ Name = "Locked", UserId = 8003 })
	Runtime.Advance(5)
	expect(
		#Runtime.Kicks == 2 and Runtime.Kicks[2].Player == q,
		"a newer save that is still locked is turned away at once"
	)
	expect(untouched(8003) and store["Player_8003"].Lock.JobId == "newer-server", "and its lock is left alone")

	-- A save of this version with things this build doesn't know still opens.
	store["Player_8004"] =
		{ Data = { Version = 1, Cash = 500, Mystery = 3, Owned = { A_Dropper1 = true, Nope = true } } }
	local r = Runtime.AddPlayer({ Name = "Same", UserId = 8004 })
	Runtime.Advance(5)
	expect(
		r:GetAttribute("DataLoaded") == true and cash(r) == 500 and #Runtime.Kicks == 2,
		"a save of the current version opens as usual"
	)
	noUnexpectedWarnings("save_version", { "newer version" })
	report("save_version")
end)

local function saveShutdown(name: string, closeFirst: boolean)
	-- The server shuts down with a normal session, a leave-save stuck since an
	-- outage, and a save that is still loading. All three must end up saved
	-- and unlocked before BindToClose returns.
	start()
	local DataService = Runtime.Require(Runtime.Game().ServerScriptService.Server.Services.DataService)
	local ann = Runtime.AddPlayer({ Name = "Ann", UserId = 8101 })
	local pat = Runtime.AddPlayer({ Name = "Pat", UserId = 8102 })
	Runtime.Advance(5)
	touchButton(ann, "A_Dropper1")
	touchButton(pat, "A_Dropper1")
	Runtime.Advance(20)
	collect(ann)
	collect(pat)
	local annCash, patCash = DataService.Get(ann).Cash, DataService.Get(pat).Cash
	Runtime.DataStores.FailNext = 1e9
	Runtime.RemovePlayer(pat)
	Runtime.Advance(70, 0.5) -- Pat's leave-save is in the slow retries
	Runtime.DataStores.FailNext = 0
	expect(savedData(8102).Lock ~= nil, "(Pat's leave-save is still stuck)")

	Runtime.DataStores.Stores[SAVE_STORE]["Player_8103"] = { Data = { Cash = 500, Owned = { A_Dropper1 = true } } }
	Runtime.DataStores.Latency = 3
	Runtime.AddPlayer({ Name = "Mid", UserId = 8103 })
	Runtime.Advance(1)
	local t0 = Runtime.Now()
	local ok = Runtime.Shutdown(30, closeFirst)
	local took = Runtime.Now() - t0
	expect(ok and took < 12, string.format("shutdown finishes in time (%.1f s)", took))
	local annSave, patSave, midSave = savedData(8101), savedData(8102), savedData(8103)
	expect(annSave.Lock == nil and annSave.Data.Cash >= annCash, "a player online at shutdown is saved")
	expect(
		patSave.Lock == nil and patSave.Data.Cash >= patCash,
		"a leave-save stuck since an outage gets a last try at shutdown"
	)
	expect(midSave.Lock == nil and midSave.Data.Cash == 500, "a save that was still loading at shutdown is given back")
	Runtime.Advance(10)
	expect(
		savedData(8103).Lock == nil and savedData(8101).Lock == nil,
		"no lock appears after the server has shut down"
	)
	expect(#Runtime.Kicks == 0, "nobody is kicked by the shutdown")
	noUnexpectedWarnings(name, { "Save for", "Could not save", "Leaderboard" })
	report(name)
end

scenario("save_shutdown", function()
	saveShutdown("save_shutdown", false)
end)

scenario("save_shutdown_first", function()
	-- The same when BindToClose runs before the players are removed.
	saveShutdown("save_shutdown_first", true)
end)

scenario("save_rejoin", function()
	-- Leaving and coming straight back to the same server, with a failing or
	-- slow DataStore: the new session never starts from an older copy.
	start()
	local DataService = Runtime.Require(Runtime.Game().ServerScriptService.Server.Services.DataService)
	local function loaded(player: any): boolean
		Runtime.AdvanceUntil(function()
			return player:GetAttribute("DataLoaded") == true or #Runtime.Kicks > 0
		end, 200)
		return player:GetAttribute("DataLoaded") == true
	end
	local alice = Runtime.AddPlayer({ Name = "Alice", UserId = 5001 })
	Runtime.Advance(5)
	touchButton(alice, "A_Dropper1")
	Runtime.Advance(20)
	collect(alice)
	local before = DataService.Get(alice).Cash
	Runtime.DataStores.FailNext = 4
	Runtime.RemovePlayer(alice)
	Runtime.Advance(0.1)
	alice = Runtime.AddPlayer({ Name = "Alice", UserId = 5001 })
	local data = if loaded(alice) then DataService.Get(alice) else nil
	expect(
		data ~= nil and data.Owned.A_Dropper1 == true and data.Cash >= before,
		"a rejoin while the leave-save is failing sees the latest progress"
	)

	Runtime.Advance(10)
	collect(alice)
	before = DataService.Get(alice).Cash
	Runtime.DataStores.Latency = 5
	Runtime.RemovePlayer(alice)
	Runtime.Advance(0.1)
	alice = Runtime.AddPlayer({ Name = "Alice", UserId = 5001 })
	data = if loaded(alice) then DataService.Get(alice) else nil
	expect(data ~= nil and data.Cash >= before, "a rejoin while a slow leave-save is in flight waits for it")
	Runtime.DataStores.Latency = 0.15

	Runtime.Advance(5)
	for _ = 1, 3 do
		Runtime.RemovePlayer(alice)
		alice = Runtime.AddPlayer({ Name = "Alice", UserId = 5001 })
	end
	data = if loaded(alice) then DataService.Get(alice) else nil
	Runtime.Advance(5)
	expect(data ~= nil and data.Cash >= before, "three rejoins in a row keep the progress")
	Runtime.Advance(100, 0.5) -- autosave
	local saved = savedData(5001)
	expect(#Runtime.Kicks == 0, "nobody was kicked, and the autosave still owns the save")
	expect(saved.Lock ~= nil and saved.Data.Cash >= before, "the save in the store is up to date")
	Runtime.RemovePlayer(alice)
	Runtime.Advance(5)
	expect(savedData(5001).Lock == nil, "leaving gives the save back")
	noUnexpectedWarnings("save_rejoin", { "Save for", "Load attempt" })
	report("save_rejoin")
end)

scenario("save_hostile", function()
	-- Saves that are garbage, oversized or half-written must load without
	-- errors and come back out of the game well-formed.
	start()
	local DataService = Runtime.Require(Runtime.Game().ServerScriptService.Server.Services.DataService)
	Runtime.DataStores.Stores[SAVE_STORE] = Runtime.DataStores.Stores[SAVE_STORE] or {}
	local store = Runtime.DataStores.Stores[SAVE_STORE]
	local wrongTypes = {
		Cash = "1",
		Bank = {},
		Owned = { "A_Dropper1", 5, x = 1 },
		Receipts = { a = 1, 2, {} },
		Settings = 4,
		Stats = { PlayTime = "x", Joins = -5 },
		RedeemedCodes = { 1, 2 },
	}
	local huge = {
		DailyStreak = 1e300,
		LastDailyClaim = 1e300,
		LastSeen = 1e300,
		AdReadyAt = 1e300,
		Funnel = 1e300,
		FirstJoin = 1e300,
	}
	local saves: { { any } } = {
		{ "string", "garbage" },
		{ "number", 5 },
		{ "nodata", {} },
		{ "datastring", { Data = "x" } },
		{ "hugecash", { Data = { Cash = 1.7e308, Owned = { A_Dropper1 = true, A_Dropper2 = true } } } },
		{ "hugerebirth", { Data = { Cash = 10, Rebirths = 1e300, Owned = { A_Dropper1 = true } } } },
		{ "fracrebirth", { Data = { Cash = 10, Rebirths = 2.7, Owned = { A_Dropper1 = true } } } },
		{ "wrongtypes", { Data = wrongTypes } },
		{
			"hugeboost",
			{ Data = { BoostSeconds = 1e308, Bank = 1e308, TotalEarned = 1.7e308, Owned = { A_Dropper1 = true } } },
		},
		{ "orphan", { Data = { Cash = 5, Owned = { B_Line = true, C_Line = true, NOPE = true } } } },
		{ "locktypes", { Data = { Cash = 5 }, Lock = "x" } },
		{ "lockbad", { Data = { Cash = 5 }, Lock = { JobId = 5, Time = "now" } } },
		{ "streak", { Data = huge } },
		{ "badversion", { Data = { Cash = 5, Version = "9" } } },
	}
	for i, s in saves do
		store["Player_" .. (7000 + i)] = s[2]
	end
	local remotes = Runtime.Game().ReplicatedStorage.Remotes
	local players: { any } = {}
	local allLoaded = true
	local function useAndLeave()
		Runtime.Advance(20)
		for _, p in players do
			if DataService.Get(p) then
				pcall(collect, p)
				Runtime.Spawn(function()
					return remotes.ClaimDaily.OnServerInvoke(p)
				end)
				Runtime.Spawn(function()
					return remotes.RequestRebirth.OnServerInvoke(p)
				end)
				Runtime.Advance(1)
			else
				allLoaded = false
				print("  not loaded: " .. p.Name)
			end
		end
		Runtime.Advance(95, 0.5) -- autosave
		for _, p in players do
			Runtime.RemovePlayer(p)
		end
		Runtime.Advance(10, 0.5)
		players = {}
	end
	for i, s in saves do
		-- There are 8 plots.
		if #players == 7 then
			useAndLeave()
		end
		table.insert(players, Runtime.AddPlayer({ Name = s[1], UserId = 7000 + i }))
		Runtime.Advance(3)
	end
	useAndLeave()
	expect(allLoaded, "every damaged save loads")
	local function finite(v: any): boolean
		return type(v) == "number" and v == v and v ~= math.huge and v >= 0
	end
	for i, s in saves do
		local saved = savedData(7000 + i)
		local d = if type(saved) == "table" then saved.Data else nil
		local good = type(d) == "table"
			and saved.Lock == nil
			and finite(d.Cash)
			and finite(d.Bank)
			and finite(d.TotalEarned)
			and finite(d.Rebirths)
			and d.Rebirths == math.floor(d.Rebirths)
			and d.Version == 1
			and type(d.Owned) == "table"
			and type(d.Stats) == "table"
		expect(good, "the '" .. s[1] .. "' save comes back well-formed and unlocked")
	end
	expect(#Runtime.Kicks == 0, "nobody is kicked over a damaged save")
	noUnexpectedWarnings("save_hostile", {})
	report("save_hostile")
end)

scenario("save_fuzz", function()
	-- Four players join, play and leave at random while the DataStore is slow
	-- and sometimes failing. Nobody may ever load less than they left with.
	start()
	local DataService = Runtime.Require(Runtime.Game().ServerScriptService.Server.Services.DataService)
	math.randomseed(tonumber(process.args[2]) or 7)
	local function between(lo: number, hi: number): number
		return lo + math.random() * (hi - lo)
	end
	local ids = { 9001, 9002, 9003, 9004 }
	local live: { [number]: any } = {}
	local lastLeft: { [number]: number } = {}
	local pendingCheck: { [any]: number } = {}
	local compared, lost = 0, 0
	for _ = 1, 150 do
		Runtime.DataStores.Latency = between(0.05, 6)
		if math.random() < 0.15 then
			Runtime.DataStores.FailNext = math.random(1, 4)
		end
		-- Now and then a write lands although its request fails.
		if math.random() < 0.1 then
			Runtime.DataStores.CommitThenFailNext = math.random(1, 2)
		end
		local id = ids[math.random(1, #ids)]
		local p = live[id]
		if p then
			if math.random() < 0.5 then
				local d = DataService.Get(p)
				if d then
					lastLeft[id] = d.Stats.PlayTime
				end
				Runtime.RemovePlayer(p)
				live[id] = nil
			elseif DataService.Get(p) and p.Character then
				pcall(buyCheapest, p)
			end
		else
			p = Runtime.AddPlayer({ Name = "U" .. id, UserId = id })
			live[id] = p
			pendingCheck[p] = id
		end
		Runtime.Advance(between(0.05, 12), 0.1)
		for player, playerId in pendingCheck do
			local d = DataService.Get(player)
			if d then
				if lastLeft[playerId] then
					compared += 1
					if d.Stats.PlayTime + 1e-6 < lastLeft[playerId] then
						lost += 1
						print(
							string.format(
								"  lost progress: user %d loaded play time %.2f, left with %.2f",
								playerId,
								d.Stats.PlayTime,
								lastLeft[playerId]
							)
						)
					end
					lastLeft[playerId] = nil
				end
				pendingCheck[player] = nil
			elseif player.Parent == nil then
				pendingCheck[player] = nil
			end
		end
	end
	Runtime.DataStores.Latency = 0.15
	Runtime.DataStores.FailNext = 0
	expect(Runtime.Shutdown(30), "shutdown finishes")
	Runtime.Advance(60)
	local locks = 0
	for _, id in ids do
		local saved = savedData(id)
		if saved and saved.Lock then
			locks += 1
		end
	end
	expect(compared >= 10, "(players rejoined often enough to compare: " .. compared .. ")")
	expect(lost == 0, "no rejoin ever loaded less than the player left with (" .. lost .. " of " .. compared .. ")")
	expect(locks == 0, "no lock is left behind after shutdown (" .. locks .. ")")
	for _, k in Runtime.Kicks do
		expect(
			string.find(k.Message, "could not load", 1, true) ~= nil,
			"nobody is kicked for anything but a failed load: " .. k.Message
		)
	end
	noUnexpectedWarnings("save_fuzz", { "Save for", "Load attempt", "Could not save", "Leaderboard" })
	report("save_fuzz")
end)

scenario("save_lost_answer", function()
	-- Roblox can report a failed write that did land. A leave-save like that
	-- has already given the lock up, and the player comes straight back to
	-- the same server: the new session must still be able to save.
	start()
	local DataService = Runtime.Require(Runtime.Game().ServerScriptService.Server.Services.DataService)
	local function rejoin(userId: number): any
		local player = Runtime.AddPlayer({ Name = "Alice", UserId = userId })
		Runtime.AdvanceUntil(function()
			return player:GetAttribute("DataLoaded") == true or #Runtime.Kicks > 0
		end, 30)
		return player
	end
	local function play(player: any, rounds: number)
		for _ = 1, rounds do
			Runtime.Advance(10, 0.5)
			collect(player)
			buyCheapest(player)
		end
	end
	Runtime.AddPlayer({ Name = "Bob", UserId = 2202 }) -- keeps the server alive
	local alice = Runtime.AddPlayer({ Name = "Alice", UserId = 2201 })
	Runtime.Advance(5)
	touchButton(alice, "A_Dropper1")
	Runtime.Advance(100, 0.5) -- an autosave
	Runtime.DataStores.CommitThenFailNext = 1
	Runtime.RemovePlayer(alice)
	Runtime.Advance(1)
	expect(savedData(2201).Lock == nil, "(the leave-save landed, though its request failed)")
	alice = rejoin(2201)
	expect(alice:GetAttribute("DataLoaded") == true, "the player can come straight back")
	play(alice, 11) -- past an autosave
	expect(#Runtime.Kicks == 0, "the autosave does not mistake the session for one taken over elsewhere")
	local items = DataService.Get(alice).Stats.ItemsBought
	expect(savedData(2201).Lock ~= nil and items > 1, "(the new session holds the lock and made progress)")
	Runtime.RemovePlayer(alice)
	Runtime.Advance(5)
	local saved = savedData(2201)
	expect(saved.Lock == nil and saved.Data.Stats.ItemsBought == items, "the new session's progress is saved")

	-- The same at the start of an outage: the lost answer is followed by
	-- requests that just fail, and the player plays through it.
	alice = rejoin(2201)
	Runtime.Advance(3)
	Runtime.DataStores.CommitThenFailNext = 1
	Runtime.RemovePlayer(alice)
	Runtime.Advance(1)
	Runtime.DataStores.FailNext = 1e9
	alice = rejoin(2201)
	expect(alice:GetAttribute("DataLoaded") == true, "during the outage the player is carried over")
	play(alice, 6)
	local data = DataService.Get(alice)
	items = data.Stats.ItemsBought
	local playTime = data.Stats.PlayTime
	Runtime.DataStores.FailNext = 0
	Runtime.Advance(100, 0.5) -- an autosave
	saved = savedData(2201)
	expect(#Runtime.Kicks == 0, "the carried-over session is not kicked when the outage ends")
	expect(
		saved.Lock ~= nil and saved.Data.Stats.ItemsBought == items and saved.Data.Stats.PlayTime >= playTime,
		"it takes back the save it released itself, and the outage's progress is saved"
	)

	-- A release marker only counts until someone else opens the save.
	Runtime.DataStores.CommitThenFailNext = 1
	Runtime.RemovePlayer(alice)
	Runtime.Advance(1)
	local store = Runtime.DataStores.Stores[SAVE_STORE]
	store["Player_2201"] = { Data = { Cash = 54321, Owned = { A_Dropper1 = true } } } -- played and left elsewhere
	Runtime.Advance(40, 0.5)
	saved = savedData(2201)
	expect(
		saved.Data.Cash == 54321 and saved.Lock == nil,
		"a leave-save never overwrites a save someone else has opened since"
	)

	-- A leave-save stuck here while the player played on another server and
	-- left it. Back on this server, with the store answering again, they get
	-- the newer copy from the store, not this server's old one.
	alice = rejoin(2201)
	Runtime.DataStores.FailNext = 1e9
	Runtime.RemovePlayer(alice)
	Runtime.Advance(20, 0.5)
	store["Player_2201"] = { Data = { Cash = 99999, Owned = { A_Dropper1 = true } } }
	Runtime.DataStores.FailNext = 0
	alice = rejoin(2201)
	data = DataService.Get(alice)
	expect(
		data ~= nil and data.Cash == 99999,
		"a rejoin never plays on a copy older than the store's when the store answers"
	)
	Runtime.Advance(100, 0.5)
	expect(#Runtime.Kicks == 0 and savedData(2201).Data.Cash >= 99999, "and nobody is kicked")
	noUnexpectedWarnings(
		"save_lost_answer",
		{ "Save for", "Load attempt", "Could not save", "was taken over by another server", "Leaderboard" }
	)
	report("save_lost_answer")
end)

scenario("save_receipt_rejoin", function()
	-- A Robux purchase during an outage; the buyer leaves and comes back to
	-- the same server while the leave-save is stuck. Roblox offers the receipt
	-- again: it may only be confirmed once the grant is in the store.
	start({ TestIds = true })
	local processReceipt = Runtime.Game():GetService("MarketplaceService").ProcessReceipt
	local function offer(): any
		return Runtime.Await(function()
			return processReceipt({
				PlayerId = 2101,
				ProductId = TEST_IDS.CashSmall,
				PurchaseId = "p-outage",
				CurrencySpent = 25,
				CurrencyType = Enum.CurrencyType.Robux,
				PlaceIdWherePurchased = 0,
			})
		end, 60)
	end
	local function inStore(): boolean
		return table.find(savedData(2101).Data.Receipts, "p-outage") ~= nil
	end
	Runtime.AddPlayer({ Name = "Bob", UserId = 2102 })
	local alice = Runtime.AddPlayer({ Name = "Alice", UserId = 2101 })
	Runtime.Advance(8)
	touchButton(alice, "A_Dropper1")
	Runtime.Advance(100, 0.5) -- an autosave
	Runtime.DataStores.FailNext = 1e9
	expect(offer() == Enum.ProductPurchaseDecision.NotProcessedYet, "(a purchase during the outage is not confirmed)")
	local paid = cash(alice)
	Runtime.RemovePlayer(alice)
	Runtime.Advance(5)
	alice = Runtime.AddPlayer({ Name = "Alice", UserId = 2101 })
	Runtime.AdvanceUntil(function()
		return alice:GetAttribute("DataLoaded") == true
	end, 30)
	expect(
		alice:GetAttribute("DataLoaded") == true and cash(alice) >= paid,
		"(the buyer is carried over with the purchase)"
	)
	expect(
		offer() == Enum.ProductPurchaseDecision.NotProcessedYet and not inStore(),
		"a receipt offered again after the rejoin is not confirmed while its grant is unsaved"
	)
	expect(cash(alice) < paid * 2, "and it is not granted twice")
	Runtime.DataStores.FailNext = 0
	expect(
		offer() == Enum.ProductPurchaseDecision.PurchaseGranted and inStore(),
		"once the store is back it is saved, then confirmed"
	)
	local requests = Runtime.DataStores.Requests
	expect(
		offer() == Enum.ProductPurchaseDecision.PurchaseGranted and Runtime.DataStores.Requests == requests,
		"after that a repeat offer is confirmed without another save"
	)
	expect(#Runtime.Kicks == 0, "nobody was kicked")
	report("save_receipt_rejoin")
end)

scenario("save_shutdown_load", function()
	-- Only a load is in flight when the server shuts down.
	start()
	Runtime.DataStores.Stores[SAVE_STORE] = Runtime.DataStores.Stores[SAVE_STORE] or {}
	local store = Runtime.DataStores.Stores[SAVE_STORE]
	store["Player_8301"] = { Data = { Cash = 500, Owned = { A_Dropper1 = true } } }
	Runtime.DataStores.Latency = 3
	Runtime.AddPlayer({ Name = "Mid", UserId = 8301 })
	Runtime.Advance(1)
	local t0 = Runtime.Now()
	local ok = Runtime.Shutdown(30)
	local took = Runtime.Now() - t0
	expect(
		ok and took > 4 and took < 10,
		string.format("BindToClose waits for the load and its release (%.1f s)", took)
	)
	expect(store["Player_8301"].Lock == nil, "no lock is held when BindToClose returns")
	-- The real server is gone by now: a lock written from here on would stay.
	Runtime.Advance(2.5)
	expect(store["Player_8301"].Lock == nil and store["Player_8301"].Data.Cash == 500, "and none appears just after")
	report("save_shutdown_load")
end)

scenario("save_shutdown_stuck", function()
	-- Only a leave-save stuck since an outage is left when the server shuts down.
	start()
	local pat = Runtime.AddPlayer({ Name = "Pat", UserId = 8302 })
	Runtime.Advance(5)
	touchButton(pat, "A_Dropper1")
	Runtime.Advance(20)
	Runtime.DataStores.FailNext = 1e9
	Runtime.RemovePlayer(pat)
	Runtime.Advance(70, 0.5)
	expect(savedData(8302).Lock ~= nil, "(the leave-save is stuck)")
	Runtime.DataStores.FailNext = 0
	Runtime.DataStores.Latency = 3
	local t0 = Runtime.Now()
	local ok = Runtime.Shutdown(30)
	local took = Runtime.Now() - t0
	expect(
		ok and took > 2 and took < 6,
		string.format("BindToClose waits for the stuck save's last try (%.1f s)", took)
	)
	expect(savedData(8302).Lock == nil, "the save is written and unlocked when BindToClose returns")
	noUnexpectedWarnings("save_shutdown_stuck", { "Save for", "Could not save", "Leaderboard" })
	report("save_shutdown_stuck")
end)

scenario("save_shutdown_stay", function()
	-- BindToClose runs while the players are still in the game (Roblox
	-- removes them in its own time): two of them are still loading.
	start()
	Runtime.DataStores.Stores[SAVE_STORE] = Runtime.DataStores.Stores[SAVE_STORE] or {}
	local store = Runtime.DataStores.Stores[SAVE_STORE]
	store["Player_8401"] = { Data = { Cash = 500, Owned = { A_Dropper1 = true } } }
	store["Player_8402"] = {
		Data = { Cash = 700 },
		Lock = { JobId = "other", Session = "theirs", Time = Runtime.Epoch + Runtime.Now() },
	}
	Runtime.DataStores.Latency = 3
	local mid = Runtime.AddPlayer({ Name = "Mid", UserId = 8401 })
	local wai = Runtime.AddPlayer({ Name = "Wai", UserId = 8402 })
	Runtime.Advance(1)
	local t0 = Runtime.Now()
	local ok = Runtime.Shutdown(40, true, true)
	local took = Runtime.Now() - t0
	expect(ok and took < 12, string.format("BindToClose does not sit out its deadline (%.1f s)", took))
	expect(store["Player_8401"].Lock == nil, "a load that lands during shutdown is given straight back")
	expect(mid:GetAttribute("DataLoaded") ~= true, "and its session never starts")
	expect(
		store["Player_8402"].Lock.JobId == "other" and wai:GetAttribute("DataLoaded") ~= true,
		"a player waiting for a locked save stops waiting and takes nothing over"
	)
	expect(#Runtime.Kicks == 0, "nobody is kicked by the shutdown")
	Runtime.Advance(30)
	expect(
		store["Player_8401"].Lock == nil and store["Player_8402"].Lock.JobId == "other",
		"nothing is locked afterwards"
	)
	report("save_shutdown_stay")
end)

scenario("save_lockwait", function()
	-- How long a joining player waits for a save another server still holds,
	-- and what counts toward giving up on a load.
	start()
	Runtime.DataStores.Stores[SAVE_STORE] = Runtime.DataStores.Stores[SAVE_STORE] or {}
	local store = Runtime.DataStores.Stores[SAVE_STORE]
	local function locked(userId: number)
		store["Player_" .. userId] = {
			Data = { Cash = 100, Owned = { A_Dropper1 = true } },
			Lock = { JobId = "old-server", Session = "theirs", Time = Runtime.Epoch + Runtime.Now() },
		}
	end
	local function released(userId: number)
		store["Player_" .. userId] = { Data = { Cash = 900, Owned = { A_Dropper1 = true } }, ReleasedBy = "theirs" }
	end
	local function waitLoaded(player: any): boolean
		return Runtime.AdvanceUntil(function()
			return player:GetAttribute("DataLoaded") == true or #Runtime.Kicks > 0
		end, 120) and player:GetAttribute("DataLoaded") == true
	end

	-- The old server crashed: its lock is taken over, but not too soon.
	locked(3301)
	local t0 = Runtime.Now()
	local carol = Runtime.AddPlayer({ Name = "Carol", UserId = 3301 })
	local ok = waitLoaded(carol)
	local took = Runtime.Now() - t0
	expect(
		ok and took >= 65 and took <= 80,
		string.format("a crashed server's lock is taken over after 65 to 80 s (%.1f s)", took)
	)
	expect(cash(carol) == 100, "(with the copy that was in the store)")

	-- The old server is still retrying and its leave-save lands a minute in
	-- (two slow retries after an outage): the player gets that save.
	locked(3302)
	local dan = Runtime.AddPlayer({ Name = "Dan", UserId = 3302 })
	Runtime.Advance(60)
	expect(dan:GetAttribute("DataLoaded") ~= true, "after 60 s the new server is still waiting for the old one")
	released(3302)
	expect(waitLoaded(dan) and cash(dan) == 900, "so a leave-save that lands a minute in is what the player gets")

	-- Failed requests don't use up the lock wait, and lock waits don't count
	-- as failed requests.
	locked(3303)
	Runtime.DataStores.FailNext = 5
	local eve = Runtime.AddPlayer({ Name = "Eve", UserId = 3303 })
	Runtime.Advance(50)
	expect(
		eve:GetAttribute("DataLoaded") ~= true and #Runtime.Kicks == 0,
		"five failed requests don't make the server take a locked save over"
	)
	released(3303)
	expect(waitLoaded(eve) and cash(eve) == 900, "it still waits for the other server's save")

	locked(3304)
	local fay = Runtime.AddPlayer({ Name = "Fay", UserId = 3304 })
	Runtime.Advance(40) -- several lock waits
	Runtime.DataStores.FailNext = 5
	Runtime.Advance(34) -- five failed requests: 2 + 4 + 6 + 8 + 10 s apart
	expect(
		#Runtime.Kicks == 0 and Runtime.DataStores.FailNext == 0,
		"lock waits followed by five failed requests don't kick the player"
	)
	expect(waitLoaded(fay), "who gets in once the lock wait is over")

	-- Six failed requests in a row do: no blank save is handed out.
	Runtime.DataStores.FailNext = 1e9
	local requests = Runtime.DataStores.Requests
	local gus = Runtime.AddPlayer({ Name = "Gus", UserId = 3305 })
	Runtime.AdvanceUntil(function()
		return #Runtime.Kicks > 0
	end, 60, 0.5)
	local tries = Runtime.DataStores.Requests - requests
	Runtime.DataStores.FailNext = 0
	local kick = Runtime.Kicks[1]
	expect(
		kick ~= nil and kick.Player == gus and gus:GetAttribute("DataLoaded") ~= true and savedData(3305) == nil,
		"a load that keeps failing kicks the player and writes nothing"
	)
	expect(tries >= 6 and tries <= 8, "after six tries (" .. tries .. " requests, other services included)")
	noUnexpectedWarnings("save_lockwait", { "Load attempt" })
	report("save_lockwait")
end)

scenario("save_lost_load", function()
	-- A load whose write lands although its request fails has taken the lock.
	-- If the load is then given up, the lock must be given back.
	start()
	Runtime.DataStores.Stores[SAVE_STORE] = Runtime.DataStores.Stores[SAVE_STORE] or {}
	local store = Runtime.DataStores.Stores[SAVE_STORE]
	store["Player_4401"] = { Data = { Cash = 500, Owned = { A_Dropper1 = true } } }
	Runtime.DataStores.CommitThenFailNext = 1
	local lou = Runtime.AddPlayer({ Name = "Lou", UserId = 4401 })
	Runtime.Advance(1) -- the write landed; the next try is 2 s away
	expect(store["Player_4401"].Lock ~= nil, "(the load's write landed, though its request failed)")
	Runtime.RemovePlayer(lou)
	Runtime.Advance(5)
	expect(
		store["Player_4401"].Lock == nil and store["Player_4401"].Data.Cash == 500,
		"a player who leaves after such a load leaves no lock behind, and the save is unchanged"
	)

	-- Giving up never touches a lock that is not this load's own.
	store["Player_4403"] = { Data = { Cash = 300 } }
	Runtime.DataStores.FailNext = 1
	local ned = Runtime.AddPlayer({ Name = "Ned", UserId = 4403 })
	Runtime.Advance(1)
	store["Player_4403"].Lock = { JobId = "other", Session = "theirs", Time = Runtime.Epoch + Runtime.Now() }
	Runtime.RemovePlayer(ned)
	Runtime.Advance(5)
	expect(
		store["Player_4403"].Lock ~= nil and store["Player_4403"].Lock.JobId == "other",
		"another server's lock is left alone"
	)

	-- The tries run out (the player is kicked) after one of them landed.
	store["Player_4404"] = { Data = { Cash = 400 } }
	Runtime.DataStores.CommitThenFailNext = 1
	local kay = Runtime.AddPlayer({ Name = "Kay", UserId = 4404 })
	Runtime.Advance(1)
	Runtime.DataStores.FailNext = 1e9
	Runtime.AdvanceUntil(function()
		return #Runtime.Kicks > 0
	end, 60, 0.5)
	expect(
		#Runtime.Kicks == 1 and Runtime.Kicks[1].Player == kay and store["Player_4404"].Lock ~= nil,
		"(the load failed and left its lock)"
	)
	Runtime.DataStores.FailNext = 0
	Runtime.Advance(12)
	expect(store["Player_4404"].Lock == nil, "a load that ran out of tries gives its lock back when the store answers")

	-- The server shuts down between the tries.
	store["Player_4402"] = { Data = { Cash = 700, Owned = { A_Dropper1 = true } } }
	Runtime.DataStores.CommitThenFailNext = 1
	Runtime.DataStores.Latency = 3
	Runtime.AddPlayer({ Name = "Sam", UserId = 4402 })
	Runtime.Advance(3.5)
	expect(store["Player_4402"].Lock ~= nil, "(Sam's load wrote its lock too)")
	local ok = Runtime.Shutdown(30)
	expect(ok and store["Player_4402"].Lock == nil, "BindToClose waits until that lock is given back")
	noUnexpectedWarnings("save_lost_load", { "Load attempt" })
	report("save_lost_load")
end)

scenario("save_rejoin_leave", function()
	-- The player rejoins during an outage and leaves again while the rejoin's
	-- save try is still waiting for an answer. No session starts, so the old
	-- leave-save must keep going and land once the store is back.
	start()
	local DataService = Runtime.Require(Runtime.Game().ServerScriptService.Server.Services.DataService)
	Runtime.AddPlayer({ Name = "Bob", UserId = 2902 }) -- keeps the server alive
	local alice = Runtime.AddPlayer({ Name = "Alice", UserId = 2901 })
	Runtime.Advance(5)
	touchButton(alice, "A_Dropper1")
	Runtime.Advance(100, 0.5) -- an autosave
	Runtime.DataStores.FailNext = 1e9
	for _ = 1, 4 do
		Runtime.Advance(10, 0.5)
		collect(alice)
		buyCheapest(alice)
	end
	local items = DataService.Get(alice).Stats.ItemsBought
	Runtime.RemovePlayer(alice)
	Runtime.Advance(40, 0.5)
	Runtime.DataStores.Latency = 4
	local again = Runtime.AddPlayer({ Name = "Alice", UserId = 2901 })
	Runtime.Advance(1) -- the rejoin's save try is in flight
	Runtime.RemovePlayer(again)
	Runtime.Advance(10)
	expect(again:GetAttribute("DataLoaded") ~= true, "(no session started for the short visit)")
	Runtime.DataStores.Latency = 0.15
	Runtime.DataStores.FailNext = 0
	Runtime.Advance(70, 0.5)
	local saved = savedData(2901)
	expect(
		saved.Lock == nil and saved.Data.Stats.ItemsBought == items and items > 1,
		string.format("the leave-save still lands with every item (%d of %d)", saved.Data.Stats.ItemsBought, items)
	)
	expect(#Runtime.Kicks == 0, "nobody was kicked")
	noUnexpectedWarnings("save_rejoin_leave", { "Save for", "Could not save", "Leaderboard" })
	report("save_rejoin_leave")
end)

scenario("save_carried_hop", function()
	-- A leave-save lands with a lost answer, the player is carried over during
	-- the outage, plays, and leaves. The store shows no lock for that session,
	-- so it must get its save in quickly once the store answers: before
	-- another server's load, which retries every few seconds.
	start()
	local DataService = Runtime.Require(Runtime.Game().ServerScriptService.Server.Services.DataService)
	Runtime.DataStores.Stores[SAVE_STORE] = Runtime.DataStores.Stores[SAVE_STORE] or {}
	local store = Runtime.DataStores.Stores[SAVE_STORE]
	Runtime.AddPlayer({ Name = "Bob", UserId = 2702 }) -- keeps the server alive
	local alice = Runtime.AddPlayer({ Name = "Alice", UserId = 2701 })
	Runtime.Advance(5)
	touchButton(alice, "A_Dropper1")
	Runtime.Advance(100, 0.5) -- an autosave
	Runtime.DataStores.CommitThenFailNext = 1
	Runtime.RemovePlayer(alice)
	Runtime.Advance(1)
	Runtime.DataStores.FailNext = 1e9
	alice = Runtime.AddPlayer({ Name = "Alice", UserId = 2701 })
	Runtime.AdvanceUntil(function()
		return alice:GetAttribute("DataLoaded") == true
	end, 30)
	expect(DataService.IsCarriedOver(alice), "(the player is carried over, with no lock in the store)")
	for _ = 1, 3 do
		Runtime.Advance(10, 0.5)
		collect(alice)
		buyCheapest(alice)
	end
	-- Still playing when the store comes back: the lock is retaken within
	-- seconds, not at the next autosave.
	Runtime.DataStores.FailNext = 0
	Runtime.Advance(7)
	local saved = savedData(2701)
	expect(
		saved.Lock ~= nil and not DataService.IsCarriedOver(alice),
		"a carried-over session takes its lock back within seconds of the store answering"
	)
	local requests = Runtime.DataStores.Requests
	Runtime.Advance(20)
	expect(Runtime.DataStores.Requests == requests, "and then stops the extra saves")

	-- Again, but this time the player leaves during the outage.
	Runtime.DataStores.CommitThenFailNext = 1
	Runtime.RemovePlayer(alice)
	Runtime.Advance(1)
	Runtime.DataStores.FailNext = 1e9
	alice = Runtime.AddPlayer({ Name = "Alice", UserId = 2701 })
	Runtime.AdvanceUntil(function()
		return alice:GetAttribute("DataLoaded") == true
	end, 30)
	for _ = 1, 2 do
		Runtime.Advance(10, 0.5)
		collect(alice)
		buyCheapest(alice)
	end
	local items = DataService.Get(alice).Stats.ItemsBought
	Runtime.RemovePlayer(alice)
	Runtime.Advance(12, 0.5)
	expect(
		store["Player_2701"].Lock == nil and store["Player_2701"].Data.Stats.ItemsBought < items,
		"(the store shows an older, unlocked save)"
	)
	Runtime.DataStores.FailNext = 0
	Runtime.Advance(4)
	saved = savedData(2701)
	expect(
		saved.Lock == nil and saved.Data.Stats.ItemsBought == items,
		"a carried-over session's leave-save lands within 4 s of the store answering"
	)
	expect(#Runtime.Kicks == 0, "nobody was kicked")
	noUnexpectedWarnings("save_carried_hop", { "Save for", "Load attempt", "Could not save", "Leaderboard" })
	report("save_carried_hop")
end)

scenario("top_ups_early_load", function()
	-- A save that is ready before MarketService has started asking Roblox
	-- about the player's passes (handlers run in no set order, and a load
	-- need not wait). Top-ups owed from the last visit must not be settled as
	-- "pass not owned" just because nobody has asked yet.
	start({ TestIds = true })
	local DataService = Runtime.Require(Runtime.Game().ServerScriptService.Server.Services.DataService)
	local stores = Runtime.DataStores.Stores
	stores[SAVE_STORE] = stores[SAVE_STORE] or {}
	Runtime.AddPlayer({ Name = "Bob", UserId = 9302 }) -- keeps the server alive
	for _, reversed in { false, true } do
		local userId = if reversed then 9312 else 9311
		local name = if reversed then "handlers reversed" else "handlers in order"
		Runtime.PassOutageUntil = math.huge
		Runtime.OwnedPasses[userId] = { [TEST_IDS.DoubleCash] = true }
		stores[SAVE_STORE]["Player_" .. userId] = { Data = { Cash = 0, Owned = SMALL_FACTORY } }
		local pia = Runtime.AddPlayer({ Name = "Pia", UserId = userId })
		Runtime.Advance(40, 0.5) -- the pass checks give up waiting
		local claimed = Runtime.Await(function()
			return Runtime.Game().ReplicatedStorage.Remotes.ClaimDaily.OnServerInvoke(pia)
		end, 5)
		local owed = #DataService.Get(pia).PendingTopUps
		local paid = cash(pia)
		expect(
			claimed == true and owed >= 1 and paid > 0,
			name .. ": (a daily reward paid during the pass outage is owed a top-up)"
		)
		Runtime.RemovePlayer(pia)
		Runtime.Advance(5)
		expect(#savedData(userId).Data.PendingTopUps == owed, name .. ": (it is in her save)")
		-- The DataStore answers at once: her save is loaded inside the
		-- PlayerAdded handler that asked for it.
		Runtime.DataStores.Latency = 0
		Runtime.ReverseHandlers = reversed
		pia = Runtime.AddPlayer({ Name = "Pia", UserId = userId })
		Runtime.ReverseHandlers = false
		expect(pia:GetAttribute("DataLoaded") == true, name .. ": (her save loaded without waiting)")
		Runtime.DataStores.Latency = 0.15
		Runtime.Advance(2)
		local data = DataService.Get(pia)
		expect(data ~= nil and #data.PendingTopUps == owed, name .. ": the owed top-up is still there after the rejoin")
		Runtime.PassOutageUntil = 0
		Runtime.AdvanceUntil(function()
			return pia:GetAttribute("Pass_DoubleCash") == true
		end, 120, 0.5)
		Runtime.Advance(3)
		expect(
			notified(pia, "for your daily reward") == 1
				and cash(pia) > paid
				and #DataService.Get(pia).PendingTopUps == 0,
			string.format("%s: it is paid once Roblox says she owns 2x Cash ($%d, then $%d)", name, paid, cash(pia))
		)
		Runtime.RemovePlayer(pia)
		Runtime.Advance(5)
	end
	report("top_ups_early_load")
end)

scenario("referral_queue_leave", function()
	-- Rewards wait in the referral store for an inviter who was offline. They
	-- are taken out when the inviter joins: if the inviter has left again by
	-- the time the store answers, they must go back, not vanish.
	start()
	local stores = Runtime.DataStores.Stores
	local QUEUE = "SlimeFactory_Referrals_v1/global"
	stores[QUEUE] = stores[QUEUE] or {}
	stores[SAVE_STORE] = stores[SAVE_STORE] or {}
	Runtime.AddPlayer({ Name = "Bob", UserId = 9702 }) -- keeps the server alive
	local function visit(userId: number, stay: number): any
		local ivy = Runtime.AddPlayer({ Name = "Ivy", UserId = userId })
		Runtime.AdvanceUntil(function()
			return ivy:GetAttribute("DataLoaded") == true
		end, 10, 0.05)
		Runtime.Advance(stay, 0.05)
		Runtime.RemovePlayer(ivy)
		Runtime.Advance(8)
		return ivy
	end
	local function late(player: any): number
		local count = 0
		for _, e in Runtime.AnalyticsLog do
			if e.UserId == player.UserId and e.Phase == "Gone" then
				count += 1
			end
		end
		return count
	end
	for i, stay in { 5, 0.25, 0.05 } do
		local userId = 9710 + i
		stores[QUEUE]["Inviter_" .. userId] = 2
		stores[SAVE_STORE]["Player_" .. userId] = { Data = { Cash = 100, Stats = { Joins = 4 } } }
		local ivy = visit(userId, stay)
		local saved = savedData(userId).Data
		local queued = stores[QUEUE]["Inviter_" .. userId] or 0
		expect(
			saved.Referral.Rewards + queued == 2,
			string.format(
				"leaving %.2f s after loading loses no reward (%d saved, %d still waiting)",
				stay,
				saved.Referral.Rewards,
				queued
			)
		)
		expect(
			saved.BoostSeconds > 0 == (saved.Referral.Rewards > 0),
			"a reward counted in the save came with its boost"
		)
		expect(late(ivy) == 0, "nothing is reported for a player who has already left")
		if queued > 0 then
			-- What went back is paid on the next visit.
			visit(userId, 5)
			saved = savedData(userId).Data
			expect(
				saved.Referral.Rewards == 2
					and (stores[QUEUE]["Inviter_" .. userId] or 0) == 0
					and saved.BoostSeconds > 0,
				"rewards put back in the queue are paid on the next visit"
			)
		end
	end
	noUnexpectedWarnings("referral_queue_leave")
	report("referral_queue_leave")
end)

scenario("top_ups_late_order", function()
	-- A returning player with 2x Cash finished yesterday's daily Earn order
	-- without claiming it, and is still owed a top-up from their last visit.
	-- The late order is paid while the save's load callbacks run, before
	-- Roblox has said which passes they own. Recording its top-up must not
	-- wipe the one owed from before, nor be read back as a second record.
	start({ TestIds = true })
	local game = Runtime.Game()
	local Logic = Runtime.Require(game.ReplicatedStorage.Shared.Logic)
	local Catalog = Runtime.Require(game.ReplicatedStorage.Shared.Catalog)
	local DataService = Runtime.Require(game.ServerScriptService.Server.Services.DataService)
	local stores = Runtime.DataStores.Stores
	stores[SAVE_STORE] = stores[SAVE_STORE] or {}
	-- A Rebirth-1 factory earning about $150 a second: its Earn order pays
	-- more than the order's minimum, so 2x Cash raises it.
	local owned = {}
	for _, item in Catalog.Items do
		if item.MinRebirth <= 1 then
			owned[item.Id] = true
			local probe = Logic.NewData(0)
			probe.Rebirths = 1
			probe.Owned = owned
			if Logic.RewardIncome(probe, Logic.NewContext()) >= 140 then
				break
			end
		end
	end
	Runtime.AddPlayer({ Name = "Bob", UserId = 9402 }) -- keeps the server alive
	for i, mode in { "slow pass answer", "load finishes first", "load first, handlers reversed" } do
		local userId = 9410 + i
		local today = math.floor((Runtime.Epoch + Runtime.Now()) / 86400)
		stores[SAVE_STORE]["Player_" .. userId] = {
			Data = {
				Cash = 0,
				Rebirths = 1,
				Owned = table.clone(owned),
				Stats = { PlayTime = 3600, Joins = 3 },
				-- Owed from the last visit: a daily reward paid while Roblox
				-- could not check passes ($1,000 paid, $2,000 with 2x Cash).
				PendingTopUps = {
					{
						Passes = { "DoubleCash" },
						Amounts = { 2000 },
						Paid = 1000,
						Label = "your daily reward",
						ToBank = false,
						Transaction = "TimedReward",
						Sku = "DailyReward",
					},
				},
				Orders = {
					Index = 1,
					Collects = 0,
					Gifts = 0,
					Income = 1000,
					Day = today - 1,
					Picks = { "Earn", "Build", "Play" },
					Base = { 0, 0, 0 },
					Goal = { 10, 1000, 100000 },
					Claimed = { false, false, false },
					Bonus = false,
				},
			},
		}
		Runtime.OwnedPasses[userId] = { [TEST_IDS.DoubleCash] = true }
		-- Roblox answers about the pass 5 s late: slow, not an outage.
		Runtime.PassHangUntil[TEST_IDS.DoubleCash] = Runtime.Now() + 5
		if i > 1 then
			Runtime.DataStores.Latency = 0 -- the save loads inside PlayerAdded
		end
		Runtime.ReverseHandlers = i == 3
		local pia = Runtime.AddPlayer({ Name = "Pia", UserId = userId })
		Runtime.ReverseHandlers = false
		Runtime.DataStores.Latency = 0.15
		Runtime.AdvanceUntil(function()
			return pia:GetAttribute("DataLoaded") == true
		end, 30, 0.1)
		Runtime.Advance(2)
		local orderPaid = cash(pia)
		local labels = {}
		for _, t in DataService.Get(pia).PendingTopUps do
			table.insert(labels, t.Label)
		end
		table.sort(labels)
		expect(
			orderPaid > 2000 and pia:GetAttribute("Pass_DoubleCash") ~= true,
			mode .. ": (the late order is paid before Roblox answers: $" .. orderPaid .. ")"
		)
		expect(
			table.concat(labels, ", ") == "your daily reward, your order reward",
			mode .. ": both top-ups are owed after the load, once each (" .. table.concat(labels, ", ") .. ")"
		)
		Runtime.AdvanceUntil(function()
			return pia:GetAttribute("Pass_DoubleCash") == true
		end, 60, 0.5)
		Runtime.Advance(3)
		expect(
			notified(pia, "for your daily reward") == 1 and notified(pia, "for your order reward") == 1,
			string.format(
				"%s: each top-up is announced once (daily %d, order %d)",
				mode,
				notified(pia, "for your daily reward"),
				notified(pia, "for your order reward")
			)
		)
		-- (Rewards are whole dollars, so twice the income can be $1 more than
		-- twice the reward.)
		local orderFull = cash(pia) - 1000
		expect(
			math.abs(orderFull - 2 * orderPaid) <= 1 and #DataService.Get(pia).PendingTopUps == 0,
			string.format(
				"%s: and paid once: the order doubled, the old reward made up ($%d, expected $%d)",
				mode,
				cash(pia),
				2 * orderPaid + 1000
			)
		)
		Runtime.RemovePlayer(pia)
		Runtime.Advance(3)
		local flows, earned, spent = cashFlowsOf(pia)
		local saved = savedData(userId).Data
		expect(
			flows["+TimedReward/DailyReward"] == 1000 and flows["+Gameplay/DailyOrder"] == orderFull,
			string.format(
				"%s: analytics reports each dollar once (daily reward %s, order %s)",
				mode,
				tostring(flows["+TimedReward/DailyReward"]),
				tostring(flows["+Gameplay/DailyOrder"])
			)
		)
		expect(
			math.abs(earned - spent - saved.Cash) < 1 and #saved.PendingTopUps == 0,
			string.format("%s: every dollar adds up (%d in, %d out, %d saved)", mode, earned, spent, saved.Cash)
		)
	end
	Runtime.PassHangUntil[TEST_IDS.DoubleCash] = nil
	noUnexpectedWarnings("top_ups_late_order")
	report("top_ups_late_order")
end)

scenario("standing_still", function()
	-- Roblox reports a touch only when contact starts. A player who stays on
	-- the collect pad, or waits on a buy button for the cash to come in, must
	-- still collect and buy.
	start()
	local DataService = Runtime.Require(Runtime.Game().ServerScriptService.Server.Services.DataService)
	local remotes = Runtime.Game().ReplicatedStorage.Remotes
	local ada = Runtime.AddPlayer({ Name = "Ada", Client = true })
	Runtime.Advance(5)
	touchButton(ada, "A_Dropper1")
	local pad = plotOf(ada).CollectPad
	local function coinSounds(): number
		local count = 0
		for _, name in Runtime.SoundsPlayed do
			if name == "Collect" then
				count += 1
			end
		end
		return count
	end
	local function bank(): number
		return plotOf(ada):GetAttribute("Bank") or 0
	end

	-- A touch in passing collects once, as before.
	Runtime.Advance(10)
	collect(ada)
	local once = cash(ada)
	Runtime.Advance(10)
	expect(
		once > 0 and cash(ada) == once and bank() > 5,
		"a touch in passing collects once: cash then waits on the pad"
	)

	-- Standing on the pad keeps collecting, quietly: stepping on gives the
	-- big pop-up and the coin sound, then the cash that keeps coming in is
	-- added up and shown small every few seconds, without the sound.
	local popupsBefore, soundsBefore = #remotesTo(ada, "CashPopup"), coinSounds()
	Runtime.Touch(pad, ada, false, true)
	Runtime.Advance(10)
	local standing = cash(ada)
	expect(
		standing > once + 8 and bank() < 2,
		string.format("a player who stays on the pad keeps collecting ($%d, then $%d)", once, standing)
	)
	local popups = remotesTo(ada, "CashPopup")
	local loud, quiet, shown = 0, 0, 0
	for i = popupsBefore + 1, #popups do
		if popups[i].Args[2] == true then
			quiet += 1
		else
			loud += 1
		end
		shown += popups[i].Args[1]
	end
	local gained = standing - once
	expect(coinSounds() > 0, "(the coin sound plays for a collect)")
	expect(
		loud == 1 and quiet >= 1 and quiet <= 3,
		string.format(
			"stepping on shows one big pop-up, and standing a small one every few seconds (%d big, %d small in 10 s)",
			loud,
			quiet
		)
	)
	expect(
		coinSounds() == soundsBefore + 1,
		"the coin sound plays once, for the step onto the pad (" .. (coinSounds() - soundsBefore) .. ")"
	)
	expect(
		shown <= gained + 0.01 and gained - shown < 5,
		string.format("the small pop-ups add up what came in between them ($%d shown of $%d)", shown, gained)
	)
	local labels = 0
	for _, d in gui(ada):GetDescendants() do
		if d:IsA("TextLabel") and d.TextSize == 36 and string.sub(d.Text, 1, 2) == "+$" then
			labels += 1
		end
	end
	Runtime.Advance(4.2)
	local small = false
	for _, d in gui(ada):GetDescendants() do
		small = small or (d:IsA("TextLabel") and string.sub(d.Text, 1, 2) == "+$" and d.TextSize < 64)
	end
	expect(small or labels > 0, "the standing pop-up is drawn smaller than the usual one")
	-- A dead character collects nothing.
	local humanoid = ada.Character:FindFirstChildOfClass("Humanoid")
	local health = humanoid.Health
	humanoid.Health = 0
	Runtime.Advance(1)
	local atDeath = cash(ada)
	Runtime.Advance(5)
	expect(cash(ada) == atDeath, "but not while the character is dead")
	humanoid.Health = health
	Runtime.Advance(2)
	-- Walking off stops it.
	ada.Character:PivotTo(roblox.CFrame.new(pad.CFrame.Position + roblox.Vector3.new(0, 3, 40)))
	Runtime.Advance(2)
	local left = cash(ada)
	Runtime.Advance(10)
	expect(cash(ada) == left and bank() > 5, "walking off the pad stops it")
	-- Walking back on without a new touch report doesn't start it again
	-- (the server waits for Roblox to say so).
	ada.Character:PivotTo(roblox.CFrame.new(pad.CFrame.Position + roblox.Vector3.new(0, 3, 0)))
	Runtime.Advance(5)
	expect(cash(ada) == left, "collecting starts with a touch Roblox reports, not with a position")

	-- Someone else on Ada's pad collects nothing, however long they stand.
	Runtime.RemovePlayer(ada)
	Runtime.Advance(3)
	local ben = Runtime.AddPlayer({ Name = "Ben", UserId = 8802 })
	local cy = Runtime.AddPlayer({ Name = "Cy", UserId = 8803 })
	Runtime.Advance(5)
	touchButton(ben, "A_Dropper1")
	Runtime.Advance(10)
	Runtime.Touch(plotOf(ben).CollectPad, cy, false, true)
	Runtime.Advance(8)
	expect(
		cash(cy) == 0 and cash(ben) == 0 and (plotOf(ben):GetAttribute("Bank") or 0) > 5,
		"standing on someone else's pad collects nothing"
	)
	-- A touch reported from far away (an exploit) doesn't count as standing.
	ben.Character:PivotTo(roblox.CFrame.new(plotOf(ben).CollectPad.CFrame.Position + roblox.Vector3.new(0, 3, 200)))
	Runtime.Touch(plotOf(ben).CollectPad, ben, true)
	Runtime.Advance(8)
	expect(cash(ben) == 0, "nor does a touch reported from far away")

	-- Waiting on a buy button: the machine is bought when the cash arrives.
	local price = button(ben, "A_Dropper2"):GetAttribute("Price")
	Runtime.Touch(button(ben, "A_Dropper2").Pad, ben, false, true)
	Runtime.Advance(6)
	local errors = notified(ben, "Not enough cash")
	expect(
		not hasItem(ben, "A_Dropper2") and errors == 1,
		"a player waiting on a button they can't afford is told once (" .. errors .. ")"
	)
	local claimed = Runtime.Await(function()
		return remotes.ClaimDaily.OnServerInvoke(ben)
	end, 5)
	local had = cash(ben)
	local bought = DataService.Get(ben).Stats.ItemsBought
	Runtime.Advance(2)
	expect(claimed == true and had >= price, "(Ben's daily reward covers it: $" .. had .. " for $" .. price .. ")")
	expect(
		hasItem(ben, "A_Dropper2") and cash(ben) == had - price and DataService.Get(ben).Stats.ItemsBought == bought + 1,
		"the machine is bought as soon as they can afford it, without stepping off and on, and once"
	)
	Runtime.Advance(5)
	expect(notified(ben, "Not enough cash") == errors and #Runtime.Kicks == 0, "with no more error messages")

	-- "On the button" means on its disc, on every plot: Ben's factory stands
	-- square to the map, Cy's is turned 45 degrees. A step of 4.5 studs off
	-- the button's middle (2 studs past its edge) is off it, whichever way.
	touchButton(cy, "A_Dropper1")
	expect(
		ben:GetAttribute("PlotId") == 1 and cy:GetAttribute("PlotId") == 2,
		"(Ben has a square plot, Cy a turned one)"
	)
	local function dearest(player: any): any
		local best = nil
		for _, b in plotOf(player).Buttons:GetChildren() do
			local p = b:GetAttribute("Price")
			if p > cash(player) and (best == nil or p < best:GetAttribute("Price")) then
				best = b
			end
		end
		return best
	end
	local function afford(player: any, amount: number)
		local data = DataService.Get(player)
		data.Cash = amount
		Runtime.Advance(3)
	end
	for _, case in { { ben, "a square plot" }, { cy, "a turned plot" } } do
		local player, where = case[1], case[2]
		for _, step in
			{
				roblox.Vector3.new(3.2, 0, 3.2),
				roblox.Vector3.new(4.5, 0, 0),
				roblox.Vector3.new(0, 0, -4.5),
				roblox.Vector3.new(-3.2, 0, 3.2),
			}
		do
			DataService.Get(player).Cash = 0
			Runtime.Advance(1)
			local target = dearest(player)
			local id, cost = target.Name, target:GetAttribute("Price")
			local middle = target.Pad.CFrame.Position
			Runtime.Touch(target.Pad, player, false, true)
			Runtime.Advance(1.5)
			player.Character:PivotTo(roblox.CFrame.new(middle + roblox.Vector3.new(0, 3, 0) + step))
			Runtime.Advance(1)
			afford(player, cost + 50)
			expect(
				not hasItem(player, id) and DataService.Get(player).Cash == cost + 50,
				string.format(
					"on %s, a player who stepped %.1f studs off a button doesn't get it bought behind their back (%s)",
					where,
					step.Magnitude,
					id
				)
			)
		end
		-- Still on the disc, near its edge: that does count.
		DataService.Get(player).Cash = 0
		Runtime.Advance(1)
		local target = dearest(player)
		local id, cost = target.Name, target:GetAttribute("Price")
		local middle = target.Pad.CFrame.Position
		Runtime.Touch(target.Pad, player, false, true)
		player.Character:PivotTo(roblox.CFrame.new(middle + roblox.Vector3.new(1.4, 3, 1.4)))
		Runtime.Advance(1.5)
		afford(player, cost + 50)
		expect(
			hasItem(player, id) and DataService.Get(player).Cash == 50,
			"on " .. where .. ", a player still on the button's disc does get it (" .. id .. ")"
		)
	end
	-- The collect pad is a disc too: 5.5 studs from its middle is off it.
	local cyPad = plotOf(cy).CollectPad
	DataService.Get(cy).Cash = 0
	Runtime.Touch(cyPad, cy, false, true)
	Runtime.Advance(3)
	cy.Character:PivotTo(roblox.CFrame.new(cyPad.CFrame.Position + roblox.Vector3.new(3.9, 3, 3.9)))
	Runtime.Advance(2)
	local cyLeft = DataService.Get(cy).Cash
	Runtime.Advance(8)
	expect(
		DataService.Get(cy).Cash == cyLeft,
		"a player who stepped off the turned plot's collect pad stops collecting"
	)
	noUnexpectedWarnings("standing_still")
	report("standing_still")
end)

local function brokenCodes(name: string, source: string, check: (redeem: (code: string) -> (any, any)) -> ())
	-- The code list is edited by hand. A slip in it must cost the codes (or
	-- only the broken one), never the services that sit on top of it.
	start({ Codes = source })
	local remotes = Runtime.Game().ReplicatedStorage.Remotes
	local ada = Runtime.AddPlayer({ Name = "Ada", Client = true })
	Runtime.Advance(6)
	expect(
		ada:GetAttribute("DataLoaded") == true and plotOf(ada) ~= nil,
		"the game starts and the player gets a factory"
	)
	touchButton(ada, "A_Dropper1")
	Runtime.Advance(5)
	collect(ada)
	expect(hasItem(ada, "A_Dropper1") and cash(ada) > 0, "building and collecting work")
	local daily = Runtime.Await(function()
		return remotes.ClaimDaily.OnServerInvoke(ada)
	end, 5)
	expect(daily == true, "the daily reward works")
	local orderOk = Runtime.Await(function()
		return remotes.ClaimOrder.OnServerInvoke(ada, 0)
	end, 5)
	expect(orderOk == true, "Factory Orders work")
	local boards = Runtime.Game().Workspace.Map.Leaderboards
	expect(boards.EarnedBoard:FindFirstChild("Status", true) ~= nil, "the leaderboards are up")
	local tried = 0
	check(function(code: string): (any, any)
		tried += 1
		Runtime.Advance(2.5) -- (codes are rate-limited)
		return Runtime.Await(function()
			return remotes.RedeemCode.OnServerInvoke(ada, code)
		end, 5)
	end)
	expect(tried > 0 and #Runtime.Errors == 0, "no script stopped with an error")
	report(name)
end

scenario("codes_broken", function()
	-- 1000VISITS without brackets and quotes: the whole module fails to load.
	brokenCodes(
		"codes_broken",
		"return {\n\tSLIME = { IncomeMinutes = 5 },\n\t1000VISITS = { BoostSeconds = 600 },\n}\n",
		function(redeem)
			local ok, message = redeem("SLIME")
			expect(
				ok == false and string.find(tostring(message), "not valid", 1, true) ~= nil,
				"no code works, and the player is told it isn't valid"
			)
			local said = false
			for _, w in Runtime.Warnings do
				said = said
					or (
						string.find(w, "Codes has a mistake", 1, true) ~= nil
						and string.find(w, '["1000VISITS"]', 1, true) ~= nil
					)
			end
			expect(said, "the Output window says the Codes file is broken and how to write such a code")
			expect(#Runtime.Warnings == 1, "once (" .. #Runtime.Warnings .. " warnings)")
		end
	)
end)

scenario("codes_bad_entry", function()
	local source = [[
return {
	SLIME = { IncomeMinutes = 5, FloorShare = 0.001, CapShare = 0.1 },
	["1000VISITS"] = { BoostSeconds = 10 * 60 },
	["SUMMER-2027"] = { BoostSeconds = 10 * 60 },
	GOOEY = 600,
}
]]
	brokenCodes("codes_bad_entry", source, function(redeem)
		local slime = redeem("SLIME")
		local visits, visitsMessage = redeem("1000visits")
		expect(slime == true, "a good code still works")
		expect(
			visits == true,
			"a code that starts with a digit works when written with brackets and quotes: " .. tostring(visitsMessage)
		)
		expect(redeem("SUMMER-2027") == false and redeem("GOOEY") == false, "the two broken codes are switched off")
		local named = 0
		for _, w in Runtime.Warnings do
			if string.find(w, "SUMMER-2027", 1, true) or string.find(w, '"GOOEY"', 1, true) then
				named += 1
			end
		end
		expect(
			named == 2 and #Runtime.Warnings == 2,
			"and each is named in the Output window (" .. #Runtime.Warnings .. " warnings)"
		)
	end)
end)

scenario("pass_bought_outside", function()
	-- A pass bought on the game's web page while the player is in the game:
	-- no purchase prompt, so nothing tells the server. It asks Roblox again
	-- every few minutes about the passes the player doesn't own.
	start({ TestIds = true })
	local ada = Runtime.AddPlayer({ Name = "Ada", UserId = 8901 })
	Runtime.Advance(20)
	expect(ada:GetAttribute("Pass_VIP") ~= true and ada:GetAttribute("DataLoaded") == true, "(Ada has no passes)")
	local before = #Runtime.PassCalls
	Runtime.Advance(400, 0.5)
	local quiet = #Runtime.PassCalls - before
	expect(
		quiet >= 5 and quiet <= 15,
		"Roblox is asked again about each pass every few minutes, not more (" .. quiet .. " requests in 400 s)"
	)
	expect(notified(ada, "pass is on") == 0, "(nothing changes while she owns none)")
	Runtime.OwnedPasses[8901] = { [TEST_IDS.VIP] = true }
	local turnedOn = Runtime.AdvanceUntil(function()
		return ada:GetAttribute("Pass_VIP") == true
	end, 200, 0.5)
	Runtime.Advance(1)
	expect(
		turnedOn and ada:GetAttribute("VIP") == true,
		"a pass bought outside the game turns on within a few minutes, without rejoining"
	)
	expect(notified(ada, "Your VIP pass is on!") == 1, "and the player is told once")
	local calls = #Runtime.PassCalls
	Runtime.Advance(400, 0.5)
	local vipAsked = 0
	for i = calls + 1, #Runtime.PassCalls do
		if Runtime.PassCalls[i].PassId == TEST_IDS.VIP then
			vipAsked += 1
		end
	end
	expect(vipAsked == 0 and notified(ada, "Your VIP pass is on!") == 1, "a pass that is on is not asked about again")
	-- A Roblox outage during a re-check changes nothing.
	Runtime.PassOutageUntil = math.huge
	Runtime.Advance(200, 0.5)
	expect(
		ada:GetAttribute("Pass_VIP") == true and ada:GetAttribute("Pass_DoubleCash") ~= true,
		"a failed re-check changes nothing"
	)
	Runtime.PassOutageUntil = 0
	noUnexpectedWarnings("pass_bought_outside")
	report("pass_bought_outside")
end)

scenario("save_failed_notice", function()
	-- A save that fails while the player is playing is not silent: they are
	-- told once, and told again when it has worked.
	start()
	local ada = Runtime.AddPlayer({ Name = "Ada", UserId = 8911 })
	Runtime.Advance(5)
	touchButton(ada, "A_Dropper1")
	Runtime.Advance(100, 0.5) -- an autosave
	expect(
		notified(ada, "couldn't be saved") == 0 and notified(ada, "saved again") == 0,
		"nothing is said while saving works"
	)
	Runtime.DataStores.FailNext = 1e9
	Runtime.Advance(200, 0.5) -- two autosaves fail
	expect(
		notified(ada, "couldn't be saved") == 1,
		"the player is told once that their progress couldn't be saved (" .. notified(ada, "couldn't be saved") .. ")"
	)
	expect(notified(ada, "keeps trying") == 1, "and that the game keeps trying")
	Runtime.DataStores.FailNext = 0
	Runtime.Advance(100, 0.5)
	expect(
		notified(ada, "saved again") == 1 and savedData(8911).Data.Owned.A_Dropper1 == true,
		"and once more when it is saved"
	)
	Runtime.Advance(100, 0.5)
	expect(notified(ada, "saved again") == 1 and #Runtime.Kicks == 0, "then nothing more")
	noUnexpectedWarnings("save_failed_notice", { "Save for", "Leaderboard" })
	report("save_failed_notice")
end)

local function studioBoards(name: string, studio: boolean)
	-- Test runs in Studio (with API access on) use the live DataStores: they
	-- may read the leaderboards, but must not put test numbers on them.
	start({ Studio = studio, ApiAccess = true })
	local DataService = Runtime.Require(Runtime.Game().ServerScriptService.Server.Services.DataService)
	local ada = Runtime.AddPlayer({ Name = "Ada", UserId = 8921 })
	Runtime.Advance(5)
	touchButton(ada, "A_Dropper1")
	DataService.Get(ada).TotalEarned = 123456
	Runtime.Advance(400, 0.5)
	local earned = Runtime.DataStores.Ordered["SlimeFactory_TopEarned_v1/global"] or {}
	if studio then
		expect(next(earned) == nil, "a Studio test run writes nothing to the live leaderboards")
		expect(ada:GetAttribute("SavingEnabled") == true, "(saving itself still works in Studio)")
	else
		expect(earned["8921"] ~= nil, "a live server puts its players on the leaderboards")
	end
	local boards = Runtime.Game().Workspace.Map.Leaderboards
	expect(boards.EarnedBoard:FindFirstChild("Status", true) ~= nil, "the boards are still shown")
	noUnexpectedWarnings(name)
	report(name)
end

scenario("studio_boards", function()
	studioBoards("studio_boards", true)
end)

scenario("live_boards", function()
	studioBoards("live_boards", false)
end)

-- Signs over the buy buttons and the collect pad hang on an upright point
-- straight above the pad. In real Roblox a BillboardGui's StudsOffsetWorldSpace
-- turns with the part it is on, and these pads are cylinders lying on their
-- side: a world offset put the prices in the floor (seen in Studio).
scenario("sign_points", function()
	local game = start()
	local alice = Runtime.AddPlayer({ Name = "Alice", Client = true })
	Runtime.Advance(8)
	local function check(label: string, pad: any, gui: any, height: number)
		local point = pad and pad:FindFirstChild("SignPoint")
		local ok = point ~= nil and point:IsA("Attachment") and gui ~= nil and gui.Adornee == point
		local world = if ok then pad.CFrame * point.CFrame else nil
		local offset = if world then world.Position - pad.CFrame.Position else nil
		ok = ok
			and offset ~= nil
			and math.abs(offset.X) < 0.01
			and math.abs(offset.Z) < 0.01
			and math.abs(offset.Y - height) < 0.01
			and world.UpVector.Y > 0.999
			and gui.StudsOffsetWorldSpace.Magnitude < 1e-6
			and gui:FindFirstChild("Card") ~= nil
		return ok, label
	end
	local bad: { string } = {}
	local signs = 0
	for _, plot in game.Workspace.Plots:GetChildren() do
		local collect = plot:FindFirstChild("CollectPad", true)
		local ok, label =
			check(plot.Name .. " collect pad", collect, collect and collect:FindFirstChild("CollectGui"), 4.4)
		signs += 1
		if not ok then
			table.insert(bad, label)
		end
		local buttons = plot:FindFirstChild("Buttons")
		for _, button in if buttons then buttons:GetChildren() else {} do
			local pad = button:FindFirstChild("Pad")
			local okB, labelB = check(plot.Name .. " " .. button.Name, pad, pad and pad:FindFirstChild("Label"), 3.6)
			signs += 1
			if not okB then
				table.insert(bad, labelB)
			end
		end
	end
	expect(signs >= 9, "there are signs to check (" .. signs .. ")")
	expect(
		#bad == 0,
		"every sign hangs upright, straight above its pad, with no world offset and a dark card"
			.. (if #bad > 0 then " (not: " .. table.concat(bad, ", ") .. ")" else "")
	)
	-- Alice's own plot has buy buttons: at least one turned plot is covered
	-- by the collect pads, and her buttons by the button check.
	expect(plotOf(alice):FindFirstChild("Buttons") ~= nil, "Alice's plot has its buy buttons")
	-- Alice walks over a pad and on, the camera 12.5 studs behind her. The sign
	-- is drawn over her while she is near it, so her own head doesn't hide the
	-- price (not on the gold pad: the cash is hers then), and is hidden while
	-- the camera goes past it.
	Runtime.CameraFollowsPlayer = false
	local function walk(pad: any, past: number): string
		local sign = pad:FindFirstChildOfClass("BillboardGui")
		local at = pad.CFrame.Position + roblox.Vector3.new(0, 3, -past) -- (she walks and looks to -Z)
		alice.Character:PivotTo(roblox.CFrame.new(at))
		game.Workspace.CurrentCamera.CFrame = roblox.CFrame.new(at + roblox.Vector3.new(0, 4.7, 12))
		Runtime.Advance(0.1)
		return if not sign.Enabled then "hidden" elseif sign.AlwaysOnTop then "on top" else "normal"
	end
	for name, case in
		{
			["a button's sign"] = { Pad = button(alice, "A_Dropper1").Pad, Standing = "on top" },
			["the gold pad's sign"] = { Pad = plotOf(alice).CollectPad, Standing = "normal" },
		}
	do
		local seen = {}
		for _, past in { -40, -10, 0, 8, 40 } do
			table.insert(seen, walk(case.Pad, past))
		end
		local want = string.format("normal, on top, %s, hidden, normal", case.Standing)
		expect(
			table.concat(seen, ", ") == want,
			string.format("walking over a pad and on, %s is %s (%s)", name, want, table.concat(seen, ", "))
		)
	end
	Runtime.CameraFollowsPlayer = true
	noUnexpectedWarnings("sign_points")
	report("sign_points")
end)

-- A new character appears in the hub, on a spawn pad that faces -Z, and is
-- moved to the plot a moment later. Roblox's camera keeps looking the way the
-- pad faced, which on plot 1 is out of the gate (seen in Studio): the client
-- turns it into the factory once, and leaves it alone after that.
scenario("join_camera", function()
	local game = start()
	Runtime.CameraFollowsPlayer = false -- (the stand-in's camera would hide what the game does)
	local camera = game.Workspace.CurrentCamera
	local function arrives(player: any, what: string)
		camera.CFrame = roblox.CFrame.new(0, 10, 0)
		Runtime.Advance(3)
		local spawnPad = plotOf(player):FindFirstChild("Spawn").CFrame
		local view = camera.CFrame
		expect(
			view.LookVector:Dot(spawnPad.LookVector) > 0.95
				and (view.Position - spawnPad.Position).Magnitude < 16
				and camera.CameraType == Enum.CameraType.Custom,
			what .. " looks into the factory"
		)
	end
	local alice = Runtime.AddPlayer({ Name = "Alice", Client = true })
	arrives(alice, "Alice, new on plot 1,")
	local own = roblox.Vector3.new(1, 2, 3)
	camera.CFrame = roblox.CFrame.new(own)
	Runtime.Advance(12)
	expect(camera.CFrame.Position == own, "and the camera is hers from then on")
	alice:LoadCharacter()
	arrives(alice, "Alice, after a respawn,")
	local bob = Runtime.AddPlayer({ Name = "Bob", Client = true })
	arrives(bob, "Bob, new on plot 2,")
	-- Somebody who joins a full server waits in the hub, and is moved to a
	-- plot when one frees up: the camera turns then.
	local others = {}
	for i = 1, 6 do
		table.insert(others, Runtime.AddPlayer({ Name = "Player" .. i }))
	end
	local carol = Runtime.AddPlayer({ Name = "Carol", Client = true })
	Runtime.Advance(12) -- (longer than the camera waits for her to reach a plot)
	expect(carol:GetAttribute("PlotId") == nil, "(Carol waits for a plot: all 8 are taken)")
	Runtime.RemovePlayer(others[1])
	arrives(carol, "Carol, given a plot after waiting,")
	noUnexpectedWarnings("join_camera")
	report("join_camera")
end)

scenario("nostore", function()
	-- A live server where DataStoreService itself is down: nobody may play on a
	-- blank save that won't be kept (it would look like their progress was wiped).
	start()
	Runtime.DataStores.GetFails = true
	local alice = Runtime.AddPlayer({ Name = "Alice", Client = true })
	Runtime.Advance(10)
	expect(alice:GetAttribute("DataLoaded") ~= true, "no blank save is handed out")
	local kicked = Runtime.Kicks[1]
	expect(
		kicked ~= nil and kicked.Player == alice and string.find(kicked.Message, "rejoin", 1, true) ~= nil,
		"the player is asked to rejoin"
	)
	noUnexpectedWarnings("nostore", { "DataStores unavailable" })
	report("nostore")
end)

-- The client's visuals: slime for machines whose parts arrive late, no slime or
-- popups where nobody can see them, none left over after a rebirth, and a HUD
-- that only rewrites its labels when something changed.
scenario("perf", function()
	local game = start()
	local services = game.ServerScriptService.Server.Services
	local DataService = Runtime.Require(services.DataService)
	local TycoonService = Runtime.Require(services.TycoonService)
	local PlotService = Runtime.Require(services.PlotService)
	local Catalog = Runtime.Require(game.ReplicatedStorage.Shared.Catalog)
	local alice = Runtime.AddPlayer({ Name = "Alice", Client = true })
	Runtime.Advance(8)
	local ws = game.Workspace
	local plot = plotOf(alice)
	local origin = plot:FindFirstChild("Origin").CFrame
	local camera = ws.CurrentCamera
	Runtime.CameraFollowsPlayer = false
	local home = roblox.CFrame.new(origin.Position + roblox.Vector3.new(0, 20, 0))
	local hub = roblox.CFrame.new(0, 20, 0)
	camera.CFrame = home

	local function slime(): (number, number, number)
		local drops = ws:FindFirstChild("SlimeDrops")
		local riding, pooled, lowest = 0, 0, 0
		for _, blob in (if drops then drops:GetChildren() else {}) do
			local y = blob.CFrame.Position.Y
			lowest = math.min(lowest, y)
			if y > -300 then
				riding += 1
			else
				pooled += 1
			end
		end
		return riding, pooled, lowest
	end
	-- Counts the "+$" popups built while fn runs: all of them, and those over a seller.
	local function popupsDuring(fn: () -> ()): (number, number)
		local sellPoints = {}
		for _, d in plot.Items:GetDescendants() do
			if d:IsA("Attachment") and d.Name == "SellPoint" then
				table.insert(sellPoints, d.WorldPosition)
			end
		end
		local all, selling = 0, 0
		local conn = ws.Terrain.DescendantAdded:Connect(function(d)
			if d:IsA("BillboardGui") then
				all += 1
				local at = d.Parent.WorldPosition
				for _, point in sellPoints do
					if (at - (point + roblox.Vector3.new(0, 7, 0))).Magnitude < 1 then
						selling += 1
					end
				end
			end
		end)
		fn()
		Runtime.Advance(0.1)
		conn:Disconnect()
		return all, selling
	end

	-- 1. On Roblox a model can arrive before its parts. The dropper's model
	-- shows up empty, its parts follow, and the part's attachments come last.
	expect(slime() == 0, "no slime before the first dropper")
	local watchedBefore = Runtime.WatcherCount("descendants")
	local model = game.ServerStorage.Templates:FindFirstChild("A_Dropper1"):Clone()
	model:PivotTo(origin)
	model:SetAttribute("Fresh", true)
	local lateParts, lateAttachments = model:GetChildren(), {}
	local wanted = {}
	for _, part in lateParts do
		wanted[part] = { CFrame = part.CFrame, Transparency = part.Transparency, CanCollide = part.CanCollide }
		for _, a in part:GetChildren() do
			if a:IsA("Attachment") then
				table.insert(lateAttachments, { Attachment = a, Parent = part })
				a.Parent = nil
			end
		end
		part.Parent = nil
	end
	expect(#lateParts > 5 and #lateAttachments > 0, "the dropper template has parts and a drop point")
	model.Parent = plot.Items
	Runtime.Advance(0.2)
	for _, part in lateParts do
		part.Parent = model
	end
	Runtime.Advance(0.05)
	local hidden = 0
	for _, part in lateParts do
		if part.Transparency == 1 then
			hidden += 1
		end
	end
	expect(
		hidden == #lateParts,
		"parts that arrive late are animated in too (hidden " .. hidden .. " of " .. #lateParts .. ")"
	)
	Runtime.Advance(0.2)
	for _, entry in lateAttachments do
		entry.Attachment.Parent = entry.Parent
	end
	Runtime.Advance(20)
	local riding = slime()
	expect(riding >= 2, "a dropper whose parts arrived late still drops slime (" .. riding .. " blobs riding)")
	local settled = true
	for part, was in wanted do
		if
			(part.CFrame.Position - was.CFrame.Position).Magnitude > 0.01
			or part.Transparency ~= was.Transparency
			or part.CanCollide ~= was.CanCollide
		then
			settled = false
		end
	end
	expect(settled, "the late parts end up where they belong, visible and solid")
	-- (The stand-in lists a watched instance's descendants every frame, so a
	-- watch that outlived its connection would slow every later frame.)
	local watchedAfter = Runtime.WatcherCount("descendants")
	expect(
		watchedAfter == watchedBefore,
		string.format(
			"the new item is only watched for late parts for a moment (%d watches, then %d)",
			watchedBefore,
			watchedAfter
		)
	)
	local dropPoint = model:FindFirstChild("DropPoint", true).WorldPosition
	local drops = ws.SlimeDrops
	local aligned = true
	for _, blob in drops:GetChildren() do
		local p = blob.CFrame.Position
		if p.Y > -300 and math.abs(origin:PointToObjectSpace(p).Z - origin:PointToObjectSpace(dropPoint).Z) > 0.1 then
			aligned = false
		end
	end
	expect(aligned, "the slime rides the belt under the dropper")

	-- A buy button whose pad arrives after the button itself gets its colour too.
	local lateButton = roblox.Instance.new("Model")
	lateButton.Name = "LateButton"
	lateButton:SetAttribute("Price", 5000)
	lateButton.Parent = plot.Buttons
	Runtime.Advance(0.2)
	local pad = roblox.Instance.new("Part")
	pad.Name = "Pad"
	pad.Anchored = true
	pad.Color = roblox.Color3.fromRGB(80, 230, 120)
	pad.Parent = lateButton
	Runtime.Advance(0.2)
	expect(pad.Color.G < 0.5, "a button whose pad arrives late is still coloured as too expensive")
	lateButton:Destroy()

	-- 2. A full factory: fewer lights and shadows for phones to draw.
	local data = DataService.Get(alice)
	data.Rebirths = 3
	for _, item in Catalog.Items do
		data.Owned[item.Id] = true
	end
	PlotService.Rebuild(alice, data)
	TycoonService.Refresh(alice)
	Runtime.Advance(1)
	local lights, parts, casters = 0, 0, 0
	for _, d in plot:GetDescendants() do
		if d:IsA("Light") then
			lights += 1
		elseif d:IsA("BasePart") then
			parts += 1
			if d.CastShadow then
				casters += 1
			end
		end
	end
	expect(lights <= 20, "a full factory has at most 20 lights (" .. lights .. ")")
	expect(
		casters <= parts / 2,
		string.format("most parts of a full factory cast no shadow (%d of %d do)", casters, parts)
	)
	local bigCast = true
	for _, name in { "Seller", "Housing", "Belt", "Pillar" } do
		local part = plot.Items:FindFirstChild(name, true)
		if not part or not part.CastShadow then
			bigCast = false
		end
	end
	expect(bigCast, "the big parts of a machine still cast shadows")

	-- Watches the droppers frame by frame for some seconds: how many blobs each
	-- one dropped, and the most that appeared in a single frame. A new blob is
	-- still at its dropper's mouth on the frame it appears.
	local dropperList = {}
	for _, item in plot.Items:GetChildren() do
		if item:GetAttribute("Kind") == "Dropper" then
			table.insert(dropperList, {
				Name = item.Name,
				Interval = item:GetAttribute("Interval"),
				At = item:FindFirstChild("DropPoint", true).WorldPosition,
			})
		end
	end
	local function spawnsDuring(seconds: number, eachFrame: ((number) -> ())?): any
		local result = { ByDropper = {}, Total = 0, MostInAFrame = 0 }
		for _, d in dropperList do
			result.ByDropper[d] = 0
		end
		for frame = 1, math.floor(seconds / Runtime.FrameTime + 0.5) do
			if eachFrame then
				eachFrame(frame)
			end
			Runtime.Advance(Runtime.FrameTime)
			local inFrame = 0
			for _, blob in ws.SlimeDrops:GetChildren() do
				local p = blob.CFrame.Position
				if p.Y > -300 then
					for _, d in dropperList do
						if (p - d.At).Magnitude < 0.06 then
							result.ByDropper[d] += 1
							inFrame += 1
						end
					end
				end
			end
			result.Total += inFrame
			result.MostInAFrame = math.max(result.MostInAFrame, inFrame)
		end
		return result
	end

	-- 3. Slime and popups are only made where the camera can see them.
	Runtime.Advance(25)
	local nearby = slime()
	expect(nearby >= 20, "a full factory's slime is animated for a player standing in it (" .. nearby .. " blobs)")
	local all, selling = popupsDuring(function()
		Runtime.Advance(10)
	end)
	expect(
		selling >= 9 and all > selling,
		string.format("its sellers and generators show cash popups (%d, %d over sellers)", all, selling)
	)
	-- Buying things must not make the droppers pause or lose a popup's cash:
	-- something on the plot changes twice a second here.
	local before = slime()
	local churn: any
	local _, sellingWhileBuilding = popupsDuring(function()
		local extra: any = nil
		churn = spawnsDuring(10, function(frame)
			if frame % 15 == 1 then
				extra = roblox.Instance.new("Folder")
				extra.Name = "JustBought"
				extra.Parent = plot.Items
			elseif frame % 15 == 8 then
				extra:Destroy()
			end
		end)
	end)
	local after = slime()
	expect(
		after >= before * 0.8,
		string.format("the slime on the belts stays while the plot changes (%d blobs, then %d)", before, after)
	)
	-- Every dropper drops once per Interval, whatever else changes on the plot.
	local offBeat = {}
	for _, d in dropperList do
		local wantedDrops = 10 / d.Interval
		if math.abs(churn.ByDropper[d] - wantedDrops) > 1 then
			table.insert(offBeat, string.format("%s %d (wanted %.1f)", d.Name, churn.ByDropper[d], wantedDrops))
		end
	end
	expect(
		#dropperList >= 9 and #offBeat == 0,
		"droppers keep their rhythm while the plot changes (off beat: " .. table.concat(offBeat, ", ") .. ")"
	)
	expect(
		sellingWhileBuilding >= 9,
		"sellers keep showing what they sold while the plot changes (" .. sellingWhileBuilding .. " popups)"
	)

	camera.CFrame = hub
	Runtime.Advance(15)
	local fromHub, pooled, lowest = slime()
	expect(fromHub == 0, "no slime is animated for a player at the hub (" .. fromHub .. " blobs)")
	expect(
		pooled > 0 and lowest > -500,
		"unused blobs wait above the height where Roblox deletes fallen parts (lowest " .. lowest .. ")"
	)
	local unseen = popupsDuring(function()
		Runtime.Advance(10)
	end)
	expect(unseen == 0, "no cash popups are built where the camera cannot see them (" .. unseen .. ")")

	-- 4. The HUD writes a label only when its number changed.
	local ctx = Runtime.Clients[alice]
	local Components = Runtime.Require(alice.PlayerScripts.Client.UI.Components, ctx)
	local Format = Runtime.Require(game.ReplicatedStorage.Shared.Format, ctx)
	local writes = 0
	local realSetText = Components.SetText
	Components.SetText = function(...)
		writes += 1
		return realSetText(...)
	end
	local frames = 300
	Runtime.Advance(frames * Runtime.FrameTime)
	expect(
		writes < frames,
		string.format("the HUD rewrites less than one label a frame (%d in %d frames)", writes, frames)
	)
	Components.SetText = realSetText
	local amount = alice.PlayerGui.HUD.Top.Cash:FindFirstChild("Amount", true)
	local seen, count = {}, 0
	data.Cash += 5e6
	TycoonService.Refresh(alice)
	for _ = 1, 60 do
		Runtime.Advance(Runtime.FrameTime)
		if not seen[amount.Text] then
			seen[amount.Text] = true
			count += 1
		end
	end
	Runtime.Advance(3)
	expect(count >= 5, "the cash display still counts up to a new amount (" .. count .. " steps)")
	local shown = Format.Money(cash(alice))
	Runtime.Advance(Runtime.FrameTime)
	expect(
		amount.Text == shown or amount.Text == Format.Money(cash(alice)),
		"and ends on the real amount (" .. amount.Text .. ")"
	)

	-- 5. A rebirth empties the factory: the old slime must not keep selling.
	-- The droppers start again spread out, not all in the same frame.
	camera.CFrame = home
	local back = spawnsDuring(10)
	expect(
		back.Total >= 30 and back.MostInAFrame <= 3,
		string.format(
			"back from the hub, the droppers drop a few blobs at a time (%d blobs, at most %d in one frame)",
			back.Total,
			back.MostInAFrame
		)
	)
	Runtime.Advance(10)
	expect(slime() >= 20, "slime is animated again when the player comes back")
	data.Cash = 1e13
	TycoonService.Refresh(alice)
	local ok = Runtime.Await(function()
		return game.ReplicatedStorage.Remotes.RequestRebirth:InvokeServer()
	end, 10, ctx)
	expect(ok == true and alice:GetAttribute("Income") == 0, "Alice rebirths and earns nothing yet")
	Runtime.Advance(0.3)
	local left = slime()
	expect(left == 0, "the old factory's slime is gone right after a rebirth (" .. left .. " blobs left)")
	local _, sellingAfter = popupsDuring(function()
		Runtime.Advance(12)
	end)
	expect(
		sellingAfter == 0,
		"nothing is shown as sold while the new factory earns nothing (" .. sellingAfter .. " popups)"
	)
	report("perf")
end)

-- Measures what the client's visuals cost with eight maxed factories: how many
-- slime blobs it animates, how many "+$" popups it builds, how much text the
-- HUD rebuilds and how many lights and shadow casters a plot has. It only
-- prints numbers (the build skips it); `perf` has the checks.
scenario("perf_visuals", function()
	local game = start()
	local services = game.ServerScriptService.Server.Services
	local DataService = Runtime.Require(services.DataService)
	local TycoonService = Runtime.Require(services.TycoonService)
	local PlotService = Runtime.Require(services.PlotService)
	local Catalog = Runtime.Require(game.ReplicatedStorage.Shared.Catalog)
	local players = {}
	for i = 1, 8 do
		table.insert(players, Runtime.AddPlayer({ Name = "P" .. i, UserId = 5000 + i, Client = i == 1 }))
		Runtime.Advance(0.3)
	end
	Runtime.Advance(8)
	local ws = game.Workspace
	local me = players[1]
	local function maxOut(p: any, turbo: boolean)
		local data = DataService.Get(p)
		data.Rebirths = 3
		for _, item in Catalog.Items do
			data.Owned[item.Id] = true
		end
		PlotService.Rebuild(p, data)
		TycoonService.SetPass(p, "TurboDroppers", turbo)
		TycoonService.Refresh(p)
	end
	for _, p in players do
		maxOut(p, false)
	end
	Runtime.Advance(1)

	-- What the renderer has to light and shadow.
	local function lighting(root: any): string
		local lights, parts, casters = 0, 0, 0
		for _, d in root:GetDescendants() do
			if d:IsA("Light") then
				lights += 1
			elseif d:IsA("BasePart") then
				parts += 1
				if d.CastShadow then
					casters += 1
				end
			end
		end
		return string.format("lights=%d parts=%d shadow casters=%d", lights, parts, casters)
	end
	print("  one maxed plot:   " .. lighting(plotOf(me)))
	print("  whole workspace:  " .. lighting(ws))

	local function blobCounts(): string
		local slime = ws:FindFirstChild("SlimeDrops")
		local per: { [string]: number } = {}
		local total, pooled = 0, 0
		for _, c in (if slime then slime:GetChildren() else {}) do
			if c.CFrame.Position.Y > -300 then
				total += 1
				local best, bestD = "", math.huge
				for _, pl in ws.Plots:GetChildren() do
					local d = (pl:FindFirstChild("Origin").CFrame.Position - c.CFrame.Position).Magnitude
					if d < bestD then
						best, bestD = pl.Name, d
					end
				end
				per[best] = (per[best] or 0) + 1
			else
				pooled += 1
			end
		end
		local out = {}
		for i = 1, 8 do
			table.insert(out, tostring(per["Plot" .. i] or 0))
		end
		return string.format("moving=%d pooled=%d per plot 1..8: %s", total, pooled, table.concat(out, " "))
	end

	-- HUD work: how often the client formats money and writes label text.
	local ctx = Runtime.Clients[me]
	local client = me.PlayerScripts.Client
	local Components = Runtime.Require(client.UI.Components, ctx)
	local Format = Runtime.Require(game.ReplicatedStorage.Shared.Format, ctx)
	local setTexts, formats = 0, 0
	local realSetText, realMoney = Components.SetText, Format.Money
	Components.SetText = function(...)
		setTexts += 1
		return realSetText(...)
	end
	Format.Money = function(...)
		formats += 1
		return realMoney(...)
	end

	local camera = ws.CurrentCamera
	Runtime.CameraFollowsPlayer = false
	local home = plotOf(me):FindFirstChild("Origin").Position
	local function measure(label: string, position: any, seconds: number)
		camera.CFrame = roblox.CFrame.new(position)
		Runtime.Advance(40) -- let the belts fill up (or empty)
		local popups, instances = 0, 0
		local conn = ws.Terrain.DescendantAdded:Connect(function(d)
			instances += 1
			if d:IsA("BillboardGui") then
				popups += 1
			end
		end)
		setTexts, formats = 0, 0
		local frames = math.floor(seconds / Runtime.FrameTime + 0.5)
		local t0 = os.clock()
		Runtime.Advance(seconds)
		local real = os.clock() - t0
		conn:Disconnect()
		print(string.format("  camera %-22s %s", label, blobCounts()))
		print(
			string.format(
				"      per minute: popups=%d popup instances=%d | per frame: SetText=%.2f Format.Money=%.2f | %.1fs real for %ds",
				popups * 60 / seconds,
				instances * 60 / seconds,
				setTexts / frames,
				formats / frames,
				real,
				seconds
			)
		)
	end
	print("  P1 owns " .. plotOf(me).Name)
	measure("at the hub", roblox.Vector3.new(0, 20, 0), 30)
	measure("in P1's factory", home + roblox.Vector3.new(0, 20, 0), 30)
	for _, p in players do
		TycoonService.SetPass(p, "TurboDroppers", true)
	end
	measure("at the hub, all Turbo", roblox.Vector3.new(0, 20, 0), 30)
	measure("in P1's factory, Turbo", home + roblox.Vector3.new(0, 20, 0), 30)
	report("perf_visuals")
end)

scenario("studio", function()
	-- Studio without "Enable Studio Access to API Services".
	start({ Studio = true, ApiAccess = false })
	local alice = Runtime.AddPlayer({ Name = "Alice", Client = true })
	Runtime.Advance(8)
	expect(alice:GetAttribute("DataLoaded") == true, "the game still starts without DataStores")
	expect(alice:GetAttribute("SavingEnabled") == false, "saving is reported as off")
	expect(toastShown(alice, "NOT being saved"), "the player is told progress is not saved")
	touchButton(alice, "A_Dropper1")
	expect(hasItem(alice, "A_Dropper1"), "the game is playable without saving")
	Runtime.Advance(130, 0.5)
	local boards = Runtime.Game().Workspace.Map.Leaderboards
	expect(boards.EarnedBoard:FindFirstChild("Status", true) ~= nil, "leaderboards survive missing DataStores")
	expect(Runtime.Shutdown(30), "shutdown finishes without DataStores")
	noUnexpectedWarnings("studio", { "DataStores unavailable", "Load attempt", "Leaderboard" })
	report("studio")
end)

scenario("crowd", function()
	-- A full server: 8 plots, a 9th player waits, friends boost each other.
	start({ FrameTime = 0.2 })
	-- P1 and P2 are friends (P1 has enough friends to fill several friend-list pages).
	-- IsFriendsWithAsync answers false, as reported on live servers: the bonus
	-- must still come from the friend lists.
	Runtime.Friends[5001] = { [5002] = true, [7001] = true, [7002] = true, [7003] = true, [7004] = true }
	Runtime.Friends[5002] = { [5001] = true }
	Runtime.IsFriendsWithBroken = true
	local players = {}
	for i = 1, 9 do
		table.insert(players, Runtime.AddPlayer({ Name = "P" .. i, UserId = 5000 + i, Client = i == 1 }))
		Runtime.Advance(0.3)
	end
	Runtime.Advance(10)
	local plotIds = {}
	for i = 1, 8 do
		local id = players[i]:GetAttribute("PlotId")
		expect(id ~= nil and not plotIds[id], "player " .. i .. " has a unique plot")
		if id then
			plotIds[id] = true
		end
	end
	expect(players[9]:GetAttribute("PlotId") == nil, "the 9th player waits for a free plot")
	expect(players[1]:GetAttribute("FriendsInServer") == 1, "friends in the server are counted")
	expect(math.abs((players[1]:GetAttribute("BonusPercent") or 0) - 0.1) < 1e-6, "one friend gives +10%")
	Runtime.RemovePlayer(players[3])
	Runtime.Advance(5)
	expect(players[9]:GetAttribute("PlotId") ~= nil, "the waiting player gets the freed plot")
	expect(button(players[9], "A_Dropper1") ~= nil, "the late player's plot is built")
	Runtime.RemovePlayer(players[2])
	Runtime.Advance(3)
	expect(players[1]:GetAttribute("FriendsInServer") == 0, "friend bonus ends when the friend leaves")
	for _, p in players do
		if p.Parent then
			touchButton(p, "A_Dropper1")
		end
	end
	-- Scores are sent every 3 minutes and the boards refresh every 2: by 4 minutes
	-- in, everyone is on the board.
	Runtime.Advance(240, 0.5)
	local boards = Runtime.Game().Workspace.Map.Leaderboards
	local rows = 0
	for _, d in boards.EarnedBoard:GetDescendants() do
		if d:IsA("TextLabel") and string.find(d.Text, "P%d") then
			rows += 1
		end
	end
	expect(rows >= 3, "the top earners board lists players (" .. rows .. " rows)")

	-- Far more cash flows than play makes (80 kinds at once for one player)
	-- go out over the next minutes, inside Roblox's limit, not all at once.
	local services = Runtime.Game().ServerScriptService.Server.Services
	local Analytics = Runtime.Require(services.Analytics)
	local p1 = players[1]
	local p1Data = Runtime.Require(services.DataService).Get(p1)
	Runtime.Await(function()
		for i = 1, 80 do
			Analytics.Earned(p1, p1Data, "Gameplay", "Test" .. i, i)
		end
	end, 5)
	local function testFlows(): (number, number)
		local count, total = 0, 0
		for _, e in analyticsFor(p1, "LogEconomyEvent") do
			if string.match(tostring(e.Args[6]), "^Test%d+$") then
				count += 1
				total += e.Args[3]
			end
		end
		return count, total
	end
	Runtime.Advance(60)
	local firstMinute = testFlows()
	Runtime.Advance(60)
	local count, total = testFlows()
	expect(
		firstMinute > 0 and firstMinute < 80 and count == 80 and total == 80 * 81 / 2,
		string.format(
			"analytics spreads a burst over the next minutes inside Roblox's limit (%d, then all %d)",
			firstMinute,
			count
		)
	)

	-- Cash flows go in the order they last changed, so the last cash left
	-- Roblox gets is the player's latest: six kinds, the first one again last.
	local balances = { 900, 800, 700, 600, 500, 400, 300 }
	Runtime.Await(function()
		for i, balance in balances do
			Analytics.Earned(p1, { Cash = balance }, "Gameplay", "Order" .. (if i == #balances then 1 else i), 1)
		end
	end, 5)
	Runtime.Advance(60)
	local sent = {}
	for _, e in analyticsFor(p1, "LogEconomyEvent") do
		if string.match(tostring(e.Args[6]), "^Order%d$") then
			table.insert(sent, e.Args[6] .. " " .. e.Args[4])
		end
	end
	expect(
		table.concat(sent, ", ") == "Order2 800, Order3 700, Order4 600, Order5 500, Order6 400, Order1 300",
		"cash flows are reported in the order they last changed: " .. table.concat(sent, ", ")
	)

	-- Funnel steps and events wait for the limit instead of being dropped:
	-- 100 events at once (more than the bucket holds), then a funnel step.
	Runtime.Await(function()
		for i = 1, 100 do
			Analytics.FreeGift(p1, p1Data, i, 0)
		end
		Analytics.Collected(p1, p1Data, 0, false)
	end, 5)
	local atOnce = #customEventsOf(p1, "FreeGift")
	Runtime.Advance(120)
	local gifts = customEventsOf(p1, "FreeGift")
	local inOrder = #gifts == 100
	for i, text in gifts do
		inOrder = inOrder and text == "Gift " .. i .. " = 1"
	end
	local p1Funnel = funnelOf(p1)
	expect(
		atOnce < 100 and inOrder and string.find(p1Funnel, "3 Collected cash", 1, true) ~= nil,
		string.format(
			"events past the limit wait and go in order (%d at once, then all %d; %s)",
			atOnce,
			#gifts,
			p1Funnel
		)
	)

	-- A flood of events (five a second for two minutes: far more than play
	-- ever makes) still stays inside Roblox's limit.
	local overBefore = Runtime.AnalyticsOverLimit
	for i = 1, 600 do
		Runtime.Await(function()
			Analytics.FreeGift(p1, p1Data, 100 + i, 0)
		end, 1)
		Runtime.Advance(0.2)
	end
	Runtime.Advance(60)
	local flood = #customEventsOf(p1, "FreeGift") - 100
	expect(
		Runtime.AnalyticsOverLimit == overBefore and flood > 0,
		string.format("a flood of events stays inside Roblox's limit (%d of 600 sent)", flood)
	)

	-- Everyone else is busy when the server shuts down (BindToClose starting
	-- before they're out of the game): what they did since the last report
	-- goes as their save is written.
	local busy = {}
	for _, p in players do
		if p ~= p1 and p.Parent then
			collect(p)
			touchButton(p, "A_Dropper2")
			touchButton(p, "A_Upgrader1")
			table.insert(busy, p)
		end
	end
	expect(Runtime.Shutdown(30, true), "(the server shuts down)")
	local reported = #busy == 6
	local lines = {}
	for _, p in busy do
		local save = savedData(p.UserId)
		local _, earned, spent = cashFlowsOf(p)
		local left = if save then save.Data.Cash else -1
		reported = reported and spent > 0 and math.abs(earned - spent - left) < 1
		table.insert(lines, string.format("%d - %d = %d", earned, spent, left))
	end
	expect(reported, "at a shutdown, everyone's cash flows are reported as they leave: " .. table.concat(lines, "; "))
	noUnexpectedWarnings("crowd")
	report("crowd")
end)

-- The most analytics events sent in any minute so far.
local function busiestMinute(): number
	local most = 0
	local log = Runtime.AnalyticsLog
	local first = 1
	for i, e in log do
		while e.Time - log[first].Time >= 60 do
			first += 1
		end
		most = math.max(most, i - first + 1)
	end
	return most
end

-- Launch day for a full server of new players: each builds the free dropper,
-- claims the daily reward, redeems the two announced codes and buys
-- everything they can afford at once, then the minute's analytics report
-- goes (at 60 s): about as many events in a minute as players can make.
local function launchRush(firstUserId: number): { any }
	start({ FrameTime = 0.25 })
	local remotes = Runtime.Game().ReplicatedStorage.Remotes
	local players = {}
	for i = 1, 8 do
		table.insert(players, Runtime.AddPlayer({ Name = "N" .. i, UserId = firstUserId + i }))
		Runtime.Advance(0.3)
	end
	Runtime.Advance(4)
	for _, p in players do
		touchButton(p, "A_Dropper1")
	end
	Runtime.Await(function()
		for _, p in players do
			remotes.ClaimDaily.OnServerInvoke(p)
			remotes.RedeemCode.OnServerInvoke(p, "SLIME")
		end
	end, 5)
	Runtime.Advance(2.2) -- (codes can be tried every 2 seconds)
	Runtime.Await(function()
		for _, p in players do
			remotes.RedeemCode.OnServerInvoke(p, "RELEASE")
		end
	end, 5)
	Runtime.Advance(8)
	local bought = 0
	for _, p in players do
		collect(p)
		bought += buyNow(p, 8)
	end
	Runtime.Advance(60.5 - Runtime.Now())
	print(
		string.format(
			"  launch rush: %d items bought, %d analytics events by the minute's report",
			bought,
			#Runtime.AnalyticsLog
		)
	)
	return players
end

-- Whether each player's reported cash flows add up to the cash in their save.
local function cashAddsUp(players: { any }): (boolean, string)
	local ok = #players > 0
	local lines = {}
	for _, p in players do
		local save = savedData(p.UserId)
		local _, earned, spent = cashFlowsOf(p)
		local left = if save then save.Data.Cash else -1
		ok = ok and earned > 0 and math.abs(earned - spent - left) < 1
		table.insert(lines, string.format("%d - %d = %d", earned, spent, left))
	end
	return ok, table.concat(lines, "; ")
end

scenario("social", function()
	-- Friends made and a group joined while playing, and the leaderboards.
	start({ GroupId = 777, FrameTime = 0.1 })
	local game = Runtime.Game()
	local remotes = game.ReplicatedStorage.Remotes
	local DataService = Runtime.Require(game.ServerScriptService.Server.Services.DataService)
	local function near(a: any, b: number): boolean
		return type(a) == "number" and math.abs(a - b) < 1e-6
	end
	Runtime.Friends[9001] = {}
	Runtime.Friends[9002] = {}
	local a = Runtime.AddPlayer({ Name = "A", UserId = 9001, Client = true })
	local b = Runtime.AddPlayer({ Name = "B", UserId = 9002 })
	a.DisplayName = "Alice the Great"
	Runtime.Advance(5)
	expect(
		a:GetAttribute("FriendsInServer") == 0 and b:GetAttribute("FriendsInServer") == 0,
		"two strangers get no friend bonus"
	)

	-- They become friends while playing: the next look (every minute) finds out.
	local readsAtJoin = #Runtime.FriendListCalls
	Runtime.Advance(60)
	expect(
		#Runtime.FriendListCalls == readsAtJoin + 1,
		"while two players aren't friends, one friend list a minute is read again ("
			.. #Runtime.FriendListCalls - readsAtJoin
			.. ")"
	)
	Runtime.Friends[9001][9002] = true
	Runtime.Friends[9002][9001] = true
	Runtime.Advance(61)
	expect(
		a:GetAttribute("FriendsInServer") == 1 and b:GetAttribute("FriendsInServer") == 1,
		"players who become friends during the session get the friend bonus within a minute"
	)
	expect(
		near(a:GetAttribute("BonusPercent"), 0.1) and near(b:GetAttribute("BonusPercent"), 0.1),
		"+10% for each of them"
	)
	expect(
		notified(a, "Your friend B is here") == 1 and notified(b, "Your friend Alice the Great is here") == 1,
		"and both are told, once"
	)
	local reads = #Runtime.FriendListCalls
	Runtime.Advance(130)
	expect(#Runtime.FriendListCalls == reads, "once everyone here is friends, no more friend lists are read")
	expect(
		notified(a, "Your friend B is here") == 1 and a:GetAttribute("FriendsInServer") == 1,
		"the bonus is given once"
	)

	-- A third player, a friend of nobody, then of B (only B's list says so,
	-- and IsFriendsWithAsync answers false, as reported on live servers).
	Runtime.IsFriendsWithBroken = true
	Runtime.Friends[9003] = {}
	local c = Runtime.AddPlayer({ Name = "C", UserId = 9003 })
	Runtime.Advance(5)
	expect(c:GetAttribute("FriendsInServer") == 0, "a stranger joins: no bonus")
	Runtime.Friends[9002][9003] = true
	Runtime.Advance(61)
	expect(
		c:GetAttribute("FriendsInServer") == 1
			and b:GetAttribute("FriendsInServer") == 2
			and a:GetAttribute("FriendsInServer") == 1,
		"a friendship only one side's list shows yet counts for both"
	)
	Runtime.RemovePlayer(c)
	Runtime.Advance(3)
	expect(b:GetAttribute("FriendsInServer") == 1, "the bonus ends when the new friend leaves")
	local c2 = Runtime.AddPlayer({ Name = "C", UserId = 9003 })
	Runtime.Advance(5)
	expect(
		c2:GetAttribute("FriendsInServer") == 1 and b:GetAttribute("FriendsInServer") == 2,
		"and comes back when they rejoin"
	)
	Runtime.RemovePlayer(c2)
	Runtime.Advance(3)

	-- The group. A closes the prompt without joining: nothing is checked or said.
	expect(a:GetAttribute("GroupMember") == false, "not in the group yet")
	Runtime.Click(menuButton(a, "Settings"))
	Runtime.Advance(0.5)
	local joinButton = findText(panel(a, "Settings"), "Join our group", "TextButton")
	expect(joinButton ~= nil, "Settings has a Join our group button")
	local calls = #Runtime.GroupsCalls
	local rechecks = #remotesTo(a, "RecheckGroup")
	Runtime.PromptJoinStatus = "None"
	Runtime.Click(joinButton)
	Runtime.Advance(3)
	expect(
		not toastShown(a, "Checking your group membership")
			and #Runtime.GroupsCalls == calls
			and #remotesTo(a, "RecheckGroup") == rechecks,
		"a join prompt closed without joining checks nothing and says nothing"
	)
	-- A group that approves its members by hand: the request is waiting.
	Runtime.PromptJoinStatus = "JoinRequestPending"
	Runtime.Click(joinButton)
	Runtime.Advance(3)
	expect(
		toastShown(a, "Request sent")
			and not toastShown(a, "Checking your group membership")
			and #Runtime.GroupsCalls == calls,
		"a join request that waits for approval is said to be waiting, and nothing is checked"
	)
	-- A joins (Roblox says so), but the membership takes a while to show:
	-- the server looks a few times.
	Runtime.PromptJoinStatus = "Joined"
	local clicked = Runtime.Now()
	Runtime.Click(joinButton)
	Runtime.Advance(0.5)
	expect(
		toastShown(a, "Checking your group membership"),
		"after joining from the prompt the player is told the game is checking"
	)
	Runtime.Advance(4.5)
	-- The membership shows 5 s after the prompt closed, and A clicks again
	-- (Roblox now answers "already a member"): that click used to be dropped
	-- (and the next one too, for 10 s).
	Runtime.Groups[9001] = { [777] = 1 }
	Runtime.PromptJoinStatus = "AlreadyMember"
	Runtime.Click(joinButton)
	Runtime.Advance(8)
	expect(
		a:GetAttribute("GroupMember") == true and near(a:GetAttribute("BonusPercent"), 0.2),
		"a player who joins the group a few seconds after a first try gets the bonus without rejoining"
	)
	expect(notified(a, "Thanks for joining the group") == 1, "and is thanked, once")
	local times = {}
	for i = calls + 1, #Runtime.GroupsCalls do
		table.insert(times, string.format("%.0f", Runtime.GroupsCalls[i] - clicked))
	end
	expect(
		table.concat(times, ",") == "1,4,11",
		"the server looked again at 3 and 10 seconds: " .. table.concat(times, ",")
	)
	Runtime.Advance(40)
	expect(#Runtime.GroupsCalls == calls + 3, "and stops looking once the player is a member")

	-- B's check fails at first (Roblox trouble): the later looks still find it.
	Runtime.Groups[9002] = { [777] = 1 }
	Runtime.GroupsError = "HTTP 500 (Internal Server Error)"
	Runtime.Await(function()
		remotes.RecheckGroup.OnServerEvent:Fire(b)
	end, 5)
	Runtime.Advance(5)
	expect(b:GetAttribute("GroupMember") == false, "(the group check fails)")
	Runtime.GroupsError = nil
	Runtime.Advance(7)
	expect(b:GetAttribute("GroupMember") == true, "a failed group check is tried again by itself")

	-- A long-time member whose check on joining the game fails: the later
	-- look finds them, without thanking them for joining the group.
	Runtime.Groups[9004] = { [777] = 1 }
	Runtime.InGroupError = "HTTP 503 (Service Unavailable)"
	local d = Runtime.AddPlayer({ Name = "D", UserId = 9004 })
	Runtime.Advance(1)
	Runtime.InGroupError = nil
	Runtime.Advance(6)
	expect(d:GetAttribute("GroupMember") == true, "a member whose first group check failed still gets the bonus")
	expect(notified(d, "Thanks for joining the group") == 0, "and a long-time member isn't thanked for joining")
	Runtime.RemovePlayer(d)
	Runtime.Advance(2)

	-- The check on joining the game fails, and the player joins the group
	-- from the prompt 1.5 s after entering: that request isn't dropped, and
	-- the membership (which shows a few seconds later) is found.
	Runtime.InGroupError = "HTTP 503 (Service Unavailable)"
	local e = Runtime.AddPlayer({ Name = "E", UserId = 9005 })
	Runtime.Advance(1.5)
	Runtime.Spawn(function()
		remotes.RecheckGroup.OnServerEvent:Fire(e)
	end)
	Runtime.Advance(4)
	Runtime.InGroupError = nil
	Runtime.Groups[9005] = { [777] = 1 }
	expect(e:GetAttribute("GroupMember") == false, "(the membership doesn't show yet)")
	Runtime.Advance(8)
	expect(
		e:GetAttribute("GroupMember") == true and notified(e, "Thanks for joining the group") == 1,
		"a re-check asked for while the join-time check is failing still finds the new member, and thanks them"
	)
	Runtime.RemovePlayer(e)
	Runtime.Advance(2)

	-- A cheat firing the remote over and over makes few requests to Roblox.
	local c3 = Runtime.AddPlayer({ Name = "C", UserId = 9003 })
	Runtime.Advance(3)
	calls = #Runtime.GroupsCalls
	for _ = 1, 100 do
		Runtime.Spawn(function()
			remotes.RecheckGroup.OnServerEvent:Fire(c3)
		end)
		Runtime.Advance(0.1)
	end
	expect(
		#Runtime.GroupsCalls - calls <= 4,
		"100 re-check requests in 10 s make at most 4 group lookups (" .. #Runtime.GroupsCalls - calls .. ")"
	)
	expect(c3:GetAttribute("GroupMember") == false, "(and a player who isn't a member gets nothing)")
	Runtime.RemovePlayer(c3)

	-- Leaderboards: round amounts show as they are, and everyone by their
	-- display name, whether they are in this server or not.
	DataService.Get(a).TotalEarned = 1000
	DataService.Get(b).TotalEarned = 1_000_000
	local earned = Runtime.DataStores.Ordered["SlimeFactory_TopEarned_v1/global"]
	earned["4242"] = math.floor(math.log10(1e9 + 1) * 1e7) -- (as an older server stored $1B)
	Runtime.DisplayNames[4242] = "Gloopy"
	local userInfoCalls = #Runtime.UserInfoCalls
	local refreshes = 0
	local board = game.Workspace.Map.Leaderboards.EarnedBoard
	local function rowsText(): string
		local rows = {}
		for rank = 1, 10 do
			local row = board:FindFirstChild("Row" .. rank, true)
			if row then
				local texts = {}
				for _, label in row:GetChildren() do
					if label:IsA("TextLabel") then
						table.insert(texts, label)
					end
				end
				table.sort(texts, function(x, y)
					return x.Position.X.Scale < y.Position.X.Scale
				end)
				table.insert(rows, texts[2].Text .. " " .. texts[3].Text)
			end
		end
		return table.concat(rows, " | ")
	end
	-- (Scores go to the store every 3 minutes and the boards refresh every 2.)
	local found = Runtime.AdvanceUntil(function()
		return string.find(rowsText(), "Alice", 1, true) ~= nil
	end, 400, 1)
	expect(found, "the top earners board fills in")
	expect(
		rowsText() == "Gloopy $1B | B $1M | Alice the Great $1K",
		"the board shows $1K, $1M and $1B (not $999...) and display names for everyone: " .. rowsText()
	)
	for i = userInfoCalls + 1, #Runtime.UserInfoCalls do
		refreshes += 1
		local ids = Runtime.UserInfoCalls[i]
		expect(
			#ids == 1 and ids[1] == 4242,
			"names are asked for in one request, only for players who aren't here (" .. #ids .. " ids)"
		)
	end
	expect(refreshes >= 1, "(the board asked Roblox for names)")

	-- Roblox can't give names for a while: the names already shown stay,
	-- and a new entry falls back to the username.
	Runtime.UserInfoError = "HTTP 429 (Too Many Requests)"
	earned["4343"] = math.floor(math.log10(2.5e12 + 1) * 1e7 + 0.5)
	Runtime.Advance(125)
	expect(
		rowsText() == "Player4343 $2.5T | Gloopy $1B | B $1M | Alice the Great $1K",
		"when names can't be fetched, known names stay and new ones fall back to the username: " .. rowsText()
	)
	Runtime.UserInfoError = nil
	Runtime.Advance(125)
	expect(
		string.find(rowsText(), "Display4343 $2.5T", 1, true) ~= nil,
		"and the display name shows once Roblox answers again"
	)

	noUnexpectedWarnings("social")
	report("social")
end)

scenario("referral", function()
	-- Referral rewards: a new player who joins from an invite gets a welcome
	-- boost at their first paid machine, and the inviter a boost too.
	start({ FrameTime = 0.1 })
	local game = Runtime.Game()
	local DataService = Runtime.Require(game.ServerScriptService.Server.Services.DataService)
	local QUEUE = "SlimeFactory_Referrals_v1/global"
	local BOOST = 600
	local function data(player: any): any
		return DataService.Get(player)
	end
	local function queued(userId: number): any
		local store = Runtime.DataStores.Stores[QUEUE]
		return store and store["Inviter_" .. userId]
	end
	local function about(value: number, target: number): boolean
		return value <= target and value > target - 60 -- (a boost runs down as they play)
	end
	local function join(name: string, userId: number, referredBy: number?): any
		if referredBy then
			Runtime.JoinData[userId] = { ReferredByPlayerId = referredBy }
		end
		local player = Runtime.AddPlayer({ Name = name, UserId = userId })
		Runtime.Advance(3)
		return player
	end
	-- The first machine a player pays for (after the free dropper).
	local function firstPaidMachine(player: any)
		touchButton(player, "A_Dropper1")
		playUntil(player, function()
			return data(player).Stats.ItemsBought >= 2
		end, 60)
		Runtime.Advance(3)
	end
	local function leave(player: any)
		Runtime.RemovePlayer(player)
		Runtime.Advance(3)
	end

	local inviter = join("Ivy", 8001)
	local friend = join("Ned", 8002, 8001)
	expect(data(friend).Referral.By == 8001, "the game sees who invited a new player")
	expect(
		notified(friend, "A friend invited you! Buy a machine with cash to get") == 1,
		"the invited player is told what earns the welcome gift (the free first dropper does not)"
	)
	touchButton(friend, "A_Dropper1")
	Runtime.Advance(5)
	expect(
		data(friend).BoostSeconds == 0 and data(inviter).BoostSeconds == 0 and not data(friend).Referral.Welcomed,
		"joining and building the free dropper pays nobody yet"
	)
	firstPaidMachine(friend)
	expect(
		about(data(friend).BoostSeconds, BOOST)
			and data(friend).Referral.Welcomed
			and notified(friend, "Welcome gift") == 1,
		"at their first paid machine the invited player gets 10 minutes of 2x cash"
	)
	expect(
		about(data(inviter).BoostSeconds, BOOST)
			and data(inviter).Referral.Rewards == 1
			and data(friend).Referral.Credited,
		"and the inviter, in the same server, gets 10 minutes of 2x cash at once"
	)
	expect(notified(inviter, "Ned joined from your invite") == 1, "the inviter is told who joined")
	expect(
		(inviter:GetAttribute("BoostSeconds") or 0) > 0 and (friend:GetAttribute("BoostSeconds") or 0) > 0,
		"both see the boost running"
	)
	expect(queued(8001) == nil, "nothing is queued for an inviter who is here")
	playUntil(friend, function()
		return data(friend).Stats.ItemsBought >= 4
	end, 60)
	Runtime.Advance(5)
	expect(
		data(inviter).Referral.Rewards == 1 and notified(friend, "Welcome gift") == 1,
		"more machines pay nothing more"
	)

	-- Paid once only: the save remembers, also after rejoining by another invite.
	leave(friend)
	local saved = savedData(8002).Data.Referral
	expect(
		saved.By == 8001 and saved.Welcomed == true and saved.Credited == true,
		"the invited player's save records that it was paid"
	)
	friend = join("Ned", 8002, 8001)
	Runtime.Advance(5)
	expect(
		data(inviter).Referral.Rewards == 1
			and notified(friend, "Welcome gift") == 0
			and notified(friend, "A friend invited you") == 0,
		"rejoining from the invite again pays nothing"
	)
	leave(friend)

	-- A self-referral, and a player who has played before, count for nothing.
	local selfish = join("Sly", 8003, 8003)
	firstPaidMachine(selfish)
	expect(data(selfish).Referral.By == 0 and data(selfish).BoostSeconds == 0, "inviting yourself gives nothing")
	leave(selfish)
	local regular = join("Reg", 8004)
	expect(data(regular).Referral.By == 0, "a player who wasn't invited has no inviter (ReferredByPlayerId 0)")
	leave(regular)
	regular = join("Reg", 8004, 8001)
	firstPaidMachine(regular)
	expect(
		data(regular).Referral.By == 0 and data(regular).BoostSeconds == 0 and data(inviter).Referral.Rewards == 1,
		"a player who has played before doesn't count as invited"
	)
	leave(regular)

	-- The cap: five rewarded friends, ever.
	for i = 2, 6 do
		local p = join("F" .. i, 8010 + i, 8001)
		firstPaidMachine(p)
		expect(about(data(p).BoostSeconds, BOOST), "invited friend " .. i .. " gets the welcome boost")
		if i <= 5 then
			expect(data(inviter).Referral.Rewards == i, "the inviter is rewarded for friend " .. i)
		end
		leave(p)
	end
	expect(
		data(inviter).Referral.Rewards == 5 and notified(inviter, "joined from your invite") == 5,
		"the inviter's rewards stop at 5 friends (" .. data(inviter).Referral.Rewards .. ")"
	)
	local boostLeft = data(inviter).BoostSeconds
	expect(
		boostLeft <= 5 * BOOST and boostLeft > 5 * BOOST - Runtime.Now(),
		string.format("five boosts in all (%.0f s left after %.0f s)", boostLeft, Runtime.Now())
	)

	-- An inviter who isn't in the server: the reward waits in its own small
	-- store (their save is never touched) and is paid when they next join.
	local requests = Runtime.DataStores.Requests
	local f1 = join("G1", 8021, 8500)
	firstPaidMachine(f1)
	expect(about(data(f1).BoostSeconds, BOOST) and data(f1).Referral.Credited, "the invited player is paid as usual")
	expect(queued(8500) == 1 and savedData(8500) == nil, "the offline inviter's reward is queued, outside their save")
	leave(f1)
	local f2 = join("G2", 8022, 8500)
	firstPaidMachine(f2)
	leave(f2)
	expect(queued(8500) == 2, "a second friend adds to the queue")
	print(
		string.format(
			"  two friends of an offline inviter: %d DataStore requests in all",
			Runtime.DataStores.Requests - requests
		)
	)
	local away = join("Zed", 8500)
	Runtime.Advance(3)
	expect(
		about(data(away).BoostSeconds, 2 * BOOST)
			and data(away).BoostSeconds > BOOST
			and data(away).Referral.Rewards == 2,
		"the inviter gets both boosts on their next join"
	)
	expect(notified(away, "Friends you invited started playing") == 1, "and is told why")
	expect(queued(8500) == 0, "the queue is emptied")
	leave(away)
	expect(savedData(8500).Data.Referral.Rewards == 2, "their save records the two rewards")
	away = join("Zed", 8500)
	Runtime.Advance(3)
	expect(data(away).Referral.Rewards == 2 and notified(away, "you invited") == 0, "rejoining pays nothing more")
	leave(away)

	-- The cap also holds for rewards that waited: 2 paid + 9 queued = 5.
	Runtime.DataStores.Stores[QUEUE]["Inviter_8500"] = 9
	away = join("Zed", 8500)
	Runtime.Advance(3)
	expect(
		data(away).Referral.Rewards == 5 and queued(8500) == 0,
		"queued rewards are capped too (" .. data(away).Referral.Rewards .. ")"
	)

	-- The store refuses the reward for a while: it is tried again, and the
	-- invited player is only marked as settled once it is in.
	local f3 = join("G3", 8023, 8600)
	touchButton(f3, "A_Dropper1")
	Runtime.Advance(20)
	collect(f3)
	local queue = Runtime.DataStores.Stores[QUEUE]
	Runtime.DataStores.FailNext = 1000
	expect(buyCheapest(f3) ~= nil, "(the invited player buys a machine while DataStores are failing)")
	Runtime.Advance(15)
	Runtime.DataStores.FailNext = 0
	expect(
		data(f3).Referral.Welcomed and not data(f3).Referral.Credited and queue["Inviter_8600"] == nil,
		"(the invited player gets the welcome boost; the store refuses the inviter's reward)"
	)
	Runtime.Advance(70)
	expect(
		data(f3).Referral.Credited and queue["Inviter_8600"] == 1,
		"a reward the store refused is tried again a minute later"
	)

	local invitees, inviters = 0, 0
	for _, e in Runtime.AnalyticsLog do
		if e.Method == "LogCustomEvent" and e.Args[1] == "Referral" then
			if e.Fields.CustomField01 == "Invitee" then
				invitees += 1
			else
				inviters += 1
			end
		end
	end
	expect(
		invitees == 9 and inviters == 10,
		string.format("referral rewards are reported to analytics (%d invitee, %d inviter)", invitees, inviters)
	)
	expect(Runtime.Shutdown(30), "(the server shuts down)")
	noUnexpectedWarnings("referral", { "Save for" }) -- (an autosave during the DataStore failures above)
	report("referral")
end)

scenario("events", function()
	-- A scheduled 2x cash event starts and ends while a server is running.
	local startsAt, endsAt = Runtime.Epoch + 120, Runtime.Epoch + 240
	start({
		FrameTime = 0.1,
		Patch = function(source: string): string
			local events = string.format(
				'Config.Events = {\n\t{ Name = "Slime Weekend", StartsAt = %d, EndsAt = %d, CashMultiplier = 2 },\n'
					.. '\t{ Name = "Backwards", StartsAt = %d, EndsAt = %d, CashMultiplier = 3 },\n} :: { EventInfo }',
				startsAt,
				endsAt,
				endsAt,
				startsAt
			)
			local patched, count = string.gsub(source, "Config%.Events = {} :: { EventInfo }", function()
				return events
			end)
			assert(count == 1, "Config.Events not found")
			-- (An ID as Roblox's "Copy Asset ID" gives it: letters, digits and dashes.)
			patched, count = string.gsub(
				patched,
				'Config%.InviteMessageId = ""',
				'Config.InviteMessageId = "ef0e0790-e2e8-4441-9a32-93f3a5783bf1"'
			)
			assert(count == 1, "Config.InviteMessageId not found")
			return patched
		end,
	})
	local game = Runtime.Game()
	local DataService = Runtime.Require(game.ServerScriptService.Server.Services.DataService)
	expect(
		warningsWith("Config.Events entry 2 (Backwards) is skipped: EndsAt must be after StartsAt") == 1,
		"an event that ends before it starts is reported at startup"
	)

	local a = Runtime.AddPlayer({ Name = "A", UserId = 8801, Client = true })
	Runtime.Advance(4)
	local banner = gui(a).HUD:FindFirstChild("EventBanner")
	expect(
		notified(a, "Coming soon: Slime Weekend: x2 cash for everyone") == 1,
		"the day before, a joining player is told an event is coming"
	)
	expect(
		banner ~= nil
			and banner.Visible
			and string.find(banner.Title.Text, "Slime Weekend: x2 cash", 1, true)
			and string.find(banner.Timer.Text, "^Starts in 1m 5%ds$"),
		"the HUD shows a teaser with a countdown: " .. (banner and banner.Timer.Text or "no banner")
	)
	expect(
		banner.Title.AutoLocalize == true and banner.Timer.AutoLocalize == false,
		"the banner's title can be translated; its countdown is left alone"
	)
	local hud = gui(a).HUD
	local s = hud.Top.AutoScale.Scale
	local rebirthBottom = hud.Top.Position.Y.Offset
		+ (hud.Top.RebirthProgress.Position.Y.Offset + hud.Top.RebirthProgress.Size.Y.Offset) * s
	expect(banner.Position.Y.Offset >= rebirthBottom, "the banner sits under the rebirth bar, in a frame of its own")
	local announcements = gui(a).Notifications.Announcements
	expect(
		announcements.Position.Y.Offset >= banner.Position.Y.Offset + banner.Size.Y.Offset * banner.AutoScale.Scale,
		"announcements move down to make room for it"
	)

	-- A small factory, built before the event and left alone through it.
	touchButton(a, "A_Dropper1")
	playUntil(a, function()
		return DataService.Get(a).Stats.ItemsBought >= 4
	end, 80)
	Runtime.Advance(105 - Runtime.Now())
	local data = DataService.Get(a)
	local function earnedIn(seconds: number): number
		local before = data.TotalEarned
		Runtime.Advance(seconds)
		return data.TotalEarned - before
	end
	local income = a:GetAttribute("Income")
	expect(a:GetAttribute("Multiplier") == 1 and income > 0, "before the event: the usual income")
	local before = earnedIn(10)

	-- The start: no restart, the server goes by the clock.
	Runtime.Advance(122 - Runtime.Now())
	expect(
		a:GetAttribute("Multiplier") == 2 and math.abs(a:GetAttribute("Income") - 2 * income) < 1e-6,
		"when the event starts, income doubles within a second or two"
	)
	expect(
		#remotesTo(a, "Announce") == 1
			and string.find(
				remotesTo(a, "Announce")[1].Args[1],
				"Slime Weekend: x2 cash for everyone starts now",
				1,
				true
			),
		"everyone is told it has started"
	)
	Runtime.Advance(1)
	expect(
		banner.Visible and string.find(banner.Timer.Text, "^Ends in 1m 5%ds$"),
		"the banner counts down to the end: " .. banner.Timer.Text
	)
	local during = earnedIn(10)
	expect(
		math.abs(during / before - 2) < 0.25,
		string.format("the factory earns twice as much during the event (%.1f against %.1f)", during, before)
	)

	-- Rewards sized by income don't swing with the event.
	local remotes = game.ReplicatedStorage.Remotes
	local Logic = Runtime.Require(game.ReplicatedStorage.Shared.Logic)
	local expected = Logic.IncomeReward(income, 3, 100)
	local cashBefore = data.Cash
	Runtime.Await(function()
		return remotes.ClaimDaily.OnServerInvoke(a)
	end, 5)
	expect(data.Cash - cashBefore == expected, "a daily reward during the event is sized by the usual income")

	-- A player who joins during the event is told, and earns double too.
	Runtime.RemoteLog = {}
	local b = Runtime.AddPlayer({ Name = "B", UserId = 8802 })
	Runtime.Advance(4)
	expect(
		notified(b, "🎉 Slime Weekend: x2 cash for everyone!") == 1,
		"a player who joins during the event is told about it"
	)
	expect(b:GetAttribute("Multiplier") == 2, "and gets the event's multiplier")

	-- The invite prompt: a short message, and the notification text from Config.
	Runtime.Click(menuButton(a, "Invite"))
	Runtime.Advance(0.5)
	local invite = Runtime.Prompts[#Runtime.Prompts]
	expect(
		invite
			and invite.Kind == "Invite"
			and invite.MessageId == "ef0e0790-e2e8-4441-9a32-93f3a5783bf1"
			and #invite.Message <= 40,
		"the invite prompt has a short message and uses Config.InviteMessageId: " .. tostring(invite and invite.Message)
	)

	-- The end.
	Runtime.Advance(242 - Runtime.Now())
	expect(
		a:GetAttribute("Multiplier") == 1 and b:GetAttribute("Multiplier") == 1,
		"when the event ends, income goes back within a second or two"
	)
	expect(math.abs(a:GetAttribute("Income") - income) < 1e-6, "(to what it was)")
	local announced = remotesTo(a, "Announce")
	expect(
		#announced == 1 and string.find(announced[1].Args[1], "Slime Weekend is over", 1, true),
		"everyone is told it is over"
	)
	Runtime.Advance(1)
	expect(not banner.Visible, "the banner goes away")
	expect(
		announcements.Position.Y.Offset < banner.Position.Y.Offset + banner.Size.Y.Offset * banner.AutoScale.Scale,
		"and announcements move back up"
	)
	local after = earnedIn(10)
	expect(
		math.abs(after / before - 1) < 0.15,
		string.format("the factory earns what it did before (%.1f against %.1f)", after, before)
	)

	-- Every dollar earned before, during and after is reported.
	collect(a)
	Runtime.RemovePlayer(a) -- (the stand-in's clients share one world: see the brief)
	Runtime.Advance(3)
	touchButton(b, "A_Dropper1")
	Runtime.Advance(5)
	collect(b)
	expect(Runtime.Shutdown(30), "(the server shuts down)")
	local ok, lines = cashAddsUp({ a, b })
	expect(ok, "across the event's start and end, the cash flows reported add up to the cash saved: " .. lines)
	noUnexpectedWarnings("events", { "Config.Events entry 2" })
	report("events")
end)

scenario("event_shop", function()
	-- What the shop and the Free Cash window say a cash pack pays is what the
	-- server pays, also during a scheduled event and while a 2x boost runs
	-- (the pack is sized without either).
	start({
		TestIds = true,
		FrameTime = 0.1,
		Patch = function(source: string): string
			local events = string.format(
				'Config.Events = {\n\t{ Name = "Slime Weekend", StartsAt = %d, EndsAt = %d, CashMultiplier = 2 },\n} :: { EventInfo }',
				Runtime.Epoch - 100,
				Runtime.Epoch + 3600
			)
			local patched, count = string.gsub(source, "Config%.Events = {} :: { EventInfo }", function()
				return events
			end)
			assert(count == 1, "Config.Events not found")
			return patched
		end,
	})
	local game = Runtime.Game()
	local Config = Runtime.Require(game.ReplicatedStorage.Shared.Config)
	local Format = Runtime.Require(game.ReplicatedStorage.Shared.Format)
	local Logic = Runtime.Require(game.ReplicatedStorage.Shared.Logic)
	local DataService = Runtime.Require(game.ServerScriptService.Server.Services.DataService)
	local market = game:GetService("MarketplaceService")
	Runtime.AdAvailability = "IsAvailable"
	local a = Runtime.AddPlayer({ Name = "A", UserId = 8901, Client = true })
	Runtime.Advance(4)
	local data = DataService.Get(a)
	-- (A factory whose packs are worth minutes of income, between their two
	-- shares of the next rebirth: there the income used shows in the amount.)
	data.Rebirths = 10
	data.Owned.SlimePump = true
	touchButton(a, "A_Dropper1")
	Runtime.Advance(50)
	local function buy(key: string, purchaseId: string): number
		local before = data.Cash
		Runtime.Await(function()
			return market.ProcessReceipt({
				PlayerId = a.UserId,
				ProductId = TEST_IDS[key],
				PurchaseId = purchaseId,
				CurrencySpent = 99,
				CurrencyType = Enum.CurrencyType.Robux,
				PlaceIdWherePurchased = 0,
			})
		end, 30)
		return data.Cash - before
	end
	local function cardText(key: string): string
		local card = panel(a, "Shop"):FindFirstChild(key, true)
		local label = card and findText(card, "^Get ")
		return label and label.Text or "?"
	end
	Runtime.Click(menuButton(a, "Shop"))
	Runtime.Advance(1)
	local usual = Logic.CashPackAmount(Config.Products.CashSmall, a:GetAttribute("Income") / 2, 10)
	local doubled = Logic.CashPackAmount(Config.Products.CashSmall, a:GetAttribute("Income"), 10)
	expect(
		a:GetAttribute("Multiplier") == 2 * Logic.RebirthMultiplier(10)
			and usual > Config.Products.CashSmall.FloorShare * Logic.RebirthPrice(10)
			and doubled == 2 * usual,
		"(the event doubles the income, and a Bucket of Cash is worth 10 minutes of income here)"
	)
	for _, key in { "CashSmall", "CashMedium", "CashLarge" } do
		local said = cardText(key)
		local paid = buy(key, "event-" .. key)
		expect(
			said == "Get " .. Format.Money(paid) .. " now!",
			"during an event the shop's "
				.. key
				.. " card says what it pays: "
				.. said
				.. ", paid "
				.. Format.Money(paid)
		)
	end
	expect(buy("CashSmall", "event-again") == usual, "(a pack pays its usual amount during the event: " .. usual .. ")")

	-- The Free Cash window, and the ad it plays.
	Runtime.Click(panel(a, "Shop").Header.Close)
	Runtime.Advance(0.5)
	Runtime.Click(menuButton(a, "Video"))
	Runtime.Advance(0.5)
	local adPanel = panel(a, "Free Cash")
	local rewardLabel = adPanel and adPanel:FindFirstChild("Reward", true)
	local watch = adPanel and adPanel:FindFirstChild("Watch", true)
	expect(adPanel and adPanel.Visible and rewardLabel and watch, "(the Free Cash window opens)")
	local saidAd = rewardLabel.Text
	local beforeAd = data.Cash
	Runtime.Click(watch)
	Runtime.Advance(Runtime.AdSeconds + 3)
	local paidAd = data.Cash - beforeAd
	expect(
		paidAd == usual and saidAd == "+" .. Format.Money(paidAd),
		"during an event the Free Cash window says what the video pays: " .. saidAd .. ", paid " .. Format.Money(paidAd)
	)

	-- The same with a 2x boost running on top of the event.
	data.BoostSeconds = 600
	Runtime.Advance(2)
	expect(a:GetAttribute("Multiplier") == 4 * Logic.RebirthMultiplier(10), "(a 2x boost on top of the event)")
	expect(
		rewardLabel.Text == saidAd,
		"with a boost running too, the Free Cash window still shows the same reward (" .. rewardLabel.Text .. ")"
	)
	Runtime.Click(adPanel.Header.Close)
	Runtime.Advance(0.5)
	Runtime.Click(menuButton(a, "Shop"))
	Runtime.Advance(1)
	local saidBoosted = cardText("CashSmall")
	local paidBoosted = buy("CashSmall", "boosted")
	expect(
		paidBoosted == usual and saidBoosted == "Get " .. Format.Money(paidBoosted) .. " now!",
		"and the shop card says what the pack pays: " .. saidBoosted .. ", paid " .. Format.Money(paidBoosted)
	)

	-- Right after a rebirth, with the event and the boost still running and
	-- nothing built: the packs are sized from the factory she just left, and
	-- the cards and the Free Cash window still say what the server pays.
	Runtime.Click(panel(a, "Shop").Header.Close)
	Runtime.Advance(0.5)
	data.Cash = Logic.RebirthPrice(10)
	Runtime.Advance(1.5)
	Runtime.Click(menuButton(a, "Rebirth"))
	Runtime.Advance(0.5)
	Runtime.Click(findText(panel(a, "Rebirth"), "REBIRTH!", "TextButton"))
	Runtime.Advance(2)
	expect(
		a:GetAttribute("Rebirths") == 11 and a:GetAttribute("Income") == 0,
		"(she rebirths: her new factory makes nothing)"
	)
	local afterRebirth = Logic.CashPackAmount(Config.Products.CashSmall, 1501 * Logic.RebirthMultiplier(11), 11)
	expect(
		afterRebirth > Config.Products.CashSmall.FloorShare * Logic.RebirthPrice(11)
			and afterRebirth < Config.Products.CashSmall.CapShare * Logic.RebirthPrice(11),
		"(a Bucket is 10 minutes of her last factory's income, at her new multiplier)"
	)
	Runtime.Click(menuButton(a, "Shop"))
	Runtime.Advance(1)
	for _, key in { "CashSmall", "CashMedium", "CashLarge" } do
		local said = cardText(key)
		local paid = buy(key, "reborn-" .. key)
		expect(
			said == "Get " .. Format.Money(paid) .. " now!" and (key ~= "CashSmall" or paid == afterRebirth),
			"right after a rebirth the shop's "
				.. key
				.. " card says what it pays: "
				.. said
				.. ", paid "
				.. Format.Money(paid)
		)
	end
	Runtime.Click(panel(a, "Shop").Header.Close)
	Runtime.Advance(0.5)
	Runtime.Click(menuButton(a, "Video"))
	Runtime.Advance(0.5)
	expect(
		rewardLabel.Text == "+" .. Format.Money(afterRebirth),
		"and the Free Cash window shows the same Bucket (" .. rewardLabel.Text .. ")"
	)
	Runtime.Click(adPanel.Header.Close)
	Runtime.Advance(0.5)

	-- No invite text of the game's own is set up as shipped ("").
	Runtime.Click(menuButton(a, "Shop"))
	Runtime.Advance(0.5)
	Runtime.Click(panel(a, "Shop").Header.Close)
	Runtime.Advance(0.5)
	Runtime.Click(menuButton(a, "Invite"))
	Runtime.Advance(0.5)
	local invite = Runtime.Prompts[#Runtime.Prompts]
	expect(
		invite and invite.Kind == "Invite" and (invite.MessageId == nil or invite.MessageId == ""),
		'with Config.InviteMessageId left at "", the invite prompt gets no message ID ('
			.. tostring(invite and invite.MessageId)
			.. ")"
	)
	noUnexpectedWarnings("event_shop")
	report("event_shop")
end)

scenario("events_overlap", function()
	-- A bigger event inside a longer one: each start and end is announced
	-- once, and the long one isn't said to start again when the short one ends.
	local t0 = Runtime.Epoch
	start({
		FrameTime = 0.1,
		Patch = function(source: string): string
			local events = string.format(
				'Config.Events = {\n\t{ Name = "Long Weekend", StartsAt = %d, EndsAt = %d, CashMultiplier = 2 },\n'
					.. '\t{ Name = "Happy Hour", StartsAt = %d, EndsAt = %d, CashMultiplier = 3 },\n} :: { EventInfo }',
				t0 + 20,
				t0 + 80,
				t0 + 40,
				t0 + 60
			)
			local patched, count = string.gsub(source, "Config%.Events = {} :: { EventInfo }", function()
				return events
			end)
			assert(count == 1, "Config.Events not found")
			return patched
		end,
	})
	local a = Runtime.AddPlayer({ Name = "A", UserId = 8911 })
	Runtime.Advance(4)
	local multipliers = {}
	for _, at in { 10, 30, 50, 70, 90 } do
		Runtime.Advance(at - Runtime.Now())
		table.insert(multipliers, tostring(a:GetAttribute("Multiplier")))
	end
	expect(
		table.concat(multipliers, ",") == "1,2,3,2,1",
		"the biggest running event sets the multiplier: " .. table.concat(multipliers, ",")
	)
	local said = {}
	for _, entry in remotesTo(a, "Announce") do
		table.insert(said, tostring(entry.Args[1]))
	end
	local all = table.concat(said, " || ")
	expect(#said == 4, "four announcements in all: " .. all)
	expect(said[1] == "🎉 Long Weekend: x2 cash for everyone starts now!", "the long event starts")
	expect(said[2] == "🎉 Happy Hour: x3 cash for everyone starts now!", "the short one starts inside it")
	expect(
		said[3] == "🏁 Happy Hour is over. Long Weekend: x2 cash for everyone goes on!",
		'the short one\'s end is said, and the long one goes on (not "starts now" again): ' .. tostring(said[3])
	)
	expect(said[4] == "🏁 Long Weekend is over. Thanks for playing!", "the long event ends")
	noUnexpectedWarnings("events_overlap")
	report("events_overlap")
end)

scenario("launch", function()
	-- Just after the launch rush's report, an update is published: the
	-- server shuts down (players out first, then BindToClose) while that
	-- minute's events still count toward Roblox's limit. What everyone did
	-- since the report goes as they leave, inside the limit.
	local players = launchRush(6200)
	for _, p in players do
		collect(p)
		buyNow(p, 2)
	end
	local before = #Runtime.AnalyticsLog
	expect(Runtime.Shutdown(30), "(the server shuts down)")
	print(
		string.format(
			"  %d analytics events as the server shut down; busiest minute: %d",
			#Runtime.AnalyticsLog - before,
			busiestMinute()
		)
	)
	local ok, lines = cashAddsUp(players)
	expect(ok, "at a shutdown just after the launch rush, everyone's cash flows are reported: " .. lines)
	local funnel = funnelOf(players[1])
	expect(
		string.find(funnel, "^1 Joined, 2 Built a dropper, 3 Collected cash, 4 Bought an item, 5 Bought an upgrader")
			~= nil,
		"a new player's first steps are in the funnel: " .. funnel
	)
	noUnexpectedWarnings("launch")
	report("launch")
end)

scenario("launch_leave", function()
	-- Just after the launch rush's report, six of the eight leave together
	-- (their last cash flows go at once, past what the minute had left), and
	-- two new players join and redeem a code: their first funnel step and the
	-- code wait for the limit instead of being lost, also for the one who
	-- quits a few seconds later.
	local players = launchRush(6300)
	local remotes = Runtime.Game().ReplicatedStorage.Remotes
	local leavers = {}
	for i = 3, 8 do
		table.insert(leavers, players[i])
		Runtime.RemovePlayer(players[i])
	end
	Runtime.Advance(0.5)
	local quitter = Runtime.AddPlayer({ Name = "Quick", UserId = 6398 })
	local newbie = Runtime.AddPlayer({ Name = "New", UserId = 6399 })
	Runtime.AdvanceUntil(function()
		return quitter:GetAttribute("DataLoaded") == true and newbie:GetAttribute("DataLoaded") == true
	end, 10)
	Runtime.Advance(2.1)
	local redeemed = Runtime.Await(function()
		return remotes.RedeemCode.OnServerInvoke(quitter, "SLIME")
			and remotes.RedeemCode.OnServerInvoke(newbie, "SLIME")
	end, 5)
	expect(redeemed, "(the new players redeem a code)")
	local waited = 0
	for _, p in { quitter, newbie } do
		if funnelOf(p) == "" and #customEventsOf(p, "CodeRedeemed") == 0 then
			waited += 1
		end
	end
	Runtime.Advance(5)
	Runtime.RemovePlayer(quitter)
	table.insert(leavers, quitter)
	-- The two who stayed keep playing for two minutes.
	local deadline = Runtime.Now() + 120
	while Runtime.Now() < deadline do
		for _, p in { players[1], players[2] } do
			collect(p)
			buyCheapest(p)
		end
		Runtime.Advance(2)
	end
	local ok, lines = cashAddsUp(leavers)
	expect(ok, "when players leave just after the rush, their cash flows are all reported: " .. lines)
	local reported = true
	local seen = {}
	for _, p in { quitter, newbie } do
		local funnel, codes = funnelOf(p), customEventsOf(p, "CodeRedeemed")
		reported = reported and string.find(funnel, "1 Joined", 1, true) ~= nil and #codes == 1
		table.insert(seen, string.format("%s: '%s', codes '%s'", p.Name, funnel, table.concat(codes, ", ")))
	end
	expect(
		reported,
		string.format("players who join then are reported (%d of 2 waited): %s", waited, table.concat(seen, "; "))
	)
	expect(Runtime.Shutdown(30), "(the server shuts down)")
	ok, lines = cashAddsUp({ players[1], players[2], newbie })
	expect(ok, "at the shutdown, the others' cash flows are all reported: " .. lines)
	print(
		string.format(
			"  %d of 2 new players' events waited; busiest minute: %d analytics events",
			waited,
			busiestMinute()
		)
	)
	noUnexpectedWarnings("launch_leave")
	report("launch_leave")
end)

-- Where the HUD menu is on screen: x, y, width, height in pixels.
local function menuRect(player: any, W: number, H: number): (number, number, number, number)
	local inset = 58
	local menuFrame = gui(player).HUD.Menu
	local menuScale = menuFrame:FindFirstChild("AutoScale")
	local s = if menuScale then menuScale.Scale else 1
	local mw, mh = menuFrame.Size.X.Offset * s, menuFrame.Size.Y.Offset * s
	local mx = menuFrame.Position.X.Scale * W + menuFrame.Position.X.Offset - menuFrame.AnchorPoint.X * mw
	local my = inset
		+ menuFrame.Position.Y.Scale * (H - inset)
		+ menuFrame.Position.Y.Offset
		- menuFrame.AnchorPoint.Y * mh
	return mx, my, mw, mh
end

-- Where each visible menu button is on screen ({x0, y0, x1, y1}).
local function menuButtonRects(player: any, W: number, H: number): { [string]: { number } }
	local menuFrame = gui(player).HUD.Menu
	local layout = menuFrame:FindFirstChildOfClass("UIGridLayout")
	local menuScale = menuFrame:FindFirstChild("AutoScale")
	local s = if menuScale then menuScale.Scale else 1
	local mx, my = menuRect(player, W, H)
	local cell, gap = layout.CellSize.X.Offset * s, layout.CellPadding.X.Offset * s
	local buttons = {}
	for _, child in menuFrame:GetChildren() do
		if child:IsA("GuiButton") and child.Visible then
			table.insert(buttons, child)
		end
	end
	table.sort(buttons, function(a, b)
		return a.LayoutOrder < b.LayoutOrder
	end)
	local rects = {}
	for i, b in buttons do
		local row, col = (i - 1) // layout.FillDirectionMaxCells, (i - 1) % layout.FillDirectionMaxCells
		local x, y = mx + col * (cell + gap), my + row * (cell + gap)
		rects[b.Name] = { x, y, x + cell, y + cell }
	end
	return rects
end

-- Where the cash counter, income, rebirth bar and goals strip are on screen
-- ({x0, y0, x1, y1}), those that are showing.
local function topHudRects(player: any, W: number): { [string]: { number } }
	local inset = 58
	local top = gui(player).HUD.Top
	local topScale = top:FindFirstChild("AutoScale")
	local s = if topScale then topScale.Scale else 1
	local left = top.Position.X.Scale * W + top.Position.X.Offset - top.AnchorPoint.X * top.Size.X.Offset * s
	local upper = inset + top.Position.Y.Offset
	local rects = {}
	for _, name in { "Cash", "Income", "Boost", "RebirthProgress" } do
		local c = top[name]
		if c.Visible then
			local w, h = c.Size.X.Offset * s, c.Size.Y.Offset * s
			local x = left + (c.Position.X.Scale * top.Size.X.Offset + c.Position.X.Offset) * s - c.AnchorPoint.X * w
			local y = upper + (c.Position.Y.Scale * top.Size.Y.Offset + c.Position.Y.Offset) * s - c.AnchorPoint.Y * h
			rects[name] = { x, y, x + w, y + h }
		end
	end
	local strip = gui(player).HUD:FindFirstChild("Goals")
	if strip and strip.Visible then
		local stripScale = strip.AutoScale.Scale
		local w, h = strip.Size.X.Offset * stripScale, strip.Size.Y.Offset * stripScale
		local x = strip.Position.X.Scale * W + strip.Position.X.Offset - strip.AnchorPoint.X * w
		local y = inset + strip.Position.Y.Offset
		rects.Goals = { x, y, x + w, y + h }
	end
	return rects
end

-- Switches the simulated screen (as when a window is resized).
local function setScreen(size: any, displaySize: any)
	local game = Runtime.Game()
	game.Workspace.CurrentCamera.ViewportSize = size
	game:GetService("GuiService").ViewportDisplaySize = displaySize
	Runtime.Advance(1)
end

-- What a check in real Roblox Studio found (the offline stand-in could not
-- see it): when the client scripts start, the camera's viewport is 1x1 and a
-- new ScreenGui reports a placeholder size; Roblox's own touch controls, chat
-- window and player list lie over ours; two symbols are blank; double clicks.
scenario("studio_screen", function()
	start({
		TestIds = true,
		Viewport = roblox.Vector2.new(1180, 820),
		Touch = true,
		DisplaySize = Enum.DisplaySize.Medium,
	})
	local game = Runtime.Game()
	local camera = game.Workspace.CurrentCamera
	local DataService = Runtime.Require(game.ServerScriptService.Server.Services.DataService)
	local Config = Runtime.Require(game.ReplicatedStorage.Shared.Config)
	-- Joins while the screen's size is unknown: the viewport is 1x1 and
	-- ScreenGuis report `placeholder`. The real size comes `frames` frames
	-- after the client's scripts start.
	local function join(
		name: string,
		userId: number,
		placeholder: any,
		size: any,
		displaySize: any,
		frames: number
	): any
		game:GetService("GuiService").ViewportDisplaySize = displaySize
		camera.ViewportSize = roblox.Vector2.new(1, 1)
		Runtime.PlaceholderGuiSize = placeholder
		local player = Runtime.AddPlayer({ Name = name, UserId = userId, Client = true })
		Runtime.Advance(frames * Runtime.FrameTime)
		local early = gui(player):FindFirstChild("HUD")
		expect(
			frames > 600 or early == nil or early:FindFirstChild("Menu") == nil,
			name .. ": nothing is built for the placeholder screen size"
		)
		camera.ViewportSize = size
		Runtime.Advance(3)
		return player
	end
	local function layout(player: any): (boolean, boolean, any)
		local hud = gui(player).HUD
		return hud.Menu.AnchorPoint.X == 1, hud.Goals.AnchorPoint.X == 0, panel(player, "Shop").Size
	end

	-- A phone: the menu top right, the goals strip top left (Roblox's chat
	-- starts closed there), compact windows.
	local phone =
		join("Phone", 6001, roblox.Vector2.new(706, 579), roblox.Vector2.new(780, 360), Enum.DisplaySize.Small, 2)
	local menuRight, stripLeft, shopSize = layout(phone)
	expect(
		menuRight and stripLeft and shopSize.X.Offset == 1000,
		string.format(
			"a phone gets the phone layout (menu right %s, strip left %s, shop %s)",
			tostring(menuRight),
			tostring(stripLeft),
			tostring(shopSize)
		)
	)
	local hud = gui(phone).HUD
	expect(
		hud.DisplayOrder >= 1 and gui(phone).Notifications.DisplayOrder > hud.DisplayOrder,
		"our interface is drawn above Roblox's touch controls (DisplayOrder 0), and notices above it"
	)
	Runtime.RemovePlayer(phone)
	Runtime.Advance(2)

	-- A small tablet (Roblox calls its screen small): the menu is top right
	-- there too, but chat starts open, so the strip stays under the top HUD.
	local small = join(
		"SmallTablet",
		6002,
		roblox.Vector2.new(800, 600),
		roblox.Vector2.new(1024, 600),
		Enum.DisplaySize.Small,
		2
	)
	menuRight, stripLeft = layout(small)
	expect(
		menuRight and not stripLeft,
		string.format(
			"on a small tablet the goals strip is not under Roblox's chat window (menu right %s, strip left %s)",
			tostring(menuRight),
			tostring(stripLeft)
		)
	)
	Runtime.RemovePlayer(small)
	Runtime.Advance(2)

	-- A tablet whose screen size comes very late (after the 10 seconds the
	-- interface waits for it): the menu and the strip are put right then.
	local late = join(
		"LateTablet",
		6004,
		roblox.Vector2.new(800, 600),
		roblox.Vector2.new(1180, 820),
		Enum.DisplaySize.Medium,
		25 * 30
	)
	menuRight, stripLeft = layout(late)
	local lateShop = panel(late, "Shop")
	local lateScale = lateShop.AutoScale.Scale
	local lw, lh = lateShop.Size.X.Offset * lateScale, lateShop.Size.Y.Offset * lateScale
	expect(
		not menuRight and not stripLeft and lw <= 1180 * 0.96 + 0.5 and lh <= (820 - 58) * 0.94 + 0.5,
		string.format(
			"a tablet whose screen size comes after the interface was built still gets the menu on the left (menu right %s, strip left %s, shop %.0fx%.0f)",
			tostring(menuRight),
			tostring(stripLeft),
			lw,
			lh
		)
	)
	Runtime.RemovePlayer(late)
	Runtime.Advance(2)

	-- An iPad, with a save that is slow to load, a pass that is not on sale,
	-- a daily reward ready and cash made while away.
	Runtime.DataStores.Stores[SAVE_STORE] = Runtime.DataStores.Stores[SAVE_STORE] or {}
	Runtime.DataStores.Stores[SAVE_STORE]["Player_6003"] = {
		Data = { Cash = 5000, TotalEarned = 9000, Owned = { A_Dropper1 = true } },
	}
	Runtime.ProductInfo[TEST_IDS.VIP].IsForSale = false
	Runtime.ProductInfo[TEST_IDS.VIP].PriceInRobux = nil
	Runtime.DataStores.FailNext = 2
	local pad =
		join("Tablet", 6003, roblox.Vector2.new(800, 600), roblox.Vector2.new(1180, 820), Enum.DisplaySize.Medium, 2)
	hud = gui(pad).HUD
	menuRight, stripLeft, shopSize = layout(pad)
	expect(
		not menuRight and not stripLeft and shopSize.X.Offset == 900,
		string.format(
			"a tablet gets the tablet layout: menu left, strip under the top HUD, standard windows (menu right %s, strip left %s, shop %s)",
			tostring(menuRight),
			tostring(stripLeft),
			tostring(shopSize)
		)
	)
	local sw, sh = hud.AbsoluteSize.X, hud.AbsoluteSize.Y
	local mx, my, mw, mh = menuRect(pad, sw, 820)
	expect(
		my >= 58 + sh * 0.3 + 31 and mx + mw <= sw / 2,
		string.format("its menu is below Roblox's chat window and off its player list (%d,%d %dx%d)", mx, my, mw, mh)
	)

	-- Until the save has loaded, the screen says so.
	local loading = hud:FindFirstChild("Loading")
	expect(
		pad:GetAttribute("DataLoaded") ~= true
			and loading ~= nil
			and loading.Visible
			and findText(loading, "Loading your factory", nil) ~= nil,
		"while the save is loading the screen says the factory is loading"
	)
	Runtime.DataStores.FailNext = 0
	Runtime.AdvanceUntil(function()
		return pad:GetAttribute("DataLoaded") == true
	end, 120)
	Runtime.Advance(3)
	expect(pad:GetAttribute("DataLoaded") == true and not loading.Visible, "and stops saying so once it has")

	-- The daily reward opened by itself. "Welcome back!" then takes its
	-- place, and the daily reward comes back when that is closed.
	local daily = panel(pad, "Daily")
	local notices = gui(pad).Notifications
	expect(daily.Visible and notices:FindFirstChild("Popup") == nil, "the daily reward opens by itself")
	Runtime.Await(function()
		game.ReplicatedStorage.Remotes.OfflineEarnings:FireClient(pad, 12_345, 3 * 3600)
	end, 5)
	Runtime.Advance(0.6)
	local popup = notices:FindFirstChild("Popup")
	expect(popup ~= nil and not daily.Visible, "Welcome back! does not open over the daily reward")
	if popup then
		Runtime.Click(findText(popup, "Let's go!", "TextButton"))
	end
	Runtime.Advance(0.6)
	expect(notices:FindFirstChild("Popup") == nil and daily.Visible, "and the daily reward is back when it is closed")

	-- Roblox's player list is hidden while a window is open (it lies over
	-- the close button), and back after.
	expect(Runtime.CoreGuiOff.PlayerList == true, "Roblox's player list is hidden while a window is open")
	Runtime.Click(menuButton(pad, "Shop"))
	Runtime.Advance(0.6)
	local shop = panel(pad, "Shop")
	expect(
		shop.Visible and not daily.Visible and Runtime.CoreGuiOff.PlayerList == true,
		"and stays hidden when another window takes its place"
	)
	-- "Welcome back!" leaves a window the player opened alone, and no daily
	-- reward takes its place afterwards (one is still ready here).
	Runtime.Await(function()
		game.ReplicatedStorage.Remotes.OfflineEarnings:FireClient(pad, 12_345, 3 * 3600)
	end, 5)
	Runtime.Advance(0.6)
	popup = notices:FindFirstChild("Popup")
	expect(popup ~= nil and shop.Visible, "Welcome back! does not close a window the player opened")
	-- (The pop-up takes the clicks on it, like a window.)
	local backing = popup and popup:FindFirstChild("Sink")
	expect(
		backing ~= nil
			and backing:IsA("TextButton")
			and backing.Text == ""
			and backing.BackgroundTransparency == 1
			and not backing.AutoButtonColor
			and not backing.Selectable
			and backing.Size == roblox.UDim2.fromScale(1, 1)
			and backing.ZIndex <= popup.ZIndex,
		"a pop-up has an invisible button under its content, so clicks on it do not reach the HUD behind"
	)
	if popup then
		Runtime.Click(findText(popup, "Let's go!", "TextButton"))
	end
	Runtime.Advance(0.6)
	expect(
		notices:FindFirstChild("Popup") == nil
			and shop.Visible
			and not daily.Visible
			and pad:GetAttribute("DailyReady") == true,
		"and when it is closed that window is still open, not the daily reward"
	)
	Runtime.Click(shop.Header.Close)
	Runtime.Advance(0.6)
	expect(not shop.Visible and Runtime.CoreGuiOff.PlayerList == nil, "and is back when the window closes")

	-- A double click on a menu button opens the window; it does not open it
	-- and close it again.
	Runtime.Click(menuButton(pad, "Shop"))
	Runtime.Click(menuButton(pad, "Shop"))
	Runtime.Advance(0.1)
	Runtime.Click(menuButton(pad, "Shop"))
	Runtime.Advance(0.6)
	expect(shop.Visible, "a double (or triple) click on a menu button leaves the window open")
	Runtime.Click(menuButton(pad, "Shop"))
	Runtime.Advance(0.6)
	expect(not shop.Visible, "a click later closes it")
	Runtime.Click(menuButton(pad, "Shop"))
	Runtime.Advance(0.6)

	-- A pass that is not on sale has no green price button, and a click on
	-- it does not ask Roblox to sell it.
	local vip = shop:FindFirstChild("VIP", true)
	local vipButton = vip and vip:FindFirstChildWhichIsA("TextButton", true)
	local autoCard = shop:FindFirstChild("AutoCollect", true)
	local autoButton = autoCard and autoCard:FindFirstChildWhichIsA("TextButton", true)
	expect(
		vipButton ~= nil
			and vipButton.Text == "Not on sale"
			and autoButton ~= nil
			and autoButton.Text == " R$ 99"
			and vipButton.BackgroundColor3 ~= autoButton.BackgroundColor3,
		string.format(
			"a pass that is not on sale says so, on a button that is not green ('%s')",
			tostring(vipButton and vipButton.Text)
		)
	)
	local prompts = #Runtime.Prompts
	if vipButton then
		Runtime.Click(vipButton)
	end
	Runtime.Advance(0.5)
	expect(#Runtime.Prompts == prompts, "and a click on it opens no purchase")

	-- Every window has an invisible button under its content, so a click on
	-- the window never reaches what is behind it (the goals strip, the menu).
	local windows, open = 0, {}
	for _, child in hud:GetChildren() do
		if child:IsA("Frame") and string.sub(child.Name, -5) == "Panel" then
			windows += 1
			local sink = child:FindFirstChild("Sink")
			local header = child:FindFirstChild("Header")
			if
				not (
					sink
					and sink:IsA("TextButton")
					and sink.Text == ""
					and sink.BackgroundTransparency == 1
					and not sink.AutoButtonColor
					and not sink.Selectable
					and sink.Size == roblox.UDim2.fromScale(1, 1)
					and sink.ZIndex >= child.ZIndex
					and header
					and sink.ZIndex < header.ZIndex
				)
			then
				table.insert(open, child.Name)
			end
		end
	end
	expect(
		windows >= 9 and #open == 0,
		string.format(
			"every window takes the clicks on it (%d windows; without: %s)",
			windows,
			table.concat(open, ", ")
		)
	)
	Runtime.Click(shop.Header.Close)
	Runtime.Advance(0.6)

	-- A setting shows what the server has saved, also after a double click.
	Runtime.Click(menuButton(pad, "Settings"))
	Runtime.Advance(0.6)
	local settings = panel(pad, "Settings")
	local sounds = findText(settings, "Sounds", "TextButton")
	expect(sounds ~= nil and string.find(sounds.Text, ": ON", 1, true) ~= nil, "(the Sounds setting starts ON)")
	Runtime.Click(sounds)
	expect(string.find(sounds.Text, ": OFF", 1, true) ~= nil, "a click on a setting shows the new value at once")
	Runtime.Click(sounds)
	Runtime.Advance(2)
	local saved = DataService.Get(pad).Settings.Sounds
	expect(
		saved == false
			and pad:GetAttribute("Setting_Sounds") == false
			and string.find(sounds.Text, ": OFF", 1, true) ~= nil,
		string.format(
			"after a double click the setting shows what the server saved (saved %s, shows '%s')",
			tostring(saved),
			sounds.Text
		)
	)
	Runtime.Click(sounds)
	Runtime.Advance(2)
	expect(
		DataService.Get(pad).Settings.Sounds == true and string.find(sounds.Text, ": ON", 1, true) ~= nil,
		"and a click later turns it on again"
	)
	Runtime.Click(settings.Header.Close)
	Runtime.Advance(0.6)

	-- Text that Roblox translates is fitted to its box again: the translation
	-- can be longer than the English.
	local gifts = panel(pad, "Gifts")
	local line = findText(gifts, "Play to open gifts", "TextLabel")
	Runtime.Click(menuButton(pad, "Gifts"))
	Runtime.Advance(0.6)
	local english = line.TextSize
	line.LocalizedText = string.rep("Spiele, um Geschenke zu öffnen! ", 8)
	Runtime.Advance(0.5)
	local translated = line.TextSize
	line.LocalizedText = line.Text
	Runtime.Advance(0.5)
	expect(
		translated < english and line.TextSize == english,
		string.format("a longer translation is fitted to the label (size %d, in English %d)", translated, english)
	)
	Runtime.Click(gifts.Header.Close)

	-- No symbol Roblox's fonts draw as a blank: the arrow U+279C and the
	-- bucket U+1FAA3 (seen in Studio).
	local blank = {}
	local function look(where: string, text: string)
		if string.find(text, utf8.char(0x279C), 1, true) or string.find(text, utf8.char(0x1FAA3), 1, true) then
			table.insert(blank, where .. " '" .. text .. "'")
		end
	end
	for _, d in gui(pad):GetDescendants() do
		if d:IsA("TextLabel") or d:IsA("TextButton") then
			look(d.Name, d.Text)
		end
	end
	for _, d in game:GetDescendants() do
		if d:IsA("LuaSourceContainer") then
			look(
				d:GetFullName(),
				if string.find(d.Source, utf8.char(0x279C), 1, true)
					then utf8.char(0x279C)
					elseif string.find(d.Source, utf8.char(0x1FAA3), 1, true) then utf8.char(0x1FAA3)
					else ""
			)
		end
	end
	expect(
		#blank == 0 and Config.Products.CashSmall.Icon == utf8.char(0x1F9FA),
		string.format("no text or script uses the two symbols Roblox draws blank (%s)", table.concat(blank, "; "))
	)
	noUnexpectedWarnings("studio_screen", { "Load attempt" })
	report("studio_screen")
end)

scenario("phone", function()
	-- A small landscape phone screen: the UI must still build without errors.
	start({
		TestIds = true,
		Viewport = roblox.Vector2.new(780, 360),
		Touch = true,
		DisplaySize = Enum.DisplaySize.Small,
	})
	local alice = Runtime.AddPlayer({ Name = "Alice", Client = true })
	Runtime.Advance(8)
	-- The menu stays clear of the movement thumbstick area (a touch in the lower
	-- two thirds of the left 40% of the screen) and of the jump button.
	local W, H, inset = 780, 360, 58
	local mx, my, mw, mh = menuRect(alice, W, H)
	local function overlaps(x0: number, y0: number, x1: number, y1: number): boolean
		return mx < x1 and mx + mw > x0 and my < y1 and my + mh > y0
	end
	expect(
		not overlaps(0, H / 3, 0.4 * W, H),
		string.format("the menu is clear of the thumbstick area (%d,%d %dx%d)", mx, my, mw, mh)
	)
	expect(not overlaps(W - 95, H - 90, W - 25, H - 20), "the menu is clear of the jump button")
	expect(mx >= 0 and my >= inset and mx + mw <= W and my + mh <= H, "the menu is fully on screen")
	for _, key in { "Shop", "Rebirth", "Daily", "Codes", "Settings" } do
		Runtime.Click(menuButton(alice, key))
		Runtime.Advance(0.5)
	end
	local hud = gui(alice).HUD
	local scale = hud.Top:FindFirstChildOfClass("UIScale")
	expect(
		scale and scale.Scale < 1 and scale.Scale >= 0.6,
		"HUD scales down on a phone (scale " .. tostring(scale and scale.Scale) .. ")"
	)
	-- Every window fits the screen (below the top bar) and is not shrunk past readable.
	local usable = roblox.Vector2.new(780, 360 - 58)
	for _, key in { "Shop", "Rebirth", "Daily", "Codes", "Settings" } do
		local window = panel(alice, key)
		local autoScale = window and window:FindFirstChild("AutoScale")
		if window and autoScale then
			local w = window.Size.X.Offset * autoScale.Scale
			local h = window.Size.Y.Offset * autoScale.Scale
			expect(
				w <= usable.X + 0.5 and h <= usable.Y + 0.5 and autoScale.Scale >= 0.55,
				string.format("the %s window fits a phone (%.0f x %.0f at scale %.2f)", key, w, h, autoScale.Scale)
			)
		else
			expect(false, "the " .. key .. " window has an AutoScale")
		end
	end

	-- Roblox lays its player list out once per session, so the menu stays put
	-- when the screen changes later (here: the app window is resized).
	local anchor, position = gui(alice).HUD.Menu.AnchorPoint, gui(alice).HUD.Menu.Position
	setScreen(roblox.Vector2.new(1366, 1024), Enum.DisplaySize.Medium)
	expect(
		gui(alice).HUD.Menu.AnchorPoint == anchor and gui(alice).HUD.Menu.Position == position,
		"the menu stays where it was placed when the screen changes"
	)
	Runtime.RemovePlayer(alice)
	Runtime.Advance(2)

	-- Other devices, one after another (simulated players share one screen).
	local function useDevice(size: any, displaySize: any, preferredInput: any)
		local game = Runtime.Game()
		game.Workspace.CurrentCamera.ViewportSize = size
		game:GetService("GuiService").ViewportDisplaySize = displaySize
		local input = game:GetService("UserInputService")
		input.TouchEnabled = true
		input.KeyboardEnabled = preferredInput == Enum.PreferredInput.KeyboardAndMouse
		input.MouseEnabled = preferredInput == Enum.PreferredInput.KeyboardAndMouse
		input.PreferredInput = preferredInput
	end
	local function join(name: string): any
		local player = Runtime.AddPlayer({ Name = name, Client = true })
		Runtime.Advance(8)
		-- The daily reward window pops up on joining. These checks are about the
		-- screen with no window open (on a phone, toasts move while one is: see
		-- phone_windows), so close it.
		local daily = panel(player, "Daily")
		if daily and daily.Visible then
			Runtime.Click(daily:FindFirstChild("Close", true))
			Runtime.Advance(0.3)
		end
		return player
	end

	-- A big tablet (a 12.9-inch iPad Pro reports a Medium display). Roblox opens
	-- its player list top right there, so the menu is on the left.
	W, H = 1366, 1024
	useDevice(roblox.Vector2.new(W, H), Enum.DisplaySize.Medium, Enum.PreferredInput.Touch)
	local bigTablet = join("BigTablet")
	mx, my, mw, mh = menuRect(bigTablet, W, H)
	expect(
		mx >= 0 and mx + mw <= W / 2 and my >= inset and my + mh <= H,
		string.format(
			"on a big tablet the menu is on the left, clear of Roblox's player list (%d,%d %dx%d)",
			mx,
			my,
			mw,
			mh
		)
	)
	Runtime.RemovePlayer(bigTablet)
	Runtime.Advance(2)

	-- A regular tablet reports a Small display: Roblox starts its player list
	-- closed there, so the menu is top right, clear of the thumbstick area and of
	-- the big jump button tablets get.
	W, H = 1080, 810
	useDevice(roblox.Vector2.new(W, H), Enum.DisplaySize.Small, Enum.PreferredInput.Touch)
	local tablet = join("Tablet")
	mx, my, mw, mh = menuRect(tablet, W, H)
	expect(
		not overlaps(0, H / 3, 0.4 * W, H),
		string.format("on a tablet the menu is clear of the thumbstick area (%d,%d %dx%d)", mx, my, mw, mh)
	)
	expect(not overlaps(W - 170, H - 210, W - 50, H - 90), "and of the jump button")
	expect(mx >= 0 and my >= inset and mx + mw <= W and my + mh <= H, "and fully on screen")
	Runtime.RemovePlayer(tablet)
	Runtime.Advance(2)

	-- The same tablet with a keyboard: Roblox opens its player list top right
	-- when the keyboard is what the player uses, so the menu is on the left.
	useDevice(roblox.Vector2.new(W, H), Enum.DisplaySize.Small, Enum.PreferredInput.KeyboardAndMouse)
	local keyboardTablet = join("KeyboardTablet")
	mx, my, mw, mh = menuRect(keyboardTablet, W, H)
	expect(
		mx >= 0 and mx + mw <= W / 2 and my >= inset and my + mh <= H,
		string.format("on a tablet used with a keyboard the menu is on the left (%d,%d %dx%d)", mx, my, mw, mh)
	)
	Runtime.RemovePlayer(keyboardTablet)
	Runtime.Advance(2)

	-- Phones from a large iPhone down to an iPhone SE 1st generation (an iPhone 8
	-- or SE, a small Android): every menu button stays clear of the cash counter,
	-- the income, the rebirth bar, the jump button, the thumbstick area, server
	-- announcements and a stack of toasts, and the announcements and toasts stay
	-- off the top HUD. Checked with the usual 7 buttons, again once the video ad
	-- button shows too, and with a 2x boost timer in the top HUD.
	local TycoonService = Runtime.Require(Runtime.Game().ServerScriptService.Server.Services.TycoonService)
	local DataService = Runtime.Require(Runtime.Game().ServerScriptService.Server.Services.DataService)
	local function apart(a: { number }, b: { number }): boolean
		return a[3] <= b[1] or b[3] <= a[1] or a[4] <= b[2] or b[4] <= a[2]
	end
	-- Where the announcements and toasts on screen are: each list's frames
	-- stacked down from its top (announcements) or up from its bottom (toasts).
	-- A frame that grows with its text (AutomaticSize) is as tall as its text
	-- needs, if that is more than its size says.
	local textService = Runtime.Game():GetService("TextService")
	local function frameHeight(frame: any, listWidth: number): number
		local height = frame.Size.Y.Offset
		if frame.AutomaticSize == Enum.AutomaticSize.Y then
			local label = frame:FindFirstChildOfClass("TextLabel")
			if label then
				local width = listWidth + label.Size.X.Offset
				local text =
					textService:GetTextSize(label.Text, label.TextSize, label.Font, roblox.Vector2.new(width, 10000))
				height = math.max(height, label.Size.Y.Offset, text.Y)
			end
		end
		return height
	end
	local function noticeRects(player: any): { [string]: { number } }
		local notices = gui(player).Notifications
		local rects = {}
		for name, info in { Announcements = { notices.Announcements, 6 }, Toasts = { notices.Toasts, 8 } } do
			local list, gap = info[1], info[2]
			local height = 0
			for _, child in list:GetChildren() do
				if child:IsA("Frame") then
					height += frameHeight(child, list.Size.X.Offset) + (if height > 0 then gap else 0)
				end
			end
			local listScale = list:FindFirstChild("AutoScale")
			local s = if listScale then listScale.Scale else 1
			local w, h = list.Size.X.Offset * s, height * s
			local x = list.Position.X.Scale * W + list.Position.X.Offset - list.AnchorPoint.X * w
			local y = inset + list.Position.Y.Scale * (H - inset) + list.Position.Y.Offset - list.AnchorPoint.Y * h
			rects[name] = { x, y, x + w, y + h }
		end
		return rects
	end
	Runtime.AdAvailability = "IsAvailable"
	for _, size in
		{
			{ 932, 430 },
			{ 812, 375 },
			{ 800, 320 },
			{ 780, 360 },
			{ 720, 330 },
			{ 693, 320 },
			{ 667, 375 },
			{ 640, 360 },
			{ 568, 320 },
		}
	do
		W, H = size[1], size[2]
		useDevice(roblox.Vector2.new(W, H), Enum.DisplaySize.Small, Enum.PreferredInput.Touch)
		local phone = join("Phone" .. W)
		local function checkLayout(expected: number)
			Runtime.Await(function()
				for _, text in
					{ "Someone bought 2x Cash!", "Someone just reached Rebirth 5!", "Someone bought Auto Collect!" }
				do
					TycoonService.Announce(text)
				end
				for i = 1, 4 do
					TycoonService.Notify(phone, "Toast " .. i, "info")
				end
			end, 5)
			Runtime.Advance(0.5)
			local buttons = menuButtonRects(phone, W, H)
			local hud = topHudRects(phone, W)
			local others = table.clone(hud)
			others.Jump = { W - 95, H - 90, W - 25, H - 20 }
			others.Thumbstick = { 0, H / 3, 0.4 * W, H }
			for name, rect in noticeRects(phone) do
				others[name] = rect
				expect(
					rect[1] >= 0 and rect[3] <= W and rect[2] >= inset and rect[4] <= H,
					string.format("at %dx%d the %s are on screen", W, H, string.lower(name))
				)
				local covered = {}
				for hudName, hudRect in hud do
					if not apart(rect, hudRect) then
						table.insert(covered, hudName)
					end
				end
				expect(
					#covered == 0,
					string.format(
						"at %dx%d the %s keep off the top HUD (%s)",
						W,
						H,
						string.lower(name),
						table.concat(covered, ", ")
					)
				)
			end
			local clashes = {}
			local count = 0
			for buttonName, rect in buttons do
				count += 1
				expect(
					rect[1] >= 0 and rect[2] >= inset and rect[3] <= W and rect[4] <= H,
					string.format("at %dx%d the %s button is on screen", W, H, buttonName)
				)
				for otherName, otherRect in others do
					if not apart(rect, otherRect) then
						table.insert(clashes, buttonName .. "/" .. otherName)
					end
				end
			end
			expect(
				count == expected,
				string.format("at %dx%d all %d menu buttons are shown (%d)", W, H, expected, count)
			)
			-- The goals strip is top left: on screen, beside the cash counter,
			-- above the thumbstick area, and wide enough to read.
			local strip = hud.Goals
			local stripClashes = {}
			for otherName, otherRect in others do
				if otherName ~= "Goals" and strip and not apart(strip, otherRect) then
					table.insert(stripClashes, otherName)
				end
			end
			expect(
				strip ~= nil
					and strip[1] >= 0
					and strip[2] >= inset
					and strip[3] <= W / 2
					and strip[3] - strip[1] >= 150
					and #stripClashes == 0,
				string.format(
					"at %dx%d the goals strip is top left, clear of everything else (%s; %s)",
					W,
					H,
					if strip then string.format("%d,%d to %d,%d", strip[1], strip[2], strip[3], strip[4]) else "hidden",
					table.concat(stripClashes, ", ")
				)
			)
			expect(
				#clashes == 0,
				string.format(
					"at %dx%d with %d buttons the menu covers nothing else (%s)",
					W,
					H,
					expected,
					table.concat(clashes, ", ")
				)
			)
		end
		-- A new player: the strip says what to do, and there is no rebirth bar yet.
		local _, introShowing = goalsStrip(phone)
		expect(
			introShowing == "Buy" and not gui(phone).HUD.Top.RebirthProgress.Visible,
			string.format("at %dx%d a new player sees the first instruction and no rebirth bar", W, H)
		)
		checkLayout(7)
		-- From here on a player past the intro, close to the next rebirth: the
		-- rebirth bar shows, and the strip shows an order.
		Runtime.Await(function()
			local data = DataService.Get(phone)
			if data then
				data.Rebirths = 1
				data.Cash = 2_250_000 -- (90% of the next rebirth)
				TycoonService.Refresh(phone)
			end
		end, 5)
		Runtime.Advance(1)
		local _, orderShowing = goalsStrip(phone)
		expect(
			orderShowing == "Order" and gui(phone).HUD.Top.RebirthProgress.Visible,
			string.format(
				"at %dx%d a player past the intro, close to a rebirth, sees an order and the rebirth bar (%s)",
				W,
				H,
				tostring(orderShowing)
			)
		)
		-- The player past the intro has rebirthed, so the Slime Lab's button
		-- has joined the menu.
		local lab = menuButton(phone, "Lab")
		expect(
			lab ~= nil and lab.Visible,
			string.format("at %dx%d the Slime Lab's button joins the menu at the first rebirth", W, H)
		)
		Runtime.AdvanceUntil(function()
			local video = menuButton(phone, "Video")
			return video ~= nil and video.Visible
		end, 90)
		checkLayout(9)
		-- With one announcement up, a stack of toasts stays clear of it, and of
		-- the top HUD, also when the toasts are long and wrap.
		local LONG = "We could not confirm that purchase yet. If it is not active, please rejoin! "
			.. "Roblox is slow right now: game passes you own will turn on as soon as it answers."
		-- No menu button is under the notices on screen.
		local function noticesClearOfMenu(when: string)
			local clashes = {}
			for name, rect in noticeRects(phone) do
				if rect[4] > rect[2] then
					for buttonName, buttonRect in menuButtonRects(phone, W, H) do
						if not apart(rect, buttonRect) then
							table.insert(clashes, buttonName .. "/" .. name)
						end
					end
				end
			end
			expect(
				#clashes == 0,
				string.format(
					"at %dx%d%s the notices keep clear of the menu (%s)",
					W,
					H,
					when,
					table.concat(clashes, ", ")
				)
			)
		end
		local function toastsClearOfAnnouncement(when: string)
			for _, text in { "Toast", LONG } do
				Runtime.Advance(6)
				Runtime.Await(function()
					TycoonService.Announce("Someone bought VIP!")
				end, 5)
				Runtime.Advance(0.5)
				Runtime.Await(function()
					for i = 1, 4 do
						TycoonService.Notify(phone, text .. " " .. i, "info")
					end
				end, 5)
				Runtime.Advance(0.5)
				local rects = noticeRects(phone)
				local kind = if text == LONG then "long toasts" else "toasts"
				expect(
					rects.Toasts[4] > rects.Toasts[2] and apart(rects.Announcements, rects.Toasts),
					string.format("at %dx%d%s %s keep clear of an announcement", W, H, when, kind)
				)
				local covered = {}
				for hudName, hudRect in topHudRects(phone, W) do
					if not apart(rects.Toasts, hudRect) then
						table.insert(covered, hudName)
					end
				end
				expect(
					#covered == 0,
					string.format(
						"at %dx%d%s %s keep off the top HUD (%s)",
						W,
						H,
						when,
						kind,
						table.concat(covered, ", ")
					)
				)
				noticesClearOfMenu(when .. " with an announcement and " .. kind)
			end
		end
		toastsClearOfAnnouncement("")
		-- A 2x boost adds its timer to the top HUD, which pushes the rebirth bar
		-- down: an announcement already on screen moves down with it, and toasts
		-- already up that no longer fit under it make way (long ones too).
		local function setBoost(seconds: number)
			Runtime.Await(function()
				local data = DataService.Get(phone)
				if data then
					data.BoostSeconds = seconds
					TycoonService.Refresh(phone)
				end
			end, 5)
			Runtime.Advance(1)
		end
		for _, text in { "Toast", LONG } do
			setBoost(0)
			Runtime.Advance(9)
			Runtime.Await(function()
				TycoonService.Announce("Someone bought VIP!")
			end, 5)
			Runtime.Advance(0.5)
			Runtime.Await(function()
				for i = 1, 4 do
					TycoonService.Notify(phone, text .. " " .. i, "info")
				end
			end, 5)
			Runtime.Advance(0.5)
			setBoost(600)
			local kind = if text == LONG then "long toasts" else "toasts"
			local boostPill = gui(phone).HUD.Top:FindFirstChild("Boost")
			local rects = noticeRects(phone)
			expect(
				boostPill
					and boostPill.Visible
					and rects.Announcements[4] > rects.Announcements[2]
					and rects.Toasts[4] > rects.Toasts[2],
				string.format("(at %dx%d an announcement and %s are up when the boost timer shows)", W, H, kind)
			)
			for name, rect in rects do
				local covered = {}
				for hudName, hudRect in topHudRects(phone, W) do
					if not apart(rect, hudRect) then
						table.insert(covered, hudName)
					end
				end
				expect(
					#covered == 0 and rect[1] >= 0 and rect[3] <= W and rect[2] >= inset and rect[4] <= H,
					string.format(
						"at %dx%d %s up when a boost starts move off the top HUD (%s), on screen",
						W,
						H,
						if name == "Toasts" then kind else "announcements",
						table.concat(covered, ", ")
					)
				)
			end
			expect(
				apart(rects.Announcements, rects.Toasts),
				string.format("at %dx%d %s up when a boost starts make way for the announcement", W, H, kind)
			)
			noticesClearOfMenu(" when a boost starts under " .. kind)
		end
		toastsClearOfAnnouncement(" with a boost")
		checkLayout(9)
		-- With no announcement or boost timer up, the toasts can stack higher: a
		-- full stack keeps clear of the menu and the top HUD too.
		setBoost(0)
		Runtime.Advance(9)
		Runtime.Await(function()
			for i = 1, 4 do
				TycoonService.Notify(phone, "Toast " .. i, "info")
			end
		end, 5)
		Runtime.Advance(0.5)
		local stack = noticeRects(phone).Toasts
		local stacked = 0
		for _, child in gui(phone).Notifications.Toasts:GetChildren() do
			if child:IsA("Frame") then
				stacked += 1
			end
		end
		local stackCovers = {}
		for hudName, hudRect in topHudRects(phone, W) do
			if not apart(stack, hudRect) then
				table.insert(stackCovers, hudName)
			end
		end
		expect(
			stacked >= 3
				and stack[1] >= 0
				and stack[3] <= W
				and stack[2] >= inset
				and stack[4] <= H
				and #stackCovers == 0,
			string.format(
				"at %dx%d a stack of %d toasts is on screen and off the top HUD (%s)",
				W,
				H,
				stacked,
				table.concat(stackCovers, ", ")
			)
		)
		noticesClearOfMenu(string.format(" with %d toasts and no announcement", stacked))
		local notices = gui(phone).Notifications
		expect(notices.Toasts.ZIndex > notices.Announcements.ZIndex, "toasts draw over announcements where they meet")
		Runtime.RemovePlayer(phone)
		Runtime.Advance(2)
	end

	-- A computer whose game window is resized: the top HUD scales with the
	-- screen, and notices already up move with it and stay on screen.
	W, H = 1280, 720
	useDevice(roblox.Vector2.new(W, H), Enum.DisplaySize.Medium, Enum.PreferredInput.KeyboardAndMouse)
	local resized = join("Resized")
	for _, size in { { 1920, 1080 }, { 1024, 600 }, { 1280, 720 } } do
		Runtime.Advance(9)
		Runtime.Await(function()
			for _, text in { "Someone bought 2x Cash!", "Someone just reached Rebirth 5!" } do
				TycoonService.Announce(text)
			end
			for i = 1, 4 do
				TycoonService.Notify(resized, "Toast " .. i, "info")
			end
		end, 5)
		Runtime.Advance(0.5)
		W, H = size[1], size[2]
		setScreen(roblox.Vector2.new(W, H), Enum.DisplaySize.Medium)
		local hud = topHudRects(resized, W)
		for name, rect in noticeRects(resized) do
			local covered = {}
			for hudName, hudRect in hud do
				if not apart(rect, hudRect) then
					table.insert(covered, hudName)
				end
			end
			expect(
				rect[4] > rect[2]
					and rect[1] >= 0
					and rect[3] <= W
					and rect[2] >= inset
					and rect[4] <= H
					and #covered == 0,
				string.format(
					"when the window is resized to %dx%d the %s already up stay on screen and off the top HUD (%s)",
					W,
					H,
					string.lower(name),
					table.concat(covered, ", ")
				)
			)
		end
	end
	Runtime.RemovePlayer(resized)
	Runtime.Advance(2)
	noUnexpectedWarnings("phone")
	report("phone")
end)

-- A finger needs about 44 pixels (Apple's and Google's guideline).
local MIN_TAP = 44

-- How big a GUI object is on screen, in pixels, and the scale it is drawn at:
-- worked out down from its ScreenGui the way Roblox does it (UDim2 sizes,
-- UIPadding, grid cells and the game's AutoScale), as
-- tools/render/gui_preview.py draws it. (The stand-in lays nothing out.)
local function guiBox(inst: any): (number, number, number)
	if inst:IsA("ScreenGui") then
		return inst.AbsoluteSize.X, inst.AbsoluteSize.Y, 1
	end
	local parent = inst.Parent
	local pw, ph, k = guiBox(parent)
	local pad = parent:FindFirstChildOfClass("UIPadding")
	if pad then
		pw -= (pad.PaddingLeft.Offset + pad.PaddingRight.Offset) * k
		ph -= (pad.PaddingTop.Offset + pad.PaddingBottom.Offset) * k
	end
	local grid = parent:FindFirstChildOfClass("UIGridLayout")
	local size = if grid then grid.CellSize else inst.Size
	local scale = inst:FindFirstChild("AutoScale")
	local s = if scale then scale.Scale else 1
	return (size.X.Scale * pw + size.X.Offset * k) * s, (size.Y.Scale * ph + size.Y.Offset * k) * s, k * s
end

-- The buttons and text boxes showing under `root` that are too small for a finger.
local function smallControls(root: any): { string }
	local small = {}
	local function visit(inst: any)
		for _, child in inst:GetChildren() do
			if child:IsA("GuiObject") and child.Visible then
				if child:IsA("GuiButton") or child:IsA("TextBox") then
					local w, h = guiBox(child)
					if math.min(w, h) < MIN_TAP - 0.5 then
						table.insert(small, string.format("%s '%s' %.0fx%.0f", child.Name, child.Text, w, h))
					end
				end
				visit(child)
			end
		end
	end
	visit(root)
	return small
end

---------------------------------------------------------------------------
-- UI snapshots: the player's whole interface as JSON, drawn into a picture by
-- tools/render/gui_preview.py (layout check without Roblox Studio).
---------------------------------------------------------------------------

local function dumpGui(player: any, name: string)
	local function get(inst: any, prop: string): any
		local ok, value = pcall(function()
			return inst[prop]
		end)
		return if ok then value else nil
	end
	local function udim2(v: any): { number }
		return { v.X.Scale, v.X.Offset, v.Y.Scale, v.Y.Offset }
	end
	local function color(c: any): { number }
		return { c.R, c.G, c.B }
	end
	local function node(inst: any): any
		local n: any = { class = inst.ClassName, name = inst.Name, children = {} }
		if inst:IsA("GuiObject") then
			n.visible = inst.Visible
			n.position = udim2(inst.Position)
			n.size = udim2(inst.Size)
			n.anchor = { inst.AnchorPoint.X, inst.AnchorPoint.Y }
			n.bg = color(inst.BackgroundColor3)
			n.bgt = inst.BackgroundTransparency
			n.z = inst.ZIndex
			n.order = inst.LayoutOrder
			if inst:IsA("TextLabel") or inst:IsA("TextButton") or inst:IsA("TextBox") then
				n.text = inst.Text
				n.textSize = inst.TextSize
				n.textColor = color(inst.TextColor3)
				n.textScaled = get(inst, "TextScaled") == true
				n.wrapped = get(inst, "TextWrapped") == true
				n.xalign = inst.TextXAlignment.Name
				n.yalign = inst.TextYAlignment.Name
				n.textTransparency = get(inst, "TextTransparency") or 0
				n.fitMax = inst:GetAttribute("FitMaxTextSize")
				if inst:IsA("TextBox") and inst.Text == "" then
					n.text = inst.PlaceholderText
				end
			end
			n.clips = get(inst, "ClipsDescendants") == true or inst:IsA("ScrollingFrame")
		elseif inst:IsA("UIScale") then
			n.scale = inst.Scale
		elseif inst:IsA("UIListLayout") then
			n.fill = inst.FillDirection.Name
			n.padding = { inst.Padding.Scale, inst.Padding.Offset }
			n.halign = inst.HorizontalAlignment.Name
			n.valign = inst.VerticalAlignment.Name
		elseif inst:IsA("UIGridLayout") then
			n.cell = udim2(inst.CellSize)
			n.cellPadding = udim2(inst.CellPadding)
			n.maxCells = inst.FillDirectionMaxCells
			n.halign = inst.HorizontalAlignment.Name
		elseif inst:IsA("UIPadding") then
			n.pad = {
				inst.PaddingLeft.Offset,
				inst.PaddingRight.Offset,
				inst.PaddingTop.Offset,
				inst.PaddingBottom.Offset,
			}
		elseif inst:IsA("UICorner") then
			n.radius = { inst.CornerRadius.Scale, inst.CornerRadius.Offset }
		elseif inst:IsA("UITextSizeConstraint") then
			n.maxText = inst.MaxTextSize
			n.minText = inst.MinTextSize
		elseif inst:IsA("UIStroke") then
			n.thickness = inst.Thickness
			n.color = color(inst.Color)
			n.mode = inst.ApplyStrokeMode.Name
			n.transparency = inst.Transparency
		elseif inst:IsA("UIGradient") then
			n.keys = {}
			for _, k in inst.Color.Keypoints do
				table.insert(n.keys, color(k.Value))
			end
		elseif inst:IsA("ScreenGui") then
			n.displayOrder = inst.DisplayOrder
			n.ignoreInset = inst.IgnoreGuiInset
			n.enabled = inst.Enabled
		end
		for _, child in inst:GetChildren() do
			if child:IsA("GuiBase") or child:IsA("UIBase") then
				table.insert(n.children, node(child))
			end
		end
		return n
	end
	local roots = {}
	for _, screen in gui(player):GetChildren() do
		if screen:IsA("ScreenGui") then
			table.insert(roots, node(screen))
		end
	end
	local viewport = Runtime.ViewportSize
	if not fs.isDir("build/screens") then
		fs.writeDir("build/screens")
	end
	fs.writeFile(
		"build/screens/" .. name .. ".json",
		serde.encode("json", { viewport = { viewport.X, viewport.Y }, inset = 58, roots = roots })
	)
end

local function snapshotTour(prefix: string)
	local alice = Runtime.AddPlayer({ Name = "Alice", Client = true })
	Runtime.Advance(8)
	-- On a phone, every button in each picture must be big enough for a finger
	-- (from here on, dumpGui checks that too).
	local phone = Runtime.TouchDevice and Runtime.ViewportSize.Y < 500
	local save = dumpGui
	local function dumpGui(player: any, name: string)
		save(player, name)
		if phone then
			local small = smallControls(gui(player).HUD)
			expect(
				#small == 0,
				string.format("%s: every button is at least %d px (%s)", name, MIN_TAP, table.concat(small, ", "))
			)
		end
	end
	dumpGui(alice, prefix .. "_intro") -- a new player's first instruction
	touchButton(alice, "A_Dropper1")
	Runtime.Advance(6.5) -- the daily window pops up after the first build
	dumpGui(alice, prefix .. "_daily")
	local daily = panel(alice, "Daily")
	if daily and daily.Visible then
		Runtime.Click(daily:FindFirstChild("Close", true))
	end
	-- Redeem a boost code through the UI (shows the toast and the boost timer).
	Runtime.Click(menuButton(alice, "Codes"))
	Runtime.Advance(0.6)
	local codes = panel(alice, "Codes")
	codes:FindFirstChild("CodeBox", true).Text = "GOOEY"
	Runtime.Click(findText(codes, "REDEEM", "TextButton"))
	Runtime.Advance(1.2)
	dumpGui(alice, prefix .. "_codes")
	for _, key in { "Shop", "Rebirth", "Settings" } do
		Runtime.Click(menuButton(alice, key))
		Runtime.Advance(0.6)
		dumpGui(alice, prefix .. "_" .. string.lower(key))
		if key == "Shop" then
			Runtime.Click(findText(panel(alice, "Shop"), "Cash & Boosts", "TextButton"))
			Runtime.Advance(0.3)
			dumpGui(alice, prefix .. "_products")
		end
	end
	Runtime.Click(menuButton(alice, "Settings")) -- close it again
	Runtime.Advance(4)
	dumpGui(alice, prefix .. "_hud")
	-- Free gifts a few minutes in: one opened, one waiting, the rest counting down.
	Runtime.Advance(5.5 * 60, 1)
	Runtime.Click(menuButton(alice, "Gifts"))
	Runtime.Advance(0.6)
	local giftsPanel = panel(alice, "Gifts")
	local firstTile = giftsPanel and giftsPanel:FindFirstChild("Gift1", true)
	local first = firstTile and firstTile:FindFirstChild("Open", true)
	if first then
		Runtime.Click(first)
	end
	Runtime.Advance(1.2)
	dumpGui(alice, prefix .. "_gifts")
	-- The goals strip: the intro's "what comes next", then (past the intro,
	-- with daily orders) an order in progress and the window with every order.
	Runtime.Click(giftsPanel:FindFirstChild("Close", true))
	local strip = gui(alice).HUD.Goals
	local function claimAll()
		for _ = 1, 12 do
			if strip:GetAttribute("Showing") ~= "Claim" then
				break
			end
			Runtime.Click(strip)
			Runtime.Advance(0.6)
		end
	end
	claimAll()
	touchButton(alice, "A_Dropper2")
	Runtime.Advance(8)
	claimAll()
	Runtime.Advance(6)
	dumpGui(alice, prefix .. "_next")
	local services = Runtime.Game().ServerScriptService.Server.Services
	local DataService = Runtime.Require(services.DataService)
	local TycoonService = Runtime.Require(services.TycoonService)
	Runtime.Await(function()
		local data = DataService.Get(alice)
		data.Rebirths = 1
		data.Orders.Index = 11
		TycoonService.Refresh(alice)
		data.TotalEarned += 8_000
		data.Stats.PlayTime += 900
		TycoonService.Refresh(alice)
	end, 5)
	Runtime.Advance(8)
	dumpGui(alice, prefix .. "_order")
	Runtime.Click(strip) -- claims the finished daily order
	Runtime.Advance(8)
	Runtime.Click(strip)
	Runtime.Advance(0.6)
	dumpGui(alice, prefix .. "_orders")
end

---------------------------------------------------------------------------
-- Tap targets, windows and toasts on phones; small interface fixes
---------------------------------------------------------------------------

-- Where the open window is in its ScreenGui ({x0, y0, x1, y1}), where its
-- title bar ends and where its close button starts.
local function windowRect(window: any): ({ number }, number, number)
	local sw, sh = guiBox(window.Parent)
	local w, h, k = guiBox(window)
	local x = window.Position.X.Scale * sw + window.Position.X.Offset - window.AnchorPoint.X * w
	local y = window.Position.Y.Scale * sh - window.AnchorPoint.Y * h
	local header = window.Header
	local close = header.Close
	local closeRight = x + w + close.Position.X.Offset * k
	return { x, y, x + w, y + h }, y + header.Size.Y.Offset * k, closeRight - close.Size.X.Offset * k
end

-- Where the toasts on screen are in their ScreenGui ({x0, y0, x1, y1}), and how many.
local function toastRect(player: any): ({ number }, number)
	local list = gui(player).Notifications.Toasts
	local sw, sh = guiBox(list.Parent)
	local s = list.AutoScale.Scale
	local height, count = 0, 0
	for _, child in list:GetChildren() do
		if child:IsA("Frame") then
			height += child.Size.Y.Offset + (if count > 0 then 8 else 0)
			count += 1
		end
	end
	local w, h = list.Size.X.Offset * s, height * s
	local x = list.Position.X.Scale * sw + list.Position.X.Offset - list.AnchorPoint.X * w
	local y = list.Position.Y.Scale * sh + list.Position.Y.Offset - list.AnchorPoint.Y * h
	return { x, y, x + w, y + h }, count
end

-- Opens each window on a phone and checks that it fits the screen and that
-- every button in it is big enough for a finger. Returns the Codes window, open.
local function checkPhoneWindows(player: any, label: string, withVideo: boolean): any
	local hud = gui(player).HUD
	local sw, sh = guiBox(hud)
	-- Everything in the HUD that takes a tap: the menu, the boost timer, the
	-- rebirth bar and the goals strip. (The windows are closed here, or hidden.)
	local strip = hud.Goals
	local boost = hud.Top.Boost
	local small = {}
	for _, child in hud:GetChildren() do
		if child:IsA("GuiObject") and child.Visible and string.sub(child.Name, -5) ~= "Panel" then
			if child:IsA("GuiButton") then
				local w, h = guiBox(child)
				if math.min(w, h) < MIN_TAP - 0.5 then
					table.insert(small, string.format("%s %.0fx%.0f", child.Name, w, h))
				end
			end
			for _, name in smallControls(child) do
				table.insert(small, name)
			end
		end
	end
	expect(
		strip.Visible and boost.Visible and hud.Top.RebirthProgress.Visible and #small == 0,
		string.format("%s: the HUD's buttons are at least %d px (%s)", label, MIN_TAP, table.concat(small, ", "))
	)
	local keys = { "Daily", "Shop", "Products", "Rebirth", "Lab", "Orders", "Gifts", "Settings", "Codes" }
	if withVideo then
		table.insert(keys, 1, "Video")
	end
	local window
	local opened = {}
	for _, key in keys do
		if key == "Products" then
			Runtime.Click(findText(panel(player, "Shop"), "Cash & Boosts", "TextButton"))
		elseif key == "Orders" then
			-- A tap on the strip opens the window, or first claims an order that is done.
			window = panel(player, "Factory Orders")
			for _ = 1, 4 do
				if window.Visible then
					break
				end
				Runtime.Click(strip)
				Runtime.Advance(1)
			end
		else
			window = panel(player, if key == "Video" then "Free Cash" elseif key == "Lab" then "Slime Lab" else key)
			if not (window and window.Visible) then
				Runtime.Click(menuButton(player, key))
			end
		end
		Runtime.Advance(0.5)
		local w, h, k = guiBox(window)
		expect(
			window.Visible and w <= sw * 0.96 + 0.5 and h <= sh * 0.94 + 0.5 and k >= 0.6,
			string.format(
				"%s: the %s window fits the screen (%.0fx%.0f of %.0fx%.0f at scale %.2f)",
				label,
				key,
				w,
				h,
				sw,
				sh,
				k
			)
		)
		small = smallControls(window)
		if key == "Orders" or key == "Lab" then
			-- (Also the buttons of rows that have nothing to claim or buy just now.)
			for _, d in window:GetDescendants() do
				if d:IsA("GuiButton") and (d.Name == "Claim" or d.Name == "Buy") and not d.Visible then
					local bw, bh = guiBox(d)
					if math.min(bw, bh) < MIN_TAP - 0.5 then
						table.insert(small, string.format("%s %.0fx%.0f", d.Name, bw, bh))
					end
				end
			end
		end
		expect(
			#small == 0,
			string.format(
				"%s: the %s window's buttons are at least %d px (%s)",
				label,
				key,
				MIN_TAP,
				table.concat(small, ", ")
			)
		)
		opened[window] = true
	end
	-- Any other window there is (one added later, say) is measured as well,
	-- without opening it: it must fit, with buttons a finger can hit.
	local others = {}
	for _, child in hud:GetChildren() do
		if child:IsA("Frame") and string.sub(child.Name, -5) == "Panel" and not opened[child] then
			table.insert(others, child)
		end
	end
	local bad = {}
	for _, other in others do
		local w, h, k = guiBox(other)
		if not (w <= sw * 0.96 + 0.5 and h <= sh * 0.94 + 0.5 and k >= 0.6) then
			table.insert(bad, string.format("%s %.0fx%.0f at scale %.2f", other.Name, w, h, k))
		end
		for _, name in smallControls(other) do
			table.insert(bad, other.Name .. ": " .. name)
		end
	end
	expect(
		#others == (if withVideo then 0 else 1) and #bad == 0,
		string.format(
			"%s: every other window fits too, with buttons of at least %d px (%d more; %s)",
			label,
			MIN_TAP,
			#others,
			table.concat(bad, ", ")
		)
	)
	-- A scrolling list cuts off what is outside it: its rows are kept far
	-- enough inside it for their outlines (3 units, drawn outside a row).
	local lists, cut = 0, {}
	for _, d in hud:GetDescendants() do
		if d:IsA("ScrollingFrame") then
			lists += 1
			local pad = d:FindFirstChildOfClass("UIPadding")
			local least = if pad
				then math.min(
					pad.PaddingTop.Offset,
					pad.PaddingBottom.Offset,
					pad.PaddingLeft.Offset,
					pad.PaddingRight.Offset
				)
				else 0
			if least < 3 then
				table.insert(cut, string.format("%s in %s (%d)", d.Name, d.Parent.Parent.Name, least))
			end
		end
	end
	expect(
		lists >= 3 and #cut == 0,
		string.format(
			"%s: scrolling lists keep room for their rows' outlines (%d lists; %s)",
			label,
			lists,
			table.concat(cut, ", ")
		)
	)
	return window
end

-- The texts showing under `root` that do not fit their label or button, at
-- the TextSize they have now. (Not those whose box grows with the text.)
local function overflowingTexts(root: any): { string }
	local textService = Runtime.Game():GetService("TextService")
	local found = {}
	local function visit(inst: any)
		for _, child in inst:GetChildren() do
			if child:IsA("GuiObject") and child.Visible then
				if
					(child:IsA("TextLabel") or child:IsA("TextButton"))
					and child.Text ~= ""
					and child.AutomaticSize == Enum.AutomaticSize.None
				then
					local w, h, k = Runtime.GuiSize(child)
					if w and h and k and k > 0 then
						local width, height = w / k, h / k
						local frame =
							roblox.Vector2.new(if child.TextWrapped then math.max(width, 1) else 100000, 100000)
						local bounds = textService:GetTextSize(child.Text, child.TextSize, child.Font, frame)
						if bounds.X > width + 2 or bounds.Y > height + 2 then -- (sizes on screen are whole pixels)
							table.insert(
								found,
								string.format(
									"%s '%s' %.0fx%.0f in %.0fx%.0f at size %d",
									child.Name,
									string.sub(child.Text, 1, 24),
									bounds.X,
									bounds.Y,
									width,
									height,
									child.TextSize
								)
							)
						end
					end
				end
				visit(child)
			end
		end
	end
	visit(root)
	return found
end

-- With Roblox's Text Size setting at its largest, every text still fits its
-- label or button: in the HUD, in toasts and announcements, and in each window
-- (shown one at a time, as they are when open). Back at the default setting
-- every text has the size it had before.
local function checkLargeText(player: any, label: string)
	local hud = gui(player).HUD
	local notices = gui(player).Notifications
	local windows = {}
	for _, child in hud:GetChildren() do
		if child:IsA("Frame") and string.sub(child.Name, -5) == "Panel" then
			child.Visible = false
			table.insert(windows, child)
		end
	end
	local function texts(): { [any]: number }
		local sizes = {}
		for _, d in gui(player):GetDescendants() do
			if d:IsA("TextLabel") or d:IsA("TextButton") then
				sizes[d] = d.TextSize
			end
		end
		return sizes
	end
	local function tour(): ({ string }, number)
		local found, count = {}, 0
		local function look(root: any)
			for _, name in overflowingTexts(root) do
				table.insert(found, name)
			end
		end
		look(notices)
		look(hud)
		for _, window in windows do
			window.Visible = true
			Runtime.Advance(0.2)
			look(window)
			window.Visible = false
			count += 1
		end
		return found, count
	end
	Runtime.Advance(0.5)
	local before = texts()
	Runtime.SetPreferredTextSize(4)
	Runtime.Advance(1)
	local overflowing, count = tour()
	local shrunk = 0
	-- (A toast or a row can be gone by now.)
	local function sizeNow(object: any): number?
		local ok, size = pcall(function()
			return if object:IsDescendantOf(Runtime.Game()) then object.TextSize else nil
		end)
		return if ok then size else nil
	end
	for object, size in before do
		local now = sizeNow(object)
		if now and now < size then
			shrunk += 1
		end
	end
	expect(
		count >= 9 and #overflowing == 0 and shrunk > 0,
		string.format(
			"%s with the largest Text Size every text fits its label or button (%d windows, %d texts made smaller; %d do not fit: %s)",
			label,
			count,
			shrunk,
			#overflowing,
			table.concat(overflowing, "; ", 1, math.min(#overflowing, 12))
		)
	)
	Runtime.SetPreferredTextSize(1)
	Runtime.Advance(1)
	local changed = {}
	for object, size in before do
		local now = sizeNow(object)
		if now and now ~= size then
			table.insert(
				changed,
				string.format("%s '%s' %d, was %d", object.Name, string.sub(object.Text, 1, 20), now, size)
			)
		end
	end
	expect(
		#changed == 0,
		string.format(
			"%s back at the default Text Size every text has the size it had (%d changed: %s)",
			label,
			#changed,
			table.concat(changed, "; ", 1, math.min(#changed, 8))
		)
	)
end

-- Phones, from the smallest up, and one with a notch: every window fits, with
-- buttons a finger can hit, and toasts keep off an open window's buttons.
scenario("phone_windows", function()
	start({
		TestIds = true,
		Viewport = roblox.Vector2.new(568, 320),
		Touch = true,
		DisplaySize = Enum.DisplaySize.Small,
		-- An event is on, so its banner shows under the top HUD.
		Patch = function(source: string): string
			local events = string.format(
				'Config.Events = {\n\t{ Name = "Slime Weekend", StartsAt = %d, EndsAt = %d, CashMultiplier = 2 },\n} :: { EventInfo }',
				Runtime.Epoch - 60,
				Runtime.Epoch + 86400
			)
			local patched, count = string.gsub(source, "Config%.Events = {} :: { EventInfo }", function()
				return events
			end)
			assert(count == 1, "Config.Events not found")
			return patched
		end,
	})
	Runtime.AdAvailability = "IsAvailable"
	local game = Runtime.Game()
	local TycoonService = Runtime.Require(game.ServerScriptService.Server.Services.TycoonService)
	local DataService = Runtime.Require(game.ServerScriptService.Server.Services.DataService)
	local function apart(a: { number }, b: { number }): boolean
		return a[3] <= b[1] or b[3] <= a[1] or a[4] <= b[2] or b[4] <= a[2]
	end
	-- { width, height, safe-area insets (left and right, bottom) }
	for _, device in
		{ { 568, 320, 0, 0 }, { 667, 375, 0, 0 }, { 780, 360, 0, 0 }, { 932, 430, 0, 0 }, { 844, 390, 47, 21 } }
	do
		local W, H, side, bottom = device[1], device[2], device[3], device[4]
		local label = string.format("at %dx%d%s", W, H, if side > 0 then " with a notch" else "")
		game.Workspace.CurrentCamera.ViewportSize = roblox.Vector2.new(W, H)
		Runtime.SafeInsets = { Left = side, Right = side, Bottom = bottom }
		local phone = Runtime.AddPlayer({ Name = "Phone" .. W, Client = true })
		Runtime.Advance(8)
		local hud = gui(phone).HUD
		local sw, sh = guiBox(hud)
		expect(
			sw == W - 2 * side and sh == H - 58 - bottom,
			string.format("(%s the interface has %dx%d pixels)", label, sw, sh)
		)
		-- The menu is inside the safe area, and the game knows where it is.
		local mx, my, mw, mh = menuRect(phone, sw, H - bottom)
		expect(
			mx >= 0 and mx + mw <= sw and my + mh <= H - bottom,
			string.format("%s the menu is on screen (%d,%d %dx%d)", label, mx, my, mw, mh)
		)
		Runtime.AdvanceUntil(function()
			local video = menuButton(phone, "Video")
			return video ~= nil and video.Visible
		end, 90)
		-- A player one rebirth in and close to the next, with a boost running:
		-- the Lab button, the Starter Pack, daily orders, the rebirth bar and the
		-- boost timer all show.
		Runtime.Await(function()
			local data = DataService.Get(phone)
			data.Rebirths = 1
			data.Cash = 2_250_000 -- (90% of the next rebirth)
			data.Goo = 50
			data.BoostSeconds = 3000
			TycoonService.Refresh(phone)
		end, 5)
		Runtime.Advance(2)
		local lab = menuButton(phone, "Lab")
		expect(
			lab ~= nil and lab.Visible and phone:GetAttribute("StarterPackOffered") == true,
			label .. " (the Lab button and the Starter Pack show after a rebirth)"
		)
		-- With the Lab's button the menu is at its fullest: still on screen, and
		-- clear of the top HUD, the goals strip and the event banner.
		mx, my, mw, mh = menuRect(phone, sw, H - bottom)
		expect(
			mx >= 0 and mx + mw <= sw and my + mh <= H - bottom,
			string.format("%s the full menu is on screen (%d,%d %dx%d)", label, mx, my, mw, mh)
		)
		local banner = hud:FindFirstChild("EventBanner")
		local pieces = topHudRects(phone, sw)
		for name, piece in { Goals = hud.Goals, EventBanner = banner } do
			local w, h = guiBox(piece)
			local x = piece.Position.X.Scale * sw + piece.Position.X.Offset - piece.AnchorPoint.X * w
			local y = 58 + piece.Position.Y.Offset - piece.AnchorPoint.Y * h
			pieces[name] = { x, y, x + w, y + h }
		end
		expect(
			banner ~= nil and banner.Visible and hud.Goals.Visible and pieces.Boost ~= nil,
			label .. " (the event banner, the strip and the boost timer show)"
		)
		local clashes = {}
		local names = {}
		for name in pieces do
			table.insert(names, name)
		end
		table.sort(names)
		for i, name in names do
			local rect = pieces[name]
			if rect[1] < 0 or rect[3] > sw or rect[2] < 58 or rect[4] > H - bottom then
				table.insert(clashes, name .. " off screen")
			end
			for buttonName, buttonRect in menuButtonRects(phone, sw, H - bottom) do
				if not apart(rect, buttonRect) then
					table.insert(clashes, name .. "/" .. buttonName)
				end
			end
			for j = i + 1, #names do
				-- (The boost timer's tap area reaches over the income on purpose.)
				local pair = name .. "/" .. names[j]
				if pair ~= "Boost/Income" and not apart(rect, pieces[names[j]]) then
					table.insert(clashes, pair)
				end
			end
		end
		expect(
			#clashes == 0,
			string.format(
				"%s the top HUD, the strip, the banner and the menu keep off each other (%s)",
				label,
				table.concat(clashes, ", ")
			)
		)
		-- The strip ends above the movement thumbstick's area (the lower two
		-- thirds of the left of the screen).
		expect(
			pieces.Goals[4] <= H / 3 + 0.5,
			string.format(
				"%s the goals strip ends above the thumbstick area (%.0f of %.0f)",
				label,
				pieces.Goals[4],
				H / 3
			)
		)
		local codes = checkPhoneWindows(phone, label, true)
		-- The Rebirth window's rows end above its button.
		local rebirth = panel(phone, "Rebirth")
		local lowest = 0
		for _, child in rebirth.Content:GetChildren() do
			if child:IsA("GuiObject") and not child:IsA("GuiButton") then
				lowest = math.max(lowest, child.Position.Y.Offset + child.Size.Y.Offset)
			end
		end
		local rebirthButton = rebirth.Content:FindFirstChildWhichIsA("GuiButton")
		local buttonTop = rebirth.Size.Y.Offset - 106 + rebirthButton.Position.Y.Offset - rebirthButton.Size.Y.Offset
		expect(
			rebirth.Content:FindFirstChild("Goo") ~= nil and lowest <= buttonTop,
			string.format(
				"%s the Rebirth window's rows end above its button (%d, button from %d)",
				label,
				lowest,
				buttonTop
			)
		)
		-- The Starter Pack's card is in the shop, with a finger-sized button.
		local pack = panel(phone, "Shop"):FindFirstChild("StarterPack", true)
		local packButton = pack and pack:FindFirstChildWhichIsA("GuiButton")
		local packW, packH = 0, 0
		if packButton then
			packW, packH = guiBox(packButton)
		end
		expect(
			pack ~= nil and pack.Visible and math.min(packW, packH) >= MIN_TAP - 0.5,
			string.format("%s the Starter Pack's button is at least %d px (%.0fx%.0f)", label, MIN_TAP, packW, packH)
		)

		-- A toast while a window is open sits on the window's title bar, left of
		-- its close button: not on the window's buttons. Announcements wait.
		local notices = gui(phone).Notifications
		Runtime.Click(findText(codes, "REDEEM", "TextButton")) -- (no code typed: nothing happens)
		codes:FindFirstChild("CodeBox", true).Text = "NOSUCHCODE"
		Runtime.Click(findText(codes, "REDEEM", "TextButton"))
		Runtime.Advance(1)
		local rect, count = toastRect(phone)
		local window, titleBottom, closeLeft = windowRect(codes)
		expect(
			count == 1
				and rect[1] >= window[1]
				and rect[3] <= closeLeft
				and rect[2] >= window[2]
				and rect[4] <= titleBottom + 0.5,
			string.format(
				"%s a toast over an open window stays on its title bar (%d toasts at %.0f,%.0f-%.0f,%.0f; bar %.0f,%.0f-%.0f,%.0f)",
				label,
				count,
				rect[1],
				rect[2],
				rect[3],
				rect[4],
				window[1],
				window[2],
				closeLeft,
				titleBottom
			)
		)
		expect(not notices.Announcements.Visible, label .. " announcements wait while a window is open")
		-- When the window closes, toasts already up go back to the bottom.
		Runtime.Click(codes.Header.Close)
		Runtime.Advance(0.3)
		rect, count = toastRect(phone)
		expect(
			count == 1 and not codes.Visible and rect[4] > sh / 2 and rect[4] <= sh and rect[1] >= 0 and rect[3] <= sw,
			string.format(
				"%s the toast goes back to the bottom when the window closes (%.0f-%.0f of %.0f)",
				label,
				rect[2],
				rect[4],
				sh
			)
		)
		expect(notices.Announcements.Visible, label .. " and announcements show again")
		-- A stack of toasts up when a window opens moves out of its way too.
		Runtime.Advance(8)
		Runtime.Await(function()
			for i = 1, 3 do
				TycoonService.Notify(phone, "Toast " .. i, "info")
			end
		end, 5)
		Runtime.Advance(0.5)
		Runtime.Click(menuButton(phone, "Shop"))
		Runtime.Advance(0.5)
		rect, count = toastRect(phone)
		local shop = panel(phone, "Shop")
		window, titleBottom, closeLeft = windowRect(shop)
		local content = { window[1], titleBottom + 0.5, window[3], window[4] }
		expect(
			count >= 1 and apart(rect, content) and rect[3] <= closeLeft,
			string.format(
				"%s toasts up when a window opens move off its buttons (%d left, down to %.0f; bar ends %.0f)",
				label,
				count,
				rect[4],
				titleBottom
			)
		)
		Runtime.Click(shop.Header.Close)

		-- A message that waits for the player (Notify.Popup) has a finger-sized button too.
		Runtime.Await(function()
			TycoonService.Notify(phone, "Something to read.", "alert")
		end, 5)
		Runtime.Advance(0.6)
		local popup = notices:FindFirstChild("Popup")
		local small = smallControls(notices)
		expect(
			popup ~= nil and #small == 0,
			string.format("%s a pop-up's button is at least %d px (%s)", label, MIN_TAP, table.concat(small, ", "))
		)
		if popup then
			Runtime.Click(findText(popup, "OK", "TextButton")) -- (not the invisible button under its content)
			Runtime.Advance(0.3)
		end

		-- The welcome-back pop-up with its Night Shift offer: two finger-sized
		-- buttons, on screen.
		Runtime.Await(function()
			game.ReplicatedStorage.Remotes.OfflineEarnings:FireClient(phone, 12_345, 3 * 3600, 67_890)
		end, 5)
		Runtime.Advance(0.6)
		popup = notices:FindFirstChild("Popup")
		small = smallControls(notices)
		local popupW, popupH = 0, 0
		if popup then
			popupW, popupH = guiBox(popup)
		end
		expect(
			popup ~= nil and popup:FindFirstChild("Extra") ~= nil and #small == 0 and popupW <= sw and popupH <= sh,
			string.format(
				"%s the welcome-back pop-up with an offer fits, with buttons of at least %d px (%.0fx%.0f; %s)",
				label,
				MIN_TAP,
				popupW,
				popupH,
				table.concat(small, ", ")
			)
		)
		if popup then
			popup:Destroy()
		end

		if W == 568 then
			checkLargeText(phone, label)
		end

		-- With enough cash to rebirth, the bar under the cash says how a phone
		-- player opens the window: by tapping.
		Runtime.Await(function()
			DataService.Get(phone).Cash = 10_000_000
			TycoonService.Refresh(phone)
		end, 5)
		Runtime.Advance(1)
		expect(
			hud.Top.RebirthProgress.Visible and findText(hud.Top, "REBIRTH READY! %(tap%)", nil) ~= nil,
			label .. " the rebirth bar says to tap, not click"
		)
		Runtime.RemovePlayer(phone)
		Runtime.Advance(2)
	end

	-- Touch screens a little bigger than a phone (a foldable phone opened
	-- flat, a small tablet): standard windows would fit there, but with
	-- buttons under 44 px, so they get the compact ones too.
	Runtime.SafeInsets = { Left = 0, Right = 0, Bottom = 0 }
	for _, device in { { 829, 690 }, { 900, 700 }, { 1000, 620 } } do
		local W, H = device[1], device[2]
		local label = string.format("touch %dx%d", W, H)
		setScreen(roblox.Vector2.new(W, H), Enum.DisplaySize.Medium)
		local player = Runtime.AddPlayer({ Name = "Fold" .. W, Client = true })
		Runtime.Advance(8)
		Runtime.Await(function()
			local data = DataService.Get(player)
			data.Rebirths = 1
			data.Cash = 2_250_000 -- (90% of the next rebirth: the rebirth bar shows)
			data.Goo = 50
			data.BoostSeconds = 3000
			TycoonService.Refresh(player)
		end, 5)
		Runtime.Advance(2)
		checkPhoneWindows(player, label, false)
		Runtime.RemovePlayer(player)
		Runtime.Advance(2)
	end
	noUnexpectedWarnings("phone_windows")
	report("phone_windows")
end)

-- Small interface fixes, on a computer.
scenario("ui_fixes", function()
	start({ Viewport = roblox.Vector2.new(1280, 720) })
	local game = Runtime.Game()
	local TycoonService = Runtime.Require(game.ServerScriptService.Server.Services.TycoonService)
	local DataService = Runtime.Require(game.ServerScriptService.Server.Services.DataService)
	-- A player who joins with enough cash to rebirth sees the "!" on the
	-- Rebirth button at once (here her save has loaded before her interface starts).
	Runtime.DataStores.Stores[SAVE_STORE] = Runtime.DataStores.Stores[SAVE_STORE] or {}
	Runtime.DataStores.Stores[SAVE_STORE]["Player_5001"] = { Data = { Cash = 400_000, Owned = { A_Dropper1 = true } } }
	local rita = Runtime.AddPlayer({ Name = "Rita", UserId = 5001 })
	Runtime.AdvanceUntil(function()
		return rita:GetAttribute("DataLoaded") == true
	end, 30)
	Runtime.Advance(2)
	local cashBefore = cash(rita)
	Runtime.StartClient(rita)
	Runtime.Advance(3)
	local rebirthButton = menuButton(rita, "Rebirth")
	expect(
		cashBefore >= rita:GetAttribute("RebirthPrice") and rebirthButton ~= nil and rebirthButton.Badge.Visible,
		string.format(
			"a player who joins with enough cash sees the rebirth badge (cash %d, price %d)",
			cashBefore,
			rita:GetAttribute("RebirthPrice")
		)
	)
	local hud = gui(rita).HUD
	expect(findText(hud.Top, "REBIRTH READY! %(click%)", nil) ~= nil, "on a computer the rebirth bar says to click")
	expect(not hud.Top.RebirthProgress.Visible, "(it is out of the way while she is new, even with enough cash)")
	-- The badge follows the price by itself: here only the price changes (on
	-- Roblox the new price can arrive after the new rebirth count).
	local realPrice = rita:GetAttribute("RebirthPrice")
	rita:SetAttribute("RebirthPrice", cashBefore * 10)
	Runtime.Advance(0.3)
	expect(not rebirthButton.Badge.Visible, "the badge goes when only the rebirth price rises past the cash")
	rita:SetAttribute("RebirthPrice", realPrice)
	Runtime.Advance(0.3)
	expect(rebirthButton.Badge.Visible, "and is back when only the price falls again")
	-- It goes with a rebirth too, when the price rises past her cash.
	Runtime.Await(function()
		DataService.Get(rita).Rebirths = 3
		TycoonService.Refresh(rita)
	end, 5)
	Runtime.Advance(1)
	expect(
		cash(rita) < rita:GetAttribute("RebirthPrice") and not rebirthButton.Badge.Visible,
		string.format(
			"the badge goes when the rebirth price rises past the cash (price %.0f)",
			rita:GetAttribute("RebirthPrice")
		)
	)

	-- The shop's cash packs keep their amounts when a 2x boost starts and when
	-- it ends (they are worked out without the boost).
	local daily = panel(rita, "Daily")
	Runtime.Advance(4)
	if daily.Visible then
		Runtime.Click(daily.Header.Close)
	end
	Runtime.Click(menuButton(rita, "Shop"))
	Runtime.Advance(0.5)
	local shop = panel(rita, "Shop")
	Runtime.Click(findText(shop, "Cash & Boosts", "TextButton"))
	Runtime.Advance(0.5)
	local function packs(): string
		local texts = {}
		for _, d in shop:GetDescendants() do
			if d:IsA("TextLabel") and string.find(d.Text, "^Get ") then
				table.insert(texts, d.Text)
			end
		end
		table.sort(texts)
		return table.concat(texts, " | ")
	end
	-- (With an income high enough that no pack is at its minimum.)
	Runtime.Await(function()
		DataService.Get(rita).Rebirths = 40
		TycoonService.Refresh(rita)
	end, 5)
	Runtime.Advance(1)
	local plain = packs()
	local income = rita:GetAttribute("Income")
	-- The client hears of the new income first and of the boost after it.
	local function boostArrives(seconds: number)
		Runtime.Await(function()
			DataService.Get(rita).BoostSeconds = seconds
		end, 5)
		rita:SetAttribute("Income", if seconds > 0 then income * 2 else income)
		Runtime.Advance(0.1)
		rita:SetAttribute("BoostSeconds", seconds)
		Runtime.Advance(0.4)
	end
	boostArrives(20)
	expect(
		string.find(plain, "Get $", 1, true) ~= nil
			and string.find(plain, "Get $1K now!", 1, true) == nil
			and packs() == plain,
		string.format("cash packs show the same amounts when a boost starts ('%s', were '%s')", packs(), plain)
	)
	boostArrives(0)
	expect(packs() == plain, string.format("and when it ends ('%s')", packs()))
	-- The boost timer's text is fitted to its pill: at its longest it has the
	-- size it was made with, and with Roblox's Text Size setting at its largest,
	-- where that would not fit, it is made smaller until it does.
	Runtime.Await(function()
		DataService.Get(rita).BoostSeconds = 2 * 3600 - 1
		TycoonService.Refresh(rita)
	end, 5)
	Runtime.Advance(1)
	local boostPill = hud.Top.Boost
	local boostLabel = boostPill:FindFirstChildWhichIsA("TextLabel", true)
	local textService = game:GetService("TextService")
	local function boostText(): (number, number)
		local w, _, k = Runtime.GuiSize(boostLabel)
		return textService:GetTextSize(
			boostLabel.Text,
			boostLabel.TextSize,
			boostLabel.Font,
			roblox.Vector2.new(10000, 100)
		).X,
			w / k
	end
	local made = boostLabel:GetAttribute("FitMaxTextSize")
	local needs, room = boostText()
	expect(
		boostPill.Visible
			and string.find(boostLabel.Text, "1h 59m", 1, true) ~= nil
			and boostLabel.TextSize == made
			and needs <= room,
		string.format(
			"the boost timer's text fits its pill at full size ('%s' at %d needs %d of %d)",
			boostLabel.Text,
			boostLabel.TextSize,
			needs,
			room
		)
	)
	Runtime.SetPreferredTextSize(4)
	Runtime.Advance(0.5)
	local largeSize = boostLabel.TextSize
	needs, room = boostText()
	local atFullSize = textService:GetTextSize(boostLabel.Text, made, boostLabel.Font, roblox.Vector2.new(10000, 100)).X
	expect(
		atFullSize > room and largeSize < made and needs <= room + 1,
		string.format(
			"with the largest Text Size it is made smaller to fit (%d at size %d, %d at size %d, of %d)",
			atFullSize,
			made,
			needs,
			largeSize,
			room
		)
	)
	Runtime.SetPreferredTextSize(1)
	Runtime.Advance(0.5)
	expect(boostLabel.TextSize == made, "and has its size back at the default setting")

	-- A toast that names a player is not translated.
	local bob = Runtime.AddPlayer({ Name = "Bob" })
	Runtime.Advance(3)
	Runtime.Touch(button(rita, "A_Dropper2").Pad, bob)
	Runtime.Advance(1)
	local wrongPlot = nil
	for _, entry in remotesTo(bob, "Notify") do
		if string.find(tostring(entry.Args[1]), "belongs to Rita", 1, true) then
			wrongPlot = entry
		end
	end
	expect(
		wrongPlot ~= nil and wrongPlot.Args[3] == false,
		"the toast that names a factory's owner is sent as not to be translated"
	)

	-- The invisible buttons that keep clicks on a window or a pop-up from
	-- reaching the HUD behind it are no stop for gamepad or keyboard
	-- navigation.
	Runtime.Await(function()
		TycoonService.Notify(rita, "Something to read.", "alert")
	end, 5)
	Runtime.Advance(0.6)
	local sinks, selectable = 0, {}
	for _, d in gui(rita):GetDescendants() do
		if d:IsA("TextButton") and d.Name == "Sink" then
			sinks += 1
			if d.Selectable then
				table.insert(selectable, d.Parent.Name)
			end
		end
	end
	local alert = gui(rita).Notifications:FindFirstChild("Popup")
	expect(
		sinks >= 8 and #selectable == 0 and alert ~= nil and alert:FindFirstChild("Sink") ~= nil,
		string.format(
			"no invisible click-catching button can be selected (%d of them; selectable: %s)",
			sinks,
			table.concat(selectable, ", ")
		)
	)
	noUnexpectedWarnings("ui_fixes")
	report("ui_fixes")
end)

-- A computer, where the menu sits bottom left (below Roblox's chat window):
-- toasts, announcements and every window keep off it, at 1280x720 and in a
-- smaller game window.
scenario("pc_layout", function()
	start({ TestIds = true, Viewport = roblox.Vector2.new(1280, 720) })
	Runtime.AdAvailability = "IsAvailable"
	local game = Runtime.Game()
	local TycoonService = Runtime.Require(game.ServerScriptService.Server.Services.TycoonService)
	local DataService = Runtime.Require(game.ServerScriptService.Server.Services.DataService)
	local function apart(a: { number }, b: { number }): boolean
		return a[3] <= b[1] or b[3] <= a[1] or a[4] <= b[2] or b[4] <= a[2]
	end
	local pat = Runtime.AddPlayer({ Name = "Pat", Client = true })
	Runtime.Advance(8)
	local daily = panel(pat, "Daily")
	if daily.Visible then
		Runtime.Click(daily.Header.Close)
	end
	-- Every menu button there can be: the video button, and the Lab's after a rebirth.
	Runtime.AdvanceUntil(function()
		local video = menuButton(pat, "Video")
		return video ~= nil and video.Visible
	end, 90)
	Runtime.Await(function()
		local data = DataService.Get(pat)
		data.Rebirths = 1
		data.Cash = 2_250_000 -- (90% of the next rebirth: the rebirth bar shows)
		data.Goo = 50
		data.BoostSeconds = 3000
		TycoonService.Refresh(pat)
	end, 5)
	Runtime.Advance(2)
	local hud = gui(pat).HUD
	local notices = gui(pat).Notifications
	for _, size in { { 1280, 720 }, { 1024, 600 } } do
		local W, H = size[1], size[2]
		local label = string.format("at %dx%d", W, H)
		setScreen(roblox.Vector2.new(W, H), Enum.DisplaySize.Medium)
		Runtime.Advance(8)
		local sw, sh = guiBox(hud)
		local mx, my, mw, mh = menuRect(pat, W, H)
		local menu = { mx, my - 58, mx + mw, my - 58 + mh }
		local shown = 0
		for _ in menuButtonRects(pat, W, H) do
			shown += 1
		end
		expect(
			shown == 9 and menu[1] >= 0 and menu[4] <= sh and menu[2] >= sh * 0.3 + 32,
			string.format(
				"%s the menu's %d buttons are bottom left, below the chat window (%.0f,%.0f-%.0f,%.0f of %.0fx%.0f)",
				label,
				shown,
				menu[1],
				menu[2],
				menu[3],
				menu[4],
				sw,
				sh
			)
		)
		-- The top HUD (with the boost timer, the rebirth bar and the goals strip under it) ends above the menu.
		local strip = hud.Goals
		local _, stripHeight = guiBox(strip)
		local stripBottom = strip.Position.Y.Offset + stripHeight
		expect(
			strip.Visible and hud.Top.Boost.Visible and hud.Top.RebirthProgress.Visible and stripBottom <= menu[2],
			string.format(
				"%s the top HUD and the goals strip end above the menu (%.0f, menu from %.0f)",
				label,
				stripBottom,
				menu[2]
			)
		)
		-- Toasts and announcements.
		Runtime.Await(function()
			for _, text in
				{ "Someone bought 2x Cash!", "Someone just reached Rebirth 5!", "Someone bought Auto Collect!" }
			do
				TycoonService.Announce(text)
			end
			for i = 1, 4 do
				TycoonService.Notify(pat, "Toast " .. i, "info")
			end
		end, 5)
		Runtime.Advance(0.5)
		local toasts, count = toastRect(pat)
		expect(
			count >= 3
				and apart(toasts, menu)
				and toasts[1] >= 0
				and toasts[3] <= sw
				and toasts[2] >= stripBottom
				and toasts[4] <= sh,
			string.format(
				"%s a stack of %d toasts is on screen, off the menu and the top HUD (%.0f,%.0f-%.0f,%.0f)",
				label,
				count,
				toasts[1],
				toasts[2],
				toasts[3],
				toasts[4]
			)
		)
		local list = notices.Announcements
		local s = list.AutoScale.Scale
		local announced = 0
		for _, child in list:GetChildren() do
			if child:IsA("Frame") then
				announced += 1
			end
		end
		local aw, ah = list.Size.X.Offset * s, (announced * 50 - 6) * s
		local ax = list.Position.X.Scale * sw + list.Position.X.Offset - list.AnchorPoint.X * aw
		local announcements = { ax, list.Position.Y.Offset, ax + aw, list.Position.Y.Offset + ah }
		expect(
			announced == 3
				and list.Visible
				and apart(announcements, menu)
				and apart(announcements, toasts)
				and announcements[2] >= stripBottom,
			string.format(
				"%s %d announcements are under the top HUD, off the menu and the toasts (%.0f-%.0f)",
				label,
				announced,
				announcements[2],
				announcements[4]
			)
		)
		-- Every window opens on screen and beside the menu, so its buttons stay in reach.
		for _, key in { "Shop", "Rebirth", "Daily", "Gifts", "Codes", "Settings", "Lab", "Video", "Orders" } do
			local window
			if key == "Orders" then
				window = panel(pat, "Factory Orders")
				for _ = 1, 4 do
					if window.Visible then
						break
					end
					Runtime.Click(strip)
					Runtime.Advance(1)
				end
			else
				window = panel(pat, if key == "Video" then "Free Cash" elseif key == "Lab" then "Slime Lab" else key)
				Runtime.Click(menuButton(pat, key))
			end
			Runtime.Advance(0.5)
			local rect = windowRect(window)
			expect(
				window.Visible
					and apart(rect, menu)
					and rect[1] >= 0
					and rect[3] <= sw
					and rect[2] >= 0
					and rect[4] <= sh,
				string.format(
					"%s the %s window is on screen and off the menu (%.0f,%.0f-%.0f,%.0f; menu ends %.0f)",
					label,
					key,
					rect[1],
					rect[2],
					rect[3],
					rect[4],
					menu[3]
				)
			)
			Runtime.Click(window.Header.Close)
		end
		Runtime.Advance(0.3)
		if W == 1280 then
			checkLargeText(pat, label)
		end
	end
	noUnexpectedWarnings("pc_layout")
	report("pc_layout")
end)

-- A phone whose screen size Roblox reports late: the interface waits for it,
-- and windows built without it are resized when it comes.
scenario("late_screen", function()
	start({
		TestIds = true,
		Viewport = roblox.Vector2.new(780, 360),
		Touch = true,
		DisplaySize = Enum.DisplaySize.Small,
	})
	local game = Runtime.Game()
	local TycoonService = Runtime.Require(game.ServerScriptService.Server.Services.TycoonService)
	local DataService = Runtime.Require(game.ServerScriptService.Server.Services.DataService)
	-- { seconds without a screen size, what that tests }
	for _, case in { { 1, "a second" }, { 25, "25 seconds" } } do
		local wait, label = case[1], "a screen size " .. case[2] .. " late"
		game.Workspace.CurrentCamera.ViewportSize = roblox.Vector2.new(1, 1)
		local player = Runtime.AddPlayer({ Name = "Late" .. wait, Client = true })
		Runtime.Advance(wait)
		local hud = gui(player):FindFirstChild("HUD")
		local built = hud ~= nil and panel(player, "Shop") ~= nil
		-- (After 10 seconds the interface is built with what is known.)
		expect(
			built == (wait > 10),
			string.format("%s: the windows are %s yet", label, if wait > 10 then "built" else "not built")
		)
		game.Workspace.CurrentCamera.ViewportSize = roblox.Vector2.new(780, 360)
		Runtime.Advance(8)
		Runtime.Await(function()
			local data = DataService.Get(player)
			data.Rebirths = 1
			data.Cash = 2_250_000 -- (90% of the next rebirth: the rebirth bar shows)
			data.Goo = 50
			data.BoostSeconds = 3000
			TycoonService.Refresh(player)
		end, 5)
		Runtime.Advance(2)
		local shop = panel(player, "Shop")
		expect(
			shop ~= nil and shop.Size.X.Offset > 500 and shop.Size.Y.Offset > 300,
			string.format("%s: the Shop window has a real size (%s)", label, tostring(shop and shop.Size))
		)
		checkPhoneWindows(player, label, false)
		Runtime.RemovePlayer(player)
		Runtime.Advance(2)
	end
	noUnexpectedWarnings("late_screen")
	report("late_screen")
end)

-- The smallest phone (568x320, an iPhone SE 1st generation): the same tour.
scenario("ui_small", function()
	start({ Viewport = roblox.Vector2.new(568, 320), Touch = true, DisplaySize = Enum.DisplaySize.Small })
	snapshotTour("small")
	report("ui_small")
end)

scenario("screens_pc", function()
	start({ Viewport = roblox.Vector2.new(1280, 720) })
	snapshotTour("pc")
	report("screens_pc")
end)

scenario("screens_phone", function()
	start({ Viewport = roblox.Vector2.new(780, 360), Touch = true })
	snapshotTour("phone")
	report("screens_phone")
end)

-- The Slime Lab and the rebirth window, for a player a few rebirths in.
local function labTour(prefix: string)
	local game = Runtime.Game()
	local services = game.ServerScriptService.Server.Services
	local DataService = Runtime.Require(services.DataService)
	local TycoonService = Runtime.Require(services.TycoonService)
	local Logic = Runtime.Require(game.ReplicatedStorage.Shared.Logic)
	local alice = Runtime.AddPlayer({ Name = "Alice", Client = true })
	Runtime.Advance(8)
	touchButton(alice, "A_Dropper1")
	local data = DataService.Get(alice)
	-- (Not further: the stand-in keeps whole-number attributes in 32 bits,
	-- which Roblox doesn't, and later rebirths cost more than $2.1B.)
	data.Rebirths = 4
	data.Goo = 187
	data.Upgrades = { CashBoost = 11, DropperSpeed = 1, GooBoost = 2, HeadStart = 5, KeepDecor = 3 }
	data.Cash = Logic.RebirthPrice(4) * 1.7
	Runtime.Await(function()
		TycoonService.Refresh(alice)
	end, 5)
	Runtime.Advance(1)
	Runtime.Click(menuButton(alice, "Lab"))
	Runtime.Advance(0.6)
	dumpGui(alice, prefix .. "_lab")
	Runtime.Click(menuButton(alice, "Rebirth"))
	Runtime.Advance(0.6)
	dumpGui(alice, prefix .. "_lab_rebirth")
	Runtime.Click(menuButton(alice, "Rebirth"))
	Runtime.Advance(4)
	dumpGui(alice, prefix .. "_lab_hud")
end

scenario("screens_lab_pc", function()
	start({ Viewport = roblox.Vector2.new(1280, 720) })
	labTour("pc")
	report("screens_lab_pc")
end)

scenario("screens_lab_phone", function()
	start({ Viewport = roblox.Vector2.new(780, 360), Touch = true })
	labTour("phone")
	report("screens_lab_phone")
end)

-- A narrow phone (640x360), where the menu has rows of three.
scenario("screens_narrow", function()
	-- The smallest phone (iPhone SE 1st generation) with the video ad button
	-- shown, two announcements and a few toasts.
	start({
		TestIds = true,
		Viewport = roblox.Vector2.new(568, 320),
		Touch = true,
		DisplaySize = Enum.DisplaySize.Small,
	})
	Runtime.AdAvailability = "IsAvailable"
	local alice = Runtime.AddPlayer({ Name = "Alice", Client = true })
	Runtime.Advance(8)
	touchButton(alice, "A_Dropper1")
	Runtime.Advance(6.5)
	local daily = panel(alice, "Daily")
	if daily and daily.Visible then
		Runtime.Click(daily:FindFirstChild("Close", true))
	end
	Runtime.AdvanceUntil(function()
		local video = menuButton(alice, "Video")
		return video ~= nil and video.Visible
	end, 90)
	local TycoonService = Runtime.Require(Runtime.Game().ServerScriptService.Server.Services.TycoonService)
	Runtime.Await(function()
		TycoonService.Announce("🧪 Sam just reached Rebirth 5!")
		TycoonService.Announce("💰 Kim bought 2x Cash!")
		TycoonService.Notify(alice, "Free gift ready!", "reward")
		TycoonService.Notify(alice, "Your daily reward is waiting.", "info")
		TycoonService.Notify(alice, "Not enough cash yet!", "error")
	end, 5)
	Runtime.Advance(1)
	dumpGui(alice, "narrow_hud")
	report("screens_narrow")
end)

-- The video ad button and window (they need product Ids and an ad to show).
local function adsTour(prefix: string)
	Runtime.AdAvailability = "IsAvailable"
	local alice = Runtime.AddPlayer({ Name = "Alice", Client = true })
	Runtime.Advance(8)
	touchButton(alice, "A_Dropper1")
	Runtime.Advance(6.5)
	local daily = panel(alice, "Daily")
	if daily and daily.Visible then
		Runtime.Click(daily:FindFirstChild("Close", true))
	end
	Runtime.Advance(45)
	dumpGui(alice, prefix .. "_ads_hud")
	Runtime.Click(menuButton(alice, "Video"))
	Runtime.Advance(0.6)
	dumpGui(alice, prefix .. "_ads")
end

scenario("screens_ads_pc", function()
	start({ Viewport = roblox.Vector2.new(1280, 720), TestIds = true })
	adsTour("pc")
	report("screens_ads_pc")
end)

scenario("screens_ads_phone", function()
	start({ Viewport = roblox.Vector2.new(780, 360), Touch = true, TestIds = true })
	adsTour("phone")
	report("screens_ads_phone")
end)

---------------------------------------------------------------------------

local wanted = process.args[1]
if wanted and wanted ~= "-v" then
	local fn = scenarios[wanted]
	assert(fn, "unknown scenario " .. wanted)
	print("Scenario: " .. wanted)
	fn()
	print(string.format("  %d checks, %d failed", checks, #failures))
	process.exit(if #failures == 0 then 0 else 1)
else
	local failed = {}
	for _, name in order do
		if EXTRA[name] then
			continue
		end
		local result = process.exec("lune", { "run", "tests/playtest.luau", name })
		stdio.write(result.stdout)
		if result.stderr ~= "" then
			stdio.write(result.stderr)
		end
		if not result.ok then
			table.insert(failed, name)
		end
	end
	if #failed > 0 then
		print("Playtest scenarios failed: " .. table.concat(failed, ", "))
		process.exit(1)
	end
	print("All playtest scenarios passed.")
end
