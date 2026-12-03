-- talents.lua -- Method WoW Forever recommended talent builds, Rogue Combat.
--
-- SOURCE: https://www.method.gg/wow-forever/class-guides/combat-rogue/talents (patch 1.60.1, updated 4 Nov 2026,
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
local T = { class = "ROGUE", tree = 1111, spec = 2, specName = "Combat", points = 51, firstLevel = 10, builds = {
    { key = "sinister", label = "Sinister Strike Focused", default = true, split = "15/36/0",
      methodString = "CAdBAAAAAAAAAAAAAAAAAAAAAMAGj5CGzMzwMzMzAAghBG;ddAAAZZZaaaXYYttwRRUUUTSSSSS11QcccccOOOOObbbNNKMMII",
      picks = {
        {105741,1}, {105741,2}, {105708,1}, {105708,2}, {105708,3}, {105737,1},
        {105737,2}, {105737,3}, {105738,1}, {105738,2}, {105738,3}, {105735,1},
        {105736,1}, {105736,2}, {105759,1}, {105759,2}, {108100,1}, {105726,1},
        {105726,2}, {105730,1}, {105730,2}, {105730,3}, {105728,1}, {105727,1},
        {105727,2}, {105727,3}, {105727,4}, {105727,5}, {113635,1}, {113635,2},
        {105724,1}, {105740,1}, {105740,2}, {105740,3}, {105740,4}, {105740,5},
        {105722,1}, {105722,2}, {105722,3}, {105722,4}, {105722,5}, {105739,1},
        {105739,2}, {105739,3}, {105721,1}, {105721,2}, {105718,1}, {105720,1},
        {105720,2}, {105716,1}, {105716,2},
      },
    },
    { key = "backstab", label = "Backstab Focused", default = false, split = "13/33/5",
      methodString = "CAdBAAAAAAAAAAAAAAAAAAAAAMAGz4CGzMzgZMDAAYMcBG;AAAzzZZZLLLYYwRRUUUTSSSSScccc11QOOOOObbbNNIIuuuuucK",
      picks = {
        {105708,1}, {105708,2}, {105708,3}, {113398,1}, {113398,2}, {105737,1},
        {105737,2}, {105737,3}, {105719,1}, {105719,2}, {105719,3}, {105736,1},
        {105736,2}, {108100,1}, {105726,1}, {105726,2}, {105730,1}, {105730,2},
        {105730,3}, {105728,1}, {105727,1}, {105727,2}, {105727,3}, {105727,4},
        {105727,5}, {105740,1}, {105740,2}, {105740,3}, {105740,4}, {113635,1},
        {113635,2}, {105724,1}, {105722,1}, {105722,2}, {105722,3}, {105722,4},
        {105722,5}, {105739,1}, {105739,2}, {105739,3}, {105721,1}, {105721,2},
        {105716,1}, {105716,2}, {105760,1}, {105760,2}, {105760,3}, {105760,4},
        {105760,5}, {105740,5}, {105718,1},
      },
      -- NOTE: Method's own order breaks its editor's strict tier rule (5 points per row) at: level 23 Flawless Execution (had 13, rule wants 15); level 24 Weapon Expertise (had 14, rule wants 15); level 29 Blade Flurry (had 19, rule wants 20). Final ranks are unaffected; the client trait UI is the authority on purchase order.
    },
} }
if type(ns) == "table" then ns.talents = T end
return T
