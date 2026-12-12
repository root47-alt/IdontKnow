--!strict
--[[
	Client-side plot polish:
	  * collector / cash register read-outs on every plot
	  * build animation when an item is bought
	  * own buy buttons turn red when unaffordable
	  * own signs near the player are drawn over them, and don't sweep over the
	    screen when they walk away
	  * the guide beam pointing at the next thing to do
	  * floating "+$" over generators
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Catalog = require(Shared:WaitForChild("Catalog"))
local Format = require(Shared:WaitForChild("Format"))
local Guide = require(Shared:WaitForChild("Guide"))
local Net = require(Shared:WaitForChild("Net"))

local Effects = require(script.Parent:WaitForChild("Effects"))
local Sound = require(script.Parent:WaitForChild("Sound"))

local player = Players.LocalPlayer

local PlotVisuals = {}

local AFFORD = Color3.fromRGB(80, 230, 120)
local TOO_EXPENSIVE = Color3.fromRGB(235, 80, 90)

local function num(instance: Instance, name: string): number
	local v = instance:GetAttribute(name)
	return if type(v) == "number" then v else 0
end

local function ownPlot(): Model?
	local id = player:GetAttribute("PlotId")
	if type(id) ~= "number" then
		return nil
	end
	local plots = Workspace:FindFirstChild("Plots")
	local plot = plots and plots:FindFirstChild("Plot" .. tostring(id))
	return if plot and plot:IsA("Model") then plot else nil
end

---------------------------------------------------------------------------
-- Build animation
---------------------------------------------------------------------------

-- Floors, belts and other wide flat parts: a player may be standing right
-- where they appear, so they fade in place instead of dropping in.
local function isWideAndFlat(part: BasePart): boolean
	local cf, size = part.CFrame, part.Size
	local height = math.abs(cf.RightVector.Y) * size.X
		+ math.abs(cf.UpVector.Y) * size.Y
		+ math.abs(cf.LookVector.Y) * size.Z
	local footprint = size.X * size.Y * size.Z / math.max(height, 0.05)
	return height <= 1.5 and footprint >= 24
end

local BUILD_TIME = 0.35
-- How long after a bought item appears its parts may still be arriving. On
-- Roblox a model can replicate before its parts do; those are animated as well.
local LATE_PART_TIME = 3

-- Hides one part of a new item and brings it in after delayTime. Parts drop
-- into place when `drop` is set; otherwise they fade in where they stand.
local function animatePart(part: BasePart, delayTime: number, drop: boolean)
	local targetCF = part.CFrame
	local targetT = part.Transparency
	local collide = part.CanCollide
	if drop then
		part.CFrame = targetCF + Vector3.new(0, 4, 0)
	end
	-- No collisions while animating, so nothing shoves the player around.
	part.CanCollide = false
	part.Transparency = 1
	task.delay(delayTime, function()
		local info = TweenInfo.new(BUILD_TIME, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
		local goal: { [string]: any } = { Transparency = targetT }
		if drop then
			goal.CFrame = targetCF
		end
		TweenService:Create(part, info, goal):Play()
		task.delay(BUILD_TIME + 0.05, function()
			if part.Parent then
				part.CFrame = targetCF
				part.Transparency = targetT
				part.CanCollide = collide
			end
		end)
	end)
end

local function animateBuild(model: Instance)
	local count = 0
	local center: Vector3? = nil
	local sparkled = false
	local function sparkleSoon()
		if sparkled then
			return
		end
		sparkled = true
		task.delay(0.3, function()
			if center then
				Effects.Sparkle(center, Color3.fromRGB(150, 255, 140), 40)
			end
		end)
	end
	local function add(part: BasePart, late: boolean)
		count += 1
		local position = part.Position
		center = if center then center:Lerp(position, 1 / count) else position
		-- Parts holding attachments stay put (the slime visuals read them). So
		-- do late parts: their attachments may not have arrived yet.
		local drop = not late and not part:FindFirstChildOfClass("Attachment") and not isWideAndFlat(part)
		animatePart(part, if late then 0 else math.min(0.6, count * 0.015), drop)
		sparkleSoon()
	end
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			add(d, false)
		end
	end
	local connection = model.DescendantAdded:Connect(function(d)
		if d:IsA("BasePart") then
			add(d, true)
		end
	end)
	task.delay(LATE_PART_TIME, function()
		connection:Disconnect()
	end)
end

---------------------------------------------------------------------------
-- Read-outs
---------------------------------------------------------------------------

local function hookPlot(plot: Model)
	local pad = plot:FindFirstChild("CollectPad")
	local gui = pad and pad:FindFirstChild("CollectGui")
	local amountLabel = gui and gui:FindFirstChild("Amount")
	local register = plot:FindFirstChild("CashRegister")
	local bankLabel = register and register:FindFirstChild("BankAmount", true)

	local function updateBank()
		local text = Format.Money(num(plot, "Bank"))
		if amountLabel and amountLabel:IsA("TextLabel") then
			amountLabel.Text = text
		end
		if bankLabel and bankLabel:IsA("TextLabel") then
			bankLabel.Text = text
		end
	end
	plot:GetAttributeChangedSignal("Bank"):Connect(updateBank)
	updateBank()

	local items = plot:WaitForChild("Items", 10)
	if items then
		items.ChildAdded:Connect(function(child)
			task.defer(function()
				if child:GetAttribute("Fresh") == true then
					animateBuild(child)
				end
			end)
		end)
	end
end

---------------------------------------------------------------------------
-- Buttons + guide
---------------------------------------------------------------------------

local function colorButtons()
	local plot = ownPlot()
	if not plot then
		return
	end
	local buttons = plot:FindFirstChild("Buttons")
	if not buttons then
		return
	end
	local cash = num(player, "Cash")
	for _, button in buttons:GetChildren() do
		local price = button:GetAttribute("Price")
		-- A button whose price hasn't arrived yet is left as it is, instead of
		-- being shown as affordable.
		if type(price) == "number" then
			local affordable = cash >= price
			local pad = button:FindFirstChild("Pad")
			if pad and pad:IsA("BasePart") then
				pad.Color = if affordable then AFFORD else TOO_EXPENSIVE
			end
			local priceLabel = button:FindFirstChild("Price", true)
			if priceLabel and priceLabel:IsA("TextLabel") then
				priceLabel.TextColor3 = if affordable
					then Color3.fromRGB(120, 255, 140)
					else Color3.fromRGB(255, 120, 120)
			end
		end
	end
end

-- Colours the buttons once, a moment later, however many times it is asked to
-- in the meantime (a new button's pad and price label can each arrive on their own).
local colorQueued = false
local function colorButtonsSoon()
	if colorQueued then
		return
	end
	colorQueued = true
	task.defer(function()
		colorQueued = false
		colorButtons()
	end)
end

-- The signs on the player's own plot, every frame:
--   * One near the player is drawn over everything else. They walk straight at
--     a pad with the camera behind them, so their own head and name tag are
--     between the camera and the price, and still are when they stand on it.
--   * One they have walked past is not, and is hidden while it is close to the
--     camera: leaving a pad they lead the camera right past its sign, and the
--     card would sweep over the screen in front of them.
local SIGN_ON_TOP = 25 -- studs from the player
local ON_GOLD_PAD = 5 -- studs from its sign: the cash is collected, so nothing to read
local SIGN_PASSED = 3 -- studs behind the player (on the pad they haven't passed it)
local SIGN_IN_THE_WAY = 0.75 -- of the distance from the camera to the player...
local SIGN_IN_THE_WAY_MAX = 12 -- ...and no more studs than this (zoomed out, it isn't in the way)

local function updateSigns()
	local plot = ownPlot()
	local camera = Workspace.CurrentCamera
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not plot or not camera or not root or not root:IsA("BasePart") then
		return
	end
	local eye, here, facing = camera.CFrame.Position, root.CFrame.Position, root.CFrame.LookVector
	local inTheWay = math.min((here - eye).Magnitude * SIGN_IN_THE_WAY, SIGN_IN_THE_WAY_MAX)
	-- (nearest: on top only from this many studs on.)
	local function update(pad: Instance?, name: string, nearest: number)
		local gui = pad and pad:FindFirstChild(name)
		local point = pad and pad:FindFirstChild("SignPoint")
		if gui and gui:IsA("BillboardGui") and point and point:IsA("Attachment") then
			local at = point.WorldPosition
			local away = (at - here).Magnitude
			local passed = (at - here):Dot(facing) < -SIGN_PASSED
			gui.AlwaysOnTop = not passed and away >= nearest and away < SIGN_ON_TOP
			gui.Enabled = not passed or (at - eye).Magnitude >= inTheWay
		end
	end
	update(plot:FindFirstChild("CollectPad"), "CollectGui", ON_GOLD_PAD)
	local buttons = plot:FindFirstChild("Buttons")
	if buttons then
		for _, button in buttons:GetChildren() do
			update(button:FindFirstChild("Pad"), "Label", 0)
		end
	end
end

local beam: Beam? = nil
local fromAttachment: Attachment? = nil

local function ensureBeam(): (Beam?, Attachment?)
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not root then
		return nil, nil
	end
	if not fromAttachment or fromAttachment.Parent ~= root then
		local a = Instance.new("Attachment")
		a.Name = "GuideFrom"
		-- A beam curves along its attachments' X axis: point it up so the
		-- guide arcs over the ground instead of swinging sideways.
		a.CFrame = CFrame.new(0, -2, 0) * CFrame.Angles(0, 0, math.rad(90))
		a.Parent = root
		fromAttachment = a
	end
	if not beam then
		local b = Instance.new("Beam")
		b.Name = "GuideBeam"
		b.Color = ColorSequence.new(Color3.fromRGB(120, 255, 120), Color3.fromRGB(255, 240, 120))
		b.Width0 = 1.4
		b.Width1 = 0.6
		b.FaceCamera = true
		b.LightEmission = 1
		b.LightInfluence = 0
		b.Segments = 12
		b.CurveSize0 = 4
		b.CurveSize1 = -4
		b.Transparency = NumberSequence.new(0.25)
		b.Parent = Workspace.Terrain
		beam = b
	end
	return beam, fromAttachment
end

-- Whether the player's own factory has an item built.
function PlotVisuals.Owns(itemId: string): boolean
	local plot = ownPlot()
	local items = plot and plot:FindFirstChild("Items")
	return items ~= nil and items:FindFirstChild(itemId) ~= nil
end

-- Cash waiting on the player's own plot, to collect.
function PlotVisuals.Bank(): number
	local plot = ownPlot()
	return if plot then num(plot, "Bank") else 0
end

-- What the guide (Shared.Guide) says to do next on the player's own plot,
-- from the buttons there and the player's cash. Also read by the goals strip.
function PlotVisuals.GuideChoice(): Guide.Choice?
	local plot = ownPlot()
	local buttons = plot and plot:FindFirstChild("Buttons")
	if not plot or not buttons then
		return nil
	end
	local ids = {}
	for _, button in buttons:GetChildren() do
		table.insert(ids, button.Name)
	end
	-- The buttons carry the price the server will ask, which is more than
	-- the catalog's after a few rebirths.
	local function priceOf(item: Catalog.Item): number
		local button = buttons:FindFirstChild(item.Id)
		local price = button and button:GetAttribute("Price")
		return if typeof(price) == "number" then price else item.Price
	end
	return Guide.Choose(ids, num(player, "Cash"), num(plot, "Bank"), num(player, "Income"), priceOf)
end

-- Where the guide beam points: the button to step on, or the collect pad
-- when the wallet buys nothing and there is cash on the plot.
local function findGuideTarget(): Attachment?
	if player:GetAttribute("Setting_Guide") == false then
		return nil
	end
	local plot = ownPlot()
	local choice = PlotVisuals.GuideChoice()
	if not plot or not choice then
		return nil
	end
	if choice.Action == "Buy" and choice.Item then
		local buttons = plot:FindFirstChild("Buttons")
		local button = buttons and buttons:FindFirstChild(choice.Item.Id)
		local target = button and button:FindFirstChild("GuideTarget", true)
		return if target and target:IsA("Attachment") then target else nil
	elseif choice.Action == "Collect" then
		local pad = plot:FindFirstChild("CollectPad")
		if pad and pad:IsA("BasePart") then
			local target = pad:FindFirstChild("GuideTarget")
			if not target then
				local a = Instance.new("Attachment")
				a.Name = "GuideTarget"
				a.Parent = pad
				target = a
			end
			return target :: Attachment
		end
	end
	return nil
end

local function updateGuide()
	local target = findGuideTarget()
	local b, from = ensureBeam()
	if not b or not from then
		return
	end
	if target then
		local distance = (target.WorldPosition - from.WorldPosition).Magnitude
		if distance < 7 then
			b.Enabled = false
			return
		end
		b.Attachment0 = from
		b.Attachment1 = target
		b.Enabled = true
	else
		b.Enabled = false
	end
end

---------------------------------------------------------------------------
-- Generator "+$" popups on the player's own plot
---------------------------------------------------------------------------

-- The cash a generator on the player's plot makes in `seconds`. The server
-- publishes the multiplier for generators, which has the Turbo Droppers pass
-- in it; the "Multiplier" attribute doesn't.
function PlotVisuals.GeneratorCash(item: Instance, seconds: number): number
	return num(item, "Income") * num(player, "GeneratorMultiplier") * seconds
end

local function generatorPopups()
	while true do
		task.wait(2)
		local plot = ownPlot()
		local items = plot and plot:FindFirstChild("Items")
		if items then
			for _, item in items:GetChildren() do
				if item:GetAttribute("Kind") == "Generator" then
					local point = item:FindFirstChild("CashPoint", true)
					if point and point:IsA("Attachment") then
						local amount = PlotVisuals.GeneratorCash(item, 2)
						Effects.FloatText(point.WorldPosition, "+" .. Format.Money(amount), nil, 5)
					end
				end
			end
		end
	end
end

function PlotVisuals.Start()
	local plots = Workspace:WaitForChild("Plots")
	for _, plot in plots:GetChildren() do
		if plot:IsA("Model") then
			task.spawn(hookPlot, plot)
		end
	end

	-- Button colours follow the player's cash and the plot's button list.
	player:GetAttributeChangedSignal("Cash"):Connect(colorButtons)
	local hookedButtons: Instance? = nil
	local function hookButtons()
		local plot = ownPlot()
		local buttons = plot and plot:WaitForChild("Buttons", 10)
		if buttons and buttons ~= hookedButtons then
			hookedButtons = buttons
			-- Not only new buttons: on Roblox a button's pad, price label and
			-- price can arrive after the button itself.
			buttons.DescendantAdded:Connect(colorButtonsSoon)
			colorButtons()
		end
	end
	player:GetAttributeChangedSignal("PlotId"):Connect(hookButtons)
	task.spawn(hookButtons)
	RunService.RenderStepped:Connect(updateSigns)

	Net.Event("ItemBuilt").OnClientEvent:Connect(function()
		Sound.Play("Purchase", 1 + math.random() * 0.15)
	end)

	task.spawn(function()
		while true do
			pcall(updateGuide)
			task.wait(0.4)
		end
	end)
	task.spawn(generatorPopups)
end

return PlotVisuals
