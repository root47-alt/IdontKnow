--!strict
--[[
	BonusService
	============
	Social income bonuses: friends in the same server, group membership and
	Roblox Premium. (Friends bonuses are great for growth: players invite
	friends to earn more.)
]]

local GroupService = game:GetService("GroupService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Net = require(Shared:WaitForChild("Net"))

local Services = script.Parent
local TycoonService = require(Services:WaitForChild("TycoonService"))

local BonusService = {}

local friends: { [Player]: { [number]: boolean } } = {}
local friendLists: { [Player]: { [number]: boolean } } = {} -- each player's Roblox friends
-- Pairs known to be friends ("low:high" user ids). A pair that is not is
-- looked at again every Config.FriendRecheckSeconds: players make friends
-- while they play (that is what the bonus is for).
local linked: { [string]: boolean } = {}
-- Group checks under way: a newer one for the same player replaces the old.
local groupChecks: { [Player]: { Started: number, Fresh: boolean } } = {}

local MAX_FRIEND_PAGES = 10
-- When to look again after a group check is asked for (seconds): Roblox can
-- take a while to show a new member, and a check can fail.
local GROUP_RECHECKS = { 3, 10, 30 }

local function pairKey(a: Player, b: Player): string
	local low, high = math.min(a.UserId, b.UserId), math.max(a.UserId, b.UserId)
	return tostring(low) .. ":" .. tostring(high)
end

local function countFriends(player: Player): number
	local set = friends[player]
	if not set then
		return 0
	end
	local count = 0
	for userId in set do
		if Players:GetPlayerByUserId(userId) then
			count += 1
		end
	end
	return count
end

local function updateFriendBonus(player: Player)
	if player.Parent ~= Players then
		return
	end
	local ctx = TycoonService.GetContext(player)
	ctx.FriendsInServer = countFriends(player)
	TycoonService.Refresh(player)
end

-- Reads the player's friend list (on join, and again while they share the
-- server with someone who is not their friend yet). It also backs up
-- IsFriendsWithAsync, which has been reported to answer false for real
-- friends on live servers. Returns whether the list was read.
local function loadFriendList(player: Player): boolean
	local list: { [number]: boolean } = {}
	local ok = pcall(function()
		local pages = Players:GetFriendsAsync(player.UserId)
		for _ = 1, MAX_FRIEND_PAGES do
			for _, entry in pages:GetCurrentPage() do
				list[entry.Id] = true
			end
			if pages.IsFinished then
				break
			end
			pages:AdvanceToNextPageAsync()
		end
	end)
	if ok and player.Parent == Players and friends[player] then
		friendLists[player] = list
		return true
	end
	return false
end

local function listsSayFriends(a: Player, b: Player): boolean
	local listA, listB = friendLists[a], friendLists[b]
	return (listA ~= nil and listA[b.UserId] == true) or (listB ~= nil and listB[a.UserId] == true)
end

-- Gives both players the friend bonus if they are friends. `ask`: also ask
-- Roblox directly (once, when a player joins) if the lists don't say so.
local function link(a: Player, b: Player, ask: boolean)
	local key = pairKey(a, b)
	if linked[key] then
		return
	end
	local areFriends = listsSayFriends(a, b)
	if not areFriends and ask then
		local ok, result = pcall(function()
			return a:IsFriendsWithAsync(b.UserId)
		end)
		areFriends = ok and result == true
	end
	local setA, setB = friends[a], friends[b]
	if not areFriends or linked[key] or a.Parent ~= Players or b.Parent ~= Players or not setA or not setB then
		return -- not friends (yet), answered meanwhile by another check, or someone left
	end
	linked[key] = true
	setA[b.UserId] = true
	setB[a.UserId] = true
	updateFriendBonus(a)
	updateFriendBonus(b)
	TycoonService.Notify(a, "👋 Your friend " .. b.DisplayName .. " is here! Friend bonus up!", "success", false)
	TycoonService.Notify(b, "👋 Your friend " .. a.DisplayName .. " is here! Friend bonus up!", "success", false)
end

