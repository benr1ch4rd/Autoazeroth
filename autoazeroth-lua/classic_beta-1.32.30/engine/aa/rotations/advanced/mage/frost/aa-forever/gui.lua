-- Mage Frost (Forever) -- gui.lua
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

local ui, settings, cmd = AA.UI:New("Mage Frost (Forever)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd

-- === BUILD ===============================================================

local tabBuild = ui:Tab("Build")
if AA.ClassicTalentView then AA.ClassicTalentView.AddTabFromNs(tabBuild, "MAGE", ns) end
tabBuild:Text({ text = "Recommended talents (Method WoW Forever, patch 1.60.1, 51 points)", header = true, size = 14 })
tabBuild:Text({ text = "CoC + Meditation (raid): 18/0/33 - Improved Frostbolt 5/5, Ice Shards 5/5, Winter's Chill 5/5, Shatter 3/3," })
tabBuild:Text({ text = "Fingers of Frost 2/2, Ice Lance, Ice Barrier, Ice Block, Cold Snap, Improved Cone of Cold 3/3, Precision 3/3;" })
tabBuild:Text({ text = "Arcane: Concentration 5/5, Meditation 3/3, Resilience 3/3, Magic Absorption 2/2, Subtlety 2/2, Wand Spec 2/2." })
tabBuild:Text({ text = "Incineration pure ST: 14/5/32 - Frost core plus Missile Barrage 2/2, Incineration 5/5, Improved Frost Nova 2/2." })
tabBuild:Text({ text = "Dungeon AoE + ST blend: 9/5/37 - Frost core plus Improved Cone of Cold 3/3, Improved Blizzard 3/3," })
tabBuild:Text({ text = "Missile Barrage 2/2, Incineration 5/5, Improved Frost Nova 1/2." })
tabBuild:Text({ text = "The point-by-point order is in talents.lua in this folder." })
tabBuild:Sep()
tabBuild:Text({ text = "Priority in one line", header = true, size = 14 })
tabBuild:Text({ text = "Ice Barrier > Ice Lance (Fingers of Frost / Frozen) > Cone of Cold (5 Winter's Chill) > Missiles (Barrage, builds with it) >" })
tabBuild:Text({ text = "finishing instants > Frostbolt. AoE: Flamestrike, Blizzard, Cone of Cold, Arcane Explosion." })

tabBuild:Dropdown({
    text = "Rotation build",
    var = "mfro_build", default = "auto",
    options = {
        { value = "auto", label = "Auto - Dungeon blend if you know Missile Barrage" },
        { value = "coc", label = "Cone of Cold + Meditation (raid)" },
        { value = "incin", label = "Incineration pure single target" },
        { value = "dungeon", label = "Dungeon AoE + ST blend" },
    },
    tooltip = "Which of Method's three builds the priority follows. Cone of Cold + Meditation "
        .. "spends Winter's Chill into Cone of Cold and has no Missiles; Incineration pure ST "
        .. "has Missiles on Missile Barrage and NO Cone; Dungeon blend is the Cone rotation with "
        .. "Missiles above Frostbolt. Auto picks the Dungeon blend when you know Missile "
        .. "Barrage, else Cone of Cold + Meditation (Incineration pure ST is chosen by hand).",
})

-- === DAMAGE ================================================================

local tabDamage = ui:Tab("Damage")
tabDamage:Text({ text = "Frost priority", header = true, size = 13 })

tabDamage:Checkbox({
    text = "Keep Ice Barrier up",
    var = "mfro_barrier", default = true,
    tooltip = "Method: Ice Barrier is a damage talent as well as a shield - 15 percent more Frost "
        .. "damage for a minute, plus 5 percent while the shield holds. Re-cast whenever the "
        .. "buff is positively absent and the fight is long enough.",
})

tabDamage:Slider({
    text = "Only if the fight lasts",
    var = "mfro_barrier_ttd", min = 0, max = 60, step = 5, default = 25,
    percentage = false, valueType = "s",
    tooltip = "Method: maintain Ice Barrier if the fight has more than 25 s left. If time-to-die is "
        .. "unreadable the 'unknown fight is long' switch decides.",
})

tabDamage:Checkbox({
    text = "Ice Lance",
    var = "mfro_lance", default = true,
    tooltip = "The core spender: 300 percent more damage to Frozen targets or when Fingers of Frost "
        .. "treats the target as Frozen. 8 second cooldown, so Fingers of Frost procs are spent "
        .. "on it rather than spamming it.",
})

tabDamage:Slider({
    text = "Ice Lance at this many Fingers of Frost",
    var = "mfro_fof_stacks", min = 1, max = 2, step = 1, default = 2,
    percentage = false,
    tooltip = "Method: Ice Lance with 2 stacks of Fingers of Frost, or 1 stack if a Frostbolt is "
        .. "currently in flight (the incoming bolt could otherwise waste a proc at the cap).",
})

tabDamage:Checkbox({
    text = "...or 1 stack with a Frostbolt in flight",
    var = "mfro_fof_flight", default = true,
    tooltip = "The 'in flight' test is approximate: a Frostbolt cast whose cast time has ended in "
        .. "the last 1.2 s. It is derived from when the cast was issued, not read from the "
        .. "client.",
})

tabDamage:Checkbox({
    text = "Ice Lance on a Frozen target",
    var = "mfro_lance_frozen", default = true,
    tooltip = "Method: Ice Lance with Fingers of Frost or a Frozen target. A target is treated as "
        .. "Frozen only when a Frost Nova or Frostbite debuff of yours is positively seen on it.",
})

tabDamage:Checkbox({
    text = "Cone of Cold on Winter's Chill",
    var = "mfro_coc", default = true,
    tooltip = "Method: with 5 stacks of Winter's Chill (applied by Frostbolt and Fingers of Frost "
        .. "Ice Lances) Cone of Cold deals +20 percent plus 7 percent of spell damage per stack. "
        .. "Not used in the Incineration pure ST build.",
})

tabDamage:Slider({
    text = "Cone of Cold at this many Winter's Chill",
    var = "mfro_coc_stacks", min = 1, max = 5, step = 1, default = 5,
    percentage = false,
    tooltip = "Stacks of Winter's Chill on the target before the single-target Cone.",
})

tabDamage:Checkbox({
    text = "Arcane Missiles on Missile Barrage",
    var = "mfro_barrage", default = true,
    tooltip = "A Missile Barrage proc makes Missiles fast and free. Used in the Incineration and "
        .. "Dungeon builds, placed above Frostbolt. Never cast without the proc.",
})

tabDamage:Checkbox({
    text = "Finish with instants",
    var = "mfro_finish", default = true,
    tooltip = "Method: Fire Blast, then Ice Lance, if the fight ends before a Frostbolt cast would. "
        .. "Needs a readable time-to-die.",
})

tabDamage:Checkbox({
    text = "Instants while moving",
    var = "mfro_move_filler", default = true,
    tooltip = "Frostbolt cannot be cast on the move. With this on, Fire Blast and then Ice Lance "
        .. "are used while you are moving instead of nothing. Method: Ice Lance is instant and "
        .. "good while moving.",
})

tabDamage:Checkbox({
    text = "Frost Nova to Freeze for Ice Lance",
    var = "mfro_nova_freeze", default = false,
    tooltip = "Method: Frost Nova creates Frozen targets for Ice Lance and Shatter, so use it "
        .. "deliberately. OFF by default because it roots what the tank is moving. When on: an "
        .. "enemy is in melee, no Fingers of Frost, Ice Lance is ready - Nova, then Lance.",
})

tabDamage:Checkbox({
    text = "Cold Snap to reset Ice Block",
    var = "mfro_cold_snap", default = true,
    tooltip = "Method: Cold Snap resets the cooldown on Ice Block, effectively a second one. Used "
        .. "only when Ice Block is on cooldown, you are below the Ice Block health line and it "
        .. "is not active.",
})

tabDamage:Checkbox({
    text = "Blizzard in AoE",
    var = "mfro_blizzard", default = true,
    tooltip = "Ground-targeted at your target. A channel: it is never interrupted by the rotation, "
        .. "and it is not started while moving.",
})

tabDamage:Slider({
    text = "Blizzard from this many enemies",
    var = "mfro_bliz_adds", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "Hostiles close to you before Blizzard is considered.",
})

tabDamage:Checkbox({
    text = "Flamestrike in AoE",
    var = "mfro_flamestrike", default = false,
    tooltip = "Method: Flamestrike first in AoE 'assuming it is safe' - high threat generation, so "
        .. "OFF by default.",
})

tabDamage:Slider({
    text = "Flamestrike from this many enemies",
    var = "mfro_flame_adds", min = 2, max = 8, step = 1, default = 4,
    percentage = false,
    tooltip = "Hostiles close to you before Flamestrike is considered.",
})

tabDamage:Checkbox({
    text = "Arcane Explosion in AoE",
    var = "mfro_explosion", default = true,
    tooltip = "Last in Method's AoE list: used when the bigger spells are cooling down and mana "
        .. "allows.",
})

tabDamage:Sep()
tabDamage:Text({ text = "Area damage", header = true, size = 13 })

tabDamage:Checkbox({
    text = "Use AoE",
    var = "mfro_aoe", default = true,
    tooltip = "Switches to the area rotation when enough hostiles are close. Method: in AoE just "
        .. "spam Arcane Explosion; Flamestrike and Blizzard are optional because they generate a "
        .. "lot of threat.",
})

tabDamage:Slider({
    text = "AoE from this many enemies",
    var = "mfro_aoe_adds", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "How many hostiles must be close before the area rotation takes over.",
})

tabDamage:Slider({
    text = "Count enemies within",
    var = "mfro_aoe_range", min = 5, max = 20, step = 1, default = 10,
    percentage = false, valueType = "yd",
    tooltip = "Radius for the AoE count and the Frost Nova check. An enemy whose distance cannot be "
        .. "read is NOT counted, so this can only under-count.",
})

-- === MANA ==================================================================

local tabMana = ui:Tab("Mana")
tabMana:Checkbox({
    text = "Use a mana gem",
    var = "mfro_use_gem", default = true,
    tooltip = "Uses the best gem you hold when mana drops to the threshold below. Off the global "
        .. "cooldown, shared 2-minute cooldown, so it is spent as soon as it is worth it rather "
        .. "than saved.",
})

tabMana:Slider({
    text = "Use gem at or below",
    var = "mfro_gem_mana", min = 10, max = 100, step = 5, default = 80,
    percentage = true,
    tooltip = "Method: Mana Ruby at under 80% mana (Arcane and Frost; Fire as well). Lower this if "
        .. "you would rather hold it for an emergency.",
})

tabMana:Checkbox({
    text = "Evocation",
    var = "mfro_evocation", default = true,
    tooltip = "Channel Evocation to refill mana. Never while moving or with an enemy in melee range "
        .. "(it is a channel and you stand still), and only when the fight is long enough to pay "
        .. "it back.",
})

tabMana:Slider({
    text = "Evocation at or below",
    var = "mfro_evo_mana", min = 5, max = 50, step = 5, default = 20,
    percentage = true,
    tooltip = "Mana percentage at which Evocation is considered.",
})

tabMana:Slider({
    text = "Evocation only if the fight lasts",
    var = "mfro_evo_ttd", min = 0, max = 60, step = 5, default = 25,
    percentage = false, valueType = "s",
    tooltip = "Seconds of fight left required to start Evocation (Method: more than 20 s left). If "
        .. "the time-to-die cannot be read, the 'unknown fight is long' switch decides.",
})

tabMana:Checkbox({
    text = "Shoot (wand)",
    var = "mfro_wand", default = true,
    tooltip = "Free damage while mana comes back. Gated on MANA, not on 'everything above failed': "
        .. "a nuke being uncastable this instant because it is mid-global is not a reason to "
        .. "wand. Needs a wand equipped.",
})

tabMana:Slider({
    text = "Wand at or below",
    var = "mfro_wand_mana", min = 0, max = 60, step = 5, default = 20,
    percentage = true,
    tooltip = "Mana percentage under which the rotation falls back to the wand when nothing better "
        .. "is castable.",
})

tabMana:Slider({
    text = "Never start a nuke below",
    var = "mfro_mana_floor", min = 0, max = 50, step = 5, default = 5,
    percentage = true,
    tooltip = "Hard mana floor for the filler nuke. Below it the rotation prefers the gem, "
        .. "Evocation and the wand.",
})

tabMana:Checkbox({
    text = "Unknown fight length counts as long",
    var = "mfro_unknown_ttd_long", default = true,
    tooltip = "Time-to-die is an estimate and often cannot be read at the start of a fight. On: an "
        .. "unreadable time-to-die lets cooldowns, Ice Barrier and Evocation go ahead (a boss- "
        .. "style fight). Off: they wait until an estimate exists.",
})

-- === SURVIVAL ==============================================================

local tabSurvival = ui:Tab("Survival")
tabSurvival:Checkbox({
    text = "Ice Block",
    var = "mfro_ice_block", default = true,
    tooltip = "Total immunity for 10 s; last-ditch, so the threshold sits well below everything "
        .. "else. Only fires if you have the talent (Known is checked). It ends the damage, it "
        .. "does not win the fight.",
})

tabSurvival:Slider({
    text = "Ice Block below health",
    var = "mfro_ice_block_hp", min = 5, max = 50, step = 5, default = 25,
    percentage = true,
    tooltip = "Health at or below which Ice Block is used.",
})

tabSurvival:Checkbox({
    text = "Mana Shield",
    var = "mfro_mana_shield", default = false,
    tooltip = "Pays MANA for health. OFF by default: mana is what kills things, and a shield bought "
        .. "with it turns a health problem into being out of mana AND low. Gated on mana to "
        .. "spare.",
})

tabSurvival:Slider({
    text = "Mana Shield below health",
    var = "mfro_ms_hp", min = 5, max = 90, step = 5, default = 40,
    percentage = true,
    tooltip = "Health at or below which the shield goes up.",
})

tabSurvival:Slider({
    text = "Only shield while mana above",
    var = "mfro_ms_mana", min = 0, max = 100, step = 5, default = 40,
    percentage = true,
    tooltip = "Mana floor for the shield.",
})

tabSurvival:Checkbox({
    text = "Frost Nova when mobbed",
    var = "mfro_frost_nova", default = true,
    tooltip = "Roots whatever is in melee so you can walk away or keep casting. Fires only when "
        .. "enough hostiles are on top of you, since it is a global and a cooldown.",
})

tabSurvival:Checkbox({
    text = "Nova only when I am not in a group",
    var = "mfro_nova_solo", default = true,
    tooltip = "In a group the tank holds the mobs, and a Frost Nova on every pull roots what the "
        .. "tank is trying to move. On: the defensive Nova fires only while solo. Off: it fires "
        .. "in a group too.",
})

tabSurvival:Slider({
    text = "Nova from this many in melee",
    var = "mfro_nova_adds", min = 1, max = 5, step = 1, default = 1,
    percentage = false,
    tooltip = "How many hostiles must be close before Frost Nova is worth a global.",
})

tabSurvival:Checkbox({
    text = "Counterspell",
    var = "mfro_counterspell", default = true,
    tooltip = "Interrupts a casting or channelling target (the framework decides what is stoppable; "
        .. "unknown counts as yes). Method: very useful against casters.",
})

tabSurvival:Slider({
    text = "Interrupt a cast with at most this long left",
    var = "mfro_cs_at", min = 1, max = 10, step = 1, default = 10,
    percentage = false, valueType = "s",
    tooltip = "Counterspell only if the cast has no more than this many seconds remaining. 10 means "
        .. "any cast.",
})

-- === UTILITY ===============================================================

local tabUtility = ui:Tab("Utility")
tabUtility:Dropdown({
    text = "Armour",
    var = "mfro_armour", default = "mage",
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
    var = "mfro_armour_on", default = true,
    tooltip = "Re-applies armour out of combat when it is missing. An UNREADABLE buff is 'cannot "
        .. "tell' and is left alone: treating unknown as missing would re-cast every tick and "
        .. "starve everything below it.",
})

tabUtility:Checkbox({
    text = "Arcane Intellect / Brilliance",
    var = "mfro_intellect", default = true,
    tooltip = "Kept up out of combat. Brilliance (the group version) replaces Intellect once "
        .. "learned; they share one slot so either satisfies the other.",
})

tabUtility:Checkbox({
    text = "Conjure Water",
    var = "mfro_conj_water", default = true,
    tooltip = "Conjures out of combat, standing still, when you hold fewer than the count below. An "
        .. "unreadable bag count skips rather than conjuring for ever.",
})

tabUtility:Slider({
    text = "Keep this much water",
    var = "mfro_water_n", min = 0, max = 40, step = 5, default = 20,
    percentage = false,
    tooltip = "Conjure until you hold this many. 0 stops conjuring water entirely.",
})

tabUtility:Checkbox({
    text = "Conjure Food",
    var = "mfro_conj_food", default = true,
    tooltip = "As Conjure Water, for food.",
})

tabUtility:Slider({
    text = "Keep this much food",
    var = "mfro_food_n", min = 0, max = 40, step = 5, default = 20,
    percentage = false,
    tooltip = "Conjure until you hold this many. 0 stops.",
})

tabUtility:Checkbox({
    text = "Conjure a mana gem",
    var = "mfro_conj_gem", default = true,
    tooltip = "When you hold NO mana gem (Agate, Jade, Citrine or Ruby) conjure the best you know, "
        .. "out of combat and standing still. Method has you use the gem as a core mana tool, so "
        .. "an empty pocket is a rotation hole.",
})

-- === TARGETING =============================================================

local tabTargeting = ui:Tab("Targeting")
tabTargeting:Checkbox({
    text = "Engage what attacks me or my party",
    var = "mfro_auto_engage", default = true,
    tooltip = "Targets whatever is attacking you, then runs the normal priority on it. Checked "
        .. "before the combat gate on purpose: when a party member pulls you are not in combat "
        .. "yet. Grey (tapped) mobs are skipped according to Settings > Combat, not this panel.",
})

tabTargeting:Checkbox({
    text = "Defend party members too",
    var = "mfro_engage_party", default = true,
    tooltip = "Include party1-4 when looking for something to engage. Untick to only answer things "
        .. "attacking you personally.",
})

tabTargeting:Slider({
    text = "Respect my target clear for",
    var = "mfro_engage_clear", min = 0, max = 20, step = 1, default = 5,
    percentage = false, valueType = "s",
    tooltip = "When YOU clear your target the rotation stops re-acquiring for this long so you can "
        .. "run away. A target that vanishes because the mob DIED does not count.",
})

tabTargeting:Checkbox({
    text = "Only turn me to face when I am attacked",
    var = "mfro_face_attacked", default = true,
    tooltip = "The rotation normally turns the character to face a target before casting. With this "
        .. "on it only does that while something is actually attacking you. If it cannot tell "
        .. "(nameplates off) it turns you anyway, because refusing would stall the rotation "
        .. "silently.",
})

tabTargeting:Slider({
    text = "Open fire inside",
    var = "mfro_open_range", min = 20, max = 40, step = 1, default = 30,
    percentage = false, valueType = "yd",
    tooltip = "Out of combat, a live hostile closer than this skips the buff housekeeping and goes "
        .. "straight to the damage list, so a caster opens at range instead of waiting for the "
        .. "mob to arrive. A distance that will not read is not 'close'.",
})

return ui
