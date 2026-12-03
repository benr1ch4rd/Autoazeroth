-- Rogue Levelling (Classic) -- gui.lua
-- LOADS SECOND, between spells.lua and actor.lua. The settings window.
--
-- === EVERY VAR HERE IS READ BY actor.lua, AND VICE VERSA =================
--
-- Checked in both directions before this file shipped. A settings box wired to
-- nothing is worse than a missing control: the user moves it, nothing happens,
-- and the rotation looks broken rather than unfinished.
--
-- === WHAT ARRIVED 2026-09-27, AND WHAT STILL HAS NO CONTROL ==============
--
-- This header used to say there was no Stealth, Ambush, Backstab or Sprint
-- control because each needed an opener state machine, a facing model or a
-- flee model that did not exist. Three of those turned out to exist already
-- and only the wiring was missing, so the Stealth tab, the builder dropdown
-- and the Sprint toggle are all real branches now:
--
--   * FACING. Unit.facing(other, coneDegrees) is in aa/classic/framework.lua
--     and answers the behind-the-target question Backstab, Ambush and Garrote
--     all need. It answers nil for "cannot tell", which is why every one of
--     those falls back to Sinister Strike rather than stalling.
--   * STEALTH STATE. IsStealthed is a plain global on build 1.60.1 (confirmed
--     in MD/classic_beta/captures/api-capture.md), so "are we hidden" is a
--     read, not a state machine.
--   * SPRINT. The flee model it was waiting for is not needed for the case
--     that actually matters while levelling: a mob at 20% runs away, and
--     "target is moving and out of melee reach" says so without one.
--
-- STILL DELIBERATELY UNCONTROLLED, and each for a reason:
--
--   * SAP, even though the guide recommends it for dungeons. Sap is CC on a
--     mob you are NOT about to fight, and this bundle has no notion of a pull
--     plan -- it would sap the mob it is about to attack, which is worse than
--     not sapping.
--   * FEINT (level 16) and KIDNEY SHOT (30). Feint reduces threat and there is
--     no threat model to aim it with; Kidney Shot is a third interrupt that
--     spends combo points, and Kick plus Gouge already cover the cast.
--   * THROW as a rotation spell. The ranged PULL is here since 2026-10-09
--     (Utility -> Pulling, rgc_pull_ranged) and the quest engine makes it.
--
--
-- === WHY A TOGGLE IS NOT THE SAME AS :Known() ============================
--
-- Both gates stay. :Known() asks whether the SPELLBOOK has the spell; the
-- toggle asks whether the user WANTS it. A spell not learned yet is off
-- because it cannot be cast; one the user unticked is off because they said
-- so. Collapsing them means a branch silently waking up at level 14 that the
-- user had deliberately switched off.
--
-- LEVEL GATES WORTH KNOWING, all read from the client's own DB2
-- (aa/data/classic_beta/class_spells.lua), not from memory:
--
--   Sinister Strike  1    Slice and Dice  10    Kick          12
--   Eviscerate       1    Sap             10    Expose Armor  14
--   Gouge            6    Sprint          10    Backstab       4
--   Evasion          8    Stealth          1    Ambush        18
--   Pick Pocket      4    Garrote         14    Rupture       20
--   Vanish          22    Cheap Shot      26
--
-- RUPTURE AT 20 AND CHEAP SHOT AT 26 are the two worth arguing about. Rupture
-- is exactly a level-20 ability, so it belongs here. Cheap Shot is not -- but
-- this is a LEVELLING bundle that runs to 60, so 26 is four levels away rather
-- than out of reach, and it is only ever one option in a dropdown that already
-- has a level-14 answer (Garrote) and a level-18 one (Ambush) above it.
--
-- Blade Flurry has NO rank chain on this build, which is why there is no
-- cleave control: at 20 the spell does not exist to enable.
local unlocker, AA, ns = ...

-- Same two-step lookup as spells.lua and actor.lua: a rotation is handed the
-- ENGINE table, so AA.Classic arrives via LN.Classic, with the host table as
-- the belt-and-braces path.
local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then return end

-- Guard the class the way the other bundles do. A settings window for a
-- rotation that cannot run is noise in the panel.
local okClass, class = pcall(function()
    return C.player and C.player.class
end)
if okClass and type(class) == "string" and class ~= "ROGUE" then return end

-- The string that KEYS THE SAVED SETTINGS. Named once, because it is needed
-- twice: to declare the window, and to save a value the bundle changes itself.
local UI_NAME = "Rogue Levelling (Classic)"

local ui, settings, cmd = AA.UI:New(UI_NAME)
if not ui then return end

ns.settings = settings
ns.cmd = cmd

-- === SAVING A VALUE THE ROTATION CHANGED ITSELF ==========================
--
-- One caller: actor.lua's one-opener rule ("Stealth before a pull" and "Pull
-- with a ranged weapon" can never both be on -- owner, 2026-10-09), which
-- switches the loser off. The LIVE write is the actor's, into the table above;
-- this is the DISK half, so the correction is still there after a reload.
--
-- AA.UI:Persist (aa/core/ui_declarative.lua) is the road the panel's own clicks
-- take to disk, with the same namespace key -- so it round-trips through the
-- declare path the same way. Persist only, not AA.UI:Set: the live table is
-- already written.
--
-- THIS DOES NOT REPAINT THE BOX, and does not need to: the settings page
-- compares each checkbox it has drawn with the stored value a few times a
-- second and unticks it itself. An engine without Persist is simply not asked.
ns.saveSetting = function(var, value)
    local U = AA.UI
    if type(U) ~= "table" or type(U.Persist) ~= "function" then return false end
    local ok, wrote = pcall(function() return AA.UI:Persist(UI_NAME, var, value) end)
    return ok and wrote and true or false
