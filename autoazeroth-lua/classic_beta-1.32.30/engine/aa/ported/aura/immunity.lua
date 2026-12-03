-- PORTED TO AA -- aa/ported/aura/immunity.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/aura/immunity.lua.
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

local ipairs = ipairs
local type = type

local debug = AA.debug
local getRemains = AA.auraRemains

local disarmImmuneClasses = {
    [AA.id.spec.FERAL] = "physical",
    [AA.id.spec.GUARDIAN] = "physical",
    [AA.id.spec.BREWMASTER] = true,
    [AA.id.spec.WINDWALKER] = true,
}

local immunityBuffs = {
    -- All damage/effects immunities
    [162264] = {
        damage = true,
        effects = true,
        conditions = function(unit)
            return unit.buffUptime(162264) <= 1 and unit.buffRemains(162264) > 15
        end,
    },
    [AA.id.spell.NETHERWALK] = {
        damage = true,
    },
    [45438] = { -- Ice Block
        damage = true,
        effects = true,
    },
    [110696] = { -- Ice Block (Symbiosis)
        damage = true,
        effects = true,
    },
    [AA.id.spell.ASPECT_OF_THE_TURTLE] = {
        damage = true,
        effects = true,
    },
    [AA.id.spell.ASPECT_OF_THE_TURTLE_2] = {
        damage = true,
        effects = true,
    },
    [148467] = { -- Deterrence
        damage = true,
        effects = true,
    },
    [19263] = { -- Deterrence
        damage = true,
        effects = true,
    },
    [110617] = { -- Deterrence (Symbiosis)
        damage = true,
        effects = true,
    },
    [AA.id.spell.PEACEWEAVER] = {
        damage = "magic",
        effects = "magic",
    },
    [AA.id.spell.DIVINE_SHIELD] = {
        damage = true,
        effects = true,
    },
    [110700] = { -- Divine Shield (Symbiosis)
        damage = true,
        effects = true,
    },
    [AA.id.spell.SPIRIT_OF_REDEMPTION_1] = {
        damage = true,
        effects = true,
    },
    [AA.id.spell.SPIRIT_OF_REDEMPTION_2] = {
        damage = true,
        effects = true,
    },
    [AA.id.spell.SPIRIT_OF_REDEMPTION_3] = {
        damage = true,
        effects = true,
    },
    [AA.id.spell.SPIRIT_OF_REDEMPTION_4] = {
        damage = true,
        effects = true,
    },
    [AA.id.spell.SPIRIT_OF_REDEMPTION] = {
        damage = true,
        effects = true,
        healing = true,
    },
    [AA.id.spell.DISPERSION] = {
        damage = true,
        cc = { "slow", "root" },
        interrupt = true,
        conditions = function(unit)
            return unit.hpa > 20
        end,
    },
    [110715] = { -- Dispersion (Symbiosis)
        damage = true,
        cc = { "slow", "root" },
        interrupt = true,
        conditions = function(unit)
            return unit.hpa > 20
        end,
    },
    [AA.id.spell.PHASE_SHIFT] = {
        damage = true,
        effects = true,
    },
    [92681] = { -- Phase Shift
        damage = true,
        effects = true,
    },
    [122465] = {
        damage = true,
        effects = true,
    },
    [409293] = {
        damage = true,
        effects = true,
    },
    [AA.id.spell.GUARDIAN_OF_THE_FORGOTTEN_QUEEN_DIVINE_SHIELD] = {
        damage = true,
        effects = true,
    },
    [AA.id.spell.TIME_STOP] = {
        damage = true,
        effects = true,
        healing = true,
    },
    [1221107] = { -- Overpowered Prismatic Barrier Immunity
        damage = true,
        effects = true,
    },
    -- divine ascension
    [328530] = {
        damage = true,
        effects = true,
    },

    -- CC immunities
    [AA.id.spell.LICHBORNE] = {
        cc = { "fear", "stun", "root", "slow" },
    },
    [49039] = { -- Lichborne
        cc = { "disorient", "charm", "fear", "sleep" }, -- not sure about disorient?
    },
    [AA.id.spell.FEAR_WARD] = {
        cc = { "fear" },
    },
    [18499] = { -- Berserker Rage
        cc = { "fear", "sap", "incapacitate" },
    },
    [212552] = {
        cc = { "root", "slow" },
    },
    [115018] = { -- Desecrated Ground
        cc = true
    },
    [48792] = { -- Icebound Fortitude
        cc = { "stun" },
    },
    [110575] = { -- Icebound Fortitude (Symbiosis)
        cc = { "stun" },
    },
    [354610] = {
        cc = true,
    },
    [783] = {
        cc = "poly",
    },
    [102558] = {
        cc = true,
    },
    [AA.id.spell.ANCIENT_OF_LORE] = {
        cc = true,
    },
    [768] = {
        cc = "poly",
    },
    [114282] = {
        cc = "poly",
    },
    [5487] = {
        cc = "poly",
    },
    [24858] = {
        cc = "poly",
    },
    [197625] = {
        cc = "poly",
    },
    [117679] = {
        cc = "poly",
    },
    [33891] = {
        cc = "poly",
    },
    [AA.id.spell.OBSIDIAN_SCALES] = {
        cc = { "silence" },
        interrupt = true,
    },
    [89485] = { -- Inner Focus
        cc = { "silence" },
        interrupt = true,
    },
    [359816] = {
        cc = true,
    },
    [AA.id.spell.NULLIFYING_SHROUD] = {
        cc = true,
    },
    [AA.id.spell.DEEP_BREATH] = {
        cc = true,
    },
    [AA.id.spell.DEEP_BREATH_BUFF] = {
        cc = true,
    },
    [AA.id.spell.BREATH_OF_EONS] = {
        cc = true,
    },
    [378437] = {
        cc = { "slow", "root" },
    },
    [358267] = {
        cc = { "slow", "root" },
    },
    [62305] = { -- Master's Call
        cc = { "slow", "root" },
    },
    [AA.id.spell.MASTERS_CALL_BUFF] = {
        cc = { "slow", "root" },
    },
    [198144] = {
        cc = "stun",
    },
    [124488] = { -- Focus Tea
        cc = { "silence" },
        interrupt = true,
    },
    [AA.id.spell.ZEN_FOCUS_TEA] = {
        cc = { "silence" },
        interrupt = true,
    },
    [AA.id.spell.CELESTIAL_CONDUIT] = {
        cc = true,
        conditions = function(unit)
            return AA.pvp and unit.buff(AA.id.spell.ABSOLUTE_SERENITY) and true or false
        end
    },
    [31821] = { -- Devotion Aura
        cc = "silence",
        interrupt = true,
    },
    [AA.id.spell.AURA_MASTERY] = {
        cc = "silence",
        interrupt = true,
    },
    [1246965] = { -- Psychic Shroud
        cc = true,
    },
    [AA.id.spell.ULTIMATE_PENITENCE] = {
        damage = "magic",
        effects = "magic",
        cc = true,
        conditions = function(unit)
            if unit.channelID == 421434 and (unit.channelRemains or 0) > 0 then
                return true
            end

            if unit.used(AA.id.spell.ULTIMATE_PENITENCE, 6)
                    and unit.z > AA.player.z + 2 then
                return true
            end

            return false
        end,
    },
    [AA.id.spell.SPIRITWALKERS_AEGIS_1] = {
        cc = { "silence", "knockback" },
        interrupt = true,
    },
    [AA.id.spell.SPIRITWALKERS_AEGIS_2] = {
        cc = { "silence", "knockback" },
        interrupt = true,
    },
    [AA.id.spell.UNENDING_RESOLVE] = {
        cc = { "silence", "knockback" },
        interrupt = true,
    },
    [AA.id.spell.BERSERKER_SHOUT] = {
        cc = { "fear", "sap", "incapacitate", "poly" },
    },
    [AA.id.spell.BLADESTORM_1] = {
        cc = true,
    },
    [AA.id.spell.BLADESTORM_2] = {
        cc = true,
    },
    [AA.id.spell.BLADESTORM_3] = {
        cc = true,
    },
    [AA.id.spell.BLADESTORM_4] = {
        cc = true,
    },
    [AA.id.spell.BLADESTORM_5] = {
        cc = true,
    },
    [96268] = { -- Death's Advance
        cc = { "slow", "root", "knockback" },
    },
    [48265] = { -- Death's Advance
        cc = { "slow", "root", "knockback" },
    },
    [444347] = { -- Death Charge
        cc = { "slow", "root", "knockback" },
    },
    [387633] = { -- Soulburn: Demonic Circle
        cc = { "slow", "root" },
    },
    [AA.id.spell.BLESSING_OF_FREEDOM] = {
        cc = { "slow", "root" },
    },
    [AA.id.spell.BLESSING_OF_FREEDOM_2] = {
        cc = { "slow", "root" },
    },
    [AA.id.spell.PRECOGNITION] = {
        cc = true,
        interrupt = true,
    },
    [289655] = {
        cc = { "silence" },
        interrupt = true,
    },

    -- Magic immunities
    [AA.id.spell.ANTI_MAGIC_SHELL] = {
        effects = "magic",
    },
    [AA.id.spell.ANTI_MAGIC_SHELL_2] = {
        effects = "magic",
    },
    [AA.id.spell.ANTI_MAGIC_SHELL_PVP] = {
        effects = "magic",
    },
    [110570] = { -- Anti-Magic Shell (Symbiosis)
        effects = "magic",
    },
    [31224] = {
        damage = "magic",
        effects = "magic",
    },
    [AA.id.spell.NETHER_WARD] = {
        damageTargeted = "magic",
        effectsTargeted = "magic",
    },
    [113002] = {
        damageTargeted = "magic",
        effectsTargeted = "magic",
    },
    [AA.id.spell.SPELL_REFLECTION] = {
        damageTargeted = "magic",
        effectsTargeted = "magic",
    },
    [124817] = { -- Mass Spell Reflection
        damageTargeted = "magic",
        effectsTargeted = "magic",
    },
    [114028] = { -- Mass Spell Reflection
        damageTargeted = "magic",
        effectsTargeted = "magic",
    },
    [AA.id.spell.GROUNDING_TOTEM_BUFF] = {
        damageTargeted = "magic",
        effectsTargeted = "magic",
    },
    [AA.id.spell.BLESSING_OF_SPELLWARDING] = {
        damage = "magic",
        effects = "magic",
    },
    [115760] = {
        effects = "magic",
    },

    -- Physical immunities
    [AA.id.spell.EVASION] = {
        damage = "physical",
        effects = "physical",
        conditions = function(unit)
            if AA.player.class3 == AA.id.class.HUNTER then
                return
            end
            if unit.ccHard then
                return
            end
            if AA.dep.IsCurrentSpell(36554) then
                return
            end
            if not unit.facing(AA.player, 200) then
                return
            end
            return true
        end
    },
    [AA.id.spell.RIPOSTE] = {
        damage = "physical",
        effects = "physical",
        conditions = function(unit)
            if AA.player.class3 == AA.id.class.HUNTER then
                return
            end
            if unit.ccHard then
                return
            end
            if AA.dep.IsCurrentSpell(36554) then
                return
            end
            if not unit.facing(AA.player, 200) then
                return
            end
            return true
        end
    },
    [AA.id.spell.DIE_BY_THE_SWORD] = {
        damage = "physical",
        effects = "physical",
        conditions = function(unit)
            if AA.player.class3 == AA.id.class.HUNTER then
                return
            end
            if unit.ccHard then
                return
            end
            if AA.dep.IsCurrentSpell(36554) then
                return
            end
            if not unit.facing(AA.player, 200) then
                return
            end
            return true
        end
    },
    [AA.id.spell.BLESSING_OF_PROTECTION] = {
        damage = "physical",
        effects = "physical",
        unavoidable = true,
    },

    -- Misc damage immunities
    [AA.id.spell.GUESSING_GAME_1] = {
        damage = true,
    },
    [AA.id.spell.GUESSING_GAME_2] = {
        damage = true,
    },
    [326629] = {
        damage = true,
    },
    [328921] = {
        damage = true,
    },
    [346694] = {
        damage = true,
    },
    [376724] = {
        damage = true,
    },
    [AA.id.spell.DARKNESS_COMES_BUFF_1] = {
        damage = true,
        effects = true,
    },
    [AA.id.spell.DARKNESS_COMES_BUFF_2] = {
        damage = true,
        effects = true,
    },
    [AA.id.spell.DARKNESS_COMES_BUFF_3] = {
        damage = true,
        effects = true,
    },
    [AA.id.spell.DISREGARD] = {
        damage = true,
        effects = true,
        conditions = function(unit)
            if unit.specID == AA.id.spec.DISCIPLINE then
                return false
            end
            return true
        end,
    },
    [260189] = {
        damage = true,
        effects = true,
    },
    [92614] = {
        damage = true,
        effects = true,
    },
    [87654] = {
        damage = true,
        effects = true,
    },
    [8989] = {
        damage = true,
        effects = true,
    },
    [13874] = {
        damage = true,
        effects = true,
    },
    [75683] = {
        damage = true,
        effects = true,
    },
    [70768] = {
        damage = true,
        effects = true,
    },
    [67251] = {
        damage = true,
        effects = true,
    },
    [347097] = {
        damage = true,
        effects = true,
    },
    [AA.id.spell.SHRINK] = {
        healing = true,
    },
}

