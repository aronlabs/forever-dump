# ForeverDump

A lightweight, zero-required-dependency World of Warcraft: Forever (`Interface: 16001`) addon that exports comprehensive, structured character state into WoW `SavedVariables` for **AI assistants, MCP servers, local scripts, and external companion tools**.

> **Upstream credit:** **Brian Sunter ([@briansunter](https://github.com/briansunter))** authored **[WoWState](https://github.com/briansunter/wow-state)** (MIT), whose extended combat-stat schema, pet and PvP collector designs, and degraded-snapshot keep-last-good merge pattern are implemented in `ForeverDump`.

## Why ForeverDump?

AI models and external tools can give dramatically better leveling, gearing, profession, quest, and gold advice when they can read your actual character state — without screen scraping, memory reading, or private APIs.

ForeverDump runs completely inside Blizzard's standard addon sandbox and writes clean, predictable Lua tables to disk on `/reload` or logout:

- **Per-character snapshot:** `<WoW Install>/_forever_/WTF/Account/<ACCOUNT>/<REALM>/<CHARACTER>/SavedVariables/ForeverDump.lua` (`ForeverDumpCharDB`)
- **Per-account summary:** `<WoW Install>/_forever_/WTF/Account/<ACCOUNT>/SavedVariables/ForeverDump.lua` (`ForeverDumpDB`)

Point any Lua SavedVariables parser, MCP server, or AI coding/chat assistant at those two files and it immediately has your live character sheet, gear, bags, bank, mail, quests, spells, talents, professions, recipes, trainer costs, reputation, lockouts, and recent event log.

## Zero Required Dependencies

ForeverDump works out of the box with **no other addons installed**.

- Every collector uses standard WoW: Forever client APIs and runs in an isolated `pcall` with secret-value guards (`issecretvalue`), so missing or restricted APIs simply omit that field without throwing errors.
- **Optional addon support:** `ForeverDump` declares `OptionalDeps: ForeverLevelingBiS`. If you have `ForeverLevelingBiS` installed, the `gear_bis` collector snapshots its spec weights, equipped item scores, and bag upgrades. **If you do not have it installed, `gear_bis` silently returns `nil` and is simply omitted — everything else works normally.**

## Installation

### Option 1: WoWForge (or another GitHub-capable addon manager)
Paste `https://github.com/aronlabs/forever-dump` into your addon manager and install for **WoW: Forever**.

### Option 2: Manual Install
1. Download or clone this repository.
2. Copy the `ForeverDump` folder into your WoW: Forever AddOns directory:
   `<WoW Install>/_forever_/Interface/AddOns/ForeverDump`
3. Restart WoW (if it was running when adding a new addon folder) or `/reload`.

## Performance & Safety

- **Time-sliced collection:** Runs one collector per frame during snapshots so there is never a frame hitch, and throttles idle timer checks when nothing is queued.
- **Combat-safe:** Automatic and UI-mutating collectors defer while in combat (`UnitAffectingCombat` / `InCombatLockdown`) and flush cleanly on `PLAYER_REGEN_ENABLED`.
- **Degraded-snapshot protection:** Tracks a `liveSignals` (0–6) health score and keeps last-good core sections (`equipment`, `bags`, `spells`, `skills`, `talents`, `reputation`, `quests`) plus honest `dataAt` timestamps so early-login or logout teardown reads never overwrite populated data with empty/zeroed values.
- **Bounded file size:** Event ring buffer capped at 3,000 entries and per-character SavedVariables kept under ~1.5 MB.
- **Zero accidental global leaks:** Verified clean via `luac5.1` bytecode `SETGLOBAL` checks.

## Slash Commands & UI

Use `/fd` or `/foreverdump`, or open **`Esc → Options → AddOns → ForeverDump`**:

| Command | Effect |
|---|---|
| `/fd` or `/fd status` | One-line status summary (last snapshot, reason, event count, auto/interval state) |
| `/fd options` | Open the native Blizzard AddOns Settings panel |
| `/fd ui` | Toggle the compact draggable floating status HUD (`/fd panel`, `/fd hud`) |
| `/fd snap` | Take a time-sliced snapshot now |
| `/fd reload` | Take an immediate full snapshot and run `ReloadUI()` to flush SavedVariables to disk |
| `/fd auto [on\|off]` | Toggle automatic snapshots (manual `/fd snap` always works) |
| `/fd interval <1-60\|off>` | Set periodic out-of-combat snapshot interval in minutes, or disable it |
| `/fd errors` | Print recorded collector errors |
| `/fd clearerrors` | Clear recorded collector errors |
| `/fd probe` | Print client API-probe summary |
| `/fd events [n]` | Print last `n` ring-buffer events (default 10) |
| `/fd resetpos` | Reset floating HUD position to top-left |
| `/fd help` | Print command summary |

## Snapshot Triggers

Automatic snapshots (all toggleable in Settings) run on:
- `PLAYER_LOGIN` (immediate + 5s follow-up once character data finishes populating)
- `PLAYER_LEVEL_UP`
- Window open/close: Bank, Mailbox (`MAIL_SHOW` / `MAIL_INBOX_UPDATE`), Professions / Trade Skills, Auction House, Flight Master (`TAXIMAP_OPENED`), and Class/Profession Trainers (`TRAINER_SHOW` / `TRAINER_UPDATE`)
- Quest turn-in / log updates (debounced 1.5s)
- Periodic out-of-combat interval (default: every 5 minutes)
- `PLAYER_LOGOUT` (cheap merge-only update of still-valid fields like level, money, XP, and zone)

## Exported Data Schema

### `ForeverDumpCharDB` (Per-Character SavedVariables)
- `schema`, `meta` (`addon`, `version`, `takenAt`, `dataAt`, `reason`, `partial`, `degraded`, `liveSignals`, `keptFromPrevious`, `timingsMs`, `errors`, `build`)
- `identity` — name, realm, GUID, class, race, faction, level, XP, rested XP, money, zone/subzone, map coordinates, hearthstone bind, `/played` cache, guild summary, instance difficulty
- `stats` — health, primary/secondary powers (Mana, Rage, Focus, Energy, Combo Points, Soul Shards, etc.), primary stats, armor breakdown, resistances, defense/avoidance, melee/ranged damage & speeds, crit by school, spell power/healing, haste, combat ratings, movement speed, item level
- `pet` — active pet vitals, level, family, XP, happiness/loyalty, attack power, armor (or `{ active = false }`)
- `pvp` — lifetime/session/yesterday HKs & DKs, rank, progress, honor, rated brackets
- `equipment` — equipped items (slots 1–19) with `itemId`, name, quality, `ilvl`, `reqLevel`, enchants, gems, durability, bound state
- `gear_bis` *(optional — populated only when `ForeverLevelingBiS` is installed)* — active spec, stat weights, equipped item scores, empty slots, immediate and save-for-later bag upgrades
- `bags` & `keyring` — bag slots, free space, items (`itemId`, name, count, quality, `ilvl`, `sellPrice`, hyperlink)
- `bank` — character bank tabs and deposited gold (captured while bank is open; preserved between visits)
- `mail` — inbox messages, sender, subject, gold, COD, days left, and attachments (captured while mailbox is open; preserved between visits)
- `quests` — visible quest log (`questId`, title, level, zone, objectives, rewards, completion state), `partial` flag if headers are collapsed, and full `completed` quest ID list
- `spells` — spellbook entries (`id`, name, tab, rank, passive, icon)
- `talents` — talent trees, spent/unspent points, selected spell IDs, spec name, legacy points
- `skills` — skills & professions with ranks, max ranks, modifiers, and categories
- `recipes` — learned recipes per profession with difficulty, crafted item ID, required reagents, and cooldowns (merged per profession across visits)
- `reputation` — factions, standings, thresholds, at-war flags
- `currency` — currency list, backpack currencies, and probed token balances
- `actionbars`, `macros`, `bindings` — populated action slots (1–180), account/character macros, and bound keybindings
- `social` — friends, ignore list, Battle.net friend count, guild roster summary, current party/raid roster
- `lockouts` — saved instances and world boss lockouts
- `auras` — active player buffs and debuffs
- `travel` — current map, hearthstone, and captured flight master taxi nodes
- `collections` — mounts, pets, toys, titles, and achievements
- `settings` — installed addons, selected CVars, UI scale, resolution, locale
- `combat` — monotonic kill counts, deaths, XP, and money aggregates derived from `CHAT_MSG_*` events (never registers restricted combat log events)
- `events` — bounded ring buffer (up to 3,000 events) with monotonic sequence numbers

### `ForeverDumpDB` (Account-Wide SavedVariables)
- `options` — persistent Settings panel preferences and HUD position
- `characters` — last-seen index (`Name-Realm` → `{ lastSeen, class, level }`)
- `trainerCosts` — live spell/skill training costs captured when visiting trainers (up to 40 NPCs, merged to keep largest capture)
- `apiProbe`, `apiPaths`, `collectorErrors`, `rejectedEvents` — client build capabilities and diagnostic health

## Testing

```bash
luac5.1 -p ForeverDump/*.lua ForeverDump/Collectors/*.lua
lua5.1 tests/test_addon.lua
```

## Credits

- **Brian Sunter ([@briansunter](https://github.com/briansunter))** — author of **[WoWState](https://github.com/briansunter/wow-state)** (MIT), whose combat-stat, pet, PvP, and degraded-snapshot keep-last-good merge designs are used in `ForeverDump`.

## License

MIT — see [LICENSE](LICENSE).
