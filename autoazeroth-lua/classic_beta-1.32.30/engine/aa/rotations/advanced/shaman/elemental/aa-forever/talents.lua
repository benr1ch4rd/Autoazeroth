-- Elemental Shaman (Forever) -- talents.lua
--
-- LOADS FIRST, after spells.lua. Pure data: the recommended talent builds for this
-- spec in WoW: Forever (classic_beta), one point per level from level 10 to the
-- level 60 cap (51 points).
--
-- SOURCE. Method WoW Forever class guide (patch 1.60.1, updated 12 Nov 2026):
-- https://www.method.gg/wow-forever/class-guides/elemental-shaman/talents . The page embeds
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
    class = "SHAMAN", tree = 1082, spec = 1, specName = "Elemental",
    pointsAtCap = 51, firstPointLevel = 10,
    builds = {
        { key = "standard", title = "Standard (Single Target)", split = "31/9/11",
          note = "Method's standard single-target loadout; almost every point is locked in.",
          picks = {
              {104772,1}, {104772,2}, {104772,3}, {104772,4}, {104772,5}, {104771,1}, {104771,2}, {104771,3},
              {104770,1}, {104770,2}, {104768,1}, {104770,3}, {104773,1}, {104773,2}, {104773,3}, {104763,1},
              {104763,2}, {104763,3}, {104773,4}, {104773,5}, {104759,1}, {104759,2}, {104759,3}, {104760,1},
              {104762,1}, {104766,1}, {104766,2}, {104766,3}, {104766,4}, {104766,5}, {104758,1}, {104729,1},
              {104729,2}, {104729,3}, {104729,4}, {104729,5}, {104734,1}, {104734,2}, {104734,3}, {104735,1},
              {104735,2}, {104732,1}, {104753,1}, {104753,2}, {104753,3}, {104753,4}, {104753,5}, {104756,1},
              {104756,2}, {104756,3}, {104756,4},
          },
          -- Concussion 5; Elemental Alacrity 3; Call of Flame 3; Elemental Focus 1; Convection 5; Eye of the Storm 3; Lightning Overload 3; Call of Thunder 1; Earthbound 1; Elemental Fury 5; Lightning Mastery 1; Tidal Focus 5; Mindfulness 3; Totemic Focus 2; Water Shield 1; Thundering Strikes 5; Ancestral Knowledge 4
        },
        { key = "fire_nova", title = "Fire Nova", split = "31/9/11",
          note = "Method's alternative: Trial by Fire and Elemental Reach for Fire Nova damage and cooldown. Better into packs, hungrier for mana.",
          picks = {
              {104772,1}, {104772,2}, {104772,3}, {104772,4}, {104772,5}, {104771,1}, {104771,2}, {104771,3},
              {104770,1}, {104770,2}, {104768,1}, {104770,3}, {104773,1}, {104773,2}, {104773,3}, {104764,1},
              {104764,2}, {104773,4}, {104773,5}, {104762,1}, {104759,1}, {104759,2}, {104759,3}, {104760,1},
              {104761,1}, {104766,1}, {104766,2}, {104766,3}, {104766,4}, {104766,5}, {104758,1}, {104729,1},
              {104729,2}, {104729,3}, {104729,4}, {104729,5}, {104734,1}, {104734,2}, {104734,3}, {104735,1},
              {104735,2}, {104732,1}, {104756,1}, {104756,2}, {104756,3}, {104756,4}, {104756,5}, {104753,1},
              {104753,2}, {104753,3}, {104753,4},
          },
          -- Concussion 5; Elemental Alacrity 3; Call of Flame 3; Elemental Focus 1; Convection 5; Trial by Fire 2; Earthbound 1; Lightning Overload 3; Call of Thunder 1; Elemental Reach 1; Elemental Fury 5; Lightning Mastery 1; Tidal Focus 5; Mindfulness 3; Totemic Focus 2; Water Shield 1; Ancestral Knowledge 5; Thundering Strikes 4
        },
    },
}

return ns.talents
