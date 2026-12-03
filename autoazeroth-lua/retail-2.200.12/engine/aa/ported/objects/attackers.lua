-- PORTED TO AA -- aa/ported/objects/attackers.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/attackers.lua.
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

local unlocker, AA = ...;

local type = type

local function resolveDamageThreshold(options)
    if not options or type(options) ~= "table" then
        return 8
    end

    local damageThreshold = options.damageThreshold
    if type(damageThreshold) ~= "number" then
        return 8
    end

    if damageThreshold < 0 then
        return 8
    end

    return damageThreshold
end

local function resolveDamageWindow(options)
    if not options or type(options) ~= "table" then
        return 5
    end

    local damageWindow = options.damageWindow
    if type(damageWindow) ~= "number" then
        return 5
    end

    -- In Lua, 0 is truthy; treat non-positive windows as "use default"
    if damageWindow <= 0 then
        return 5
    end

    return damageWindow
end

-- Core logic to determine if an attacker is attacking a unit
local function isAttackingUnit(attacker, unit, options)
    options = options or {}
    local damageThreshold = resolveDamageThreshold(options)
    local damageWindow = resolveDamageWindow(options)

    local isTargeting = unit.isUnit(attacker.target)

    -- Simple check for PvE or when __ATTACKERS is disabled
    if not AA.pvp then
        return isTargeting
    end

    -- PvP: More sophisticated checks
    local primaryTarget
    if options.ignoreDots then
        primaryTarget = attacker.mostDirectDamageDealtTo({
            damageWindow = damageWindow,
            damageThreshold = damageThreshold
        })
    else
        primaryTarget = attacker.mostDamageDealtTo({
            damageWindow = damageWindow,
            damageThreshold = damageThreshold
        })
    end

    local isPrimarilyDamaging = primaryTarget and unit.isUnit(primaryTarget)

    -- Case 1: Primary target with > threshold damage
    if isPrimarilyDamaging then
        return true
    end

    -- Case 2: No primary target but targeting
    if not primaryTarget and isTargeting then
        --AA.debug.offensive(string.format(
        --        "Attacker %s targeting %s, no primary damage target",
        --        attacker.name or "unknown",
        --        unit.name or "unknown"
        --))
        return true
    end

    -- Case 3: Primary target is someone else, check if still dealing significant damage
    if primaryTarget and not isPrimarilyDamaging and unit.hpa < 75 then
        local damageTaken = unit.directDamageTakenFrom(attacker, damageWindow)
        if damageTaken >= damageThreshold * 2 then
            --AA.debug.offensive(string.format(
            --        "Attacker %s primarily damaging %s, but also damaging %s (counting)",
            --        attacker.name or "unknown",
            --        primaryTarget.name or "unknown",
            --        unit.name or "unknown"
            --))
            return true
        end

        if isTargeting then
            local primaryDamageTaken = primaryTarget.directDamageTakenFrom(attacker, damageWindow)
            if primaryDamageTaken < damageThreshold then
                return true
            end

            --AA.debug.offensive(string.format(
            --        "Attacker %s primarily damaging %s, low damage to %s",
            --        attacker.name or "unknown",
            --        primaryTarget.name or "unknown",
            --        unit.name or "unknown"
            --))
            return false
        end
    end

    -- Case 4: Not targeting and not primary target
    return false
end