end

-- === DAMAGE ==============================================================

local tabDmg = ui:Tab("Damage")

-- NO MASTER "Enable rotation" TOGGLE, matching the Warlock bundle and the
-- owner's ruling there: loading the rotation IS the enable, and a second
-- switch that can silently contradict it is a support call waiting to happen.

tabDmg:Text({ text = "Builder", header = true, size = 13 })

tabDmg:Checkbox({
    text = "Build combo points",
    var = "rgc_sinister", default = true,
    tooltip = "The whole rotation when nothing else is due. Combat Rogue is "
        .. "predominantly an auto-attack spec at this level, so the builder's "
        .. "job is to turn surplus energy into combo points without ever "
        .. "delaying a finisher.\n\nUnticking this leaves you with auto "
        .. "attacks and finishers only -- it is here for testing, not as a "
        .. "playstyle.\n\nWHICH builder is the dropdown below; this is the "
        .. "master switch for both.",
})

-- A DROPDOWN, NOT TWO CHECKBOXES. The guide's own rotation line is
-- "Sinister Strike / Backstab (depending on what build you've opted to take)"
-- -- one builder per build, not both, and two ticked boxes would just mean
-- whichever the actor tested first.
tabDmg:Dropdown({
    text = "Builder",
    var = "rgc_builder", default = "auto",
    options = {
        { value = "auto",     label = "Auto - Backstab with a dagger, else Sinister Strike" },
        { value = "sinister", label = "Sinister Strike always" },
        { value = "backstab", label = "Backstab always (needs a dagger)" },
    },
    tooltip = "BACKSTAB COSTS POSITION AND A WEAPON. It needs a dagger in your "
        .. "main hand and needs you BEHIND the target, and the guide's own "
        .. "levelling advice is the opposite -- a slow Axe, Mace, Sword or Fist "
        .. "Weapon, because the spec lives off auto attacks. So Sinister Strike "
        .. "is the right answer for most levelling rogues and Auto will pick it "
        .. "for you.\n\nAUTO reads your main-hand item class. If it cannot read "
        .. "it, or cannot work out which way the mob is facing, it uses Sinister "
        .. "Strike -- an unknown must not cost you a builder.\n\nBACKSTAB ALWAYS "
        .. "skips the weapon test and trusts you, but still needs you behind: "
        .. "from the front it falls back to Sinister Strike rather than throwing "
        .. "the global away on a cast the server will refuse.",
})

tabDmg:Slider({
    text = "Count me as behind outside this front arc",
    var = "rgc_behind_cone", min = 90, max = 270, step = 10, default = 180,
    percentage = false, valueType = "deg",
    tooltip = "Degrees of the TARGET's front arc. You are behind it when you "
        .. "are outside this. 180 means its front half, which is the arc the "
        .. "client itself enforces.\n\nRAISE IT to be stricter -- fewer refused "
        .. "Backstabs and Ambushes, more falling back to Sinister Strike. LOWER "
        .. "it if positional attacks are being skipped while you are clearly "
        .. "round the back; the cost of being wrong is a wasted global.\n\nThis "
        .. "one slider is shared by Backstab, Ambush and Garrote, because the "
        .. "server requirement behind all three is the same arc.",
})

-- Owner, 2026-10-15: "2) we gouge to stun the target, move behind then
-- backstab." The play is actor.lua's GOUGE, STEP BEHIND, BACKSTAB; the walk is
-- asked of the quest engine through AA.PullControl:RequestMeleeSpot. SEPARATE
-- from "Gouge as a backup interrupt" (Utility), which stays off: neither starts
-- while the other's Gouge is up.
tabDmg:Checkbox({
    text = "Gouge, step behind, Backstab",
    var = "rgc_gouge_behind", default = true,
    tooltip = "Fighting alone with the mob facing you, the rotation Gouges it, "
        .. "walks round to its back while it is stunned, and opens with Backstab "
        .. "-- the second way to get behind a mob (the first, a mob turned to "
        .. "somebody else, needs no setting: the builder Backstabs whenever you "
        .. "are behind).\n\nONLY when all of this reads true: a dagger in your "
        .. "main hand (or the builder set to Backstab always), Backstab and "
        .. "Gouge trained, Gouge ready, the mob attacking YOU and nothing else "
        .. "attacking you, no Rupture or Garrote of yours (or anything else "
        .. "ticking) on it -- any damage wakes a Gouged mob -- and the energy "
        .. "below. Anything the client will not answer counts as no.\n\nWHILE "
        .. "IT STEPS nothing is cast at the mob. It gives up and goes back to "
        .. "the normal builder if the Gouge misses or breaks, the mob turns, "
        .. "something else joins, or the step takes more than two and a half "
        .. "seconds.\n\nOFF: the builder never Gouges for position; it "
        .. "Backstabs only when you already are behind.",
})

