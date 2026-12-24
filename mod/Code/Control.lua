-- Improved Interrupt System: runs an interrupt. The wrapper of
-- Unit:ProvokeOpportunityAttacksFromList passes the entries to the handler of their entry type, and
-- the frozen enemy's command thread waits in it while the interrupters take orders. End Turn
-- (Enter) ends the interrupt. The overrides at the end of the file change behavior only while an
-- interrupt is active.

local R = IISRules
local E = IIS.E
local Error, Info, Debug, Always = IIS.Error, IIS.Info, IIS.Debug, IIS.Always
local Name, AP, Pos, NameList = IIS.Name, IIS.AP, IIS.Pos, IIS.NameList

IISControl = {}

local active = false
local interrupt_count = 0

--- Returns the active interrupt, or false when no interrupt is active.
function IISControl.Active()
	return active
end

-- The active interrupt when it is a Player interrupt, or false. Only during it do the overrides let
-- the merc interrupters take orders and start actions in the enemy turn.
local function PlayerInterrupt()
	return active and not active:IsEnemy() and active or false
end

--- Returns the number of the last interrupt that started since the last CombatStart, or 0 before the
-- first one.
function IISControl.InterruptCount()
	return interrupt_count
end

--- Returns true when StopMover stopped `unit` in its current command.
-- The stopped mark holds the command thread of the stopped move, so it means nothing once the
-- command changes.
function IISControl.IsStopped(unit)
	return unit.iis_stopped ~= nil and unit.iis_stopped == unit.command_thread
end

local sleep, can_yield

--- Sets the engine functions that the interrupt calls.
-- `sleep(ms)` waits for `ms` of game time in the mover's command thread, and `can_yield()` is true
-- when the current thread can wait.
function IISControl.Setup(o)
	sleep, can_yield = o.sleep, o.can_yield
end

-- The engine state that the last interrupt took and EndInterrupt gives back, the counters for its
-- END log line, the handler's request, and the IDs of the actions that each interrupter started.
-- IISControl.Activate replaces them at the start of each interrupt.
local taken, counters, request, started

--- Returns the handler's request of the active interrupt, or nil when no interrupt is active.
function IISControl.Request()
	return active and request or nil
end

--- Makes `it` the active interrupt and returns two new tables for it: the engine state that the
-- takeover list takes, and the counters for the END log line.
-- `dummy` is the step of the mover's path where the interrupt caught it, or nil. `req` is the
-- handler's request, or nil. `ap_before` holds the raw AP that each granted interrupter had before
-- its grant, or is nil when no interrupter has a grant.
function IISControl.Activate(it, dummy, req, ap_before)
	taken = { dummy = dummy, ap_before = ap_before or {} }
	counters = { start_time = GameTime(), start_ap = {}, forced = {} }
	request = req or empty_table
	started = {}
	for _, m in ipairs(it:Interrupters()) do
		counters.start_ap[m] = E.APRaw(m)
	end
	active = it
	return taken, counters
end

-- Writes ActionPoints directly, because Unit:GainAP does nothing for a unit on Overwatch.
local function SetAP(u, raw)
	u.ActionPoints = raw + (u.free_move_ap or 0)
	ObjModified(u)
end

local function Forced(what)
	counters.forced[what] = (counters.forced[what] or 0) + 1
end

-- An error in code that runs in the frozen enemy's command thread ends the enemy's command, so
-- everything that is not the wait itself runs under pcall.
local function SafeCall(it, what, f, ...)
	local ok, err = pcall(f, ...)
	if not ok then
		Error("INT #%s %s failed: %s", it and tostring(it:Number()) or "-", what, tostring(err))
	end
	return ok, err
end
IIS.SafeCall = SafeCall

