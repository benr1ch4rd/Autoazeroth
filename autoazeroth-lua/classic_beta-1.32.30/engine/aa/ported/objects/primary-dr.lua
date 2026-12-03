-- PORTED TO AA -- aa/ported/objects/primary-dr.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/primary-dr.lua.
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

local classPrimaryDR = {
    [AA.id.class.WARRIOR] = "stunDR",
    [AA.id.class.PALADIN] = "stunDR",
    [AA.id.class.HUNTER] = "incapacitateDR",
    [AA.id.class.ROGUE] = "stunDR",
    [AA.id.class.PRIEST] = "fearDR",
    [AA.id.class.SHAMAN] = "incapacitateDR",
    [AA.id.class.MAGE] = "polyDR",
    [AA.id.class.WARLOCK] = "fearDR",
    [AA.id.class.MONK] = "incapacitateDR",
    [AA.id.class.DRUID] = "cycloneDR",
    [AA.id.class.DEATH_KNIGHT] = "stunDR",
    [AA.id.class.DEMON_HUNTER] = "stunDR",
    [AA.id.class.EVOKER] = "disorientDR",
}

local isPrimaryDRed = function(unit)
    if not unit or not unit.exists then
        return false
    end

    local list = unit.friend and AA.enemies or AA.fgroup
    return list.find(function(enemyOfUnit)
        local drType = classPrimaryDR[enemyOfUnit.class3]
        if not drType then
            return false
        end

        return unit[drType] and unit[drType] ~= 1
    end) and true or false
end

AA.addObjectFunction("isPrimaryDRed", isPrimaryDRed)
AA.addObjectFunction("isMainDRed", isPrimaryDRed)