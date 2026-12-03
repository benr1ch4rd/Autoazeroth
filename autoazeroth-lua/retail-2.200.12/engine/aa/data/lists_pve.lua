-- aa/data/lists_pve.lua
-- AA-OWNED COPY of the engine's default list data (was AA.Engine.defaultLists, set by
-- aa/interface/gui/tabs/lists_pve.lua).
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

-- Verbatim copy of AA.Engine.mergeTables (aa/utils/lists.lua:3). The array branch
-- matters: several source blocks below append to a list-shaped table.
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

local pvePurgeDefault = {
    -- MAGIC
    [1248689] = { school = "magic", rank = 1, type = "single" }, -- Hastening Ward
    [1252909] = { school = "magic", rank = 1, type = "single" }, -- Arcane Blade
    [1254306] = { school = "magic", rank = 1, type = "single" }, -- Power Word: Shield
    [1270079] = { school = "magic", rank = 1, type = "single" }, -- Grim Ward
    [1263783] = { school = "magic", rank = 1, type = "single" }, -- Holy Echo
    [1262526] = { school = "magic", rank = 1, type = "single" }, -- Abyssal Enhancement
    [1254670] = { school = "magic", rank = 1, type = "single" }, -- Rushing Winds
    [1258448] = { school = "magic", rank = 1, type = "single" }, -- Necromantic Infusion
    [1216860] = { school = "magic", rank = 1, type = "single" }, -- Bolstering Flames
    [1273356] = { school = "magic", rank = 2, type = "aoe" }, -- Solar Barrier

    -- ENRAGE
    [390938] = { school = "enrage", rank = 1, type = "single" }, -- Agitation
    [1255765] = { school = "enrage", rank = 1, type = "single" }, -- Blood Frenzy
    [1259132] = { school = "enrage", rank = 1, type = "single" }, -- Plague Frenzy
    [1254678] = { school = "enrage", rank = 1, type = "single" }, -- Wrathful Wind
    [377389] = { school = "enrage", rank = 2, type = "aoe" }, -- Raging Screech
    [1216459] = { school = "enrage", rank = 2, type = "aoe" }, -- Ephemeral Bloodlust
    -- Entries added in the August 27 update; existing entries were retained.
    [269935] = { school = "magic", rank = 1, type = "single" }, -- Bound by Shadow
    [270901] = { school = "magic", rank = 1, type = "single" }, -- Unholy Mending
    [373972] = { school = "magic", rank = 1, type = "single" }, -- Blaze of Glory
    [391031] = { school = "magic", rank = 1, type = "single" }, -- Stormcloud Barrier
    [1229433] = { school = "magic", rank = 1, type = "single" }, -- Fel Crazed
    [1293464] = { school = "magic", rank = 1, type = "single" }, -- Accumulate Charge
    [1296671] = { school = "magic", rank = 2, type = "aoe" }, -- Captain's Bulwark
    [1297696] = { school = "magic", rank = 2, type = "aoe" }, -- Healing Breeze
    [269976] = { school = "enrage", rank = 1, type = "single" }, -- Ancestral Fury
    [1214922] = { school = "enrage", rank = 1, type = "single" }, -- Fel Rage
    [1216970] = { school = "enrage", rank = 2, type = "aoe" }, -- Back to Work!
    [1238053] = { school = "enrage", rank = 2, type = "aoe" }, -- Mother's Wrath
    [1246865] = { school = "enrage", rank = 2, type = "aoe" }, -- Bestial Wrath
    [1249661] = { school = "enrage", rank = 2, type = "aoe" }, -- Feral Rage
    [1254826] = { school = "enrage", rank = 1, type = "single" }, -- Bloodsurge
    [1297763] = { school = "enrage", rank = 2, type = "aoe" }, -- Bestial Berserk
    [1306338] = { school = "enrage", rank = 1, type = "single" }, -- Ravenous Claws
    [1310319] = { school = "enrage", rank = 1, type = "single" }, -- Bolster
}
local pveDispelsDefault = {
    [316211] = { school = "magic", type = "aoe", rank = 2 }, -- Terror Wave
    [388392] = { school = "magic", type = "single", rank = 1 }, -- Monotonous Lecture
    [389033] = { school = "poison", type = "single", rank = 1 }, -- Lasher Toxin
    [468966] = { school = "magic", type = "single", rank = 1 }, -- Polymorph
    [473795] = { school = "poison", type = "single", rank = 1 }, -- Poison Blades
    [1214038] = { school = "magic", type = "aoe", rank = 2 }, -- Ethereal Shackles
    [1216298] = { school = "magic", type = "aoe", rank = 2 }, -- Soul Torment
    [1245068] = { school = "magic", type = "single", rank = 1 }, -- Consuming Void
    [1246666] = { school = "disease", type = "aoe", rank = 2 }, -- Infected Pinions
    [1249815] = { school = "magic", type = "single", rank = 1 }, -- Transference
    [1255187] = { school = "magic", type = "single", rank = 1 }, -- Holy Fire
    [1253834] = { school = "curse", type = "single", rank = 1 }, -- Curse of Darkness
    [1256008] = { school = "magic", type = "single", rank = 1 }, -- Hex
    [1258434] = { school = "curse", type = "single", rank = 1 }, -- Curse of Torment
    [1258437] = { school = "magic", type = "aoe", rank = 2 }, -- Permeating Cold
    [1258459] = { school = "disease", type = "single", rank = 1 }, -- Rotting Strikes
    [1259255] = { school = "magic", type = "single", rank = 1 }, -- Spirit Rend
    [1259731] = { school = "magic", type = "single", rank = 1 }, -- Cries of the Fallen
    [1260643] = { school = "magic", type = "single", rank = 1 }, -- Barrage
    [1262411] = { school = "magic", type = "aoe", rank = 2 }, -- Ritual Firebrand
    [1262930] = { school = "disease", type = "single", rank = 1 }, -- Rotting Strikes
    [1264186] = { school = "curse", type = "single", rank = 1 }, -- Shadowbind
    [1271623] = { school = "magic", type = "aoe", rank = 2 }, -- Frost Nova
    [1277557] = { school = "magic", type = "aoe", rank = 2 }, -- Burning Radiance
    [1280330] = { school = "magic", type = "single", rank = 1 }, -- Rift Essence
    [1281636] = { school = "curse", type = "aoe", rank = 2 }, -- Creeping Void
    [1282055] = { school = "magic", type = "single", rank = 1 }, -- Ethereal Shackles
    [1216825] = { school = "poison", type = "single", rank = 1 }, -- Poison Spray
    [1255595] = { school = "magic", type = "aoe", rank = 2 }, -- Dread Breath
    -- Entries added in the August 27 update; existing entries were retained.
    [381515] = { school = "magic", type = "single", rank = 1 }, -- Stormslam
    [392641] = { school = "magic", type = "single", rank = 1 }, -- Rolling Thunder
    [1305234] = { school = "magic", type = "single", rank = 1 }, -- Cold Claws
    [267763] = { school = "disease", type = "single", rank = 1 }, -- Wretched Discharge
    [276031] = { school = "magic", type = "single", rank = 1 }, -- Pit of Despair
    [269972] = { school = "curse", type = "aoe", rank = 2 }, -- Hex Volley
    [1294815] = { school = "magic", type = "single", rank = 1 }, -- Shadowfrost Bolt
    [270499] = { school = "magic", type = "single", rank = 1 }, -- Frost Shock
    [1306763] = { school = "poison", type = "single", rank = 1 }, -- Serpent Strike
    [1298104] = { school = "poison", type = "single", rank = 1 }, -- Putrid Seekers
    [1294569] = { school = "magic", type = "single", rank = 1 }, -- Paralyzing Shots
    [1296069] = { school = "disease", type = "single", rank = 1 }, -- Regurgitate
    [1294845] = { school = "poison", type = "single", rank = 1 }, -- Corrosive Fangs
    [1307571] = { school = "poison", type = "single", rank = 1 }, -- Envenom
    [1226031] = { school = "poison", type = "single", rank = 1 }, -- Poison Splash
    [1263971] = { school = "poison", type = "single", rank = 1 }, -- Mind-Numbing Poison
    [1250043] = { school = "magic", type = "single", rank = 1 }, -- Melt Armor
    [1249238] = { school = "magic", type = "single", rank = 1 }, -- Fire Spit
    [1289258] = { school = "poison", type = "single", rank = 1 }, -- Corrosive Essence
    [1238084] = { school = "magic", type = "single", rank = 1 }, -- Spore Spines
    [1250937] = { school = "poison", type = "single", rank = 1 }, -- Toxic Spew
    [1259365] = { school = "magic", type = "single", rank = 1 }, -- Bloodthorn Roots
    [1234846] = { school = "poison", type = "single", rank = 1 }, -- Toxic Spores
    [1235549] = { school = "magic", type = "single", rank = 1 }, -- Glacial Torment
    [1238801] = { school = "curse", type = "single", rank = 1 }, -- Insatiable Hunger
    [1239860] = { school = "magic", type = "single", rank = 1 }, -- Cryo Surge
    [267027] = { school = "poison", type = "single", rank = 1 }, -- Poison Spit
    [1308148] = { school = "poison", type = "single", rank = 1 }, -- Cytotoxin
    [1296052] = { school = "magic", type = "single", rank = 1 }, -- Imbued Conduction
    [474545] = { school = "poison", type = "single", rank = 1 }, -- Heartstop Poison
    [1217633] = { school = "magic", type = "single", rank = 1 }, -- Corroding Spittle
    [1216590] = { school = "poison", type = "single", rank = 1 }, -- Heartstop Poison
    [1217973] = { school = "curse", type = "single", rank = 1 }, -- Curse of Doom
    [1228198] = { school = "magic", type = "single", rank = 1 }, -- Corroding Spittle
}
local partyDamageList = {}
local tankBusterList = {}
local pveDebuffList = {}
local pveInterruptList = {}

