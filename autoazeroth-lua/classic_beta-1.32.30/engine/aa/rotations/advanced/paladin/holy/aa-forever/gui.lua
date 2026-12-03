-- Paladin Holy (Forever) -- gui.lua
-- TIER 1. The settings window. Every var here is read by actor.lua and vice versa
-- (python tools/check_bijection.py). Tooltips are deliberately short.
-- Source: Method WoW Forever Holy Paladin guide, https://www.method.gg/wow-forever/class-guides/holy-paladin (+ /talents, /rotation-and-playstyle, /bis-gear-and-stats), fetched 2026-11-16, patch 1.60.1

local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then return end

-- A settings window for a rotation that cannot run is noise in the panel.
local okClass, class = pcall(function()
    return C.player and C.player.class
end)
if okClass and type(class) == "string" and class ~= "PALADIN" then return end

local ui, settings, cmd = AA.UI:New("Paladin Holy (Forever)")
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


local tab1 = ui:Tab("Healing")

tab1:Text({ text = "Who and when", header = true, size = 14 })
tab1:Text({ text = "Heals you and party1-4 only: the framework has no raid unit tokens.", size = 11 })
tab1:Checkbox({
    text = "Heal myself too",
    var = "palh_include_self", default = true,
    tooltip = "Includes you in the choice of who is hurt worst.",
})
tab1:Slider({
    text = "Only heal members within",
    var = "palh_range", min = 20, max = 40, step = 5, default = 40,
    percentage = false,
    tooltip = "Yards. Members further away are not considered.",
})
tab1:Slider({
    text = "Count the tank as this much lower",
    var = "palh_tank_bias", min = 0, max = 20, step = 1, default = 5,
    percentage = false,
    tooltip = "A member the group frame marks as tank is treated as hurt this "
        .. "many percent earlier.",
})
tab1:Slider({
    text = "Heal anyone below",
    var = "palh_heal_hp", min = 30, max = 100, step = 5, default = 90,
    percentage = true,
    tooltip = "Health percent, in combat. Nobody above this is healed.",
})
tab1:Slider({
    text = "Top up between fights below",
    var = "palh_topoff_hp", min = 30, max = 100, step = 5, default = 95,
    percentage = true,
    tooltip = "Health percent, out of combat.",
})
tab1:Slider({
    text = "Top up needs mana above",
    var = "palh_topoff_mana", min = 0, max = 100, step = 5, default = 30,
    percentage = true,
    tooltip = "Out of combat only: will not top up below this mana.",
})
tab1:Slider({
    text = "Emergency below",
    var = "palh_emergency_hp", min = 10, max = 70, step = 5, default = 35,
    percentage = true,
    tooltip = "Health percent. Emergencies ignore the mana floor and can stop a "
        .. "cast.",
})
tab1:Slider({
    text = "Stop non-emergency healing below mana",
    var = "palh_oom_floor", min = 0, max = 40, step = 1, default = 8,
    percentage = true,
    tooltip = "Method: finish the fight with as little mana as possible, without "
        .. "running out first.",
})
tab1:Checkbox({
    text = "Stop a cast for an emergency",
    var = "palh_stop_cast", default = true,
    tooltip = "Cancels the heal in flight so the emergency heal can start.",
})
tab1:Sep()
tab1:Text({ text = "Spell choice", header = true, size = 13 })
tab1:Slider({
    text = "Big heal below",
    var = "palh_hl_hp", min = 20, max = 90, step = 5, default = 55,
    percentage = true,
    tooltip = "Health percent. Holy Light for a deep hole; Flash of Light, the "
        .. "efficient heal, for everything shallower.",
})
tab1:Checkbox({
    text = "Holy Light on an Infusion of Light proc",
    var = "palh_infusion", default = true,
    tooltip = "Method: very powerful, but do not waste it on a target that does "
        .. "not need it.",
})
tab1:Slider({
    text = "Use the proc below",
    var = "palh_infusion_hp", min = 30, max = 95, step = 5, default = 75,
    percentage = true,
    tooltip = "Health percent.",
})
tab1:Checkbox({
    text = "Holy Shock",
    var = "palh_hs", default = true,
    tooltip = "Instant heal. Method calls it undertuned: moving, or an emergency "
        .. "you cannot cast through.",
})
tab1:Checkbox({
    text = "Holy Shock while moving",
    var = "palh_hs_moving", default = true,
    tooltip = "The only heal you can cast on the move.",
})
tab1:Slider({
    text = "Holy Shock in an emergency below",
    var = "palh_hs_hp", min = 10, max = 70, step = 5, default = 40,
    percentage = true,
    tooltip = "Health percent.",
})
tab1:Checkbox({
    text = "Prefer Divine Light for the big heal",
    var = "palh_divine_light", default = false,
    tooltip = "Rune heal. Off by default: not in the Method guide.",
})