local immunityDebuffs = {
    [AA.id.spell.CYCLONE] = {
        damage = true,
        effects = true,
        healing = true,
    },
    [AA.id.spell.IMPRISON] = {
        damage = true,
        effects = true,
        healing = true,
    },
    [AA.id.spell.BANISH] = {
        damage = true,
        effects = true,
        healing = true,
    },
    [AA.id.spell.DIAMOND_ICE] = {
        damage = true,
        effects = true,
        healing = true,
    },
    [AA.id.spell.DIAMOND_ICE_2] = {
        damage = true,
        effects = true,
        healing = true,
    },
}

local function processImmunity(auraData, immunityCache, unit, isDebuff)
    local spellId = auraData[10]
    local data = isDebuff and immunityDebuffs[spellId] or immunityBuffs[spellId]

    if data then
        local function storeImmunity(group, field)
            local existing = group[field]
            if not existing then
                group[field] = auraData
                return
            end

            local existingData = immunityBuffs[existing[10]] or immunityDebuffs[existing[10]]
            local existingConditional = existingData and existingData.conditions ~= nil
            local newConditional = data.conditions ~= nil

            if existingConditional and not newConditional then
                group[field] = auraData
                return
            end

            if newConditional and not existingConditional then
                return
            end

            if getRemains(auraData) >= getRemains(existing) then
                group[field] = auraData
            end
        end

        if data.damage then
            if data.damage == true then
                storeImmunity(immunityCache.all, "damage")
            elseif data.damage == "physical" then
                storeImmunity(immunityCache.physical, "damage")
            elseif data.damage == "magic" then
                storeImmunity(immunityCache.magic, "damage")
            end
        end

        if data.damageTargeted then
            if data.damageTargeted == true then
                storeImmunity(immunityCache.all, "damageTargeted")
            elseif data.damageTargeted == "physical" then
                storeImmunity(immunityCache.physical, "damageTargeted")
            elseif data.damageTargeted == "magic" then
                storeImmunity(immunityCache.magic, "damageTargeted")
            end
        end

        if data.effects then
            if data.effects == true then
                storeImmunity(immunityCache.all, "effects")
            elseif data.effects == "physical" then
                storeImmunity(immunityCache.physical, "effects")
            elseif data.effects == "magic" then
                storeImmunity(immunityCache.magic, "effects")
            end
        end

        if data.effectsTargeted then
            if data.effectsTargeted == true then
                storeImmunity(immunityCache.all, "effectsTargeted")
            elseif data.effectsTargeted == "physical" then
                storeImmunity(immunityCache.physical, "effectsTargeted")
            elseif data.effectsTargeted == "magic" then
                storeImmunity(immunityCache.magic, "effectsTargeted")
            end
        end

        if data.cc then
            local ccType = type(data.cc)
            if ccType == "boolean" then
                storeImmunity(immunityCache.cc, "all")
            elseif ccType == "string" then
                storeImmunity(immunityCache.cc, data.cc)
            elseif ccType == "table" then
                for _, ccEntry in ipairs(data.cc) do
                    if type(ccEntry) == "string" then
                        storeImmunity(immunityCache.cc, ccEntry)
                    end
                end
            end
        end

        if data.healing then
            immunityCache.healing = auraData
        end

        if data.interrupt then
            storeImmunity(immunityCache, "interrupt")
        end

        if data.unavoidable and data.damage == "physical" then
            storeImmunity(immunityCache.physical, "unavoidable")
        end
    end
