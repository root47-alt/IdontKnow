--!strict
-- Toasts, server announcements, cash pop-ups, welcome-back and rebirth celebrations.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Format = require(Shared:WaitForChild("Format"))
local Net = require(Shared:WaitForChild("Net"))

local UI = script.Parent.Parent:WaitForChild("UI")
local Components = require(UI:WaitForChild("Components"))
local Theme = require(UI:WaitForChild("Theme"))
local Hud = require(script.Parent:WaitForChild("Hud"))
local Sound = require(script.Parent:WaitForChild("Sound"))

local player = Players.LocalPlayer

local Notify = {}

local screen: ScreenGui
local toastList: Frame
local announceList: Frame
local toastCount = 0

local KIND_COLORS: { [string]: Color3 } = {
	info = Theme.Colors.Blue,
	success = Theme.Colors.Green,
	error = Theme.Colors.Red,
	reward = Theme.Colors.Gold,
}

local function fadeOutAndDestroy(frame: Frame, delaySeconds: number)
	task.delay(delaySeconds, function()
		if not frame.Parent then
			return
		end
		local info = TweenInfo.new(0.35)
		TweenService:Create(frame, info, { BackgroundTransparency = 1 }):Play()
		for _, d in frame:GetDescendants() do
			if d:IsA("TextLabel") then
				TweenService:Create(d, info, { TextTransparency = 1 }):Play()
			elseif d:IsA("Frame") then
				TweenService:Create(d, info, { BackgroundTransparency = 1 }):Play()
			elseif d:IsA("UIStroke") then
				TweenService:Create(d, info, { Transparency = 1 }):Play()
			end
		end
		task.wait(0.4)
		frame:Destroy()
	end)
end

-- Announcements go just under the top HUD and toasts at the bottom, both
-- centred, unless the menu reaches down beside them (narrow phones): then
-- they are centred in the space left of it, and narrowed if need be.
local ANNOUNCE_WIDTH = 620
local TOAST_WIDTH = 560

local function placeNotices()
	local right = Hud.NoticeRight()
	local s = Components.CurrentScale()
	local function fit(width: number): number
		return if right then math.min(width, math.max(200, (right - 8) / s)) else width
	end
	local xScale, xOffset = 0.5, 0
	if right then
		xScale, xOffset = 0, right / 2
	end
	announceList.Position = UDim2.new(xScale, xOffset, 0, Hud.TopBottom() + 8)
	announceList.Size = UDim2.fromOffset(fit(ANNOUNCE_WIDTH), 200)
	toastList.Position = UDim2.new(xScale, xOffset, 1, -24)
	toastList.Size = UDim2.fromOffset(fit(TOAST_WIDTH), 300)
end

