-- PORTED TO AA -- aa/ported/pve/pve-tracer.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/pve/pve-tracer.lua.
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

-- Event storage
local trackedEvents = {}
local maxFutureTime = 10 -- Show events up to 10 seconds in the future
local maxPastTime = 5 -- Show events up to 5 seconds in the past

-- Event type colors
local eventColors = {
    dbm = { 255, 140, 15 }, -- Orange for DBM
    interrupt = { 255, 50, 50 }, -- Red for interrupts
    party = { 100, 200, 255 }, -- Blue for party damage
    tank = { 255, 200, 100 }, -- Yellow for tank busters
    debuff = { 200, 100, 255 }, -- Purple for debuffs
    purge = { 50, 255, 150 }, -- Green for purges
    dispel = { 150, 255, 50 }, -- Light green for dispels
}

-- Format time difference for display
local function formatTimeDiff(timeDiff)
    if timeDiff > 0 then
        -- Future event
        return string.format("[in %.1fs]", timeDiff)
    elseif timeDiff > -0.5 then
        -- Current/very recent event
        return "[NOW]"
    else
        -- Past event
        return string.format("[%.1fs ago]", -timeDiff)
    end
end

-- Get event type label
local function getEventTypeLabel(eventType)
    local labels = {
        dbm = ({ bigwigs = "BigWigs", dbm = "DBM", blizzard = "Blizzard" })[AA.saved.pve_integration] or "DBM",
        interrupt = "Interrupt",
        party = "Party DMG",
        tank = "Tank Buster",
        debuff = "Debuff",
        purge = "Purge",
        dispel = "Dispel",
    }
    return labels[eventType] or eventType
end

-- Collect interrupt events
local function collectInterruptEvents()
    local events = {}

    local interrupts = AA.PveInterrupts()
    if interrupts and type(interrupts) == "table" then
        for _, interrupt in ipairs(interrupts) do
            local castRemains = 0
            if interrupt.enemy.casting then
                castRemains = interrupt.enemy.castRemains
            elseif interrupt.enemy.channeling then
                castRemains = interrupt.enemy.channelRemains
            end

            local eventTime = AA.time + castRemains
            local timeDiff = castRemains

            if timeDiff > -maxPastTime and timeDiff < maxFutureTime then
                table.insert(events, {
                    type = "interrupt",
                    spellName = interrupt.spellName,
                    spellID = interrupt.spellID,
                    time = eventTime,
                    timeDiff = timeDiff,
                    enemy = interrupt.enemy,
                    priority = 1,
                    interruptType = interrupt.type,
                })
            end
        end
    end

    return events
end

-- Collect party damage events
local function collectPartyDamageEvents()
    local events = {}

    -- Get all party damage events
    local allPartyDamage = AA.PartyDamageAll and AA.PartyDamageAll() or {}

    -- If the new function doesn't exist, fall back to single event
    if #allPartyDamage == 0 then
        local partyDamage = AA.PartyDamage()
        if partyDamage then
            allPartyDamage = { partyDamage }
        end
    end

    for _, partyDamage in ipairs(allPartyDamage) do
        local timeDiff = partyDamage.damageTime - AA.time
        if timeDiff > -maxPastTime and timeDiff < maxFutureTime then
            local event = {
                type = "party",
                spellName = partyDamage.spellName,
                spellID = partyDamage.spellID,
                time = partyDamage.damageTime,
                timeDiff = timeDiff,
                prepareTime = partyDamage.prepareTime,
                damageTime = partyDamage.damageTime,
                startTime = partyDamage.startTime,
                endTime = partyDamage.endTime,
                enemy = partyDamage.enemy,
                priority = 8,
                isDebuff = partyDamage.debuff,
                isDBM = partyDamage.dbm,
                damageInfo = partyDamage.damageInfo,
            }

            -- Calculate survivability for events with damage
            if partyDamage.damageInfo then
                -- Use the shared function to calculate adjusted damage based on timing
                local adjustedDamageInfo = AA.CalculateAdjustedDamageInfo(
                        partyDamage.damageInfo,
                        AA.time,
                        10  -- Use a large time window since we're just adjusting for elapsed time
                )

                if adjustedDamageInfo then
                    local survivalResult = AA.player.willSurvive(adjustedDamageInfo)
                    event.survivalResult = survivalResult
                end
            end

            table.insert(events, event)
        end
    end

    return events