local tab2 = ui:Tab("Cooldowns")

tab2:Text({ text = "Light's Vigil", header = true, size = 14 })
tab2:Checkbox({
    text = "Light's Vigil",
    var = "palh_vigil", default = true,
    tooltip = "The only area heal. Method: treat it like a cooldown for "
        .. "party-wide damage, not a spell for every global. The target and "
        .. "radius are not verified.",
})
tab2:Slider({
    text = "Count members below",
    var = "palh_vigil_hp", min = 20, max = 90, step = 5, default = 65,
    percentage = true,
    tooltip = "Health percent.",
})
tab2:Slider({
    text = "when at least this many are",
    var = "palh_vigil_count", min = 2, max = 5, step = 1, default = 3,
    percentage = false,
    tooltip = "Members below the slider above.",
})
tab2:Slider({
    text = "Vigil mana floor",
    var = "palh_vigil_mana", min = 0, max = 100, step = 5, default = 40,
    percentage = true,
    tooltip = "It costs a lot of mana.",
})
tab2:Sep()
tab2:Text({ text = "Divine Favor and the emergency buttons", header = true, size = 13 })
tab2:Checkbox({
    text = "Divine Favor before a big heal",
    var = "palh_divine_favor", default = true,
    tooltip = "Method: save it for a Holy Light when you need a big heal; the "
        .. "guaranteed crit refunds mana through Illumination.",
})
tab2:Slider({
    text = "Use below",
    var = "palh_df_hp", min = 10, max = 80, step = 5, default = 45,
    percentage = true,
    tooltip = "Health percent of the member being healed.",
})
tab2:Checkbox({
    text = "Lay on Hands",
    var = "palh_lay_on_hands", default = true,
    tooltip = "On whoever is lowest, below the slider. A long cooldown.",
})
tab2:Slider({
    text = "Lay on Hands below",
    var = "palh_lay_on_hands_hp", min = 5, max = 40, step = 1, default = 12,
    percentage = true,
    tooltip = "Health percent of the member being healed (and of you, as a self "
        .. "rule).",
})
tab2:Checkbox({
    text = "Divine Protection (self)",
    var = "palh_divine_protection", default = true,
    tooltip = "Damage reduction when your own health is low.",
})
tab2:Slider({
    text = "Divine Protection below",
    var = "palh_divine_protection_hp", min = 5, max = 80, step = 5, default = 35,
    percentage = true,
    tooltip = "Your health percent.",
})
tab2:Checkbox({
    text = "Divine Shield (self)",
    var = "palh_divine_shield", default = true,
    tooltip = "The bubble when your own health is very low.",
})
tab2:Slider({
    text = "Divine Shield below",
    var = "palh_divine_shield_hp", min = 5, max = 60, step = 5, default = 20,
    percentage = true,
    tooltip = "Your health percent.",
})

local tab3 = ui:Tab("Mana")

