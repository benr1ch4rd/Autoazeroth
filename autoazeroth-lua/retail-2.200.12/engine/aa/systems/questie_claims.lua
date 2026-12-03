-- aa/systems/questie_claims.lua -- AA.ItemVendorClaims, AA.QuestClaims,
-- AA.NpcSpawnClaims, AA.ObjectSpawnClaims
--
-- QuestieDB 1.0.11 AS CLAIMS (owner approved 2026-11-07, CBAPI-23 in
-- MD/classic_beta/client-api.md). Nothing here was read from the game's files
-- and nothing is confirmed in game. classic_beta ONLY; on any other flavour
-- every Get answers nil and no data file is touched.
--
-- LAZY: the data files total about 3 MB, so none is loaded at engine start.
-- Each is loaded by Host:Require on the FIRST Get that needs it, once. A file
-- that fails to load leaves Get answering nil (a nil is a question, not "no").
--
-- NO HEIGHT: no record carries z. Ask AANav for the ground height.
-- NO CONSUMERS YET: vendor-trip, quest and spawn logic do not read these.
-- Runs offline: tools/test_questie_claims.lua.
local Host, AA = ...

local FLAVOUR = "classic_beta"

local function wanted()
    local F = AA.Flavour
    local flavour = F and F.Get and F:Get() or nil
    return flavour == FLAVOUR
end

-- Load rel (under aa/data/classic_beta/) once; returns the global it defines.
local function loadOnce(self, rel, global)
    if self._loaded[rel] ~= nil then return AA[global] end
    self._loaded[rel] = false
    if not wanted() then return nil end
    local path = (AA.ROOT or "") .. "aa/data/" .. FLAVOUR .. "/" .. rel
    local ok = pcall(function() return Host:Require(path, AA) end)
    if ok and type(AA[global]) == "table" then self._loaded[rel] = true end
    return AA[global]
end

local function newModule(name)
    local M = { name = name, _loaded = {} }
    AA[name] = M
    return M
end

-- ----------------------------------------------------------- item vendors
-- AA.ItemVendorClaims:Sellers(itemId) -> { npcId, ... } , itemName   or nil
local IV = newModule("ItemVendorClaims")
function IV:Sellers(itemId)
    local D = loadOnce(self, "item_vendor_claims.lua", "ItemVendorClaimsData")
    local row = D and D.items and D.items[tonumber(itemId)]
    if not row then return nil end
    local out = {}
    for i = 2, #row do out[#out + 1] = row[i] end
    return out, row[1]
end

-- ----------------------------------------------------------------- quests
-- AA.QuestClaims:Get(questId) -> the raw record (keys as the data header
-- lists them: n, l, m, r, sn, fn, ...) or nil. Read only.
local QC = newModule("QuestClaims")
function QC:Get(questId)
    local D = loadOnce(self, "quest_claims.lua", "QuestClaimsData")
    return D and D.quests and D.quests[tonumber(questId)] or nil
end

-- ------------------------------------------------------------ NPC spawns
-- AA.NpcSpawnClaims:Get(npcId) -> list of records, one per continent file the
-- NPC appears in: { n, lo, hi, rank, flags, faction, map, pts = {x1,y1,x2,y2,..},
-- sub }. Points are world yards, no z. nil when QuestieDB has no spawn.
local NS = newModule("NpcSpawnClaims")
local NPC_FILES = {
    { "npc_spawn_claims_c0.lua", "NpcSpawnClaims_c0" },
    { "npc_spawn_claims_c1.lua", "NpcSpawnClaims_c1" },
    { "npc_spawn_claims_cx.lua", "NpcSpawnClaims_cx" },
}
function NS:Get(npcId)
    local id = tonumber(npcId)
    if not id then return nil end
    local out
    for i = 1, #NPC_FILES do
        local D = loadOnce(self, NPC_FILES[i][1], NPC_FILES[i][2])
        local r = D and D.spawns and D.spawns[id]
        if r then
            out = out or {}
            out[#out + 1] = { n = r[1], lo = r[2], hi = r[3], rank = r[4], flags = r[5],
                faction = r[6], map = r[7], pts = r[8], sub = r[9] }
        end
    end
    return out
end

-- AA.NpcSpawnClaims:AllOnMap(map) -> { {n, lo, hi, faction, flags, pts}, ... } for every
-- creature the claims put on continent `map` (loads every continent file once; the
-- caller indexes it). Used for camp detection (SpawnHunt.NearCamp).
function NS:AllOnMap(map)
    local out = {}
    for i = 1, #NPC_FILES do
        local D = loadOnce(self, NPC_FILES[i][1], NPC_FILES[i][2])
        for _, r in pairs(D and D.spawns or {}) do
            if type(r) == "table" and r[7] == map and type(r[8]) == "table" then
                out[#out + 1] = { n = r[1], lo = r[2], hi = r[3], rank = r[4], flags = r[5], faction = r[6], pts = r[8] }
            end
        end
    end
    return out
end

-- AA.NpcSpawnClaims:IdsByName(name) -> list of npc ids whose claimed name is
-- exactly `name` (case-insensitive), or nil. The index is built on first use
-- from every continent file.
function NS:IdsByName(name)
    if type(name) ~= "string" or name == "" then return nil end
    if not self._byName then
        local idx = {}
        for i = 1, #NPC_FILES do
            local D = loadOnce(self, NPC_FILES[i][1], NPC_FILES[i][2])
            for id, r in pairs(D and D.spawns or {}) do
                local n = type(r) == "table" and type(r[1]) == "string" and r[1]:lower()
                if n then
                    local l = idx[n]
                    if not l then l = {}; idx[n] = l end
                    l[#l + 1] = id
                end
            end
        end
        for _, l in pairs(idx) do table.sort(l) end
        self._byName = idx
    end
    return self._byName[name:lower()]
end

-- --------------------------------------------------------- object spawns
-- AA.ObjectSpawnClaims:Get(objectId) -> { n, map, pts = {x1,y1,..} } or nil.
local OS = newModule("ObjectSpawnClaims")
function OS:Get(objectId)
    local D = loadOnce(self, "object_spawn_claims.lua", "ObjectSpawnClaimsData")
    local r = D and D.spawns and D.spawns[tonumber(objectId)]
    if not r then return nil end
    return { n = r[1], map = r[2], pts = r[3] }
end

-- AA.ObjectSpawnClaims:IdsByName(name) -> list of object ids whose claimed name
-- is exactly `name` (case-insensitive), or nil. Built on first use (2026-11-10),
-- the same shape as AA.NpcSpawnClaims:IdsByName.
function OS:IdsByName(name)
    if type(name) ~= "string" or name == "" then return nil end
    if not self._byName then
        local D = loadOnce(self, "object_spawn_claims.lua", "ObjectSpawnClaimsData")
        local idx = {}
        for id, r in pairs(D and D.spawns or {}) do
            local n = type(r) == "table" and type(r[1]) == "string" and r[1]:lower()
            if n then
                local l = idx[n]
                if not l then l = {}; idx[n] = l end
                l[#l + 1] = id
            end
        end
        for _, l in pairs(idx) do table.sort(l) end
        self._byName = idx
    end
    return self._byName[name:lower()]
end

return IV