end

-- Collect tank buster events
local function collectTankBusterEvents()
    local events = {}

    -- Get all tank buster events
    local allTankBusters = AA.TankBusterAll()

    for _, tankBuster in ipairs(allTankBusters) do
        local timeDiff = tankBuster.damageTime - AA.time
        if timeDiff > -maxPastTime and timeDiff < maxFutureTime then
            local event = {
                type = "tank",
                spellName = tankBuster.spellName,
                spellID = tankBuster.spellID,
                time = tankBuster.damageTime,
                timeDiff = timeDiff,
                prepareTime = tankBuster.prepareTime,
                damageTime = tankBuster.damageTime,
                startTime = tankBuster.startTime,
                endTime = tankBuster.endTime,
                enemy = tankBuster.enemy,
                target = tankBuster.target,
                priority = 9,
                isDBM = tankBuster.dbm,
                damageInfo = tankBuster.damageInfo,
            }

            -- Calculate survivability for events with damage
            -- For tank busters, check the target's survivability
            if tankBuster.damageInfo and tankBuster.target then
                -- Use the shared function to calculate adjusted damage based on timing
                local adjustedDamageInfo = AA.CalculateAdjustedDamageInfo(
                        tankBuster.damageInfo,
                        AA.time,
                        10  -- Use a large time window since we're just adjusting for elapsed time
                )

                if adjustedDamageInfo then
                    local survivalResult = tankBuster.target.willSurvive(adjustedDamageInfo)
                    event.survivalResult = survivalResult
                end
            end

            table.insert(events, event)
        end
    end

    return events
end

local function collectDebuffEvents()
    local events = {}

    -- Get all PvE debuffs
    local allDebuffs = AA.PveDebuffsAll()

    for _, debuff in ipairs(allDebuffs) do
        -- Collect all PvE debuffs including AoE ones
        local event = {
            type = "debuff",
            spellName = debuff.spellName,
            spellID = debuff.spellID,
            time = AA.time,
            timeDiff = 0,
            target = debuff.target,
            remains = debuff.remains,
            startTime = debuff.startTime,
            endTime = debuff.endTime,
            damageInfo = debuff.damageInfo,
            aoe = debuff.aoe,
            isDebuff = true,
            priority = 7
        }

        -- Calculate survivability for debuffs with damage
        if debuff.damageInfo and debuff.target and debuff.remains and debuff.remains > 0 then
            -- Use the shared function to calculate adjusted damage based on timing
            local adjustedDamageInfo = AA.CalculateAdjustedDamageInfo(
                    debuff.damageInfo,
                    AA.time,
                    10  -- Use a large time window since we're just adjusting for elapsed time
            )

            if adjustedDamageInfo then
                local survivalResult = debuff.target.willSurvive(adjustedDamageInfo)
                event.survivalResult = survivalResult
            end
        end

        table.insert(events, event)
    end

    return events
end

-- Collect purge events (enemy buffs that can be purged)
local function collectPurgeEvents()
    local events = {}

    -- Get all purgeable buffs
    local allPurges = AA.PurgeMagicAll()

    for _, purge in ipairs(allPurges) do
        table.insert(events, {
            type = "purge",
            spellName = purge.spellName,
            spellID = purge.spellID,
            time = AA.time,
            timeDiff = 0,
            target = purge.target,
            priority = purge.priority or purge.rank or 5,
            remains = purge.remains,
            purgeType = purge.type or purge.category or "magic"  -- Add type info
        })
    end

    return events
end

-- Collect dispel events (friendly debuffs that can be dispelled)
local function collectDispelEvents()
    local events = {}

    -- Get all dispellable debuffs
    local allDispels = AA.DispelMagicAll()

    for _, dispel in ipairs(allDispels) do
        table.insert(events, {
            type = "dispel",
            spellName = dispel.spellName,
            spellID = dispel.spellID,
            time = AA.time,
            timeDiff = 0,
            target = dispel.target,
            priority = dispel.priority or dispel.rank or 5,
            remains = dispel.remains,
            dispelType = dispel.type or dispel.category or "magic"  -- Add type info
        })
    end

    return events
