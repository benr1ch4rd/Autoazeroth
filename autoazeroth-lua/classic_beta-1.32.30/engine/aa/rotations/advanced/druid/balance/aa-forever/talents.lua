-- Balance Druid (AA Forever) -- talents.lua
--
-- The recommended talent build(s) for this rotation. DATA ONLY: the Build tab in gui.lua renders it
-- and nothing in the rotation reads it. Classic Forever has no spec ids (client-api.md [CBAPI-11]), so
-- a build is a list of trait-tree nodes with ranks, the shape of aa/data/classic_beta/talent_builds.lua.
--
-- SOURCE: Method WoW Forever Druid guide, https://www.method.gg/wow-forever/class-guides/balance-druid/talents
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
    source = "Method WoW Forever, balance-druid, patch 1.60.1, 4 Nov 2026",
    order = { "core" },
    builds = {
        core = {
            label = "Core build (PvE)",
            split = "38/0/13",
            points = 51,
            note = "Method: Balance has very little flexibility. Genesis is held at 2/5 to afford the mana talents; with spare mana take 5/5 Genesis instead of Reflection, or move 2 Genesis points into Overgrowth when a fight wants it. Nature's Focus over Heart of the Wild unless you run two Balance specs.",
            importString = "CwcBAAAAAAAAAAAAAAAAAAAAAAAGzcBjZmZmZmZAAAMA",
            -- { nodeID, rank, name, tree (1 Balance, 2 Feral, 3 Restoration) }
            picks = {
                { 104923, 5, "Improved Wrath", 1 },
                { 104924, 2, "Genesis", 1 },
                { 104925, 3, "Moonglow", 1 },
                { 104931, 2, "Improved Moonfire", 1 },
                { 104927, 2, "Nature's Majesty", 1 },
                { 104929, 2, "Nature's Reach", 1 },
                { 104928, 1, "Nature's Splendor", 1 },
                { 104930, 1, "Insect Swarm", 1 },
                { 104932, 5, "Vengeance", 1 },
                { 104933, 5, "Improved Starfire", 1 },
                { 104934, 1, "Nature's Grace", 1 },
                { 104935, 3, "Eclipse", 1 },
                { 104936, 5, "Moonfury", 1 },
                { 104937, 1, "Moonkin Form", 1 },
                { 104957, 5, "Nature's Focus", 3 },
                { 104922, 5, "Naturalist", 3 },
                { 104920, 3, "Reflection", 3 },
            },
        },
    },
}

return ns.talents
