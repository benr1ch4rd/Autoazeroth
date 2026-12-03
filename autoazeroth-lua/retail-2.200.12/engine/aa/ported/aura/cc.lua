-- PORTED TO AA -- aa/ported/aura/cc.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/aura/cc.lua.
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
local tinsert = table.insert
local pairs = pairs
local ipairs = ipairs
local auraRemains_2 = AA.auraRemains
local auraUptime = AA.auraUptime

local NormalizeDRCategory = AA.NormalizeDRCategory
local ccDebuffs = AA.ccDebuffs
local bccDebuffs = AA.bccDebuffs
local debug = AA.debug

local ccDebuffLookup = {}

local ccDebuffsByType = {
    stun = {},
    incapacitate = {},
    disorient = {},
    root = {},
    silence = {},
    fear = {},
    horror = {},
    disarm = {},
    slow = {},
    rndstun = {},
    rndroot = {},
    cyclone = {},
    charge = {},
    mc = {},
    sleep = {},
}

local function initializeCCDebuffs()
    for spellId, ccType in pairs(ccDebuffs) do
        local normalizedType = NormalizeDRCategory(ccType)

        if ccDebuffsByType[normalizedType] then
            ccDebuffsByType[normalizedType][spellId] = true
        else
            ccDebuffsByType[normalizedType] = ccDebuffsByType[normalizedType] or {}
            ccDebuffsByType[normalizedType][spellId] = true
        end
    end
end

initializeCCDebuffs()

local function buildReverseLookup()
    for spellId, ccType in pairs(ccDebuffs) do
        local normalizedType = NormalizeDRCategory(ccType)
        ccDebuffLookup[spellId] = normalizedType
    end
end

buildReverseLookup()

local function processCC(auraData, ccCache, unit, isDebuff)
    local spellId = auraData[10]
    local ccTypeForDebuff = ccDebuffLookup[spellId]

    if ccTypeForDebuff and (not isDebuff or ccDebuffLookup[spellId]) then
        local remains = auraRemains_2(auraData)
        if remains > 0 then
            if not ccCache[ccTypeForDebuff] then
                ccCache[ccTypeForDebuff] = {}
            end

            tinsert(ccCache[ccTypeForDebuff], auraData)
        end
    end
end

AA.processCC = processCC

local function IsInCC(unit, specificTypes, optionsOrExclusions)
    if not unit.exists then
        debug.unit("object didn't exist in cc check. returned false / 0 / {} to fail gracefully", "debug");
        return false, 0, {};
    end
    
    local customExclusions, minUptime
    if type(optionsOrExclusions) == "table"
            and (optionsOrExclusions.minUptime or optionsOrExclusions.exclusions) then
        customExclusions = optionsOrExclusions.exclusions
        minUptime = optionsOrExclusions.minUptime or 0
    else
        customExclusions = optionsOrExclusions
        minUptime = 0
    end

    local cache = AA.getAuraCache(unit)
    if not cache then
        return false, 0, {}
    end

    local exclusions = {
        slow = true,
        root = true,
        rndroot = true,
    }

    if customExclusions then
        for k, v in pairs(customExclusions) do
            exclusions[k] = v
        end
    end

    local damageType = unit.damageType
    if damageType == "physical" then
        exclusions.silence = true
    end
    if damageType == "magic" then
        exclusions.disarm = true
    end

    local ccType, longestDuration = false, 0
    local ccInfo = {}

    if specificTypes then
        for requestedType, value in pairs(specificTypes) do
            if value then
                local normalizedType = NormalizeDRCategory(requestedType)
                local ccArray = cache.cc[normalizedType]
                if ccArray and #ccArray > 0 then
                    for _, auraData in ipairs(ccArray) do
                        local remains = auraRemains_2(auraData)
                        local uptime = auraUptime(auraData)
                        
                        if uptime >= minUptime then
                            tinsert(ccInfo, {
                                auraData[10],
                                auraData[1],
                                remains,
                                normalizedType,
                                auraData[7]
                            })
                            if remains > longestDuration then
                                longestDuration = remains
                                ccType = auraData[10]
                            end
                        end
                    end
                end
            end
        end
    else
        for ccTypeKey, ccArray in pairs(cache.cc) do
            if not exclusions[ccTypeKey] and #ccArray > 0 then
                for _, auraData in ipairs(ccArray) do
                    local remains = auraRemains_2(auraData)
                    local uptime = auraUptime(auraData)
                    
                    if uptime >= minUptime then
                        tinsert(ccInfo, {
                            auraData[10],
                            auraData[1],
                            remains,
                            ccTypeKey,
                            auraData[7]
                        })
                        if remains > longestDuration then
                            longestDuration = remains
                            ccType = auraData[10]
                        end
                    end
                end
            end
        end
    end

    return ccType, longestDuration, ccInfo
end

AA.IsInCC = IsInCC

local function IsInBreakableCC(unit, options)
    if not unit.exists then
        debug.unit("object didn't exist in breakable cc check. returned false / 0 / {} to fail gracefully", "debug");
        return false, 0, {};
    end
    
    options = options or {}
    local minUptime = options.minUptime or 0

    local cache = AA.getAuraCache(unit)
    if not cache then
        return false, 0, {}
    end

    local longestCC
    local longestDuration = 0
    local longestCCType

    for ccTypeKey, ccArray in pairs(cache.cc) do
        if ccArray then
            for _, auraData in ipairs(ccArray) do
                -- auraData[5] is duration, auraData[6] is expiration time
                local remains = auraRemains_2(auraData)
                local uptime = auraUptime(auraData)
                
                if uptime >= minUptime and remains > longestDuration then
                    longestDuration = remains
                    longestCC = auraData
                    longestCCType = ccTypeKey
                end
            end
        end
    end

    if longestCC then
        local spellId = longestCC[10]
        local isBreakable = bccDebuffs[spellId] ~= nil
        if isBreakable then
            return spellId, longestDuration, {
                spellId,
                longestCC[1],
                longestDuration,
                longestCCType,
                longestCC[7]
            }
        end
    end

    -- Treat rootbeam (root + Solar Beam) as breakable CC for bcc queries (non-humanized)
    do
        local beamAura
        local beamRemains = 0
        local silenceArray = cache.cc and cache.cc.silence
        if silenceArray then
            for _, auraData in ipairs(silenceArray) do
                if auraData[10] == AA.id.spell.SOLAR_BEAM then
                    beamAura = auraData
                    beamRemains = auraRemains_2(auraData)
                    break
                end
            end
        end

        if beamRemains > 0 then
            local rootRemainsMax = 0
            local rootAuraMax
            local rootArray = cache.cc and cache.cc.root
            if rootArray then
                for _, auraData in ipairs(rootArray) do
                    local auraRemains = auraRemains_2(auraData)
                    if auraRemains > rootRemainsMax then
                        rootRemainsMax = auraRemains
                        rootAuraMax = auraData
                    end
                end
            end

            if rootRemainsMax > 0 then
                local rbRemains = (rootRemainsMax < beamRemains) and rootRemainsMax or beamRemains
                -- Return Solar Beam as the spell identifier and the overlap remains
                return AA.id.spell.SOLAR_BEAM, rbRemains, {
                    AA.id.spell.SOLAR_BEAM,
                    beamAura and beamAura[1] or nil,
                    rbRemains,
                    "root",
                    beamAura and beamAura[7] or nil
                }
            end
        end
    end

    return false, 0, {}
end

AA.IsInBreakableCC = IsInBreakableCC
