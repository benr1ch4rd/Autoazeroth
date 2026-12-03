-- aa/systems/wq_pack.lua
-- AA.WQPack -- lazy access to the generated World Quest data packs.
--
-- One pack per uiMapId under aa/data/world_quests/, generated offline by
-- tools/wq_pack.py from three sources (the client DB2 extract, a TrinityCore
-- world database, and Wowhead). A session loads only the maps it visits rather
-- than ~6,000 quests to do a dozen. Precedent for the shape: V1's profession
-- library is 2.8 MB lazy-loaded, and the gatherer loads route_<mapId>.lua the
-- same way.
--
-- === WHY :Quest() RETURNING NIL IS THE WHOLE POINT ========================
--
-- Owner decision, 2026-08-10: a quest that is not in the pack is NOT attempted.
-- No proximity guess, no probing, no live learning. The pack's coverage IS the
-- feature's coverage.
--
-- That rule lives here, as a nil return, and nowhere else. Callers must never
-- ask "is this quest known?" separately and must never substitute a fallback --
-- a nil record IS the answer. Exactly one consumer interprets it: the queue
-- admission check in world_quests.lua.
--
-- V1's engine had no such rule and paid for it: its kill handler boosted
-- targeting score for anything within 60 yards of the quest marker and hoped it
-- counted, and its collection handler said so outright -- "GetNodesByType
-- filters by an ID array, which we don't have here". Supplying those IDs is the
-- entire reason the offline pipeline exists.
--
-- === PACK SHAPE ===========================================================
--
--   return {
--     build = 68887, mapId = 2371,
--     q = {
--       [96942] = { i = 289,                              -- questInfoId
--                   o = { { t=0, id=260875, n=1, s="wh",  -- type/target/amount/source
--                           c = {4821.3,-2140.7,118.2,60} } },   -- x,y,z,radius
--                   c = {4805.7,-2171.0,119.5,90} },      -- quest-level fallback
--     },
--   }
--
-- Two properties of that data the consumer must know:
--
--   * An objective legitimately carries NO `c` at all. Owner ruling 2026-08-10,
--     after a review found the quest-level centre being used as a per-objective
--     fallback -- on a quest whose targets sit 1,000 yards apart the third
--     objective inherited the midpoint, a place where nothing is and which is
--     indistinguishable from a correct coordinate. Absent means absent.
--
--   * A `c` whose z is 0 means "no elevation recorded", NOT sea level. About
--     half of all packed centres are z=0 because the client's quest map-pins
--     are a 2D table; 5,563 of 5,564 zero centres were verified to come from
--     genuinely all-zero point sets. Treat z=0 as probe-the-ground.
local Host, AA = ...

-- ABSOLUTE path -- NilName ReadFile is sandboxed to <WoW>/_retail_/ and accepts
-- no relative form on a dev disk install (only a delivered install's decrypted
-- bundle indexes files by the stripped-relative form; see
-- AA.Delivery:Source, aa/core/engine_delivery.lua). Every proven boot load
-- uses this same "/scripts/autoazerothV2/<flavour>/" prefix -- see ROOT in
-- aa/core/bootstrap.lua.
local ROOT = AA.ROOT .. "aa/data/world_quests/"

local WQPack = {
    _maps  = {},    -- uiMapId -> pack table, or false for a cached miss
    _build = nil,
}

-- ---------------------------------------------------------------------------
-- Host:Require re-executes a file's chunk on every call, so the cache below is
-- what stops a 500 KB pack being re-parsed every tick -- not an optimisation,
-- a correctness-of-cost property.
-- ---------------------------------------------------------------------------
function WQPack:ForMap(uiMapId)
    if type(uiMapId) ~= "number" then return nil end

    local hit = self._maps[uiMapId]
    if hit ~= nil then
        if hit == false then return nil end
        return hit
    end

    local path = ROOT .. "wq_" .. tostring(uiMapId) .. ".lua"
    local pack
    local ok = pcall(function() pack = Host:Require(path, AA) end)

    if not ok or type(pack) ~= "table" or type(pack.q) ~= "table" then
        self._maps[uiMapId] = false          -- cache the miss; do not retry every tick
        AA.Log:Debug("WQPack", "no pack for uiMap %s", tostring(uiMapId))
        return nil
    end

    self._maps[uiMapId] = pack
    if self._build == nil then self._build = pack.build end

    AA.Log:Debug("WQPack", "uiMap %s: %d quests (build %s)",
                tostring(uiMapId), self:Count(uiMapId), tostring(pack.build))
    return pack
end

-- nil means SKIP. Do not guess, do not fall back. See the header.
function WQPack:Quest(questId, uiMapId)
    local pack = self:ForMap(uiMapId)
    if not pack then return nil end
    return pack.q[questId]
end

function WQPack:Count(uiMapId)
    local pack = self._maps[uiMapId]
    if type(pack) ~= "table" then return 0 end
    local n = 0
    for _ in pairs(pack.q) do n = n + 1 end
    return n
end

-- What the UI's coverage indicator reads. `liveIds` is the list the client says
-- is active on this map right now; the ratio tells a customer why quests are
-- being skipped, which under the skip-unknown rule is the difference between
-- "the bot is broken" and "the pack needs a refresh".
function WQPack:Coverage(uiMapId, liveIds)
    local total = (type(liveIds) == "table") and #liveIds or 0
    local pack = self:ForMap(uiMapId)
    if not pack then return { inPack = 0, total = total } end
    local hit = 0
    for i = 1, total do
        if pack.q[liveIds[i]] then hit = hit + 1 end
    end
    return { inPack = hit, total = total }
end

function WQPack:Build() return self._build end

-- Drop every cached pack. For the Refresh button and for development; a normal
-- session never needs it.
function WQPack:Reset()
    self._maps = {}
    self._build = nil
end

AA.WQPack = WQPack
return WQPack
