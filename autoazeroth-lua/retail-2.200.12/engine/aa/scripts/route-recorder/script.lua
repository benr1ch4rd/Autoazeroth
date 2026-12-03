-- @name Route Recorder
-- @version 1.0.0
-- @author AutoAzeroth
-- @description Record, edit and save routes (with zone + expansion) for Fishing, Gatherer and Mount Farms
-- @icon 134269
-- @plugin true
-- @status Done
--
-- aa/scripts/route-recorder/script.lua -- entry point (owner request 2026-09-15).
--
-- A PLUGIN: loads additively, never becomes the active script, all work in
-- OnLoad. Loading it opens the recorder window; `/aa routes` toggles it, and a
-- "Route Recorder" nav tab has an Open button for when the window was closed.
--
-- WHERE ROUTES GO. The recorder writes through AA.Routes (aa/systems/routes.lua,
-- an ENGINE system), not a store of its own, so the three readers do not need
-- this plugin loaded:
--   Fishing     -> Fishing tab, "Patrol route" (purpose fishing / general)
--   Gatherer    -> Herb & Miner route dropdown, "My Routes" (gathering / general)
--   Mount Farms -> Mount Farms tab, "Route" (mount_farm / general)
local Host, AA = ...

local BASE = AA.ROOT .. "aa/scripts/route-recorder/"
local LOG = "Route Recorder"
local PANEL = "Route Recorder"

local function loadSibling(file)
    local ok, err = pcall(function() Host:Require(BASE .. file, AA) end)
    if not ok then AA.Log:Error(LOG, "%s failed to load: %s", file, tostring(err)) end
    return ok
end

loadSibling("recorder.lua")
loadSibling("window.lua")
loadSibling("mapdraw.lua")

-- === SERVICE NPC CAPTURE -- CLASSIC FLAVOURS ONLY =======================
--
-- Gated here rather than inside npcs.lua so the file is not even loaded where
-- it has nothing to do. The reason is structural, not a preference: the
-- classic service NPC table is built from CLIENT FILES ONLY, and its own
-- header records that `repair` has ZERO rows and is "NOT DERIVABLE from client
-- data" (repair is an npcFlag, npcFlags are server state, UnitNpcFlags is nil
-- on this client). Retail's table comes from TrinityCore with the flags
-- intact, so there is no hole to fill there.
--
-- AA.IsClassicFlavour() is the engine's own predicate (fishing.lua:3104) --
-- true for any non-retail flavour -- rather than a string compare against one
-- token, so classic_era and anniversary get the window too when they arrive.
local isClassic = false
pcall(function()
    isClassic = (AA.IsClassicFlavour and AA.IsClassicFlavour()) and true or false
end)
if isClassic then loadSibling("npcs.lua") end
-- The route's Services window (grinding v1 slots), behind the same gate: the
-- Grinding script that walks to them is classic-only.
if isClassic then loadSibling("services.lua") end
-- A Grinding route's grind centre (grindfromcentre, set in the recorder),
-- behind the same gate: Forever only. Retail never loads it.
if isClassic then loadSibling("grindcentre.lua") end

local script = AA.API:RegisterScript({
    name        = "Route Recorder",
    version     = "1.0.0",
    author      = "AutoAzeroth",
    slug        = "route-recorder/",
    description = "Record, edit and save routes for Fishing, Gatherer and Mount Farms",
})
if not script then
    AA.Log:Error(LOG, "RegisterScript returned nil, so the plugin is inert.")
    return
end

local RR = AA.RouteRecorder

