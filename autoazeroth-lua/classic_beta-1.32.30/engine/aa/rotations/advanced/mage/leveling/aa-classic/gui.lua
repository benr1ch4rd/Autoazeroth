-- Mage Levelling (Classic) -- gui.lua
-- LOADS SECOND, between spells.lua and actor.lua. The settings window.
--
-- === EVERY VAR HERE IS READ BY actor.lua, AND VICE VERSA =================
--
-- Checked in both directions. A settings box wired to nothing is worse than a
-- missing control: the user moves it, nothing happens, and the rotation looks
-- broken rather than unconfigured.
--
-- === WHERE THE ONE-SLOT CHOICES ARE DROPDOWNS ============================
--
-- Armour and the main nuke are DROPDOWNS, not toggles, and for the same reason
-- the warlock's curses are: they are mutually exclusive in the game, and a set
-- of checkboxes would let you tick two and then watch them fight. A dropdown
-- makes the exclusivity visible in the panel instead of surprising.
--
-- === WHAT IS DELIBERATELY NOT HERE =======================================
--
-- Grey-mob targeting. That moved to Settings -> Combat ("Never target grey
-- (tapped) mobs") because it is bot-wide policy, not a per-class preference --
-- owner, 2026-09-23: "the grey mobs toggle should be settings -> combat rather
-- than rotation". aa/classic/framework.lua reads it through Classic.MayTarget,
-- so this rotation honours it without owning a control for it.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then return end

-- A settings window for a rotation that cannot run is noise in the panel.
local okClass, class = pcall(function()
    return C.player and C.player.class
end)
if okClass and type(class) == "string" and class ~= "MAGE" then return end

local ui, settings, cmd = AA.UI:New("Mage Levelling (Classic)")
if not ui then return end

ns.settings = settings
ns.cmd = cmd

-- === DAMAGE ==============================================================

local tabDmg = ui:Tab("Damage")

tabDmg:Text({ text = "Main nuke", header = true, size = 13 })

tabDmg:Dropdown({
    text = "Primary nuke",
    var = "mage_nuke", default = "frostbolt",
    options = {
        { value = "frostbolt", label = "Frostbolt - slows, safer" },
        { value = "fireball",  label = "Fireball - more damage" },
    },
    tooltip = "FROSTBOLT IS THE LEVELLING DEFAULT, and not because of damage. "
        .. "The slow means fewer melee swings actually land on you, which is "
        .. "worth more than Fireball's throughput when you have no healer and "
        .. "no pet.\\n\\nFireball wins once something else is holding the mob.\\n\\n"
        .. "Falls back to whichever is trained if your pick is not yet.",
})
tabDmg:Slider({
    text = "Mana floor for casting",
    var = "mage_mana_floor", min = 0, max = 100, step = 5, default = 20,
    percentage = true,
    tooltip = "Below this the rotation stops spending mana on nukes and falls "
        .. "through to Scorch and then the wand while it regenerates.",
})

tabDmg:Checkbox({
    text = "Fire Blast",
    var = "mage_fire_blast", default = true,
    tooltip = "Instant, short cooldown, and the only damage you have while "
        .. "moving. Gated on the mana floor -- it is cheap, not free, and "
        .. "burning the last of the bar on it leaves nothing for a real cast.",
})
tabDmg:Checkbox({
    text = "Scorch",
    var = "mage_scorch", default = true,
    tooltip = "Cheaper than the main nuke, so it is what keeps damage going as "
        .. "the bar empties instead of dropping straight to the wand.",
})
tabDmg:Checkbox({
    text = "Shoot (wand)",
    var = "mage_wand", default = true,
    tooltip = "Costs no mana, so it carries the fight whenever mana is the "
        .. "constraint.\\n\\nGATED ON MANA, not on 'everything above failed'. A "
        .. "nuke being uncastable this instant because it is mid-global is a "
        .. "different statement from 'we cannot afford to cast', and only the "
        .. "second is a reason to wand -- getting that wrong is what made the "
        .. "warlock wand through a nearly full mana bar.",
})

tabDmg:Sep()
tabDmg:Text({ text = "Area damage", header = true, size = 13 })

tabDmg:Checkbox({
    text = "Use AoE",
    var = "mage_aoe", default = true,
    tooltip = "Arcane Explosion, Blast Wave and Cone of Cold, in that order, "
        .. "whichever are trained.\\n\\nOnly above the add count below: Arcane "
        .. "Explosion into two mobs is worse than a Frostbolt into one, and it "
        .. "pulls everything that hears it.",
})
tabDmg:Slider({
    text = "AoE from this many enemies",
    var = "mage_aoe_min_adds", min = 2, max = 8, step = 1, default = 3,
    percentage = false,
    tooltip = "How many hostiles must be close before AoE is worth a global.",
})
tabDmg:Slider({
    text = "Count enemies within",
    var = "mage_aoe_range", min = 5, max = 20, step = 1, default = 10,
    percentage = false, valueType = "yd",
    tooltip = "The radius used for both the AoE count and the Frost Nova "
        .. "check. An enemy whose distance cannot be read is NOT counted -- "
        .. "this can only ever under-count, never invent an enemy that would "
        .. "trigger AoE into thin air.",
})

-- === SURVIVAL AND CONTROL ================================================

local tabUtil = ui:Tab("Utility")

tabUtil:Text({ text = "Staying alive", header = true, size = 14 })

tabUtil:Checkbox({
    text = "Frost Nova",
    var = "mage_frost_nova", default = true,
    tooltip = "The mage's actual defence: root whatever is in melee and walk "
        .. "away. Only cast when something is genuinely on top of you, since it "
        .. "is a global and a cooldown rather than free.",
})
tabUtil:Slider({
    text = "Nova from this many in melee",
    var = "mage_nova_min_adds", min = 1, max = 5, step = 1, default = 1,
    percentage = false,
    tooltip = "How many hostiles have to be close before Frost Nova fires.",
})

tabUtil:Checkbox({
    text = "Mana Shield",
    var = "mage_mana_shield", default = false,
    tooltip = "Pays MANA for health.\\n\\nOFF BY DEFAULT because that trade is "
        .. "usually bad while levelling: mana is what kills things, and a shield "
        .. "bought with it turns a health problem into being out of mana AND "
        .. "low. It is gated on having mana to spare for exactly that reason.",
})
tabUtil:Slider({
    text = "Mana Shield below health",
    var = "mage_mana_shield_hp", min = 5, max = 90, step = 5, default = 40,
    percentage = true,
    tooltip = "Health at or below which the shield goes up.",
})
tabUtil:Slider({
    text = "Only shield while mana above",
    var = "mage_mana_shield_mana", min = 0, max = 100, step = 5, default = 30,
    percentage = true,
    tooltip = "Mana floor for the shield. Without this it converts a health "
        .. "problem into two problems.",
})

tabUtil:Checkbox({
    text = "Ice Block",
    var = "mage_ice_block", default = true,
    tooltip = "Total immunity, and a full stop -- it ends the incoming damage "
        .. "rather than reducing it, and ends your damage too.\\n\\nLast-ditch, "
        .. "so its threshold sits well below everything else. It buys you the "
        .. "seconds to be saved or to run; it does not win the fight.",
})
tabUtil:Slider({
    text = "Ice Block below health",
    var = "mage_ice_block_hp", min = 5, max = 50, step = 5, default = 15,
    percentage = true,
    tooltip = "Health at or below which Ice Block is used.",
})

tabUtil:Checkbox({
    text = "Counterspell",
    var = "mage_counterspell", default = true,
    tooltip = "Interrupts a casting target. Cheap and almost always right while "
        .. "levelling -- a caster you silence is a caster not hitting you.",
})

tabUtil:Sep()
tabUtil:Text({ text = "Buffs and conjuring", header = true, size = 14 })

-- A DROPDOWN, NOT THREE TOGGLES: all three armours share one buff slot.
tabUtil:Dropdown({
    text = "Armour",
    var = "mage_armour", default = "auto",
    options = {
        { value = "auto",  label = "Auto - best you know" },
        { value = "frost", label = "Frost Armor" },
        { value = "ice",   label = "Ice Armor" },
        { value = "mage",  label = "Mage Armor" },
    },
    tooltip = "All three occupy the SAME buff slot, so this is a choice rather "
        .. "than three toggles that would overwrite each other.\\n\\nAuto takes "
        .. "the best one you have trained. A specific pick falls back down the "
        .. "chain rather than casting nothing if it is not trained yet.",
})
tabUtil:Checkbox({
    text = "Keep armour up",
    var = "mage_armour_enabled", default = true,
    tooltip = "Re-applies your armour out of combat when it is missing.\\n\\nAn "
        .. "UNREADABLE buff counts as 'cannot tell' and is left alone -- "
        .. "treating unknown as missing would re-cast it every tick and starve "
        .. "everything below it.",
})
tabUtil:Checkbox({
    text = "Arcane Intellect",
    var = "mage_intellect", default = true,
    tooltip = "Kept up out of combat. Uses Arcane Brilliance instead once you "
        .. "learn it -- same slot, group version.",
})

tabUtil:Checkbox({
    text = "Conjure Water",
    var = "mage_conjure_water", default = true,
    tooltip = "The whole reason a mage never sits and vendors for drinks. "
        .. "Conjures out of combat when you are below the count below.\\n\\nAn "
        .. "unreadable bag count skips rather than conjuring for ever.",
})
tabUtil:Slider({
    text = "Keep this much water",
    var = "mage_water_count", min = 0, max = 40, step = 5, default = 20,
    percentage = false,
    tooltip = "Conjure until you hold this many. Set to 0 to stop conjuring "
        .. "water entirely.",
})
tabUtil:Checkbox({
    text = "Conjure Food",
    var = "mage_conjure_food", default = true,
    tooltip = "As above, for food.",
})
tabUtil:Slider({
    text = "Keep this much food",
    var = "mage_food_count", min = 0, max = 40, step = 5, default = 20,
    percentage = false,
    tooltip = "Conjure until you hold this many. Set to 0 to stop.",
})

tabUtil:Sep()
tabUtil:Text({ text = "Targeting and facing", header = true, size = 14 })

tabUtil:Checkbox({
    text = "Engage what attacks me or my party",
    var = "mage_auto_engage", default = true,
    tooltip = "Targets whatever is attacking you, then runs the normal "
        .. "priority on it.\\n\\nChecked BEFORE the combat gate on purpose: when "
        .. "a party member pulls you are not in combat yet, and that is exactly "
        .. "when a target should be picked.\\n\\nGrey (tapped) mobs are skipped "
        .. "according to Settings -> Combat, not this panel.",
})
tabUtil:Checkbox({
    text = "Defend party members too",
    var = "mage_engage_party", default = true,
    tooltip = "Include party1-4 when looking for something to engage. Untick to "
        .. "only respond to things attacking you personally.",
})
tabUtil:Slider({
    text = "Respect my target clear for",
    var = "mage_engage_respect_clear", min = 0, max = 20, step = 1, default = 5,
    percentage = false, valueType = "s",
    tooltip = "When YOU clear your target, the rotation stops re-acquiring for "
        .. "this long so you can run away. Without it, engaging puts the target "
        .. "straight back a tenth of a second after you press Escape.\\n\\nA "
        .. "target that vanishes because the mob DIED does not count -- a corpse "
        .. "stays selected, so the two are told apart.",
})
tabUtil:Checkbox({
    text = "Only turn me to face when I am attacked",
    var = "mage_face_when_attacked", default = true,
    tooltip = "The rotation normally turns your character to face a target "
        .. "before casting, because a cast at something behind you fails. With "
        .. "this on it only does that while something is actually attacking "
        .. "you.\\n\\nIF IT CANNOT TELL -- nameplates switched off, for instance "
        .. "-- it turns you anyway. Refusing on 'cannot tell' would stall the "
        .. "rotation with nothing on screen to explain why.",
})

return ui
