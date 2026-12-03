-- Subtlety Rogue (Forever) -- gui.lua
--
-- Settings for the Method WoW Forever Subtlety Rogue guide. Every var is prefixed rfs_
-- and read exactly once by actor.lua (readCfg). The Build tab lists the talent builds
-- decoded from the guide; the full pick order lives in talents.lua.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then return end

-- A settings window for a rotation that cannot run is noise.
local okClass, class = pcall(function() return C.player and C.player.class end)
if okClass and type(class) == "string" and class ~= "ROGUE" then return end

-- The string that KEYS THE SAVED SETTINGS; unique per bundle.
local UI_NAME = "Subtlety Rogue (Forever)"
local ui, settings, cmd = AA.UI:New(UI_NAME)
if not ui then return end
ns.settings = settings
ns.cmd = cmd

-- === BUILD (talents) ====================================================
local tabBuild = ui:Tab("Build")
if AA.ClassicTalentView then AA.ClassicTalentView.AddTabFromNs(tabBuild, "ROGUE", ns) end
tabBuild:Text({ text = "Subtlety Rogue - WoW Forever (Method guide, patch 1.60.1)", header = true, size = 14 })
tabBuild:Text({ text = "Recommended talent builds (51 points, levels 10-60). Pick order is in talents.lua.", size = 11 })
tabBuild:Text({ text = "Assa Hemorrhage (16/5/30)", header = true, size = 12 })
tabBuild:Text({ text = "100% Hemorrhage uptime, constant Garrote (Blood Splatter), Rupture then Eviscerate. Default.", size = 11 })
tabBuild:Text({ text = "Tri-Spec Eviscerate (11/19/21)", header = true, size = 12 })
tabBuild:Text({ text = "Away from bleeds: Backstab, Ambush and Eviscerate are buffed (Improved Ambush, Opportunity).", size = 11 })
tabBuild:Text({ text = "Death Mark (16/4/31)", header = true, size = 12 })
tabBuild:Text({ text = "Burst: Garrote + Rupture up, 5 point Death Mark, Vanish -> Ambush, Cold Blood -> Eviscerate.", size = 11 })

-- === DAMAGE ====================================================
local tabDmg = ui:Tab("Damage")
tabDmg:Checkbox({ text = "Maintain Slice and Dice", var = "rfs_snd", default = true,
    tooltip = "Method: aim for 100% uptime of Slice and Dice. Off leaves it to you." })
tabDmg:Slider({ text = "Slice and Dice at this many combo points", var = "rfs_snd_min_cp", min = 1, max = 5, step = 1, default = 1,
    percentage = false,
    tooltip = "Combo points needed to (re)cast Slice and Dice. Method's Combat line casts it at 5; Assassination and Subtlety just maintain it. Raise it for longer buffs, lower it for uptime." })
tabDmg:Slider({ text = "Skip Slice and Dice if target dies within (s)", var = "rfs_snd_min_ttd", min = 0, max = 30, step = 1, default = 6,
    percentage = false,
    tooltip = "Not worth the points on something about to die. An unreadable time-to-die counts as long enough." })
tabDmg:Slider({ text = "Refresh Slice and Dice below (s)", var = "rfs_snd_refresh", min = 0.5, max = 8, step = 0.5, default = 2.0,
    percentage = false,
    tooltip = "Recast when the buff has less than this left. A buff that cannot be read is left alone, never recast blind." })
tabDmg:Slider({ text = "Eviscerate at this many combo points", var = "rfs_finish_cp", min = 1, max = 5, step = 1, default = 5,
    percentage = false,
    tooltip = "Method spends at 5 combo points. Never lower this to chase energy; a wasted point is a wasted GCD." })
tabDmg:Slider({ text = "Eviscerate at this many when the target is dying", var = "rfs_finish_cp_low", min = 1, max = 5, step = 1, default = 1,
    percentage = false,
    tooltip = "Dump points early on a target that will not live to see another builder." })
