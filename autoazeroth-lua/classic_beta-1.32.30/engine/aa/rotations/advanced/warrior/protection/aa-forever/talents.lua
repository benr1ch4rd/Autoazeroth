-- Protection Warrior (Forever) -- talents.lua
--
-- Recommended talent build(s) for WoW Forever (classic_beta), 51 points = levels 10-60.
--
-- SOURCE: Method, https://www.method.gg/wow-forever/class-guides/protection-warrior/talents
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
    { key = "raid", label = "Standard Raid", spec = 3, split = "17/3/31", points = 51,
      source = "https://www.method.gg/wow-forever/class-guides/protection-warrior/talents",
      picks = {
        {105976,1}, {105976,2}, {105976,3}, {105976,4}, {105976,5}, {105975,1},  -- levels 10-15
        {105975,2}, {105975,3}, {105975,4}, {105975,5}, {105969,1}, {105969,2},  -- levels 16-21
        {105969,3}, {105971,1}, {105971,2}, {105970,1}, {110856,1}, {110856,2},  -- levels 22-27
        {110856,3}, {105966,1}, {105965,1}, {105964,1}, {105964,2}, {105961,1},  -- levels 28-33
        {105961,2}, {105962,1}, {105962,2}, {105962,3}, {105962,4}, {105962,5},  -- levels 34-39
        {105959,1}, {105957,1}, {105957,2}, {105957,3}, {105957,4}, {105957,5},  -- levels 40-45
        {105956,1}, {105956,2}, {105956,3}, {105950,1}, {105950,2}, {105950,3},  -- levels 46-51
        {105947,1}, {105947,2}, {105954,1}, {105954,2}, {105954,3}, {105951,1},  -- levels 52-57
        {105939,1}, {105939,2}, {105939,3},  -- levels 58-60
      },
      -- order of first appearance, with ranks: Shield Specialization 5/5, Anticipation 5/5, Improved Revenge 3/3, Master of Defense 2/2, Last Stand 1/1, Defiance 3/3, Vanguard 1/1, Concussion Blow 1/1, Improved Shield Wall 2/2, Focused Rage 2/3, Bastion 5/5, Shield Slam 1/1, Deflection 5/5, Improved Rend 3/3, Deep Wounds 3/3, Impale 2/2, Improved Tactical Mastery 3/3, Anger Management 1/1, Cruelty 3/5
    },
    { key = "dungeon", label = "Standard Dungeon", spec = 3, split = "2/17/32", points = 51,
      source = "https://www.method.gg/wow-forever/class-guides/protection-warrior/talents",
      picks = {
        {105939,1}, {105939,2}, {105939,3}, {105939,4}, {105939,5}, {105937,1},  -- levels 10-15
        {105937,2}, {105937,3}, {105937,4}, {105937,5}, {105931,1}, {105931,2},  -- levels 16-21
        {105931,3}, {105931,4}, {105931,5}, {105976,1}, {105976,2}, {105976,3},  -- levels 22-27
        {105976,4}, {105976,5}, {105969,1}, {105969,2}, {105969,3}, {105972,1},  -- levels 28-33
        {105972,2}, {105972,3}, {105971,1}, {105971,2}, {110856,1}, {110856,2},  -- levels 34-39
        {110856,3}, {105970,1}, {105966,1}, {105963,1}, {105963,2}, {105965,1},  -- levels 40-45
        {105961,1}, {105961,2}, {105964,1}, {105962,1}, {105962,2}, {105962,3},  -- levels 46-51
        {105962,4}, {105962,5}, {105964,2}, {105959,1}, {105935,1}, {105961,3},  -- levels 52-57
        {105957,1}, {105957,2}, {113636,1},  -- levels 58-60
      },
      -- order of first appearance, with ranks: Cruelty 5/5, Unbridled Wrath 5/5, Enrage 5/5, Shield Specialization 5/5, Improved Revenge 3/3, Improved Thunder Clap 3/3, Master of Defense 2/2, Defiance 3/3, Last Stand 1/1, Vanguard 1/1, Improved Shield Bash 2/2, Concussion Blow 1/1, Focused Rage 3/3, Improved Shield Wall 2/2, Bastion 5/5, Shield Slam 1/1, Piercing Howl 1/1, Deflection 2/5, Reckless Swings 1/1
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
        AA.Log:Warn("Rotation", "Protection Warrior (Forever) talents.lua: %d problem(s), first: %s", #bad, bad[1])
    end
end
pcall(verifyTalents)

return ns.talentBuilds
