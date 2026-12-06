# Save and load research

Facts about how JA3 saves and loads mod state, and an audit of what this mod stores. Researched on 2026-11-11.

Paths:
- Vanilla paths are relative to `_reference/game/Lua/Lua/`.
- `CommonLua/` is `_reference/game/Lua/CommonLua/`.
- `ModTools/` is the `ModTools` folder of the game install.
- `logs/` is `AppData/Roaming/Jagged Alliance 3/logs/` in the Proton prefix of the game.
- Mod paths are relative to the repository root.

## Summary
- JA3 does not use the engine persist save of the Sol Engine. It writes Lua code text: `Game`, all GameVars, and the map objects of each sector. `_Savegame.lua:151-173`, `GameSession.lua:462-487`.
- The official ModTools docs describe the engine persist save. Most of that text is not true for JA3. See [Official docs and JA3](#official-docs-and-ja3).
- A GameVar is in the save. A MapVar is not. `g_Overwatch` is a MapVar, so the game does not save it.
- The game builds `g_Overwatch[unit]` again after a load, from the Overwatch command arguments of the unit. Mod fields on that entry are lost.
- `OnMsg.LoadGame`, `PreLoadGame` and `PostLoadGame` do not fire in a JA3 load.
- A load into a combat fires `CombatStart` with the saved combat as its first argument. This mod keeps `gv_IIS` on that `CombatStart`, so the IIS counters and seen marks survive a load (#41).
- A load during an interrupt ends the interrupt on `DoneMap` with the reason `load` (#42).

## Saved globals mechanism

### GameVar
- Declaration: `GameVar(name, value, meta)` at file scope. `CommonLua/Gameplay.lua:136-151`.
  - It adds the name to `GameVars` and stores the default in `GameVarValues`.
  - It sets `PersistableGlobals[name] = true`.
  - It sets the global to `false` on the first Lua load, or when the global does not exist. A Lua reload keeps the current value.
  - A table default becomes a function that returns a copy. A function default runs at each init.
- `PersistableGlobals[name] = true` lets code create the global after the Lua load. The global table refuses other new globals. `CommonLua/Core/autorun.lua:20-30`.
- The mod environment has the same rule. `CommonLua/Classes/Mod.lua:1340-1345`.
- Init: `InitGameVars` sets each GameVar to its default. `CommonLua/Gameplay.lua:153-161`.
  - `NewGame` calls it. `CommonLua/Gameplay.lua:12-23`.
  - JA3 `ZuluNewGame` calls it. `GameSession.lua:693-725`.
- Reset: `DoneGameVars` sets each GameVar to `false`. `CommonLua/Gameplay.lua:163-167`.
- Save: `GatherSessionData` writes `{ game = Game, gvars = GetPersistableGameVarValues() }` as Lua code with `TupleToLuaCodePStr`. `GameSession.lua:462-487`, `CommonLua/Gameplay.lua:190-198`.
  - Only GameVars with `PersistableGlobals[name]` true go in the save.
  - The save callback writes this text to the `game_session` file. `_Savegame.lua:151-173`.
- Load: `LoadGameSessionData` runs the saved code. Then, for each declared GameVar, it does one of these. `GameSession.lua:548-557`.
  - The save has the var: the global gets the saved value.
  - The save does not have the var (an older save, or a save from before the mod): the global gets the default.
- A var in the save that no code declares now is not read. The loop goes over `GameVars`, not over the save. Thus the next save does not contain it.

### MapVar
- Declaration: `MapVar(name, value, meta)`. `CommonLua/Core/lib.lua:911-927`. It also sets `PersistableGlobals[name] = true`.
- Init: on `NewMap`, each MapVar gets its default. `CommonLua/Core/lib.lua:929-937`.
- Reset: on `PostDoneMap`, each MapVar becomes `false`. `CommonLua/Core/lib.lua:950-955`.
- JA3 does not save MapVars. `GatherSessionData` writes only `Game` and the GameVars. `GameSession.lua:474-476`.
- The MapVar rule in the engine persist path (`PersistSave`, `PersistPostLoad`) does not run in a JA3 save. `CommonLua/Core/persist.lua:96-113`, `CommonLua/Core/lib.lua:939-948`.

### Map objects (sector dynamic data)
- Before a save, `OnMsg.GatherSessionData` calls `GatherSectorDynamicData`. `GameSession.lua:1236-1238`.
- `GatherSectorDynamicData` calls `GetDynamicData(data)` on each saved object. It writes the result as Lua code into `gv_Sectors[id].sector_data`. `GameSession.lua:1067-1168`.
  - Spawned objects and units: class and handle in `spawn`, fields in `dynamic_data`.
  - Then it sends `Msg("SaveDynamicData", sector_data)`. Combat uses it for `g_Combat`. `Tactical/Combat.lua:1750-1756`.
- `gv_Sectors` is a GameVar, so the map data goes in the save with it.
- `ApplyDynamicData` places each spawned object with its saved handle, then calls `SetDynamicData(data)`. `GameSession.lua:932-1055`, `:991`.
- At the end, it sends `Msg("LoadDynamicData", sector_data)`. `GameSession.lua:1052`.

### Unit fields
- `Unit:GetDynamicData` writes a fixed list of fields. `Tactical/Unit.lua:498-640`. `Unit:SetDynamicData` reads the same list. `Tactical/Unit.lua:642-800`.
- A plain field that a mod sets on a unit is not in the list. Thus it is not in the save.
- `behavior_params` and `combat_behavior_params` are saved as a full table copy. `StoreBehaviorParamTbl` changes each `Object` value to its handle and keeps all other keys. `Tactical/Unit.lua:448-479`, `:557-567`.
- Thus an extra key in a behavior params table is in the save, if TableToLuaCode can write its value.
- `UnitData` writes only its properties, through `SavePropsToLuaCode`. A plain mod field on a `UnitData` is not saved. `Mercenary.lua:1024-1032`.
- An `XWindow` sets `__persist = false`. `CommonLua/X/XWindow.lua:4`. This is for the engine persist path only.

### Mod options
- Mod options are not in the save.
- `ApplyModOptions` writes them to `AccountStorage.ModOptions[mod.id]` and calls `SaveAccountStorage`. `Mod.lua:282-299`, `CommonLua/Classes/Mod.lua:654-670`.
- `ModDef:LoadOptions` reads them from `AccountStorage.ModOptions`. `CommonLua/Classes/Mod.lua:602-612`.
- The mod code reads them as `CurrentModOptions`. `CommonLua/Classes/Mod.lua:1405`.
- The file that holds `AccountStorage` is engine code. Its path is unverified.

## Load sequence

This is the order of a load from the menu. Each step names the code that runs it.

1. JA3 `LoadGame` waits for a running save, opens the loading screen and calls the CommonLua `LoadGame`. `_Savegame.lua:34-50`.
2. `Savegame.Load` calls `LoadMetadataCallback`. `CommonLua/Savegame.lua:1063-1086`.
3. `LoadMetadataCallback` reads the metadata and checks the map and the mods. `CommonLua/SavegameMetadata.lua:155-238`.
4. `GameSpecificValidateSaveMetadata` asks the player about missing or outdated mods. `_Savegame.lua:1135-1178`.
5. `GameSpecificLoadCallback` reads the `game_session` file and calls `LoadGameSessionData`. `_Savegame.lua:175-193`.
6. `LoadGameSessionData` sets `loading_savegame` and calls `ChangeMap("")`. `GameSession.lua:518-527`. The old map closes, and MapVars become `false`.
7. `ZuluNewGame` runs. It calls `DoneGame`, `InitGameVars` and sends `Msg("NewGame")`. `GameSession.lua:529`, `:693-725`. Thus `OnMsg.NewGame` also runs on each load.
8. The saved code runs and `FixupSessionData` applies the session fixups. `GameSession.lua:543-547`.
9. Each GameVar gets its saved value or its default. `GameSession.lua:548-557`.
10. `Game` gets the saved game object. `GameSession.lua:559`.
11. `Msg("PreLoadSessionData", data)`. `GameSession.lua:602`. GameVars have their saved values. No map is loaded.
12. `EnterSector` loads the sector map. `GameSession.lua:609`, `Satellite/SatelliteView.lua:1855-1863`.
    - `ChangeMap` sends `NewMap`. MapVars, `g_Overwatch` too, get their defaults.
    - `ApplyDynamicData` places units and calls `SetDynamicData`.
    - `Msg("LoadDynamicData")` makes `g_Combat` and starts `g_Combat:Start(dynamic_data)` in a game time thread. `Tactical/Combat.lua:1736-1748`.
    - `Combat:Start` sends `Msg("CombatStart", dynamic_data, combat)`. On a load, `dynamic_data` is not nil. `Tactical/Combat.lua:313`, `:359`.
    - `Msg("EnterSector", game_start, load_game, lua_revision)`. `Satellite/SatelliteView.lua:1926`.
13. `LoadGameSessionData` waits for the map, then sends `Msg("LoadSessionData")`. `GameSession.lua:623-633`.
14. `LoadMetadataCallback` stores `SavegameMeta` and sends `Msg("GameMetadataLoaded", metadata)`. `CommonLua/SavegameMetadata.lua:233-237`.
15. JA3 `LoadGame` sends `NetSyncEvent("ZuluGameLoaded")`. The handler sends `Msg("ZuluGameLoaded", file_name, lua_revision)` later. `_Savegame.lua:25-27`, `:45`.

Messages that do not fire in a JA3 load:
- `PreLoadGame`, `LoadGame` and `PostLoadGame` fire only in `UnpersistGame`. `CommonLua/Savegame.lua:796-817`.
- No JA3 code calls `UnpersistGame`. The only other mention is a comment. `CommonLua/Savegame.lua:56`.
- The game log agrees. Versions 0.7 to 0.8.1 of this mod logged `[IIS] LoadGame` in `OnMsg.LoadGame`. Version 0.8.2 uses `PreLoadSessionData` in its place.
  - `logs/JA3.exe-20261108-15.16.59-67b4a1dd.log` has two loads with IIS 0.7.3 (lines 1070, 2070) and no `[IIS] LoadGame` line.
  - `logs/JA3.exe-20261108-09.50.21-67b4a1dd.log` has one load (line 1073) and no such line.
- In the second load of the first log, `[IIS] combat state reset (CombatStart)` is at line 2059, before `Game loaded on map` at line 2070. `ZuluGameLoaded` comes after it.

When mod code runs:
- Mod code runs when the mods load. That is at game start and when the player changes the mod list. `CommonLua/Classes/Mod.lua:1894-1957`.
- The order is: options load, Lua loads (the mod code runs), items load, `ApplyModOptions` for each mod with options, `ModsReloaded`.
- A save load does not load the mod code again. No step in the load sequence calls `ModsReloadItems`.
- Thus the hooks of the mod are in place before the saved data comes back.

What a mod can do in each hook:

| Hook | State | Use |
|---|---|---|
| `NewGame` | Defaults only. On a load, the saved data is not yet in place. | Reset state for a new game. Do not reset saved state here only for a load. |
| `PreLoadSessionData` | GameVars and `Game` are loaded. No map, no units. | Fix up the data of a GameVar. |
| `CombatStart` | Units are placed, `g_Combat` exists. The second argument is not nil on a load. | Start combat state. Check the argument before you clear saved state. |
| `EnterSector` | The map and units are loaded. `load_game` is true on a load. | Fix up unit or map state after a load. |
| `LoadSessionData` | The full game is loaded. | Fix up after a load. |
| `ZuluGameLoaded` | Sent through a net sync event after the load. | Late fixups. |
| `LoadGame` | Does not fire in JA3. | Do not use. |

## Unknown and extra fields

### g_Overwatch
- `g_Overwatch` is `MapVar("g_Overwatch", setmetatable({}, weak_keys_meta))`. `Tactical/UnitOverwatch.lua:8`.
- It is not a GameVar, so it is not in the save. It is empty after the `NewMap` of a load.
- `Unit:OverwatchAction` stores its arguments as the combat behavior: `SetCombatBehavior("OverwatchAction", {action_id, cost_ap, args})`. `Tactical/UnitOverwatch.lua:174`.
  - `args` is a copy that the function made. `Tactical/UnitOverwatch.lua:115`.
  - The vanilla comment says that `triggered_by` is in `args` "so it gets automatically saved/restored". `Tactical/UnitOverwatch.lua:218`.
- The unit save writes `combat_behavior_params`. On load, `SetDynamicData` sets the `OverwatchAction` behavior again. `Tactical/Unit.lua:564-567`, `:658-666`.
- In combat, `Unit:Idle` starts the combat behavior as a command. `Tactical/Unit.lua:5213-5214`.
- `Unit:OverwatchAction` runs again and makes a new `g_Overwatch[unit]` table. `Tactical/UnitOverwatch.lua:220-238`.
  - The new table has only vanilla fields.
  - `num_attacks` comes from `g_Overwatch[unit]`, which is empty, so it comes from `args.num_attacks`. `Tactical/UnitOverwatch.lua:117`.
- Vanilla keeps `args.num_attacks` correct after each shot. `Tactical/UnitOverwatch.lua:1400-1403`.
- Result: an unknown field on `g_Overwatch[unit]` is not saved. A load drops it.
- An extra key in `args` (`combat_behavior_params[3]`) stays through the save and the copy in `OverwatchAction`. In-game test on 2026-11-15: `ios_pool` in the args survived a quick save and a quick load.

### Fields on other objects
- Unit: only the fields in `Unit:GetDynamicData` are saved. A plain mod field is lost.
- UnitData: only properties are saved.
- GameVar tables: all keys and values are written as Lua code. Keys must be booleans, numbers or strings. `GameSession.lua:1141-1160` has a disabled check for this rule.
- `TableToLuaCode` and `TupleToLuaCodePStr` are engine functions. Their exact rules for functions, threads and objects as values are unverified.

## Mod removed or added

### Save with the mod, loaded without it
- `GetMissingMods` lists each mod of the save that is missing, disabled, too old for the game, or older than the version in the save. `CommonLua/SavegameMetadata.lua:75-92`.
- In single player, the game shows "Cannot load the game. The following mods are missing or outdated" and offers "Load anyway". `_Savegame.lua:1140-1174`.
- In multiplayer, the load stops. `_Savegame.lua:1175-1181`.
- After "Load anyway", the mod goes into `metadata.ignored_mods`. The next load does not ask again for it. `CommonLua/SavegameMetadata.lua:228-232`.
- The saved GameVars of the mod are not read, because no code declares them. The next save drops them.
- The Unit fields and behavior params are vanilla data. A load without the mod reads them as vanilla.

### Save without the mod, loaded with it
- No prompt, unless the mod has sector, map patch or campaign items. This mod has none. `_Savegame.lua:1185-1210`.
- Each GameVar of the mod gets its default. `GameSession.lua:548-557`.
- Saved Overwatch states have no IOS fields.

### Mod turned on during a game
- The Lua reload runs `GameVar`, which sets the global to `false` when it does not exist. `CommonLua/Gameplay.lua:145-147`.
- The global stays `false` until the next new game or load.

## What quickdraw stores

| Item | Written in | Type | Mechanism | Save without it | Risk |
|---|---|---|---|---|---|
| `gv_IIS.counters[watcher][mover]` | `mod/Code/Memory.lua:49-53`, cleared at `:146-162` | number 0..255, keys session id or handle | GameVar `gv_IIS` (`mod/Code/IIS.lua:321`) | Default `{ counters = {}, ... }` from `GameSession.lua:548-557`. `Store()` adds missing subtables (`mod/Code/Memory.lua:18-25`). | Kept on a load. Cleared on a new combat and on `CombatEnd`. See the gv_IIS on load section. |
| `gv_IIS.seen_turn[unit][other]` | `mod/Code/Memory.lua:56-60` | boolean | GameVar `gv_IIS` | Same as above. | Kept on a load. Cleared on a new combat and on `CombatEnd`. |
| `gv_IIS.seen_ever[unit][other]` | `mod/Code/Memory.lua:56-60` | boolean | GameVar `gv_IIS` | Same as above. | Kept on a load. Cleared on a new combat and on `CombatEnd`. JA2 Classic reads it (`mod/Code/IIS.lua:530-535`, `:624-628`). |
| `gv_IIS.turn_started[side]` | `mod/Code/Memory.lua:159-161`, called at `mod/Code/IIS.lua:1252`, cleared at `mod/Code/Memory.lua:171-175` | boolean, keys team side (`player1`, `enemy1`) | GameVar `gv_IIS` | `Mem.Loaded()` sets `{ ["*"] = true }` (`mod/Code/Memory.lua:178-186`), so every team counts as started. | Kept on a load. Cleared on a new combat and on `CombatEnd`. A save from 0.9.0 or earlier gives no first-turn penalty for the rest of that combat (#65). |
| `g_Overwatch[unit].ios_pool`, `ios_count`, `ios_turn` | `mod/Code/IOS.lua:120-129` | numbers | None. `g_Overwatch` is a MapVar and is built again after a load. | `IOS.Pool` reads the saved args (`mod/Code/IOS.lua:113-116`). | None. |
| `combat_behavior_params[3].num_attacks`, `ios_pool`, `ios_count`, `ios_turn` | `mod/Code/IOS.lua:120-129`, `:154` | numbers | Unit dynamic data (vanilla table) | Vanilla `num_attacks`, no `ios_*` fields. `IOS.Pool` then uses `num_attacks * cost`. | None. |
| `unit.iis_move_start` | `mod/Code/MovingTarget.lua:55-60` | table with a thread and a point | None. Not in `Unit:GetDynamicData`. | Nil. `MoveStart` returns nil, so the penalty is 0. | The move start of a move that was running at save time is lost. |
| `unit.iis_stopped` | `mod/Code/Control.lua:630`, `:637-639` | thread | None. | Nil. | None found. |
| `win.iis_tag`, `iis_glow_size`, `self.iis_mark` | `mod/Code/UI.lua:120-171` | UI values | None. UI objects are not saved. | Nil. | None. |
| Interrupt state (`active`, queues, counters for the log) | `mod/Code/Control.lua:13`, `:65`, `:541` | Lua locals | None. | Starts as `false`. | See the load during an interrupt below. |
| Move plans | `mod/Code/Memory.lua:74-142` | Lua local | None. `OnMsg.PreLoadSessionData` calls `Mem.Loaded` on every load, which clears them. | Empty after a Lua load. | None. |
| Mod options | `mod/items.lua`, defaults in `mod/metadata.lua` | values per option | `AccountStorage.ModOptions["ImprovedInterruptSystem"]`, not the save | Defaults from the mod items. | None. The options are per account, not per save. |

### gv_IIS on load
- `gv_IIS` gets its saved value at step 9 of the load. `GameSession.lua:548-557`.
- At step 12, a load into combat sends `CombatStart` with `dynamic_data`. `Tactical/Combat.lua:359`.
- `OnMsg.CombatStart` in `mod/Code/IIS.lua` calls `Mem.Clear()` only for a new combat, when `dynamic_data` is nil. On a load, it keeps `gv_IIS`.
- `OnMsg.PreLoadSessionData` runs on every load, also a load outside combat. It calls `Mem.Loaded()` and clears `IIS.attack_targets`. That table is not in the save, and its keys are the units of the old map.
- The mod also clears `gv_IIS` on `CombatEnd`. Thus `gv_IIS` is empty outside combat.
- In-game test on 2026-11-15: a marker counter in `gv_IIS.counters` survived a quick save and a quick load into combat (#41).

### IOS pool on load
- The game saves `combat_behavior_params[3]` and builds `g_Overwatch[unit]` from it after a load, without the `ios_*` fields.
- `IOS.StorePool` writes `ios_pool`, `ios_count`, `ios_turn` and `num_attacks` to `g_Overwatch[unit]` and to `combat_behavior_params[3]`. `mod/Code/IOS.lua:120-129`.
- `IOS.Pool` uses the pool of `g_Overwatch[unit]`, or else the pool of the saved args, when its attack count and turn match. `mod/Code/IOS.lua:113-116`.
- An older save, or a save from before version 0.8.2, has no `ios_*` fields in the args. Then the pool is `num_attacks` times the live cost of one default attack.
- In-game test on 2026-11-15: a pool of 4.9 AP with an attack cost of 3.4 AP stayed 4.9 AP after a quick save and a quick load. Without the saved args, the pool is 3.4 AP.

### Load during an interrupt
- `OnMsg.CanSaveGameQuery` blocks a save during an interrupt. `mod/Code/Control.lua:895`.
- `CanLoadGame` does not send `CanSaveGameQuery`. `GameSession.lua:841-850`. Thus the player can load a save during an interrupt.
- The interrupt waits in the mover's command thread. The map change deletes the mover and its command, so the wait loop does not end the interrupt.
- `OnMsg.DoneMap` in `mod/Code/Control.lua` ends the active interrupt with the reason `load`, or `map_change` when `GameState.loading_savegame` is not set. The old map still exists at `DoneMap`, so the give-backs and `IIS.UI.End` run on live objects.
- `DoneMap` runs in the thread of the load, not in the mover's command thread. Thus the give-back does not call `PopDestructor`, which asserts `IsCommandThread`. The destructor stays until the map deletes the mover, and then `EndInterrupt` finds no active interrupt.
- In-game test on 2026-11-15, debug build: a quick load and a load through the save manager during an interrupt each logged `INT #N END (load)`. An interrupt started in the next enemy turn after each load (#42).

## Official docs and JA3
- `ModTools/Docs/LuaSavegame.md.html` says that the save serializes all objects, game time threads and `GlobalVar`s. It names `PersistSave`, `PersistLoad` and `LoadGame` as hooks.
- That is the engine persist path (`PersistGame`, `UnpersistGame`). JA3 uses it only for the bug report save. `CommonLua/Savegame.lua:1007-1009`.
- `ModTools/Docs/LuaVars.md.html` says that GameVars and MapVars are "automatically included in savegames".
- In JA3 this is true for GameVars only.
- That doc also says that a var not in the save keeps its initial value, and that the load discards obsolete vars.
- `GameSession.lua:548-557` shows the same rule for GameVars.

## Open questions (need an in-game test)
1. Does `OnMsg.LoadGame` fire on a load in the current game build? The logs and the Lua say no. The mod has no handler for it.
2. Answered: yes. After a quick load, `g_Overwatch[unit]` existed again with the saved `num_attacks` and no `ios_*` fields.
3. Answered: yes. See [IOS pool on load](#ios-pool-on-load).
4. Does `CombatStart` on a load clear counters and seen marks that the IIS rules need? Test: in JA2 Classic, save in combat, load, and compare the `saw_before` values in the log.
5. Answered: see [Load during an interrupt](#load-during-an-interrupt).
6. Answered: a quick load and a load through the save manager act the same.
7. Does `ZuluGameLoaded` always come after the first `CombatStart` of a load? The log shows this for one load.
8. Is a save on the enemy turn possible, for example an autosave? If yes, the counters of the player watchers are not zero at save time.
9. Does a save with the mod, loaded with the mod off, give the "missing or outdated" prompt, and does the game then run without errors?
10. Does a save from a newer mod version, loaded with an older one, give the prompt? `GetMissingMods` compares `version`, which is the build number 13 in `mod/metadata.lua`.
