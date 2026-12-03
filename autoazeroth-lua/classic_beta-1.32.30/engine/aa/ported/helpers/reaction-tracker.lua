-- PORTED TO AA -- aa/ported/helpers/reaction-tracker.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/helpers/reaction-tracker.lua.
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

local GetTime = GetTime
local tinsert = table.insert
local tremove = table.remove
local mathMin = math.min
local mathMax = math.max
local pairs = pairs
local ipairs = ipairs

local REACTION_TIME_EXPIRY = 300
local MIN_REACTION_TIME = 0.4
local INTERRUPT_TIMEOUT = 0.5

local defaultReactionTime = AA.delay(0.60, 0.80)
local safeReactionTime = AA.delay(0.50, 0.70)

-- Structure: { [enemyGUID] = { [victimGUID] = { targeted = { [spellID] = { times } }, untargeted = { [spellID] = { times } } } } }
local reactionTimes = {}

-- Structure: { [casterGUID] = { [spellID] = { startTime, spellName } } }
local activeCasts = {}
-- Structure: { [casterGUID] = { [spellID] = { startTime, endTime, spellName } } }
local recentCasts = {}

local interruptSpells = {
    [AA.id.spell.MIND_FREEZE] = true,
    [AA.id.spell.DISRUPT] = true,
    [AA.id.spell.SKULL_BASH] = true,
    [AA.id.spell.QUELL] = true,
    [AA.id.spell.COUNTER_SHOT] = true,
    [AA.id.spell.MUZZLE] = true,
    [AA.id.spell.COUNTERSPELL] = true,
    [AA.id.spell.SPEAR_HAND_STRIKE] = true,
    [AA.id.spell.REBUKE] = true,
    [AA.id.spell.KICK] = true,
    [AA.id.spell.WIND_SHEAR] = true,
    [AA.id.spell.SPELL_LOCK] = true,
    [AA.id.spell.SPELL_LOCK_GRIMOIRE] = true,
    [AA.id.spell.PUMMEL] = true,
}

local function getReactionTimeFromSamples(times)
    if not times or #times == 0 then
        return nil
    end

    if #times == 1 then
        return times[1].reaction
    end

    local min = math.huge
    local max = 0
    local sum = 0

    for _, time in ipairs(times) do
        if time.reaction < min then
            min = time.reaction
        end
        if time.reaction > max then
            max = time.reaction
        end
        sum = sum + time.reaction
    end

    if (max - min) > 0.5 then
        return sum / #times
    else
        return min
    end
end

