-- Tests for IIS.UI (mod/Code/UI.lua): the combat log text, the banners and the portrait marks.
-- run.lua runs this file after test_engine.lua, which loads IIS.lua and Control.lua and fakes
-- IsKindOf, IsValid and ObjModified. The fakes here cover the rest of what UI.lua needs.

local t = Test

function RGBA(r, g, b, a)
	return { r, g, b, a }
end
HUDMercClass = { SetupStyle = function() end }
-- The debug build of JA3 logs a Lua error when a T{} parameter is a plain string, so the fake T fails on one.
local UntranslatedMeta = { __tostring = function(u) return u.s end }
function Untranslated(s)
	return setmetatable({ s = s }, UntranslatedMeta)
end
function T(o)
	local text = getmetatable(o[1]) == UntranslatedMeta and o[1].s or o[1]
	return (text:gsub("<(%w+)>", function(k)
		if type(o[k]) == "string" then
			error("T{} parameter '" .. k .. "' is a plain string", 0)
		end
		return tostring(o[k])
	end))
end
function HideTacticalNotification() end
function GetAllPlayerUnitsOnMap() return {} end
function PlayFX() end

local combat_log = {}
function CombatLog(kind, text)
	combat_log[#combat_log + 1] = text
end

dofile("mod/Code/UI.lua")

local function Merc(name)
	return { session_id = name }
end

local function BeginText(names)
	combat_log = {}
	local interrupters = {}
	for i, name in ipairs(names) do
		interrupters[i] = Merc(name)
	end
	local mover = { GetLogName = function() return Untranslated("Legion Goon") end }
	IIS.UI.Begin(IISInterrupt.Begin{ n = 1, mover = mover, interrupters = interrupters, cfg = IIS.Config })
	return combat_log[1]
end

t.case("UI.Begin: the combat log names the interrupters and the enemy", function()
	t.eq(BeginText({ "Pie" }), "Pie interrupts Legion Goon.")
	t.eq(BeginText({ "Pie", "Livewire" }), "Pie and Livewire interrupt Legion Goon.")
	t.eq(BeginText({ "Pie", "Livewire", "Blood" }), "Pie, Livewire and Blood interrupt Legion Goon.")
end)

t.case("UI.End: the combat log text is the same for every end reason", function()
	combat_log = {}
	IIS.UI.End(IISInterrupt.Begin{ n = 1, mover = {}, interrupters = {}, cfg = IIS.Config })
	t.eq(tostring(combat_log[1]), "Interrupt over.")
end)

t.case("UI.Begin: a request banner shows its label and the interrupter names in place of INTERRUPT!", function()
	local shown = {}
	Presets = { TacticalNotification = { Default = { iisInterrupt = true } } }
	function ShowTacticalNotification(id, keep, text) shown[#shown + 1] = text or "preset" end
	local it = IISInterrupt.Begin{ n = 1, mover = { GetLogName = function() return "Legion Goon" end },
		interrupters = { Merc("Pie") }, cfg = IIS.Config }
	IIS.UI.Begin(it, "Overwatch")
	IIS.UI.Begin(it)
	IIS.UI.Begin(IISInterrupt.Begin{ n = 2, mover = { GetLogName = function() return "Legion Goon" end },
		interrupters = { Merc("Pie"), Merc("Livewire") }, cfg = IIS.Config }, "Overwatch")
	Presets, ShowTacticalNotification = nil, nil
	t.eq(tostring(shown[1]), "Overwatch: Pie")
	t.eq(shown[2], "preset")
	t.eq(tostring(shown[3]), "Overwatch: Pie and Livewire")
end)

t.case("UI.BeginEnemy shows the Enemy Interrupt banner and UI.EndEnemy hides it", function()
	local events = {}
	Presets = { TacticalNotification = { Default = { iisInterrupt = true } } }
	function ShowTacticalNotification(id, keep, text) events[#events + 1] = tostring(text) end
	function HideTacticalNotification() events[#events + 1] = "hide" end
	local it = IISInterrupt.Begin{ n = 1, mover = {}, interrupters = { Merc("Goon") }, cfg = IIS.Config, enemy = true }
	IIS.UI.BeginEnemy(it)
	IIS.UI.EndEnemy(it)
	Presets, ShowTacticalNotification, HideTacticalNotification = nil, nil, function() end
	t.eq(table.concat(events, ","), "Enemy Interrupt,hide")
end)

local function PlayerMerc(name)
	return { session_id = name, kinds = { Unit = true }, team = { control = "UI" }, IsDead = function() return false end }
end

local function EnemyInterrupt(mover)
	return IISInterrupt.Begin{ n = 1, mover = mover, interrupters = { Merc("Goon") }, cfg = IIS.Config, enemy = true }
end

-- Sets each global in `fakes` while f runs, then puts the old values back, also when f fails.
local function WithGlobals(fakes, f)
	local orig = {}
	for k, v in pairs(fakes) do
		orig[k], _G[k] = _G[k], v
	end
	local ok, err = pcall(f)
	for k in pairs(fakes) do
		_G[k] = orig[k]
	end
	if not ok then error(err, 0) end
end

local function WithActive(it, f)
	local orig = IISControl.Active
	IISControl.Active = function() return it end
	local ok, err = pcall(f)
	IISControl.Active = orig
	if not ok then error(err, 0) end
end

t.case("UI.PortraitMark: an Enemy interrupt marks no merc, a Player interrupt locks a merc that cannot act", function()
	local pie = PlayerMerc("Pie")
	WithActive(EnemyInterrupt(pie), function()
		t.eq(IIS.UI.PortraitMark(pie), nil)
	end)
	local player = IISInterrupt.Begin{ n = 2, mover = {}, interrupters = { PlayerMerc("Livewire") }, cfg = IIS.Config }
	WithActive(player, function()
		t.eq(IIS.UI.PortraitMark(pie), "locked")
	end)
end)

t.case("UI.EndEnemy redraws the merc portraits", function()
	local pie = PlayerMerc("Pie")
	local modified = {}
	WithGlobals({
		GetAllPlayerUnitsOnMap = function() return { pie } end,
		ObjModified = function(u) modified[#modified + 1] = u end,
	}, function()
		IIS.UI.EndEnemy(EnemyInterrupt(pie))
	end)
	t.eq(#modified, 1)
	t.eq(modified[1], pie)
end)
