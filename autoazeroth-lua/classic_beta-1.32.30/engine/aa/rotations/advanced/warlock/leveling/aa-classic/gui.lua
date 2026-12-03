-- Warlock Levelling (Classic) -- gui.lua
-- LOADS SECOND, between spells.lua and actor.lua. The settings window.
--
-- Owner's ask: "toggles for all abilities, a two thumb slider threshold for
-- using [Life Tap] based on health %".
--
-- === EVERY VAR HERE IS READ BY actor.lua, AND VICE VERSA =================
--
-- Checked in both directions. A settings box wired to nothing is the defect the
-- Season 2 sweep kept turning up, and it is worse than a missing control: the
-- user moves it, nothing happens, and the rotation looks broken.
--
-- === WHY A TOGGLE IS NOT THE SAME AS :Known() ============================
--
-- Both gates stay. :Known() asks whether the SPELLBOOK has the spell, the toggle
-- asks whether the user WANTS it -- and they answer different questions at
-- different times. A spell this character has not learned yet is off because it
-- cannot be cast; one the user unticked is off because they said so. Collapsing
-- them would mean a branch silently waking up at level 12 that the user had
-- deliberately switched off.
--
-- === THE LIFE TAP CONTROL ================================================
--
-- Life Tap (1454) IS NOW KNOWN on this character -- measured live at level 11,
-- MARKER=WLUI55. The bundle's own comments still said "NOT PRESENT" because they
-- were written at level 8; the branch is live now, which is why it needs real
-- controls rather than the hardcoded 60/20 it shipped with.
--
-- The two-thumb control is a HEALTH BAND, and both ends do real work:
--   * the LOW thumb is the safety floor -- Life Tap costs health, and paying it
--     at 15% is how a levelling warlock kills itself to cast a Shadow Bolt;
--   * the HIGH thumb stops tapping at near-full health, where the health is
--     worth more banked than converted, and prevents a full-health top-up loop
--     out of combat.
-- Mana is the TRIGGER and is a separate single slider: the band says when it is
-- SAFE to tap, the trigger says when it is WORTH it. Both must hold.
local unlocker, AA, ns = ...

-- Same two-step lookup as spells.lua and actor.lua: a rotation is handed the
-- ENGINE table, so AA.Classic arrives via LN.Classic, with the host table as the
-- belt-and-braces path.
local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then return end

-- Guard the class the way the retail bundles do. A settings window for a
-- rotation that cannot run is noise in the panel.
local okClass, class = pcall(function()
    return C.player and C.player.class
end)
if okClass and type(class) == "string" and class ~= "WARLOCK" then return end

