--[[
	Builds the static world: ground, hub plaza with the mascot, paths,
	leaderboards, scenery, and the 8 empty factory plots.
]]

local B = require("./Build")
local Catalog = require("../../src/shared/Catalog")

local Vector3, CFrame, Enum, UDim2, UDim = B.Vector3, B.CFrame, B.Enum, B.UDim2, B.UDim
local P = B.Palette

local World = {}

World.PLOT_COUNT = 8
World.PLOT_RADIUS = 205
World.PLOT_HEIGHT = 0.3
World.HUB_RADIUS = 62

-- Plot i's origin: centre of its floor, local +Z facing the hub.
function World.PlotCFrame(i: number): any
	local angle = (i - 1) * (2 * math.pi / World.PLOT_COUNT)
	local pos = Vector3.new(math.sin(angle) * World.PLOT_RADIUS, World.PLOT_HEIGHT, math.cos(angle) * World.PLOT_RADIUS)
	local away = Vector3.new(pos.X * 2, World.PLOT_HEIGHT, pos.Z * 2)
	return CFrame.lookAt(pos, away)
end

-- Simple deterministic random numbers so the map is the same every build.
local seed = 1337
local function rand(): number
	seed = (seed * 1103515245 + 12345) % 2147483648
	return seed / 2147483648
end
local function randRange(a: number, b: number): number
	return a + (b - a) * rand()
end

---------------------------------------------------------------------------
-- Plots
---------------------------------------------------------------------------

local function ownerSign(part: any, face: any)
	local label = B.surfaceText(part, face, "Empty Factory", P.White, {
		LabelName = "OwnerLabel",
		PixelsPerStud = 24,
		Padding = 0.12,
		Stroke = 0.4,
	})
	return label
end

