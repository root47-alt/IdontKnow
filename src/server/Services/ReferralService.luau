--!strict
--[[
	ReferralService
	===============
	Rewards for bringing new players (Config.Referral). Roblox says who
	invited a joining player: Player:GetJoinData().ReferredByPlayerId, set for
	every kind of invite and share link.

	* The invited player must be new (their first visit) and gets a welcome
	  boost once they buy a machine with cash (the first Slime Dropper is free
	  and does not count). Joining alone pays nobody, which keeps throwaway
	  accounts from farming rewards.
	* Their inviter gets a boost for each invited friend, up to
	  Config.Referral.MaxRewards friends: at once if they are in this server,
	  otherwise the next time they join. A reward for an inviter who is not
	  here waits in a small DataStore of its own (a count for each inviter).
	  Another player's save is never written: it may be open in another server.
	* The invited player's save records both payments, so each happens once.

	Roblox's Referral Rewards banner (Creator Dashboard) must describe exactly
	these rewards: see LAUNCH_CHECKLIST.md, step 4.
]]

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Format = require(Shared:WaitForChild("Format"))
local Logic = require(Shared:WaitForChild("Logic"))

local Services = script.Parent
local Analytics = require(Services:WaitForChild("Analytics"))
local DataService = require(Services:WaitForChild("DataService"))
local TycoonService = require(Services:WaitForChild("TycoonService"))

type PlayerData = Logic.PlayerData

local ReferralService = {}

local CHECK_SECONDS = 2
local STORE_TRIES = 3

-- Invited players in this server with something still to pay.
local waiting: { [Player]: boolean } = {}
-- Inviter rewards being put in the store right now (by invited player), and
-- when to try again after the store refused one (os.clock()).
local crediting: { [Player]: boolean } = {}
local retryAt: { [Player]: number } = {}
local RETRY_SECONDS = 60

local store: DataStore? = nil

local function getStore(): DataStore?
	if not store then
		local ok, result = pcall(function()
			return DataStoreService:GetDataStore(Config.ReferralStore)
		end)
		if ok then
			store = result
		end
	end
	return store
end

local function keyFor(userId: number): string
	return "Inviter_" .. tostring(userId)
end

-- Adds one waiting reward for an inviter who is not in this server.
local function queueReward(inviterId: number): boolean
	local queue = getStore()
	if not queue then
		return false
	end
	for try = 1, STORE_TRIES do
		local ok = pcall(function()
			queue:UpdateAsync(keyFor(inviterId), function(old: any): any
				local count = if type(old) == "number" and old == old and old > 0 then old else 0
				-- (More than the cap could never be paid.)
				return math.min(Config.Referral.MaxRewards, count + 1)
			end)
		end)
		if ok then
			return true
		end
		task.wait(2 * try)
	end
	return false
end

-- Takes the rewards waiting for a player who has just joined.
local function takeQueued(userId: number): number
	local queue = getStore()
	if not queue then
		return 0
	end
	local key = keyFor(userId)
	-- Most players have nothing waiting: a read is cheaper than a write.
	local ok, count = pcall(function()
		return queue:GetAsync(key)
	end)
	if not ok or type(count) ~= "number" or not (count > 0) then
		return 0
	end
	local taken = 0
	local done = pcall(function()
		queue:UpdateAsync(key, function(old: any): any
			taken = if type(old) == "number" and old > 0 then old else 0
			return 0
		end)
	end)
	return if done then taken else 0
end

-- Puts back rewards that were taken from the queue but could not be paid
-- (the player left while the store was answering): they wait for next time.
local function returnQueued(userId: number, count: number)
	local queue = getStore()
	if not queue then
		return
	end
	for try = 1, STORE_TRIES do
		local ok = pcall(function()
			queue:UpdateAsync(keyFor(userId), function(old: any): any
				local waiting = if type(old) == "number" and old == old and old > 0 then old else 0
				return math.min(Config.Referral.MaxRewards, waiting + count)
			end)
		end)
		if ok then
			return
		end
		task.wait(2 * try)
	end
	warn("[ReferralService] Could not put " .. count .. " referral reward(s) back in the queue for " .. userId)
end

