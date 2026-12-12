--[[
	Creates the game's passes and developer products on Roblox (through Open
	Cloud) and writes their IDs into src/shared/Config.luau, instead of
	creating ten items by hand and copying ten IDs.

	    lune run tools/create_store_items.luau <universeId> [--dry-run]

	Run it from the project folder, after the game has been published once.
	The API key comes from the ROBLOX_API_KEY environment variable (it is never
	printed or written anywhere). Make one at
	https://create.roblox.com/dashboard/credentials with these scopes, for this
	experience only: game-pass:read, game-pass:write, developer-product:read
	and developer-product:write.

	An item that already exists on the experience under the same name is used
	as it is, so running the tool again creates nothing twice. Items whose Id
	is already set in Config are left alone.

	--dry-run         say what would be created or reused; change nothing
	--check-ids       only say which items in Config have no ID yet (no
	                  universe ID or key needed; tools/build.sh uses it)
	--config <path>   the Config file to read and write (for tests)
	--store <folder>  where the item pictures are (default: store)
	--base-url <url>  the API to talk to (for tests; default: Roblox)
]]

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local net = require("@lune/net")
local process = require("@lune/process")
local serde = require("@lune/serde")
local task = require("@lune/task")

type Kind = {
	Label: string, -- "game pass"
	Plural: string, -- "game passes"
	Section: string, -- the table in Config
	Path: string, -- after /universes/<id>/
	ListField: string, -- the list in a "list" answer
	IdField: string, -- the ID in an item
	Scope: string, -- "game-pass"
	ImageFolder: string, -- under the store folder
	Wait: number, -- seconds between creating two items (Roblox's rate limit)
}

type Item = {
	Kind: Kind,
	Key: string,
	Name: string,
	Description: string,
	Price: number,
	Order: number,
	Id: number,
	Status: string, -- what happened to it, for the summary
}

local PASSES: Kind = {
	Label = "game pass",
	Plural = "game passes",
	Section = "GamePasses",
	Path = "game-passes/v1/universes/%s/game-passes",
	ListField = "gamePasses",
	IdField = "gamePassId",
	Scope = "game-pass",
	ImageFolder = "passes",
	Wait = 0.25, -- 5 a second allowed
}
local PRODUCTS: Kind = {
	Label = "developer product",
	Plural = "developer products",
	Section = "Products",
	Path = "developer-products/v2/universes/%s/developer-products",
	ListField = "developerProducts",
	IdField = "productId",
	Scope = "developer-product",
	ImageFolder = "products",
	Wait = 0.4, -- 3 a second allowed
}

local MAX_IMAGE_BYTES = 5 * 1024 * 1024
-- How often an item's creation is tried, and how long to wait before each
-- look for it in Roblox's list after a try that may or may not have worked.
local CREATE_TRIES = 3
local CREATE_CHECK_WAITS = { 2, 5, 10, 20 }
-- (Tests shorten those waits: seconds, separated by commas.)
do
	local override = process.env.STORE_TOOL_RECHECK_WAITS
	if override and override ~= "" then
		local waits: { number } = {}
		for part in string.gmatch(override, "[^,]+") do
			local seconds = tonumber(part)
			if seconds and seconds >= 0 then
				table.insert(waits, seconds)
			end
		end
		if #waits > 0 then
			CREATE_CHECK_WAITS = waits
		end
	end
end
local KEY_PAGE = "https://create.roblox.com/dashboard/credentials"

-- Stops with a message. (Errors here are for the person running the tool:
-- no stack trace.)
local function fail(message: string): never
	print("")
	print("STOPPED: " .. message)
	return process.exit(1)
end

---------------------------------------------------------------------------
-- Arguments
---------------------------------------------------------------------------

local universeId: string? = nil
local dryRun = false
local checkIds = false
local configPath = "src/shared/Config.luau"
local storeFolder = "store"
local baseUrl = "https://apis.roblox.com"

do
	local args = process.args
	local i = 1
	while i <= #args do
		local arg = args[i]
		if arg == "--dry-run" then
			dryRun = true
		elseif arg == "--check-ids" then
			checkIds = true
		elseif arg == "--config" or arg == "--store" or arg == "--base-url" then
			local value = args[i + 1]
			if not value then
				fail(arg .. " needs a value.")
			end
			if arg == "--config" then
				configPath = value
			elseif arg == "--store" then
				storeFolder = value
			else
				baseUrl = (string.gsub(value, "/+$", ""))
			end
			i += 1
		elseif string.match(arg, "^%d+$") and not universeId then
			universeId = arg
		else
			fail(
				"Don't know what to do with '"
					.. arg
					.. "'.\nUsage: lune run tools/create_store_items.luau <universeId> [--dry-run]"
			)
		end
		i += 1
	end
end

if not universeId and not checkIds then
	fail(
		"Which experience? Give its universe ID:\n"
			.. "    lune run tools/create_store_items.luau <universeId> [--dry-run]\n"
			.. "Find it on the Creator Dashboard: the ... menu on your game's tile, then Copy Universe ID."
	)
end
if not fs.isFile(configPath) then
	fail("Can't find " .. configPath .. ". Run this from the project folder (the one with README.md in it).")
end

local apiKey = process.env.ROBLOX_API_KEY
if apiKey == "" then
	apiKey = nil
end
if apiKey then
	apiKey = (string.gsub(apiKey, "^%s+", ""))
	apiKey = (string.gsub(apiKey :: string, "%s+$", ""))
end
if not apiKey and not dryRun and not checkIds then
	fail(
		"No API key. Make one at "
			.. KEY_PAGE
			.. " and put it in the ROBLOX_API_KEY environment variable:\n"
			.. '    PowerShell:  $env:ROBLOX_API_KEY = "paste-the-key-here"\n'
			.. '    bash:        export ROBLOX_API_KEY="paste-the-key-here"'
	)
end

---------------------------------------------------------------------------
-- The items, from Config
---------------------------------------------------------------------------

local function loadConfig(): any
	local source = fs.readFile(configPath)
	local ok, result = pcall(function()
		return luau.load(source, { debugName = configPath, environment = { script = {} } })()
	end)
	if not ok or type(result) ~= "table" then
		fail("Could not read " .. configPath .. ": " .. tostring(result))
	end
	return result
end

local function itemsOf(config: any, kind: Kind): { Item }
	local list: { Item } = {}
	local section = config[kind.Section]
	if type(section) ~= "table" then
		fail(configPath .. " has no Config." .. kind.Section .. ".")
	end
	for key, info in section do
		local price = info.SuggestedPrice
		if type(info.Name) ~= "string" or type(price) ~= "number" or price < 1 or price % 1 ~= 0 then
			fail(string.format("Config.%s.%s needs a Name and a whole-number SuggestedPrice.", kind.Section, key))
		end
		table.insert(list, {
			Kind = kind,
			Key = key,
			Name = info.Name,
			Description = if type(info.Description) == "string" then info.Description else "",
			Price = price,
			Order = if type(info.Order) == "number" then info.Order else 0,
			Id = if type(info.Id) == "number" then info.Id else 0,
			Status = "",
		})
	end
	table.sort(list, function(a, b)
		if a.Order ~= b.Order then
			return a.Order < b.Order
		end
		return a.Key < b.Key
	end)
	return list
end

---------------------------------------------------------------------------
-- Talking to Roblox
---------------------------------------------------------------------------

local function urlFor(kind: Kind, rest: string): string
	return baseUrl .. "/" .. string.format(kind.Path, universeId :: string) .. rest
end

local function shorten(text: string): string
	text = string.gsub(text, "%s+", " ")
	return if #text > 300 then string.sub(text, 1, 300) .. "..." else text
end

-- One request, tried again a few times when Roblox says "too many requests"
-- or has a hiccup. Stops with a clear message on anything else that fails.
-- `creating`: the request creates an item, so it must never be sent again
-- blindly: when it may have gone through although no good answer came back,
-- this returns nil and why, and the caller looks for the item first.
local function call(
	kind: Kind,
	method: string,
	url: string,
	doing: string,
	headers: { [string]: string }?,
	body: string?,
	creating: boolean?
): (any, string?)
	local all: { [string]: string } = { ["x-api-key"] = apiKey :: string }
	for name, value in headers or {} do
		all[name] = value
	end
	local response
	for attempt = 1, 4 do
		local ok, result = pcall(net.request, { url = url, method = method, headers = all, body = body })
		if not ok then
			if creating then
				-- The request may have reached Roblox all the same.
				return nil, "no answer came back (" .. shorten(tostring(result)) .. ")"
			end
			if attempt == 4 then
				fail("Could not reach Roblox while " .. doing .. ": " .. shorten(tostring(result)))
			end
			task.wait(attempt * 2)
			continue
		end
		response = result
		local status = response.statusCode
		if status ~= 429 and status < 500 then
			break
		end
		if creating and status ~= 429 then
			-- A server error can come after the item was made. (429 can't:
			-- Roblox turned the request away, so it is safe to send again.)
			return nil, string.format("Roblox answered %d %s", status, shorten(response.body))
		end
		if attempt == 4 then
			break
		end
		local after = tonumber(response.headers["retry-after"])
		task.wait(math.clamp(after or attempt * 2, 1, 30))
	end
	local status = response.statusCode
	if response.ok then
		return response
	end
	local access = if method == "GET" then "read" else "write"
	if status == 401 then
		fail(
			"Roblox did not accept the API key (401) while "
				.. doing
				.. ". Check ROBLOX_API_KEY: copy the key again from "
				.. KEY_PAGE
				.. "."
		)
	elseif status == 403 then
		fail(
			string.format(
				"Roblox refused (403) while %s. The API key is missing the %s:%s permission for this experience.\n"
					.. "Open %s, edit the key, add %s:%s with this experience selected, save, and run this again.",
				doing,
				kind.Scope,
				access,
				KEY_PAGE,
				kind.Scope,
				access
			)
		)
	elseif status == 404 then
		fail(
			string.format(
				"Roblox found no experience with universe ID %s (404) while %s. Check the number: it is the universe ID, not the place ID.",
				universeId :: string,
				doing
			)
		)
	elseif string.find(response.body, "DuplicateProductName", 1, true) then
		if creating then
			return nil, "Roblox says a product with that name already exists"
		end
		fail(
			"Roblox says a product with that name already exists, while "
				.. doing
				.. ". Run the tool again in a minute: it will find the existing one and use it."
		)
	end
	return fail(
		string.format(
			"Roblox answered %d %s while %s: %s",
			status,
			response.statusMessage or "",
			doing,
			shorten(response.body)
		)
	)
end

-- Every item of this kind the experience already has, by name: a list for
-- each name, oldest (lowest ID) first. More than one is trouble: see
-- reportDuplicates.
local function existingItems(kind: Kind): { [string]: { any } }
	local byName: { [string]: { any } } = {}
	local token: string? = nil
	for _ = 1, 200 do
		local url = urlFor(kind, "/creator?pageSize=50")
		if token then
			url ..= "&pageToken=" .. net.urlEncode(token)
		end
		local response = call(kind, "GET", url, "listing the " .. kind.Plural .. " you already have")
		local ok, decoded = pcall(serde.decode, "json" :: "json", response.body)
		if not ok or type(decoded) ~= "table" then
			fail("Roblox's list of " .. kind.Plural .. " could not be read: " .. shorten(response.body))
		end
		for _, entry in decoded[kind.ListField] or {} do
			local name, id = entry.name, entry[kind.IdField]
			if type(name) == "string" and type(id) == "number" then
				local copies = byName[name] or {}
				byName[name] = copies
				table.insert(copies, entry)
			end
		end
		token = decoded.nextPageToken
		if type(token) ~= "string" or token == "" then
			break
		end
		task.wait(0.15)
	end
	for _, copies in byName do
		table.sort(copies, function(a, b)
			return a[kind.IdField] < b[kind.IdField]
		end)
	end
	return byName
end

local function idList(kind: Kind, copies: { any }): string
	local ids: { string } = {}
	for _, copy in copies do
		table.insert(ids, string.format("%d", copy[kind.IdField]))
	end
	return table.concat(ids, ", ")
end

local function imagePath(item: Item): string?
	local path = storeFolder .. "/" .. item.Kind.ImageFolder .. "/" .. item.Key .. ".png"
	if not fs.isFile(path) then
		return nil
	end
	return path
end

-- A multipart/form-data body: one part per field, then the picture.
local function formBody(fields: { { string } }, fileName: string?, fileBytes: string?): (string, string)
	local boundary = "----SlimeFactoryStoreItems" .. tostring(os.time()) .. tostring(math.random(100000, 999999))
	local parts: { string } = {}
	for _, field in fields do
		table.insert(
			parts,
			"--"
				.. boundary
				.. '\r\nContent-Disposition: form-data; name="'
				.. field[1]
				.. '"\r\n\r\n'
				.. field[2]
				.. "\r\n"
		)
	end
	if fileName and fileBytes then
		table.insert(
			parts,
			"--"
				.. boundary
				.. '\r\nContent-Disposition: form-data; name="imageFile"; filename="'
				.. fileName
				.. '"\r\nContent-Type: image/png\r\n\r\n'
				.. fileBytes
				.. "\r\n"
		)
	end
	table.insert(parts, "--" .. boundary .. "--\r\n")
	return table.concat(parts), "multipart/form-data; boundary=" .. boundary
end

local function create(item: Item): number
	local kind = item.Kind
	local fields = {
		{ "name", item.Name },
		{ "description", item.Description },
		{ "isForSale", "true" },
		{ "price", string.format("%d", item.Price) },
	}
	local fileName, fileBytes = nil, nil
	local path = imagePath(item)
	if path then
		local bytes = fs.readFile(path)
		if #bytes <= MAX_IMAGE_BYTES then
			fileName, fileBytes = item.Key .. ".png", bytes
		else
			print("    (" .. path .. " is over 5 MB, so it is created without a picture)")
		end
	end
	local body, contentType = formBody(fields, fileName, fileBytes)
	local doing = string.format("creating the %s '%s'", kind.Label, item.Name)
	local why = ""
	for attempt = 1, CREATE_TRIES do
		local response, doubt =
			call(kind, "POST", urlFor(kind, ""), doing, { ["Content-Type"] = contentType }, body, true)
		if response then
			local ok, decoded = pcall(serde.decode, "json" :: "json", response.body)
			local id = if ok and type(decoded) == "table" then decoded[kind.IdField] else nil
			if type(id) == "number" and id > 0 and id % 1 == 0 then
				return id
			end
			doubt = "Roblox's answer has no ID (" .. shorten(response.body) .. ")"
		end
		why = doubt or "no answer"
		-- The item may exist now. Two items with one name would be a trap: the
		-- game only knows the ID in Config, so a player who bought the other
		-- one would pay and get nothing. So look for it before trying again
		-- (several times, over about half a minute: Roblox's list can be well
		-- behind).
		print(
			string.format("    (%s while %s: checking whether it was created; this can take a minute...)", why, doing)
		)
		for _, wait in CREATE_CHECK_WAITS do
			task.wait(wait)
			local found = existingItems(kind)[item.Name]
			if found then
				print("    (yes, it was: using it)")
				return found[1][kind.IdField]
			end
		end
		if attempt < CREATE_TRIES then
			print("    (it was not: trying again)")
		end
	end
	return fail(
		string.format(
			"Could not create the %s '%s' after %d tries: %s.\n"
				.. "Before running this again, look at the Creator Dashboard: if '%s' is there more than once, delete the extra ones.",
			kind.Label,
			item.Name,
			CREATE_TRIES,
			why,
			item.Name
		)
	)
end

---------------------------------------------------------------------------
-- Writing IDs into Config
---------------------------------------------------------------------------

-- Puts the ID in place of `Id = 0` in that entry of that table, and nowhere
-- else. Returns the new text, or nil if the entry isn't laid out as expected.
local function withId(source: string, item: Item): string?
	local open = "Config." .. item.Kind.Section .. " = {\n"
	local from = string.find(source, "\n" .. open, 1, true)
	if not from then
		return nil
	end
	local sectionStart = from + #open
	local sectionEnd = string.find(source, "\n}\n", sectionStart, true)
	if not sectionEnd then
		return nil
	end
	local section = string.sub(source, sectionStart, sectionEnd)
	local entry = "\n\t" .. item.Key .. " = {\n\t\tId = 0,\n"
	local at = string.find(section, entry, 1, true)
	if not at then
		return nil
	end
	local replaced = string.sub(section, 1, at - 1)
		.. "\n\t"
		.. item.Key
		.. " = {\n\t\tId = "
		.. string.format("%d", item.Id)
		.. ",\n"
		.. string.sub(section, at + #entry)
	return string.sub(source, 1, sectionStart - 1) .. replaced .. string.sub(source, sectionEnd + 1)
end

local notWritten: { Item } = {}

local function saveId(item: Item)
	-- (Windows checkouts can have CRLF line endings: they are kept.)
	local source = fs.readFile(configPath)
	local crlf = string.find(source, "\r\n", 1, true) ~= nil
	if crlf then
		source = string.gsub(source, "\r\n", "\n")
	end
	local updated = withId(source, item)
	if not updated then
		table.insert(notWritten, item)
		return
	end
	if crlf then
		updated = string.gsub(updated, "\n", "\r\n")
	end
	fs.writeFile(configPath, updated)
end

---------------------------------------------------------------------------
-- Main
---------------------------------------------------------------------------

local config = loadConfig()
local items: { Item } = {}
for _, kind in { PASSES, PRODUCTS } do
	for _, item in itemsOf(config, kind) do
		table.insert(items, item)
	end
end

if checkIds then
	local missing: { string } = {}
	for _, item in items do
		if item.Id == 0 then
			table.insert(missing, item.Key)
		end
	end
	if #missing > 0 then
		print(string.format("WARNING: %d of %d store items have no ID in %s (Id = 0):", #missing, #items, configPath))
		print("    " .. table.concat(missing, ", "))
		print('  The shop shows "Soon" for those, and their game passes give no perks.')
		print("  That is right before the items exist on Roblox. If they DO exist, do not publish this")
		print('  build: put the IDs back first (see "Make money from it" in README.md).')
	else
		print("Every store item has its ID in " .. configPath .. ".")
	end
	process.exit(0)
end

print(
	string.format(
		"Store items for universe %s%s",
		universeId :: string,
		if dryRun then " (dry run: nothing is changed)" else ""
	)
)
if dryRun and not apiKey then
	print(
		"No ROBLOX_API_KEY is set, so this can't see which items the experience already has: every item is listed as new."
	)
end

local created, reused, kept = 0, 0, 0
for _, kind in { PASSES, PRODUCTS } do
	local todo = false
	for _, item in items do
		if item.Kind == kind and item.Id == 0 then
			todo = true
		end
	end
	print("")
	print(string.upper(string.sub(kind.Plural, 1, 1)) .. string.sub(kind.Plural, 2))
	local existing: { [string]: { any } } = if todo and apiKey then existingItems(kind) else {}
	for _, item in items do
		if item.Kind ~= kind then
			continue
		end
		local label = string.format("  %-14s %-20s %4d R$  ", item.Key, '"' .. item.Name .. '"', item.Price)
		if item.Id ~= 0 then
			kept += 1
			item.Status = "already in Config"
			print(label .. "already in Config (Id " .. string.format("%d", item.Id) .. "), left alone")
			continue
		end
		local copies = existing[item.Name]
		local found = copies and copies[1]
		if copies and #copies > 1 then
			-- Which one to use can't be known for sure. The oldest is the one
			-- players are most likely to own already.
			print(
				string.format(
					'  WARNING: Roblox already has %d %s named "%s" (IDs %s). Using the oldest, %d:',
					#copies,
					kind.Plural,
					item.Name,
					idList(kind, copies),
					found[kind.IdField]
				)
			)
			print("           it is the one players are most likely to own already. See the end of this run.")
		end
		if found then
			reused += 1
			item.Id = found[kind.IdField]
			item.Status = "already on Roblox"
			local notes = ""
			local onRoblox = type(found.priceInformation) == "table" and found.priceInformation.defaultPriceInRobux
			if found.isForSale == false then
				notes = " (it is not for sale: put it on sale on the Creator Dashboard)"
			elseif type(onRoblox) == "number" and onRoblox ~= item.Price then
				notes = string.format(" (its price on Roblox is %d R$: kept)", onRoblox)
			end
			print(label .. "already on Roblox, Id " .. string.format("%d", item.Id) .. notes)
			if not dryRun then
				saveId(item)
			end
			continue
		end
		local picture = imagePath(item)
		if dryRun then
			created += 1
			item.Status = "would be created"
			print(label .. "would be created" .. (if picture then " with " .. picture else ", without a picture"))
			continue
		end
		item.Id = create(item)
		item.Status = "created"
		created += 1
		saveId(item)
		print(
			label
				.. "created, Id "
				.. string.format("%d", item.Id)
				.. (if picture then "" else " (no picture: add one on the Creator Dashboard if you like)")
		)
		task.wait(kind.Wait)
	end
end

print("")
if dryRun then
	print(
		string.format(
			"Dry run: %d would be created, %d already on Roblox, %d already in Config. Nothing was changed.",
			created,
			reused,
			kept
		)
	)
	print("Run it again without --dry-run to do it.")
	process.exit(0)
end

-- Two items on Roblox with one of the game's names is a trap: the game only
-- knows the ID in Config, so a player who buys the other copy pays and gets
-- nothing. It can happen when Roblox's list was far behind after a create
-- whose answer was lost, or when an item was also made by hand. Nothing is
-- changed here (the other copy may be one the owner wants): the owner is told.
-- Returns how many names have more than one copy.
local function reportDuplicates(): number
	local count = 0
	for _, kind in { PASSES, PRODUCTS } do
		local existing = existingItems(kind)
		for _, item in items do
			local copies = existing[item.Name]
			if item.Kind ~= kind or not copies or #copies < 2 then
				continue
			end
			if count == 0 then
				print("")
				print("WARNING: SOME ITEMS EXIST MORE THAN ONCE ON ROBLOX")
			end
			count += 1
			print(
				string.format('  %d %s are named "%s": IDs %s.', #copies, kind.Plural, item.Name, idList(kind, copies))
			)
			print(string.format("    The game uses Id %d (Config.%s.%s).", item.Id, kind.Section, item.Key))
			for _, copy in copies do
				if copy[kind.IdField] ~= item.Id then
					print(
						string.format(
							"    Take %d off sale on the Creator Dashboard: a player who buys that copy pays and gets nothing.",
							copy[kind.IdField]
						)
					)
				end
			end
		end
	end
	if count > 0 then
		print("  The tool changed none of them. (If players already own the other copy, put ITS Id in Config instead,")
		print("  and take this one off sale.)")
	end
	return count
end

print(string.format("Done: %d created, %d already on Roblox, %d already in Config.", created, reused, kept))
if created + reused == 0 then
	print("Every Id in " .. configPath .. " was set already: nothing to do.")
	if reportDuplicates() > 0 then
		process.exit(1)
	end
	process.exit(0)
end
if #notWritten == 0 then
	print("The IDs are written into " .. configPath .. ".")
else
	print(
		"These IDs could NOT be written into "
			.. configPath
			.. " (the entry isn't laid out as `Id = 0,` on its own line). Type them in by hand:"
	)
	for _, item in notWritten do
		print(string.format("    Config.%s.%s  Id = %d,", item.Kind.Section, item.Key, item.Id))
	end
end
print("")
print("If you edit in Studio instead: open ReplicatedStorage > Shared > Config and")
print("replace each entry's `Id = 0,` line with the line below.")
for _, kind in { PASSES, PRODUCTS } do
	print("  Config." .. kind.Section)
	for _, item in items do
		if item.Kind == kind and item.Id ~= 0 then
			print(string.format("    %-14s Id = %d,", item.Key, item.Id))
		end
	end
end
print("")
print("Next:")
print("  1. Rebuild the place (tools/build.sh, or `rojo build default.project.json -o SlimeFactoryTycoon.rbxl`),")
print("     or paste the lines above into Studio's Config. Then File > Publish to Roblox again.")
print("  2. KEEP THE IDS. Commit and push the changed " .. configPath .. " (git add, git commit, git push),")
print("     or give the lines above to whoever keeps the project on GitHub. They exist nowhere else.")
print("  3. From now on, never publish a build whose Config still says `Id = 0` for these items:")
print('     the shop would show "Soon" again and players would lose the passes they paid for.')
print("     tools/build.sh warns when IDs are missing.")
print("  4. Look at the Creator Dashboard once: it should show each of these " .. #items .. " names exactly once.")
if reportDuplicates() > 0 then
	process.exit(1)
end
