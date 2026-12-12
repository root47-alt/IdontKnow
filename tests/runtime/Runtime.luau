--[[
	Runtime
	=======
	A small stand-in for the Roblox engine, used for headless playtests. It
	loads the real place file with Lune and runs the game's own server and
	client scripts on a virtual clock. Emulated: the task library, signals,
	change events, players and characters, remotes (with Roblox's rules for
	what can cross the network), DataStores (with Roblox's rules for what can be
	saved), MarketplaceService, TweenService and a few other services.

	Not emulated: physics (touches are fired directly), rendering and GUI
	layout, and replication (server and client share one DataModel).

	Change events (attribute/property/child changes) fire on the next frame,
	like Roblox's deferred events, because Lune cannot intercept writes.
]]

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local serde = require("@lune/serde")

local RInstance = roblox.Instance
local Enum = roblox.Enum
local CFrame = roblox.CFrame
local Vector2 = roblox.Vector2
local Vector3 = roblox.Vector3

local Runtime = {}

Runtime.Errors = {} :: { string }
Runtime.Warnings = {} :: { string }
Runtime.Output = {} :: { string }
Runtime.Echo = false -- print script output as it happens
-- Roblox runs an event's handlers in no set order (often newest first). Set
-- this to fire them newest first instead of in the order they were connected,
-- or RotateHandlers to fire the first-connected one last.
Runtime.ReverseHandlers = false
Runtime.RotateHandlers = false
-- With deferred events (Workspace.SignalBehavior = Deferred, which Default
-- is to become), PlayerRemoving handlers run once the player is already out
-- of Players. Set this to take players out before PlayerRemoving fires.
Runtime.DeferredLeave = false
Runtime.FrameTime = 1 / 30
Runtime.Latency = 0.05 -- seconds a remote takes to arrive
Runtime.IsStudio = false
Runtime.Epoch = 1_765_000_000 -- os.time() at virtual time 0
Runtime.ViewportSize = Vector2.new(1280, 720)

-- Records of things scripts asked the engine to do.
Runtime.Kicks = {} :: { { Player: any, Message: string } }
Runtime.Prompts = {} :: { { Kind: string, Player: any, Id: number } }
Runtime.SoundsPlayed = {} :: { string }
Runtime.RemoteLog = {} :: { { Remote: string, Direction: string, Args: { any } } }

-- Fake platform data.
Runtime.OwnedPasses = {} :: { [number]: { [number]: boolean } }
-- Roblox web trouble: UserOwnsGamePassAsync fails until this virtual time.
-- Roblox batches checks made at the same time, so an outage fails all of them.
Runtime.PassOutageUntil = 0
-- Errors for single passes (pass id -> message), as for a wrong Id in Config.
Runtime.PassErrors = {} :: { [number]: string }
Runtime.PassCalls = {} :: { { Time: number, UserId: number, PassId: number } } -- every UserOwnsGamePassAsync call
-- passId -> virtual time: checks of that pass started before then only answer then.
Runtime.PassHangUntil = {} :: { [number]: number }
Runtime.Badges = {} :: { [number]: { [number]: boolean } } -- userId -> badgeId -> owned
Runtime.BadgeErrors = {} :: { [number]: string } -- badgeId -> error from BadgeService
Runtime.BadgeAwards = 0 -- successful AwardBadgeAsync calls
Runtime.BadgesNotAwarded = {} :: { [number]: boolean } -- badgeId -> AwardBadgeAsync returns false (as for a disabled badge)
Runtime.BadgeCalls = {} :: { { Method: string, UserId: number, BadgeId: number } }
Runtime.Friends = {} :: { [number]: { [number]: boolean } }
Runtime.IsFriendsWithBroken = false -- mimic the reported live bug: always answers false
Runtime.Groups = {} :: { [number]: { [number]: number } } -- userId -> groupId -> rank
Runtime.GroupCheckSeconds = 0.05 -- how long Roblox takes to answer about a player's groups
Runtime.ProductInfo = {} :: { [number]: { [string]: any } }
Runtime.FriendListCalls = {} :: { number } -- the user id of every GetFriendsAsync call
-- GroupService:GetGroupsAsync: an error it throws instead of answering, and
-- the virtual time of every call.
Runtime.GroupsError = nil :: string?
-- What GroupService:PromptJoinAsync answers (an Enum.GroupMembershipStatus
-- name): "None" is a prompt closed without joining.
Runtime.PromptJoinStatus = "Joined"
-- An error Player:IsInGroupAsync throws instead of answering.
Runtime.InGroupError = nil :: string?
Runtime.GroupsCalls = {} :: { number }
-- What Player:GetJoinData() answers for a user id, e.g. { ReferredByPlayerId = 123 }
-- for a player who joined from that player's invite or share link.
Runtime.JoinData = {} :: { [number]: { [string]: any } }
-- UserService:GetUserInfosByUserIdsAsync: display names by user id (others
-- are "Display<id>"), an error it throws instead, and every call's ids.
Runtime.DisplayNames = {} :: { [number]: string }
Runtime.UserInfoError = nil :: string?
Runtime.UserInfoCalls = {} :: { { number } }

local game: any = nil
local now = 0
local frameCount = 0

function Runtime.Now(): number
	return now
end

function Runtime.Game(): any
	return game
end

local function record(list: { string }, message: string, label: string)
	table.insert(list, message)
	if Runtime.Echo then
		print("[" .. label .. "] " .. message)
	end
end

local function reportError(message: string)
	record(Runtime.Errors, message, "ERROR")
end

---------------------------------------------------------------------------
-- Contexts (server, or one client per player) and the scheduler
---------------------------------------------------------------------------

type Context = {
	Name: string,
	Kind: string, -- "server" | "client"
	Player: any,
	Modules: { [any]: any },
	Shared: { [any]: any },
	Dead: boolean,
}

local function newContext(name: string, kind: string, player: any): Context
	return { Name = name, Kind = kind, Player = player, Modules = {}, Shared = {}, Dead = false }
end

local serverContext = newContext("Server", "server", nil)
Runtime.Server = serverContext
Runtime.Clients = {} :: { [any]: Context }
Runtime.Current = nil :: Context?

local threadContext: { [thread]: Context } = setmetatable({}, { __mode = "k" }) :: any
local cancelled: { [thread]: boolean } = setmetatable({}, { __mode = "k" }) :: any

type Entry = { At: number, Seq: number, Thread: thread, Args: { n: number, [number]: any } }
local queue: { Entry } = {}
local seq = 0

local function resume(thread: thread, ...)
	if coroutine.status(thread) ~= "suspended" or cancelled[thread] then
		return
	end
	local ctx = threadContext[thread]
	if ctx and ctx.Dead then
		return
	end
	local previous = Runtime.Current
	Runtime.Current = ctx
	local ok, err = coroutine.resume(thread, ...)
	Runtime.Current = previous
	if not ok then
		local where = if ctx then ctx.Name else "?"
		reportError(string.format("[%s] %s", where, debug.traceback(thread, tostring(err))))
	end
end

local function newThread(fn: (...any) -> ...any, ctx: Context?): thread
	local thread = coroutine.create(fn)
	threadContext[thread] = ctx or Runtime.Current or serverContext
	return thread
end

local function schedule(thread: thread, at: number, ...)
	seq += 1
	table.insert(queue, { At = at, Seq = seq, Thread = thread, Args = table.pack(...) })
end

local function asThread(f: any): thread
	if type(f) == "thread" then
		if threadContext[f] == nil then
			threadContext[f] = Runtime.Current or serverContext
		end
		return f
	end
	assert(type(f) == "function", "task expects a function or thread")
	return newThread(f)
end

local taskLib = {}

function taskLib.spawn(f: any, ...): thread
	local thread = asThread(f)
	resume(thread, ...)
	return thread
end

function taskLib.defer(f: any, ...): thread
	local thread = asThread(f)
	schedule(thread, now, ...)
	return thread
end

function taskLib.delay(seconds: number?, f: any, ...): thread
	local thread = asThread(f)
	schedule(thread, now + math.max(0, seconds or 0), ...)
	return thread
end

function taskLib.wait(seconds: number?): number
	local thread, isMain = coroutine.running()
	if isMain then
		error("task.wait cannot be called from the test driver's main thread", 2)
	end
	local start = now
	schedule(thread, now + math.max(seconds or 0, Runtime.FrameTime))
	coroutine.yield()
	return now - start
end

function taskLib.cancel(thread: thread)
	cancelled[thread] = true
	pcall(coroutine.close, thread)
end

function taskLib.synchronize() end
function taskLib.desynchronize() end

Runtime.task = taskLib

local function yieldUntil(condition: () -> boolean, timeout: number?): boolean
	local start = now
	while not condition() do
		if timeout and now - start >= timeout then
			return false
		end
		taskLib.wait(Runtime.FrameTime)
	end
	return true
end

---------------------------------------------------------------------------
-- Signals
---------------------------------------------------------------------------

local Signal = {}
Signal.__index = Signal

type Connection = { Connected: boolean, Fn: (...any) -> (), Ctx: Context?, Signal: any, Once: boolean }

function Signal.new(name: string): any
	return setmetatable({ Name = name, Connections = {}, Waiting = {}, ClientOnly = false, Queue = nil }, Signal)
end

-- Like Roblox, a remote event sent to a client that is not listening yet is
-- queued and delivered once the client connects to OnClientEvent.
local QUEUE_LIMIT = 256

local function hasClientListener(signal: any, player: any): boolean
	for _, conn in signal.Connections do
		local ctx = conn.Ctx
		if conn.Connected and ctx and ctx.Kind == "client" and ctx.Player == player and not ctx.Dead then
			return true
		end
	end
	for _, thread in signal.Waiting do
		local ctx = threadContext[thread]
		if ctx and ctx.Kind == "client" and ctx.Player == player then
			return true
		end
	end
	return false
end

local function queueForClient(signal: any, player: any, args: { n: number, [number]: any })
	signal.Queue = signal.Queue or {}
	local list = signal.Queue[player]
	if not list then
		list = {}
		signal.Queue[player] = list
	end
	if #list < QUEUE_LIMIT then
		table.insert(list, args)
	end
end

local function disconnect(self: Connection)
	if not self.Connected then
		return
	end
	self.Connected = false
	local list = self.Signal.Connections
	local index = table.find(list, self)
	if index then
		table.remove(list, index)
	end
end

function Signal:Connect(fn: any): Connection
	if type(fn) ~= "function" then
		error("Attempt to connect failed: Passed value is not a function", 2)
	end
	local ctx = Runtime.Current
	if self.ClientOnly and (ctx == nil or ctx.Kind ~= "client") then
		error(self.Name .. " event can only be used from local scripts", 2)
	end
	local conn = {
		Connected = true,
		Fn = fn,
		Ctx = ctx,
		Signal = self,
		Once = false,
		Disconnect = disconnect,
	}
	table.insert(self.Connections, conn)
	local queue = self.Queue
	if queue and ctx and ctx.Kind == "client" and queue[ctx.Player] then
		local pending = queue[ctx.Player]
		queue[ctx.Player] = nil
		taskLib.defer(function()
			for _, args in pending do
				self:FireFiltered(function(c)
					return c ~= nil and c.Kind == "client" and c.Player == ctx.Player
				end, table.unpack(args, 1, args.n))
			end
		end)
	end
	return conn :: any
end

function Signal:Once(fn: any): Connection
	local conn = self:Connect(fn)
	conn.Once = true
	return conn
end

function Signal:ConnectParallel(fn: any): Connection
	return self:Connect(fn)
end

function Signal:Wait(): ...any
	local thread, isMain = coroutine.running()
	if isMain then
		error("Wait cannot be called from the test driver's main thread", 2)
	end
	table.insert(self.Waiting, thread)
	return coroutine.yield()
end

-- filter(ctx) decides which connections receive this firing (nil = all).
function Signal:FireFiltered(filter: ((Context?) -> boolean)?, ...)
	local connections = table.clone(self.Connections)
	if Runtime.ReverseHandlers then
		for i = 1, #connections // 2 do
			local j = #connections - i + 1
			connections[i], connections[j] = connections[j], connections[i]
		end
	end
	if Runtime.RotateHandlers and #connections > 1 then
		table.insert(connections, table.remove(connections, 1))
	end
	for _, conn in connections do
		if conn.Connected and (filter == nil or filter(conn.Ctx)) and not (conn.Ctx and conn.Ctx.Dead) then
			if conn.Once then
				disconnect(conn)
			end
			resume(newThread(conn.Fn, conn.Ctx), ...)
		end
	end
	local waiting = self.Waiting
	self.Waiting = {}
	for _, thread in waiting do
		local ctx = threadContext[thread]
		if filter == nil or filter(ctx) then
			resume(thread, ...)
		else
			table.insert(self.Waiting, thread)
		end
	end
end

