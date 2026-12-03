-- aa/data/lists_catalog.lua
-- AA.ListCatalog -- WHICH lists exist, and what fields each entry carries.
--
-- This is the AA-owned port of the declarative tab in
-- aa/interface/gui/tabs/lists.lua. Same order, same `var` names, same
-- `listType`, same `lastUpdated` stamps, same field keys/types/defaults/
-- conditions -- because those strings ARE the on-disk schema. Changing a `var`
-- orphans that list's saved profiles; changing a field `key` orphans that
-- column in every saved entry. Treat both as data migrations, not renames.
--
-- The strings are the English values from aa/interface/locale.lua's `en` table,
-- inlined here because the host does not use the engine translator. One exception is flagged
-- inline (desc_best_defensive) where the engine's own `en` entry contains Chinese.
--
-- `defaults` names a key in AA.ListDefaults (aa/data/lists_general.lua and
-- friends). The Master profile READS that table live and is read-only; user
-- profiles get a COPY of it when created with "start empty" unchecked.
local Host, AA = ...

-- Class ids, inlined from aa/data/id_class.lua so this file needs no engine env.
local CLS_DK, CLS_DH, CLS_DRUID, CLS_EVOKER = 6, 12, 11, 13
local CLS_HUNTER, CLS_MAGE, CLS_MONK, CLS_PALADIN = 3, 8, 10, 2
local CLS_PRIEST, CLS_ROGUE, CLS_SHAMAN = 5, 4, 7
local CLS_WARLOCK, CLS_WARRIOR = 9, 1

-- ============================ General ============================

local defensivesFields = {
    {
        key = "best",
        label = "Best",
        type = "dropdown",
        -- The engine's `en` locale carries the CHINESE text for this one key
        -- (locale.lua desc_best_defensive). Rendered into English here rather
        -- than shipping mojibake through an ASCII-only pipeline.
        description = "When to treat this spell as the best defensive. Rotations avoid overlapping best defensives at all costs. 'Not in danger' downgrades it to an ordinary defensive while the player is low or in danger.",
        options = {
            { value = nil, label = "Never" },
            { value = true, label = "Always" },
            { value = "no_danger", label = "Not in danger" },
        },
        default = nil,
        filter = true,
    },
    {
        key = "damageType",
        label = "Damage Type",
        type = "dropdown",
        description = "Choose what the defensive protects against.",
        options = {
            { value = nil, label = "All" },
            { value = "physical", label = "Physical" },
            { value = "magic", label = "Magic" },
        },
        default = nil,
        filter = true,
    },
    {
        key = "damageReduction",
        label = "Damage Reduction %",
        type = "slider",
        description = "The percentage of damage reduction provided by this defensive.",
        min = 1, max = 100, step = 1, default = 20, valueType = "%", optional = true,
    },
    {
        key = "healthIncrease",
        label = "Health Increase %",
        type = "slider",
        description = "The percentage of health increase provided by this defensive.",
        min = 1, max = 100, step = 1, default = 20, valueType = "%", optional = true,
    },
    {
        key = "aoeDamageReduction",
        label = "AoE Damage Reduction %",
        type = "slider",
        description = "The percentage of AoE damage reduction provided by this defensive.",
        min = 1, max = 100, step = 1, default = 20, valueType = "%", optional = true,
    },
    {
        key = "capped",
        label = "Has Damage Cap",
        type = "checkbox",
        description = "Enable if this defensive has a limited total damage prevention capacity.",
        default = false,
    },
    {
        key = "damageReductionCapType",
        label = "Cap Type",
        type = "dropdown",
        description = "Choose whether the cap is a raw amount or a percentage of max health.",
        options = {
            { value = "raw_amount", label = "Raw Amount" },
            { value = "health_percentage", label = "Health %" },
        },
        default = "raw_amount",
        condition = function(values) return values.capped end,
    },
    {
        key = "damageReductionCapPercent",
        label = "Cap Amount %",
        type = "slider",
        description = "Percentage of max health this defensive can prevent in total.",
        min = 1, max = 100, step = 1, default = 30, valueType = "%",
        condition = function(values)
            return values.capped and values.damageReductionCapType == "health_percentage"
        end,
    },
    {
        key = "damageReductionCapRaw",
        label = "Cap Amount (Raw)",
        type = "input",
        inputMode = "number",
        description = "Total damage this defensive can prevent (e.g. 150000).",
        condition = function(values)
            return values.capped and values.damageReductionCapType == "raw_amount"
        end,
    },
}

local cooldownsFields = {
    {
        key = "cooldownType",
        label = "Type",
        type = "dropdown",
        description = "The type of cooldown tracking. Buff = player buff, Debuff = enemy debuff, Cast = spell cast event, Channel = channeled spell.",
        options = {
            { value = "buff", label = "Buff" },
            { value = "debuff", label = "Debuff" },
            { value = "cast", label = "Cast" },
            { value = "channel", label = "Channel" },
        },
        default = "buff", filter = true, index = true,
    },
    {
        key = "importance",
        label = "Importance",
        type = "dropdown",
        description = "How important this cooldown is. Big = major cooldowns that significantly impact combat, Small = minor cooldowns or utility spells.",
        options = {
            { value = "big", label = "Big" },
            { value = "small", label = "Small" },
        },
        default = "small", filter = true,
    },
    {
        key = "duration",
        label = "Duration",
        type = "slider",
        description = "Duration in seconds for cast-type cooldowns (e.g. Feral Spirit wolves). Please try to input the exact number on the tooltip.",
        min = 1, max = 60, step = 1, default = 10, valueType = "s",
        condition = function(values) return values.cooldownType == "cast" end,
    },
    {
        key = "healer",
        label = "Healer",
        type = "checkbox",
        description = "Check if this is a healer-specific cooldown.",
        default = false,
    },
    {
        key = "class",
        label = "Class",
        type = "dropdown",
        description = "Specify the class for this cooldown.",
        options = {
            { value = CLS_DK, label = "Death Knight" },
            { value = CLS_DH, label = "Demon Hunter" },
            { value = CLS_DRUID, label = "Druid" },
            { value = CLS_EVOKER, label = "Evoker" },
            { value = CLS_HUNTER, label = "Hunter" },
            { value = CLS_MAGE, label = "Mage" },
            { value = CLS_MONK, label = "Monk" },
            { value = CLS_PALADIN, label = "Paladin" },
            { value = CLS_PRIEST, label = "Priest" },
            { value = CLS_ROGUE, label = "Rogue" },
            { value = CLS_SHAMAN, label = "Shaman" },
            { value = CLS_WARLOCK, label = "Warlock" },
            { value = CLS_WARRIOR, label = "Warrior" },
        },
        filter = true, index = true, default = CLS_DK,
    },
}

