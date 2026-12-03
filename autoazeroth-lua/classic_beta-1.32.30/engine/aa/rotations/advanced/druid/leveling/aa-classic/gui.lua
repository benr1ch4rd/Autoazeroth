-- Druid Levelling (Classic) -- gui.lua
-- LOADS SECOND, between spells.lua and actor.lua. The settings window.
--
-- === EVERY VAR HERE IS READ BY actor.lua, AND VICE VERSA =================
--
-- Checked in both directions by tools/check_bijection.py. A settings box wired
-- to nothing is worse than a missing control: the user moves it, nothing
-- happens, and the rotation looks broken rather than unconfigured.
--
-- === THE FORM DROPDOWN IS THE WHOLE PANEL ================================
--
-- No other class has a setting that changes which spells are legal. Bear and
-- Cat block spellcasting outright, Moonkin blocks healing, Travel and Aquatic
-- block combat -- so "which form" decides whether the Balance tab or the Melee
-- tab is the rotation and the other is dead weight. It is a DROPDOWN for the
-- same reason the mage's armour is: the forms are mutually exclusive in the
-- game, and a row of checkboxes would let you tick two and then watch them
-- fight over the same GCD.
--
-- === WHAT THE GUIDE ACTUALLY SAYS, AND WHERE THIS GOES FURTHER ===========
--
-- Wowhead's Forever level-20 Balance overview is short and blunt: mana is the
-- real limit, pull one enemy at a time, and the rotation is Wrath -> Moonfire
-- -> Entangling Roots -> Wrath until it dies, healing yourself as needed. It
-- also says in as many words that druids without a mana racial should "skip
-- Improved Wrath, buy a good staff, dagger or mace, and level with a slower
-- melee style". That sentence is why the auto form band below exists: the
-- guide's own answer to running dry is to stop casting, and the only thing a
-- druid can do about that which the guide does not spell out is shift.
--
-- === WHAT IS DELIBERATELY NOT HERE =======================================
--
-- Grey-mob targeting. That lives in Settings -> Combat ("Never target grey
-- (tapped) mobs") because it is bot-wide policy, not a per-class preference.
-- aa/classic/framework.lua reads it through Classic.MayTarget, so this rotation
-- honours it without owning a control for it.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then return end

-- A settings window for a rotation that cannot run is noise in the panel.
local okClass, class = pcall(function()
    return C.player and C.player.class
end)
if okClass and type(class) == "string" and class ~= "DRUID" then return end

local ui, settings, cmd = AA.UI:New("Druid Levelling (Classic)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd

-- === FORMS ===============================================================

local tabForm = ui:Tab("Forms")

tabForm:Text({ text = "Which form do you fight in", header = true, size = 14 })

tabForm:Dropdown({
    text = "Combat form",
    var = "drc_form", default = "auto",
    options = {
        { value = "auto",    label = "Auto - caster until mana runs low" },
        { value = "caster",  label = "Caster - never shift to fight" },
        { value = "moonkin", label = "Moonkin (40) - caster, cannot heal" },
        { value = "bear",    label = "Bear (10) - melee, tanky" },
        { value = "cat",     label = "Cat (20) - melee, combo points" },
    },
    tooltip = "THE MOST IMPORTANT SETTING IN THIS BUNDLE. A form decides which "
        .. "spells are legal, so it decides which of the tabs below is the "
        .. "rotation and which is dead weight.\n\n"
        .. "CASTER is the guide's spec: Wrath, Moonfire, Entangling Roots. It "
        .. "is also the only form that can heal you, and the guide says mana is "
        .. "what limits you, not damage.\n\n"
        .. "BEAR and CAT cannot cast ANYTHING -- no heal, no root, no Moonfire. "
        .. "They are free damage when the mana bar is empty and a death "
        .. "sentence when your health is.\n\n"
        .. "MOONKIN can nuke but not heal, so the rotation still has to shift "
        .. "out of it to save you. It is level 40 and simply does nothing "
        .. "before that. Mark of the Wild and Thorns ARE cast in Moonkin -- the "
        .. "form forbids healing, not buffing.\n\n"
        .. "AUTO is caster while you can afford to cast and melee when you "
        .. "cannot, using the band below. Out of combat it always means caster, "
        .. "so buffs and drinking are never blocked by a form.\n\n"
        .. "WHAT AN EXPLICIT BEAR OR CAT GIVES UP OUT OF COMBAT: no buffs and no "
        .. "between-fights top-up heal, because both need a form that can cast "
        .. "and the rotation will not spend a shift each way to get one. It "
        .. "still shifts out below the emergency health threshold in combat, "
        .. "and out of combat too AS LONG AS 'Top up health out of combat' is "
        .. "ticked -- unticking that box gives up the out-of-combat panic shift "
        .. "with it. If you want to be buffed and topped up between pulls, use "
        .. "Auto or Caster.",
})
tabForm:Dropdown({
    text = "Melee form Auto shifts into",
    var = "drc_auto_melee_form", default = "bear",
    options = {
        { value = "bear", label = "Bear - survives the mistake" },
        { value = "cat",  label = "Cat - kills faster" },
    },
    tooltip = "Only read when the form above is Auto.\n\nBEAR is the levelling "
        .. "default because the reason you are in melee at all is that you ran "
        .. "out of mana, and that is the worst possible moment to be wearing "
        .. "leather with no heal available.\n\nCAT does more damage and dies "
        .. "faster. Falls back to whichever you have actually trained -- Cat is "
        .. "level 20 and Bear is 10.",
})
tabForm:DoubleSlider({
    text = "Auto form mana band",
    varMin = "drc_auto_mana_lo", varMax = "drc_auto_mana_hi",
    min = 0, max = 100, step = 5,
    defaultMin = 30, defaultMax = 70,
    percentage = true,
    tooltip = "Below the LOW thumb, Auto shifts to melee: there is not enough "
        .. "mana left to cast with, and autoattacking in a form beats standing "
        .. "still.\n\nAbove the HIGH thumb, Auto shifts back to caster.\n\n"
        .. "THE GAP BETWEEN THEM IS THE POINT. Inside the band the rotation has "
        .. "no opinion and leaves you where you are. One threshold instead of "
        .. "two would sit you exactly on it and shift every other tick, paying "
        .. "a GCD and a mana cost each time for nothing.\n\nMana that cannot be "
        .. "read counts as FULL, so an unreadable power bar leaves you casting "
        .. "rather than silently trapping you in bear.",
})
tabForm:Slider({
    text = "Minimum gap between shifts",
    var = "drc_shift_gap", min = 0, max = 10, step = 1, default = 3,
    percentage = false, valueType = "s",
    tooltip = "A hard floor on how often the rotation will shapeshift, whatever "
        .. "else it thinks.\n\nSHIFTING IS NOT FREE: it costs mana and a GCD, "
        .. "and casting the form you are already in cancels it. This is the "
        .. "backstop that turns a misread form into one wasted global instead "
        .. "of an infinite in-out loop. Set it to 0 only while debugging.\n\n"
        .. "IT DOES NOT DELAY THE PANIC SHIFT. Leaving a form because your "
        .. "health is below the emergency threshold ignores this gap entirely -- "
        .. "it used to obey it, which meant raising this to 10 to stop form churn "
        .. "could also hold a bear in a form that cannot heal for ten seconds.",
})
tabForm:Sep()
tabForm:Checkbox({
    text = "Travel Form while moving out of combat",
    var = "drc_travel_form", default = false,
    tooltip = "Level 30, and it BLOCKS COMBAT -- you cannot attack, cast or "
        .. "heal in it, and being caught in it is how a druid dies to a "
        .. "patrol.\n\nOFF BY DEFAULT because the bot's mover, not the "
        .. "rotation, is what knows whether the next thirty seconds are travel "
        .. "or a pull. Turn it on for long known-safe runs.\n\nOnly entered while "
        .. "you are actually moving, and dropped the moment you stop -- standing "
        .. "still in it would block your buffs and the between-fights heal for no "
        .. "speed at all.\n\nTRAVEL FORM ONLY. Aquatic Form is not driven by this "
        .. "rotation at all and this box does not govern it: it is left alone "
        .. "while you are swimming, whatever this is set to, because cancelling "
        .. "it underwater drowns you. It is only dropped once you are confirmed "
        .. "out of the water.",
})

-- === BALANCE =============================================================

local tabDmg = ui:Tab("Balance")

tabDmg:Text({ text = "Mana is the limit, not damage", header = true, size = 14 })

tabDmg:Slider({
    text = "Keep this much mana for healing",
    var = "drc_mana_floor", min = 0, max = 100, step = 5, default = 20,
    percentage = true,
    tooltip = "A RESERVE, not a rounding error. Every damage spell is gated on "
        .. "it; nothing below the line gets spent on a nuke.\n\nThe guide is "
        .. "explicit about why: 'You are the backup healer and your mana is "
        .. "limited. Keep enough in reserve for Rejuvenation and Regrowth "
        .. "rather than spending it all on damage.' A druid at 0% mana with a "
        .. "mob on them has no heal, no root and no escape.\n\nWith the form "
        .. "set to Auto this is also roughly where the rotation stops nuking "
        .. "and the band takes you to melee.",
})

tabDmg:Checkbox({
    text = "Wrath",
    var = "drc_wrath", default = true,
    tooltip = "The filler, and the guide's whole rotation after the opener. "
        .. "Costs about half what Starfire does per cast for 57.1% of the spell "
        .. "power, which is the trade that makes it the levelling nuke rather "
        .. "than the damage one.",
})
tabDmg:Checkbox({
    text = "Starfire as the opener",
    var = "drc_starfire", default = true,
    tooltip = "Level 20, 100% spell coefficient -- the hardest hit you have, "
        .. "and a long cast that you can only afford before anything reaches "
        .. "you.\n\nUSED AS AN OPENER ONLY, never mid-fight: standing still for "
        .. "three and a half seconds with a mob in melee is how a druid eats a "
        .. "whole rotation for one big number.",
})
tabDmg:Slider({
    text = "Starfire only above target health",
    var = "drc_starfire_hp", min = 50, max = 100, step = 5, default = 90,
    percentage = true,
    tooltip = "What 'the opener' means in practice. Above this the target has "
        .. "not been hit yet, so it is still at range and the long cast is "
        .. "safe.\n\nA target whose health cannot be read does NOT count as "
        .. "full -- an unreadable health here would turn the opener into a "
        .. "mid-fight cast, which is the expensive direction to be wrong in.",
})

tabDmg:Sep()
tabDmg:Text({ text = "Damage over time", header = true, size = 13 })

tabDmg:Checkbox({
    text = "Moonfire",
    var = "drc_moonfire", default = true,
    tooltip = "The guide's step two, and the only INSTANT damage a caster druid "
        .. "has. Expensive for its total damage, so it is worth a global on "
        .. "something that will live long enough to tick and a waste on "
        .. "anything else -- see the time-to-die slider.",
})
tabDmg:Checkbox({
    text = "Moonfire while moving",
    var = "drc_moonfire_moving", default = true,
    tooltip = "Moonfire is instant, so it is the only thing you can do at all "
        .. "while running -- every other nuke has a cast time and movement "
        .. "cancels it.\n\nWHAT THIS CHANGES is the time-to-die gate below: "
        .. "while moving it is ignored, because a dot on something that dies "
        .. "early still beats doing nothing for the length of a kite.\n\nIt does "
        .. "NOT clip a dot that is still ticking. Re-applying Moonfire every "
        .. "1.5 seconds would empty the bar in one kite, and mana is the thing "
        .. "that limits you.",
})
tabDmg:Checkbox({
    text = "Insect Swarm",
    var = "drc_insect_swarm", default = false,
    tooltip = "Level 20. OFF BY DEFAULT: it is a twelve-second dot that costs "
        .. "about a Wrath and does less than one, so against a mob that dies in "
        .. "four globals it is a straight loss. It only pays on something that "
        .. "lives, which is what the slider below decides.\n\nIts miss chance "
        .. "reduction is worth more in a group than solo.",
})
tabDmg:Slider({
    text = "Only apply dots to targets living at least",
    var = "drc_dot_min_ttd", min = 0, max = 30, step = 1, default = 6,
    percentage = false, valueType = "s",
    tooltip = "Applies to Moonfire, Insect Swarm, Rake, Rip and Lacerate -- "
        .. "every effect you pay for up front and collect later.\n\nA TIME TO "
        .. "DIE THAT CANNOT BE READ COUNTS AS LONG ENOUGH. Treating unknown as "
        .. "'dies immediately' would silently switch every dot in the bundle "
        .. "off and leave the panel claiming they were on.",
})

tabDmg:Sep()
tabDmg:Text({ text = "Debuffs and area damage", header = true, size = 13 })

tabDmg:Checkbox({
    text = "Faerie Fire",
    var = "drc_faerie_fire", default = true,
    tooltip = "Level 18 armour reduction. Costs a global and a little mana, and "
        .. "pays it back to PHYSICAL damage -- so it is worth far more to Bear "
        .. "and Cat than to Wrath, and nearly nothing to a pure caster.\n\nOnly "
        .. "applied once; the rotation checks the debuff across every rank "
        .. "rather than re-applying over someone else's.",
})
tabDmg:Checkbox({
    text = "Use area damage",
    var = "drc_aoe", default = true,
    tooltip = "The master switch for Hurricane (caster, level 40) and Swipe "
        .. "(bear, level 16).\n\nAoE ALSO PULLS EVERYTHING THAT HEARS IT, and "
        .. "the guide's first tip is 'pull one enemy at a time. Two targets "
        .. "will drain your mana faster than you can deal with them'. So this "
        .. "is gated hard on the count below rather than firing whenever two "
        .. "things are close.",
})
tabDmg:Slider({
    text = "Area damage from this many enemies",
    var = "drc_aoe_min_adds", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "How many hostiles must be close before AoE is worth a global. "
        .. "Also the count that Demoralizing Roar waits for -- both are "
        .. "'there are too many of these' decisions.",
})
tabDmg:Slider({
    text = "Count enemies within",
    var = "drc_aoe_range", min = 5, max = 20, step = 1, default = 10,
    percentage = false, valueType = "yd",
    tooltip = "The radius used for the AoE count, for Nature's Grasp, and for "
        .. "deciding that something has closed into melee on you.\n\nAn enemy "
        .. "whose distance cannot be read is NOT counted. That can only ever "
        .. "under-count -- it will never invent an enemy and fire Hurricane "
        .. "into thin air.\n\nFOR THE 'SOMETHING HAS CLOSED ON ME' QUESTION -- "
        .. "reactive Entangling Roots and Nature's Grasp -- a count that cannot "
        .. "be read at all falls back to your nameplates, and if THOSE cannot be "
        .. "read either the answer is yes. An unreadable object manager used to "
        .. "read as 'nothing is near me' and switch both spells off silently.",
})

-- === CONTROL =============================================================

local tabCtl = ui:Tab("Control")

tabCtl:Text({ text = "Keeping things off you", header = true, size = 14 })

tabCtl:Checkbox({
    text = "Entangling Roots",
    var = "drc_roots", default = true,
    tooltip = "Level 8, and the guide puts it in the MIDDLE of the rotation: "
        .. "'Cast Entangling Roots to hold the target at range. Cast Wrath "
        .. "until the target dies, recasting Entangling Roots if it breaks "
        .. "free.'\n\nIT BREAKS ON DAMAGE, so this is a kite and not crowd "
        .. "control -- you are buying a few seconds of free casting each time, "
        .. "not a sheep. Caster forms only; there is no version of this you can "
        .. "cast in Bear.",
})
tabCtl:Dropdown({
    text = "When to root",
    var = "drc_roots_mode", default = "pull",
    options = {
        { value = "pull", label = "When it reaches me - reactive" },
        { value = "open", label = "Immediately - the guide's order" },
    },
    tooltip = "REACTIVE roots only once the target is actually inside the melee "
        .. "radius above. That wastes no casts on something you were going to "
        .. "kill before it arrived, which is most things while levelling.\n\n"
        .. "IMMEDIATELY is the guide's literal step three, and it is the right "
        .. "answer when a mob out-damages you: the root goes up before the "
        .. "first Wrath lands, so you never take a swing at all.\n\nEither way "
        .. "the rotation keeps nuking the rooted target, which does break it. "
        .. "That is the guide's plan, not an oversight.",
})
tabCtl:Slider({
    text = "Do not root below target health",
    var = "drc_roots_min_hp", min = 0, max = 100, step = 5, default = 35,
    percentage = true,
    tooltip = "A root is a 1.5 second cast and real mana. Spending both on "
        .. "something that dies to the next Wrath is worse than taking one more "
        .. "melee swing.\n\nAn unreadable target health does not block the "
        .. "root: refusing on 'cannot tell' would silently disable the guide's "
        .. "own rotation step.",
})
tabCtl:Checkbox({
    text = "Nature's Grasp",
    var = "drc_natures_grasp", default = true,
    tooltip = "Level 10, INSTANT, and it roots the next thing that hits you "
        .. "rather than a thing you point at -- so it is the one piece of "
        .. "control that costs you no cast time when something is already in "
        .. "your face.\n\nCast only when something IS in your face; it has a "
        .. "cooldown and a charge, and burning it on an empty field means not "
        .. "having it when two things arrive.",
})

tabCtl:Sep()
tabCtl:Text({ text = "Bear form control", header = true, size = 13 })

tabCtl:Checkbox({
    text = "Bash a casting target",
    var = "drc_bash", default = true,
    tooltip = "Level 14, Bear only. Your only interrupt, and a stun on top. "
        .. "Costs rage the bear wanted for Maul, which is why it waits for an "
        .. "actual cast rather than opening with it.\n\nFires on anything the "
        .. "client says is interruptible, including when it cannot tell -- a "
        .. "levelling druid wants every cast stopped, and a wasted Bash is "
        .. "cheaper than a landed Frostbolt.",
})
tabCtl:Checkbox({
    text = "Growl off party members",
    var = "drc_growl", default = false,
    tooltip = "Bear taunt. OFF BY DEFAULT and that is not timidity: solo it "
        .. "does nothing at all, and in a group it pulls the mob off whoever is "
        .. "meant to have it. Turn it on when YOU are the tank.\n\nOnly ever "
        .. "fires on a mob that is hitting a party member and not you.",
})
tabCtl:Checkbox({
    text = "Feral Charge to close the gap",
    var = "drc_feral_charge", default = true,
    tooltip = "Level 20 on this build (its own spell id, not the vanilla one), "
        .. "Bear only. Closes 8 to 25 yards and roots for a moment.\n\nOnly "
        .. "used when the distance can actually be read. A charge aimed at a "
        .. "target whose position is unknown either fails or throws you "
        .. "somewhere you did not intend, and neither is worth guessing at.",
})

-- === HEALING =============================================================

local tabHeal = ui:Tab("Healing")

tabHeal:Text({ text = "Three heals, three different costs", header = true, size = 14 })

tabHeal:Checkbox({
    text = "Rejuvenation",
    var = "drc_rejuv", default = true,
    tooltip = "INSTANT, and the only heal you can use while moving -- so it is "
        .. "what keeps you alive while kiting. It heals over twelve seconds, "
        .. "which means it is worthless as an emergency button: at 10% health "
        .. "you do not have twelve seconds.\n\nHence the highest threshold of "
        .. "the three.",
})
tabHeal:Slider({
    text = "Rejuvenation below health",
    var = "drc_rejuv_hp", min = 0, max = 100, step = 5, default = 75,
    percentage = true,
    tooltip = "Deliberately high. A tick-over-time heal has to be started "
        .. "EARLY to have done anything by the time it matters.",
})
tabHeal:Checkbox({
    text = "Regrowth",
    var = "drc_regrowth", default = true,
    tooltip = "The middle heal: a fast direct chunk plus a long tail. Also the "
        .. "most expensive per point of healing you own, which is why it sits "
        .. "between the other two rather than being the default.",
})
tabHeal:Slider({
    text = "Regrowth below health",
    var = "drc_regrowth_hp", min = 0, max = 100, step = 5, default = 55,
    percentage = true,
    tooltip = "Where a dot-heal has stopped being enough but you can still "
        .. "afford to be picky about mana.",
})
tabHeal:Checkbox({
    text = "Healing Touch",
    var = "drc_healing_touch", default = true,
    tooltip = "The big, slow, mana-EFFICIENT one -- most health per point of "
        .. "mana of the three, and a cast long enough that a mob in melee will "
        .. "interrupt it repeatedly.\n\nSo it is the emergency heal in combat "
        .. "and the topping-off heal between fights, and it is the wrong answer "
        .. "at any point in between.",
})
tabHeal:Slider({
    text = "Healing Touch below health",
    var = "drc_healing_touch_hp", min = 0, max = 100, step = 5, default = 35,
    percentage = true,
    tooltip = "Low, because of the cast time. Above this the faster heals are "
        .. "better value; below it nothing else heals enough to matter.",
})

tabHeal:Sep()
tabHeal:Text({ text = "Between fights", header = true, size = 13 })

tabHeal:Checkbox({
    text = "Top up out of combat",
    var = "drc_heal_ooc", default = true,
    tooltip = "Heals you with Healing Touch while out of combat instead of "
        .. "waiting for the next pull to do it under pressure.\n\nThis SPENDS "
        .. "MANA YOU WOULD OTHERWISE REGENERATE while eating, which is a real "
        .. "trade and not a free one -- health and mana come back at the same "
        .. "time when you sit down, and the mana floor does not apply out of "
        .. "combat.",
})
tabHeal:Slider({
    text = "Top up below health",
    var = "drc_heal_ooc_hp", min = 0, max = 100, step = 5, default = 90,
    percentage = true,
    tooltip = "How full you want to be before the next pull. Set it low if you "
        .. "would rather drink and eat than convert mana into health.",
})

tabHeal:Sep()
tabHeal:Text({ text = "Emergencies", header = true, size = 13 })

tabHeal:Slider({
    text = "Emergency health",
    var = "drc_emergency_hp", min = 5, max = 60, step = 5, default = 30,
    percentage = true,
    tooltip = "One threshold, three readers: Barkskin, Frenzied Regeneration "
        .. "and the decision to shift OUT of a melee form to heal.\n\nIt is one "
        .. "slider because it is one question -- 'am I actually in trouble' -- "
        .. "and three that had to be kept in step with each other would drift "
        .. "and then contradict each other.",
})
tabHeal:Checkbox({
    text = "Leave Bear or Cat to heal",
    var = "drc_shift_to_heal", default = true,
    tooltip = "THE SINGLE MOST IMPORTANT SURVIVAL SETTING FOR A DRUID. You "
        .. "cannot cast anything in Bear or Cat, so a melee druid at low health "
        .. "has exactly one option: shift out, heal, and shift back.\n\nIT "
        .. "COSTS A GCD, THE SHIFT'S MANA, AND ALL YOUR RAGE. That is the price "
        .. "of not dying. Untick only if you would rather the rotation stayed in "
        .. "form and let you handle it by hand.\n\nAlso applies to Moonkin, "
        .. "which can nuke but not heal.\n\nWHILE YOU ARE UNDER THE EMERGENCY "
        .. "THRESHOLD THIS ALSO BLOCKS SHIFTING BACK IN. Otherwise Auto would "
        .. "see an empty mana bar, decide melee, and shift you straight back "
        .. "into the form you just fled -- paying the mana both ways, every "
        .. "few seconds, at the health where you can least afford it.",
})
tabHeal:Checkbox({
    text = "Frenzied Regeneration",
    var = "drc_frenzied_regen", default = true,
    tooltip = "Level 36, Bear only. CONVERTS RAGE INTO HEALTH, so it is the one "
        .. "heal that does not need you to leave the form -- and it does "
        .. "nothing at all with an empty rage bar, which is often exactly when "
        .. "you want it.\n\nTried before the shift-out, because staying in bear "
        .. "keeps the armour that got you this far.",
})
tabHeal:Checkbox({
    text = "Barkskin",
    var = "drc_barkskin", default = true,
    tooltip = "Level 44, and usable in EVERY form including Bear and Cat -- one "
        .. "of very few things that is. Reduces damage taken and stops you "
        .. "being pushed back while casting.\n\nCosts a GCD and nothing else, "
        .. "so at the emergency threshold it is close to free.",
})

-- === MELEE ===============================================================

local tabMelee = ui:Tab("Melee")

tabMelee:Text({ text = "The swing", header = true, size = 14 })

tabMelee:Checkbox({
    text = "Start melee auto attacks",
    var = "drc_auto_attack", default = true,
    tooltip = "Nothing else in this rotation starts one, and on a druid that is "
        .. "not a cosmetic gap.\n\nBEAR RAGE COMES ALMOST ENTIRELY FROM "
        .. "SWINGING, and Maul is gated on having rage -- so a bear that is not "
        .. "auto-attacking lands about one Maul per Enrage cooldown and stands "
        .. "still in between.\n\nIt also matters to the Auto form band, whose "
        .. "whole purpose is to turn an empty mana bar into melee damage, and to "
        .. "a Caster below the mana floor, who otherwise has no move left at "
        .. "all.\n\nCosts no global and no cast. Refused only when the target "
        .. "is CONFIRMED out of melee range -- a range the client will not tell "
        .. "us is not a refusal, because standing there doing nothing is worse "
        .. "than a wasted StartAttack -- and fired at most once every couple of "
        .. "seconds, since it STARTS the swing rather than restarting it. Untick "
        .. "it only if you are driving auto attack from somewhere else.",
})

tabMelee:Sep()
tabMelee:Text({ text = "Bear", header = true, size = 14 })

tabMelee:Checkbox({
    text = "Maul (or Mangle)",
    var = "drc_maul", default = true,
    tooltip = "The bear's entire damage rotation. Mangle is used instead from "
        .. "level 25 where this build has it -- same slot, strictly better, so "
        .. "it is picked automatically rather than being a second box you could "
        .. "get wrong.\n\nIf Mangle turns out to be cat-only on this client the "
        .. "client refuses it and Maul takes over; nothing stalls.",
})
tabMelee:Slider({
    text = "Maul above this much rage",
    var = "drc_maul_rage", min = 0, max = 100, step = 5, default = 15,
    percentage = false,
    tooltip = "A RESERVE, and it does double duty: below this the rotation "
        .. "considers itself rage-starved and uses Enrage instead.\n\nRaise it "
        .. "to keep rage banked for Bash and Frenzied Regeneration; drop it to "
        .. "0 to spend everything on damage and have nothing when a caster "
        .. "starts casting.\n\nRage that cannot be read counts as ENOUGH, so an "
        .. "unreadable power bar does not silently stop the bear attacking.",
})
tabMelee:Checkbox({
    text = "Swipe",
    var = "drc_swipe", default = true,
    tooltip = "Level 16 bear AoE, and it also needs 'Use area damage' on the "
        .. "Balance tab plus the enemy count there -- two switches because one "
        .. "of them is 'do I ever want AoE' and the other is 'do I want THIS "
        .. "AoE'.\n\nHits in front of you only, and costs rage Maul wanted.",
})
tabMelee:Checkbox({
    text = "Lacerate",
    var = "drc_lacerate", default = true,
    tooltip = "Level 42 on this build. A bleed, so it pays out over time and is "
        .. "gated on the same time-to-die slider as Moonfire -- spending rage on "
        .. "a bleed that never finishes ticking is a straight loss against "
        .. "Maul.",
})
tabMelee:Checkbox({
    text = "Demoralizing Roar",
    var = "drc_demo_roar", default = false,
    tooltip = "Reduces the melee damage of everything around you. OFF BY "
        .. "DEFAULT because against one mob the rage is worth more as a Maul, "
        .. "and its whole value is in the number of attackers -- so it waits "
        .. "for the enemy count on the Balance tab.",
})
tabMelee:Checkbox({
    text = "Enrage",
    var = "drc_enrage", default = true,
    tooltip = "Generates rage from nothing, and REDUCES YOUR ARMOUR while it "
        .. "lasts. That is a real cost in the form whose job is not dying, so it "
        .. "is only used while the rage bar is under the Maul threshold above -- "
        .. "the one moment the bear has nothing else to do with a global.",
})

tabMelee:Sep()
tabMelee:Text({ text = "Cat", header = true, size = 14 })

tabMelee:Checkbox({
    text = "Claw",
    var = "drc_claw", default = true,
    tooltip = "Level 20. The cat's combo point builder and its whole rotation "
        .. "otherwise. Front-facing, unlike Shred, which is why this and not "
        .. "Shred is what the bundle drives.",
})
tabMelee:Slider({
    text = "Build only above this much energy",
    var = "drc_cat_energy", min = 0, max = 100, step = 5, default = 30,
    percentage = false,
    tooltip = "Do not spend to empty: the next finisher then waits a full "
        .. "energy tick, which at low level is most of a global.\n\n30 rather "
        .. "than 45 because a levelling cat is energy-capped far more often "
        .. "than starved.\n\nEnergy that cannot be read counts as ENOUGH -- "
        .. "reading it as zero would look like a permanently starved cat and "
        .. "stop the builder for ever.",
})
tabMelee:Slider({
    text = "Spend combo points at",
    var = "drc_finish_cp", min = 1, max = 5, step = 1, default = 4,
    percentage = false,
    tooltip = "The threshold for Rip and Ferocious Bite. Five is optimal in a "
        .. "vacuum and levelling is not a vacuum -- a mob that dies in four "
        .. "globals never reaches five points, and the builder that got you "
        .. "there is wasted.\n\nCOMBO POINTS THAT CANNOT BE READ COUNT AS ZERO, "
        .. "the opposite of the energy rule above. An unknown that read high "
        .. "would fire finishers with nothing behind them, every tick; an "
        .. "unknown that reads low just keeps building, which still does "
        .. "damage.",
})
tabMelee:Checkbox({
    text = "Rip",
    var = "drc_rip", default = true,
    tooltip = "Level 20 finisher, and a BLEED -- it pays out over its duration, "
        .. "so it is gated on the dot time-to-die slider as well as on combo "
        .. "points. Ripping something that dies in two seconds throws the whole "
        .. "finisher away.",
})
tabMelee:Checkbox({
    text = "Ferocious Bite",
    var = "drc_ferocious_bite", default = true,
    tooltip = "Level 32. Immediate damage instead of Rip's tail, so it is what "
        .. "the points are for once Rip is already ticking -- or on anything "
        .. "too short-lived to bleed.\n\nEats all your leftover energy as well "
        .. "as the combo points.",
})
tabMelee:Checkbox({
    text = "Rake",
    var = "drc_rake", default = false,
    tooltip = "Level 24 bleed. OFF BY DEFAULT: it costs about a Claw and a half "
        .. "for damage spread over nine seconds and builds only one combo "
        .. "point, so while levelling it usually delays the finisher rather than "
        .. "adding to it. Worth turning on against anything that lives.",
})
tabMelee:Checkbox({
    text = "Tiger's Fury",
    var = "drc_tigers_fury", default = true,
    tooltip = "Trained at 24 on this build. Cheap flat damage on every attack "
        .. "for its duration, so it is nearly free value -- but it does cost "
        .. "energy that a Claw wanted, so it waits for the same energy floor as "
        .. "the builder.",
})
tabMelee:Checkbox({
    text = "Prowl out of combat",
    var = "drc_prowl", default = false,
    tooltip = "Level 20. OFF BY DEFAULT because it SLOWS YOU DOWN and this "
        .. "bundle has no opener that uses it -- there is no Pounce or Ravage "
        .. "logic here, so stealth buys you nothing but a slower walk between "
        .. "mobs.\n\nTurn it on if you are moving through something that will "
        .. "aggro you.",
})

-- === UTILITY =============================================================

local tabUtil = ui:Tab("Utility")

tabUtil:Text({ text = "Buffs", header = true, size = 14 })

tabUtil:Checkbox({
    text = "Mark of the Wild",
    var = "drc_motw", default = true,
    tooltip = "Kept up out of combat. Uses Gift of the Wild instead once you "
        .. "learn it at 50 -- same slot, group version.\n\nCHECKED ACROSS EVERY "
        .. "RANK, including ranks you cannot cast. A stranger's higher-rank Mark "
        .. "on you would otherwise read as missing for ever, and the server will "
        .. "not let your weaker one replace it, so the rotation would re-cast "
        .. "until you walked away from them.",
})
tabUtil:Checkbox({
    text = "Thorns",
    var = "drc_thorns", default = true,
    tooltip = "Damage to whatever melees you, kept up out of combat. Cheap, but "
        .. "it is mana, and mana is the thing the guide says limits you -- so "
        .. "untick it if you are drinking more than you are fighting.\n\nWORTH "
        .. "MOST IN BEAR, where things melee you on purpose -- but Bear and Cat "
        .. "cannot cast it, so it is applied from Caster or Moonkin before you "
        .. "shift. On Auto that happens on its own between pulls; with the form "
        .. "dropdown set to Bear or Cat it never does.",
})

tabUtil:Sep()
tabUtil:Text({ text = "Targeting and facing", header = true, size = 14 })

tabUtil:Checkbox({
    text = "Engage what attacks me or my party",
    var = "drc_auto_engage", default = true,
    tooltip = "Targets whatever is attacking you, then runs the normal priority "
        .. "on it.\n\nChecked BEFORE the combat gate on purpose: when a party "
        .. "member pulls you are not in combat yet, and that is exactly when a "
        .. "target should be picked.\n\nGrey (tapped) mobs are skipped according "
        .. "to Settings -> Combat, not this panel.",
})
tabUtil:Checkbox({
    text = "Defend party members too",
    var = "drc_engage_party", default = true,
    tooltip = "Include party1-4 when looking for something to engage. Untick to "
        .. "only respond to things attacking you personally.\n\nAlso what Growl "
        .. "reads to decide whose mob it is stealing.",
})
tabUtil:Slider({
    text = "Respect my target clear for",
    var = "drc_engage_respect_clear", min = 0, max = 20, step = 1, default = 5,
    percentage = false, valueType = "s",
    tooltip = "When YOU clear your target, the rotation stops re-acquiring for "
        .. "this long so you can run away. Without it, engaging puts the target "
        .. "straight back a tenth of a second after you press Escape.\n\nA "
        .. "target that vanishes because the mob DIED does not count -- a corpse "
        .. "stays selected, so the two are told apart.",
})
tabUtil:Checkbox({
    text = "Only turn me to face when I am attacked",
    var = "drc_face_when_attacked", default = true,
    tooltip = "The rotation normally turns your character to face a target "
        .. "before casting, because a cast at something behind you fails. With "
        .. "this on it only does that while something is actually attacking "
        .. "you.\n\nIF IT CANNOT TELL -- nameplates switched off, for instance "
        .. "-- it turns you anyway. Refusing on 'cannot tell' would stall the "
        .. "rotation with nothing on screen to explain why.",
})

return ui