end

-- Collect all events
local function collectAllEvents()
    local allEvents = {}

    -- Collect from all sources (DBM events come through party/tank functions)
    local interruptEvents = collectInterruptEvents()
    local partyEvents = collectPartyDamageEvents()
    local tankEvents = collectTankBusterEvents()
    local debuffEvents = collectDebuffEvents()
    local purgeEvents = collectPurgeEvents()
    local dispelEvents = collectDispelEvents()

    -- Combine all events
    for _, event in ipairs(interruptEvents) do
        table.insert(allEvents, event)
    end
    for _, event in ipairs(partyEvents) do
        table.insert(allEvents, event)
    end
    for _, event in ipairs(tankEvents) do
        table.insert(allEvents, event)
    end
    for _, event in ipairs(debuffEvents) do
        table.insert(allEvents, event)
    end
    for _, event in ipairs(purgeEvents) do
        table.insert(allEvents, event)
    end
    for _, event in ipairs(dispelEvents) do
        table.insert(allEvents, event)
    end

    table.sort(allEvents, function(a, b)
        local aPrio = a.priority or 5
        local bPrio = b.priority or 5
        if aPrio ~= bPrio then
            return aPrio > bPrio
        end
        return (a.timeDiff or 0) < (b.timeDiff or 0)
    end)

    return allEvents
end

