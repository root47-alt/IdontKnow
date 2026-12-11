--!strict
-- The scheduled event banner (Config.Events), in a frame of its own under the
-- top HUD: a countdown while an event runs, and a teaser the day before.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Format = require(Shared:WaitForChild("Format"))
local Logic = require(Shared:WaitForChild("Logic"))

local UI = script.Parent.Parent:WaitForChild("UI")
local Components = require(UI:WaitForChild("Components"))
local Theme = require(UI:WaitForChild("Theme"))
local Hud = require(script.Parent:WaitForChild("Hud"))

local EventBanner = {}

local TEASER_SECONDS = 24 * 3600
local WIDTH, HEIGHT, GAP = 300, 50, 6

-- "2d 5h" from two days up, otherwise as every other timer in the game.
local function countdown(seconds: number): string
	if seconds >= 2 * 86400 then
		return string.format("%dd %dh", seconds // 86400, (seconds % 86400) // 3600)
	end
	return Format.Time(seconds)
end

function EventBanner.Start()
	if #Config.Events == 0 then
		return -- no events planned: nothing to draw or to check
	end
	local screen = Hud.Screen :: ScreenGui

	local banner = Instance.new("Frame")
	banner.Name = "EventBanner"
	banner.AnchorPoint = Vector2.new(0.5, 0)
	banner.Size = UDim2.fromOffset(WIDTH, HEIGHT)
	banner.BackgroundColor3 = Color3.new(1, 1, 1)
	banner.Visible = false
	Components.Corner(banner, 14)
	Components.Stroke(banner, 3)
	local gradient = Instance.new("UIGradient")
	gradient.Rotation = 90
	gradient.Parent = banner
	banner.Parent = screen
	Components.AutoScale(banner)

	-- The title can be translated; the countdown line is a time, so it is not.
	local title = Components.Label({
		Parent = banner,
		Name = "Title",
		Text = "",
		Size = UDim2.new(1, -16, 0, 26),
		Position = UDim2.fromOffset(8, 2),
		TextSize = 20,
		Fit = true,
	})
	local timer = Components.Label({
		Parent = banner,
		Name = "Timer",
		Text = "",
		Size = UDim2.new(1, -16, 0, 20),
		Position = UDim2.fromOffset(8, 27),
		TextSize = 17,
	})

	local function place()
		banner.Position = UDim2.new(0.5, 0, 0, Hud.BannerTop() + GAP * Components.CurrentScale())
	end
	Hud.LayoutChanged:Connect(place)
	place()

	local shownTitle, shownTimer, shownActive = "", "", nil :: boolean?
	local function update()
		-- The server's clock, which Roblox keeps in step on every device.
		local now = Workspace:GetServerTimeNow()
		local event = Logic.ActiveEvent(now)
		local active = event ~= nil
		local titleText, timerText = "", ""
		if event then
			titleText = "🎉 " .. event.Name .. ": " .. Format.Multiplier(event.CashMultiplier) .. " cash!"
			timerText = "Ends in " .. countdown(math.ceil(event.EndsAt - now))
		else
			local soon = Logic.UpcomingEvent(now, TEASER_SECONDS)
			if soon then
				titleText = "⏰ " .. soon.Name .. ": " .. Format.Multiplier(soon.CashMultiplier) .. " cash!"
				timerText = "Starts in " .. countdown(math.ceil(soon.StartsAt - now))
			end
		end
		local visible = titleText ~= ""
		if banner.Visible ~= visible then
			banner.Visible = visible
			Hud.SetBannerHeight(if visible then HEIGHT + GAP else 0)
		end
		if not visible then
			return
		end
		if titleText ~= shownTitle then
			shownTitle = titleText
			Components.SetText(title, titleText)
		end
		if timerText ~= shownTimer then
			shownTimer = timerText
			Components.SetText(timer, timerText)
		end
		if active ~= shownActive then
			shownActive = active
			-- Gold while the event runs, pink for the teaser.
			gradient.Color = if active
				then ColorSequence.new(Theme.Colors.Gold, Theme.Colors.GoldDark)
				else ColorSequence.new(Theme.Colors.Pink, Theme.Colors.PinkDark)
		end
	end

	-- Once a second is plenty for a countdown (no per-frame work).
	task.spawn(function()
		while true do
			local ok, err = pcall(update)
			if not ok then
				warn("[EventBanner] " .. tostring(err))
			end
			task.wait(1)
		end
	end)
end

return EventBanner