local function buildPlot(parent: any, i: number): any
	local frame = World.PlotCFrame(i)
	local function at(x: number, y: number, z: number): any
		return frame * CFrame.new(x, y, z)
	end
	local m = B.model(parent, "Plot" .. tostring(i))
	m:SetAttribute("PlotId", i)
	m:SetAttribute("OwnerUserId", 0)
	m:SetAttribute("OwnerName", "")
	m:SetAttribute("Bank", 0)
	m:SetAttribute("Rebirths", 0)

	local sizeX, sizeZ = Catalog.PlotSize.X, Catalog.PlotSize.Z
	B.box(
		m,
		at(0, -0.5, 0),
		Vector3.new(sizeX, 1, sizeZ),
		P.PlotGrass,
		{ Name = "Base", Material = Enum.Material.Grass }
	)
	B.box(m, at(0, 0, 0), Vector3.new(1, 1, 1), P.White, {
		Name = "Origin",
		Transparency = 1,
		CanCollide = false,
		CanQuery = false,
		CanTouch = false,
		CastShadow = false,
	})
	local spawnPos = Catalog.Layout.Spawn
	B.box(m, at(spawnPos[1], 0.5, spawnPos[2]), Vector3.new(4, 1, 4), P.White, {
		Name = "Spawn",
		Transparency = 1,
		CanCollide = false,
		CanQuery = false,
		CanTouch = false,
		CastShadow = false,
	})

	-- Curb around the plot (gap at the entrance).
	local gap = Catalog.Layout.EntranceWidth / 2
	local half = sizeX / 2
	B.box(m, at(-half + 0.5, 0.25, 0), Vector3.new(1, 0.5, sizeZ), P.StoneDark, { Name = "Curb" })
	B.box(m, at(half - 0.5, 0.25, 0), Vector3.new(1, 0.5, sizeZ), P.StoneDark, { Name = "Curb" })
	B.box(m, at(0, 0.25, -sizeZ / 2 + 0.5), Vector3.new(sizeX, 0.5, 1), P.StoneDark, { Name = "Curb" })
	for _, side in { -1, 1 } do
		-- The front curbs start at the outer sides of the arch pillars, which
		-- stand on the first two studs: run under them, the curb's end was
		-- flush with the pillar's side and flickered at its foot.
		local xa, xb = side * (gap + 2), side * half
		B.box(m, at((xa + xb) / 2, 0.25, sizeZ / 2 - 0.5), Vector3.new(math.abs(xb - xa), 0.5, 1), P.StoneDark, {
			Name = "Curb",
		})
	end

	-- Entrance arch with the owner's name.
	for _, side in { -1, 1 } do
		B.box(m, at(side * (gap + 1), 6.5, 59), Vector3.new(2, 13, 2), P.Purple, { Name = "ArchPillar" })
		-- On top of the sign's ends. Lower, they stood in front of the first
		-- and last letters of the owner's name.
		B.ball(m, at(side * (gap + 1), 17.1, 59), 2.4, P.Slime, { Name = "ArchOrb", Material = Enum.Material.Neon })
	end
	local beam = B.box(m, at(0, 14.5, 59), Vector3.new(gap * 2 + 6, 3.4, 1.4), P.Darker, { Name = "ArchSign" })
	ownerSign(beam, Enum.NormalId.Back)
	ownerSign(beam, Enum.NormalId.Front)

	-- Collector pad + cash register.
	local cp = Catalog.Layout.CollectPad
	B.cylinder(m, at(cp[1], 0.2, cp[2]), 0.4, 8, P.Dark, { Name = "CollectRim" })
	local pad = B.cylinder(m, at(cp[1], 0.35, cp[2]), 0.5, 6.8, P.Gold, {
		Name = "CollectPad",
		Material = Enum.Material.Neon,
		CanCollide = false,
	})
	-- The sign hangs on an upright point straight above the pad: in Roblox a
	-- BillboardGui's StudsOffsetWorldSpace turns with the part it is on, and
	-- this pad is a cylinder lying on its side.
	local signPoint = B.Instance.new("Attachment")
	signPoint.Name = "SignPoint"
	signPoint.CFrame = pad.CFrame:ToObjectSpace(B.CFrame.new(pad.CFrame.Position + Vector3.new(0, 4.4, 0)))
	signPoint.Parent = pad
	local gui = B.Instance.new("BillboardGui")
	gui.Name = "CollectGui"
	gui.Adornee = signPoint
	gui.Size = UDim2.fromScale(9, 3.6)
	gui.MaxDistance = 90
	gui.LightInfluence = 0
	gui.Parent = pad
	-- A dark card behind the words, readable over a bright floor.
	local card = B.Instance.new("Frame")
	card.Name = "Card"
	card.BackgroundColor3 = B.Color3.fromRGB(24, 26, 36)
	card.BackgroundTransparency = 0.25
	card.BorderSizePixel = 0
	card.Size = UDim2.fromScale(1, 1)
	card.ZIndex = 1
	local corner = B.Instance.new("UICorner")
	corner.CornerRadius = B.UDim.new(0.25, 0)
	corner.Parent = card
	card.Parent = gui
	local title = B.Instance.new("TextLabel")
	title.Name = "Title"
	title.BackgroundTransparency = 1
	title.ZIndex = 2
	title.Size = UDim2.fromScale(1, 0.45)
	title.FontFace = B.FONT
	title.TextScaled = true
	title.TextColor3 = B.rgb(P.Gold)
	title.TextStrokeTransparency = 0.2
	title.Text = "STEP HERE TO COLLECT"
	title.Parent = gui
	local amount = B.Instance.new("TextLabel")
	amount.Name = "Amount"
	amount.BackgroundTransparency = 1
	amount.ZIndex = 2
	amount.Position = UDim2.fromScale(0, 0.45)
	amount.Size = UDim2.fromScale(1, 0.55)
	amount.FontFace = B.FONT
	amount.TextScaled = true
	amount.TextColor3 = B.rgb({ 140, 255, 150 })
	amount.TextStrokeTransparency = 0.2
	amount.Text = "$0"
	amount.AutoLocalize = false -- (an amount: nothing to translate)
	amount.Parent = gui

	local bb = Catalog.Layout.BankBoard
	local register = B.model(m, "CashRegister")
	B.box(register, at(bb[1], 2, bb[2]), Vector3.new(6, 4, 3), P.White, { Name = "Body" })
	B.box(register, at(bb[1], 4.1, bb[2]), Vector3.new(6.3, 0.3, 3.3), P.Gold, {
		Name = "Trim",
		Material = Enum.Material.Neon,
	})
	local screen = B.box(register, at(bb[1], 5.6, bb[2] - 0.6), Vector3.new(5, 2.6, 0.4), P.Darker, { Name = "Screen" })
	B.surfaceText(screen, Enum.NormalId.Back, "$0", { 140, 255, 150 }, {
		LabelName = "BankAmount",
		Translate = false,
		GuiName = "BankGui",
		PixelsPerStud = 40,
		Padding = 0.15,
		Brightness = 2,
	})

	B.folder(m, "Items")
	B.folder(m, "Buttons")
	m.PrimaryPart = m:FindFirstChild("Base")
	return m
