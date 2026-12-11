--!strict
--[[
	Catalog
	=======
	Every buildable thing in a factory plot, in the order players usually buy it.

	Positions are in plot-local studs: X runs left/right across the plot, Z runs
	from the back wall (-60) to the entrance (+60, which faces the hub), and
	Y = 0 is the top of the plot floor.

	This file must stay free of Roblox-only APIs: the build tools (Lune) and the
	tests read it too.
]]

export type ItemKind = "Line" | "Dropper" | "Upgrader" | "Generator" | "Decor"

export type Item = {
	Id: string,
	Name: string,
	Kind: ItemKind,
	Price: number,
	Requires: { string },
	MinRebirth: number,
	DefaultOwned: boolean?,
	Description: string,
	Button: { number }?, -- {x, z} of the buy button; nil if never sold
	Line: string?, -- conveyor line this item belongs to
	Slot: number?, -- X position along the line (droppers / upgraders)
	Value: number?, -- dropper: cash per slime blob
	Interval: number?, -- dropper: seconds between blobs
	Multiplier: number?, -- upgrader: multiplies blob value on its line
	Income: number?, -- generator: flat cash per second
	Color: { number }?, -- {r, g, b} 0-255: slime / glow colour
	Position: { number }?, -- {x, z} for generators and some decor
}

export type LineInfo = {
	Z: number,
	BeltStartX: number,
	BeltEndX: number,
	SellerX: number,
	BeltTopY: number,
	Speed: number,
}

local Catalog = {}

Catalog.PlotSize = { X = 100, Z = 120 }

Catalog.Lines = {
	A = { Z = 12, BeltStartX = -40, BeltEndX = 34, SellerX = 39, BeltTopY = 3, Speed = 9 },
	B = { Z = -14, BeltStartX = -40, BeltEndX = 34, SellerX = 39, BeltTopY = 3, Speed = 9 },
	C = { Z = -40, BeltStartX = -40, BeltEndX = 34, SellerX = 39, BeltTopY = 3, Speed = 9 },
} :: { [string]: LineInfo }

-- Fixed spots on every plot.
Catalog.Layout = {
	Spawn = { 0, 52 },
	CollectPad = { 14, 46 },
	BankBoard = { 14, 39 },
	EntranceWidth = 16,
}

local GREEN = { 124, 252, 90 }
local CYAN = { 70, 210, 255 }
local PINK = { 255, 95, 170 }
local PURPLE = { 150, 90, 255 }
local ORANGE = { 255, 130, 40 }
local GOLD = { 255, 205, 60 }

