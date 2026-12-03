-- Paladin Holy (Forever) -- talents.lua
-- TALENT BUILDS (data only, no logic). Loaded between spells.lua and gui.lua.
--
-- SOURCE: Method WoW Forever Holy Paladin guide, https://www.method.gg/wow-forever/class-guides/holy-paladin (+ /talents, /rotation-and-playstyle, /bis-gear-and-stats), fetched 2026-11-16, patch 1.60.1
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
    [105320] = { entry = 130014, maxRanks = 1, spell = 1310911, spec = 1, row = 7, col = 2, name = "Light's Vigil" },
    [105321] = { entry = 130015, maxRanks = 5, spell = 5923, spec = 1, row = 6, col = 3, name = "Holy Power" },
    [105323] = { entry = 130017, maxRanks = 1, spell = 1311606, spec = 1, row = 5, col = 2, name = "Holy Shock" },
    [105325] = { entry = 130019, maxRanks = 1, spell = 20216, spec = 1, row = 3, col = 1, name = "Divine Favor" },
    [105327] = { entry = 130021, maxRanks = 2, spell = 429144, spec = 1, row = 2, col = 4, name = "Purifying Power" },
    [105329] = { entry = 130023, maxRanks = 5, spell = 20210, spec = 1, row = 3, col = 2, name = "Illumination" },
    [105330] = { entry = 130024, maxRanks = 1, spell = 1328548, spec = 1, row = 4, col = 3, name = "Oath of Light" },
    [105332] = { entry = 130026, maxRanks = 5, spell = 20257, spec = 2, row = 1, col = 2, name = "Divine Intellect" },
    [105333] = { entry = 130027, maxRanks = 3, spell = 20237, spec = 1, row = 2, col = 1, name = "Healing Light" },
    [105335] = { entry = 130029, maxRanks = 5, spell = 20205, spec = 1, row = 1, col = 2, name = "Spiritual Focus" },
    [105699] = { entry = 130428, maxRanks = 2, spell = 26022, spec = 3, row = 3, col = 4, name = "Pursuit of Justice" },
    [105701] = { entry = 130430, maxRanks = 3, spell = 1311074, spec = 3, row = 2, col = 3, name = "Sanctified Judgement" },
    [105703] = { entry = 130432, maxRanks = 3, spell = 20117, spec = 3, row = 2, col = 2, name = "Conviction" },
    [105704] = { entry = 130433, maxRanks = 2, spell = 1237268, spec = 1, row = 3, col = 3, name = "Holy Conduit" },
    [105705] = { entry = 130434, maxRanks = 2, spell = 25956, spec = 3, row = 2, col = 1, name = "Improved Judgement" },
    [105706] = { entry = 130435, maxRanks = 5, spell = 20101, spec = 3, row = 1, col = 3, name = "Benediction" },
    [110871] = { entry = 137869, maxRanks = 2, spell = 1310899, spec = 1, row = 2, col = 2, name = "Reverence" },
    [110873] = { entry = 137871, maxRanks = 2, spell = 426065, spec = 1, row = 4, col = 2, name = "Infusion of Light" },
    [113631] = { entry = 141293, maxRanks = 2, spell = 1328550, spec = 1, row = 5, col = 3, name = "Boundless Light" },
}

ns.talentBuilds = {
    {
        key = "recommended", name = "Recommended Holy",
        split = "31/5/15", startLevel = 10,
        when = "The PvE build for raiding and dungeons: Healing Light, Reverence, Illumination, Holy Shock, Oath of Light, Holy Power, Light's Vigil, plus Divine Intellect and Conviction.",
        summary = {
            "Spiritual Focus 5/5",
            "Reverence 2/2",
            "Healing Light 3/3",
            "Illumination 5/5",
            "Divine Favor 1/1",
            "Infusion of Light 2/2",
            "Holy Conduit 2/2",
            "Oath of Light 1/1",
            "Holy Shock 1/1",
            "Boundless Light 2/2",
            "Purifying Power 1/2",
            "Holy Power 5/5",
            "Light's Vigil 1/1",
            "Divine Intellect 5/5",
            "Benediction 5/5",
            "Improved Judgement 2/2",
            "Conviction 3/3",
            "Sanctified Judgement 3/3",
            "Pursuit of Justice 2/2",
        },
        picks = {
            {105335,1}, {105335,2}, {105335,3}, {105335,4}, {105335,5}, {110871,1}, {110871,2}, {105333,1},
            {105333,2}, {105333,3}, {105329,1}, {105329,2}, {105329,3}, {105329,4}, {105329,5}, {105325,1},
            {110873,1}, {110873,2}, {105704,1}, {105704,2}, {105330,1}, {105323,1}, {113631,1}, {113631,2},
            {105327,1}, {105321,1}, {105321,2}, {105321,3}, {105321,4}, {105321,5}, {105320,1}, {105332,1},
            {105332,2}, {105332,3}, {105332,4}, {105332,5}, {105706,1}, {105706,2}, {105706,3}, {105706,4},
            {105706,5}, {105705,1}, {105705,2}, {105703,1}, {105703,2}, {105703,3}, {105701,1}, {105701,2},
            {105701,3}, {105699,1}, {105699,2},
        },
    },
}

return ns.talentBuilds
