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
for _, name in
	{
		"DataService",
		"PlotService",
		"TycoonService",
		"MarketService",
		"RewardsService",
		"BonusService",
		"LeaderboardService",
		"AchievementService",
		"AdRewardService",
	}
do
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

-- A generator's "+$" (PlotVisuals' generator pop-ups) is floating text
-- (Effects.FloatText) that rises from its CashPoint: how far, and its size.
local function sourceOf(parent: any, name: string): string
	local script = parent and parent:FindFirstChild(name)
	return if script and script:IsA("LuaSourceContainer") then script.Source else ""
end
local popupRise =
	tonumber(string.match(sourceOf(controllers, "Effects"), "StudsOffsetWorldSpace = Vector3%.new%(0, ([%d%.]+), 0%)"))
local popupSize = tonumber(
	string.match(
		sourceOf(controllers, "PlotVisuals"),
		"Effects%.FloatText%(point%.WorldPosition, [^\n]-, nil, ([%d%.]+)%)"
	)
)
local popupShape = tonumber(string.match(sourceOf(controllers, "Effects"), "%(size or 6%) %* ([%d%.]+)%)"))
check(popupRise and popupSize and popupShape, "can't find how the generator pop-ups float (Effects, PlotVisuals)")
local popupHalfWidth = if popupSize then popupSize / 2 else nil
local popupHalfHeight = if popupSize and popupShape then popupSize * popupShape / 2 else nil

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
local generators, signChecks = 0, 0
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
					item.Id
						.. " belt attachments are misplaced (BeltStart "
						.. tostring(start)
						.. ", SellPoint "
						.. tostring(sell)
						.. ")"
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
		elseif item.Kind == "Generator" then
			-- The "+$" must not run through the generator's own income sign:
			-- it floats up below (or above) the sign's height band. (Both face
			-- the camera, so seen along the line between them they can still
			-- overlap; apart in height, that only happens from a few
			-- directions.) What could hide it is checked on the built plots
			-- below.
			generators += 1
			local cash = attachmentPoint(template, "CashPoint")
			local anchor = template:FindFirstChild("SignAnchor", true)
			local sign = anchor and anchor:FindFirstChild("IncomeGui")
			check(sign and sign:IsA("BillboardGui"), item.Id .. " needs an IncomeGui sign")
			if cash and sign and sign:IsA("BillboardGui") and popupRise and popupHalfHeight then
				local centre = anchor.CFrame.Position + sign.StudsOffsetWorldSpace
				local low, high = cash.Y - popupHalfHeight, cash.Y + popupRise + popupHalfHeight
				local signHalfHeight = sign.Size.Y.Scale / 2
				check(
					high <= centre.Y - signHalfHeight or low >= centre.Y + signHalfHeight,
					string.format(
						'%s\'s "+$" runs through its own income sign (it floats from %.1f to %.1f studs up, the sign spans %.1f to %.1f)',
						item.Id,
						low,
						high,
						centre.Y - signHalfHeight,
						centre.Y + signHalfHeight
					)
				)
				signChecks += 1
			end
		end
	end
end
check(attachmentChecks >= 21, "the attachment position check matched too few items (" .. attachmentChecks .. ")")
check(
	generators >= 3 and signChecks == generators,
	string.format("the generator sign check ran for %d of %d generators", signChecks, generators)
)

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
-- Particles
---------------------------------------------------------------------------

-- An emitter's EmissionDirection names a face of its part, and every
-- cylinder lies on its side (B.cylinder stands its axis up), so there Top
-- and Bottom point sideways. Particles that float up (an upward
-- Acceleration) must start upwards, and an emitter on a part lying on its
-- side must point straight up or down, unless it is listed here, with why.
local SIDEWAYS_ON_PURPOSE: { [string]: string } = {
	["SlimeRocket.Nozzle"] = "its exhaust blows towards the middle of the plot; pointed down, it goes into the launch pad",
}
local FACE_AXES = {
	Top = roblox.Vector3.new(0, 1, 0),
	Bottom = roblox.Vector3.new(0, -1, 0),
	Right = roblox.Vector3.new(1, 0, 0),
	Left = roblox.Vector3.new(-1, 0, 0),
	Back = roblox.Vector3.new(0, 0, 1),
	Front = roblox.Vector3.new(0, 0, -1),
}
local emitters = 0
local seenSideways: { [string]: boolean } = {}
local emitterProblems: { [string]: boolean } = {}
-- (Reported once: the Tanks have two of everything.)
local function emitterCheck(condition: boolean, message: string)
	if not condition and not emitterProblems[message] then
		emitterProblems[message] = true
		check(false, message)
	end
