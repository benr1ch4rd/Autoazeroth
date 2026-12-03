-- aa/scripts/gatherer/node_tree.lua
--
-- Expansion > Zone > Species tree for the Gatherer's node pickers, built from
-- the per-flavour gathering lists. Rendered by UI.TreeCheckDropdown (tri-state
-- groups, a tick box per leaf), the same control the Fishing panel's swarm
-- filter uses.
--
-- PURE: no WoW API, no config, no frames. The panel resolves live things and
-- hands them in. That is what lets tools/test_gatherer_node_tree.lua run this
-- on real PUC-Lua 5.1 against the real node data, and it is the only reason
-- any of this is testable at all -- so keep it that way.
--
-- MODELLED ON aa/scripts/fishing/swarm_tree.lua, deliberately, down to the
-- node shape ({ text=, children= } for a group, { key=, text= } for a leaf)
-- and the sort rules. Two things differ, both for a reason:
--
--   1. A LEAF CARRIES A `species` FIELD -- the gatherer's settings key
--      ("herb_silverleaf", "ore_copper_vein"). Detection reads that key
--      directly (enabledBaseNames / idNodeMatch call S:Get(species)), so the
--      tree toggles exactly the thing the detector already consults. The
--      fishing tree instead writes a disabled-ID set, because fishing has no
--      per-species setting to hook.
--   2. ONE SPECIES APPEARS UNDER EVERY ZONE IT GROWS IN, so its leaf KEY is
--      "<expansion>|<zone>|<species>" to stay unique, while several leaves
--      share one `species`. The panel must therefore re-derive every leaf's
--      tick from the settings after each click, exactly as fishing/panel.lua
--      does -- otherwise Peacebloom ticked under Elwynn would still read
--      unticked under Westfall.
--
-- === HONESTY: THE UNKNOWN BUCKETS ARE NOT OPTIONAL ======================
--
-- A node with no zone goes under "Unknown zone"; one with no expansion goes
-- under "Unknown expansion". They are NOT hidden. A hidden entry makes the
-- filter look complete when it is not, and the user cannot toggle something
-- they cannot see. This matters more here than it does for fishing: the
-- classic node lists are inherited vanilla data whose zone coverage is patchy
-- and whose ids are, 50 of 54, unverified in-world ([CBGATH-4.11]).
--
-- === WHY GROUPING IS BY NAME, NOT BY ID ==================================
--
-- Seven mining names carry several entry ids (Copper Vein is 1731 AND 103714;
-- Iron Deposit is 1735/103710/103712). A species is one row in this tree with
-- all of its ids attached. Reading the data's own `byName` instead would keep
-- only the LAST id per name, which for Copper Vein discards 1731 -- the one id
-- confirmed in the live client.

local Host, AA = ...

local M = {}

M.UNKNOWN_ZONE = "Unknown zone"
M.UNKNOWN_EXPANSION = "Unknown expansion"

-- Newest first. Same list and order as the Fishing swarm tree and the
-- gatherer's own route picker, so the three read alike.
M.EXPANSIONS = {
    "Midnight", "The War Within", "Dragonflight", "Shadowlands",
    "Battle for Azeroth", "Legion", "Warlords of Draenor",
    "Mists of Pandaria", "Cataclysm", "Wrath of the Lich King",
    "The Burning Crusade", "Classic",
}

-- THE ONE slug implementation. aa/scripts/gatherer/script.lua delegates to
-- this when the module is loaded, so the settings key a tree leaf toggles and
-- the key detection reads can never drift apart. Keys are persisted in the
-- character profile, so this must stay byte-stable: lowercase, every run of
-- non-alphanumerics collapsed to one underscore, no leading or trailing
-- underscore. "Khadgar's Whisker" -> "khadgar_s_whisker".
function M.Slug(name)
    if type(name) ~= "string" then return nil end
    local t = name:lower():gsub("[^a-z0-9]+", "_")
    t = (t:gsub("^_+", ""):gsub("_+$", ""))
    if t == "" then return nil end
    return t
end

