--!strict
--[[
	Codes players can type in the Codes window. This file stays on the server, so
	nobody can peek at codes you haven't announced yet.

	Code names are not case-sensitive: write them in capital letters and digits.
	Each code can give any of:
	  IncomeMinutes  cash worth this many minutes of the player's income
	  FloorShare     at least this share of their next rebirth's price (0.01 = 1%)
	  CapShare       at most this share of it
	  Minimum        at least this much cash
	  BoostSeconds   this many seconds of 2x cash
	  ExpiresAt      a unix time after which the code stops working (optional)
]]

export type CodeReward = {
	IncomeMinutes: number?,
	FloorShare: number?,
	CapShare: number?,
	Minimum: number?,
	BoostSeconds: number?,
	ExpiresAt: number?,
}

local Codes: { [string]: CodeReward } = {
	SLIME = { IncomeMinutes = 5, FloorShare = 0.001, CapShare = 0.1 },
	RELEASE = { IncomeMinutes = 10, FloorShare = 0.003, CapShare = 0.2 },
	GOOEY = { BoostSeconds = 10 * 60 },
}

return Codes
