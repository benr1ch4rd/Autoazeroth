-- PORTED TO AA -- aa/ported/objects/attributes/ms-buff.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/attributes/ms-buff.lua.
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

local movementSpeedBuffs = {
    AA.id.spell.ANGELIC_FEATHER_BUFF,
    AA.id.spell.BLAZE_OF_LIGHT,
    AA.id.spell.BODY_AND_SOUL,
    AA.id.spell.SPRINT,
    AA.id.spell.DASH,
    AA.id.spell.ASPECT_OF_THE_CHEETAH,
    AA.id.spell.STAMPEDING_ROAR,
    AA.id.spell.STAMPEDING_ROAR_BUFF,
    AA.id.spell.STAMPEDING_ROAR_1,
    AA.id.spell.STAMPEDING_ROAR_2,
    AA.id.spell.STAMPEDING_ROAR_3,
    AA.id.spell.TIGERS_LUST,
    137452 -- Displacer Beast Buff
}

AA.registerDynamicCache("movementSpeed", movementSpeedBuffs, {})
local msBuff = AA.cch:new(3, function(unit)
    if not unit.player then
        return false
    end
    return AA.getDynamicCached(unit, "movementSpeed", false)
end)

local msBuffRemains = AA.cch:new(3, function(unit)
    if not unit.player then
        return 0
    end
    return AA.getDynamicRemains(unit, "movementSpeed", false)
end)

AA.addObjectAttribute("msBuff", msBuff)
AA.addObjectAttribute("msBuffRemains", msBuffRemains)