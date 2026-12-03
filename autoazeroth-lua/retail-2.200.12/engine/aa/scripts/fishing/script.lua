-- @name Fishing
-- @version 1.0.0
-- @author AutoAzeroth
-- @description Pool-hunting fishing -- finds swarms, travels to them, fishes them out
-- @icon retail=Fishing-Hole,classic_beta=Interface\Icons\Trade_Fishing
-- @status WIP
-- aa/scripts/fishing/script.lua
-- Fishing, as a SCRIPT.
--
-- Owner directive: "fishing should be a script, when we load the script it
-- should then populate the nav menu, same way as arena etc". That is also V1's
-- original design -- its panel header says the tab is "Registered by
-- systems/fishing.lua only while the Fishing script is loaded". Porting it as a
-- permanent tab was my mistake, corrected here.
--
-- === THE SPLIT ===========================================================
--
--   aa/systems/fishing.lua   the engine -- pool hunting, shore solving, travel,
--                            casting, bobber ownership, catch tallying. Always
--                            loaded, inert until Start().
--   this file                the script -- lifecycle, and the nav tab appearing
--                            and disappearing with it.
--   panel.lua                the tab's contents. Deliberately does not register
--                            itself; see its footer.
--
-- Same shape the Gatherer uses (aa/scripts/gatherer/script.lua:5936-5946):
-- showPanel on OnLoad, hidePanel on OnUnload, with isExtra=true so the tab sits
-- below the nav separator with the other script-owned panels.
--
-- === WHY UNLOAD MUST UNDO EVERYTHING =====================================
--
-- Host:Require re-executes this whole chunk on every Load. Anything registered
-- at file scope registers AGAIN on a second load, so load/unload/load would
-- leave two tabs and two tickers driving one bot. Everything registered below is
-- undone in OnUnload for that reason.
local Host, AA = ...

local script = AA.API:RegisterScript({
    name = "Fishing",
    version = "1.0.0",
    author = "AutoAzeroth",
    -- Must match the slug ScriptManager DERIVES, which is the folder name plus a
    -- trailing slash (script_manager.lua:257: `local id = nm .. "/"`), not
    -- whatever is written here. V1's "__fishing__" is not reachable in V2's
    -- folder-based scheme, and Load("__fishing__") returned "Script not found".
    -- aa/systems/fishing.lua's FISHING_SLUG is set to the same value.
    slug = "fishing/",
    description = "Pool-hunting fishing: finds swarms, travels to them, fishes them out.",
    icon = "retail=Fishing-Hole,classic_beta=Interface\\Icons\\Trade_Fishing",
})

if not script then return end

local PANEL = "Fishing"

-- The panel lives beside this file. Required rather than inlined so the layout
-- stays diffable against V1's original.
local panelOk = pcall(function()
    Host:Require(AA.ROOT .. "aa/scripts/fishing/panel.lua", AA)
end)
if not panelOk then
    AA.Log:Warn("Fishing", "The panel failed to load. The script still runs, without its tab.")
end

local function showPanel()
    if AA.MainWindow and AA.FishingPanel then
        pcall(function() AA.MainWindow:RegisterPanel(PANEL, AA.FishingPanel, true) end)
    end
end

local function hidePanel()
    if AA.MainWindow then
        pcall(function() AA.MainWindow:UnregisterPanel(PANEL) end)
    end
end

script:OnLoad(function()
    showPanel()
    AA.Log:Info("Fishing", "Loaded, Fishing tab added.")
end)

script:OnStart(function()
    if not AA.Fishing then
        AA.Log:Error("Fishing", "AA.Fishing is missing, so there is nothing to start.")
        return
    end
    local ok, err = pcall(function() AA.Fishing:Start() end)
    if not ok then AA.Log:Error("Fishing", "Start failed: %s", tostring(err)) end
end)

script:OnStop(function()
    if AA.Fishing then pcall(function() AA.Fishing:Stop() end) end
end)

script:OnUnload(function()
    -- Stop BEFORE removing the tab: the engine keeps running otherwise, and a
    -- running bot with no way to see or stop it is the worst of both.
    if AA.Fishing then pcall(function() AA.Fishing:Stop() end) end
    hidePanel()
    AA.Log:Info("Fishing", "Unloaded, Fishing tab removed.")
end)

return script
