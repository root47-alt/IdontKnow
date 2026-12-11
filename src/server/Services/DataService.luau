--!strict
--[[
	DataService
	===========
	Loads and saves player progress with session locking, so a player who hops
	between servers can never have two copies of their save open at once (the
	classic way tycoon progress gets duplicated or wiped).

	Saved value format: { Data = PlayerData, Lock = { JobId, Session, Time }? }
	Every play session gets its own Session id, so even a player who rejoins
	the same server cannot have an old and a new copy fighting each other.

	On a live server a save that cannot be loaded means the player is asked to
	rejoin (playing on a blank save would look like a wipe). In Studio without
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
	Released: boolean,
	LastSeenAtLoad: number,
	LoadedAt: number,
	-- False until the save is handed to the game. A session that never
	-- started (the player left while it loaded) leaves LastSeen alone, so the
	-- next session still pays the whole time away.
	Started: boolean,
}

local DataService = {}

local IS_STUDIO = RunService:IsStudio()

-- Seconds to wait before each attempt to save a leaving player (about a minute in total).
local RELEASE_DELAYS = { 0, 3, 6, 10, 15, 25 }

local profiles: { [Player]: Profile } = {}
local loading: { [Player]: boolean } = {}
-- Saves this server is still loading or releasing, by key. A rejoining player
-- waits for these so they never load an older copy than the one being saved.
local busyKeys: { [string]: number } = {}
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
local function noStore(): (PlayerData?, boolean, number)
	if IS_STUDIO then
		return Logic.Reconcile(nil, os.time()), false, 0
	end
	return nil, false, 0
end

-- Returns: data (or nil), persistent?, the LastSeen time stored in the save.
local function loadAsync(player: Player, key: string, session: string): (PlayerData?, boolean, number)
	if not getStore() then
		return noStore()
	end
	local attempts = Config.Data.LoadRetries
	local toldWaiting = false
	for attempt = 1, attempts do
		local ds = getStore()
		if not ds then
			return noStore()
		end
		local loaded: PlayerData? = nil
		local lastSeen = 0
		local lockedElsewhere = false
		local steal = attempt == attempts
		local ok, err = pcall(function()
			ds:UpdateAsync(key, function(saved: any)
				-- UpdateAsync may run this more than once: start clean every time.
				loaded = nil
				lockedElsewhere = false
				local now = os.time()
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
			return loaded, true, lastSeen
		end
		if not ok then
			local message = tostring(err)
			warn(string.format("[DataService] Load attempt %d for %s failed: %s", attempt, player.Name, message))
			if IS_STUDIO and isStudioAccessError(message) then
				storeWorking = false
				store = nil
				return Logic.Reconcile(nil, os.time()), false, 0
			end
		end
		if player.Parent ~= Players then
			return nil, false, 0
		end
		if lockedElsewhere and not toldWaiting then
			toldWaiting = true
			Net.Event("Notify"):FireClient(player, "Loading your save... it was still open in another server.", "info")
		end
		if attempt < attempts then
			-- Either the request failed or the save is still open on another
			-- server (usually because the player just switched servers).
			task.wait(if lockedElsewhere then 4 + attempt * 2 else 2 * attempt)
			if player.Parent ~= Players then
				return nil, false, 0
			end
		end
	end
	if IS_STUDIO then
		warn("[DataService] Could not load " .. player.Name .. "'s save in Studio, playing without saving.")
		return Logic.Reconcile(nil, os.time()), false, 0
	end
	return nil, false, 0
end

-- Writes the save. With release = true the session lock is given up too.
local function saveAsync(profile: Profile, release: boolean): boolean
	if not profile.Persistent then
		if release then
			profile.Released = true
		end
		return true
	end
	local ds = getStore()
	if not ds then
		return false
	end
	while profile.Saving do
		task.wait(0.1)
	end
	if profile.Released then
		return false
	end
	profile.Saving = true
	if profile.Started then
		profile.Data.LastSeen = os.time()
	end
	local lockLost = false
	local ok, err = pcall(function()
		ds:UpdateAsync(profile.Key, function(saved: any)
			lockLost = false
			local lock = if type(saved) == "table" then saved.Lock else nil
			if type(lock) ~= "table" or lock.Session ~= profile.Session then
				-- Another session (on this server or another) owns the save now.
				lockLost = true
				return nil
			end
			local newLock = if release then nil else { JobId = jobId, Session = profile.Session, Time = os.time() }
			return { Data = profile.Data, Lock = newLock }
		end)
	end)
	profile.Saving = false
	if not ok then
		warn(string.format("[DataService] Save for %s failed: %s", profile.Player.Name, tostring(err)))
		return false
	end
	if lockLost then
		profile.Released = true
		warn("[DataService] Session for " .. profile.Player.Name .. " was taken over by another server.")
		if profile.Player.Parent == Players then
			profile.Player:Kick("Your save was opened on another server. Please rejoin!")
		end
		return false
	end
	if release then
		profile.Released = true
	end
	return true
end

-- Saves a leaving player and gives the save back, retrying for about a minute.
local function releaseAsync(profile: Profile)
	if profile.Releasing then
		while not profile.Released and profile.Releasing do
			task.wait(0.2)
		end
		return
	end
	profile.Releasing = true
	markBusy(profile.Key, 1)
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
	for _, delay in RELEASE_DELAYS do
		if delay > 0 then
			task.wait(delay)
		end
		if profile.Released or saveAsync(profile, true) then
			break
		end
	end
	if not profile.Released then
		warn("[DataService] Could not save " .. profile.Player.Name .. " after several tries.")
	end
	profile.Releasing = false
	markBusy(profile.Key, -1)
	if profiles[profile.Player] == profile then
		profiles[profile.Player] = nil
	end
end

local function onPlayerAdded(player: Player)
	if profiles[player] or loading[player] then
		return
	end
	loading[player] = true
	local key = keyFor(player)
	-- Rejoined this same server? Wait until the previous session is saved.
	local waited = 0
	while busyKeys[key] and player.Parent == Players and waited < 75 do
		task.wait(0.5)
		waited += 0.5
	end
	if player.Parent ~= Players then
		loading[player] = nil
		return
	end
	markBusy(key, 1)
	local session = HttpService:GenerateGUID(false)
	local data, persistent, lastSeen = loadAsync(player, key, session)
	markBusy(key, -1)
	loading[player] = nil
	if not data then
		if player.Parent == Players then
			player:Kick("We could not load your save right now. Please rejoin in a minute!")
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
		Released = false,
		LastSeenAtLoad = lastSeen,
		LoadedAt = os.time(),
		Started = false,
	}
	profiles[player] = profile
	if player.Parent ~= Players then
		-- Left while loading: give the save straight back.
		releaseAsync(profile)
		return
	end
	profile.Started = true
	data.Stats.Joins += 1
	if data.FirstJoin <= 0 then
		data.FirstJoin = os.time()
	end
	player:SetAttribute("DataLoaded", true)
	player:SetAttribute("SavingEnabled", persistent)
	for _, callback in loadedCallbacks do
		task.spawn(callback, player, data, persistent)
	end
end

local function onPlayerRemoving(player: Player)
	local profile = profiles[player]
	if profile and not profile.Released then
		releaseAsync(profile)
	end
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
	return saveAsync(profile, false)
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
		local pending: { Profile } = {}
		for _, profile in profiles do
			if not profile.Released then
				table.insert(pending, profile)
				task.spawn(releaseAsync, profile)
			end
		end
		local deadline = os.clock() + 25
		while os.clock() < deadline do
			local done = true
			for _, profile in pending do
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
