-- PORTED TO AA -- aa/ported/aura/cache.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/aura/cache.lua.
--
-- The body is the vendored one with ONE mechanical change: the second vararg is
-- named `AA`, not the vendor's name (2.145.0, owner: "can we flip all to local
-- unlocker, AA"). That is a LOCAL PARAMETER rename and nothing else -- proven
-- rather than asserted, because renaming a local cannot change stripped bytecode
-- and `luac -s` output is byte-identical before and after.
--
-- Nothing else is rewritten, deliberately. A perfect port is behaviour-identical
-- by definition, so every further deviation would be a regression and never an
-- improvement. What changed is ownership -- this file is AA's now, maintained
-- here, and no longer replaced by the next vendor drop.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.
--
-- Re-prove with: python tools/port_module.py --bytecode <ref-before-your-change>

local unlocker, AA = ...

local ipairs = ipairs
local wipe = wipe
local UnitGUID = UnitGUID
local GetTime = GetTime

local auraCache = {}

local processCC = AA.processCC
local processImmunity = AA.processImmunity
local processCooldowns = AA.processCooldowns
local processDefensives = AA.processDefensives
local processDispel = AA.processDispel
local processPurge = AA.processPurge
local processPvEDebuffs = AA.processPvEDebuffs
local processDots = AA.processDots
local processDynamic = AA.processDynamic
local UnitBuffs = AA.UnitBuffs
local UnitDebuffs = AA.UnitDebuffs

local function buildAuraCache(unit)
    if not unit.exists then
        return nil
    end

    -- cache.cc = {
    --     stun = { auraData1, auraData2, ... },
    --     disorient = { auraData1, auraData2, ... }
    -- }
    -- cache.immunity = {
    --     all = { damage = auraData, damageTargeted = auraData, effects = auraData, effectsTargeted = auraData },
    --     physical = { damage = auraData, damageTargeted = auraData, effects = auraData, effectsTargeted = auraData, unavoidable = auraData },
    --     magic = { damage = auraData, damageTargeted = auraData, effects = auraData, effectsTargeted = auraData },
    --     cc = { stun = auraData, silence = auraData, ... },
    --     healing = auraData, interrupt = auraData
    -- }
    -- cache.cooldowns = {
    --     buffs = { big = { auraData1, auraData2, ... }, small = { auraData1, auraData2, ... } },
    --     debuffs = { big = { auraData1, auraData2, ... }, small = { auraData1, auraData2, ... } }
    -- }
    -- cache.defensives = {
    --     {auraData, best, damageType}, ...
    -- }
    -- cache.dispel = {
    --     magic = { [spellId] = { auraData = auraData, priority = number, category = string, should = function }, ... },
    --     poison = { [spellId] = { auraData = auraData, priority = number, category = string, should = function }, ... },
    --     curse = { [spellId] = { auraData = auraData, priority = number, category = string, should = function }, ... },
    --     disease = { [spellId] = { auraData = auraData, priority = number, category = string, should = function }, ... },
    --     punished = { ua = auraData, vt = auraData }
    -- }
    local cache = {
        cc = {},
        immunity = {
            all = {
                damage = nil,
                damageTargeted = nil,
                effects = nil,
                effectsTargeted = nil
            },
            physical = {
                damage = nil,
                damageTargeted = nil,
                effects = nil,
                effectsTargeted = nil,
                unavoidable = nil
            },
            magic = {
                damage = nil,
                damageTargeted = nil,
                effects = nil,
                effectsTargeted = nil
            },
            cc = {},
            healing = nil,
            interrupt = nil
        },
        cooldowns = {
            buffs = { big = {}, small = {} },
            debuffs = { big = {}, small = {} }
        },
        defensives = {},
        dispel = {},
        purge = {},
        pve = {},
        dots = {},
        dynamic = {}
    }

    local unitBuffs = UnitBuffs(unit)
    for _, auraData in ipairs(unitBuffs) do
        processCC(auraData, cache.cc, unit, false)
        processImmunity(auraData, cache.immunity, unit, false)
        processCooldowns(auraData, cache.cooldowns, unit, false)
        processDefensives(auraData, cache.defensives, unit, false)
        processPurge(auraData, cache.purge, unit, false)
        processDynamic(auraData, cache.dynamic, unit, false)
    end

    local unitDebuffs = UnitDebuffs(unit)
    for _, auraData in ipairs(unitDebuffs) do
        processCC(auraData, cache.cc, unit, true)
        processImmunity(auraData, cache.immunity, unit, true)
        processCooldowns(auraData, cache.cooldowns, unit, true)
        processDispel(auraData, cache.dispel, unit, true)
        processPvEDebuffs(auraData, cache.pve, unit, true)
        processDots(auraData, cache.dots, unit, true)
        processDynamic(auraData, cache.dynamic, unit, true)
    end

    return cache
end

local function getAuraCache(unit)
    local guid = unit.guid
    if not guid then
        return nil
    end

    local cached = auraCache[guid]
    if cached then
        return cached
    end

    local newCache = buildAuraCache(unit)
    if newCache then
        auraCache[guid] = newCache
    end

    return newCache
end

AA.getAuraCache = getAuraCache

local nextFullWipeAt = 0
AA.onEvent(function(_, event, unitTarget)
    local guid = unitTarget and UnitGUID(unitTarget)
    if guid then
        auraCache[guid] = nil
    end
end, "UNIT_AURA")
AA.onTick(function()
    local now = GetTime()
    if now >= nextFullWipeAt then
        wipe(auraCache)
        nextFullWipeAt = now + 1
    end
end)
