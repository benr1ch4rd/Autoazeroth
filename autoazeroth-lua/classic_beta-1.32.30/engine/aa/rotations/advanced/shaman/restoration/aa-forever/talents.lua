-- Restoration Shaman (Forever) -- talents.lua
--
-- LOADS FIRST, after spells.lua. Pure data: the recommended talent builds for this
-- spec in WoW: Forever (classic_beta), one point per level from level 10 to the
-- level 60 cap (51 points).
--
-- SOURCE. Method WoW Forever class guide (patch 1.60.1, updated 12 Nov 2026):
-- https://www.method.gg/wow-forever/class-guides/restoration-shaman/talents . The page embeds
-- each build as a data-talent string (loadout;order). The part after the semicolon is
-- the pick order: one letter per point, indexing the class's trait nodes sorted by
-- node id (the decode is in the page's own ForeverTalents.min.js). It was decoded
-- offline and every node id below is a key in AA.ClassicTalentBuilds.SHAMAN.nodes
-- (aa/data/classic_beta/talent_builds.lua), which was itself checked against the
-- client's TraitNode tables. Row gates (5 points per row above) and max ranks were
-- replayed point by point; no build breaks either.
--
-- SHAPE is the same as AA.ClassicTalentBuilds[class].builds so a consumer can read
-- either: picks = ordered { nodeID, rank }. split = Elemental/Enhancement/Restoration.
-- Nothing in the engine applies talents for the user today; the Build tab in gui.lua
-- prints these and the user spends the points.
local unlocker, AA, ns = ...

ns.talents = {
    class = "SHAMAN", tree = 1082, spec = 3, specName = "Restoration",
    pointsAtCap = 51, firstPointLevel = 10,
    builds = {
        { key = "deep_resto", title = "Deep Restoration", split = "0/5/46",
          note = "Method's only Restoration loadout: nearly the whole Restoration tree plus Ancestral Knowledge for intellect.",
          picks = {
              {104729,1}, {104729,2}, {104729,3}, {104729,4}, {104729,5}, {104734,1}, {104734,2}, {104734,3},
              {104735,1}, {104735,2}, {104732,1}, {104731,1}, {104731,2}, {104731,3}, {104735,3}, {104728,1},
              {104730,1}, {104730,2}, {104730,3}, {104730,4}, {104727,1}, {104727,2}, {104727,3}, {104726,1},
              {104730,5}, {104725,1}, {104725,2}, {104725,3}, {104725,4}, {104725,5}, {104724,1}, {104739,1},
              {104739,2}, {104739,3}, {104739,4}, {104739,5}, {104735,4}, {104735,5}, {104738,1}, {104738,2},
              {104738,3}, {104738,4}, {104738,5}, {104756,1}, {104756,2}, {104756,3}, {104756,4}, {104756,5},
              {104733,1}, {104733,2}, {104733,3},
          },
          -- Tidal Focus 5; Mindfulness 3; Totemic Focus 5; Water Shield 1; Ancestral Healing 3; Mana Tide Totem 1; Restorative Totems 5; Healing Way 3; Nature's Swiftness 1; Purification 5; Riptide 1; Improved Healing Wave 5; Tidal Mastery 5; Ancestral Knowledge 5; Healing Focus 3
        },
    },
}

return ns.talents