end
local function checkEmitters(root: any, owner: string)
	for _, d in root:GetDescendants() do
		if d:IsA("ParticleEmitter") and d.Parent:IsA("BasePart") then
			emitters += 1
			local part = d.Parent
			local name = owner .. "." .. part.Name
			local face = d.EmissionDirection.Name
			local direction = part.CFrame:VectorToWorldSpace(FACE_AXES[face])
			if d.Acceleration.Y > 0 then
				emitterCheck(
					direction.Y > 0.99,
					string.format(
						"%s's particles float up but start %s (its %s face)",
						name,
						if direction.Y < -0.99 then "downwards" else "sideways",
						face
					)
				)
			end
			if part.CFrame.UpVector.Y < 0.99 and math.abs(direction.Y) < 0.99 then
				seenSideways[name] = true
				emitterCheck(
					SIDEWAYS_ON_PURPOSE[name] ~= nil,
					string.format("%s lies on its side, so its particles start sideways (its %s face)", name, face)
				)
			end
		end
	end
end
for _, item in Catalog.Items do
	local template = templates and templates:FindFirstChild(item.Id)
	if template then
		checkEmitters(template, item.Id)
	end
end
if map then
	checkEmitters(map, "Map")
end
check(emitters >= 8, "the particle check found too few emitters (" .. emitters .. ")")
for name in SIDEWAYS_ON_PURPOSE do
	check(seenSideways[name], name .. " is listed as sideways on purpose but no longer is: take it off the list")
end

---------------------------------------------------------------------------
-- How it looks: mistakes that only show in Roblox itself (tools/lib/Visuals).
-- Checked as players see it, because one part can hide a mistake between two
-- others (the Tile Floor buries what flickers at the gate of a bare plot):
-- the map on its own, then every plot with the map around it while nobody
-- owns it, as a new player gets it, and fully built. Plot 1 is also checked
-- after each purchase in Catalog order.
---------------------------------------------------------------------------

local function entriesOf(root: any, owner: string, transform: any?): { any }
	local list = {}
	for _, d in root:GetDescendants() do
		if d:IsA("BasePart") then
			table.insert(list, {
				Part = d,
				CFrame = if transform then transform * d.CFrame else d.CFrame,
				Owner = owner,
			})
		end
	end
	return list
end

