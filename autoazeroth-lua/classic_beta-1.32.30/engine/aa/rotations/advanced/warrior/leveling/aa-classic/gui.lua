-- Warrior Levelling (Classic) -- gui.lua
-- LOADS SECOND, between spells.lua and actor.lua. The settings window.
--
-- === EVERY VAR HERE IS READ BY actor.lua, AND VICE VERSA =================
--
-- Checked in both directions (tools/check_bijection.py). A settings box wired
-- to nothing is worse than a missing control: the user moves it, nothing
-- happens, and the rotation looks broken rather than unconfigured.
--
-- === WHY THIS PANEL IS MOSTLY RAGE NUMBERS ==============================
--
-- A mage panel is full of mana floors; a warrior panel is full of RAGE floors,
-- and for a harder reason. Mana refills while you stand still, so a mage floor
-- only decides how soon you sit down. Rage only arrives by hitting and being
-- hit, it decays out of combat, and every button competes for the SAME pool --
-- so a rage floor is not a comfort setting, it decides which abilities exist at
-- all. Spend the opener on Heroic Strike and Overpower never fires, Rend never
-- goes up, and Sunder never stacks. That is why nearly everything below has a
-- threshold instead of just a tick: the tick says "I want this", the threshold
-- says "not with the rage that Overpower needs".
--
-- Level 20 Arms guide (wowhead.com/forever, Shoop, 2026/09/26) makes the same
-- point in prose: "Heroic Strike is often overused, especially at low levels
-- when you have poor Rage generation", because it costs rage AND suppresses the
-- rage the next swing would have generated. Its default floor here is therefore
-- deliberately high.
--
-- === WHERE THE ONE-SLOT CHOICES ARE DROPDOWNS ============================
--
-- STANCE is a dropdown for the same reason the mage's armour is: the three
-- stances REPLACE each other, so three checkboxes would let you tick two and
-- then watch them fight -- except worse, because every swap costs the rage bar.
--
-- === WHAT IS DELIBERATELY NOT HERE =======================================
--
--   * Grey-mob targeting: bot-wide policy, Settings -> Combat, honoured through
--     Classic.MayTarget. Not a per-class preference.
--   * Taunt / Mocking Blow / Challenging Shout: pulling a mob off a party
--     member needs the nameplate attacker model the mage bundle carries, which
--     this bundle does not have yet. A toggle without that is a dead box.
--   * Shield Block: a pure tanking cooldown that needs a threat model.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then return end

-- A settings window for a rotation that cannot run is noise in the panel.
local okClass, class = pcall(function()
    return C.player and C.player.class
end)
if okClass and type(class) == "string" and class ~= "WARRIOR" then return end

-- The string that KEYS THE SAVED SETTINGS. Named once, because it is needed
-- twice: to declare the window, and to save a value the bundle changes itself.
local UI_NAME = "Warrior Levelling (Classic)"

local ui, settings, cmd = AA.UI:New(UI_NAME)
if not ui then return end

ns.settings = settings
ns.cmd = cmd

-- === SAVING A VALUE THE ROTATION CHANGED ITSELF ==========================
--
-- One caller: actor.lua's one-opener rule ("Charge" and "Pull with a ranged
-- weapon" can never both be on -- owner, 2026-10-09), which switches the loser
-- off. The LIVE write is the actor's, into the table above; this is the DISK
-- half, so the correction is still there after a reload.
--
-- AA.UI:Persist (aa/core/ui_declarative.lua) is the road the panel's own clicks
-- take to disk (aa/ui/rotation_settings.lua flushPending), with the same
-- namespace key -- so it round-trips through the declare path the same way.
-- Persist only, not AA.UI:Set: the live table is already written.
--
-- THIS DOES NOT REPAINT THE BOX. The panel has no change hook and keeps no
-- handle to a checkbox it has drawn; it reads the table when it draws a tab.
-- An engine without Persist is simply not asked.
ns.saveSetting = function(var, value)
    local U = AA.UI
    if type(U) ~= "table" or type(U.Persist) ~= "function" then return false end
    local ok, wrote = pcall(function() return AA.UI:Persist(UI_NAME, var, value) end)
    return ok and wrote and true or false