do
    local DNG_AlgetharAcademy_Debuffs = {
        [376997] = { instance = "Algeth'ar Academy", type = "single", damage = "physical", hasDamage = true, damageTick = 35592, damageTicks = 10 }, -- Savage Peck
        [378011] = { instance = "Algeth'ar Academy", type = "single", damage = "physical" }, -- Deadly Winds
        [388392] = { instance = "Algeth'ar Academy", type = "single", damage = "magic" }, -- Monotonous Lecture
        [388544] = { instance = "Algeth'ar Academy", type = "single", damage = "physical", hasDamage = true, damageInitial = 244246 }, -- Barkbreaker
        [388940] = { instance = "Algeth'ar Academy", type = "aoe", damage = "magic", hasDamage = true, damageTick = 20338, damageTicks = 8 }, -- Vicious Ambush
        [389011] = { instance = "Algeth'ar Academy", type = "single", damage = "magic", hasDamage = true, damageTick = 15254, stacks = true }, -- Overwhelming Power
        [389033] = { instance = "Algeth'ar Academy", type = "single", damage = "magic", hasDamage = true, damageTick = 5085, damageTicks = 3, stacks = true }, -- Lasher Toxin
        [390918] = { instance = "Algeth'ar Academy", type = "aoe", damage = "physical", hasDamage = true, damageInitial = 152535 }, -- Detonation Seeds
        [391977] = { instance = "Algeth'ar Academy", type = "single", damage = "magic", stacks = true }, -- Oversurge
        [1270294] = { instance = "Algeth'ar Academy", type = "single", damage = "magic" }, -- Mystic Brand
        [1282244] = { instance = "Algeth'ar Academy", type = "single", damage = "physical", hasDamage = true, isBleed = true }, -- Vile Bite
    }
    mergeTables(pveDebuffList, DNG_AlgetharAcademy_Debuffs)

    local DNG_MagistersTerrace_Debuffs = {
        [316211] = { instance = "Magister's Terrace", type = "aoe", damage = "magic" }, -- Terror Wave
        [468966] = { instance = "Magister's Terrace", type = "single", damage = "magic" }, -- Polymorph
        [1214038] = { instance = "Magister's Terrace", type = "aoe", damage = "magic", hasDamage = true, damageTick = 45761, damageTicks = 5 }, -- Ethereal Shackles
        [1215157] = { instance = "Magister's Terrace", type = "single", damage = "magic", hasDamage = true, damageTick = 50845, damageTicks = 7 }, -- Unstable Void Essence
        [1215897] = { instance = "Magister's Terrace", type = "aoe", damage = "magic", hasDamage = true, damageTick = 15246, damageTicks = 16 }, -- Devouring Entropy
        [1225792] = { instance = "Magister's Terrace", type = "aoe", damage = "magic" }, -- Runic Mark
        [1243905] = { instance = "Magister's Terrace", type = "single", damage = "magic", hasDamage = true, damageTick = 25423, damageTicks = 3, stacks = true }, -- Unstable Energy
        [1244907] = { instance = "Magister's Terrace", type = "aoe", damage = "magic", hasDamage = true }, -- Runic Glaive
        [1245068] = { instance = "Magister's Terrace", type = "single", damage = "magic", hasDamage = true }, -- Consuming Void
        [1246446] = { instance = "Magister's Terrace", type = "aoe", damage = "magic", hasDamage = true, damageInitial = 50845 }, -- Null Reaction
        [1253709] = { instance = "Magister's Terrace", type = "single", damage = "magic" }, -- Neural Link
        [1255187] = { instance = "Magister's Terrace", type = "single", damage = "magic", hasDamage = true }, -- Holy Fire
        [1264687] = { instance = "Magister's Terrace", type = "single", damage = "magic", hasDamage = true }, -- Devouring Strike
        [1282055] = { instance = "Magister's Terrace", type = "single", damage = "magic", hasDamage = true }, -- Ethereal Shackles
    }
    mergeTables(pveDebuffList, DNG_MagistersTerrace_Debuffs)

    local DNG_MaisaraCaverns_Debuffs = {
        [1246666] = { instance = "Maisara Caverns", type = "aoe", damage = "magic", hasDamage = true, damageTick = 12711, damageTicks = 30 }, -- Infected Pinions
        [1254010] = { instance = "Maisara Caverns", type = "aoe", damage = "magic", stacks = true }, -- Eternal Suffering
        [1256008] = { instance = "Maisara Caverns", type = "single", damage = "magic" }, -- Hex
        [1256059] = { instance = "Maisara Caverns", type = "single", damage = "physical", hasDamage = true }, -- Rending Gore
        [1256561] = { instance = "Maisara Caverns", type = "single", damage = "physical", hasDamage = true, stacks = true }, -- Crunch Armor
        [1257088] = { instance = "Maisara Caverns", type = "single", damage = "magic", hasDamage = true }, -- Necrotic Wave
        [1259255] = { instance = "Maisara Caverns", type = "single", damage = "magic", hasDamage = true }, -- Spirit Rend
        [1259631] = { instance = "Maisara Caverns", type = "single", damage = "physical", hasDamage = true }, -- Staggering Blow
        [1259731] = { instance = "Maisara Caverns", type = "single", damage = "magic", hasDamage = true }, -- Cries of the Fallen
        [1262411] = { instance = "Maisara Caverns", type = "aoe", damage = "magic" }, -- Ritual Firebrand
        [1260643] = { instance = "Maisara Caverns", type = "single", damage = "magic", hasDamage = true, damageTick = 20338, damageTicks = 10, stacks = true }, -- Barrage
        [1263292] = { instance = "Maisara Caverns", type = "single", damage = "magic", hasDamage = true }, -- Shrink
        [1266488] = { instance = "Maisara Caverns", type = "single", damage = "physical", hasDamage = true, damageTick = 40676, damageTicks = 10, isBleed = true }, -- Open Wound
        [1266381] = { instance = "Maisara Caverns", type = "single", damage = "physical", hasDamage = true }, -- Hooked Snare
        [1271623] = { instance = "Maisara Caverns", type = "aoe", damage = "magic", hasDamage = true }, -- Frost Nova
    }
    mergeTables(pveDebuffList, DNG_MaisaraCaverns_Debuffs)

    local DNG_NexusPointXenas_Debuffs = {
        [249081] = { instance = "Nexus-Point Xenas", type = "aoe", damage = "magic", hasDamage = true, damageInitial = 13209 }, -- Suppression Field
        [1247976] = { instance = "Nexus-Point Xenas", type = "single", damage = "magic" }, -- Lightscar Flare
        [1249815] = { instance = "Nexus-Point Xenas", type = "single", damage = "magic" }, -- Transference
        [1252062] = { instance = "Nexus-Point Xenas", type = "single", damage = "magic" }, -- Entropic Leech
        -- The source classification changed. This row originally specified
        -- { instance = "Nexus-Point Xenas", type = "aoe" }; the current dump files
        -- the SAME spellID under { instance = "Voidscar Arena", type = "single" }.
        -- The engine's data is authoritative, so its instance/type win. `damage` and
        -- `hasDamage` are OURS and are kept -- the new row carries no damage
        -- fields at all and dropping them would lose data for nothing.
        -- `type` is load-bearing (lists_catalog.lua:392, "AoE debuffs are gonna be
        -- used by Party Damage events"); `instance` is a GUI filter only, since
        -- every consumer keys on spellID.
        -- STILL OPEN: partyDamageList below holds 1252406 as "Nexus-Point Xenas"
        -- and the dump says nothing about it there, so it was left alone.
        [1252406] = { instance = "Voidscar Arena", type = "single", damage = "magic", hasDamage = true }, -- Dreadbellow
        [1252828] = { instance = "Nexus-Point Xenas", type = "single", damage = "magic" }, -- Void Gash
        [1252429] = { instance = "Nexus-Point Xenas", type = "single", damage = "magic", hasDamage = true }, -- Nullwark Blast
        [1255335] = { instance = "Nexus-Point Xenas", type = "single", damage = "magic", hasDamage = true, damageTick = 20338, damageTicks = 6 }, -- Searing Rend
        [1257105] = { instance = "Nexus-Point Xenas", type = "aoe", damage = "magic", hasDamage = true }, -- Erratic Zap
        [1257123] = { instance = "Nexus-Point Xenas", type = "single", damage = "magic", hasDamage = true }, -- Daze
        [1257509] = { instance = "Nexus-Point Xenas", type = "aoe", damage = "magic", hasDamage = true }, -- Corespark Detonation
        [1265334] = { instance = "Nexus-Point Xenas", type = "single", damage = "magic", hasDamage = true, stacks = true }, -- Corespark Surge
        [1271956] = { instance = "Nexus-Point Xenas", type = "single", damage = "magic", hasDamage = true, damageInitial = 50845 }, -- Mirrored Rend
        [1277557] = { instance = "Nexus-Point Xenas", type = "aoe", damage = "magic", hasDamage = true }, -- Burning Radiance
        [1281636] = { instance = "Nexus-Point Xenas", type = "aoe", damage = "magic" }, -- Creeping Void
        [1281657] = { instance = "Nexus-Point Xenas", type = "single", damage = "magic", hasDamage = true }, -- Blistering Smite
        [1282724] = { instance = "Nexus-Point Xenas", type = "aoe", damage = "magic" }, -- Dusk Frights
        [1282745] = { instance = "Nexus-Point Xenas", type = "single", damage = "magic" }, -- Null Sunder
    }
    mergeTables(pveDebuffList, DNG_NexusPointXenas_Debuffs)

    local DNG_PitofSaron_Debuffs = {
        [1258434] = { instance = "Pit of Saron", type = "single", damage = "magic" }, -- Curse of Torment
        [1258435] = { instance = "Pit of Saron", type = "single", damage = "physical", stacks = true }, -- Sunderstrike
        [1258437] = { instance = "Pit of Saron", type = "aoe", damage = "magic" }, -- Permeating Cold
        [1258445] = { instance = "Pit of Saron", type = "single", damage = "magic" }, -- Frostbane Slash
        [1258459] = { instance = "Pit of Saron", type = "single", damage = "magic", stacks = true }, -- Rotting Strikes
        [1258997] = { instance = "Pit of Saron", type = "single", damage = "physical", hasDamage = true }, -- Plungegrip
        [1262596] = { instance = "Pit of Saron", type = "single", damage = "magic" }, -- Scourgelord's Brand
        [1262930] = { instance = "Pit of Saron", type = "single", damage = "magic", stacks = true }, -- Rotting Strikes
        [1264186] = { instance = "Pit of Saron", type = "single", damage = "magic", hasDamage = true, damageInitial = 27965 }, -- Shadowbind
        [1276648] = { instance = "Pit of Saron", type = "aoe", damage = "magic" }, -- Bone Infusion
    }
    mergeTables(pveDebuffList, DNG_PitofSaron_Debuffs)

    local DNG_SeatoftheTriumvirate_Debuffs = {
        [246026] = { instance = "Seat of the Triumvirate", type = "aoe", damage = "magic", hasDamage = true, damageTick = 15254, damageTicks = 15 }, -- Void Bomb
        [248831] = { instance = "Seat of the Triumvirate", type = "aoe", damage = "magic", hasDamage = true, damageInitial = 101690 }, -- Dread Screech
        [1262506] = { instance = "Seat of the Triumvirate", type = "single", damage = "magic" }, -- Leeching Void
        [1262509] = { instance = "Seat of the Triumvirate", type = "aoe", damage = "magic" }, -- Chains of Subjugation
        [1262514] = { instance = "Seat of the Triumvirate", type = "single", damage = "physical", hasDamage = true, stacks = true }, -- Relentless Pursuit
        [1262519] = { instance = "Seat of the Triumvirate", type = "single", damage = "physical", hasDamage = true }, -- Backstab
        [1280330] = { instance = "Seat of the Triumvirate", type = "single", damage = "magic" }, -- Rift Essence
    }
    mergeTables(pveDebuffList, DNG_SeatoftheTriumvirate_Debuffs)

    local DNG_Skyreach_Debuffs = {
        [152953] = { instance = "Skyreach", type = "aoe", damage = "magic" }, -- Blinding Light
        [153757] = { instance = "Skyreach", type = "single", damage = "physical", hasDamage = true, damageInitial = 50845, isBleed = true }, -- Fan of Blades
        [1253446] = { instance = "Skyreach", type = "single", damage = "magic" }, -- Solar Flame
        [1253520] = { instance = "Skyreach", type = "single", damage = "magic", hasDamage = true, damageTick = 30507, damageTicks = 4 }, -- Burning Claws
        [1253543] = { instance = "Skyreach", type = "aoe", damage = "magic", hasDamage = true, damageTick = 25423, damageTicks = 5 }, -- Scorching Ray
        [1254475] = { instance = "Skyreach", type = "single", damage = "physical", hasDamage = true, isBleed = true }, -- Blade Rush
        [1254672] = { instance = "Skyreach", type = "single", damage = "magic", hasDamage = true, stacks = true }, -- Fiery Talon
    }
    mergeTables(pveDebuffList, DNG_Skyreach_Debuffs)

    local DNG_WindrunnerSpire_Debuffs = {
        [466559] = { instance = "Windrunner Spire", type = "aoe", damage = "magic", hasDamage = true, damageTick = 25423, damageTicks = 6 }, -- Flaming Updraft
        [472054] = { instance = "Windrunner Spire", type = "aoe", damage = "physical", hasDamage = true, damageInitial = 76268 }, -- Reckless Leap
        [472662] = { instance = "Windrunner Spire", type = "single", damage = "physical", hasDamage = true, damageInitial = 330493 }, -- Tempest Slash
        [473795] = { instance = "Windrunner Spire", type = "single", damage = "magic", stacks = true }, -- Poison Blades
        [1216042] = { instance = "Windrunner Spire", type = "aoe", damage = "magic", hasDamage = true, damageInitial = 45761, stacks = true }, -- Squall Leap
        [1216133] = { instance = "Windrunner Spire", type = "single", damage = "physical", stacks = true }, -- Shear Armor
        [1216298] = { instance = "Windrunner Spire", type = "aoe", damage = "magic" }, -- Soul Torment
        [1216462] = { instance = "Windrunner Spire", type = "single", damage = "physical", stacks = true }, -- Precise Cut
        [1216825] = { instance = "Windrunner Spire", type = "single", damage = "magic", hasDamage = true }, -- Poison Spray
        [1216963] = { instance = "Windrunner Spire", type = "aoe", damage = "magic", hasDamage = true }, -- Spore Dispersal
        [1216985] = { instance = "Windrunner Spire", type = "single", damage = "physical", hasDamage = true, isBleed = true }, -- Puncturing Bite
        [1253834] = { instance = "Windrunner Spire", type = "single", damage = "magic" }, -- Curse of Darkness
        [1253739] = { instance = "Windrunner Spire", type = "single", damage = "physical", isBleed = true }, -- Shred Flesh
        [1253979] = { instance = "Windrunner Spire", type = "aoe", damage = "magic", hasDamage = true, damageInitial = 45761 }, -- Gust Shot
    }
    mergeTables(pveDebuffList, DNG_WindrunnerSpire_Debuffs)
end

do
    local DNG_AlgetharAcademy_PartyDamage = {
        [376448] = { instance = "Algeth'ar Academy", damage = "magic", hasDamage = true, damageInitial = 127113 }, -- Firestorm
        [377004] = { instance = "Algeth'ar Academy", damage = "magic", hasDamage = true, damageInitial = 61014, damageTick = 20338, damageTicks = 8, duration = 8 }, -- Deafening Screech
        [377389] = { instance = "Algeth'ar Academy", damage = "physical", hasDamage = true, damageInitial = 76268 }, -- Raging Screech
        [386173] = { instance = "Algeth'ar Academy", damage = "magic", hasDamage = true, damageTick = 25423, damageTicks = 4, duration = 4 }, -- Mana Bombs
        [387691] = { instance = "Algeth'ar Academy", damage = "magic", hasDamage = true, damageInitial = 61175 }, -- Arcane Orbs
        [388537] = { instance = "Algeth'ar Academy", damage = "magic", hasDamage = true, damageInitial = 81352, duration = 3 }, -- Arcane Fissure
        [388863] = { instance = "Algeth'ar Academy", damage = "magic", hasDamage = true, damageTick = 17796, damageTicks = 6, duration = 6 }, -- Mana Void
        [388923] = { instance = "Algeth'ar Academy", damage = "magic", hasDamage = true, damageInitial = 81352 }, -- Burst Forth
        [389011] = { instance = "Algeth'ar Academy", damage = "magic", hasDamage = true, damageTick = 15254 }, -- Overwhelming Power
        [439488] = { instance = "Algeth'ar Academy", damage = "magic", hasDamage = true, damageInitial = 50845 }, -- Unleash Energy
        [1270356] = { instance = "Algeth'ar Academy", damage = "magic", hasDamage = true, damageInitial = 91521 }, -- Arcane Smash
        [1276752] = { instance = "Algeth'ar Academy", damage = "magic", hasDamage = true, damageInitial = 101690 }, -- Ruinous Winds
    }
    mergeTables(partyDamageList, DNG_AlgetharAcademy_PartyDamage)
end

do
    local DNG_MagistersTerrace_PartyDamage = {
        [473258] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true, damageInitial = 91521 }, -- Crowd Dispersal
        [474345] = { instance = "Magister's Terrace", damage = "magic", hasDamage = false }, -- Refueling Protocol
        [1282055] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true, damageTick = 45761, damageTicks = 5, duration = 15 }, -- Ethereal Shackles
        [1214081] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true, damageInitial = 76268 }, -- Arcane Expulsion
        [1243602] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true, duration = 40, associatedDebuff = 1215157 }, -- Unstable Void Essence
        [1215893] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true, damageTick = 15246, damageTicks = 16, duration = 16, associatedDebuff = 1215897 }, -- Devouring Entropy
        [1215897] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true }, -- Devouring Entropy
        [1223961] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true, damageInitial = 50845, damageTick = 25423, damageTicks = 4, duration = 4 }, -- Cosmic Sting
        [1224129] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true, damageTick = 20338, damageTicks = 8, duration = 8 }, -- Astral Grasp
        [1224299] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true, damageTick = 20338, damageTicks = 8, duration = 8 }, -- Astral Grasp
        [1225193] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true, damageInitial = 76268 }, -- Wave of Silence
        [1225787] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true, damageInitial = 30508, damageTick = 25423, associatedDebuff = 1225792 }, -- Runic Mark
        [1225792] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true }, -- Runic Mark
        [1244907] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true, damageInitial = 35592, damageTick = 20338, damageTicks = 10, duration = 10 }, -- Runic Glaive
        [1244985] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true, damageInitial = 20338 }, -- Arcane Volley
        [1246446] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true, damageInitial = 50845 }, -- Null Reaction
        [1254336] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true, damageTick = 15254, damageTicks = 10, duration = 10 }, -- Ignition
        [1254595] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true, damageInitial = 10169 }, -- Energy Release
        [1264951] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true, damageInitial = 7627 }, -- Void Eruption
        [1265977] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true, damageInitial = 50845, duration = 6 }, -- Consuming Shadows
        [1279992] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true, damageInitial = 30507 }, -- Blink
        [1283904] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true, damageInitial = 91522 }, -- Cosmic Sting
    }
    mergeTables(partyDamageList, DNG_MagistersTerrace_PartyDamage)
