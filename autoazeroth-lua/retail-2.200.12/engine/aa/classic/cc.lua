-- aa/classic/cc.lua -- crowd control and diminishing returns for Classic,
-- learned from the combat log.
--
-- === WHY IT IS LEARNED AND NOT READ =====================================
--
-- Every C_UnitAuras path is REFUSED for the whole of combat on this client, so
-- "is this target stunned" is a question the client will not answer for exactly
-- as long as the answer matters. It has to be inferred from
-- SPELL_AURA_APPLIED / _REFRESH / _REMOVED on the Classic-native log
-- (aa/classic/combatlog.lua) -- the same route aa/classic/immunity.lua takes,
-- and for the same reason. Do not "verify" anything here against an aura API:
-- it cannot answer, and a refusal is not a negative.
--
-- MEASURED LIVE 2026-09-22 on 1.60.1.69913, through a temporary subscriber on
-- AA.ClassicCombatLog (707 events, 228 of them SPELL_AURA_*):
--
--     SPELL_AURA_APPLIED  12=1460  13=Arcane Intellect  15=BUFF
--     SPELL_AURA_APPLIED  12=1229451  13=Boosted Rest   15=DEBUFF
--
-- so 12 is the spell id, 13 the name and 15 the aura type, exactly as
-- immunity.lua documents. That is the whole payload this file needs.
--
-- === TWO SEPARATE QUESTIONS, TWO SEPARATE DERIVATIONS ===================
--
-- A spell's CC STATE ("the unit is charmed") and its DR FAMILY ("the next one
-- of these is halved") are NOT the same fact, and deriving one from the other
-- is wrong on this build. MEASURED:
--
--     Seduction 6358 -> Mechanic 1 (charmed), DiminishType 32 (fear DR)
--
-- A single derivation would either call a charm a fear or file a fear under
-- charm DR. So STATE comes from SpellCategories.Mechanic and DR FAMILY comes
-- from SpellCategories.DiminishType, both read off this build's own DB2 extract
-- in aa/data/classic_beta/spell_classification.lua. Neither is inferred from
-- the other.
--
-- === WHY THE CLIENT'S OWN TABLES OUTRANK THE VENDORED CC LIST ===========
--
-- The vendored engine ships AA.Engine.ccDebuffs (aa/ported/utils/lists.lua), a
-- hand-curated spellId -> category map, and aa/ported/dep/dr.lua drives its DR
-- from it. MEASURED on this client:
--
--     ccDebuffs entries                                      393
--     ...that exist on build 69913 at all                     63
--     ...that do not (retail ids, meaningless here)          330
--     CC spells this build's DB2 knows that ccDebuffs does not  631
--
-- So the vendored list answers for 63 spells and is silent for 631, most of
-- which are the NPC stuns and roots a levelling character actually eats. It is
-- kept here as a LAST-RESORT fallback only, and this file works without it --
-- which is the point of the exercise.
--
-- Where the two disagree (12 spells), spot checks went the DB2 way every time:
-- the thrown bombs 4064-4069 are ccDebuffs "incapacitate" and Mechanic 12
-- (stunned); Gnomish Mind Control Cap 13181 is ccDebuffs "incapacitate" and
-- Mechanic 1 (charmed).
--
-- === WHY THE LIST `type` FIELD IS NOT TRUSTED FOR ROOTS =================
--
-- aa/data/classic_beta/lists_pvp.lua types Concussive Shot 5116 as "root".
-- MEASURED: its Mechanic is 11 (ensnared) -- a SNARE. The generator groups
-- Mechanic {7, 11} into one "root" type on purpose
-- (tools/gen_lists_spells_flavour.py:305), which is right for a DISPEL list
-- (you clean a snare the way you clean a root) and wrong for a CC STATE.
-- A rotation that reads `rooted` to decide whether a gap-closer is needed must
-- not be told a 50% slow is a root.
--
-- So the lists are consulted only where they are unambiguous: `type` "stun"
-- (MECH_STUN = {12}) and "silence" (MECH_SILENCE = {9}) map one-to-one onto a
-- single mechanic, and the `dr` field on pvp_interrupts is a DR family by
-- name. "bcc" is refused outright -- it covers Polymorph (incap), Howl of
-- Terror (fear) and Mind Control (mc) in one bucket, so it names no family.
--
-- === DIMINISHING RETURNS FOLLOW THE VENDORED MODEL EXACTLY ==============
--
-- aa/ported/dep/dr.lua is the reference and is not improved on here:
--
--   * the window is AA.Engine.drReset, MEASURED live as 18.45 on this client
--     (20.75 is the retail value and is not used here);
--   * DR halves on the FADE, not on the gain -- so the factor in force when a
--     CC lands is the stored one, and the first CC of a chain is always full;
--   * non-retail progression is 1 -> 0.5 -> 0.25 -> 0 (immune), i.e. halve
--     while above 0.25 and then drop to zero;
--   * a refresh halves immediately and restarts the window;
--   * knockback does not diminish, it goes straight to 0.
--
-- What is NOT carried across: the vendored getDRResetTime adds 3.55s for a
-- TRAINING DUMMY, which it learns from the object manager. That read is not
-- made here, so a dummy's window is modelled 3.55s short. Stated rather than
-- guessed at.
--
-- === "A NIL IS A QUESTION, NOT AN ANSWER" ===============================
--
-- Remains() returns nil -- not 0 -- when a CC is known to be ACTIVE but its
-- duration cannot be sourced (Kidney Shot 408 has no DB2 duration on this
-- build, because it scales with combo points). 0 would mean "it is over", and
-- it is not over. Callers that want a number must pick their own default and
-- pick it knowing which way it fails.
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

