-- Restoration Druid (AA Forever) -- talents.lua
--
-- The recommended talent build(s) for this rotation. DATA ONLY: the Build tab in gui.lua renders it
-- and nothing in the rotation reads it. Classic Forever has no spec ids (client-api.md [CBAPI-11]), so
-- a build is a list of trait-tree nodes with ranks, the shape of aa/data/classic_beta/talent_builds.lua.
--
-- SOURCE: Method WoW Forever Druid guide, https://www.method.gg/wow-forever/class-guides/restoration-druid/talents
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
    source = "Method WoW Forever, restoration-druid, patch 1.60.1, 4 Nov 2026",
    order = { "resto" },
    builds = {
        resto = {
            label = "Suggested Resto build",
            split = "11/0/40",
            points = 51,
            note = "Method: deep Restoration for output and mana. Alternative: 2 points of Improved Wrath instead of Improved Tranquility, to cut Wrath's mana cost when fishing for Omen of Clarity. Skip Subtlety (threat is rarely an issue; consider it in 5-man).",
            importString = "CwcBAAAAAAAAAAAAAAAAAAAAAMzMzYMmZMjZAAAAgZA",
            -- { nodeID, rank, name, tree (1 Balance, 2 Feral, 3 Restoration) }
            picks = {
                { 104924, 5, "Genesis", 1 },
                { 104925, 3, "Moonglow", 1 },
                { 104927, 2, "Nature's Majesty", 1 },
                { 104928, 1, "Nature's Splendor", 1 },
                { 104957, 5, "Nature's Focus", 3 },
                { 104958, 5, "Heart of the Wild", 3 },
                { 104922, 5, "Naturalist", 3 },
                { 104920, 3, "Reflection", 3 },
                { 104916, 5, "Gift of Nature", 3 },
                { 104918, 1, "Bloom", 3 },
                { 104914, 3, "Improved Rejuvenation", 3 },
                { 104912, 1, "Swiftmend", 3 },
                { 104921, 1, "Nature's Swiftness", 3 },
                { 104911, 3, "Living Spirit", 3 },
                { 104909, 2, "Improved Tranquility", 3 },
                { 104913, 5, "Improved Regrowth", 3 },
                { 104910, 1, "Wild Growth", 3 },
            },
        },
    },
}

return ns.talents
