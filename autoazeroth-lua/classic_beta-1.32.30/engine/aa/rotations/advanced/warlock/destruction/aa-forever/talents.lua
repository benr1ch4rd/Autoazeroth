-- Warlock Destruction (Forever) -- talents.lua
--
-- THE RECOMMENDED TALENT BUILDS, from Method's WoW Forever Destruction Warlock guide
-- (https://www.method.gg/wow-forever/class-guides/destruction-warlock/talents,
-- patch 1.60.1, last updated 16 Nov 2026, author Roguery).
--
-- HOW THESE WERE READ. The guide embeds its builds as strings for its own talent
-- calculator (/dfc/ForeverTalents.min.js + ForeverTalentsData-1.60.1-2nov.json),
-- a Blizzard-loadout-shaped bit stream (version 2, spec 1490 = Warlock) followed
-- by a level-order of node letters. They were decoded with that same JS's own
-- rules: nodes sorted by id, A..Za..z0..9+/ indexing the sorted list.
-- methodString below is the string VERBATIM.
--
-- CROSS-CHECKED against the client's own tree: all 52 nodes of tree 1116 match
-- AA.ClassicTalentBuilds.WARLOCK (aa/data/classic_beta/talent_builds.lua,
-- verified there against the client's TraitNode tables, build 70532) on node id,
-- max rank, spell id and tree column. No node id here is invented.
--
-- ORDER. Method's level order is not strictly spendable (it takes some nodes before
-- the 5-points-per-row requirement is met). `picks` is the SAME builds re-ordered
-- minimally so every pick is legal when taken: the earliest remaining pick that
-- the tree allows, repeatedly. One pick per level from level 10; 51 points reach
-- level 60. Format of a pick matches AA.ClassicTalentBuilds: { nodeID, rank }.
--
-- NOTHING HERE APPLIES TALENTS. The bot has no talent-applying code on this
-- flavour; this table is data for the Build tab and for whoever writes it.
local unlocker, AA, ns = ...

ns.talents = {
    class = "WARLOCK",
    tree = 1116,
    firstLevel = 10,
    cap = 60,
    points = 51,
    default = "general",
    source = "Method WoW Forever Destruction Warlock guide, patch 1.60.1",
    nodes = {
        [105874] = { name = "Incinerate", max = 1, spell = 412758, spec = 3 },
        [105875] = { name = "Shadow and Flame", max = 5, spell = 426316, spec = 3 },
        [105876] = { name = "Bane of Havoc", max = 1, spell = 1225228, spec = 3 },
        [105877] = { name = "Fire and Brimstone", max = 3, spell = 412751, spec = 3 },
        [105879] = { name = "Agonizing Flames", max = 3, spell = 17927, spec = 3 },
        [105880] = { name = "Conflagrate", max = 1, spell = 1293817, spec = 3 },
        [105883] = { name = "Ruin", max = 5, spell = 17959, spec = 3 },
        [105884] = { name = "Shadowburn", max = 1, spell = 17877, spec = 3 },
        [105886] = { name = "Aftermath", max = 5, spell = 18119, spec = 3 },
        [105887] = { name = "Cataclysm", max = 3, spell = 17778, spec = 3 },
        [105888] = { name = "Bane", max = 5, spell = 17788, spec = 3 },
        [105916] = { name = "Amplify Curse", max = 1, spell = 18288, spec = 1 },
        [105917] = { name = "Pandemic", max = 3, spell = 427712, spec = 1 },
        [105919] = { name = "Improved Bane of Agony", max = 2, spell = 18827, spec = 1 },
        [105921] = { name = "Improved Life Tap", max = 2, spell = 18182, spec = 1 },
        [105924] = { name = "Improved Corruption", max = 5, spell = 17810, spec = 1 },
        [105925] = { name = "Suppression", max = 5, spell = 18174, spec = 1 },
    },
    builds = {
        {
            key = "general", name = "General",
            split = "18/0/33",   -- Affliction/Demonology/Destruction points
            methodString = "CIdBAAAAAAAAAAAAAAAAAAAAAMzMmhZMzAAAAwMGDzA;OOOOOMMMMMNNNJJJJJyyyyyxxxxxssqqqGKFFFCDDDBBBBBAuup",
            repaired = false,
            note = "Method: the one PvE build for Destruction, good in dungeons and raids. Free crit from Fire and Brimstone; Shadow and Flame keeps Immolate when Conflagrate is cast.",
            picks = {
                {105888,1}, {105888,2}, {105888,3}, {105888,4}, {105888,5}, {105886,1}, {105886,2}, {105886,3},
                {105886,4}, {105886,5}, {105887,1}, {105887,2}, {105887,3}, {105883,1}, {105883,2}, {105883,3},
                {105883,4}, {105883,5}, {105925,1}, {105925,2}, {105925,3}, {105925,4}, {105925,5}, {105924,1},
                {105924,2}, {105924,3}, {105924,4}, {105924,5}, {105919,1}, {105919,2}, {105917,1}, {105917,2},
                {105917,3}, {105880,1}, {105884,1}, {105879,1}, {105879,2}, {105879,3}, {105876,1}, {105877,1},
                {105877,2}, {105877,3}, {105875,1}, {105875,2}, {105875,3}, {105875,4}, {105875,5}, {105874,1},
                {105921,1}, {105921,2}, {105916,1},
            },
        },
    },
}

return ns.talents
