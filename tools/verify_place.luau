--[[
	Opens the built place file and checks that everything the scripts expect is
	really in it. Run from the repository root after `rojo build`:
	    lune run tools/verify_place.luau [path/to/place.rbxl]
]]

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")
local roblox = require("@lune/roblox")

local Harness = require("../tests/harness")
local Visuals = require("./lib/Visuals")
local Catalog = Harness.Shared("Catalog")

local path = process.args[1] or "build/SlimeFactoryTycoon.rbxl"
local game = roblox.deserializePlace(fs.readFile(path))

local problems: { string } = {}
local function check(condition: any, message: string)
	if not condition then
		table.insert(problems, message)
	end
end

local function child(parent: any, name: string, className: string?): any
	if parent == nil then
		return nil
	end
	local found = parent:FindFirstChild(name)
	check(found ~= nil, parent:GetFullName() .. " is missing " .. name)
	if found and className then
		check(found:IsA(className), found:GetFullName() .. " should be a " .. className .. ", is " .. found.ClassName)
	end
	return found
end

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local ServerStorage = game:GetService("ServerStorage")
local StarterPlayer = game:GetService("StarterPlayer")

-- Chat: the place opts out of Roblox's updated chat for now, so the VIP chat
-- tag keeps working until Roblox makes the update compulsory (2027).
local TextChatService = game:GetService("TextChatService")
local chatOk, integrated = pcall(function()
	return (TextChatService :: any).PlatformIntegratedChat
end)
check(
	chatOk and integrated ~= nil and integrated.Name == "Disabled",
	"TextChatService.PlatformIntegratedChat should be Disabled (default.project.json), is " .. tostring(integrated)
)
local Workspace = game:GetService("Workspace")
local Lighting = game:GetService("Lighting")

---------------------------------------------------------------------------
-- Scripts
---------------------------------------------------------------------------

local shared = child(ReplicatedStorage, "Shared", "Folder")
for _, name in { "Catalog", "Config", "Format", "Logic", "Net" } do
	child(shared, name, "ModuleScript")
end

local server = child(ServerScriptService, "Server", "Folder")
child(server, "Main", "Script")
child(server, "Codes", "ModuleScript")
local services = child(server, "Services", "Folder")
for _, name in {
	"DataService",
	"PlotService",
	"TycoonService",
	"MarketService",
	"RewardsService",
	"BonusService",
	"LeaderboardService",
	"AchievementService",
	"AdRewardService",
} do
	child(services, name, "ModuleScript")
end
child(services, "ReferralService", "ModuleScript")
child(services, "EventService", "ModuleScript")

local playerScripts = child(StarterPlayer, "StarterPlayerScripts")
local client = child(playerScripts, "Client", "Folder")
child(client, "Main", "LocalScript")
local controllers = child(client, "Controllers", "Folder")
for _, name in { "Sound", "Notify", "Hud", "Shop", "Menus", "Effects", "PlotVisuals", "Drops", "Chat" } do
	child(controllers, name, "ModuleScript")
end
child(controllers, "EventBanner", "ModuleScript")
local ui = child(client, "UI", "Folder")
child(ui, "Components", "ModuleScript")
child(ui, "Theme", "ModuleScript")

-- Every script must compile, and everything it requires by name must exist.
local scripts = {}
local moduleNames: { [string]: boolean } = {}
for _, inst in game:GetDescendants() do
	if inst:IsA("LuaSourceContainer") then
		table.insert(scripts, inst)
		if inst:IsA("ModuleScript") then
			moduleNames[inst.Name] = true
		end
	end