local CC = {}
AA.ClassicCC = CC

-- === STATE ==============================================================
--
-- states[guid][family] = { expiry, cap, spellId, applied, factor }
-- drs[guid][family]    = { diminished, reset }
--
-- Kept in two tables rather than one nested record because they have different
-- lifetimes: a CC state dies when the aura falls off, a DR entry has to OUTLIVE
-- it by the whole reset window -- that is the entire point of DR.
local states = {}
local drs = {}

-- Reset window when the engine table has not published drReset (this file loads
-- long before the vendored engine does). MEASURED value on this client.
local DEFAULT_DR_RESET = 18.45

-- HARD CEILING on a CC state whose SPELL_AURA_REMOVED never arrives -- the unit
-- walked out of combat-log range, or the log dropped the line. Without it a
-- stale "stunned" would outlive the fight and silently gate a rotation forever.
-- 65s is one step past the longest CC on this build (Mind Control 605 is 60s).
local STALE_CAP = 65

-- === MECHANIC -> CC STATE ===============================================
--
-- Keyed on the mechanic ID, never the name: 22/33/34/35 all read "infected" and
-- 25/29 both read "invulnerable" (spell_classification.lua header).
--
-- DELIBERATELY ABSENT, each because it is not a loss of control we should let a
-- rotation gate on:
--   4 distracted, 6 clumsy, 15 bleeding, 16 healing, 19 shielded, 21 mounted,
--   25/29 invulnerable, 26 interrupted, 28 discovery, 31 enraged, 32 wounded,
--   33/34/35 infected, 36 taunted
--   8  pacified -- blocks PHYSICAL attacks only; calling it a silence would
--      stop a caster that can still cast perfectly well
--   11 ensnared -- a SNARE. See the header: this is the Concussive Shot trap
--   27 dazed    -- also a snare
local MECH_STATE = {
    [3] = "disarm",    -- disarmed
    [10] = "incap",    -- asleep
    [17] = "incap",    -- polymorphed
    [14] = "incap",    -- incapacitated
    [12] = "stun",     -- stunned
    [5] = "fear",      -- fleeing
    [7] = "root",      -- rooted
    [30] = "incap",    -- sapped
    [20] = "incap",    -- shackled
    [13] = "incap",    -- frozen (Freezing Trap 3355; its DR agrees, 16 = mez)
    [23] = "fear",     -- turned (Turn Undead 2878; DR 32 = fear, so it agrees)
    [1] = "mc",        -- charmed
    [24] = "horror",   -- horrified
    [22] = "mc",       -- seduced
    [9] = "silence",   -- silenced
    [2] = "disorient", -- disoriented
    [18] = "incap",    -- banished
}

