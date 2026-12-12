--!strict
--[[
	Net
	===
	Names of every RemoteEvent / RemoteFunction. The instances themselves are
	declared in default.project.json (ReplicatedStorage.Remotes) so they exist
	before any script runs.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Net = {}

Net.Events = {
	"Notify", -- server -> client: (text: string, kind: string, translate: boolean)
	"CashPopup", -- server -> client: (amount: number, quiet: boolean?)
	"ItemBuilt", -- server -> client: (itemId: string)
	"Rebirthed", -- server -> all: (player: Player, rebirths: number)
	"OfflineEarnings", -- server -> client: (amount: number, seconds: number, withNightShift: number?)
	"Announce", -- server -> all: (text: string)
	"ChangeSetting", -- client -> server: (key: string, value: boolean)
	"RecheckGroup", -- client -> server: ()
	"PromptingPass", -- client -> server: (passKey: string), just before the shop prompts a pass purchase
}

Net.Functions = {
	"RequestRebirth", -- client -> server: () -> (ok: boolean, message: string)
	"BuyUpgrade", -- client -> server: (key: string) -> (ok: boolean, message: string), a Slime Lab upgrade
	"ClaimDaily", -- client -> server: () -> (ok: boolean, message: string)
	"ClaimGift", -- client -> server: (index: number) -> (ok: boolean, message: string)
	"RedeemCode", -- client -> server: (code: string) -> (ok: boolean, message: string)
	"WatchAd", -- client -> server: () -> (ok: boolean, message: string); yields while the video plays
	"ClaimOrder", -- client -> server: (slot: number) -> (ok: boolean, message: string); 0 = factory order, 1-3 = daily, 4 = daily bonus
}

local folder: Instance? = nil

local function getFolder(): Instance
	if folder then
		return folder
	end
	local found = ReplicatedStorage:WaitForChild("Remotes")
	folder = found
	return found
end

function Net.Event(name: string): RemoteEvent
	assert(table.find(Net.Events, name), "Unknown remote event: " .. name)
	return getFolder():WaitForChild(name) :: RemoteEvent
end

function Net.Function(name: string): RemoteFunction
	assert(table.find(Net.Functions, name), "Unknown remote function: " .. name)
	return getFolder():WaitForChild(name) :: RemoteFunction
end

return Net