end

AA.processImmunity = processImmunity

local function getImmunityRemains(unit, auraData)
    if not auraData or not unit then
        return 0
    end

    local spellId = auraData[10]
    if spellId == AA.id.spell.ULTIMATE_PENITENCE then
        if unit.channelID ~= 421434 then
            return 0
        end
        return unit.channelRemains or 0
    end

    return getRemains(auraData)
end

AA.ImmuneCC = function(unit, cc)
    if not unit.exists then
        return false, 0
    end

    if not unit.player then
        if unit.level > AA.player.level or unit.level == -1 then
            return true, 9999
        end

        return false, 0
    end

    if cc == "disarm" and (disarmImmuneClasses[unit.specID] or unit.damageType == "magic" or unit.healer) then
        debug.immunity(unit.name .. " has immunity to disarm (class/spec immunity)")
        return true, 9999
    end

    if (cc == "slow" or cc == "root") and AA.player.fightingWith(AA.id.class.PALADIN) then
        local count = AA.triggers.around(unit, 10, function(trigger)
            if trigger.id ~= 26573
                    and trigger.id ~= 382484 then
                return
            end

            return true
        end)

        if count > 0 then
            debug.immunity(unit.name .. " has immunity to slows or roots due to Consecration.")
            return true, 9999
        end
    end

    if (cc == "slow" or cc == "root") and unit.specID == AA.id.spec.MISTWEAVER then
        local castInfo = unit.used(325197, 12)
        if castInfo then
            local remaining = 12 - castInfo.timeAgo
            if remaining > 0 then
                debug.immunity(unit.name .. " has immunity to slows or roots due to Invoke Chi-Ji")
                return true, remaining
            end
        end
    end

    local cache = AA.getAuraCache(unit)
    if not cache then
        return false, 0
    end

    local auraData = cache.immunity.cc[cc] or cache.immunity.cc.all
    local auraRemains = 0
    local auraSpellId = false

    if auraData then
        local spellId = auraData[10]
        local data = immunityBuffs[spellId] or immunityDebuffs[spellId]
        if not (data and data.conditions and not data.conditions(unit)) then
            auraRemains = getImmunityRemains(unit, auraData)
            if auraRemains > 0 then
                auraSpellId = spellId
            end
        end
    end

    if cc == "fear" then
        local protected, tremorRemains = unit.protectedByTremor()
        if protected and tremorRemains > auraRemains then
            debug.immunity(unit.name .. " has immunity to fear (Tremor Totem)")
            return true, tremorRemains
        end
    end

    if auraSpellId then
        local spellName = auraData[1]
        if cc then
            debug.immunity(unit.name .. " has immunity to " .. cc .. " (" .. spellName .. ")")
        else
            debug.immunity(unit.name .. " has immunity to all CC (" .. spellName .. ")")
        end
        return auraSpellId, auraRemains
    end

    return false, 0