function Notify.Toast(text: string, kind: string?)
	local k = kind or "info"
	local color = KIND_COLORS[k] or Theme.Colors.Blue
	toastCount += 1
	local frame = Instance.new("Frame")
	frame.Name = "Toast"
	frame.LayoutOrder = toastCount
	frame.Size = UDim2.new(1, 0, 0, 54)
	frame.AutomaticSize = Enum.AutomaticSize.Y
	frame.BackgroundColor3 = Theme.Colors.Outline
	frame.BackgroundTransparency = 0.15
	Components.Corner(frame, 14)
	Components.Stroke(frame, 3, color)
	local bar = Instance.new("Frame")
	bar.Name = "Bar"
	bar.Size = UDim2.new(0, 10, 1, -16)
	bar.Position = UDim2.fromOffset(10, 8)
	bar.BackgroundColor3 = color
	Components.Corner(bar, 5)
	bar.Parent = frame
	local label = Components.Label({
		Parent = frame,
		Text = text,
		Size = UDim2.new(1, -44, 0, 54),
		Position = UDim2.fromOffset(30, 0),
		TextSize = 22,
		XAlign = Enum.TextXAlignment.Left,
		Wrapped = true,
	})
	label.AutomaticSize = Enum.AutomaticSize.Y
	placeNotices()
	frame.Parent = toastList
	-- Keep at most 4 toasts on screen.
	local toasts: { Frame } = {}
	for _, child in toastList:GetChildren() do
		if child:IsA("Frame") then
			table.insert(toasts, child)
		end
	end
	table.sort(toasts, function(a: Frame, b: Frame): boolean
		return a.LayoutOrder < b.LayoutOrder
	end)
	while #toasts > 4 do
		local oldest = table.remove(toasts, 1) :: Frame
		oldest:Destroy()
	end
	if k == "error" then
		Sound.Play("Error")
	elseif k == "reward" then
		Sound.Play("Reward")
	end
	-- Longer messages stay up longer so there is time to read them.
	local minimum = if k == "error" then 2.5 else 3.5
	fadeOutAndDestroy(frame, math.clamp(#text / 20, minimum, 8))
end

function Notify.Announce(text: string)
	local frame = Instance.new("Frame")
	frame.Name = "Announcement"
	frame.Size = UDim2.new(1, 0, 0, 44)
	frame.BackgroundColor3 = Theme.Colors.Purple
	frame.BackgroundTransparency = 0.1
	Components.Corner(frame, 12)
	Components.Stroke(frame, 3)
	Components.Label({
		Parent = frame,
		Text = text,
		Size = UDim2.new(1, -20, 1, 0),
		Position = UDim2.fromOffset(10, 0),
		TextSize = 22,
	})
	placeNotices()
	frame.Parent = announceList
	local count = 0
	for _, child in announceList:GetChildren() do
		if child:IsA("Frame") then
			count += 1
		end
	end
	if count > 3 then
		local first = announceList:FindFirstChildOfClass("Frame")
		if first then
			first:Destroy()
		end
	end
	fadeOutAndDestroy(frame, 5)
end

function Notify.CashPopup(amount: number)
	local label = Components.Label({
		Parent = screen,
		Text = "+" .. Format.Money(amount),
		Size = UDim2.fromOffset(400, 80),
		Position = UDim2.fromScale(0.5, 0.62),
		AnchorPoint = Vector2.new(0.5, 0.5),
		TextSize = 64,
		Color = Theme.Colors.Money,
		ZIndex = 30,
	})
	Components.TextStroke(label, 4)
	Components.AutoScale(label, { Static = true })
	local info = TweenInfo.new(1.1, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	TweenService:Create(label, info, { Position = UDim2.fromScale(0.5, 0.45), TextTransparency = 1 }):Play()
	local stroke = label:FindFirstChildOfClass("UIStroke")
	if stroke then
		TweenService:Create(stroke, info, { Transparency = 1 }):Play()
	end
	task.delay(1.2, function()
		label:Destroy()
	end)
end

-- Modal message with one button.
function Notify.Popup(title: string, body: string, buttonText: string?)
	local frame = Instance.new("Frame")
	frame.Name = "Popup"
	frame.AnchorPoint = Vector2.new(0.5, 0.5)
	frame.Position = UDim2.fromScale(0.5, 0.5)
	frame.Size = UDim2.fromOffset(520, 300)
	frame.BackgroundColor3 = Theme.Colors.Panel
	frame.Active = true
	frame.ZIndex = 40
	Components.Corner(frame, 22)
	Components.Stroke(frame, 4)
	Components.AutoScale(frame, { Fit = Vector2.new(520, 300) })
	local header = Instance.new("Frame")
	header.Size = UDim2.new(1, 0, 0, 70)
	header.BackgroundColor3 = Color3.new(1, 1, 1)
	header.ZIndex = 41
	Components.Corner(header, 22)
	Components.Gradient(header, Theme.Colors.Gold, Theme.Colors.GoldDark)
	header.Parent = frame
	Components.Label({ Parent = header, Text = title, Size = UDim2.fromScale(1, 1), TextSize = 38, ZIndex = 42 })
	Components.Label({
		Parent = frame,
		Text = body,
		Size = UDim2.new(1, -40, 0, 130),
		Position = UDim2.fromOffset(20, 80),
		TextSize = 26,
		Color = Theme.Colors.TextDark,
		Wrapped = true,
		ZIndex = 41,
	})
	Components.Button({
		Parent = frame,
		Text = buttonText or "Awesome!",
		Size = UDim2.fromOffset(240, 64),
		Position = UDim2.new(0.5, 0, 1, -20),
		AnchorPoint = Vector2.new(0.5, 1),
		Color = Theme.Colors.Green,
		TextSize = 30,
		ZIndex = 42,
		OnClick = function()
			frame:Destroy()
		end,
	})
	frame.Parent = screen
	Components.Pop(frame, 0.7, 0.25)
end

-- Confetti + big title (used for rebirths).
function Notify.Celebrate(title: string, subtitle: string)
	Sound.Play("Rebirth")
	local colors = {
		Theme.Colors.Green,
		Theme.Colors.Pink,
		Theme.Colors.Gold,
		Theme.Colors.Blue,
		Theme.Colors.Purple,
	}
	local holder = Instance.new("Frame")
	holder.Name = "Confetti"
	holder.BackgroundTransparency = 1
	holder.Size = UDim2.fromScale(1, 1)
	holder.ZIndex = 50
	holder.Parent = screen
	for i = 1, 70 do
		local piece = Instance.new("Frame")
		piece.Size = UDim2.fromOffset(math.random(8, 16), math.random(12, 22))
		piece.Position = UDim2.new(math.random(), 0, -0.05, -math.random(0, 200))
		piece.Rotation = math.random(0, 360)
		piece.BackgroundColor3 = colors[(i % #colors) + 1]
		piece.BorderSizePixel = 0
		piece.ZIndex = 50
		piece.Parent = holder
		local fall = TweenInfo.new(math.random(18, 30) / 10, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
		TweenService:Create(piece, fall, {
			Position = UDim2.new(piece.Position.X.Scale + (math.random() - 0.5) * 0.2, 0, 1.1, 0),
			Rotation = piece.Rotation + math.random(-360, 360),
		}):Play()
	end
	local big = Components.Label({
		Parent = holder,
		Text = title,
		Size = UDim2.fromOffset(900, 110),
		Position = UDim2.fromScale(0.5, 0.36),
		AnchorPoint = Vector2.new(0.5, 0.5),
		TextSize = 92,
		Color = Theme.Colors.Gold,
		ZIndex = 51,
	})
	Components.TextStroke(big, 5)
	Components.AutoScale(big, { Static = true })
	local sub = Components.Label({
		Parent = holder,
		Text = subtitle,
		Size = UDim2.fromOffset(900, 60),
		Position = UDim2.fromScale(0.5, 0.46),
		AnchorPoint = Vector2.new(0.5, 0.5),
		TextSize = 40,
		ZIndex = 51,
	})
	Components.AutoScale(sub, { Static = true })
	task.delay(3.5, function()
		holder:Destroy()
	end)
end

function Notify.Start()
	screen = Instance.new("ScreenGui")
	screen.Name = "Notifications"
	screen.ResetOnSpawn = false
	screen.DisplayOrder = 10
	screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	screen.Parent = player:WaitForChild("PlayerGui")

	toastList = Instance.new("Frame")
	toastList.Name = "Toasts"
	toastList.BackgroundTransparency = 1
	toastList.AnchorPoint = Vector2.new(0.5, 1)
	toastList.Parent = screen
	local toastLayout = Instance.new("UIListLayout")
	toastLayout.SortOrder = Enum.SortOrder.LayoutOrder
	toastLayout.VerticalAlignment = Enum.VerticalAlignment.Bottom
	toastLayout.Padding = UDim.new(0, 8)
	toastLayout.Parent = toastList
	Components.AutoScale(toastList)

	announceList = Instance.new("Frame")
	announceList.Name = "Announcements"
	announceList.BackgroundTransparency = 1
	announceList.AnchorPoint = Vector2.new(0.5, 0)
	announceList.Parent = screen
	placeNotices()
	local announceLayout = Instance.new("UIListLayout")
	announceLayout.SortOrder = Enum.SortOrder.LayoutOrder
	announceLayout.Padding = UDim.new(0, 6)
	announceLayout.Parent = announceList
	Components.AutoScale(announceList)

	Net.Event("Notify").OnClientEvent:Connect(function(text: string, kind: string?)
		if kind == "alert" then
			-- Important: stays on screen until the player closes it.
			Notify.Popup("Heads up!", text, "OK")
		else
			Notify.Toast(text, kind)
		end
	end)
	Net.Event("Announce").OnClientEvent:Connect(function(text: string)
		Notify.Announce(text)
	end)
	Net.Event("CashPopup").OnClientEvent:Connect(function(amount: number)
		Sound.Play("Collect")
		Notify.CashPopup(amount)
	end)
	Net.Event("OfflineEarnings").OnClientEvent:Connect(function(amount: number, seconds: number)
		local where = if player:GetAttribute("Pass_AutoCollect")
			then "It's already in your wallet!"
			else "It's waiting for you at your collector!"
		Notify.Popup(
			"Welcome back!",
			string.format(
				"Your factory made %s while you were away (%s).\n%s",
				Format.Money(amount),
				Format.Time(seconds),
				where
			),
			"Let's go!"
		)
	end)
	Net.Event("Rebirthed").OnClientEvent:Connect(function(who: Player, rebirths: number)
		if who == player then
			Notify.Celebrate("REBIRTH " .. tostring(rebirths) .. "!", "Your factory earns more cash forever!")
		end
	end)
end

return Notify