tabDmg:Slider({
    text = "...only with this much energy",
    var = "rgc_gouge_behind_energy", min = 85, max = 100, step = 5, default = 95,
    tooltip = "Gouge costs 45 and Backstab 60, and the step round the back "
        .. "earns about 10 back. Starting under ~95 means standing behind a "
        .. "stunned mob waiting for energy while the Gouge runs out; 85 is the floor -- one regen tick short of "
        .. "the Backstab, and no lower.",
})

tabDmg:Slider({
    text = "Keep this much energy in reserve",
    var = "rgc_builder_energy", min = 0, max = 100, step = 5, default = 30,
    tooltip = "The builder is skipped below this much energy so a finisher "
        .. "is never delayed by a full regen tick -- at low level that tick is "
        .. "most of a global.\n\nAn UNREADABLE energy read counts as enough "
        .. "rather than as zero: a rogue that cannot read its own energy should "
        .. "keep swinging, not stand still forever.",
})

tabDmg:Checkbox({
    text = "Use Shank when low on energy",
    var = "rgc_shank", default = true,
    tooltip = "Shank restores 15 energy. It is used in combat, in melee range, "
        .. "when nothing else was cast and energy is at or below the slider "
        .. "below. An unreadable energy read never triggers it.",
})

tabDmg:Slider({
    text = "Shank at or below this much energy",
    var = "rgc_shank_energy", min = 5, max = 60, step = 5, default = 25,
    tooltip = "Energy at or below which Shank is used to refill.",
})

tabDmg:Checkbox({
    text = "Use Riposte",
    var = "rgc_riposte", default = true,
    tooltip = "Riposte is a strike that only becomes available for a moment "
        .. "after you parry an attack: 10 energy, 150% weapon damage, and it "
        .. "disarms the target for 6 seconds. It is used the moment the game "
        .. "says it can be cast, before the normal builder. Does nothing until "
        .. "your rogue has learned it.",
})

tabDmg:Checkbox({
    text = "Use Blade Flurry on groups",
    var = "rgc_blade_flurry", default = true,
    tooltip = "Blade Flurry (25 energy, 2 minute cooldown) speeds up your melee "
        .. "attacks by 20% and makes them hit one more nearby enemy for 15 "
        .. "seconds. Used in combat when enough enemies are in melee range, "
        .. "never from stealth, never on a single enemy, and not while it is "
        .. "already running. If the number of nearby enemies cannot be read it "
        .. "is not used. Does nothing until your rogue has learned it.",
})

tabDmg:Slider({
    text = "Blade Flurry needs this many enemies in melee range",
    var = "rgc_flurry_min_targets", min = 2, max = 5, step = 1, default = 2,
    tooltip = "How many enemies must be fighting you and standing within melee "
        .. "reach before Blade Flurry is used. Two is the lowest that makes sense.",
})

tabDmg:Text({ text = "Finishers", header = true, size = 13 })

tabDmg:Checkbox({
    text = "Eviscerate",
    var = "rgc_eviscerate", default = true,
    tooltip = "What the combo points are actually for. Fired at the combo "
        .. "point count set below.",
})

-- === WHY THIS MOVED 2 -> 5 ON 2026-09-29 ==============================
--
-- It shipped at two, with a reason that reads well: "five is the efficient
-- number in a LONG fight, and this ships at two because levelling fights
-- are not long ones -- a mob that dies in four globals never repays the
-- wait for a fifth point."
--
-- The concern is real. It is also ALREADY HANDLED, by the slider directly
-- below: "...or this many on a dying target" drops the bar to 1 whenever
-- the target is inside rgc_low_ttd. Holding the MAIN bar at two counted
-- the same worry twice and paid for it on every healthy target -- a
-- finisher's damage scales with the points spent, so a 2-point Eviscerate
-- on a mob that would have lived for five is a straight loss.
--
-- The Icy Veins Assassination guide for this exact level-20 cap says five,
-- in both of its branches:
--
--   "If your target is able to survive its full duration, at 5 combo
--    points cast Slice and Dice."
--   "If Slice and Dice is active, or your target will not live long enough
--    for the duration of Slice and Dice and you have 5 combo points cast
--    Eviscerate."
--
-- So: five when the target will live, and the dying-target slider below --
-- which is exactly what the guide's "will not live long enough" clause
-- describes -- keeps the short fights honest. The two sliders now divide
-- the job instead of both guarding the same edge.
tabDmg:Slider({
    text = "Eviscerate at this many combo points",
    var = "rgc_finish_cp", min = 1, max = 5, step = 1, default = 5,
    tooltip = "Five is what the level-20 Assassination guide calls for, and "
        .. "a finisher's damage scales with the points spent. Short fights "
        .. "are handled by the dying-target slider below rather than by "
        .. "lowering this one, so leave this at five unless you are "
        .. "deliberately trading damage for a faster kill.",
})

tabDmg:Slider({
    text = "...or this many on a dying target",
    var = "rgc_finish_cp_low", min = 1, max = 5, step = 1, default = 1,
    tooltip = "Waiting for the fifth point on a mob that dies at three throws "
        .. "the whole builder away. Below the time-to-die threshold the bar "
        .. "drops to this instead.",
})

