-- PORTED TO AA -- aa/ported/utils/lists.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/utils/lists.lua.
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

local function mergeTables(target, source)
    if #target > 0 then
        for _, value in pairs(source) do
            table.insert(target, value)
        end
    else
        for key, value in pairs(source) do
            target[key] = value
        end
    end
end
AA.mergeTables = mergeTables

AA['pvpFlags'] = {
    156621,
    34976,
    121164,
    121176,
    121177,
    121175,
    156618,
    301089,
    301091,
    23333,
    23335
};

AA['flagMaps'] = {
    [AA.id.map.WARSONG_GULCH] = true,
    [AA.id.map.TWIN_PEAKS] = true,
    [AA.id.map.EYE_OF_THE_STORM] = true,
};

AA['creatureTypes'] = { "Beast", "Dragonkin", "Demon", "Elemental", "Giant", "Undead", "Humanoid", "Critter", "Mechanical", "Not specified", "Totem", "Non-combat Pet", "Gas Cloud", "Wild Pet", "Aberration", "None" };

AA['gameObjectTypes'] = {
    [0] = "Door", [1] = "Button", [2] = "QuestGiver", [3] = "Chest",
    [4] = "Binder", [5] = "Generic", [6] = "Trap", [7] = "Chair",
    [8] = "SpellFocus", [9] = "Text", [10] = "Goober", [11] = "Transport",
    [12] = "AreaDamage", [13] = "Camera", [14] = "MapObjectTransport",
    [15] = "FlagTransport", [16] = "FishingNode", [17] = "Ritual",
    [18] = "Mailbox", [19] = "AuctionHouse", [20] = "GuardPost",
    [21] = "SpellCaster", [22] = "MeetingStone", [23] = "FlagStand",
    [24] = "FishingHole", [25] = "FlagDrop", [26] = "MiniGame",
    [28] = "CapturePoint", [29] = "AuraGenerator", [30] = "DungeonDifficulty",
    [31] = "BarberChair", [32] = "DestructibleBuilding", [33] = "GuildBank",
    [34] = "TrapDoor", [35] = "NewFlag", [36] = "NewFlagDrop",
    [37] = "GarrisonBuilding", [38] = "GarrisonPlot", [39] = "ClientCreature",
    [40] = "ClientItem", [41] = "CapturePoint2", [42] = "GatheringNode",
    [43] = "ChallengeModeReward",
};

AA.beastBuffs = {
    [5487] = true,
    [768] = true,
    [783] = true,
    [2645] = true -- Ghost Wolf
}

AA.sheepBuffs = {
    [118] = true,
    [161372] = true,
    [460392] = true,
    [28272] = true,
    [277792] = true,
    [161354] = true,
    [277787] = true,
    [161355] = true,
    [161353] = true,
    [61305] = true,
    [61721] = true,
    [61780] = true,
    [28271] = true,
    [391622] = true,
    [321395] = true,
    [126819] = true
}

AA['powerTypes'] = {
    mana = 0,
    rage = 1,
    focus = 2,
    energy = 3,
    combopoints = 4,
    cp = 4,
    runes = 5,
    runicpower = 6,
    soulshards = 7,
    shards = 7,
    astralpower = 8,
    ap = 8,
    ["\108unarpower"] = 8,
    holypower = 9,
    alternatepower = 10,
    maelstrom = 11,
    chi = 12,
    insanity = 13,
    arcanecharges = 16,
    fury = 17,
    pain = 18,
    essence = 19
};

AA['spells'] = {
    castableWhileDrinking = {
        [5215] = true, -- Prowl
        [1784] = true, -- Stealth
    },
    castableWhileMoving = {
        [2948] = "scorch",
        [113656] = "fists of fury",
        [443028] = "celestial conduit",
        [AA.id.spell.ULTIMATE_PENITENCE] = "celestial conduit",
        [421434] = "ultimate penitence",
        [AA.id.spell.PENANCE] = "penance",
        [AA.id.spell.PENANCE_2] = "penance",
        [AA.id.spell.PENANCE_3] = "penance",
        [AA.id.spell.DARK_REPRIMAND] = "dark reprimand",
        [AA.id.spell.DARK_REPRIMAND_2] = "dark reprimand",
        [AA.id.spell.SLICING_WINDS] = "slicing winds",
        [101546] = "spinning crane kick",
        [203415] = "fury of the eagle",
        [AA.id.spell.SOOTHING_MIST] = "soothing mist"
    },
    facingNotRequired = {
        [118] = true,
        [28272] = true,
        [277792] = true,
        [161354] = true,
        [277787] = true,
        [161355] = true,
        [161353] = true,
        [120140] = true,
        [61305] = true,
        [61721] = true,
        [61780] = true,
        [28271] = true,
        [391622] = true,
        [321395] = true,
        [36554] = true,
        [79140] = true,
        [2094] = true,
        [102359] = true,
        [93402] = true,
        [774] = true,
        [33763] = true,
        [102342] = true,
        [29166] = true
    },
    sheeps = {
        118,
        161372,
        460392,
        28272,
        277792,
        161354,
        277787,
        161355,
        161353,
        61305,
        61721,
        61780,
        28271,
        391622,
        321395,
        126819
    }
}

