-- PORTED TO AA -- aa/ported/utils/tick.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/utils/tick.lua.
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
-- Deliberate deviation, 2026-10-30: TimeToX reads invalid once HP has not moved
-- for Settings.StaleTime (tools/test_ttd_stall.lua). AA.update also tells
-- AA.RotationTrace about each tick (aa/systems/rotation_trace.lua).
--
-- Deliberate deviation, 2026-10-31, always on: a clamped 7777 is held rather than
-- counted down, so "invalid" cannot decay into a real-looking 7776. A real
-- estimate decays as before (tools/test_ttd_weighted.lua).
--
-- Deliberate deviations, 2026-10-31, each off by default and inert until then:
--   combat.ttd_weighted (tools/test_ttd_weighted.lua): TimeToX fits with recent
--     samples weighted. Fallbacks unchanged.
--   combat.combat_confidence (same test): fightRemains also counts a unit with
--     recent combat-log activity (aa/ported/utils/combatlog.lua).
--   combat.manual_pause (tools/test_manual_pause.lua): an action-bar key holds
--     the rotation for a moment. AA.ManualPause, below.
-- Always on and changing no behaviour: AA.TTD.Values, AA.TTD.Classify and
-- unit.TimeToDieState name what the numbers mean. No number moved.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.
--
-- Re-prove with: python tools/port_module.py --bytecode <ref-before-your-change>

local unlocker, AA = ...

local player, target, focus = AA.player, AA.target, AA.focus

local maxVal = math.max
local minVal = math.min

local slopeEpsilon = 0.001
local iterPairs = pairs
local sel = select
local type = type
local tostring = tostring
local random = math.random
local tableRemove = table.remove
local tableWipe = table.wipe
local tableInsert = table.insert

local GetTime = GetTime
local GetInstanceInfo = GetInstanceInfo

local TargetUnit = AA.protected.TargetUnit

local spellQueueWindowUpdate = 0

local ttdData = {
    Settings = {
        Refresh = 0.1,
        HistoryTime = 14.0,
        HistoryCount = 100,
        HealResetThreshold = 5,
        MissingGrace = 2.0,
        StaleTime = 10.0,
        Weighted = true, -- owner 2026-11-07: permanent default (SyncCombatSettings agrees)
        WeightTau = 5.0
    },
    Cache = {},
    IterableUnits = { target, focus, AA.pet, AA.player },
    IterableSet = {},
    Units = {},
    ExistingUnits = {},
    Throttle = 0
}

AA.TTD = ttdData

-- What each TimeToDie / TimeToX number means. Bundles test these literally, so
-- the numbers can never change; name them here instead.
--   OVERDUE      the fit says it should already be dead, or it is at the threshold
--   INVALID      there is data, and the answer is too far off to use
--   UNKNOWN      no answer: too few samples, HP stale, tracking off, a raid boss
--   NO_FUNCTION  unknown, from objects.lua when the unit has no TimeToDie
--   NO_GUID      unknown, TimeToDie with no guid
--   NO_GUID_RAW  unknown, TimeToX with no guid. TimeToDie returns first, so bundles
--                testing == 6969 on unit.ttd never see it
--   DUMMY, FINAL_BOSS, SCRIPTED  fixed answers, not estimates
-- DUMMY, FINAL_BOSS, SCRIPTED and NO_GUID_RAW are below 7777, so
-- TimeToDieIsNotValid calls them valid. That is how they read as "lives long".
--
-- aa/classic/framework.lua Unit.ttd reads unit.TimeToDie and uses Classify to turn
-- everything but an estimate or overdue into nil.
ttdData.Values = {
    OVERDUE = 0,
    SCRIPTED = 1234,
    FINAL_BOSS = 5678,
    DUMMY = 6666,
    NO_GUID_RAW = 6969,
    INVALID = 7777,
    NO_FUNCTION = 8888,
    UNKNOWN = 9999,
    NO_GUID = 11111,
}

local ttdStates = {
    [1234] = "scripted",
    [5678] = "scripted",
    [6666] = "scripted",
    [6969] = "unknown",
    [7777] = "invalid",
    [8888] = "unknown",
    [9999] = "unknown",
    [11111] = "unknown",
}

