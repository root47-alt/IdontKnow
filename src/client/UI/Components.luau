--!strict
-- Small UI toolkit: cartoon-style labels, buttons and panels.

local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterGui = game:GetService("StarterGui")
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

-- The camera's viewport, once Roblox knows the screen's size. When the client
-- scripts start it can still be 1x1, and a ScreenGui then reports a size that
-- has nothing to do with the screen (800x600, or another placeholder; seen in
-- Studio), so until the viewport is real no size is known at all.
local function viewport(): Vector2?
	local camera = Workspace.CurrentCamera
	if camera and camera.ViewportSize.X > 1 and camera.ViewportSize.Y > 1 then
		return camera.ViewportSize
	end
	return nil
end

-- Screen space we can draw in. That is the size of our ScreenGui: Roblox keeps
-- it below its top bar and, on phones with a notch or rounded corners, inside
-- the safe area, which the camera's viewport knows nothing about. Until the
-- ScreenGui has a size that can be the screen's (see viewport): the viewport
-- minus Roblox's top bar.
local function usableSize(): Vector2
	local view = viewport()
	if mainScreen and view then
		local size = mainScreen.AbsoluteSize
		if size.X > 1 and size.Y > 1 and size.X <= view.X + 1 and size.Y <= view.Y + 1 then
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
local resizeWindows: () -> ()

local function updateScales()
	resizeWindows()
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
	return viewport() ~= nil
end

