-- Mage Arcane (Forever) -- gui.lua
-- LOADS SECOND (tier 1). The settings window.
--
-- === EVERY VAR HERE IS READ BY actor.lua, AND VICE VERSA =================
--
-- Checked in both directions (the diffs are in the delivery report). A settings
-- box wired to nothing is worse than a missing control: the user moves it,
-- nothing happens, and the rotation looks broken rather than unconfigured. The
-- defaults here and in actor.lua's readCfg() are emitted from the same table.
--
-- === WHAT IS DELIBERATELY NOT HERE =======================================
--
-- Grey-mob targeting. That is Settings > Combat ("Never target grey (tapped)
-- mobs"), bot-wide policy and not a per-class preference; the framework reads it
-- through Classic.MayTarget. Debug and targeting switches likewise.
--
-- Talents: this panel has no talent editor. The recommended Method builds are
-- described on the Build tab and carried point by point in talents.lua.

local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then return end

-- A settings window for a rotation that cannot run is noise in the panel.
local okClass, class = pcall(function()
    return C.player and C.player.class
end)
if okClass and type(class) == "string" and class ~= "MAGE" then return end

local ui, settings, cmd = AA.UI:New("Mage Arcane (Forever)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd

-- === BUILD ===============================================================

local tabBuild = ui:Tab("Build")
if AA.ClassicTalentView then AA.ClassicTalentView.AddTabFromNs(tabBuild, "MAGE", ns) end
tabBuild:Text({ text = "Recommended talents (Method WoW Forever, patch 1.60.1, 51 points)", header = true, size = 14 })
tabBuild:Text({ text = "Arcane / Pyroblast: 32/16/3 - Arcane Blast, Missile Barrage 2/2, Arcane Concentration 5/5, Mind 5/5, Impact 3/3," })
tabBuild:Text({ text = "Instability 3/3, Meditation 3/3, Presence of Mind, Arcane Power, Arcane Wrath; Fire dip: Ignite 5/5," })
tabBuild:Text({ text = "Incineration 5/5, Improved Fire Blast 2/2, Pyroblast, Heating Up, Accelerant 2/5; Precision 3/3." })
tabBuild:Text({ text = "Pure Arcane: 38/10/3 - same Arcane core plus Counterspell 2/2, Geometry 2/2, Wand Spec 2/2," })
tabBuild:Text({ text = "Accelerant 5/5, Incineration 5/5, Precision 3/3." })
tabBuild:Text({ text = "The point-by-point order is in talents.lua in this folder." })
tabBuild:Sep()
tabBuild:Text({ text = "Priority in one line", header = true, size = 14 })
tabBuild:Text({ text = "Arcane Power > Pyroblast (Heating Up) > Fire Blast > Missiles (Barrage) > Arcane Blast to 4 > Presence of Mind > Arcane Wrath > Arcane Blast > wand." })

tabBuild:Dropdown({
    text = "Rotation build",
    var = "marc_build", default = "auto",
    options = {
        { value = "auto", label = "Auto - Pyroblast dip if you know Pyroblast" },
        { value = "pyro", label = "Arcane / Pyroblast" },
        { value = "pure", label = "Pure Arcane" },
    },
    tooltip = "Which of Method's two builds the priority follows. Arcane / Pyroblast spends Heating "
        .. "Up stacks on Pyroblast between Arcane Blast stacks; Pure Arcane is Blast build, "
        .. "Wrath spend. Auto picks the Pyroblast rotation when you know Pyroblast (the Fire dip "
        .. "is what teaches it).",
})

-- === DAMAGE ================================================================

local tabDamage = ui:Tab("Damage")
tabDamage:Text({ text = "Arcane priority", header = true, size = 13 })

tabDamage:Checkbox({
    text = "Arcane Blast",
    var = "marc_ab_filler", default = true,
    tooltip = "The foundation of the spec. It stacks a buff (up to 4) that raises damage and mana "
        .. "cost, and it is the filler between the spenders. Turning it off leaves only procs "
        .. "and the wand.",
})

tabDamage:Slider({
    text = "Arcane Wrath at this many Blast stacks",
    var = "marc_wrath_stacks", min = 1, max = 4, step = 1, default = 4,
    percentage = false,
    tooltip = "Method: Arcane Wrath with 4 stacks of Arcane Blast. Lower it to spend sooner and "
        .. "build less.",
})

tabDamage:Checkbox({
    text = "Arcane Wrath",
    var = "marc_wrath", default = true,
    tooltip = "The new nuke that scales off your maximum mana. Spent at full Blast stacks; with "
        .. "Presence of Mind it is instant.",
})

tabDamage:Slider({
    text = "Spend Wrath early below",
    var = "marc_wrath_low_mana", min = 5, max = 60, step = 5, default = 30,
    percentage = true,
    tooltip = "Method: Wrath with 4 stacks, or fewer if you lack the mana to generate more. Under "
        .. "this mana percentage the stack requirement drops to 2.",
})

tabDamage:Checkbox({
    text = "Arcane Missiles on Missile Barrage",
    var = "marc_missiles", default = true,
    tooltip = "A Missile Barrage proc makes Missiles fast and free, so it is cast the moment it is "
        .. "seen. Never cast without the proc (a plain Missiles is a long channel for little).",
})

tabDamage:Checkbox({
    text = "Pyroblast (Arcane / Pyroblast build)",
    var = "marc_pyro", default = true,
    tooltip = "Pyroblast with Heating Up. Each Heating Up stack cuts its cast by 25 percent, so at "
        .. "3 stacks it is nearly instant and a very large hit.",
})

tabDamage:Slider({
    text = "Pyroblast at this many Heating Up",
    var = "marc_pyro_hu", min = 1, max = 3, step = 1, default = 3,
    percentage = false,
    tooltip = "Method: Pyroblast with 3 stacks of Heating Up. Also the 'build Heating Up' threshold "
        .. "for Fire Blast below it.",
})

tabDamage:Slider({
    text = "...when Fire Blast is ready within",
    var = "marc_pyro_fb_window", min = 0, max = 3, step = 0.5, default = 1.5,
    percentage = false, valueType = "s",
    tooltip = "Method's advanced priority: Pyroblast at full Heating Up when Fire Blast will be "
        .. "ready in under this many seconds, so the next Fire Blast adds a stack.",
})

tabDamage:Slider({
    text = "...or Heating Up expires within",
    var = "marc_pyro_hu_window", min = 0.5, max = 4, step = 0.5, default = 1.5,
    percentage = false, valueType = "s",
    tooltip = "Method: Pyroblast at full Heating Up when under this many seconds remain on it. "
        .. "Skipped when the remaining time cannot be read.",
})

tabDamage:Slider({
    text = "...or Blast stacks (4) have more than",
    var = "marc_pyro_ab_window", min = 0.5, max = 4, step = 0.5, default = 1.5,
    percentage = false, valueType = "s",
    tooltip = "Method: Pyroblast with 3 Heating Up and 4 Arcane Blast stacks with more than this "
        .. "many seconds left on the Blast buff. An unknown remaining time counts as enough.",
})

tabDamage:Checkbox({
    text = "Fire Blast (build Heating Up)",
    var = "marc_fire_blast", default = true,
    tooltip = "Method: Fire Blast whenever you hold fewer than the Heating Up threshold. It grants "
        .. "an extra stack. Needs the Improved Fire Blast points for its short cooldown and "
        .. "range.",
})

tabDamage:Slider({
    text = "Blast on while Heating Up has more than",
    var = "marc_hu_ab_time", min = 1, max = 8, step = 1, default = 3,
    percentage = false, valueType = "s",
    tooltip = "Method: Arcane Blast with full Heating Up and fewer than 4 Blast stacks while more "
        .. "than this many seconds remain on Heating Up (a cheap way to keep stacks up while the "
        .. "proc waits). Unknown remaining counts as enough.",
})

tabDamage:Checkbox({
    text = "Presence of Mind",
    var = "marc_pom", default = true,
    tooltip = "Method: Presence of Mind at 4 Arcane Blast stacks, spent on Pyroblast (Pyroblast "
        .. "build) or Arcane Wrath (Pure build) so the biggest cast is instant.",
})

tabDamage:Checkbox({
    text = "Arcane Power",
    var = "marc_ap", default = true,
    tooltip = "The burst window. Popped when mana is high, Blast stacks are up and a heavy spell "
        .. "(Wrath or Pyroblast) is ready, and the fight is long enough to use it.",
})

tabDamage:Slider({
    text = "Arcane Power needs mana of at least",
    var = "marc_ap_mana", min = 20, max = 100, step = 5, default = 70,
    percentage = true,
    tooltip = "Method: Arcane Power when you have enough mana. The window also raises mana cost, so "
        .. "starting it empty wastes it. An unreadable mana does not pop it.",
})

tabDamage:Slider({
    text = "Arcane Power needs Blast stacks of at least",
    var = "marc_ap_stacks", min = 0, max = 4, step = 1, default = 3,
    percentage = false,
    tooltip = "Stacks of Arcane Blast that must be up before the window opens, so the spenders "
        .. "inside it hit at full strength.",
})

tabDamage:Checkbox({
    text = "Arcane Explosion in AoE",
    var = "marc_explosion", default = true,
    tooltip = "Method: in AoE you can simply spam Arcane Explosion.",
})

tabDamage:Slider({
    text = "Stop Explosion below",
    var = "marc_explosion_mana", min = 0, max = 60, step = 5, default = 25,
    percentage = true,
    tooltip = "Mana percentage under which Arcane Explosion is not spammed.",
})

tabDamage:Checkbox({
    text = "Flamestrike in AoE",
    var = "marc_flamestrike", default = false,
    tooltip = "Method: precast Flamestrike when possible, but it generates high threat and has a "
        .. "long cast time, so it is OFF by default. Ground-targeted at your target.",
})

tabDamage:Slider({
    text = "Flamestrike from this many enemies",
    var = "marc_flame_adds", min = 2, max = 8, step = 1, default = 4,
    percentage = false,
    tooltip = "Hostiles close to you before Flamestrike is considered.",
})

tabDamage:Sep()
tabDamage:Text({ text = "Area damage", header = true, size = 13 })

tabDamage:Checkbox({
    text = "Use AoE",
    var = "marc_aoe", default = true,
    tooltip = "Switches to the area rotation when enough hostiles are close. Method: in AoE just "
        .. "spam Arcane Explosion; Flamestrike and Blizzard are optional because they generate a "
        .. "lot of threat.",
})

tabDamage:Slider({
    text = "AoE from this many enemies",
    var = "marc_aoe_adds", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "How many hostiles must be close before the area rotation takes over.",
})

tabDamage:Slider({
    text = "Count enemies within",
    var = "marc_aoe_range", min = 5, max = 20, step = 1, default = 10,
    percentage = false, valueType = "yd",
    tooltip = "Radius for the AoE count and the Frost Nova check. An enemy whose distance cannot be "
        .. "read is NOT counted, so this can only under-count.",
})

-- === MANA ==================================================================

local tabMana = ui:Tab("Mana")
tabMana:Checkbox({
    text = "Use a mana gem",
    var = "marc_use_gem", default = true,
    tooltip = "Uses the best gem you hold when mana drops to the threshold below. Off the global "
        .. "cooldown, shared 2-minute cooldown, so it is spent as soon as it is worth it rather "
        .. "than saved.",
})

tabMana:Slider({
    text = "Use gem at or below",
    var = "marc_gem_mana", min = 10, max = 100, step = 5, default = 80,
    percentage = true,
    tooltip = "Method: Mana Ruby at under 80% mana (Arcane and Frost; Fire as well). Lower this if "
        .. "you would rather hold it for an emergency.",
})

tabMana:Checkbox({
    text = "Evocation",
    var = "marc_evocation", default = true,
    tooltip = "Channel Evocation to refill mana. Never while moving or with an enemy in melee range "
        .. "(it is a channel and you stand still), and only when the fight is long enough to pay "
        .. "it back.",
})

tabMana:Slider({
    text = "Evocation at or below",
    var = "marc_evo_mana", min = 5, max = 50, step = 5, default = 15,
    percentage = true,
    tooltip = "Mana percentage at which Evocation is considered.",
})

tabMana:Slider({
    text = "Evocation only if the fight lasts",
    var = "marc_evo_ttd", min = 0, max = 60, step = 5, default = 20,
    percentage = false, valueType = "s",
    tooltip = "Seconds of fight left required to start Evocation (Method: more than 20 s left). If "
        .. "the time-to-die cannot be read, the 'unknown fight is long' switch decides.",
})

tabMana:Checkbox({
    text = "Shoot (wand)",
    var = "marc_wand", default = true,
    tooltip = "Free damage while mana comes back. Gated on MANA, not on 'everything above failed': "
        .. "a nuke being uncastable this instant because it is mid-global is not a reason to "
        .. "wand. Needs a wand equipped.",
})

tabMana:Slider({
    text = "Wand at or below",
    var = "marc_wand_mana", min = 0, max = 60, step = 5, default = 20,
    percentage = true,
    tooltip = "Mana percentage under which the rotation falls back to the wand when nothing better "
        .. "is castable.",
})

tabMana:Slider({
    text = "Never start a nuke below",
    var = "marc_mana_floor", min = 0, max = 50, step = 5, default = 10,
    percentage = true,
    tooltip = "Hard mana floor for the filler nuke. Below it the rotation prefers the gem, "
        .. "Evocation and the wand.",
})

tabMana:Checkbox({
    text = "Unknown fight length counts as long",
    var = "marc_unknown_ttd_long", default = true,
    tooltip = "Time-to-die is an estimate and often cannot be read at the start of a fight. On: an "
        .. "unreadable time-to-die lets cooldowns, Ice Barrier and Evocation go ahead (a boss- "
        .. "style fight). Off: they wait until an estimate exists.",
})

tabMana:Slider({
    text = "Big cooldowns only if the fight lasts",
    var = "marc_cd_ttd", min = 0, max = 60, step = 5, default = 15,
    percentage = false, valueType = "s",
    tooltip = "Seconds of fight left required before a major cooldown is spent (Arcane Power, "
        .. "Combustion). Stops a 10-second trash mob eating a 3-minute button.",
})

-- === SURVIVAL ==============================================================

local tabSurvival = ui:Tab("Survival")
tabSurvival:Checkbox({
    text = "Ice Block",
    var = "marc_ice_block", default = true,
    tooltip = "Total immunity for 10 s; last-ditch, so the threshold sits well below everything "
        .. "else. Only fires if you have the talent (Known is checked). It ends the damage, it "
        .. "does not win the fight.",
})

tabSurvival:Slider({
    text = "Ice Block below health",
    var = "marc_ice_block_hp", min = 5, max = 50, step = 5, default = 20,
    percentage = true,
    tooltip = "Health at or below which Ice Block is used.",
})

tabSurvival:Checkbox({
    text = "Mana Shield",
    var = "marc_mana_shield", default = false,
    tooltip = "Pays MANA for health. OFF by default: mana is what kills things, and a shield bought "
        .. "with it turns a health problem into being out of mana AND low. Gated on mana to "
        .. "spare.",
})

tabSurvival:Slider({
    text = "Mana Shield below health",
    var = "marc_ms_hp", min = 5, max = 90, step = 5, default = 40,
    percentage = true,
    tooltip = "Health at or below which the shield goes up.",
})

tabSurvival:Slider({
    text = "Only shield while mana above",
    var = "marc_ms_mana", min = 0, max = 100, step = 5, default = 40,
    percentage = true,
    tooltip = "Mana floor for the shield.",
})

tabSurvival:Checkbox({
    text = "Frost Nova when mobbed",
    var = "marc_frost_nova", default = true,
    tooltip = "Roots whatever is in melee so you can walk away or keep casting. Fires only when "
        .. "enough hostiles are on top of you, since it is a global and a cooldown.",
})

tabSurvival:Checkbox({
    text = "Nova only when I am not in a group",
    var = "marc_nova_solo", default = true,
    tooltip = "In a group the tank holds the mobs, and a Frost Nova on every pull roots what the "
        .. "tank is trying to move. On: the defensive Nova fires only while solo. Off: it fires "
        .. "in a group too.",
})

tabSurvival:Slider({
    text = "Nova from this many in melee",
    var = "marc_nova_adds", min = 1, max = 5, step = 1, default = 1,
    percentage = false,
    tooltip = "How many hostiles must be close before Frost Nova is worth a global.",
})

tabSurvival:Checkbox({
    text = "Counterspell",
    var = "marc_counterspell", default = true,
    tooltip = "Interrupts a casting or channelling target (the framework decides what is stoppable; "
        .. "unknown counts as yes). Method: very useful against casters.",
})

tabSurvival:Slider({
    text = "Interrupt a cast with at most this long left",
    var = "marc_cs_at", min = 1, max = 10, step = 1, default = 10,
    percentage = false, valueType = "s",
    tooltip = "Counterspell only if the cast has no more than this many seconds remaining. 10 means "
        .. "any cast.",
})

-- === UTILITY ===============================================================

local tabUtility = ui:Tab("Utility")
tabUtility:Dropdown({
    text = "Armour",
    var = "marc_armour", default = "mage",
    options = {
        { value = "mage", label = "Mage Armor - mana regeneration" },
        { value = "ice", label = "Ice Armor - protection" },
        { value = "frost", label = "Frost Armor - low level" },
        { value = "auto", label = "Auto - best you know" },
    },
    tooltip = "All three occupy ONE buff slot, so this is a choice and not three toggles that would "
        .. "overwrite each other. Method: Mage Armor gives mana regeneration and is what you "
        .. "want most of the time; Ice Armor gives protection. A pick you have not trained falls "
        .. "back down the chain instead of casting nothing.",
})

tabUtility:Checkbox({
    text = "Keep armour up",
    var = "marc_armour_on", default = true,
    tooltip = "Re-applies armour out of combat when it is missing. An UNREADABLE buff is 'cannot "
        .. "tell' and is left alone: treating unknown as missing would re-cast every tick and "
        .. "starve everything below it.",
})

tabUtility:Checkbox({
    text = "Arcane Intellect / Brilliance",
    var = "marc_intellect", default = true,
    tooltip = "Kept up out of combat. Brilliance (the group version) replaces Intellect once "
        .. "learned; they share one slot so either satisfies the other.",
})

tabUtility:Checkbox({
    text = "Conjure Water",
    var = "marc_conj_water", default = true,
    tooltip = "Conjures out of combat, standing still, when you hold fewer than the count below. An "
        .. "unreadable bag count skips rather than conjuring for ever.",
})

tabUtility:Slider({
    text = "Keep this much water",
    var = "marc_water_n", min = 0, max = 40, step = 5, default = 20,
    percentage = false,
    tooltip = "Conjure until you hold this many. 0 stops conjuring water entirely.",
})

tabUtility:Checkbox({
    text = "Conjure Food",
    var = "marc_conj_food", default = true,
    tooltip = "As Conjure Water, for food.",
})

tabUtility:Slider({
    text = "Keep this much food",
    var = "marc_food_n", min = 0, max = 40, step = 5, default = 20,
    percentage = false,
    tooltip = "Conjure until you hold this many. 0 stops.",
})

tabUtility:Checkbox({
    text = "Conjure a mana gem",
    var = "marc_conj_gem", default = true,
    tooltip = "When you hold NO mana gem (Agate, Jade, Citrine or Ruby) conjure the best you know, "
        .. "out of combat and standing still. Method has you use the gem as a core mana tool, so "
        .. "an empty pocket is a rotation hole.",
})

-- === TARGETING =============================================================

local tabTargeting = ui:Tab("Targeting")
tabTargeting:Checkbox({
    text = "Engage what attacks me or my party",
    var = "marc_auto_engage", default = true,
    tooltip = "Targets whatever is attacking you, then runs the normal priority on it. Checked "
        .. "before the combat gate on purpose: when a party member pulls you are not in combat "
        .. "yet. Grey (tapped) mobs are skipped according to Settings > Combat, not this panel.",
})

tabTargeting:Checkbox({
    text = "Defend party members too",
    var = "marc_engage_party", default = true,
    tooltip = "Include party1-4 when looking for something to engage. Untick to only answer things "
        .. "attacking you personally.",
})

tabTargeting:Slider({
    text = "Respect my target clear for",
    var = "marc_engage_clear", min = 0, max = 20, step = 1, default = 5,
    percentage = false, valueType = "s",
    tooltip = "When YOU clear your target the rotation stops re-acquiring for this long so you can "
        .. "run away. A target that vanishes because the mob DIED does not count.",
})

tabTargeting:Checkbox({
    text = "Only turn me to face when I am attacked",
    var = "marc_face_attacked", default = true,
    tooltip = "The rotation normally turns the character to face a target before casting. With this "
        .. "on it only does that while something is actually attacking you. If it cannot tell "
        .. "(nameplates off) it turns you anyway, because refusing would stall the rotation "
        .. "silently.",
})

tabTargeting:Slider({
    text = "Open fire inside",
    var = "marc_open_range", min = 20, max = 40, step = 1, default = 30,
    percentage = false, valueType = "yd",
    tooltip = "Out of combat, a live hostile closer than this skips the buff housekeeping and goes "
        .. "straight to the damage list, so a caster opens at range instead of waiting for the "
        .. "mob to arrive. A distance that will not read is not 'close'.",
})

return ui
