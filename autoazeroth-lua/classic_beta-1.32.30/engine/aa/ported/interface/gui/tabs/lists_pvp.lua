-- PORTED TO AA -- aa/ported/interface/gui/tabs/lists_pvp.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/interface/gui/tabs/lists_pvp.lua.
--
-- The body is the vendored one with ONE mechanical change: the second vararg is
-- named `AA`, not the vendor's name (2.145.0, owner: "can we flip all to local
-- unlocker, AA"). That is a LOCAL PARAMETER rename and nothing else -- proven
-- rather than asserted, because renaming a local cannot change stripped bytecode
-- and `luac -s` output is byte-identical before and after.
--
-- Nothing else is rewritten, deliberately. A perfect port is behaviour-identical
-- by definition, so every further deviation would be a regression and never an
-- improvement. What changed is ownership -- this file is AA's now, maintained
-- here, and no longer replaced by the next vendor drop.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.
--
-- Re-prove with: python tools/port_module.py --bytecode <ref-before-your-change>

local unlocker, AA = ...

-- PvP Purge (buffs to purge by school)
-- Migrated from aura/purge.lua; category renamed to type and
-- previous "danger" entries mapped to type="defensive" with hp=50 (optional slider)
local pvpPurgeDefault = {
    -- ENRAGE
    [18499] = { school = "enrage", rank = 3, type = "defensive" }, -- Berserker Rage
    [5229] = { school = "enrage", rank = 3, type = "offensive" }, -- Enrage

    -- MAGIC \226\128\148 Priority 1 (old: danger -> defensive + hp 50)
    [1253593] = { school = "magic", rank = 1, type = "defensive", hp = 50 }, -- Void Shield
    [AA.id.spell.POWER_WORD_SHIELD] = { school = "magic", rank = 1, type = "defensive", hp = 50 },
    [AA.id.spell.ICE_BARRIER] = { school = "magic", rank = 1, type = "defensive", hp = 50 },
    [AA.id.spell.PRISMATIC_BARRIER] = { school = "magic", rank = 1, type = "defensive", hp = 50 },
    [AA.id.spell.BLAZING_BARRIER] = { school = "magic", rank = 1, type = "defensive", hp = 50 },
    [AA.id.spell.LIFEBLOOM] = { school = "magic", rank = 1, type = "defensive", hp = 50 },
    [AA.id.spell.LIFEBLOOM_2] = { school = "magic", rank = 1, type = "defensive", hp = 50 },
    [AA.id.spell.ENVELOPING_MIST] = { school = "magic", rank = 1, type = "defensive", hp = 50 },
    [AA.id.spell.ADAPTIVE_SWARM_BUFF] = { school = "magic", rank = 1, type = "defensive", hp = 50 },
    -- MoP new buffs added on 2025-03-08
    [774] = { school = "magic", rank = 1, type = "defensive", hp = 50 }, -- rejuvenation
    [8936] = { school = "magic", rank = 1, type = "defensive", hp = 50 }, -- regrowth
    [119611] = { school = "magic", rank = 1, type = "defensive", hp = 50 }, -- renewing mist
    [132120] = { school = "magic", rank = 1, type = "defensive", hp = 50 }, -- enveloping mist
    [61295] = { school = "magic", rank = 1, type = "defensive", hp = 50 }, -- riptide

    -- MAGIC \226\128\148 Priority 2 (defensive)
    [AA.id.spell.BLESSING_OF_PROTECTION] = { school = "magic", rank = 2, type = "defensive" },
    [AA.id.spell.ALTER_TIME] = { school = "magic", rank = 2, type = "defensive" },
    [AA.id.spell.ALTER_TIME_2] = { school = "magic", rank = 2, type = "defensive" },
    [AA.id.spell.TEMPORAL_SHIELD] = { school = "magic", rank = 2, type = "defensive" },

    -- MAGIC \226\128\148 Priority 3 (offensive)
    [AA.id.spell.SOUL_OF_THE_FOREST] = { school = "magic", rank = 3, type = "offensive" },
    [AA.id.spell.SOUL_OF_THE_FOREST_2] = { school = "magic", rank = 3, type = "offensive" },
    [AA.id.spell.POWER_INFUSION] = { school = "magic", rank = 3, type = "offensive" },
    [AA.id.spell.ICE_FORM] = { school = "magic", rank = 3, type = "offensive" },
    [AA.id.spell.BLOODLUST] = { school = "magic", rank = 3, type = "offensive" },
    [AA.id.spell.HEROISM] = { school = "magic", rank = 3, type = "offensive" },
    [AA.id.spell.PRIMAL_RAGE] = { school = "magic", rank = 3, type = "offensive" },

    -- MAGIC \226\128\148 Priority 5 (defensive)
    [AA.id.spell.THORNS] = { school = "magic", rank = 5, type = "defensive" },
    [AA.id.spell.BLISTERING_SCALES] = { school = "magic", rank = 5, type = "defensive" },
    [AA.id.spell.BLESSING_OF_FREEDOM] = { school = "magic", rank = 5, type = "defensive" },
    [AA.id.spell.BLESSING_OF_FREEDOM_2] = { school = "magic", rank = 5, type = "defensive" },

    -- MAGIC \226\128\148 Priority 6 (utility)
    [AA.id.spell.DIVINE_FAVOR] = { school = "magic", rank = 6, type = "utility" },
    [AA.id.spell.SPIRITWALKERS_GRACE] = { school = "magic", rank = 6, type = "utility" },
    [AA.id.spell.INNERVATE] = { school = "magic", rank = 6, type = "utility" },
    -- Note: Duplicate in legacy list; preserved as-is
    [AA.id.spell.SOUL_OF_THE_FOREST] = { school = "magic", rank = 6, type = "utility" },

    -- MAGIC \226\128\148 Priority 7 (utility/raid buffs)
    [AA.id.spell.ARCANE_INTELLECT] = { school = "magic", rank = 7, type = "utility" },
    [AA.id.spell.POWER_WORD_FORTITUDE] = { school = "magic", rank = 7, type = "utility" },
    [AA.id.spell.MARK_OF_THE_WILD] = { school = "magic", rank = 7, type = "utility" },
    [AA.id.spell.SKYFURY] = { school = "magic", rank = 7, type = "utility" },
}

