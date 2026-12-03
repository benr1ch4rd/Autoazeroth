-- PORTED TO AA -- aa/ported/helpers/auto-target.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/helpers/auto-target.lua.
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

local unlocker, AA, ns = ...

local enemyHealer = AA.enemyHealer

local autoTargetOnCD = false
local autoTargetCD = 0.5
local lastTargetWasFriendly = false

local function setAutoTargetCD(cooldown)
    autoTargetOnCD = true
    AA.After(cooldown or autoTargetCD, function()
        autoTargetOnCD = false
    end, "auto_target_cd")
end

AA.AutoTarget = function()
    -- combat.target_cast_unit: the cast picks the target, or this would drag it
    -- back to an enemy after every heal.
    if AA.castTargetOn then
        return
    end

    local bestTarget = (AA.player.melee or AA.player.specID == 270 or AA.player.druidForm == "cat")
            and AA.bestEnemyMeleeTarget
            or AA.bestEnemyTarget

    if AA.target.friend and not lastTargetWasFriendly then
        lastTargetWasFriendly = true
        if AA.saved.misc_auto_target_pause_friendly then
            setAutoTargetCD(3)
            AA.alert("Auto-target paused for 3 seconds", 16572)
        end

        return
    elseif not AA.target.exists or not AA.target.friend then
        lastTargetWasFriendly = false
    end

    if autoTargetOnCD then
        if not AA.target.enemy then
            return
        end

        if not AA.target.bcc then
            return
        end
    end

    if not bestTarget or not bestTarget.exists then
        return
    end

    if AA.target.guid == bestTarget.guid then
        return
    end

    if AA.player.stealth then
        return
    end

    if AA.pve and AA.target.enemy and AA.target.exists then
        local prioEnemies = AA.GetList("priority_enemies")
        if bestTarget and prioEnemies[bestTarget.id] and not prioEnemies[AA.target.id] then
            setAutoTargetCD(1)
            bestTarget.setTarget()
            return
        end

        local targetTTD = AA.target.ttd
        local ttdThreshold = AA.saved.pve_ttd_threshold or 8
        if targetTTD and targetTTD > ttdThreshold then
            return
        end
    end

    if #AA.fgroup == 1 then
        return
    end

    setAutoTargetCD(1)
    bestTarget.setTarget()
end

AA.AutoFocus = function()
    if not AA.arena then
        return
    end

    if AA.EnemiesInStealth then
        return
    end

    if autoTargetOnCD then
        return
    end

    if enemyHealer.exists and not enemyHealer.isUnit(AA.target) then
        enemyHealer.setFocus()
        setAutoTargetCD(1)
        return
    end

    local leastAttackedEnemy = AA.enemies
                                    .filter(function(enemy)
        return not enemy.isUnit(AA.target) and (not enemyHealer.exists or not enemy.isUnit(enemyHealer))
    end)                            .priority(function(enemy)
        return 1000 - enemy.attackers().total
    end)

    if not leastAttackedEnemy then
        return
    end

    setAutoTargetCD(1)
    leastAttackedEnemy.setFocus()
end
