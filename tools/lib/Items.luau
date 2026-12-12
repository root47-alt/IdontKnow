--[[
	Builds one template Model per catalog item, modelled in plot-local space
	(plot origin = CFrame.identity). PlotService clones these and pivots them
	onto a real plot.
]]

local B = require("./Build")
local Catalog = require("../../src/shared/Catalog")

local Vector3, CFrame, Enum = B.Vector3, B.CFrame, B.Enum
local P = B.Palette
local O = CFrame.new() -- plot origin in template space

local Items = {}

local function at(x: number, y: number, z: number): any
	return O * CFrame.new(x, y, z)
end

local function newTemplate(item: any): any
	local m = B.Instance.new("Model")
	m.Name = item.Id
	m:SetAttribute("ItemId", item.Id)
	m:SetAttribute("Kind", item.Kind)
	if item.Line then
		m:SetAttribute("Line", item.Line)
	end
	return m
end

---------------------------------------------------------------------------
-- Conveyor line + seller
---------------------------------------------------------------------------

local function buildLine(item: any): any
	local m = newTemplate(item)
	local line = Catalog.Lines[item.Line]
	local z = line.Z
	local x0, x1 = line.BeltStartX, line.BeltEndX
	local length = x1 - x0
	local cx = (x0 + x1) / 2
	local top = line.BeltTopY

	local belt = B.box(m, at(cx, top - 0.5, z), Vector3.new(length, 1, 5), P.Darker, {
		Name = "Belt",
		Material = Enum.Material.DiamondPlate,
	})
	-- Chevron stripes so the belt reads as "moving" even when idle.
	for x = x0 + 3, x1 - 3, 6 do
		B.box(m, at(x, top + 0.03, z) * CFrame.Angles(0, math.rad(45), 0), Vector3.new(0.5, 0.06, 2.4), P.Yellow, {
			Name = "Stripe",
			CanCollide = false,
			CanQuery = false,
		})
	end
	for _, side in { -1, 1 } do
		B.box(m, at(cx, top + 0.4, z + side * 2.8), Vector3.new(length, 0.8, 0.6), P.Yellow, { Name = "Rail" })
	end
	for x = x0 + 4, x1 - 4, 12 do
		for _, side in { -1, 1 } do
			B.box(m, at(x, (top - 1) / 2, z + side * 1.9), Vector3.new(1, top - 1, 1), P.StoneDark, { Name = "Leg" })
		end
	end
	-- Start cap.
	B.box(m, at(x0 - 1, top, z), Vector3.new(2, 3, 6.2), P.Dark, { Name = "Cap" })

	-- Seller ("Slime Bottler").
	local sx = line.SellerX
	local body = B.box(m, at(sx, 4.5, z), Vector3.new(10, 9, 9), P.White, { Name = "Seller" })
	B.box(m, at(sx - 5.05, 3.6, z), Vector3.new(0.2, 3.6, 5.6), P.Darker, { Name = "Intake", CanCollide = false })
	B.box(m, at(sx, 7.2, z), Vector3.new(10.3, 0.7, 9.3), P.Slime, {
		Name = "Stripe",
		Material = Enum.Material.Neon,
	})
	B.box(m, at(sx, 9.3, z), Vector3.new(10.6, 0.6, 9.6), P.Dark, { Name = "Roof" })
	local bottle = B.cylinder(m, at(sx, 12, z), 4.6, 4.4, P.Glass, {
		Name = "Bottle",
		Material = Enum.Material.Glass,
		Transparency = 0.45,
	})
	-- Opaque: Roblox does not draw see-through parts behind Glass, so slime
	-- with any Transparency would leave the bottle looking empty.
	B.cylinder(m, at(sx, 11.6, z), 3.4, 3.8, P.Slime, {
		Name = "BottleSlime",
		Material = Enum.Material.Neon,
		CanCollide = false,
	})
	B.cylinder(m, at(sx, 14.7, z), 0.9, 2.2, P.Dark, { Name = "BottleCap" })
	B.surfaceText(body, Enum.NormalId.Back, "SELL", P.Dark, { PixelsPerStud = 30, Padding = 0.25 })
	B.light(bottle, P.Slime, 14, 1)

	B.attachment(belt, "BeltStart", Vector3.new(x0, top + 0.8, z))
	B.attachment(belt, "BeltEnd", Vector3.new(x1, top + 0.8, z))
	B.attachment(belt, "SellPoint", Vector3.new(sx - 4.5, top + 0.8, z))
	m:SetAttribute("Speed", line.Speed)
	return m
