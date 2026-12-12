--!strict
--[[
	PlotService
	===========
	Hands every player a factory plot, builds the items they own (cloned from
	ServerStorage.Templates), shows the buy buttons they can afford to unlock
	next, and reports button / collector touches to TycoonService.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Catalog = require(Shared:WaitForChild("Catalog"))
local Format = require(Shared:WaitForChild("Format"))
local Logic = require(Shared:WaitForChild("Logic"))
local Net = require(Shared:WaitForChild("Net"))

type PlayerData = Logic.PlayerData

type Plot = {
	Id: number,
	Model: Model,
	Origin: BasePart,
	Items: Folder,
	Buttons: Folder,
	Owner: Player?,
}

local PlotService = {}

-- Set by TycoonService.
PlotService.OnButtonTouched = nil :: ((player: Player, itemId: string) -> ())?
-- `standing`: not a fresh touch, the player is still on the pad.
PlotService.OnCollectTouched = nil :: ((player: Player, standing: boolean) -> ())?
-- The player is still standing on a buy button they touched earlier (called
-- every STANDING_SECONDS): buys it if they can afford it by now.
PlotService.OnButtonStanding = nil :: ((player: Player, itemId: string) -> ())?
PlotService.OnPlotAssigned = nil :: ((player: Player) -> ())?

local plots: { Plot } = {}
local plotByPlayer: { [Player]: Plot } = {}
local waiting: { Player } = {}
local templates: Folder
local touchDebounce: { [Player]: { [string]: number } } = {}
local wrongPlotNotice: { [Player]: number } = {}
-- The pads of their own plot each player touched and may still be standing
-- on: a buy button's item id, or COLLECT for the collect pad. Roblox only
-- reports a touch when contact starts, so a player who stands still would
-- otherwise never collect again, nor get the machine they are waiting for.
local COLLECT = ""
local standing: { [Player]: { [BasePart]: string } } = {}
local STANDING_SECONDS = 0.75
-- How far past the pad's edge the middle of the character may be (a foot on
-- the pad puts the body's middle about this far out).
local STANDING_SLACK = 1.5

local BUTTON_COLOR = Color3.fromRGB(80, 230, 120)
-- How high a button's sign hangs above its pad, and the card behind its words.
local SIGN_HEIGHT = 3.6
local SIGN_CARD_COLOR = Color3.fromRGB(24, 26, 36)
local BUTTON_RIM = Color3.fromRGB(40, 44, 60)
local FREE_TEXT = "FREE"

local function playerFromHit(hit: BasePart): Player?
	local model = hit:FindFirstAncestorOfClass("Model")
	if not model then
		return nil
	end
	local player = Players:GetPlayerFromCharacter(model)
	if not player then
		return nil
	end
	local humanoid = model:FindFirstChildOfClass("Humanoid")
	if not humanoid or humanoid.Health <= 0 then
		return nil
	end
	return player
end

-- Touches are reported by the player's own device (it simulates their
-- character), so a cheat could claim to touch a pad from across the map. Only
-- count touches from a character the server sees near the pad (with some
-- slack for lag and jumping). A cheat can still move its own character onto a
-- pad, but that only buys what the player could buy anyway.
local TOUCH_REACH = 8
local function nearPad(player: Player, pad: BasePart): boolean
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not root or not root:IsA("BasePart") then
		return false
	end
	local offset = root.CFrame.Position - pad.CFrame.Position
	local reach = math.max(pad.Size.X, pad.Size.Y, pad.Size.Z) / 2 + TOUCH_REACH
	return Vector3.new(offset.X, 0, offset.Z).Magnitude <= reach and math.abs(offset.Y) <= 14
end

local function debounce(player: Player, key: string, seconds: number): boolean
	local map = touchDebounce[player]
	if not map then
		map = {}
		touchDebounce[player] = map
	end
	local now = os.clock()
	if map[key] and now - map[key] < seconds then
		return false
	end
	map[key] = now
	return true
end

-- Is the player's character standing on the pad (or hopping on it)? Stricter
-- than nearPad: inside the pad's outline, with a little slack.
local function onPad(player: Player, pad: BasePart): boolean
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	if not root or not root:IsA("BasePart") or not humanoid or humanoid.Health <= 0 then
		return false
	end
	if not pad:IsDescendantOf(workspace) then
		return false
	end
	-- Measured in the pad's own space, as a circle: the pads are flat discs
	-- (cylinders whose X axis points up), on plots that are turned, so a box
	-- along the world's axes would reach far past the disc's edge.
	local p = pad.CFrame:PointToObjectSpace(root.CFrame.Position)
	local size = pad.Size
	local height, across, along, thick = p.X, p.Y, p.Z, size.X
	local radius = math.min(size.Y, size.Z) / 2
	if math.abs(pad.CFrame.UpVector.Y) > math.abs(pad.CFrame.RightVector.Y) then
		-- (A pad that was not rolled over: its Y axis points up.)
		height, across, thick = p.Y, p.X, size.Y
		radius = math.min(size.X, size.Z) / 2
		if pad.CFrame.UpVector.Y < 0 then
			height = -height
		end
	elseif pad.CFrame.RightVector.Y < 0 then
		height = -height
	end
	local reach = radius + STANDING_SLACK
	return across * across + along * along <= reach * reach and height >= 0 and height <= thick / 2 + 9
end

local function standOn(player: Player, pad: BasePart, what: string)
	local pads = standing[player]
	if not pads then
		pads = {}
		standing[player] = pads
	end
	pads[pad] = what
end

-- Acts again for everyone still standing where they touched.
local function checkStanding()
	for player, pads in standing do
		local plot = plotByPlayer[player]
		for pad, what in pads do
			-- (pcall: a button that was bought or cleared away is destroyed.)
			local ok, still = pcall(function(): boolean
				return plot ~= nil and plot.Owner == player and pad:IsDescendantOf(plot.Model) and onPad(player, pad)
			end)
			if not ok or not still then
				pads[pad] = nil
			elseif what == COLLECT then
				local callback = PlotService.OnCollectTouched
				if callback and debounce(player, "Collect", 0.5) then
					callback(player, true)
				end
			else
				local callback = PlotService.OnButtonStanding
				if callback then
					callback(player, what)
				end
			end
		end
		if next(pads) == nil then
			standing[player] = nil
		end
	end
end

local function notifyWrongPlot(player: Player, plot: Plot)
	local last = wrongPlotNotice[player]
	if last and os.clock() - last < 6 then
		return
	end
	wrongPlotNotice[player] = os.clock()
	local own = plotByPlayer[player]
	local ownerName = if plot.Owner then plot.Owner.DisplayName else "nobody"
	local text = string.format("This factory belongs to %s!", ownerName)
	if own then
		-- (The gates show their owner's name, not a number.)
		text ..= " Yours has your name over its gate."
	end
	-- (false: the text names a player, so it must not be translated)
	Net.Event("Notify"):FireClient(player, text, "error", false)
end

---------------------------------------------------------------------------
-- Owner sign
---------------------------------------------------------------------------

local function setSign(plot: Plot)
	local text = if plot.Owner then plot.Owner.DisplayName .. "'s Slime Factory" else "Empty Factory"
	plot.Model:SetAttribute("OwnerUserId", if plot.Owner then plot.Owner.UserId else 0)
	plot.Model:SetAttribute("OwnerName", if plot.Owner then plot.Owner.DisplayName else "")
	for _, d in plot.Model:GetDescendants() do
		if d:IsA("TextLabel") and d.Name == "OwnerLabel" then
			d.AutoLocalize = plot.Owner == nil -- (not a player's name)
			d.Text = text
		end
	end
end

---------------------------------------------------------------------------
-- Building
---------------------------------------------------------------------------

local function buildItem(plot: Plot, itemId: string, fresh: boolean)
	if plot.Items:FindFirstChild(itemId) then
		return
	end
	local template = templates:FindFirstChild(itemId)
	if not template or not template:IsA("Model") then
		warn("[PlotService] Missing template for item " .. itemId)
		return
	end
	local model = template:Clone()
	model:PivotTo(plot.Origin.CFrame)
	model:SetAttribute("Fresh", fresh)
	model.Parent = plot.Items
end

local function makeButton(plot: Plot, item: Catalog.Item, price: number)
	local pos = item.Button :: { number }
	local origin = plot.Origin.CFrame
	local flat = CFrame.Angles(0, 0, math.rad(90))

	local model = Instance.new("Model")
	model.Name = item.Id
	model:SetAttribute("ItemId", item.Id)
	model:SetAttribute("Price", price)

	local rim = Instance.new("Part")
	rim.Name = "Rim"
	rim.Shape = Enum.PartType.Cylinder
	rim.Size = Vector3.new(0.5, 5.6, 5.6)
	rim.CFrame = origin * CFrame.new(pos[1], 0.25, pos[2]) * flat
	rim.Color = BUTTON_RIM
	rim.Material = Enum.Material.SmoothPlastic
	rim.Anchored = true
	rim.CanCollide = false
	rim.CanQuery = false
	rim.CastShadow = false -- (a flat disc on the ground: nothing to shade)
	rim.Parent = model

	local pad = Instance.new("Part")
	pad.Name = "Pad"
	pad.Shape = Enum.PartType.Cylinder
	pad.Size = Vector3.new(0.6, 4.6, 4.6)
	pad.CFrame = origin * CFrame.new(pos[1], 0.35, pos[2]) * flat
	pad.Color = BUTTON_COLOR
	pad.Material = Enum.Material.Neon
	pad.Anchored = true
	pad.CanCollide = false
	pad.CastShadow = false
	pad.Parent = model

	local anchor = Instance.new("Attachment")
	anchor.Name = "GuideTarget"
	anchor.Parent = pad

	-- The sign hangs on an upright point straight above the pad. (In Roblox a
	-- BillboardGui's StudsOffsetWorldSpace turns with the part it is on: on
	-- this disc, a cylinder lying on its side, it put the price in the floor.)
	local signPoint = Instance.new("Attachment")
	signPoint.Name = "SignPoint"
	signPoint.CFrame = pad.CFrame:ToObjectSpace(CFrame.new(pad.CFrame.Position + Vector3.new(0, SIGN_HEIGHT, 0)))
	signPoint.Parent = pad

	local gui = Instance.new("BillboardGui")
	gui.Name = "Label"
	gui.Adornee = signPoint
	gui.Size = UDim2.fromScale(9, 3.2)
	gui.MaxDistance = 70
	gui.LightInfluence = 0
	gui.Parent = pad

	-- A dark card behind the words: light text alone is hard to read over the
	-- bright factory floor. Nearly solid: drawn on top (near the player, see
	-- PlotVisuals) it shows more of the white floor, and a red price needs the
	-- contrast.
	local card = Instance.new("Frame")
	card.Name = "Card"
	card.BackgroundColor3 = SIGN_CARD_COLOR
	card.BackgroundTransparency = 0.1
	card.BorderSizePixel = 0
	card.Size = UDim2.fromScale(1, 1)
	card.ZIndex = 1
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0.25, 0)
	corner.Parent = card
	card.Parent = gui

	local nameLabel = Instance.new("TextLabel")
	nameLabel.Name = "ItemName"
	nameLabel.BackgroundTransparency = 1
	nameLabel.ZIndex = 2
	nameLabel.Size = UDim2.fromScale(1, 0.5)
	nameLabel.Font = Enum.Font.FredokaOne
	nameLabel.TextScaled = true
	nameLabel.TextColor3 = Color3.new(1, 1, 1)
	nameLabel.TextStrokeTransparency = 0.2
	nameLabel.Text = item.Name
	nameLabel.Parent = gui

	local priceLabel = Instance.new("TextLabel")
	priceLabel.Name = "Price"
	priceLabel.BackgroundTransparency = 1
	priceLabel.ZIndex = 2
	priceLabel.Position = UDim2.fromScale(0, 0.5)
	priceLabel.Size = UDim2.fromScale(1, 0.5)
	priceLabel.Font = Enum.Font.FredokaOne
	priceLabel.TextScaled = true
	priceLabel.TextColor3 = Color3.fromRGB(120, 255, 140)
	priceLabel.TextStrokeTransparency = 0.2
	priceLabel.Text = if price <= 0 then FREE_TEXT else Format.Money(price)
	priceLabel.AutoLocalize = Format.Translatable(priceLabel.Text)
	priceLabel.Parent = gui

	pad.Touched:Connect(function(hit)
		local player = playerFromHit(hit)
		if not player then
			return
		end
		if not nearPad(player, pad) then
			return
		end
		if plot.Owner ~= player then
			notifyWrongPlot(player, plot)
			return
		end
		standOn(player, pad, item.Id)
		if not debounce(player, item.Id, 0.6) then
			return
		end
		local callback = PlotService.OnButtonTouched
		if callback then
			callback(player, item.Id)
		end
	end)

	model.Parent = plot.Buttons
end

local function clearPlot(plot: Plot)
	plot.Items:ClearAllChildren()
	plot.Buttons:ClearAllChildren()
	plot.Model:SetAttribute("Bank", 0)
	plot.Model:SetAttribute("Rebirths", 0)
end

---------------------------------------------------------------------------
-- Public API
---------------------------------------------------------------------------

function PlotService.GetPlot(player: Player): Plot?
	return plotByPlayer[player]
end

function PlotService.GetPlotModel(player: Player): Model?
	local plot = plotByPlayer[player]
	return if plot then plot.Model else nil
end

-- Shows exactly the buttons the player may buy next.
function PlotService.RefreshButtons(player: Player, data: PlayerData)
	local plot = plotByPlayer[player]
	if not plot then
		return
	end
	local wanted: { [string]: boolean } = {}
	for _, item in Catalog.Items do
		if Logic.IsUnlocked(data, item) then
			wanted[item.Id] = true
		end
	end
	-- Machines cost more after a few rebirths (Logic.ItemPrice), so a button
	-- left from before a rebirth is replaced when its price has changed.
	local prices: { [string]: number } = {}
	for id in wanted do
		local item = Catalog.Get(id)
		if item then
			prices[id] = Logic.ItemPrice(data.Rebirths, item)
		end
	end
	for _, child in plot.Buttons:GetChildren() do
		if not wanted[child.Name] or child:GetAttribute("Price") ~= prices[child.Name] then
			child:Destroy()
		end
	end
	for id, price in prices do
		if not plot.Buttons:FindFirstChild(id) then
			local item = Catalog.Get(id)
			if item then
				makeButton(plot, item, price)
			end
		end
	end
end

-- Builds one newly bought item (with the client's build animation).
function PlotService.BuildItem(player: Player, itemId: string)
	local plot = plotByPlayer[player]
	if plot then
		buildItem(plot, itemId, true)
	end
end

-- Rebuilds the whole plot from save data (on join and after a rebirth).
function PlotService.Rebuild(player: Player, data: PlayerData)
	local plot = plotByPlayer[player]
	if not plot then
		return
	end
	clearPlot(plot)
	for _, item in Catalog.Items do
		if data.Owned[item.Id] then
			buildItem(plot, item.Id, false)
		end
	end
	plot.Model:SetAttribute("Rebirths", data.Rebirths)
	PlotService.RefreshButtons(player, data)
end

function PlotService.SetBank(player: Player, amount: number)
	local plot = plotByPlayer[player]
	if plot then
		plot.Model:SetAttribute("Bank", math.floor(amount))
	end
end

function PlotService.TeleportHome(player: Player)
	local plot = plotByPlayer[player]
	local character = player.Character
	if not plot or not character then
		return
	end
	local spawn = plot.Model:FindFirstChild("Spawn")
	if spawn and spawn:IsA("BasePart") then
		character:PivotTo(spawn.CFrame + Vector3.new(0, 3.5, 0))
	end
end

local function onCharacterAdded(player: Player, character: Model)
	character:WaitForChild("HumanoidRootPart", 10)
	task.wait(0.1)
	if character.Parent and plotByPlayer[player] then
		PlotService.TeleportHome(player)
	end
end

local function assign(player: Player): boolean
	for _, plot in plots do
		if plot.Owner == nil then
			plot.Owner = player
			plotByPlayer[player] = plot
			clearPlot(plot)
			setSign(plot)
			player:SetAttribute("PlotId", plot.Id)
			player:SetAttribute("WaitingForPlot", nil)
			if player.Character then
				task.spawn(PlotService.TeleportHome, player)
			end
			-- Let TycoonService build the plot if the save is already loaded.
			task.defer(function()
				local callback = PlotService.OnPlotAssigned
				if callback and plotByPlayer[player] == plot then
					callback(player)
				end
			end)
			return true
		end
	end
	return false
end

local function release(player: Player)
	local plot = plotByPlayer[player]
	plotByPlayer[player] = nil
	touchDebounce[player] = nil
	wrongPlotNotice[player] = nil
	standing[player] = nil
	local index = table.find(waiting, player)
	if index then
		table.remove(waiting, index)
	end
	if not plot then
		return
	end
	plot.Owner = nil
	clearPlot(plot)
	setSign(plot)
	-- Somebody waiting for a plot? (Only happens if the server holds more
	-- players than there are plots.)
	local nextPlayer = table.remove(waiting, 1)
	if nextPlayer and nextPlayer.Parent == Players then
		assign(nextPlayer)
	end
end

function PlotService.Start()
	local folder = Workspace:WaitForChild("Plots")
	templates = ServerStorage:WaitForChild("Templates") :: Folder

	-- Templates are modelled around the plot origin (0, 0, 0).
	for _, template in templates:GetChildren() do
		if template:IsA("Model") then
			template.WorldPivot = CFrame.new()
		end
	end

	for _, model in folder:GetChildren() do
		if model:IsA("Model") then
			local origin = model:FindFirstChild("Origin")
			local items = model:FindFirstChild("Items")
			local buttons = model:FindFirstChild("Buttons")
			if
				origin
				and origin:IsA("BasePart")
				and items
				and items:IsA("Folder")
				and buttons
				and buttons:IsA("Folder")
			then
				local id = model:GetAttribute("PlotId")
				table.insert(plots, {
					Id = if type(id) == "number" then id else #plots + 1,
					Model = model,
					Origin = origin,
					Items = items,
					Buttons = buttons,
					Owner = nil,
				})
			else
				warn("[PlotService] Plot is missing parts: " .. model:GetFullName())
			end
		end
	end
	table.sort(plots, function(a: Plot, b: Plot): boolean
		return a.Id < b.Id
	end)

	for _, plot in plots do
		clearPlot(plot)
		setSign(plot)
		local pad = plot.Model:FindFirstChild("CollectPad")
		if pad and pad:IsA("BasePart") then
			pad.Touched:Connect(function(hit)
				local player = playerFromHit(hit)
				if not player or plot.Owner ~= player or not nearPad(player, pad) then
					return
				end
				standOn(player, pad, COLLECT)
				if not debounce(player, "Collect", 0.5) then
					return
				end
				local callback = PlotService.OnCollectTouched
				if callback then
					callback(player, false)
				end
			end)
		end
	end

	local function onPlayerAdded(player: Player)
		if not assign(player) then
			-- Only happens if the server holds more players than there are plots
			-- (set Max Players to the number of plots when publishing).
			table.insert(waiting, player)
			player:SetAttribute("WaitingForPlot", true)
			Net.Event("Notify")
				:FireClient(player, "All factories are taken! You will get one as soon as somebody leaves.", "info")
		end
		player.CharacterAdded:Connect(function(character)
			onCharacterAdded(player, character)
		end)
		if player.Character then
			task.spawn(onCharacterAdded, player, player.Character)
		end
	end

	task.spawn(function()
		while true do
			task.wait(STANDING_SECONDS)
			local ok, err = pcall(checkStanding)
			if not ok then
				warn("[PlotService] " .. tostring(err))
			end
		end
	end)

	Players.PlayerAdded:Connect(onPlayerAdded)
	Players.PlayerRemoving:Connect(release)
	for _, player in Players:GetPlayers() do
		task.spawn(onPlayerAdded, player)
	end
end

return PlotService