-- "estimate", "overdue", "invalid", "unknown" or "scripted".
ttdData.Classify = function(value)
    if type(value) ~= "number" then
        return "unknown"
    end
    if value <= 0 then
        return "overdue"
    end
    return ttdStates[value] or "estimate"
end

-- Exponentially weighted least squares of HP against age, so the newest samples
-- lead. Returns intercept and slope on the same x as the vendored fit, or nil
-- when the samples cannot give a line and the fallbacks should answer.
local function weightedFit(samples, n, nowOffset)
    local tau = ttdData.Settings.WeightTau
    local sumW, sumA, sumY, sumAA, sumAY = 0, 0, 0, 0, 0

    for i = 1, n do
        local s = samples[i]
        local age = nowOffset - s[1]
        local yVal = s[2]
        local weight = math.exp(-age / tau)
        sumW = sumW + weight
        sumA = sumA + weight * age
        sumY = sumY + weight * yVal
        sumAA = sumAA + weight * age * age
        sumAY = sumAY + weight * age * yVal
    end

    local denom = (sumW * sumAA) - (sumA * sumA)
    if denom < 1e-9 then
        return nil
    end

    local slope = -((sumW * sumAY) - (sumA * sumY)) / denom
    local hpNow = (sumY + slope * sumA) / sumW
    return hpNow - slope * nowOffset, slope
end

