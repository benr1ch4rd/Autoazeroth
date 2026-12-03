-- aa/classic/auras.lua -- which auras are on which unit, whoever put them
-- there, learned from the combat log.
--
-- === WHY IT IS SEPARATE FROM CombatAuras ================================
--
-- aa/systems/combat_auras.lua answers "what are MY dots and MY buffs", and
-- drops everything else on purpose (its ownership filter): a rotation asks
-- about its own auras and tracking every mob in range would grow without
-- bound. A rotation also needs to know what is on the ENEMY it is fighting
-- that someone else applied (a Hunter's Concussive Shot, a Sap, a Vanish
-- fading, an immunity bubble) and what is on a party member. The unit-aura
-- API refuses those for the whole of combat, and a unit with no token cannot
-- be asked at all. So this module keeps EVERY aura the log shows, per GUID,
-- with NO ownership filter, and bounds its own memory instead (below).
--
-- === WHAT IT CANNOT KNOW, AND SAYS SO ===================================
--
-- POSITIVE EVIDENCE ONLY. A record means "this aura was SEEN to go on". The
-- absence of a record proves NOTHING: the aura may have been there before we
-- were in log range, or the unit may be out of range now. Has() == false means
-- "not seen", never "not there"; a caller must not treat it as a definite
-- negative.
--
--   * An aura applied before we were in range has no record.
--   * A removal we did not see (the unit walked out of range) leaves a record
--     that EXPIRES on its own: at the data's duration, or after 120 seconds
--     when the data has none. Without that a stale aura would be believed for
--     the rest of the session.
--   * Durations are the DB2 base (AA.SpellData.Duration); haste-scaled
--     periodic effects, talents that lengthen an aura and diminishing returns
--     are not modelled, so Remains() can be off. 999 (UNKNOWN_REMAINS) means
--     live with no known or a permanent duration.
--
-- Memory is bounded without a filter: every 30 seconds of events dead records
-- and empty GUIDs are dropped, and when more than 400 GUIDs are held the ones
-- least recently written are dropped until 300 remain.
local Host, AA = ...
-- These natives are on AA.Native, not on the real _G (boot.lua). Resolved at call time,
-- so an absent one behaves as before: issecretvalue -> false, the others raise.
local function secretunwrap(...)
    local f = (AA and AA.Native and AA.Native.secretunwrap) or (AA and AA.Host and AA.Host.secretunwrap)
    return f(...)
end
local function issecretvalue(...)
    local f = (AA and AA.Native and AA.Native.issecretvalue) or (AA and AA.Host and AA.Host.issecretvalue)
    if f then return f(...) end
    return false
end

local Auras = {}
AA.ClassicAuras = Auras

local store = {}     -- guid -> { [spellId] = { at, dur, src, harmful, stacks } }
local written = {}   -- guid -> sequence number of its last write
local seq = 0
local held = 0       -- number of guids in store

local UNKNOWN_REMAINS = 999
Auras.UNKNOWN_REMAINS = UNKNOWN_REMAINS

local NO_DURATION = 120     -- seconds an aura of unknown duration is believed
local SWEEP_EVERY = 30      -- seconds of events between sweeps
local MAX_GUIDS = 400
local KEEP_GUIDS = 300

local CLEU_SRC, CLEU_DST, CLEU_SPELL_ID, CLEU_AURA_TYPE, CLEU_AMOUNT = 4, 8, 12, 15, 16

local APPLY = {
    SPELL_AURA_APPLIED = true,
    SPELL_AURA_REFRESH = true,
    SPELL_AURA_APPLIED_DOSE = true,
}
local REMOVE = {
    SPELL_AURA_REMOVED = true,
    SPELL_AURA_BROKEN = true,
    SPELL_AURA_BROKEN_SPELL = true,
}

local function now()
    return (GetTime and GetTime()) or 0
end

-- GUIDS, IDS AND SUBEVENTS CAN ALL ARRIVE SECRET. Everything is laundered
-- before it is compared or used as a key; a refusal reads as "no value".
local function clean(v)
    if issecretvalue and issecretvalue(v) then
        local ok, u = pcall(secretunwrap, v)
        if ok then return u end
        return nil
    end
    return v
end

local function str(v)
    local u = clean(v)
    if type(u) == "string" then return u end
    return nil
end

local function num(v)
    local u = clean(v)
    if type(u) == "number" then return u end
    return nil
end

-- Resolved on use, never captured: spell_data.lua loads BEFORE this file, but
-- only the lists (and spell_classification) load after it.
-- Seconds; -1 = permanent; nil = unknown.
local function durationOf(id)
    local SD = AA.SpellData
    if not (SD and SD.Duration) then return nil end
    local ok, d = pcall(SD.Duration, id)
    if not (ok and type(d) == "number") then return nil end
    if d > 0 then return d end
    if d < 0 then return -1 end
    return nil
end

-- The time after which the record is no longer believed (math.huge = never).
local function deadAt(rec)
    local d = rec.dur
    if d == nil then return rec.at + NO_DURATION end
    if d < 0 then return math.huge end
    return rec.at + d
end

local function isLive(rec, t)
    return t <= deadAt(rec)
end

local function forget(guid)
    if store[guid] then held = held - 1 end
    store[guid], written[guid] = nil, nil
end

local function touch(guid)
    seq = seq + 1
    written[guid] = seq
end

local function slotFor(guid)
    local mine = store[guid]
    if not mine then
        mine = {}
        store[guid] = mine
        held = held + 1
    end
    return mine
end

-- A live record, or nil. A dead one is deleted when touched.
local function live(guid, id)
    local mine = type(guid) == "string" and store[guid]
    local rec = mine and mine[id]
    if not rec then return nil end
    if not isLive(rec, now()) then
        mine[id] = nil
        if next(mine) == nil then forget(guid) end
        return nil
    end
    return rec