-- ============================== PvP ==============================

local pvpPurgeFields = {
    {
        key = "school", label = "School", type = "dropdown",
        description = "Buff purge school.",
        options = {
            { value = "magic", label = "Magic" },
            { value = "enrage", label = "Enrage" },
        },
        default = "magic", filter = true, index = true,
    },
    {
        key = "type", label = "Type", type = "dropdown",
        description = "Buff type.",
        options = {
            { value = "defensive", label = "Defensive" },
            { value = "offensive", label = "Offensive" },
            { value = "utility", label = "Utility" },
            { value = "other", label = "Other" },
        },
        default = "defensive", filter = true,
    },
    {
        key = "rank", label = "Rank", type = "slider",
        description = "Lower is higher priority (rank).",
        min = -5, max = 10, step = 1, default = 1,
    },
    {
        key = "hp", label = "HP Threshold", type = "slider",
        description = "Optional HP% threshold: skip purge at or above this HP.",
        min = 0, max = 100, step = 1, valueType = "%", optional = true,
    },
}

-- Per-debuff dispel conditions, shared by both dispel lists. Saved only when
-- their box is ticked. Enforced by aa/systems/dispel_rules.lua.
local function addDispelConditions(fields)
    fields[#fields + 1] = {
        key = "belowHp", label = "Only below health", type = "slider", optional = true,
        description = "Dispel only while the friend is under this health. Unticked, health is ignored.",
        min = 1, max = 100, step = 1, default = 50, valueType = "%",
    }
    fields[#fields + 1] = {
        key = "minStacks", label = "Minimum stacks", type = "slider", optional = true,
        description = "Dispel only at this many stacks or more. Unticked, stacks are ignored.",
        min = 2, max = 20, step = 1, default = 3,
    }
    return fields
end

local pvpDispelsFields = addDispelConditions({
    {
        key = "school", label = "School", type = "dropdown",
        description = "Debuff dispel school.",
        options = {
            { value = "magic", label = "Magic" },
            { value = "poison", label = "Poison" },
            { value = "curse", label = "Curse" },
            { value = "disease", label = "Disease" },
        },
        default = "magic", filter = true, index = true,
    },
    {
        key = "type", label = "Type", type = "dropdown",
        description = "Debuff type.",
        options = {
            { value = "stun", label = "Stun" },
            { value = "silence", label = "Silence" },
            { value = "bcc", label = "Breakable CC" },
            { value = "root", label = "Root" },
            { value = "dmg", label = "Damage" },
            { value = "other", label = "Other" },
        },
        default = "dmg", filter = true,
    },
    {
        key = "rank", label = "Rank", type = "input", inputMode = "number",
        description = "Numeric rank used for dispel prioritization.",
        default = 2,
    },
})

local pvpInterruptsFields = {
    {
        key = "type", label = "Spell Type", type = "dropdown",
        description = "Choose the spell category. Each category should be treated differently by the developers using the interrupt system depending on game state.",
        options = {
            { value = "beneficial", label = "Beneficial" },
            { value = "heal", label = "Heal" },
            { value = "damage", label = "Damage" },
            { value = "offensive", label = "Offensive" },
            { value = "cc", label = "Crowd Control" },
        },
        default = "beneficial", filter = false,
    },
    {
        key = "channel", label = "Channel", type = "checkbox",
        description = "Check if this is a channeled spell. Usually these are more important to interrupt as the spell has been put already on CD.",
        default = false,
    },
    {
        key = "moving", label = "Can move while casting", type = "checkbox",
        description = "Enable if the spell can be cast while moving.",
        default = false,
    },
    {
        key = "school", label = "School", type = "dropdown",
        description = "Can be used by the developer for advanced logic like interrupting Holy Priests on Shadow only if danger and Void Shift is available, etc...",
        options = {
            { value = nil, label = "None" },
            { value = "holy", label = "Holy" },
            { value = "shadow", label = "Shadow" },
            { value = "nature", label = "Nature" },
            { value = "frost", label = "Frost" },
            { value = "fire", label = "Fire" },
            { value = "arcane", label = "Arcane" },
        },
        default = nil,
    },
    {
        key = "skipHealerCheck", label = "Include Non-Healers", type = "checkbox",
        description = "If the spell category is Beneficial or Heal, you can enable to interrupt this spell from all specs, not just healers. Normally, Beneficial/Heal spells from non-healers are ignored.",
        default = false,
        condition = function(values)
            return values.type == "beneficial" or values.type == "heal"
        end,
    },
    {
        key = "ccOnly", label = "CC Only", type = "checkbox",
        description = "Enable to interrupt this spell using CC only.",
        default = false,
    },
    {
        key = "dr", label = "Diminishing Returns", type = "dropdown",
        description = "Select the DR category for this crowd control spell. The spell won't be interrupted if the target is on full DR/immune to that specific CC.",
        -- Values inlined from aa/data/id_dr.lua (they are plain strings).
        options = {
            { value = nil, label = "None" },
            { value = "stun", label = "Stun" },
            { value = "disorient", label = "Disorient" },
            { value = "incapacitate", label = "Incapacitate" },
            { value = "silence", label = "Silence" },
            { value = "disarm", label = "Disarm" },
            { value = "root", label = "Root" },
            { value = "poly", label = "Polymorph" },
            { value = "fear", label = "Fear" },
            { value = "cyclone", label = "Cyclone" },
            { value = "mc", label = "Mind Control" },
            { value = "knockback", label = "Knockback" },
        },
        default = nil,
        condition = function(values) return values.type == "cc" end,
    },
}

