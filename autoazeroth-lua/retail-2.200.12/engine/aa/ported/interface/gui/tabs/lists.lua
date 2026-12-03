-- PORTED TO AA -- aa/ported/interface/gui/tabs/lists.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/interface/gui/tabs/lists.lua.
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

local lists = AA.workspace:Tab(AA.t("lists"))

lists:Text({
    text = AA.t("general"),
    size = 12,
    paddingBottom = 5
})

lists:Row(function(row)
    row:List({
        text = AA.t("defensives"),
        var = "defensives",
        listType = "spell",
        lastUpdated = "08 Sep",
        fields = {
            {
                key = "best",
                label = AA.t("field_best"),
                type = "dropdown",
                description = AA.t("desc_best_defensive"),
                options = {
                    { value = nil, label = AA.t("opt_never") },
                    { value = true, label = AA.t("opt_always") },
                    { value = "no_danger", label = AA.t("opt_not_in_danger") },
                },
                default = nil,
                filter = true
            },
            {
                key = "damageType",
                label = AA.t("field_damage_type"),
                type = "dropdown",
                description = AA.t("desc_defensive_protects"),
                options = {
                    { value = nil, label = AA.t("opt_all") },
                    { value = "physical", label = AA.t("opt_physical") },
                    { value = "magic", label = AA.t("opt_magic") },
                },
                default = nil,
                filter = true
            },
            {
                key = "damageReduction",
                label = AA.t("field_damage_reduction"),
                type = "slider",
                description = AA.t("desc_damage_reduction_pct"),
                min = 1,
                max = 100,
                step = 1,
                default = 20,
                valueType = "%",
                optional = true
            },
            {
                key = "healthIncrease",
                label = AA.t("field_health_increase"),
                type = "slider",
                description = AA.t("desc_health_increase_pct"),
                min = 1,
                max = 100,
                step = 1,
                default = 20,
                valueType = "%",
                optional = true
            },
            {
                key = "aoeDamageReduction",
                label = AA.t("field_aoe_damage_reduction"),
                type = "slider",
                description = AA.t("desc_aoe_damage_reduction"),
                min = 1,
                max = 100,
                step = 1,
                default = 20,
                valueType = "%",
                optional = true
            },
            {
                key = "capped",
                label = AA.t("field_has_damage_cap"),
                type = "checkbox",
                description = AA.t("desc_damage_cap"),
                default = false
            },
            {
                key = "damageReductionCapType",
                label = AA.t("field_cap_type"),
                type = "dropdown",
                description = AA.t("desc_cap_type"),
                options = {
                    { value = "raw_amount", label = AA.t("opt_raw_amount") },
                    { value = "health_percentage", label = AA.t("opt_health_percent") }
                },
                default = "raw_amount",
                condition = function(values)
                    return values.capped
                end
            },
            {
                key = "damageReductionCapPercent",
                label = AA.t("field_cap_amount_percent"),
                type = "slider",
                description = AA.t("desc_cap_percent"),
                min = 1,
                max = 100,
                step = 1,
                default = 30,
                valueType = "%",
                condition = function(values)
                    return values.capped and values.damageReductionCapType == "health_percentage"
                end
            },
            {
                key = "damageReductionCapRaw",
                label = AA.t("field_cap_amount_raw"),
                type = "input",
                inputMode = "number",
                description = AA.t("desc_cap_raw"),
                condition = function(values)
                    return values.capped and values.damageReductionCapType == "raw_amount"
                end
            },
        },
        defaultList = AA.defaultLists.defensives
    })

    row:List({
        text = AA.t("cooldowns"),
        var = "cooldowns",
        listType = "spell",
        lastUpdated = "08 Sep",
        fields = {
            {
                key = "cooldownType",
                label = AA.t("field_type"),
                type = "dropdown",
                description = AA.t("desc_cooldown_type"),
                options = {
                    { value = "buff", label = AA.t("opt_buff") },
                    { value = "debuff", label = AA.t("opt_debuff") },
                    { value = "cast", label = AA.t("opt_cast") },
                    { value = "channel", label = AA.t("opt_channel") }
                },
                default = "buff",
                filter = true,
                index = true
            },
            {
                key = "importance",
                label = AA.t("field_importance"),
                type = "dropdown",
                description = AA.t("desc_importance"),
                options = {
                    { value = "big", label = AA.t("opt_big") },
                    { value = "small", label = AA.t("opt_small") }
                },
                default = "small",
                filter = true
            },
            {
                key = "duration",
                label = AA.t("field_duration"),
                type = "slider",
                description = AA.t("desc_duration_cooldown"),
                min = 1,
                max = 60,
                step = 1,
                default = 10,
                valueType = "s",
                condition = function(values)
                    return values.cooldownType == "cast"
                end
            },
            {
                key = "healer",
                label = AA.t("field_healer"),
                type = "checkbox",
                description = AA.t("desc_healer_cooldown"),
                default = false
            },
            {
                key = "class",
                label = AA.t("field_class"),
                type = "dropdown",
                description = AA.t("desc_class_cooldown"),
                options = {
                    { value = AA.id.class.DEATH_KNIGHT, label = AA.t("opt_death_knight") },
                    { value = AA.id.class.DEMON_HUNTER, label = AA.t("opt_demon_hunter") },
                    { value = AA.id.class.DRUID, label = AA.t("opt_druid") },
                    { value = AA.id.class.EVOKER, label = AA.t("opt_evoker") },
                    { value = AA.id.class.HUNTER, label = AA.t("opt_hunter") },
                    { value = AA.id.class.MAGE, label = AA.t("opt_mage") },
                    { value = AA.id.class.MONK, label = AA.t("opt_monk") },
                    { value = AA.id.class.PALADIN, label = AA.t("opt_paladin") },
                    { value = AA.id.class.PRIEST, label = AA.t("opt_priest") },
                    { value = AA.id.class.ROGUE, label = AA.t("opt_rogue") },
                    { value = AA.id.class.SHAMAN, label = AA.t("opt_shaman") },
                    { value = AA.id.class.WARLOCK, label = AA.t("opt_warlock") },
                    { value = AA.id.class.WARRIOR, label = AA.t("opt_warrior") }
                },
                filter = true,
                index = true,
                default = AA.id.class.DEATH_KNIGHT
            }
        },
        defaultList = AA.defaultLists.cooldowns
    })
end)

