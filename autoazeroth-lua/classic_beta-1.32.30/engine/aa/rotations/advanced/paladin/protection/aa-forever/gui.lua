-- Paladin Protection (Forever) -- gui.lua
-- TIER 1. The settings window. Every var here is read by actor.lua and vice versa
-- (python tools/check_bijection.py). Tooltips are deliberately short.
-- Source: Method WoW Forever Protection Paladin guide, https://www.method.gg/wow-forever/class-guides/protection-paladin (+ /talents, /rotation-and-playstyle, /bis-gear-and-stats), fetched 2026-11-16, patch 1.60.1

local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then return end

-- A settings window for a rotation that cannot run is noise in the panel.
local okClass, class = pcall(function()
    return C.player and C.player.class
end)
if okClass and type(class) == "string" and class ~= "PALADIN" then return end

local ui, settings, cmd = AA.UI:New("Paladin Protection (Forever)")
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


local tab1 = ui:Tab("Threat")

tab1:Text({ text = "Who is tanking", header = true, size = 14 })
tab1:Dropdown({
    text = "Tanking mode",
    var = "palp_tank_mode", default = "tank",
    options = {
        { value = "tank", label = "Tank - Seal of Fury, Judgement of Fury taunts" },
        { value = "auto", label = "Auto - Fury unless someone else holds the target" },
        { value = "offtank", label = "Off-tank - never Fury" },
    },
    tooltip = "Judgement of Fury is a taunt, so Seal of Fury is only used when "
        .. "you are meant to be tanking.",
})
tab1:Dropdown({
    text = "Seal when not tanking",
    var = "palp_offtank_seal", default = "righteousness",
    options = {
        { value = "righteousness", label = "Seal of Righteousness" },
        { value = "wisdom", label = "Seal of Wisdom - mana for the party" },
        { value = "command", label = "Seal of Command - Ret talent" },
        { value = "none", label = "None" },
    },
    tooltip = "Used when the mode above says you are not the tank. Method "
        .. "suggests Wisdom if nobody else gives Judgement of Wisdom.",
})
tab1:Checkbox({
    text = "Start melee auto attacks",
    var = "palp_auto_attack", default = true,
    tooltip = "Starts swinging once the target is in melee range.",
})
tab1:Sep()
tab1:Text({ text = "Single target priority", header = true, size = 13 })
tab1:Checkbox({
    text = "Holy Shield",
    var = "palp_holy_shield", default = true,
    tooltip = "On cooldown. It is a large part of your threat as well as your "
        .. "blocking.",
})
tab1:Slider({
    text = "Holy Shield mana floor",
    var = "palp_holy_shield_mana", min = 0, max = 100, step = 5, default = 10,
    percentage = true,
    tooltip = "Will not cast below this mana.",
})
tab1:Checkbox({
    text = "Holy Shock",
    var = "palp_holy_shock", default = true,
    tooltip = "Before Judgement. Only if you took the Holy Shock talent (Shock "
        .. "Prot build).",
})
tab1:Slider({
    text = "Holy Shock mana floor",
    var = "palp_holy_shock_mana", min = 0, max = 100, step = 5, default = 25,
    percentage = true,
    tooltip = "Will not cast below this mana.",
})
tab1:Checkbox({
    text = "Judgement",
    var = "palp_judgement", default = true,
    tooltip = "On cooldown. With Seal of Fury it is your taunt.",
})
tab1:Slider({
    text = "Judgement mana floor",
    var = "palp_judgement_mana", min = 0, max = 100, step = 5, default = 15,
    percentage = true,
    tooltip = "Will not judge below this mana.",
})
tab1:Checkbox({
    text = "Only judge while a seal is up",
    var = "palp_judgement_needs_seal", default = true,
    tooltip = "A judgement with no seal active does nothing.",
})
tab1:Checkbox({
    text = "Swift Judgement",
    var = "palp_swift_judgement", default = true,
    tooltip = "Free, 60 second cooldown. Used only while Judgement is on "
        .. "cooldown, to bring the next one sooner. Untick if you are saving "
        .. "it for a taunt.",
})
tab1:Checkbox({
    text = "Holy Strike",
    var = "palp_holy_strike", default = true,
    tooltip = "On cooldown.",
})
tab1:Checkbox({
    text = "Exorcism",
    var = "palp_exorcism", default = true,
    tooltip = "Used against undead and demons.",
})
tab1:Checkbox({
    text = "Exorcism on undead and demons only",
    var = "palp_exorcism_undead_only", default = true,
    tooltip = "Skips other types. An unreadable type still tries.",
})
tab1:Checkbox({
    text = "Hammer of Wrath",
    var = "palp_hammer_of_wrath", default = true,
    tooltip = "Execute: used when the target is low.",
})
tab1:Slider({
    text = "Hammer of Wrath below",
    var = "palp_how_hp", min = 5, max = 40, step = 5, default = 20,
    percentage = true,
    tooltip = "Target health percent.",
})
tab1:Slider({
    text = "Mana floor for damage spells",
    var = "palp_mana_floor", min = 0, max = 100, step = 5, default = 25,
    percentage = true,
    tooltip = "Below this mana the rotation stops spending on Holy Strike, "
        .. "Exorcism and Hammer of Wrath.",
})