end

function World.BuildPlots(): any
	local folder = B.folder(nil, "Plots")
	for i = 1, World.PLOT_COUNT do
		buildPlot(folder, i)
	end
	return folder
end

---------------------------------------------------------------------------
-- Scenery
---------------------------------------------------------------------------

local function tree(parent: any, x: number, z: number, scale: number)
	local m = B.model(parent, "Tree")
	local trunkH = 6 * scale
	B.cylinder(m, CFrame.new(x, trunkH / 2, z), trunkH, 1.6 * scale, P.Wood, { Name = "Trunk" })
	local leaf = if rand() > 0.5 then P.Leaf else P.Leaf2
	B.ball(
		m,
		CFrame.new(x, trunkH + 2.4 * scale, z),
		7 * scale,
		leaf,
		{ Name = "Leaves", Material = Enum.Material.Grass }
	)
	B.ball(m, CFrame.new(x + 2 * scale, trunkH + 1.2 * scale, z + 1 * scale), 4.6 * scale, B.lighten(leaf, 0.1), {
		Name = "Leaves",
		Material = Enum.Material.Grass,
	})
	B.ball(m, CFrame.new(x - 1.6 * scale, trunkH + 4.4 * scale, z - 0.8 * scale), 4.2 * scale, B.darken(leaf, 0.08), {
		Name = "Leaves",
		Material = Enum.Material.Grass,
	})
end

local function insidePlot(x: number, z: number, margin: number): boolean
	for i = 1, World.PLOT_COUNT do
		local frame = World.PlotCFrame(i)
		local p = frame:PointToObjectSpace(Vector3.new(x, World.PLOT_HEIGHT, z))
		if math.abs(p.X) < Catalog.PlotSize.X / 2 + margin and math.abs(p.Z) < Catalog.PlotSize.Z / 2 + margin then
			return true
		end
	end
	return false
end

local function onPath(x: number, z: number, margin: number): boolean
	local r = math.sqrt(x * x + z * z)
	if r < World.HUB_RADIUS + margin then
		return true
	end
	for i = 1, World.PLOT_COUNT do
		local angle = (i - 1) * (2 * math.pi / World.PLOT_COUNT)
		local dx, dz = math.sin(angle), math.cos(angle)
		local along = x * dx + z * dz
		local across = math.abs(x * dz - z * dx)
		if along > 0 and along < World.PLOT_RADIUS and across < 7 + margin then
			return true
		end
	end
	return false
end

local function lampPost(parent: any, x: number, z: number)
	B.cylinder(parent, CFrame.new(x, 0.3, z), 0.6, 2, P.Dark, { Name = "LampBase" })
	B.cylinder(parent, CFrame.new(x, 5, z), 9.4, 0.6, P.Dark, { Name = "LampPole" })
	local head = B.ball(parent, CFrame.new(x, 10.2, z), 1.8, { 255, 236, 170 }, {
		Name = "LampHead",
		Material = Enum.Material.Neon,
	})
	B.light(head, { 255, 220, 160 }, 20, 1.2)
end