local function payInviter(inviter: Player, data: PlayerData, count: number, friend: string?)
	local paid = Logic.PayReferrals(data, count)
	if paid <= 0 then
		return
	end
	for _ = 1, paid do
		Analytics.Referral(inviter, "Inviter")
	end
	local boost = Format.Time(paid * Config.Referral.InviterBoostSeconds) .. " of 2x cash"
	if friend then
		TycoonService.Notify(
			inviter,
			"🎁 " .. friend .. " joined from your invite! You get " .. boost .. "!",
			"reward",
			false
		)
	elseif paid == 1 then
		TycoonService.Notify(inviter, "🎁 A friend you invited started playing! You get " .. boost .. "!", "reward")
	else
		TycoonService.Notify(inviter, "🎁 Friends you invited started playing! You get " .. boost .. "!", "reward")
	end
	TycoonService.Refresh(inviter)
end

-- Pays the inviter of `player` (whose welcome reward is paid): directly if
-- they are in this server, otherwise into the store for their next visit.
local function creditInviter(player: Player, data: PlayerData)
	if crediting[player] or os.clock() < (retryAt[player] or 0) then
		return
	end
	local inviterId = data.Referral.By
	local inviter = Players:GetPlayerByUserId(inviterId)
	local inviterData = if inviter then DataService.Get(inviter) else nil
	if inviter and inviterData then
		data.Referral.Credited = true
		payInviter(inviter, inviterData, 1, player.DisplayName)
		return
	end
	if inviter then
		return -- their save is still loading: the next check pays them
	end
	crediting[player] = true
	local queued = queueReward(inviterId)
	crediting[player] = nil
	if not queued and player.Parent == Players then
		retryAt[player] = os.clock() + RETRY_SECONDS
	end
	-- Still the same session's save? (The player may have left meanwhile; a
	-- save that is already written tries again on their next visit, and the
	-- cap bounds what a repeat could give.)
	if queued and DataService.Get(player) == data then
		data.Referral.Credited = true
	end
end

-- Pays what an invited player's referral still owes, if they have reached
-- the milestone. Returns true once nothing is left to do.
local function settle(player: Player, data: PlayerData): boolean
	local referral = data.Referral
	if referral.By == 0 or (referral.Welcomed and referral.Credited) then
		return true
	end
	if not referral.Welcomed then
		if not Logic.ReferralMilestone(data) then
			return false
		end
		referral.Welcomed = true
		data.BoostSeconds += Config.Referral.InviteeBoostSeconds
		Analytics.Referral(player, "Invitee")
		TycoonService.Notify(
			player,
			"🎁 Welcome gift: "
				.. Format.Time(Config.Referral.InviteeBoostSeconds)
				.. " of 2x cash! Thank your friend for the invite.",
			"reward"
		)
		TycoonService.Refresh(player)
	end
	task.spawn(creditInviter, player, data)
	return false -- (the next check sees whether the inviter was paid)
end

local function onDataLoaded(player: Player, data: PlayerData)
	-- Rewards this player earned as an inviter while they were away.
	task.spawn(function()
		if data.Referral.Rewards >= Config.Referral.MaxRewards then
			return
		end
		local count = takeQueued(player.UserId)
		if count <= 0 then
			return
		end
		-- Only a live session's save is sure to be written again. (No waiting
		-- between this check and the payment.)
		if player.Parent == Players and DataService.Get(player) == data then
			payInviter(player, data, count, nil)
		else
			returnQueued(player.UserId, count)
		end
	end)

	-- Was this player invited? Only a first visit counts.
	local referral = data.Referral
	if referral.By == 0 and data.Stats.Joins == 1 then
		local ok, joinData = pcall(function()
			return player:GetJoinData()
		end)
		referral.By = if ok then Logic.ReferrerFrom(joinData, player.UserId) else 0
		if referral.By ~= 0 then
			TycoonService.Notify(
				player,
				"🎁 A friend invited you! Buy a machine with cash to get "
					.. Format.Time(Config.Referral.InviteeBoostSeconds)
					.. " of 2x cash.",
				"info"
			)
		end
	end
	if referral.By ~= 0 and not (referral.Welcomed and referral.Credited) then
		waiting[player] = true
	end
end

function ReferralService.Start()
	if not Config.Referral.Enabled then
		return
	end
	DataService.OnLoaded(onDataLoaded)
	Players.PlayerRemoving:Connect(function(player)
		waiting[player] = nil
		retryAt[player] = nil
	end)
	task.spawn(function()
		while true do
			task.wait(CHECK_SECONDS)
			for player in waiting do
				local data = DataService.Get(player)
				local ok, done = pcall(function(): boolean
					return data == nil or settle(player, data)
				end)
				if not ok then
					warn("[ReferralService] " .. tostring(done))
				elseif done and data then
					waiting[player] = nil
				end
			end
		end
	end)
end

return ReferralService