-- Format event for display - returns structured data
local function formatEventData(event)
    local timeStr = formatTimeDiff(event.timeDiff)
    local typeLabel = getEventTypeLabel(event.type)
    local spellInfo = string.format("%s (%d)", event.spellName or "Unknown", event.spellID or 0)

    -- Add prepare/damage timing for party and tank events
    local timingInfo = ""
    if (event.type == "party" or event.type == "tank") and event.prepareTime and event.damageTime then
        local prepareIn = event.prepareTime - AA.time
        local damageIn = event.damageTime - AA.time

        if prepareIn < math.huge and prepareIn > 0 and damageIn < math.huge then
            timingInfo = string.format(" [P:%.1fs D:%.1fs]", prepareIn, damageIn)
        elseif prepareIn < math.huge and prepareIn > 0 then
            timingInfo = string.format(" [P:%.1fs]", prepareIn)
        elseif damageIn > 0 and damageIn < math.huge then
            timingInfo = string.format(" [D:%.1fs]", damageIn)
        end
    end

    local mainStr = string.format("%s %s: %s%s", timeStr, typeLabel, spellInfo, timingInfo)

    -- Add source indicator for events that come from DBM or debuffs
    local sourceTag = ""
    if event.isDBM then
        sourceTag = ({ bigwigs = " [BigWigs]", dbm = " [DBM]", blizzard = " [Blizzard]" })[AA.saved.pve_integration] or " [DBM]"
    elseif event.isDebuff then
        sourceTag = " [Debuff]"
    end

    -- Add target info for relevant events
    if event.type == "tank" and event.target and event.target.name then
        mainStr = mainStr .. " -> " .. event.target.name .. sourceTag
    elseif event.type == "debuff" and event.target and event.target.name then
        local aoeTag = event.aoe and " (AOE)" or ""
        mainStr = mainStr .. aoeTag .. " on " .. event.target.name .. sourceTag
    elseif event.type == "purge" and event.target and event.target.name then
        local typeInfo = event.purgeType and (" (" .. event.purgeType .. ")") or ""
        mainStr = mainStr .. typeInfo .. " on " .. event.target.name .. sourceTag
    elseif event.type == "dispel" and event.target and event.target.name then
        local typeInfo = event.dispelType and (" (" .. event.dispelType .. ")") or ""
        mainStr = mainStr .. typeInfo .. " on " .. event.target.name .. sourceTag
    elseif event.type == "interrupt" and event.interruptType then
        mainStr = mainStr .. " (" .. event.interruptType .. ")" .. sourceTag
    elseif event.type == "party" then
        mainStr = mainStr .. sourceTag
    else
        mainStr = mainStr .. sourceTag
    end

    -- Format damage info if available (show for all events, past and future)
    local damageStr = nil
    if event.damageInfo then
        local info = event.damageInfo
        local damage = ""

        -- Format damage amounts with > prefix
        if info.damage and info.damage > 0 then
            damage = string.format("  > DMG: %dk", math.floor(info.damage / 1000))
        end

        -- Add tick damage if present
        if info.damageTick and info.damageTick > 0 then
            local totalTicks = info.damageTicks or 0
            local ticksRemainingStr = ""

            if totalTicks > 0 and info.duration and info.duration > 0 then
                local tickInterval = info.duration / totalTicks

                if tickInterval > 0 and info.damageTime then
                    local elapsed = math.max(0, AA.time - info.damageTime)
                    local ticksPassed = math.floor(elapsed / tickInterval)
                    local ticksRemaining = math.max(0, totalTicks - ticksPassed)

                    if ticksRemaining > 0 and ticksRemaining < totalTicks then
                        ticksRemainingStr = string.format(" (%d left)", ticksRemaining)
                    end
                end
            end

            if damage == "" then
                damage = string.format("  > DMG: %dk x%d ticks%s",
                        math.floor(info.damageTick / 1000),
                        totalTicks,
                        ticksRemainingStr)
            else
                damage = damage .. string.format(" + %dk x%d ticks%s",
                        math.floor(info.damageTick / 1000),
                        totalTicks,
                        ticksRemainingStr)
            end
        end

        if damage ~= "" then
            local typeStr = info.damageType or "unknown"
            if info.isBleed then
                typeStr = typeStr .. "/bleed"
            end

            if event.timeDiff < 0 then
                damageStr = damage .. string.format(" [%s%s] dealt",
                        typeStr,
                        info.isTrash and "/trash" or "/boss")
            else
                damageStr = damage .. string.format(" [%s%s]",
                        typeStr,
                        info.isTrash and "/trash" or "/boss")
            end
        end
    end

    -- Format survivability info if available
    local surviveStr = nil
    if event.survivalResult then
        local result = event.survivalResult

        -- Get the target for display (tank buster target or player)
        local targetUnit = event.target or AA.player
        local currentHPA = math.floor(targetUnit.hpa or 100)
        local hpRemaining = math.floor(result.hpRemaining or 0)

        if hpRemaining > 0 then
            -- Will survive - show remaining health
            surviveStr = string.format("  > Survives: %d%% now -> %d%% after",
                    currentHPA,
                    hpRemaining)
        else
            -- Won't survive - hpRemaining is negative showing overkill
            local overkillPercent = math.abs(hpRemaining)
            if result.totalTickDamage and result.totalTickDamage > 0 then
                -- Has DoT damage
                surviveStr = string.format("  > DIES: %d%% now -> -%d%% overkill (includes DoT)",
                        currentHPA,
                        overkillPercent)
            else
                -- No DoT damage
                surviveStr = string.format("  > DIES: %d%% now -> -%d%% overkill",
                        currentHPA,
                        overkillPercent)
            end
        end
    end

    return {
        main = mainStr,
        damage = damageStr,
        survival = surviveStr,
        color = eventColors[event.type] or { 255, 255, 255 },
        isUrgent = math.abs(event.timeDiff) < 1
    }
end

-- Create the status frames
local statusFrame
local statusElements = {}
local survivalFrame
local survivalElements = {}

local function createStatusFrame()
    if statusFrame then
        return statusFrame
    end

    statusFrame = AA.workspace:StatusFrame({
        use = "pve_tracer",
        maxWidth = 350,
        padding = 6,
        fontSize = 7,
        colors = {
            background = { 10, 10, 10, 0.8 },
            primary = { 255, 255, 255, 1 },
        },
        column = true
    })

    -- Create title
    statusFrame:String({
        var = "pve_events_title",
    })

    -- Create event display elements (up to 10 events with 3 lines each = 30 total elements)
    statusElements = {}
    for i = 1, 10 do
        statusElements[i] = {
            main = statusFrame:String({
                var = "event_" .. i .. "_main",
                align = "left"
            }),
            damage = statusFrame:String({
                var = "event_" .. i .. "_damage",
                align = "left"
            }),
            survival = statusFrame:String({
                var = "event_" .. i .. "_survival",
                align = "left"
            })
        }
    end

    return statusFrame
end