end

do
    local DNG_MaisaraCaverns_PartyDamage = {
        [1246666] = { instance = "Maisara Caverns", damage = "magic", hasDamage = true, damageTick = 12711, damageTicks = 30, duration = 30 }, -- Infected Pinions
        [1248863] = { instance = "Maisara Caverns", damage = "magic", hasDamage = true, damageTick = 54913, damageTicks = 1, duration = 6 }, -- Deathgorged Vessel
        [1250708] = { instance = "Maisara Caverns", damage = "magic", hasDamage = true, damageTick = 22880, damageTicks = 30, duration = 60 }, -- Necrotic Convergence
        [1251204] = { instance = "Maisara Caverns", damage = "magic", hasDamage = false, duration = 3 }, -- Wrest Phantoms
        [1252777] = { instance = "Maisara Caverns", damage = "magic", hasDamage = true, damageTick = 10169, damageTicks = 8, duration = 8 }, -- Soulbind
        [1252676] = { instance = "Maisara Caverns", damage = "magic", hasDamage = true, damageInitial = 101690 }, -- Crush Souls
        [1253788] = { instance = "Maisara Caverns", damage = "magic", hasDamage = false }, -- Soulrending Roar
        [1256047] = { instance = "Maisara Caverns", damage = "physical", hasDamage = true }, -- Deafening Roar
        [1257088] = { instance = "Maisara Caverns", damage = "magic", hasDamage = true, damageInitial = 25423 }, -- Necrotic Wave
        [1258481] = { instance = "Maisara Caverns", damage = "magic", hasDamage = true }, -- Searing Presence
        [1259270] = { instance = "Maisara Caverns", damage = "magic", hasDamage = true, damageInitial = 17796 }, -- Spectral Strikes
        [1259882] = { instance = "Maisara Caverns", damage = "magic", hasDamage = true, damageInitial = 50845 }, -- Ritual Drums
        [1259887] = { instance = "Maisara Caverns", damage = "magic", hasDamage = true, damageInitial = 50845 }, -- Ritual Drums
        [1264987] = { instance = "Maisara Caverns", damage = "magic", hasDamage = true, damageTick = 13982 }, -- Withering Miasma
        [1270079] = { instance = "Maisara Caverns", damage = "magic", hasDamage = true }, -- Grim Ward
    }
    mergeTables(partyDamageList, DNG_MaisaraCaverns_PartyDamage)
end

do
    local DNG_NexusPointXenas_PartyDamage = {
        [1247976] = { instance = "Nexus-Point Xenas", damage = "magic", hasDamage = true, damageTick = 35592, damageTicks = 18, duration = 18 }, -- Lightscar Flare
        [1249014] = { instance = "Nexus-Point Xenas", damage = "magic", hasDamage = true, damageInitial = 61014, damageTick = 20338, damageTicks = 8, duration = 8 }, -- Eclipsing Step
        [1249801] = { instance = "Nexus-Point Xenas", damage = "magic", hasDamage = true, duration = 7.5 }, -- Arcing Mana
        [1252076] = { instance = "Nexus-Point Xenas", damage = "magic", hasDamage = true, duration = 9 }, -- Dark Beckoning
        [1252406] = { instance = "Nexus-Point Xenas", damage = "magic", hasDamage = true }, -- Dreadbellow
        [1252883] = { instance = "Nexus-Point Xenas", damage = "magic", hasDamage = true, damageInitial = 76228 }, -- Devour the Unworthy
        [1253848] = { instance = "Nexus-Point Xenas", damage = "magic", hasDamage = true, damageInitial = 61014, damageTick = 20338, damageTicks = 6, duration = 6 }, -- Brilliant Dispersion
        [1253855] = { instance = "Nexus-Point Xenas", damage = "magic", hasDamage = true, damageInitial = 61014, damageTick = 20338, damageTicks = 6, duration = 6 }, -- Brilliant Dispersion
        [1257126] = { instance = "Nexus-Point Xenas", damage = "magic", hasDamage = true }, -- Mana Battery
        [1257509] = { instance = "Nexus-Point Xenas", damage = "magic", hasDamage = true, damageInitial = 127113 }, -- Corespark Detonation
        [1257512] = { instance = "Nexus-Point Xenas", damage = "magic", hasDamage = true, damageInitial = 127113 }, -- Corespark Detonation
        [1257595] = { instance = "Nexus-Point Xenas", damage = "magic", hasDamage = true, damageTick = 35592 }, -- Divine Guile
        [1271511] = { instance = "Nexus-Point Xenas", damage = "magic", hasDamage = true, damageInitial = 76268 }, -- Core Exposure
        [1277557] = { instance = "Nexus-Point Xenas", damage = "magic", hasDamage = true }, -- Burning Radiance
        [1281636] = { instance = "Nexus-Point Xenas", damage = "magic", hasDamage = true }, -- Creeping Void
    }
    mergeTables(partyDamageList, DNG_NexusPointXenas_PartyDamage)
end

do
    local DNG_PitofSaron_PartyDamage = {
        [1258437] = { instance = "Pit of Saron", damage = "magic", hasDamage = true, damageTick = 24151, damageTicks = 15, duration = 15 }, -- Permeating Cold
        [1258798] = { instance = "Pit of Saron", damage = "magic", hasDamage = true, damageTick = 22880 }, -- Dread Pulse
        [1259188] = { instance = "Pit of Saron", damage = "magic", hasDamage = true, damageInitial = 76268 }, -- Cryoburst
        [1259226] = { instance = "Pit of Saron", damage = "magic", hasDamage = true, damageTick = 20338, damageTicks = 8, duration = 12 }, -- Focused Guard
        [1261806] = { instance = "Pit of Saron", damage = "magic", hasDamage = true, damageTick = 19067 }, -- Siphoning Chill
        [1261847] = { instance = "Pit of Saron", damage = "physical", hasDamage = true, damageInitial = 63556 }, -- Cryostomp
        [1262029] = { instance = "Pit of Saron" }, -- Glacial Overload
        [1262745] = { instance = "Pit of Saron", damage = "magic", hasDamage = true, damageInitial = 61014 }, -- Rime Blast
        [1262997] = { instance = "Pit of Saron", damage = "magic", hasDamage = true, damageTick = 31778 }, -- Festering Pulse
        [1263406] = { instance = "Pit of Saron" }, -- Army of the Dead
        [1264027] = { instance = "Pit of Saron", damage = "magic", hasDamage = true, damageInitial = 40676, damageTick = 10169, damageTicks = 12, duration = 12 }, -- Shade Shift
        [1264336] = { instance = "Pit of Saron", damage = "magic", hasDamage = true, damageInitial = 61014 }, -- Plague Expulsion
        [1271479] = { instance = "Pit of Saron", damage = "magic", hasDamage = true, damageInitial = 127113 }, -- Netherburst
        [1276648] = { instance = "Pit of Saron", damage = "magic", hasDamage = true, damageInitial = 40676, damageTick = 15254, damageTicks = 8, duration = 8 }, -- Bone Infusion
    }
    mergeTables(partyDamageList, DNG_PitofSaron_PartyDamage)
end

