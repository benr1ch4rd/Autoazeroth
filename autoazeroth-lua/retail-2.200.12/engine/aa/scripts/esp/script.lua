-- @name ESP
-- @flavours retail classic_beta classic_era anniversary classic
-- @version 1.0.0
-- @author AutoAzeroth
-- @description Build a watch list; every match in the world gets a line, its name and its distance
-- @icon Interface\Icons\Spell_Shadow_EvilEye
-- @plugin true
-- @status WIP
--
-- aa/scripts/esp/script.lua -- entry point.
--
-- A PLUGIN, so it loads additively and NEVER becomes the active script: OnStart
-- and OnStop are never called for a plugin, and all work happens in OnLoad. Do
-- not add OnStart/OnStop handlers here expecting them to fire.
--
-- Owner, 2026-09-23: "can you make a plugin called 'ESP' where we can open the
-- UI, type the name of an object in the world, NPC, whatever.. and then it
-- draws a line (similar to herb / ore ESP) it shows name and distance".
--
-- Owner, 2026-09-25: "can we make it a add to list instead of search for ...
-- then filters will be Enemies, Players, Friendlies, NPC's/Units, Game
-- Objects, Area Triggers, Missiles, Totems, Lootable ... i want an import
-- feature too, json format."
--
-- === WHY @flavours LISTS EVERYTHING ====================================
--
-- The scan reads AA.ObjectManager's BUCKETS (see categories.lua), not raw
-- ObjectManager(type) ids. Those buckets are the engine's own classification and
-- are flavour-independent by construction -- aa/ui/panels/objects.lua has been
-- reading the same ones on both flavours for months.
--
-- That is what makes listing every flavour here honest where the previous
-- version's type-number discovery was a hopeful generalisation from one
-- measured client.
--
-- MEASURED ON classic_beta 2026-09-25 (tools/agent.ps1), every accessor
-- present and answering:
--
--   AllEnemies 1   Friendlies 109   Players 109   Units 90   Gameobjects 59
--   Pets 27        Totems 0         AreaTriggers 0   Missiles 0   Dead 0
--
-- The zeroes are an empty WORLD, not a missing accessor -- each returned a
-- table. RETAIL REMAINS UNVERIFIED IN-GAME; the claim here is about the bucket
-- API, which retail's own panels already use.
--
-- AREA TRIGGERS AND MISSILES CARRY NO NAME on this client (measured: 105
-- entries, 0 named). A watch-list entry therefore cannot address one, and
-- their ticks mean "show all of these" rather than "search these". That is
-- stated in their tooltips rather than left to be discovered.
local Host, AA = ...

local BASE = AA.ROOT .. "aa/scripts/esp/"

-- Nothing tells a script chunk its own directory, so this literal is
-- hand-maintained. Get the slug wrong and every sibling load throws.
AA.ESP = AA.ESP or {}
local ESP = AA.ESP
ESP.BASE = BASE

local LOG = "ESP"
local DRAW_HOOK = "esp"
local PANEL_NAME = "ESP"

local function loadSibling(file)
    local ok, err = pcall(function() Host:Require(BASE .. file, AA) end)
    if not ok then
        AA.Log:Error(LOG, "%s failed to load: %s", file, tostring(err))
    end
    return ok
end

-- Each sibling is its own Lua chunk, which is what keeps every file under the
-- PUC-Lua 5.1 200-local / 60-upvalue per-function cap. A file over budget is
-- dropped WHOLE and SILENTLY, so "split early" is cheaper than "measure later".
-- ORDER MATTERS. categories.lua declares the model core.lua scans by and
-- panel.lua renders; list.lua's save() pokes ESP.Core, which must therefore
-- exist by the time anything writes. Loading panel first would build a tab
-- against a nil Core and show an error line instead of the list.
loadSibling("categories.lua")
loadSibling("list.lua")
loadSibling("core.lua")
loadSibling("panel.lua")

-- The name is the registration key and collisions are SILENT and destructive: a
-- second RegisterScript under the same name overwrites the first's hook table in
-- place. This string and the @name header must match.
local script = AA.API:RegisterScript({
    name        = "ESP",
    version     = "1.0.0",
    author      = "AutoAzeroth",
    description = "Watch-list overlay -- line, name and distance to every match",
})
if not script then
    AA.Log:Error(LOG, "RegisterScript returned nil, so the plugin is inert.")
    return
end

ESP.script = script

script:OnLoad(function()
    -- Before anything reads the list: carry the pre-2026-09-25 search box over
    -- into it. Once, into an empty list only -- see List:MigrateLegacyFilter.
    if ESP.List then pcall(function() ESP.List:MigrateLegacyFilter() end) end

    local Core = ESP.Core
    if not Core then
        AA.Log:Error(LOG, "core.lua did not load, so there is nothing to draw.")
        return
    end

    -- ONE registration, at load, for the life of the session. Nav owns the
    -- frame pump (aa/systems/navigation.lua:_runDrawHooks) and pcalls every
    -- hook, so a throw in ours cannot take down the route overlay.
    if AA.Navigation and type(AA.Navigation.AddDrawHook) == "function" then
        AA.Navigation:AddDrawHook(DRAW_HOOK, function() Core:Tick() end)
    else
        AA.Log:Error(LOG, "AA.Navigation:AddDrawHook is missing, so the overlay is inert.")
    end

    if AA.MainWindow and ESP.Panel then
        pcall(function() AA.MainWindow:RegisterPanel(PANEL_NAME, ESP.Panel, true) end)
    end

    -- DEBUG, NOT INFO. Info reaches game chat at the owner's log level, and
    -- "dont print random mad shit in game chat, its hard to see and read" is a
    -- standing instruction. The Scripts list already shows the plugin loaded.
    AA.Log:Debug(LOG, "Loaded.")
end)

script:OnUnload(function()
    if AA.Navigation and type(AA.Navigation.RemoveDrawHook) == "function" then
        pcall(function() AA.Navigation:RemoveDrawHook(DRAW_HOOK) end)
    end
    if AA.MainWindow then
        pcall(function() AA.MainWindow:UnregisterPanel(PANEL_NAME) end)
    end
end)

return script
