-- Combat Rogue (Forever) -- gui.lua
--
-- Settings for the Method WoW Forever Combat Rogue guide. Every var is prefixed rfc_
-- and read exactly once by actor.lua (readCfg). The Build tab lists the talent builds
-- decoded from the guide; the full pick order lives in talents.lua.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then return end

-- A settings window for a rotation that cannot run is noise.
local okClass, class = pcall(function() return C.player and C.player.class end)
if okClass and type(class) == "string" and class ~= "ROGUE" then return end

-- The string that KEYS THE SAVED SETTINGS; unique per bundle.
local UI_NAME = "Combat Rogue (Forever)"
local ui, settings, cmd = AA.UI:New(UI_NAME)
if not ui then return end
ns.settings = settings
ns.cmd = cmd

-- === BUILD (talents) ====================================================
local tabBuild = ui:Tab("Build")
if AA.ClassicTalentView then AA.ClassicTalentView.AddTabFromNs(tabBuild, "ROGUE", ns) end
tabBuild:Text({ text = "Combat Rogue - WoW Forever (Method guide, patch 1.60.1)", header = true, size = 14 })
tabBuild:Text({ text = "Recommended talent builds (51 points, levels 10-60). Pick order is in talents.lua.", size = 11 })
tabBuild:Text({ text = "Sinister Strike Focused (15/36/0)", header = true, size = 12 })
tabBuild:Text({ text = "No daggers: Sinister Strike, Hack and Slash, Flash of Steel, Adrenaline Rush, Blade Flurry. Default.", size = 11 })
tabBuild:Text({ text = "Backstab Focused (13/33/5)", header = true, size = 12 })
tabBuild:Text({ text = "Daggers: Backstab with Opportunity from Subtlety, Lightning Reflexes, Puncturing Wounds.", size = 11 })

-- === DAMAGE ====================================================
local tabDmg = ui:Tab("Damage")
tabDmg:Checkbox({ text = "Maintain Slice and Dice", var = "rfc_snd", default = true,
    tooltip = "Method: aim for 100% uptime of Slice and Dice. Off leaves it to you." })
tabDmg:Slider({ text = "Slice and Dice at this many combo points", var = "rfc_snd_min_cp", min = 1, max = 5, step = 1, default = 5,
    percentage = false,
    tooltip = "Combo points needed to (re)cast Slice and Dice. Method's Combat line casts it at 5; Assassination and Subtlety just maintain it. Raise it for longer buffs, lower it for uptime." })
tabDmg:Slider({ text = "Skip Slice and Dice if target dies within (s)", var = "rfc_snd_min_ttd", min = 0, max = 30, step = 1, default = 6,
    percentage = false,
    tooltip = "Not worth the points on something about to die. An unreadable time-to-die counts as long enough." })
tabDmg:Slider({ text = "Refresh Slice and Dice below (s)", var = "rfc_snd_refresh", min = 0.5, max = 8, step = 0.5, default = 2.0,
    percentage = false,
    tooltip = "Recast when the buff has less than this left. A buff that cannot be read is left alone, never recast blind." })
tabDmg:Slider({ text = "Eviscerate at this many combo points", var = "rfc_finish_cp", min = 1, max = 5, step = 1, default = 5,
    percentage = false,
    tooltip = "Method spends at 5 combo points. Never lower this to chase energy; a wasted point is a wasted GCD." })
tabDmg:Slider({ text = "Eviscerate at this many when the target is dying", var = "rfc_finish_cp_low", min = 1, max = 5, step = 1, default = 1,
    percentage = false,
    tooltip = "Dump points early on a target that will not live to see another builder." })
tabDmg:Slider({ text = "Target counts as dying within (s)", var = "rfc_low_ttd", min = 1, max = 15, step = 1, default = 4,
    percentage = false,
    tooltip = "Time-to-die at or under this switches to the low combo-point finisher." })
tabDmg:Checkbox({ text = "Expose Armor at 5 combo points", var = "rfc_expose", default = true,
    tooltip = "Method asks for Expose Armor at 5 combo points unless a warrior is already applying Sunder Armor." })
tabDmg:Slider({ text = "Expose Armor at this many combo points", var = "rfc_expose_cp", min = 1, max = 5, step = 1, default = 5,
    percentage = false,
    tooltip = "Combo points needed for Expose Armor." })
tabDmg:Slider({ text = "Skip Expose Armor if target dies within (s)", var = "rfc_expose_min_ttd", min = 0, max = 60, step = 5, default = 20,
    percentage = false,
    tooltip = "Expose Armor lasts 30 s, so it only repays itself on something that lives." })
tabDmg:Slider({ text = "Refresh Expose Armor below (s)", var = "rfc_expose_refresh", min = 0.5, max = 10, step = 0.5, default = 3.0,
    percentage = false,
    tooltip = "Recast inside this window. Rank-aware: any rank of the debuff counts." })