local pvpInterruptsList = {
    -- HEAL
    [AA.id.spell.SYMBOL_OF_HOPE] = { type = "beneficial", channel = true, school = "holy" },
    [AA.id.spell.DIVINE_HYMN] = { type = "beneficial", channel = true, school = "holy" },
    [AA.id.spell.ANCIENT_OF_LORE] = { type = "beneficial", school = "nature" },
    [AA.id.spell.MASS_DISPEL] = { type = "beneficial", skipHealerCheck = true, school = "holy" },
    [AA.id.spell.ULTIMATE_PENITENCE] = {
        type = "beneficial",
        school = "holy"
    },
    [12051] = { type = "beneficial", school = "arcane" }, -- Evocation
    [AA.id.spell.NULLIFYING_SHROUD] = { type = "beneficial", school = "arcane" },
    [AA.id.spell.TRANQUILITY] = { type = "beneficial", channel = true, school = "nature" },
    [AA.id.spell.SUMMON_FELHUNTER] = { type = "beneficial", school = "shadow" },
    [AA.id.spell.SUMMON_IMP] = { type = "beneficial", school = "shadow" },
    [31687] = { type = "beneficial", school = "frost" }, -- Summon Water Elemental
    [AA.id.spell.HALO] = { type = "beneficial", skipHealerCheck = true, school = "holy" },
    [AA.id.spell.HALO_2] = { type = "beneficial", skipHealerCheck = true, school = "holy" },
    [AA.id.spell.SHIFTING_POWER] = { type = "beneficial", skipHealerCheck = true, school = "arcane" },
    [AA.id.spell.HAND_OF_DIVINITY] = { type = "beneficial", school = "holy" },
    [AA.id.spell.TYRS_DELIVERANCE] = { type = "beneficial", school = "holy" },
    [AA.id.spell.PENANCE] = { type = "beneficial", channel = true, moving = true, school = "holy" },
    [AA.id.spell.PENANCE_2] = { type = "beneficial", channel = true, moving = true, school = "holy" },
    [AA.id.spell.PENANCE_3] = { type = "beneficial", channel = true, moving = true, school = "holy" },

    -- RESURRECTIONS
    [AA.id.spell.RESURRECTION] = { type = "beneficial", skipHealerCheck = true, school = "holy" }, -- Resurrection
    [7328] = { type = "beneficial", skipHealerCheck = true, school = "holy" }, -- Redemption
    [2008] = { type = "beneficial", skipHealerCheck = true, school = "nature" }, -- Ancestral Spirit
    [50769] = { type = "beneficial", skipHealerCheck = true, school = "nature" }, -- Revive
    [982] = { type = "beneficial", skipHealerCheck = true, school = "nature", ccOnly = true }, -- Revive Pet
    [AA.id.spell.DEMONIC_GATEWAY] = { type = "beneficial", skipHealerCheck = true, school = "shadow" }, -- Demonic Gateway

    [AA.id.spell.DARK_REPRIMAND] = { type = "heal", channel = true, moving = true, school = "shadow" },
    [AA.id.spell.DARK_REPRIMAND_2] = { type = "heal", channel = true, moving = true, school = "shadow" },
    [400171] = { type = "heal", channel = true, moving = true, school = "shadow" },
    [1232592] = { type = "heal", channel = true, moving = true, school = "shadow" },
    [1232615] = { type = "heal", channel = true, moving = true, school = "shadow" },
    [400169] = { type = "heal", channel = true, moving = true, school = "shadow" },
    [400187] = { type = "heal", channel = true, moving = true, school = "shadow" },

    [AA.id.spell.FLASH_HEAL] = { type = "heal", school = "holy" },
    [AA.id.spell.HEAL] = { type = "heal", school = "holy" },
    [AA.id.spell.VOID_BLAST] = { type = "heal", school = "shadow" },
    [AA.id.spell.VOID_BLAST_2] = { type = "heal", school = "shadow" },
    [AA.id.spell.HEALING_SURGE] = { type = "heal", school = "nature" },
    [AA.id.spell.HEALING_WAVE] = { type = "heal", school = "nature" },
    [AA.id.spell.CHAIN_HEAL] = { type = "heal", school = "nature" },
    [AA.id.spell.REGROWTH] = { type = "heal", school = "nature" },
    [AA.id.spell.NOURISH] = { type = "heal", school = "nature" },
    [AA.id.spell.WILD_GROWTH] = { type = "heal", school = "nature" },
    [AA.id.spell.HOLY_LIGHT] = { type = "heal", school = "holy" },
    [AA.id.spell.HOLY_LIGHT_2] = { type = "heal", school = "holy" },
    [AA.id.spell.ESSENCE_FONT] = { type = "heal", school = "nature" },
    [AA.id.spell.SOOTHING_MIST] = { type = "heal", school = "nature", channel = true, moving = true },
    [AA.id.spell.DREAM_BREATH] = { type = "heal", channel = true, moving = true, school = "nature" },
    [AA.id.spell.SPIRITBLOOM] = { type = "heal", channel = true, moving = true, school = "nature" },
    [AA.id.spell.CHRONO_FLAMES] = { type = "heal", school = "arcane" },
    [73920] = { type = "heal", school = "nature" }, -- Healing Rain
    [596] = { type = "heal", school = "holy" }, -- Prayer of Healing
    [116694] = { type = "heal", school = "nature" }, -- Surging Mist
    [82326] = { type = "heal", school = "holy" }, -- Holy Light (Divine Light)
    [32546] = { type = "heal", school = "holy" }, -- Binding Heal
    [63242] = { type = "heal", school = "nature" }, -- Nourish
    [1262763] = { type = "heal", school = "holy" }, -- Benediction

    -- DMG
    [403] = { type = "damage", school = "nature" }, -- Lightning Bolt
    [421] = { type = "damage", school = "nature" }, -- Chain Lightning
    [116] = { type = "damage", school = "frost" }, -- Frostbolt
    [8092] = { type = "damage", school = "shadow" }, -- Mind Blast
    [15407] = { type = "damage", channel = true, school = "shadow" }, -- Mind Flay
    [2912] = { type = "damage", school = "arcane" }, -- Starfire
    [5176] = { type = "damage", school = "nature" }, -- Wrath
    [AA.id.spell.MIND_FLAY_INSANITY] = { type = "damage", channel = true, school = "shadow" },
    [AA.id.spell.CHAOS_BOLT] = { type = "damage" },
    [AA.id.spell.ARCANE_SURGE] = { type = "offensive", school = "arcane" },
    [AA.id.spell.ARCANE_MISSILES] = { type = "damage", moving = true, channel = true, school = "arcane" },
    [AA.id.spell.GREATER_PYROBLAST] = { type = "damage", school = "fire" },
    [11366] = { type = "damage", school = "fire" }, -- Pyroblast
    [AA.id.spell.DISINTEGRATE] = { type = "damage", channel = true, moving = true, school = "arcane" },
    [AA.id.spell.LAVA_BURST] = { type = "damage", school = "fire" },
    [AA.id.spell.GLACIAL_SPIKE] = { type = "damage", school = "frost" },
    [AA.id.spell.FULL_MOON] = { type = "damage", school = "arcane" },
    [78674] = { type = "damage", school = "arcane" }, -- Starsurge
    [AA.id.spell.ERUPTION] = { type = "damage", school = "fire" },
    [AA.id.spell.VAMPIRIC_TOUCH] = { type = "damage", school = "shadow" },
    [AA.id.spell.MALEFIC_RAPTURE] = { type = "damage", school = "shadow" },
    [AA.id.spell.UNSTABLE_AFFLICTION] = { type = "damage", school = "shadow" },
    [AA.id.spell.UNSTABLE_AFFLICTION_2] = { type = "damage", school = "shadow" },
    [AA.id.spell.UNSTABLE_AFFLICTION_3] = { type = "damage", school = "shadow" },
    [AA.id.spell.UNSTABLE_AFFLICTION_4] = { type = "damage", school = "shadow" },
    [AA.id.spell.UNSTABLE_AFFLICTION_5] = { type = "damage", school = "shadow" },
    [AA.id.spell.UNSTABLE_AFFLICTION_6] = { type = "damage", school = "shadow" },
    [AA.id.spell.UNSTABLE_AFFLICTION_7] = { type = "damage", school = "shadow" },
    [AA.id.spell.UNSTABLE_AFFLICTION_8] = { type = "damage", school = "shadow" },
    [AA.id.spell.UNSTABLE_AFFLICTION_9] = { type = "damage", school = "shadow" },
    [AA.id.spell.UNSTABLE_AFFLICTION_10] = { type = "damage", school = "shadow" },
    [AA.id.spell.UNSTABLE_AFFLICTION_11] = { type = "damage", school = "shadow" },
    [AA.id.spell.UNSTABLE_AFFLICTION_12] = { type = "damage", school = "shadow" },
    [AA.id.spell.UNSTABLE_AFFLICTION_13] = { type = "damage", school = "shadow" },
    [AA.id.spell.HAUNT] = { type = "damage", school = "shadow" },
    [AA.id.spell.HAND_OF_GULDAN] = { type = "damage", school = "shadow" },
    [AA.id.spell.CALL_DREADSTALKERS] = { type = "damage", school = "shadow" },
    [AA.id.spell.DEMONBOLT] = { type = "damage", school = "shadow" },
    [AA.id.spell.FROST_BOMB] = { type = "damage", school = "frost" },
    [113092] = { type = "damage", school = "frost" }, -- Frost Bomb (legacy)
    [AA.id.spell.SHADOWBOLT] = { type = "damage", school = "shadow" },
    [AA.id.spell.MIND_SPIKE] = { type = "damage", school = "shadow" },
    [103103] = { type = "damage", channel = true, school = "shadow" }, -- Malefic Grasp
    [AA.id.spell.FROSTFIRE_BOLT] = { type = "damage", school = "frost" },
    [473662] = { type = "damage", school = "shadow" }, -- Consume
    [1217610] = { type = "damage", school = "shadow" }, -- Devour

    -- OFFENSIVE
    [AA.id.spell.FISTS_OF_FURY] = { type = "offensive", channel = true, ccOnly = true, moving = true, school = "physical" },
    [AA.id.spell.SLICING_WINDS] = { type = "offensive", channel = true, ccOnly = true, moving = true, school = "physical" },
    [473728] = { type = "offensive", channel = true, ccOnly = true, moving = true, school = "shadow" }, -- Void Ray

    [AA.id.spell.CONVOKE_THE_SPIRITS] = { type = "offensive", channel = true, moving = true, school = "nature" },
    [AA.id.spell.LIGHTNING_LASSO] = { type = "cc", channel = true, moving = true, school = "nature" },
    [305483] = { type = "cc", channel = true, moving = true, school = "nature" },
    [AA.id.spell.RAY_OF_FROST] = { type = "offensive", channel = true, school = "frost" },
    [AA.id.spell.VOID_TORRENT] = { type = "offensive", channel = true, moving = true, school = "shadow" },
    [AA.id.spell.ETERNITY_SURGE] = { type = "offensive", channel = true, moving = true, school = "arcane" },
    [AA.id.spell.FIRE_BREATH] = { type = "offensive", channel = true, moving = true, school = "fire" },
    [AA.id.spell.KLEPTOMANIA] = { type = "offensive", channel = true, moving = true, school = "arcane" },

    [AA.id.spell.SOUL_ROT] = { type = "offensive", school = "shadow" },
    [AA.id.spell.SUMMON_DEMONIC_TYRANT] = { type = "offensive", school = "shadow" },
    [AA.id.spell.STORMKEEPER] = { type = "offensive", school = "nature" },
    [AA.id.spell.MINDGAMES] = { type = "offensive", school = "shadow" },
    [AA.id.spell.EBON_MIGHT] = { type = "offensive", school = "fire" },
    [AA.id.spell.VOID_ERUPTION] = { type = "offensive", school = "shadow" },
    [AA.id.spell.DARK_ASCENSION] = { type = "offensive", school = "shadow" },
    [AA.id.spell.ICE_WALL] = { type = "offensive", school = "frost" },
    [436358] = { type = "offensive", ccOnly = true, school = "physical" }, -- Demolish

    -- CC
    [AA.id.spell.MESMERIZE] = { type = "cc", dr = AA.id.dr.DISORIENT, school = "shadow" }, -- Mesmerize
    [AA.id.spell.SCARE_BEAST] = { type = "cc", dr = AA.id.dr.DISORIENT, school = "nature" },
    [AA.id.spell.SEDUCTION] = { type = "cc", dr = AA.id.dr.DISORIENT, channel = true, school = "shadow" },
    [AA.id.spell.BLINDING_LIGHT] = { type = "cc", dr = AA.id.dr.DISORIENT, school = "holy" }, -- Blinding Light
    [AA.id.spell.MIND_CONTROL] = { type = "cc", dr = AA.id.dr.MC, channel = true, school = "shadow" },
    [14515] = { type = "cc", dr = AA.id.dr.MC, channel = true, school = "shadow" }, -- Dominate Mind
    [AA.id.spell.SEARING_GLARE] = { type = "cc", dr = AA.id.dr.STUN, school = "holy" },
    [AA.id.spell.SHADOWFURY] = { type = "cc", dr = AA.id.dr.STUN, school = "shadow" },
    [AA.id.spell.SONG_OF_CHI_JI] = { type = "cc", dr = AA.id.dr.DISORIENT, school = "nature" },
    [AA.id.spell.HIBERNATE] = { type = "cc", dr = AA.id.dr.INCAPACITATE, school = "nature" },
    [AA.id.spell.POLYMORPH_1] = { type = "cc", dr = AA.id.dr.POLY, school = "arcane" },
    [AA.id.spell.POLYMORPH_2] = { type = "cc", dr = AA.id.dr.POLY, school = "arcane" },
    [AA.id.spell.POLYMORPH_3] = { type = "cc", dr = AA.id.dr.POLY, school = "arcane" },
    [AA.id.spell.POLYMORPH_4] = { type = "cc", dr = AA.id.dr.POLY, school = "arcane" },
    [AA.id.spell.POLYMORPH_5] = { type = "cc", dr = AA.id.dr.POLY, school = "arcane" },
    [AA.id.spell.POLYMORPH_6] = { type = "cc", dr = AA.id.dr.POLY, school = "arcane" },
    [AA.id.spell.POLYMORPH_7] = { type = "cc", dr = AA.id.dr.POLY, school = "arcane" },
    [AA.id.spell.POLYMORPH_8] = { type = "cc", dr = AA.id.dr.POLY, school = "arcane" },
    [AA.id.spell.POLYMORPH_9] = { type = "cc", dr = AA.id.dr.POLY, school = "arcane" },
    [AA.id.spell.POLYMORPH_10] = { type = "cc", dr = AA.id.dr.POLY, school = "arcane" },
    [AA.id.spell.POLYMORPH_11] = { type = "cc", dr = AA.id.dr.POLY, school = "arcane" },
    [AA.id.spell.POLYMORPH_12] = { type = "cc", dr = AA.id.dr.POLY, school = "arcane" },
    [AA.id.spell.POLYMORPH_13] = { type = "cc", dr = AA.id.dr.POLY, school = "arcane" },
    [AA.id.spell.POLYMORPH_14] = { type = "cc", dr = AA.id.dr.POLY, school = "arcane" },
    [AA.id.spell.POLYMORPH_15] = { type = "cc", dr = AA.id.dr.POLY, school = "arcane" },
    [AA.id.spell.POLYMORPH_16] = { type = "cc", dr = AA.id.dr.POLY, school = "arcane" },
    [AA.id.spell.POLYMORPH_17] = { type = "cc", dr = AA.id.dr.POLY, school = "arcane" },
    [AA.id.spell.FEAR] = { type = "cc", dr = AA.id.dr.FEAR, school = "shadow" },
    [AA.id.spell.FEAR_2] = { type = "cc", dr = AA.id.dr.FEAR, school = "shadow" },
    [AA.id.spell.FEAR_3] = { type = "cc", dr = AA.id.dr.FEAR, school = "shadow" },
    [AA.id.spell.CYCLONE] = { type = "cc", dr = AA.id.dr.CYCLONE, school = "nature" },
    [113506] = { type = "cc", dr = AA.id.dr.CYCLONE, school = "nature" }, -- Cyclone
    [AA.id.spell.REPENTANCE] = { type = "cc", dr = AA.id.dr.POLY, school = "holy" },
    [AA.id.spell.HEX_1] = { type = "cc", dr = AA.id.dr.POLY, school = "nature" },
    [AA.id.spell.HEX_2] = { type = "cc", dr = AA.id.dr.POLY, school = "nature" },
    [AA.id.spell.HEX_3] = { type = "cc", dr = AA.id.dr.POLY, school = "nature" },
    [AA.id.spell.HEX_4] = { type = "cc", dr = AA.id.dr.POLY, school = "nature" },
    [AA.id.spell.HEX_5] = { type = "cc", dr = AA.id.dr.POLY, school = "nature" },
    [AA.id.spell.HEX_6] = { type = "cc", dr = AA.id.dr.POLY, school = "nature" },
    [AA.id.spell.HEX_7] = { type = "cc", dr = AA.id.dr.POLY, school = "nature" },
    [AA.id.spell.HEX_8] = { type = "cc", dr = AA.id.dr.POLY, school = "nature" },
    [AA.id.spell.HEX_9] = { type = "cc", dr = AA.id.dr.POLY, school = "nature" },
    [AA.id.spell.SLEEP_WALK] = { type = "cc", dr = AA.id.dr.DISORIENT, school = "nature" },
    [AA.id.spell.RING_OF_FROST] = { type = "cc", dr = AA.id.dr.POLY, school = "frost" },
    [102051] = { type = "cc", dr = AA.id.dr.SILENCE, school = "frost" }, -- Frostjaw
    [AA.id.spell.TURN_EVIL] = { type = "cc", dr = AA.id.dr.FEAR, school = "holy" },
    [10326] = { type = "cc", dr = AA.id.dr.FEAR, school = "holy" }, -- Turn Evil
    [AA.id.spell.PSYCHIC_TERROR] = { type = "cc", dr = AA.id.dr.FEAR, school = "shadow" },
    [AA.id.spell.MESMERIZE] = { type = "cc", dr = AA.id.dr.DISORIENT, school = "shadow" },
}

