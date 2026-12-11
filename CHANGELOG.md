# Changelog

## v1.0.0 — 2026-12-11

Initial public release of **ForeverDump** for World of Warcraft: Forever (`Interface: 16001`).

### Highlights
- **28 time-sliced collectors** exporting structured character state to `ForeverDumpCharDB` and `ForeverDumpDB` for AI assistants, MCP servers, and external companion tools (identity, extended stats, pet, PvP, equipment, bags, keyring, bank, mail, quests, spells, talents, skills, recipes, reputation, currency, action bars, macros, bindings, social, lockouts, auras, travel, collections, settings, combat aggregates, trainer costs, and optional `gear_bis`).
- **Zero required dependencies:** Works out of the box with no other addons installed. Optional `ForeverLevelingBiS` integration (`gear_bis`) silently returns `nil` when not installed.
- **Interface 16001 native:** Handles modern `|cnIQ...:` named color item links, `issecretvalue` secret-value guards, `C_TradeSkillUI` `professionName`, `C_FriendList.GetNumIgnores`/`GetIgnoreName`, `C_Container.GetContainerItemInfo`, and `Enum.AddOnEnableState` reverse lookups.
- **Combat-safe & hitch-free:** One collector per frame while active, 0.25s throttled idle timer, combat-deferred snapshots with `PLAYER_REGEN_ENABLED` flush, degraded-snapshot keep-last-good protection with honest `dataAt` timestamps, and a 3,000-entry bounded event ring buffer.
- **Native Blizzard Settings panel** (`Esc → Options → AddOns → ForeverDump`), draggable floating status HUD (`/fd ui`), and full `/fd` / `/foreverdump` slash commands.