do
    local DNG_SeatoftheTriumvirate_PartyDamage = {
        [248831] = { instance = "Seat of the Triumvirate", damage = "magic", hasDamage = true, damageInitial = 101690 }, -- Dread Screech
        [1262429] = { instance = "Seat of the Triumvirate", damage = "magic", hasDamage = true, damageInitial = 71183, damageTick = 20338, damageTicks = 8, duration = 8 }, -- Eruption
        [1262509] = { instance = "Seat of the Triumvirate", damage = "magic", hasDamage = true, damageTick = 30507, damageTicks = 4, duration = 6 }, -- Chains of Subjugation
        [1262522] = { instance = "Seat of the Triumvirate", damage = "magic", hasDamage = true, damageTick = 15254 }, -- Pulsing Void
        [1262526] = { instance = "Seat of the Triumvirate", damage = "magic", hasDamage = true, damageTick = 15254 }, -- Abyssal Enhancement
        [1263297] = { instance = "Seat of the Triumvirate", damage = "magic", hasDamage = true, damageInitial = 101690, delay = 5 }, -- Crashing Void
        [1263304] = { instance = "Seat of the Triumvirate", damage = "magic", hasDamage = true, damageInitial = 101690, delay = 5 }, -- Crashing Void
        [1263399] = { instance = "Seat of the Triumvirate", damage = "magic", hasDamage = true, damageInitial = 61014, damageTick = 20338, damageTicks = 6, duration = 6 }, -- Oozing Slam
        [1263523] = { instance = "Seat of the Triumvirate", damage = "magic", hasDamage = true, damageInitial = 50845, damageTick = 35592, damageTicks = 4, duration = 8 }, -- Overload
        [1263529] = { instance = "Seat of the Triumvirate", damage = "magic", hasDamage = true, damageTick = 45761, damageTicks = 5, duration = 10 }, -- Collapsing Void
        [1263538] = { instance = "Seat of the Triumvirate", damage = "magic", hasDamage = true, duration = 10 }, -- Umbral Tentacles
        [1263542] = { instance = "Seat of the Triumvirate", damage = "magic", hasDamage = true, damageTick = 30507, damageTicks = 5, duration = 5 }, -- Mass Void Infusion
        [1264464] = { instance = "Seat of the Triumvirate", damage = "magic", hasDamage = false }, -- Stabilize
        [1264569] = { instance = "Seat of the Triumvirate", damage = "magic", hasDamage = true, damageInitial = 188127, duration = 20 }, -- Rift Tear
        [1265421] = { instance = "Seat of the Triumvirate", damage = "magic", hasDamage = true, damageInitial = 50845 }, -- Dirge of Despair
        [1265426] = { instance = "Seat of the Triumvirate", damage = "physical", hasDamage = true, damageInitial = 61014 }, -- Discordant Beam
        [1265464] = { instance = "Seat of the Triumvirate", damage = "physical", hasDamage = true, damageInitial = 61014 }, -- Discordant Beam
        [1266001] = { instance = "Seat of the Triumvirate", damage = "magic", hasDamage = true, damageInitial = 91521 }, -- Backlash
        [1269469] = { instance = "Seat of the Triumvirate", damage = "magic", hasDamage = true, damageInitial = 10169 }, -- Rupture
        [1280067] = { instance = "Seat of the Triumvirate", damage = "magic", hasDamage = true, damageInitial = 25423 }, -- Phase Dash
    }
    mergeTables(partyDamageList, DNG_SeatoftheTriumvirate_PartyDamage)
end

do
    local DNG_Skyreach_PartyDamage = {
        [153757] = { instance = "Skyreach", damage = "physical", hasDamage = true, damageInitial = 50845, damageTick = 30507, damageTicks = 3, duration = 6, isBleed = true }, -- Fan of Blades
        [153898] = { instance = "Skyreach", damage = "physical", hasDamage = true, damageInitial = 177958 }, -- Screech
        [154135] = { instance = "Skyreach", damage = "magic", hasDamage = true, damageInitial = 86437 }, -- Supernova
        [154162] = { instance = "Skyreach", damage = "magic", hasDamage = true, damageTick = 20338, damageTicks = 10, duration = 10 }, -- Energize
        [1255744] = { instance = "Skyreach", damage = "magic", hasDamage = true }, -- Energize
        [156384] = { instance = "Skyreach", damage = "magic", hasDamage = true }, -- Energize
        [1252690] = { instance = "Skyreach", damage = "magic", hasDamage = true, damageInitial = 71183 }, -- Gale Surge
        [1253510] = { instance = "Skyreach", damage = "magic", hasDamage = true, damageInitial = 76268 }, -- Sunbreak
        [1253538] = { instance = "Skyreach", damage = "magic", hasDamage = true, damageInitial = 50845, damageTick = 25423, damageTicks = 5, duration = 5, associatedDebuff = 1253543 }, -- Scorching Ray
        [1253543] = { instance = "Skyreach", damage = "magic", hasDamage = true, damageInitial = 50845, damageTick = 25423, damageTicks = 5, duration = 5 }, -- Scorching Ray
        [1254329] = { instance = "Skyreach", damage = "magic", hasDamage = true, damageInitial = 40676 }, -- Solar Orb
        [1254460] = { instance = "Skyreach", damage = "physical", hasDamage = true, damageInitial = 61014, duration = 6, associatedDebuff = 1254475 }, -- Blade Rush
        [1254566] = { instance = "Skyreach", damage = "magic", hasDamage = true, damageTick = 50846, damageTicks = 1, duration = 1 }, -- Dire Screech
        [1254666] = { instance = "Skyreach", damage = "magic", hasDamage = true, damageInitial = 40676 }, -- Ricocheting Chakram
        [1254678] = { instance = "Skyreach", damage = "magic", hasDamage = true, damageInitial = 15254 }, -- Wrathful Wind
        [1255377] = { instance = "Skyreach", damage = "magic", hasDamage = true, damageInitial = 91521 }, -- Repel
        [1273356] = { instance = "Skyreach", damage = "magic", hasDamage = true, damageTick = 10169 }, -- Solar Barrier
        [1279002] = { instance = "Skyreach", damage = "magic", hasDamage = true, damageInitial = 35592, damageTick = 10169, damageTicks = 20, duration = 20 }, -- Blast Wave
    }
    mergeTables(partyDamageList, DNG_Skyreach_PartyDamage)
end

do
    local DNG_WindrunnerSpire_PartyDamage = {
        [465904] = { instance = "Windrunner Spire", damage = "magic", hasDamage = true, damageTick = 20338, damageTicks = 16, duration = 16 }, -- Burning Gale
        [466556] = { instance = "Windrunner Spire", damage = "magic", hasDamage = true, damageTick = 25423, damageTicks = 6, duration = 6, associatedDebuff = 466559 }, -- Flaming Updraft
        [466559] = { instance = "Windrunner Spire", damage = "magic", hasDamage = true, damageTick = 25423, damageTicks = 6, duration = 6 }, -- Flaming Updraft
        [467040] = { instance = "Windrunner Spire", damage = "magic", hasDamage = true, damageInitial = 127113 }, -- Burning Gale
        [468429] = { instance = "Windrunner Spire", damage = "magic", hasDamage = true, damageInitial = 203380 }, -- Bullseye Windblast
        [471643] = { instance = "Windrunner Spire", damage = "physical", hasDamage = true }, -- Interrupting Screech
        [472043] = { instance = "Windrunner Spire", damage = "physical", hasDamage = true, damageInitial = 88979 }, -- Rallying Bellow
        [472556] = { instance = "Windrunner Spire", damage = "magic", hasDamage = true, damageInitial = 127113 }, -- Arrow Rain
        [472736] = { instance = "Windrunner Spire", damage = "magic", hasDamage = true, damageTick = 25423 }, -- Debilitating Shriek
        [472745] = { instance = "Windrunner Spire", damage = "magic", hasDamage = true, damageInitial = 61014 }, -- Splattering Spew
        [473663] = { instance = "Windrunner Spire", damage = "magic", hasDamage = true, duration = 16 }, -- Pulsing Shriek
        [473776] = { instance = "Windrunner Spire", damage = "magic", hasDamage = true, duration = 8, delay = 8 }, -- Fetid Spew
        [1216042] = { instance = "Windrunner Spire", damage = "magic", hasDamage = true, damageInitial = 45761 }, -- Squall Leap
        [1216250] = { instance = "Windrunner Spire", damage = "magic", hasDamage = true }, -- Arcane Salvo
        [1216298] = { instance = "Windrunner Spire", damage = "magic", hasDamage = true }, -- Soul Torment
        [1216592] = { instance = "Windrunner Spire", damage = "magic", hasDamage = true }, -- Chain Lightning
        [1216963] = { instance = "Windrunner Spire", damage = "magic", hasDamage = true }, -- Spore Dispersal
        [1217010] = { instance = "Windrunner Spire", damage = "magic", hasDamage = true }, -- Ferocious Pounce
        [1253979] = { instance = "Windrunner Spire", damage = "magic", hasDamage = true, damageInitial = 45761, damageTick = 13982, damageTicks = 8, duration = 8 }, -- Gust Shot
        [1253986] = { instance = "Windrunner Spire", damage = "magic", hasDamage = true, damageInitial = 45761, damageTick = 13982, damageTicks = 8, duration = 8 }, -- Gust Shot
        [1270618] = { instance = "Windrunner Spire", damage = "magic", hasDamage = true }, -- Flame Nova
    }
    mergeTables(partyDamageList, DNG_WindrunnerSpire_PartyDamage)
end

do
    local DNG_TheVoidspire_PartyDamage = {
        [1249262] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageInitial = 555562 }, -- Umbral Collapse
        [1249251] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageInitial = 143747 }, -- Dark Upheaval
        [1251361] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageInitial = 291378 }, -- Shadow's Advance
        [1258883] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageInitial = 350466 }, -- Void Fall
        [1254199] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageInitial = 271953 }, -- Parasite Expulsion
        [1250686] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageInitial = 46621, damageTick = 27972, damageTicks = 26, duration = 26 }, -- Twisting Obscurity
        [1246175] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageTick = 77701, damageTicks = 20, duration = 20 }, -- Entropic Unraveling
        [1249748] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageInitial = 466206, damageTick = 42736, damageTicks = 25, duration = 25 }, -- Midnight Flames
        [1260052] = { instance = "The Voidspire", damage = "physical", hasDamage = true, damageInitial = 349654 }, -- Primordial Roar
        [1246749] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageInitial = 231160 }, -- Sacred Toll
        [1248710] = { instance = "The Voidspire", damage = "magic", hasDamage = false }, -- Tyr's Wrath
        [1255738] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageTick = 40793, damageTicks = 15, duration = 15 }, -- Searing Radiance
        [1233865] = { instance = "The Voidspire", damage = "magic", hasDamage = false }, -- Null Corona
        -- Imperator Averzian
        [1249266] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageInitial = 555562 }, -- Umbral Collapse
        [1249265] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageInitial = 555562 }, -- Umbral Collapse
        [1260203] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageInitial = 555562 }, -- Umbral Collapse
        [1259903] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageInitial = 143747 }, -- Dark Upheaval
        -- Vorasis
        [1257629] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageTick = 69930, damageTicks = 15, duration = 15 }, -- Void Breath
        [1259186] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageInitial = 97126 }, -- Blisterburst
        [1241686] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageInitial = 271953 }, -- Shadowclaw Slam 1
        [1244097] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageInitial = 271953 }, -- Shadowclaw Slam 2
        [1241768] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageInitial = 271953 }, -- Shadowclaw Slam 3
        [1241769] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageInitial = 271953 }, -- Shadowclaw Slam 4
        -- Salhadaar
        [1254081] = { instance = "The Voidspire", damage = "magic", hasDamage = false }, -- Fractured Projection
        -- Vaelgor & Ezzorak
        [1244917] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageInitial = 267097 }, -- Void Howl
        [1245391] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageInitial = 242815 }, -- Gloom
        [1248847] = { instance = "The Voidspire", damage = "magic", hasDamage = false }, -- Radiant Barrier
        -- Vanguard of the Void
        [1248674] = { instance = "The Voidspire", damage = "magic", hasDamage = false }, -- Sacred Shield
        -- Alleria / Cosmos
        [1232467] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageTick = 72845, damageTicks = 8, duration = 8 }, -- Grasp of Emptiness
        [1233819] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageInitial = 52448 }, -- Void Expulsion
        [1239080] = { instance = "The Voidspire", damage = "magic", hasDamage = false }, -- Aspect of the End
        -- Belo'ren
        [1242515] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageTick = 135977, damageTicks = 4, duration = 6 }, -- Voidlight Convergence
        -- L'ura
        [1267049] = { instance = "The Voidspire", damage = "magic", hasDamage = true, damageInitial = 155402 }, -- Heaven's Lance
    }
    mergeTables(partyDamageList, DNG_TheVoidspire_PartyDamage)
