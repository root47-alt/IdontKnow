--[[
	Loads the game's ModuleScripts outside Roblox. `script` and `require`
	behave like Roblox's for modules that only use `script.Parent.X`.
]]

local fs = require("@lune/fs")
local luau = require("@lune/luau")

local Harness = {}

local cache: { [string]: any } = {}

local function moduleNode(path: string, name: string, parent: any): any
	return { Name = name, Parent = parent, __path = path, __module = true }
end

-- Lune's file APIs yield, and yielding inside a metamethod is not allowed, so
-- each folder's children are read up front instead of looked up lazily.
local function folderNode(path: string, name: string, parent: any): any
	local node: any = { Name = name, Parent = parent, __path = path }
	node.WaitForChild = function(self, child)
		return rawget(self, child)
	end
	node.FindFirstChild = node.WaitForChild
	for _, entry in fs.readDir(path) do
		local full = path .. "/" .. entry
		if fs.isDir(full) then
			node[entry] = folderNode(full, entry, node)
		else
			local moduleName = string.match(entry, "^(.-)%.luau$")
			if moduleName and not string.find(moduleName, "%.") then
				node[moduleName] = moduleNode(full, moduleName, node)
			end
		end
	end
	return node
end

local function requireNode(node: any): any
	assert(type(node) == "table" and node.__module, "require() expects a module node")
	local cached = cache[node.__path]
	if cached ~= nil then
		return cached
	end
	local source = fs.readFile(node.__path)
	local fn = luau.load(source, {
		debugName = node.__path,
		environment = {
			script = node,
			require = requireNode,
		},
	})
	local result = fn()
	cache[node.__path] = result
	return result
end

-- Returns the module at src/shared/<name>.luau
function Harness.Shared(name: string): any
	local shared = folderNode("src/shared", "Shared", nil)
	return requireNode(shared[name])
end

-- Returns the module at src/server/<name>.luau (for modules that need nothing
-- from the engine, like the code list).
function Harness.Server(name: string): any
	local server = folderNode("src/server", "Server", nil)
	return requireNode(server[name])
end

return Harness
