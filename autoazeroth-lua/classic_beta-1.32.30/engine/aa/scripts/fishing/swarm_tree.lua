-- aa/scripts/fishing/swarm_tree.lua
-- AA.FishingSwarmTree -- builds the Expansion > Zone > Swarm tree the Fishing
-- panel's "Swarm Names" filter renders (owner, 2026-09-13: "a dropdown list with
-- a list of expansions, then zones then swarm name from that zone so users can
-- toggle individual swarms on and off").
--
-- PURE: no WoW API, no config, no frames. The panel resolves live things (uiMap
-- names via C_Map) and hands them in. That is what lets
-- tools/test_fishing_swarm_tree.lua run it on real PUC-Lua 5.1 against the real
-- pool data.
--
-- === WHAT THE DATA ACTUALLY COVERS (measured 2026-09-13) ===================
-- 252 pools. Only 124 have ANY zone: 78 from Wowhead (the category listing's
-- `location` and the page mapper are empty for the other 155 -- Wowhead has no
-- location for them at all, checked live), 98 from GatherMate2 positions, 124
-- in the union. 19 (the TDB-only rows) have no expansion. So every expansion
-- gets an "Unknown zone" group and there is an "Unknown expansion" group --
-- a pool with no zone must still be toggleable, and hiding it would make the
-- filter look complete when it is not.
--
-- === SHAPE ==================================================================
--   { { text = "Midnight", children = {
--         { text = "Harandar", children = {
--             { key = "Midnight|Harandar|sunbath school", text = "Sunbath School",
--               ids = { 555861, 555863, 555864 } }, ... } }, ... } }, ... }
-- Groups carry `text` + `children`; leaves carry `key` + `text` + `ids`.
--
-- ONE LEAF PER NAME PER ZONE. Wowhead lists the same pool name under several
-- object ids (three "Sunbath School" rows, many "Floating Debris"), and a user
-- toggling "Sunbath School" means all of them -- so they collapse and the leaf
-- carries every id. A pool found in TWO zones appears under both; the leaves
-- have different keys but share ids, and the panel derives every leaf's tick
-- from the id set, so the two can never disagree.
local Host, AA = ...

local M = {}

M.UNKNOWN_ZONE = "Unknown zone"
M.UNKNOWN_EXPANSION = "Unknown expansion"

-- Newest first, the gatherer route picker's order (gatherer/script.lua).
M.EXPANSIONS = {
    "Midnight", "The War Within", "Dragonflight", "Shadowlands",
    "Battle for Azeroth", "Legion", "Warlords of Draenor", "Mists of Pandaria",
    "Cataclysm", "Wrath of the Lich King", "The Burning Crusade", "Classic",
}

-- "Eversong Woods, Zul'Aman" -> { "Eversong Woods", "Zul'Aman" }. The Lists
-- projection joins the harvest's zone LIST into a string (lists_gather.lua), and
-- a user-edited list row is a string too, so the string is the input here.
function M.SplitZones(s)
    local out = {}
    if type(s) == "table" then
        for _, z in ipairs(s) do
            if type(z) == "string" and z ~= "" then out[#out + 1] = z end
        end
        return out
    end
    if type(s) ~= "string" then return out end
    for tok in s:gmatch("[^,]+") do
        local z = tok:match("^%s*(.-)%s*$")
        if z ~= "" then out[#out + 1] = z end
    end
    return out
end

local function expansionRank(exp)
    for i, e in ipairs(M.EXPANSIONS) do
        if e == exp then return i end
    end
    return #M.EXPANSIONS + 1
end

-- entries     map id -> row { name=, expansion=, zones= } (Lists:Entries shape;
--             ids may be strings in a user profile, so they are tonumber'd)
-- extraZones  optional map id -> { zoneName, ... } (GatherMate2 uiMaps, already
--             resolved to names by the caller)
function M.Build(entries, extraZones)
    -- exp -> zone -> lowername -> leaf
    local byExp = {}
    local nLeaves = 0
    for rawId, row in pairs(entries or {}) do
        local id = tonumber(rawId)
        local name = type(row) == "table" and row.name
        if id and type(name) == "string" and name ~= "" then
            local exp = row.expansion
            if type(exp) ~= "string" or exp == "" then exp = M.UNKNOWN_EXPANSION end

            local zones, seen = {}, {}
            for _, z in ipairs(M.SplitZones(row.zones)) do
                if not seen[z] then seen[z] = true; zones[#zones + 1] = z end
            end
            local extra = extraZones and extraZones[id]
            if type(extra) == "table" then
                for _, z in ipairs(extra) do
                    if type(z) == "string" and z ~= "" and not seen[z] then
                        seen[z] = true; zones[#zones + 1] = z
                    end
                end
            end
            if #zones == 0 then zones[1] = M.UNKNOWN_ZONE end

            byExp[exp] = byExp[exp] or {}
            local low = name:lower()
            for _, z in ipairs(zones) do
                local zt = byExp[exp][z]
                if not zt then zt = {}; byExp[exp][z] = zt end
                local leaf = zt[low]
                if not leaf then
                    leaf = { key = exp .. "|" .. z .. "|" .. low, text = name, ids = {} }
                    zt[low] = leaf
                    nLeaves = nLeaves + 1
                end
                local dup = false
                for _, have in ipairs(leaf.ids) do if have == id then dup = true break end end
                if not dup then leaf.ids[#leaf.ids + 1] = id end
            end
        end
    end

    local expNames = {}
    for exp in pairs(byExp) do expNames[#expNames + 1] = exp end
    table.sort(expNames, function(a, b)
        local ra, rb = expansionRank(a), expansionRank(b)
        if ra ~= rb then return ra < rb end
        return a < b
    end)

    local tree = {}
    for _, exp in ipairs(expNames) do
        local zoneNames = {}
        for z in pairs(byExp[exp]) do zoneNames[#zoneNames + 1] = z end
        table.sort(zoneNames, function(a, b)
            if a == M.UNKNOWN_ZONE then return false end
            if b == M.UNKNOWN_ZONE then return true end
            return a < b
        end)
        local zoneNodes = {}
        for _, z in ipairs(zoneNames) do
            local leaves = {}
            for _, leaf in pairs(byExp[exp][z]) do
                table.sort(leaf.ids)
                leaves[#leaves + 1] = leaf
            end
            table.sort(leaves, function(a, b) return a.text:lower() < b.text:lower() end)
            zoneNodes[#zoneNodes + 1] = { text = z, children = leaves }
        end
        tree[#tree + 1] = { text = exp, children = zoneNodes }
    end
    return tree, nLeaves
end

-- Every leaf in the tree, depth-first, for the panel's tick recompute.
function M.Leaves(tree, out)
    out = out or {}
    for _, node in ipairs(tree or {}) do
        if node.children then
            M.Leaves(node.children, out)
        elseif node.key then
            out[#out + 1] = node
        end
    end
    return out
end

-- A leaf is ON unless ANY of its ids is disabled. "Any", not "all": the ids are
-- the same pool under different object ids, and the user switched the pool off.
function M.LeafEnabled(leaf, disabled)
    if type(disabled) ~= "table" then return true end
    for _, id in ipairs(leaf.ids or {}) do
        if disabled[id] or disabled[tostring(id)] then return false end
    end
    return true
end

if AA then AA.FishingSwarmTree = M end
return M