function Signal:Fire(...)
	self:FireFiltered(nil, ...)
end

Runtime.Signal = Signal

---------------------------------------------------------------------------
-- Instance events, emulated by polling watched instances every frame
---------------------------------------------------------------------------

-- Strong keys on purpose: Lune hands out one userdata per instance only while
-- it is referenced, so a weak table could lose an instance's signals.
local events: { [any]: { [string]: any } } = {}

local function getEvent(inst: any, key: string, onCreate: ((any, any) -> ())?): any
	local map = events[inst]
	if not map then
		map = {}
		events[inst] = map
	end
	local signal = map[key]
	if not signal then
		signal = Signal.new(key)
		map[key] = signal
		if onCreate then
			onCreate(inst, signal)
		end
	end
	return signal
end

local function peekEvent(inst: any, key: string): any
	local map = events[inst]
	return map and map[key]
end

Runtime.GetEvent = getEvent

type Watcher = { Inst: any, Key: string?, Last: any, Signal: any, Kind: string, Extra: any, Ctx: Context? }
local watchers: { Watcher } = {}

local function safeGet(inst: any, key: string): (boolean, any)
	return pcall(function()
		return inst[key]
	end)
end

-- The instance's children (or descendants) as a set; nil once it is destroyed.
local function childSet(inst: any, deep: boolean): { [any]: boolean }?
	local set = {}
	local ok, list = pcall(function()
		return if deep then inst:GetDescendants() else inst:GetChildren()
	end)
	if not ok then
		return nil
	end
	for _, c in list do
		set[c] = true
	end
	return set
end

local function shallowEqual(a: { [string]: any }, b: { [string]: any }): boolean
	for k, v in a do
		if b[k] ~= v then
			return false
		end
	end
	for k in b do
		if a[k] == nil then
			return false
		end
	end
	return true
end

-- The context of someone still listening to this signal (the server's for
-- the test driver), or nil if nobody is.
local function listenerOf(signal: any): Context?
	if not signal then
		return nil
	end
	for _, conn in signal.Connections do
		if conn.Connected and not (conn.Ctx and conn.Ctx.Dead) then
			return conn.Ctx or serverContext
		end
	end
	for _, thread in signal.Waiting do
		local ctx = threadContext[thread]
		if not (ctx and ctx.Dead) then
			return ctx or serverContext
		end
	end
	return nil
end

-- An instance's event is one signal for every context (the simulated clients
-- share one DataModel), watched once. When the client that started the watch
-- leaves, a context still listening takes it over: a later client's handler
-- for the shared camera's ViewportSize, say.
local function newOwner(w: Watcher): Context?
	if w.Kind == "children" or w.Kind == "descendants" then
		return listenerOf(w.Extra.Added) or listenerOf(w.Extra.Removed)
	elseif w.Kind == "ancestry" then
		return listenerOf(peekEvent(w.Inst, "Destroying")) or listenerOf(peekEvent(w.Inst, "AncestryChanged"))
	end
	return listenerOf(w.Signal)
end

-- Forgets the signals of a watch that ended because nobody listens any more,
-- so a context that asks for one later gets a new one, watched again.
local function forgetSignals(w: Watcher)
	local map = events[w.Inst]
	if not map then
		return
	end
	local signals: { [any]: boolean } = {}
	if w.Signal then
		signals[w.Signal] = true
	end
	if type(w.Extra) == "table" then
		for _, signal in w.Extra do
			signals[signal] = true
		end
	end
	if w.Kind == "ancestry" then
		for _, key in { "Destroying", "AncestryChanged" } do
			if map[key] then
				signals[map[key]] = true
			end
		end
	end
	for key, signal in map do
		if signals[signal] then
			map[key] = nil
		end
	end
end

