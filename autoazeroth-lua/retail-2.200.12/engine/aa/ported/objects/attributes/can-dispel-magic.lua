-- PORTED TO AA -- aa/ported/objects/attributes/can-dispel-magic.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/attributes/can-dispel-magic.lua.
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

local huge = math.huge
local max = math.max

local dispels = {
    [AA.id.class.PRIEST] = AA.id.spell.PURIFY,
    [AA.id.class.DRUID] = AA.id.spell.NATURES_CURE,
    [AA.id.class.SHAMAN] = AA.id.spell.PURIFY_SPIRIT,
    [AA.id.class.PALADIN] = AA.id.spell.CLEANSE,
    [AA.id.class.EVOKER] = AA.id.spell.NATURALIZE,
    [AA.id.class.MONK] = AA.id.spell.DETOX,
}

local function canDispelMagic(unit)
    if not unit then
        return false
    end

    if unit.dead
            or not unit.player
            or not unit.healer
            or unit.cc then
        return false
    end

    local dispel = dispels[unit.class3]
    if not dispel then
        return false
    end

    if unit.cooldown(dispel) > AA.gcd then
        return false
    end

    return true
end
local canDispelMagicCache = AA.cch:new(3, canDispelMagic)
AA.addObjectAttribute("canDispelMagic", canDispelMagicCache)

local function timeToDispelMagic(unit)
    if not unit then
        return huge
    end

    if unit.dead
            or not unit.player
            or not unit.healer then
        return huge
    end

    local dispel = dispels[unit.class3]
    if not dispel then
        return huge
    end

    return max(unit.cooldown(dispel), unit.ccRemains)
end
local timeToDispelMagicCache = AA.cch:new(3, timeToDispelMagic)
AA.addObjectAttribute("timeToDispelMagic", timeToDispelMagicCache)