end

---------------------------------------------------------------------------
-- Dropper
---------------------------------------------------------------------------

local function buildDropper(item: any): any
	local m = newTemplate(item)
	local line = Catalog.Lines[item.Line]
	local x, z = item.Slot, line.Z
	local slime = item.Color

	B.box(m, at(x, 0.25, z - 6), Vector3.new(3.2, 0.5, 3.2), P.Dark, { Name = "Foot" })
	B.box(m, at(x, 6.5, z - 6), Vector3.new(1.6, 13, 1.6), P.Dark, { Name = "Pillar" })
	B.box(m, at(x, 12, z - 3.9), Vector3.new(1.4, 1.4, 4.6), P.Dark, { Name = "Arm" })
	local housing = B.box(m, at(x, 12, z), Vector3.new(5, 4, 5), P.White, { Name = "Housing" })
	B.box(m, at(x, 13.3, z), Vector3.new(5.25, 0.5, 5.25), slime, {
		Name = "Band",
		Material = Enum.Material.Neon,
	})
	B.cylinder(m, at(x, 9.2, z), 2, 3, P.Dark, { Name = "Funnel" })
	B.cylinder(m, at(x, 7.9, z), 0.8, 1.7, slime, { Name = "Nozzle", Material = Enum.Material.Neon })
	local tank = B.cylinder(m, at(x, 16.1, z), 4.2, 4.2, P.Glass, {
		Name = "Tank",
		Material = Enum.Material.Glass,
		Transparency = 0.5,
	})
	-- Opaque, or the Glass around it hides it (see the seller's bottle).
	B.cylinder(m, at(x, 15.7, z), 3.2, 3.6, slime, {
		Name = "TankSlime",
		Material = Enum.Material.Neon,
		CanCollide = false,
	})
	B.cylinder(m, at(x, 18.5, z), 0.6, 4.6, P.Dark, { Name = "TankCap" })
	-- No PointLight here (or on an upgrader's field): a full factory has 18 of
	-- these machines, and the Neon slime already glows through the bloom.
	B.attachment(housing, "DropPoint", Vector3.new(x, 7.2, z))

	m:SetAttribute("Slot", x)
	m:SetAttribute("Value", item.Value)
	m:SetAttribute("Interval", item.Interval)
	m:SetAttribute("SlimeColor", B.rgb(slime))
	return m
end

---------------------------------------------------------------------------
-- Upgrader
---------------------------------------------------------------------------

local function buildUpgrader(item: any): any
	local m = newTemplate(item)
	local line = Catalog.Lines[item.Line]
	local x, z = item.Slot, line.Z
	local glow = item.Color
	for _, side in { -1, 1 } do
		B.box(m, at(x, 4.6, z + side * 3.9), Vector3.new(1.8, 9.2, 1.8), P.Dark, { Name = "Pillar" })
		B.box(m, at(x, 5, z + side * 3.9), Vector3.new(2, 0.6, 2), glow, {
			Name = "Light",
			Material = Enum.Material.Neon,
		})
	end
	-- A little wider than the pillars (their outer faces are 9.6 apart): flush
	-- faces of two colours flicker.
	local top = B.box(m, at(x, 9.9, z), Vector3.new(3.4, 1.8, 9.9), P.White, { Name = "Top" })
	B.box(m, at(x, 8.85, z), Vector3.new(2.6, 0.3, 7.6), glow, { Name = "Strip", Material = Enum.Material.Neon })
	local field = B.box(m, at(x, 5.9, z), Vector3.new(0.35, 5.6, 6), glow, {
		Name = "Field",
		Material = Enum.Material.Neon,
		Transparency = 0.6,
		CanCollide = false,
		CastShadow = false,
	})
	B.surfaceText(top, Enum.NormalId.Back, "x" .. tostring(item.Multiplier), P.Dark, {
		PixelsPerStud = 40,
		Padding = 0.12,
	})
	B.attachment(field, "ScanPoint", Vector3.new(x, line.BeltTopY + 0.8, z))
	m:SetAttribute("Slot", x)
	m:SetAttribute("Multiplier", item.Multiplier)
	m:SetAttribute("GlowColor", B.rgb(glow))
	return m
end

---------------------------------------------------------------------------
-- Generators
---------------------------------------------------------------------------

local function incomeSign(m: any, part: any, item: any)
	local gui = B.Instance.new("BillboardGui")
	gui.Name = "IncomeGui"
	gui.Size = B.UDim2.fromScale(10, 2.2)
	gui.StudsOffsetWorldSpace = Vector3.new(0, 0, 0)
	gui.MaxDistance = 80
	gui.LightInfluence = 0
	gui.Parent = part
	-- A dark card behind the amount, as on the price signs: light green alone
	-- is hard to read against the sky or a white wall.
	local card = B.Instance.new("Frame")
	card.Name = "Card"
	card.BackgroundColor3 = B.Color3.fromRGB(24, 26, 36)
	card.BackgroundTransparency = 0.25
	card.BorderSizePixel = 0
	card.Size = B.UDim2.fromScale(1, 1)
	card.ZIndex = 1
	local corner = B.Instance.new("UICorner")
	corner.CornerRadius = B.UDim.new(0.25, 0)
	corner.Parent = card
	card.Parent = gui
	local label = B.Instance.new("TextLabel")
	label.Name = "Label"
	label.BackgroundTransparency = 1
	label.ZIndex = 2
	label.Size = B.UDim2.fromScale(1, 1)
	label.FontFace = B.FONT
	label.TextScaled = true
	label.TextColor3 = B.rgb({ 140, 255, 150 })
	label.TextStrokeTransparency = 0.2
	local income = item.Income
	local text
	if income >= 1000 then
		text = string.format("+$%gK/s", income / 1000)
	else
		text = string.format("+$%d/s", income)
	end
	label.Text = text
	label.AutoLocalize = false -- (an amount: nothing to translate)
	label.Parent = gui
end

local function buildSlimePump(item: any): any
	local m = newTemplate(item)
	local px, pz = item.Position[1], item.Position[2]
	B.box(m, at(px, 0.5, pz), Vector3.new(8, 1, 8), P.Dark, { Name = "Base" })
	B.cylinder(m, at(px, 3.5, pz), 5, 5.5, P.White, { Name = "Body" })
	B.cylinder(m, at(px, 4.8, pz), 0.6, 5.8, P.Slime, { Name = "Ring", Material = Enum.Material.Neon })
	local dome = B.ball(m, at(px, 6.6, pz), 5, P.Glass, {
		Name = "Dome",
		Material = Enum.Material.Glass,
		Transparency = 0.45,
	})
	B.ball(m, at(px, 6.4, pz), 4, P.Slime, { Name = "Slime", Material = Enum.Material.Neon, CanCollide = false })
	-- Pipes.
	B.cylinderX(m, at(px + 3.6, 2.2, pz), 2.4, 1.2, P.StoneDark, { Name = "Pipe" })
	B.cylinder(m, at(px + 4.6, 3.6, pz), 3, 1.2, P.StoneDark, { Name = "Pipe" })
	B.light(dome, P.Slime, 14, 1.2)
	B.particles(dome, {
		Rate = 6,
		Color = P.Slime,
		SpeedMin = 2,
		SpeedMax = 4,
		SizeStart = 0.7,
		Acceleration = Vector3.new(0, 2, 0),
	})
	local signPart = B.box(m, at(px, 11, pz), Vector3.new(1, 1, 1), P.White, {
		Name = "SignAnchor",
		Transparency = 1,
		CanCollide = false,
		CanQuery = false,
		CastShadow = false,
	})
	incomeSign(m, signPart, item)
	-- The "+$" floats up beside the pump, on the side facing the middle of the
	-- plot, clear of its pipe, and stays below the sign. (From the dome's top
	-- it rose through the sign; above the sign it left the top of the screen
	-- up close.)
	B.attachment(signPart, "CashPoint", Vector3.new(px + 8, 5.4, pz))
	m:SetAttribute("Income", item.Income)
	return m
end

local function buildMegaVat(item: any): any
	local m = newTemplate(item)
	local px, pz = item.Position[1], item.Position[2]
	local purple = item.Color
	B.cylinder(m, at(px, 0.4, pz), 0.8, 9.5, P.Dark, { Name = "Base" })
	B.cylinder(m, at(px, 4, pz), 6.6, 8.2, P.White, { Name = "Vat" })
	B.cylinder(m, at(px, 7.4, pz), 0.5, 8.8, P.Dark, { Name = "Rim" })
	-- The brew stands just proud of the rim, which is a solid disc: any lower
	-- and the rim covers it like a lid.
	local brew = B.cylinder(m, at(px, 7.55, pz), 0.4, 7.4, purple, {
		Name = "Brew",
		Material = Enum.Material.Neon,
		CanCollide = false,
	})
	for i = 0, 2 do
		local a = math.rad(i * 120)
		B.ball(m, at(px + math.cos(a) * 2, 7.9, pz + math.sin(a) * 2), 1.2 + i * 0.3, B.lighten(purple, 0.3), {
			Name = "Bubble",
			Material = Enum.Material.Neon,
			CanCollide = false,
		})
	end
	-- Thinner than the crossbar it hangs from, so their faces are not flush.
	B.box(m, at(px, 9.8, pz), Vector3.new(0.4, 5, 0.4), P.StoneDark, { Name = "Paddle" })
	B.box(m, at(px, 12.4, pz), Vector3.new(6, 0.6, 0.6), P.Dark, { Name = "Crossbar" })
	for _, side in { -1, 1 } do
		B.box(m, at(px + side * 3, 10, pz), Vector3.new(0.6, 5, 0.6), P.Dark, { Name = "Support" })
	end
	for i = 0, 3 do
		local a = math.rad(45 + i * 90)
		B.box(m, at(px + math.cos(a) * 4.1, 4, pz + math.sin(a) * 4.1), Vector3.new(0.5, 6.4, 0.5), purple, {
			Name = "Glow",
			Material = Enum.Material.Neon,
		})
	end
	B.light(brew, purple, 16, 1.5)
	B.particles(brew, {
		Rate = 10,
		Color = B.lighten(purple, 0.3),
		SpeedMin = 1,
		SpeedMax = 3,
		SizeStart = 0.8,
		Acceleration = Vector3.new(0, 3, 0),
		-- Up. The brew is a cylinder lying on its side, so its Top face (the
		-- default) points sideways and the bubbles drifted off to one side.
		EmissionDirection = Enum.NormalId.Right,
	})
	local signPart = B.box(m, at(px, 15.5, pz), Vector3.new(1, 1, 1), P.White, {
		Name = "SignAnchor",
		Transparency = 1,
		CanCollide = false,
		CanQuery = false,
		CastShadow = false,
	})
	incomeSign(m, signPart, item)
	-- The "+$" floats up beside the vat, on the side facing the middle of the
	-- plot: 7 studs out, so even the ends of its 5-stud-wide text clear the
	-- rim. (Over the brew, the paddle and its crossbar cut through it.)
	B.attachment(signPart, "CashPoint", Vector3.new(px - 7, 7, pz))
	m:SetAttribute("Income", item.Income)
	return m
end

local function buildSlimeRocket(item: any): any
	local m = newTemplate(item)
	local px, pz = item.Position[1], item.Position[2]
	local orange = item.Color
	B.cylinder(m, at(px, 0.5, pz), 1, 7, P.Dark, { Name = "Pad" })
	B.cylinder(m, at(px, 1.1, pz), 0.2, 6, P.Yellow, { Name = "PadRing", Material = Enum.Material.Neon })
	B.cylinder(m, at(px, 8, pz), 12, 4, P.White, { Name = "Body" })
	B.cylinder(m, at(px, 6, pz), 1, 4.15, orange, { Name = "Band", Material = Enum.Material.Neon })
	B.cylinder(m, at(px, 11, pz), 1, 4.15, orange, { Name = "Band", Material = Enum.Material.Neon })
	B.ball(m, at(px, 14, pz), 4, orange, { Name = "Nose" })
	B.ball(m, at(px, 15.4, pz), 2, orange, { Name = "Tip" })
	B.ball(m, at(px, 9, pz + 2), 1.6, P.Glass, { Name = "Window", Material = Enum.Material.Glass, Transparency = 0.2 })
	for i = 0, 3 do
		local a = i * 90
		local frame = at(px, 3.4, pz) * CFrame.Angles(0, math.rad(a), 0)
		B.wedge(
			m,
			frame * CFrame.new(0, 0, 2.6) * CFrame.Angles(0, math.rad(180), 0),
			Vector3.new(0.5, 4, 2.4),
			orange,
			{
				Name = "Fin",
			}
		)
	end
	local nozzle = B.cylinder(m, at(px, 1.6, pz), 1.2, 2.6, P.Dark, { Name = "Nozzle" })
	-- The nozzle lies on its side (a cylinder), so its Bottom face points
	-- along the plot's +X: the exhaust blows out sideways, towards the middle
	-- of the plot, where players see it. Pointed down it would go into the
	-- launch pad: about 5% of it would show, against about a third now.
	B.particles(nozzle, {
		Rate = 25,
		Color = orange,
		SpeedMin = 3,
		SpeedMax = 6,
		SizeStart = 1.2,
		Spread = 25,
		EmissionDirection = Enum.NormalId.Bottom,
		LifeMin = 0.3,
		LifeMax = 0.6,
	})
	B.light(nozzle, orange, 14, 2)
	local signPart = B.box(m, at(px, 18.5, pz), Vector3.new(1, 1, 1), P.White, {
		Name = "SignAnchor",
		Transparency = 1,
		CanCollide = false,
		CanQuery = false,
		CastShadow = false,
	})
	incomeSign(m, signPart, item)
	-- The "+$" floats up beside the rocket, between two fins, on the side
	-- facing the middle of the plot and the gate. (On its axis it started
	-- inside the rocket, which hid it.)
	B.attachment(signPart, "CashPoint", Vector3.new(px + 4, 6, pz + 4))
	m:SetAttribute("Income", item.Income)
	return m
end

---------------------------------------------------------------------------
-- Decor
---------------------------------------------------------------------------

local function buildFloor(item: any): any
	local m = newTemplate(item)
	local tile = { 226, 222, 246 }
	local tile2 = { 210, 205, 238 }
	-- Big checker tiles (5 x 6 = 30 parts, each 20 x 20 studs).
	for ix = 0, 4 do
		for iz = 0, 5 do
			local color = if (ix + iz) % 2 == 0 then tile else tile2
			B.box(m, at(-40 + ix * 20, 0.1, -50 + iz * 20), Vector3.new(20, 0.2, 20), color, {
				Name = "Tile",
				Material = Enum.Material.SmoothPlastic,
			})
		end
	end
	for _, side in { -1, 1 } do
		-- (A little wider, taller and, for the side ones, longer than the
		-- plot's curb they sit on, so the two never flicker through each
		-- other, at the corners either.)
		B.box(m, at(side * 49.5, 0.25, 0), Vector3.new(1.1, 0.56, 120.1), P.Purple, { Name = "Trim" })
		B.box(m, at(0, 0.25, side * 59.5), Vector3.new(98, 0.56, 1.1), P.Purple, { Name = "Trim" })
	end
	return m
end

local function buildFence(item: any): any
	local m = newTemplate(item)
	local z = 58.8
	local gap = Catalog.Layout.EntranceWidth / 2
	for _, side in { -1, 1 } do
		local xa, xb = side * (gap + 1), side * 49.5
		local cx = (xa + xb) / 2
		local len = math.abs(xb - xa)
		for _, y in { 1.4, 3 } do
			B.box(m, at(cx, y, z), Vector3.new(len, 0.5, 0.4), P.White, { Name = "Rail" })
		end
		local n = math.floor(len / 6)
		for i = 0, n do
			local x = xa + side * (i * len / n)
			B.box(m, at(x, 2, z), Vector3.new(0.9, 4, 0.9), P.Purple, { Name = "Post" })
			B.ball(m, at(x, 4.3, z), 1, P.Slime, { Name = "Cap", Material = Enum.Material.Neon })
		end
	end
	return m
end

local function lamp(m: any, x: number, z: number)
	B.cylinder(m, at(x, 0.3, z), 0.6, 2.2, P.Dark, { Name = "LampBase" })
	B.cylinder(m, at(x, 6, z), 11.4, 0.7, P.Dark, { Name = "LampPole" })
	local head = B.ball(m, at(x, 12.2, z), 1.8, { 255, 236, 170 }, { Name = "LampHead", Material = Enum.Material.Neon })
	B.cylinder(m, at(x, 13.2, z), 0.3, 2.2, P.Dark, { Name = "LampCap" })
	B.light(head, { 255, 220, 160 }, 22, 1.4)
end

local function buildLamps(item: any): any
	local m = newTemplate(item)
	lamp(m, -38, 55)
	lamp(m, 38, 55)
	lamp(m, -45, 27)
	lamp(m, 45, 27)
	return m
end

local function wall(m: any, cx: number, cz: number, sx: number, sz: number, height: number)
	B.box(m, at(cx, height / 2, cz), Vector3.new(sx, height, sz), P.White, { Name = "Wall" })
	B.box(m, at(cx, height + 0.4, cz), Vector3.new(sx + 0.6, 0.8, sz + 0.6), P.Purple, { Name = "WallTop" })
	B.box(m, at(cx, 0.6, cz), Vector3.new(sx + 0.4, 1.2, sz + 0.4), P.Dark, { Name = "WallBase" })
end

local function buildSideWall(item: any, side: number): any
	local m = newTemplate(item)
	local x = side * 49
	local z0, z1 = -60, 30
	wall(m, x, (z0 + z1) / 2, 2, z1 - z0, 14)
	-- Pilasters with slime-green lights.
	for z = z0 + 10, z1 - 5, 15 do
		B.box(m, at(x - side * 1.2, 7, z), Vector3.new(0.6, 14, 2), P.StoneDark, { Name = "Pilaster" })
		B.box(m, at(x - side * 1.55, 10, z), Vector3.new(0.2, 1.6, 1.4), P.Slime, {
			Name = "WallLight",
			Material = Enum.Material.Neon,
		})
	end
	return m
end

local function buildBackWall(item: any): any
	local m = newTemplate(item)
	local z = -59
	local h = 14
	B.box(m, at(0, 2, z), Vector3.new(100, 4, 2), P.White, { Name = "Wall" })
	B.box(m, at(0, h - 1.5, z), Vector3.new(100, 3, 2), P.White, { Name = "Wall" })
	B.box(m, at(0, h + 0.4, z), Vector3.new(100.6, 0.8, 2.6), P.Purple, { Name = "WallTop" })
	B.box(m, at(0, 0.6, z), Vector3.new(100.4, 1.2, 2.4), P.Dark, { Name = "WallBase" })
	-- Columns between windows, from the lower wall to the upper one. Not
	-- through them: Roblox draws the overlap fine (it's all white), but in the
	-- store pictures faces that overlap in one plane come out as black stripes.
	local columns = { -49, -30, -10, 10, 30, 49 }
	local bandBottom, bandTop = 4, h - 3
	for _, x in columns do
		local size = Vector3.new(2, bandTop - bandBottom, 2)
		B.box(m, at(x, (bandBottom + bandTop) / 2, z), size, P.White, { Name = "Column" })
	end
	for i = 1, #columns - 1 do
		local xa, xb = columns[i] + 1, columns[i + 1] - 1
		B.box(m, at((xa + xb) / 2, 7.25, z), Vector3.new(xb - xa, 6.5, 0.3), P.Glass, {
			Name = "Window",
			Material = Enum.Material.Glass,
			Transparency = 0.55,
		})
	end
	return m
end

local function buildPlants(item: any): any
	local m = newTemplate(item)
	local spots = { { -46, 2 }, { -46, -20 }, { -46, -48 }, { 46, 2 }, { 46, -20 }, { 46, -48 } }
	for i, s in spots do
		local x, z = s[1], s[2]
		B.cylinder(m, at(x, 1, z), 2, 2.6, P.Pink, { Name = "Pot" })
		B.cylinder(m, at(x, 2.05, z), 0.2, 2.2, P.Wood, { Name = "Soil" })
		local leaf = if i % 2 == 0 then P.Leaf else P.Leaf2
		B.ball(m, at(x, 3.6, z), 3.2, leaf, { Name = "Bush", Material = Enum.Material.Grass })
		B.ball(m, at(x + 0.6, 4.8, z - 0.4), 2.2, B.lighten(leaf, 0.15), {
			Name = "Bush",
			Material = Enum.Material.Grass,
		})
	end
	return m
end

local function buildTanks(item: any): any
	local m = newTemplate(item)
	local colors = { { 124, 252, 90 }, { 255, 95, 170 } }
	for i, x in { -40, 40 } do
		local z = -53
		local c = colors[i]
		B.cylinder(m, at(x, 0.6, z), 1.2, 7.4, P.Dark, { Name = "TankBase" })
		local glass = B.cylinder(m, at(x, 7, z), 11.6, 6.6, P.Glass, {
			Name = "TankGlass",
			Material = Enum.Material.Glass,
			Transparency = 0.55,
		})
		-- Opaque, or the Glass around it hides it (see the seller's bottle).
		B.cylinder(m, at(x, 5.8, z), 9, 5.8, c, {
			Name = "TankSlime",
			Material = Enum.Material.Neon,
			CanCollide = false,
		})
		B.cylinder(m, at(x, 13.2, z), 0.8, 7.4, P.Dark, { Name = "TankTop" })
		B.light(glass, c, 18, 1.5)
		-- Bubbles rise from just above the lid, from an invisible plate a bit
		-- narrower than it. (From the glass they drifted out of the tank's
		-- side: on a cylinder, which lies on its side, the default Top face
		-- points sideways. Rising inside it, the glass would hide them, and
		-- from the lid itself most would start hidden inside the lid.)
		local source = B.box(m, at(x, 13.7, z), Vector3.new(5, 0.1, 5), P.White, {
			Name = "BubbleSource",
			Transparency = 1,
			CanCollide = false,
			CanQuery = false,
			CanTouch = false,
			CastShadow = false,
		})
		B.particles(source, {
			Rate = 5,
			Color = B.lighten(c, 0.4),
			SpeedMin = 1,
			SpeedMax = 2,
			SizeStart = 0.5,
			Acceleration = Vector3.new(0, 1.5, 0),
		})
	end
	return m
end

local function buildFountain(item: any): any
	local m = newTemplate(item)
	local fx, fz = item.Position[1], item.Position[2]
	B.cylinder(m, at(fx, 0.6, fz), 1.2, 10, P.Stone, { Name = "Basin" })
	B.cylinder(m, at(fx, 1.1, fz), 0.4, 8.8, P.Slime, {
		Name = "Pool",
		Material = Enum.Material.Neon,
		Transparency = 0.1,
		CanCollide = false,
	})
	B.cylinder(m, at(fx, 2.6, fz), 3, 1.4, P.Stone, { Name = "Stem" })
	B.cylinder(m, at(fx, 4.3, fz), 0.6, 4.4, P.Stone, { Name = "Bowl" })
	local spout = B.ball(m, at(fx, 5.3, fz), 1.8, P.Slime, { Name = "Spout", Material = Enum.Material.Neon })
	B.particles(spout, {
		Rate = 30,
		Color = P.Slime,
		SpeedMin = 6,
		SpeedMax = 8,
		SizeStart = 0.6,
		SizeEnd = 0.3,
		Spread = 18,
		LifeMin = 1,
		LifeMax = 1.3,
		Acceleration = Vector3.new(0, -14, 0),
		EmissionDirection = Enum.NormalId.Top,
	})
	B.light(spout, P.Slime, 14, 1)
	return m
end

local function buildNeonSign(item: any): any
	local m = newTemplate(item)
	-- A sign standing on top of the back wall, over its right half. On the
	-- wall itself it hung behind the droppers, which stand nearly 19 studs
	-- tall: from most of the floor they hid most of it. They all stand on the
	-- left half, so up here it shows in full from the spawn and the cash pad.
	-- And no higher: seen from there, the top of the screen belongs to the HUD
	-- (the cash and income counters, and the rebirth bar when it is up).
	-- Raised on legs to 20-29 studs, the counters hid a quarter to all of the
	-- lettering on a computer or tablet; resting on the wall it is clear of
	-- them. (The rebirth bar still covers it, and on a phone the HUD covers
	-- the back of the plot from there, wherever the sign stands.)
	local wallTop = 14.8 -- (the Back Wall's top)
	local rim, depth = 0.4, 0.65
	local cx, w, h, z = 22, 40, 8, -59
	local bottom = wallTop + rim -- (the frame's lower edge rests on the wall)
	local y = bottom + h / 2
	-- The text is on the board's Back face, which looks into the factory.
	local board = B.box(m, at(cx, y, z), Vector3.new(w, h, 0.6), P.Darker, { Name = "SignBoard" })
	-- A pink frame around the board, a little proud of its face. (A glow
	-- panel in front covered the text; one behind the board was hidden by the
	-- board's own edge on the side away from the player.)
	local rimZ = z + 0.3 + 0.05 - depth / 2
	local function glow(x: number, gy: number, size: any)
		local props = { Name = "SignGlow", Material = Enum.Material.Neon, CanCollide = false }
		B.box(m, at(x, gy, rimZ), size, P.Pink, props)
	end
	for _, side in { -1, 1 } do
		glow(cx, y + side * (h + rim) / 2, Vector3.new(w + 2 * rim, rim, depth))
		glow(cx + side * (w + rim) / 2, y, Vector3.new(rim, h, depth))
	end
	-- Text is never drawn bigger than 100 pixels: at 13 pixels a stud, the
	-- text's room (0.8 of the board's 8 studs, 83 pixels) is under that, so
	-- the letters can fill the board's height.
	B.surfaceText(board, Enum.NormalId.Back, "SLIME CO.", P.Slime, {
		PixelsPerStud = 13,
		Padding = 0.1,
		Brightness = 2.5,
	})
	-- The pink glow spills onto the wall below.
	B.light(B.attachment(board, "GlowPoint", Vector3.new(cx, bottom - 2, z + 3)), P.Pink, 20, 1.2)
	return m
end

local function buildTowers(item: any): any
	local m = newTemplate(item)
	for _, s in { { -48, -58 }, { 48, -58 }, { -48, 58 }, { 48, 58 } } do
		local x, z = s[1], s[2]
		B.cylinder(m, at(x, 9, z), 18, 6, P.White, { Name = "Tower" })
		B.cylinder(m, at(x, 18.4, z), 0.8, 6.8, P.Purple, { Name = "TowerRim" })
		B.ball(m, at(x, 19.6, z), 5.4, P.Purple, { Name = "TowerDome" })
		local orb = B.ball(m, at(x, 22.6, z), 1.6, P.Slime, { Name = "TowerOrb", Material = Enum.Material.Neon })
		B.light(orb, P.Slime, 16, 1.2)
		B.box(m, at(x, 10, z + (if z > 0 then 3.05 else -3.05)), Vector3.new(1.4, 2.4, 0.2), P.Glass, {
			Name = "TowerWindow",
			Material = Enum.Material.Glass,
			Transparency = 0.3,
		})
	end
	return m
end

local function buildGoldStatue(item: any): any
	local m = newTemplate(item)
	local sx, sz = item.Position[1], item.Position[2]
	B.box(m, at(sx, 1, sz), Vector3.new(5, 2, 5), P.Dark, { Name = "Plinth" })
	local body = B.ball(m, at(sx, 4.6, sz), 5.2, P.Gold, {
		Name = "Gold",
		Material = Enum.Material.Foil,
		Reflectance = 0.25,
	})
	B.ball(m, at(sx, 7, sz), 3, P.Gold, { Name = "Gold", Material = Enum.Material.Foil, Reflectance = 0.25 })
	for _, ex in { -0.7, 0.7 } do
		B.ball(m, at(sx + ex, 5.4, sz + 2.3), 1.2, P.White, { Name = "Eye" })
		B.ball(m, at(sx + ex, 5.4, sz + 2.85), 0.5, P.Darker, { Name = "Pupil" })
	end
	B.light(body, P.Gold, 14, 1)
	B.particles(body, { Rate = 3, Color = P.Gold, SizeStart = 0.5, SpeedMin = 0.5, SpeedMax = 1 })
	return m
end

---------------------------------------------------------------------------

local builders: { [string]: (any) -> any } = {
	Floor = buildFloor,
	Fence = buildFence,
	Lamps = buildLamps,
	LeftWall = function(item)
		return buildSideWall(item, -1)
	end,
	RightWall = function(item)
		return buildSideWall(item, 1)
	end,
	BackWall = buildBackWall,
	Plants = buildPlants,
	Tanks = buildTanks,
	Fountain = buildFountain,
	NeonSign = buildNeonSign,
	Towers = buildTowers,
	GoldStatue = buildGoldStatue,
	SlimePump = buildSlimePump,
	MegaVat = buildMegaVat,
	SlimeRocket = buildSlimeRocket,
}

function Items.BuildTemplate(item: any): any
	if item.Kind == "Line" then
		return buildLine(item)
	elseif item.Kind == "Dropper" then
		return buildDropper(item)
	elseif item.Kind == "Upgrader" then
		return buildUpgrader(item)
	end
	local builder = builders[item.Id]
	if not builder then
		error("No builder for item " .. item.Id)
	end
	return builder(item)
end

function Items.BuildAll(): any
	local folder = B.folder(nil, "Templates")
	for _, item in Catalog.Items do
		local model = Items.BuildTemplate(item)
		model.Parent = folder
	end
	return folder
end

return Items
