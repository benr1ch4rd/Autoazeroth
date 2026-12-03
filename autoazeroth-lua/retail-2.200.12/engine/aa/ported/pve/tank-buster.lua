-- PORTED TO AA -- aa/ported/pve/tank-buster.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/pve/tank-buster.lua.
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

local function getTankBusters()
    return AA.GetList("tank_busters") or {}
end

local function getPveDebuffs()
    return AA.GetList("pve_debuffs") or {}
end

local tankBusterEvents = {}

local function getDamageInfoForSpell(spellID, enemy)
    local tankBusterInfo = getTankBusters()[spellID]
    if tankBusterInfo and tankBusterInfo.hasDamage then
        local initialDamageType = tankBusterInfo.damage or "physical"
        local debuffSpellID = tankBusterInfo.associatedDebuff or spellID
        local pveDebuffInfo = getPveDebuffs()[debuffSpellID]

        local damageTick = tankBusterInfo.damageTick
        local damageTicks = tankBusterInfo.damageTicks
        local tickDamageType = nil
        local isBleed = tankBusterInfo.isBleed or false

        if pveDebuffInfo then
            damageTick = pveDebuffInfo.damageTick or damageTick
            damageTicks = pveDebuffInfo.damageTicks or damageTicks

            if pveDebuffInfo.damage then
                tickDamageType = pveDebuffInfo.damage
            end

            if pveDebuffInfo.isBleed then
                isBleed = true
            end
        end

        local finalDamageType = initialDamageType
        if damageTicks and damageTicks > 0 and tickDamageType and tickDamageType ~= initialDamageType then
            if initialDamageType == "physical" and tickDamageType == "magic" then
                finalDamageType = "physical_magic"
            elseif initialDamageType == "magic" and tickDamageType == "physical" then
                finalDamageType = "magic_physical"
            end
        end

        local duration = tankBusterInfo.duration or (damageTicks and damageTicks > 0 and damageTicks) or AA.gcd

        return {
            damage = tankBusterInfo.damageInitial or 0,
            damageTick = damageTick,
            damageTicks = damageTicks,
            damageType = finalDamageType,
            isBleed = isBleed,
            isAoE = false,
            damageTime = AA.time,
            duration = duration,
            isTrash = enemy and enemy.level ~= -1 or false
        }
    end

    local pveDebuffInfo_2 = getPveDebuffs()[spellID]
    if pveDebuffInfo_2 and pveDebuffInfo_2.hasDamage then
        return {
            damage = pveDebuffInfo_2.damageInitial or 0,
            damageTick = pveDebuffInfo_2.damageTick,
            damageTicks = pveDebuffInfo_2.damageTicks,
            damageType = pveDebuffInfo_2.damage or "physical",
            isBleed = pveDebuffInfo_2.isBleed or false,
            isAoE = false,
            damageTime = AA.time,
            duration = pveDebuffInfo_2.damageTicks or AA.gcd,
            isTrash = enemy and enemy.level ~= -1 or false
        }
    end

    return nil
end

local function tankBuster()
    for i = #tankBusterEvents, 1, -1 do
        local event = tankBusterEvents[i]

        if not event.enemy or not event.enemy.exists or event.enemy.dead then
            table.remove(tankBusterEvents, i)
        elseif AA.time > event.endTime then
            table.remove(tankBusterEvents, i)
        end
    end

    local allEvents = {}

    local integration = AA.saved.pve_integration
    local bar = (integration == "bigwigs" and AA.checkBigWigs("tank"))
            or (integration == "blizzard" and AA.checkBlizzard("tank"))
            or (integration == "dbm" and AA.checkDBM("tank"))
    if bar then
        local alreadyTracked = false
        for _, event in ipairs(tankBusterEvents) do
            -- Match by spell ID first (always available), then by enemy GUID if both have enemy
            local spellMatches = event.spellID == bar.spellID
            local enemyMatches = true
            if event.enemy and bar.enemy then
                enemyMatches = event.enemy.guid == bar.enemy.guid
            end

            if spellMatches and enemyMatches then
                alreadyTracked = true
                break
            end
        end

        if not alreadyTracked then
            local damageInfo = getDamageInfoForSpell(bar.spellID, bar.enemy)
            if damageInfo then
                damageInfo.damageTime = bar.damageTime
            end

            table.insert(allEvents, {
                enemy = bar.enemy,
                spellID = bar.spellID,
                spellName = bar.spellName,
                target = AA.tank and AA.tank.exists and AA.tank or AA.player,
                prepareTime = bar.prepareTime,
                prepareTimeExpiry = bar.prepareTimeExpiry,
                damageTime = bar.damageTime,
                startTime = bar.startTime,
                endTime = bar.endTime,
                damageInfo = damageInfo,
                dbm = true,
                instant = bar.instant or false
            })
        end
    end

    local activeDebuffs = AA.PveDebuffsAll and AA.PveDebuffsAll() or {}

    for _, event in ipairs(tankBusterEvents) do
        local modifiedEvent = event
        if event.associatedDebuff and event.damageInfo and event.damageInfo.damageTick then
            local isDebuffActive = false
            for __2, debuff in ipairs(activeDebuffs) do
                if debuff.spellID == event.associatedDebuff then
                    isDebuffActive = true
                    break
                end
            end

            if isDebuffActive then
                modifiedEvent = {}
                for k, v in pairs(event) do
                    modifiedEvent[k] = v
                end
                modifiedEvent.damageInfo = {}
                for k, v in pairs(event.damageInfo) do
                    modifiedEvent.damageInfo[k] = v
                end
                modifiedEvent.damageInfo.damageTick = nil
                modifiedEvent.damageInfo.damageTicks = nil
            end
        end
        table.insert(allEvents, modifiedEvent)
    end

    if #allEvents == 0 then
        return false
    end

    -- Find the closest event
    local minDamageTime = math.huge
    local nextEvent

    for _, event in ipairs(allEvents) do
        if event.damageTime < minDamageTime then
            minDamageTime = event.damageTime
            nextEvent = event
        end
    end

    if nextEvent then
        -- Update prepareTime dynamically based on expiry
        if nextEvent.prepareTimeExpiry and AA.time >= nextEvent.prepareTimeExpiry then
            nextEvent.prepareTime = math.huge
        end
    end

    return nextEvent
