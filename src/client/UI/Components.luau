--!strict
-- Small UI toolkit: cartoon-style labels, buttons and panels.

local GuiService = game:GetService("GuiService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TextService = game:GetService("TextService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Format = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Format"))
local Theme = require(script.Parent:WaitForChild("Theme"))

local Components = {}

-- Set by the Sound controller so every button clicks.
Components.OnClick = nil :: (() -> ())?

local MIN_HUD_SCALE = 0.6 -- HUD pieces never shrink below this (still readable on phones)
local MIN_FIT_SCALE = 0.4 -- windows may shrink further so they always fit the screen
local MIN_WINDOW_SCALE = 0.75 -- on phones, windows that fit may be bigger than the HUD
local MAX_SCALE = 1.4

-- A finger needs a target of about 44 pixels (Apple's and Google's guideline).
-- Compact windows (see Components.IsCompact) are drawn at MIN_HUD_SCALE or
-- more, so their controls use these sizes (before scaling): 76 * 0.6 is 45.
Components.TouchButton = 76
Components.TouchClose = 80

-- Every live auto-scaled object, with the size it must fit on screen (if any).
local registered: { [UIScale]: { Fit: Vector2? } } = {}

-- The game's main ScreenGui (see Components.UseScreen).
local mainScreen: ScreenGui? = nil

-- Screen space we can draw in. That is the size of our ScreenGui: Roblox keeps
-- it below its top bar and, on phones with a notch or rounded corners, inside
-- the safe area, which the camera's viewport knows nothing about. Until the
-- ScreenGui has a size: the viewport minus Roblox's top bar.
local function usableSize(): Vector2
	if mainScreen then
		local size = mainScreen.AbsoluteSize
		if size.X > 1 and size.Y > 1 then
			return size
		end
	end
	local camera = Workspace.CurrentCamera
	if not camera then
		return Theme.ReferenceSize
	end
	local size = camera.ViewportSize
	local ok, topLeft = pcall(function()
		return (GuiService:GetGuiInset())
	end)
	local inset = if ok and typeof(topLeft) == "Vector2" then topLeft.Y else 0
	return Vector2.new(math.max(1, size.X), math.max(1, size.Y - inset))
end

function Components.UsableSize(): Vector2
	return usableSize()
end

-- The scale used for HUD pieces on this screen (1 at 1280x720).
function Components.CurrentScale(): number
	local size = usableSize()
	local ref = Theme.ReferenceSize
	return math.clamp(math.min(size.X / ref.X, size.Y / ref.Y), MIN_HUD_SCALE, MAX_SCALE)
end

local function scaleFor(fit: Vector2?): number
	local s = Components.CurrentScale()
	if fit then
		local size = usableSize()
		local room = math.min(size.X * 0.96 / fit.X, size.Y * 0.94 / fit.Y)
		s = math.max(MIN_FIT_SCALE, math.min(math.max(s, MIN_WINDOW_SCALE), room))
	end
	return s
end

-- Every window, to put it beside the menu (see Components.ReserveLeft).
local windows: { Frame } = {}
local placeWindows: () -> ()

local function updateScales()
	for scale, info in registered do
		scale.Scale = scaleFor(info.Fit)
	end
	placeWindows()
end

export type ScaleOptions = {
	-- Unscaled pixel size that must fit on screen (windows and pop-ups).
	Fit: Vector2?,
	-- Short-lived objects: scale once, don't follow later screen changes.
	Static: boolean?,
}

-- Keeps a container readable on phones and huge monitors alike.
-- Use Components.Pop for open animations: an object must only have one UIScale.
function Components.AutoScale(guiObject: GuiObject, options: ScaleOptions?): UIScale
	local fit = if options then options.Fit else nil
	local scale = Instance.new("UIScale")
	scale.Name = "AutoScale"
	scale.Scale = scaleFor(fit)
	scale.Parent = guiObject
	if not (options and options.Static) then
		registered[scale] = { Fit = fit }
		guiObject.Destroying:Connect(function()
			registered[scale] = nil
		end)
	end
	return scale
end

-- Pops an auto-scaled object open (starts at `from` times its size).
function Components.Pop(guiObject: GuiObject, from: number, duration: number)
	local scale = guiObject:FindFirstChild("AutoScale")
	if not (scale and scale:IsA("UIScale")) then
		return
	end
	local info = registered[scale]
	local target = scaleFor(if info then info.Fit else nil)
	scale.Scale = target * from
	TweenService:Create(scale, TweenInfo.new(duration, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
		Scale = target,
	}):Play()
end

-- Whether the screen's size is known yet (right after joining it can be 1x1).
function Components.ScreenKnown(): boolean
	if mainScreen and mainScreen.AbsoluteSize.X > 1 and mainScreen.AbsoluteSize.Y > 1 then
		return true
	end
	local camera = Workspace.CurrentCamera
	return camera ~= nil and camera.ViewportSize.X > 1 and camera.ViewportSize.Y > 1
end

-- Names the ScreenGui whose size is the space we can draw in, and keeps every
-- auto-scaled object right when that changes. Returns the signal to follow.
function Components.UseScreen(screen: ScreenGui): RBXScriptSignal
	mainScreen = screen
	local changed = screen:GetPropertyChangedSignal("AbsoluteSize")
	changed:Connect(updateScales)
	updateScales()
	return changed
end

-- Compact windows are for small touch screens (phones). A window made for a
-- computer would be shrunk to fit a phone held sideways (about 300 pixels
-- high), and its buttons with it, far below what a finger can hit. A compact
-- window is wide and short instead, with bigger controls, and is drawn at the
-- HUD's scale or more. Decided once, like the menu's place: windows are built
-- one way or the other.
local compact: boolean? = nil

function Components.IsCompact(): boolean
	if compact == nil then
		if not Components.ScreenKnown() then
			-- Right after joining the screen's size can still be unknown.
			return UserInputService.TouchEnabled
		end
		local size = usableSize()
		compact = UserInputService.TouchEnabled and (size.X < 700 or size.Y < 560)
	end
	return compact == true
end

-- The size (before scaling) of a window: `standard`, or on a compact screen
-- `small`, cut down to what fits the screen at the HUD's scale.
function Components.WindowSize(standard: Vector2, small: Vector2): Vector2
	if not Components.IsCompact() then
		return standard
	end
	local size = usableSize()
	local s = Components.CurrentScale()
	return Vector2.new(math.min(small.X, math.floor(size.X * 0.96 / s)), math.min(small.Y, math.floor(size.Y * 0.94 / s)))
end

-- A button's height: `standard`, or at least a finger's worth on a compact screen.
function Components.ButtonHeight(standard: number): number
	return if Components.IsCompact() then math.max(standard, Components.TouchButton) else standard
end

function Components.Corner(parent: GuiObject, radius: number?): UICorner
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius or 14)
	c.Parent = parent
	return c
