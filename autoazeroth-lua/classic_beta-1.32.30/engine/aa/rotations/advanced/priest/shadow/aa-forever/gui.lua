-- Priest Shadow (Forever) -- gui.lua
-- LOADS THIRD, after spells.lua and talents.lua. The settings window.
--
-- EVERY VAR HERE IS READ BY actor.lua, AND VICE VERSA (tools/check_bijection.py).
-- The unique UI name below is what keys the saved settings.
--
-- Defaults follow Method's WoW Forever Shadow Priest pages (patch 1.60.1, 4 Nov
-- 2026): Mind Blast pre-cast, Shadow Word: Pain when it has under 3 seconds,
-- Devouring Plague, Mind Blast, Shadow Word: Death, Mind Flay, Vampiric Embrace
-- when healing matters.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then return end

-- A settings window for a rotation that cannot run is noise in the panel.
local okClass, class = pcall(function()
    return C.player and C.player.class
end)
if okClass and type(class) == "string" and class ~= "PRIEST" then return end

local ui, settings, cmd = AA.UI:New("Shadow Priest (Forever)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd

local BR = string.char(10) .. string.char(10)

-- === DAMAGE ==============================================================

local tabDmg = ui:Tab("Damage")

tabDmg:Text({ text = "Method's priority", header = true, size = 14 })
tabDmg:Text({
    text = "Mind Blast (pre-cast) > Shadow Word: Pain (under 3 s) > Devouring "
        .. "Plague > Mind Blast > Shadow Word: Death > Mind Flay. If a monster "
        .. "will die before a dot pays back, skip the dot.",
})
tabDmg:Checkbox({
    text = "Open with Mind Blast",
    var = "spr_open_mind_blast", default = true,
    tooltip = "Method: pre-cast Mind Blast. On a fresh target with no Shadow "
        .. "Word: Pain on it, Mind Blast goes first. Untick it when threat is "
        .. "an issue (the guide says to skip the pre-cast then).",
})
tabDmg:Checkbox({
    text = "Shadow Word: Pain",
    var = "spr_swp", default = true,
})
tabDmg:Slider({
    text = "Refresh Shadow Word: Pain under",
    var = "spr_swp_refresh", min = 0, max = 8, step = 0.5, default = 3,
    percentage = false, valueType = "s",
    tooltip = "Method: re-apply when it has less than 3 seconds left. A dot "
        .. "whose time cannot be read counts as up, never as missing.",
})
tabDmg:Checkbox({
    text = "Devouring Plague",
    var = "spr_devouring_plague", default = true,
    tooltip = "Baseline in Forever (level 20). Method: with Devouring "
        .. "Contagion it spreads to up to two more targets with the remaining "
        .. "duration, so put it on a target that will die soon.",
})
tabDmg:Slider({
    text = "Refresh Devouring Plague under",
    var = "spr_dp_refresh", min = 0, max = 8, step = 0.5, default = 2,
    percentage = false, valueType = "s",
})
tabDmg:Checkbox({
    text = "Mind Blast",
    var = "spr_mind_blast", default = true,
})
tabDmg:Checkbox({
    text = "Shadow Word: Death",
    var = "spr_shadow_word_death", default = true,
    tooltip = "Baseline in Forever (rank 1 at level 32 in Method's levelling "
        .. "table). Cast off cooldown.",
})
tabDmg:Slider({
    text = "Death only above your health",
    var = "spr_swd_min_hp", min = 0, max = 90, step = 5, default = 40,
    percentage = true,
    tooltip = "UNVERIFIED mechanic: Shadow Word: Death has hurt its caster "
        .. "when the target survives in other versions. This client's rules "
        .. "for it are not documented here, so it will not fire below this "
        .. "much of your own health. Unreadable health counts as safe.",
})
tabDmg:Checkbox({
    text = "Mind Flay",
    var = "spr_mind_flay", default = true,
    tooltip = "The filler. A talent; before you have it the filler is Smite "
        .. "or the wand.",
})
tabDmg:Checkbox({
    text = "Vampiric Embrace",
    var = "spr_vampiric_embrace", default = true,
    tooltip = "Method: whenever the healing is relevant, ideally after the "
        .. "dots. Applied once per target, in a group.",
})
tabDmg:Checkbox({
    text = "...also when solo",
    var = "spr_ve_solo", default = false,
    tooltip = "Solo the healing is small; off by default.",
})
tabDmg:Checkbox({
    text = "Smite as the filler before Mind Flay",
    var = "spr_smite_filler", default = true,
})

tabDmg:Sep()
tabDmg:Text({ text = "When the target is not worth a dot", header = true, size = 14 })
tabDmg:Slider({
    text = "No dots under target health",
    var = "spr_dot_min_hp", min = 0, max = 60, step = 5, default = 25,
    percentage = true,
    tooltip = "Method: do not dot a monster that dies before it pays back. A "
        .. "target whose health cannot be read is dotted anyway.",
})
tabDmg:Slider({
    text = "No dots under time-to-die",
    var = "spr_dot_min_ttd", min = 0, max = 30, step = 1, default = 6,
    percentage = false, valueType = "s",
    tooltip = "Only when the framework can estimate time to die; no estimate "
        .. "means no restriction.",
})
tabDmg:Checkbox({
    text = "Shadow Word: Pain on other enemies",
    var = "spr_multidot", default = false,
    tooltip = "Method (cleave): keep Shadow Word: Pain on as many targets as "
        .. "possible. OFF by default: it changes your target and then selects "
        .. "the first one again, and that re-select is not verified in game. "
        .. "Only enemies already in combat, found through nameplates.",
})
tabDmg:Slider({
    text = "Most targets to keep it on",
    var = "spr_multidot_max", min = 2, max = 6, step = 1, default = 3,
    percentage = false,
})
tabDmg:Slider({
    text = "Other enemies within",
    var = "spr_multidot_range", min = 10, max = 40, step = 1, default = 30,
    percentage = false, valueType = "yd",
})

tabDmg:Sep()
tabDmg:Text({ text = "Mana and the wand", header = true, size = 14 })
tabDmg:Checkbox({
    text = "Shoot (wand)",
    var = "spr_wand", default = true,
    tooltip = "Method's levelling guide: the wand is the damage until Mind "
        .. "Flay and Shadowform, and the filler whenever mana is low. Needs a "
        .. "wand equipped.",
})
tabDmg:Slider({
    text = "Wand instead of Mind Flay under",
    var = "spr_wand_mana", min = 0, max = 60, step = 5, default = 20,
    percentage = true,
})
tabDmg:Slider({
    text = "Stop spending under",
    var = "spr_mana_floor", min = 0, max = 40, step = 5, default = 8,
    percentage = true,
    tooltip = "Below this only the wand fires. Unreadable mana counts as above.",
})
tabDmg:Slider({
    text = "Opening range",
    var = "spr_open_range", min = 15, max = 40, step = 1, default = 30,
    percentage = false, valueType = "yd",
    tooltip = "A hostile target inside this skips the out-of-combat upkeep.",
})

-- === SHADOWFORM AND SURVIVAL =============================================

local tabSurv = ui:Tab("Survival")

tabSurv:Checkbox({
    text = "Keep Shadowform up",
    var = "spr_shadowform", default = true,
    tooltip = "Method: 50% mana cost reduction on Shadow spells and double "
        .. "critical damage. Shadowform is a TOGGLE, so the rotation recasts it "
        .. "only when the form bar AND the aura both say it is off, and never "
        .. "twice inside six seconds."
        .. BR .. "While it is up Holy spells (every heal) are blocked; "
        .. "Power Word: Shield is not (Method).",
})
tabSurv:Checkbox({
    text = "Power Word: Shield",
    var = "spr_pws", default = true,
    tooltip = "Castable without dropping Shadowform. The rotation will not "
        .. "re-shield inside 15 seconds (Weakened Soul), which it remembers "
        .. "itself because nothing on this client reads that debuff.",
})
tabSurv:Slider({
    text = "Shield below",
    var = "spr_pws_hp", min = 20, max = 100, step = 5, default = 70,
    percentage = true,
})
tabSurv:Checkbox({
    text = "Shield before pulling",
    var = "spr_preshield", default = true,
    tooltip = "Method's levelling guide: pre-cast Power Word: Shield. It also "
        .. "reduces casting pushback. Only with a hostile inside the opening "
        .. "range, so it is not spent on an empty road.",
})
tabSurv:Checkbox({
    text = "Heal yourself out of Shadowform",
    var = "spr_self_heal", default = true,
    tooltip = "Lesser Heal / Heal / Flash Heal, only while the form bar says "
        .. "Shadowform is OFF (before level 40, or after you cancel it). In the "
        .. "form every heal is refused, so the rotation does not try.",
})
tabSurv:Slider({
    text = "Heal below",
    var = "spr_self_heal_hp", min = 10, max = 90, step = 5, default = 55,
    percentage = true,
})
tabSurv:Slider({
    text = "Flash Heal below",
    var = "spr_flash_hp", min = 5, max = 70, step = 5, default = 35,
    percentage = true,
})
tabSurv:Checkbox({
    text = "Fade",
    var = "spr_fade", default = true,
    tooltip = "In a group only: drops threat so the tank keeps the monster.",
})
tabSurv:Slider({
    text = "Fade below your health",
    var = "spr_fade_hp", min = 10, max = 90, step = 5, default = 50,
    percentage = true,
})
tabSurv:Checkbox({
    text = "Psychic Scream",
    var = "spr_scream", default = true,
})
tabSurv:Slider({
    text = "Scream below your health",
    var = "spr_scream_hp", min = 5, max = 80, step = 5, default = 30,
    percentage = true,
})
tabSurv:Slider({
    text = "...or with this many enemies",
    var = "spr_scream_adds", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
})
tabSurv:Slider({
    text = "Count enemies within",
    var = "spr_aoe_range", min = 5, max = 20, step = 1, default = 10,
    percentage = false, valueType = "yd",
    tooltip = "An enemy whose distance cannot be read is not counted.",
})
tabSurv:Checkbox({
    text = "Desperate Prayer (Dwarf)",
    var = "spr_racial_panic", default = true,
})
tabSurv:Slider({
    text = "Desperate Prayer below",
    var = "spr_racial_panic_hp", min = 5, max = 80, step = 5, default = 25,
    percentage = true,
})

-- === BUFFS AND UTILITY ===================================================

local tabUtil = ui:Tab("Buffs and Utility")

tabUtil:Text({ text = "Kept up out of combat", header = true, size = 14 })
tabUtil:Text({
    text = "Only re-applied when the buff is confirmed ABSENT; a buff that "
        .. "cannot be read counts as up. A raid Prayer satisfies the single "
        .. "version. Method: Fortitude on every raid member, Spirit on every "
        .. "member with a mana bar.",
})
tabUtil:Checkbox({
    text = "Power Word: Fortitude",
    var = "spr_fortitude", default = true,
})
tabUtil:Checkbox({
    text = "Inner Fire",
    var = "spr_inner_fire", default = true,
})
tabUtil:Checkbox({
    text = "Divine Spirit",
    var = "spr_divine_spirit", default = true,
    tooltip = "Baseline in Forever (level 30).",
})
tabUtil:Checkbox({
    text = "Shadow Protection",
    var = "spr_shadow_prot", default = false,
    tooltip = "Method: situational, for shadow damage or shadow debuffs.",
})
tabUtil:Checkbox({
    text = "Fear Ward on yourself",
    var = "spr_fear_ward", default = false,
    tooltip = "Method puts it on tanks; this bundle has no tank model, so the "
        .. "only safe target is you. Off by default.",
})
tabUtil:Checkbox({
    text = "Buff the group",
    var = "spr_group_buffs", default = true,
    tooltip = "Cast the single-target buffs on group members missing them, "
        .. "out of combat, one every two seconds.",
})
tabUtil:Checkbox({
    text = "Use the Prayer versions",
    var = "spr_prayers", default = false,
    tooltip = "Need Sacred Candles; a refused cast is retried every ten seconds.",
})

tabUtil:Sep()
tabUtil:Text({ text = "Utility", header = true, size = 14 })
tabUtil:Checkbox({
    text = "Silence",
    var = "spr_silence", default = true,
    tooltip = "The talent. Fires at a target the framework says should be "
        .. "interrupted (a caster mid-spell).",
})
tabUtil:Checkbox({
    text = "Racial self buff (Touch of Weakness / Shadowguard)",
    var = "spr_racial_buff", default = true,
    tooltip = "Undead level 10 / Troll level 20. Dark on any other race.",
})
tabUtil:Checkbox({
    text = "Hex of Weakness (Troll)",
    var = "spr_hex", default = true,
})

-- === BUILD ===============================================================

local tabBuild = ui:Tab("Build")
if AA.ClassicTalentView then AA.ClassicTalentView.AddTabFromNs(tabBuild, "PRIEST", ns) end

tabBuild:Text({ text = "Recommended talents (Method, WoW Forever)", header = true, size = 14 })
do
    local t = ns.talents
    if t and t.builds then
        for i = 1, #t.builds do
            local b = t.builds[i]
            tabBuild:Text({
                text = (b.key == t.primary and "PRIMARY  " or "") .. tostring(b.label)
                    .. "  (" .. tostring(b.split) .. ")" .. BR .. tostring(b.notes or ""),
            })
        end
    else
        tabBuild:Text({ text = "No talent data loaded." })
    end
end

return ui