end

-- === DAMAGE ==============================================================

local tabDmg = ui:Tab("Damage")

tabDmg:Text({ text = "Rage budget", header = true, size = 14 })

tabDmg:Slider({
    text = "Rage kept in reserve",
    var = "war_rage_reserve", min = 0, max = 50, step = 5, default = 15,
    percentage = false,
    tooltip = "Rage the filler abilities will not touch, so there is always "
        .. "enough left for a reactive button.\n\nOverpower costs 5 and Revenge "
        .. "5: both are the best rage a levelling warrior can spend, and both "
        .. "appear without warning. Set this to 0 and the rotation will have "
        .. "spent the bar on Rend and Sunder by the time one lights up.",
})

tabDmg:Sep()
tabDmg:Text({ text = "Stance", header = true, size = 14 })

-- A DROPDOWN, NOT THREE TOGGLES: the stances replace each other.
tabDmg:Dropdown({
    text = "Stance to keep",
    var = "war_stance", default = "auto",
    options = {
        { value = "auto",       label = "Auto - leave me where I am" },
        { value = "battle",     label = "Battle - Charge, Overpower" },
        { value = "defensive",  label = "Defensive - Revenge, Shield Wall" },
        { value = "berserker",  label = "Berserker - Intercept, Whirlwind" },
    },
    tooltip = "CHANGING STANCE COSTS YOU THE RAGE BAR (all but what Tactical "
        .. "Mastery keeps), so this is a choice, not a rotation step.\n\nAuto "
        .. "means the rotation never swaps and never spends that rage -- "
        .. "Overpower and Revenge are still attempted and simply fail in the "
        .. "wrong stance, which is visible rather than silent.\n\nPicking one "
        .. "makes the rotation put you back in it, out of combat only unless you "
        .. "also tick the box below. Battle is the levelling answer; Berserker "
        .. "from 30 if you want Intercept and Whirlwind.",
})
tabDmg:Checkbox({
    text = "Correct stance in combat too",
    var = "war_stance_combat", default = false,
    tooltip = "OFF BY DEFAULT, because in combat this throws away the rage you "
        .. "are standing in.\n\nOnly worth it if you keep getting knocked into "
        .. "the wrong stance and would rather lose a bar of rage than lose the "
        .. "ability. An unreadable stance never provokes a swap in combat: "
        .. "guessing wrong costs the whole bar.",
})

tabDmg:Sep()
tabDmg:Text({ text = "Single target", header = true, size = 14 })

