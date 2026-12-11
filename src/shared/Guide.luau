--!strict
--[[
	Guide
	=====
	What a player should do next in their factory: the guide beam points at
	it, and the goals strip says it in words for new players.

	Machines (droppers, upgraders, conveyors, generators) come before decor:
	decor earns nothing, so buying it first makes the factory grow much more
	slowly. Decor is suggested when it can be bought right now and the next
	machine is still a while away, or when no machine is left to buy.

	No Roblox APIs: the unit tests read this file too.
]]

local Catalog = require(script.Parent.Catalog)

export type Action = "Buy" | "Collect" | "Wait"

export type Choice = {
	Action: Action,
	-- What to buy, or what the cash is for (nil: nothing left to buy).
	Item: Catalog.Item?,
	-- What Item costs this player (0 without an Item).
	Price: number,
	-- Wait: seconds until Item can be paid for (math.huge with no income).
	Seconds: number,
}

local Guide = {}

-- A machine that can be paid for within this many seconds is worth waiting
-- for; decor can wait.
Guide.SOON_SECONDS = 45

-- `buttons`: the ids of the items with a buy button right now. `cash` is the
-- wallet, `bank` the uncollected cash on the plot, `income` cash a second.
-- `priceOf` tells what an item costs this player: machines cost more after
-- a few rebirths (Logic.ItemPrice). Without it the catalog prices count.
-- Returns nil when there is nothing to do.
function Guide.Choose(
	buttons: { string },
	cash: number,
	bank: number,
	income: number,
	priceOf: ((Catalog.Item) -> number)?
): Choice?
	local function price(item: Catalog.Item): number
		return if priceOf then priceOf(item) else item.Price
	end
	local machine: Catalog.Item? = nil
	local decor: Catalog.Item? = nil
	for _, id in buttons do
		local item = Catalog.Get(id)
		if item then
			if item.Kind == "Decor" then
				if not decor or price(item) < price(decor) then
					decor = item
				end
			elseif not machine or price(item) < price(machine) then
				machine = item
			end
		end
	end
	local function wait(item: Catalog.Item): number
		local short = price(item) - cash - bank
		if short <= 0 then
			return 0
		end
		return if income > 0 then short / income else math.huge
	end

	local target = machine or decor
	if machine then
		if cash >= price(machine) then
			return { Action = "Buy", Item = machine, Price = price(machine), Seconds = 0 }
		end
		if decor and cash >= price(decor) and wait(machine) > Guide.SOON_SECONDS then
			return { Action = "Buy", Item = decor, Price = price(decor), Seconds = 0 }
		end
	elseif decor and cash >= price(decor) then
		return { Action = "Buy", Item = decor, Price = price(decor), Seconds = 0 }
	end
	-- Nothing to buy with the wallet: the cash on the plot comes first.
	if bank >= 1 then
		return { Action = "Collect", Item = target, Price = if target then price(target) else 0, Seconds = 0 }
	end
	if target then
		return { Action = "Wait", Item = target, Price = price(target), Seconds = wait(target) }
	end
	return nil
end

return Guide
