-- PORTED TO AA -- aa/ported/objects/attributes/damage-type.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/attributes/damage-type.lua.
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

--
-- Damage school attributes.

local unlocker, AA, ns = ...

local damageMapping = {
    [AA.id.spec.BLOOD] = "mixed",
    [AA.id.spec.FROST_DK] = "mixed",
    [AA.id.spec.UNHOLY] = "mixed",

    [AA.id.spec.HAVOC] = "mixed",
    [AA.id.spec.VENGEANCE] = "mixed",
    [AA.id.spec.DEVOURER] = "magic",

    [AA.id.spec.BALANCE] = "magic",
    [AA.id.spec.FERAL] = "physical",
    [AA.id.spec.GUARDIAN] = "physical",
    [AA.id.spec.RESTORATION_DRUID] = "mixed",

    [AA.id.spec.DEVASTATION] = "magic",
    [AA.id.spec.PRESERVATION] = "magic",
    [AA.id.spec.AUGMENTATION] = "magic",

    [AA.id.spec.BEAST_MASTERY] = "physical",
    [AA.id.spec.MARKSMANSHIP] = "physical",
    [AA.id.spec.SURVIVAL] = "magic",

    [AA.id.spec.ARCANE] = "magic",
    [AA.id.spec.FIRE] = "magic",
    [AA.id.spec.FROST_MAGE] = "magic",

    [AA.id.spec.BREWMASTER] = "mixed",
    [AA.id.spec.MISTWEAVER] = "mixed",
    [AA.id.spec.WINDWALKER] = "physical",

    [AA.id.spec.HOLY_PALADIN] = "mixed",
    [AA.id.spec.PROTECTION_PALADIN] = "mixed",
    [AA.id.spec.RETRIBUTION] = "mixed",

    [AA.id.spec.DISCIPLINE] = "magic",
    [AA.id.spec.HOLY_PRIEST] = "magic",
    [AA.id.spec.SHADOW] = "magic",

    [AA.id.spec.ASSASSINATION] = "mixed",
    [AA.id.spec.OUTLAW] = "physical",
    [AA.id.spec.SUBTLETY] = "mixed",

    [AA.id.spec.ELEMENTAL] = "magic",
    [AA.id.spec.ENHANCEMENT] = "mixed",
    [AA.id.spec.RESTORATION_SHAMAN] = "magic",

    [AA.id.spec.AFFLICTION] = "magic",
    [AA.id.spec.DEMONOLOGY] = "magic",
    [AA.id.spec.DESTRUCTION] = "magic",

    [AA.id.spec.ARMS] = "physical",
    [AA.id.spec.FURY] = "physical",
    [AA.id.spec.PROTECTION_WARRIOR] = "physical",
}

local function getDamageType(unit)
    if not unit.player then
        return "mixed"
    end

    return damageMapping[unit.specID] or "mixed"
end

AA.addObjectAttribute("damageType", getDamageType)