-- === SpellDiminish ID -> DR FAMILY ======================================
--
-- The SAME table tools/gen_lists_spells_flavour.py:314 uses, so what this file
-- computes and what the `dr` column of lists_pvp.lua holds are the same answer
-- from the same source -- a property that can be re-checked rather than
-- trusted. "incapacitate" is spelled "incap" here to match the attribute name
-- Awful exposes; NORMALIZE below maps the long spelling back.
local DR_BY_ID = {
    [1] = "root", [3] = "stun", [4] = "mc", [5] = "incap", [6] = "fear",
    [7] = "silence", [8] = "stun", [9] = "disorient", [10] = "stun",
    [12] = "cyclone", [13] = "root", [15] = "disarm", [18] = "knockback",
    [125] = "cyclone",
}

-- Vendored / list vocabulary -> ours. Only names that mean exactly one family
-- appear; anything ambiguous is absent and therefore refused.
local NORMALIZE = {
    stun = "stun", root = "root", silence = "silence", incap = "incap",
    incapacitate = "incap", disorient = "disorient", fear = "fear",
    mc = "mc", cyclone = "cyclone", horror = "horror", disarm = "disarm",
    knockback = "knockback",
    -- The vendored classic category list (aa/ported/dep/dr.lua:56) also carries
    -- these three. They are separate DR buckets there but the same STATE here.
    rndstun = "stun", rndroot = "root", charge = "stun",
    sleep = "incap", poly = "incap", sap = "incap",
}

-- DR families that are also a CC STATE. knockback and disarm are not: a
-- knocked-back unit is not under crowd control, and a disarm has its own
-- question ("can it still white-swing"), so neither seeds a state.
local DR_IS_STATE = {
    stun = true, root = true, silence = true, incap = true,
    disorient = true, fear = true, mc = true, cyclone = true,
}

local function now()
    return (GetTime and GetTime()) or 0
end

-- === LAUNDERING =========================================================
--
-- Combat-log arguments arrive SECRET on classic too (MD/classic_beta CBAPI-18,
-- 42 measured throws), and aa/classic/combatlog.lua hands info/info[2]/info[4]/
-- info[8] to subscribers UNTOUCHED. onLog below compares them and then uses
-- dstGuid and spellId as TABLE KEYS, and framework.lua notes for this very
-- dispatcher that "a secret used as a key forbids the whole table permanently".
--
-- The `type(spellId) ~= "number"` guard in onLog is NOT protection: type() of a
-- secret number answers "number", so the guard passes and the next use throws.
-- And because combatlog.lua pcalls each subscriber, that throw is swallowed --
-- CC learning would be silently dead with nothing in the log to say so.
--
-- framework.lua's helpers, copied rather than borrowed so this file does not
-- depend on AA.Classic having loaded first.
local function clean(v)
    if issecretvalue and issecretvalue(v) then return secretunwrap(v) end
    return v
end

local function num(v)
    local u = clean(v)
    return type(u) == "number" and u or nil
end

-- === LAZY SOURCE RESOLUTION =============================================
--
-- THIS FILE LOADS BEFORE ITS OWN DATA. aa/core/load_engine.lua req()s this at
-- ~line 223; spell_classification.lua is loaded at 581 and the lists at 396 and
-- 399. Capturing AA.SpellClassification at file scope would capture nil and
-- keep it for the session -- the same trap combatlog.lua documents for
-- CombatLogGetCurrentEventInfo. So everything is resolved on FIRST USE and
-- re-resolved until it answers.
--
-- MEASURED which table each lives on, because reading the wrong one returns nil
-- and nil means nothing: SpellClassification and SpellData are on the HOST
-- table (rawget(AA, ...) is non-nil), GetList is on the ENGINE table only
-- (AA.GetList is nil, AA.Engine.GetList is a function).
local SC, SD

local function sources()
    if not SC then SC = AA.SpellClassification end
    if not SD then SD = AA.SpellData end
    return SC
end

-- The lowest set bit of the DiminishType mask, as an index. Lua 5.1 on this
-- client has no bit library we can rely on, and the mask is small, so this
-- walks it. Identical rule to the generator: only the LOWEST bit is honoured,
-- because a spell in two DR categories is not something a single family can
-- express and picking one of two arbitrarily would be a guess.
local function lowBitIndex(mask)
    if type(mask) ~= "number" or mask <= 0 then return nil end
    local m = math.floor(mask)
    local b = 0
    while m % 2 == 0 do
        m = m / 2
        b = b + 1
        if b > 30 then return nil end
    end
    return b