end

function Components.Stroke(parent: GuiObject, thickness: number?, color: Color3?): UIStroke
	local s = Instance.new("UIStroke")
	s.Thickness = thickness or 3
	s.Color = color or Theme.Colors.Outline
	s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	s.Parent = parent
	return s
end

function Components.TextStroke(parent: TextLabel | TextButton | TextBox, thickness: number?)
	local s = Instance.new("UIStroke")
	s.Thickness = thickness or 2
	s.Color = Theme.Colors.Outline
	s.ApplyStrokeMode = Enum.ApplyStrokeMode.Contextual
	s.Parent = parent
end

-- Two-colour gradient. Only for objects without their own text: a UIGradient
-- tints an object's text too.
function Components.Gradient(parent: GuiObject, top: Color3, bottom: Color3)
	local g = Instance.new("UIGradient")
	g.Color = ColorSequence.new(top, bottom)
	g.Rotation = 90
	g.Parent = parent
end

-- Darkens an object towards its bottom edge but keeps its colours, so white
-- button text stays white. The colour itself is BackgroundColor3.
function Components.Shade(parent: GuiObject, darkness: number)
	local g = Instance.new("UIGradient")
	g.Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.new(1, 1, 1):Lerp(Color3.new(0, 0, 0), darkness))
	g.Rotation = 90
	g.Parent = parent
end

function Components.Padding(parent: GuiObject, px: number)
	local p = Instance.new("UIPadding")
	p.PaddingTop = UDim.new(0, px)
	p.PaddingBottom = UDim.new(0, px)
	p.PaddingLeft = UDim.new(0, px)
	p.PaddingRight = UDim.new(0, px)
	p.Parent = parent
end

-- Sets a label's or button's text, and whether Roblox's automatic
-- translation may translate it (not cash amounts or times).
function Components.SetText(object: TextLabel | TextButton, text: string)
	object.AutoLocalize = Format.Translatable(text)
	object.Text = text
end

local MIN_FIT_TEXT = 10

