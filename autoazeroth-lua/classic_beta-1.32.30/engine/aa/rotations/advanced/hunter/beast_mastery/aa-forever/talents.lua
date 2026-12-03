-- Hunter Beast Mastery (Forever) -- talents.lua

-- The talent build(s) the Method WoW Forever guide recommends for this spec, as
-- ORDERED PICKS in the shape of aa/data/classic_beta/talent_builds.lua: one point per
-- level from 10, { nodeID, rank } -- the 51 points of a level-60 character.
--
-- PROVENANCE: decoded from the guide's own talent-calculator embeds (data-talent
-- attribute of the Talents page; calculator /dfc/ForeverTalents.min.js and
-- /dfc/ForeverTalentsData-1.60.1-2nov.json, patch 1.60.1). The pick order is the
-- calculator's own "Talent Point Order". Every nodeID below was checked to exist in
-- AA.ClassicTalentBuilds.HUNTER.nodes (client TraitNode data, build 70532) with a
-- matching maxRanks; the rank sums per tree are the `split` values.
--
-- `method` is Method's OWN export string (their calculator format, NOT a Blizzard
-- import string). Data only -- nothing here is cast or clicked.
local unlocker, AA, ns = ...

ns.talents = {
    class = "HUNTER", patch = "1.60.1", read = "2026-11-16",
    source = "method.gg/wow-forever/class-guides/beast-mastery-hunter/talents",
    builds = {
        {
            key = "beastmastery", spec = 1, specName = "Beast Mastery", label = "Optimal Beast Mastery", split = "31/20/0",
            method = "C0cBAAAAAAAAAAAAAAAAAAAAAMzMjZMzw8AAAA4EMDjxA;AAAAAOOLLPKJJJJGJHHHEHHDDCCCCCBtttttrrrrrvvvoonllll",
            picks = {
                {104960,1}, {104960,2}, {104960,3}, {104960,4}, {104960,5}, {104975,1}, {104975,2}, {104972,1},
                {104972,2}, {104976,1}, {104970,1}, {104969,1}, {104969,2}, {104969,3}, {104969,4}, {104966,1},
                {104969,5}, {104967,1}, {104967,2}, {104967,3}, {104964,1}, {104967,4}, {104967,5}, {104963,1},
                {104963,2}, {104962,1}, {104962,2}, {104962,3}, {104962,4}, {104962,5}, {104961,1}, {105011,1},
                {105011,2}, {105011,3}, {105011,4}, {105011,5}, {105008,1}, {105008,2}, {105008,3}, {105008,4},
                {105008,5}, {105013,1}, {105013,2}, {105013,3}, {105005,1}, {105005,2}, {105004,1}, {105002,1},
                {105002,2}, {105002,3}, {105002,4},
            },
            summary = {
                "Lv 10-14  Deadly Aspects x5",
                "Lv 15-16  Focused Fire x2",
                "Lv 17-18  Improved Revive Pet x2",
                "Lv 19  Endurance Training x1",
                "Lv 20  Bestial Swiftness x1",
                "Lv 21-24  Unleashed Fury x4",
                "Lv 25  Summon Hawk x1",
                "Lv 26  Unleashed Fury ranks 5-5",
                "Lv 27-29  Ferocity x3",
                "Lv 30  Intimidation x1",
                "Lv 31-32  Ferocity ranks 4-5",
                "Lv 33-34  Bestial Discipline x2",
                "Lv 35-39  Frenzy x5",
                "Lv 40  Bestial Wrath x1",
                "Lv 41-45  Lethal Attacks x5",
                "Lv 46-50  Careful Aim x5",
                "Lv 51-53  Hawk Eye x3",
                "Lv 54-55  Rapid Killing x2",
                "Lv 56  Trueshot Aura x1",
                "Lv 57-60  Mortal Shots x4",
            },
        },
    },
}

return ns.talents
