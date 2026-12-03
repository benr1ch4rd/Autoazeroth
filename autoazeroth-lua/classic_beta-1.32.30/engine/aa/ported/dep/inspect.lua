-- PORTED TO AA -- aa/ported/dep/inspect.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/dep/inspect.lua.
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

if not AA.retail then
    return
end

local pairs = pairs
local ipairs = ipairs
local next = next
local tableInsert = table.insert
local tableRemove = table.remove

local strlower = strlower
local CanInspect = CanInspect
local NotifyInspect = NotifyInspect
local GetConfigInfo = C_Traits.GetConfigInfo
local GetTreeNodes = C_Traits.GetTreeNodes
local GetNodeInfo = C_Traits.GetNodeInfo
local GetEntryInfo = C_Traits.GetEntryInfo
local GetDefinitionInfo = C_Traits.GetDefinitionInfo
local GetInspectSelectedPvpTalent = C_SpecializationInfo.GetInspectSelectedPvpTalent
local GetAllSelectedPvpTalentIDs = C_SpecializationInfo.GetAllSelectedPvpTalentIDs
local GetPvpTalentInfoByID = GetPvpTalentInfoByID
local GetSpecialization = GetSpecialization
local GetSpecializationInfo = GetSpecializationInfo
local GetInspectSpecialization = GetInspectSpecialization
local GetSpecializationInfoByID = GetSpecializationInfoByID
local UnitName = UnitName
local UnitGUID = UnitGUID

local GetSpellInfo = AA.dep.GetSpellInfo
local GetUnitRefByGUID = AA.GetUnitRefByGUID

AA.inspectCache = AA.inspectCache or {}

local INSPECT_TRAIT_CONFIG_ID = Constants.TraitConsts.INSPECT_TRAIT_CONFIG_ID or 1

local inspectQueue = {}
local lastGUIDInspectTime = {}
local lastQueueInspectTime = 0
local inspectPlayer

local PLAYER_RETRY_IDENTIFIER = "inspect-player-talents-retry"
local PLAYER_RETRY_DELAY = 10

local function cacheTalentRank(talents, spellID, rank)
    local talentName = GetSpellInfo(spellID) or ("SpellID: " .. spellID)
    talents[strlower(talentName)] = rank
    talents[spellID] = rank
end

local function schedulePlayerInspectRetry()
    AA.After(PLAYER_RETRY_DELAY, inspectPlayer, PLAYER_RETRY_IDENTIFIER)
end

local function retrieveTalents(isPlayer)
    local configID
    if isPlayer then
        configID = C_ClassTalents.GetActiveConfigID()
        if not configID then
            AA.printDev("inspect: activeConfigID missing; talents empty.")
            AA.debug.inspect("Can't calculate player talents, activeConfigID not valid.")
            return {}
        end
    else
        configID = INSPECT_TRAIT_CONFIG_ID
        if not configID then
            AA.debug.inspect("Can't calculate unit talents. INSPECT_TRAIT_CONFIG_ID not valid.")
            return {}
        end
    end

    local talents = {}
    local configInfo = GetConfigInfo(configID)
    if not configInfo then
        AA.debug.inspect("Can't calculate talents. ConfigInfo not valid.")
        return talents
    end

    for _, treeID in ipairs(configInfo.treeIDs) do
        local nodes = GetTreeNodes(treeID)
        for __2, nodeID in ipairs(nodes) do
            local nodeInfo = GetNodeInfo(configID, nodeID)
            if nodeInfo and nodeInfo.activeRank and nodeInfo.activeRank > 0 and not (nodeInfo.subTreeID and nodeInfo.subTreeActive == false) then
                if nodeInfo.type == Enum.TraitNodeType.Tiered then
                    local remainingRanks = nodeInfo.activeRank
                    local completedRanks = 0

                    for __3, entryID in ipairs(nodeInfo.entryIDs) do
                        if remainingRanks <= 0 then
                            break
                        end

                        local entryInfo = GetEntryInfo(configID, entryID)
                        local entryRanks = entryInfo and math.min(remainingRanks, entryInfo.maxRanks) or 0

                        if entryRanks > 0 and entryInfo.definitionID then
                            local defInfo = GetDefinitionInfo(entryInfo.definitionID)
                            if defInfo and defInfo.spellID then
                                cacheTalentRank(talents, defInfo.spellID, completedRanks + entryRanks)
                            end
                        end

                        completedRanks = completedRanks + entryRanks
                        remainingRanks = remainingRanks - entryRanks
                    end

                    local entryID_2 = nodeInfo.activeEntry and nodeInfo.activeEntry.entryID
                    local entryInfo_2 = GetEntryInfo(configID, entryID_2)
                    if entryInfo_2 and entryInfo_2.definitionID then
                        local defInfo = GetDefinitionInfo(entryInfo_2.definitionID)
                        if defInfo and defInfo.spellID and not talents[defInfo.spellID] then
                            cacheTalentRank(talents, defInfo.spellID, nodeInfo.activeRank)
                        end
                    end
                else
                    local entryID = nodeInfo.activeEntry and nodeInfo.activeEntry.entryID
                    local entryInfo = GetEntryInfo(configID, entryID)
                    if entryInfo and entryInfo.definitionID then
                        local defInfo = GetDefinitionInfo(entryInfo.definitionID)
                        if defInfo and defInfo.spellID then
                            cacheTalentRank(talents, defInfo.spellID, nodeInfo.activeRank)
                        end
                    end
                end
            end
        end
    end

    return talents