-- Shrinks a label's TextSize (never past the size it was made with) until its
-- text fits the box. Measured in unscaled units, so UIScale then scales it like
-- every other label (TextScaled with a UITextSizeConstraint would not: its
-- limits are in screen pixels). The label's height must be a fixed offset.
function Components.FitText(label: TextLabel)
	local maxSize = label.TextSize
	label:SetAttribute("FitMaxTextSize", maxSize)
	local lastKey = ""
	local function update()
		local height = label.Size.Y.Offset
		local absolute = label.AbsoluteSize
		if label.Size.Y.Scale ~= 0 or height <= 0 or absolute.X <= 0 or absolute.Y <= 0 then
			return
		end
		local width = math.floor(absolute.X * height / absolute.Y + 0.5)
		local key = label.Text .. "\0" .. tostring(width)
		if key == lastKey then
			return -- e.g. a window opening animation: same box, only the scale changed
		end
		lastKey = key
		local frame = Vector2.new(if label.TextWrapped then width else 100000, 100000)
		local size = maxSize
		while size > MIN_FIT_TEXT do
			local bounds = TextService:GetTextSize(label.Text, size, label.Font, frame)
			if bounds.X <= width + 1 and bounds.Y <= height + 1 then
				break
			end
			size -= 1
		end
		label.TextSize = size
	end
	label:GetPropertyChangedSignal("Text"):Connect(update)
	label:GetPropertyChangedSignal("AbsoluteSize"):Connect(update)
	update()
end

export type LabelProps = {
	Parent: Instance?,
	Name: string?,
	Text: string,
	Size: UDim2,
	Position: UDim2?,
	AnchorPoint: Vector2?,
	TextSize: number?,
	Color: Color3?,
	XAlign: Enum.TextXAlignment?,
	YAlign: Enum.TextYAlignment?,
	Wrapped: boolean?,
	Outline: boolean?,
	ZIndex: number?,
	RichText: boolean?,
	-- Shrink the text (never past TextSize) when it would not fit its box.
	Fit: boolean?,
}

function Components.Label(props: LabelProps): TextLabel
	local l = Instance.new("TextLabel")
	l.Name = props.Name or "Label"
	l.BackgroundTransparency = 1
	l.Size = props.Size
	l.Position = props.Position or UDim2.new()
	l.AnchorPoint = props.AnchorPoint or Vector2.zero
	l.Font = Theme.Font
	Components.SetText(l, props.Text)
	l.TextSize = props.TextSize or 24
	l.TextColor3 = props.Color or Theme.Colors.Text
	l.TextXAlignment = props.XAlign or Enum.TextXAlignment.Center
	l.TextYAlignment = props.YAlign or Enum.TextYAlignment.Center
	l.TextWrapped = props.Wrapped == true
	l.RichText = props.RichText == true
	l.ZIndex = props.ZIndex or 1
	if props.Fit then
		Components.FitText(l)
	end
	if props.Outline ~= false and (props.Color == nil or props.Color == Theme.Colors.Text) then
		Components.TextStroke(l)
	end
	l.Parent = props.Parent
	return l
end

export type ButtonProps = {
	Parent: Instance?,
	Name: string?,
	Text: string,
	Size: UDim2,
	Position: UDim2?,
	AnchorPoint: Vector2?,
	Color: Color3?,
	TextSize: number?,
	ZIndex: number?,
	OnClick: (() -> ())?,
}

