-- aa/systems/eznav.lua
-- Live Detour mmtile navmesh reader + async A* + funnel smoothing + corridor
-- replanning + navmesh raycast. Vendored from a working standalone build
-- (EZNavSafe.lua, owner desktop) that read tiles through a different loader's
-- Nn.ReadFile. ALL algorithms below (tile parsing, GeneratePath, SnapToMesh,
-- PlanLanding, Raycast/RaycastBodyWidth, Funnel, Corridor, PreWarmTiles) are
-- preserved unchanged -- only the environment bindings were adapted to V2:
--
--   1. Module signature: `local Nn, _, EZ = ...` -> V2's `local Host, AA = ...`.
--      Nav is published as AA.EZNav (source used EZ.Nav / Nn.EZ.Nav).
--   2. File reads: `Nn.ReadFile(path)` -> local readFile(path), which calls
--      AA.Platform.File.Read (the nilname adapter's ReadFile, see
--      adapters/nilname/payload.lua:546-554) inside a pcall.
--   3. Tile location: the source read mmaps/retail/<id>.mmap and
--      mmaps/retail/<id>_<tx>_<ty>.mmtile. V2's tiles are FLAT files in an
--      "Arena Maps" folder beside the engine, and the exact ReadFile root is
--      unknown, so LoadMapHeader/LoadTile try a PREFIX LIST (below) and cache
--      the winning prefix after the first success.
--   4. Three environment bugs/leftovers fixed: an unrelated addon's
--      `GWB:Debug` call (A* iteration-cap fallback) now goes through this
--      module's dbgPrint; `debugprofilerstop` (a typo -- no such API) is now
--      tried as the real `debugprofilestop`, falling back to
--      GetTimePreciseSec then GetTime; and the map id used by GeneratePath now
--      prefers AA.GetMapID() (aa/core/compat.lua), falling back to the source's
--      original GetInstanceInfo() 8th-return read.
--
-- Everything else -- bit/coroutine/CreateFrame/TraceLine/GetTime/math/string/
-- table usage, the OnUpdate ticker that resumes the async search coroutine,
-- the funnel math, the A* costing, the corridor replan -- is the source
-- algorithm, untouched.
local Host, AA = ...

AA.EZNav = AA.EZNav or {}
local Nav = AA.EZNav

local floor = math.floor
local abs = math.abs
local sqrt = math.sqrt
local insert = table.insert
local remove = table.remove
local unpack = unpack or table.unpack

local loadedTiles = {}
local tileUsage = {}
local loadedTileCount = 0
local MAX_CACHED_TILES = 16 -- Max 4x4 grid of tiles to keep memory low
local lastPathGenTime = 0
local mapHeaders = {}
local useBigEndian = false

-- Pre-warm state tracking (for Nav.PreWarmTiles)
local preWarmCenter = {tx = 0, ty = 0}
local preWarmMapId = 0


-- === File read shim (env binding #2) =====================================
-- AA.Platform.File.Read is the nilname adapter's ReadFile (nil-tolerant: some
-- hosts may not populate AA.Platform.File at all, hence the guard below).
local function readFile(path)
    if not (AA.Platform and AA.Platform.File and AA.Platform.File.Read) then
        return nil
    end
    local ok, data = pcall(AA.Platform.File.Read, path)
    if ok then return data end
    return nil
end