end

local lastSweep = 0
local function sweep(t)
    for g, mine in pairs(store) do
        for id, rec in pairs(mine) do
            if not isLive(rec, t) then mine[id] = nil end
        end
        if next(mine) == nil then forget(g) end
    end
end

local function bound()
    if held <= MAX_GUIDS then return end
    local order = {}
    for g in pairs(store) do order[#order + 1] = g end
    table.sort(order, function(a, b) return (written[a] or 0) > (written[b] or 0) end)
    for i = KEEP_GUIDS + 1, #order do forget(order[i]) end
end

local function prune(t)
    if t - lastSweep >= SWEEP_EVERY then
        lastSweep = t
        sweep(t)
    end
    bound()
end

local function onLog(info, rawSub, rawSrc, rawDst)
    if type(info) ~= "table" then return end
    local sub = str(rawSub)
    if not sub then return end
    local t = now()

    if sub == "UNIT_DIED" or sub == "UNIT_DESTROYED" then
        local dst = str(rawDst) or str(info[CLEU_DST])
        if dst then forget(dst) end
        prune(t)
        return
    end

    local isApply, isRemove = APPLY[sub], REMOVE[sub]
    if not (isApply or isRemove or sub == "SPELL_AURA_REMOVED_DOSE") then return end

    local dst = str(rawDst) or str(info[CLEU_DST])
    local id = num(info[CLEU_SPELL_ID])
    if not (dst and id) then return end

    if isRemove then
        local mine = store[dst]
        if mine then
            mine[id] = nil
            if next(mine) == nil then forget(dst) end
        end
    elseif sub == "SPELL_AURA_REMOVED_DOSE" then
        local rec = live(dst, id)
        if rec then
            local amount = num(info[CLEU_AMOUNT])
            if amount and amount > 0 then
                rec.stacks = amount
            elseif rec.stacks > 1 then
                rec.stacks = rec.stacks - 1
            end
            touch(dst)
        end
    else
        local src = str(rawSrc) or str(info[CLEU_SRC])
        local kind = str(info[CLEU_AURA_TYPE])
        local amount = num(info[CLEU_AMOUNT])
        local mine = slotFor(dst)
        local prev = mine[id]
        local stacks
        if amount and amount > 0 then
            stacks = amount
        elseif sub == "SPELL_AURA_REFRESH" and prev then
            -- A refresh re-arms the timer without restating the stacks.
            stacks = prev.stacks
        else
            stacks = 1
        end
        local harmful
        if kind == "DEBUFF" then harmful = true
        elseif kind == "BUFF" then harmful = false
        elseif prev then harmful = prev.harmful end
        -- An existing record is updated in place, not replaced: a refresh is
        -- the common case and each one used to allocate a table.
        local rec = prev or {}
        rec.at = t
        rec.dur = durationOf(id)
        rec.src = src or (prev and prev.src)
        rec.harmful = harmful
        rec.stacks = stacks
        mine[id] = rec
        touch(dst)
    end
    prune(t)
end
Auras._onLog = onLog

-- How many GUIDs the store HOLDS, dead records included (a test hook: Dump
-- skips dead records, so it cannot show whether the sweep ran).
function Auras:_Held()
    local n = 0
    for _ in pairs(store) do n = n + 1 end
    return n
end

function Auras:Has(guid, id)
    return live(guid, id) ~= nil
end

-- 0 = no live record; UNKNOWN_REMAINS = live, duration unknown or permanent.
function Auras:Remains(guid, id)
    local rec = live(guid, id)
    if not rec then return 0 end
    if rec.dur == nil or rec.dur < 0 then return UNKNOWN_REMAINS end
    local left = (rec.at + rec.dur) - now()
    if left < 0 then left = 0 end
    return left
end

function Auras:Source(guid, id)
    local rec = live(guid, id)
    return rec and rec.src or nil
end

function Auras:Stacks(guid, id)
    local rec = live(guid, id)
    return rec and rec.stacks or 0
end

function Auras:Harmful(guid, id)
    local rec = live(guid, id)
    if not rec then return nil end
    return rec.harmful
end

-- fn(spellId, record) for every live record on the GUID; stops when fn
-- returns true.
function Auras:Each(guid, fn)
    if type(guid) ~= "string" or type(fn) ~= "function" then return end
    local mine = store[guid]
    if not mine then return end
    local t = now()
    local ids = {}
    for id in pairs(mine) do ids[#ids + 1] = id end
    for i = 1, #ids do
        local rec = mine[ids[i]]
        if rec and isLive(rec, t) then
            if fn(ids[i], rec) == true then return end
        end
    end
end

function Auras:Forget(guid)
    if type(guid) == "string" then forget(guid) end
end

function Auras:Dump()
    local n, out = 0, {}
    local t = now()
    for g, mine in pairs(store) do
        local parts = {}
        for id, rec in pairs(mine) do
            if isLive(rec, t) then
                parts[#parts + 1] = ("%s x%d"):format(tostring(id), rec.stacks or 1)
            end
        end
        if #parts > 0 then
            n = n + 1
            table.sort(parts)
            out[#out + 1] = ("%s  %s"):format(g, table.concat(parts, ", "))
        end
    end
    table.sort(out)
    return n, table.concat(out, "\n")
end

-- Straight onto the Classic-native log, as cc.lua and casts.lua do. On retail
-- that log never starts, so this module is inert there.
Auras.subscribed = false
local CL = AA.ClassicCombatLog
if CL and CL.Subscribe then
    local handle = CL:Subscribe(onLog)
    if handle then
        Auras.subscribed = true
        Auras.handle = handle
    end
end

return Auras
