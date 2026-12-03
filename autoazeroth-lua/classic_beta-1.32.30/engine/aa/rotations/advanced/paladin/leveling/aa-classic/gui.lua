-- Paladin Levelling (Classic) -- gui.lua
-- LOADS SECOND, between spells.lua and actor.lua. The settings window.
--
-- === EVERY VAR HERE IS READ BY actor.lua, AND VICE VERSA =================
--
-- Checked in both directions with python tools/check_bijection.py. A settings box
-- wired to nothing is worse than a missing control: the user moves it, nothing
-- happens, and the rotation looks broken rather than unconfigured.
--
-- === TOOLTIPS ARE SHORT HERE ON PURPOSE =================================
--
-- Owner, 2026-09-30: "dont add loads of detail to tooltips, just what it does and
-- what its for ... just do the minimal tooltips, what it does, how to use, done."
-- So every tooltip below is one or two sentences and nothing else. The reasoning,
-- the measurements and the sources live in the file comments of spells.lua and
-- actor.lua, where a maintainer will look for them and a player never has to.
--
-- === THE TWO SLIDERS THE OWNER ASKED FOR ================================
--
-- On the Survival tab:
--   pal_emergency_hp     cast the emergency heal BELOW this health
--   pal_emergency_mana   never cast it BELOW this mana
-- When both are satisfied the rotation stops a cast in flight and heals.
--
-- === WHY DROPDOWNS WHERE OTHER BUNDLES HAVE CHECKBOXES ==================
--
-- One seal, one aura and one blessing per target at a time: a second of the same
-- kind REPLACES the first. Checkboxes would let the user tick two and watch them
-- cancel each other. The seal dropdown defaults to Seal of Righteousness, which
-- is what was asked for.
--
-- JUDGEMENT DOES NOT CONSUME THE SEAL ON THIS BUILD, so seal upkeep is a refresh
-- timer and not a re-cast after every judgement. See spells.lua for the evidence.
--
-- === WHAT IS DELIBERATELY NOT HERE =======================================
--
-- Purify, Cleanse and Blessing of Freedom have no controls. This client will not
-- tell us whether a debuff is a poison, a disease or a slow, so none of the three
-- has a trigger we can read, and a toggle for a branch that can never fire is a
-- lie about what the rotation does. Divine Intervention has no control because it
-- kills the paladin to save somebody else. Grey-mob targeting lives in
-- Settings -> Combat, which the framework already honours.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then return end

-- A settings window for a rotation that cannot run is noise in the panel.
local okClass, class = pcall(function()
    return C.player and C.player.class
end)
if okClass and type(class) == "string" and class ~= "PALADIN" then return end

