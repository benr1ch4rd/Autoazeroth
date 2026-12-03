-- PORTED TO AA -- aa/ported/pve/blizz-bars.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/pve/blizz-bars.lua.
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
-- Deliberate deviation, 2026-10-31: the event timer is laundered where it is read,
-- and the two timeline flags are read fail-safe (tools/test_blizz_bars_secret.lua).
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.
--
-- Re-prove with: python tools/port_module.py --bytecode <ref-before-your-change>

local unlocker, AA = ...

local activeBars = {}

local C_EncounterTimeline = C_EncounterTimeline

if not C_EncounterTimeline then
    AA.checkBlizzard = function() return nil end
    AA.checkBlizzardAll = function() return {} end
    return
end

local function getPartyDamageSpells()
    return AA.GetList("party_damage") or {}
end

local function getTankBusterSpells()
    return AA.GetList("tank_busters") or {}
end

local function getPveDebuffs()
    return AA.GetList("pve_debuffs") or {}
end

local function getSpellData(spellID)
    if not spellID or type(spellID) ~= "number" then
        return nil
    end

    local partyDamageList = getPartyDamageSpells()
    local spellInfo = partyDamageList[spellID]
    local spellType = "party"

    if not spellInfo then
        local tankBusterList = getTankBusterSpells()
        spellInfo = tankBusterList[spellID]
        spellType = "tank"
    end

    if not spellInfo then
        return nil
    end

    local debuffSpellID = spellInfo.associatedDebuff or spellID
    local pveDebuffInfo = getPveDebuffs()[debuffSpellID]
    local tickDamageInfo
    if pveDebuffInfo then
        tickDamageInfo = {
            damageTick = pveDebuffInfo.damageTick,
            damageTicks = pveDebuffInfo.damageTicks
        }
    else
        tickDamageInfo = {
            damageTick = spellInfo.damageTick,
            damageTicks = spellInfo.damageTicks
        }
    end

    return {
        name = AA.dep.GetSpellInfo(spellID),
        spellID = spellID,
        type = spellType,
        delay = spellInfo.delay or 0,
        instant = spellInfo.instant or false,
        duration = spellInfo.duration,
        hasDamage = spellInfo.hasDamage or false,
        damageInitial = spellInfo.damageInitial,
        damage = spellInfo.damage,
        damageTick = tickDamageInfo and tickDamageInfo.damageTick or nil,
        damageTicks = tickDamageInfo and tickDamageInfo.damageTicks or nil,
        move = spellInfo.move or false,
        associatedDebuff = spellInfo.associatedDebuff
    }
end