tabDmg:Slider({
    text = "Treat a target as dying below this time-to-die",
    var = "rgc_low_ttd", min = 0, max = 15, step = 1, default = 4,
    percentage = false, valueType = "s",
    tooltip = "Seconds. Drives the lower finisher threshold above.\n\nAn "
        .. "UNREADABLE time-to-die counts as NOT dying, so an unknown never "
        .. "makes you dump finishers early.",
})

tabDmg:Text({ text = "Slice and Dice", header = true, size = 13 })

tabDmg:Checkbox({
    text = "Slice and Dice",
    var = "rgc_slice", default = true,
    tooltip = "An attack-speed buff, and on an auto-attack spec that makes it a "
        .. "damage INCREASE over its duration rather than a spend. A rogue with "
        .. "Slice and Dice running kills faster than one banking points.\n\n"
        .. "Learned at level 10. Rank 2 is level 42, so at 20 you are working "
        .. "with the short version -- which is why the refresh window below "
        .. "matters more than it would at cap.",
})

tabDmg:Slider({
    text = "Use it from this many combo points",
    var = "rgc_snd_min_cp", min = 1, max = 5, step = 1, default = 1,
    tooltip = "One is deliberately cheap. The buff's value is its uptime, not "
        .. "its size, so spending a small number of points early beats a big "
        .. "one late.",
})

tabDmg:Slider({
    text = "Only on a target living at least this long",
    var = "rgc_snd_min_ttd", min = 0, max = 30, step = 1, default = 5,
    percentage = false, valueType = "s",
    tooltip = "Seconds. There is no point buying attack speed on something "
        .. "already falling over.\n\nAn UNREADABLE time-to-die counts as long "
        .. "enough, so an unknown never silently disables the buff.",
})

tabDmg:Slider({
    text = "Refresh with this long left",
    var = "rgc_snd_refresh", min = 0, max = 5, step = 0.5, default = 2,
    percentage = false, valueType = "s",
    tooltip = "Seconds. Re-applied inside this window so the buff never "
        .. "actually drops.\n\nThe guide advice of 'refresh as close to 0.1s as "
        .. "possible' is optimal play for a human who can see the bar; a bot "
        .. "reading a learned duration needs headroom, because durations here "
        .. "come from AA.CombatAuras learning them off the combat log -- direct "
        .. "aura reads are REFUSED for the whole of combat on this client.",
})

tabDmg:Text({ text = "Debuffs", header = true, size = 13 })

tabDmg:Checkbox({
    text = "Expose Armor",
    var = "rgc_expose", default = true,
    tooltip = "ON by default. Expose Armor is a finisher, so it competes "
        .. "directly with Eviscerate for the same points -- but a levelling "
        .. "rogue's damage is almost entirely physical, so the armour "
        .. "reduction usually pays for itself.\n\nTurn it off if you would "
        .. "rather every finisher were an Eviscerate.\n\nThe time-to-die "
        .. "slider below is what keeps it off trash that dies first."
        .. "\n\nLearned at level 14.",
})

tabDmg:Slider({
    text = "Expose Armor at this many combo points",
    var = "rgc_expose_cp", min = 1, max = 5, step = 1, default = 3,
    tooltip = "ITS OWN THRESHOLD, not Eviscerate's. The armour reduction scales "
        .. "with combo points and then lasts thirty seconds, so points spent on "
        .. "it are amortised over the whole fight -- the opposite trade from "
        .. "Eviscerate, where the damage is all in the moment.\n\nThat is why "
        .. "this ships HIGHER than the Eviscerate bar: a one-point Expose is a "
        .. "finisher spent on almost nothing, while a one-point Eviscerate at "
        .. "least does damage.\n\nA HIGHER BAR ONLY WORKS BECAUSE EVISCERATE "
        .. "WAITS FOR IT. Combo points arrive one at a time, so with Eviscerate "
        .. "at 2 and this at 3 the points were spent at 2 every single time and "
        .. "Expose Armor -- which ships ON -- could never fire at all. Eviscerate "
        .. "now holds for the one or two globals it takes to reach this number "
        .. "whenever the debuff is actually due.",
})

tabDmg:Slider({
    text = "Only on a target living at least this long",
    var = "rgc_expose_min_ttd", min = 0, max = 60, step = 5, default = 15,
    percentage = false, valueType = "s",
    tooltip = "Seconds. A debuff applied to something about to die is a "
        .. "finisher thrown away, so this threshold is deliberately higher "
        .. "than the Slice and Dice one.\n\nAn UNREADABLE time-to-die counts "
        .. "as long enough.",
})

tabDmg:Checkbox({
    text = "Rupture",
    var = "rgc_rupture", default = false,
    tooltip = "OFF by default, and the reason is the shape of a levelling fight "
        .. "rather than the spell. Rupture is a bleed: its damage arrives over "
        .. "eight seconds, and a mob that dies in four globals simply never "
        .. "collects the back half -- Eviscerate's damage all lands "
        .. "immediately.\n\nTURN IT ON for elites, dungeon bosses and anything "
        .. "else that lives long enough to bleed out. The time-to-die slider "
        .. "below is what stops it leaking onto trash.\n\nIt is a THIRD claim on "
        .. "the same combo points, after Slice and Dice and Expose Armor, which "
        .. "is why it does not ship on.\n\nLearned at level 20.",
})

