-- Priest Levelling (Classic) -- gui.lua
--
-- LOADS SECOND, between spells.lua and actor.lua. The settings window.
--
-- === EVERY VAR HERE IS READ BY actor.lua, AND VICE VERSA =================
--
-- Checked in both directions by tools/check_bijection.py. A settings box wired
-- to nothing is worse than a missing control: the user moves it, nothing
-- happens, and the rotation looks broken rather than unconfigured.
--
-- === WHY THE THRESHOLDS ARE THE INTERESTING PART =========================
--
-- A mage's panel is mostly on/off switches, because a mage either casts
-- Frostbolt or it does not. A priest's whole kit is the same question asked at
-- different prices -- Renew is cheap and slow, Heal is the middle, Flash Heal is
-- expensive and instant, Power Word: Shield prevents instead of repairing -- so
-- the settings that matter are the HEALTH NUMBERS that decide which one you buy.
-- They are laid out top to bottom in the order the rotation reads them.
--
-- === WHAT IS DELIBERATELY NOT HERE =======================================
--
--   * NO PARTY HEALING CONTROLS. Not an oversight and not laziness: Cast(unit)
--     targets the unit, so healing party1 hands your target to party1 and the
--     rotation then finds a friendly target and stops fighting. actor.lua
--     documents the mechanism. There is nothing to configure until that is
--     fixed, and a dead "heal my party" checkbox would be a lie.
--   * NO SELF-DISPEL. Cure Disease, Abolish Disease and Dispel Magic all resolve
--     on this build, and nothing on this client can tell us a disease or a curse
--     is actually on us -- Classic.auraList reports id, stacks and name and no
--     dispel school. A toggle for a cure that cannot know when it is needed
--     would either fire every tick or never. spells.lua has the measurement.
--   * GREY-MOB TARGETING lives in Settings -> Combat, not here. It is bot-wide
--     policy, not a per-class preference (owner, 2026-09-23).
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then return end

-- A settings window for a rotation that cannot run is noise in the panel.
local okClass, class = pcall(function()
    return C.player and C.player.class
end)
if okClass and type(class) == "string" and class ~= "PRIEST" then return end

