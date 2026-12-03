-- aa/systems/unreachable.lua -- one list of what could not be walked to.
--
-- MEASURED 2026-10-10, reading the code: five systems each kept their own
-- idea of "we could not get there", and none told another.
--
--   Steering          refused a destination for 6 s (UNREACHABLE_S), and only
--                     Steering:MoveTo ever asked.
--   the quest engine  struck a POINT for 300 s after two dead ends -- and did
--                     not count "stuck" or "blocked: ..." as one (NAVEND);
--   the quest engine  retired a mob's GUID for 45 s (_stuck), on its own
--                     evidence only;
--   vendor travel     struck a row for "blocked: ..." and not for "stuck";
--   the node picker   knew none of it.
--
-- So a mob behind a fence was walked at until the stuck ladder gave up, the
-- move ended "stuck", nothing counted it, and the same mob was the nearest
-- one again on the next tick.
--
-- THIS MODULE PRESSES NO KEYS AND MAKES NO REQUESTS. It is told (Mark) and
-- asked (Check). Steering tells it how a move ended; every picker asks it
-- before choosing. A held target is SKIPPED -- the picker takes the next one --
-- never waited on. Runs offline: tools/test_unreachable.lua.
--
-- THE RULES
--   * WHAT. A spot YD across and Z_YD tall on one map, or -- when the caller
--     knows who it was walking to -- a GUID. A guid entry follows its mob: it
--     holds wherever the mob is, until the mob is seen more than MOVED_YD from
--     where it stood when it was marked. Then it is somewhere new and the
--     entry says nothing about it.
--   * HOW LONG. By failures in a row: 30 s, 2 min, 5 min (TTL). Short first on
--     purpose -- a patrol walks out from behind the fence, a door opens -- and
--     long only for what keeps failing. An entry that has lapsed is remembered
--     for FORGET_S, so the next failure there is the second and not the first.
--   * ARRIVING CLEARS IT. Standing within YD of a held spot, or reaching a held
--     mob, is the proof it can be reached.
--   * WHAT IS NOT COUNTED. Only "stuck", "blocked: ..." and "same route from
--     the same spot" are evidence about the place. "stopped", "paused", a move
--     taken over by another owner, a timeout -- those are about us. And nothing
--     is counted while navigation cannot route ANYWHERE (Blind): that is not
--     this spot's fault.
--   * SMALL AND FORGETFUL. MAX entries, pruned when one is written. Nothing is
--     saved: a new session starts clean. (AA.Blocked is the permanent list, and
--     it is about the obstacle; this one is about the destination.)
local Host, AA = ...

local Unreachable = {}

Unreachable.YD = 3              -- two targets this close are one spot ...
Unreachable.Z_YD = 6            -- ... unless a floor apart
Unreachable.MOVED_YD = 15       -- a marked mob seen further than this from its mark has moved
Unreachable.TTL = { 30, 120, 300 }
Unreachable.MAX = 64
Unreachable.SAME_FAIL_S = 3     -- two marks this close together are ONE failure
Unreachable.FORGET_S = 900      -- a lapsed entry still counts as "it failed before" this long

local entries = {}              -- a list: MAX is small, and "near" is not a key
local liveUntil = 0             -- the latest untilAt in it

local function now() return (GetTime and GetTime()) or 0 end

function Unreachable.Counts(reason)
    if type(reason) ~= "string" then return false end
    return reason == "stuck" or reason == "same route from the same spot"
        or reason:find("^blocked") ~= nil
end

-- Is navigation unable to route ANYWHERE right now? The quest engine's own
-- test when it is loaded (NAVEND.blind: no_tile / loading, a flavour mismatch,
-- or AA.Nav counting unanswered requests); otherwise the same reads made here.
-- Unreadable is "no": a nil is a question, and the question is "is nav blind".
function Unreachable.Blind()
    local QE = AA.QuestEngine
    local test = QE and QE._NAVEND and QE._NAVEND.blind
    if type(test) == "function" then
        local ok, blind = pcall(test)
        if ok then return blind and true or false end
    end
    local blind = false
    pcall(function()
        local N = AA.Nav
        if not N then return end
        if type(N._fails) == "number" and N._fails > 0 then blind = true end
        if N._lastError == "no_tile" or N._lastError == "loading" then blind = true end
        if N._flavourMismatch then blind = true end
    end)
    return blind
end

-- The map we are on, as AA.Nav names it, or nil.
--
-- Remembered for a second: a picker asks once per candidate, and the answer
-- behind this is a client call (GetInstanceInfo). Only a real answer is kept.
local mapMemo = { at = -1, id = nil }
function Unreachable.Map()
    local t = now()
    if mapMemo.id ~= nil and (t - mapMemo.at) >= 0 and (t - mapMemo.at) < 1 then return mapMemo.id end
    local map
    pcall(function() map = AA.Nav and AA.Nav.ResolveMapId and AA.Nav:ResolveMapId() end)
    if map ~= nil then mapMemo.at, mapMemo.id = t, map end
    return map
end

local function sameMap(a, b) return a == nil or b == nil or a == b end

local function near(e, x, y, z, yd)
    local dx, dy = e.x - x, e.y - y
    if (dx * dx + dy * dy) > (yd * yd) then return false end
    if type(z) == "number" and type(e.z) == "number" and math.abs(z - e.z) > Unreachable.Z_YD then
        return false
    end
    return true
end

