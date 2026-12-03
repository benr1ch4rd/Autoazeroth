-- PORTED TO AA -- aa/ported/dep/attack.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/dep/attack.lua.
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

-- PROTECTED: StopAttack bare from engine (tainted) code is ADDON_ACTION_FORBIDDEN
-- and the swing keeps going while pcall reports ok. RAW function through
-- Host.Unlock (the Host is this module's first vararg); no Unlock = no call.
AA.StopAttack = function()
    local H = unlocker
    local unlock, stop = H and H.Unlock, H and H.StopAttack
    if type(unlock) ~= "function" or type(stop) ~= "function" then
        if AA.Log then AA.Log:Debug("Engine", "StopAttack refused: no Host.Unlock / Host.StopAttack") end
        return
    end
    pcall(unlock, stop)
end

AA.StartAttack = function()
    local target = AA.target
    if target.exists and target.enemy then
        AA.protected.StartAttack()
    end
end