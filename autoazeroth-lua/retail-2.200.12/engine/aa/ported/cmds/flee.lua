-- PORTED TO AA -- aa/ported/cmds/flee.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/cmds/flee.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA, ns = ...

AA.AddSlashCallback(function(arg)
    if arg:lower() ~= "flee" then
        return
    end

    if AA.flee then
        AA.alert({
            message = AA.colors.red .. "Flee mode disabled!.",
            texture = 102417,
            spam = true
        })
        AA.flee = false
        return
    end

    AA.alert({
        message = AA.colors.green .. "Flee mode enabled!.",
        texture = 102417,
        spam = true
    })
    AA.flee = true
end)

AA.onTick(function()
    if AA.flee then
        AA.alert(AA.colors.blue .. "Flee Mode!", 102417)
    end
end)