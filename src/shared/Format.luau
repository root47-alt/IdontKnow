--!strict
-- Number and time formatting shared by server and client.

local Format = {}

local SUFFIXES = { "", "K", "M", "B", "T", "Qa", "Qi", "Sx", "Sp", "Oc", "No", "Dc" }

local function trimZeros(s: string): string
	if string.find(s, ".", 1, true) then
		s = string.gsub(s, "0+$", "")
		s = string.gsub(s, "%.$", "")
	end
	return s
end

-- 1234 -> "1.23K", 15_600_000 -> "15.6M". Always rounds down so we never show
-- more money than the player really has.
function Format.Number(n: number): string
	if n ~= n then
		return "0"
	end
	if n == math.huge then
		return "∞"
	end
	local sign = ""
	if n < 0 then
		sign = "-"
		n = -n
	end
	if n < 1000 then
		return sign .. tostring(math.floor(n + 1e-9))
	end
	local tier = 0
	while tier < #SUFFIXES - 1 and n >= 1000 ^ (tier + 1) do
		tier += 1
	end
	local scaled = n / 1000 ^ tier
	if scaled >= 1000 then
		-- Past the last suffix: "1.23e36" (still rounded down).
		local exponent = math.floor(math.log10(n))
		local mantissa = n / 10 ^ exponent
		if mantissa >= 10 then
			mantissa /= 10
			exponent += 1
		elseif mantissa < 1 then
			mantissa *= 10
			exponent -= 1
		end
		local digits = trimZeros(string.format("%.2f", math.floor(mantissa * 100 + 1e-9) / 100))
		return sign .. digits .. "e" .. tostring(exponent)
	end
	local text
	if scaled >= 100 then
		text = string.format("%d", math.floor(scaled + 1e-9))
	elseif scaled >= 10 then
		text = trimZeros(string.format("%.1f", math.floor(scaled * 10 + 1e-9) / 10))
	else
		text = trimZeros(string.format("%.2f", math.floor(scaled * 100 + 1e-9) / 100))
	end
	return sign .. text .. SUFFIXES[tier + 1]
end

function Format.Money(n: number): string
	return "$" .. Format.Number(n)
end

-- 1234567 -> "1,234,567". Numbers too big to write out in full (or not a
-- number at all) use Format.Number instead.
function Format.Commas(n: number): string
	if not (math.abs(n) < 1e15) then
		return Format.Number(n)
	end
	local s = tostring(math.floor(math.abs(n) + 1e-9))
	local out = string.reverse((string.gsub(string.reverse(s), "(%d%d%d)", "%1,")))
	out = string.gsub(out, "^,", "")
	if n < 0 then
		out = "-" .. out
	end
	return out
end

-- 75 -> "1m 15s", 7200 -> "2h 0m"
function Format.Time(seconds: number): string
	seconds = math.max(0, math.floor(seconds))
	local h = seconds // 3600
	local m = (seconds % 3600) // 60
	local s = seconds % 60
	if h > 0 then
		return string.format("%dh %dm", h, m)
	elseif m > 0 then
		return string.format("%dm %ds", m, s)
	end
	return string.format("%ds", s)
end

-- 1.5 -> "x1.5", 2 -> "x2", 6_077_163.36 -> "x6.07M"
function Format.Multiplier(x: number): string
	if x >= 1000 then
		return "x" .. Format.Number(x)
	end
	return "x" .. trimZeros(string.format("%.2f", x))
end

-- What a cash pack is worth next to the player's next rebirth, which is what
-- cash is for in the end (and a rebirth takes the cash that is left). Rounded
-- down, and in steps of 5% from 10% up, so it never promises too much and
-- there are few different texts to translate.
function Format.RebirthCover(amount: number, rebirthPrice: number): string
	if rebirthPrice <= 0 or amount ~= amount or amount <= 0 then
		return ""
	end
	-- (A whisker more, so a pack worth 20% of an odd price, rounded down to
	-- whole cash, still reads "20%" and not "15%".)
	local percent = amount / rebirthPrice * 100 + 1e-6
	if amount > rebirthPrice then
		return "More than your next rebirth"
	elseif percent < 1 then
		return "Less than 1% of your next rebirth"
	end
	local shown = if percent >= 10 then math.floor(percent / 5) * 5 else math.floor(percent)
	return string.format("Covers %d%% of your next rebirth", shown)
end

-- Whether Roblox's automatic translation (turned on in the Creator Dashboard)
-- may translate a text players see. Not if it shows an amount of cash or a
-- time ("$1.5K", "R$ 99", "4m 30s", "4:30"): each new value would be another
-- string to translate. (Text with a player's name isn't translated either.)
function Format.Translatable(text: string): boolean
	return not (string.find(text, "%$%s*%d") or string.find(text, "%d[hms]%f[%W]") or string.find(text, "%d:%d"))
end

return Format
