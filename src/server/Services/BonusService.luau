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
local lastGroupCheck: { [Player]: number } = {}
local checkedPairs: { [string]: boolean } = {}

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

local function link(a: Player, b: Player)
	local key = pairKey(a, b)
	if checkedPairs[key] then
		return
	end
	checkedPairs[key] = true
	local ok, areFriends = pcall(function()
		return a:IsFriendsWithAsync(b.UserId)
	end)
	if ok and areFriends then
		local setA = friends[a]
		local setB = friends[b]
		if setA then
			setA[b.UserId] = true
		end
		if setB then
			setB[a.UserId] = true
		end
		updateFriendBonus(a)
		updateFriendBonus(b)
		TycoonService.Notify(a, "👋 Your friend " .. b.DisplayName .. " is here! Friend bonus up!", "success")
		TycoonService.Notify(b, "👋 Your friend " .. a.DisplayName .. " is here! Friend bonus up!", "success")
	end
end

local function checkGroup(player: Player, fresh: boolean)
	if Config.GroupId <= 0 then
		return
	end
	local ok, inGroup = pcall(function()
		if fresh then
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
		if ctx.InGroup and not was and fresh then
			TycoonService.Notify(player, "Thanks for joining the group! +10% cash forever!", "reward")
		end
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
	task.spawn(checkGroup, player, false)
	for _, other in Players:GetPlayers() do
		if other ~= player then
			task.spawn(link, player, other)
		end
	end
end

function BonusService.Start()
	Players.PlayerAdded:Connect(onPlayerAdded)
	for _, player in Players:GetPlayers() do
		task.spawn(onPlayerAdded, player)
	end
	Players.PlayerRemoving:Connect(function(player)
		friends[player] = nil
		lastGroupCheck[player] = nil
		for key in checkedPairs do
			local a, b = string.match(key, "^(%d+):(%d+)$")
			if a == tostring(player.UserId) or b == tostring(player.UserId) then
				checkedPairs[key] = nil
			end
		end
		for other, set in friends do
			if set[player.UserId] then
				set[player.UserId] = nil
				task.defer(updateFriendBonus, other)
			end
		end
	end)

	Net.Event("RecheckGroup").OnServerEvent:Connect(function(player: Player)
		local last = lastGroupCheck[player]
		if last and os.clock() - last < 10 then
			return
		end
		lastGroupCheck[player] = os.clock()
		checkGroup(player, true)
	end)
end

return BonusService
