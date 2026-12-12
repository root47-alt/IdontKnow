--!strict
-- Rebirth, Slime Lab, Daily Reward, Free Gifts, Free Cash (video ads), Codes and Settings windows.

local AdService = game:GetService("AdService")
local GroupService = game:GetService("GroupService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SocialService = game:GetService("SocialService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Format = require(Shared:WaitForChild("Format"))
local Logic = require(Shared:WaitForChild("Logic"))
local Net = require(Shared:WaitForChild("Net"))

local UI = script.Parent.Parent:WaitForChild("UI")
local Components = require(UI:WaitForChild("Components"))
local Theme = require(UI:WaitForChild("Theme"))
local Hud = require(script.Parent:WaitForChild("Hud"))
local Notify = require(script.Parent:WaitForChild("Notify"))

local player = Players.LocalPlayer

local Menus = {}

local function num(name: string): number
	local v = player:GetAttribute(name)
	return if type(v) == "number" then v else 0
end

-- Asks the server something. Never throws, so a button can't get stuck "busy".
local function ask(remote: string, ...: any): (boolean, string)
	local args = table.pack(...)
	local called, ok, message = pcall(function()
		return Net.Function(remote):InvokeServer(table.unpack(args, 1, args.n))
	end)
	if not called then
		return false, "Couldn't reach the server. Try again!"
	end
	return ok == true, tostring(message)
end

-- Sets a text that shows an amount of Goo or a level: like cash amounts, it
-- is kept out of Roblox's automatic translation (every new value would be
-- another string to translate).
local function setAmountText(object: TextLabel | TextButton, text: string)
	Components.SetText(object, text)
	object.AutoLocalize = false
end

-- How long after a new player's first build the daily window opens: long
-- enough to see the dropper appear.
local FIRST_BUILD_DELAY = 1.2

local UNLOCKS = {
	[1] = "Unlocks the Third Conveyor (Lava & Golden droppers)!",
	[2] = "Unlocks the Golden Slime Statue!",
	[3] = "Unlocks the Slime Rocket ($60K/s)!",
}

---------------------------------------------------------------------------
-- Rebirth
---------------------------------------------------------------------------

