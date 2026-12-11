--!strict
-- Small UI toolkit: cartoon-style labels, buttons and panels.

local GuiService = game:GetService("GuiService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TextService = game:GetService("TextService")
local TweenService = game:GetService("TweenService")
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

-- Every live auto-scaled object, with the size it must fit on screen (if any).
local registered: { [UIScale]: { Fit: Vector2? } } = {}

-- Screen space we can draw in: the viewport minus Roblox's top bar.
local function usableSize(): Vector2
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

local function updateScales()
	for scale, info in registered do
		scale.Scale = scaleFor(info.Fit)
	end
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

function Components.WatchViewport()
	local function hook()
		local camera = Workspace.CurrentCamera
		if camera then
			camera:GetPropertyChangedSignal("ViewportSize"):Connect(updateScales)
		end
		updateScales()
	end
	Workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(hook)
	hook()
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

-- A centred window with a coloured header and a close button.
function Components.Panel(screen: ScreenGui, title: string, color: Color3, size: Vector2): Panel
	local holder = Instance.new("Frame")
	holder.Name = title .. "Panel"
	holder.AnchorPoint = Vector2.new(0.5, 0.5)
	holder.Position = UDim2.fromScale(0.5, 0.52)
	holder.Size = UDim2.fromOffset(size.X, size.Y)
	holder.BackgroundColor3 = Theme.Colors.Panel
	holder.Visible = false
	holder.Active = true -- touches on the window must not move the camera behind it
	holder.ZIndex = 20
	Components.Corner(holder, 20)
	Components.Stroke(holder, 4)
	Components.AutoScale(holder, { Fit = size })

	local header = Instance.new("Frame")
	header.Name = "Header"
	header.Size = UDim2.new(1, 0, 0, 72)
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
		Size = UDim2.new(1, -120, 1, 0),
		Position = UDim2.fromOffset(24, 0),
		TextSize = 36,
		XAlign = Enum.TextXAlignment.Left,
		ZIndex = 22,
	})

	local content = Instance.new("Frame")
	content.Name = "Content"
	content.BackgroundTransparency = 1
	content.Position = UDim2.fromOffset(18, 84)
	content.Size = UDim2.new(1, -36, 1, -100)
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
	end

	Components.Button({
		Parent = header,
		Name = "Close",
		Text = "X",
		Size = UDim2.fromOffset(60, 60),
		Position = UDim2.new(1, -8, 0.5, 0),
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

function Components.CloseAll()
	if openPanel then
		openPanel.Close()
	end
end

return Components