local items: { Item } = {
	-- LINE A (comes with every plot) --------------------------------------
	{
		Id = "A_Line",
		Name = "Slime Conveyor",
		Kind = "Line",
		Price = 0,
		Requires = {},
		MinRebirth = 0,
		DefaultOwned = true,
		Description = "Carries slime to the seller.",
		Line = "A",
	},
	{
		Id = "A_Dropper1",
		Name = "Slime Dropper",
		Kind = "Dropper",
		Price = 0,
		Requires = { "A_Line" },
		MinRebirth = 0,
		Description = "Drops green slime onto the conveyor.",
		Button = { -32, 22 },
		Line = "A",
		Slot = -32,
		Value = 2,
		Interval = 2,
		Color = GREEN,
	},
	{
		Id = "A_Dropper2",
		Name = "Slime Dropper II",
		Kind = "Dropper",
		Price = 15,
		Requires = { "A_Dropper1" },
		MinRebirth = 0,
		Description = "Another green slime dropper.",
		Button = { -22, 22 },
		Line = "A",
		Slot = -22,
		Value = 2,
		Interval = 2,
		Color = GREEN,
	},
	{
		Id = "Floor",
		Name = "Tile Floor",
		Kind = "Decor",
		Price = 35,
		Requires = { "A_Dropper1" },
		MinRebirth = 0,
		Description = "A shiny factory floor.",
		Button = { -5, 44 },
	},
	{
		Id = "A_Upgrader1",
		Name = "Slime Mixer",
		Kind = "Upgrader",
		Price = 60,
		Requires = { "A_Dropper2" },
		MinRebirth = 0,
		Description = "Mixes slime: x1.5 value on this line.",
		Button = { 10, 22 },
		Line = "A",
		Slot = 10,
		Multiplier = 1.5,
		Color = { 90, 255, 160 },
	},
	{
		Id = "A_Dropper3",
		Name = "Bubbly Dropper",
		Kind = "Dropper",
		Price = 90,
		Requires = { "A_Dropper2" },
		MinRebirth = 0,
		Description = "Fizzy blue slime worth more cash.",
		Button = { -12, 22 },
		Line = "A",
		Slot = -12,
		Value = 5,
		Interval = 2,
		Color = CYAN,
	},
	{
		Id = "Fence",
		Name = "Front Fence",
		Kind = "Decor",
		Price = 150,
		Requires = { "Floor" },
		MinRebirth = 0,
		Description = "Keep it classy.",
		Button = { -24, 54 },
	},
	{
		Id = "A_Dropper4",
		Name = "Bubbly Dropper II",
		Kind = "Dropper",
		Price = 250,
		Requires = { "A_Dropper3" },
		MinRebirth = 0,
		Description = "Extra-fizzy blue slime.",
		Button = { -2, 22 },
		Line = "A",
		Slot = -2,
		Value = 8,
		Interval = 2,
		Color = CYAN,
	},
	{
		Id = "Lamps",
		Name = "Street Lamps",
		Kind = "Decor",
		Price = 400,
		Requires = { "Fence" },
		MinRebirth = 0,
		Description = "Light up your factory.",
		Button = { -28, 30 },
	},
	{
		Id = "A_Upgrader2",
		Name = "Glitter Infuser",
		Kind = "Upgrader",
		Price = 600,
		Requires = { "A_Upgrader1", "A_Dropper4" },
		MinRebirth = 0,
		Description = "Adds glitter: x2 value on this line.",
		Button = { 20, 22 },
		Line = "A",
		Slot = 20,
		Multiplier = 2,
		Color = { 255, 240, 120 },
	},
	{
		Id = "LeftWall",
		Name = "Left Wall",
		Kind = "Decor",
		Price = 900,
		Requires = { "Lamps" },
		MinRebirth = 0,
		Description = "A proper factory wall.",
		Button = { -44, 20 },
	},
	-- LINE B ---------------------------------------------------------------
	{
		Id = "B_Line",
		Name = "Second Conveyor",
		Kind = "Line",
		Price = 1_200,
		Requires = { "A_Upgrader2" },
		MinRebirth = 0,
		Description = "A whole new production line!",
		Button = { 30, -4 },
		Line = "B",
	},
	{
		Id = "B_Dropper1",
		Name = "Gooey Dropper",
		Kind = "Dropper",
		Price = 1_600,
		Requires = { "B_Line" },
		MinRebirth = 0,
		Description = "Sticky pink slime. Very valuable.",
		Button = { -32, -4 },
		Line = "B",
		Slot = -32,
		Value = 40,
		Interval = 2.5,
		Color = PINK,
	},
	{
		Id = "RightWall",
		Name = "Right Wall",
		Kind = "Decor",
		Price = 2_200,
		Requires = { "LeftWall" },
		MinRebirth = 0,
		Description = "The other wall. Symmetry!",
		Button = { 44, 22 },
	},
	{
		Id = "B_Dropper2",
		Name = "Gooey Dropper II",
		Kind = "Dropper",
		Price = 3_000,
		Requires = { "B_Dropper1" },
		MinRebirth = 0,
		Description = "Even gooier pink slime.",
		Button = { -22, -4 },
		Line = "B",
		Slot = -22,
		Value = 60,
		Interval = 2.5,
		Color = PINK,
	},
	{
		Id = "Plants",
		Name = "Potted Plants",
		Kind = "Decor",
		Price = 4_000,
		Requires = { "Lamps" },
		MinRebirth = 0,
		Description = "A little bit of green.",
		Button = { -20, 30 },
	},
	{
		Id = "B_Upgrader1",
		Name = "Color Blender",
		Kind = "Upgrader",
		Price = 5_500,
		Requires = { "B_Dropper2" },
		MinRebirth = 0,
		Description = "Swirls in colour: x2 value on this line.",
		Button = { 10, -4 },
		Line = "B",
		Slot = 10,
		Multiplier = 2,
		Color = { 255, 120, 220 },
	},
	{
		Id = "B_Dropper3",
		Name = "Galaxy Dropper",
		Kind = "Dropper",
		Price = 7_500,
		Requires = { "B_Dropper2" },
		MinRebirth = 0,
		Description = "Sparkly space slime.",
		Button = { -12, -4 },
		Line = "B",
		Slot = -12,
		Value = 110,
		Interval = 2.5,
		Color = PURPLE,
	},
	{
		Id = "BackWall",
		Name = "Back Wall",
		Kind = "Decor",
		Price = 10_000,
		Requires = { "RightWall" },
		MinRebirth = 0,
		Description = "With big windows.",
		Button = { -44, -4 },
	},
	{
		Id = "B_Dropper4",
		Name = "Galaxy Dropper II",
		Kind = "Dropper",
		Price = 14_000,
		Requires = { "B_Dropper3" },
		MinRebirth = 0,
		Description = "Out-of-this-world slime.",
		Button = { -2, -4 },
		Line = "B",
		Slot = -2,
		Value = 160,
		Interval = 2.5,
		Color = PURPLE,
	},
	{
		Id = "B_Upgrader2",
		Name = "Star Charger",
		Kind = "Upgrader",
		Price = 20_000,
		Requires = { "B_Upgrader1", "B_Dropper4" },
		MinRebirth = 0,
		Description = "Charges slime with starlight: x2.5 value on this line.",
		Button = { 20, -4 },
		Line = "B",
		Slot = 20,
		Multiplier = 2.5,
		Color = { 120, 160, 255 },
	},
	{
		Id = "Tanks",
		Name = "Slime Tanks",
		Kind = "Decor",
		Price = 32_000,
		Requires = { "BackWall" },
		MinRebirth = 0,
		Description = "Giant glowing slime tanks.",
		Button = { -44, -28 },
	},
	{
		Id = "SlimePump",
		Name = "Slime Pump",
		Kind = "Generator",
		Price = 45_000,
		Requires = { "B_Upgrader2" },
		MinRebirth = 0,
		Description = "Pumps out $1.5K every second, no conveyor needed.",
		Button = { -28, 38 },
		Income = 1_500,
		Color = GREEN,
		Position = { -36, 44 },
	},
	{
		Id = "Fountain",
		Name = "Slime Fountain",
		Kind = "Decor",
		Price = 70_000,
		Requires = { "Plants" },
		MinRebirth = 0,
		Description = "Fancy!",
		Button = { -14, 32 },
		Position = { -14, 42 },
	},
	{
		Id = "NeonSign",
		Name = "Neon Sign",
		Kind = "Decor",
		Price = 100_000,
		Requires = { "Tanks" },
		MinRebirth = 0,
		Description = "Let everyone know who makes the best slime.",
		Button = { -30, -52 },
	},
	{
		Id = "MegaVat",
		Name = "Mega Slime Vat",
		Kind = "Generator",
		Price = 140_000,
		Requires = { "SlimePump" },
		MinRebirth = 0,
		Description = "Brews $4K every second.",
		Button = { 36, 36 },
		Income = 4_000,
		Color = PURPLE,
		Position = { 36, 44 },
	},
	{
		Id = "Towers",
		Name = "Corner Towers",
		Kind = "Decor",
		Price = 200_000,
		Requires = { "NeonSign" },
		MinRebirth = 0,
		Description = "Your factory is basically a castle now.",
		Button = { 24, 54 },
	},
	-- LINE C (unlocks after your first rebirth) -----------------------------
	{
		Id = "C_Line",
		Name = "Third Conveyor",
		Kind = "Line",
		Price = 250_000,
		Requires = { "B_Upgrader2" },
		MinRebirth = 1,
		Description = "Rebirth reward: a third production line!",
		Button = { 30, -30 },
		Line = "C",
	},
	{
		Id = "C_Dropper1",
		Name = "Lava Dropper",
		Kind = "Dropper",
		Price = 350_000,
		Requires = { "C_Line" },
		MinRebirth = 1,
		Description = "Hot orange slime. Handle with care!",
		Button = { -32, -30 },
		Line = "C",
		Slot = -32,
		Value = 900,
		Interval = 3,
		Color = ORANGE,
	},
	{
		Id = "C_Dropper2",
		Name = "Lava Dropper II",
		Kind = "Dropper",
		Price = 500_000,
		Requires = { "C_Dropper1" },
		MinRebirth = 1,
		Description = "Even hotter slime.",
		Button = { -22, -30 },
		Line = "C",
		Slot = -22,
		Value = 1_300,
		Interval = 3,
		Color = ORANGE,
	},
	{
		Id = "C_Upgrader1",
		Name = "Heat Ray",
		Kind = "Upgrader",
		Price = 700_000,
		Requires = { "C_Dropper2" },
		MinRebirth = 1,
		Description = "Toasts slime to perfection: x2 value on this line.",
		Button = { 10, -30 },
		Line = "C",
		Slot = 10,
		Multiplier = 2,
		Color = { 255, 90, 60 },
	},
	{
		Id = "C_Dropper3",
		Name = "Golden Dropper",
		Kind = "Dropper",
		Price = 1_000_000,
		Requires = { "C_Dropper2" },
		MinRebirth = 1,
		Description = "Pure golden slime.",
		Button = { -12, -30 },
		Line = "C",
		Slot = -12,
		Value = 2_200,
		Interval = 3,
		Color = GOLD,
	},
	{
		Id = "C_Dropper4",
		Name = "Golden Dropper II",
		Kind = "Dropper",
		Price = 1_400_000,
		Requires = { "C_Dropper3" },
		MinRebirth = 1,
		Description = "The richest slime in the world.",
		Button = { -2, -30 },
		Line = "C",
		Slot = -2,
		Value = 3_200,
		Interval = 3,
		Color = GOLD,
	},
	{
		Id = "C_Upgrader2",
		Name = "Rainbow Reactor",
		Kind = "Upgrader",
		Price = 2_000_000,
		Requires = { "C_Upgrader1", "C_Dropper4" },
		MinRebirth = 1,
		Description = "Every colour at once: x3 value on this line.",
		Button = { 20, -30 },
		Line = "C",
		Slot = 20,
		Multiplier = 3,
		Color = { 255, 255, 255 },
	},
	{
		Id = "GoldStatue",
		Name = "Golden Slime Statue",
		Kind = "Decor",
		Price = 2_500_000,
		Requires = { "Towers" },
		MinRebirth = 2,
		Description = "Rebirth 2 reward. Pure bragging rights.",
		Button = { 44, 33 },
		Position = { 36, 28 },
	},
	{
		Id = "SlimeRocket",
		Name = "Slime Rocket",
		Kind = "Generator",
		Price = 4_000_000,
		Requires = { "MegaVat", "C_Upgrader2" },
		MinRebirth = 3,
		Description = "Rebirth 3 reward: $60K every second!",
		Button = { -46, 38 },
		Income = 60_000,
		Color = ORANGE,
		Position = { -38, 30 },
	},
}

Catalog.Items = items

local byId: { [string]: Item } = {}
for _, item in items do
	byId[item.Id] = item
end
Catalog.ById = byId

function Catalog.Get(id: string): Item?
	return byId[id]
end

-- Items every plot starts with (and returns to after a rebirth).
function Catalog.DefaultOwned(): { [string]: boolean }
	local owned = {}
	for _, item in items do
		if item.DefaultOwned then
			owned[item.Id] = true
		end
	end
	return owned
end

return Catalog
