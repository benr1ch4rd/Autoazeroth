-- Paladin Retribution (Forever) -- gui.lua
-- TIER 1. The settings window. Every var here is read by actor.lua and vice versa
-- (python tools/check_bijection.py). Tooltips are deliberately short.
-- Source: Method WoW Forever Retribution Paladin guide, https://www.method.gg/wow-forever/class-guides/retribution-paladin (+ /talents, /rotation-and-playstyle, /bis-gear-and-stats), fetched 2026-11-16, patch 1.60.1

local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then return end

-- A settings window for a rotation that cannot run is noise in the panel.
local okClass, class = pcall(function()
    return C.player and C.player.class
end)
if okClass and type(class) == "string" and class ~= "PALADIN" then return end

local ui, settings, cmd = AA.UI:New("Paladin Retribution (Forever)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd


-- === BUILD TAB: THE RECOMMENDED TALENTS ==================================
-- Rendered from talents.lua, which holds the Method builds as data. There is no
-- classic talent applier in the tree yet (AA.ClassicTalentBuilds has no consumer),
-- so this tab TELLS the player what to take; it does not click anything.
local tabBuild = ui:Tab("Build")
if AA.ClassicTalentView then AA.ClassicTalentView.AddTabFromNs(tabBuild, "PALADIN", ns) end
tabBuild:Text({ text = "Recommended talents", header = true, size = 14 })
tabBuild:Text({
    text = "From Method, WoW Forever class guides. 51 points, one per level from 10 to 60. "
        .. "Take them in the order listed.",
    size = 11,
})
for _, b in ipairs(ns.talentBuilds or {}) do
    tabBuild:Sep()
    tabBuild:Text({ text = b.name .. "  (" .. b.split .. " Holy / Prot / Ret)", header = true, size = 13 })
    tabBuild:Text({ text = b.when, size = 11 })
    local line, count = "", 0
    for _, entry in ipairs(b.summary) do
        line = (line == "") and entry or (line .. ", " .. entry)
        count = count + 1
        if count == 4 then
            tabBuild:Text({ text = line, size = 11 })
            line, count = "", 0
        end
    end
    if line ~= "" then tabBuild:Text({ text = line, size = 11 }) end
end


local tab1 = ui:Tab("Rotation")

tab1:Text({ text = "Build and single target", header = true, size = 14 })
tab1:Dropdown({
    text = "Talent build",
    var = "palr_build", default = "auto",
    options = {
        { value = "auto", label = "Auto - read it off my spellbook" },
        { value = "deep", label = "Deep Retribution - Seal of Command, Unsealed Wrath" },
        { value = "shock", label = "Holy Shock DPS - Seal of Righteousness, Holy Shock" },
    },
    tooltip = "Picks the priority list. Auto uses Deep Retribution if Unsealed "
        .. "Wrath is known, Holy Shock DPS if only Holy Shock is.",
})
tab1:Checkbox({
    text = "Start melee auto attacks",
    var = "palr_auto_attack", default = true,
    tooltip = "Starts swinging once the target is in melee range. Your seals proc "
        .. "off the swing.",
})
tab1:Checkbox({
    text = "Judgement",
    var = "palr_judgement", default = true,
    tooltip = "Judgement on cooldown. It does not use up your seal on this build.",
})
tab1:Slider({
    text = "Judgement mana floor",
    var = "palr_judgement_mana", min = 0, max = 100, step = 5, default = 15,
    percentage = true,
    tooltip = "Will not judge below this mana.",
})
tab1:Checkbox({
    text = "Only judge while a seal is up",
    var = "palr_judgement_needs_seal", default = true,
    tooltip = "A judgement with no seal active does nothing.",
})
tab1:Checkbox({
    text = "Swift Judgement",
    var = "palr_swift_judgement", default = true,
    tooltip = "Free, 60 second cooldown. Used only while Judgement is on "
        .. "cooldown, to bring the next one sooner.",
})
tab1:Checkbox({
    text = "Holy Strike",
    var = "palr_holy_strike", default = true,
    tooltip = "Holy Strike on cooldown.",
})
tab1:Checkbox({
    text = "Holy Shock",
    var = "palr_holy_shock", default = true,
    tooltip = "Holy Shock on cooldown. Part of the Holy Shock DPS build only.",
})
tab1:Slider({
    text = "Holy Shock mana floor",
    var = "palr_holy_shock_mana", min = 0, max = 100, step = 5, default = 30,
    percentage = true,
    tooltip = "Will not cast Holy Shock below this mana.",
})
tab1:Checkbox({
    text = "Exorcism",
    var = "palr_exorcism", default = true,
    tooltip = "Used on cooldown against undead and demons.",
})
tab1:Checkbox({
    text = "Exorcism on undead and demons only",
    var = "palr_exorcism_undead_only", default = true,
    tooltip = "Skips Exorcism on anything the client says is another type. An "
        .. "unreadable type still tries.",
})
tab1:Checkbox({
    text = "Hammer of Wrath",
    var = "palr_hammer_of_wrath", default = true,
    tooltip = "Execute: used when the target is low.",
})
tab1:Slider({
    text = "Hammer of Wrath below",
    var = "palr_how_hp", min = 5, max = 40, step = 5, default = 20,
    percentage = true,
    tooltip = "Target health percent.",
})
tab1:Slider({
    text = "Mana floor for damage spells",
    var = "palr_mana_floor", min = 0, max = 100, step = 5, default = 25,
    percentage = true,
    tooltip = "Below this mana the rotation stops spending on Holy Strike, "
        .. "Exorcism, Hammer of Wrath and the area spells, and just swings.",
})

local tab2 = ui:Tab("Seals")

tab2:Text({ text = "Seals and Unsealed Wrath", header = true, size = 14 })
tab2:Dropdown({
    text = "Seal to keep up",
    var = "palr_seal_pick", default = "auto",
    options = {
        { value = "auto", label = "Auto - Command (deep) or Righteousness (shock)" },
        { value = "command", label = "Seal of Command - Ret talent" },
        { value = "righteousness", label = "Seal of Righteousness" },
        { value = "wisdom", label = "Seal of Wisdom - level 38" },
        { value = "light", label = "Seal of Light - level 30" },
        { value = "martyrdom", label = "Seal of Martyrdom - rune" },
        { value = "none", label = "None - do not manage my seal" },
    },
    tooltip = "The seal kept up in combat. A seal you cannot cast falls back to "
        .. "Command, then Righteousness.",
})
tab2:Slider({
    text = "Re-seal when less than this is left",
    var = "palr_seal_refresh", min = 0, max = 15, step = 1, default = 4,
    percentage = false, valueType = "s",
    tooltip = "Seals last 30 seconds. 0 means only re-seal once it has actually "
        .. "gone.",
})
tab2:Slider({
    text = "Seal mana floor",
    var = "palr_seal_mana", min = 0, max = 60, step = 5, default = 5,
    percentage = true,
    tooltip = "Will not re-seal below this mana. Kept low: the seal is most of "
        .. "your damage.",
})
tab2:Checkbox({
    text = "Keep the seal up out of combat too",
    var = "palr_seal_ooc", default = false,
    tooltip = "Re-seals while you walk around. Costs mana every 30 seconds, so "
        .. "off by default.",
})
tab2:Checkbox({
    text = "Seal before a pull",
    var = "palr_seal_prepull", default = true,
    tooltip = "Seals out of combat only while you have an enemy selected.",
})
tab2:Sep()
tab2:Checkbox({
    text = "Swap seals at Unsealed Wrath stacks",
    var = "palr_unsealed_wrath", default = true,
    tooltip = "At the stack count below, switches to Seal of Righteousness to "
        .. "release the stored damage, then back. Deep Retribution only.",
})
tab2:Slider({
    text = "Release at stacks",
    var = "palr_uw_stacks", min = 1, max = 5, step = 1, default = 3,
    percentage = false,
    tooltip = "Method says 3.",
})
tab2:Slider({
    text = "Hold Righteousness for at most",
    var = "palr_uw_hold", min = 2, max = 8, step = 1, default = 4,
    percentage = false, valueType = "s",
    tooltip = "The swap back happens when the stacks read zero, or after this "
        .. "long, whichever comes first.",
})

local tab3 = ui:Tab("Area")

tab3:Text({ text = "Multiple enemies", header = true, size = 14 })
tab3:Slider({
    text = "Count enemies within",
    var = "palr_aoe_range", min = 5, max = 12, step = 1, default = 8,
    percentage = false,
    tooltip = "Yards around you, for every area rule below.",
})
tab3:Slider({
    text = "Area rotation from this many enemies",
    var = "palr_aoe_adds", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "At this many enemies Consecration moves to the top of the list and "
        .. "the area runes unlock.",
})
tab3:Checkbox({
    text = "Consecration",
    var = "palr_consecration", default = true,
    tooltip = "Ground damage around you. Only the first four targets take its "
        .. "full damage.",
})
tab3:Slider({
    text = "Consecration needs enemies",
    var = "palr_consecration_adds", min = 1, max = 6, step = 1, default = 1,
    percentage = false,
    tooltip = "Method: use it on a single target too, unless mana is a problem. "
        .. "Raise this to save mana.",
})
tab3:Slider({
    text = "Consecration mana floor",
    var = "palr_consecration_mana", min = 0, max = 100, step = 5, default = 45,
    percentage = true,
    tooltip = "Will not cast it below this mana.",
})
tab3:Checkbox({
    text = "Divine Storm",
    var = "palr_divine_storm", default = true,
    tooltip = "Rune ability. Only used at the area threshold, and only if you "
        .. "have it.",
})
tab3:Checkbox({
    text = "Hammer of the Righteous",
    var = "palr_hammer_righteous", default = true,
    tooltip = "Melee area ability. Only at the area threshold, and only if you "
        .. "have it.",
})
tab3:Checkbox({
    text = "Holy Wrath",
    var = "palr_holy_wrath", default = false,
    tooltip = "A long cast on a 60 second cooldown. Off by default.",
})

local tab4 = ui:Tab("Cooldowns")

tab4:Text({ text = "Avenging Wrath", header = true, size = 14 })
tab4:Checkbox({
    text = "Avenging Wrath",
    var = "palr_avenging_wrath", default = true,
    tooltip = "Rune burst cooldown. Held for a worthwhile target, see below.",
})
tab4:Slider({
    text = "Not below target health",
    var = "palr_awrath_hp", min = 10, max = 100, step = 5, default = 50,
    percentage = true,
    tooltip = "Never on something that is already dying.",
})
tab4:Slider({
    text = "Use at this many enemies",
    var = "palr_awrath_adds", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "Enough enemies in range is enough reason.",
})
tab4:Slider({
    text = "Or a target with this many times my health",
    var = "palr_awrath_ratio", min = 1, max = 6, step = 1, default = 2,
    percentage = false,
    tooltip = "A boss or elite has several times your health. Both this and the "
        .. "enemy count are checked.",
})

local tab5 = ui:Tab("Survival")

tab5:Text({ text = "Self healing", header = true, size = 13 })
tab5:Checkbox({
    text = "Emergency heal",
    var = "palr_emergency_heal", default = true,
    tooltip = "Below the health slider and above the mana slider, stops what you "
        .. "are casting and heals yourself.",
})
tab5:Slider({
    text = "Emergency heal below",
    var = "palr_emergency_hp", min = 5, max = 80, step = 5, default = 35,
    percentage = true,
    tooltip = "Your health percent.",
})
tab5:Slider({
    text = "Emergency heal needs mana above",
    var = "palr_emergency_mana", min = 0, max = 60, step = 5, default = 15,
    percentage = true,
    tooltip = "Will not emergency heal below this mana.",
})
tab5:Dropdown({
    text = "Heal to use",
    var = "palr_emergency_spell", default = "auto",
    options = {
        { value = "auto", label = "Auto - Flash of Light in a fight, Holy Light out of it" },
        { value = "flash", label = "Flash of Light - fast, efficient" },
        { value = "holy", label = "Holy Light - slow, big" },
    },
    tooltip = "Which heal the emergency and top-up casts use.",
})
tab5:Checkbox({
    text = "Top up between fights",
    var = "palr_topup", default = true,
    tooltip = "Heals you out of combat when below the slider, so you start the "
        .. "next pull healthy.",
})
tab5:Slider({
    text = "Top up below",
    var = "palr_topup_hp", min = 10, max = 95, step = 5, default = 70,
    percentage = true,
    tooltip = "Your health percent.",
})
tab5:Sep()
tab5:Text({ text = "Panic buttons", header = true, size = 13 })
tab5:Checkbox({
    text = "Divine Protection",
    var = "palr_divine_protection", default = true,
    tooltip = "Damage reduction for a few seconds when your health is low.",
})
tab5:Slider({
    text = "Divine Protection below",
    var = "palr_divine_protection_hp", min = 5, max = 80, step = 5, default = 35,
    percentage = true,
    tooltip = "Your health percent.",
})
tab5:Checkbox({
    text = "Divine Shield",
    var = "palr_divine_shield", default = true,
    tooltip = "The bubble. Used when your health is very low.",
})
tab5:Slider({
    text = "Divine Shield below",
    var = "palr_divine_shield_hp", min = 5, max = 60, step = 5, default = 20,
    percentage = true,
    tooltip = "Your health percent.",
})
tab5:Checkbox({
    text = "Lay on Hands",
    var = "palr_lay_on_hands", default = true,
    tooltip = "A full heal on a long cooldown, the last resort.",
})
tab5:Slider({
    text = "Lay on Hands below",
    var = "palr_lay_on_hands_hp", min = 5, max = 40, step = 1, default = 12,
    percentage = true,
    tooltip = "Your health percent.",
})

local tab6 = ui:Tab("Utility")

tab6:Text({ text = "Aura and blessing", header = true, size = 14 })
tab6:Dropdown({
    text = "Aura",
    var = "palr_aura_pick", default = "retribution",
    options = {
        { value = "none", label = "None - do not manage my aura" },
        { value = "devotion", label = "Devotion Aura - armour" },
        { value = "retribution", label = "Retribution Aura - hurts what hits you" },
        { value = "concentration", label = "Concentration Aura - no casting pushback" },
    },
    tooltip = "Keeps this aura up. Auras are permanent, so it costs one cast per "
        .. "login. Only one can be active.",
})
tab6:Dropdown({
    text = "Blessing",
    var = "palr_blessing_pick", default = "kings",
    options = {
        { value = "none", label = "None - do not manage blessings" },
        { value = "kings", label = "Blessing of Kings - all stats" },
        { value = "might", label = "Blessing of Might - attack power" },
        { value = "wisdom", label = "Blessing of Wisdom - mana" },
        { value = "light", label = "Blessing of Light - healing taken" },
    },
    tooltip = "The blessing to keep on yourself and, if ticked below, on your "
        .. "party. Greater Blessings from another paladin count as present.",
})
tab6:Checkbox({
    text = "Bless myself",
    var = "palr_blessing_self", default = true,
    tooltip = "Keeps the chosen blessing on you.",
})
tab6:Checkbox({
    text = "Bless the party out of combat",
    var = "palr_blessing_party", default = true,
    tooltip = "Casts the chosen blessing on party members who lack it. Out of "
        .. "combat only, and only on players.",
})
tab6:Slider({
    text = "Wait between blessing attempts",
    var = "palr_blessing_gap", min = 15, max = 300, step = 15, default = 60,
    percentage = false, valueType = "s",
    tooltip = "Minimum time before the same member is blessed again. Stops a "
        .. "refused blessing from being retried every tick.",
})
tab6:Sep()
tab6:Text({ text = "Cleanse and resurrect", header = true, size = 13 })
tab6:Checkbox({
    text = "Cleanse out of combat",
    var = "palr_cleanse_ooc", default = true,
    tooltip = "Removes poison, disease and (with Cleanse) magic from you and your "
        .. "party between fights. Only acts on a debuff the client has "
        .. "recorded.",
})
tab6:Checkbox({
    text = "Cleanse in combat",
    var = "palr_cleanse_combat", default = false,
    tooltip = "Also cleanses during a fight, one cast every few seconds.",
})
tab6:Slider({
    text = "Cleanse mana floor",
    var = "palr_cleanse_mana", min = 0, max = 100, step = 5, default = 30,
    percentage = true,
    tooltip = "Will not cleanse below this mana.",
})
tab6:Checkbox({
    text = "Resurrect dead party members",
    var = "palr_rez", default = true,
    tooltip = "Casts Redemption on a dead party member between fights.",
})
tab6:Sep()
tab6:Checkbox({
    text = "Keep Righteous Fury up",
    var = "palr_righteous_fury", default = false,
    tooltip = "Threat generation. Only for a Retribution paladin tanking "
        .. "dungeons.",
})
tab6:Slider({
    text = "Refresh Righteous Fury below",
    var = "palr_rf_refresh", min = 60, max = 900, step = 30, default = 300,
    percentage = false, valueType = "s",
    tooltip = "Out of combat it is renewed when less than this many seconds "
        .. "remain.",
})
tab6:Sep()
tab6:Text({ text = "Interrupts and stuns", header = true, size = 13 })
tab6:Checkbox({
    text = "Interrupt casts",
    var = "palr_interrupt", default = true,
    tooltip = "Uses Rebuke on a cast that can be interrupted. Rebuke is a rune "
        .. "ability, so it only fires if you have it.",
})
tab6:Slider({
    text = "Interrupt mana floor",
    var = "palr_interrupt_mana", min = 0, max = 100, step = 5, default = 10,
    percentage = true,
    tooltip = "Will not interrupt below this mana. Low on purpose: an interrupt "
        .. "is worth saved mana.",
})
tab6:Checkbox({
    text = "Hammer of Justice as a fallback interrupt",
    var = "palr_hoj_interrupt", default = false,
    tooltip = "Stuns a casting target when Rebuke is not available. Off by "
        .. "default: save the stun for the dangerous add.",
})
tab6:Checkbox({
    text = "Stun fleeing enemies",
    var = "palr_hoj_runner", default = false,
    tooltip = "Hammer of Justice on a target that runs at low health, before it "
        .. "fetches its friends.",
})
tab6:Slider({
    text = "Treat a target as running below",
    var = "palr_hoj_runner_hp", min = 5, max = 50, step = 5, default = 25,
    percentage = true,
    tooltip = "Only used when the stun above is ticked.",
})

return ui