local pvpTotemsFields = {
    {
        key = "spell", label = "Spell ID", type = "input", inputMode = "number",
        description = "Associated spell ID for name/icon display",
        hide = true,
    },
}

-- ============================== PvE ==============================

local pvePurgeFields = {
    {
        key = "school", label = "School", type = "dropdown",
        options = {
            { value = "magic", label = "Magic" },
            { value = "enrage", label = "Enrage" },
        },
        default = "magic", filter = true, index = true,
    },
    {
        key = "type", label = "Type", type = "dropdown",
        options = {
            { value = "single", label = "Single" },
            { value = "aoe", label = "AoE" },
        },
        default = "single", filter = true,
    },
    {
        key = "rank", label = "Rank", type = "slider",
        description = "Lower is higher priority.",
        min = -5, max = 10, step = 1, default = 0,
    },
}

local pveDispelsFields = addDispelConditions({
    {
        key = "instance", label = "Instance", type = "input", inputMode = "text",
        description = "Instance (dungeon/raid) name for filtering.",
        default = "", filter = true, dynamicFilter = true,
    },
    {
        key = "school", label = "School", type = "dropdown",
        options = {
            { value = "magic", label = "Magic" },
            { value = "poison", label = "Poison" },
            { value = "curse", label = "Curse" },
            { value = "disease", label = "Disease" },
        },
        default = "magic", filter = true, index = true,
    },
    {
        key = "type", label = "Type", type = "dropdown",
        description = "Single-target or AoE debuffs.",
        options = {
            { value = "single", label = "Single" },
            { value = "aoe", label = "AoE" },
        },
        default = "single", filter = true,
    },
    {
        key = "rank", label = "Rank", type = "input", inputMode = "number",
        description = "Lower is higher priority.",
        default = 2,
    },
})

local pveDebuffsFields = {
    {
        key = "instance", label = "Instance", type = "input", inputMode = "text",
        description = "Instance (dungeon/raid) name for filtering.",
        default = "", filter = true, dynamicFilter = true,
    },
    {
        key = "type", label = "Type", type = "dropdown",
        description = "AoE debuffs are gonna be used by Party Damage events.",
        options = {
            { value = "single", label = "Single" },
            { value = "aoe", label = "AoE" },
        },
        default = "single", filter = true,
    },
    {
        key = "damage", label = "Damage Type", type = "dropdown",
        description = "Damage type for this debuff.",
        options = {
            { value = "physical", label = "Physical" },
            { value = "magic", label = "Magic" },
            { value = "physical_magic", label = "Physical + Magic DoT" },
            { value = "magic_physical", label = "Magic + Physical DoT" },
        },
        default = "magic", filter = true,
    },
    {
        key = "hasDamage", label = "Has Damage Values", type = "checkbox",
        description = "Track damage amounts for this debuff.",
        default = false,
    },
    {
        key = "damageInitial", label = "Initial Damage", type = "input", inputMode = "number",
        description = "Initial damage amount (leave 0 if none)",
        default = 0,
        condition = function(values) return values.hasDamage == true end,
    },
    {
        key = "damageTick", label = "Tick Damage", type = "input", inputMode = "number",
        description = "Damage per tick for DoT effects",
        default = 0,
        condition = function(values) return values.hasDamage == true end,
    },
    {
        key = "damageTicks", label = "Number of Ticks", type = "input", inputMode = "number",
        description = "Number of damage ticks for DoT effects",
        default = 0,
        condition = function(values) return values.hasDamage == true end,
    },
    {
        key = "isBleed", label = "Is Bleed", type = "checkbox",
        description = "Mark if the tick damage is a bleed (physical DoT that ignores armor)",
        default = false,
        condition = function(values)
            return values.hasDamage == true and values.damage == "physical"
                and values.damageTicks and values.damageTicks > 0
        end,
    },
    {
        key = "stacks", label = "Scales with Stacks", type = "checkbox",
        -- The locale string uses a unicode multiplication sign; ASCII "x" here.
        description = "Damage scales with debuff stack count (damage x stacks)",
        default = false,
        condition = function(values)
            return values.hasDamage == true and values.damageTick and values.damageTick > 0
        end,
    },
}

local partyDamageFields = {
    {
        key = "instance", label = "Instance", type = "input", inputMode = "text",
        description = "Custom instance (dungeon/raid) name for filtering and grouping.",
        default = "", filter = true, dynamicFilter = true,
    },
    {
        key = "radius", label = "Radius", type = "slider",
        description = "Radius in yards of the damaging effect (0 = point/target, not a ground zone).",
        min = 0, max = 40, step = 1, default = 0, valueType = "yd",
    },
    {
        key = "damagesUs", label = "Damages us", type = "checkbox",
        description = "Whether being hit by this actually damages the party. Untick for harmless or purely-visual effects so the danger draw skips them.",
        default = true, filter = true,
    },
    {
        key = "delay", label = "Delay", type = "slider",
        description = "Additional delay (seconds) from cast end to damage impact.",
        min = -20, max = 20, step = 0.1, default = 0, valueType = "s",
    },
    {
        key = "move", label = "Need to move", type = "checkbox",
        description = "Mark if this mechanic requires movement. Rotations should avoid casting static defensives like Power Word: Barrier",
        default = false,
    },
    {
        key = "instant", label = "Instant Cast", type = "checkbox",
        description = "Mark if this is an instant cast spell (no cast/channel time).",
        default = false,
    },
    {
        key = "duration", label = "Effect Duration", type = "slider",
        description = "Duration (seconds) of the effect/channel/DoT.",
        min = 0, max = 20, step = 1, default = 3, valueType = "s",
        condition = function(values)
            -- Show for instant spells OR when there are damage ticks
            return values.instant == true
                or (values.hasDamage == true and values.damageTicks and values.damageTicks > 0)
        end,
    },
    {
        key = "damage", label = "Damage Type", type = "dropdown",
        description = "Damage type for this party-wide ability.",
        options = {
            { value = "physical", label = "Physical" },
            { value = "magic", label = "Magic" },
            { value = "physical_magic", label = "Physical + Magic DoT" },
            { value = "magic_physical", label = "Magic + Physical DoT" },
        },
        default = "magic", filter = true,
    },
    {
        key = "hasDamage", label = "Has Damage Values", type = "checkbox",
        description = "Track damage amounts for this ability",
        default = false,
    },
    {
        key = "damageInitial", label = "Initial Damage", type = "input", inputMode = "number",
        description = "Initial damage amount",
        default = 0,
        condition = function(values) return values.hasDamage == true end,
    },
    {
        key = "associatedDebuff", label = "Associated Debuff", type = "input", inputMode = "number",
        description = "Spell ID of debuff applied by this spell (leave empty if same as spell ID)",
        default = 0, optional = true,
        condition = function(values) return values.hasDamage == true end,
    },
    {
        key = "damageTick", label = "Tick Damage", type = "input", inputMode = "number",
        description = "Damage per tick for DoT effects (hidden if associatedDebuff is set)",
        default = 0,
        condition = function(values)
            return values.hasDamage == true
                and (not values.associatedDebuff or values.associatedDebuff == 0)
        end,
    },
    {
        key = "damageTicks", label = "Number of Ticks", type = "input", inputMode = "number",
        description = "Number of damage ticks for DoT effects (hidden if associatedDebuff is set)",
        default = 0,
        condition = function(values)
            return values.hasDamage == true
                and (not values.associatedDebuff or values.associatedDebuff == 0)
        end,
    },
    {
        key = "isBleed", label = "Is Bleed", type = "checkbox",
        description = "Mark if the tick damage is a bleed (physical DoT that ignores armor)",
        default = false,
        condition = function(values)
            return values.hasDamage == true and values.damage == "physical"
                and values.damageTicks and values.damageTicks > 0
        end,
    },
}

