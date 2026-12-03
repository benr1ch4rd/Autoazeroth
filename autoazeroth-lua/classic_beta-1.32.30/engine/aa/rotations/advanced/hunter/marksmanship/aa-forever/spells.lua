-- Hunter Marksmanship (Forever) -- spells.lua
--
--
-- NAMED, NOT NUMBERED, wherever the client's class data has a rank chain: on Classic
-- an id is one RANK, and AA.Classic resolves a name to the best rank the SPELLBOOK
-- confirms, re-resolved on every read. Names below are verified keys of
-- AA.ClassSpells.HUNTER (aa/data/classic_beta/class_spells.lua, build 70532):
--   Auto Shot 75@1, Arcane Shot 3044@6.., Multi-Shot 2643@18, Rapid Fire 3045@26,
--   Summon Hawk 1293241@25 1293525@36 1293526@48 1293527@60, Hunter's Mark 1130@6..,
--   Concussive Shot 5116@8, Raptor Strike (rune chain + 2973@1..), Mongoose Bite 1495@16..,
--   Wing Clip 2974@12.., Counterattack 19306@30.., Strider Kick 1317257@30,
--   Explosive Trap 13813@34.., Immolation Trap 13795@16.., Frost Trap 13809@28,
--   Freezing Trap 1499@20.., Feign Death 5384@30, Disengage 781@20..,
--   Track Beasts 1494@1, Track Humanoids 19883@10, Track Undead 19884@18,
--   Track Demons 19878@32, Track Dragonkin 19879@50, Track Elementals 19880@26,
--   Track Giants 19882@40, Aspects, Mend Pet 136@12.., Revive Pet 982@10, Call Pet 883.
--
-- === SPELLS THAT HAVE NO RANK CHAIN IN class_spells.lua ===================
-- Talent-granted or absent from the hunter class mask, so they are bound BY ID,
-- each a list of ids tried in order (the first one the spellbook confirms wins;
-- actor.lua re-picks every tick). Every one is Known()-gated: a wrong id is
-- INERT, never a wedge. Provenance of every id:

--   aimedShot     [20904, 20903, 20902, 20901, 20900, 19434]
--                 spell_data.lua: Aimed Shot 19434 r1 + 20900..20904 (c=2). ABSENT from class_spells.lua; Method + Wowhead call it baseline. UNVERIFIED in the Forever spellbook.
--   trueshotAura  [1299346, 20906, 20905, 19506]
--                 1299346 is the Forever Trueshot Aura talent node spell (Method MM build decode + talent_builds.lua node 105004); 19506/20905/20906 are the vanilla ranks in spell_data.lua.
--   sniperShot    [1310786, 1310785, 1310687]
--                 1310687 is the Sniper Shot talent node spell (node 104997); 1310785/1310786 share the name in spell_data.lua (c=4, d=10) and are presumed higher ranks. SINGLE-SOURCED.
--
-- NOT BOUND, on purpose: the racial the guides pair with Rapid Fire (ids differ per
-- race and none is in this bundle's data), Disengage-as-leap (on this build it is a
-- threat dump), Volley and the rune abilities (no Method guide mentions them).
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Hunter Marksmanship (Forever) cannot load: AA.Classic is unavailable.")
    end
    return
end

ns.spells = C.Spells({
    autoShot        = "Auto Shot",
    arcaneShot      = "Arcane Shot",
    multiShot       = "Multi-Shot",
    rapidFire       = "Rapid Fire",
    summonHawk      = "Summon Hawk",
    huntersMark     = "Hunter's Mark",
    concussiveShot  = "Concussive Shot",
    serpentSting    = "Serpent Sting",
    scorpidSting    = "Scorpid Sting",
    viperSting      = "Viper Sting",
    raptorStrike    = "Raptor Strike",
    mongooseBite    = "Mongoose Bite",
    wingClip        = "Wing Clip",
    aspectHawk      = "Aspect of the Hawk",
    aspectMonkey    = "Aspect of the Monkey",
    aspectCheetah   = "Aspect of the Cheetah",
    aspectPack      = "Aspect of the Pack",
    aspectViper     = "Aspect of the Viper",
    callPet         = "Call Pet",
    revivePet       = "Revive Pet",
    mendPet         = "Mend Pet",
    freezingTrap    = "Freezing Trap",
    feignDeath      = "Feign Death",
    disengage       = "Disengage",
    frostTrap       = "Frost Trap",
    trackBeasts     = "Track Beasts",
    trackHumanoids  = "Track Humanoids",
    trackUndead     = "Track Undead",
    trackDemons     = "Track Demons",
    trackDragonkin  = "Track Dragonkin",
    trackElementals = "Track Elementals",
    trackGiants     = "Track Giants",
})

-- Fixed-id spells. `chain` is the preference order.
local RANKED = {
    aimedShot     = { 20904, 20903, 20902, 20901, 20900, 19434 },
    trueshotAura  = { 1299346, 20906, 20905, 19506 },
    sniperShot    = { 1310786, 1310785, 1310687 },
}

for key, chain in pairs(RANKED) do
    local spell = C.Spell(chain[#chain])
    spell._chain = chain
    ns.spells[key] = spell
end

-- Lone Wolf (passive) ids. 415370 is the talent node spell (Method MM Lone Wolf build
-- decode, talent_builds.lua node 105007); 415372 and 1310684 carry the same name with
-- d=-1 in spell_data.lua. SINGLE-SOURCED; read by actor.lua through
-- AA.ClassicSpells:Known (nil = cannot tell = pet build).
ns.ids = { loneWolf = { 415370, 415372, 1310684 } }

return ns.spells
