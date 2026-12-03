-- PORTED TO AA -- aa/ported/dep/dr.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/dep/dr.lua.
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
-- Blizzard moved the DR reset window in 12.1, so the vendor moved drReset
-- 16.75 -> 20.75 and replaced its blue-post comment. Both are carried across
-- verbatim; the vendor DELETED its own two lines about the 16.45 -> 16.75
-- tuning, and those are deleted here rather than re-worded, because the tuning
-- they describe no longer exists.
--
-- Ours was 4 seconds early, so CC was recast into a still-diminished target.
--
-- To verify a version change, compare the original module bodies first.
--
-- Comparing only the reconstructed source can give false positives:
-- different tools can expand the same arithmetic differently. That comparison
-- can report changes even when the module body is identical.

local unlocker, AA = ...

AA.drReset = 18.45

-- Midnight changes from blue post:
-- PvP: Players will now become immune after 2 applications of crowd control from the same category
-- For PvE, we are removing the immunity after 3 stuns.
-- Diminishing return categories reset after 20 seconds (was 16 seconds) in 12.1.

if AA.retail then
    AA.drReset = 20.75
end

local drs = {}
local drCats = { "stun", "silence", "disorient", "incapacitate", "root", "disarm", "knockback" }

if not AA.retail then
    drCats = {
        "incapacitate",
        "stun",
        "rndstun",
        "rndroot",
        "root",
        "disarm",
        "fear",
        "disorient",
        "silence",
        "horror",
        "mc",
        "cyclone",
        "charge",
        "knockback"
    }
end

local function bin(bool)
    return bool and 1 or 0
end

local function getDRResetTime(isDummy)
    return AA.drReset + (bin(isDummy) * 3.55)
end

local function drCat(spellId)
    if not spellId then
        return nil
    end

    if AA.knockbackSpells[spellId] then
        return "knockback"
    end

    local category = AA.ccDebuffs[spellId]
    return category and AA.NormalizeDRCategory(category) or nil
end

local function nextDR(currentDR, isPlayer)
    -- Midnight: Against players: DR 1 -> 0.5 -> 0 (immune after 2nd application)
    if AA.retail and isPlayer then
        return currentDR <= 0.5 and 0 or currentDR / 2
    end

    -- Midnight: Against non-players: DR 1 -> 0.5 -> 0.25 -> 0.125 -> 0.0625 -> stays at 0.0625 until reset
    if AA.retail and not isPlayer then
        return currentDR <= 0.0625 and 0.0625 or currentDR / 2
    end

    if currentDR > 0.25 then
        return currentDR / 2
    end
    return 0
end

local function debuffGained(spellId, guid)
    local category = drCat(spellId)
    if not category then
        return
    end
    if not drs[guid] then
        drs[guid] = {}
    end

    if not drs[guid][category] then
        local unit = AA.GetObjectWithGUID(guid)
        local isPlayer = unit.player
        local isDummy = not isPlayer and unit.dummy or false
        drs[guid][category] = { reset = 0, diminished = 1, isDummy = isDummy, isPlayer = isPlayer }
    end

    local drEntry = drs[guid][category]

    if category == "knockback" then
        drEntry.diminished = 0
        drEntry.reset = AA.time + getDRResetTime(drEntry.isDummy)
        drEntry.refresh = nil
        return
    end

    if drEntry.reset <= AA.time then
        drEntry.diminished = 1
        drEntry.refresh = nil
    end
end

local function debuffFaded(spellId, guid)
    local category = drCat(spellId)
    if not category then
        return
    end
    if not drs[guid] then
        drs[guid] = {}
    end

    if not drs[guid][category] then
        local unit = AA.GetObjectWithGUID(guid)
        local isPlayer = unit.player
        local isDummy = not isPlayer and unit.dummy or false
        drs[guid][category] = { reset = 0, diminished = 1, isDummy = isDummy, isPlayer = isPlayer }
    end

    local currentTime = AA.time
    local drEntry = drs[guid][category]
    drEntry.reset = currentTime + getDRResetTime(drEntry.isDummy)
    if category == "knockback" then
        drEntry.diminished = 0
    else
        drEntry.diminished = nextDR(drEntry.diminished, drEntry.isPlayer)
    end
    drEntry.refresh = nil
end

local function debuffRefresh(spellId, guid)
    local category = drCat(spellId)
    if not category then
        return
    end
    if not drs[guid] then
        drs[guid] = {}
    end

    if not drs[guid][category] then
        local unit = AA.GetObjectWithGUID(guid)
        local isPlayer = unit.player
        local isDummy = not isPlayer and unit.dummy or false
        drs[guid][category] = { reset = 0, diminished = 1, isDummy = isDummy, isPlayer = isPlayer }
    end

    local drEntry = drs[guid][category]

    if drEntry.reset <= AA.time then
        drEntry.diminished = 1
    end

    drEntry.diminished = nextDR(drEntry.diminished, drEntry.isPlayer)
    drEntry.reset = AA.time + getDRResetTime(drEntry.isDummy)
    drEntry.refresh = true
end