-- PvP Totems (object/unit IDs) \226\128\148 numeric list
-- Mirrors previous AA.totemIDs usage as a centralized list component
local pvpTotemsDefault = {
    [14466] = { spell = 23333 }, -- Horde Battle Standard
    [14465] = { spell = 23335 }, -- Alliance Battle Standard
    [65282] = { spell = 108920 }, -- Void Tendril
    [107100] = { spell = 112866 }, -- Observer
    [101398] = { spell = 211522 }, -- Psyfiend
    [119052] = { spell = 236320 }, -- War Banner
    [104818] = { spell = 207399 }, -- Ancestral Protection Totem
    [53006] = { spell = 98008 }, -- Spirit Link Totem
    [2630] = { spell = 2484 }, -- Earthbind Totem
    [60561] = { spell = 51485 }, -- Earthgrab Totem
    [61245] = { spell = 192058 }, -- Capacitor Totem
    [5925] = { spell = 204336 }, -- Grounding Totem
    [105427] = { spell = 204330 }, -- Totem of Wrath (Skyfury Totem)
    [5913] = { spell = 8143 }, -- Tremor Totem
    [105451] = { spell = 204331 }, -- Counterstrike Totem
    [6112] = { spell = 8512 }, -- Windfury Totem
    [179867] = { spell = 355580 }, -- Static Field Totem
    [5923] = { spell = 383013 }, -- Poison Cleansing Totem
    [10467] = { spell = 16191 }, -- Mana Tide Totem
    --[100943] = { spell = 198838 }, -- Earthen Wall Totem
    [47649] = { spell = 88747 }, -- Wild Mushroom
    [59399] = { spell = 114207 }, -- Skull Banner
    [59390] = { spell = 114192 }, -- Mocking Banner
    [59398] = { spell = 114203 }, -- Demoralizing Banner
    [59764] = { spell = 108280 }, -- Healing Tide Totem
    [59190] = { spell = 108921 }, -- Psyfiend (duplicate entry, different spell)
    [59717] = { spell = 108273 }, -- Windwalk Totem (Wind Rush Totem)
    [3527] = { spell = 5394 }, -- Healing Stream Totem
    [64571] = { spell = 126135 }, -- Lightwell MoP
    [5925] = { spell = 8177 }, -- Grounding Totem MoP
}