-- A tiny nav tab: the window is a pop-up, so this is how to get it back.
local Panel = { frame = nil }
function Panel:Create(parent)
    local UI = AA.UI
    local scroll, f, setHeight = UI.ScrollFrame(parent)
    UI.Heading(f, { label = "Route Recorder" }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, -8)
    local hint = UI.Label(f, { size = 10, color = "text_secondary", label =
        "Record a route in the pop-up window, edit its points, and Save. Saved routes appear in: Fishing > Patrol route, Herb & Miner > route dropdown (My Routes), and Mount Farms > Route -- filtered by what the route is for. Also /aa routes." })
    hint:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -32)
    hint:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    UI.Button(f, { label = "Open Route Recorder", width = 170, height = 24, color = "green",
        onClick = function() if RR and RR.Window then RR.Window:Show() end end })
        :SetPoint("TOPLEFT", f, "TOPLEFT", 12, -80)

    local h = 120
    -- The NPC window only exists on the classic flavours -- see the gate above.
    -- Checked on RR.NpcWindow rather than re-testing the flavour, so the button
    -- cannot appear for a file that failed to load.
    if RR and RR.NpcWindow then
        local npcHint = UI.Label(f, { size = 10, color = "text_secondary", label =
            "Service NPCs: target a repair NPC, innkeeper, banker or vendor and press Capture. "
            .. "Its id and world position are saved to user_npcs/ and merged into the travel "
            .. "table. This is the only way repair NPCs are ever known on Classic -- repair is "
            .. "a server-side npcFlag, so no client file carries it." })
        npcHint:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -116)
        npcHint:SetPoint("RIGHT", f, "RIGHT", -12, 0)
        UI.Button(f, { label = "Open Service NPCs", width = 170, height = 24, color = "green",
            onClick = function() if RR.NpcWindow then RR.NpcWindow:Show() end end })
            :SetPoint("TOPLEFT", f, "TOPLEFT", 12, -176)
        h = 220
    end
    setHeight(h)
    self.frame = scroll
    return scroll
end

-- Registered once per session: AA.Commands has no unregister, and a plugin
-- chunk re-runs on every Load. The handler checks the plugin is loaded.
if AA.Commands and not RR._slashRegistered then
    RR._slashRegistered = true
    AA.Commands:Register(function(input)
        local cmd = tostring(input or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
        if cmd ~= "routes" and cmd ~= "route" and cmd ~= "recorder" then return end
        if not (AA.RouteRecorder and AA.RouteRecorder._loaded and AA.RouteRecorder.Window) then
            AA.Log:Warn(LOG, "Load the Route Recorder plugin first (Plugins tab).")
            return
        end
        AA.RouteRecorder.Window:Toggle()
    end)
end

script:OnLoad(function()
    RR._loaded = true
    -- The world draw rides AA.Navigation's per-frame pass (recorder.lua,
    -- "world draw"). Registered at load so the window shows the route before
    -- any recording starts -- it used to draw only once a recording had
    -- created the sampling ticker.
    pcall(function() RR:_ensureDrawHook() end)
    -- Click-on-map drawing (mapdraw.lua). The world map frame may not exist yet
    -- at load; Install is idempotent and retried on PLAYER_ENTERING_WORLD below.
    if AA.RouteMapDraw then pcall(function() AA.RouteMapDraw:Install() end) end
    if AA.MainWindow then
        pcall(function() AA.MainWindow:RegisterPanel(PANEL, Panel, true) end)
    end
    if RR.Window then pcall(function() RR.Window:Show() end) end
    AA.Log:Info(LOG, "Loaded. /aa routes toggles the window.")
end)

script:OnUnload(function()
    if AA.RouteMapDraw then
        pcall(function() AA.RouteMapDraw:SetEnabled(false) end)
        -- RR:ClearListeners() below drops MD's revision listener; let the next
        -- OnLoad's Install register it again.
        AA.RouteMapDraw._listening = false
        -- Repaint once so the overlay clears (Layout draws nothing unloaded).
        AA.RouteMapDraw._rev = (AA.RouteMapDraw._rev or 0) + 1
    end
    RR._loaded = false
    pcall(function() RR:Shutdown() end)
    if RR.Window then pcall(function() RR.Window:Hide() end) end
    -- Same for the NPC window where it exists. Hidden rather than destroyed,
    -- matching the route window: the captures themselves live in the engine
    -- store, so nothing here is state worth tearing down.
    if RR.NpcWindow then pcall(function() RR.NpcWindow:Hide() end) end
    if RR.ServicesWindow then pcall(function() RR.ServicesWindow:Hide() end) end
    -- The model table survives a reload (unsaved points are kept); its
    -- listeners belong to this load's window and must not pile up.
    pcall(function() RR:ClearListeners() end)
    if AA.MainWindow then
        pcall(function() AA.MainWindow:UnregisterPanel(PANEL) end)
    end
    Panel.frame = nil
end)

-- The world map frame can appear after OnLoad; retry the map-draw hook then.
-- Once per session, like the slash command above: this chunk re-runs on every
-- plugin Load, and a frame per Load would pile up.
if CreateFrame and not RR._mapDrawRetry then
    RR._mapDrawRetry = true
    local ev = CreateFrame("Frame")
    ev:RegisterEvent("PLAYER_ENTERING_WORLD")
    ev:SetScript("OnEvent", function()
        if RR._loaded and AA.RouteMapDraw then pcall(function() AA.RouteMapDraw:Install() end) end
    end)
end

return script