local ui, settings, cmd = AA.UI:New("Warlock Levelling (Classic)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd

-- === DAMAGE ==============================================================

local tabDmg = ui:Tab("Damage")

-- NO MASTER "Enable rotation" TOGGLE (owner, 2026-09-21: "we dont need a toggle
-- in damage for enable rotation... when we load it thats enabling it"). Loading
-- the rotation IS the enable, and a second switch that can silently contradict
-- it is a support call waiting to happen.

tabDmg:Text({ text = "Damage over time", header = true, size = 13 })

tabDmg:Checkbox({
    text = "Cast dots one at a time",
    var = "wlc_dot_serial", default = true,
    tooltip = "After a dot (or curse) goes out, wait for its cast and the global "
        .. "cooldown before the next spell. Without this the next dot was sent "
        .. "into the cooldown and the client refused it, so Corruption rarely "
        .. "landed behind Bane of Agony.",
})
tabDmg:Checkbox({
    text = "All dots before the wand / filler",
    var = "wlc_dots_first", default = true,
    tooltip = "Affliction order: the wand and the Shadow Bolt filler wait until "
        .. "every dot ticked above that is worth casting is on the target. Gives "
        .. "up after 5 seconds on one target, so a dot that cannot land never "
        .. "keeps the wand off. Not used by the Destruction priority style.",
})
tabDmg:Checkbox({
    text = "Immolate",
    var = "wlc_immolate", default = true,
    tooltip = "Leads the priority. Immolate carries direct damage on top of its "
        .. "dot, so it is never a dead cast even on something about to die.",
})
tabDmg:Checkbox({
    text = "Corruption",
    var = "wlc_corruption", default = true,
    tooltip = "A PURE dot -- all of its damage is over time, so it is the one "
        .. "gated on time-to-die below. On a dying mob its damage lands after "
        .. "the corpse does.",
})
tabDmg:Checkbox({
    text = "Bane of Agony",
    var = "wlc_bane_agony", default = true,
    tooltip = "This client's name for Curse of Agony (spell 980). A pure "
        .. "ramping dot and the strongest sustained damage available at this "
        .. "level, so it sits with Corruption and is gated on time-to-die.",
})
tabDmg:Checkbox({
    text = "Siphon Life (level 30)",
    var = "wlc_siphon_life", default = true,
    tooltip = "A third pure dot that HEALS you for what it ticks. The owner "
        .. "asked whether it exists on this build: it does, learned at level "
        .. "30 (18265, four ranks).\n\nUntil then it is simply not cast -- "
        .. "the spellbook gates it, not this box.\n\nIt sits with the other "
        .. "dots rather than with the survival branches because the healing "
        .. "arrives whether you need it or not. There is no threshold to hang "
        .. "it on, and only casting it while hurt would throw away the half of "
        .. "its value that is free.\n\nCOSTS A GLOBAL AND MANA on top of your "
        .. "other two dots, so on a mob that dies in three casts it is the one "
        .. "to untick.",
})

-- A DROPDOWN, NOT TWO CHECKBOXES. Only one curse fits on a target at a time,
-- so two toggles would let you tick both and then watch them overwrite each
-- other every refresh, burning a global each time, with nothing in the panel
-- hinting that the combination is meaningless.
tabDmg:Dropdown({
    text = "Curse",
    var = "wlc_curse", default = "auto",
    options = {
        { value = "auto",         label = "Auto - pick the best one" },
        { value = "none",         label = "None" },
        { value = "weakness",     label = "Curse of Weakness - less melee taken" },
        { value = "recklessness", label = "Curse of Recklessness - less armour" },
        { value = "tongues",      label = "Curse of Tongues - slower casts (level 26)" },
        { value = "elements",     label = "Curse of the Elements - NOT ON THIS BUILD" },
    },
    tooltip = "Only ONE curse can sit on a target, so this is a choice rather "
        .. "than a set of toggles.\n\nAUTO picks per fight:\n"
        .. "  a CASTER is hitting me -> TONGUES\n"
        .. "  melee is hitting me, no Voidwalker out -> WEAKNESS\n"
        .. "  in a group against casters -> TONGUES\n"
        .. "  solo -> nothing, because Bane of Agony already holds the slot\n"
        .. "  target dying too fast to be worth a global -> nothing\n\n"
        .. "TONGUES adds 60% to the target's cast time and is worth a global "
        .. "only against something that casts, so AUTO asks whether the mob has "
        .. "a MANA BAR before choosing it. That is a proxy -- a mana bar is not "
        .. "proof of casting -- but it is the only signal readable for an "
        .. "arbitrary mob before it has started a cast.\n\n"
        .. "CURSE OF THE ELEMENTS CANNOT BE CAST ON THIS BUILD, and the label "
        .. "says so rather than leaving you to wonder. The spell exists (id "
        .. "440892, five ranks in the client's own data) but its NAME is missing "
        .. "from the generated class table every spell here resolves through, so "
        .. "it has no id to cast and never fires. Fixing that is a data "
        .. "regeneration, not a setting. The option stays because the rotation "
        .. "starts using it the day the data carries it -- and AUTO uses Tongues "
        .. "in the group case meanwhile, so nothing is left doing nothing.\n\n"
        .. "WHY SOLO PREFERS THE DOT, which is the counter-intuitive part: "
        .. "Elements adds a PERCENTAGE to shadow and fire damage taken, while "
        .. "Bane of Agony adds a FLAT amount. One levelling warlock does not "
        .. "put out enough damage for ten percent of it to beat a couple of "
        .. "hundred points of dot -- Elements only wins once several casters "
        .. "are multiplying it, which is why party size is what switches it.\n\n"
        .. "RECKLESSNESS is never auto-selected: it RAISES the target's melee "
        .. "damage, and its real draw -- mobs stop fleeing -- is a preference "
        .. "rather than a damage decision. Choose it here if you want it.",
})

-- === THE DESTRUCTION THREE, ADDED 2026-09-26 ON OWNER REQUEST ===========
--
-- Owner: "i want to use shadowburn, searing pain, rain of fire". All three
-- were already in the spellbook, confirmed by enumerating it. Each gets real
-- controls rather than being switched on silently, because each has a cost
-- that a player may reasonably not want to pay.

tabDmg:Checkbox({
    text = "Shadowburn (finisher, level 20)",
    var = "wlc_shadowburn", default = true,
    tooltip = "LEVEL 24, even though it is a talent you can put a point in "
        .. "earlier. AA.ClassSpells.WARLOCK -- generated from this build's own "
        .. "DB2 -- lists the chain as 18867@24 / 18868@32 / 18869@40 / 18870@48 "
        .. "/ 18871@56, and the resolver filters on level before it asks the "
        .. "spellbook, so below 24 NOTHING resolves and this box does nothing at "
        .. "all. It is stated here because it ships ticked: every other "
        .. "level-gated box in this panel names its level, and this one used to "
        .. "be the exception.\n\n"
        .. "Instant, and it COSTS A SOUL SHARD -- which is why it is a "
        .. "finisher here and not a filler. A levelling warlock earns one "
        .. "shard per Drain Soul on a killing blow and spends them on "
        .. "Healthstones and summons, so treating an instant nuke as filler "
        .. "empties the bag in a dozen pulls.\n\n"
        .. "Spent only to take a kill that is already close: it ends the fight "
        .. "a global early and, more usefully while levelling, catches a "
        .. "runner before it pulls its friends.",
})

tabDmg:Slider({
    text = "Shadowburn below this target health",
    var = "wlc_shadowburn_hp", min = 5, max = 50, step = 5, default = 20,
    percentage = true,
    tooltip = "Target health percent. Above this it is not a finisher, it is "
        .. "an expensive Shadow Bolt.",
})

tabDmg:Slider({
    text = "...but always keep this many shards",
    var = "wlc_shadowburn_keep", min = 0, max = 5, step = 1, default = 1,
    tooltip = "Shadowburn will not spend below this. Keeps a shard back for a "
        .. "Healthstone or a summon.\n\nIf the bags cannot be read at "
        .. "all, Shadowburn holds off entirely -- not knowing how many are "
        .. "left is a reason not to burn one.",
})

-- === WHY THIS SHIPS OFF FROM 2026-09-29 ==============================
--
-- Owner, watching it live: "lock seems to spam a lot of searing pain rather
-- than shadow bolt though?" -- and it did. This branch sits ABOVE the filler
-- and its only brake is the tank-aware gate below, which by design does
-- nothing unless a Voidwalker is out. The shipped pet is the Imp, so
-- safeToThreat was always true and Searing Pain took every global.
--
-- THE GUIDE DOES NOT ASK FOR THAT. The level-20 Destruction guide names the
-- early damage sources as "Shadow Bolt, Immolate, Corruption, your demon, and
-- your wand" -- Searing Pain is not among them. Where it does appear it is
-- "a faster direct damage OPTION", with a warning attached: "Searing Pain
-- generates significant threat, however, and this build does not have the
-- threat reduction from Suppression".
--
-- So Shadow Bolt is the filler and this is the option, which is the opposite
-- of how it shipped. It stays one tick away for anyone who wants the shorter
-- cast -- solo, threat costs little -- but it is no longer the default answer
-- to every global.
--
-- NOT DELETED, and not demoted below Shadow Bolt either: below the filler it
-- could never fire at all, which would make the toggle a lie. Off is honest;
-- on means "use it as the filler", which is exactly what it does.
tabDmg:Checkbox({
    text = "Searing Pain (as the main filler)",
    var = "wlc_searing_pain", default = false,
    tooltip = "OFF by default. Ticking this makes Searing Pain your filler "
        .. "INSTEAD of Shadow Bolt, not alongside it -- it sits above Shadow "
        .. "Bolt in the priority.\n\nThe level-20 Destruction guide "
        .. "treats Shadow Bolt as the core and Searing Pain as a faster "
        .. "option, so this ships off. Turn it on if you want the shorter "
        .. "cast and can afford the threat.\n\nIn classic it carries "
        .. "roughly DOUBLE the threat per point of damage that Shadow Bolt "
        .. "does. It is also not helped by the Bane talent -- that shortens "
        .. "Shadow Bolt and Immolate only -- so its edge is the shorter base "
        .. "cast, not talents.",
})

tabDmg:Checkbox({
    text = "...but not while the Voidwalker tanks",
    var = "wlc_searing_tank_aware", default = true,
    tooltip = "ON by default. Leaning on Searing Pain with a Voidwalker out "
        .. "pulls the mob off the pet and onto you, which is the opposite of "
        .. "what the pet is for. With an Imp, a Succubus or no pet you are "
        .. "taking the hits anyway, so it fires freely.\n\nUntick to use "
        .. "it regardless of what is tanking.",
})

tabDmg:Checkbox({
    text = "Rain of Fire (packs)",
    var = "wlc_rain_of_fire", default = false,
    tooltip = "OFF by default. It is a CHANNEL and it is expensive, so it "
        .. "costs mana AND standing still while everything in the pack hits "
        .. "you. A levelling warlock with a Voidwalker usually wants the pack "
        .. "held and killed one at a time, and a mistimed channel pulls the "
        .. "lot onto you.\n\nWorth it when you genuinely want area damage.",
})

tabDmg:Slider({
    text = "Rain of Fire needs this many enemies",
    var = "wlc_rof_count", min = 2, max = 8, step = 1, default = 3,
    tooltip = "Two mobs is not a pack. The count can only ever UNDER-count: "
        .. "an enemy whose distance will not read is not counted, because "
        .. "inventing one triggers area damage that hits nothing.",
})

tabDmg:Slider({
    text = "...within this range",
    var = "wlc_rof_range", min = 5, max = 20, step = 1, default = 10,
    percentage = false, valueType = "y",
    tooltip = "Yards around you that the enemy count is taken over.",
})

tabDmg:Slider({
    text = "...and this much mana",
    var = "wlc_rof_mana", min = 0, max = 100, step = 5, default = 40,
    percentage = true,
    tooltip = "Rain of Fire is expensive. Below this the channel is not worth "
        .. "the mana it would leave you without.",
})

tabDmg:Checkbox({
    text = "Conflagrate (level 25 here, not 40)",
    var = "wlc_conflagrate", default = false,
    tooltip = "Instant fire damage that CONSUMES your Immolate.\n\nWoW Forever "
        .. "moved it fifteen levels down: the class table lists it at 25, with "
        .. "retail's rank 1 sitting third in the chain at 40. So it is a "
        .. "levelling ability here rather than an endgame one.\n\nOFF by "
        .. "default because eating your own dot is a real cost: fired on a fresh "
        .. "Immolate it throws away a 2 second cast. The slider below is what "
        .. "makes it pay -- it only fires once Immolate is nearly finished, when "
        .. "the remaining dot is worth less than the instant hit.",
})
tabDmg:Slider({
    text = "...only with this long left on Immolate",
    var = "wlc_conflag_left", min = 1, max = 12, step = 1, default = 4,
    percentage = false, valueType = "s",
    tooltip = "Seconds. Conflagrate waits until Immolate has this long or less "
        .. "to run, so what it consumes is the tail of the dot rather than the "
        .. "whole thing.\n\nIF THE DURATION CANNOT BE READ it does not fire at "
        .. "all. Spending a cooldown to eat a dot you cannot see the end of is "
        .. "the same gamble as spending it on a fresh one, and unreadable "
        .. "durations are common enough on this client that guessing would mean "
        .. "Conflagrate on cooldown -- exactly what this slider prevents.",
})

tabDmg:Checkbox({
    text = "Curse runners with Recklessness",
    var = "wlc_curse_runners", default = false,
    tooltip = "OFF by default, and only ever used while the PET is holding "
        .. "the target -- which is the whole point of it.\n\n"
        .. "Humanoids and beasts flee at low health and pull their friends; "
        .. "undead, elementals and demons do not. Recklessness stops the "
        .. "fleeing, and its downside -- the target hits HARDER -- lands on "
        .. "whoever is tanking. With the pet holding it, that is a trade you "
        .. "may want; with you holding it, it is not, so it is never offered "
        .. "then.\n\nRead from the target creature type, not guessed.",
})

-- === THE SPEC'S SHAPE, AS A CHOICE ===================================
--
-- This bundle was written against the level-20 AFFLICTION guide and its order
-- follows it: three pure dots, then Immolate, then the filler. The level-20
-- DESTRUCTION guide asks for the opposite -- "hard-casting direct damage rather
-- than waiting on DoTs... Shadow Bolt and Immolate before finishing with
-- Shadowburn" -- and notes that Corruption still has a CAST TIME here, so
-- "applying it to every enemy is not always worth the time or Mana".
--
-- Both are correct for their own spec. Affliction reproduces the previous
-- behaviour exactly.
tabDmg:Dropdown({
    text = "Priority style",
    var = "wlc_priority", default = "affliction",
    options = {
        { value = "destruction", label = "Destruction - hard casts first" },
        { value = "affliction",  label = "Affliction - dots first" },
    },
    tooltip = "DESTRUCTION opens with Immolate and then hard casts, keeping "
        .. "Corruption and Bane of Agony for the ticks where nothing better is "
        .. "available.\n\nAFFLICTION applies every dot first (Bane of Agony, "
        .. "Corruption, Immolate) and is the default.",
})

tabDmg:Slider({
    text = "Minimum time-to-die for a pure dot",
    var = "wlc_dot_ttd", min = 0, max = 15, step = 1, default = 6,
    tooltip = "Corruption and Curse of Weakness are skipped on a target not "
        .. "expected to live this long. An UNREADABLE time-to-die counts as "
        .. "long enough, so an unknown never silently disables your dots.",
})

tabDmg:Slider({
    text = "Do not hard cast below this time-to-die (seconds)",
    var = "wlc_nuke_ttd", min = 0, max = 10, step = 1, default = 2,
    tooltip = "A hard cast into a mob that dies mid-cast is mana spent for "
        .. "nothing. Below this the WAND finishes it instead -- free damage "
        .. "while your mana refills.\n\nShorter than the dot "
        .. "threshold above on purpose: a dot needs time to tick out, a hard "
        .. "cast only needs to land.\n\nSet it to 0 to always hard "
        .. "cast. An UNREADABLE time-to-die always casts, so a failed read "
        .. "never stalls the rotation.",
})
tabDmg:Slider({
    text = "Re-apply a dot with this long left",
    var = "wlc_dot_refresh", min = 0, max = 5, step = 0.5, default = 1.5,
    percentage = false, valueType = "s",
    tooltip = "Pandemic-style refresh window, in seconds, so a dot never "
        .. "actually falls off. Durations come from AA.CombatAuras, which learns "
        .. "them from the combat log -- direct aura reads are refused in combat "
        .. "on this client.",
})
tabDmg:Slider({
    text = "Multi-dot: keep dots on this many mobs",
    var = "wlc_multidot_count", min = 1, max = 6, step = 1, default = 1,
    tooltip = "Counts your current target as one, so 1 is off. Above 1, once "
        .. "your target's dots are up the rotation spreads Bane of Agony, "
        .. "Corruption and Siphon Life (whichever are ticked above) to the other "
        .. "mobs ALREADY FIGHTING YOU -- it never dots a mob that is not in the "
        .. "fight, so it cannot pull. Your target stays selected.\n\nNeeds "
        .. "enemy nameplates on (they are how other mobs are seen). Respects the "
        .. "time-to-die setting above.",
})
tabDmg:Checkbox({
    text = "Multi-dot: include Immolate",
    var = "wlc_multidot_immolate", default = false,
    tooltip = "Also spread Immolate to the extra mobs. Off by default: it is a "
        .. "2 second cast with a large up-front hit, so it costs time and pulls "
        .. "threat off your pet.",
})

tabDmg:Sep()
tabDmg:Text({ text = "Cooldowns", header = true, size = 13 })

tabDmg:Checkbox({
    text = "Eureka!",
    var = "wlc_eureka", default = true,
    tooltip = "Your next three damage abilities cost 50% less mana. 120 second "
        .. "cooldown, instant cast.\n\nUsed on cooldown, and placed ABOVE the "
        .. "dots in the priority so the discount actually lands on Immolate, "
        .. "Corruption and Shadow Bolt rather than on nothing.\n\nThis is a "
        .. "WoW Forever spell with no retail equivalent (id 1259821 for "
        .. "warlocks -- every class has its own).",
})

tabDmg:Sep()
tabDmg:Text({ text = "Filler", header = true, size = 13 })

tabDmg:Checkbox({
    text = "Shadow Bolt",
    var = "wlc_shadowbolt", default = true,
    tooltip = "The main filler. Gated on the mana floor below so it cannot "
        .. "bottom the bar out and leave the rotation standing still.",
})
tabDmg:Slider({
    text = "Shadow Bolt mana floor",
    var = "wlc_mana_floor", min = 0, max = 100, step = 5, default = 25,
    percentage = true,
    tooltip = "Below this much mana the rotation stops casting Shadow Bolt and "
        .. "falls through to the wand while it regenerates.",
})
tabDmg:Checkbox({
    text = "Incinerate while Immolate is up (level 40)",
    var = "wlc_incinerate", default = true,
    tooltip = "THE SAME SLOT AS SHADOW BOLT, not an extra cast: Incinerate "
        .. "replaces it while Immolate is on the target, which this rotation "
        .. "already guarantees because Immolate leads the dot block.\n\n"
        .. "Learned at 40, so nothing happens before then.\n\nIf Immolate is "
        .. "genuinely absent it falls back to Shadow Bolt. If the dot cannot be "
        .. "READ, Incinerate is still used -- without the dot it simply loses "
        .. "its bonus damage, and the game does not stop the cast.\n\n"
        .. "INDEPENDENT OF THE SHADOW BOLT BOX. It used to sit inside it, so "
        .. "unticking Shadow Bolt silenced Incinerate too and left you with no "
        .. "nuke at all. Both boxes now stand on their own; what they still share "
        .. "is the mana floor and the wand-first switch, which skips the mana "
        .. "filler entirely.",
})

tabDmg:Checkbox({
    text = "Wand instead of Shadow Bolt",
    var = "wlc_wand_first", default = true,
    tooltip = "THE LEVEL-20 GUIDE'S OWN FILLER. It says the wand now scales "
        .. "with Spell Power and 'has almost as much, if not more, DPS than "
        .. "Shadow Bolt, and it's also mana-free', and its rotation list ends "
        .. "in Wand with no Shadow Bolt in it at all: dot the target up, then "
        .. "wand, and keep the bar for the next pull.\n\nWith this ON the mana "
        .. "filler is skipped ENTIRELY rather than mana-gated -- that is what "
        .. "'dot up then wand' means, and it leaves the whole bar for dots.\n\n"
        .. "ON by default since a tester asked for exactly this order (Bane of "
        .. "Agony, Corruption, Immolate, then the wand). Untick it to keep Shadow "
        .. "Bolt as the filler: this bundle levels to 60 and Shadow Bolt is the "
        .. "half that keeps scaling with talents and Spell Power while the wand "
        .. "flattens out.\n\nSearing Pain keeps its own box: untick that "
        .. "too if you want no mana fillers at all.",
})

tabDmg:Slider({
    text = "Curse of Weakness mana floor",
    var = "wlc_curse_mana_floor", min = 0, max = 100, step = 5, default = 60,
    percentage = true,
    tooltip = "Curse of Weakness is only cast above this much mana. Reducing "
        .. "incoming melee is worth less than having the mana to keep casting.",
})

tabDmg:Checkbox({
    text = "Shoot (wand)",
    var = "wlc_wand", default = true,
    tooltip = "Costs NO mana, and on a character with no Life Tap it is the "
        .. "only way to keep doing damage while mana refills. Auto-repeat: the "
        .. "rotation starts it once rather than re-issuing it every tick, which "
        .. "would cancel and restart it so it never landed a shot.",
})

-- === UTILITY AND PET =====================================================

local tabUtil = ui:Tab("Utility")

tabUtil:Text({ text = "Out of combat", header = true, size = 14 })

tabUtil:Checkbox({
    text = "Summon a pet",
    var = "wlc_summon_pet", default = true,
    tooltip = "Summons the chosen demon when there is no live pet. Note the "
        .. "rotation does not command the pet beyond summoning it -- it is "
        .. "assumed to be on Defensive and to engage by itself.",
})

-- BOTH DEMONS ARE KNOWN at level 11 (Summon Imp 688, Summon Voidwalker 697 --
-- measured live, MARKER=WLBOOK89), so which one to bring is a real choice and
-- not something this file can decide. Each option is still gated on :Known(),
-- so picking one the character has not learned simply summons nothing rather
-- than erroring.
tabUtil:Dropdown({
    text = "Pet to summon",
    var = "wlc_pet", default = "imp",
    options = {
        { value = "auto", label = "Auto - best one you have trained" },
        { value = "imp",  label = "Imp - ranged damage, weakest here" },
        { value = "void", label = "Voidwalker - tanks for you" },
        { value = "succ", label = "Succubus / Incubus - most damage (20)" },
        { value = "fel",  label = "Felhunter - interrupts casters (30)" },
    },
    tooltip = "Voidwalker holds threat and lets you pull harder; Succubus is "
        .. "the biggest damage of the three and holds her own threat with it; "
        .. "Felhunter interrupts casters for free on autocast from 30.\n\n"
        .. "THE IMP IS THE WEAKEST OF THEM ON THIS BUILD, which is not true on "
        .. "retail's timeline. The level-20 guide: 'the Imp has moved back a "
        .. "bit... it now seems to do less damage and goes OOM quickly'. It is "
        .. "still the default here because a stored default that moves under an "
        .. "existing user is worse than one they disagree with -- but AUTO is "
        .. "the setting that encodes the guide.\n\nAUTO takes the best damage "
        .. "pet you have actually trained and walks DOWN the list as levels "
        .. "allow, so it summons something at every level rather than nothing.\n\n"
        .. "SUCCUBUS AND INCUBUS ARE ONE CHOICE. This build ships both at level "
        .. "20 and a character gets one of the pair from the quest, so the "
        .. "option summons whichever you actually know. Without that, half of "
        .. "all characters would pick Succubus and summon nothing for ever.\n\n"
        .. "An explicit pick you have not trained summons NOTHING rather than "
        .. "quietly substituting a different demon. Changing this does not "
        .. "dismiss a pet you already have out -- it applies next time there is "
        .. "no live pet.",
})

-- VOIDWALKER ONLY. The Imp carries Firebolt in the same slot, so this matches
-- on the ability NAME rather than the slot number -- otherwise switching pets
-- would silently toggle the wrong thing.
tabUtil:Checkbox({
    text = "Voidwalker: Torment",
    var = "wlc_torment", default = true,
    tooltip = "Keeps Torment on autocast while a Voidwalker is out. Torment is "
        .. "the Voidwalker's threat ability -- it is how the pet holds anything "
        .. "off you.\n\nThis does NOT cast it per tick; the pet does that "
        .. "itself. All this does is make the autocast setting match this box, "
        .. "including after a re-summon, which resets it.\n\nIgnored entirely "
        .. "while you have an Imp out.",
})

-- === THE REST OF THE PET BAR ============================================
--
-- Same mechanism as Torment above, generalised 2026-09-27: find the ability by
-- NAME on the pet action bar and make its autocast match the box. None of these
-- resolve as spells at all (Torment, Firebolt, Suffering and the rest answer
-- chain=nil through the class table), so the BAR is the only authority -- and it
-- always carries whichever rank the pet currently has, so nothing here goes
-- stale as you level.
--
-- EACH ONE IS IGNORED UNLESS THAT DEMON IS OUT. A box for an ability the pet
-- does not have costs nothing and does nothing.
tabUtil:Checkbox({
    text = "Pet damage ability on autocast",
    var = "wlc_pet_autocast_damage", default = true,
    tooltip = "Firebolt for the Imp, Lash of Pain for the Succubus or Incubus. "
        .. "This is most of what those two pets contribute, and a fresh summon "
        .. "does not always come back with it enabled.\n\nThe rotation does not "
        .. "cast these per tick -- the pet does that itself. All this does is "
        .. "keep the autocast setting matching this box, including after a "
        .. "re-summon, which resets it.",
})
tabUtil:Checkbox({
    text = "Imp: Blood Pact",
    var = "wlc_pet_blood_pact", default = true,
    tooltip = "The Imp's party-wide Stamina buff. Free and permanent, and the "
        .. "one thing the Imp still does better than the other demons on this "
        .. "build.\n\nIgnored unless an Imp is out.",
})
tabUtil:Checkbox({
    text = "Felhunter: Spell Lock",
    var = "wlc_pet_spell_lock", default = true,
    tooltip = "A free interrupt on a 24 second cooldown, cast by the pet's own "
        .. "AI at whatever it is fighting. It is the single best reason to bring "
        .. "a Felhunter at 30, and it costs you no global and no mana.\n\n"
        .. "Ignored unless a Felhunter is out.",
})
tabUtil:Checkbox({
    text = "Voidwalker: Suffering (AoE taunt)",
    var = "wlc_pet_suffering", default = false,
    tooltip = "OFF by default, and not because it is weak. Suffering taunts "
        .. "EVERYTHING nearby, which is the right call in a dungeon pull and the "
        .. "wrong one while levelling past a camp -- it can hand your Voidwalker "
        .. "three mobs it cannot hold and pull the rest onto you.\n\nTurn it on "
        .. "when you are deliberately tanking packs with the pet.",
})

tabUtil:Checkbox({
    text = "Demon Skin / Demon Armor",
    var = "wlc_demon_skin", default = true,
    tooltip = "Self armour buff, kept up out of combat.\n\nONE BOX FOR BOTH "
        .. "SPELLS, because they are one buff slot: Demon Armor (level 20) is a "
        .. "strict upgrade to Demon Skin and replaces it. The rotation casts "
        .. "whichever you have trained and counts EITHER as satisfying the "
        .. "slot.\n\nThat pairing is a fix, not a nicety. Demon Armor was not "
        .. "bound at all until 2026-09-27, so a warlock wearing it read as "
        .. "having no Demon Skin and got Demon Skin cast straight over the "
        .. "better buff.\n\nAn UNREADABLE buff counts as 'cannot tell' and is "
        .. "left alone -- treating unknown as missing would re-cast every tick.",
})
tabUtil:Sep()
tabUtil:Text({ text = "Targeting and facing", header = true, size = 14 })

-- BOTH OF THESE READ THE SAME ANSWER -- which hostile is currently targeting me
-- or one of my party -- from the nameplates, because nameplates are the only
-- thing on this client that hands out a unit TOKEN for an arbitrary nearby mob.
-- Object-manager entries have no token and no target field, and ObjectTarget
-- does not exist here (both measured live).
tabUtil:Checkbox({
    text = "Engage what attacks me or my party",
    var = "wlc_auto_engage", default = true,
    tooltip = "Targets whatever is attacking you, then runs the normal "
        .. "priority on it.\n\nChecked BEFORE the combat gate on purpose: when "
        .. "a party member pulls you are not in combat yet, and that is exactly "
        .. "when you should be picking a target rather than standing there "
        .. "buffing.\n\nSomething on YOU always outranks something on a party "
        .. "member. It will not re-issue a target you already have, so it does "
        .. "not fight you for control.",
})
tabUtil:Checkbox({
    text = "Defend party members too",
    var = "wlc_engage_party", default = true,
    tooltip = "Include party1-4 when looking for something to engage. Untick to "
        .. "only ever respond to things attacking you personally.",
})
tabUtil:Slider({
    text = "Respect my target clear for",
    var = "wlc_engage_respect_clear", min = 0, max = 20, step = 1, default = 5,
    percentage = false, valueType = "s",
    tooltip = "When YOU clear your target, the rotation stops re-acquiring for "
        .. "this long so you can run away.\n\nWithout it, engaging put the "
        .. "target straight back about a tenth of a second after you pressed "
        .. "Escape, and fleeing was impossible.\n\nA target that vanishes "
        .. "because the mob DIED does not count -- a corpse stays selected, so "
        .. "the rotation can tell the difference and carries on normally.\n\n"
        .. "Set to 0 to always re-acquire immediately.",
})
tabUtil:Checkbox({
    text = "Only turn me to face when I am attacked",
    var = "wlc_face_when_attacked", default = true,
    tooltip = "The rotation normally turns your character to face a target "
        .. "before casting, because a cast at something behind you fails. With "
        .. "this on it will only do that while something is actually attacking "
        .. "you -- the rest of the time you keep control and the cast is simply "
        .. "skipped until you face the target yourself.\n\nIF IT CANNOT TELL "
        .. "-- nameplates switched off, for instance -- it turns you anyway. "
        .. "Refusing on 'cannot tell' would stall the rotation with nothing on "
        .. "screen to explain why.",
})

tabUtil:Sep()
tabUtil:Text({ text = "Healthstone", header = true, size = 14 })

-- THE STONE COSTS A SOUL SHARD, measured rather than assumed: with zero shards
-- in the bags IsSpellUsable(6201) reads false while the Shadow Bolt control
-- reads true. That is why the create branch is shard-gated and why the shard
-- section further down exists at all -- the two settings are one feature.
tabUtil:Checkbox({
    text = "Create Healthstone",
    var = "wlc_healthstone", default = true,
    tooltip = "Makes a Healthstone out of combat when you do not already hold "
        .. "one. Spell 6201, confirmed known on this character.\n\n"
        .. "It SPENDS A SOUL SHARD -- measured on this build, not assumed: with "
        .. "no shards Create Healthstone reports unusable while Shadow Bolt "
        .. "reports usable. So it is skipped at zero shards rather than throwing "
        .. "a red 'you require Soul Shard' every tick, and the Drain Soul "
        .. "setting below is what keeps you supplied.",
})
tabUtil:Checkbox({
    text = "Use Healthstone",
    var = "wlc_use_healthstone", default = true,
    tooltip = "Swallows the stone IN COMBAT when your health drops below the "
        .. "slider below.\n\nAny rank is found by name, so it keeps working "
        .. "when you upgrade from Minor. It is off the global cooldown, so "
        .. "using it costs the rotation no casting time -- and it is checked "
        .. "before the target guard, so it still fires when you are being beaten "
        .. "on with nothing selected.",
})
-- A HEALTH BAND, the same widget as the Life Tap one below.
tabUtil:DoubleSlider({
    text = "Use Healthstone inside this health band",
    varMin = "wlc_healthstone_hp_min", varMax = "wlc_healthstone_hp_max",
    min = 0, max = 100, step = 5,
    defaultMin = 15, defaultMax = 40,
    percentage = true,
    tooltip = "The stone is used only while your health is INSIDE this band.\n\n"
        .. "The HIGH thumb is the trigger -- do not spend the stone at 70% when "
        .. "you were never in danger.\n\nThe LOW thumb is a floor: below it you "
        .. "are taking more damage than the stone heals and it is not going to "
        .. "save you.\n\nMIND THE FLOOR. One big hit can take you from above "
        .. "the high thumb to below the low one in a single tick, and the stone "
        .. "is then skipped entirely. Set the low thumb to 0 if you would rather "
        .. "it always fire below the trigger.\n\nThe real item cooldown is "
        .. "checked too, so the rotation will not sit there re-issuing a use "
        .. "that cannot fire.",
})

tabUtil:Sep()
tabUtil:Text({ text = "Soulstone", header = true, size = 14 })

-- A SECOND SHARD SINK, and the reason the two stones have separate settings:
-- creating one costs a shard, using one costs a shard plus the chance it was
-- already up. They are not the same decision.
tabUtil:Checkbox({
    text = "Create Soulstone",
    var = "wlc_soulstone", default = true,
    tooltip = "Learned at level 18 and it COSTS A SOUL SHARD. Made out of "
        .. "combat when you do not already hold one.\n\nWhat it buys is a "
        .. "corpse run: with a Soulstone used on yourself, dying costs you a "
        .. "resurrection instead of a run back from the graveyard. That is worth "
        .. "a shard while levelling, and the level-20 guide agrees -- its advice "
        .. "is to have one up before a pull.\n\nSITS BELOW THE HEALTHSTONE. With "
        .. "exactly one shard in the bag, the stone that heals you mid-fight is "
        .. "worth more than the one that saves you a walk, so the healthstone "
        .. "gets first claim on it.",
})
tabUtil:Slider({
    text = "...but always keep this many shards",
    var = "wlc_soulstone_keep", min = 0, max = 5, step = 1, default = 0,
    percentage = false,
    tooltip = "Create Soulstone will not spend below this. At 0 it will use "
        .. "your last shard; raise it if you would rather keep shards for "
        .. "summons or Shadowburn.\n\nAn UNREADABLE bag counts as 'cannot tell' "
        .. "and nothing is cast -- a failed read must not spend a shard.",
})
tabUtil:Checkbox({
    text = "...and use it on myself",
    var = "wlc_soulstone_use", default = false,
    tooltip = "OFF by default, because a stone in the bag is doing nothing "
        .. "until somebody clicks it and this is the click.\n\nWhy it is not on: "
        .. "the rotation cannot always SEE whether the buff is already on you. "
        .. "Buffs read fine out of combat, which is the only time this runs, but "
        .. "when that read falls back to the combat-log tracker it can come back "
        .. "without names -- so the timer below is the backstop, and the worst "
        .. "case is one wasted stone per interval rather than one per tick.\n\n"
        .. "It does NOT put a stone on a party healer. That needs a target you "
        .. "chose, and guessing which party member is the healer is not a "
        .. "decision a rotation should make for you.",
})
tabUtil:Slider({
    text = "Re-apply my Soulstone every",
    var = "wlc_soulstone_minutes", min = 0, max = 60, step = 5, default = 25,
    percentage = false, valueType = " min",
    tooltip = "Minutes. The buff lasts 30, so 25 re-applies a little early "
        .. "rather than leaving a gap.\n\nEVERY RE-APPLICATION COSTS A SHARD, "
        .. "because using the stone consumes it and a new one has to be made. "
        .. "Set this to 0 to stop re-applying entirely and only ever use the "
        .. "first stone of a session.",
})

tabUtil:Sep()
tabUtil:Text({ text = "Survival", header = true, size = 14 })

tabUtil:Checkbox({
    text = "Drain Life",
    var = "wlc_drain_life", default = true,
    tooltip = "A channel that heals you for the damage it deals. The only "
        .. "self-heal you have that costs no soul shard.\n\nSits BELOW the "
        .. "healthstone on purpose: if you are low enough to want the stone, "
        .. "you are too low to stand still channelling for it.",
})
tabUtil:Slider({
    text = "Drain Life below health",
    var = "wlc_drain_life_hp", min = 5, max = 90, step = 5, default = 40,
    percentage = true,
    tooltip = "Health percentage at or below which Drain Life is used.",
})

-- === THE TWO GET-OFF-ME COOLDOWNS, BOTH LEVEL 40-PLUS ===================
--
-- Neither exists at the level the guide covers, and both are gated by the
-- spellbook, so they are inert until you train them. They are here because this
-- bundle levels to 60 and because at 40 they are the first real answers a
-- warlock has to "something is in melee and I am losing".
tabUtil:Checkbox({
    text = "Death Coil (level 42)",
    var = "wlc_death_coil", default = true,
    tooltip = "Instant. Fears the target for three seconds AND heals you for "
        .. "the damage it deals, on a two minute cooldown. The closest thing a "
        .. "warlock has to a panic button that also puts health back.\n\n"
        .. "SITS BELOW THE HEALTHSTONE, which is instant, free and repeatable. "
        .. "This is what you spend once the cheap answer has been spent.",
})
tabUtil:Slider({
    text = "Death Coil below health",
    var = "wlc_death_coil_hp", min = 5, max = 90, step = 5, default = 35,
    percentage = true,
    tooltip = "Your health percentage at or below which it fires. An "
        .. "UNREADABLE health value does not count as low -- it reads as 0 "
        .. "through the framework, and firing a two minute cooldown on a bad "
        .. "read is worse than missing one window.",
})

tabUtil:Checkbox({
    text = "Howl of Terror (level 40)",
    var = "wlc_howl_terror", default = false,
    tooltip = "Instant AoE fear, everything within ten yards, 40 second "
        .. "cooldown. It answers the case Fear cannot: three mobs in melee and "
        .. "no time for a cast.\n\nOFF by default for the same reason Fear is -- "
        .. "feared mobs run through the zone and pull what they touch, and doing "
        .. "that to a whole pack at once is the biggest version of that "
        .. "gamble.\n\nThe enemy count can only ever UNDER-count, so this can "
        .. "fail to fire but will not fire at nothing.",
})
tabUtil:Slider({
    text = "Howl below health",
    var = "wlc_howl_hp", min = 5, max = 90, step = 5, default = 40,
    percentage = true,
    tooltip = "Health at or below which Howl of Terror is worth scattering the "
        .. "pack. Above this you are winning and the fear only spreads the "
        .. "fight out.",
})
tabUtil:Slider({
    text = "...with at least this many enemies close",
    var = "wlc_howl_count", min = 1, max = 8, step = 1, default = 2,
    percentage = false,
    tooltip = "Enemies within ten yards -- the spell's own radius, not a "
        .. "preference. At 1 this becomes a single-target fear on a 40 second "
        .. "cooldown, which is usually Fear's job instead.",
})

tabUtil:Checkbox({
    text = "Drain Mana (level 24)",
    var = "wlc_drain_mana", default = false,
    tooltip = "The one mana source that is NOT paid for in health, which is "
        .. "exactly the case Life Tap cannot cover: empty bar and too hurt to "
        .. "trade. The guide is blunt about why that comes up on this build -- "
        .. "Life Tap 'uses a lot of health right now, which makes it riskier to "
        .. "use when you're leveling'.\n\nOFF by default because it is a CHANNEL "
        .. "and most mobs have no mana to take. It only fires when the target "
        .. "actually has a mana bar and is NOT hitting you -- standing still "
        .. "draining while being chewed on is how a warlock dies at full mana.",
})
tabUtil:Slider({
    text = "Drain Mana when my mana below",
    var = "wlc_drain_mana_mana", min = 0, max = 100, step = 5, default = 20,
    percentage = true,
    tooltip = "Your mana percentage at or below which the channel is worth the "
        .. "time. Set it low: every second spent draining is a second not "
        .. "spent killing.",
})

-- DEFAULTS OFF. This is the only branch in the file that destroys one of your
-- own resources to fire, so it cannot be something the bot decides for you.
tabUtil:Checkbox({
    text = "Sacrifice the Voidwalker (emergency shield)",
    var = "wlc_sacrifice", default = false,
    tooltip = "Kills your Voidwalker to shield you.\n\nIT COSTS MORE THAN THE "
        .. "PET. Summon Voidwalker spends a SOUL SHARD on this build -- measured: "
        .. "with zero shards it reports unusable while Summon Imp, which is free, "
        .. "reports usable. So sacrificing costs the pet AND a shard to undo, and "
        .. "with an empty pouch you stay petless until Drain Soul earns one "
        .. "back.\n\nWorth it when the alternative is dying, which is why it "
        .. "sits BELOW the healthstone and on its own lower threshold. Off by "
        .. "default because it is the only thing here that destroys one of your "
        .. "own resources.\n\nIgnored entirely with an Imp out.",
})
tabUtil:Slider({
    text = "Sacrifice below health",
    var = "wlc_sacrifice_hp", min = 5, max = 60, step = 5, default = 20,
    percentage = true,
    tooltip = "Health percentage at or below which the Voidwalker is sacrificed. "
        .. "Keep this well under the healthstone band so the cheap option is "
        .. "always tried first.",
})

tabUtil:Checkbox({
    text = "Health Funnel (feed the pet)",
    var = "wlc_health_funnel", default = true,
    tooltip = "Pours YOUR health into the pet. This is what lets a Voidwalker "
        .. "keep tanking while you level.\n\nGATED FROM BOTH ENDS: the pet has "
        .. "to be hurt enough to be worth it AND you have to be healthy enough "
        .. "to afford it. Without that second gate this is how a warlock and "
        .. "its pet die together.",
})
tabUtil:Slider({
    text = "Funnel when pet below",
    var = "wlc_funnel_pet_hp", min = 5, max = 95, step = 5, default = 50,
    percentage = true,
    tooltip = "Pet health at or below which Health Funnel is used.",
})
tabUtil:Slider({
    text = "Only funnel while I am above",
    var = "wlc_funnel_my_hp", min = 5, max = 95, step = 5, default = 60,
    percentage = true,
    tooltip = "Your own health floor. Below this, keeping yourself alive beats "
        .. "keeping the pet alive.",
})

tabUtil:Sep()
tabUtil:Text({ text = "Life Tap", header = true, size = 14 })

tabUtil:Checkbox({
    text = "Life Tap",
    var = "wlc_lifetap", default = true,
    tooltip = "Converts health into mana. Learned at level 11 on this "
        .. "character. Both the health band and the mana trigger below must "
        .. "hold before it is cast.",
})

-- THE TWO-THUMB CONTROL. varMin/varMax, not var -- this is the one element kind
-- that owns two variables. Theme:CreateRangeSlider draws it (the same widget the
-- fishing panel's recast-delay range uses on this client) and guarantees
-- low <= high, so the actor never has to re-check the ordering.
tabUtil:DoubleSlider({
    text = "Life Tap health band",
    varMin = "wlc_lifetap_hp_min", varMax = "wlc_lifetap_hp_max",
    min = 0, max = 100, step = 5,
    defaultMin = 50, defaultMax = 95,
    percentage = true,
    tooltip = "Life Tap is cast only while your health is INSIDE this band.\n\n"
        .. "The low thumb is a safety floor -- Life Tap is paid for in health, "
        .. "and paying it at low health is how a levelling warlock kills itself "
        .. "to cast one more Shadow Bolt.\n\n"
        .. "The high thumb stops tapping at near-full health, where the health "
        .. "is worth more banked than converted.",
})
tabUtil:Slider({
    text = "Life Tap when mana below",
    var = "wlc_lifetap_mana", min = 0, max = 100, step = 5, default = 30,
    percentage = true,
    tooltip = "The trigger. The health band says when it is SAFE to tap; this "
        .. "says when it is WORTH it. Both must hold.",
})

tabUtil:Sep()
tabUtil:Text({ text = "Situational", header = true, size = 13 })

-- GNOME RACIAL. Harmless on any other race -- CastSpellByID on a spell you do
-- not know simply does nothing -- but it is only useful here because this
-- character is a Gnome (measured: UnitRace returns "Gnome").
tabUtil:Checkbox({
    text = "Escape Artist (break roots)",
    var = "wlc_escape_artist", default = true,
    tooltip = "Your Gnome racial. Used in combat when something has ROOTED "
        .. "you.\n\nROOTS ONLY -- not snares. The crowd-control tracker "
        .. "classifies real roots (Frost Nova, Entangling Roots) but "
        .. "deliberately does not classify snares like Hamstring or Crippling "
        .. "Poison, because a snare is not diminishing-returns crowd control. "
        .. "Guessing from run speed instead would fire this 105-second racial "
        .. "every time you toggled walk, which is worse than not firing it.",
})

-- Fear IS learned (5782 -- confirmed live, MARKER=WLBOOK89). It defaults OFF on
-- behaviour grounds, not availability: it is genuinely a bad idea most of the
-- time while levelling, and a toggle the user turns on deliberately is the right
-- way to express that. Drain Soul used to sit here for the same reason and has
-- moved to its own section below, because it is no longer a filler.
tabUtil:Checkbox({
    text = "Fear",
    var = "wlc_fear", default = false,
    tooltip = "Sends a mob running through the zone, pulling whatever it "
        .. "touches. Only used when the count below is met, and even then it is "
        .. "a gamble while levelling -- hence off by default.\n\nIt will not "
        .. "re-cast over a Fear that is already on the target. That USED to "
        .. "happen on every tick the aura could not be read: the check asked for "
        .. "seconds remaining and got 0, which means both 'not feared' and "
        .. "'cannot tell'. Now any rank counts as up and 'cannot tell' means "
        .. "leave it alone, so the only re-cast is a deliberate refresh at the "
        .. "tail of the duration.",
})
tabUtil:Slider({
    text = "Fear from this many enemies",
    var = "wlc_fear_min_adds", min = 1, max = 6, step = 1, default = 2,
    percentage = false,
    tooltip = "How many hostiles have to be close before a mob is worth "
        .. "fearing. At 1 it fears whatever you are fighting, which is kiting "
        .. "rather than crowd control -- and on a mob your pet is holding it "
        .. "just takes the pet's target away.",
})
tabUtil:Slider({
    text = "...counted within",
    var = "wlc_fear_range", min = 5, max = 30, step = 1, default = 10,
    percentage = false, valueType = "y",
    tooltip = "Yards the enemy count is taken over. Wider means Fear fires "
        .. "sooner and on less immediate threats.\n\nThe count can only ever "
        .. "UNDER-count -- an enemy whose distance will not read is not counted, "
        .. "because inventing one would fear a mob to answer a crowd that is not "
        .. "there.",
})
tabUtil:Sep()
tabUtil:Text({ text = "Soul shards", header = true, size = 14 })

-- DEFAULTED ON, unlike the situational toggles above it. Drain Soul used to
-- default off because it was a plain filler that ate the priority list; it is
-- now a narrow execute-range branch that only runs while you are actually short
-- of shards, so the reason for the old default has gone.
tabUtil:Checkbox({
    text = "Drain Soul for shards",
    var = "wlc_drain_soul", default = true,
    tooltip = "Keeps a soul shard on you at all times.\n\nA shard is only "
        .. "awarded if the target DIES while Drain Soul is channelling, so this "
        .. "fires in execute range and only while you hold fewer than the target "
        .. "below.\n\nIt sits ABOVE Shadow Bolt in the priority on purpose -- "
        .. "below it, the bolt would keep landing the killing blow first and the "
        .. "shard would never drop.",
})
-- === THIS NUMBER AND THE SHADOWBURN RESERVE MUST NOT DEADLOCK =========
--
-- Raised 1 -> 2 on 2026-09-28. At 1 this is a CEILING ON FARMING while
-- "Never spend below this many shards" is a FLOOR ON SPENDING, and both
-- shipped at 1 -- so the pouch never rose above one, `shards > keep` was
-- never true, and Shadowburn could never fire no matter what else was
-- fixed. A floor at or above the ceiling is a deadlock between two
-- defaults that each look perfectly reasonable on their own.
--
-- 2 is the smallest coherent pair with a reserve of 1: one shard held
-- back for Healthstone and Soulstone, one free to burn. The guide asks to
-- "always have a few Soul Shards available" and records that Shadowburn
-- REFUNDS its shard when the target dies within 8 seconds -- so a
-- successful finisher is nearly free and hoarding is the wrong instinct.
--
-- tools/test_classic_warlock.lua asserts the two can never deadlock again.
tabUtil:Slider({
    text = "Keep this many soul shards",
    var = "wlc_shard_target", min = 0, max = 5, step = 1, default = 2,
    percentage = false,
    tooltip = "Drain Soul is used only while you hold fewer than this. Set it "
        .. "to 0 to stop farming shards altogether.\n\nKeep this ABOVE "
        .. "'Never spend below this many shards' on the Shadowburn page, or "
        .. "Shadowburn can never fire: this is a ceiling on farming and that "
        .. "one is a floor on spending.\n\nShards are counted by "
        .. "walking the bags, and an UNREADABLE bag counts as 'cannot tell' "
        .. "rather than 'none', so a failed read never starts a channel.",
})
tabUtil:Checkbox({
    text = "...even when the pouch is full",
    var = "wlc_drain_soul_always", default = false,
    tooltip = "THE GUIDE'S ADVICE, and a different reason from the shard: "
        .. "'Finish kills with Drain Soul. One point in Soul Harvesting turns "
        .. "every killing blow into a 50% mana-regen window for 10 seconds, and "
        .. "keeps your shards topped up at the same time.'\n\nSo with this on, "
        .. "Drain Soul finishes every kill inside the execute range below "
        .. "regardless of how many shards you are holding.\n\nOFF by default "
        .. "because the mana window only exists if you actually spent the talent "
        .. "point -- nothing here can read your talents -- and without it a full "
        .. "pouch makes this a slower kill for nothing.",
})
tabUtil:Slider({
    text = "Drain Soul below target health",
    var = "wlc_drain_soul_hp", min = 5, max = 50, step = 5, default = 25,
    percentage = true,
    tooltip = "Execute range. The channel starts when the target is at or below "
        .. "this much health, so the kill lands inside the channel and pays out "
        .. "the shard.",
})

return ui