AA.TTDRefresh = function()
    local currentTime = GetTime()
    local historyCount = ttdData.Settings.HistoryCount
    local historyWindow = ttdData.Settings.HistoryTime

    local cache = ttdData.Cache
    local allUnits = ttdData.IterableUnits
    local ttdUnits = ttdData.Units

    local knownUnits = ttdData.ExistingUnits
    tableWipe(knownUnits)

    local healResetThreshold = ttdData.Settings.HealResetThreshold or 0

    for i = 1, #allUnits do
        local unit = allUnits[i]
        if unit and unit.visible then
            local guid = unit.guid
            if guid and not knownUnits[guid] then
                knownUnits[guid] = true
                local dataForGUID = ttdUnits[guid]
                if dataForGUID then
                    dataForGUID[5] = currentTime
                end

                local hpa = unit.hpa
                if unit.enemy and hpa and hpa < 100 then
                    if not dataForGUID then
                        dataForGUID = { {}, currentTime, nil, nil, currentTime }
                        ttdUnits[guid] = dataForGUID
                    else
                        dataForGUID[5] = currentTime
                    end
                    local samples = dataForGUID[1]
                    local latestSample = samples[1]

                    if latestSample and hpa > latestSample[2] then
                        local healGain = hpa - latestSample[2]
                        if healGain >= healResetThreshold then
                            for idx = 1, #samples do
                                cache[#cache + 1] = samples[idx]
                                samples[idx] = nil
                            end
                            dataForGUID[2] = currentTime
                            dataForGUID[3] = nil
                            dataForGUID[4] = nil
                            latestSample = nil
                        end
                    elseif not latestSample then
                        dataForGUID[2] = currentTime
                        dataForGUID[3] = nil
                        dataForGUID[4] = nil
                    end

                    local timeOffset = currentTime - dataForGUID[2]

                    if (not samples[1]) or (hpa ~= samples[1][2]) then
                        local freePoolIndex = #cache
                        local sampleTbl

                        if freePoolIndex == 0 then
                            sampleTbl = { timeOffset, hpa }
                        else
                            sampleTbl = cache[freePoolIndex]
                            cache[freePoolIndex] = nil
                            sampleTbl[1] = timeOffset
                            sampleTbl[2] = hpa
                        end

                        tableInsert(samples, 1, sampleTbl)

                        local numSamples = #samples
                        while (numSamples > historyCount)
                                or ((timeOffset - samples[numSamples][1]) > historyWindow) do
                            -- Return table to pool
                            cache[#cache + 1] = samples[numSamples]
                            samples[numSamples] = nil
                            numSamples = numSamples - 1
                        end
                    end
                end
            end
        end
    end

    -- Cleanup IterableUnits to avoid unbounded growth and duplicates
    do
        local iterable = ttdData.IterableUnits
        local set = ttdData.IterableSet
        local seen = {}
        for i = #iterable, 1, -1 do
            local u = iterable[i]
            local guid = u and u.guid
            -- prune entries without a guid or not visible/existing
            if (not u) or (not guid) then
                tableRemove(iterable, i)
                if guid then
                    set[guid] = nil
                end
            else
                if seen[guid] then
                    -- remove duplicates, keep the first occurrence
                    tableRemove(iterable, i)
                else
                    seen[guid] = true
                end
            end
        end

        tableWipe(set)
        for i = 1, #iterable do
            local u = iterable[i]
            if u and u.guid then
                set[u.guid] = true
            end
        end
    end

    local missingGrace = ttdData.Settings.MissingGrace or 1.5
    for guid in iterPairs(ttdUnits) do
        if not knownUnits[guid] then
            local record = ttdUnits[guid]
            local remove = true

            if record then
                local lastTTD = record[3]
                local lastComputed = record[4]
                if lastTTD and lastComputed and lastTTD < 7777 then
                    local countdown = lastTTD - (currentTime - lastComputed)
                    if countdown > 0 then
                        record[3] = countdown
                        record[4] = currentTime
                        remove = false
                    else
                        record[3] = 0
                        record[4] = currentTime
                    end
                end

                if remove then
                    local lastSeen = record[5]
                    if lastSeen and ((currentTime - lastSeen) <= missingGrace) then
                        remove = false
                    end
                end
            end

            if remove then
                ttdUnits[guid] = nil
            end

            ttdData.IterableSet[guid] = nil
        end
    end
end

AA.addObjectFunction("TimeToX", function(unitObj, percent, sampleCount)
    local guid = unitObj.guid
    if not guid then
        return 6969
    end

    if unitObj.dummy then
        return 6666
    end

    local historyWindow = ttdData.Settings.HistoryTime or 0
    local now = GetTime()

    local timeNeeded = 9999
    local unitRecord = ttdData.Units[guid]

    local iSet = ttdData.IterableSet
    if guid and not iSet[guid] then
        iSet[guid] = true
        tinsert(ttdData.IterableUnits, unitObj)
    end

    local samples
    local n = 0

    if unitRecord then
        sampleCount = sampleCount or 50
        samples = unitRecord[1]
        local startTime = unitRecord[2]
        n = #samples

        -- HP that has stopped moving (an immune phase) has no time to die. Without
        -- this the old slope keeps counting down to a false "dying now".
        if n > 0 and (now - (startTime + samples[1][1])) > ttdData.Settings.StaleTime then
            unitRecord[3] = nil
            unitRecord[4] = nil
            return timeNeeded
        end

        local lastTTD = unitRecord[3]
        local lastComputed = unitRecord[4]

        if n >= sampleCount then
            local intercept, slope

            if ttdData.Settings.Weighted then
                intercept, slope = weightedFit(samples, n, now - startTime)
            else
                local sumXX, sumX, sumXY, sumY = 0, 0, 0, 0

                for i = 1, n do
                    local s = samples[i]
                    local xVal = s[1]
                    local yVal = s[2]
                    sumXX = sumXX + xVal * xVal
                    sumX = sumX + xVal
                    sumXY = sumXY + xVal * yVal
                    sumY = sumY + yVal
                end

                local denom = 1 / ((sumXX * n) - (sumX * sumX))
                intercept = ((-sumX * sumXY) * denom) + (sumXX * sumY * denom)
                slope = ((n * sumXY) * denom) - (sumX * sumY * denom)
            end

            if slope and slope < -slopeEpsilon then
                timeNeeded = (percent - intercept) / slope
                timeNeeded = minVal(7777, timeNeeded - (now - startTime))
                if timeNeeded < 0 then
                    timeNeeded = 0
                end
            end
        end

        if timeNeeded == 9999 and lastTTD and lastComputed then
            local countdown = lastTTD - (now - lastComputed)
            if lastTTD >= 7777 then
                timeNeeded = 7777
            elseif countdown > 0 then
                timeNeeded = minVal(7777, countdown)
            else
                timeNeeded = 0
            end
        end

        if timeNeeded == 9999 and n >= 2 then
            local newestSample = samples[1]
            local oldestSample = samples[n]
            local deltaTime = newestSample[1] - oldestSample[1]
            if deltaTime > 0 then
                local deltaHP = oldestSample[2] - newestSample[2]
                if deltaHP > 0 then
                    local remainingHP = newestSample[2] - percent
                    if remainingHP > 0 then
                        local rate = deltaHP / deltaTime
                        if rate > 0 then
                            local fallback = remainingHP / rate
                            if historyWindow > 0 then
                                fallback = minVal(fallback, historyWindow)
                            end
                            timeNeeded = minVal(7777, fallback)
                        end
                    else
                        timeNeeded = 0
                    end
                end
            end
        end

        if timeNeeded ~= 9999 then
            unitRecord[3] = timeNeeded
            unitRecord[4] = now
        end
    end

    return timeNeeded
end)

local function getInstanceName()
    local _, __2, difficultyID = self:InstanceInfo()
    return difficultyID
end

local MIDS1_finalBossEncounters = {
    [3333] = true,
    [3214] = true,
    [2562] = true,
    [2068] = true,
    [2000] = true,
    [1701] = true,
    [3059] = true,
    [3074] = true,

}

local specialTTDTable = {
    [166608] = 10,
    [165201] = 20,
    [164804] = 20,
    [162099] = 50,
    [140112] = function(u)
        return u.hpa or 49
    end,
    [165805] = function(u)
        return (u.hpa > 20 and 45) or 0
    end,
    [180018] = function(u)
        if u.hpa > 66 then
            return 66
        end
        if u.hpa > 33 then
            return 33
        end
        return 0
    end,
    [176523] = function(u)
        if u.hpa > 70 then
            return 70
        end
        if u.hpa > 40 then
            return 40
        end
        return 0
    end,
    [179390] = function(u)
        if u.hpa > 70 then
            return 70
        end
        if u.hpa > 40 then
            return 40
        end
        return 0
    end,
    [180828] = function(u)
        if u.hpa > 83 then
            return 83
        elseif (getInstanceName() == 16) then
            return 35
        end
        return 50
    end,

    [118566] = 85,
    [94960] = 10,
    [95674] = function(u)
        if u.hpa > 50 then
            return 60
        end
        return 0
    end,

    [95676] = 80,
    [96759] = 70,
    [114360] = function(u)
        if not u.hpa then
            return 25
        elseif (getInstanceName() == 16) then
            return 85
        end
        return 90
    end,

    [114361] = function(u)
        if not u.hpa then
            return 25
        elseif (getInstanceName() == 16) then
            return 85
        end
        return 90
    end,

    [114263] = 10,
    [893769] = 10,
    [76057] = 10,
    [93023] = 50,
}

AA.addObjectFunction("SpecialTTDPercentage", function(unitObj, spellId)
    if not spellId then
        return 0
    end
    local val = specialTTDTable[spellId]
    if not val then
        return 0
    end

    if type(val) == "number" then
        return val
    end
    return val(unitObj)
end)

AA.addObjectFunction("TimeToDie", function(unitObj, sampleCount)
    if not AA.ttd_enabled then
        return 9999
    end

    local guid = unitObj.guid
    if not guid then
        return 11111
    end

    if AA.encounterID ~=0 and MIDS1_finalBossEncounters and MIDS1_finalBossEncounters[AA.encounterID] and unitObj.boss then
        return 5678
    end

    if AA.raid and AA.boss1.exists and unitObj.boss then
        return 9999
    end

    if unitObj.id == 210271 then
        return 1234
    end

    sampleCount = sampleCount or 3
    local desiredPercent = unitObj.SpecialTTDPercentage(unitObj.id)
    return unitObj.TimeToX(desiredPercent, sampleCount)
end)

local compareOps = {
    [">"] = function(a, b)
        return a > b
    end,
    ["<"] = function(a, b)
        return a < b
    end,
    [">="] = function(a, b)
        return a >= b
    end,
    ["<="] = function(a, b)
        return a <= b
    end,
    ["=="] = function(a, b)
        return a == b
    end,
    min = function(a, b)
        return a < b
    end,
    max = function(a, b)
        return a > b
    end
}

local function compareWithOp(op, valA, valB)
    return compareOps[op](valA, valB)
end

AA.addObjectFunction("FilteredTimeToDie", function(unitObj, compareOperator, compareValue, offset, threshold, sampleCount)
    local actualTTD = unitObj.TimeToDie(sampleCount)
    threshold = threshold or 9000

    if (actualTTD < threshold) then
        local finalVal = actualTTD + (offset or 0)
        return compareWithOp(compareOperator, finalVal, compareValue)
    end

    return false
end)

AA.addObjectFunction("TimeToDieIsNotValid", function(unitObj, sampleCount)
    return unitObj.TimeToDie(sampleCount) >= 7777
end)

AA.addObjectFunction("TimeToDieState", function(unitObj, sampleCount)
    return ttdData.Classify(unitObj.TimeToDie(sampleCount))
end)

local function fightRemains()
    if AA.raid and AA.boss1.exists then
        return 9999
    end

    local longest
    for _, enemy in ipairs(AA.enemies) do
        if (enemy.combat or (AA.combatConfidenceOn and enemy.combatConfident))
                and not enemy.TimeToDieIsNotValid() then
            local ttd = enemy.TimeToDie()
            if ttd and ttd > 0 then
                longest = maxVal(longest or 0, ttd)
            end
        end
    end

    if longest then
        return longest
    end

    local targetTTD = target.TimeToDie()
    if targetTTD and targetTTD > 0 and targetTTD < 7777 then
        return targetTTD
    end

    if target.enemy and target.TimeToDieIsNotValid() then
        return 999
    end

    if not AA.ttd_enabled then
        return 999
    end

    return 0
end
AA.AddAttribute("fightRemains", fightRemains)

local lastObjectUpdate = 0
local lastTriggerUpdate = 0
local lastPointer
local actors = AA.Actors

C_Timer.NewTicker(0.1, function()
    actors = AA.Actors
end)

local function getRoutineSpecID()
    if GetSpecialization then
        return GetSpecialization()
    elseif GetPrimaryTalentTree then
        return GetPrimaryTalentTree()
    end
end

local function findRoutine(className, specIdx)
    actors = AA.Actors
    local actorTable = actors[className]
    if actorTable then
        for i = 1, #actorTable do
            local possible = actorTable[i]
            if possible.spec == specIdx then
                return possible
            end
        end
        for i = 1, #actorTable do
            local possible = actorTable[i]
            if possible.spec == nil then
                return possible
            end
        end
    else
        AA.printDev("No actors found.")
    end
end

local currentRoutine

C_Timer.After(0.1, function()
    local classLocal, specLocal = sel(2, UnitClass("player")), getRoutineSpecID()
    currentRoutine = findRoutine(classLocal, specLocal) or AA.currentRoutine or AA.classRoutines[specLocal]
    if currentRoutine then
        AA.routine = currentRoutine
    end
end)

AA.time = GetTime()

-- MANUAL PAUSE (combat.manual_pause, off by default). The player pressed an
-- action-bar key, so the rotation stands back long enough for that press to land.
--
-- This is its own hold and never AA.pause. AA.pause > AA.time means more than
-- "skip the routine": aa/ported/bg/bg-bot.lua sets AA.enabled false on it and
-- aa/ported/helpers/arena-time.lua restarts the arena clock.
--
-- SetPropagateKeyboardInput is protected in combat and a keyboard frame without
-- it swallows every key (aa/ui/main_window.lua), so the frame is built only out of
-- combat, and the keyboard opens only once propagation reads back true. Mouse
-- clicks on the bars are not seen.
local manualPause = {
    Hold = 0.35,
    enabled = false,
    armed = false,
    holdUntil = 0,
}
AA.ManualPause = manualPause

local actionBindings = {
    "^ACTIONBUTTON%d",
    "^MULTIACTIONBAR%d",
    "^BONUSACTIONBUTTON%d",
    "^EXTRAACTIONBUTTON%d",
    "^PETACTIONBUTTON%d",
    "^SHAPESHIFTBUTTON%d",
    "^CLICK .-Button%d+:",  -- Bartender, ElvUI, Dominos: override bindings
}

local function launder(value)
    local unwrap = secretunwrap
    if type(unwrap) == "function" then
        return unwrap(value)
    end
    return value
end

local function readBoundAction(key)
    key = launder(key)
    if type(key) ~= "string" then
        return nil
    end
    -- The client spells a chord ALT-CTRL-SHIFT, in that order.
    local chord = (IsAltKeyDown() and "ALT-" or "")
            .. (IsControlKeyDown() and "CTRL-" or "")
            .. (IsShiftKeyDown() and "SHIFT-" or "")
            .. key
    return launder(GetBindingAction(chord, true))
end

manualPause.OnKeyDown = function(_, key)
    if not manualPause.enabled then
        return
    end

    -- A read that does not come back is "do not know": no hold, and no error
    -- into the client's key handling.
    local okRead, action = pcall(readBoundAction, key)
    if not okRead or type(action) ~= "string" then
        return
    end

    for i = 1, #actionBindings do
        if action:find(actionBindings[i]) then
            manualPause.holdUntil = GetTime() + manualPause.Hold
            return
        end
    end
end

local function outOfCombat()
    local calm = false
    pcall(function()
        calm = InCombatLockdown() == false
    end)
    return calm
end

manualPause.Sync = function(on)
    manualPause.enabled = on

    if on == manualPause.armed or not outOfCombat() then
        return
    end

    if not on then
        manualPause.frame:EnableKeyboard(false)
        manualPause.armed = false
        return
    end

    local frame = manualPause.frame
    if not frame then
        frame = CreateFrame("Frame", nil, UIParent)
        manualPause.frame = frame
    end

    local propagating = false
    pcall(function()
        frame:SetPropagateKeyboardInput(true)
        propagating = frame:GetPropagateKeyboardInput() == true
    end)
    if not propagating then
        return
    end

    frame:SetScript("OnKeyDown", manualPause.OnKeyDown)
    frame:EnableKeyboard(true)
    manualPause.armed = true
end

local function combatSetting(key, default)
    if default == nil then default = false end
    if AA.HostConfig == nil then return default end
    return AA.HostConfig(key, default) == true
end

-- Settings > Combat, read once per AA.hcUpdate pass.
AA.SyncCombatSettings = function()
    -- Owner 2026-11-07: these three have no checkbox; unset reads ON.
    ttdData.Settings.Weighted = combatSetting("combat.ttd_weighted", true)
    AA.combatConfidenceOn = combatSetting("combat.combat_confidence", true)
    AA.castTargetOn = combatSetting("combat.target_cast_unit", true)
    manualPause.Sync(combatSetting("combat.manual_pause"))
end

local GetNetStats = GetNetStats
local GetFramerate = GetFramerate
local UnitIsVisible = UnitIsVisible
local UnitClass = UnitClass
local GetSpecialization = GetSpecialization
local GetMinimapZoneText = GetMinimapZoneText

AA.update = function()
    if not AA._routine_loaded then
        return
    end

    if not AA._session_valid then
        return
    end

    player = player or AA.player

    local now = GetTime()

    local tickRate = AA.arena and 0.05 or 0.1
    if AA.arenabot or AA.bgbot then
        tickRate = 0.1
    end
    if (now - AA.time) < tickRate then
        return
    end

    if AA.PathsToDraw then
        tableWipe(AA.PathsToDraw)
    end

    AA.pauseFacing = nil
    AA.SpellQueued = nil
    AA.cache = {}
    AA.fired_this_frame = {}

    AA.time = now
    AA.jitter = 0.03
    AA.latency = sel(4, GetNetStats()) / 1000
    AA.tickRate = tickRate
    if AA.tickRate == 0 then
        AA.tickRate = 1 / GetFramerate()
    end
    AA.lastTick = AA.time

    for timeKey, timeTbl in iterPairs(AA.timeCache) do
        for idx = #timeTbl, 1, -1 do
            if now > timeTbl[idx] then
                tableRemove(timeTbl, idx)
            end
        end
    end

    for cdKey, cdTbl in iterPairs(AA.CooldownTracker) do
        local count = 0
        for spellId, cdVal in iterPairs(cdTbl) do
            count = count + 1
            if (type(cdVal) == "number") and ((cdVal - AA.time) <= 0) then
                cdTbl[spellId] = nil
            end
        end
        if count == 0 then
            AA.CooldownTracker[cdKey] = nil
        end
    end

    for gcdKey, gcdVal in iterPairs(AA.GCDTracker) do
        if (gcdVal - now) <= 0 then
            AA.GCDTracker[gcdKey] = nil
        end
    end

    AA.buffer = AA.latency + AA.tickRate + AA.jitter
    AA.spellCastBuffer = math.min((AA.buffer + AA.latency - AA.jitter) + (random(50, 100) / 1000), 0.399)

    AA.gcd, AA.gcdRemains = AA.GetGCD()
    AA.zone = GetMinimapZoneText()
    AA.mapID = sel(8, GetInstanceInfo())

    if (now - lastObjectUpdate) > (AA.arena and 0.5 or 1.25) then
        AA.clearObjectsCache()
        AA.updateObjectLists()
        lastObjectUpdate = now
        lastTriggerUpdate = now
    elseif (now - lastTriggerUpdate) > 0.25 then
        AA.clearObjectList("areaTriggers")
        lastTriggerUpdate = now
    end

    AA.clearInternalCaches()
    AA.clearSpellCaches()
    for keyName in iterPairs(AA.cacheLiteral) do
        AA[keyName] = nil
    end
    AA.cacheLiteral = {}

    if AA.saved.auto_spell_queue_window and (now - spellQueueWindowUpdate) > 300 then
        SetCVar("SpellQueueWindow", tostring(minVal((AA.buffer + AA.latency) * 1000, 400)))
        spellQueueWindowUpdate = now
    end

    AA.hasControl = player.hasControl
    if (not AA.hcUpdate) or ((now - AA.hcUpdate) > 1.1) then
        AA.hcUpdate = now
        AA.SyncCombatSettings()
        if AA.ttd_enabled then
            AA.TTDRefresh()
        end
    end

    for i = 1, #AA.updateCallbacks do
        local callback = AA.updateCallbacks[i]
        if callback then
            if AA.TickProfiler then
                local _ = debugprofilestart()
                callback()
                local elapsed = debugprofilestop()
                AA.ProfileTick(callback, elapsed)
            else
                callback()
            end
        end
    end

    tableWipe(AA.calls)

    local classLocal, specLocal = sel(2, UnitClass("player")), getRoutineSpecID()
    currentRoutine = AA.currentRoutine or findRoutine(classLocal, specLocal) or AA.classRoutines[specLocal]
    if currentRoutine then
        AA.routineLoaded = true
    end

    if AA.RotationTrace then
        AA.RotationTrace:Tick()
    end

    if AA.pause > now then
        AA.debug.actor("Paused")
        return
    end

    if manualPause.holdUntil > now then
        AA.debug.actor("Manual input")
        return
    end

    AA.bot = AA.arenabot or AA.bgbot

    if AA.enabled then
        for i = 1, #AA.enabledCallbacks do
            local callback = AA.enabledCallbacks[i]
            if callback then
                if AA.TickProfiler then
                    local _ = debugprofilestart()
                    callback()
                    local elapsed = debugprofilestop()
                    AA.ProfileTick(callback, elapsed)
                else
                    callback()
                end
            end
        end

        if currentRoutine then
            AA.routine = currentRoutine
            AA.actor = currentRoutine
            currentRoutine()
        end
    end

    local unitObj = AA.target
    if (unitObj and unitObj.exists) then
        lastPointer = unitObj.pointer
    elseif UnitIsVisible(lastPointer) then
        local newObj = AA.createObject(lastPointer)
        if newObj.buff(5384) then
            TargetUnit(newObj.pointer)
            AA.alert("Re-target | Feign Death", 5384)
        elseif newObj.buff(58984) then
            TargetUnit(newObj.pointer)
            AA.alert("Re-target | Shadowmeld", 58984)
        elseif newObj.used(55476, 1) then
            TargetUnit(newObj.pointer)
            AA.alert("Re-target | Mirror Image", 55476)
        else
            lastPointer = nil
        end
    end
end

CreateFrame("Frame"):SetScript("OnUpdate", function()
    for i = 1, #AA.actualUpdateCallbacks do
        AA.actualUpdateCallbacks[i]()
    end

    if actors and (type(currentRoutine) == "table") then
        for _, actorTbl in iterPairs(actors) do
            for i = 1, #actorTbl do
                local a = actorTbl[i]
                if (currentRoutine == a) then
                    a.active = true
                else
                    a.active = false
                end
            end
        end
    end
end)

AA.onEvent(function()
    AA.clearAllCaches()
    AA.updateObjectLists()
end, "PLAYER_ENTERING_WORLD")

CreateFrame("Frame"):SetScript("OnUpdate", AA.update)
