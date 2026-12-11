--!strict
--[[
	Rewarded video ads. A player can choose to watch a short video ad for a
	free reward, and Roblox pays the game's owner for every ad watched to the
	end. The reward is one of the game's own developer products
	(Config.Ads.Reward). Roblox grants it like a purchase, through
	ProcessReceipt in MarketService, so it is saved like one and can't be given
	twice.

	Roblox decides who may see ads: the game has to qualify and have ads turned
	on, and the player has to be old enough and in a supported country. The
	client asks Roblox before it shows the button. This service plays the ad and
	allows one ad reward per Config.Ads.CooldownSeconds (kept in the save, so
	rejoining doesn't skip the wait).
]]

local AdService = game:GetService("AdService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Format = require(Shared:WaitForChild("Format"))
local Net = require(Shared:WaitForChild("Net"))

local DataService = require(script.Parent:WaitForChild("DataService"))

local AdRewardService = {}

-- Server time (Workspace:GetServerTimeNow) when each player may earn another
-- ad reward. The client reads it from the "AdReadyAt" attribute, and the save
-- keeps it (PlayerData.AdReadyAt).
local readyAt: { [Player]: number } = {}
local playing: { [Player]: boolean } = {}
-- When each player's latest ad started this visit.
local shownAt: { [Player]: number } = {}
local warned = false

-- After a try that played no video to the end, the player's next try waits a
-- little (os.clock() time in retryAt), and longer each time Roblox's ad
-- service fails outright. Without this, a client asking over and over would
-- have the server ask Roblox for an ad every time. The client reads the hold
-- from the "AdRetryAt" attribute (server time, like "AdReadyAt"), so its
-- button counts it down and doesn't ask Roblox for an ad meanwhile.
local RETRY_SECONDS = 8
local ERROR_RETRY_SECONDS = 30
local ERROR_RETRY_MAX_SECONDS = 5 * 60
local retryAt: { [Player]: number } = {}
local errorsInARow: { [Player]: number } = {}

local function holdRetry(player: Player, seconds: number)
	retryAt[player] = os.clock() + seconds
	player:SetAttribute("AdRetryAt", Workspace:GetServerTimeNow() + seconds)
end

-- The developer product a watched ad gives, if its Id has been set.
function AdRewardService.RewardProduct(): Config.ProductInfo?
	local product = (Config.Products :: any)[Config.Ads.Reward] :: Config.ProductInfo?
	return if product and product.Id ~= 0 then product else nil
end

-- Starts the wait before the player's next ad reward. Called when an ad is
-- watched to the end and again when its reward arrives, in either order, so
-- a wait that is already running is left alone.
function AdRewardService.Rewarded(player: Player)
	if player.Parent ~= Players then
		return
	end
	local now = Workspace:GetServerTimeNow()
	if (readyAt[player] or 0) > now then
		return
	end
	local at = now + Config.Ads.CooldownSeconds
	readyAt[player] = at
	player:SetAttribute("AdReadyAt", at)
	local data = DataService.Get(player)
	if data then
		data.AdReadyAt = at
	end
end

-- Called when an ad reward's receipt is granted. Roblox can deliver a receipt
-- again on a later visit if it wasn't confirmed; that one is from an ad
-- watched back then, so it doesn't start a new wait.
function AdRewardService.ReceiptGranted(player: Player)
	local started = shownAt[player]
	if started and Workspace:GetServerTimeNow() - started <= Config.Ads.CooldownSeconds then
		AdRewardService.Rewarded(player)
	end
end

local function onWatchAd(player: Player): (boolean, string)
	local product = AdRewardService.RewardProduct()
	if not product then
		return false, "Free videos aren't set up in this game yet."
	end
	if not DataService.Get(player) then
		return false, "Your save is still loading. Try again in a moment!"
	end
	if playing[player] then
		return false, "Your video is already playing."
	end
	local wait = (readyAt[player] or 0) - Workspace:GetServerTimeNow()
	if wait > 0 then
		return false, "Your next free video is ready in " .. Format.Time(math.ceil(wait)) .. "."
	end
	local hold = (retryAt[player] or 0) - os.clock()
	if hold > 10 then
		return false, "Videos aren't working right now. Try again in " .. Format.Time(math.ceil(hold)) .. "."
	elseif hold > 0 then
		return false, "Give it a moment, then try again!"
	end
	playing[player] = true
	local started = Workspace:GetServerTimeNow()
	shownAt[player] = started
	-- Until the video ends, the save counts it as watched. A player who leaves
	-- before then (or before its reward is saved) still has the wait when they
	-- come back, and a reward Roblox delivers again then starts none.
	local data = DataService.Get(player)
	if data then
		data.AdReadyAt = math.max(data.AdReadyAt, started + Config.Ads.CooldownSeconds)
	end
	local ok, result = pcall(function()
		local reward = AdService:CreateAdRewardFromDevProductId(product.Id)
		local placement = Config.Ads.PlacementId
		return AdService:ShowRewardedVideoAdAsync(player, reward, if placement ~= 0 then placement else nil)
	end)
	playing[player] = nil
	local completed = ok and result == Enum.ShowAdResult.ShowCompleted
	if player.Parent == Players then
		if completed then
			retryAt[player] = nil
			errorsInARow[player] = nil
			player:SetAttribute("AdRetryAt", nil)
		elseif ok then
			holdRetry(player, RETRY_SECONDS)
			errorsInARow[player] = nil
		else
			local errors = (errorsInARow[player] or 0) + 1
			errorsInARow[player] = errors
			holdRetry(player, math.min(ERROR_RETRY_MAX_SECONDS, ERROR_RETRY_SECONDS * 2 ^ (errors - 1)))
		end
	end
	if completed then
		AdRewardService.Rewarded(player)
	elseif player.Parent == Players then
		-- No reward (unless its receipt came anyway): the save goes back to the
		-- wait this server knows about.
		local current = DataService.Get(player)
		if current then
			current.AdReadyAt = readyAt[player] or 0
		end
	end
	if not ok then
		if not warned then
			warned = true
			warn("[AdRewardService] Could not play a rewarded video ad: " .. tostring(result))
		end
		return false, "The video couldn't play. Try again later!"
	end
	if completed then
		-- The reward itself arrives as a receipt, which tells the player.
		return true, ""
	elseif result == Enum.ShowAdResult.ShowInterrupted then
		return false, "The video stopped before the end, so there's no reward this time."
	end
	return false, "No video is ready right now. Try again in a little while!"
end

function AdRewardService.Start()
	Net.Function("WatchAd").OnServerInvoke = onWatchAd
	-- A wait that was still running when the player last left goes on. It is
	-- never longer than one CooldownSeconds (the setting may have been lowered
	-- since), in the save too.
	DataService.OnLoaded(function(player, data)
		local now = Workspace:GetServerTimeNow()
		if data.AdReadyAt > now and player.Parent == Players then
			local at = math.min(data.AdReadyAt, now + Config.Ads.CooldownSeconds)
			readyAt[player] = math.max(readyAt[player] or 0, at)
			data.AdReadyAt = readyAt[player]
			player:SetAttribute("AdReadyAt", readyAt[player])
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		readyAt[player] = nil
		playing[player] = nil
		shownAt[player] = nil
		retryAt[player] = nil
		errorsInARow[player] = nil
	end)
end

return AdRewardService
