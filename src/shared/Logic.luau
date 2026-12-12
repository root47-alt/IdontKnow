--!strict
--[[
	Logic
	=====
	The game's rules as plain functions over a player's save data. Nothing in
	here touches Roblox services, so the whole economy can be unit-tested
	outside Roblox (see tests/). The server services are thin wrappers around it.
]]

local Catalog = require(script.Parent.Catalog)
local Config = require(script.Parent.Config)
local Format = require(script.Parent.Format)
local Orders = require(script.Parent.Orders)

export type Settings = {
	Music: boolean,
	Sounds: boolean,
	Guide: boolean,
}

export type Stats = {
	PlayTime: number,
	Joins: number,
	ItemsBought: number,
	RobuxSpent: number,
	-- PlayTime at the player's latest rebirth (0 before the first), so the
	-- time each rebirth took can be told apart from the total.
	RebirthAt: number,
}

export type PendingTopUp = {
	Passes: { string }, -- the passes Roblox has not answered about yet
	-- What the reward is worth for each set of those passes the player turns
	-- out to own: entry number 1 is Passes[1] alone, 2 is Passes[2] alone, 3 is
	-- both, and so on (bit i - 1 of the entry number stands for Passes[i]).
	Amounts: { number },
	Paid: number, -- what has been paid so far
	Label: string, -- "your daily reward"
	ToBank: boolean, -- paid onto the plot instead of into Cash
	-- How the reward was reported to Analytics (the difference is reported
	-- the same way).
	Transaction: string?,
	Sku: string?,
}

export type PlayerData = {
	Version: number,
	Cash: number,
	Bank: number,
	TotalEarned: number,
	Rebirths: number,
	Owned: { [string]: boolean },
	LastSeen: number,
	FirstJoin: number,
	DailyStreak: number,
	LastDailyClaim: number,
	RedeemedCodes: { [string]: boolean },
	BoostSeconds: number,
	-- Server time (Workspace:GetServerTimeNow) when the next reward for
	-- watching a video ad is allowed.
	AdReadyAt: number,
	Receipts: { string },
	-- The one-time Starter Pack has been bought (it comes with the Founder
	-- name tag, and the shop stops offering it).
	StarterPack: boolean,
	Settings: Settings,
	Stats: Stats,
	-- The Slime Lab: Goo to spend, and the level of each permanent upgrade
	-- (Config.Lab.Upgrades). Rebirthing never resets them.
	Goo: number,
	Upgrades: { [string]: number },
	-- The onboarding funnel steps reported to Roblox's analytics, one bit
	-- each (see Analytics), so each is reported once, whatever the visit.
	Funnel: number,
	-- Funnel steps the player has reached that wait for an earlier step to
	-- be reported first (see Analytics).
	FunnelHeld: number,
	-- Rewards paid before Roblox said whether the player owns some game
	-- passes that would make them bigger (see MarketService.TopUpLater). Kept
	-- in the save so the difference is still paid if the player leaves first.
	PendingTopUps: { PendingTopUp },
	-- The factory the player owned when they last rebirthed. Rewards for
	-- coming back are sized from it while the new factory is still small, so
	-- they are not worth $0 right after a rebirth.
	LastFactory: { [string]: boolean },
	-- Badges whose milestone was reached but that Roblox has not awarded yet
	-- (it could not be reached), so they are not lost if the milestone no
	-- longer holds later: a rebirth empties a full factory.
	BadgesOwed: { [string]: boolean },
	Referral: Referral,
	-- Factory Orders: where the player is in the chain, and today's daily
	-- orders (see Orders).
	Orders: Orders.State,
}

-- Referral rewards (Config.Referral; see ReferralService).
export type Referral = {
	-- The player whose invite brought this player to the game (0 = nobody).
	-- Only set on a player's first visit.
	By: number,
	Welcomed: boolean, -- this player got their welcome reward
	Credited: boolean, -- their inviter was paid, or the reward is waiting for them
	Rewards: number, -- rewards this player got for inviting others (capped)
}

-- Things that change the income multiplier but are not saved.
export type Context = {
	DoubleCash: boolean,
	TurboDroppers: boolean,
	VIP: boolean,
	Premium: boolean,
	InGroup: boolean,
	FriendsInServer: number,
	-- The scheduled event running now (Config.Events): 1 when there is none.
	-- The server sets it by the clock.
	EventMultiplier: number,
}

-- How big a reward for coming back is (daily rewards, free gifts, codes):
-- minutes of the player's income, kept between two shares of the price of
-- their next rebirth. That way it always matters for what the player is
-- saving up for, and never makes the rebirth pointless.
export type RewardSize = {
	IncomeMinutes: number?,
	FloorShare: number?, -- at least this share of the next rebirth's price
	CapShare: number?, -- at most this share of it
	Minimum: number?, -- and never less than this much cash
}

-- What a rebirth gave (see Logic.Rebirth).
export type RebirthResult = {
	Goo: number, -- Goo for the Slime Lab
	StartCash: number, -- cash from the Head Start upgrade
	PlaySeconds: number, -- play time since the previous rebirth (or the first join)
	Kept: number, -- decorations kept by the Slime-proof Decor upgrade
}

export type Reward = {
	Cash: number,
	BoostSeconds: number,
	-- How the cash was worked out, so the server can pay the difference if the
	-- income turns out higher (see Logic.ReturnReward). Rebirths: the player's
	-- rebirths when it was paid.
	Size: RewardSize?,
	Rebirths: number,
}

local DATA_VERSION = 1
-- More rebirths than anyone can reach: a damaged save is cut down to it.
local MAX_REBIRTHS = 10_000
-- The same for Slime Lab upgrades with no top level (MaxLevel = 0): past
-- this a damaged save could make income or an upgrade's cost infinite.
local MAX_UPGRADE_LEVEL = 1_000

local Logic = {}

Logic.MAX_UPGRADE_LEVEL = MAX_UPGRADE_LEVEL

Logic.DATA_VERSION = DATA_VERSION
Logic.SETTING_KEYS = { "Music", "Sounds", "Guide" }
-- The most rewards waiting for a top-up that a save keeps (the newest ones).
Logic.MAX_PENDING_TOPUPS = 20

local function isFiniteNumber(v: any): boolean
	return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

function Logic.NewContext(): Context
	return {
		DoubleCash = false,
		TurboDroppers = false,
		VIP = false,
		Premium = false,
		InGroup = false,
		FriendsInServer = 0,
		EventMultiplier = 1,
	}
