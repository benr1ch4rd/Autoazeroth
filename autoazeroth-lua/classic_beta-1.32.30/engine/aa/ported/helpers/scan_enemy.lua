-- PORTED TO AA -- aa/ported/helpers/scan_enemy.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/helpers/scan_enemy.lua.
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

local next = next

local targetedTotem = false
local targetGUIDBeforeTotem

local init = function()
    AA.enemy = AA.enemy or {}
    AA.enemy.bursting = 0
end

local handleTotemStomping = function()
    if not AA.pvp or not AA.Setting("misc_stomp_totems_aa", false) then
        return
    end

    local target = AA.target
    if target.enemy
            and target.player
            and target.hpa <= 50 then
        return
    end

    local totemToStomp
    local baseDelay = AA.Setting("misc_stomp_uptime_delay", 0.6)
    local stompDelay = AA.delay(baseDelay - 0.1, baseDelay + 0.1).now
    local lowHPOnly = AA.Setting("misc_stomp_totems_aa_low_hp_only", false)
    local lowHPThreshold = AA.tbc and 1000 or 4000

    AA.totems.stomp(function(totem, uptime)
        if uptime < stompDelay then
            return
        end

        if not totem.meleeRange then
            return
        end

        if not totem.playerFacing then
            return
        end

        if lowHPOnly and totem.health > lowHPThreshold then
            return
        end

        if not totemToStomp or totem.health < totemToStomp.health then
            totemToStomp = totem
        end
    end)

    if totemToStomp and target.guid ~= totemToStomp.guid then
        AA.alert("Targeting " .. totemToStomp.name .. " to stomp with AA!", 6603)

        targetedTotem = true
        targetGUIDBeforeTotem = target.guid

        totemToStomp.setTarget()
        AA.StartAttack()
    end
end

init()
AA.onTick(function()
    if targetedTotem then
        if not AA.target.exists
                or AA.target.dead
                or not AA.target.meleeRange
                or not AA.target.playerFacing then

            local targetBeforeTotem = AA.GetObjectWithGUID(targetGUIDBeforeTotem)
            if targetBeforeTotem.exists and targetBeforeTotem.player and targetBeforeTotem.dist < 15 then
                targetBeforeTotem.setTarget()
            elseif AA.bestEnemyMeleeTarget then
                AA.bestEnemyMeleeTarget.setTarget()
            elseif AA.bestEnemyTarget then
                AA.bestEnemyTarget.setTarget()
            end

            targetedTotem = false
        end

        if AA.target.exists and AA.target.player then
            targetedTotem = false
        end
    end

    init()

    if not next(AA.enemies) then
        return
    end

    if AA.player.melee
            or AA.player.tank
            or AA.player.druidForm == "bear"
            or AA.player.druidForm == "cat"
            or AA.player.specID == 270
    then
        handleTotemStomping()
    end
end, true)
