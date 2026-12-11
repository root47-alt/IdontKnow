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

local function checkPasses(player: Player)
	for key, info in Config.GamePasses :: { [string]: Config.GamePassInfo } do
		if info.Id ~= 0 then
			local ok, owns = pcall(function()
				return MarketplaceService:UserOwnsGamePassAsync(player.UserId, info.Id)
			end)
			if ok and owns and player.Parent == Players then
				TycoonService.SetPass(player, key :: TycoonService.PassKey, true)
			elseif not ok then
				warn("[MarketService] Could not check pass " .. key .. ": " .. tostring(owns))
			end
		end
	end
	if player.Parent == Players then
		passChecksDone[player] = true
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

-- Waits (briefly) until we know which passes the player owns.
function MarketService.WaitForPasses(player: Player, timeout: number?)
	local deadline = os.clock() + (timeout or 8)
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
	local data = DataService.WaitFor(player, 20)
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