local tab2 = ui:Tab("Seals")

tab2:Text({ text = "Seal upkeep", header = true, size = 14 })
tab2:Slider({
    text = "Re-seal when less than this is left",
    var = "palp_seal_refresh", min = 0, max = 15, step = 1, default = 4,
    percentage = false, valueType = "s",
    tooltip = "Seals last 30 seconds. Method: do not let them fall off. 0 means "
        .. "only re-seal once it has gone.",
})
tab2:Slider({
    text = "Seal mana floor",
    var = "palp_seal_mana", min = 0, max = 60, step = 5, default = 5,
    percentage = true,
    tooltip = "Will not re-seal below this mana.",
})
tab2:Checkbox({
    text = "Keep the seal up out of combat too",
    var = "palp_seal_ooc", default = false,
    tooltip = "Re-seals while you walk around. Off by default.",
})
tab2:Checkbox({
    text = "Seal before a pull",
    var = "palp_seal_prepull", default = true,
    tooltip = "Seals out of combat only while you have an enemy selected.",
})

local tab3 = ui:Tab("Area")

tab3:Text({ text = "Multiple enemies", header = true, size = 14 })
tab3:Slider({
    text = "Count enemies within",
    var = "palp_aoe_range", min = 5, max = 12, step = 1, default = 8,
    percentage = false,
    tooltip = "Yards around you.",
})
tab3:Slider({
    text = "Area priority from this many enemies",
    var = "palp_aoe_adds", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "At this many enemies Consecration moves to the top of the list "
        .. "(Method).",
})
tab3:Checkbox({
    text = "Consecration",
    var = "palp_consecration", default = true,
    tooltip = "Ground damage around you. Only the first four targets take its "
        .. "full damage.",
})
tab3:Slider({
    text = "Consecration needs enemies",
    var = "palp_consecration_adds", min = 1, max = 6, step = 1, default = 1,
    percentage = false,
    tooltip = "Method opens with it even on one target. Raise to save mana.",
})
tab3:Slider({
    text = "Consecration mana floor",
    var = "palp_consecration_mana", min = 0, max = 100, step = 5, default = 45,
    percentage = true,
    tooltip = "Will not cast below this mana. Method: limit it when mana gets "
        .. "short.",
})

local tab4 = ui:Tab("Defence")