lists:Sep()

lists:Text({
    text = AA.t("pvp"),
    size = 12,
    paddingBottom = 5
})

lists:Row(function(row)
    row:List({
        text = AA.t("purge"),
        var = "pvp_purge",
        listType = "spell",
        lastUpdated = "05 Sep",
        fields = {
            {
                key = "school",
                label = AA.t("field_school"),
                type = "dropdown",
                description = AA.t("desc_purge_school"),
                options = {
                    { value = "magic", label = AA.t("opt_magic_school") },
                    { value = "enrage", label = AA.t("opt_enrage") }
                },
                default = "magic",
                filter = true,
                index = true
            },
            {
                key = "type",
                label = AA.t("field_type"),
                type = "dropdown",
                description = AA.t("desc_buff_type"),
                options = {
                    { value = "defensive", label = AA.t("opt_defensive") },
                    { value = "offensive", label = AA.t("opt_offensive") },
                    { value = "utility", label = AA.t("opt_utility") },
                    { value = "other", label = AA.t("opt_other") }
                },
                default = "defensive",
                filter = true
            },
            {
                key = "rank",
                label = AA.t("field_rank"),
                type = "slider",
                description = AA.t("desc_rank_priority"),
                min = -5,
                max = 10,
                step = 1,
                default = 1
            },
            {
                key = "hp",
                label = AA.t("field_hp_threshold"),
                type = "slider",
                description = AA.t("desc_hp_threshold"),
                min = 0,
                max = 100,
                step = 1,
                valueType = "%",
                optional = true
            }
        },
        defaultList = AA.defaultLists.pvpPurge
    })

    row:List({
        text = AA.t("dispels"),
        var = "pvp_dispels",
        listType = "spell",
        lastUpdated = "05 Sep",
        fields = {
            {
                key = "school",
                label = AA.t("field_school"),
                type = "dropdown",
                description = AA.t("desc_dispel_school"),
                options = {
                    { value = "magic", label = AA.t("opt_magic_school") },
                    { value = "poison", label = AA.t("opt_poison") },
                    { value = "curse", label = AA.t("opt_curse") },
                    { value = "disease", label = AA.t("opt_disease") }
                },
                default = "magic",
                filter = true,
                index = true
            },
            {
                key = "type",
                label = AA.t("field_type"),
                type = "dropdown",
                description = AA.t("desc_debuff_type"),
                options = {
                    { value = "stun", label = AA.t("opt_stun") },
                    { value = "silence", label = AA.t("opt_silence") },
                    { value = "bcc", label = AA.t("opt_breakable_cc") },
                    { value = "root", label = AA.t("opt_root") },
                    { value = "dmg", label = AA.t("opt_damage") },
                    { value = "other", label = AA.t("opt_other") }
                },
                default = "dmg",
                filter = true
            },
            {
                key = "rank",
                label = AA.t("field_rank"),
                type = "input",
                description = AA.t("desc_dispel_rank"),
                inputMode = "number",
                default = 2
            }
        },
        defaultList = AA.defaultLists.pvpDispels
    })
end)

