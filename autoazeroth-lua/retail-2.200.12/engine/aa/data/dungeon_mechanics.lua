-- aa/data/dungeon_mechanics.lua
-- CURATED dungeon mechanic overrides. HAND-EDITED ON PURPOSE -- this is the one
-- file in the areatrigger stack that is NOT generated, and it must stay that way.
--
-- === WHY THIS EXISTS =====================================================
--
-- Owner, 2026-09-06: "Murder row.. throw axe from boss, that needs to be dropped
-- on top of the boss, that's a debuff we get and must drop".
--
-- aa/data/areatriggers_pve_catalog.lua derives `mechanic` from the spell tooltip
-- and the Dungeon Journal, and for Axe Toss it derived `avoid` from:
--     "at the location of a random player inflicting $s1 Chaos damage to
--      players within $a yds of the impact"
-- That sentence is TRUE and the classification is still WRONG, because the
-- tooltip says WHERE THE ABILITY LANDS and never says WHERE YOU SHOULD STAND.
-- No amount of better parsing recovers the second thing: it is not in the data.
-- It is fight knowledge, and the owner is the authority on it
-- (MEMORY: retail-mechanics-owner-authoritative).
--
-- === WHAT A `drop` ACTUALLY NEEDS ========================================
--
-- The owner's original three-way split was avoid / soak / drop, where drop meant
-- "run away from team, go to the edge of the map". Axe Toss is also a drop --
-- a debuff we carry that lands where we stand -- but the correct destination is
-- the OPPOSITE: stack it ON THE BOSS. Same mechanic, inverted movement. So a
-- drop is not complete without a DESTINATION:
--
--   dropTo = "away"  -- away from the group. The default when unstated.
--   dropTo = "edge"  -- specifically the map edge, further than "away".
--   dropTo = "boss"  -- stack it on the boss / the current target.
--
-- Getting this backwards is not a partial miss. Running to the map edge with an
-- axe that should have landed on the boss is the same failure as standing in a
-- soak: the mechanic resolves in the worst possible place.
--
-- === PRECEDENCE ==========================================================
--
-- This table WINS over everything derived. AA.Danger consults it first; the
-- generated catalog, the DB2 class and the tooltip-derived class all sit below
-- it. Every row carries `by` and `on` so a reader can see whose knowledge it is
-- and when it was recorded -- the same provenance discipline the rest of the
-- stack now follows.
--
-- === RULES FOR ADDING A ROW ==============================================
--
--   * Only add what someone ACTUALLY KNOWS. An empty table is honest; a guessed
--     dropTo sends the bot to the wrong end of the room.
--   * Key by SPELL ID, the id the LIVE object reports (OM:LiveTriggerSpell).
--     Where an ability is known under more than one id, list ALL of them --
--     they are cheap, and it removes the need to guess which one appears live.
--   * `note` is for humans. Say what the mechanic is, not what the code does.
local Host, AA = ...

AA.DungeonMechanics = {

    -- Murder Row / Xathuux the Annihilator -- Axe Toss.
    --
    -- BOTH ids are listed deliberately. The journal catalog carries 1214663 and
    -- LittleWigs carries 1214637, same name and same boss, and we do not yet
    -- know which one a live trigger reports. Covering both costs one row and
    -- removes a guess; if the live capture later shows only one, the other does
    -- no harm.
    --
    -- The derived catalog says `avoid` from a tooltip that describes the impact.
    -- The owner says it is a debuff you carry and land ON THE BOSS.
    [1214663] = {
        mechanic = "drop", detect = "aura", dropTo = "boss",
        note = "Axe Toss: debuff on a player; stand on the boss so it lands there.",
        by = "owner", on = "2026-09-06",
    },
    [1214637] = {
        mechanic = "drop", detect = "aura", dropTo = "boss",
        note = "Axe Toss: debuff on a player; stand on the boss so it lands there.",
        by = "owner", on = "2026-09-06",
    },
}
