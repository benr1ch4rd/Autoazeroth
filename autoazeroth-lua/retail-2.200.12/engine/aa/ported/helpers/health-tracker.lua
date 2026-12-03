-- PORTED TO AA -- aa/ported/helpers/health-tracker.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/helpers/health-tracker.lua.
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
local next = next
local type = type

local healthTracker = {}

local maxEventAge = 300
local cleanupInterval = 1
local lastCleanup = 0

local function getUnitMaxHealth(unit)
    if not unit or not unit.exists then
        return 1
    end

    local maxHealth = unit.maxHP
    if maxHealth and maxHealth > 0 then
        return maxHealth
    end

    maxHealth = UnitHealthMax(unit.pointer)
    return maxHealth and maxHealth > 0 and maxHealth or 1
end

local function cleanupOldEvents(currentTime)
    for guid, data in pairs(healthTracker) do
        local newDamageEvents = {}
        for i = 1, #data.damage do
            if (currentTime - data.damage[i].time) <= maxEventAge then
                newDamageEvents[#newDamageEvents + 1] = data.damage[i]
            end
        end
        data.damage = newDamageEvents

        -- Rebuild direct damage events array if it exists
        if data.directDamage then
            local newDirectDamageEvents = {}
            for i = 1, #data.directDamage do
                if (currentTime - data.directDamage[i].time) <= maxEventAge then
                    newDirectDamageEvents[#newDirectDamageEvents + 1] = data.directDamage[i]
                end
            end
            data.directDamage = newDirectDamageEvents
        end

        if data.sources then
            for sourceGUID, events in pairs(data.sources) do
                local newSourceEvents = {}
                for i = 1, #events do
                    if (currentTime - events[i].time) <= maxEventAge then
                        newSourceEvents[#newSourceEvents + 1] = events[i]
                    end
                end

                if #newSourceEvents > 0 then
                    data.sources[sourceGUID] = newSourceEvents
                else
                    data.sources[sourceGUID] = nil
                end
            end

            if next(data.sources) == nil then
                data.sources = {}
            end
        end

        if data.healingSources then
            for sourceGUID, events in pairs(data.healingSources) do
                local newSourceEvents = {}
                for i = 1, #events do
                    if (currentTime - events[i].time) <= maxEventAge then
                        newSourceEvents[#newSourceEvents + 1] = events[i]
                    end
                end

                if #newSourceEvents > 0 then
                    data.healingSources[sourceGUID] = newSourceEvents
                else
                    data.healingSources[sourceGUID] = nil
                end
            end

            if next(data.healingSources) == nil then
                data.healingSources = {}
            end
        end

        -- Rebuild healing events array
        local newHealingEvents = {}
        for i = 1, #data.healing do
            if (currentTime - data.healing[i].time) <= maxEventAge then
                newHealingEvents[#newHealingEvents + 1] = data.healing[i]
            end
        end
        data.healing = newHealingEvents

        -- Check if we still have data after cleanup
        local directDamageCount = data.directDamage and #data.directDamage or 0
        local hasSources = data.sources and next(data.sources) ~= nil
        local hasHealingSources = data.healingSources and next(data.healingSources) ~= nil
        if #data.damage == 0 and directDamageCount == 0 and #data.healing == 0 and not hasSources and not hasHealingSources then
            healthTracker[guid] = nil
        end
    end
end

local function initializeUnitTracker(guid)
    if not healthTracker[guid] then
        healthTracker[guid] = {
            damage = {},
            directDamage = {},
            healing = {},
            sources = {},
            healingSources = {}
        }
    end

    if not healthTracker[guid].sources then
        healthTracker[guid].sources = {}
    end

    if not healthTracker[guid].healingSources then
        healthTracker[guid].healingSources = {}
    end
end

local function addDamageEvent(guid, amount, currentTime, sourceGUID, isPeriodic)
    initializeUnitTracker(guid)
    local data = healthTracker[guid]

    data.damage[#data.damage + 1] = {
        amount = amount,
        time = currentTime
    }

    if sourceGUID then
        local sourceEvents = data.sources[sourceGUID]
        if not sourceEvents then
            sourceEvents = {}
            data.sources[sourceGUID] = sourceEvents
        end

        sourceEvents[#sourceEvents + 1] = {
            amount = amount,
            time = currentTime,
            periodic = not not isPeriodic
        }
    end
end

local function addHealingEvent(guid, amount, currentTime, sourceGUID)
    initializeUnitTracker(guid)
    local data = healthTracker[guid]
    data.healing[#data.healing + 1] = {
        amount = amount,
        time = currentTime
    }

    if sourceGUID then
        local sourceEvents = data.healingSources[sourceGUID]
        if not sourceEvents then
            sourceEvents = {}
            data.healingSources[sourceGUID] = sourceEvents
        end

        sourceEvents[#sourceEvents + 1] = {
            amount = amount,
            time = currentTime
        }
    end
end

local function addDirectDamageEvent(guid, amount, currentTime)
    initializeUnitTracker(guid)
    local data = healthTracker[guid]

    data.directDamage[#data.directDamage + 1] = {
        amount = amount,
        time = currentTime
    }
end

local function getDamageTakenPercent(unit, seconds)
    if not unit or not unit.exists then
        return 0
    end

    seconds = seconds or maxEventAge
    local currentTime = AA.time
    local guid = unit.guid
    local data = healthTracker[guid]

    if not data then
        return 0
    end

    local totalDamage = 0
    for _, event in ipairs(data.damage) do
        if (currentTime - event.time) <= seconds then
            totalDamage = totalDamage + event.amount
        end
    end

    local maxHealth = getUnitMaxHealth(unit)
    return (totalDamage / maxHealth) * 100
end

local function getHealingReceivedPercent(unit, seconds)
    if not unit or not unit.exists then
        return 0
    end

    seconds = seconds or maxEventAge
    local currentTime = AA.time
    local guid = unit.guid
    local data = healthTracker[guid]

    if not data then
        return 0
    end

    local totalHealing = 0
    for _, event in ipairs(data.healing) do
        if (currentTime - event.time) <= seconds then
            totalHealing = totalHealing + event.amount
        end
    end

    local maxHealth = getUnitMaxHealth(unit)
    return (totalHealing / maxHealth) * 100
end

local function getDirectDamageTakenPercent(unit, seconds)
    if not unit or not unit.exists then
        return 0
    end

    seconds = seconds or maxEventAge
    local currentTime = AA.time
    local guid = unit.guid
    local data = healthTracker[guid]

    if not data or not data.directDamage then
        return 0
    end

    local totalDirectDamage = 0
    for _, event in ipairs(data.directDamage) do
        if (currentTime - event.time) <= seconds then
            totalDirectDamage = totalDirectDamage + event.amount
        end
    end

    local maxHealth = getUnitMaxHealth(unit)
    return (totalDirectDamage / maxHealth) * 100
end

local function healthTrackerCombatLogHandler(eventInfo, subevent, sourceUnit, destUnit)
    local currentTime = AA.time

    if (currentTime - lastCleanup) > cleanupInterval then
        cleanupOldEvents(currentTime)
        lastCleanup = currentTime
    end

    if not destUnit or not destUnit.exists then
        return
    end

    local destGUID = destUnit.guid
    local sourceGUID = sourceUnit and sourceUnit.guid
    local amount, overhealing

    if subevent == "SWING_DAMAGE" then
        amount = eventInfo[12]
    elseif subevent == "SPELL_DAMAGE" or subevent == "SPELL_PERIODIC_DAMAGE" or subevent == "RANGE_DAMAGE" then
        amount = eventInfo[15]
    elseif subevent == "ENVIRONMENTAL_DAMAGE" then
        amount = eventInfo[13]
    elseif subevent == "SPELL_HEAL" or subevent == "SPELL_PERIODIC_HEAL" then
        amount = eventInfo[15]
        overhealing = eventInfo[16] or 0
    elseif subevent == "SPELL_ABSORBED" then
        amount = eventInfo[22]
    elseif subevent == "SPELL_HEAL_ABSORBED" then
        amount = eventInfo[22]
        overhealing = 0
    else
        return
    end

    if type(amount) ~= "number" or amount <= 0 then
        return
    end

    if subevent == "SWING_DAMAGE" or
            subevent == "SPELL_DAMAGE" or
            subevent == "SPELL_PERIODIC_DAMAGE" or
            subevent == "RANGE_DAMAGE" or
            subevent == "ENVIRONMENTAL_DAMAGE" or
            subevent == "SPELL_ABSORBED"
    then
        addDamageEvent(destGUID, amount, currentTime, sourceGUID, subevent == "SPELL_PERIODIC_DAMAGE")

        if subevent ~= "SPELL_PERIODIC_DAMAGE" and subevent ~= "ENVIRONMENTAL_DAMAGE" then
            addDirectDamageEvent(destGUID, amount, currentTime)
        end
    elseif subevent == "SPELL_HEAL"
            or subevent == "SPELL_PERIODIC_HEAL"
            or subevent == "SPELL_HEAL_ABSORBED"
    then
        local effectiveHealing = amount - (overhealing or 0)

        if effectiveHealing > 0 then
            addHealingEvent(destGUID, effectiveHealing, currentTime, sourceGUID)
        end
    end
end

AA.addEventCallback(healthTrackerCombatLogHandler)

local function clearHealthTracker()
    healthTracker = {}
end

AA.onEvent(clearHealthTracker, "PLAYER_TALENT_UPDATE")
AA.onEvent(clearHealthTracker, "TRAIT_CONFIG_UPDATED")
AA.onEvent(clearHealthTracker, "TRAIT_TREE_CHANGED")
AA.onEvent(clearHealthTracker, "ARENA_PREP_OPPONENT_SPECIALIZATIONS")
AA.onEvent(clearHealthTracker, "PLAYER_ENTERING_WORLD")
AA.onEvent(clearHealthTracker, "PLAYER_LEAVING_WORLD")

local function resolveSourceGUID(source)
    if not source then
        return
    end

    if type(source) == "table" then
        return source.guid
    end

    if type(source) == "string" then
        return source
    end
end

local function calculateRawDamageFromSource(targetGUID, sourceGUID, seconds, directOnly)
    if not targetGUID or not sourceGUID then
        return 0
    end

    seconds = seconds or maxEventAge
    local data = healthTracker[targetGUID]
    if not data or not data.sources then
        return 0
    end

    local events = data.sources[sourceGUID]
    if not events then
        return 0
    end

    local currentTime = AA.time
    local total = 0

    for i = 1, #events do
        local event = events[i]
        if (currentTime - event.time) <= seconds then
            if not directOnly or not event.periodic then
                total = total + event.amount
            end
        end
    end

    return total
end

local function calculateRawHealingFromSource(targetGUID, sourceGUID, seconds)
    if not targetGUID or not sourceGUID then
        return 0
    end

    seconds = seconds or maxEventAge
    local data = healthTracker[targetGUID]
    if not data or not data.healingSources then
        return 0
    end

    local events = data.healingSources[sourceGUID]
    if not events then
        return 0
    end

    local currentTime = AA.time
    local total = 0

    for i = 1, #events do
        local event = events[i]
        if (currentTime - event.time) <= seconds then
            total = total + event.amount
        end
    end

    return total
end

local function calculateDamageFromSource(unit, sourceGUID, seconds, directOnly)
    if not unit or not unit.exists or not sourceGUID then
        return 0
    end

    local total = calculateRawDamageFromSource(unit.guid, sourceGUID, seconds, directOnly)
    if total <= 0 then
        return 0
    end

    local maxHealth = getUnitMaxHealth(unit)
    return (total / maxHealth) * 100
end

local function calculateHealingFromSource(unit, sourceGUID, seconds)
    if not unit or not unit.exists or not sourceGUID then
        return 0
    end

    local total = calculateRawHealingFromSource(unit.guid, sourceGUID, seconds)
    if total <= 0 then
        return 0
    end

    local maxHealth = getUnitMaxHealth(unit)
    return (total / maxHealth) * 100
end

local function damageTakenFrom(unit, source, seconds)
    local sourceGUID = resolveSourceGUID(source)
    return calculateDamageFromSource(unit, sourceGUID, seconds, false)
end
AA.addObjectFunction("damageTakenFrom", damageTakenFrom)

local function directDamageTakenFrom(unit, source, seconds)
    local sourceGUID = resolveSourceGUID(source)
    return calculateDamageFromSource(unit, sourceGUID, seconds, true)
end
AA.addObjectFunction("directDamageTakenFrom", directDamageTakenFrom)

local function healingReceivedFrom(unit, source, seconds)
    local sourceGUID = resolveSourceGUID(source)
    return calculateHealingFromSource(unit, sourceGUID, seconds)
end
AA.addObjectFunction("healingReceivedFrom", healingReceivedFrom)

local function resolvePrimaryDamageTarget(attacker, options, directOnly)
    if not attacker or not attacker.exists then
        return nil
    end

    options = options or {}
    local damageWindow = options.damageWindow or 5
    local damageThreshold = options.damageThreshold or 0
    local attackerGUID = attacker.guid

    local highestDamage = 0
    local primaryTargetGUID
    local highestDamagePercent = 0

    for targetGUID, data in pairs(healthTracker) do
        if data.sources and data.sources[attackerGUID] then
            local rawDamage = calculateRawDamageFromSource(targetGUID, attackerGUID, damageWindow, directOnly)

            if rawDamage > highestDamage then
                highestDamage = rawDamage
                primaryTargetGUID = targetGUID
            end
        end
    end

    if primaryTargetGUID and highestDamage > 0 then
        local target = AA.GetObjectWithGUID(primaryTargetGUID)
        if target and target.exists then
            local maxHealth = getUnitMaxHealth(target)
            highestDamagePercent = (highestDamage / maxHealth) * 100
            if highestDamagePercent >= damageThreshold then
                return target
            end
        end
    end

    return nil
end

local function mostDamageDealtTo(attacker, options)
    return resolvePrimaryDamageTarget(attacker, options, false)
end
AA.addObjectFunction("mostDamageDealtTo", mostDamageDealtTo)

local function mostDirectDamageDealtTo(attacker, options)
    return resolvePrimaryDamageTarget(attacker, options, true)
end
AA.addObjectFunction("mostDirectDamageDealtTo", mostDirectDamageDealtTo)

local function resolvePrimaryHealTarget(healer, options)
    if not healer or not healer.exists then
        return nil
    end

    options = options or {}
    local healingWindow = options.healingWindow or 5
    local healingThreshold = options.healingThreshold or 0
    local healerGUID = healer.guid

    local highestHealing = 0
    local primaryTargetGUID
    local highestHealingPercent = 0

    for targetGUID, data in pairs(healthTracker) do
        if data.healingSources and data.healingSources[healerGUID] then
            local rawHealing = calculateRawHealingFromSource(targetGUID, healerGUID, healingWindow)

            if rawHealing > highestHealing then
                highestHealing = rawHealing
                primaryTargetGUID = targetGUID
            end
        end
    end

    if primaryTargetGUID and highestHealing > 0 then
        local target = AA.GetObjectWithGUID(primaryTargetGUID)
        if target and target.exists then
            local maxHealth = getUnitMaxHealth(target)
            highestHealingPercent = (highestHealing / maxHealth) * 100
            if highestHealingPercent >= healingThreshold then
                return target
            end
        end
    end

    return nil
end

local function mostHealingDealtTo(healer, options)
    return resolvePrimaryHealTarget(healer, options)
end
AA.addObjectFunction("mostHealingDealtTo", mostHealingDealtTo)

local function damageReceived(unit, seconds)
    return getDamageTakenPercent(unit, seconds)
end
AA.addObjectFunction("damageReceived", damageReceived)

local function healingReceived(unit, seconds)
    return getHealingReceivedPercent(unit, seconds)
end
AA.addObjectFunction("healingReceived", healingReceived)

local function directDamageReceived(unit, seconds)
    return getDirectDamageTakenPercent(unit, seconds)
end
AA.addObjectFunction("directDamageReceived", directDamageReceived)