local function createSurvivalFrame()
    if survivalFrame then
        return survivalFrame
    end

    survivalFrame = AA.workspace:StatusFrame({
        use = "pve_survival_tracer",
        maxWidth = 350,
        padding = 6,
        fontSize = 7,
        colors = {
            background = { 10, 10, 10, 0.8 },
            primary = { 255, 255, 255, 1 },
        },
        column = true
    })

    -- Create title
    survivalFrame:String({
        var = "pve_survival_title",
    })

    -- Create subtitle for most vulnerable
    survivalFrame:String({
        var = "pve_survival_subtitle",
    })

    -- Create survival display strings (up to 10 friends)
    for i = 1, 10 do
        survivalElements[i] = survivalFrame:String({
            var = "survival_" .. i,
            align = "left"
        })
    end

    return survivalFrame
end

-- Update the tracer display
local function updateTracer()
    -- Check if tracer is enabled in settings
    if not AA.saved.pve_event_tracer or AA.pvp then
        if statusFrame and statusFrame:IsShown() then
            statusFrame:Hide()
        end
        return
    end

    if not statusFrame then
        createStatusFrame()
    end

    if not statusFrame then
        return
    end

    -- Show the frame if setting is enabled but frame is hidden
    if not statusFrame:IsShown() then
        statusFrame:Show()
    end

    -- Collect and update events
    local events = collectAllEvents()
    trackedEvents = events

    -- Update display
    local saved = statusFrame.saved
    saved.pve_events_title = "PvE Events"

    -- Update event elements
    for i = 1, 10 do
        local event = events[i]
        if event then
            local eventData = formatEventData(event)

            -- Add color based on event type
            local hexColor = string.format("|cFF%02X%02X%02X", eventData.color[1], eventData.color[2], eventData.color[3])

            -- Add urgency indicator for very close events
            local mainText = eventData.main
            if eventData.isUrgent then
                mainText = "> " .. mainText
            end

            -- Set main event text with color
            saved["event_" .. i .. "_main"] = hexColor .. mainText .. "|r"

            -- Set damage text (slightly dimmed color)
            if eventData.damage then
                local dimmedHex = string.format("|cFF%02X%02X%02X",
                        math.floor(eventData.color[1] * 0.7),
                        math.floor(eventData.color[2] * 0.7),
                        math.floor(eventData.color[3] * 0.7))
                saved["event_" .. i .. "_damage"] = dimmedHex .. eventData.damage .. "|r"
            else
                saved["event_" .. i .. "_damage"] = ""
            end

            -- Set survival text (color based on survivability)
            if eventData.survival then
                local survivalColor
                if string.find(eventData.survival, "DIES") or string.find(eventData.survival, "overkill") then
                    survivalColor = "|cFFFF0000"  -- Red for death/overkill
                elseif string.find(eventData.survival, "-> (%d+)%%") then
                    -- Extract the health percentage after damage
                    local afterHP = tonumber(string.match(eventData.survival, "-> (%d+)%%"))
                    if afterHP and afterHP < 30 then
                        survivalColor = "|cFFFF8800"  -- Orange for critical
                    elseif afterHP and afterHP < 50 then
                        survivalColor = "|cFFFFFF00"  -- Yellow for low
                    else
                        survivalColor = "|cFF00FF00"  -- Green for safe
                    end
                else
                    survivalColor = "|cFF00FF00"  -- Default to green
                end
                saved["event_" .. i .. "_survival"] = survivalColor .. eventData.survival .. "|r"
            else
                saved["event_" .. i .. "_survival"] = ""
            end
        else
            saved["event_" .. i .. "_main"] = ""
            saved["event_" .. i .. "_damage"] = ""
            saved["event_" .. i .. "_survival"] = ""
        end
    end
end

