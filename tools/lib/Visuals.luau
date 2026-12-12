--[[
	Checks on how the built models look, for mistakes that only show once the
	place runs in Roblox (found by playing in Studio):

	- Glass hides every see-through part behind it, so slime inside a glass
	  tank must be fully opaque or the tank looks empty.
	- A sign's text is drawn on one face of its part. Anything in front of
	  that face covers the text.
	- Two faces in the same plane that overlap flicker (z-fighting) when they
	  don't look the same.
	- Floating text (a generator's "+$") in or behind a part is hidden by it.
	- A sign is only seen where nothing stands between it and the camera.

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

-- (Part subclasses such as Seat and SpawnLocation have a Shape too.)
local function isBall(part: any): boolean
	return part:IsA("Part") and part.Shape == Enum.PartType.Ball
end

local function isCylinder(part: any): boolean
	return part:IsA("Part") and part.Shape == Enum.PartType.Cylinder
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

---------------------------------------------------------------------------
-- Floating text
---------------------------------------------------------------------------

-- Parts that hide floating text: anything mostly opaque, and see-through
-- Glass, which hides see-through things behind it.
local function hidesText(part: any): boolean
	return part.Transparency < 0.5 or (part.Material == Enum.Material.Glass and part.Transparency < 1)
end

-- How far apart, across the ground, the point (px, pz) and a rectangle with
-- centre (cx, cz), unit axes u and v and half sizes hu and hv are.
local function rectangleGap(
	px: number,
	pz: number,
	cx: number,
	cz: number,
	u: any,
	hu: number,
	v: any,
	hv: number
): number
	local dx, dz = px - cx, pz - cz
	local a = math.max(math.abs(dx * u.X + dz * u.Z) - hu, 0)
	local b = math.max(math.abs(dx * v.X + dz * v.Z) - hv, 0)
	return math.sqrt(a * a + b * b)
end

-- How far apart, across the ground, the point (px, pz) and the segment from
-- (ax, az) to (bx, bz) are.
local function segmentGap(px: number, pz: number, ax: number, az: number, bx: number, bz: number): number
	local dx, dz = bx - ax, bz - az
	local length2 = dx * dx + dz * dz
	local t = if length2 > 0 then math.clamp(((px - ax) * dx + (pz - az) * dz) / length2, 0, 1) else 0
	local ex, ez = ax + dx * t - px, az + dz * t - pz
	return math.sqrt(ex * ex + ez * ez)
end

-- Overlaps thinner than this don't count (parts that only touch).
local GRAZE = 1e-3
-- An axis counts as upright (or as level) only to within rounding: a part
-- that leans at all is sampled.
local LEVEL = 1e-9

-- The lowest height in [low, high] at which the part comes closer than
-- `reach` (across the ground) to the upright line through `from`, or nil.
-- Exact for balls, for cylinders standing up or lying level, and for other
-- parts with an upright axis (a wedge counts as its box). A part that leans
-- any other way is sampled, at most every 0.1 stud (finer across a thinner
-- part), which can miss an overlap shallower than that.
local function reachHeight(entry: Entry, from: any, reach: number, low: number, high: number): number?
	if high < low then
		return nil
	end
	local part, cf = entry.Part, entry.CFrame
	local c, s = cf.Position, part.Size / 2
	local fx, fz = from.X, from.Z
	local inside = reach - GRAZE
	local function within(bottom: number, top: number, gap: number): number?
		if gap < inside and math.min(top, high) - math.max(bottom, low) > GRAZE then
			return math.max(bottom, low)
		end
		return nil
	end
	if isBall(part) then
		local r = math.min(s.X, s.Y, s.Z)
		local across = math.max(math.sqrt((c.X - fx) ^ 2 + (c.Z - fz) ^ 2) - inside, 0)
		if across >= r then
			return nil
		end
		local e = math.sqrt(r * r - across * across)
		return within(c.Y - e, c.Y + e, 0)
	end
	local x, y, z = cf.XVector, cf.YVector, cf.ZVector
	if isCylinder(part) then
		local r = math.min(s.Y, s.Z)
		if math.abs(x.Y) > 1 - LEVEL then
			return within(c.Y - s.X, c.Y + s.X, math.sqrt((c.X - fx) ^ 2 + (c.Z - fz) ^ 2) - r)
		elseif math.abs(x.Y) < LEVEL then
			-- Lying level: walk along its axis. Each slice is an upright disc,
			-- and at `a` studs above or below its middle the disc is a level
			-- chord across the axis, sqrt(r^2 - a^2) long each way; the nearer
			-- the middle, the longer. So the slice reaches in wherever |a| is
			-- under the height of the shortest chord that does.
			local lowest = nil
			local steps = math.max(math.ceil(2 * s.X / 0.05), 1)
			for i = 0, steps do
				local t = -s.X + 2 * s.X * i / steps
				local qx, qz = c.X + x.X * t, c.Z + x.Z * t
				local along = math.abs((fx - qx) * x.X + (fz - qz) * x.Z)
				if along < inside then
					local chord = math.abs((fz - qz) * x.X - (fx - qx) * x.Z)
						- math.sqrt(inside * inside - along * along)
					local a = if chord <= 0 then r elseif chord < r then math.sqrt(r * r - chord * chord) else 0
					local found = if a > 0 then within(c.Y - a, c.Y + a, 0) else nil
					if found and (lowest == nil or found < lowest) then
						lowest = found
					end
				end
			end
			return lowest
		end
	elseif math.abs(y.Y) > 1 - LEVEL then
		return within(c.Y - s.Y, c.Y + s.Y, rectangleGap(fx, fz, c.X, c.Z, x, s.X, z, s.Z))
	elseif math.abs(x.Y) > 1 - LEVEL then
		return within(c.Y - s.X, c.Y + s.X, rectangleGap(fx, fz, c.X, c.Z, y, s.Y, z, s.Z))
	elseif math.abs(z.Y) > 1 - LEVEL then
		return within(c.Y - s.Z, c.Y + s.Z, rectangleGap(fx, fz, c.X, c.Z, x, s.X, y, s.Y))
	end
	-- Leaning: sample the middles of small cells of the part (of a
	-- cylinder, only the box its round body fills), where it is near the
	-- text's cylinder.
	local radius = if isCylinder(part) then math.min(s.Y, s.Z) else nil
	local hi = { s.X, radius or s.Y, radius or s.Z }
	local nearLo, nearHi = { math.huge, math.huge, math.huge }, { -math.huge, -math.huge, -math.huge }
	for _, dx in { -reach, reach } do
		for _, dy in { low, high } do
			for _, dz in { -reach, reach } do
				local q = cf:PointToObjectSpace(Vector3.new(fx + dx, dy, fz + dz))
				for axis, value in { q.X, q.Y, q.Z } do
					nearLo[axis] = math.min(nearLo[axis], value)
					nearHi[axis] = math.max(nearHi[axis], value)
				end
			end
		end
	end
	local first, size, count = {}, {}, {}
	for axis = 1, 3 do
		local a, b = math.max(-hi[axis], nearLo[axis]), math.min(hi[axis], nearHi[axis])
		if not (a < b) then
			return nil
		end
		-- (At most 48 cells along an axis: a long axis is never the thin one.)
		count[axis] = math.clamp(math.ceil((b - a) / math.min(0.1, hi[axis])), 1, 48)
		size[axis] = (b - a) / count[axis]
		first[axis] = a + size[axis] / 2
	end
	local lowest = nil
	for i = 0, count[1] - 1 do
		for j = 0, count[2] - 1 do
			for k = 0, count[3] - 1 do
				local p = cf:PointToWorldSpace(
					Vector3.new(first[1] + size[1] * i, first[2] + size[2] * j, first[3] + size[3] * k)
				)
				if
					p.Y > low
					and p.Y < high
					and (p.X - fx) ^ 2 + (p.Z - fz) ^ 2 < inside * inside
					and (lowest == nil or p.Y < lowest)
					and contains(entry, p)
				then
					lowest = p.Y
				end
			end
		end
	end
	return lowest
end

-- Parts that hide some of a floating text as it rises `rise` studs straight
-- up from `from`. The text is a card (`halfWidth` by `halfHeight`, half
-- sizes) that turns to face the camera, so seen from one side or another it
-- reaches anywhere within `halfWidth` of its path: an upright cylinder from
-- `halfHeight` below the start to `halfHeight` above the end. Any part that
-- hides things and reaches into that cylinder is reported.
function Visuals.PopupBlockers(
	entries: { Entry },
	from: any,
	rise: number,
	halfWidth: number,
	halfHeight: number
): { string }
	local problems = {}
	local low, high = from.Y - halfHeight, from.Y + rise + halfHeight
	local centre = Vector3.new(from.X, (low + high) / 2, from.Z)
	local box = Vector3.new(halfWidth, (high - low) / 2, halfWidth)
	for _, entry in entries do
		if hidesText(entry.Part) and boxesTouch(entry.CFrame.Position, worldHalf(entry), centre, box, 0.01) then
			local height = reachHeight(entry, from, halfWidth, low, high)
			if height then
				local where = if height < from.Y + 0.05
					then "where it starts"
					else string.format("%.1f studs up", height - from.Y)
				table.insert(problems, string.format("reaches into %s (%s)", label(entry), where))
			end
		end
	end
	return problems
end

---------------------------------------------------------------------------
-- Lines of sight
---------------------------------------------------------------------------

-- Where the segment from `a` to `b` is inside the part, as fractions along it
-- (nil if it misses): balls and cylinders by their real shape, everything
-- else (wedges too) as its box.
local function segmentInside(entry: Entry, a: any, b: any): (number?, number?)
	local part = entry.Part
	local p = entry.CFrame:PointToObjectSpace(a)
	local d = entry.CFrame:PointToObjectSpace(b) - p
	local s = part.Size / 2
	local t0, t1 = 0, 1
	-- Keep the stretch where |o + t * dv| < h.
	local function slab(o: number, dv: number, h: number): boolean
		if math.abs(dv) < LEVEL then
			return math.abs(o) < h
		end
		local ta, tb = (-h - o) / dv, (h - o) / dv
		t0, t1 = math.max(t0, math.min(ta, tb)), math.min(t1, math.max(ta, tb))
		return t0 < t1
	end
	-- Keep the stretch inside a circle or ball of radius r, given q.q, q.e
	-- and e.e for the start q and the step e.
	local function round(qq: number, qe: number, ee: number, r: number): boolean
		if ee < LEVEL then
			return qq < r * r
		end
		local disc = qe * qe - ee * (qq - r * r)
		if disc <= 0 then
			return false
		end
		local root = math.sqrt(disc)
		t0, t1 = math.max(t0, (-qe - root) / ee), math.min(t1, (-qe + root) / ee)
		return t0 < t1
	end
	local inside
	if isBall(part) then
		inside = round(dot(p, p), dot(p, d), dot(d, d), math.min(s.X, s.Y, s.Z))
	elseif isCylinder(part) then
		inside = slab(p.X, d.X, s.X)
			and round(p.Y * p.Y + p.Z * p.Z, p.Y * d.Y + p.Z * d.Z, d.Y * d.Y + d.Z * d.Z, math.min(s.Y, s.Z))
	else
		inside = slab(p.X, d.X, s.X) and slab(p.Y, d.Y, s.Y) and slab(p.Z, d.Z, s.Z)
	end
	if inside then
		return t0, t1
	end
	return nil, nil
end

-- Gets `entries` ready for many lines of sight. Returns a function that gives
-- the parts hiding the point `to` from an eye at `from`: anything that would
-- hide floating text, lying across the line between them. A part the eye is
-- in doesn't count: Roblox's camera never stays inside one.
function Visuals.Sight(entries: { Entry }): (any, any) -> { string }
	local boxes = {}
	for _, entry in entries do
		if hidesText(entry.Part) then
			local c, h = entry.CFrame.Position, worldHalf(entry)
			table.insert(boxes, {
				entry = entry,
				x0 = c.X - h.X,
				x1 = c.X + h.X,
				y0 = c.Y - h.Y,
				y1 = c.Y + h.Y,
				z0 = c.Z - h.Z,
				z1 = c.Z + h.Z,
			})
		end
	end
	return function(from: any, to: any): { string }
		local blockers = {}
		local length = (to - from).Magnitude
		local x0, x1 = math.min(from.X, to.X) - 0.01, math.max(from.X, to.X) + 0.01
		local y0, y1 = math.min(from.Y, to.Y) - 0.01, math.max(from.Y, to.Y) + 0.01
		local z0, z1 = math.min(from.Z, to.Z) - 0.01, math.max(from.Z, to.Z) + 0.01
		for _, box in boxes do
			if box.x1 >= x0 and box.x0 <= x1 and box.y1 >= y0 and box.y0 <= y1 and box.z1 >= z0 and box.z0 <= z1 then
				local entry = box.entry
				local enter, leave = segmentInside(entry, from, to)
				if enter and leave and (leave - enter) * length > GRAZE and not contains(entry, from) then
					table.insert(blockers, label(entry))
				end
			end
		end
		return blockers
	end
end

-- The parts that hide the point `to` from an eye at `from` (see Sight).
function Visuals.SightBlockers(entries: { Entry }, from: any, to: any): { string }
	return Visuals.Sight(entries)(from, to)
end

return Visuals