local tankBustersFields = {
    {
        key = "instance", label = "Instance", type = "input", inputMode = "text",
        description = "Instance (dungeon/raid) name for filtering.",
        default = "", filter = true, dynamicFilter = true,
    },
    {
        key = "damage", label = "Damage Type", type = "dropdown",
        description = "Damage type, choose accordingly as it won't use magic-only defensives against Physical busters.",
        options = {
            { value = "physical", label = "Physical" },
            { value = "magic", label = "Magic" },
            { value = "physical_magic", label = "Physical + Magic DoT" },
            { value = "magic_physical", label = "Magic + Physical DoT" },
        },
        default = "physical", filter = true,
    },
    {
        key = "instant", label = "Instant Cast", type = "checkbox",
        description = "Mark if this is an instant cast spell (no cast/channel time).",
        default = false,
    },
    {
        key = "duration", label = "Effect Duration", type = "slider",
        description = "Duration (seconds) of the effect/channel/DoT.",
        min = 0, max = 20, step = 1, default = 3, valueType = "s",
        condition = function(values)
            return values.instant == true
                or (values.hasDamage == true and values.damageTicks and values.damageTicks > 0)
        end,
    },
    {
        key = "delay", label = "Delay", type = "slider",
        description = "Adjust the damage impact delay.",
        min = -20, max = 20, step = 0.1, default = 0, valueType = "s",
    },
    {
        key = "hasDamage", label = "Has Damage Values", type = "checkbox",
        description = "Track damage amounts for this ability",
        default = false,
    },
    {
        key = "damageInitial", label = "Initial Damage", type = "input", inputMode = "number",
        description = "Initial damage amount",
        default = 0,
        condition = function(values) return values.hasDamage == true end,
    },
    {
        key = "associatedDebuff", label = "Associated Debuff", type = "input", inputMode = "number",
        description = "Spell ID of debuff applied by this spell (leave empty if same as spell ID)",
        default = 0, optional = true,
        condition = function(values) return values.hasDamage == true end,
    },
    {
        key = "damageTick", label = "Tick Damage", type = "input", inputMode = "number",
        description = "Damage per tick for DoT effects (hidden if associatedDebuff is set)",
        default = 0,
        condition = function(values)
            return values.hasDamage == true
                and (not values.associatedDebuff or values.associatedDebuff == 0)
        end,
    },
    {
        key = "damageTicks", label = "Number of Ticks", type = "input", inputMode = "number",
        description = "Number of damage ticks for DoT effects (hidden if associatedDebuff is set)",
        default = 0,
        condition = function(values)
            return values.hasDamage == true
                and (not values.associatedDebuff or values.associatedDebuff == 0)
        end,
    },
    {
        key = "isBleed", label = "Is Bleed", type = "checkbox",
        description = "Mark if the tick damage is a bleed (physical DoT that ignores armor)",
        default = false,
        condition = function(values)
            return values.hasDamage == true and values.damage == "physical"
                and values.damageTicks and values.damageTicks > 0
        end,
    },
}

local pveInterruptsFields = {
    {
        key = "instance", label = "Instance", type = "input", inputMode = "text",
        description = "Instance (dungeon/raid) name for filtering.",
        default = "", filter = true, dynamicFilter = true,
    },
}

-- Shared by the PvP and PvE "Area Triggers" lists: one radius per damaging ground
-- effect. The movement system steps out to this distance (plus a small margin)
-- from the trigger centre.
local areaTriggersFields = {
    {
        key = "instance", label = "Instance", type = "input", inputMode = "text",
        description = "Instance (dungeon/raid/arena) name for filtering and grouping.",
        default = "", filter = true, dynamicFilter = true,
    },
    {
        key = "radius", label = "Radius", type = "slider",
        description = "Radius in yards of the damaging ground effect. The bot moves out of the trigger to this distance from its centre.",
        min = 1, max = 40, step = 1, default = 8, valueType = "yd",
    },
    {
        key = "damagesUs", label = "Damages us", type = "checkbox",
        description = "Whether standing in this actually damages us. Untick for harmless or purely-visual triggers.",
        default = true, filter = true,
    },
    {
        key = "damage", label = "Damage Type", type = "dropdown",
        description = "Damage school of the ground effect.",
        options = {
            { value = "physical", label = "Physical" },
            { value = "magic", label = "Magic" },
            { value = "physical_magic", label = "Physical + Magic DoT" },
            { value = "magic_physical", label = "Magic + Physical DoT" },
        },
        default = "magic", filter = true,
    },
    {
        key = "hasDamage", label = "Has Damage Values", type = "checkbox",
        description = "Track damage amounts for this trigger.",
        default = false,
    },
    {
        key = "damageInitial", label = "Initial Damage", type = "input", inputMode = "number",
        description = "Initial damage amount on entry/impact.",
        default = 0,
        condition = function(values) return values.hasDamage == true end,
    },
    {
        key = "damageTick", label = "Tick Damage", type = "input", inputMode = "number",
        description = "Damage per tick while stood in it.",
        default = 0,
        condition = function(values) return values.hasDamage == true end,
    },
    {
        key = "damageTicks", label = "Number of Ticks", type = "input", inputMode = "number",
        description = "Number of damage ticks.",
        default = 0,
        condition = function(values) return values.hasDamage == true end,
    },
}

