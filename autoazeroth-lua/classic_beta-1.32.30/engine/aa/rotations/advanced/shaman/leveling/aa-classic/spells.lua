-- Shaman Levelling (Classic) -- spells.lua
--
-- EVERY SPELL IS NAMED, NOT NUMBERED. On Classic an id is one RANK, and this
-- character is levelling from 1. AA.Classic resolves a name to the best rank the
-- SPELLBOOK confirms, re-resolved on every read, so nothing here mentions a rank
-- and nothing goes stale. It also means a spell learned at level 20 simply
-- starts working the moment it is trained -- Spell:Known() gates each branch, so
-- an unlearned spell is a branch that does not fire, not an error.
--
-- === EVERY NAME BELOW WAS CHECKED AGAINST THIS BUILD ====================
--
-- Not from retail and not from memory. Each key was matched against
-- AA.ClassSpells.SHAMAN in aa/data/classic_beta/class_spells.lua, which is
-- generated from build_69913 (WoW Forever 1.60) own DB2 -- SkillLineAbility plus
-- ClassMask for who can learn it, SpellLevels.BaseLevel for when. All 55 names
-- bound below are keys in that table; the level each one unlocks is written
-- beside it so a reader can see which branches this bundle can actually reach.
--
-- === THREE NAMES ARE DELIBERATELY ABSENT ================================
--
--   Stormstrike      -- NOT A KEY IN class_spells (a TALENT, and talents are not in
--                       SkillLineAbility, so it has no name chain to resolve). It is
--                       bound BY ID below, stormstrike = 17364: the id is the one
--                       aa/data/classic_beta/talent_builds.lua gives the Enhancement
--                       talent "Stormstrike" (spec 2, row 4, col 3, one rank). Known()
--                       is false until the talent is learned, so the rung is inert
--                       for anyone without it.
--   Fire Nova Totem  -- does not exist on this build. FIRE NOVA IS A SPELL HERE,
--                       not a totem: ["Fire Nova"] = {{12,408341},{22,408342},
--                       ...}, i.e. a five-rank ability trained from level 12. It
--                       still needs a fire totem on the field to detonate, which
--                       is why the guide pairs it with Searing Totem and why
--                       actor.lua gates it on one being down.
--   Windfury Attack  -- the proc, not a castable. Windfury WEAPON is the imbue
--                       and it is bound; the attack it procs is not a button.
--
-- === check_dead_spells CANNOT SEE THIS FILE. DO NOT CITE IT HERE ========
--
-- tools/check_dead_spells.py reports "clean" for this bundle and that result is
-- VACUOUS, so it must not be offered as evidence that every name below is
-- dispatched. Its RE_DECL only recognises a declaration whose right-hand side is a
-- CALL -- `Foo = spell(123, {...})`. This file uses the classic dialect, a bare
-- string inside C.Spells({...}), so the tool finds ZERO declarations here and then
-- has nothing to report. The same blind spot covers every classic bundle, model
-- mage included; it is not a shaman regression.
--
-- What it would have found if it could see: twenty names below have no S.<key>
-- reference in actor.lua at all. Every one of them is deliberate and argued
-- individually in the actor.lua header, and they are load-bearing here for the
-- rank-chain warning loop at the foot of this file -- but the argument is PROSE,
-- not a gate pass, and the difference matters. Note too that the warning loop
-- iterates ns.spells, so once the tool learns this dialect it must not count that
-- loop as a dispatch, or it would launder every classic bundle straight through.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Shaman levelling cannot load: AA.Classic is unavailable, and this bundle "
            .. "needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