tabDmg:Slider({ text = "Target counts as dying within (s)", var = "rfs_low_ttd", min = 1, max = 15, step = 1, default = 4,
    percentage = false,
    tooltip = "Time-to-die at or under this switches to the low combo-point finisher." })
tabDmg:Checkbox({ text = "Expose Armor at 5 combo points", var = "rfs_expose", default = true,
    tooltip = "Method asks for Expose Armor at 5 combo points unless a warrior is already applying Sunder Armor." })
tabDmg:Slider({ text = "Expose Armor at this many combo points", var = "rfs_expose_cp", min = 1, max = 5, step = 1, default = 5,
    percentage = false,
    tooltip = "Combo points needed for Expose Armor." })
tabDmg:Slider({ text = "Skip Expose Armor if target dies within (s)", var = "rfs_expose_min_ttd", min = 0, max = 60, step = 5, default = 20,
    percentage = false,
    tooltip = "Expose Armor lasts 30 s, so it only repays itself on something that lives." })
tabDmg:Slider({ text = "Refresh Expose Armor below (s)", var = "rfs_expose_refresh", min = 0.5, max = 10, step = 0.5, default = 3.0,
    percentage = false,
    tooltip = "Recast inside this window. Rank-aware: any rank of the debuff counts." })
tabDmg:Checkbox({ text = "Skip Expose Armor when Sunder Armor is on the target", var = "rfs_expose_skip_sunder", default = true,
    tooltip = "Method: with a warrior already using Sunder Armor you do not need Expose Armor. An unreadable debuff counts as present." })
tabDmg:Checkbox({ text = "Use Shank", var = "rfs_shank", default = true,
    tooltip = "Shank restores energy. Method: keep it on cooldown. Bound by id and gated on Known(), so it is inert if you do not have it." })
tabDmg:Slider({ text = "Shank only at or below this energy", var = "rfs_shank_max_energy", min = 30, max = 100, step = 5, default = 80,
    percentage = false,
    tooltip = "Shank refunds 15 energy; above 85 it would overcap. An unreadable energy counts as low enough." })
tabDmg:Checkbox({ text = "Cold Blood before Eviscerate", var = "rfs_cold_blood", default = true,
    tooltip = "Cold Blood into the finisher (Method uses it inside the Death Mark window). Talent spell; gated on Known()." })
tabDmg:Slider({ text = "Cold Blood only if target lives (s)", var = "rfs_cold_blood_min_ttd", min = 0, max = 30, step = 1, default = 8,
    percentage = false,
    tooltip = "Do not burn a 3 minute cooldown on a dying target." })
tabDmg:Dropdown({ text = "Subtlety build", var = "rfs_build", default = "auto",
    options = { { value = "auto", label = "Auto" }, { value = "assa", label = "Assa Hemorrhage" }, { value = "trispec", label = "Tri-Spec Eviscerate" }, { value = "deathmark", label = "Death Mark" } },
    tooltip = "Auto = Death Mark if you have it, else Assa Hemorrhage if you have Hemorrhage, else Tri-Spec. Matches the three Method builds." })
tabDmg:Checkbox({ text = "Use Rupture", var = "rfs_rupture", default = true,
    tooltip = "Method: spend 3+ combo points on Rupture when you will not lose Slice and Dice (Assa Hemorrhage and Death Mark builds)." })
tabDmg:Slider({ text = "Rupture at this many combo points", var = "rfs_rupture_cp", min = 1, max = 5, step = 1, default = 3,
    percentage = false,
    tooltip = "Method: 3 or more." })
tabDmg:Slider({ text = "Rupture only if target lives (s)", var = "rfs_rupture_min_ttd", min = 0, max = 40, step = 1, default = 12,
    percentage = false,
    tooltip = "Rupture is a damage-over-time; skip on dying targets." })
tabDmg:Slider({ text = "Rupture only if Slice and Dice has more than (s)", var = "rfs_snd_guard", min = 1, max = 12, step = 0.5, default = 5.0,
    percentage = false,
    tooltip = "Method: if you will not lose Slice and Dice. Spending points on Rupture must not let it drop." })