end

function Logic.NewData(now: number): PlayerData
	return {
		Version = DATA_VERSION,
		Cash = Config.Economy.StartingCash,
		Bank = 0,
		TotalEarned = 0,
		Rebirths = 0,
		Owned = Catalog.DefaultOwned(),
		LastSeen = 0,
		FirstJoin = now,
		DailyStreak = 0,
		LastDailyClaim = 0,
		RedeemedCodes = {},
		BoostSeconds = 0,
		AdReadyAt = 0,
		Receipts = {},
		StarterPack = false,
		Settings = { Music = true, Sounds = true, Guide = true },
		Stats = { PlayTime = 0, Joins = 0, ItemsBought = 0, RobuxSpent = 0, RebirthAt = 0 },
		Goo = 0,
		Upgrades = {},
		Funnel = 0,
		FunnelHeld = 0,
		PendingTopUps = {},
		LastFactory = {},
		BadgesOwed = {},
		Referral = { By = 0, Welcomed = false, Credited = false, Rewards = 0 },
		Orders = Orders.NewState(),
	}
end

local function isShortString(v: any, maxLength: number): boolean
	return type(v) == "string" and #v <= maxLength
end

-- A saved top-up record, or nil if anything about it looks wrong.
local function reconcileTopUp(raw: any): PendingTopUp?
	if type(raw) ~= "table" or type(raw.Passes) ~= "table" or type(raw.Amounts) ~= "table" then
		return nil
	end
	local passes: { string } = {}
	local seen: { [string]: boolean } = {}
	for _, key in raw.Passes do
		if type(key) ~= "string" or seen[key] or (Config.GamePasses :: any)[key] == nil then
			return nil
		end
		seen[key] = true
		table.insert(passes, key)
	end
	local count = 2 ^ #passes - 1
	if #passes == 0 or #raw.Amounts ~= count then
		return nil
	end
	local amounts: { number } = {}
	for index = 1, count do
		local amount = raw.Amounts[index]
		if not isFiniteNumber(amount) or amount < 0 then
			return nil
		end
		amounts[index] = amount
	end
	if not isFiniteNumber(raw.Paid) or raw.Paid < 0 or not isShortString(raw.Label, 60) then
		return nil
	end
	local reported = isShortString(raw.Transaction, 30) and isShortString(raw.Sku, 60)
	return {
		Passes = passes,
		Amounts = amounts,
		Paid = raw.Paid,
		Label = raw.Label,
		ToBank = raw.ToBank == true,
		Transaction = if reported then raw.Transaction else nil,
		Sku = if reported then raw.Sku else nil,
	}
end

-- Was this save written by a newer version of the game than this server
-- runs? Such a save must not be opened here: Reconcile would drop the fields
-- and items this version doesn't know, and the next write would lose them.
function Logic.IsNewerSave(raw: any): boolean
	if type(raw) ~= "table" then
		return false
	end
	local version = raw.Version
	return type(version) == "number" and version > DATA_VERSION
end

-- Repairs a loaded save: fills in anything missing (older saves, new fields)
-- and throws away corrupt values. Always returns a usable table.
function Logic.Reconcile(raw: any, now: number): PlayerData
	local fresh = Logic.NewData(now)
	if type(raw) ~= "table" then
		return fresh
	end
	local data = fresh

	local function num(key: string, minimum: number)
		local v = raw[key]
		if isFiniteNumber(v) then
			(data :: any)[key] = math.max(minimum, v)
		end
	end
	num("Cash", 0)
	num("Bank", 0)
	num("TotalEarned", 0)
	num("Rebirths", 0)
	num("LastSeen", 0)
	num("FirstJoin", 0)
	num("DailyStreak", 0)
	num("LastDailyClaim", 0)
	num("BoostSeconds", 0)
	num("AdReadyAt", 0)
	num("Funnel", 0)
	num("FunnelHeld", 0)
	num("Goo", 0)
	data.Goo = math.floor(data.Goo)
	data.Rebirths = math.min(math.floor(data.Rebirths), MAX_REBIRTHS)
	data.DailyStreak = math.floor(data.DailyStreak)
	data.Funnel = math.floor(data.Funnel)
	data.FunnelHeld = math.floor(data.FunnelHeld)

	if type(raw.Owned) == "table" then
		for id, owned in raw.Owned do
			if type(id) == "string" and owned == true and Catalog.Get(id) then
				data.Owned[id] = true
			end
		end
	end
	if type(raw.LastFactory) == "table" then
		for id, owned in raw.LastFactory do
			if type(id) == "string" and owned == true and Catalog.Get(id) then
				data.LastFactory[id] = true
			end
		end
	end
	if type(raw.BadgesOwed) == "table" then
		for key, owed in raw.BadgesOwed do
			if type(key) == "string" and owed == true and (Config.Badges :: any)[key] then
				data.BadgesOwed[key] = true
			end
		end
	end
	if type(raw.RedeemedCodes) == "table" then
		for code, used in raw.RedeemedCodes do
			if type(code) == "string" and used == true then
				data.RedeemedCodes[code] = true
			end
		end
	end
	if type(raw.Receipts) == "table" then
		for _, id in raw.Receipts do
			if type(id) == "string" then
				table.insert(data.Receipts, id)
			end
		end
	end
	data.StarterPack = raw.StarterPack == true
	if type(raw.Settings) == "table" then
		for _, key in Logic.SETTING_KEYS do
			local v = raw.Settings[key]
			if type(v) == "boolean" then
				(data.Settings :: any)[key] = v
			end
		end
	end
	if type(raw.Upgrades) == "table" then
		for key, info in Config.Lab.Upgrades do
			local level = raw.Upgrades[key]
			if isFiniteNumber(level) and level >= 1 then
				level = math.floor(level)
				data.Upgrades[key] = math.min(level, if info.MaxLevel > 0 then info.MaxLevel else MAX_UPGRADE_LEVEL)
			end
		end
	end
	if type(raw.Stats) == "table" then
		for _, key in { "PlayTime", "Joins", "ItemsBought", "RobuxSpent", "RebirthAt" } do
			local v = raw.Stats[key]
			if isFiniteNumber(v) then
				(data.Stats :: any)[key] = math.max(0, v)
			end
		end
		data.Stats.RebirthAt = math.min(data.Stats.RebirthAt, data.Stats.PlayTime)
	end
	if type(raw.PendingTopUps) == "table" then
		-- (ipairs: a list with a hole in it ends there.)
		for _, saved in ipairs(raw.PendingTopUps) do
			local record = reconcileTopUp(saved)
			if record then
				table.insert(data.PendingTopUps, record)
			end
		end
		while #data.PendingTopUps > Logic.MAX_PENDING_TOPUPS do
			table.remove(data.PendingTopUps, 1)
		end
	end
	if type(raw.Referral) == "table" then
		local referral = data.Referral
		local by, rewards = raw.Referral.By, raw.Referral.Rewards
		if isFiniteNumber(by) and by > 0 then
			referral.By = math.floor(by)
		end
		if isFiniteNumber(rewards) and rewards > 0 then
			referral.Rewards = math.min(math.floor(rewards), Config.Referral.MaxRewards)
		end
		referral.Welcomed = raw.Referral.Welcomed == true
		referral.Credited = raw.Referral.Credited == true
	end
	data.Orders = Orders.Reconcile(raw.Orders, now)
	data.Version = DATA_VERSION
	return data
