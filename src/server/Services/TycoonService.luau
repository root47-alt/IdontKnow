--!strict
--[[
	TycoonService
	=============
	The heart of the game on the server: income ticks, buying items, collecting
	cash, rebirths, the Slime Lab's upgrades, the stats the client UI reads (player attributes), the
	leaderboard on the player list and the name tags above heads.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Catalog = require(Shared:WaitForChild("Catalog"))
local Config = require(Shared:WaitForChild("Config"))
local Format = require(Shared:WaitForChild("Format"))
local Logic = require(Shared:WaitForChild("Logic"))
local Net = require(Shared:WaitForChild("Net"))

local Services = script.Parent
local Analytics = require(Services:WaitForChild("Analytics"))
local DataService = require(Services:WaitForChild("DataService"))
local PlotService = require(Services:WaitForChild("PlotService"))

type PlayerData = Logic.PlayerData
type Context = Logic.Context

export type PassKey = "DoubleCash" | "AutoCollect" | "TurboDroppers" | "VIP" | "NightShift"

local TycoonService = {}

local contexts: { [Player]: Context } = {}
local passes: { [Player]: { [string]: boolean } } = {}
local lastError: { [Player]: number } = {}
local lastRemote: { [Player]: { [string]: number } } = {}

-- Run just before a rebirth resets the player's cash and factory.
local beforeRebirth: { (Player, PlayerData) -> () } = {}

-- Set by OrdersService: called when a player collects cash (`auto`: the Auto
-- Collect pass did), and after every Refresh.
TycoonService.OnCollected = nil :: ((player: Player, data: PlayerData, auto: boolean) -> ())?
TycoonService.OnRefresh = nil :: ((player: Player, data: PlayerData) -> ())?
-- Set by MarketService: the bonuses a cash pack bought now would be sized
-- with (MarketService.RewardContext).
TycoonService.RewardContext = nil :: ((player: Player) -> Context)?

local notifyRemote: RemoteEvent
local announceRemote: RemoteEvent

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local function rateLimit(player: Player, key: string, seconds: number): boolean
	local map = lastRemote[player]
	if not map then
		map = {}
		lastRemote[player] = map
	end
	local now = os.clock()
	if map[key] and now - map[key] < seconds then
		return false
	end
	map[key] = now
	return true
end

-- `translate`: false if the text names a player (Roblox's automatic
-- translation would collect every name as a new string).
function TycoonService.Notify(player: Player, text: string, kind: string?, translate: boolean?)
	notifyRemote:FireClient(player, text, kind or "info", translate ~= false)
end

function TycoonService.Announce(text: string)
	announceRemote:FireAllClients(text)
end

-- `callback` runs just before a rebirth resets the player's cash and
-- factory, so anything still owed for the old factory can be settled first.
-- It must not yield.
function TycoonService.OnBeforeRebirth(callback: (Player, PlayerData) -> ())
	table.insert(beforeRebirth, callback)
end

function TycoonService.GetContext(player: Player): Context
	local ctx = contexts[player]
	if not ctx then
		ctx = Logic.NewContext()
		contexts[player] = ctx
	end
	return ctx
end

function TycoonService.HasPass(player: Player, key: PassKey): boolean
	local owned = passes[player]
	return owned ~= nil and owned[key] == true
end

local function ensureLeaderstats(player: Player): (IntValue, StringValue)
	local folder = player:FindFirstChild("leaderstats")
	if not folder then
		folder = Instance.new("Folder")
		folder.Name = "leaderstats"
		local rebirths = Instance.new("IntValue")
		rebirths.Name = "Rebirths"
		rebirths.Parent = folder
		local cash = Instance.new("StringValue")
		cash.Name = "Cash"
		cash.Value = "$0"
		cash.Parent = folder
		folder.Parent = player
	end
	return (folder :: Instance):WaitForChild("Rebirths") :: IntValue,
		(folder :: Instance):WaitForChild("Cash") :: StringValue
end

local function updateNameTag(player: Player)
	local character = player.Character
	if not character then
		return
	end
	local head = character:FindFirstChild("Head")
	if not head or not head:IsA("BasePart") then
		return
	end
	local data = DataService.Get(player)
	local vip = TycoonService.HasPass(player, "VIP")
	local tag = head:FindFirstChild("NameTag")
	if not tag then
		local gui = Instance.new("BillboardGui")
		gui.Name = "NameTag"
		gui.Size = UDim2.fromOffset(220, 56)
		gui.StudsOffset = Vector3.new(0, 2.6, 0)
		gui.MaxDistance = 90
		gui.LightInfluence = 0
		gui.ResetOnSpawn = false

		local nameLabel = Instance.new("TextLabel")
		nameLabel.Name = "PlayerName"
		nameLabel.BackgroundTransparency = 1
		nameLabel.Size = UDim2.new(1, 0, 0.55, 0)
		nameLabel.Font = Enum.Font.FredokaOne
		nameLabel.TextScaled = true
		nameLabel.TextStrokeTransparency = 0.3
		nameLabel.AutoLocalize = false -- (a player's name)
		nameLabel.Parent = gui

		local info = Instance.new("TextLabel")
		info.Name = "Info"
		info.BackgroundTransparency = 1
		info.Position = UDim2.fromScale(0, 0.55)
		info.Size = UDim2.new(1, 0, 0.45, 0)
		info.Font = Enum.Font.FredokaOne
		info.TextScaled = true
		info.TextColor3 = Color3.fromRGB(140, 255, 150)
		info.TextStrokeTransparency = 0.3
		info.Parent = gui

		gui.Parent = head
		tag = gui
	end
	local gui = tag :: BillboardGui
	local nameLabel = gui:FindFirstChild("PlayerName") :: TextLabel
	local info = gui:FindFirstChild("Info") :: TextLabel
	nameLabel.Text = if vip then "👑 " .. player.DisplayName else player.DisplayName
	nameLabel.TextColor3 = if vip then Color3.fromRGB(255, 215, 70) else Color3.new(1, 1, 1)
	local rebirths = if data then data.Rebirths else 0
	local rank = if rebirths > 0 then "♻️ Rebirth " .. tostring(rebirths) else "🟢 Slime Rookie"
	-- Starter Pack buyers keep a Founder tag next to their rank.
	info.Text = if data and data.StarterPack then "🏅 Founder · " .. rank else rank
	info.AutoLocalize = Format.Translatable(info.Text)

	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
	end
end

-- Pushes the latest numbers to the player's attributes (the client UI reads them).
function TycoonService.Refresh(player: Player)
	local data = DataService.Get(player)
	if not data then
		return
	end
	local ctx = TycoonService.GetContext(player)
	local income = Logic.IncomePerSecond(data, ctx, true)
	player:SetAttribute("Cash", data.Cash)
	player:SetAttribute("Income", income)
	player:SetAttribute("Multiplier", Logic.Multiplier(data, ctx, true))
	player:SetAttribute("GeneratorMultiplier", Logic.GeneratorMultiplier(data, ctx, true))
	-- The income the server sizes a cash pack or ad reward with, worked out
	-- as it does when it pays one: the better of this factory and the one
	-- from before the last rebirth, no 2x boost and no scheduled event. The
	-- shop shows amounts from this, so it shows what the player will get.
	local rewardContext = TycoonService.RewardContext
	player:SetAttribute("RewardIncome", Logic.ReturnIncome(data, if rewardContext then rewardContext(player) else ctx))
	player:SetAttribute("Rebirths", data.Rebirths)
	player:SetAttribute("RebirthPrice", Logic.RebirthPrice(data.Rebirths))
	player:SetAttribute("NextRebirthMultiplier", Logic.RebirthMultiplier(data.Rebirths + 1))
	-- The Slime Lab: Goo to spend, what a rebirth would give now, and the
	-- upgrade levels (the client works the costs and effects out from them).
	player:SetAttribute("Goo", data.Goo)
	player:SetAttribute("RebirthGoo", Logic.RebirthGoo(data))
	player:SetAttribute("HeadStartCash", Logic.HeadStartCash(data))
	player:SetAttribute("DropperSpeed", Logic.DropperSpeed(data))
	for key in Config.Lab.Upgrades do
		player:SetAttribute("Upgrade_" .. key, Logic.UpgradeLevel(data, key))
	end
	player:SetAttribute("BoostSeconds", data.BoostSeconds)
	player:SetAttribute("TotalEarned", data.TotalEarned)
	player:SetAttribute("BonusPercent", Logic.BonusPercent(ctx))
	player:SetAttribute("FriendsInServer", ctx.FriendsInServer)
	player:SetAttribute("OwnsEverything", Logic.OwnsEverything(data))
	-- The shop shows the Starter Pack only while it is on offer.
	player:SetAttribute("StarterPackOffered", Logic.StarterPackOffered(data))
	if data.StarterPack and player:GetAttribute("Founder") ~= true then
		player:SetAttribute("Founder", true)
		updateNameTag(player)
	end
	PlotService.SetBank(player, data.Bank)
	local rebirthValue, cashValue = ensureLeaderstats(player)
	rebirthValue.Value = data.Rebirths
	cashValue.Value = Format.Money(data.Cash)
	Analytics.Updated(player, data)
	local onRefresh = TycoonService.OnRefresh
	if onRefresh then
		onRefresh(player, data)
	end
end

function TycoonService.SetPass(player: Player, key: PassKey, owned: boolean)
	local map = passes[player]
	if not map then
		map = {}
		passes[player] = map
	end
	map[key] = owned
	local ctx = TycoonService.GetContext(player)
	if key == "DoubleCash" then
		ctx.DoubleCash = owned
	elseif key == "TurboDroppers" then
		ctx.TurboDroppers = owned
	elseif key == "VIP" then
		ctx.VIP = owned
		player:SetAttribute("VIP", owned)
		updateNameTag(player)
	end
	player:SetAttribute("Pass_" .. key, owned)
	TycoonService.Refresh(player)
end

---------------------------------------------------------------------------
-- Gameplay
---------------------------------------------------------------------------

local function onButtonTouched(player: Player, itemId: string)
	local data = DataService.Get(player)
	if not data then
		return
	end
	local ok, reason = Logic.TryPurchase(data, itemId)
	if ok then
		Analytics.ItemBought(player, data, itemId)
		PlotService.BuildItem(player, itemId)
		PlotService.RefreshButtons(player, data)
		Net.Event("ItemBuilt"):FireClient(player, itemId)
		TycoonService.Refresh(player)
	else
		local last = lastError[player]
		if not last or os.clock() - last > 1.5 then
			lastError[player] = os.clock()
			TycoonService.Notify(player, reason or "You can't buy that yet.", "error")
		end
	end
end

-- Still standing on a buy button: buys it once the player can afford it,
-- and says nothing until then (they were told when they stepped on it).
local function onButtonStanding(player: Player, itemId: string)
	local data = DataService.Get(player)
	local item = Catalog.Get(itemId)
	if data and item and Logic.IsUnlocked(data, item) and data.Cash >= Logic.ItemPrice(data.Rebirths, item) then
		onButtonTouched(player, itemId)
	end
end

-- Cash collected while standing on the pad and not shown yet, and when the
-- last small pop-up for it went out. A player who stays on the pad collects
-- about once a second: a big pop-up and a coin sound each time would be a
-- lot, so those collects are added up and shown now and then, quietly.
local QUIET_POPUP_SECONDS = 4
local quietCash: { [Player]: number } = {}
local quietShownAt: { [Player]: number } = {}

-- `standing`: the player is still on the pad (see PlotService), as opposed
-- to stepping onto it.
local function onCollectTouched(player: Player, standing: boolean)
	local data = DataService.Get(player)
	if not data then
		return
	end
	local amount = Logic.Collect(data)
	if amount > 0 then
		Analytics.Collected(player, data, amount, false)
		local onCollected = TycoonService.OnCollected
		if onCollected then
			onCollected(player, data, false)
		end
	end
	if standing then
		local waiting = (quietCash[player] or 0) + amount
		local shownAt = quietShownAt[player] or os.clock()
		quietShownAt[player] = shownAt
		if waiting >= 1 and os.clock() - shownAt >= QUIET_POPUP_SECONDS then
			-- (true: a small pop-up, without the coin sound)
			Net.Event("CashPopup"):FireClient(player, waiting, true)
			waiting = 0
			quietShownAt[player] = os.clock()
		end
		quietCash[player] = waiting
		if amount >= 1 then
			TycoonService.Refresh(player)
		end
		return
	end
	-- A fresh step onto the pad: the big pop-up, with anything that was
	-- still waiting to be shown.
	local shown = amount + (quietCash[player] or 0)
	quietCash[player] = nil
	quietShownAt[player] = os.clock()
	if amount >= 1 then
		Net.Event("CashPopup"):FireClient(player, shown)
		TycoonService.Refresh(player)
	end
end

local function onRebirth(player: Player): (boolean, string)
	if not rateLimit(player, "Rebirth", 1) then
		return false, "Slow down!"
	end
	local data = DataService.Get(player)
	if not data then
		return false, "Your save is still loading."
	end
	local can, why = Logic.CanRebirth(data)
	if not can then
		return false, why or "You can't rebirth yet."
	end
	for _, callback in beforeRebirth do
		callback(player, data)
	end
	local wallet = data.Cash
	local ok, reason, result = Logic.Rebirth(data)
	if not ok or not result then
		return false, reason or "You can't rebirth yet."
	end
	Analytics.Rebirthed(player, data, wallet, result.StartCash, result.PlaySeconds)
	PlotService.Rebuild(player, data)
	TycoonService.Refresh(player)
	updateNameTag(player)
	Net.Event("Rebirthed"):FireAllClients(player, data.Rebirths)
	TycoonService.Announce(string.format("♻️ %s just reached Rebirth %d!", player.DisplayName, data.Rebirths))
	task.spawn(DataService.SaveNow, player)
	local mult = Format.Multiplier(Logic.RebirthMultiplier(data.Rebirths))
	local unlock = ""
	if data.Rebirths == 1 then
		unlock = " You unlocked the Third Conveyor!"
	elseif data.Rebirths == 2 then
		unlock = " You unlocked the Golden Slime Statue!"
	elseif data.Rebirths == 3 then
		unlock = " You unlocked the Slime Rocket!"
	end
	-- (Sent on its own and not translated: the amount is different every time.)
	if result.Goo > 0 then
		TycoonService.Notify(
			player,
			"🧪 You got " .. Format.Number(result.Goo) .. " Goo for the Slime Lab!",
			"reward",
			false
		)
	end
	return true, "Rebirth complete! Your factory now earns " .. mult .. " cash." .. unlock
end

-- A Slime Lab upgrade, bought with Goo. `key` comes from the client: it is
-- checked here and again in Logic.TryBuyUpgrade, which also checks the cost.
local function onBuyUpgrade(player: Player, key: unknown): (boolean, string)
	if type(key) ~= "string" or #key > 32 or Config.Lab.Upgrades[key] == nil then
		return false, "That upgrade does not exist."
	end
	if not rateLimit(player, "Upgrade", 0.15) then
		return false, "Slow down!"
	end
	local data = DataService.Get(player)
	if not data then
		return false, "Your save is still loading."
	end
	local ok, reason = Logic.TryBuyUpgrade(data, key)
	if not ok then
		return false, reason or "You can't buy that yet."
	end
	Analytics.UpgradeBought(player, data, key)
	TycoonService.Refresh(player)
	-- No level number in the message: the client shows it as a toast, and a
	-- text with a number in it would be sent to the translator once for
	-- every level.
	return true, Config.Lab.Upgrades[key].Name .. " upgraded!"
end

local function onChangeSetting(player: Player, key: unknown, value: unknown)
	-- Check the key before using it anywhere (it comes from the client).
	if type(key) ~= "string" or type(value) ~= "boolean" or not table.find(Logic.SETTING_KEYS, key) then
		return
	end
	if not rateLimit(player, "Setting" .. key, 0.2) then
		return
	end
	local data = DataService.Get(player)
	if not data then
		return
	end
	local settings = data.Settings :: any
	if type(settings[key]) == "boolean" then
		settings[key] = value
		player:SetAttribute("Setting_" .. key, value)
	end
end

local function onDataLoaded(player: Player, data: PlayerData, persistent: boolean)
	TycoonService.GetContext(player)
	for _, key in Logic.SETTING_KEYS do
		player:SetAttribute("Setting_" .. key, (data.Settings :: any)[key])
	end
	PlotService.Rebuild(player, data)
	TycoonService.Refresh(player)
	updateNameTag(player)
	if not persistent then
		TycoonService.Notify(
			player,
			"Progress is NOT being saved (Studio: turn on Game Settings > Security > Studio Access to API Services).",
			"alert"
		)
	end
end

function TycoonService.Start()
	notifyRemote = Net.Event("Notify")
	announceRemote = Net.Event("Announce")

	PlotService.OnButtonTouched = onButtonTouched
	PlotService.OnCollectTouched = onCollectTouched
	PlotService.OnButtonStanding = onButtonStanding
	PlotService.OnPlotAssigned = function(player: Player)
		local data = DataService.Get(player)
		if data then
			PlotService.Rebuild(player, data)
			TycoonService.Refresh(player)
		end
	end

	Net.Function("RequestRebirth").OnServerInvoke = onRebirth
	Net.Function("BuyUpgrade").OnServerInvoke = onBuyUpgrade
	Net.Event("ChangeSetting").OnServerEvent:Connect(onChangeSetting)

	DataService.OnLoaded(onDataLoaded)

	local function onPlayerAdded(player: Player)
		TycoonService.GetContext(player)
		ensureLeaderstats(player)
		player.CharacterAdded:Connect(function(character)
			character:WaitForChild("Head", 10)
			updateNameTag(player)
		end)
		if player.Character then
			task.spawn(updateNameTag, player)
		end
	end
	Players.PlayerAdded:Connect(onPlayerAdded)
	for _, player in Players:GetPlayers() do
		task.spawn(onPlayerAdded, player)
	end
	Players.PlayerRemoving:Connect(function(player)
		-- After the other PlayerRemoving handlers (Roblox runs them in no set
		-- order): the save written as the player leaves can still pay offline
		-- earnings with their passes and bonuses.
		task.defer(function()
			contexts[player] = nil
			passes[player] = nil
			lastError[player] = nil
			lastRemote[player] = nil
			quietCash[player] = nil
			quietShownAt[player] = nil
		end)
	end)

	-- Income loop.
	task.spawn(function()
		while true do
			local dt = task.wait(Config.Economy.IncomeTickSeconds)
			dt = math.min(dt, 5) -- never pay out a huge lump after a server hitch
			for _, player in Players:GetPlayers() do
				local data = DataService.Get(player)
				if data and PlotService.GetPlot(player) then
					-- One player's problem must never stop everyone's income.
					local ok, err = pcall(function()
						local ctx = TycoonService.GetContext(player)
						local before = data.Cash
						Logic.Tick(data, ctx, dt, TycoonService.HasPass(player, "AutoCollect"))
						if data.Cash > before then
							Analytics.Collected(player, data, data.Cash - before, true)
							local onCollected = TycoonService.OnCollected
							if onCollected then
								onCollected(player, data, true)
							end
						end
						TycoonService.Refresh(player)
					end)
					if not ok then
						warn("[TycoonService] Income tick failed for " .. player.Name .. ": " .. tostring(err))
					end
				end
			end
		end
	end)
end

return TycoonService