local function leaderboard(parent: any, name: string, title: string, angle: number)
	local radius = World.HUB_RADIUS - 8
	local pos = Vector3.new(math.sin(angle) * radius, 0, math.cos(angle) * radius)
	local frame = CFrame.lookAt(Vector3.new(pos.X, 10, pos.Z), Vector3.new(0, 10, 0))
	local m = B.model(parent, name)
	for _, side in { -1, 1 } do
		B.box(m, frame * CFrame.new(side * 12.6, -4.5, 0.6), Vector3.new(1.4, 11, 1.4), P.Dark, { Name = "Post" })
	end
	B.box(m, frame * CFrame.new(0, 0.4, 0.75), Vector3.new(26.4, 18.4, 0.6), P.Purple, { Name = "Frame" })
	local board = B.box(m, frame, Vector3.new(25, 17, 1), P.Darker, { Name = "Screen" })

	local gui = B.Instance.new("SurfaceGui")
	gui.Name = "BoardGui"
	gui.Face = Enum.NormalId.Front
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 24
	gui.LightInfluence = 0
	gui.Brightness = 1.3
	gui.Parent = board

	local bg = B.Instance.new("Frame")
	bg.Name = "Background"
	bg.Size = UDim2.fromScale(1, 1)
	bg.BackgroundColor3 = B.rgb({ 30, 26, 56 })
	bg.BorderSizePixel = 0
	bg.Parent = gui

	local titleLabel = B.Instance.new("TextLabel")
	titleLabel.Name = "Title"
	titleLabel.BackgroundTransparency = 1
	titleLabel.Position = UDim2.fromScale(0.05, 0.02)
	titleLabel.Size = UDim2.fromScale(0.9, 0.14)
	titleLabel.FontFace = B.FONT
	titleLabel.TextScaled = true
	titleLabel.TextColor3 = B.rgb(P.Gold)
	titleLabel.Text = title
	titleLabel.Parent = bg

	local list = B.Instance.new("Frame")
	list.Name = "List"
	list.BackgroundTransparency = 1
	list.Position = UDim2.fromScale(0.04, 0.18)
	list.Size = UDim2.fromScale(0.92, 0.72)
	list.Parent = bg
	local layout = B.Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 4)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = list

	local status = B.Instance.new("TextLabel")
	status.Name = "Status"
	status.BackgroundTransparency = 1
	status.Position = UDim2.fromScale(0.05, 0.91)
	status.Size = UDim2.fromScale(0.9, 0.07)
	status.FontFace = B.FONT
	status.TextScaled = true
	status.TextColor3 = B.rgb({ 190, 180, 230 })
	status.Text = "Loading..."
	status.Parent = bg
end

local function mascot(parent: any)
	local m = B.model(parent, "Gloopy")
	-- Pedestal with the game title on all four sides.
	local pedestal = B.box(m, CFrame.new(0, 2.5, 0), Vector3.new(20, 5, 20), P.Purple, { Name = "Pedestal" })
	B.box(
		m,
		CFrame.new(0, 5.2, 0),
		Vector3.new(21, 0.6, 21),
		P.Slime,
		{ Name = "PedestalTop", Material = Enum.Material.Neon }
	)
	for _, face in { Enum.NormalId.Front, Enum.NormalId.Back, Enum.NormalId.Left, Enum.NormalId.Right } do
		B.surfaceText(
			pedestal,
			face,
			"SLIME FACTORY TYCOON",
			P.White,
			{ PixelsPerStud = 30, Padding = 0.15, Stroke = 0.5 }
		)
	end
	local green = { 110, 240, 80 }
	local body = B.ball(m, CFrame.new(0, 11.5, 0), 14, green, { Name = "Body", Reflectance = 0.05 })
	B.ball(m, CFrame.new(0, 16.5, 0), 10, green, { Name = "Head", Reflectance = 0.05 })
	B.ball(m, CFrame.new(0, 20.6, 0.6), 4, green, { Name = "Top", Reflectance = 0.05 })
	for i = 0, 5 do
		local a = math.rad(i * 60 + 15)
		B.ball(m, CFrame.new(math.cos(a) * 6.4, 6.4, math.sin(a) * 6.4), 3.6, green, { Name = "Drip" })
	end
	for _, side in { -1, 1 } do
		B.ball(m, CFrame.new(side * 2.4, 17.6, 4.2), 3.6, P.White, { Name = "Eye" })
		B.ball(m, CFrame.new(side * 2.3, 17.7, 5.7), 1.6, P.Darker, { Name = "Pupil" })
		B.ball(m, CFrame.new(side * 2.0, 18.2, 6.3), 0.5, P.White, { Name = "Shine", Material = Enum.Material.Neon })
		B.ball(m, CFrame.new(side * 4.1, 15.4, 3.6), 1.4, { 255, 140, 170 }, { Name = "Cheek" })
	end
	-- Smile made of small segments, sitting on the surface of the face (the
	-- body ball or the head ball, whichever is further out at that spot).
	for i = -2, 2 do
		local x = i * 0.75
		local y = 14.6 + (i * i) * 0.12
		local best, center = 0, 11.5
		for _, ball in { { 11.5, 7 }, { 16.5, 5 } } do
			local d = ball[2] * ball[2] - x * x - (y - ball[1]) ^ 2
			if d > 0 and math.sqrt(d) > best then
				best, center = math.sqrt(d), ball[1]
			end
		end
		local pos = Vector3.new(x, y, best)
		local normal = (pos - Vector3.new(0, center, 0)).Unit
		-- lookAt turns the segment to face outwards (which mirrors its X axis,
		-- hence the negative tilt).
		B.box(
			m,
			CFrame.lookAt(pos, pos + normal) * CFrame.Angles(0, 0, math.rad(-i * 14)),
			Vector3.new(0.8, 0.35, 0.3),
			P.Darker,
			{
				Name = "Smile",
			}
		)
	end
	B.light(body, green, 30, 1)
	B.particles(body, { Rate = 4, Color = P.Slime, SizeStart = 0.8, SpeedMin = 1, SpeedMax = 2, Spread = 180 })