tabDmg:Checkbox({ text = "Ghostly Strike on cooldown", var = "rfs_ghostly_strike", default = true,
    tooltip = "Method pairs Vanish and Ghostly Strike with Garrote/Ambush. Cast ahead of a re-applied opener and otherwise on cooldown." })
tabDmg:Checkbox({ text = "Use Death Mark", var = "rfs_deathmark", default = true,
    tooltip = "Death Mark build only. Talent spell (id 1316709, single-sourced from Method's talent data); gated on Known()." })
tabDmg:Slider({ text = "Death Mark only if target lives (s)", var = "rfs_dm_min_ttd", min = 0, max = 40, step = 1, default = 12,
    percentage = false,
    tooltip = "Burst window; save it for a target that lasts." })
tabDmg:Checkbox({ text = "Death Mark needs Garrote and Rupture up", var = "rfs_dm_require_bleeds", default = true,
    tooltip = "Method: Active Garrote, Active Rupture, 5 combo point Death Mark." })
tabDmg:Checkbox({ text = "Vanish into Ambush inside Death Mark", var = "rfs_dm_vanish", default = true,
    tooltip = "Method: Vanish -> Ambush during the window." })
tabDmg:Slider({ text = "Cold Blood Eviscerate when Death Mark has this left (s)", var = "rfs_dm_finish_secs", min = 0.5, max = 5, step = 0.5, default = 2.0,
    percentage = false,
    tooltip = "Method: Cold Blood -> Eviscerate before Death Mark ends. The window is timed from our own cast." })

-- === STEALTH ====================================================
local tabStealth = ui:Tab("Stealth")
tabStealth:Checkbox({ text = "Stealth before a pull", var = "rfs_stealth", default = true,
    tooltip = "Enter Stealth out of combat when an enemy is selected and within the range below (Method: Enter Stealth pre-pull)." })
tabStealth:Slider({ text = "Stealth when the enemy is within (yd)", var = "rfs_stealth_range", min = 10, max = 60, step = 5, default = 30,
    percentage = false,
    tooltip = "Stealth slows you, so it is only entered this close. An unreadable distance does not stealth." })
tabStealth:Slider({ text = "Do not open from Stealth below this health %", var = "rfs_reengage_hp", min = 0, max = 90, step = 5, default = 35,
    percentage = false,
    tooltip = "After a Vanish at low health the rotation stays hidden instead of pulling the mob again. 0 disables the gate." })
tabStealth:Slider({ text = "Count me as behind outside this front arc (deg)", var = "rfs_behind_cone", min = 90, max = 270, step = 10, default = 180,
    percentage = false,
    tooltip = "Degrees of the TARGET's front arc. Garrote and Ambush are only tried when you are not inside it; an unreadable angle never blocks a cast." })
tabStealth:Checkbox({ text = "Require being behind for Garrote", var = "rfs_garrote_behind", default = true,
    tooltip = "Skip Garrote when the target is plainly facing you. Unreadable angle tries anyway." })
tabStealth:Slider({ text = "Only Garrote if target lives at least (s)", var = "rfs_garrote_min_ttd", min = 0, max = 40, step = 1, default = 12,
    percentage = false,
    tooltip = "Method: Garrote should be used if the target will survive the entire duration (18 s)." })
tabStealth:Checkbox({ text = "Vanish to re-open (Garrote / Ambush)", var = "rfs_garrote_vanish", default = true,
    tooltip = "Method: Vanish and Ghostly Strike are used to cast Garrote (Assa Hemorrhage, Death Mark) or Ambush (Tri-Spec). Garrote is only re-opened when CONFIRMED absent." })
tabStealth:Slider({ text = "Vanish for Garrote at or above energy", var = "rfs_vanish_energy", min = 30, max = 100, step = 5, default = 60,
    percentage = false,
    tooltip = "Garrote is not free; do not Vanish into a stealth opener you cannot afford." })
