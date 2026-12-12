--!strict
-- Client entry point: starts the controllers once the game has loaded.

if not game:IsLoaded() then
	game.Loaded:Wait()
end

local Controllers = script.Parent:WaitForChild("Controllers")

local order = {
	"JoinCamera",
	"Sound",
	"Notify",
	"Hud",
	"EventBanner",
	"Shop",
	"Menus",
	"PlotVisuals",
	"Goals",
	"Drops",
	"Chat",
}

local UI = script.Parent:WaitForChild("UI")
local Components = require(UI:WaitForChild("Components"))
local Sound = require(Controllers:WaitForChild("Sound"))
Components.OnClick = function()
	Sound.Play("Click")
end

for _, name in order do
	local controller = require(Controllers:WaitForChild(name)) :: any
	local ok, err = pcall(controller.Start)
	if not ok then
		warn(string.format("[Client] %s failed to start: %s", name, tostring(err)))
	end
end
