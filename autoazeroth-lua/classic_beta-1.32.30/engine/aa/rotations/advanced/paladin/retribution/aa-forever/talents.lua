-- Paladin Retribution (Forever) -- talents.lua
-- TALENT BUILDS (data only, no logic). Loaded between spells.lua and gui.lua.
--
-- SOURCE: Method WoW Forever Retribution Paladin guide, https://www.method.gg/wow-forever/class-guides/retribution-paladin (+ /talents, /rotation-and-playstyle, /bis-gear-and-stats), fetched 2026-11-16, patch 1.60.1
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
    [105331] = { entry = 130025, maxRanks = 2, spell = 9453, spec = 3, row = 3, col = 2, name = "Unyielding Faith" },
    [105332] = { entry = 130026, maxRanks = 5, spell = 20257, spec = 2, row = 1, col = 2, name = "Divine Intellect" },
    [105334] = { entry = 130028, maxRanks = 5, spell = 20224, spec = 1, row = 2, col = 3, name = "Improved Seals" },
    [105638] = { entry = 130362, maxRanks = 3, spell = 20189, spec = 2, row = 2, col = 1, name = "Precision" },
    [105692] = { entry = 130421, maxRanks = 1, spell = 1310735, spec = 3, row = 7, col = 2, name = "Unsealed Wrath" },
    [105693] = { entry = 130422, maxRanks = 3, spell = 20049, spec = 3, row = 5, col = 3, name = "Vengeance" },
    [105694] = { entry = 130423, maxRanks = 1, spell = 20066, spec = 3, row = 5, col = 2, name = "Repentance" },
    [105696] = { entry = 130425, maxRanks = 1, spell = 20375, spec = 3, row = 3, col = 3, name = "Seal of Command" },
    [105697] = { entry = 130426, maxRanks = 3, spell = 20111, spec = 3, row = 4, col = 4, name = "Two-Handed Weapon Specialization" },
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
    [110882] = { entry = 137880, maxRanks = 5, spell = 1311084, spec = 3, row = 6, col = 3, name = "Champion of the Light" },
    [113630] = { entry = 141292, maxRanks = 5, spell = 20262, spec = 1, row = 1, col = 3, name = "Divine Strength" },
}

ns.talentBuilds = {
    {
        key = "deep", name = "Deep Retribution DPS",
        split = "12/8/31", startLevel = 10,
        when = "Two-handed melee build, capstone Unsealed Wrath. Seal of Command + Judgement, swap to Righteousness at 3 stacks.",
        summary = {
            "Divine Strength 5/5",
            "Improved Seals 5/5",
            "Holy Conduit 2/2",
            "Divine Intellect 5/5",
            "Precision 3/3",
            "Benediction 5/5",
            "Sanctified Judgement 3/3",
            "Conviction 3/3",
            "Improved Judgement 2/2",
            "Unyielding Faith 1/2",
            "Seal of Command 1/1",
            "Pursuit of Justice 2/2",
            "Two-Handed Weapon Specialization 3/3",
            "Sacred Arbiter 1/1",
            "Vengeance 3/3",
            "Repentance 1/1",
            "Champion of the Light 5/5",
            "Unsealed Wrath 1/1",
        },
        picks = {
            {113630,1}, {113630,2}, {113630,3}, {113630,4}, {113630,5}, {105334,1}, {105334,2}, {105334,3},
            {105334,4}, {105334,5}, {105704,1}, {105704,2}, {105332,1}, {105332,2}, {105332,3}, {105332,4},
            {105332,5}, {105638,1}, {105638,2}, {105638,3}, {105706,1}, {105706,2}, {105706,3}, {105706,4},
            {105706,5}, {105701,1}, {105701,2}, {105701,3}, {105703,1}, {105703,2}, {105703,3}, {105705,1},
            {105705,2}, {105331,1}, {105696,1}, {105699,1}, {105699,2}, {105697,1}, {105697,2}, {105697,3},
            {105700,1}, {105693,1}, {105693,2}, {105693,3}, {105694,1}, {110882,1}, {110882,2}, {110882,3},
            {110882,4}, {110882,5}, {105692,1},
        },
    },
    {
        key = "shock", name = "Holy Shock DPS",
        split = "23/0/28", startLevel = 10,
        when = "Spell power build: Holy Shock first, then Retribution. Seal of Righteousness, Consecration buffed by Consecrated Ground.",
        summary = {
            "Divine Strength 5/5",
            "Improved Seals 5/5",
            "Reverence 2/2",
            "Divine Favor 1/1",
            "Holy Conduit 2/2",
            "Purifying Power 2/2",
            "Infusion of Light 1/2",
            "Divine Precision 2/2",
            "Holy Shock 1/1",
            "Consecrated Ground 2/2",
            "Benediction 5/5",
            "Sanctified Judgement 3/3",
            "Conviction 3/3",
            "Improved Judgement 2/2",
            "Seal of Command 1/1",
            "Pursuit of Justice 2/2",
            "Sacred Arbiter 1/1",
            "Two-Handed Weapon Specialization 3/3",
            "Vengeance 3/3",
            "Deflection 2/5",
            "Champion of the Light 3/5",
        },
        picks = {
            {113630,1}, {113630,2}, {113630,3}, {113630,4}, {113630,5}, {105334,1}, {105334,2}, {105334,3},
            {105334,4}, {105334,5}, {110871,1}, {110871,2}, {105325,1}, {105704,1}, {105704,2}, {105327,1},
            {105327,2}, {110873,1}, {105324,1}, {105324,2}, {105323,1}, {110872,1}, {110872,2}, {105706,1},
            {105706,2}, {105706,3}, {105706,4}, {105706,5}, {105701,1}, {105701,2}, {105701,3}, {105703,1},
            {105703,2}, {105703,3}, {105705,1}, {105705,2}, {105696,1}, {105699,1}, {105699,2}, {105700,1},
            {105697,1}, {105697,2}, {105697,3}, {105693,1}, {105693,2}, {105693,3}, {105707,1}, {105707,2},
            {110882,1}, {110882,2}, {110882,3},
        },
    },
}

return ns.talentBuilds