end

local tankBusterCached = AA.cch:new(3, tankBuster)
AA.TankBuster = tankBusterCached
AA.tankBuster = tankBusterCached

-- Get all tank buster events (for tracer and other systems that need all events)
local function tankBusterAll()
    -- Clean up expired events
    for i = #tankBusterEvents, 1, -1 do
        local event = tankBusterEvents[i]

        if not event.enemy or not event.enemy.exists or event.enemy.dead then
            table.remove(tankBusterEvents, i)
        elseif AA.time > event.endTime then
            -- Use endTime which already includes the buffer
            table.remove(tankBusterEvents, i)
        end
    end

    local allEvents = {}

    local integration = AA.saved.pve_integration
    local dbmBars = (integration == "bigwigs" and AA.checkBigWigsAll("tank"))
            or (integration == "blizzard" and AA.checkBlizzardAll("tank"))
            or (integration == "dbm" and AA.checkDBMAll("tank"))
            or {}
    for _, bar in ipairs(dbmBars) do
        -- Check if we already have this event from combat log
        local alreadyTracked = false
        for __2, event in ipairs(tankBusterEvents) do
            -- Match by spell ID first (always available), then by enemy GUID if both have enemy
            local spellMatches = event.spellID == bar.spellID
            local enemyMatches = true
            if event.enemy and bar.enemy then
                enemyMatches = event.enemy.guid == bar.enemy.guid
            end

            if spellMatches and enemyMatches then
                alreadyTracked = true
                break
            end
        end

        if not alreadyTracked then
            local damageInfo = getDamageInfoForSpell(bar.spellID, bar.enemy)
            if damageInfo then
                damageInfo.damageTime = bar.damageTime
            end

            table.insert(allEvents, {
                enemy = bar.enemy,
                spellID = bar.spellID,
                spellName = bar.spellName,
                target = AA.tank and AA.tank.exists and AA.tank or AA.player,
                prepareTime = bar.prepareTime,
                prepareTimeExpiry = bar.prepareTimeExpiry,
                damageTime = bar.damageTime,
                startTime = bar.startTime,
                endTime = bar.endTime,
                damageInfo = damageInfo,
                dbm = true
            })
        end
    end

    -- Get all active PvE debuffs for checking
    local activeDebuffs = AA.PveDebuffsAll()

    -- Add all tracked tank buster events
    for _, event in ipairs(tankBusterEvents) do
        -- Check if we should exclude ticks for this event
        local modifiedEvent = event
        if event.associatedDebuff and event.damageInfo and event.damageInfo.damageTick then
            -- Only filter if this debuff is currently active
            local isDebuffActive = false
            for __2, debuff in ipairs(activeDebuffs) do
                if debuff.spellID == event.associatedDebuff then
                    isDebuffActive = true
                    break
                end
            end

            if isDebuffActive then
                modifiedEvent = {}
                for k, v in pairs(event) do
                    modifiedEvent[k] = v
                end
                modifiedEvent.damageInfo = {}
                for k, v in pairs(event.damageInfo) do
                    modifiedEvent.damageInfo[k] = v
                end
                modifiedEvent.damageInfo.damageTick = nil
                modifiedEvent.damageInfo.damageTicks = nil
            end
        end
        table.insert(allEvents, modifiedEvent)
    end

    for _, event in ipairs(allEvents) do
        if event.prepareTimeExpiry and AA.time >= event.prepareTimeExpiry then
            event.prepareTime = math.huge
        end
    end

    return allEvents
