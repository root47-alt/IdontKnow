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
	allows one ad reward per Config.Ads.CooldownSeconds.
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
-- ad reward. The client reads it from the "AdReadyAt" attribute.
local readyAt: { [Player]: number } = {}
local playing: { [Player]: boolean } = {}
local warned = false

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
	playing[player] = true
	local ok, result = pcall(function()
		local reward = AdService:CreateAdRewardFromDevProductId(product.Id)
		local placement = Config.Ads.PlacementId
		return AdService:ShowRewardedVideoAdAsync(player, reward, if placement ~= 0 then placement else nil)
	end)
	playing[player] = nil
	if not ok then
		if not warned then
			warned = true
			warn("[AdRewardService] Could not play a rewarded video ad: " .. tostring(result))
		end
		return false, "The video couldn't play. Try again later!"
	end
	if result == Enum.ShowAdResult.ShowCompleted then
		AdRewardService.Rewarded(player)
		-- The reward itself arrives as a receipt, which tells the player.
		return true, ""
	elseif result == Enum.ShowAdResult.ShowInterrupted then
		return false, "The video stopped before the end, so there's no reward this time."
	end
	return false, "No video is ready right now. Try again in a little while!"
end

function AdRewardService.Start()
	Net.Function("WatchAd").OnServerInvoke = onWatchAd
	Players.PlayerRemoving:Connect(function(player)
		readyAt[player] = nil
		playing[player] = nil
	end)
end

return AdRewardService