tabDmg:Checkbox({
    text = "Mortal Strike / Bloodthirst",
    var = "war_big_strike", default = true,
    tooltip = "The level 40 talent strike -- whichever of the two you took. "
        .. "Once trained it is the hardest 30 rage you can spend and sits near "
        .. "the top of the list.\n\nDark until level 40 and until the talent is "
        .. "actually taken: Spell:Known() asks the spellbook, so this box does "
        .. "nothing before then rather than misfiring.",
})
tabDmg:Checkbox({
    text = "Victory Rush",
    var = "war_victory_rush", default = true,
    tooltip = "Free healing after a kill -- 10 percent on Forever rather than "
        .. "the 20 other versions give, which the guide still calls a complete "
        .. "game changer for levelling. It costs no rage and it EXPIRES, so it "
        .. "is taken early in the list rather than saved.\n\nNeeds level 20 and "
        .. "the gloves rune that grants it; before that this box does nothing.",
})
tabDmg:Checkbox({
    text = "Overpower",
    var = "war_overpower", default = true,
    tooltip = "5 rage, cannot be dodged or blocked, and only lights up after "
        .. "the target dodges. The best button you own while levelling.\n\nBATTLE "
        .. "STANCE ONLY. Nothing here can read the proc -- the client is asked "
        .. "to cast it and refuses when it is not up -- so leaving this on costs "
        .. "nothing but a refused cast in the wrong stance.",
})
tabDmg:Checkbox({
    text = "Revenge",
    var = "war_revenge", default = true,
    tooltip = "5 rage for a hard hit, lights up after you block, dodge or "
        .. "parry.\n\nDEFENSIVE STANCE ONLY, so it never fires on a two-handed "
        .. "leveller in Battle Stance. Left on because it costs nothing to try "
        .. "and starts working the moment you tank a dungeon.",
})
tabDmg:Checkbox({
    text = "Execute",
    var = "war_execute", default = true,
    tooltip = "Dumps EVERY point of rage you hold into one finisher, so it is "
        .. "placed above the other rage spends once the target is low -- "
        .. "spending 15 on Heroic Strike first is 15 points of Execute thrown "
        .. "away.",
})
tabDmg:Slider({
    text = "Execute below target health",
    var = "war_execute_hp", min = 5, max = 35, step = 5, default = 20,
    percentage = true,
    tooltip = "The ability itself only works under 20 percent. Lowering this "
        .. "makes the rotation wait longer before emptying the bar; raising it "
        .. "above 20 just means the cast is refused until the mob catches up.",
})
tabDmg:Checkbox({
    text = "Rend",
    var = "war_rend", default = true,
    tooltip = "10 rage for damage spread over 21 seconds, and on Forever it "
        .. "hits harder than Vanilla and can crit -- the guide opens with it "
        .. "after Charge.\n\nThe catch is the 21 seconds: on a mob that dies in "
        .. "eight, most of that bleed never lands and the rage would have been "
        .. "better spent on a swing.",
})
tabDmg:Slider({
    text = "Skip Rend below target health",
    var = "war_rend_min_hp", min = 0, max = 60, step = 5, default = 25,
    percentage = true,
    tooltip = "Do not start a bleed on something already dying. 0 always "
        .. "rends.\n\nThis is the setting that stops the rotation paying 10 rage "
        .. "for two ticks on a mob at 15 percent.",
})
tabDmg:Checkbox({
    text = "Slam",
    var = "war_slam", default = true,
    tooltip = "The guide ranks Slam high, and its condition is the whole "
        .. "point: cast it JUST AFTER a swing, never just before one. Slam stops "
        .. "the swing timer while it casts, so on a slow two-hander a badly "
        .. "timed one trades a big white hit for a medium yellow one.",
})
tabDmg:Checkbox({
    text = "Only Slam with room before the next swing",
    var = "war_slam_swing_guard", default = true,
    tooltip = "Times your main-hand swing from the combat log and refuses Slam "
        .. "when the next swing lands before the cast would finish.\n\nIF THE "
        .. "SWING CANNOT BE TIMED -- combat log not running, attack speed "
        .. "unreadable -- Slam is cast anyway. Refusing on 'cannot tell' would "
        .. "silently delete the ability, and an occasional clipped swing is the "
        .. "cheaper mistake.",
})
tabDmg:Checkbox({
    text = "Sunder Armor",
    var = "war_sunder", default = true,
    tooltip = "15 rage per stack, and the guide's filler after Thunder Clap. "
        .. "Worth more the longer the fight and worth nothing on a mob that dies "
        .. "in two swings, which is why it sits below the burst abilities rather "
        .. "than above them.",
})
tabDmg:Slider({
    text = "Stop sundering at this many stacks",
    var = "war_sunder_stacks", min = 1, max = 5, step = 1, default = 5,
    percentage = false,
    tooltip = "Five is the cap. Lower it while levelling solo: stacks four and "
        .. "five cost 30 rage together and a levelling mob is usually dead "
        .. "before they pay for themselves.\n\nAn UNREADABLE stack count is "
        .. "treated as 'not capped yet', so an unreadable aura never silently "
        .. "stops the rotation sundering.",
})
tabDmg:Checkbox({
    text = "Heroic Strike",
    var = "war_heroic_strike", default = true,
    tooltip = "The rage dump. It is queued onto the next swing rather than "
        .. "cast, so with spare rage it is free damage -- but only with SPARE "
        .. "rage.\n\nThe guide is blunt about this: it is the most overused "
        .. "button at low level, because it costs rage and the swing it replaces "
        .. "generates none. Hence the floor below rather than a bare tick.",
})
tabDmg:Slider({
    text = "Heroic Strike above this much rage",
    var = "war_hs_rage", min = 15, max = 100, step = 5, default = 45,
    percentage = false,
    tooltip = "Rage floor for the dump, deliberately high. Below this the rage "
        .. "is reserved for Rend, Sunder, Overpower and Execute, all of which "
        .. "buy more than one queued swing does.\n\nDrop it toward 30 only once "
        .. "your gear generates rage faster than you can spend it.",
})

