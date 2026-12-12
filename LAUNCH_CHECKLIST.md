# Launch checklist

An honest plan for getting Slime Factory Tycoon in front of players and earning
from it. Nothing here costs money unless it says so.

## 1. Before publishing (about 30 minutes)

- [ ] Open `SlimeFactoryTycoon.rbxl` in Roblox Studio and play solo for 10
      minutes. Buy machines, collect cash, open every menu, redeem `SLIME`.
- [ ] **Test → Clients and Servers** with 2–3 players: each gets their own
      factory and sees the others' slime.
- [ ] **Test → Device** emulator: try a phone and a tablet. Buttons should be
      reachable and windows should fit the screen.
- [ ] Watch the **Output** window: there should be no red errors.

## 2. Publish (15 minutes)

- [ ] **File → Publish to Roblox As…** → new game named *Slime Factory Tycoon*.
- [ ] Genre: **Tycoon**. Devices: computer, phone, tablet. (Leave console off
      until you've tested with a controller.)
- [ ] **Max players: 8** (one factory each). Don't skip this: the place file's
      own setting isn't carried over when you publish, so set it in Game
      Settings → Places (or the place's "server size" on the Creator Dashboard).
- [ ] Fill in the **maturity questionnaire**. The game has no violence, chat
      beyond Roblox's own, or real-money gambling.
- [ ] Turn on **Studio Access to API Services** (Game Settings → Security) so
      saving also works when you test in Studio.
- [ ] Upload `store/icon.png` as the icon and `store/thumbnail_1` to
      `thumbnail_4` as thumbnails, in that order. Each shows a different
      thing: the full factory, upgraders, the rebirth rocket, playing with
      friends.
- [ ] The thumbnails page (Creator Dashboard → your game →
      **Configurations → Places** → your place → **Thumbnails**) has two tabs. Upload to
      **Experience Detail Page**, then open the **Home Page** tab → **Edit
      active thumbnails**, tick **Active** for all four, save and press
      **Start**. Roblox then tries each one on the Home page and shows
      players the ones that work best. It needs 2 to 5 active thumbnails.
- [ ] Keep `store/thumbnail_5_weekend.png` for later: use it as the picture
      of a Roblox **Event** when you run a 2x cash weekend. Don't upload it
      as a game thumbnail while no event is running: thumbnails must show
      what players really get.
- [ ] Optional: background music. In Studio's **Toolbox → Audio**, pick a
      track made available by Roblox (free to use in any game), copy its ID
      and paste it into Config → `Music` as `"rbxassetid://<ID>"`.
      A Music on/off switch then appears in Settings.
- [ ] Description. The first sentence should say plainly what the game is,
      because that is what search and new players read. Use the words people
      search for once each, and don't repeat them in a list. For example:

  > Slime Factory Tycoon is a factory tycoon where you build droppers,
  > conveyors and upgraders that turn glowing slime into cash.
  >
  > 🏭 Build your factory: 3 conveyor lines and over 30 machines and decorations
  > ⚡ Upgrade your slime: upgraders multiply its value up to x3
  > ♻️ Rebirth for a permanent cash boost and unlock the Slime Rocket
  > 👫 Play with friends: +10% cash for each friend in your server
  > 🎁 Daily rewards, free gifts and cash earned while you are away
  > 🎟️ Codes: SLIME, RELEASE, GOOEY

- [ ] Keep the name exactly *Slime Factory Tycoon*. Update news ("NEW:
      fourth conveyor!") goes at the top of the description and in an
      update announcement, not in the name.

## 2b. Translate the game automatically (10 minutes, free)

Most Roblox players don't play in English. Roblox can translate the game's
text for them by itself. The game is ready for it: it leaves player names,
cash amounts and times as they are (so they don't use up the translation
allowance) and lets Roblox translate everything else.

- [ ] Creator Dashboard → your game → **Audience → Localization** →
      **Settings**: turn on *Capture text from experience UI while users
      play* and *Use Translated Content*.
- [ ] **Languages** tab: enable automatic translation for each language you
      want, both *Experience Strings & Products* (the game's text) and
      *Experience Information* (its name and description, so people find it
      in their language). Spanish and Portuguese first: many Roblox players
      speak them. Roblox translates automatically into Arabic, Chinese
      (Simplified and Traditional), French, German, Hindi, Indonesian,
      Italian, Japanese, Korean, Polish, Portuguese, Russian, Spanish, Thai,
      Turkish and Vietnamese.
- [ ] Text is collected as people play: it can take a few days before new
      text is translated. Roblox gives each game a translation allowance (a
      first one, then one every month, counted in characters per language);
      the localization page shows how much is used. See Creator Hub docs →
      *Automatic translations*.
- [ ] After a week, play once with your Roblox language set to German
      (Roblox Settings → Language). Translations can be longer than the
      English: check that the menus' text still fits.

## 3. Turn on earning (20 minutes)

- [ ] Create the 5 **game passes** and 5 **developer products** listed in
      README.md (suggested prices are there) and put their IDs into Config.
      The **Starter Pack** is a developer product like the others (99 R$):
      the game itself sells it once per player.
      There are two ways:
  - **Fast path, one command** (needs Lune and the project folder):
    0. Get Lune once: download
       [lune-0.11.2-windows-x86_64.zip](https://github.com/lune-org/lune/releases/download/v0.11.2/lune-0.11.2-windows-x86_64.zip)
       and put `lune.exe` from it in the project folder (in PowerShell,
       run it as `.\lune.exe run ...`).
    1. Make an API key at <https://create.roblox.com/dashboard/credentials>
       with `game-pass:read`, `game-pass:write`, `developer-product:read`
       and `developer-product:write`, limited to this experience.
    2. Copy the universe ID (Creator Dashboard → ⋯ on the game's tile →
       Copy Universe ID).
    3. In a terminal, in the project folder, set the key
       (PowerShell: `$env:ROBLOX_API_KEY = "paste-the-key-here"`,
       bash: `export ROBLOX_API_KEY="paste-the-key-here"`), then run
       `lune run tools/create_store_items.luau YOUR_UNIVERSE_ID`. Add
       `--dry-run` first to see what it would do.
    4. Paste the `Id = …,` lines the tool prints into Studio's
       **ReplicatedStorage → Shared → Config** (or, if you have Rojo,
       rebuild the place with `tools/build.sh`). Publish again.

    5. **Keep the IDs:** commit and push the changed
       `src/shared/Config.luau`, or give the printed `Id = …,` lines to
       whoever keeps the project on GitHub. Until then the IDs exist only on
       your computer, and every build from GitHub still has `Id = 0`.

    6. Check that the Creator Dashboard now shows exactly 5 passes and 5
       products, each name once. (The tool warns at the end if a name
       exists twice: take the copy that isn't in Config off sale.)

    Running it twice is safe: items that already exist are reused. You can
    delete the API key afterwards.
  - **By hand:** create each item on the Creator Dashboard, paste each ID
    into Config, then publish again.
- [ ] **Once the items exist, never publish a build whose Config still says
      `Id = 0` for them.** The shop would show "Soon" again and players would
      lose the perks of passes they paid for until the IDs are back.
      `tools/build.sh` ends with a warning that names the items without an
      ID. (Lost them? Run the tool again: it finds the items by name and
      writes the same IDs back.)
- [ ] Leave **Free Trials** off for these passes for now (it is a switch on
      each pass, off by default for new passes). When a trial starts, Roblox
      tells the game the pass was bought and that the player owns it, so the
      game would thank the player and announce a purchase that hasn't
      happened yet.
- [ ] VIP gives +30% cash and a gold VIP name tag above the player. The game
      also shows a gold [VIP] tag in chat for now, but the pass text doesn't
      promise it, and yours shouldn't either: Roblox's chat update (every
      game is moved over in February 2027, and it is the only chat from May
      2027) stops games from changing chat messages. The place file opts
      out for now (`TextChatService.PlatformIntegratedChat = Disabled`, set
      by the build), so the tag works until then. Roblox plans chat "role
      badges" as the replacement; add VIP there once they exist.
- [ ] Leave **regional pricing** as Roblox sets it. The shop shows the price
      Roblox gives each player, so it always matches Roblox's purchase window.
- [ ] Play once in Studio and look at the **Output** window. A message like
      *"Game pass VIP (id …) does not exist"* or *"… could not be checked while
      the others could"* means that ID in Config is wrong: copy it again from
      the Creator Dashboard (a game pass ID, not an asset or product ID).
- [ ] Buy each item once in a live server (on a test account if you like) and
      check it works. Roblox lets you test purchases in Studio without being
      charged.
- [ ] Optional: create the 5 **badges** (Creator Dashboard → your game →
      Badges). Each game can create 5 badges a day for free. Use the names
      and descriptions in Config → `Badges` and the 512×512 pictures in
      `store/badges`, paste each badge ID into Config, then publish again.
      Players get each badge automatically when they reach its milestone. If
      Output shows *"Could not award badge …"*, check that ID and that the
      badge is enabled.
- [ ] Optional: enable **paid private servers** (around 50–100 R$/month). Tycoon
      fans like playing alone with friends. Keep them paid, and pick the
      price once: changing it later cancels every player's subscription.
- [ ] Optional: create a **Roblox group** and put its ID in `Config.GroupId`.
      Members get +10% cash, which grows the group you can announce updates to.

Roblox also pays **Creator Rewards** (they replaced Premium Payouts on 24
July 2025; see Creator Hub docs → *Creator Rewards*), so keeping players
around earns money even without purchases in your game:

- **Daily Engagement Reward**: 5 Robux a day for each *Active Spender* (a
  player who has spent about $10 or more on Roblox in the last 60 days),
  when your game is one of the first three they play that day and they
  play it for 10 minutes or more in total. This is why the game's biggest
  free gift opens at 10 minutes.
- **Audience Expansion Reward**: 35% of what a new or returning Roblox user
  spends on Roblox (their first $100, for 60 days) when they arrive
  through your **Share Link** (a direct link or a search for your game also
  counts). You need an ID-verified account, and the game needs 100 or more
  daily players on average over those 60 days.
- Roblox holds both rewards for 60 days before they reach your balance.

## 3b. Turn on video ads (once you have about 2,000 visitors a month)

Players can choose to watch a short video ad for a free Bucket of Cash, and
Roblox pays you for every ad watched to the end. The button is already in the
game. It stays hidden until Roblox has an ad to show, and it never shows to
players Roblox doesn't show ads to (for example under-13s).

- [ ] Roblox serves these ads only to qualifying games and creators. The game
      must be public, average about **2,000 unique visitors a month**, and
      have its maturity questionnaire approved. Your account must be 13+,
      ID-verified, with 2-step verification on. Roblox's rules change; see
      Creator Hub docs → *Rewarded video ads*.
- [ ] Make sure the **Bucket of Cash** product's ID is in Config (step 3).
      Roblox gives a product the game also sells as the ad's reward.
- [ ] Creator Dashboard → your game → **Monetization → Ads → Settings** →
      *Rewarded Video* → turn on **Serving enabled**.
- [ ] On the same page, **Select the reward**: pick the **Bucket of Cash**.
      It must be the product Config → `Ads.Reward` names.
- [ ] Turn **Exclude your most likely purchasers from Rewarded Video Ads**
      on, so players who tend to buy see the shop, not ads.
- [ ] Optional: **Monetization → Ads → Placements** → *Create placement*, then
      paste its Placement ID into Config → `Ads.PlacementId` to see the
      button's results on their own.
- [ ] Optional: tune it in Config → `Ads`. You can pick another product as the
      reward (select the same one in the Creator Dashboard), or change the
      wait between videos (30 minutes to start). Keep the wait long: Roblox's
      rules say an ad's reward must not inflate the game's currency or
      unbalance its economy, and a fifth of a rebirth's price every few
      minutes would be a free 2x Cash pass.

## 4. Get the first players (week 1)

Roblox mostly recommends games that keep players playing and coming back, so
the first goal is good numbers from a small, steady stream of players.

- [ ] Make a **Share Link** for the game: Creator Dashboard → **Creations**
      → **Share Links** tab → **Experience Links** → *Create link*, enter a
      campaign name, pick the game, then *Generate link* (Creator Hub docs →
      *Share links*). Use it everywhere you point people at the game. New
      and returning Roblox users who arrive through it earn you the Audience
      Expansion Reward (step 3). Its results are under Creator Dashboard →
      Analytics → **Share Links**.
- [ ] Share the game with friends and ask them to play **together** (the friend
      bonus rewards this, and the in-game **Invite** button makes it one tap).
- [ ] Optional, free: turn on Roblox's **Referral Rewards banner**. The game
      already pays referral rewards; the banner tells players about them at
      the top of the invite window. Creator Dashboard → your game →
      **Engagement → Referral Rewards** → *Add Reward Details* (the game
      must have been live for a day). Roblox requires the banner to describe
      exactly what the game does, so use this, and change it if you change
      `Config.Referral`:
  - Reward name: **10 minutes of 2x cash**
  - Description: *Invite a new player. When they buy a machine with cash
    for the first time (the free first dropper does not count), you both
    get 10 minutes of 2x cash. You get yours at once if you are in the
    same server, or the next time you join.*
  - Reward limit: **5** (an inviter is rewarded for up to 5 friends).
  - Pick start and end dates, then **Save** and **Publish**.

  What the game does, so you can answer players: only a player's *first
  ever* visit counts, from any invite or share link. Nobody is paid for a
  join alone: the new player has to buy a machine with cash first (the
  first Slime Dropper is free, so it is the one after it). Each new player
  counts once, and inviting yourself gives nothing.
- [ ] Optional, free: your own **invite notification text**. Creator
      Dashboard → your game → **Engagement → Notifications** → *Create a
      Notification String*. The text must include `{experienceName}` and can
      include `{displayName}` (the sender), for example
      *{displayName} wants you in their slime factory in {experienceName}!*
      Then ⋯ → *Copy Asset ID* and paste it into Config → `InviteMessageId`
      **between the quotes** (the ID has letters and dashes, so it only
      works in quotes), like
      `Config.InviteMessageId = "ef0e0790-e2e8-4441-9a32-93f3a5783bf1"`.
      Play once in Studio to check the game still starts, then publish
      again. Left empty (`""`), friends get Roblox's standard invite text.
- [ ] Post short clips (10–20 seconds) on TikTok / YouTube Shorts: a factory
      going from empty to full, a rebirth celebration, a "how fast can I
      rebirth" challenge. Put your Share Link in every video's description
      or profile, and a code in the caption (e.g. `GOOEY`).
- [ ] Post new codes regularly (ServerScriptService → Server → Codes). They give people a reason to
      return and to follow your group or socials.
- [ ] **Paid, optional:** Roblox **Ads Manager** sponsored ads and search ads.
      Start small (e.g. a few dollars' worth of credit for a few days), then
      look at the cost per play before spending more.

## 5. Watch the numbers (Creator Dashboard → Analytics)

| Number | What it tells you | A good first target |
| --- | --- | --- |
| Day-1 retention | Did new players come back the next day? | 10%+ |
| Average session length | Is the early game fun? | 12+ minutes (the Daily Engagement Reward needs 10) |
| Thumbnail click-through | Do people click the game when they see it? | Try other thumbnails if it's low |
| Paying users / revenue per user | Are the shop prices right? | Compare after a price change |

The game also reports its own numbers to these pages. They appear once the
game is published and people play; the charts can take a day to fill in.

- **Funnel** (the onboarding funnel): how many new players reach each first
  step: joined, built a dropper, collected cash, bought an item, bought an
  upgrader, opened conveyor 2, could afford a rebirth, rebirthed (on any
  visit: a player who comes back carries on from the step they reached).
  The steps after "collected cash" wait for it: a new player who buys
  machines with their first daily reward is only counted for those once they
  have also collected cash. Later steps can still arrive out of order (a
  player who buys a big cash pack can afford a rebirth before opening
  conveyor 2), and Roblox counts every earlier step as done when a later one
  arrives. Where the numbers drop most is the step to make easier.
- **Economy**: where the cash comes from (factory income, daily rewards, free
  gifts, codes, cash packs and the Starter Pack, video ads, Factory Orders as
  `Order` and `DailyOrder`, and the Slime Lab's Head Start as `HeadStart`)
  and where it goes (each machine, rebirths).
- **Explore** (custom events): rebirths (`Rebirth`: the minutes of play that
  rebirth took, counted from the rebirth before it, or from the first visit
  for Rebirth 1), Factory Orders claimed (`OrderClaimed`), Slime Lab upgrades
  bought (`LabUpgrade`, with the level reached),
  daily reward streak days, free gifts opened, codes redeemed and referral
  rewards paid (to the invited player and to the inviter).

If people leave in the first few minutes, make early machines cheaper
(`Shared → Catalog`). If they stop before the first rebirth, lower
`Config.Economy.RebirthBasePrice`. If later rebirths take much longer than
20 minutes (the `Rebirth` event shows the minutes each one took), lower
`Config.Economy.RebirthPriceStep` a little (it makes rebirths and machines
cost more from the 5th rebirth on) or make Richer Slime cheaper in
`Config.Lab`, and check with `lune run tests/pacing.luau`. Change one thing
at a time.

## 6. Keep it growing (an update every 1–2 weeks)

Small regular updates do better than rare big ones. Ideas that fit the game:

- A fourth conveyor line unlocked at rebirth 4 or 5.
- Slime pets that follow you and add a small cash bonus (a natural new shop item).
- A limited-time slime colour.
- A "Super Rebirth" for players with many rebirths.
- More codes at player milestones (100 favorites, 1,000 visits…).

**After every publish, restart the old servers**: Creator Dashboard → your
game → *Restart Servers for Updates*. Servers that are already running keep
the old version until they empty out, which matters most in two cases:

- **New codes** only work in servers started after the publish: a player in
  an old server is told the code is not valid.
- **An update that raises `DATA_VERSION`** (new saved fields or items, see
  the README): an old server won't open a save the new version has written,
  so nothing is lost, but it sends that player away with *"The game was just
  updated and this server is still the old version… Please rejoin"*, and
  Roblox may put them in the same old server again. Restarting the servers
  right after publishing ends that.

Change `Config.Version` with each update. Keep the game's name the same
every time (players search for it, and Roblox asks for a consistent name):
put the update news in the first lines of the description and post it as an
update announcement or a Roblox Event from the Creator Dashboard instead.

Thumbnails are part of each update too:

- A few days after publishing, open the thumbnails page's **Home Page** tab
  and read the **Thumbnail Performance** table: the *qualified play-through
  rate* is the share of people who saw a thumbnail and then really played.
  Keep several active (don't keep only the winner) and leave them alone
  until your next update.
- With each bigger update, add one or two new thumbnails that show what is
  new (a new line, pets, an event) and swap out the weakest old one.
  `tools/render/make_store_art.sh` re-renders all of them from the game's
  own models. New shots go in `tools/render/render_scene.py` (`SHOTS`) and
  their captions in `tools/render/overlay.py`.
- Captions must describe what the picture shows and what the game really
  has, and stay clear of the bottom edge, where Roblox draws the player
  count over the picture.

### Run a weekend event (10 minutes, free)

A 2x cash weekend is built in. It needs no new code and no server restart at
the start or the end: every server goes by the clock.

- [ ] Work out the start and end as **unix times**. In Studio: *View →
      Command Bar*, then type this with your own date (year, month, day,
      hour, minute, second, by your computer's clock) and press Enter. The
      number appears in the Output window:

      `print(DateTime.fromLocalTime(2027, 1, 8, 18, 0, 0).UnixTimestamp)`

- [ ] In Config, add the event to `Config.Events`:

      ```lua
      Config.Events = {
          { Name = "Slime Weekend", StartsAt = 1799431200, EndsAt = 1799690400, CashMultiplier = 2 },
      } :: { EventInfo }
      ```

      `EndsAt` must be after `StartsAt`. An entry with a mistake is skipped
      and named in the Output window (*"Config.Events entry 1 … is skipped"*).
- [ ] **Publish at least a day before the start.** Servers only know the
      events of the version they started with, and servers that are already
      running keep the old version until they empty out. Publishing early
      also shows everyone the teaser. To be sure every server has it, use
      *Restart Servers for Updates* on the Creator Dashboard after publishing.
- [ ] What players see: from 24 hours before, a banner under the cash
      counter counts down to the start, and joining players get a "coming
      soon" message. During the event everyone's factory earns 2x (on top
      of passes and boosts), the banner counts down to the end, and the
      whole server is told when it starts and ends. Rewards sized by income
      (cash packs, daily rewards, gifts, codes, offline earnings) stay their
      usual size, so nothing is worth less after the weekend.
- [ ] Announce it with a free **Roblox Event**: Creator Dashboard → your
      game → **Engagement → Events & Updates** → *Create Event or Update*.
      Pick a category, give it a title (*Slime Weekend: 2x cash!*), a
      subtitle and a description, set the **same start and end times** as in
      Config, choose your place, set it to **Public** and click *Create*.
      The event shows on your game's page, and players who click *Notify
      Me* get a Roblox notification when it starts. You can have up to 10
      ongoing or upcoming events.
- [ ] After the weekend you can leave the old entry in the list (it does
      nothing once it is over) or remove it with your next update.

## Honest expectations

There's no guaranteed hit on Roblox: thousands of games launch every week. What
you control is a game that's fun from the first minute, works on phones, gives
reasons to come back, and has a store page people want to click. The game is
built for that. The rest is testing, posting clips and steady updates.