local function cleanupOldTimes()
    local now = AA.time

    for _, enemyData in pairs(reactionTimes) do
        for __2, victimData in pairs(enemyData) do
            for __3, categoryData in pairs(victimData) do
                for spellId, times in pairs(categoryData) do
                    -- Rebuild array keeping only recent times (faster than multiple tremoves)
                    local newTimes = {}
                    for i = 1, #times do
                        if (now - times[i].timestamp) <= REACTION_TIME_EXPIRY then
                            newTimes[#newTimes + 1] = times[i]
                        end
                    end
                    
                    if #newTimes > 0 then
                        categoryData[spellId] = newTimes
                    else
                        categoryData[spellId] = nil
                    end
                end
            end
        end
    end

    for _, friendCasts in pairs(recentCasts) do
        for spellId, castData in pairs(friendCasts) do
            if (now - castData.endTime) > INTERRUPT_TIMEOUT then
                friendCasts[spellId] = nil
            end
        end
    end
end

local function addReactionTime(enemyGUID, victimGUID, reactionTime, isTargeted, spellId)
    if not reactionTimes[enemyGUID] then
        reactionTimes[enemyGUID] = {}
    end

    if not reactionTimes[enemyGUID][victimGUID] then
        reactionTimes[enemyGUID][victimGUID] = {
            targeted = {},
            untargeted = {}
        }
    end

    local category = isTargeted and "targeted" or "untargeted"

    if not reactionTimes[enemyGUID][victimGUID][category][spellId] then
        reactionTimes[enemyGUID][victimGUID][category][spellId] = {}
    end

    local times = reactionTimes[enemyGUID][victimGUID][category][spellId]

    tinsert(times, {
        reaction = reactionTime,
        timestamp = AA.time
    })

    local isPersonal = victimGUID == AA.player.guid
    local dataType = isPersonal and "personal" or "general"
    AA.debug.fake(string.format("Added %s %s reaction time %.2fs for enemy %s on spell %d (victim: %s)", dataType, category, reactionTime, enemyGUID, spellId, victimGUID))
end

local function getEnemyReactionTime(enemy, spellId)
    if not enemy or not enemy.guid then
        return defaultReactionTime.now
    end

    local data = reactionTimes[enemy.guid]
    if not data then
        return defaultReactionTime.now
    end

    local isTargeting = enemy.target and enemy.target.guid == AA.player.guid
    local category = isTargeting and "targeted" or "untargeted"
    local otherCategory = isTargeting and "untargeted" or "targeted"

    local reactionTime

    local function getFromVictim(victimData)
        if not victimData then
            return nil
        end

        if spellId then
            local sameSpellTimes = {}

            if victimData[category] and victimData[category][spellId] then
                for _, time in ipairs(victimData[category][spellId]) do
                    tinsert(sameSpellTimes, time)
                end
            end

            if victimData[otherCategory] and victimData[otherCategory][spellId] then
                for _, time in ipairs(victimData[otherCategory][spellId]) do
                    tinsert(sameSpellTimes, time)
                end
            end

            if #sameSpellTimes > 0 then
                return getReactionTimeFromSamples(sameSpellTimes)
            end
        end

        local allTimes = {}

        if victimData[category] then
            for _, times in pairs(victimData[category]) do
                for __2, time in ipairs(times) do
                    tinsert(allTimes, time)
                end
            end
        end

        if #allTimes == 0 and victimData[otherCategory] then
            for _, times in pairs(victimData[otherCategory]) do
                for __2, time in ipairs(times) do
                    tinsert(allTimes, time)
                end
            end
        end

        if #allTimes > 0 then
            return getReactionTimeFromSamples(allTimes)
        end

        return nil
    end

    if data[AA.player.guid] then
        reactionTime = getFromVictim(data[AA.player.guid])
    end

    if not reactionTime then
        for victimGUID, victimData in pairs(data) do
            if victimGUID ~= AA.player.guid then
                reactionTime = getFromVictim(victimData)
                if reactionTime then
                    break
                end
            end
        end
    end

    return reactionTime or defaultReactionTime.now
end

-- === SECRET SPELL IDS CANNOT BE TABLE KEYS ===============================
--
-- MEASURED on Classic Beta 1.60.1.69913, from nameplate casts:
--
--   :261 attempted to perform indexed assignment on a table that cannot be
--        indexed with secret keys                                    x8
--   :272 attempted to index a table that cannot be indexed with secret keys
--                                                                    x18
--   event=UNIT_SPELLCAST_START / _SUCCEEDED  unitID="nameplate1"
--   spellID=<secret number>  castGUID=<secret string>
--
-- UNIT_SPELLCAST_* hands these over as SECRET values under ForceTaint_Strong.
-- The usual rule is that the COMPARISON throws, not the read -- but a secret is
-- also refused as a TABLE KEY, on read and on assignment alike, which is what
-- these two are.
--
-- Laundered with the globals, following aa/ported/dep/inspect.lua:208: a ported
-- file receives the ENGINE table as `AA`, where AA.UnwrapNum is nil. The
-- globals are what exist here.
--
-- secretunwrap is a pass-through on a plain value, so the issecretvalue guard
-- is for clarity rather than necessity, and the pcall keeps a future change in
-- the taint API from taking the tracker down.
--
-- REGISTERED in docs/rotation-port-matrix.md so a re-port re-applies it.
local function launder(v)
    if issecretvalue and issecretvalue(v) then
        local ok, u = pcall(secretunwrap, v)
        if ok then return u end
    end
    return v
end

local function onUnitSpellcastStart(_, __2, unitID, castGUID, spellID)
    -- Before anything else: both are used as table keys below.
    spellID, castGUID = launder(spellID), launder(castGUID)
    local unit = AA.GetObjectWithGUID(UnitGUID(unitID))
    if not unit or not unit.player or not unit.friend then
        return
    end

    local spellName = AA.dep.GetSpellInfo(spellID)

    if spellName and spellID then
        if not activeCasts[unit.guid] then
            activeCasts[unit.guid] = {}
        end

        activeCasts[unit.guid][spellID] = {
            startTime = GetTime(),
            spellName = spellName,
            unitID = unitID,
            castGUID = castGUID
        }

    end
end

local function onUnitSpellcastStop(_, event, unitID, __2, spellID)
    spellID = launder(spellID)
    local unit = AA.GetObjectWithGUID(UnitGUID(unitID))
    if not unit or not unit.player or not unit.friend then
        return
    end

    if activeCasts[unit.guid] and activeCasts[unit.guid][spellID] then
        local castData = activeCasts[unit.guid][spellID]

        if not recentCasts[unit.guid] then
            recentCasts[unit.guid] = {}
        end

        recentCasts[unit.guid][spellID] = {
            startTime = castData.startTime,
            endTime = GetTime(),
            spellName = castData.spellName
        }

        activeCasts[unit.guid][spellID] = nil
    end
end

AA.onEvent(onUnitSpellcastStart, "UNIT_SPELLCAST_START")
AA.onEvent(onUnitSpellcastStop, "UNIT_SPELLCAST_STOP")
AA.onEvent(onUnitSpellcastStop, "UNIT_SPELLCAST_SUCCEEDED")
AA.onEvent(onUnitSpellcastStop, "UNIT_SPELLCAST_FAILED")
AA.onEvent(onUnitSpellcastStop, "UNIT_SPELLCAST_INTERRUPTED")

AA.addEventCallback(function(info, event, source, dest)
    if event == "SPELL_CAST_SUCCESS"
            and source
            and source.player
            and source.enemy
            and dest
            and dest.player
            and dest.friend
            and interruptSpells[select(12, unpack(info))]
    then
        local spellId = select(12, unpack(info))
        local spellName = select(13, unpack(info))

        AA.debug.fake(string.format("INTERRUPT_CAST: %s used interrupt %s (%d) on %s",
                source.name or "Unknown", spellName or "Unknown", spellId, dest.name or "Unknown"))

        local currentTime = GetTime()
        local timeoutTime = INTERRUPT_TIMEOUT
        local minTime = MIN_REACTION_TIME

        local bestMatch
        local bestReactionTime = math.huge

        if activeCasts[dest.guid] then
            for castSpellId, castData in pairs(activeCasts[dest.guid]) do
                local reactionTime = currentTime - castData.startTime
                if reactionTime >= minTime and reactionTime < bestReactionTime then
                    bestMatch = {
                        castSpellId = castSpellId,
                        reactionTime = reactionTime,
                        castData = castData,
                        fromActive = true
                    }
                    bestReactionTime = reactionTime
                end
            end
        end

        if recentCasts[dest.guid] then
            for castSpellId, castData in pairs(recentCasts[dest.guid]) do
                local timeSinceEnd = currentTime - castData.endTime
                if timeSinceEnd <= timeoutTime then
                    local reactionTime = currentTime - castData.startTime
                    if reactionTime >= minTime and reactionTime < bestReactionTime then
                        bestMatch = {
                            castSpellId = castSpellId,
                            reactionTime = reactionTime,
                            castData = castData,
                            fromActive = false
                        }
                        bestReactionTime = reactionTime - math.min(AA.buffer, 0.2)
                    end
                end
            end
        end

        if bestMatch then
            local isTargeted = source.target and source.target.guid == dest.guid
            addReactionTime(source.guid, dest.guid, bestMatch.reactionTime, isTargeted, bestMatch.castSpellId)

            if bestMatch.fromActive and activeCasts[dest.guid] then
                activeCasts[dest.guid][bestMatch.castSpellId] = nil
            elseif not bestMatch.fromActive and recentCasts[dest.guid] then
                recentCasts[dest.guid][bestMatch.castSpellId] = nil
            end
        else
        end
    end
end)

C_Timer.NewTicker(60, cleanupOldTimes)

AA.onEvent(function()
    if AA.ArenaType == "shuffle" then
        return
    end

    reactionTimes = {}
    activeCasts = {}
    recentCasts = {}
end, "PLAYER_ENTERING_WORLD")

AA.getFakeCastStopTime = function(spellId)
    local interrupters = AA.player.interruptable()
    if not interrupters or #interrupters == 0 then
        return defaultReactionTime.now
    end

    local sameSpellInterrupters = {}
    local minSameSpellReactionTime = math.huge
    local minAnySpellReactionTime = math.huge

    for _, enemy in ipairs(interrupters) do
        local data = reactionTimes[enemy.guid]
        if data then
            local hasSameSpellData = false

            if data[AA.player.guid] then
                local playerData = data[AA.player.guid]
                if (playerData.targeted and playerData.targeted[spellId] and #playerData.targeted[spellId] > 0) or
                        (playerData.untargeted and playerData.untargeted[spellId] and #playerData.untargeted[spellId] > 0) then
                    hasSameSpellData = true
                end
            end

            if not hasSameSpellData then
                for victimGUID, victimData in pairs(data) do
                    if victimGUID ~= AA.player.guid then
                        if (victimData.targeted and victimData.targeted[spellId] and #victimData.targeted[spellId] > 0) or
                                (victimData.untargeted and victimData.untargeted[spellId] and #victimData.untargeted[spellId] > 0) then
                            hasSameSpellData = true
                            break
                        end
                    end
                end
            end

            if hasSameSpellData then
                tinsert(sameSpellInterrupters, enemy)
                local reactionTime = getEnemyReactionTime(enemy, spellId)
                minSameSpellReactionTime = mathMin(minSameSpellReactionTime, reactionTime)
            else
                local reactionTime = getEnemyReactionTime(enemy, spellId)
                minAnySpellReactionTime = mathMin(minAnySpellReactionTime, reactionTime)
            end
        else
            minAnySpellReactionTime = mathMin(minAnySpellReactionTime, defaultReactionTime.now)
        end
    end

    local minReactionTime
    if #sameSpellInterrupters > 0 then
        minReactionTime = minSameSpellReactionTime
    else
        minReactionTime = minAnySpellReactionTime
    end

    if AA.fgroup.danger() then
        minReactionTime = minReactionTime - 0.1
    end

    if (AA.bestHealingTarget.attackers().cds > 0 or AA.bestHealingTarget.hpa < 60)
            and safeReactionTime.now < minReactionTime then
        minReactionTime = safeReactionTime.now
    end

    local stopTime = minReactionTime - AA.buffer
    return mathMax(stopTime, MIN_REACTION_TIME)
end
AA.FakeCastStopTime = AA.getFakeCastStopTime
AA.ActiveCasts = activeCasts

local function hasInterruptedBefore(enemy, unit, spellId)
    if not enemy or not enemy.guid then
        return false
    end

    local data = reactionTimes[enemy.guid]
    if not data then
        return false
    end

    local victimGUID = unit and unit.guid or AA.player.guid
    local victimData = data[victimGUID]
    if not victimData then
        return false
    end

    if spellId then
        if (victimData.targeted and victimData.targeted[spellId] and #victimData.targeted[spellId] > 0) or
                (victimData.untargeted and victimData.untargeted[spellId] and #victimData.untargeted[spellId] > 0) then
            return true
        end
    else
        if victimData.targeted then
            for _, times in pairs(victimData.targeted) do
                if #times > 0 then
                    return true
                end
            end
        end

        if victimData.untargeted then
            for _, times in pairs(victimData.untargeted) do
                if #times > 0 then
                    return true
                end
            end
        end
    end

    return false
end

local function interruptCount(enemy, unit, spellId)
    if not enemy or not enemy.guid then
        return 0
    end

    local data = reactionTimes[enemy.guid]
    if not data then
        return 0
    end

    local victimGUID = unit and unit.guid or AA.player.guid
    local victimData = data[victimGUID]
    if not victimData then
        return 0
    end

    local count = 0

    if spellId then
        if victimData.targeted and victimData.targeted[spellId] then
            count = count + #victimData.targeted[spellId]
        end

        if victimData.untargeted and victimData.untargeted[spellId] then
            count = count + #victimData.untargeted[spellId]
        end
    else
        if victimData.targeted then
            for _, times in pairs(victimData.targeted) do
                count = count + #times
            end
        end

        if victimData.untargeted then
            for _, times in pairs(victimData.untargeted) do
                count = count + #times
            end
        end
    end

    return count
end

AA.addObjectFunction("hasInterruptedBefore", hasInterruptedBefore)
AA.addObjectFunction("interruptCount", interruptCount)

AA.DebugReactionTimes = function()
    print("=== Reaction Times ===")
    for enemyGUID, enemyData in pairs(reactionTimes) do
        local unit = AA.GetObjectWithGUID(enemyGUID)
        local name = unit and unit.name or "Unknown"
        print(string.format("%s (%s):", name, enemyGUID))

        for victimGUID, victimData in pairs(enemyData) do
            local victimUnit = AA.GetObjectWithGUID(victimGUID)
            local victimName = victimUnit and victimUnit.name or "Unknown"
            local isPersonal = victimGUID == AA.player.guid
            local dataType = isPersonal and "Personal" or "General"

            print(string.format("  %s - %s (%s):", dataType, victimName, victimGUID))

            for category, categoryData in pairs(victimData) do
                local hasData = false
                for spellId, times in pairs(categoryData) do
                    if #times > 0 then
                        hasData = true
                        local rt = getReactionTimeFromSamples(times)
                        print(string.format("    %s - Spell %d: %.2fs (%d samples)",
                                category, spellId, rt, #times))
                    end
                end
                if not hasData then
                    print(string.format("    %s: No data", category))
                end
            end
        end
    end
end