end

-- The curated lists, read through the ENGINE table. Wrapped in pcall because
-- GetList is the vendored GUI's implementation until aa/systems/lists.lua
-- installs its seam, and a list that does not exist answers in three different
-- ways depending on which one is in place.
local function listEntry(var, spellId)
    local E = AA.Engine
    if not (E and type(E.GetList) == "function") then return nil end
    local row
    pcall(function()
        local l = E.GetList(var)
        if type(l) == "table" then row = l[spellId] end
    end)
    return (type(row) == "table") and row or nil
end

-- classCache[spellId] = { state = <family|false>, dr = <family|false> }
--
-- `false` rather than nil for "asked and the answer was no", so a spell that is
-- genuinely not CC costs one table read per event instead of a full resolve.
-- NOTHING IS CACHED BEFORE THE DATA LOADS, or the empty answers taken during
-- boot would be frozen in for the session.
local classCache = {}

local function resolveState(spellId)
    local m = SC and SC.mechanic and SC.mechanic[spellId]
    local s = m and MECH_STATE[m]
    if s then return s end

    -- No mechanic. MEASURED: Frost Nova 122 carries Mechanic 0 and roots
    -- through SPELL_AURA_MOD_ROOT, so its DR mask (1 = root) is the only thing
    -- in DB2 that says what it does.
    local bit = SC and SC.dr and lowBitIndex(SC.dr[spellId])
    local d = bit and DR_BY_ID[bit + 1]
    if d and DR_IS_STATE[d] then return d end

    -- Curated lists, unambiguous types only. See the header for why "root" and
    -- "bcc" are refused here.
    local row = listEntry("pvp_dispels", spellId) or listEntry("pve_debuffs", spellId)
    local t = row and row.type
    if t == "stun" or t == "silence" then return t end

    -- Last resort: the vendored retail CC list. 63 of its 393 ids exist on this
    -- build; this file is correct without it.
    local E = AA.Engine
    local ven = E and type(E.ccDebuffs) == "table" and E.ccDebuffs[spellId]
    return (type(ven) == "string" and NORMALIZE[ven]) or nil
end

local function resolveDR(spellId)
    local bit = SC and SC.dr and lowBitIndex(SC.dr[spellId])
    local d = bit and DR_BY_ID[bit + 1]
    if d then return d end

    local row = listEntry("pvp_interrupts", spellId)
    local named = row and type(row.dr) == "string" and NORMALIZE[row.dr]
    if named then return named end

    local E = AA.Engine
    local ven = E and type(E.ccDebuffs) == "table" and E.ccDebuffs[spellId]
    return (type(ven) == "string" and NORMALIZE[ven]) or nil
end

-- spellId -> stateFamily, drFamily. Either may be nil, and nil here honestly
-- means "no source on this build named one" -- never "it is not CC".
function CC:Classify(spellId)
    if type(spellId) ~= "number" then return nil, nil end
    local c = classCache[spellId]
    if c then
        return c.state or nil, c.dr or nil
    end
    if not sources() then
        -- Data not loaded yet. Answer without caching, so the real answer is
        -- still available once it is.
        return nil, nil
    end
    local s, d = resolveState(spellId), resolveDR(spellId)
    classCache[spellId] = { state = s or false, dr = d or false }
    return s, d
end

-- === DIMINISHING RETURNS ================================================

local function drResetWindow()
    local E = AA.Engine
    local v = E and tonumber(E.drReset)
    return v or DEFAULT_DR_RESET
end

-- Classic progression only: 1 -> 0.5 -> 0.25 -> 0. This module never runs on
-- retail, so the retail branch of aa/ported/dep/dr.lua:nextDR is not carried.
local function nextDR(current)
    if current > 0.25 then return current / 2 end
    return 0
end

local function drEntry(guid, family)
    local g = drs[guid]
    if not g then g = {}; drs[guid] = g end
    local e = g[family]
    if not e then e = { diminished = 1, reset = 0 }; g[family] = e end
    return e
end

-- === QUERIES ============================================================

local function record(guid, family)
    local g = states[guid]
    return g and g[family] or nil
end

