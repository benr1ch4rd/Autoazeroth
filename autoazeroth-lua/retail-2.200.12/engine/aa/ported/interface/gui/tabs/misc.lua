-- PORTED TO AA -- aa/ported/interface/gui/tabs/misc.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/interface/gui/tabs/misc.lua.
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

local misc = AA.workspace:Tab(AA.t("misc"))

local discordQueueIconTxt = AA.textureEscape([[Interface\Icons\INV_Letter_15]], 20)
misc:Checkbox({
    text = discordQueueIconTxt .. AA.t("discord_pvp_queue"),
    var = "discord_pvp_queue_notifications",
    default = false,
    tooltip = AA.t("tooltip_discord_queue")
})

misc:Checkbox({
    text = "Auto Spell Queue Window",
    var = "auto_spell_queue_window",
    default = true,
    tooltip = "Automatically adjusts SpellQueueWindow based on latency and tick rate. Disable to manage it yourself."
})

misc:DoubleSlider({
    text = AA.t("human_delay"),
    varMin = "human_delay_min",
    varMax = "human_delay_max",
    min = 0.05,
    max = 2.0,
    step = 0.05,
    defaultMin = 0.4,
    defaultMax = 0.7,
    valueType = "s",
    tooltip = AA.t("tooltip_human_delay")
})

misc:Sep()

misc:Text({
    text = AA.t("auto_face_header"),
    size = 12,
    paddingBottom = 5
})

misc:Text({
    text = AA.t("auto_face_note"),
    size = 9,
    paddingBottom = 6
})

misc:Checkbox({
    text = AA.t("auto_face"),
    var = "auto_face_enabled",
    default = true,
    tooltip = AA.t("tooltip_auto_face")
})

misc:Checkbox({
    text = AA.t("auto_face_end"),
    var = "auto_face_end_enabled",
    default = true,
    tooltip = AA.t("tooltip_auto_face_end")
})

misc:Checkbox({
    text = AA.t("face_back_after_cast"),
    var = "auto_face_back_enabled",
    default = true,
    tooltip = AA.t("tooltip_face_back_after_cast")
})

misc:Sep()

-- AA DEVIATION (owner 2026-11-30): the custom slash alias setting is removed.

misc:Checkbox({
    text = AA.t("disable_ui_auto_open"),
    var = "misc_disable_ui_auto_open",
    default = false,
    tooltip = AA.t("tooltip_disable_ui_auto_open"),
    onChange = function()
        AA.SaveConfig()
    end
})

misc:Sep()

misc:Text({
    text = "Auto Repair",
    size = 12,
    paddingBottom = 5
})

misc:Checkbox({
    text = "Enable Auto Repair",
    var = "auto_repair_enabled",
    default = false,
    tooltip = "Automatically repair gear when durability drops below threshold"
})

misc:Slider({
    text = "Durability Threshold",
    var = "auto_repair_threshold",
    min = 0,
    max = 100,
    step = 5,
    default = 50,
    valueType = "%",
    tooltip = "Repair when any item drops below this durability percentage"
})

misc:Sep()

misc:Dropdown({
    var = "auto_accept_invites",
    multi = false,
    tooltip = "Automatically accept party invites based on the selected criteria.",
    options = {
        { label = AA.colors.red .. "Disabled", value = "disabled" },
        { label = AA.colors.green .. "Accept Everyone", value = "everyone" },
        { label = AA.colors.blue .. "Accept Friends", value = "friends" },
        { label = AA.colors.orange .. "Accept Guild", value = "guild" },
        { label = AA.colors.purple .. "Accept Friends + Guild", value = "friends_guild" },
    },
    default = "disabled",
    header = AA.colors.white .. "Auto-Accept Party Invites",
    size = 12,
})

misc:Sep()

misc:Text({
    text = AA.t("pvp"),
    size = 12,
    paddingBottom = 5
})