tab3:Text({ text = "Oath of Light", header = true, size = 14 })
tab3:Checkbox({
    text = "Keep Oath of Light up",
    var = "palh_oath", default = true,
    tooltip = "A single-target buff that boosts your heals on one member. Needs "
        .. "the talent.",
})
tab3:Dropdown({
    text = "Put it on",
    var = "palh_oath_target", default = "tank",
    options = {
        { value = "tank", label = "The tank - assigned role, else the sturdiest member" },
        { value = "self", label = "Myself" },
        { value = "off", label = "Nobody" },
    },
    tooltip = "Method: usually the tank.",
})
tab3:Slider({
    text = "Wait between casts",
    var = "palh_oath_gap", min = 15, max = 300, step = 15, default = 60,
    percentage = false, valueType = "s",
    tooltip = "Minimum time before it is cast again, so an unreadable buff cannot "
        .. "loop the cast.",
})
tab3:Sep()
tab3:Text({ text = "Seal and Judgement", header = true, size = 13 })
tab3:Dropdown({
    text = "Seal",
    var = "palh_seal_pick", default = "wisdom",
    options = {
        { value = "wisdom", label = "Seal of Wisdom - mana" },
        { value = "light", label = "Seal of Light - healing on hit" },
        { value = "righteousness", label = "Seal of Righteousness" },
        { value = "none", label = "None" },
    },
    tooltip = "Method: Seal of Wisdom for mana, Seal of Light only when mana is "
        .. "not a problem.",
})
tab3:Slider({
    text = "Re-seal when less than this is left",
    var = "palh_seal_refresh", min = 0, max = 15, step = 1, default = 4,
    percentage = false, valueType = "s",
    tooltip = "Seals last 30 seconds.",
})
tab3:Slider({
    text = "Seal mana floor",
    var = "palh_seal_mana", min = 0, max = 60, step = 5, default = 5,
    percentage = true,
    tooltip = "Will not seal below this mana.",
})
tab3:Checkbox({
    text = "Seal out of combat always",
    var = "palh_seal_ooc", default = false,
    tooltip = "Re-seals while you walk around. Off by default.",
})
tab3:Checkbox({
    text = "Seal before a pull",
    var = "palh_seal_prepull", default = true,
    tooltip = "Seals out of combat only while you have an enemy selected.",
})
tab3:Checkbox({
    text = "Judgement when nobody needs healing",
    var = "palh_judgement", default = true,
    tooltip = "Method: first global on Judgement. Judgement of Wisdom is the "
        .. "party mana return.",
})
tab3:Slider({
    text = "Only while my mana is below",
    var = "palh_judgement_mana_below", min = 20, max = 100, step = 5, default = 90,
    percentage = true,
    tooltip = "Mana percent. No point judging for mana you do not need.",
})

local tab4 = ui:Tab("Utility")

tab4:Text({ text = "Aura and blessing", header = true, size = 14 })
tab4:Dropdown({
    text = "Aura",
    var = "palh_aura_pick", default = "devotion",
    options = {
        { value = "none", label = "None - do not manage my aura" },
        { value = "devotion", label = "Devotion Aura - armour" },
        { value = "retribution", label = "Retribution Aura - hurts what hits you" },
        { value = "concentration", label = "Concentration Aura - no casting pushback" },
    },
    tooltip = "Keeps this aura up. Auras are permanent, so it costs one cast per "
        .. "login. Only one can be active.",
})
tab4:Dropdown({
    text = "Blessing",
    var = "palh_blessing_pick", default = "kings",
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
tab4:Checkbox({
    text = "Bless myself",
    var = "palh_blessing_self", default = true,
    tooltip = "Keeps the chosen blessing on you.",
})
tab4:Checkbox({
    text = "Bless the party out of combat",
    var = "palh_blessing_party", default = true,
    tooltip = "Casts the chosen blessing on party members who lack it. Out of "
        .. "combat only, and only on players.",
})
tab4:Slider({
    text = "Wait between blessing attempts",
    var = "palh_blessing_gap", min = 15, max = 300, step = 15, default = 60,
    percentage = false, valueType = "s",
    tooltip = "Minimum time before the same member is blessed again. Stops a "
        .. "refused blessing from being retried every tick.",
})
tab4:Sep()
tab4:Text({ text = "Cleanse and resurrect", header = true, size = 13 })
tab4:Checkbox({
    text = "Cleanse out of combat",
    var = "palh_cleanse_ooc", default = true,
    tooltip = "Removes poison, disease and (with Cleanse) magic from you and your "
        .. "party between fights. Only acts on a debuff the client has "
        .. "recorded.",
})
tab4:Checkbox({
    text = "Cleanse in combat",
    var = "palh_cleanse_combat", default = false,
    tooltip = "Also cleanses during a fight, one cast every few seconds.",
})
tab4:Slider({
    text = "Cleanse mana floor",
    var = "palh_cleanse_mana", min = 0, max = 100, step = 5, default = 30,
    percentage = true,
    tooltip = "Will not cleanse below this mana.",
})
tab4:Checkbox({
    text = "Resurrect dead party members",
    var = "palh_rez", default = true,
    tooltip = "Casts Redemption on a dead party member between fights.",
})

return ui
