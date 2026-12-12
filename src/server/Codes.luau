--!strict
--[[
	Codes players can type in the Codes window. This file stays on the server, so
	nobody can peek at codes you haven't announced yet.

	Code names are not case-sensitive: write them in capital letters, digits
	and _ (players can't type a code with a space or a dash in it).
	A code that starts with a digit needs brackets and quotes:
	    ["1000VISITS"] = { BoostSeconds = 10 * 60 },
	(a bare 1000VISITS = ... is a mistake that stops this whole file). If this
	file has a mistake, the game still runs, without codes: the Output window
	in Studio says what is wrong.

	Servers that are already running keep their old list: a new code works
	everywhere once the servers have restarted (Creator Dashboard, "Restart
	Servers for Updates").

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
