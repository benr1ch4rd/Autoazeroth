-- Hunter Marksmanship (Forever) -- talents.lua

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
    source = "method.gg/wow-forever/class-guides/marksmanship-hunter/talents",
    builds = {
        {
            key = "lonewolf", spec = 2, specName = "Marksmanship", label = "Lone Wolf Marksmanship", split = "5/33/13",
            method = "C0cBAAAAAAAAAAAAAAAAAAAAAMAAAYAGzMjZMjZMGA;tttttrrrrrqvvvonollllliikhhhhhgkkAAAAAfffffdddddWWW",
            picks = {
                {105011,1}, {105011,2}, {105011,3}, {105011,4}, {105011,5}, {105008,1}, {105008,2}, {105008,3},
                {105008,4}, {105008,5}, {105007,1}, {105013,1}, {105013,2}, {105013,3}, {105005,1}, {105004,1},
                {105005,2}, {105002,1}, {105002,2}, {105002,3}, {105002,4}, {105002,5}, {104999,1}, {104999,2},
                {105001,1}, {104998,1}, {104998,2}, {104998,3}, {104998,4}, {104998,5}, {104997,1}, {105001,2},
                {105001,3}, {104960,1}, {104960,2}, {104960,3}, {104960,4}, {104960,5}, {104996,1}, {104996,2},
                {104996,3}, {104996,4}, {104996,5}, {104994,1}, {104994,2}, {104994,3}, {104994,4}, {104994,5},
                {104987,1}, {104987,2}, {104987,3},
            },
            summary = {
                "Lv 10-14  Lethal Attacks x5",
                "Lv 15-19  Careful Aim x5",
                "Lv 20  Lone Wolf x1",
                "Lv 21-23  Hawk Eye x3",
                "Lv 24  Rapid Killing x1",
                "Lv 25  Trueshot Aura x1",
                "Lv 26  Rapid Killing ranks 2-2",
                "Lv 27-31  Mortal Shots x5",
                "Lv 32-33  Rapid Recuperation x2",
                "Lv 34  Barrage x1",
                "Lv 35-39  Ranged Weapon Specialization x5",
                "Lv 40  Sniper Shot x1",
                "Lv 41-42  Barrage ranks 2-3",
                "Lv 43-47  Deadly Aspects x5",
                "Lv 48-52  Improved Tracking x5",
                "Lv 53-57  Entrapment x5",
                "Lv 58-60  Surefooted x3",
            },
        },
        {
            key = "pet", spec = 2, specName = "Marksmanship", label = "Pet Build Marksmanship", split = "16/35/0",
            method = "C0cBAAAAAAAAAAAAAAAAAAAAAMAMzw8AAAwMjZMDzHMGA;tttttrrrrrvvvoonlllllkkkihhhhhgiAAAAAOOLLPJJJJJKsss",
            picks = {
                {105011,1}, {105011,2}, {105011,3}, {105011,4}, {105011,5}, {105008,1}, {105008,2}, {105008,3},
                {105008,4}, {105008,5}, {105013,1}, {105013,2}, {105013,3}, {105005,1}, {105005,2}, {105004,1},
                {105002,1}, {105002,2}, {105002,3}, {105002,4}, {105002,5}, {105001,1}, {105001,2}, {105001,3},
                {104999,1}, {104998,1}, {104998,2}, {104998,3}, {104998,4}, {104998,5}, {104997,1}, {104999,2},
                {104960,1}, {104960,2}, {104960,3}, {104960,4}, {104960,5}, {104975,1}, {104975,2}, {104972,1},
                {104972,2}, {104976,1}, {104969,1}, {104969,2}, {104969,3}, {104969,4}, {104969,5}, {104970,1},
                {105009,1}, {105009,2}, {105009,3},
            },
            summary = {
                "Lv 10-14  Lethal Attacks x5",
                "Lv 15-19  Careful Aim x5",
                "Lv 20-22  Hawk Eye x3",
                "Lv 23-24  Rapid Killing x2",
                "Lv 25  Trueshot Aura x1",
                "Lv 26-30  Mortal Shots x5",
                "Lv 31-33  Barrage x3",
                "Lv 34  Rapid Recuperation x1",
                "Lv 35-39  Ranged Weapon Specialization x5",
                "Lv 40  Sniper Shot x1",
                "Lv 41  Rapid Recuperation ranks 2-2",
                "Lv 42-46  Deadly Aspects x5",
                "Lv 47-48  Focused Fire x2",
                "Lv 49-50  Improved Revive Pet x2",
                "Lv 51  Endurance Training x1",
                "Lv 52-56  Unleashed Fury x5",
                "Lv 57  Bestial Swiftness x1",
                "Lv 58-60  Efficiency x3",
            },
        },
    },
}

return ns.talents