-- NO { face = false } ANYWHERE IN HERE, and that is not an oversight. The
-- framework only turns the character when the cast has a token other than
-- "player" (see Spell:Cast), and every self-centred shaman spell -- every totem,
-- every imbue, every shield, Fire Nova, Ghost Wolf -- is cast with Cast(player).
-- The mage bundle needs the opt-out because Arcane Explosion is cast at the
-- player while the mage is targeting an enemy; nothing here has that shape.
ns.spells = C.Spells({
    -- === DIRECT DAMAGE AND SHOCKS =======================================
    -- Lightning Bolt is the PULL, not the rotation. The guide is explicit:
    -- "You can easily use shocks or Lightning Bolt to pull in targets from far
    -- away during solo leveling and then just utilize your strong auto
    -- attacks." Enhancement damage at this level is the weapon swing.
    -- 10 REAL RANKS, 20 TABLE ROWS. The chain in aa/data/classic_beta/
    -- class_spells.lua pairs every rank with a second id at the same level --
    -- {1,403},{1,408439}, {8,529},{8,408440}, ... through 56 -- which are the rune
    -- Overload variants. So the rank count is the number of distinct LEVELS, ten,
    -- and the earlier "11 ranks" was neither the ranks nor the rows. A paired-id
    -- chain is unusual enough to be worth writing down: RankIds() and BuffMissing()
    -- walk all 20 ids, which is what we want -- an Overload is still the spell.
    lightningBolt       = "Lightning Bolt",          -- 1, 10 ranks (20 rows)
    chainLightning      = "Chain Lightning",         -- 32
    -- The shocks are instant, so they are what a melee character can afford:
    -- no cast time means no lost swing. They share ONE cooldown in vanilla,
    -- which is why the actor treats them as a single rung rather than three.
    earthShock          = "Earth Shock",             -- 4, also the interrupt
    flameShock          = "Flame Shock",             -- 10, the only dot
    frostShock          = "Frost Shock",             -- 20, the runner-catcher
    -- Fire Nova needs a FIRE TOTEM on the field; see the header.
    fireNova            = "Fire Nova",               -- 12
    -- Rune abilities. BaseLevel 0 in the table means "as soon as the rune is
    -- engraved", which on this build is well before 20 -- so these are live
    -- branches for a level-20 character, not far-future ones.
    moltenBlast         = "Molten Blast",            -- 0 (rune)
    lavaLash            = "Lava Lash",               -- 0 (rune)
    -- Enhancement talent, fixed id from talent_builds.lua (see the header).
    stormstrike         = 17364,
    lavaBurst           = "Lava Burst",              -- 40 (rune)

    -- === SHIELDS: ONE SLOT, THREE SPELLS ================================
    -- They overwrite each other, so gui.lua offers a dropdown and the actor
    -- checks all three ranks with BuffMissing(..., extra).
    lightningShield     = "Lightning Shield",        -- 8
    waterShield         = "Water Shield",            -- 20 (rune)
    earthShield         = "Earth Shield",            -- 0 (rune)

    -- === WEAPON IMBUES: ALSO ONE SLOT ===================================
    -- The enhancement damage source at low level. The guide: "Use Rockbiter
    -- Weapon (slow 2-Handed Weapons) or Flametongue Weapon (fast 1-Handed
    -- Weapons)". All four are BaseLevel 0 except Windfury, which is 30.
    rockbiter           = "Rockbiter Weapon",        -- 0
    flametongueWeapon   = "Flametongue Weapon",      -- 0
    frostbrandWeapon    = "Frostbrand Weapon",       -- 0
    windfuryWeapon      = "Windfury Weapon",         -- 30

    -- === TOTEMS: FOUR SLOTS, ONE PER ELEMENT ============================
    --
    -- The element assignments below are vanilla's and two of them read wrong
    -- until you check: FROST Resistance Totem is a FIRE totem and FIRE
    -- Resistance Totem is a WATER totem. Getting that backwards would put two
    -- totems in one slot and silently cancel the one the user actually wanted.
    --
    -- EARTH
    stoneskinTotem      = "Stoneskin Totem",         -- 4
    strengthOfEarthTotem = "Strength of Earth Totem", -- 10
    stoneclawTotem      = "Stoneclaw Totem",         -- 8
    earthbindTotem      = "Earthbind Totem",         -- 6
    tremorTotem         = "Tremor Totem",            -- 18
    -- FIRE
    searingTotem        = "Searing Totem",           -- 10
    magmaTotem          = "Magma Totem",             -- 26
    flametongueTotem    = "Flametongue Totem",       -- 28
    frostResistanceTotem = "Frost Resistance Totem", -- 24 (fire element)
    -- WATER
    healingStreamTotem  = "Healing Stream Totem",    -- 20
    manaSpringTotem     = "Mana Spring Totem",       -- 26
    manaTideTotem       = "Mana Tide Totem",         -- 40
    poisonCleansingTotem = "Poison Cleansing Totem", -- 22
    diseaseCleansingTotem = "Disease Cleansing Totem", -- 38
    fireResistanceTotem = "Fire Resistance Totem",   -- 28 (water element)
    -- AIR
    windfuryTotem       = "Windfury Totem",          -- 32
    graceOfAirTotem     = "Grace of Air Totem",      -- 42
    windwallTotem       = "Windwall Totem",          -- 36
    groundingTotem      = "Grounding Totem",         -- 30
    natureResistanceTotem = "Nature Resistance Totem", -- 30
    sentryTotem         = "Sentry Totem",            -- 34

    -- === HEALING ========================================================
    -- The guide, on why a DPS spec still binds these: "you can always utilize
    -- your healing spells to either support your healer in a dungeon or to
    -- quickly convert mana into health during a tough solo adventure."
    healingWave         = "Healing Wave",            -- 1, 10 ranks
    lesserHealingWave   = "Lesser Healing Wave",     -- 20
    chainHeal           = "Chain Heal",              -- 40
    riptide             = "Riptide",                 -- 40 (rune)
    ancestralSpirit     = "Ancestral Spirit",        -- 12, out of combat only

    -- === UTILITY ========================================================
    purge               = "Purge",                   -- 12
    ghostWolf           = "Ghost Wolf",              -- 20
    -- BOUND BUT NOT DRIVEN. Each one is here so it resolves and so the load
    -- check below can report it, and each is left out of the rotation for a
    -- reason given in actor.lua's header -- not because it was forgotten.
    curePoison          = "Cure Poison",             -- 16
    cureDisease         = "Cure Disease",             -- 22
    waterBreathing      = "Water Breathing",         -- 0
    waterWalking        = "Water Walking",           -- 0
    farSight            = "Far Sight",               -- 0
    astralRecall        = "Astral Recall",           -- 0
    reincarnation       = "Reincarnation",           -- 30
    totemicRecall       = "Totemic Recall",          -- 20
    totemicProjection   = "Totemic Projection",      -- 22
    callOfTheElements   = "Call of the Elements",    -- 20
    spiritOfTheAlpha    = "Spirit of the Alpha",     -- 0 (rune)
})

-- === SAY WHICH NAMES HAVE NO RANK CHAIN AT ALL ==========================
--
-- Everything above was verified against the generated table at authoring time,
-- but the client is what it is at RUN time -- a patch can rename a spell under
-- us, which is exactly what happened to the warlock's Curse of Agony. One line
-- at load costs nothing and turns a silent dead branch into a visible one.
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
        AA.Log:Warn("Rotation", "Shaman levelling: no rank chain on this build for %s, "
            .. "so those branches can never fire.", table.concat(missing, ", "))
    end
end

return ns.spells
