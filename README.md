# Slime Factory Tycoon

An original Roblox tycoon. Every player gets a slime factory: droppers spit out
glowing slime, conveyors carry it through upgraders that multiply its value,
and the seller turns it into cash. Buy more machines, open new conveyor lines,
then **rebirth** for a permanent cash multiplier and bigger unlocks (a third
line, a golden statue, the Slime Rocket). Up to 8 players share a server, and
friends playing together earn more.

![Thumbnail](store/thumbnail_1_factory.png)

## What's in this folder

| File | What it is |
| --- | --- |
| `SlimeFactoryTycoon.rbxl` | **The whole game.** Open it in Roblox Studio. |
| `store/` | Game icon and thumbnails for your game page, rendered from the game's own models. |
| `LAUNCH_CHECKLIST.md` | Step by step: publish, set up payments, get players. |
| `src/`, `tools/`, `tests/`, `assets/` | The source code and build tools. You only need these to change the game with code. |

## Try it (2 minutes)

1. Open **Roblox Studio** → **File → Open from File…** → pick `SlimeFactoryTycoon.rbxl`.
2. Press **Play** (F5).
3. You spawn in your own factory. Step on a **green button** to buy the machine
   it names. Cash piles up in the **gold collector pad**: step on it to collect.
   Follow the glowing arrow if you're not sure what to do next.
4. A pop-up says progress is **not being saved**. That is normal in Studio. It
   goes away once the game is published and you turn on *Game Settings →
   Security → Enable Studio Access to API Services*.

To test with several players: **Test** tab → *Clients and Servers* → choose 2–3
players → **Start**.

## Publish it

1. **File → Publish to Roblox As…** → *Create new game*. Name it
   *Slime Factory Tycoon* and set the genre to *Tycoon*.
2. Set **Max Players to 8**: there are 8 factories. Do this in Studio under
   *Game Settings → Places*, or in the Creator Dashboard (create.roblox.com)
   in your place's settings ("server size"). With more than 8 players, extra
   players wait for a free factory and are told so.
3. On the Creator Dashboard, upload `store/icon.png` as the game icon and the
   `store/thumbnail_*.png` images as thumbnails.
4. Set the game to **Public** when you're happy with it.
5. Optional, free: turn on Roblox's automatic translation so players see the
   game in their own language (LAUNCH_CHECKLIST.md, step 2b). The game
   already keeps player names, cash amounts and times out of it.

## Make money from it

The shop is already built into the game (🛒 button). Each item shows **Soon**
until you create it on Roblox and paste its ID into the game's settings file.

1. Creator Dashboard → your game → **Monetization → Passes**: create these 5
   passes. **Developer Products**: create these 4 products. You can upload any
   square picture as an image.
2. Copy each item's **ID number**.
3. In Studio, open **ReplicatedStorage → Shared → Config** and paste each ID
   into the matching `Id = 0` line. (If you build with the code tools, edit
   `src/shared/Config.luau` instead.)
4. **File → Publish to Roblox** again.

| Game pass | What it does | Suggested price |
| --- | --- | --- |
| 2x Cash | Doubles all income forever | 199 R$ |
| Auto Collect | Cash goes straight to the wallet | 149 R$ |
| Turbo Droppers | Droppers work 50% faster | 129 R$ |
| VIP | +20% cash, gold [VIP] chat tag, VIP name tag | 249 R$ |
| Night Shift | Earn 60% offline for up to 12 h (instead of 25% for 2 h) | 99 R$ |

| Developer product (buy again and again) | What it gives | Suggested price |
| --- | --- | --- |
| Bucket of Cash | 10 minutes of income | 25 R$ |
| Barrel of Cash | 1 hour of income | 99 R$ |
| Vault of Cash | 6 hours of income | 399 R$ |
| 2x Boost (30 min) | Double cash for 30 minutes | 49 R$ |

Cash packs scale with the player's income, so they stay worth buying all game long.
Purchases are saved safely: a player is never charged without getting the item,
and never gets an item twice for one payment.

You also earn **Premium Payouts** automatically when Roblox Premium members play,
and Premium members get +10% cash in game (a reason for them to stay).

**Video ads (optional):** players can choose to watch a short video ad for a
free Bucket of Cash (once every 10 minutes), and Roblox pays you for every ad
watched to the end. The 📺 button is already in the game. It stays hidden until
Roblox serves your game ads, which takes about 2,000 visitors a month and a
switch in the Creator Dashboard (see LAUNCH_CHECKLIST.md, step 3b). Roblox
never shows it to players it doesn't show ads to, such as under-13s.

## Change things

Everything you're likely to tweak is in **Config** (ReplicatedStorage → Shared → Config):

- **Codes**: `SLIME`, `RELEASE` and `GOOEY` work at launch. Add new ones in
  **ServerScriptService → Server → Codes** (`src/server/Codes.luau`) and post
  them on your group or socials. Players love codes. The list stays on the
  server, so nobody can find codes before you announce them.
- **Group bonus**: create a Roblox group and put its ID in `Config.GroupId`.
  Members get +10% cash and a "Join our group" button appears in Settings.
- **Prices, rewards and rebirths**: in `Config.Economy`, `Config.Daily`,
  `Config.Gifts`, `Config.Offline` and `Config.Ads`. Machine prices are in `Shared → Catalog`.
- **Never change `Config.DataStoreName` after launch**: that wipes everyone's progress.

## How a session plays

- The first machines cost almost nothing, so new players see progress in seconds.
- The second conveyor opens within the first 5–10 minutes, and the **first rebirth** comes after about 20 minutes.
- Each rebirth adds +0.5x cash and takes about 15–22 minutes. Rebirths 1, 2 and 3 unlock new machines.
- Daily rewards (a 7-day streak), offline earnings, codes, friend bonus (+10%
  per friend, up to +50%) and global leaderboards bring players back.
