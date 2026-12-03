-- Paladin Protection (Forever) -- talents.lua
-- TALENT BUILDS (data only, no logic). Loaded between spells.lua and gui.lua.
--
-- SOURCE: Method WoW Forever Protection Paladin guide, https://www.method.gg/wow-forever/class-guides/protection-paladin (+ /talents, /rotation-and-playstyle, /bis-gear-and-stats), fetched 2026-11-16, patch 1.60.1
-- The build strings on that page are Method talent-calculator codes. Each was
-- decoded here: part 2 of the string is the pick ORDER, one letter per point, and the
-- letter indexes the 52-node Paladin tree sorted by node id (A-Z then a-z). The
-- mapping was validated, not assumed: every ranked-up node stays within maxRanks and
-- every pick respects the 5-points-per-row tier gate, for all 7 full builds on the three
-- paladin pages. Node ids / entries / names below are the ones in
-- aa/data/classic_beta/talent_builds.lua (checked there against the client's own
-- TraitNode tables). That file also carries the leveling builds; this file carries
-- the END-GAME builds Method recommends.
--
-- picks[i] = { nodeID, rank }: point i is taken at level 9+i (51 points, levels 10-60).
-- The same shape as AA.ClassicTalentBuilds[...].builds[n].picks, so a talent applier
-- written for that table can consume these unchanged. split = Holy/Protection/
-- Retribution points, by the tree tags in talent_builds.lua.
local unlocker, AA, ns = ...

ns.talentTree = 1100       -- PALADIN tree id, aa/data/classic_beta/talent_builds.lua
ns.talentNodes = {
    [105323] = { entry = 130017, maxRanks = 1, spell = 1311606, spec = 1, row = 5, col = 2, name = "Holy Shock" },
    [105324] = { entry = 130018, maxRanks = 2, spell = 1310904, spec = 1, row = 4, col = 1, name = "Divine Precision" },
    [105325] = { entry = 130019, maxRanks = 1, spell = 20216, spec = 1, row = 3, col = 1, name = "Divine Favor" },
    [105327] = { entry = 130021, maxRanks = 2, spell = 429144, spec = 1, row = 2, col = 4, name = "Purifying Power" },
    [105332] = { entry = 130026, maxRanks = 5, spell = 20257, spec = 2, row = 1, col = 2, name = "Divine Intellect" },
    [105334] = { entry = 130028, maxRanks = 5, spell = 20224, spec = 1, row = 2, col = 3, name = "Improved Seals" },
    [105625] = { entry = 130349, maxRanks = 1, spell = 1311015, spec = 2, row = 3, col = 1, name = "Templar's Bulwark" },
    [105626] = { entry = 130350, maxRanks = 5, spell = 20127, spec = 2, row = 1, col = 3, name = "Redoubt" },
    [105627] = { entry = 130351, maxRanks = 5, spell = 20177, spec = 2, row = 5, col = 3, name = "Reckoning" },
    [105628] = { entry = 130352, maxRanks = 1, spell = 20925, spec = 2, row = 5, col = 2, name = "Holy Shield" },
    [105630] = { entry = 130354, maxRanks = 5, spell = 20143, spec = 2, row = 3, col = 4, name = "Toughness" },
    [105632] = { entry = 130356, maxRanks = 2, spell = 1224697, spec = 2, row = 2, col = 4, name = "Sacred Duty" },
    [105634] = { entry = 130358, maxRanks = 3, spell = 20468, spec = 2, row = 4, col = 2, name = "Improved Righteous Fury" },
    [105636] = { entry = 130360, maxRanks = 5, spell = 20096, spec = 2, row = 4, col = 3, name = "Anticipation" },
    [105638] = { entry = 130362, maxRanks = 3, spell = 20189, spec = 2, row = 2, col = 1, name = "Precision" },
    [105699] = { entry = 130428, maxRanks = 2, spell = 26022, spec = 3, row = 3, col = 4, name = "Pursuit of Justice" },
    [105700] = { entry = 130429, maxRanks = 1, spell = 1311087, spec = 3, row = 4, col = 2, name = "Sacred Arbiter" },
    [105701] = { entry = 130430, maxRanks = 3, spell = 1311074, spec = 3, row = 2, col = 3, name = "Sanctified Judgement" },
    [105703] = { entry = 130432, maxRanks = 3, spell = 20117, spec = 3, row = 2, col = 2, name = "Conviction" },
    [105704] = { entry = 130433, maxRanks = 2, spell = 1237268, spec = 1, row = 3, col = 3, name = "Holy Conduit" },
    [105705] = { entry = 130434, maxRanks = 2, spell = 25956, spec = 3, row = 2, col = 1, name = "Improved Judgement" },
    [105706] = { entry = 130435, maxRanks = 5, spell = 20101, spec = 3, row = 1, col = 3, name = "Benediction" },
    [105707] = { entry = 130436, maxRanks = 5, spell = 20060, spec = 3, row = 1, col = 2, name = "Deflection" },
    [110871] = { entry = 137869, maxRanks = 2, spell = 1310899, spec = 1, row = 2, col = 2, name = "Reverence" },
    [110872] = { entry = 137870, maxRanks = 2, spell = 1310905, spec = 1, row = 5, col = 1, name = "Consecrated Ground" },
    [110873] = { entry = 137871, maxRanks = 2, spell = 426065, spec = 1, row = 4, col = 2, name = "Infusion of Light" },
    [110874] = { entry = 137872, maxRanks = 2, spell = 20150, spec = 2, row = 3, col = 3, name = "Shield Specialization" },
    [110875] = { entry = 137873, maxRanks = 1, spell = 1328544, spec = 2, row = 7, col = 2, name = "Shieldsworn" },
    [110878] = { entry = 137876, maxRanks = 1, spell = 1310994, spec = 2, row = 4, col = 1, name = "Swift Judgement" },
    [110879] = { entry = 137877, maxRanks = 3, spell = 1311034, spec = 2, row = 6, col = 3, name = "Iron Creed" },
    [113630] = { entry = 141292, maxRanks = 5, spell = 20262, spec = 1, row = 1, col = 3, name = "Divine Strength" },
}