tabDmg:Slider({
    text = "Rupture at this many combo points",
    var = "rgc_rupture_cp", min = 1, max = 5, step = 1, default = 4,
    tooltip = "Rupture's duration AND its damage both scale with combo points, "
        .. "so a small Rupture is doubly bad -- it is the one finisher where "
        .. "waiting genuinely pays. Ships at four.\n\nEviscerate holds its own "
        .. "lower bar while a due Rupture is still short of this one, so you do "
        .. "not also have to raise the Eviscerate slider to make this number "
        .. "reachable. Before that was true, a four-point Rupture simply never "
        .. "happened.",
})

tabDmg:Slider({
    text = "Rupture only on a target living at least this long",
    var = "rgc_rupture_min_ttd", min = 0, max = 60, step = 5, default = 20,
    percentage = false, valueType = "s",
    tooltip = "Seconds, and deliberately the highest bar on this page: the "
        .. "bleed has to actually finish ticking to have been worth the "
        .. "points.\n\nAn UNREADABLE time-to-die counts as long enough, so an "
        .. "unknown never silently disables it -- but since the checkbox above "
        .. "ships off, nothing fires on an unknown unless you asked for it.",
})

tabDmg:Slider({
    text = "Refresh a debuff with this long left",
    var = "rgc_debuff_refresh", min = 0, max = 10, step = 0.5, default = 2,
    percentage = false, valueType = "s",
    tooltip = "Seconds. Shared by Expose Armor and Rupture.\n\nIT USED TO BE "
        .. "THE SLICE AND DICE SLIDER doing this job as well, which meant "
        .. "tightening your self-buff refresh quietly re-timed a thirty-second "
        .. "debuff too. Two unrelated timers on one control is a setting that "
        .. "does something you did not ask for.\n\nSame headroom argument as "
        .. "Slice and Dice: durations are learned off the combat log by "
        .. "AA.CombatAuras, because direct aura reads are refused for the whole "
        .. "of combat on this client.",
})

-- === UTILITY =============================================================

local tabUtil = ui:Tab("Utility")

tabUtil:Text({ text = "Interrupts", header = true, size = 13 })

-- These two are a PAIR, and the guide's own advice is to rotate between them.
-- Kick is the real interrupt; Gouge is what you have while Kick is on its
-- cooldown, at the cost of stopping your own attacks for a moment.
tabUtil:Checkbox({
    text = "Kick",
    var = "rgc_kick", default = true,
    tooltip = "Interrupts a cast that can be interrupted. The framework treats "
        .. "an UNREADABLE interruptible flag as yes -- it would rather spend a "
        .. "Kick and waste it than never interrupt anything.\n\nLearned at "
        .. "level 12.",
})

tabUtil:Slider({
    text = "Kick with this long left on the cast",
    var = "rgc_kick_at", min = 0, max = 2, step = 0.1, default = 0.4,
    percentage = false, valueType = "s",
    tooltip = "Seconds remaining on the enemy cast before the interrupt goes "
        .. "out. Zero means the instant a cast is seen.\n\nA small delay looks "
        .. "less mechanical and dodges a fake-cast, but leaving too little "
        .. "margin means the cast finishes first -- your latency is the floor "
        .. "here.",
})

tabUtil:Checkbox({
    text = "Gouge as a backup interrupt",
    var = "rgc_gouge", default = false,
    tooltip = "OFF by default because it is not free: Gouge incapacitates, "
        .. "BREAKS ON DAMAGE, and turns you away from attacking for the "
        .. "moment it is up -- so used carelessly it costs more damage than the "
        .. "interrupt saves.\n\nOn for dungeons, where stopping the cast is "
        .. "worth more than your uptime. Only ever fires when Kick is on "
        .. "cooldown or not yet learned.\n\nLearned at level 6.",
})

tabUtil:Text({ text = "Pulling", header = true, size = 13 })

-- Owner, 2026-10-09: "can we add a 'pull with ranged' toggle ... this would use
-- ranged spells / attacks to pull mobs (specially when we pick one mob out of a
-- pack and pull back to kill it)" -- and: "ranged pull for mele (such as
-- warrior) should be in the rotation settings!!!! not combat". So it is here.
-- The shot itself is the quest engine's to make (it is a walk as much as a
-- cast); actor.lua hands AA.PullControl the reader for this box.
tabUtil:Checkbox({
    text = "Pull with a ranged weapon",
    var = "rgc_pull_ranged", default = false,
    tooltip = "While questing, open on a mob from range instead of walking up "
        .. "to it: the bot stops just inside the shot's range, fires Throw, "
        .. "Shoot Bow, Shoot Gun or Shoot Crossbow ONCE, and lets the mob come "
        .. "to you. When the mob stands in a pack it is shot from clear ground "
        .. "and dragged out before the fight, instead of being walked up to.\n\n"
        .. "NEEDS a thrown weapon, bow, gun or crossbow in the ranged slot, and "
        .. "ammunition for it where the game asks for it. With nothing ranged "
        .. "to use -- or a shot the game says is not usable -- it pulls as "
        .. "before.\n\nOFF by default.\n\nONE OPENER, NOT TWO: a shot from 27 "
        .. "yards is not an Ambush, and it ends Stealth. "
        .. "Ticking this switches 'Stealth before a pull' off, "
        .. "and ticking that switches this off -- the rotation enforces it, "
        .. "whichever you ticked last wins. The other box unticks itself a "
        .. "moment later, and unticking this one later does not tick it again. "
        .. "The opener dropdown on the Stealth tab is left as you set it.",
})

