-- aa/classic/casts.lua -- who is casting what, what they cast lately, and
-- what is on cooldown, learned from the combat log.
--
-- === WHY IT IS LEARNED AND NOT READ =====================================
--
-- The client answers UnitCastingInfo only for a unit that has a TOKEN, and most
-- units in a fight have none (MEASURED 2026-10-06: Blizzard Unit* calls given a
-- raw pointer return nothing). The combat log names every caster by GUID. So
-- this module keeps, per GUID:
--
--   the cast in progress   SPELL_CAST_START, or SPELL_CAST_SUCCESS of a channel
--   recent completed casts SPELL_CAST_SUCCESS, newest first, a short ring
--   cooldown expiries      SPELL_CAST_SUCCESS + GetSpellBaseCooldown
--   interrupt lockouts     SPELL_INTERRUPT
--
-- aa/classic/framework.lua asks it by GUID when a unit has no token.
--
-- === WHAT IT CANNOT KNOW, AND SAYS SO ===================================
--
--   * A cast that began before we were in log range has no record.
--   * A cast's END is not always shown (the caster walked out of range), so a
--     record EXPIRES on its own: expected length plus a second, or 13 seconds
--     when the data has no length. Without that a stale "casting" would gate
--     an interrupt for the rest of the fight.
--   * Cast lengths are the DB2 base (AA.SpellData.CastTime); haste and
--     pushback are not modelled, so Remains() can be off by a few tenths.
--   * A cooldown is known only for a spell this unit was SEEN to cast, and
--     only when the client gave a base cooldown. nil is "cannot tell".
--   * NOT MEASURED on 1.60 as of 2026-10-07: the SPELL_INTERRUPT and
--     SPELL_CAST_FAILED payloads. The standard layout is assumed ([12] the
--     interrupting spell, [15] the interrupted one, [17] its school) and every
--     field is optional here.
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

local Casts = {}
AA.ClassicCasts = Casts

local current = {}   -- guid -> { id, at, dur, channel }
local uses = {}      -- guid -> array, newest first, of { id, at, dst }
local cds = {}       -- guid -> { [spellId] = expiresAt }
local locks = {}     -- guid -> { till, school, by }
local touched = {}   -- guid -> last time anything was recorded for it

local MAX_USES = 8        -- completed casts remembered per unit
local NO_LENGTH = 12      -- seconds a cast of unknown length is believed
local GRACE = 1           -- seconds past the expected end before it expires
local MEMORY = 120        -- seconds an untouched guid is kept
local DEFAULT_WINDOW = 60

local CLEU_SPELL_ID, CLEU_EXTRA_ID, CLEU_EXTRA_SCHOOL = 12, 15, 17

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
-- only the lists (and spell_classification) load after it, and a module that
-- is replaced must be seen.
local function castTimeOf(id)
    local SD = AA.SpellData
    if not (SD and SD.CastTime) then return nil end
    local ok, c = pcall(SD.CastTime, id)
    if ok and type(c) == "number" and c > 0 then return c end
    return nil
end

local function durationOf(id)
    local SD = AA.SpellData
    if not (SD and SD.Duration) then return nil end
    local ok, d = pcall(SD.Duration, id)
    if ok and type(d) == "number" and d > 0 then return d end
    return nil
end

local function nameOf(id)
    local SD = AA.SpellData
    if not (SD and SD.Name) then return nil end
    local ok, n = pcall(SD.Name, id)
    if ok and type(n) == "string" then return n end
    return nil
end

-- The two list references are cached for one second: every SPELL_CAST_SUCCESS
-- asks for them, and each ask is a pcall'd engine call. An unavailable list is
-- cached too (as unavailable) and retried once the second has passed.
local LIST_CACHE_FOR = 1
local listCache = {}

local function list(name)
    local t = now()
    local c = listCache[name]
    if c and t >= c.at and t - c.at < LIST_CACHE_FOR then return c.v end
    local v
    local E = AA.Engine
    if E and type(E.GetList) == "function" then
        local ok, l = pcall(E.GetList, name)
        if ok and type(l) == "table" then v = l end
    end
    listCache[name] = { at = t, v = v }
    return v
end

