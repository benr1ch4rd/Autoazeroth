-- Mage Fire (Forever) -- gui.lua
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

local ui, settings, cmd = AA.UI:New("Mage Fire (Forever)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd

-- === BUILD ===============================================================

local tabBuild = ui:Tab("Build")
if AA.ClassicTalentView then AA.ClassicTalentView.AddTabFromNs(tabBuild, "MAGE", ns) end
tabBuild:Text({ text = "Recommended talents (Method WoW Forever, patch 1.60.1, 51 points)", header = true, size = 14 })
tabBuild:Text({ text = "Fireball / Arcane: 16/32/3 - Ignite 5/5, Incineration 5/5, Accelerant 5/5, Critical Mass 3/3, Fire Power 3/3," })
tabBuild:Text({ text = "Improved Scorch 3/3, Master of Elements 3/3, Combustion, Pyroblast, Heating Up, Improved Fire Blast 2/2;" })
tabBuild:Text({ text = "Arcane: Blast, Missile Barrage 2/2, Concentration 5/5, Channeling 5/5, Subtlety 2/2, Meditation 1/3; Precision 3/3." })
tabBuild:Text({ text = "Frostfire + Shatter: 0/29/22 - Fire core (no Combustion, Master of Elements 1/3) plus Fingers of Frost 2/2," })
tabBuild:Text({ text = "Ice Lance, Shatter 3/3, Ice Block, Frostbite 2/3, Ice Shards 5/5, Frost Channeling 3/3, Frost Warding 2/2, Precision 3/3." })
tabBuild:Text({ text = "The point-by-point order is in talents.lua in this folder." })
tabBuild:Sep()
tabBuild:Text({ text = "Priority in one line", header = true, size = 14 })
tabBuild:Text({ text = "Combustion (5 Fire Vulnerability) > Blast (keep 1 stack) > Pyroblast (3 Heating Up) > Scorch (Fire Vulnerability) > Fire Blast >" })
tabBuild:Text({ text = "Missiles (Barrage) > Scorch (Fire Blast soon) > Fireball. Frostfire build: Fire Blast / Frostfire Bolt on Fingers of Frost." })

tabBuild:Dropdown({
    text = "Rotation build",
    var = "mfir_build", default = "auto",
    options = {
        { value = "auto", label = "Auto - Frostfire if you know Ice Lance" },
        { value = "fireball", label = "Fireball / Arcane" },
        { value = "frostfire", label = "Frostfire + Shatter" },
    },
    tooltip = "Which of Method's two builds the priority follows. Fireball / Arcane keeps one "
        .. "Arcane Blast stack up and fills with Fireball; Frostfire + Shatter fills with "
        .. "Frostfire Bolt and spends Fingers of Frost on Fire Blast. Auto picks Frostfire when "
        .. "you know Ice Lance (that talent is the entry to Fingers of Frost).",
})

-- === DAMAGE ================================================================

local tabDamage = ui:Tab("Damage")
tabDamage:Text({ text = "Fire priority", header = true, size = 13 })

tabDamage:Checkbox({
    text = "Maintain Improved Scorch (Fire Vulnerability)",
    var = "mfir_scorch", default = true,
    tooltip = "Method: Scorch to keep 5 stacks of Fire Vulnerability. It is a large share of the "
        .. "spec's damage, which is also why the spec is bad at target swapping.",
})

tabDamage:Slider({
    text = "Keep Fire Vulnerability at",
    var = "mfir_fv_stacks", min = 1, max = 5, step = 1, default = 5,
    percentage = false,
    tooltip = "Stacks to maintain on the target before Scorch gives way to the rest of the list.",
})

tabDamage:Slider({
    text = "Refresh Fire Vulnerability under",
    var = "mfir_fv_refresh", min = 1, max = 15, step = 1, default = 5,
    percentage = false, valueType = "s",
    tooltip = "Method: Scorch when the debuff has under 5 s left. Skipped when the remaining time "
        .. "cannot be read.",
})

tabDamage:Slider({
    text = "Only keep it up if the fight lasts",
    var = "mfir_fv_min_ttd", min = 0, max = 40, step = 2, default = 8,
    percentage = false, valueType = "s",
    tooltip = "Skip the Scorch maintenance on a mob that will be dead before it pays off. If time- "
        .. "to-die is unreadable the 'unknown fight is long' switch decides.",
})

tabDamage:Checkbox({
    text = "Pyroblast on Heating Up",
    var = "mfir_pyro", default = true,
    tooltip = "Method: Pyroblast with 3 stacks of Heating Up. Each stack cuts the cast by 25 "
        .. "percent; non-periodic crits from Fireball, Frostfire Bolt, Fire Blast and Scorch "
        .. "build it.",
})

tabDamage:Slider({
    text = "Pyroblast at this many Heating Up",
    var = "mfir_pyro_hu", min = 1, max = 3, step = 1, default = 3,
    percentage = false,
    tooltip = "Stacks of Heating Up before Pyroblast is cast.",
})

tabDamage:Checkbox({
    text = "Fire Blast on cooldown",
    var = "mfir_fire_blast", default = true,
    tooltip = "Method: Fire Blast as soon as it is ready - it adds a Heating Up stack and Improved "
        .. "Fire Blast gives it 15 more yards of range.",
})

tabDamage:Checkbox({
    text = "Combustion",
    var = "mfir_combustion", default = true,
    tooltip = "Method: Combustion when the target has 5 stacks of Fire Vulnerability, alongside "
        .. "racials, potions and lust. Held until then, and only if the fight lasts. Only in the "
        .. "Fireball / Arcane build (it is taken there).",
})

tabDamage:Slider({
    text = "Combustion at this many Fire Vulnerability",
    var = "mfir_comb_stacks", min = 1, max = 5, step = 1, default = 5,
    percentage = false,
    tooltip = "Stacks of Fire Vulnerability on the target before Combustion is pressed.",
})

tabDamage:Checkbox({
    text = "Keep one Arcane Blast stack up",
    var = "mfir_ab_keep", default = true,
    tooltip = "Fireball / Arcane build: Arcane Blast keeps its spell damage buff up, which makes "
        .. "crits (Pyroblast above all) hit very hard. One cast whenever the buff is missing or "
        .. "about to lapse.",
})

tabDamage:Slider({
    text = "Refresh the Blast buff under",
    var = "mfir_ab_window", min = 0.5, max = 4, step = 0.5, default = 1.5,
    percentage = false, valueType = "s",
    tooltip = "Method: Arcane Blast with under 1.5 s left on the buff (and, first, with 3 Heating "
        .. "Up stacks). Skipped when the remaining time cannot be read.",
})

tabDamage:Checkbox({
    text = "Arcane Missiles on Missile Barrage",
    var = "mfir_missiles", default = true,
    tooltip = "Fireball / Arcane build: a Missile Barrage proc makes Missiles fast and free. Never "
        .. "cast without the proc.",
})

tabDamage:Checkbox({
    text = "Scorch while Fire Blast comes back",
    var = "mfir_scorch_fb", default = true,
    tooltip = "Method: Scorch if Fire Blast will be ready after the cast - a quick crit chance for "
        .. "Heating Up that does not delay the next Fire Blast.",
})

tabDamage:Checkbox({
    text = "Frostfire Bolt",
    var = "mfir_ffb", default = true,
    tooltip = "Frostfire + Shatter build: Frostfire Bolt is the filler and the Fingers of Frost "
        .. "spender (it counts as Fire and Frost, so both trees help it).",
})

tabDamage:Checkbox({
    text = "Fire Blast on Fingers of Frost",
    var = "mfir_fb_fof", default = true,
    tooltip = "Frostfire + Shatter build: Fire Blast first while a Fingers of Frost stack is up, so "
        .. "the instant hit uses the Shatter bonus.",
})

tabDamage:Slider({
    text = "...at this many Fingers of Frost",
    var = "mfir_fof_fb", min = 1, max = 2, step = 1, default = 1,
    percentage = false,
    tooltip = "Method: Fire Blast with 1 stack of Fingers of Frost, or 2 while a Frostfire Bolt is "
        .. "in the air.",
})

tabDamage:Checkbox({
    text = "Ice Lance while moving",
    var = "mfir_lance_move", default = true,
    tooltip = "Frostfire + Shatter build, standing still is not possible: spend a Fingers of Frost "
        .. "stack on instant Ice Lance instead of nothing.",
})

tabDamage:Checkbox({
    text = "Scorch rank 1 at low mana",
    var = "mfir_scorch_low", default = true,
    tooltip = "Method: Scorch (Rank 1) with low mana and no Clearcasting. The cheapest damage on "
        .. "the bar, so the rotation keeps casting while a gem or Evocation comes round.",
})

tabDamage:Slider({
    text = "Low mana means at or below",
    var = "mfir_scorch_low_mana", min = 5, max = 40, step = 5, default = 15,
    percentage = true,
    tooltip = "Mana percentage under which the main nuke is replaced by Scorch rank 1.",
})

tabDamage:Checkbox({
    text = "Blast Wave in AoE",
    var = "mfir_blast_wave", default = true,
    tooltip = "Method: Blast Wave is an AoE daze that helps on dungeon packs. Centred on you, so it "
        .. "fires only with enemies close.",
})

tabDamage:Slider({
    text = "Blast Wave from this many enemies",
    var = "mfir_bw_adds", min = 1, max = 6, step = 1, default = 2,
    percentage = false,
    tooltip = "Hostiles close to you before Blast Wave is pressed.",
})

tabDamage:Checkbox({
    text = "Flamestrike in AoE",
    var = "mfir_flamestrike", default = true,
    tooltip = "Ground-targeted at your target. Long cast and high threat, so it only fires from the "
        .. "count below.",
})

tabDamage:Slider({
    text = "Flamestrike from this many enemies",
    var = "mfir_flame_adds", min = 2, max = 8, step = 1, default = 4,
    percentage = false,
    tooltip = "Hostiles close to you before Flamestrike is considered.",
})

tabDamage:Checkbox({
    text = "Arcane Explosion in AoE",
    var = "mfir_explosion", default = true,
    tooltip = "Fireball / Arcane build only: spammed when enough enemies are close and mana allows.",
})

tabDamage:Sep()
tabDamage:Text({ text = "Area damage", header = true, size = 13 })

tabDamage:Checkbox({
    text = "Use AoE",
    var = "mfir_aoe", default = true,
    tooltip = "Switches to the area rotation when enough hostiles are close. Method: in AoE just "
        .. "spam Arcane Explosion; Flamestrike and Blizzard are optional because they generate a "
        .. "lot of threat.",
})

tabDamage:Slider({
    text = "AoE from this many enemies",
    var = "mfir_aoe_adds", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "How many hostiles must be close before the area rotation takes over.",
})

tabDamage:Slider({
    text = "Count enemies within",
    var = "mfir_aoe_range", min = 5, max = 20, step = 1, default = 10,
    percentage = false, valueType = "yd",
    tooltip = "Radius for the AoE count and the Frost Nova check. An enemy whose distance cannot be "
        .. "read is NOT counted, so this can only under-count.",
})

-- === MANA ==================================================================

local tabMana = ui:Tab("Mana")
tabMana:Checkbox({
    text = "Use a mana gem",
    var = "mfir_use_gem", default = true,
    tooltip = "Uses the best gem you hold when mana drops to the threshold below. Off the global "
        .. "cooldown, shared 2-minute cooldown, so it is spent as soon as it is worth it rather "
        .. "than saved.",
})

tabMana:Slider({
    text = "Use gem at or below",
    var = "mfir_gem_mana", min = 10, max = 100, step = 5, default = 80,
    percentage = true,
    tooltip = "Method: Mana Ruby at under 80% mana (Arcane and Frost; Fire as well). Lower this if "
        .. "you would rather hold it for an emergency.",
})

tabMana:Checkbox({
    text = "Evocation",
    var = "mfir_evocation", default = true,
    tooltip = "Channel Evocation to refill mana. Never while moving or with an enemy in melee range "
        .. "(it is a channel and you stand still), and only when the fight is long enough to pay "
        .. "it back.",
})

tabMana:Slider({
    text = "Evocation at or below",
    var = "mfir_evo_mana", min = 5, max = 50, step = 5, default = 10,
    percentage = true,
    tooltip = "Mana percentage at which Evocation is considered.",
})

tabMana:Slider({
    text = "Evocation only if the fight lasts",
    var = "mfir_evo_ttd", min = 0, max = 60, step = 5, default = 20,
    percentage = false, valueType = "s",
    tooltip = "Seconds of fight left required to start Evocation (Method: more than 20 s left). If "
        .. "the time-to-die cannot be read, the 'unknown fight is long' switch decides.",
})

tabMana:Checkbox({
    text = "Shoot (wand)",
    var = "mfir_wand", default = true,
    tooltip = "Free damage while mana comes back. Gated on MANA, not on 'everything above failed': "
        .. "a nuke being uncastable this instant because it is mid-global is not a reason to "
        .. "wand. Needs a wand equipped.",
})

tabMana:Slider({
    text = "Wand at or below",
    var = "mfir_wand_mana", min = 0, max = 60, step = 5, default = 15,
    percentage = true,
    tooltip = "Mana percentage under which the rotation falls back to the wand when nothing better "
        .. "is castable.",
})

tabMana:Slider({
    text = "Never start a nuke below",
    var = "mfir_mana_floor", min = 0, max = 50, step = 5, default = 5,
    percentage = true,
    tooltip = "Hard mana floor for the filler nuke. Below it the rotation prefers the gem, "
        .. "Evocation and the wand.",
})

tabMana:Checkbox({
    text = "Unknown fight length counts as long",
    var = "mfir_unknown_ttd_long", default = true,
    tooltip = "Time-to-die is an estimate and often cannot be read at the start of a fight. On: an "
        .. "unreadable time-to-die lets cooldowns, Ice Barrier and Evocation go ahead (a boss- "
        .. "style fight). Off: they wait until an estimate exists.",
})

tabMana:Slider({
    text = "Big cooldowns only if the fight lasts",
    var = "mfir_cd_ttd", min = 0, max = 60, step = 5, default = 15,
    percentage = false, valueType = "s",
    tooltip = "Seconds of fight left required before a major cooldown is spent (Arcane Power, "
        .. "Combustion). Stops a 10-second trash mob eating a 3-minute button.",
})

-- === SURVIVAL ==============================================================

local tabSurvival = ui:Tab("Survival")
tabSurvival:Checkbox({
    text = "Ice Block",
    var = "mfir_ice_block", default = true,
    tooltip = "Total immunity for 10 s; last-ditch, so the threshold sits well below everything "
        .. "else. Only fires if you have the talent (Known is checked). It ends the damage, it "
        .. "does not win the fight.",
})

tabSurvival:Slider({
    text = "Ice Block below health",
    var = "mfir_ice_block_hp", min = 5, max = 50, step = 5, default = 20,
    percentage = true,
    tooltip = "Health at or below which Ice Block is used.",
})

tabSurvival:Checkbox({
    text = "Mana Shield",
    var = "mfir_mana_shield", default = false,
    tooltip = "Pays MANA for health. OFF by default: mana is what kills things, and a shield bought "
        .. "with it turns a health problem into being out of mana AND low. Gated on mana to "
        .. "spare.",
})

tabSurvival:Slider({
    text = "Mana Shield below health",
    var = "mfir_ms_hp", min = 5, max = 90, step = 5, default = 40,
    percentage = true,
    tooltip = "Health at or below which the shield goes up.",
})

tabSurvival:Slider({
    text = "Only shield while mana above",
    var = "mfir_ms_mana", min = 0, max = 100, step = 5, default = 40,
    percentage = true,
    tooltip = "Mana floor for the shield.",
})

tabSurvival:Checkbox({
    text = "Frost Nova when mobbed",
    var = "mfir_frost_nova", default = true,
    tooltip = "Roots whatever is in melee so you can walk away or keep casting. Fires only when "
        .. "enough hostiles are on top of you, since it is a global and a cooldown.",
})

tabSurvival:Checkbox({
    text = "Nova only when I am not in a group",
    var = "mfir_nova_solo", default = true,
    tooltip = "In a group the tank holds the mobs, and a Frost Nova on every pull roots what the "
        .. "tank is trying to move. On: the defensive Nova fires only while solo. Off: it fires "
        .. "in a group too.",
})

tabSurvival:Slider({
    text = "Nova from this many in melee",
    var = "mfir_nova_adds", min = 1, max = 5, step = 1, default = 1,
    percentage = false,
    tooltip = "How many hostiles must be close before Frost Nova is worth a global.",
})

tabSurvival:Checkbox({
    text = "Counterspell",
    var = "mfir_counterspell", default = true,
    tooltip = "Interrupts a casting or channelling target (the framework decides what is stoppable; "
        .. "unknown counts as yes). Method: very useful against casters.",
})

tabSurvival:Slider({
    text = "Interrupt a cast with at most this long left",
    var = "mfir_cs_at", min = 1, max = 10, step = 1, default = 10,
    percentage = false, valueType = "s",
    tooltip = "Counterspell only if the cast has no more than this many seconds remaining. 10 means "
        .. "any cast.",
})

-- === UTILITY ===============================================================

local tabUtility = ui:Tab("Utility")
tabUtility:Dropdown({
    text = "Armour",
    var = "mfir_armour", default = "mage",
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
    var = "mfir_armour_on", default = true,
    tooltip = "Re-applies armour out of combat when it is missing. An UNREADABLE buff is 'cannot "
        .. "tell' and is left alone: treating unknown as missing would re-cast every tick and "
        .. "starve everything below it.",
})

tabUtility:Checkbox({
    text = "Arcane Intellect / Brilliance",
    var = "mfir_intellect", default = true,
    tooltip = "Kept up out of combat. Brilliance (the group version) replaces Intellect once "
        .. "learned; they share one slot so either satisfies the other.",
})

tabUtility:Checkbox({
    text = "Conjure Water",
    var = "mfir_conj_water", default = true,
    tooltip = "Conjures out of combat, standing still, when you hold fewer than the count below. An "
        .. "unreadable bag count skips rather than conjuring for ever.",
})

tabUtility:Slider({
    text = "Keep this much water",
    var = "mfir_water_n", min = 0, max = 40, step = 5, default = 20,
    percentage = false,
    tooltip = "Conjure until you hold this many. 0 stops conjuring water entirely.",
})

tabUtility:Checkbox({
    text = "Conjure Food",
    var = "mfir_conj_food", default = true,
    tooltip = "As Conjure Water, for food.",
})

tabUtility:Slider({
    text = "Keep this much food",
    var = "mfir_food_n", min = 0, max = 40, step = 5, default = 20,
    percentage = false,
    tooltip = "Conjure until you hold this many. 0 stops.",
})

tabUtility:Checkbox({
    text = "Conjure a mana gem",
    var = "mfir_conj_gem", default = true,
    tooltip = "When you hold NO mana gem (Agate, Jade, Citrine or Ruby) conjure the best you know, "
        .. "out of combat and standing still. Method has you use the gem as a core mana tool, so "
        .. "an empty pocket is a rotation hole.",
})

-- === TARGETING =============================================================

local tabTargeting = ui:Tab("Targeting")
tabTargeting:Checkbox({
    text = "Engage what attacks me or my party",
    var = "mfir_auto_engage", default = true,
    tooltip = "Targets whatever is attacking you, then runs the normal priority on it. Checked "
        .. "before the combat gate on purpose: when a party member pulls you are not in combat "
        .. "yet. Grey (tapped) mobs are skipped according to Settings > Combat, not this panel.",
})

tabTargeting:Checkbox({
    text = "Defend party members too",
    var = "mfir_engage_party", default = true,
    tooltip = "Include party1-4 when looking for something to engage. Untick to only answer things "
        .. "attacking you personally.",
})

tabTargeting:Slider({
    text = "Respect my target clear for",
    var = "mfir_engage_clear", min = 0, max = 20, step = 1, default = 5,
    percentage = false, valueType = "s",
    tooltip = "When YOU clear your target the rotation stops re-acquiring for this long so you can "
        .. "run away. A target that vanishes because the mob DIED does not count.",
})

tabTargeting:Checkbox({
    text = "Only turn me to face when I am attacked",
    var = "mfir_face_attacked", default = true,
    tooltip = "The rotation normally turns the character to face a target before casting. With this "
        .. "on it only does that while something is actually attacking you. If it cannot tell "
        .. "(nameplates off) it turns you anyway, because refusing would stall the rotation "
        .. "silently.",
})

tabTargeting:Slider({
    text = "Open fire inside",
    var = "mfir_open_range", min = 20, max = 40, step = 1, default = 30,
    percentage = false, valueType = "yd",
    tooltip = "Out of combat, a live hostile closer than this skips the buff housekeeping and goes "
        .. "straight to the damage list, so a caster opens at range instead of waiting for the "
        .. "mob to arrive. A distance that will not read is not 'close'.",
})

return ui
