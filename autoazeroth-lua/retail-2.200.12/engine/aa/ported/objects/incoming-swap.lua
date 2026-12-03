-- PORTED TO AA -- aa/ported/objects/incoming-swap.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/incoming-swap.lua.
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

local swapAbilities = {
    [AA.id.class.WARRIOR] = {
        { spellId = AA.id.spell.CHARGE, targeted = true },
        { spellId = AA.id.spell.HEROIC_LEAP },
    },
    [AA.id.class.ROGUE] = {
        { spellId = AA.id.spell.SHADOWSTEP, targeted = true },
        { spellId = AA.id.spell.GRAPPLING_HOOK, targeted = true },
    },
    [AA.id.class.DRUID] = {
        { spellId = AA.id.spell.WILD_CHARGE, targeted = true },
    },
    [AA.id.class.MONK] = {
        { spellId = AA.id.spell.CLASH, targeted = true },
        { spellId = AA.id.spell.TRANSCENDENCE_TRANSFER },
        { spellId = AA.id.spell.FLYING_SERPENT_KICK },
    },
    [AA.id.class.DEATH_KNIGHT] = {
        { spellId = AA.id.spell.DEATH_GRIP, targeted = true },
    },
    [AA.id.class.DEMON_HUNTER] = {
        { spellId = AA.id.spell.FEL_RUSH },
        { spellId = AA.id.spell.VENGEFUL_RETREAT },
        { spellId = AA.id.spell.THE_HUNT, targeted = true },
    },
    [AA.id.class.HUNTER] = {
        { spellId = AA.id.spell.HARPOON, targeted = true },
    },
}

local function checkSwapAbilityUsed(enemy, unit)
    local classAbilities = swapAbilities[enemy.class3]
    if not classAbilities then
        return false
    end

    for _, ability in ipairs(classAbilities) do
        return enemy.used(ability.spellId, ability.timeWindow or 3, ability.targeted and unit or nil)
    end

    return false
end

local function checkMeleeIncoming(enemy, unit)
    if not enemy.melee then
        return false
    end

    if not enemy.moving then
        return false
    end

    if not enemy.target.exists then
        return false
    end

    if not enemy.target.equals(unit) then
        return false
    end

    if enemy.dist > 15 then
        return false
    end

    if enemy.predictDistanceTo(unit, 3) > 10 then
        return false
    end

    return true
end

local function checkCasterPositioning(enemy, unit)
    if not enemy.ranged then
        return false
    end

    if not enemy.target.exists then
        return false
    end

    if not enemy.target.equals(unit) then
        return false
    end

    if not enemy.facing(unit) then
        return false
    end

    return true
end

local incomingSwap = function(unit)
    if not AA.arena then
        return 0
    end

    if unit.defensives().best > 0 then
        return 0
    end

    local friends = unit.friend and AA.fgroup or AA.enemies
    local enemies = unit.friend and AA.enemies or AA.fgroup

    local confidence = 0
    confidence = confidence + unit.attackers().total * 10

    friends.loop(function(friend)
        if friend.equals(unit) then
            return
        end

        local defensives = friend.defensives()
        if defensives.total - defensives.best > 0 then
            confidence = confidence + 20
        end

        if defensives.best > 0 then
            confidence = confidence + 50
        end
    end)

    enemies.loop(function(enemy)
        if enemy.healer then
            return
        end

        local abilityUsed = checkSwapAbilityUsed(enemy, unit)
        if abilityUsed then
            confidence = confidence + 50
        end

        if checkMeleeIncoming(enemy, unit) then
            confidence = confidence + 30
        end

        if checkCasterPositioning(enemy, unit) then
            confidence = confidence + 20
        end

        if enemy.cooldowns().total > 0 then
            confidence = confidence + 15
        end
    end)

    return confidence
end

local incomingSwapCache = AA.cch:new(10, incomingSwap)
AA.addObjectFunction("incomingSwap", incomingSwapCache)
