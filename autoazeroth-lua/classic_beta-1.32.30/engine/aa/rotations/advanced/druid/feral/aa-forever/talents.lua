-- Feral Druid DPS (AA Forever) -- talents.lua
--
-- The recommended talent build(s) for this rotation. DATA ONLY: the Build tab in gui.lua renders it
-- and nothing in the rotation reads it. Classic Forever has no spec ids (client-api.md [CBAPI-11]), so
-- a build is a list of trait-tree nodes with ranks, the shape of aa/data/classic_beta/talent_builds.lua.
--
-- SOURCE: Method WoW Forever Druid guide, https://www.method.gg/wow-forever/class-guides/feral-dps-druid/talents
-- (patch 1.60.1, last updated 4 Nov 2026). The page embeds each build as a loadout string
-- (data-talent): version 2, a Blizzard-style bit stream over the druid tree's nodes in ascending node-id
-- order. It was decoded here and every rank checked against the node table in talent_builds.lua
-- (maxRanks, tree 1089, the client's TraitNode data): each build spends exactly 51 points, the vanilla
-- level-60 total (one point per level from 10, matching the 50-pick Polestar levelling builds that stop at 59).
-- Picks are ordered by tree and row, NOT by the order to spend points in.
--
-- importString is Method's own string; whether Forever's in-game import box accepts it is UNVERIFIED.
local unlocker, AA, ns = ...

ns.talents = {
    class = "DRUID",
    tree = 1089,
    level = 60,
    points = 51,
    source = "Method WoW Forever, feral-dps-druid, patch 1.60.1, 4 Nov 2026",
    order = { "mono", "hybrid" },
    builds = {
        mono = {
            label = "Mono Cat / Pure DPS",
            split = "9/32/10",
            points = 51,
            note = "Maximum cat damage, loses off-tank tools. Filler: Shred. Take Shredding Attacks, Blood Frenzy and Furor.",
            importString = "CwcBAAAAAAAAAAAAAAAAAAAAAAAYMMGAmPAzMzMmZOBDjB",
            -- { nodeID, rank, name, tree (1 Balance, 2 Feral, 3 Restoration) }
            picks = {
                { 104924, 5, "Genesis", 1 },
                { 104927, 2, "Nature's Majesty", 1 },
                { 104929, 2, "Nature's Reach", 1 },
                { 104938, 5, "Ferocity", 2 },
                { 104939, 3, "Furor", 2 },
                { 104943, 2, "Feral Swiftness", 2 },
                { 104945, 3, "Shredding Attacks", 2 },
                { 104948, 2, "Savage Fury", 2 },
                { 104944, 1, "Feral Charge", 2 },
                { 104946, 2, "Sharpened Claws", 2 },
                { 104952, 3, "Predatory Strikes", 2 },
                { 104951, 1, "Predatory Discipline", 2 },
                { 104947, 2, "Blood Frenzy", 2 },
                { 104955, 1, "Leader of the Pack", 2 },
                { 104950, 2, "Natural Instinct", 2 },
                { 104953, 4, "Rend and Tear", 2 },
                { 113563, 1, "Shifting Power", 2 },
                { 104958, 5, "Heart of the Wild", 3 },
                { 104922, 5, "Naturalist", 3 },
            },
        },
        hybrid = {
            label = "Cat / Bear Hybrid",
            split = "9/32/10",
            points = 51,
            note = "About 95% of mono effectiveness, plus Lacerate, Primal Bite, Feral Instinct and Thick Hide. Filler: Claw, Shred only on Omen procs.",
            importString = "CwcBAAAAAAAAAAAAAAAAAAAAAAAYMMGAGjZGjZmZOBzYM",
            -- { nodeID, rank, name, tree (1 Balance, 2 Feral, 3 Restoration) }
            picks = {
                { 104924, 5, "Genesis", 1 },
                { 104927, 2, "Nature's Majesty", 1 },
                { 104929, 2, "Nature's Reach", 1 },
                { 104938, 5, "Ferocity", 2 },
                { 104943, 2, "Feral Swiftness", 2 },
                { 104940, 3, "Feral Instinct", 2 },
                { 104942, 3, "Thick Hide", 2 },
                { 104948, 2, "Savage Fury", 2 },
                { 104944, 1, "Feral Charge", 2 },
                { 104946, 2, "Sharpened Claws", 2 },
                { 104952, 3, "Predatory Strikes", 2 },
                { 104949, 1, "Lacerate", 2 },
                { 104951, 1, "Predatory Discipline", 2 },
                { 104955, 1, "Leader of the Pack", 2 },
                { 104950, 2, "Natural Instinct", 2 },
                { 104953, 4, "Rend and Tear", 2 },
                { 104956, 1, "Primal Bite", 2 },
                { 113563, 1, "Shifting Power", 2 },
                { 104958, 5, "Heart of the Wild", 3 },
                { 104922, 5, "Naturalist", 3 },
            },
        },
    },
}

return ns.talents
