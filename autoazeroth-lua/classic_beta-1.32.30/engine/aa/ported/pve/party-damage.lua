-- PORTED TO AA -- aa/ported/pve/party-damage.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/pve/party-damage.lua.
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

-- Lazily resolve the Party Damage list from the List component
local function getPartyDamageSpells()
    return AA.GetList("party_damage") or {}
end

-- Helper to get PvE debuffs list
local function getPveDebuffs()
    return AA.GetList("pve_debuffs") or {}
end

local partyDamageEvents = {}

-- Helper function to get damage info for a spell (from party_damage or pve_debuffs)
local function getDamageInfoForSpell(spellID, enemy)
    -- First check party_damage list
    local partyDamageInfo = getPartyDamageSpells()[spellID]
    if partyDamageInfo and partyDamageInfo.hasDamage then
        -- Get initial damage type
        local initialDamageType = partyDamageInfo.damage or "magic"  -- Default to magic for party damage

        -- Check pve_debuffs for tick data
        local debuffSpellID = partyDamageInfo.associatedDebuff or spellID
        local pveDebuffInfo = getPveDebuffs()[debuffSpellID]

        local damageTick = partyDamageInfo.damageTick
        local damageTicks = partyDamageInfo.damageTicks
        local tickDamageType
        local isBleed = partyDamageInfo.isBleed or false

        if pveDebuffInfo then
            -- Use tick data from pve_debuffs if available
            damageTick = pveDebuffInfo.damageTick or damageTick
            damageTicks = pveDebuffInfo.damageTicks or damageTicks

            -- Get tick damage type
            if pveDebuffInfo.damage then
                tickDamageType = pveDebuffInfo.damage
            end

            -- Check if it's a bleed
            if pveDebuffInfo.isBleed then
                isBleed = true
            end
        end

        -- Determine final damage type
        local finalDamageType = initialDamageType
        if damageTicks and damageTicks > 0 and tickDamageType and tickDamageType ~= initialDamageType then
            if initialDamageType == "physical" and tickDamageType == "magic" then
                finalDamageType = "physical_magic"
            elseif initialDamageType == "magic" and tickDamageType == "physical" then
                finalDamageType = "magic_physical"
            end
        end

        -- Calculate duration - if not specified, assume 1 second per tick
        local duration = partyDamageInfo.duration or (damageTicks and damageTicks > 0 and damageTicks) or AA.gcd

        return {
            damage = partyDamageInfo.damageInitial or 0,
            damageTick = damageTick,
            damageTicks = damageTicks,
            damageType = finalDamageType,
            isBleed = isBleed,
            isAoE = true, -- Party damage is AoE
            damageTime = AA.time, -- Will be updated by caller
            duration = duration,
            isTrash = enemy and enemy.level ~= -1 or false
        }
    end

    -- Fallback to pve_debuffs list
    local pveDebuffInfo_2 = getPveDebuffs()[spellID]
    if pveDebuffInfo_2 and pveDebuffInfo_2.hasDamage then
        return {
            damage = pveDebuffInfo_2.damageInitial or 0,
            damageTick = pveDebuffInfo_2.damageTick,
            damageTicks = pveDebuffInfo_2.damageTicks,
            damageType = pveDebuffInfo_2.damage or "magic",
            isBleed = pveDebuffInfo_2.isBleed or false,
            isAoE = true, -- Party damage is AoE
            damageTime = AA.time, -- Will be updated by caller
            duration = (pveDebuffInfo_2.damageTicks and pveDebuffInfo_2.damageTicks > 0 and pveDebuffInfo_2.damageTicks) or AA.gcd, -- Assume 1s per tick
            isTrash = enemy and enemy.level ~= -1 or false
        }
    end

    return nil
end

local function insertBloomPartyDamage()
    for _, event in ipairs(partyDamageEvents) do
        if event.spellName == "Bloom" then
            return true
        end
    end

    local bloomEvent = {
        enemy = AA.target,
        spellID = 0,
        spellName = "Bloom",
        prepareTime = math.huge,
        prepareTimeExpiry = math.huge, -- Expire when damage happens
        damageTime = AA.time + 2,
        startTime = AA.time, -- Bloom trigger time
        endTime = AA.time + 5, -- Bloom expires (3 sec after damage)
        move = false, -- No movement required for Bloom
        dbm = false, -- Not from DBM
        isInterruptible = false, -- Can't interrupt Bloom
        -- Bloom doesn't have damageInfo since it's a special event
        -- No associatedDebuff since Bloom doesn't apply a debuff
    }

    AA.debug.pve("[PARTY DAMAGE] Added new Bloom event")
    table.insert(partyDamageEvents, bloomEvent)

    return true