local ui, settings, cmd = AA.UI:New("Paladin Levelling (Classic)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd

-- A tooltip paragraph break, built with string.char rather than written as an
-- escape. House rule: the mage bundle's tooltips carry a literal backslash-n to
-- this day because an escape was pushed through a shell heredoc.
local NL = string.char(10) .. string.char(10)

-- === SEALS AND JUDGEMENT =================================================

local tabSeal = ui:Tab("Seals")

tabSeal:Text({ text = "Seals", header = true, size = 14 })

tabSeal:Dropdown({
    text = "Seal to keep up",
    var = "pal_seal_pick", default = "righteousness",
    options = {
        { value = "none",           label = "None - do not manage my seal" },
        { value = "righteousness",  label = "Seal of Righteousness - holy damage per swing" },
        { value = "crusader",       label = "Seal of the Crusader - faster attacks" },
        { value = "fury",           label = "Seal of Fury - level 10" },
        { value = "justice",        label = "Seal of Justice - level 22, stuns on hit" },
        { value = "light",          label = "Seal of Light - level 30, heals on hit" },
        { value = "wisdom",         label = "Seal of Wisdom - level 38, mana on hit" },
        { value = "martyrdom",      label = "Seal of Martyrdom - rune" },
        -- 2026-11-10, tester sso866: "no option to cast Seal of Command". A
        -- Retribution talent, so it needs the talent; without it the pick falls
        -- back to Righteousness like any other untrained seal.
        { value = "command",        label = "Seal of Command - Retribution talent" },
    },
    tooltip = "Keeps this seal up in combat, re-applying it when it runs low."
        .. NL .. "Only one seal can be active at a time. A seal you have not "
        .. "trained yet falls back to Seal of Righteousness.",
})
tabSeal:Slider({
    text = "Re-seal when less than this is left",
    var = "pal_seal_refresh", min = 0, max = 15, step = 1, default = 4,
    percentage = false, valueType = "s",
    tooltip = "Seals last 30 seconds. Raise this to never let one lapse, lower it "
        .. "to spend less mana." .. NL .. "Set to 0 to only re-seal once the seal "
        .. "has actually gone.",
})
tabSeal:Slider({
    text = "Seal mana floor",
    var = "pal_seal_mana", min = 0, max = 60, step = 5, default = 5,
    percentage = true,
    tooltip = "Will not re-seal below this mana. Kept near zero because the seal "
        .. "is cheap and is most of your damage.",
})
tabSeal:Checkbox({
    text = "Keep the seal up out of combat too",
    var = "pal_seal_ooc", default = false,
    tooltip = "Re-seals while you are walking around. Costs mana every 30 seconds "
        .. "whether you fight or not, so it is off by default.",
})
tabSeal:Checkbox({
    text = "Seal before a pull",
    var = "pal_seal_prepull", default = true,
    tooltip = "Seals out of combat only while you have an enemy selected, so your "
        .. "first swing lands with a seal on it.",
})

tabSeal:Sep()
tabSeal:Text({ text = "Judgement", header = true, size = 13 })

tabSeal:Checkbox({
    text = "Judgement",
    var = "pal_judgement", default = true,
    tooltip = "Instant ranged holy damage on a 10 second cooldown. What it does "
        .. "depends on which seal is up." .. NL .. "It does not use up your seal "
        .. "on this build, so it is safe to use on cooldown.",
})
tabSeal:Slider({
    text = "Judgement mana floor",
    var = "pal_judgement_mana", min = 0, max = 100, step = 5, default = 20,
    percentage = true,
    tooltip = "Will not judge below this mana. Raise it if you keep running dry "
        .. "and cannot afford to heal.",
})
tabSeal:Checkbox({
    text = "Only judge while a seal is up",
    var = "pal_judgement_needs_seal", default = true,
    tooltip = "A judgement with no seal active does nothing. Leave this on unless "
        .. "you are running without a seal on purpose.",
})
tabSeal:Checkbox({
    text = "Swift Judgement",
    var = "pal_swift_judgement", default = true,
    tooltip = "A free self buff on a 60 second cooldown, used in combat whenever "
        .. "it is off cooldown. Costs no mana.",
})

tabSeal:Sep()
tabSeal:Text({ text = "Optional seal swapping", header = true, size = 13 })

tabSeal:Dropdown({
    text = "Maintain judgement debuff",
    var = "pal_judge_maintain", default = "none",
    options = {
        { value = "none",     label = "None - never swap my seal" },
        { value = "crusader", label = "Judgement of the Crusader - more holy damage taken" },
        { value = "wisdom",   label = "Judgement of Wisdom - mana back when you hit" },
        { value = "light",    label = "Judgement of Light - health back when you hit" },
    },
    tooltip = "Puts the matching seal on, judges once to apply the debuff, then "
        .. "goes back to your chosen seal. The debuff lasts 40 seconds." .. NL
        .. "Costs about three globals per target. Use it on things that live a "
        .. "while; leave it on None for ordinary questing.",
})
tabSeal:Slider({
    text = "Only swap above target health",
    var = "pal_judge_maintain_hp", min = 0, max = 100, step = 5, default = 40,
    percentage = true,
    tooltip = "Skips the swap on anything already this low, since the debuff "
        .. "would not last. Only used when the dropdown above is set.",
})

-- === MELEE AND SINGLE-TARGET DAMAGE ======================================

local tabDmg = ui:Tab("Melee")

tabDmg:Text({ text = "Single target", header = true, size = 14 })

tabDmg:Checkbox({
    text = "Start melee auto attacks",
    var = "pal_auto_attack", default = true,
    tooltip = "Starts swinging once the target is in melee range. Leave this on -- "
        .. "the swing is the floor under all your damage.",
})
tabDmg:Slider({
    text = "Mana floor for damage spells",
    var = "pal_mana_floor", min = 0, max = 100, step = 5, default = 30,
    percentage = true,
    tooltip = "Below this mana the rotation stops spending on damage and just "
        .. "swings." .. NL .. "Raise it if you keep running out of mana; the seal, "
        .. "interrupts and heals have their own lower floors.",
})
tabDmg:Checkbox({
    text = "Holy Strike",
    var = "pal_holy_strike", default = true,
    tooltip = "Level 6. Instant melee holy damage on a 10 second cooldown, and "
        .. "very cheap. Used on cooldown.",
})
tabDmg:Checkbox({
    text = "Holy Shock",
    var = "pal_holy_shock", default = true,
    tooltip = "Level 30. Instant damage on a 10 second cooldown. Expensive, so it "
        .. "has its own mana floor below.",
})
tabDmg:Slider({
    text = "Holy Shock mana floor",
    var = "pal_holy_shock_mana", min = 0, max = 100, step = 5, default = 35,
    percentage = true,
    tooltip = "Will not use Holy Shock below this mana.",
})
tabDmg:Checkbox({
    text = "Exorcism",
    var = "pal_exorcism", default = true,
    tooltip = "Level 20. A big instant hit on a 15 second cooldown. Used on "
        .. "cooldown.",
})
tabDmg:Checkbox({
    text = "Exorcism only on Undead and Demons",
    var = "pal_exorcism_undead_only", default = true,
    tooltip = "Exorcism normally only works on Undead and Demons. Untick this if "
        .. "your build has lifted that restriction.",
})
tabDmg:Checkbox({
    text = "Hammer of Wrath",
    var = "pal_hammer_of_wrath", default = true,
    tooltip = "Level 44. A finisher that only works on a target near death. Used "
        .. "as soon as the target drops below the health below.",
})
tabDmg:Slider({
    text = "Hammer of Wrath below target health",
    var = "pal_hammer_of_wrath_hp", min = 5, max = 35, step = 1, default = 20,
    percentage = true,
    tooltip = "The spell's own limit is 20 percent. Lower it if you see the cast "
        .. "being refused.",
})
tabDmg:Checkbox({
    text = "Light's Vigil",
    var = "pal_lights_vigil", default = false,
    tooltip = "Level 40. A 1.5 second holy cast on a 6 second cooldown, cast at "
        .. "your target." .. NL .. "OFF BY DEFAULT: it is not clear on this build "
        .. "whether it is a damage spell or a heal. Turn it on if you know it is "
        .. "damage.",
})
tabDmg:Checkbox({
    text = "Avenging Wrath",
    var = "pal_avenging_wrath", default = true,
    tooltip = "A rune ability: a 20 second damage buff on a three minute cooldown. "
        .. "Used in combat on a healthy target.",
})
tabDmg:Slider({
    text = "Avenging Wrath above target health",
    var = "pal_avenging_wrath_hp", min = 0, max = 100, step = 5, default = 60,
    percentage = true,
    tooltip = "Saves the cooldown unless the target is at least this healthy. Set "
        .. "to 0 to use it on anything.",
})

tabDmg:Sep()
tabDmg:Text({ text = "Opening the fight", header = true, size = 13 })

tabDmg:Dropdown({
    text = "Pull with",
    var = "pal_pull", default = "auto",
    options = {
        { value = "none",      label = "Nothing - walk up and swing" },
        { value = "auto",      label = "Auto - Holy Shock, else Exorcism, else nothing" },
        { value = "holyShock", label = "Holy Shock - instant, level 30" },
        { value = "exorcism",  label = "Exorcism - Undead and Demons only" },
    },
    tooltip = "What to open with on a target that is still far away. Auto does "
        .. "nothing at all before level 20, because there is nothing to pull with.",
})
tabDmg:Checkbox({
    text = "Open with Judgement",
    var = "pal_pull_judgement", default = false,
    tooltip = "Casts Judgement on the target as the opening move when a seal is "
        .. "up. Judgement only reaches about 10 yd, so it fires only once the "
        .. "target is that close; farther out the normal pull above runs.",
})
tabDmg:Slider({
    text = "Only pull from beyond",
    var = "pal_pull_range", min = 8, max = 40, step = 1, default = 25,
    percentage = false, valueType = "yd",
    tooltip = "Closer than this the mob reaches you anyway, so the pull is "
        .. "skipped. Capped by the spell's own reach: Holy Shock (20 yd) "
        .. "fires from 15-20 yd, Exorcism (30 yd) from 25-30 yd.",
})

-- === AREA DAMAGE =========================================================

local tabAoE = ui:Tab("Area")

tabAoE:Text({ text = "Multiple enemies", header = true, size = 14 })
tabAoE:Text({
    text = "Every ability here hits around YOU, so all of it needs you standing "
        .. "in the middle of the pack.",
    size = 11,
})

tabAoE:Checkbox({
    text = "Use area damage",
    var = "pal_aoe", default = true,
    tooltip = "Master switch for this page. Off, none of the abilities below is "
        .. "used no matter how many enemies are on you.",
})
tabAoE:Slider({
    text = "Area damage from this many enemies",
    var = "pal_aoe_min_adds", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "How many enemies must be close before Divine Storm and Hammer of "
        .. "the Righteous are used.",
})
tabAoE:Slider({
    text = "Count enemies within",
    var = "pal_aoe_range", min = 5, max = 20, step = 1, default = 10,
    percentage = false, valueType = "yd",
    tooltip = "The radius used for every enemy count in this rotation. 10 yards is "
        .. "about Consecration's footprint.",
})
tabAoE:Checkbox({
    text = "Consecration",
    var = "pal_consecration", default = true,
    tooltip = "Level 20. Damages everything standing near you for 8 seconds, on an "
        .. "8 second cooldown. Your main area damage, and mana expensive.",
})
tabAoE:Slider({
    text = "Consecration mana floor",
    var = "pal_consecration_mana", min = 0, max = 100, step = 5, default = 40,
    percentage = true,
    tooltip = "Will not consecrate below this mana.",
})
tabAoE:Slider({
    text = "Consecrate from this many enemies",
    var = "pal_consecration_min_adds", min = 1, max = 8, step = 1, default = 2,
    percentage = false,
    tooltip = "Set to 1 to consecrate single targets as well, which is what you "
        .. "want when tanking.",
})
tabAoE:Checkbox({
    text = "Divine Storm",
    var = "pal_divine_storm", default = true,
    tooltip = "A rune ability: instant melee area damage on a 10 second cooldown.",
})
tabAoE:Checkbox({
    text = "Hammer of the Righteous",
    var = "pal_hammer_righteous", default = true,
    tooltip = "Level 40. Instant melee area damage on a 6 second cooldown.",
})
tabAoE:Checkbox({
    text = "Holy Wrath",
    var = "pal_holy_wrath", default = true,
    tooltip = "Level 50. A 2 second cast on a one minute cooldown that hits "
        .. "everything around you. Expensive, so it has its own enemy count below.",
})
tabAoE:Slider({
    text = "Holy Wrath from this many enemies",
    var = "pal_holy_wrath_min_adds", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "How many enemies must be close before Holy Wrath is worth its "
        .. "cooldown.",
})

-- === SURVIVAL ============================================================

local tabLive = ui:Tab("Survival")

tabLive:Text({ text = "Emergency heal", header = true, size = 14 })

tabLive:Checkbox({
    text = "Emergency heal",
    var = "pal_emergency_heal", default = true,
    tooltip = "Heals you the moment you drop below the health below, ahead of "
        .. "everything else the rotation might do.",
})
tabLive:Slider({
    text = "Heal me below",
    var = "pal_emergency_hp", min = 5, max = 90, step = 5, default = 35,
    percentage = true,
    tooltip = "Health at or under which the heal fires." .. NL .. "Raise it if you "
        .. "pull more than one mob at a time, lower it if you keep stopping to "
        .. "heal.",
})
tabLive:Slider({
    text = "But never below this mana",
    var = "pal_emergency_mana", min = 0, max = 80, step = 5, default = 15,
    percentage = true,
    tooltip = "The heal will not be cast below this mana." .. NL .. "Set to 0 to "
        .. "spend your last mana on a heal.",
})
tabLive:Dropdown({
    text = "Heal with",
    var = "pal_emergency_spell", default = "holyLight",
    options = {
        { value = "holyLight",    label = "Holy Light - big, 2.5s cast" },
        { value = "auto",         label = "Auto - Flash of Light in combat, Holy Light out" },
        { value = "flashOfLight", label = "Flash of Light - small, 1.5s cast" },
        { value = "divineLight",  label = "Divine Light - rune, big, 2.5s cast" },
    },
    tooltip = "Which heal the emergency uses. A spell you have not trained falls "
        .. "back to one you have.",
})
tabLive:Checkbox({
    text = "Interrupt my own cast to heal",
    var = "pal_emergency_interrupt", default = true,
    tooltip = "Stops a spell you are already casting so the heal can go out "
        .. "immediately." .. NL .. "Untick it to let the current cast finish first.",
})
tabLive:Checkbox({
    text = "Concentration Aura before healing",
    var = "pal_emergency_concentration", default = false,
    tooltip = "In combat, switches to Concentration Aura before the emergency heal so "
        .. "hits do not push the cast back, then switches back to your aura "
        .. "afterwards." .. NL .. "Level 22. Costs one global cooldown before the heal.",
})

tabLive:Sep()
tabLive:Text({ text = "Topping up", header = true, size = 13 })

tabLive:Checkbox({
    text = "Heal to full when out of combat",
    var = "pal_top_up", default = true,
    tooltip = "Turns leftover mana into health between fights so you start the "
        .. "next pull healthy. Uses the big efficient heal.",
})
tabLive:Slider({
    text = "Top up below",
    var = "pal_top_up_hp", min = 5, max = 95, step = 5, default = 70,
    percentage = true,
    tooltip = "Health under which the out-of-combat heal fires. No mana floor "
        .. "applies out of combat.",
})

tabLive:Sep()
tabLive:Text({ text = "Cleansing", header = true, size = 13 })

tabLive:Checkbox({
    text = "Cleanse out of combat",
    var = "pal_cleanse_ooc", default = true,
    tooltip = "Cures disease and poison (and magic once you have Cleanse) on "
        .. "yourself, and on your party if the box below is ticked.",
})
tabLive:Checkbox({
    text = "Cleanse in combat",
    var = "pal_cleanse_combat", default = false,
    tooltip = "Also cures during a fight. Off by default: some mobs apply a "
        .. "disease over and over and the cure would eat your mana.",
})
tabLive:Checkbox({
    text = "Cleanse party members too",
    var = "pal_cleanse_party", default = true,
    tooltip = "Cures your party after yourself, using the two switches above.",
})
tabLive:Slider({
    text = "Cleanse mana floor",
    var = "pal_cleanse_mana", min = 0, max = 80, step = 5, default = 30,
    percentage = true,
    tooltip = "Will not cleanse below this mana. Casts are also spaced at least "
        .. "three seconds apart.",
})

tabLive:Sep()
tabLive:Text({ text = "Panic buttons", header = true, size = 13 })

tabLive:Checkbox({
    text = "Divine Protection",
    var = "pal_divine_protection", default = true,
    tooltip = "Level 6. Six seconds of heavy damage reduction -- long enough for "
        .. "one heal. Used at the health below.",
})
tabLive:Slider({
    text = "Divine Protection below",
    var = "pal_divine_protection_hp", min = 5, max = 70, step = 5, default = 35,
    percentage = true,
    tooltip = "Health at or under which Divine Protection is used.",
})
tabLive:Checkbox({
    text = "Divine Shield",
    var = "pal_divine_shield", default = true,
    tooltip = "Level 34. Ten seconds of immunity. Saved for lower health than "
        .. "Divine Protection.",
})
tabLive:Slider({
    text = "Divine Shield below",
    var = "pal_divine_shield_hp", min = 5, max = 50, step = 5, default = 20,
    percentage = true,
    tooltip = "Health at or under which the bubble is used.",
})
tabLive:Checkbox({
    text = "Blessing of Protection on myself",
    var = "pal_blessing_of_protection", default = false,
    tooltip = "Level 10. Stops physical damage for six seconds." .. NL .. "OFF BY "
        .. "DEFAULT: on some builds it also stops you attacking. Turn it on if you "
        .. "have checked that it does not.",
})
tabLive:Slider({
    text = "Blessing of Protection below",
    var = "pal_blessing_of_protection_hp", min = 5, max = 50, step = 5, default = 15,
    percentage = true,
    tooltip = "Health at or under which it is used. Only used if the box above is "
        .. "ticked.",
})
tabLive:Checkbox({
    text = "Lay on Hands",
    var = "pal_lay_on_hands", default = true,
    tooltip = "Heals you to full on a twenty minute cooldown. The last resort, "
        .. "used at the lowest health of anything on this page.",
})
tabLive:Slider({
    text = "Lay on Hands below",
    var = "pal_lay_on_hands_hp", min = 1, max = 30, step = 1, default = 12,
    percentage = true,
    tooltip = "Health at or under which Lay on Hands is used.",
})
tabLive:Checkbox({
    text = "Sacred Shield",
    var = "pal_sacred_shield", default = true,
    tooltip = "A rune ability: a 60 second shield on yourself, kept up whenever it "
        .. "is missing.",
})
tabLive:Slider({
    text = "Sacred Shield mana floor",
    var = "pal_sacred_shield_mana", min = 0, max = 100, step = 5, default = 25,
    percentage = true,
    tooltip = "Will not refresh the shield below this mana.",
})

tabLive:Sep()
tabLive:Text({ text = "The group", header = true, size = 13 })

tabLive:Checkbox({
    text = "Heal party members",
    var = "pal_heal_party", default = false,
    tooltip = "Heals the lowest party member under the health below. Off by "
        .. "default because every heal is a global not spent killing.",
})
tabLive:Slider({
    text = "Heal party below",
    var = "pal_heal_party_hp", min = 5, max = 95, step = 5, default = 45,
    percentage = true,
    tooltip = "Health under which a party member is treated as hurt. Also used by "
        .. "the two cooldowns below.",
})
tabLive:Checkbox({
    text = "Blessing of Sacrifice on a hurt party member",
    var = "pal_blessing_of_sacrifice", default = false,
    tooltip = "Level 46. Moves some of their damage onto you. Never used while you "
        .. "are below your own emergency health.",
})
tabLive:Checkbox({
    text = "Divine Sacrifice when the group is hurt",
    var = "pal_divine_sacrifice", default = false,
    tooltip = "A rune ability on a two minute cooldown that redirects party damage "
        .. "to you for ten seconds. Pointless solo.",
})
tabLive:Slider({
    text = "Divine Sacrifice from this many hurt",
    var = "pal_divine_sacrifice_hurt", min = 2, max = 5, step = 1, default = 2,
    percentage = false,
    tooltip = "How many party members must be hurt before the cooldown is used.",
})
tabLive:Checkbox({
    text = "Resurrect dead party members",
    var = "pal_rez", default = true,
    tooltip = "Casts Redemption on a dead party member, out of combat only.",
})

-- === BLESSINGS AND AURAS =================================================

local tabBuff = ui:Tab("Blessings")

tabBuff:Text({ text = "Aura and blessing", header = true, size = 14 })

tabBuff:Dropdown({
    text = "Aura",
    var = "pal_aura", default = "auto",
    options = {
        { value = "none",          label = "None - do not manage my aura" },
        { value = "auto",          label = "Auto - Devotion Aura" },
        { value = "devotion",      label = "Devotion Aura - armour" },
        { value = "retribution",   label = "Retribution Aura - hurts what hits you" },
        { value = "concentration", label = "Concentration Aura - no casting pushback" },
        { value = "fire",          label = "Fire Resistance Aura - level 36" },
        { value = "frost",         label = "Frost Resistance Aura - level 32" },
        { value = "shadow",        label = "Shadow Resistance Aura - level 28" },
    },
    tooltip = "Keeps this aura up. Auras are permanent, so this costs one cast per "
        .. "login." .. NL .. "Only one aura can be active. Pick a resistance aura "
        .. "yourself when you know what is hitting you.",
})
tabBuff:Dropdown({
    text = "Blessing",
    var = "pal_blessing", default = "auto",
    options = {
        { value = "none",      label = "None - do not manage my blessing" },
        { value = "auto",      label = "Auto - Might" },
        { value = "might",     label = "Blessing of Might - attack power" },
        { value = "wisdom",    label = "Blessing of Wisdom - mana regeneration" },
        { value = "kings",     label = "Blessing of Kings - level 20, all stats" },
        { value = "light",     label = "Blessing of Light - level 40, bigger heals" },
        { value = "salvation", label = "Blessing of Salvation - less threat" },
    },
    tooltip = "Keeps this blessing on yourself. Might for damage, Wisdom if you "
        .. "keep running out of mana." .. NL .. "A Greater version cast by someone "
        .. "else counts, so it will not try to overwrite one.",
})
tabBuff:Checkbox({
    text = "Bless party members too",
    var = "pal_blessing_party", default = false,
    tooltip = "Applies your chosen blessing to party members who have none. It "
        .. "does not pick a different blessing per class.",
})
tabBuff:Slider({
    text = "Blessing and aura mana floor",
    var = "pal_blessing_mana", min = 0, max = 100, step = 5, default = 20,
    percentage = true,
    tooltip = "Will not re-buff below this mana.",
})
tabBuff:Checkbox({
    text = "Re-buff in combat too",
    var = "pal_blessing_combat", default = false,
    tooltip = "Blessings last an hour, so mid-fight is usually a waste of a "
        .. "global. Tick it if you are being dispelled." .. NL .. "The seal and the "
        .. "aura are managed in combat regardless.",
})
tabBuff:Checkbox({
    text = "Horn of Lordaeron",
    var = "pal_horn", default = true,
    tooltip = "A rune ability: a two minute party buff, kept up on yourself.",
})
tabBuff:Checkbox({
    text = "Righteous Fury",
    var = "pal_righteous_fury", default = false,
    tooltip = "Greatly increases the threat your holy damage makes. Tick it only "
        .. "when you are the one tanking.",
})
tabBuff:Checkbox({
    text = "Inspiration Exemplar",
    var = "pal_inspiration_exemplar", default = false,
    tooltip = "A rune ability that puts a buff on you, kept up when missing."
        .. NL .. "Off by default because its effect could not be confirmed on this "
        .. "build.",
})

-- === CONTROL AND TARGETING ===============================================

local tabCtl = ui:Tab("Control")

tabCtl:Text({ text = "Interrupts", header = true, size = 14 })

tabCtl:Checkbox({
    text = "Interrupt casts",
    var = "pal_interrupt", default = true,
    tooltip = "Stops an enemy that is casting, using Rebuke if you have it. Uses "
        .. "its own low mana floor rather than the damage one.",
})
tabCtl:Slider({
    text = "Interrupt mana floor",
    var = "pal_interrupt_mana", min = 0, max = 60, step = 5, default = 10,
    percentage = true,
    tooltip = "Will not interrupt, stun or crowd control below this mana.",
})
tabCtl:Checkbox({
    text = "Hammer of Justice to interrupt",
    var = "pal_hoj_interrupt", default = true,
    tooltip = "Level 8. Uses the stun to stop a cast when nothing better is "
        .. "available." .. NL .. "Untick it in dungeons, where the stun is better "
        .. "saved for a dangerous add.",
})
tabCtl:Checkbox({
    text = "Hammer of Justice on a runner",
    var = "pal_hoj_runner", default = true,
    tooltip = "Stuns a fleeing mob instead of chasing it, so it cannot drag its "
        .. "friends back to you.",
})
tabCtl:Slider({
    text = "Runner threshold",
    var = "pal_hoj_runner_hp", min = 5, max = 60, step = 5, default = 25,
    percentage = true,
    tooltip = "Target health at or under which the stun is used on a runner. Mobs "
        .. "usually flee around 20 percent.",
})

tabCtl:Sep()
tabCtl:Text({ text = "Crowd control", header = true, size = 13 })

tabCtl:Checkbox({
    text = "Repentance a second attacker",
    var = "pal_repentance", default = false,
    tooltip = "Level 20. Incapacitates an enemy that is attacking you but is NOT "
        .. "your current target, for six seconds." .. NL .. "Off by default: it "
        .. "breaks as soon as anything damages it, so it is occasionally wasted.",
})
tabCtl:Slider({
    text = "Repentance from this many enemies",
    var = "pal_repentance_min_adds", min = 2, max = 6, step = 1, default = 2,
    percentage = false,
    tooltip = "How many enemies must be close before Repentance is used.",
})
tabCtl:Slider({
    text = "and only below my health",
    var = "pal_repentance_hp", min = 5, max = 95, step = 5, default = 50,
    percentage = true,
    tooltip = "Both conditions must hold: enough enemies and your health under "
        .. "this.",
})

tabCtl:Sep()
tabCtl:Text({ text = "Targeting and facing", header = true, size = 13 })

tabCtl:Checkbox({
    text = "Engage what attacks me or my party",
    var = "pal_auto_engage", default = true,
    tooltip = "Targets whatever is attacking you and fights it, even before you "
        .. "are in combat yourself.",
})
tabCtl:Checkbox({
    text = "Defend party members too",
    var = "pal_engage_party", default = true,
    tooltip = "Also picks up things attacking party1-4. Untick to only respond to "
        .. "things on you.",
})
tabCtl:Slider({
    text = "Respect my target clear for",
    var = "pal_engage_respect_clear", min = 0, max = 20, step = 1, default = 5,
    percentage = false, valueType = "s",
    tooltip = "After YOU clear your target, the rotation waits this long before "
        .. "picking a new one, so you can run away.",
})
tabCtl:Checkbox({
    text = "Only turn me to face when I am attacked",
    var = "pal_face_when_attacked", default = true,
    tooltip = "The rotation turns you to face a target before casting. With this "
        .. "on it only does so while something is attacking you.",
})

return ui
