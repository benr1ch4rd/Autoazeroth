-- Hunter Survival (Forever) -- talents.lua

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
    source = "method.gg/wow-forever/class-guides/survival-hunter/talents",
    builds = {
        {
            key = "weave", spec = 3, specName = "Survival", label = "Ranged / Melee Weaving Survival", split = "15/10/26",
            method = "C0cBAAAAAAAAAAAAAAAAAAAAAMAMGmHYMmZw8BDDAYMwA;fffffccbbbVWWWayyyyyQUUSStttttrrrrrAAAAAOOLLPJJJJJa",
            picks = {
                {104996,1}, {104996,2}, {104996,3}, {104996,4}, {104996,5}, {104993,1}, {104993,2}, {104992,1},
                {104992,2}, {104992,3}, {104986,1}, {104987,1}, {104987,2}, {104987,3}, {104991,1}, {110861,1},
                {110861,2}, {110861,3}, {110861,4}, {110861,5}, {104981,1}, {104985,1}, {104985,2}, {104983,1},
                {104983,2}, {105011,1}, {105011,2}, {105011,3}, {105011,4}, {105011,5}, {105008,1}, {105008,2},
                {105008,3}, {105008,4}, {105008,5}, {104960,1}, {104960,2}, {104960,3}, {104960,4}, {104960,5},
                {104975,1}, {104975,2}, {104972,1}, {104972,2}, {104976,1}, {104969,1}, {104969,2}, {104969,3},
                {104969,4}, {104969,5}, {104991,2},
            },
            summary = {
                "Lv 10-14  Improved Tracking x5",
                "Lv 15-16  Savage Strikes x2",
                "Lv 17-19  Survivalist x3",
                "Lv 20  Deterrence x1",
                "Lv 21-23  Surefooted x3",
                "Lv 24  Clever Traps x1",
                "Lv 25-29  Predator's Edge x5",
                "Lv 30  Strider Kick x1",
                "Lv 31-32  Expose Prey x2",
                "Lv 33-34  Resourcefulness x2",
                "Lv 35-39  Lethal Attacks x5",
                "Lv 40-44  Careful Aim x5",
                "Lv 45-49  Deadly Aspects x5",
                "Lv 50-51  Focused Fire x2",
                "Lv 52-53  Improved Revive Pet x2",
                "Lv 54  Endurance Training x1",
                "Lv 55-59  Unleashed Fury x5",
                "Lv 60  Clever Traps ranks 2-2",
            },
        },
        {
            key = "full", spec = 3, specName = "Survival", label = "Full Melee Survival", split = "16/10/25",
            method = "C0cBAAAAAAAAAAAAAAAAAAAAAMghxw8AjxMjBjTYAAjBOB;fffffcceeeVWWWeYyyyyQUUSSAAAAAOOLLPJJJJJGtttttrrrrr",
            picks = {
                {104996,1}, {104996,2}, {104996,3}, {104996,4}, {104996,5}, {104993,1}, {104993,2}, {104995,1},
                {104995,2}, {104995,3}, {104986,1}, {104987,1}, {104987,2}, {104987,3}, {104995,4}, {104989,1},
                {110861,1}, {110861,2}, {110861,3}, {110861,4}, {104981,1}, {104985,1}, {104985,2}, {104983,1},
                {104983,2}, {104960,1}, {104960,2}, {104960,3}, {104960,4}, {104960,5}, {104975,1}, {104975,2},
                {104972,1}, {104972,2}, {104976,1}, {104969,1}, {104969,2}, {104969,3}, {104969,4}, {104969,5},
                {104966,1}, {105011,1}, {105011,2}, {105011,3}, {105011,4}, {105011,5}, {105008,1}, {105008,2},
                {105008,3}, {105008,4}, {105008,5},
            },
            summary = {
                "Lv 10-14  Improved Tracking x5",
                "Lv 15-16  Savage Strikes x2",
                "Lv 17-19  Deflection x3",
                "Lv 20  Deterrence x1",
                "Lv 21-23  Surefooted x3",
                "Lv 24  Deflection ranks 4-4",
                "Lv 25  Counterattack x1",
                "Lv 26-29  Predator's Edge x4",
                "Lv 30  Strider Kick x1",
                "Lv 31-32  Expose Prey x2",
                "Lv 33-34  Resourcefulness x2",
                "Lv 35-39  Deadly Aspects x5",
                "Lv 40-41  Focused Fire x2",
                "Lv 42-43  Improved Revive Pet x2",
                "Lv 44  Endurance Training x1",
                "Lv 45-49  Unleashed Fury x5",
                "Lv 50  Summon Hawk x1",
                "Lv 51-55  Lethal Attacks x5",
                "Lv 56-60  Careful Aim x5",
            },
        },
    },
}

return ns.talents
