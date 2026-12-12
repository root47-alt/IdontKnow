--!strict
-- Toasts, server announcements, cash pop-ups, welcome-back and rebirth celebrations.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TextService = game:GetService("TextService")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Format = require(Shared:WaitForChild("Format"))
local Net = require(Shared:WaitForChild("Net"))

local UI = script.Parent.Parent:WaitForChild("UI")
local Components = require(UI:WaitForChild("Components"))
local Theme = require(UI:WaitForChild("Theme"))
local Hud = require(script.Parent:WaitForChild("Hud"))
local Sound = require(script.Parent:WaitForChild("Sound"))

local player = Players.LocalPlayer

local Notify = {}

local screen: ScreenGui
local toastList: Frame
local toastLayout: UIListLayout
local announceList: Frame
local toastCount = 0

local KIND_COLORS: { [string]: Color3 } = {
	info = Theme.Colors.Blue,
	success = Theme.Colors.Green,
	error = Theme.Colors.Red,
	reward = Theme.Colors.Gold,
}

local function fadeOutAndDestroy(frame: Frame, delaySeconds: number)
	task.delay(delaySeconds, function()
		if not frame.Parent then
			return
		end
		local info = TweenInfo.new(0.35)
		TweenService:Create(frame, info, { BackgroundTransparency = 1 }):Play()
		for _, d in frame:GetDescendants() do
			if d:IsA("TextLabel") then
				TweenService:Create(d, info, { TextTransparency = 1 }):Play()
			elseif d:IsA("Frame") then
				TweenService:Create(d, info, { BackgroundTransparency = 1 }):Play()
			elseif d:IsA("UIStroke") then
				TweenService:Create(d, info, { Transparency = 1 }):Play()
			end
		end
		task.wait(0.4)
		frame:Destroy()
	end)
end

-- Announcements go just under the top HUD and toasts at the bottom, centred.
-- On a compact screen (a phone) an open window fills the screen, and toasts at
-- the bottom would cover its bottom row: its buttons, mostly. While a window is
-- open there, toasts go on the window's title bar instead, left of its close
-- button, and announcements wait out of sight.
-- On phones the menu sits top right. Toasts stack up from the bottom and can
-- grow tall, so there they always keep clear of it; announcements do when it
-- reaches down beside them. A list keeping clear of the menu stays centred
-- (narrowed) if that costs little width, or else is centred in the space left
-- of the menu.
local ANNOUNCE_WIDTH = 620
local ANNOUNCE_HEIGHT = 44
local ANNOUNCE_GAP = 6
local TOAST_WIDTH = 560
local TOAST_HEIGHT = 54 -- a one-line toast
local TOAST_TEXT_SIZE = 22
local TOAST_TEXT_INSET = 44 -- the colour bar and margins beside the text
local TOAST_GAP = 8
local MAX_TOASTS = 4

local function placeList(list: Frame, width: number, height: number, y: UDim, avoidMenu: boolean)
	local box = if avoidMenu then Hud.MenuBox() else nil
	local xScale, xOffset, w = 0.5, 0, width
	if box then
		local s = Components.CurrentScale()
		local free = box.Left - 8 -- the list ends left of this
		local centred = 2 * (free - Components.UsableSize().X / 2) / s
		if centred >= 0.85 * width then
			w = math.min(width, centred)
		else
			xScale, xOffset = 0, free / 2
			w = math.min(width, math.max(200, (free - 8) / s))
		end
	end
	list.Position = UDim2.new(xScale, xOffset, y.Scale, y.Offset)
	list.Size = UDim2.fromOffset(w, height)
end

local TITLE_BAR_INSET = 6 -- between a toast on a window's title bar and the bar's edges

-- The open window that toasts must keep off (compact screens only).
local function windowUnderToasts(): Components.PanelBox?
	return if Components.IsCompact() then Components.OpenPanelBox() else nil
end

local function placeNotices()
	local top = Hud.TopBottom() + 8
	local box = Hud.MenuBox()
	placeList(announceList, ANNOUNCE_WIDTH, 200, UDim.new(0, top), box ~= nil and box.Bottom > top)
	local window = windowUnderToasts()
	announceList.Visible = window == nil
	if window then
		local s = Components.CurrentScale()
		local inset = TITLE_BAR_INSET * s
		local left, right = window.Left + inset, window.CloseLeft - inset
		toastList.AnchorPoint = Vector2.new(0.5, 0)
		toastLayout.VerticalAlignment = Enum.VerticalAlignment.Top
		toastList.Position = UDim2.fromOffset((left + right) / 2, math.max(0, window.Top + inset))
		toastList.Size = UDim2.fromOffset(math.min(TOAST_WIDTH, math.max(200, (right - left) / s)), 300)
	else
		toastList.AnchorPoint = Vector2.new(0.5, 1)
		toastLayout.VerticalAlignment = Enum.VerticalAlignment.Bottom
		placeList(toastList, TOAST_WIDTH, 300, UDim.new(1, -24), box ~= nil)
	end
