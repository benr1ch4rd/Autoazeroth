-- PORTED TO AA -- aa/ported/objects/in-aoe-damage.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/in-aoe-damage.lua.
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

-- Combined list of all dangerous AoE objects (triggers and units)
local dangerousAoEObjects = {
    -- Triggers
    [AA.id.trigger.FROZEN_ORB] = {
        radius = 15
    },
    [AA.id.trigger.CONSECRATION] = {
        radius = 8
    },
    [AA.id.trigger.CONSECRATION_2] = {
        radius = 8
    },
    [AA.id.trigger.BLIZZARD] = {
        radius = 8
    },
    [AA.id.trigger.DEATH_AND_DECAY] = {
        radius = 8
    },
    [AA.id.trigger.CHAMPION_SPEAR] = {
        radius = 5
    },
    -- Units
    [45322] = {
        radius = 10,
        name = "Frozen Orb"
    },
}

local buffs = {
    [AA.id.spell.BLADESTORM_1] = {
        radius = 8
    },
    [AA.id.spell.BLADESTORM_2] = {
        radius = 8
    },
    [AA.id.spell.BLADESTORM_3] = {
        radius = 8
    },
    [AA.id.spell.BLADESTORM_4] = {
        radius = 8
    },
    [AA.id.spell.BLADESTORM_5] = {
        radius = 8
    },
    [AA.id.spell.DEEP_BREATH_BUFF] = {
        radius = 5
    },
    [AA.id.spell.DEEP_BREATH] = {
        radius = 5
    },
    [AA.id.spell.BREATH_OF_EONS] = {
        radius = 5
    },
    [AA.id.spell.ABOMINATION_LIMB_1] = {
        radius = 8
    },
    [AA.id.spell.ABOMINATION_LIMB_2] = {
        radius = 8
    },
    [AA.id.spell.REMORSELESS_WINTER] = {
        radius = 8
    },
}

local channels = {
    [AA.id.spell.FISTS_OF_FURY] = {
        radius = 8
    },
    [AA.id.spell.SPINNING_CRANE_KICK] = {
        radius = 8
    },
    [AA.id.spell.SHIFTING_POWER] = {
        radius = 18
    },
    [AA.id.spell.CELESTIAL_CONDUIT] = {
        radius = 15
    },
}

local function checkDangerousAoE(unit, blacklist)
    local everything = AA.triggers.plus(AA.units).plus(AA.dynamicObjects)
    local foundAoE = everything.find(function(obj)
        local objId = obj.id
        local aoeInfo = dangerousAoEObjects[objId]
        if not aoeInfo then
            return
        end

        if blacklist and blacklist[objId] then
            return
        end

        if obj.creator and obj.creator.exists then
            if unit.friend and obj.creator.friend then
                return
            end
            if unit.enemy and not obj.creator.friend then
                return
            end
        else
            if unit.friend and obj.friend then
                return
            end
            if unit.enemy and obj.enemy then
                return
            end
        end

        if unit.distanceTo(obj) > aoeInfo.radius + 3 then
            return
        end

        return true
    end)

    return foundAoE ~= nil
end

local function checkEnemyBuffAoE(unit, blacklist)
    local collection = unit.friend and AA.enemies or AA.group

    local foundAoE = collection.find(function(target)
        if unit.distanceTo(target) > 11 then
            return
        end

        for buffId, buffInfo in pairs(buffs) do
            if not (blacklist and blacklist[buffId]) then
                if unit.distanceTo(target) <= buffInfo.radius + 3 then
                    if target.buff(buffId) then
                        return true
                    end
                end
            end
        end
    end)

    return foundAoE ~= nil
end

local function checkEnemyChannelAoE(unit, blacklist)
    local collection = unit.friend and AA.enemies or AA.group

    local foundAoE = collection.find(function(target)
        local channelID = target.channelID
        if not channelID then
            return
        end

        if blacklist and blacklist[channelID] then
            return
        end

        local channelInfo = channels[channelID]
        if not channelInfo then
            return
        end

        if unit.distanceTo(target) > channelInfo.radius + 3 then
            return
        end

        return true
    end)

    return foundAoE ~= nil
end

local function inAoEDamage(unit, options)
    if not unit or not unit.exists then
        return false
    end

    options = options or {}

    local blacklist
    if options.blacklist then
        blacklist = {}
        for _, id in ipairs(options.blacklist) do
            blacklist[id] = true
        end
    end

    if checkDangerousAoE(unit, blacklist) then
        return true
    end

    if checkEnemyBuffAoE(unit, blacklist) then
        return true
    end

    if checkEnemyChannelAoE(unit, blacklist) then
        return true
    end

    return false
end

local inAoEDamageCache = AA.cch:new(5, inAoEDamage)
AA.addObjectFunction("inAoEDamage", inAoEDamageCache)

