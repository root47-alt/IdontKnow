--!strict
--[[
	DataService
	===========
	Loads and saves player progress with session locking, so a player who hops
	between servers can never have two copies of their save open at once (the
	classic way tycoon progress gets duplicated or wiped).

	Saved value format:
	{ Data = PlayerData, Lock = { JobId, Session, Time }?, ReleasedBy = Session? }
	ReleasedBy names the session that gave the save back last. Roblox can
	report a failed write that did land, so a session whose release "failed"
	may find the lock already gone: the marker tells it the save is still its
	own (any load by anyone else removes the marker).

	Every play session gets its own Session id, so even a player who rejoins
	the same server cannot have an old and a new copy fighting each other.

	One gap remains: the marker is not a lock. If a leave-save lands with a
	lost answer, the player rejoins this server during an outage (and is
	carried over), then moves to another server before any save lands, that
	server opens the save as soon as the store answers, and what was played
	here in between is lost. The carried-over session saves every few seconds
	to keep that window short.

	On a live server a save that cannot be loaded means the player is asked to
	rejoin (playing on a blank save would look like a wipe). A save written by
	a newer version of the game is never opened or written by this one (an
	older server would strip what the newer one added). A leave-save that
	cannot be written is kept and retried for as long as the server lives, so
	a long DataStore outage does not lose the progress of players who left
	during it. In Studio without
	"Enable Studio Access to API Services" the game still runs; progress just
	is not saved (players are told so).
]]

local DataStoreService = game:GetService("DataStoreService")
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Logic = require(Shared:WaitForChild("Logic"))
local Net = require(Shared:WaitForChild("Net"))

type PlayerData = Logic.PlayerData

type Profile = {
	Player: Player,
	Key: string,
	Session: string,
	Data: PlayerData,
	Persistent: boolean,
	Saving: boolean,
	Releasing: boolean,
	-- True once the leave callbacks have run: Data is what the leave-save writes.
	Final: boolean,
	Released: boolean,
	-- When the player left. The leave-save may land minutes later (a DataStore
	-- outage), and the time away still counts from here.
	LeftAt: number?,
	-- True for a session carried over from a stuck leave-save until its first
	-- save lands: until then its data exists on this server only.
	CarriedOver: boolean,
	-- True once the player has been told that a save failed, until one lands.
	SaveWarned: boolean,
	LastSeenAtLoad: number,
	LoadedAt: number,
	-- False until the save is handed to the game. A session that never
	-- started (the player left while it loaded) leaves LastSeen alone, so the
	-- next session still pays the whole time away.
	Started: boolean,
}

local DataService = {}

local IS_STUDIO = RunService:IsStudio()

-- Seconds to wait before each quick attempt to save a leaving player (about a minute in total).
local RELEASE_DELAYS = { 0, 3, 6, 10, 15, 25 }
-- After the quick attempts the save is kept in memory and tried again this
-- often until it works (DataStore outages can last many minutes).
local SLOW_RETRY_SECONDS = 30
-- A session carried over from a stuck leave-save may have no lock in the
-- store (see the header), so nothing makes another server wait for it. It
-- tries to take its lock back this often, and its own leave-save is tried
-- this often for the first minute, to get in before another server's load.
local CARRIED_SAVE_SECONDS = 5
local CARRIED_RELEASE_DELAYS = { 0 }
for _ = 1, 20 do
	table.insert(CARRIED_RELEASE_DELAYS, 3)
end
-- Tries to give back a lock that a failed load may have written after all.
local LOAD_UNDO_DELAYS = { 0, 3, 6 }
-- How long a joining player waits for a save that is still open on another
-- server before taking it over. Only lock checks that got an answer count, so
-- once an outage both servers share is over, the old server gets at least two
-- slow retries (SLOW_RETRY_SECONDS apart) to write its leave-save first. A
-- server whose own requests keep failing while the store answers others is
-- still taken over after this long: its leave-save is then dropped.
local LOCK_WAIT_SECONDS = 70
-- How long BindToClose waits for saves and for loads still in flight (Roblox
-- allows 30 seconds).
local CLOSE_SECONDS = 25

