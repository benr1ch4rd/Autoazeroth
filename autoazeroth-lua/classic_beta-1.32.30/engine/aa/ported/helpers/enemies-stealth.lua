-- PORTED TO AA -- aa/ported/helpers/enemies-stealth.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/helpers/enemies-stealth.lua.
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

local function enemiesInStealth()
    if IsArenaSkirmish() then
        return false
    end

    return AA.arena and AA.ArenaTime < 30 and #AA.fgroup > #AA.enemies
end

AA.AddAttribute("EnemiesInStealth", enemiesInStealth)
AA.AddAttribute("enemiesInStealth", enemiesInStealth)
AA.AddAttribute("EnemiesStealth", enemiesInStealth)
AA.AddAttribute("enemiesStealth", enemiesInStealth)
