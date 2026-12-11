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

local AchievementService = {}

local CHECK_SECONDS = 2 -- cheap: Roblox is only asked about badges just earned
local MAX_TRIES = 3 -- failed tries per badge and player before giving up for the session

-- Badges settled this session for each player (awarded, or owned already).
local settled: { [Player]: { [string]: boolean } } = {}
local failures: { [Player]: { [string]: number } } = {}
local checking: { [Player]: boolean } = {}
-- Badges that could not be awarded (warned about once per server).
local warned: { [string]: boolean } = {}

-- Gives the player the badge unless they have it. Returns false if Roblox
-- refused or could not be reached.
local function award(player: Player, key: string, badgeId: number): boolean
	local ok, err = pcall(function()
		if not BadgeService:UserHasBadgeAsync(player.UserId, badgeId) then
			-- false means Roblox did not award it (for example, the badge is disabled)
			if not BadgeService:AwardBadgeAsync(player.UserId, badgeId) then
				error("Roblox did not award it", 0)
			end
		end
	end)
	if not ok and not warned[key] then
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
	return ok
end

local function check(player: Player)
	local data = DataService.Get(player)
	if not data or checking[player] or player.Parent ~= Players then
		return
	end
	checking[player] = true
	local done = settled[player] or {}
	settled[player] = done
	local failed = failures[player] or {}
	failures[player] = failed
	for key, info in Config.Badges :: { [string]: Config.BadgeInfo } do
		if player.Parent ~= Players then
			break
		end
		if info.Id ~= 0 and not done[key] and (failed[key] or 0) < MAX_TRIES and Logic.BadgeEarned(key, data) then
			if award(player, key, info.Id) then
				done[key] = true
			else
				failed[key] = (failed[key] or 0) + 1
			end
		end
	end
	checking[player] = nil
end

function AchievementService.Start()
	DataService.OnLoaded(function(player)
		check(player)
	end)
	Players.PlayerRemoving:Connect(function(player)
		settled[player] = nil
		failures[player] = nil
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