-- Zones arrive either as an array (the raw harvest table) or as a comma-joined
-- string (the Lists projection flattens them). Accept both; anything else is
-- an empty list, which lands the species in "Unknown zone" rather than
-- dropping it.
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
        if z and z ~= "" then out[#out + 1] = z end
    end
    return out
end

local function expansionRank(name)
    for i = 1, #M.EXPANSIONS do
        if M.EXPANSIONS[i] == name then return i end
    end
    return #M.EXPANSIONS + 1
end

-- Build the tree.
--
--   entries     map id -> row { name=, expansion=, zones= }, the shape
--               AA.Lists:Entries returns (A MAP KEYED BY ID -- `#entries` is
--               always 0 on it). Ids may be strings in a user-edited profile,
--               so they are tonumber'd.
--   opts.prefix settings-key prefix, "herb_" or "ore_". Required; the species
--               key is prefix .. Slug(name).
--   opts.extraZones  optional map id -> { zoneName, ... }, merged with the
--               row's own zones. The panel resolves uiMap ids to names via
--               C_Map and passes them in -- this module never calls it.
--
-- Returns tree, nLeaves, nSpecies.
function M.Build(entries, opts)
    opts = opts or {}
    local prefix = opts.prefix or ""
    local extraZones = opts.extraZones or {}

    -- 1. group ids by species name
    local species, order = {}, {}
    for id, row in pairs(entries or {}) do
        local nid = tonumber(id)
        local nm = (type(row) == "table") and row.name or nil
        if nid and type(nm) == "string" and nm ~= "" then
            local sp = species[nm]
            if not sp then
                sp = { name = nm, ids = {}, zones = {}, zoneSeen = {}, expansion = nil }
                species[nm] = sp
                order[#order + 1] = nm
            end
            sp.ids[#sp.ids + 1] = nid
            if not sp.expansion and type(row.expansion) == "string" and row.expansion ~= "" then
                sp.expansion = row.expansion
            end
            for _, z in ipairs(M.SplitZones(row.zones)) do
                if not sp.zoneSeen[z] then sp.zoneSeen[z] = true; sp.zones[#sp.zones + 1] = z end
            end
            for _, z in ipairs(extraZones[nid] or extraZones[tostring(nid)] or {}) do
                if type(z) == "string" and z ~= "" and not sp.zoneSeen[z] then
                    sp.zoneSeen[z] = true; sp.zones[#sp.zones + 1] = z
                end
            end
        end
    end

    -- 2. expansion -> zone -> leaf
    local byExp, nLeaves, nSpecies = {}, 0, 0
    for _, nm in ipairs(order) do
        local sp = species[nm]
        local key = M.Slug(nm)
        if key then
            nSpecies = nSpecies + 1
            table.sort(sp.ids)
            local exp = sp.expansion
            if type(exp) ~= "string" or exp == "" then exp = M.UNKNOWN_EXPANSION end
            local zones = sp.zones
            if #zones == 0 then zones = { M.UNKNOWN_ZONE } end
            byExp[exp] = byExp[exp] or {}
            for _, z in ipairs(zones) do
                byExp[exp][z] = byExp[exp][z] or {}
                local bucket = byExp[exp][z]
                bucket[#bucket + 1] = {
                    key     = exp .. "|" .. z .. "|" .. key,
                    text    = nm,
                    species = prefix .. key,
                    ids     = sp.ids,
                }
                nLeaves = nLeaves + 1
            end
        end
    end

    -- 3. sort: expansions newest-first with Unknown last, zones alphabetical
    --    with Unknown last, species alphabetical.
    local expNames = {}
    for e in pairs(byExp) do expNames[#expNames + 1] = e end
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
            local leaves = byExp[exp][z]
            table.sort(leaves, function(a, b) return a.text:lower() < b.text:lower() end)
            zoneNodes[#zoneNodes + 1] = { text = z, children = leaves }
        end
        tree[#tree + 1] = { text = exp, children = zoneNodes }
    end
    return tree, nLeaves, nSpecies
end

-- Depth-first leaf collection, for the panel's leafByKey index.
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

-- Every distinct species key in the tree, so the panel can re-derive all of
-- them from the settings after a click.
function M.SpeciesKeys(tree)
    local seen, out = {}, {}
    for _, leaf in ipairs(M.Leaves(tree)) do
        if leaf.species and not seen[leaf.species] then
            seen[leaf.species] = true
            out[#out + 1] = leaf.species
        end
    end
    table.sort(out)
    return out
end

if AA then AA.GathererNodeTree = M end
return M