end

AA.ImmuneHealing = function(unit)
    local cache = AA.getAuraCache(unit)
    if not cache then
        return false, 0
    end

    local auraData = cache.immunity.healing
    if not auraData then
        return false, 0
    end

    local spellId = auraData[10]
    local spellName = auraData[1]
    local data = immunityBuffs[spellId] or immunityDebuffs[spellId]
    if data and data.conditions and not data.conditions(unit) then
        return false, 0
    end

    local remains = getImmunityRemains(unit, auraData)
    if remains <= 0 then
        return false, 0
    end

    debug.immunity(unit.name .. " has immunity to healing (" .. spellName .. ")")

    return auraData[10], remains
end

AA.ImmuneInterrupt = function(unit)
    local cache = AA.getAuraCache(unit)
    if not cache then
        return false, 0
    end

    local auraData = cache.immunity.interrupt
    if not auraData then
        return false, 0
    end

    local spellId = auraData[10]
    local spellName = auraData[1]
    local data = immunityBuffs[spellId] or immunityDebuffs[spellId]
    if data and data.conditions and not data.conditions(unit) then
        return false, 0
    end

    local remains = getImmunityRemains(unit, auraData)
    if remains <= 0 then
        return false, 0
    end

    debug.immunity(unit.name .. " has immunity to interrupts (" .. spellName .. ")")

    return auraData[10], remains