end

local function getPartyHPAvg()
    local count = 0
    local sum = 0

    AA.fgroup.loop(function(friend)
        if friend.dead then
            return
        end

        count = count + 1
        sum = sum + friend.hp
    end)

    return count >= 2 and sum / count or 100
end

local function partyDamage()
    if AA.pvp then
        return false
    end

    if AA.player.healer
            and not AA.Setting("auto_bloom", true)
            and not AA.bloom then
        return false
    end

    for i = #partyDamageEvents, 1, -1 do
        local event = partyDamageEvents[i]

        if not event.enemy or not event.enemy.exists or event.enemy.dead then
            AA.debug.pve("[PARTY DAMAGE] Removed " .. event.spellName .. ", enemy nil/doesn't exist.")
            table.remove(partyDamageEvents, i)
        elseif AA.time > event.endTime and not event.enemy.channeling then
            -- Use endTime which already includes the 3 sec buffer, but keep if still channeling
            AA.debug.pve("[PARTY DAMAGE] Expired event removed: " .. event.spellName)
            table.remove(partyDamageEvents, i)
        end
    end

    local allEvents = {}

    local integration = AA.saved.pve_integration
    local bar = (integration == "bigwigs" and AA.checkBigWigs("party"))
            or (integration == "blizzard" and AA.checkBlizzard("party"))
            or (integration == "dbm" and AA.checkDBM("party"))
    if bar then
        -- Check if we already have this event from combat log (which takes priority)
        local alreadyTracked = false
        for _, event in ipairs(partyDamageEvents) do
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

        -- Only add DBM bar if we don't already have a combat log event for this enemy/spell
        if not alreadyTracked then
            -- Get damage info for this spell
            local damageInfo = getDamageInfoForSpell(bar.spellID, bar.enemy)
            if damageInfo then
                damageInfo.damageTime = bar.damageTime  -- Update with actual damage time
            end

            table.insert(allEvents, {
                enemy = bar.enemy,
                spellID = bar.spellID,
                spellName = bar.spellName,
                prepareTime = bar.prepareTime,
                prepareTimeExpiry = bar.prepareTimeExpiry,
                damageTime = bar.damageTime,
                startTime = bar.startTime, -- Already calculated in dbm-bars.lua
                endTime = bar.endTime, -- Already calculated in dbm-bars.lua
                damageInfo = damageInfo, -- Add damage info if available
                dbm = true,
                instant = bar.instant or false
            })
        end
    end

    -- Get all AOE PvE debuffs
    local allDebuffs = AA.PveDebuffsAll()
    local processedDebuffSpells = {} -- Track which spell IDs we've already processed
    
    for _, debuff in ipairs(allDebuffs) do
        if debuff.aoe and not processedDebuffSpells[debuff.spellID] then
            -- Mark as processed to prevent duplicates from multi-target AOE
            processedDebuffSpells[debuff.spellID] = true
            
            -- Check if we already have this debuff in our combat log events
            -- Match either direct spell ID or associatedDebuff
            local existingEvent
            for __2, event in ipairs(partyDamageEvents) do
                if event.spellID == debuff.spellID or event.associatedDebuff == debuff.spellID then
                    existingEvent = event
                    break
                end
            end

            if existingEvent then
                -- Update the existing event in partyDamageEvents with debuff timing data
                -- This event will be added to allEvents later in the loop
                existingEvent.enemy = debuff.enemy or existingEvent.enemy
                existingEvent.prepareTime = debuff.prepareTime or debuff.startTime
                existingEvent.prepareTimeExpiry = debuff.prepareTimeExpiry or math.huge
                existingEvent.endTime = debuff.endTime -- Use precise expiry from debuff
                existingEvent.debuff = true
                -- Keep original damageTime, startTime, damageInfo, move, isInterruptible from combat log
            else
                -- Add the debuff as a new event
                -- Use prepareTime and prepareTimeExpiry from the debuff object

                table.insert(allEvents, {
                    enemy = debuff.enemy, -- Use actual enemy from debuff caster
                    spellID = debuff.spellID,
                    spellName = debuff.spellName,
                    prepareTime = debuff.prepareTime or debuff.startTime, -- Use prepareTime from debuff
                    prepareTimeExpiry = debuff.prepareTimeExpiry or math.huge, -- Use prepareTimeExpiry from debuff
                    damageTime = debuff.startTime, -- When debuff was applied
                    startTime = debuff.startTime, -- Use startTime from debuff object
                    endTime = debuff.endTime, -- Use endTime from debuff object
                    debuff = true,
                    isInterruptible = false  -- Debuffs are already applied, can't be interrupted
                    -- NOTE: No damageInfo here to avoid double counting in willSurviveEvents
                    -- PvE debuffs are handled per-target in willSurviveEvents
                })
            end
        end
    end

    if AA.bloom or getPartyHPAvg() < 70 then
        insertBloomPartyDamage()
    end

    for _, event in ipairs(partyDamageEvents) do
        -- Check if we should exclude ticks for this event
        local modifiedEvent = event
        if event.associatedDebuff and event.damageInfo and event.damageInfo.damageTick then
            -- Only filter if this debuff is currently active
            local isDebuffActive = false
            for __2, debuff in ipairs(allDebuffs) do
                if debuff.spellID == event.associatedDebuff then
                    isDebuffActive = true
                    AA.debug.pve(string.format("[PARTY DAMAGE] Found active debuff %s (%d), removing tick damage", 
                        event.spellName, event.associatedDebuff))
                    break
                end
            end

            if isDebuffActive then
                -- Clone the event and remove tick damage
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
            else
                AA.debug.pve(string.format("[PARTY DAMAGE] Debuff %s (%d) not found in active debuffs, keeping tick damage", 
                    event.spellName, event.associatedDebuff))
            end
        end
        table.insert(allEvents, modifiedEvent)
    end

    if #allEvents == 0 then
        return false
    end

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