-- Update the survival status display
local function updateSurvivalTracer()
    -- Check if survival tracer is enabled in settings
    if not AA.saved.pve_survival_tracer then
        if survivalFrame and survivalFrame:IsShown() then
            survivalFrame:Hide()
        end
        return
    end

    if not survivalFrame then
        createSurvivalFrame()
    end

    if not survivalFrame then
        return
    end

    -- Show the frame if setting is enabled but frame is hidden
    if not survivalFrame:IsShown() then
        survivalFrame:Show()
    end

    -- Update display
    local saved = survivalFrame.saved

    -- Find the most vulnerable target in next 2 seconds
    local mostVulnerable = AA.FindMostVulnerableFromEvents({
        timeWindow = 2,
        skipPlayer = false,
        includePredicted = true
    })

    -- Update title
    saved.pve_survival_title = "Party Survivability (5s)"

    -- Add most vulnerable on separate line if exists with survivability info
    if mostVulnerable and mostVulnerable.target then
        local currentHPA = math.floor(mostVulnerable.target.hpa or 100)
        local afterHPA = math.floor(mostVulnerable.hpRemaining or 0)
        local survivalInfo = ""

        -- Get class color for the target name
        local targetName = mostVulnerable.target.name or "Unknown"
        if mostVulnerable.target.class2 and AA.colors[mostVulnerable.target.class2:lower()] then
            targetName = AA.colors[mostVulnerable.target.class2:lower()] .. targetName .. "|r"
        end

        if afterHPA > 0 then
            survivalInfo = string.format(" (%d%% -> %d%%)", currentHPA, afterHPA)
        else
            -- hpRemaining is negative, showing overkill directly
            local overkillPercent = math.abs(afterHPA)
            survivalInfo = string.format(" (%d%% -> DIES -%d%%)", currentHPA, overkillPercent)
        end

        saved.pve_survival_subtitle = string.format("Most Vulnerable (2s): %s%s",
                targetName,
                survivalInfo)
    else
        saved.pve_survival_subtitle = ""
    end

    -- Collect survival status for each friend
    local survivalData = {}

    AA.fgroup.loop(function(friend)
        if friend.dead then
            return
        end

        local result = friend.willSurviveEvents({
            timeWindow = 5,
            skipActiveBuffs = false,
            includePredicted = true
        })

        -- Only include if there are events
        if result and result.eventCount and result.eventCount > 0 then
            local isMostVulnerable = mostVulnerable and mostVulnerable.target and
                    mostVulnerable.target.guid == friend.guid

            table.insert(survivalData, {
                name = friend.name or "Unknown",
                classColor = friend.class2 and AA.colors[friend.class2:lower()] or nil,
                survives = result.survives,
                healthPercent = result.hpRemaining or 100,
                eventCount = result.eventCount,
                eventSummary = result.eventSummary,
                currentHPA = friend.hpa,
                isMostVulnerable = isMostVulnerable
            })
        end
    end)

    -- Update survival strings
    for i = 1, 10 do
        local data = survivalData[i]
        if data then
            local statusStr
            local statusColor

            -- Format name with class color
            local nameWithColor = data.name
            if data.classColor then
                nameWithColor = data.classColor .. data.name .. "|r"
            end

            -- Add indicator for most vulnerable
            local prefix = data.isMostVulnerable and ">> " or "   "

            -- Add event summary if available
            local eventInfo = ""
            if data.eventSummary then
                eventInfo = " [" .. data.eventSummary .. "]"
            end

            if data.healthPercent <= 0 then
                -- Will die - show overkill
                statusStr = string.format("%s%s: DIES! (%d%% -> -%d%% overkill)%s",
                        prefix,
                        nameWithColor,
                        math.floor(data.currentHPA),
                        math.abs(math.floor(data.healthPercent)),
                        eventInfo)
                statusColor = "|cFFFF0000" -- Red
            elseif data.healthPercent < 30 then
                -- Critical
                statusStr = string.format("%s%s: %d%% -> %d%% CRITICAL%s",
                        prefix,
                        nameWithColor,
                        math.floor(data.currentHPA),
                        math.floor(data.healthPercent),
                        eventInfo)
                statusColor = "|cFFFF8800" -- Orange
            elseif data.healthPercent < 50 then
                -- Low
                statusStr = string.format("%s%s: %d%% -> %d%% LOW%s",
                        prefix,
                        nameWithColor,
                        math.floor(data.currentHPA),
                        math.floor(data.healthPercent),
                        eventInfo)
                statusColor = "|cFFFFFF00" -- Yellow
            else
                -- Safe
                statusStr = string.format("%s%s: %d%% -> %d%%%s",
                        prefix,
                        nameWithColor,
                        math.floor(data.currentHPA),
                        math.floor(data.healthPercent),
                        eventInfo)
                statusColor = "|cFF00FF00" -- Green
            end

            -- Apply status color only to the health info, not the name
            local colonIndex = string.find(statusStr, ":")
            if colonIndex then
                local beforeColon = string.sub(statusStr, 1, colonIndex - 1)
                local afterColon = string.sub(statusStr, colonIndex)
                saved["survival_" .. i] = beforeColon .. statusColor .. afterColon .. "|r"
            else
                saved["survival_" .. i] = statusColor .. statusStr .. "|r"
            end
        else
            saved["survival_" .. i] = ""
        end
    end