local KICK_LOAD_FAILED = "We could not load your save right now. Please rejoin in a minute!"
-- (Roblox can send a rejoining player to the same old server again. It
-- can't be steered from here; old servers go away when the developer
-- restarts them after an update, see LAUNCH_CHECKLIST.md.)
local KICK_OLD_SERVER =
	"The game was just updated and this server is still the old version. Your progress is safe! Please rejoin. If you see this again, wait a minute and try once more."

local profiles: { [Player]: Profile } = {}
local loading: { [Player]: boolean } = {}
-- Saves this server is still loading, by key. A rejoining player waits for
-- these so two loads of one save never race each other.
local busyKeys: { [string]: number } = {}
-- Leave-saves not written yet, by key. A player who rejoins this server while
-- theirs is here carries on from it: the copy in the DataStore is older.
local leaving: { [string]: Profile } = {}
-- True once the server is shutting down: saves that finish loading from then
-- on are given straight back.
local closing = false
-- Requests still running that give back locks of loads that were given up.
-- BindToClose waits for them.
local loadUndos = 0
local loadedCallbacks: { (Player, PlayerData, boolean) -> () } = {}
local releasingCallbacks: { (Player, PlayerData) -> () } = {}
local afterReleasingCallbacks: { (Player, PlayerData) -> () } = {}

local jobId = if IS_STUDIO or game.JobId == "" then "studio-" .. HttpService:GenerateGUID(false) else game.JobId

local store: DataStore? = nil
local storeWorking = true

-- Studio refuses DataStore requests unless API access is turned on.
local function isStudioAccessError(message: string): boolean
	local lower = string.lower(message)
	return string.find(lower, "403", 1, true) ~= nil
		or string.find(lower, "studio", 1, true) ~= nil
		or string.find(lower, "publish", 1, true) ~= nil
		or string.find(lower, "not allowed", 1, true) ~= nil
end

local function getStore(): DataStore?
	if store or not storeWorking then
		return store
	end
	local ok, result = pcall(function()
		return DataStoreService:GetDataStore(Config.DataStoreName)
	end)
	if ok then
		store = result
	else
		warn("[DataService] DataStores unavailable:", result)
		if IS_STUDIO then
			storeWorking = false
		end
	end
	return store
end

local function keyFor(player: Player): string
	return "Player_" .. tostring(player.UserId)
end

local function markBusy(key: string, delta: number)
	local count = (busyKeys[key] or 0) + delta
	busyKeys[key] = if count > 0 then count else nil
end

-- No DataStore at all: Studio plays on without saving; a live server returns
-- nothing so the player is asked to rejoin (a blank save would look like a wipe).
local function noStore(): (PlayerData?, boolean, number, boolean)
	if IS_STUDIO then
		return Logic.Reconcile(nil, os.time()), false, 0, false
	end
	return nil, false, 0, false
end

-- A load that is given up after a failed request may have written its lock
-- all the same (Roblox can report a failed write that landed). Nobody would
-- ever give that lock back, and the player's next server would wait for it.
-- So ask the store, without holding the caller up: if the lock is this
-- load's, release it. Anything else in the store is left alone.
local function undoLoad(key: string, session: string)
	loadUndos += 1
	task.spawn(function()
		for _, delay in LOAD_UNDO_DELAYS do
			if delay > 0 then
				task.wait(delay)
			end
			local ds = getStore()
			if not ds then
				break
			end
			local ok = pcall(function()
				ds:UpdateAsync(key, function(saved: any)
					local lock = if type(saved) == "table" then saved.Lock else nil
					if type(lock) ~= "table" or lock.Session ~= session then
						return nil
					end
					return { Data = saved.Data, ReleasedBy = session }
				end)
			end)
			if ok then
				break
			end
		end
		loadUndos -= 1
	end)
end

