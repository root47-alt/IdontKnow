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
	-- Cash packs: this many minutes of income, kept between two shares of the
	-- price of the player's next rebirth and never under Minimum (see the
	-- note above Config.Products).
	IncomeMinutes: number?,
	FloorShare: number?,
	CapShare: number?,
	Minimum: number?,
	-- Boosts: seconds of 2x cash added to the player's boost timer.
	BoostSeconds: number?,
	-- Sold once per player: the shop hides it once bought. It also gives the
	-- permanent "Founder" name tag.
	OneTime: boolean?,
}

export type BadgeInfo = {
	Id: number,
	Name: string,
	Description: string,
}

-- A permanent upgrade in the Slime Lab (Config.Lab).
export type UpgradeInfo = {
	Name: string,
	Icon: string,
	Order: number,
	-- Goo for the first level; each level after costs CostGrowth times more.
	BaseCost: number,
	CostGrowth: number,
	MaxLevel: number, -- 0 = no limit
	-- What one level adds (see each upgrade's comment).
	Step: number,
}

export type CodeReward = {
	IncomeMinutes: number?,
	FloorShare: number?,
	CapShare: number?,
	Minimum: number?,
	BoostSeconds: number?,
	ExpiresAt: number?, -- unix time; nil = never expires
}

-- Id: "rbxassetid://<id>" or a built-in "rbxasset://" file. Speed changes the
-- pitch (1 = as recorded).
export type SoundInfo = {
	Id: string,
	Speed: number,
	Volume: number,
}

-- Rewards for coming back (daily rewards, free gifts, codes) are worth
-- IncomeMinutes of the player's income, but at least FloorShare and at most
-- CapShare of the price of their next rebirth (0.1 = 10% of it). The income
-- is that of the best factory they have had since the rebirth before last,
-- so a reward is still worth having right after a rebirth.
export type DailyReward = {
	IncomeMinutes: number,
	FloorShare: number,
	CapShare: number,
	BoostSeconds: number?,
}

export type GiftReward = {
	Minutes: number, -- minutes of play this session before it opens
	IncomeMinutes: number?, -- worth this many minutes of income...
	FloorShare: number?, -- ...at least this share of the next rebirth's price...
	CapShare: number?, -- ...and at most this share of it
	BoostSeconds: number?, -- seconds of 2x cash
}

-- A scheduled event: more cash for everyone between two times.
export type EventInfo = {
	Name: string,
	StartsAt: number, -- unix time (seconds), for example from unixtimestamp.com
	EndsAt: number, -- unix time; must be after StartsAt
	CashMultiplier: number, -- 2 = double cash while the event runs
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

-- Optional: your own text for the invite notification friends receive.
-- Create it on the Creator Dashboard (your game → Engagement → Notifications
-- → Create a Notification String; the text must include {experienceName}),
-- then use ⋯ → Copy Asset ID and paste it here between the quotes, like
--     Config.InviteMessageId = "ef0e0790-e2e8-4441-9a32-93f3a5783bf1"
-- Left empty (""), friends get Roblox's standard invite text.
Config.InviteMessageId = ""

-- Referral rewards. A NEW player who joins from another player's invite or
-- share link gets a welcome boost once they buy a machine with cash (the
-- first Slime Dropper is free, so it does not count), and the player who
-- invited them gets a boost too (now if they are in the server, otherwise
-- the next time they join).
-- If you turn on Roblox's Referral Rewards banner (LAUNCH_CHECKLIST.md,
-- step 4), its text must say exactly what these numbers do.
Config.Referral = {
	Enabled = true,
	InviteeBoostSeconds = 10 * 60, -- the new player's 2x cash welcome boost
	InviterBoostSeconds = 10 * 60, -- the inviter's 2x cash boost for each friend...
	MaxRewards = 5, -- ...for up to this many friends, ever
}
-- Rewards waiting for inviters who were not in the server (a small store of
-- its own, never a player's save). Like DataStoreName: don't change it after launch.
Config.ReferralStore = "SlimeFactory_Referrals_v1"

-- Scheduled events: extra cash for everyone between two times. Servers
-- switch by the clock, with no restart: publish the game with the event in
-- this list any time before it starts. Players see a countdown banner while
-- it runs and a teaser the day before. Times are unix times (seconds).
-- Example, a 2x cash weekend:
--     { Name = "Slime Weekend", StartsAt = 1799431200, EndsAt = 1799690400, CashMultiplier = 2 },
-- See LAUNCH_CHECKLIST.md, step 6.
Config.Events = {} :: { EventInfo }

Config.GamePasses = {
	DoubleCash = {
		Id = 0,
		Name = "2x Cash",
		Description = "Your factory makes double the cash while you play. Forever!",
		Icon = "💰",
		SuggestedPrice = 199,
		Order = 1,
	} :: GamePassInfo,
	AutoCollect = {
		Id = 0,
		Name = "Auto Collect",
		Description = "Cash flies straight into your wallet. No more walking!",
		Icon = "🧲",
		SuggestedPrice = 149,
		Order = 2,
	} :: GamePassInfo,
	TurboDroppers = {
		Id = 0,
		Name = "Turbo Droppers",
		Description = "+50% cash from all your machines. Faster droppers too!",
		Icon = "⚡",
		SuggestedPrice = 129,
		Order = 3,
	} :: GamePassInfo,
	VIP = {
		Id = 0,
		Name = "VIP",
		-- (No chat tag is promised: Roblox's chat update of 2027 ends tags
		-- that games add to chat messages. See Controllers/Chat.)
		Description = "+30% cash and a gold VIP name tag!",
		Icon = "👑",
		SuggestedPrice = 99,
		Order = 4,
	} :: GamePassInfo,
	NightShift = {
		Id = 0,
		Name = "Night Shift",
		Description = "Offline cash x2.4, for 12 hours instead of 2 hours!",
		Icon = "🌙",
		SuggestedPrice = 99,
		Order = 5,
	} :: GamePassInfo,
}

-- Cash packs are sized like the free rewards for coming back: minutes of
-- the income of the player's best factory (the one from before their last
-- rebirth counts, so a pack is never small just after a rebirth), kept
-- between FloorShare and CapShare of the price of their next rebirth.
--
-- A built factory earns a rebirth's price in a minute or two, so a player
-- whose factory is (or was) built gets a pack's CapShare: the Bucket 20% of
-- the next rebirth, the Barrel all of it, the Vault 5 times it. A pack is
-- worth less until the factory earns enough (about the first half of the
-- first rebirth, and for a while after a very early rebirth): then it is
-- its minutes of income, and at least FloorShare of the rebirth and
-- Minimum. That is why the descriptions say "up to", and the shop card
-- always says the real amount and how far it goes. The floor is low so
-- that a video ad's Bucket doesn't carry a brand-new player through the
-- first rebirth.
--
-- The Starter Pack is different: it can be bought only once, so a buyer at
-- a bad moment could never make up for it. Its two shares are the same, and
-- it is always cash for a whole rebirth. (It isn't offered at the very
-- start: see Config.Offers.)
--
-- Cash is spent by the next rebirth, and cash past its price only adds Goo,
-- so cash alone can't be worth much more than one rebirth: the bigger packs
-- also give 2x cash time, which is never wasted.
-- tests/pacing.luau checks that a bigger pack saves more minutes of play for
-- each Robux than a smaller one, and that the Starter Pack beats them all.
Config.Products = {
	-- One per player. The shop shows it after the first rebirth or
	-- Config.Offers.StarterPackMinutes of play, and hides it once bought.
	StarterPack = {
		Id = 0,
		Name = "Starter Pack",
		Description = "Cash for a whole rebirth, 1 hour of 2x cash and a Founder name tag to keep!",
		Icon = "🎁",
		SuggestedPrice = 99,
		Order = 0,
		IncomeMinutes = 60,
		FloorShare = 1,
		CapShare = 1,
		BoostSeconds = 60 * 60,
		OneTime = true,
	} :: ProductInfo,
	CashSmall = {
		Id = 0,
		Name = "Bucket of Cash",
		Description = "A quick start: cash worth up to 20% of your next rebirth!",
		Icon = "🧺",
		SuggestedPrice = 25,
		Order = 1,
		IncomeMinutes = 10,
		FloorShare = 0.003,
		CapShare = 0.2,
		Minimum = 1_000,
	} :: ProductInfo,
	CashMedium = {
		Id = 0,
		Name = "Barrel of Cash",
		Description = "Cash for up to a whole rebirth, plus 45 min of 2x cash!",
		Icon = "🛢️",
		SuggestedPrice = 99,
		Order = 2,
		IncomeMinutes = 60,
		FloorShare = 0.03,
		CapShare = 1,
		Minimum = 10_000,
		BoostSeconds = 45 * 60,
	} :: ProductInfo,
	CashLarge = {
		Id = 0,
		Name = "Vault of Cash",
		Description = "Up to 5x the cash for your next rebirth, plus 4 hours of 2x cash!",
		Icon = "🏦",
		SuggestedPrice = 399,
		Order = 3,
		IncomeMinutes = 360,
		FloorShare = 0.3,
		CapShare = 5,
		Minimum = 100_000,
		BoostSeconds = 4 * 60 * 60,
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

-- Rewarded video ads (optional, and free to use). Players can choose to watch
-- a short video ad for a free reward, and Roblox pays you for every ad watched
-- to the end. Roblox only serves them once your game qualifies (public, about
-- 2,000+ visitors a month, Maturity & Compliance questionnaire done) and you
-- turn them on in the Creator Dashboard: your game → Monetization → Ads →
-- Settings → Rewarded Video → Serving enabled. Until then the button stays
-- hidden, and players Roblox doesn't show ads to (for example under-13s)
-- never see it.
Config.Ads = {
	-- The developer product a watched ad gives. Roblox requires one that is also
	-- sold in the shop, and its Id above must be set.
	Reward = "CashSmall",
	-- How long a player waits between ad rewards. Roblox's rules say an ad's
	-- reward must not inflate the game's currency or unbalance its economy:
	-- a Bucket is up to a fifth of a rebirth's price, and it is worth most
	-- right after a rebirth. Measured in tests/pacing.luau's model, a player
	-- who never uses the Slime Lab and watches every video rebirths about
	-- 25% to 43% faster; most players watch far fewer. This wait is the knob:
	-- make it longer for less generous videos. A shorter one gets close to a
	-- free 2x Cash pass.
	CooldownSeconds = 30 * 60,
	-- Optional: a Placement ID from Monetization → Ads → Placements, to see
	-- this button's results on their own in the Creator Dashboard.
	PlacementId = 0,
}

-- Badges (optional). Create them on the Creator Dashboard (each game can
-- create 5 badges a day for free), using these names and descriptions and the
-- pictures in store/badges, then paste their IDs here. A badge left at 0 is
-- simply not awarded.
Config.Badges = {
	Welcome = {
		Id = 0,
		Name = "Welcome to the Factory",
		Description = "You joined Slime Factory Tycoon. Welcome to the slime business!",
	} :: BadgeInfo,
	FullFactory = {
		Id = 0,
		Name = "Full Factory",
		Description = "You owned every machine your factory had to offer.",
	} :: BadgeInfo,
	FirstRebirth = {
		Id = 0,
		Name = "Born Again in Slime",
		Description = "You rebirthed for the first time. Everything is faster now!",
	} :: BadgeInfo,
	Millionaire = {
		Id = 0,
		Name = "Slime Millionaire",
		Description = "Your factories have earned $1,000,000 in total.",
	} :: BadgeInfo,
	Rebirth5 = {
		Id = 0,
		Name = "Slime Veteran",
		Description = "You reached Rebirth 5. A true master of slime!",
	} :: BadgeInfo,
}

Config.Economy = {
	-- The first rebirth's price.
	RebirthBasePrice = 300_000,
	-- The prices of rebirths 2, 3 and 4. Each of those rebirths opens new
	-- machines, so each is priced to give the new machines time to pay off.
	RebirthEarlyPrices = { 2_500_000, 5_000_000, 22_000_000 },
	-- From the 5th rebirth on, the rebirth AND every machine cost more each
	-- time (Logic.PriceScale): prices follow the rebirth multiplier, so each
	-- rebirth is a whole factory to build again and not a wait with nothing
	-- to buy, and grow by this share more for every rebirth past the 4th. A
	-- player who never opens the Slime Lab gets about a minute slower each
	-- rebirth; the Lab's upgrades make up for it. See tests/pacing.luau
	-- before changing either.
	RebirthPriceStep = 0.09,
	-- Income multiplier = 1 + RebirthMultiplierStep * rebirths
	RebirthMultiplierStep = 0.5,

	DoubleCashMultiplier = 2,
	TurboDropperMultiplier = 1.5,
	VipMultiplier = 1.3,
	BoostMultiplier = 2,

	FriendBonusPerFriend = 0.1, -- +10% per friend in the server...
	FriendBonusMax = 0.5, -- ...up to +50%
	GroupBonus = 0.1,
	PremiumBonus = 0.1,

	StartingCash = 0,
	IncomeTickSeconds = 1,
}

-- The Slime Lab: permanent upgrades that survive every rebirth. They are
-- bought with Goo, which only rebirthing gives: GooBase for the first
-- rebirth, GooGrowth times more for each one after. A player who rebirths
-- with more cash than the price (in the wallet or still on the collector
-- pad) gets more: 4 times the price doubles the Goo with SurplusPower 0.5.
--
-- The Lab is a help and not a must: the game is paced for a player who never
-- opens it (tests/pacing.luau), so the upgrades are small and their levels
-- add up instead of multiplying. Each level costs CostGrowth times the one
-- before; MaxLevel 0 means there is no top level.
Config.Lab = {
	GooBase = 10,
	GooGrowth = 1.5,
	SurplusPower = 0.5,
	Upgrades = {
		-- Step: each level adds this much to all cash (0.03 = +3%). Levels
		-- add up: 10 levels are +30%.
		CashBoost = {
			Name = "Richer Slime",
			Icon = "💎",
			Order = 1,
			BaseCost = 6,
			CostGrowth = 1.7,
			MaxLevel = 0,
			Step = 0.03,
		},
		-- Step: each level adds this much dropper speed (0.03 = +3%).
		DropperSpeed = {
			Name = "Fast Drip",
			Icon = "💧",
			Order = 2,
			BaseCost = 4,
			CostGrowth = 1.5,
			MaxLevel = 5,
			Step = 0.03,
		},
		-- Step: each level adds this much Goo to every rebirth (0.1 = +10%).
		GooBoost = {
			Name = "Goo Culture",
			Icon = "🧫",
			Order = 3,
			BaseCost = 10,
			CostGrowth = 2,
			MaxLevel = 10,
			Step = 0.1,
		},
		-- Step: each level starts every rebirth with this share of the price
		-- of the rebirth just done, as cash.
		HeadStart = {
			Name = "Head Start",
			Icon = "🏁",
			Order = 4,
			BaseCost = 4,
			CostGrowth = 1.4,
			MaxLevel = 5,
			Step = 0.000005,
		},
		-- Step: each level keeps this many more decorations through a rebirth
		-- (the cheapest first).
		KeepDecor = {
			Name = "Slime-proof Decor",
			Icon = "🛡️",
			Order = 5,
			BaseCost = 8,
			CostGrowth = 2,
			MaxLevel = 3,
			Step = 4,
		},
	} :: { [string]: UpgradeInfo },
}

Config.Offline = {
	MinSecondsAway = 120,
	FreeRate = 0.25,
	FreeMaxHours = 2,
	NightShiftRate = 0.6,
	NightShiftMaxHours = 12,
	-- Each hour away pays at least and at most these shares of the price of
	-- the next rebirth: 2 hours (free) are worth up to 40% of it. Night Shift
	-- raises both by as much as its rate (60 / 25 = 2.4 times), so it always
	-- pays 2.4 times as much for the same time away, and its 12 hours are
	-- worth up to 5.76 rebirths. Keep the floor small: it is also
	-- paid to a player with no factory, so it must stay below what the free
	-- gifts pay for playing (tests/run.luau checks that).
	FloorSharePerHour = 0.002,
	CapSharePerHour = 0.2,
}

-- Day 1..7, then the cycle repeats. Missing a day (48h without claiming) resets the streak.
-- Day 7 is worth up to a whole rebirth.
Config.Daily = {
	CooldownHours = 20,
	StreakResetHours = 48,
	Rewards = {
		{ IncomeMinutes = 3, FloorShare = 0.0005, CapShare = 0.1 },
		{ IncomeMinutes = 5, FloorShare = 0.001, CapShare = 0.15 },
		{ IncomeMinutes = 8, FloorShare = 0.002, CapShare = 0.2 },
		{ IncomeMinutes = 12, FloorShare = 0.004, CapShare = 0.3 },
		{ IncomeMinutes = 16, FloorShare = 0.008, CapShare = 0.4 },
		{ IncomeMinutes = 20, FloorShare = 0.015, CapShare = 0.6 },
		{ IncomeMinutes = 30, FloorShare = 0.03, CapShare = 1, BoostSeconds = 15 * 60 },
	} :: { DailyReward },
}

-- Free gifts for playing: each session a gift opens after each of these
-- minutes of play. They start again when the player rejoins, which keeps
-- sessions going: Roblox's Creator Rewards pay for players who spend Robux on
-- Roblox and play here for 10 minutes or more that day (the Daily Engagement
-- Reward). Later gifts are worth much more than early ones, so staying always
-- beats rejoining for the first gifts again (tests/run.luau checks that).
Config.Gifts = {
	{ Minutes = 2, IncomeMinutes = 0.5, FloorShare = 0.0002, CapShare = 0.002 },
	{ Minutes = 5, IncomeMinutes = 0.5, FloorShare = 0.0004, CapShare = 0.004 },
	{ Minutes = 10, IncomeMinutes = 1, FloorShare = 0.001, CapShare = 0.01 },
	{ Minutes = 15, BoostSeconds = 2 * 60 },
	{ Minutes = 20, IncomeMinutes = 1, FloorShare = 0.002, CapShare = 0.03 },
	{ Minutes = 30, IncomeMinutes = 1.5, FloorShare = 0.004, CapShare = 0.06 },
	{ Minutes = 45, IncomeMinutes = 2, FloorShare = 0.008, CapShare = 0.12 },
	{ Minutes = 60, IncomeMinutes = 3, FloorShare = 0.015, CapShare = 0.25, BoostSeconds = 5 * 60 },
} :: { GiftReward }

-- Shop offers shown in the moment (the Night Shift line on the welcome-back
-- pop-up, the "tap for more" hint on the boost timer). Each shows at most once
-- a visit, never to a player who owns the item, and only opens the shop:
-- Roblox's purchase window never opens by itself.
Config.Offers = {
	-- No offer before a player has played this long (in total for the
	-- welcome-back pop-up, which only shows as a visit starts; this visit for
	-- the boost timer).
	MinMinutesPlayed = 5,
	-- The boost timer's hint shows when this little of the boost is left.
	BoostHintSeconds = 60,
	-- The Starter Pack shows in the shop after the first rebirth or this many
	-- minutes of play in total.
	StarterPackMinutes = 15,
}

-- Codes live on the server only: ServerScriptService → Server → Codes.

-- How often the server looks again for friendships made during a session
-- (seconds), so two players who become friends in the game get the bonus.
Config.FriendRecheckSeconds = 60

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

-- Sounds. The defaults use the few sound files built into Roblox itself, so they
-- always load. For nicer ones: Studio → Toolbox → Audio, preview a free sound,
-- copy its ID and set Id = "rbxassetid://<ID>" (and Speed = 1).
Config.Sounds = {
	Purchase = { Id = "rbxasset://sounds/impact_water.mp3", Speed = 1.5, Volume = 0.5 },
	Collect = { Id = "rbxasset://sounds/impact_water.mp3", Speed = 1, Volume = 0.45 },
	Click = { Id = "rbxasset://sounds/volume_slider.ogg", Speed = 1, Volume = 0.6 },
	Error = { Id = "rbxasset://sounds/volume_slider.ogg", Speed = 0.55, Volume = 0.7 },
	Rebirth = { Id = "rbxasset://sounds/impact_explosion_03.mp3", Speed = 1.1, Volume = 0.35 },
	Reward = { Id = "rbxasset://sounds/action_jump.mp3", Speed = 1.4, Volume = 0.6 },
} :: { [string]: SoundInfo }

-- Looped background music, e.g. "rbxassetid://1234567890". Empty = no music
-- (and no music switch in Settings).
Config.Music = ""

return Config
