--[[
	Lune script: turns the built place into a JSON scene for the Blender
	renderer (tools/render/render_scene.py), used to make the game icon and
	thumbnails from the game's real models.

	Factory 1 is shown fully built (everything a player can own), a few
	neighbours are part-built, slime blobs ride the belts and some blocky
	players walk around.

	Run from the repository root:
	    lune run tools/export_scene.luau [place.rbxl] [out.json]
]]

local fs = require("@lune/fs")
local process = require("@lune/process")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")

local Catalog = require("../src/shared/Catalog")

local CFrame = roblox.CFrame
local Vector3 = roblox.Vector3
local Color3 = roblox.Color3

local placePath = process.args[1] or "build/SlimeFactoryTycoon.rbxl"
local outPath = process.args[2] or "build/scene.json"

local game = roblox.deserializePlace(fs.readFile(placePath))
local workspace = game:GetService("Workspace")
local templates = game:GetService("ServerStorage"):FindFirstChild("Templates")
assert(templates, "ServerStorage.Templates is missing: build the place first")

local parts = {}
local texts = {}

-- Sign text to show instead of the place file's defaults, per plot.
local OWNERS = {
	Plot1 = { Owner = "YOUR Factory", Bank = "$4.8M" },
	Plot2 = { Owner = "Mia's Factory", Bank = "$12.4K" },
	Plot8 = { Owner = "Leo's Factory", Bank = "$310K" },
	Plot3 = { Owner = "Zoe's Factory", Bank = "$2.1K" },
	Plot7 = { Owner = "Max's Factory", Bank = "$640" },
}
local currentPlot: string? = nil

local function signText(text: string): string?
	if text == "Loading..." then
		return nil
	end
	local owner = currentPlot and OWNERS[currentPlot]
	if owner then
		if text == "Empty Factory" then
			return owner.Owner
		elseif text == "$0" then
			return owner.Bank
		end
	end
	return text
end

local function round(n: number, digits: number?): number
	local m = 10 ^ (digits or 3)
	return math.floor(n * m + 0.5) / m
end

local function rotation(cf): { number }
	local x, y, z = cf.XVector, cf.YVector, cf.ZVector
	-- Row-major 3x3 matrix: columns are the part's local X, Y and Z axes.
	return {
		round(x.X, 5),
		round(y.X, 5),
		round(z.X, 5),
		round(x.Y, 5),
		round(y.Y, 5),
		round(z.Y, 5),
		round(x.Z, 5),
		round(y.Z, 5),
		round(z.Z, 5),
	}
end

local function add(shape: string, cf, size, color, material: string, transparency: number?, name: string?)
	local p = cf.Position
	table.insert(parts, {
		s = shape,
		p = { round(p.X), round(p.Y), round(p.Z) },
		r = rotation(cf),
		z = { round(size.X), round(size.Y), round(size.Z) },
		c = { round(color.R), round(color.G), round(color.B) },
		m = material,
		t = round(transparency or 0, 2),
		n = name,
	})
end

local function shapeOf(part): string
	if part:IsA("WedgePart") then
		return "Wedge"
	elseif part:IsA("CornerWedgePart") then
		return "CornerWedge"
	elseif part:IsA("Part") then
		return part.Shape.Name
	end
	return "Block"
end

local FACE_NAMES = { "Right", "Top", "Back", "Left", "Bottom", "Front" }

-- Big readable signs (SurfaceGui text) become 3D text in Blender.
local function exportTexts(part, cf)
	for _, gui in part:GetChildren() do
		if gui:IsA("SurfaceGui") then
			for _, label in gui:GetDescendants() do
				local text = if label:IsA("TextLabel") then signText(label.Text) else nil
				if text and text ~= "" then
					local face = gui.Face.Name
					assert(table.find(FACE_NAMES, face), "unknown face " .. face)
					local c = label.TextColor3
					table.insert(texts, {
						text = text,
						face = face,
						p = { round(cf.Position.X), round(cf.Position.Y), round(cf.Position.Z) },
						r = rotation(cf),
						z = { round(part.Size.X), round(part.Size.Y), round(part.Size.Z) },
						c = { round(c.R), round(c.G), round(c.B) },
					})
					break -- one label per sign is plenty
				end
			end
		end
	end
end

local function exportPart(part, cf, nameOverride: string?)
	if part.Transparency >= 0.98 then
		return
	end
	add(shapeOf(part), cf, part.Size, part.Color, part.Material.Name, part.Transparency, nameOverride or part.Name)
	exportTexts(part, cf)
end

local function exportTree(root, transform)
	local list = root:GetDescendants()
	if root:IsA("BasePart") then
		table.insert(list, root)
	end
	for _, d in list do
		if d:IsA("BasePart") then
			exportPart(d, if transform then transform * d.CFrame else d.CFrame)
		end
	end
end