-- === STEALTH =============================================================
--
-- The whole tab is new, and it is the one thing the rotation genuinely COULD
-- NOT be configured to do before: the actor returned immediately whenever it
-- was out of combat, so a rogue walked up to every mob in the open and opened
-- with Sinister Strike from the front.

local tabStealth = ui:Tab("Stealth")

tabStealth:Text({ text = "Getting into stealth", header = true, size = 13 })

tabStealth:Checkbox({
    text = "Stealth before a pull",
    var = "rgc_stealth", default = true,
    tooltip = "Enters Stealth out of combat so the opener below has something "
        .. "to open from.\n\nSTEALTH IS NOT FREE: it slows you down, which is "
        .. "why it is gated on a mob being close rather than kept up all the "
        .. "time -- a bot that stealths the moment it leaves an inn walks to "
        .. "the next zone at seventy per cent speed.\n\nIf the client will not "
        .. "say whether you are already hidden, nothing is cast. Casting "
        .. "Stealth while stealthed TOGGLES IT OFF, so an unknown here has to "
        .. "mean 'leave it alone' -- this is the one place in the bundle where "
        .. "guessing wrong actively undoes the thing you wanted.\n\nAND IT WILL "
        .. "NOT STEALTH WITH NOTHING TO SPEND IT ON. If the opener below cannot "
        .. "land -- not trained, or you are not behind the mob and it needs you "
        .. "to be -- and Pick Pocket is off, stealthing is pure cost: a slower "
        .. "approach and no opener at the end of it. At level 20 with Auto that "
        .. "is the common case, because Garrote and Ambush both need the angle "
        .. "and Cheap Shot is not trained until 26.\n\nONE OPENER, NOT TWO: "
        .. "Ticking this switches 'Pull with a ranged weapon' off, "
        .. "and ticking that switches this off -- the rotation enforces it, "
        .. "whichever you ticked last wins. The other box unticks itself a "
        .. "moment later (it is on the Utility tab). With the ranged pull on "
        .. "nothing enters Stealth, so nothing is pick-pocketed on the way in "
        .. "either.",
})

tabStealth:Slider({
    text = "Only stealth with a target this close",
    var = "rgc_stealth_range", min = 5, max = 60, step = 5, default = 30,
    percentage = false, valueType = "yd",
    tooltip = "Yards to the selected enemy. Set it high to stay stealthed most "
        .. "of the time, low to only duck into it right before the "
        .. "pull.\n\nAn UNREADABLE distance does NOT stealth. That is the "
        .. "opposite default from most of this bundle, on purpose: 'cannot "
        .. "tell' here would mean stealthing while running across open country, "
        .. "and the cost of that mistake is every journey taking half again as "
        .. "long, invisibly.",
})

tabStealth:Checkbox({
    text = "Pick Pocket first",
    var = "rgc_pickpocket", default = false,
    tooltip = "Steals from the mob before you open on it -- coin, and "
        .. "occasionally a Junkbox. Free money, and it is the only thing in this "
        .. "bundle that makes Stealth pay for itself on a levelling "
        .. "route.\n\nTRIED ONCE PER MOB, not once per tick. Only Humanoids "
        .. "have pockets, and UnitCreatureType answers a LOCALISED string that "
        .. "cannot be compared safely against 'Humanoid' on a non-English "
        .. "client -- so instead of testing the type, the attempt is remembered "
        .. "against the mob's GUID and never repeated. A boar costs you one "
        .. "failed attempt and nothing else.\n\nOFF by default: it does delay "
        .. "the opener by a moment, and a pure levelling run cares more about "
        .. "mobs per hour than about copper.\n\nLearned at level 4.",
})

tabStealth:Sep()
tabStealth:Text({ text = "The opener", header = true, size = 13 })

-- A DROPDOWN for the same reason the mage's armour is one: you get exactly one
-- opener per pull, and three ticked checkboxes would just mean whichever branch
-- the actor happened to test first.
tabStealth:Dropdown({
    text = "Open from stealth with",
    var = "rgc_opener", default = "auto",
    options = {
        { value = "auto",      label = "Auto - best I can actually land" },
        { value = "ambush",    label = "Ambush - most damage, dagger + behind" },
        { value = "garrote",   label = "Garrote - bleed, behind" },
        { value = "cheapshot", label = "Cheap Shot - stun, any angle" },
        { value = "none",      label = "None - just start hitting it" },
    },
    tooltip = "EACH ONE COSTS SOMETHING DIFFERENT, which is why this is a "
        .. "choice and not a priority list:\n\nAMBUSH is the biggest hit in the "
        .. "kit but needs a dagger AND needs you behind -- and the guide tells "
        .. "levelling rogues to carry a slow Axe or Mace instead, so most "
        .. "characters reading this cannot cast it at all.\n\nGARROTE only needs "
        .. "you behind, and gives a bleed plus a combo point. Level 14, so it "
        .. "is the earliest real opener.\n\nCHEAP SHOT needs no position at all "
        .. "and stuns, which is the free-est four seconds in the game when you "
        .. "are fighting something that hits hard. Level 26.\n\nAUTO walks that "
        .. "list in damage order and takes the first one it can genuinely land, "
        .. "measuring the weapon and the angle rather than assuming.\n\nNONE "
        .. "leaves stealth alone and lets the normal rotation break it, which is "
        .. "what this bundle did before the tab existed.",
})