end

-- Register onTick handler
AA.onTick(function()
    if not AA.pve then
        return
    end

    updateTracer()
    updateSurvivalTracer()
end, true)

---- ============================================================================
---- TEST FRAME: BigWigs/DBM Events Only - EASILY DELETEABLE
---- Delete this entire section when no longer needed
---- ============================================================================
--
--local testFrame
--local testElements = {}
--
--local function createTestFrame()
--    if testFrame then
--        return testFrame
--    end
--
--    testFrame = AA.workspace:StatusFrame({
--        use = "bigwigs_test",
--        maxWidth = 400,
--        padding = 6,
--        fontSize = 9,
--        colors = {
--            background = { 10, 10, 10, 0.9 },
--            primary = { 255, 255, 255, 1 },
--        },
--        column = true
--    })
--
--    testFrame:String({
--        var = "test_title",
--    })
--
--    for i = 1, 10 do
--        testElements[i] = testFrame:String({
--            var = "test_event_" .. i,
--            align = "left"
--        })
--    end
--
--    return testFrame
--end
--
--local function updateTestFrame()
--    if not testFrame then
--        createTestFrame()
--    end
--
--    if not testFrame then
--        return
--    end
--
--    if not testFrame:IsShown() then
--        testFrame:Show()
--    end
--
--    local integrationName = AA.saved.pve_integration == "bigwigs" and "BigWigs" or "DBM"
--    local rawBars = {}
--
--    if AA.saved.pve_integration == "bigwigs" then
--        local partyBars = AA.checkBigWigsAll("party") or {}
--        local tankBars = AA.checkBigWigsAll("tank") or {}
--        for _, bar in ipairs(partyBars) do
--            table.insert(rawBars, bar)
--        end
--        for _, bar in ipairs(tankBars) do
--            table.insert(rawBars, bar)
--        end
--    else
--        local partyBars = AA.checkDBMAll("party") or {}
--        local tankBars = AA.checkDBMAll("tank") or {}
--        for _, bar in ipairs(partyBars) do
--            table.insert(rawBars, bar)
--        end
--        for _, bar in ipairs(tankBars) do
--            table.insert(rawBars, bar)
--        end
--    end
--
--    local saved = testFrame.saved
--    saved.test_title = string.format("%s Raw Bars (%d)", integrationName, #rawBars)
--
--    for i = 1, 10 do
--        local bar = rawBars[i]
--        if bar then
--            local timeToDamage = bar.damageTime - AA.time
--            local color = bar.type == "party" and "|cFF64C8FF" or "|cFFFFC864"
--
--            local enemyName = bar.enemy and bar.enemy.name or (bar.npcId and ("NPC:" .. bar.npcId) or "Unknown")
--            local typeLabel = bar.type == "party" and "Party" or "Tank"
--            local instantTag = bar.instant and " (instant)" or ""
--
--            local timeText
--            if timeToDamage < 0 then
--                timeText = string.format("%.1fs AGO", math.abs(timeToDamage))
--            else
--                timeText = string.format("in %.1fs", timeToDamage)
--            end
--
--            local text = string.format("%s [%s] %s: %s%s %s",
--                    color,
--                    typeLabel,
--                    enemyName,
--                    bar.spellName or "Unknown",
--                    instantTag,
--                    timeText)
--
--            saved["test_event_" .. i] = text .. "|r"
--        else
--            saved["test_event_" .. i] = ""
--        end
--    end
--end
--
--AA.onTick(function()
--    if not AA.pve then
--        return
--    end
--    updateTestFrame()
--end, true)
--
---- ============================================================================
---- END TEST FRAME
---- ============================================================================
