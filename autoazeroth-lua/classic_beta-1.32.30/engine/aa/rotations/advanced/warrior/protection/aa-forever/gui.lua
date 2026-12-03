-- Protection Warrior (Forever) -- gui.lua
-- LOADS SECOND (after talents.lua and spells.lua, before actor.lua).
--
-- Every var declared here is read by actor.lua exactly once (inside readCfg), and
-- every setting actor.lua reads is declared here: tools/check_bijection.py holds
-- both directions. The default of each control is repeated as the fallback in
-- actor.lua (enabled -> true, enabledOff -> false, number(key, n)); keep them in step.
--
-- Source of the priorities: the Method WoW Forever Protection Warrior guide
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
local ui, settings, cmd = AA.UI:New("Protection Warrior (Forever)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd


local tabBuild = ui:Tab("Build")
if AA.ClassicTalentView then AA.ClassicTalentView.AddTabFromNs(tabBuild, "WARRIOR", ns) end

local tab1 = ui:Tab("Rage")
tab1:Text({ text = "Rage budget", header = true, size = 14 })
tab1:Slider({ text = "Rage kept in reserve", var = "prot_rage_reserve", min = 0, max = 40, step = 5, default = 0, percentage = false,
    tooltip = "Rage the filler spells (Sunder, Thunder Clap, Demoralizing Shout, Battle Shout) will not touch. Revenge, Shield Slam and Shield Block ignore it. 0 by default: a tank has no spare rage to hold back." })
tab1:Slider({ text = "Bloodrage when rage is at or below", var = "prot_rage_starved", min = 5, max = 60, step = 5, default = 30, percentage = false,
    tooltip = "In combat Bloodrage is only pressed while the bar is this low." })
tab1:Checkbox({ text = "Bloodrage in combat", var = "prot_bloodrage", default = true,
    tooltip = "Rage on demand, paid for in health over ten seconds." })
tab1:Slider({ text = "Bloodrage needs this much health", var = "prot_bloodrage_hp", min = 30, max = 90, step = 5, default = 60, percentage = true,
    tooltip = "An UNREADABLE health blocks Bloodrage: it fails closed because the price is your life total." })
tab1:Text({ text = "Before the pull", header = true, size = 14 })
tab1:Checkbox({ text = "Bloodrage before the pull", var = "prot_prepull_bloodrage", default = true,
    tooltip = "Method: at 10 seconds to go, cast Bloodrage. There is no pull timer to read, so this fires when you hold a live enemy target in range while out of combat." })
tab1:Checkbox({ text = "Battle Shout before the pull", var = "prot_prepull_shout", default = true,
    tooltip = "Method: go into the fight with your AP buff already applied. Skipped when a Battle Shout is already up." })
tab1:Slider({ text = "Pre-pull range", var = "prot_prepull_range", min = 10, max = 40, step = 5, default = 30, percentage = false, valueType = "yd",
    tooltip = "The target must be inside this range before the pre-pull buttons are pressed." })
tab1:Text({ text = "Battle Shout", header = true, size = 14 })
tab1:Checkbox({ text = "Keep Battle Shout up", var = "prot_battle_shout", default = true,
    tooltip = "In combat it is re-applied inside the window below (Method: less than 5 seconds remaining)." })
tab1:Slider({ text = "Re-apply Battle Shout with this many seconds left", var = "prot_battle_shout_window", min = 0, max = 30, step = 1, default = 5, percentage = false, valueType = "s",
    tooltip = "0 only re-applies once it has fallen off." })

local tab2 = ui:Tab("Priority")
tab2:Text({ text = "Method single target priority", header = true, size = 14 })
tab2:Checkbox({ text = "Shield Block", var = "prot_shield_block", default = true,
    tooltip = "Method: press it whenever it is up, it is off the global. Revenge lights up off a block." })
tab2:Slider({ text = "Shield Block needs this much rage", var = "prot_block_rage", min = 5, max = 40, step = 5, default = 10, percentage = false,
    tooltip = "Its cost, so the press is not wasted on a bar that cannot pay." })
tab2:Slider({ text = "Shield Block when health is at or below", var = "prot_block_hp", min = 10, max = 100, step = 5, default = 100, percentage = true,
    tooltip = "100 means always, as Method says. Lower it to save the rage when you are healthy." })
tab2:Checkbox({ text = "Revenge", var = "prot_revenge", default = true,
    tooltip = "Second in Method's list. Defensive Stance." })
tab2:Checkbox({ text = "Shield Slam", var = "prot_shield_slam", default = true,
    tooltip = "The capstone talent and the centre of the rotation. Dark until it is taken." })
tab2:Checkbox({ text = "Require a shield for shield spells", var = "prot_shield_check", default = true,
    tooltip = "Skips Shield Block, Shield Slam, Shield Wall and Shield Bash when a shield is positively NOT equipped. An unreadable off hand tries anyway." })
tab2:Checkbox({ text = "Sunder Armor", var = "prot_sunder", default = true,
    tooltip = "Method: Sunder when the target has fewer than 5 stacks or the debuff has under 5 seconds left, and again as the filler at step 8." })
tab2:Slider({ text = "Stop sundering at this many stacks", var = "prot_sunder_stacks", min = 1, max = 5, step = 1, default = 5, percentage = false,
    tooltip = "Five is the cap. At the cap it is refreshed when the debuff is running out, then used as filler." })
tab2:Slider({ text = "Refresh Sunder inside this many seconds", var = "prot_sunder_window", min = 0, max = 15, step = 1, default = 5, percentage = false, valueType = "s",
    tooltip = "Method: 5." })
tab2:Checkbox({ text = "Heroic Strike", var = "prot_heroic_strike", default = true,
    tooltip = "The rage dump, last in the list. Not used on a pack when Cleave is on." })
tab2:Slider({ text = "Heroic Strike above this much rage", var = "prot_hs_rage", min = 20, max = 100, step = 5, default = 40, percentage = false,
    tooltip = "Method: above 40 rage." })
tab2:Slider({ text = "No Heroic Strike below this much health", var = "prot_hs_min_hp", min = 0, max = 80, step = 5, default = 50, percentage = true,
    tooltip = "A hurt tank keeps the rage for Shield Block and Revenge. An unreadable health does not block it." })

local tab3 = ui:Tab("Debuffs")
tab3:Text({ text = "Thunder Clap and Demoralizing Shout", header = true, size = 14 })
tab3:Checkbox({ text = "Thunder Clap", var = "prot_thunder_clap", default = true,
    tooltip = "Method: Thunder Clap when the debuff has under 5 seconds left, and at the top of the AoE list." })
tab3:Checkbox({ text = "Thunder Clap on a single target", var = "prot_tclap_single", default = true,
    tooltip = "Method's single target list keeps the debuff up too. Untick to only use it on packs." })
tab3:Slider({ text = "Refresh Thunder Clap inside this many seconds", var = "prot_tclap_window", min = 0, max = 15, step = 1, default = 5, percentage = false, valueType = "s",
    tooltip = "Method: 5. An unreadable timer is left alone." })
tab3:Checkbox({ text = "Demoralizing Shout", var = "prot_demo_shout", default = true,
    tooltip = "Method: when the debuff has under 5 seconds left." })
tab3:Slider({ text = "Refresh Demoralizing Shout inside this many seconds", var = "prot_demo_window", min = 0, max = 15, step = 1, default = 5, percentage = false, valueType = "s",
    tooltip = "Method: 5." })
tab3:Text({ text = "Rend with a threat lead", header = true, size = 14 })
tab3:Checkbox({ text = "Rend when you hold threat", var = "prot_rend", default = false,
    tooltip = "Method: Rend does less threat per rage than Sunder but more damage, so it replaces the filler Sunder once you have a threat lead. Needs a DEFINITE 'tanking' read; an unreadable threat never triggers it. OFF by default." })
tab3:Slider({ text = "Refresh Rend inside this many seconds", var = "prot_rend_window", min = 0, max = 5, step = 0.5, default = 1.5, percentage = false, valueType = "s",
    tooltip = "How close to expiry the bleed is re-applied." })
tab3:Slider({ text = "Skip Rend when the target dies within", var = "prot_rend_min_ttd", min = 0, max = 30, step = 1, default = 10, percentage = false, valueType = "s",
    tooltip = "Do not start a bleed that cannot finish. An unknown time to die does not block it." })

local tab4 = ui:Tab("AoE")
tab4:Text({ text = "Method AoE priority", header = true, size = 14 })
tab4:Checkbox({ text = "Use the AoE priority on packs", var = "prot_aoe", default = true,
    tooltip = "AoE list: Shield Block, Thunder Clap, Revenge, Shield Slam, Sunder, Battle Shout, Demoralizing Shout, Cleave above 50 rage." })
tab4:Slider({ text = "AoE priority from this many enemies", var = "prot_aoe_min_adds", min = 2, max = 8, step = 1, default = 3, percentage = false,
    tooltip = "Hostile units in melee reach." })
tab4:Slider({ text = "Count enemies within", var = "prot_aoe_range", min = 5, max = 20, step = 1, default = 8, percentage = false, valueType = "yd",
    tooltip = "Radius for every add count. An enemy whose distance cannot be read is NOT counted." })
tab4:Checkbox({ text = "Cleave", var = "prot_cleave", default = true,
    tooltip = "Replaces Heroic Strike on a pack." })
tab4:Slider({ text = "Cleave above this much rage", var = "prot_cleave_rage", min = 20, max = 100, step = 5, default = 50, percentage = false,
    tooltip = "Method: above 50 rage." })
tab4:Checkbox({ text = "Hold area abilities beside mobs that are not fighting you", var = "prot_aoe_safe", default = true,
    tooltip = "Thunder Clap, Demoralizing Shout and Cleave reach every enemy in range, and whatever they touch joins the fight. With this on none of them is used while a living attackable mob that is not fighting you stands within 12 yards. A tank who pulls on purpose should untick it. If the rotation cannot tell it holds." })

local tab5 = ui:Tab("Defence")
tab5:Text({ text = "Threat", header = true, size = 14 })
tab5:Checkbox({ text = "Taunt", var = "prot_taunt", default = true,
    tooltip = "Taunts a target that is definitely not attacking you. The threat read is three-valued: an unreadable one never taunts." })
tab5:Checkbox({ text = "Only taunt in a group", var = "prot_taunt_group_only", default = true,
    tooltip = "Solo there is nobody to take the target from." })
tab5:Text({ text = "Cooldowns", header = true, size = 14 })
tab5:Checkbox({ text = "Shield Wall", var = "prot_shield_wall", default = true,
    tooltip = "Method: the main defensive. Improved Shield Wall brings it to a 4 minute cooldown." })
tab5:Slider({ text = "Shield Wall at or below", var = "prot_shield_wall_hp", min = 10, max = 70, step = 5, default = 35, percentage = true,
    tooltip = "An unreadable health never fires it." })
tab5:Checkbox({ text = "Last Stand", var = "prot_last_stand", default = true,
    tooltip = "Method: +30 percent health for 20 seconds on a 3 minute cooldown. Uses a talent spell id from the client talent data (12975)." })
tab5:Slider({ text = "Last Stand at or below", var = "prot_last_stand_hp", min = 10, max = 70, step = 5, default = 30, percentage = true,
    tooltip = "An unreadable health never fires it." })
tab5:Text({ text = "Stance", header = true, size = 14 })
tab5:Dropdown({ text = "Stance to keep", var = "prot_stance_home", default = "defensive",
    options = {
        { value = "defensive", label = "Defensive - Revenge, Shield Block, Shield Wall" },
        { value = "battle", label = "Battle" },
        { value = "berserker", label = "Berserker" },
        { value = "auto", label = "Auto - leave me where I am" },
    },
    tooltip = "Protection lives in Defensive Stance. Auto never swaps." })
tab5:Checkbox({ text = "Correct the stance in combat", var = "prot_stance_combat", default = true,
    tooltip = "ON for a tank: Defensive Stance is the job. Only acts on a DEFINITE wrong stance; an unreadable stance never provokes a swap in combat." })
tab5:Slider({ text = "Minimum seconds between stance swaps", var = "prot_stance_gap", min = 1, max = 6, step = 1, default = 2, percentage = false, valueType = "s",
    tooltip = "Stops two swaps landing back to back." })
tab5:Text({ text = "Interrupts", header = true, size = 14 })
tab5:Checkbox({ text = "Interrupt with Shield Bash", var = "prot_interrupt", default = true,
    tooltip = "Needs a shield; nothing in Defensive Stance can pummel." })
tab5:Slider({ text = "Shield Bash needs this much rage", var = "prot_shield_bash_rage", min = 5, max = 30, step = 5, default = 10, percentage = false,
    tooltip = "Its cost, so the press is not wasted." })
tab5:Checkbox({ text = "Stop fleeing enemies", var = "prot_flee_stop", default = true,
    tooltip = "Hands a target that runs to the engine's flee-stop handler before it fetches its friends." })
