-- aa/systems/gather_nodes.lua
-- AA.GatherNodes -- which game object is a herb or an ore node on a classic
-- flavour. The small shared helper between the Gatherer script
-- (aa/scripts/gatherer/script.lua) and the questing Exploration errands
-- (aa/systems/exploration.lua, "Pick herbs / Mine nodes whilst questing").
--
-- === WHY THIS FILE EXISTS ==================================================
--
-- The rules below were worked out, measured and corrected inside the Gatherer
-- ([CBGATH-4.9], [CBGATH-4.11]) -- but a SCRIPT's file is only executed when
-- that script is loaded, so with Questing running `AA._HerbMinerClassic` does
-- not exist and nothing of the Gatherer's is callable. This is engine code,
-- loaded at boot, holding the part both need:
--
--   Rows     where this flavour's node rows come from. MOVED here from the
--            Gatherer, which now delegates (AA._HerbMinerClassic.rows): one
--            answer to "which rows are this client's nodes".
--   Build    species grouped by NAME over every id (never the data's own
--            byName, which keeps one id per name and for Copper Vein discards
--            1731, the one id measured live).
--   Match    THE IDENTIFICATION RULE, exactly as [CBGATH-4.11] states it:
--              1. the object's entry id against the lists      (exact)
--              2. its name against the same species names,     (fallback, for
--                 longest name first                            an id the list
--                                                               has not got)
--              3. a subtype VETO: a subtype that was READ and is not 3 throws
--                 the match out. Unreadable does not veto. 3 (CHEST) is
--                 shared with barrels and crates, so it can never be the thing
--                 that says "node" -- only the thing that says "not one".
--
-- The Gatherer's own matcher keeps its per-species checkboxes, its retail
-- variants and its settings store, and is unchanged. What is here is the
-- classic core, pure, so tools/test_exploration.lua runs it against the real
-- node lists with no client.
--
-- PURE apart from Rows / Index / Identify, which read AA.Lists and AA.Flavour.
-- No WoW API is called here: the caller reads the object and hands the values
-- in (and hands the subtype in as a function, so it is only read for an object
-- that already matched).
local Host, AA = ...

local GN = {}

-- The gathering-node GameObjectType on classic_beta. MEASURED there and
-- nowhere else (build 69913: Copper Vein 1731, Peacebloom 1618, Silverleaf
-- 1617, Bruiseweed 1622 all read 3). No measurement, no veto: on any other
-- flavour the subtype is not consulted.
GN.SUBTYPE = 3
GN.SUBTYPE_FLAVOUR = "classic_beta"

-- The per-flavour list rows, id -> row. AA.Lists:Entries is preferred (it is
-- the user-editable view, so an edit in the Lists panel reaches every
-- consumer); the raw harvest table is the fallback for a build where Lists is
-- absent. RETURNS A MAP KEYED BY ID -- `#rows` is ALWAYS 0 on it -- and the
-- number of rows, counted. nil, 0 when there are none.
function GN.Rows(listKey, harvestKey)
    local rows
    pcall(function()
        if AA.Lists and AA.Lists.Entries then rows = AA.Lists:Entries(listKey) end
    end)
    local n = 0
    if type(rows) == "table" then for _ in pairs(rows) do n = n + 1 end end
    if n > 0 then return rows, n end
    pcall(function()
        local t = AA[harvestKey]
        if type(t) == "table" and type(t.info) == "table" then rows = t.info end
    end)
    n = 0
    if type(rows) == "table" then for _ in pairs(rows) do n = n + 1 end end
    if n > 0 then return rows, n end
    return nil, 0
end