- **Free gifts** open as people play (after 2, 5, 10… up to 60 minutes) and
  start again each visit, so sessions run longer. Roblox ranks games partly
  on play time, and Premium Payouts follow it too. Tune them in `Config.Gifts`.
- These rewards are sized to what the player is saving for: minutes of the
  income of their best factory (the one from before their last rebirth
  counts, so a reward is never $0 just after a rebirth), kept between two
  shares of their **next rebirth's price**. A night away is worth up to 40%
  of it, and day 7 of the daily streak a whole rebirth. The shares are in
  `Config.Daily`, `Config.Gifts` and `Config.Offline`.
- An **Invite** button opens Roblox's own invite prompt, so players bring
  friends (and both get the friend bonus).
- Five optional **badges** (free to create) mark milestones: first visit, a
  full factory, first rebirth, $1M earned and 5 rebirths. Roblox shows them
  on the game page and tells the player when they earn one.

## See how players play

Once the game is published it reports to Roblox's analytics (Creator
Dashboard → your game → Analytics): a funnel of a new player's first steps up
to their first rebirth, where cash comes from and where it goes, and events
for rebirths, daily rewards, free gifts and codes. LAUNCH_CHECKLIST.md
(step 5) says what to look at. Nothing is reported from Studio.

## What has been tested, and what still needs you

I build and test the game with code tools, not inside Roblox Studio, which
doesn't run on the machine I work on. Every build:

- checks formatting, lint and strict types on all game code;
- runs 26 unit tests (economy, saving, purchases, codes, daily streaks,
  offline earnings, plus a simulated player who plays to rebirth 4);
- verifies the place file (every script compiles, every module and remote
  exists, every machine model is complete and its attachment points are where
  the scripts expect them);
- runs 13 **simulated playtests**. The real game scripts run on a stand-in for
  the Roblox engine, with servers, players, button clicks, network delay,
  failing or unavailable DataStores, purchases (also while Roblox's game-pass
  check is down, for seconds or for many minutes, with a pass bought while it
  is down, with Roblox slow to show a purchase or reporting it twice, with a
  faked purchase report from a cheating player, with two purchase windows
  opened at once, and with a mistyped pass ID), badges (including a mistyped
  or disabled one), video ads (watched, closed early, unavailable, failing to
  play, the player leaving mid-video or rejoining), a full server with a 9th
  player waiting for a plot, a launch-day rush (a full server of new players
  redeeming codes and buying all at once), and phone and tablet screens (phones from an
  iPhone SE up to a large iPhone, also with a 2x boost running; tablets with
  and without a keyboard; a computer's game window resized while messages are
  on screen). Every playtest also checks the analytics the game reports
  against Roblox's rules and limits, and eight of them check that every
  dollar a player gets or spends is reported: also cash paid as a player
  leaves (whatever order Roblox runs its leave handlers in, and with its
  deferred events), offline earnings, everyone at a busy server's shutdown,
  and right after the launch-day rush, as the server shuts down or six of its
  eight players leave together.

I also drew the real interface (dumped from a simulated session) at PC and
phone screen sizes and fixed what didn't fit: overflowing text and windows
that were too small on phones.

What only Studio or real players can confirm: how it *feels* (movement,
camera, sounds), how the interface looks on real phones and tablets, real
purchase prompts once your IDs are in, real video ads once Roblox serves them
to your game, and performance on low-end devices.
Please do one solo test and one multi-player test in Studio before going public.

## For developers

Tools: [Rojo](https://rojo.space) 7, [Lune](https://lune-org.github.io/docs) 0.11,
StyLua, selene and luau-lsp (optional).

```bash
tools/build.sh                     # build SlimeFactoryTycoon.rbxl and run every check
SKIP_PLAYTESTS=1 tools/build.sh    # same, without the slower playtests
lune run tests/playtest.luau basic -v   # one playtest scenario, verbose
tools/render/make_store_art.sh     # re-render store/ and store/badges (needs Blender 4.2+ and Pillow)

# Interface layout previews without Studio (also screens_narrow, ui_small,
# screens_ads_pc and screens_ads_phone). The preview names anything that sticks
# out of its window and, with --min-tap 44, every button too small for a finger.
lune run tests/playtest.luau screens_pc && lune run tests/playtest.luau screens_phone
python3 tools/render/gui_preview.py build/screens/*.json --font path/to/Fredoka.ttf --min-tap 44
```

- `src/server`: the services that run the game (saving, plots, economy, shop, rewards, leaderboards).
- `src/client`: the interface and visual effects.
- `src/shared`: config, item catalog and the game logic both sides use.
- `tools/build_world.luau`: builds the map, plots and machine models in code.

### Changing what is saved

A player's save carries a version number (`DATA_VERSION` in `src/shared/Logic.luau`).
After an update, old servers keep running for a while next to the new ones, and
a player can land on an old server with a save a new server wrote.

- **Add 1 to `DATA_VERSION` whenever an update adds saved fields or new items.**
  A server that finds a save with a higher version than its own does not open
  it and never writes it. It asks the player to rejoin, so nothing the newer
  version added is lost.
- Keep `Logic.Reconcile` tolerant: it must still accept saves of every older
  version (missing fields get their defaults) and survive garbage values.
- New fields go in `Logic.NewData` and `Logic.Reconcile`, with a unit test.

If Roblox's DataStores are down when a player leaves, the server keeps their
save and tries again every 30 seconds until it works, for as long as the
server runs. A player who comes back to the same server carries on from it.
