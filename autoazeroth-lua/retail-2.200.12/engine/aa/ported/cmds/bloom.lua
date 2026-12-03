-- PORTED TO AA -- aa/ported/cmds/bloom.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/cmds/bloom.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...

AA.AddSlashCallback(function(arg)
    if arg:lower() ~= "bloom" then
        return
    end

    AA.bloom = true
    AA.alert(AA.colors.green .. "BLOOM MODE", 423717)

    C_Timer.After(3, function()
        AA.bloom = false
    end)
end)