-- === AREA AND PACKS ======================================================

local tabAoE = ui:Tab("AoE")

tabAoE:Checkbox({
    text = "Hold area abilities beside mobs that are not fighting you",
    var = "war_aoe_safe", default = true,
    tooltip = "Thunder Clap, Demoralizing Shout, Cleave and Whirlwind hit "
        .. "every enemy in range, and whatever they touch joins the fight. "
        .. "With this on, none of them is used while a living, attackable mob "
        .. "that is not already fighting you stands within 12 yards.\n\nIf the "
        .. "rotation cannot tell who is around it, it holds them too.\n\nUntick "
        .. "it only where pulling extra mobs is the point.",
})
tabAoE:Sep()

tabAoE:Text({ text = "Thunder Clap", header = true, size = 14 })

tabAoE:Checkbox({
    text = "Thunder Clap",
    var = "war_thunder_clap", default = true,
    tooltip = "20 rage, hits everything in front of you and slows their attack "
        .. "speed -- 20 percent on Forever, double the Vanilla figure, which is "
        .. "why the guide ranks it above the fillers. A fifth of the incoming "
        .. "damage removed for the rest of the fight is the best mitigation a "
        .. "warrior has while levelling.\n\nBATTLE STANCE ONLY.",
})
tabAoE:Checkbox({
    text = "Thunder Clap on a single target too",
    var = "war_tclap_single", default = true,
    tooltip = "Keeps the slow up even on one mob, which is what the guide's "
        .. "single-target list does.\n\nOnly ever cast when the debuff is "
        .. "actually missing, so it is one cast per mob, not a tax on every "
        .. "global. Untick it if you would rather put those 20 rage into damage "
        .. "and let the mob swing at full speed.",
})

tabAoE:Sep()
tabAoE:Text({ text = "Packs", header = true, size = 14 })

