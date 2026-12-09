-- Improved Interrupt System: interrupts in the style of JA2 1.13, by mercs and by AI enemies.
-- This file holds the settings, the log, the trigger checks and the IISControl handler for "iis"
-- and "iis_enemy" entries. Rules.lua has the 1.13 formulas, Memory.lua has the Watcher memory, Control.lua runs an
-- interrupt and UI.lua shows it.
--
-- A trigger is an entry { "iis", top_merc, info, dummy } that the wrapper of
-- Unit:CheckProvokeOpportunityAttacks adds to the vanilla interrupt list. The game then calls
-- Unit:ProvokeOpportunityAttacksFromList in the enemy's command thread, and the AI turn waits.
-- The wrapper of that function in Control.lua passes the entry to IIS.InterruptRequest.

IIS = {}
IIS.version = "0.10.0"
local R = IISRules
local Mem = IISMemory

IIS.Config = {
	system = "IIS",              -- "IIS" (the 1.13 default), "JA2 Classic" or "Off"
	collective = true,           -- IIS collective interrupts, ALLOW_COLLECTIVE_INTERRUPTS
	enemy_interrupts = true,     -- AI units hostile to the player can interrupt a merc in the player turn
	after_interrupt = "stop",    -- "stop": the enemy stays on its tile and gets back the AP of the rest of its path; "continue": it walks on
	auto_end_delay_ms = 1500,    -- game time after the last action before the auto end ends the interrupt
	reaction_time = 35,          -- BASIC_REACTION_TIME_LENGTH is 25 in 1.13
	basic_pct = 60,              -- BASIC_PERCENTAGE_APS_REGISTERED
	attack_pct = 75,             -- percent of the registered percent that a seen attack keeps
	moving_target_penalty = 0,   -- maximum penalty of the Moving target to-hit modifier (MovingTarget.lua)
	first_turn = 0,              -- reaction time penalty in percent until the watcher's team starts a turn, or "none": the watcher cannot win
	log_level = "Error",         -- "Error", "Info" or "Debug": the most detailed level that the log writes
	heartbeat_ms = 5000,         -- interval of the state check while an interrupt waits for the player
	heartbeat_repeat_ms = 30000, -- log interval of that state while it does not change
	stuck_ms = 10000,            -- dump the merc's thread stack when one action runs longer than this
	enemy_ai_timeout_ms = 45000, -- game time after which an Enemy interrupt whose AI run has not returned ends
	ios = false,                 -- IOS: the Overwatch trigger of a merc starts an interrupt (IOS.lua)
	ios_actions = "shot",        -- "shot": an overwatcher can only shoot in its cone or reload; "any": any action (IOS.lua)
	ios_aim_limit = 100,         -- percent of the maximum aim levels that an overwatcher can use (Aim.lua)
	interrupt_aim_limit = 100,   -- the same for a winner or a joiner of an IIS or JA2 Classic interrupt
	ios_free_aim = 1,            -- the minimum aim level of an overwatcher's shot, at no AP cost (IOS.lua)
	ios_full_aim = false,        -- GBO 4 old CTH: an overwatcher's shot gets the full aim bonus (IOS.lua)
}

local systems = { IIS = true, ["JA2 Classic"] = true, Off = true }
local log_levels = {
	Error = { rank = 1, tag = "ERROR" },
	Info = { rank = 2, tag = "INFO" },
	Debug = { rank = 3, tag = "DEBUG" },
}

-- The game never removes a stored option that the mod no longer has, so "Enabled" and "System"
-- of version 0.7.4 and earlier stay in the storage. They are read only while "InterruptSystem" is not
-- stored, so metadata.lua must not give "InterruptSystem" a default.
local function InterruptSystemOption(o)
	local value = rawget(o, "InterruptSystem")
	if systems[value] then return value end
	if rawget(o, "Enabled") == false then return "Off" end
	if rawget(o, "System") == "Classic" then return "JA2 Classic" end
	return "IIS"
end

local function FirstTurnOption(value)
	if value == "No interrupts" then return "none" end
	return tonumber(type(value) == "string" and value:match("^%+(%d+)%%$")) or 0
end

local function AimLimitOption(value)
	return tonumber(type(value) == "string" and value:match("^(%d+)%%$")) or 100
end

-- The game loads mod options before this code runs.
local function ApplyOptions()
	local o = rawget(_G, "CurrentModOptions") or {}
	local cfg = IIS.Config
	cfg.system = InterruptSystemOption(o)
	-- The options menu shows this value, and it stores the value when the player applies a change.
	rawset(o, "InterruptSystem", cfg.system)
	cfg.collective = o.Collective ~= false
	cfg.enemy_interrupts = o.EnemyInterrupts ~= false
	cfg.after_interrupt = o.AfterInterrupt == "Continue" and "continue" or "stop"
	cfg.reaction_time = tonumber(o.ReactionTime) or 35
	cfg.basic_pct = tonumber(o.BasicPercent) or 60
	cfg.attack_pct = tonumber(o.AttackPercent) or 75
	cfg.moving_target_penalty = tonumber(o.MovingTargetPenalty) or 0
	cfg.first_turn = FirstTurnOption(o.FirstTurnReactionTime)
	cfg.log_level = log_levels[o.LogLevel] and o.LogLevel or "Error"
	cfg.ios = o.IOS == true
	cfg.ios_actions = o.IOSActions == "Any action" and "any" or "shot"
	cfg.ios_aim_limit = AimLimitOption(o.IOSAimLimit)
	cfg.interrupt_aim_limit = AimLimitOption(o.InterruptAimLimit)
	cfg.ios_free_aim = tonumber(o.IOSFreeAim) or 1
	cfg.ios_full_aim = o.IOSFullAim == true
end
ApplyOptions()

-- Rules settings for the current options.
function IIS.RulesConfig()
	local cfg = IIS.Config
	local rc = {}
	for k, v in pairs(R.Defaults) do
		rc[k] = v
	end
	rc.reaction_time = cfg.reaction_time
	rc.basic_pct_registered = cfg.basic_pct
	return rc
end

------------------------------------------------------------------------------------------------
-- Log

-- The game buffers its log file during play, so each line flushes it.
local function Write(tag, fmt, ...)
	local ok, line = pcall(string.format, fmt, ...)
	if not ok then
		tag, line = log_levels.Error.tag, "log format error: " .. tostring(line) .. " in " .. tostring(fmt)
	end
	print("[IIS] [" .. tag .. "] " .. line)
	local flush = rawget(_G, "FlushLogFile")
	if flush then
		flush()
	end
end

local function Leveled(level)
	local rank, tag = log_levels[level].rank, log_levels[level].tag
	return function(fmt, ...)
		if log_levels[IIS.Config.log_level].rank >= rank then
			Write(tag, fmt, ...)
		end
	end
end

IIS.Error = Leveled("Error")
IIS.Info = Leveled("Info")
IIS.Debug = Leveled("Debug")

--- Writes at every level. For the lines that identify the build and the options in a bug report.
function IIS.Always(fmt, ...)
	Write(log_levels.Info.tag, fmt, ...)
end

local Error, Info, Debug, Always = IIS.Error, IIS.Info, IIS.Debug, IIS.Always