-- A row's skill requirement, when the data actually has one. 43 of the 54
-- classic rows read skillLevel = 1, Small Thorium Vein included
-- ([CBGATH-4.11]) -- that is "not recorded", not "needs 1" -- so 1 or less is
-- nil: UNKNOWN. The other 11 carry a real number (Arthas' Tears 220).
local function skillReq(row)
    local v = type(row) == "table" and tonumber(row.skillLevel) or nil
    if v and v > 1 then return v end
    return nil
end

local function add(index, rows, kind)
    if type(rows) ~= "table" then return end
    for id, row in pairs(rows) do
        -- Ids are strings in a user-edited Lists profile.
        local nid = tonumber(id)
        local nm = type(row) == "table" and row.name or nil
        if nid and type(nm) == "string" and nm ~= "" then
            local req = skillReq(row)
            index.byId[nid] = { kind = kind, name = nm, skill = req }
            index.count = index.count + 1
            local key = kind .. "|" .. nm:lower()
            local sp = index._species[key]
            if not sp then
                sp = { lower = nm:lower(), kind = kind, name = nm, skill = req }
                index._species[key] = sp
                index.names[#index.names + 1] = sp
            elseif req and (not sp.skill or req < sp.skill) then
                sp.skill = req
            end
        end
    end
end

-- Build the index from the two row maps (either may be nil).
--   index.byId[id]  = { kind = "herb" | "ore", name, skill }
--   index.names     = { { lower, kind, name, skill }, ... }  LONGEST NAME FIRST
--   index.count     = ids indexed
-- Longest first so a nested name resolves to the most specific species: "Rich
-- Thorium Vein" is a substring of "Ooze Covered Rich Thorium Vein".
function GN.Build(herbRows, oreRows)
    local index = { byId = {}, names = {}, count = 0, _species = {} }
    add(index, herbRows, "herb")
    add(index, oreRows, "ore")
    table.sort(index.names, function(a, b)
        if #a.lower ~= #b.lower then return #a.lower > #b.lower end
        if a.lower ~= b.lower then return a.lower < b.lower end
        return a.kind < b.kind
    end)
    return index
end

-- Is the object with this entry id / name a node? Returns kind, species name,
-- skill requirement (nil = unknown) -- or nil.
-- `subtype` is the object's GameObjectType when the caller read one and wants
-- the veto applied; nil (unread, unreadable, or another flavour) does not
-- veto.
function GN.Match(index, id, name, subtype)
    if type(index) ~= "table" then return nil end
    local hit
    local nid = tonumber(id)
    if nid and index.byId[nid] then
        hit = index.byId[nid]
    elseif type(name) == "string" and name ~= "" then
        local lower = name:lower()
        for i = 1, #index.names do
            local sp = index.names[i]
            if lower:find(sp.lower, 1, true) then hit = sp; break end
        end
    end
    if not hit then return nil end
    if type(subtype) == "number" and subtype ~= GN.SUBTYPE then return nil end
    return hit.kind, hit.name, hit.skill
end

-- The live index, built once the lists have rows. NOT CACHED WHILE EMPTY: the
-- lists are engine data and may not be populated when this is first asked, so
-- a "no rows" answer is asked again. nil until there is something to index.
function GN:Index()
    if self._index then return self._index end
    local herbRows = GN.Rows("herb_nodes", "HerbNodes")
    local oreRows = GN.Rows("mining_veins", "MiningNodes")
    local index = GN.Build(herbRows, oreRows)
    if index.count == 0 then return nil end
    self._index = index
    return index
end

-- Forget the built index (the Lists panel changed a row).
function GN:Reset() self._index = nil end

-- Identify one live object. `subtypeOf` is a function that reads its
-- GameObjectType (or nil); it is only called for an object that already
-- matched by id or name, and only on the flavour the subtype was measured on.
-- Returns kind, species name, skill requirement -- or nil. A second return of
-- "nolists" (with a nil first) says the lists are not there to ask.
function GN:Identify(id, name, subtypeOf)
    local index = self:Index()
    if not index then return nil, "nolists" end
    local kind, species, skill = GN.Match(index, id, name, nil)
    if not kind then return nil end
    if subtypeOf then
        local flavour
        pcall(function() flavour = AA.Flavour and AA.Flavour.Get and AA.Flavour:Get() end)
        if flavour == GN.SUBTYPE_FLAVOUR then
            local okS, sub = pcall(subtypeOf)
            if okS and type(sub) == "number" and sub ~= GN.SUBTYPE then return nil end
        end
    end
    return kind, species, skill
end

AA.GatherNodes = GN
return GN
