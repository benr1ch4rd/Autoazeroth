-- Warlock Demonology (Forever) -- talents.lua
--
-- THE RECOMMENDED TALENT BUILDS, from Method's WoW Forever Demonology Warlock guide
-- (https://www.method.gg/wow-forever/class-guides/demonology-warlock/talents,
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
    default = "fire_brand",
    source = "Method WoW Forever Demonology Warlock guide, patch 1.60.1",
    nodes = {
        [105879] = { name = "Agonizing Flames", max = 3, spell = 17927, spec = 3 },
        [105883] = { name = "Ruin", max = 5, spell = 17959, spec = 3 },
        [105886] = { name = "Aftermath", max = 5, spell = 18119, spec = 3 },
        [105887] = { name = "Cataclysm", max = 3, spell = 17778, spec = 3 },
        [105888] = { name = "Bane", max = 5, spell = 17788, spec = 3 },
        [105889] = { name = "Improved Shadow Bolt", max = 5, spell = 17793, spec = 3 },
        [105890] = { name = "Demonic Pact", max = 1, spell = 425464, spec = 2 },
        [105891] = { name = "Master Demonologist", max = 5, spell = 23785, spec = 2 },
        [105892] = { name = "Soul Link", max = 1, spell = 19028, spec = 2 },
        [105893] = { name = "Demonic Knowledge", max = 3, spell = 412732, spec = 2 },
        [105895] = { name = "Fel Domination", max = 1, spell = 18708, spec = 2 },
        [105896] = { name = "Demonic Brand", max = 3, spell = 1293695, spec = 2 },
        [105897] = { name = "Decimation", max = 2, spell = 440870, spec = 2 },
        [105898] = { name = "Master Summoner", max = 2, spell = 18709, spec = 2 },
        [105899] = { name = "Demonic Energies", max = 2, spell = 1225214, spec = 2 },
        [105900] = { name = "Demonic Sacrifice", max = 1, spell = 18788, spec = 2 },
        [105901] = { name = "Improved Sayaad", max = 3, spell = 18754, spec = 2 },
        [105903] = { name = "Fel Vitality", max = 3, spell = 18731, spec = 2 },
        [105906] = { name = "Unholy Power", max = 5, spell = 18769, spec = 2 },
        [105908] = { name = "Improved Imp", max = 3, spell = 18694, spec = 2 },
        [105925] = { name = "Suppression", max = 5, spell = 18174, spec = 1 },
    },
    builds = {
        {
            key = "fire_brand", name = "Fire Brand",
            split = "2/31/18",   -- Affliction/Demonology/Destruction points
            methodString = "CIdBAAAAAAAAAAAAAAAAAAAAAAGMMGzMjZm5BGGGDAAuA;iiigggggdddaYYZXXWWWTTTSVRRRRRQOOOOOJJJJJFFFMMMMMyy",
            repaired = false,
            note = "Method: slightly the best in early gear. Imp pet, Searing Pain filler, Soul Fire on Decimation procs.",
            picks = {
                {105908,1}, {105908,2}, {105908,3}, {105906,1}, {105906,2}, {105906,3}, {105906,4}, {105906,5},
                {105903,1}, {105903,2}, {105903,3}, {105900,1}, {105898,1}, {105898,2}, {105899,1}, {105897,1},
                {105897,2}, {105896,1}, {105896,2}, {105896,3}, {105893,1}, {105893,2}, {105893,3}, {105892,1},
                {105895,1}, {105891,1}, {105891,2}, {105891,3}, {105891,4}, {105891,5}, {105890,1}, {105888,1},
                {105888,2}, {105888,3}, {105888,4}, {105888,5}, {105886,1}, {105886,2}, {105886,3}, {105886,4},
                {105886,5}, {105883,1}, {105883,2}, {105883,3}, {105883,4}, {105883,5}, {105879,1}, {105879,2},
                {105879,3}, {105925,1}, {105925,2},
            },
        },
        {
            key = "shadow_brand", name = "Shadow Brand",
            split = "2/31/18",   -- Affliction/Demonology/Destruction points
            methodString = "CIdBAAAAAAAAAAAAAAAAAAAAAAGMMGzMjZm5BmxwAAAuA;gggggdddaYYZXXWWWTTTSVRRROOOOOJJJJJFFFMMMMMyybbbRRQ",
            repaired = true,
            note = "Method: Succubus pet, Shadow Bolt filler; currently does less damage than Fire Brand.",
            picks = {
                {105906,1}, {105906,2}, {105906,3}, {105906,4}, {105906,5}, {105903,1}, {105903,2}, {105903,3},
                {105899,1}, {105899,2}, {105900,1}, {105898,1}, {105898,2}, {105888,1}, {105888,2}, {105888,3},
                {105888,4}, {105888,5}, {105886,1}, {105886,2}, {105886,3}, {105886,4}, {105886,5}, {105883,1},
                {105883,2}, {105883,3}, {105883,4}, {105883,5}, {105879,1}, {105879,2}, {105879,3}, {105925,1},
                {105925,2}, {105901,1}, {105901,2}, {105897,1}, {105897,2}, {105896,1}, {105896,2}, {105896,3},
                {105893,1}, {105893,2}, {105893,3}, {105892,1}, {105895,1}, {105891,1}, {105891,2}, {105891,3},
                {105891,4}, {105891,5}, {105890,1},
            },
        },
        {
            key = "execute", name = "Execute",
            split = "0/31/20",   -- Affliction/Demonology/Destruction points
            methodString = "CIdBAAAAAAAAAAAAAAAAAAAAAAGM4CmZmZMzMPwwwYAAA;iiigggggdddaYYZXXWWWTTTSVRRRRRQPPPPOOOOONNJJJJJFFFP",
            repaired = false,
            note = "Method: Shadow Brand until 35%, then sacrifice the Succubus and summon the Imp with Fel Domination. Expected to scale best in higher gear.",
            picks = {
                {105908,1}, {105908,2}, {105908,3}, {105906,1}, {105906,2}, {105906,3}, {105906,4}, {105906,5},
                {105903,1}, {105903,2}, {105903,3}, {105900,1}, {105898,1}, {105898,2}, {105899,1}, {105897,1},
                {105897,2}, {105896,1}, {105896,2}, {105896,3}, {105893,1}, {105893,2}, {105893,3}, {105892,1},
                {105895,1}, {105891,1}, {105891,2}, {105891,3}, {105891,4}, {105891,5}, {105890,1}, {105889,1},
                {105889,2}, {105889,3}, {105889,4}, {105888,1}, {105888,2}, {105888,3}, {105888,4}, {105888,5},
                {105887,1}, {105887,2}, {105883,1}, {105883,2}, {105883,3}, {105883,4}, {105883,5}, {105879,1},
                {105879,2}, {105879,3}, {105889,5},
            },
        },
    },
}

return ns.talents