-- Returns: data (or nil), persistent?, the LastSeen time stored in the save,
-- and (without data) true when the save belongs to a newer version of the game.
local function loadAsync(player: Player, key: string, session: string): (PlayerData?, boolean, number, boolean)
	if not getStore() then
		return noStore()
	end
	local maxFailures = Config.Data.LoadRetries
	local failures = 0
	local lockTries = 0
	local lockWaited = 0
	local toldWaiting = false
	-- Every try uses the same session id, so a lock written by a try whose
	-- answer was lost can be recognised and given back.
	local function giveUp(): (PlayerData?, boolean, number, boolean)
		if failures > 0 then
			undoLoad(key, session)
		end
		return nil, false, 0, false
	end
	while true do
		local ds = getStore()
		if not ds then
			return noStore()
		end
		local loaded: PlayerData? = nil
		local lastSeen = 0
		local lockedElsewhere = false
		local tooNew = false
		local steal = lockWaited >= LOCK_WAIT_SECONDS
		local ok, err = pcall(function()
			ds:UpdateAsync(key, function(saved: any)
				-- UpdateAsync may run this more than once: start clean every time.
				loaded = nil
				lockedElsewhere = false
				tooNew = false
				local now = os.time()
				if type(saved) == "table" and Logic.IsNewerSave(saved.Data) then
					-- Written by a newer version of the game. Opening it here would
					-- strip everything this version doesn't know, so leave it alone
					-- (returning nil writes nothing, not even a lock).
					tooNew = true
					return nil
				end
				if type(saved) == "table" and type(saved.Lock) == "table" and not steal then
					local lock = saved.Lock
					local recent = type(lock.Time) == "number" and now - lock.Time < Config.Data.SessionLockSeconds
					if recent and lock.JobId ~= jobId then
						lockedElsewhere = true
						return nil
					end
				end
				local data = Logic.Reconcile(if type(saved) == "table" then saved.Data else nil, now)
				loaded = data
				lastSeen = data.LastSeen
				return { Data = data, Lock = { JobId = jobId, Session = session, Time = now } }
			end)
		end)
		if ok and loaded then
			return loaded, true, lastSeen, false
		end
		if ok and tooNew then
			warn(
				"[DataService] " .. player.Name .. "'s save is from a newer version of the game. It was left untouched."
			)
			return nil, false, 0, true
		end
		if not ok then
			failures += 1
			local message = tostring(err)
			warn(string.format("[DataService] Load attempt %d for %s failed: %s", failures, player.Name, message))
			if IS_STUDIO and isStudioAccessError(message) then
				storeWorking = false
				store = nil
				return Logic.Reconcile(nil, os.time()), false, 0, false
			end
			if failures >= maxFailures then
				break
			end
		end
		if closing or player.Parent ~= Players then
			return giveUp()
		end
		if lockedElsewhere and not toldWaiting then
			toldWaiting = true
			Net.Event("Notify"):FireClient(player, "Loading your save... it was still open in another server.", "info")
		end
		-- Either the request failed or the save is still open on another
		-- server (usually because the player just switched servers).
		local delay = 2 * failures
		if ok then
			lockTries += 1
			delay = math.min(4 + lockTries * 2, 12)
			lockWaited += delay
		end
		task.wait(delay)
		if closing or player.Parent ~= Players then
			return giveUp()
		end
	end
	if IS_STUDIO then
		warn("[DataService] Could not load " .. player.Name .. "'s save in Studio, playing without saving.")
		undoLoad(key, session)
		return Logic.Reconcile(nil, os.time()), false, 0, false
	end
	return giveUp()
end