end

AA.ImmuneMagic = function(unit)
    local cache = AA.getAuraCache(unit)

    if not cache then
        return { spell = nil, remains = 0, targeted = { spell = nil, remains = 0 } },
        { spell = nil, remains = 0, targeted = { spell = nil, remains = 0 } }
    end

    local immunity = cache.immunity

    local function checkConditions(auraData)
        if not auraData then
            return nil
        end
        local spellId = auraData[10]
        local data = immunityBuffs[spellId] or immunityDebuffs[spellId]
        if data and data.conditions and not data.conditions(unit) then
            return nil
        end
        return auraData
    end

    local function selectAura(primary, fallback)
        local aura = checkConditions(primary)
        if aura then
            local remains = getImmunityRemains(unit, aura)
            if remains > 0 then
                return aura, remains
            end
        end

        aura = checkConditions(fallback)
        if aura then
            local remains = getImmunityRemains(unit, aura)
            if remains > 0 then
                return aura, remains
            end
        end

        return nil, 0
    end

    local magicDamageAura, magicDamageRemains = selectAura(immunity.magic.damage, immunity.all.damage)
    local magicDamageTargetedAura, magicDamageTargetedRemains = selectAura(immunity.magic.damageTargeted, immunity.all.damageTargeted)
    local magicEffectsAura, magicEffectsRemains = selectAura(immunity.magic.effects, immunity.all.effects)
    local magicEffectsTargetedAura, magicEffectsTargetedRemains = selectAura(immunity.magic.effectsTargeted, immunity.all.effectsTargeted)

    if magicDamageAura then
        debug.immunity(unit.name .. " has immunity to magic damage (" .. magicDamageAura[1] .. ")")
    end
    if magicDamageTargetedAura then
        debug.immunity(unit.name .. " has immunity to magic targeted damage (" .. magicDamageTargetedAura[1] .. ")")
    end
    if magicEffectsAura then
        debug.immunity(unit.name .. " has immunity to magic effects (" .. magicEffectsAura[1] .. ")")
    end
    if magicEffectsTargetedAura then
        debug.immunity(unit.name .. " has immunity to magic targeted effects (" .. magicEffectsTargetedAura[1] .. ")")
    end

    local magicDamage = {
        spell = magicDamageAura and magicDamageAura[10] or nil,
        remains = magicDamageRemains,
        targeted = {
            spell = magicDamageTargetedAura and magicDamageTargetedAura[10] or nil,
            remains = magicDamageTargetedRemains
        }
    }

    local magicEffects = {
        spell = magicEffectsAura and magicEffectsAura[10] or nil,
        remains = magicEffectsRemains,
        targeted = {
            spell = magicEffectsTargetedAura and magicEffectsTargetedAura[10] or nil,
            remains = magicEffectsTargetedRemains
        }
    }

    return magicDamage, magicEffects