tabDmg:Checkbox({ text = "Skip Expose Armor when Sunder Armor is on the target", var = "rfc_expose_skip_sunder", default = true,
    tooltip = "Method: with a warrior already using Sunder Armor you do not need Expose Armor. An unreadable debuff counts as present." })
tabDmg:Checkbox({ text = "Use Shank", var = "rfc_shank", default = true,
    tooltip = "Shank restores energy. Method: keep it on cooldown. Bound by id and gated on Known(), so it is inert if you do not have it." })
tabDmg:Slider({ text = "Shank only at or below this energy", var = "rfc_shank_max_energy", min = 30, max = 100, step = 5, default = 80,
    percentage = false,
    tooltip = "Shank refunds 15 energy; above 85 it would overcap. An unreadable energy counts as low enough." })
tabDmg:Dropdown({ text = "Combo point builder", var = "rfc_builder", default = "auto",
    options = { { value = "auto", label = "Auto" }, { value = "sinister", label = "Sinister Strike" }, { value = "backstab", label = "Backstab" } },
    tooltip = "Method: Sinister Strike without daggers, Backstab with daggers. Auto reads your main hand." })
tabDmg:Checkbox({ text = "Backstab only from behind", var = "rfc_backstab_behind", default = true,
    tooltip = "Backstab is refused from the front. When unticked it is tried regardless; unreadable angle falls back to Sinister Strike." })
tabDmg:Slider({ text = "Slice and Dice at this many points when it has lapsed", var = "rfc_snd_lapsed_cp", min = 1, max = 5, step = 1, default = 1,
    percentage = false,
    tooltip = "Method casts it at 5 points, but a buff that is gone is worth recasting at once." })
tabDmg:Checkbox({ text = "Riposte when available", var = "rfc_riposte", default = true,
    tooltip = "Method: Riposte if available, above Shank and the builder." })
tabDmg:Checkbox({ text = "Use Blade Flurry", var = "rfc_flurry", default = true,
    tooltip = "Method: use Blade Flurry as often and as effectively as possible. Talent spell; gated on Known()." })
tabDmg:Dropdown({ text = "Blade Flurry timing", var = "rfc_flurry_mode", default = "cd",
    options = { { value = "cd", label = "On cooldown" }, { value = "pack", label = "Only on a pack" } },
    tooltip = "On cooldown = every time it is ready in melee; Pack = only with enough enemies in reach." })
tabDmg:Slider({ text = "Pack size for Blade Flurry", var = "rfc_flurry_min_targets", min = 2, max = 6, step = 1, default = 2,
    percentage = false,
    tooltip = "Enemies in melee reach for Pack mode. Unreadable count never casts." })
tabDmg:Slider({ text = "Blade Flurry only if target lives (s)", var = "rfc_flurry_min_ttd", min = 0, max = 30, step = 1, default = 8,
    percentage = false,
    tooltip = "Skips it on something dying anyway." })
tabDmg:Checkbox({ text = "Use Adrenaline Rush", var = "rfc_adrenaline", default = true,
    tooltip = "Cooldown, Combat tree. Gated on Known()." })
tabDmg:Slider({ text = "Adrenaline Rush only if target lives (s)", var = "rfc_adrenaline_min_ttd", min = 0, max = 45, step = 5, default = 15,
    percentage = false,
    tooltip = "Needs most of its 15 s to pay." })
tabDmg:Slider({ text = "Adrenaline Rush at or below energy", var = "rfc_adrenaline_max_energy", min = 10, max = 100, step = 5, default = 50,
    percentage = false,
    tooltip = "Doubled regeneration is worth most when you are not capped." })

-- === STEALTH ====================================================
local tabStealth = ui:Tab("Stealth")
tabStealth:Checkbox({ text = "Stealth before a pull", var = "rfc_stealth", default = true,
    tooltip = "Enter Stealth out of combat when an enemy is selected and within the range below (Method: Enter Stealth pre-pull)." })
tabStealth:Slider({ text = "Stealth when the enemy is within (yd)", var = "rfc_stealth_range", min = 10, max = 60, step = 5, default = 30,
    percentage = false,
    tooltip = "Stealth slows you, so it is only entered this close. An unreadable distance does not stealth." })
tabStealth:Slider({ text = "Do not open from Stealth below this health %", var = "rfc_reengage_hp", min = 0, max = 90, step = 5, default = 35,
    percentage = false,
    tooltip = "After a Vanish at low health the rotation stays hidden instead of pulling the mob again. 0 disables the gate." })
tabStealth:Slider({ text = "Count me as behind outside this front arc (deg)", var = "rfc_behind_cone", min = 90, max = 270, step = 10, default = 180,
    percentage = false,
    tooltip = "Degrees of the TARGET's front arc. Garrote and Ambush are only tried when you are not inside it; an unreadable angle never blocks a cast." })