end
check(#scripts >= 25, "expected at least 25 scripts, found " .. #scripts)

local remotes = child(ReplicatedStorage, "Remotes", "Folder")
local requireCount, remoteUses = 0, 0
for _, inst in scripts do
	local source: string = inst.Source
	local ok, err = pcall(luau.compile, source)
	check(ok, inst:GetFullName() .. " does not compile: " .. tostring(err))
	for name in string.gmatch(source, 'require%([%w_%.:]-WaitForChild%("([%w_]+)"%)%)') do
		check(moduleNames[name], inst:GetFullName() .. " requires missing module " .. name)
		requireCount += 1
	end
	for name in string.gmatch(source, 'Net%.Event%("([%w_]+)"%)') do
		local remote = remotes and remotes:FindFirstChild(name)
		check(remote and remote:IsA("RemoteEvent"), inst:GetFullName() .. " uses missing RemoteEvent " .. name)
		remoteUses += 1
	end
	for name in string.gmatch(source, 'Net%.Function%("([%w_]+)"%)') do
		local remote = remotes and remotes:FindFirstChild(name)
		check(remote and remote:IsA("RemoteFunction"), inst:GetFullName() .. " uses missing RemoteFunction " .. name)
		remoteUses += 1
	end
	-- Menus call RemoteFunctions through a small helper: ask("Name", ...).
	for name in string.gmatch(source, '[^%w_]ask%("([%w_]+)"') do
		local remote = remotes and remotes:FindFirstChild(name)
		check(remote and remote:IsA("RemoteFunction"), inst:GetFullName() .. " asks missing RemoteFunction " .. name)
		remoteUses += 1
	end
end

check(requireCount >= 50, "the require check matched too few calls; is its pattern still right?")
check(remoteUses >= 10, "the remote check matched too few calls; is its pattern still right?")

---------------------------------------------------------------------------
-- Item templates
---------------------------------------------------------------------------

local NEEDED_ATTACHMENTS = {
	Line = { "BeltStart", "BeltEnd", "SellPoint" },
	Dropper = { "DropPoint" },
	Upgrader = { "ScanPoint" },
	Generator = { "CashPoint" },
	Decor = {},
}

-- Template-space position of an attachment (templates are built around the plot origin).
local function attachmentPoint(template: any, name: string): any
	local a = template:FindFirstChild(name, true)
	if a and a:IsA("Attachment") and a.Parent:IsA("BasePart") then
		return (a.Parent.CFrame * a.CFrame).Position
	end
	return nil
end

local templates = child(ServerStorage, "Templates", "Folder")
local templateParts = 0
local attachmentChecks = 0
for _, item in Catalog.Items do
	local template = child(templates, item.Id, "Model")
	if template then
		local parts = 0
		for _, d in template:GetDescendants() do
			if d:IsA("BasePart") then
				parts += 1
				check(d.Anchored, d:GetFullName() .. " is not anchored")
			end
		end
		check(parts > 0, item.Id .. " template has no parts")
		templateParts += parts
		for _, attachmentName in NEEDED_ATTACHMENTS[item.Kind] do
			local a = template:FindFirstChild(attachmentName, true)
			check(a and a:IsA("Attachment"), item.Id .. " template needs attachment " .. attachmentName)
		end
		-- Attachments must be where the game expects them (the slime visuals
		-- ride from BeltStart to SellPoint and fall from each DropPoint).
		local line = item.Line and Catalog.Lines[item.Line]
		if item.Kind == "Line" and line then
			local start = attachmentPoint(template, "BeltStart")
			local sell = attachmentPoint(template, "SellPoint")
			if start and sell then
				check(
					math.abs(start.X - line.BeltStartX) < 1 and (sell - start).Magnitude > 40,
					item.Id .. " belt attachments are misplaced (BeltStart " .. tostring(start) .. ", SellPoint " .. tostring(sell) .. ")"
				)
				attachmentChecks += 1
			end
		elseif item.Kind == "Dropper" and line then
			local drop = attachmentPoint(template, "DropPoint")
			if drop then
				check(
					drop.Y > line.BeltTopY + 2 and math.abs(drop.Z - line.Z) < 1,
					item.Id .. " DropPoint is not above its belt (" .. tostring(drop) .. ")"
				)
				attachmentChecks += 1
			end
		elseif item.Kind == "Upgrader" and line then
			local scan = attachmentPoint(template, "ScanPoint")
			if scan then
				check(
					math.abs(scan.Z - line.Z) < 1 and math.abs(scan.Y - (line.BeltTopY + 0.8)) < 1,
					item.Id .. " ScanPoint is not on its belt (" .. tostring(scan) .. ")"
				)
				attachmentChecks += 1
			end
		end
	end
end
check(attachmentChecks >= 20, "the attachment position check matched too few items")

---------------------------------------------------------------------------
-- World
---------------------------------------------------------------------------

local plots = child(Workspace, "Plots")
local plotCount = 0
for i = 1, 8 do
	local plot = child(plots, "Plot" .. i, "Model")
	if plot then
		plotCount += 1
		child(plot, "Origin", "BasePart")
		child(plot, "Spawn", "BasePart")
		child(plot, "Items", "Folder")
		child(plot, "Buttons", "Folder")
		local pad = child(plot, "CollectPad", "BasePart")
		local collectGui = child(pad, "CollectGui", "BillboardGui")
		child(collectGui, "Amount", "TextLabel")
		local register = child(plot, "CashRegister")
		check(register and register:FindFirstChild("BankAmount", true), "Plot" .. i .. " register needs BankAmount")
		check(plot:FindFirstChild("OwnerLabel", true), "Plot" .. i .. " needs an OwnerLabel")
		check(plot:GetAttribute("PlotId") == i, "Plot" .. i .. " needs attribute PlotId = " .. i)
	end
end
check(plotCount == 8, "expected 8 plots")

local map = child(Workspace, "Map")
local boards = child(map, "Leaderboards")
for _, name in { "EarnedBoard", "RebirthBoard" } do
	local board = child(boards, name)
	check(board and board:FindFirstChild("List", true), name .. " needs a List frame")
	check(board and board:FindFirstChild("Status", true), name .. " needs a Status label")
end

local spawns = 0
local worldParts = 0
for _, root in { map, plots } do
	if root then
		for _, d in root:GetDescendants() do
			if d:IsA("BasePart") then
				worldParts += 1
				check(d.Anchored, d:GetFullName() .. " is not anchored and would fall")
			end
			if d:IsA("SpawnLocation") then
				spawns += 1
			end
		end
	end
end
check(spawns >= 1, "the map needs at least one SpawnLocation")

---------------------------------------------------------------------------
-- How it looks: mistakes that only show in Roblox itself (tools/lib/Visuals).
-- The whole map, plus every item standing where it is built on plot 1.
---------------------------------------------------------------------------

local visualEntries: { any } = {}
local function addEntries(root: any, owner: string, transform: any?)
	for _, d in root:GetDescendants() do
		if d:IsA("BasePart") then
			table.insert(visualEntries, {
				Part = d,
				CFrame = if transform then transform * d.CFrame else d.CFrame,
				Owner = owner,
			})
		end
	end
end
if map then
	addEntries(map, "Map")
end
local plot1 = plots and plots:FindFirstChild("Plot1")
local plot1Origin = plot1 and plot1:FindFirstChild("Origin")
if plot1 and plot1Origin and templates then
	addEntries(plot1, "Plot1")
	for _, item in Catalog.Items do
		local template = templates:FindFirstChild(item.Id)
		if template then
			addEntries(template, item.Id, plot1Origin.CFrame)
		end
	end
end
check(#visualEntries >= 500, "the look checks found too few parts (" .. #visualEntries .. ")")
local visualProblems = 0
for _, list in {
	Visuals.HiddenInGlass(visualEntries),
	Visuals.CoveredSigns(visualEntries),
	Visuals.CoplanarFaces(visualEntries),
} do
	for _, problem in list do
		visualProblems += 1
		check(false, problem)
	end
end

-- The Neon Sign hangs on the back wall: its text must face into the factory
-- (towards the gate), where players stand.
local neonSign = templates and templates:FindFirstChild("NeonSign")
local signGuis = 0
if neonSign and plot1Origin then
	for _, d in neonSign:GetDescendants() do
		if d:IsA("SurfaceGui") then
			signGuis += 1
			local entry = { Part = d.Parent, CFrame = plot1Origin.CFrame * d.Parent.CFrame }
			local inward = plot1Origin.CFrame:VectorToWorldSpace(roblox.Vector3.new(0, 0, 1))
			local normal = Visuals.FaceNormal(entry, d)
			check(
				normal.X * inward.X + normal.Y * inward.Y + normal.Z * inward.Z > 0.99,
				"the Neon Sign's text faces away from the factory floor"
			)
		end
	end
end
check(signGuis >= 1, "the Neon Sign has no text")

for _, name in { "Atmosphere", "Bloom", "ColorCorrection", "SunRays" } do
	child(Lighting, name)
end

-- The client scripts expect every plot to exist from the start (they hook the
-- plots once, after game.Loaded), which only holds with streaming off.
check(Workspace.StreamingEnabled == false, "Workspace.StreamingEnabled must be off: the client scripts expect every plot to be there")

---------------------------------------------------------------------------
-- Sounds: a built-in "rbxasset://" file must be one the Roblox client still
-- ships (content/sounds in the client's file manifest), or it plays nothing.
---------------------------------------------------------------------------

local SHIPPED_SOUNDS = {
	"action_falling.ogg",
	"action_footsteps_plastic.mp3",
	"action_get_up.mp3",
	"action_jump.mp3",
	"action_jump_land.mp3",
	"action_swim.mp3",
	"impact_explosion_03.mp3",
	"impact_water.mp3",
	"oof.ogg",
	"ouch.ogg",
	"volume_slider.ogg",
}
-- The place's own Config (it requires nothing), not the one in src/: the place
-- may have been built from older files, or edited and saved in Studio.
local configModule = shared and shared:FindFirstChild("Config")
local loaded, placeConfig = pcall(function()
	return luau.load(configModule.Source, { debugName = "Config" })()
end)
check(loaded and type(placeConfig) == "table", "Shared.Config could not be run: " .. tostring(placeConfig))
local Config = if loaded and type(placeConfig) == "table" then placeConfig else { Music = "", Sounds = {} }
local soundIds: { [string]: string } = { Music = Config.Music }
for name, info in Config.Sounds do
	soundIds[name] = info.Id
	check(info.Speed > 0 and info.Volume > 0, "sound " .. name .. " needs a Speed and Volume above 0")
end
for name, id in soundIds do
	local file = string.match(id, "^rbxasset://sounds/(.+)$")
	if file then
		check(table.find(SHIPPED_SOUNDS, file) ~= nil, "sound " .. name .. " uses " .. id .. ", which Roblox no longer ships")
	else
		check(id == "" or string.match(id, "^rbxassetid://%d+$") ~= nil, "sound " .. name .. " has an odd id: " .. id)
	end
end

---------------------------------------------------------------------------

print(
	string.format(
		"%s: %d scripts (%d requires, %d remote uses checked), %d item templates (%d parts), %d plots, %d world parts, %d spawn points",
		path,
		#scripts,
		requireCount,
		remoteUses,
		#Catalog.Items,
		templateParts,
		plotCount,
		worldParts,
		spawns
	)
)
if #problems > 0 then
	for _, p in problems do
		print("PROBLEM: " .. p)
	end
	print(#problems .. " problem(s) found")
	process.exit(1)
end
print("Place verified: no problems found.")
