-- aa/data/lists_pvp.lua
-- AA-OWNED COPY of the engine's default list data (was AA.Engine.defaultLists, set by
-- aa/interface/gui/tabs/lists_pvp.lua).
--
-- WHY A COPY AND NOT A READ: the vendored engine is scheduled for deletion once
-- the native Lists panel is proven, so the panel must never reach into
-- AA.Engine.defaultLists at runtime. Entries, ids and per-list field shapes are
-- byte-for-byte what the vendored file had, with three mechanical rewrites:
--   * Spell, class and diminishing-return constants from the engine ID table are replaced
--     by the literal they resolve to, so nothing here needs the engine env.
--   * AA.Engine.mergeTables becomes a file-local of the same body (aa/utils/lists.lua:3).
--   * non-ASCII em dashes in comments become "--" (tools/check_ascii.py).
-- ONE-WAY PORT -- HAND-MAINTAINED. Do NOT re-run the port over this file.
-- Owner ruling 2026-08-08 (task #7): this file is edited directly from here on.
-- Re-porting would report success while silently discarding every correction --
-- the loss would look exactly like data that was never changed. Vendor updates
-- must be merged in by hand, entry by entry.
local Host, AA = ...

AA.ListDefaults = AA.ListDefaults or {}

-- PvP Purge (buffs to purge by school)
-- Migrated from aura/purge.lua; category renamed to type and
-- previous "danger" entries mapped to type="defensive" with hp=50 (optional slider)
local pvpPurgeDefault = {
    -- ENRAGE
    [18499] = { school = "enrage", rank = 3, type = "defensive" }, -- Berserker Rage
    [5229] = { school = "enrage", rank = 3, type = "offensive" }, -- Enrage

    -- MAGIC -- Priority 1 (old: danger -> defensive + hp 50)
    [1253593] = { school = "magic", rank = 1, type = "defensive", hp = 50 }, -- Void Shield
    [17] = { school = "magic", rank = 1, type = "defensive", hp = 50 },
    [11426] = { school = "magic", rank = 1, type = "defensive", hp = 50 },
    [235450] = { school = "magic", rank = 1, type = "defensive", hp = 50 },
    [235313] = { school = "magic", rank = 1, type = "defensive", hp = 50 },
    [188550] = { school = "magic", rank = 1, type = "defensive", hp = 50 },
    [33763] = { school = "magic", rank = 1, type = "defensive", hp = 50 },
    [124682] = { school = "magic", rank = 1, type = "defensive", hp = 50 },
    [325748] = { school = "magic", rank = 1, type = "defensive", hp = 50 },
    -- MoP new buffs added on 2025-03-08
    [774] = { school = "magic", rank = 1, type = "defensive", hp = 50 }, -- rejuvenation
    [8936] = { school = "magic", rank = 1, type = "defensive", hp = 50 }, -- regrowth
    [119611] = { school = "magic", rank = 1, type = "defensive", hp = 50 }, -- renewing mist
    [132120] = { school = "magic", rank = 1, type = "defensive", hp = 50 }, -- enveloping mist
    [61295] = { school = "magic", rank = 1, type = "defensive", hp = 50 }, -- riptide

    -- MAGIC -- Priority 2 (defensive)
    [1022] = { school = "magic", rank = 2, type = "defensive" },
    [342246] = { school = "magic", rank = 2, type = "defensive" },
    [110909] = { school = "magic", rank = 2, type = "defensive" },
    [198111] = { school = "magic", rank = 2, type = "defensive" },

    -- MAGIC -- Priority 3 (offensive)
    [114108] = { school = "magic", rank = 3, type = "offensive" },
    [158478] = { school = "magic", rank = 3, type = "offensive" },
    [10060] = { school = "magic", rank = 3, type = "offensive" },
    [198144] = { school = "magic", rank = 3, type = "offensive" },
    [2825] = { school = "magic", rank = 3, type = "offensive" },
    [32182] = { school = "magic", rank = 3, type = "offensive" },
    [264667] = { school = "magic", rank = 3, type = "offensive" },

    -- MAGIC -- Priority 5 (defensive)
    [305497] = { school = "magic", rank = 5, type = "defensive" },
    [360827] = { school = "magic", rank = 5, type = "defensive" },
    [1044] = { school = "magic", rank = 5, type = "defensive" },
    [305395] = { school = "magic", rank = 5, type = "defensive" },

    -- MAGIC -- Priority 6 (utility)
    [210294] = { school = "magic", rank = 6, type = "utility" },
    [79206] = { school = "magic", rank = 6, type = "utility" },
    [29166] = { school = "magic", rank = 6, type = "utility" },
    -- Note: Duplicate in legacy list; preserved as-is
    [114108] = { school = "magic", rank = 6, type = "utility" },

    -- MAGIC -- Priority 7 (utility/raid buffs)
    [1459] = { school = "magic", rank = 7, type = "utility" },
    [21562] = { school = "magic", rank = 7, type = "utility" },
    [1126] = { school = "magic", rank = 7, type = "utility" },
    [462854] = { school = "magic", rank = 7, type = "utility" },
}

local pvpInterruptsList = {
    -- HEAL
    [64901] = { type = "beneficial", channel = true, school = "holy" },
    [64843] = { type = "beneficial", channel = true, school = "holy" },
    [473909] = { type = "beneficial", school = "nature" },
    [32375] = { type = "beneficial", skipHealerCheck = true, school = "holy" },
    [421453] = {
        type = "beneficial",
        school = "holy"
    },
    [12051] = { type = "beneficial", school = "arcane" }, -- Evocation
    [378464] = { type = "beneficial", school = "arcane" },
    [740] = { type = "beneficial", channel = true, school = "nature" },
    [691] = { type = "beneficial", school = "shadow" },
    [688] = { type = "beneficial", school = "shadow" },
    [31687] = { type = "beneficial", school = "frost" }, -- Summon Water Elemental
    [120517] = { type = "beneficial", skipHealerCheck = true, school = "holy" },
    [120517] = { type = "beneficial", skipHealerCheck = true, school = "holy" },
    [382440] = { type = "beneficial", skipHealerCheck = true, school = "arcane" },
    [414273] = { type = "beneficial", school = "holy" },
    [200652] = { type = "beneficial", school = "holy" },
    [47540] = { type = "beneficial", channel = true, moving = true, school = "holy" },
    [47757] = { type = "beneficial", channel = true, moving = true, school = "holy" },
    [47758] = { type = "beneficial", channel = true, moving = true, school = "holy" },

    -- RESURRECTIONS
    [2006] = { type = "beneficial", skipHealerCheck = true, school = "holy" }, -- Resurrection
    [7328] = { type = "beneficial", skipHealerCheck = true, school = "holy" }, -- Redemption
    [2008] = { type = "beneficial", skipHealerCheck = true, school = "nature" }, -- Ancestral Spirit
    [50769] = { type = "beneficial", skipHealerCheck = true, school = "nature" }, -- Revive
    [982] = { type = "beneficial", skipHealerCheck = true, school = "nature", ccOnly = true }, -- Revive Pet
    [111771] = { type = "beneficial", skipHealerCheck = true, school = "shadow" }, -- Demonic Gateway

    [373130] = { type = "heal", channel = true, moving = true, school = "shadow" },
    [373129] = { type = "heal", channel = true, moving = true, school = "shadow" },
    [400171] = { type = "heal", channel = true, moving = true, school = "shadow" },
    [1232592] = { type = "heal", channel = true, moving = true, school = "shadow" },
    [1232615] = { type = "heal", channel = true, moving = true, school = "shadow" },
    [400169] = { type = "heal", channel = true, moving = true, school = "shadow" },
    [400187] = { type = "heal", channel = true, moving = true, school = "shadow" },

    [2061] = { type = "heal", school = "holy" },
    [2060] = { type = "heal", school = "holy" },
    [450215] = { type = "heal", school = "shadow" },
    [450405] = { type = "heal", school = "shadow" },
    [8004] = { type = "heal", school = "nature" },
    [77472] = { type = "heal", school = "nature" },
    [1064] = { type = "heal", school = "nature" },
    [8936] = { type = "heal", school = "nature" },
    [289022] = { type = "heal", school = "nature" },
    [48438] = { type = "heal", school = "nature" },
    [19750] = { type = "heal", school = "holy" },
    [19750] = { type = "heal", school = "holy" },
    [191837] = { type = "heal", school = "nature" },  -- Essence Font (Mistweaver) - STILL LIVE ON RETAIL as 231633, see task #17
    [115175] = { type = "heal", school = "nature", channel = true, moving = true },
    [355936] = { type = "heal", channel = true, moving = true, school = "nature" },
    [367226] = { type = "heal", channel = true, moving = true, school = "nature" },
    [431443] = { type = "heal", school = "arcane" },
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
    [391403] = { type = "damage", channel = true, school = "shadow" },
    [116858] = { type = "damage" },
    [365350] = { type = "offensive", school = "arcane" },
    [5143] = { type = "damage", moving = true, channel = true, school = "arcane" },
    [203286] = { type = "damage", school = "fire" },
    [11366] = { type = "damage", school = "fire" }, -- Pyroblast
    [356995] = { type = "damage", channel = true, moving = true, school = "arcane" },
    [51505] = { type = "damage", school = "fire" },
    [199786] = { type = "damage", school = "frost" },
    [274283] = { type = "damage", school = "arcane" },
    [78674] = { type = "damage", school = "arcane" }, -- Starsurge
    [395160] = { type = "damage", school = "fire" },
    [34914] = { type = "damage", school = "shadow" },
    [324536] = { type = "damage", school = "shadow" },
    [316099] = { type = "damage", school = "shadow" },
    [342938] = { type = "damage", school = "shadow" },
    [35183] = { type = "damage", school = "shadow" },
    [1219045] = { type = "damage", school = "shadow" },
    [233490] = { type = "damage", school = "shadow" },
    [233496] = { type = "damage", school = "shadow" },
    [233499] = { type = "damage", school = "shadow" },
    [233497] = { type = "damage", school = "shadow" },
    [233498] = { type = "damage", school = "shadow" },
    [251502] = { type = "damage", school = "shadow" },
    [342938] = { type = "damage", school = "shadow" },
    [196364] = { type = "damage", school = "shadow" },
    [30108] = { type = "damage", school = "shadow" },
    [48181] = { type = "damage", school = "shadow" },
    [105174] = { type = "damage", school = "shadow" },
    [104316] = { type = "damage", school = "shadow" },
    [264178] = { type = "damage", school = "shadow" },
    [390612] = { type = "damage", school = "frost" },
    [113092] = { type = "damage", school = "frost" }, -- Frost Bomb (legacy)
    [686] = { type = "damage", school = "shadow" },
    [73510] = { type = "damage", school = "shadow" },
    [103103] = { type = "damage", channel = true, school = "shadow" }, -- Malefic Grasp
    [431044] = { type = "damage", school = "frost" },
    [473662] = { type = "damage", school = "shadow" }, -- Consume
    [1217610] = { type = "damage", school = "shadow" }, -- Devour

    -- OFFENSIVE
    [113656] = { type = "offensive", channel = true, ccOnly = true, moving = true, school = "physical" },
    [1217413] = { type = "offensive", channel = true, ccOnly = true, moving = true, school = "physical" },
    [473728] = { type = "offensive", channel = true, ccOnly = true, moving = true, school = "shadow" }, -- Void Ray

    [391528] = { type = "offensive", channel = true, moving = true, school = "nature" },
    [305485] = { type = "cc", channel = true, moving = true, school = "nature" },
    [305483] = { type = "cc", channel = true, moving = true, school = "nature" },
    [205021] = { type = "offensive", channel = true, school = "frost" },
    [263165] = { type = "offensive", channel = true, moving = true, school = "shadow" },
    [382411] = { type = "offensive", channel = true, moving = true, school = "arcane" },
    [382266] = { type = "offensive", channel = true, moving = true, school = "fire" },
    [198100] = { type = "offensive", channel = true, moving = true, school = "arcane" },

    [386997] = { type = "offensive", school = "shadow" },
    [265187] = { type = "offensive", school = "shadow" },
    [191634] = { type = "offensive", school = "nature" },
    [375901] = { type = "offensive", school = "shadow" },
    [395152] = { type = "offensive", school = "fire" },
    [228260] = { type = "offensive", school = "shadow" },
    [391109] = { type = "offensive", school = "shadow" },
    [352278] = { type = "offensive", school = "frost" },
    [436358] = { type = "offensive", ccOnly = true, school = "physical" }, -- Demolish

    -- CC
    [115268] = { type = "cc", dr = "disorient", school = "shadow" }, -- Mesmerize
    [1513] = { type = "cc", dr = "disorient", school = "nature" },
    [6358] = { type = "cc", dr = "disorient", channel = true, school = "shadow" },
    [115750] = { type = "cc", dr = "disorient", school = "holy" }, -- Blinding Light
    [605] = { type = "cc", dr = "mc", channel = true, school = "shadow" },
    [14515] = { type = "cc", dr = "mc", channel = true, school = "shadow" }, -- Dominate Mind
    [410126] = { type = "cc", dr = "stun", school = "holy" },
    [30283] = { type = "cc", dr = "stun", school = "shadow" },
    [198898] = { type = "cc", dr = "disorient", school = "nature" },
    [2637] = { type = "cc", dr = "incapacitate", school = "nature" },
    [118] = { type = "cc", dr = "poly", school = "arcane" },
    [161372] = { type = "cc", dr = "poly", school = "arcane" },
    [460392] = { type = "cc", dr = "poly", school = "arcane" },
    [28272] = { type = "cc", dr = "poly", school = "arcane" },
    [161355] = { type = "cc", dr = "poly", school = "arcane" },
    [161354] = { type = "cc", dr = "poly", school = "arcane" },
    [61780] = { type = "cc", dr = "poly", school = "arcane" },
    [61721] = { type = "cc", dr = "poly", school = "arcane" },
    [161353] = { type = "cc", dr = "poly", school = "arcane" },
    [277792] = { type = "cc", dr = "poly", school = "arcane" },
    [321395] = { type = "cc", dr = "poly", school = "arcane" },
    [321395] = { type = "cc", dr = "poly", school = "arcane" },
    [61305] = { type = "cc", dr = "poly", school = "arcane" },
    [126819] = { type = "cc", dr = "poly", school = "arcane" },
    [277787] = { type = "cc", dr = "poly", school = "arcane" },
    [28271] = { type = "cc", dr = "poly", school = "arcane" },
    [391622] = { type = "cc", dr = "poly", school = "arcane" },
    [5782] = { type = "cc", dr = "fear", school = "shadow" },
    [118699] = { type = "cc", dr = "fear", school = "shadow" },
    [130616] = { type = "cc", dr = "fear", school = "shadow" },
    [33786] = { type = "cc", dr = "cyclone", school = "nature" },
    [113506] = { type = "cc", dr = "cyclone", school = "nature" }, -- Cyclone
    [20066] = { type = "cc", dr = "poly", school = "holy" },
    [51514] = { type = "cc", dr = "poly", school = "nature" },
    [210873] = { type = "cc", dr = "poly", school = "nature" },
    [211015] = { type = "cc", dr = "poly", school = "nature" },
    [211004] = { type = "cc", dr = "poly", school = "nature" },
    [211010] = { type = "cc", dr = "poly", school = "nature" },
    [277778] = { type = "cc", dr = "poly", school = "nature" },
    [277784] = { type = "cc", dr = "poly", school = "nature" },
    [269352] = { type = "cc", dr = "poly", school = "nature" },
    [309328] = { type = "cc", dr = "poly", school = "nature" },
    [360806] = { type = "cc", dr = "disorient", school = "nature" },
    [113724] = { type = "cc", dr = "poly", school = "frost" },
    [102051] = { type = "cc", dr = "silence", school = "frost" }, -- Frostjaw
    [145067] = { type = "cc", dr = "fear", school = "holy" },
    [10326] = { type = "cc", dr = "fear", school = "holy" }, -- Turn Evil
    [113792] = { type = "cc", dr = "fear", school = "shadow" },  -- Psychic Terror (Priest Psyfiend 211522, MoP only)
    [115268] = { type = "cc", dr = "disorient", school = "shadow" },
}

-- PvP Totems (object/unit IDs) -- numeric list
-- Mirrors previous AA.Engine.totemIDs usage as a centralized list component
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
    -- GATED, because the engine gates it and the port lost the gate.
    -- Source: `[5925] = { spell = AA.mop and 8177 or 204336 }`. The port
    -- split that into TWO ungated rows -- 204336 here and 8177 further
    -- down under "Grounding Totem MoP" -- and since the later one merges
    -- last it WON ON RETAIL, so this resolved to the MoP id 8177 where
    -- the engine resolves 204336. Grounding Totem is a stomp target, so the
    -- wrong id means the totem is never matched.
    -- AA.mop is `WOW_PROJECT_ID == 19` (aa/ported/dep/init.lua:38); tested
    -- directly here rather than through the engine table, because this is a
    -- host data file and AA here is the HOST table, not AA.Engine.
    [5925] = { spell = (WOW_PROJECT_ID == 19) and 8177 or 204336 }, -- Grounding Totem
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
    -- [5925] Grounding Totem MoP -- folded into the gated row above.
}