-- ===================== PvE area triggers =========================
--
-- The PvE list gets its own field set. It is areaTriggersFields (UNCHANGED, so
-- every key already on disk keeps its meaning) plus the curation columns the
-- 387-row dungeon catalog needs, plus the catalog's own read-only facts.
--
-- WHY NOT JUST EXTEND THE SHARED TABLE: pvp_area_triggers is 18 hand-curated
-- PLAYER ground effects with no generator behind it (tools/gen_lists.py NO_RULE,
-- owner ruling 2026-08-08). Giving it a "Boss" row and a mechanic dropdown it
-- can never fill would be four dead controls on every entry.
--
-- `mechanic` DEFAULTS TO NIL AND MUST KEEP DOING SO. The header of
-- aa/data/areatriggers_pve_catalog.lua records that a previous generator
-- defaulted it to "avoid" and got 386 of 387 rows wrong; ABSENT means
-- UNDETERMINED, and an undetermined mechanic must never read as "run away".
-- The "Undetermined" option is value = nil for exactly that reason -- the editor
-- only saves a dropdown when its value is non-nil (aa/ui/lists_editor.lua), so
-- picking it stores NOTHING rather than storing a guess.
--
-- tools/gen_lists.py:554 states plainly that it cannot emit `mechanic` because
-- "lists_catalog.lua's areaTriggersFields declares no such column". Declaring
-- the column here is what unblocks that, and the generated overlay is still
-- fill()-only: it adds ids the curated data lacks and never overwrites one.
local pveAreaTriggersFields = {
    {
        key = "mechanic", label = "Mechanic", type = "dropdown",
        description = "What to DO about it. Undetermined is the shipped state "
            .. "and means nobody has decided yet -- it is not a synonym for "
            .. "Avoid. Avoid = get out. Soak = stand in it. Drop = you carry it, "
            .. "walk it away from the group.",
        options = {
            { value = nil, label = "Undetermined" },
            { value = "avoid", label = "Avoid" },
            { value = "soak", label = "Soak" },
            { value = "drop", label = "Drop" },
        },
        default = nil, filter = true,
    },
    {
        key = "detect", label = "Detect Via", type = "dropdown",
        description = "HOW the consumer finds it. Trigger = a world object, ask "
            .. "the object manager. Aura = a debuff on a player, watch "
            .. "UNIT_AURA; there may be no world object at all. Unknown is the "
            .. "shipped state and stores nothing -- defaulting to Trigger would "
            .. "send the bot hunting for an object that does not exist.",
        options = {
            { value = nil, label = "Unknown" },
            { value = "trigger", label = "Trigger" },
            { value = "aura", label = "Aura" },
        },
        default = nil, filter = true,
    },
    {
        key = "enabled", label = "Enabled", type = "dropdown",
        description = "Turn this row off without deleting it. Absent means "
            .. "enabled, so the consumer test is `enabled ~= false`.",
        -- NOT A CHECKBOX. The editor's rule is that a checkbox is saved only
        -- when TRUE and `false` is absence, so a checkbox whose default is true
        -- CANNOT express "off" -- unticking it stores nothing, which reads back
        -- as the default and turns the row on again. That is a control that
        -- looks live and no-ops, which is the one thing aa/ui/lists_widget.lua's
        -- header forbids. A dropdown stores an explicit `false`.
        options = {
            { value = nil, label = "Enabled (default)" },
            { value = false, label = "Disabled" },
        },
        default = nil, filter = true,
    },
    {
        key = "radiusConfirmedYd", label = "Confirmed Radius", type = "slider",
        description = "A radius someone has actually MEASURED in game, in yards. "
            .. "Separate from Radius above because that one falls back to 8 for "
            .. "the movement system; this one exists only when a human ticked it.",
        min = 1, max = 60, step = 1, default = 8, valueType = "yd",
        -- OPTIONAL, so it is absent until somebody deliberately sets it. A
        -- non-optional slider is written on every save whether or not the user
        -- touched it -- that is how `radius` bakes 8 into a profile (see the
        -- ABSENT RADIUS block in aa/data/lists_generated.lua) -- and a
        -- fabricated "confirmed" number is worse than no number.
        optional = true,
    },
}