local function RunningStateSnapshot()
	local parts = {}
	for u, state in pairs(CombatActions_RunningState or empty_table) do
		parts[#parts + 1] = string.format("%s=%s", Name(u), tostring(state))
	end
	table.sort(parts)
	return string.format("running={%s} waiting=%d", table.concat(parts, " "), #(CombatActions_Waiting or empty_table))
end
IIS.RunningStateSnapshot = RunningStateSnapshot

local function CameraLockReasons()
	local reasons = {}
	for reason in pairs(s_CameraMoveLockReasons or empty_table) do
		reasons[#reasons + 1] = reason
	end
	return reasons
end

local function ReasonsToString(reasons)
	local parts = {}
	for i, r in ipairs(reasons) do
		parts[i] = type(r) == "table" and tostring(r.class or r) or tostring(r)
	end
	return #parts > 0 and table.concat(parts, ",") or "(none)"
end

local function UIState(it)
	local mover = it:Mover()
	return string.format("selected=%s igi=%s mover_visible=%s camera_locks=%s",
		Name(SelectedObj), tostring(GetInGameInterfaceMode()),
		tostring(IsValid(mover) and it:Top().team and HasVisibilityTo(it:Top().team, mover)),
		ReasonsToString(CameraLockReasons()))
end
IIS.UIState = UIState

-- The mod environment blocks the debug library in release builds. GBO 4's notes say that the
-- identifier spelled d-b-g must not appear in mod code, so the local has another name.
local function ThreadStackLines(thread, max_frames)
	local trace_lib = rawget(_G, "debug")
	if not trace_lib or not trace_lib.getinfo then return { "(debug library not available in the mod environment)" } end
	if not thread then return { "(no thread)" } end
	local lines = {}
	for level = 0, max_frames or 20 do
		local ok, info = pcall(trace_lib.getinfo, thread, level, "Sln")
		if not ok or not info then break end
		lines[#lines + 1] = string.format("%s(%s) %s", tostring(info.short_src), tostring(info.currentline), tostring(info.name or "?"))
	end
	if #lines == 0 then lines[1] = "(empty stack, status " .. tostring(GetThreadStatus(thread)) .. ")" end
	return lines
end

local function RunsActionOrCommand(m)
	return HasCombatActionInProgress(m) or not m:IsIdleCommand()
end

IISInterrupt.Setup{
	now = function() return GameTime() end,
	in_combat = function() return not not g_Combat end,
	alive = function(u) return IsValid(u) and not u:IsDead() end,
	can_act = function(u) return IsValid(u) and not u:IsIncapacitated() end,
	busy = RunsActionOrCommand,
	ap_raw = function(u) return E.APRaw(u) end,
	walk_ap = function() return E.WalkRaw() end,
}

IISControl.Setup{
	sleep = function(ms) return Sleep(ms) end,
	can_yield = function() return CanYield() end,
}

function IIS.DumpStuck(it, why)
	local n, mover = it:Number(), it:Mover()
	Error("INT #%d STUCK? %s: mover cmd=%s interrupted=%s pain_thread=%s | %s", n, why,
		tostring(mover.command), tostring(mover.interrupted), tostring((IsValidThread(mover.pain_thread))), RunningStateSnapshot())
	for _, m in ipairs(it:Interrupters()) do
		if it:CanAct(m) and RunsActionOrCommand(m) then
			Error("INT #%d   merc %s cmd=%s idle=%s running=%s, command thread stack:", n, Name(m), tostring(m.command),
				tostring((m:IsIdleCommand())), tostring(CombatActions_RunningState[m]))
			for _, line in ipairs(ThreadStackLines(m.command_thread)) do
				Error("INT #%d     %s", n, line)
			end
		end
	end
end

------------------------------------------------------------------------------------------------
-- Engine takeover

-- AIExecutionTrackUnits and AICinematicCombatCamera move the camera every 50 ms from these fields.
local ai_camera_fields = { "tracked_pois", "group_to_follow", "track_group", "cinematic_combat_camera" }

local function FieldToString(v)
	if type(v) == "table" then return "table#" .. #v end
	return tostring(v)
end

-- Each entry takes a piece of engine state when the interrupt begins and gives it back when the
-- interrupt ends. `take(it, state)` and `give(it, state)` keep it in `state`, the table from
-- Activate.
-- The begin runs the list from the top, and the end from the bottom.
local takeover = {
	{
		-- PopDestructor must run in the mover's command thread. OnMsg.DoneMap ends the interrupt from
		-- the thread of the map change, and then the destructor stays until the map deletes the
		-- mover. The engine pops a destructor before it calls it, so the give-back pops only when
		-- the destructor did not run.
		take = function(it, state)
			local mover = it:Mover()
			if not E.InCommandThread(mover) then return end
			mover:PushDestructor(function()
				state.destructor = false
				IISControl.EndInterrupt(it, "mover_command_ended")
			end)
			state.destructor = true
		end,
		give_label = "pop destructor",
		give = function(it, state)
			if not state.destructor then return end
			local mover = it:Mover()
			if not E.InCommandThread(mover) then return end
			state.destructor = false
			mover:PopDestructor()
		end,
	},
	{
		-- CombatGoto points visibility_override at the path end when the enemy was hidden at the start.
		take = function(it, state)
			local mover, dummy = it:Mover(), state.dummy
			state.visibility_override = mover.visibility_override
			state.visibility_taken = true
			if type(dummy) == "table" and dummy.pos and not IsValid(dummy) then
				mover.visibility_override = dummy
			end
			VisibilityUpdate(true)
		end,
		give_label = "restore visibility",
		give = function(it, state)
			if not state.visibility_taken then return end
			local mover = it:Mover()
			if IsValid(mover) then
				mover.visibility_override = state.visibility_override
			end
			VisibilityUpdate(true)
		end,
	},
	{
		take = function(it, state)
			state.camera_locks = CameraLockReasons()
			UnlockCameraMovement(nil, "unlock_all")
		end,
		give_label = "restore camera",
		give = function(it, state)
			for _, lock in ipairs(state.camera_locks or empty_table) do
				LockCameraMovement(lock)
			end
		end,
	},
	{
		take = function(it, state)
			local ctrl = g_AIExecutionController
			if not ctrl then return end
			state.ai_camera_ctrl = ctrl
			state.ai_camera = {}
			local parts = {}
			for _, f in ipairs(ai_camera_fields) do
				state.ai_camera[f] = ctrl[f]
				parts[#parts + 1] = string.format("%s=%s", f, FieldToString(ctrl[f]))
				ctrl[f] = false
			end
			Debug("INT #%d AI camera tracking suspended: %s", it:Number(), table.concat(parts, " "))
		end,
		give_label = "restore camera",
		give = function(it, state)
			local ctrl = state.ai_camera_ctrl
			if not ctrl then return end
			if ctrl ~= g_AIExecutionController then
				Debug("INT #%d AI camera tracking not restored: the AI controller changed", it:Number())
				return
			end
			for _, f in ipairs(ai_camera_fields) do
				ctrl[f] = state.ai_camera[f]
			end
			Debug("INT #%d AI camera tracking restored", it:Number())
		end,
	},
	{
		-- Fast forward applies while is_player_control is false (UpdateFastForwardGameSpeed).
		take = function(it, state)
			state.player_control = g_Combat.is_player_control
			g_Combat:SetPlayerControl(true)
		end,
		give_label = "restore player control",
		give = function(it, state)
			if g_Combat and state.player_control ~= nil then
				g_Combat:SetPlayerControl(state.player_control)
			end
		end,
	},
}

local function TakeEngine(it, state)
	for _, entry in ipairs(takeover) do
		SafeCall(it, "BeginControl", entry.take, it, state)
	end
	-- The selection and the interface mode are not given back.
	SafeCall(it, "BeginControl", function()
		SelectObj(it:Top())
		if GetInGameInterfaceMode() ~= "IModeCombatMovement" then
			SetInGameInterfaceMode("IModeCombatMovement")
		end
	end)
end

local function GiveBackEngine(it, state)
	for i = #takeover, 1, -1 do
		local entry = takeover[i]
		SafeCall(it, entry.give_label, entry.give, it, state)
	end
end

------------------------------------------------------------------------------------------------
-- Interrupt lifecycle

--- Removes the Free Move AP of `u` and returns the raw Free Move AP that it lost.
-- The FreeMove status consumes the AP when it is removed, and the second branch covers Free Move
-- AP without the status.
function IISControl.RemoveFreeMove(u)
	local free = u.free_move_ap or 0
	if free <= 0 then return 0 end
	u:RemoveStatusEffect("FreeMove")
	if (u.free_move_ap or 0) > 0 then
		u:ConsumeAP(u.free_move_ap)
		u.free_move_ap = 0
	end
	ObjModified(u)
	return free
end

local handlers = {}

--- The entry type that the provoke-list wrapper gives to an entry whose handler took it. Vanilla
-- ignores this type, but it still adds the entry to the mover's passed_interrupts.
IISControl.HANDLED = "iis_handled"

--- Sets the handler for the provoke-list entries of type `entry_type`, or removes it when
-- `handler` is nil.
-- The provoke-list wrapper calls `handler(mover, entry, n, entries)` after its own checks pass.
-- `entries` holds all entries of this type on one step (entry[4]) in list order, and `entry` is
-- the first of them. `n` is the number that the interrupt gets if it starts. The handler returns
-- nil to start no interrupt, or a request with these fields:
--   `interrupters`: the units that act, the top interrupter first. The handler takes each entry
--     whose unit (entry[2]) is an interrupter, and the wrapper changes its type to
--     IISControl.HANDLED.
--   `dummy`: the step of the mover's path where the interrupt caught it, or nil
--   `enemy`: true for an Enemy interrupt. The mover is a merc, the vanilla AI plays the
--     interrupters in a new game-time thread, and the interrupt ends when the AI returns or
--     after `enemy_ai_timeout_ms`. The wrapper calls the handler after the vanilla entries.
--   `stop`: true to stop the mover at `dummy` when the interrupt ends, or at its start for an
--     Enemy interrupt
--   `label`, `where`: the text of the BEGIN log line before and after the mover's state
--   `notes`: an optional text for each interrupter, at the end of its interrupter log line
--   `banner`: optional, the banner shows "<banner>: <interrupter names>" in place of "INTERRUPT!"
--   `ap_grants`: an optional raw AP for each interrupter. The interrupter's AP is the grant during
--     the interrupt, and its old AP again after it.
--   `on_end(ap_left, started)`: optional, called at the end with the raw AP that each granted
--     interrupter had left, and the list of the action IDs that each interrupter started, in
--     order. A queued action that never started is not in the list.
--   `action_limits`: an optional `limit(action_id, target)` for each interrupter. The interrupter
--     can start an action only when its limit returns true.
--   `aim_limit`: optional, the percent of its maximum aim level that each interrupter can use
--     (Aim.lua)
--   `free_aim(unit, action, target)`: optional, the number of aim levels that the minimum aim
--     level of each interrupter's shot is at least. These levels cost no AP (Aim.lua).
function IISControl.Handle(entry_type, handler)
	handlers[entry_type] = handler
end

-- Writes the BEGIN log line, with `begin_note` at its end, and a line for each interrupter. Removes
-- the Free Move AP of each interrupter and gives it the AP grant of the request. Returns the raw AP
-- that each granted interrupter had before its grant.
local function BeginInterrupters(it, req, begin_note)
	local n, mover = it:Number(), it:Mover()
	Info("INT #%d BEGIN %s: mover=%s pos=%s ap=%s %s%s", n, req.label, Name(mover), Pos(mover), AP(mover),
		req.where or "", begin_note or "")
	local notes = req.notes or empty_table
	local grants = req.ap_grants or empty_table
	local ap_before = {}
	for i, m in ipairs(it:Interrupters()) do
		local free = 0
		SafeCall(nil, "RemoveFreeMove", function()
			free = IISControl.RemoveFreeMove(m)
		end)
		local free_mark = free > 0 and string.format(" (free move %s removed)", IIS.FormatAP(free)) or ""
		local grant_mark = ""
		if grants[m] then
			ap_before[m] = E.APRaw(m)
			SafeCall(nil, "AP grant", SetAP, m, grants[m])
			grant_mark = string.format(" (granted, %s before)", IIS.FormatAP(ap_before[m]))
		end
		Info("INT #%d   interrupter %d: %s ap=%s%s%s%s", n, i, Name(m), AP(m), notes[m] or "", free_mark, grant_mark)
	end
	return ap_before
end

local function Run(mover, req, n)
	local cfg = IIS.Config
	local it = IISInterrupt.Begin{ n = n, mover = mover, interrupters = req.interrupters, cfg = cfg }
	local ap_before = BeginInterrupters(it, req, " in_command_thread=" .. tostring(E.InCommandThread(mover)))
	SafeCall(nil, "before log", function()
		Debug("INT #%d before: %s | ai_controller=%s awareness_pending=%s | %s", n, UIState(it),
			tostring(not not g_AIExecutionController), tostring(g_UnitAwarenessPending), RunningStateSnapshot())
	end)

	mover:InterruptBegin()
	-- InterruptBegin sets 3% animation speed for the overwatch slow motion. Hit reactions on the
	-- frozen enemy would then play 33 times slower.
	mover:SetAnimSpeedModifier(1000)
	local state = IISControl.Activate(it, req.dummy, req, ap_before)
	TakeEngine(it, state)
	SafeCall(it, "UI.Begin", IIS.UI.Begin, it, req.banner)
	SafeCall(it, "control log", function()
		Debug("INT #%d control given: %s", n, UIState(it))
	end)

	local elapsed, next_heartbeat = 0, cfg.heartbeat_ms
	local wait_line, wait_logged
	while active == it do
		local reason = IIS.CheckEnd(it)
		if reason then
			IISControl.EndInterrupt(it, reason)
			break
		end
		sleep(100)
		elapsed = elapsed + 100
		SafeCall(it, "tick", IIS.Tick, it, elapsed)
		if elapsed >= next_heartbeat then
			next_heartbeat = next_heartbeat + cfg.heartbeat_ms
			SafeCall(it, "heartbeat", function()
				local aps = {}
				for _, m in ipairs(it:Interrupters()) do
					aps[#aps + 1] = string.format("%s=%s%s", Name(m), AP(m), it:CanAct(m) and RunsActionOrCommand(m) and "(busy)" or "")
				end
				local line = string.format("%s queue=%d end_requested=%s | %s | %s", table.concat(aps, " "), it:QueueLength(),
					tostring(it:HasEndRequest()), UIState(it), RunningStateSnapshot())
				if line ~= wait_line or elapsed - wait_logged >= cfg.heartbeat_repeat_ms then
					wait_line, wait_logged = line, elapsed
					Debug("INT #%d waiting +%ss: %s", n, tostring(elapsed / 1000), line)
				end
			end)
		end
	end
	if req.stop and not state.map_done then
		SafeCall(it, "StopMover", IISControl.StopMover, it, state.dummy)
	end
end

local function SendToIdle(it)
	for _, m in ipairs(it:Living()) do
		if not m:IsIdleCommand() then
			Debug("INT #%d sending %s to Idle (was %s)", it:Number(), Name(m), tostring(m.command))
			m:SetCommand("Idle")
		end
	end
end

--- Runs the vanilla AI for the interrupters of the Enemy interrupt `it` and ends the interrupt
-- when the AI returns. Called in its own game-time thread (ADR 0003).
function IISControl.RunEnemyAI(it)
	if active ~= it then return end
	local ok = SafeCall(it, "AI run", function()
		Info("INT #%d AI runs for %s", it:Number(), NameList(it:Living()))
		E.RunAI(it:Living(), it:Mover())
	end)
	if not ok then
		SafeCall(it, "StopAI", E.StopAI, nil, it:Mover())
	end
	IISControl.EndInterrupt(it, ok and "ai_done" or "ai_error")
end

--- Ends the Enemy interrupt `it` with a stuck dump when its AI run in the thread `ai_thread` has not
-- returned after `enemy_ai_timeout_ms` of game time. Called in its own game-time thread.
-- The stuck check (IIS.Tick) cannot do this: it runs in the wait loop of a Player interrupt in the
-- mover's command thread, and an Enemy interrupt ends that command (ADR 0003).
function IISControl.WatchEnemyAI(it, ai_thread)
	local elapsed = 0
	while active == it do
		if elapsed >= IIS.Config.enemy_ai_timeout_ms then
			SafeCall(it, "DumpStuck", IIS.DumpStuck, it, string.format("the AI run did not return in %dms", elapsed))
			SafeCall(it, "StopAI", E.StopAI, ai_thread, it:Mover())
			SafeCall(it, "stop interrupter commands", SendToIdle, it)
			IISControl.EndInterrupt(it, "ai_timeout")
			return
		end
		sleep(100)
		elapsed = elapsed + 100
	end
end

local function LogCamera(it, when)
	local look, dist = E.Camera(it:Mover())
	Info("INT #%d camera %s: look-at=%s, distance to mover=%s", it:Number(), when, tostring(look), tostring(dist))
end

local function LogStances(it, when)
	for _, m in ipairs(it:Interrupters()) do
		if IsValid(m) then
			local carried = E.CarriedAP(m)
			if carried then
				Info("INT #%d   %s %s: shooting_stance=yes AP_Carried=%s%s", it:Number(), Name(m), when, tostring(carried),
					carried == "unset" and "" or " raw")
			else
				Info("INT #%d   %s %s: shooting_stance=no", it:Number(), Name(m), when)
			end
		end
	end
end

local function LogEnemyBegin(it)
	local mover = it:Mover()
	for _, m in ipairs(it:Interrupters()) do
		local sees, seen, team_sees = E.Visibility(m, mover)
		Info("INT #%d   visibility %s: sees mover=%s, mover sees it=%s, player team sees it=%s", it:Number(), Name(m),
			tostring(sees), tostring(seen), tostring(team_sees))
	end
	LogStances(it, "at BEGIN")
	LogCamera(it, "at BEGIN")
end

local function LogEnemyEnd(it)
	LogStances(it, "at END")
	LogCamera(it, "at END")
	CreateGameTimeThread(function()
		sleep(2000)
		SafeCall(nil, "camera log", LogCamera, it, "2s after END")
	end)
end

-- Stops the merc on its step in its own command thread, so that its move ends, and starts the AI
-- of the interrupters in a new thread.
local function RunEnemy(mover, req, n)
	local it = IISInterrupt.Begin{ n = n, mover = mover, interrupters = req.interrupters, cfg = IIS.Config, enemy = true }
	IISControl.Activate(it, req.dummy, req, BeginInterrupters(it, req))
	SafeCall(it, "begin diagnostics log", LogEnemyBegin, it)
	SafeCall(it, "UI.BeginEnemy", function()
		IIS.UI.BeginEnemy(it)
	end)
	if req.stop then
		SafeCall(it, "StopMover", IISControl.StopMover, it, req.dummy)
	end
	local ai_thread = CreateGameTimeThread(IISControl.RunEnemyAI, it)
	CreateGameTimeThread(IISControl.WatchEnemyAI, it, ai_thread)
end

local function Start(mover, entries, entry_type, handler)
	if not can_yield() then
		Info("interrupt skipped: cannot Sleep in this thread (mover=%s)", Name(mover))
		return
	end
	if active then
		Info("interrupt skipped: INT #%d is still active", active:Number())
		return
	end
	if not IsValid(mover) or mover:IsDead() then
		Info("interrupt skipped: mover %s is gone", Name(mover))
		return
	end
	if mover:IsIncapacitated() then
		Info("interrupt skipped: mover %s cannot act", Name(mover))
		return
	end
	local n = interrupt_count + 1
	local ok, req = SafeCall(nil, entry_type .. " handler", handler, mover, entries[1], n, entries)
	if not ok or not req then return end
	for _, entry in ipairs(entries) do
		if table.find(req.interrupters, entry[2]) then
			entry[1] = IISControl.HANDLED
		end
	end
	interrupt_count = n
	if req.enemy then
		RunEnemy(mover, req, n)
	else
		Run(mover, req, n)
	end
end

-- The entry types in the order that their handlers run. Other types run after them, in list order.
local type_order = { overwatch = 1, iis = 2, iis_enemy = 3 }

-- Returns the entries of `list` that have a handler, in groups of one entry type and one step
-- (entry[4]). The groups are sorted by type_order and then by list order.
local function HandledGroups(list)
	local groups = {}
	for i, entry in ipairs(list or empty_table) do
		local entry_type = entry[1]
		if handlers[entry_type] then
			local group
			for _, g in ipairs(groups) do
				if g.type == entry_type and rawequal(g.step, entry[4]) then
					group = g
					break
				end
			end
			if not group then
				group = { type = entry_type, step = entry[4], rank = type_order[entry_type] or math.huge, i = i }
				groups[#groups + 1] = group
			end
			group[#group + 1] = entry
		end
	end
	table.sort(groups, function(x, y)
		if x.rank ~= y.rank then return x.rank < y.rank end
		return x.i < y.i
	end)
	return groups
end

-- The entry types whose handlers run after the vanilla entries of the list. A vanilla Overwatch
-- shot at a merc fires before an Enemy interrupt, and the interrupt starts only when the merc can
-- still act.
local after_vanilla = { iis_enemy = true }

-- The entry types that this mod adds to the vanilla list. Each one marks an interrupt, not a shot.
local own_types = { iis = true, iis_enemy = true }

-- Removes the entries of our own types from the passed_interrupts of `mover`. Until the mover's next
-- command, vanilla skips the Overwatch and the melee interrupt of each unit in that list
-- (UnitOverwatch.lua:1205), also an Overwatch that the unit set in the interrupt.
local function ForgetOwnEntries(mover, groups)
	local passed = mover.passed_interrupts
	for _, group in ipairs(groups) do
		if own_types[group.type] then
			for _, entry in ipairs(group) do
				for i = #(passed or empty_table), 1, -1 do
					if rawequal(passed[i], entry) then table.remove(passed, i) end
				end
			end
		end
	end
end

local orig_ProvokeOpportunityAttacksFromList = Unit.ProvokeOpportunityAttacksFromList
function Unit:ProvokeOpportunityAttacksFromList(list, ...)
	local groups = HandledGroups(list)
	local ours = #groups > 0
	for _, group in ipairs(groups) do
		if not after_vanilla[group.type] then
			Start(self, group, group.type, handlers[group.type])
		end
	end
	-- Vanilla ignores the "iis", "iis_enemy" and HANDLED entry types, adds them to passed_interrupts
	-- and ends the interrupt.
	local result = orig_ProvokeOpportunityAttacksFromList(self, list, ...)
	ForgetOwnEntries(self, groups)
	for _, group in ipairs(groups) do
		if after_vanilla[group.type] then
			Start(self, group, group.type, handlers[group.type])
		end
	end
	if ours then
		Debug("provoke list done: mover=%s interrupted=%s stopped=%s pos=%s ap=%s", Name(self), tostring(self.interrupted),
			tostring(IISControl.IsStopped(self)), Pos(self), AP(self))
	end
	return result
end
IIS.provoke_hook = Unit.ProvokeOpportunityAttacksFromList

-- Returns the end reason code of IISInterrupt, or "end_check_error" when the check fails.
function IIS.CheckEnd(it)
	local ok, reason = SafeCall(it, "EndReason", it.EndReason, it)
	if not ok then
		return "end_check_error"
	end
	return reason
end

-- Runs every 100 ms of game time during an interrupt.
function IIS.Tick(it, elapsed)
	if it:Tick(100) then
		IIS.DumpStuck(it, string.format("a merc is busy for %sms", tostring(it:BusyMs())))
	end
	-- An interrupter that goes down must not stay selected.
	local sel = SelectedObj
	if IsKindOf(sel, "Unit") and it:IsInterrupter(sel) and not it:CanAct(sel) then
		local next_merc = it:Living()[1]
		if next_merc then
			Info("INT #%d %s is down, selecting %s", it:Number(), Name(sel), Name(next_merc))
			SelectObj(next_merc)
			IIS.UI.Refresh(it)
		end
	end
end

-- An Overwatch expires in the next combat turn (UnitOverwatch.lua:210), and the AI turns come later
-- in the same combat turn as the player turn. Unit:BeginTurn gives 0 AP to a unit whose Overwatch
-- has not expired (Unit.lua:2692), so the Overwatch of an interrupter ends at its next turn start.
local function ExpireOverwatchAtTurnStart(it)
	local all = rawget(_G, "g_Overwatch")
	local turn = g_Combat and g_Combat.current_turn
	if not all or not turn then return end
	for _, m in ipairs(it:Interrupters()) do
		local ow = all[m]
		if ow and not ow.permanent and (ow.expiration_turn or 0) > turn then
			ow.expiration_turn = turn
			Info("INT #%d %s: Overwatch ends at its next turn start", it:Number(), Name(m))
		end
	end
end

function IISControl.EndInterrupt(it, reason)
	if active ~= it then return end
	active = false
	local n, counters = it:Number(), counters

	-- Queued actions that never started already paid their AP. A granted interrupter can be on
	-- Overwatch, where GainAP does nothing.
	for _, e in ipairs(it:Drain()) do
		SafeCall(it, "refund", function()
			local action_id, unit, ap = e.action_id, e.unit, e.ap
			if IsValid(unit) and (ap or 0) > 0 then
				if taken.ap_before[unit] then
					SetAP(unit, E.APRaw(unit) + ap)
				else
					unit:GainAP(ap)
				end
			end
			Debug("INT #%d dropped queued action %s of %s, refunded %s raw AP", n, tostring(action_id), Name(unit), tostring(ap))
		end)
	end

	GiveBackEngine(it, taken)
	if not it:IsEnemy() then
		SafeCall(it, "UI.End", IIS.UI.End, it)
	else
		SafeCall(it, "UI.EndEnemy", function()
			IIS.UI.EndEnemy(it)
		end)
		SafeCall(it, "Overwatch expiration", ExpireOverwatchAtTurnStart, it)
		SafeCall(it, "reselect merc", function()
			local mover = it:Mover()
			if IsValid(mover) and not mover:IsDead() and not mover:IsIncapacitated() and SelectedObj ~= mover then
				SelectObj(mover)
			end
		end)
	end

	local forced = {}
	for k, v in pairs(counters.forced) do
		forced[#forced + 1] = string.format("%s=%d", k, v)
	end
	table.sort(forced)
	local aps = {}
	for _, m in ipairs(it:Interrupters()) do
		aps[#aps + 1] = string.format("%s %s->%s", Name(m), IIS.FormatAP(counters.start_ap[m]), IsValid(m) and AP(m) or "?")
	end
	Info("INT #%d END (%s): %dms game time, actions=%d, ap: %s, forced: %s", n, reason, GameTime() - counters.start_time,
		it:Actions(), table.concat(aps, ", "), #forced > 0 and table.concat(forced, " ") or "(none)")
	SafeCall(it, "after log", function()
		Debug("INT #%d after end: %s | %s", n, UIState(it), RunningStateSnapshot())
	end)
	if it:IsEnemy() then
		SafeCall(it, "end diagnostics log", LogEnemyEnd, it)
	end

	local ap_left = {}
	for m, before in pairs(taken.ap_before) do
		if IsValid(m) then
			ap_left[m] = E.APRaw(m)
			SafeCall(it, "AP grant give-back", SetAP, m, before)
		end
	end
	if request.on_end then
		SafeCall(it, "on_end", request.on_end, ap_left, started)
	end
end

-- The enemy stays on the tile where the interrupt caught it and gets back the AP for the rest of
-- its path, like 1.13 (TeamTurns.cpp:1091). CombatGoto then sees a path of one tile and ends the
-- move. The path table is the local "path" of Unit:CombatGoto, so it changes in place.
function IISControl.StopMover(it, dummy)
	local mover = it:Mover()
	local role = it:IsEnemy() and "merc" or "enemy"
	if not IsValid(mover) or mover:IsDead() then return end
	if mover.command ~= "CombatGoto" or not E.InCommandThread(mover) then
		Info("INT #%d %s %s not stopped: command is %s", it:Number(), role, Name(mover), tostring(mover.command))
		return
	end
	local path = mover.combat_path
	if type(path) ~= "table" or #path == 0 or type(dummy) ~= "table" or not dummy.pos then
		Info("INT #%d %s %s not stopped: no path", it:Number(), role, Name(mover))
		return
	end
	-- A walk step between two path nodes can lie between tiles, and paths_ap has costs only for tiles.
	local tile = GetPassSlab(dummy.pos) or dummy.pos
	local here = point_pack(tile)
	local refund = 0
	local obj = mover.combat_path_obj
	if obj then
		local prev_cost = obj:GetAP(path[1])
		local new_cost = obj:GetAP(here)
		if not new_cost then
			Info("INT #%d %s %s: no path cost at the stop tile %s, no refund", it:Number(), role, Name(mover), tostring(tile))
		end
		if prev_cost and new_cost and new_cost < prev_cost then
			refund = prev_cost - new_cost
			mover:GainAP(refund)
			-- Same free-move fix as Unit:CombatGotoInterrupt.
			if (mover.start_move_free_ap or 0) > 0 then
				local start_ui_ap = mover.start_move_total_ap - mover.start_move_free_ap
				mover.free_move_ap = Max(0, mover.ActionPoints - start_ui_ap)
			end
			ObjModified(mover)
		end
	end
	local steps_left = #path
	table.iclear(path)
	path[1] = here
	mover.iis_stopped = mover.command_thread
	Info("INT #%d %s %s stops at %s (%d path nodes dropped), refund=%s AP, ap now %s", it:Number(), role, Name(mover),
		tostring(tile), steps_left - 1, IIS.FormatAP(refund), AP(mover))
end

-- The AI plays its attacks from ai_context.ai_destination (AIPlayAttacks, CombatAI.lua:211), so a
-- stopped enemy plans them from where it stands.
function OnMsg.UnitMovementDone(unit)
	if not unit.iis_stopped then return end
	unit.iis_stopped = nil
	local ctx = unit.ai_context
	if ctx and ctx.ai_destination then
		local dest = GetPackedPosAndStance(unit)
		Info("enemy %s re-plans from its tile %s (old destination %s), ap=%s", Name(unit), Pos(unit),
			tostring(ctx.ai_destination), AP(unit))
		ctx.ai_destination = dest
	end
end

function IIS.RunMercAction(it, action_id, unit, ap, ...)
	if active ~= it then
		Info("INT #%d action %s not run: interrupt already ended", it:Number(), tostring(action_id))
		return
	end
	local count = it:ActionStarted()
	Debug("INT #%d run action #%d %s merc=%s cost=%s ap_left=%s | %s", it:Number(), count, tostring(action_id), Name(unit),
		IIS.FormatAP(ap), AP(unit), RunningStateSnapshot())
	started[unit] = started[unit] or {}
	table.insert(started[unit], action_id)
	g_Combat:SetActiveUnit(unit)
	RunCombatAction(action_id, unit, ap, ...)
end

-- Starts queued interrupter actions by the vanilla rule of RunCombatActions, applied only to the
-- interrupters. The vanilla queue would wait for the frozen enemy's action, which does not end.
function IIS.TryRunQueue(it)
	if active ~= it then return end
	local function can_start(e)
		local states = {}
		for _, m in ipairs(it:Interrupters()) do
			local state = m ~= e.unit and CombatActions_RunningState[m]
			if state then
				states[#states + 1] = state
			end
		end
		return not CombatActions_RunningState[e.unit] and R.CanStartAction(e.simultaneous, states)
	end
	local function on_drop(e)
		Debug("INT #%d dropped queued %s: the unit is gone", it:Number(), tostring(e.action_id))
	end
	local e = it:TakeNext(can_start, on_drop)
	while e do
		IIS.RunMercAction(it, unpack_params(e.packed))
		e = it:TakeNext(can_start, on_drop)
	end
end

------------------------------------------------------------------------------------------------
-- Overrides. Each one changes behavior only while an interrupt is active.

local orig_IsNetPlayerTurn = IsNetPlayerTurn
function IsNetPlayerTurn(...)
	if PlayerInterrupt() then
		Forced("IsNetPlayerTurn")
		return true
	end
	return orig_IsNetPlayerTurn(...)
end

-- Vanilla refuses every unit while g_AIExecutionController exists. During a Player interrupt, the
-- interrupters can be controlled and the other player units cannot. During an Enemy interrupt, no
-- player unit can, also before the AI controller exists.
local orig_CanBeControlled = Unit.CanBeControlled
function Unit:CanBeControlled(...)
	local it = active
	if it and it:IsEnemy() and E.CanControlTeam(self) then
		return false, "iis_enemy_interrupt"
	end
	if it and E.CanControlTeam(self) then
		if it:CanAct(self) then
			Forced("CanBeControlled")
			return true
		end
		return false, "iis_not_interrupter"
	end
	return orig_CanBeControlled(self, ...)
end

-- The game calls OnDie when the hit lands. It sends UnitDied only after the dying animation, which
-- can end after the interrupt.
local orig_OnDie = Unit.OnDie
function Unit:OnDie(attacker, hit_descr, ...)
	local it = active
	if it then
		SafeCall(nil, "death log", function()
			Info("INT #%d unit %s: %s, attacker %s", it:Number(), self:ShouldGetDowned(hit_descr) and "downed" or "died",
				Name(self), Name(attacker))
		end)
	end
	return orig_OnDie(self, attacker, hit_descr, ...)
end

-- Vanilla refuses while any unit has an action that is not in PostAction, and the frozen enemy's
-- action never gets there during the interrupt. Only the interrupters count here.
local orig_CombatActionCannotBeStarted = CombatActionCannotBeStarted
function CombatActionCannotBeStarted(action_id, unit)
	local it = PlayerInterrupt()
	if it and g_Combat and it:IsInterrupter(unit) then
		for _, m in ipairs(it:Interrupters()) do
			local state = CombatActions_RunningState[m]
			if state and state ~= "PostAction" then
				return true
			end
		end
		return false
	end
	return orig_CombatActionCannotBeStarted(action_id, unit)
end

-- Calls `f(...)` as if no unit waits to become alerted, and returns its first result.
-- Vanilla refuses player actions while units wait. AlertPendingUnits alerts them, but not while
-- g_AIExecutionController exists, so in an interrupt the wait would last until its end.
local function WithoutAlertWait(f, ...)
	local prev = g_UnitAwarenessPending
	g_UnitAwarenessPending = false
	local ok, result = pcall(f, ...)
	-- `f` can alert more units.
	g_UnitAwarenessPending = g_UnitAwarenessPending or prev
	if not ok then error(result, 0) end
	return result
end

local orig_PlayerActionPending = PlayerActionPending
function PlayerActionPending(unit, ...)
	local it = PlayerInterrupt()
	local merc = unit or SelectedObj
	if it and merc and it:IsInterrupter(merc) then
		return WithoutAlertWait(orig_PlayerActionPending, unit, ...)
	end
	return orig_PlayerActionPending(unit, ...)
end

local orig_NetStartCombatAction = NetStartCombatAction
function NetStartCombatAction(action_id, unit, ap, args, ...)
	local it = PlayerInterrupt()
	if not it then
		return orig_NetStartCombatAction(action_id, unit, ap, args, ...)
	end
	SafeCall(it, "NetStartCombatAction log", function()
		Debug("INT #%d NetStartCombatAction %s unit=%s ap=%s | cannot_start=%s vanilla_turn=%s controllable=%s ui_has_ap=%s awareness_pending=%s",
			it:Number(), tostring(action_id), Name(unit), tostring(ap),
			tostring(CombatActionCannotBeStarted(action_id, unit)), tostring(orig_IsNetPlayerTurn()),
			tostring(unit and unit:CanBeControlled()), tostring(unit and ap and unit:UIHasAP(ap, action_id, args)),
			tostring(g_UnitAwarenessPending))
	end)
	local result
	if unit and it:IsInterrupter(unit) then
		result = WithoutAlertWait(orig_NetStartCombatAction, action_id, unit, ap, args, ...)
	else
		result = orig_NetStartCombatAction(action_id, unit, ap, args, ...)
	end
	Debug("INT #%d NetStartCombatAction %s result=%s", it:Number(), tostring(action_id), tostring(result))
	return result
end

local orig_StartCombatAction = StartCombatAction
local function CancelAction(it, action_id, unit)
	local canceled = rawget(_G, "ActionCanceled")
	if canceled then
		SafeCall(it, "ActionCanceled", canceled, action_id, unit)
	end
end

function StartCombatAction(action_id, unit, ap, ...)
	local it = active
	if it and it:IsEnemy() and unit and E.CanControlTeam(unit) then
		Info("INT #%d %s of %s refused: enemy interrupt", it:Number(), tostring(action_id), Name(unit))
		CancelAction(it, action_id, unit)
		return
	end
	it = PlayerInterrupt()
	if not (it and g_Combat and it:IsInterrupter(unit)) then
		return orig_StartCombatAction(action_id, unit, ap, ...)
	end
	local limit = (request.action_limits or empty_table)[unit]
	if limit then
		local args = ...
		local target = type(args) == "table" and args.target or nil
		local ok, allowed = SafeCall(it, "action limit", limit, action_id, target)
		if not (ok and allowed) then
			Info("INT #%d %s of %s refused by the action limit", it:Number(), tostring(action_id), Name(unit))
			CancelAction(it, action_id, unit)
			return
		end
	end
	unit:ConsumeAP(ap, action_id, ...)
	local action = CombatActions[action_id]
	it:Enqueue{ action_id = action_id, unit = unit, ap = ap, simultaneous = action and action.SimultaneousPlay or false,
		packed = pack_params(action_id, unit, ap, ...) }
	IIS.TryRunQueue(it)
	local waiting = it:QueueLength()
	if waiting > 0 then
		Debug("INT #%d queued %s: %d waiting | %s", it:Number(), tostring(action_id), waiting, RunningStateSnapshot())
	end
end

local function OnInterrupterActionStep(unit, what)
	local it = PlayerInterrupt()
	if not it or not it:IsInterrupter(unit) then return end
	it:Activity()
	if what == "end" then
		Debug("INT #%d merc %s action ended: ap_left=%s pos=%s status=%s | %s", it:Number(), Name(unit), AP(unit), Pos(unit),
			IIS.StatusList(unit), RunningStateSnapshot())
		SafeCall(it, "UI.Refresh", IIS.UI.Refresh, it)
		-- The frozen enemy's running action suspends VisibilityUpdate (Visibility.lua:1110), so a
		-- merc that moved would not see new enemies without a forced update.
		SafeCall(it, "VisibilityUpdate", VisibilityUpdate, true)
	end
	if it:QueueLength() > 0 then
		CreateGameTimeThread(IIS.TryRunQueue, it)
	end
end

function OnMsg.CombatActionEnd(unit)
	OnInterrupterActionStep(unit, "end")
end

function OnMsg.CombatPostAction(unit)
	OnInterrupterActionStep(unit, "post")
end

-- Unit:FirearmAttack (and GBO 4's copy of it) waits until its target is idle, and the frozen
-- enemy stays in its command until the interrupt ends.
local orig_IsIdleOrRunningBehavior = Unit.IsIdleOrRunningBehavior
function Unit:IsIdleOrRunningBehavior(...)
	local it = PlayerInterrupt()
	if it and self == it:Mover() then
		Forced("TargetIdle")
		return true
	end
	return orig_IsIdleOrRunningBehavior(self, ...)
end

-- A unit with an interrupt on its path waits for every other running action, and the frozen
-- enemy waits for the interrupt. An interrupter waits only for the other interrupters.
local orig_WaitOtherCombatActionsEnd = WaitOtherCombatActionsEnd
function WaitOtherCombatActionsEnd(unit)
	local it = PlayerInterrupt()
	if not (it and it:IsInterrupter(unit)) then
		return orig_WaitOtherCombatActionsEnd(unit)
	end
	Debug("INT #%d WaitOtherCombatActionsEnd for %s waits for the other interrupters only | %s", it:Number(), Name(unit), RunningStateSnapshot())
	while active == it do
		local wait = false
		for _, m in ipairs(it:Interrupters()) do
			if m ~= unit and CombatActions_RunningState[m] and HasCombatActionInProgress(m) then
				wait = true
				break
			end
		end
		if not wait then
			return
		end
		WaitMsg("CombatActionEnd", 200)
	end
end

-- The click handler returns early unless the current team is UI-controlled
-- (IModeCombatMovement.lua:522).
local orig_OnMouseButtonDown = IModeCombatMovement.OnMouseButtonDown
function IModeCombatMovement:OnMouseButtonDown(pt, button, obj)
	local it = PlayerInterrupt()
	if not it or not g_Teams or not it:Top().team then
		return orig_OnMouseButtonDown(self, pt, button, obj)
	end
	local prev = g_CurrentTeam
	local player_idx = table.find(g_Teams, it:Top().team)
	Debug("INT #%d click %s on %s: g_CurrentTeam %s -> %s during the handler", it:Number(), tostring(button),
		obj and Name(obj) or "ground", tostring(prev), tostring(player_idx))
	g_CurrentTeam = player_idx
	local ok, result = pcall(orig_OnMouseButtonDown, self, pt, button, obj)
	g_CurrentTeam = prev
	if not ok then
		Error("INT #%d click handler error: %s", it:Number(), tostring(result))
		error(result)
	end
	return result
end

local orig_EndTurn = NetSyncEvents.EndTurn
function NetSyncEvents.EndTurn(player_id, ...)
	local it = active
	if it and it:IsEnemy() and player_id == netUniqueId then
		Info("INT #%d End Turn ignored: enemy interrupt", it:Number())
		return
	end
	if it and player_id == netUniqueId then
		local press = it:EndTurnPressed()
		if press == "requested" then
			local busy = it:Busy()
			Info("INT #%d end requested (End Turn). busy=%s", it:Number(), tostring(busy))
			if busy then
				SafeCall(it, "UI.Refresh", IIS.UI.Refresh, it)
			end
		elseif press == "forced" then
			SafeCall(it, "DumpStuck", IIS.DumpStuck, it, "End Turn pressed again while a merc is busy")
			SendToIdle(it)
		end
		return
	end
	return orig_EndTurn(player_id, ...)
end

-- Vanilla marks the local player as done with the turn as soon as End Turn is pressed.
local orig_EndTurnLocal = NetSyncLocalEffects.EndTurn
function NetSyncLocalEffects.EndTurn(...)
	if active then return end
	return orig_EndTurnLocal(...)
end

function OnMsg.CanSaveGameQuery(query)
	if active then
		query.iis_interrupt = true
	end
end

-- A load ends the active interrupt at DoneMap, before its CombatStart.
function OnMsg.CombatStart()
	interrupt_count = 0
end

-- The player can load a save during an interrupt, because CanLoadGame does not send
-- CanSaveGameQuery. The map change deletes the mover's command thread, so the wait loop in Run
-- never ends the interrupt.
function OnMsg.DoneMap()
	if active then
		taken.map_done = true
		IISControl.EndInterrupt(active, E.LoadingSave() and "load" or "map_change")
	end
end

-- Portraits and number keys already ask CanBeControlled. This catches any other way to select a
-- player unit that is not an interrupter.
function OnMsg.SelectionChange()
	local it = PlayerInterrupt()
	if not it then return end
	local sel = SelectedObj
	if IsKindOf(sel, "Unit") and E.CanControlTeam(sel) and not it:IsInterrupter(sel) then
		CreateRealTimeThread(function()
			if active ~= it then return end
			local m = it:Living()[1]
			if m and SelectedObj ~= m and not it:IsInterrupter(SelectedObj) then
				Info("INT #%d %s is not an interrupter, selecting %s", it:Number(), Name(sel), Name(m))
				SelectObj(m)
			end
		end)
	end
end

IIS.control_hooks = {
	{ "IsNetPlayerTurn", function() return IsNetPlayerTurn end, IsNetPlayerTurn },
	{ "CanBeControlled", function() return Unit.CanBeControlled end, Unit.CanBeControlled },
	{ "CannotBeStarted", function() return CombatActionCannotBeStarted end, CombatActionCannotBeStarted },
	{ "NetStartCombatAction", function() return NetStartCombatAction end, NetStartCombatAction },
	{ "StartCombatAction", function() return StartCombatAction end, StartCombatAction },
	{ "WaitOtherCombatActionsEnd", function() return WaitOtherCombatActionsEnd end, WaitOtherCombatActionsEnd },
	{ "IsIdleOrRunningBehavior", function() return Unit.IsIdleOrRunningBehavior end, Unit.IsIdleOrRunningBehavior },
	{ "OnDie", function() return Unit.OnDie end, Unit.OnDie },
	{ "OnMouseButtonDown", function() return IModeCombatMovement.OnMouseButtonDown end, IModeCombatMovement.OnMouseButtonDown },
	{ "EndTurn", function() return NetSyncEvents.EndTurn end, NetSyncEvents.EndTurn },
}

local orig_HookStatus = IIS.HookStatus
function IIS.HookStatus()
	local replaced = {}
	for _, h in ipairs(IIS.control_hooks) do
		if h[2]() ~= h[3] then
			replaced[#replaced + 1] = h[1]
		end
	end
	return string.format("%s control_hooks=%s %s", orig_HookStatus(),
		#replaced == 0 and "ours" or ("REPLACED:" .. table.concat(replaced, ",")),
		IIS.UI and IIS.UI.HookStatus and IIS.UI.HookStatus() or "")
end

Always("control loaded: %s", IIS.HookStatus())
