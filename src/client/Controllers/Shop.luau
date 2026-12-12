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

-- Prices come from Roblox only (MarketplaceService:GetProductInfoAsync). A
-- price can differ by country, so the number in Config is never shown: it
-- could disagree with Roblox's own purchase window. Until Roblox answers, the
-- button shows PRICE_UNKNOWN.
local PRICE_UNKNOWN = "R$ ..."
-- Seconds between tries while Roblox doesn't answer: 2, 4, 8... After
-- PRICE_TRIES tries in a row the item is only asked about again when the shop
-- opens (a wrong ID in Config never answers).
local PRICE_RETRY_FIRST = 2
local PRICE_TRIES = 6
local PRICE_REOPEN_GAP = 10 -- seconds between tries started by opening the shop

local priceCache: { [string]: number } = {}
-- Items Roblox says are not on sale (a pass taken off sale, say): no price.
local notForSale: { [string]: boolean } = {}
local asking: { [string]: boolean } = {}
local lastAsked: { [string]: number } = {}

type Card = {
	Key: string,
	IsPass: boolean,
	Info: any,
	Frame: Frame,
	Order: number,
	Outline: UIStroke,
	PriceButton: TextButton,
	RewardLabel: TextLabel?,
	CoverLabel: TextLabel?,
}

local cards: { Card } = {}
local showTab: ((passes: boolean) -> ())? = nil
local featured: Card? = nil -- the card Shop.OpenOn put first

local function cacheKeyOf(card: Card): string
	return (if card.IsPass then "pass" else "product") .. tostring(card.Info.Id)
end

-- Asks Roblox for the card's price until it answers or PRICE_TRIES tries
-- have failed, waiting longer each time.
local function fetchPrice(card: Card)
	local id = card.Info.Id
	if id == 0 then
		return
	end
	local cacheKey = cacheKeyOf(card)
	if (priceCache[cacheKey] and not notForSale[cacheKey]) or asking[cacheKey] then
		return
	end
	asking[cacheKey] = true
	task.spawn(function()
		local delay = PRICE_RETRY_FIRST
		for try = 1, PRICE_TRIES do
			lastAsked[cacheKey] = os.clock()
			local ok, info = pcall(function()
				return MarketplaceService:GetProductInfoAsync(
					id,
					if card.IsPass then Enum.InfoType.GamePass else Enum.InfoType.Product
				)
			end)
			if ok and type(info) == "table" and info.IsForSale == false then
				notForSale[cacheKey] = true
				break
			elseif ok and type(info) == "table" and type(info.PriceInRobux) == "number" then
				notForSale[cacheKey] = nil
				priceCache[cacheKey] = info.PriceInRobux
				break
			end
			if try < PRICE_TRIES then
				task.wait(delay)
				delay *= 2
			end
		end
		asking[cacheKey] = nil
		Shop.Refresh()
	end)
end

-- Opening the shop asks again about prices Roblox hasn't given yet.
local function fetchMissingPrices()
	local now = os.clock()
	for _, card in cards do
		if now - (lastAsked[cacheKeyOf(card)] or -math.huge) >= PRICE_REOPEN_GAP then
			fetchPrice(card)
		end
	end
end

local function priceText(card: Card): string
	if card.Info.Id == 0 then
		return "Soon"
	end
	if notForSale[cacheKeyOf(card)] then
		return "Not on sale"
	end
	local price = priceCache[cacheKeyOf(card)]
	return if price then " R$ " .. Format.Commas(price) else PRICE_UNKNOWN
end

