-- Warlock Destruction (Forever) -- spells.lua
-- TIER 0: class guard, namespace, spell objects. Nothing else.
--
-- EVERY SPELL IS NAMED, NOT NUMBERED. On Classic an id is one RANK, and
-- AA.Classic resolves a name to the best rank the SPELLBOOK confirms, on every
-- read, so nothing here mentions a rank and nothing goes stale. NO spell id is
-- written in this file: each name below is a key of AA.ClassSpells.WARLOCK in
-- aa/data/classic_beta/class_spells.lua (generated from the client's own DB2,
-- build 70532), with these chains (id@level, level 0 = a talent/rune spell
-- that arrives with the talent, answered by Spell:Known(), not by a level):
--
--   Curse of the Elements    440892@20 1311676@30 1311677@40 1311680@50
--   Curse of Recklessness    704@14 7658@28 7659@42 11717@56
--   Curse of Weakness        702@4 1108@12 6205@22 7646@32 11707@42 11708@52
--   Curse of Tongues         1714@26 11719@50
--   Curse of Exhaustion      18223@0
--   Life Tap                 1454@6 1455@16 1456@26 11687@36 11688@46 11689@56
--   Drain Life               403677@0 403685@0 403686@0 403687@0 403688@0 403689@0 689@14 699@22 709@30 7651@38 11699@46 11700@54
--   Death Coil               6789@42 17925@50 17926@58
--   Howl of Terror           5484@40 17928@54
--   Fear                     5782@8 6213@32 6215@56
--   Health Funnel            755@12 3698@20 3699@28 3700@36 11693@44 11694@52 11695@60
--   Shoot                    5019@0
--   Demon Armor              706@20 1086@30 11733@40 11734@50 11735@60
--   Create Healthstone       6201@10 6202@22 5699@34 11729@46 11730@58
--   Create Soulstone         693@18 20752@30 20755@40 20756@50 20757@60
--   Summon Imp               688@1
--   Summon Succubus          712@20
--   Summon Incubus           713@20
--   Eureka!                  1259821@0
--   Shadow Bolt              686@1 695@6 705@12 1088@20 1106@28 7641@36 11659@44 11660@52 11661@60 25307@60
--   Corruption               172@4 6222@14 6223@24 7648@34 11671@44 11672@54 25311@60
--   Immolate                 348@1 707@10 1094@20 2941@30 11665@40 11667@50 11668@60 25309@60
--   Bane of Agony            980@8 1014@18 6217@28 11711@38 11712@48 11713@58
--   Bane of Doom             603@60
--   Amplify Curse            18288@0
--   Conflagrate              1293817@25 1293818@32 17962@40 18930@48 18931@54 18932@60
--   Shadowburn               17877@20 18867@24 18868@32 18869@40 18870@48 18871@56
--   Incinerate               412758@40 1293812@50 1293813@60
--   Rain of Fire             5740@20 6219@34 11677@46 11678@58
--
-- Aliases the guide uses that this client does NOT use: 'Curse of Agony' is
-- 'Bane of Agony' here (measured in aa-classic, CBAPI-15). Banes and Curses are
-- SEPARATE slots: Method runs an assigned curse together with Bane of Agony.
--
-- NOT BOUND: Bane of Havoc (a SECONDARY-target debuff), Hellfire (hurts you),
-- Greater Firestone on the weapon, Soulstone on a healer. Bane of Havoc and
-- the ten-target dotting rows need the rotation to retarget, which it cannot
-- do: an object-manager entry has a guid and no unit token.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Warlock Destruction (Forever) cannot load: AA.Classic is unavailable "
            .. "(aa/classic/framework.lua).")
    end
    return
end

-- Class guard: this bundle drives a Warlock and nothing else.
local okClass, class = pcall(function() return C.player and C.player.class end)
if okClass and type(class) == "string" and class ~= "WARLOCK" then return end

ns.spells = C.Spells({
    curseElements = "Curse of the Elements",
    curseReckless = "Curse of Recklessness",
    curseWeakness = "Curse of Weakness",
    curseTongues = "Curse of Tongues",
    curseExhaustion = "Curse of Exhaustion",
    lifeTap = "Life Tap",
    drainLife = "Drain Life",
    deathCoil = "Death Coil",
    howlTerror = "Howl of Terror",
    fear = "Fear",
    healthFunnel = "Health Funnel",
    -- The wand is an auto-repeat the client aims itself, so no facing turn.
    shoot = { "Shoot", { face = false } },
    demonArmor = "Demon Armor",
    healthstone = "Create Healthstone",
    soulstone = "Create Soulstone",
    summonImp = "Summon Imp",
    summonSucc = "Summon Succubus",
    summonIncubus = "Summon Incubus",
    eureka = "Eureka!",
    shadowBolt = "Shadow Bolt",
    corruption = "Corruption",
    immolate = "Immolate",
    baneAgony = "Bane of Agony",
    baneDoom = "Bane of Doom",
    amplifyCurse = "Amplify Curse",
    conflagrate = "Conflagrate",
    shadowburn = "Shadowburn",
    incinerate = "Incinerate",
    rainOfFire = "Rain of Fire",
})

-- Say which names have no rank chain at all: such a name can never resolve and
-- would sit in the list as a permanently dead branch. Not the same as 'not
-- learned yet' -- only a MISSING CHAIN is reported.
local CS = AA.ClassicSpells or (AA.Engine and AA.Engine.ClassicSpells)
if CS and CS.Ranks and AA.Log then
    local missing = {}
    for _, spell in pairs(ns.spells) do
        local ok, chain = pcall(CS.Ranks, CS, spell.name)
        if not ok or type(chain) ~= "table" or #chain == 0 then
            missing[#missing + 1] = tostring(spell.name)
        end
    end
    if #missing > 0 then
        table.sort(missing)
        AA.Log:Warn("Rotation", "Warlock Destruction (Forever): no rank chain on this build for %s, so those branches can never fire.",
            table.concat(missing, ", "))
    end
end

return ns.spells
