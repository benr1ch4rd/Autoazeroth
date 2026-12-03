-- Priest Discipline (Forever) -- talents.lua
-- LOADS SECOND (after spells.lua, before gui.lua). DATA ONLY: nothing here is
-- read by actor.lua, and nothing here changes how the rotation casts. It is the
-- recommended talent build for this spec on WoW: Forever (classic_beta, build
-- 1.60.1, level cap 60, 51 talent points, the first point at level 10).
--
-- === SOURCE AND PROVENANCE ===============================================
-- DISCIPLINE HAS NO METHOD PAGE. The class-guide index at
-- https://www.method.gg/wow-forever/class-guides/ lists Discipline Priest with
-- no link (checked 2026-11-16), so there is no Method Discipline guide to copy.
-- The basis here is, in order:
--   1. PRIMARY "disc_levelling": the 31/0/20 Discipline order already in
--      aa/data/classic_beta/talent_builds.lua (harvested from the Polestar addon,
--      which credits ForeverDB). It is NOT a Method build. It replays cleanly
--      against Method's calculator data, which is the only check made on it.
--   2. "disc_holy_dungeon": Method's own Holy-guide hybrid 21/30/0 (it takes
--      Penance, Soul Warding and Improved Power Word: Shield), the one Method
--      build that is genuinely Discipline-heavy.
--   3. "disc_1_39": the level 10-39 Discipline build from Method's Priest
--      Leveling guide (30 points, 23/0/7).
-- Treat the Discipline recommendation as LOWER CONFIDENCE than Holy and Shadow.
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
    specTab = 1,          -- column of THIS spec in the PRIEST tree
    levelCap = 60,
    points = 51,
    firstPointLevel = 10,
    primary = "disc_levelling",
    builds = {
        {
            key = "disc_levelling",
            label = "Discipline 31/0/20 (Polestar / ForeverDB order)",
            split = "31/0/20",
            notes = "Penance, Power Infusion, Inner Focus, 5/5 Twin Disciplines and Renewed Hope, 3/3 Divine Aegis, with a Shadow splash (Spirit Tap, Mind Flay, Improved Mind Blast).",
            method = nil,
            -- nodeID, rank. ONE ENTRY PER POINT, in the order they are bought:
            -- the first entry is the level-10 point, the last the level-60 point.
            picks = {
            { 110853, 1 }, { 110853, 2 }, { 110853, 3 }, { 110853, 4 },
            { 110853, 5 }, { 105849, 1 }, { 105849, 2 }, { 105849, 3 },
            { 105849, 4 }, { 105849, 5 }, { 105846, 1 }, { 105846, 2 },
            { 105846, 3 }, { 105842, 1 }, { 105842, 2 }, { 105842, 3 },
            { 105839, 1 }, { 105843, 1 }, { 105843, 2 }, { 105843, 3 },
            { 105834, 1 }, { 105835, 1 }, { 105835, 2 }, { 105835, 3 },
            { 105835, 4 }, { 105835, 5 }, { 105840, 1 }, { 105840, 2 },
            { 105840, 3 }, { 105844, 1 }, { 105836, 1 }, { 105833, 1 },
            { 105833, 2 }, { 105833, 3 }, { 105833, 4 }, { 105833, 5 },
            { 105830, 1 }, { 105830, 2 }, { 110851, 1 }, { 110851, 2 },
            { 110851, 3 }, { 105826, 1 }, { 105825, 1 }, { 105825, 2 },
            { 105831, 1 }, { 105831, 2 }, { 105831, 3 }, { 105831, 4 },
            { 105831, 5 }, { 105832, 1 }, { 105832, 2 },
            },
        },
        {
            key = "disc_holy_dungeon",
            label = "Disc/Holy Penance and Soul Warding (Method Holy guide hybrid)",
            split = "21/30/0",
            notes = "Method's 5-man build: Penance + Soul Warding + 3/3 Improved Power Word: Shield, then Holy for Spiritual Guidance, Litany of Light, Improved Healing.",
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
        {
            key = "disc_1_39",
            label = "Leveling 10-39 (Method leveling guide, 30 points only)",
            split = "23/0/7",
            notes = "Only the first 30 points (levels 10-39). Method respecs to Shadow at 40 for Shadowform.",
            method = "C8cBAAAAAAAAAAAAAAAAAAAAAAAGmhHAzFMzMmBAAAA;eeOOOOOLLdddddaaSZYYYXXWWWbPbb",
            -- nodeID, rank. ONE ENTRY PER POINT, in the order they are bought:
            -- the first entry is the level-10 point, the last the level-60 point.
            picks = {
            { 105850, 1 }, { 105850, 2 }, { 105833, 1 }, { 105833, 2 },
            { 105833, 3 }, { 105833, 4 }, { 105833, 5 }, { 105830, 1 },
            { 105830, 2 }, { 105849, 1 }, { 105849, 2 }, { 105849, 3 },
            { 105849, 4 }, { 105849, 5 }, { 105845, 1 }, { 105845, 2 },
            { 105837, 1 }, { 105844, 1 }, { 105843, 1 }, { 105843, 2 },
            { 105843, 3 }, { 105842, 1 }, { 105842, 2 }, { 105841, 1 },
            { 105841, 2 }, { 105841, 3 }, { 105846, 1 }, { 105834, 1 },
            { 105846, 2 }, { 105846, 3 },
            },
        },
    },
}

return ns.talents
