-- @name Object Recorder
-- @flavours classic_beta, retail
-- @version 1.0.0
-- @author AutoAzeroth
-- @description JUST for AANav (navigation) improvement: records the world objects this session meets (id, name, type, map, position, size, flavour) so staff can review which ones navigation should avoid. Never reads or sends chat, character names, account details or inventory. Untick "Record objects" to switch it off.
-- @icon Interface\Icons\INV_Misc_Spyglass_03
-- @plugin true
-- @status Done
--
-- aa/scripts/object-recorder/script.lua -- entry point (owner request 2026-11-09:
-- "a new plugin that is automatically loaded for all users ... all of the
-- objects found from that users session need to be sent to the website for
-- approval to avoid them").
--
-- AUTO-LOADED FOR EVERYONE: aa/systems/script_prefs.lua lists this slug in
-- DEFAULT_PLUGINS, so its plugin star is ON until the user clicks it off. The
-- panel's "Record objects" box (default on) stops recording without unloading.
--
-- THE SOURCE is AA.Obstacles:Scan() (aa/systems/obstacles.lua): the spawned game
-- objects in the object manager that are solid -- doors, traps, portals, fishing
-- nodes, transports and flat decals are already left out there, and units,
-- players and items are never in that list. Every one is something the navmesh
-- does not have (see the header of obstacles.lua).
--
-- THE CHANNEL is the one aa/systems/nav_object_report.lua uses: the bot session
-- token (AA.Auth:GetSessionToken) in the body of a POST to the website; the site
-- takes the user from the session. No key or secret of its own.
--
-- NEVER THE GAME THREAD'S PROBLEM: one scan every SCAN_S, every call in pcall,
-- the POST is asynchronous, a failure is a silent retry with backoff (model.lua).
local Host, AA = ...

local BASE = AA.ROOT .. "aa/scripts/object-recorder/"
local LOG = "Object Recorder"
local PANEL_NAME = "Object Recorder"
local CFG_ON = "object_recorder.enabled"

local URL = "https://autoazeroth.com/api/nav/objects/submit"
local SCAN_S = 5          -- s between object-manager reads
local TICK_S = 5

local DESCRIPTION = "JUST for AANav (navigation) improvement. It records the world objects "
    .. "this session meets -- object id, name, type, map, position, size and game flavour -- "
    .. "and sends them to the AutoAzeroth website, where staff review which ones the "
    .. "navigation should route around. It never reads or sends chat, character names, "
    .. "account details or inventory."

local script = AA.API:RegisterScript({
    name        = "Object Recorder",
    version     = "1.0.0",
    author      = "AutoAzeroth",
    slug        = "object-recorder/",
    description = "JUST for AANav improvement: records the world objects this session meets for staff review",
})
if not script then return end

local okM = pcall(function() Host:Require(BASE .. "model.lua", AA) end)
local M = AA.ObjectRecorderModel
if not okM or not M then
    AA.Log:Error(LOG, "model.lua failed to load; the recorder is off this session.")
    return script
end

-- The objects to leave out (quest objects, ores, herbs). A load failure only means they are sent too.
pcall(function() Host:Require(BASE .. "whitelist.lua", AA) end)
M.Whitelist = AA.ObjectRecorderWhitelist

local R = AA.ObjectRecorder or {}
AA.ObjectRecorder = R
R.state = R.state or M.New()

local function enabled()
    local on = true
    pcall(function() on = AA.Config:Get(CFG_ON, true) ~= false end)
    return on
end

local function now()
    local t
    pcall(function() t = GetTime() end)
    return type(t) == "number" and t or nil
end

local function onTransport()
    local T = AA.Transport
    if not (T and T.SuppressRecovery) then return false end
    local ok, v = pcall(T.SuppressRecovery, T)
    return ok and v == true
end

-- One read of the object manager into the buffer.
function R:Scan(t)
    if not enabled() then return end
    if self._lastScan and t and t - self._lastScan < SCAN_S then return end
    self._lastScan = t
    -- On a boat or zeppelin every crate aboard moves with it: no fixed position.
    if onTransport() then return end
    local O = AA.Obstacles
    if not (O and O.Scan) then return end
    local map
    pcall(function() map = AA.Nav and AA.Nav.ResolveMapId and AA.Nav:ResolveMapId() end)
    if type(map) ~= "number" then return end
    local flavour
    pcall(function() flavour = AA.Flavour:Get() end)
    local okS, list = pcall(O.Scan, O, t)
    if not okS or type(list) ~= "table" then return end
    for i = 1, #list do
        local o = list[i]
        pcall(M.Observe, self.state, { map = map, flavour = flavour, entry = o.id, name = o.name, t = o.t,
            x = o.x, y = o.y, z = o.z, r = o.r, h = o.h })
    end
end

-- Send the next batch when it is due (or now, on logout / unload).
function R:Flush(t, force)
    local st = self.state
    if not M.Due(st, t, force) then return false end
    local token, flavour
    pcall(function() token = AA.Auth:GetSessionToken() end)
    if type(token) ~= "string" or token == "" then return false end
    pcall(function() flavour = AA.Flavour:Get() end)
    if type(flavour) ~= "string" or flavour == "" then return false end
    local batch = M.Take(st, t)
    if not batch then return false end
    local json, http = Host.Utils and Host.Utils.JSON, Host.HTTP
    local okP = pcall(function()
        local body = json.encode({ session_token = token, flavour = flavour, objects = batch })
        http:POST(URL, body, function(status)
            -- Only the batch still in flight: an unload may have moved on.
            if st.inflight == batch then pcall(M.Done, st, status == 200) end
        end)
    end)
    if not okP then pcall(M.Done, st, false) end
    return true
end

function R:Tick()
    local t = now()
    pcall(R.Scan, R, t)
    pcall(R.Flush, R, t, false)
end

function R:Start()
    if self._ticker then return end
    local T = C_Timer
    if type(T) == "table" and type(T.NewTicker) == "function" then
        pcall(function() self._ticker = T.NewTicker(TICK_S, function() pcall(R.Tick, R) end) end)
    end
    if not self._frame then
        local mk = (type(Host.CreateEventFrame) == "function" and Host.CreateEventFrame) or CreateFrame
        if type(mk) == "function" then
            local okF, f = pcall(mk, "Frame")
            if okF and f then
                pcall(f.SetScript, f, "OnEvent", function() pcall(R.Flush, R, now(), true) end)
                self._frame = f
            end
        end
    end
    if self._frame then pcall(self._frame.RegisterEvent, self._frame, "PLAYER_LOGOUT") end
end

function R:Stop()
    if self._ticker then pcall(function() self._ticker:Cancel() end) end
    self._ticker = nil
    if self._frame then pcall(self._frame.UnregisterEvent, self._frame, "PLAYER_LOGOUT") end
    pcall(R.Flush, R, now(), true)
end

function R:SetEnabled(on)
    pcall(function() AA.Config:Set(CFG_ON, on and true or false) end)
    if not on then pcall(M.Clear, self.state) end
end

-- === PANEL ================================================================

local Panel = { frame = nil }

function Panel:Create(parent)
    local f = CreateFrame("Frame", nil, parent)
    f:SetAllPoints()

    local head = AA.UI.Heading(f, { label = "Object Recorder" })
    head:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -14)

    local blurb = AA.UI.Label(f, { label = DESCRIPTION, width = 420 })
    blurb:SetPoint("TOPLEFT", head, "BOTTOMLEFT", 0, -6)

    local toggle = AA.UI.Checkbox(f, {
        label    = "Record objects",
        value    = enabled(),
        tooltip  = "Untick to stop recording and sending objects. To stop the plugin loading "
                .. "at all, click its star off in the Scripts tab.",
        onChange = function(v) R:SetEnabled(v) end,
    })
    toggle:SetPoint("TOPLEFT", blurb, "BOTTOMLEFT", 0, -12)

    local stats = AA.UI.Label(f, { label = "", width = 420 })
    stats:SetPoint("TOPLEFT", toggle, "BOTTOMLEFT", 0, -12)
    local function refresh()
        local st = R.state
        pcall(function()
            stats:SetText(string.format("This session: %d objects seen, %d sent, %d waiting%s.",
                st.seenN, st.sent, #st.queue + (st.inflight and #st.inflight or 0),
                st.dropped > 0 and string.format(", %d over the session cap", st.dropped) or ""))
        end)
    end
    refresh()
    pcall(function() f:SetScript("OnShow", refresh) end)

    self.frame = f
    return f
end

script:OnLoad(function()
    R:Start()
    if AA.MainWindow then
        pcall(function() AA.MainWindow:RegisterPanel(PANEL_NAME, Panel, true) end)
    end
end)

script:OnUnload(function()
    R:Stop()
    if AA.MainWindow then
        pcall(function() AA.MainWindow:UnregisterPanel(PANEL_NAME) end)
    end
end)

return script
