--[[
	Tests tools/create_store_items.luau against a fake Roblox Open Cloud API
	on this machine. Nothing here touches the real Roblox, and the tool works
	on a copy of Config.luau in a temporary folder.

	    lune run tests/store_items.luau
]]

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local net = require("@lune/net")
local process = require("@lune/process")
local serde = require("@lune/serde")

local TOOL = "tools/create_store_items.luau"
local CONFIG = "src/shared/Config.luau"
local UNIVERSE = "4242"
local KEY = "test-key-do-not-print-0123456789"
local PNG = "\137PNG\r\n\26\n\0\0\0fake picture \255\254 bytes\r\n--not-a-boundary\r\n"

local checks, failed = 0, 0
local function expect(condition: any, message: string)
	checks += 1
	if not condition then
		failed += 1
		print("  FAIL: " .. message)
	end
end

---------------------------------------------------------------------------
-- The fake API
---------------------------------------------------------------------------

type Stored = {
	id: number,
	name: string,
	fields: { [string]: string },
	forSale: boolean,
	price: number,
	visibleAt: number?, -- os.clock() from when lists show it (see ListLag)
}
type Recorded = {
	Method: string,
	Path: string,
	Query: { [string]: any },
	Headers: { [string]: string },
	Body: string,
	Parts: { [string]: Part }?,
}
type Part = { Value: string, FileName: string?, ContentType: string? }

local api = {
	Passes = {} :: { Stored },
	Products = {} :: { Stored },
	Requests = {} :: { Recorded },
	NextId = 1000,
	PageSize = 2, -- small pages, so listing has to follow nextPageToken
	Refuse = {} :: { [string]: number }, -- "POST passes" -> status to answer with
	TooManyOnce = {} :: { [string]: boolean }, -- answer 429 to the next such request
	BadKey = false,
	-- "POST passes" -> { Name, Answer }: the item with that name IS created,
	-- but the answer is lost: a 502, or a 200 nobody can read. Once.
	CreatedButLost = {} :: { [string]: { Name: string, Answer: string } },
	-- "POST passes" -> answer 500 to the next such request, creating nothing.
	FailOnce = {} :: { [string]: boolean },
	-- Seconds a newly created item takes to show up in the lists.
	ListLag = 0,
}

local function reset()
	api.Passes, api.Products, api.Requests = {}, {}, {}
	api.NextId = 1000
	api.Refuse, api.TooManyOnce = {}, {}
	api.CreatedButLost, api.FailOnce = {}, {}
	api.ListLag, api.PageSize = 0, 2
end

local function addExisting(list: { Stored }, id: number, name: string, forSale: boolean?, price: number?)
	table.insert(list, { id = id, name = name, fields = {}, forSale = forSale ~= false, price = price or 1 })
end

-- Splits a multipart/form-data body into its parts, by field name.
local function parseMultipart(contentType: string, body: string): { [string]: Part }?
	local boundary = string.match(contentType, "^multipart/form%-data; boundary=(.+)$")
	if not boundary then
		return nil
	end
	local parts: { [string]: Part } = {}
	local delimiter = "--" .. boundary
	local at = string.find(body, delimiter, 1, true)
	while at do
		local start = at + #delimiter
		if string.sub(body, start, start + 1) == "--" then
			break
		end
		local nextAt = string.find(body, "\r\n" .. delimiter, start, true)
		if not nextAt then
			return nil
		end
		local chunk = string.sub(body, start + 2, nextAt - 1) -- after the line break
		local headEnd = string.find(chunk, "\r\n\r\n", 1, true)
		if not headEnd then
			return nil
		end
		local head = string.sub(chunk, 1, headEnd - 1)
		local name = string.match(head, 'name="([^"]*)"')
		if not name then
			return nil
		end
		parts[name] = {
			Value = string.sub(chunk, headEnd + 4),
			FileName = string.match(head, 'filename="([^"]*)"'),
			ContentType = string.match(head, "Content%-Type: ([^\r\n]+)"),
		}
		at = nextAt + 2
	end
	return parts
