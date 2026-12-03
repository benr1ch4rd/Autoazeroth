-- @name Pet Battles
-- @flavours retail   -- pet battles do not exist in 1.60
-- @version 1.0.0
-- @author AutoAzeroth
-- @description Bakhushek power-level -- fixed carry team, looped for character XP
-- @icon WildBattlePetCapturable
-- @status Done
-- aa/scripts/petbattle/script.lua
-- Pet Battles, as a SCRIPT.
--
-- Same shape World Quests and Fishing use (aa/scripts/world-quests/script.lua):
-- this file owns lifecycle and the nav tab appearing/disappearing with the
-- script's load state. It owns NONE of the actual pet-battle logic -- that
-- lives entirely in aa/systems/petbattle.lua (AA.PetBattle, the FSM) and its
-- siblings AA.PBApi, AA.PBScript, AA.PBTeam, AA.PetBattleData, all of which
-- are already loaded and inert until AA.PetBattle:Start() is called.
--
-- === WHY requiresRotation = false ========================================
--
-- A pet battle is fought entirely by AA.PetBattle's own turn-by-turn FSM
-- (see petbattle.lua's BATTLING state, which drives AA.PBScript against
-- AA.PBApi) -- it never hands off to a combat rotation the way World Quests
-- does for its kill objectives. Requiring a rotation here would be a false
-- gate: this script works with none loaded at all.
--
-- === WHY UNLOAD MUST UNDO EVERYTHING ======================================
--
-- Host:Require re-executes this whole chunk on every Load. Anything
-- registered at file scope registers AGAIN on a second load, so
-- load/unload/load would leave two tabs and (if OnStop were skipped) a
-- second engine driving one bot. Everything registered below is undone in
-- OnUnload for that reason -- see docs/script-authoring.md section 6.
local Host, AA = ...

local script = AA.API:RegisterScript({
    name = "Pet Battles",
    version = "1.0.0",
    author = "AutoAzeroth",
    -- Must match the slug ScriptManager DERIVES from the folder name plus a
    -- trailing slash (script_manager.lua:257), not whatever is written here
    -- -- see docs/script-authoring.md section 2 on why this field is inert.
    slug = "petbattle/",
    description = "Bakhushek power-level: fixed carry team, looped for character XP.",
    icon = "WildBattlePetCapturable",
    -- A pet battle is fought by the pet-battle engine, not a combat
    -- rotation -- see the header above.
    requiresRotation = false,
})

if not script then return end

-- Where this script's own files live. A folder script's siblings are not
-- discovered as scripts (docs/script-authoring.md section 3) -- loaded here.
local SELF_DIR = AA.ROOT .. "aa/scripts/petbattle"

local PANEL = "Pet Battles"

-- The panel lives beside this file. Required rather than inlined so the
-- layout stays diffable against World Quests' and Fishing's originals.
local panelOk = pcall(function()
    Host:Require(SELF_DIR .. "/panel.lua", AA)
end)
if not panelOk then
    AA.Log:Warn("PetBattle", "The panel failed to load. The script still runs, without its tab.")
end

local function showPanel()
    if AA.MainWindow and AA.PetBattlePanel then
        pcall(function() AA.MainWindow:RegisterPanel(PANEL, AA.PetBattlePanel, true) end)
    end
end

local function hidePanel()
    if AA.MainWindow then
        pcall(function() AA.MainWindow:UnregisterPanel(PANEL) end)
    end
end

-- === SESSION STATS -> THE STATS TAB, NOT THIS SCRIPT'S PANEL =============
--
-- Owner, 2026-08-19: "why are the stats in the pet battles settings window?
-- they should be in the STATS menu under scripts". Correct -- AA.StatsAdd exists
-- for exactly this and attributes each row to the loading script automatically,
-- so these appear under a "Pet Battles" heading on the Stats tab without this
-- file knowing anything about that panel. The settings window keeps only what
-- is genuinely operational: which master is selected, its team, and the state.
--
-- Registered at LOAD, not on start, for the reason arena-pvp.lua:988 records the
-- hard way: rows registered from OnStart do not exist until START is pressed,
-- and these are something you look at to DECIDE whether to start.
--
-- Re-registering the same label replaces it rather than adding a duplicate, so a
-- stop/start or reload cycle cannot accumulate rows.
local function fmtClock(sec)
    sec = tonumber(sec) or 0
    if sec < 0 then sec = 0 end
    local h = math.floor(sec / 3600)
    local m = math.floor((sec % 3600) / 60)
    if h > 0 then return string.format("%dh %02dm", h, m) end
    return string.format("%dm %02ds", m, math.floor(sec % 60))
end

local function fmtNum(n)
    n = tonumber(n) or 0
    if n >= 1000000 then return string.format("%.1fM", n / 1000000) end
    if n >= 10000 then return string.format("%.1fk", n / 1000) end
    return string.format("%d", math.floor(n + 0.5))
end

local function fmtMoney(copper)
    copper = math.floor(tonumber(copper) or 0)
    local g = math.floor(copper / 10000)
    local s = math.floor((copper % 10000) / 100)
    local c = copper % 100
    if g > 0 then return string.format("%dg %02ds %02dc", g, s, c) end
    if s > 0 then return string.format("%ds %02dc", s, c) end
    return string.format("%dc", c)