-- Is this unit under this family of CC right now?
--
-- FALSE MEANS "NO RECORD OR THE RECORD HAS RUN OUT". It does not mean the unit
-- is controllable: we only see what the combat log showed us, and a CC applied
-- out of range was never shown. Callers must not read a false here as proof.
function CC:Is(guid, family)
    if type(guid) ~= "string" or type(family) ~= "string" then return false end
    local r = record(guid, family)
    if not r then return false end
    local t = now()
    local endsAt = r.expiry or r.cap
    if t >= endsAt then
        states[guid][family] = nil
        return false
    end
    return true
end

-- Seconds of this CC left.
--   0    -- not under it (no record, or the record expired)
--   n    -- under it, and the duration was sourced
--   nil  -- under it, and the duration was NOT sourced. A QUESTION, not a zero.
function CC:Remains(guid, family)
    if not CC:Is(guid, family) then return 0 end
    local r = record(guid, family)
    if not r or not r.expiry then return nil end
    local left = r.expiry - now()
    if left < 0 then return 0 end
    return left
end

-- Is a CC whose DR FAMILY is this one still sitting on the unit?
--
-- KEYED ON THE DR FAMILY OF THE RECORD, NOT ON ITS STATE NAME, and that is not
-- a detail: Seduction 6358 is STATE mc and DR FAMILY fear, so asking
-- Is(guid, "fear") would answer false while a Seduction is up and the fear DR
-- would be reported one step too generous. aa/ported/dep/dr.lua keys its
-- equivalent (cache.cc[normalizedDrType]) the same way. Caught by the offline
-- harness, which is exactly the case it was written for.
local function activeInDRFamily(guid, drFamily)
    local g = states[guid]
    if not g then return false end
    local t = now()
    for _, r in pairs(g) do
        if r.drFamily == drFamily and t < (r.expiry or r.cap) then return true end
    end
    return false
end

-- The multiplier the NEXT application of this family will get: 1, 0.5, 0.25 or
-- 0 (immune). Mirrors aa/ported/dep/dr.lua:dr -- including its step for a CC
-- that is STILL ON the unit, because that one has not faded yet and so has not
-- been counted into the stored value.
function CC:DR(guid, family)
    if type(guid) ~= "string" or type(family) ~= "string" then return 1 end
    local g = drs[guid]
    local e = g and g[family]
    local v = 1
    if e then
        if e.reset > now() then v = e.diminished else v = 1 end
    end
    if activeInDRFamily(guid, family) then v = nextDR(v) end
    return v
end

-- Seconds until this family's DR window resets. 0 means "not diminished".
--
-- The vendored module reports a full window while a CC of that family is still
-- on the unit, because the window only starts counting when it fades. Same
-- here, for the same reason.
function CC:DRRemains(guid, family)
    if type(guid) ~= "string" or type(family) ~= "string" then return 0 end
    local g = drs[guid]
    local e = g and g[family]
    local left = 0
    if e then
        left = e.reset - now()
        if left < 0 then left = 0 end
    end
    if left == 0 and activeInDRFamily(guid, family) then return drResetWindow() end
    return left
end

-- Is this unit under ANY tracked crowd control?
function CC:Any(guid)
    if type(guid) ~= "string" then return false end
    local g = states[guid]
    if not g then return false end
    for family in pairs(g) do
        if DR_IS_STATE[family] and CC:Is(guid, family) then return true end
    end
    return false
end

-- The spell id that applied this family's CC, for logging and for a caller that
-- wants to ask spell_data something about it. nil when not under it.
function CC:SourceSpell(guid, family)
    if not CC:Is(guid, family) then return nil end
    local r = record(guid, family)
    return r and r.spellId or nil
end

function CC:Forget(guid)
    if type(guid) == "string" then
        states[guid] = nil
        drs[guid] = nil
    end
end

-- === NAMED ACCESSORS ====================================================
--
-- Generated rather than written out, so the family list has exactly one
-- definition and a typo cannot produce a method that silently answers about the
-- wrong family. Each closure captures two upvalues (CC and `family`), which is
-- what keeps this file far under the 60-upvalue cap that drops a whole file.
local FAMILY_METHOD = {
    stun = "Stun", root = "Root", silence = "Silence", incap = "Incap",
    disorient = "Disorient", fear = "Fear", mc = "Mc", horror = "Horror",
    disarm = "Disarm", cyclone = "Cyclone", knockback = "Knockback",
}