misc:Checkbox({
    text = AA.t("enable_pvp_interrupts"),
    var = "pvp_interrupts_enabled",
    default = true,
    tooltip = AA.t("tooltip_enable_pvp_interrupts"),
})

misc:Slider({
    text = AA.t("channel_interrupt_delay"),
    var = "general_interrupt_cast_delay",
    min = 0.4,
    max = 1.6,
    step = 0.1,
    default = 0.4,
    valueType = "s",
    tooltip = AA.t("tooltip_channel_interrupt_delay"),
})

misc:Dropdown({
    var = "general_kick",
    multi = true,
    tooltip = AA.t("tooltip_interrupt_categories") .. "\n\n" ..
            AA.colors.pink .. AA.t("interrupt_category_cc") .. ":|r " .. AA.colors.white .. AA.t("interrupt_category_cc_desc") .. "\n" ..
            AA.colors.red .. AA.t("interrupt_category_damage") .. ":|r " .. AA.colors.white .. AA.t("interrupt_category_damage_desc") .. "\n" ..
            AA.colors.green .. AA.t("interrupt_category_heal") .. ":|r " .. AA.colors.white .. AA.t("interrupt_category_heal_desc") .. "\n" ..
            AA.colors.yellow .. AA.t("interrupt_category_beneficial") .. ":|r " .. AA.colors.white .. AA.t("interrupt_category_beneficial_desc") .. "\n" ..
            AA.colors.orange .. AA.t("interrupt_category_offensive") .. ":|r " .. AA.colors.white .. AA.t("interrupt_category_offensive_desc"),
    options = {
        { label = AA.colors.pink .. AA.t("interrupt_category_cc"), value = "cc" },
        { label = AA.colors.red .. AA.t("interrupt_category_damage"), value = "damage" },
        { label = AA.colors.green .. AA.t("interrupt_category_heal"), value = "heal" },
        { label = AA.colors.yellow .. AA.t("interrupt_category_beneficial"), value = "beneficial" },
        { label = AA.colors.orange .. AA.t("interrupt_category_offensive"), value = "offensive" },
    },
    default = {
        "cc",
        "damage",
        "heal",
        "beneficial",
        "offensive",
    },
    placeholder = AA.t("interrupt_categories_placeholder"),
    header = AA.t("interrupt_categories"),
})

misc:Dropdown({
    var = "pvp_trusted_evade_party",
    multi = true,
    tooltip = AA.t("tooltip_trust_party_evade_interrupts"),
    options = {
        { label = AA.colors.red .. AA.t("arena_party_1"), value = "party1" },
        { label = AA.colors.yellow .. AA.t("arena_party_2"), value = "party2" },
        { label = AA.colors.blue .. AA.t("arena_party_3"), value = "party3" },
    },
    default = {},
    header = AA.t("trust_party_evade"),
    size = 12,
})

misc:Sep()

misc:Text({
    text = AA.t("pve"),
    size = 12,
    paddingBottom = 5
})

misc:Checkbox({
    text = AA.t("enable_pve_event_tracer"),
    var = "pve_event_tracer",
    default = false
})

misc:Checkbox({
    text = AA.t("enable_pve_survival_tracer"),
    var = "pve_survival_tracer",
    default = false
})

misc:Dropdown({
    var = "pve_integration",
    multi = false,
    tooltip = AA.t("tooltip_pve_integration"),
    options = {
        { label = AA.colors.gray .. "None", value = "none" },
        { label = AA.colors.purple .. "DBM", value = "dbm" },
        { label = AA.colors.orange .. "Big Wigs", value = "bigwigs" },
        { label = AA.colors.blue .. "Blizzard", value = "blizzard" },
    },
    default = "bigwigs",
    header = AA.colors.white .. "PvE Integration",
    size = 12,
})

misc:Slider({
    text = "Object Distance",
    var = "pve_object_distance",
    min = 40,
    max = 500,
    step = 10,
    default = 100,
    valueType = "yd",
    tooltip = AA.t("tooltip_pve_object_distance"),
})
