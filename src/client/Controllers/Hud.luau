--!strict
-- Always-visible HUD: cash, income, boost timer, rebirth progress and the side menu.

local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Format = require(Shared:WaitForChild("Format"))

local UI = script.Parent.Parent:WaitForChild("UI")
local Components = require(UI:WaitForChild("Components"))
local Theme = require(UI:WaitForChild("Theme"))

local player = Players.LocalPlayer

local Hud = {}

Hud.Screen = nil :: ScreenGui?

-- Opens the shop on one item's card (set by the Shop controller, which starts
-- after this one).
Hud.OpenShop = nil :: ((key: string) -> ())?

-- Fires when the menu, the top HUD or the screen changes size, so the notices
-- around them can move.
local layoutChanged = Instance.new("BindableEvent")
Hud.LayoutChanged = layoutChanged.Event

-- Where the menu is when it sits top right: its left edge and its bottom, in
-- pixels (below the top bar).
export type MenuBox = { Left: number, Bottom: number }

local menu: Frame
local menuLayout: UIGridLayout
local menuColumns = 2
local menuTopRight = false -- placed top right (phones and small tablets)
local menuButtons: { [string]: GuiObject } = {}
local badges: { [string]: Frame } = {}
local captions: { [string]: TextLabel } = {}

local MENU_CELL = 84
local MENU_GAP = 12
local CASH_WIDTH = 340 -- the cash counter, centred at the top

local TOP_Y = 6
local REBIRTH_Y = 108 -- the rebirth bar's place in the top HUD
local BOOST_ROW = 38 -- how far the boost timer pushes it down
local BOOST_HEIGHT = 34 -- the boost timer's pill
-- The rebirth bar opens the Rebirth window, so on a compact screen (a phone)
-- it is finger-sized.
local rebirthHeight = 62
-- How far down the top HUD reaches (unscaled pixels); grows while a boost shows.
local topContentHeight = REBIRTH_Y + rebirthHeight
-- Room kept under that for another controller's piece (the goals strip),
-- which sits there on screens with the menu on the left.
local extraHeight = 0
-- Room kept under both for a banner in a frame of its own (the event banner),
-- in unscaled pixels: notices then start below it.
local bannerHeight = 0

local function num(name: string): number
	local v = player:GetAttribute(name)
	return if type(v) == "number" then v else 0
end

-- Roblox's own test for a small touch screen (a phone or small tablet), where
-- it starts its player list closed: a touch screen under 700x500, or a screen
-- Roblox calls small that is mainly used by touch (or a gamepad).
local function isSmallTouchScreen(): boolean
	local camera = Workspace.CurrentCamera
	if UserInputService.TouchEnabled and camera and (camera.ViewportSize.X < 700 or camera.ViewportSize.Y < 500) then
		return true
	end
	local ok, small = pcall(function()
		local input = UserInputService.PreferredInput
		return GuiService.ViewportDisplaySize == Enum.DisplaySize.Small
			and (input == Enum.PreferredInput.Touch or input == Enum.PreferredInput.Gamepad)
	end)
	return ok and small == true
end

-- Whether the player mainly plays by touch (a phone or a tablet).
local function usesTouch(): boolean
	local ok, input = pcall(function()
		return UserInputService.PreferredInput
	end)
	if ok and input ~= nil then
		return input == Enum.PreferredInput.Touch
	end
	return UserInputService.TouchEnabled and not UserInputService.MouseEnabled
end

-- Where Roblox's chat window ends (pixels below the top bar) on a screen
-- `height` pixels high. It opens top left and takes every click over its area,
-- even on buttons under it (measured in Studio: about the top 30% of the
-- screen, and 32 px more at most, for both chat systems).
local function chatBottom(height: number): number
	return height * 0.3 + 32
end

