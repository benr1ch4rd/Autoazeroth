-- PORTED TO AA -- aa/ported/helpers/power-up.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/helpers/power-up.lua.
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

local burstPriority = {
    [AA.id.class.SHAMAN] = {
        default = 3,
        [AA.id.spec.ENHANCEMENT] = 1,
        [AA.id.spec.ELEMENTAL] = 15,
        [AA.id.spec.RESTORATION_SHAMAN] = 36
    },
    [AA.id.class.HUNTER] = {
        default = 5,
        [AA.id.spec.SURVIVAL] = 2,
        [AA.id.spec.BEAST_MASTERY] = 5,
        [AA.id.spec.MARKSMANSHIP] = 18
    },
    [AA.id.class.DEATH_KNIGHT] = {
        default = 5,
        [AA.id.spec.UNHOLY] = 3,
        [AA.id.spec.FROST_DK] = 6,
        [AA.id.spec.BLOOD] = 29
    },
    [AA.id.class.MONK] = {
        default = 6,
        [AA.id.spec.WINDWALKER] = 4,
        [AA.id.spec.BREWMASTER] = 31,
        [AA.id.spec.MISTWEAVER] = 36
    },
    [AA.id.class.DRUID] = {
        default = 10,
        [AA.id.spec.FERAL] = 7,
        [AA.id.spec.BALANCE] = 16,
        [AA.id.spec.GUARDIAN] = 23,
        [AA.id.spec.RESTORATION_DRUID] = 36
    },
    [AA.id.class.WARLOCK] = {
        default = 9,
        [AA.id.spec.AFFLICTION] = 8,
        [AA.id.spec.DEMONOLOGY] = 9,
        [AA.id.spec.DESTRUCTION] = 14
    },
    [AA.id.class.WARRIOR] = {
        default = 15,
        [AA.id.spec.ARMS] = 10,
        [AA.id.spec.FURY] = 22,
        [AA.id.spec.PROTECTION_WARRIOR] = 27
    },
    [AA.id.class.MAGE] = {
        default = 14,
        [AA.id.spec.ARCANE] = 11,
        [AA.id.spec.FIRE] = 20,
        [AA.id.spec.FROST_MAGE] = 21
    },
    [AA.id.class.EVOKER] = {
        default = 13,
        [AA.id.spec.DEVASTATION] = 12,
        [AA.id.spec.AUGMENTATION] = 35,
        [AA.id.spec.PRESERVATION] = 36
    },
    [AA.id.class.ROGUE] = {
        default = 17,
        [AA.id.spec.ASSASSINATION] = 13,
        [AA.id.spec.SUBTLETY] = 25,
        [AA.id.spec.OUTLAW] = 28
    },
    [AA.id.class.PALADIN] = {
        default = 18,
        [AA.id.spec.RETRIBUTION] = 17,
        [AA.id.spec.PROTECTION_PALADIN] = 19,
        [AA.id.spec.HOLY_PALADIN] = 36
    },
    [AA.id.class.DEMON_HUNTER] = {
        default = 25,
        [AA.id.spec.HAVOC] = 24,
        [AA.id.spec.VENGEANCE] = 26,
        [AA.id.spec.DEVOURER] = 23
    },
    [AA.id.class.PRIEST] = {
        default = 32,
        [AA.id.spec.SHADOW] = 30,
        [AA.id.spec.HOLY_PRIEST] = 36,
        [AA.id.spec.DISCIPLINE] = 36
    }
}

local function getPriority(friend)
    local class = friend.class3
    local spec = friend.specID
    if burstPriority[class] and burstPriority[class][spec] then
        return burstPriority[class][spec]
    end
    return burstPriority[class] and burstPriority[class].default or nil
end

AA.bestPowerUpFriend = function()
    local bestPowerUpFriend = AA.player

    AA.group.loop(function(friend)
        if friend.dead then
            return
        end

        if not AA.arena then
            if friend.dist > AA.player.range() then
                return
            end

            if not friend.combat then
                return
            end

            if #AA.fgroup > 2 then
                if (friend.role == "tank" or friend.healer) then
                    return
                end
            end
        else
            if #AA.fgroup > 2 then
                if (friend.role == "tank" or friend.healer) then
                    return
                end
            end
        end

        if friend.immuneHealing then
            return
        end

        local prio = getPriority(friend)
        if not prio then
            return
        end

        if not bestPowerUpFriend then
            bestPowerUpFriend = friend
            return
        end

        local bestPowerUpFriendPrio = getPriority(bestPowerUpFriend)

        if prio < bestPowerUpFriendPrio then
            bestPowerUpFriend = friend
            return
        end

        local total_bbf = bestPowerUpFriend.cooldowns().total
        local total = friend.cooldowns().total

        if prio == bestPowerUpFriendPrio and total > total_bbf then
            bestPowerUpFriend = friend
        end
    end)

    return bestPowerUpFriend
end
AA.BestPowerUpFriend = AA.bestPowerUpFriend

AA.bestBurstingFriend = function()
    local bestBurstingFriend

    if not AA.fgroup.bursting() then
        return
    end

    AA.group.loop(function(friend)
        if friend.dead
                or not friend.combat
                or friend.dist > AA.player.range()
                or not friend.canAttack
                or friend.immuneHealing
        then
            return
        end

        if not AA.arena then
            if #AA.fgroup > 2 then
                if (friend.tank or friend.healer) then
                    return
                end

                if friend.specID == AA.id.spec.AUGMENTATION then
                    return
                end
            end
        else
            if #AA.fgroup > 2 then
                if (friend.tank or friend.healer) then
                    return
                end

                if friend.specID == AA.id.spec.AUGMENTATION then
                    return
                end
            end
        end

        local cds = friend.cooldowns()
        if cds.total == 0 then
            return
        end

        if not AA.arena and cds.big == 0 then
            return
        end

        local prio = getPriority(friend)
        if not prio then
            return
        end

        if not bestBurstingFriend then
            bestBurstingFriend = friend
            return
        end

        local bestBurstingFriendPrio = getPriority(bestBurstingFriend)

        if prio < bestBurstingFriendPrio then
            bestBurstingFriend = friend
        end
    end)

    return bestBurstingFriend
end
AA.BestBurstingFriend = AA.bestBurstingFriend