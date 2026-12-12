# Slime Factory Tycoon

An original Roblox tycoon. Every player gets a slime factory: droppers spit out
glowing slime, conveyors carry it through upgraders that multiply its value,
and the seller turns it into cash. Buy more machines, open new conveyor lines,
then **rebirth** for a permanent cash multiplier and bigger unlocks (a third
line, a golden statue, the Slime Rocket). Every rebirth also gives **Goo**,
which buys permanent upgrades in the **Slime Lab**. Up to 8 players share a
server, and friends playing together earn more.

![Thumbnail](store/thumbnail_1_factory.png)

## What's in this folder

| File | What it is |
| --- | --- |
| `SlimeFactoryTycoon.rbxl` | **The whole game.** Open it in Roblox Studio. |
| `store/` | Game icon and thumbnails for your game page, rendered from the game's own models. `store/badges/`, `store/passes/` and `store/products/` hold one picture for each badge, game pass and developer product, named after its key in Config (`store/passes/VIP.png`, `store/products/CashLarge.png`): upload each as that item's image, or Roblox shows a grey default. |
| `LAUNCH_CHECKLIST.md` | Step by step: publish, set up payments, get players. |
| `src/`, `tools/`, `tests/`, `assets/` | The source code and build tools. You only need these to change the game with code. |

## Try it (2 minutes)

1. Open **Roblox Studio** → **File → Open from File…** → pick `SlimeFactoryTycoon.rbxl`.
2. Press **Play** (F5).
3. You spawn in your own factory. Step on a **green button** to buy the machine
   it names. Cash piles up in the **gold collector pad**: step on it to collect.
   The strip beside the cash counter says what to do next, and a glowing arrow
   points the way.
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
3. On the Creator Dashboard, upload `store/icon.png` as the game icon and
   `store/thumbnail_1` to `thumbnail_4` as thumbnails, and make all four
   active on the thumbnails page's **Home Page** tab too. Keep
   `thumbnail_5_weekend.png` for a 2x cash weekend event. LAUNCH_CHECKLIST.md
   has the steps and a description to paste.
4. Set the game to **Public** when you're happy with it.
5. Optional, free: turn on Roblox's automatic translation so players see the
   game in their own language (LAUNCH_CHECKLIST.md, step 2b). The game
   already keeps player names, cash amounts and times out of it.

## Make money from it

The shop is already built into the game (🛒 button). Each item shows **Soon**
until you create it on Roblox and paste its ID into the game's settings file.

