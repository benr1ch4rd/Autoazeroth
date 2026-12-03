-- PORTED TO AA -- aa/ported/dep/inspect-tbc.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/dep/inspect-tbc.lua.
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

if not AA.tbc and not AA.classic_era then
    return
end

local ipairs = ipairs
local tableInsert = table.insert
local tableRemove = table.remove
local tableSort = table.sort
local mathFloor = math.floor
local mathHuge = math.huge

local strlower = strlower
local CanInspect = CanInspect
local NotifyInspect = NotifyInspect
local UnitName = UnitName
local UnitGUID = UnitGUID
local GetPrimaryTalentTree = GetPrimaryTalentTree
local GetSpecialization = GetSpecialization
local GetSpecializationInfoByID = AA.dep.GetSpecializationInfoByID or GetSpecializationInfoByID
local GetNumTalentTabs = GetNumTalentTabs
local GetNumTalents = GetNumTalents
local GetTalentInfo = GetTalentInfo
local C_SpecializationInfo = C_SpecializationInfo

local GetUnitRefByGUID = AA.GetUnitRefByGUID
local GetObjectWithRef = AA.GetObjectWithRef

AA.inspectCache = AA.inspectCache or {}

local inspectQueue = {}
local lastGUIDInspectTime = {}
local lastQueueInspectTime = 0

local function retrieveTalents(unit, isInspect)
    local talents = {}
    local pointsByTab = {}
    local numTalentTabs = GetNumTalentTabs and GetNumTalentTabs(isInspect, false) or 0

    for tabIndex = 1, numTalentTabs do
        local numTalents = GetNumTalents and GetNumTalents(tabIndex, isInspect, false) or 0
        for talentIndex = 1, numTalents do
            local name, rank, talentID

            if GetTalentInfo then
                name, _, _, _, rank, _, _, _, _, _, _, talentID = GetTalentInfo(tabIndex, talentIndex, isInspect, false)
            elseif C_SpecializationInfo and C_SpecializationInfo.GetTalentInfo then
                local talentInfo = C_SpecializationInfo.GetTalentInfo({
                    specializationIndex = tabIndex,
                    talentIndex = talentIndex,
                    isInspect = isInspect,
                    isPet = false
                })
                if talentInfo then
                    name = talentInfo.name
                    rank = talentInfo.rank
                    talentID = talentInfo.talentID
                end
            end

            if rank and rank > 0 then
                pointsByTab[tabIndex] = (pointsByTab[tabIndex] or 0) + rank

                if talentID then
                    talents[talentID] = rank
                end
                if name then
                    talents[strlower(name)] = rank
                end
            end
        end
    end

    local highPoints = 0
    local highPointsIndex
    local lowPoints = mathHuge
    local sortedPoints = {}

    for tabIndex = 1, numTalentTabs do
        local points = pointsByTab[tabIndex] or 0
        sortedPoints[tabIndex] = points

        if points > highPoints then
            highPoints = points
            highPointsIndex = tabIndex
        end

        if points < lowPoints then
            lowPoints = points
        end
    end

    tableSort(sortedPoints)

    local primaryTabIndex
    if highPointsIndex then
        local midPoints = sortedPoints[mathFloor(numTalentTabs / 2) + 1]
        if (3 * (midPoints - lowPoints)) < (2 * (highPoints - lowPoints)) or highPoints > midPoints then
            primaryTabIndex = highPointsIndex
        end
    end

    return talents, primaryTabIndex
end

