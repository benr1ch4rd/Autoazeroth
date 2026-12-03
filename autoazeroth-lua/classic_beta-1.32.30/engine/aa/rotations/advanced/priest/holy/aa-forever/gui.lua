-- Priest Holy (Forever) -- gui.lua
-- LOADS THIRD, after spells.lua and talents.lua. The settings window.
--
-- EVERY VAR HERE IS READ BY actor.lua, AND VICE VERSA (tools/check_bijection.py).
-- The unique UI name below is what keys the saved settings, so it must never be
-- shared with another bundle.
--
-- The health numbers are the interesting part: a healer's whole kit is the same
-- question asked at different prices. They read top to bottom in the order the
-- rotation checks them -- emergency lowest, light highest.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then return end

-- A settings window for a rotation that cannot run is noise in the panel.
local okClass, class = pcall(function()
    return C.player and C.player.class
end)
if okClass and type(class) == "string" and class ~= "PRIEST" then return end

local ui, settings, cmd = AA.UI:New("Holy Priest (Forever)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd

local BR = string.char(10) .. string.char(10)

-- === HEALING =============================================================

local tabHeal = ui:Tab("Healing")

tabHeal:Text({ text = "Who gets healed", header = true, size = 14 })
tabHeal:Checkbox({
    text = "Heal the group",
    var = "hpr_heal_party", default = true,
    tooltip = "Master switch for healing anybody but yourself. Off, the "
        .. "rotation heals only you and otherwise behaves like a caster."
        .. BR .. "Healing a friend selects them for the cast; the rotation then "
        .. "selects the enemy you were fighting again. That re-select is not "
        .. "verified in game yet.",
})
tabHeal:Checkbox({
    text = "Top up out of combat",
    var = "hpr_ooc_heal", default = true,
    tooltip = "Heal members who are hurt while nothing is fighting.",
})
tabHeal:Slider({
    text = "Out-of-combat top-up below",
    var = "hpr_ooc_hp", min = 20, max = 100, step = 5, default = 80,
    percentage = true,
    tooltip = "Where the out-of-combat top-up starts. Lower it to save mana "
        .. "for the pull.",
})
tabHeal:Slider({
    text = "Mana floor for non-emergency heals",
    var = "hpr_mana_floor", min = 0, max = 60, step = 5, default = 10,
    percentage = true,
    tooltip = "Below this mana only emergency heals (and Prayer of Mending) "
        .. "fire. Unreadable mana counts as above the floor.",
})
tabHeal:Slider({
    text = "Tank health bias",
    var = "hpr_tank_bias", min = 0, max = 20, step = 1, default = 5,
    percentage = true,
    tooltip = "The tank is treated as this many percent lower than it reads, so "
        .. "the tank is healed first when two people are close."
        .. BR .. "The tank is the member with an assigned TANK role, else the "
        .. "other member with the largest health pool. That is a heuristic: "
        .. "mobs' targets cannot be read on this client.",
})

tabHeal:Sep()
tabHeal:Text({ text = "The ladder", header = true, size = 14 })
tabHeal:Text({
    text = "Checked lowest first: emergency, then main, then light. Keep the "
        .. "numbers in that order.",
})
tabHeal:Slider({
    text = "Emergency below",
    var = "hpr_emergency_hp", min = 5, max = 60, step = 5, default = 30,
    percentage = true,
    tooltip = "Flash Heal territory: fast and expensive.",
})
tabHeal:Slider({
    text = "Main below",
    var = "hpr_main_hp", min = 20, max = 90, step = 5, default = 65,
    percentage = true,
    tooltip = "Greater Heal territory (Method: the main single-target heal for "
        .. "tanks).",
})
tabHeal:Slider({
    text = "Light below",
    var = "hpr_light_hp", min = 40, max = 100, step = 5, default = 85,
    percentage = true,
    tooltip = "Cheap heals only: Renew and downranked Heal.",
})
tabHeal:Checkbox({
    text = "Flash Heal",
    var = "hpr_flash_heal", default = true,
    tooltip = "The emergency heal. With the Holy Binding talent every Flash "
        .. "Heal on somebody else also heals you for half (Method).",
})
tabHeal:Checkbox({
    text = "Greater Heal",
    var = "hpr_greater_heal", default = true,
    tooltip = "Level 40. The main heal on the tank.",
})
tabHeal:Checkbox({
    text = "Heal / Lesser Heal",
    var = "hpr_heal_spell", default = true,
    tooltip = "The cheap single-target heals, and the only ones you have before "
        .. "level 20.",
})
tabHeal:Checkbox({
    text = "Downrank (Method)",
    var = "hpr_downrank", default = true,
    tooltip = "Greater Heal rank 1 on the tank in the main band, and Heal rank "
        .. "2 / rank 4 in the light band. Method asks for exactly this to keep "
        .. "Inspiration up and to save mana."
        .. BR .. "Cast by fixed spell id (2060, 2055, 6064) and only when the "
        .. "spellbook has that rank; otherwise the best rank is used.",
})
tabHeal:Checkbox({
    text = "Renew",
    var = "hpr_renew", default = true,
    tooltip = "The only heal that lands while you move. Any rank on the target "
        .. "counts as up.",
})
tabHeal:Slider({
    text = "Renew below",
    var = "hpr_renew_hp", min = 20, max = 100, step = 5, default = 85,
    percentage = true,
})
tabHeal:Checkbox({
    text = "Spell weaving (Litany of Light)",
    var = "hpr_litany_weave", default = true,
    tooltip = "With 2/2 Litany of Light a heal that differs from your previous "
        .. "one refunds mana (Method). When two heals fit, the one you did not "
        .. "just cast goes first.",
})
tabHeal:Checkbox({
    text = "Cancel heals that would be wasted",
    var = "hpr_cancel_overheal", default = false,
    tooltip = "Stops a cast-time heal whose target has healed above the number "
        .. "below, so the mana is not spent and the five-second rule is not "
        .. "broken (Method: cancel-casting). OFF by default: only heals aimed "
        .. "at somebody else are watched, and the stop call is not verified "
        .. "in game.",
})
tabHeal:Slider({
    text = "Cancel above health",
    var = "hpr_cancel_hp", min = 70, max = 100, step = 1, default = 95,
    percentage = true,
})

-- === GROUP ===============================================================

local tabGroup = ui:Tab("Group")

tabGroup:Text({ text = "Prayer of Mending", header = true, size = 14 })
tabGroup:Checkbox({
    text = "Prayer of Mending on cooldown",
    var = "hpr_pom", default = true,
    tooltip = "Method: the highest healing per mana in the kit, kept up on the "
        .. "active tank every ten seconds.",
})
tabGroup:Dropdown({
    text = "Prayer of Mending on",
    var = "hpr_pom_target", default = "tank",
    options = {
        { value = "tank",   label = "The tank" },
        { value = "lowest", label = "The lowest member" },
        { value = "self",   label = "Myself" },
    },
    tooltip = "Tank = the TANK role if one is assigned, else the other member "
        .. "with the largest health pool, else you when solo.",
})
tabGroup:Checkbox({
    text = "Cast it as the pull starts",
    var = "hpr_pom_prepull", default = true,
    tooltip = "Method: cast it on the tank as they engage. Out of combat this "
        .. "needs a hostile inside the opening range.",
})

tabGroup:Sep()
tabGroup:Text({ text = "Group burst", header = true, size = 14 })
tabGroup:Checkbox({
    text = "Prayer of Healing",
    var = "hpr_poh", default = true,
    tooltip = "Level 30. Fires when enough members are under the threshold.",
})
tabGroup:Slider({
    text = "Prayer of Healing below",
    var = "hpr_poh_hp", min = 30, max = 95, step = 5, default = 70,
    percentage = true,
})
tabGroup:Slider({
    text = "Members needed",
    var = "hpr_poh_min", min = 2, max = 5, step = 1, default = 3,
    percentage = false,
})
tabGroup:Checkbox({
    text = "Inner Focus before it",
    var = "hpr_inner_focus", default = true,
    tooltip = "Method: Inner Focus + Prayer of Healing is free group burst, "
        .. "and Inner Focus does not break the five-second rule. Inner Focus is "
        .. "bound by talent id 14751 and only fires when you have it.",
})
tabGroup:Checkbox({
    text = "Holy Nova",
    var = "hpr_holy_nova", default = false,
    tooltip = "Heals everybody around you and hurts enemies there. Off by "
        .. "default: it pulls whatever it touches.",
})
tabGroup:Slider({
    text = "Holy Nova members needed",
    var = "hpr_nova_min", min = 2, max = 6, step = 1, default = 3,
    percentage = false,
})

tabGroup:Sep()
tabGroup:Text({ text = "Shield and defence", header = true, size = 14 })
tabGroup:Checkbox({
    text = "Power Word: Shield on spikes",
    var = "hpr_pws", default = true,
    tooltip = "Method: shield spikes, not the tank before the pull (it would "
        .. "stop a warrior generating rage and the first hit would not pull "
        .. "threat). The rotation will not re-shield the same member for 15 "
        .. "seconds, because Weakened Soul would refuse it.",
})
tabGroup:Slider({
    text = "Shield below",
    var = "hpr_pws_hp", min = 20, max = 95, step = 5, default = 60,
    percentage = true,
})
tabGroup:Checkbox({
    text = "Fear Ward on the tank",
    var = "hpr_fear_ward", default = false,
    tooltip = "Method: keep it on tanks on fights that fear them. Off by "
        .. "default because the rotation cannot tell which fights fear.",
})
tabGroup:Checkbox({
    text = "Fade",
    var = "hpr_fade", default = true,
    tooltip = "In a group, when you are hurt, to drop threat.",
})
tabGroup:Slider({
    text = "Fade below your health",
    var = "hpr_fade_hp", min = 10, max = 90, step = 5, default = 50,
    percentage = true,
})
tabGroup:Checkbox({
    text = "Desperate Prayer (Dwarf)",
    var = "hpr_desperate", default = true,
    tooltip = "The Dwarf level-10 racial. Dark on any other race.",
})
tabGroup:Slider({
    text = "Desperate Prayer below",
    var = "hpr_desperate_hp", min = 5, max = 80, step = 5, default = 25,
    percentage = true,
})
tabGroup:Checkbox({
    text = "Psychic Scream",
    var = "hpr_scream", default = false,
    tooltip = "Panic button when surrounded. Feared mobs run into more mobs, "
        .. "so it is off by default.",
})
tabGroup:Slider({
    text = "Scream with this many enemies",
    var = "hpr_scream_adds", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
})
tabGroup:Slider({
    text = "Count enemies within",
    var = "hpr_aoe_range", min = 5, max = 20, step = 1, default = 10,
    percentage = false, valueType = "yd",
    tooltip = "An enemy whose distance cannot be read is not counted.",
})

-- === DISPEL ==============================================================

local tabDispel = ui:Tab("Dispel")

tabDispel:Checkbox({
    text = "Dispel Magic on friends",
    var = "hpr_dispel_magic", default = true,
    tooltip = "Only when the combat log has shown a Magic debuff on the member. "
        .. "No evidence means no cast.",
})
tabDispel:Checkbox({
    text = "Cure / Abolish Disease",
    var = "hpr_cure_disease", default = true,
    tooltip = "Same rule: only on a disease the combat log has shown.",
})
tabDispel:Checkbox({
    text = "Purge enemy buffs",
    var = "hpr_purge", default = false,
    tooltip = "Method: purge with Dispel Magic in low-damage windows. Only "
        .. "when nobody needs a heal.",
})
tabDispel:Checkbox({
    text = "Resurrect dead members",
    var = "hpr_resurrect", default = true,
    tooltip = "Out of combat only, one attempt every twelve seconds per body.",
})

-- === BUFFS ===============================================================

local tabBuff = ui:Tab("Buffs")

tabBuff:Text({ text = "Kept up out of combat", header = true, size = 14 })
tabBuff:Text({
    text = "Only re-applied when the buff is confirmed ABSENT. A buff that "
        .. "cannot be read counts as up. A raid Prayer satisfies the single "
        .. "version.",
})
tabBuff:Checkbox({
    text = "Power Word: Fortitude",
    var = "hpr_fortitude", default = true,
})
tabBuff:Checkbox({
    text = "Inner Fire",
    var = "hpr_inner_fire", default = true,
    tooltip = "Armour. Method keeps it on yourself before every pull.",
})
tabBuff:Checkbox({
    text = "Divine Spirit",
    var = "hpr_divine_spirit", default = true,
    tooltip = "Baseline in Forever (level 30).",
})
tabBuff:Checkbox({
    text = "Shadow Protection",
    var = "hpr_shadow_prot", default = false,
})
tabBuff:Checkbox({
    text = "Buff the group",
    var = "hpr_group_buffs", default = true,
    tooltip = "Cast the single-target buffs above on group members who are "
        .. "missing them, one every two seconds.",
})
tabBuff:Checkbox({
    text = "Use the Prayer versions",
    var = "hpr_prayers", default = false,
    tooltip = "Prayer of Fortitude / Spirit / Shadow Protection on a group. "
        .. "They need Sacred Candles; a refused cast is retried only every "
        .. "ten seconds. Off by default.",
})

-- === DAMAGE ==============================================================

local tabDmg = ui:Tab("Damage")

tabDmg:Text({ text = "A healer with nobody to heal", header = true, size = 14 })
tabDmg:Checkbox({
    text = "Attack when nobody needs healing",
    var = "hpr_dps", default = true,
    tooltip = "Healing always comes first; this only runs on a tick where no "
        .. "heal step acted.",
})
tabDmg:Checkbox({
    text = "...also while grouped",
    var = "hpr_dps_group", default = false,
    tooltip = "Off by default: a healer in a group should not be pulling.",
})
tabDmg:Slider({
    text = "Nukes above mana",
    var = "hpr_dps_mana", min = 20, max = 100, step = 5, default = 60,
    percentage = true,
    tooltip = "Below this only the wand fires.",
})
tabDmg:Checkbox({
    text = "Holy Fire",
    var = "hpr_holy_fire", default = true,
})
tabDmg:Checkbox({
    text = "Shadow Word: Pain",
    var = "hpr_swp", default = true,
})
tabDmg:Checkbox({
    text = "Smite",
    var = "hpr_smite", default = true,
})
tabDmg:Checkbox({
    text = "Shoot (wand)",
    var = "hpr_wand", default = true,
    tooltip = "Needs a wand equipped. Costs no mana and does not reset the "
        .. "five-second rule.",
})
tabDmg:Slider({
    text = "Opening range",
    var = "hpr_open_range", min = 15, max = 40, step = 1, default = 30,
    percentage = false, valueType = "yd",
    tooltip = "A hostile target inside this skips the out-of-combat upkeep.",
})

-- === BUILD ===============================================================

local tabBuild = ui:Tab("Build")
if AA.ClassicTalentView then AA.ClassicTalentView.AddTabFromNs(tabBuild, "PRIEST", ns) end

tabBuild:Text({ text = "Recommended talents (Method, WoW Forever)", header = true, size = 14 })
do
    local t = ns.talents
    if t and t.builds then
        tabBuild:Text({
            text = "Level " .. tostring(t.firstPointLevel) .. " to " .. tostring(t.levelCap)
                .. ", " .. tostring(t.points) .. " points. The primary build is listed first. "
                .. "The ordered picks are in talents.lua next to this file.",
        })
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