local function dr(target, drType, remainingOnly)
    if (type(target) ~= "table" or not target.exists) then
        AA.debug.combatlog("object not found in dr check. returned 1 / 0 to fail gracefully.")
        return remainingOnly and 0 or 1, 0
    end

    local targetGuid = target.guid
    local diminishedValue = 1

    local normalizedDrType = AA.NormalizeDRCategory(drType)

    if (drs[targetGuid] and drs[targetGuid][normalizedDrType] and drs[targetGuid][normalizedDrType].diminished) then
        diminishedValue = drs[targetGuid][normalizedDrType].diminished
    end

    local cache = AA.getAuraCache(target)
    if cache and cache.cc and cache.cc[normalizedDrType] then
        local ccList = cache.cc[normalizedDrType]
        for i = 1, #ccList do
            diminishedValue = nextDR(diminishedValue, target.player)
        end
    end

    local resetTime = 0
    local now = AA.time
    if (drs[targetGuid] and drs[targetGuid][normalizedDrType] and drs[targetGuid][normalizedDrType].reset) then
        if (drs[targetGuid][normalizedDrType].reset >= now) then
            resetTime = drs[targetGuid][normalizedDrType].reset - now
        end
    end

    if (resetTime == 0 or resetTime > 12) then
        if (drType == "incapacitate" and AA.IsInCC(target, { incapacitate = true })) then
            resetTime = getDRResetTime(target.dummy)
        end

        if (drType == "disorient" and AA.IsInCC(target, { disorient = true })) then
            resetTime = getDRResetTime(target.dummy)
        end

        if (drType == "stun" and AA.IsInCC(target, { stun = true })) then
            resetTime = getDRResetTime(target.dummy)
        end

        if (drType == "silence" and AA.IsInCC(target, { silence = true })) then
            resetTime = getDRResetTime(target.dummy)
        end

        if (drType == "disarm" and AA.IsInCC(target, { disarm = true })) then
            resetTime = getDRResetTime(target.dummy)
        end

        if (drType == "mc" and AA.IsInCC(target, { mc = true })) then
            resetTime = getDRResetTime(target.dummy)
        end

        if (drType == "fear" and AA.IsInCC(target, { fear = true })) then
            resetTime = getDRResetTime(target.dummy)
        end

        if (drType == "root" and AA.IsInCC(target, { root = true })) then
            resetTime = getDRResetTime(target.dummy)
        end

        if (drType == "cyclone" and AA.IsInCC(target, { cyclone = true })) then
            resetTime = getDRResetTime(target.dummy)
        end

        if (drType == "rndstun" and AA.IsInCC(target, { rndstun = true })) then
            resetTime = getDRResetTime(target.dummy)
        end

        if (drType == "rndroot" and AA.IsInCC(target, { rndroot = true })) then
            resetTime = getDRResetTime(target.dummy)
        end

        if (drType == "horror" and AA.IsInCC(target, { horror = true })) then
            resetTime = getDRResetTime(target.dummy)
        end

        if (drType == "charge" and AA.IsInCC(target, { charge = true })) then
            resetTime = getDRResetTime(target.dummy)
        end
    end

    if (diminishedValue < 0.25) then
        diminishedValue = 0
    end

    if remainingOnly then
        return resetTime
    end

    return diminishedValue, resetTime
end

AA.dr = AA.cch:new(1, dr)

AA.drDebug = function(target, drType)
    AA.printDev("DR: " .. AA.dr(target, drType) .. ", Remains: " .. AA.dr(target, drType, true))
end

local unpack = unpack
local CombatLogGetCurrentEventInfo = AA.CombatLogGetCurrentEventInfo or CombatLogGetCurrentEventInfo

local drCombatLogFrame = CreateFrame("Frame")
AA.RegisterFrameEvent(drCombatLogFrame, "COMBAT_LOG_EVENT_UNFILTERED")
drCombatLogFrame:SetScript("OnEvent", function(self, eventName, ...)
    if eventName == "COMBAT_LOG_EVENT_UNFILTERED" then
        local eventInfo = { CombatLogGetCurrentEventInfo() }
        local timestamp, subevent, _, sourceGUID, sourceName, __2, __3, destGUID, destName, destFlags, destRaidFlags, spellId, spellName, __4, auraType = unpack(eventInfo)

        if not spellId or not destGUID then
            return
        end

        if (subevent == "SPELL_AURA_APPLIED") and (auraType == "DEBUFF") and drCat(spellId) then
            debuffGained(spellId, destGUID)
        end

        if (subevent == "SPELL_AURA_REFRESH") and (auraType == "DEBUFF") and drCat(spellId) then
            debuffRefresh(spellId, destGUID)
        end

        if (subevent == "SPELL_AURA_REMOVED") and (auraType == "DEBUFF") and drCat(spellId) then
            debuffFaded(spellId, destGUID)
        end
    end
end)

-- Clear all DRs on zone change (wait until onEvent is available)
local function registerDRClear()
    if AA.onEvent then
        AA.onEvent(function()
            drs = {}
        end, "PLAYER_ENTERING_WORLD")
    else
        AA.After(0.1, registerDRClear)
    end
end
registerDRClear()

AA.onTick(function()
    local currentTime = AA.time
    for guid, drData in pairs(drs) do
        local hasActiveDR = false

        for i = 1, #drCats do
            local category = drCats[i]
            if drData[category] then
                local catData = drData[category]

                -- Check if this DR is still active
                if catData.diminished ~= 1 or catData.reset > currentTime then
                    hasActiveDR = true
                end

                if (catData.reset < currentTime) and (catData.diminished ~= 1) and not catData.refresh then
                    local stillInCC
                    local unit = AA.GetObjectWithGUID(guid)

                    if unit and unit.exists then
                        local cache = AA.getAuraCache(unit)
                        if cache and cache.cc and cache.cc[category] and #cache.cc[category] > 0 then
                            stillInCC = true
                        end
                    end

                    if not stillInCC then
                        drs[guid][category].diminished = 1
                        drs[guid][category].reset = 0
                    else
                        AA.debug.combatlog(category .. " dr not resetting, since object is already in " .. category)
                    end
                end
            end
        end

        -- Clean up GUIDs with no active DRs
        if not hasActiveDR then
            drs[guid] = nil
        end
    end
end)