-- Names the ScreenGui whose size is the space we can draw in, and keeps every
-- auto-scaled object right when that changes. Returns the signal to follow.
function Components.UseScreen(screen: ScreenGui): RBXScriptSignal
	mainScreen = screen
	local changed = screen:GetPropertyChangedSignal("AbsoluteSize")
	changed:Connect(updateScales)
	-- (The viewport can become real without the ScreenGui's size changing.)
	local camera = Workspace.CurrentCamera
	if camera then
		camera:GetPropertyChangedSignal("ViewportSize"):Connect(updateScales)
	end
	updateScales()
	return changed
end

-- Compact windows are for touch screens too small for the standard ones: a
-- window made for a computer would be shrunk to fit a phone held sideways
-- (about 300 pixels high), and its buttons with it, far below what a finger
-- can hit. A compact window is wide and short instead, with bigger controls,
-- and is drawn at the HUD's scale or more. The rule is the size of a standard
-- button (STANDARD_BUTTON units high) on this screen: under MIN_TOUCH pixels
-- means compact. That covers phones, and also a foldable opened flat or a
-- small tablet, where standard windows fit but their buttons are too small.
-- Decided once, like the menu's place: windows are built one way or the other.
local MIN_TOUCH = 44
local STANDARD_BUTTON = 56
local compact: boolean? = nil

function Components.IsCompact(): boolean
	if compact == nil then
		if not Components.ScreenKnown() then
			-- Right after joining the screen's size can still be unknown.
			return UserInputService.TouchEnabled
		end
		local windowScale = math.max(Components.CurrentScale(), MIN_WINDOW_SCALE)
		compact = UserInputService.TouchEnabled and windowScale * STANDARD_BUTTON < MIN_TOUCH
	end
	return compact == true
end

-- A compact window's size (before scaling): `small`, cut down to what fits
-- the screen at the HUD's scale.
local function compactSize(small: Vector2): Vector2
	if not Components.ScreenKnown() then
		return small -- (resized once the screen's size is known)
	end
	local size = usableSize()
	local s = Components.CurrentScale()
	return Vector2.new(
		math.min(small.X, math.floor(size.X * 0.96 / s)),
		math.min(small.Y, math.floor(size.Y * 0.94 / s))
	)
end

-- The `small` size asked for by the last Components.WindowSize, for the
-- window that Components.Panel builds next: it follows the screen's size.
local pendingSmall: Vector2? = nil

-- The size (before scaling) of a window: `standard`, or on a compact screen
-- `small`, cut down to what fits the screen at the HUD's scale. Call it right
-- before Components.Panel: a compact window is then resized when the screen's
-- size changes (lay its content out relative to the window).
function Components.WindowSize(standard: Vector2, small: Vector2): Vector2
	if not Components.IsCompact() then
		pendingSmall = nil
		return standard
	end
	pendingSmall = small
	return compactSize(small)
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

function Components.Padding(parent: GuiObject, px: number): UIPadding
	local p = Instance.new("UIPadding")
	p.PaddingTop = UDim.new(0, px)
	p.PaddingBottom = UDim.new(0, px)
	p.PaddingLeft = UDim.new(0, px)
	p.PaddingRight = UDim.new(0, px)
	p.Parent = parent
	return p
end

-- Sets a label's or button's text, and whether Roblox's automatic
-- translation may translate it (not cash amounts or times).
function Components.SetText(object: TextLabel | TextButton, text: string)
	object.AutoLocalize = Format.Translatable(text)
	object.Text = text
end

local MIN_FIT_TEXT = 10

-- Roblox's Text Size setting (Settings > Accessibility): 1 is the default,
-- up to 4 for the largest. Text then needs more room than the same TextSize
-- does by default, and TextService:GetTextSize says how much.
local function preferredTextSize(): number
	local ok, value = pcall(function()
		return (GuiService :: any).PreferredTextSize.Value
	end)
	if not ok then
		-- (The offline test stand-in cannot model the property: it sets an
		-- attribute of the same name instead.)
		value = GuiService:GetAttribute("PreferredTextSize")
	end
	return if type(value) == "number" then value else 1
end

-- How much bigger than its own size an object is drawn: the UIScales on it
-- and on everything it is in.
local function drawnScale(object: Instance): number
	local scale = 1
	local at: Instance? = object
	while at and not at:IsA("LayerCollector") do
		local own = at:FindFirstChildOfClass("UIScale")
		if own then
			scale *= own.Scale
		end
		at = at.Parent
	end
	return scale
end

-- Shrinks a label's or button's TextSize (never past the size it was made
-- with) until its text fits the box. Measured in unscaled units, so UIScale
-- then scales it like every other label (TextScaled with a UITextSizeConstraint
-- would not: its limits are in screen pixels).
-- With `enlargedOnly` the text is only touched while the player has asked
-- Roblox for larger text: at the default setting it keeps the size it was
-- made with, whether or not that fits.
function Components.FitText(label: TextLabel | TextButton, enlargedOnly: boolean?)
	local made = label:GetAttribute("FitMaxTextSize")
	local maxSize: number = if type(made) == "number" then made else label.TextSize
	label:SetAttribute("FitMaxTextSize", maxSize)
	label:SetAttribute("FitEnlargedOnly", nil)
	local lastKey = ""
	local function update()
		local preferred = preferredTextSize()
		if enlargedOnly and preferred <= 1 then
			if lastKey ~= "" then
				lastKey = ""
				label.TextSize = maxSize
			end
			return
		end
		local absolute = label.AbsoluteSize
		if absolute.X <= 0 or absolute.Y <= 0 or label.AutomaticSize ~= Enum.AutomaticSize.None then
			return
		end
		local scale = drawnScale(label)
		if scale <= 0 then
			return
		end
		local width = math.floor(absolute.X / scale + 0.5)
		local fixed = label.Size.Y.Scale == 0 and label.Size.Y.Offset > 0
		local height = if fixed then label.Size.Y.Offset else math.floor(absolute.Y / scale + 0.5)
		-- What is drawn: Roblox's automatic translation changes it without
		-- changing Text.
		local okShown, translated = pcall(function()
			return label.LocalizedText
		end)
		local text = if okShown and type(translated) == "string" and translated ~= "" then translated else label.Text
		local key = string.format("%s\0%d\0%d\0%d", text, width, height, preferred)
		if key == lastKey then
			return -- e.g. a window opening animation: same box, only the scale changed
		end
		lastKey = key
		local frame = Vector2.new(if label.TextWrapped then width else 100000, 100000)
		local size = maxSize
		while size > MIN_FIT_TEXT do
			local bounds = TextService:GetTextSize(text, size, label.Font, frame)
			if bounds.X <= width + 1 and bounds.Y <= height + 1 then
				break
			end
			size -= 1
		end
		label.TextSize = size
	end
	label:GetPropertyChangedSignal("Text"):Connect(update)
	label:GetPropertyChangedSignal("AbsoluteSize"):Connect(update)
	label:GetAttributeChangedSignal("FitRefresh"):Connect(update)
	pcall(function()
		label:GetPropertyChangedSignal("LocalizedText"):Connect(update)
	end)
	update()
end

-- Text that is not fitted to its box at the default Text Size setting is
-- fitted once the player asks for larger text (see refitText).
local function fitWhenEnlarged(object: TextLabel | TextButton)
	if preferredTextSize() > 1 then
		Components.FitText(object, true)
	else
		object:SetAttribute("FitMaxTextSize", object.TextSize)
		object:SetAttribute("FitEnlargedOnly", true)
	end
end

-- The player changed Roblox's Text Size setting: fit every text again.
local refits = 0
local function refitText()
	local playerGui = Players.LocalPlayer and Players.LocalPlayer:FindFirstChildOfClass("PlayerGui")
	if not playerGui then
		return
	end
	refits += 1
	for _, object in playerGui:GetDescendants() do
		if (object:IsA("TextLabel") or object:IsA("TextButton")) and object:GetAttribute("FitMaxTextSize") ~= nil then
			if object:GetAttribute("FitEnlargedOnly") then
				Components.FitText(object, true)
			else
				object:SetAttribute("FitRefresh", refits)
			end
		end
	end
end

pcall(function()
	GuiService:GetPropertyChangedSignal("PreferredTextSize"):Connect(refitText)
end)
GuiService:GetAttributeChangedSignal("PreferredTextSize"):Connect(refitText) -- (the test stand-in, see above)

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
	else
		fitWhenEnlarged(l)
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
	fitWhenEnlarged(b)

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

-- A scrolling area cuts off what is outside it, such as the outline (a
-- UIStroke is drawn outside its object) of a row along its edge. So what is in
-- a scroller is kept this far inside it, by a UIPadding named "Inset".
Components.ScrollerInset = 4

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
	Components.Padding(s, Components.ScrollerInset).Name = "Inset"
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
export type PanelBox = {
	Left: number,
	Top: number,
	Right: number,
	Bottom: number,
	HeaderBottom: number,
	CloseLeft: number,
}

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

-- Compact windows, with the `small` size each was asked to have. Built to fit
-- the screen, so a new screen size (the first real one after joining, a
-- foldable phone opening) is a new window size.
local compactWindows: { [Frame]: Vector2 } = {}

function resizeWindows()
	for holder, small in compactWindows do
		local size = compactSize(small)
		if holder.Size.X.Offset ~= size.X or holder.Size.Y.Offset ~= size.Y then
			holder.Size = UDim2.fromOffset(size.X, size.Y)
			local scale = holder:FindFirstChild("AutoScale")
			local info = if scale and scale:IsA("UIScale") then registered[scale] else nil
			if info then
				info.Fit = size
			end
		end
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

-- Roblox's player list opens top right, over a window's close button when a
-- few players are in the server, and takes the clicks. So it is hidden while
-- a window is open, and shown again after (if it was showing).
local playerListWasOn: boolean? = nil

local function hidePlayerList(hide: boolean)
	pcall(function()
		if hide then
			if playerListWasOn == nil then
				playerListWasOn = StarterGui:GetCoreGuiEnabled(Enum.CoreGuiType.PlayerList)
				StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.PlayerList, false)
			end
		elseif playerListWasOn ~= nil then
			StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.PlayerList, playerListWasOn)
			playerListWasOn = nil
		end
	end)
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
	if pendingSmall then
		compactWindows[holder] = pendingSmall
		pendingSmall = nil
	end
	holder.BackgroundColor3 = Theme.Colors.Panel
	holder.Visible = false
	holder.Active = true -- touches on the window must not move the camera behind it
	holder.ZIndex = 20
	Components.Corner(holder, 20)
	Components.Stroke(holder, 4)
	Components.AutoScale(holder, { Fit = size })

	-- A click on the window must not reach a button behind it (the goals
	-- strip, the menu): an invisible button under the window's content takes it.
	local sink = Instance.new("TextButton")
	sink.Name = "Sink"
	sink.Text = ""
	sink.AutoButtonColor = false
	sink.Selectable = false -- (not a stop for gamepad or keyboard navigation)
	sink.BackgroundTransparency = 1
	sink.Size = UDim2.fromScale(1, 1)
	sink.ZIndex = 20
	sink.Parent = holder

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
			hidePlayerList(false)
			panelChanged:Fire()
		end
	end

	local function open()
		if openPanel and openPanel ~= panel then
			openPanel.Close()
		end
		openPanel = panel
		hidePlayerList(true)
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

-- A double click (or a double tap) on the button of a window means "open it",
-- not "open it and close it again": a second toggle of the same window right
-- after the first is ignored.
local TOGGLE_GAP = 0.4
local lastToggle: { [Panel]: number } = {}

function Components.Toggle(panel: Panel)
	local now = os.clock()
	local last = lastToggle[panel]
	if last and now - last < TOGGLE_GAP then
		return
	end
	lastToggle[panel] = now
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