lists:List({
    text = AA.t("interrupts"),
    var = "pvp_interrupts",
    listType = "spell",
    lastUpdated = "30 Aug",
    fields = {
        {
            key = "type",
            label = AA.t("field_spell_type"),
            type = "dropdown",
            description = AA.t("desc_spell_category"),
            options = {
                { value = "beneficial", label = AA.t("opt_beneficial") },
                { value = "heal", label = AA.t("opt_heal") },
                { value = "damage", label = AA.t("opt_damage") },
                { value = "offensive", label = AA.t("opt_offensive") },
                { value = "cc", label = AA.t("opt_cc") }
            },
            default = "beneficial",
            filter = false
        },
        {
            key = "channel",
            label = AA.t("field_channel"),
            type = "checkbox",
            description = AA.t("desc_channeled_spell"),
            default = false
        },
        {
            key = "moving",
            label = AA.t("field_moving"),
            type = "checkbox",
            description = AA.t("desc_cast_while_moving"),
            default = false
        },
        {
            key = "school",
            label = AA.t("field_school"),
            type = "dropdown",
            description = AA.t("desc_school_advanced"),
            options = {
                { value = nil, label = AA.t("none") },
                { value = "holy", label = AA.t("opt_holy") },
                { value = "shadow", label = AA.t("opt_shadow") },
                { value = "nature", label = AA.t("opt_nature") },
                { value = "frost", label = AA.t("opt_frost") },
                { value = "fire", label = AA.t("opt_fire") },

                { value = "arcane", label = AA.t("opt_arcane") }
            },
            default = nil
        },
        {
            key = "skipHealerCheck",
            label = AA.t("field_skip_healer_check"),
            type = "checkbox",
            description = AA.t("desc_skip_healer"),
            default = false,
            condition = function(values)
                return values.type == "beneficial" or values.type == "heal"
            end
        },
        {
            key = "ccOnly",
            label = AA.t("field_cc_only"),
            type = "checkbox",
            description = AA.t("desc_cc_only"),
            default = false
        },
        {
            key = "dr",
            label = AA.t("field_dr"),
            type = "dropdown",
            description = AA.t("desc_dr_category"),
            options = {
                { value = nil, label = AA.t("none") },
                { value = AA.id.dr.STUN, label = AA.t("opt_stun") },
                { value = AA.id.dr.DISORIENT, label = AA.t("opt_disorient") },
                { value = AA.id.dr.INCAPACITATE, label = AA.t("opt_incapacitate") },
                { value = AA.id.dr.SILENCE, label = AA.t("opt_silence") },
                { value = AA.id.dr.DISARM, label = AA.t("opt_disarm") },
                { value = AA.id.dr.ROOT, label = AA.t("opt_root") },
                { value = AA.id.dr.POLY, label = AA.t("opt_polymorph") },
                { value = AA.id.dr.FEAR, label = AA.t("opt_fear") },
                { value = AA.id.dr.CYCLONE, label = AA.t("opt_cyclone") },
                { value = AA.id.dr.MC, label = AA.t("opt_mind_control") },
                { value = AA.id.dr.KNOCKBACK, label = AA.t("opt_knockback") }
            },
            default = nil,
            condition = function(values)
                return values.type == "cc"
            end
        }
    },
    defaultList = AA.defaultLists.pvpInterrupts
})

lists:List({
    text = AA.t("totems_to_stomp"),
    var = "pvp_totems",
    listType = "number",
    lastUpdated = "04 Sep",
    fields = {
        {
            key = "spell",
            label = AA.t("field_spell_id"),
            type = "input",
            inputMode = "number",
            description = AA.t("desc_spell_id_display"),
            hide = true
        }
    },
    defaultList = AA.defaultLists.pvpTotems
})

