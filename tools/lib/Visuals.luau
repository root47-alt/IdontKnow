--[[
	Checks on how the built models look, for mistakes that only show once the
	place runs in Roblox (found by playing in Studio):

	- Glass hides every see-through part behind it, so slime inside a glass
	  tank must be fully opaque or the tank looks empty.
	- A sign's text is drawn on one face of its part. Anything in front of
	  that face covers the text.
	- Two faces in the same plane that overlap flicker (z-fighting) when they
	  don't look the same.

	Each function takes a list of { Part = BasePart, CFrame = CFrame } (the
	CFrame may differ from the part's own, so item templates can be checked
	in place on a plot) and returns a list of problem strings.
	tools/verify_place.luau runs them on the built place.
]]

local roblox = require("@lune/roblox")

local Vector3 = roblox.Vector3
local Enum = roblox.Enum

local Visuals = {}

export type Entry = { Part: any, CFrame: any, Owner: string? }

local function label(entry: Entry): string
	return (entry.Owner or "?") .. "." .. entry.Part.Name
end

local function isBall(part: any): boolean
	return part.ClassName == "Part" and part.Shape == Enum.PartType.Ball
end

local function isCylinder(part: any): boolean
	return part.ClassName == "Part" and part.Shape == Enum.PartType.Cylinder
end

local function isBlock(part: any): boolean
	return part.ClassName == "Part" and part.Shape == Enum.PartType.Block
end

-- Half extents of the part's world-axis bounding box.
local function worldHalf(entry: Entry): any
	local s = entry.Part.Size / 2
	if isBall(entry.Part) then
		local r = math.min(s.X, s.Y, s.Z)
		return Vector3.new(r, r, r)
	end
	local cf = entry.CFrame
	local x, y, z = cf.XVector, cf.YVector, cf.ZVector
	return Vector3.new(
		math.abs(x.X) * s.X + math.abs(y.X) * s.Y + math.abs(z.X) * s.Z,
		math.abs(x.Y) * s.X + math.abs(y.Y) * s.Y + math.abs(z.Y) * s.Z,
		math.abs(x.Z) * s.X + math.abs(y.Z) * s.Y + math.abs(z.Z) * s.Z
	)
end

local function boxesTouch(pa: any, ha: any, pb: any, hb: any, slack: number): boolean
	local d = pa - pb
	return math.abs(d.X) <= ha.X + hb.X + slack
		and math.abs(d.Y) <= ha.Y + hb.Y + slack
		and math.abs(d.Z) <= ha.Z + hb.Z + slack
end

-- Whether `other` reaches into the box at `frame` (a CFrame) with the given
-- half size. Balls are tested as balls, everything else by its corners and
-- bounding box, which is exact enough for the axis-aligned parts used here.
local function reachesInto(other: Entry, frame: any, half: any): boolean
	local centre = frame:PointToObjectSpace(other.CFrame.Position)
	if isBall(other.Part) then
		local s = other.Part.Size
		local r = math.min(s.X, s.Y, s.Z) / 2
		local dx = math.max(math.abs(centre.X) - half.X, 0)
		local dy = math.max(math.abs(centre.Y) - half.Y, 0)
		local dz = math.max(math.abs(centre.Z) - half.Z, 0)
		return dx * dx + dy * dy + dz * dz < r * r
	end
	local rel = frame:ToObjectSpace(other.CFrame)
	local s = other.Part.Size / 2
	local x, y, z = rel.XVector, rel.YVector, rel.ZVector
	local h = Vector3.new(
		math.abs(x.X) * s.X + math.abs(y.X) * s.Y + math.abs(z.X) * s.Z,
		math.abs(x.Y) * s.X + math.abs(y.Y) * s.Y + math.abs(z.Y) * s.Z,
		math.abs(x.Z) * s.X + math.abs(y.Z) * s.Y + math.abs(z.Z) * s.Z
	)
	return math.abs(centre.X) < half.X + h.X and math.abs(centre.Y) < half.Y + h.Y and math.abs(centre.Z) < half.Z + h.Z
end

---------------------------------------------------------------------------
-- Glass
---------------------------------------------------------------------------

-- See-through parts whose centre is inside a see-through Glass part: Roblox
-- does not draw them, from any side.
function Visuals.HiddenInGlass(entries: { Entry }): { string }
	local problems = {}
	for _, glass in entries do
		local g = glass.Part
		if g.Material == Enum.Material.Glass and g.Transparency > 0 and g.Transparency < 1 then
			local half = g.Size / 2
			for _, inner in entries do
				local p = inner.Part
				if p ~= g and p.Transparency > 0 and p.Transparency < 1 then
					local c = glass.CFrame:PointToObjectSpace(inner.CFrame.Position)
					if math.abs(c.X) < half.X and math.abs(c.Y) < half.Y and math.abs(c.Z) < half.Z then
						table.insert(
							problems,
							string.format(
								"%s (Transparency %.2f) is inside the glass %s: Glass hides see-through parts, so it must be opaque",
								label(inner),
								p.Transparency,
								label(glass)
							)
						)
					end
				end
			end
		end
	end
	return problems
