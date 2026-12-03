-- Priest Discipline (Forever) -- gui.lua
-- LOADS THIRD, after spells.lua and talents.lua. The settings window.
--
-- EVERY VAR HERE IS READ BY actor.lua, AND VICE VERSA (tools/check_bijection.py).
-- The unique UI name below is what keys the saved settings.
--
-- DISCIPLINE HAS NO METHOD GUIDE (the class-guide index lists it without a
-- link), so the defaults below follow Method's Holy-guide Disc/Holy hybrid and
-- its Priest levelling guide, and say so wherever a number is a judgment call.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then return end

-- A settings window for a rotation that cannot run is noise in the panel.
local okClass, class = pcall(function()
    return C.player and C.player.class
end)
if okClass and type(class) == "string" and class ~= "PRIEST" then return end

local ui, settings, cmd = AA.UI:New("Discipline Priest (Forever)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd

local BR = string.char(10) .. string.char(10)

-- === SHIELD AND PENANCE ==================================================

local tabCore = ui:Tab("Shield and Penance")

tabCore:Text({ text = "Power Word: Shield", header = true, size = 14 })
tabCore:Checkbox({
    text = "Power Word: Shield",
    var = "dpr_pws", default = true,
    tooltip = "Damage prevented costs less mana than damage healed, so the "
        .. "shield is checked before any heal. A member is not re-shielded for "
        .. "15 seconds (Weakened Soul), and nothing on this client reads that "
        .. "debuff, so the rotation remembers its own casts."
        .. BR .. "Method's Holy guide: Soul Warding removes the shield's "
        .. "4-second cooldown and 15% of its cost.",
})
tabCore:Slider({
    text = "Shield below",
    var = "dpr_pws_hp", min = 20, max = 100, step = 5, default = 85,
    percentage = true,
    tooltip = "Deliberately high: a shield absorbs the same at 85% as at 30%.",
})
tabCore:Checkbox({
    text = "Keep the tank shielded in combat",
    var = "dpr_pws_tank", default = false,
    tooltip = "Shields the tank even at full health once combat has started. "
        .. "Off by default: Method warns that a shield on a Warrior or Feral "
        .. "Druid stops rage generation, and a shield before the pull wastes it.",
})

tabCore:Sep()
tabCore:Text({ text = "Penance", header = true, size = 14 })
tabCore:Checkbox({
    text = "Penance on friends",
    var = "dpr_penance", default = true,
    tooltip = "The Discipline talent. Method (Holy guide): an instant tick of "
        .. "healing; Improved Healing cuts its mana cost; alternating it with "
        .. "Greater Heal or Flash Heal keeps Litany of Light refunds going.",
})
tabCore:Slider({
    text = "Penance below",
    var = "dpr_penance_hp", min = 20, max = 95, step = 5, default = 60,
    percentage = true,
})
tabCore:Checkbox({
    text = "Penance on enemies",
    var = "dpr_penance_enemy", default = false,
    tooltip = "UNVERIFIED. Nothing this repo can see says Penance damages an "
        .. "enemy on this client. OFF by default; when on, it is tried at a "
        .. "hostile target at most once every four seconds, so a cast the server "
        .. "refuses cannot starve the rotation.",
})

tabCore:Sep()
tabCore:Text({ text = "Power Infusion and Pain Suppression", header = true, size = 14 })
tabCore:Checkbox({
    text = "Power Infusion",
    var = "dpr_pi", default = true,
    tooltip = "Level 40 talent. Used when somebody is under the number below.",
})
tabCore:Slider({
    text = "Power Infusion when a member is below",
    var = "dpr_pi_hp", min = 20, max = 90, step = 5, default = 55,
    percentage = true,
})
tabCore:Dropdown({
    text = "Power Infusion on",
    var = "dpr_pi_target", default = "self",
    options = {
        { value = "self",   label = "Myself" },
        { value = "caster", label = "A Mage or Warlock in the group, else me" },
    },
    tooltip = "Choosing a caster aims the cast at another player, which "
        .. "selects them for the cast; the enemy is selected again afterwards.",
})
tabCore:Checkbox({
    text = "Pain Suppression",
    var = "dpr_pain_suppression", default = false,
    tooltip = "UNVERIFIED. A rune ability in the client's spell data that "
        .. "Method's Forever pages never mention. OFF, throttled, and dark "
        .. "unless your spellbook has it.",
})
tabCore:Slider({
    text = "Pain Suppression below",
    var = "dpr_ps_hp", min = 5, max = 60, step = 5, default = 25,
    percentage = true,
})

-- === HEALING =============================================================

local tabHeal = ui:Tab("Healing")

tabHeal:Text({ text = "Who gets healed", header = true, size = 14 })
tabHeal:Checkbox({
    text = "Heal the group",
    var = "dpr_heal_party", default = true,
    tooltip = "Master switch for healing anybody but yourself."
        .. BR .. "Healing a friend selects them for the cast; the rotation then "
        .. "selects the enemy you were fighting again. That re-select is not "
        .. "verified in game yet.",
})
tabHeal:Checkbox({
    text = "Top up out of combat",
    var = "dpr_ooc_heal", default = true,
})
tabHeal:Slider({
    text = "Out-of-combat top-up below",
    var = "dpr_ooc_hp", min = 20, max = 100, step = 5, default = 80,
    percentage = true,
})
tabHeal:Slider({
    text = "Mana floor for non-emergency heals",
    var = "dpr_mana_floor", min = 0, max = 60, step = 5, default = 10,
    percentage = true,
    tooltip = "Unreadable mana counts as above the floor.",
})
tabHeal:Slider({
    text = "Tank health bias",
    var = "dpr_tank_bias", min = 0, max = 20, step = 1, default = 5,
    percentage = true,
    tooltip = "The tank is the member with an assigned TANK role, else the "
        .. "other member with the largest health pool. A heuristic: mobs' "
        .. "targets are unreadable on this client.",
})

tabHeal:Sep()
tabHeal:Text({ text = "The ladder (lowest first)", header = true, size = 14 })
tabHeal:Slider({
    text = "Emergency below",
    var = "dpr_emergency_hp", min = 5, max = 60, step = 5, default = 30,
    percentage = true,
})
tabHeal:Slider({
    text = "Main below",
    var = "dpr_main_hp", min = 20, max = 90, step = 5, default = 65,
    percentage = true,
})
tabHeal:Slider({
    text = "Light below",
    var = "dpr_light_hp", min = 40, max = 100, step = 5, default = 85,
    percentage = true,
})
tabHeal:Checkbox({
    text = "Flash Heal",
    var = "dpr_flash_heal", default = true,
})
tabHeal:Checkbox({
    text = "Greater Heal",
    var = "dpr_greater_heal", default = true,
})
tabHeal:Checkbox({
    text = "Heal / Lesser Heal",
    var = "dpr_heal_spell", default = true,
})
tabHeal:Checkbox({
    text = "Downrank",
    var = "dpr_downrank", default = false,
    tooltip = "Greater Heal rank 1 on the tank and Heal rank 2 / 4 in the "
        .. "light band, by fixed spell id and only when the spellbook has the "
        .. "rank. Method asks for it on Holy; Discipline leans on shields "
        .. "instead, so it is off here.",
})
tabHeal:Checkbox({
    text = "Renew",
    var = "dpr_renew", default = true,
})
tabHeal:Slider({
    text = "Renew below",
    var = "dpr_renew_hp", min = 20, max = 100, step = 5, default = 85,
    percentage = true,
})
tabHeal:Checkbox({
    text = "Spell weaving (Litany of Light)",
    var = "dpr_litany_weave", default = true,
    tooltip = "Method: a heal that differs from your previous one refunds mana "
        .. "with 2/2 Litany of Light.",
})

-- === GROUP ===============================================================

local tabGroup = ui:Tab("Group")

tabGroup:Checkbox({
    text = "Prayer of Healing",
    var = "dpr_poh", default = true,
})
tabGroup:Slider({
    text = "Prayer of Healing below",
    var = "dpr_poh_hp", min = 30, max = 95, step = 5, default = 70,
    percentage = true,
})
tabGroup:Slider({
    text = "Members needed",
    var = "dpr_poh_min", min = 2, max = 5, step = 1, default = 3,
    percentage = false,
})
tabGroup:Checkbox({
    text = "Inner Focus before it",
    var = "dpr_inner_focus", default = true,
    tooltip = "Method: Inner Focus + Prayer of Healing is free group burst "
        .. "and does not break the five-second rule. Inner Focus is bound by "
        .. "talent id 14751.",
})
tabGroup:Checkbox({
    text = "Prayer of Mending (if you have it)",
    var = "dpr_pom", default = true,
    tooltip = "A Holy-tree talent: dark unless you run a Disc/Holy hybrid "
        .. "such as Method's 21/30/0. On the tank, on cooldown, in combat.",
})
tabGroup:Checkbox({
    text = "Fear Ward on the tank",
    var = "dpr_fear_ward", default = false,
})
tabGroup:Checkbox({
    text = "Fade",
    var = "dpr_fade", default = true,
})
tabGroup:Slider({
    text = "Fade below your health",
    var = "dpr_fade_hp", min = 10, max = 90, step = 5, default = 50,
    percentage = true,
})
tabGroup:Checkbox({
    text = "Desperate Prayer (Dwarf)",
    var = "dpr_desperate", default = true,
})
tabGroup:Slider({
    text = "Desperate Prayer below",
    var = "dpr_desperate_hp", min = 5, max = 80, step = 5, default = 25,
    percentage = true,
})
tabGroup:Checkbox({
    text = "Psychic Scream",
    var = "dpr_scream", default = false,
    tooltip = "Panic button when surrounded. Off by default.",
})
tabGroup:Slider({
    text = "Scream with this many enemies",
    var = "dpr_scream_adds", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
})
tabGroup:Slider({
    text = "Count enemies within",
    var = "dpr_aoe_range", min = 5, max = 20, step = 1, default = 10,
    percentage = false, valueType = "yd",
    tooltip = "An enemy whose distance cannot be read is not counted.",
})

-- === DISPEL AND BUFFS ====================================================

local tabUtil = ui:Tab("Dispel and Buffs")

tabUtil:Text({ text = "Dispels", header = true, size = 14 })
tabUtil:Checkbox({
    text = "Dispel Magic on friends",
    var = "dpr_dispel_magic", default = true,
    tooltip = "Only when the combat log has shown a Magic debuff on the member.",
})
tabUtil:Checkbox({
    text = "Cure / Abolish Disease",
    var = "dpr_cure_disease", default = true,
})
tabUtil:Checkbox({
    text = "Resurrect dead members",
    var = "dpr_resurrect", default = true,
    tooltip = "Out of combat only, one attempt every twelve seconds per body.",
})

tabUtil:Sep()
tabUtil:Text({ text = "Kept up out of combat", header = true, size = 14 })
tabUtil:Checkbox({
    text = "Power Word: Fortitude",
    var = "dpr_fortitude", default = true,
})
tabUtil:Checkbox({
    text = "Inner Fire",
    var = "dpr_inner_fire", default = true,
})
tabUtil:Checkbox({
    text = "Divine Spirit",
    var = "dpr_divine_spirit", default = true,
})
tabUtil:Checkbox({
    text = "Shadow Protection",
    var = "dpr_shadow_prot", default = false,
})
tabUtil:Checkbox({
    text = "Buff the group",
    var = "dpr_group_buffs", default = true,
    tooltip = "Cast the single-target buffs above on group members missing "
        .. "them, one every two seconds, only on a CONFIRMED absent buff.",
})
tabUtil:Checkbox({
    text = "Use the Prayer versions",
    var = "dpr_prayers", default = false,
    tooltip = "Need Sacred Candles; a refused cast is retried every ten seconds.",
})

-- === DAMAGE ==============================================================

local tabDmg = ui:Tab("Damage")

tabDmg:Text({ text = "A priest with nobody to heal", header = true, size = 14 })
tabDmg:Text({
    text = "Method's levelling guide: pre-cast Power Word: Shield > Mind Blast > "
        .. "Shadow Word: Pain > wand. Healing always comes first.",
})
tabDmg:Checkbox({
    text = "Attack when nobody needs healing",
    var = "dpr_dps", default = true,
})
tabDmg:Checkbox({
    text = "...also while grouped",
    var = "dpr_dps_group", default = false,
})
tabDmg:Slider({
    text = "Nukes above mana",
    var = "dpr_dps_mana", min = 20, max = 100, step = 5, default = 50,
    percentage = true,
    tooltip = "Below this only the wand fires.",
})
tabDmg:Checkbox({
    text = "Shadow Word: Pain",
    var = "dpr_swp", default = true,
})
tabDmg:Checkbox({
    text = "Mind Blast",
    var = "dpr_mind_blast", default = true,
})
tabDmg:Checkbox({
    text = "Holy Fire",
    var = "dpr_holy_fire", default = true,
})
tabDmg:Checkbox({
    text = "Smite",
    var = "dpr_smite", default = true,
})
tabDmg:Checkbox({
    text = "Mana Burn",
    var = "dpr_mana_burn", default = false,
    tooltip = "Only against a target with a mana bar. A channel, so it blocks "
        .. "every heal while it runs: off by default.",
})
tabDmg:Checkbox({
    text = "Shoot (wand)",
    var = "dpr_wand", default = true,
    tooltip = "Needs a wand equipped.",
})
tabDmg:Slider({
    text = "Opening range",
    var = "dpr_open_range", min = 15, max = 40, step = 1, default = 30,
    percentage = false, valueType = "yd",
})

-- === BUILD ===============================================================

local tabBuild = ui:Tab("Build")
if AA.ClassicTalentView then AA.ClassicTalentView.AddTabFromNs(tabBuild, "PRIEST", ns) end

tabBuild:Text({ text = "Recommended talents", header = true, size = 14 })
tabBuild:Text({
    text = "LOWER CONFIDENCE than Holy and Shadow: Method has no Discipline "
        .. "page. The primary is the Polestar / ForeverDB 31/0/20 order; the "
        .. "alternates are Method's own.",
})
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