local function buildRebirth(screen: ScreenGui)
	-- On a compact screen the same rows sit closer together, in a wider window,
	-- above a finger-sized button.
	local small = Components.IsCompact()
	local size = Components.WindowSize(Vector2.new(620, 476), Vector2.new(760, 410))
	local panel = Components.Panel(screen, "♻️ Rebirth", Theme.Colors.Purple, size)
	local c = panel.Content
	-- Rows: title, multiplier, unlock, progress bar, Goo, what is kept.
	-- (Compact: they end at 222, above the button on a phone 320 pixels high,
	-- where the window's content is 304 high and the button 76.)
	local rowY = if small then { 0, 36, 66, 108, 144, 174 } else { 0, 44, 82, 142, 188, 226 }
	local rowHeight = if small then { 36, 28, 40, 32, 28, 48 } else { 44, 36, 54, 40, 34, 66 }

	local title = Components.Label({
		Parent = c,
		Text = "",
		Size = UDim2.new(1, 0, 0, rowHeight[1]),
		TextSize = 36,
		Color = Theme.Colors.PurpleDark,
		Fit = true,
	})
	local mult = Components.Label({
		Parent = c,
		Text = "",
		Size = UDim2.new(1, 0, 0, rowHeight[2]),
		Position = UDim2.fromOffset(0, rowY[2]),
		TextSize = 28,
		Color = Theme.Colors.GreenDark,
		Fit = true,
	})
	local unlock = Components.Label({
		Parent = c,
		Text = "",
		Size = UDim2.new(1, -20, 0, rowHeight[3]),
		Position = UDim2.fromOffset(10, rowY[3]),
		TextSize = 23,
		Color = Theme.Colors.PinkDark,
		Wrapped = true,
		Fit = true,
	})
	local barBack = Instance.new("Frame")
	barBack.Position = UDim2.fromOffset(20, rowY[4])
	barBack.Size = UDim2.new(1, -40, 0, rowHeight[4])
	barBack.BackgroundColor3 = Color3.fromRGB(210, 204, 240)
	Components.Corner(barBack, 20)
	Components.Stroke(barBack, 3)
	barBack.Parent = c
	local fill = Instance.new("Frame")
	fill.Size = UDim2.fromScale(0, 1)
	fill.BackgroundColor3 = Theme.Colors.Purple
	Components.Corner(fill, 20)
	fill.Parent = barBack
	local barText =
		Components.Label({ Parent = barBack, Text = "", Size = UDim2.fromScale(1, 1), TextSize = 24, ZIndex = 2 })
	-- What the rebirth gives for the Slime Lab (more with cash to spare).
	local gooLine = Components.Label({
		Parent = c,
		Name = "Goo",
		Text = "",
		Size = UDim2.new(1, -20, 0, rowHeight[5]),
		Position = UDim2.fromOffset(10, rowY[5]),
		TextSize = 25,
		Color = Theme.Colors.TealDark,
		Fit = true,
	})
	Components.Label({
		Parent = c,
		Text = "Rebirthing resets your cash and machines. Spare cash turns into extra Goo.\nYou keep your Goo, Lab upgrades, rebirths, passes, codes and daily streak.",
		Size = UDim2.new(1, -20, 0, rowHeight[6]),
		Position = UDim2.fromOffset(10, rowY[6]),
		TextSize = 19,
		Color = Theme.Colors.GrayDark,
		Wrapped = true,
		Fit = true,
	})
	local busy = false
	local button: TextButton
	button = Components.Button({
		Parent = c,
		Text = "REBIRTH!",
		Size = UDim2.fromOffset(if small then 360 else 300, Components.ButtonHeight(70)),
		Position = UDim2.new(0.5, 0, 1, if small then -2 else -6),
		AnchorPoint = Vector2.new(0.5, 1),
		Color = Theme.Colors.Green,
		TextSize = 36,
		OnClick = function()
			if busy then
				return
			end
			busy = true
			local ok, message = ask("RequestRebirth")
			busy = false
			if ok then
				panel.Close()
				Notify.Toast(message, "reward")
			else
				Notify.Toast(message, "error")
			end
		end,
	})

	local function refresh()
		local rebirths = num("Rebirths")
		local price = num("RebirthPrice")
		local cash = num("Cash")
		local nextMult = num("NextRebirthMultiplier")
		local current = 1 + 0.5 * rebirths
		Components.SetText(title, string.format("Rebirth %d  ➡  %d", rebirths, rebirths + 1))
		Components.SetText(
			mult,
			string.format("%s cash  ➡  %s cash", Format.Multiplier(current), Format.Multiplier(nextMult))
		)
		-- (Past the rebirths that open something, machines cost more after
		-- each rebirth: say so before the player rebirths.)
		Components.SetText(unlock, UNLOCKS[rebirths + 1] or "A bigger multiplier! Machines cost more too.")
		local progress = if price > 0 then math.clamp(cash / price, 0, 1) else 0
		fill.Size = UDim2.fromScale(progress, 1)
		Components.SetText(barText, Format.Money(cash) .. " / " .. Format.Money(price))
		setAmountText(gooLine, "You will get 🧪 " .. Format.Number(num("RebirthGoo")) .. " Goo for the Slime Lab!")
		if progress >= 1 then
			Components.Recolor(button, Theme.Colors.Green)
			Components.SetText(button, "REBIRTH!")
		else
			Components.Recolor(button, Theme.Colors.Gray)
			Components.SetText(button, "Need " .. Format.Money(price - cash))
		end
		Hud.SetBadge("Rebirth", progress >= 1)
	end
	panel.OnOpen(refresh)
	-- The "!" on the menu button: also right at the start (a player who joins
	-- with enough cash) and when the price arrives or changes, not only when
	-- the cash changes.
	local function update()
		if panel.IsOpen() then
			refresh()
		else
			local price = num("RebirthPrice")
			Hud.SetBadge("Rebirth", price > 0 and num("Cash") >= price)
		end
	end
	player:GetAttributeChangedSignal("Cash"):Connect(update)
	player:GetAttributeChangedSignal("RebirthPrice"):Connect(update)
	player:GetAttributeChangedSignal("Rebirths"):Connect(refresh)
	player:GetAttributeChangedSignal("RebirthGoo"):Connect(function()
		if panel.IsOpen() then
			refresh()
		end
	end)

	Hud.AddMenuButton("Rebirth", "♻️", "Rebirth", Theme.Colors.Purple, 2, function()
		Components.Toggle(panel)
	end)
	update()
	local rebirthButton = Hud.RebirthButton
	if rebirthButton then
		rebirthButton.Activated:Connect(function()
			Components.Toggle(panel)
		end)
	end
end

---------------------------------------------------------------------------
-- Slime Lab: permanent upgrades bought with Goo (Config.Lab)
---------------------------------------------------------------------------

-- 0.06 -> "+6%". Big numbers get short forms ("+1.2K%"), as everywhere.
local function percent(x: number): string
	return "+" .. Format.Number(math.floor(x * 100 + 0.5)) .. "%"
end

-- 0.0291 -> "2.9", 0.03 -> "3": the Lab's income gains are a few percent, so
-- they are shown with a decimal.
local function trimPercent(x: number): string
	local text = string.format("%.1f", math.floor(x * 1000 + 0.5) / 10)
	return (string.gsub(text, "%.0$", ""))
end

-- The rows that make life easier and don't change the income.
local COMFORT_UPGRADES = { HeadStart = true, KeepDecor = true }

-- What an upgrade does at `level`, in a few words.
local function describeUpgrade(key: string, level: number): string
	local effect = Logic.UpgradeEffect(key, level)
	if key == "CashBoost" then
		return percent(effect - 1) .. " cash"
	elseif key == "DropperSpeed" then
		return percent(effect - 1) .. " drop speed"
	elseif key == "GooBoost" then
		return percent(effect - 1) .. " Goo"
	elseif key == "HeadStart" then
		-- (A share of the price of the rebirth the player is working on.)
		return "Rebirths start with " .. Format.Money(math.floor(num("RebirthPrice") * effect))
	end
	return "Rebirths keep " .. tostring(effect) .. " decorations"
end

local function buildLab(screen: ScreenGui)
	local upgrades = Config.Lab.Upgrades
	local keys = {}
	for key in upgrades do
		table.insert(keys, key)
	end
	table.sort(keys, function(a: string, b: string)
		return upgrades[a].Order < upgrades[b].Order
	end)

	-- On a compact screen (a phone) the rows are taller, for a finger-sized
	-- button, in a wider window whose list scrolls.
	local small = Components.IsCompact()
	local buyHeight = Components.ButtonHeight(56)
	local ROW, GAP, TOP = buyHeight + 12, 6, 44
	local height = TOP + #keys * (ROW + GAP) - GAP
	local size = Components.WindowSize(
		Vector2.new(720, height + 100),
		Vector2.new(900, height + Components.PanelChrome().Y + 2 * Components.ScrollerInset)
	)
	local panel = Components.Panel(screen, "🧪 Slime Lab", Theme.Colors.Teal, size)
	local c = panel.Content
	local list: GuiObject = c
	local listTop = TOP
	local rowWidth = UDim.new(1, 0)
	if small then
		list = Components.Scroller(c, "List")
		list.Position = UDim2.fromOffset(0, TOP)
		list.Size = UDim2.new(1, 0, 1, -TOP)
		listTop = 0
		rowWidth = UDim.new(1, -14) -- beside the scroll bar
	end

	local gooLabel = Components.Label({
		Parent = c,
		Name = "Goo",
		Text = "",
		Size = UDim2.new(0.4, 0, 0, 38),
		TextSize = 28,
		Color = Theme.Colors.TealDark,
		XAlign = Enum.TextXAlignment.Left,
		Fit = true,
	})
	Components.Label({
		Parent = c,
		Text = "Rebirth to get Goo. Upgrades last forever!",
		Size = UDim2.new(0.6, 0, 0, 38),
		Position = UDim2.fromScale(0.4, 0),
		TextSize = 20,
		Color = Theme.Colors.GrayDark,
		XAlign = Enum.TextXAlignment.Right,
		Fit = true,
	})

	local busy = false
	local levels: { [string]: TextLabel } = {}
	local tags: { [string]: TextLabel } = {}
	local effects: { [string]: TextLabel } = {}
	local buttons: { [string]: TextButton } = {}
	for index, key in keys do
		local info = upgrades[key]
		local row = Instance.new("Frame")
		row.Name = key
		row.Position = UDim2.fromOffset(0, listTop + (index - 1) * (ROW + GAP))
		row.Size = UDim2.new(rowWidth.Scale, rowWidth.Offset, 0, ROW)
		row.BackgroundColor3 = Theme.Colors.PanelAlt
		Components.Corner(row, 14)
		Components.Stroke(row, 3)
		row.Parent = list
		Components.Label({
			Parent = row,
			Text = info.Icon,
			Size = UDim2.fromOffset(60, ROW),
			Position = UDim2.fromOffset(4, 0),
			TextSize = 38,
		})
		Components.Label({
			Parent = row,
			Text = info.Name,
			Size = UDim2.new(1, -500, 0, 32),
			Position = UDim2.fromOffset(68, 5),
			TextSize = 24,
			Color = Theme.Colors.TextDark,
			XAlign = Enum.TextXAlignment.Left,
			Fit = true,
		})
		-- "Best value" on the row that adds most income for its Goo, and
		-- "Comfort" on the rows that add none, so nobody has to do sums.
		tags[key] = Components.Label({
			Parent = row,
			Name = "Tag",
			Text = if COMFORT_UPGRADES[key] then "Comfort" else "",
			Size = UDim2.fromOffset(126, 32),
			Position = UDim2.new(1, -428, 0, 5),
			TextSize = 19,
			Color = Theme.Colors.GrayDark,
			XAlign = Enum.TextXAlignment.Left,
			Fit = true,
		})
		levels[key] = Components.Label({
			Parent = row,
			Name = "Level",
			Text = "",
			Size = UDim2.fromOffset(110, 32),
			Position = UDim2.new(1, -298, 0, 5),
			TextSize = 20,
			Color = Theme.Colors.PurpleDark,
			XAlign = Enum.TextXAlignment.Right,
			Fit = true,
		})
		effects[key] = Components.Label({
			Parent = row,
			Name = "Effect",
			Text = "",
			Size = UDim2.new(1, -260, 0, 28),
			Position = UDim2.fromOffset(68, 37),
			TextSize = 19,
			Color = Theme.Colors.GrayDark,
			XAlign = Enum.TextXAlignment.Left,
			Fit = true,
		})
		buttons[key] = Components.Button({
			Parent = row,
			Name = "Buy",
			Text = "",
			Size = UDim2.fromOffset(170, buyHeight),
			Position = UDim2.new(1, -8, 0.5, 0),
			AnchorPoint = Vector2.new(1, 0.5),
			Color = Theme.Colors.Gray,
			TextSize = 26,
			OnClick = function()
				if busy then
					return
				end
				busy = true
				local ok, message = ask("BuyUpgrade", key)
				busy = false
				Notify.Toast(message, if ok then "reward" else "error")
			end,
		})
	end

	local function refresh()
		local goo = num("Goo")
		local affordable = false
		setAmountText(gooLabel, "🧪 " .. Format.Number(goo) .. " Goo")
		local owned: { [string]: number } = {}
		for _, key in keys do
			owned[key] = num("Upgrade_" .. key)
		end
		local rebirths = num("Rebirths")
		local bestValue = Logic.BestValueUpgrade(rebirths, owned)
		for _, key in keys do
			local info = upgrades[key]
			local level = owned[key]
			if not COMFORT_UPGRADES[key] then
				local isBest = key == bestValue
				Components.SetText(tags[key], if isBest then "⭐ Best value" else "")
				tags[key].TextColor3 = Theme.Colors.GreenDark
				tags[key]:SetAttribute("Best", isBest)
			end
			local button = buttons[key]
			local top = info.MaxLevel > 0 and level >= info.MaxLevel
			local levelText = "Level " .. tostring(level)
			if info.MaxLevel > 0 then
				levelText ..= " / " .. tostring(info.MaxLevel)
			end
			setAmountText(levels[key], levelText)
			if top then
				setAmountText(effects[key], describeUpgrade(key, level))
				Components.SetText(button, "MAX")
				Components.Recolor(button, Theme.Colors.Gray)
			else
				local nextText = describeUpgrade(key, level + 1)
				local now = if level > 0 then describeUpgrade(key, level) .. "  ➡  " else "Next: "
				-- What the next level does to the whole factory's income, so
				-- the rows can be compared.
				local gain = Logic.UpgradeIncomeGain(rebirths, owned, key)
				if gain > 0 then
					nextText ..= string.format("  (about +%s%% income)", trimPercent(gain))
				end
				setAmountText(effects[key], now .. nextText)
				local cost = Logic.UpgradeCost(key, level)
				setAmountText(button, "🧪 " .. Format.Number(cost))
				Components.Recolor(button, if goo >= cost then Theme.Colors.Green else Theme.Colors.Gray)
				affordable = affordable or goo >= cost
			end
		end
		-- The Lab opens with the first rebirth, which gives the first Goo.
		Hud.ShowMenuButton("Lab", num("Rebirths") >= 1 or goo > 0)
		Hud.SetBadge("Lab", affordable)
	end

	Hud.AddMenuButton("Lab", "🧪", "Lab", Theme.Colors.Teal, 9, function()
		Components.Toggle(panel)
	end)
	panel.OnOpen(refresh)
	for _, name in { "Goo", "Rebirths", "RebirthPrice" } do
		player:GetAttributeChangedSignal(name):Connect(refresh)
	end
	for _, key in keys do
		player:GetAttributeChangedSignal("Upgrade_" .. key):Connect(refresh)
	end
	refresh()
end

---------------------------------------------------------------------------
-- Daily rewards
---------------------------------------------------------------------------

-- The cash a daily reward or free gift is worth right now. The server works
-- it out (it depends on the player's best factory and next rebirth) and
-- lists the amounts in an attribute: "150,300,...".
local function rewardCash(attribute: string, index: number): number?
	local list = player:GetAttribute(attribute)
	if type(list) ~= "string" then
		return nil
	end
	return tonumber(string.split(list, ",")[index])
end

-- A reward tile shows its cash and its words ("+2x boost") in two labels:
-- a label with an amount in it is kept out of Roblox's automatic
-- translation, and the words should still be translated.
local function describeDaily(index: number): string
	local cash = rewardCash("DailyCash", index)
	return if cash then Format.Money(cash) else "Cash"
end

local function buildDaily(screen: ScreenGui)
	local size = Components.WindowSize(Vector2.new(820, 400), Vector2.new(820, 388))
	local panel = Components.Panel(screen, "📅 Daily Reward", Theme.Colors.Green, size)
	local c = panel.Content

	local row = Instance.new("Frame")
	row.BackgroundTransparency = 1
	row.Size = UDim2.new(1, 0, 0, 170)
	row.Parent = c
	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Horizontal
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.Padding = UDim.new(0, 8)
	layout.Parent = row

	local tiles: { Frame } = {}
	local amounts: { TextLabel } = {}
	for day = 1, #Config.Daily.Rewards do
		local tile = Instance.new("Frame")
		tile.Name = "Day" .. tostring(day)
		tile.LayoutOrder = day
		tile.Size = UDim2.fromOffset(104, 160)
		tile.BackgroundColor3 = Theme.Colors.PanelAlt
		Components.Corner(tile, 14)
		Components.Stroke(tile, 3)
		tile.Parent = row
		Components.Label({
			Parent = tile,
			Text = "Day " .. tostring(day),
			Size = UDim2.new(1, 0, 0, 34),
			Position = UDim2.fromOffset(0, 6),
			TextSize = 24,
			Color = Theme.Colors.TextDark,
		})
		Components.Label({
			Parent = tile,
			Text = if day == #Config.Daily.Rewards then "🏆" else "💰",
			Size = UDim2.new(1, 0, 0, 50),
			Position = UDim2.fromOffset(0, 38),
			TextSize = 40,
		})
		local boost = Config.Daily.Rewards[day].BoostSeconds ~= nil
		amounts[day] = Components.Label({
			Parent = tile,
			Name = "Amount",
			Text = describeDaily(day),
			Size = UDim2.new(1, -6, 0, if boost then 34 else 68),
			Position = UDim2.fromOffset(3, 88),
			TextSize = 20,
			Color = Theme.Colors.GrayDark,
			Wrapped = true,
			Fit = true,
		})
		if boost then
			Components.Label({
				Parent = tile,
				Name = "Extra",
				Text = "+2x boost",
				Size = UDim2.new(1, -6, 0, 34),
				Position = UDim2.fromOffset(3, 122),
				TextSize = 20,
				Color = Theme.Colors.GrayDark,
				Wrapped = true,
				Fit = true,
			})
		end
		tiles[day] = tile
	end
	-- The amounts grow with the factory, so they are kept up to date.
	player:GetAttributeChangedSignal("DailyCash"):Connect(function()
		for day, label in amounts do
			Components.SetText(label, describeDaily(day))
		end
	end)

	local status = Components.Label({
		Parent = c,
		Text = "",
		Size = UDim2.new(1, 0, 0, 36),
		Position = UDim2.fromOffset(0, if Components.IsCompact() then 163 else 176),
		TextSize = 26,
		Color = Theme.Colors.TextDark,
		Fit = true,
	})
	local busy = false
	local claim: TextButton
	claim = Components.Button({
		Parent = c,
		Text = "CLAIM!",
		Size = UDim2.fromOffset(if Components.IsCompact() then 360 else 300, Components.ButtonHeight(64)),
		Position = UDim2.new(0.5, 0, 1, if Components.IsCompact() then -2 else -6),
		AnchorPoint = Vector2.new(0.5, 1),
		Color = Theme.Colors.Green,
		TextSize = 36,
		OnClick = function()
			if busy then
				return
			end
			busy = true
			local ok, message = ask("ClaimDaily")
			busy = false
			Notify.Toast(message, if ok then "reward" else "error")
		end,
	})

	local waitStarted = os.clock()
	local function refresh()
		local waitSeconds = num("DailyWait")
		local remaining = math.max(0, waitSeconds - (os.clock() - waitStarted))
		-- The server re-checks every few seconds; don't sit on "0s" meanwhile.
		local ready = player:GetAttribute("DailyReady") == true or (waitSeconds > 0 and remaining <= 0)
		local day = num("DailyDay")
		for d, tile in tiles do
			local stroke = tile:FindFirstChildOfClass("UIStroke")
			if stroke then
				stroke.Color = if d == day then Theme.Colors.Gold else Theme.Colors.Outline
				stroke.Thickness = if d == day then 5 else 3
			end
			tile.BackgroundColor3 = if d < day then Color3.fromRGB(200, 240, 200) else Theme.Colors.PanelAlt
		end
		if ready then
			Components.SetText(status, "Your Day " .. tostring(day) .. " reward is ready!")
			Components.Recolor(claim, Theme.Colors.Green)
			Components.SetText(claim, "CLAIM!")
		else
			Components.SetText(status, "Next reward in " .. Format.Time(remaining))
			Components.Recolor(claim, Theme.Colors.Gray)
			Components.SetText(claim, "Come back later")
		end
		Hud.SetBadge("Daily", ready)
	end
	player:GetAttributeChangedSignal("DailyWait"):Connect(function()
		waitStarted = os.clock()
		refresh()
	end)
	player:GetAttributeChangedSignal("DailyReady"):Connect(refresh)
	player:GetAttributeChangedSignal("DailyDay"):Connect(refresh)
	panel.OnOpen(refresh)
	task.spawn(function()
		while true do
			task.wait(1)
			refresh() -- also keeps the menu badge right while the window is closed
		end
	end)

	-- The window opens by itself when a reward becomes ready: as the save
	-- loads, or later in the session. Never over another window: then the "!"
	-- on the menu button is enough. Nor under a pop-up: then it opens when
	-- that is closed.
	local autoOpened = false -- open now because it opened by itself
	local owedAfterPopup = false -- a pop-up kept it from opening, or took its place
	local function openIfFree()
		if player:GetAttribute("DailyReady") ~= true or Components.AnyOpen() then
			return
		end
		if Notify.PopupShowing() then
			owedAfterPopup = true
			return
		end
		panel.Open()
		autoOpened = true
	end
	Hud.AddMenuButton("Daily", "📅", "Daily", Theme.Colors.Green, 3, function()
		autoOpened = false -- (the player's own doing from here on)
		Components.Toggle(panel)
	end)
	refresh()
	-- (Closed by the player, or replaced by another window: no longer "opened
	-- by itself".)
	Components.PanelChanged:Connect(function()
		if not panel.IsOpen() then
			autoOpened = false
		end
	end)
	-- "Welcome back!" takes the place of a daily reward that opened by
	-- itself, never of a window the player opened.
	Notify.BeforeWelcome = function()
		if autoOpened and panel.IsOpen() then
			owedAfterPopup = true
			panel.Close()
		end
	end
	-- A brand-new player (nothing earned yet) first gets to look around and
	-- build their free dropper: for them it opens right after that.
	local waitingForBuild = false
	Notify.PopupClosed:Connect(function()
		if owedAfterPopup then
			owedAfterPopup = false
			if not waitingForBuild then
				openIfFree()
			end
		end
	end)
	Net.Event("ItemBuilt").OnClientEvent:Connect(function()
		if waitingForBuild then
			waitingForBuild = false
			task.delay(FIRST_BUILD_DELAY, openIfFree)
		end
	end)
	local function onDailyReady()
		if player:GetAttribute("DailyReady") ~= true then
			waitingForBuild = false
		elseif num("TotalEarned") <= 0 and num("Rebirths") <= 0 then
			waitingForBuild = true
		else
			openIfFree()
		end
	end
	player:GetAttributeChangedSignal("DailyReady"):Connect(onDailyReady)
	onDailyReady()
end

---------------------------------------------------------------------------
-- Free gifts
---------------------------------------------------------------------------

local function incomeText(minutes: number): string
	if minutes < 1 then
		return tostring(math.floor(minutes * 60 + 0.5)) .. " sec"
	end
	local whole = math.floor(minutes)
	return (if minutes == whole then tostring(whole) else string.format("%.1f", minutes)) .. " min"
end

-- The cash in a gift (nil for a gift with none), and its words.
local function describeGift(index: number): string?
	if not Config.Gifts[index].IncomeMinutes then
		return nil
	end
	local cash = rewardCash("GiftCash", index)
	return if cash then Format.Money(cash) else "Cash"
end

local function giftWords(index: number): string?
	local def = Config.Gifts[index]
	if not def.BoostSeconds then
		return nil
	end
	local words = incomeText(def.BoostSeconds / 60) .. " of 2x cash"
	return if def.IncomeMinutes then "+ " .. words else words
end

-- "4:05"
local function clock(seconds: number): string
	seconds = math.max(0, math.ceil(seconds))
	return string.format("%d:%02d", seconds // 60, seconds % 60)
end

local function buildGifts(screen: ScreenGui)
	-- Standard: tall tiles (icon, reward, button), four in a row. On a compact
	-- screen: short, wide tiles with the icon beside the reward and a
	-- finger-sized button, in a list that scrolls if the screen is too short.
	local small = Components.IsCompact()
	local size = Components.WindowSize(Vector2.new(720, 518), Vector2.new(980, 410))
	local panel = Components.Panel(screen, "🎁 Free Gifts", Theme.Colors.Gold, size)
	local c = panel.Content
	local openHeight = Components.ButtonHeight(56)
	local columns = 4
	local cellGap = 10
	local cellWidth = if small
		then math.floor(
			(size.X - Components.PanelChrome().X - 14 - 2 * Components.ScrollerInset - (columns - 1) * cellGap)
				/ columns
		)
		else 150
	local cellHeight = if small then openHeight + 50 else 180
	Components.Label({
		Parent = c,
		Text = "Play to open gifts! New ones every time you join.",
		Size = UDim2.new(1, 0, 0, 34),
		TextSize = 22,
		Color = Theme.Colors.TextDark,
		Wrapped = true,
		Fit = true,
	})
	local grid = Components.Scroller(c, "Gifts")
	grid.Size = UDim2.new(1, 0, 1, -40)
	grid.Position = UDim2.fromOffset(0, 40)
	local layout = Instance.new("UIGridLayout")
	layout.CellSize = UDim2.fromOffset(cellWidth, cellHeight)
	layout.CellPadding = UDim2.fromOffset(cellGap, cellGap)
	layout.FillDirectionMaxCells = columns
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = grid

	local claimed: { [number]: boolean } = {}
	local syncedAt = os.clock()
	local function played(): number
		return num("GiftsPlayed") + (os.clock() - syncedAt)
	end
	local busy = false
	local buttons: { TextButton } = {}
	local tiles: { Frame } = {}
	local amounts: { [number]: TextLabel } = {}
	for index, def in Config.Gifts do
		local tile = Instance.new("Frame")
		tile.Name = "Gift" .. tostring(index)
		tile.LayoutOrder = index
		tile.BackgroundColor3 = Theme.Colors.PanelAlt
		Components.Corner(tile, 14)
		Components.Stroke(tile, 3)
		tile.Parent = grid
		Components.Label({
			Parent = tile,
			Text = if def.BoostSeconds and not def.IncomeMinutes then "⚡" else "🎁",
			Size = if small then UDim2.fromOffset(40, 40) else UDim2.new(1, 0, 0, 44),
			Position = UDim2.fromOffset(if small then 4 else 0, if small then 2 else 4),
			TextSize = if small then 30 else 36,
		})
		-- The box for the reward's text: the cash on top, the words below
		-- (or either alone, in the whole box).
		local boxWidth = if small then UDim.new(1, -52) else UDim.new(1, -8)
		local boxX = if small then 46 else 4
		local boxY = if small then 2 else 48
		local boxHeight = if small then 40 else 64
		local amountText, words = describeGift(index), giftWords(index)
		local amountHeight = if not words then boxHeight elseif small then 18 else 26
		if amountText then
			amounts[index] = Components.Label({
				Parent = tile,
				Name = "Amount",
				Text = amountText,
				Size = UDim2.new(boxWidth, UDim.new(0, amountHeight)),
				Position = UDim2.fromOffset(boxX, boxY),
				TextSize = 18,
				Color = Theme.Colors.GrayDark,
				Wrapped = true,
				Fit = true,
			})
		end
		if words then
			local top = if amountText then amountHeight else 0
			Components.Label({
				Parent = tile,
				Name = "Extra",
				Text = words,
				Size = UDim2.new(boxWidth, UDim.new(0, boxHeight - top)),
				Position = UDim2.fromOffset(boxX, boxY + top),
				TextSize = 18,
				Color = Theme.Colors.GrayDark,
				Wrapped = true,
				Fit = true,
			})
		end
		buttons[index] = Components.Button({
			Parent = tile,
			Name = "Open",
			Text = "",
			Size = UDim2.new(1, -16, 0, openHeight),
			Position = UDim2.new(0.5, 0, 1, if small then -6 else -8),
			AnchorPoint = Vector2.new(0.5, 1),
			Color = Theme.Colors.Gray,
			TextSize = 24,
			OnClick = function()
				if busy or claimed[index] or Logic.GiftWait(index, played()) > 0 then
					return
				end
				busy = true
				local ok, message = ask("ClaimGift", index)
				busy = false
				Notify.Toast(message, if ok then "reward" else "error")
			end,
		})
		tiles[index] = tile
	end

	local function refresh()
		local now = played()
		for index, button in buttons do
			local tile = tiles[index]
			local wait = Logic.GiftWait(index, now)
			if claimed[index] then
				Components.SetText(button, "✓")
				Components.Recolor(button, Theme.Colors.Gray)
				tile.BackgroundColor3 = Color3.fromRGB(200, 240, 200)
			elseif wait <= 0 then
				Components.SetText(button, "OPEN!")
				Components.Recolor(button, Theme.Colors.Green)
				tile.BackgroundColor3 = Theme.Colors.PanelAlt
			else
				Components.SetText(button, clock(wait))
				Components.Recolor(button, Theme.Colors.Gray)
				tile.BackgroundColor3 = Theme.Colors.PanelAlt
			end
		end
		local ready, nextWait = Logic.GiftStatus(claimed, now)
		Hud.SetBadge("Gifts", ready > 0)
		Hud.SetCaption("Gifts", if ready == 0 and nextWait < math.huge then clock(nextWait) else "Gifts")
	end
	local function readClaimed()
		table.clear(claimed)
		local list = player:GetAttribute("GiftsClaimed")
		if type(list) == "string" then
			for index in string.gmatch(list, "%d+") do
				claimed[tonumber(index) :: number] = true
			end
		end
		refresh()
	end
	player:GetAttributeChangedSignal("GiftsPlayed"):Connect(function()
		syncedAt = os.clock()
		refresh()
	end)
	player:GetAttributeChangedSignal("GiftsClaimed"):Connect(readClaimed)
	-- The amounts grow with the factory, so they are kept up to date.
	player:GetAttributeChangedSignal("GiftCash"):Connect(function()
		for index, label in amounts do
			Components.SetText(label, describeGift(index) or "")
		end
	end)
	panel.OnOpen(refresh)

	Hud.AddMenuButton("Gifts", "🎁", "Gifts", Theme.Colors.Gold, 4, function()
		Components.Toggle(panel)
	end)
	readClaimed()
	task.spawn(function()
		while true do
			task.wait(1)
			refresh() -- also keeps the menu button's countdown going while the window is closed
		end
	end)
end

---------------------------------------------------------------------------
-- Free Cash: a reward for watching a short video ad (see AdRewardService)
---------------------------------------------------------------------------

-- Roblox asks games to check for an ad as close as possible to showing one,
-- not all the time. So: one check early in a visit decides whether the button
-- shows at all, then a check each time the window opens and one right before a
-- video plays. Only while the button is hidden because Roblox has no ad just
-- now (no fill) is it asked again in the background, and then rarely.
local AD_FIRST_CHECK = 45 -- seconds into a visit before the button can first show
local AD_RETRY = 300 -- seconds between background checks while Roblox has no ad to show
local AD_FRESH = 5 -- an answer this new isn't asked for again when the window opens
local AD_ASK_AGAIN = 10 -- seconds before the Watch button asks again after "no ad"

-- What Roblox says about showing this player a video ad now: "ready",
-- "later" (none to show just now) or "never" (Roblox doesn't show ads to this
-- player, on this device or in this game).
local function adAvailability(): string
	local ok, result = pcall(function()
		return AdService:GetAdAvailabilityNowAsync(Enum.AdFormat.RewardedVideo)
	end)
	if not ok or type(result) ~= "table" then
		return "later"
	end
	local answer = result.AdAvailabilityResult
	if answer == Enum.AdAvailabilityResult.IsAvailable then
		return "ready"
	elseif
		answer == Enum.AdAvailabilityResult.PlayerIneligible
		or answer == Enum.AdAvailabilityResult.DeviceIneligible
		or answer == Enum.AdAvailabilityResult.PublisherIneligible
		or answer == Enum.AdAvailabilityResult.ExperienceIneligible
	then
		return "never"
	end
	return "later"
end

local function buildVideo(screen: ScreenGui)
	local found = (Config.Products :: any)[Config.Ads.Reward] :: Config.ProductInfo?
	if not found or found.Id == 0 then
		return -- no reward set up: no button, and Roblox is never asked for ads
	end
	local reward: Config.ProductInfo = found
	local size = Components.WindowSize(Vector2.new(560, 380), Vector2.new(640, 352))
	local panel = Components.Panel(screen, "📺 Free Cash", Theme.Colors.Red, size)
	local c = panel.Content
	Components.Label({
		Parent = c,
		Text = "Watch a short video ad and get:",
		Size = UDim2.new(1, 0, 0, 34),
		TextSize = 24,
		Color = Theme.Colors.TextDark,
		Fit = true,
	})
	local amount = Components.Label({
		Parent = c,
		Name = "Reward",
		Text = "",
		Size = UDim2.new(1, 0, 0, 62),
		Position = UDim2.fromOffset(0, 38),
		TextSize = 54,
		Color = Theme.Colors.Money,
		Fit = true,
	})
	Components.TextStroke(amount)
	local every = "One free video every " .. incomeText(Config.Ads.CooldownSeconds / 60) .. "."
	Components.Label({
		Parent = c,
		Text = if reward.IncomeMinutes then "Cash towards your next rebirth!\n" .. every else every,
		Size = UDim2.new(1, 0, 0, 56),
		Position = UDim2.fromOffset(0, 104),
		TextSize = 20,
		Color = Theme.Colors.GrayDark,
		Wrapped = true,
		Fit = true,
	})

	-- "unknown" until Roblox first answers, then what it said last. The button
	-- shows once Roblox has had an ad for this player, and stays (with a
	-- countdown between videos) unless Roblox says it won't show them ads.
	local availability = "unknown"
	local everReady = false
	local checking = false
	local busy = false
	local readyAt = 0 -- server time of the next ad reward (the "AdReadyAt" attribute)
	-- Server time before which the server refuses another try, after a video
	-- that didn't finish or couldn't play (the "AdRetryAt" attribute).
	local retryAt = 0
	local nextCheck = AD_FIRST_CHECK -- os.clock() of the next background check
	local lastChecked = -math.huge -- os.clock() of Roblox's last answer

	local function waitLeft(): number
		return math.max(0, readyAt - Workspace:GetServerTimeNow())
	end

	local function holdLeft(): number
		return math.max(0, retryAt - Workspace:GetServerTimeNow())
	end

	local watch: TextButton
	local function rewardText(): string
		local parts = {}
		if reward.IncomeMinutes then
			-- (The income the server sizes the reward with: no boost, no event.)
			table.insert(parts, "+" .. Format.Money(Logic.CashPackAmount(reward, num("RewardIncome"), num("Rebirths"))))
		end
		if reward.BoostSeconds then
			table.insert(parts, incomeText(reward.BoostSeconds / 60) .. " of 2x cash")
		end
		return table.concat(parts, " + ")
	end

	local function refresh()
		local shown = everReady and availability ~= "never"
		Hud.ShowMenuButton("Video", shown)
		if not shown and panel.IsOpen() then
			panel.Close()
		end
		local wait = waitLeft()
		local hold = holdLeft()
		local ready = availability == "ready" and wait <= 0 and hold <= 0 and not busy
		Hud.SetBadge("Video", ready)
		Hud.SetCaption("Video", if wait > 0 then clock(wait) elseif ready then "Free!" else "Video")
		if busy then
			Components.SetText(watch, "Playing...")
		elseif wait > 0 then
			Components.SetText(watch, "Next in " .. clock(wait))
		elseif hold > 0 then
			Components.SetText(watch, "Try again in " .. clock(hold))
		elseif ready then
			Components.SetText(watch, "▶ Watch video")
		else
			Components.SetText(watch, "No video right now")
		end
		Components.Recolor(watch, if ready then Theme.Colors.Green else Theme.Colors.Gray)
		Components.SetText(amount, rewardText())
	end

	local function heard(answer: string)
		availability = answer
		if answer == "ready" then
			everReady = true
		end
		lastChecked = os.clock()
		nextCheck = lastChecked + AD_RETRY
	end

	-- Asks Roblox whether it has an ad for this player, and when to ask again.
	local function check()
		if checking or availability == "never" then
			return
		end
		checking = true
		heard(adAvailability())
		checking = false
		refresh()
	end

	watch = Components.Button({
		Parent = c,
		Name = "Watch",
		Text = "",
		Size = UDim2.fromOffset(if Components.IsCompact() then 380 else 320, Components.ButtonHeight(64)),
		Position = UDim2.new(0.5, 0, 1, if Components.IsCompact() then -2 else -6),
		AnchorPoint = Vector2.new(0.5, 1),
		Color = Theme.Colors.Gray,
		TextSize = 28,
		OnClick = function()
			if busy then
				return
			end
			-- A tap while Roblox is still answering the window's own check
			-- (it opened a moment ago) waits for that answer.
			busy = true
			while checking do
				task.wait(0.1)
			end
			busy = false
			if waitLeft() > 0 or holdLeft() > 0 or (availability ~= "ready" and availability ~= "later") then
				return -- (during the server's hold Roblox isn't asked for an ad either)
			end
			if availability == "later" and os.clock() - lastChecked < AD_ASK_AGAIN then
				-- Roblox has just said it has no ad: don't ask again on every tap.
				Notify.Toast("No video is ready right now. Try again in a little while!", "info")
				return
			end
			-- Roblox's answer is good for one ad only, so ask again right before playing.
			busy = true
			refresh()
			heard(adAvailability())
			if availability ~= "ready" then
				busy = false
				refresh()
				Notify.Toast("No video is ready right now. Try again in a little while!", "info")
				return
			end
			-- After a video the wait starts. Roblox is asked for the next ad when
			-- the window opens again and right before that video, not before.
			local ok, message = ask("WatchAd")
			busy = false
			refresh()
			if message ~= "" then
				Notify.Toast(message, if ok then "reward" else "info")
			end
		end,
	})

	player:GetAttributeChangedSignal("AdReadyAt"):Connect(function()
		readyAt = num("AdReadyAt")
		refresh()
	end)
	player:GetAttributeChangedSignal("AdRetryAt"):Connect(function()
		retryAt = num("AdRetryAt")
		refresh()
	end)
	panel.OnOpen(function()
		refresh()
		-- The player is about to choose a video: see what Roblox has now.
		if not busy and waitLeft() <= 0 and holdLeft() <= 0 and os.clock() - lastChecked >= AD_FRESH then
			task.spawn(check)
		end
	end)
	Hud.AddMenuButton("Video", "📺", "Video", Theme.Colors.Red, 8, function()
		Components.Toggle(panel)
	end)
	readyAt = num("AdReadyAt")
	retryAt = num("AdRetryAt")
	nextCheck = os.clock() + AD_FIRST_CHECK
	refresh()
	task.spawn(function()
		while availability ~= "never" do
			task.wait(1)
			-- In the background only before Roblox's first answer, and while the
			-- button is hidden because its last one was "no ad right now". Once
			-- the button shows, opening the window asks.
			local asks = availability == "unknown" or (availability == "later" and not everReady)
			if asks and not busy and waitLeft() <= 0 and holdLeft() <= 0 and os.clock() >= nextCheck then
				check()
			end
			refresh()
		end
		refresh()
	end)
end

---------------------------------------------------------------------------
-- Codes
---------------------------------------------------------------------------

local function buildCodes(screen: ScreenGui)
	-- On a compact screen the box and the button share one row, both finger-sized.
	local small = Components.IsCompact()
	local size = Components.WindowSize(Vector2.new(580, 340), Vector2.new(760, 268))
	local panel = Components.Panel(screen, "🎟️ Codes", Theme.Colors.Blue, size)
	local c = panel.Content
	local rowHeight = Components.ButtonHeight(64)
	Components.Label({
		Parent = c,
		Text = "Got a code? Type it here!",
		Size = UDim2.new(1, 0, 0, 36),
		TextSize = 26,
		Color = Theme.Colors.TextDark,
	})
	local box = Instance.new("TextBox")
	box.Name = "CodeBox"
	box.Size = if small then UDim2.new(1, -296, 0, rowHeight) else UDim2.new(1, -40, 0, rowHeight)
	box.Position = if small then UDim2.fromOffset(4, 44) else UDim2.fromOffset(20, 50)
	box.BackgroundColor3 = Color3.new(1, 1, 1)
	box.Font = Theme.Font
	box.TextSize = 30
	box.TextColor3 = Theme.Colors.TextDark
	box.PlaceholderText = "ENTER CODE"
	box.PlaceholderColor3 = Theme.Colors.Gray
	box.Text = ""
	box.ClearTextOnFocus = false
	Components.Corner(box, 14)
	Components.Stroke(box, 3)
	box.Parent = c
	local busy = false
	Components.Button({
		Parent = c,
		Text = "REDEEM",
		Size = UDim2.fromOffset(if small then 276 else 260, rowHeight),
		Position = if small then UDim2.new(1, -4, 0, 44) else UDim2.new(0.5, 0, 0, 130),
		AnchorPoint = Vector2.new(if small then 1 else 0.5, 0),
		Color = Theme.Colors.Blue,
		TextSize = 32,
		OnClick = function()
			if busy or box.Text == "" then
				return
			end
			busy = true
			local ok, message = ask("RedeemCode", box.Text)
			busy = false
			Notify.Toast(message, if ok then "reward" else "error")
			if ok then
				box.Text = ""
			end
		end,
	})
	Components.Label({
		Parent = c,
		Text = "New codes come with every update. Try SLIME!",
		Size = UDim2.new(1, 0, 0, 30),
		Position = UDim2.new(0, 0, 1, -30),
		TextSize = 20,
		Color = Theme.Colors.GrayDark,
		Wrapped = true,
		Fit = true,
	})
	Hud.AddMenuButton("Codes", "🎟️", "Codes", Theme.Colors.Blue, 5, function()
		Components.Toggle(panel)
	end)
end

---------------------------------------------------------------------------
-- Settings
---------------------------------------------------------------------------

local function goHome()
	local plotId = player:GetAttribute("PlotId")
	local character = player.Character
	if type(plotId) ~= "number" or not character then
		return
	end
	local plots = Workspace:FindFirstChild("Plots")
	local plot = plots and plots:FindFirstChild("Plot" .. tostring(plotId))
	local spawn = plot and plot:FindFirstChild("Spawn")
	if spawn and spawn:IsA("BasePart") then
		character:PivotTo(spawn.CFrame + Vector3.new(0, 3.5, 0))
	end
end

local function buildSettings(screen: ScreenGui)
	local hasGroup = Config.GroupId > 0
	local hasMusic = Config.Music ~= "" -- no music track set yet: no music switch either
	local rows = 3 + (if hasMusic then 1 else 0) + (if hasGroup then 1 else 0)
	-- One button under the other, or on a compact screen two finger-sized
	-- buttons side by side.
	local small = Components.IsCompact()
	local rowHeight = Components.ButtonHeight(64)
	local gridRows = math.ceil(rows / 2)
	local size = Components.WindowSize(
		Vector2.new(540, 136 + rows * 76),
		Vector2.new(860, Components.PanelChrome().Y + gridRows * (rowHeight + 12) - 6 + 2 * Components.ScrollerInset)
	)
	local panel = Components.Panel(screen, "⚙️ Settings", Theme.Colors.Gray, size)
	local c: GuiObject = panel.Content
	if small then
		-- (Longer than the screen is high, the list scrolls.)
		c = Components.Scroller(c, "List")
		local grid = Instance.new("UIGridLayout")
		grid.CellSize = UDim2.new(0.5, -12, 0, rowHeight)
		grid.CellPadding = UDim2.fromOffset(12, 12)
		grid.HorizontalAlignment = Enum.HorizontalAlignment.Center
		grid.SortOrder = Enum.SortOrder.LayoutOrder
		grid.Parent = c
	else
		local list = Instance.new("UIListLayout")
		list.Padding = UDim.new(0, 12)
		list.HorizontalAlignment = Enum.HorizontalAlignment.Center
		list.SortOrder = Enum.SortOrder.LayoutOrder
		list.Parent = c
	end

	local SETTING_WAIT = 1
	local function toggle(key: string, label: string, order: number)
		local button: TextButton
		-- What the button shows is what the server has saved (the player's
		-- attribute, which only the server sets). A click shows the new value
		-- at once, but only until the server answers or SETTING_WAIT passes.
		local asked: boolean? = nil
		local function render()
			local on = if asked ~= nil then asked else player:GetAttribute("Setting_" .. key) ~= false
			Components.SetText(button, label .. ": " .. (if on then "ON" else "OFF"))
			Components.Recolor(button, if on then Theme.Colors.Green else Theme.Colors.Red)
		end
		button = Components.Button({
			Parent = c,
			Text = label,
			Size = UDim2.new(1, -40, 0, 64),
			TextSize = 28,
			OnClick = function()
				if asked ~= nil then
					return -- (a double click: the first is still on its way)
				end
				local want = not (player:GetAttribute("Setting_" .. key) ~= false)
				asked = want
				Net.Event("ChangeSetting"):FireServer(key, want)
				render()
				-- No answer (the server takes one change at a time): show
				-- what is saved again.
				task.delay(SETTING_WAIT, function()
					if asked == want then
						asked = nil
						render()
					end
				end)
			end,
		})
		button.LayoutOrder = order
		player:GetAttributeChangedSignal("Setting_" .. key):Connect(function()
			asked = nil
			render()
		end)
		render()
	end
	if hasMusic then
		toggle("Music", "🎵 Music", 1)
	end
	toggle("Sounds", "🔊 Sounds", 2)
	toggle("Guide", "➡️ Guide arrow", 3)

	local home = Components.Button({
		Parent = c,
		Text = "🏠 Go to my factory",
		Size = UDim2.new(1, -40, 0, 64),
		Color = Theme.Colors.Blue,
		TextSize = 28,
		OnClick = function()
			goHome()
			panel.Close()
		end,
	})
	home.LayoutOrder = 4

	if hasGroup then
		local join = Components.Button({
			Parent = c,
			Text = "⭐ Join our group: +10% cash",
			Size = UDim2.new(1, -40, 0, 64),
			Color = Theme.Colors.Gold,
			TextSize = 26,
			OnClick = function()
				if player:GetAttribute("GroupMember") == true then
					Notify.Toast("You already get the group bonus. Thank you!", "success")
					return
				end
				local ok, status = pcall(function()
					return GroupService:PromptJoinAsync(Config.GroupId)
				end)
				if not ok then
					return
				end
				if
					status == Enum.GroupMembershipStatus.Joined
					or status == Enum.GroupMembershipStatus.AlreadyMember
				then
					-- Roblox can take a moment to show a new member, so the
					-- server looks now and again a few times over half a minute.
					Notify.Toast("Checking your group membership...", "info")
					task.wait(1)
					Net.Event("RecheckGroup"):FireServer()
				elseif status == Enum.GroupMembershipStatus.JoinRequestPending then
					Notify.Toast("Request sent! You get the bonus once the group lets you in.", "info")
				end
				-- (Closed without joining: nothing to check or to say.)
			end,
		})
		join.LayoutOrder = 5
	end

	Hud.AddMenuButton("Settings", "⚙️", "Settings", Theme.Colors.Gray, 6, function()
		Components.Toggle(panel)
	end)
end

-- Opens Roblox's own invite prompt. Friends who join earn both players the
-- friend bonus.
local function buildInvite()
	local bonus = math.floor(Config.Economy.FriendBonusPerFriend * 100 + 0.5)
	local busy = false
	Hud.AddMenuButton("Invite", "👫", "Invite", Theme.Colors.Pink, 7, function()
		if busy then
			return
		end
		busy = true
		local ok, canSend = pcall(function()
			return SocialService:CanSendGameInviteAsync(player)
		end)
		local prompted = false
		if ok and canSend then
			local options: ExperienceInviteOptions? = nil
			pcall(function()
				local custom = Instance.new("ExperienceInviteOptions")
				-- Kept short: Roblox hides a message too long for its window.
				custom.PromptMessage = string.format("Every friend here gives you +%d%% cash!", bonus)
				options = custom
				local messageId: any = Config.InviteMessageId
				if type(messageId) == "string" and messageId ~= "" then
					custom.InviteMessageId = messageId
				end
			end)
			prompted = pcall(function()
				SocialService:PromptGameInvite(player, options)
			end)
		end
		if not prompted then
			Notify.Toast("Invites aren't available right now.", "info")
		end
		busy = false
	end)
end

function Menus.Start()
	local screen = Hud.Screen :: ScreenGui
	buildRebirth(screen)
	buildLab(screen)
	buildDaily(screen)
	buildGifts(screen)
	buildCodes(screen)
	buildSettings(screen)
	buildInvite()
	buildVideo(screen)
end

return Menus
