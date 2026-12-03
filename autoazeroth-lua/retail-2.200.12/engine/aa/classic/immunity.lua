-- aa/classic/immunity.lua -- "this target is immune to that" for Classic.
--
-- Owner, 2026-09-22: "i noticed we were trying to cast immolate on a npc that
-- was immune to it, should this not be detected?"
--
-- === WHY IT WAS NOT, AND WHY IT MATTERED MORE THAN A WASTED CAST ========
--
-- Awful has a whole immunity family -- immuneMagic, immuneMagicDamage,
-- immuneMagicEffects, immunePhysical, immuneCC, magicDamageImmunityRemains and
-- the rest -- and retail's Spell.lua leans on it for fifteen separate refusals
-- ("Target immune to magic damage", ...). The Classic-native framework
-- implemented NONE of it, so nothing in the stack could even express the idea.
--
-- The consequence was not one wasted global. A priority list returns on the
-- first cast it issues, and needs() asks the aura tracker whether the dot is up:
--
--     debuffRemains(<never applied>) == 0     -- MEASURED, it is 0, not nil
--     needs() -> 0 < refresh -> TRUE forever
--
-- so an Immolate-immune target meant Immolate was re-issued every GCD and
-- NOTHING BELOW IT EVER RAN -- no Corruption, no Bane of Agony, no Shadow Bolt,
-- no wand. A total stall that looks like the bot "just standing there casting".
--
-- === HOW IT IS DETECTED HERE ============================================
--
-- On this client immunity cannot be READ -- every C_UnitAuras path is refused
-- for the whole of combat -- so it is LEARNED from the combat log instead, the
-- same way aa/systems/combat_auras.lua learns durations.
--
-- The subevent is SPELL_MISSED, NOT "SPELL_MISS". That is worth stating loudly:
-- an `== "SPELL_MISS"` comparison silently never matches, and a filter that
-- never matches is indistinguishable from a target that is never immune. The
-- same naming trap shipped a boolean pve_interrupts list that crashed the
-- interrupt system for a month.
--
-- Payload layout, from a live sample:
--
--     SPELL_MISSED   12 spellId  13 spellName  14 school  15 missType
--     SWING_MISSED   12 missType                            (no spell prefix)
--
-- === KEYED ON NAME, NOT ID, AND THAT IS A CLASSIC DECISION ==============
--
-- An id here is ONE RANK. Immolate is 348/707/1094/2941/... as the character
-- levels, so recording "guid X is immune to 707" would be re-learned from
-- scratch at every rank -- another full stall each time, on the same mob.
-- The name is stable across the whole chain, and the rotation framework already
-- binds spells by name for exactly this reason, so `spell.name` matches what is
-- recorded here without a lookup.
--
-- === WHAT IS DELIBERATELY *NOT* DONE ====================================
--
-- SCHOOL immunity is recorded but NOT enforced. One IMMUNE miss proves the
-- target refused THAT spell; concluding "immune to all Fire" from it is a guess,
-- and a wrong guess here blocks spells that would have worked -- a silent
-- downgrade that is harder to notice than the original bug. The data is kept so
-- the question can be settled with evidence later.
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

local Immunity = {}
AA.ClassicImmunity = Immunity

-- [guid] = { [spellName] = expiryTime }
local byGuid = {}
-- [guid] = { [schoolMask] = expiryTime }  -- recorded, not enforced. See above.
local schoolByGuid = {}

-- HOW LONG A LEARNED IMMUNITY IS TRUSTED.
--
-- Not forever: immunity on this client can be an AURA with a duration (an Ice
-- Block, a Divine Shield, a scripted phase), and a permanent record would refuse
-- the spell for the rest of that mob's life over a five-second bubble. Not
-- short either, or a genuinely immune mob is re-probed every few seconds and the
-- stall comes back in miniature.
local TTL = 60

local function now()
    return (GetTime and GetTime()) or 0
end