end

function World.BuildMap(): any
	local map = B.folder(nil, "Map")

	-- Ground.
	B.box(map, CFrame.new(0, -2, 0), Vector3.new(1500, 4, 1500), P.Grass, {
		Name = "Ground",
		Material = Enum.Material.Grass,
	})

	-- Hub plaza.
	local hub = B.model(map, "Hub")
	B.cylinder(hub, CFrame.new(0, 0.2, 0), 0.4, World.HUB_RADIUS * 2, P.Stone, { Name = "Plaza" })
	B.cylinder(hub, CFrame.new(0, 0.21, 0), 0.42, World.HUB_RADIUS * 2 - 10, P.Slime, {
		Name = "PlazaRing",
		Material = Enum.Material.Neon,
	})
	B.cylinder(hub, CFrame.new(0, 0.22, 0), 0.44, World.HUB_RADIUS * 2 - 13, P.Stone, { Name = "PlazaInner" })
	mascot(hub)

	-- Spawn pads around the mascot (players are moved to their plot right away).
	for i = 0, 3 do
		local a = math.rad(45 + i * 90)
		local spawn = B.part(hub, {
			Class = "SpawnLocation",
			Name = "SpawnPad",
			Size = Vector3.new(7, 0.6, 7),
			CFrame = CFrame.new(math.cos(a) * 24, 0.5, math.sin(a) * 24),
			Color = P.Pink,
			Material = Enum.Material.SmoothPlastic,
		})
		spawn.Neutral = true
		spawn.Duration = 0
	end

	-- Benches.
	for i = 0, 7 do
		local a = math.rad(i * 45 + 22.5)
		local pos = Vector3.new(math.sin(a) * 40, 0, math.cos(a) * 40)
		local frame = CFrame.lookAt(Vector3.new(pos.X, 1.6, pos.Z), Vector3.new(0, 1.6, 0))
		if i ~= 0 and i ~= 7 then
			B.box(hub, frame, Vector3.new(7, 0.6, 2.2), P.Wood, { Name = "Bench" })
			B.box(hub, frame * CFrame.new(0, 1.3, 1), Vector3.new(7, 2, 0.5), P.Wood, { Name = "BenchBack" })
			for _, side in { -1, 1 } do
				B.box(
					hub,
					frame * CFrame.new(side * 3, -0.8, 0),
					Vector3.new(0.6, 1.6, 2),
					P.Dark,
					{ Name = "BenchLeg" }
				)
			end
		end
	end

	-- Leaderboards between the paths to plots 1-2 and 8-1.
	local boards = B.model(map, "Leaderboards")
	leaderboard(boards, "EarnedBoard", "🏆 TOP EARNERS", math.rad(22.5))
	leaderboard(boards, "RebirthBoard", "♻️ MOST REBIRTHS", math.rad(-22.5))

	-- Paths to every plot.
	local paths = B.model(map, "Paths")
	local pathStart = World.HUB_RADIUS - 2
	local pathEnd = World.PLOT_RADIUS - Catalog.PlotSize.Z / 2 + 1
	local length = pathEnd - pathStart
	for i = 1, World.PLOT_COUNT do
		local angle = (i - 1) * (2 * math.pi / World.PLOT_COUNT)
		local mid = (pathStart + pathEnd) / 2
		local pos = Vector3.new(math.sin(angle) * mid, 0.15, math.cos(angle) * mid)
		local frame = CFrame.lookAt(pos, Vector3.new(0, 0.15, 0))
		-- The path runs one stud onto the plot so no gap shows at the gate.
		-- Its top is a hair under the plot's (0.28 against 0.3), or that
		-- stud would flicker between stone and grass.
		B.box(paths, frame * CFrame.new(0, -0.01, 0), Vector3.new(14, 0.28, length), P.Stone, { Name = "Path" })
		for _, side in { -1, 1 } do
			B.box(paths, frame * CFrame.new(side * 7.4, 0.05, 0), Vector3.new(0.8, 0.4, length), P.StoneDark, {
				Name = "PathEdge",
			})
		end
		for _, t in { 0.3, 0.75 } do
			local r = pathStart + length * t
			local side = if t < 0.5 then 1 else -1
			local p = Vector3.new(math.sin(angle) * r, 0, math.cos(angle) * r)
			local offset = Vector3.new(math.cos(angle) * 9.5 * side, 0, -math.sin(angle) * 9.5 * side)
			lampPost(paths, p.X + offset.X, p.Z + offset.Z)
		end
	end

	-- Trees and slime puddles around the factories.
	local scenery = B.model(map, "Scenery")
	local placed = 0
	local tries = 0
	while placed < 90 and tries < 4000 do
		tries += 1
		local angle = randRange(0, 2 * math.pi)
		local r = randRange(90, 540)
		local x, z = math.sin(angle) * r, math.cos(angle) * r
		if not insidePlot(x, z, 8) and not onPath(x, z, 6) then
			tree(scenery, x, z, randRange(0.8, 1.6))
			placed += 1
		end
	end
	local puddles = 0
	tries = 0
	while puddles < 16 and tries < 2000 do
		tries += 1
		local angle = randRange(0, 2 * math.pi)
		local r = randRange(80, 300)
		local x, z = math.sin(angle) * r, math.cos(angle) * r
		if not insidePlot(x, z, 10) and not onPath(x, z, 8) then
			local size = randRange(5, 11)
			B.cylinder(scenery, CFrame.new(x, 0.05, z), 0.2, size, P.Slime, {
				Name = "SlimePuddle",
				Material = Enum.Material.Neon,
				Transparency = 0.2,
				CanCollide = false,
				CastShadow = false,
			})
			puddles += 1
		end
	end

	-- Rolling hills on the horizon and an invisible fence so nobody walks off.
	local edge = B.model(map, "Edge")
	for i = 0, 17 do
		local a = math.rad(i * 20 + randRange(-5, 5))
		local r = randRange(620, 680)
		local d = randRange(170, 260)
		B.ball(edge, CFrame.new(math.sin(a) * r, -d * 0.3, math.cos(a) * r), d, B.darken(P.Grass, randRange(0, 0.15)), {
			Name = "Hill",
			Material = Enum.Material.Grass,
		})
	end
	local sides = 20
	local wallRadius = 590
	for i = 0, sides - 1 do
		local a = (i + 0.5) * (2 * math.pi / sides)
		local pos = Vector3.new(math.sin(a) * wallRadius, 30, math.cos(a) * wallRadius)
		local width = 2 * wallRadius * math.tan(math.pi / sides) + 4
		B.box(edge, CFrame.lookAt(pos, Vector3.new(0, 30, 0)), Vector3.new(width, 60, 2), P.White, {
			Name = "InvisibleWall",
			Transparency = 1,
			CastShadow = false,
		})
	end

	return map
end

return World
