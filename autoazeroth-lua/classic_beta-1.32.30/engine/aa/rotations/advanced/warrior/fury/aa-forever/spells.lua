-- Fury Warrior (Forever) -- spells.lua
--
-- EVERY RANKED SPELL IS NAMED, NOT NUMBERED. On Classic an id is one RANK, and the
-- character is levelling through the cap. AA.Classic resolves a name to the best rank
-- the SPELLBOOK confirms, re-resolved on every read, so nothing here mentions a rank.
--
-- NAMES ARE THE CLIENT'S OWN, present under the WARRIOR class mask in
-- aa/data/classic_beta/class_spells.lua (generated from build_70532's DB2). The
-- rank chains are the ones listed in aa/rotations/advanced/warrior/leveling/aa-classic/
-- spells.lua and were re-read from class_spells.lua for this bundle.
--
-- BOUND BY ID (talent spells, one rank, no class_spells row):
--   Death Wish 12328 is a TALENT spell id from the client's own talent tree
--                                (talent_builds.lua node 105927, spell = 12328); it has no
--                                row in class_spells.lua, so it is bound BY ID and is inert
--                                until the talent is known.
-- A numeric binding is single-sourced from client data and is inert when the spell is
-- not known, so a wrong id cannot wedge the rotation: Spell:Known() asks the SPELLBOOK.
--
-- TALENT-GATED SPELLS (the capstone strike and the id-bound spells above) report
-- Known() false until the point is spent, so nothing fires early.
--
-- NOT BOUND, and why: Commanding Shout and every 'Engrave ...' rune (Raging Blow,
-- Devastate, Victory Rush gloves, ...) exist in class_spells.lua but appear nowhere in the
-- Method guide pages this bundle follows, so a rotation step for them would be invented.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Fury Warrior (Forever) cannot load: AA.Classic is unavailable, and this bundle "
            .. "needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

ns.spells = C.Spells({
    heroicStrike = "Heroic Strike",
    cleave = "Cleave",
    execute = "Execute",
    bloodthirst = "Bloodthirst",
    whirlwind = "Whirlwind",
    overpower = "Overpower",
    deathWish = 12328,
    recklessness = "Recklessness",
    berserkerRage = "Berserker Rage",
    intercept = "Intercept",
    charge = "Charge",
    battleShout = "Battle Shout",
    sunderArmor = "Sunder Armor",
    thunderClap = "Thunder Clap",
    demoShout = "Demoralizing Shout",
    bloodrage = "Bloodrage",
    intimidatingShout = "Intimidating Shout",
    pummel = "Pummel",
    battleStance = "Battle Stance",
    defensiveStance = "Defensive Stance",
    berserkerStance = "Berserker Stance",
})

-- === SAY WHICH NAMES HAVE NO RANK CHAIN AT ALL ==========================
local CS = AA.ClassicSpells or (AA.Engine and AA.Engine.ClassicSpells)
if CS and CS.Ranks and AA.Log then
    local missing = {}
    for _, spell in pairs(ns.spells) do
        if not spell._fixedId then
            local ok, chain = pcall(CS.Ranks, CS, spell.name)
            if not ok or type(chain) ~= "table" or #chain == 0 then
                missing[#missing + 1] = tostring(spell.name)
            end
        end
    end
    if #missing > 0 then
        table.sort(missing)
        AA.Log:Warn("Rotation", "Fury Warrior (Forever): no rank chain on this build for %s, "
            .. "so those branches can never fire.", table.concat(missing, ", "))
    end
end

return ns.spells