tab4:Text({ text = "Self healing", header = true, size = 13 })
tab4:Checkbox({
    text = "Emergency heal",
    var = "palp_emergency_heal", default = true,
    tooltip = "Below the health slider and above the mana slider, stops what you "
        .. "are casting and heals yourself.",
})
tab4:Slider({
    text = "Emergency heal below",
    var = "palp_emergency_hp", min = 5, max = 80, step = 5, default = 35,
    percentage = true,
    tooltip = "Your health percent.",
})
tab4:Slider({
    text = "Emergency heal needs mana above",
    var = "palp_emergency_mana", min = 0, max = 60, step = 5, default = 15,
    percentage = true,
    tooltip = "Will not emergency heal below this mana.",
})
tab4:Dropdown({
    text = "Heal to use",
    var = "palp_emergency_spell", default = "auto",
    options = {
        { value = "auto", label = "Auto - Flash of Light in a fight, Holy Light out of it" },
        { value = "flash", label = "Flash of Light - fast, efficient" },
        { value = "holy", label = "Holy Light - slow, big" },
    },
    tooltip = "Which heal the emergency and top-up casts use.",
})
tab4:Checkbox({
    text = "Top up between fights",
    var = "palp_topup", default = true,
    tooltip = "Heals you out of combat when below the slider, so you start the "
        .. "next pull healthy.",
})
tab4:Slider({
    text = "Top up below",
    var = "palp_topup_hp", min = 10, max = 95, step = 5, default = 70,
    percentage = true,
    tooltip = "Your health percent.",
})
tab4:Sep()
tab4:Text({ text = "Panic buttons", header = true, size = 13 })
tab4:Checkbox({
    text = "Divine Protection",
    var = "palp_divine_protection", default = true,
    tooltip = "Damage reduction for a few seconds when your health is low.",
})
tab4:Slider({
    text = "Divine Protection below",
    var = "palp_divine_protection_hp", min = 5, max = 80, step = 5, default = 35,
    percentage = true,
    tooltip = "Your health percent.",
})
tab4:Checkbox({
    text = "Divine Shield",
    var = "palp_divine_shield", default = true,
    tooltip = "The bubble. Used when your health is very low.",
})
tab4:Slider({
    text = "Divine Shield below",
    var = "palp_divine_shield_hp", min = 5, max = 60, step = 5, default = 20,
    percentage = true,
    tooltip = "Your health percent.",
})
tab4:Checkbox({
    text = "Lay on Hands",
    var = "palp_lay_on_hands", default = true,
    tooltip = "A full heal on a long cooldown, the last resort.",
})
tab4:Slider({
    text = "Lay on Hands below",
    var = "palp_lay_on_hands_hp", min = 5, max = 40, step = 1, default = 12,
    percentage = true,
    tooltip = "Your health percent.",
})
tab4:Sep()
tab4:Text({ text = "Group and runes", header = true, size = 13 })
tab4:Checkbox({
    text = "Sacred Shield",
    var = "palp_sacred_shield", default = false,
    tooltip = "Keeps the rune self shield up. Not in Method, so off by default.",
})
tab4:Slider({
    text = "Sacred Shield mana floor",
    var = "palp_sacred_shield_mana", min = 0, max = 100, step = 5, default = 30,
    percentage = true,
    tooltip = "Will not cast below this mana.",
})
tab4:Checkbox({
    text = "Divine Sacrifice",
    var = "palp_divine_sacrifice", default = false,
    tooltip = "Rune: takes damage meant for the party. Off by default.",
})
tab4:Slider({
    text = "When party members are below",
    var = "palp_divine_sacrifice_hp", min = 10, max = 90, step = 5, default = 45,
    percentage = true,
    tooltip = "Their health percent.",
})
tab4:Slider({
    text = "and at least this many are",
    var = "palp_divine_sacrifice_hurt", min = 1, max = 4, step = 1, default = 2,
    percentage = false,
    tooltip = "Party members below the slider above.",
})
tab4:Slider({
    text = "and I am above",
    var = "palp_divine_sacrifice_self_hp", min = 20, max = 100, step = 5, default = 60,
    percentage = true,
    tooltip = "Your own health percent.",
})

local tab5 = ui:Tab("Utility")

