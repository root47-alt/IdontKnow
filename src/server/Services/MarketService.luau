--!strict
--[[
	MarketService
	=============
	Game passes (checked on join and when bought) and developer products
	(ProcessReceipt). Product grants are recorded in the save and saved before
	Roblox is told the purchase went through, so nobody can lose or duplicate
	a purchase if a server crashes.
]]

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Format = require(Shared:WaitForChild("Format"))
local Logic = require(Shared:WaitForChild("Logic"))

local Services = script.Parent
local DataService = require(Services:WaitForChild("DataService"))
local TycoonService = require(Services:WaitForChild("TycoonService"))

local MarketService = {}

local passKeyById: { [number]: TycoonService.PassKey } = {}
local productKeyById: { [number]: string } = {}
-- Purchases granted in memory but not saved yet (purchase id -> user id).
local unsavedReceipts: { [string]: number } = {}
local passChecksDone: { [Player]: boolean } = {}

local PASS_CHECK_DELAYS = { 1, 3, 6, 10 } -- seconds between retries when Roblox can't be reached
local PASS_RECHECK_SECONDS = 30 -- after that, keep trying in the background this often
local PASS_RECHECK_LIMIT = 20

-- Asks Roblox whether the player owns a pass, retrying when the request fails.
-- Returns nil if Roblox could not be reached (or the player left).
local function ownsPass(player: Player, passId: number): boolean?
	for attempt = 1, #PASS_CHECK_DELAYS + 1 do
		local ok, owns = pcall(function()
			return MarketplaceService:UserOwnsGamePassAsync(player.UserId, passId)
		end)
		if ok then
			return owns == true
		end
		if player.Parent ~= Players then
			return nil
		end
		local delay = PASS_CHECK_DELAYS[attempt]
		if not delay then
			warn("[MarketService] Could not check pass " .. tostring(passId) .. ": " .. tostring(owns))
			return nil
		end
		task.wait(delay)
	end
	return nil
end

local function checkPasses(player: Player)
	local pending = 0
	local unknown: { [string]: number } = {}
	-- All passes at once (Roblox batches concurrent ownership checks).
	for key, info in Config.GamePasses :: { [string]: Config.GamePassInfo } do
		if info.Id ~= 0 then
			pending += 1
			task.spawn(function()
				local owns = ownsPass(player, info.Id)
				if owns and player.Parent == Players then
					TycoonService.SetPass(player, key :: TycoonService.PassKey, true)
				elseif owns == nil then
					unknown[key] = info.Id
				end
				pending -= 1
			end)
		end
	end
	while pending > 0 and player.Parent == Players do
		task.wait(0.1)
	end
	if player.Parent ~= Players then
		return
	end
	passChecksDone[player] = true
	if next(unknown) == nil then
		return
	end
	-- Roblox is having trouble: tell the player and keep checking in the background,
	-- so a pass they paid for still turns on this session.
	TycoonService.Notify(player, "Roblox is slow right now: if you own game passes, they will turn on in a moment.", "info")
	for _ = 1, PASS_RECHECK_LIMIT do
		task.wait(PASS_RECHECK_SECONDS)
		if player.Parent ~= Players then
			return
		end
		for key, passId in unknown do
			local ok, owns = pcall(function()
				return MarketplaceService:UserOwnsGamePassAsync(player.UserId, passId)
			end)
			if ok then
				unknown[key] = nil
				if owns and player.Parent == Players then
					TycoonService.SetPass(player, key :: TycoonService.PassKey, true)
					local info = (Config.GamePasses :: any)[key] :: Config.GamePassInfo
					TycoonService.Notify(player, "Your " .. info.Name .. " pass is on!", "success")
				end
			end
		end
		if next(unknown) == nil then
			return
		end
	end
end

-- Confirms a pass purchase with Roblox before granting it, so a faked purchase
-- event cannot hand out perks. If Roblox cannot be reached the purchase event
-- is trusted, so paying players are never left waiting.
local function confirmPass(player: Player, passId: number): boolean
	local unreachable = false
	for attempt = 1, 3 do
		local ok, owns = pcall(function()
			return MarketplaceService:UserOwnsGamePassAsync(player.UserId, passId)
		end)
		if ok and owns then
			return true
		end
		unreachable = unreachable or not ok
		if player.Parent ~= Players then
			return false
		end
		if attempt < 3 then
			task.wait(attempt * 2)
		end
	end
	return unreachable
end

-- Waits until we know which passes the player owns (or the timeout passes).
function MarketService.WaitForPasses(player: Player, timeout: number?)
	local deadline = os.clock() + (timeout or 30)
	while not passChecksDone[player] and player.Parent == Players and os.clock() < deadline do
		task.wait(0.1)
	end
end

