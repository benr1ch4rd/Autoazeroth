-- PORTED TO AA -- aa/ported/helpers/cc-target.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/helpers/cc-target.lua.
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

local function ccTarget()
    local ccTargetSetting = AA.Setting("general_cc_target", "auto")
    
    if ccTargetSetting == "healer" and AA.enemyHealer.exists then
        return AA.enemyHealer
    end

    if ccTargetSetting == "focus" and AA.focus.exists then
        return AA.focus
    end

    if ccTargetSetting == "arena1" and AA.arena1.exists then
        return AA.arena1
    end

    if ccTargetSetting == "arena2" and AA.arena2.exists then
        return AA.arena2
    end

    if ccTargetSetting == "arena3" and AA.arena3.exists then
        return AA.arena3
    end

    if ccTargetSetting == "arena4" and AA.arena4.exists then
        return AA.arena4
    end

    if ccTargetSetting == "arena5" and AA.arena5.exists then
        return AA.arena5
    end

    if AA.arena and #AA.fgroup == 3 and AA.enemyHealer.exists then
        local att = AA.enemyHealer.attackers()
        if att.melee <= 0 and att.cds <= 0 and att.total <= 1 then
            return AA.enemyHealer
        end
    end

    if AA.arena and #AA.fgroup == 2 and AA.player.healer then
        local scoreEnemy = AA.enemies.score(function(enemy)
            local att = enemy.attackers({ shallow = true }).total
            local score = 100
            score = score - att
            score = score - (enemy.isUnit(AA.target) and 1 or 0)
            return score
        end)

        if scoreEnemy then
            return scoreEnemy
        end
    end

    if AA.focus.exists
            and AA.focus.enemy
            and not AA.focus.dead then
        return AA.focus
    end

    return AA.enemyHealer
end

AA.AddAttribute("CcTarget", ccTarget)
AA.AddAttribute("ccTarget", ccTarget)
