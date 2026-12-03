-- Priest Holy (Forever) -- talents.lua
-- LOADS SECOND (after spells.lua, before gui.lua). DATA ONLY: nothing here is
-- read by actor.lua, and nothing here changes how the rotation casts. It is the
-- recommended talent build for this spec on WoW: Forever (classic_beta, build
-- 1.60.1, level cap 60, 51 talent points, the first point at level 10).
--
-- === SOURCE AND PROVENANCE ===============================================
-- Method WoW Forever Holy Priest guide, Talents page (patch 1.60.1, updated
-- 10 Nov 2026): https://www.method.gg/wow-forever/class-guides/holy-priest/talents
-- The two builds are the ones on that page: "Deep Holy Raid Spec" 16/35/0 (the
-- primary progression and farm build) and "Disc/Holy Penance & Soul Warding"
-- 21/30/0 (5-man dungeons and 10-man raids). Their point lists were decoded from
-- the page's own embedded calculator strings.
--
-- === FORMAT ==============================================================
-- Same node ids as aa/data/classic_beta/talent_builds.lua (AA.ClassicTalentBuilds
-- .PRIEST, tree 1114: Discipline = tab 1, Holy = tab 2, Shadow = tab 3), which
-- its generator checked against the client's own TraitNode / TraitNodeEntry /
-- TraitDefinition tables. Every pick below was ALSO replayed offline against the
-- Method talent calculator's own dataset (ForeverTalentsData 1.60.1-2nov):
-- rank order, the row point gates (5 per row) and the arrow prerequisites all
-- hold, and the three tree totals equal `split`. The script that wrote this file
-- asserts all of that and writes nothing if any pick fails it.
--
-- `method` is Method's own calculator string (Blizzard-style loadout, then the
-- purchase order). It is NOT a Blizzard in-game import string and the client
-- cannot import it: paste it into the calculator on method.gg to see the tree.
local unlocker, AA, ns = ...

ns.talents = {
    class = "PRIEST",
    tree = 1114,
    specTab = 2,          -- column of THIS spec in the PRIEST tree
    levelCap = 60,
    points = 51,
    firstPointLevel = 10,
    primary = "holy_raid",
    builds = {
        {
            key = "holy_raid",
            label = "Deep Holy Raid Spec (Method primary)",
            split = "16/35/0",
            notes = "Max healing throughput and mana efficiency for raids. Optional per Method: move 2 points from Mental Strength into Twilight Focus on AoE-heavy fights.",
            method = "C8cBAAAAAAAAAAAAAAAAAAAAAAAAcCgZYGzMzMmZMDDYA;uuu00000rrrrrqooonnmmmkjjihhhhhgggfdddddcccSSSSZYYY",
            -- nodeID, rank. ONE ENTRY PER POINT, in the order they are bought:
            -- the first entry is the level-10 point, the last the level-60 point.
            picks = {
            { 105866, 1 }, { 105866, 2 }, { 105866, 3 }, { 110855, 1 },
            { 110855, 2 }, { 110855, 3 }, { 110855, 4 }, { 110855, 5 },
            { 105863, 1 }, { 105863, 2 }, { 105863, 3 }, { 105863, 4 },
            { 105863, 5 }, { 105862, 1 }, { 105860, 1 }, { 105860, 2 },
            { 105860, 3 }, { 105859, 1 }, { 105859, 2 }, { 105858, 1 },
            { 105858, 2 }, { 105858, 3 }, { 105856, 1 }, { 105855, 1 },
            { 105855, 2 }, { 105854, 1 }, { 105853, 1 }, { 105853, 2 },
            { 105853, 3 }, { 105853, 4 }, { 105853, 5 }, { 105852, 1 },
            { 105852, 2 }, { 105852, 3 }, { 105851, 1 }, { 105849, 1 },
            { 105849, 2 }, { 105849, 3 }, { 105849, 4 }, { 105849, 5 },
            { 105848, 1 }, { 105848, 2 }, { 105848, 3 }, { 105837, 1 },
            { 105837, 2 }, { 105837, 3 }, { 105837, 4 }, { 105844, 1 },
            { 105843, 1 }, { 105843, 2 }, { 105843, 3 },
            },
        },
        {
            key = "holy_dungeon",
            label = "Disc/Holy Penance and Soul Warding (Method dungeon)",
            split = "21/30/0",
            notes = "5-man dungeons and 10-man raids: Penance and Soul Warding on top of 5/5 Spiritual Guidance and 2/2 Litany of Light.",
            method = "C8cBAAAAAAAAAAAAAAAAAAAAAAAghPwwDMjZGMmxYMDzFAD;dddddcccSSSXZbbbYYYUPuuu00000rrrrrvvqooommmkjjhhhhh",
            -- nodeID, rank. ONE ENTRY PER POINT, in the order they are bought:
            -- the first entry is the level-10 point, the last the level-60 point.
            picks = {
            { 105849, 1 }, { 105849, 2 }, { 105849, 3 }, { 105849, 4 },
            { 105849, 5 }, { 105848, 1 }, { 105848, 2 }, { 105848, 3 },
            { 105837, 1 }, { 105837, 2 }, { 105837, 3 }, { 105842, 1 },
            { 105844, 1 }, { 105846, 1 }, { 105846, 2 }, { 105846, 3 },
            { 105843, 1 }, { 105843, 2 }, { 105843, 3 }, { 105839, 1 },
            { 105834, 1 }, { 105866, 1 }, { 105866, 2 }, { 105866, 3 },
            { 110855, 1 }, { 110855, 2 }, { 110855, 3 }, { 110855, 4 },
            { 110855, 5 }, { 105863, 1 }, { 105863, 2 }, { 105863, 3 },
            { 105863, 4 }, { 105863, 5 }, { 105867, 1 }, { 105867, 2 },
            { 105862, 1 }, { 105860, 1 }, { 105860, 2 }, { 105860, 3 },
            { 105858, 1 }, { 105858, 2 }, { 105858, 3 }, { 105856, 1 },
            { 105855, 1 }, { 105855, 2 }, { 105853, 1 }, { 105853, 2 },
            { 105853, 3 }, { 105853, 4 }, { 105853, 5 },
            },
        },
    },
}

return ns.talents