local seenLooks: { [string]: boolean } = {}
local popupChecks = 0
local lookStates = 0
local lookParts = 0
local function checkLooks(state: string, entries: { any })
	lookStates += 1
	lookParts = math.max(lookParts, #entries)
	for _, list in
		{
			Visuals.HiddenInGlass(entries),
			Visuals.CoveredSigns(entries),
			Visuals.CoplanarFaces(entries),
		}
	do
		for _, problem in list do
			-- (The same mistake shows in many states: report it once.)
			if not seenLooks[problem] then
				seenLooks[problem] = true
				check(false, problem .. " [" .. state .. "]")
			end
		end
	end
end

-- Nothing on a finished plot, or the map around it, may hide the Neon Sign's
-- lettering from where players stand most: the spawn and the cash pad.
-- Roblox's camera starts there 12.5 studs from the head (4.5 studs up),
-- looking 15 degrees down; here it is turned to face the sign. (On the back
-- wall, below where it is now, the droppers hid most of it.)
local signSights = 0
local seenSights: { [string]: boolean } = {}
local function checkSignSight(state: string, origin: any, built: { any })
	local template = templates and templates:FindFirstChild("NeonSign")
	if not template then
		return
	end
	local others = {}
	for _, entry in built do
		if entry.Owner ~= "NeonSign" then
			table.insert(others, entry)
		end
	end
	local sight = Visuals.Sight(others)
	local up = roblox.Vector3.new(0, 1, 0)
	local pitch = math.rad(15)
	for _, gui in template:GetDescendants() do
		if gui:IsA("SurfaceGui") then
			local board = gui.Parent
			local entry = { Part = board, CFrame = origin * board.CFrame }
			local normal = Visuals.FaceNormal(entry, gui)
			local sideways = gui.Face.Name == "Left" or gui.Face.Name == "Right"
			local width = if sideways then board.Size.Z else board.Size.X
			local depth = if sideways then board.Size.X else board.Size.Z
			local face = entry.CFrame.Position + normal * (depth / 2)
			local across = up:Cross(normal)
			for _, stand in { { "the spawn", Catalog.Layout.Spawn }, { "the cash pad", Catalog.Layout.CollectPad } } do
				local head = origin:PointToWorldSpace(roblox.Vector3.new(stand[2][1], 4.5, stand[2][2]))
				local toSign = face - head
				local flat = roblox.Vector3.new(toSign.X, 0, toSign.Z).Unit
				local eye = head - flat * (12.5 * math.cos(pitch)) + up * (12.5 * math.sin(pitch))
				-- Lines about a stud apart over the lettering. The letters fill
				-- the board's height, where "SLIME CO." is about 29 of its 40
				-- studs wide: take the middle 0.71 of its width and 0.44 of
				-- its height (the capitals' middle).
				for column = 0, 28 do
					local u = -0.355 + 0.71 * column / 28
					for row = 0, 4 do
						local v = -0.22 + 0.44 * row / 4
						signSights += 1
						local point = face + across * (u * width) + up * (v * board.Size.Y)
						for _, blocker in sight(eye, point) do
							local problem = blocker .. " hides the Neon Sign's lettering from " .. stand[1]
							if not seenSights[problem] then
								seenSights[problem] = true
								check(false, problem .. " [" .. state .. "]")
							end
						end
					end
				end
			end
		end
	end
end

local mapEntries = if map then entriesOf(map, "Map") else {}
checkLooks("the map alone", mapEntries)
local plotReach = math.max(Catalog.PlotSize.X, Catalog.PlotSize.Z)
for i = 1, 8 do
	local plot = plots and plots:FindFirstChild("Plot" .. i)
	local origin = plot and plot:FindFirstChild("Origin")
	if plot and origin and templates then
		local name = "Plot" .. i
		-- The plot and the part of the map that reaches it (paths, lawn).
		local base = entriesOf(plot, name)
		for _, entry in mapEntries do
			local size = entry.Part.Size
			local reach = plotReach + math.max(size.X, size.Y, size.Z)
			if (entry.CFrame.Position - origin.CFrame.Position).Magnitude < reach then
				table.insert(base, entry)
			end
		end
		local function withItems(owned: { [string]: boolean }): { any }
			local entries = table.clone(base)
			for _, item in Catalog.Items do
				local template = templates:FindFirstChild(item.Id)
				if template and owned[item.Id] then
					for _, entry in entriesOf(template, item.Id, origin.CFrame) do
						table.insert(entries, entry)
					end
				end
			end
			return entries
		end
		local owned: { [string]: boolean } = {}
		checkLooks(name .. ", not owned", withItems(owned))
		for _, item in Catalog.Items do
			owned[item.Id] = item.DefaultOwned == true
		end
		checkLooks(name .. ", a new player's", withItems(owned))
		for _, item in Catalog.Items do
			if not owned[item.Id] then
				owned[item.Id] = true
				if i == 1 then
					checkLooks(name .. ", after buying " .. item.Id, withItems(owned))
				end
			end
		end
		local built = withItems(owned)
		checkLooks(name .. ", fully built", built)
		checkSignSight(name .. ", fully built", origin.CFrame, built)
		-- Nothing on the finished plot may hide any of a generator's "+$" as
		-- it floats up (Visuals.PopupBlockers).
		for _, item in Catalog.Items do
			local template = templates:FindFirstChild(item.Id)
			local point = template and item.Kind == "Generator" and attachmentPoint(template, "CashPoint")
			if point and popupRise and popupHalfWidth and popupHalfHeight then
				popupChecks += 1
				local from = origin.CFrame:PointToWorldSpace(point)
				for _, problem in Visuals.PopupBlockers(built, from, popupRise, popupHalfWidth, popupHalfHeight) do
					-- (Reported once per item and part, whatever the plot.)
					local key = item.Id .. " " .. (string.match(problem, "reaches into (%S+)") or problem)
					if not seenLooks[key] then
						seenLooks[key] = true
						check(false, item.Id .. '\'s "+$" ' .. problem .. " [" .. name .. "]")
					end
				end
			end
		end
	end
end
check(popupChecks >= 8 * 3, "the generator pop-up check ran too few times (" .. popupChecks .. ")")
check(signSights >= 8 * 2 * 29 * 5, "the Neon Sign sight check ran too few times (" .. signSights .. ")")
check(lookStates >= 8 * 3 + 20, "the look checks ran on too few states (" .. lookStates .. ")")
check(lookParts >= 500, "the look checks found too few parts (" .. lookParts .. ")")
local plot1 = plots and plots:FindFirstChild("Plot1")
local plot1Origin = plot1 and plot1:FindFirstChild("Origin")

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
check(
	Workspace.StreamingEnabled == false,
	"Workspace.StreamingEnabled must be off: the client scripts expect every plot to be there"
)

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
		check(
			table.find(SHIPPED_SOUNDS, file) ~= nil,
			"sound " .. name .. " uses " .. id .. ", which Roblox no longer ships"
		)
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