local function retrieveSpecInfo(unit, primaryTalentTab)
    local specID
    if unit == "player" then
        local specialization = GetSpecialization and GetSpecialization(false)
        local primaryTree = GetPrimaryTalentTree and GetPrimaryTalentTree(false)
        specID = specialization and specialization > 0 and specialization or
                primaryTree and primaryTree > 0 and primaryTree or
                primaryTalentTab
    else
        specID = primaryTalentTab
    end

    if not specID then
        return 0, "Unknown", "", "", ""
    end

    local modernSpecID = specID

    if specID <= 4 then
        local specMapping = {
            [1] = { [1] = 71, [2] = 72, [3] = 73 },
            [2] = { [1] = 65, [2] = 66, [3] = 70 },
            [3] = { [1] = 253, [2] = 254, [3] = 255 },
            [4] = { [1] = 259, [2] = 260, [3] = 261 },
            [5] = { [1] = 256, [2] = 257, [3] = 258 },
            [6] = { [1] = 250, [2] = 251, [3] = 252 },
            [7] = { [1] = 262, [2] = 263, [3] = 264 },
            [8] = { [1] = 62, [2] = 63, [3] = 64 },
            [9] = { [1] = 265, [2] = 266, [3] = 267 },
            [10] = { [1] = 268, [2] = 270, [3] = 269 },
            [11] = { [1] = 102, [2] = 103, [3] = 105 }
        }

        local classID = GetObjectWithRef(unit).classID
        modernSpecID = specMapping[classID] and specMapping[classID][specID] or 0
    end

    if GetSpecializationInfoByID then
        local _, name, description, icon, role = GetSpecializationInfoByID(modernSpecID)
        return modernSpecID, name or "Unknown", description or "", icon or "", role or ""
    else
        return modernSpecID, "Unknown", "", "", ""
    end
end

local function inspectPlayer()
    local playerGUID = AA.player.guid or UnitGUID("player")
    if not playerGUID then
        AA.debug.inspect("Player GUID unavailable; skipping inspect refresh.")
        return
    end

    local talents, primaryTalentTab = retrieveTalents("player", false)
    local specID, specName, _, __2, role = retrieveSpecInfo("player", primaryTalentTab)

    AA.inspectCache[playerGUID] = {
        talents = talents,
        glyphs = {},
        specID = specID,
        specName = specName,
        role = role,
        updated = AA.time
    }
end

local function queueInspect(guid)
    if lastGUIDInspectTime[guid] and (AA.time - lastGUIDInspectTime[guid]) < 5 then
        return
    end

    for i, queuedGuid in ipairs(inspectQueue) do
        if queuedGuid == guid then
            return
        end
    end

    tableInsert(inspectQueue, guid)
end
AA.queueInspect = queueInspect

local function processInspectQueue()
    if #inspectQueue == 0 then
        return
    end

    local guid = inspectQueue[1]
    local unit = GetUnitRefByGUID(guid)

    if unit and CanInspect(unit) then
        NotifyInspect(unit)
        lastGUIDInspectTime[guid] = AA.time
        tableRemove(inspectQueue, 1)
    else
        tableRemove(inspectQueue, 1)
    end
end

AA.onTick(function()
    if #inspectQueue > 10 then
        inspectQueue = {}
    end

    if (AA.time - lastQueueInspectTime) >= 10 then
        if not AA.arena then
            for guid, data in pairs(AA.inspectCache) do
                local updatedAt = data and data.updated
                if guid ~= AA.player.guid and updatedAt and AA.time - updatedAt > 30 then
                    AA.inspectCache[guid] = nil
                end
            end

            for guid, timestamp in pairs(lastGUIDInspectTime) do
                if AA.time - timestamp > 300 then
                    lastGUIDInspectTime[guid] = nil
                end
            end
        end

        if not AA.player.combat then
            lastQueueInspectTime = AA.time
        end
    end

    processInspectQueue()
end)

AA.onEvent(function(info, event, guid)
    if guid == AA.player.guid then
        return
    end

    local unit = GetUnitRefByGUID(guid)
    if not unit then
        return
    end

    local talents, primaryTalentTab = retrieveTalents(unit, true)
    local id, name, _, __2, role = retrieveSpecInfo(unit, primaryTalentTab)

    AA.inspectCache[guid] = {
        talents = talents,
        glyphs = {},
        specID = id,
        specName = name,
        role = role,
        updated = AA.time
    }

    AA.debug.inspect("Cached inspect info for: " .. UnitName(unit))
end, "INSPECT_READY")

inspectPlayer()
AA.onEvent(inspectPlayer, "PLAYER_TALENT_UPDATE")