-- PvP Dispels (by school)
-- Default entries migrated from legacy pvpDebuffs for list-driven control
local pvpDispelsDefault = {
    -- MAGIC \226\128\148 Priority 1 (stuns/urgent, stealth marks)
    [770] = { school = "magic", type = "other", rank = 1 }, -- Faerie Fire (anti-stealth)
    [1130] = { school = "magic", type = "other", rank = 1 }, -- Hunter's Mark (anti-stealth)
    [130736] = { school = "magic", type = "dmg", rank = 1 }, -- Soul Reaper window

    [115001] = { school = "magic", type = "stun", rank = 1 }, -- Remorseless Winter
    [44572] = { school = "magic", type = "stun", rank = 1 }, -- Deep Freeze
    [85387] = { school = "magic", type = "stun", rank = 1 },
    [105593] = { school = "magic", type = "stun", rank = 1 },
    [AA.id.spell.HAMMER_OF_JUSTICE] = { school = "magic", type = "stun", rank = 1 },
    [AA.id.spell.BINDING_SHOT_STUN_DEBUFF] = { school = "magic", type = "stun", rank = 1 },
    [AA.id.spell.PSYCHIC_HORROR] = { school = "magic", type = "stun", rank = 1 },
    [AA.id.spell.SHADOWFURY] = { school = "magic", type = "stun", rank = 1 },
    [AA.id.spell.CHAOS_NOVA] = { school = "magic", type = "stun", rank = 1 },
    [AA.id.spell.SNOWDRIFT_STUN] = { school = "magic", type = "stun", rank = 1 },
    [AA.id.spell.TERROR_OF_THE_SKIES] = { school = "magic", type = "stun", rank = 1 },
    [AA.id.spell.ABSOLUTE_ZERO] = { school = "magic", type = "stun", rank = 1 },
    [AA.id.spell.DEATH_OF_WINTER_STUN] = { school = "magic", type = "stun", rank = 1 },
    [1234195] = { school = "magic", type = "stun", rank = 1 }, -- DH void nova (magic, stun)

    -- MAGIC \226\128\148 Priority 2 (breakable CC)
    [AA.id.spell.PSYCHIC_TERROR] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.MESMERIZE] = { school = "magic", type = "bcc", rank = 2 },
    [324263] = { school = "magic", type = "bcc", rank = 2 },
    [202274] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.BLINDING_LIGHT_DEBUFF] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.RING_OF_FROST_DEBUFF] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.HOWL_OF_TERROR] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.SEDUCTION] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.PSYCHIC_SCREAM] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.FREEZING_TRAP_DEBUFF] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.SCARE_BEAST] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.SLEEP_WALK] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.REPENTANCE] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.MASS_POLYMORPH] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.POLYMORPH_1] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.POLYMORPH_2] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.POLYMORPH_3] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.POLYMORPH_4] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.POLYMORPH_5] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.POLYMORPH_6] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.POLYMORPH_7] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.POLYMORPH_8] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.POLYMORPH_9] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.POLYMORPH_10] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.POLYMORPH_11] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.POLYMORPH_12] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.POLYMORPH_13] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.POLYMORPH_14] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.POLYMORPH_15] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.POLYMORPH_16] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.POLYMORPH_17] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.DRAGONS_BREATH] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.FEAR] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.FEAR_2] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.FEAR_3] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.SIGIL_OF_MISERY] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.MORTAL_COIL] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.SONG_OF_CHI_JI] = { school = "magic", type = "bcc", rank = 2 },
    [198909] = { school = "magic", type = "bcc", rank = 2 }, -- Song of Chi'ji (debuff aura)
    [AA.id.spell.HIBERNATE] = { school = "magic", type = "bcc", rank = 2 },
    [AA.id.spell.TURN_EVIL] = { school = "magic", type = "bcc", rank = 2 },
    [13327] = { school = "magic", type = "bcc", rank = 2 }, -- Reckless Charge
    [65545] = { school = "magic", type = "bcc", rank = 2 }, -- Psychic Horror
    [13181] = { school = "magic", type = "bcc", rank = 2 },
    [137143] = { school = "magic", type = "bcc", rank = 2 },

    -- MAGIC \226\128\148 Priority 3 (silences, dots, harmful effects)
    [196364] = { school = "magic", type = "silence", rank = 3 },
    [217824] = { school = "magic", type = "silence", rank = 3 },
    [80483] = { school = "magic", type = "silence", rank = 3 },
    [69179] = { school = "magic", type = "silence", rank = 3 },
    [31935] = { school = "magic", type = "silence", rank = 3 },
    [137460] = { school = "magic", type = "silence", rank = 3 },
    [102051] = { school = "magic", type = "silence", rank = 3 },
    [25046] = { school = "magic", type = "silence", rank = 3 },
    [28730] = { school = "magic", type = "silence", rank = 3 },
    [50613] = { school = "magic", type = "silence", rank = 3 },
    [31117] = { school = "magic", type = "silence", rank = 3 },
    [43523] = { school = "magic", type = "silence", rank = 3 },
    [24259] = { school = "magic", type = "silence", rank = 3 },
    [55021] = { school = "magic", type = "silence", rank = 3 },
    [34490] = { school = "magic", type = "silence", rank = 3 },
    [35334] = { school = "magic", type = "silence", rank = 3 },
    [44957] = { school = "magic", type = "silence", rank = 3 },
    [AA.id.spell.SILENCE] = { school = "magic", type = "silence", rank = 3 },
    [AA.id.spell.STRANGULATE] = { school = "magic", type = "silence", rank = 3 },
    [AA.id.spell.SPHERE_OF_DESPAIR] = { school = "magic", type = "silence", rank = 3 },
    [AA.id.spell.FAERIE_SWARM] = { school = "magic", type = "silence", rank = 3 },
    [AA.id.spell.SEARING_GLARE_DEBUFF] = { school = "magic", type = "silence", rank = 3 },
    [AA.id.spell.MINDGAMES] = { school = "magic", type = "silence", rank = 3 },

    [AA.id.spell.OPPRESSING_ROAR] = { school = "magic", type = "other", rank = 3 },
    [AA.id.spell.DENOUNCE] = { school = "magic", type = "other", rank = 3 },
    [589] = { school = "magic", type = "dmg", rank = 3 }, -- Shadow Word: Pain
    [AA.id.spell.ADAPTIVE_SWARM_DEBUFF] = { school = "magic", type = "dmg", rank = 3 },
    [AA.id.spell.ADAPTIVE_SWARM_DEBUFF_2] = { school = "magic", type = "dmg", rank = 3 },
    [AA.id.spell.VAMPIRIC_TOUCH] = { school = "magic", type = "dmg", rank = 3 },
    [AA.id.spell.HAUNT] = { school = "magic", type = "dmg", rank = 3 },
    [AA.id.spell.SOUL_ROT] = { school = "magic", type = "dmg", rank = 3 },

    -- MAGIC \226\128\148 Priority 4 (roots)
    [285515] = { school = "magic", type = "root", rank = 4 }, -- Surge of Power
    [385700] = { school = "magic", type = "root", rank = 4 }, -- Frost Nova
    [198121] = { school = "magic", type = "root", rank = 4 }, -- Frostbite
    [378760] = { school = "magic", type = "root", rank = 4 }, -- Frostbite
    [356738] = { school = "magic", type = "root", rank = 4 }, -- Earth Unleashed
    [354051] = { school = "magic", type = "root", rank = 4 }, -- Nimble Steps
    [63685] = { school = "magic", type = "root", rank = 4 }, -- Freeze (Shaman MoP)
    [136634] = { school = "magic", type = "root", rank = 4 }, -- Narrow Escape
    [50245] = { school = "magic", type = "root", rank = 4 }, -- Pin
    [19975] = { school = "magic", type = "root", rank = 4 }, -- Entangling Roots
    [39965] = { school = "magic", type = "root", rank = 4 }, -- Frost Grenade
    [96294] = { school = "magic", type = "root", rank = 4 }, -- Chains of Ice
    [90327] = { school = "magic", type = "root", rank = 4 }, -- Lock Jaw
    [54706] = { school = "magic", type = "root", rank = 4 }, -- Venom Web Spray
    [4167] = { school = "magic", type = "root", rank = 4 }, -- Web
    [110693] = { school = "magic", type = "root", rank = 4 }, -- Frost Nova
    [87194] = { school = "magic", type = "root", rank = 4 }, -- Glyph of Mind Blast
    [96201] = { school = "magic", type = "root", rank = 4 }, -- Web Wrap
    [113275] = { school = "magic", type = "root", rank = 4 }, -- Entangling Roots
    [113770] = { school = "magic", type = "root", rank = 4 }, -- Entangling Roots
    [201589] = { school = "magic", type = "root", rank = 4 }, -- Entangling Roots
    [233582] = { school = "magic", type = "root", rank = 4 }, -- Entrenched in Flame
    [220107] = { school = "magic", type = "root", rank = 4 }, -- Frostbite (Water Elemental)
    [170855] = { school = "magic", type = "root", rank = 4 }, -- Entangling Roots (Nature's Grasp)
    [135373] = { school = "magic", type = "root", rank = 4 }, -- Entrapment
    [19185] = { school = "magic", type = "root", rank = 4 }, -- Entrapment
    [64803] = { school = "magic", type = "root", rank = 4 }, -- Entrapment
    [111340] = { school = "magic", type = "root", rank = 4 }, -- Ice Ward
    [123407] = { school = "magic", type = "root", rank = 4 }, -- Spinning Fire Blossom
    [AA.id.spell.FREEZE] = { school = "magic", type = "root", rank = 4 },
    [AA.id.spell.DEATHCHILL_1] = { school = "magic", type = "root", rank = 4 },
    [AA.id.spell.DEATHCHILL_2] = { school = "magic", type = "root", rank = 4 },
    [AA.id.spell.FROST_NOVA] = { school = "magic", type = "root", rank = 4 },
    [AA.id.spell.ENTANGLING_ROOTS] = { school = "magic", type = "root", rank = 4 },
    [AA.id.spell.MASS_ENTANGLEMENT] = { school = "magic", type = "root", rank = 4 },
    [AA.id.spell.EARTHGRAB] = { school = "magic", type = "root", rank = 4 },
    [AA.id.spell.ENTRAPMENT] = { school = "magic", type = "root", rank = 4 },
    [AA.id.spell.ENTRAPMENT_2] = { school = "magic", type = "root", rank = 4 },
    [AA.id.spell.CATCH_OUT] = { school = "magic", type = "root", rank = 4 },
    [AA.id.spell.ICE_NOVA] = { school = "magic", type = "root", rank = 4 },
    [AA.id.spell.LANDSLIDE] = { school = "magic", type = "root", rank = 4 },
    [AA.id.spell.FROSTBITE] = { school = "magic", type = "root", rank = 4 },

    -- MAGIC \226\128\148 Priority 5 (damage over utility)
    [194599] = { school = "magic", type = "dmg", rank = 5 }, -- Black Arrow
    [80003] = { school = "magic", type = "dmg", rank = 5 }, -- Black Arrow (MoP)
    [3674] = { school = "magic", type = "dmg", rank = 5 }, -- Black Arrow (MoP)
    [AA.id.spell.FROST_BOMB] = { school = "magic", type = "dmg", rank = 5 },
    [AA.id.spell.EXPLOSIVE_SHOT] = { school = "magic", type = "dmg", rank = 5 },
    [AA.id.spell.RING_OF_FIRE_1] = { school = "magic", type = "dmg", rank = 5 },
    [AA.id.spell.RING_OF_FIRE_2] = { school = "magic", type = "dmg", rank = 5 },
    [AA.id.spell.TRUTHS_WAKE] = { school = "magic", type = "dmg", rank = 5 },

    -- POISON
    [19386] = { school = "poison", type = "bcc", rank = 2 }, -- Wyvern Sting
    [AA.id.spell.SPIDER_VENOM] = { school = "poison", type = "silence", rank = 3 },
    [202933] = { school = "poison", type = "silence", rank = 3 }, -- Spider Sting
    [115197] = { school = "poison", type = "root", rank = 4 }, -- Partial Paralysis

    -- CURSE
    [AA.id.spell.HEX_1] = { school = "curse", type = "bcc", rank = 2 },
    [AA.id.spell.HEX_2] = { school = "curse", type = "bcc", rank = 2 },
    [AA.id.spell.HEX_3] = { school = "curse", type = "bcc", rank = 2 },
    [AA.id.spell.HEX_4] = { school = "curse", type = "bcc", rank = 2 },
    [AA.id.spell.HEX_5] = { school = "curse", type = "bcc", rank = 2 },
    [AA.id.spell.HEX_6] = { school = "curse", type = "bcc", rank = 2 },
    [AA.id.spell.HEX_7] = { school = "curse", type = "bcc", rank = 2 },
    [AA.id.spell.HEX_8] = { school = "curse", type = "bcc", rank = 2 },
    [AA.id.spell.HEX_9] = { school = "curse", type = "bcc", rank = 2 },
    [80240] = { school = "curse", type = "other", rank = 3 }, -- Havoc
}

-- Expose lists to AA namespace for use in lists.lua
AA.defaultLists = AA.defaultLists or {}
AA.defaultLists.pvpPurge = pvpPurgeDefault
AA.defaultLists.pvpDispels = pvpDispelsDefault
AA.defaultLists.pvpInterrupts = pvpInterruptsList
AA.defaultLists.pvpTotems = pvpTotemsDefault
