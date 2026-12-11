--!strict
-- Lightweight world-space effects: floating "+$" text and sparkle bursts.

local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local Effects = {}

local FONT = Enum.Font.FredokaOne
local active = 0
local MAX_ACTIVE = 40
-- Floating text can't be seen from further than this (its BillboardGui's
-- MaxDistance), so beyond it, plus a little room for a moving camera, it isn't
-- built at all.
local TEXT_MAX_DISTANCE = 80
local TEXT_BUILD_DISTANCE = TEXT_MAX_DISTANCE + 10

local function anchorAt(position: Vector3): Attachment
	local a = Instance.new("Attachment")
	a.WorldPosition = position
	a.Parent = Workspace.Terrain
	return a
end

function Effects.FloatText(position: Vector3, text: string, color: Color3?, size: number?)
	if active >= MAX_ACTIVE then
		return
	end
	local camera = Workspace.CurrentCamera
	if camera and (camera.CFrame.Position - position).Magnitude > TEXT_BUILD_DISTANCE then
		return
	end
	active += 1
	local anchor = anchorAt(position)
	local gui = Instance.new("BillboardGui")
	gui.Size = UDim2.fromScale(size or 6, (size or 6) * 0.35)
	gui.LightInfluence = 0
	gui.MaxDistance = TEXT_MAX_DISTANCE
	gui.Adornee = anchor
	gui.Parent = anchor
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 1)
	label.Font = FONT
	label.TextScaled = true
	label.Text = text
	label.AutoLocalize = false -- (always an amount: nothing to translate)
	label.TextColor3 = color or Color3.fromRGB(130, 255, 140)
	label.TextStrokeTransparency = 0.2
	label.Parent = gui
	local info = TweenInfo.new(1.1, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	TweenService:Create(gui, info, { StudsOffsetWorldSpace = Vector3.new(0, 3.5, 0) }):Play()
	TweenService:Create(label, info, { TextTransparency = 1, TextStrokeTransparency = 1 }):Play()
	task.delay(1.15, function()
		anchor:Destroy()
		active -= 1
	end)
end

function Effects.Sparkle(position: Vector3, color: Color3?, amount: number?)
	local anchor = anchorAt(position)
	local emitter = Instance.new("ParticleEmitter")
	emitter.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	emitter.Color = ColorSequence.new(color or Color3.fromRGB(255, 230, 120))
	emitter.LightEmission = 1
	emitter.Lifetime = NumberRange.new(0.5, 0.9)
	emitter.Speed = NumberRange.new(8, 14)
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1.2),
		NumberSequenceKeypoint.new(1, 0),
	})
	emitter.Enabled = false
	emitter.Parent = anchor
	emitter:Emit(amount or 30)
	task.delay(1.2, function()
		anchor:Destroy()
	end)
end

return Effects
