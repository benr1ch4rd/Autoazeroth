-- aa/systems/areatrigger_pack.lua
-- AA.AreaTriggers -- lazy access to the per-instance area-trigger catalogs.
--
-- One file per instance MAP id under aa/data/areatriggers/, generated offline
-- by tools/gen_areatrigger_list.py --split-dir. A session loads the ONE
-- instance the player is standing in, never the other 118.
--
-- === WHY THIS IS LAZY AND NOT A req() PER FILE ============================
--
-- The full catalog is 8,386 rows across 119 instance maps, ~2.4 MB of Lua.
-- MD/07-navigation/nav.md [NAV-16.4] is a written regret about doing exactly
-- the other thing: the arena pre-bake grids were req()'d at boot, so "every
-- customer login now parses ~2.9 MB of Lua it did not before" -- paid by every
-- customer, on every login, whether or not they ever entered an arena. This
-- data has the same shape (large, per-map, needed in one place at a time) and
-- deliberately does not repeat that.
--
-- WHAT IS PAID AT BOOT: aa/data/areatriggers/index.lua only, ~14 KB. It says
-- which maps have a catalog, how many rows each holds, and which journal tier
-- it came from. Everything else is read on demand and cached.
--
-- Precedent for the shape: aa/systems/wq_pack.lua (one World Quest pack per
-- uiMapId, same lazy Host:Require + cache-the-miss), and the gatherer's
-- route_<mapId>.lua loads.
--
-- === WHAT A MISSING FILE MEANS ===========================================
--
-- "No data for this instance", never an error. The index is generated from the
-- same sweep as the files, so a gap means a genuinely uncatalogued instance --
-- a brand-new dungeon whose Dungeon Journal has not shipped, a raid with no
-- ability sections, or a customer install that predates the pack. Every one of
-- those is a legitimate "we do not know", and the honest answer is nil.
--
-- NIL IS NOT "SAFE". A caller must not read a nil row, or a nil catalog, as
-- evidence that an ability is harmless -- same rule the generated data itself
-- carries for an absent `mechanic`. It means UNDETERMINED.
--
-- === KEY TYPES ===========================================================
--
-- Rows are emitted with NUMERIC spell-id keys. A saved JSON profile round-trips
-- its keys as STRINGS, which is why aa/data/lists_generated.lua's fill() checks
-- both target[id] and target[tostring(id)]. :Row() does the same, so a caller
-- holding an id that came back through a profile still resolves.
--
-- This module reads NO WoW API. It is pure data access -- the caller supplies
-- the map id (GetInstanceInfo's 8th return) and owns whatever taint discipline
-- that read needs.
local Host, AA = ...

-- ABSOLUTE path -- NilName ReadFile is sandboxed to <WoW>/_retail_/ and accepts
-- no relative form on a dev disk install (only a delivered install's decrypted
-- bundle indexes files by the stripped-relative form; see
-- AA.Delivery:Source, aa/core/engine_delivery.lua). Every proven boot load
-- uses this same "/scripts/autoazerothV2/<flavour>/" prefix -- see ROOT in
-- aa/core/bootstrap.lua.
local ROOT = AA.ROOT .. "aa/data/areatriggers/"

local AreaTriggers = {
    _maps = {},     -- mapId -> catalog table, or false for a cached miss
}

-- ---------------------------------------------------------------------------
-- Host:Require re-executes a file's chunk on every call, so the cache below is
-- what stops a 78 KB instance file being re-parsed on every query -- not an
-- optimisation, a correctness-of-cost property. Same reasoning as wq_pack.lua.
--
-- A miss is cached as `false` so a map with no catalog is not retried (and not
-- re-logged) on every tick the consumer asks.
-- ---------------------------------------------------------------------------
function AreaTriggers:LoadForMap(mapId)
    mapId = tonumber(mapId)
    if not mapId then return nil end

    local hit = self._maps[mapId]
    if hit ~= nil then
        if hit == false then return nil end
        return hit
    end

    local path = ROOT .. tostring(mapId) .. ".lua"
    local cat
    local ok = pcall(function() cat = Host:Require(path, AA) end)

    -- The file assigns AA.AreaTriggerCatalogByMap[mapId] as well as returning
    -- the table, so fall back to the global if the return value did not come
    -- through -- that is the shape the arena_nav data files use, and it costs
    -- nothing to accept both.
    if (not ok or type(cat) ~= "table") and type(AA.AreaTriggerCatalogByMap) == "table" then
        cat = AA.AreaTriggerCatalogByMap[mapId]
    end

    if type(cat) ~= "table" then
        self._maps[mapId] = false
        if AA.Log then
            AA.Log:Debug("AreaTriggers", "no catalog for map %s", tostring(mapId))
        end
        return nil
    end

    self._maps[mapId] = cat
    if AA.Log then
        local e = self:IndexEntry(mapId)
        AA.Log:Debug("AreaTriggers", "map %s: %d rows (%s)",
                    tostring(mapId), self:Count(mapId),
                    e and e.instance or "unindexed")
    end
    return cat
end

-- nil means WE HAVE NO ROW, not "this spell is harmless". See the header.
function AreaTriggers:Row(mapId, spellId)
    local cat = self:LoadForMap(mapId)
    if not cat then return nil end
    local n = tonumber(spellId)
    local row = (n and cat[n]) or cat[tostring(spellId)]
    return (type(row) == "table") and row or nil
end

function AreaTriggers:Count(mapId)
    local cat = self._maps[tonumber(mapId) or -1]
    if type(cat) ~= "table" then return 0 end
    local n = 0
    for _ in pairs(cat) do n = n + 1 end
    return n
end

-- === INDEX ===============================================================
--
-- The index is the boot-time half: what coverage EXISTS, without reading a
-- single instance file. Answers "is this dungeon catalogued at all?" for a
-- coverage indicator, and lets a consumer decide whether a load is worth it.

function AreaTriggers:IndexEntry(mapId)
    local idx = AA.AreaTriggerIndex
    if type(idx) ~= "table" then return nil end
    local e = idx[tonumber(mapId) or -1]
    return (type(e) == "table") and e or nil
end

-- True when a catalog exists for this map WITHOUT loading it.
function AreaTriggers:HasData(mapId)
    return self:IndexEntry(mapId) ~= nil
end

-- Row count from the index -- the on-disk figure, available before any load.
function AreaTriggers:IndexedRows(mapId)
    local e = self:IndexEntry(mapId)
    return e and e.rows or 0
end

function AreaTriggers:Meta()
    return AA.AreaTriggerIndexMeta
end

-- Drop every cached catalog. For development and for a data refresh; a normal
-- session never needs it.
function AreaTriggers:Reset()
    self._maps = {}
end

AA.AreaTriggers = AreaTriggers
return AreaTriggers