-- The menu is as big as its visible buttons, so it can be centred and placed exactly.
local function sizeMenu()
	local shown = 0
	for _, button in menuButtons do
		if button.Visible then
			shown += 1
		end
	end
	if not menuTopRight then
		-- Two columns where they fit between the chat window and the bottom of
		-- the screen (on a touch screen, above its thumbstick area); three
		-- where they don't.
		local height = Components.UsableSize().Y
		local bottom = if usesTouch() then height * 0.8 else height - 14
		local rows = math.ceil(shown / 2)
		local tall = (rows * (MENU_CELL + MENU_GAP) - MENU_GAP) * Components.CurrentScale()
		menuColumns = if chatBottom(height) + tall <= bottom then 2 else 3
	end
	local rows = math.max(1, math.ceil(shown / menuColumns))
	menu.Size =
		UDim2.fromOffset(menuColumns * (MENU_CELL + MENU_GAP) - MENU_GAP, rows * (MENU_CELL + MENU_GAP) - MENU_GAP)
	menuLayout.FillDirectionMaxCells = menuColumns
	-- Windows open beside a menu on the left, not over it.
	Components.ReserveLeft(
		if menuTopRight then 0 else menu.Position.X.Offset + menu.Size.X.Offset * Components.CurrentScale()
	)
	layoutChanged:Fire()
end

