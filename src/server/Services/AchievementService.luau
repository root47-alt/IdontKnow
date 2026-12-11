--!strict
--[[
	AchievementService
	==================
	Awards the Roblox badges in Config.Badges when players reach milestones
	(Roblox shows the player its own badge notification). A badge whose Id is
	still 0 is skipped, so nothing happens until the badges are set up.
]]

local BadgeService = game:GetService("BadgeService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Logic = require(Shared:WaitForChild("Logic"))

local Services = script.Parent
local DataService = require(Services:WaitForChild("DataService"))
local TycoonService = require(Services:WaitForChild("TycoonService"))

local AchievementService = {}

local CHECK_SECONDS = 2 -- cheap: Roblox is only asked about badges just earned
-- Seconds to wait after each failed try before the next one, so an outage
-- costs a few calls and no badge: after 2 s, 30 s and 2 min, then every 5 min.
local RETRY_SECONDS = { 2, 30, 120 }
local RETRY_SLOWEST = 300

-- Badges settled this session for each player: awarded, owned already, or
-- given up on because the badge itself is broken.
local settled: { [Player]: { [string]: boolean } } = {}
type Retry = { Tries: number, NextAt: number }
local retries: { [Player]: { [string]: Retry } } = {}
local checking: { [Player]: boolean } = {}
-- Badges that could not be awarded (warned about once per server).
local warned: { [string]: boolean } = {}

-- Gives the player the badge unless they have it. Returns "done", "retry"
-- (Roblox could not be reached) or "broken" (the badge can't be awarded at
-- all: a wrong Id in Config.Badges, or a badge that is turned off).
local function award(player: Player, key: string, badgeId: number): "done" | "retry" | "broken"
	local refused = false
	local ok, err = pcall(function()
		if not BadgeService:UserHasBadgeAsync(player.UserId, badgeId) then
			-- false means Roblox did not award it (for example, the badge is disabled)
			if not BadgeService:AwardBadgeAsync(player.UserId, badgeId) then
				refused = true
				error("Roblox did not award it", 0)
			end
		end
	end)
	if ok then
		return "done"
	end
	if not warned[key] then
		warned[key] = true
		warn(
			string.format(
				"[AchievementService] Could not award badge %s (id %d): %s. Is its Id in Config.Badges right, and is the badge enabled?",
				key,
				badgeId,
				tostring(err)
			)
		)
	end
	local message = string.lower(tostring(err))
	if refused or string.find(message, "does not exist", 1, true) or string.find(message, "not found", 1, true) then
		return "broken"
	end
	return "retry"
end

local function check(player: Player)
	local data = DataService.Get(player)
	if not data or checking[player] or player.Parent ~= Players then
		return
	end
	checking[player] = true
	local done = settled[player] or {}
	settled[player] = done
	local waiting = retries[player] or {}
	retries[player] = waiting
	for key, info in Config.Badges :: { [string]: Config.BadgeInfo } do
		if player.Parent ~= Players then
			break
		end
		if info.Id ~= 0 and not done[key] then
			-- Once reached, a milestone stays owed until Roblox has awarded its
			-- badge, even if it no longer holds (a rebirth empties a full
			-- factory) or the player comes back another day.
			if not data.BadgesOwed[key] and Logic.BadgeEarned(key, data) then
				data.BadgesOwed[key] = true
			end
			local retry = waiting[key]
			if data.BadgesOwed[key] and (retry == nil or os.clock() >= retry.NextAt) then
				local result = award(player, key, info.Id)
				if result == "retry" then
					local tries = if retry then retry.Tries + 1 else 1
					waiting[key] = { Tries = tries, NextAt = os.clock() + (RETRY_SECONDS[tries] or RETRY_SLOWEST) }
				else
					done[key] = true
					waiting[key] = nil
					-- (a broken badge stays owed: it is tried once a visit, in
					-- case its Id has been put right)
					if result == "done" and DataService.Get(player) == data then
						data.BadgesOwed[key] = nil
					end
				end
			end
		end
	end
	checking[player] = nil
end

-- Notes the milestones the player has reached as owed, without asking
-- Roblox (so it never yields).
local function noteEarned(player: Player, data: Logic.PlayerData)
	local done = settled[player]
	for key, info in Config.Badges :: { [string]: Config.BadgeInfo } do
		if info.Id ~= 0 and not (done and done[key]) and not data.BadgesOwed[key] and Logic.BadgeEarned(key, data) then
			data.BadgesOwed[key] = true
		end
	end
end

function AchievementService.Start()
	-- A rebirth empties the factory: a factory completed a moment ago, since
	-- the last check, is noted first, so its badge is still awarded.
	TycoonService.OnBeforeRebirth(noteEarned)
	DataService.OnLoaded(function(player)
		check(player)
	end)
	Players.PlayerRemoving:Connect(function(player)
		settled[player] = nil
		retries[player] = nil
	end)
	task.spawn(function()
		while true do
			task.wait(CHECK_SECONDS)
			for _, player in Players:GetPlayers() do
				task.spawn(check, player)
			end
		end
	end)
end

return AchievementService