end

local tankBusterAllCached = AA.cch:new(3, tankBusterAll)
AA.TankBusterAll = tankBusterAllCached
AA.tankBusterAll = tankBusterAllCached

AA.onEvent(function(info, event, source, dest)
    if not AA.pve then
        return
    end

    if event == "SPELL_CAST_START" or event == "SPELL_CAST_SUCCESS" then
        if not source.enemy then
            return
        end

        if source.dist > AA.player.range() then
            return
        end

        local foundSpellID, foundSpellName = select(12, unpack(info))
        local spellInfo = getTankBusters()[foundSpellID]
        if not spellInfo then
            return
        end

        local eventPrepareTime, eventPrepareTimeExpiry, eventDamageTime, startTime, endTime
        local eventTarget = (source.castTarget and source.castTarget.exists and source.castTarget) or
                            (AA.tank and AA.tank.exists and AA.tank) or
                            AA.player
        local isInterruptible = false
        local additionalDuration = 0
        local delay = spellInfo.delay or 0
        local castID = source.castID
        local channelID = source.channelID
        local castRemains = source.castRemains
        local channelRemains = source.channelRemains
        local castInterruptible = source.castInterruptible
        local channelInterruptible = source.channelInterruptible
        local channelTimeComplete = source.channelTimeComplete
        local sourceLevel = source.level

        local isCastingSameSpell = castID and castID == foundSpellID
        local isChannelingSameSpell = channelID and channelID == foundSpellID
        local isInstant = spellInfo.instant and not isCastingSameSpell and not isChannelingSameSpell

        if isInstant then
            eventDamageTime = AA.time + delay
            startTime = AA.time
            endTime = AA.time + (spellInfo.duration or AA.gcd) + delay + 3

            if spellInfo.duration then
                eventPrepareTime = AA.time
                eventPrepareTimeExpiry = AA.time + (spellInfo.duration * 0.25) + delay
            else
                eventPrepareTime = math.huge
                eventPrepareTimeExpiry = math.huge
            end

            isInterruptible = false
        else
            eventDamageTime = AA.time + castRemains + delay
            startTime = AA.time
            if spellInfo.duration then
                additionalDuration = spellInfo.duration
            elseif channelRemains and channelRemains > 0 then
                additionalDuration = math.min(channelRemains, 10)
            end

            endTime = AA.time + castRemains + additionalDuration + delay + 3
            local canInterrupt = (castID and castInterruptible) or
                    (channelID and channelInterruptible)
            isInterruptible = canInterrupt and sourceLevel == AA.player.level

            eventPrepareTime = math.huge
            eventPrepareTimeExpiry = math.huge

            if not canInterrupt then
                eventPrepareTime = AA.time
                eventPrepareTimeExpiry = eventDamageTime
            elseif sourceLevel ~= AA.player.level then
                if castID then
                    eventPrepareTime = AA.time + castRemains - AA.buffer + delay
                    eventPrepareTimeExpiry = eventDamageTime
                elseif channelID then
                    local totalChannelTime = channelTimeComplete + channelRemains
                    local channelElapsed = channelTimeComplete
                    local quarterChannel = totalChannelTime / 4

                    if channelElapsed <= quarterChannel and channelElapsed <= 3 then
                        eventPrepareTime = AA.time
                        eventPrepareTimeExpiry = AA.time + math.min(quarterChannel - channelElapsed, 3 - channelElapsed)
                    end
                end
            end
        end

        local newEvent = {
            enemy = source,
            target = eventTarget,
            spellID = foundSpellID,
            spellName = foundSpellName,
            prepareTime = eventPrepareTime,
            prepareTimeExpiry = eventPrepareTimeExpiry,
            damageTime = eventDamageTime,
            startTime = startTime,
            endTime = endTime,
            dbm = false,
            isInterruptible = isInterruptible  -- Track if spell can be interrupted
        }

        -- Check if we have damage data from pve_debuffs
        local debuffSpellID = spellInfo.associatedDebuff or foundSpellID
        local pveDebuffInfo = getPveDebuffs()[debuffSpellID]
        local hasDebuffDamage = pveDebuffInfo and pveDebuffInfo.hasDamage

        -- Add damage info if spell has damage data (from config or pve_debuffs) and not interruptible
        if (spellInfo.hasDamage or hasDebuffDamage) and not isInterruptible then
            -- Get initial damage type from spell config
            local initialDamageType = spellInfo.damage or "physical"

            -- Try to get tick damage from pve_debuffs list if available
            local damageTick = spellInfo.damageTick
            local damageTicks = spellInfo.damageTicks
            local tickDamageType = nil
            local isBleed = spellInfo.isBleed or false

            if pveDebuffInfo then
                -- Use tick data from pve_debuffs list for consistency
                damageTick = pveDebuffInfo.damageTick or damageTick
                damageTicks = pveDebuffInfo.damageTicks or damageTicks

                -- Get tick damage type from pve_debuffs
                if pveDebuffInfo.damage then
                    tickDamageType = pveDebuffInfo.damage
                end

                -- Check if it's a bleed
                if pveDebuffInfo.isBleed then
                    isBleed = true
                end

                -- Mark that this event has a debuff in pve_debuffs list (for filtering later)
                newEvent.associatedDebuff = debuffSpellID
            end

            -- Determine final damage type
            local finalDamageType = initialDamageType

            -- If we have ticks with different damage type, use split damage types
            if damageTicks and damageTicks > 0 and tickDamageType and tickDamageType ~= initialDamageType then
                if initialDamageType == "physical" and tickDamageType == "magic" then
                    finalDamageType = "physical_magic"
                elseif initialDamageType == "magic" and tickDamageType == "physical" then
                    finalDamageType = "magic_physical"
                end
            end

            -- Calculate effective duration
            local effectiveDuration

            -- First priority: explicit duration from config
            if spellInfo.duration then
                effectiveDuration = spellInfo.duration
                -- Second priority: channel duration
            elseif additionalDuration and additionalDuration > 0 then
                effectiveDuration = additionalDuration
                -- Fallback: calculate from ticks (1 sec per tick default)
            elseif damageTicks and damageTicks > 0 then
                effectiveDuration = damageTicks
            end

            newEvent.damageInfo = {
                damage = spellInfo.damageInitial or 0,
                damageTick = damageTick, -- Use pve_debuffs data if available
                damageTicks = damageTicks, -- Use pve_debuffs data if available
                damageType = finalDamageType, -- Use the determined damage type (possibly split)
                isBleed = isBleed, -- Use combined bleed flag
                isAoE = false, -- Tank busters are single target
                damageTime = eventDamageTime,
                duration = effectiveDuration, -- Use the calculated duration
                isTrash = source.level ~= -1, -- Boss level is -1, everything else is trash
            }
            
            -- For DOT-only damage (no initial damage), set prepare time to math.huge
            -- The PvE debuff system will handle the prepare time when the debuff is detected
            if (not spellInfo.damageInitial or spellInfo.damageInitial == 0) and 
               damageTicks and damageTicks > 0 then
                -- This is a DOT-only spell, no immediate damage to defend against
                local oldPrepareTime = newEvent.prepareTime
                eventPrepareTime = math.huge  -- No immediate damage, don't prepare
                eventPrepareTimeExpiry = math.huge  -- No expiry for DOT-only
                newEvent.prepareTime = eventPrepareTime
                newEvent.prepareTimeExpiry = eventPrepareTimeExpiry
                AA.debug.pve(string.format("[TANK BUSTER] DOT-only spell %s: set prepare time to math.huge (was %.1f, damage at %.1f)", 
                    foundSpellName, 
                    oldPrepareTime < math.huge and (oldPrepareTime - AA.time) or math.huge, 
                    eventDamageTime - AA.time))
            end
        end

        -- Check if we already have this event from the same enemy
        local updated = false
        for i, event_2 in ipairs(tankBusterEvents) do
            if event_2.enemy.guid == source.guid and event_2.spellID == foundSpellID then
                tankBusterEvents[i] = newEvent
                updated = true
                AA.debug.pve("[TANK BUSTER] Updated tank buster: " .. foundSpellName)
                break
            end
        end

        -- If not found, add new event
        if not updated then
            table.insert(tankBusterEvents, newEvent)
            AA.debug.pve("[TANK BUSTER] New tank buster: "
                    .. foundSpellName .. " -> " .. tostring(eventTarget.name)
                    .. " - dmg:" .. tostring(spellInfo.damage or "mixed"))
        end

        -- Set timer to check if cast/channel was interrupted (not needed for instant spells)
        if not spellInfo.instant then
            local checkTime = source.castRemains - AA.spellCastBuffer - AA.buffer
            if checkTime > 0 then
                C_Timer.After(checkTime, function()
                    -- Check if cast/channel was interrupted
                    if not source.castID and not source.channelID then
                        for i, event_2 in ipairs(tankBusterEvents) do
                            if event_2.enemy.guid == source.guid and event_2.spellID == foundSpellID then
                                table.remove(tankBusterEvents, i)
                                AA.debug.pve("[TANK BUSTER] Removed interrupted event: " .. foundSpellName)
                                break
                            end
                        end
                    end
                end)
            end
        end
    end
end)
