--[[
	Lune script: builds the static world and item templates as .rbxm files in
	assets/, then sanity-checks the plot layout (buy buttons must not sit
	inside machines, walls or each other).

	Run from the repository root:  lune run tools/build_world.luau
]]

local fs = require("@lune/fs")
local roblox = require("@lune/roblox")
local process = require("@lune/process")

local B = require("./lib/Build")
local Items = require("./lib/Items")
local World = require("./lib/World")
local Catalog = require("../src/shared/Catalog")

local Vector3 = B.Vector3

local templates = Items.BuildAll()
local plots = World.BuildPlots()
local map = World.BuildMap()

---------------------------------------------------------------------------
-- Layout checks
---------------------------------------------------------------------------

type Box = { min: any, max: any, name: string }

local function partBox(part: any, label: string): Box
	local cf = part.CFrame
	local s = part.Size / 2
	local r, u, l = cf.RightVector, cf.UpVector, cf.LookVector
	local ex = math.abs(r.X) * s.X + math.abs(u.X) * s.Y + math.abs(l.X) * s.Z
	local ey = math.abs(r.Y) * s.X + math.abs(u.Y) * s.Y + math.abs(l.Y) * s.Z
	local ez = math.abs(r.Z) * s.X + math.abs(u.Z) * s.Y + math.abs(l.Z) * s.Z
	local p = cf.Position
	return {
		min = Vector3.new(p.X - ex, p.Y - ey, p.Z - ez),
		max = Vector3.new(p.X + ex, p.Y + ey, p.Z + ez),
		name = label .. "/" .. part.Name,
	}
end

local problems = {}
local function problem(text: string)
	table.insert(problems, text)
end

-- Solid things a player could bump into at walking height.
local obstacles: { Box } = {}
for _, template in templates:GetChildren() do
	for _, d in template:GetDescendants() do
		if d:IsA("BasePart") then
			local box = partBox(d, template.Name)
			local isFlat = box.max.Y <= 0.6
			if not isFlat and box.min.Y < 7 then
				table.insert(obstacles, box)
			end
		end
	end
end

-- Fixed plot furniture, measured from plot 1 converted back into plot space.
local plot1 = plots:FindFirstChild("Plot1")
local plotFrame = World.PlotCFrame(1)
for _, d in plot1:GetDescendants() do
	if d:IsA("BasePart") and d.Name ~= "Base" and d.Name ~= "Origin" and d.Name ~= "Spawn" and d.Name ~= "Curb" then
		local localCF = plotFrame:ToObjectSpace(d.CFrame)
		local fake = { CFrame = localCF, Size = d.Size, Name = d.Name }
		local box = partBox(fake, "Plot")
		if box.min.Y < 7 then
			table.insert(obstacles, box)
		end
	end
end

local BUTTON_RADIUS = 2.8
local buttons = {}
for _, item in Catalog.Items do
	if item.Button then
		local x, z = item.Button[1], item.Button[2]
		table.insert(buttons, { id = item.Id, x = x, z = z })
		if math.abs(x) > Catalog.PlotSize.X / 2 - 3 or math.abs(z) > Catalog.PlotSize.Z / 2 - 3 then
			problem(item.Id .. " button is outside the plot")
		end
		for _, box in obstacles do
			local cx = math.clamp(x, box.min.X, box.max.X)
			local cz = math.clamp(z, box.min.Z, box.max.Z)
			local dist = math.sqrt((cx - x) ^ 2 + (cz - z) ^ 2)
			if dist < BUTTON_RADIUS + 0.3 then
				problem(string.format("%s button (%g, %g) overlaps %s", item.Id, x, z, box.name))
			end
		end
	end
end
for i = 1, #buttons do
	for j = i + 1, #buttons do
		local a, b = buttons[i], buttons[j]
		local d = math.sqrt((a.x - b.x) ^ 2 + (a.z - b.z) ^ 2)
		if d < BUTTON_RADIUS * 2 + 0.5 then
			problem(string.format("buttons %s and %s are too close (%.1f studs)", a.id, b.id, d))
		end
	end
end
-- The spawn point must be clear.
local spawn = Catalog.Layout.Spawn
for _, box in obstacles do
	if
		spawn[1] > box.min.X - 2
		and spawn[1] < box.max.X + 2
		and spawn[2] > box.min.Z - 2
		and spawn[2] < box.max.Z + 2
	then
		problem("spawn point is blocked by " .. box.name)
	end
end

-- Every template must be complete.
for _, item in Catalog.Items do
	local t = templates:FindFirstChild(item.Id)
	if not t then
		problem("missing template " .. item.Id)
	elseif item.Kind == "Dropper" and not t:FindFirstChild("DropPoint", true) then
		problem(item.Id .. " has no DropPoint")
	elseif item.Kind == "Upgrader" and not t:FindFirstChild("ScanPoint", true) then
		problem(item.Id .. " has no ScanPoint")
	elseif item.Kind == "Line" then
		for _, name in { "BeltStart", "BeltEnd", "SellPoint" } do
			if not t:FindFirstChild(name, true) then
				problem(item.Id .. " has no " .. name)
			end
		end
	end
end

---------------------------------------------------------------------------
-- Output
---------------------------------------------------------------------------

local function countParts(root: any): number
	local n = 0
	for _, d in root:GetDescendants() do
		if d:IsA("BasePart") then
			n += 1
		end
	end
	return n
end

if #problems > 0 then
	print("LAYOUT PROBLEMS:")
	for _, p in problems do
		print("  - " .. p)
	end
	process.exit(1)
end

fs.writeDir("assets")
fs.writeFile("assets/Templates.rbxm", roblox.serializeModel({ templates }))
fs.writeFile("assets/Plots.rbxm", roblox.serializeModel({ plots }))
fs.writeFile("assets/Map.rbxm", roblox.serializeModel({ map }))

local templateParts = countParts(templates)
print(string.format("Templates: %d items, %d parts", #templates:GetChildren(), templateParts))
print(string.format("Plots: %d plots, %d parts", #plots:GetChildren(), countParts(plots)))
print(string.format("Map: %d parts", countParts(map)))
print(string.format("Worst case (8 full plots): ~%d parts", countParts(map) + countParts(plots) + templateParts * 8))
print("Layout checks passed.")
