--!strict
--[[
	The goals strip: one thing to do next, always on screen.

	  * A new player (no rebirth, no Glitter Infuser yet) reads what to do in
	    words: step on the green button, collect at the gold pad, what is next
	    and how long until they can pay for it. An order waiting to be claimed
	    shows as a small gold "Claim" badge beside the words: it never takes
	    their place.
	  * After that it shows a Factory Order (Shared.Orders): the one waiting
	    to be claimed, or the one closest to done. A tap claims it, or opens
	    the window with every order.

	Where it sits: under the rebirth bar, or in the bar's place while that is
	hidden (until the next rebirth is close: see REBIRTH_BAR_FROM). On phones,
	where the menu is top right and Roblox's chat starts closed, it goes top
	left beside the cash counter instead: the middle of a short screen is for
	the game, and a taller top HUD would leave no room for notices. (Not on a
	tablet: the chat window is open there, top left, and takes the taps.)
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Format = require(Shared:WaitForChild("Format"))
local Net = require(Shared:WaitForChild("Net"))
local Orders = require(Shared:WaitForChild("Orders"))

local UI = script.Parent.Parent:WaitForChild("UI")
local Components = require(UI:WaitForChild("Components"))
local Theme = require(UI:WaitForChild("Theme"))
local Hud = require(script.Parent:WaitForChild("Hud"))
local Notify = require(script.Parent:WaitForChild("Notify"))
local PlotVisuals = require(script.Parent:WaitForChild("PlotVisuals"))

local player = Players.LocalPlayer

local Goals = {}

local STRIP_WIDTH = 300
local STRIP_MIN_WIDTH = 200
local STRIP_HEIGHT = 70
-- On a compact screen (a phone) the strip is a finger's height, and starts
-- higher up: so it still ends above the movement thumbstick's area (the lower
-- two thirds of the left of the screen) on the shortest phones.
local COMPACT_TOP_Y = 2
local MARGIN = 8
local TOP_Y = 6 -- as the top HUD
local GAP = 8 -- between the rebirth bar and the strip under it
local REFRESH_SECONDS = 0.2
local BADGE_WIDTH = 78 -- the intro's "Claim" badge, at the strip's right

-- The intro (words instead of orders) ends with this item: the second
-- upgrader, the sixth machine, a few minutes in.
local INTRO_ITEM = "A_Upgrader2"

-- The rebirth bar shows once the player has this share of the price, or has
-- nothing left to buy. Before that it would only hide the game: a player walks
-- straight at the buy buttons, and with the bar there the top HUD reaches down
-- over the signs ahead, prices and all. Until it shows, the Rebirth button in
-- the menu says what a rebirth costs.
local REBIRTH_BAR_FROM = 0.8

-- The window's rows: a title and a bar, then the reward, then the button.
local ROW_HEIGHT = 60
local ROW_GAP = 4
local HEADER_HEIGHT = 34 -- the line between the chain's row and the daily rows
local REWARD_WIDTH = 170
local BUTTON_WIDTH = 140

local function num(name: string): number
	local v = player:GetAttribute(name)
	return if type(v) == "number" then v else 0
end

-- Asks the server something. Never throws, so the strip can't get stuck "busy".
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

-- Shows a counter ("4/10 min", "$1.2K/$25K"). Roblox's automatic translation
-- never sees it: every value would be one more string to translate.
local function setCounter(label: TextLabel, text: string)
	label.AutoLocalize = false
	label.Text = text
end

local function view(): { Orders.Entry }
	return Orders.Decode(player:GetAttribute("Orders"))
end

local claiming = false

local function claim(slot: number)
	if claiming then
		return
	end
	claiming = true
	local ok, message = ask("ClaimOrder", slot)
	claiming = false
	Notify.Toast(message, if ok then "reward" else "error")
end

-- A new player: no rebirth and no Glitter Infuser yet. (Also until the save has
-- loaded, so a player who can rebirth doesn't see the bar flash up first.)
local function inIntro(): boolean
	if player:GetAttribute("DataLoaded") ~= true then
		return true
	end
	return num("Rebirths") <= 0 and not PlotVisuals.Owns(INTRO_ITEM)
end

-- Seconds until the daily orders change (midnight UTC).
local function untilNewDay(): number
	local now = Workspace:GetServerTimeNow()
	return Orders.DAY_SECONDS - now % Orders.DAY_SECONDS
end

---------------------------------------------------------------------------
-- The window with every order
---------------------------------------------------------------------------

type Row = {
	Frame: Frame,
	Number: TextLabel, -- the chain's order number, a counter of its own
	Title: TextLabel,
	Reward: TextLabel,
	Fill: Frame,
	BarText: TextLabel,
	Button: TextButton,
}

local function buildWindow(screen: ScreenGui): Components.Panel
	-- On a compact screen (a phone) the rows are taller, for a finger-sized
	-- button, in a wider window that scrolls.
	local small = Components.IsCompact()
	local buttonHeight = Components.ButtonHeight(46)
	local rowHeight = if small then buttonHeight + 12 else ROW_HEIGHT
	local rowStep = rowHeight + ROW_GAP
	local rowCount = 1 + Orders.BONUS_SLOT
	local needed = rowCount * rowStep + HEADER_HEIGHT
	local size = Components.WindowSize(
		Vector2.new(700, 452),
		Vector2.new(900, Components.PanelChrome().Y + needed + 2 * Components.ScrollerInset)
	)
	local panel = Components.Panel(screen, "📋 Factory Orders", Theme.Colors.Blue, size)
	local c: GuiObject = panel.Content
	local rowWidth = UDim.new(1, 0)
	if small then
		c = Components.Scroller(c, "List")
		rowWidth = UDim.new(1, -14) -- beside the scroll bar
	end

	local function makeRow(name: string, y: number, slot: number): Row
		local frame = Instance.new("Frame")
		frame.Name = name
		frame.Position = UDim2.fromOffset(0, y)
		frame.Size = UDim2.new(rowWidth.Scale, rowWidth.Offset, 0, rowHeight)
		frame.BackgroundColor3 = Theme.Colors.PanelAlt
		frame.ZIndex = 21
		Components.Corner(frame, 12)
		Components.Stroke(frame, 2)
		frame.Parent = c
		-- (Only the chain's row is numbered: "7." in a label of its own, so
		-- the title beside it is the same text for every player.)
		local numbered = slot == Orders.CHAIN_SLOT
		local numberWidth = if numbered then 34 else 0
		local number = Components.Label({
			Parent = frame,
			Name = "Number",
			Text = "",
			Size = UDim2.fromOffset(numberWidth, 28),
			Position = UDim2.fromOffset(12, 3),
			TextSize = 22,
			Color = Theme.Colors.TextDark,
			XAlign = Enum.TextXAlignment.Left,
			Fit = true,
			ZIndex = 22,
		})
		number.Visible = numbered
		local title = Components.Label({
			Parent = frame,
			Name = "Title",
			Text = "",
			Size = UDim2.new(1, -REWARD_WIDTH - BUTTON_WIDTH - 36 - numberWidth, 0, 28),
			Position = UDim2.fromOffset(12 + numberWidth, 3),
			TextSize = 22,
			Color = Theme.Colors.TextDark,
			XAlign = Enum.TextXAlignment.Left,
			Fit = true,
			ZIndex = 22,
		})
		local reward = Components.Label({
			Parent = frame,
			Name = "Reward",
			Text = "",
			Size = UDim2.fromOffset(REWARD_WIDTH, rowHeight - 8),
			Position = UDim2.new(1, -REWARD_WIDTH - BUTTON_WIDTH - 16, 0, 4),
			TextSize = 18,
			Color = Theme.Colors.GoldDark,
			Wrapped = true,
			Fit = true,
			ZIndex = 22,
		})
		local barBack = Instance.new("Frame")
		barBack.Name = "Bar"
		barBack.Position = UDim2.fromOffset(12, 34)
		barBack.Size = UDim2.new(1, -REWARD_WIDTH - BUTTON_WIDTH - 36, 0, if small then 30 else 20)
		barBack.BackgroundColor3 = Color3.fromRGB(210, 204, 240)
		barBack.ZIndex = 22
		Components.Corner(barBack, 10)
		barBack.Parent = frame
		local fill = Instance.new("Frame")
		fill.Name = "Fill"
		fill.Size = UDim2.fromScale(0, 1)
		fill.BackgroundColor3 = Theme.Colors.Blue
		fill.ZIndex = 22
		Components.Corner(fill, 10)
		fill.Parent = barBack
		local barText = Components.Label({
			Parent = barBack,
			Name = "Progress",
			Text = "",
			Size = UDim2.fromScale(1, 1),
			TextSize = 16,
			ZIndex = 23,
		})
		local button = Components.Button({
			Parent = frame,
			Name = "Claim",
			Text = "CLAIM!",
			Size = UDim2.fromOffset(BUTTON_WIDTH, buttonHeight),
			Position = UDim2.new(1, -8, 0.5, 0),
			AnchorPoint = Vector2.new(1, 0.5),
			Color = Theme.Colors.Green,
			TextSize = 24,
			ZIndex = 23,
			OnClick = function()
				claim(slot)
			end,
		})
		return {
			Frame = frame,
			Number = number,
			Title = title,
			Reward = reward,
			Fill = fill,
			BarText = barText,
			Button = button,
		}
	end

	local rows: { [number]: Row } = {}
	rows[Orders.CHAIN_SLOT] = makeRow("Chain", 0, Orders.CHAIN_SLOT)
	local header = Components.Label({
		Parent = c,
		Name = "DailyHeader",
		Text = "",
		Size = UDim2.new(rowWidth.Scale, rowWidth.Offset, 0, 24),
		Position = UDim2.fromOffset(0, rowHeight + 6),
		TextSize = 20,
		Color = Theme.Colors.GrayDark,
		Fit = true,
		ZIndex = 22,
	})
	for slot = 1, Orders.BONUS_SLOT do
		rows[slot] = makeRow(
			if slot == Orders.BONUS_SLOT then "Bonus" else "Daily" .. tostring(slot),
			rowHeight + HEADER_HEIGHT + (slot - 1) * rowStep,
			slot
		)
	end

	local function showRow(row: Row, entry: Orders.Entry)
		local done = Orders.IsDone(entry)
		local reward = Orders.RewardOf(entry)
		Components.SetText(row.Title, Orders.Title(entry))
		Components.SetText(row.Reward, if reward then "🎁 " .. Orders.RewardText(reward) else "")
		row.Fill.Size = UDim2.fromScale(math.clamp(entry.Progress / math.max(1, entry.Goal), 0, 1), 1)
		row.Fill.BackgroundColor3 = if done then Theme.Colors.Green else Theme.Colors.Blue
		if entry.Claimed then
			Components.SetText(row.BarText, "Done!")
		else
			setCounter(row.BarText, Orders.ProgressText(entry))
		end
		row.Button.Visible = done
		Components.SetText(row.Button, if entry.Claimed then "✓" else "CLAIM!")
		Components.Recolor(row.Button, if entry.Claimed then Theme.Colors.Gray else Theme.Colors.Green)
		row.Frame.BackgroundColor3 = if entry.Claimed then Color3.fromRGB(200, 240, 200) else Theme.Colors.PanelAlt
		row.Frame.Visible = true
	end

	local function refresh()
		local bySlot: { [number]: Orders.Entry } = {}
		for _, entry in view() do
			bySlot[entry.Slot] = entry
		end
		local chain = bySlot[Orders.CHAIN_SLOT]
		local chainRow = rows[Orders.CHAIN_SLOT]
		if chain then
			showRow(chainRow, chain)
			chainRow.Number.Visible = true
			setCounter(chainRow.Number, chain.Key .. ".")
		else
			-- The whole chain is done.
			chainRow.Number.Visible = false
			Components.SetText(chainRow.Title, "You finished every factory order!")
			Components.SetText(chainRow.Reward, "")
			setCounter(chainRow.BarText, string.format("%d/%d", #Orders.Chain, #Orders.Chain))
			chainRow.Fill.Size = UDim2.fromScale(1, 1)
			chainRow.Fill.BackgroundColor3 = Theme.Colors.Green
			chainRow.Button.Visible = false
		end
		local daily = bySlot[Orders.BONUS_SLOT] ~= nil
		for slot = 1, Orders.BONUS_SLOT do
			local entry = bySlot[slot]
			if entry then
				showRow(rows[slot], entry)
			else
				rows[slot].Frame.Visible = false
			end
		end
		Components.SetText(
			header,
			if daily
				then "Daily orders. New ones in " .. Format.Time(untilNewDay())
				else "Daily orders start after your first rebirth."
		)
	end
	player:GetAttributeChangedSignal("Orders"):Connect(function()
		if panel.IsOpen() then
			refresh()
		end
	end)
	panel.OnOpen(refresh)
	task.spawn(function()
		while true do
			task.wait(1)
			if panel.IsOpen() then
				refresh() -- (the countdown to the new orders)
			end
		end
	end)
	return panel
end

---------------------------------------------------------------------------
-- The strip
---------------------------------------------------------------------------

function Goals.Start()
	local screen = Hud.Screen :: ScreenGui
	local window = buildWindow(screen)
	-- A tap on the strip claims an order or opens the window: finger-sized on a
	-- compact screen.
	local stripHeight = Components.ButtonHeight(STRIP_HEIGHT)
	local topLeftY = if Components.IsCompact() then COMPACT_TOP_Y else TOP_Y

	local strip = Instance.new("TextButton")
	strip.Name = "Goals"
	strip.AutoButtonColor = false
	strip.Text = ""
	strip.Size = UDim2.fromOffset(STRIP_WIDTH, stripHeight)
	strip.BackgroundColor3 = Theme.Colors.Outline
	strip.BackgroundTransparency = 0.2
	strip.Visible = false
	Components.Corner(strip, 14)
	local stroke = Components.Stroke(strip, 3)
	strip.Parent = screen
	Components.AutoScale(strip)

	-- One or two lines of words over the whole strip (the intro's
	-- instructions)...
	local words = Components.Label({
		Parent = strip,
		Name = "Words",
		Text = "",
		Size = UDim2.new(1, -20, 0, stripHeight - 8),
		Position = UDim2.fromOffset(10, 4),
		TextSize = 21,
		Wrapped = true,
		Fit = true,
	})
	-- ...or a title with a progress bar, or with a line to tap, under it.
	local title = Components.Label({
		Parent = strip,
		Name = "Title",
		Text = "",
		Size = UDim2.new(1, -16, 0, 28),
		Position = UDim2.fromOffset(8, 5),
		TextSize = 20,
		Fit = true,
	})
	local barBack = Instance.new("Frame")
	barBack.Name = "Bar"
	barBack.Position = UDim2.fromOffset(10, 38)
	barBack.Size = UDim2.new(1, -20, 0, stripHeight - 48)
	barBack.BackgroundColor3 = Color3.fromRGB(70, 60, 110)
	Components.Corner(barBack, 11)
	barBack.Parent = strip
	local barFill = Instance.new("Frame")
	barFill.Name = "Fill"
	barFill.Size = UDim2.fromScale(0, 1)
	barFill.BackgroundColor3 = Theme.Colors.Blue
	Components.Corner(barFill, 11)
	barFill.Parent = barBack
	-- On the bar: one line of words ("Ready in 12s")...
	local barText = Components.Label({
		Parent = barBack,
		Name = "Progress",
		Text = "",
		Size = UDim2.new(1, -8, 0, stripHeight - 48),
		Position = UDim2.fromOffset(4, 0),
		TextSize = 17,
		Fit = true,
		ZIndex = 2,
	})
	-- ...or an order's counter ("4/10 min", never translated) with its reward
	-- beside it.
	local barCount = Components.Label({
		Parent = barBack,
		Name = "Count",
		Text = "",
		Size = UDim2.new(0.38, -6, 0, stripHeight - 48),
		Position = UDim2.fromOffset(6, 0),
		TextSize = 17,
		XAlign = Enum.TextXAlignment.Left,
		Fit = true,
		ZIndex = 2,
	})
	local barReward = Components.Label({
		Parent = barBack,
		Name = "Reward",
		Text = "",
		Size = UDim2.new(0.62, -6, 0, stripHeight - 48),
		Position = UDim2.fromScale(0.38, 0),
		TextSize = 16,
		XAlign = Enum.TextXAlignment.Right,
		Fit = true,
		ZIndex = 2,
	})
	-- The intro's badge for an order waiting to be claimed.
	local badge = Instance.new("Frame")
	badge.Name = "ClaimBadge"
	badge.AnchorPoint = Vector2.new(1, 0.5)
	badge.Position = UDim2.new(1, -6, 0.5, 0)
	badge.Size = UDim2.fromOffset(BADGE_WIDTH, stripHeight - 14)
	badge.BackgroundColor3 = Theme.Colors.Gold
	badge.Visible = false
	badge.ZIndex = 3
	Components.Corner(badge, 10)
	Components.Stroke(badge, 2)
	badge.Parent = strip
	local badgeText = Components.Label({
		Parent = badge,
		Name = "Text",
		Text = "",
		Size = UDim2.new(1, -6, 0, stripHeight - 18),
		Position = UDim2.fromOffset(3, 2),
		TextSize = 17,
		Color = Theme.Colors.TextDark,
		Wrapped = true,
		Fit = true,
		ZIndex = 4,
	})
	Components.SetText(badgeText, "🎁 Claim!")
	local tapLine = Components.Label({
		Parent = strip,
		Name = "Tap",
		Text = "",
		Size = UDim2.new(1, -16, 0, stripHeight - 36),
		Position = UDim2.fromOffset(8, 32),
		TextSize = 18,
		Wrapped = true,
		Fit = true,
	})

	-- Puts the strip where it belongs on this screen (see the top of the file).
	local function place()
		local s = Components.CurrentScale()
		local bar = Hud.RebirthButton
		if Hud.TopLeftIsFree() then
			-- Top left, as wide as fits beside the cash counter.
			local top = screen:FindFirstChild("Top")
			local cashPill = top and top:FindFirstChild("Cash")
			local cashWidth = if cashPill and cashPill:IsA("GuiObject") then cashPill.Size.X.Offset else 340
			local room = (Components.UsableSize().X / 2 - cashWidth / 2 * s - 2 * MARGIN) / s
			strip.AnchorPoint = Vector2.zero
			strip.Position = UDim2.fromOffset(MARGIN, topLeftY)
			strip.Size = UDim2.fromOffset(math.clamp(math.floor(room), STRIP_MIN_WIDTH, STRIP_WIDTH), stripHeight)
			Hud.ReserveBelowTop(0)
		elseif bar then
			local barTop, barHeight = bar.Position.Y.Offset, bar.Size.Y.Offset
			local y = if bar.Visible then barTop + barHeight + GAP else barTop
			strip.AnchorPoint = Vector2.new(0.5, 0)
			strip.Position = UDim2.new(0.5, 0, 0, TOP_Y + y * s)
			strip.Size = UDim2.fromOffset(STRIP_WIDTH, stripHeight)
			Hud.ReserveBelowTop(if strip.Visible then y + stripHeight - (barTop + barHeight) else 0)
		end
	end

	-- What the strip is showing: which pieces are visible, and its colours.
	-- `counter`: the bar holds an order's counter and reward, not a line of
	-- words. `claimBadge`: an order waits, and the strip keeps room for the
	-- badge that says so.
	local function show(mode: "Words" | "Bar" | "Tap", color: Color3?, counter: boolean?, claimBadge: boolean?)
		words.Visible = mode == "Words"
		title.Visible = mode ~= "Words"
		barBack.Visible = mode == "Bar"
		barText.Visible = counter ~= true
		barCount.Visible = counter == true
		barReward.Visible = counter == true
		tapLine.Visible = mode == "Tap"
		strip.BackgroundColor3 = color or Theme.Colors.Outline
		strip.BackgroundTransparency = if color then 0 else 0.2
		stroke.Color = Theme.Colors.Outline
		local room = if claimBadge then BADGE_WIDTH + 6 else 0
		badge.Visible = claimBadge == true
		words.Size = UDim2.new(1, -20 - room, 0, stripHeight - 8)
		title.Size = UDim2.new(1, -16 - room, 0, 28)
		barBack.Size = UDim2.new(1, -20 - room, 0, stripHeight - 48)
		strip:SetAttribute("Claimable", claimBadge == true)
	end

	local function refresh()
		local loaded = player:GetAttribute("DataLoaded") == true
		local intro = inIntro()
		local entries = view()
		local focus = Orders.Focus(entries)
		local claimable = focus ~= nil and Orders.IsDone(focus)

		local visible = loaded
		if intro then
			-- A new player always reads what to do next. An order waiting
			-- to be claimed is a badge beside it (a tap on the strip claims).
			local choice = PlotVisuals.GuideChoice()
			local item = choice and choice.Item
			if claimable then
				badge.BackgroundColor3 = Theme.Colors.Gold:Lerp(Theme.Colors.Green, (math.sin(os.clock() * 5) + 1) / 2)
			end
			if choice and choice.Action == "Buy" and item then
				local price = if choice.Price <= 0 then "FREE" else Format.Money(choice.Price)
				show("Words", Theme.Colors.GreenDark, false, claimable)
				Components.SetText(words, string.format("Step on the green button: %s (%s)", item.Name, price))
				strip:SetAttribute("Showing", "Buy")
			elseif choice and choice.Action == "Collect" then
				show("Words", Theme.Colors.GoldDark, false, claimable)
				Components.SetText(words, "Collect your cash at the gold pad")
				strip:SetAttribute("Showing", "Collect")
			elseif choice and item then
				-- Not enough yet, even with the cash on the plot: what is
				-- next, and when. (The bar and the countdown count the plot's
				-- cash too, so this only turns into "Collect" when collecting
				-- pays for it.)
				local have = num("Cash") + PlotVisuals.Bank()
				show("Bar", nil, false, claimable)
				Components.SetText(title, string.format("Next: %s %s", item.Name, Format.Money(choice.Price)))
				barFill.Size = UDim2.fromScale(math.clamp(have / math.max(1, choice.Price), 0, 1), 1)
				barFill.BackgroundColor3 = Theme.Colors.Green
				Components.SetText(
					barText,
					if choice.Seconds < math.huge
						then "Ready in " .. Format.Time(math.ceil(choice.Seconds))
						else "Coming up"
				)
				strip:SetAttribute("Showing", "Wait")
			else
				visible = false -- (no plot yet)
			end
		elseif focus and claimable then
			-- An order is done: the strip claims it. (The same words on
			-- every device: "tap" or "click" would be wrong on one of them.)
			local reward = Orders.RewardOf(focus)
			show("Tap", Theme.Colors.Gold:Lerp(Theme.Colors.Green, (math.sin(os.clock() * 5) + 1) / 2))
			Components.SetText(title, "✅ " .. Orders.Title(focus))
			Components.SetText(
				tapLine,
				"Claim: " .. (if reward then Orders.RewardText(reward) else "your reward") .. "!"
			)
			strip:SetAttribute("Showing", "Claim")
		elseif focus then
			local reward = Orders.RewardOf(focus)
			show("Bar", nil, true)
			Components.SetText(title, Orders.Title(focus))
			barFill.Size = UDim2.fromScale(math.clamp(focus.Progress / math.max(1, focus.Goal), 0, 1), 1)
			barFill.BackgroundColor3 = Theme.Colors.Blue
			setCounter(barCount, Orders.ProgressText(focus))
			Components.SetText(barReward, if reward then "🎁 " .. Orders.RewardText(reward) else "")
			strip:SetAttribute("Showing", "Order")
		elseif #entries > 0 then
			-- Every order is done and claimed: back tomorrow.
			show("Tap", nil)
			Components.SetText(title, "All orders done!")
			Components.SetText(tapLine, "New orders in " .. Format.Time(untilNewDay()))
			strip:SetAttribute("Showing", "Done")
		else
			visible = false
		end

		-- The rebirth bar, or the price on the Rebirth button (neither in the
		-- intro: rebirths mean nothing to a new player yet).
		local price = num("RebirthPrice")
		local close = price > 0 and num("Cash") >= price * REBIRTH_BAR_FROM
		local showBar = not intro and (close or player:GetAttribute("OwnsEverything") == true)
		Hud.SetCaption("Rebirth", if intro or showBar or price <= 0 then "Rebirth" else Format.Money(price))
		local bar = Hud.RebirthButton
		local moved = false
		if bar and bar.Visible ~= showBar then
			bar.Visible = showBar
			moved = true
		end
		if strip.Visible ~= visible then
			strip.Visible = visible
			moved = true
		end
		if moved then
			place()
		end
	end

	strip.Activated:Connect(function()
		local click = Components.OnClick
		if click then
			click()
		end
		local focus = Orders.Focus(view())
		if focus and Orders.IsDone(focus) then
			claim(focus.Slot)
		else
			Components.Toggle(window)
		end
	end)

	Hud.LayoutChanged:Connect(place)
	player:GetAttributeChangedSignal("Orders"):Connect(refresh)
	place()
	refresh()
	task.spawn(function()
		while true do
			task.wait(REFRESH_SECONDS)
			local ok, err = pcall(refresh)
			if not ok then
				warn("[Goals] " .. tostring(err))
			end
		end
	end)
end

return Goals
