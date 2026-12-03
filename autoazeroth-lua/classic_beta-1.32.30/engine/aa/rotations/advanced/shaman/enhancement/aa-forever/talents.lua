-- Enhancement Shaman (Forever) -- talents.lua
--
-- LOADS FIRST, after spells.lua. Pure data: the recommended talent builds for this
-- spec in WoW: Forever (classic_beta), one point per level from level 10 to the
-- level 60 cap (51 points).
--
-- SOURCE. Method WoW Forever class guide (patch 1.60.1, updated 12 Nov 2026):
-- https://www.method.gg/wow-forever/class-guides/enhancement-shaman/talents . The page embeds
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
    class = "SHAMAN", tree = 1082, spec = 2, specName = "Enhancement",
    pointsAtCap = 51, firstPointLevel = 10,
    builds = {
        { key = "recommended", title = "Recommended", split = "17/34/0",
          note = "Method's default loadout when the Restoration tree's mana regeneration is not needed.",
          picks = {
              {104753,1}, {104753,2}, {104753,3}, {104753,4}, {104753,5}, {104755,1}, {104755,2}, {104755,3},
              {104756,1}, {104756,2}, {104749,1}, {104750,1}, {104750,2}, {104750,3}, {104756,3}, {104743,1},
              {104747,1}, {104747,2}, {104747,3}, {104747,4}, {104742,1}, {104742,2}, {104745,1}, {104744,1},
              {104744,2}, {104741,1}, {104741,2}, {104741,3}, {104741,4}, {104741,5}, {104740,1}, {104772,1},
              {104772,2}, {104772,3}, {104772,4}, {104772,5}, {104769,1}, {104769,2}, {104769,3}, {104770,1},
              {104770,2}, {104768,1}, {104770,3}, {104767,1}, {104767,2}, {104767,3}, {104764,1}, {104764,2},
              {104747,5}, {104756,4}, {104756,5},
          },
          -- Thundering Strikes 5; Mental Dexterity 3; Ancestral Knowledge 5; Shamanistic Focus 1; Elemental Weapons 3; Stormstrike 1; Flurry 5; Improved Stormstrike 2; Spirit Weapons 1; Mental Quickness 2; Maelstrom Weapon 5; Rage of the Farseer 1; Concussion 5; Elemental Devastation 3; Call of Flame 3; Elemental Focus 1; Reverberation 3; Trial by Fire 2
        },
        { key = "hit_regen", title = "Extra Hit and Mana Regen", split = "11/32/8",
          note = "Method's variant: Tidal Focus (5 percent hit) and Mindfulness (continued mana regeneration in combat), then the Elemental tree as normal.",
          picks = {
              {104753,1}, {104753,2}, {104753,3}, {104753,4}, {104753,5}, {104755,1}, {104755,2}, {104755,3},
              {104756,1}, {104756,2}, {104749,1}, {104750,1}, {104750,2}, {104750,3}, {104756,3}, {104743,1},
              {104747,1}, {104747,2}, {104747,3}, {104747,4}, {104742,1}, {104745,1}, {104742,2}, {104729,1},
              {104729,2}, {104729,3}, {104729,4}, {104729,5}, {104734,1}, {104734,2}, {104734,3}, {104744,1},
              {104744,2}, {104741,1}, {104741,2}, {104741,3}, {104741,4}, {104741,5}, {104740,1}, {104747,5},
              {104772,1}, {104772,2}, {104772,3}, {104772,4}, {104772,5}, {104769,1}, {104769,2}, {104769,3},
              {104770,1}, {104770,2}, {104768,1},
          },
          -- Thundering Strikes 5; Mental Dexterity 3; Ancestral Knowledge 3; Shamanistic Focus 1; Elemental Weapons 3; Stormstrike 1; Flurry 5; Improved Stormstrike 2; Spirit Weapons 1; Tidal Focus 5; Mindfulness 3; Mental Quickness 2; Maelstrom Weapon 5; Rage of the Farseer 1; Concussion 5; Elemental Devastation 3; Call of Flame 2; Elemental Focus 1
        },
    },
}

return ns.talents