-- The kickable-cast row for a spell: typed (heal / cc / damage ...) for a
-- player-class spell, a table of NPC-cast data (instance, gen ...) or an empty
-- one for an NPC cast that is merely known to be kickable, nil when the data
-- does not list it. The SECOND return says which list the row came from, "pvp"
-- or "pve": a pve row is an NPC cast whatever fields it carries.
function Casts:Row(id)
    if type(id) ~= "number" then return nil end
    local pvp = list("pvp_interrupts")
    if pvp and type(pvp[id]) == "table" then return pvp[id], "pvp" end
    local pve = list("pve_interrupts")
    if pve and pve[id] ~= nil then
        if type(pve[id]) == "table" then return pve[id], "pve" end
        return {}, "pve"
    end
    return nil
end

-- Is the spell in a kickable-cast list? true: listed. false: both lists were
-- readable and it is in neither. nil: the lists cannot be read (no GetList, it
-- threw, or it returned a non-table) -- also when only one list was readable
-- and the other might have held it. "Cannot tell" is not "not listed".
function Casts:Listed(id)
    if type(id) ~= "number" then return nil end
    local pvp = list("pvp_interrupts")
    if pvp and type(pvp[id]) == "table" then return true end
    local pve = list("pve_interrupts")
    if pve and pve[id] ~= nil then return true end
    if pvp and pve then return false end
    return nil
end

local function baseCooldown(id)
    local fn = GetSpellBaseCooldown
    if type(fn) ~= "function" then return nil end
    local ok, ms = pcall(fn, id)
    if not ok then return nil end
    ms = num(ms)
    if ms and ms > 0 then return ms / 1000 end
    return nil
end

local function forget(guid)
    current[guid], uses[guid], cds[guid], locks[guid], touched[guid] = nil, nil, nil, nil, nil
end

local lastPrune = 0
local function prune(t)
    if t - lastPrune < MEMORY then return end
    lastPrune = t
    for g, at in pairs(touched) do
        if t - at > MEMORY then forget(g) end
    end
end