-- Writes the save. With release = true the session lock is given up too.
-- Returns: saved?, and (when not saved) true if the request itself failed, so
-- nothing is known about the save in the store.
local function saveAsync(profile: Profile, release: boolean): (boolean, boolean)
	if not profile.Persistent then
		if release then
			profile.Released = true
		end
		return true, false
	end
	local ds = getStore()
	if not ds then
		return false, true
	end
	while profile.Saving do
		task.wait(0.1)
	end
	if profile.Released then
		return false, false
	end
	profile.Saving = true
	if profile.Started then
		profile.Data.LastSeen = profile.LeftAt or os.time()
	end
	local lockLost = false
	local ok, err = pcall(function()
		ds:UpdateAsync(profile.Key, function(saved: any)
			lockLost = false
			local lock = if type(saved) == "table" then saved.Lock else nil
			local owned = type(lock) == "table" and lock.Session == profile.Session
			if not owned and lock == nil and type(saved) == "table" and saved.ReleasedBy == profile.Session then
				-- An earlier release of this session landed although its request
				-- failed, and nobody has opened the save since: it is still ours.
				owned = true
			end
			if not owned then
				-- Another session (on this server or another) owns the save now.
				lockLost = true
				return nil
			end
			if release then
				return { Data = profile.Data, ReleasedBy = profile.Session }
			end
			return { Data = profile.Data, Lock = { JobId = jobId, Session = profile.Session, Time = os.time() } }
		end)
	end)
	profile.Saving = false
	if not ok then
		warn(string.format("[DataService] Save for %s failed: %s", profile.Player.Name, tostring(err)))
		-- Say so, once: a player who knows can stay a little longer instead
		-- of leaving right after something they care about.
		if not release and not profile.SaveWarned and profile.Started and profile.Player.Parent == Players then
			profile.SaveWarned = true
			Net.Event("Notify"):FireClient(
				profile.Player,
				"Your progress couldn't be saved just now. The game keeps trying. You'll get a message when it is saved.",
				"error"
			)
		end
		return false, true
	end
	if lockLost then
		profile.Released = true
		warn("[DataService] Session for " .. profile.Player.Name .. " was taken over by another server.")
		if profile.Player.Parent == Players then
			profile.Player:Kick("Your save was opened on another server. Please rejoin!")
		end
		return false, false
	end
	profile.CarriedOver = false
	if profile.SaveWarned then
		profile.SaveWarned = false
		if not release and profile.Player.Parent == Players then
			Net.Event("Notify"):FireClient(profile.Player, "Your progress is saved again. All safe!", "success")
		end
	end
	if release then
		profile.Released = true
	end
	return true, false
end

-- Saves a leaving player and gives the save back. A save that cannot be
-- written is never dropped: after about a minute of quick tries it is tried
-- again every SLOW_RETRY_SECONDS until it works, the lock is lost to another
-- server, or the player rejoins this server and carries on from it.
local function releaseAsync(profile: Profile)
	if profile.Releasing then
		while not profile.Released and profile.Releasing do
			task.wait(0.2)
		end
		return
	end
	profile.Releasing = true
	profile.LeftAt = os.time()
	leaving[profile.Key] = profile
	for _, callback in releasingCallbacks do
		local ok, err = pcall(callback, profile.Player, profile.Data)
		if not ok then
			warn("[DataService] Releasing callback error:", err)
		end
	end
	for _, callback in afterReleasingCallbacks do
		local ok, err = pcall(callback, profile.Player, profile.Data)
		if not ok then
			warn("[DataService] AfterReleasing callback error:", err)
		end
	end
	profile.Final = true
	for _, delay in if profile.CarriedOver then CARRIED_RELEASE_DELAYS else RELEASE_DELAYS do
		if delay > 0 then
			task.wait(delay)
		end
		if profile.Released or saveAsync(profile, true) then
			break
		end
	end
	if profiles[profile.Player] == profile then
		profiles[profile.Player] = nil
	end
	if not profile.Released then
		warn("[DataService] Could not save " .. profile.Player.Name .. " yet. Still trying.")
		while not profile.Released do
			task.wait(SLOW_RETRY_SECONDS)
			if profile.Released or saveAsync(profile, true) then
				break
			end
		end
	end
	profile.Releasing = false
	if leaving[profile.Key] == profile then
		leaving[profile.Key] = nil
	end
end