-- The side menu sits on the left. On a phone a touch anywhere in the lower two
-- thirds of the left 40% of the screen starts the movement thumbstick, and the
-- menu would cover much of that, so there it goes top right (above the jump
-- button). Bigger screens keep it on the left: Roblox's player list opens top
-- right there, and the menu covers only a small part of the thumbstick area.
-- Roblox's chat window opens top left and takes clicks over its whole area,
-- so there the menu starts below it: at the bottom on a computer or console,
-- and just under the chat on a big touch tablet (thumbstick bottom left).
-- Roblox lays its player list out once per session, so this runs once too
-- (or once more, if the first time was before the screen's size was known).
local menuPlacedForScreen = false

local function placeMenu()
	menuPlacedForScreen = Components.ScreenKnown()
	if isSmallTouchScreen() then
		-- Two short rows, well above the jump button, if they fit beside the
		-- cash counter; on narrower phones, rows of three. (The width is our
		-- ScreenGui's: on a phone with a notch that is less than the screen's.)
		local width = Components.UsableSize().X
		local s = Components.CurrentScale()
		local room = width / 2 - (CASH_WIDTH / 2 + 8) * s - 14
		menuColumns = if (4 * (MENU_CELL + MENU_GAP) - MENU_GAP) * s <= room then 4 else 3
		menuTopRight = true
		menu.AnchorPoint = Vector2.new(1, 0)
		menu.Position = UDim2.new(1, -14, 0, 4)
	else
		menuTopRight = false
		if usesTouch() then
			menu.AnchorPoint = Vector2.new(0, 0)
			menu.Position = UDim2.new(0, 14, 0.3, 32) -- (see chatBottom)
		else
			menu.AnchorPoint = Vector2.new(0, 1)
			menu.Position = UDim2.new(0, 14, 1, -14)
		end
	end
	sizeMenu()
end

-- Adds a big square button to the left-hand menu.
function Hud.AddMenuButton(key: string, icon: string, caption: string, color: Color3, order: number, onClick: () -> ())
	local button = Components.Button({
		Parent = menu,
		Name = key,
		Text = "",
		Size = UDim2.fromOffset(MENU_CELL, MENU_CELL),
		Color = color,
		OnClick = onClick,
	})
	button.LayoutOrder = order
	menuButtons[key] = button
	sizeMenu()
	Components.Label({
		Parent = button,
		Name = "Icon",
		Text = icon,
		Size = UDim2.new(1, 0, 0.66, 0),
		TextSize = 40,
	})
	captions[key] = Components.Label({
		Parent = button,
		Name = "Caption",
		Text = caption,
		Size = UDim2.new(1, 0, 0.34, 0),
		Position = UDim2.fromScale(0, 0.64),
		TextSize = 18,
	})
	local badge = Instance.new("Frame")
	badge.Name = "Badge"
	badge.Size = UDim2.fromOffset(30, 30)
	badge.Position = UDim2.new(1, 6, 0, -6)
	badge.AnchorPoint = Vector2.new(1, 0)
	badge.BackgroundColor3 = Theme.Colors.Red
	badge.Visible = false
	badge.ZIndex = 5
	Components.Corner(badge, 15)
	Components.Stroke(badge, 2)
	Components.Label({ Parent = badge, Text = "!", Size = UDim2.fromScale(1, 1), TextSize = 22, ZIndex = 6 })
	badge.Parent = button
	badges[key] = badge
end

-- Screen Y (pixels below the top bar) where the top HUD ends, so other UI can sit under it.
function Hud.TopBottom(): number
	return TOP_Y + (topContentHeight + extraHeight + bannerHeight) * Components.CurrentScale()
end

-- Screen Y where a banner under the top HUD goes (see Hud.SetBannerHeight):
-- below the piece Hud.ReserveBelowTop keeps room for.
function Hud.BannerTop(): number
	return TOP_Y + (topContentHeight + extraHeight) * Components.CurrentScale()
end

-- Keeps `height` (unscaled pixels) free under the top HUD for a piece placed
-- there by another controller: notices then start below it.
function Hud.ReserveBelowTop(height: number)
	if extraHeight ~= height then
		extraHeight = height
		layoutChanged:Fire()
	end
end

-- Whether the menu sits top right (phones and small tablets), which leaves
-- the top left corner free.
function Hud.MenuIsTopRight(): boolean
	return menuTopRight
end

-- Whether the top left corner is free for our own interface: the menu is not
-- there, and Roblox's chat window, which opens top left and takes every tap
-- over its area, starts closed. Roblox starts chat closed on a small touch
-- screen only (a phone: under 700x500); on a tablet it starts open.
function Hud.TopLeftIsFree(): boolean
	local camera = Workspace.CurrentCamera
	return menuTopRight
		and UserInputService.TouchEnabled
		and camera ~= nil
		and (camera.ViewportSize.X < 700 or camera.ViewportSize.Y < 500)
end

-- Keeps `height` unscaled pixels free under the top HUD for a banner (0 = none).
function Hud.SetBannerHeight(height: number)
	if bannerHeight ~= height then
		bannerHeight = height
		layoutChanged:Fire()
	end
end

-- Where the menu is when it sits top right (phones and small tablets), for UI
-- that must keep clear of it. Nil when it is on the left.
function Hud.MenuBox(): MenuBox?
	if not menuTopRight then
		return nil
	end
	local s = Components.CurrentScale()
	local width = Components.UsableSize().X
	return {
		Left = width + menu.Position.X.Offset - menu.Size.X.Offset * s,
		Bottom = menu.Position.Y.Offset + menu.Size.Y.Offset * s,
	}
end

-- Changes the small text under a menu button (for example a countdown).
function Hud.SetCaption(key: string, text: string)
	local caption = captions[key]
	if caption and caption.Text ~= text then
		Components.SetText(caption, text)
	end
end

-- Shows or hides a menu button; the menu grows or shrinks to fit.
function Hud.ShowMenuButton(key: string, visible: boolean)
	local button = menuButtons[key]
	if button and button.Visible ~= visible then
		button.Visible = visible
		sizeMenu()
	end
end

function Hud.SetBadge(key: string, visible: boolean)
	local badge = badges[key]
	if badge then
		badge.Visible = visible
	end
end

function Hud.Start()
	local screen = Instance.new("ScreenGui")
	screen.Name = "HUD"
	screen.ResetOnSpawn = false
	screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	-- Above Roblox's touch controls (its TouchGui has DisplayOrder 0): on a
	-- phone the jump button lies over the right of our windows, and would
	-- take the taps on what is under it.
	screen.DisplayOrder = 1
	screen.Parent = player:WaitForChild("PlayerGui")
	Hud.Screen = screen
	-- The interface is built for the screen (compact or not, the menu's
	-- place), so wait until Roblox knows the screen's size: nothing could be
	-- shown before that anyway. When the scripts start, the camera's viewport
	-- can still be 1x1, and the new ScreenGui then reports a placeholder size
	-- (800x600, say) that makes every touch screen look like a phone. The
	-- viewport is the truth: wait for it, and then for the ScreenGui to get
	-- its own size from it. Not for ever, though: after 10 seconds the
	-- interface is built with what is known, and put right when the size comes.
	local placeholder = screen.AbsoluteSize
	local early = not Components.ScreenKnown()
	for _ = 1, 600 do
		if Components.ScreenKnown() then
			break
		end
		RunService.RenderStepped:Wait()
	end
	-- (At least one frame for the new ScreenGui; longer, up to half a second,
	-- while it still reports what it did before the viewport was known.)
	for frame = 1, 30 do
		local size = screen.AbsoluteSize
		local view = Workspace.CurrentCamera and Workspace.CurrentCamera.ViewportSize
		local fits = size.X > 1 and size.Y > 1 and (view == nil or (size.X <= view.X + 1 and size.Y <= view.Y + 1))
		if frame > 1 and fits and not (early and size == placeholder) then
			break
		end
		RunService.RenderStepped:Wait()
	end
	-- Everything scales with the screen, so a new screen size is a new layout.
	-- The size to follow is the ScreenGui's, not the camera's viewport: on a
	-- phone with a notch Roblox keeps the ScreenGui inside the safe area.
	local function onScreenChanged()
		if menu and not menuPlacedForScreen and Components.ScreenKnown() then
			placeMenu() -- (it was placed before the screen's size was known)
		elseif menu then
			sizeMenu() -- (its size on screen follows the scale; fires LayoutChanged)
		else
			layoutChanged:Fire()
		end
	end
	Components.UseScreen(screen):Connect(onScreenChanged)
	if Workspace.CurrentCamera then
		Workspace.CurrentCamera:GetPropertyChangedSignal("ViewportSize"):Connect(onScreenChanged)
	end
	if Components.IsCompact() then
		rebirthHeight = Components.TouchButton
		topContentHeight = REBIRTH_Y + rebirthHeight
	end

	-- Top centre: cash + income.
	local top = Instance.new("Frame")
	top.Name = "Top"
	top.BackgroundTransparency = 1
	top.AnchorPoint = Vector2.new(0.5, 0)
	top.Position = UDim2.new(0.5, 0, 0, TOP_Y)
	top.Size = UDim2.fromOffset(360, 210)
	top.Parent = screen
	Components.AutoScale(top)

	local cashPill = Instance.new("Frame")
	cashPill.Name = "Cash"
	cashPill.AnchorPoint = Vector2.new(0.5, 0)
	cashPill.Position = UDim2.fromScale(0.5, 0)
	cashPill.Size = UDim2.fromOffset(CASH_WIDTH, 66)
	cashPill.BackgroundColor3 = Color3.new(1, 1, 1)
	Components.Corner(cashPill, 33)
	Components.Stroke(cashPill, 4)
	Components.Gradient(cashPill, Theme.Colors.Green, Theme.Colors.GreenDark)
	cashPill.Parent = top
	Components.Label({
		Parent = cashPill,
		Text = "💰",
		Size = UDim2.fromOffset(60, 66),
		Position = UDim2.fromOffset(8, 0),
		TextSize = 40,
	})
	local cashLabel = Components.Label({
		Parent = cashPill,
		Name = "Amount",
		Text = "$0",
		Size = UDim2.new(1, -80, 1, 0),
		Position = UDim2.fromOffset(66, 0),
		TextSize = 46,
		XAlign = Enum.TextXAlignment.Left,
	})

	local incomePill = Instance.new("Frame")
	incomePill.Name = "Income"
	incomePill.AnchorPoint = Vector2.new(0.5, 0)
	incomePill.Position = UDim2.new(0.5, 0, 0, 70)
	incomePill.Size = UDim2.fromOffset(250, 34)
	incomePill.BackgroundColor3 = Theme.Colors.Outline
	incomePill.BackgroundTransparency = 0.25
	Components.Corner(incomePill, 17)
	incomePill.Parent = top
	local incomeLabel = Components.Label({
		Parent = incomePill,
		Text = "+$0/s",
		Size = UDim2.fromScale(1, 1),
		TextSize = 24,
		Color = Theme.Colors.Money,
	})

	-- The boost timer. Tapping it opens the shop on the 2x Boost (only the
	-- shop: buying still takes a tap on its price there).
	local boostProduct = Config.Products.Boost30
	-- The button is the area that takes the tap; the gold pill is drawn in
	-- it. On a compact screen (a phone) a pill 34 high is too small for a
	-- finger, and a taller one would push the HUD further down a short screen,
	-- so there the tap area reaches up over the income above it as well.
	local boostReach = if Components.IsCompact() then Components.TouchButton - BOOST_HEIGHT else 0
	local boostPill = Instance.new("TextButton")
	boostPill.Name = "Boost"
	boostPill.AutoButtonColor = false
	boostPill.Text = ""
	boostPill.AnchorPoint = Vector2.new(0.5, 0)
	boostPill.Position = UDim2.new(0.5, 0, 0, REBIRTH_Y - boostReach)
	boostPill.Size = UDim2.fromOffset(270, BOOST_HEIGHT + boostReach)
	boostPill.BackgroundTransparency = 1
	boostPill.Visible = false
	boostPill.ZIndex = 2 -- over the income, where it reaches that
	boostPill.Parent = top
	local boostFace = Instance.new("Frame")
	boostFace.Name = "Pill"
	boostFace.Position = UDim2.fromOffset(0, boostReach)
	boostFace.Size = UDim2.new(1, 0, 0, BOOST_HEIGHT)
	boostFace.BackgroundColor3 = Color3.new(1, 1, 1)
	Components.Corner(boostFace, 17)
	Components.Stroke(boostFace, 3)
	Components.Gradient(boostFace, Theme.Colors.Gold, Theme.Colors.GoldDark)
	boostFace.Parent = boostPill
	local boostLabel = Components.Label({
		Parent = boostFace,
		Text = "🚀 2x CASH",
		Size = UDim2.new(1, -20, 0, BOOST_HEIGHT),
		Position = UDim2.fromOffset(10, 0),
		TextSize = 22,
		Fit = true, -- "2x CASH 1h 59m" is long
	})
	boostPill.Activated:Connect(function()
		local open = Hud.OpenShop
		if open and boostProduct.Id ~= 0 then
			local click = Components.OnClick
			if click then
				click()
			end
			open("Boost30")
		end
	end)
	-- Once a visit, and not in its first minutes, the timer says it can be
	-- tapped for more as the boost runs out.
	local startedAt = os.clock()
	local boostHint = "none" -- then "showing", then "shown"

	-- Rebirth progress, under the cash (the top-right corner belongs to Roblox's player list).
	local rebirthBox = Instance.new("TextButton")
	rebirthBox.Name = "RebirthProgress"
	rebirthBox.AutoButtonColor = false
	rebirthBox.Text = ""
	rebirthBox.AnchorPoint = Vector2.new(0.5, 0)
	rebirthBox.Position = UDim2.new(0.5, 0, 0, REBIRTH_Y)
	rebirthBox.Size = UDim2.fromOffset(270, rebirthHeight)
	rebirthBox.BackgroundColor3 = Theme.Colors.Outline
	rebirthBox.BackgroundTransparency = 0.2
	Components.Corner(rebirthBox, 14)
	Components.Stroke(rebirthBox, 3)
	rebirthBox.Parent = top
	local rebirthTitle = Components.Label({
		Parent = rebirthBox,
		Text = "♻️ Next rebirth",
		Size = UDim2.new(1, -16, 0, 26),
		Position = UDim2.fromOffset(8, 4),
		TextSize = 20,
	})
	local barBack = Instance.new("Frame")
	barBack.Name = "Bar"
	barBack.Position = UDim2.fromOffset(10, 34)
	barBack.Size = UDim2.new(1, -20, 0, rebirthHeight - 44)
	barBack.BackgroundColor3 = Color3.fromRGB(70, 60, 110)
	Components.Corner(barBack, 9)
	barBack.Parent = rebirthBox
	local barFill = Instance.new("Frame")
	barFill.Name = "Fill"
	barFill.Size = UDim2.fromScale(0, 1)
	barFill.BackgroundColor3 = Theme.Colors.Purple
	Components.Corner(barFill, 9)
	barFill.Parent = barBack
	local barText = Components.Label({
		Parent = barBack,
		Text = "0%",
		Size = UDim2.fromScale(1, 1),
		TextSize = if rebirthHeight > 62 then 20 else 17,
		ZIndex = 2,
	})

	-- Side menu: two columns, or two rows on a phone (see placeMenu).
	menu = Instance.new("Frame")
	menu.Name = "Menu"
	menu.BackgroundTransparency = 1
	menu.Parent = screen
	menuLayout = Instance.new("UIGridLayout")
	menuLayout.CellSize = UDim2.fromOffset(MENU_CELL, MENU_CELL)
	menuLayout.CellPadding = UDim2.fromOffset(MENU_GAP, MENU_GAP)
	menuLayout.SortOrder = Enum.SortOrder.LayoutOrder
	menuLayout.Parent = menu
	local screenKnown = Components.ScreenKnown
	placeMenu()
	if not screenKnown() then
		-- Right after joining the screen size can still be unknown: decide once it is.
		local waitForScreen: RBXScriptConnection? = nil
		waitForScreen = RunService.RenderStepped:Connect(function()
			if screenKnown() and waitForScreen then
				waitForScreen:Disconnect()
				waitForScreen = nil
				placeMenu()
			end
		end)
	end
	Components.AutoScale(menu)

	Hud.RebirthButton = rebirthBox

	-- Players on a touch screen tap; they don't click.
	local readyText = if usesTouch() then "REBIRTH READY! (tap)" else "REBIRTH READY! (click)"

	-- Smoothly count the cash display up/down to the real value. This runs
	-- every frame, so each label is formatted and written only when the number
	-- behind it has changed: on most frames nothing has.
	local shownCash = num("Cash")
	local pulse = 0
	local drawnCash: number? = nil
	local drawnIncome: number? = nil
	local drawnBoost: number? = nil
	local drawnHint: string? = nil
	-- The rebirth bar shows cash against the price; -1 stands for "ready".
	local drawnPercent: number? = nil
	local drawnPrice: number? = nil
	local drawnRebirths: number? = nil
	local drawnBarCash: number? = nil
	local drawnBarPrice: number? = nil
	-- Until the save has loaded the factory is empty and the cash reads $0,
	-- which looks like lost progress (Roblox can take over a minute when its
	-- data stores are slow). Say what is going on.
	local loading = Instance.new("Frame")
	loading.Name = "Loading"
	loading.AnchorPoint = Vector2.new(0.5, 0.5)
	loading.Position = UDim2.fromScale(0.5, 0.45)
	loading.Size = UDim2.fromOffset(420, 64)
	loading.BackgroundColor3 = Theme.Colors.Outline
	loading.BackgroundTransparency = 0.2
	loading.Visible = false
	Components.Corner(loading, 20)
	Components.AutoScale(loading)
	Components.Label({
		Parent = loading,
		Text = "⏳ Loading your factory...",
		Size = UDim2.new(1, -24, 1, 0),
		Position = UDim2.fromOffset(12, 0),
		TextSize = 28,
		Fit = true,
	})
	loading.Parent = screen
	local function showLoading()
		loading.Visible = player:GetAttribute("DataLoaded") ~= true
	end
	player:GetAttributeChangedSignal("DataLoaded"):Connect(showLoading)
	showLoading()

	RunService.RenderStepped:Connect(function(dt)
		local target = num("Cash")
		local diff = target - shownCash
		if math.abs(diff) < 1 then
			shownCash = target
		else
			shownCash += diff * math.min(1, dt * 10)
		end
		if shownCash ~= drawnCash then
			drawnCash = shownCash
			Components.SetText(cashLabel, Format.Money(shownCash))
		end

		local income = num("Income")
		if income ~= drawnIncome then
			drawnIncome = income
			Components.SetText(incomeLabel, "+" .. Format.Money(income) .. "/s")
		end

		local boost = num("BoostSeconds")
		local boosted = boost > 0
		if boostPill.Visible ~= boosted then
			boostPill.Visible = boosted
			-- Make room for the boost timer above the rebirth bar.
			local y = if boosted then REBIRTH_Y + BOOST_ROW else REBIRTH_Y
			rebirthBox.Position = UDim2.new(0.5, 0, 0, y)
			topContentHeight = y + rebirthHeight
			layoutChanged:Fire()
		end
		if boosted then
			local offers = Config.Offers
			if
				boostHint == "none"
				and boost <= offers.BoostHintSeconds
				and boostProduct.Id ~= 0
				and os.clock() - startedAt >= offers.MinMinutesPlayed * 60
			then
				boostHint = "showing"
			elseif boostHint == "showing" and boost > offers.BoostHintSeconds then
				boostHint = "shown" -- more boost time arrived
			end
			if boost ~= drawnBoost or boostHint ~= drawnHint then
				drawnBoost, drawnHint = boost, boostHint
				if boostHint == "showing" then
					Components.SetText(boostLabel, "🚀 " .. Format.Time(boost) .. " left. Tap for more!")
				else
					Components.SetText(boostLabel, "🚀 2x CASH " .. Format.Time(boost))
				end
			end
		elseif boostHint == "showing" then
			boostHint = "shown"
		end

		local price = num("RebirthPrice")
		local progress = if price > 0 then math.clamp(target / price, 0, 1) else 0
		local ready = progress >= 1
		local percent = if ready then -1 else math.floor(progress * 100)
		local rebirths = num("Rebirths")
		if target ~= drawnBarCash or price ~= drawnBarPrice then
			drawnBarCash, drawnBarPrice = target, price
			barFill.Size = UDim2.fromScale(progress, 1)
		end
		if percent ~= drawnPercent or price ~= drawnPrice or rebirths ~= drawnRebirths then
			drawnPercent, drawnPrice, drawnRebirths = percent, price, rebirths
			if ready then
				Components.SetText(barText, readyText)
				Components.SetText(rebirthTitle, "♻️ Rebirth " .. tostring(rebirths + 1))
			else
				barFill.BackgroundColor3 = Theme.Colors.Purple
				Components.SetText(barText, string.format("%d%%  (%s)", percent, Format.Money(price)))
				Components.SetText(rebirthTitle, "♻️ Next rebirth")
			end
		end
		if ready then
			-- The full bar pulses between gold and green until it is clicked.
			pulse += dt * 4
			local glow = (math.sin(pulse) + 1) / 2
			barFill.BackgroundColor3 = Theme.Colors.Gold:Lerp(Theme.Colors.Green, glow)
		end
	end)

	-- Little bounce whenever cash goes up a lot.
	local lastCash = num("Cash")
	local cashScale = Instance.new("UIScale")
	cashScale.Parent = cashPill
	player:GetAttributeChangedSignal("Cash"):Connect(function()
		local now = num("Cash")
		if now > lastCash * 1.02 + 5 then
			cashScale.Scale = 1.08
			TweenService:Create(cashScale, TweenInfo.new(0.25, Enum.EasingStyle.Back), { Scale = 1 }):Play()
		end
		lastCash = now
	end)
end

Hud.RebirthButton = nil :: TextButton?

return Hud
