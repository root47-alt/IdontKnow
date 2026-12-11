--!strict
-- Robux shop: game passes and developer products.

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Format = require(Shared:WaitForChild("Format"))
local Logic = require(Shared:WaitForChild("Logic"))
local Net = require(Shared:WaitForChild("Net"))

local UI = script.Parent.Parent:WaitForChild("UI")
local Components = require(UI:WaitForChild("Components"))
local Theme = require(UI:WaitForChild("Theme"))
local Hud = require(script.Parent:WaitForChild("Hud"))
local Notify = require(script.Parent:WaitForChild("Notify"))

local player = Players.LocalPlayer

local Shop = {}

local priceCache: { [string]: number } = {}

type Card = {
	Key: string,
	IsPass: boolean,
	Info: any,
	PriceButton: TextButton,
	RewardLabel: TextLabel?,
}

local cards: { Card } = {}

local function fetchPrice(card: Card)
	local id = card.Info.Id
	if id == 0 then
		return
	end
	local cacheKey = (if card.IsPass then "pass" else "product") .. tostring(id)
	if priceCache[cacheKey] then
		return
	end
	task.spawn(function()
		local ok, info = pcall(function()
			return MarketplaceService:GetProductInfoAsync(id, if card.IsPass then Enum.InfoType.GamePass else Enum.InfoType.Product)
		end)
		if ok and type(info) == "table" and type(info.PriceInRobux) == "number" then
			priceCache[cacheKey] = info.PriceInRobux
			Shop.Refresh()
		end
	end)
end

local function priceText(card: Card): string
	local id = card.Info.Id
	if id == 0 then
		return "Soon"
	end
	local cacheKey = (if card.IsPass then "pass" else "product") .. tostring(id)
	local price = priceCache[cacheKey] or card.Info.SuggestedPrice
	return " R$ " .. Format.Commas(price)
end

function Shop.Refresh()
	local income = player:GetAttribute("Income")
	local incomeNumber = if type(income) == "number" then income else 0
	local boost = player:GetAttribute("BoostSeconds")
	if type(boost) == "number" and boost > 0 then
		incomeNumber /= Config.Economy.BoostMultiplier -- rewards are worked out without the boost
	end
	for _, card in cards do
		if card.IsPass and player:GetAttribute("Pass_" .. card.Key) == true then
			Components.SetText(card.PriceButton, "OWNED ✔")
			Components.Recolor(card.PriceButton, Theme.Colors.Gray)
		else
			Components.SetText(card.PriceButton, priceText(card))
			if card.Info.Id == 0 then
				Components.Recolor(card.PriceButton, Theme.Colors.Gray)
			else
				Components.Recolor(card.PriceButton, Theme.Colors.Green)
			end
		end
		local reward = card.RewardLabel
		if reward then
			local info = card.Info :: Config.ProductInfo
			if info.IncomeMinutes then
				local amount = Logic.CashPackAmount(info, incomeNumber)
				Components.SetText(reward, "Get " .. Format.Money(amount) .. " now!")
			elseif info.BoostSeconds then
				Components.SetText(reward, "Lasts " .. Format.Time(info.BoostSeconds))
			end
		end
	end
end

local function buy(card: Card)
	local id = card.Info.Id
	if id == 0 then
		Notify.Toast("This item is coming soon!", "info")
		return
	end
	if player:GetAttribute("DataLoaded") ~= true then
		Notify.Toast("Your save is still loading. Try again in a moment!", "info")
		return
	end
	if card.IsPass then
		if player:GetAttribute("Pass_" .. card.Key) == true then
			Notify.Toast("You already own " .. card.Info.Name .. "!", "info")
			return
		end
		-- Lets the server tell this purchase apart from a pass owned before
		-- (while Roblox is slow to say which passes the player owns).
		Net.Event("PromptingPass"):FireServer(card.Key)
		MarketplaceService:PromptGamePassPurchase(player, id)
	else
		MarketplaceService:PromptProductPurchase(player, id)
	end
end

