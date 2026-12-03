-- Warlock Affliction (Forever) -- talents.lua
--
-- THE RECOMMENDED TALENT BUILDS, from Method's WoW Forever Affliction Warlock guide
-- (https://www.method.gg/wow-forever/class-guides/affliction-warlock/talents,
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
    default = "wrack",
    source = "Method WoW Forever Affliction Warlock guide, patch 1.60.1",
    nodes = {
        [105879] = { name = "Agonizing Flames", max = 3, spell = 17927, spec = 3 },
        [105883] = { name = "Ruin", max = 5, spell = 17959, spec = 3 },
        [105887] = { name = "Cataclysm", max = 3, spell = 17778, spec = 3 },
        [105888] = { name = "Bane", max = 5, spell = 17788, spec = 3 },
        [105889] = { name = "Improved Shadow Bolt", max = 5, spell = 17793, spec = 3 },
        [105900] = { name = "Demonic Sacrifice", max = 1, spell = 18788, spec = 2 },
        [105902] = { name = "Demonic Aegis", max = 2, spell = 1235316, spec = 2 },
        [105903] = { name = "Fel Vitality", max = 3, spell = 18731, spec = 2 },
        [105907] = { name = "Demonic Embrace", max = 5, spell = 18697, spec = 2 },
        [105909] = { name = "Wrack", max = 1, spell = 1316697, spec = 1 },
        [105910] = { name = "Shadow Mastery", max = 5, spell = 18271, spec = 1 },
        [105911] = { name = "Soul Siphon", max = 3, spell = 17804, spec = 1 },
        [105912] = { name = "Siphon Life", max = 1, spell = 18265, spec = 1 },
        [105914] = { name = "Nightfall", max = 2, spell = 18094, spec = 1 },
        [105916] = { name = "Amplify Curse", max = 1, spell = 18288, spec = 1 },
        [105917] = { name = "Pandemic", max = 3, spell = 427712, spec = 1 },
        [105919] = { name = "Improved Bane of Agony", max = 2, spell = 18827, spec = 1 },
        [105921] = { name = "Improved Life Tap", max = 2, spell = 18182, spec = 1 },
        [105924] = { name = "Improved Corruption", max = 5, spell = 17810, spec = 1 },
        [105925] = { name = "Suppression", max = 5, spell = 18174, spec = 1 },
        [110876] = { name = "Malevolence", max = 5, spell = 1310949, spec = 1 },
    },
    builds = {
        {
            key = "wrack", name = "Wrack (Method: best single target)",
            split = "35/11/5",   -- Affliction/Demonology/Destruction points
            methodString = "CIdBAAAAAAAAAAAAAAAAAAAAAAAgBAGzgxMzYmxYYmB;xxxxxyyyyyuuqqqpsszzoozzzkkkkkmjhhhhhdddccaPPPPPlll",
            repaired = false,
            note = "Method: the strongest single-target Affliction build. Takes Demonic Sacrifice, Soul Siphon and Malevolence to feed Wrack; Improved Shadow Bolt for Nightfall crits.",
            picks = {
                {105924,1}, {105924,2}, {105924,3}, {105924,4}, {105924,5}, {105925,1}, {105925,2}, {105925,3},
                {105925,4}, {105925,5}, {105921,1}, {105921,2}, {105917,1}, {105917,2}, {105917,3}, {105916,1},
                {105919,1}, {105919,2}, {110876,1}, {110876,2}, {105914,1}, {105914,2}, {110876,3}, {110876,4},
                {110876,5}, {105910,1}, {105910,2}, {105910,3}, {105910,4}, {105910,5}, {105912,1}, {105909,1},
                {105907,1}, {105907,2}, {105907,3}, {105907,4}, {105907,5}, {105903,1}, {105903,2}, {105903,3},
                {105902,1}, {105902,2}, {105900,1}, {105889,1}, {105889,2}, {105889,3}, {105889,4}, {105889,5},
                {105911,1}, {105911,2}, {105911,3},
            },
        },
        {
            key = "shadow_mastery_ruin", name = "Shadow Mastery / Ruin",
            split = "31/0/20",   -- Affliction/Demonology/Destruction points
            methodString = "CIdBAAAAAAAAAAAAAAAAAAAAAAGM4CmBAAgxYmxYYmB;yyyyxxxyssqqqpzzzzzmookkkkkuuxPPPPPOOOOONNJJJJJFFFx",
            repaired = false,
            note = "Method: goes deep into Destruction to buff Shadow Bolt (Shadow Mastery, Ruin, Bane, Cataclysm, Agonizing Flames).",
            picks = {
                {105925,1}, {105925,2}, {105925,3}, {105925,4}, {105924,1}, {105924,2}, {105924,3}, {105925,5},
                {105921,1}, {105921,2}, {105919,1}, {105919,2}, {105917,1}, {105917,2}, {105917,3}, {105916,1},
                {110876,1}, {110876,2}, {110876,3}, {110876,4}, {110876,5}, {105912,1}, {105914,1}, {105914,2},
                {105924,4}, {105910,1}, {105910,2}, {105910,3}, {105910,4}, {105910,5}, {105889,1}, {105889,2},
                {105889,3}, {105889,4}, {105889,5}, {105888,1}, {105888,2}, {105888,3}, {105888,4}, {105888,5},
                {105887,1}, {105887,2}, {105883,1}, {105883,2}, {105883,3}, {105883,4}, {105883,5}, {105879,1},
                {105879,2}, {105879,3}, {105924,5},
            },
        },
    },
}

return ns.talents
