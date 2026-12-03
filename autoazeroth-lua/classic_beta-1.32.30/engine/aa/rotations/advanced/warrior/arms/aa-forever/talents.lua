-- Arms Warrior (Forever) -- talents.lua
--
-- Recommended talent build(s) for WoW Forever (classic_beta), 51 points = levels 10-60.
--
-- SOURCE: Method, https://www.method.gg/wow-forever/class-guides/arms-warrior/talents
-- (patch 1.60.1, last updated 4 Nov 2026). The page renders its builds from a talent
-- string, not prose; the ordered picks below are that string decoded with the page's own
-- script (ForeverTalents.min.js) against its own node data (ForeverTalentsData-1.60.1-2nov
-- .json). The decoded allocation was cross-checked against the build's first half (the
-- bit-packed final ranks): identical, and 51 points exactly.
--
-- NODE IDS are the client's TraitNode ids. Every id below is also a key of
-- AA.ClassicTalentBuilds.WARRIOR.nodes (aa/data/classic_beta/talent_builds.lua, harvested
-- from build_70532's own TraitNode tables), and every pick stays inside that node's maxRanks.
-- verifyTalents() below re-checks this at load and logs one warning on a mismatch.
--
-- picks: in order, one point per level from 10: { nodeID, rank }.
-- split: points in the Arms / Fury / Protection trees.
--
-- NOTHING IN THE ENGINE APPLIES THESE (no consumer of AA.ClassicTalentBuilds exists yet);
-- this file is data plus a self-check, readable as ns.talentBuilds.
local unlocker, AA, ns = ...

ns.talentBuilds = {
    { key = "standard", label = "Standard Arms", spec = 1, split = "32/19/0", points = 51,
      source = "https://www.method.gg/wow-forever/class-guides/arms-warrior/talents",
      picks = {
        {105956,1}, {105956,2}, {105956,3}, {105958,1}, {105958,2}, {105954,1},  -- levels 10-15
        {105954,2}, {105954,3}, {105952,1}, {105952,2}, {105951,1}, {105950,1},  -- levels 16-21
        {105950,2}, {105950,3}, {105958,3}, {105948,1}, {105948,2}, {105948,3},  -- levels 22-27
        {105947,1}, {105947,2}, {105949,1}, {105945,1}, {110524,1}, {110524,2},  -- levels 28-33
        {105944,1}, {105944,2}, {105944,3}, {105944,4}, {105944,5}, {110858,1},  -- levels 34-39
        {110858,2}, {105941,1}, {105939,1}, {105939,2}, {105939,3}, {105939,4},  -- levels 40-45
        {105939,5}, {105937,1}, {105937,2}, {105937,3}, {105937,4}, {105937,5},  -- levels 46-51
        {105931,1}, {105931,2}, {105931,3}, {105931,4}, {105931,5}, {113636,1},  -- levels 52-57
        {105932,1}, {105932,2}, {110857,1},  -- levels 58-60
      },
      -- order of first appearance, with ranks: Improved Rend 3/3, Improved Heroic Strike 3/3, Improved Tactical Mastery 3/3, Improved Overpower 2/2, Anger Management 1/1, Deep Wounds 3/3, Two-Handed Weapon Specialization 3/3, Impale 2/2, Spearing Strike 1/1, Sweeping Strikes 1/1, Bloodthrill 2/2, Weaponmaster 5/5, Improved Slam 2/2, Mortal Strike 1/1, Cruelty 5/5, Unbridled Wrath 5/5, Enrage 5/5, Reckless Swings 1/1, Improved Execute 2/2, Lingering Rage 1/5
    },
}

local function verifyTalents()
    local T = AA.ClassicTalentBuilds and AA.ClassicTalentBuilds.WARRIOR
    if not (T and T.nodes) then return end
    local bad = {}
    for _, b in ipairs(ns.talentBuilds) do
        local spent = {}
        for i, p in ipairs(b.picks) do
            local node = T.nodes[p[1]]
            if not node then
                bad[#bad + 1] = b.key .. " pick " .. i .. ": unknown node " .. tostring(p[1])
            else
                spent[p[1]] = (spent[p[1]] or 0) + 1
                if p[2] ~= spent[p[1]] or p[2] > node.maxRanks then
                    bad[#bad + 1] = b.key .. " pick " .. i .. ": bad rank on " .. tostring(node.name)
                end
            end
        end
        if #b.picks ~= b.points then
            bad[#bad + 1] = b.key .. ": " .. #b.picks .. " picks, expected " .. b.points
        end
    end
    if #bad > 0 and AA.Log and AA.Log.Warn then
        AA.Log:Warn("Rotation", "Arms Warrior (Forever) talents.lua: %d problem(s), first: %s", #bad, bad[1])
    end
end
pcall(verifyTalents)

return ns.talentBuilds
