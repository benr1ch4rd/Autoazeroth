-- talents.lua -- Method WoW Forever recommended talent builds, Mage Frost.
--
-- SOURCE: https://www.method.gg/wow-forever/class-guides/frost-mage/talents (patch 1.60.1, updated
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
local T = { class = "MAGE", tree = 1112, spec = 3, specName = "Frost", points = 51, firstLevel = 10, builds = {
    { key = "coc-meditation", label = "CoC + Meditation (Raid)", default = true, split = "18/0/33",
      methodString = "CocBAAAAAAAAAAAAAAAAAAAAAMzMzMz8AwMDAAAMD8AmZMA;QQQQQPPPOOOOOFJIIHGGGDDDECCBBBBBAzznnnxxwwvvvvvtooo",
      -- final ranks: Arcane Resilience 3/3, Arcane Meditation 3/3, Arcane Geometry 1/2, Arcane
      -- Concentration 5/5, Magic Absorption 2/2, Arcane Subtlety 2/2, Wand Specialization 2/2,
      -- Ice Barrier 1/1, Winter's Chill 5/5, Fingers of Frost 2/2, Improved Cone of Cold 3/3,
      -- Cold Snap 1/1, Ice Lance 1/1, Shatter 3/3, Ice Block 1/1, Arctic Reach 2/2, Improved
      -- Blizzard 1/3, Ice Shards 5/5, Precision 3/3, Improved Frostbolt 5/5
      picks = {
        {105779,1}, {105779,2}, {105779,3}, {105779,4}, {105779,5}, {105778,1},
        {105778,2}, {105778,3}, {105777,1}, {105777,2}, {105777,3}, {105777,4},
        {105777,5}, {105767,1}, {105771,1}, {105770,1}, {105770,2}, {105769,1},
        {105768,1}, {105768,2}, {105768,3}, {105765,1}, {105765,2}, {105765,3},
        {105766,1}, {105764,1}, {105764,2}, {105763,1}, {105763,2}, {105763,3},
        {105763,4}, {105763,5}, {105762,1}, {105815,1}, {105815,2}, {105802,1},
        {105802,2}, {105802,3}, {105812,1}, {105812,2}, {105811,1}, {105811,2},
        {105810,1}, {105810,2}, {105810,3}, {105810,4}, {105810,5}, {105808,1},
        {105803,1}, {105803,2}, {105803,3},
      },
    },
    { key = "incineration-st", label = "Incineration Pure ST", default = false, split = "14/5/32",
      methodString = "CocBAAAAAAAAAAAAAAAAAAAAAMzYmZYMmZAAgBAYGzA;yyyyyxxvvuuvvvhhhhhQQQQQPPPOOOOOFKKKHGGGECCMMBBBBBA",
      -- final ranks: Missile Barrage 2/2, Arcane Concentration 5/5, Arcane Subtlety 2/2,
      -- Improved Channeling 5/5, Incineration 5/5, Ice Barrier 1/1, Winter's Chill 5/5, Fingers
      -- of Frost 2/2, Cold Snap 1/1, Ice Lance 1/1, Shatter 3/3, Ice Block 1/1, Frost Channeling
      -- 3/3, Improved Frost Nova 2/2, Ice Shards 5/5, Precision 3/3, Improved Frostbolt 5/5
      picks = {
        {105813,1}, {105813,2}, {105813,3}, {105813,4}, {105813,5}, {105812,1},
        {105812,2}, {105810,1}, {105810,2}, {105809,1}, {105809,2}, {105810,3},
        {105810,4}, {105810,5}, {105796,1}, {105796,2}, {105796,3}, {105796,4},
        {105796,5}, {105779,1}, {105779,2}, {105779,3}, {105779,4}, {105779,5},
        {105778,1}, {105778,2}, {105778,3}, {105777,1}, {105777,2}, {105777,3},
        {105777,4}, {105777,5}, {105767,1}, {105772,1}, {105772,2}, {105772,3},
        {105769,1}, {105768,1}, {105768,2}, {105768,3}, {105766,1}, {105764,1},
        {105764,2}, {105775,1}, {105775,2}, {105763,1}, {105763,2}, {105763,3},
        {105763,4}, {105763,5}, {105762,1},
      },
    },
    { key = "dungeon-blend", label = "Dungeon AoE + ST Blend", default = false, split = "9/5/37",
      methodString = "CocBAAAAAAAAAAAAAAAAAAAAAMzMzMjZ8AmZAAgBAYYGA;yyyyyxxuuPPPQQQQQOOOOOKKKJJJFHGGGMDDDECCBBBBBAhhhhh",
      -- final ranks: Missile Barrage 2/2, Arcane Subtlety 2/2, Improved Channeling 5/5,
      -- Incineration 5/5, Ice Barrier 1/1, Winter's Chill 5/5, Fingers of Frost 2/2, Improved
      -- Cone of Cold 3/3, Cold Snap 1/1, Ice Lance 1/1, Shatter 3/3, Ice Block 1/1, Improved
      -- Blizzard 3/3, Frost Channeling 3/3, Improved Frost Nova 1/2, Ice Shards 5/5, Precision
      -- 3/3, Improved Frostbolt 5/5
      picks = {
        {105813,1}, {105813,2}, {105813,3}, {105813,4}, {105813,5}, {105812,1},
        {105812,2}, {105809,1}, {105809,2}, {105778,1}, {105778,2}, {105778,3},
        {105779,1}, {105779,2}, {105779,3}, {105779,4}, {105779,5}, {105777,1},
        {105777,2}, {105777,3}, {105777,4}, {105777,5}, {105772,1}, {105772,2},
        {105772,3}, {105771,1}, {105771,2}, {105771,3}, {105767,1}, {105769,1},
        {105768,1}, {105768,2}, {105768,3}, {105775,1}, {105765,1}, {105765,2},
        {105765,3}, {105766,1}, {105764,1}, {105764,2}, {105763,1}, {105763,2},
        {105763,3}, {105763,4}, {105763,5}, {105762,1}, {105796,1}, {105796,2},
        {105796,3}, {105796,4}, {105796,5},
      },
    },
} }
if type(ns) == "table" then ns.talents = T end
return T