-- The player came back to this server while their leave-save is stuck and the
-- DataStore does not answer: the new session carries on from the data in
-- memory (the DataStore copy is older). It keeps the old session's id, so its
-- saves are accepted only while the store still shows that session's lock or
-- its release marker. If another server opened the save meanwhile, the first
-- save that gets an answer finds out and the player is asked to rejoin.
local function adopt(old: Profile): (PlayerData, string, number)
	-- Retire the old profile: its retry loop stops and it never writes again.
	old.Released = true
	if old.Started and old.LeftAt then
		old.Data.LastSeen = old.LeftAt
	end
	if leaving[old.Key] == old then
		leaving[old.Key] = nil
	end
	-- Reconcile hands back a fresh copy, exactly what a load would have given.
	return Logic.Reconcile(old.Data, os.time()), old.Session, old.Data.LastSeen
end

local function onPlayerAdded(player: Player)
	if profiles[player] or loading[player] then
		return
	end
	loading[player] = true
	local key = keyFor(player)
	local session = HttpService:GenerateGUID(false)
	local data: PlayerData? = nil
	local persistent, lastSeen, tooNew = false, 0, false
	-- Rejoined this same server? Settle the previous session first. Its
	-- leave-save is tried again right now: if the store answers, the save has
	-- landed or belongs to someone else, and is loaded from the store as
	-- usual. Only when the store cannot be reached is the session carried over.
	local carriedOver = false
	local waited = 0
	while player.Parent == Players and not closing do
		local old: Profile? = leaving[key]
		if old and old.Released then
			leaving[key] = nil
			old = nil
		end
		if old then
			if old.Final and not old.Saving then
				local _, unreachable = saveAsync(old, true)
				if unreachable and not old.Released and player.Parent == Players and not closing then
					data, session, lastSeen = adopt(old)
					persistent = true
					carriedOver = true
					break
				end
			end
		elseif not busyKeys[key] or waited >= 75 then
			break
		end
		task.wait(0.2)
		waited += 0.2
	end
	if player.Parent ~= Players or closing then
		loading[player] = nil
		return
	end
	if not data then
		markBusy(key, 1)
		data, persistent, lastSeen, tooNew = loadAsync(player, key, session)
		markBusy(key, -1)
	end
	loading[player] = nil
	if not data then
		if player.Parent == Players and not closing then
			player:Kick(if tooNew then KICK_OLD_SERVER else KICK_LOAD_FAILED)
		end
		return
	end
	local profile: Profile = {
		Player = player,
		Key = key,
		Session = session,
		Data = data,
		Persistent = persistent,
		Saving = false,
		Releasing = false,
		Final = false,
		Released = false,
		CarriedOver = carriedOver,
		SaveWarned = false,
		LastSeenAtLoad = lastSeen,
		LoadedAt = os.time(),
		Started = false,
	}
	profiles[player] = profile
	if closing or player.Parent ~= Players then
		-- Left while loading, or the server is shutting down: give the save
		-- straight back.
		releaseAsync(profile)
		return
	end
	profile.Started = true
	data.Stats.Joins += 1
	if data.FirstJoin <= 0 then
		data.FirstJoin = os.time()
	end
	if carriedOver then
		-- Don't wait for the autosave: the sooner a save lands, the sooner the
		-- store shows this session's lock again.
		task.spawn(function()
			while profile.CarriedOver and not profile.Released and not profile.Releasing do
				task.wait(CARRIED_SAVE_SECONDS)
				if profile.CarriedOver and not profile.Released and not profile.Releasing then
					saveAsync(profile, false)
				end
			end
		end)
	end
	player:SetAttribute("DataLoaded", true)
	player:SetAttribute("SavingEnabled", persistent)
	for _, callback in loadedCallbacks do
		task.spawn(callback, player, data, persistent)
	end
end

local function onPlayerRemoving(player: Player)
	local profile = profiles[player]
	if not profile then
		return
	end
	if profile.Released then
		-- Kicked because another server took the save over: nothing to write.
		profiles[player] = nil
		return
	end
	releaseAsync(profile)
end

---------------------------------------------------------------------------
-- Public API
---------------------------------------------------------------------------

