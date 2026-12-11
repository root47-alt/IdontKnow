--!strict
-- Small UI toolkit: cartoon-style labels, buttons and panels.

local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local Theme = require(script.Parent:WaitForChild("Theme"))

local Components = {}

-- Set by the Sound controller so every button clicks.
Components.OnClick = nil :: (() -> ())?

local scales: { UIScale } = {}

local function currentScale(): number
	local camera = Workspace.CurrentCamera
	if not camera then
		return 1
	end
	local size = camera.ViewportSize
	local ref = Theme.ReferenceSize
	return math.clamp(math.min(size.X / ref.X, size.Y / ref.Y), 0.6, 1.4)
end

local function updateScales()
	local s = currentScale()
	for _, scale in scales do
		scale.Scale = s
	end
end

-- Keeps a container readable on phones and huge monitors alike.
function Components.AutoScale(guiObject: GuiObject)
	local scale = Instance.new("UIScale")
	scale.Scale = currentScale()
	scale.Parent = guiObject
	table.insert(scales, scale)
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

function Components.Gradient(parent: GuiObject, top: Color3, bottom: Color3)
	local g = Instance.new("UIGradient")
	g.Color = ColorSequence.new(top, bottom)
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
}

function Components.Label(props: LabelProps): TextLabel
	local l = Instance.new("TextLabel")
	l.Name = props.Name or "Label"
	l.BackgroundTransparency = 1
	l.Size = props.Size
	l.Position = props.Position or UDim2.new()
	l.AnchorPoint = props.AnchorPoint or Vector2.zero
	l.Font = Theme.Font
	l.Text = props.Text
	l.TextSize = props.TextSize or 24
	l.TextColor3 = props.Color or Theme.Colors.Text
	l.TextXAlignment = props.XAlign or Enum.TextXAlignment.Center
	l.TextYAlignment = props.YAlign or Enum.TextYAlignment.Center
	l.TextWrapped = props.Wrapped == true
	l.RichText = props.RichText == true
	l.ZIndex = props.ZIndex or 1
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
	DarkColor: Color3?,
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
	b.BackgroundColor3 = Color3.new(1, 1, 1)
	b.Font = Theme.Font
	b.Text = props.Text
	b.TextSize = props.TextSize or 26
	b.TextColor3 = Theme.Colors.Text
	b.TextWrapped = true
	b.ZIndex = props.ZIndex or 1
	Components.Corner(b, 14)
	Components.Stroke(b, 3)
	Components.TextStroke(b, 2)
	local top = props.Color or Theme.Colors.Green
	local bottom = props.DarkColor or top:Lerp(Color3.new(0, 0, 0), 0.25)
	Components.Gradient(b, top, bottom)

	local scale = Instance.new("UIScale")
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

-- Changes a button's colours (e.g. green when affordable, gray when not).
function Components.Recolor(button: GuiObject, top: Color3, bottom: Color3?)
	local g = button:FindFirstChildOfClass("UIGradient")
	if g then
		g.Color = ColorSequence.new(top, bottom or top:Lerp(Color3.new(0, 0, 0), 0.25))
	end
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
	holder.ZIndex = 20
	Components.Corner(holder, 20)
	Components.Stroke(holder, 4)
	Components.AutoScale(holder)
	local popScale = Instance.new("UIScale")
	popScale.Name = "PopScale"
	popScale.Parent = holder

	local header = Instance.new("Frame")
	header.Name = "Header"
	header.Size = UDim2.new(1, 0, 0, 64)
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
	content.Position = UDim2.fromOffset(18, 76)
	content.Size = UDim2.new(1, -36, 1, -92)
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
		popScale.Scale = 0.85
		TweenService:Create(popScale, TweenInfo.new(0.18, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
			Scale = 1,
		}):Play()
		if onOpen then
			onOpen()
		end
	end

	Components.Button({
		Parent = header,
		Name = "Close",
		Text = "X",
		Size = UDim2.fromOffset(52, 52),
		Position = UDim2.new(1, -10, 0.5, 0),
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