end

---------------------------------------------------------------------------
-- Prices
---------------------------------------------------------------------------

function Logic.RebirthMultiplier(rebirths: number): number
	return 1 + Config.Economy.RebirthMultiplierStep * rebirths
end

-- How many times their catalog price machines cost for a player with
-- `rebirths` rebirths, and how the rebirth price grows: 1 up to the last
-- rebirth with a set price (Config.Economy.RebirthEarlyPrices). After that
-- prices follow the rebirth multiplier, so that every rebirth is a whole
-- factory to build again and not a wait, and grow a little more
-- (RebirthPriceStep), which the Slime Lab's upgrades make up for.
function Logic.PriceScale(rebirths: number): number
	local econ = Config.Economy
	local early = #econ.RebirthEarlyPrices
	if not (rebirths > early) then
		return 1
	end
	local past = rebirths - early
	return Logic.RebirthMultiplier(rebirths) / Logic.RebirthMultiplier(early) * (1 + econ.RebirthPriceStep * past)
end

-- The cash an item costs a player with `rebirths` rebirths.
function Logic.ItemPrice(rebirths: number, item: Catalog.Item): number
	return math.floor(item.Price * Logic.PriceScale(rebirths) + 0.5)
end

-- The highest price a rebirth can have (far past any real one).
local MAX_REBIRTH_PRICE = 1e300

-- The cash the next rebirth costs for a player with `rebirths` rebirths.
function Logic.RebirthPrice(rebirths: number): number
	local econ = Config.Economy
	if rebirths <= 0 then
		return econ.RebirthBasePrice
	end
	local early = #econ.RebirthEarlyPrices
	if rebirths <= early then
		return econ.RebirthEarlyPrices[rebirths]
	end
	local last = if early > 0 then econ.RebirthEarlyPrices[early] else econ.RebirthBasePrice
	local price = last * Logic.PriceScale(rebirths)
	-- Never infinite, whatever a damaged save says: rewards are shares of
	-- this price, and an infinite one would be added to the player's cash.
	if price ~= price or price > MAX_REBIRTH_PRICE then
		return MAX_REBIRTH_PRICE
	end
	return math.floor(price)
end

---------------------------------------------------------------------------
-- Purchasing
---------------------------------------------------------------------------

-- Can this item's buy button be shown right now?
function Logic.IsUnlocked(data: PlayerData, item: Catalog.Item): boolean
	if data.Owned[item.Id] then
		return false
	end
	if item.Button == nil then
		return false
	end
	if data.Rebirths < item.MinRebirth then
		return false
	end
	for _, req in item.Requires do
		if not data.Owned[req] then
			return false
		end
	end
	return true
end

function Logic.UnlockedItems(data: PlayerData): { Catalog.Item }
	local list = {}
	for _, item in Catalog.Items do
		if Logic.IsUnlocked(data, item) then
			table.insert(list, item)
		end
	end
	return list
end

-- Returns true, or false plus a reason the player can be shown.
function Logic.TryPurchase(data: PlayerData, itemId: string): (boolean, string?)
	local item = Catalog.Get(itemId)
	if not item then
		return false, "That item does not exist."
	end
	if data.Owned[itemId] then
		return false, "You already own this!"
	end
	if not Logic.IsUnlocked(data, item) then
		return false, "Buy the items before this one first."
	end
	local price = Logic.ItemPrice(data.Rebirths, item)
	if data.Cash < price then
		return false, "Not enough cash!"
	end
	data.Cash -= price
	data.Owned[itemId] = true
	data.Stats.ItemsBought += 1
	return true, nil
end

-- True once every item available at the player's rebirth level is owned.
function Logic.OwnsEverything(data: PlayerData): boolean
	for _, item in Catalog.Items do
		if item.MinRebirth <= data.Rebirths and not data.Owned[item.Id] then
			return false
		end
	end
	return true
end

-- Whether the player has reached the milestone for a badge (Config.Badges).
function Logic.BadgeEarned(key: string, data: PlayerData): boolean
	if key == "Welcome" then
		return true
	elseif key == "FullFactory" then
		return Logic.OwnsEverything(data)
	elseif key == "FirstRebirth" then
		return data.Rebirths >= 1
	elseif key == "Millionaire" then
		return data.TotalEarned >= 1_000_000
	elseif key == "Rebirth5" then
		return data.Rebirths >= 5
	end
	return false
end

---------------------------------------------------------------------------
-- The Slime Lab: permanent upgrades bought with Goo (Config.Lab)
---------------------------------------------------------------------------

local function upgradeInfo(key: any): Config.UpgradeInfo?
	if type(key) ~= "string" then
		return nil
	end
	return Config.Lab.Upgrades[key]
end

function Logic.UpgradeLevel(data: PlayerData, key: string): number
	return data.Upgrades[key] or 0
end

-- The Goo the next level costs for an upgrade at `level`.
function Logic.UpgradeCost(key: string, level: number): number
	local info = upgradeInfo(key)
	if not info then
		return math.huge
	end
	return math.floor(info.BaseCost * info.CostGrowth ^ level + 0.5)
end