local ui, settings, cmd = AA.UI:New("Priest Levelling (Classic)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd

-- A REAL LINE BREAK, BUILT RATHER THAN ESCAPED. The three older classic bundles
-- carry a literal backslash-n in their tooltip strings, which Lua reads as the
-- two characters rather than a newline; string.char(10) is the house rule for
-- control characters and it is what actually breaks the line.
local BR = string.char(10) .. string.char(10)

-- === DAMAGE ==============================================================

local tabDmg = ui:Tab("Damage")

tabDmg:Text({ text = "How the mob actually dies", header = true, size = 14 })

tabDmg:Checkbox({
    text = "Shoot (wand)",
    var = "priest_wand", default = true,
    tooltip = "THE WAND IS THE DAMAGE while levelling, and this is not a "
        .. "preference. Spirit regen only starts five seconds after your last "
        .. "cast, so every extra Smite is mana you then sit down for."
        .. BR .. "It is started as soon as the dots are up, ABOVE the nuke, "
        .. "rather than as a last resort -- it costs nothing and it does not "
        .. "reset the five-second rule."
        .. BR .. "Needs a wand equipped. Buy the next one the moment it is "
        .. "available; without one, killing anything slows to a crawl.",
})

tabDmg:Dropdown({
    text = "Mana nuke",
    var = "priest_nuke", default = "smite",
    options = {
        { value = "smite",    label = "Smite - cheapest, fastest" },
        { value = "holyfire", label = "Holy Fire - hits harder, long cast" },
        { value = "mindflay", label = "Mind Flay - channel, Shadow" },
        { value = "none",     label = "None - the wand does the damage" },
    },
    tooltip = "The spell that runs when there is mana to spare. ONE CHOICE, not "
        .. "three toggles, because only one of them can have the global."
        .. BR .. "Smite is the default for the same reason the guide leads with "
        .. "it: cheapest per cast, and the fastest cast, which matters when the "
        .. "mob is hitting you while you stand there."
        .. BR .. "Holy Fire trades a long cast for more damage. Mind Flay is a "
        .. "channel: more damage per mana, and you are rooted in place for the "
        .. "whole of it."
        .. BR .. "None leaves the damage to the wand and the dots: no nuke at "
        .. "all, whatever your mana."
        .. BR .. "Falls back down the list if your pick is not trained yet.",
})
tabDmg:Slider({
    text = "Mana floor for nukes",
    var = "priest_mana_floor", min = 0, max = 100, step = 5, default = 25,
    percentage = true,
    tooltip = "Below this the rotation stops spending mana on damage and lets "
        .. "the dots and the wand finish the job."
        .. BR .. "This is the single most important number on the page. Arriving "
        .. "at the next pull empty costs a sit-down; the last Smite of this pull "
        .. "buys a second and a half.",
})

tabDmg:Sep()
tabDmg:Text({ text = "Dots and openers", header = true, size = 13 })

tabDmg:Checkbox({
    text = "Shadow Word: Pain",
    var = "priest_swp", default = true,
    tooltip = "The best damage per point of mana the class has: cast once, tick "
        .. "for the rest of the fight. It sits ABOVE the mana floor because it "
        .. "pays for itself, unlike the nuke.",
})
tabDmg:Slider({
    text = "Skip dots below target health",
    var = "priest_dot_min_hp", min = 0, max = 90, step = 5, default = 25,
    percentage = true,
    tooltip = "A full-price dot on a mob that will be dead in two ticks is the "
        .. "most common way a levelling priest wastes mana. Above this much "
        .. "target health the dot is worth it; below it, wand the thing down."
        .. BR .. "Applies to Shadow Word: Pain and Devouring Plague."
        .. BR .. "A target whose health cannot be read is dotted anyway -- "
        .. "refusing on 'cannot tell' would quietly turn the dot off.",
})
tabDmg:Checkbox({
    text = "Open with Holy Fire",
    var = "priest_holy_fire_opener", default = true,
    tooltip = "The guide's opener: Holy Fire first if it is trained, because it "
        .. "leaves a burn behind and you are not being hit yet, so the long cast "
        .. "is free."
        .. BR .. "Only on a fresh mob (above 80% health) and only while its burn "
        .. "is not already up, so it cannot turn into a second nuke.",
})
tabDmg:Checkbox({
    text = "Devouring Plague",
    var = "priest_devouring_plague", default = true,
    tooltip = "Level 20, Shadow, 24-second cooldown. A big dot for a big price: "
        .. "roughly a fifth of your bar per cast at the level you learn it."
        .. BR .. "Sits BELOW the mana floor, unlike Shadow Word: Pain, because "
        .. "it only pays off on something that lives long enough to take all of "
        .. "it. Untick it if you are pulling things that die in six seconds.",
})

tabDmg:Sep()
tabDmg:Text({ text = "The expensive buttons", header = true, size = 13 })

tabDmg:Checkbox({
    text = "Mind Blast",
    var = "priest_mind_blast", default = true,
    tooltip = "The biggest single hit in the kit, the most expensive thing in it "
        .. "per point of damage, and it makes threat you have no way to shed."
        .. BR .. "That last part is why it is a toggle: in a dungeon it is how a "
        .. "priest pulls a mob off the tank and onto itself.",
})
tabDmg:Slider({
    text = "Mind Blast only above mana",
    var = "priest_mind_blast_mana", min = 0, max = 100, step = 5, default = 40,
    percentage = true,
    tooltip = "Its own gate, on top of the nuke floor above, because it costs "
        .. "about twice what Smite does. Set it high to keep Mind Blast as an "
        .. "opener only.",
})
tabDmg:Checkbox({
    text = "Mana Burn",
    var = "priest_mana_burn", default = false,
    tooltip = "OFF BY DEFAULT. It is a three-second channel that deals no damage "
        .. "worth counting; all it buys is a caster that can no longer nuke you."
        .. BR .. "Against anything without a mana bar it is pure waste, so the "
        .. "rotation checks the target's power type before channelling. Worth "
        .. "switching on if you are grinding casters.",
})

tabDmg:Sep()
tabDmg:Text({ text = "More than one of them", header = true, size = 13 })

tabDmg:Checkbox({
    text = "Holy Nova",
    var = "priest_holy_nova", default = true,
    tooltip = "Caster-centred, so it needs no target and no facing -- and it is "
        .. "expensive, does modest damage, and pulls everything that hears it."
        .. BR .. "Which is why it waits for a real add count instead of firing at "
        .. "the second mob.",
})
tabDmg:Slider({
    text = "Holy Nova from this many enemies",
    var = "priest_aoe_min_adds", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "How many hostiles must be close before Holy Nova is worth a "
        .. "global and its mana.",
})
tabDmg:Slider({
    text = "Count enemies within",
    var = "priest_aoe_range", min = 5, max = 20, step = 1, default = 10,
    percentage = false, valueType = "yd",
    tooltip = "The radius used for every 'how many are on me' question on this "
        .. "page: Holy Nova, Psychic Scream, and whether to pre-shield."
        .. BR .. "An enemy whose distance cannot be read is NOT counted, so this "
        .. "can only ever under-count -- it never invents a mob that would fire "
        .. "Holy Nova into thin air.",
})

-- === HEALING =============================================================

local tabHeal = ui:Tab("Healing")

tabHeal:Text({ text = "Read top to bottom", header = true, size = 14 })
tabHeal:Text({
    text = "The rotation checks these in this order: shield, then Renew, then a "
        .. "heal. Keep the numbers in that order too -- Renew highest, the panic "
        .. "heal lowest.",
})

tabHeal:Checkbox({
    text = "Power Word: Shield",
    var = "priest_shield", default = true,
    tooltip = "Damage PREVENTED costs less mana than the same damage healed, "
        .. "which is why the shield is checked before any heal."
        .. BR .. "It also stops pushback, so a cast started under a shield "
        .. "actually finishes."
        .. BR .. "The rotation will not re-shield for 15 seconds after casting "
        .. "one, because Weakened Soul would refuse it anyway -- the guide is "
        .. "explicit: do not spam it.",
})
tabHeal:Slider({
    text = "Shield below health",
    var = "priest_shield_hp", min = 5, max = 100, step = 5, default = 85,
    percentage = true,
    tooltip = "Deliberately HIGH. A shield put up at 85% absorbs the same amount "
        .. "as one put up at 30%, and at 85% you still have the health to be "
        .. "wrong about how bad the fight is.",
})
tabHeal:Checkbox({
    text = "Shield before pulling",
    var = "priest_preshield", default = true,
    tooltip = "Out of combat, with something hostile actually nearby, the shield "
        .. "goes up before the first cast. The guide calls this one of the best "
        .. "things a level-20 priest can do."
        .. BR .. "COSTS MANA WHEN IT GUESSES WRONG: a shield lasts 30 seconds "
        .. "and locks you out for 15, so it only fires with an enemy inside the "
        .. "count radius on the Damage tab. If nothing can be counted, it waits "
        .. "and shields in combat instead.",
})

tabHeal:Sep()
tabHeal:Text({ text = "Heals", header = true, size = 13 })

tabHeal:Checkbox({
    text = "Renew",
    var = "priest_renew", default = true,
    tooltip = "The cheapest healing per point of mana you have, and it ticks "
        .. "while you keep attacking -- so it is checked BEFORE the cast-time "
        .. "heals, not after them."
        .. BR .. "Any rank counts as up, including one somebody else put on you.",
})
tabHeal:Slider({
    text = "Renew below health",
    var = "priest_renew_hp", min = 5, max = 100, step = 5, default = 70,
    percentage = true,
    tooltip = "The highest of the three health numbers. The usual shape of a "
        .. "fight should be: Renew here, and a real heal only if that was not "
        .. "enough.",
})
tabHeal:Checkbox({
    text = "Renew while running",
    var = "priest_renew_moving", default = true,
    tooltip = "RENEW IS THE ONLY HEAL THAT LANDS WHILE MOVING. Every other heal "
        .. "in the kit has a cast time, so while you are running this toggle is "
        .. "the difference between healing and just running."
        .. BR .. "Untick it if you would rather not spend mana during a getaway.",
})
tabHeal:Slider({
    text = "Heal below health",
    var = "priest_heal_hp", min = 5, max = 100, step = 5, default = 55,
    percentage = true,
    tooltip = "Where the cast-time heal starts: Heal, or Lesser Heal until you "
        .. "learn it at 16."
        .. BR .. "Nothing happens on this branch while you are moving -- a "
        .. "cast-time heal cannot land on the run, and pretending otherwise just "
        .. "stalls the rotation.",
})
tabHeal:Slider({
    text = "Flash Heal below health",
    var = "priest_flash_hp", min = 5, max = 90, step = 5, default = 35,
    percentage = true,
    tooltip = "The panic number. Below this the heal chosen is Flash Heal, which "
        .. "costs noticeably more for the same healing."
        .. BR .. "AND IS WORTH IT: it lands in half the time, and at this much "
        .. "health the mana is cheaper than the corpse run. Keep it below the "
        .. "Heal number above.",
})
tabHeal:Checkbox({
    text = "Use Greater Heal when trained",
    var = "priest_greater_heal", default = false,
    tooltip = "OFF BY DEFAULT, even though it is the bigger heal. Greater Heal "
        .. "(level 40) is the raid heal: roughly twice the mana of Heal for "
        .. "roughly twice the healing, which is exactly the wrong trade while "
        .. "levelling, where the thing you run out of is mana and not healing "
        .. "per cast."
        .. BR .. "Switch it on for dungeons, or once your gear has mana on it.",
})

tabHeal:Sep()
tabHeal:Text({ text = "Free healing", header = true, size = 13 })

tabHeal:Checkbox({
    text = "Racial panic heal (Desperate Prayer)",
    var = "priest_racial_panic", default = true,
    tooltip = "DWARF ONLY -- the level-10 class quest ability. Instant, free, "
        .. "and on a long cooldown, which makes it strictly better than any heal "
        .. "cast at the same moment: no cast time to be pushed back, no mana."
        .. BR .. "On any other race this does nothing at all, because the "
        .. "spellbook does not have it. That is what Spell:Known() is for.",
})
tabHeal:Slider({
    text = "Desperate Prayer below health",
    var = "priest_racial_panic_hp", min = 5, max = 90, step = 5, default = 25,
    percentage = true,
    tooltip = "Low on purpose: it is a long cooldown, so spending it at 60% "
        .. "means not having it at 15%.",
})

-- === BUFFS ===============================================================

local tabBuff = ui:Tab("Buffs")

tabBuff:Text({ text = "Kept up out of combat", header = true, size = 14 })
tabBuff:Text({
    text = "All of these are re-applied only while out of combat, and only when "
        .. "the buff is confirmed ABSENT. A buff we cannot read counts as up and "
        .. "is left alone: treating 'cannot tell' as missing re-casts every tick "
        .. "and starves everything below it.",
})

tabBuff:Checkbox({
    text = "Power Word: Fortitude",
    var = "priest_fortitude", default = true,
    tooltip = "Stamina, which on a levelling priest is the difference between "
        .. "surviving the second mob and not."
        .. BR .. "A RAID'S PRAYER OF FORTITUDE SATISFIES IT. Same buff slot, and "
        .. "the server will not let the weaker single-target version replace it, "
        .. "so without that rule this would re-cast for ever under a raid buff. "
        .. "That exact bug was reported on the mage bundle on 2026-09-27.",
})
tabBuff:Checkbox({
    text = "Inner Fire",
    var = "priest_inner_fire", default = true,
    tooltip = "Armour and spell power for a handful of charges that melee hits "
        .. "burn through. The guide lists it with Touch of Weakness as the "
        .. "pre-pull habit worth keeping: cast it before you pull, not after you "
        .. "are already being hit.",
})
tabBuff:Checkbox({
    text = "Divine Spirit",
    var = "priest_divine_spirit", default = true,
    tooltip = "Spirit, i.e. mana regen, which is the resource this whole page is "
        .. "really about. Level 30 and talent-gated, so it simply does not fire "
        .. "until you have it."
        .. BR .. "A raid's Prayer of Spirit satisfies it, same slot.",
})
tabBuff:Checkbox({
    text = "Shadow Protection",
    var = "priest_shadow_protection", default = false,
    tooltip = "OFF BY DEFAULT. Level 30, and about a fifth of your bar per cast "
        .. "for resistance to ONE school of magic -- worth it in Shadow-heavy "
        .. "zones and dungeons, and a waste of a sit-down everywhere else."
        .. BR .. "A raid's Prayer of Shadow Protection satisfies it.",
})
tabBuff:Checkbox({
    text = "Fear Ward",
    var = "priest_fear_ward", default = false,
    tooltip = "OFF BY DEFAULT even though the guide says to train it at 20, and "
        .. "the guide is right -- it is the best thing a priest brings to an "
        .. "early dungeon."
        .. BR .. "IT IS A COOLDOWN, THOUGH. Keeping it up on yourself out of "
        .. "combat spends it on whatever wanders past instead of on the pull "
        .. "where a fear would actually kill someone. Switch it on when you are "
        .. "soloing something that fears.",
})
tabBuff:Checkbox({
    text = "Racial self buff (pre-pull)",
    var = "priest_racial_buff", default = true,
    tooltip = "The two racial quest abilities that are SELF BUFFS. They are NOT "
        .. "both learned at the same level -- this tooltip said level 10 for both "
        .. "until 2026-09-27, and class_spells.lua says otherwise:"
        .. BR .. "UNDEAD - Touch of Weakness, LEVEL 10, which the guide singles "
        .. "out as a massive reduction to incoming melee damage."
        .. BR .. "TROLL - Shadowguard, LEVEL 20, a charge-based damage shield. "
        .. "Nothing happens on this control on a Troll below 20; the Troll "
        .. "level-10 ability is Hex of Weakness, on the Utility tab."
        .. BR .. "Anything else gets nothing here, and that costs nothing: the "
        .. "branch is gated on your spellbook, not on your race.",
})

-- === UTILITY =============================================================

local tabUtil = ui:Tab("Utility")

tabUtil:Text({ text = "Panic buttons", header = true, size = 14 })
-- SCOPED TO THIS SECTION, and it has to be. The sentence used to say "everything
-- on this tab", which stopped being true the moment Hex of Weakness was split out
-- of the racial checkbox and landed further down: that one is a plain toggle with
-- no health gate, correctly -- it is a cheap debuff that blocks nothing, so there
-- is nothing to gate on health. Every control ABOVE the "Damage racials"
-- separator is what the sentence is about.
tabUtil:Text({
    text = "Each panic button below costs a global cooldown at the worst possible "
        .. "moment, so it has a health gate rather than being a plain toggle. The "
        .. "damage racials further down are ordinary toggles.",
})

tabUtil:Checkbox({
    text = "Psychic Scream",
    var = "priest_psychic_scream", default = true,
    tooltip = "Fear everything in melee for eight seconds, which is a heal and a "
        .. "half."
        .. BR .. "WHAT IT COSTS: feared mobs RUN, frequently into more mobs, and "
        .. "they come back. This bundle left it out entirely for that reason "
        .. "until there were health gates to put under it. Indoors, or on a "
        .. "ledge, think twice.",
})
tabUtil:Slider({
    text = "Scream below health",
    var = "priest_scream_hp", min = 5, max = 90, step = 5, default = 30,
    percentage = true,
    tooltip = "One of two triggers; either is enough on its own.",
})
tabUtil:Slider({
    text = "Or scream at this many in melee",
    var = "priest_scream_min_adds", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "The other trigger: being surrounded, whatever your health says. "
        .. "Set it to 8 to make health the only reason you ever fear."
        .. BR .. "STARTS AT 2, like the Holy Nova count, and for the same reason: "
        .. "'how many are on me' is not a meaningful question at 1. At 1 this "
        .. "trigger is satisfied in every fight -- the two triggers are an OR, so "
        .. "the health number above would become decorative and you would fear "
        .. "on cooldown from full health, scattering runners into the next camp.",
})

tabUtil:Checkbox({
    text = "Fade",
    var = "priest_fade", default = true,
    tooltip = "Drops threat, which is not the same as dropping the mob."
        .. BR .. "ONLY FIRES IN A GROUP, because that is the only place it does "
        .. "anything: it hands the mob back to the tank. Solo, the mob has "
        .. "nobody else to go to and you have spent a global for nothing."
        .. BR .. "Temporary, too -- the guide's warning is that the tank still "
        .. "has to do something about the mob before Fade ends.",
})
tabUtil:Slider({
    text = "Fade below health",
    var = "priest_fade_hp", min = 5, max = 100, step = 5, default = 50,
    percentage = true,
    tooltip = "How bad the threat accident has to be before Fade is worth the "
        .. "global.",
})

tabUtil:Checkbox({
    text = "Racial defensive cooldown",
    var = "priest_racial_cooldown", default = true,
    tooltip = "The level-20 class quest ability, whichever one your race has: "
        .. "Night Elf Elune's Grace, Human Feedback, Gnome Contingency Plan, "
        .. "Undead Dark Sacrifice."
        .. BR .. "WHAT WE ACTUALLY KNOW, and this is the honest limit: the "
        .. "client's own data types all four identically -- a self buff on a big "
        .. "cooldown -- and nothing in this repo measures what each one does. So "
        .. "they are spent the way a defensive cooldown is spent: once, when your "
        .. "health says the fight has gone wrong."
        .. BR .. "Dwarves get Chastise instead, which is below. TROLLS get "
        .. "Shadowguard, a self buff kept up out of combat, which is on the "
        .. "Buffs tab -- so all six races are accounted for.",
})
tabUtil:Slider({
    text = "Racial cooldown below health",
    var = "priest_racial_cooldown_hp", min = 5, max = 90, step = 5, default = 40,
    percentage = true,
    tooltip = "Higher than the Desperate Prayer number because these are shorter "
        .. "cooldowns than a ten-minute panic heal.",
})

tabUtil:Checkbox({
    text = "Chastise",
    var = "priest_chastise", default = false,
    tooltip = "DWARF ONLY, level 20. OFF BY DEFAULT, and the reason is the same "
        .. "one that keeps Shackle Undead out of this rotation: the client "
        .. "classes Chastise as an INCAPACITATE, and our own Shadow Word: Pain "
        .. "ticking will break it a second later."
        .. BR .. "So it is not crowd control here. It is a stun-shaped panic "
        .. "button that buys the single heal the branches above could not fit "
        .. "in, which is why it has a health gate and not an add count.",
})
tabUtil:Slider({
    text = "Chastise below health",
    var = "priest_chastise_hp", min = 5, max = 90, step = 5, default = 40,
    percentage = true,
    tooltip = "The health at which interrupting the mob for a moment is worth "
        .. "more than the damage the broken incapacitate gives up.",
})

tabUtil:Sep()
tabUtil:Text({ text = "Damage racials", header = true, size = 13 })

-- TWO CONTROLS, NOT ONE. These were a single "Racial offensive ability"
-- checkbox until 2026-09-27. They are different abilities on different races and
-- one of them can get you killed, so welding them together meant a Night Elf
-- could not keep the harmless half and a Troll could not drop the dangerous one.
tabUtil:Checkbox({
    text = "Hex of Weakness (Troll)",
    var = "priest_hex_of_weakness", default = true,
    tooltip = "TROLL, level 10. A debuff: applied once per mob and then left "
        .. "alone, so it costs one cheap cast per kill."
        .. BR .. "Sits ABOVE the mana floor, like Shadow Word: Pain, because it "
        .. "pays for itself over the fight and it blocks nothing.",
})
tabUtil:Checkbox({
    text = "Starshards (Night Elf)",
    var = "priest_starshards", default = false,
    tooltip = "NIGHT ELF, level 10. OFF BY DEFAULT, and this is the reason:"
        .. BR .. "YOU CANNOT HEAL WHILE IT CHANNELS. Starshards is a channel, "
        .. "and no spell in this rotation can be cast while you are channelling "
        .. "-- not the shield, not Renew, not Flash Heal, not Desperate Prayer. "
        .. "The cost is not standing still, it is several seconds of being unable "
        .. "to react at all. The warlock bundle ships Drain Soul off for the same "
        .. "mechanism."
        .. BR .. "When you do switch it on it is kept away from trouble: only "
        .. "above the nuke mana floor, and only while your health is ABOVE the "
        .. "Renew threshold on the Healing tab, so it can never start a channel "
        .. "at the moment the heal ladder needs a global. Health that cannot be "
        .. "read counts as trouble and it sits the turn out.",
})

return ui
