--[[
	Build helpers for the Lune world builder (tools/build_world.luau).
	Every helper takes a parent instance and a CFrame in world space.
]]

local roblox = require("@lune/roblox")

local Instance = roblox.Instance
local Vector3 = roblox.Vector3
local CFrame = roblox.CFrame
local Color3 = roblox.Color3
local Enum = roblox.Enum
local UDim2 = roblox.UDim2
local UDim = roblox.UDim

local B = {}

B.Instance = Instance
B.Vector3 = Vector3
B.CFrame = CFrame
B.Color3 = Color3
B.Enum = Enum
B.UDim2 = UDim2
B.UDim = UDim
B.NumberRange = roblox.NumberRange
B.NumberSequence = roblox.NumberSequence
B.NumberSequenceKeypoint = roblox.NumberSequenceKeypoint
B.ColorSequence = roblox.ColorSequence
B.ColorSequenceKeypoint = roblox.ColorSequenceKeypoint
B.Font = roblox.Font

B.Palette = {
	Grass = { 104, 194, 88 },
	PlotGrass = { 122, 212, 102 },
	Stone = { 228, 228, 238 },
	StoneDark = { 172, 174, 194 },
	Dark = { 52, 56, 78 },
	Darker = { 34, 36, 50 },
	White = { 240, 242, 250 },
	Yellow = { 255, 200, 45 },
	Purple = { 138, 92, 255 },
	Pink = { 255, 105, 180 },
	Slime = { 124, 252, 90 },
	Wood = { 150, 105, 70 },
	Leaf = { 82, 184, 72 },
	Leaf2 = { 60, 162, 84 },
	Glass = { 205, 232, 255 },
	Gold = { 255, 205, 60 },
}

function B.rgb(c: { number }): any
	return Color3.fromRGB(c[1], c[2], c[3])
end

function B.lighten(c: { number }, amount: number): { number }
	return {
		math.floor(c[1] + (255 - c[1]) * amount),
		math.floor(c[2] + (255 - c[2]) * amount),
		math.floor(c[3] + (255 - c[3]) * amount),
	}
end

function B.darken(c: { number }, amount: number): { number }
	return {
		math.floor(c[1] * (1 - amount)),
		math.floor(c[2] * (1 - amount)),
		math.floor(c[3] * (1 - amount)),
	}
end

export type PartProps = {
	Name: string?,
	Class: string?,
	Size: any,
	CFrame: any,
	Color: { number }?,
	Material: any?,
	Shape: any?,
	Transparency: number?,
	Reflectance: number?,
	CanCollide: boolean?,
	CastShadow: boolean?,
	CanTouch: boolean?,
	CanQuery: boolean?,
}

-- Whether a part's shadow is worth drawing. Every shadow caster costs phones
-- frame time, and most parts here are detail whose shadow nobody would miss:
-- glowing parts (Neon), sticks (legs, rails, posts, trims) and thin plates
-- (floor tiles, stripes, feet, caps). The bodies, pillars, walls and tanks that
-- give a machine its shape keep theirs, and so does glass (a window that stops
-- casting would let sunlight into a room). Pass CastShadow to override.
function B.castsShadow(size: any, material: any): boolean
	if material == Enum.Material.Neon then
		return false
	elseif material == Enum.Material.Glass then
		return true
	end
	local dims = { size.X, size.Y, size.Z }
	table.sort(dims)
	-- Thinner than 0.6 studs, or no wider than 1.2 studs across.
	return dims[1] > 0.55 and dims[2] > 1.25
end

-- Every part is anchored, smooth and (by default) collidable.
function B.part(parent: any, props: PartProps): any
	local p = Instance.new(props.Class or "Part")
	p.Name = props.Name or "Part"
	p.Anchored = true
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Size = props.Size
	p.CFrame = props.CFrame
	p.Color = B.rgb(props.Color or B.Palette.White)
	p.Material = props.Material or Enum.Material.SmoothPlastic
	if props.Shape then
		p.Shape = props.Shape
	end
	if props.Transparency then
		p.Transparency = props.Transparency
	end
	if props.Reflectance then
		p.Reflectance = props.Reflectance
	end
	if props.CanCollide ~= nil then
		p.CanCollide = props.CanCollide
	end
	if props.CastShadow ~= nil then
		p.CastShadow = props.CastShadow
	else
		p.CastShadow = B.castsShadow(p.Size, p.Material)
	end
	if props.CanTouch ~= nil then
		p.CanTouch = props.CanTouch
	end
	if props.CanQuery ~= nil then
		p.CanQuery = props.CanQuery
	end
	p.Parent = parent
	return p
end

-- Box centred at frame.
function B.box(parent: any, frame: any, size: any, color: { number }, extra: PartProps?): any
	local props: any = extra or {}
	props.Size = size
	props.CFrame = frame
	props.Color = color
	return B.part(parent, props)
end

-- Vertical cylinder (Roblox cylinders lie along X, so we stand them up).
function B.cylinder(
	parent: any,
	frame: any,
	height: number,
	diameter: number,
	color: { number },
	extra: PartProps?
): any
	local props: any = extra or {}
	props.Shape = Enum.PartType.Cylinder
	props.Size = Vector3.new(height, diameter, diameter)
	props.CFrame = frame * CFrame.Angles(0, 0, math.rad(90))
	props.Color = color
	return B.part(parent, props)
