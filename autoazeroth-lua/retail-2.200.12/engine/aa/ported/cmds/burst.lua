-- PORTED TO AA -- aa/ported/cmds/burst.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/cmds/burst.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...

AA.AddSlashCallback(function(arg)
    if arg:lower() ~= "burst" then
        return
    end

    AA.burst = true
    AA.alert(AA.colors.black .. "BURST MODE", 448934)

    C_Timer.After(5 * AA.gcd, function()
        AA.burst = false
    end)
end)