---------------------------------------------------------------------------
-- Static world
---------------------------------------------------------------------------

exportTree(workspace.Map)

local plotOrigins = {}
for _, plot in workspace.Plots:GetChildren() do
	local origin = plot:FindFirstChild("Origin")
	plotOrigins[plot.Name] = origin.CFrame
	currentPlot = plot.Name
	for _, child in plot:GetChildren() do
		if child.Name ~= "Items" and child.Name ~= "Buttons" then
			exportTree(child)
		end
	end
	currentPlot = nil
end

---------------------------------------------------------------------------
-- Machines
---------------------------------------------------------------------------

local function attachmentWorld(template, name: string, origin)
	local a = template:FindFirstChild(name, true)
	if a and a:IsA("Attachment") then
		return (origin * a.Parent.CFrame * a.CFrame).Position
	end
	return nil
end

type LineGeo = { Start: any, Dir: any, Length: number, Upgraders: { any }, Droppers: { any } }

-- Builds the given items on a plot and returns the belt geometry for slimes.
local function buildPlot(plotName: string, owned: { [string]: boolean }): { [string]: LineGeo }
	local origin = plotOrigins[plotName]
	local lines: { [string]: LineGeo } = {}
	currentPlot = plotName
	for _, item in Catalog.Items do
		if owned[item.Id] then
			local template = templates:FindFirstChild(item.Id)
			assert(template, "no template for " .. item.Id)
			exportTree(template, origin)
			if item.Kind == "Line" then
				local start = attachmentWorld(template, "BeltStart", origin)
				local sell = attachmentWorld(template, "SellPoint", origin)
				local offset = sell - start
				lines[item.Line] = {
					Start = start,
					Dir = offset.Unit,
					Length = offset.Magnitude,
					Upgraders = {},
					Droppers = {},
				}
			end
		end
	end
	currentPlot = nil
	for _, item in Catalog.Items do
		local line = item.Line and lines[item.Line]
		if owned[item.Id] and line then
			local template = templates:FindFirstChild(item.Id)
			local c = item.Color or { 124, 252, 90 }
			local color = Color3.fromRGB(c[1], c[2], c[3])
			if item.Kind == "Dropper" then
				local drop = attachmentWorld(template, "DropPoint", origin)
				table.insert(line.Droppers, {
					Drop = drop,
					Along = math.clamp((drop - line.Start):Dot(line.Dir), 0, line.Length),
					Color = color,
				})
			elseif item.Kind == "Upgrader" then
				local scan = attachmentWorld(template, "ScanPoint", origin)
				table.insert(line.Upgraders, { Along = (scan - line.Start):Dot(line.Dir), Color = color })
			end
		end
	end
	return lines
end