AA.ccDebuffs = {
    [10326] = "fear",
    [8122] = "fear",
    [2094] = "disorient",
    [5782] = "fear",
    [257791] = "fear",
    [130616] = "fear",
    [6358] = "fear",
    [5484] = "fear",
    [5246] = "fear",
    [1513] = "fear",
    [5134] = "fear",
    [118699] = "fear",
    [115268] = "disorient",
    [20511] = "fear",

    [113004] = "fear",
    [113056] = "fear",
    [145067] = "fear",
    [113792] = "fear",
    [104045] = "sleep",

    [33786] = "cyclone",
    [113506] = "cyclone",

    [605] = "mc",
    [13181] = "mc",

    [331866] = "disorient",
    [105421] = "disorient",
    [226943] = "disorient",
    [31661] = "disorient",
    [198909] = "sleep",
    [207167] = "disorient",
    [19503] = "disorient",
    [65545] = "disorient",

    [324263] = "fear",
    [202274] = "disorient",
    [360806] = "sleep",
    [207685] = "disorient",
    [90337] = "disorient",
    [126246] = "disorient",
    [123393] = "disorient",
    [88625] = "disorient",
    [316593] = "disorient", -- Intimidating Shout (Menace Main Target)
    [316595] = "disorient", -- Intimidating Shout (Menace Other Targets)
    [261589] = "disorient",
    [87204] = "disorient",
    [236748] = "disorient",
    [358861] = "disorient",
    [2637] = "sleep",
    [205364] = "disorient",

    [6789] = "horror",
    [137143] = "horror",

    [7922] = "charge",

    [460392] = "incapacitate",
    [126355] = "incapacitate",
    [126423] = "incapacitate",
    [203337] = "incapacitate",
    [126819] = "incapacitate",
    [9484] = "incapacitate",
    [196942] = "incapacitate",
    [197214] = "incapacitate",
    [107079] = "incapacitate",
    [3355] = "incapacitate",
    [187650] = "incapacitate",
    [213691] = "incapacitate",
    [118] = "incapacitate",
    [28272] = "incapacitate",
    [277792] = "incapacitate",
    [161354] = "incapacitate",
    [277787] = "incapacitate",
    [161355] = "incapacitate",
    [161353] = "incapacitate",
    [61305] = "incapacitate",
    [61025] = "incapacitate",
    [61721] = "incapacitate",
    [61780] = "incapacitate",
    [28271] = "incapacitate",
    [161372] = "incapacitate",
    [391622] = "incapacitate",
    [321395] = "incapacitate",
    [383121] = "incapacitate",
    [82691] = "incapacitate",
    [123394] = "incapacitate",
    [115078] = "incapacitate",
    [76780] = "incapacitate",
    [20066] = "incapacitate",
    [200196] = "incapacitate",
    [1776] = "incapacitate",
    [6770] = "incapacitate",
    [51514] = "incapacitate",
    [211015] = "incapacitate",
    [210873] = "incapacitate",
    [211010] = "incapacitate",
    [211004] = "incapacitate",
    [277784] = "incapacitate",
    [277778] = "incapacitate",
    [309328] = "incapacitate",
    [269352] = "incapacitate",
    [710] = "incapacitate",
    [217832] = "incapacitate",
    [221527] = "incapacitate",
    [49203] = "incapacitate",
    [212365] = "incapacitate", -- Freezing Trap (TODO: incorrect?)
    [236025] = "incapacitate",
    [378441] = "incapacitate",
    [460396] = "incapacitate",
    [461489] = "incapacitate",
    [357768] = "incapacitate",

    [99] = AA.retail and "incapacitate" or "disorient",

    [19386] = "incapacitate", -- Wyvern Sting
    [13327] = "incapacitate", -- Reckless Charge
    [4064] = "incapacitate", -- Rough Copper Bomb
    [4065] = "incapacitate", -- Rough Copper Bomb
    [4066] = "incapacitate", -- Rough Copper Bomb
    [4067] = "incapacitate", -- Rough Copper Bomb
    [4068] = "incapacitate", -- Rough Copper Bomb
    [4069] = "incapacitate", -- Rough Copper Bomb
    [12421] = "incapacitate", -- Mithril Frag Bomb
    [12562] = "incapacitate", -- The Big One
    [12543] = "incapacitate", -- Hi-Explosive Bomb
    [19769] = "incapacitate", -- Thorium Grenade
    [19784] = "incapacitate", -- Dark Iron Bomb
    [30216] = "incapacitate",
    [30461] = "incapacitate",
    [30217] = "incapacitate",
    [67769] = "incapacitate",
    [67890] = "incapacitate",

    [31117] = "silence",
    [47476] = "silence",
    [31935] = "silence",
    [15487] = "silence",
    [1330] = "silence",
    [203933] = "silence",
    [356727] = "silence",
    [81261] = "silence",
    [34490] = "silence",
    [35334] = "silence",
    [44957] = "silence",
    [55021] = "silence",
    [24259] = "silence",
    [43523] = "silence",
    [18498] = "silence",
    [50613] = "silence",
    [28730] = "silence",
    [25046] = "silence",
    [114238] = "silence",
    [102051] = "silence",
    [137460] = "silence",
    [116709] = "silence",
    [69179] = "silence",
    [80483] = "silence",
    [204490] = "silence", -- Sigil of Silence
    [202933] = "silence", -- Spider Sting
    [217824] = "silence", -- Shield of Virtue
    [196364] = "silence", -- Unstable Affliction Silence Effect 2
    [374776] = "silence",
    [354831] = "silence",
    [355596] = "silence",
    [410065] = "silence",

    [85387] = "rndstun",
    [15283] = "rndstun",
    [56] = "rndstun",
    [34510] = "rndstun",
    [113953] = "rndstun",
    [118895] = "rndstun",
    [77505] = "rndstun",
    [118000] = AA.retail and nil or "rndstun",
    [100] = AA.retail and nil or "rndstun",

    [64044] = AA.retail and "stun" or "horror",

    [54786] = "stun",
    [127361] = "stun",
    [102546] = "stun",
    [15618] = "stun",
    [122057] = "stun",
    [118271] = "stun",
    [56626] = "stun",
    [113801] = "stun",
    [102795] = "stun",
    [115001] = "stun",
    [47481] = "stun",
    [9005] = "stun", -- pounce, not on retail
    [22570] = "stun", -- maim mop
    [105593] = "stun",
    [132168] = "stun",
    [132169] = "stun",
    [199085] = "stun",
    [46968] = "stun",
    [108194] = "stun",
    [221562] = "stun",
    [91800] = "stun",
    [91797] = "stun",
    [107570] = "stun",
    [210141] = "stun",
    [334693] = "stun",
    [203123] = "stun",
    [5211] = "stun",
    [44572] = "stun",
    [163505] = "stun",
    [19577] = "stun",
    [24394] = "stun",
    [474421] = "stun",
    [50519] = "stun",
    [357021] = "stun",
    [117526] = "stun",
    [119392] = "stun",
    [110698] = "stun",
    [115752] = "stun",
    [96201] = "stun",
    [119381] = "stun",
    [853] = "stun",
    [119072] = "stun",
    [205290] = "stun",
    [1833] = "stun",
    [408] = "stun",
    [202346] = "stun",
    [199804] = "stun",
    [118905] = "stun",
    [118345] = "stun",
    [287254] = "stun",
    [205630] = "stun",
    [208618] = "stun",
    [202244] = "stun",
    [305485] = "stun",
    [20615] = "stun",
    [30283] = "stun",
    [89766] = "stun",
    [171017] = "stun",
    [171018] = "stun",
    [179057] = "stun",
    [191427] = "stun",
    [211881] = "stun",
    [200200] = "stun",
    [20549] = "stun",
    [255723] = "stun",
    [287712] = "stun",
    [332423] = "stun",
    [372245] = "stun",
    [389831] = "stun",
    [22703] = "stun",
    [120086] = "stun",
    [122242] = "stun",
    [377048] = "stun", -- Absolute Zero (Frost)
    [213688] = "stun",
    [204399] = "stun",
    [200166] = "stun",
    [325321] = "stun",
    [408544] = "stun",
    [458605] = "stun",
    [255941] = "stun",
    [385954] = "stun",
    [145047] = "stun",
    [1234195] = "stun", -- DH Devourer Stun

    [25999] = "root",
    [55536] = "root",
    [53148] = "root",
    [113770] = "root",
    [115197] = "root",
    [87194] = "root",
    [110693] = "root",
    [4167] = "root",
    [54706] = "root",
    [90327] = "root",
    [113275] = "root",
    [96294] = "root",
    [39965] = "root",
    [339] = "root",
    [19975] = "root",
    [50245] = "root",
    [343238] = "root",
    [102359] = "root",
    [136634] = "root",
    [190927] = "root",
    [122] = "root",
    [33395] = "root",
    [204085] = "root",
    [114404] = "root",
    [393344] = "root",
    [63685] = "root",
    [228600] = "root",
    [107566] = "root",
    [200108] = "root",
    [116706] = "root",
    [235963] = "root",
    [354051] = "root",
    [355689] = "root",
    [105771] = "root",
    [201589] = "root",
    [12024] = "root",
    [157997] = "root",
    [162480] = "root",
    [190925] = "root",
    [199042] = "root",
    [233395] = "root",
    [356356] = "root",
    [356738] = "root",
    [370970] = "root",
    [374020] = "root",
    [374724] = "root",
    [375671] = "root",
    [377488] = "root",
    [378760] = "root",
    [385700] = "root",
    [387657] = "root",
    [387796] = "root",
    [388920] = "root",
    [389280] = "root",
    [392456] = "root",
    [393813] = "root",
    [394391] = "root",
    [393447] = "root",
    [395956] = "root",
    [396722] = "root",
    [45334] = "root",
    [91807] = "root",
    [241887] = "root",
    [285515] = "root",
    [393456] = "root",
    [198121] = "root",
    [451517] = "root",
    [245049] = "root",
    [369063] = "root",
    [1213803] = "root", --nailgun
    [81210] = "root",
    [135373] = "root",
    [324382] = "root",
    [170855] = "root", -- Entangling Roots (Nature's Grasp)
    [212638] = "root", -- Tracker's Net
    [201158] = "root", -- Super Sticky Tar
    [220107] = "root", -- Frostbite (Water Elemental? needs testing)
    [233582] = "root", -- Entrenched in Flame
    [454787] = "root",
    [342375] = "root",
    [75148] = "root",
    [268966] = "root",

    [47168] = "rndroot",
    [19185] = "rndroot",
    [64803] = "rndroot",
    [111340] = "rndroot",
    [123407] = "rndroot",
    [64695] = "rndroot",

    [53359] = "disarm",
    [50541] = "disarm",
    [64058] = "disarm",
    [51722] = "disarm",
    [676] = "disarm",
    [91644] = "disarm",
    [117368] = "disarm",
    [126458] = "disarm",
    [137461] = "disarm",
    [118093] = "disarm",
    [207777] = "disarm", -- Dismantle
    [233759] = "disarm", -- Grapple Weapon
    [236077] = "disarm", -- Disarm Warrior
    [236236] = "disarm", -- Disarm Protection
    [209749] = "disarm", -- Faerie Swarm (Balance)
    [407032] = "disarm",
    [407031] = "disarm",

    [50435] = "slow", -- Chilblains
    [12323] = "slow", -- Piercing Howl
    [113092] = "slow", -- Frost Bomb
    [60947] = "slow", -- Nightmare
    [1715] = "slow", -- Hamstring (Warrior)
    [116] = "slow", -- Frostbolt (Mage) -- WRONG ID
    [120] = "slow", -- Cone of Cold (Mage)
    [31589] = "slow", -- Slow (Mage)
    [5116] = "slow", -- Concussive Shot (Hunter)
    [186387] = "slow", -- Bursting Shot (Hunter)
    [115196] = "slow", -- Crippling Poison (Rogue)
    [45524] = "slow", -- Chains of Ice (Death Knight)
    [196840] = "slow", -- Frost Shock (Shaman)
    [116095] = "slow", -- Disable (Monk)
    [183218] = "slow", -- Hand of Hindrance (Paladin)
    [58180] = "slow", -- Infected Wounds (Druid)
    [61391] = "slow", -- Typhoon (Druid)
    [127797] = "slow", -- Ursol's Vortex (Druid)
    [50259] = "slow", -- Dazed (Druid - Cat)
    [195645] = "slow", -- Wing Clip (Hunter)
    [15407] = "slow", -- Mind Flay (Priest)
    [228354] = "slow", -- Void Tendril's Grasp (Priest)
    [205021] = "slow", -- Ray of Frost (Mage)
    [212792] = "slow", -- Cone of Cold (Mage - Rank 2)
    [157981] = "slow", -- Blast Wave (Mage)
    [390614] = "slow", -- Frost Bomb (Mage)
    [190356] = "slow", -- Blizzard (Mage) -- WRONG ID
    [123727] = "slow", -- Dizzying Haze
    [20170] = "slow", -- Seal of Justice
}

AA.hexSpells = {
    [AA.id.spell.HEX_1] = true,
    [AA.id.spell.HEX_2] = true,
    [AA.id.spell.HEX_3] = true,
    [AA.id.spell.HEX_4] = true,
    [AA.id.spell.HEX_5] = true,
    [AA.id.spell.HEX_6] = true,
    [AA.id.spell.HEX_7] = true,
    [AA.id.spell.HEX_8] = true,
    [AA.id.spell.HEX_9] = true,
}

AA.knockbackSpells = {
    [6360] = true, -- Whiplash
    [51490] = true, -- Thunderstorm
    [61391] = true, -- Typhoon (alternate ID)
    [116844] = true, -- Ring of Peace
    [127797] = true, -- Ursol's Vortex
    [132469] = true, -- Typhoon
    [157981] = true, -- Blast Wave
    [186387] = true, -- Bursting Shot
    [202246] = true, -- Vengeful Retreat
    [204263] = true, -- Ring of Peace pulse
    [236776] = true, -- High Explosive Trap
    [357214] = true, -- Wing Buffet
    [204408] = true,
    [108199] = true,
    [202249] = true,
    [102793] = true,
    [236777] = true,
    [462031] = true,
    [368970] = true,
}

AA.bccDebuffs = {
    [10326] = "fear",
    [8122] = "fear",
    [2094] = "disorient",
    [5782] = "fear",
    [257791] = "fear",
    [130616] = "fear",
    [6358] = "fear",
    [5484] = "fear",
    [5246] = "fear",
    [1513] = "fear",
    [5134] = "fear",
    [115268] = "disorient",
    [113004] = "fear",
    [113056] = "fear",
    [145067] = "fear",
    [113792] = "fear",
    [104045] = "sleep",
    [20511] = "fear",
    [118699] = "fear",
    [324263] = "fear",

    [6789] = "horror",

    [13181] = "mc",

    [65545] = "disorient",
    [331866] = "disorient",
    [105421] = "disorient",
    [226943] = "disorient",
    [605] = "mc",
    [31661] = "disorient",
    [198909] = "sleep",
    [207167] = "disorient",
    [202274] = "disorient",
    [360806] = "sleep",
    [207685] = "disorient",
    [90337] = "disorient",
    [126246] = "disorient",
    [123393] = "disorient",
    [88625] = "disorient",
    [316593] = "disorient", -- Intimidating Shout (Menace Main Target)
    [316595] = "disorient", -- Intimidating Shout (Menace Other Targets)

    [126819] = "incapacitate",
    [460392] = "incapacitate",
    [126355] = "incapacitate",
    [76780] = "incapacitate",
    [107079] = "incapacitate",
    [2637] = "sleep",
    [3355] = "incapacitate",
    [187650] = "incapacitate",
    [213691] = "incapacitate",
    [118] = "incapacitate",
    [28272] = "incapacitate",
    [277792] = "incapacitate",
    [161354] = "incapacitate",
    [277787] = "incapacitate",
    [161355] = "incapacitate",
    [161353] = "incapacitate",
    [61305] = "incapacitate",
    [61025] = "incapacitate",
    [61721] = "incapacitate",
    [61780] = "incapacitate",
    [28271] = "incapacitate",
    [161372] = "incapacitate",
    [391622] = "incapacitate",
    [321395] = "incapacitate",
    [383121] = "incapacitate",
    [82691] = "incapacitate",
    [115078] = "incapacitate",
    [20066] = "incapacitate",
    [200196] = "incapacitate",
    [1776] = "incapacitate",
    [6770] = "incapacitate",
    [51514] = "incapacitate",
    [211015] = "incapacitate",
    [210873] = "incapacitate",
    [211010] = "incapacitate",
    [211004] = "incapacitate",
    [277784] = "incapacitate",
    [277778] = "incapacitate",
    [309328] = "incapacitate",
    [269352] = "incapacitate",
    [217832] = "incapacitate",
    [212365] = "incapacitate", -- Freezing Trap (TODO: incorrect?)
    [19386] = "incapacitate", -- Wyvern Sting
    [13327] = "incapacitate", -- Reckless Charge
    [4064] = "incapacitate", -- Rough Copper Bomb
    [4065] = "incapacitate", -- Rough Copper Bomb
    [4066] = "incapacitate", -- Rough Copper Bomb
    [4067] = "incapacitate", -- Rough Copper Bomb
    [4068] = "incapacitate", -- Rough Copper Bomb
    [4069] = "incapacitate", -- Big Iron Bomb
    [12421] = "incapacitate", -- Mithril Frag Bomb
    [12562] = "incapacitate", -- The Big One
    [12543] = "incapacitate", -- Hi-Explosive Bomb
    [19769] = "incapacitate", -- Thorium Grenade
    [19784] = "incapacitate", -- Dark Iron Bomb
    [30216] = "incapacitate",
    [30461] = "incapacitate",
    [30217] = "incapacitate",
    [67769] = "incapacitate",
    [67890] = "incapacitate",

    [19503] = "disorient",

    [99] = AA.retail and "incapacitate" or "disorient",
}

AA.stealthBuffs = {
    [58984] = true, -- Shadowmeld
    [5215] = true, -- Prowl
    [1784] = true, -- Stealth
    [1856] = true, -- Vanish
    [115191] = true, -- Stealth (Subtlety)
    [114018] = true, -- Shroud of Concealment
    [110960] = true, -- Greater Invisibility
    [115193] = true, -- Windwalking
    [119032] = true, -- Spectral Guise
    [66] = true, -- Invisibility
    [198158] = true, -- Mass Invisibility
    [32612] = true, -- Invisibility (Mage)
    [11327] = true, -- Vanish (Rogue)
    [199483] = true   -- Camouflage
}

AA.ignoreLoS = {
    [56754] = true,
    [56895] = true,
    [76585] = true,
    [77692] = true,
    [77182] = true,
    [96759] = true,
    [100360] = true,
    [100354] = true,
    [100362] = true,
    [98363] = true,
    [99803] = true,
    [99801] = true,
    [98696] = true,
    [114900] = true,
    [114901] = true,
    [116195] = true,
    [120436] = true,
    [116939] = true,
    [118462] = true,
    [119072] = true,
    [118460] = true,
    [122450] = true,
    [123371] = true,
    [122778] = true,
    [122773] = true,
    [122578] = true,
    [125050] = true,
    [131863] = true,
    [134691] = true,
    [137405] = true,
    [140447] = true,
    [137119] = true,
    [137578] = true,
    [138959] = true,
    [138017] = true,
    [130217] = true,
    [140286] = true,
    [138530] = true,
    [133392] = true,
    [146256] = true,
    [150773] = true,
    [152364] = true,
    [152671] = true,
    [157602] = true,
    [158343] = true,
    [166608] = true,
    [166618] = true,
    [169769] = true,
    [171665] = true,
    [168326] = true,
    [164407] = true,
    [165759] = true,
    [181399] = true,
    [181398] = true,
    [183138] = true,
    [91005] = true,
    [28859] = true,
    [199790] = true,
    [187967] = true,
    [190245] = true,
    [44566] = true,
    [44752] = true,
    [208478] = true,
    [36494] = true, -- Forgemaster Garfrost
    [240387] = true -- Egg of Beloren
}

AA.ignoreRange = {
    [240434] = true, -- Vorasius
}

AA.channelSpells = {
    [234153] = "Drain Life",
    [198590] = "Drain Soul",
    [115175] = "Soothing Mist",
    [305483] = "Lightning Lasso",
    [191837] = "Essence Font",
    [740] = "Tranquility",
    [5143] = "Arcane Missiles",
    [47540] = "Penance",
    [12051] = "Evocation",
    [48045] = "Mind Sear",
    [15407] = "Mind Flay",
    [263165] = "Void Torrent",
    [391528] = "Convoke the Spirits",
    [64901] = "Symbol of Hope",
    [64843] = "Divine Hymn",
    [314791] = "Shifting Power",
    [117952] = "Crackling Jade Lightning",
    [400169] = "Dark Reprimand",
    [421434] = "Ultimate Penitence"
}

AA['interruptingSpells'] = { [369411] = true, [397892] = true, [196543] = true, [377004] = true, [199726] = true, [381516] = true };
AA['ObjectIDs'] = {
    LosExceptions = {
        [115406] = true,
        [115844] = true,
        [144249] = true,
        [150222] = true,
        [150397] = true,
        [164267] = true,
        [164407] = true,
        [164517] = true,
        [164558] = true,
        [165759] = true,
        [166473] = true,
        [166608] = true,
        [166618] = true,
        [168326] = true,
        [169769] = true,
        [171665] = true,
        [174565] = true,
        [175546] = true,
        [175725] = true,
        [176531] = true,
        [176581] = true,
        [176920] = true,
        [177286] = true,
        [178270] = true,
        [179733] = true,
        [180018] = true,
        [181398] = true,
        [181399] = true,
        [183138] = true,
        [91005] = true,
        [28859] = true,
        [199790] = true,
        [187967] = true,
        [190245] = true,
        [44566] = true,
        [44752] = true,
        [208478] = true,
        [98696] = true,
        [131863] = true,
        [46753] = true,
        [41570] = true,
        [48270] = true,
        [46842] = true,
        [213937] = true,
        [211087] = true,
    },
    Dummies = {
        [219251] = true,
        [243166] = true,
        [243167] = true,
        [243168] = true,
        [243207] = true,
        [243208] = true,
        [243214] = true,
        [225977] = true,
        [225976] = true,
        [225978] = true,
        [225985] = true,
        [100440] = true,
        [100441] = true,
        [100648] = true,
        [101824] = true,
        [101956] = true,
        [102045] = true,
        [102048] = true,
        [102052] = true,
        [102995] = true,
        [103397] = true,
        [103402] = true,
        [103404] = true,
        [104530] = true,
        [104770] = true,
        [105272] = true,
        [105273] = true,
        [105274] = true,
        [105275] = true,
        [105276] = true,
        [105277] = true,
        [105278] = true,
        [107104] = true,
        [107202] = true,
        [107427] = true,
        [107428] = true,
        [107429] = true,
        [107430] = true,
        [107483] = true,
        [107484] = true,
        [107555] = true,
        [107556] = true,
        [107557] = true,
        [107577] = true,
        [107580] = true,
        [107581] = true,
        [108420] = true,
        [109066] = true,
        [109067] = true,
        [109084] = true,
        [109090] = true,
        [109091] = true,
        [109092] = true,
        [109093] = true,
        [109094] = true,
        [109095] = true,
        [109096] = true,
        [109097] = true,
        [109595] = true,
        [109963] = true,
        [111385] = true,
        [111824] = true,
        [112439] = true,
        [112672] = true,
        [113636] = true,
        [113674] = true,
        [113676] = true,
        [113687] = true,
        [113858] = true,
        [113859] = true,
        [113860] = true,
        [113862] = true,
        [113863] = true,
        [113864] = true,
        [113871] = true,
        [113963] = true,
        [113964] = true,
        [113966] = true,
        [113967] = true,
        [114749] = true,
        [114832] = true,
        [114840] = true,
        [115898] = true,
        [115899] = true,
        [11875] = true,
        [122327] = true,
        [12385] = true,
        [12426] = true,
        [126712] = true,
        [126781] = true,
        [127019] = true,
        [131975] = true,
        [131983] = true,
        [131985] = true,
        [131989] = true,
        [131990] = true,
        [131992] = true,
        [131994] = true,
        [131997] = true,
        [131998] = true,
        [132036] = true,
        [132976] = true,
        [134324] = true,
        [13619] = true,
        [136640] = true,
        [138048] = true,
        [143119] = true,
        [143509] = true,
        [143947] = true,
        [144074] = true,
        [144075] = true,
        [144076] = true,
        [144077] = true,
        [144078] = true,
        [144079] = true,
        [144080] = true,
        [144081] = true,
        [144082] = true,
        [144083] = true,
        [144085] = true,
        [144086] = true,
        [144986] = true,
        [149860] = true,
        [151022] = true,
        [153285] = true,
        [153292] = true,
        [154564] = true,
        [154567] = true,
        [154580] = true,
        [154583] = true,
        [154585] = true,
        [154586] = true,
        [160325] = true,
        [160737] = true,
        [161840] = true,
        [16211] = true,
        [165012] = true,
        [171937] = true,
        [173919] = true,
        [173942] = true,
        [173954] = true,
        [173955] = true,
        [173957] = true,
        [174484] = true,
        [174487] = true,
        [174488] = true,
        [174489] = true,
        [174491] = true,
        [174565] = true,
        [174566] = true,
        [174567] = true,
        [174568] = true,
        [174569] = true,
        [174570] = true,
        [174571] = true,
        [174954] = true,
        [174978] = true,
        [175015] = true,
        [175449] = true,
        [175450] = true,
        [175451] = true,
        [175452] = true,
        [175455] = true,
        [175456] = true,
        [17578] = true,
        [180544] = true,
        [180674] = true,
        [184083] = true,
        [189082] = true,
        [19139] = true,
        [1921] = true,
        [193563] = true,
        [194643] = true,
        [194644] = true,
        [194645] = true,
        [194646] = true,
        [194648] = true,
        [198594] = true,
        [194649] = true,
        [197833] = true,
        [197834] = true,
        [199026] = true,
        [24792] = true,
        [25225] = true,
        [25297] = true,
        [2673] = true,
        [2674] = true,
        [30527] = true,
        [31144] = true,
        [31146] = true,
        [32541] = true,
        [32542] = true,
        [32543] = true,
        [32545] = true,
        [32546] = true,
        [32666] = true,
        [32667] = true,
        [36529] = true,
        [44171] = true,
        [44389] = true,
        [44548] = true,
        [44614] = true,
        [44703] = true,
        [44794] = true,
        [44820] = true,
        [44848] = true,
        [44937] = true,
        [46647] = true,
        [48304] = true,
        [4952] = true,
        [4957] = true,
        [5652] = true,
        [5723] = true,
        [59245] = true,
        [59246] = true,
        [59247] = true,
        [59248] = true,
        [59249] = true,
        [59250] = true,
        [60197] = true,
        [64446] = true,
        [65310] = true,
        [66374] = true,
        [67127] = true,
        [70057] = true,
        [70245] = true,
        [76192] = true,
        [76193] = true,
        [76194] = true,
        [78984] = true,
        [79414] = true,
        [79786] = true,
        [79787] = true,
        [79788] = true,
        [83545] = true,
        [83546] = true,
        [83547] = true,
        [83552] = true,
        [83558] = true,
        [83565] = true,
        [83571] = true,
        [83573] = true,
        [83574] = true,
        [83576] = true,
        [87317] = true,
        [87318] = true,
        [87320] = true,
        [87321] = true,
        [87322] = true,
        [87329] = true,
        [87760] = true,
        [87761] = true,
        [87762] = true,
        [88288] = true,
        [88289] = true,
        [88314] = true,
        [88316] = true,
        [88835] = true,
        [88836] = true,
        [88837] = true,
        [88906] = true,
        [88967] = true,
        [89078] = true,
        [89321] = true,
        [92164] = true,
        [92165] = true,
        [92166] = true,
        [92167] = true,
        [92168] = true,
        [92169] = true,
        [93828] = true,
        [94457] = true,
        [96442] = true,
        [97668] = true,
        [98581] = true,
        [79987] = true,
        [189632] = true,
        [189617] = true,
        [225982] = true,
        [225997] = true,
        [225983] = true,
        [225984] = true,
        [219250] = true,
    },
    ArenaUnitBlacklist = {
        [114569] = true,
        [114572] = true,
        [114573] = true,
        [114574] = true,
        [114575] = true,
        [114577] = true,
        [114578] = true,
        [114579] = true,
        [114580] = true,
        [114581] = true,
        [114611] = true,
        [114925] = true,
        [115068] = true,
        [115069] = true,
        [115070] = true,
        [115076] = true,
        [115077] = true,
        [115083] = true,
        [115086] = true,
        [115087] = true,
        [115091] = true,
        [115093] = true,
        [115097] = true,
        [115107] = true,
        [115109] = true,
        [117078] = true,
        [134955] = true,
        [137530] = true,
        [138894] = true,
        [138899] = true,
        [139060] = true,
        [139068] = true,
        [141184] = true,
        [143121] = true,
        [143122] = true,
        [143126] = true,
        [143133] = true,
        [143134] = true,
        [143245] = true,
        [169468] = true,
        [188479] = true,
        [196472] = true,
        [15214] = true,
        [23472] = true,
        [28567] = true,
    }
};

AA.activeShapeshiftForms = {
    [768] = true, -- Cat Form
    [5487] = true, -- Bear Form
    [783] = true, -- Travel Form
    [24858] = true, -- Moonkin Form
    [197625] = true, -- Moonkin Form (Balance Affinity)
    [114282] = true, -- Treant Form
    [33891] = true, -- Tree of Life
    [117679] = true, -- Incarnation: Tree of Life
}

local function countEntries(tbl)
    local count = 0
    for _ in pairs(tbl) do
        count = count + 1
    end
    return count
end

local total = countEntries(AA.channelSpells)
--print("Total entries:", total)

-- === RETAIL READ HELPERS ================================================
--
-- docs/api-review-2026-10-31.md. Pure, so tools/test_api_retail_fixes.lua can
-- run them. Callers gate on AA.retail: classic keeps its old answers.

-- UnitCreatureTypeId numbers match AA.creatureTypes (7 Humanoid measured) and
-- do not change with the client language. It reads false on players, and the
-- localised string is the best that is left there.
function AA.CreatureTypeName(id, localised)
    local name = (type(id) == "number") and AA.creatureTypes[id] or nil
    if name then return name end
    if type(localised) == "string" and localised ~= "" then return localised end
    return "None"
end

-- The direction bits (15) and the 2048 bit are all the movingToward and
-- movingAwayFrom lists test. Any other bit made the whole-mask compare fail.
function AA.MovementMatchFlags(flags)
    if type(flags) ~= "number" then return flags end
    return bit.band(flags, 2063)
end

-- Health for a unit whose handle read failed. Its real token first, then the
-- "npc" binding, which read a stranger with no token on retail (2026-10-31).
-- Returns nil rather than a number when nothing answers, and only trusts the
-- binding once Object("npc") says it took.
function AA.ReadHealthFallback(pointer)
    if type(pointer) ~= "number" then return nil end

    local function read(token)
        local current = tonumber(secretunwrap(UnitHealth(token)))
        local maximum = tonumber(secretunwrap(UnitHealthMax(token)))
        if current and maximum and maximum > 0 then return current, maximum end
        return nil
    end

    local okT, token = pcall(ObjectUnitId, pointer)
    if okT and type(token) == "string" and token ~= "" then
        local okR, current, maximum = pcall(read, token)
        if okR and current then return current, maximum end
    end

    local original = Object("npc")
    local current, maximum
    if pcall(SetNPCObject, pointer) and Object("npc") == pointer then
        local okR, c, m = pcall(read, "npc")
        if okR then current, maximum = c, m end
    end
    if original then
        pcall(SetNPCObject, original)
    else
        pcall(ClearNPCObject)
    end
    return current, maximum
end

-- GetArenaOpponentSpec answers 0 before the spec is known, and 0 is truthy.
function AA.ArenaSpecKnown(specID)
    return type(specID) == "number" and specID > 0
end

-- GetNumArenaOpponents can be 0 in prep while the spec count is already there.
function AA.ArenaOpponentCount()
    local count = GetNumArenaOpponents()
    if not AA.retail then return count end
    count = tonumber(secretunwrap(count)) or 0
    local specs = GetNumArenaOpponentSpecs and tonumber(secretunwrap(GetNumArenaOpponentSpecs())) or 0
    return math.max(count, specs)
end
