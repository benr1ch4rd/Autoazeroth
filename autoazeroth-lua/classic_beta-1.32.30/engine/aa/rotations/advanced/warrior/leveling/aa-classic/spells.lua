-- Warrior Levelling (Classic) -- spells.lua
--
-- EVERY SPELL IS NAMED, NOT NUMBERED. On Classic an id is one RANK, and this
-- character is levelling through the cap over the coming weeks. AA.Classic
-- resolves a name to the best rank the SPELLBOOK confirms, re-resolved on every
-- read, so nothing here mentions a rank and nothing goes stale.
--
-- NAMES ARE THE CLIENT'S OWN, verified present under the WARRIOR class mask in
-- aa/data/classic_beta/class_spells.lua, with these chains:
--
--   Heroic Strike      78@1   284@8   285@16  1608@24 ...
--   Battle Shout       6673@1 5242@12 6192@22 11549@32 ...
--   Rend               772@4  6546@10 6547@20 6548@30
--   Charge             100@4  6178@26 11578@46
--   Thunder Clap       6343@6 8198@18 8204@28 8205@38
--   Hamstring          1715@8 7372@32 7373@54
--   Bloodrage          2687@10
--   Sunder Armor       7386@10 7405@22 8380@34 11596@46
--   Overpower          7384@12 7887@28 11584@44 11585@60
--   Demoralizing Shout 1160@14 6190@24 11554@34 11555@44
--   Revenge            6572@14 6574@24 7379@34 11600@44
--   Cleave             845@20 7369@30 11608@40 11609@50
--   Slam               1240193@20 1464@30 8820@38 11604@46
--   Victory Rush       402927@20
--   Execute            20647@1 5308@24 20658@32 20660@40   (see below)
--
-- Added 2026-09-27 with gui.lua, so that every one of them is something the
-- panel can actually turn on. Same table, same class mask, levels as listed:
--
--   Battle Stance      2457@1
--   Defensive Stance   71@10
--   Berserker Stance   2458@30
--   Shield Bash        72@12 1671@32 1672@52
--   Retaliation        20230@20
--   Intimidating Shout 5246@22
--   Shield Wall        871@28
--   Intercept          20252@30 20616@42 20617@52
--   Berserker Rage     18499@32
--   Whirlwind          1680@36
--   Pummel             6552@38 6554@58
--   Mortal Strike      12294@40 21551@48 21552@54 21553@60
--   Bloodthirst        23881@40 23892@48 23893@54 23894@60
--
-- MORTAL STRIKE AND BLOODTHIRST ARE TALENTS, not trained abilities, so the
-- level in the table is the earliest a talent point can reach them and not a
-- promise that this character has. Spell:Known() asks the SPELLBOOK, which is
-- the only source that knows which tree was actually taken.
--
-- === EXECUTE AT LEVEL 1 IS WHAT THE TABLE SAYS ==========================
--
-- The chain reports BaseLevel 1 for Execute (20647), where vanilla learned it
-- at 24. That may be a real WoW Forever change or a missing level row; either
-- way this file does not decide. Spell:Known() asks the SPELLBOOK, which is the
-- only source that has been right so far -- the measurement that drove the
-- spellbook-first resolver was Life Tap reading BaseLevel 6 while IsSpellKnown
-- said false. If Execute is not learned, the branch simply never fires.
--
-- === STANCES ARE BOUND, AND STILL NOT DANCED ============================
--
-- The three stances are bound so that gui.lua can offer "keep me in this one".
-- What is still NOT done is stance DANCING -- swapping per ability, Battle for
-- Overpower, Defensive for Revenge -- because a swap costs the rage bar and a
-- priority list re-evaluated ten times a second would thrash it. Doing that
-- properly needs a stance model that commits for a few seconds and a readable
-- proc; we have neither. Overpower and Revenge are bound anyway and simply fail
-- in the wrong stance, which is visible rather than silent.
--
-- === DELIBERATELY ABSENT ================================================
--
--   * Taunt (10), Mocking Blow (16), Challenging Shout (26): threat tools for
--     pulling a mob off someone else. That needs the nameplate attacker model
--     the mage bundle carries and this bundle does not, so a setting for them
--     would be a box with nothing behind it.
--   * Shield Block (16): a pure tanking cooldown. Shield Bash and Shield Wall
--     are bound instead, both behind an off-hand check that FAILS OPEN -- an
--     unreadable off hand tries the cast and lets the client refuse it.
--   * Disarm (18), Berserker Stance's Pummel aside: Disarm is situational
--     against a specific mob rather than a rotation step, and nothing here can
--     tell a weapon-using elite from anything else.
--   * Commanding Shout (a Forever rune, no level row): whether it shares a slot
--     with Battle Shout on this build has not been measured, and passing it as
--     an `extra` on the wrong guess would suppress Battle Shout entirely.
--   * Shield Slam (40): needs a shield AND the Protection tree; the same
--     off-hand argument as Shield Wall, with a talent on top.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Warrior levelling cannot load: AA.Classic is unavailable, and this bundle "
            .. "needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

ns.spells = C.Spells({
    heroicStrike = "Heroic Strike",
    execute      = "Execute",
    rend         = "Rend",
    charge       = "Charge",
    thunderClap  = "Thunder Clap",
    cleave       = "Cleave",
    slam         = "Slam",
    overpower    = "Overpower",
    revenge      = "Revenge",
    sunderArmor  = "Sunder Armor",
    demoShout    = "Demoralizing Shout",
    battleShout  = "Battle Shout",
    bloodrage    = "Bloodrage",
    hamstring    = "Hamstring",
    victoryRush  = "Victory Rush",

    -- Stances. Single rank each, so Id() is the whole story and the active
    -- stance can be compared against it (actor.lua reads the stance bar).
    battleStance     = "Battle Stance",
    defensiveStance  = "Defensive Stance",
    berserkerStance  = "Berserker Stance",

    -- Gap closer, generators and the bigger hits, all level-gated by Known().
    intercept        = "Intercept",
    berserkerRage    = "Berserker Rage",
    whirlwind        = "Whirlwind",
    mortalStrike     = "Mortal Strike",
    bloodthirst      = "Bloodthirst",

    -- Interrupts. Shield Bash wants a shield, Pummel wants Berserker Stance.
    shieldBash       = "Shield Bash",
    pummel           = "Pummel",

    -- The panic buttons.
    retaliation      = "Retaliation",
    shieldWall       = "Shield Wall",
    intimidatingShout = "Intimidating Shout",
})

-- === SAY WHICH NAMES HAVE NO RANK CHAIN AT ALL ==========================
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
        AA.Log:Warn("Rotation", "Warrior levelling: no rank chain on this build for %s, "
            .. "so those branches can never fire.", table.concat(missing, ", "))
    end
end

return ns.spells
