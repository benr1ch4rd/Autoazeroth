-- PORTED TO AA -- aa/ported/cmds/toggle.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/cmds/toggle.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...

AA.AddSlashCallback(function(arg)
    if arg:lower() ~= "toggle" then
        return
    end

    if not AA._routine_loaded then
        return
    end

    AA.enabled = not AA.enabled

    if AA.enabled then
        AA.alert({
            message = AA.colors.black .. "rotation enabled",
            texture = AA.retail and 274281 or 40446,
            spam = true
        })
        AA.print(AA.colors.black .. "enabled|r")
    else
        AA.alert({
            message = AA.colors.white .. "rotation disabled",
            texture = AA.retail and 274283 or 33340,
            spam = true
        })
        AA.print(AA.colors.white .. "disabled")
    end

    AA.noSpecPrint = nil
end)

AA.AddSlashCallback(function(arg)
    if arg:lower() ~= "on" then
        return
    end

    if not AA._routine_loaded then
        return
    end

    AA.enabled = true

    AA.alert({
        message = AA.colors.black .. "rotation enabled",
        texture = AA.retail and 274281 or 40446,
        spam = true
    })
    AA.print(AA.colors.black .. "enabled|r")

    AA.noSpecPrint = nil
end)

AA.AddSlashCallback(function(arg)
    if arg:lower() ~= "off" then
        return
    end

    if not AA._routine_loaded then
        return
    end

    AA.enabled = false
    AA.alert({
        message = AA.colors.white .. "rotation disabled",
        texture = AA.retail and 274283 or 33340,
        spam = true
    })
    AA.print(AA.colors.white .. "disabled")
    AA.noSpecPrint = nil
end)
