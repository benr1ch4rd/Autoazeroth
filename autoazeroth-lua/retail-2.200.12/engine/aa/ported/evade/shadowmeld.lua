-- PORTED TO AA -- aa/ported/evade/shadowmeld.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/evade/shadowmeld.lua.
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

local pve_debuffs = {
    AA.id.spell.DRAIN_FLUIDS,

    AA.id.spell.MORBID_FIXATION_DEBUFF_1,
    AA.id.spell.MORBID_FIXATION_DEBUFF_2,

    AA.id.spell.HARVEST_ESSENCE_DEBUFF,
    AA.id.spell.OVERGROWTH_DEBUFF,

    AA.id.spell.AZERITE_CHARGE_TARGETED_DEBUFF,

    AA.id.spell.ROCK_SPIKE_TARGETED_DEBUFF,

    AA.id.spell.EXPLOSIVE_LEAP,
    AA.id.spell.HOMMING_MISSILE_TARGETED,
    AA.id.spell.AZERITE_CATALYST,
    AA.id.spell.CHARGED_SHOT,
    AA.id.spell.SAVAGE_MAULING,
    AA.id.spell.BOILING_FLAMES,
    AA.id.spell.BOILING_FLAMES_2,
    AA.id.spell.BOILING_FLAMES_3,
    462771 -- surv beam
}

AA.Shadowmeld = AA.Spell(AA.id.spell.SHADOWMELD, { targeted = false, ignoreMoving = true, ignoreCasting = true, ignoreChanneling = true, ignoreControl = true, category = "evade" })

AA.Shadowmeld:Callback("evade_casting", function(spell, options)
    if not AA.Setting("evade_casting", false) then
        return
    end

    options = options or {}
    local blacklist = options.blacklist or {}
    table.insert(blacklist, AA.id.spell.SEARING_GLARE)

    local evadeCastingSpells = AA.EvadeCasting({ blacklist = blacklist })
    if not evadeCastingSpells then
        return
    end

    local maxEndTime = 0
    local spellName
    for _, evadeCastingSpell in ipairs(evadeCastingSpells) do
        local valid = false

        valid = true

        local config = evadeCastingSpell.config
        if AA.player.class3 == AA.id.class.DRUID and config.dr == AA.id.dr.POLY
                and AA.player.gcdRemains < (AA.time - evadeCastingSpell.endTime - AA.buffer) then
            valid = false
        end

        if valid then
            if evadeCastingSpell.endTime > maxEndTime then
                maxEndTime = evadeCastingSpell.endTime
            end

            if AA.time >= evadeCastingSpell.evadeTime then
                spellName = evadeCastingSpell.spellName
            end
        end
    end

    if not spellName then
        if maxEndTime > 0 then
            AA.controlJumping(maxEndTime - AA.time)
        end
        return
    end

    return spell:Cast({ stopMoving = true, stopCasting = true, preventOverlap = "evade" })
            and AA.alert("Evade " .. spellName .. "!", spell.id)
end)

AA.Shadowmeld:Callback("evade_projectiles", function(spell)
    if not AA.Setting("meld_evade_projectiles", false) then
        return
    end

    local evadeProjectiles = AA.EvadeProjectiles()
    if not evadeProjectiles then
        return
    end

    local maxEndTime = 0
    local spellName
    for _, evadeProjectile in ipairs(evadeProjectiles) do
        local valid = false

        if evadeProjectile.prio == 3 then
            valid = true
        end

        if valid then
            if evadeProjectile.endTime > maxEndTime then
                maxEndTime = evadeProjectile.endTime
            end

            if AA.time >= evadeProjectile.evadeTime then
                spellName = evadeProjectile.spellName
            end
        end
    end

    if not spellName then
        return
    end

    return spell:Cast({ stopMoving = true, stopCasting = true, preventOverlap = "evade" })
            and AA.alert("Evade " .. spellName .. "!", spell.id)
end)

AA.Shadowmeld:Callback("evade_pve_debuffs", function(spell)
    if not AA.player.debuffFrom(pve_debuffs) then
        return
    end

    return spell:Cast({ stopMoving = true, stopCasting = true, preventOverlap = true })
            and AA.alert("Evade Pve Debuff!", spell.id)
end)

AA.Shadowmeld:Callback("evade", function(spell, options)
    if not AA.Setting("meld_evade", false) then
        return
    end

    if AA.pve and not AA.player.hasControl then
        return
    end

    if AA.player.ccRemains > AA.buffer then
        return
    end

    if AA.player.used(AA.id.spell.FADE, 1) or AA.Spell(AA.id.spell.FADE, { cache = true }).queued then
        return
    end

    if AA.player.used(198793, 1) or AA.Spell(198793, { cache = true }).queued then
        return
    end

    if AA.player.used(AA.id.spell.TRANSCENDENCE_TRANSFER, 1) or AA.Spell(AA.id.spell.TRANSCENDENCE_TRANSFER, { cache = true }).queued then
        return
    end

    if AA.player.used(204336, 1) or AA.Spell(204336, { cache = true }).queued then
        return
    end

    if AA.player.used(8143, 1) or AA.Spell(8143, { cache = true }).queued then
        return
    end

    if AA.player.used(213610, 1) or AA.Spell(213610, { cache = true }).queued then
        return
    end

    if AA.player.used(AA.id.spell.TREE_OF_LIFE, 1) or AA.Spell(AA.id.spell.TREE_OF_LIFE, { cache = true }).queued then
        return
    end

    if AA.player.used(AA.id.spell.SHADOW_WORD_DEATH, 1) or AA.Spell(AA.id.spell.SHADOW_WORD_DEATH, { cache = true }).queued then
        return
    end

    if AA.player.used(AA.id.spell.TRAVEL_FORM, 1) or AA.Spell(AA.id.spell.TRAVEL_FORM, { cache = true }).queued then
        return
    end

    if AA.player.used(AA.id.spell.CAT_FORM, 1) or AA.Spell(AA.id.spell.CAT_FORM, { cache = true }).queued then
        return
    end

    if AA.player.used(AA.id.spell.BEAR_FORM, 1) or AA.Spell(AA.id.spell.BEAR_FORM, { cache = true }).queued then
        return
    end

    if AA.player.used(AA.id.spell.SHRED, 1) or AA.Spell(AA.id.spell.SHRED, { cache = true }).queued then
        return
    end

    if AA.player.used(AA.id.spell.RAKE, 1) or AA.Spell(AA.id.spell.RAKE, { cache = true }).queued then
        return
    end

    if AA.player.used(AA.id.spell.MANGLE, 1) or AA.Spell(AA.id.spell.MANGLE, { cache = true }).queued then
        return
    end

    options = options or {}
    return spell("evade_casting", options)
            or spell("evade_projectiles")
end)