tabAoE:Checkbox({
    text = "Use area abilities",
    var = "war_aoe", default = true,
    tooltip = "Cleave and Whirlwind on a real pack. Off means the rotation "
        .. "fights multiple mobs exactly as it fights one, which is slower but "
        .. "spends every point of rage on the mob that is actually dying.",
})
tabAoE:Slider({
    text = "Area abilities from this many enemies",
    var = "war_aoe_min_adds", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "How many hostiles must be in melee before the rotation stops "
        .. "single-targeting.\n\nTwo mobs is not a pack: Cleave costs 20 rage to "
        .. "hit a second target for a fraction of a swing, and on two mobs that "
        .. "rage kills the first one faster.",
})
tabAoE:Slider({
    text = "Count enemies within",
    var = "war_aoe_range", min = 5, max = 20, step = 1, default = 8,
    percentage = false, valueType = "yd",
    tooltip = "The radius used for every add count in this panel. 8 is melee "
        .. "reach -- widen it and the rotation starts cleaving for mobs it "
        .. "cannot actually hit.\n\nAn enemy whose distance cannot be read is "
        .. "NOT counted, so this can only ever under-count, never invent a mob "
        .. "and trigger a Whirlwind into thin air.",
})
tabAoE:Checkbox({
    text = "Cleave",
    var = "war_cleave", default = true,
    tooltip = "Heroic Strike that splits onto a second target, and it replaces "
        .. "the dump on a pack rather than adding to it. Shares the Heroic "
        .. "Strike rage floor, for the same reason: it is still the cheapest "
        .. "thing you can do with the rage and still the first thing to cut.",
})
tabAoE:Checkbox({
    text = "Whirlwind",
    var = "war_whirlwind", default = true,
    tooltip = "25 rage, hits up to four, ten second cooldown. Learned at 36 and "
        .. "BERSERKER STANCE ONLY -- in Battle Stance the cast is simply refused, "
        .. "so this box does nothing until you pick Berserker above.",
})
tabAoE:Checkbox({
    text = "Demoralizing Shout",
    var = "war_demo_shout", default = true,
    tooltip = "10 rage to cut the attack power of everything around you for 30 "
        .. "seconds. One cast, and it is mitigation rather than damage, which is "
        .. "why it is gated on a count below.\n\nOn a single mob those 10 rage "
        .. "buy more as a Rend.",
})
tabAoE:Slider({
    text = "Demoralizing Shout from this many enemies",
    var = "war_demo_min_adds", min = 1, max = 6, step = 1, default = 2,
    percentage = false,
    tooltip = "Set to 1 to shout on every pull -- worth it when you are "
        .. "fighting things your own level and losing health. Higher keeps the "
        .. "rage for damage.",
})

-- === UTILITY =============================================================

local tabUtil = ui:Tab("Utility")

tabUtil:Text({ text = "Shouts", header = true, size = 14 })

tabUtil:Checkbox({
    text = "Battle Shout",
    var = "war_battle_shout", default = true,
    tooltip = "Attack power for two minutes, and the only buff a warrior "
        .. "brings. Cast out of combat, where the 10 rage is rage you would "
        .. "have lost to decay anyway.\n\nANY RANK COUNTS, including one a "
        .. "stranger put on you: checking only your own rank is what made a "
        .. "tester's mage re-buff for ever under another mage's higher rank.",
})
tabUtil:Checkbox({
    text = "Refresh Battle Shout in combat",
    var = "war_battle_shout_combat", default = true,
    tooltip = "Re-applies it mid-fight when it falls off. Costs 10 rage at the "
        .. "worst possible moment, so it is placed below the reserve and will "
        .. "not fire while rage is tight.\n\nUntick it on a long fight where you "
        .. "would rather the shout lapse than lose an Overpower.",
})

tabUtil:Sep()
tabUtil:Text({ text = "Pulling", header = true, size = 14 })

-- Owner, 2026-10-09: "can we add a 'pull with ranged' toggle ... this would use
-- ranged spells / attacks to pull mobs (specially when we pick one mob out of a
-- pack and pull back to kill it)" -- and: "ranged pull for mele (such as
-- warrior) should be in the rotation settings!!!! not combat". So it is here.
-- The shot itself is the quest engine's to make (it is a walk as much as a
-- cast); actor.lua hands AA.PullControl the reader for this box.
tabUtil:Checkbox({
    text = "Pull with a ranged weapon",
    var = "war_pull_ranged", default = false,
    tooltip = "While questing, open on a mob from range instead of walking up "
        .. "to it: the bot stops just inside the shot's range, fires Shoot Bow, "
        .. "Shoot Gun, Shoot Crossbow or Throw ONCE, and lets the mob come to "
        .. "you. When the mob stands in a pack it is shot from clear ground "
        .. "and dragged out before the fight, instead of being walked up to.\n\n"
        .. "NEEDS a bow, gun, crossbow or thrown weapon in the ranged slot, and "
        .. "ammunition for it where the game asks for it. With nothing ranged "
        .. "to use -- or a shot the game says is not usable -- it pulls as "
        .. "before.\n\nONE OPENER, NOT TWO: the shot puts you in combat and "
        .. "Charge cannot be used there. "
        .. "Ticking this switches the Charge opener off, "
        .. "and ticking Charge switches this off -- the rotation enforces it, "
        .. "whichever you ticked last wins. The other box unticks itself a "
        .. "moment later.",
})