-- === Tile path prefix list (env binding #3) ===============================
-- The tiles live in a flat "Arena Maps" folder beside the engine, named
-- <id4>_<tx2>_<ty2>.mmtile and <id4>.mmap, but the exact ReadFile root the
-- host resolves against is unknown -- try each prefix and cache the first
-- one that returns data.
--
-- THE BOT ROOT IS NOW PER FLAVOUR, so the first candidate is derived from
-- AA.ROOT rather than spelled out -- the old literal below pointed at the
-- shared directory that retail and Classic were fighting over. The literals are
-- kept AFTER it as the fallbacks they always were: this list exists precisely
-- because the host's ReadFile root is not known, and an install that still has
-- its maps in the flat folder should keep finding them.
local TILE_PREFIXES = {
    AA.ROOT:sub(2) .. "Arena Maps/",      -- drop the leading "/" -- see above
    "Arena Maps/",
    "Arena Maps\\",
    "autoazerothV2/Arena Maps/",
    "autoazerothV2\\Arena Maps\\",
    "scripts/autoazerothV2/Arena Maps/",
    "scripts\\autoazerothV2\\Arena Maps\\",
}

local winningPrefix = nil

-- Read `filename` (no directory) trying the cached winning prefix first,
-- then the full prefix list until one returns data. Caches the winner.
local function readWithPrefix(filename)
    if winningPrefix then
        local data = readFile(winningPrefix .. filename)
        if data then return data end
    end
    for _, prefix in ipairs(TILE_PREFIXES) do
        if prefix ~= winningPrefix then
            local data = readFile(prefix .. filename)
            if data then
                winningPrefix = prefix
                return data
            end
        end
    end
    return nil
end

-- === High-precision timer (env binding #4: debugprofilerstop typo) =======
local function getHighPrecTime()
    if debugprofilestop then
        return debugprofilestop()
    elseif GetTimePreciseSec then
        return GetTimePreciseSec() * 1000
    else
        return GetTime() * 1000
    end
end

local searchStartTime = 0
local function checkYield()
    if coroutine.running() and getHighPrecTime() - searchStartTime > 8.0 then
        coroutine.yield()
        searchStartTime = getHighPrecTime()
    end
end

-- === DEFERRED COLD-TILE LOADING ==========================================
--
-- Decoding a tile parses every polygon and then STITCHES cross-tile neighbours,
-- which is O(polys x edges) against each of the four adjacent tiles. That work
-- is written to be driven inside a coroutine: checkYield() (below) yields every
-- 8 ms, but ONLY `if coroutine.running()`. On a synchronous caller it is a
-- no-op, so the whole decode+stitch runs to completion inline.
--
-- MEASURED live in an arena, map 2563, 2026-08-22: a single cold
--     SnapToMesh(id, px, py, pz, 2)
-- from ArenaNav:IsAvailable() took 192.2 ms and was then killed by the client
-- watchdog -- "eznav.lua:452: script ran too long". Warm, the same call is
-- 3.8 ms. IsAvailable is called every tick by bot_move and steering, so this
-- was both the arena frame hitching AND (via the throw) the reason arena
-- movement was refused 1,515 times in one session.
--
-- So: a synchronous caller never decodes. It asks for the tile, gets nil this
-- frame, and the tile is queued for the pump below, which does the work inside
-- a coroutine where checkYield can actually yield. Every synchronous consumer
-- already handles a nil tile (SnapToMesh:891, GetClosestPolygon:537,
-- Raycast:600), because a tile can legitimately be absent from the mmap.
--
-- Callers that are ALREADY in a coroutine -- GeneratePath, and the pump itself
-- -- are unaffected and still load inline, which is where the cost belongs.
local pendingTiles = {}
local pendingCount = 0
local missingTiles = {}   -- keys the file read proved absent; do not re-queue
local warmCo = nil
local warmStats = { queued = 0, loaded = 0, deferred = 0, missing = 0 }

--- Queue a cold tile for background loading. Cheap and idempotent.
---
--- DELIBERATELY NOT GATED ON Nav.HasTile. MEASURED 2026-08-22, map 2563:
---     HasTile(2563, 32, 24)              -> false
---     LoadTile(2563, 32, 24) [coroutine] -> a real tile, 8 yielded steps
--- and HasTile claims that whole map has only 68 tiles. Its header-bitmask
--- indexing does not agree with the filenames these mmaps actually ship, so it
--- reports "no tile" for tiles that load fine. (Nav.PreWarmTiles gates on it,
--- which is why pre-warming has silently warmed nothing.) Left unfixed here on
--- purpose -- the mask layout is exactly the kind of thing that has already been
--- got wrong once in this file's history (the tile-index X/Y swap, 49929aa), and
--- guessing at it to fix a movement bug would be trading one silent wrong answer
--- for another.
---
--- So the FILE READ is the authority on whether a tile exists: queue it, try it,
--- and remember the ones that genuinely are not there so a missing tile is
--- attempted once rather than every tick.
function Nav.RequestTile(mapId, tx, ty)
    local key = Nav.GetTileKey(mapId, tx, ty)
    if loadedTiles[key] or pendingTiles[key] or missingTiles[key] then return end
    pendingTiles[key] = { mapId = mapId, tx = tx, ty = ty }
    pendingCount = pendingCount + 1
    warmStats.queued = warmStats.queued + 1
end

function Nav.IsTileResident(mapId, tx, ty)
    return loadedTiles[Nav.GetTileKey(mapId, tx, ty)] ~= nil
end

--- Is the tile covering this world position decoded and resident right now?
--- Lets a caller tell "no mesh here" apart from "not loaded yet" -- the two
--- answers look identical from a nil snap and mean opposite things.
function Nav.IsPositionTileResident(mapId, x, y)
    if not mapId then return false end
    local ts = Nav.Config.TileSize
    return Nav.IsTileResident(mapId, floor(32 - x / ts), floor(32 - y / ts))
end

--- Queue the 3x3 tile neighbourhood around a world position.
--- Cheap: HasTile is a bit test against the cached 512-byte header mask, and
--- RequestTile is idempotent, so this is safe to call every tick. Warming the
--- ring rather than only the tile underfoot means crossing a tile boundary
--- mid-fight does not cost a cold miss at the moment movement is needed.
function Nav.RequestTilesAround(mapId, x, y)
    if not mapId then return end
    local ts = Nav.Config.TileSize
    local ctx, cty = floor(32 - x / ts), floor(32 - y / ts)
    for dx = -1, 1 do
        for dy = -1, 1 do
            Nav.RequestTile(mapId, ctx + dx, cty + dy)
        end
    end
end

function Nav.WarmStats() return warmStats, pendingCount end

--- Drive queued tile loads inside a coroutine, for at most `budgetMs` of this
--- frame. Safe to call every tick; returns true while work remains.
---
--- The coroutine is what makes checkYield() real: `searchStartTime` is reset on
--- every resume so the 8 ms budget is measured from THIS frame, not from
--- whenever the last search happened to start.
function Nav.PumpWarm(budgetMs)
    if pendingCount == 0 and not warmCo then return false end

    if not warmCo or coroutine.status(warmCo) == "dead" then
        warmCo = coroutine.create(function()
            while true do
                local key, req = next(pendingTiles)
                if not key then break end
                pendingTiles[key] = nil
                pendingCount = pendingCount - 1
                -- Inside the coroutine, so this decodes and yields properly.
                if Nav.LoadTile(req.mapId, req.tx, req.ty) then
                    warmStats.loaded = warmStats.loaded + 1
                else
                    -- The read is the authority: this tile is genuinely absent.
                    missingTiles[key] = true
                    warmStats.missing = warmStats.missing + 1
                end
                checkYield()
            end
        end)
    end

    searchStartTime = getHighPrecTime() - (8.0 - (tonumber(budgetMs) or 8.0))
    local ok, err = coroutine.resume(warmCo)
    if not ok and AA and AA.Log then
        AA.Log:Debug("EZNav", "warm pump error: %s", tostring(err))
    end
    return pendingCount > 0
end

local ENABLE_DEBUG_PRINTS = false

-- Routes through AA.Log:Debug when available (module label "EZNav"), else the
-- raw print the source used. Still gated by ENABLE_DEBUG_PRINTS / the various
-- Nav.Config.Debug call sites, unchanged from the source.
local function dbgPrint(...)
    if not ENABLE_DEBUG_PRINTS then return end
    if AA.Log then
        local n = select('#', ...)
        local parts = {}
        for i = 1, n do
            parts[i] = tostring((select(i, ...)))
        end
        AA.Log:Debug("EZNav", table.concat(parts, " "))
    else
        -- print on purpose: only reached when AA.Log is not loaded.
        print(...)
    end
end

-- Binary Helpers (Endian-Aware)
local function readUInt32(str, pos)
    local b1, b2, b3, b4 = string.byte(str, pos, pos + 3)
    if not b1 then return 0 end
    if useBigEndian then
        return b4 + b3 * 256 + b2 * 65536 + b1 * 16777216
    end
    return b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
end

local function readInt32(str, pos)
    local val = readUInt32(str, pos)
    return (val >= 2147483648) and val - 4294967296 or val
end

local function readUInt16(str, pos)
    local b1, b2 = string.byte(str, pos, pos + 1)
    if not b1 then return 0 end
    if useBigEndian then
        return b2 + b1 * 256
    end
    return b1 + b2 * 256
end

-- Config
Nav.Config = {
    TileSize = 533.33333,
    SearchBudget = 15.0, -- Increased from 8.0 to 15.0 for faster path generation
    MaxIterationsPerFrame = 500, -- Increased from 200 to allow faster burst searches
    Debug = true,
    -- Synchronous callers queue cold tiles instead of decoding them inline.
    -- Set false ONLY to reproduce the pre-2026-08-22 stall behaviour.
    DeferColdLoads = true,
}

local function readFloat(str, pos)
    local b1, b2, b3, b4 = string.byte(str, pos, pos + 3)
    if not b1 then return 0 end
    local n
    if useBigEndian then
        n = b4 + b3 * 256 + b2 * 65536 + b1 * 16777216
    else
        n = b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
    end
    if n == 0 then return 0 end
    local s = (n >= 2147483648) and -1 or 1
    local e = floor((n % 2147483648) / 8388608)
    local m = n % 8388608
    if e == 0 then return s * math.ldexp(m, -149) end
    if e == 255 then return m == 0 and s * (1/0) or (0/0) end
    return s * math.ldexp(m + 8388608, e - 150)
end

-- ============================================
-- Map & Tile Loading
-- ============================================

function Nav.GetTileKey(mapId, tx, ty)
    return string.format("%d_%d_%d", mapId, tx, ty)
end

function Nav.LoadMapHeader(mapId)
    if mapHeaders[mapId] then return mapHeaders[mapId] end

    local name = string.format("%04d.mmap", mapId)
    local data = readWithPrefix(name)

    if not data then
        dbgPrint("|cffff0000[EZNav]|r Map header not found.")
        return nil
    end

    -- Parse bitmask (512 bytes starting at offset 8)
    local mask = {}
    for i = 1, 512 do
        mask[i] = string.byte(data, 8 + i) or 0
    end

    mapHeaders[mapId] = mask
    return mask
end

function Nav.HasTile(mapId, tx, ty)
    local mask = Nav.LoadMapHeader(mapId)
    if not mask then return false end

    -- Swap tx/ty for this specific mmap set
    local idx = tx * 64 + ty
    local byteIdx = floor(idx / 8) + 1
    local bitIdx = idx % 8

    local byte = mask[byteIdx]
    if not byte then return false end

    return bit.band(byte, bit.lshift(1, bitIdx)) ~= 0
end

function Nav.LoadTile(mapId, tx, ty)
    local key = Nav.GetTileKey(mapId, tx, ty)
    if loadedTiles[key] then
        tileUsage[key] = GetTime()
        return loadedTiles[key]
    end

    -- A SYNCHRONOUS CALLER NEVER DECODES. See "DEFERRED COLD-TILE LOADING"
    -- above: the decode+stitch below cannot yield outside a coroutine, so
    -- inline it is a ~190 ms stall that the client watchdog kills outright.
    -- Queue it and answer nil; every synchronous consumer already treats a nil
    -- tile as "no mesh here this frame" (SnapToMesh, GetClosestPolygon,
    -- Raycast), which is the honest answer while the tile is not loaded.
    if not coroutine.running() and Nav.Config.DeferColdLoads ~= false then
        warmStats.deferred = warmStats.deferred + 1
        Nav.RequestTile(mapId, tx, ty)
        return nil
    end

    if loadedTileCount >= MAX_CACHED_TILES then
        local oldestKey = nil
        local oldestTime = 99999999999
        for k, t in pairs(tileUsage) do
            if t < oldestTime then
                oldestTime = t
                oldestKey = k
            end
        end
        if oldestKey then
            local oldTile = loadedTiles[oldestKey]
            if oldTile then
                -- Clean up reverse cross-tile links from adjacent loaded tiles
                for _, adjTile in pairs(loadedTiles) do
                    if adjTile ~= oldTile then
                        for i = 0, adjTile.header.polyCount - 1 do
                            local p = adjTile.polys[i]
                            if p.crossTileLinks then
                                for j = #p.crossTileLinks, 1, -1 do
                                    if p.crossTileLinks[j].tile == oldTile then
                                        table.remove(p.crossTileLinks, j)
                                    end
                                end
                            end
                        end
                    end
                end

                -- Break internal references
                for i = 0, oldTile.header.polyCount - 1 do
                    local p = oldTile.polys[i]
                    p.tile = nil
                    p.crossTileLinks = nil
                    p.neighs = nil
                    p.verts = nil
                end
                oldTile.polys = nil
                oldTile.verts = nil
                oldTile.header = nil
            end

            loadedTiles[oldestKey] = nil
            tileUsage[oldestKey] = nil
            loadedTileCount = loadedTileCount - 1
            if Nav.Config.Debug then dbgPrint("[EZNav] Evicted old tile: " .. oldestKey) end
        end
    end

    local name = string.format("%04d_%02d_%02d.mmtile", mapId, tx, ty)
    local data = readWithPrefix(name)

    -- Fallback: Try swapped coordinates Map_TileY_TileX
    if not data then
        local altName = string.format("%04d_%02d_%02d.mmtile", mapId, ty, tx)
        data = readWithPrefix(altName)
    end

    if not data then
        -- Don't spam chat; it's completely normal for adjacent tiles to not exist on map edges
        return nil
    end

    -- Detection Endianness from Magic (1-4)
    local magic = string.sub(data, 1, 4)
    useBigEndian = false

    -- Parse Header (VAND-specific definitive offsets)
    local h = {}
    h.polyCount = readInt32(data, 45)
    h.vertCount = readInt32(data, 49)
    h.maxLinkCount = readInt32(data, 53)

    -- dtMeshHeader bounds from DetourNavMesh.h (verified struct layout)
    -- dtMeshHeader field order at VAND data offset 21:
    -- [21] magic(4) version(4) x(4) y(4) layer(4) userId(4) polyCount(4) vertCount(4)
    -- [57] maxLinkCount(4) detailMeshCount(4) detailVertCount(4) detailTriCount(4)
    -- [73] bvNodeCount(4) offMeshConCount(4) offMeshBase(4)
    -- [85] walkableHeight(4) walkableRadius(4) walkableClimb(4)
    -- [97] bmin[0](4) bmin[1](4) bmin[2](4)  <- X, Y_height, Z in Detour space
    -- [109] bmax[0](4) bmax[1](4) bmax[2](4)
    -- Detour Y = WoW Z (height), Detour Z = WoW Y (N/S)
    -- So: bmin[0]=WoW_X(off97), bmin[1]=WoW_Z_height(off101), bmin[2]=WoW_Y(off105)
    -- HEX VERIFIED: Detour stores as (WoW_Y, WoW_Z, WoW_X)
    -- bmin[0]@93=WoW_Y(0.0), bmin[1]@97=WoW_Z(26.3), bmin[2]@101=WoW_X(-9600)
    h.bmin = { readFloat(data, 101), readFloat(data, 93), readFloat(data, 97) }   -- {WoW_X, WoW_Y, WoW_Z}
    h.bmax = { readFloat(data, 113), readFloat(data, 105), readFloat(data, 109) } -- {WoW_X, WoW_Y, WoW_Z}

    if Nav.Config.Debug then
        dbgPrint(string.format("|cffaaaaaa[EZNav]|r Tile %d_%d World Bounds:", tx, ty))
        dbgPrint(string.format("  X: %.1f to %.1f", h.bmin[1], h.bmax[1]))
        dbgPrint(string.format("  Y: %.1f to %.1f", h.bmin[2], h.bmax[2]))
    end

    -- Detour Standard Byte Stack
    -- File = MmapTileHeader(20) + dtMeshHeader(100) + verts + polys + ...
    -- ReadFile returns whole file, so verts start at byte 121
    local vertOffset = 121  -- empirically verified from diagnostic
    local polyOffset = vertOffset + (h.vertCount * 12)
    local polySize = 32  -- sizeof(dtPoly) verified from header

    local tile = {
        header = h,
        verts = {},
        polys = {},
        key = key
    }

    -- Vertices stored as Detour (X, Y_height, Z) = WoW (X, Z_height, Y)
    -- We store as {WoW_X, WoW_Y, WoW_Z} for consistent use
    for i = 0, h.vertCount - 1 do
        local off = vertOffset + (i * 12)
        -- HEX VERIFIED: off+0=WoW_Y, off+4=WoW_Z(height), off+8=WoW_X
        local wowy = readFloat(data, off)      -- Detour X = WoW Y (N/S)
        local wowz = readFloat(data, off + 4)  -- Detour Y = WoW Z (height)
        local wowx = readFloat(data, off + 8)  -- Detour Z = WoW X

        tile.verts[i] = { wowx, wowy, wowz }  -- {WoW_X, WoW_Y, WoW_Z}
        if i % 100 == 0 then checkYield() end
    end

    if Nav.Config.Debug then
        local v = tile.verts[0]
        if v then
            -- Print as WoW_X, WoW_Y, WoW_Z
            dbgPrint(string.format("|cffaaaaaa[EZNav]|r Vertex #0 (X,Y,Z): %.1f, %.1f, %.1f", v[1], v[2], v[3]))
        end
    end

    -- Load Polygons
    -- dtPoly layout (32 bytes):
    --   [+0]  unsigned int firstLink       (4)
    --   [+4]  unsigned short verts[6]      (12)
    --   [+16] unsigned short neis[6]       (12)
    --   [+28] unsigned short flags         (2)
    --   [+30] unsigned char vertCount      (1)
    --   [+31] unsigned char areaAndtype    (1)
    for i = 0, h.polyCount - 1 do
        local off = polyOffset + (i * polySize)
        local vertCount = string.byte(data, off + 30) or 0
        local areaAndtype = string.byte(data, off + 31) or 0
        local poly = {
            index = i,
            tile = tile,
            verts = {},
            neighs = {},
            openEdges = {},
            crossTileLinks = {},
            flags    = readUInt16(data, off + 28),
            vertCount = vertCount,
            area     = bit.band(areaAndtype, 0x3F),
            polyType = bit.rshift(areaAndtype, 6),
        }

        -- Vertex Indices (only read vertCount valid entries)
        local minX, maxX = 1e10, -1e10
        local minY, maxY = 1e10, -1e10
        local minZ, maxZ = 1e10, -1e10

        for v = 0, vertCount - 1 do
            local vIdx = readUInt16(data, off + 4 + (v * 2))
            insert(poly.verts, vIdx)

            -- Precalculate AABB for fast point-in-poly rejection
            local vt = tile.verts[vIdx]
            if vt then
                if vt[1] < minX then minX = vt[1] end
                if vt[1] > maxX then maxX = vt[1] end
                if vt[2] < minY then minY = vt[2] end
                if vt[2] > maxY then maxY = vt[2] end
                if vt[3] < minZ then minZ = vt[3] end
                if vt[3] > maxZ then maxZ = vt[3] end
            end
        end

        poly.bmin = {minX, minY, minZ}
        poly.bmax = {maxX, maxY, maxZ}

        -- Neighbor Indices and Open Edges
        for n = 0, vertCount - 1 do
            local nIdx = readUInt16(data, off + 16 + (n * 2))
            insert(poly.neighs, nIdx)
            if nIdx == 65535 or bit.band(nIdx, 0x8000) ~= 0 then
                local v1Idx = poly.verts[n + 1]
                local v2Idx = poly.verts[(n + 1) % vertCount + 1]
                insert(poly.openEdges, {v1 = v1Idx, v2 = v2Idx})
            end
        end

        tile.polys[i] = poly
        if i % 50 == 0 then checkYield() end
    end

    loadedTiles[key] = tile
    tileUsage[key] = GetTime()
    loadedTileCount = loadedTileCount + 1
    -- Dynamically stitch cross-tile neighbors
    local function distSq(v1, v2) return (v1[1]-v2[1])^2 + (v1[2]-v2[2])^2 + (v1[3]-v2[3])^2 end
    local adjacents = { {tx-1, ty}, {tx+1, ty}, {tx, ty-1}, {tx, ty+1} }

    for _, adj in ipairs(adjacents) do
        checkYield()
        local adjKey = mapId .. "_" .. adj[1] .. "_" .. adj[2]
        local adjTile = loadedTiles[adjKey]
        if adjTile then
            for i1 = 0, h.polyCount - 1 do
                local p1 = tile.polys[i1]
                for _, e1 in ipairs(p1.openEdges) do
                    local p1v1 = tile.verts[e1.v1]
                    local p1v2 = tile.verts[e1.v2]

                    for i2 = 0, adjTile.header.polyCount - 1 do
                        local p2 = adjTile.polys[i2]
                        for _, e2 in ipairs(p2.openEdges) do
                            local p2v1 = adjTile.verts[e2.v1]
                            local p2v2 = adjTile.verts[e2.v2]

                            -- Edges must physically overlap (reverse winding)
                            if (distSq(p1v1, p2v2) < 0.01 and distSq(p1v2, p2v1) < 0.01) or
                               (distSq(p1v1, p2v1) < 0.01 and distSq(p1v2, p2v2) < 0.01) then
                                insert(p1.crossTileLinks, {tile = adjTile, poly = p2})
                                insert(p2.crossTileLinks, {tile = tile, poly = p1})
                            end
                        end
                    end
                end
            end
        end
    end

    return tile
end

-- ============================================
-- Pathfinding (Async A*)
-- ============================================

local function heuristic(a, b)
    return sqrt((a[1]-b[1])^2 + (a[2]-b[2])^2 + (a[3]-b[3])^2)
end

-- 2D point-in-polygon test using WoW X (slot 1) and WoW Y (slot 2)
local function isPointInPoly(px, py, verts)
    local inside = false
    local j = #verts
    for i = 1, #verts do
        local xi, yi = verts[i][1], verts[i][2]  -- WoW X, WoW Y
        local xj, yj = verts[j][1], verts[j][2]
        if ((yi > py) ~= (yj > py)) and
           (px < (xj - xi) * (py - yi) / (yj - yi) + xi) then
            inside = not inside
        end
        j = i
    end
    return inside
end

function Nav.GetPolygonAt(tile, x, y, z)
    -- tile.header.bmin = {WoW_X, WoW_Y, WoW_Z}
    -- Bounds check: X is slot 1, Y (N/S) is slot 2
    if x < tile.header.bmin[1] or x > tile.header.bmax[1] or
       y < tile.header.bmin[2] or y > tile.header.bmax[2] then
        return nil
    end

    local bestPoly = nil
    local minDistZ = 15.0  -- Increased from 4.5 to 15.0 to allow snapping on long, steep ramps

    for i = 0, tile.header.polyCount - 1 do
        local p = tile.polys[i]
        -- Fast AABB Rejection (Eliminates 99.9% of lag)
        if p and p.polyType == 0 and p.area ~= 0 and #p.verts >= 3 then
            if x >= p.bmin[1] and x <= p.bmax[1] and
               y >= p.bmin[2] and y <= p.bmax[2] then

                local pVerts = {}
                for _, vIdx in ipairs(p.verts) do
                    local v = tile.verts[vIdx]
                    if v then insert(pVerts, v) end
                end

                if #pVerts >= 3 and isPointInPoly(x, y, pVerts) then
                    -- Height check using precalculated Z
                    local midZ = (p.bmin[3] + p.bmax[3]) * 0.5
                    local distZ = math.abs(z - midZ)
                    if distZ < minDistZ then
                        minDistZ = distZ
                        bestPoly = p
                    end
                end
            end
        end
    end
    return bestPoly
end

function Nav.GetClosestPolygon(tile, x, y, z)
    if not tile then return nil end
    local bestPoly = nil
    local minDist = 999999

    -- If z is nil, fallback to 0
    z = z or 0

    for i = 0, tile.header.polyCount - 1 do
        local p = tile.polys[i]
        if p and p.polyType == 0 and p.area ~= 0 and #p.verts >= 3 then
            local cx = (p.bmin[1] + p.bmax[1]) * 0.5
            local cy = (p.bmin[2] + p.bmax[2]) * 0.5
            local cz = (p.bmin[3] + p.bmax[3]) * 0.5

            local dx = cx - x
            local dy = cy - y
            local dz = cz - z

            -- Limit horizontal snapping to 20 yards, but allow large vertical offset (150 yards) for graveyards/falling
            local dist2D = math.sqrt(dx*dx + dy*dy)
            if dist2D < 20.0 and math.abs(dz) < 150.0 then
                local dist = dist2D + (math.abs(dz) * 2.5)
                if dist < minDist then
                    minDist = dist
                    bestPoly = p
                end
            end
        end
    end

    if bestPoly then
        return bestPoly
    end
    return nil
end

-- ============================================
-- NavMesh Raycasting (Safe Line of Sight)
-- ============================================

-- Safely walks the 3D line from (x1,y1,z1) to (x2,y2,z2) along the NavMesh.
-- Returns: hit (boolean), hitX, hitY, hitZ, normalX, normalY
function Nav.Raycast(mapId, x1, y1, z1, x2, y2, z2)
    local dist2D = math.sqrt((x2-x1)^2 + (y2-y1)^2)
    if dist2D > 120.0 then return true, x1, y1, z1, 0, 0 end -- Do not attempt massive raycasts
    if dist2D < 0.01 then return false, x2, y2, z2, 0, 0 end

    local stepSize = 0.75 -- check every 0.75 yards for finer granularity
    local numSteps = math.max(1, math.floor(dist2D / stepSize))

    local dx = (x2 - x1) / numSteps
    local dy = (y2 - y1) / numSteps
    local dz = (z2 - z1) / numSteps

    local lastZ = z1

    for i = 1, numSteps do
        local cx = x1 + dx * i
        local cy = y1 + dy * i
        local cz = z1 + dz * i

        local tx, ty = math.floor(32 - cx/Nav.Config.TileSize), math.floor(32 - cy/Nav.Config.TileSize)
        local tile = Nav.LoadTile(mapId, tx, ty)
        if not tile then return false end

        local poly = Nav.GetPolygonAt(tile, cx, cy, cz)
        if not poly then
            -- Hit a wall. Find normal from previous valid step.
            local px, py = cx - dx, cy - dy
            local prevPoly = Nav.GetPolygonAt(tile, px, py, lastZ)
            local nx, ny = 0, 0
            if prevPoly then
                local minDist = 99999
                local j = #prevPoly.verts
                for i = 1, #prevPoly.verts do
                    local v1 = tile.verts[prevPoly.verts[j]]
                    local v2 = tile.verts[prevPoly.verts[i]]

                    local l2 = (v2[1] - v1[1])^2 + (v2[2] - v1[2])^2
                    local t = 0
                    if l2 > 0 then
                        t = math.max(0, math.min(1, ((cx - v1[1]) * (v2[1] - v1[1]) + (cy - v1[2]) * (v2[2] - v1[2])) / l2))
                    end
                    local projX = v1[1] + t * (v2[1] - v1[1])
                    local projY = v1[2] + t * (v2[2] - v1[2])
                    local edgeDist = math.sqrt((cx - projX)^2 + (cy - projY)^2)

                    if edgeDist < minDist then
                        minDist = edgeDist
                        local edx, edy = v2[1] - v1[1], v2[2] - v1[2]
                        -- Perpendicular to edge
                        nx, ny = -edy, edx
                        local len = math.sqrt(nx^2 + ny^2)
                        if len > 0 then nx, ny = nx / len, ny / len end
                    end
                    j = i
                end
            end
            return true, px, py, lastZ, nx, ny
        end

        -- Enforce smooth height transitions to prevent "stepping" across canyons
        local polyMidZ = (poly.bmin[3] + poly.bmax[3]) * 0.5
        if math.abs(polyMidZ - lastZ) > 3.0 then
            return true, cx - dx, cy - dy, lastZ, 0, 0 -- Vertical difference is too steep
        end
        lastZ = polyMidZ
    end

    return false, x2, y2, z2, 0, 0
end

-- Body-Width Raycast: simulates the agent's physical body by casting 3 parallel
-- lines (center + left shoulder + right shoulder, each 0.4 yards apart).
-- A shortcut is ONLY accepted if all three lines pass through the NavMesh cleanly.
-- This preserves the Funnel's safety buffer -- if any shoulder scrapes a wall
-- the skip is rejected and the padded corner waypoint is preserved.
function Nav.RaycastBodyWidth(mapId, x1, y1, z1, x2, y2, z2)
    local dx = x2 - x1
    local dy = y2 - y1
    local dist2D = math.sqrt(dx*dx + dy*dy)
    if dist2D < 0.01 then return true end

    -- Perpendicular direction (normalized) for lateral offsets
    local perpX =  dy / dist2D
    local perpY = -dx / dist2D
    local BODY_HALF = 0.4 -- half the agent radius to test (yards)

    -- All 3 rays must pass: center, left shoulder, right shoulder
    local hitC = Nav.Raycast(mapId, x1, y1, z1, x2, y2, z2)
    if hitC then return false end

    local hitL = Nav.Raycast(mapId, x1 + perpX * BODY_HALF, y1 + perpY * BODY_HALF, z1, x2 + perpX * BODY_HALF, y2 + perpY * BODY_HALF, z2)
    if hitL then return false end

    local hitR = Nav.Raycast(mapId, x1 - perpX * BODY_HALF, y1 - perpY * BODY_HALF, z1, x2 - perpX * BODY_HALF, y2 - perpY * BODY_HALF, z2)
    if hitR then return false end

    return true
end

-- ============================================
-- Funnel Algorithm (Path Smoothing)
-- ============================================

local function vdistsq(a, b) return (a.x-b.x)^2 + (a.y-b.y)^2 end
local function vcross2D(a, b, c) return (b.x-a.x)*(c.y-a.y) - (c.x-a.x)*(b.y-a.y) end

function Nav.Funnel(pathPolys, startPos, endPos, tile)
    local portals = {}
    insert(portals, {left = startPos, right = startPos})

    for i = 1, #pathPolys - 1 do
        local p1 = pathPolys[i]
        local p2 = pathPolys[i+1]
        -- Find shared edge between p1 and p2 using physical distance (supports cross-tile)
        local sharedL, sharedR = nil, nil

        if p1.polyType == 1 or p2.polyType == 1 then
            -- Off-mesh connections don't share a traditional 2-vertex edge.
            -- Force the string completely through the center of the connection polygon.
            local cPoly = p1.polyType == 1 and p1 or p2
            local cx, cy, cz = 0, 0, 0
            for _, vIdx in ipairs(cPoly.verts) do
                local v = cPoly.tile.verts[vIdx]
                cx = cx + v[1]; cy = cy + v[2]; cz = cz + v[3]
            end
            cx = cx / #cPoly.verts
            cy = cy / #cPoly.verts
            cz = cz / #cPoly.verts

            insert(portals, {
                left = {x = cx, y = cy, z = cz, jump = true},
                right = {x = cx, y = cy, z = cz, jump = true}
            })
        else
            for _, vIdx1 in ipairs(p1.verts) do
                local v1 = p1.tile.verts[vIdx1]
                for _, vIdx2 in ipairs(p2.verts) do
                    local v2 = p2.tile.verts[vIdx2]
                    local distSq = (v1[1]-v2[1])^2 + (v1[2]-v2[2])^2 + (v1[3]-v2[3])^2
                    if distSq < 0.01 then
                        if not sharedL then sharedL = v1 else sharedR = v1 break end
                    end
                end
            end
        end

        if sharedL and sharedR then
            local vL = sharedL
            local vR = sharedR

            -- Order vertices left to right relative to polygon centroid
            local cx1, cy1 = 0, 0
            for _, vIdx in ipairs(p1.verts) do
                local v = p1.tile.verts[vIdx]
                cx1 = cx1 + v[1]
                cy1 = cy1 + v[2]
            end
            cx1 = cx1 / #p1.verts
            cy1 = cy1 / #p1.verts

            local cx2, cy2 = 0, 0
            for _, vIdx in ipairs(p2.verts) do
                local v = p2.tile.verts[vIdx]
                cx2 = cx2 + v[1]
                cy2 = cy2 + v[2]
            end
            cx2 = cx2 / #p2.verts
            cy2 = cy2 / #p2.verts

            local dirX = cx2 - cx1
            local dirY = cy2 - cy1
            local edgeX = vR[1] - vL[1]
            local edgeY = vR[2] - vL[2]

            -- cross product of Dir and Edge
            local cross = dirX * edgeY - dirY * edgeX
            if cross > 0 then
                local temp = vL
                vL = vR
                vR = temp
            end

            local pdx = vR[1] - vL[1]
            local pdy = vR[2] - vL[2]
            local pDist = math.sqrt(pdx*pdx + pdy*pdy)
            local shrink = 1.25 -- Agent radius buffer (stay away from holes/walls)
            local newL = {x = vL[1], y = vL[2], z = vL[3]}
            local newR = {x = vR[1], y = vR[2], z = vR[3]}

            if pDist > shrink * 2.1 then
                newL.x = vL[1] + (pdx/pDist) * shrink
                newL.y = vL[2] + (pdy/pDist) * shrink
                newR.x = vR[1] - (pdx/pDist) * shrink
                newR.y = vR[2] - (pdy/pDist) * shrink
            else
                local mx = (vL[1] + vR[1]) / 2
                local my = (vL[2] + vR[2]) / 2
                newL.x, newL.y = mx, my
                newR.x, newR.y = mx, my
            end

            insert(portals, {left = newL, right = newR})
        end
    end
    insert(portals, {left = endPos, right = endPos})

    local pts = {}
    insert(pts, startPos)

    local portalApex = startPos
    local portalLeft, portalRight = startPos, startPos
    local leftIndex, rightIndex = 1, 1
    local lastAnchoredIndex = 1

    local i = 2
    local funnelMaxIter = #portals * 3
    local funnelIter = 0
    while i <= #portals do
        funnelIter = funnelIter + 1
        if funnelIter > funnelMaxIter then break end
        local left = portals[i].left
        local right = portals[i].right

        -- Detect steep vertical transitions or significant total height change
        local currMidZ = (left.z + right.z) / 2
        dbgPrint(string.format("[EZNav] Portal #%d Z: %.2f (Apex Z: %.2f)", i, currMidZ, portalApex.z))
        local forceApex = false
        if i > 1 and i - 1 > lastAnchoredIndex then
            local prevMidZ = (portals[i-1].left.z + portals[i-1].right.z) / 2
            if math.abs(currMidZ - prevMidZ) > 1.2 then
                forceApex = true
            end
        end
        if math.abs(currMidZ - portalApex.z) > 2.2 then
            forceApex = true
        end

        if forceApex and i > 1 then
            local prevL = portals[i-1].left
            local prevR = portals[i-1].right
            local mid = {
                x = (prevL.x + prevR.x) / 2,
                y = (prevL.y + prevR.y) / 2,
                z = (prevL.z + prevR.z) / 2
            }
            -- New apex is left
            portalApex = portalLeft
            portalRight = portalLeft
            insert(pts, {x=portalApex.x, y=portalApex.y, z=portalApex.z, jump=portals[leftIndex].left.jump})
            i = leftIndex + 1
            leftIndex = i
            rightIndex = i
            lastAnchoredIndex = i - 1
            i = i + 1 -- Move forward, do not loop backward infinitely
        else
            -- Update right vertex
            -- If new right is LEFT of current right (narrows funnel) or we are at apex
            if portalApex == portalRight or vcross2D(portalApex, portalRight, right) >= 0 then
                -- If new right is RIGHT of current left (inside funnel)
                if portalApex == portalLeft or vcross2D(portalApex, portalLeft, right) <= 0 then
                    portalRight = right
                    rightIndex = i
                else
                    -- Crossed left boundary, new apex!
                    insert(pts, {x=portalLeft.x, y=portalLeft.y, z=portalLeft.z})
                    portalApex = portalLeft
                    portalRight = portalApex
                    portalLeft = portalApex
                    i = leftIndex
                    rightIndex = i
                end
            end

            -- Update left vertex
            -- If new left is RIGHT of current left (narrows funnel) or we are at apex
            if portalApex == portalLeft or vcross2D(portalApex, portalLeft, left) <= 0 then
                -- If new left is LEFT of current right (inside funnel)
                if portalApex == portalRight or vcross2D(portalApex, portalRight, left) >= 0 then
                    portalLeft = left
                    leftIndex = i
                else
                    -- Crossed right boundary, new apex!
                    insert(pts, {x=portalRight.x, y=portalRight.y, z=portalRight.z})
                    portalApex = portalRight
                    portalLeft = portalApex
                    portalRight = portalApex
                    i = rightIndex
                    leftIndex = i
                end
            end

            i = i + 1
        end
    end
    insert(pts, {x=endPos.x, y=endPos.y, z=endPos.z})

    return pts
end

-- ============================================
-- Position Snapping (SnapToMesh)
-- ============================================

--- Snap a world position to the nearest valid navmesh polygon.
--- Tries exact GetPolygonAt first, then spiral-searches outward up to searchRadius.
--- Returns: snappedX, snappedY, snappedZ, poly, tile  (or nil on failure)
function Nav.SnapToMesh(mapId, x, y, z, searchRadius)
    searchRadius = searchRadius or 5.0

    -- Load the tile under the given position
    local tx, ty = floor(32 - x / Nav.Config.TileSize), floor(32 - y / Nav.Config.TileSize)
    local tile = Nav.LoadTile(mapId, tx, ty)
    if not tile then return nil end

    -- Fast path: exact hit
    local poly = Nav.GetPolygonAt(tile, x, y, z)
    if poly then
        local snapZ = (poly.bmin[3] + poly.bmax[3]) * 0.5
        return x, y, snapZ, poly, tile
    end

    -- Spiral search: concentric rings at 0.5-yard steps, 8 directions per ring
    local bestPoly, bestTile = nil, nil
    local bestDistSq = searchRadius * searchRadius + 1
    local bestX, bestY, bestZ = nil, nil, nil

    local STEP = 0.5
    -- 8 evenly-spaced angles (pi/4 apart)
    local angles = {0, 0.7854, 1.5708, 2.3562, 3.1416, 3.9270, 4.7124, 5.4978}
    local cos, sin = math.cos, math.sin

    local radius = STEP
    while radius <= searchRadius do
        for _, angle in ipairs(angles) do
            local ox = x + cos(angle) * radius
            local oy = y + sin(angle) * radius

            -- Offset may land on a neighbouring tile
            local otx, oty = floor(32 - ox / Nav.Config.TileSize), floor(32 - oy / Nav.Config.TileSize)
            local oTile = (otx == tx and oty == ty) and tile or Nav.LoadTile(mapId, otx, oty)

            if oTile then
                local oPoly = Nav.GetPolygonAt(oTile, ox, oy, z)
                if oPoly then
                    local snapZ = (oPoly.bmin[3] + oPoly.bmax[3]) * 0.5
                    local dx, dy, dz = ox - x, oy - y, snapZ - z
                    local dSq = dx*dx + dy*dy + dz*dz
                    if dSq < bestDistSq then
                        bestDistSq = dSq
                        bestPoly   = oPoly
                        bestTile   = oTile
                        bestX, bestY, bestZ = ox, oy, snapZ
                    end
                end
            end
        end
        radius = radius + STEP
    end

    if bestPoly then
        return bestX, bestY, bestZ, bestPoly, bestTile
    end

    -- Last resort: closest polygon by centroid distance
    local closestPoly = Nav.GetClosestPolygon(tile, x, y, z)
    if closestPoly then
        local cx = (closestPoly.bmin[1] + closestPoly.bmax[1]) * 0.5
        local cy = (closestPoly.bmin[2] + closestPoly.bmax[2]) * 0.5
        local cz = (closestPoly.bmin[3] + closestPoly.bmax[3]) * 0.5
        return cx, cy, cz, closestPoly, tile
    end

    -- Absolute last resort: Check adjacent tiles if the current tile is completely empty
    local adjacents = { {tx-1, ty}, {tx+1, ty}, {tx, ty-1}, {tx, ty+1}, {tx-1, ty-1}, {tx+1, ty+1}, {tx-1, ty+1}, {tx+1, ty-1} }
    for _, adj in ipairs(adjacents) do
        local adjTile = Nav.LoadTile(mapId, adj[1], adj[2])
        if adjTile then
            local adjPoly = Nav.GetClosestPolygon(adjTile, x, y, z)
            if adjPoly then
                local cx = (adjPoly.bmin[1] + adjPoly.bmax[1]) * 0.5
                local cy = (adjPoly.bmin[2] + adjPoly.bmax[2]) * 0.5
                local cz = (adjPoly.bmin[3] + adjPoly.bmax[3]) * 0.5
                return cx, cy, cz, adjPoly, adjTile
            end
        end
    end

    return nil
end

-- ============================================
-- Poly Corridor with Local Replanning
-- ============================================

Nav.Corridor = {
    polys   = {},              -- ordered array of {tile=, poly=} references
    pos     = {x=0, y=0, z=0}, -- current position on the corridor
    target  = {x=0, y=0, z=0}, -- target end of corridor
    mapId   = 0,
}

--- Initialize the corridor from an A* poly list.
--- polyList: flat array of poly refs (each has .tile back-ref) OR {tile=, poly=} pairs.
function Nav.Corridor:Init(polyList, startPos, endPos, mapId)
    self.polys = {}
    for i = 1, #polyList do
        local p = polyList[i]
        if p.tile and p.index ~= nil then
            -- Raw poly reference from the A* corridor -- wrap it
            insert(self.polys, {tile = p.tile, poly = p})
        elseif p.tile and p.poly then
            -- Already a {tile=, poly=} pair
            insert(self.polys, {tile = p.tile, poly = p.poly})
        end
    end
    self.pos    = {x = startPos.x, y = startPos.y, z = startPos.z}
    self.target = {x = endPos.x,   y = endPos.y,   z = endPos.z}
    self.mapId  = mapId
end

function Nav.Corridor:IsValid()
    return #self.polys > 0 and self.target and self.target.x ~= 0
end

-- Find which corridor poly index contains a world position (local helper).
local function findPolyIndexInCorridor(corridor, x, y, z)
    for i = 1, #corridor.polys do
        local entry = corridor.polys[i]
        local p = entry.poly
        local t = entry.tile
        if p and t and p.polyType == 0 and #p.verts >= 3 then
            if x >= p.bmin[1] and x <= p.bmax[1] and
               y >= p.bmin[2] and y <= p.bmax[2] then
                local pVerts = {}
                for _, vIdx in ipairs(p.verts) do
                    local v = t.verts[vIdx]
                    if v then insert(pVerts, v) end
                end
                if #pVerts >= 3 and isPointInPoly(x, y, pVerts) then
                    local midZ = (p.bmin[3] + p.bmax[3]) * 0.5
                    if abs(z - midZ) < 4.5 then
                        return i
                    end
                end
            end
        end
    end
    return nil
end

--- Slide the corridor window forward as the player moves.
--- Trims polys that are behind the player's current position.
--- Returns true if the player is still on a corridor poly.
function Nav.Corridor:MovePosition(newX, newY, newZ)
    self.pos.x, self.pos.y, self.pos.z = newX, newY, newZ

    local idx = findPolyIndexInCorridor(self, newX, newY, newZ)
    if idx and idx > 1 then
        -- Trim polys behind the player
        for _ = 1, idx - 1 do
            remove(self.polys, 1)
        end
    end

    return idx ~= nil
end

--- Attempt LOCAL replanning when cross-track error is detected.
--- Runs a fast, budget-limited A* (200 iters, 30-poly lookahead).
--- Returns true if the corridor was successfully repaired, false otherwise
--- (caller should fall back to a full GeneratePath regeneration).
function Nav.Corridor:Replan(newX, newY, newZ)
    if #self.polys < 2 then return false end

    -- 1. Find the poly the player is currently in
    local startIdx = findPolyIndexInCorridor(self, newX, newY, newZ)
    if not startIdx then
        -- Player drifted off the corridor -- try snapping nearby
        local sx, sy, sz, sPoly, sTile = Nav.SnapToMesh(self.mapId, newX, newY, newZ, 3.0)
        if not sPoly then return false end
        insert(self.polys, 1, {tile = sTile, poly = sPoly})
        startIdx = 1
    end

    -- 2. Find the corridor poly closest to the target (max 30 ahead)
    local maxLookahead = math.min(#self.polys, startIdx + 30)
    local endIdx   = maxLookahead
    local bestDSq  = 1e10
    for i = startIdx, maxLookahead do
        local entry = self.polys[i]
        local cx = (entry.poly.bmin[1] + entry.poly.bmax[1]) * 0.5
        local cy = (entry.poly.bmin[2] + entry.poly.bmax[2]) * 0.5
        local cz = (entry.poly.bmin[3] + entry.poly.bmax[3]) * 0.5
        local dx = cx - self.target.x
        local dy = cy - self.target.y
        local dz = cz - self.target.z
        local dSq = dx*dx + dy*dy + dz*dz
        if dSq < bestDSq then
            bestDSq = dSq
            endIdx  = i
        end
    end

    local startEntry = self.polys[startIdx]
    local endEntry   = self.polys[endIdx]
    local startKey   = startEntry.tile.key .. "_" .. startEntry.poly.index
    local endKey     = endEntry.tile.key   .. "_" .. endEntry.poly.index
    if startKey == endKey then return true end  -- trivially done

    -- 3. Fast limited A* between start and end polys
    local endCenter = {
        (endEntry.poly.bmin[1] + endEntry.poly.bmax[1]) * 0.5,
        (endEntry.poly.bmin[2] + endEntry.poly.bmax[2]) * 0.5,
        (endEntry.poly.bmin[3] + endEntry.poly.bmax[3]) * 0.5,
    }

    local openSet   = {[startKey] = {tile = startEntry.tile, poly = startEntry.poly}}
    local closedSet = {}
    local gScore    = {[startKey] = 0}
    local fScore    = {[startKey] = heuristic({newX, newY, newZ}, endCenter)}
    local cameFrom  = {}

    local MAX_REPLAN_ITERS = 200
    for iter = 1, MAX_REPLAN_ITERS do
        -- Pick lowest fScore node
        local currentKey, lowF = nil, 1e10
        for k, _ in pairs(openSet) do
            if fScore[k] < lowF then
                lowF = fScore[k]
                currentKey = k
            end
        end
        if not currentKey then break end  -- open set exhausted

        local current = openSet[currentKey]

        -- Goal reached -- reconstruct replanned segment
        if currentKey == endKey then
            local newPolys = {}
            local ptr = currentKey
            while ptr do
                local info = openSet[ptr] or closedSet[ptr]
                if info then insert(newPolys, 1, {tile = info.tile, poly = info.poly}) end
                ptr = cameFrom[ptr]
            end

            -- 4. Splice: replanned segment + corridor tail beyond endIdx
            local tail = {}
            for i = endIdx + 1, #self.polys do
                insert(tail, self.polys[i])
            end
            self.polys = {}
            for _, entry in ipairs(newPolys) do insert(self.polys, entry) end
            for _, entry in ipairs(tail)     do insert(self.polys, entry) end

            self.pos.x, self.pos.y, self.pos.z = newX, newY, newZ
            return true
        end

        openSet[currentKey]  = nil
        closedSet[currentKey] = current

        -- Expand neighbours (internal + cross-tile)
        local allNeighbors = {}
        for _, nIdx in ipairs(current.poly.neighs) do
            if nIdx > 0 and bit.band(nIdx, 0x8000) == 0 then
                local realIdx = nIdx - 1
                local nPoly = current.tile.polys[realIdx]
                if nPoly then insert(allNeighbors, {tile = current.tile, poly = nPoly}) end
            end
        end
        if current.poly.crossTileLinks then
            for _, link in ipairs(current.poly.crossTileLinks) do
                insert(allNeighbors, {tile = link.tile, poly = link.poly})
            end
        end

        for _, nInfo in ipairs(allNeighbors) do
            local nPoly = nInfo.poly
            if nPoly and nPoly.area ~= 0 and (nPoly.polyType == 0 or nPoly.polyType == 1) then
                local nKey = nInfo.tile.key .. "_" .. nPoly.index
                if not closedSet[nKey] then
                    local c1 = {
                        (current.poly.bmin[1] + current.poly.bmax[1]) * 0.5,
                        (current.poly.bmin[2] + current.poly.bmax[2]) * 0.5,
                        (current.poly.bmin[3] + current.poly.bmax[3]) * 0.5,
                    }
                    local c2 = {
                        (nPoly.bmin[1] + nPoly.bmax[1]) * 0.5,
                        (nPoly.bmin[2] + nPoly.bmax[2]) * 0.5,
                        (nPoly.bmin[3] + nPoly.bmax[3]) * 0.5,
                    }
                    local tentativeG = gScore[currentKey] + heuristic(c1, c2)
                    if not openSet[nKey] or tentativeG < (gScore[nKey] or 1e10) then
                        cameFrom[nKey] = currentKey
                        gScore[nKey]   = tentativeG
                        fScore[nKey]   = tentativeG + heuristic(c2, endCenter)
                        openSet[nKey]  = {tile = nInfo.tile, poly = nPoly}
                    end
                end
            end
        end
    end

    -- 5. Local replan failed -- caller should do full A* regeneration
    return false
end

--- Run the Funnel algorithm on the current corridor and return smoothed waypoints.
function Nav.Corridor:GetStraightPath()
    if #self.polys < 1 then return nil end

    -- Build flat poly list for Funnel
    local polyList = {}
    for i = 1, #self.polys do
        insert(polyList, self.polys[i].poly)
    end

    local startPos = {x = self.pos.x,    y = self.pos.y,    z = self.pos.z}
    local endPos   = {x = self.target.x, y = self.target.y, z = self.target.z}

    return Nav.Funnel(polyList, startPos, endPos, self.polys[1].tile)
end

-- ============================================
-- Background Tile Pre-Warming
-- ============================================

--- Pre-load a 3x3 grid of tiles around the player's current position.
--- Only re-warms when the player moves to a new tile centre, and yields
--- between each tile load via checkYield() to avoid freezing.
function Nav.PreWarmTiles(mapId, centerX, centerY)
    local ctx = floor(32 - centerX / Nav.Config.TileSize)
    local cty = floor(32 - centerY / Nav.Config.TileSize)

    -- Skip if we already pre-warmed this exact tile centre on this map
    if preWarmMapId == mapId and preWarmCenter.tx == ctx and preWarmCenter.ty == cty then
        return
    end

    preWarmMapId     = mapId
    preWarmCenter.tx = ctx
    preWarmCenter.ty = cty

    -- Load the 3x3 neighbourhood
    for dx = -1, 1 do
        for dy = -1, 1 do
            local ttx, tty = ctx + dx, cty + dy
            if Nav.HasTile(mapId, ttx, tty) then
                Nav.LoadTile(mapId, ttx, tty)
            end
            checkYield()
        end
    end

    dbgPrint(string.format("[EZNav] Pre-warmed 3x3 tiles around (%d,%d) on map %d", ctx, cty, mapId))
end

-- ============================================
-- Pre-Flight Validation (PlanLanding)
-- ============================================

--- Check whether a destination is reachable before committing to A*.
--- Returns {found=bool, snapDist=number, indoor=bool, walkable=bool}.
function Nav.PlanLanding(mapId, destX, destY, destZ)
    local result = {found = false, snapDist = 0, indoor = false, walkable = false}

    -- Does the tile even exist?
    local tx, ty = floor(32 - destX / Nav.Config.TileSize), floor(32 - destY / Nav.Config.TileSize)
    if not Nav.HasTile(mapId, tx, ty) then
        return result
    end

    -- Snap to the mesh
    local sx, sy, sz, poly, tile = Nav.SnapToMesh(mapId, destX, destY, destZ)
    if not poly then
        return result
    end

    result.found    = true
    result.snapDist = sqrt((sx - destX)^2 + (sy - destY)^2 + (sz - destZ)^2)

    -- Walkability: normal ground polygon with valid area
    result.walkable = (poly.area ~= 0 and poly.polyType == 0)

    -- Indoor heuristic: cast a ray 50 yards straight up -- a hit means ceiling
    if Host.TraceLine then
        local hitX = Host.TraceLine(destX, destY, destZ + 50, destX, destY, destZ, 0x100111)
        result.indoor = hitX and true or false
    end

    return result
end

-- === Map id resolution (env binding #4: GeneratePath's mapId source) =====
-- Prefers AA.GetMapID() (aa/core/compat.lua), which itself prefers the
-- unlocker's native GetMapID and falls back to GetInstanceInfo's 8th return
-- -- but never throws and never returns nil (0 on failure). Falls back to a
-- direct pcall'd GetInstanceInfo read if AA.GetMapID is not installed yet.
local function resolveMapId()
    if AA.GetMapID then
        local ok, id = pcall(AA.GetMapID)
        if ok and id and id ~= 0 then return id end
    end
    local ok, m = pcall(function()
        local _, _, _, _, _, _, _, m8 = Host.GetInstanceInfo()
        return m8
    end)
    if ok and m then return m end
    return 0
end

local activeSearch = nil

function Nav.GeneratePath(x1, y1, z1, x2, y2, z2, callback)
    local mapId = resolveMapId()
    -- Tile index is (X-col, Y-row): mmaps.rar names tiles mapid_<Xidx>_<Yidx>.
    -- (The original EZNavSafe used mapid_<Yidx>_<Xidx>; these mmaps are the other
    -- order, so X drives the first number and Y the second. 2026-08-11.)
    local tx1, ty1 = floor(32 - x1/Nav.Config.TileSize), floor(32 - y1/Nav.Config.TileSize)
    local tx2, ty2 = floor(32 - x2/Nav.Config.TileSize), floor(32 - y2/Nav.Config.TileSize)

    local co = coroutine.create(function()
        searchStartTime = getHighPrecTime()

        -- Hierarchical Tile-Level A* to determine which tiles to load for long paths
        local function tileHeuristic(x1, y1, x2, y2)
            return math.max(math.abs(x1 - x2), math.abs(y1 - y2))
        end

        local tileOpen = { [tx1.."_"..ty1] = {tx=tx1, ty=ty1, f=tileHeuristic(tx1, ty1, tx2, ty2), g=0} }
        local tileClosed = {}
        local tileCameFrom = {}
        local tilePath = nil

        local tileIters = 0
        while next(tileOpen) and tileIters < 2000 do
            tileIters = tileIters + 1
            local currKey, currNode = nil, nil
            local minF = 999999
            for k, v in pairs(tileOpen) do
                if v.f < minF then
                    minF = v.f
                    currKey = k
                    currNode = v
                end
            end

            if currNode.tx == tx2 and currNode.ty == ty2 then
                tilePath = {}
                local ptr = currKey
                while ptr do
                    table.insert(tilePath, 1, tileClosed[ptr] or currNode)
                    ptr = tileCameFrom[ptr]
                end
                break
            end

            tileOpen[currKey] = nil
            tileClosed[currKey] = currNode

            -- Adjacents (8-way to simulate actual movement)
            local dirs = {{0,1}, {0,-1}, {1,0}, {-1,0}, {1,1}, {1,-1}, {-1,1}, {-1,-1}}
            for _, d in ipairs(dirs) do
                local nx, ny = currNode.tx + d[1], currNode.ty + d[2]
                local nKey = nx.."_"..ny
                if not tileClosed[nKey] then
                    if Nav.HasTile(mapId, nx, ny) then
                        local g = currNode.g + ((d[1]==0 or d[2]==0) and 1 or 1.414)
                        if not tileOpen[nKey] or g < tileOpen[nKey].g then
                            tileOpen[nKey] = {tx=nx, ty=ny, g=g, f=g + tileHeuristic(nx, ny, tx2, ty2)}
                            tileCameFrom[nKey] = currKey
                        end
                    end
                end
            end
        end

        if tilePath then
            for _, tNode in ipairs(tilePath) do
                Nav.LoadTile(mapId, tNode.tx, tNode.ty)
                checkYield()
                -- Load immediate 4-way neighbors to ensure polygon stitching works
                Nav.LoadTile(mapId, tNode.tx+1, tNode.ty)
                Nav.LoadTile(mapId, tNode.tx-1, tNode.ty)
                Nav.LoadTile(mapId, tNode.tx, tNode.ty+1)
                Nav.LoadTile(mapId, tNode.tx, tNode.ty-1)
                checkYield()
            end
        else
            -- Fallback
            Nav.LoadTile(mapId, tx1, ty1)
            Nav.LoadTile(mapId, tx2, ty2)
        end

        -- Snap start position to the nearest valid navmesh polygon
        local sx1, sy1, sz1, startPoly, startTile = Nav.SnapToMesh(mapId, x1, y1, z1, 15.0)
        if not startPoly then
            dbgPrint("[EZNav] GeneratePath Failed: Could not snap start to navmesh!")
            return callback(nil)
        end
        local startSnapDist = sqrt((sx1-x1)^2 + (sy1-y1)^2 + (sz1-z1)^2)
        if startSnapDist > 0.01 then
            dbgPrint(string.format("[EZNav] Start snap=(%.1f,%.1f,%.1f) dist=%.1f", sx1, sy1, sz1, startSnapDist))
        end

        -- Snap end position to the nearest valid navmesh polygon
        local sx2, sy2, sz2, endPoly, endTile = Nav.SnapToMesh(mapId, x2, y2, z2, 15.0)
        if not endPoly then
            dbgPrint("[EZNav] GeneratePath Failed: Could not snap end to navmesh!")
            return callback(nil)
        end
        local endSnapDist = sqrt((sx2-x2)^2 + (sy2-y2)^2 + (sz2-z2)^2)
        if endSnapDist > 0.01 then
            dbgPrint(string.format("[EZNav] End snap=(%.1f,%.1f,%.1f) dist=%.1f", sx2, sy2, sz2, endSnapDist))
            x2, y2, z2 = sx2, sy2, sz2
        end

        dbgPrint(string.format("[EZNav] GeneratePath: Map %d, Start Tile (%d,%d), Target Tile (%d,%d)", mapId, tx1, ty1, tx2, ty2))
        dbgPrint(string.format("  Start Pos: %.1f, %.1f, %.1f | End Pos: %.1f, %.1f, %.1f", x1, y1, z1, x2, y2, z2))
        dbgPrint(string.format("  StartPoly found: %s, EndPoly found: %s", tostring(startPoly ~= nil), tostring(endPoly ~= nil)))

        -- A* Setup
        local startIdx = startTile.key .. "_" .. startPoly.index
        local endIdx = endTile.key .. "_" .. endPoly.index

        local openSet = { [startIdx] = {tile = startTile, poly = startPoly} }
        local closedSet = {}
        local gScore = { [startIdx] = 0 }
        local fScore = { [startIdx] = heuristic({x1,y1,z1}, {x2,y2,z2}) }
        local cameFrom = {}

        local closestKey = startIdx
        local closestH = fScore[startIdx]

        local iterations = 0
        local MAX_ITERATIONS = 50000
        while next(openSet) do
            iterations = iterations + 1
            if iterations > MAX_ITERATIONS then
                dbgPrint("[EZNav] A* search exceeded max iterations. Falling back to partial path.")
                break
            end
            if iterations % 20 == 0 then
                checkYield()
            end

            local currentKey = nil
            local lowF = 1e10
            for key, _ in pairs(openSet) do
                if fScore[key] < lowF then
                    lowF = fScore[key]
                    currentKey = key
                end
            end

            local current = openSet[currentKey]
            if currentKey == endIdx then
                local corridor = {}
                local curr = currentKey
                while curr do
                    local info = openSet[curr] or closedSet[curr]
                    if info then insert(corridor, 1, info.poly) end
                    curr = cameFrom[curr]
                end

                local smoothPath = Nav.Funnel(corridor, {x=x1, y=y1, z=z1}, {x=x2, y=y2, z=z2}, current.tile)

                -- We rely entirely on the Funnel algorithm (StringPull) to smooth the path.
                -- It mathematically guarantees the shortest path while strictly maintaining a 1.25-yard
                -- clearance from all walls. We DO NOT aggressively skip waypoints here, as that would
                -- cut corners and cause the player to clip into terrain and get stuck.

                dbgPrint(string.format("[EZNav] A* Success! Path has %d waypoints.", #smoothPath))
                Nav.Corridor:Init(corridor, {x=x1, y=y1, z=z1}, {x=x2, y=y2, z=z2}, mapId)
                return callback(smoothPath)
            end

            openSet[currentKey] = nil
            closedSet[currentKey] = current

            -- Combine Internal and External Neighbors
            local allNeighbors = {}
            for _, nIdx in ipairs(current.poly.neighs) do
                -- 0 means no neighbor. DT_EXT_LINK (0x8000) is cross-tile (handled separately).
                if nIdx > 0 and bit.band(nIdx, 0x8000) == 0 then
                    local realIdx = nIdx - 1
                    local neighborPoly = current.tile.polys[realIdx]
                    if neighborPoly then
                        insert(allNeighbors, {tile = current.tile, poly = neighborPoly})
                    end
                end
            end
            if current.poly.crossTileLinks then
                for _, link in ipairs(current.poly.crossTileLinks) do
                    insert(allNeighbors, {tile = link.tile, poly = link.poly})
                end
            end

            for _, nInfo in ipairs(allNeighbors) do
                local neighborTile = nInfo.tile
                local neighborPoly = nInfo.poly

                if neighborPoly then
                    local nKey = neighborTile.key .. "_" .. neighborPoly.index

                    if not closedSet[nKey] and neighborPoly.area ~= 0 and (neighborPoly.polyType == 0 or neighborPoly.polyType == 1) then
                        -- Calculate true physical distance between polygon centroids
                        local c1 = {0,0,0}
                        for _,vIdx in ipairs(current.poly.verts) do
                            local v = current.tile.verts[vIdx]
                            c1[1]=c1[1]+v[1]; c1[2]=c1[2]+v[2]; c1[3]=c1[3]+v[3]
                        end
                        c1[1]=c1[1]/#current.poly.verts; c1[2]=c1[2]/#current.poly.verts; c1[3]=c1[3]/#current.poly.verts

                        local c2 = {0,0,0}
                        for _,vIdx in ipairs(neighborPoly.verts) do
                            local v = neighborTile.verts[vIdx]
                            c2[1]=c2[1]+v[1]; c2[2]=c2[2]+v[2]; c2[3]=c2[3]+v[3]
                        end
                        c2[1]=c2[1]/#neighborPoly.verts; c2[2]=c2[2]/#neighborPoly.verts; c2[3]=c2[3]/#neighborPoly.verts

                        local baseCost = heuristic(c1, c2)

                        -- Add heuristic penalty for off-mesh connections (jumping/swimming takes time)
                        if neighborPoly.polyType == 1 then
                            baseCost = baseCost + 5.0
                        end

                        -- Penalize vertical drops and steep climbs to prioritize ramps
                        local dz = c2[3] - c1[3]
                        if math.abs(dz) > 1.5 then
                            -- Add 50 yards of distance penalty per yard of vertical difference
                            -- This ensures a 100 yard ramp is preferred over a 5 yard drop.
                            baseCost = baseCost + (math.abs(dz) * 50.0)
                        end

                        -- Apply Area / Flag specific weight penalties
                        if neighborPoly.area == 9 or (neighborPoly.flags and bit.band(neighborPoly.flags, 4) ~= 0) then
                            baseCost = baseCost * 5.0 -- 5x penalty to avoid swimming
                        elseif neighborPoly.area == 4 then
                            baseCost = baseCost * 3.0 -- 3x penalty to avoid getting stuck on steep hills
                        end

                        local tentativeG = gScore[currentKey] + baseCost
                        if not openSet[nKey] or tentativeG < (gScore[nKey] or 1e10) then
                            cameFrom[nKey] = currentKey
                            gScore[nKey] = tentativeG
                            local hDist = heuristic(c2, {x2,y2,z2})
                            fScore[nKey] = tentativeG + hDist
                            if hDist < closestH then
                                closestH = hDist
                                closestKey = nKey
                            end
                            openSet[nKey] = {tile = neighborTile, poly = neighborPoly}
                        end
                    end
                end
            end
        end

        -- Partial Path Fallback
        if closestKey and cameFrom[closestKey] then
            dbgPrint(string.format("[EZNav] A* failed to reach destination! Falling back to partial path. Closest key hDist: %.1f", closestH))
            local corridor = {}
            local curr = closestKey
            while curr do
                local info = openSet[curr] or closedSet[curr]
                if info then insert(corridor, 1, info.poly) end
                curr = cameFrom[curr]
            end

            local lastPoly = openSet[closestKey] or closedSet[closestKey]
            local lx, ly, lz = x2, y2, z2
            if lastPoly then
                 lx = (lastPoly.poly.bmin[1] + lastPoly.poly.bmax[1]) * 0.5
                 ly = (lastPoly.poly.bmin[2] + lastPoly.poly.bmax[2]) * 0.5
                 lz = (lastPoly.poly.bmin[3] + lastPoly.poly.bmax[3]) * 0.5
            end

            local smoothPath = Nav.Funnel(corridor, {x=x1, y=y1, z=z1}, {x=lx, y=ly, z=lz}, startTile)

            -- Funnel algorithm guarantees safety and 1.25 yard clearance. No further smoothing needed.
            dbgPrint(string.format("[EZNav] Fallback path has %d waypoints to (%.1f, %.1f, %.1f)", #smoothPath, lx, ly, lz))
            return callback(smoothPath)
        end

        dbgPrint("[EZNav] A* Failed completely (no fallback path).")
        callback(nil)
    end)

    activeSearch = co
end

-- Update ticker to resume searches
local updateFrame = CreateFrame("Frame")
updateFrame:SetScript("OnUpdate", function()
    if activeSearch then
        local status, err = coroutine.resume(activeSearch)
        if not status then
            dbgPrint("|cffff0000[EZNav] A* Engine Crashed:|r", tostring(err))
            activeSearch = nil
        elseif coroutine.status(activeSearch) == "dead" then
            activeSearch = nil
        end
    end
end)

-- ============================================
-- Dev test commands (owner in-game verification)
-- ============================================

--- AA.EZNav:TestPath() -- paths from the player to the current target and
--- logs waypoint count + first/last waypoint through AA.Log:Info("EZNav", ...).
function Nav:TestPath()
    local px, py, pz = Host.ObjectPosition("player")
    if not px then
        if AA.Log then AA.Log:Info("EZNav", "TestPath: no player position") end
        return
    end
    local tx, ty, tz = Host.ObjectPosition("target")
    if not tx then
        if AA.Log then AA.Log:Info("EZNav", "TestPath: no target (target something first)") end
        return
    end

    Nav.GeneratePath(px, py, pz, tx, ty, tz, function(path)
        if not path or #path == 0 then
            if AA.Log then AA.Log:Info("EZNav", "TestPath: no path") end
            return
        end
        local first = path[1]
        local last = path[#path]
        if AA.Log then
            AA.Log:Info("EZNav",
                "TestPath: %d waypoints. first=(%.1f,%.1f,%.1f) last=(%.1f,%.1f,%.1f)",
                #path, first.x, first.y, first.z, last.x, last.y, last.z)
        end
    end)
end

--- AA.EZNav:TestSnap() -- snaps the player's own position to the mesh and
--- logs the snapped coords + snap distance through AA.Log:Info("EZNav", ...).
function Nav:TestSnap()
    local px, py, pz = Host.ObjectPosition("player")
    if not px then
        if AA.Log then AA.Log:Info("EZNav", "TestSnap: no player position") end
        return
    end

    local mapId = resolveMapId()
    local sx, sy, sz = Nav.SnapToMesh(mapId, px, py, pz)
    if not sx then
        if AA.Log then
            -- loglevel-ok: output of a test the developer just ran by hand.
            -- They asked the question; the answer is not a system warning.
            AA.Log:Info("EZNav", "TestSnap: SnapToMesh failed (map %d, no navmesh data near player?)", mapId)
        end
        return
    end

    local dist = sqrt((sx-px)^2 + (sy-py)^2 + (sz-pz)^2)
    if AA.Log then
        AA.Log:Info("EZNav", "TestSnap: map=%d snap=(%.1f,%.1f,%.1f) dist=%.2f", mapId, sx, sy, sz, dist)
    end
end

if AA.Log then
    AA.Log:Debug("EZNav", "Engine initialized.")
else
    -- print on purpose: only reached when AA.Log is not loaded.
    print("|cff00ff00EZNav:|r engine initialized.")
end

AA.EZNav = Nav
return Nav