for i = 1, #areaTriggersFields do
    pveAreaTriggersFields[#pveAreaTriggersFields + 1] = areaTriggersFields[i]
end

-- READ-ONLY FACTS, rendered on the row and in the editor as static text.
--
-- They come out of the generated catalog (boss/npc/duration/damageType are
-- Dungeon Journal + DB2 values) and there is nothing useful a user could set
-- them to. They are declared as FIELDS anyway, rather than left undeclared,
-- because an undeclared key is invisible everywhere -- not rendered, not
-- searched, not filtered (aa/data/lists_generated.lua's header on `gen`) -- and
-- "which boss is this" is the first question asked of a 387-row list.
--
-- `readOnly` is honoured in two places: aa/ui/lists_widget.lua paints them on
-- their own info line instead of the badge line, and aa/ui/lists_editor.lua
-- renders static text instead of a control AND carries the value through Save.
-- Without that carry-through the first human edit of a row would DELETE the
-- boss name, because Save rebuilds the config from the controls alone.
--
-- `instance` is deliberately NOT in here: it stays the editable input it has
-- always been, because it is the only way a hand-added row can join the
-- instance filter.
local pveAreaTriggerInfoFields = {
    { key = "boss", label = "Boss", readOnly = true, type = "input",
      description = "Journal encounter this ability belongs to." },
    { key = "npc", label = "NPC", readOnly = true, type = "input",
      description = "Creature(s) that cast it." },
    { key = "duration", label = "Duration", readOnly = true, type = "input",
      -- -1 is the client's NEVER EXPIRES sentinel (aa/systems/danger.lua:57-62)
      -- and must never be printed as a number of seconds.
      sentinels = { [-1] = "permanent" }, valueType = "s",
      description = "Seconds. -1 is the client's NEVER EXPIRES sentinel and is "
          .. "shown as 'permanent' rather than as a number." },
    { key = "damageType", label = "Damage (catalog)", readOnly = true, type = "input",
      description = "The catalog's own damage school. The editable Damage Type "
          .. "above is what the engine reads; this is what the data said." },
    { key = "role", label = "Role", readOnly = true, type = "input",
      description = "Role the journal attributes the mechanic to." },
}

for i = 1, #pveAreaTriggerInfoFields do
    pveAreaTriggersFields[#pveAreaTriggersFields + 1] = pveAreaTriggerInfoFields[i]
end

-- The BROWSE view over the split per-instance catalog. Every column is
-- read-only: the rows are not a profile, they are whatever
-- aa/data/areatriggers/<mapId>.lua holds, loaded on demand.
local instanceTriggerFields = {
    {
        key = "mechanic", label = "Mechanic", readOnly = true, type = "input",
        description = "Absent means UNDETERMINED, never 'safe'.",
        options = {
            { value = nil, label = "Undetermined" },
            { value = "avoid", label = "Avoid" },
            { value = "soak", label = "Soak" },
            { value = "drop", label = "Drop" },
        },
        filter = true,
    },
    {
        key = "detect", label = "Detect Via", readOnly = true, type = "input",
        options = {
            { value = nil, label = "Unknown" },
            { value = "trigger", label = "Trigger" },
            { value = "aura", label = "Aura" },
        },
        filter = true,
    },
    { key = "instance", label = "Instance", readOnly = true, type = "input",
      filter = true, dynamicFilter = true },
    { key = "boss", label = "Boss", readOnly = true, type = "input" },
    { key = "npc", label = "NPC", readOnly = true, type = "input" },
    { key = "duration", label = "Duration", readOnly = true, type = "input",
      sentinels = { [-1] = "permanent" }, valueType = "s" },
    { key = "damageType", label = "Damage", readOnly = true, type = "input" },
    { key = "role", label = "Role", readOnly = true, type = "input" },
}

-- ========================== Gathering ============================
--
-- GAMEOBJECT lists. The ids are NOT spell ids: C_Spell.GetSpellName answers nil
-- for every one of them, which is why listType is "object" and the row label
-- comes off the entry's own `name` field instead of an API (see
-- aa/ui/lists_widget.lua:EntryLabel).
--
-- EDITABLE vs READ-ONLY, and why:
--   * `enabled` and `priority` are PREFERENCES. They exist only because a user
--     expressed one, nothing regenerates them, and they are what the gathering
--     system is supposed to read. Editable.
--   * expansion / zones / skill / skillLevel / levels / contents are SCRAPED
--     FACTS about the object. Editing them could not change the game and would
--     be silently discarded the next time tools/gen_gather_nodes.py runs. They
--     are shown as read-only info rather than as inputs that look live.
--   * `name` is read-only and hidden: it is already the row's label, so
--     repeating it as a badge would print it twice. Declared anyway so Save
--     carries it through instead of deleting it on the first edit.
local gatheringFields = {
    {
        key = "enabled", label = "Enabled", type = "dropdown",
        description = "Turn this node type off without deleting it. Absent means "
            .. "enabled, so the consumer test is `enabled ~= false`.",
        -- Same reasoning as the area-trigger `enabled` above: a default-true
        -- checkbox cannot store "off".
        options = {
            { value = nil, label = "Enabled (default)" },
            { value = false, label = "Disabled" },
        },
        default = nil, filter = true,
    },
    {
        key = "priority", label = "Priority", type = "slider",
        description = "Which node to go for when several are in range. Higher "
            .. "wins. Left unticked there is no preference at all -- the "
            .. "gathering system falls back to whatever it already does, which "
            .. "is not the same as priority 0.",
        min = 0, max = 10, step = 1, default = 5,
        optional = true,
    },
    { key = "name", label = "Name", readOnly = true, type = "input", hide = true },
    { key = "expansion", label = "Expansion", readOnly = true, type = "input",
      filter = true, dynamicFilter = true,
      description = "Expansion the object was added in, read off its own page." },
    { key = "skill", label = "Skill", readOnly = true, type = "input",
      filter = true, dynamicFilter = true },
    { key = "skillLevel", label = "Skill Required", readOnly = true, type = "input" },
    { key = "zones", label = "Zones", readOnly = true, type = "input" },
    { key = "zonesMore", label = "More Zones", readOnly = true, type = "input" },
    -- 2026-09-14: "GatherMate2" when Wowhead names no zone and `zones` is the
    -- uiMaps GatherMate2 recorded positions on. Absent = Wowhead's own list.
    { key = "zonesVia", label = "Zones From", readOnly = true, type = "input",
      description = "Present only when Wowhead names no zone: the zones are the "
          .. "maps GatherMate2 has recorded this node on." },
    { key = "levels", label = "Levels", readOnly = true, type = "input" },
    -- Hidden since 2026-09-14: rows never carried it (it printed "--"), and the
    -- entry view now draws the node's FULL loot table below the fields, read
    -- live from the harvest table named by the list's `harvest` key.
    { key = "contents", label = "Contents", readOnly = true, type = "input", hide = true },
    -- ROW ICON + LOOT STRIP (herb + mining 2026-09-13, fishing pools
    -- 2026-09-14; a node with no known loot keeps the list's profession icon).
    -- Baked by tools/gen_gather_nodes.py from Wowhead loot + DB2 item.csv icon file ids.
    -- Hidden: aa/ui/lists_widget.lua paints them as the row icon and a strip of
    -- item icons, not as "Loot: table: 0x..." text. Declared so Save carries
    -- them through the first edit instead of deleting them.
    { key = "icon", label = "Icon", readOnly = true, type = "input", hide = true },
    { key = "loot", label = "Loot", readOnly = true, type = "input", hide = true },
    { key = "lootTotal", label = "Loot Total", readOnly = true, type = "input", hide = true },
    { key = "lootVia", label = "Loot From", readOnly = true, type = "input",
      description = "Present only when this node's own page has no loot table: "
          .. "'twin <id>' is a same-name node's loot, 'item <id>' is an item whose "
          .. "page lists this node." },
}

-- ========================== Professions ==========================
--
-- One READ-ONLY browse list per profession: every recipe with its reagents.
-- Rows are aa/data/professions/<slug>.lua's `recipes`, loaded on first open by
-- AA.ProfessionPack:Load (aa/ui/lists_widget.lua, lazy == "profession") --
-- never at catalog load, which only reads the boot-time index.
--
-- Every field is a SHIPPED FACT (tools/gen_professions.py, Wowhead + DB2), so
-- all are readOnly. `format` names a ListWindow.FormatValue rule shared by the
-- row and the entry view: copper as g/s/c, the quality tier COUNT as "1-N"
-- (only when >= 2), the lowercase source label title-cased.
-- ABSENT MEANS UNKNOWN: archaeology recipes carry no expansion/category at all
-- (a real DB2 gap), so those dynamic filters simply get no options there.
local professionFields = {
    { key = "name", label = "Name", readOnly = true, type = "input", hide = true },
    -- order = "expansion": the dropdown lists expansions newest-first, not
    -- alphabetically. defaultFirst: each list opens filtered to the newest
    -- expansion it has recipes for (Midnight). noAll: no "All Expansion" entry --
    -- an unfiltered profession renders blank ([PROF-10.6]). Owner, 2026-09-14.
    { key = "expansion", label = "Expansion", readOnly = true, type = "input",
      filter = true, dynamicFilter = true, order = "expansion", defaultFirst = true,
      noAll = true },
    -- filterScope: the Category dropdown offers only the categories of the
    -- chosen Expansion (<= 25) -- unscoped it is up to 83 and the shared
    -- dropdown popup does not scroll. See ListWindow:_rescopeFilter.
    { key = "category", label = "Category", readOnly = true, type = "input",
      filter = true, dynamicFilter = true, filterScope = "expansion" },
    { key = "source", label = "Source", readOnly = true, type = "input",
      filter = true, dynamicFilter = true, format = "title" },
    { key = "rank", label = "Rank", readOnly = true, type = "input" },
    { key = "quality", label = "Quality Tiers", readOnly = true, type = "input",
      format = "quality" },
    { key = "learnedAt", label = "Learned At", readOnly = true, type = "input" },
    { key = "trainingCost", label = "Trainer Cost", readOnly = true, type = "input",
      format = "money" },
    { key = "icon", label = "Icon", readOnly = true, type = "input", hide = true },
    { key = "creates", label = "Creates", readOnly = true, type = "input", hide = true },
    { key = "reagents", label = "Reagents", readOnly = true, type = "input", hide = true },
}

-- The list's static texture: the row icon for a recipe with no crafted-item
-- icon (every enchant-type recipe). Unknown slug -> the question mark.
local PROFESSION_ICONS = {
    alchemy = "Interface\\Icons\\Trade_Alchemy",
    archaeology = "Interface\\Icons\\Trade_Archaeology",
    blacksmithing = "Interface\\Icons\\Trade_BlackSmithing",
    cooking = "Interface\\Icons\\INV_Misc_Food_15",
    enchanting = "Interface\\Icons\\Trade_Engraving",
    engineering = "Interface\\Icons\\Trade_Engineering",
    -- CLASSIC-ONLY PROFESSION, and inert on retail. First Aid is a real skill
    -- line on all four classic flavours (40 recipes on classic_beta, 19 era, 21
    -- anniversary, 32 classic) and has no retail equivalent -- modern retail
    -- folded it away, so aa/data/professions/index.lua has no `first_aid` slug
    -- and this key is simply never looked up there. Without it the list renders
    -- with the question-mark fallback at :1010 on every classic client.
    first_aid = "Interface\\Icons\\Spell_Holy_SealOfSacrifice",
    fishing = "Interface\\Icons\\Trade_Fishing",
    herbalism = "Interface\\Icons\\Trade_Herbalism",
    inscription = "Interface\\Icons\\INV_Inscription_Tradeskill01",
    jewelcrafting = "Interface\\Icons\\INV_Misc_Gem_01",
    leatherworking = "Interface\\Icons\\Trade_LeatherWorking",
    mining = "Interface\\Icons\\Trade_Mining",
    skinning = "Interface\\Icons\\INV_Misc_Pelt_Wolf_01",
    tailoring = "Interface\\Icons\\Trade_Tailoring",
}

-- The Professions lists, alphabetical by name, from AA.ProfessionIndex.
-- load_engine.lua req()s aa/data/professions/index.lua BEFORE this file; with
-- no index (an older bundle) this returns an empty table and no section is
-- added at all.
local function professionLists()
    local out = {}
    local idx = AA.ProfessionIndex
    local profs = type(idx) == "table" and idx.professions
    if type(profs) ~= "table" then return out end
    for _, p in ipairs(profs) do
        if type(p) == "table" and type(p.slug) == "string" and p.slug ~= "" then
            local name = tostring(p.name or p.slug)
            out[#out + 1] = {
                -- No count in the index -> no "(nil)"; the name stands alone.
                text = name .. (p.recipes and (" (" .. p.recipes .. ")") or ""),
                var = "profession_" .. p.slug,
                listType = "object", lazy = "profession", profession = p.slug,
                professionName = name,
                dataOptional = true, readOnly = true, lastUpdated = "14 Sep",
                icon = PROFESSION_ICONS[p.slug] or "Interface\\Icons\\INV_Misc_QuestionMark",
                fields = professionFields,
            }
        end
    end
    table.sort(out, function(a, b) return a.professionName < b.professionName end)
    return out
end

-- ============================ Catalog ============================
--
-- Section order and list order match the vendored tab exactly, so a user coming
-- off the engine finds the same lists in the same places.
AA.ListCatalog = {
    {
        section = "General",
        lists = {
            {
                text = "Defensives", var = "defensives", listType = "spell",
                lastUpdated = "08 Sep", defaults = "defensives",
                fields = defensivesFields,
            },
            {
                text = "Cooldowns", var = "cooldowns", listType = "spell",
                lastUpdated = "08 Sep", defaults = "cooldowns",
                fields = cooldownsFields,
            },
        },
    },
    {
        section = "PvP",
        lists = {
            {
                text = "Purge", var = "pvp_purge", listType = "spell",
                lastUpdated = "05 Sep", defaults = "pvpPurge",
                fields = pvpPurgeFields,
            },
            {
                text = "Dispels", var = "pvp_dispels", listType = "spell",
                lastUpdated = "05 Sep", defaults = "pvpDispels",
                fields = pvpDispelsFields,
            },
            {
                text = "Interrupts", var = "pvp_interrupts", listType = "spell",
                lastUpdated = "30 Aug", defaults = "pvpInterrupts",
                fields = pvpInterruptsFields,
            },
            {
                text = "Totems to stomp", var = "pvp_totems", listType = "number",
                lastUpdated = "04 Sep", defaults = "pvpTotems",
                fields = pvpTotemsFields,
            },
            {
                text = "Area Triggers", var = "pvp_area_triggers", listType = "spell",
                lastUpdated = "11 Aug", defaults = "pvpAreaTriggers",
                fields = areaTriggersFields,
            },
        },
    },
    {
        section = "PvE",
        lists = {
            {
                text = "Purge", var = "pve_purge", listType = "spell",
                lastUpdated = "02 Oct", defaults = "pvePurge",
                fields = pvePurgeFields,
            },
            {
                text = "Dispels", var = "pve_dispels", listType = "spell",
                lastUpdated = "02 Oct", defaults = "pveDispels",
                fields = pveDispelsFields,
            },
            {
                text = "Debuffs", var = "pve_debuffs", listType = "spell",
                lastUpdated = "20 Sep", defaults = "pveDebuffs",
                fields = pveDebuffsFields,
            },
            {
                text = "Party Damage", var = "party_damage", listType = "spell",
                lastUpdated = "02 Oct", defaults = "partyDamage",
                fields = partyDamageFields,
            },
            {
                text = "Busters", var = "tank_busters", listType = "spell",
                lastUpdated = "02 Oct", defaults = "tankBusters",
                fields = tankBustersFields,
            },
            {
                text = "Interrupts", var = "pve_interrupts", listType = "spell",
                lastUpdated = "16 Sep", defaults = "pveInterrupts",
                fields = pveInterruptsFields,
            },
            {
                text = "Area Triggers", var = "pve_area_triggers", listType = "spell",
                lastUpdated = "12 Sep", defaults = "pveAreaTriggers",
                fields = pveAreaTriggersFields,
            },
            {
                -- BROWSE ONLY, and LAZY. The full dungeon+raid catalog is
                -- thousands of rows over a hundred instances; `lazy` tells
                -- aa/ui/lists_widget.lua to show an instance picker and load
                -- aa/data/areatriggers/<mapId>.lua on demand instead of keeping
                -- the whole thing resident. It has no `defaults`, so its Master
                -- profile is empty until an instance is picked -- which is why
                -- it must also carry dataOptional, so the UI says "not loaded"
                -- rather than showing an empty list that reads as "no triggers".
                text = "Instance Triggers (browse)", var = "instance_area_triggers",
                listType = "spell", lastUpdated = "12 Sep",
                lazy = "areatrigger", dataOptional = true,
                fields = instanceTriggerFields,
            },
        },
    },
    {
        -- GAMEOBJECT lists. `defaults` names a table produced by
        -- tools/gen_gather_nodes.py; dataOptional says an older bundle may not
        -- carry it at all, and the panel must SAY so instead of showing zero
        -- entries.
        section = "Gathering",
        lists = {
            {
                text = "Fishing Pools", var = "fishing_pools", listType = "object",
                lastUpdated = "12 Sep", defaults = "fishingPools",
                -- AA.FishingPools: the entry view reads the full loot table from here.
                harvest = "FishingPools",
                dataOptional = true, icon = "Interface\\Icons\\Trade_Fishing",
                fields = gatheringFields,
            },
            {
                text = "Herb Nodes", var = "herb_nodes", listType = "object",
                lastUpdated = "12 Sep", defaults = "herbNodes",
                -- AA.HerbNodes: the entry view reads the full loot table from here.
                harvest = "HerbNodes",
                dataOptional = true, icon = "Interface\\Icons\\Trade_Herbalism",
                fields = gatheringFields,
            },
            {
                text = "Mining Veins", var = "mining_veins", listType = "object",
                lastUpdated = "12 Sep", defaults = "miningVeins",
                -- AA.MiningNodes: the entry view reads the full loot table from here.
                harvest = "MiningNodes",
                dataOptional = true, icon = "Interface\\Icons\\Trade_Mining",
                fields = gatheringFields,
            },
        },
    },
    {
        section = "Internal",
        lists = {
            {
                text = "Combat Exceptions", var = "combat_exceptions", listType = "number",
                lastUpdated = "10 Nov", defaults = "combatExceptions",
                fields = {},
            },
            {
                text = "Unit Blacklist", var = "unit_blacklist", listType = "number",
                lastUpdated = "10 Nov", defaults = "unitBlacklist",
                fields = {},
            },
        },
    },
}

-- Professions goes directly after Gathering, and only when the index produced
-- at least one list (an empty header is a claim about nothing).
do
    local plists = professionLists()
    if #plists > 0 then
        local at = #AA.ListCatalog + 1
        for i, sec in ipairs(AA.ListCatalog) do
            if sec.section == "Gathering" then at = i + 1 end
        end
        table.insert(AA.ListCatalog, at, { section = "Professions", lists = plists })
    end
end

-- Flat var -> definition lookup. The widget and the persistence layer both
-- resolve by `var`, and walking the nested catalog every time would be the
-- kind of accidental O(n) that ends up inside a repaint loop.
AA.ListCatalogByVar = {}
for _, sec in ipairs(AA.ListCatalog) do
    for _, def in ipairs(sec.lists) do
        AA.ListCatalogByVar[def.var] = def
    end
end

return AA.ListCatalog
