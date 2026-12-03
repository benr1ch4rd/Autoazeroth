-- aa/data/lists_general.lua
-- AA-OWNED COPY of the engine's default list data (was AA.Engine.defaultLists, set by
-- aa/interface/gui/tabs/lists_general.lua).
--
-- WHY A COPY AND NOT A READ: the vendored engine is scheduled for deletion once
-- the native Lists panel is proven, so the panel must never reach into
-- AA.Engine.defaultLists at runtime. Entries, ids and per-list field shapes are
-- byte-for-byte what the vendored file had, with three mechanical rewrites:
--   * Spell, class and diminishing-return constants from the engine ID table are replaced
--     by the literal they resolve to, so nothing here needs the engine env.
--   * AA.Engine.mergeTables becomes a file-local of the same body (aa/utils/lists.lua:3).
--   * non-ASCII em dashes in comments become "--" (tools/check_ascii.py).
-- REGENERATE, do not hand-edit: if the engine ships new defaults, re-run the port.
local Host, AA = ...

AA.ListDefaults = AA.ListDefaults or {}

local cooldownsList = {
    -- DEATH KNIGHT
    [47568] = { cooldownType = "buff", importance = "big", class = 6 }, -- Empower Rune Weapon
    [51271] = { cooldownType = "buff", importance = "big", class = 6 }, -- Pillar of Frost
    [207289] = { cooldownType = "buff", importance = "big", class = 6 }, -- Unholy Assault
    [63560] = { cooldownType = "cast", importance = "big", duration = 15, class = 6 }, -- Dark Transformation
    [49206] = { cooldownType = "cast", importance = "big", duration = 25, class = 6 }, -- Summon Gargoyle
    [152279] = { cooldownType = "buff", importance = "big", class = 6 }, -- Breath of Sindragosa
    [1249658] = { cooldownType = "buff", importance = "big", class = 6 }, -- Breath of Sindragosa 
    [194844] = { cooldownType = "buff", importance = "small", class = 6 }, -- Bonestorm
    [49028] = { cooldownType = "buff", importance = "small", class = 6 }, -- Dancing Rune Weapon
    [196770] = { cooldownType = "buff", importance = "small", class = 6 }, -- Remorseless Winter
    [207167] = { cooldownType = "debuff", importance = "small", class = 6 }, -- Blinding Sleet
    [434765] = { cooldownType = "debuff", importance = "small", class = 6 }, -- Reapers Mark Debuff

    -- DEMON HUNTER
    [162264] = { cooldownType = "buff", importance = "big", class = 12 }, -- Metamorphosis
    [1217605] = { cooldownType = "buff", importance = "big", class = 12 }, -- Void Metamorphosis
    [258925] = { cooldownType = "buff", importance = "small", class = 12 }, -- Fel Barrage

    -- DRUID
    [106951] = { cooldownType = "buff", importance = "big", class = 11 }, -- Berserk 1
    [50334] = { cooldownType = "buff", importance = "big", class = 11 }, -- Berserk 2
    [194223] = { cooldownType = "buff", importance = "big", class = 11 }, -- Celestial Alignment
    [102558] = { cooldownType = "buff", importance = "big", class = 11 }, -- Incarnation Guardian of Ursoc
    [102560] = { cooldownType = "buff", importance = "big", class = 11 }, -- Incarnation Chosen of Elune
    [102543] = { cooldownType = "buff", importance = "big", class = 11 }, -- Incarnation Avatar of Ashamane
    [390414] = { cooldownType = "buff", importance = "big", class = 11 }, -- Incarnation Elune
    [5217] = { cooldownType = "buff", importance = "small", class = 11 }, -- Tigers Fury
    [48517] = { cooldownType = "buff", importance = "small", class = 11 }, -- Solar Eclipse
    [48518] = { cooldownType = "buff", importance = "small", class = 11 }, -- Eclipse buff (48518)
    [200851] = { cooldownType = "buff", importance = "small", class = 11 }, -- Rage of the Sleeper
    [428735] = { cooldownType = "buff", importance = "small", class = 11 }, -- Harmony of the Grove
    [33891] = { cooldownType = "buff", importance = "big", healer = true, class = 11 }, -- Tree of Life
    [117679] = { cooldownType = "buff", importance = "big", healer = true, class = 11 }, -- Incarnation Tree of Life
    [391528] = { cooldownType = "channel", importance = "big", class = 11 }, -- Convoke the Spirits
    [740] = { cooldownType = "channel", importance = "big", healer = true, class = 11 }, -- Tranquility
    [274837] = { cooldownType = "cast", importance = "small", duration = 6, class = 11 }, -- Feral Frenzy

    -- EVOKER
    [375087] = { cooldownType = "buff", importance = "big", class = 13 }, -- Dragonrage
    [390386] = { cooldownType = "buff", importance = "small", class = 13 }, -- Fury of the Aspects
    [395152] = { cooldownType = "buff", importance = "small", class = 13 }, -- Ebon Might
    [403631] = { cooldownType = "buff", importance = "small", class = 13 }, -- Breath of Eons
    [370553] = { cooldownType = "buff", importance = "small", class = 13 }, -- Tip the Scales

    -- HUNTER
    [19574] = { cooldownType = "buff", importance = "big", class = 3 }, -- Bestial Wrath
    [288613] = { cooldownType = "buff", importance = "big", class = 3 }, -- Trueshot
    [360952] = { cooldownType = "buff", importance = "big", class = 3 }, -- Coordinated Assault
    [1250646] = { cooldownType = "buff", importance = "big", class = 3 }, -- Takedown
    [1261193] = { cooldownType = "channel", importance = "big", class = 3 }, -- Boomstick
    [19577] = { cooldownType = "cast", importance = "small", duration = 5, class = 3 }, -- Intimidation
    [474421] = { cooldownType = "cast", importance = "small", duration = 5, class = 3 }, -- Intimidation 2

    -- MAGE
    [190319] = { cooldownType = "buff", importance = "big", class = 8 }, -- Combustion
    [383967] = { cooldownType = "buff", importance = "big", class = 8 }, -- Improved Combustion
    [365362] = { cooldownType = "buff", importance = "big", class = 8 }, -- Arcane Surge
    [424334] = { cooldownType = "buff", importance = "small", class = 8 }, -- Arcane Battery
    [205025] = { cooldownType = "buff", importance = "small", class = 8 }, -- Presence of Mind
    [210824] = { cooldownType = "debuff", importance = "small", class = 8 }, -- Touch of the Magi Debuff
    [205021] = { cooldownType = "channel", importance = "big", class = 8 }, -- Ray of Frost
    [84714] = { cooldownType = "cast", importance = "big", duration = 15, class = 8 }, -- Frozen Orb
    [12472] = { cooldownType = "buff", importance = "big", class = 8 }, -- Icy Veins

    -- MONK
    [137639] = { cooldownType = "buff", importance = "big", class = 10 }, -- Storm Earth and Fire
    [1249625] = { cooldownType = "buff", importance = "big", class = 10 }, -- Zenith
    [113656] = { cooldownType = "buff", importance = "small", class = 10 }, -- Fists of Fury MoP
    [123904] = { cooldownType = "cast", importance = "big", duration = 20, class = 10 }, -- Invoke Xuen the White Tiger
    [443028] = { cooldownType = "channel", importance = "big", class = 10 }, -- Celestial Conduit
    [325197] = { cooldownType = "cast", importance = "big", duration = 12, healer = true, class = 10 }, -- Invoke Chiji the Red Crane

    -- PALADIN
    [105809] = { cooldownType = "buff", importance = "big", class = 2 }, -- Holy Avenger
    [31884] = { cooldownType = "buff", importance = "big", class = 2 }, -- Avenging Wrath
    [216331] = { cooldownType = "buff", importance = "big", healer = true, class = 2 }, -- Avenging Crusader
    [231895] = { cooldownType = "buff", importance = "big", class = 2 }, -- Crusade
    [343527] = { cooldownType = "debuff", importance = "small", class = 2 }, -- Execution Sentence
    [343721] = { cooldownType = "debuff", importance = "small", class = 2 }, -- Final Reckoning
    [375576] = { cooldownType = "cast", importance = "small", duration = 6, class = 2 }, -- Divine Toll

    -- PRIEST
    [10060] = { cooldownType = "buff", importance = "small", class = 5 }, -- Power Infusion
    [228260] = { cooldownType = "cast", importance = "big", duration = 20, class = 5 }, -- Voidform
    [1218211] = { cooldownType = "buff", importance = "small", class = 5 }, -- Dark Archangel
    [200183] = { cooldownType = "buff", importance = "big", healer = true, class = 5 }, -- Apotheosis
    [421453] = { cooldownType = "buff", importance = "big", healer = true, class = 5 }, -- Ultimate Penitence
    [109964] = { cooldownType = "buff", importance = "small", healer = true, class = 5 }, -- Spirit Shell
    [375901] = { cooldownType = "debuff", importance = "small", class = 5 }, -- Mindgames
    [64843] = { cooldownType = "channel", importance = "big", healer = true, class = 5 }, -- Divine Hymn
    [211522] = { cooldownType = "cast", importance = "small", duration = 12, class = 5 }, -- Psyfiend
    [263165] = { cooldownType = "channel", importance = "big", class = 5 }, -- Void Torrent

    -- ROGUE
    [121471] = { cooldownType = "buff", importance = "big", class = 4 }, -- Shadow Blades
    [384631] = { cooldownType = "buff", importance = "big", class = 4 }, -- Flagellation
    [343142] = { cooldownType = "buff", importance = "big", class = 4 }, -- Dreadblades
    [51713] = { cooldownType = "buff", importance = "big", class = 4 }, -- Shadow Dance Mop
    [185313] = { cooldownType = "cast", importance = "big", duration = 6, class = 4 }, -- Shadow Dance
    [51690] = { cooldownType = "buff", importance = "big", class = 4 }, -- Killing Spree
    [381623] = { cooldownType = "buff", importance = "small", class = 4 }, -- Thistle Tea
    [212182] = { cooldownType = "buff", importance = "small", class = 4 }, -- Smoke Bomb
    [359053] = { cooldownType = "buff", importance = "small", class = 4 }, -- Smoke Bomb 2
    [382245] = { cooldownType = "buff", importance = "small", class = 4 }, -- Cold Blood
    [57934] = { cooldownType = "buff", importance = "small", class = 4 }, -- Tricks of the Trade
    [360194] = { cooldownType = "debuff", importance = "big", class = 4 }, -- Deathmark
    [385627] = { cooldownType = "debuff", importance = "big", class = 4 }, -- Kingsbane
    [408] = { cooldownType = "cast", importance = "small", duration = 6, class = 4 }, -- Kidney Shot

    -- SHAMAN
    [16166] = { cooldownType = "buff", importance = "big", class = 7 }, -- Elemental Mastery
    [114050] = { cooldownType = "buff", importance = "big", class = 7 }, -- Ascendance Ele
    [114051] = { cooldownType = "buff", importance = "big", class = 7 }, -- Ascendance Enh
    [466772] = { cooldownType = "buff", importance = "big", class = 7 }, -- Doomwind
    [384352] = { cooldownType = "buff", importance = "small", class = 7 }, -- Doom Winds 1
    [32182] = { cooldownType = "buff", importance = "small", class = 7 }, -- Heroism
    [2825] = { cooldownType = "buff", importance = "small", class = 7 }, -- Bloodlust
    [191634] = { cooldownType = "buff", importance = "small", class = 7 }, -- Stormkeeper
    [114052] = { cooldownType = "buff", importance = "big", healer = true, class = 7 }, -- Ascendance Resto
    [108281] = { cooldownType = "buff", importance = "big", healer = true, class = 7 }, -- Ancestral Guidance
    [410598] = { cooldownType = "debuff", importance = "small", class = 7 }, -- Soul Rip

    -- WARLOCK
    [113860] = { cooldownType = "buff", importance = "big", class = 9 }, -- Dark Soul Misery
    [113858] = { cooldownType = "buff", importance = "big", class = 9 }, -- Dark Soul Instability
    [442726] = { cooldownType = "buff", importance = "small", class = 9 }, -- Malevolence
    [1122] = { cooldownType = "cast", importance = "big", duration = 30, class = 9 }, -- Summon Infernal
    [265187] = { cooldownType = "cast", importance = "big", duration = 15, class = 9 }, -- Summon Demonic Tyrant
    [205180] = { cooldownType = "cast", importance = "big", duration = 20, class = 9 }, -- Summon Darkglare

    -- WARRIOR
    [107574] = { cooldownType = "buff", importance = "big", class = 1 }, -- Avatar
    [1719] = { cooldownType = "buff", importance = "big", class = 1 }, -- Recklessness
    [46924] = { cooldownType = "buff", importance = "small", class = 1 }, -- Bladestorm 1
    [227847] = { cooldownType = "buff", importance = "small", class = 1 }, -- Bladestorm 2
    [262228] = { cooldownType = "buff", importance = "small", class = 1 }, -- Deadly Calm
    [397364] = { cooldownType = "debuff", importance = "small", class = 1 }, -- Thunderous Roar Debuff
    [376079] = { cooldownType = "cast", importance = "big", duration = 10, class = 1 }, -- Champions Spear
    [262161] = { cooldownType = "cast", importance = "small", duration = 10, class = 1 }, -- Warbreaker
    [436358] = { cooldownType = "cast", importance = "big", duration = 5, class = 1 }, -- Demolish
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

-- Expose lists to engine namespace for use in lists.lua
AA.ListDefaults.cooldowns = cooldownsList
AA.ListDefaults.defensives = defensivesList