end

local function retrievePvPTalents(isInspect, unit)
    local talents = {}
    if isInspect then
        for k = 1, 3 do
            local talentID = GetInspectSelectedPvpTalent(unit, k)
            if talentID and talentID > 0 then
                local _, pvpName, __2, __3, __4, spellID = GetPvpTalentInfoByID(talentID)
                if spellID then
                    talents[strlower(pvpName or (GetSpellInfo(spellID) or ""))] = 1
                    talents[spellID] = 1
                end
            end
        end
    else
        local pvpTalentIDs = GetAllSelectedPvpTalentIDs()
        if pvpTalentIDs then
            for i = 1, #pvpTalentIDs do
                local _, pvpName, __2, __3, __4, spellID = GetPvpTalentInfoByID(pvpTalentIDs[i])
                if spellID then
                    talents[strlower(pvpName or (GetSpellInfo(spellID) or ""))] = 1
                    talents[spellID] = 1
                end
            end
        end
    end
    return talents
end

-- DELIBERATE DEVIATION FROM THE VENDORED BODY (2026-08-17).
--
-- Both branches fed an unvalidated id straight into the API. GetInspectSpecialization
-- returns 0 -- or nothing at all -- until that unit's inspect data has actually
-- arrived, and GetSpecialization returns nil for a character with no spec chosen.
-- Passing either through raised, 3 times in the owner's BugSack:
--
--     inspect.lua:190: Usage: GetSpecializationInfoByID(specID[, sex])
--       inspect.lua:339 -> utils/combatlog.lua:226
--
-- It is a benign race -- the inspect simply had not landed yet -- but it throws
-- from the combat log path, so it fires during combat and buries real errors.
--
-- Returning nothing on an unresolved id matches what the API itself returns when
-- it fails, so every caller already handles this shape; the previous code only
-- differed in that it threw first.
local function retrieveSpecInfo(unit)
    local id, name, description, icon, role = nil, nil, nil, nil, nil
    -- *** LOCAL EDIT (taint) 2026-08-27. *** MEASURED live, 34x in one arena:
    -- "inspect.lua:210 attempt to compare local 'id' (a secret number value)".
    -- GetInspectSpecialization / GetSpecialization return a SECRET number under
    -- ForceTaint_Strong, and `id == 0` throws on it -- the exact secret-value
    -- rule (midnight-secret-taint): the COMPARISON throws, not the read. Launder
    -- with secretunwrap (a pass-through on a plain value, so it is safe
    -- unguarded) before every `== 0` and before the id is cached and compared
    -- elsewhere. AA.UnwrapNum is NOT usable here -- it is nil on the engine
    -- table, which is the `AA` a ported file receives; the globals are.
    -- Registered in docs/rotation-port-matrix.md so a re-port re-applies it.
    local function launder(v)
        if issecretvalue and issecretvalue(v) then
            local ok, u = pcall(secretunwrap, v)
            if ok then return u end
        end
        return v
    end
    if unit == AA.player then
        id = launder(GetSpecialization())
        if not id or id == 0 then
            return
        end
        id, name, description, icon, role = GetSpecializationInfo(id)
    else
        id = launder(GetInspectSpecialization(unit))
        -- 0 is the documented "not known yet" return, not a spec id.
        if not id or id == 0 then
            return
        end
        id, name, description, icon, role = GetSpecializationInfoByID(id)
    end
    return launder(id), name, description, icon, role
end

local function queueInspect(guid)
    if not guid then
        return
    end

    if #AA.fgroup > 5 then
        return
    end

    for _, queuedGUID in ipairs(inspectQueue) do
        if queuedGUID == guid then
            return
        end
    end

    if lastGUIDInspectTime[guid] and (AA.time - lastGUIDInspectTime[guid] < 10) then
        return
    end
    lastGUIDInspectTime[guid] = AA.time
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
        tableRemove(inspectQueue, 1)
    else
        if lastGUIDInspectTime[guid] and (AA.time - lastGUIDInspectTime[guid] > 10) then
            tableRemove(inspectQueue, 1)
        end
    end
