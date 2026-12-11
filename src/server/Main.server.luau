--!strict
-- Server entry point: starts every service in dependency order.

local Services = script.Parent:WaitForChild("Services")

local order = {
	"DataService",
	"Analytics",
	"PlotService",
	"TycoonService",
	"MarketService",
	"RewardsService",
	"OrdersService",
	"BonusService",
	"ReferralService",
	"EventService",
	"LeaderboardService",
	"AchievementService",
	"AdRewardService",
}

for _, name in order do
	local module = Services:WaitForChild(name)
	local service = require(module) :: any
	local ok, err = pcall(service.Start)
	if not ok then
		warn(string.format("[Server] %s failed to start: %s", name, tostring(err)))
	end
end

print("[Server] Slime Factory Tycoon is running")