tabUtil:Sep()
tabUtil:Text({ text = "Closing the gap", header = true, size = 14 })

tabUtil:Checkbox({
    text = "Charge",
    var = "war_charge", default = true,
    tooltip = "The opener the guide leads with, and it solves the warrior's "
        .. "real problem: it GENERATES rage, so the fight starts with something "
        .. "to press instead of two free hits taken while you walk "
        .. "in.\n\nBATTLE STANCE, out of combat, at range only -- all three are "
        .. "the ability's own requirements, not ours.\n\nONE OPENER, NOT TWO: "
        .. "Ticking this switches the ranged pull off, "
        .. "and ticking the ranged pull switches this off -- the rotation "
        .. "enforces it, whichever you ticked last wins. The other box unticks "
        .. "itself a moment later. Intercept is not affected.",
})
tabUtil:Checkbox({
    text = "Never Charge into a pack",
    var = "war_charge_safe", default = true,
    tooltip = "Charge and Intercept put you where the TARGET is standing -- "
        .. "beside its friends and inside their aggro range, with no chance to "
        .. "pull it out first. With this on, a gap closer is only used on a mob "
        .. "that is standing alone.\n\nIf the rotation cannot tell who is around "
        .. "the target, it walks the last few yards instead.",
})
tabUtil:Slider({
    text = "Charge from at least",
    var = "war_charge_min_range", min = 8, max = 25, step = 1, default = 10,
    percentage = false, valueType = "yd",
    tooltip = "Charge needs 8 yards and refuses below it. Keeping this a little "
        .. "above the minimum stops the rotation burning the opener at the edge "
        .. "of its range for almost no rage.",
})
tabUtil:Checkbox({
    text = "Intercept",
    var = "war_intercept", default = true,
    tooltip = "The in-combat gap closer, and the answer to a caster kiting you "
        .. "or a runner you failed to hamstring. 10 rage plus a 30 second "
        .. "cooldown.\n\nLearned at 30 and BERSERKER STANCE ONLY, so it stays "
        .. "dark until you have both.",
})

tabUtil:Sep()
tabUtil:Text({ text = "Runners and casters", header = true, size = 14 })

tabUtil:Checkbox({
    text = "Hamstring",
    var = "war_hamstring", default = true,
    tooltip = "10 rage to stop a flee. A mob running at low health is the "
        .. "classic levelling disaster: it reaches the next camp and brings all "
        .. "of it back.\n\nGated on the DEBUFF, not a timer, so it is one cast "
        .. "rather than one per tick -- and an unreadable debuff counts as "
        .. "present, which can waste a runner but can never loop.",
})
tabUtil:Slider({
    text = "Hamstring below target health",
    var = "war_hamstring_hp", min = 10, max = 100, step = 5, default = 30,
    percentage = true,
    tooltip = "Only slow a MOVING target under this health, because that is "
        .. "when movement means fleeing.\n\nThe client cannot say which "
        .. "direction a mob is moving, so at 100 this fires at anything walking "
        .. "toward you as well. The health gate is what keeps it honest.",
})
tabUtil:Checkbox({
    text = "Interrupt casters",
    var = "war_interrupt", default = true,
    tooltip = "Shield Bash from 12, Pummel from 38 -- whichever you can "
        .. "actually use. A caster silenced is a caster not hitting you, and "
        .. "against a healer it is the fight.\n\nShield Bash wants a SHIELD "
        .. "equipped and Pummel wants Berserker Stance, so on a two-handed "
        .. "Battle Stance leveller this box may have nothing to fire. The shield "
        .. "check fails open: if the off hand cannot be read, the cast is tried "
        .. "and the client refuses it.",
})