tabStealth:Checkbox({
    text = "Stay hidden after a Vanish",
    var = "rgc_stealth_hold", default = true,
    tooltip = "While you are stealthed AND STILL FLAGGED FOR COMBAT, the damage "
        .. "rotation is held back so Sinister Strike does not immediately undo "
        .. "the stealth. Only the opener may fire, and only once you are in "
        .. "position.\n\nTHIS IS NOT THE CONTROL THAT STOPS A RE-PULL AFTER A "
        .. "VANISH, and it used to claim to be. Vanish's whole mechanic is to "
        .. "drop you OUT of combat, so the tick after it lands this branch is "
        .. "not even reached -- the out-of-combat opener is. The slider below is "
        .. "what governs that case.\n\nWhat this DOES cover is stealth that "
        .. "survives into a tick where the combat flag has not dropped yet, and "
        .. "any other way of being hidden mid-fight.\n\nUNTICK THIS if you would "
        .. "rather the rotation carried straight on.\n\nIgnored entirely when the "
        .. "opener above is set to None: holding the rotation with nothing "
        .. "allowed to break the hold would stall you standing still.",
})

tabStealth:Slider({
    text = "Do not open a pull below this health",
    var = "rgc_reengage_hp", min = 0, max = 100, step = 5, default = 35,
    percentage = true,
    tooltip = "Your health percentage. THIS is what stops the rotation walking "
        .. "straight back into the fight it just escaped.\n\nVanish drops you "
        .. "out of combat and leaves you stealthed with the same mob still "
        .. "selected, alive and hostile -- so the very next tick is an "
        .. "OUT-OF-COMBAT tick that would open on it again, at the 12% health "
        .. "that triggered the Vanish. Without this floor the panic button was a "
        .. "re-pull.\n\nIt ships at the Evasion floor so the two agree: below "
        .. "the health where we would be defending, we do not start a new "
        .. "fight. Keep it above the Vanish threshold, or a Vanish still ends in "
        .. "an immediate re-pull.\n\nSet it to 0 to remove the gate "
        .. "entirely.\n\nPick Pocket is NOT gated by it -- stealing breaks "
        .. "neither stealth nor the peace.\n\nAn UNREADABLE health read still "
        .. "OPENS. That is the opposite default from Evasion and Vanish, on "
        .. "purpose: health that cannot be read comes back as 0, and refusing on "
        .. "it would switch this whole tab off silently for as long as the read "
        .. "stayed broken, whereas firing on it costs one pull.",
})

-- === POISONS =============================================================
--
-- Owner, 2026-11-06. A poison is an ITEM applied to a weapon (actor.lua,
-- POISONS), so these are item choices, not spell toggles. One dropdown per hand
-- because the two hands can carry different poisons. The rank is not a setting:
-- the highest rank in the bags that the character can use is applied.

local tabPoison = ui:Tab("Poisons")

local POISON_OPTIONS = {
    { value = "none",        label = "None - leave this hand alone" },
    { value = "instant",     label = "Instant Poison (I-VI)" },
    { value = "deadly",      label = "Deadly Poison (I-V)" },
    { value = "crippling",   label = "Crippling Poison (I-II)" },
    { value = "mindnumbing", label = "Mind-numbing Poison (I-III)" },
    { value = "wound",       label = "Wound Poison (I-IV)" },
}

tabPoison:Text({ text = "Weapon poisons", header = true, size = 13 })

tabPoison:Dropdown({
    text = "Main hand poison",
    var = "rgc_poison_mh", default = "instant",
    options = POISON_OPTIONS,
    tooltip = "Applied to the main hand OUT OF COMBAT, as soon as the poison is "
        .. "gone or about to lapse, using the highest rank of that poison in "
        .. "your bags that your level allows. With none in the bags nothing "
        .. "happens (one log line says so).\n\nIt is applied only while standing "
        .. "still, not mounted, not casting, and not about to open a pull from "
        .. "stealth. Choosing a different poison than the one on the weapon "
        .. "replaces it.\n\nA weapon carrying some other enchant (a sharpening "
        .. "stone) is left alone until it is nearly gone.\n\nNone switches this "
        .. "hand off.",
})

tabPoison:Dropdown({
    text = "Off hand poison",
    var = "rgc_poison_oh", default = "deadly",
    options = POISON_OPTIONS,
    tooltip = "Same as the main hand, for the off hand. It can be a different "
        .. "poison. Only a WEAPON in the off hand is poisoned; a shield, a held "
        .. "item or an empty hand is skipped.\n\nNone switches this hand off.",
})

