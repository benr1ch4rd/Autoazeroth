-- PORTED TO AA -- aa/ported/aura/cooldowns.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/aura/cooldowns.lua.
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
--
-- Updated for 12.1 (Season 2).
--
-- The cooldown debug line now wraps unit.name in tostring(). A nameless unit
-- made the concatenation throw from inside a debug path, i.e. logging could
-- take down the caller; tostring() cannot fail. Behaviour is unchanged whenever
-- the name exists.
--
-- To verify a version change, compare the original module bodies first.
--
-- Comparing only the reconstructed source can give false positives:
-- different tools can expand the same arithmetic differently. That comparison
-- can report changes even when the module body is identical.

local unlocker, AA = ...

local tinsert = table.insert
local pairs = pairs
local ipairs = ipairs
local max = math.max

local function getCooldownList()
    return AA.GetList("cooldowns") or {}
end

local UnitIsUnit = AA.UnitIsUnit
local auraRemains = AA.auraRemains
local auraUptime = AA.auraUptime

local debug = AA.debug

local function processCooldowns(auraData, cooldownCache, unit, isDebuff)
    local spellId = auraData[10]
    local spellName = auraData[1]

    -- Get cooldown data from the new list system
    local cooldownList = getCooldownList()
    local data = cooldownList[spellId]

    if not data then
        return
    end

    -- Check if this cooldown type matches what we're processing
    local cooldownType = data.cooldownType
    if isDebuff and cooldownType ~= "debuff" then
        return
    elseif not isDebuff and cooldownType ~= "buff" then
        return
    end

    -- Check healer-specific cooldowns
    if not isDebuff and unit.healer and not data.healer and not unit.isUnit(AA.player) then
        return
    end

    local importance = data.importance
    local targetCache = isDebuff and cooldownCache.debuffs or cooldownCache.buffs

    if not targetCache[importance] then
        targetCache[importance] = {}
    end
    tinsert(targetCache[importance], auraData)

    local buffType = isDebuff and "debuff" or "buff"
    debug.cd(tostring(unit.name) .. " has " .. importance .. " cooldown " .. buffType .. ": " .. spellName)
end
AA.processCooldowns = processCooldowns

local function getTrackTHS(totalDuration, fullDuration)
    if fullDuration then
        return 0
    end

    if totalDuration > 15 then
        return totalDuration / 2
    end
    return totalDuration / 3
end

local function isEffective(unit, auraData, data)
    if data.condition then
        local caster = AA.GetObjectWithRef(auraData[7])
        if not data.condition(unit, caster) then
            return false
        end
    end

    return true
end

local function hasCooldownBuffs(unit)
    local result = { total = 0, big = 0, small = 0, maxRemains = 0, maxUptime = 0, spellIds = { big = {}, small = {} } }

    if not unit.exists then
        return result
    end

    local cache = AA.getAuraCache(unit)
    if not cache or not cache.cooldowns then
        return result
    end

    local buffs = cache.cooldowns.buffs

    for importance, cooldownList in pairs(buffs) do
        for _, auraData in ipairs(cooldownList) do
            local spellId = auraData[10]
            local cooldownData = getCooldownList()
            local data = cooldownData[spellId]

            -- Only process buff-type cooldowns here
            if data and data.cooldownType == "buff" and isEffective(unit, auraData, data) then
                local remains = auraRemains(auraData)
                local duration = auraData[5]
                local uptime = auraUptime(auraData)
                local totalDuration = duration or (uptime + remains)

                local isHealerCooldown = data.healer
                if remains > getTrackTHS(totalDuration, unit.friend or isHealerCooldown) and uptime > AA.delays.human.now then
                    result.total = result.total + 1
                    result[data.importance] = result[data.importance] + 1
                    tinsert(result.spellIds[data.importance], spellId)
                    result.maxRemains = max(result.maxRemains, remains)
                    result.maxUptime = max(result.maxUptime, uptime)
                end
            end
        end
    end

    return result
end
AA.hasCooldownBuffs = hasCooldownBuffs

local function hasCooldownDebuffs(unit, source)
    local result = { total = 0, big = 0, small = 0, maxRemains = 0, maxUptime = 0, spellIds = { big = {}, small = {} } }

    if not unit.exists then
        return result
    end

    local cache = AA.getAuraCache(unit)
    if not cache or not cache.cooldowns then
        return result
    end

    local debuffs = cache.cooldowns.debuffs

    for importance, cooldownList in pairs(debuffs) do
        for _, auraData in ipairs(cooldownList) do
            local spellId = auraData[10]
            local cooldownData = getCooldownList()
            local data = cooldownData[spellId]
            local shouldProcess = true

            if source and auraData[7] then
                if not UnitIsUnit(auraData[7], source) then
                    shouldProcess = false
                end
            end

            -- Only process debuff-type cooldowns here
            if shouldProcess and data and data.cooldownType == "debuff" and isEffective(unit, auraData, data) then
                local remains = auraRemains(auraData)
                local duration = auraData[5]
                local uptime = auraUptime(auraData)
                local totalDuration = duration or (uptime + remains)

                if remains > getTrackTHS(totalDuration, source and source.friend or false) and uptime > AA.delays.human.now then
                    result.total = result.total + 1
                    result[data.importance] = result[data.importance] + 1
                    tinsert(result.spellIds[data.importance], spellId)
                    result.maxRemains = max(result.maxRemains, remains)
                    result.maxUptime = max(result.maxUptime, uptime)
                end
            end
        end
    end

    return result
end
AA.hasCooldownDebuffs = hasCooldownDebuffs
