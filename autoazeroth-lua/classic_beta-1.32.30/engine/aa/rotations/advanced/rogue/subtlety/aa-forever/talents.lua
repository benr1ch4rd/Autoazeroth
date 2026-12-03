-- talents.lua -- Method WoW Forever recommended talent builds, Rogue Subtlety.
--
-- SOURCE: https://www.method.gg/wow-forever/class-guides/subtlety-rogue/talents (patch 1.60.1, updated 4 Nov 2026,
-- 'beta build; everything is subject to change'). The guide embeds each build as a
-- Method talent string; they were DECODED with the site's own ForeverTalents.min.js
-- rules and ForeverTalentsData-1.60.1-2nov.json (51 points each = levels 10..60),
-- then every pick was replayed against the tree's max-rank and prerequisite rules and
-- cross-checked against AA.ClassicTalentBuilds.ROGUE.nodes (aa/data/classic_beta/
-- talent_builds.lua, client TraitNode tables). An unknown node, rank mismatch or
-- order/rank disagreement aborted generation. Tier (5 points per row) deviations in the
-- guide's own pick ORDER are annotated per build below, not silently fixed.
--
-- SHAPE is the same as AA.ClassicTalentBuilds.ROGUE.builds: picks are ordered, one
-- point per level from 10, each { nodeID, rankAfterThisPoint }. split is Assassination/
-- Combat/Subtlety points. This file is DATA ONLY: it is not in load_order and nothing
-- loads it; the owner's talent tooling may read it by path.
local _, _, ns = ...
local T = { class = "ROGUE", tree = 1111, spec = 3, specName = "Subtlety", points = 51, firstLevel = 10, builds = {
    { key = "assa_hemorrhage", label = "Assa Hemorrhage", default = true, split = "16/5/30",
      methodString = "CAdBAAAAAAAAAAAAAAAAAAAAAMAzY8AzAAMGzMmZmZmBDA;uuuuukkkggfqqqnpnnoohjOOOOObbbNNIIAAAddmmmlllllKMNH",
      picks = {
        {105760,1}, {105760,2}, {105760,3}, {105760,4}, {105760,5}, {105749,1},
        {105749,2}, {105749,3}, {105745,1}, {105745,2}, {105743,1}, {105755,1},
        {105755,2}, {105755,3}, {105752,1}, {105754,1}, {105752,2}, {105752,3},
        {105753,1}, {105753,2}, {105746,1}, {105748,1}, {105722,1}, {105722,2},
        {105722,3}, {105722,4}, {105722,5}, {105739,1}, {105739,2}, {105739,3},
        {105721,1}, {105721,2}, {105716,1}, {105716,2}, {105708,1}, {105708,2},
        {105708,3}, {105741,1}, {105741,2}, {105751,1}, {105751,2}, {105751,3},
        {105750,1}, {105750,2}, {105750,3}, {105750,4}, {105750,5}, {105718,1},
        {105720,1}, {105721,3}, {105715,1},
      },
    },
    { key = "tri_spec_eviscerate", label = "Tri-Spec Eviscerate", default = false, split = "11/19/21",
      methodString = "CAdBAAAAAAAAAAAAAAAAAAAAAMAAzAGMzMGjhxFMzMMjBA;uuuuukkkmmfqqqnpnnoohAAAOOOOObbbddZZZaaYYattwNNNUUU",
      picks = {
        {105760,1}, {105760,2}, {105760,3}, {105760,4}, {105760,5}, {105749,1},
        {105749,2}, {105749,3}, {105751,1}, {105751,2}, {105743,1}, {105755,1},
        {105755,2}, {105755,3}, {105752,1}, {105754,1}, {105752,2}, {105752,3},
        {105753,1}, {105753,2}, {105746,1}, {105708,1}, {105708,2}, {105708,3},
        {105722,1}, {105722,2}, {105722,3}, {105722,4}, {105722,5}, {105739,1},
        {105739,2}, {105739,3}, {105741,1}, {105741,2}, {105737,1}, {105737,2},
        {105737,3}, {105738,1}, {105738,2}, {105736,1}, {105736,2}, {105738,3},
        {105759,1}, {105759,2}, {108100,1}, {105721,1}, {105721,2}, {105721,3},
        {105730,1}, {105730,2}, {105730,3},
      },
    },
    { key = "death_mark", label = "Death Mark", default = false, split = "16/4/31",
      methodString = "CAdBAAAAAAAAAAAAAAAAAAAAAcBAzY8AzAAMGzMGzMzMDDDA;uuuuuggrrrfqqqnpnnoojhmmmOOOOONNNbbbKddAAIlllllIMxH",
      picks = {
        {105760,1}, {105760,2}, {105760,3}, {105760,4}, {105760,5}, {105745,1},
        {105745,2}, {105756,1}, {105756,2}, {105756,3}, {105743,1}, {105755,1},
        {105755,2}, {105755,3}, {105752,1}, {105754,1}, {105752,2}, {105752,3},
        {105753,1}, {105753,2}, {105748,1}, {105746,1}, {105751,1}, {105751,2},
        {105751,3}, {105722,1}, {105722,2}, {105722,3}, {105722,4}, {105722,5},
        {105721,1}, {105721,2}, {105721,3}, {105739,1}, {105739,2}, {105739,3},
        {105718,1}, {105741,1}, {105741,2}, {105708,1}, {105708,2}, {105716,1},
        {105750,1}, {105750,2}, {105750,3}, {105750,4}, {105750,5}, {105716,2},
        {105720,1}, {110866,1}, {105715,1},
      },
    },
} }
if type(ns) == "table" then ns.talents = T end
return T