-- Local because aa/ported/* holds the ENGINE table and AA.UnwrapNum lives on the
-- host one. GetEventTimeRemaining is the timeline read lock/n.lua does not proxy.
-- nil means the timer cannot be read, and the event is skipped for this scan.
local function launderNum(v)
    if issecretvalue and issecretvalue(v) then v = secretunwrap(v) end
    return type(v) == "number" and v or nil
end

-- IsFeatureEnabled and HasVisibleEvents are not in that proxy either, and a secret
-- boolean throws when tested and cannot be unwrapped. nil means do not know: the
-- caller then lets the laundered event list decide. It must not read as "disabled",
-- which would clear live bars and tell the customer the timeline is off.
local function timelineFlag(read)
    local good, flag = pcall(read)
    if not good or (issecretvalue and issecretvalue(flag)) then
        return nil
    end
    if flag == true or flag == false then
        return flag
    end
    return nil
end

local gracePeriod = 3
local seenUnlisted = {}
local warnedDisabled = false

local function clearActiveBars()
    for barID in pairs(activeBars) do
        activeBars[barID] = nil
    end
end

local function isTrackableState(state)
    return state == Enum.EncounterTimelineEventState.Active
            or state == Enum.EncounterTimelineEventState.Paused
end

local function getVisibleEventIDs()
    -- Consider C_EncounterTimeline.GetSortedEventList() if we want Blizzard's visible/sorted set later.
    return C_EncounterTimeline.GetEventList()
end

local function processTimelineEvent(eventID, eventInfo, timeRemaining)
    local spellData = getSpellData(eventInfo.spellID)
    if not spellData then
        return
    end

    local stableID = "blizz-" .. eventID

    local baseDelay = spellData.delay or 0
    local castTimeDelay = 0
    if not spellData.instant then
        castTimeDelay = AA.castTime(spellData.spellID, true) or 0
    end

    local totalDelay = baseDelay + castTimeDelay
    local damageTime = AA.time + timeRemaining + totalDelay - AA.buffer

    local existing = activeBars[stableID]
    if existing then
        existing.damageTime = damageTime
        existing.endTime = damageTime + gracePeriod
        existing.graceTime = damageTime + gracePeriod
        if existing.prepareTime and existing.prepareTime < math.huge then
            existing.prepareTimeExpiry = damageTime
        end
        return
    end

    local prepareTime = math.huge
    if spellData.instant and spellData.hasDamage and spellData.damageInitial then
        prepareTime = damageTime - AA.gcd
    end

    activeBars[stableID] = {
        type = spellData.type,
        enemy = nil,
        npcId = nil,
        spellID = spellData.spellID,
        spellName = spellData.name,
        prepareTime = prepareTime,
        prepareTimeExpiry = (prepareTime < math.huge) and damageTime or math.huge,
        damageTime = damageTime,
        startTime = prepareTime < math.huge and prepareTime or AA.time,
        endTime = damageTime + gracePeriod,
        graceTime = damageTime + gracePeriod,
        instant = spellData.instant,
        move = spellData.move
    }

    AA.debug.pve("[Blizzard] Detected " .. spellData.type .. " bar: " .. (spellData.name or "?") ..
            " | Timer: " .. string.format("%.1f", timeRemaining + totalDelay) .. "s" ..
            (spellData.instant and " (instant)" or (castTimeDelay > 0 and string.format(" (%.1fs cast)", castTimeDelay) or "")) ..
            (prepareTime < math.huge and " | Prepare: " .. string.format("%.1f", prepareTime - AA.time) .. "s" or "") ..
            (eventInfo.isApproximate and " (approx)" or ""))
end

local scan = function()
    if AA.saved.pve_integration ~= "blizzard" then
        return
    end

    local featureEnabled = timelineFlag(C_EncounterTimeline.IsFeatureEnabled)
    if featureEnabled == false then
        clearActiveBars()
        if not warnedDisabled then
            warnedDisabled = true
            AA.print(AA.t("encounter_timeline_disabled"))
            AA.alert(AA.t("encounter_timeline_disabled_short"))
        end
        return
    end

    if featureEnabled then
        warnedDisabled = false
    end

    if timelineFlag(C_EncounterTimeline.HasVisibleEvents) == false then
        clearActiveBars()
        return
    end

    local eventIDs = getVisibleEventIDs()
    if not eventIDs then
        return
    end

    local foundIDs = {}

    for _, eventID in ipairs(eventIDs) do
        local state = C_EncounterTimeline.GetEventState(eventID)
        if isTrackableState(state) and not C_EncounterTimeline.IsEventBlocked(eventID) then
            local eventInfo = C_EncounterTimeline.GetEventInfo(eventID)
            if eventInfo and eventInfo.spellID and eventInfo.source == Enum.EncounterTimelineEventSource.Encounter then
                local timeRemaining = launderNum(C_EncounterTimeline.GetEventTimeRemaining(eventID))
                if timeRemaining ~= nil then
                    local spellData = getSpellData(eventInfo.spellID)
                    if spellData then
                        local stableID = "blizz-" .. eventID
                        foundIDs[stableID] = true
                        processTimelineEvent(eventID, eventInfo, timeRemaining)
                    elseif not seenUnlisted[eventInfo.spellID] then
                        seenUnlisted[eventInfo.spellID] = true
                        AA.printDev(string.format("[Blizzard] Unlisted spell: %s (ID: %d) | %.1fs | severity: %s | icons: %s",
                            tostring(eventInfo.spellName), eventInfo.spellID, timeRemaining,
                            tostring(eventInfo.severity), tostring(eventInfo.icons)))
                    end
                end
            end
        end
    end

    for stableID, barData in pairs(activeBars) do
        if not foundIDs[stableID] then
            if AA.time > barData.graceTime then
                activeBars[stableID] = nil
                AA.debug.pve("[Blizzard] Grace period ended, removing " .. (barData.spellName or stableID))
            end
        end
    end
end

AA.onTick(function()
    scan()
end, true)

AA.checkBlizzard = function(type)
    local closestBar
    local smallestDiff = math.huge
    for _, barData in pairs(activeBars) do
        if barData.type == type then
            local diff = barData.damageTime - AA.time
            if diff < smallestDiff then
                smallestDiff = diff
                closestBar = barData
            end
        end
    end
    return closestBar
end

AA.checkBlizzardAll = function(type)
    local bars = {}
    for _, barData in pairs(activeBars) do
        if not type or barData.type == type then
            table.insert(bars, barData)
        end
    end
    return bars
end