end

local function inspectPlayer_2()
    local playerGUID = AA.player.guid or UnitGUID("player")
    if not playerGUID then
        AA.debug.inspect("Player GUID unavailable; skipping inspect refresh.")
        schedulePlayerInspectRetry()
        return
    end

    -- No talents exist under level 10, so there is nothing to wait for:
    -- PLAYER_LEVEL_UP re-runs this at 10 (owner, 2026-10-17). An unreadable
    -- level is NOT "under 10" -- it falls through to the normal retry.
    local level = UnitLevel("player")
    if type(level) == "number" and level < 10 then
        AA.CancelAfter(PLAYER_RETRY_IDENTIFIER)
        return
    end

    local traitTalents = retrieveTalents(true)
    if not next(traitTalents) then
        AA.debug.inspect("Player talents unavailable; scheduling retry.")
        schedulePlayerInspectRetry()
        return
    end

    local pvpTalents = retrievePvPTalents(false)

    for key, rank in pairs(pvpTalents) do
        traitTalents[key] = rank
    end

    local id, name, _, __2, role = retrieveSpecInfo(AA.player)
    AA.inspectCache[playerGUID] = { talents = traitTalents, specID = id, specName = name, role = role, updated = AA.time }

    AA.CancelAfter(PLAYER_RETRY_IDENTIFIER)

    queueInspect(playerGUID)
end
-- Fill the forward-declared local that schedulePlayerInspectRetry hands to
-- AA.After. It was never assigned, so the retry fired callback() on nil
-- (dependencies.lua:1931, retail 2026-10-17). tools/test_inspect_retry.lua.
inspectPlayer = inspectPlayer_2

AA.onTick(function()
    if (AA.time - lastQueueInspectTime) > 15 then
        if not AA.arena then
            for guid, data in pairs(AA.inspectCache) do
                if guid ~= AA.player.guid and AA.time - data.updated > 30 then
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
        local pvpRatings = {}

        local soloShuffleData = C_PaperDollInfo.GetInspectRatedSoloShuffleData()
        if soloShuffleData and soloShuffleData.rating > 0 then
            pvpRatings.solo_shuffle = {
                rating = soloShuffleData.rating,
                games_won = soloShuffleData.gamesWon or 0,
                games_played = soloShuffleData.gamesPlayed or 0,
                rounds_won = soloShuffleData.roundsWon or 0,
                rounds_played = soloShuffleData.roundsPlayed or 0
            }
        end

        local blitzData = C_PaperDollInfo.GetInspectRatedBGBlitzData()
        if blitzData and blitzData.rating > 0 then
            pvpRatings.rbg_blitz = {
                rating = blitzData.rating,
                games_won = blitzData.gamesWon or 0,
                games_played = blitzData.gamesPlayed or 0,
                rounds_won = blitzData.roundsWon or 0,
                rounds_played = blitzData.roundsPlayed or 0
            }
        end

        if AA.inspectCache[guid] then
            AA.inspectCache[guid].pvpRatings = pvpRatings
            AA.inspectCache[guid].updated = AA.time
        else
            AA.inspectCache[guid] = {
                pvpRatings = pvpRatings,
                updated = AA.time
            }
        end

        return
    end

    local unit = GetUnitRefByGUID(guid)
    if not unit then
        return
    end

    local traitTalents = retrieveTalents(false)
    local pvpTalents = retrievePvPTalents(true, unit)
    for key, rank in pairs(pvpTalents) do
        traitTalents[key] = rank
    end

    local id, name, _, __2, role = retrieveSpecInfo(unit)
    AA.inspectCache[guid] = { talents = traitTalents, specID = id, specName = name, role = role, updated = AA.time }
    AA.debug.inspect("Cached inspect info for: " .. UnitName(unit))
end, "INSPECT_READY")

inspectPlayer_2()
-- Deferred a second: UnitLevel can still answer the OLD level while
-- PLAYER_LEVEL_UP is firing, and the under-10 gate above would then skip the
-- very level-up that unlocks talents.
AA.onEvent(function() AA.After(1, inspectPlayer_2, PLAYER_RETRY_IDENTIFIER) end, "PLAYER_LEVEL_UP")
AA.onEvent(inspectPlayer_2, "PLAYER_TALENT_UPDATE")
AA.onEvent(inspectPlayer_2, "TRAIT_CONFIG_UPDATED")
AA.onEvent(inspectPlayer_2, "TRAIT_TREE_CHANGED")
AA.onEvent(inspectPlayer_2, "ARENA_PREP_OPPONENT_SPECIALIZATIONS")
AA.onEvent(inspectPlayer_2, "PLAYER_ENTERING_WORLD")