end

-- Horizontal cylinder along the frame's X axis.
function B.cylinderX(
	parent: any,
	frame: any,
	length: number,
	diameter: number,
	color: { number },
	extra: PartProps?
): any
	local props: any = extra or {}
	props.Shape = Enum.PartType.Cylinder
	props.Size = Vector3.new(length, diameter, diameter)
	props.CFrame = frame
	props.Color = color
	return B.part(parent, props)
end

function B.ball(parent: any, frame: any, diameter: number, color: { number }, extra: PartProps?): any
	local props: any = extra or {}
	props.Shape = Enum.PartType.Ball
	props.Size = Vector3.new(diameter, diameter, diameter)
	props.CFrame = frame
	props.Color = color
	return B.part(parent, props)
end

function B.wedge(parent: any, frame: any, size: any, color: { number }, extra: PartProps?): any
	local props: any = extra or {}
	props.Class = "WedgePart"
	props.Size = size
	props.CFrame = frame
	props.Color = color
	return B.part(parent, props)
end

function B.model(parent: any, name: string): any
	local m = Instance.new("Model")
	m.Name = name
	m.Parent = parent
	return m
end

function B.folder(parent: any, name: string): any
	local f = Instance.new("Folder")
	f.Name = name
	if parent then
		f.Parent = parent
	end
	return f
end

-- Attachment at a world position (converted through the part's CFrame, so any
-- rotation works). Set CFrame, not Position: CFrame is what the place file
-- stores, a Position set here would be lost when the place is saved.
function B.attachment(part: any, name: string, worldPosition: any): any
	local a = Instance.new("Attachment")
	a.Name = name
	a.CFrame = CFrame.new(part.CFrame:PointToObjectSpace(worldPosition))
	a.Parent = part
	return a
end

function B.light(part: any, color: { number }, range: number, brightness: number?): any
	local l = Instance.new("PointLight")
	l.Color = B.rgb(color)
	l.Range = range
	l.Brightness = brightness or 1.5
	l.Shadows = false
	l.Parent = part
	return l
end

function B.particles(part: any, props: { [string]: any }): any
	local pe = Instance.new("ParticleEmitter")
	pe.Texture = props.Texture or "rbxasset://textures/particles/sparkles_main.dds"
	pe.Rate = props.Rate or 4
	pe.Lifetime = B.NumberRange.new(props.LifeMin or 1, props.LifeMax or 2)
	pe.Speed = B.NumberRange.new(props.SpeedMin or 1, props.SpeedMax or 3)
	pe.SpreadAngle = roblox.Vector2.new(props.Spread or 20, props.Spread or 20)
	pe.Color = B.ColorSequence.new(B.rgb(props.Color or B.Palette.Slime))
	pe.LightEmission = props.LightEmission or 0.6
	pe.Size = B.NumberSequence.new({
		B.NumberSequenceKeypoint.new(0, props.SizeStart or 0.6),
		B.NumberSequenceKeypoint.new(1, props.SizeEnd or 0),
	})
	pe.Transparency = B.NumberSequence.new({
		B.NumberSequenceKeypoint.new(0, 0.1),
		B.NumberSequenceKeypoint.new(1, 1),
	})
	if props.Acceleration then
		pe.Acceleration = props.Acceleration
	end
	if props.EmissionDirection then
		pe.EmissionDirection = props.EmissionDirection
	end
	pe.Parent = part
	return pe
end

B.FONT = roblox.Font.fromEnum(Enum.Font.FredokaOne)

-- A SurfaceGui with one big label. Returns the label.
function B.surfaceText(part: any, face: any, text: string, color: { number }?, props: { [string]: any }?): any
	local options = props or {}
	local gui = Instance.new("SurfaceGui")
	gui.Name = options.GuiName or "SurfaceGui"
	gui.Face = face
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = options.PixelsPerStud or 40
	gui.LightInfluence = options.LightInfluence or 0
	gui.Brightness = options.Brightness or 1.2
	gui.Parent = part
	local label = Instance.new("TextLabel")
	label.Name = options.LabelName or "Label"
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 1)
	label.FontFace = B.FONT
	label.TextScaled = true
	label.TextColor3 = B.rgb(color or B.Palette.White)
	label.Text = text
	if options.Translate == false then
		label.AutoLocalize = false -- (Roblox's automatic translation leaves it out)
	end
	label.TextStrokeTransparency = options.Stroke or 1
	label.TextStrokeColor3 = Color3.fromRGB(30, 30, 45)
	label.Parent = gui
	local pad = Instance.new("UIPadding")
	local p = options.Padding or 0.06
	pad.PaddingTop = UDim.new(p, 0)
	pad.PaddingBottom = UDim.new(p, 0)
	pad.PaddingLeft = UDim.new(p / 2, 0)
	pad.PaddingRight = UDim.new(p / 2, 0)
	pad.Parent = label
	return label
end

-- Helper for laying things out around a plot origin.
function B.at(frame: any, x: number, y: number, z: number): any
	return frame * CFrame.new(x, y, z)
end

return B