end

do
    local DNG_MarchOnQuelDanas_PartyDamage = {
        [1241282] = { instance = "March on Quel'Danas", damage = "magic", hasDamage = true }, -- Embers of Del'ren
        [1244344] = { instance = "March on Quel'Danas", damage = "magic", hasDamage = true }, -- Eternal Burns
        [1281194] = { instance = "March on Quel'Danas", damage = "magic", hasDamage = true, damageInitial = 233103 }, -- Dark Meltdown
        [1266897] = { instance = "March on Quel'Danas", damage = "magic", hasDamage = true, damageTick = 23310, damageTicks = 20, duration = 20 }, -- Light Siphon
    }
    mergeTables(partyDamageList, DNG_MarchOnQuelDanas_PartyDamage)
end

do
    local DNG_TheDreamrift_PartyDamage = {
        [1262289] = { instance = "The Dreamrift", damage = "magic", hasDamage = true, damageInitial = 310803 }, -- Alndust Upheaval (1554019 Nature split ~5-way)
        [1258610] = { instance = "The Dreamrift", damage = "magic", hasDamage = true, damageInitial = 213678 }, -- Rift Emergence
        [1246653] = { instance = "The Dreamrift", damage = "magic", hasDamage = true, damageTick = 32168, damageTicks = 20, duration = 20 }, -- Caustic Phlegm (S1)
        [1246621] = { instance = "The Dreamrift", damage = "magic", hasDamage = true, damageTick = 32168, damageTicks = 20, duration = 20 }, -- Caustic Phlegm (S2)
    }
    mergeTables(partyDamageList, DNG_TheDreamrift_PartyDamage)
end

do
    local DNG_AlgetharAcademy_TankBusters = {
        [376997] = { instance = "Algeth'ar Academy", damage = "physical", hasDamage = true, damageInitial = 228803 }, -- Savage Peck
        [377344] = { instance = "Algeth'ar Academy", damage = "physical", hasDamage = true, damageTick = 10169, damageTicks = 4, duration = 6, isBleed = true, instant = true }, -- Peck
        [377389] = { instance = "Algeth'ar Academy", damage = "physical", hasDamage = true, damageInitial = 76268 }, -- Raging Screech
        [377991] = { instance = "Algeth'ar Academy", damage = "magic", hasDamage = true, damageInitial = 127113 }, -- Storm Slash
        [385958] = { instance = "Algeth'ar Academy", damage = "magic", hasDamage = true, damageInitial = 228901 }, -- Arcane Expulsion
        [388544] = { instance = "Algeth'ar Academy", damage = "physical", hasDamage = true, damageInitial = 244246 }, -- Barkbreaker
        [388841] = { instance = "Algeth'ar Academy", damage = "magic", instant = true }, -- Spellbound Weapon
        [389033] = { instance = "Algeth'ar Academy", damage = "magic", instant = true }, -- Lasher Toxin
        [390938] = { instance = "Algeth'ar Academy", damage = "physical", instant = true }, -- Agitation
        [1282244] = { instance = "Algeth'ar Academy", damage = "physical", hasDamage = true, damageInitial = 203380, damageTick = 25423, damageTicks = 8, duration = 8, isBleed = true }, -- Vile Bite
        [1282251] = { instance = "Algeth'ar Academy", damage = "magic", hasDamage = true, damageInitial = 152535, associatedDebuff = 389011 }, -- Astral Blast
    }
    mergeTables(tankBusterList, DNG_AlgetharAcademy_TankBusters)

    local DNG_MagistersTerrace_TankBusters = {
        [474496] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true, damageInitial = 152535 }, -- Repulsing Slam
        [1248689] = { instance = "Magister's Terrace", damage = "magic", instant = true }, -- Hastening Ward
        [1252909] = { instance = "Magister's Terrace", damage = "magic", instant = true }, -- Arcane Blade
        [1255434] = { instance = "Magister's Terrace", damage = "magic", instant = true }, -- Void Gash
        [1264687] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true, damageInitial = 101690 }, -- Devouring Strike
        [1271066] = { instance = "Magister's Terrace", damage = "physical", hasDamage = true, instant = true }, -- Entropy Blast
        [1280113] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true, damageInitial = 177958 }, -- Hulking Fragment
        [1282055] = { instance = "Magister's Terrace", damage = "magic", hasDamage = true, damageTick = 45761, damageTicks = 5, duration = 15 }, -- Ethereal Shackles
    }
    mergeTables(tankBusterList, DNG_MagistersTerrace_TankBusters)

    local DNG_MaisaraCaverns_TankBusters = {
        [1251023] = { instance = "Maisara Caverns", damage = "physical_magic", hasDamage = true, damageInitial = 495740, duration = 4.5 }, -- Spiritbreaker
        [1251554] = { instance = "Maisara Caverns", damage = "magic", hasDamage = true, damageTick = 50845, damageTicks = 4, duration = 4 }, -- Drain Soul
        [1255765] = { instance = "Maisara Caverns", damage = "physical", instant = true }, -- Blood Frenzy
        [1256059] = { instance = "Maisara Caverns", damage = "physical", hasDamage = true, isBleed = true }, -- Rending Gore
        [1256561] = { instance = "Maisara Caverns", damage = "physical", hasDamage = true, damageInitial = 63556, instant = true }, -- Crunch Armor
        [1256584] = { instance = "Maisara Caverns", damage = "magic", instant = true }, -- Diseased Claws
        [1257920] = { instance = "Maisara Caverns", damage = "physical", hasDamage = true, damageInitial = 101690, instant = true }, -- Dread Slash
        [1259182] = { instance = "Maisara Caverns", damage = "physical", hasDamage = true, damageInitial = 76268 }, -- Piercing Screech
        [1259631] = { instance = "Maisara Caverns", damage = "physical", hasDamage = true, damageInitial = 254225 }, -- Staggering Blow
        [1260643] = { instance = "Maisara Caverns", damage = "magic", hasDamage = true, damageTick = 20338, damageTicks = 10, duration = 5 }, -- Barrage
        [1264327] = { instance = "Maisara Caverns", damage = "magic", hasDamage = true, damageInitial = 127113 }, -- Shadowfrost Blast
        [1266480] = { instance = "Maisara Caverns", damage = "physical", hasDamage = true, damageInitial = 305070, duration = 10, associatedDebuff = 1266488 }, -- Flanking Spear
    }
    mergeTables(tankBusterList, DNG_MaisaraCaverns_TankBusters)

    local DNG_NexusPointXenas_TankBusters = {
        [1247937] = { instance = "Nexus-Point Xenas", damage = "magic", hasDamage = true, damageInitial = 76268, duration = 10, associatedDebuff = 1252828 }, -- Umbral Lash
        [1250553] = { instance = "Nexus-Point Xenas", damage = "magic", hasDamage = true, damageInitial = 50845, instant = true }, -- Arcane Zap (Kasreth)
        [1252417] = { instance = "Nexus-Point Xenas", damage = "magic", hasDamage = true, duration = 12, associatedDebuff = 1252429 }, -- Nullwark Blast
        [1252436] = { instance = "Nexus-Point Xenas", damage = "magic", hasDamage = true, duration = 8 }, -- Void Lash
        [1253950] = { instance = "Nexus-Point Xenas", damage = "physical_magic", hasDamage = true, damageInitial = 254226, duration = 6, associatedDebuff = 1255335 }, -- Searing Rend (Lothraxion)
        [1257701] = { instance = "Nexus-Point Xenas", damage = "physical_magic", hasDamage = true, duration = 6, associatedDebuff = 1255335 }, -- Searing Rend (Lingering Image)
        [1277451] = { instance = "Nexus-Point Xenas", damage = "magic", instant = true }, -- Arcane Zap (Arcanist)
        [1282745] = { instance = "Nexus-Point Xenas", damage = "magic", instant = true }, -- Null Sunder
    }
    mergeTables(tankBusterList, DNG_NexusPointXenas_TankBusters)

    local DNG_PitofSaron_TankBusters = {
        [1258432] = { instance = "Pit of Saron", damage = "magic", instant = true }, -- Tormenting Blade
        [1258435] = { instance = "Pit of Saron", damage = "physical", hasDamage = true, instant = true }, -- Sunderstrike
        [1258439] = { instance = "Pit of Saron", damage = "physical_magic", hasDamage = true, duration = 8, associatedDebuff = 1258445, damageInitial = 279648}, -- Frostbane Slash
        [1258458] = { instance = "Pit of Saron", damage = "magic", instant = true }, -- Rotting Strikes (Ghoul)
        [1261546] = { instance = "Pit of Saron", damage = "physical", hasDamage = true, damageInitial = 355915 }, -- Orebreaker
        [1262582] = { instance = "Pit of Saron", damage = "physical", hasDamage = true, duration = 6, associatedDebuff = 1262596 }, -- Scourgelord's Brand
        [1262929] = { instance = "Pit of Saron", damage = "magic", instant = true }, -- Rotting Strikes (Rotling)
        [1264287] = { instance = "Pit of Saron", damage = "physical", hasDamage = true, damageInitial = 279648 }, -- Blight Smash
        [1271004] = { instance = "Pit of Saron", damage = "magic", instant = true }, -- Icy Strikes
        [1271074] = { instance = "Pit of Saron", damage = "magic", hasDamage = true, damageInitial = 188127 }, -- Icy Blast
    }
    mergeTables(tankBusterList, DNG_PitofSaron_TankBusters)

    local DNG_SeatoftheTriumvirate_TankBusters = {
        [244750] = { instance = "Seat of the Triumvirate", damage = "magic", hasDamage = true, damageInitial = 177958 }, -- Mind Blast
        [1262514] = { instance = "Seat of the Triumvirate", damage = "physical", hasDamage = true, damageInitial = 76268, damageTick = 76268, damageTicks = 1, duration = 4, instant = true, isBleed = true }, -- Relentless Pursuit
        [1262526] = { instance = "Seat of the Triumvirate", damage = "magic", hasDamage = true, damageInitial = 15254 }, -- Abyssal Enhancement
        [1263440] = { instance = "Seat of the Triumvirate", damage = "physical_magic", hasDamage = true, damageInitial = 432183, duration = 1.5 }, -- Void Slash
        [1264036] = { instance = "Seat of the Triumvirate", damage = "physical", instant = true }, -- Battle Rage
        [1266449] = { instance = "Seat of the Triumvirate", damage = "magic", instant = true }, -- Rending Void
        [1267207] = { instance = "Seat of the Triumvirate", damage = "magic", hasDamage = true, damageInitial = 152535, instant = true }, -- Abyssal Lance
        [1280326] = { instance = "Seat of the Triumvirate", damage = "magic", hasDamage = true, damageInitial = 111859 }, -- Void Bash
    }
    mergeTables(tankBusterList, DNG_SeatoftheTriumvirate_TankBusters)

    local DNG_Skyreach_TankBusters = {
        [154396] = { instance = "Skyreach", damage = "magic", hasDamage = true, damageInitial = 228803 }, -- Solar Blast
        [1253519] = { instance = "Skyreach", damage = "physical_magic", hasDamage = true, damageInitial = 279648, duration = 8, associatedDebuff = 1253520 }, -- Burning Claws
        [1254380] = { instance = "Skyreach", damage = "magic", hasDamage = true, damageInitial = 152535 }, -- Shear
        [1254670] = { instance = "Skyreach", damage = "magic", instant = true }, -- Rushing Winds
        [1254672] = { instance = "Skyreach", damage = "magic", instant = true }, -- Fiery Talon
        [1254677] = { instance = "Skyreach", damage = "magic", instant = true }, -- Wind Claws
        [1254678] = { instance = "Skyreach", damage = "magic", instant = true }, -- Wrathful Wind
    }
    mergeTables(tankBusterList, DNG_Skyreach_TankBusters)

    local DNG_WindrunnerSpire_TankBusters = {
        [466064] = { instance = "Windrunner Spire", damage = "physical_magic", hasDamage = true, damageInitial = 279648, damageTick = 50845, damageTicks = 8, duration = 8 }, -- Searing Beak
        [467620] = { instance = "Windrunner Spire", damage = "physical", hasDamage = true, damageTick = 101690, damageTicks = 10, duration = 5 }, -- Rampage
        [474528] = { instance = "Windrunner Spire", damage = "magic", hasDamage = true, damageTick = 20338, damageTicks = 10, duration = 5 }, -- Bolt Gale
        [472662] = { instance = "Windrunner Spire", damage = "physical", hasDamage = true, damageInitial = 330493 }, -- Tempest Slash
        [472888] = { instance = "Windrunner Spire", damage = "physical", hasDamage = true, damageTick = 203380, damageTicks = 4, duration = 3 }, -- Bone Hack
        [473640] = { instance = "Windrunner Spire", damage = "physical", hasDamage = true, instant = true }, -- Fierce Slash
        [473794] = { instance = "Windrunner Spire", damage = "magic", hasDamage = true }, -- Poison Blades
        [1216133] = { instance = "Windrunner Spire", damage = "physical", instant = true }, -- Shear Armor
        [1216462] = { instance = "Windrunner Spire", damage = "physical", hasDamage = true, instant = true }, -- Precise Cut
        [1216963] = { instance = "Windrunner Spire", damage = "magic", hasDamage = true }, -- Spore Dispersal
        [1216985] = { instance = "Windrunner Spire", damage = "physical", hasDamage = true, isBleed = true }, -- Puncturing Bite
        [1277785] = { instance = "Windrunner Spire", damage = "physical", hasDamage = true, damageInitial = 61014, instant = true }, -- Intercepting Charge
    }
    mergeTables(tankBusterList, DNG_WindrunnerSpire_TankBusters)
