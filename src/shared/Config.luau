--!strict
--[[
	Config
	======
	Everything you are likely to want to tweak lives here.

	AFTER PUBLISHING: create your Game Passes and Developer Products on the
	Creator Dashboard (create.roblox.com) and paste their IDs below. Any entry
	left at 0 shows as "Soon" in the in-game shop, so the game works before you do.
]]

export type GamePassInfo = {
	Id: number,
	Name: string,
	Description: string,
	Icon: string,
	SuggestedPrice: number,
	Order: number,
}

export type ProductInfo = {
	Id: number,
	Name: string,
	Description: string,
	Icon: string,
	SuggestedPrice: number,
	Order: number,
	-- Cash packs: the reward is this many minutes of the player's current income,
	-- but never less than Minimum (so it is still worth it for brand-new players).
	IncomeMinutes: number?,
	Minimum: number?,
	-- Boosts: seconds of 2x cash added to the player's boost timer.
	BoostSeconds: number?,
}

export type CodeReward = {
	IncomeMinutes: number?,
	Minimum: number?,
	BoostSeconds: number?,
	ExpiresAt: number?, -- unix time; nil = never expires
}

export type DailyReward = {
	IncomeMinutes: number,
	Minimum: number,
	BoostSeconds: number?,
}

local Config = {}

Config.GameName = "Slime Factory Tycoon"
Config.Version = "1.0.0"

-- Bump the version suffix to wipe everyone's progress (never do this after launch!).
Config.DataStoreName = "SlimeFactory_PlayerData_v1"
Config.LeaderboardEarnedStore = "SlimeFactory_TopEarned_v1"
Config.LeaderboardRebirthStore = "SlimeFactory_TopRebirths_v1"

-- Your Roblox group ID. Members get a cash bonus (and a button to join appears in
-- the game). 0 turns the group bonus off.
Config.GroupId = 0

Config.GamePasses = {
	DoubleCash = {
		Id = 0,
		Name = "2x Cash",
		Description = "Double ALL the cash your factory makes. Forever!",
		Icon = "💰",
		SuggestedPrice = 199,
		Order = 1,
	} :: GamePassInfo,
	AutoCollect = {
		Id = 0,
		Name = "Auto Collect",
		Description = "Cash goes straight into your wallet. No more walking to the collector!",
		Icon = "🧲",
		SuggestedPrice = 149,
		Order = 2,
	} :: GamePassInfo,
	TurboDroppers = {
		Id = 0,
		Name = "Turbo Droppers",
		Description = "Every dropper works 50% faster. More slime, more cash!",
		Icon = "⚡",
		SuggestedPrice = 129,
		Order = 3,
	} :: GamePassInfo,
	VIP = {
		Id = 0,
		Name = "VIP",
		Description = "+20% cash, a golden [VIP] chat tag and a shiny VIP name tag.",
		Icon = "👑",
		SuggestedPrice = 249,
		Order = 4,
	} :: GamePassInfo,
	NightShift = {
		Id = 0,
		Name = "Night Shift",
		Description = "Earn 60% of your income for up to 12 hours while you are offline (normally 25% for 2 hours).",
		Icon = "🌙",
		SuggestedPrice = 99,
		Order = 5,
	} :: GamePassInfo,
}

Config.Products = {
	CashSmall = {
		Id = 0,
		Name = "Bucket of Cash",
		Description = "10 minutes of income, instantly!",
		Icon = "🪣",
		SuggestedPrice = 25,
		Order = 1,
		IncomeMinutes = 10,
		Minimum = 1_000,
	} :: ProductInfo,
	CashMedium = {
		Id = 0,
		Name = "Barrel of Cash",
		Description = "1 hour of income, instantly!",
		Icon = "🛢️",
		SuggestedPrice = 99,
		Order = 2,
		IncomeMinutes = 60,
		Minimum = 10_000,
	} :: ProductInfo,
	CashLarge = {
		Id = 0,
		Name = "Vault of Cash",
		Description = "6 hours of income, instantly!",
		Icon = "🏦",
		SuggestedPrice = 399,
		Order = 3,
		IncomeMinutes = 360,
		Minimum = 100_000,
	} :: ProductInfo,
	Boost30 = {
		Id = 0,
		Name = "2x Boost (30 min)",
		Description = "Double cash for 30 minutes. Stacks with everything!",
		Icon = "🚀",
		SuggestedPrice = 49,
		Order = 4,
		BoostSeconds = 30 * 60,
	} :: ProductInfo,
}

Config.Economy = {
	-- Rebirth price = RebirthBasePrice * RebirthPriceGrowth ^ rebirths
	RebirthBasePrice = 300_000,
	RebirthPriceGrowth = 2.5,
	-- Income multiplier = 1 + RebirthMultiplierStep * rebirths
	RebirthMultiplierStep = 0.5,

	DoubleCashMultiplier = 2,
	TurboDropperMultiplier = 1.5,
	VipMultiplier = 1.2,
	BoostMultiplier = 2,

	FriendBonusPerFriend = 0.1, -- +10% per friend in the server...
	FriendBonusMax = 0.5, -- ...up to +50%
	GroupBonus = 0.1,
	PremiumBonus = 0.1,

	StartingCash = 0,
	IncomeTickSeconds = 1,
}

Config.Offline = {
	MinSecondsAway = 120,
	FreeRate = 0.25,
	FreeMaxHours = 2,
	NightShiftRate = 0.6,
	NightShiftMaxHours = 12,
}

-- Day 1..7, then the cycle repeats. Missing a day (48h without claiming) resets the streak.
Config.Daily = {
	CooldownHours = 20,
	StreakResetHours = 48,
	Rewards = {
		{ IncomeMinutes = 3, Minimum = 100 },
		{ IncomeMinutes = 5, Minimum = 250 },
		{ IncomeMinutes = 8, Minimum = 500 },
		{ IncomeMinutes = 12, Minimum = 1_000 },
		{ IncomeMinutes = 16, Minimum = 2_500 },
		{ IncomeMinutes = 20, Minimum = 5_000 },
		{ IncomeMinutes = 30, Minimum = 10_000, BoostSeconds = 15 * 60 },
	} :: { DailyReward },
}

-- Codes are not case-sensitive. Share new ones on your group wall / socials.
Config.Codes = {
	SLIME = { IncomeMinutes = 5, Minimum = 250 },
	RELEASE = { IncomeMinutes = 10, Minimum = 1_000 },
	GOOEY = { BoostSeconds = 10 * 60 },
} :: { [string]: CodeReward }

Config.Leaderboard = {
	RefreshSeconds = 120,
	SubmitSeconds = 180,
	Size = 10,
}

Config.Data = {
	AutosaveSeconds = 90,
	SessionLockSeconds = 30 * 60, -- a lock older than this is considered abandoned
	LoadRetries = 6,
	MaxReceiptsKept = 50,
}

-- Sounds. The defaults are files that ship with Roblox itself. For better sounds,
-- grab free ones from the Creator Store and paste "rbxassetid://<id>" here.
Config.Sounds = {
	Purchase = "rbxasset://sounds/electronicpingshort.wav",
	Collect = "rbxasset://sounds/impact_water.mp3",
	Click = "rbxasset://sounds/button.wav",
	Error = "rbxasset://sounds/clickfast.wav",
	Rebirth = "rbxasset://sounds/victory.wav",
	Reward = "rbxasset://sounds/electronicpingshort.wav",
	Music = "", -- e.g. "rbxassetid://1234567890" (looped background music)
}

return Config