-- Where a card's parts go. A standard card is a tall tile: icon, name,
-- description, then the price button along the bottom. On a compact screen
-- (see Components.IsCompact) it is a wide row with a finger-sized price button
-- on the right, so more than one card shows on a short phone screen.
local function cardLayout()
	local buy = Components.ButtonHeight(56)
	if Components.IsCompact() then
		local textWidth = UDim.new(1, -294) -- between the icon and the button
		return {
			Cell = UDim2.new(1, -4, 0, buy + 20),
			IconSize = UDim2.new(0, 64, 1, 0),
			IconPosition = UDim2.fromOffset(8, 0),
			NameSize = UDim2.new(0.5, -147, 0, 30),
			NamePosition = UDim2.fromOffset(80, 6),
			TextAlign = Enum.TextXAlignment.Left,
			DescriptionSize = UDim2.new(textWidth.Scale, textWidth.Offset, 0, 54),
			DescriptionPosition = UDim2.fromOffset(80, 38),
			RewardSize = UDim2.new(0.5, -147, 0, 30),
			RewardPosition = UDim2.new(0.5, -67, 0, 6),
			RewardAlign = Enum.TextXAlignment.Right,
			ButtonSize = UDim2.fromOffset(190, buy),
			ButtonPosition = UDim2.new(1, -10, 0.5, 0),
			ButtonAnchor = Vector2.new(1, 0.5),
		}
	end
	return {
		Cell = UDim2.fromOffset(255, 278),
		IconSize = UDim2.new(1, 0, 0, 56),
		IconPosition = UDim2.fromOffset(0, 6),
		NameSize = UDim2.new(1, -16, 0, 30),
		NamePosition = UDim2.fromOffset(8, 62),
		TextAlign = Enum.TextXAlignment.Center,
		DescriptionSize = UDim2.new(1, -20, 0, 68),
		DescriptionPosition = UDim2.fromOffset(10, 94),
		RewardSize = UDim2.new(1, -16, 0, 24),
		RewardPosition = UDim2.new(0, 8, 1, -buy - 34),
		RewardAlign = Enum.TextXAlignment.Center,
		ButtonSize = UDim2.new(1, -24, 0, buy),
		ButtonPosition = UDim2.new(0.5, 0, 1, -10),
		ButtonAnchor = Vector2.new(0.5, 1),
	}
end

local function makeCard(parent: Instance, key: string, info: any, isPass: boolean, order: number)
	local layout = cardLayout()
	local frame = Instance.new("Frame")
	frame.Name = key
	frame.LayoutOrder = order
	frame.BackgroundColor3 = Theme.Colors.PanelAlt
	Components.Corner(frame, 16)
	Components.Stroke(frame, 3)
	frame.Parent = parent

	Components.Label({ Parent = frame, Text = info.Icon, Size = layout.IconSize, Position = layout.IconPosition, TextSize = 46 })
	Components.Label({
		Parent = frame,
		Text = info.Name,
		Size = layout.NameSize,
		Position = layout.NamePosition,
		TextSize = 26,
		Color = Theme.Colors.TextDark,
		XAlign = layout.TextAlign,
		Fit = true,
	})
	Components.Label({
		Parent = frame,
		Text = info.Description,
		Size = layout.DescriptionSize,
		Position = layout.DescriptionPosition,
		TextSize = 19,
		Color = Theme.Colors.GrayDark,
		XAlign = layout.TextAlign,
		Wrapped = true,
		YAlign = Enum.TextYAlignment.Top,
		Fit = true,
	})
	local rewardLabel: TextLabel? = nil
	if not isPass then
		rewardLabel = Components.Label({
			Parent = frame,
			Text = "",
			Size = layout.RewardSize,
			Position = layout.RewardPosition,
			TextSize = 20,
			Color = Theme.Colors.GreenDark,
			XAlign = layout.RewardAlign,
			Fit = true,
		})
	end
	local card: Card
	local button = Components.Button({
		Parent = frame,
		Text = "R$",
		Size = layout.ButtonSize,
		Position = layout.ButtonPosition,
		AnchorPoint = layout.ButtonAnchor,
		Color = Theme.Colors.Green,
		TextSize = 26,
		OnClick = function()
			buy(card)
		end,
	})
	card = {
		Key = key,
		IsPass = isPass,
		Info = info,
		PriceButton = button,
		RewardLabel = rewardLabel,
	}
	table.insert(cards, card)
	fetchPrice(card)
end