-- The size on screen of a GUI object in a ScreenGui, and how much it is
-- scaled: from its Size, its parent's size and padding, a grid's cell size,
-- and the UIScales on the way. Nil when it is not in a ScreenGui. (Enough for
-- this game's interface; no list layouts, aspect ratios or size constraints.)
local function guiSize(inst: any): (number?, number?, number?)
	if inst == nil then
		return nil
	end
	if inst:IsA("ScreenGui") then
		return inst.AbsoluteSize.X, inst.AbsoluteSize.Y, 1
	end
	if not inst:IsA("GuiObject") then
		return nil
	end
	local parent = inst.Parent
	local pw, ph, k = guiSize(parent)
	if not (pw and ph and k) then
		return nil
	end
	local pad = parent:FindFirstChildOfClass("UIPadding")
	if pad then
		pw -= (pad.PaddingLeft.Offset + pad.PaddingRight.Offset) * k
		ph -= (pad.PaddingTop.Offset + pad.PaddingBottom.Offset) * k
	end
	local grid = parent:FindFirstChildOfClass("UIGridLayout")
	local size = if grid then grid.CellSize else inst.Size
	local scale = inst:FindFirstChildOfClass("UIScale")
	local s = if scale then scale.Scale else 1
	return (size.X.Scale * pw + size.X.Offset * k) * s, (size.Y.Scale * ph + size.Y.Offset * k) * s, k * s
end
Runtime.GuiSize = guiSize

-- Gives a watched GUI object the AbsoluteSize Roblox would (objects nobody
-- watches keep a placeholder size).
local function layOut(inst: any)
	pcall(function()
		if inst:IsA("GuiObject") then
			local w, h = guiSize(inst)
			if w and h then
				local size = Vector2.new(math.max(0, math.floor(w + 0.5)), math.max(0, math.floor(h + 0.5)))
				if inst.AbsoluteSize ~= size then
					inst.AbsoluteSize = size
				end
			end
		end
	end)
end

local function pollWatchers()
	local i = 1
	while i <= #watchers do
		local w = watchers[i]
		local alive, parent = safeGet(w.Inst, "Parent")
		if w.Ctx ~= nil and w.Ctx.Dead then
			w.Ctx = newOwner(w) or w.Ctx
		end
		local remove = w.Ctx ~= nil and w.Ctx.Dead
		if remove then
			-- the client that was watching has left, and nobody else listens
			forgetSignals(w)
		elseif w.Kind == "attribute" then
			-- (A destroyed instance can still have a Parent to read.)
			local ok, value = pcall(w.Inst.GetAttribute, w.Inst, w.Key)
			if alive and ok then
				if value ~= w.Last then
					w.Last = value
					w.Signal:Fire()
				end
			else
				remove = true
			end
		elseif w.Kind == "anyAttribute" then
			if alive then
				local attrs = w.Inst:GetAttributes()
				if not shallowEqual(attrs, w.Last) then
					local old = w.Last
					w.Last = attrs
					for k, v in attrs do
						if old[k] ~= v then
							w.Signal:Fire(k)
						end
					end
					for k in old do
						if attrs[k] == nil then
							w.Signal:Fire(k)
						end
					end
				end
			else
				remove = true
			end
		elseif w.Kind == "property" then
			if alive then
				if w.Key == "AbsoluteSize" then
					layOut(w.Inst)
				end
				local ok, value = safeGet(w.Inst, w.Key :: string)
				if ok and value ~= w.Last then
					w.Last = value
					w.Signal:Fire(if w.Extra == "changedValue" then value else nil)
				end
			else
				remove = true
			end
		elseif w.Kind == "children" or w.Kind == "descendants" then
			local current = if alive then childSet(w.Inst, w.Kind == "descendants") else nil
			if not current then
				-- Gone, or destroyed (a destroyed instance still has a Parent to
				-- read, but its children can't be listed): they all left with it.
				local removed = w.Extra.Removed
				for c in w.Last do
					if removed then
						removed:Fire(c)
					end
				end
				remove = true
			elseif not (listenerOf(w.Extra.Added) or listenerOf(w.Extra.Removed)) then
				-- Every connection was disconnected: stop listing the children
				-- each frame. Whoever asks for the event again gets a new watch.
				forgetSignals(w)
				remove = true
			else
				local added = w.Extra.Added
				local removed = w.Extra.Removed
				for c in current do
					if not w.Last[c] and added then
						added:Fire(c)
					end
				end
				for c in w.Last do
					if not current[c] and removed then
						removed:Fire(c)
					end
				end
				w.Last = current
			end
		elseif w.Kind == "ancestry" then
			if not alive then
				local destroying = peekEvent(w.Inst, "Destroying")
				if destroying then
					destroying:Fire()
				end
				remove = true
			elseif parent ~= w.Last then
				w.Last = parent
				local changed = peekEvent(w.Inst, "AncestryChanged")
				if changed then
					changed:Fire(w.Inst, parent)
				end
			end
		end
		if remove then
			table.remove(watchers, i)
		else
			i += 1
		end
	end
end

-- How many instances are being polled for the given kind of change
-- ("children", "descendants", "attribute", ...), so tests can check that
-- nothing keeps watching after it disconnects.
function Runtime.WatcherCount(kind: string): number
	local count = 0
	for _, w in watchers do
		if w.Kind == kind then
			count += 1
		end
	end
	return count
end

local function watch(kind: string, inst: any, key: string?, signal: any, extra: any)
	local last
	if kind == "attribute" then
		last = inst:GetAttribute(key)
	elseif kind == "anyAttribute" then
		last = inst:GetAttributes()
	elseif kind == "property" then
		if key == "AbsoluteSize" then
			layOut(inst)
		end
		local ok, value = safeGet(inst, key :: string)
		last = if ok then value else nil
	elseif kind == "children" or kind == "descendants" then
		last = childSet(inst, kind == "descendants") or {}
	elseif kind == "ancestry" then
		local _, parent = safeGet(inst, "Parent")
		last = parent
	end
	table.insert(
		watchers,
		{ Inst = inst, Key = key, Last = last, Signal = signal, Kind = kind, Extra = extra, Ctx = Runtime.Current }
	)
end

local function defineEvent(className: string, name: string, onCreate: ((any, any) -> ())?)
	roblox.implementProperty(className, name, function(inst)
		return getEvent(inst, name, onCreate)
	end, function()
		error(name .. " is an event and cannot be assigned to", 2)
	end)
end

local function childEvents(kind: string)
	return function(inst: any, _signal: any)
		local key = if kind == "children" then "Child" else "Descendant"
		local extra = {
			Added = getEvent(inst, key .. "Added"),
			Removed = getEvent(inst, if kind == "children" then "ChildRemoved" else "DescendantRemoving"),
		}
		-- Only one watcher per instance and kind.
		for _, w in watchers do
			if w.Inst == inst and w.Kind == kind then
				return
			end
		end
		watch(kind, inst, nil, nil, extra)
	end
end

defineEvent("Instance", "ChildAdded", childEvents("children"))
defineEvent("Instance", "ChildRemoved", childEvents("children"))
defineEvent("Instance", "DescendantAdded", childEvents("descendants"))
defineEvent("Instance", "DescendantRemoving", childEvents("descendants"))
defineEvent("Instance", "AttributeChanged", function(inst, signal)
	watch("anyAttribute", inst, nil, signal)
end)
local function ancestryWatch(inst: any, _signal: any)
	for _, w in watchers do
		if w.Inst == inst and w.Kind == "ancestry" then
			return
		end
	end
	watch("ancestry", inst, nil, nil)
end
defineEvent("Instance", "AncestryChanged", ancestryWatch)
defineEvent("Instance", "Destroying", ancestryWatch)
defineEvent("Instance", "Changed", function(inst, signal)
	-- Only value objects are watched (Changed passes the new Value).
	if inst:IsA("ValueBase") then
		watch("property", inst, "Value", signal, "changedValue")
	end
end)

roblox.implementMethod("Instance", "GetAttributeChangedSignal", function(inst, name)
	if type(name) ~= "string" then
		error("GetAttributeChangedSignal expects a string", 2)
	end
	return getEvent(inst, "Attribute:" .. name, function(_, signal)
		watch("attribute", inst, name, signal)
	end)
end)

roblox.implementMethod("Instance", "GetPropertyChangedSignal", function(inst, prop)
	local ok, err = safeGet(inst, prop)
	if not ok and string.find(tostring(err), "not a valid member", 1, true) then
		error(tostring(prop) .. " is not a valid property name.", 2)
	end
	return getEvent(inst, "Property:" .. prop, function(_, signal)
		watch("property", inst, prop, signal)
	end)
end)

roblox.implementMethod("Instance", "WaitForChild", function(inst, name, timeout)
	if type(name) ~= "string" then
		error("WaitForChild: name must be a string", 2)
	end
	local found = inst:FindFirstChild(name)
	if found then
		return found
	end
	local _, isMain = coroutine.running()
	if isMain then
		error("WaitForChild(" .. name .. ") would yield on the test driver's main thread", 2)
	end
	local start = now
	local warned = false
	while true do
		taskLib.wait(Runtime.FrameTime)
		local ok, child = pcall(function()
			return inst:FindFirstChild(name)
		end)
		if ok and child then
			return child
		end
		if timeout and now - start >= timeout then
			return nil
		end
		if not timeout and not warned and now - start >= 5 then
			warned = true
			local okName, full = pcall(function()
				return inst:GetFullName()
			end)
			record(
				Runtime.Warnings,
				string.format(
					"Infinite yield possible on '%s:WaitForChild(\"%s\")'",
					if okName then full else "?",
					name
				),
				"WARN"
			)
		end
	end
end)

roblox.implementMethod("Instance", "FindFirstDescendant", function(inst, name)
	for _, d in inst:GetDescendants() do
		if d.Name == name then
			return d
		end
	end
	return nil
end)

---------------------------------------------------------------------------
-- Geometry helpers (Lune stores properties but does not derive them)
---------------------------------------------------------------------------

local fresh: { any } = {}

local function syncPart(part: any)
	pcall(function()
		part.Position = part.CFrame.Position
	end)
	for _, child in part:GetChildren() do
		if child:IsA("Attachment") then
			pcall(function()
				local world = part.CFrame * child.CFrame
				child.WorldCFrame = world
				child.WorldPosition = world.Position
			end)
		end
	end
end

local function syncTree(root: any)
	local ok, list = pcall(function()
		return root:GetDescendants()
	end)
	if not ok then
		return
	end
	if root:IsA("BasePart") and not root:IsA("Terrain") then
		syncPart(root)
	end
	for _, d in list do
		if d:IsA("BasePart") and not d:IsA("Terrain") then
			syncPart(d)
		end
	end
end

local function syncFresh()
	if #fresh == 0 then
		return
	end
	local list = fresh
	fresh = {}
	for _, inst in list do
		syncTree(inst)
		local okParent, parent = safeGet(inst, "Parent")
		if okParent and inst:IsA("Attachment") and parent and parent:IsA("BasePart") and not parent:IsA("Terrain") then
			syncPart(parent)
		end
	end
end

local function boundingBox(model: any): (any, any)
	local minV, maxV
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			local p = d.CFrame.Position
			local half = d.Size / 2
			local lo, hi = p - half, p + half
			minV = if minV then minV:Min(lo) else lo
			maxV = if maxV then maxV:Max(hi) else hi
		end
	end
	if not minV then
		return CFrame.new(), Vector3.zero
	end
	return CFrame.new((minV + maxV) / 2), maxV - minV
end

local function modelPivot(model: any): any
	local primary = model.PrimaryPart
	if primary then
		return primary.CFrame
	end
	local ok, pivot = safeGet(model, "WorldPivot")
	if ok and pivot then
		return pivot
	end
	return (boundingBox(model))
end

roblox.implementMethod("Model", "GetPivot", function(model)
	return modelPivot(model)
end)

roblox.implementMethod("Model", "PivotTo", function(model, target)
	if typeof(target) ~= "CFrame" then
		error("PivotTo expects a CFrame, got " .. typeof(target), 2)
	end
	local delta = target * modelPivot(model):Inverse()
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			d.CFrame = delta * d.CFrame
		end
	end
	if not model.PrimaryPart then
		model.WorldPivot = target
	end
	syncTree(model)
end)

roblox.implementMethod("Model", "GetBoundingBox", function(model)
	return boundingBox(model)
end)

roblox.implementMethod("Model", "GetExtentsSize", function(model)
	local _, size = boundingBox(model)
	return size
end)

roblox.implementMethod("BasePart", "GetPivot", function(part)
	return part.CFrame
end)

roblox.implementMethod("BasePart", "PivotTo", function(part, target)
	if typeof(target) ~= "CFrame" then
		error("PivotTo expects a CFrame, got " .. typeof(target), 2)
	end
	part.CFrame = target
	syncPart(part)
end)

roblox.implementMethod("BasePart", "GetTouchingParts", function()
	return {}
end)
roblox.implementMethod("BasePart", "GetMass", function()
	return 1
end)
roblox.implementMethod("BasePart", "ApplyImpulse", function() end)
roblox.implementMethod("BasePart", "SetNetworkOwner", function() end)
defineEvent("BasePart", "Touched")
defineEvent("BasePart", "TouchEnded")

roblox.implementMethod("Workspace", "BulkMoveTo", function(_ws, parts, cframes, _mode)
	if type(parts) ~= "table" or type(cframes) ~= "table" or #parts ~= #cframes then
		error("BulkMoveTo expects two arrays of the same length", 2)
	end
	for i, part in parts do
		if typeof(part) ~= "Instance" or not part:IsA("BasePart") or typeof(cframes[i]) ~= "CFrame" then
			error("BulkMoveTo: bad entry " .. i, 2)
		end
		part.CFrame = cframes[i]
		pcall(function()
			part.Position = cframes[i].Position
		end)
	end
end)

roblox.implementMethod("Workspace", "GetServerTimeNow", function()
	return Runtime.Epoch + now
end)
roblox.implementMethod("Workspace", "Raycast", function()
	return nil
end)
roblox.implementMethod("Workspace", "GetPartBoundsInBox", function()
	return {}
end)
roblox.implementMethod("Workspace", "GetPartBoundsInRadius", function()
	return {}
end)

---------------------------------------------------------------------------
-- Instance.new wrapper: gives engine-computed properties a value
---------------------------------------------------------------------------

local function setIf(inst: any, prop: string, value: any)
	pcall(function()
		inst[prop] = value
	end)
end

-- Roblox sizes a ScreenGui to the screen below its top bar and, on a phone
-- with a notch or rounded corners, inside the safe area. Runtime.SafeInsets
-- (pixels cut off the left, right and bottom) makes the simulated screen such
-- a phone. The camera's ViewportSize stays the whole screen, as in Roblox.
Runtime.SafeInsets = { Left = 0, Right = 0, Bottom = 0 }
-- What a ScreenGui reports while the viewport is still 1x1 (nil: 0x0).
Runtime.PlaceholderGuiSize = nil :: any
local TOP_BAR = 58
local screenGuis: { any } = {}

local function screenGuiSize(): any
	local size = Runtime.ViewportSize
	if game then
		local okCamera, camera = pcall(function()
			return game:GetService("Workspace").CurrentCamera
		end)
		if okCamera and camera then
			size = camera.ViewportSize
		end
	end
	-- Until Roblox knows the screen's size (viewport 1x1), a ScreenGui reports
	-- a placeholder size: 800x600, say (seen in Studio).
	if Runtime.PlaceholderGuiSize and size.X <= 1 and size.Y <= 1 then
		return Runtime.PlaceholderGuiSize
	end
	local insets = Runtime.SafeInsets
	return Vector2.new(math.max(0, size.X - insets.Left - insets.Right), math.max(0, size.Y - TOP_BAR - insets.Bottom))
end

-- Keeps every ScreenGui's AbsoluteSize right when the screen changes.
local function syncScreenGuis()
	local size = screenGuiSize()
	local i = 1
	while i <= #screenGuis do
		local screen = screenGuis[i]
		local alive = pcall(function()
			if screen.AbsoluteSize ~= size then
				screen.AbsoluteSize = size
			end
		end)
		if alive then
			i += 1
		else
			table.remove(screenGuis, i)
		end
	end
end

local function prime(inst: any)
	if inst:IsA("ScreenGui") then
		setIf(inst, "AbsoluteSize", screenGuiSize())
		table.insert(screenGuis, inst)
	end
	if inst:IsA("BasePart") then
		setIf(inst, "Position", inst.CFrame.Position)
	end
	if inst:IsA("GuiObject") then
		setIf(inst, "AbsoluteSize", Vector2.new(100, 40))
		setIf(inst, "AbsolutePosition", Vector2.zero)
		setIf(inst, "AbsoluteRotation", 0)
	end
	if inst:IsA("TextLabel") or inst:IsA("TextButton") or inst:IsA("TextBox") then
		setIf(inst, "TextBounds", Vector2.new(60, 20))
		setIf(inst, "TextFits", true)
	end
	if inst:IsA("UIGridStyleLayout") then
		setIf(inst, "AbsoluteContentSize", Vector2.new(200, 200))
	end
	if inst:IsA("ScrollingFrame") then
		setIf(inst, "AbsoluteCanvasSize", Vector2.new(200, 400))
		setIf(inst, "AbsoluteWindowSize", Vector2.new(200, 200))
	end
	if inst:IsA("Sound") then
		setIf(inst, "IsPlaying", false)
		setIf(inst, "IsLoaded", true)
		setIf(inst, "IsPaused", true)
		setIf(inst, "TimeLength", 1)
		setIf(inst, "PlaybackLoudness", 0)
	end
	if inst:IsA("Attachment") then
		setIf(inst, "WorldPosition", Vector3.zero)
		setIf(inst, "WorldCFrame", CFrame.new())
	end
	if inst:IsA("Humanoid") then
		setIf(inst, "Health", 100)
		setIf(inst, "MaxHealth", 100)
	end
end

local InstanceLib = {}

function InstanceLib.new(className: string, parent: any?): any
	local ok, inst = pcall(RInstance.new, className)
	if not ok then
		error('Unable to create an Instance of type "' .. tostring(className) .. '"', 2)
	end
	prime(inst)
	table.insert(fresh, inst)
	if parent then
		inst.Parent = parent
	end
	return inst
end

function InstanceLib.fromExisting(existing: any): any
	return existing:Clone()
end

Runtime.Instance = InstanceLib

---------------------------------------------------------------------------
-- TweenService, TweenInfo, Random
---------------------------------------------------------------------------

local TweenInfoLib = {}

function TweenInfoLib.new(
	time: number?,
	style: any?,
	direction: any?,
	repeatCount: number?,
	reverses: boolean?,
	delay: number?
)
	return table.freeze({
		Time = time or 1,
		EasingStyle = style or Enum.EasingStyle.Quad,
		EasingDirection = direction or Enum.EasingDirection.Out,
		RepeatCount = repeatCount or 0,
		Reverses = reverses or false,
		DelayTime = delay or 0,
	})
end

local Tween = {}
Tween.__index = Tween

function Tween:Play()
	if self.Destroyed then
		return
	end
	self.PlaybackState = Enum.PlaybackState.Playing
	local info = self.TweenInfo
	if info.RepeatCount < 0 then
		return -- loops forever: never completes
	end
	local total = (info.Time * (if info.Reverses then 2 else 1)) * (info.RepeatCount + 1) + info.DelayTime
	if self.Pending then
		taskLib.cancel(self.Pending)
	end
	self.Pending = taskLib.delay(total, function()
		self.Pending = nil
		local alive = safeGet(self.Instance, "Parent")
		if alive and not info.Reverses then
			for prop, value in self.Goals do
				-- Roblox ignores writes to a destroyed instance (here an
				-- ancestor may have been destroyed while the tween ran).
				pcall(function()
					self.Instance[prop] = value
				end)
			end
		end
		self.PlaybackState = Enum.PlaybackState.Completed
		self.Completed:Fire(Enum.PlaybackState.Completed)
	end)
end

function Tween:Cancel()
	if self.Pending then
		taskLib.cancel(self.Pending)
		self.Pending = nil
		self.PlaybackState = Enum.PlaybackState.Cancelled
		self.Completed:Fire(Enum.PlaybackState.Cancelled)
	end
end

function Tween:Pause()
	self:Cancel()
	self.PlaybackState = Enum.PlaybackState.Paused
end

function Tween:Destroy()
	self:Cancel()
	self.Destroyed = true
end

local TWEENABLE = {
	number = true,
	boolean = true,
	CFrame = true,
	Rect = true,
	Color3 = true,
	UDim = true,
	UDim2 = true,
	Vector2 = true,
	Vector2int16 = true,
	Vector3 = true,
}

roblox.implementMethod("TweenService", "Create", function(_service, inst, info, goals)
	if typeof(inst) ~= "Instance" then
		error("TweenService:Create: first argument must be an Instance", 2)
	end
	if type(info) ~= "table" or info.Time == nil then
		error("TweenService:Create: second argument must be a TweenInfo", 2)
	end
	for prop, value in goals do
		local ok, current = safeGet(inst, prop)
		if not ok then
			error(string.format("TweenService:Create no property named '%s' for object '%s'", prop, inst.Name), 2)
		end
		if typeof(current) ~= typeof(value) or not TWEENABLE[typeof(value)] then
			error(
				string.format("TweenService:Create property named '%s' cannot be tweened due to type mismatch", prop),
				2
			)
		end
	end
	return setmetatable({
		Instance = inst,
		TweenInfo = info,
		Goals = goals,
		PlaybackState = Enum.PlaybackState.Begin,
		Completed = Signal.new("Completed"),
		Pending = nil,
		Destroyed = false,
	}, Tween)
end)

local RandomLib = {}
RandomLib.__index = RandomLib

function RandomLib.new(_seed: number?)
	return setmetatable({}, RandomLib)
end

function RandomLib:NextNumber(min: number?, max: number?): number
	local lo, hi = min or 0, max or 1
	return lo + math.random() * (hi - lo)
end

function RandomLib:NextInteger(min: number, max: number): number
	return math.random(min, max)
end

function RandomLib:NextUnitVector(): any
	return Vector3.new(math.random() - 0.5, math.random() - 0.5, math.random() - 0.5).Unit
end

---------------------------------------------------------------------------
-- Network rules for remote arguments
---------------------------------------------------------------------------

local function isServerOnly(inst: any): boolean
	local ok, result = pcall(function()
		local storage = game:GetService("ServerStorage")
		local scripts = game:GetService("ServerScriptService")
		return inst:IsDescendantOf(storage) or inst:IsDescendantOf(scripts)
	end)
	return ok and result
end

local function netCopy(value: any, where: string, toClient: boolean, depth: number?): any
	local t = typeof(value)
	if t == "nil" or t == "boolean" or t == "number" or t == "string" then
		return value
	elseif t == "Instance" then
		if toClient and isServerOnly(value) then
			record(Runtime.Warnings, where .. ": sent a server-only Instance to a client (it arrives as nil)", "WARN")
			return nil
		end
		return value
	elseif t == "function" or t == "thread" then
		error(where .. ": cannot send a " .. t .. " through a remote", 0)
	elseif t == "table" then
		if (depth or 0) > 20 then
			error(where .. ": table nested too deeply (cyclic?)", 0)
		end
		local hasString, hasNumber, count = false, false, 0
		for k in value do
			count += 1
			if type(k) == "string" then
				hasString = true
			elseif type(k) == "number" then
				hasNumber = true
			else
				record(
					Runtime.Warnings,
					where .. ": table key of type " .. typeof(k) .. " does not survive remotes",
					"WARN"
				)
			end
		end
		if hasString and hasNumber then
			record(Runtime.Warnings, where .. ": mixed table (array + dictionary) loses data through remotes", "WARN")
		elseif hasNumber and count ~= #value then
			record(Runtime.Warnings, where .. ": sparse array loses data through remotes", "WARN")
		end
		if getmetatable(value) ~= nil then
			record(Runtime.Warnings, where .. ": metatables are lost through remotes", "WARN")
		end
		local copy = {}
		for k, v in value do
			copy[k] = netCopy(v, where, toClient, (depth or 0) + 1)
		end
		return copy
	end
	return value -- Roblox datatypes (Vector3, Color3, ...)
end

local function packArgs(where: string, toClient: boolean, ...): { n: number, [number]: any }
	local args = table.pack(...)
	for i = 1, args.n do
		args[i] = netCopy(args[i], where, toClient)
	end
	return args
end

local function contextKind(): string
	return if Runtime.Current then Runtime.Current.Kind else "driver"
end

local function requireKind(kind: string, method: string)
	local actual = contextKind()
	if actual ~= kind and actual ~= "driver" then
		error(method .. " can only be called from the " .. kind, 3)
	end
end

---------------------------------------------------------------------------
-- Remotes
---------------------------------------------------------------------------

defineEvent("RemoteEvent", "OnServerEvent")
defineEvent("RemoteEvent", "OnClientEvent")
defineEvent("BindableEvent", "Event")

local function clientFilter(player: any): (Context?) -> boolean
	return function(ctx)
		return ctx ~= nil and ctx.Kind == "client" and ctx.Player == player
	end
end

local function serverFilter(ctx: Context?): boolean
	return ctx == nil or ctx.Kind == "server"
end

local function deliver(fn: () -> ())
	taskLib.delay(Runtime.Latency, fn)
end

roblox.implementMethod("RemoteEvent", "FireClient", function(remote, player, ...)
	requireKind("server", "FireClient")
	if typeof(player) ~= "Instance" or not player:IsA("Player") then
		error("FireClient: player argument must be a Player object", 2)
	end
	local args = packArgs(remote.Name .. ":FireClient", true, ...)
	table.insert(Runtime.RemoteLog, { Remote = remote.Name, Direction = "toClient", Args = args, Player = player })
	local signal = getEvent(remote, "OnClientEvent")
	deliver(function()
		if hasClientListener(signal, player) then
			signal:FireFiltered(clientFilter(player), table.unpack(args, 1, args.n))
		elseif Runtime.Clients[player] and player.Parent ~= nil then
			queueForClient(signal, player, args)
		end
	end)
end)

roblox.implementMethod("RemoteEvent", "FireAllClients", function(remote, ...)
	requireKind("server", "FireAllClients")
	local args = packArgs(remote.Name .. ":FireAllClients", true, ...)
	table.insert(Runtime.RemoteLog, { Remote = remote.Name, Direction = "toAll", Args = args })
	local signal = getEvent(remote, "OnClientEvent")
	deliver(function()
		for player in Runtime.Clients do
			if hasClientListener(signal, player) then
				signal:FireFiltered(clientFilter(player), table.unpack(args, 1, args.n))
			elseif player.Parent ~= nil then
				queueForClient(signal, player, args)
			end
		end
	end)
end)

roblox.implementMethod("RemoteEvent", "FireServer", function(remote, ...)
	requireKind("client", "FireServer")
	local player = if Runtime.Current then Runtime.Current.Player else nil
	local args = packArgs(remote.Name .. ":FireServer", false, ...)
	table.insert(Runtime.RemoteLog, { Remote = remote.Name, Direction = "toServer", Args = args, Player = player })
	local signal = getEvent(remote, "OnServerEvent")
	deliver(function()
		signal:FireFiltered(serverFilter, player, table.unpack(args, 1, args.n))
	end)
end)

roblox.implementMethod("BindableEvent", "Fire", function(bindable, ...)
	getEvent(bindable, "Event"):Fire(...)
end)

local callbacks: { [any]: { [string]: any } } = {}

local function defineCallback(className: string, name: string)
	roblox.implementProperty(className, name, function(inst)
		local map = callbacks[inst]
		return map and map[name]
	end, function(inst, fn)
		if fn ~= nil and type(fn) ~= "function" then
			error(name .. " must be set to a function", 2)
		end
		local map = callbacks[inst]
		if not map then
			map = {}
			callbacks[inst] = map
		end
		map[name] = fn
	end)
end

local function getCallback(inst: any, name: string): any
	local map = callbacks[inst]
	return map and map[name]
end

defineCallback("RemoteFunction", "OnServerInvoke")
defineCallback("RemoteFunction", "OnClientInvoke")
defineCallback("BindableFunction", "OnInvoke")
defineCallback("MarketplaceService", "ProcessReceipt")
defineCallback("TextChatService", "OnIncomingMessage")
defineCallback("TextChannel", "OnIncomingMessage")

-- Runs fn in another context and waits for its results, like a remote call.
local function callAcross(ctx: Context, latency: number, fn: (...any) -> ...any, ...): ...any
	local caller, isMain = coroutine.running()
	if isMain then
		error("remote invocations must not run on the test driver's main thread", 3)
	end
	local args = table.pack(...)
	local done, results = false, nil :: any
	taskLib.delay(
		latency,
		newThread(function()
			results = table.pack(pcall(fn, table.unpack(args, 1, args.n)))
			taskLib.delay(latency, function()
				done = true
			end)
		end, ctx)
	)
	yieldUntil(function()
		return done
	end)
	if not results[1] then
		error(results[2], 0)
	end
	return table.unpack(results, 2, results.n)
end

roblox.implementMethod("RemoteFunction", "InvokeServer", function(remote, ...)
	requireKind("client", "InvokeServer")
	local player = (Runtime.Current :: Context).Player
	local args = packArgs(remote.Name .. ":InvokeServer", false, ...)
	table.insert(Runtime.RemoteLog, { Remote = remote.Name, Direction = "invokeServer", Args = args, Player = player })
	local ok = yieldUntil(function()
		return getCallback(remote, "OnServerInvoke") ~= nil
	end, 30)
	if not ok then
		error(remote.Name .. ":InvokeServer: the server never set OnServerInvoke", 2)
	end
	local results = table.pack(callAcross(serverContext, Runtime.Latency, function(...)
		return getCallback(remote, "OnServerInvoke")(player, ...)
	end, table.unpack(args, 1, args.n)))
	return table.unpack(packArgs(remote.Name .. " return value", true, table.unpack(results, 1, results.n)))
end)

roblox.implementMethod("BindableFunction", "Invoke", function(bindable, ...)
	local fn = getCallback(bindable, "OnInvoke")
	if not fn then
		error("BindableFunction has no OnInvoke callback", 2)
	end
	return fn(...)
end)

---------------------------------------------------------------------------
-- Players and characters
---------------------------------------------------------------------------

defineEvent("Players", "PlayerAdded")
defineEvent("Players", "PlayerRemoving")
defineEvent("Player", "CharacterAdded")
defineEvent("Player", "CharacterRemoving")
defineEvent("Player", "CharacterAppearanceLoaded")
defineEvent("Player", "Chatted")
defineEvent("Player", "Idled")
defineEvent("Humanoid", "Died")
defineEvent("Humanoid", "Running")
defineEvent("Humanoid", "StateChanged")

roblox.implementMethod("Players", "GetPlayers", function(players)
	local list = {}
	for _, child in players:GetChildren() do
		if child:IsA("Player") then
			table.insert(list, child)
		end
	end
	return list
end)

roblox.implementMethod("Players", "GetPlayerByUserId", function(players, userId)
	for _, child in players:GetChildren() do
		if child:IsA("Player") and child.UserId == userId then
			return child
		end
	end
	return nil
end)

roblox.implementMethod("Players", "GetPlayerFromCharacter", function(players, character)
	if character == nil then
		return nil
	end
	for _, child in players:GetChildren() do
		if child:IsA("Player") and child.Character == character then
			return child
		end
	end
	return nil
end)

roblox.implementMethod("Players", "GetNameFromUserIdAsync", function(_players, userId)
	taskLib.wait(0.05)
	if type(userId) ~= "number" then
		error("GetNameFromUserIdAsync: userId must be a number", 2)
	end
	return "Player" .. tostring(userId)
end)

roblox.implementMethod("UserService", "GetUserInfosByUserIdsAsync", function(_service, userIds)
	requireKind("server", "GetUserInfosByUserIdsAsync")
	if type(userIds) ~= "table" then
		error("GetUserInfosByUserIdsAsync expects an array of user ids", 2)
	end
	table.insert(Runtime.UserInfoCalls, table.clone(userIds))
	taskLib.wait(0.1)
	if Runtime.UserInfoError then
		error(Runtime.UserInfoError, 2)
	end
	local infos = {}
	for _, userId in userIds do
		if type(userId) ~= "number" then
			error("GetUserInfosByUserIdsAsync expects an array of user ids", 2)
		end
		table.insert(infos, {
			Id = userId,
			Username = "Player" .. tostring(userId),
			DisplayName = Runtime.DisplayNames[userId] or ("Display" .. tostring(userId)),
			HasVerifiedBadge = false,
		})
	end
	return infos
end)

-- As Roblox answers for a player who joined the usual way: no referrer (0).
roblox.implementMethod("Player", "GetJoinData", function(player)
	local data = {
		SourceGameId = nil,
		SourcePlaceId = nil,
		ReferredByPlayerId = 0,
		Members = {},
		TeleportData = nil,
		LaunchData = "",
	}
	for key, value in Runtime.JoinData[player.UserId] or {} do
		data[key] = value
	end
	return data
end)

roblox.implementMethod("Players", "GetUserThumbnailAsync", function(_players, userId)
	return "rbxthumb://type=AvatarHeadShot&id=" .. tostring(userId) .. "&w=150&h=150", true
end)

-- Players whose PlayerRemoving handlers are running.
local leavingPlayers: { [any]: boolean } = {}
-- How many players were in the game from when (for the analytics limit).
local playerCounts: { { Time: number, Count: number } } = { { Time = 0, Count = 0 } }

local function notePlayerCount()
	table.insert(playerCounts, { Time = now, Count = #game:GetService("Players"):GetPlayers() })
end

local function removePlayer(player: any, reason: string?)
	if player.Parent == nil or leavingPlayers[player] then
		return
	end
	local players = game:GetService("Players")
	leavingPlayers[player] = true
	if Runtime.DeferredLeave then
		player.Parent = nil
		notePlayerCount()
	end
	getEvent(players, "PlayerRemoving"):Fire(player)
	leavingPlayers[player] = nil
	local character = player.Character
	if character then
		getEvent(player, "CharacterRemoving"):Fire(character)
		character:Destroy()
		player.Character = nil
	end
	if player.Parent ~= nil then
		player.Parent = nil
		notePlayerCount()
	end
	local client = Runtime.Clients[player]
	if client then
		client.Dead = true
		Runtime.Clients[player] = nil
	end
	if reason then
		table.insert(Runtime.Output, "Player " .. player.Name .. " left: " .. reason)
	end
end

roblox.implementMethod("Player", "Kick", function(player, message)
	table.insert(Runtime.Kicks, { Player = player, Message = tostring(message or "") })
	taskLib.defer(newThread(function()
		removePlayer(player, "kicked: " .. tostring(message))
	end, serverContext))
end)

roblox.implementMethod("Player", "IsInGroupAsync", function(player, groupId)
	taskLib.wait(Runtime.GroupCheckSeconds)
	if Runtime.InGroupError then
		error(Runtime.InGroupError, 2)
	end
	local groups = Runtime.Groups[player.UserId]
	return groups ~= nil and groups[groupId] ~= nil
end)
roblox.implementMethod("Player", "IsInGroup", function(player, groupId)
	local groups = Runtime.Groups[player.UserId]
	return groups ~= nil and groups[groupId] ~= nil
end)
roblox.implementMethod("Player", "GetRankInGroupAsync", function(player, groupId)
	local groups = Runtime.Groups[player.UserId]
	return groups and groups[groupId] or 0
end)
roblox.implementMethod("Player", "GetRankInGroup", function(player, groupId)
	local groups = Runtime.Groups[player.UserId]
	return groups and groups[groupId] or 0
end)
roblox.implementMethod("Player", "IsFriendsWithAsync", function(player, userId)
	taskLib.wait(0.05)
	local friends = Runtime.Friends[player.UserId]
	return not Runtime.IsFriendsWithBroken and friends ~= nil and friends[userId] == true
end)
-- FriendPages with 2 friends per page, so the paging code runs.
roblox.implementMethod("Players", "GetFriendsAsync", function(_players, userId)
	table.insert(Runtime.FriendListCalls, userId)
	taskLib.wait(0.1)
	local ids = {}
	for id in Runtime.Friends[userId] or {} do
		table.insert(ids, id)
	end
	table.sort(ids)
	local pageSize = 2
	local page = 1
	local pages = {}
	local function current()
		local entries = {}
		for i = (page - 1) * pageSize + 1, math.min(#ids, page * pageSize) do
			table.insert(entries, { Id = ids[i], Username = "User" .. ids[i], DisplayName = "User" .. ids[i] })
		end
		return entries
	end
	pages.IsFinished = #ids <= pageSize
	function pages.GetCurrentPage(_self)
		return current()
	end
	function pages.AdvanceToNextPageAsync(_self)
		taskLib.wait(0.05)
		page += 1
		pages.IsFinished = page * pageSize >= #ids
	end
	return pages
end)
roblox.implementMethod("Player", "IsFriendsWith", function(player, userId)
	local friends = Runtime.Friends[player.UserId]
	return friends ~= nil and friends[userId] == true
end)

local function spawnCharacter(player: any)
	local workspace = game:GetService("Workspace")
	local old = player.Character
	if old then
		getEvent(player, "CharacterRemoving"):Fire(old)
		old:Destroy()
	end
	local model = InstanceLib.new("Model")
	model.Name = player.Name
	local root = InstanceLib.new("Part")
	root.Name = "HumanoidRootPart"
	root.Size = Vector3.new(2, 2, 1)
	root.Parent = model
	local head = InstanceLib.new("Part")
	head.Name = "Head"
	head.Size = Vector3.new(2, 1, 1)
	head.CFrame = CFrame.new(0, 1.5, 0)
	head.Parent = model
	local foot = InstanceLib.new("Part")
	foot.Name = "LeftFoot"
	foot.CFrame = CFrame.new(0, -2.5, 0)
	foot.Parent = model
	local humanoid = InstanceLib.new("Humanoid")
	humanoid.Parent = model
	model.PrimaryPart = root
	local spawnPoint = workspace:FindFirstChildWhichIsA("SpawnLocation", true)
	model:PivotTo(if spawnPoint then spawnPoint.CFrame + Vector3.new(0, 4, 0) else CFrame.new(0, 10, 0))
	model.Parent = workspace
	player.Character = model
	getEvent(player, "CharacterAdded"):Fire(model)
	return model
end

roblox.implementMethod("Player", "LoadCharacter", function(player)
	spawnCharacter(player)
end)

local nextUserId = 1000

export type PlayerOptions = {
	Name: string?,
	UserId: number?,
	Premium: boolean?,
	Client: boolean?, -- also run the client scripts for this player
	CharacterDelay: number?,
}

-- Joins a player. Their client scripts run too when options.Client is true.
function Runtime.AddPlayer(options: PlayerOptions?): any
	local opts = options or {}
	nextUserId += 1
	local userId = opts.UserId or nextUserId
	local name = opts.Name or ("Player" .. tostring(userId))
	local players = game:GetService("Players")

	local player = RInstance.new("Player")
	player.Name = name
	player.UserId = userId
	player.DisplayName = name
	player.AccountAge = 365
	player.MembershipType = if opts.Premium then Enum.MembershipType.Premium else Enum.MembershipType.None
	local gui = RInstance.new("PlayerGui")
	gui.Parent = player
	local backpack = RInstance.new("Backpack")
	backpack.Parent = player
	player.Parent = players
	notePlayerCount()

	if opts.Client then
		Runtime.StartClient(player)
	end
	getEvent(players, "PlayerAdded"):FireFiltered(serverFilter, player)
	getEvent(players, "PlayerAdded"):FireFiltered(function(ctx)
		return ctx ~= nil and ctx.Kind == "client"
	end, player)
	taskLib.delay(
		opts.CharacterDelay or 0.5,
		newThread(function()
			if player.Parent == players then
				spawnCharacter(player)
			end
		end, serverContext)
	)
	return player
end

function Runtime.RemovePlayer(player: any)
	taskLib.spawn(newThread(function()
		removePlayer(player, "left the game")
	end, serverContext))
end

-- Simulates the player's character stepping on a part.
-- The player walks onto the part, which reports a touch. With fromAfar the
-- character stays where it is (what a cheat's fake touch looks like).
-- The player's character walks onto a part and touches it. Unless `stay` is
-- set it walks on: it ends up just beside the part (Roblox fires Touched
-- only when contact starts, so standing still is a different thing from
-- touching). `fromAfar`: the touch is reported without the character moving
-- (what an exploit can do).
function Runtime.Touch(part: any, player: any, fromAfar: boolean?, stay: boolean?)
	local character = player.Character
	if not character then
		error("Touch: " .. player.Name .. " has no character", 2)
	end
	if not fromAfar then
		character:PivotTo(CFrame.new(part.CFrame.Position + Vector3.new(0, 3, 0)))
	end
	-- (Worked out first: touching a buy button can destroy it.)
	local reach = math.max(part.Size.X, part.Size.Y, part.Size.Z) / 2 + 4
	local beside = part.CFrame.Position + Vector3.new(reach, 3, 0)
	local foot = character:FindFirstChild("LeftFoot") or character.PrimaryPart
	getEvent(part, "Touched"):FireFiltered(serverFilter, foot)
	getEvent(part, "Touched"):FireFiltered(function(ctx)
		return ctx ~= nil and ctx.Kind == "client" and ctx.Player == player
	end, foot)
	if not fromAfar and not stay then
		character:PivotTo(CFrame.new(beside))
	end
end

---------------------------------------------------------------------------
-- DataStoreService
---------------------------------------------------------------------------

local DataStores = {
	Latency = 0.15,
	FailNext = 0, -- the next N requests fail
	-- The next N UpdateAsync writes land, but their answer is lost: the call
	-- raises an error although the value was stored (Roblox documents this).
	CommitThenFailNext = 0,
	GetFails = false, -- GetDataStore itself errors (simulates DataStoreService being down)
	FailMessage = "502: API Services rejected request with error. HTTP 500 (Internal Server Error)",
	Requests = 0,
	Stores = {} :: { [string]: { [string]: any } },
	Ordered = {} :: { [string]: { [string]: number } },
}
Runtime.DataStores = DataStores

local function checkStorable(value: any, path: string, depth: number?)
	local t = typeof(value)
	if t == "nil" or t == "boolean" or t == "string" then
		return
	elseif t == "number" then
		if value ~= value or value == math.huge or value == -math.huge then
			error("104: Cannot store a NaN or infinite number in data store (" .. path .. ")", 0)
		end
		return
	elseif t ~= "table" then
		error("104: Cannot store " .. t .. " in data store (" .. path .. ")", 0)
	end
	if (depth or 0) > 30 then
		error("104: Cannot store a cyclic or very deep table (" .. path .. ")", 0)
	end
	local hasString, hasNumber, count = false, false, 0
	for k, v in value do
		count += 1
		if type(k) == "string" then
			hasString = true
		elseif type(k) == "number" then
			hasNumber = true
		else
			error("104: Cannot store a table with " .. typeof(k) .. " keys (" .. path .. ")", 0)
		end
		checkStorable(v, path .. "." .. tostring(k), (depth or 0) + 1)
	end
	if hasString and hasNumber then
		error("104: Cannot store a mixed array/dictionary table (" .. path .. ")", 0)
	end
	if hasNumber and count ~= #value then
		error("104: Cannot store a sparse array (" .. path .. ")", 0)
	end
end

local function deepCopy(value: any): any
	if type(value) ~= "table" then
		return value
	end
	local copy = {}
	for k, v in value do
		copy[k] = deepCopy(v)
	end
	return copy
end

local function dataRequest(): ()
	DataStores.Requests += 1
	-- (Latency 0: the request answers at once, without yielding. Roblox never
	-- does, but it shows what happens when a load finishes before the other
	-- PlayerAdded handlers have run.)
	if DataStores.Latency > 0 then
		taskLib.wait(DataStores.Latency)
	end
	if DataStores.FailNext > 0 then
		DataStores.FailNext -= 1
		error(DataStores.FailMessage, 0)
	end
end

local function store(name: string, scope: string?): any
	local id = name .. "/" .. (scope or "global")
	local data = DataStores.Stores[id]
	if not data then
		data = {}
		DataStores.Stores[id] = data
	end
	local ds = {}
	function ds:GetAsync(key: string)
		dataRequest()
		return deepCopy(data[key])
	end
	function ds:SetAsync(key: string, value: any)
		dataRequest()
		checkStorable(value, key)
		local encoded = serde.encode("json", value)
		if #encoded > 4_194_304 then
			error("105: Serialized value exceeds 4MB limit.", 0)
		end
		data[key] = deepCopy(value)
	end
	function ds:RemoveAsync(key: string)
		dataRequest()
		local old = data[key]
		data[key] = nil
		return old
	end
	function ds:IncrementAsync(key: string, delta: number?)
		dataRequest()
		data[key] = (data[key] or 0) + (delta or 1)
		return data[key]
	end
	function ds:UpdateAsync(key: string, transform: (any, any) -> any)
		dataRequest()
		local co = coroutine.create(transform)
		local ok, result = coroutine.resume(co, deepCopy(data[key]), nil)
		if not ok then
			error(result, 0)
		end
		if coroutine.status(co) ~= "dead" then
			error("UpdateAsync: the transform function yielded, which Roblox does not allow", 0)
		end
		if result == nil then
			return nil
		end
		checkStorable(result, key)
		local encoded = serde.encode("json", result)
		if #encoded > 4_194_304 then
			error("105: Serialized value exceeds 4MB limit.", 0)
		end
		data[key] = deepCopy(result)
		if DataStores.CommitThenFailNext > 0 then
			DataStores.CommitThenFailNext -= 1
			error("502: API Services rejected request with error. HTTP 504 (Gateway Timeout)", 0)
		end
		return deepCopy(result)
	end
	return ds
end

local function orderedStore(name: string, scope: string?): any
	local id = name .. "/" .. (scope or "global")
	local data = DataStores.Ordered[id]
	if not data then
		data = {}
		DataStores.Ordered[id] = data
	end
	local ds = {}
	function ds:SetAsync(key: string, value: any)
		dataRequest()
		if type(value) ~= "number" or value ~= math.floor(value) or math.abs(value) >= 2 ^ 63 then
			error("OrderedDataStore can only store integers (got " .. tostring(value) .. ")", 0)
		end
		data[key] = value
	end
	function ds:GetAsync(key: string)
		dataRequest()
		return data[key]
	end
	function ds:RemoveAsync(key: string)
		dataRequest()
		data[key] = nil
	end
	function ds:GetSortedAsync(ascending: boolean, pageSize: number, minValue: number?, maxValue: number?)
		dataRequest()
		if type(pageSize) ~= "number" or pageSize < 1 or pageSize > 100 then
			error("GetSortedAsync: pageSize must be between 1 and 100", 0)
		end
		local entries = {}
		for key, value in data do
			if (minValue == nil or value >= minValue) and (maxValue == nil or value <= maxValue) then
				table.insert(entries, { key = key, value = value })
			end
		end
		table.sort(entries, function(a, b)
			if ascending then
				return a.value < b.value
			end
			return a.value > b.value
		end)
		local pageStart = 1
		local pages = { IsFinished = #entries <= pageSize }
		function pages:GetCurrentPage()
			local page = {}
			for i = pageStart, math.min(#entries, pageStart + pageSize - 1) do
				table.insert(page, entries[i])
			end
			return page
		end
		function pages:AdvanceToNextPageAsync()
			dataRequest()
			pageStart += pageSize
			self.IsFinished = pageStart + pageSize > #entries
		end
		return pages
	end
	return ds
end

roblox.implementMethod("DataStoreService", "GetDataStore", function(_service, name, scope)
	requireKind("server", "GetDataStore")
	if Runtime.IsStudio and Runtime.StudioApiAccess == false then
		error("You must publish this place to the web to access DataStore.", 2)
	end
	if DataStores.GetFails then
		error("DataStoreService is not available right now.", 2)
	end
	if type(name) ~= "string" or #name == 0 or #name > 50 then
		error("GetDataStore: invalid name", 2)
	end
	return store(name, scope)
end)

roblox.implementMethod("DataStoreService", "GetOrderedDataStore", function(_service, name, scope)
	requireKind("server", "GetOrderedDataStore")
	if Runtime.IsStudio and Runtime.StudioApiAccess == false then
		error("You must publish this place to the web to access DataStore.", 2)
	end
	return orderedStore(name, scope)
end)

roblox.implementMethod("DataStoreService", "GetRequestBudgetForRequestType", function()
	return 100
end)

---------------------------------------------------------------------------
-- MarketplaceService and GroupService
---------------------------------------------------------------------------

defineEvent("MarketplaceService", "PromptGamePassPurchaseFinished")
defineEvent("MarketplaceService", "PromptProductPurchaseFinished")
defineEvent("MarketplaceService", "PromptPurchaseFinished")

roblox.implementMethod("MarketplaceService", "UserOwnsGamePassAsync", function(_service, userId, passId)
	table.insert(Runtime.PassCalls, { Time = now, UserId = userId, PassId = passId })
	taskLib.wait(0.1)
	local hangUntil = Runtime.PassHangUntil[passId]
	if hangUntil and now < hangUntil then
		taskLib.wait(hangUntil - now)
	end
	if type(userId) ~= "number" or type(passId) ~= "number" then
		error("UserOwnsGamePassAsync expects numbers", 2)
	end
	if passId <= 0 then
		error("UserOwnsGamePassAsync: invalid game pass id " .. tostring(passId), 2)
	end
	if now < Runtime.PassOutageUntil then
		error("HTTP 503 (Service Unavailable)", 2)
	end
	if Runtime.PassErrors[passId] then
		error(Runtime.PassErrors[passId], 2)
	end
	local owned = Runtime.OwnedPasses[userId]
	return owned ~= nil and owned[passId] == true
end)

local function productInfo(_service: any, id: any, _infoType: any)
	taskLib.wait(0.1)
	if type(id) ~= "number" or id <= 0 then
		error("GetProductInfo: invalid asset id " .. tostring(id), 2)
	end
	local info = Runtime.ProductInfo[id]
	if not info then
		error("GetProductInfo: unknown asset id " .. tostring(id), 2)
	end
	return deepCopy(info)
end
roblox.implementMethod("MarketplaceService", "GetProductInfo", productInfo)
roblox.implementMethod("MarketplaceService", "GetProductInfoAsync", productInfo)

roblox.implementMethod("MarketplaceService", "PromptGamePassPurchase", function(_service, player, passId)
	requireKind("client", "PromptGamePassPurchase")
	table.insert(Runtime.Prompts, { Kind = "GamePass", Player = player, Id = passId })
end)

roblox.implementMethod("MarketplaceService", "PromptProductPurchase", function(_service, player, productId)
	requireKind("client", "PromptProductPurchase")
	table.insert(Runtime.Prompts, { Kind = "Product", Player = player, Id = productId })
end)

roblox.implementMethod("MarketplaceService", "PromptPremiumPurchase", function(_service, player)
	table.insert(Runtime.Prompts, { Kind = "Premium", Player = player, Id = 0 })
end)

roblox.implementMethod("GroupService", "GetGroupsAsync", function(_service, userId)
	table.insert(Runtime.GroupsCalls, now)
	taskLib.wait(Runtime.GroupCheckSeconds)
	if Runtime.GroupsError then
		error(Runtime.GroupsError, 2)
	end
	local list = {}
	for groupId, rank in Runtime.Groups[userId] or {} do
		table.insert(
			list,
			{ Id = groupId, Name = "Group " .. groupId, Rank = rank, Role = "Member", IsPrimary = false }
		)
	end
	return list
end)

local function badgeCall(method: string, userId: any, badgeId: any)
	requireKind("server", method)
	taskLib.wait(0.05)
	if type(userId) ~= "number" or type(badgeId) ~= "number" then
		error(method .. " expects numbers", 3)
	end
	table.insert(Runtime.BadgeCalls, { Method = method, UserId = userId, BadgeId = badgeId })
	if Runtime.BadgeErrors[badgeId] then
		error(Runtime.BadgeErrors[badgeId], 0)
	end
end

roblox.implementMethod("BadgeService", "UserHasBadgeAsync", function(_service, userId, badgeId)
	badgeCall("UserHasBadgeAsync", userId, badgeId)
	local owned = Runtime.Badges[userId]
	return owned ~= nil and owned[badgeId] == true
end)

roblox.implementMethod("BadgeService", "AwardBadgeAsync", function(_service, userId, badgeId)
	badgeCall("AwardBadgeAsync", userId, badgeId)
	local owned = Runtime.Badges[userId]
	if not owned then
		owned = {}
		Runtime.Badges[userId] = owned
	end
	if owned[badgeId] or Runtime.BadgesNotAwarded[badgeId] then
		return false
	end
	owned[badgeId] = true
	Runtime.BadgeAwards += 1
	return true
end)

---------------------------------------------------------------------------
-- AnalyticsService
---------------------------------------------------------------------------

-- Every analytics event the game reported, in order. (Roblox drops events
-- sent from Studio; they are kept here with Studio = true.) Phase: whether
-- the player was in the game, leaving (their PlayerRemoving handlers were
-- running) or gone. Roblox takes events while a player leaves, even once
-- they're out of Players, but doesn't say it does after.
Runtime.AnalyticsLog = {} :: {
	{
		Time: number,
		Method: string,
		UserId: number,
		Args: { any },
		Fields: { [string]: string }?,
		Studio: boolean,
		Phase: "Here" | "Leaving" | "Gone",
	}
}
-- Events past Roblox's limit of 120 + 20 x CCU a minute for a server, which
-- it drops. (CCU is taken as the most players in the game at any time in
-- that minute.)
Runtime.AnalyticsOverLimit = 0
local analyticsTimes: { number } = {} -- when each event of the last minute came

local analyticsFieldKeys: { [string]: boolean } = {}
for _, item in Enum.AnalyticsCustomFieldKeys:GetEnumItems() do
	analyticsFieldKeys[item.Name] = true
end

local function finiteNumber(v: any): boolean
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function analyticsEvent(method: string, player: any, fields: any, args: { any })
	requireKind("server", method)
	if typeof(player) ~= "Instance" or not player:IsA("Player") then
		error(method .. ": argument #1 must be a Player", 3)
	end
	if fields ~= nil then
		if type(fields) ~= "table" then
			error(method .. ": customFields must be a table", 3)
		end
		for key, value in fields do
			if not analyticsFieldKeys[key] then
				error(
					method .. ": custom fields are keyed by Enum.AnalyticsCustomFieldKeys names, not " .. tostring(key),
					3
				)
			end
			if type(value) ~= "string" or #value == 0 then
				error(method .. ": custom field values must be non-empty strings", 3)
			end
		end
	end
	local recent = {}
	for _, t in analyticsTimes do
		if now - t < 60 then
			table.insert(recent, t)
		end
	end
	table.insert(recent, now)
	analyticsTimes = recent
	local ccu = 0
	for i = #playerCounts, 1, -1 do
		ccu = math.max(ccu, playerCounts[i].Count)
		if playerCounts[i].Time <= now - 60 then
			break -- (the count as that minute began)
		end
	end
	if #recent > 120 + 20 * ccu then
		Runtime.AnalyticsOverLimit += 1
	end
	local phase: "Here" | "Leaving" | "Gone" = if player.Parent == game:GetService("Players")
		then "Here"
		elseif leavingPlayers[player] then "Leaving"
		else "Gone"
	table.insert(Runtime.AnalyticsLog, {
		Time = now,
		Method = method,
		UserId = player.UserId,
		Args = args,
		Fields = if fields then table.clone(fields) else nil,
		Studio = Runtime.IsStudio,
		Phase = phase,
	})
end

-- Names (steps, currencies, transaction types, SKUs, events) must be short
-- strings. (Stricter than Roblox, which doesn't say how long: long names are
-- hard to read on the dashboard anyway.)
local function analyticsName(method: string, what: string, value: any, optional: boolean?)
	if optional and value == nil then
		return
	end
	if type(value) ~= "string" or #value == 0 or #value > 50 then
		error(method .. ": " .. what .. " must be a string of 1 to 50 characters, got " .. tostring(value), 3)
	end
end

roblox.implementMethod(
	"AnalyticsService",
	"LogOnboardingFunnelStepEvent",
	function(_service, player, step, stepName, fields)
		if type(step) ~= "number" or step % 1 ~= 0 or step < 1 or step > 100 then
			error("LogOnboardingFunnelStepEvent: step must be a whole number from 1 to 100, got " .. tostring(step), 2)
		end
		analyticsName("LogOnboardingFunnelStepEvent", "stepName", stepName, true)
		analyticsEvent("LogOnboardingFunnelStepEvent", player, fields, { step, stepName })
	end
)

roblox.implementMethod(
	"AnalyticsService",
	"LogEconomyEvent",
	function(_service, player, flowType, currency, amount, endingBalance, transactionType, sku, fields)
		local method = "LogEconomyEvent"
		if flowType ~= Enum.AnalyticsEconomyFlowType.Source and flowType ~= Enum.AnalyticsEconomyFlowType.Sink then
			error(method .. ": flowType must be an Enum.AnalyticsEconomyFlowType, got " .. tostring(flowType), 2)
		end
		analyticsName(method, "currencyType", currency)
		if not finiteNumber(amount) or amount <= 0 then
			error(method .. ": amount must be a positive number, got " .. tostring(amount), 2)
		end
		if not finiteNumber(endingBalance) or endingBalance < 0 then
			error(method .. ": endingBalance must be a number of at least 0, got " .. tostring(endingBalance), 2)
		end
		analyticsName(method, "transactionType", transactionType)
		analyticsName(method, "itemSku", sku, true)
		analyticsEvent(method, player, fields, { flowType.Name, currency, amount, endingBalance, transactionType, sku })
	end
)

roblox.implementMethod("AnalyticsService", "LogCustomEvent", function(_service, player, eventName, value, fields)
	analyticsName("LogCustomEvent", "eventName", eventName)
	if value ~= nil and not finiteNumber(value) then
		error("LogCustomEvent: value must be a number, got " .. tostring(value), 2)
	end
	analyticsEvent("LogCustomEvent", player, fields, { eventName, if value == nil then 1 else value })
end)

-- Whether the player may send game invites (SocialService).
Runtime.CanInvite = true

roblox.implementMethod("SocialService", "CanSendGameInviteAsync", function(_service, player)
	requireKind("client", "CanSendGameInviteAsync")
	taskLib.wait(0.1)
	if typeof(player) ~= "Instance" or not player:IsA("Player") then
		error("CanSendGameInviteAsync expects a Player", 2)
	end
	return Runtime.CanInvite
end)

roblox.implementMethod("SocialService", "PromptGameInvite", function(_service, player, options)
	requireKind("client", "PromptGameInvite")
	if typeof(player) ~= "Instance" or not player:IsA("Player") then
		error("PromptGameInvite expects a Player", 2)
	end
	if options ~= nil and not (typeof(options) == "Instance" and options:IsA("ExperienceInviteOptions")) then
		error("PromptGameInvite expects ExperienceInviteOptions", 2)
	end
	-- (Lune only gives a property it has no default for once it has been set.)
	local hasId, messageId = false, nil
	if options then
		hasId, messageId = safeGet(options, "InviteMessageId")
	end
	table.insert(Runtime.Prompts, {
		Kind = "Invite",
		Player = player,
		Id = 0,
		Message = options and options.PromptMessage,
		MessageId = if hasId then messageId else nil,
	})
end)

---------------------------------------------------------------------------
-- AdService (rewarded video ads)
---------------------------------------------------------------------------

-- What GetAdAvailabilityNowAsync answers (an Enum.AdAvailabilityResult name;
-- AdAvailabilityFor[userId] for one player), or an error it throws instead.
Runtime.AdAvailability = "ExperienceIneligible"
Runtime.AdAvailabilityFor = {} :: { [number]: string }
Runtime.AdAvailabilityError = nil :: string?
Runtime.AdAvailabilityCalls = {} :: { { Time: number, Player: any } }
-- How a shown ad ends (an Enum.ShowAdResult name), and how long it plays.
Runtime.AdResult = "ShowCompleted"
Runtime.AdSeconds = 15
-- An error ShowRewardedVideoAdAsync throws instead of playing, if set.
Runtime.AdShowError = nil :: string?
-- When an ad is watched to the end, Roblox sends its reward as a developer
-- product receipt: after ShowRewardedVideoAdAsync returns, or (with
-- AdReceiptFirst) before it returns, once ProcessReceipt has answered.
Runtime.AdReceiptFirst = false
-- Whether a shown ad sends its reward whatever AdResult says (Roblox's docs
-- say to grant from the receipt, not from the result). By default only a
-- ShowCompleted ad does.
Runtime.AdRewarded = nil :: boolean?
Runtime.AdShows = {} :: { { Time: number, Player: any, ProductId: number, PlacementId: number? } }
-- What ProcessReceipt answered for each ad reward.
Runtime.AdReceipts = {} :: { { Time: number, UserId: number, ProductId: number, PurchaseId: string, Decision: any } }
local adRewardCount = 0

roblox.implementMethod("AdService", "GetAdAvailabilityNowAsync", function(_service, adFormat)
	requireKind("client", "GetAdAvailabilityNowAsync")
	if adFormat ~= Enum.AdFormat.RewardedVideo then
		error("GetAdAvailabilityNowAsync expects an Enum.AdFormat", 2)
	end
	local player = (Runtime.Current :: Context).Player
	table.insert(Runtime.AdAvailabilityCalls, { Time = now, Player = player })
	taskLib.wait(0.2)
	if Runtime.AdAvailabilityError then
		error(Runtime.AdAvailabilityError, 2)
	end
	local answer = Runtime.AdAvailabilityFor[player.UserId] or Runtime.AdAvailability
	return { AdAvailabilityResult = (Enum.AdAvailabilityResult :: any)[answer] }
end)

roblox.implementMethod("AdService", "CreateAdRewardFromDevProductId", function(_service, productId)
	if type(productId) ~= "number" or productId <= 0 or productId % 1 ~= 0 then
		error("CreateAdRewardFromDevProductId: invalid developer product id " .. tostring(productId), 2)
	end
	return { DevProductId = productId }
end)

roblox.implementMethod("AdService", "ShowRewardedVideoAdAsync", function(_service, player, reward, placementId)
	requireKind("server", "ShowRewardedVideoAdAsync")
	if typeof(player) ~= "Instance" or not player:IsA("Player") then
		error("ShowRewardedVideoAdAsync expects a Player", 2)
	end
	if type(reward) ~= "table" or type(reward.DevProductId) ~= "number" then
		error("ShowRewardedVideoAdAsync expects an AdReward", 2)
	end
	if placementId ~= nil and (type(placementId) ~= "number" or placementId <= 0) then
		error("ShowRewardedVideoAdAsync: invalid placement id " .. tostring(placementId), 2)
	end
	if Runtime.AdShowError then
		error(Runtime.AdShowError, 2)
	end
	local productId: number = reward.DevProductId
	table.insert(Runtime.AdShows, { Time = now, Player = player, ProductId = productId, PlacementId = placementId })
	-- A player who leaves closes the video then.
	local game = Runtime.Game()
	local players = game:GetService("Players")
	local ends = now + Runtime.AdSeconds
	while now < ends do
		taskLib.wait(math.min(0.05, ends - now))
		if player.Parent ~= players then
			return Enum.ShowAdResult.ShowInterrupted
		end
	end
	local result = (Enum.ShowAdResult :: any)[Runtime.AdResult]
	local rewarded = if Runtime.AdRewarded ~= nil then Runtime.AdRewarded else result == Enum.ShowAdResult.ShowCompleted
	if rewarded then
		adRewardCount += 1
		local purchaseId = "ad-reward-" .. adRewardCount
		local userId = player.UserId
		local answered = false
		local thread = newThread(function()
			local process = getCallback(game:GetService("MarketplaceService"), "ProcessReceipt")
			local decision = if process
				then process({
					PlayerId = userId,
					ProductId = productId,
					PurchaseId = purchaseId,
					CurrencySpent = 0,
					CurrencyType = Enum.CurrencyType.Robux,
					PlaceIdWherePurchased = 0,
					ProductPurchaseChannel = Enum.ProductPurchaseChannel.AdReward,
				})
				else nil
			table.insert(Runtime.AdReceipts, {
				Time = now,
				UserId = userId,
				ProductId = productId,
				PurchaseId = purchaseId,
				Decision = decision,
			})
			answered = true
		end, serverContext)
		if Runtime.AdReceiptFirst then
			taskLib.spawn(thread)
			local deadline = now + 60
			while not answered and now < deadline do
				taskLib.wait(0.05)
			end
		else
			taskLib.defer(thread)
		end
	end
	return result
end)

roblox.implementMethod("GroupService", "PromptJoinAsync", function(_service, groupId)
	requireKind("client", "PromptJoinAsync")
	table.insert(Runtime.Prompts, { Kind = "JoinGroup", Player = (Runtime.Current :: Context).Player, Id = groupId })
	return (Enum.GroupMembershipStatus :: any)[Runtime.PromptJoinStatus]
end)

---------------------------------------------------------------------------
-- Other services
---------------------------------------------------------------------------

defineEvent("DataModel", "Loaded")
defineEvent("DataModel", "Close")
local closeCallbacks: { (...any) -> () } = {}

roblox.implementMethod("DataModel", "BindToClose", function(_game, fn)
	requireKind("server", "BindToClose")
	table.insert(closeCallbacks, fn)
end)
roblox.implementMethod("DataModel", "IsLoaded", function()
	return true
end)

local runService = {
	Heartbeat = Signal.new("Heartbeat"),
	Stepped = Signal.new("Stepped"),
	RenderStepped = Signal.new("RenderStepped"),
	PreSimulation = Signal.new("PreSimulation"),
	PostSimulation = Signal.new("PostSimulation"),
	PreRender = Signal.new("PreRender"),
}
runService.RenderStepped.ClientOnly = true
runService.PreRender.ClientOnly = true
local renderBindings: { [string]: any } = {}

for name, signal in runService do
	roblox.implementProperty("RunService", name, function()
		return signal
	end)
end
roblox.implementMethod("RunService", "IsStudio", function()
	return Runtime.IsStudio
end)
roblox.implementMethod("RunService", "IsServer", function()
	return contextKind() ~= "client"
end)
roblox.implementMethod("RunService", "IsClient", function()
	return contextKind() == "client"
end)
roblox.implementMethod("RunService", "IsRunning", function()
	return true
end)
roblox.implementMethod("RunService", "IsRunMode", function()
	return false
end)
roblox.implementMethod("RunService", "BindToRenderStep", function(_rs, name, _priority, fn)
	renderBindings[name] = runService.RenderStepped:Connect(fn)
end)
roblox.implementMethod("RunService", "UnbindFromRenderStep", function(_rs, name)
	local conn = renderBindings[name]
	if conn then
		conn:Disconnect()
		renderBindings[name] = nil
	end
end)

roblox.implementMethod("HttpService", "GenerateGUID", function(_service, wrap)
	local hex = string.gsub("xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx", "[xy]", function(c)
		local v = if c == "x" then math.random(0, 15) else math.random(8, 11)
		return string.format("%X", v)
	end)
	return if wrap == false then hex else "{" .. hex .. "}"
end)
roblox.implementMethod("HttpService", "JSONEncode", function(_service, value)
	return serde.encode("json", value)
end)
roblox.implementMethod("HttpService", "JSONDecode", function(_service, text)
	return serde.decode("json", text)
end)

roblox.implementMethod("SoundService", "PlayLocalSound", function(_service, sound)
	if typeof(sound) ~= "Instance" or not sound:IsA("Sound") then
		error("PlayLocalSound expects a Sound", 2)
	end
	table.insert(Runtime.SoundsPlayed, sound.Name)
end)

defineEvent("Sound", "Ended")
defineEvent("Sound", "Loaded")
defineEvent("Sound", "Played")
defineEvent("Sound", "Stopped")
roblox.implementMethod("Sound", "Play", function(sound)
	sound.IsPlaying = true
	sound.IsPaused = false
	table.insert(Runtime.SoundsPlayed, sound.Name)
end)
roblox.implementMethod("Sound", "Stop", function(sound)
	sound.IsPlaying = false
	sound.IsPaused = true
end)
roblox.implementMethod("Sound", "Pause", function(sound)
	sound.IsPlaying = false
	sound.IsPaused = true
end)
roblox.implementMethod("Sound", "Resume", function(sound)
	sound.IsPlaying = true
	sound.IsPaused = false
end)

roblox.implementMethod("ParticleEmitter", "Emit", function(_emitter, count)
	if count ~= nil and type(count) ~= "number" then
		error("Emit expects a number", 2)
	end
end)
roblox.implementMethod("ParticleEmitter", "Clear", function() end)

roblox.implementMethod("Debris", "AddItem", function(_debris, item, lifetime)
	taskLib.delay(lifetime or 10, function()
		pcall(function()
			item:Destroy()
		end)
	end)
end)

-- Which of Roblox's own interface pieces are switched off (by name), and
-- every change asked for, in order.
Runtime.CoreGuiOff = {} :: { [string]: boolean }
Runtime.CoreGuiCalls = {} :: { { Type: string, Enabled: boolean } }
roblox.implementMethod("StarterGui", "SetCoreGuiEnabled", function(_service, coreType: any, enabled: boolean)
	Runtime.CoreGuiOff[coreType.Name] = if enabled then nil else true
	table.insert(Runtime.CoreGuiCalls, { Type = coreType.Name, Enabled = enabled })
end)
roblox.implementMethod("StarterGui", "GetCoreGuiEnabled", function(_service, coreType: any)
	return Runtime.CoreGuiOff[coreType.Name] ~= true
end)
roblox.implementMethod("StarterGui", "SetCore", function() end)
roblox.implementMethod("StarterGui", "GetCore", function()
	return nil
end)

-- Device: a computer by default; Runtime.TouchDevice = true (set before Load)
-- makes it a phone or tablet (touch screen, no keyboard). Runtime.DisplaySize
-- (an Enum.DisplaySize, set before Load) is what GuiService.ViewportDisplaySize
-- reports.
Runtime.TouchDevice = false
Runtime.DisplaySize = nil :: any

roblox.implementMethod("GuiService", "GetGuiInset", function()
	return Vector2.new(0, 58), Vector2.zero
end)
roblox.implementMethod("GuiService", "IsTenFootInterface", function()
	return false
end)

-- Roblox's Text Size setting, GuiService.PreferredTextSize: 1 (Medium, the
-- default) to 4 (Largest). Lune cannot read or set that property, so the
-- stand-in keeps it in an attribute of the same name on GuiService, which
-- Components reads when the property fails. Roblox does not document how much
-- bigger each step draws text; these factors are ASSUMPTIONS (Large 1.15x,
-- Larger 1.3x, Largest 1.5x), applied to what GetTextSize measures.
local TEXT_SIZE_FACTOR = { 1, 1.15, 1.3, 1.5 }
Runtime.PreferredTextSize = 1

function Runtime.SetPreferredTextSize(level: number)
	Runtime.PreferredTextSize = level
	Runtime.Game():GetService("GuiService"):SetAttribute("PreferredTextSize", if level == 1 then nil else level)
end

-- Rough text metrics (a glyph is about half as wide as the text is tall).
roblox.implementMethod("TextService", "GetTextSize", function(_service, text: string, size: number, _font, frame)
	size *= TEXT_SIZE_FACTOR[Runtime.PreferredTextSize] or 1
	local width, lines = 0, 0
	for line in string.gmatch(text .. "\n", "([^\n]*)\n") do
		local w = (utf8.len(line) or #line) * size * 0.5
		local wraps = if frame.X > 0 then math.max(1, math.ceil(w / frame.X)) else 1
		lines += wraps
		width = math.max(width, math.min(w, frame.X))
	end
	return Vector2.new(width, lines * size)
end)

for _, name in { "Activated", "MouseButton1Click", "MouseButton1Down", "MouseButton1Up", "MouseButton2Click" } do
	defineEvent("GuiButton", name)
end
for _, name in { "MouseEnter", "MouseLeave", "MouseMoved", "InputBegan", "InputChanged", "InputEnded" } do
	defineEvent("GuiObject", name)
end
defineEvent("TextBox", "FocusLost")
defineEvent("TextBox", "Focused")
roblox.implementMethod("TextBox", "CaptureFocus", function() end)
roblox.implementMethod("TextBox", "ReleaseFocus", function() end)

-- Simulates a tap/click on a GUI button.
function Runtime.Click(button: any)
	local player = Runtime.ClientPlayer
	local filter = function(ctx)
		return ctx ~= nil and ctx.Kind == "client" and (player == nil or ctx.Player == player)
	end
	getEvent(button, "MouseButton1Down"):FireFiltered(filter)
	getEvent(button, "MouseButton1Up"):FireFiltered(filter)
	getEvent(button, "Activated"):FireFiltered(filter)
	getEvent(button, "MouseButton1Click"):FireFiltered(filter)
end

---------------------------------------------------------------------------
-- Scripts
---------------------------------------------------------------------------

local outputPrefix = { server = "S", client = "C" }

local function formatArgs(...): string
	local parts = {}
	for i = 1, select("#", ...) do
		table.insert(parts, tostring((select(i, ...))))
	end
	return table.concat(parts, " ")
end

local makeEnv: (any, Context) -> { [string]: any }

local function requireModule(ctx: Context, module: any): any
	if typeof(module) ~= "Instance" or not module:IsA("ModuleScript") then
		error("Attempted to call require with invalid argument(s).", 3)
	end
	local entry = ctx.Modules[module]
	if entry then
		if entry.Loading then
			if entry.Thread == coroutine.running() then
				error("Requested module was required recursively: " .. module:GetFullName(), 3)
			end
			yieldUntil(function()
				return not entry.Loading
			end)
		end
		if entry.Failed then
			error("Requested module experienced an error while loading: " .. module:GetFullName(), 3)
		end
		return entry.Value
	end
	entry = { Loading = true, Thread = coroutine.running(), Value = nil, Failed = false }
	ctx.Modules[module] = entry
	local ok, result = pcall(function()
		local chunk = luau.load(module.Source, {
			debugName = module:GetFullName(),
			environment = makeEnv(module, ctx),
		})
		local results = table.pack(chunk())
		if results.n ~= 1 then
			error("Module code did not return exactly one value: " .. module:GetFullName(), 0)
		end
		return results[1]
	end)
	entry.Loading = false
	if not ok then
		entry.Failed = true
		error(result, 0)
	end
	entry.Value = result
	return result
end

local osLib = setmetatable({
	time = function(t: any?): number
		if t ~= nil then
			return os.time(t)
		end
		return math.floor(Runtime.Epoch + now)
	end,
	clock = function(): number
		return now
	end,
	date = function(format: string?, t: number?): any
		return os.date(format, t or math.floor(Runtime.Epoch + now))
	end,
}, { __index = os })

makeEnv = function(scriptInstance: any, ctx: Context): { [string]: any }
	local workspace = game:GetService("Workspace")
	return {
		script = scriptInstance,
		game = game,
		workspace = workspace,
		Workspace = workspace,
		require = function(module)
			return requireModule(ctx, module)
		end,
		task = taskLib,
		wait = taskLib.wait,
		delay = taskLib.delay,
		spawn = function(f)
			taskLib.defer(f)
		end,
		tick = function()
			return Runtime.Epoch + now
		end,
		time = function()
			return now
		end,
		elapsedTime = function()
			return now
		end,
		os = osLib,
		print = function(...)
			record(Runtime.Output, "[" .. outputPrefix[ctx.Kind] .. "] " .. formatArgs(...), ctx.Name)
		end,
		warn = function(...)
			record(Runtime.Warnings, "[" .. ctx.Name .. "] " .. formatArgs(...), "WARN")
		end,
		Instance = InstanceLib,
		Enum = Enum,
		TweenInfo = TweenInfoLib,
		Random = RandomLib,
		Vector3 = roblox.Vector3,
		Vector2 = roblox.Vector2,
		CFrame = roblox.CFrame,
		Color3 = roblox.Color3,
		UDim = roblox.UDim,
		UDim2 = roblox.UDim2,
		ColorSequence = roblox.ColorSequence,
		ColorSequenceKeypoint = roblox.ColorSequenceKeypoint,
		NumberSequence = roblox.NumberSequence,
		NumberSequenceKeypoint = roblox.NumberSequenceKeypoint,
		NumberRange = roblox.NumberRange,
		BrickColor = roblox.BrickColor,
		Rect = roblox.Rect,
		Ray = roblox.Ray,
		Region3 = roblox.Region3,
		Font = roblox.Font,
		PhysicalProperties = roblox.PhysicalProperties,
		Faces = roblox.Faces,
		Axes = roblox.Axes,
		shared = ctx.Shared,
		_G = ctx.Shared,
	}
end

local function runScript(scriptInstance: any, ctx: Context)
	local chunk = luau.load(scriptInstance.Source, {
		debugName = scriptInstance:GetFullName(),
		environment = makeEnv(scriptInstance, ctx),
	})
	taskLib.spawn(newThread(chunk, ctx))
end

-- Returns a module as the given context sees it (e.g. to tweak Config in tests).
function Runtime.Require(module: any, ctx: Context?): any
	local context = ctx or serverContext
	local result
	local thread = newThread(function()
		result = requireModule(context, module)
	end, context)
	resume(thread)
	assert(coroutine.status(thread) == "dead", "module yielded while loading; use Runtime.Await")
	return result
end

---------------------------------------------------------------------------
-- Driving the clock
---------------------------------------------------------------------------

local nextFrame = 0

-- Roblox's default camera stays with the local player's character, and the
-- client only animates what is near the camera. A test that places the camera
-- itself turns this off.
Runtime.CameraFollowsPlayer = true

local function followPlayer()
	local player = Runtime.ClientPlayer
	if not Runtime.CameraFollowsPlayer or not player then
		return
	end
	pcall(function()
		local camera = game:GetService("Workspace").CurrentCamera
		local character = player.Character
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if camera and root then
			camera.CFrame = CFrame.new(root.CFrame.Position + Vector3.new(0, 8, 14))
		end
	end)
end

local function runFrame(dt: number)
	frameCount += 1
	followPlayer()
	syncFresh()
	syncScreenGuis()
	pollWatchers()
	runService.Stepped:Fire(now, dt)
	runService.PreSimulation:Fire(dt)
	runService.PostSimulation:Fire(dt)
	runService.Heartbeat:Fire(dt)
	runService.PreRender:Fire(dt)
	runService.RenderStepped:Fire(dt)
end

local function popDue(limit: number): Entry?
	local bestIndex, best = nil, nil
	for i, e in queue do
		if e.At <= limit and (best == nil or e.At < best.At or (e.At == best.At and e.Seq < best.Seq)) then
			best, bestIndex = e, i
		end
	end
	if bestIndex then
		table.remove(queue, bestIndex)
	end
	return best
end

-- Advances virtual time, running everything that was scheduled. frameTime
-- (optional) uses coarser frames for long idle stretches.
function Runtime.Advance(seconds: number, frameTime: number?)
	local savedFrameTime = Runtime.FrameTime
	if frameTime then
		Runtime.FrameTime = frameTime
	end
	local target = now + seconds
	while true do
		local nextEntryAt = math.huge
		for _, e in queue do
			if e.At < nextEntryAt then
				nextEntryAt = e.At
			end
		end
		if nextFrame <= target and nextFrame <= nextEntryAt then
			now = math.max(now, nextFrame)
			runFrame(Runtime.FrameTime)
			nextFrame = now + Runtime.FrameTime
		elseif nextEntryAt <= target then
			local e = popDue(target) :: Entry
			now = math.max(now, e.At)
			resume(e.Thread, table.unpack(e.Args, 1, e.Args.n))
		else
			break
		end
	end
	now = target
	Runtime.FrameTime = savedFrameTime
end

-- Advances until condition() is true. Returns false on timeout.
function Runtime.AdvanceUntil(condition: () -> boolean, timeout: number, step: number?): boolean
	local deadline = now + timeout
	while now < deadline do
		if condition() then
			return true
		end
		Runtime.Advance(math.min(step or 0.1, deadline - now))
	end
	return condition()
end

-- Starts fn in the server (or another) context without waiting for it. The
-- handle's Done turns true when fn finishes; Results then holds pcall's results.
function Runtime.Spawn(fn: (...any) -> ...any, ctx: Context?): { Done: boolean, Results: any }
	local handle = { Done = false, Results = nil :: any }
	local thread = newThread(function()
		handle.Results = table.pack(pcall(fn))
		handle.Done = true
	end, ctx or serverContext)
	resume(thread)
	return handle
end

-- Runs fn in the server (or another) context and returns its results once done.
function Runtime.Await(fn: (...any) -> ...any, timeout: number?, ctx: Context?): ...any
	local done, results = false, nil :: any
	local thread = newThread(function()
		results = table.pack(pcall(fn))
		done = true
	end, ctx or serverContext)
	resume(thread)
	if not done then
		Runtime.AdvanceUntil(function()
			return done
		end, timeout or 60)
	end
	if not done then
		error("Await timed out", 2)
	end
	if not results[1] then
		error(results[2], 2)
	end
	return table.unpack(results, 2, results.n)
end

---------------------------------------------------------------------------
-- Starting the game
---------------------------------------------------------------------------

function Runtime.Load(placePath: string)
	game = roblox.deserializePlace(fs.readFile(placePath))
	game.JobId = if Runtime.IsStudio then "" else "00000000-test-job"
	pcall(function()
		game.PlaceId = 0
	end)
	local workspace = game:GetService("Workspace")
	local camera = workspace.CurrentCamera
	if camera then
		camera.ViewportSize = Runtime.ViewportSize
	end
	local input = game:GetService("UserInputService")
	input.TouchEnabled = Runtime.TouchDevice
	input.KeyboardEnabled = not Runtime.TouchDevice
	input.MouseEnabled = not Runtime.TouchDevice
	input.PreferredInput = if Runtime.TouchDevice
		then Enum.PreferredInput.Touch
		else Enum.PreferredInput.KeyboardAndMouse
	if Runtime.DisplaySize then
		game:GetService("GuiService").ViewportDisplaySize = Runtime.DisplaySize
	end
	for _, d in game:GetDescendants() do
		prime(d)
	end
	syncTree(workspace) -- (after prime, which puts an Attachment's WorldPosition at zero)
	return game
end

function Runtime.StartServer()
	for _, d in game:GetService("ServerScriptService"):GetDescendants() do
		if d:IsA("Script") and not d.Disabled then
			runScript(d, serverContext)
		end
	end
	for _, d in game:GetService("Workspace"):GetDescendants() do
		if d:IsA("Script") and not d:IsA("LocalScript") and not d.Disabled then
			runScript(d, serverContext)
		end
	end
end

function Runtime.StartClient(player: any): Context
	local ctx = newContext("Client:" .. player.Name, "client", player)
	Runtime.Clients[player] = ctx
	Runtime.ClientPlayer = player
	local players = game:GetService("Players")
	players.LocalPlayer = player
	local playerScripts = player:FindFirstChild("PlayerScripts")
	if not playerScripts then
		playerScripts = RInstance.new("PlayerScripts")
		playerScripts.Parent = player
	end
	local starter = game:GetService("StarterPlayer"):FindFirstChild("StarterPlayerScripts")
	if starter then
		for _, child in starter:GetChildren() do
			child:Clone().Parent = playerScripts
		end
	end
	local starterGui = game:GetService("StarterGui")
	for _, child in starterGui:GetChildren() do
		child:Clone().Parent = player:FindFirstChild("PlayerGui")
	end
	for _, d in playerScripts:GetDescendants() do
		if d:IsA("LocalScript") and not d.Disabled then
			runScript(d, ctx)
		end
	end
	return ctx
end

-- Shuts the server down like Roblox does: everyone leaves, then BindToClose
-- runs. With closeFirst, BindToClose starts while everyone is still in the
-- game (Roblox doesn't say which comes first). With playersStay, nobody is
-- removed at all: BindToClose runs to its end with everyone still present.
function Runtime.Shutdown(maxSeconds: number?, closeFirst: boolean?, playersStay: boolean?): boolean
	local players = game:GetService("Players")
	local function everyoneLeaves()
		if playersStay then
			return
		end
		for _, player in players:GetPlayers() do
			Runtime.RemovePlayer(player)
		end
	end
	if not closeFirst then
		everyoneLeaves()
	end
	local pending = #closeCallbacks
	for _, fn in closeCallbacks do
		taskLib.spawn(newThread(function()
			fn()
			pending -= 1
		end, serverContext))
	end
	if closeFirst then
		everyoneLeaves()
	end
	return Runtime.AdvanceUntil(function()
		return pending <= 0
	end, maxSeconds or 30)
end

function Runtime.Stats(): string
	return string.format("virtual time %.1fs, %d frames, %d DataStore requests", now, frameCount, DataStores.Requests)
end

return Runtime