local function grantProduct(player: Player, data: Logic.PlayerData, productKey: string): string
	local product = (Config.Products :: any)[productKey] :: Config.ProductInfo
	local parts = {}
	if product.IncomeMinutes or product.Minimum then
		local ctx = TycoonService.GetContext(player)
		local amount = Logic.CashPackAmount(product, Logic.RewardIncome(data, ctx))
		Logic.AddCash(data, amount)
		table.insert(parts, Format.Money(amount))
	end
	if product.BoostSeconds then
		data.BoostSeconds += product.BoostSeconds
		table.insert(parts, Format.Time(product.BoostSeconds) .. " of 2x cash")
	end
	return table.concat(parts, " + ")
end

local function processReceipt(receipt: { [string]: any }): Enum.ProductPurchaseDecision
	local player = Players:GetPlayerByUserId(receipt.PlayerId)
	if not player then
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	-- Wait for the save however long it takes (a save still locked by the
	-- player's previous server can take about a minute). Roblox only calls this
	-- again on the player's next purchase or rejoin, so giving up early would
	-- leave them without what they paid for this session. If the save can't be
	-- loaded the player is kicked, which ends the wait.
	local data = DataService.WaitFor(player, 15 * 60)
	if not data or player.Parent ~= Players then
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	local purchaseId = tostring(receipt.PurchaseId)

	if Logic.HasReceipt(data, purchaseId) then
		-- Already granted. Only confirm once that grant is safely saved.
		if unsavedReceipts[purchaseId] then
			if DataService.IsPersistent(player) and not DataService.SaveNow(player) then
				return Enum.ProductPurchaseDecision.NotProcessedYet
			end
			unsavedReceipts[purchaseId] = nil
		end
		return Enum.ProductPurchaseDecision.PurchaseGranted
	end

	local productKey = productKeyById[receipt.ProductId]
	if not productKey then
		warn("[MarketService] Unknown product id " .. tostring(receipt.ProductId) .. " - add it to Config.Products")
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end

	local what = grantProduct(player, data, productKey)
	Logic.RecordReceipt(data, purchaseId)
	if type(receipt.CurrencySpent) == "number" then
		data.Stats.RobuxSpent += receipt.CurrencySpent
	end
	unsavedReceipts[purchaseId] = player.UserId
	TycoonService.Refresh(player)

	if DataService.IsPersistent(player) and not DataService.SaveNow(player) then
		-- The grant stays in memory (so a retry here won't double it) but we
		-- only confirm the purchase after it has been saved.
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	unsavedReceipts[purchaseId] = nil

	local product = (Config.Products :: any)[productKey] :: Config.ProductInfo
	TycoonService.Notify(player, "Thank you! You got " .. what .. "!", "reward")
	TycoonService.Announce(string.format("%s %s bought %s!", product.Icon, player.DisplayName, product.Name))
	return Enum.ProductPurchaseDecision.PurchaseGranted
end

function MarketService.Start()
	for key, info in Config.GamePasses :: { [string]: Config.GamePassInfo } do
		if info.Id ~= 0 then
			passKeyById[info.Id] = key :: TycoonService.PassKey
		end
	end
	for key, info in Config.Products :: { [string]: Config.ProductInfo } do
		if info.Id ~= 0 then
			productKeyById[info.Id] = key
		end
	end

	MarketplaceService.ProcessReceipt = processReceipt

	MarketplaceService.PromptGamePassPurchaseFinished:Connect(function(player: Player, passId: number, purchased: boolean)
		if not purchased then
			return
		end
		local key = passKeyById[passId]
		if not key or TycoonService.HasPass(player, key) then
			return
		end
		if not confirmPass(player, passId) then
			warn("[MarketService] Could not confirm pass " .. key .. " for " .. player.Name)
			if player.Parent == Players then
				TycoonService.Notify(player, "We could not confirm that purchase yet. If it is not active, please rejoin!", "error")
			end
			return
		end
		if player.Parent ~= Players or TycoonService.HasPass(player, key) then
			return
		end
		TycoonService.SetPass(player, key, true)
		local info = (Config.GamePasses :: any)[key] :: Config.GamePassInfo
		TycoonService.Notify(player, "Thank you! " .. info.Name .. " is now active!", "reward")
		TycoonService.Announce(string.format("%s %s bought %s!", info.Icon, player.DisplayName, info.Name))
	end)

	Players.PlayerAdded:Connect(function(player)
		checkPasses(player)
	end)
	for _, player in Players:GetPlayers() do
		task.spawn(checkPasses, player)
	end
	Players.PlayerRemoving:Connect(function(player)
		passChecksDone[player] = nil
		-- Anything unsaved is written by the leave-save; if that fails, Roblox
		-- simply offers the receipt again next time.
		for purchaseId, userId in unsavedReceipts do
			if userId == player.UserId then
				unsavedReceipts[purchaseId] = nil
			end
		end
	end)
end

return MarketService