-- Slime blobs riding each belt, coloured by the dropper they came from and
-- glowing once an upgrader has touched them (like the game's Drops controller).
local function addSlimes(lines: { [string]: LineGeo }, seed: number)
	local rng = roblox.Random and roblox.Random.new(seed) or nil
	local function rand(): number
		if rng then
			return rng:NextNumber()
		end
		seed = (seed * 1103515245 + 12345) % 2147483648
		return seed / 2147483648
	end
	for _, line in lines do
		if #line.Droppers > 0 then
			table.sort(line.Droppers, function(a, b)
				return a.Along < b.Along
			end)
			table.sort(line.Upgraders, function(a, b)
				return a.Along < b.Along
			end)
			local first = line.Droppers[1].Along
			local d = first + rand() * 2
			while d < line.Length - 0.5 do
				local source = line.Droppers[1]
				for _, dropper in line.Droppers do
					if dropper.Along <= d then
						source = dropper
					end
				end
				local color = source.Color
				local size = 1.6
				local material = "SmoothPlastic"
				for _, upgrader in line.Upgraders do
					if upgrader.Along <= d and upgrader.Along > source.Along then
						color = color:Lerp(upgrader.Color, 0.55)
						size *= 1.12
						material = "Neon"
					end
				end
				local pos = line.Start + line.Dir * d
				add("Ball", CFrame.new(pos), Vector3.new(size, size, size), color, material, 0, "Slime")
				d += 3 + rand() * 2.5
			end
			-- One blob mid-fall under every dropper.
			for _, dropper in line.Droppers do
				local landing = line.Start + line.Dir * dropper.Along
				local pos = dropper.Drop:Lerp(landing, 0.45)
				add("Ball", CFrame.new(pos), Vector3.new(1.6, 1.6, 1.6), dropper.Color, "SmoothPlastic", 0, "Slime")
			end
		end
	end
end

local everything = {}
for _, item in Catalog.Items do
	everything[item.Id] = true
end

-- The first n items in buying order (what an early player owns).
local function firstItems(n: number): { [string]: boolean }
	local owned = {}
	local count = 0
	for _, item in Catalog.Items do
		if item.MinRebirth == 0 or item.DefaultOwned then
			if count < n or item.DefaultOwned then
				owned[item.Id] = true
				count += 1
			end
		end
	end
	return owned
end

addSlimes(buildPlot("Plot1", everything), 7)
addSlimes(buildPlot("Plot2", firstItems(14)), 11)
addSlimes(buildPlot("Plot8", firstItems(22)), 13)
addSlimes(buildPlot("Plot3", firstItems(8)), 17)
addSlimes(buildPlot("Plot7", firstItems(5)), 19)

---------------------------------------------------------------------------
-- Players (classic blocky avatars)
---------------------------------------------------------------------------

local SKIN = Color3.fromRGB(245, 205, 48)
local DARK = Color3.fromRGB(27, 42, 53)

local function avatar(cf, shirt, pants, wave: boolean?)
	add("Block", cf * CFrame.new(0, 3, 0), Vector3.new(2, 2, 1), shirt, "SmoothPlastic", 0, "Torso")
	add("Block", cf * CFrame.new(-0.5, 1, 0), Vector3.new(1, 2, 1), pants, "SmoothPlastic", 0, "LeftLeg")
	add("Block", cf * CFrame.new(0.5, 1, 0), Vector3.new(1, 2, 1), pants, "SmoothPlastic", 0, "RightLeg")
	add("Block", cf * CFrame.new(-1.5, 3, 0), Vector3.new(1, 2, 1), SKIN, "SmoothPlastic", 0, "LeftArm")
	if wave then
		local shoulder = cf * CFrame.new(1.5, 3.9, 0) * CFrame.Angles(0, 0, math.rad(150))
		add("Block", shoulder * CFrame.new(0, -0.9, 0), Vector3.new(1, 2, 1), SKIN, "SmoothPlastic", 0, "RightArm")
	else
		add("Block", cf * CFrame.new(1.5, 3, 0), Vector3.new(1, 2, 1), SKIN, "SmoothPlastic", 0, "RightArm")
	end
	add("Block", cf * CFrame.new(0, 4.62, 0), Vector3.new(1.25, 1.25, 1.25), SKIN, "SmoothPlastic", 0, "Head")
	-- Face (front is -Z).
	for _, side in { -1, 1 } do
		add("Ball", cf * CFrame.new(side * 0.25, 4.78, -0.6), Vector3.new(0.2, 0.2, 0.2), DARK, "SmoothPlastic", 0, "Eye")
	end
	add("Block", cf * CFrame.new(0, 4.38, -0.62), Vector3.new(0.5, 0.1, 0.05), DARK, "SmoothPlastic", 0, "Smile")
end

local function onPlot(plotName: string, x: number, z: number, facing: number)
	-- Plot-local position (Catalog coordinates) facing `facing` degrees.
	return plotOrigins[plotName] * CFrame.new(x, 0, z) * CFrame.Angles(0, math.rad(facing), 0)
end

avatar(onPlot("Plot1", 8, 30, 160), Color3.fromRGB(255, 80, 90), Color3.fromRGB(40, 60, 140), true)
avatar(onPlot("Plot1", -18, 24, 200), Color3.fromRGB(70, 170, 255), DARK)
avatar(onPlot("Plot1", 22, 2, 250), Color3.fromRGB(255, 105, 180), Color3.fromRGB(60, 40, 90))
avatar(onPlot("Plot1", 2, 48, 180), Color3.fromRGB(255, 200, 50), Color3.fromRGB(30, 30, 30))
avatar(onPlot("Plot2", 0, 40, 170), Color3.fromRGB(138, 92, 255), DARK)
avatar(onPlot("Plot8", -10, 36, 190), Color3.fromRGB(92, 220, 90), Color3.fromRGB(40, 60, 140))
avatar(CFrame.new(-14, 0.4, 30) * CFrame.Angles(0, math.rad(30), 0), Color3.fromRGB(255, 130, 40), DARK, true)
avatar(CFrame.new(10, 0.4, 34) * CFrame.Angles(0, math.rad(-20), 0), Color3.fromRGB(70, 210, 255), DARK)

---------------------------------------------------------------------------
-- Write
---------------------------------------------------------------------------

local function cframeJson(cf)
	local p = cf.Position
	return { p = { round(p.X), round(p.Y), round(p.Z) }, r = rotation(cf) }
end

local points = {}
for name, origin in plotOrigins do
	points[name] = cframeJson(origin)
end
points.Mascot = cframeJson(CFrame.new(0, 14, 0))

local scene = {
	version = 1,
	parts = parts,
	texts = texts,
	points = points,
}
local dir = string.match(outPath, "^(.*)/[^/]*$")
if dir and not fs.isDir(dir) then
	fs.writeDir(dir)
end
fs.writeFile(outPath, serde.encode("json", scene))
print(string.format("Exported %d parts and %d signs to %s", #parts, #texts, outPath))
