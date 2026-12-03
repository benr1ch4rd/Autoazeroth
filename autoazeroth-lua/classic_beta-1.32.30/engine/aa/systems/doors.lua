-- aa/systems/doors.lua
-- Doors and gates as first-class obstacles.
--
-- === WHY THIS EXISTS ======================================================
--
-- Owner, 2026-09-10, Black Rook Hold Arena (map 1504): "there are 3 gates, but
-- only 2 open. it gets stuck on the one gate in the middle that never opens...
-- it thinks it can run / cast through the middle gate, and it CAN NOT".
--
-- NO NAVMESH CAN ANSWER THAT. The pre-bake grid and EZNav's .mmtile are both
-- baked STATIC geometry; a gate is a dynamic GameObject, so at bake time the
-- opening is plain walkable floor. Swapping nav backends changes nothing.
-- TrinityCore hits the identical wall and needs a separate DynamicMapTree keyed
-- on gameobject state to answer it -- and this repo's own AANav share proves the
-- gap is not filled server-side either: \\aanav\objects holds an overlay for
-- maps 0, 1, 530 and 571 only. No arenas.
--
-- aa/systems/steering.lua's DO NOT WALK AT A WALL guard already stops the bot
-- WALKING into a closed gate, using TraceLine (the client's own collision, which
-- is correct for static and dynamic alike). That is the behavioural fix and it
-- needs nothing from this file.
--
-- What this file adds is knowing a door is there BEFORE a destination is chosen,
-- and answering "is that unit behind a closed gate" without a trace per unit.
--
-- === WHAT IS DELIBERATELY NOT HERE YET ====================================
--
-- THE CLOSED BIT IS NOT NAMED, because it has never been WATCHED CHANGING.
-- aa/systems/object_manager.lua:504-512 carries the rule and the scar:
--
--     "GAMEOBJECT bits are NOT named, deliberately ... four samples with no
--      controlled state change is not evidence of meaning. Naming them from the
--      enum anyway is precisely how the depleted-node flag shipped wrong TWICE
--      and was reverted both times -- the named accessors looked right and were
--      not ... a bit earns a name only once it has been watched changing on the
--      same object across a known transition."
--
-- Measured so far: a Door reads DynamicFlags 0x8200 against 0x8000 for every
-- other gameobject. Whether 0x0200 is "closed", "openable", or something else
-- is UNKNOWN, and an arena gate opening is the perfect controlled transition to
-- settle it -- one instant, known cause, three doors of which two change and one
-- does not.
--
-- So this file CAPTURES that transition and does not act on it. Capture ships
-- first, the rule ships second, once the log says which bit moved. That is the
-- same order arena_nav.lua's ARENA_EXTENT capture used.
local Host, AA = ...

local Doors = { name = "Doors" }
AA.Doors = Doors

-- Door is GameObject type 0 (aa/ported/utils/lists.lua:61).
local GO_TYPE_DOOR = 0

-- How long after arena entry we watch. The gates open ~20s in; 90s covers a slow
-- load and a long prep without watching for the whole match.
local WATCH_SECS = 90
local POLL = 0.2

local watchers = nil      -- ptr -> { name, base, seen }
local watchTicker = nil
local watchUntil = 0

local function goType(o)
    local ok, v = pcall(function() return o.gameObjectType end)
    if ok and v ~= nil then return tonumber(v) end
    return nil
end

local function ptrOf(o)
    return rawget(o, "truePointer") or rawget(o, "pointer")
end

-- Every Door-type gameobject the object manager can currently see.
--
-- NOTE the object manager's own caveat: the gameobjects bucket is NOT
-- distance-sorted, so this SKIPS entries it cannot read rather than breaking
-- out of the loop -- breaking would silently truncate the list at the first
-- unreadable object.
function Doors:Nearby()
    local out = {}
    local OM = AA.ObjectManager
    if not OM then return out end
    local ok, list = pcall(function() return OM:List("objects") end)
    if not ok or type(list) ~= "table" then return out end
    for _, o in ipairs(list) do
        if goType(o) == GO_TYPE_DOOR then out[#out + 1] = o end
    end
    return out
end

-- === THE CAPTURE =========================================================
--
-- Snapshots every visible Door on arena entry and logs any field that changes
-- during the prep window. One line per change, naming the door, the reader and
-- the bits that went in and out -- which is exactly what is needed to name the
-- closed bit honestly, and nothing more.
function Doors:StartCapture(seconds)
    self:StopCapture()
    local OM = AA.ObjectManager
    if not OM or not OM._snapshotFlags then return false end

    local doors = self:Nearby()
    if #doors == 0 then
        AA.Log:Debug("Doors", "no doors visible, nothing to capture.")
        return false
    end

    watchers = {}
    for _, o in ipairs(doors) do
        local ptr = ptrOf(o)
        if ptr then
            local name = "?"
            pcall(function() name = tostring(o.name or "?") end)
            local okSnap, base = pcall(function() return OM:_snapshotFlags(ptr) end)
            if okSnap and base then
                watchers[ptr] = { name = name, base = base, obj = o }
            end
        end
    end

    local n = 0
    for _ in pairs(watchers) do n = n + 1 end
    if n == 0 then watchers = nil return false end

    watchUntil = ((GetTime and GetTime()) or 0) + (seconds or WATCH_SECS)
    AA.Log:Info("Doors", "watching %d door(s) for %ds, capturing the open transition.",
        n, seconds or WATCH_SECS)

    watchTicker = C_Timer.NewTicker(POLL, function()
        if ((GetTime and GetTime()) or 0) > watchUntil then
            Doors:StopCapture()
            return
        end
        pcall(function()
            for ptr, w in pairs(watchers) do
                local now = OM:_snapshotFlags(ptr)
                for reader, after in pairs(now.named) do
                    local before = w.base.named[reader]
                    if before ~= after then
                        AA.Log:Info("Doors",
                            "DOOR_STATE %s | %s: 0x%X -> 0x%X | delta 0x%X",
                            w.name, reader, before or 0, after or 0,
                            bit and bit.bxor(before or 0, after or 0)
                                or ((before or 0) + (after or 0)))
                        w.base.named[reader] = after
                    end
                end
            end
        end)
    end)
    return true
end

function Doors:StopCapture()
    if watchTicker then
        pcall(function() watchTicker:Cancel() end)
        watchTicker = nil
    end
    watchers = nil
end

-- Arena entry is the trigger, matching how ArenaNav:NotePlayed hooks the same
-- moment. PLAYER_ENTERING_WORLD fires on the load into the arena instance; the
-- gates are still shut for ~20s after it, so the snapshot lands BEFORE the
-- transition rather than after it, which is the whole point.
--
-- Host.CreateEventFrame, not AA.onEvent: this is aa/systems/, where the second
-- vararg `AA` is the HOST table. AA.onEvent lives on the ENGINE table and is
-- nil here -- the three-table trap that cost copy_box.lua a shipped bug.
function Doors:Init()
    if self._inited then return end
    self._inited = true

    local f = Host.CreateEventFrame("Frame")
    f:RegisterEvent("PLAYER_ENTERING_WORLD")
    f:SetScript("OnEvent", function()
        local ok, inInstance, kind = pcall(IsInInstance)
        if not ok then return end
        if inInstance and kind == "arena" then
            -- One second of grace: the object manager is populated from the
            -- engine's own sweep, and at the instant of the load event the
            -- gameobject bucket is usually still empty.
            C_Timer.After(1.0, function() pcall(function() Doors:StartCapture() end) end)
        else
            Doors:StopCapture()
        end
    end)
end

return true
