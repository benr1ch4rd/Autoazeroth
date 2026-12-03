-- aa/systems/slave_guide.lua
-- AA.SlaveGuide -- which questing guide the master is on, as sent to slaves
-- (link code G). Pure: Pack / Unpack take and give plain values.
-- Wire: group|name  ("|" is not allowed inside either; rejected, not escaped)
local Host, AA = ...

local G = { name = "SlaveGuide" }

function G.Pack(group, name)
    if type(group) ~= "string" or type(name) ~= "string" then return nil end
    if group == "" or name == "" or group:find("|", 1, true) or name:find("|", 1, true) then return nil end
    return group .. "|" .. name
end

function G.Unpack(arg)
    if type(arg) ~= "string" then return nil end
    local group, name = arg:match("^([^|]+)|([^|]+)$")
    if not group then return nil end
    return { group = group, name = name }
end

-- === THE RESTEDXP ADDON ====================================================
-- Reached the way rxp_adapter.lua's RXP.RawGuide reaches it: _G.RXP, the addon
-- table, with .currentGuide.group / .name for the guide on screen and
-- :LoadGuideTable(group, name) to switch (RXPGuides/GuideWindow.lua ~1801).
-- Spike 2026-11-05 on Team: the call with the current group + name returned
-- without error and left no taint line in -Errors.

local function addon()
    local R = RXP
    if type(R) ~= "table" then return nil end
    return R
end

-- The guide RXP is showing, as strings, or nil (no addon, no current guide, or an
-- unreadable field -- a nil is a question, never "the master has no guide").
function G.ReadCurrent()
    local R = addon()
    if not R then return nil end
    local group, name
    local ok = pcall(function()
        local cur = R.currentGuide
        if type(cur) == "table" then group, name = cur.group, cur.name end
    end)
    if not ok or type(group) ~= "string" or type(name) ~= "string" then return nil end
    if group == "" or name == "" then return nil end
    return group, name
end

-- Only a definite "not in combat" lets us touch the addon. Secret numbers and
-- booleans may throw on compare, so the comparison is inside the pcall.
local function outOfCombat()
    local fn = UnitAffectingCombat
    if type(fn) ~= "function" then return false end
    local out = false
    pcall(function()
        local v = fn("player")
        if v == false or v == 0 then out = true end
    end)
    return out
end

-- Switch RXP to (group, name). "same" | "loaded" | "busy" | "fail", reason.
-- No call when it already matches; never in (or possibly in) combat.
function G:Apply(group, name)
    local R = addon()
    if not R or type(R.LoadGuideTable) ~= "function" then return "fail", "no RestedXP" end
    local cg, cn = G.ReadCurrent()
    if cg == group and cn == name then return "same" end
    -- Refused once for this exact guide: say so again without another check, call
    -- or log line, until a different guide is announced.
    local rf = G._refused
    if rf and rf.group == group and rf.name == name then return "fail", rf.why end
    if not outOfCombat() then return "busy" end
    local function refuse()
        G._refused = { group = group, name = name, why = "guide not available" }
        return "fail", "guide not available"
    end
    -- RXP's LoadGuide swaps in its EMPTY guide, without an error, when the guide is
    -- missing, internal, disabled or not active for this character (GuideWindow.lua
    -- ~1810). Check the same conditions first so a working guide is never replaced.
    local avail = false
    local okA = pcall(function()
        if type(R.GetGuideTable) ~= "function" then return end
        local g = R.GetGuideTable(group, name)
        if type(g) ~= "table" or g.internal or g.disabled then return end
        if not g.empty and type(R.IsGuideActive) == "function" and not R.IsGuideActive(g) then
            local ga = type(RXPCData) == "table" and RXPCData.GA
            if (g.farm and not ga) or (not g.farm and ga) then return end
        end
        avail = true
    end)
    if not okA or not avail then return refuse() end
    local ok, err = pcall(R.LoadGuideTable, R, group, name)
    if not ok then return "fail", tostring(err) end
    local ng, nn = G.ReadCurrent()
    if ng ~= group or nn ~= name then return refuse() end
    G._refused = nil
    if AA.Log and AA.Log.Info then pcall(AA.Log.Info, AA.Log, "SlaveGuide", "loaded guide %s", name) end
    return "loaded"
end

AA.SlaveGuide = G
return G