end

do
    local DNG_DawnOfTheInfinite_Interrupts = {
        [411958] = { instance = "Dawn of the Infinite" }, -- Stonebolt (Iridikron's Creation)
        [415437] = { instance = "Dawn of the Infinite" }, -- Enervate (Timestream Leech)
    }
    mergeTables(pveInterruptList, DNG_DawnOfTheInfinite_Interrupts)

    local DNG_AlgetharAcademy_Interrupts = {
        [388392] = { instance = "Algeth'ar Academy" }, -- Monotonous Lecture (Unruly Textbook)
        [388862] = { instance = "Algeth'ar Academy" }, -- Surge (Corrupted Manafiend)
        [396640] = { instance = "Algeth'ar Academy" }, -- Healing Touch
        [1270294] = { instance = "Algeth'ar Academy" }, -- Mystic Brand
        [1279627] = { instance = "Algeth'ar Academy" }, -- Arcane Bolt (Spectral Invoker)
    }
    mergeTables(pveInterruptList, DNG_AlgetharAcademy_Interrupts)

    local DNG_MagistersTerrace_Interrupts = {
        [468962] = { instance = "Magister's Terrace" }, -- Arcane Bolt (Arcane Magister)
        [468966] = { instance = "Magister's Terrace" }, -- Polymorph
        [1254294] = { instance = "Magister's Terrace" }, -- Pyroblast
        [1256015] = { instance = "Magister's Terrace" }, -- Shadow Bolt (Dreaded Voidwalker)
        [1264693] = { instance = "Magister's Terrace" }, -- Terror Wave
    }
    mergeTables(pveInterruptList, DNG_MagistersTerrace_Interrupts)

    local DNG_MaisaraCaverns_Interrupts = {
        [1250708] = { instance = "Maisara Caverns" }, -- Necrotic Convergence
        [1254010] = { instance = "Maisara Caverns" }, -- Eternal Suffering
        [1256008] = { instance = "Maisara Caverns" }, -- Hex
        [1257716] = { instance = "Maisara Caverns" }, -- Reanimation
        [1259182] = { instance = "Maisara Caverns" }, -- Piercing Screech (Gloomwing Bat)
        [1259255] = { instance = "Maisara Caverns" }, -- Spirit Rend (Tormented Shade)
        [1263292] = { instance = "Maisara Caverns" }, -- Shrink (Umbral Shadowbinder)
        [1264327] = { instance = "Maisara Caverns" }, -- Shadowfrost Blast (Hollow Soulrender)
        [1266381] = { instance = "Maisara Caverns" }, -- Hooked Snare
    }
    mergeTables(pveInterruptList, DNG_MaisaraCaverns_Interrupts)

    local DNG_NexusPointXenas_Interrupts = {
        [1257595] = { instance = "Nexus-Point Xenas" }, -- Divine Guile
        -- [1257601] = { instance = "Nexus-Point Xenas" }, -- Divine Guile (Lothraxion variant) Removed this since it is casted by multiple mobs at the same time, need the CR dev to find the correct one to interrupt
        [1258681] = { instance = "Nexus-Point Xenas" }, -- Nullify
        [1282722] = { instance = "Nexus-Point Xenas" }, -- Nullify (Grand Nullifier variant)
        [1263892] = { instance = "Nexus-Point Xenas" }, -- Holy Bolt (Lightwrought)
        [1271094] = { instance = "Nexus-Point Xenas" }, -- Umbra Bolt (Nexus Adept)
        [1285445] = { instance = "Nexus-Point Xenas" }, -- Arcane Explosion
    }
    mergeTables(pveInterruptList, DNG_NexusPointXenas_Interrupts)

    local DNG_PitOfSaron_Interrupts = {
        [473657] = { instance = "Pit of Saron" }, -- Shadow Bolt (Gloombound Shadebringer)
        [1258436] = { instance = "Pit of Saron" }, -- Icebolt (Rimebone Coldwraith)
        [1258997] = { instance = "Pit of Saron" }, -- Plungegrip (Plungetalon)
        [1262941] = { instance = "Pit of Saron" }, -- Plague Bolt
        [1264186] = { instance = "Pit of Saron" }, -- Shadowbind
        [1271074] = { instance = "Pit of Saron" }, -- Icy Blast (Dreadpulse Lich)
        [1271479] = { instance = "Pit of Saron" }, -- Netherburst (Arcanist Cadaver)
        [1278893] = { instance = "Pit of Saron" }, -- Death Bolt
    }
    mergeTables(pveInterruptList, DNG_PitOfSaron_Interrupts)

    local DNG_SeatOfTheTriumvirate_Interrupts = {
        [244750] = { instance = "Seat of the Triumvirate" }, -- Mind Blast (Viceroy Nezhar)
        [248831] = { instance = "Seat of the Triumvirate" }, -- Dread Screech
        [1262510] = { instance = "Seat of the Triumvirate" }, -- Umbral Bolt (Dark Conjuror)
        [1262523] = { instance = "Seat of the Triumvirate" }, -- Summon Voidcaller
        [1262526] = { instance = "Seat of the Triumvirate" }, -- Abyssal Enhancement (Dire Voidbender)
        [1277340] = { instance = "Seat of the Triumvirate" }, -- Shadowmend
    }
    mergeTables(pveInterruptList, DNG_SeatOfTheTriumvirate_Interrupts)

    local DNG_Skyreach_Interrupts = {
        [152953] = { instance = "Skyreach" }, -- Blinding Light (Blinding Sun Priestess)
        [154396] = { instance = "Skyreach" }, -- Solar Blast
        [1254669] = { instance = "Skyreach" }, -- Solar Bolt (Initiate of the Rising Sun)
        [1255377] = { instance = "Skyreach" }, -- Repel (Driving Gale-Caller)
    }
    mergeTables(pveInterruptList, DNG_Skyreach_Interrupts)

    local DNG_WindrunnerSpire_Interrupts = {
        [472724] = { instance = "Windrunner Spire" }, -- Shadow Bolt
        [473663] = { instance = "Windrunner Spire" }, -- Pulsing Shriek (channel wrapper)
        [473794] = { instance = "Windrunner Spire" }, -- Poison Blades (Ardent Cutthroat)
        [1216135] = { instance = "Windrunner Spire" }, -- Spirit Bolt (Restless Steward)
        [1216592] = { instance = "Windrunner Spire" }, -- Chain Lightning (Phantasmal Mystic)
        [1216819] = { instance = "Windrunner Spire" }, -- Fungal Bolt (Bloated Lasher)
    }
    mergeTables(pveInterruptList, DNG_WindrunnerSpire_Interrupts)


   
    local DNG_TheDreamrift_Interrupts = {
        [1249017] = { instance = "The Dreamrift"}, -- Fearsome Cry
    }
    mergeTables(pveInterruptList, DNG_TheDreamrift_Interrupts)
  


    -- === SEASON 2 DUNGEONS (ported from interface_gui_tabs_lists_pve.lua) ==============================
    --
    -- The engine reissues DNG_* per M+ season and ships only the CURRENT rotation,
    -- so these are APPENDED, never swapped in: the Season 1 blocks above carry
    -- damageInitial / damageTick / damageTicks and these do NOT, and four of
    -- those dungeons (Magisters' Terrace, Maisara Caverns, Nexus-Point Xenas,
    -- Windrunner Spire) are Midnight party dungeons that are merely out of
    -- rotation. Replacing would have deleted every damage figure we own.
    --
    -- These rows are NAME + INSTANCE ONLY -- the engine has not populated damage
    -- numbers for this season yet. They are still load-bearing: they say WHICH
    -- abilities are party-damage AoE vs tank busters vs debuffs vs interrupts,
    -- which is what the M+ danger plugin needs to decide whether to draw at
    -- all. Without a damage figure a zone draws GREY (unknown severity), never
    -- red -- see the plugin header. Do NOT invent numbers here; they have to
    -- be measured live.
    --
    -- A spellID already present in the same list was left alone (1 skipped).

    local DNG_AltarOfFangs_Debuffs = {
        [1297876] = { instance = "Altar of Fangs", type = "single" }, -- Triple Shot
        [1307700] = { instance = "Altar of Fangs", type = "single" }, -- Carrion Burst
        [1296069] = { instance = "Altar of Fangs", type = "single" }, -- Regurgitate
        [1299080] = { instance = "Altar of Fangs", type = "single" }, -- Death Rattle
        [1299189] = { instance = "Altar of Fangs", type = "single" }, -- Synchronized Venom
        [1300894] = { instance = "Altar of Fangs", type = "single" }, -- Ritual Venom
        [1301508] = { instance = "Altar of Fangs", type = "single" }, -- Boneslicer
        [1306550] = { instance = "Altar of Fangs", type = "single" }, -- Blood Sacrifice
        [1307571] = { instance = "Altar of Fangs", type = "single" }, -- Envenom
        [1308518] = { instance = "Altar of Fangs", type = "single" }, -- Laced Edge
        [1308865] = { instance = "Altar of Fangs", type = "single" }, -- Infest
    }
    mergeTables(pveDebuffList, DNG_AltarOfFangs_Debuffs)

    local DNG_DenOfNalorakk_Debuffs = {
        [1234681] = { instance = "Den of Nalorakk", type = "single" }, -- Ravenous Bellow
        [1234846] = { instance = "Den of Nalorakk", type = "single" }, -- Toxic Spores
        [1235125] = { instance = "Den of Nalorakk", type = "single" }, -- Hearty Bellow
        [1235549] = { instance = "Den of Nalorakk", type = "single" }, -- Glacial Torment
        [1235829] = { instance = "Den of Nalorakk", type = "single" }, -- Winter's Shroud
        [1238439] = { instance = "Den of Nalorakk", type = "single" }, -- Razor Dive
        [1238687] = { instance = "Den of Nalorakk", type = "single" }, -- Feast of Misery
        [1239860] = { instance = "Den of Nalorakk", type = "single" }, -- Cryo Surge
        [1241464] = { instance = "Den of Nalorakk", type = "single" }, -- Glacial Tomb
        [1242869] = { instance = "Den of Nalorakk", type = "single" }, -- Echoing Maul
        [1246957] = { instance = "Den of Nalorakk", type = "single" }, -- Primal Echo
        [1309964] = { instance = "Den of Nalorakk", type = "single" }, -- Harsh Winter
    }
    mergeTables(pveDebuffList, DNG_DenOfNalorakk_Debuffs)

    local DNG_KingsRest_Debuffs = {
        [265773] = { instance = "King's Rest", type = "single" }, -- Spit Gold
        [267618] = { instance = "King's Rest", type = "single" }, -- Drain Fluids
        [267626] = { instance = "King's Rest", type = "single" }, -- Desiccation
        [1311956] = { instance = "King's Rest", type = "single" }, -- Burn Corruption
        [272021] = { instance = "King's Rest", type = "single" }, -- Erupting Darkness
        [272388] = { instance = "King's Rest", type = "single" }, -- Shadow Barrage
        [274387] = { instance = "King's Rest", type = "single" }, -- Absorbed in Darkness
        [1297918] = { instance = "King's Rest", type = "single" }, -- Mortal Bleed
        [1297781] = { instance = "King's Rest", type = "single" }, -- Sudden Rupture
        [1301851] = { instance = "King's Rest", type = "single" }, -- Bloodthirsty Axe
        [1302945] = { instance = "King's Rest", type = "single" }, -- Impaling Spear
        [1303267] = { instance = "King's Rest", type = "single" }, -- Gilded Destruction
        [266191] = { instance = "King's Rest", type = "single" }, -- Whirling Axe
        [266231] = { instance = "King's Rest", type = "single" }, -- Severing Axe
    }
    mergeTables(pveDebuffList, DNG_KingsRest_Debuffs)

    local DNG_MurderRow_Debuffs = {
        [1214637] = { instance = "Murder Row", type = "single" }, -- Axe Toss
        [1295452] = { instance = "Murder Row", type = "single" }, -- Infernal Crush
        [1295455] = { instance = "Murder Row", type = "single" }, -- Infernal Crush
        [1214650] = { instance = "Murder Row", type = "single" }, -- Fel Lightning
        [474545] = { instance = "Murder Row", type = "single" }, -- Heartstop Poison
        [1214352] = { instance = "Murder Row", type = "single" }, -- Fire Bomb
        [1218203] = { instance = "Murder Row", type = "single" }, -- Fingers of Gul'dan
        [1216529] = { instance = "Murder Row", type = "single" }, -- Shield Bash
        [1216300] = { instance = "Murder Row", type = "single" }, -- Cutpurse
        [1217633] = { instance = "Murder Row", type = "single" }, -- Corroding Spittle
        [1216590] = { instance = "Murder Row", type = "single" }, -- Heartstop Poison
        [1217973] = { instance = "Murder Row", type = "single" }, -- Curse of Doom
        [1297682] = { instance = "Murder Row", type = "single" }, -- Drain Life
        [1228198] = { instance = "Murder Row", type = "single" }, -- Corroding Spittle
        [1295427] = { instance = "Murder Row", type = "single" }, -- Flay
        [1302010] = { instance = "Murder Row", type = "single" }, -- Blade Dance
        [1311136] = { instance = "Murder Row", type = "single" }, -- Sharp Nail
    }
    mergeTables(pveDebuffList, DNG_MurderRow_Debuffs)

    local DNG_RubyLifePools_Debuffs = {
        [373688] = { instance = "Ruby Life Pools", type = "single" }, -- Frost Overload
        [373692] = { instance = "Ruby Life Pools", type = "single" }, -- Inferno
        [373693] = { instance = "Ruby Life Pools", type = "single" }, -- Living Bomb
        [381862] = { instance = "Ruby Life Pools", type = "single" }, -- Inferno Spit
        [384823] = { instance = "Ruby Life Pools", type = "single" }, -- Inferno
        [1310599] = { instance = "Ruby Life Pools", type = "single" }, -- Electrical Discharge
        [1305201] = { instance = "Ruby Life Pools", type = "single" }, -- Excavating Blast
        [1306366] = { instance = "Ruby Life Pools", type = "single" }, -- Lightning Torrent
        [1307205] = { instance = "Ruby Life Pools", type = "single" }, -- Earthbound's Imprint
        [1305225] = { instance = "Ruby Life Pools", type = "single" }, -- Tectonic Strike
    }
    mergeTables(pveDebuffList, DNG_RubyLifePools_Debuffs)

    local DNG_TempleOfSethraliss_Debuffs = {
        [266512] = { instance = "Temple of Sethraliss", type = "single" }, -- Consume Charge
        [266923] = { instance = "Temple of Sethraliss", type = "single" }, -- Galvanized
        [267027] = { instance = "Temple of Sethraliss", type = "single" }, -- Poison Spit
        [1308148] = { instance = "Temple of Sethraliss", type = "single" }, -- Cytotoxin
        [1291399] = { instance = "Temple of Sethraliss", type = "single" }, -- Serrated Charge
        [1288074] = { instance = "Temple of Sethraliss", type = "single" }, -- Thunder and Lightning
        [1288457] = { instance = "Temple of Sethraliss", type = "single" }, -- Gust
        [1288874] = { instance = "Temple of Sethraliss", type = "single" }, -- Tempest Winds
        [1289109] = { instance = "Temple of Sethraliss", type = "single" }, -- Thunder Spit
        [1289588] = { instance = "Temple of Sethraliss", type = "single" }, -- Thunder Spit
        [1293048] = { instance = "Temple of Sethraliss", type = "single" }, -- Serpentstorm
        [1311979] = { instance = "Temple of Sethraliss", type = "single" }, -- Latent Hex
        [1300877] = { instance = "Temple of Sethraliss", type = "single" }, -- Corruption
        [1302618] = { instance = "Temple of Sethraliss", type = "single" }, -- Vile Charge
        [1303486] = { instance = "Temple of Sethraliss", type = "single" }, -- Caustic Stomp
        [1308546] = { instance = "Temple of Sethraliss", type = "single" }, -- Venomous Slash
        [1311981] = { instance = "Temple of Sethraliss", type = "single" }, -- Latent Hex
    }
    mergeTables(pveDebuffList, DNG_TempleOfSethraliss_Debuffs)

    local DNG_TheBlindingVale_Debuffs = {
        [1235574] = { instance = "The Blinding Vale", type = "single" }, -- Lightblossom Beam
        [1235865] = { instance = "The Blinding Vale", type = "single" }, -- Thornblade
        [1261276] = { instance = "The Blinding Vale", type = "single" }, -- Thornblade
        [1276586] = { instance = "The Blinding Vale", type = "single" }, -- Bedrock Surge
        [1238076] = { instance = "The Blinding Vale", type = "single" }, -- Thornblade
        [1238368] = { instance = "The Blinding Vale", type = "single" }, -- Lightmaw Beams
        [1239825] = { instance = "The Blinding Vale", type = "single" }, -- Lightfire
        [1239919] = { instance = "The Blinding Vale", type = "single" }, -- Lightfire Beams
        [1241058] = { instance = "The Blinding Vale", type = "single" }, -- Grievous Thrash
        [1247746] = { instance = "The Blinding Vale", type = "single" }, -- Thornspike
        [1250937] = { instance = "The Blinding Vale", type = "single" }, -- Toxic Spew
    }
    mergeTables(pveDebuffList, DNG_TheBlindingVale_Debuffs)

    local DNG_VoidscarArena_Debuffs = {
        [1222103] = { instance = "Voidscar Arena", type = "single" }, -- Nether Dash
        [1226031] = { instance = "Voidscar Arena", type = "single" }, -- Poison Splash
        [1263971] = { instance = "Voidscar Arena", type = "single" }, -- Mind-Numbing Poison
        [1222692] = { instance = "Voidscar Arena", type = "single" }, -- Toxic Aura
        [1264188] = { instance = "Voidscar Arena", type = "single" }, -- Unstable Singularity
        [1267894] = { instance = "Voidscar Arena", type = "single" }, -- Savage Leap
        [1287450] = { instance = "Voidscar Arena", type = "single" }, -- Condensed Mass
        [1300372] = { instance = "Voidscar Arena", type = "single" }, -- Cosmic Crash
        [1289258] = { instance = "Voidscar Arena", type = "single" }, -- Corrosive Essence
        [1298917] = { instance = "Voidscar Arena", type = "single" }, -- Champion's Spear
        [1298922] = { instance = "Voidscar Arena", type = "single" }, -- Savage Smash
        [1299133] = { instance = "Voidscar Arena", type = "single" }, -- Ferocious Leap
        [1300138] = { instance = "Voidscar Arena", type = "single" }, -- Void Beam
    }
    mergeTables(pveDebuffList, DNG_VoidscarArena_Debuffs)

    local DNG_AltarOfFangs_Interrupts = {
        [1289416] = { instance = "Altar of Fangs" }, -- Envenom
        [1307567] = { instance = "Altar of Fangs" }, -- Mass Envenom
        [1294557] = { instance = "Altar of Fangs" }, -- Piercing Hiss
        [1310358] = { instance = "Altar of Fangs" }, -- Toxic Atrophy
        [1310666] = { instance = "Altar of Fangs" }, -- Toxic Atrophy
    }
    mergeTables(pveInterruptList, DNG_AltarOfFangs_Interrupts)

    local DNG_DenOfNalorakk_Interrupts = {
        [1235829] = { instance = "Den of Nalorakk" }, -- Winter's Shroud
        [1241214] = { instance = "Den of Nalorakk" }, -- Earth Bolt
        [1297696] = { instance = "Den of Nalorakk" }, -- Healing Breeze
        [1246687] = { instance = "Den of Nalorakk" }, -- Lightning Bolt
        [1297778] = { instance = "Den of Nalorakk" }, -- Arc Lightning
        [1290205] = { instance = "Den of Nalorakk" }, -- Lightning Bolt
        [1309919] = { instance = "Den of Nalorakk" }, -- Frigid Roar
    }
    mergeTables(pveInterruptList, DNG_DenOfNalorakk_Interrupts)

    local DNG_KingsRest_Interrupts = {
        [267273] = { instance = "King's Rest" }, -- Poison Nova
        [1298104] = { instance = "King's Rest" }, -- Putrid Seekers
        [267763] = { instance = "King's Rest" }, -- Wretched Discharge
        [269369] = { instance = "King's Rest" }, -- Deathly Roar
        [269972] = { instance = "King's Rest" }, -- Hex Volley
        [1294815] = { instance = "King's Rest" }, -- Shadowfrost Bolt
        [270492] = { instance = "King's Rest" }, -- Hex
        [1295125] = { instance = "King's Rest" }, -- Spectral Bolt
        [270901] = { instance = "King's Rest" }, -- Unholy Mending
        [270920] = { instance = "King's Rest" }, -- Bind Soul
        [1294972] = { instance = "King's Rest" }, -- Soul Bolt
    }
    mergeTables(pveInterruptList, DNG_KingsRest_Interrupts)

    local DNG_MurderRow_Interrupts = {
        [474375] = { instance = "Murder Row" }, -- Chaos Bolt
        [1201554] = { instance = "Murder Row" }, -- Seduction
        [1214922] = { instance = "Murder Row" }, -- Fel Rage
        [1214980] = { instance = "Murder Row" }, -- Health Funnel
        [1216571] = { instance = "Murder Row" }, -- Fel Missiles
        [1223204] = { instance = "Murder Row" }, -- Felfire Burst
        [1264106] = { instance = "Murder Row" }, -- Felstorm
        [1257877] = { instance = "Murder Row" }, -- Scathing Review
    }
    mergeTables(pveInterruptList, DNG_MurderRow_Interrupts)

    local DNG_RubyLifePools_Interrupts = {
        [371984] = { instance = "Ruby Life Pools" }, -- Frostbolt
        [372743] = { instance = "Ruby Life Pools" }, -- Ice Shield
        [372808] = { instance = "Ruby Life Pools" }, -- Frigid Shard
        [373017] = { instance = "Ruby Life Pools" }, -- Blaze Volley
        [1305955] = { instance = "Ruby Life Pools" }, -- Fiery Blast
        [384194] = { instance = "Ruby Life Pools" }, -- Cinderbolt
        [392576] = { instance = "Ruby Life Pools" }, -- Thunder Blast
    }
    mergeTables(pveInterruptList, DNG_RubyLifePools_Interrupts)

    local DNG_TempleOfSethraliss_Interrupts = {
        [267027] = { instance = "Temple of Sethraliss" }, -- Poison Spit
        [268013] = { instance = "Temple of Sethraliss" }, -- Flame Shock
        [1291262] = { instance = "Temple of Sethraliss" }, -- Lightning Bolt
        [1293307] = { instance = "Temple of Sethraliss" }, -- Addle Mind
        [1302158] = { instance = "Temple of Sethraliss" }, -- Flame Shock
        [1308100] = { instance = "Temple of Sethraliss" }, -- Poisoned Cheap Shot
        [1310683] = { instance = "Temple of Sethraliss" }, -- Venom Bolt
    }
    mergeTables(pveInterruptList, DNG_TempleOfSethraliss_Interrupts)

    local DNG_TheBlindingVale_Interrupts = {
        [1235616] = { instance = "The Blinding Vale" }, -- Light Bolt
        [1238063] = { instance = "The Blinding Vale" }, -- Light Bolt
        [1238200] = { instance = "The Blinding Vale" }, -- Frantic Blooming
        [1301834] = { instance = "The Blinding Vale" }, -- Light Bolt Volley
        [1238232] = { instance = "The Blinding Vale" }, -- Seed Shot
        [1238294] = { instance = "The Blinding Vale" }, -- Disorienting Screech
        [1239821] = { instance = "The Blinding Vale" }, -- Warden's Wrath
        [1247669] = { instance = "The Blinding Vale" }, -- Lightspore Shot
    }
    mergeTables(pveInterruptList, DNG_TheBlindingVale_Interrupts)

    local DNG_VoidscarArena_Interrupts = {
        [1228176] = { instance = "Voidscar Arena" }, -- Lava Bolt
        [1299938] = { instance = "Voidscar Arena" }, -- Shadowbolt Volley
        [1233398] = { instance = "Voidscar Arena" }, -- Mad Shriek
        [1249621] = { instance = "Voidscar Arena" }, -- Violent Sand
        [1310324] = { instance = "Voidscar Arena" }, -- Mending Void
        [1298899] = { instance = "Voidscar Arena" }, -- Demoralizing Shout
    }
    mergeTables(pveInterruptList, DNG_VoidscarArena_Interrupts)

    local DNG_AltarOfFangs_PartyDamage = {
        [1294849] = { instance = "Altar of Fangs" }, -- Rattle
        [1307894] = { instance = "Altar of Fangs" }, -- Ravenous Stomp
        [1299053] = { instance = "Altar of Fangs" }, -- Death Rattle
    }
    mergeTables(partyDamageList, DNG_AltarOfFangs_PartyDamage)

    local DNG_DenOfNalorakk_PartyDamage = {
        [1234681] = { instance = "Den of Nalorakk" }, -- Ravenous Bellow
        [1235125] = { instance = "Den of Nalorakk" }, -- Hearty Bellow
        [1235656] = { instance = "Den of Nalorakk" }, -- Frozen Tempest
        [1297792] = { instance = "Den of Nalorakk" }, -- Overwhelming Onslaught
        [1246957] = { instance = "Den of Nalorakk" }, -- Primal Echo
    }
    mergeTables(partyDamageList, DNG_DenOfNalorakk_PartyDamage)

    local DNG_KingsRest_PartyDamage = {
        [1311987] = { instance = "King's Rest" }, -- Serpentine Gust
        [1312146] = { instance = "King's Rest" }, -- Awakening Slam
        [271561] = { instance = "King's Rest" }, -- Wail of Mourning
        [1303267] = { instance = "King's Rest" }, -- Gilded Destruction
        [1305945] = { instance = "King's Rest" }, -- Shadow Whirlwind
        [1297970] = { instance = "King's Rest" }, -- Blood Drain
    }
    mergeTables(partyDamageList, DNG_KingsRest_PartyDamage)

    local DNG_MurderRow_PartyDamage = {
        [474462] = { instance = "Murder Row" }, -- Fingers of Gul'dan
        [474478] = { instance = "Murder Row" }, -- Killing Spree
        [1294824] = { instance = "Murder Row" }, -- Defiled Slam
        [1302007] = { instance = "Murder Row" }, -- Blade Dance
        [1265412] = { instance = "Murder Row" }, -- Destabilized
    }
    mergeTables(partyDamageList, DNG_MurderRow_PartyDamage)

    local DNG_RubyLifePools_PartyDamage = {
        [372730] = { instance = "Ruby Life Pools" }, -- Crushing Smash
        [373680] = { instance = "Ruby Life Pools" }, -- Frost Overload
        [396044] = { instance = "Ruby Life Pools" }, -- Hailburst
        [384823] = { instance = "Ruby Life Pools" }, -- Inferno
        [373692] = { instance = "Ruby Life Pools" }, -- Inferno
        [1306366] = { instance = "Ruby Life Pools" }, -- Lightning Torrent
    }
    mergeTables(partyDamageList, DNG_RubyLifePools_PartyDamage)

    local DNG_TempleOfSethraliss_PartyDamage = {
        [1293048] = { instance = "Temple of Sethraliss" }, -- Serpentstorm
        [265966] = { instance = "Temple of Sethraliss" }, -- Ground Pound
        [1290531] = { instance = "Temple of Sethraliss" }, -- Induction
        [1293475] = { instance = "Temple of Sethraliss" }, -- Release Charge
        [1303486] = { instance = "Temple of Sethraliss" }, -- Caustic Stomp
    }
    mergeTables(partyDamageList, DNG_TempleOfSethraliss_PartyDamage)

    local DNG_TheBlindingVale_PartyDamage = {
        [1236709] = { instance = "The Blinding Vale" }, -- Thorncaller Roar
        [1236746] = { instance = "The Blinding Vale" }, -- Verdant Stomp
        [1255205] = { instance = "The Blinding Vale" }, -- Uproot
        [1241058] = { instance = "The Blinding Vale" }, -- Grievous Thrash
        [1271385] = { instance = "The Blinding Vale" }, -- Spouting Floret
    }
    mergeTables(partyDamageList, DNG_TheBlindingVale_PartyDamage)

    local DNG_VoidscarArena_PartyDamage = {
        [1226120] = { instance = "Voidscar Arena" }, -- Poison Splash
        [1262497] = { instance = "Voidscar Arena" }, -- Monstrous Roar
        [1299273] = { instance = "Voidscar Arena" }, -- Thundering Storm
        [1234855] = { instance = "Voidscar Arena" }, -- Insidious Aura
        [1300259] = { instance = "Voidscar Arena" }, -- Dark Bloom
    }
    mergeTables(partyDamageList, DNG_VoidscarArena_PartyDamage)

    local DNG_AltarOfFangs_TankBusters = {
        [1294845] = { instance = "Altar of Fangs" }, -- Corrosive Fangs
        [1294934] = { instance = "Altar of Fangs" }, -- Noxious Spray
        [1298949] = { instance = "Altar of Fangs" }, -- Tail Scythe
        [1301350] = { instance = "Altar of Fangs" }, -- Chop Down
        [1306911] = { instance = "Altar of Fangs" }, -- Dismember
    }
    mergeTables(tankBusterList, DNG_AltarOfFangs_TankBusters)

    local DNG_DenOfNalorakk_TankBusters = {
        [1297797] = { instance = "Den of Nalorakk" }, -- Forceful Slam
    }
    mergeTables(tankBusterList, DNG_DenOfNalorakk_TankBusters)

    local DNG_KingsRest_TankBusters = {
        [265910] = { instance = "King's Rest" }, -- Tail Thrash
        [266237] = { instance = "King's Rest" }, -- Debilitating Backhand
        [268586] = { instance = "King's Rest" }, -- Blade Combo
        [1303488] = { instance = "King's Rest" }, -- Savage Maul
        [1306049] = { instance = "King's Rest" }, -- Erupting Slam
        [1297918] = { instance = "King's Rest" }, -- Mortal Bleed
        [272388] = { instance = "King's Rest" }, -- Shadow Barrage
    }
    mergeTables(tankBusterList, DNG_KingsRest_TankBusters)

    local DNG_MurderRow_TankBusters = {
        [473898] = { instance = "Murder Row" }, -- Legion Strike
        [1222795] = { instance = "Murder Row" }, -- Envenom
        [1216529] = { instance = "Murder Row" }, -- Shield Bash
        [1295035] = { instance = "Murder Row" }, -- Glaive Toss
        [1216589] = { instance = "Murder Row" }, -- Heartstop Poison
        [1230298] = { instance = "Murder Row" }, -- Chaos Barrage
    }
    mergeTables(tankBusterList, DNG_MurderRow_TankBusters)

    local DNG_RubyLifePools_TankBusters = {
        [372047] = { instance = "Ruby Life Pools" }, -- Steel Barrage
        [372858] = { instance = "Ruby Life Pools" }, -- Searing Blows
        [372863] = { instance = "Ruby Life Pools" }, -- Ritual of Blazebinding
        [1305201] = { instance = "Ruby Life Pools" }, -- Excavating Blast
        [372851] = { instance = "Ruby Life Pools" }, -- Chillstorm
        [381512] = { instance = "Ruby Life Pools" }, -- Stormslam
        [392394] = { instance = "Ruby Life Pools" }, -- Fire Maw
        [392395] = { instance = "Ruby Life Pools" }, -- Thunder Jaw
    }
    mergeTables(tankBusterList, DNG_RubyLifePools_TankBusters)

    local DNG_TempleOfSethraliss_TankBusters = {
        [1290797] = { instance = "Temple of Sethraliss" }, -- Lightning Bite
        [1291468] = { instance = "Temple of Sethraliss" }, -- Sunder Slam
        [272654] = { instance = "Temple of Sethraliss" }, -- Head Butt
        [1300803] = { instance = "Temple of Sethraliss" }, -- Tainted Strike
        [1303443] = { instance = "Temple of Sethraliss" }, -- Venomous Slash
    }
    mergeTables(tankBusterList, DNG_TempleOfSethraliss_TankBusters)

    local DNG_TheBlindingVale_TankBusters = {
        [1234753] = { instance = "The Blinding Vale" }, -- Bedrock Slam
        [1237855] = { instance = "The Blinding Vale" }, -- Earthrupture Strike
        [1242135] = { instance = "The Blinding Vale" }, -- Grievous Gash
        [1246607] = { instance = "The Blinding Vale" }, -- Concentrated Lightbeam
        [1247685] = { instance = "The Blinding Vale" }, -- Thornspike
        [1250100] = { instance = "The Blinding Vale" }, -- Tongue Toss
    }
    mergeTables(tankBusterList, DNG_TheBlindingVale_TankBusters)

    local DNG_VoidscarArena_TankBusters = {
        [1222642] = { instance = "Voidscar Arena" }, -- Hulking Claw
        [1311923] = { instance = "Voidscar Arena" }, -- Dark Waves
        [1245186] = { instance = "Voidscar Arena" }, -- Head Bash
        [1300243] = { instance = "Voidscar Arena" }, -- Brutalize
        [1297017] = { instance = "Voidscar Arena" }, -- Void Blast
    }
    mergeTables(tankBusterList, DNG_VoidscarArena_TankBusters)


    -- === SEASON 2 (refresh 2026-09-06) DUNGEONS (ported from interface_gui_tabs_lists_pve.lua) ==============================
    --
    -- The engine reissues DNG_* per M+ season and ships only the CURRENT rotation,
    -- so these are APPENDED, never swapped in: the Season 1 blocks above carry
    -- damageInitial / damageTick / damageTicks and these do NOT, and four of
    -- those dungeons (Magisters' Terrace, Maisara Caverns, Nexus-Point Xenas,
    -- Windrunner Spire) are Midnight party dungeons that are merely out of
    -- rotation. Replacing would have deleted every damage figure we own.
    --
    -- These rows are NAME + INSTANCE ONLY -- the engine has not populated damage
    -- numbers for this season yet. They are still load-bearing: they say WHICH
    -- abilities are party-damage AoE vs tank busters vs debuffs vs interrupts,
    -- which is what the M+ danger plugin needs to decide whether to draw at
    -- all. Without a damage figure a zone draws GREY (unknown severity), never
    -- red -- see the plugin header. Do NOT invent numbers here; they have to
    -- be measured live.
    --
    -- A spellID already present in the same list was left alone (248 skipped).

    local DNG_TempleOfSethraliss_Interrupts_r2 = {
        [1303535] = { instance = "Temple of Sethraliss" },
    }
    mergeTables(pveInterruptList, DNG_TempleOfSethraliss_Interrupts_r2)

    local DNG_TempleOfSethraliss_TankBusters_r2 = {
        [1288428] = { instance = "Temple of Sethraliss" }, -- Overload
    }
    mergeTables(tankBusterList, DNG_TempleOfSethraliss_TankBusters_r2)

end

AA.ListDefaults.pvePurge = pvePurgeDefault
AA.ListDefaults.pveDispels = pveDispelsDefault
AA.ListDefaults.partyDamage = partyDamageList
AA.ListDefaults.tankBusters = tankBusterList
AA.ListDefaults.pveDebuffs = pveDebuffList
AA.ListDefaults.pveInterrupts = pveInterruptList
