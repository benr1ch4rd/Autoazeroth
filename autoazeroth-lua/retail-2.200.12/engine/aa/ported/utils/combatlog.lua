-- PORTED TO AA -- aa/ported/utils/combatlog.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/utils/combatlog.lua.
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
-- Deliberate deviation, 2026-10-31: combat.combat_confidence, off by default.
-- While it is on the handler stamps units seen in a hit, for unit.combatConfident
-- (tools/test_combat_confidence.lua). While it is off nothing is recorded. A
-- missed crowd-control spell does not stamp its target.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.
--
-- Re-prove with: python tools/port_module.py --bytecode <ref-before-your-change>

local unlocker, AA = ...

local select = select
local type = type
local pairs = pairs
local max = math.max

local SetNPCObject = AA.SetNPCObject or SetNPCObject
local ClearNPCObject = AA.ClearNPCObject or ClearNPCObject
local Object = AA.Object or Object
local UnitSpellHaste = UnitSpellHaste
local unpack = unpack
local secretunwrap = secretunwrap

local CombatLogGetCurrentEventInfo = AA.CombatLogGetCurrentEventInfo or CombatLogGetCurrentEventInfo

AA.CooldownTracker = {}
AA.GCDTracker = {}
AA.SpellUseTracker = {}
AA.CastStartedTracker = {}
AA.spellCastSuccessCallbacks = {}
AA.spellCastStartedCallbacks = {}

AA.encounterID = 0

local reusableEventInfo = {}

local function dispatchCombatLogCallback(callback, subevent, sourceUnit, destUnit)
    callback(reusableEventInfo, subevent, sourceUnit, destUnit)
end

local spellCDModifiers = {
    [325130] = function(unitKey, unit, tracker)
        local cdTracker = tracker or AA.CooldownTracker[unitKey]
        if not cdTracker then
            return
        end
        for spellId, cdTime in pairs(cdTracker) do
            cdTracker[spellId] = cdTime - 4.5
        end
    end,
    [203283] = function(unitKey, unit, tracker)
        local cdTracker = tracker or AA.CooldownTracker[unitKey]
        if not cdTracker then
            return
        end
        if cdTracker[190319] then
            cdTracker[190319] = cdTracker[190319] - 2
        end
    end,
    [235219] = function(unitKey, unit, tracker)
        local cdTracker = tracker or AA.CooldownTracker[unitKey]
        if not cdTracker then
            return
        end
        cdTracker[11426] = nil
        cdTracker[122] = nil
        cdTracker[120] = nil
        cdTracker[414659] = nil
        cdTracker[414658] = nil
        cdTracker[45438] = nil
    end,
    -- Warlock Spell Lock tracking
    [119910] = function(unitKey, unit, tracker)
        local cdTracker = tracker or AA.CooldownTracker[unitKey]
        if not cdTracker then
            return
        end
        cdTracker[119910] = AA.time + 24
        cdTracker[132409] = AA.time + 24
    end,
    [108503] = function(unitKey, unit, tracker)
        local cdTracker = tracker or AA.CooldownTracker[unitKey]
        if not cdTracker then
            return
        end
        if cdTracker[119910] and cdTracker[119910] > AA.time then
            cdTracker[132409] = cdTracker[119910]
        end
    end,
}

local realBaseCDOverrides = {
    -- Anti-Magic Shell PvP
    [410358] = function(unit)
        return 30
    end,
    [8122] = function(unit)
        if unit.hasTalent(196704) or unit.enemy then
            return 30
        else
            return 45
        end
    end,
    [642] = function(unit)
        if unit.hasTalent(114154) or unit.enemy then
            return 210
        else
            return 300
        end
    end,
    [119910] = 24, -- Pet Spell Lock
    [132409] = 24, -- Grimoire Spell Lock (same CD as pet version)
    [853] = AA.retail and 30 or 60, -- Hammer of Justice (default is 45s)
    [351338] = function(unit)
        -- Quell (Evoker interrupt)
        if unit.specID == AA.id.spec.DEVASTATION then
            return 20
        else
            return 40
        end
    end,
}