for family, Name in pairs(FAMILY_METHOD) do
    CC[Name .. "Remains"] = function(_, guid) return CC:Remains(guid, family) end
    CC[Name .. "DR"] = function(_, guid) return CC:DR(guid, family) end
    CC[Name .. "DRRemains"] = function(_, guid) return CC:DRRemains(guid, family) end
end

-- The state booleans Awful names. Spelled out because their names are not a
-- mechanical transform of the family name (stun -> stunned, incap -> incap).
function CC:Stunned(guid)    return CC:Is(guid, "stun") end
function CC:Rooted(guid)     return CC:Is(guid, "root") end
function CC:Silenced(guid)   return CC:Is(guid, "silence") end
function CC:Incap(guid)      return CC:Is(guid, "incap") end
function CC:Disorient(guid)  return CC:Is(guid, "disorient") end
function CC:Feared(guid)     return CC:Is(guid, "fear") end
function CC:Charmed(guid)    return CC:Is(guid, "mc") end
function CC:Horrified(guid)  return CC:Is(guid, "horror") end
function CC:Disarmed(guid)   return CC:Is(guid, "disarm") end

-- === LEARNING FROM THE LOG ==============================================

-- The DR-aware modelled duration of an application.
--
-- The factor SHORTENS the model and can never lengthen it, which is the safe
-- direction: a CC modelled shorter than it is makes us act a moment early
-- (a wasted global), where one modelled longer makes us stand still through a
-- window that already ended.
local function durationOf(spellId, factor)
    if not SD or type(SD.Duration) ~= "function" then return nil end
    local d
    pcall(function() d = SD.Duration(spellId) end)
    if type(d) ~= "number" or d <= 0 then return nil end
    return d * factor
end

local function applyCC(guid, spellId, isRefresh)
    local family, drFamily = CC:Classify(spellId)
    if not family and not drFamily then return end

    -- DR bookkeeping first: the factor in force at THIS moment is the one this
    -- application gets, and the vendored model only halves it on a refresh.
    local factor = 1
    if drFamily then
        local e = drEntry(guid, drFamily)
        if e.reset <= now() then e.diminished = 1 end
        if drFamily == "knockback" then
            e.diminished = 0
            e.reset = now() + drResetWindow()
            factor = 1
        elseif isRefresh then
            e.diminished = nextDR(e.diminished)
            e.reset = now() + drResetWindow()
            factor = e.diminished
        else
            factor = e.diminished
        end
    end

    if not family then return end

    -- An application while already fully diminished is an IMMUNITY, not a CC.
    -- Recording it would gate a rotation on a stun that never landed.
    if factor <= 0 then return end

    local t = now()
    local dur = durationOf(spellId, factor)
    local g = states[guid]
    if not g then g = {}; states[guid] = g end
    g[family] = {
        expiry = dur and (t + dur) or nil,
        cap = t + STALE_CAP,
        spellId = spellId,
        applied = t,
        factor = factor,
        -- Carried on the record so DR can ask "is one of MINE still up" without
        -- re-classifying, and so a state/DR split like Seduction's stays split.
        drFamily = drFamily,
    }
end

local function removeCC(guid, spellId)
    local family, drFamily = CC:Classify(spellId)

    if family then
        local g = states[guid]
        -- Only clear when THIS spell is the one on record. Two stuns can overlap
        -- (a trinket proc landing under a Kidney Shot); the shorter one fading
        -- must not report the longer one gone.
        if g and g[family] and g[family].spellId == spellId then
            g[family] = nil
        end
    end

    if drFamily then
        local e = drEntry(guid, drFamily)
        e.reset = now() + drResetWindow()
        if drFamily == "knockback" then
            e.diminished = 0
        else
            e.diminished = nextDR(e.diminished)
        end
    end
end

-- Prune from inside the handler rather than from an OnUpdate frame: this file
-- already runs on every combat log line, so a counter costs nothing and one
-- fewer frame script is one fewer thing running while the player is idle.
local sincePrune = 0

local function prune()
    local t = now()
    for guid, fams in pairs(states) do
        local live = false
        for family, r in pairs(fams) do
            if t < (r.expiry or r.cap) then live = true else fams[family] = nil end
        end
        if not live then states[guid] = nil end
    end
    for guid, fams in pairs(drs) do
        local live = false
        for family, e in pairs(fams) do
            if t < e.reset then live = true else fams[family] = nil end
        end
        if not live then drs[guid] = nil end
    end