function DataService.Get(player: Player): PlayerData?
	local profile = profiles[player]
	return if profile and not profile.Released then profile.Data else nil
end

function DataService.WaitFor(player: Player, timeout: number?): PlayerData?
	local deadline = os.clock() + (timeout or 30)
	while player.Parent == Players and os.clock() < deadline do
		local data = DataService.Get(player)
		if data then
			return data
		end
		task.wait(0.2)
	end
	return DataService.Get(player)
end

function DataService.IsPersistent(player: Player): boolean
	local profile = profiles[player]
	return profile ~= nil and profile.Persistent
end

-- True while this session was carried over from a leave-save that could not
-- be written, and has not been saved since: everything in it, purchases
-- included, exists on this server only.
function DataService.IsCarriedOver(player: Player): boolean
	local profile = profiles[player]
	return profile ~= nil and profile.CarriedOver and not profile.Released
end

-- When the player was last seen before this session (for offline earnings).
-- Unlike Data.LastSeen this does not change when the game saves.
function DataService.GetLastSeenAtLoad(player: Player): number
	local profile = profiles[player]
	return if profile then profile.LastSeenAtLoad else 0
end

-- When this session's save was loaded: the end of the time away.
function DataService.GetLoadedAt(player: Player): number
	local profile = profiles[player]
	return if profile then profile.LoadedAt else 0
end

-- Saves immediately (used after Robux purchases). Returns true on success.
function DataService.SaveNow(player: Player): boolean
	local profile = profiles[player]
	if not profile or profile.Released then
		return false
	end
	return (saveAsync(profile, false))
end

function DataService.OnLoaded(callback: (Player, PlayerData, boolean) -> ())
	table.insert(loadedCallbacks, callback)
	for player, profile in profiles do
		if not profile.Released and not profile.Releasing then
			task.spawn(callback, player, profile.Data, profile.Persistent)
		end
	end
end

function DataService.OnReleasing(callback: (Player, PlayerData) -> ())
	table.insert(releasingCallbacks, callback)
end

-- Runs after the OnReleasing callbacks, with the player's data as the
-- leave-save will write it.
function DataService.AfterReleasing(callback: (Player, PlayerData) -> ())
	table.insert(afterReleasingCallbacks, callback)
end

function DataService.Start()
	Players.PlayerAdded:Connect(onPlayerAdded)
	Players.PlayerRemoving:Connect(onPlayerRemoving)
	for _, player in Players:GetPlayers() do
		task.spawn(onPlayerAdded, player)
	end

	-- Autosave, spread out so we stay inside the DataStore budget.
	task.spawn(function()
		while true do
			task.wait(Config.Data.AutosaveSeconds)
			-- Copy first: players can join while this loop waits between saves.
			local list: { Profile } = {}
			for _, profile in profiles do
				table.insert(list, profile)
			end
			for _, profile in list do
				if not profile.Released and not profile.Releasing and profile.Player.Parent == Players then
					task.spawn(saveAsync, profile, false)
					task.wait(1)
				end
			end
		end
	end)

	game:BindToClose(function()
		closing = true
		for _, profile in profiles do
			if not profile.Released and not profile.Releasing then
				task.spawn(releaseAsync, profile)
			end
		end
		-- Leave-saves still waiting for their next try get a last one now.
		for _, profile in leaving do
			if profile.Final and not profile.Released then
				task.spawn(saveAsync, profile, true)
			end
		end
		-- Wait for every save, and for loads still in flight: a load that lands
		-- after this would leave a fresh lock behind, and the player's next
		-- server would have to wait for it.
		local deadline = os.clock() + CLOSE_SECONDS
		while os.clock() < deadline do
			local done = next(loading) == nil and loadUndos == 0
			for _, profile in profiles do
				if not profile.Released and profile.Persistent then
					done = false
				end
			end
			for _, profile in leaving do
				if not profile.Released and profile.Persistent then
					done = false
				end
			end
			if done then
				break
			end
			task.wait(0.2)
		end
	end)
end

return DataService
