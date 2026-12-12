--!strict
--[[
	Drops
	=====
	Purely visual slime blobs: droppers spit them out, they ride the conveyor,
	change colour as they pass upgraders and pop into the seller. The real
	money is calculated on the server; this just makes it look alive.
	Only plots near the camera are animated, and parts are pooled.

	A plot is read again whenever anything under its Items folder changes:
	on Roblox a model's parts and attachments can arrive after the model
	itself, so a new dropper may have no DropPoint yet when it first shows up.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Format = require(Shared:WaitForChild("Format"))
local Effects = require(script.Parent:WaitForChild("Effects"))

local player = Players.LocalPlayer

local Drops = {}

-- How far the camera may be from a plot's nearest edge for its slime to be
-- animated. The hub's centre is about 145 studs from every plot, so nothing is
-- animated for a player standing there, where the blobs are too small to see.
-- It must stay above the camera's furthest zoom (80 studs), or a player's own
-- slime could stop while they look at their factory from just outside it.
local VIEW_DISTANCE = 100
local MAX_BLOBS = 350
local FALL_TIME = 0.35
local BLOB_SIZE = 1.6
-- Where pooled blobs wait: out of sight under the map, but well above
-- Workspace.FallenPartsDestroyHeight (-500 unless a place changes it).
local HIDDEN = CFrame.new(0, -400, 0)
-- Bought items drop into place for about a second (see PlotVisuals), so a plot
-- that changed is read once more after that, when everything has settled.
local SETTLE_TIME = 1.5

type Upgrader = { Distance: number, Color: Color3, Multiplier: number }

type Line = {
	Key: string,
	Item: Instance,
	Start: Vector3,
	Direction: Vector3,
	Length: number,
	Speed: number,
	SellPoint: Vector3,
	Upgraders: { Upgrader },
	Sold: number,
}

type Dropper = {
	Item: Instance,
	DropPoint: Vector3,
	Line: string,
	Interval: number,
	Value: number,
	Color: Color3,
	NextAt: number,
}

type PlotState = {
	Model: Model,
	-- The plot's ground, for measuring how far away the camera is.
	Ground: CFrame,
	HalfSize: Vector3,
	Lines: { [string]: Line },
	Droppers: { Dropper },
	Dirty: boolean,
	-- When to read the plot once more after a change (nil: nothing pending).
	SettleAt: number?,
	-- Lines whose machine was removed since the last rebuild (a rebirth, or the
	-- owner leaving): the slime riding them goes too, even if the same line is
	-- already back.
	Cleared: { [string]: boolean },
}

type Blob = {
	Part: BasePart,
	Plot: PlotState,
	Line: Line,
	Falling: boolean,
	T: number,
	From: Vector3,
	To: Vector3,
	Distance: number,
	NextUpgrader: number,
	Value: number,
}

local plots: { PlotState } = {}
local blobs: { Blob } = {}
local pool: { BasePart } = {}
local folder: Folder

-- Reused every frame to avoid garbage.
local moveParts: { BasePart } = {}
local moveFrames: { CFrame } = {}

local function getPart(): BasePart
	local part = table.remove(pool)
	if part then
		return part
	end
	local p = Instance.new("Part")
	p.Name = "Slime"
	p.Shape = Enum.PartType.Ball
	p.Size = Vector3.new(BLOB_SIZE, BLOB_SIZE, BLOB_SIZE)
	p.Material = Enum.Material.SmoothPlastic
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.CastShadow = false
	p.CFrame = HIDDEN
	p.Parent = folder
	return p
end

local function releasePart(part: BasePart)
	part.CFrame = HIDDEN
	table.insert(pool, part)
end

local function attachmentPosition(root: Instance, name: string): Vector3?
	local a = root:FindFirstChild(name, true)
	if a and a:IsA("Attachment") then
		return a.WorldPosition
	end
	return nil
end

local function num(instance: Instance, name: string, default: number): number
	local v = instance:GetAttribute(name)
	return if type(v) == "number" then v else default
end

-- Removes every blob on the plot's given line (or on all its lines).
local function releaseBlobs(state: PlotState, lineKey: string?)
	local i = 1
	while i <= #blobs do
		local blob = blobs[i]
		if blob.Plot == state and (lineKey == nil or blob.Line.Key == lineKey) then
			releasePart(blob.Part)
			blobs[i] = blobs[#blobs]
			blobs[#blobs] = nil
		else
			i += 1
		end
	end
end

local function rebuild(state: PlotState)
	state.Dirty = false
	local oldLines, oldDroppers = state.Lines, state.Droppers
	local cleared = state.Cleared
	state.Cleared = {}
	local lines: { [string]: Line } = {}
	local droppers: { Dropper } = {}
	local items = state.Model:FindFirstChild("Items")
	if not items then
		state.Lines, state.Droppers = lines, droppers
		releaseBlobs(state)
		return
	end
	-- A dropper that is still there keeps its rhythm, so buying something
	-- doesn't make every dropper on the plot pause.
	local nextAt: { [Instance]: number } = {}
	for _, dropper in oldDroppers do
		nextAt[dropper.Item] = dropper.NextAt
	end
	-- Lines first.
	for _, item in items:GetChildren() do
		if item:GetAttribute("Kind") == "Line" then
			local key = item:GetAttribute("Line")
			local start = attachmentPosition(item, "BeltStart")
			local sell = attachmentPosition(item, "SellPoint")
			if type(key) == "string" and start and sell then
				local offset = sell - start
				-- Slime sold since the last "+$" popup still counts.
				local old = if cleared[key] then nil else oldLines[key]
				lines[key] = {
					Key = key,
					Item = item,
					Start = start,
					Direction = offset.Unit,
					Length = offset.Magnitude,
					Speed = num(item, "Speed", 9),
					SellPoint = sell,
					Upgraders = {},
					Sold = if old then old.Sold else 0,
				}
			end
		end
	end
	for _, item in items:GetChildren() do
		local kind = item:GetAttribute("Kind")
		local key = item:GetAttribute("Line")
		local line = if type(key) == "string" then lines[key] else nil
		if line and kind == "Upgrader" then
			local scan = attachmentPosition(item, "ScanPoint")
			local glow = item:GetAttribute("GlowColor")
			if scan then
				table.insert(line.Upgraders, {
					Distance = (scan - line.Start):Dot(line.Direction),
					Color = if typeof(glow) == "Color3" then glow else Color3.new(1, 1, 1),
					Multiplier = num(item, "Multiplier", 1),
				})
			end
		elseif line and kind == "Dropper" then
			local point = attachmentPosition(item, "DropPoint")
			local color = item:GetAttribute("SlimeColor")
			if point then
				table.insert(droppers, {
					Item = item,
					DropPoint = point,
					Line = key :: string,
					Interval = num(item, "Interval", 2),
					Value = num(item, "Value", 1),
					Color = if typeof(color) == "Color3" then color else Color3.fromRGB(124, 252, 90),
					NextAt = nextAt[item] or os.clock() + math.random() * 1.5,
				})
			end
		end
	end
	for _, line in lines do
		table.sort(line.Upgraders, function(a: Upgrader, b: Upgrader): boolean
			return a.Distance < b.Distance
		end)
	end
	state.Lines, state.Droppers = lines, droppers

	-- Blobs already riding this plot's belts: move them onto the rebuilt line,
	-- or remove them if their belt is gone or was replaced (after a rebirth the
	-- starter belt is back at once, but the old factory's slime must not keep
	-- "selling" on it).
	local i = 1
	while i <= #blobs do
		local blob = blobs[i]
		if blob.Plot == state then
			local line = if cleared[blob.Line.Key] then nil else lines[blob.Line.Key]
			if line then
				blob.Line = line
				local nextUpgrader = 1
				while nextUpgrader <= #line.Upgraders and line.Upgraders[nextUpgrader].Distance < blob.Distance do
					nextUpgrader += 1
				end
				blob.NextUpgrader = nextUpgrader
				i += 1
			else
				releasePart(blob.Part)
				blobs[i] = blobs[#blobs]
				blobs[#blobs] = nil
			end
		else
			i += 1
		end
	end
end

local function ownerOf(state: PlotState): Player?
	local userId = state.Model:GetAttribute("OwnerUserId")
	if type(userId) == "number" and userId > 0 then
		return Players:GetPlayerByUserId(userId)
	end
	return nil
end

local function spawnBlob(state: PlotState, dropper: Dropper)
	local line = state.Lines[dropper.Line]
	if not line or #blobs >= MAX_BLOBS then
		return
	end
	local along = math.clamp((dropper.DropPoint - line.Start):Dot(line.Direction), 0, line.Length)
	local landing = line.Start + line.Direction * along
	local part = getPart()
	part.Color = dropper.Color
	part.Material = Enum.Material.SmoothPlastic
	part.Size = Vector3.new(BLOB_SIZE, BLOB_SIZE, BLOB_SIZE)
	local nextUpgrader = 1
	while nextUpgrader <= #line.Upgraders and line.Upgraders[nextUpgrader].Distance < along do
		nextUpgrader += 1
	end
	table.insert(blobs, {
		Part = part,
		Plot = state,
		Line = line,
		Falling = true,
		T = 0,
		From = dropper.DropPoint,
		To = landing,
		Distance = along,
		NextUpgrader = nextUpgrader,
		Value = dropper.Value,
	})
end

-- Distance from a point to the nearest edge of the plot's ground (0 inside).
local function distanceToPlot(state: PlotState, point: Vector3): number
	local p = state.Ground:PointToObjectSpace(point)
	local half = state.HalfSize
	local dx = math.max(math.abs(p.X) - half.X, 0)
	local dy = math.max(math.abs(p.Y) - half.Y, 0)
	local dz = math.max(math.abs(p.Z) - half.Z, 0)
	return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function onHeartbeat(dt: number)
	local camera = Workspace.CurrentCamera
	if not camera then
		return
	end
	local camPos = camera.CFrame.Position
	local now = os.clock()

	for _, state in plots do
		if state.SettleAt and now >= state.SettleAt then
			state.SettleAt = nil
			state.Dirty = true
		end
		if state.Dirty then
			rebuild(state)
		end
		if distanceToPlot(state, camPos) < VIEW_DISTANCE then
			local owner = ownerOf(state)
			local turbo = owner ~= nil and owner:GetAttribute("Pass_TurboDroppers") == true
			-- The Slime Lab's Fast Drip upgrade (1 = not upgraded).
			local speed = if owner then owner:GetAttribute("DropperSpeed") else nil
			local faster = (if turbo then 1.5 else 1) * (if type(speed) == "number" and speed > 1 then speed else 1)
			for _, dropper in state.Droppers do
				if now >= dropper.NextAt then
					local interval = dropper.Interval / faster
					if now - dropper.NextAt > interval * 2 then
						-- The plot was out of view for a while. Start again at a
						-- random point in the cycle and drop nothing now, or every
						-- dropper would fire in this frame and then stay in step.
						dropper.NextAt = now + math.random() * interval
					else
						dropper.NextAt += interval
						spawnBlob(state, dropper)
					end
				end
			end
		end
	end

	local parts, frames = moveParts, moveFrames
	table.clear(parts)
	table.clear(frames)
	local i = 1
	while i <= #blobs do
		local blob = blobs[i]
		local line = blob.Line
		local remove = false
		local position: Vector3
		if blob.Falling then
			blob.T += dt / FALL_TIME
			local t = math.min(1, blob.T)
			position = blob.From:Lerp(blob.To, t * t)
			if t >= 1 then
				blob.Falling = false
			end
		else
			blob.Distance += line.Speed * dt
			while
				blob.NextUpgrader <= #line.Upgraders and blob.Distance >= line.Upgraders[blob.NextUpgrader].Distance
			do
				local upgrader = line.Upgraders[blob.NextUpgrader]
				blob.Part.Color = blob.Part.Color:Lerp(upgrader.Color, 0.55)
				blob.Part.Material = Enum.Material.Neon
				blob.Part.Size *= 1.12
				blob.Value *= upgrader.Multiplier
				blob.NextUpgrader += 1
			end
			if blob.Distance >= line.Length then
				remove = true
				line.Sold += blob.Value
			end
			position = line.Start + line.Direction * blob.Distance
		end
		if remove then
			releasePart(blob.Part)
			blobs[i] = blobs[#blobs]
			blobs[#blobs] = nil
		else
			table.insert(parts, blob.Part)
			table.insert(frames, CFrame.new(position))
			i += 1
		end
	end
	if #parts > 0 then
		Workspace:BulkMoveTo(parts, frames, Enum.BulkMoveMode.FireCFrameChanged)
	end
end

local function sellPopups()
	while true do
		task.wait(1.5)
		local id = player:GetAttribute("PlotId")
		local mult = player:GetAttribute("Multiplier")
		local m = if type(mult) == "number" then mult else 1
		for _, state in plots do
			local isMine = state.Model.Name == "Plot" .. tostring(id)
			for _, line in state.Lines do
				if isMine and line.Sold > 0 then
					Effects.FloatText(line.SellPoint + Vector3.new(0, 7, 0), "+" .. Format.Money(line.Sold * m), nil, 6)
				end
				line.Sold = 0
			end
		end
	end
end

function Drops.Start()
	local existing = Workspace:FindFirstChild("SlimeDrops")
	if existing then
		existing:Destroy()
	end
	folder = Instance.new("Folder")
	folder.Name = "SlimeDrops"
	folder.Parent = Workspace

	local plotFolder = Workspace:WaitForChild("Plots")
	for _, model in plotFolder:GetChildren() do
		if model:IsA("Model") then
			local base = model:FindFirstChild("Base")
			local state: PlotState = {
				Model = model,
				Ground = if base and base:IsA("BasePart") then base.CFrame else model:GetPivot(),
				HalfSize = if base and base:IsA("BasePart") then base.Size / 2 else Vector3.zero,
				Lines = {},
				Droppers = {},
				Dirty = true,
				SettleAt = nil,
				Cleared = {},
			}
			table.insert(plots, state)
			local items = model:WaitForChild("Items", 10)
			if items then
				-- Any change, however deep: parts and attachments can arrive
				-- after their model. The rebuild itself runs once, on the next frame.
				local function changed()
					state.Dirty = true
					state.SettleAt = os.clock() + SETTLE_TIME
				end
				items.DescendantAdded:Connect(changed)
				items.DescendantRemoving:Connect(changed)
				items.ChildRemoved:Connect(function(child)
					for key, line in state.Lines do
						if line.Item == child then
							state.Cleared[key] = true
						end
					end
					changed()
				end)
			end
			-- A rebirth empties the factory: its slime goes with it.
			model:GetAttributeChangedSignal("Rebirths"):Connect(function()
				for key in state.Lines do
					state.Cleared[key] = true
				end
				state.Dirty = true
			end)
		end
	end

	RunService.Heartbeat:Connect(onHeartbeat)
	task.spawn(sellPopups)
end

return Drops
