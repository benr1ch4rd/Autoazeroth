-- Fury Warrior (Forever) -- gui.lua
-- LOADS SECOND (after talents.lua and spells.lua, before actor.lua).
--
-- Every var declared here is read by actor.lua exactly once (inside readCfg), and
-- every setting actor.lua reads is declared here: tools/check_bijection.py holds
-- both directions. The default of each control is repeated as the fallback in
-- actor.lua (enabled -> true, enabledOff -> false, number(key, n)); keep them in step.
--
-- Source of the priorities: the Method WoW Forever Fury Warrior guide
-- (rotation-and-playstyle page, patch 1.60.1, updated 4 Nov 2026). Where this panel
-- goes beyond that page the tooltip says so.
--
-- Bot-wide switches (grey-mob targeting, no-pull, debug) are NOT here: they live in
-- Settings > Combat.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then return end

-- A settings window for a rotation that cannot run is noise in the panel.
local okClass, class = pcall(function()
    return C.player and C.player.class
end)
if okClass and type(class) == "string" and class ~= "WARRIOR" then return end

-- The string that KEYS THE SAVED SETTINGS: unique per bundle.
local ui, settings, cmd = AA.UI:New("Fury Warrior (Forever)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd


local tabBuild = ui:Tab("Build")
if AA.ClassicTalentView then AA.ClassicTalentView.AddTabFromNs(tabBuild, "WARRIOR", ns) end

local tab1 = ui:Tab("Rage")
tab1:Text({ text = "Rage budget", header = true, size = 14 })
tab1:Slider({ text = "Rage kept in reserve", var = "fur_rage_reserve", min = 0, max = 40, step = 5, default = 10, percentage = false,
    tooltip = "Rage the filler spells (Sunder, Heroic Strike, Cleave) will not touch. Bloodthirst, Whirlwind, Execute and Overpower ignore it." })
tab1:Slider({ text = "Rage generators when rage is at or below", var = "fur_rage_starved", min = 5, max = 50, step = 5, default = 25, percentage = false,
    tooltip = "Bloodrage is only pressed while the bar is this low." })
tab1:Checkbox({ text = "Bloodrage", var = "fur_bloodrage", default = true,
    tooltip = "Rage on demand, paid for in health over ten seconds." })
tab1:Slider({ text = "Bloodrage needs this much health", var = "fur_bloodrage_hp", min = 30, max = 90, step = 5, default = 60, percentage = true,
    tooltip = "An UNREADABLE health blocks Bloodrage: it fails closed because the price is your life total." })
tab1:Checkbox({ text = "Berserker Rage for rage", var = "fur_berserker_rage", default = true,
    tooltip = "Costs nothing; Improved Berserker Rage (taken in the Method build) turns it into rage. Berserker Stance only." })
tab1:Slider({ text = "Berserker Rage when rage is below", var = "fur_berserker_rage_below", min = 5, max = 60, step = 5, default = 30, percentage = false,
    tooltip = "Only pressed while the bar is this low." })
tab1:Text({ text = "Battle Shout", header = true, size = 14 })
tab1:Checkbox({ text = "Keep Battle Shout up", var = "fur_battle_shout", default = true,
    tooltip = "Method opens the Fury list with Battle Shout. Any rank, cast by anyone, counts as up." })
tab1:Slider({ text = "Re-apply Battle Shout with this many seconds left", var = "fur_battle_shout_window", min = 0, max = 30, step = 1, default = 5, percentage = false, valueType = "s",
    tooltip = "0 only re-applies once it has fallen off." })

local tab2 = ui:Tab("Priority")
tab2:Text({ text = "Method Fury priority", header = true, size = 14 })
tab2:Checkbox({ text = "Execute", var = "fur_execute", default = true,
    tooltip = "Method puts Execute straight after Battle Shout once the target is under 20 percent." })
tab2:Slider({ text = "Execute below target health", var = "fur_execute_hp", min = 5, max = 35, step = 5, default = 20, percentage = true,
    tooltip = "The spell itself only works under 20 percent." })
tab2:Checkbox({ text = "Bloodthirst", var = "fur_bloodthirst", default = true,
    tooltip = "Kept on cooldown. Dark until the talent is taken." })
tab2:Checkbox({ text = "Whirlwind", var = "fur_whirlwind", default = true,
    tooltip = "Kept on cooldown, one target or many. Berserker Stance." })
tab2:Checkbox({ text = "Overpower", var = "fur_overpower", default = true,
    tooltip = "Sits below Whirlwind. NOT DONE: Method also wants it ABOVE Bloodthirst when the proc is about to expire; the proc timer cannot be read, so there is one slot." })
tab2:Checkbox({ text = "Heroic Strike", var = "fur_heroic_strike", default = true,
    tooltip = "The rage dump, last in the list." })
tab2:Slider({ text = "Heroic Strike above this much rage", var = "fur_hs_rage", min = 30, max = 100, step = 5, default = 60, percentage = false,
    tooltip = "Method: above 60 rage." })

local tab3 = ui:Tab("Debuffs")
tab3:Text({ text = "Only when you are tasked with them", header = true, size = 14 })
tab3:Checkbox({ text = "Sunder Armor", var = "fur_sunder", default = false,
    tooltip = "Method: Sunder, Demoralizing Shout and Thunder Clap are Fury's utility, in that order of importance, and top priority when you are tasked with them. OFF by default: Protection usually owns them." })
tab3:Slider({ text = "Stop sundering at this many stacks", var = "fur_sunder_stacks", min = 1, max = 5, step = 1, default = 5, percentage = false,
    tooltip = "Five is the cap. At the cap it is only refreshed when the debuff is running out." })
tab3:Slider({ text = "Refresh Sunder inside this many seconds", var = "fur_sunder_window", min = 0, max = 15, step = 1, default = 5, percentage = false, valueType = "s",
    tooltip = "Applies once the stack cap is reached." })
tab3:Checkbox({ text = "Demoralizing Shout", var = "fur_demo_shout", default = false,
    tooltip = "Top priority when you are tasked with it. OFF by default." })
tab3:Slider({ text = "Refresh Demoralizing Shout inside this many seconds", var = "fur_demo_window", min = 0, max = 15, step = 1, default = 5, percentage = false, valueType = "s",
    tooltip = "Re-applied when less than this is left." })
tab3:Checkbox({ text = "Thunder Clap", var = "fur_thunder_clap", default = false,
    tooltip = "Top priority when you are tasked with it. OFF by default. Hits every enemy near you: see the AoE guard." })
tab3:Slider({ text = "Refresh Thunder Clap inside this many seconds", var = "fur_tclap_window", min = 0, max = 15, step = 1, default = 5, percentage = false, valueType = "s",
    tooltip = "Re-applied when less than this is left." })

local tab4 = ui:Tab("Cooldowns")
tab4:Text({ text = "Death Wish and Recklessness", header = true, size = 14 })
tab4:Checkbox({ text = "Death Wish", var = "fur_death_wish", default = true,
    tooltip = "Method highlights Death Wish for Fury's execute damage. Uses a talent spell id from the client talent data (12328); inert if it is not known. The guide page carries no further timing, so the windows below are this bundle's own." })
tab4:Slider({ text = "Death Wish on the pull above target health", var = "fur_dw_pull_hp", min = 50, max = 100, step = 5, default = 85, percentage = true,
    tooltip = "Pulled while the target is still above this. Set to 100 to only use it on a perfectly fresh target." })
tab4:Checkbox({ text = "Death Wish again in the execute phase", var = "fur_dw_execute", default = true,
    tooltip = "If it comes off cooldown while the target is low." })
tab4:Slider({ text = "Execute phase begins below", var = "fur_dw_execute_hp", min = 10, max = 50, step = 5, default = 35, percentage = true,
    tooltip = "Death Wish window for the execute phase." })
tab4:Slider({ text = "Skip the pull window when the target dies within", var = "fur_cd_min_ttd", min = 0, max = 60, step = 5, default = 20, percentage = false, valueType = "s",
    tooltip = "Do not pop a three minute cooldown on trash that is gone in seconds. An unknown time to die does not block it." })
tab4:Checkbox({ text = "Recklessness in the execute phase", var = "fur_recklessness", default = true,
    tooltip = "Berserker Stance, level 50. Used once the target is low." })
tab4:Slider({ text = "Recklessness below target health", var = "fur_reck_hp", min = 10, max = 50, step = 5, default = 25, percentage = true,
    tooltip = "Execute window for Recklessness." })

local tab5 = ui:Tab("Cleave")
tab5:Text({ text = "Packs", header = true, size = 14 })
tab5:Checkbox({ text = "Cleave instead of Heroic Strike", var = "fur_cleave", default = true,
    tooltip = "Method lists Heroic Strike / Cleave as one slot. Cleave is chosen when enough enemies are in reach." })
tab5:Slider({ text = "Cleave above this much rage", var = "fur_cleave_rage", min = 30, max = 100, step = 5, default = 60, percentage = false,
    tooltip = "Method: above 60 rage." })
tab5:Slider({ text = "Cleave from this many enemies", var = "fur_cleave_min_adds", min = 2, max = 8, step = 1, default = 2, percentage = false,
    tooltip = "Hostile units in melee reach." })
tab5:Slider({ text = "Count enemies within", var = "fur_aoe_range", min = 5, max = 20, step = 1, default = 8, percentage = false, valueType = "yd",
    tooltip = "Radius for every add count. An enemy whose distance cannot be read is NOT counted." })
tab5:Checkbox({ text = "Hold area abilities beside mobs that are not fighting you", var = "fur_aoe_safe", default = true,
    tooltip = "Whirlwind, Cleave, Thunder Clap and Demoralizing Shout reach every enemy in range, and whatever they touch joins the fight. With this on none of them is used while a living attackable mob that is not fighting you stands within 12 yards. If the rotation cannot tell it holds." })

local tab6 = ui:Tab("Stance")
tab6:Text({ text = "Stance and the Overpower dance", header = true, size = 14 })
tab6:Dropdown({ text = "Stance to keep", var = "fur_stance_home", default = "berserker",
    options = {
        { value = "berserker", label = "Berserker - Bloodthirst, Whirlwind, Pummel" },
        { value = "battle", label = "Battle - Overpower" },
        { value = "defensive", label = "Defensive" },
        { value = "auto", label = "Auto - leave me where I am" },
    },
    tooltip = "Fury lives in Berserker Stance. Auto never swaps." })
tab6:Checkbox({ text = "Dance to Battle for Overpower", var = "fur_dance", default = true,
    tooltip = "Method takes Improved Overpower to facilitate stance dancing. One COMMITTED visit: swap, cast, come home. It only starts when the client reports Overpower usable while you are still in Berserker. UNVERIFIED: whether that read is true in the wrong stance; if it is not, this never fires." })
tab6:Slider({ text = "Only dance with rage at or below", var = "fur_dance_rage", min = 5, max = 60, step = 5, default = 35, percentage = false,
    tooltip = "A swap throws away the rage above what Tactical Mastery keeps. UNVERIFIED on this build: how much that is." })
tab6:Slider({ text = "Minimum seconds between swaps", var = "fur_dance_gap", min = 1, max = 6, step = 1, default = 2, percentage = false, valueType = "s",
    tooltip = "Stops two swaps landing back to back. A visit that misses its Overpower blocks the next one for 15 seconds." })

local tab7 = ui:Tab("Utility")
tab7:Text({ text = "Gap closers", header = true, size = 14 })
tab7:Checkbox({ text = "Charge to open", var = "fur_charge", default = true,
    tooltip = "Out of combat only. Charge is Battle Stance, so the opener swaps there and the in-combat step brings you home." })
tab7:Slider({ text = "Charge from at least", var = "fur_charge_min_range", min = 8, max = 25, step = 1, default = 10, percentage = false, valueType = "yd",
    tooltip = "Closer than this you simply walk." })
tab7:Checkbox({ text = "Intercept", var = "fur_intercept", default = true,
    tooltip = "In combat, Berserker Stance, when the target is out of melee reach." })
tab7:Checkbox({ text = "Hold Charge and Intercept beside other mobs", var = "fur_charge_safe", default = true,
    tooltip = "They land where the target stands. With this on they are only used when the target stands alone; if that cannot be told they hold." })
tab7:Text({ text = "Interrupts and survival", header = true, size = 14 })
tab7:Checkbox({ text = "Interrupt with Pummel", var = "fur_interrupt", default = true,
    tooltip = "Berserker Stance, which is Fury's home." })
tab7:Checkbox({ text = "Hamstring a running target", var = "fur_hamstring", default = true,
    tooltip = "Lets the engine's runner-stop (Settings > Combat) use Hamstring. Off removes it from that list." })
tab7:Checkbox({ text = "Stop fleeing enemies", var = "fur_flee_stop", default = true,
    tooltip = "Hands a target that runs to the engine's flee-stop handler before it fetches its friends." })
tab7:Slider({ text = "Emergency health", var = "fur_panic_hp", min = 5, max = 60, step = 5, default = 25, percentage = true,
    tooltip = "Below this the panic button fires. An unreadable health never does." })
tab7:Checkbox({ text = "Intimidating Shout in an emergency", var = "fur_intimidating_shout", default = false,
    tooltip = "OFF by default: it makes the pack run through the next camp and back. Fury has no other defensive in Method's guide." })