**The fast way** (one command; needs [Lune](https://lune-org.github.io/docs)
and this project folder on your computer). It creates the 5 passes and 5
products below on Roblox, with their names, descriptions and suggested prices,
and writes their IDs into `src/shared/Config.luau`:

0. Get Lune once (it's one small program, free): download
   [lune-0.11.2-windows-x86_64.zip](https://github.com/lune-org/lune/releases/download/v0.11.2/lune-0.11.2-windows-x86_64.zip)
   (on a Mac, `lune-0.11.2-macos-aarch64.zip` from the
   [same release](https://github.com/lune-org/lune/releases/tag/v0.11.2)),
   and put the `lune.exe` (or `lune`) from it in the project folder. In
   PowerShell, a program in the current folder is run as `.\lune.exe`, so
   type `.\lune.exe run ...` where the commands below say `lune run ...`.
1. Publish the game once (see above), then make an API key at
   <https://create.roblox.com/dashboard/credentials>. Give it these four
   permissions, for this experience only: `game-pass:read`, `game-pass:write`,
   `developer-product:read`, `developer-product:write`.
2. Copy the game's **universe ID**: Creator Dashboard → the ⋯ menu on your
   game's tile → **Copy Universe ID**.
3. In a terminal, in the project folder:

   ```powershell
   # Windows PowerShell
   $env:ROBLOX_API_KEY = "paste-the-key-here"
   lune run tools/create_store_items.luau YOUR_UNIVERSE_ID --dry-run   # shows what it would do
   lune run tools/create_store_items.luau YOUR_UNIVERSE_ID
   ```

   ```bash
   # macOS, Linux, Git Bash
   export ROBLOX_API_KEY="paste-the-key-here"
   lune run tools/create_store_items.luau YOUR_UNIVERSE_ID --dry-run   # shows what it would do
   lune run tools/create_store_items.luau YOUR_UNIVERSE_ID
   ```

4. Rebuild the place (`tools/build.sh`, or
   `rojo build default.project.json -o SlimeFactoryTycoon.rbxl`) and open it,
   or paste the `Id = …,` lines the tool prints into Studio's
   **ReplicatedStorage → Shared → Config**. Then **File → Publish to Roblox**
   again.

5. **Keep the IDs.** They now exist in only one place: the
   `src/shared/Config.luau` the tool changed (or the Config you pasted into
   in Studio). The copy of the project on GitHub still says `Id = 0`. Commit
   and push the changed `src/shared/Config.luau` (`git add
   src/shared/Config.luau`, `git commit -m "Add store item IDs"`, `git
   push`), or give the lines the tool printed to whoever keeps the project
   on GitHub (a Claude cloud session, say) so they are saved there.
6. **From then on, never publish a build whose Config still says `Id = 0`
   for these items.** The shop would show **Soon** again and players would
   lose the passes they paid for until the IDs are back. `tools/build.sh`
   ends with a warning that names every item without an ID. If you do lose
   them, run the tool again: it finds the items on Roblox by name and writes
   the same IDs back, creating nothing.

7. Afterwards, look at the Creator Dashboard once: it should show exactly
   5 passes and 5 products, each name once. The tool checks this itself at
   the end of every run and warns (naming the IDs) if a name exists twice;
   take the copy that isn't in Config off sale, because a player who buys
   it gets nothing.

The key is only read from `ROBLOX_API_KEY`; the tool never prints or saves it.
An item that already exists under the same name is reused, so it is safe to
run again (after an error, say). If Roblox's answer to a create gets lost
(a server error, a dropped connection), the tool looks for the item in
Roblox's list for about half a minute before it tries again, so an item is
not made twice unless that list is very far behind. Pictures in `store/passes/<Key>.png` and
`store/products/<Key>.png` are uploaded with the items if those files exist;
you can also add pictures later on the Creator Dashboard. Badges are not
created by the tool: Roblox makes only 5 a day free.

**By hand instead:**

1. Creator Dashboard → your game → **Monetization → Passes**: create these 5
   passes. **Developer Products**: create these 5 products. You can upload any
   square picture as an image.
2. Copy each item's **ID number**.
3. In Studio, open **ReplicatedStorage → Shared → Config** and paste each ID
   into the matching `Id = 0` line. (If you build with the code tools, edit
   `src/shared/Config.luau` instead.)
4. **File → Publish to Roblox** again.

| Game pass | What it does | Suggested price |
| --- | --- | --- |
| 2x Cash | Doubles what the factory makes while the player plays, forever | 199 R$ |
| Auto Collect | Cash goes straight to the wallet | 149 R$ |
| Turbo Droppers | +50% cash from every machine (droppers drop faster too) | 129 R$ |
| VIP | +30% cash and a gold VIP name tag | 99 R$ |
| Night Shift | 2.4 times the offline cash, for up to 12 h away (instead of 2 h) | 99 R$ |

| Developer product | What it gives | Suggested price |
| --- | --- | --- |
| Starter Pack (once per player) | Cash for a whole rebirth, 1 hour of 2x cash and a "Founder" name tag to keep | 99 R$ |
| Bucket of Cash | Cash worth up to 20% of the next rebirth | 25 R$ |
| Barrel of Cash | Cash for up to a whole rebirth, plus 45 minutes of 2x cash | 99 R$ |
| Vault of Cash | Up to 5 times the cash for the next rebirth (a rebirth turns spare cash into extra Goo), plus 4 hours of 2x cash | 399 R$ |
| 2x Boost (30 min) | Double cash for 30 minutes | 49 R$ |

The cash packs and the boost can be bought again and again. The Starter Pack
shows in the shop after a player's first rebirth or 15 minutes of play, and
goes away once they buy it. It has no countdown and no made-up discount.

Cash packs are sized to the price of the player's next rebirth, so they stay
worth buying all game long, also right after a rebirth when the factory is
empty. The Bucket, Barrel and Vault are worth less than their share until
the factory earns enough: about the first half of the first rebirth, and
for a while after a very early rebirth. There a pack is minutes of income,
with a minimum, and its card always shows the real amount and how far it
goes. The one-time Starter Pack is always cash for a whole rebirth. A rebirth
takes the cash a player has left, so each pack's card says how far it goes
("Covers 20% of your next rebirth"), and the bigger packs add 2x cash time,
which a rebirth doesn't take. The bigger the pack, the more play it saves
for each Robux, and the Starter Pack is the best deal in the shop:
`tests/pacing.luau` checks both. The income passes (2x Cash, Turbo Droppers,
VIP) multiply each other; they don't make cash packs or capped rewards
bigger once those are at their share of the rebirth price.
The shop only shows the price Roblox gives it ("R$ ..." until it answers).
Roblox can set a different price in each country, so the prices above are
only what to type in when you create the items.
Purchases are saved safely: a player is never charged without getting the item,
and never gets an item twice for one payment.

The game makes two offers in the moment, each at most once a visit and never
in a player's first 5 minutes: a line on the welcome-back pop-up saying what
Night Shift would have earned, and a "tap for more" hint on the boost timer
as it runs out. Both only open the shop. Roblox's purchase window opens only
when a player taps a price.

You also earn from Roblox's **Creator Rewards** (they replaced Premium Payouts
in July 2025). The *Daily Engagement Reward* pays you 5 Robux a day for each
player who spends Robux on Roblox, when your game is one of the first three
they play that day and they play it for 10 minutes or more. The *Audience
Expansion Reward* pays 35% of what a new or returning Roblox user spends
(their first $100, for 60 days) when they arrive through your Share Link; it
needs an ID-verified account and 100+ daily players on average. Roblox holds
both for 60 days. See LAUNCH_CHECKLIST.md, steps 3 and 4.
Premium members still get +10% cash in game.

**Video ads (optional):** players can choose to watch a short video ad for a
free Bucket of Cash (once every 30 minutes), and Roblox pays you for every ad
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
- **Events**: list a 2x cash weekend (or any multiplier, any dates) in
  `Config.Events` and publish. Every server starts and ends it by the clock,
  and players see a countdown banner, with a teaser the day before
  (LAUNCH_CHECKLIST.md, step 6).
- **Referral rewards**: `Config.Referral` sets what a new player and the
  friend who invited them get (see "How a session plays"). `Enabled = false`
  turns it off.
- **Invite text**: `Config.InviteMessageId` is an optional text of your own
  for the invite notification friends receive. Paste its ID in quotes;
  `""` means Roblox's standard text (LAUNCH_CHECKLIST.md, step 4).
- **Prices, rewards and rebirths**: in `Config.Economy`, `Config.Daily`,
  `Config.Gifts`, `Config.Offline`, `Config.Ads` and `Config.Offers`. Machine prices are in `Shared → Catalog`.
- **The Slime Lab**: its upgrades, their costs and the Goo a rebirth gives are
  in `Config.Lab`. Rebirth prices, machine prices and the Lab are tuned
  together: after changing any of them, run `lune run tests/pacing.luau` to
  see how long each rebirth now takes for five kinds of players.
- **Never change `Config.DataStoreName` after launch**: that wipes everyone's progress.

## How a session plays

- The first machines cost almost nothing, so new players see progress in seconds.
- The second conveyor opens within the first 5–10 minutes, and the **first rebirth** comes after about 20 minutes.
- Each rebirth adds +0.5x cash. Rebirths 1, 2 and 3 unlock new machines, and
  each is priced so the new machines are worth buying. The third conveyor's
  machines pay for themselves in 1–3 minutes.
- Every rebirth gives **Goo** for the **Slime Lab** (🧪 button, from the first
  rebirth on). Its five upgrades are permanent: more cash (+3% a level, no top
  level; levels add up), faster droppers, more Goo, cash to start each
  rebirth with, and decorations that stay through a rebirth. The window says
  what each next level does to the income, marks the **best value** and
  labels the last two as **comfort**. Nothing is thrown away by a rebirth:
  cash past the price, in the wallet or on the collector pad, turns into
  extra Goo (4x the price doubles it), and the rebirth window says how much
  Goo is coming.
- From the 5th rebirth on, **machines cost more with every rebirth**, in step
  with the rebirth's price and the cash multiplier. So every rebirth is a
  factory to build again: buying machines fills about 80% of a rebirth's
  minutes, and the rest is saving for the rebirth.
- The Lab is a help, not a must. A free player who **never opens it** takes
  13–17 minutes for each of rebirths 2 to 7 and about a minute more for
  every rebirth after that (20 minutes at rebirth 10, 26 at 15, 43 at 30).
  A player who spends Goo well stays at **10–16 minutes** up to rebirth 30
  (5–8 minutes with 2x Cash; the first 30 rebirths: about 6.6 hours free,
  3.3 hours with 2x Cash), and one who spends it without thinking is hardly
  slower.
- Daily rewards (a 7-day streak), offline earnings, codes, friend bonus (+10%
  per friend, up to +50%) and global leaderboards bring players back.
- A **goals strip** in the HUD always shows one thing to do. A new player
  reads plain instructions there (step on the green button, collect at the
  gold pad, what comes next and when). After that it shows **Factory
  Orders**: 25 one-time goals that span the first couple of hours (the last
  is "Play for 2 hours"), each with a reward the player claims on the strip.
  From the first rebirth on there are also three **daily orders** that
  change every day (UTC), with a bonus for finishing all three; orders
  finished but not claimed by midnight are paid when the new ones arrive.
  The rewards are small on purpose (a few seconds of the income of the
  player's best factory and at most 0.2% of the next rebirth, or the order's
  small minimum when that is more, or a short
  2x boost: under 9 minutes of 2x in the whole chain, at most
  2.5 minutes a day from daily orders), so claiming everything shortens a
  rebirth only a little and the 2x boost in the shop keeps its worth.
  Edit them in `Shared → Orders`.
- **Free gifts** open as people play (after 2, 5, 10… up to 60 minutes) and
  start again each visit, so sessions run longer. Roblox ranks games partly
  on play time, and its Daily Engagement Reward counts players who stay 10
  minutes or more. Tune them in `Config.Gifts`.
- These rewards are sized to what the player is saving for: minutes of the
  income of their best factory (the one from before their last rebirth
  counts, so a reward is never $0 just after a rebirth), kept between two
  shares of their **next rebirth's price**. A night away is worth up to 40%
  of it, and day 7 of the daily streak a whole rebirth. Night Shift's limits
  are 2.4 times higher (60% instead of 25%), so for the same time away it
  always pays 2.4 times as much, and it pays for 12 hours instead of 2. The shares are in
  `Config.Daily`, `Config.Gifts` and `Config.Offline`.
- An **Invite** button opens Roblox's own invite prompt, so players bring
  friends (and both get the friend bonus, also when they become Roblox
  friends while playing: the game looks again every minute).
- **Referral rewards**: a *new* player who joins from an invite or a share
  link gets 10 minutes of 2x cash when they first buy a machine with cash
  (the free first Slime Dropper does not count), and the player who invited them gets 10 minutes of 2x cash too: at once if
  they are in the same server, otherwise the next time they join. An
  inviter is rewarded for up to 5 friends. Each new player counts once,
  and inviting yourself or a player who has played before gives nothing.
- Five optional **badges** (free to create) mark milestones: first visit, a
  full factory, first rebirth, $1M earned and 5 rebirths. Roblox shows them
  on the game page and tells the player when they earn one.

## See how players play

Once the game is published it reports to Roblox's analytics (Creator
Dashboard → your game → Analytics): a funnel of a new player's first steps up
to their first rebirth, where cash comes from and where it goes, and events
for rebirths, Slime Lab upgrades, daily rewards, free gifts, codes, referral
rewards and Factory Orders claimed (`OrderClaimed`: how far players get
through the orders). LAUNCH_CHECKLIST.md
(step 5) says what to look at. Nothing is reported from Studio.

## What has been tested, and what still needs you

I build and test the game with code tools, not inside Roblox Studio, which
doesn't run on the machine I work on. Every build:

- checks formatting, lint and strict types on all game code (the formatting
  check needs a StyLua that reads Luau, like the official releases; with one
  that can't, the build says it skipped it);
- runs 72 unit tests (economy and prices, saving and repairing damaged
  saves, purchases and receipts, codes (also a broken one), daily streaks,
  offline earnings, the Slime Lab, Factory Orders, cash packs, events,
  referrals, plus a simulated player who plays to rebirth 6);
- runs the store items tool (`tools/create_store_items.luau`) against a fake
  Roblox API on the build machine (`tests/store_items.luau`): what it sends,
  that it reuses items that exist, and that only the item IDs change in Config;
- runs a pacing simulation (`tests/pacing.luau`): bots play 30 rebirths,
  spending their Goo well, never, in turns, on comfort first or on the
  marked row only, and with 2x Cash. The build fails if the first rebirth
  takes under 15 or over 25 minutes (also for a player who claims every free
  reward, which must never slow it down), if a later one takes under 10 or
  over 25 minutes for the one who spends well, if the one who never opens the
  Lab gets slower than 45 minutes (or slower than the game was before the
  Lab), if any of the others passes 35 minutes, if buying machines fills
  under 40% of a rebirth, if 2x Cash stops being worth it, if a rebirth's new
  machines aren't worth buying, or if a shop purchase stops being worth its
  Robux (a bigger cash pack must save more minutes for each Robux, and the
  Starter Pack must be the best deal of all);
- verifies the place file (every script compiles, every module and remote
  exists, every machine model is complete and its attachment points are where
  the scripts expect them, no slime is hidden inside glass, no sign's text is
  covered, no two flat faces of different colours meet flush and flicker,
  nothing hides a generator's floating "+$" as it rises, nothing hides the
  Neon Sign's lettering from the spawn or the cash pad (looked at along lines
  about a stud apart), and particles meant
  to rise start upwards.
  The look checks run on the map and on every plot as players see it: not
  owned, new, fully built, and plot 1 after each purchase. Buy buttons, which
  the server makes while the game runs, are not covered);
- runs 61 **simulated playtests**. The real game scripts run on a stand-in for
  the Roblox engine, with servers, players, button clicks, network delay,
  failing or unavailable DataStores (outages, a save lost while loading,
  server shutdowns with saves still being written, players hopping to another
  server before the old one saved, damaged, hostile and randomly scrambled
  saves), Factory Orders, the Slime Lab, scheduled events and their shop,
  referrals and friends playing together, purchases (also while Roblox's game-pass
  check is down, for seconds or for many minutes, with a pass bought while it
  is down, with Roblox slow to show a purchase or reporting it twice, with a
  faked purchase report from a cheating player, with two purchase windows
  opened at once, and with a mistyped pass ID), badges (including a mistyped
  or disabled one), video ads (watched, closed early, unavailable, failing to
  play, the player leaving mid-video or rejoining), a full server with a 9th
  player waiting for a plot, a launch-day rush (a full server of new players
  redeeming codes and buying all at once), players standing still on their
  collect pad or a buy button, a broken codes file, a pass bought outside the
  game, failed saves, Studio test runs kept off the live leaderboards, and
  phone and tablet screens (a screen whose real size arrives late, as in
  Studio on a tablet; phones from an
  iPhone SE up to a large iPhone, also with a 2x boost running; tablets with
  and without a keyboard; a computer's game window resized while messages are
  on screen). Every playtest also checks the analytics the game reports
  against Roblox's rules and limits, and 12 of them check that every
  dollar a player gets or spends is reported: also cash paid as a player
  leaves (whatever order Roblox runs its leave handlers in, and with its
  deferred events), offline earnings, everyone at a busy server's shutdown,
  and right after the launch-day rush, as the server shuts down or six of its
  eight players leave together.

I also drew the real interface (dumped from a simulated session) at PC and
phone screen sizes and fixed what didn't fit: overflowing text and windows
that were too small on phones.

A Claude session on your PC also played the game in real Roblox Studio, on
simulated phones, tablets and laptops. It found problems the stand-in can't
show (tablets getting the phone layout, Roblox's jump button over the shop,
clicks going through windows, two blank symbols, tanks that looked empty, a
hidden sign, standing on the pad not collecting); they are fixed and tested
here, and the next Studio run will confirm the fixes. It also fixed two
itself and tested them there on five screens: prices hidden behind the
player's own name tag and the top HUD, and a camera that could start out
facing away from the factory.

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
lune run tests/pacing.luau         # minutes for each rebirth, for each kind of player
lune run tools/create_store_items.luau <universeId> [--dry-run]   # create the passes and products on Roblox, write their IDs into Config (key in ROBLOX_API_KEY)
lune run tests/store_items.luau    # that tool's tests, against a fake Roblox API on this machine
tools/render/make_store_art.sh     # re-render store/ and store/badges (needs Blender 4.2+ and Pillow)
python3 tools/render/shop_icons.py --fonts .cache/fonts   # only the pass and product icons (Pillow, no Blender)

# Interface layout previews without Studio (also screens_narrow, ui_small,
# screens_ads_pc, screens_ads_phone, screens_lab_pc and screens_lab_phone). The
# preview names anything that sticks out of its window and, with --min-tap 44,
# every button too small for a finger.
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
server runs. A player who comes back to the same server during the outage
carries on from it, and a Robux purchase in such a session is only confirmed
to Roblox once it has really been saved. What can still be lost: play during
an outage if the server itself dies before the outage ends, and, in a rare
case, play on a server the player rejoined during the outage and then left
for another server before any save got through.
