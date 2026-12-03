-- PORTED TO AA -- aa/ported/objects/cooldowns.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/cooldowns.lua.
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

local tostring = tostring
local pairs = pairs
local tableInsert = table.insert
local max = math.max

local function getTrackTHS(totalDuration, fullDuration)
    if fullDuration then
        return totalDuration
    end

    if totalDuration > 15 then
        return totalDuration / 2
    end
    return totalDuration / 3
end

local cooldowns = function(unit, checkSpellIds)
    if not unit.player then
        return { total = 0, big = 0, small = 0, maxRemains = 0, spellIds = { big = {}, small = {} } }
    end

    local result = { total = 0, big = 0, small = 0, maxRemains = 0, maxUptime = 0, spellIds = { big = {}, small = {} } }
    
    local buffCooldowns = AA.hasCooldownBuffs(unit)
    result.total = result.total + buffCooldowns.total
    result.big = result.big + buffCooldowns.big
    result.small = result.small + buffCooldowns.small
    if buffCooldowns.maxRemains then
        result.maxRemains = max(result.maxRemains, buffCooldowns.maxRemains)
    end
    if buffCooldowns.maxUptime then
        result.maxUptime = max(result.maxUptime, buffCooldowns.maxUptime)
    end
    for _, spellId in ipairs(buffCooldowns.spellIds.big) do
        tableInsert(result.spellIds.big, spellId)
    end
    for _, spellId in ipairs(buffCooldowns.spellIds.small) do
        tableInsert(result.spellIds.small, spellId)
    end
    
    if unit.target and unit.target.exists and ((unit.friend and not unit.target.friend) or (not unit.friend and unit.target.friend)) then
        local debuffCooldowns = AA.hasCooldownDebuffs(unit.target, unit)
        result.total = result.total + debuffCooldowns.total
        result.big = result.big + debuffCooldowns.big
        result.small = result.small + debuffCooldowns.small
        if debuffCooldowns.maxRemains then
            result.maxRemains = max(result.maxRemains, debuffCooldowns.maxRemains)
        end
        if debuffCooldowns.maxUptime then
            result.maxUptime = max(result.maxUptime, debuffCooldowns.maxUptime)
        end
        for _, spellId in ipairs(debuffCooldowns.spellIds.big) do
            tableInsert(result.spellIds.big, spellId)
        end
        for _, spellId in ipairs(debuffCooldowns.spellIds.small) do
            tableInsert(result.spellIds.small, spellId)
        end
    end
    
    local class_spells = AA.GetList("cooldowns").byClass[unit.class3]
    
    if class_spells then
        if checkSpellIds and type(checkSpellIds) ~= "table" then
            checkSpellIds = { checkSpellIds }
        end

        for spellID, spellInfo in pairs(class_spells) do
            if not checkSpellIds or tContains(checkSpellIds, spellID) then
                local spell_type = spellInfo.cooldownType
                local importance = spellInfo.importance

                if unit.healer and not AA.player.isUnit(unit) and not spellInfo.healer then
                    -- skip regular cooldowns for healers
                elseif not AA.arena and not AA.player.isUnit(unit) and importance == "small" then
                    --skip
                else
                    if spell_type == "cast" then
                        local trackDuration = getTrackTHS(spellInfo.duration, unit.friend or spellInfo.healer)
                        local usedInfo = unit.used(spellID, trackDuration)
                        if usedInfo then
                            AA.debug.cd("[OFF] " .. importance .. " cast by: " .. tostring(unit.name) .. " - " .. spellID)
                            result.total = result.total + 1
                            result[importance] = result[importance] + 1
                            tableInsert(result.spellIds[importance], spellID)

                            -- Calculate remaining time for this cooldown
                            local timeRemaining = trackDuration - usedInfo.timeAgo
                            if timeRemaining > 0 then
                                result.maxRemains = max(result.maxRemains, timeRemaining)
                            end
                            -- Track uptime (how long ago it was used)
                            result.maxUptime = max(result.maxUptime, usedInfo.timeAgo)
                        end
                    elseif spell_type == "channel" then
                        if unit.channelID == spellID then
                            AA.debug.cd("[OFF] " .. importance .. " channel by: " .. tostring(unit.name) .. " - " .. spellID)
                            result.total = result.total + 1
                            result[importance] = result[importance] + 1
                            tableInsert(result.spellIds[importance], spellID)

                            -- Calculate remaining time for channel
                            local channelRemains = unit.channelRemains
                            if channelRemains and channelRemains > 0 then
                                result.maxRemains = max(result.maxRemains, channelRemains)
                            end
                            -- Track uptime for channel (time since it started)
                            local channelStartTime = unit.channelStart
                            if channelStartTime then
                                local channelUptime = AA.time - channelStartTime
                                result.maxUptime = max(result.maxUptime, channelUptime)
                            end
                        end
                    end
                end
            end
        end
    end

    return result
end

local cooldownsCache = AA.cch:new(10, cooldowns, function(unit, checkSpellIds)
    local key = tostring(unit.guid)
    if checkSpellIds then
        if type(checkSpellIds) == "table" then
            key = key .. "_" .. table.concat(checkSpellIds, "_")
        else
            key = key .. "_" .. tostring(checkSpellIds)
        end
    end
    return key
end)
AA.addObjectFunction("cooldowns", cooldownsCache)
