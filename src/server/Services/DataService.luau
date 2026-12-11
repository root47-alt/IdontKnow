--!strict
--[[
	DataService
	===========
	Loads and saves player progress with session locking, so a player who hops
	between servers can never have two copies of their save open at once (the
	classic way tycoon progress gets duplicated or wiped).

	Saved value format: { Data = PlayerData, Lock = { JobId, Time }? }

	In Studio without "Enable Studio Access to API Services" the game still runs;
	progress just is not saved (players are told so).
]]

local DataStoreService = game:GetService("DataStoreService")
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Logic = require(Shared:WaitForChild("Logic"))

type PlayerData = Logic.PlayerData

type Profile = {
	Player: Player,
	Key: string,
	Data: PlayerData,
	Persistent: boolean,
	Saving: boolean,
	Released: boolean,
}

local DataService = {}

local profiles: { [Player]: Profile } = {}
local loading: { [Player]: boolean } = {}
local loadedCallbacks: { (Player, PlayerData, boolean) -> () } = {}
local releasingCallbacks: { (Player, PlayerData) -> () } = {}

local jobId = if RunService:IsStudio() or game.JobId == "" then "studio-" .. HttpService:GenerateGUID(false) else game.JobId

local store: DataStore? = nil
local storeWorking = true

local function isAccessError(message: string): boolean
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
		storeWorking = false
	end
	return store
end

local function keyFor(player: Player): string
	return "Player_" .. tostring(player.UserId)
end

-- Returns: data (or nil), persistent?
local function loadAsync(player: Player): (PlayerData?, boolean)
	local ds = getStore()
	if not ds then
		return Logic.Reconcile(nil, os.time()), false
	end
	local key = keyFor(player)
	local attempts = Config.Data.LoadRetries
	for attempt = 1, attempts do
		local loaded: PlayerData? = nil
		local lockedElsewhere = false
		local steal = attempt == attempts
		local ok, err = pcall(function()
			ds:UpdateAsync(key, function(saved: any)
				local now = os.time()
				if type(saved) == "table" and type(saved.Lock) == "table" and not steal then
					local lock = saved.Lock
					if
						lock.JobId ~= jobId
						and type(lock.Time) == "number"
						and now - lock.Time < Config.Data.SessionLockSeconds
					then
						lockedElsewhere = true
						return nil
					end
				end
				local data = Logic.Reconcile(if type(saved) == "table" then saved.Data else nil, now)
				loaded = data
				return { Data = data, Lock = { JobId = jobId, Time = now } }
			end)
		end)
		if ok and loaded then
			return loaded, true
		end
		if not ok then
			local message = tostring(err)
			warn(string.format("[DataService] Load attempt %d for %s failed: %s", attempt, player.Name, message))
			if isAccessError(message) then
				storeWorking = false
				store = nil
				return Logic.Reconcile(nil, os.time()), false
			end
		end
		if player.Parent ~= Players then
			return nil, false
		end
		-- Either the request failed or the save is still open on another server
		-- (usually because the player just switched servers). Wait and retry.
		task.wait(if lockedElsewhere then 4 + attempt * 2 else 2 * attempt)
		if player.Parent ~= Players then
			return nil, false
		end
	end
	return nil, false
end

local function saveAsync(profile: Profile, release: boolean): boolean
	if not profile.Persistent then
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
	profile.Data.LastSeen = os.time()
	local lockLost = false
	local ok, err = pcall(function()
		ds:UpdateAsync(profile.Key, function(saved: any)
			if type(saved) == "table" and type(saved.Lock) == "table" and saved.Lock.JobId ~= jobId then
				lockLost = true
				return nil
			end
			local lock = if release then nil else { JobId = jobId, Time = os.time() }
			return { Data = profile.Data, Lock = lock }
		end)
	end)
	profile.Saving = false
	if release or lockLost then
		profile.Released = true
	end
	if not ok then
		warn(string.format("[DataService] Save for %s failed: %s", profile.Player.Name, tostring(err)))
		if release then
			-- Keep the profile usable so BindToClose can retry once.
			profile.Released = false
		end
		return false
	end
	if lockLost then
		warn("[DataService] Session for " .. profile.Player.Name .. " was taken over by another server.")
		if profile.Player.Parent == Players then
			profile.Player:Kick("Your save was opened on another server. Please rejoin!")
		end
		return false
	end
	return true
end

local function onPlayerAdded(player: Player)
	if profiles[player] or loading[player] then
		return
	end
	loading[player] = true
	local data, persistent = loadAsync(player)
	loading[player] = nil
	if not data then
		if player.Parent == Players then
			player:Kick("We could not load your save right now. Please rejoin in a minute!")
		end
		return
	end
	local profile: Profile = {
		Player = player,
		Key = keyFor(player),
		Data = data,
		Persistent = persistent,
		Saving = false,
		Released = false,
	}
	if player.Parent ~= Players then
		-- Left while loading: give the save straight back.
		saveAsync(profile, true)
		return
	end
	profiles[player] = profile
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
	if not profile then
		return
	end
	for _, callback in releasingCallbacks do
		local ok, err = pcall(callback, player, profile.Data)
		if not ok then
			warn("[DataService] Releasing callback error:", err)
		end
	end
	local saved = saveAsync(profile, true)
	if saved or not profile.Persistent then
		profiles[player] = nil
	else
		-- One more try shortly after; BindToClose also retries leftovers.
		task.delay(5, function()
			if profiles[player] == profile then
				saveAsync(profile, true)
				profiles[player] = nil
			end
		end)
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
		if not profile.Released then
			task.spawn(callback, player, profile.Data, profile.Persistent)
		end
	end
end

function DataService.OnReleasing(callback: (Player, PlayerData) -> ())
	table.insert(releasingCallbacks, callback)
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
			for player, profile in profiles do
				if not profile.Released and player.Parent == Players then
					task.spawn(saveAsync, profile, false)
					task.wait(1)
				end
			end
		end
	end)

	game:BindToClose(function()
		local pending = 0
		for player, profile in profiles do
			if not profile.Released then
				pending += 1
				task.spawn(function()
					for _, callback in releasingCallbacks do
						pcall(callback, player, profile.Data)
					end
					saveAsync(profile, true)
					pending -= 1
				end)
			end
		end
		local deadline = os.clock() + 25
		while pending > 0 and os.clock() < deadline do
			task.wait(0.2)
		end
	end)
end

return DataService
