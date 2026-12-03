-- PORTED TO AA -- aa/ported/objects/attributes/can-attack.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/attributes/can-attack.lua.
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

local function canAttack(unit)
    if not unit.player then
        return true
    end

    if unit.mounted then
        return
    end

    if unit.cc then
        return
    end

    if unit.class3 == AA.id.class.HUNTER and unit.buffFrom({ AA.id.spell.ASPECT_OF_THE_TURTLE, AA.id.spell.ASPECT_OF_THE_TURTLE_2 }) then
        return
    end

    if unit.class3 == AA.id.class.DEMON_HUNTER and unit.buff(AA.id.spell.NETHERWALK) then
        return
    end

    if unit.class3 == AA.id.class.SHAMAN and unit.buff(AA.id.spell.BURROW) then
        return
    end

    if unit.class3 == AA.id.class.PRIEST and unit.buff(AA.id.spell.DISPERSION) then
        return
    end

    if unit.class3 == AA.id.class.MAGE and unit.buff(AA.id.spell.ICE_BLOCK) then
        return
    end

    if unit.damageType == "physical"
            and unit.disarmed
            and not unit.immuneDisarm
    then
        return
    end

    if unit.damageType == "magic"
            and unit.silenced
    then
        return
    end

    return true
end

local canAttackCache = AA.cch:new(3, canAttack)
AA.addObjectAttribute("canAttack", canAttackCache)