tabStealth:Checkbox({ text = "Require being behind for Garrote", var = "rfc_garrote_behind", default = true,
    tooltip = "Skip Garrote when the target is plainly facing you. Unreadable angle tries anyway." })
tabStealth:Slider({ text = "Only Garrote if target lives at least (s)", var = "rfc_garrote_min_ttd", min = 0, max = 40, step = 1, default = 12,
    percentage = false,
    tooltip = "Method: Garrote should be used if the target will survive the entire duration (18 s)." })
tabStealth:Checkbox({ text = "Vanish to re-apply Garrote", var = "rfc_garrote_vanish", default = true,
    tooltip = "Method: Vanish should be used to re-apply Garrote when it falls off. Only when Garrote is CONFIRMED absent." })
tabStealth:Slider({ text = "Vanish for Garrote at or above energy", var = "rfc_vanish_energy", min = 30, max = 100, step = 5, default = 60,
    percentage = false,
    tooltip = "Garrote is not free; do not Vanish into a stealth opener you cannot afford." })
tabStealth:Slider({ text = "Vanish for Garrote only if target lives (s)", var = "rfc_garrote_vanish_min_ttd", min = 5, max = 60, step = 5, default = 20,
    percentage = false,
    tooltip = "Vanish is a long cooldown; spend it on a target that will repay it." })
tabStealth:Dropdown({ text = "Open from Stealth with", var = "rfc_opener", default = "auto",
    options = { { value = "auto", label = "Auto" }, { value = "garrote", label = "Garrote" }, { value = "ambush", label = "Ambush" }, { value = "cheapshot", label = "Cheap Shot" }, { value = "none", label = "None" } },
    tooltip = "Auto = Garrote, then Cheap Shot. Ambush needs a dagger." })

-- === DEFENSIVE ====================================================
local tabDef = ui:Tab("Defensive")
tabDef:Checkbox({ text = "Use Evasion", var = "rfc_evasion", default = true,
    tooltip = "Method: Evasion mitigates damage on large pulls or when you pull threat." })
tabDef:Slider({ text = "Evasion below health %", var = "rfc_evasion_hp", min = 10, max = 80, step = 5, default = 35,
    percentage = false,
    tooltip = "Fires when health drops under this. Unreadable health never fires it." })
tabDef:Checkbox({ text = "Evasion on a pack", var = "rfc_evasion_pack", default = true,
    tooltip = "Also fire Evasion when enough enemies are on you, whatever the health." })
tabDef:Slider({ text = "Pack size for Evasion", var = "rfc_evasion_attackers", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "Attackers on you at which Evasion goes out. Unreadable count never counts as a pack." })
tabDef:Checkbox({ text = "Vanish as a last resort", var = "rfc_vanish_escape", default = true,
    tooltip = "Ends incoming damage rather than reducing it. Only reached when Evasion did not go out." })
tabDef:Slider({ text = "Vanish escape below health %", var = "rfc_vanish_hp", min = 5, max = 40, step = 1, default = 12,
    percentage = false,
    tooltip = "Well under the Evasion floor on purpose." })
tabDef:Checkbox({ text = "Interrupt with Kick", var = "rfc_kick", default = true,
    tooltip = "Kicks any interruptible cast or channel. An unreadable flag counts as interruptible." })
tabDef:Slider({ text = "Kick when the cast has less than this left (s)", var = "rfc_kick_at", min = 0, max = 2, step = 0.1, default = 0.4,
    percentage = false,
    tooltip = "0 kicks as soon as a cast is seen." })
tabDef:Checkbox({ text = "Gouge as a backup interrupt", var = "rfc_gouge_backup", default = false,
    tooltip = "Only when Kick cannot fire. Gouge breaks on damage and stops your attacks, so it ships off." })
tabDef:Checkbox({ text = "Kidney Shot as a backup interrupt", var = "rfc_kidney_backup", default = false,
    tooltip = "Spends combo points; only when Kick cannot fire." })
tabDef:Slider({ text = "Kidney Shot needs this many combo points", var = "rfc_kidney_cp", min = 1, max = 5, step = 1, default = 2,
    percentage = false,
    tooltip = "Combo points required before Kidney Shot is used as an interrupt." })
tabDef:Checkbox({ text = "Sprint after a runner", var = "rfc_sprint_chase", default = true,
    tooltip = "A moving target out of melee reach with low health: Sprint to catch it." })
tabDef:Slider({ text = "Runner counts below target health %", var = "rfc_sprint_flee_hp", min = 5, max = 60, step = 5, default = 25,
    percentage = false,
    tooltip = "Mobs flee at low health; unreadable health counts as fleeing." })