AA.RealBaseCD = realBaseCDOverrides

local chargeSpells = {
    [115008] = 2,
    [109132] = 2
}

local function pushUseTrackerEntry(useTracker, spellId, castTime, targetUnit)
    local insertIndex = #useTracker + 1
    local entry = useTracker[insertIndex]

    if entry then
        entry.id = spellId
        entry.time = castTime
        entry.target = targetUnit
    else
        entry = { id = spellId, time = castTime, target = targetUnit }
        useTracker[insertIndex] = entry
    end

    while insertIndex > 1 do
        local prevIndex = insertIndex - 1
        local previous = useTracker[prevIndex]

        if previous and previous.time and previous.time < castTime then
            useTracker[insertIndex] = previous
            useTracker[prevIndex] = entry
            insertIndex = prevIndex
        else
            break
        end
    end
end

local function CalculateRealBaseCooldown(spellId, unit)
    local baseCooldown, extraValue = GetSpellBaseCooldown(spellId)

    local chargeValue = select(4, AA.dep.GetSpellCharges(spellId))

    if chargeValue then
        chargeValue = chargeValue * 1000
        baseCooldown = max(baseCooldown, chargeValue)
    end

    local override = AA.RealBaseCD[spellId]

    if type(override) == "function" then
        baseCooldown = override
    elseif type(override) == "number" then
        baseCooldown = override * 1000
    end

    if type(baseCooldown) == "function" then
        return baseCooldown(unit) * 1000, extraValue
    else
        return baseCooldown, extraValue
    end
end

-- === EVENT ARGUMENTS ARE SECRET ON MORE THAN RETAIL =====================
--
-- This dispatch used to launder only `if AA.retail`. WoW Forever (classic_beta,
-- 1.60.1.69977) runs on the same Midnight client and hands SECRET event
-- arguments to non-retail flavours too, so classic took the raw branch and the
-- secret reached the handler untouched. Measured 2026-09-23: 42 throws in one
-- combat session from aa/ported/pvp/interrupt.lua:360 comparing a secret
-- `spellID` delivered by UNIT_SPELLCAST_INTERRUPTED, with AA.retail reading
-- false on that client (E.retail=false, E.classic_beta=true off the bridge).
--
-- Keyed on the FUNCTION EXISTING rather than on a flavour: a client without
-- secrets pays nothing, and a flavour that gains them later is covered without
-- another edit here.
--
-- *** NEVER rawget(_G, "secretunwrap") FROM THIS FILE. ***
--
-- This module runs in LNENV, not in the real global table, and secretunwrap
-- reaches it only through LNENV's __index chain -- which rawget is defined to
-- skip. Measured live 2026-09-23 through the agent bridge, in
-- getfenv(AA.Engine.addEventCallback), on BOTH clients:
--
--     real _G                          table: 0000023BE568F0E0
--     engine-env _G                    table: 0000023986B30FD0   DIFFERENT
--     rawget(env, "secretunwrap")      nil
--     rawget(env._G, "secretunwrap")   nil
--     env.secretunwrap   (indexed)     function, == the bare read
--
-- So a rawget probe answers "absent" for a function that is sitting right
-- there. The first version of this helper did exactly that and cached the
-- answer in a resolved-and-absent `false` marker: laundering never ran once on
-- classic (the 40 throws stayed), and it also silently STOPPED retail
-- laundering, which the old `if AA.retail then callback(secretunwrap(...))`
-- branch had been doing correctly through the line-35 upvalue all along.
--
-- The line-35 upvalue is the read that works, so it seeds the cache.
--
-- The lazy fallback is an INDEXED read of _G, which does follow __index. Be
-- honest about what it is: BELT AND BRACES, not a fix for a demonstrated race.
-- The load order was traced 2026-09-23 and line 35 does not lose --
-- adapters/nilname/payload.lua:178 promotes _G.secretunwrap in the adapter's
-- own boot chunk, bootstrap.lua:236 then PROVES the promotion via AA.HpPct,
-- and this file is not required until bootstrap.lua:355. The Phase 2 hazard at
-- bootstrap.lua:233 is about Taint.Install / lock_n.lua installing their own
-- laundering later, which is a different mechanism from the upvalue read here.
-- So on a live client this branch should never fire, and the indexed-_G path
-- itself has NOT been measured against the engine environment -- only
-- rawget(env._G, ...) was, which is the thing that returns nil. It fails safe
-- (falls through to the raw passthrough this file had before) either way.
--
-- Absence is deliberately NOT cached, because caching it is precisely the
-- failure above: one wrong answer frozen for the whole session. On a client
-- that HAS secretunwrap the seed makes this branch dead code, so it costs
-- nothing; on a pre-Midnight client with none, it is a permanent per-event
-- table lookup rather than a transient one. That is cheap, but it is a
-- forever cost, not a warm-up.
--
-- SPREADING THE VARARG IS SAFE HERE. secretunwrap is VARIADIC (the reasoning is
-- at aa/core/taint.lua:232) and was measured on classic_beta 2026-09-23 against
-- a real event argument list rather than against plain values:
--
--     secretunwrap(frame, "UNIT_SPELLCAST_INTERRUPTED", "nameplate1", nil, sID)
--
-- returned arity 5, the frame back by identity, the embedded nil intact, and a
-- spellID whose issecretvalue() went true -> false and which compares without
-- throwing. Our own AA.Unwrap is single-value and would truncate the list, so
-- this must stay the NilName one.
local _eventUnwrap = (type(secretunwrap) == "function") and secretunwrap or nil
local function dispatchEvent(callback, ...)
    local unwrap = _eventUnwrap
    if unwrap == nil then
        unwrap = getfenv(1).secretunwrap
        if type(unwrap) ~= "function" then
            unwrap = nil
        else
            _eventUnwrap = unwrap
        end
    end
    if unwrap then
        return callback(unwrap(...))
    end
    return callback(...)