local partyDamageCached = AA.cch:new(3, partyDamage)
AA.PartyDamage = partyDamageCached
AA.partyDamage = partyDamageCached

-- Get all party damage events (for tracer and other systems that need all events)
local function partyDamageAll()
    if AA.pvp then
        return {}
    end

    if AA.player.healer
            and not AA.Setting("auto_bloom", true)
            and not AA.bloom then
        return {}
    end

    for i = #partyDamageEvents, 1, -1 do
        local event = partyDamageEvents[i]

        if not event.enemy or not event.enemy.exists or event.enemy.dead then
            AA.debug.pve("[PARTY DAMAGE] Removed " .. event.spellName .. ", enemy nil/doesn't exist.")
            table.remove(partyDamageEvents, i)
        elseif AA.time > event.endTime and not event.enemy.channeling then
            -- Use endTime which already includes the 3 sec buffer, but keep if still channeling
            AA.debug.pve("[PARTY DAMAGE] Expired event removed: " .. event.spellName)
            table.remove(partyDamageEvents, i)
        end
    end

    local allEvents = {}

    local integration = AA.saved.pve_integration
    local dbmBars = (integration == "bigwigs" and AA.checkBigWigsAll("party"))
            or (integration == "blizzard" and AA.checkBlizzardAll("party"))
            or (integration == "dbm" and AA.checkDBMAll("party"))
            or {}
    for _, bar in ipairs(dbmBars) do
        -- Check if we already have this event from combat log
        local alreadyTracked = false
        for __2, event in ipairs(partyDamageEvents) do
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

        -- Only add DBM bar if we don't already have a combat log event for this enemy/spell
        if not alreadyTracked then
            -- Get damage info for this spell
            local damageInfo = getDamageInfoForSpell(bar.spellID, bar.enemy)
            if damageInfo then
                damageInfo.damageTime = bar.damageTime  -- Update with actual damage time
            end

            table.insert(allEvents, {
                enemy = bar.enemy,
                spellID = bar.spellID,
                spellName = bar.spellName,
                prepareTime = bar.prepareTime,
                prepareTimeExpiry = bar.prepareTimeExpiry,
                damageTime = bar.damageTime, -- Set to math.huge if in lists
                startTime = bar.startTime, -- Already calculated in dbm-bars.lua
                endTime = bar.endTime, -- Already calculated in dbm-bars.lua
                damageInfo = damageInfo, -- Add damage info if available
                dbm = true
            })
        end
    end

    -- Get all AOE PvE debuffs
    local allDebuffs = AA.PveDebuffsAll()
    local processedDebuffSpells = {} -- Track which spell IDs we've already processed
    
    for _, debuff in ipairs(allDebuffs) do
        if debuff.aoe and not processedDebuffSpells[debuff.spellID] then
            -- Mark as processed to prevent duplicates from multi-target AOE
            processedDebuffSpells[debuff.spellID] = true
            
            -- Check if we already have this debuff in our combat log events
            -- Match either direct spell ID or associatedDebuff
            local existingEvent
            for __2, event in ipairs(partyDamageEvents) do
                if event.spellID == debuff.spellID or event.associatedDebuff == debuff.spellID then
                    existingEvent = event
                    break
                end
            end

            if existingEvent then
                -- Update the existing event in partyDamageEvents with debuff timing data
                -- This event will be added to allEvents later in the loop
                existingEvent.enemy = debuff.enemy or existingEvent.enemy
                existingEvent.prepareTime = debuff.prepareTime or debuff.startTime
                existingEvent.prepareTimeExpiry = debuff.prepareTimeExpiry or math.huge
                existingEvent.endTime = debuff.endTime -- Use precise expiry from debuff
                existingEvent.debuff = true
                -- Keep original damageTime, startTime, damageInfo, move, isInterruptible from combat log
            else
                -- Add the debuff as a new event
                -- Use prepareTime and prepareTimeExpiry from the debuff object

                table.insert(allEvents, {
                    enemy = debuff.enemy, -- Use actual enemy from debuff caster
                    spellID = debuff.spellID,
                    spellName = debuff.spellName,
                    prepareTime = debuff.prepareTime or debuff.startTime, -- Use prepareTime from debuff
                    prepareTimeExpiry = debuff.prepareTimeExpiry or math.huge, -- Use prepareTimeExpiry from debuff
                    damageTime = debuff.startTime, -- When debuff was applied
                    startTime = debuff.startTime, -- Use startTime from debuff object
                    endTime = debuff.endTime, -- Use endTime from debuff object
                    debuff = true,
                    isInterruptible = false  -- Debuffs are already applied, can't be interrupted
                    -- NOTE: No damageInfo here to avoid double counting in willSurviveEvents
                    -- PvE debuffs are handled per-target in willSurviveEvents
                })
            end
        end
    end

    if AA.bloom or getPartyHPAvg() < 70 then
        insertBloomPartyDamage()
    end

    for _, event in ipairs(partyDamageEvents) do
        -- Check if we should exclude ticks for this event
        local modifiedEvent = event
        if event.associatedDebuff and event.damageInfo and event.damageInfo.damageTick then
            -- Only filter if this debuff is currently active
            local isDebuffActive = false
            for __2, debuff in ipairs(allDebuffs) do
                if debuff.spellID == event.associatedDebuff then
                    isDebuffActive = true
                    AA.debug.pve(string.format("[PARTY DAMAGE] Found active debuff %s (%d), removing tick damage", 
                        event.spellName, event.associatedDebuff))
                    break
                end
            end

            if isDebuffActive then
                -- Clone the event and remove tick damage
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
            else
                AA.debug.pve(string.format("[PARTY DAMAGE] Debuff %s (%d) not found in active debuffs, keeping tick damage", 
                    event.spellName, event.associatedDebuff))
            end
        end
        table.insert(allEvents, modifiedEvent)
    end

    -- Update prepareTime dynamically based on expiry for all events
    for _, event in ipairs(allEvents) do
        if event.prepareTimeExpiry and AA.time >= event.prepareTimeExpiry then
            event.prepareTime = math.huge
        end
    end

    return allEvents