tabPoison:Slider({
    text = "Re-poison when less than this is left",
    var = "rgc_poison_refresh", min = 0, max = 300, step = 15, default = 60,
    percentage = false, valueType = "s",
    tooltip = "Seconds left on the weapon's poison (read from its tooltip line "
        .. "or GetWeaponEnchantInfo; a poison lasts 30 minutes). A minute of "
        .. "headroom means it never lapses mid-fight.\n\nA hand that CANNOT be "
        .. "read is never poisoned -- an unknown is a question, not an empty "
        .. "weapon.",
})

tabPoison:Slider({
    text = "Wait between tries",
    var = "rgc_poison_retry", min = 1, max = 30, step = 1, default = 3,
    percentage = false, valueType = "s",
    tooltip = "Seconds before a hand is tried again after an application that "
        .. "did not show on the weapon.",
})

tabPoison:Slider({
    text = "Give up on a poison after this many failed tries",
    var = "rgc_poison_tries", min = 1, max = 10, step = 1, default = 3,
    tooltip = "A poison that fails this many times is set aside (one log line) "
        .. "so it can never spam, and the next rank down in your bags is tried. "
        .. "Changing either dropdown, or levelling up, gives it another go.",
})

-- === DEFENSIVE ===========================================================

local tabDef = ui:Tab("Defensive")

tabDef:Text({ text = "Evasion", header = true, size = 13 })

tabDef:Checkbox({
    text = "Evasion",
    var = "rgc_evasion", default = true,
    tooltip = "Your only real defensive at this level. Fired on health alone, "
        .. "which is a deliberately simple trigger -- this bundle has no threat "
        .. "or incoming-damage model, and a guess at one would fire it at "
        .. "nothing.\n\nLearned at level 8.",
})

tabDef:Slider({
    text = "Use Evasion below this health",
    var = "rgc_evasion_hp", min = 0, max = 100, step = 5, default = 35,
    percentage = true,
    tooltip = "Your health percentage. Set it to 0 to keep the spell bound but "
        .. "never used.\n\nAn UNREADABLE health read does NOT fire it: "
        .. "burning your defensive on an unknown is the wrong way round, "
        .. "because the cooldown is long and the mistake is invisible.",
})

tabDef:Checkbox({
    text = "Evade when several attack at once",
    var = "rgc_evasion_pack", default = true,
    tooltip = "Also use Evasion when this many enemies are fighting you, "
        .. "whatever your health. Needs the Evasion box above.\n\nIf the count "
        .. "cannot be read it does not fire.",
})

tabDef:Slider({
    text = "Evade when X attackers at once",
    var = "rgc_evasion_attackers", min = 2, max = 10, step = 1, default = 3,
    tooltip = "Number of enemies fighting you at which Evasion is used. "
        .. "Evasion is on a long cooldown, so a low number spends it early.",
})

tabDef:Sep()
tabDef:Text({ text = "Vanish", header = true, size = 13 })

tabDef:Checkbox({
    text = "Vanish",
    var = "rgc_vanish", default = true,
    tooltip = "THE ROGUE'S ICE BLOCK. It drops you out of combat entirely -- it "
        .. "ends the incoming damage rather than reducing it, and ends your "
        .. "damage too.\n\nLast-ditch, so its threshold sits well below "
        .. "Evasion's: Evasion is meant to win the fight, Vanish is meant to "
        .. "stop losing it. Fired only when Evasion has already been spent or "
        .. "cannot be, because a Vanish that could have been an Evasion has "
        .. "thrown away a kill.\n\nWhat happens next is the Stealth tab's "
        .. "business, and specifically 'Do not open a pull below this health' -- "
        .. "NOT 'Stay hidden after a Vanish', which this tooltip used to point "
        .. "at. Vanish drops you out of combat, so the tick after it lands is an "
        .. "out-of-combat tick and the in-combat hold is never reached; it was "
        .. "the health floor on the opener that was missing, and a Vanish at 12% "
        .. "was followed immediately by a fresh pull at 12%.\n\nLearned at "
        .. "level 22.",
})

tabDef:Slider({
    text = "Vanish below this health",
    var = "rgc_vanish_hp", min = 0, max = 50, step = 5, default = 12,
    percentage = true,
    tooltip = "Your health percentage. Set it to 0 to keep the spell bound but "
        .. "never used.\n\nKeep it well under the Evasion bar. If the two "
        .. "overlap you will vanish out of fights Evasion was about to save, and "
        .. "Vanish has the longer cooldown of the two.\n\nAn UNREADABLE health "
        .. "read does NOT fire it, same as Evasion.",
})

tabDef:Sep()
tabDef:Text({ text = "Sprint", header = true, size = 13 })

tabDef:Checkbox({
    text = "Sprint after a fleeing mob",
    var = "rgc_sprint", default = true,
    tooltip = "A mob that runs at low health takes your kill with it, and a "
        .. "rogue has no ranged finisher to stop it -- Sprint is the answer the "
        .. "class actually has.\n\nTHE TRIGGER IS NOT A HEALTH NUMBER. It is "
        .. "'the target is moving, and it is out of melee reach, and so are we' "
        .. "-- which is true of a fleeing mob and also of a caster kiting you, "
        .. "and is not true of anything you are successfully "
        .. "hitting.\n\nAn UNREADABLE range counts as IN reach, so a bad "
        .. "position read never burns the cooldown on a mob standing in front of "
        .. "you.\n\nLearned at level 10.",
})

return settings