end

local function stats()
    return (AA.PetBattle and AA.PetBattle.GetStats and AA.PetBattle:GetStats()) or {}
end

local function registerStats()
    if not AA.StatsAdd then return end
    AA.StatsAdd("Battles", function()
        local s = stats()
        return string.format("%d  (%d won)", s.battles or 0, s.wins or 0)
    end)
    AA.StatsAdd("Battles / hour", function() return string.format("%.1f", stats().battlesPerHour or 0) end)
    AA.StatsAdd("Pets to 25", function() return tostring(stats().pets25 or 0) end)
    AA.StatsAdd("Pets died", function() return tostring(stats().petsDied or 0) end)
    AA.StatsAdd("Bandages used", function() return tostring(stats().bandagesUsed or 0) end)
    AA.StatsAdd("Revives bought", function() return tostring(stats().revives or 0) end)
    AA.StatsAdd("Gold spent", function() return fmtMoney(stats().copperSpent) end)
    AA.StatsAdd("XP gained", function() return fmtNum(stats().xpGained) end)
    AA.StatsAdd("XP / hour", function() return fmtNum(stats().xpPerHour) end)
    AA.StatsAdd("Character levels", function() return tostring(stats().levelsGained or 0) end)
    -- "--" rather than a number until there is a rate to project from: a
    -- confident "0s" would read as "about to level".
    AA.StatsAdd("Time to next level", function()
        local t = stats().timeToLevel
        return t and fmtClock(t) or "--"
    end)
    AA.StatsAdd("Farm time", function() return fmtClock(stats().elapsed) end)
end

script:OnLoad(function()
    -- OnLoad, not OnStart: settings must be reachable before START is ever
    -- pressed (docs/script-authoring.md section 10).
    showPanel()
    registerStats()
    AA.Log:Info("PetBattle", "Loaded, Pet Battles tab added.")
end)

-- NO ROTATION, BUT IT DOES NEED THE ENGINE (owner-reported 2026-08-19: started
-- it standing 5 yards from Bakhushek and "nothing happening").
--
-- requiresRotation = false is correct and stays -- a pet battle is fought by the
-- pet-battle engine, not a combat rotation. But the FSM finds its target through
-- AA.ObjectManager, and every OM bucket read is gated on the engine being
-- loaded: object_manager.lua:74-81 returns nil from its `engine()` helper when
-- EngineHost:IsLoaded() is false, so EVERY bucket comes back empty.
--
-- The visible effect is the worst kind of silent: _tickEngaging's whole interact
-- block is inside `if obj then`, so a nil object skips it without a word, and
-- the run just waits out arrive_timeout. Measured live: player at (-678,2127),
-- Bakhushek's recorded position (-678,2128) -- one yard away -- and
-- OM:NearestById("units", 197102) still nil, with OM:Nearest matching ANY unit
-- also nil. The object manager was empty, not wrong.
--
-- It appeared to work earlier the same day only because arena had loaded the
-- engine first; on a fresh session this script could never have found the NPC.
--
-- Same shape as Bridge:_ensureEngine (engine_bridge.lua:526), and deliberately
-- not a copy of its rotation logic: this needs the ENGINE, not a rotation.
local function ensureEngine()
    local host = AA.EngineHost
    if not host then
        AA.Log:Error("PetBattle", "The engine host is missing, so the battle master cannot be found.")
        return false
    end
    if host:IsLoaded() then return true end
    AA.Log:Info("PetBattle", "Pet battles need the engine for object lookups, loading it.")
    local ok, err = pcall(function() return host:Load() end)
    if not ok then
        AA.Log:Error("PetBattle", "Loading the engine raised an error: %s", tostring(err))
        return false
    end
    if not host:IsLoaded() then
        AA.Log:Error("PetBattle", "Loading the engine did not complete, see the errors above.")
        return false
    end
    return true
end

script:OnStart(function()
    if not AA.PetBattle then
        AA.Log:Error("PetBattle", "AA.PetBattle is missing, so there is nothing to start.")
        return
    end
    -- Refuse to start rather than start blind: without the engine the FSM walks
    -- to the right spot and then silently does nothing for a minute at a time,
    -- which reads as "the script is broken" instead of "a dependency is missing".
    if not ensureEngine() then
        AA.Log:Error("PetBattle", "Not starting, the object manager would be empty.")
        return
    end
    local ok, err = pcall(function() AA.PetBattle:Start() end)
    if not ok then AA.Log:Error("PetBattle", "Start failed: %s", tostring(err)) end
end)

script:OnStop(function()
    if AA.PetBattle then pcall(function() AA.PetBattle:Stop() end) end
end)

script:OnUnload(function()
    -- Stop BEFORE removing the tab: the engine keeps running otherwise, and
    -- a running bot with no way to see or stop it is the worst of both.
    if AA.PetBattle then pcall(function() AA.PetBattle:Stop() end) end
    hidePanel()
    AA.Log:Info("PetBattle", "Unloaded, Pet Battles tab removed.")
end)

return script
