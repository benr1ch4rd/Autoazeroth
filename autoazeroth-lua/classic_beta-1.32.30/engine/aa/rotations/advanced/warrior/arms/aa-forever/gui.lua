-- Arms Warrior (Forever) -- gui.lua
-- LOADS SECOND (after talents.lua and spells.lua, before actor.lua).
--
-- Every var declared here is read by actor.lua exactly once (inside readCfg), and
-- every setting actor.lua reads is declared here: tools/check_bijection.py holds
-- both directions. The default of each control is repeated as the fallback in
-- actor.lua (enabled -> true, enabledOff -> false, number(key, n)); keep them in step.
--
-- Source of the priorities: the Method WoW Forever Arms Warrior guide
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
local ui, settings, cmd = AA.UI:New("Arms Warrior (Forever)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd


local tabBuild = ui:Tab("Build")
if AA.ClassicTalentView then AA.ClassicTalentView.AddTabFromNs(tabBuild, "WARRIOR", ns) end

local tab1 = ui:Tab("Rage")
tab1:Text({ text = "Rage budget", header = true, size = 14 })
tab1:Slider({ text = "Rage kept in reserve", var = "arm_rage_reserve", min = 0, max = 40, step = 5, default = 10, percentage = false,
    tooltip = "Rage the filler spells (Rend, Slam, Sunder, Heroic Strike) will not touch, so Mortal Strike and a reactive Overpower are never starved. Mortal Strike and Overpower themselves ignore it." })
tab1:Slider({ text = "Bloodrage when rage is at or below", var = "arm_rage_starved", min = 5, max = 50, step = 5, default = 25, percentage = false,
    tooltip = "Bloodrage is only pressed while the bar is this low. It is a rage generator, not a damage spell." })
tab1:Checkbox({ text = "Bloodrage", var = "arm_bloodrage", default = true,
    tooltip = "Rage on demand, paid for in health over ten seconds." })
tab1:Slider({ text = "Bloodrage needs this much health", var = "arm_bloodrage_hp", min = 30, max = 90, step = 5, default = 60, percentage = true,
    tooltip = "Bloodrage costs health and keeps taking it. An UNREADABLE health blocks it: this is the one gate that refuses on cannot-tell, because the price is your life total." })
tab1:Text({ text = "Battle Shout", header = true, size = 14 })
tab1:Checkbox({ text = "Keep Battle Shout up", var = "arm_battle_shout", default = true,
    tooltip = "Method opens every Arms priority list with Battle Shout. Any rank, cast by anyone, counts as up; an unreadable aura is left alone." })
tab1:Slider({ text = "Re-apply Battle Shout with this many seconds left", var = "arm_battle_shout_window", min = 0, max = 30, step = 1, default = 5, percentage = false, valueType = "s",
    tooltip = "0 only re-applies once it has fallen off. Only acts when the remaining time is readable." })

local tab2 = ui:Tab("Single target")
tab2:Text({ text = "Method single target priority", header = true, size = 14 })
tab2:Checkbox({ text = "Rend", var = "arm_rend", default = true,
    tooltip = "Method: keep Rend applied to your target. On Forever it scales with attack power." })
tab2:Slider({ text = "Refresh Rend inside this many seconds", var = "arm_rend_window", min = 0, max = 5, step = 0.5, default = 1.5, percentage = false, valueType = "s",
    tooltip = "How close to expiry the bleed is re-applied." })
tab2:Slider({ text = "Skip Rend when the target dies within", var = "arm_rend_min_ttd", min = 0, max = 20, step = 1, default = 6, percentage = false, valueType = "s",
    tooltip = "Do not start a bleed that cannot finish. 0 always rends. An unknown time to die does not block it." })
tab2:Slider({ text = "Skip Rend below target health", var = "arm_rend_min_hp", min = 0, max = 60, step = 5, default = 20, percentage = true,
    tooltip = "Do not start a bleed on something already dying. An unreadable health does not block it." })
tab2:Checkbox({ text = "Overpower", var = "arm_overpower", default = true,
    tooltip = "Bloodthrill makes Overpower castable and it has a 5 second cooldown, so Method says to use every proc at once: the proc does not stack. The client is asked to cast it and refuses when it is not up." })
tab2:Checkbox({ text = "Mortal Strike", var = "arm_mortal_strike", default = true,
    tooltip = "The capstone and the core of the rotation. Dark until the talent is taken." })
tab2:Checkbox({ text = "Slam", var = "arm_slam", default = true,
    tooltip = "Method ranks Slam directly under Mortal Strike." })
tab2:Checkbox({ text = "Only Slam with room before the next swing", var = "arm_slam_guard", default = true,
    tooltip = "Slam stops the swing timer while it casts. Refuses it when the next swing lands before the cast would finish (cast time read from the client). If the swing cannot be timed Slam is cast anyway." })
tab2:Checkbox({ text = "Heroic Strike", var = "arm_heroic_strike", default = true,
    tooltip = "The rage dump, last in the list. Not used on a pack when Cleave is on." })
tab2:Slider({ text = "Heroic Strike above this much rage", var = "arm_hs_rage", min = 30, max = 100, step = 5, default = 60, percentage = false,
    tooltip = "Method: above 60 rage." })
tab2:Checkbox({ text = "Execute", var = "arm_execute", default = true,
    tooltip = "NOT in Method's Arms list; added because the spell exists and eats every spare point of rage in the last 20 percent. Sits below Mortal Strike. Untick for the guide's exact list." })
tab2:Slider({ text = "Execute below target health", var = "arm_execute_hp", min = 5, max = 35, step = 5, default = 20, percentage = true,
    tooltip = "The spell itself only works under 20 percent." })

local tab3 = ui:Tab("Debuffs")
tab3:Text({ text = "Only when you are tasked with them", header = true, size = 14 })
tab3:Checkbox({ text = "Sunder Armor", var = "arm_sunder", default = false,
    tooltip = "Method: maintain Sunder Armor if tasked with it. OFF by default: a tank or another warrior usually owns it." })
tab3:Slider({ text = "Stop sundering at this many stacks", var = "arm_sunder_stacks", min = 1, max = 5, step = 1, default = 5, percentage = false,
    tooltip = "Five is the cap. At the cap it is only refreshed when the debuff is running out." })
tab3:Slider({ text = "Refresh Sunder inside this many seconds", var = "arm_sunder_window", min = 0, max = 15, step = 1, default = 5, percentage = false, valueType = "s",
    tooltip = "Applies once the stack cap is reached." })
tab3:Checkbox({ text = "Thunder Clap", var = "arm_thunder_clap", default = false,
    tooltip = "Method: if tasked with Demoralizing Shout and Thunder Clap, these take top priority. OFF by default. Hits every enemy near you: see the AoE guard." })
tab3:Slider({ text = "Refresh Thunder Clap inside this many seconds", var = "arm_tclap_window", min = 0, max = 15, step = 1, default = 5, percentage = false, valueType = "s",
    tooltip = "Re-applied when less than this is left. An unreadable timer is left alone." })
tab3:Checkbox({ text = "Demoralizing Shout", var = "arm_demo_shout", default = false,
    tooltip = "Same rule as Thunder Clap: top priority when you are tasked with it. OFF by default." })
tab3:Slider({ text = "Refresh Demoralizing Shout inside this many seconds", var = "arm_demo_window", min = 0, max = 15, step = 1, default = 5, percentage = false, valueType = "s",
    tooltip = "Re-applied when less than this is left." })

local tab4 = ui:Tab("Cleave")
tab4:Text({ text = "Method cleave priority", header = true, size = 14 })
tab4:Checkbox({ text = "Use the cleave priority on packs", var = "arm_cleave_mode", default = true,
    tooltip = "Method cleave list: Battle Shout, Rend on the primary, Sweeping Strikes, Overpower, Mortal Strike, Cleave above 60, Whirlwind, Slam. Off fights every pack as a single target." })
tab4:Slider({ text = "Cleave priority from this many enemies", var = "arm_cleave_min_adds", min = 2, max = 8, step = 1, default = 2, percentage = false,
    tooltip = "Hostile units in melee reach needed before the list changes." })
tab4:Slider({ text = "Count enemies within", var = "arm_aoe_range", min = 5, max = 20, step = 1, default = 8, percentage = false, valueType = "yd",
    tooltip = "Radius for every add count. An enemy whose distance cannot be read is NOT counted, so this can only under-count." })
tab4:Checkbox({ text = "Sweeping Strikes", var = "arm_sweeping", default = true,
    tooltip = "Five attacks that also hit a second target; line Mortal Strike and Overpower up inside the window (Method). Uses a talent spell id from the client talent data (12292)." })
tab4:Slider({ text = "Sweeping Strikes from this many enemies", var = "arm_sweeping_min_adds", min = 2, max = 5, step = 1, default = 2, percentage = false,
    tooltip = "Its own threshold so it can stay off for two mobs and on for three." })
tab4:Checkbox({ text = "Cleave", var = "arm_cleave", default = true,
    tooltip = "Replaces Heroic Strike on a pack." })
tab4:Slider({ text = "Cleave above this much rage", var = "arm_cleave_rage", min = 30, max = 100, step = 5, default = 60, percentage = false,
    tooltip = "Method: above 60 rage." })
tab4:Checkbox({ text = "Whirlwind", var = "arm_whirlwind", default = true,
    tooltip = "Berserker Stance only, so it needs the stance dance below." })
tab4:Checkbox({ text = "Hold area abilities beside mobs that are not fighting you", var = "arm_aoe_safe", default = true,
    tooltip = "Thunder Clap, Demoralizing Shout, Cleave, Sweeping Strikes and Whirlwind reach every enemy in range, and whatever they touch joins the fight. With this on none of them is used while a living attackable mob that is not fighting you stands within 12 yards. If the rotation cannot tell who is around it holds them too." })

local tab5 = ui:Tab("Stance")
tab5:Text({ text = "Stance and the Whirlwind dance", header = true, size = 14 })
tab5:Dropdown({ text = "Stance to keep", var = "arm_stance_home", default = "battle",
    options = {
        { value = "battle", label = "Battle - Rend, Overpower, Sweeping Strikes" },
        { value = "defensive", label = "Defensive" },
        { value = "berserker", label = "Berserker - Whirlwind, Pummel" },
        { value = "auto", label = "Auto - leave me where I am" },
    },
    tooltip = "Arms lives in Battle Stance. Auto never swaps and never spends the rage a swap costs." })
tab5:Checkbox({ text = "Dance to Berserker for Whirlwind", var = "arm_dance", default = true,
    tooltip = "Method: Whirlwind needs Berserker Stance, so be mindful of your rage income. One COMMITTED visit: swap, cast, come home. Never a swap per global." })
tab5:Slider({ text = "Only dance with rage at or below", var = "arm_dance_rage", min = 5, max = 60, step = 5, default = 35, percentage = false,
    tooltip = "A stance swap throws away the rage above what Tactical Mastery keeps. UNVERIFIED on this build: how much that is." })
tab5:Slider({ text = "Minimum seconds between swaps", var = "arm_dance_gap", min = 1, max = 6, step = 1, default = 2, percentage = false, valueType = "s",
    tooltip = "Stops two swaps landing back to back. A visit that fails to produce a Whirlwind also blocks the next one for 20 seconds." })

local tab6 = ui:Tab("Utility")
tab6:Text({ text = "Opener", header = true, size = 14 })
tab6:Checkbox({ text = "Charge to open", var = "arm_charge", default = true,
    tooltip = "Out of combat only, Battle Stance. Puts rage on the bar." })
tab6:Slider({ text = "Charge from at least", var = "arm_charge_min_range", min = 8, max = 25, step = 1, default = 10, percentage = false, valueType = "yd",
    tooltip = "Closer than this you simply walk." })
tab6:Checkbox({ text = "Hold Charge beside other mobs", var = "arm_charge_safe", default = true,
    tooltip = "Charge lands where the target stands. With this on it is only used when the target stands alone; if that cannot be told it holds." })
tab6:Text({ text = "Interrupts and survival", header = true, size = 14 })
tab6:Checkbox({ text = "Interrupt", var = "arm_interrupt", default = true,
    tooltip = "Pummel, which needs Berserker Stance: it fires during a Whirlwind visit and when you stand in Berserker by choice." })
tab6:Checkbox({ text = "Hamstring a running target", var = "arm_hamstring", default = true,
    tooltip = "Lets the engine's runner-stop (Settings > Combat) use Hamstring. Off removes it from that list." })
tab6:Checkbox({ text = "Stop fleeing enemies", var = "arm_flee_stop", default = true,
    tooltip = "Hands a target that runs to the engine's flee-stop handler before it fetches its friends." })
tab6:Slider({ text = "Emergency health", var = "arm_panic_hp", min = 5, max = 60, step = 5, default = 25, percentage = true,
    tooltip = "Below this the panic buttons fire. An unreadable health never does." })
tab6:Checkbox({ text = "Retaliation in an emergency", var = "arm_retaliation", default = true,
    tooltip = "Battle Stance, which is Arms' home." })
tab6:Checkbox({ text = "Intimidating Shout in an emergency", var = "arm_intimidating_shout", default = false,
    tooltip = "OFF by default: it makes the pack run through the next camp and back." })