-- What an upgrade does at `level`: CashBoost, a multiplier on all cash
-- (levels add up: they don't multiply each other);
-- DropperSpeed, a multiplier on dropper speed; GooBoost, a multiplier on Goo
-- from rebirths; HeadStart, the share of a rebirth's price given back as
-- cash; KeepDecor, how many decorations a rebirth keeps.
function Logic.UpgradeEffect(key: string, level: number): number
	local info = upgradeInfo(key)
	if not info then
		return 0
	end
	if key == "CashBoost" or key == "DropperSpeed" or key == "GooBoost" then
		return 1 + info.Step * level
	end
	return info.Step * level
end

function Logic.DropperSpeed(data: PlayerData): number
	return Logic.UpgradeEffect("DropperSpeed", Logic.UpgradeLevel(data, "DropperSpeed"))
end

-- Returns true, or false plus a reason the player can be shown. `key` may be
-- anything (it comes from the client).
function Logic.TryBuyUpgrade(data: PlayerData, key: any): (boolean, string?)
	local info = upgradeInfo(key)
	if not info then
		return false, "That upgrade does not exist."
	end
	local level = Logic.UpgradeLevel(data, key)
	if level >= (if info.MaxLevel > 0 then info.MaxLevel else MAX_UPGRADE_LEVEL) then
		return false, "That upgrade is at its top level!"
	end
	local cost = Logic.UpgradeCost(key, level)
	if not (data.Goo >= cost) then
		return false, "Not enough Goo! Rebirth to get more."
	end
	data.Goo -= cost
	data.Upgrades[key] = level + 1
	return true, nil
end

---------------------------------------------------------------------------
-- Income
---------------------------------------------------------------------------

-- Cash per second from conveyors (before any multiplier) and from generators.
function Logic.BaseIncome(owned: { [string]: boolean }): (number, number)
	local lineRate: { [string]: number } = {}
	local lineMult: { [string]: number } = {}
	local generators = 0
	for _, item in Catalog.Items do
		if owned[item.Id] then
			if item.Kind == "Dropper" and item.Line and item.Value and item.Interval then
				lineRate[item.Line] = (lineRate[item.Line] or 0) + item.Value / item.Interval
			elseif item.Kind == "Upgrader" and item.Line and item.Multiplier then
				lineMult[item.Line] = (lineMult[item.Line] or 1) * item.Multiplier
			elseif item.Kind == "Generator" and item.Income then
				generators += item.Income
			end
		end
	end
	local conveyors = 0
	for line, rate in lineRate do
		conveyors += rate * (lineMult[line] or 1)
	end
	return conveyors, generators
end

-- How much more a complete factory earns with one more level of an upgrade
-- (0.08 = 8% more), for a player with `rebirths` rebirths and these upgrade
-- levels. 0 for upgrades that don't change the income. The Lab window shows
-- it, so players can compare the rows.
function Logic.UpgradeIncomeGain(rebirths: number, upgrades: { [string]: number }, key: string): number
	local info = upgradeInfo(key)
	if not info then
		return 0
	end
	local level = upgrades[key] or 0
	if info.MaxLevel > 0 and level >= info.MaxLevel then
		return 0
	end
	if key == "CashBoost" then
		return info.Step / (1 + info.Step * level)
	elseif key == "DropperSpeed" then
		local owned = {}
		for _, item in Catalog.Items do
			if item.MinRebirth <= rebirths then
				owned[item.Id] = true
			end
		end
		local conveyors, generators = Logic.BaseIncome(owned)
		local speed = 1 + info.Step * level
		return conveyors * info.Step / (conveyors * speed + generators)
	end
	return 0
end

-- The upgrade whose next level adds the most income for each Goo it costs,
-- or nil when no upgrade left adds income. The Lab window marks it, so that
-- a player who doesn't want to do sums can follow the mark.
function Logic.BestValueUpgrade(rebirths: number, upgrades: { [string]: number }): string?
	local best: string? = nil
	local bestValue = 0
	for key in Config.Lab.Upgrades :: { [string]: Config.UpgradeInfo } do
		local value = Logic.UpgradeIncomeGain(rebirths, upgrades, key) / Logic.UpgradeCost(key, upgrades[key] or 0)
		-- (The key breaks ties, so the mark doesn't jump around.)
		if value > bestValue or (value == bestValue and value > 0 and best ~= nil and key < best) then
			best, bestValue = key, value
		end
	end
	return best
end

-- Multiplier applied to blob values on one line (for the client's visuals).
function Logic.LineMultiplier(owned: { [string]: boolean }, line: string): number
	local mult = 1
	for _, item in Catalog.Items do
		if owned[item.Id] and item.Kind == "Upgrader" and item.Line == line and item.Multiplier then
			mult *= item.Multiplier
		end
	end
	return mult
end

function Logic.BonusPercent(ctx: Context): number
	local econ = Config.Economy
	local bonus = math.min(econ.FriendBonusMax, econ.FriendBonusPerFriend * math.max(0, ctx.FriendsInServer))
	if ctx.InGroup then
		bonus += econ.GroupBonus
	end
	if ctx.Premium then
		bonus += econ.PremiumBonus
	end
	return bonus
end

-- Total multiplier on everything the factory makes.
function Logic.Multiplier(data: PlayerData, ctx: Context, includeBoost: boolean): number
	local econ = Config.Economy
	local mult = Logic.RebirthMultiplier(data.Rebirths)
	if ctx.DoubleCash then
		mult *= econ.DoubleCashMultiplier
	end
	if ctx.VIP then
		mult *= econ.VipMultiplier
	end
	mult *= 1 + Logic.BonusPercent(ctx)
	mult *= Logic.UpgradeEffect("CashBoost", Logic.UpgradeLevel(data, "CashBoost"))
	if includeBoost and data.BoostSeconds > 0 then
		mult *= econ.BoostMultiplier
	end
	if includeBoost then
		mult *= ctx.EventMultiplier -- a scheduled event; temporary, like the boost
	end
	return mult
end

-- What a generator's catalog income is multiplied by. This is
-- Logic.Multiplier and the Turbo Droppers pass: with the pass droppers drop
-- faster and generators pump faster, so every machine makes more. The
-- client shows the generators' "+$" popups with it.
function Logic.GeneratorMultiplier(data: PlayerData, ctx: Context, includeBoost: boolean): number
	local mult = Logic.Multiplier(data, ctx, includeBoost)
	if ctx.TurboDroppers then
		mult *= Config.Economy.TurboDropperMultiplier
	end
	return mult
end

function Logic.IncomePerSecond(data: PlayerData, ctx: Context, includeBoost: boolean): number
	local conveyors, generators = Logic.BaseIncome(data.Owned)
	conveyors *= Logic.DropperSpeed(data)
	return (conveyors + generators) * Logic.GeneratorMultiplier(data, ctx, includeBoost)
end

-- Income used to size rewards (cash packs, codes, daily rewards). The temporary
-- 2x boost and scheduled events are left out so rewards do not swing around.
function Logic.RewardIncome(data: PlayerData, ctx: Context): number
	return Logic.IncomePerSecond(data, ctx, false)
end

-- A copy of the save for sizing rewards for coming back (daily rewards, free
-- gifts, codes, offline earnings): it has the better of the factory the
-- player owns now and the one they owned at their last rebirth. A factory
-- only grows between rebirths, so that is the best one of this rebirth and
-- the one before. Logic.RewardIncome of the copy is the income to use.
function Logic.ReturnBasis(data: PlayerData): PlayerData
	local basis = table.clone(data)
	-- (A copy, so Lab upgrades bought later don't change a reward that is
	-- worked out again from this basis.)
	basis.Upgrades = table.clone(data.Upgrades)
	local conveyors, generators = Logic.BaseIncome(data.Owned)
	local lastConveyors, lastGenerators = Logic.BaseIncome(data.LastFactory)
	if lastConveyors + lastGenerators > conveyors + generators then
		basis.Owned = table.clone(data.LastFactory)
	else
		basis.Owned = table.clone(data.Owned)
	end
	return basis
end

-- Income used to size rewards for coming back (see Logic.ReturnBasis).
function Logic.ReturnIncome(data: PlayerData, ctx: Context): number
	return Logic.RewardIncome(Logic.ReturnBasis(data), ctx)
end

-- Advances the factory by dt seconds. Returns the cash earned.
function Logic.Tick(data: PlayerData, ctx: Context, dt: number, autoCollect: boolean): number
	local earned = Logic.IncomePerSecond(data, ctx, true) * dt
	if not isFiniteNumber(earned) or earned < 0 then
		earned = 0
	end
	if autoCollect then
		data.Cash += earned + data.Bank
		data.Bank = 0
	else
		data.Bank += earned
	end
	data.TotalEarned += earned
	Orders.NoteIncome(data, earned) -- (the daily "Earn" order counts only this)
	if data.BoostSeconds > 0 then
		data.BoostSeconds = math.max(0, data.BoostSeconds - dt)
	end
	data.Stats.PlayTime += dt
	return earned
end

-- Moves the plot's uncollected cash into the wallet. Returns the amount.
function Logic.Collect(data: PlayerData): number
	local amount = data.Bank
	if amount <= 0 then
		return 0
	end
	data.Cash += amount
	data.Bank = 0
	return amount
end

function Logic.AddCash(data: PlayerData, amount: number)
	if isFiniteNumber(amount) and amount > 0 then
		data.Cash += amount
		data.TotalEarned += amount
	end
end

---------------------------------------------------------------------------
-- Rebirth
---------------------------------------------------------------------------

-- The Goo a rebirth gives right now. Before the player can afford the
-- rebirth, it is what the rebirth will give at its price. Cash past the
-- price, in the wallet or still on the collector pad, adds to it.
function Logic.RebirthGoo(data: PlayerData): number
	local lab = Config.Lab
	local price = Logic.RebirthPrice(data.Rebirths)
	local wealth = math.max(0, data.Cash) + math.max(0, data.Bank)
	local surplus = if price > 0 then math.max(1, wealth / price) else 1
	local goo = lab.GooBase * lab.GooGrowth ^ data.Rebirths * surplus ^ lab.SurplusPower
	goo *= Logic.UpgradeEffect("GooBoost", Logic.UpgradeLevel(data, "GooBoost"))
	if not isFiniteNumber(goo) then
		return 0
	end
	return math.floor(goo + 1e-6)
end

-- The cash the Head Start upgrade gives after the player's next rebirth.
function Logic.HeadStartCash(data: PlayerData): number
	local share = Logic.UpgradeEffect("HeadStart", Logic.UpgradeLevel(data, "HeadStart"))
	return math.floor(Logic.RebirthPrice(data.Rebirths) * share)
end

-- The decorations a rebirth keeps (the Slime-proof Decor upgrade), out of
-- those the player owns: the cheapest first.
function Logic.KeptDecor(data: PlayerData): { string }
	local keep = Logic.UpgradeEffect("KeepDecor", Logic.UpgradeLevel(data, "KeepDecor"))
	local kept = {}
	local seen = 0
	for _, item in Catalog.Items do
		if item.Kind == "Decor" then
			seen += 1
			if seen > keep then
				break
			end
			if data.Owned[item.Id] then
				table.insert(kept, item.Id)
			end
		end
	end
	return kept
end

function Logic.CanRebirth(data: PlayerData): (boolean, string?)
	local price = Logic.RebirthPrice(data.Rebirths)
	if data.Cash < price then
		return false, "You need more cash to rebirth."
	end
	return true, nil
end

-- Resets the factory for a bigger multiplier. Nothing is thrown away: the
-- cash (wallet and collector pad) turns into Goo, and the Slime Lab's
-- upgrades can give some cash and decorations back.
function Logic.Rebirth(data: PlayerData): (boolean, string?, RebirthResult?)
	local ok, reason = Logic.CanRebirth(data)
	if not ok then
		return false, reason, nil
	end
	local result: RebirthResult = {
		Goo = Logic.RebirthGoo(data),
		StartCash = Logic.HeadStartCash(data),
		PlaySeconds = math.max(0, data.Stats.PlayTime - data.Stats.RebirthAt),
		Kept = 0,
	}
	data.Stats.RebirthAt = data.Stats.PlayTime
	local owned = Catalog.DefaultOwned()
	for _, id in Logic.KeptDecor(data) do
		owned[id] = true
		result.Kept += 1
	end
	data.Rebirths += 1
	data.Cash = 0
	data.Bank = 0
	-- The factory to size rewards for coming back from: this one, unless the
	-- one before it was better (a player who rebirths again before building
	-- much, with offline cash or a big reward, keeps the good one).
	-- (A new table each time: copies made by Logic.ReturnBasis may share it.)
	local conveyors, generators = Logic.BaseIncome(data.Owned)
	local lastConveyors, lastGenerators = Logic.BaseIncome(data.LastFactory)
	if conveyors + generators >= lastConveyors + lastGenerators then
		data.LastFactory = data.Owned
	end
	data.Owned = owned
	data.Goo += result.Goo
	Logic.AddCash(data, result.StartCash)
	return true, nil, result
end

---------------------------------------------------------------------------
-- Rewards
---------------------------------------------------------------------------

-- A cash reward worth `minutes` of income, but never less than `minimum`.
function Logic.IncomeReward(income: number, minutes: number?, minimum: number?): number
	local amount = 0
	if minutes then
		amount = math.floor(math.max(0, income) * minutes * 60)
	end
	if minimum then
		amount = math.max(amount, minimum)
	end
	return amount
end

-- The cash a reward for coming back is worth: minutes of `income`, kept
-- between its two shares of the price of the next rebirth after `rebirths`.
-- The floor wins if the two cross.
function Logic.ReturnReward(size: RewardSize, income: number, rebirths: number): number
	local price = Logic.RebirthPrice(rebirths)
	local amount = 0
	if size.IncomeMinutes and isFiniteNumber(income) then
		amount = math.max(0, income) * size.IncomeMinutes * 60
	end
	if size.CapShare then
		amount = math.min(amount, size.CapShare * price)
	end
	amount = math.max(amount, (size.FloorShare or 0) * price, size.Minimum or 0)
	return if isFiniteNumber(amount) then math.floor(amount) else 0
end

-- A daily reward, free gift or code as a RewardSize (they have its fields).
local function sizeOf(def: any): RewardSize
	return def
end

-- The cash a daily reward or free gift is worth at this income.
function Logic.DailyCash(day: number, income: number, rebirths: number): number
	local def = Config.Daily.Rewards[day]
	return if def then Logic.ReturnReward(sizeOf(def), income, rebirths) else 0
end

function Logic.GiftCash(index: number, income: number, rebirths: number): number
	local def = Config.Gifts[index]
	return if def then Logic.ReturnReward(sizeOf(def), income, rebirths) else 0
end

-- The cash a cash pack (or the Starter Pack, or a video ad) is worth for a
-- player with `rebirths` rebirths: sized like the rewards for coming back.
-- `income`: Logic.ReturnIncome, so a pack isn't small just after a rebirth.
function Logic.CashPackAmount(product: Config.ProductInfo, income: number, rebirths: number): number
	if not product.IncomeMinutes then
		return 0
	end
	return Logic.ReturnReward(sizeOf(product), income, rebirths)
end

-- Whether the shop offers this player the one-time Starter Pack: not at the
-- very start (after the first rebirth or some minutes of play), and never
-- once it has been bought.
function Logic.StarterPackOffered(data: PlayerData): boolean
	if data.StarterPack then
		return false
	end
	return data.Rebirths >= 1 or data.Stats.PlayTime >= Config.Offers.StarterPackMinutes * 60
end

-- A copy of what sets the income (the factory and rebirths), for working a
-- reward out again later from the same factory.
function Logic.IncomeBasis(data: PlayerData): PlayerData
	local basis = table.clone(data)
	basis.Owned = table.clone(data.Owned)
	basis.Upgrades = table.clone(data.Upgrades)
	return basis
end

-- Offline earnings for the time since the player was last seen: a share of
-- the income for the time away, kept between two shares of the price of the
-- next rebirth (after `rebirths`) for each hour away. Both limits grow with
-- the time away, so leaving and rejoining over and over never pays more than
-- staying away once. Night Shift raises both limits as much as it raises the
-- rate, so for the same time away it always pays that much more (and then
-- for more hours). Returns the amount and the number of seconds paid for.
function Logic.OfflineEarnings(
	lastSeen: number,
	now: number,
	income: number,
	nightShift: boolean,
	rebirths: number
): (number, number)
	if lastSeen <= 0 then
		return 0, 0
	end
	local away = now - lastSeen
	if away < Config.Offline.MinSecondsAway then
		return 0, 0
	end
	local cfg = Config.Offline
	local maxSeconds = (if nightShift then cfg.NightShiftMaxHours else cfg.FreeMaxHours) * 3600
	local rate = if nightShift then cfg.NightShiftRate else cfg.FreeRate
	local paid = math.min(away, maxSeconds)
	local perHour = Logic.RebirthPrice(rebirths) * paid / 3600 * rate / cfg.FreeRate
	local amount = if isFiniteNumber(income) then math.max(0, income) * paid * rate else 0
	amount = math.min(amount, cfg.CapSharePerHour * perHour)
	amount = math.max(amount, cfg.FloorSharePerHour * perHour)
	return if isFiniteNumber(amount) then math.floor(amount) else 0, paid
end

-- Returns: can claim now, seconds until claimable, which day (1-7) is next.
function Logic.DailyStatus(data: PlayerData, now: number): (boolean, number, number)
	local cfg = Config.Daily
	local days = #cfg.Rewards
	local streak = data.DailyStreak
	if data.LastDailyClaim <= 0 then
		return true, 0, 1
	end
	local elapsed = now - data.LastDailyClaim
	local cooldown = cfg.CooldownHours * 3600
	if elapsed < cooldown then
		return false, cooldown - elapsed, (streak % days) + 1
	end
	if elapsed > cfg.StreakResetHours * 3600 then
		streak = 0
	end
	return true, 0, (streak % days) + 1
end

function Logic.ClaimDaily(data: PlayerData, now: number, income: number): (Reward?, string?)
	local canClaim, wait = Logic.DailyStatus(data, now)
	if not canClaim then
		return nil, "Come back in " .. Format.Time(math.ceil(wait)) .. "!"
	end
	local cfg = Config.Daily
	local streak = data.DailyStreak
	if data.LastDailyClaim > 0 and now - data.LastDailyClaim > cfg.StreakResetHours * 3600 then
		streak = 0
	end
	local day = (streak % #cfg.Rewards) + 1
	local def = cfg.Rewards[day]
	local reward: Reward = {
		Cash = Logic.ReturnReward(sizeOf(def), income, data.Rebirths),
		BoostSeconds = def.BoostSeconds or 0,
		Size = sizeOf(def),
		Rebirths = data.Rebirths,
	}
	data.DailyStreak = streak + 1
	data.LastDailyClaim = now
	Logic.AddCash(data, reward.Cash)
	data.BoostSeconds += reward.BoostSeconds
	return reward, nil
end

---------------------------------------------------------------------------
-- Free gifts (Config.Gifts): opened by playing; `claimed` is this session's.
---------------------------------------------------------------------------

-- Seconds of play still needed before gift `index` opens (0 when open).
function Logic.GiftWait(index: number, played: number): number
	local def = Config.Gifts[index]
	if not def then
		return math.huge
	end
	return math.max(0, def.Minutes * 60 - played)
end

-- Returns: gifts open and not claimed yet, and seconds until the next
-- unclaimed gift opens (math.huge when every gift is open or claimed).
function Logic.GiftStatus(claimed: { [number]: boolean }, played: number): (number, number)
	local ready, nextWait = 0, math.huge
	for index in Config.Gifts do
		if not claimed[index] then
			local wait = Logic.GiftWait(index, played)
			if wait <= 0 then
				ready += 1
			else
				nextWait = math.min(nextWait, wait)
			end
		end
	end
	return ready, nextWait
end

function Logic.ClaimGift(
	data: PlayerData,
	claimed: { [number]: boolean },
	index: any,
	played: number,
	income: number
): (Reward?, string?)
	if type(index) ~= "number" or index % 1 ~= 0 or not Config.Gifts[index] then
		return nil, "That gift doesn't exist."
	end
	if claimed[index] then
		return nil, "You already opened that gift."
	end
	local wait = math.ceil(Logic.GiftWait(index, played))
	if wait > 0 then
		local left = if wait >= 60 then tostring(math.ceil(wait / 60)) .. " min" else tostring(wait) .. " s"
		return nil, "Keep playing! That gift opens in " .. left .. "."
	end
	local def = Config.Gifts[index]
	local reward: Reward = {
		Cash = Logic.ReturnReward(sizeOf(def), income, data.Rebirths),
		BoostSeconds = def.BoostSeconds or 0,
		Size = sizeOf(def),
		Rebirths = data.Rebirths,
	}
	claimed[index] = true
	Logic.AddCash(data, reward.Cash)
	data.BoostSeconds += reward.BoostSeconds
	return reward, nil
end

---------------------------------------------------------------------------
-- Factory Orders (see Orders for the orders themselves)
---------------------------------------------------------------------------

-- Pays an order's reward, sized from `income` (pass Logic.ReturnIncome, so
-- that an order claimed just after a rebirth isn't worth next to nothing)
-- and kept under a small share of the next rebirth's price.
local function payOrder(data: PlayerData, def: Orders.Reward, income: number): Reward
	local size: RewardSize? = if def.IncomeMinutes or def.Minimum
		then { IncomeMinutes = def.IncomeMinutes, Minimum = def.Minimum, CapShare = Orders.CASH_CAP_SHARE }
		else nil
	local reward: Reward = {
		Cash = if size then Logic.ReturnReward(size, income, data.Rebirths) else 0,
		BoostSeconds = def.BoostSeconds or 0,
		Size = size,
		Rebirths = data.Rebirths,
	}
	Logic.AddCash(data, reward.Cash)
	data.BoostSeconds += reward.BoostSeconds
	return reward
end

-- An order paid without a claim: it was finished when its day ended.
export type LateOrder = { Reward: Reward, Label: string }

-- Picks today's daily orders if the day (UTC) has changed. Yesterday's
-- orders that were finished but never claimed are paid now, at `income`,
-- and returned (see Orders.Roll). `goalIncome` sizes the new "Earn" order:
-- it is only called when new orders are picked (pass Logic.ReturnIncome).
-- `giftsLeft`: the free gifts the player can still open this visit (see
-- Orders.Roll; all of them when left out).
function Logic.RollOrders(
	data: PlayerData,
	now: number,
	income: number,
	goalIncome: () -> number,
	giftsLeft: number?
): { LateOrder }
	local paid: { LateOrder } = {}
	if not Orders.NeedsRoll(data, now) then
		return paid
	end
	local _, late = Orders.Roll(data, now, goalIncome(), giftsLeft)
	for _, order in late do
		table.insert(paid, { Reward = payOrder(data, order.Reward, income), Label = order.Label })
	end
	return paid
end

-- Claims the order in `slot` (from the client: 0 the chain's current order,
-- 1-3 a daily order, 4 the daily bonus) if it is done, and pays its reward.
-- Returns the reward and a short name for analytics, or nil and a reason.
-- (Call Logic.RollOrders first: a claim never changes the day's orders.)
function Logic.ClaimOrder(data: PlayerData, slot: any, now: number, income: number): (Reward?, string)
	local def, label = Orders.Claim(data, slot, now)
	if not def then
		return nil, label
	end
	return payOrder(data, def, income), label
end

function Logic.NormalizeCode(code: any): string?
	if type(code) ~= "string" or #code > 40 then
		return nil
	end
	local cleaned = string.upper((string.gsub(code, "%s", "")))
	if #cleaned == 0 or #cleaned > 32 or string.find(cleaned, "[^%w_]") then
		return nil
	end
	return cleaned
end

-- Checks the server's code list, which is edited by hand. Returns the codes
-- that are fine, and what is wrong with the others (one line each, for the
-- output window): a broken code is left out, the rest keep working.
function Logic.CheckCodes(raw: any): ({ [string]: Config.CodeReward }, { string })
	local codes: { [string]: Config.CodeReward } = {}
	local problems: { string } = {}
	if type(raw) ~= "table" then
		return codes, { "the Codes module must return the list of codes (a table)" }
	end
	for key, def in raw do
		local name = tostring(key)
		if type(key) ~= "string" or Logic.NormalizeCode(key) ~= key then
			table.insert(
				problems,
				'code "'
					.. name
					.. "\" can't be typed by players: use capital letters, digits and _ only (no spaces or dashes)"
			)
			continue
		end
		if type(def) ~= "table" then
			table.insert(problems, 'code "' .. name .. '" must be a list of rewards, like { BoostSeconds = 600 }')
			continue
		end
		local sound, gives = true, false
		for _, field in { "IncomeMinutes", "FloorShare", "CapShare", "Minimum", "BoostSeconds", "ExpiresAt" } do
			local v = def[field]
			if v ~= nil and not (isFiniteNumber(v) and v >= 0) then
				table.insert(problems, 'code "' .. name .. '": ' .. field .. " must be a number")
				sound = false
			elseif v ~= nil and v > 0 and field ~= "ExpiresAt" and field ~= "CapShare" then
				gives = true
			end
		end
		if sound and not gives then
			table.insert(problems, 'code "' .. name .. '" gives nothing')
			sound = false
		end
		if sound then
			codes[key] = def
		end
	end
	return codes, problems
end

-- `codes` is the server's code list (ServerScriptService → Server → Codes).
function Logic.RedeemCode(
	data: PlayerData,
	rawCode: any,
	now: number,
	income: number,
	codes: { [string]: Config.CodeReward }
): (Reward?, string?)
	local code = Logic.NormalizeCode(rawCode)
	if not code then
		return nil, "That code is not valid."
	end
	local def = codes[code]
	if not def then
		return nil, "That code is not valid."
	end
	if def.ExpiresAt and now > def.ExpiresAt then
		return nil, "That code has expired."
	end
	if data.RedeemedCodes[code] then
		return nil, "You already used this code."
	end
	local reward: Reward = {
		Cash = Logic.ReturnReward(sizeOf(def), income, data.Rebirths),
		BoostSeconds = def.BoostSeconds or 0,
		Size = sizeOf(def),
		Rebirths = data.Rebirths,
	}
	data.RedeemedCodes[code] = true
	Logic.AddCash(data, reward.Cash)
	data.BoostSeconds += reward.BoostSeconds
	return reward, nil
end

---------------------------------------------------------------------------
-- Robux purchases (idempotency bookkeeping)
---------------------------------------------------------------------------

function Logic.HasReceipt(data: PlayerData, purchaseId: string): boolean
	return table.find(data.Receipts, purchaseId) ~= nil
end

function Logic.RecordReceipt(data: PlayerData, purchaseId: string)
	if Logic.HasReceipt(data, purchaseId) then
		return
	end
	table.insert(data.Receipts, purchaseId)
	while #data.Receipts > Config.Data.MaxReceiptsKept do
		table.remove(data.Receipts, 1)
	end
end

function Logic.ForgetReceipt(data: PlayerData, purchaseId: string)
	local index = table.find(data.Receipts, purchaseId)
	if index then
		table.remove(data.Receipts, index)
	end
end

---------------------------------------------------------------------------
-- Scheduled events (Config.Events)
---------------------------------------------------------------------------

-- What is wrong with an event entry, or nil if it can run.
function Logic.EventProblem(event: any): string?
	if type(event) ~= "table" then
		return "it is not a table"
	end
	if type(event.Name) ~= "string" or event.Name == "" then
		return "it needs a Name"
	end
	if not isFiniteNumber(event.StartsAt) or not isFiniteNumber(event.EndsAt) then
		return "StartsAt and EndsAt must be unix times (numbers)"
	end
	if event.EndsAt <= event.StartsAt then
		return "EndsAt must be after StartsAt"
	end
	if not isFiniteNumber(event.CashMultiplier) or event.CashMultiplier < 1 or event.CashMultiplier > 100 then
		return "CashMultiplier must be a number from 1 to 100"
	end
	return nil
end

-- The event running at `now` (unix time), if any. Events that overlap do not
-- stack: the biggest multiplier wins. Broken entries are skipped.
function Logic.ActiveEvent(now: number, events: { Config.EventInfo }?): Config.EventInfo?
	local best: Config.EventInfo? = nil
	for _, event in events or Config.Events do
		if Logic.EventProblem(event) == nil and now >= event.StartsAt and now < event.EndsAt then
			if best == nil or event.CashMultiplier > best.CashMultiplier then
				best = event
			end
		end
	end
	return best
end

-- The next event that starts within `within` seconds of `now`, if any.
function Logic.UpcomingEvent(now: number, within: number, events: { Config.EventInfo }?): Config.EventInfo?
	local best: Config.EventInfo? = nil
	for _, event in events or Config.Events do
		if Logic.EventProblem(event) == nil and event.StartsAt > now and event.StartsAt - now <= within then
			if best == nil or event.StartsAt < best.StartsAt then
				best = event
			end
		end
	end
	return best
end

---------------------------------------------------------------------------
-- Referrals (Config.Referral)
---------------------------------------------------------------------------

-- The inviter's user id from Player:GetJoinData(), or 0 if the player was
-- not invited (or "invited" themselves).
function Logic.ReferrerFrom(joinData: any, ownUserId: number): number
	local id = if type(joinData) == "table" then joinData.ReferredByPlayerId else nil
	if not isFiniteNumber(id) or id <= 0 or id % 1 ~= 0 or id == ownUserId then
		return 0
	end
	return id
end

-- An invited player's milestone: they have paid for a machine (or have
-- rebirthed, which takes many). Joining alone earns nobody a reward.
function Logic.ReferralMilestone(data: PlayerData): boolean
	if data.Rebirths > 0 then
		return true
	end
	for id in data.Owned do
		local item = Catalog.Get(id)
		if item and item.Price > 0 then
			return true
		end
	end
	return false
end

-- Pays the inviter for up to `count` invited friends, inside the cap.
-- Returns how many were paid.
function Logic.PayReferrals(data: PlayerData, count: number): number
	local cfg = Config.Referral
	local paid = math.clamp(math.floor(count), 0, math.max(0, cfg.MaxRewards - data.Referral.Rewards))
	data.Referral.Rewards += paid
	data.BoostSeconds += paid * cfg.InviterBoostSeconds
	return paid
end

---------------------------------------------------------------------------
-- Leaderboards
---------------------------------------------------------------------------

-- Total earnings are kept in the leaderboard store as a log-scale integer
-- (OrderedDataStores only take integers, and tycoon numbers get absurd).
local EARNED_LOG_SCALE = 1e7

function Logic.EncodeEarned(totalEarned: number): number
	if not isFiniteNumber(totalEarned) then
		return 0
	end
	return math.floor(math.log10(math.max(0, totalEarned) + 1) * EARNED_LOG_SCALE + 0.5)
end

-- The log scale keeps about 7 digits, so the amount is rounded to 6: $1,000
-- comes back as $1,000, not $999.99 (which the board would show as "$999").
function Logic.DecodeEarned(value: number): number
	local amount = 10 ^ (value / EARNED_LOG_SCALE) - 1
	if not isFiniteNumber(amount) or amount <= 0 then
		return 0
	end
	local exponent = math.floor(math.log10(amount))
	if exponent >= 5 then
		local unit = 10 ^ (exponent - 5)
		return math.floor(amount / unit + 0.5) * unit
	end
	local unit = 10 ^ (5 - exponent)
	return math.floor(amount * unit + 0.5) / unit
end

return Logic