tabStealth:Slider({ text = "Vanish for Garrote only if target lives (s)", var = "rfs_garrote_vanish_min_ttd", min = 5, max = 60, step = 5, default = 20,
    percentage = false,
    tooltip = "Vanish is a long cooldown; spend it on a target that will repay it." })
tabStealth:Checkbox({ text = "Premeditation before an opener", var = "rfs_premeditation", default = true,
    tooltip = "Cast from Stealth ahead of Garrote/Ambush. Talent spell; gated on Known()." })
tabStealth:Dropdown({ text = "Open from Stealth with", var = "rfs_opener", default = "auto",
    options = { { value = "auto", label = "Auto" }, { value = "garrote", label = "Garrote" }, { value = "ambush", label = "Ambush" }, { value = "cheapshot", label = "Cheap Shot" }, { value = "none", label = "None" } },
    tooltip = "Auto = Ambush for the Tri-Spec build, Garrote otherwise; falls back to Cheap Shot." })

-- === DEFENSIVE ====================================================
local tabDef = ui:Tab("Defensive")
tabDef:Checkbox({ text = "Use Evasion", var = "rfs_evasion", default = true,
    tooltip = "Method: Evasion mitigates damage on large pulls or when you pull threat." })
tabDef:Slider({ text = "Evasion below health %", var = "rfs_evasion_hp", min = 10, max = 80, step = 5, default = 35,
    percentage = false,
    tooltip = "Fires when health drops under this. Unreadable health never fires it." })
tabDef:Checkbox({ text = "Evasion on a pack", var = "rfs_evasion_pack", default = true,
    tooltip = "Also fire Evasion when enough enemies are on you, whatever the health." })
tabDef:Slider({ text = "Pack size for Evasion", var = "rfs_evasion_attackers", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "Attackers on you at which Evasion goes out. Unreadable count never counts as a pack." })
tabDef:Checkbox({ text = "Vanish as a last resort", var = "rfs_vanish_escape", default = true,
    tooltip = "Ends incoming damage rather than reducing it. Only reached when Evasion did not go out." })
tabDef:Slider({ text = "Vanish escape below health %", var = "rfs_vanish_hp", min = 5, max = 40, step = 1, default = 12,
    percentage = false,
    tooltip = "Well under the Evasion floor on purpose." })
tabDef:Checkbox({ text = "Interrupt with Kick", var = "rfs_kick", default = true,
    tooltip = "Kicks any interruptible cast or channel. An unreadable flag counts as interruptible." })
tabDef:Slider({ text = "Kick when the cast has less than this left (s)", var = "rfs_kick_at", min = 0, max = 2, step = 0.1, default = 0.4,
    percentage = false,
    tooltip = "0 kicks as soon as a cast is seen." })
tabDef:Checkbox({ text = "Gouge as a backup interrupt", var = "rfs_gouge_backup", default = false,
    tooltip = "Only when Kick cannot fire. Gouge breaks on damage and stops your attacks, so it ships off." })
tabDef:Checkbox({ text = "Kidney Shot as a backup interrupt", var = "rfs_kidney_backup", default = false,
    tooltip = "Spends combo points; only when Kick cannot fire." })
tabDef:Slider({ text = "Kidney Shot needs this many combo points", var = "rfs_kidney_cp", min = 1, max = 5, step = 1, default = 2,
    percentage = false,
    tooltip = "Combo points required before Kidney Shot is used as an interrupt." })
tabDef:Checkbox({ text = "Sprint after a runner", var = "rfs_sprint_chase", default = true,
    tooltip = "A moving target out of melee reach with low health: Sprint to catch it." })
tabDef:Slider({ text = "Runner counts below target health %", var = "rfs_sprint_flee_hp", min = 5, max = 60, step = 5, default = 25,
    percentage = false,
    tooltip = "Mobs flee at low health; unreadable health counts as fleeing." })
tabDef:Checkbox({ text = "Preparation when Vanish is down", var = "rfs_preparation", default = true,
    tooltip = "Resets Vanish for the next Garrote/Ambush. Talent spell; gated on Known()." })