end

local partyDamageAllCached = AA.cch:new(3, partyDamageAll)
AA.PartyDamageAll = partyDamageAllCached
AA.partyDamageAll = partyDamageAllCached

AA.onEvent(function(info, ev, source, dest)
    if not AA.pve then
        return
    end

    if ev == "SPELL_CAST_START" or ev == "SPELL_CAST_SUCCESS" then
        if not source.enemy then
            return
        end

        if source.dist > AA.player.range() then
            return
        end

        local foundSpellID, foundSpellName = select(12, unpack(info))
        local spellInfo = getPartyDamageSpells()[foundSpellID]
        if not spellInfo then
            return
        end

        local time, damageTime, startTime, endTime, prepareTime, prepareTimeExpiry
        local delay = spellInfo.delay or 0
        local isInterruptible = false
        local additionalDuration = 0  -- Declare here so it's accessible everywhere

        -- Cache source properties to avoid multiple lookups
        local castID = source.castID
        local channelID = source.channelID
        local castRemains = source.castRemains
        local channelRemains = source.channelRemains
        local castInterruptible = source.castInterruptible
        local channelTimeComplete = source.channelTimeComplete
        local channelInterruptible = source.channelInterruptible
        local sourceLevel = source.level

        -- Protection: if there's a cast/channel for this same spell, it's not instant
        -- Check if the cast/channel ID matches the spell ID we're tracking
        local isCastingSameSpell = castID and castID == foundSpellID
        local isChannelingSameSpell = channelID and channelID == foundSpellID
        local isInstant = spellInfo.instant and not isCastingSameSpell and not isChannelingSameSpell

        if isInstant then
            -- Instant cast spell - damage happens immediately (but can have delay)
            time = delay
            damageTime = AA.time + delay
            startTime = AA.time
            -- Use duration if specified, otherwise use gcd, then add delay + 3 sec buffer
            endTime = AA.time + (spellInfo.duration or AA.gcd) + delay + 3

            -- For instant spells with duration, prepare immediately and expire 1/4 into duration
            if spellInfo.duration then
                prepareTime = AA.time  -- Prepare immediately
                prepareTimeExpiry = AA.time + (spellInfo.duration * 0.25) + delay  -- Expire 1/4 into duration
            else
                prepareTime = math.huge  -- No duration, no prepare time
                prepareTimeExpiry = math.huge
            end

            -- Instant spells can't be interrupted
            isInterruptible = false
        else
            -- Normal cast/channel spell
            time = castRemains + delay
            damageTime = AA.time + time
            startTime = AA.time  -- Cast/channel starts now

            -- Determine additional duration (channel time or spell duration)
            if spellInfo.duration then
                additionalDuration = spellInfo.duration
            elseif channelRemains and channelRemains > 0 then
                additionalDuration = math.min(channelRemains, 5)
            end

            -- When cast/channel ends + additional duration + delay + 3 sec buffer
            endTime = AA.time + castRemains + additionalDuration + delay + 3

            -- Check if cast/channel is interruptible
            -- Can interrupt if: cast/channel is interruptible AND same level as player
            local canInterrupt = (castID and castInterruptible) or
                    (channelID and channelInterruptible)
            isInterruptible = canInterrupt and sourceLevel == AA.player.level

            -- Prepare time logic:
            prepareTime = math.huge  -- Default: don't prepare
            prepareTimeExpiry = math.huge

            if not canInterrupt then
                -- Spell cannot be interrupted, prepare immediately
                prepareTime = AA.time
                prepareTimeExpiry = damageTime  -- Expire when damage happens
            elseif sourceLevel ~= AA.player.level then
                -- Different level, can't interrupt
                if castID then
                    -- It's a cast - prepare at cast end minus buffer
                    prepareTime = AA.time + castRemains - AA.buffer + delay
                    prepareTimeExpiry = damageTime  -- Expire when damage happens
                elseif channelID then
                    -- It's a channel - check if we should prepare based on channel progress
                    local totalChannelTime = channelTimeComplete + channelRemains
                    local channelElapsed = channelTimeComplete
                    local quarterChannel = totalChannelTime / 4

                    -- Only prepare if we're still in the first quarter of the channel and less than 3 sec elapsed
                    if channelElapsed <= quarterChannel and channelElapsed <= 3 then
                        prepareTime = AA.time
                        prepareTimeExpiry = AA.time + math.min(quarterChannel - channelElapsed, 3 - channelElapsed)
                    end
                end
            end
            -- If same level and interruptible, never prepare (prepareTime stays math.huge)
        end

        local timeToImpact = math.floor((damageTime - AA.time) * 10) / 10
        local timeToPrepare = prepareTime < math.huge and math.floor((prepareTime - AA.time) * 10) / 10 or "N/A"

        local newEvent = {
            enemy = source,
            spellID = foundSpellID,
            spellName = foundSpellName,
            prepareTime = prepareTime,
            prepareTimeExpiry = prepareTimeExpiry,
            damageTime = damageTime,
            startTime = startTime,
            endTime = endTime,
            move = spellInfo.move,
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
            local initialDamageType = spellInfo.damage or "magic"  -- Default to magic for party damage

            -- Try to get tick damage from pve_debuffs list if available
            local damageTick = spellInfo.damageTick
            local damageTicks = spellInfo.damageTicks
            local tickDamageType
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
            local effectiveDuration = nil

            -- First priority: explicit duration from config
            if spellInfo.duration then
                effectiveDuration = spellInfo.duration
                -- Second priority: channel duration
            elseif additionalDuration and additionalDuration > 0 then
                effectiveDuration = additionalDuration
                -- Fallback: assume 1 second per tick when duration not specified
            elseif damageTicks and damageTicks > 0 then
                effectiveDuration = damageTicks
            end

            newEvent.damageInfo = {
                damage = spellInfo.damageInitial or 0,
                damageTick = damageTick, -- Use pve_debuffs data if available
                damageTicks = damageTicks, -- Use pve_debuffs data if available
                damageType = finalDamageType, -- Use the determined damage type (possibly split)
                isBleed = isBleed, -- Use combined bleed flag
                isAoE = true, -- Party damage is AoE
                damageTime = damageTime,
                duration = effectiveDuration, -- Use the calculated duration
                isTrash = source.level ~= -1, -- Boss level is -1, everything else is trash
            }
            
            -- For DOT-only damage (no initial damage), set prepare time to math.huge
            -- The PvE debuff system will handle the prepare time when the debuff is detected
            if (not spellInfo.damageInitial or spellInfo.damageInitial == 0) and 
               damageTicks and damageTicks > 0 then
                -- This is a DOT-only spell, no immediate damage to defend against
                local oldPrepareTime = newEvent.prepareTime
                prepareTime = math.huge  -- No immediate damage, don't prepare
                prepareTimeExpiry = math.huge  -- No expiry for DOT-only
                newEvent.prepareTime = prepareTime
                newEvent.prepareTimeExpiry = prepareTimeExpiry
                AA.debug.pve(string.format("[PARTY DAMAGE] DOT-only spell %s: set prepare time to math.huge (was %.1f, damage at %.1f)", 
                    foundSpellName, 
                    oldPrepareTime < math.huge and (oldPrepareTime - AA.time) or math.huge, 
                    damageTime - AA.time))
            end
        end

        -- Calculate actual prepare time for debug message (after DOT-only modification)
        local actualTimeToPrepare = newEvent.prepareTime < math.huge and 
            math.floor((newEvent.prepareTime - AA.time) * 10) / 10 or "N/A"
        
        local updated = false
        for i, event in ipairs(partyDamageEvents) do
            if event.enemy.guid == source.guid then
                partyDamageEvents[i] = newEvent
                updated = true
                AA.debug.pve(string.format("[PARTY DAMAGE] Updated: %s | Prepare in: %s sec | Damage in: %.1f sec",
                        foundSpellName,
                        actualTimeToPrepare,
                        timeToImpact))
                break
            end
        end

        if not updated then
            table.insert(partyDamageEvents, newEvent)
            AA.debug.pve(string.format("[PARTY DAMAGE] New event: %s | Prepare in: %s sec | Damage in: %.1f sec",
                    foundSpellName,
                    actualTimeToPrepare,
                    timeToImpact))
        end

        -- Set timer to check if cast/channel was interrupted (not needed for instant spells)
        if not spellInfo.instant then
            local checkTime = time - AA.spellCastBuffer - AA.buffer - delay
            if checkTime > 0 then
                C_Timer.After(checkTime, function()
                    -- Check if cast/channel was interrupted
                    if not source.castID and not source.channelID then
                        for i, event in ipairs(partyDamageEvents) do
                            if event.enemy.guid == source.guid and event.spellID == foundSpellID then
                                table.remove(partyDamageEvents, i)
                                AA.debug.pve("[PARTY DAMAGE] Removed interrupted event: " .. foundSpellName)
                                break
                            end
                        end
                    end
                end)
            end
        end
    end
end)