local attackers = function(unit, options)
    options = options or {}
    local shallow = options.shallow

    local result = {
        total = 0,
        melee = 0,
        ranged = 0,
        cds = 0,
        cds_big = 0,
        cds_small = 0,
        cdsRemains = 0,
        physical = { total = 0, cds = 0, cds_big = 0, cds_small = 0 },
        magic = { total = 0, cds = 0, cds_big = 0, cds_small = 0 },
        mixed = { total = 0, cds = 0, cds_big = 0, cds_small = 0 },
        spellIds = {},
    }

    local list
    if unit.friend then
        list = AA.enemies
    elseif unit.enemy then
        if options.dontCountSelf then
            list = AA.group
        else
            list = AA.fgroup
        end
    end

    if not list then
        return result
    end

    list.loop(function(attacker)
        if attacker.healer then
            return
        end

        if not isAttackingUnit(attacker, unit, options) then
            return
        end

        if not shallow then
            if not attacker.losOf(unit) then
                return
            end

            if not attacker.canAttack then
                return
            end
        end

        local dmgType = attacker.damageType or "mixed"
        if dmgType ~= "physical" and dmgType ~= "magic" and dmgType ~= "mixed" then
            dmgType = "mixed"
        end

        local inRange = false
        if attacker.melee then
            if shallow then
                if attacker.distanceTo(unit) < 30 then
                    result.total = result.total + 1
                    result.melee = result.melee + 1
                    result[dmgType].total = result[dmgType].total + 1
                    inRange = true
                end
            else
                if attacker.rooted and not attacker.meleeRangeOf(unit) then
                    return
                end

                local baseRange = (attacker.slowed or attacker.rooted) and 10 or 15
                if attacker.specID == AA.id.spec.SURVIVAL or attacker.class3 == AA.id.class.PALADIN then
                    baseRange = baseRange + 10
                end

                if attacker.predictDistanceTo(unit, AA.gcd) < baseRange then
                    result.total = result.total + 1
                    result.melee = result.melee + 1
                    result[dmgType].total = result[dmgType].total + 1
                    inRange = true
                end
            end
        elseif attacker.ranged and attacker.distanceTo(unit) <= 40 then
            result.total = result.total + 1
            result.ranged = result.ranged + 1
            result[dmgType].total = result[dmgType].total + 1
            inRange = true
        elseif not attacker.melee and not attacker.ranged then
            result.total = result.total + 1
            result[dmgType].total = result[dmgType].total + 1
            inRange = true
        end

        if inRange then
            local cooldowns = attacker.cooldowns()
            if cooldowns.total > 0 then
                result.cds = result.cds + 1
                result[dmgType].cds = result[dmgType].cds + 1

                local maxRemains = cooldowns.maxRemains
                if maxRemains and maxRemains > result.cdsRemains then
                    result.cdsRemains = maxRemains
                end

                if cooldowns.big > 0 then
                    result.cds_big = result.cds_big + 1
                    result[dmgType].cds_big = result[dmgType].cds_big + 1

                    for _, spellId in ipairs(cooldowns.spellIds.big) do
                        result.spellIds[#result.spellIds + 1] = spellId
                    end
                end

                if cooldowns.small > 0 then
                    result.cds_small = result.cds_small + 1
                    result[dmgType].cds_small = result[dmgType].cds_small + 1

                    for _, spellId in ipairs(cooldowns.spellIds.small) do
                        result.spellIds[#result.spellIds + 1] = spellId
                    end
                end
            end
        end
    end)

    return result
end

local function attackersKeyFunc(unit, options)
    local key = unit.guid or "unknown"
    if options and type(options) == "table" then
        if options.shallow then
            key = key .. "_shallow"
        end
        if options.dontCountSelf then
            key = key .. "_dcs"
        end
        if options.damageThreshold then
            key = key .. "_dt" .. options.damageThreshold
        end
        local damageWindow = options.damageWindow
        if type(damageWindow) == "number" and damageWindow > 0 then
            key = key .. "_dw" .. damageWindow
        end
        if options.ignoreDots then
            key = key .. "_nodots"
        end
    end
    return key
end

local attackersCache = AA.cch:new(3, attackers, attackersKeyFunc)
AA.addObjectFunction("attackers", attackersCache)

local function attacking(attacker, targetUnit, options)
    if not attacker or not attacker.exists or not targetUnit or not targetUnit.exists then
        return false
    end

    return isAttackingUnit(attacker, targetUnit, options)
end

local function attackingKeyFunc(attacker, targetUnit, options)
    local key = (attacker.guid or "unknown") .. "_" .. (targetUnit.guid or "unknown")
    if options and type(options) == "table" then
        if options.damageThreshold then
            key = key .. "_dt" .. options.damageThreshold
        end
        local damageWindow = options.damageWindow
        if type(damageWindow) == "number" and damageWindow > 0 then
            key = key .. "_dw" .. damageWindow
        end
        if options.ignoreDots then
            key = key .. "_nodots"
        end
    end
    return key
end

local attackingCache = AA.cch:new(3, attacking, attackingKeyFunc)
AA.addObjectFunction("attacking", attackingCache)