local function Name(unit)
	if not unit then return "nil" end
	return string.format("%s#%s", tostring(unit.session_id or unit.unitdatadef_id or unit.class), tostring(unit.handle))
end

-- Raw AP as displayed AP with one decimal. JA3's "/" truncates, so "10.5" would print as "10".
local function FormatAP(raw)
	raw = raw or 0
	local scale = const.Scale.AP
	local sign = raw < 0 and "-" or ""
	raw = math.abs(raw)
	local whole = R.idiv(raw, scale)
	local tenth = R.idiv((raw - whole * scale) * 10, scale)
	return tenth == 0 and (sign .. whole) or string.format("%s%d.%d", sign, whole, tenth)
end
IIS.FormatAP = FormatAP

local function AP(unit)
	return FormatAP(unit.ActionPoints)
end

local function Pos(obj)
	return IsValid(obj) and tostring(obj:GetVisualPos()) or "?"
end
IIS.Name, IIS.AP, IIS.Pos = Name, AP, Pos

local function NameList(units)
	local parts = {}
	for i, u in ipairs(units or {}) do
		parts[i] = Name(u)
	end
	return #parts > 0 and table.concat(parts, ", ") or "(none)"
end
IIS.NameList = NameList

local function Count(tbl, key)
	tbl[key] = (tbl[key] or 0) + 1
end

