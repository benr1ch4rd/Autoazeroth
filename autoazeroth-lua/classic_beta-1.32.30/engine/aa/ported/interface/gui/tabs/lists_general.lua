-- PORTED TO AA -- aa/ported/interface/gui/tabs/lists_general.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/interface/gui/tabs/lists_general.lua.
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

local cooldownsList = {
    -- DEATH KNIGHT
    [47568] = { cooldownType = "buff", importance = "big", class = AA.id.class.DEATH_KNIGHT }, -- Empower Rune Weapon
    [51271] = { cooldownType = "buff", importance = "big", class = AA.id.class.DEATH_KNIGHT }, -- Pillar of Frost
    [207289] = { cooldownType = "buff", importance = "big", class = AA.id.class.DEATH_KNIGHT }, -- Unholy Assault
    [63560] = { cooldownType = "cast", importance = "big", duration = 15, class = AA.id.class.DEATH_KNIGHT }, -- Dark Transformation
    [49206] = { cooldownType = "cast", importance = "big", duration = 25, class = AA.id.class.DEATH_KNIGHT }, -- Summon Gargoyle
    [152279] = { cooldownType = "buff", importance = "big", class = AA.id.class.DEATH_KNIGHT }, -- Breath of Sindragosa
    [1249658] = { cooldownType = "buff", importance = "big", class = AA.id.class.DEATH_KNIGHT }, -- Breath of Sindragosa 
    [194844] = { cooldownType = "buff", importance = "small", class = AA.id.class.DEATH_KNIGHT }, -- Bonestorm
    [49028] = { cooldownType = "buff", importance = "small", class = AA.id.class.DEATH_KNIGHT }, -- Dancing Rune Weapon
    [196770] = { cooldownType = "buff", importance = "small", class = AA.id.class.DEATH_KNIGHT }, -- Remorseless Winter
    [207167] = { cooldownType = "debuff", importance = "small", class = AA.id.class.DEATH_KNIGHT }, -- Blinding Sleet
    [434765] = { cooldownType = "debuff", importance = "small", class = AA.id.class.DEATH_KNIGHT }, -- Reapers Mark Debuff

    -- DEMON HUNTER
    [162264] = { cooldownType = "buff", importance = "big", class = AA.id.class.DEMON_HUNTER }, -- Metamorphosis
    [1217605] = { cooldownType = "buff", importance = "big", class = AA.id.class.DEMON_HUNTER }, -- Void Metamorphosis
    [258925] = { cooldownType = "buff", importance = "small", class = AA.id.class.DEMON_HUNTER }, -- Fel Barrage

    -- DRUID
    [106951] = { cooldownType = "buff", importance = "big", class = AA.id.class.DRUID }, -- Berserk 1
    [50334] = { cooldownType = "buff", importance = "big", class = AA.id.class.DRUID }, -- Berserk 2
    [194223] = { cooldownType = "buff", importance = "big", class = AA.id.class.DRUID }, -- Celestial Alignment
    [102558] = { cooldownType = "buff", importance = "big", class = AA.id.class.DRUID }, -- Incarnation Guardian of Ursoc
    [102560] = { cooldownType = "buff", importance = "big", class = AA.id.class.DRUID }, -- Incarnation Chosen of Elune
    [102543] = { cooldownType = "buff", importance = "big", class = AA.id.class.DRUID }, -- Incarnation Avatar of Ashamane
    [390414] = { cooldownType = "buff", importance = "big", class = AA.id.class.DRUID }, -- Incarnation Elune
    [5217] = { cooldownType = "buff", importance = "small", class = AA.id.class.DRUID }, -- Tigers Fury
    [48517] = { cooldownType = "buff", importance = "small", class = AA.id.class.DRUID }, -- Solar Eclipse
    [48518] = { cooldownType = "buff", importance = "small", class = AA.id.class.DRUID }, -- Eclipse buff (48518)
    [200851] = { cooldownType = "buff", importance = "small", class = AA.id.class.DRUID }, -- Rage of the Sleeper
    [428735] = { cooldownType = "buff", importance = "small", class = AA.id.class.DRUID }, -- Harmony of the Grove
    [33891] = { cooldownType = "buff", importance = "big", healer = true, class = AA.id.class.DRUID }, -- Tree of Life
    [117679] = { cooldownType = "buff", importance = "big", healer = true, class = AA.id.class.DRUID }, -- Incarnation Tree of Life
    [391528] = { cooldownType = "channel", importance = "big", class = AA.id.class.DRUID }, -- Convoke the Spirits
    [740] = { cooldownType = "channel", importance = "big", healer = true, class = AA.id.class.DRUID }, -- Tranquility
    [274837] = { cooldownType = "cast", importance = "small", duration = 6, class = AA.id.class.DRUID }, -- Feral Frenzy

    -- EVOKER
    [375087] = { cooldownType = "buff", importance = "big", class = AA.id.class.EVOKER }, -- Dragonrage
    [390386] = { cooldownType = "buff", importance = "small", class = AA.id.class.EVOKER }, -- Fury of the Aspects
    [395152] = { cooldownType = "buff", importance = "small", class = AA.id.class.EVOKER }, -- Ebon Might
    [403631] = { cooldownType = "buff", importance = "small", class = AA.id.class.EVOKER }, -- Breath of Eons
    [370553] = { cooldownType = "buff", importance = "small", class = AA.id.class.EVOKER }, -- Tip the Scales

    -- HUNTER
    [19574] = { cooldownType = "buff", importance = "big", class = AA.id.class.HUNTER }, -- Bestial Wrath
    [288613] = { cooldownType = "buff", importance = "big", class = AA.id.class.HUNTER }, -- Trueshot
    [360952] = { cooldownType = "buff", importance = "big", class = AA.id.class.HUNTER }, -- Coordinated Assault
    [1250646] = { cooldownType = "buff", importance = "big", class = AA.id.class.HUNTER }, -- Takedown
    [1261193] = { cooldownType = "channel", importance = "big", class = AA.id.class.HUNTER }, -- Boomstick
    [19577] = { cooldownType = "cast", importance = "small", duration = 5, class = AA.id.class.HUNTER }, -- Intimidation
    [474421] = { cooldownType = "cast", importance = "small", duration = 5, class = AA.id.class.HUNTER }, -- Intimidation 2

    -- MAGE
    [190319] = { cooldownType = "buff", importance = "big", class = AA.id.class.MAGE }, -- Combustion
    [383967] = { cooldownType = "buff", importance = "big", class = AA.id.class.MAGE }, -- Improved Combustion
    [365362] = { cooldownType = "buff", importance = "big", class = AA.id.class.MAGE }, -- Arcane Surge
    [424334] = { cooldownType = "buff", importance = "small", class = AA.id.class.MAGE }, -- Arcane Battery
    [205025] = { cooldownType = "buff", importance = "small", class = AA.id.class.MAGE }, -- Presence of Mind
    [210824] = { cooldownType = "debuff", importance = "small", class = AA.id.class.MAGE }, -- Touch of the Magi Debuff
    [205021] = { cooldownType = "channel", importance = "big", class = AA.id.class.MAGE }, -- Ray of Frost
    [84714] = { cooldownType = "cast", importance = "big", duration = 15, class = AA.id.class.MAGE }, -- Frozen Orb
    [12472] = { cooldownType = "buff", importance = "big", class = AA.id.class.MAGE }, -- Icy Veins

    -- MONK
    [137639] = { cooldownType = "buff", importance = "big", class = AA.id.class.MONK }, -- Storm Earth and Fire
    [1249625] = { cooldownType = "buff", importance = "big", class = AA.id.class.MONK }, -- Zenith
    [113656] = { cooldownType = "buff", importance = "small", class = AA.id.class.MONK }, -- Fists of Fury MoP
    [123904] = { cooldownType = "cast", importance = "big", duration = 20, class = AA.id.class.MONK }, -- Invoke Xuen the White Tiger
    [443028] = { cooldownType = "channel", importance = "big", class = AA.id.class.MONK }, -- Celestial Conduit
    [325197] = { cooldownType = "cast", importance = "big", duration = 12, healer = true, class = AA.id.class.MONK }, -- Invoke Chiji the Red Crane

    -- PALADIN
    [105809] = { cooldownType = "buff", importance = "big", class = AA.id.class.PALADIN }, -- Holy Avenger
    [31884] = { cooldownType = "buff", importance = "big", class = AA.id.class.PALADIN }, -- Avenging Wrath
    [216331] = { cooldownType = "buff", importance = "big", healer = true, class = AA.id.class.PALADIN }, -- Avenging Crusader
    [231895] = { cooldownType = "buff", importance = "big", class = AA.id.class.PALADIN }, -- Crusade
    [343527] = { cooldownType = "debuff", importance = "small", class = AA.id.class.PALADIN }, -- Execution Sentence
    [343721] = { cooldownType = "debuff", importance = "small", class = AA.id.class.PALADIN }, -- Final Reckoning
    [375576] = { cooldownType = "cast", importance = "small", duration = 6, class = AA.id.class.PALADIN }, -- Divine Toll

    -- PRIEST
    [10060] = { cooldownType = "buff", importance = "small", class = AA.id.class.PRIEST }, -- Power Infusion
    [228260] = { cooldownType = "cast", importance = "big", duration = 20, class = AA.id.class.PRIEST }, -- Voidform
    [1218211] = { cooldownType = "buff", importance = "small", class = AA.id.class.PRIEST }, -- Dark Archangel
    [200183] = { cooldownType = "buff", importance = "big", healer = true, class = AA.id.class.PRIEST }, -- Apotheosis
    [421453] = { cooldownType = "buff", importance = "big", healer = true, class = AA.id.class.PRIEST }, -- Ultimate Penitence
    [109964] = { cooldownType = "buff", importance = "small", healer = true, class = AA.id.class.PRIEST }, -- Spirit Shell
    [375901] = { cooldownType = "debuff", importance = "small", class = AA.id.class.PRIEST }, -- Mindgames
    [64843] = { cooldownType = "channel", importance = "big", healer = true, class = AA.id.class.PRIEST }, -- Divine Hymn
    [211522] = { cooldownType = "cast", importance = "small", duration = 12, class = AA.id.class.PRIEST }, -- Psyfiend
    [263165] = { cooldownType = "channel", importance = "big", class = AA.id.class.PRIEST }, -- Void Torrent

    -- ROGUE
    [121471] = { cooldownType = "buff", importance = "big", class = AA.id.class.ROGUE }, -- Shadow Blades
    [384631] = { cooldownType = "buff", importance = "big", class = AA.id.class.ROGUE }, -- Flagellation
    [343142] = { cooldownType = "buff", importance = "big", class = AA.id.class.ROGUE }, -- Dreadblades
    [51713] = { cooldownType = "buff", importance = "big", class = AA.id.class.ROGUE }, -- Shadow Dance Mop
    [185313] = { cooldownType = "cast", importance = "big", duration = 6, class = AA.id.class.ROGUE }, -- Shadow Dance
    [51690] = { cooldownType = "buff", importance = "big", class = AA.id.class.ROGUE }, -- Killing Spree
    [381623] = { cooldownType = "buff", importance = "small", class = AA.id.class.ROGUE }, -- Thistle Tea
    [212182] = { cooldownType = "buff", importance = "small", class = AA.id.class.ROGUE }, -- Smoke Bomb
    [359053] = { cooldownType = "buff", importance = "small", class = AA.id.class.ROGUE }, -- Smoke Bomb 2
    [382245] = { cooldownType = "buff", importance = "small", class = AA.id.class.ROGUE }, -- Cold Blood
    [57934] = { cooldownType = "buff", importance = "small", class = AA.id.class.ROGUE }, -- Tricks of the Trade
    [360194] = { cooldownType = "debuff", importance = "big", class = AA.id.class.ROGUE }, -- Deathmark
    [385627] = { cooldownType = "debuff", importance = "big", class = AA.id.class.ROGUE }, -- Kingsbane
    [408] = { cooldownType = "cast", importance = "small", duration = 6, class = AA.id.class.ROGUE }, -- Kidney Shot

    -- SHAMAN
    [16166] = { cooldownType = "buff", importance = "big", class = AA.id.class.SHAMAN }, -- Elemental Mastery
    [114050] = { cooldownType = "buff", importance = "big", class = AA.id.class.SHAMAN }, -- Ascendance Ele
    [114051] = { cooldownType = "buff", importance = "big", class = AA.id.class.SHAMAN }, -- Ascendance Enh
    [466772] = { cooldownType = "buff", importance = "big", class = AA.id.class.SHAMAN }, -- Doomwind
    [384352] = { cooldownType = "buff", importance = "small", class = AA.id.class.SHAMAN }, -- Doom Winds 1
    [32182] = { cooldownType = "buff", importance = "small", class = AA.id.class.SHAMAN }, -- Heroism
    [2825] = { cooldownType = "buff", importance = "small", class = AA.id.class.SHAMAN }, -- Bloodlust
    [191634] = { cooldownType = "buff", importance = "small", class = AA.id.class.SHAMAN }, -- Stormkeeper
    [114052] = { cooldownType = "buff", importance = "big", healer = true, class = AA.id.class.SHAMAN }, -- Ascendance Resto
    [108281] = { cooldownType = "buff", importance = "big", healer = true, class = AA.id.class.SHAMAN }, -- Ancestral Guidance
    [410598] = { cooldownType = "debuff", importance = "small", class = AA.id.class.SHAMAN }, -- Soul Rip

    -- WARLOCK
    [113860] = { cooldownType = "buff", importance = "big", class = AA.id.class.WARLOCK }, -- Dark Soul Misery
    [113858] = { cooldownType = "buff", importance = "big", class = AA.id.class.WARLOCK }, -- Dark Soul Instability
    [442726] = { cooldownType = "buff", importance = "small", class = AA.id.class.WARLOCK }, -- Malevolence
    [1122] = { cooldownType = "cast", importance = "big", duration = 30, class = AA.id.class.WARLOCK }, -- Summon Infernal
    [265187] = { cooldownType = "cast", importance = "big", duration = 15, class = AA.id.class.WARLOCK }, -- Summon Demonic Tyrant
    [205180] = { cooldownType = "cast", importance = "big", duration = 20, class = AA.id.class.WARLOCK }, -- Summon Darkglare

    -- WARRIOR
    [107574] = { cooldownType = "buff", importance = "big", class = AA.id.class.WARRIOR }, -- Avatar
    [1719] = { cooldownType = "buff", importance = "big", class = AA.id.class.WARRIOR }, -- Recklessness
    [46924] = { cooldownType = "buff", importance = "small", class = AA.id.class.WARRIOR }, -- Bladestorm 1
    [227847] = { cooldownType = "buff", importance = "small", class = AA.id.class.WARRIOR }, -- Bladestorm 2
    [262228] = { cooldownType = "buff", importance = "small", class = AA.id.class.WARRIOR }, -- Deadly Calm
    [397364] = { cooldownType = "debuff", importance = "small", class = AA.id.class.WARRIOR }, -- Thunderous Roar Debuff
    [376079] = { cooldownType = "cast", importance = "big", duration = 10, class = AA.id.class.WARRIOR }, -- Champions Spear
    [262161] = { cooldownType = "cast", importance = "small", duration = 10, class = AA.id.class.WARRIOR }, -- Warbreaker
    [436358] = { cooldownType = "cast", importance = "big", duration = 5, class = AA.id.class.WARRIOR }, -- Demolish
}

