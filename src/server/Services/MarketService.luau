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
-- Set once the first round of pass checks for a player has finished.
local passChecksDone: { [Player]: boolean } = {}
-- Passes Roblox has not told us about yet (key -> pass id). They are checked
-- again in the background until it does.
local unknownPasses: { [Player]: { [string]: number } } = {}

local PASS_CHECK_DELAYS = { 1, 3, 6, 10 } -- seconds between retries when Roblox can't be reached
local PASS_RECHECK_SECONDS = { 30, 60 } -- then in the background: after 30 s, then every minute

-- Passes that raise the factory's income, which sizes cash packs and offline earnings.
MarketService.IncomePasses = { "DoubleCash", "VIP", "TurboDroppers" } :: { TycoonService.PassKey }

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
	unknownPasses[player] = unknown
	-- All passes at once (Roblox batches concurrent ownership checks).
	for key, info in Config.GamePasses :: { [string]: Config.GamePassInfo } do
		if info.Id ~= 0 then
			pending += 1
			task.spawn(function()
				local ok, err = pcall(function()
					local passKey = key :: TycoonService.PassKey
					local owns = ownsPass(player, info.Id)
					if owns and player.Parent == Players then
						TycoonService.SetPass(player, passKey, true)
					elseif owns == nil and not TycoonService.HasPass(player, passKey) then
						unknown[key] = info.Id
					end
				end)
				if not ok then
					warn("[MarketService] Pass check error: " .. tostring(err))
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
	-- Roblox is having trouble. Tell the player, and keep checking for as long
	-- as they stay, so passes they paid for still turn on this session. Cash
	-- packs and offline earnings wait for the answer (see WaitForPassStatus).
	TycoonService.Notify(player, "Roblox is slow right now: game passes and offline cash may take a moment.", "info")
	local round = 0
	while next(unknown) ~= nil do
		round += 1
		task.wait(PASS_RECHECK_SECONDS[math.min(round, #PASS_RECHECK_SECONDS)])
		if player.Parent ~= Players then
			return
		end
		for key, passId in table.clone(unknown) do
			local ok, owns = pcall(function()
				return MarketplaceService:UserOwnsGamePassAsync(player.UserId, passId)
			end)
			if player.Parent ~= Players then
				return
			end
			-- Skip passes bought in game meanwhile (the purchase cleared them).
			if ok and unknown[key] then
				local passKey = key :: TycoonService.PassKey
				if owns and not TycoonService.HasPass(player, passKey) then
					TycoonService.SetPass(player, passKey, true)
					local info = (Config.GamePasses :: any)[key] :: Config.GamePassInfo
					TycoonService.Notify(player, "Your " .. info.Name .. " pass is on!", "success")
				end
				unknown[key] = nil
			end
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

-- True once Roblox has told us whether the player owns each of these passes.
local function passesKnown(player: Player, keys: { TycoonService.PassKey }): boolean
	if not passChecksDone[player] then
		return false
	end
	local unknown = unknownPasses[player]
	if unknown then
		for _, key in keys do
			if unknown[key] then
				return false
			end
		end
	end
	return true
end

-- Waits until Roblox has told us whether the player owns each of these passes.
-- That normally takes a moment; while Roblox is having trouble it lasts until
-- Roblox answers again. onSlow runs once if the wait takes more than a few
-- seconds. Returns false if the player left first.
function MarketService.WaitForPassStatus(player: Player, keys: { TycoonService.PassKey }, onSlow: (() -> ())?): boolean
	local slowAt = os.clock() + 5
	local slowCallback = onSlow
	while player.Parent == Players do
		if passesKnown(player, keys) then
			return true
		end
		if slowCallback and os.clock() >= slowAt then
			task.spawn(slowCallback)
			slowCallback = nil
		end
		task.wait(0.2)
	end
	return false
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
	local loaded = DataService.WaitFor(player, 15 * 60)
	if not loaded or player.Parent ~= Players then
		return Enum.ProductPurchaseDecision.NotProcessedYet
	end
	local data: Logic.PlayerData = loaded
	local purchaseId = tostring(receipt.PurchaseId)
	local productKey = productKeyById[receipt.ProductId]
	local product = if productKey then (Config.Products :: any)[productKey] :: Config.ProductInfo else nil

	-- Cash packs are sized from the player's income, which depends on their
	-- passes: wait until Roblox has said which ones they own, however long that
	-- takes, so a pack is never paid out at a lower rate.
	if product and product.IncomeMinutes and not Logic.HasReceipt(data, purchaseId) then
		local known = MarketService.WaitForPassStatus(player, MarketService.IncomePasses, function()
			TycoonService.Notify(player, "Thanks! Your purchase is safe and will arrive as soon as Roblox answers.", "info")
		end)
		local current = DataService.Get(player)
		if not known or not current then
			return Enum.ProductPurchaseDecision.NotProcessedYet
		end
		data = current
	end

	-- No waiting from here on, so the same purchase can't be granted twice.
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

	if not productKey or not product then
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
		local unknown = unknownPasses[player]
		if unknown then
			unknown[key] = nil
		end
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
		unknownPasses[player] = nil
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