ns.talentBuilds = {
    {
        key = "standard", name = "Standard Prot: Sacred Arbiter",
        split = "0/35/16", startLevel = 10,
        when = "The standard tank build: Shieldsworn, Iron Creed, Sacred Arbiter, Pursuit of Justice. Take 5/5 Anticipation for crit immunity.",
        summary = {
            "Redoubt 5/5",
            "Sacred Duty 2/2",
            "Precision 3/3",
            "Templar's Bulwark 1/1",
            "Toughness 3/5",
            "Shield Specialization 2/2",
            "Anticipation 5/5",
            "Improved Righteous Fury 3/3",
            "Swift Judgement 1/1",
            "Holy Shield 1/1",
            "Reckoning 5/5",
            "Iron Creed 3/3",
            "Shieldsworn 1/1",
            "Deflection 5/5",
            "Sanctified Judgement 3/3",
            "Conviction 3/3",
            "Improved Judgement 2/2",
            "Pursuit of Justice 2/2",
            "Sacred Arbiter 1/1",
        },
        picks = {
            {105626,1}, {105626,2}, {105626,3}, {105626,4}, {105626,5}, {105632,1}, {105632,2}, {105638,1},
            {105638,2}, {105638,3}, {105625,1}, {105630,1}, {105630,2}, {110874,1}, {110874,2}, {105636,1},
            {105636,2}, {105636,3}, {105636,4}, {105636,5}, {105634,1}, {105634,2}, {105634,3}, {110878,1},
            {105628,1}, {105627,1}, {105627,2}, {105627,3}, {105627,4}, {105627,5}, {110879,1}, {110879,2},
            {110879,3}, {110875,1}, {105707,1}, {105707,2}, {105707,3}, {105707,4}, {105707,5}, {105701,1},
            {105701,2}, {105701,3}, {105703,1}, {105703,2}, {105703,3}, {105705,1}, {105705,2}, {105699,1},
            {105699,2}, {105700,1}, {105630,3},
        },
    },
    {
        key = "seals", name = "Standard Prot: Improved Seals",
        split = "10/31/10", startLevel = 10,
        when = "Same, but 5 points into Improved Seals instead of Sacred Arbiter (use if Sacred Arbiter does not scale with Holy damage).",
        summary = {
            "Redoubt 5/5",
            "Precision 3/3",
            "Sacred Duty 2/2",
            "Templar's Bulwark 1/1",
            "Shield Specialization 2/2",
            "Toughness 2/5",
            "Anticipation 2/5",
            "Improved Righteous Fury 3/3",
            "Swift Judgement 1/1",
            "Holy Shield 1/1",
            "Reckoning 5/5",
            "Iron Creed 3/3",
            "Shieldsworn 1/1",
            "Divine Strength 5/5",
            "Improved Seals 5/5",
            "Deflection 5/5",
            "Sanctified Judgement 3/3",
            "Improved Judgement 2/2",
        },
        picks = {
            {105626,1}, {105626,2}, {105626,3}, {105626,4}, {105626,5}, {105638,1}, {105638,2}, {105638,3},
            {105632,1}, {105632,2}, {105625,1}, {110874,1}, {110874,2}, {105630,1}, {105630,2}, {105636,1},
            {105636,2}, {105634,1}, {105634,2}, {105634,3}, {110878,1}, {105628,1}, {105627,1}, {105627,2},
            {105627,3}, {105627,4}, {105627,5}, {110879,1}, {110879,2}, {110879,3}, {110875,1}, {113630,1},
            {113630,2}, {113630,3}, {113630,4}, {113630,5}, {105334,1}, {105334,2}, {105334,3}, {105334,4},
            {105334,5}, {105707,1}, {105707,2}, {105707,3}, {105707,4}, {105707,5}, {105701,1}, {105701,2},
            {105701,3}, {105705,1}, {105705,2},
        },
    },
    {
        key = "seals_pursuit", name = "Improved Seals and Pursuit of Justice",
        split = "8/31/12", startLevel = 10,
        when = "The middle ground: 3/5 Improved Seals and Pursuit of Justice (movement speed).",
        summary = {
            "Redoubt 5/5",
            "Precision 3/3",
            "Sacred Duty 2/2",
            "Templar's Bulwark 1/1",
            "Shield Specialization 2/2",
            "Toughness 2/5",
            "Anticipation 2/5",
            "Improved Righteous Fury 3/3",
            "Swift Judgement 1/1",
            "Holy Shield 1/1",
            "Reckoning 5/5",
            "Iron Creed 3/3",
            "Shieldsworn 1/1",
            "Divine Strength 5/5",
            "Improved Seals 3/5",
            "Deflection 5/5",
            "Sanctified Judgement 3/3",
            "Improved Judgement 2/2",
            "Pursuit of Justice 2/2",
        },
        picks = {
            {105626,1}, {105626,2}, {105626,3}, {105626,4}, {105626,5}, {105638,1}, {105638,2}, {105638,3},
            {105632,1}, {105632,2}, {105625,1}, {110874,1}, {110874,2}, {105630,1}, {105630,2}, {105636,1},
            {105636,2}, {105634,1}, {105634,2}, {105634,3}, {110878,1}, {105628,1}, {105627,1}, {105627,2},
            {105627,3}, {105627,4}, {105627,5}, {110879,1}, {110879,2}, {110879,3}, {110875,1}, {113630,1},
            {113630,2}, {113630,3}, {113630,4}, {113630,5}, {105334,1}, {105334,2}, {105707,1}, {105707,2},
            {105707,3}, {105707,4}, {105707,5}, {105701,1}, {105701,2}, {105701,3}, {105334,3}, {105705,1},
            {105705,2}, {105699,1}, {105699,2},
        },
    },
    {
        key = "shock", name = "Shock Prot",
        split = "22/21/8", startLevel = 10,
        when = "Holy Shock tank build: more damage and Consecrated Ground, gives up Shieldsworn, Iron Creed and some mitigation. Least mana efficient.",
        summary = {
            "Redoubt 5/5",
            "Precision 3/3",
            "Divine Intellect 5/5",
            "Shield Specialization 2/2",
            "Templar's Bulwark 1/1",
            "Swift Judgement 1/1",
            "Improved Righteous Fury 3/3",
            "Holy Shield 1/1",
            "Divine Strength 5/5",
            "Improved Seals 5/5",
            "Holy Conduit 2/2",
            "Reverence 2/2",
            "Purifying Power 2/2",
            "Divine Favor 1/1",
            "Divine Precision 2/2",
            "Infusion of Light 1/2",
            "Holy Shock 1/1",
            "Consecrated Ground 1/2",
            "Benediction 5/5",
            "Sanctified Judgement 3/3",
        },
        picks = {
            {105626,1}, {105626,2}, {105626,3}, {105626,4}, {105626,5}, {105638,1}, {105638,2}, {105638,3},
            {105332,1}, {105332,2}, {105332,3}, {105332,4}, {105332,5}, {110874,1}, {110874,2}, {105625,1},
            {110878,1}, {105634,1}, {105634,2}, {105634,3}, {105628,1}, {113630,1}, {113630,2}, {113630,3},
            {113630,4}, {113630,5}, {105334,1}, {105334,2}, {105334,3}, {105334,4}, {105334,5}, {105704,1},
            {105704,2}, {110871,1}, {110871,2}, {105327,1}, {105327,2}, {105325,1}, {105324,1}, {105324,2},
            {110873,1}, {105323,1}, {110872,1}, {105706,1}, {105706,2}, {105706,3}, {105706,4}, {105706,5},
            {105701,1}, {105701,2}, {105701,3},
        },
    },
}

return ns.talentBuilds