-- PvP Dispels (by school)
-- Default entries migrated from legacy pvpDebuffs for list-driven control
local pvpDispelsDefault = {
    -- MAGIC -- Priority 1 (stuns/urgent, stealth marks)
    [770] = { school = "magic", type = "other", rank = 1 }, -- Faerie Fire (anti-stealth)
    [1130] = { school = "magic", type = "other", rank = 1 }, -- Hunter's Mark (anti-stealth)
    [130736] = { school = "magic", type = "dmg", rank = 1 }, -- Soul Reaper window

    [115001] = { school = "magic", type = "stun", rank = 1 }, -- Remorseless Winter
    [44572] = { school = "magic", type = "stun", rank = 1 }, -- Deep Freeze
    [85387] = { school = "magic", type = "stun", rank = 1 },  -- Aftermath (Mage Fire proc-stun, Cata-MoP; talent attribution unconfirmed)
    [105593] = { school = "magic", type = "stun", rank = 1 },  -- Fist of Justice (Paladin, MoP only; replaces Hammer of Justice 853)
    [853] = { school = "magic", type = "stun", rank = 1 },
    [117526] = { school = "magic", type = "stun", rank = 1 },
    [64044] = { school = "magic", type = "stun", rank = 1 },
    [30283] = { school = "magic", type = "stun", rank = 1 },
    [179057] = { school = "magic", type = "stun", rank = 1 },
    [389831] = { school = "magic", type = "stun", rank = 1 },
    [371032] = { school = "magic", type = "stun", rank = 1 },
    [377048] = { school = "magic", type = "stun", rank = 1 },
    [287254] = { school = "magic", type = "stun", rank = 1 },
    [1234195] = { school = "magic", type = "stun", rank = 1 }, -- DH void nova (magic, stun)

    -- MAGIC -- Priority 2 (breakable CC)
    [113792] = { school = "magic", type = "bcc", rank = 2 },  -- Psychic Terror (Priest Psyfiend 211522, MoP only)
    [115268] = { school = "magic", type = "bcc", rank = 2 },
    [324263] = { school = "magic", type = "bcc", rank = 2 },
    [202274] = { school = "magic", type = "bcc", rank = 2 },
    [105421] = { school = "magic", type = "bcc", rank = 2 },
    [82691] = { school = "magic", type = "bcc", rank = 2 },
    [5484] = { school = "magic", type = "bcc", rank = 2 },
    [6358] = { school = "magic", type = "bcc", rank = 2 },
    [8122] = { school = "magic", type = "bcc", rank = 2 },
    [3355] = { school = "magic", type = "bcc", rank = 2 },
    [1513] = { school = "magic", type = "bcc", rank = 2 },
    [360806] = { school = "magic", type = "bcc", rank = 2 },
    [20066] = { school = "magic", type = "bcc", rank = 2 },
    [383121] = { school = "magic", type = "bcc", rank = 2 },
    [118] = { school = "magic", type = "bcc", rank = 2 },
    [161372] = { school = "magic", type = "bcc", rank = 2 },
    [460392] = { school = "magic", type = "bcc", rank = 2 },
    [28272] = { school = "magic", type = "bcc", rank = 2 },
    [161355] = { school = "magic", type = "bcc", rank = 2 },
    [161354] = { school = "magic", type = "bcc", rank = 2 },
    [61780] = { school = "magic", type = "bcc", rank = 2 },
    [61721] = { school = "magic", type = "bcc", rank = 2 },
    [161353] = { school = "magic", type = "bcc", rank = 2 },
    [277792] = { school = "magic", type = "bcc", rank = 2 },
    [321395] = { school = "magic", type = "bcc", rank = 2 },
    [321395] = { school = "magic", type = "bcc", rank = 2 },
    [61305] = { school = "magic", type = "bcc", rank = 2 },
    [126819] = { school = "magic", type = "bcc", rank = 2 },
    [277787] = { school = "magic", type = "bcc", rank = 2 },
    [28271] = { school = "magic", type = "bcc", rank = 2 },
    [391622] = { school = "magic", type = "bcc", rank = 2 },
    [31661] = { school = "magic", type = "bcc", rank = 2 },
    [5782] = { school = "magic", type = "bcc", rank = 2 },
    [118699] = { school = "magic", type = "bcc", rank = 2 },
    [130616] = { school = "magic", type = "bcc", rank = 2 },
    [207684] = { school = "magic", type = "bcc", rank = 2 },
    [6789] = { school = "magic", type = "bcc", rank = 2 },
    [198898] = { school = "magic", type = "bcc", rank = 2 },
    [198909] = { school = "magic", type = "bcc", rank = 2 }, -- Song of Chi'ji (debuff aura)
    [2637] = { school = "magic", type = "bcc", rank = 2 },
    [145067] = { school = "magic", type = "bcc", rank = 2 },
    [13327] = { school = "magic", type = "bcc", rank = 2 }, -- Reckless Charge
    [65545] = { school = "magic", type = "bcc", rank = 2 }, -- Psychic Horror
    [13181] = { school = "magic", type = "bcc", rank = 2 },
    [137143] = { school = "magic", type = "bcc", rank = 2 },  -- Blood Horror (Warlock talent, MoP only; removed 5.2.0)

    -- MAGIC -- Priority 3 (silences, dots, harmful effects)
    [196364] = { school = "magic", type = "silence", rank = 3 },
    [217824] = { school = "magic", type = "silence", rank = 3 },
    [80483] = { school = "magic", type = "silence", rank = 3 },
    [69179] = { school = "magic", type = "silence", rank = 3 },
    [31935] = { school = "magic", type = "silence", rank = 3 },
    [137460] = { school = "magic", type = "silence", rank = 3 },  -- Silenced - Ring of Peace (Monk, MoP only; reworked WoD 6.0.2)
    [102051] = { school = "magic", type = "silence", rank = 3 },
    [25046] = { school = "magic", type = "silence", rank = 3 },
    [28730] = { school = "magic", type = "silence", rank = 3 },
    [50613] = { school = "magic", type = "silence", rank = 3 },
    [31117] = { school = "magic", type = "silence", rank = 3 },
    [43523] = { school = "magic", type = "silence", rank = 3 },
    [24259] = { school = "magic", type = "silence", rank = 3 },  -- Spell Lock (Warlock Felhunter, Classic-MoP; retail unified into 19647)
    [55021] = { school = "magic", type = "silence", rank = 3 },  -- Silenced - Improved Counterspell (Mage, TBC-MoP; removed WoD 6.0.2)
    [34490] = { school = "magic", type = "silence", rank = 3 },  -- Silencing Shot (Hunter MM, TBC-MoP; retail slot is Counter Shot 147362)
    [35334] = { school = "magic", type = "silence", rank = 3 },
    [44957] = { school = "magic", type = "silence", rank = 3 },
    [15487] = { school = "magic", type = "silence", rank = 3 },
    [47476] = { school = "magic", type = "silence", rank = 3 },
    [411038] = { school = "magic", type = "silence", rank = 3 },
    [209749] = { school = "magic", type = "silence", rank = 3 },
    [410201] = { school = "magic", type = "silence", rank = 3 },
    [375901] = { school = "magic", type = "silence", rank = 3 },

    [372048] = { school = "magic", type = "other", rank = 3 },
    [2812] = { school = "magic", type = "other", rank = 3 },
    [589] = { school = "magic", type = "dmg", rank = 3 }, -- Shadow Word: Pain
    [325733] = { school = "magic", type = "dmg", rank = 3 },
    [391889] = { school = "magic", type = "dmg", rank = 3 },
    [34914] = { school = "magic", type = "dmg", rank = 3 },
    [48181] = { school = "magic", type = "dmg", rank = 3 },
    [386997] = { school = "magic", type = "dmg", rank = 3 },

    -- MAGIC -- Priority 4 (roots)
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
    [33395] = { school = "magic", type = "root", rank = 4 },
    [204085] = { school = "magic", type = "root", rank = 4 },
    [233395] = { school = "magic", type = "root", rank = 4 },
    [122] = { school = "magic", type = "root", rank = 4 },
    [339] = { school = "magic", type = "root", rank = 4 },
    [102359] = { school = "magic", type = "root", rank = 4 },
    [64695] = { school = "magic", type = "root", rank = 4 },
    [393344] = { school = "magic", type = "root", rank = 4 },
    [393456] = { school = "magic", type = "root", rank = 4 },
    [451517] = { school = "magic", type = "root", rank = 4 },
    [157997] = { school = "magic", type = "root", rank = 4 },
    [355689] = { school = "magic", type = "root", rank = 4 },
    [198121] = { school = "magic", type = "root", rank = 4 },

    -- MAGIC -- Priority 5 (damage over utility)
    [194599] = { school = "magic", type = "dmg", rank = 5 }, -- Black Arrow
    [80003] = { school = "magic", type = "dmg", rank = 5 }, -- Black Arrow (MoP)
    [3674] = { school = "magic", type = "dmg", rank = 5 }, -- Black Arrow (MoP)
    [390612] = { school = "magic", type = "dmg", rank = 5 },
    [212431] = { school = "magic", type = "dmg", rank = 5 },
    [353082] = { school = "magic", type = "dmg", rank = 5 },
    [119573] = { school = "magic", type = "dmg", rank = 5 },
    [403695] = { school = "magic", type = "dmg", rank = 5 },

    -- POISON
    [19386] = { school = "poison", type = "bcc", rank = 2 }, -- Wyvern Sting
    [356727] = { school = "poison", type = "silence", rank = 3 },
    [202933] = { school = "poison", type = "silence", rank = 3 }, -- Spider Sting
    [115197] = { school = "poison", type = "root", rank = 4 }, -- Partial Paralysis

    -- CURSE
    [51514] = { school = "curse", type = "bcc", rank = 2 },
    [210873] = { school = "curse", type = "bcc", rank = 2 },
    [211015] = { school = "curse", type = "bcc", rank = 2 },
    [211004] = { school = "curse", type = "bcc", rank = 2 },
    [211010] = { school = "curse", type = "bcc", rank = 2 },
    [277778] = { school = "curse", type = "bcc", rank = 2 },
    [277784] = { school = "curse", type = "bcc", rank = 2 },
    [269352] = { school = "curse", type = "bcc", rank = 2 },
    [309328] = { school = "curse", type = "bcc", rank = 2 },
    [80240] = { school = "curse", type = "other", rank = 3 }, -- Havoc
}

-- Expose lists to engine namespace for use in lists.lua
AA.ListDefaults.pvpPurge = pvpPurgeDefault
AA.ListDefaults.pvpDispels = pvpDispelsDefault
AA.ListDefaults.pvpInterrupts = pvpInterruptsList
AA.ListDefaults.pvpTotems = pvpTotemsDefault