local function sortedKeys(source: { [string]: any }): { string }
	local keys = {}
	for key in source do
		table.insert(keys, key)
	end
	table.sort(keys, function(a, b)
		return source[a].Order < source[b].Order
	end)
	return keys
end

function Shop.Start()
	local screen = Hud.Screen :: ScreenGui
	local size = Components.WindowSize(Vector2.new(900, 480), Vector2.new(1000, 540))
	local panel = Components.Panel(screen, "🛒 Shop", Theme.Colors.Gold, size)
	Shop.Panel = panel

	local tabHeight = Components.ButtonHeight(56)
	local tabs = Instance.new("Frame")
	tabs.Name = "Tabs"
	tabs.BackgroundTransparency = 1
	tabs.Size = UDim2.new(1, 0, 0, tabHeight)
	tabs.Parent = panel.Content

	local cell = cardLayout().Cell
	local gap = if Components.IsCompact() then 10 else 16
	local function scroller(name: string): ScrollingFrame
		local s = Components.Scroller(panel.Content, name)
		s.Position = UDim2.fromOffset(0, tabHeight + 8)
		s.Size = UDim2.new(1, 0, 1, -tabHeight - 8)
		local grid = Instance.new("UIGridLayout")
		grid.CellSize = cell
		grid.CellPadding = UDim2.fromOffset(gap, gap)
		grid.SortOrder = Enum.SortOrder.LayoutOrder
		grid.HorizontalAlignment = Enum.HorizontalAlignment.Center
		grid.Parent = s
		local pad = Instance.new("UIPadding")
		pad.PaddingTop = UDim.new(0, 6)
		pad.PaddingBottom = UDim.new(0, 6)
		pad.Parent = s
		return s
	end

	local passList = scroller("Passes")
	local productList = scroller("Products")
	productList.Visible = false

	local passTab: TextButton
	local productTab: TextButton
	local function show(passes: boolean)
		passList.Visible = passes
		productList.Visible = not passes
		Components.Recolor(passTab, if passes then Theme.Colors.Purple else Theme.Colors.Gray)
		Components.Recolor(productTab, if passes then Theme.Colors.Gray else Theme.Colors.Purple)
	end
	passTab = Components.Button({
		Parent = tabs,
		Text = "⭐ Game Passes",
		Size = UDim2.new(0.5, -8, 1, 0),
		Color = Theme.Colors.Purple,
		TextSize = 26,
		OnClick = function()
			show(true)
		end,
	})
	productTab = Components.Button({
		Parent = tabs,
		Text = "💵 Cash & Boosts",
		Size = UDim2.new(0.5, -8, 1, 0),
		Position = UDim2.new(0.5, 8, 0, 0),
		Color = Theme.Colors.Gray,
		TextSize = 26,
		OnClick = function()
			show(false)
		end,
	})

	for i, key in sortedKeys(Config.GamePasses :: any) do
		makeCard(passList, key, (Config.GamePasses :: any)[key], true, i)
	end
	for i, key in sortedKeys(Config.Products :: any) do
		makeCard(productList, key, (Config.Products :: any)[key], false, i)
	end

	panel.OnOpen(Shop.Refresh)
	for key in Config.GamePasses :: { [string]: Config.GamePassInfo } do
		player:GetAttributeChangedSignal("Pass_" .. key):Connect(Shop.Refresh)
	end
	player:GetAttributeChangedSignal("Income"):Connect(function()
		if panel.IsOpen() then
			Shop.Refresh()
		end
	end)
	-- The cash packs are worked out without the 2x boost, and the server says
	-- the income has changed before it says the boost has: work them out again
	-- when a boost starts or ends, or they would show double or half.
	local wasBoosted = player:GetAttribute("BoostSeconds")
	local boosted = type(wasBoosted) == "number" and wasBoosted > 0
	player:GetAttributeChangedSignal("BoostSeconds"):Connect(function()
		local seconds = player:GetAttribute("BoostSeconds")
		local now = type(seconds) == "number" and seconds > 0
		if now ~= boosted then
			boosted = now
			if panel.IsOpen() then
				Shop.Refresh()
			end
		end
	end)

	Hud.AddMenuButton("Shop", "🛒", "Shop", Theme.Colors.Gold, 1, function()
		Components.Toggle(panel)
	end)
	Shop.Refresh()
end

Shop.Panel = nil :: Components.Panel?

return Shop