-- Looks for friendships made since the last look. Only one side of a pair
-- needs a fresh friend list, so a player's list is read only if they share
-- the server with a later player who is not their friend yet: no reads at
-- all once everyone here is friends, or for a player alone in the server.
local function recheckFriends()
	local players = Players:GetPlayers()
	table.sort(players, function(a: Player, b: Player)
		return a.UserId < b.UserId
	end)
	for i, player in players do
		for j = i + 1, #players do
			local other = players[j]
			if friends[player] and friends[other] and not linked[pairKey(player, other)] then
				-- (If the list can't be read, the next round tries again.)
				loadFriendList(player)
				break
			end
		end
	end
	for i, player in players do
		for j = i + 1, #players do
			local other = players[j]
			if player.Parent == Players and other.Parent == Players then
				link(player, other, false)
			end
		end
	end
end

-- Asks Roblox whether the player is in the group. Returns false if Roblox
-- could not say. `lookup`: read their groups afresh. `thank`: they may have
-- just joined the group (the join prompt closed), so thank a new member.
local function checkGroup(player: Player, lookup: boolean, thank: boolean): boolean
	local ok, inGroup = pcall(function()
		if lookup then
			-- (IsInGroupAsync remembers its first answer for the whole visit.)
			for _, group in GroupService:GetGroupsAsync(player.UserId) do
				if group.Id == Config.GroupId then
					return true
				end
			end
			return false
		end
		return player:IsInGroupAsync(Config.GroupId)
	end)
	if ok and player.Parent == Players then
		local ctx = TycoonService.GetContext(player)
		local was = ctx.InGroup
		ctx.InGroup = inGroup == true
		player:SetAttribute("GroupMember", ctx.InGroup)
		TycoonService.Refresh(player)
		if ctx.InGroup and not was and thank then
			TycoonService.Notify(player, "Thanks for joining the group! +10% cash forever!", "reward")
		end
	end
	return ok
end

-- Checks the player's group membership now, then again a few times until
-- Roblox says they are a member: a new member can take a moment to show, and
-- a check can fail. `fresh`: the player may have just joined the group.
local function checkGroupSoon(player: Player, fresh: boolean)
	if Config.GroupId <= 0 then
		return
	end
	local check = { Started = os.clock(), Fresh = fresh }
	groupChecks[player] = check
	local waited = 0
	local answered = checkGroup(player, fresh, fresh)
	for _, at in GROUP_RECHECKS do
		if groupChecks[player] ~= check or player.Parent ~= Players then
			return -- replaced by a newer check, or the player left
		end
		-- On join one answer is enough; after the join prompt, keep looking.
		if TycoonService.GetContext(player).InGroup or (answered and not fresh) then
			break
		end
		task.wait(at - waited)
		waited = at
		if groupChecks[player] ~= check or player.Parent ~= Players then
			return -- replaced by a newer check, or the player left
		end
		-- (A join-time check that failed is tried again with a fresh lookup,
		-- but a long-time member isn't thanked for joining.)
		answered = checkGroup(player, true, fresh) or answered
	end
	if groupChecks[player] == check then
		groupChecks[player] = nil
	end
end

local function updatePremium(player: Player)
	local ctx = TycoonService.GetContext(player)
	ctx.Premium = player.MembershipType == Enum.MembershipType.Premium
	player:SetAttribute("Premium", ctx.Premium)
	TycoonService.Refresh(player)
end

local function onPlayerAdded(player: Player)
	friends[player] = {}
	updatePremium(player)
	player:GetPropertyChangedSignal("MembershipType"):Connect(function()
		updatePremium(player)
	end)
	task.spawn(checkGroupSoon, player, false)
	task.spawn(function()
		loadFriendList(player)
		for _, other in Players:GetPlayers() do
			if other ~= player and player.Parent == Players then
				task.spawn(link, player, other, true)
			end
		end
	end)
end

function BonusService.Start()
	Players.PlayerAdded:Connect(onPlayerAdded)
	for _, player in Players:GetPlayers() do
		task.spawn(onPlayerAdded, player)
	end
	Players.PlayerRemoving:Connect(function(player)
		friends[player] = nil
		friendLists[player] = nil
		groupChecks[player] = nil
		for key in linked do
			local a, b = string.match(key, "^(%d+):(%d+)$")
			if a == tostring(player.UserId) or b == tostring(player.UserId) then
				linked[key] = nil
			end
		end
		for other, set in friends do
			if set[player.UserId] then
				set[player.UserId] = nil
				task.defer(updateFriendBonus, other)
			end
		end
	end)

	-- Friends made during the session get the bonus too.
	task.spawn(function()
		while true do
			task.wait(Config.FriendRecheckSeconds)
			local ok, err = pcall(recheckFriends)
			if not ok then
				warn("[BonusService] Friend re-check failed: " .. tostring(err))
			end
		end
	end)

	-- The client asks after the "join our group" prompt closes. Nothing it
	-- sends is trusted: the server asks Roblox itself, now and a few more
	-- times. Asking again while those checks have only just begun changes
	-- nothing (they are already looking); later, the checks start over. The
	-- check made when the player joined the game never holds one back: it
	-- stops at its first answer, so these checks take its place.
	Net.Event("RecheckGroup").OnServerEvent:Connect(function(player: Player)
		local check = groupChecks[player]
		if check and check.Fresh and os.clock() - check.Started < 10 then
			return
		end
		checkGroupSoon(player, true)
	end)
end

return BonusService