local function CountsToString(tbl)
	local keys = {}
	for k in pairs(tbl) do
		keys[#keys + 1] = tostring(k)
	end
	table.sort(keys)
	local parts = {}
	for i, k in ipairs(keys) do
		parts[i] = string.format("%s=%d", k, tbl[k])
	end
	return #parts > 0 and table.concat(parts, ", ") or "(none)"
end
IIS.CountsToString = CountsToString

------------------------------------------------------------------------------------------------
-- Engine reads. Each function is one place that touches the JA3 API; tests/test_engine.lua
-- replaces this table with fakes.

local E = {}
IIS.E = E

function E.PlayerUnits()
	return GetAllPlayerUnitsOnMap() or {}
end

function E.CanControlTeam(unit)
	return unit.team and unit.team.control == "UI"
end

function E.AIUnits()
	local units = {}
	for _, team in ipairs(g_Teams or empty_table) do
		if team.control ~= "UI" then
			for _, u in ipairs(team.units or empty_table) do
				units[#units + 1] = u
			end
		end
	end
	return units
end

function E.IsNeutral(unit)
	return unit.team and unit.team.side == "neutral" or false
end

function E.IsPlayerTurnMerc(unit)
	return E.CanControlTeam(unit) and g_Teams[g_CurrentTeam] == unit.team or false
end

--- Runs the vanilla AI for `units` until it finishes, in the calling game-time thread.
-- When the AI is done, the controller turns the camera back to `camera_obj`. When `Execute`
-- fails, E.StopAI cleans up and the error goes to the caller.
function E.RunAI(units, camera_obj)
	local controller = CreateAIExecutionController{ label = "IISEnemyInterrupt" }
	controller.restore_camera_obj = camera_obj
	local ok, err = pcall(controller.Execute, controller, units)
	if not ok then
		E.StopAI(nil, camera_obj)
		error(err, 0)
	end
	DoneObject(controller)
end

--- Stops an AI run that did not return or failed: deletes its thread `thread`, removes the AI
-- controller, turns the camera back to `camera_obj` and gives control back to the player.
function E.StopAI(thread, camera_obj)
	if IsValidThread(thread) and thread ~= CurrentThread() then
		DeleteThread(thread)
	end
	-- AIExecutionController:Done turns the camera to restore_camera_obj (CombatCamera.lua:605).
	if g_AIExecutionController then
		g_AIExecutionController.restore_camera_obj = camera_obj or g_AIExecutionController.restore_camera_obj
		DoneObject(g_AIExecutionController)
	elseif camera_obj then
		AdjustCombatCamera("reset", nil, camera_obj, nil, nil, "noFitCheck")
	end
	if g_Combat and not g_Combat.is_player_control then
		g_Combat:SetPlayerControl(true)
	end
end

function E.IsAITurnEnemy(unit)
	local team = unit.team
	return team and team.control ~= "UI" and team.side ~= "neutral" and g_Teams[g_CurrentTeam] == team
end

-- Leaves out Free Move AP, which pays only for moves (Unit:HasAP).
function E.APRaw(unit)
	return Max(0, (unit.ActionPoints or 0) - (unit.free_move_ap or 0))
end

function E.MaxAPRaw(unit)
	return unit:GetMaxActionPoints()
end

function E.StepRaw(stance)
	local costs = const["Action Point Costs"]
	local mod = stance == "Crouch" and costs.CrouchModifier or stance == "Prone" and costs.ProneModifier or 0
	return MulDivRound(costs.Walk, 100 + mod, 100)
end

function E.WalkRaw()
	return const["Action Point Costs"].Walk
end

function E.CombatTurn()
	return g_Combat and g_Combat.current_turn
end

-- The combat and the combat turn when each unit last logged a failed attack cost lookup. Turn
-- numbers start again in each combat, and outside combat the combat and the turn are false.
local cost_error_logged = setmetatable({}, { __mode = "k" })

function E.AttackCostRaw(unit)
	local ok, cost = pcall(function()
		local action = unit:GetDefaultAttackAction()
		return action and action:GetAPCost(unit) or -1
	end)
	if ok then return cost end
	local combat, turn = g_Combat or false, E.CombatTurn() or false
	local last = cost_error_logged[unit]
	if not last or last.combat ~= combat or last.turn ~= turn then
		cost_error_logged[unit] = { combat = combat, turn = turn }
		Error("attack cost lookup failed for %s: %s", Name(unit), tostring(cost))
	end
	return -1
end

function E.Overwatch(unit)
	local all = rawget(_G, "g_Overwatch")
	return all and all[unit]
end

function E.Status(unit, id)
	return unit:HasStatusEffect(id) and true or false
end

function E.Perk(unit, id)
	return HasPerk(unit, id) and true or false
end

function E.SeesNow(observer, other)
	return HasVisibilityTo(observer, other) and true or false
end

function E.VisibleEnemyCount(unit)
	local n = 0
	for _, other in ipairs(g_Visibility and g_Visibility[unit] or empty_table) do
		if IsKindOf(other, "Unit") and not other:IsDead() and unit:IsOnEnemySide(other) and HasVisibilityTo(unit, other) then
			n = n + 1
		end
	end
	return n
end

function E.DistTiles(unit, pos)
	return R.idiv(unit:GetDist(pos), const.SlabSizeX)
end

function E.Dist(unit, pos)
	return unit:GetDist(pos)
end

function E.MaxSightTiles()
	return const.Combat.AwareSightRange
end

-- Sight radius of observer toward other at step_pos, and whether the night penalty applies.
function E.Sight(observer, other, step_pos)
	local sight, _, dark = observer:GetSightRadius(other, nil, step_pos)
	return sight, dark and true or false
end

function E.WatcherSeesStep(w, mover, dummy)
	local pos = dummy.pos
	if not IsCloser(w, pos, GetMaxSightRadius() + 1) then
		return false
	end
	local sight = w:GetSightRadius(mover, nil, pos)
	local target = stance_pos_pack(pos, StancesList[dummy.stance or mover.stance])
	local los = CheckLOS(target, w, sight)
	return los and los ~= 0 or false
end

function E.MoverSeesWatcher(mover, dummy, w)
	local pos = dummy and dummy.pos or mover:GetPos()
	local sight = mover:GetSightRadius(w)
	if not IsCloser(w, pos, sight + 1) then
		return false
	end
	local los = CheckLOS(w, pos, sight, dummy and dummy.stance or mover.stance)
	return los and los ~= 0 or false
end

function E.TeamSees(team, unit)
	return team and HasVisibilityTo(team, unit) and true or false
end

--- Returns whether `unit` sees `mover`, whether `mover` sees `unit`, and whether the team of `mover`
-- sees `unit`.
function E.Visibility(unit, mover)
	return E.SeesNow(unit, mover), E.SeesNow(mover, unit), E.TeamSees(mover.team, unit)
end

--- Returns the look-at point of the camera and its 2D distance to `unit`, or nil when the game
-- gives no look-at point.
function E.Camera(unit)
	local _, look = GetCamera()
	if not look then return nil end
	return look, unit:GetDist2D(look)
end

--- Returns the raw AP that the GBO 4 Shooting Stance of `unit` carries to its next turn, "unset"
-- when the stance has no carried AP yet, or nil when `unit` has no Shooting Stance.
function E.CarriedAP(unit)
	local effect = unit:GetStatusEffect("shooting_stance")
	return effect and (effect:ResolveValue("AP_Carried") or "unset") or nil
end

function E.SameTile(a, b)
	return a and b and a:Equal2D(b) or false
end

function E.IsCurrentPos(mover, pos)
	return pos and mover:GetPos():Equal2D(pos)
end

function E.Key(unit)
	return unit.session_id or unit.handle
end

function E.InCommandThread(unit)
	return CurrentThread() == unit.command_thread
end

function E.LoadingSave()
	local state = rawget(_G, "GameState")
	return state and state.loading_savegame or false
end

function E.Rand(max)
	return InteractionRand(max, "IIS")
end

------------------------------------------------------------------------------------------------
-- Watcher memory (Memory.lua). The game saves gv_IIS, keyed by session ids.

-- The default has no turn_started, so IISMemory.Loaded can tell a save without it.
GameVar("gv_IIS", function() return { counters = {}, seen_turn = {}, seen_ever = {} } end)

-- The mod environment refuses new globals after loading, so a missing GameVar falls back to a
-- table that is not saved.
local fallback_memory = {}

Mem.Setup{
	key = function(u) return E.Key(u) end,
	same_tile = function(a, b) return E.SameTile(a, b) end,
	store = function()
		local mem = rawget(_G, "gv_IIS")
		return type(mem) == "table" and mem or fallback_memory
	end,
}

function IIS.RecordVisibility()
	for _, u in ipairs(g_Units or empty_table) do
		if IsValid(u) and not u:IsDead() and u.team then
			for _, other in ipairs(g_Visibility and g_Visibility[u] or empty_table) do
				if IsKindOf(other, "Unit") and u:IsOnEnemySide(other) and HasVisibilityTo(u, other) then
					Mem.Sees(u, other)
				end
			end
		end
	end
end

function OnMsg.CombatComputedVisibility()
	local ok, err = pcall(IIS.RecordVisibility)
	if not ok then
		Error("RecordVisibility failed: %s", tostring(err))
	end
end

-- Writes the log line for a commit result of Memory.lua.
function IIS.LogCommit(result, why, mover)
	if not result then return end
	if result.off_path then
		Info("IIS plan of %s (%s): the tile %s is not on the planned path. Steps after %d not counted.", Name(mover), why,
			Pos(mover), result.done)
		return
	end
	local parts = {}
	for i, add in ipairs(result.adds) do
		parts[i] = string.format("%s+%d=%d", Name(add.unit), add.delta, add.counter)
	end
	if #parts > 0 then
		Debug("IIS commit (%s) mover=%s steps through %d: %s", why, Name(mover), result.through, table.concat(parts, " "))
	end
end

------------------------------------------------------------------------------------------------
-- Soldier tables for Rules.lua

local function Shock(u)
	return E.Status(u, "Suppressed") and 1 or 0
end

function IIS.ClassicSoldier(u, opts)
	return {
		level = u:GetLevel(),
		agility = u:GetProperty("Agility"),
		shock = Shock(u),
		visible_enemies = E.VisibleEnemyCount(u),
		stance = opts.stance or u.stance,
		running = opts.running,
		bandaging = E.Status(u, "BandageInCombat") or E.Status(u, "BeingBandaged"),
		night_ops = E.Perk(u, "NightOps"),
		saw_before = opts.saw_before,
		team_knows = opts.team_knows,
		is_player = opts.is_player,
		is_enemy = not opts.is_player,
	}
end

function IIS.IISWatcher(u)
	local life, life_max = u.HitPoints or 100, u.MaxHitPoints or 100
	local breath = 100
	if E.Status(u, "Exhausted") then
		breath = 0
	elseif E.Status(u, "Tired") then
		breath = 50
	end
	return {
		agility = u:GetProperty("Agility"),
		ap = E.APRaw(u),
		max_ap = E.MaxAPRaw(u),
		life = life,
		life_max = life_max,
		bleeding = E.Status(u, "Bleeding") and (life_max - life) or 0,
		level = u:GetLevel(),
		breath = breath,
		gassed = E.Status(u, "Choking"),
		getting_aid = E.Status(u, "BeingBandaged"),
		shock = Shock(u),
	}
end

-- True while the team of w has not started a turn in this combat.
function IIS.BeforeFirstTurn(w)
	return Mem.BeforeFirstTurn(w.team and w.team.side)
end

--- The IIS reaction time of watcher `w` with the first-turn penalty, and the text for the check line.
function IIS.ReactionTime(w, rc)
	local rt = R.IISReactionTime(IIS.IISWatcher(w), rc)
	local pct = IIS.Config.first_turn
	if type(pct) == "number" and pct > 0 and IIS.BeforeFirstTurn(w) then
		rt = R.FirstTurnReactionTime(rt, pct)
		return rt, string.format("%d (first turn +%d%%)", rt, pct)
	end
	return rt, tostring(rt)
end

-- Percent of the mover's AP that w registers when it sees the mover at pos (Points.cpp:972).
function IIS.RegisteredPercent(w, mover, pos)
	local sight, dark = E.Sight(w, mover, pos)
	return R.IISRegisteredPercent(
		{ level = w:GetLevel(), night_ops = w:HasNightVision() },
		{ distance = E.Dist(w, pos), sight = sight, dark = dark, mover_stealthy = E.Perk(mover, "Stealthy") },
		IIS.RulesConfig())
end

------------------------------------------------------------------------------------------------
-- Who can interrupt

-- Statuses that take a merc out of player control.
local blocking_status = { "Unconscious", "Downed", "Panicked", "Berserk", "Blinded" }

-- The candidate watchers for a mover's checks, collective joiners and IIS registration.
-- Mercs watch an AI mover, and AI units watch a merc.
function IIS.Watchers(mover)
	if IIS.IsPlayerSide(mover) then
		return E.AIUnits()
	end
	return E.PlayerUnits()
end

-- True when w is a merc, which sets the side flag of w in the JA2 Classic duel.
function IIS.IsPlayerSide(w)
	return E.CanControlTeam(w) and true or false
end

-- A watcher whose AP the mover's actions can register (IIS) or who can duel (JA2 Classic).
-- An Unaware or Surprised unit does not know what happens, so it registers nothing and wins nothing.
function IIS.ObserverSkipReason(w, mover)
	if not IsValid(w) or w:IsIncapacitated() then return "incapacitated" end
	if IIS.IsPlayerSide(w) == IIS.IsPlayerSide(mover) then return "same side as mover" end
	if E.IsNeutral(w) then return "neutral" end
	if not w:IsOnEnemySide(mover) then return "not enemies" end
	if E.Status(w, "Unaware") then return "unaware" end
	if E.Status(w, "Surprised") then return "surprised" end
end

-- A watcher that can win an interrupt now.
function IIS.WinSkipReason(w, system)
	for _, id in ipairs(blocking_status) do
		if E.Status(w, id) then return id end
	end
	if E.Overwatch(w) then return "on Overwatch" end
	if IIS.Config.first_turn == "none" and IIS.BeforeFirstTurn(w) then return "before its team's first turn" end
	local ap = E.APRaw(w)
	local min = R.MinAP(system, E.WalkRaw(), IIS.RulesConfig())
	if ap < min then return "AP below minimum" end
	-- A winner needs the AP for its default attack (TeamTurns.cpp:877).
	local cost = E.AttackCostRaw(w)
	if cost < 0 then return "attack cost unknown" end
	if ap < cost then return "AP below attack cost" end
	if system == "JA2 Classic" then
		if E.Status(w, "Choking") then return "gassed" end
		if E.Status(w, "Suppressed") then return "under fire" end
	end
end

-- The mover checks that are the same for a merc mover and an AI mover.
function IIS.SharedMoverSkipReason(mover)
	if mover.command == "Reposition" or g_AIExecutionController and g_AIExecutionController.reposition then
		return "reposition phase"
	end
	if IsSetpiecePlaying() then return "setpiece" end
	if IISControl.Active() then return "interrupt active" end
end

function IIS.MoverSkipReason(mover, trigger_type, visible_only, return_result)
	local cfg = IIS.Config
	if cfg.system == "Off" then return "interrupt system off" end
	if trigger_type ~= "move" and trigger_type ~= "attack reaction" then return "trigger " .. tostring(trigger_type) end
	-- "any" and "all" come from path previews and trap scans, not from a real action.
	if return_result then return "preview" end
	if visible_only then return "visible_only" end
	if not g_Combat or g_StartingCombat then return "not in combat" end
	if IIS.IsPlayerSide(mover) then
		return IIS.MercMoverSkipReason(mover)
	end
	if not g_AIExecutionController then return "no AI turn" end
	local skip = IIS.SharedMoverSkipReason(mover)
	if skip then return skip end
	if not E.IsAITurnEnemy(mover) then return "mover is not on the AI team that has the turn" end
	if mover.opportunity_attack then return "mover is in an opportunity attack" end
end

-- The rest of MoverSkipReason for a merc mover, whose checks can start an enemy interrupt.
function IIS.MercMoverSkipReason(mover)
	if not IIS.Config.enemy_interrupts then return "enemy interrupts off" end
	local skip = IIS.SharedMoverSkipReason(mover)
	if skip then return skip end
	if not E.IsPlayerTurnMerc(mover) then return "mover is not on the player team that has the turn" end
	if g_AIExecutionController then return "AI controller running" end
end

------------------------------------------------------------------------------------------------
-- Trigger checks

IIS.check_count = IIS.check_count or 0

function IIS.ResetTurnStats()
	IIS.turn_stats = { calls = 0, mover_skips = {}, watcher_skips = {}, checked = 0, triggers = 0, enemy_actions = {}, registered = 0 }
end
IIS.ResetTurnStats()

-- The first dummy is the mover's own tile at the start of a move. Later checks of the same move
-- start at the next step.
local function FirstStep(mover, dummies)
	return E.IsCurrentPos(mover, dummies[1] and dummies[1].pos) and 2 or 1
end

local function IsRunning(mover, dummies, first)
	return mover.stance == "Standing" and #dummies - first + 1 >= 5
end

-- JA2 Classic: each watcher that did not see the mover this turn duels at its first step with line of sight.
function IIS.FindClassicMoveTrigger(mover, dummies, n)
	local stats = IIS.turn_stats
	local first = FirstStep(mover, dummies)
	local running = IsRunning(mover, dummies, first)
	local rows = {}
	local start_target = { pos = mover:GetPos(), stance = mover.stance }
	for _, w in ipairs(IIS.Watchers(mover)) do
		local skip = IIS.ObserverSkipReason(w, mover) or IIS.WinSkipReason(w, "JA2 Classic")
		if not skip and (E.SeesNow(w, mover) or Mem.SeenThisTurn(w, mover)) then
			skip = "saw mover this turn"
		end
		if not skip and E.WatcherSeesStep(w, mover, start_target) then
			skip = "has LOS at the mover's tile"
		end
		if skip then
			Count(stats.watcher_skips, skip)
			Debug("  check #%d watcher %s skipped: %s", n, Name(w), skip)
		else
			stats.checked = stats.checked + 1
			local row = { unit = w }
			for i = first, #dummies do
				if E.WatcherSeesStep(w, mover, dummies[i]) then
					row.first_los = i
					break
				end
			end
			if row.first_los then
				local dummy = dummies[row.first_los]
				local d = E.DistTiles(w, dummy.pos)
				local _, w_dark = E.Sight(w, mover, dummy.pos)
				local _, m_dark = E.Sight(mover, w)
				local max_visible = E.MaxSightTiles()
				local wp = R.ClassicPoints(
					IIS.ClassicSoldier(w, { is_player = IIS.IsPlayerSide(w), saw_before = Mem.SeenBefore(w, mover),
						team_knows = E.TeamSees(w.team, mover) }),
					{ passive = true, distance = d, max_visible = max_visible, dark = w_dark, other_saw_me = Mem.SeenBefore(mover, w) })
				local mp = R.ClassicPoints(
					IIS.ClassicSoldier(mover, { is_player = IIS.IsPlayerSide(mover), stance = dummy.stance or mover.stance, running = running,
						saw_before = Mem.SeenBefore(mover, w), team_knows = E.TeamSees(mover.team, w) }),
					{ passive = false, distance = d, max_visible = max_visible, dark = m_dark, other_saw_me = Mem.SeenBefore(w, mover) })
				local m_sees_w = E.MoverSeesWatcher(mover, dummy, w)
				row.won, row.margin, row.how = R.ClassicDuel(wp, mp, true, m_sees_w)
				row.detail = string.format("step %d dist %d: %d vs %d%s -> %s (%s)", row.first_los, d, wp, mp,
					m_sees_w and "" or ", mover does not see it", row.won and "WIN" or "lose", row.how)
			else
				row.detail = "no LOS on the path"
			end
			Debug("  check #%d watcher %s: %s", n, Name(w), row.detail)
			rows[#rows + 1] = row
		end
	end
	local idx, winners = R.FindClassicTrigger(rows)
	return idx, winners, rows
end

-- IIS: each watcher registers part of the AP of each step on which it sees the mover. It wins at
-- the first step where its counter reaches its reaction time.
function IIS.FindIISMoveTrigger(mover, dummies, n)
	local stats = IIS.turn_stats
	local rc = IIS.RulesConfig()
	local first = FirstStep(mover, dummies)
	local rows = {}
	for _, w in ipairs(IIS.Watchers(mover)) do
		local skip = IIS.ObserverSkipReason(w, mover)
		if skip then
			Count(stats.watcher_skips, skip)
			Debug("  check #%d watcher %s skipped: %s", n, Name(w), skip)
		else
			local win_skip = IIS.WinSkipReason(w, "IIS")
			local row = { unit = w, counter = Mem.Counter(w, mover), los = {}, adds = {}, win_skip = win_skip }
			if win_skip then
				row.rt, row.rt_text = math.huge, "-"
			else
				row.rt, row.rt_text = IIS.ReactionTime(w, rc)
			end
			for i = first, #dummies do
				local dummy = dummies[i]
				if E.WatcherSeesStep(w, mover, dummy) then
					row.los[i] = true
					local pct = IIS.RegisteredPercent(w, mover, dummy.pos)
					row.adds[i] = R.IISRegisteredAP(R.To113AP(E.StepRaw(dummy.stance or mover.stance)), pct)
				end
			end
			stats.checked = stats.checked + 1
			rows[#rows + 1] = row
		end
	end
	local idx, winners = R.FindIISTrigger(rows, first, #dummies)
	for _, row in ipairs(rows) do
		local steps = 0
		for _ in pairs(row.los) do
			steps = steps + 1
		end
		row.detail = string.format("counter %d + %d over %d seen steps, reaction time %s%s", row.counter,
			row.cum[#dummies] or 0, steps, row.rt_text, row.win_skip and (" (cannot win: " .. row.win_skip .. ")") or "")
		Debug("  check #%d watcher %s: %s", n, Name(row.unit), row.detail)
	end
	-- CombatGoto removes passed steps from its dummy list, so the plan keeps their positions.
	local plan = { steps = {}, first = first, rows = {} }
	for i, d in ipairs(dummies) do
		plan.steps[i] = d.pos
	end
	for i, row in ipairs(rows) do
		plan.rows[i] = { unit = row.unit, cum = row.cum }
	end
	return idx, winners, rows, plan
end

-- JA2 Classic after an attack: a target that did not see the attacker duels it (NoticeUnseenAttacker,
-- opplist.cpp:7386). IIS after an attack: every watcher with a full counter that sees the attacker
-- or was attacked wins (AFTERSHOT_INTERRUPT).
function IIS.FindAttackTrigger(mover, n)
	local system = IIS.Config.system
	local stats = IIS.turn_stats
	local targets = IIS.attack_targets[mover] or {}
	local rows = {}
	for _, w in ipairs(IIS.Watchers(mover)) do
		local skip = IIS.ObserverSkipReason(w, mover) or IIS.WinSkipReason(w, system)
		local targeted = targets[w] or false
		if skip then
			Count(stats.watcher_skips, skip)
			Debug("  check #%d watcher %s skipped: %s", n, Name(w), skip)
		elseif system == "JA2 Classic" then
			if not targeted then
				Debug("  check #%d watcher %s: not attacked", n, Name(w))
			elseif E.SeesNow(w, mover) then
				Debug("  check #%d watcher %s: saw the attacker", n, Name(w))
			else
				stats.checked = stats.checked + 1
				local d = E.DistTiles(w, mover:GetPos())
				local max_visible = E.MaxSightTiles()
				local wp = R.ClassicPoints(
					IIS.ClassicSoldier(w, { is_player = IIS.IsPlayerSide(w), saw_before = Mem.SeenBefore(w, mover),
						team_knows = E.TeamSees(w.team, mover) }),
					{ passive = true, distance = d, max_visible = max_visible, other_saw_me = true })
				local mp = R.ClassicPoints(
					IIS.ClassicSoldier(mover, { is_player = IIS.IsPlayerSide(mover), saw_before = true, team_knows = true }),
					{ passive = false, distance = d, max_visible = max_visible, other_saw_me = Mem.SeenBefore(w, mover) })
				local won, margin, how = R.ClassicDuel(wp, mp, true, true)
				local row = { unit = w, won = won, margin = margin, how = how,
					detail = string.format("unseen attacker, dist %d: %d vs %d -> %s", d, wp, mp, won and "WIN" or "lose") }
				Debug("  check #%d watcher %s: %s", n, Name(w), row.detail)
				rows[#rows + 1] = row
			end
		else
			stats.checked = stats.checked + 1
			local row = { unit = w, counter = Mem.Counter(w, mover), sees = E.SeesNow(w, mover) or targeted }
			row.rt, row.rt_text = IIS.ReactionTime(w, IIS.RulesConfig())
			row.detail = string.format("counter %d, reaction time %s, %s", row.counter, row.rt_text,
				row.sees and (targeted and "attacked" or "sees attacker") or "does not see attacker")
			Debug("  check #%d watcher %s: %s", n, Name(w), row.detail)
			rows[#rows + 1] = row
		end
	end
	local winners
	if system == "JA2 Classic" then
		winners = {}
		for _, row in ipairs(rows) do
			if row.won then
				winners[#winners + 1] = row
			end
		end
		R.OrderWinners(winners)
	else
		winners = R.FindIISNow(rows)
	end
	return winners, rows
end

local function RowList(rows)
	local parts = {}
	for i, row in ipairs(rows) do
		parts[i] = string.format("%s ap=%s [%s]", Name(row.unit), AP(row.unit), row.detail or "")
	end
	return table.concat(parts, "; ")
end

-- True when `unit` is an interrupter of the active Enemy interrupt.
local function IsEnemyInterrupter(unit)
	local it = IISControl.Active()
	return it and it:IsEnemy() and it:IsInterrupter(unit) or false
end

-- IIS: the move plan of an Enemy interrupt's interrupter registers the AP of each step with the mercs
-- that see it. Its winners start nothing, because interrupts do not nest before counter-interrupts (#16).
local function PlanInterrupterMove(mover, dummies, n)
	IIS.LogCommit(Mem.PlanMove(mover, nil, mover:GetPos()), "next check", mover)
	local _, _, _, plan = IIS.FindIISMoveTrigger(mover, dummies, n)
	Mem.PlanMove(mover, plan)
end

-- Adds a "iis" entry to the vanilla interrupt list when a trigger is found, or an "iis_enemy" entry
-- when the mover is a merc.
function IIS.AddTrigger(mover, trigger_type, dummies, visible_only, return_result, interrupts, provoke_idx)
	local stats = IIS.turn_stats
	stats.calls = stats.calls + 1
	local skip = IIS.MoverSkipReason(mover, trigger_type, visible_only, return_result)
	if not skip and trigger_type == "move" and #(dummies or {}) < 2 then
		skip = "path shorter than 2 steps"
	end
	if skip then
		Count(stats.mover_skips, skip)
		if skip == "interrupt active" and trigger_type == "move" and IIS.Config.system == "IIS" and #(dummies or {}) >= 2
			and E.InCommandThread(mover) and IsEnemyInterrupter(mover) then
			PlanInterrupterMove(mover, dummies, IIS.check_count)
		end
		if trigger_type == "attack reaction" and not return_result then
			Info("after-attack check by %s skipped: %s", Name(mover), skip)
		end
		return interrupts, provoke_idx
	end

	IIS.check_count = IIS.check_count + 1
	local n = IIS.check_count
	local system = IIS.Config.system
	local real = E.InCommandThread(mover)
	Debug("check #%d %s %s mover=%s cmd=%s steps=%d real=%s vanilla_idx=%s", n, system, trigger_type, Name(mover),
		tostring(mover.command), #(dummies or {}), tostring(real), tostring(provoke_idx))

	local idx, winners, rows, plan
	if trigger_type == "move" then
		if system == "JA2 Classic" then
			idx, winners, rows = IIS.FindClassicMoveTrigger(mover, dummies, n)
		else
			-- After a vanilla interrupt earlier on the path, CombatGoto checks the rest of the path.
			-- The old plan commits the steps that the mover walked, so this check reads them.
			if real then
				IIS.LogCommit(Mem.PlanMove(mover, nil, mover:GetPos()), "next check", mover)
			end
			idx, winners, rows, plan = IIS.FindIISMoveTrigger(mover, dummies, n)
			if real then
				Mem.PlanMove(mover, plan)
			end
		end
	else
		winners, rows = IIS.FindAttackTrigger(mover, n)
		idx = #winners > 0 and #dummies or nil
	end
	if not idx then
		if trigger_type ~= "move" then
			Info("check #%d %s after attack by %s: no winner: %s", n, system, Name(mover), #rows > 0 and RowList(rows) or "(no watcher)")
		end
		return interrupts, provoke_idx
	end

	stats.triggers = stats.triggers + 1
	local winner_units = {}
	for i, row in ipairs(winners) do
		winner_units[i] = row.unit
	end
	local where = trigger_type == "move"
		and string.format("step %d/%d pos=%s", idx, #dummies, tostring(dummies[idx].pos))
		or "after its attack"
	local is_enemy_interrupt = IIS.IsPlayerSide(mover)
	local info = { kind = trigger_type == "move" and "move" or "attack", system = system, mercs = winner_units,
		winners = winners, rows = rows, step = idx, check = n, where = where, enemy = is_enemy_interrupt }
	local entry = { is_enemy_interrupt and "iis_enemy" or "iis", winner_units[1], info, dummies[idx] }

	if interrupts and provoke_idx < idx then
		Info("check #%d %s mover=%s: %d winner(s) at %s, but a vanilla interrupt (%s) comes first at step %d. Ours waits for the next check.",
			n, system, Name(mover), #winner_units, where, tostring(interrupts[1][1]), provoke_idx)
		return interrupts, provoke_idx
	end
	if real then
		Info("check #%d %s TRIGGER mover=%s at %s: %s", n, system, Name(mover), where, RowList(winners))
	else
		-- AIExecutionController:SelectPlayingUnits runs the same check to group its units.
		Info("check #%d %s trigger in an AI planning check, mover=%s at %s: %s", n, system, Name(mover), where, NameList(winner_units))
	end
	-- The provoke-list wrapper starts an Enemy interrupt after the vanilla entries (Control.lua).
	if interrupts and provoke_idx == idx and is_enemy_interrupt then
		Info("check #%d   same step as vanilla %s, vanilla runs first", n, tostring(interrupts[1][1]))
		interrupts[#interrupts + 1] = entry
		return interrupts, provoke_idx
	end
	if interrupts and provoke_idx == idx then
		table.insert(interrupts, 1, entry)
		Info("check #%d   same step as vanilla %s, ours runs first", n, tostring(interrupts[2][1]))
		return interrupts, provoke_idx
	end
	if interrupts then
		Info("check #%d   vanilla interrupt %s at later step %d is dropped for now. The game checks again after ours.", n, tostring(interrupts[1][1]), provoke_idx)
	end
	return { entry }, idx
end

-- IIS collective interrupts (Soldier Control.cpp:24960): teammates of an original winner within 5 tiles of it
-- join by chance. This holds for merc winners and enemy winners.
local function AddCollective(st_winners, mover, n)
	local rc = IIS.RulesConfig()
	local originals = {}
	for i, m in ipairs(st_winners) do
		originals[i] = m
	end
	local joined = {}
	for _, leader in ipairs(originals) do
		for _, mate in ipairs(IIS.Watchers(mover)) do
			local skip = table.find(st_winners, mate) and "interrupter"
				or IIS.ObserverSkipReason(mate, mover) or IIS.WinSkipReason(mate, "IIS")
			if not skip and mate.team ~= leader.team then
				skip = "other team"
			end
			if not skip then
				local dist = E.DistTiles(leader, mate:GetPos())
				if dist > rc.collective_radius then
					skip = string.format("%d tiles away (max %d)", dist, rc.collective_radius)
				end
			end
			if skip then
				if skip ~= "interrupter" then
					Info("INT #%d collective: %s -> %s skipped: %s", n, Name(leader), Name(mate), skip)
				end
			else
				local chance = R.CollectiveChance(
					{ leadership = leader:GetProperty("Leadership"), level = leader:GetLevel() },
					{ level = mate:GetLevel(), agility = mate:GetProperty("Agility"), wisdom = mate:GetProperty("Wisdom") })
				local roll = E.Rand(100)
				local ok = roll < chance
				Info("INT #%d collective: %s -> %s chance=%d roll=%d %s", n, Name(leader), Name(mate), chance, roll, ok and "JOINS" or "no")
				if ok then
					st_winners[#st_winners + 1] = mate
					joined[#joined + 1] = mate
				end
			end
		end
	end
	return joined
end

--- The IISControl handler for "iis" and "iis_enemy" entries. Returns the interrupt request for the
-- winners of the check that can still act and the collective joiners, or nil for an entry from an
-- older version or when no winner can act. An "iis_enemy" entry gives an Enemy interrupt, which
-- always stops a merc that moves.
-- It calls IISMemory.Fired for the interrupters and logs the commit. `n` is the interrupt number
-- for the collective log lines.
function IIS.InterruptRequest(mover, entry, n)
	local cfg = IIS.Config
	local info, dummy = entry[3], entry[4]
	if type(info) ~= "table" or not info.mercs then
		Info("interrupt skipped: bad entry from an older version")
		return
	end
	local winners = {}
	for _, m in ipairs(info.mercs) do
		if IsValid(m) and not m:IsIncapacitated() and not IIS.WinSkipReason(m, info.system) then
			winners[#winners + 1] = m
		else
			Info("interrupt: winner %s can no longer act, dropped", Name(m))
		end
	end
	if #winners == 0 then
		Info("interrupt skipped: no winner of check #%d can act", info.check or 0)
		return
	end

	-- AddCollective appends the joiners after the winners.
	local interrupters = {}
	for i, m in ipairs(winners) do
		interrupters[i] = m
	end
	local joined = {}
	if info.system == "IIS" and cfg.collective then
		IIS.SafeCall(nil, "collective", function()
			joined = AddCollective(interrupters, mover, n)
		end)
	end
	IIS.SafeCall(nil, "IIS memory", function()
		local here = info.kind == "move" and dummy and dummy.pos or nil
		IIS.LogCommit(Mem.Fired(mover, interrupters, here), "interrupt #" .. n, mover)
	end)

	local notes = {}
	for _, m in ipairs(joined) do
		notes[m] = " (collective)"
	end
	return {
		interrupters = interrupters,
		dummy = dummy,
		enemy = info.enemy or false,
		stop = info.kind == "move" and (info.enemy or cfg.after_interrupt == "stop"),
		label = info.system .. (info.enemy and " enemy " or " ") .. info.kind,
		where = info.where,
		notes = notes,
		aim_limit = cfg.interrupt_aim_limit,
	}
end

-- Control.lua loads after this file and defines IISControl.Handle. The game sends ModsReloaded
-- after it runs the code files of all mods.
function OnMsg.ModsReloaded()
	IISControl.Handle("iis", IIS.InterruptRequest)
	IISControl.Handle("iis_enemy", IIS.InterruptRequest)
end

local orig_CheckProvokeOpportunityAttacks = Unit.CheckProvokeOpportunityAttacks
function Unit:CheckProvokeOpportunityAttacks(action, trigger_type, target_dummies_all, visible_only, return_result, ...)
	-- After an interrupt with after_interrupt == "stop", the mover walks no further, so its
	-- remaining path must not get new interrupts (IISControl.StopMover).
	if IISControl.IsStopped(self) and trigger_type == "move" and not return_result then
		return
	end
	local interrupts, provoke_idx = orig_CheckProvokeOpportunityAttacks(self, action, trigger_type, target_dummies_all, visible_only, return_result, ...)
	-- This runs in the enemy's command thread. An error here would end the enemy's command.
	local ok, a, b = pcall(IIS.AddTrigger, self, trigger_type, target_dummies_all, visible_only, return_result, interrupts, provoke_idx)
	if not ok then
		Error("check failed for %s: %s", Name(self), tostring(a))
		return interrupts, provoke_idx
	end
	return a, b
end

------------------------------------------------------------------------------------------------
-- Events

IIS.attack_targets = IIS.attack_targets or {}

local attack_action_types = { ["Melee Attack"] = true, ["Ranged Attack"] = true }

local function IsAttackAction(action_id)
	local action = CombatActions[action_id]
	return action and attack_action_types[action.ActionType] or false
end

-- IIS: a seen enemy's action registers part of its AP with each watcher (Points.cpp:947).
-- Moves register per step in the move check instead.
function IIS.RegisterAction(unit, action_id, ap)
	local ap113 = R.To113AP(ap)
	local is_attack = IsAttackAction(action_id)
	local parts = {}
	for _, w in ipairs(IIS.Watchers(unit)) do
		if not IIS.ObserverSkipReason(w, unit) and E.SeesNow(w, unit) then
			local pct = IIS.RegisteredPercent(w, unit, unit:GetPos())
			if is_attack then
				pct = R.WeightedAttackPercent(pct, IIS.Config.attack_pct)
			end
			local add = R.IISRegisteredAP(ap113, pct)
			parts[#parts + 1] = string.format("%s+%d(%d%%)=%d", Name(w), add, pct, Mem.Register(w, unit, add))
		end
	end
	if #parts > 0 then
		IIS.turn_stats.registered = IIS.turn_stats.registered + 1
		Debug("IIS register %s by %s cost=%d 1.13 AP (%s AP): %s", tostring(action_id), Name(unit), ap113,
			FormatAP(ap), table.concat(parts, " "))
	end
end

local function StatusList(unit)
	local names = {}
	for _, effect in ipairs(unit.StatusEffects or empty_table) do
		names[#names + 1] = tostring(effect.class)
	end
	return #names > 0 and table.concat(names, ",") or "(none)"
end
IIS.StatusList = StatusList

local function IsTracedEnemy(unit)
	return g_Combat and IsKindOf(unit, "Unit") and unit.team and not E.CanControlTeam(unit)
end

-- True when unit is an AI unit whose actions register AP with the mercs: an enemy in its AI turn,
-- or an interrupter of an Enemy interrupt.
local function AIActionRegisters(unit)
	if not g_AIExecutionController then return false end
	local it = IISControl.Active()
	if it and it:IsEnemy() then
		return IsEnemyInterrupter(unit)
	end
	return E.IsAITurnEnemy(unit) and true or false
end

local function RegisterActionLogged(unit, action_id, ap)
	local ok, err = pcall(IIS.RegisterAction, unit, action_id, ap)
	if not ok then
		Error("RegisterAction failed: %s", tostring(err))
	end
end

-- A merc's action in its own turn registers AP with the enemies that see it (IIS).
local function RegisterMercAction(action_id, unit, ap)
	if IIS.Config.system ~= "IIS" or not IIS.Config.enemy_interrupts then return end
	if action_id == "Move" or (ap or 0) <= 0 or IISControl.Active() or not E.IsPlayerTurnMerc(unit) then return end
	RegisterActionLogged(unit, action_id, ap)
end

function OnMsg.RunCombatAction(action_id, unit, ap)
	if not g_Combat or not IsValid(unit) or not unit.team then return end
	IIS.attack_targets[unit] = nil
	if E.CanControlTeam(unit) then
		RegisterMercAction(action_id, unit, ap)
		return
	end
	Count(IIS.turn_stats.enemy_actions, unit)
	local behavior = unit.ai_context and unit.ai_context.behavior
	Debug("enemy action %s unit=%s cost=%s ap_left=%s pos=%s behavior=%s status=%s",
		tostring(action_id), Name(unit), FormatAP(ap), AP(unit), Pos(unit),
		tostring(behavior and (behavior.id or behavior.class)), StatusList(unit))
	if IIS.Config.system == "IIS" and action_id ~= "Move" and (ap or 0) > 0 and AIActionRegisters(unit) then
		RegisterActionLogged(unit, action_id, ap)
	end
end

function OnMsg.Attack(action, results, attack_args, combat_starting, attacker, target)
	if not g_Combat or not IsKindOf(attacker, "Unit") or not attacker.team then return end
	local set = IIS.attack_targets[attacker] or {}
	IIS.attack_targets[attacker] = set
	if IsKindOf(target, "Unit") then
		set[target] = true
	end
	for _, obj in ipairs(results and results.hit_objs or empty_table) do
		if IsKindOf(obj, "Unit") then
			set[obj] = true
		end
	end
	local hit = {}
	for u in pairs(set) do
		hit[#hit + 1] = u
	end
	Debug("enemy attack resolved: %s by %s target=%s units=%s cmd=%s t=%d", tostring(action and action.id), Name(attacker),
		IsKindOf(target, "Unit") and Name(target) or tostring(target), NameList(hit), tostring(attacker.command), GameTime())
end

-- Logs the start and the end of each enemy ExecFirearmAttacks. A start without an end means that
-- the attacker's command ended inside the attack, before the after-attack check.
function IIS.HookAttackTrace()
	if Unit.ExecFirearmAttacks == IIS.exec_hook then return end
	local orig = Unit.ExecFirearmAttacks
	-- GBO 4 replaces ExecFirearmAttacks and can load after this mod, so UI.lua calls this on ModsReloaded.
	IIS.exec_hook = function(self, action, cost_ap, attack_args, results, ...)
		local traced = IsTracedEnemy(self)
		if traced then
			Debug("enemy attack exec begin: %s by %s cost=%s ap=%s cmd=%s t=%d", tostring(action and action.id), Name(self),
				FormatAP(cost_ap), AP(self), tostring(self.command), GameTime())
		end
		local r = pack_params(orig(self, action, cost_ap, attack_args, results, ...))
		if traced then
			Debug("enemy attack exec end: %s by %s ap=%s cmd=%s t=%d", tostring(action and action.id), Name(self), AP(self),
				tostring(self.command), GameTime())
		end
		return unpack_params(r)
	end
	Unit.ExecFirearmAttacks = IIS.exec_hook
end

function OnMsg.CombatActionEnd(unit)
	if IsTracedEnemy(unit) then
		Debug("enemy action ended: %s ap=%s cmd=%s t=%d", Name(unit), AP(unit), tostring(unit.command), GameTime())
	end
end

function IIS.LogLoadedMods()
	local parts = {}
	for _, mod in ipairs(rawget(_G, "ModsLoaded") or empty_table) do
		local ok, version = pcall(mod.GetVersionString, mod)
		parts[#parts + 1] = string.format("%s (%s %s)", tostring(mod.title), tostring(mod.id), ok and tostring(version) or "?")
	end
	Always("mods loaded: %s", #parts > 0 and table.concat(parts, "; ") or "(none)")
end

function OnMsg.UnitMovementDone(unit)
	local ok, err = pcall(function()
		IIS.LogCommit(Mem.MoveDone(unit, unit:GetPos()), "move done", unit)
	end)
	if not ok then
		Error("move commit failed: %s", tostring(err))
	end
end

function IIS.HookStatus()
	return string.format("check_hook=%s provoke_hook=%s exec_trace=%s aim_hook=%s",
		Unit.CheckProvokeOpportunityAttacks == IIS.check_hook and "ours" or "REPLACED",
		Unit.ProvokeOpportunityAttacksFromList == IIS.provoke_hook and "ours" or "REPLACED",
		not IIS.exec_hook and "off" or Unit.ExecFirearmAttacks == IIS.exec_hook and "ours" or "REPLACED",
		not IIS.aim_hook and "off" or Unit.GetBaseAimLevelRange == IIS.aim_hook and "ours" or "REPLACED")
end

local function ResetCombatState(why)
	Mem.Clear()
	IIS.attack_targets = {}
	Info("combat state reset (%s)", why)
end

-- On a load, dynamic_data is the saved combat (Combat.lua:313), and gv_IIS already holds the saved
-- counters and seen marks. The save does not hold the check and interrupt counts, so they start at 0
-- after a load too.
function OnMsg.CombatStart(dynamic_data)
	IIS.check_count = 0
	IISControl.ResetInterruptCount()
	if dynamic_data then
		Info("combat state kept (CombatStart from a load)")
	else
		ResetCombatState("CombatStart")
	end
	Info("CombatStart system=%s %s", IIS.Config.system, IIS.HookStatus())
end

function OnMsg.CombatEnd()
	Info("CombatEnd: checks=%d interrupts=%d", IIS.check_count, IISControl.InterruptCount())
	ResetCombatState("CombatEnd")
end

-- JA3 sends PreLoadSessionData on each load, after the GameVars get their saved values and before
-- the map loads (GameSession.lua:602). It does not send LoadGame.
function OnMsg.PreLoadSessionData()
	Mem.Loaded()
	IIS.attack_targets = {}
	Info("load: move plans dropped, system=%s %s", IIS.Config.system, IIS.HookStatus())
end

function OnMsg.TurnStart(team_idx)
	IIS.ResetTurnStats()
	local team = g_Teams and g_Teams[team_idx]
	if team then
		Mem.TurnStart(team.units)
		Mem.TeamTurnStarted(team.side)
	end
	Info("TurnStart team=%s side=%s control=%s system=%s %s", tostring(team_idx), tostring(team and team.side),
		tostring(team and team.control), IIS.Config.system, IIS.HookStatus())
	if team and team.control ~= "UI" then
		local parts = {}
		for _, u in ipairs(team.units or empty_table) do
			if IsValid(u) and not u:IsDead() then
				parts[#parts + 1] = string.format("%s=%s/%s", Name(u), AP(u), FormatAP(E.MaxAPRaw(u)))
			end
		end
		Info("  AP/max AP at turn start: %s", #parts > 0 and table.concat(parts, ", ") or "(none)")
	end
end

function OnMsg.TurnEnded(team_idx)
	local stats = IIS.turn_stats
	Info("TurnEnded team=%s: hook calls=%d, triggers=%d, watchers checked=%d, IIS registrations=%d", tostring(team_idx),
		stats.calls, stats.triggers, stats.checked, stats.registered)
	Debug("  mover skips: %s", CountsToString(stats.mover_skips))
	Debug("  watcher skips: %s", CountsToString(stats.watcher_skips))
	local team = g_Teams and g_Teams[team_idx]
	if team and team.control ~= "UI" then
		local parts = {}
		for _, u in ipairs(team.units or empty_table) do
			if IsValid(u) and not u:IsDead() then
				parts[#parts + 1] = string.format("%s=%d", Name(u), stats.enemy_actions[u] or 0)
			end
		end
		Debug("  actions per living unit: %s", #parts > 0 and table.concat(parts, ", ") or "(none)")
		local rows = {}
		for i, c in ipairs(Mem.Counters()) do
			rows[i] = string.format("%s<-%s=%d", tostring(c.watcher), tostring(c.mover), c.counter)
		end
		Info("  IIS counters at turn end: %s", #rows > 0 and table.concat(rows, " ") or "(none)")
	end
end

function OnMsg.ApplyModOptions(mod_id)
	if mod_id ~= rawget(_G, "CurrentModId") then return end
	ApplyOptions()
	IIS.LogConfig("mod options applied")
end

function IIS.LogConfig(why)
	local c = IIS.Config
	Always("%s: system=%s collective=%s enemy_interrupts=%s after_interrupt=%s reaction_time=%s first_turn=%s basic_pct=%s attack_pct=%s moving_target_penalty=%s log_level=%s ios=%s ios_actions=%s ios_aim_limit=%s interrupt_aim_limit=%s ios_free_aim=%s ios_full_aim=%s",
		why, c.system, tostring(c.collective), tostring(c.enemy_interrupts), c.after_interrupt, tostring(c.reaction_time), tostring(c.first_turn), tostring(c.basic_pct),
		tostring(c.attack_pct),
		tostring(c.moving_target_penalty),
		c.log_level, tostring(c.ios), c.ios_actions, tostring(c.ios_aim_limit), tostring(c.interrupt_aim_limit),
		tostring(c.ios_free_aim), tostring(c.ios_full_aim))
end

IIS.check_hook = Unit.CheckProvokeOpportunityAttacks
IIS.LogConfig("loaded " .. IIS.version)
