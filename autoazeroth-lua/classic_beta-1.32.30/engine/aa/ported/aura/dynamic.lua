-- PORTED TO AA -- aa/ported/aura/dynamic.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/aura/dynamic.lua.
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

local pairs = pairs
local ipairs = ipairs
local type = type
local tinsert = table.insert
local auraRemains = AA.auraRemains
local auraUptime = AA.auraUptime

-- Registry for dynamic cache configurations
-- Structure: { [cacheKey] = { spellIds = {...}, config = {...} } }
local dynamicRegistry = {}

-- Register a dynamic cache configuration
local function registerDynamicCache(cacheKey, spellList, config)
    if not cacheKey or type(cacheKey) ~= "string" then
        return
    end

    -- Skip if already registered with the same configuration
    if dynamicRegistry[cacheKey] then
        return
    end

    -- Convert spell list to a lookup table for O(1) access
    local spellLookup = {}
    if #spellList == 0 then
        -- Dictionary-style list
        for spellId, spellConfig in pairs(spellList) do
            spellLookup[spellId] = spellConfig
        end
    else
        -- Array-style list
        for _, spellId in ipairs(spellList) do
            spellLookup[spellId] = true
        end
    end

    dynamicRegistry[cacheKey] = {
        spellIds = spellLookup,
        config = config or {}
    }
end

-- Process aura data against registered dynamic caches
local function processDynamic(auraData, dynamicCache, unit, isDebuff)
    local spellId = auraData[10]
    local remains = auraRemains(auraData)
    local uptime = auraUptime(auraData)

    -- Check against all registered dynamic caches
    for cacheKey, registration in pairs(dynamicRegistry) do
        local spellConfig = registration.spellIds[spellId]

        if spellConfig then
            local config = registration.config
            local globalMin, globalMax, globalUptime = config.min, config.max, config.uptime
            local shouldAdd = false

            if type(spellConfig) == "table" then
                -- Spell has specific configuration
                local auraMin = spellConfig.min or globalMin
                local auraMax = spellConfig.max or globalMax
                local auraUptime_2 = spellConfig.uptime or globalUptime

                shouldAdd = (not auraMin or remains >= auraMin) and
                        (not auraMax or remains <= auraMax) and
                        (not auraUptime_2 or uptime >= auraUptime_2)
            elseif type(spellConfig) == "function" then
                -- Custom function check
                shouldAdd = spellConfig(unit)
            else
                -- Simple boolean or true value
                shouldAdd = spellConfig and
                        (not globalMin or remains >= globalMin) and
                        (not globalMax or remains <= globalMax) and
                        (not globalUptime or uptime >= globalUptime)
            end

            if shouldAdd then
                if not dynamicCache[cacheKey] then
                    dynamicCache[cacheKey] = {
                        buffs = {},
                        debuffs = {},
                        buffIds = {},
                        debuffIds = {}
                    }
                end

                if isDebuff then
                    tinsert(dynamicCache[cacheKey].debuffs, auraData)
                    tinsert(dynamicCache[cacheKey].debuffIds, spellId)
                else
                    tinsert(dynamicCache[cacheKey].buffs, auraData)
                    tinsert(dynamicCache[cacheKey].buffIds, spellId)
                end
            end
        end
    end
end

-- Get cached dynamic results
local function getDynamicCached(unit, cacheKey, isDebuff)
    local cache = AA.getAuraCache(unit)
    if not cache or not cache.dynamic or not cache.dynamic[cacheKey] then
        return false
    end

    if isDebuff then
        local ids = cache.dynamic[cacheKey].debuffIds
        return ids and #ids > 0 and ids or false
    else
        local ids = cache.dynamic[cacheKey].buffIds
        return ids and #ids > 0 and ids or false
    end
end

-- Get maximum remaining time from cached dynamic results
local function getDynamicRemains(unit, cacheKey, isDebuff)
    local cache = AA.getAuraCache(unit)
    if not cache or not cache.dynamic or not cache.dynamic[cacheKey] then
        return 0
    end

    local maxRemains = 0
    local auras = isDebuff and cache.dynamic[cacheKey].debuffs or cache.dynamic[cacheKey].buffs

    if auras then
        for _, auraData in ipairs(auras) do
            local remains = auraRemains(auraData)
            if remains > maxRemains then
                maxRemains = remains
            end
        end
    end

    return maxRemains
end

-- Export functions
AA.registerDynamicCache = registerDynamicCache
AA.processDynamic = processDynamic
AA.getDynamicCached = getDynamicCached
AA.getDynamicRemains = getDynamicRemains

local bloodlustBuffs = {
    AA.id.spell.BLOODLUST,
    AA.id.spell.HEROISM,
    AA.id.spell.TIME_WARP,
    AA.id.spell.FURY_OF_THE_ASPECTS,
    AA.id.spell.PRIMAL_RAGE,
    AA.id.item.DRUMS_OF_RAGE_EFFECT,
    AA.id.item.DRUMS_OF_FURY_EFFECT,
    AA.id.item.DRUMS_OF_THE_MOUNTAIN_EFFECT,
    AA.id.item.DRUMS_OF_THE_MAELSTROM_EFFECT,
    AA.id.item.DRUMS_OF_DEATHLY_FEROCITY,
    AA.id.item.FERAL_HIDE_DRUMS,
}
registerDynamicCache("bloodlust", bloodlustBuffs, { })