-- Chunky cartoon button with a press animation.
function Components.Button(props: ButtonProps): TextButton
	local b = Instance.new("TextButton")
	b.Name = props.Name or "Button"
	b.AutoButtonColor = false
	b.Size = props.Size
	b.Position = props.Position or UDim2.new()
	b.AnchorPoint = props.AnchorPoint or Vector2.zero
	b.BackgroundColor3 = props.Color or Theme.Colors.Green
	b.Font = Theme.Font
	Components.SetText(b, props.Text)
	b.TextSize = props.TextSize or 26
	b.TextColor3 = Theme.Colors.Text
	b.TextWrapped = true
	b.ZIndex = props.ZIndex or 1
	Components.Corner(b, 14)
	Components.Stroke(b, 3)
	Components.TextStroke(b, 2)
	Components.Shade(b, 0.22)

	local scale = Instance.new("UIScale")
	scale.Name = "Press"
	scale.Parent = b
	local info = TweenInfo.new(0.08, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	b.MouseEnter:Connect(function()
		TweenService:Create(scale, info, { Scale = 1.05 }):Play()
	end)
	b.MouseLeave:Connect(function()
		TweenService:Create(scale, info, { Scale = 1 }):Play()
	end)
	b.MouseButton1Down:Connect(function()
		TweenService:Create(scale, info, { Scale = 0.92 }):Play()
	end)
	b.MouseButton1Up:Connect(function()
		TweenService:Create(scale, info, { Scale = 1 }):Play()
	end)
	b.Activated:Connect(function()
		local click = Components.OnClick
		if click then
			click()
		end
		if props.OnClick then
			props.OnClick()
		end
	end)
	b.Parent = props.Parent
	return b
end

-- An area that scrolls up and down when what is in it is taller than it is.
function Components.Scroller(parent: Instance, name: string): ScrollingFrame
	local s = Instance.new("ScrollingFrame")
	s.Name = name
	s.BackgroundTransparency = 1
	s.Size = UDim2.fromScale(1, 1)
	s.ScrollBarThickness = 10
	s.ScrollBarImageColor3 = Theme.Colors.GrayDark
	s.VerticalScrollBarInset = Enum.ScrollBarInset.ScrollBar
	s.ScrollingDirection = Enum.ScrollingDirection.Y
	s.AutomaticCanvasSize = Enum.AutomaticSize.Y
	s.CanvasSize = UDim2.new()
	s.BorderSizePixel = 0
	s.Parent = parent
	return s
end

-- Changes a button's colour (e.g. green when affordable, gray when not).
function Components.Recolor(button: GuiObject, color: Color3)
	button.BackgroundColor3 = color
end

export type Panel = {
	Frame: Frame,
	Content: Frame,
	Open: () -> (),
	Close: () -> (),
	IsOpen: () -> boolean,
	OnOpen: ((() -> ())?) -> (),
}

local openPanel: Panel? = nil

-- How much bigger a window is than its content: the margins, and the header.
function Components.PanelChrome(): Vector2
	return if Components.IsCompact() then Vector2.new(36, 106) else Vector2.new(36, 100)
end

-- Fires when a window opens or closes.
local panelChanged = Instance.new("BindableEvent")
Components.PanelChanged = panelChanged.Event

-- Where the open window is on screen, in pixels from the top left of the space
-- we can draw in, and where its close button starts. Nil when none is open.
export type PanelBox = { Left: number, Top: number, Right: number, Bottom: number, HeaderBottom: number, CloseLeft: number }

local PANEL_CENTRE = Vector2.new(0.5, 0.52)
local PANEL_MARGIN = 8 -- between a window and the menu beside it

-- Pixels at the left of the screen taken by the menu (0 when it is elsewhere).
local leftReserve = 0

-- A window is centred on the screen. Where that would put it over the menu on
-- the left (wide windows, with the menu three buttons wide), it is centred in
-- the space right of the menu instead, if it fits there: the menu's buttons
-- stay in reach to change windows.
local function placeWindow(holder: Frame)
	local fit = Vector2.new(holder.Size.X.Offset, holder.Size.Y.Offset)
	local width = fit.X * scaleFor(fit)
	local screen = usableSize()
	local clear = leftReserve + PANEL_MARGIN
	local shift = 0
	if leftReserve > 0 and (screen.X - width) / 2 < clear and screen.X - clear - PANEL_MARGIN >= width then
		shift = math.floor(clear / 2)
	end
	holder.Position = UDim2.new(PANEL_CENTRE.X, shift, PANEL_CENTRE.Y, 0)
end

function placeWindows()
	for _, holder in windows do
		placeWindow(holder)
	end
end

-- Tells the windows how much of the screen's left side the menu takes.
function Components.ReserveLeft(pixels: number)
	if leftReserve ~= pixels then
		leftReserve = pixels
		placeWindows()
	end
end

function Components.OpenPanelBox(): PanelBox?
	local panel = openPanel
	if not panel then
		return nil
	end
	local frame = panel.Frame
	local fit = Vector2.new(frame.Size.X.Offset, frame.Size.Y.Offset)
	local s = scaleFor(fit)
	local screen = usableSize()
	local left = screen.X * PANEL_CENTRE.X + frame.Position.X.Offset - fit.X * s / 2
	local top = screen.Y * PANEL_CENTRE.Y - fit.Y * s / 2
	local header = frame:FindFirstChild("Header")
	local close = header and header:FindFirstChild("Close")
	local headerHeight = if header and header:IsA("GuiObject") then header.Size.Y.Offset else 0
	local closeWidth = if close and close:IsA("GuiObject") then close.Size.X.Offset + 8 else 0
	return {
		Left = left,
		Top = top,
		Right = left + fit.X * s,
		Bottom = top + fit.Y * s,
		HeaderBottom = top + headerHeight * s,
		CloseLeft = left + (fit.X - closeWidth) * s,
	}
end

-- A centred window with a coloured header and a close button. On a compact
-- screen the header and the close button are bigger (see Components.IsCompact).
function Components.Panel(screen: ScreenGui, title: string, color: Color3, size: Vector2): Panel
	local small = Components.IsCompact()
	local closeSize = if small then Components.TouchClose else 60
	local headerHeight = closeSize + (if small then 8 else 12)
	local holder = Instance.new("Frame")
	holder.Name = title .. "Panel"
	holder.AnchorPoint = Vector2.new(0.5, 0.5)
	holder.Size = UDim2.fromOffset(size.X, size.Y)
	placeWindow(holder)
	table.insert(windows, holder)
	holder.BackgroundColor3 = Theme.Colors.Panel
	holder.Visible = false
	holder.Active = true -- touches on the window must not move the camera behind it
	holder.ZIndex = 20
	Components.Corner(holder, 20)
	Components.Stroke(holder, 4)
	Components.AutoScale(holder, { Fit = size })

	local header = Instance.new("Frame")
	header.Name = "Header"
	header.Size = UDim2.new(1, 0, 0, headerHeight)
	header.BackgroundColor3 = Color3.new(1, 1, 1)
	header.ZIndex = 21
	Components.Corner(header, 20)
	Components.Gradient(header, color, color:Lerp(Color3.new(0, 0, 0), 0.2))
	header.Parent = holder
	-- Square off the header's bottom corners.
	local filler = Instance.new("Frame")
	filler.BorderSizePixel = 0
	filler.Size = UDim2.new(1, 0, 0, 20)
	filler.Position = UDim2.new(0, 0, 1, -20)
	filler.BackgroundColor3 = Color3.new(1, 1, 1)
	filler.ZIndex = 21
	Components.Gradient(filler, color:Lerp(Color3.new(0, 0, 0), 0.14), color:Lerp(Color3.new(0, 0, 0), 0.2))
	filler.Parent = header

	Components.Label({
		Parent = header,
		Name = "Title",
		Text = title,
		Size = UDim2.new(1, -60 - closeSize, 1, 0),
		Position = UDim2.fromOffset(24, 0),
		TextSize = 36,
		XAlign = Enum.TextXAlignment.Left,
		ZIndex = 22,
	})

	local content = Instance.new("Frame")
	content.Name = "Content"
	content.BackgroundTransparency = 1
	content.Position = UDim2.fromOffset(18, headerHeight + (if small then 8 else 12))
	content.Size = UDim2.new(1, -36, 1, -Components.PanelChrome().Y)
	content.ZIndex = 21
	content.Parent = holder

	local onOpen: (() -> ())? = nil
	local panel: Panel

	local function close()
		if not holder.Visible then
			return
		end
		holder.Visible = false
		if openPanel == panel then
			openPanel = nil
			panelChanged:Fire()
		end
	end

	local function open()
		if openPanel and openPanel ~= panel then
			openPanel.Close()
		end
		openPanel = panel
		holder.Visible = true
		Components.Pop(holder, 0.85, 0.18)
		if onOpen then
			onOpen()
		end
		panelChanged:Fire()
	end

	Components.Button({
		Parent = header,
		Name = "Close",
		Text = "X",
		Size = UDim2.fromOffset(closeSize, closeSize),
		Position = UDim2.new(1, -(headerHeight - closeSize) / 2 - 2, 0.5, 0),
		AnchorPoint = Vector2.new(1, 0.5),
		Color = Theme.Colors.Red,
		TextSize = 30,
		ZIndex = 23,
		OnClick = close,
	})

	holder.Parent = screen

	panel = {
		Frame = holder,
		Content = content,
		Open = open,
		Close = close,
		IsOpen = function()
			return holder.Visible
		end,
		OnOpen = function(callback)
			onOpen = callback
		end,
	}
	return panel
end

function Components.Toggle(panel: Panel)
	if panel.IsOpen() then
		panel.Close()
	else
		panel.Open()
	end
end

-- Whether a window is open (so nothing pops up over it by itself).
function Components.AnyOpen(): boolean
	return openPanel ~= nil
end

function Components.CloseAll()
	if openPanel then
		openPanel.Close()
	end
end

return Components