function Shop.Refresh()
	-- The income the server sizes cash packs with (no 2x boost, no event).
	local income = player:GetAttribute("RewardIncome")
	local incomeNumber = if type(income) == "number" then income else 0
	local rebirthPrice = player:GetAttribute("RebirthPrice")
	for _, card in cards do
		if card.Info.OneTime then
			-- The Starter Pack: only while the server says it is on offer.
			card.Frame.Visible = player:GetAttribute("StarterPackOffered") == true
		end
		if card.IsPass and player:GetAttribute("Pass_" .. card.Key) == true then
			Components.SetText(card.PriceButton, "OWNED ✔")
			Components.Recolor(card.PriceButton, Theme.Colors.Gray)
		else
			Components.SetText(card.PriceButton, priceText(card))
			if card.Info.Id == 0 or notForSale[cacheKeyOf(card)] then
				Components.Recolor(card.PriceButton, Theme.Colors.Gray)
			else
				Components.Recolor(card.PriceButton, Theme.Colors.Green)
			end
		end
		local reward = card.RewardLabel
		if reward then
			local info = card.Info :: Config.ProductInfo
			if info.IncomeMinutes then
				local rebirths = player:GetAttribute("Rebirths")
				local amount =
					Logic.CashPackAmount(info, incomeNumber, if type(rebirths) == "number" then rebirths else 0)
				Components.SetText(reward, "Get " .. Format.Money(amount) .. " now!")
				-- Cash is for rebirths in the end, and a rebirth takes what is left
				-- over: say how far this pack goes towards the next one.
				local cover = card.CoverLabel
				if cover then
					Components.SetText(
						cover,
						Format.RebirthCover(amount, if type(rebirthPrice) == "number" then rebirthPrice else 0)
					)
				end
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
	if notForSale[cacheKeyOf(card)] then
		Notify.Toast(card.Info.Name .. " is not on sale right now.", "info")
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
			-- (Under the reward. Cash packs have one-line descriptions.)
			CoverSize = UDim2.new(0.5, -147, 0, 22),
			CoverPosition = UDim2.new(0.5, -67, 0, 64),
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
		CoverSize = UDim2.new(1, -16, 0, 20),
		CoverPosition = UDim2.new(0, 8, 1, -buy - 48),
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
	local outline = Components.Stroke(frame, 3)
	frame.Parent = parent

	Components.Label({
		Parent = frame,
		Text = info.Icon,
		Size = layout.IconSize,
		Position = layout.IconPosition,
		TextSize = 46,
	})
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
	local coverLabel: TextLabel? = nil
	if not isPass and info.IncomeMinutes then
		coverLabel = Components.Label({
			Parent = frame,
			Name = "Cover",
			Text = "",
			Size = layout.CoverSize,
			Position = layout.CoverPosition,
			TextSize = 16,
			Color = Theme.Colors.GrayDark,
			XAlign = layout.RewardAlign,
			Fit = true,
		})
	end
	if not isPass then
		rewardLabel = Components.Label({
			Parent = frame,
			Name = "Reward",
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
		Frame = frame,
		Order = order,
		Outline = outline,
		PriceButton = button,
		RewardLabel = rewardLabel,
		CoverLabel = coverLabel,
	}
	table.insert(cards, card)
	fetchPrice(card)
end

-- Puts the featured card back in its place.
local function unfeature()
	local card = featured
	if card then
		featured = nil
		card.Frame.LayoutOrder = card.Order
		card.Outline.Color = Theme.Colors.Outline
		card.Outline.Thickness = 3
	end
end

-- Opens the shop on one item: its tab, with its card first and outlined in
-- gold. Only the shop opens. Roblox's purchase window still takes a tap on the
-- card's price button.
function Shop.OpenOn(key: string)
	local panel = Shop.Panel
	local index = 0
	for i, each in cards do
		if each.Key == key then
			index = i
		end
	end
	if not panel or index == 0 then
		return
	end
	local card = cards[index]
	unfeature()
	card.Frame.LayoutOrder = -1
	card.Outline.Color = Theme.Colors.Gold
	card.Outline.Thickness = 6
	if showTab then
		showTab(card.IsPass)
	end
	local list = card.Frame.Parent
	if list and list:IsA("ScrollingFrame") then
		list.CanvasPosition = Vector2.zero
	end
	if not panel.IsOpen() then
		panel.Open()
	end
	featured = card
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
		local pad = s:FindFirstChildOfClass("UIPadding")
		if pad then
			pad.PaddingTop = UDim.new(0, 6)
			pad.PaddingBottom = UDim.new(0, 6)
		end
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
	showTab = show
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

	panel.OnOpen(function()
		unfeature() -- (Shop.OpenOn features its card after opening)
		fetchMissingPrices()
		Shop.Refresh()
	end)
	Hud.OpenShop = Shop.OpenOn
	player:GetAttributeChangedSignal("StarterPackOffered"):Connect(Shop.Refresh)
	player:GetAttributeChangedSignal("RebirthPrice"):Connect(function()
		if panel.IsOpen() then
			Shop.Refresh()
		end
	end)
	for key in Config.GamePasses :: { [string]: Config.GamePassInfo } do
		player:GetAttributeChangedSignal("Pass_" .. key):Connect(Shop.Refresh)
	end
	player:GetAttributeChangedSignal("RewardIncome"):Connect(function()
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
