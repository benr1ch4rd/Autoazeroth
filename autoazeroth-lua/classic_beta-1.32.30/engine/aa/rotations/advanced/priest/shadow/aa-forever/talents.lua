-- Priest Shadow (Forever) -- talents.lua
-- LOADS SECOND (after spells.lua, before gui.lua). DATA ONLY: nothing here is
-- read by actor.lua, and nothing here changes how the rotation casts. It is the
-- recommended talent build for this spec on WoW: Forever (classic_beta, build
-- 1.60.1, level cap 60, 51 talent points, the first point at level 10).
--
-- === SOURCE AND PROVENANCE ===============================================
-- Method WoW Forever Shadow Priest guide, Talents page (patch 1.60.1, updated
-- 4 Nov 2026): https://www.method.gg/wow-forever/class-guides/shadow-priest/talents
-- "General Talent Build" 17/0/34, decoded from the page's embedded calculator
-- string. The alternate is the 40-60 build from Method's Priest Leveling guide
-- (https://www.method.gg/wow-forever/wow-forever-priest-leveling-guide-and-talents,
-- updated 14 Nov 2026).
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
    specTab = 3,          -- column of THIS spec in the PRIEST tree
    levelCap = 60,
    points = 51,
    firstPointLevel = 10,
    primary = "shadow",
    builds = {
        {
            key = "shadow",
            label = "General Talent Build (Method primary)",
            split = "17/0/34",
            notes = "Method: if you do not need Silent Resolve's threat reduction or Meditation's mana, spend those points on Twilight Focus, a second Shadow Reach, Silence or Improved Power Word: Shield.",
            method = "C8cBAAAAAAAAAAAAAAAAAAAAAMzMzYGPwcCgBMDzAAAMMA;wwwwwLLKMMMMIHHEEEDFFFFFCCBBBBBAzzdddddSSSSSZYYYccc",
            -- nodeID, rank. ONE ENTRY PER POINT, in the order they are bought:
            -- the first entry is the level-10 point, the last the level-60 point.
            picks = {
            { 110851, 1 }, { 110851, 2 }, { 110851, 3 }, { 110851, 4 },
            { 110851, 5 }, { 105830, 1 }, { 105830, 2 }, { 105829, 1 },
            { 105831, 1 }, { 105831, 2 }, { 105831, 3 }, { 105831, 4 },
            { 105826, 1 }, { 105825, 1 }, { 105825, 2 }, { 105821, 1 },
            { 105821, 2 }, { 105821, 3 }, { 105820, 1 }, { 105823, 1 },
            { 105823, 2 }, { 105823, 3 }, { 105823, 4 }, { 105823, 5 },
            { 105819, 1 }, { 105819, 2 }, { 105818, 1 }, { 105818, 2 },
            { 105818, 3 }, { 105818, 4 }, { 105818, 5 }, { 105817, 1 },
            { 110854, 1 }, { 110854, 2 }, { 105849, 1 }, { 105849, 2 },
            { 105849, 3 }, { 105849, 4 }, { 105849, 5 }, { 105837, 1 },
            { 105837, 2 }, { 105837, 3 }, { 105837, 4 }, { 105837, 5 },
            { 105844, 1 }, { 105843, 1 }, { 105843, 2 }, { 105843, 3 },
            { 105848, 1 }, { 105848, 2 }, { 105848, 3 },
            },
        },
        {
            key = "shadow_leveling",
            label = "Leveling 40-60 (Method leveling guide)",
            split = "16/0/35",
            notes = "Respec to this at level 40 when Shadowform unlocks. The 51-point order is the guide's own.",
            method = "C8cBAAAAAAAAAAAAAAAAAAAAAMzMDzYmTwgBMzwAAAMMA;wwwwwLLMMMMIHHOEEEDOCCOOOBBBBBAdddddzzaaSSSZYYYSSKK",
            -- nodeID, rank. ONE ENTRY PER POINT, in the order they are bought:
            -- the first entry is the level-10 point, the last the level-60 point.
            picks = {
            { 110851, 1 }, { 110851, 2 }, { 110851, 3 }, { 110851, 4 },
            { 110851, 5 }, { 105830, 1 }, { 105830, 2 }, { 105831, 1 },
            { 105831, 2 }, { 105831, 3 }, { 105831, 4 }, { 105826, 1 },
            { 105825, 1 }, { 105825, 2 }, { 105833, 1 }, { 105821, 1 },
            { 105821, 2 }, { 105821, 3 }, { 105820, 1 }, { 105833, 2 },
            { 105819, 1 }, { 105819, 2 }, { 105833, 3 }, { 105833, 4 },
            { 105833, 5 }, { 105818, 1 }, { 105818, 2 }, { 105818, 3 },
            { 105818, 4 }, { 105818, 5 }, { 105817, 1 }, { 105849, 1 },
            { 105849, 2 }, { 105849, 3 }, { 105849, 4 }, { 105849, 5 },
            { 110854, 1 }, { 110854, 2 }, { 105845, 1 }, { 105845, 2 },
            { 105837, 1 }, { 105837, 2 }, { 105837, 3 }, { 105844, 1 },
            { 105843, 1 }, { 105843, 2 }, { 105843, 3 }, { 105837, 4 },
            { 105837, 5 }, { 105829, 1 }, { 105829, 2 },
            },
        },
    },
}

return ns.talents
