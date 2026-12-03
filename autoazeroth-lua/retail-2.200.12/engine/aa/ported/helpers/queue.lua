-- PORTED TO AA -- aa/ported/helpers/queue.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/helpers/queue.lua.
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

local queueCounter = 0
local lastQueueReset = 0
local pvpFrameInitialized = false
local confirmingRoles = false

local function confirmRoles()
    if confirmingRoles then
        return
    end

    if not AA.arenabot and not AA.bgbot and not AA.autoqueue then
        return
    end

    confirmingRoles = true

    local tank = AA.player.tank or false
    local healer = AA.player.healer or false
    local dps = not tank and not healer

    SetPVPRoles(tank, healer, dps)

    confirmingRoles = false
end

AA.onEvent(confirmRoles, "PVP_ROLE_UPDATE")

if LFDRoleCheckPopupAcceptButton then
    AA.onEvent(function()
        if not AA.arenabot and not AA.bgbot and not AA.autoqueue then
            return
        end

        AA.protected.Click(LFDRoleCheckPopupAcceptButton)
    end, "LFG_ROLE_CHECK_SHOW")
end

local function _Queue(queueID)
    if not AA.retail and not pvpFrameInitialized then
        TogglePVPFrame()
        AA.After(0.1, function()
            TogglePVPFrame()
            pvpFrameInitialized = true
            _Queue(queueID)
        end)
        return
    end

    if queueID == "skirmish" and AA.player.debuff(158263) then
        return
    end

    if queueID == "arena" or queueID == "2v2" or queueID == "3v3" then
        AA.protected.JoinArena()
        return
    elseif queueID == "skirmish" then
        AA.protected.JoinSkirmish(4)
        return
    elseif queueID == "shuffle" then
        AA.protected.JoinRatedSoloShuffle()
        return
    elseif queueID == "ratedbg" then
        AA.protected.JoinRatedBattlefield()
        return
    elseif queueID == "blitz" then
        AA.protected.JoinRatedBGBlitz()
        return
    elseif queueID == "randomtraining" then
        AA.protected.JoinRandomTrainingGround()
        return
    end

    if AA.player.debuff(26013) then
        return
    end

    local numericQueueID = tonumber(queueID) or queueID

    if not AA.retail then
        if HonorQueueFrame then
            HonorQueueFrame_SetType("specific")
        end

        AA.After(0.1, function()
            local bgIndex = nil

            for i = 1, GetNumBattlegroundTypes() do
                local _, __2, __3, __4, battlegroundID = GetBattlegroundInfo(i)

                if battlegroundID == numericQueueID then
                    bgIndex = i
                    break
                end
            end

            if not bgIndex then
                return
            end

            if HonorQueueFrame and HonorQueueFrame.SpecificFrame then
                HonorQueueFrame.SpecificFrame.selectionID = bgIndex

                C_PvP.SetSelectedBattlefieldByIndex(bgIndex)

                if RequestBattlegroundInstanceInfo then
                    RequestBattlegroundInstanceInfo(bgIndex)
                end

                if HonorQueueFrameSpecificList_Update then
                    HonorQueueFrameSpecificList_Update()
                end

                AA.After(0.2, function()
                    local isParty = false
                    AA.protected.JoinBattlefield(numericQueueID, isParty)
                end)
            end
        end)
    else
        AA.protected.JoinBattlefield(numericQueueID)
    end
end

AA.Queue = function(queueID, useDelay)
    if not useDelay then
        _Queue(queueID)
        return
    end

    local currentTime = AA.time

    if currentTime - lastQueueReset > 2 then
        queueCounter = 0
        lastQueueReset = currentTime
    end

    local delay = queueCounter
    queueCounter = queueCounter + 1

    if delay > 0 then
        AA.After(delay, function()
            _Queue(queueID)
        end)
    else
        _Queue(queueID)
    end
end

AA.AcceptQueue = function()
    AA.protected.AcceptQueue()
end

AA.AcceptTrainingGroundQueue = function()
    local queuePopped = GetLFGProposal()
    if queuePopped == true then
        -- Only accept queue when queue confirmation popped
        AA.protected.AcceptProposal()
    end
end

AA.IsInQueue = function()
    for i = 1, GetMaxBattlefieldID() do
        local status = GetBattlefieldStatus(i)
        if status == "queued" or status == "confirm" then
            return true
        end
    end

    return false
end

AA.IsInTrainingGroundQueue = function()
    local inQueue = GetLFGQueueStats(LE_LFG_CATEGORY_BATTLEFIELD)
    local queuePopped = GetLFGProposal()
    return (inQueue == true) or (queuePopped == true)
end