end

-- How tall the toast stack can be (before scaling): from its bottom margin up
-- to the top HUD, or to the announcements on screen under it. On short phone
-- screens older toasts make way so the stack stays off those.
local function toastRoom(): number
	local window = windowUnderToasts()
	if window then
		-- On a window's title bar: what fits on the bar (the newest toast always shows).
		return (window.HeaderBottom - window.Top) / Components.CurrentScale() - 2 * TITLE_BAR_INSET
	end
	local room = (Components.UsableSize().Y - 24 - (Hud.TopBottom() + 8)) / Components.CurrentScale()
	local announcements = 0
	for _, child in announceList:GetChildren() do
		if child:IsA("Frame") then
			announcements += 1
		end
	end
	if announcements > 0 then
		room -= announcements * ANNOUNCE_HEIGHT + (announcements - 1) * ANNOUNCE_GAP + TOAST_GAP
	end
	return room
end

-- How tall a toast with this text is (before scaling): taller when it wraps.
local function toastHeight(text: string): number
	local width = math.max(1, toastList.Size.X.Offset - TOAST_TEXT_INSET)
	local bounds = TextService:GetTextSize(text, TOAST_TEXT_SIZE, Theme.Font, Vector2.new(width, 10000))
	return math.max(TOAST_HEIGHT, math.ceil(bounds.Y) + 16)
end

-- Sizes each toast for its text at the list's width, then keeps the newest
-- toasts that fit (always the newest one, at most MAX_TOASTS). Runs for a new
-- toast and whenever the layout around the stack changes.
local function fitToasts()
	local toasts: { Frame } = {}
	for _, child in toastList:GetChildren() do
		if child:IsA("Frame") then
			table.insert(toasts, child)
		end
	end
	table.sort(toasts, function(a: Frame, b: Frame): boolean
		return a.LayoutOrder > b.LayoutOrder
	end)
	local room = toastRoom()
	local used = 0
	for i, toast in toasts do
		local label = toast:FindFirstChild("Label")
		if label and label:IsA("TextLabel") then
			local height = toastHeight(label.Text)
			toast.Size = UDim2.new(1, 0, 0, height)
			label.Size = UDim2.new(1, -TOAST_TEXT_INSET, 0, height)
		end
		used += toast.Size.Y.Offset + (if i > 1 then TOAST_GAP else 0)
		if i > 1 and (i > MAX_TOASTS or used > room) then
			for j = i, #toasts do
				toasts[j]:Destroy()
			end
			break
		end
	end
end

