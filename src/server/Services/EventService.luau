--!strict
--[[
	EventService
	============
	Scheduled events (Config.Events): more cash for everyone between two
	times. The server looks at the clock every second, so every server starts
	and ends an event on time with no restart: publish the game with the event
	in Config any time before it begins.

	The multiplier lives in each player's income context, like the 2x boost:
	it changes what the factory makes, not how rewards are sized. The client
	draws the banner and countdown itself from the same Config.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Shared")
local Config = require(Shared:WaitForChild("Config"))
local Format = require(Shared:WaitForChild("Format"))
local Logic = require(Shared:WaitForChild("Logic"))

local Services = script.Parent
local DataService = require(Services:WaitForChild("DataService"))
local TycoonService = require(Services:WaitForChild("TycoonService"))

local EventService = {}

local TEASER_SECONDS = 24 * 3600

local current: Config.EventInfo? = nil

local function describe(event: Config.EventInfo): string
	return event.Name .. ": " .. Format.Multiplier(event.CashMultiplier) .. " cash for everyone"
end

-- Gives every player the running event's multiplier. Returns the event.
local function apply(): Config.EventInfo?
	local event = Logic.ActiveEvent(os.time())
	local multiplier = if event then event.CashMultiplier else 1
	for _, player in Players:GetPlayers() do
		local ctx = TycoonService.GetContext(player)
		if ctx.EventMultiplier ~= multiplier then
			ctx.EventMultiplier = multiplier
			TycoonService.Refresh(player)
		end
	end
	return event
end

function EventService.Start()
	for index, event in Config.Events :: { any } do
		local problem = Logic.EventProblem(event)
		if problem then
			local name = if type(event) == "table" and type(event.Name) == "string" then event.Name else "?"
			warn(
				string.format(
					"[EventService] Config.Events entry %d (%s) is skipped: %s.",
					index :: number,
					tostring(name),
					tostring(problem)
				)
			)
		end
	end
	if #Config.Events == 0 then
		return
	end

	-- Tell players who join during an event, or the day before one.
	DataService.OnLoaded(function(player: Player)
		local event = apply()
		if event then
			TycoonService.Notify(player, "🎉 " .. describe(event) .. "!", "reward")
		else
			local soon = Logic.UpcomingEvent(os.time(), TEASER_SECONDS)
			if soon then
				TycoonService.Notify(player, "⏰ Coming soon: " .. describe(soon) .. "!", "info")
			end
		end
	end)

	-- Events already announced as started (an event that began before this
	-- server did counts: joining players are told about it).
	local announced: { [Config.EventInfo]: boolean } = {}
	current = apply()
	if current then
		announced[current] = true
	end
	task.spawn(function()
		while true do
			task.wait(1)
			local ok, event = pcall(apply)
			if not ok then
				warn("[EventService] " .. tostring(event))
			elseif event ~= current then
				-- Events can overlap (the biggest multiplier wins), so the one
				-- before may still be running under a bigger one, and the one
				-- now may have started long ago under a bigger one that ended.
				local before = current
				current = event
				local beforeOver = before ~= nil and os.time() >= before.EndsAt
				if before and beforeOver and event and announced[event] then
					TycoonService.Announce("🏁 " .. before.Name .. " is over. " .. describe(event) .. " goes on!")
				elseif before and beforeOver then
					TycoonService.Announce("🏁 " .. before.Name .. " is over. Thanks for playing!")
				end
				if event and not announced[event] then
					announced[event] = true
					TycoonService.Announce("🎉 " .. describe(event) .. " starts now!")
				end
			end
		end
	end)
end

return EventService