lists:Sep()

lists:Text({
    text = AA.t("pve"),
    size = 12,
    paddingBottom = 5
})

lists:Row(function(row)
    row:List({
        text = AA.t("purge"),
        var = "pve_purge",
        listType = "spell",
        lastUpdated = "02 Oct",
        fields = {
            {
                key = "school",
                label = AA.t("field_school"),
                type = "dropdown",
                options = {
                    { value = "magic", label = AA.t("opt_magic_school") },
                    { value = "enrage", label = AA.t("opt_enrage") }
                },
                default = "magic",
                filter = true,
                index = true
            },
            {
                key = "type",
                label = AA.t("field_type"),
                type = "dropdown",
                options = {
                    { value = "single", label = AA.t("opt_single") },
                    { value = "aoe", label = AA.t("opt_aoe") }
                },
                default = "single",
                filter = true
            },
            {
                key = "rank",
                label = AA.t("field_rank"),
                type = "slider",
                description = AA.t("desc_rank_lower"),
                min = -5,
                max = 10,
                step = 1,
                default = 0
            }
        },
        defaultList = AA.defaultLists.pvePurge
    })

    row:List({
        text = AA.t("dispels"),
        var = "pve_dispels",
        listType = "spell",
        lastUpdated = "02 Oct",
        fields = {
            {
                key = "school",
                label = AA.t("field_school"),
                type = "dropdown",
                options = {
                    { value = "magic", label = AA.t("opt_magic_school") },
                    { value = "poison", label = AA.t("opt_poison") },
                    { value = "curse", label = AA.t("opt_curse") },
                    { value = "disease", label = AA.t("opt_disease") }
                },
                default = "magic",
                filter = true,
                index = true
            },
            {
                key = "type",
                label = AA.t("field_type"),
                type = "dropdown",
                description = AA.t("desc_single_aoe"),
                options = {
                    { value = "single", label = AA.t("opt_single") },
                    { value = "aoe", label = AA.t("opt_aoe") }
                },
                default = "single",
                filter = true
            },
            {
                key = "rank",
                label = AA.t("field_rank"),
                type = "input",
                description = AA.t("desc_rank_lower"),
                inputMode = "number",
                default = 2
            }
        },
        defaultList = AA.defaultLists.pveDispels
    })

    row:List({
        text = AA.t("debuffs"),
        var = "pve_debuffs",
        listType = "spell",
        lastUpdated = "20 Sep",
        fields = {
            {
                key = "instance",
                label = AA.t("field_instance"),
                type = "input",
                description = AA.t("desc_instance_dungeon"),
                inputMode = "text",
                default = "",
                filter = true
            },
            {
                key = "type",
                label = AA.t("field_type"),
                type = "dropdown",
                description = AA.t("desc_aoe_party_damage"),
                options = {
                    { value = "single", label = AA.t("opt_single") },
                    { value = "aoe", label = AA.t("opt_aoe") }
                },
                default = "single",
                filter = true
            },
            {
                key = "damage",
                label = AA.t("field_damage_type"),
                type = "dropdown",
                description = AA.t("desc_damage_type_debuff"),
                options = {
                    { value = "physical", label = AA.t("opt_physical") },
                    { value = "magic", label = AA.t("opt_magic") },
                    { value = "physical_magic", label = AA.t("opt_physical_magic_dot") },
                    { value = "magic_physical", label = AA.t("opt_magic_physical_dot") },
                },
                default = "magic",
                filter = true
            },
            {
                key = "hasDamage",
                label = AA.t("field_has_damage_values"),
                type = "checkbox",
                description = AA.t("desc_track_damage_debuff"),
                default = false
            },
            {
                key = "damageInitial",
                label = AA.t("field_initial_damage"),
                type = "input",
                description = AA.t("desc_initial_damage_zero"),
                inputMode = "number",
                default = 0,
                condition = function(values)
                    return values.hasDamage == true
                end
            },
            {
                key = "damageTick",
                label = AA.t("field_tick_damage"),
                type = "input",
                description = AA.t("desc_tick_damage_dot"),
                inputMode = "number",
                default = 0,
                condition = function(values)
                    return values.hasDamage == true
                end
            },
            {
                key = "damageTicks",
                label = AA.t("field_number_of_ticks"),
                type = "input",
                description = AA.t("desc_ticks_number_dot"),
                inputMode = "number",
                default = 0,
                condition = function(values)
                    return values.hasDamage == true
                end
            },
            {
                key = "isBleed",
                label = AA.t("field_is_bleed"),
                type = "checkbox",
                description = AA.t("desc_is_bleed"),
                default = false,
                condition = function(values)
                    return values.hasDamage == true and values.damage == "physical" and values.damageTicks and values.damageTicks > 0
                end
            },
            {
                key = "stacks",
                label = AA.t("field_scales_with_stacks"),
                type = "checkbox",
                description = AA.t("desc_scales_stacks"),
                default = false,
                condition = function(values)
                    return values.hasDamage == true and values.damageTick and values.damageTick > 0
                end
            }
        },
        defaultList = AA.defaultLists.pveDebuffs
    })
end)