-- `translate`: false if the text names a player.
function Notify.Toast(text: string, kind: string?, translate: boolean?)
	local k = kind or "info"
	local color = KIND_COLORS[k] or Theme.Colors.Blue
	toastCount += 1
	local frame = Instance.new("Frame")
	frame.Name = "Toast"
	frame.LayoutOrder = toastCount
	-- AutomaticSize too, in case the text needs more room than measured.
	frame.AutomaticSize = Enum.AutomaticSize.Y
	frame.BackgroundColor3 = Theme.Colors.Outline
	frame.BackgroundTransparency = 0.15
	Components.Corner(frame, 14)
	Components.Stroke(frame, 3, color)
	local bar = Instance.new("Frame")
	bar.Name = "Bar"
	bar.Size = UDim2.new(0, 10, 1, -16)
	bar.Position = UDim2.fromOffset(10, 8)
	bar.BackgroundColor3 = color
	Components.Corner(bar, 5)
	bar.Parent = frame
	local label = Components.Label({
		Parent = frame,
		Name = "Label",
		Text = text,
		Size = UDim2.new(1, -TOAST_TEXT_INSET, 0, TOAST_HEIGHT),
		Position = UDim2.fromOffset(30, 0),
		TextSize = TOAST_TEXT_SIZE,
		XAlign = Enum.TextXAlignment.Left,
		Wrapped = true,
	})
	label.AutomaticSize = Enum.AutomaticSize.Y
	if translate == false then
		label.AutoLocalize = false
	end
	placeNotices()
	frame.Parent = toastList
	fitToasts()
	if k == "error" then
		Sound.Play("Error")
	elseif k == "reward" then
		Sound.Play("Reward")
	end
	-- Longer messages stay up longer so there is time to read them.
	local minimum = if k == "error" then 2.5 else 3.5
	fadeOutAndDestroy(frame, math.clamp(#text / 20, minimum, 8))
end

function Notify.Announce(text: string)
	local frame = Instance.new("Frame")
	frame.Name = "Announcement"
	frame.Size = UDim2.new(1, 0, 0, ANNOUNCE_HEIGHT)
	frame.BackgroundColor3 = Theme.Colors.Purple
	frame.BackgroundTransparency = 0.1
	Components.Corner(frame, 12)
	Components.Stroke(frame, 3)
	local label = Components.Label({
		Parent = frame,
		Text = text,
		Size = UDim2.new(1, -20, 1, 0),
		Position = UDim2.fromOffset(10, 0),
		TextSize = 22,
	})
	label.AutoLocalize = false -- (announcements name a player)
	placeNotices()
	frame.Parent = announceList
	local count = 0
	for _, child in announceList:GetChildren() do
		if child:IsA("Frame") then
			count += 1
		end
	end
	if count > 3 then
		local first = announceList:FindFirstChildOfClass("Frame")
		if first then
			first:Destroy()
		end
	end
	fadeOutAndDestroy(frame, 5)
end

-- `quiet`: a smaller pop-up, for cash that keeps coming in while the player
-- stands on the collect pad.
function Notify.CashPopup(amount: number, quiet: boolean?)
	local label = Components.Label({
		Parent = screen,
		Text = "+" .. Format.Money(amount),
		Size = UDim2.fromOffset(400, 80),
		Position = UDim2.fromScale(0.5, 0.62),
		AnchorPoint = Vector2.new(0.5, 0.5),
		TextSize = if quiet then 36 else 64,
		Color = Theme.Colors.Money,
		ZIndex = 30,
	})
	Components.TextStroke(label, 4)
	Components.AutoScale(label, { Static = true })
	local info = TweenInfo.new(1.1, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	TweenService:Create(label, info, { Position = UDim2.fromScale(0.5, 0.45), TextTransparency = 1 }):Play()
	local stroke = label:FindFirstChildOfClass("UIStroke")
	if stroke then
		TweenService:Create(stroke, info, { Transparency = 1 }):Play()
	end
	task.delay(1.2, function()
		label:Destroy()
	end)
end

-- Modal message with one button.
export type PopupExtra = {
	Text: string,
	OnClick: () -> (),
}

-- `extra`: a second, smaller button above the main one (the pop-up grows to
-- hold it). Either button closes the pop-up.
-- Pop-ups on screen now, and a signal for when the last one closes: a window
-- that opens by itself (the daily reward) waits for that.
-- Set by the Menus controller (which requires this one): called right before
-- "Welcome back!" shows.
Notify.BeforeWelcome = nil :: (() -> ())?

local popups: { Frame } = {}
local popupClosed = Instance.new("BindableEvent")
Notify.PopupClosed = popupClosed.Event

function Notify.PopupShowing(): boolean
	for i = #popups, 1, -1 do
		if popups[i].Parent == nil then
			table.remove(popups, i)
		end
	end
	return #popups > 0
end

function Notify.Popup(title: string, body: string, buttonText: string?, extra: PopupExtra?)
	local more = if extra then 80 else 0 -- room for a longer text and the second button
	-- On a compact screen (a phone) a taller pop-up would be shrunk to fit,
	-- and its buttons with it: there it is wider instead, with the two
	-- buttons side by side, both finger-sized.
	local wide = extra ~= nil and Components.IsCompact()
	local width = if wide then 720 else 520
	local buttonHeight = if wide then Components.TouchButton else 64
	if wide then
		more = buttonHeight - 64
	end
	local frame = Instance.new("Frame")
	local function close()
		frame:Destroy()
		if not Notify.PopupShowing() then
			popupClosed:Fire()
		end
	end
	frame.Name = "Popup"
	frame.AnchorPoint = Vector2.new(0.5, 0.5)
	frame.Position = UDim2.fromScale(0.5, 0.5)
	frame.Size = UDim2.fromOffset(width, 300 + more)
	frame.BackgroundColor3 = Theme.Colors.Panel
	frame.Active = true
	frame.ZIndex = 40
	Components.Corner(frame, 22)
	Components.Stroke(frame, 4)
	Components.AutoScale(frame, { Fit = Vector2.new(width, 300 + more) })
	-- A click on the pop-up must not reach a button behind it (the goals
	-- strip, the menu): an invisible button under its content takes it, as
	-- in a window (see Components.Panel).
	local sink = Instance.new("TextButton")
	sink.Name = "Sink"
	sink.Text = ""
	sink.AutoButtonColor = false
	sink.Selectable = false
	sink.BackgroundTransparency = 1
	sink.Size = UDim2.fromScale(1, 1)
	sink.ZIndex = 40
	sink.Parent = frame
	local header = Instance.new("Frame")
	header.Size = UDim2.new(1, 0, 0, 70)
	header.BackgroundColor3 = Color3.new(1, 1, 1)
	header.ZIndex = 41
	Components.Corner(header, 22)
	Components.Gradient(header, Theme.Colors.Gold, Theme.Colors.GoldDark)
	header.Parent = frame
	Components.Label({ Parent = header, Text = title, Size = UDim2.fromScale(1, 1), TextSize = 38, ZIndex = 42 })
	Components.Label({
		Parent = frame,
		Text = body,
		Size = UDim2.new(1, -40, 0, if extra and not wide then 156 else 130),
		Position = UDim2.fromOffset(20, 80),
		TextSize = 26,
		Color = Theme.Colors.TextDark,
		Wrapped = true,
		ZIndex = 41,
		Fit = extra ~= nil,
	})
	if extra then
		Components.Button({
			Parent = frame,
			Name = "Extra",
			Text = extra.Text,
			Size = if wide then UDim2.fromOffset(340, buttonHeight) else UDim2.fromOffset(320, 48),
			Position = if wide then UDim2.new(0.5, -8, 1, -16) else UDim2.new(0.5, 0, 1, -94),
			AnchorPoint = Vector2.new(if wide then 1 else 0.5, 1),
			Color = Theme.Colors.Purple,
			TextSize = 24,
			ZIndex = 42,
			OnClick = function()
				extra.OnClick() -- (first: a window it opens is up before PopupClosed fires)
				close()
			end,
		})
	end
	Components.Button({
		Parent = frame,
		Text = buttonText or "Awesome!",
		Size = UDim2.fromOffset(if wide then 300 else 240, buttonHeight),
		Position = if wide then UDim2.new(0.5, 8, 1, -16) else UDim2.new(0.5, 0, 1, -20),
		AnchorPoint = Vector2.new(if wide then 0 else 0.5, 1),
		Color = Theme.Colors.Green,
		TextSize = 30,
		ZIndex = 42,
		OnClick = close,
	})
	table.insert(popups, frame)
	frame.Parent = screen
	Components.Pop(frame, 0.7, 0.25)
end

-- Confetti + big title (used for rebirths).
function Notify.Celebrate(title: string, subtitle: string)
	Sound.Play("Rebirth")
	local colors = {
		Theme.Colors.Green,
		Theme.Colors.Pink,
		Theme.Colors.Gold,
		Theme.Colors.Blue,
		Theme.Colors.Purple,
	}
	local holder = Instance.new("Frame")
	holder.Name = "Confetti"
	holder.BackgroundTransparency = 1
	holder.Size = UDim2.fromScale(1, 1)
	holder.ZIndex = 50
	holder.Parent = screen
	for i = 1, 70 do
		local piece = Instance.new("Frame")
		piece.Size = UDim2.fromOffset(math.random(8, 16), math.random(12, 22))
		piece.Position = UDim2.new(math.random(), 0, -0.05, -math.random(0, 200))
		piece.Rotation = math.random(0, 360)
		piece.BackgroundColor3 = colors[(i % #colors) + 1]
		piece.BorderSizePixel = 0
		piece.ZIndex = 50
		piece.Parent = holder
		local fall = TweenInfo.new(math.random(18, 30) / 10, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
		TweenService:Create(piece, fall, {
			Position = UDim2.new(piece.Position.X.Scale + (math.random() - 0.5) * 0.2, 0, 1.1, 0),
			Rotation = piece.Rotation + math.random(-360, 360),
		}):Play()
	end
	local big = Components.Label({
		Parent = holder,
		Text = title,
		Size = UDim2.fromOffset(900, 110),
		Position = UDim2.fromScale(0.5, 0.36),
		AnchorPoint = Vector2.new(0.5, 0.5),
		TextSize = 92,
		Color = Theme.Colors.Gold,
		ZIndex = 51,
	})
	Components.TextStroke(big, 5)
	Components.AutoScale(big, { Static = true })
	local sub = Components.Label({
		Parent = holder,
		Text = subtitle,
		Size = UDim2.fromOffset(900, 60),
		Position = UDim2.fromScale(0.5, 0.46),
		AnchorPoint = Vector2.new(0.5, 0.5),
		TextSize = 40,
		ZIndex = 51,
	})
	Components.AutoScale(sub, { Static = true })
	task.delay(3.5, function()
		holder:Destroy()
	end)
end

function Notify.Start()
	screen = Instance.new("ScreenGui")
	screen.Name = "Notifications"
	screen.ResetOnSpawn = false
	screen.DisplayOrder = 10
	screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	screen.Parent = player:WaitForChild("PlayerGui")

	toastList = Instance.new("Frame")
	toastList.Name = "Toasts"
	toastList.BackgroundTransparency = 1
	toastList.AnchorPoint = Vector2.new(0.5, 1)
	toastList.Parent = screen
	-- Drawn over announcements where they meet on short screens: a toast is
	-- the player's own news.
	toastList.ZIndex = 2
	toastLayout = Instance.new("UIListLayout")
	toastLayout.SortOrder = Enum.SortOrder.LayoutOrder
	toastLayout.VerticalAlignment = Enum.VerticalAlignment.Bottom
	toastLayout.Padding = UDim.new(0, TOAST_GAP)
	toastLayout.Parent = toastList
	Components.AutoScale(toastList)

	announceList = Instance.new("Frame")
	announceList.Name = "Announcements"
	announceList.BackgroundTransparency = 1
	announceList.AnchorPoint = Vector2.new(0.5, 0)
	announceList.Parent = screen
	placeNotices()
	local announceLayout = Instance.new("UIListLayout")
	announceLayout.SortOrder = Enum.SortOrder.LayoutOrder
	announceLayout.Padding = UDim.new(0, ANNOUNCE_GAP)
	announceLayout.Parent = announceList
	Components.AutoScale(announceList)
	-- Notices already up move when the menu, the top HUD or the screen size
	-- changes (a boost timer appearing, say), and toasts that no longer fit go.
	Hud.LayoutChanged:Connect(function()
		placeNotices()
		fitToasts()
	end)
	Components.PanelChanged:Connect(function()
		placeNotices()
		fitToasts()
	end)

	Net.Event("Notify").OnClientEvent:Connect(function(text: string, kind: string?, translate: boolean?)
		if kind == "alert" then
			-- Important: stays on screen until the player closes it.
			Notify.Popup("Heads up!", text, "OK")
		else
			Notify.Toast(text, kind, translate)
		end
	end)
	Net.Event("Announce").OnClientEvent:Connect(function(text: string)
		Notify.Announce(text)
	end)
	Net.Event("CashPopup").OnClientEvent:Connect(function(amount: number, quiet: boolean?)
		-- (No coin sound for the quiet ones: they repeat every few seconds.)
		if quiet ~= true then
			Sound.Play("Collect")
		end
		Notify.CashPopup(amount, quiet == true)
	end)
	-- The Night Shift line shows at most once a visit.
	local nightShiftOffered = false
	Net.Event("OfflineEarnings").OnClientEvent
		:Connect(function(amount: number, seconds: number, withNightShift: number?)
			local where = if player:GetAttribute("Pass_AutoCollect")
				then "It's already in your wallet!"
				else "It's waiting for you at your collector!"
			local body = string.format(
				"Your factory made %s while you were away (%s).\n%s",
				Format.Money(amount),
				Format.Time(seconds),
				where
			)
			-- The server sends what Night Shift would have paid only for players
			-- who don't own it and are past their first minutes in the game.
			local extra: PopupExtra? = nil
			local openShop = Hud.OpenShop
			if
				not nightShiftOffered
				and openShop
				and type(withNightShift) == "number"
				and withNightShift > amount
				and player:GetAttribute("Pass_NightShift") ~= true
			then
				nightShiftOffered = true
				body ..= "\nWith Night Shift this would have been " .. Format.Money(withNightShift) .. "."
				extra = {
					Text = "🌙 See Night Shift",
					OnClick = function()
						openShop("NightShift")
					end,
				}
			end
			-- Not over a window that opened by itself (the daily reward, as the
			-- save loaded): its controller closes that one here, and brings it
			-- back when this is closed. A window the player opened stays.
			local before = Notify.BeforeWelcome
			if before then
				before()
			end
			Notify.Popup("Welcome back!", body, "Let's go!", extra)
		end)
	Net.Event("Rebirthed").OnClientEvent:Connect(function(who: Player, rebirths: number)
		if who == player then
			Notify.Celebrate("REBIRTH " .. tostring(rebirths) .. "!", "Your factory earns more cash forever!")
		end
	end)
end

return Notify