local function pushUse(guid, id, t, dst)
    local ring = uses[guid]
    if not ring then ring = {} uses[guid] = ring end
    -- Reuse the oldest slot's table once the ring is full: a caster in a long
    -- fight would otherwise allocate one table per cast for ever.
    local slot = ring[MAX_USES] or {}
    for i = math.min(#ring, MAX_USES - 1), 1, -1 do ring[i + 1] = ring[i] end
    slot.id, slot.at, slot.dst = id, t, dst
    ring[1] = slot
end

local function onLog(info, rawSub, rawSrc, rawDst)
    local sub = str(rawSub)
    if not sub then return end
    local src, dst = str(rawSrc), str(rawDst)
    local t = now()

    if sub == "SPELL_CAST_START" then
        local id = num(info[CLEU_SPELL_ID])
        if id and src then
            current[src] = { id = id, at = t, dur = castTimeOf(id), channel = false }
            touched[src] = t
        end
    elseif sub == "SPELL_CAST_SUCCESS" then
        local id = num(info[CLEU_SPELL_ID])
        if id and src then
            local row = Casts:Row(id)
            if row and row.channel then
                -- A channel BEGINS with its success event.
                current[src] = { id = id, at = t, dur = durationOf(id), channel = true }
            else
                local cur = current[src]
                -- Only the cast that finished is cleared: an instant fired
                -- mid-cast (a trinket, a proc) must not erase a real cast.
                if cur and cur.id == id then current[src] = nil end
            end
            pushUse(src, id, t, dst)
            local cd = baseCooldown(id)
            if cd then
                local mine = cds[src]
                if not mine then mine = {} cds[src] = mine end
                mine[id] = t + cd
            end
            touched[src] = t
        end
    elseif sub == "SPELL_CAST_FAILED" then
        local id = num(info[CLEU_SPELL_ID])
        local cur = src and current[src]
        if cur and (id == nil or cur.id == id) then current[src] = nil end
    elseif sub == "SPELL_INTERRUPT" then
        if dst then
            current[dst] = nil
            local by = num(info[CLEU_SPELL_ID])
            local lockFor = by and durationOf(by)
            if lockFor then
                locks[dst] = { till = t + lockFor, school = num(info[CLEU_EXTRA_SCHOOL]), by = by }
                touched[dst] = t
            end
        end
    elseif sub == "UNIT_DIED" or sub == "UNIT_DESTROYED" then
        if dst then forget(dst) end
    end
    prune(t)
end
Casts._onLog = onLog

-- The cast in progress, or nil. EXPIRES ON ITS OWN -- see the header.
function Casts:Current(guid)
    if type(guid) ~= "string" then return nil end
    local cur = current[guid]
    if not cur then return nil end
    if now() > cur.at + (cur.dur or NO_LENGTH) + GRACE then
        current[guid] = nil
        return nil
    end
    return cur
end

-- Seconds left on it. nil when there is no cast OR its length is unknown; ask
-- Current() to tell those apart.
function Casts:Remains(guid)
    local cur = Casts:Current(guid)
    if not (cur and cur.dur) then return nil end
    local left = (cur.at + cur.dur) - now()
    if left < 0 then left = 0 end
    return left
end

function Casts:LastUse(guid)
    if type(guid) ~= "string" then return nil end
    local ring = uses[guid]
    local e = ring and ring[1]
    if not e then return nil end
    return e.id, e.at, e.dst
end

local function matches(id, want)
    local tw = type(want)
    if tw == "number" then return id == want end
    if tw == "table" then
        for i = 1, #want do
            if want[i] == id then return true end
        end
        return false
    end
    if tw == "string" then return nameOf(id) == want end
    return false
end

-- Seconds since this unit last completed a matching cast, within `window`.
function Casts:Used(guid, want, window)
    if type(guid) ~= "string" then return nil end
    local ring = uses[guid]
    if not ring then return nil end
    window = tonumber(window) or DEFAULT_WINDOW
    local t = now()
    for i = 1, #ring do
        local e = ring[i]
        local age = t - e.at
        if age > window then return nil end      -- newest first: the rest are older
        if matches(e.id, want) then return age end
    end
    return nil
end

-- Seconds left on a cooldown this unit was SEEN to start. nil = cannot tell.
function Casts:Cooldown(guid, id)
    if type(guid) ~= "string" or type(id) ~= "number" then return nil end
    local mine = cds[guid]
    local till = mine and mine[id]
    if not till then return nil end
    local left = till - now()
    if left < 0 then left = 0 end
    return left
end

-- Do two school masks share a bit? Plain arithmetic: this file is tested on a
-- bare Lua 5.1 with no bit library, and the masks are under 128.
local function overlaps(a, b)
    local bitv = 64
    while bitv >= 1 do
        local ina, inb = a >= bitv, b >= bitv
        if ina and inb then return true end
        if ina then a = a - bitv end
        if inb then b = b - bitv end
        bitv = bitv / 2
    end
    return false
end

-- The school mask recorded for a LIVE lockout on this guid, or nil: no live
-- lockout, or one whose school was never in the event.
function Casts:LockSchool(guid)
    if type(guid) ~= "string" then return nil end
    local l = locks[guid]
    if not l then return nil end
    if l.till - now() <= 0 then
        locks[guid] = nil
        return nil
    end
    if type(l.school) == "number" then return l.school end
    return nil
end

-- Seconds left on an interrupt lockout. 0 = none recorded (or over).
function Casts:LockRemains(guid, schoolMask)
    if type(guid) ~= "string" then return 0 end
    local l = locks[guid]
    if not l then return 0 end
    local left = l.till - now()
    if left <= 0 then
        locks[guid] = nil
        return 0
    end
    if type(schoolMask) == "number" and type(l.school) == "number"
        and not overlaps(l.school % 128, schoolMask % 128) then
        return 0
    end
    return left
end

function Casts:Forget(guid)
    if type(guid) == "string" then forget(guid) end
end

function Casts:Dump()
    local n, out = 0, {}
    for g in pairs(touched) do
        n = n + 1
        local cur = Casts:Current(g)
        if cur then
            out[#out + 1] = ("%s casting %s (%s)"):format(g, tostring(cur.id), tostring(nameOf(cur.id)))
        end
    end
    return n, table.concat(out, "\n")
end

-- Straight onto the Classic-native log, as cc.lua and immunity.lua do. On
-- retail that log never starts, so this module is inert there.
Casts.subscribed = false
local CL = AA.ClassicCombatLog
if CL and CL.Subscribe then
    local handle = CL:Subscribe(onLog)
    if handle then
        Casts.subscribed = true
        Casts.handle = handle
    end
end

return Casts