tabUtil:Sep()
tabUtil:Text({ text = "Making rage", header = true, size = 14 })

tabUtil:Slider({
    text = "Count as rage-starved below",
    var = "war_rage_starved", min = 0, max = 40, step = 5, default = 20,
    percentage = false,
    tooltip = "The rage level at which the generators below are worth their "
        .. "cost. Above it there is something better to press.",
})
tabUtil:Checkbox({
    text = "Bloodrage",
    var = "war_bloodrage", default = true,
    tooltip = "Instant rage, PAID FOR IN HEALTH -- and it keeps taking health "
        .. "for ten seconds after.\n\nThat is a fine trade at the start of a "
        .. "fight and a bad one at the end of a losing one, which is why it has "
        .. "a health floor as well as a rage ceiling.",
})
tabUtil:Slider({
    text = "Only Bloodrage above health",
    var = "war_bloodrage_hp", min = 20, max = 100, step = 5, default = 50,
    percentage = true,
    tooltip = "Health floor for spending health on rage. Set it low and the "
        .. "rotation will happily finish you off for 20 rage.\n\nAn UNREADABLE "
        .. "health read blocks it -- this is the one gate in the file that "
        .. "refuses on 'cannot tell', because the cost is your own life total.",
})
tabUtil:Checkbox({
    text = "Berserker Rage",
    var = "war_berserker_rage", default = true,
    tooltip = "Free rage on use, no health cost, and immunity to fear and "
        .. "incapacitate while it lasts -- which is what makes it a get-out "
        .. "rather than just a generator.\n\nLearned at 32 and BERSERKER STANCE "
        .. "ONLY.",
})

-- === STAYING ALIVE =======================================================

local tabSurv = ui:Tab("Survival")

tabSurv:Text({ text = "Panic buttons", header = true, size = 14 })

tabSurv:Slider({
    text = "Panic below health",
    var = "war_panic_hp", min = 5, max = 60, step = 5, default = 25,
    percentage = true,
    tooltip = "The health at which the long cooldowns below come out.\n\nOne "
        .. "threshold for all of them on purpose: they are all answers to the "
        .. "same question -- this fight is going wrong -- and a warrior has no "
        .. "heal to ration between them. Raise it if you fight things above your "
        .. "level, lower it if you would rather keep the cooldown for the pull "
        .. "that really needs it.",
})
tabSurv:Checkbox({
    text = "Retaliation",
    var = "war_retaliation", default = true,
    tooltip = "Learned at 20. Free, instant, and for fifteen seconds it returns "
        .. "a full hit to everything that swings at you -- best exactly when the "
        .. "fight has gone wrong and there are several of them.\n\nFive minute "
        .. "cooldown and BATTLE STANCE only, so it is a once-per-fight button, "
        .. "not part of the rotation.",
})
tabSurv:Checkbox({
    text = "Shield Wall",
    var = "war_shield_wall", default = true,
    tooltip = "Learned at 28: 75 percent of incoming damage gone for ten "
        .. "seconds, and the single strongest thing a warrior can do about being "
        .. "about to die.\n\nWANTS A SHIELD and Defensive Stance, so it is dead "
        .. "weight on a two-handed leveller -- harmlessly so, since the cast is "
        .. "simply refused.",
})
tabSurv:Checkbox({
    text = "Intimidating Shout",
    var = "war_intimidating_shout", default = false,
    tooltip = "OFF BY DEFAULT, and not because it is weak. It makes the pack RUN "
        .. "-- through the next camp, aggroing it, and back to you with company. "
        .. "Fleeing mobs also cannot be hit, so it stops your own damage.\n\nIt "
        .. "is the right button when you intend to run away too, and the wrong "
        .. "one in every other case, which is a judgement no threshold can make "
        .. "for you.",
})

return ui