tab5:Text({ text = "Aura and blessing", header = true, size = 14 })
tab5:Dropdown({
    text = "Aura",
    var = "palp_aura_pick", default = "retribution",
    options = {
        { value = "none", label = "None - do not manage my aura" },
        { value = "devotion", label = "Devotion Aura - armour" },
        { value = "retribution", label = "Retribution Aura - hurts what hits you" },
        { value = "concentration", label = "Concentration Aura - no casting pushback" },
    },
    tooltip = "Keeps this aura up. Auras are permanent, so it costs one cast per "
        .. "login. Only one can be active.",
})
tab5:Dropdown({
    text = "Blessing",
    var = "palp_blessing_pick", default = "kings",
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
tab5:Checkbox({
    text = "Bless myself",
    var = "palp_blessing_self", default = true,
    tooltip = "Keeps the chosen blessing on you.",
})
tab5:Checkbox({
    text = "Bless the party out of combat",
    var = "palp_blessing_party", default = true,
    tooltip = "Casts the chosen blessing on party members who lack it. Out of "
        .. "combat only, and only on players.",
})
tab5:Slider({
    text = "Wait between blessing attempts",
    var = "palp_blessing_gap", min = 15, max = 300, step = 15, default = 60,
    percentage = false, valueType = "s",
    tooltip = "Minimum time before the same member is blessed again. Stops a "
        .. "refused blessing from being retried every tick.",
})
tab5:Sep()
tab5:Text({ text = "Cleanse and resurrect", header = true, size = 13 })
tab5:Checkbox({
    text = "Cleanse out of combat",
    var = "palp_cleanse_ooc", default = true,
    tooltip = "Removes poison, disease and (with Cleanse) magic from you and your "
        .. "party between fights. Only acts on a debuff the client has "
        .. "recorded.",
})
tab5:Checkbox({
    text = "Cleanse in combat",
    var = "palp_cleanse_combat", default = false,
    tooltip = "Also cleanses during a fight, one cast every few seconds.",
})
tab5:Slider({
    text = "Cleanse mana floor",
    var = "palp_cleanse_mana", min = 0, max = 100, step = 5, default = 30,
    percentage = true,
    tooltip = "Will not cleanse below this mana.",
})
tab5:Checkbox({
    text = "Resurrect dead party members",
    var = "palp_rez", default = true,
    tooltip = "Casts Redemption on a dead party member between fights.",
})
tab5:Sep()
tab5:Checkbox({
    text = "Keep Righteous Fury up",
    var = "palp_righteous_fury", default = true,
    tooltip = "Threat generation. Method: have it up with more than five minutes "
        .. "left before a pull.",
})
tab5:Slider({
    text = "Refresh Righteous Fury below",
    var = "palp_rf_refresh", min = 60, max = 900, step = 30, default = 300,
    percentage = false, valueType = "s",
    tooltip = "Out of combat it is renewed when less than this many seconds "
        .. "remain.",
})
tab5:Sep()
tab5:Text({ text = "Interrupts and stuns", header = true, size = 13 })
tab5:Checkbox({
    text = "Interrupt casts",
    var = "palp_interrupt", default = true,
    tooltip = "Uses Rebuke on a cast that can be interrupted. Rebuke is a rune "
        .. "ability, so it only fires if you have it.",
})
tab5:Slider({
    text = "Interrupt mana floor",
    var = "palp_interrupt_mana", min = 0, max = 100, step = 5, default = 10,
    percentage = true,
    tooltip = "Will not interrupt below this mana. Low on purpose: an interrupt "
        .. "is worth saved mana.",
})
tab5:Checkbox({
    text = "Hammer of Justice as a fallback interrupt",
    var = "palp_hoj_interrupt", default = false,
    tooltip = "Stuns a casting target when Rebuke is not available. Off by "
        .. "default: save the stun for the dangerous add.",
})
tab5:Checkbox({
    text = "Stun fleeing enemies",
    var = "palp_hoj_runner", default = false,
    tooltip = "Hammer of Justice on a target that runs at low health, before it "
        .. "fetches its friends.",
})
tab5:Slider({
    text = "Treat a target as running below",
    var = "palp_hoj_runner_hp", min = 5, max = 50, step = 5, default = 25,
    percentage = true,
    tooltip = "Only used when the stun above is ticked.",
})

return ui