-- === LAUNDERING =========================================================
--
-- Combat-log arguments arrive SECRET on classic too (MD/classic_beta CBAPI-18,
-- 42 measured throws), and aa/classic/combatlog.lua hands info/info[2]/info[4]/
-- info[8] to subscribers UNTOUCHED. A secret throws on comparison and CANNOT be
-- a table key -- and framework.lua notes for this same dispatcher that "a secret
-- used as a key forbids the whole table permanently". Because combatlog.lua
-- wraps every subscriber in its own pcall, the throw is SWALLOWED: immunity
-- learning would simply never happen, and the total stall this file exists to
-- prevent would come back with nothing at all in the log to say why.
--
-- These are framework.lua's helpers, copied rather than borrowed so this file
-- does not depend on AA.Classic having loaded first.
local function clean(v)
    if issecretvalue and issecretvalue(v) then return secretunwrap(v) end
    return v
end

local function num(v)
    local u = clean(v)
    return type(u) == "number" and u or nil
end

-- === THE RECORD =========================================================
function Immunity:Note(guid, spellName, school)
    if type(guid) ~= "string" or guid == "" then return end
    local t = now() + TTL
    if type(spellName) == "string" and spellName ~= "" then
        local g = byGuid[guid]
        if not g then g = {}; byGuid[guid] = g end
        g[spellName] = t
    end
    if type(school) == "number" then
        local s = schoolByGuid[guid]
        if not s then s = {}; schoolByGuid[guid] = s end
        s[school] = t
    end
end

-- true when this unit is known to refuse this spell. Anything else is false --
-- "we have never seen it refuse" is not evidence of immunity, and must never
-- become one.
function Immunity:IsImmune(guid, spellName)
    if type(guid) ~= "string" or type(spellName) ~= "string" then return false end
    local g = byGuid[guid]
    if not g then return false end
    local expiry = g[spellName]
    if not expiry then return false end
    if now() > expiry then
        g[spellName] = nil
        return false
    end
    return true
end

-- Recorded school observations, for the question this file refuses to guess at.
function Immunity:SchoolNoted(guid, school)
    local s = type(guid) == "string" and schoolByGuid[guid]
    local expiry = s and type(school) == "number" and s[school]
    return (expiry and now() <= expiry) and true or false
end

function Immunity:Forget(guid)
    if type(guid) == "string" then
        byGuid[guid] = nil
        schoolByGuid[guid] = nil
    end
end

-- Diagnostics. Cheap, and the only way to see this working from the bridge --
-- nothing here prints, by design.
function Immunity:Dump()
    local out, n = {}, 0
    for guid, spells in pairs(byGuid) do
        local names = {}
        for name, expiry in pairs(spells) do
            if now() <= expiry then names[#names + 1] = name end
        end
        if #names > 0 then
            n = n + 1
            table.sort(names)
            out[#out + 1] = guid .. " -> " .. table.concat(names, ", ")
        end
    end
    return n, table.concat(out, "\n")
end

-- === LEARNING FROM THE LOG ==============================================
local CL = AA.ClassicCombatLog
if CL and CL.Subscribe then
    CL:Subscribe(function(info, subevent, _, dstGuid)
        -- LAUNDER BEFORE THE FIRST COMPARISON. Everything below either compares
        -- these or uses them as table keys, and both throw on a secret. See the
        -- laundering note above for why the throw would be invisible.
        subevent = clean(subevent)
        dstGuid = clean(dstGuid)

        if subevent == "SPELL_MISSED" then
            -- 15 is missType for the spell prefix.
            if clean(info[15]) == "IMMUNE" then
                Immunity:Note(dstGuid, clean(info[13]), num(info[14]))
            end
            return
        end

        -- A unit's death ends everything we knew about it, and its GUID can be
        -- reused by the server for a later spawn. Holding the record would then
        -- refuse a spell on a completely different mob.
        if subevent == "UNIT_DIED" or subevent == "UNIT_DESTROYED" then
            Immunity:Forget(dstGuid)
        end
    end)
end

return Immunity