end

AA.EventCallbacks = {}
AA.addEventCallback = function(callback, eventName)
    if type(callback) ~= "function" then
        AA.printDev("Must pass callback function to RegisterEvent")
        return
    end

    -- Store debug info for profiling
    local callbackKey = tostring(callback)
    if AA.eventCallbackStacks then
        AA.eventCallbackStacks[callbackKey] = debugstack(2, 1, 0)
        AA.eventCallbackNames[callbackKey] = eventName or "CombatLog"
    end

    if eventName then
        local frame = CreateFrame("Frame")
        AA.RegisterFrameEvent(frame, eventName)

        local wrappedCallback = function(...)
            if AA.EventProfiler then
                local _ = debugprofilestart()
                dispatchEvent(callback, ...)
                local elapsed = debugprofilestop()
                AA.ProfileEvent(callbackKey, elapsed)
            else
                dispatchEvent(callback, ...)
            end
        end

        frame:SetScript("OnEvent", wrappedCallback)
    else
        AA.EventCallbacks[#AA.EventCallbacks + 1] = callback
    end
end
AA.onEvent = AA.addEventCallback

local function isUnitFalse()
    return false
end
local fakeUnit = { isUnit = isUnitFalse }

local function mouseoverWrapper(targetObject, callback)
    local originalObject = Object("npc")
    SetNPCObject(targetObject)

    local results = { callback("npc") }

    if originalObject then
        SetNPCObject(originalObject)
    else
        ClearNPCObject()
    end

    return unpack(results)
end
AA.SetMouseoverWrapper = mouseoverWrapper

local petSpells = {
    [3599] = true,
    [264667] = true,
    [272682] = true,
    [62305] = true,
}

local linkedSpellIds = {
    -- Master's Call (Beast Mastery Hunter)
    [272682] = { 272682, 62305 },
    [62305] = { 272682, 62305 },
    -- Heroic Leap (Warrior)
    [6544] = { 6544, 52174 },
    [52174] = { 6544, 52174 },
    -- Charge (Warrior)
    [100] = { 100, 126664 },
    [126664] = { 100, 126664 },
}
AA.linkedSpellIds = linkedSpellIds

-- COMBAT CONFIDENCE. UnitAffectingCombat can drop out between swings. A unit that
-- hit or was hit in the last few seconds is fighting, whatever that flag says.
-- Keyed on the engine object's guid, as the trackers above are: a guid fresh from
-- the event could be secret, and one secret key forbids the table for good.
AA.combatConfidenceOn = true -- owner 2026-11-07: permanent default
AA.CombatActivity = {}
AA.CombatConfidenceWindow = 4

local COMBAT_ACTIVITY_PRUNE_S = 30
local lastActivityPrune = 0

local combatActivityEvents = {
    SWING_DAMAGE = true,
    SWING_MISSED = true,
    RANGE_DAMAGE = true,
    RANGE_MISSED = true,
    SPELL_DAMAGE = true,
    SPELL_MISSED = true,
    SPELL_PERIODIC_DAMAGE = true,
    SPELL_PERIODIC_MISSED = true,
    UNIT_DIED = true,
    UNIT_DESTROYED = true,
}

-- OUT-OF-COMBAT SPELLS. A sheep or a sap can be thrown at a mob to skip it, so one
-- that misses says nothing about the target. Only a miss is filtered: a hit is
-- proof, and Gouge is an incapacitate that does damage. The other events stay out
-- because slot 12 is not always a spell id (SWING_DAMAGE puts the damage there).
local filteredMissEvents = {
    SPELL_MISSED = true,
    SPELL_PERIODIC_MISSED = true,
}

-- Mechanic ids, aa/data/spell_classification.lua: distracted, asleep,
-- incapacitated, polymorphed, banished, shackled, sapped.
local outOfCombatMechanics = {
    [4] = true, [10] = true, [14] = true, [17] = true, [18] = true, [20] = true, [30] = true,
}

-- Read through _aaData, which is per flavour and client-sourced, and late: it is
-- published after this file loads. No data, or an id that will not launder, is
-- do not know, and the event counts as it always has.
local function isOutOfCombatSpell(spellId)
    local data = AA._aaData
    local classification = data and data.spellClassification
    local mechanic = classification and classification.mechanic
    if not mechanic then
        return false
    end
    if issecretvalue and issecretvalue(spellId) then
        spellId = secretunwrap(spellId)
        if issecretvalue(spellId) then
            return false
        end
    end
    return outOfCombatMechanics[mechanic[spellId]] == true
end

local function noteCombatActivity(subevent, sourceUnit, destUnit, spellId)
    local activity = AA.CombatActivity
    local now = AA.time

    if subevent == "UNIT_DIED" or subevent == "UNIT_DESTROYED" then
        local deadGuid = destUnit.guid
        if deadGuid then
            activity[deadGuid] = nil
        end
        return
    end

    if (now - lastActivityPrune) > COMBAT_ACTIVITY_PRUNE_S then
        lastActivityPrune = now
        local window = AA.CombatConfidenceWindow
        for guid, stamped in pairs(activity) do
            if (now - stamped) > window then
                activity[guid] = nil
            end
        end
    end

    local sourceGuid = sourceUnit.guid
    if sourceGuid then
        activity[sourceGuid] = now
    end
    local destGuid = destUnit.guid
    if destGuid and not (filteredMissEvents[subevent] and isOutOfCombatSpell(spellId)) then
        activity[destGuid] = now
    end
end

local function combatConfident(unit)
    if unit.combat then
        return true
    end
    local guid = unit.guid
    local stamped = guid and AA.CombatActivity[guid]
    if not stamped then
        return false
    end
    return (AA.time - stamped) <= AA.CombatConfidenceWindow
end

-- objects.lua loads first on a client. The guard keeps this optional attribute
-- from ever costing the whole event dispatcher.
if AA.addObjectAttribute then
    AA.addObjectAttribute("combatConfident", combatConfident)
end

local function combatLogHandler(self, eventName, ...)
    if eventName == "COMBAT_LOG_EVENT_UNFILTERED" then
        local eventInfo = reusableEventInfo
        eventInfo[1], eventInfo[2], eventInfo[3], eventInfo[4], eventInfo[5], eventInfo[6], eventInfo[7],
        eventInfo[8], eventInfo[9], eventInfo[10], eventInfo[11], eventInfo[12], eventInfo[13], eventInfo[14],
        eventInfo[15], eventInfo[16], eventInfo[17], eventInfo[18], eventInfo[19], eventInfo[20], eventInfo[21],
        eventInfo[22], eventInfo[23], eventInfo[24], eventInfo[25], eventInfo[26] = CombatLogGetCurrentEventInfo()

        local trimIndex = 27
        while eventInfo[trimIndex] ~= nil do
            eventInfo[trimIndex] = nil
            trimIndex = trimIndex + 1
        end

        local subevent = eventInfo[2]
        local sourceGUID = eventInfo[4]
        local destGUID = eventInfo[8]
        local spellId = eventInfo[12]
        local player = AA.player

        if not player then
            return
        end

        local playerGUID = player.guid
        local sourceUnit = (sourceGUID == playerGUID and player) or AA.GetObjectWithGUID(sourceGUID) or fakeUnit
        local destUnit = (destGUID == playerGUID and player) or AA.GetObjectWithGUID(destGUID) or fakeUnit

        if AA.combatConfidenceOn and combatActivityEvents[subevent] then
            pcall(noteCombatActivity, subevent, sourceUnit, destUnit, spellId)
        end

        for i = 1, #AA.EventCallbacks do
            local callback = AA.EventCallbacks[i]
            if AA.EventProfiler then
                local _ = debugprofilestart()
                dispatchCombatLogCallback(callback, subevent, sourceUnit, destUnit)
                local elapsed = debugprofilestop()
                local callbackKey = tostring(callback)
                AA.ProfileEvent(callbackKey, elapsed)
            else
                dispatchCombatLogCallback(callback, subevent, sourceUnit, destUnit)
            end
        end

        if subevent == "SPELL_CAST_START" or subevent == "SPELL_EMPOWER_START" then
            if spellId and sourceUnit and sourceUnit.pointer then
                local unitKey = sourceUnit.guid

                if not unitKey then
                    return
                end

                local castTracker = AA.CastStartedTracker[unitKey]
                if not castTracker then
                    castTracker = {}
                    AA.CastStartedTracker[unitKey] = castTracker
                end
                castTracker[#castTracker + 1] = { id = spellId, time = AA.time }

                if sourceGUID == playerGUID then
                    for i = 1, #AA.spellCastStartedCallbacks do
                        AA.spellCastStartedCallbacks[i](spellId)
                    end
                end
            end
        end

        if subevent == "SPELL_CAST_SUCCESS" or subevent == "SPELL_EMPOWER_END" then
            if spellId and sourceUnit.pointer then
                local unitKey = sourceUnit.guid
                if petSpells[spellId] and sourceUnit.creator then
                    unitKey = sourceUnit.creator.guid
                end

                if not unitKey then
                    return
                end

                local cdTracker = AA.CooldownTracker[unitKey]
                if not cdTracker then
                    cdTracker = {}
                    AA.CooldownTracker[unitKey] = cdTracker
                end

                local gcdTracker = AA.GCDTracker[unitKey] or 0
                local useTracker = AA.SpellUseTracker[unitKey]
                if not useTracker then
                    useTracker = {}
                    AA.SpellUseTracker[unitKey] = useTracker
                end

                local baseCooldown, gcdValue = CalculateRealBaseCooldown(spellId, sourceUnit)

                if baseCooldown and (baseCooldown > 0) then
                    local cdSeconds = baseCooldown / 1000
                    local maxCharges = chargeSpells[spellId]

                    if maxCharges then
                        local charges = cdTracker.charges
                        if not charges then
                            charges = {}
                            cdTracker.charges = charges
                        end
                        local chargeInfo = charges[spellId]
                        if not chargeInfo then
                            chargeInfo = { baseCD = cdSeconds, maxCharges = maxCharges, usage = {} }
                            charges[spellId] = chargeInfo
                        end
                        local usage = chargeInfo.usage
                        usage[#usage + 1] = AA.time + cdSeconds
                    end

                    cdTracker[spellId] = AA.time + cdSeconds

                    local linkedIds = linkedSpellIds[spellId]
                    if linkedIds then
                        for idx = 1, #linkedIds do
                            cdTracker[linkedIds[idx]] = AA.time + cdSeconds
                        end
                    end
                end

                if gcdValue and (gcdValue > 0) and AA.castTime and (AA.castTime(spellId, true) == 0) then
                    local gcdSeconds = gcdValue / 1000
                    mouseoverWrapper(sourceUnit.pointer, function(targetType)
                        gcdSeconds = gcdSeconds / (1 + ((UnitSpellHaste(targetType) or 16) / 100))
                        if gcdSeconds and ((AA.time + gcdSeconds) > gcdTracker) then
                            gcdTracker = AA.time + gcdSeconds
                        end
                    end)
                end

                pushUseTrackerEntry(useTracker, spellId, AA.time, destUnit)

                local linkedIds_2 = linkedSpellIds[spellId]
                if linkedIds_2 then
                    for idx = 1, #linkedIds_2 do
                        local linkedId = linkedIds_2[idx]
                        if linkedId ~= spellId then
                            pushUseTrackerEntry(useTracker, linkedId, AA.time, destUnit)
                        end
                    end
                end

                local cdModifier = spellCDModifiers[spellId]
                if cdModifier then
                    cdModifier(unitKey, sourceUnit, cdTracker)
                end

                AA.GCDTracker[unitKey] = gcdTracker
            end

            if sourceGUID == playerGUID then
                AA.lastCast = spellId
                for i = 1, #AA.spellCastSuccessCallbacks do
                    AA.spellCastSuccessCallbacks[i](spellId)
                end
            end
        end
    end
end

local combatLogFrame = CreateFrame("Frame")
AA.RegisterFrameEvent(combatLogFrame, "COMBAT_LOG_EVENT_UNFILTERED")
AA.RegisterFrameEvent(combatLogFrame, "ENCOUNTER_START")
AA.RegisterFrameEvent(combatLogFrame, "ENCOUNTER_END")
combatLogFrame:SetScript("OnEvent", combatLogHandler)

local lastArenaPrepReset = 0
local function resetArenaCooldowns()
    local currentTime = AA.time
    if AA.prep and ((currentTime - lastArenaPrepReset) >= 30) then
        for key in pairs(AA.CooldownTracker) do
            AA.CooldownTracker[key] = nil
        end
        lastArenaPrepReset = currentTime
    end
end

AA.onEvent(resetArenaCooldowns, "ARENA_PREP_OPPONENT_SPECIALIZATIONS")

AA.encounter = nil
AA.onEvent(function(self, event, encounterId, encounterName, difficulty, groupSize)
    AA.encounter = {
        id = encounterId,
        name = encounterName,
        difficulty = difficulty,
        groupSize = groupSize,
        start = AA.time
    }
    AA.encounterID = encounterId
end, "ENCOUNTER_START")
AA.onEvent(function()
    AA.encounter = nil
    AA.encounterID = 0
end, "ENCOUNTER_END")

AA.onEvent(function()
    if AA.ArenaType == "shuffle" then
        return
    end

    AA.SpellUseTracker = {}
end, "PLAYER_ENTERING_WORLD")
