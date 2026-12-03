-- talents.lua -- Method WoW Forever recommended talent builds, Mage Arcane.
--
-- SOURCE: https://www.method.gg/wow-forever/class-guides/arcane-mage/talents (patch 1.60.1, updated
-- 9 Nov 2026). Each build is embedded in the page as a Method talent string (data-talent). It
-- was DECODED here two ways that agree: the part before ';' is the standard Blizzard trait
-- loadout export (version 2, header 152 bits, then one select/purchase/rank record per tree
-- node in ascending nodeID order); the part after ';' is the pick order, one character per
-- point, where the character indexes the ascending nodeID list through A-Z a-z 0-9. The two
-- were checked against each other (rank per node identical) and every pick was replayed
-- against the tier rule (5 points in a tree per row above) with zero violations. Node ids,
-- names, max ranks and rows are those of AA.ClassicTalentBuilds.MAGE.nodes
-- (aa/data/classic_beta/talent_builds.lua, client TraitNode tables, tree 1112).
--
-- 51 points each = levels 10..60 (the Forever cap). SHAPE matches
-- AA.ClassicTalentBuilds.MAGE.builds: picks are ordered, one point per level from 10, each
-- { nodeID, rankAfterThisPoint }. split is Arcane/Fire/Frost points. This file is DATA ONLY:
-- it is not in load_order and nothing loads it; talent tooling may read it by path.
--
-- NAME NOTE: Method's prose calls node 105795 "Accelerant"; the client table names it
-- "Improved Fireball" (spell 11069). Same node (5 ranks, row 1, Fire tree). Method's "Precision"
-- is node 105778 (spell 29438, "Elemental Precision" in class_spells.lua).
-- NOT CHECKED: parent-node arrows between nodes (the node table has row/col only), so
-- prerequisite arrows are unverified; the in-game trait UI is the authority on purchase order.
local _, _, ns = ...
local T = { class = "MAGE", tree = 1112, spec = 1, specName = "Arcane", points = 51, firstLevel = 10, builds = {
    { key = "arcane-pyro", label = "Arcane / Pyroblast", default = true, split = "32/16/3",
      methodString = "CocBAAAAAAAAAAAAAAAAAAAAAAAgBwgBzFMzMzYYGzYGD;yyyyyxxvvvvvuur0ooosssmlllllkkkjghhhhhgfffffbiiXPPP",
      -- final ranks: Arcane Power 1/1, Arcane Instability 3/3, Arcane Mind 5/5, Presence of Mind
      -- 1/1, Arcane Meditation 3/3, Arcane Blast 1/1, Arcane Impact 3/3, Missile Barrage 2/2,
      -- Arcane Concentration 5/5, Arcane Subtlety 2/2, Improved Channeling 5/5, Arcane Wrath
      -- 1/1, Heating Up 1/1, Pyroblast 1/1, Ignite 5/5, Improved Fireball 2/5, Incineration 5/5,
      -- Improved Fire Blast 2/2, Precision 3/3
      picks = {
        {105813,1}, {105813,2}, {105813,3}, {105813,4}, {105813,5}, {105812,1},
        {105812,2}, {105810,1}, {105810,2}, {105810,3}, {105810,4}, {105810,5},
        {105809,1}, {105809,2}, {105806,1}, {113627,1}, {105803,1}, {105803,2},
        {105803,3}, {105807,1}, {105807,2}, {105807,3}, {105801,1}, {105800,1},
        {105800,2}, {105800,3}, {105800,4}, {105800,5}, {105799,1}, {105799,2},
        {105799,3}, {105798,1}, {105795,1}, {105796,1}, {105796,2}, {105796,3},
        {105796,4}, {105796,5}, {105795,2}, {105794,1}, {105794,2}, {105794,3},
        {105794,4}, {105794,5}, {105790,1}, {105797,1}, {105797,2}, {105786,1},
        {105778,1}, {105778,2}, {105778,3},
      },
    },
    { key = "pure-arcane", label = "Pure Arcane", default = false, split = "38/10/3",
      methodString = "CocBAAAAAAAAAAAAAAAAAAAAAAAgBAAmxMzYGzMzYmZA;PPPyyyyyhhhhhgggggxxvvvvvuuttsssrooo0mlllllkkkjzzpp",
      -- final ranks: Arcane Power 1/1, Arcane Instability 3/3, Arcane Mind 5/5, Presence of Mind
      -- 1/1, Arcane Meditation 3/3, Improved Counterspell 2/2, Arcane Blast 1/1, Arcane Impact
      -- 3/3, Arcane Geometry 2/2, Missile Barrage 2/2, Arcane Concentration 5/5, Arcane Subtlety
      -- 2/2, Improved Channeling 5/5, Wand Specialization 2/2, Arcane Wrath 1/1, Improved
      -- Fireball 5/5, Incineration 5/5, Precision 3/3
      picks = {
        {105778,1}, {105778,2}, {105778,3}, {105813,1}, {105813,2}, {105813,3},
        {105813,4}, {105813,5}, {105796,1}, {105796,2}, {105796,3}, {105796,4},
        {105796,5}, {105795,1}, {105795,2}, {105795,3}, {105795,4}, {105795,5},
        {105812,1}, {105812,2}, {105810,1}, {105810,2}, {105810,3}, {105810,4},
        {105810,5}, {105809,1}, {105809,2}, {105808,1}, {105808,2}, {105807,1},
        {105807,2}, {105807,3}, {105806,1}, {105803,1}, {105803,2}, {105803,3},
        {113627,1}, {105801,1}, {105800,1}, {105800,2}, {105800,3}, {105800,4},
        {105800,5}, {105799,1}, {105799,2}, {105799,3}, {105798,1}, {105815,1},
        {105815,2}, {105804,1}, {105804,2},
      },
    },
} }
if type(ns) == "table" then ns.talents = T end
return T
