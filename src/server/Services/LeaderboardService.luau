--!strict
--[[
	LeaderboardService
	==================
	Global "Top Earners" and "Most Rebirths" boards in the hub, backed by
	OrderedDataStores. Earnings are stored as a log-scale integer so even
	absurd tycoon numbers fit (Logic.EncodeEarned).
]]

local DataStoreService = game:GetService("DataStoreService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserService = game:GetService("UserService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Format = require(Shared:WaitForChild("Format"))
local Logic = require(Shared:WaitForChild("Logic"))

local Services = script.Parent
local DataService = require(Services:WaitForChild("DataService"))

local LeaderboardService = {}

type Board = {
	Store: OrderedDataStore?,
	List: Frame?,
	Status: TextLabel?,
	Encode: (Logic.PlayerData) -> number,
	Decode: (number) -> string,
}

-- The last name shown for each player, for when Roblox can't be asked.
local nameCache: { [number]: string } = {}

local function encodeEarned(data: Logic.PlayerData): number
	return Logic.EncodeEarned(data.TotalEarned)
end

local function decodeEarned(value: number): string
	return Format.Money(Logic.DecodeEarned(value))
end

local function encodeRebirths(data: Logic.PlayerData): number
	return data.Rebirths
end

local function decodeRebirths(value: number): string
	return Format.Commas(value)
end

-- The display names of the players on a board, as everywhere else in the
-- game: from the players in this server, and one request to Roblox for all
-- the others. If Roblox can't answer, the last name shown stays, or the
-- username is looked up instead.
local function getNames(userIds: { number }): { [number]: string }
	local names: { [number]: string } = {}
	local missing: { number } = {}
	for _, userId in userIds do
		local player = Players:GetPlayerByUserId(userId)
		if player then
			names[userId] = player.DisplayName
			nameCache[userId] = player.DisplayName
		elseif not names[userId] and not table.find(missing, userId) then
			table.insert(missing, userId)
		end
	end
	if #missing > 0 then
		local ok, infos = pcall(function()
			return UserService:GetUserInfosByUserIdsAsync(missing)
		end)
		if ok and type(infos) == "table" then
			for _, info in infos :: { any } do
				if type(info) == "table" and type(info.Id) == "number" then
					local name = if type(info.DisplayName) == "string" and info.DisplayName ~= ""
						then info.DisplayName
						else info.Username
					if type(name) == "string" and name ~= "" then
						names[info.Id] = name
						nameCache[info.Id] = name
					end
				end
			end
		end
	end
	for _, userId in missing do
		if not names[userId] then
			local cached = nameCache[userId]
			if not cached then
				local ok, name = pcall(function()
					return Players:GetNameFromUserIdAsync(userId)
				end)
				if ok and type(name) == "string" then
					cached = name
					nameCache[userId] = name
				end
			end
			-- ("Player" is not remembered, so the real name shows on a later refresh.)
			names[userId] = cached or "Player"
		end
	end
	return names
end

local function findBoard(name: string): (Frame?, TextLabel?)
	local map = Workspace:FindFirstChild("Map")
	local boards = map and map:FindFirstChild("Leaderboards")
	local board = boards and boards:FindFirstChild(name)
	if not board then
		return nil, nil
	end
	local list = board:FindFirstChild("List", true)
	local status = board:FindFirstChild("Status", true)
	return (if list and list:IsA("Frame") then list else nil),
		(if status and status:IsA("TextLabel") then status else nil)
end

local function makeRow(list: Frame, rank: number, name: string, value: string)
	local row = Instance.new("Frame")
	row.Name = "Row" .. tostring(rank)
	row.LayoutOrder = rank
	row.Size = UDim2.new(1, 0, 1 / Config.Leaderboard.Size, -4)
	row.BackgroundColor3 = if rank % 2 == 0 then Color3.fromRGB(40, 36, 70) else Color3.fromRGB(52, 46, 90)
	row.BorderSizePixel = 0

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 8)
	corner.Parent = row

	local medal = if rank == 1
		then "🥇"
		elseif rank == 2 then "🥈"
		elseif rank == 3 then "🥉"
		else "#" .. tostring(rank)

	local function label(text: string, x: number, width: number, align: Enum.TextXAlignment, color: Color3)
		local l = Instance.new("TextLabel")
		l.BackgroundTransparency = 1
		l.Position = UDim2.fromScale(x, 0.1)
		l.Size = UDim2.fromScale(width, 0.8)
		l.Font = Enum.Font.FredokaOne
		l.TextScaled = true
		l.TextXAlignment = align
		l.TextColor3 = color
		l.Text = text
		l.AutoLocalize = false -- (names and amounts)
		l.Parent = row
	end
	label(medal, 0.02, 0.14, Enum.TextXAlignment.Center, Color3.fromRGB(255, 220, 90))
	label(name, 0.18, 0.5, Enum.TextXAlignment.Left, Color3.new(1, 1, 1))
	label(value, 0.66, 0.31, Enum.TextXAlignment.Right, Color3.fromRGB(130, 255, 150))
	row.Parent = list