end

---------------------------------------------------------------------------
-- Signs
---------------------------------------------------------------------------

local FACES = {
	Right = { Vector3.new(1, 0, 0), Vector3.new(0, 0, 1), Vector3.new(0, 1, 0) },
	Left = { Vector3.new(-1, 0, 0), Vector3.new(0, 0, 1), Vector3.new(0, 1, 0) },
	Top = { Vector3.new(0, 1, 0), Vector3.new(1, 0, 0), Vector3.new(0, 0, 1) },
	Bottom = { Vector3.new(0, -1, 0), Vector3.new(1, 0, 0), Vector3.new(0, 0, 1) },
	Back = { Vector3.new(0, 0, 1), Vector3.new(1, 0, 0), Vector3.new(0, 1, 0) },
	Front = { Vector3.new(0, 0, -1), Vector3.new(1, 0, 0), Vector3.new(0, 1, 0) },
}

local function along(v: any, axis: any): number
	return math.abs(v.X * axis.X + v.Y * axis.Y + v.Z * axis.Z)
end

-- World-space normal of a SurfaceGui's face on the given entry.
function Visuals.FaceNormal(entry: Entry, gui: any): any
	return entry.CFrame:VectorToWorldSpace(FACES[gui.Face.Name][1])
end

-- Parts standing in front of a SurfaceGui's text (the face, less the label's
-- padding, for `depth` studs outwards).
function Visuals.CoveredSigns(entries: { Entry }, depth: number?): { string }
	local problems = {}
	local reach = depth or 1
	for _, sign in entries do
		for _, gui in sign.Part:GetChildren() do
			if gui.ClassName == "SurfaceGui" then
				local face = FACES[gui.Face.Name]
				local normal, right, up = face[1], face[2], face[3]
				local size = sign.Part.Size
				local padX, padY = 0, 0
				local pad = gui:FindFirstChildWhichIsA("UIPadding", true)
				if pad then
					padX = math.max(pad.PaddingLeft.Scale, pad.PaddingRight.Scale)
					padY = math.max(pad.PaddingTop.Scale, pad.PaddingBottom.Scale)
				end
				local halfW = along(size, right) / 2 * (1 - 2 * padX)
				local halfH = along(size, up) / 2 * (1 - 2 * padY)
				local halfN = along(size, normal) / 2
				-- A thin box in front of the text, in the sign part's own space.
				local frame = sign.CFrame * roblox.CFrame.new(normal * (halfN + 0.02 + reach / 2))
				local half = right * halfW + up * halfH + normal * (reach / 2)
				half = Vector3.new(math.abs(half.X), math.abs(half.Y), math.abs(half.Z))
				for _, other in entries do
					local p = other.Part
					if p ~= sign.Part and p.Transparency < 0.9 and reachesInto(other, frame, half) then
						table.insert(
							problems,
							string.format(
								"%s covers the text on the %s face of %s",
								label(other),
								gui.Face.Name,
								label(sign)
							)
						)
					end
				end
			end
		end
	end
	return problems
end

---------------------------------------------------------------------------
-- Flicker (z-fighting)
---------------------------------------------------------------------------

type Face = { Centre: any, Normal: any, U: any, V: any, HalfU: number, HalfV: number }

local function facesOf(entry: Entry): { Face }
	local part, cf = entry.Part, entry.CFrame
	local s = part.Size / 2
	local axes = { cf.XVector, cf.YVector, cf.ZVector }
	local halves = { s.X, s.Y, s.Z }
	local faces = {}
	local function add(i: number, j: number, k: number, shrink: number)
		for _, sign in { -1, 1 } do
			table.insert(faces, {
				Centre = cf.Position + axes[i] * (halves[i] * sign),
				Normal = axes[i] * sign,
				U = axes[j],
				V = axes[k],
				HalfU = halves[j] * shrink,
				HalfV = halves[k] * shrink,
			})
		end
	end
	if isBlock(part) then
		add(1, 2, 3, 1)
		add(2, 1, 3, 1)
		add(3, 1, 2, 1)
	elseif isCylinder(part) then
		-- The two round caps (a cylinder runs along its X axis), as the square
		-- that fits inside the circle.
		local r = math.min(s.Y, s.Z)
		halves = { s.X, r, r }
		add(1, 2, 3, 0.7)
	end
	return faces
end

