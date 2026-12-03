-- PORTED TO AA -- aa/ported/cmds/auto-queue.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/cmds/auto-queue.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...

if AA.tbc then
    return
end

local lastQueueAttempt = 0

AA.AddSlashCallback(function(arg)
    if arg:lower() ~= "autoqueue" then
        return
    end

    if AA.autoqueue then
        AA.alert({
            message = AA.colors.red .. "Auto Queue disabled!",
            texture = 129336,
            spam = true
        })
        AA.autoqueue = false
        return
    end

    AA.alert({
        message = AA.colors.green .. "Auto Queue enabled!",
        texture = 129336,
        spam = true
    })
    AA.autoqueue = true
end)

AA.onTick(function()
    if AA.pvp then
        return
    end

    if not AA.autoqueue then
        return
    end

    if AA.IsInQueue() then
        if AA.saved.auto_queue_accept then
            AA.AcceptQueue()
        end
        return
    end

    if AA.IsInTrainingGroundQueue() then
        AA.AcceptTrainingGroundQueue()
        return
    end

    local currentTime = AA.time
    if currentTime - lastQueueAttempt < 5 then
        return
    end

    local selectedQueues = AA.saved.auto_queue_types
    if selectedQueues and type(selectedQueues) == "table" then
        for queueType, enabled in pairs(selectedQueues) do
            if enabled then
                AA.Queue(tonumber(queueType) or queueType, true)
            end
        end
        lastQueueAttempt = currentTime
    end
end)