end

local function unavailableMessage(): string
	if game.PlaceId == 0 then
		return "Leaderboards work once the game is published"
	elseif RunService:IsStudio() then
		return "Turn on Studio API access to see leaderboards"
	end
	return "Leaderboard is busy, trying again soon"
end

local function refreshBoard(board: Board)
	local list, status = board.List, board.Status
	if not list then
		return
	end
	local store = board.Store
	if not store then
		if status then
			status.Text = unavailableMessage()
		end
		return
	end
	local ok, pages = pcall(function()
		return store:GetSortedAsync(false, Config.Leaderboard.Size)
	end)
	if not ok then
		-- Keep the rows we already show; just explain why they are not updating.
		if status then
			status.Text = unavailableMessage()
		end
		return
	end
	local entries = (pages :: DataStorePages):GetCurrentPage()

	-- Look up every name first (this can take a moment), then swap the rows in
	-- one go so the board never sits half empty.
	local userIds: { number } = {}
	for _, entry in entries do
		local userId = tonumber(entry.key)
		if userId then
			table.insert(userIds, userId)
		end
	end
	local names = getNames(userIds)
	local rows = {}
	for _, entry in entries do
		local userId = tonumber(entry.key)
		local value = tonumber(entry.value) or 0
		if userId then
			table.insert(rows, { Name = names[userId], Value = board.Decode(value) })
		end
	end
	for _, child in list:GetChildren() do
		if child:IsA("Frame") then
			child:Destroy()
		end
	end
	for rank, row in rows do
		makeRow(list, rank, row.Name, row.Value)
	end
	if status then
		status.Text = if #rows == 0 then "Be the first on the board!" else "Updates every few minutes"
	end
end

local function submit(boards: { Board }, player: Player, data: Logic.PlayerData)
	-- A test run in Studio (with API access on) would put the developer's
	-- test numbers on the boards real players see: Studio only reads them.
	if RunService:IsStudio() then
		return
	end
	for _, board in boards do
		local store = board.Store
		if store then
			local value = board.Encode(data)
			if value > 0 then
				pcall(function()
					store:SetAsync(tostring(player.UserId), value)
				end)
			end
		end
	end
end

function LeaderboardService.Start()
	local function openStore(name: string): OrderedDataStore?
		local ok, store = pcall(function()
			return DataStoreService:GetOrderedDataStore(name)
		end)
		return if ok then store else nil
	end

	local earnedList, earnedStatus = findBoard("EarnedBoard")
	local rebirthList, rebirthStatus = findBoard("RebirthBoard")
	local boards: { Board } = {
		{
			Store = openStore(Config.LeaderboardEarnedStore),
			List = earnedList,
			Status = earnedStatus,
			Encode = encodeEarned,
			Decode = decodeEarned,
		},
		{
			Store = openStore(Config.LeaderboardRebirthStore),
			List = rebirthList,
			Status = rebirthStatus,
			Encode = encodeRebirths,
			Decode = decodeRebirths,
		},
	}

	DataService.OnReleasing(function(player, data)
		task.spawn(submit, boards, player, data)
	end)

	task.spawn(function()
		while true do
			for _, board in boards do
				local ok, err = pcall(refreshBoard, board)
				if not ok then
					warn("[LeaderboardService] Refresh failed: " .. tostring(err))
				end
			end
			task.wait(Config.Leaderboard.RefreshSeconds)
		end
	end)

	task.spawn(function()
		while true do
			task.wait(Config.Leaderboard.SubmitSeconds)
			for _, player in Players:GetPlayers() do
				local data = DataService.Get(player)
				if data then
					local ok, err = pcall(submit, boards, player, data)
					if not ok then
						warn("[LeaderboardService] Submit failed: " .. tostring(err))
					end
					task.wait(0.5)
				end
			end
		end
	end)
end

return LeaderboardService