end

local function json(status: number, value: any): any
	return { status = status, headers = { ["Content-Type"] = "application/json" }, body = serde.encode("json", value) }
end

local function handle(request: any): any
	local headers: { [string]: string } = {}
	for name, value in request.headers do
		headers[string.lower(name)] = value
	end
	local recorded: Recorded = {
		Method = request.method,
		Path = request.path,
		Query = request.query or {},
		Headers = headers,
		Body = request.body or "",
	}
	table.insert(api.Requests, recorded)
	if api.BadKey or headers["x-api-key"] ~= KEY then
		return json(401, { errorCode = "Unauthenticated", errorMessage = "Invalid API key" })
	end

	local kind, list, listField, idField
	local rest = string.match(request.path, "^/game%-passes/v1/universes/" .. UNIVERSE .. "/game%-passes(.*)$")
	if rest then
		kind, list, listField, idField = "passes", api.Passes, "gamePasses", "gamePassId"
	else
		rest =
			string.match(request.path, "^/developer%-products/v2/universes/" .. UNIVERSE .. "/developer%-products(.*)$")
		if rest then
			kind, list, listField, idField = "products", api.Products, "developerProducts", "productId"
		end
	end
	if not kind then
		return json(404, { errorCode = "NotFound", errorMessage = "No such universe or path" })
	end
	local what = request.method .. " " .. kind
	if api.TooManyOnce[what] then
		api.TooManyOnce[what] = nil
		return { status = 429, headers = { ["Retry-After"] = "1" }, body = "Too many requests" }
	end
	if api.FailOnce[what] then
		api.FailOnce[what] = nil
		return json(500, { errorCode = "InternalError", errorMessage = "Try again" })
	end
	if api.Refuse[what] then
		return json(api.Refuse[what], { errorCode = "Forbidden", errorMessage = "Insufficient scope" })
	end

	if request.method == "GET" and rest == "/creator" then
		local from = tonumber(recorded.Query.pageToken) or 1
		local page = {}
		local all = list
		list = {}
		for _, stored in all do
			if not stored.visibleAt or os.clock() >= stored.visibleAt then
				table.insert(list, stored)
			end
		end
		for i = from, math.min(#list, from + api.PageSize - 1) do
			local stored = list[i]
			table.insert(page, {
				[idField] = stored.id,
				name = stored.name,
				isForSale = stored.forSale,
				priceInformation = { defaultPriceInRobux = stored.price },
			})
		end
		local answer: { [string]: any } = { [listField] = page }
		if from + api.PageSize <= #list then
			answer.nextPageToken = tostring(from + api.PageSize)
		end
		return json(200, answer)
	elseif request.method == "POST" and rest == "" then
		local parts = parseMultipart(headers["content-type"] or "", recorded.Body)
		recorded.Parts = parts
		if not parts or not parts.name or parts.name.Value == "" then
			-- (As Roblox does for a body that isn't multipart/form-data.)
			return json(415, { errorCode = "UnsupportedMediaType", errorMessage = "Expected multipart/form-data" })
		end
		for _, stored in list do
			if stored.name == parts.name.Value and kind == "products" then
				return json(409, { errorCode = "DuplicateProductName", errorMessage = "Duplicate" })
			end
		end
		api.NextId += 1
		local fields: { [string]: string } = {}
		for name, part in parts do
			fields[name] = part.Value
		end
		table.insert(list, {
			id = api.NextId,
			name = parts.name.Value,
			visibleAt = if api.ListLag > 0 then os.clock() + api.ListLag else nil,
			fields = fields,
			forSale = fields.isForSale == "true",
			price = tonumber(fields.price) or 0,
		})
		local lost = api.CreatedButLost[what]
		if lost and lost.Name == parts.name.Value then
			api.CreatedButLost[what] = nil
			if lost.Answer == "502" then
				return { status = 502, headers = {}, body = "Bad Gateway" }
			end
			return { status = 200, headers = {}, body = "<html>not what you asked for</html>" }
		end
		return json(200, { [idField] = api.NextId, name = parts.name.Value })
	end
	return json(405, { errorCode = "MethodNotAllowed", errorMessage = request.method .. " " .. request.path })
end

local port = 0
local server
for candidate = 47611, 47650 do
	local ok, result = pcall(net.serve, candidate, { address = "http://127.0.0.1", handleRequest = handle })
	if ok then
		port, server = candidate, result
		break
	end
end
assert(server, "could not start the fake API on a local port")

---------------------------------------------------------------------------
-- Running the tool
---------------------------------------------------------------------------

local temp = "build/store_items_test"
if fs.isDir(temp) then
	fs.removeDir(temp)
end
fs.writeDir(temp)
fs.writeDir(temp .. "/store")
fs.writeDir(temp .. "/store/passes")
fs.writeDir(temp .. "/store/products")
fs.writeFile(temp .. "/store/passes/DoubleCash.png", PNG)
fs.writeFile(temp .. "/store/products/CashLarge.png", PNG)
local configCopy = temp .. "/Config.luau"
-- (Windows checkouts have CRLF line endings. The tests work on an LF copy,
-- and try a CRLF one too, whichever the real file has.)
local original = (string.gsub(fs.readFile(CONFIG), "\r\n", "\n"))

local function freshConfig()
	fs.writeFile(configCopy, original)
end

type Run = { Code: number, Out: string }

local function run(options: { Key: string?, DryRun: boolean?, Universe: string? }): Run
	local args =
		{ "run", TOOL, options.Universe or UNIVERSE, "--base-url", "http://127.0.0.1:" .. port, "--config", configCopy }
	table.insert(args, "--store")
	table.insert(args, temp .. "/store")
	if options.DryRun then
		table.insert(args, "--dry-run")
	end
	local result = process.exec("lune", args, {
		-- (The waits before each look for an item whose creation may have
		-- worked are 2, 5, 10 and 20 s for real: shortened here.)
		env = { ROBLOX_API_KEY = options.Key or "", STORE_TOOL_RECHECK_WAITS = "0.3,0.6,1,2" },
	})
	return { Code = result.code, Out = result.stdout .. result.stderr }
end

local function loadConfig(path: string): any
	return luau.load(fs.readFile(path), { debugName = path, environment = { script = {} } })()
end

local function requestsOf(method: string, pathPart: string): { Recorded }
	local list = {}
	for _, request in api.Requests do
		if request.Method == method and string.find(request.Path, pathPart, 1, true) then
			table.insert(list, request)
		end
	end
	return list
end

local function storedByName(list: { Stored }, name: string): Stored?
	for _, stored in list do
		if stored.name == name then
			return stored
		end
	end
	return nil
end

local real = loadConfig(CONFIG)
local passCount, productCount = 0, 0
for _ in real.GamePasses do
	passCount += 1
end
for _ in real.Products do
	productCount += 1
end

---------------------------------------------------------------------------
print("Store items tool: a first run creates what is missing and reuses the rest")
reset()
freshConfig()
-- The experience already has a VIP pass (on the second page of the list), a
-- Bucket of Cash, and items that have nothing to do with the game's.
addExisting(api.Passes, 501, "Old pass")
addExisting(api.Passes, 502, "Another old pass")
addExisting(api.Passes, 503, "VIP", true, 250)
addExisting(api.Products, 601, "Something else")
addExisting(api.Products, 602, "Yet another")
addExisting(api.Products, 603, "One more")
addExisting(api.Products, 604, "Bucket of Cash", false)
local first = run({ Key = KEY })
expect(first.Code == 0, "the tool finishes without an error (exit " .. first.Code .. ")\n" .. first.Out)
expect(not string.find(first.Out, KEY, 1, true), "the API key is never printed")

local allKeyed = #api.Requests > 0
for _, request in api.Requests do
	allKeyed = allKeyed and request.Headers["x-api-key"] == KEY
end
expect(allKeyed, "every request carries the key in the x-api-key header")

local passLists = requestsOf("GET", "/game-passes/creator")
local productLists = requestsOf("GET", "/developer-products/creator")
-- (Two pages each at the start; the check for duplicates at the end lists
-- them again.)
expect(
	#passLists >= 2 and #productLists >= 2,
	string.format("existing items are listed page by page (%d and %d requests)", #passLists, #productLists)
)
expect(
	passLists[1].Query.pageSize == "50" and passLists[1].Query.pageToken == nil and passLists[2].Query.pageToken == "3",
	"the list is asked for 50 at a time, then with the nextPageToken Roblox gave"
)

local passPosts = requestsOf("POST", "/game-passes")
local productPosts = requestsOf("POST", "/developer-products")
expect(
	#passPosts == passCount - 1 and #productPosts == productCount - 1,
	string.format("only the missing items are created (%d passes, %d products)", #passPosts, #productPosts)
)

local fieldsRight, multipart = true, true
for _, kind in { { "GamePasses", api.Passes }, { "Products", api.Products } } do
	for key, info in real[kind[1]] do
		local stored = storedByName(kind[2] :: any, info.Name)
		if not stored then
			fieldsRight = false
			print("    missing on the fake Roblox: " .. key)
		elseif stored.id > 1000 then
			local f = stored.fields
			if
				f.name ~= info.Name
				or f.description ~= info.Description
				or f.isForSale ~= "true"
				or f.price ~= tostring(info.SuggestedPrice)
			then
				fieldsRight = false
				print("    wrong fields for " .. key .. ": " .. serde.encode("json", f))
			end
		end
	end
end
for _, post in passPosts do
	multipart = multipart
		and post.Parts ~= nil
		and string.find(post.Headers["content-type"] or "", "^multipart/form%-data; boundary=") ~= nil
end
for _, post in productPosts do
	multipart = multipart
		and post.Parts ~= nil
		and string.find(post.Headers["content-type"] or "", "^multipart/form%-data; boundary=") ~= nil
end
expect(multipart, "items are created with multipart/form-data bodies")
expect(fieldsRight, "each new item has its name, description, isForSale = true and price = SuggestedPrice from Config")

local withPicture, withoutPicture = 0, 0
local pictureRight = true
for _, post in passPosts do
	local parts = post.Parts :: { [string]: Part }
	if parts.imageFile then
		withPicture += 1
		pictureRight = pictureRight
			and parts.name.Value == real.GamePasses.DoubleCash.Name
			and parts.imageFile.Value == PNG
			and parts.imageFile.FileName == "DoubleCash.png"
			and parts.imageFile.ContentType == "image/png"
	else
		withoutPicture += 1
	end
end
expect(withPicture == 1 and pictureRight, "a picture in store/passes/<Key>.png is uploaded as imageFile, byte for byte")
expect(withoutPicture == passCount - 2, "items without a picture are created without one")
local vaultPost
for _, post in productPosts do
	if (post.Parts :: any).name.Value == real.Products.CashLarge.Name then
		vaultPost = post
	end
end
expect(
	vaultPost and (vaultPost.Parts :: any).imageFile and (vaultPost.Parts :: any).imageFile.Value == PNG,
	"and so is one in store/products/<Key>.png"
)

local written = loadConfig(configCopy)
local idsRight = true
for _, kind in { { "GamePasses", api.Passes }, { "Products", api.Products } } do
	for key, info in real[kind[1]] do
		local stored = storedByName(kind[2] :: any, info.Name)
		if not stored or written[kind[1]][key].Id ~= stored.id then
			idsRight = false
			print(string.format("    %s.%s has Id %s", kind[1], key, tostring(written[kind[1]][key].Id)))
		end
	end
end
expect(idsRight, "every item's ID is written into its own entry in Config")
expect(
	written.GamePasses.VIP.Id == 503 and written.Products.CashSmall.Id == 604,
	"an item that already existed under the same name is reused, not created again"
)
expect(
	string.find(first.Out, "its price on Roblox is 250 R$", 1, true) ~= nil,
	"a reused pass with another price is pointed out, and left as it is"
)
expect(string.find(first.Out, "not for sale", 1, true) ~= nil, "and so is a reused item that is not for sale")

-- Only the `Id = 0,` lines of those entries changed.
local before, after = string.split(original, "\n"), string.split(fs.readFile(configCopy), "\n")
local changed, onlyIds = 0, #before == #after
for i, line in before do
	if after[i] ~= line then
		changed += 1
		onlyIds = onlyIds and line == "\t\tId = 0," and string.match(after[i] or "", "^\t\tId = %d+,$") ~= nil
	end
end
expect(
	onlyIds and changed == passCount + productCount,
	string.format("nothing else in Config changes (%d lines changed)", changed)
)
local badgesUntouched = true
for _, badge in written.Badges do
	badgesUntouched = badgesUntouched and badge.Id == 0
end
expect(badgesUntouched and written.Ads.PlacementId == 0, "other IDs in Config (badges, the ad placement) stay 0")
expect(
	string.find(first.Out, string.format("DoubleCash     Id = %d,", written.GamePasses.DoubleCash.Id), 1, true) ~= nil
		and string.find(first.Out, "Publish to Roblox", 1, true) ~= nil,
	"the summary lists the lines to paste into Studio's Config, and says to publish again"
)

---------------------------------------------------------------------------
print("Store items tool: running it again creates nothing")
local requestsBefore = #api.Requests
local again = run({ Key = KEY })
expect(
	again.Code == 0 and #requestsOf("POST", "/") == #passPosts + #productPosts,
	"a second run with the IDs in Config creates nothing"
)
expect(
	#api.Requests > requestsBefore
		and #requestsOf("GET", "/creator") == #api.Requests - #requestsOf("POST", "/")
		and fs.readFile(configCopy) == table.concat(after, "\n"),
	"it only lists the items (to check that none exists twice) and doesn't touch Config"
)
-- From a Config without the IDs (a fresh checkout, say): everything is found
-- on Roblox by name.
freshConfig()
local third = run({ Key = KEY })
local rewritten = loadConfig(configCopy)
expect(
	third.Code == 0
		and #requestsOf("POST", "/") == #passPosts + #productPosts
		and fs.readFile(configCopy) == table.concat(after, "\n"),
	"a run from a Config without IDs finds every item on Roblox by name and writes the same IDs"
)
expect(rewritten.GamePasses.DoubleCash.Id == written.GamePasses.DoubleCash.Id, "(the same IDs as the first time)")

-- A Windows checkout can have CRLF line endings: they are kept.
fs.writeFile(configCopy, (string.gsub(original, "\n", "\r\n")))
local windows = run({ Key = KEY })
expect(
	windows.Code == 0 and fs.readFile(configCopy) == (string.gsub(table.concat(after, "\n"), "\n", "\r\n")),
	"a Config with Windows line endings gets its IDs too, and keeps its line endings"
)

---------------------------------------------------------------------------
print("Store items tool: a dry run changes nothing")
reset()
freshConfig()
addExisting(api.Passes, 503, "VIP")
local dry = run({ Key = KEY, DryRun = true })
expect(
	dry.Code == 0 and #requestsOf("POST", "/") == 0 and #requestsOf("GET", "/creator") == 2,
	"a dry run lists existing items but creates nothing"
)
expect(fs.readFile(configCopy) == original, "and leaves Config alone")
expect(
	string.find(dry.Out, "would be created", 1, true) ~= nil
		and string.find(dry.Out, "already on Roblox, Id 503", 1, true) ~= nil,
	"it says what would be created and what would be reused"
)
expect(
	string.find(dry.Out, "would be created with " .. temp .. "/store/passes/DoubleCash.png", 1, true) ~= nil,
	"and which picture would be uploaded"
)
api.Requests = {}
local dryNoKey = run({ DryRun = true })
expect(dryNoKey.Code == 0 and #api.Requests == 0, "a dry run without an API key works, without asking Roblox anything")
expect(
	string.find(dryNoKey.Out, "can't see which items the experience already has", 1, true) ~= nil,
	"and says it can't check for existing items"
)
local noKey = run({})
expect(
	noKey.Code ~= 0 and #api.Requests == 0 and string.find(noKey.Out, "ROBLOX_API_KEY", 1, true) ~= nil,
	"a real run without an API key stops and says how to set one"
)
expect(fs.readFile(configCopy) == original, "(Config is still untouched)")

---------------------------------------------------------------------------
print("Store items tool: errors stop it, with a message that says what to fix")
reset()
freshConfig()
api.Refuse["GET passes"] = 403
local noRead = run({ Key = KEY })
expect(
	noRead.Code ~= 0 and string.find(noRead.Out, "game-pass:read", 1, true) ~= nil and #api.Requests == 1,
	"a key that may not list passes: the tool stops at once and names the missing game-pass:read permission"
)
expect(
	fs.readFile(configCopy) == original and not string.find(noRead.Out, KEY, 1, true),
	"(nothing is written, and the key isn't printed)"
)

reset()
freshConfig()
api.Refuse["POST products"] = 403
local noWrite = run({ Key = KEY })
local partly = loadConfig(configCopy)
expect(
	noWrite.Code ~= 0
		and string.find(noWrite.Out, "developer-product:write", 1, true) ~= nil
		and #requestsOf("POST", "/developer-products") == 1,
	"a key that may not create products: the tool stops at the first product and names developer-product:write"
)
local passesKept = true
for key in real.GamePasses do
	passesKept = passesKept and partly.GamePasses[key].Id > 1000
end
expect(
	passesKept and partly.Products.StarterPack.Id == 0,
	"the passes created before the error keep their IDs in Config"
)
api.Refuse = {}
local resumed = run({ Key = KEY })
local finished = loadConfig(configCopy)
expect(
	resumed.Code == 0 and #requestsOf("POST", "/game-passes") == passCount and finished.Products.StarterPack.Id > 1000,
	"running it again after fixing the key finishes the job without creating the passes twice"
)

reset()
freshConfig()
api.Refuse["POST passes"] = 403
local noPassWrite = run({ Key = KEY })
expect(
	noPassWrite.Code ~= 0
		and string.find(noPassWrite.Out, "game-pass:write", 1, true) ~= nil
		and #requestsOf("POST", "/") == 1,
	"a key that may not create passes: stops at the first pass and names game-pass:write"
)

reset()
freshConfig()
api.BadKey = true
local badKey = run({ Key = KEY })
api.BadKey = false
expect(
	badKey.Code ~= 0 and string.find(badKey.Out, "did not accept the API key", 1, true) ~= nil and #api.Requests == 1,
	"a key Roblox doesn't know: stops and says so"
)

reset()
freshConfig()
local wrongUniverse = run({ Key = KEY, Universe = "999" })
expect(
	wrongUniverse.Code ~= 0 and string.find(wrongUniverse.Out, "universe ID 999", 1, true) ~= nil,
	"a universe ID Roblox doesn't know: stops and says to check the number"
)

reset()
freshConfig()
api.Refuse["POST products"] = 500
local broken = run({ Key = KEY })
expect(
	broken.Code ~= 0
		and string.find(broken.Out, "500", 1, true) ~= nil
		and string.find(broken.Out, "delete the extra ones", 1, true) ~= nil
		and #requestsOf("POST", "/developer-products") == 3
		and #api.Products == 0,
	string.format(
		"a server error that keeps coming back stops the tool after 3 tries (%d), each only after checking the list",
		#requestsOf("POST", "/developer-products")
	)
)
-- One list at the start, then four looks after each failed try.
expect(
	#requestsOf("GET", "/developer-products/creator") == 13,
	string.format(
		"(the products are listed again after each failed try: %d lists)",
		#requestsOf("GET", "/developer-products/creator")
	)
)

---------------------------------------------------------------------------
print("Store items tool: a create whose answer is lost never makes a second item")
local function countNamed(list: { Stored }, name: string): number
	local count = 0
	for _, stored in list do
		if stored.name == name then
			count += 1
		end
	end
	return count
end
for _, answer in { "502", "unreadable" } do
	reset()
	freshConfig()
	-- Roblox creates VIP and the Vault, but the tool never hears so.
	api.CreatedButLost["POST passes"] = { Name = real.GamePasses.VIP.Name, Answer = answer }
	api.CreatedButLost["POST products"] = { Name = real.Products.CashLarge.Name, Answer = answer }
	local lost = run({ Key = KEY })
	local kept = loadConfig(configCopy)
	local vip = storedByName(api.Passes, real.GamePasses.VIP.Name)
	local vault = storedByName(api.Products, real.Products.CashLarge.Name)
	expect(
		lost.Code == 0,
		string.format("(%s answer) the tool still finishes (exit %d)\n%s", answer, lost.Code, lost.Out)
	)
	expect(
		#api.Passes == passCount
			and countNamed(api.Passes, real.GamePasses.VIP.Name) == 1
			and #requestsOf("POST", "/game-passes") == passCount,
		string.format(
			"(%s answer) a pass that was created although the answer was lost is not created twice (%d passes)",
			answer,
			#api.Passes
		)
	)
	expect(
		#api.Products == productCount
			and countNamed(api.Products, real.Products.CashLarge.Name) == 1
			and #requestsOf("POST", "/developer-products") == productCount,
		string.format("(%s answer) nor is a product (%d products)", answer, #api.Products)
	)
	expect(
		vip ~= nil and vault ~= nil and kept.GamePasses.VIP.Id == vip.id and kept.Products.CashLarge.Id == vault.id,
		string.format("(%s answer) the item found in Roblox's list is the one whose ID goes into Config", answer)
	)
end

-- A server error that created nothing: the tool looks, finds nothing, and
-- only then sends the create again.
reset()
freshConfig()
api.PageSize = 50
api.FailOnce["POST passes"] = true
api.FailOnce["POST products"] = true
local hiccup = run({ Key = KEY })
expect(
	hiccup.Code == 0
		and #api.Passes == passCount
		and #api.Products == productCount
		and #requestsOf("POST", "/game-passes") == passCount + 1
		and #requestsOf("GET", "/game-passes/creator") == 6,
	"a server error that created nothing is tried again, after looking for the item (four times) first"
)

-- Roblox's list is slow: a new item only shows up in it 2.5 seconds later
-- (for real, think 12 seconds against waits of 2, 5, 10 and 20). The answers
-- to creating VIP and the Vault are lost. The tool keeps looking long enough
-- to find them, and doesn't create them again.
reset()
freshConfig()
api.ListLag = 2.5
api.CreatedButLost["POST passes"] = { Name = real.GamePasses.VIP.Name, Answer = "502" }
api.CreatedButLost["POST products"] = { Name = real.Products.CashLarge.Name, Answer = "502" }
local lagging = run({ Key = KEY })
local lagged = loadConfig(configCopy)
local laggedVip = storedByName(api.Passes, real.GamePasses.VIP.Name)
expect(
	lagging.Code == 0,
	string.format("with a list that lags, the tool still finishes (exit %d)\n%s", lagging.Code, lagging.Out)
)
expect(
	countNamed(api.Passes, real.GamePasses.VIP.Name) == 1
		and countNamed(api.Products, real.Products.CashLarge.Name) == 1
		and #api.Passes == passCount
		and #api.Products == productCount
		and #requestsOf("POST", "/game-passes") == passCount,
	string.format(
		"an item whose answer was lost and that Roblox's list shows late is still not created twice (%d passes, %d products)",
		#api.Passes,
		#api.Products
	)
)
expect(laggedVip ~= nil and lagged.GamePasses.VIP.Id == laggedVip.id, "and its ID goes into Config")

---------------------------------------------------------------------------
print("Store items tool: an item that exists twice on Roblox is pointed out")
-- VIP and the Vault each exist twice before the tool runs (made by hand as
-- well, or left by an earlier accident).
reset()
freshConfig()
api.PageSize = 50
addExisting(api.Passes, 777, "VIP")
addExisting(api.Passes, 503, "VIP")
addExisting(api.Products, 801, real.Products.CashLarge.Name)
addExisting(api.Products, 802, real.Products.CashLarge.Name)
local twice = run({ Key = KEY })
local twiceConfig = loadConfig(configCopy)
expect(twice.Code ~= 0, "the tool ends with an error code when an item exists twice, so it can't be missed")
expect(
	twiceConfig.GamePasses.VIP.Id == 503 and twiceConfig.Products.CashLarge.Id == 801,
	"it uses the oldest copy (the one players most likely own)"
)
expect(
	string.find(
		twice.Out,
		'Roblox already has 2 game passes named "VIP" (IDs 503, 777). Using the oldest, 503',
		1,
		true
	) ~= nil,
	"and says so when it picks it"
)
expect(
	string.find(twice.Out, "SOME ITEMS EXIST MORE THAN ONCE", 1, true) ~= nil
		and string.find(twice.Out, '2 game passes are named "VIP": IDs 503, 777.', 1, true) ~= nil
		and string.find(twice.Out, "The game uses Id 503 (Config.GamePasses.VIP)", 1, true) ~= nil
		and string.find(twice.Out, "Take 777 off sale", 1, true) ~= nil
		and string.find(
			twice.Out,
			'2 developer products are named "' .. real.Products.CashLarge.Name .. '": IDs 801, 802.',
			1,
			true
		) ~= nil
		and string.find(twice.Out, "Take 802 off sale", 1, true) ~= nil,
	"the warning at the end names each item, every copy's ID, the one in Config and the one to take off sale"
)
local untouched = #api.Passes == passCount + 1 and #api.Products == productCount + 1
for _, request in api.Requests do
	untouched = untouched and (request.Method == "GET" or request.Method == "POST")
end
expect(
	untouched
		and #requestsOf("POST", "/game-passes") == passCount - 1
		and #requestsOf("POST", "/developer-products") == productCount - 1,
	"the copies themselves are left alone, and the other items are still created"
)
-- The check runs on every real run, also when every ID is already in Config.
local twiceAgain = run({ Key = KEY })
expect(
	twiceAgain.Code ~= 0 and string.find(twiceAgain.Out, "Take 777 off sale", 1, true) ~= nil,
	"a later run with every ID in Config still warns about the copies"
)
-- Once the extra copies are gone (deleted on the dashboard), all is well.
for _, list in { api.Passes, api.Products } do
	for i = #list, 1, -1 do
		if list[i].id == 777 or list[i].id == 802 then
			table.remove(list, i)
		end
	end
end
local cleaned = run({ Key = KEY })
expect(
	cleaned.Code == 0 and not string.find(cleaned.Out, "MORE THAN ONCE", 1, true),
	"once the extra copies are gone the tool is content"
)
-- A dry run points out the copies too, but its exit code stays 0.
freshConfig()
addExisting(api.Passes, 777, "VIP")
local twiceDry = run({ Key = KEY, DryRun = true })
expect(
	twiceDry.Code == 0 and string.find(twiceDry.Out, "Using the oldest, 503", 1, true) ~= nil,
	"a dry run says which copy it would use"
)

reset()
freshConfig()
api.TooManyOnce["POST passes"] = true
api.TooManyOnce["GET products"] = true
local throttled = run({ Key = KEY })
expect(
	throttled.Code == 0
		and #requestsOf("POST", "/game-passes") == passCount + 1
		and #api.Passes == passCount
		and #api.Products == productCount,
	"a 'too many requests' answer is waited out and tried again"
)

server:stop()
fs.removeDir(temp)
print(string.format("%d checks, %d failed", checks, failed))
process.exit(if failed == 0 then 0 else 1)