local defensivesList = {
    -- DEATH KNIGHT
    [48707] = { damageType = "magic", best = "no_danger" }, -- Anti Magic Shell
    [311975] = { damageType = "magic", best = "no_danger" }, -- Anti Magic Shell 2
    [48792] = { damageReduction = 30 }, -- Icebound Fortitude
    [55233] = { healthIncrease = 30 }, -- Vampiric Blood
    [410305] = { damageReduction = 25, damageType = "physical" }, -- Bloodforged Armor
    [219809] = true, -- Tombstone
    [49039] = { }, -- Lichborne (leech and immunities, no damage reduction)
    [194679] = { damageReduction = 20 }, -- Rune Tap
    [81256] = true, -- Dancing Rune Weapon

    -- DEMON HUNTER
    [196555] = { best = true }, -- Netherwalk
    [212800] = { damageReduction = 20 }, -- Blur (all damage reduction)
    [203819] = true, -- Demon Spikes Buff
    [204021] = { damageReduction = 40 }, -- Fiery Brand (damage dealt reduction)

    -- DRUID
    [61336] = { best = "no_danger", damageReduction = 50 }, -- Survival Instincts
    [22812] = { damageReduction = 20 }, -- Barkskin
    [106922] = true, -- Might of Ursoc
    [200851] = { damageReduction = 20 }, -- Rage of the Sleeper
    [22842] = true, -- Frenzied Regeneration
    [102558] = { healthIncrease = 30 }, -- Incarnation Guardian of Ursoc
    [102342] = { damageReduction = 20 }, -- Ironbark
    [5487] = { healthIncrease = 30 }, -- Bear Form (stamina increase)
    [473909] = { best = true, damageReduction = 30 }, -- Ancient of Lore
    [117679] = { -- Tree of Life
        best = "no_danger"
    },
    [126456] = true, -- Fortifying Brew (Symbiosis)
    [110791] = { best = true, damageType = "physical" }, -- Evasion (Symbiosis)
    [122291] = true, -- Unending Resolve (Symbiosis)
    [236696] = true, -- Thorns
    [305497] = true, -- Thorns 2

    -- EVOKER
    [374348] = { best = true }, -- Renewing Blaze
    [363534] = { best = true }, -- Rewind
    [363916] = { damageReduction = 30 }, -- Obsidian Scales
    [377086] = { healthIncrease = 20 }, -- Rush of Vitality
    [370960] = true, -- Emerald Communion
    [357170] = true, -- Time Dilation

    -- HUNTER
    [19263] = { best = true, damageReduction = 30 }, -- Deterrence
    [186265] = { best = true, damageReduction = 30 }, -- Aspect of the Turtle
    [189949] = { best = true, damageReduction = 30 }, -- Aspect of the Turtle 2
    [202748] = { best = "no_danger", damageReduction = 90 }, -- Survival Tactics Buff
    [264735] = { damageReduction = 30 }, -- Survival of the Fittest
    [281195] = { damageReduction = 30 }, -- Survival of the Fittest 2
    [388035] = { healthIncrease = 20 }, -- Fortitude of the Bear

    -- MAGE
    [45438] = { best = true }, -- Ice Block
    [342246] = { }, -- Alter Time
    [110909] = { }, -- Alter Time 2
    [198111] = { best = "no_danger" }, -- Temporal Shield
    [115610] = { best = "no_danger" }, -- Temporal Shield MoP
    [110959] = { best = "no_danger", damageReduction = 60 }, -- Greater Invisibility
    [55342] = { damageReduction = 20 }, -- Mirror Image
    [414658] = { damageReduction = 70 }, -- Ice Cold
    [235450] = { damageReduction = 15, damageType = "magic" }, -- Prismatic Barrier
    [113862] = { best = "no_danger", damageReduction = 60 }, -- Greater Invisibility 2
    [1221106] = { best = true }, -- Overpowered Prismatic Barrier

    -- MONK
    [353319] = { best = true }, -- Peaceweaver
    [122470] = { best = "no_danger" }, -- Touch of Karma
    [125174] = { best = "no_danger" }, -- Touch of Karma Buff
    [124280] = { best = "no_danger" }, -- Touch of Karma
    [115176] = { best = true }, -- Zen Meditation
    [122783] = { damageType = "magic", best = "no_danger", damageReduction = 60 }, -- Diffuse Magic
    [120954] = { damageReduction = 20, healthIncrease = 20 }, -- Fortifying Brew (WW/MW)
    [243435] = { damageReduction = 15, healthIncrease = 15 }, -- Fortifying Brew Buff 2
    [132578] = true, -- Invoke Niuzao the Black Ox
    [122278] = { damageReduction = 35 }, -- Dampen Harm: 20-50% based on damage
    [443059] = { damageReduction = 15 }, -- Jade Sanctuary

    -- PALADIN
    [642] = { best = true }, -- Divine Shield
    [31850] = { best = true, damageReduction = 20 }, -- Ardent Defender
    [86659] = { best = true, damageReduction = 50 }, -- Guardian of Ancient Kings
    [212641] = { damageReduction = 50 }, -- Guardian of Ancient Kings (Tank)
    [184662] = true, -- Shield of Vengeance
    [498] = { damageReduction = 20 }, -- Divine Protection
    [403876] = { damageReduction = 20 }, -- Divine Protection Stunned
    [205191] = true, -- Eye for an Eye

    -- PRIEST
    [47585] = { best = true, damageReduction = 75 }, -- Dispersion
    [215769] = { best = true }, -- Spirit of Redemption
    [19236] = { healthIncrease = 25 }, -- Desperate Prayer
    [586] = { damageReduction = 10 }, -- Fade

    -- ROGUE
    [31224] = { best = true, damageType = "magic" }, -- Cloak of Shadows
    [5277] = { best = true, damageType = "physical" }, -- Evasion
    [74001] = { damageType = "physical" }, -- Combat Readiness
    [45182] = { best = "no_danger" }, -- Cheating Death
    [1966] = { aoeDamageReduction = 40 }, -- Feint (AoE damage)
    [199754] = true, -- Riposte

    -- SHAMAN
    [409293] = { best = true }, -- Burrow
    [30823] = { damageReduction = 30 }, -- Shamanistic Rage
    [108271] = { best = "no_danger", damageReduction = 40 }, -- Astral Shift
    [108281] = { }, -- Ancestral Guidance (healing redistribution, no damage reduction)
    [31616] = true, -- Nature's Guardian (instant heal on threshold)
    [114052] = true, -- Ascendance
    [198103] = { healthIncrease = 15 }, -- Earth Elemental
    [260878] = { damageReduction = 20 }, -- Spirit Wolf (5% per stack, max 4)
    [98007] = { damageReduction = 10 }, -- Spirit Link Totem

    -- WARLOCK
    [104773] = { best = "no_danger", damageReduction = 25 }, -- Unending Resolve
    [108416] = true, -- Dark Pact
    [108359] = true, -- Dark Regeneration
    [110913] = true, -- Dark Bargain
    [17767] = { healthIncrease = 30 }, -- Shadow Bulwark
    [385899] = { healthIncrease = 20 }, -- Soulburn + Healthstone

    -- WARRIOR
    [118038] = { best = true, damageType = "physical", damageReduction = 30 }, -- Die by the Sword
    [184364] = { damageReduction = 30 }, -- Enraged Regeneration
    [55694] = { damageReduction = 30 }, -- Enraged Regeneration
    [871] = { damageReduction = 40 }, -- Shield Wall
    [392966] = true, -- Spell Block
    [197690] = { damageReduction = 15 }, -- Defensive Stance
    [12975] = { healthIncrease = 30 }, -- Last Stand
    [190456] = { -- Ignore Pain
        capped = true,
        damageReduction = 50,
        damageReductionCap = 0.30,
        damageReductionCapType = "health_percentage"
    },
    [1160] = { damageReduction = 20 }, -- Demoralizing Shout
    [23920] = { damageReduction = 20, damageType = "magic" }, -- Spell Reflection
    [46924] = true, -- Bladestorm 1
    [227847] = true, -- Bladestorm 2

    -- EXTERNAL
    [116849] = { best = true }, -- Life Cocoon
    [33206] = { best = "no_danger", damageReduction = 40 }, -- Pain Suppression
    [209426] = { best = true }, -- Darkness Buff
    [228050] = { best = true }, -- Guardian of the Forgotten Queen Divine Shield
    [197268] = { best = true }, -- Ray of Hope
    [204018] = { best = true, damageType = "magic" }, -- Blessing of Spellwarding
    [1022] = { best = true, damageType = "physical" }, -- Blessing of Protection
    [81782] = { damageReduction = 20 }, -- Power Word Barrier Buff
    [62618] = { damageReduction = 20 }, -- Power Word: Barrier (External)
    [232707] = { best = true }, -- Ray of Hope Heal
    [47788] = { best = "no_danger" }, -- Guardian Spirit
    [255312] = { best = "no_danger" }, -- Guardian Spirit 2
    [6940] = { damageReduction = 30 }, -- Blessing of Sacrifice
    [199448] = { damageReduction = 100, best = true }, -- Ultimate Sacrifice
    [199450] = { damageReduction = 100, best = true }, -- Ultimate Sacrifice 2
    [345231] = true, -- Gladiator's Emblem
    [454863] = true, -- Lesser Anti Magic Shell
    [145629] = { damageType = "magic", damageReduction = 15 }, -- Anti Magic Zone
    [50461] = { damageType = "magic", damageReduction = 15 }, -- Anti-Magic Zone (old ID)
    [102342] = { damageReduction = 20 }, -- Ironbark
    [354704] = { damageReduction = 50 }, -- Grove Protection Buff: From enemies outside grove
    [102351] = true, -- Cenarion Ward
    [53480] = true, -- Roar of Sacrifice
    [201633] = true, -- Earthen Wall Totem Buff
    [147833] = true, -- Intervene Buff
    [213871] = true, -- Bodyguard
    [410358] = { damageType = "magic", best = "no_danger" }, -- Anti Magic Shell Pvp
    [451924] = { best = "no_danger", damageReduction = 50 },
    [114029] = true, -- Safeguard
    [3411] = true, -- Intervene
    [122292] = true, -- Intervene (Symbiosis)
    [53476] = true, -- Intervene (Hunter Pet)
    [98007] = { -- Spirit Link Totem
        best = "no_danger",
        damageReduction = 10
    },

    -- EXTERNAL GROUP DEFENSIVES
    [374227] = { aoeDamageReduction = 20 }, -- Zephyr (Evoker)
    [31821] = { damageReduction = 9 }, -- Aura Mastery (Paladin Holy)
    [1232721] = { -- Loom'ithar's Living Silk
        capped = true,
        damageReduction = 75,
        damageReductionCap = 3001672,
        damageReductionCapType = "raw_amount"
    },
}

-- Expose lists to AA namespace for use in lists.lua
AA.defaultLists = AA.defaultLists or {}
AA.defaultLists.cooldowns = cooldownsList
AA.defaultLists.defensives = defensivesList