-- The entry for this target, live or lapsed. A guid finds its own entry and
-- nothing else; a bare position finds the spot entry it falls in.
local function find(map, x, y, z, guid)
    for i = 1, #entries do
        local e = entries[i]
        if guid ~= nil then
            if e.guid == guid then return e, i end
        elseif e.guid == nil and type(x) == "number" and type(y) == "number"
            and sameMap(e.map, map) and near(e, x, y, z, Unreachable.YD) then
            return e, i
        end
    end
    return nil
end

local function prune(t)
    for i = #entries, 1, -1 do
        if (t - entries[i].untilAt) > Unreachable.FORGET_S then table.remove(entries, i) end
    end
    while #entries > Unreachable.MAX do
        local oldest = 1
        for i = 2, #entries do
            if entries[i].at < entries[oldest].at then oldest = i end
        end
        table.remove(entries, oldest)
    end
end

-- A move to (x, y, z) -- or to the unit `guid`, standing there -- failed for
-- `reason`. Returns the entry { untilAt, reason, fails, ... }, or nil when the
-- failure is not one that is counted. `map` nil = the map we are on.
function Unreachable:Mark(map, x, y, z, guid, reason)
    if not Unreachable.Counts(reason) then return nil end
    if type(guid) ~= "string" or guid == "" then guid = nil end
    local hasPos = type(x) == "number" and type(y) == "number"
    if not hasPos and not guid then return nil end
    if Unreachable.Blind() then return nil end
    if map == nil then map = Unreachable.Map() end
    local t = now()
    local e = find(map, x, y, z, guid)
    if e and (t - e.at) <= Unreachable.SAME_FAIL_S then
        -- The same failure, told again (the stuck ladder and the move's own
        -- ending both tell it). Not a second one.
        e.reason = reason
        return e
    end
    if not e then
        e = { map = map, guid = guid, fails = 0 }
        entries[#entries + 1] = e
    elseif (t - e.untilAt) > Unreachable.FORGET_S then
        e.fails = 0                                 -- too long ago to be "in a row"
    end
    if hasPos then e.x, e.y, e.z = x, y, z end
    e.fails = e.fails + 1
    e.reason, e.at = reason, t
    e.untilAt = t + Unreachable.TTL[math.min(e.fails, #Unreachable.TTL)]
    if e.untilAt > liveUntil then liveUntil = e.untilAt end
    prune(t)
    return e
end

-- Is this target held? nil, or the entry { untilAt, reason, fails }. Give the
-- guid when there is one, and the position when it can be read: a mob is held
-- by its own entry wherever it stands (until it has moved MOVED_YD from where
-- it was marked), and by a held SPOT while it stands on it.
function Unreachable:Check(map, x, y, z, guid)
    local t = now()
    if t >= liveUntil then return nil end          -- nothing live: the common case
    if map == nil then map = Unreachable.Map() end
    local hasPos = type(x) == "number" and type(y) == "number"
    if type(guid) == "string" and guid ~= "" then
        local e, i = find(map, nil, nil, nil, guid)
        if e and e.untilAt > t then
            -- Position unreadable = not known to have moved = still held.
            if hasPos and e.x and not near(e, x, y, nil, Unreachable.MOVED_YD) then
                table.remove(entries, i)
            else
                return e
            end
        end
    end
    if not hasPos then return nil end
    local e = find(map, x, y, z, nil)
    if e and e.untilAt > t then return e end
    return nil
end

-- We are standing at (x, y, z), and/or have reached `guid`: whatever is held
-- there can be reached after all.
function Unreachable:Arrived(map, x, y, z, guid)
    if #entries == 0 then return end
    if map == nil then map = Unreachable.Map() end
    local hasPos = type(x) == "number" and type(y) == "number"
    for i = #entries, 1, -1 do
        local e = entries[i]
        if (guid ~= nil and e.guid == guid)
            or (hasPos and e.guid == nil and e.x and sameMap(e.map, map)
                and near(e, x, y, z, Unreachable.YD)) then
            table.remove(entries, i)
        end
    end
end

-- Is anything held at all? Pickers ask this before reading a position for
-- every candidate.
function Unreachable:Any() return now() < liveUntil end

function Unreachable:Clear()
    entries = {}
    liveUntil = 0
end

-- Live entries, newest first.
function Unreachable:List()
    local t, out = now(), {}
    for i = 1, #entries do
        if entries[i].untilAt > t then out[#out + 1] = entries[i] end
    end
    table.sort(out, function(a, b) return a.at > b.at end)
    return out
end

-- === /aa unreachable =====================================================
-- `/aa unreachable` lists what is held and for how much longer;
-- `/aa unreachable clear` forgets all of it. Same shape as `/aa blocked`.
local function command(input)
    local cmd, arg = tostring(input or ""):lower():match("^%s*(%S+)%s*(%S*)")
    if cmd ~= "unreachable" then return end
    if arg == "clear" then
        Unreachable:Clear()
        AA.Log:Info("Unreachable", "List cleared.")
        return
    end
    local list, t = Unreachable:List(), now()
    AA.Log:Info("Unreachable", "%d unreachable target(s).", #list)
    for i = 1, #list do
        local e = list[i]
        local where = e.x and ("(%.0f, %.0f, %.0f)"):format(e.x, e.y, e.z or 0) or "(position unknown)"
        AA.Log:Info("Unreachable", "%s%s  %s  fails=%d  %.0f s left",
            e.guid and (tostring(e.guid) .. " at ") or "", where, tostring(e.reason),
            e.fails, e.untilAt - t)
    end
end
Unreachable.Command = command
if AA.Commands and AA.Commands.Register then
    pcall(function() AA.Commands:Register(command) end)
end

AA.Unreachable = Unreachable
return Unreachable