end

local function onLog(info, subevent, _, dstGuid)
    -- LAUNDER BEFORE THE FIRST COMPARISON. See the laundering note above: every
    -- line below either compares these or uses them as table keys.
    subevent = clean(subevent)
    dstGuid = clean(dstGuid)

    -- A unit's death ends everything we knew about it, and the server REUSES
    -- GUIDs after a despawn -- holding the record would report a brand new mob
    -- as stunned. Same rule, same reason as aa/classic/immunity.lua.
    if subevent == "UNIT_DIED" or subevent == "UNIT_DESTROYED" then
        CC:Forget(dstGuid)
        return
    end

    if subevent ~= "SPELL_AURA_APPLIED"
        and subevent ~= "SPELL_AURA_REFRESH"
        and subevent ~= "SPELL_AURA_REMOVED"
        and subevent ~= "SPELL_AURA_BROKEN"
        and subevent ~= "SPELL_AURA_BROKEN_SPELL" then
        return
    end

    if type(dstGuid) ~= "string" or dstGuid == "" then return end
    -- num() launders AND type-checks in one step. The bare `type(spellId) ~=
    -- "number"` test that used to stand here let a secret straight through.
    local spellId = num(info[12])
    if not spellId then return end

    sincePrune = sincePrune + 1
    if sincePrune >= 512 then
        sincePrune = 0
        prune()
    end

    if subevent == "SPELL_AURA_APPLIED" or subevent == "SPELL_AURA_REFRESH" then
        -- 15 is the aura type for both. A BUFF is never crowd control, and
        -- testing it here keeps every friendly buff in the zone out of the
        -- classifier.
        if clean(info[15]) ~= "DEBUFF" then return end
        applyCC(dstGuid, spellId, subevent == "SPELL_AURA_REFRESH")
    else
        -- NOT gated on the aura type. SPELL_AURA_BROKEN_SPELL carries an extra
        -- spell triple, so its aura type sits at 18, not 15 -- and the spell id
        -- at 12 already tells us whether this was a CC.
        removeCC(dstGuid, spellId)
    end
end

-- Diagnostics. Returns counts and a string; NOTHING HERE PRINTS, by design --
-- the bridge is how this is read, and the owner's chat frame is not a log.
function CC:Dump()
    local lines, n = {}, 0
    local t = now()
    for guid, fams in pairs(states) do
        local parts = {}
        for family, r in pairs(fams) do
            if t < (r.expiry or r.cap) then
                local left = r.expiry and string.format("%.1f", r.expiry - t) or "?"
                parts[#parts + 1] = family .. "(" .. left .. "s id=" .. tostring(r.spellId) .. ")"
            end
        end
        if #parts > 0 then
            n = n + 1
            table.sort(parts)
            lines[#lines + 1] = guid .. " -> " .. table.concat(parts, ", ")
        end
    end
    return n, table.concat(lines, "\n")
end

-- Which sources actually resolved, so "nothing is being tracked" can be told
-- apart from "the data never loaded". The second is a bug and the first is a
-- quiet fight, and they look identical from the outside without this.
function CC:Sources()
    sources()
    local E = AA.Engine
    return {
        spellClassification = (SC and SC.mechanic) and true or false,
        spellData = (SD and type(SD.Duration) == "function") and true or false,
        lists = (E and type(E.GetList) == "function") and true or false,
        vendoredCcDebuffs = (E and type(E.ccDebuffs) == "table") and true or false,
        drReset = drResetWindow(),
        subscribed = CC.subscribed and true or false,
    }
end

-- === SUBSCRIPTION =======================================================
--
-- Straight onto the Classic-native log, exactly as aa/classic/immunity.lua
-- does, with NO vendored-dispatcher fallback. That is deliberate: this module
-- exists to be Classic-native, the native log is registered by the time
-- load_engine.lua reaches this file (combatlog.lua is req()d two lines earlier),
-- and a silent second path is how two subscriptions end up double-counting the
-- same event. On retail ClassicCombatLog never starts, so this is inert there.
CC.subscribed = false

local CL = AA.ClassicCombatLog
if CL and CL.Subscribe then
    local handle = CL:Subscribe(onLog)
    if handle then
        CC.subscribed = true
        CC.handle = handle
    end
end

return CC