local function looksDifferent(a: any, b: any): boolean
	local ca, cb = a.Color, b.Color
	return math.abs(ca.R - cb.R) + math.abs(ca.G - cb.G) + math.abs(ca.B - cb.B) > 0.01
		or a.Material ~= b.Material
		or math.abs(a.Transparency - b.Transparency) > 0.01
end

local function dot(a: any, b: any): number
	return a.X * b.X + a.Y * b.Y + a.Z * b.Z
end

-- Whether a point is inside the part (balls and upright or lying cylinders by
-- their real shape, everything else as its box).
local function contains(entry: Entry, point: any): boolean
	local part = entry.Part
	local c = entry.CFrame:PointToObjectSpace(point)
	local s = part.Size / 2
	if isBall(part) then
		local r = math.min(s.X, s.Y, s.Z)
		return c.X * c.X + c.Y * c.Y + c.Z * c.Z < r * r
	elseif isCylinder(part) then
		local r = math.min(s.Y, s.Z)
		return math.abs(c.X) < s.X and c.Y * c.Y + c.Z * c.Z < r * r
	end
	return math.abs(c.X) < s.X and math.abs(c.Y) < s.Y and math.abs(c.Z) < s.Z
end

-- Pairs of parts with faces in the same plane, facing the same way, that
-- overlap by more than `minOverlap` studs both ways and don't look the same.
-- Overlaps buried in a third part (feet on the floor, a post inside a tower)
-- can't be seen and are left out.
function Visuals.CoplanarFaces(entries: { Entry }, minOverlap: number?): { string }
	local problems = {}
	local least = minOverlap or 0.05
	local list = {}
	local solid = {}
	for _, entry in entries do
		local part = entry.Part
		if part.Transparency < 0.5 then
			table.insert(solid, { Entry = entry, Pos = entry.CFrame.Position, Half = worldHalf(entry) })
		end
		if part.Transparency < 1 and (isBlock(part) or isCylinder(part)) then
			table.insert(
				list,
				{ Entry = entry, Pos = entry.CFrame.Position, Half = worldHalf(entry), Faces = facesOf(entry) }
			)
		end
	end
	for i = 1, #list do
		local a = list[i]
		for j = i + 1, #list do
			local b = list[j]
			if boxesTouch(a.Pos, a.Half, b.Pos, b.Half, 0.01) and looksDifferent(a.Entry.Part, b.Entry.Part) then
				local found = false
				for _, fa in a.Faces do
					for _, fb in b.Faces do
						if
							not found
							and dot(fa.Normal, fb.Normal) > 0.9999
							and math.abs(dot(fb.Centre - fa.Centre, fa.Normal)) < 0.004
						then
							-- fb's rectangle in fa's own 2D frame (its bounding
							-- box there, if it is turned).
							local d = fb.Centre - fa.Centre
							local cu, cv = dot(d, fa.U), dot(d, fa.V)
							local hu = math.abs(dot(fb.U, fa.U)) * fb.HalfU + math.abs(dot(fb.V, fa.U)) * fb.HalfV
							local hv = math.abs(dot(fb.U, fa.V)) * fb.HalfU + math.abs(dot(fb.V, fa.V)) * fb.HalfV
							local overlapU = math.min(fa.HalfU, cu + hu) - math.max(-fa.HalfU, cu - hu)
							local overlapV = math.min(fa.HalfV, cv + hv) - math.max(-fa.HalfV, cv - hv)
							local buried = false
							if overlapU > least and overlapV > least then
								local u = (math.min(fa.HalfU, cu + hu) + math.max(-fa.HalfU, cu - hu)) / 2
								local v = (math.min(fa.HalfV, cv + hv) + math.max(-fa.HalfV, cv - hv)) / 2
								local outside = fa.Centre + fa.U * u + fa.V * v + fa.Normal * 0.02
								for _, other in solid do
									local d2 = outside - other.Pos
									if
										other.Entry.Part ~= a.Entry.Part
										and other.Entry.Part ~= b.Entry.Part
										and math.abs(d2.X) <= other.Half.X
										and math.abs(d2.Y) <= other.Half.Y
										and math.abs(d2.Z) <= other.Half.Z
										and contains(other.Entry, outside)
									then
										buried = true
										break
									end
								end
							end
							if overlapU > least and overlapV > least and not buried then
								found = true
								local n = fa.Normal
								table.insert(
									problems,
									string.format(
										"%s and %s share a face plane (normal %.0f, %.0f, %.0f; %.2f x %.2f studs overlap) and would flicker",
										label(a.Entry),
										label(b.Entry),
										n.X,
										n.Y,
										n.Z,
										overlapU,
										overlapV
									)
								)
							end
						end
					end
				end
			end
		end
	end
	return problems
end

return Visuals