end

AA.ImmunePhysical = function(unit)
    local cache = AA.getAuraCache(unit)
    if not cache then
        return { spell = nil, remains = 0, targeted = { spell = nil, remains = 0 }, unavoidable = { spell = nil, remains = 0 } },
        { spell = nil, remains = 0, targeted = { spell = nil, remains = 0 }, unavoidable = { spell = nil, remains = 0 } }
    end

    local immunity = cache.immunity

    local function checkConditions(auraData)
        if not auraData then
            return nil
        end
        local spellId = auraData[10]
        local data = immunityBuffs[spellId] or immunityDebuffs[spellId]
        if data and data.conditions and not data.conditions(unit) then
            return nil
        end
        return auraData
    end

    local function selectAura(primary, fallback)
        local aura = checkConditions(primary)
        if aura then
            local remains = getImmunityRemains(unit, aura)
            if remains > 0 then
                return aura, remains
            end
        end

        aura = checkConditions(fallback)
        if aura then
            local remains = getImmunityRemains(unit, aura)
            if remains > 0 then
                return aura, remains
            end
        end

        return nil, 0
    end

    local physicalDamageAura, physicalDamageRemains = selectAura(immunity.physical.damage, immunity.all.damage)
    local physicalDamageTargetedAura, physicalDamageTargetedRemains = selectAura(immunity.physical.damageTargeted, immunity.all.damageTargeted)
    local physicalEffectsAura, physicalEffectsRemains = selectAura(immunity.physical.effects, immunity.all.effects)
    local physicalEffectsTargetedAura, physicalEffectsTargetedRemains = selectAura(immunity.physical.effectsTargeted, immunity.all.effectsTargeted)
    local unavoidableAura, unavoidableRemains = selectAura(immunity.physical.unavoidable)

    if physicalDamageAura then
        debug.immunity(unit.name .. " has immunity to physical damage (" .. physicalDamageAura[1] .. ")")
    end
    if physicalDamageTargetedAura then
        debug.immunity(unit.name .. " has immunity to physical targeted damage (" .. physicalDamageTargetedAura[1] .. ")")
    end
    if physicalEffectsAura then
        debug.immunity(unit.name .. " has immunity to physical effects (" .. physicalEffectsAura[1] .. ")")
    end
    if physicalEffectsTargetedAura then
        debug.immunity(unit.name .. " has immunity to physical targeted effects (" .. physicalEffectsTargetedAura[1] .. ")")
    end
    if unavoidableAura then
        debug.immunity(unit.name .. " has immunity to unavoidable physical damage (" .. unavoidableAura[1] .. ")")
    end

    local physicalDamage = {
        spell = physicalDamageAura and physicalDamageAura[10] or nil,
        remains = physicalDamageRemains,
        targeted = {
            spell = physicalDamageTargetedAura and physicalDamageTargetedAura[10] or nil,
            remains = physicalDamageTargetedRemains
        },
        unavoidable = {
            spell = unavoidableAura and unavoidableAura[10] or nil,
            remains = unavoidableRemains
        }
    }

    local physicalEffects = {
        spell = physicalEffectsAura and physicalEffectsAura[10] or nil,
        remains = physicalEffectsRemains,
        targeted = {
            spell = physicalEffectsTargetedAura and physicalEffectsTargetedAura[10] or nil,
            remains = physicalEffectsTargetedRemains
        },
        unavoidable = {
            spell = unavoidableAura and unavoidableAura[10] or nil,
            remains = unavoidableRemains
        }
    }

    return physicalDamage, physicalEffects
end