lists:Row(function(row)
    row:List({
        text = AA.t("party_damage"),
        var = "party_damage",
        listType = "spell",
        lastUpdated = "02 Oct",
        fields = {
            {
                key = "instance",
                label = AA.t("field_instance"),
                type = "input",
                description = AA.t("desc_instance_filter"),
                inputMode = "text",
                default = "",
                filter = true
            },
            {
                key = "delay",
                label = AA.t("field_delay"),
                type = "slider",
                description = AA.t("desc_delay_damage"),
                min = -20,
                max = 20,
                step = 0.1,
                default = 0,
                valueType = "s"
            },
            {
                key = "move",
                label = AA.t("field_need_to_move"),
                type = "checkbox",
                description = AA.t("desc_need_movement"),
                default = false
            },
            {
                key = "instant",
                label = AA.t("field_instant_cast"),
                type = "checkbox",
                description = AA.t("desc_instant_cast"),
                default = false
            },
            {
                key = "duration",
                label = AA.t("field_effect_duration"),
                type = "slider",
                description = AA.t("desc_duration_effect"),
                min = 0,
                max = 20,
                step = 1,
                default = 3,
                valueType = "s",
                condition = function(values)
                    -- Show for instant spells OR when there are damage ticks
                    return values.instant == true or (values.hasDamage == true and values.damageTicks and values.damageTicks > 0)
                end
            },
            {
                key = "damage",
                label = AA.t("field_damage_type"),
                type = "dropdown",
                description = AA.t("desc_damage_type_party"),
                options = {
                    { value = "physical", label = AA.t("opt_physical") },
                    { value = "magic", label = AA.t("opt_magic") },
                    { value = "physical_magic", label = AA.t("opt_physical_magic_dot") },
                    { value = "magic_physical", label = AA.t("opt_magic_physical_dot") },
                },
                default = "magic",
                filter = true
            },
            {
                key = "hasDamage",
                label = AA.t("field_has_damage_values"),
                type = "checkbox",
                description = AA.t("desc_track_damage"),
                default = false
            },
            {
                key = "damageInitial",
                label = AA.t("field_initial_damage"),
                type = "input",
                description = AA.t("desc_initial_damage"),
                inputMode = "number",
                default = 0,
                condition = function(values)
                    return values.hasDamage == true
                end
            },
            {
                key = "associatedDebuff",
                label = AA.t("field_associated_debuff"),
                type = "input",
                description = AA.t("desc_associated_debuff"),
                inputMode = "number",
                default = 0,
                optional = true,
                condition = function(values)
                    return values.hasDamage == true
                end
            },
            {
                key = "damageTick",
                label = AA.t("field_tick_damage"),
                type = "input",
                description = AA.t("desc_tick_damage"),
                inputMode = "number",
                default = 0,
                condition = function(values)
                    return values.hasDamage == true and (not values.associatedDebuff or values.associatedDebuff == 0)
                end
            },
            {
                key = "damageTicks",
                label = AA.t("field_number_of_ticks"),
                type = "input",
                description = AA.t("desc_ticks_number"),
                inputMode = "number",
                default = 0,
                condition = function(values)
                    return values.hasDamage == true and (not values.associatedDebuff or values.associatedDebuff == 0)
                end
            },
            {
                key = "isBleed",
                label = AA.t("field_is_bleed"),
                type = "checkbox",
                description = AA.t("desc_is_bleed"),
                default = false,
                condition = function(values)
                    return values.hasDamage == true and values.damage == "physical" and values.damageTicks and values.damageTicks > 0
                end
            }
        },
        defaultList = AA.defaultLists.partyDamage
    })

    row:List({
        text = AA.t("busters"),
        var = "tank_busters",
        listType = "spell",
        lastUpdated = "02 Oct",
        fields = {
            {
                key = "instance",
                label = AA.t("field_instance"),
                type = "input",
                description = AA.t("desc_instance_dungeon"),
                inputMode = "text",
                default = "",
                filter = true
            },
            {
                key = "damage",
                label = AA.t("field_damage_type"),
                type = "dropdown",
                description = AA.t("desc_damage_type_buster"),
                options = {
                    { value = "physical", label = AA.t("opt_physical") },
                    { value = "magic", label = AA.t("opt_magic") },
                    { value = "physical_magic", label = AA.t("opt_physical_magic_dot") },
                    { value = "magic_physical", label = AA.t("opt_magic_physical_dot") },
                },
                default = "physical",
                filter = true
            },
            {
                key = "instant",
                label = AA.t("field_instant_cast"),
                type = "checkbox",
                description = AA.t("desc_instant_cast"),
                default = false
            },
            {
                key = "duration",
                label = AA.t("field_effect_duration"),
                type = "slider",
                description = AA.t("desc_duration_effect"),
                min = 0,
                max = 20,
                step = 1,
                default = 3,
                valueType = "s",
                condition = function(values)
                    -- Show for instant spells OR when there are damage ticks
                    return values.instant == true or (values.hasDamage == true and values.damageTicks and values.damageTicks > 0)
                end
            },
            {
                key = "delay",
                label = AA.t("field_delay"),
                type = "slider",
                description = AA.t("desc_adjust_delay"),
                min = -20,
                max = 20,
                step = 0.1,
                default = 0,
                valueType = "s"
            },
            {
                key = "hasDamage",
                label = AA.t("field_has_damage_values"),
                type = "checkbox",
                description = AA.t("desc_track_damage"),
                default = false
            },
            {
                key = "damageInitial",
                label = AA.t("field_initial_damage"),
                type = "input",
                description = AA.t("desc_initial_damage"),
                inputMode = "number",
                default = 0,
                condition = function(values)
                    return values.hasDamage == true
                end
            },
            {
                key = "associatedDebuff",
                label = AA.t("field_associated_debuff"),
                type = "input",
                description = AA.t("desc_associated_debuff"),
                inputMode = "number",
                default = 0,
                optional = true,
                condition = function(values)
                    return values.hasDamage == true
                end
            },
            {
                key = "damageTick",
                label = AA.t("field_tick_damage"),
                type = "input",
                description = AA.t("desc_tick_damage"),
                inputMode = "number",
                default = 0,
                condition = function(values)
                    return values.hasDamage == true and (not values.associatedDebuff or values.associatedDebuff == 0)
                end
            },
            {
                key = "damageTicks",
                label = AA.t("field_number_of_ticks"),
                type = "input",
                description = AA.t("desc_ticks_number"),
                inputMode = "number",
                default = 0,
                condition = function(values)
                    return values.hasDamage == true and (not values.associatedDebuff or values.associatedDebuff == 0)
                end
            },
            {
                key = "isBleed",
                label = AA.t("field_is_bleed"),
                type = "checkbox",
                description = AA.t("desc_is_bleed"),
                default = false,
                condition = function(values)
                    return values.hasDamage == true and values.damage == "physical" and values.damageTicks and values.damageTicks > 0
                end
            }
        },
        defaultList = AA.defaultLists.tankBusters
    })
end)

lists:List({
    text = AA.t("interrupts"),
    var = "pve_interrupts",
    listType = "spell",
    lastUpdated = "16 Sep",
    fields = {
        {
            key = "instance",
            label = AA.t("field_instance"),
            type = "input",
            description = AA.t("desc_instance_dungeon"),
            inputMode = "text",
            default = "",
            filter = true
        }
    },
    defaultList = AA.defaultLists.pveInterrupts
})

lists:Sep()

lists:Text({
    text = "Internal",
    size = 12,
    paddingBottom = 5
})

lists:Row(function(row)
    row:List({
        text = "Combat Exceptions",
        var = "combat_exceptions",
        listType = "number",
        lastUpdated = "10 Nov",
        fields = {},
        defaultList = AA.defaultLists.combatExceptions
    })

    row:List({
        text = "Unit Blacklist",
        var = "unit_blacklist",
        listType = "number",
        lastUpdated = "10 Nov",
        fields = {},
        defaultList = AA.defaultLists.unitBlacklist
    })
end)
