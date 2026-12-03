-- aa/systems/arena_nav.lua -- runtime consumer of the offline-baked arena grids.
--
-- === WHAT THIS IS ===
--
-- tools/arena_nav (offline, Python, pytest-tested) parses each arena's Detour
-- .mmtile geometry and bakes a compact full-mesh v3 walkable grid into
-- arenamaps/<mapid>.lua -- see docs/superpowers/plans/
-- 2026-08-11-arena-navmesh.md. This module is the IN-GAME half: load the grid
-- for the current arena, lazily decode it into a cell lookup, and answer
-- walkability / snap / A* queries for aa/systems/bot_move.lua (destination
-- validation) and aa/systems/steering.lua (the arena movement corridor).
--
-- Arena movement uses local map data. Read positions with ObjectPosition
-- to match the coordinate frame used to build the map.
--
-- === THE BAKED SHAPE (per arenamaps/<mapid>.lua, v3) ===
--
--   AA.ArenaNavData[<id>] = {
--     ox, oy      -- WoW-frame world origin of cell (0,0)
--     cell        -- cell size in yards (2.0)
--     w, h        -- walk-grid dimensions in cells
--     walk        -- RLE-encoded walkable bitmap, see _decode below
--     zstep       -- coarse z-grid cell size, in walk cells
--     zw, zh      -- coarse z-grid dimensions (ceil(w/zstep), ceil(h/zstep))
--     z           -- RLE-encoded "count:value" floor-height*10 samples
--   }
--
-- World<->cell (walk grid):
--   cx = floor((x-ox)/cell), cy = floor((y-oy)/cell)
--   cell CENTRE world = (ox + (cx+0.5)*cell, oy + (cy+0.5)*cell)
--
-- === LAZY DECODE, ONE MAP RESIDENT ===
--
-- The data files are plain string tables -- requiring them at boot costs
-- nothing but a Lua parse. Decoding expands `walk` into one flat "1"/"0"
-- string (self._walk, length w*h) and `z` into a flat int array (self._z,
-- length zw*zh), and derives a one-byte-per-cell edge-distance map from the
-- walk mask (self._edge, see buildEdgeMap) and region ids (see REGION IDS) --
-- or unpacks both from the file's baked `derived` block when it is current
-- (see BAKED DERIVED MAPS). That work happens once, on first
-- LoadForMap(mapId) for that map, and is cached until the map changes or Unload() is called. Only one
-- map's decoded grid is held at a time -- an arena match never needs two.
-- The largest arena (1825, w=1853 h=2387) decodes to a ~4.4MB walk string;
-- acceptable for a single resident grid.
local Host, AA = ...

local ArenaNav = AA.ArenaNav or {}
AA.ArenaNav = ArenaNav

-- A* tuning (plan Task 7).
-- === CLIMBING AND FALLING ARE NOT THE SAME MOVE ==========================
--
-- This was one symmetric `|dz| <= CLIMB_MAX` test, which treats a 20 yd drop
-- exactly like a 20 yd wall. You can walk off a ledge; you cannot walk up one.
--
-- MEASURED 2026-08-23 on the shipped grids, flooding from the owner's real
-- position, reachable cells:
--
--                              2759 (ramps)   1911 Mugambala   2547
--   symmetric 1.6 (was)              3,714            3,115   79,836
--   up 1.6 / down 20                 3,946           47,464   81,885
--   up 3.0 / down 20                 4,602           81,250   82,288
--   up 5.0 / down 30               400,000           83,025   83,053
--   walkable only (ceiling)        400,000           85,433   86,077
--
-- The owner's map 2759 -- "the worst coverage due to loads of ramps and ledges
-- we usually get stuck on" -- went from 1% of the arena reachable to all of it.
-- Live on that map before the change: PathTo routed at 10 and 20 yd and
-- returned NO PATH at 35 and 60 while burning 450-600 ms, because the goal sat
-- outside a 3,714-cell island.
--
-- Owner, on what the behaviour should be: *"im happy to run OFF ledges, but we
-- need to be able to path find back up if we need to.. thats the issue"*. That
-- is exactly an asymmetric rule.
--
-- The numbers are what the coarse z grid can support, not what a character can
-- physically do: z is sampled once per zstep cells, read from each map's data
-- (2 = 4 yd on every shipped arenamaps grid, 4 = 8 yd on older packs; these
-- limits were tuned at 8 yd, where a 5 yd rise across one sample is a
-- ~32-degree slope -- a ramp -- while anything steeper reads as a wall).
-- DROP_MAX is a survivable fall, and drops carry a cost penalty below so a
-- route prefers a ramp and only takes a ledge when that is genuinely the way
-- through.
local CLIMB_MAX   = 5.0   -- yd; max ASCENT between 8-connected neighbour steps
local DROP_MAX    = 30.0  -- yd; max DESCENT -- falling is allowed, climbing is not
local DROP_COST   = 0.35  -- extra path cost per yard descended
local EDGE_WEIGHT = 3.0   -- interior-hugging bias: cost += EDGE_WEIGHT/(edge_dist+1)
-- EXPAND_CAP is a backstop: time is what bounds a search (PATH_SLICE_MS a call,
-- PATH_TOTAL_MS in all). It was 6000; the 4 yd heights made some real routes
-- need 6,000-9,300 expansions -- per the arena-nav Task 9 review's
-- measurement, 6000 refused 22 of 25 pairs that complete under 10,000. The
-- test expand_cap_backstop (tools/test_arena_grid_maps.lua) pins the new cap.
local EXPAND_CAP  = 10000 -- expanded-node cap before PathTo gives up and returns nil
local EDGE_CAP_YD = 3.0   -- EdgeDist search radius cap, in yards
-- Height delta between two ADJACENT cells beyond which the sample is treated as
-- bad data rather than as a cliff. Cells are 2 yd apart; a 50 yd step between
-- neighbours cannot be terrain. See the ABSURD_DZ branch in _astar.
local ABSURD_DZ = 50.0
-- === A SEARCH IS SPREAD OVER CALLS, NOT PAID IN ONE ======================
--
-- This was PATH_BUDGET_MS = 40: one search, one call, give up at 40 ms.
-- EXPAND_CAP bounds the nodes but not the wall-clock, and this runs on the
-- movement tick. MEASURED on map 2759 before the heap and the EdgeDist memo:
-- 595 ms for a search that found nothing; after both, 325 ms; arena-range
-- routes (10-60 yd) 1-28 ms. The 40 ms ceiling kept the routes the healer
-- needs, but 40 ms is more than the whole 30 ms arena tick budget on its own,
-- and a route that needed 41 ms was a miss rather than a late answer.
--
-- So the search is a job (self._job, see _astar): each PathTo call spends at
-- most PATH_SLICE_MS on it and answers "pending"; the next call with the same
-- snapped start/goal resumes where it stopped. PATH_TOTAL_MS is what it may
-- spend summed across calls before it is a "fail" (3x the old one-shot
-- ceiling: slicing makes the extra time affordable, not free). A job nobody
-- resumes within PATH_JOB_TTL seconds is stale -- the mover has moved on --
-- and is dropped rather than resumed.
--
-- The clock is read every PATH_CLOCK_EVERY pops, not every pop: a slice then
-- overshoots by at most three expansions (microseconds), and a test clock that
-- advances per read (tools/test_arena_grid_maps.lua) measures work done rather
-- than how often we looked at the clock.
local PATH_SLICE_MS    = 8
local PATH_TOTAL_MS    = 120
local PATH_JOB_TTL     = 1.5
local PATH_CLOCK_EVERY = 4
-- A pending job is resumed while the character stays within this many yards
-- of the spot it started from (see RESUME ON THE GOAL in _astar). 5, not
-- more: the finished route then begins at most 5 yd behind us, inside
-- Steering's walkedPast lateral bound (cfg.PASSED_CORRIDOR = 5.0), so its
-- leading waypoints are always skipped rather than walked back to.
local PATH_START_DRIFT_YD = 5
-- ...and while the snapped GOAL stays within this many yards of the goal the
-- job is searching for (see RESUME ON THE GOAL in _astar). The job finishes
-- on its own goal; Steering's route keeping (steering.lua KEEP_GOAL_YD, the
-- same 6 yd) then moves the last leg to wherever the goal is now. Keyed on
-- the goal's 2 yd bucket instead, a healer's hold point jittering one cell
-- between ticks replaced the job every few calls, and a route needing 3+
-- slices never landed while the mover held for it (final review, Important 1).
local PATH_GOAL_KEEP_YD = 6
ArenaNav.PATH_GOAL_KEEP_YD = PATH_GOAL_KEEP_YD
-- === SMOOTHING IS PAID INSIDE THE SLICE ==================================
--
-- _smooth runs on the call that finishes the A*, and it was neither capped
-- nor counted: the final review measured 11 ms on 2759 (133 cells), 10 on
-- 1911 and 8 on 2373 for the string-pull ALONE, on top of a slice that may
-- already have spent its 8 ms. Two changes:
--   * SMOOTH_LOOKAHEAD: a shortcut reaches at most this many raw cells past
--     its anchor, so one line test is bounded and the whole pull is
--     O(cells x 32) rather than O(cells^2). Past the cap the kept point is
--     the last one that passed -- an extra point every 64 yd of open floor,
--     never a shortcut that would not have passed.
--   * The pull is SLICED like the search: it runs on what is left of the
--     slice that found the route, and when PATH_SLICE_MS is spent its state
--     (_smoothInit) is parked in the job as job.smooth and the call answers
--     "pending"; the next call carries on from the same anchor. The cap
--     alone was not enough -- capped, the pull still MEASURED 5.2-6.4 ms on
--     121-131 cell routes on 2759, 1911 and 2373 (about 1 us a cell step,
--     ~30 lines of up to 32 cells per anchor), too much to add to a slice
--     the A* may have used up. tools/test_arena_grid_maps.lua
--     smoothing_lookahead_capped times the finishing call on a real clock.
local SMOOTH_LOOKAHEAD  = 32
ArenaNav.SMOOTH_LOOKAHEAD = SMOOTH_LOOKAHEAD
local SQRT2       = math.sqrt(2)
-- Body clearance a string-pulled shortcut needs, in yards of edge map
-- (_edgeAt): one cell -- the first ring is 2 yd. Cells the raw A* path itself
-- used are always allowed whatever their edge (see _smooth). On the module so
-- steering can read the same number.
-- It is the FLOOR under _smooth's real bar, which is per segment: the
-- smallest edge of the raw cells a shortcut replaces. The edge map is whole
-- rings of 2 yd capped at EDGE_CAP_YD, so a walkable cell reads 2 (wall
-- within one ring) or 4 -- MEASURED on 617, 842 and 5304 cells -- and 2.0
-- alone passes every walkable cell.
local PATH_CLEAR_YD = 2.0
ArenaNav.PATH_CLEAR_YD = PATH_CLEAR_YD
ArenaNav.EXPAND_CAP = EXPAND_CAP   -- read-only, for tests

-- === EZNAV BACKEND ========================================================
--
-- Owner 2026-08-16: "can we set a toggle in the arena settings to toggle eznav
-- on and off?" -- setting `arenapvp.eznav`, default OFF.
--
-- WHY THE SWITCH LIVES *HERE* rather than in the consumers: bot_move and
-- steering already call AA.ArenaNav (IsAvailable / IsWalkable / SnapToWalkable /
-- PathTo / _validateDest). Routing inside those four entry points means the
-- toggle changes the BACKEND with zero changes to any caller, and either backend
-- failing degrades exactly as before.
--
-- WHAT EACH BACKEND ACTUALLY IS:
--   pre-bake (default) -- arenamaps/*.lua, 18 maps, decoded into a
--     resident grid. Accurate and fast, but EXCLUDED from the shipped bundle
--     (tools/pack_engine.py EXCLUDE_PREFIXES, commit 1d233f5) because it pushed
--     bundle.json past GitHub's contents-API ceiling. So on a CUSTOMER install
--     this backend has no data and IsAvailable() is false -- they navigate with
--     no mesh at all today.
--   EZNav -- aa/systems/eznav.lua, reads the raw Detour .mmtile files live from
--     <WoW>/_retail_/Arena Maps/ (480 tiles + 18 .mmap headers staged there).
--     Nothing to bundle, so it works on a customer install where the pre-bake
--     cannot. This is the reason to want the toggle at all.
--
-- *** PATHING IS DELIBERATELY NOT ROUTED. *** EZNav's GeneratePath is
-- ASYNCHRONOUS (coroutine + callback, eznav.lua:1293) and Steering:MoveTo needs
-- waypoints returned synchronously. Under EZNav, PathTo returns nil, which
-- steering already handles by falling back to a straight line -- acceptable at
-- arena scale, where the mesh earns its keep on SNAP and WALKABLE (not steering
-- onto a ledge) rather than on long routes. Wiring async pathing is a separate
-- job; do not bolt it in here.
-- Announce the active backend ONCE per map, so "is EZNav actually on?" is
-- answerable from aa.log instead of needing a bridge probe. Owner 2026-08-16:
-- "i see no prints though" -- there were none, which was an oversight: a switch
-- with no observable effect is indistinguishable from a broken one.
local announcedFor = nil
local function announce(on, mapId)
    if announcedFor == mapId then return end
    announcedFor = mapId
    -- Which nav backend answered is diagnostic, not a milestone the player
    -- cares about; the ring keeps it for the log viewer.
    AA.Log:Debug("ArenaNav", "backend: %s (map %s)",
        on and "EZNav (live .mmtile)" or "pre-baked grid", tostring(mapId or "?"))
end

-- === EZNAV DIAGNOSTICS ====================================================
--
-- Owner 2026-08-16: "can we add debugging to eznav though? i dont see anything
-- about it".
--
-- COUNTERS AND A PERIODIC SUMMARY, deliberately NOT a line per call. These are
-- the hottest paths in the movement system -- IsWalkable runs per candidate
-- spot, IsAvailable per _validateDest and per MoveTo -- and the owner is
-- reporting FPS trouble in the same session. Logging every call would be its own
-- performance bug and would bury the log besides.
--
-- Incrementing an integer is free; the summary is one line every SUMMARY_EVERY
-- seconds, and only while something actually happened.
local ezStats = {
    avail = 0, availHit = 0, availCached = 0, availNoPos = 0, availErr = 0,
    walk = 0, walkHit = 0, walkExact = 0,
    snap = 0, snapHit = 0,
    fellBack = 0,
    at = 0,
}
local SUMMARY_EVERY = 10

local function ezSummary()
    local now = (GetTime and GetTime()) or 0
    if ezStats.at == 0 then ezStats.at = now; return end
    if (now - ezStats.at) < SUMMARY_EVERY then return end
    ezStats.at = now
    local total = ezStats.avail + ezStats.walk + ezStats.snap
    if total == 0 then return end
    AA.Log:Debug("EZNav",
        "%ds: avail %d (%d yes, %d cached, %d skipped-no-position, %d threw) | walkable %d (%d yes, %d exact-hit) | snap %d (%d hit) | fell back to pre-bake %d",
        SUMMARY_EVERY,
        ezStats.avail, ezStats.availHit, ezStats.availCached, ezStats.availNoPos, ezStats.availErr,
        ezStats.walk, ezStats.walkHit, ezStats.walkExact,
        ezStats.snap, ezStats.snapHit, ezStats.fellBack)
    ezStats.avail, ezStats.availHit, ezStats.availCached, ezStats.availNoPos = 0, 0, 0, 0
    ezStats.availErr = 0
    ezStats.walk, ezStats.walkHit, ezStats.walkExact = 0, 0, 0
    ezStats.snap, ezStats.snapHit, ezStats.fellBack = 0, 0, 0
end

-- Published so a probe or /run can read live counters without waiting for the
-- summary window.
function ArenaNav:EZStats() return ezStats end

-- Current instance map id, memoised for a second.
--
-- eznavOn() is consulted on EVERY point query -- IsAvailable, IsWalkable,
-- FloorZ, EdgeDist -- so it must be free. GetInstanceInfo is a real API call, so
-- it is asked at most once a second; the map cannot change more often than that
-- without a loading screen, which takes far longer.
--
-- READS THE SAME SOURCE AS EVERYTHING ELSE. This used to call bare
-- GetInstanceInfo() and take its 8th return, while _mapId (below, and the
-- grid loader) is set from AA.GetMapID() -- which PREFERS the unlocker's own
-- _G.GetMapID and only falls back to Unlock(GetInstanceInfo). Two different
-- sources compared with ==, so whenever they disagreed the "is a grid already
-- resident for this map" test could never match: eznavOn stayed true forever
-- and we paid EZNav's 3.27 ms/query on a map with a free grid loaded.
--
-- It was also the unlaundered-compare hazard the charter warns about: only the
-- READ was pcall'd, and the `==` at the call site ran on a value that can be
-- SECRET under this build's taint. AA.GetMapID launders through tonumber
-- inside its own pcall, so the number that comes back here is always safe to
-- compare.
local curMapId, curMapAt = nil, -1
local function currentMapId()
    local t = (GetTime and GetTime()) or 0
    if curMapAt >= 0 and (t - curMapAt) < 1.0 then return curMapId end
    local id
    pcall(function() id = AA.GetMapID and AA.GetMapID() end)
    if type(id) ~= "number" or id <= 0 then id = nil end
    curMapId, curMapAt = id, t
    return id
end

-- === WHICH BACKEND, AND WHY THE PRE-BAKE WINS =============================
--
-- The toggle USED to force EZNav outright: this returned true whenever the
-- config was set, and every caller below checks it FIRST. So on a map with a
-- perfectly good cropped grid resident, every point query still went through
-- EZNav at 3.27 ms instead of the grid's 0.0 ms.
--
-- MEASURED live 2026-09-04, map 1825 (grid resident, 31.5 KB, cropped): SLOW
-- TICK 1016 ms against a ~100 ms budget, tagged "staying with the team; heavy
-- LoS/positioning", with the client freezing mid-arena. The per-query costs are
-- recorded further down this file: IsWalkable 3.27 ms, EdgeDist 80.87 ms,
-- _validateDest 88.95 ms, _teamHoldPoint 97.49 ms PER TICK. That is the same
-- freeze the owner reported on 2026-08-23, reproduced by flipping this switch.
--
-- The plan of record (docs/superpowers/plans/2026-08-11-arena-movement.md,
-- section 2, option 1) says priority was inverted to "prefer the resident pre-bake,
-- fall through to EZNav". The CODE never did that -- only IsAvailable had a
-- fallback, and it ran the wrong way round: EZNav first, grid only if EZNav
-- failed. This is the documented behaviour, finally implemented, in the one
-- place that decides it.
--
-- So: a decoded grid for THIS map wins. EZNav is what covers the maps the grid
-- cannot serve -- not yet cropped, missing from the arena-maps download, or
-- failed to decode -- and there it is worth every millisecond, because the
-- alternative is no mesh at all.
--
-- The test is two field comparisons and a memoised map id. It has to be: this
-- function is the hottest gate in the arena nav layer, and a costly check here
-- would recreate the exact problem it exists to remove.
local function eznavOn()
    if not (AA.Config and AA.Config:Get("arenapvp.eznav", false)) then return false end
    local EZ = AA.EZNav
    if not (EZ and type(EZ.SnapToMesh) == "function") then return false end

    -- Resident, decoded grid for the map we are actually standing in -> use it.
    -- _mapId is compared as well as _walk so a grid left over from the previous
    -- arena can never answer for this one.
    local id = currentMapId()
    if id and ArenaNav._mapId == id and ArenaNav._walk ~= nil then return false end

    return true
end

-- === READ THE POSITION WITH AN `if`, NEVER WITH `and` =====================
--
-- `local px, py, pz = ObjectPosition and ObjectPosition("player")` looks like a
-- nil-safe guard and is a TRUNCATION: in Lua an `and`/`or` expression is
-- adjusted to exactly ONE value in a multiple assignment, so py and pz are
-- always nil. Proven on the vendored 5.1.5:
--     local a,b,c = f and f()  -->  1  nil  nil
--     if f then a,b,c = f() end -->  1  2    3
--
-- MEASURED 2026-08-22, and this was the REAL reason arena movement never
-- worked: IsAvailable read the position that way, so it called
-- SnapToMesh(id, px, nil, 0, 2), which threw on `32 - y / TileSize` EVERY TIME.
-- The enclosing pcall swallowed it and fell through to `self._walk ~= nil`
-- (nil, since the pre-bake is not bundled) -- so IsAvailable returned false on
-- every call since the line was written, and Steering:MoveTo never once entered
-- its arena branch. The cold-tile watchdog stall was real and is fixed
-- separately, but THIS is what made availHit:0 permanent.
local function playerPos()
    if not Host.ObjectPosition then return nil end
    return Host.ObjectPosition("player")
end

-- Map id EZNav should answer for. It resolves its own internally, but the tile
-- lookups need one and a bad read must degrade to "no mesh", never to a guess.
-- One implementation, one cache: currentMapId() above already reads
-- AA.GetMapID, launders it and returns nil on a bad read, which is exactly
-- this contract. Kept as a name because the tile lookups read better for it.
local function ezMapId()
    return currentMapId()
end

-- === LOAD / UNLOAD ========================================================

-- true once a grid is decoded and resident (AA.ArenaNav._walk ~= nil), or when
-- the EZNav backend is on and has a tile under the player.
-- CACHED. IsAvailable is called by _validateDest and Steering:MoveTo, i.e. many
-- times per tick, and the EZNav answer used to run a full SnapToMesh with an
-- 8-yard radius EVERY TIME. SnapToMesh falls back to a spiral search at 0.5yd
-- steps and 8 directions per ring, so a miss costs on the order of a hundred
-- polygon lookups -- per call. That was the arena FPS drop, and pre-warming the
-- tiles did nothing for it because the cost is compute, not disk.
--
-- "Does this map have mesh under the player" does not change frame to frame, so
-- it is answered once and re-checked on a timer / map change.
local availCache = { mapId = nil, at = 0, val = false }
local AVAIL_TTL = 3.0

-- === TILE WARMING ==========================================================
--
-- Cold tiles are no longer decoded by whoever happens to ask first
-- (eznav.lua "DEFERRED COLD-TILE LOADING"), so something has to actually do
-- that work. IsAvailable is the right driver: bot_move and steering already
-- call it every tick while the bot is running, and it is exactly the moment we
-- know the map id and the player's position.
--
-- Throttled and budgeted, because "called every tick" is precisely why the old
-- synchronous decode was so expensive. PUMP_MS is well under one frame at
-- 60 fps (16.7 ms), and the pump runs inside a coroutine, so checkYield can
-- suspend a long stitch and finish it next tick instead of stalling this one.
local lastPumpAt = 0
local PUMP_EVERY = 0.05
local PUMP_MS = 4.0

local function pumpWarm(now, id, px, py)
    local EZ = AA.EZNav
    if not (EZ and EZ.PumpWarm) then return end
    if (now - lastPumpAt) < PUMP_EVERY then return end
    lastPumpAt = now
    if EZ.RequestTilesAround then pcall(EZ.RequestTilesAround, id, px, py) end
    pcall(EZ.PumpWarm, PUMP_MS)
end

-- === THE WARMER MUST NOT DEPEND ON A CALLER ===============================
--
-- Driving the pump only from IsAvailable was not enough. MEASURED in a live
-- arena, map 1911, immediately after this landed: `avail:3` in a whole 10 s
-- summary window, with `queued` and `deferred` climbing while `loaded` stayed
-- at 1 -- the queue never drained, so the tile under the player never became
-- resident and IsAvailable stayed false. Loading one tile is ~55 ms of work,
-- i.e. roughly a dozen pumps; at three calls per ten seconds it would never
-- finish.
--
-- The reason is structural: IsAvailable is only called while something is
-- ASKING to move, and movement can be toggled off (or simply idle during the
-- prep phase). That is exactly backwards -- the prep phase behind the gates is
-- when there is time to spare and precisely when the tiles must be made ready,
-- because the instant the gates open is when the healer has to chase.
--
-- So warming runs on its own ticker, arena-gated, independent of whether the
-- bot is running or moving. PumpWarm returns immediately when the queue is
-- empty, so the idle cost is a table check every 0.1 s.
local warmTicker = nil
local function startWarmTicker()
    if warmTicker or not (C_Timer and C_Timer.NewTicker) then return end
    warmTicker = C_Timer.NewTicker(0.1, function()
        -- Arena-only: outside one, the Arena Maps tiles for the current map do
        -- not exist, and queueing them would just churn through missingTiles.
        local okI, kind = pcall(function() local _, t = IsInInstance(); return t end)
        if not okI or kind ~= "arena" then return end

        local id = ezMapId()
        if not id then return end
        local px, py = playerPos()
        if not px or not py then return end

        -- === CAPTURE RUNS EVEN WITH THE BOT STOPPED ======================
        --
        -- NotePlayed used to be called only from BotMove:_tick, which returns
        -- immediately unless `self._active` -- so collecting crop centres
        -- required letting the bot DRIVE the character. That is backwards: the
        -- owner wants to queue arenas to harvest centres precisely when
        -- movement is off and cannot walk him off a ledge.
        --
        -- It is a read plus two comparisons, so it costs nothing to do here,
        -- and it is ahead of every early-return below for the same reason.
        pcall(function() ArenaNav:NotePlayed(id, px, py) end)

        -- A grid decode in flight takes priority over tile warming: until it
        -- finishes there is no pre-bake mesh at all, and it is bounded work
        -- that ends, where warming is continuous.
        if ArenaNav:PumpDecode() then return end

        if not eznavOn() then return end
        local EZ = AA.EZNav
        if not (EZ and EZ.PumpWarm) then return end
        if EZ.RequestTilesAround then pcall(EZ.RequestTilesAround, id, px, py) end
        pcall(EZ.PumpWarm, PUMP_MS)
    end)
end

function ArenaNav:IsAvailable()
    if eznavOn() then
        local ok, has = pcall(function()
            local id = ezMapId()
            if not id then return false end
            announce(true, id)
            local now = (GetTime and GetTime()) or 0
            ezStats.avail = ezStats.avail + 1
            ezSummary()
            if availCache.mapId == id and (now - availCache.at) < AVAIL_TTL then
                ezStats.availCached = ezStats.availCached + 1
                if availCache.val then ezStats.availHit = ezStats.availHit + 1 end
                -- Keep warming even while the answer is cached: the player is
                -- moving, and the tile we will need next is the one ahead.
                local wx, wy = playerPos()
                if wx and wy then pumpWarm(now, id, wx, wy) end
                return availCache.val
            end
            -- === READ THE POSITION FIRST, AND NEVER CACHE A FAILED READ ====
            --
            -- This block used to stamp availCache (mapId, at, val=false) and
            -- THEN read the position, returning early on nil. So a single
            -- unreadable read latched "this map has no navmesh" for a whole
            -- AVAIL_TTL, and every Steering:MoveTo inside that window fell
            -- through to the non-arena branch and was refused with a WARN.
            --
            -- MEASURED, aa.log 2026-08-21 (owner: "why do i get a failed force
            -- move to with steering in arena???"). Eleven refusal bursts, each
            -- about one TTL long. TEN of them begin on the tick after
            --     [BotCast] movement form (2645) -> speed
            -- which is Ghost Wolf; the other two begin on the first probe after
            -- a map change. Both are precisely the moments a position read is
            -- unreliable -- a shapeshift swaps the player object, and at zone-in
            -- it is not there yet. The same log shows the destinations going to
            -- near-origin junk ((-2, 8), (5, 6)) in those same windows, which is
            -- the same unreadable-position problem seen from the other end.
            --
            -- THE MESH WAS NEVER THE PROBLEM. Probed live through the agent
            -- bridge at the exact coordinates of the refused calls, at the exact
            -- radius 2 used here:
            --     SnapToMesh(1505, -2021, 6612, z, 2) -> (-2021.0, 6612.0, 13.0)
            -- and Arena Maps/1505_35_19.mmtile reads back 981836 bytes. So this
            -- was a cache poisoned by a transient, not missing navmesh.
            --
            -- A failed read is evidence about the READ, never about the MAP.
            -- It now leaves the cache untouched and reports what we last knew.
            local px, py, pz = playerPos()
            if not px or not py then
                ezStats.availNoPos = (ezStats.availNoPos or 0) + 1
                if availCache.mapId == id then return availCache.val end
                return false
            end

            -- A header alone is not enough -- a map can have a .mmap and no tile
            -- covering where we stand, and answering true there would have
            -- _validateDest reject every goal.
            --
            -- === COMMIT ONLY ON AN ANSWER, AND COMMIT ALL THREE TOGETHER ====
            --
            -- This used to stamp (mapId, at) here and assign `val` on the NEXT
            -- line, from a bare SnapToMesh call. When that call THREW, the
            -- enclosing pcall swallowed it -- with the timestamp already
            -- refreshed and `val` still holding its previous answer. Every call
            -- for the next AVAIL_TTL was served that stale false, and the retry
            -- after it re-stamped the same way. A latch, not a cache.
            --
            -- MEASURED live, map 2563, 2026-08-22 (AA 2.178.1): EZStats read
            -- avail:46 availCached:46 availHit:0 -- IsAvailable had never once
            -- returned true, so Steering:MoveTo never entered its arena branch
            -- and every one of 1,515 movement commands that session was refused.
            -- The healer stood still. The mesh was never the problem: the same
            -- radius-2 snap answered in 3.8 ms once the tile was resident, and
            -- only threw ("eznav.lua:452: script ran too long", 192 ms) while
            -- decoding a cold tile inline.
            --
            -- This is the SAME defect the block above fixed for the position
            -- read. A throw is evidence about the CALL, never about the MAP --
            -- so leave the cache exactly as it was and report what we last
            -- knew. The next call then re-evaluates immediately instead of
            -- being told "this map has no navmesh" for a whole TTL.
            --
            -- Radius 2, not 8: this only has to answer "is there mesh here at
            -- all", and cold loads are deferred by eznav.lua now, so the call
            -- is cheap or it is nil -- never a stall.
            -- Warm BEFORE snapping, so the tile underfoot is resident by the
            -- time the snap asks for it rather than one tick later.
            pumpWarm(now, id, px, py)

            -- === "NOT LOADED YET" IS NOT "NO MESH" =========================
            --
            -- With cold loads deferred, a snap over an unloaded tile returns
            -- nil -- identical in shape to a genuine "there is no mesh here"
            -- and opposite in meaning. Caching that false would blind arena
            -- movement for a full AVAIL_TTL at exactly the worst moment: the
            -- gates opening, which is both a map change (nothing resident) and
            -- the instant the healer must chase the team.
            --
            -- So while the tile underfoot is still loading, commit nothing and
            -- report what we last knew. The pump above is already loading it,
            -- and the next tick asks again.
            local EZ = AA.EZNav
            if EZ.IsPositionTileResident
                and not EZ.IsPositionTileResident(id, px, py) then
                ezStats.availWarming = (ezStats.availWarming or 0) + 1
                if availCache.mapId == id then return availCache.val end
                return false
            end

            local okSnap, snapped = pcall(AA.EZNav.SnapToMesh, id, px, py, pz or 0, 2)
            if not okSnap then
                ezStats.availErr = (ezStats.availErr or 0) + 1
                if availCache.mapId == id then return availCache.val end
                return false
            end

            availCache.mapId, availCache.at, availCache.val = id, now, snapped ~= nil
            if availCache.val then ezStats.availHit = ezStats.availHit + 1 end
            return availCache.val
        end)
        if ok and has then return true end
        -- EZNav on but unusable here -> fall through to the pre-bake rather than
        -- reporting "no mesh" when a baked grid is sitting right there.
    end
    return self._walk ~= nil
end

function ArenaNav:Unload()
    self._mapId = nil
    self._g = nil
    self._walk = nil
    self._z = nil
    self._edge = nil
    self._region = nil
    self._regionN = nil
    self._dropTo = nil
    self._regionOverflow = nil
    self._derivedFrom = nil
    self._fp = nil
    self._reachMemo = nil
    -- A half-run search holds cell ids of THIS grid; resumed against the next
    -- map it would follow cameFrom chains through cells that mean nothing
    -- there. LoadForMap goes through here for every new map, so this covers it.
    self._job = nil
    self._pathFail = nil
    self._avoidHit = nil
end

-- Decode AA.ArenaNavData[mapId] (v3: `walk` RLE bitmap + `z` RLE height
-- samples) into self._walk (a flat "1"/"0" string, one char per walk cell,
-- index cx*h+cy+1) and self._z (a flat int array, index zi*zh+zj+1). Not
-- pcall-wrapped itself -- LoadForMap wraps the whole decode so a malformed
-- data table degrades to "no grid" instead of a half-built cache.
--
-- `walk` is w columns (cx order) separated by ';'. Each column is
-- comma-separated run lengths alternating NON-walkable/walkable, starting
-- with non-walkable (a leading 0-length run is implicit if the column starts
-- walkable... in practice the bake always emits a leading count, possibly 0
-- -- string.rep("x", 0) is "" so a 0-length run is harmless here). Runs in a
-- column sum to exactly h.
--
-- `z` is space-separated "count:value" RLE pairs, value = floor height * 10,
-- flattened row-major with zi (0..zw-1) outer and zj (0..zh-1) inner.
-- === DECODE YIELDS -- THE BIGGEST ARENAS USED TO BE UNLOADABLE ===========
--
-- Expanding the RLE is one long stretch of straight-line work, and WoW's script
-- watchdog kills it partway on the largest maps. Measured on the vendored
-- 5.1.5 against the shipped grids (desktop, no watchdog, so these are the
-- LOWER bound for in-client cost):
--
--     617    9,312 cells      0 ms        2547  1,497,440    48 ms
--     1134   409,240         16 ms        2509  2,889,936   166 ms
--     2759   1,144,900       29 ms        1911  2,940,711   128 ms
--     980    1,705,928       96 ms        1505  3,427,748   163 ms
--     1672   1,787,569      102 ms        1825  4,423,111   246 ms
--     2373   8,253,720      167 ms        2563  5,680,390   121 ms
--
-- Five of the nineteen shipped maps -- 1505, 1825, 1911 (Mugambala), 2373,
-- 2563 -- threw "script ran too long" in the client and were latched as
-- permanently failed, which is 5.26 MB of the 9.10 MB payload that could never
-- load. Owner on Mugambala, 2026-08-17: "this map the bot really struggles on".
--
-- None of that needed a smaller grid; it needed the work spread over frames.
-- The body below is UNCHANGED in what it produces -- same walk string, same z
-- array, same asserts -- it just yields when it has held the CPU too long,
-- provided it is running inside a coroutine. Outside one, yieldSlice() is a
-- no-op and this behaves exactly as it always did, so the synchronous path and
-- the offline tests keep working.
local DECODE_BUDGET_MS = 8
local decodeSliceAt = 0

local function yieldSlice()
    if not coroutine.running() then return end
    local nowMs = debugprofilestop and debugprofilestop() or nil
    if not nowMs then return end
    if (nowMs - decodeSliceAt) > DECODE_BUDGET_MS then
        coroutine.yield()
        decodeSliceAt = debugprofilestop()
    end
end

-- === EDGE DISTANCE IS A PROPERTY OF THE GRID, SO BUILD IT ONCE ===========
--
-- EdgeDist used to answer every query with a Chebyshev ring search (now
-- _edgeDistRing), and the A* asks it for every neighbour it scores -- the
-- per-search edgeMemo existed only to stop that being paid eight times per
-- cell. The answer depends on nothing but the walk mask, so it is computed here
-- once per map and every later query is one string.byte.
--
-- The value is the ring search's answer exactly: r = the Chebyshev distance in
-- cells to the nearest blocked or off-grid cell (0 on a blocked cell), capped
-- at capR. One byte per cell at the walk string's index cx*h+cy+1.
--
-- HOW -- ON RUNS, NOT CELLS. "Distance >= k" means the square of radius k-1
-- around the cell is all in-grid walkable floor, and that test separates: shrink
-- every walkable run in a column by k-1 at both ends (the rows just outside the
-- grid count as blocked, so a run touching the border shrinks off it too), then
-- intersect the shrunk runs of columns cx-(k-1)..cx+(k-1) (an off-grid column
-- is empty). Doing that for k = 1..capR gives nested interval sets, and a
-- cell's distance is how many of them contain it. Every step is interval
-- arithmetic on the column's runs, and the output is written a segment at a
-- time with string.rep, so the cost follows the number of runs, not cells.
--
-- MEASURED desktop 5.1.5, 2026-10-26, arenamaps/ as cropped, whole decode
-- without -> with the edge map (and decode slices at the 8 ms budget):
--     1134     92,112 cells     8 ->  19 ms
--     1552    645,612          44 ->  95 ms   ( 6 -> 12 slices)
--     1672  1,787,569          90 -> 203 ms   (10 -> 21 slices)
--     2373  8,253,720         187 -> 361 ms   (16 -> 35 slices)
-- Paid once per map, in slices, behind the gates. What it buys, same harness,
-- 40 routes per map, byte-identical paths: A* total 1032 -> 403 ms on 2547,
-- 1009 -> 367 ms on 2759, 2446 -> 935 ms on 1134.
-- A first version did it per cell (a column distance pass, then a min over the
-- 2*capR+1 neighbouring columns): exact, but it added 3.5 s to map 2373 -- ~450
-- slices before the grid is usable. A multi-source BFS would be worse still: a
-- distance table and a queue the size of the grid.
-- Yields every 32 columns like the walk expansion above.

-- Walkable runs of one column as a flat {s1, e1, s2, e2, ...} list of
-- half-open row intervals, shrunk by r at both ends (r = 0: as is).
local function shrinkRuns(runs, r)
    if r == 0 then return runs end
    local out, n = {}, 0
    for i = 1, #runs, 2 do
        local s, e = runs[i] + r, runs[i + 1] - r
        if s < e then out[n + 1] = s; out[n + 2] = e; n = n + 2 end
    end
    return out
end

local function intersectRuns(a, b)
    local out, n = {}, 0
    local i, j = 1, 1
    while i <= #a and j <= #b do
        local s = a[i] > b[j] and a[i] or b[j]
        local e = a[i + 1] < b[j + 1] and a[i + 1] or b[j + 1]
        if s < e then out[n + 1] = s; out[n + 2] = e; n = n + 2 end
        if a[i + 1] < b[j + 1] then i = i + 2 else j = j + 2 end
    end
    return out
end

local EMPTY_RUNS = {}

-- Walkable runs per column, straight off the walk string: string.find does
-- the scanning in C. A match can span a column boundary (the string is the
-- columns end to end), so split it there. runs[cx] = {s1, e1, s2, e2, ...},
-- half-open row intervals, sorted. Shared by buildEdgeMap and buildRegions.
local function columnRuns(walk, w, h)
    local runs = {}
    for cx = 0, w - 1 do runs[cx] = {} end
    local pos, found = 1, 0
    while true do
        local a, b = string.find(walk, "1+", pos)
        if not a then break end
        pos = b + 1
        found = found + 1
        if (found % 4096) == 0 then yieldSlice() end
        while a <= b do
            local cx = math.floor((a - 1) / h)
            local colEnd = (cx + 1) * h
            local e = (b < colEnd) and b or colEnd
            local list = runs[cx]
            list[#list + 1] = a - 1 - cx * h
            list[#list + 1] = e - cx * h
            a = e + 1
        end
    end
    yieldSlice()
    return runs
end

-- BUMP DERIVED_V WHEN THIS CHANGES. The shipped arenamaps carry this
-- output baked (bake_derived.lua) and _decode trusts a block whose version
-- and fingerprint match -- the fingerprint covers the input grid and the
-- rule constants, not this code. Change what this computes and leave
-- DERIVED_V alone, and every map keeps loading the old answer silently. Bump
-- it, then re-run tools/arena_nav/bake_derived.lua.
local function buildEdgeMap(walk, w, h, capR)
    local CH = {}
    for r = 0, capR do CH[r] = string.char(r) end

    local runs = columnRuns(walk, w, h)

    -- shrunk[r][cx] for r = 0..capR-1, built once per radius.
    local shrunk = { [0] = runs }
    for r = 1, capR - 1 do
        local s = {}
        for cx = 0, w - 1 do
            s[cx] = shrinkRuns(runs[cx], r)
            if ((cx + 1) % 256) == 0 then yieldSlice() end
        end
        shrunk[r] = s
    end

    -- Write one column. levels[k] is the sorted interval list where distance
    -- >= k; the sets are nested, so each level-(k+1) interval sits inside one
    -- level-k interval and a single forward pointer per level walks them all in
    -- order -- no sort, no event table. depth is how many levels were non-empty.
    local levels, ptr, depth = {}, {}, 0
    local parts, pn = {}, 0
    local function fill(k, s, e)
        local pos = s
        local set = (k < depth) and levels[k + 1] or nil
        if set then
            local i = ptr[k + 1]
            while i <= #set and set[i] < e do
                local a, z = set[i], set[i + 1]
                if a > pos then pn = pn + 1; parts[pn] = string.rep(CH[k], a - pos) end
                i = i + 2
                ptr[k + 1] = i
                fill(k + 1, a, z)
                pos = z
            end
        end
        if e > pos then pn = pn + 1; parts[pn] = string.rep(CH[k], e - pos) end
    end

    local blockedCol = string.rep(CH[0], h)
    local out = {}
    for cx = 0, w - 1 do
        if #runs[cx] == 0 then
            out[cx + 1] = blockedCol
        else
            depth = 0
            for k = 1, capR do
                local r = k - 1
                local set = shrunk[r][cx]
                for dx = 1, r do
                    if #set == 0 then break end
                    local L = shrunk[r][cx - dx] or EMPTY_RUNS
                    local R = shrunk[r][cx + dx] or EMPTY_RUNS
                    set = intersectRuns(intersectRuns(set, L), R)
                end
                if #set == 0 then break end   -- nested: no deeper level either
                depth = k
                levels[k] = set
                ptr[k] = 1
            end
            parts, pn = {}, 0
            fill(0, 0, h)
            out[cx + 1] = table.concat(parts)
        end
        if ((cx + 1) % 32) == 0 then yieldSlice() end
    end
    return table.concat(out)
end

-- === REGION IDS: AN UNREACHABLE GOAL COSTS A LOOKUP, NOT A FLOOD ==========
--
-- When the goal sits on an island the start cannot reach -- the far side of a
-- wall with no door, a platform with no ramp up -- the A* finds that out the
-- slow way: it expands every cell it CAN reach until EXPAND_CAP or the time
-- budget stops it, and returns nothing. That is the most expensive answer the
-- search ever gives, and it is the one it gives for a goal it never could
-- have reached.
--
-- Whether two cells can be joined is a property of the grid alone, so it is
-- worked out here, once. The step rule is the A*'s own:
--
--     either height unknown (the 0 sentinel), or |dz| >= ABSURD_DZ  -> two-way
--     |dz| <= CLIMB_MAX                                            -> two-way
--     the higher side down by <= DROP_MAX                          -> one-way drop
--     otherwise                                                    -> no step
--
-- A region is a connected component of the TWO-WAY steps; a drop between two
-- regions is recorded as a one-way link (dropTo). A goal is reachable when it
-- is in the start's region or in one the start can fall into, transitively.
--
-- NOT THE SAME GRAPH AS THE A*. The A* compares each step against a CARRIED
-- height -- inherited over unknown cells and over ABSURD_DZ samples -- not the
-- cell's own. Two consequences, both measured:
--   * "reachable" does not promise a path: after a run of unknown cells the
--     carried height can meet a real step this rule called passable (the
--     nil-bridge case in tools/test_arena_grid_maps.lua, low -> high).
--   * "unreachable" can reject a route the A* would have returned. After an
--     ABSURD_DZ inherit the carried height is stale (MEASURED: carried 510.2
--     on a floor at -30.1, map 2759; 211.7 on 89.7, map 1911) and every later
--     step is judged against it, so the A* walks up real 13-28 yd rises. On
--     360 region-rejected pairs over 1134/2547/2759/1911/980/572 (caller z =
--     the start's floor) the old A* routed 6, every one through such a step.
--     Those routes climb cliffs; refusing them is the rule doing its job.
--
-- HOW -- ON PIECES, NOT CELLS. The heights come from the coarse z grid, one
-- sample per zstep x zstep block, so down a column the height only changes at
-- a block boundary. Each walkable run of a column is cut into PIECES: maximal
-- stretches with one height (consecutive blocks with the same stored value
-- stay one piece). Every 8-neighbour step between two cells is then a step
-- between the two pieces that hold them, and has the same answer, so the
-- graph is pieces linked to the piece below in the same run and to every
-- piece of the next column whose rows come within one of theirs. Union-find
-- over those links gives the regions. Map 2373 is 8.25M cells but ~530K
-- block-pieces before merging, and nothing here is ever per cell -- not the
-- work and not the tables: the output is written a piece at a time with
-- string.rep, like the edge map.
--
-- MEASURED desktop 5.1.5, 2026-10-26, whole decode before -> after (slices at
-- the 8 ms budget): 1134 16 -> 49 ms; 1552 91 -> 293 ms (10 -> 30); 1672
-- 190 -> 727 ms (21 -> 68); 2373 327 -> 1327 ms (33 -> 117). 2373 is ~497K
-- pieces and ~1.87M piece links; at ~0.34 us a link the cost is the size of
-- the piece graph, not overhead. What it buys: 40 region-rejected pairs per
-- map cost the old A* 673-1515 ms in total (1134, 2547, 2759, 1911); now ~0.
-- Offline baking of this output removes the decode cost.
--
-- OUTPUT -- a pure function of the decoded grid, so a later bake can store it
-- and decode can skip this:
--     region    string, 2 bytes per cell at (cx*h+cy)*2+1, big-endian id,
--               0 = not walkable. nil when the ids overflowed.
--     n         number of regions (ids 1..n, numbered in column-scan order)
--     dropTo    { [regionId] = { [lowerRegionId] = true } }
--     overflow  true when there were more than REGION_MAX regions; callers
--               then treat every cell as unknown (never as unreachable).
-- REGION_MAX is part of that output (the overflow verdict and the 2-byte id
-- width): changing it means bumping DERIVED_V and re-baking, as below.
local REGION_MAX = 65535

-- One column's pieces: ps/pe the half-open row range, pz the height in yards
-- (the same value _zAt returns for every cell of it) or false for no reading.
-- Steps through each run's z blocks without a floor per block: after the
-- first, every boundary is the next multiple of zstep.
local function columnPieces(r, cx, z, zstep, zw, zh)
    local ps, pe, pz, n = {}, {}, {}, 0
    local zi = math.floor(cx / zstep)
    local zbase = (zi < zw) and zi * zh or nil
    for k = 1, #r, 2 do
        local y, e = r[k], r[k + 1]
        local band = math.floor(y / zstep)
        local bandEnd = (band + 1) * zstep
        local runFirst = n + 1
        while y < e do
            if bandEnd > e then bandEnd = e end
            local v = false
            if zbase and band < zh then
                local raw = z[zbase + band + 1]
                if raw and raw ~= 0 then v = raw / 10 end
            end
            -- Same height as the block above, in the same run: one piece.
            if n >= runFirst and pz[n] == v then
                pe[n] = bandEnd
            else
                n = n + 1
                ps[n], pe[n], pz[n] = y, bandEnd, v
            end
            y = bandEnd
            band = band + 1
            bandEnd = bandEnd + zstep
        end
    end
    return ps, pe, pz, n
end

-- BUMP DERIVED_V WHEN THIS CHANGES. The shipped arenamaps carry this
-- output baked (bake_derived.lua) and _decode trusts a block whose version
-- and fingerprint match -- the fingerprint covers the input grid and the
-- rule constants, not this code. Change what this computes and leave
-- DERIVED_V alone, and every map keeps loading the old answer silently. Bump
-- it, then re-run tools/arena_nav/bake_derived.lua.
local function buildRegions(walk, z, w, h, zstep, zw, zh)
    local runs = columnRuns(walk, w, h)

    -- Piece ids are 1..nP in column-scan order. parent is the union-find
    -- forest (path halving; the smaller root wins, so a root is always its
    -- component's first piece); oneA[k] -> oneB[k] are the drop links. The
    -- union and the step rule are written out inline in the loops below:
    -- they run once per piece pair (~1M on map 2373), where a function call
    -- each was most of the cost.
    local parent, nP = {}, 0
    local oneA, oneB, nOne = {}, {}, 0

    local qs, qe, qz, qn, qbase = nil, nil, nil, 0, 0   -- previous column
    for cx = 0, w - 1 do
        local ps, pe, pz, n = columnPieces(runs[cx], cx, z, zstep, zw, zh)
        local base = nP
        for i = 1, n do parent[base + i] = base + i end
        nP = nP + n
        local jlo = 1
        -- rb: the root of the current piece's set, kept in hand -- every union
        -- made while it is current involves its set, so nothing else can move
        -- that root. rPrev: the same for the previous piece, still valid when
        -- the next one starts, which saves the find for the piece above.
        local rPrev = nil
        for i = 1, n do
            local s, e, zb = ps[i], pe[i], pz[i]
            local b = base + i
            local rb = b
            -- Candidates: the piece above in the same run, then every piece
            -- of the previous column whose rows [qs, qe) come within one of
            -- [s, e) -- an 8-neighbour pair iff qs <= e and s <= qe. Both
            -- lists are sorted and disjoint, so jlo only moves forward.
            local a, za, j, ra0
            if i > 1 and pe[i - 1] == s then
                a, za, ra0 = b - 1, pz[i - 1], rPrev
            else
                a = nil
            end
            if qn > 0 then
                while jlo <= qn and qe[jlo] < s do jlo = jlo + 1 end
                j = jlo
            end
            while true do
                if not a then
                    if j and j <= qn and qs[j] <= e then
                        a, za = qbase + j, qz[j]
                        j = j + 1
                    else
                        break
                    end
                end
                -- The step rule for a -> b (see REGION IDS): 0 two-way,
                -- 1 a drop a -> b, 2 a drop b -> a, 3 no step. false = no
                -- height reading, which passes.
                local rule = 0
                if za and zb then
                    local d = zb - za
                    local ad = d < 0 and -d or d
                    if ad < ABSURD_DZ and ad > CLIMB_MAX then
                        if ad > DROP_MAX then rule = 3
                        elseif d < 0 then rule = 1 else rule = 2 end
                    end
                end
                if rule == 0 then
                    local ra = ra0 or a
                    while parent[ra] ~= ra do
                        local p = parent[parent[ra]]; parent[ra] = p; ra = p
                    end
                    if ra < rb then parent[rb] = ra; rb = ra
                    elseif rb < ra then parent[ra] = rb end
                elseif rule == 1 then
                    nOne = nOne + 1; oneA[nOne] = a; oneB[nOne] = b
                elseif rule == 2 then
                    nOne = nOne + 1; oneA[nOne] = b; oneB[nOne] = a
                end
                a, ra0 = nil, nil
            end
            rPrev = rb
        end
        qs, qe, qz, qn, qbase = ps, pe, pz, n, base
        if ((cx + 1) % 32) == 0 then yieldSlice() end
    end

    -- Flatten: parent[p] becomes p's region id. Scan order makes a root the
    -- first piece of its component, so its parent is already final (an id) by
    -- the time any later piece reads it -- and every non-root's parent is an
    -- EARLIER piece, already turned into an id. One pass, no find.
    local nR = 0
    for p = 1, nP do
        local q = parent[p]
        if q == p then
            if nR >= REGION_MAX then return nil, nR, {}, true end
            nR = nR + 1
            parent[p] = nR
        else
            parent[p] = parent[q]
        end
        if (p % 4096) == 0 then yieldSlice() end
    end
    local regionOf = parent

    local dropTo = {}
    for k = 1, nOne do
        local ra, rb = regionOf[oneA[k]], regionOf[oneB[k]]
        if ra ~= rb then
            local set = dropTo[ra]
            if not set then set = {}; dropTo[ra] = set end
            set[rb] = true
        end
    end

    -- Write it out, re-deriving each column's pieces in the same order rather
    -- than keeping all of them alive. Consecutive pieces of one run in the
    -- same region go out as one string.rep.
    local ZZ = "\0\0"
    local pairStr = {}
    local blockedCol = string.rep(ZZ, h)
    local srep = string.rep
    local out, pid = {}, 0
    for cx = 0, w - 1 do
        local r = runs[cx]
        if #r == 0 then
            out[cx + 1] = blockedCol
        else
            local ps, pe, _, n = columnPieces(r, cx, z, zstep, zw, zh)
            local parts, pn, pos = {}, 0, 0
            local curId, curS = nil, 0
            for i = 1, n + 1 do
                local id, s = nil, nil
                if i <= n then id, s = regionOf[pid + i], ps[i] end
                if curId and (id ~= curId or s ~= pos) then
                    -- Flush [curS, pos) for curId.
                    local c = pairStr[curId]
                    if not c then
                        c = string.char(math.floor(curId / 256), curId % 256)
                        pairStr[curId] = c
                    end
                    pn = pn + 1; parts[pn] = srep(c, pos - curS)
                    curId = nil
                end
                if i <= n then
                    if not curId then
                        if s > pos then pn = pn + 1; parts[pn] = srep(ZZ, s - pos) end
                        curId, curS = id, s
                    end
                    pos = pe[i]
                end
            end
            if h > pos then pn = pn + 1; parts[pn] = srep(ZZ, h - pos) end
            out[cx + 1] = table.concat(parts)
            pid = pid + n
        end
        if ((cx + 1) % 32) == 0 then yieldSlice() end
    end
    return table.concat(out), nR, dropTo, false
end

-- === BAKED DERIVED MAPS: MEASURE ONCE, OFFLINE ============================
--
-- The edge map and the region ids are pure functions of the grid, and building
-- them is most of the decode (2373: 187 -> 1327 ms with both). So
-- tools/arena_nav/bake_derived.lua runs THIS decode offline and stores the
-- output in the map file as `derived`; when it is present and current, _decode
-- unpacks it and skips both builds. Absent, unknown version, stale or damaged
-- -> derive exactly as before, so an old grid still loads and paths unchanged.
--
--   derived = { v = 1, fp = <fingerprint>, edge = <runs>, region = <runs>,
--               regionN = N, dropTo = {...}, overflow = bool }
--
-- STALENESS -- fp. The derivation reads w, h, cell, zstep, zw, zh, the walk
-- runs, the z samples and the step-rule constants; the fingerprint is all of
-- them (plus ox, oy). The walk and z parts are a polynomial hash mod a prime
-- over every run count and every z count/value, taken inside the RLE loops
-- above, which parse each of those numbers anyway -- so the hash covers EVERY
-- number in the file, not a sample, and any one number changed by any amount
-- changes it (31^k is never 0 mod a prime). A z pair goes in as one term,
-- cnt*65599 + val, so the loop pays one % per pair, not two. MEASURED
-- 2026-10-26 on 2373 (80K walk runs, 122K z pairs), best of 10: +1-2 ms on
-- the walk loop, +4 ms on the z loop (two % per pair was +6). A strided sample
-- of the raw strings costs about the same and misses most single-byte edits.
-- Every intermediate stays below 2^53, so the bake's lua.exe and the client
-- compute the same integers whatever their float rounding. Formatting-only edits
-- ("05" for "5") do not change it, and do not change what is derived either.
-- A later z rewrite (plan Tasks 8/9) therefore invalidates the block and the
-- maps are derived from the new z until the tool is re-run.
--
-- ENCODING -- runs, ASCII. Both maps are long runs in the walk string's cell
-- order (column-major). A run is a token: the value in base 26, most
-- significant digit first, every digit lower case (a = 0) except the last,
-- which is upper case (A = 0) -- so it ends itself and small values are one
-- letter (an edge value, region 0 = blocked) -- then the count in decimal,
-- omitted when 1: "C" one cell of 2, "A40" forty of 0, "bK7" seven cells of
-- region 36. Tokens go in chunks of ~DERIVED_CHUNK_CELLS cells
-- separated by ','. Unpacking is string.gsub per chunk with a TABLE
-- replacement, so tokenising and copying stay in C; the table fills itself
-- (__index) the first time it meets each distinct token -- 2195 edge and 8586
-- region tokens on 2373, against 148K and 103K token uses.
--
-- MEASURED desktop 5.1.5, 2026-10-26, building both maps -> unpacking them:
--     2373  8,253,720 cells   1249 -> 125-148 ms   (whole decode ~1300 -> ~300 ms)
--     1672  1,787,569          701 ->  58 ms       (whole decode  ~730 -> ~160 ms)
--     1552    645,612          295 ->  27 ms
--     559/562 619,369          ~140 -> ~10 ms;  the ~90K-cell maps ~45 -> 2-5 ms
-- What is left on the big two is the output itself: the strings are 1 + 2
-- bytes per cell, 24.8 MB on 2373, and Lua 5.1 copies each byte a few times
-- building them (variants tried -- bigger/smaller chunks, long runs as their
-- own chunk, 32/64-way concat -- all landed within 10% of this). Cropping 2373
-- to its arena is the real fix for that map. Yields after every cat16 and
-- every 8 chunks; the longest slice left is the one final concat of the map
-- (9-11 ms on 2373's 16.5 MB region string, which cannot be split).
--
-- DERIVED_V is the version of what buildEdgeMap / buildRegions COMPUTE, not
-- just of this block's layout. The fingerprint covers the input grid and the
-- rule CONSTANTS (EDGE_CAP_YD, CLIMB_MAX, DROP_MAX, ABSURD_DZ), but not the
-- builders' code or REGION_MAX: a change to either must bump it, or the baked
-- blocks keep answering for the old code.
local DERIVED_V = 1
local DERIVED_CHUNK_CELLS = 4096          -- the bake's chunk size; unpack does not depend on it
local FP_MOD = 4294967291                 -- largest prime below 2^32; acc*31+n stays exact in a double

-- The fingerprint string _decode compares with derived.fp. walkHash/zHash come
-- from the RLE loops in _decode. Every field goes out as a whole number with
-- %.0f: "%d" casts to a C long, 32 bits on Windows, which the hashes overflow,
-- and "%.17g" of a fraction is the one place two C runtimes (the offline
-- lua.exe that bakes, the client that checks) could print differently --
-- a mismatch there would silently throw every block away.
-- Fractions (origin, cell, the rule constants) go in as ten-thousandths.
local function fpInt(x) return string.format("%.0f", x) end
local function fpFrac(x) return fpInt(math.floor(x * 10000 + 0.5)) end
local function derivedFingerprint(data, walkHash, zHash)
    return table.concat({
        fpInt(data.w), fpInt(data.h), fpInt(data.zstep or 0), fpInt(data.zw), fpInt(data.zh),
        fpFrac(data.ox or 0), fpFrac(data.oy or 0), fpFrac(data.cell or 0),
        "w" .. fpInt(walkHash), "z" .. fpInt(zHash),
        fpFrac(EDGE_CAP_YD), fpFrac(CLIMB_MAX), fpFrac(DROP_MAX), fpFrac(ABSURD_DZ),
    }, ",")
end

-- Sixteen strings in one concat: one allocation and one copy for all of them,
-- where table.concat's buffer re-copies a growing tower (MEASURED: 148K pieces
-- into 8.25 MB, table.concat 32 ms, this 23 ms).
local function cat16(t, i)
    return t[i] .. t[i + 1] .. t[i + 2] .. t[i + 3] .. t[i + 4] .. t[i + 5]
        .. t[i + 6] .. t[i + 7] .. t[i + 8] .. t[i + 9] .. t[i + 10] .. t[i + 11]
        .. t[i + 12] .. t[i + 13] .. t[i + 14] .. t[i + 15]
end

-- A ragged last group is padded with "" rather than handed to table.concat:
-- at the top that group is the whole map, and table.concat took 15 ms there.
local function bigConcat(parts, n)
    while n > 1 do
        for k = n + 1, n + 15 - (n - 1) % 16 do parts[k] = "" end
        local out, m = {}, 0
        for i = 1, n, 16 do
            m = m + 1
            out[m] = cat16(parts, i)
            yieldSlice()   -- one cat16 near the top is megabytes of copying
        end
        parts, n = out, m
    end
    return parts[1] or ""
end

-- A token's value: base-26 letters, see ENCODING.
local function tokenValue(letters)
    local v = 0
    for i = 1, #letters - 1 do v = v * 26 + (string.byte(letters, i) - 97) end
    return v * 26 + (string.byte(letters, #letters) - 65)
end

-- Expand one encoded map. unitOf(value) -> the cell's bytes, or nil for a
-- value out of range (then `bad` is set and the caller rejects the block --
-- no pcall here, the decode yields). Anything that is not a token passes
-- through gsub unchanged and fails the caller's length check.
local function expandRuns(enc, unitOf)
    local bad = false
    local cache = setmetatable({}, { __index = function(t, tok)
        local letters, count = string.match(tok, "^(%a+)(%d*)$")
        local unit = unitOf(tokenValue(letters))
        local s = ""
        if unit then
            s = string.rep(unit, tonumber(count) or 1)
        else
            bad = true
        end
        t[tok] = s
        return s
    end })
    local gsub = string.gsub
    local out, n = {}, 0
    for chunk in string.gmatch(enc, "[^,]+") do
        n = n + 1
        out[n] = (gsub(chunk, "%l*%u%d*", cache))
        if (n % 8) == 0 then yieldSlice() end
    end
    return bigConcat(out, n), bad
end

local EDGE_UNIT = {}
for v = 0, 255 do EDGE_UNIT[v] = string.char(v) end

local function regionUnit(v)
    if v > REGION_MAX then return nil end
    return string.char(math.floor(v / 256), v % 256)
end

-- The baked block -> edge, region, regionN, dropTo, overflow, exactly as the
-- builds return them; nil when the block is malformed or the wrong size.
local function unpackDerived(d, w, h)
    if type(d.edge) ~= "string" or type(d.regionN) ~= "number"
            or type(d.dropTo) ~= "table" or type(d.overflow) ~= "boolean" then
        return nil
    end
    local edge, bad = expandRuns(d.edge, function(v) return EDGE_UNIT[v] end)
    if bad or #edge ~= w * h then return nil end
    if d.overflow then return edge, nil, d.regionN, d.dropTo, true end
    if type(d.region) ~= "string" then return nil end
    local region
    region, bad = expandRuns(d.region, regionUnit)
    if bad or #region ~= 2 * w * h then return nil end
    return edge, region, d.regionN, d.dropTo, false
end
ArenaNav._unpackDerived = unpackDerived
ArenaNav._derivedFormat = { v = DERIVED_V, chunkCells = DERIVED_CHUNK_CELLS }

function ArenaNav:_decode(mapId, data)
    local w, h = data.w, data.h
    assert(type(w) == "number" and type(h) == "number", "arena_nav: bad w/h")

    decodeSliceAt = debugprofilestop and debugprofilestop() or 0

    local cols = {}
    local n = 0
    local walkHash = 0   -- see BAKED DERIVED MAPS: every run, and each column's run count
    for col in string.gmatch(data.walk or "", "[^;]+") do
        n = n + 1
        local parts = {}
        local pn = 0
        local walkable = false
        for run in string.gmatch(col, "%d+") do
            local cnt = tonumber(run)
            walkHash = (walkHash * 31 + cnt) % FP_MOD
            pn = pn + 1
            parts[pn] = string.rep(walkable and "1" or "0", cnt)
            walkable = not walkable
        end
        walkHash = (walkHash * 31 + pn) % FP_MOD
        cols[n] = table.concat(parts)
        -- Per COLUMN, not per run: a run is a few microseconds and checking the
        -- clock that often would cost more than the work.
        if (n % 32) == 0 then yieldSlice() end
    end
    assert(n == w, "arena_nav: walk column count mismatch")
    local walk = table.concat(cols)
    assert(#walk == w * h, "arena_nav: walk cell count mismatch")
    yieldSlice()

    local zw, zh = data.zw, data.zh
    assert(type(zw) == "number" and type(zh) == "number", "arena_nav: bad zw/zh")
    local z = {}
    local zi = 0
    local zHash = 0
    for cnt, val in string.gmatch(data.z or "", "(%d+):(%-?%d+)") do
        cnt = tonumber(cnt)
        val = tonumber(val)
        zHash = (zHash * 31 + cnt * 65599 + val) % FP_MOD   -- one % per pair: see fp
        for _ = 1, cnt do
            zi = zi + 1
            z[zi] = val
        end
        if (zi % 8192) < cnt then yieldSlice() end
    end
    assert(zi == zw * zh, "arena_nav: z cell count mismatch")
    yieldSlice()

    -- The edge map and region ids: from the baked block when it is current
    -- (see BAKED DERIVED MAPS), else built here -- an old packed grid gets them
    -- exactly like a new one.
    local fp = derivedFingerprint(data, walkHash, zHash)
    local baked, from = data.derived, nil
    local edge, region, regionN, dropTo, overflow
    if type(baked) ~= "table" then
        from = "absent"
    elseif baked.v ~= DERIVED_V then
        from = "version"
    elseif baked.fp ~= fp then
        from = "stale"
    else
        edge, region, regionN, dropTo, overflow = unpackDerived(baked, w, h)
        from = edge and "baked" or "corrupt"
    end
    if from ~= "baked" then
        AA.Log:Debug("ArenaNav", "map %s: baked edge/region maps %s, deriving them (%s)",
            tostring(mapId), from,
            (from == "absent" and "old grid, or not baked")
            or (from == "version" and ("block v" .. tostring(baked.v) .. ", this build reads v" .. DERIVED_V))
            or (from == "stale" and "grid or step rules changed since the bake; re-run tools/arena_nav/bake_derived.lua")
            or "block malformed or the wrong size")
        edge = buildEdgeMap(walk, w, h, math.ceil(EDGE_CAP_YD / data.cell))
        region, regionN, dropTo, overflow =
            buildRegions(walk, z, w, h, data.zstep, zw, zh)
    end

    self._mapId = mapId
    self._g = data
    self._walk = walk
    self._z = z
    self._edge = edge
    self._region = region
    self._regionN = regionN
    self._dropTo = dropTo
    self._regionOverflow = overflow
    self._derivedFrom = from   -- "baked", or why the builds ran (tests, bake tool)
    self._fp = fp
    self._reachMemo = {}
end

-- Maps whose decode threw for a real reason (corrupt data). Declared here
-- because the async driver below closes over it.
local decodeFailed = {}

-- === ASYNC DECODE DRIVER ==================================================
--
-- One decode at a time, resumed a slice per pump. While it runs the grid is not
-- resident, so IsAvailable stays false and callers degrade exactly as they do
-- on an unbaked map -- which for arena movement means EZNav or a straight line
-- for the half second it takes, during the prep phase.
local decodeJob = nil   -- { mapId, co }

function ArenaNav:_startDecode(mapId, data)
    decodeJob = { mapId = mapId }
    decodeJob.co = coroutine.create(function()
        self:_decode(mapId, data)
    end)
end

--- Resume an in-flight decode. Returns true while one is still running.
function ArenaNav:PumpDecode()
    if not decodeJob then return false end
    if coroutine.status(decodeJob.co) == "dead" then decodeJob = nil; return false end
    decodeSliceAt = debugprofilestop and debugprofilestop() or 0
    local ok, err = coroutine.resume(decodeJob.co)
    if not ok then
        -- A genuine decode error (corrupt data), not a time-out: latch it so we
        -- do not retry every tick, exactly as the synchronous path did.
        decodeFailed[decodeJob.mapId] = true
        AA.Log:Warn("ArenaNav", "grid decode failed for map %s: %s",
            tostring(decodeJob.mapId), tostring(err):gsub("^.*:%d+: ", ""))
        decodeJob = nil
        self:Unload()
        return false
    end
    if coroutine.status(decodeJob.co) == "dead" then
        -- Diagnostic. It proved the grid deadlock fix today, and the ring
        -- still records it -- but a cell count is not chat-frame material.
        AA.Log:Debug("ArenaNav", "grid ready for map %s (%d cells)",
            tostring(decodeJob.mapId),
            (self._g and self._g.w * self._g.h) or 0)
        decodeJob = nil
        return false
    end
    return true
end

function ArenaNav:IsDecoding() return decodeJob ~= nil end

-- Is a decoded grid RESIDENT for this map right now? Distinct from
-- "a grid exists on disk for it" (AA.ArenaNavData[mapId] ~= nil) and from
-- IsDecoding() -- during the async decode all three answer differently, and
-- callers deciding whether to warm the EZNav tiles need this one specifically.
function ArenaNav:IsLoadedFor(mapId)
    return (mapId ~= nil and self._mapId == mapId and self._walk ~= nil)
        and true or false
end

-- Load (and lazily decode) the grid for mapId. Cheap no-op if it is already
-- the resident map. Returns true on success; false (and unloads) if there is
-- no baked data for mapId or the decode throws.
-- Maps whose decode has already blown the script-time budget. Retrying it every
-- tick is how a failure became a per-tick cost.

function ArenaNav:LoadForMap(mapId)
    if not mapId then return false end
    if self._mapId == mapId and self._walk then return true end
    -- ALREADY KNOWN TO FAIL -- do not burn the budget again. See below.
    if decodeFailed[mapId] then return false end

    -- The arena grids are NOT delivered: they ship out-of-band (owner, 2026-08-28)
    -- as a separate arena-maps download into scripts/autoazerothV2/<flavour>/arenamaps/, and
    -- aa/core/load_engine.lua reads them off disk at boot. So AA.ArenaNavData[mapId]
    -- is populated by then, or the customer never downloaded the maps -- in which
    -- case we degrade cleanly below. Nothing to fetch here.
    local data = AA.ArenaNavData and AA.ArenaNavData[mapId]
    if not data then
        self:Unload()
        return false
    end
    -- === DECODE OFF THE HOT PATH =========================================
    --
    -- This used to decode INLINE, and on the five largest maps that throws
    -- "script ran too long" -- so 1505, 1825, 1911 (Mugambala), 2373 and 2563
    -- were latched as permanently unloadable. That is 5.26 MB of the 9.10 MB
    -- shipped grid payload which could never be used, and it is why the owner
    -- reported (2026-08-17) "this map the bot really struggles on" about
    -- Mugambala: it had no mesh there at all.
    --
    -- Nothing was wrong with the data. The work simply had to be spread over
    -- frames, which _decode now does by yielding inside a coroutine (see
    -- DECODE YIELDS above). Measured decode cost, desktop 5.1.5: 246 ms worst
    -- case (map 1825), i.e. ~31 slices at the 8 ms budget -- under a second,
    -- and it lands in the prep phase behind the gates.
    --
    -- Returns false while the decode is still running. Callers already handle
    -- that: it is the same answer they get on an unbaked map, so movement
    -- degrades to EZNav or a straight line for that half second rather than
    -- stalling the client for a quarter of a second the way the inline decode
    -- did on the maps it could finish, or failing forever on the ones it could
    -- not.
    if not decodeJob or decodeJob.mapId ~= mapId then
        self:Unload()
        self:_startDecode(mapId, data)
        AA.Log:Debug("ArenaNav", "decoding grid for map %s (%d cells) in background",
            tostring(mapId), (data.w or 0) * (data.h or 0))
    end
    self:PumpDecode()
    return (self._mapId == mapId and self._walk ~= nil) and true or false
end

-- === POINT QUERIES ========================================================

function ArenaNav:CellOf(x, y)
    local g = self._g
    if not g then return nil end
    local cx = math.floor((x - g.ox) / g.cell)
    local cy = math.floor((y - g.oy) / g.cell)
    return cx, cy
end

function ArenaNav:_cellCenter(cx, cy)
    local g = self._g
    return g.ox + (cx + 0.5) * g.cell, g.oy + (cy + 0.5) * g.cell
end

-- Internal: true if (cx,cy) is in-grid and marked walkable.
function ArenaNav:_walkable(cx, cy)
    local g = self._g
    if not (g and cx and cy) then return false end
    if cx < 0 or cx >= g.w or cy < 0 or cy >= g.h then return false end
    return string.byte(self._walk, cx * g.h + cy + 1) == 49 -- 49 = ASCII "1"
end

function ArenaNav:IsWalkable(x, y, z)
    if eznavOn() then
        ezStats.walk = ezStats.walk + 1
        local ok, res = pcall(function()
            local id = ezMapId()
            if not id then return nil end
            -- A snap that lands within a tight radius of the queried point means
            -- the point itself is on the mesh. A wider radius would answer "there
            -- is floor NEARBY", which is a different question and would let us
            -- steer onto a ledge lip -- the exact thing _validateDest exists to
            -- stop.
            -- GetPolygonAt FIRST: it is the exact-hit test with no spiral, so
            -- the common "yes, that spot is on the mesh" answer costs one
            -- lookup instead of a search. Only fall back to a tight snap when
            -- the exact test misses, which is the genuinely ambiguous case.
            local ts = AA.EZNav.Config and AA.EZNav.Config.TileSize
            if ts then
                local tx, ty = math.floor(32 - x / ts), math.floor(32 - y / ts)
                local tile = AA.EZNav.LoadTile(id, tx, ty)
                if tile and AA.EZNav.GetPolygonAt(tile, x, y, z or 0) then
                    ezStats.walkExact = ezStats.walkExact + 1
                    ezStats.walkHit = ezStats.walkHit + 1
                    return true
                end
            end
            local nx = AA.EZNav.SnapToMesh(id, x, y, z or 0, 1.0)
            if nx then ezStats.walkHit = ezStats.walkHit + 1 end
            return nx ~= nil
        end)
        if ok and res ~= nil then return res end
        -- nil result = EZNav could not answer (no tile loaded yet, bad map id).
        -- Fall through rather than returning false, which would look like "that
        -- spot is a wall" and silently block every reposition.
    end
    local ok, res = pcall(function()
        if self._walk == nil then return false end
        local cx, cy = self:CellOf(x, y)
        return self:_walkable(cx, cy)
    end)
    return ok and res or false
end

-- Floor height at (x,y), sampled from the coarse z grid. nil if off-grid (in
-- either the walk grid or the z grid) or the walk cell is not walkable.
function ArenaNav:FloorZ(x, y, z)
    local ok, res = pcall(function()
        if not self:IsAvailable() then return nil end
        return self:_zAt(self:CellOf(x, y))
    end)
    if ok then return res end
    return nil
end

-- FloorZ by CELL, for the hot loops that already hold (cx, cy): the same
-- answer FloorZ gives at that cell's centre, without the pcall closure, the
-- IsAvailable check or the world->cell round trip. Callers must already know
-- a grid is resident (the A* checks IsAvailable once, up front).
function ArenaNav:_zAt(cx, cy)
    local g, walk = self._g, self._walk
    if not (g and walk and cx and cy) then return nil end
    if cx < 0 or cx >= g.w or cy < 0 or cy >= g.h then return nil end
    if string.byte(walk, cx * g.h + cy + 1) ~= 49 then return nil end
    local zi = math.floor(cx / g.zstep)
    local zj = math.floor(cy / g.zstep)
    if zi < 0 or zi >= g.zw or zj < 0 or zj >= g.zh then return nil end
    local v = self._z[zi * g.zh + zj + 1]
    if not v then return nil end
    -- === 0 IS "NO DATA", NOT SEA LEVEL ==============================
    --
    -- tools/arena_nav/pack_lua.py:_encode_coarse_z:
    --     layers = grid.cells.get((cx, cy))
    --     if layers: seq.append(int(round(z0 * 10)))
    --     else:      seq.append(0)          <-- the sentinel
    --
    -- The coarse grid samples ONE fine cell per zstep x zstep block (2x2
    -- or 4x4, per map), so whenever that exact cell is not walkable -- a
    -- wall, a gap, a pillar -- the whole block is stored as 0, even though
    -- the cells around it are real floor. 12-35% of every shipped map is
    -- this sentinel (2547: 12.2%, 1134: 18.4%, 2759: 17.6%, 1911: 35.2%).
    --
    -- Returning it as a height of 0.0 yd is what broke arena pathing
    -- outright. MEASURED offline against the shipped grids
    -- (tools/test_arena_pathing.lua, map 2547): stepping from real floor at
    -- -280 into a 0-fill block reads as a 280-YARD cliff, the A*'s
    -- `dz <= CLIMB_MAX` test rejects it, and the walkable graph shatters --
    -- 200,000+ cells reachable by walkability alone collapse to **21**
    -- once the height rule is applied. That is why PathTo failed between
    -- two verified-walkable points 12 yards apart, and why the bot could
    -- never path back up after falling off a ledge (owner, 2026-08-23:
    -- "im happy to run OFF ledges, but we need to be able to path find
    -- back up").
    --
    -- Raising CLIMB_MAX does NOT fix it and was the wrong suspect: at 1.6,
    -- 2.5, 4 and 8 the reachable count is identically 21, because the
    -- sentinel gap is hundreds of yards wide, not a stair-sized step.
    --
    -- nil means UNKNOWN. Callers decide what to do with it; the one thing
    -- none of them may do is treat it as a measurement.
    if v == 0 then return nil end
    return v / 10
end

-- Yards to the nearest non-walkable/off-grid cell: a lookup in the edge map
-- _decode derives (buildEdgeMap), which equals the expanding Chebyshev-ring
-- search it replaced (_edgeDistRing; not shipped in the bake -- v3 dropped the
-- per-cell edge_dist field). 0 if (x,y) itself is off-grid/non-walkable
-- (never nil -- callers compare it directly). Capped at ~EDGE_CAP_YD yards;
-- returns the cap if nothing non-walkable is found within it.
-- === EDGEDIST UNDER EZNAV =================================================
--
-- `_edgeDist` below is PRE-BAKE ONLY: it walks `self._g`/`self._walk`, which do
-- not exist when EZNav is the backend, so it returned a confident **0 for every
-- point in the world**.
--
-- MEASURED live, map 1134, 2026-08-23, standing still in an arena:
--     IsWalkable(self) = true      <- we are demonstrably standing here
--     EdgeDist(self)   = 0         <- "you are on a ledge lip"
--     EdgeDist(+5yd)   = 0
--     EdgeDist(+20yd)  = 0
--     BotMove:_validateDest(self) = nil
--
-- `bot_move.lua:502` rejects any destination with `EdgeDist < LEDGE_MARGIN`
-- (1.0), so under EZNav `_validateDest` rejected EVERY goal -- including the
-- ground under the player's own feet.
--
-- THIS WAS LATENT UNTIL 2.179.2. `_validateDest` opens with
-- `if not AN:IsAvailable() then return x, y, z end`, and IsAvailable was false
-- permanently (see [NAV-16.5]), so the ledge gate never ran and every goal
-- passed through unvalidated. Fixing IsAvailable switched this path on for the
-- first time, and the healer's centroid goal started failing validation on every
-- tick -- falling through to `bot_move.lua`'s "nearest ally" fallback. Owner,
-- immediately: *"it always goes back to being in range of a single team mate,
-- meaning im running away potentialy from my other team mate"*. Exactly that.
--
-- 0 is a CONFIDENT WRONG ANSWER where the honest one is "I cannot measure this".
-- EZNav has no cell grid to erode, but it can answer the only question the
-- caller actually asks -- "is there at least LEDGE_MARGIN of floor around this
-- point" -- by probing walkability on a small ring. Bounded and early-exiting:
-- 8 compass directions at 1/2/3 yd, stopping at the first gap, and memoised for
-- a moment because the simple healer path is unthrottled.
-- === WHY EZNAV DOES NOT MEASURE EDGE DISTANCE =============================
--
-- The first attempt at this probed 8 compass directions at 1/2/3 yd through
-- IsWalkable. It was correct and it was unshippable. MEASURED live in an arena,
-- map 1134, 2026-08-23:
--
--     IsWalkable        3.27 ms   <- EVERY EZNav point query costs this
--     EdgeDist         80.87 ms   <- 24 x IsWalkable
--     _validateDest    88.95 ms   <- snap + EdgeDist
--     _teamHoldPoint   97.49 ms   <- per tick, on an UNTHROTTLED path
--
-- Owner: *"when repositioning im getting a lot of SLOW TICK and its causing game
-- to freeze and lock up, stopping healing"* -- SLOW TICKs of 75-130 ms every
-- tick with a 1633 ms spike, all tagged `staying with the team`. A healer that
-- freezes the client is worse than one that stands in a bad spot.
--
-- The cost is structural, not a tuning problem: EZNav answers a point query by
-- walking a tile's polygons, so ANY per-point test is milliseconds and an
-- erosion-style edge measure needs dozens of them. The pre-bake grid could erode
-- a bitmap cheaply; the raw navmesh cannot.
--
-- So under EZNav we do not measure it, and we say so by reporting the CAP.
-- That is the honest answer, and it is the SAFE direction: SnapToWalkable has
-- already placed the point on the navmesh, whose boundary IS the walkable
-- boundary, and answering 0 (the old pre-EZNav-branch behaviour) is what made
-- _validateDest reject every destination in the world. Ledge protection under
-- EZNav comes from being on-mesh plus steering's own ray-ring sensing
-- ([V2SYS-2.5]), not from this number.
function ArenaNav:EdgeDist(x, y, z)
    if eznavOn() and self._walk == nil then
        return EDGE_CAP_YD
    end
    local ok, res = pcall(function() return self:_edgeDist(x, y) end)
    if ok and res then return res end
    return 0
end

function ArenaNav:_edgeDist(x, y)
    if not self:IsAvailable() then return 0 end
    return self:_edgeAt(self:CellOf(x, y))
end

-- EdgeDist by CELL: one byte from the edge map _decode built (see
-- buildEdgeMap). The same yards the ring search below returns, for every cell
-- including off-grid ones -- tools/test_arena_grid_maps.lua checks that cell by
-- cell on a synthetic room and on map 617. Falls back to the ring search if a
-- grid is ever resident without its map.
function ArenaNav:_edgeAt(cx, cy)
    local g, e = self._g, self._edge
    if not e then return self:_edgeDistRing(cx, cy) end
    if not (g and cx and cy) then return 0 end
    if cx < 0 or cx >= g.w or cy < 0 or cy >= g.h then return 0 end
    return string.byte(e, cx * g.h + cy + 1) * g.cell
end

-- The original per-query Chebyshev ring search: the reference the edge map is
-- tested against, and the fallback above.
function ArenaNav:_edgeDistRing(cx0, cy0)
    local g = self._g
    if not (g and self._walk) then return 0 end
    if not self:_walkable(cx0, cy0) then return 0 end

    local capR = math.ceil(EDGE_CAP_YD / g.cell)
    for r = 1, capR do
        for dx = -r, r do
            for dy = -r, r do
                if math.max(dx < 0 and -dx or dx, dy < 0 and -dy or dy) == r then
                    if not self:_walkable(cx0 + dx, cy0 + dy) then
                        return r * g.cell
                    end
                end
            end
        end
    end
    return capR * g.cell
end

-- Nearest walkable cell centre to (x,y,z) within maxYd, by an expanding
-- Chebyshev-ring search (radius 0 = the cell itself, then rings outward).
-- Returns nx, ny, nz or nil if nothing walkable is within maxYd.
function ArenaNav:SnapToWalkable(x, y, z, maxYd)
    if eznavOn() then
        ezStats.snap = ezStats.snap + 1
        local ok, nx, ny, nz = pcall(function()
            local id = ezMapId()
            if not id then return nil end
            local a, b, c = AA.EZNav.SnapToMesh(id, x, y, z or 0, maxYd or 5.0)
            return a, b, c
        end)
        if ok and nx then
            ezStats.snapHit = ezStats.snapHit + 1
            return nx, ny, nz
        end
        ezStats.fellBack = ezStats.fellBack + 1
        -- Fall through to the pre-bake on any failure.
    end
    local ok, nx, ny, nz = pcall(function() return self:_snap(x, y, z, maxYd) end)
    if ok then return nx, ny, nz end
    return nil
end

function ArenaNav:_snap(x, y, z, maxYd)
    if not self:IsAvailable() then return nil end
    local g = self._g
    maxYd = tonumber(maxYd) or 8
    local cx0, cy0 = self:CellOf(x, y)
    if not cx0 then return nil end
    local maxR = math.ceil(maxYd / g.cell)

    for r = 0, maxR do
        local bestd, bx, by
        if r == 0 then
            if self:_walkable(cx0, cy0) then
                local wx, wy = self:_cellCenter(cx0, cy0)
                local dx, dy = wx - x, wy - y
                local d = math.sqrt(dx * dx + dy * dy)
                if d <= maxYd then bestd, bx, by = d, wx, wy end
            end
        else
            for dx = -r, r do
                for dy = -r, r do
                    if math.max(dx < 0 and -dx or dx, dy < 0 and -dy or dy) == r then
                        local cx, cy = cx0 + dx, cy0 + dy
                        if self:_walkable(cx, cy) then
                            local wx, wy = self:_cellCenter(cx, cy)
                            local ddx, ddy = wx - x, wy - y
                            local d = math.sqrt(ddx * ddx + ddy * ddy)
                            if d <= maxYd and (not bestd or d < bestd) then
                                bestd, bx, by = d, wx, wy
                            end
                        end
                    end
                end
            end
        end
        if bx then
            -- FloorZ is nil where the bake has no height sample; fall back to
            -- the caller's own z rather than handing back a nil that reads as
            -- "snap failed" to everyone upstream.
            local bz = self:FloorZ(bx, by, z) or z
            return bx, by, bz
        end
    end
    return nil
end

-- === REGION QUERIES =======================================================
--
-- Over the region map _decode built (see REGION IDS). Every one of them
-- answers "unknown" -- region 0, reachable == true -- when it cannot measure:
-- no grid, a blocked or off-grid cell, or ids that overflowed. Only a definite
-- "these regions do not connect" is ever a no.

-- Region id of a cell; 0 when unwalkable, off-grid, no grid, or overflowed.
function ArenaNav:_regionOf(cx, cy)
    local g, r = self._g, self._region
    if not (g and r and cx and cy) or self._regionOverflow then return 0 end
    if cx < 0 or cx >= g.w or cy < 0 or cy >= g.h then return 0 end
    local i = (cx * g.h + cy) * 2 + 1
    local hi, lo = string.byte(r, i, i + 1)
    return hi * 256 + lo
end

-- Can region rs reach region rg: the same region, or rg is in the transitive
-- closure of the drop links from rs. 0 on either side is unknown -> true. The
-- closure is a BFS over regions, memoised per start region until Unload.
function ArenaNav:_regionsReach(rs, rg)
    if rs == 0 or rg == 0 or rs == rg then return true end
    local memo = self._reachMemo
    if not memo then return true end
    local set = memo[rs]
    if not set then
        set = { [rs] = true }
        local dropTo = self._dropTo or {}
        local queue, qh = { rs }, 1
        while queue[qh] do
            local links = dropTo[queue[qh]]
            qh = qh + 1
            if links then
                for nb in pairs(links) do
                    if not set[nb] then
                        set[nb] = true
                        queue[#queue + 1] = nb
                    end
                end
            end
        end
        memo[rs] = set
    end
    return set[rg] == true
end

--- Can the A* possibly join these two world points? false only when their
--- regions are known and do not connect; true when they might (or when it
--- cannot tell). A necessary condition: true does not promise a path.
function ArenaNav:RegionReachable(sx, sy, gx, gy)
    if self._walk == nil then return true end
    local ok, res = pcall(function()
        local rs = self:_regionOf(self:CellOf(sx, sy))
        local rg = self:_regionOf(self:CellOf(gx, gy))
        return self:_regionsReach(rs, rg)
    end)
    if ok then return res end
    return true
end

--- The walkable cell centre nearest the goal that the start can reach, within
--- maxYd (default 12) of the goal: where to go instead when the goal itself is
--- on an island. x, y, z, or nil when nothing qualifies or there is no grid.
function ArenaNav:NearestReachable(sx, sy, sz, gx, gy, gz, maxYd)
    if self._walk == nil then return nil end
    local ok, x, y, z = pcall(function()
        return self:_nearestReachable(sx, sy, sz, gx, gy, gz, maxYd)
    end)
    if ok then return x, y, z end
    return nil
end

function ArenaNav:_nearestReachable(sx, sy, sz, gx, gy, gz, maxYd)
    local g = self._g
    if not (g and self._walk) then return nil end
    maxYd = tonumber(maxYd) or 12
    -- The start's region from where the A* would start: its snapped cell. If
    -- the start will not snap, its region is unknown and any floor will do.
    local rs = 0
    local snx, sny = self:_snap(sx, sy, sz, 6)
    if snx then rs = self:_regionOf(self:CellOf(snx, sny)) end

    local cx0, cy0 = self:CellOf(gx, gy)
    local maxR = math.ceil(maxYd / g.cell)
    local bestd, bx, by
    for r = 0, maxR do
        for dx = -r, r do
            for dy = -r, r do
                if math.max(dx < 0 and -dx or dx, dy < 0 and -dy or dy) == r then
                    local cx, cy = cx0 + dx, cy0 + dy
                    if self:_walkable(cx, cy)
                        and self:_regionsReach(rs, self:_regionOf(cx, cy)) then
                        local wx, wy = self:_cellCenter(cx, cy)
                        local ddx, ddy = wx - gx, wy - gy
                        local d = math.sqrt(ddx * ddx + ddy * ddy)
                        if d <= maxYd and (not bestd or d < bestd) then
                            bestd, bx, by = d, wx, wy
                        end
                    end
                end
            end
        end
        -- Unlike _snap, keep going until no later ring can beat the best: a
        -- ring-(r+1) cell centre is at least (r + 0.5) cells from any point of
        -- the goal's cell, and a corner of ring r can be further than that.
        if bestd and bestd <= (r + 0.5) * g.cell then break end
    end
    if not bx then return nil end
    return bx, by, self:FloorZ(bx, by, gz) or gz
end

-- === PATHFINDING (plan Task 7) ============================================
--
-- 8-connected A* over walkable cells. A step is disallowed when the two
-- cells' floor z differs by more than CLIMB_MAX, so it never treats a drop
-- as a walkable step. Cost is Euclidean cell distance plus an edge_dist
-- penalty, so routes hug the interior rather than hugging a wall/ledge.
-- Capped at EXPAND_CAP expanded nodes -- arenas are small; if that is not
-- enough the goal is effectively unreachable for a live movement corridor.
-- === DO NOT KEEP PAYING FOR A SEARCH THAT JUST FAILED =====================
--
-- MEASURED live, map 2547, 2026-08-23, pre-bake grid resident, BOTH endpoints
-- verified walkable:
--     PathTo -> self             0.1 ms  pts=1     ok
--     PathTo -> +2 yd            0.5 ms  pts=2     ok
--     PathTo -> party2 (12 yd)   2.6 ms  pts=nil   FAILS
--     PathTo -> party1 (17 yd)   2.7 ms  pts=nil   FAILS
--     PathTo -> +25/+60 yd      57.0 ms  pts=nil   FAILS
--
-- The grid A* fails for essentially any real distance, and Steering:MoveTo calls
-- it on EVERY move issue -- which during the prep phase is every time the team
-- drifts. That is the owner's 668-994 ms SLOW TICKs: time burnt producing
-- nothing, after which MoveTo falls back to a two-point straight line anyway
-- (which is separately why it walks into walls and off ledges).
--
-- This does NOT fix the pathfinder -- that is a real defect still to chase, and
-- the prime suspect is CLIMB_MAX (1.6 yd), which would disconnect the grid
-- across any slope or stair. It stops the WASTE: a failure for a given
-- start/goal pair is remembered briefly, so a re-issue of the same move costs a
-- table lookup instead of another search. Coarse 2 yd buckets because a mover
-- re-issuing the "same" goal never repeats the coordinates exactly.
--
-- EIGHT REMEMBERED, NOT ONE. This was a single {key, at}, so two movers (or one
-- mover alternating between two goals) evicted each other's failures every
-- call and re-paid both searches. A failure now costs up to PATH_TOTAL_MS
-- spread over calls rather than one 40 ms hit, which makes forgetting it
-- dearer still. A ring of PATHFAIL_N per instance (Unload clears it: the keys
-- are coordinates, and the next map's coordinates mean something else).
-- Written ONLY on "fail" -- "pending" is not an answer yet, and "unreachable"
-- is already O(1) (see PathTo).
local PATHFAIL_TTL = 1.0
local PATHFAIL_N   = 8

local function failKey(sx, sy, ex, ey)
    return string.format("%d:%d:%d:%d",
        math.floor(sx / 2), math.floor(sy / 2),
        math.floor(ex / 2), math.floor(ey / 2))
end

function ArenaNav:_failCached(key, now)
    local ring = self._pathFail
    if not ring then return false end
    for i = 1, PATHFAIL_N do
        local e = ring[i]
        if e and e.key == key and (now - e.at) < PATHFAIL_TTL then return true end
    end
    return false
end

function ArenaNav:_noteFail(key, now)
    local ring = self._pathFail
    if not ring then
        ring = { nextSlot = 1 }
        self._pathFail = ring
    end
    ring[ring.nextSlot] = { key = key, at = now }
    ring.nextSlot = (ring.nextSlot % PATHFAIL_N) + 1
end

-- PathTo(sx,sy,sz, ex,ey,ez) -> pts | nil, status
--
--   pts, nil            a route: { {x,y,z,cx,cy}, ... } cell centres, start
--                       first, string-pulled to its corners (_smooth) -- an
--                       open room is 2 points, a 3-wide L corridor 4. The
--                       A*'s cell-by-cell path it came from is pts.raw.
--   nil, "pending"      the search is running and has used this call's
--                       PATH_SLICE_MS (searching, or string-pulling the
--                       route it found -- see SMOOTHING IS PAID INSIDE THE
--                       SLICE). Call again
--                       with a goal within PATH_GOAL_KEEP_YD of it to resume
--                       -- the start may move up to PATH_START_DRIFT_YD, and
--                       the route then still runs from the original start to
--                       the original goal. A goal further off replaces it,
--                       and one not resumed for PATH_JOB_TTL is dropped. Not
--                       an answer: do not walk anything yet.
--                       PendingMs() says how long it has run.
--   nil, "fail"         no route: the search ran out (EXPAND_CAP, PATH_TOTAL_MS,
--                       open list empty), an endpoint would not snap, no grid,
--                       or an error. Cached for PATHFAIL_TTL, so a repeat
--                       answers "fail" from the cache without searching.
--   nil, "unreachable"  the goal's region cannot be reached from the start's
--                       (RegionReachable). Decided without a search and NOT
--                       cached; AN:NearestReachable gives the closest spot that
--                       is reachable.
--
-- The current search is self._job, ONE at a time (see _astar for its fields).
--
-- === opts.avoid: STAY AWAY FROM THESE POINTS (healer route safety) ========
--
-- Live 2026-10-30, Resto Shaman in Solo Shuffle: the healer band validated
-- its DESTINATION, but the route to it came from here with no idea where the
-- enemy stood, so a safe spot on the far side of the enemy team was reached
-- by walking through them -- a hold goal 32 yd away walked it from 27 yd to
-- 12 yd of a foe. opts.avoid = { {x, y, near, hard}, ... } (near defaults to
-- AVOID_NEAR_YD, hard to AVOID_HARD_YD) prices that in:
--   * every step INTO a cell within `near` of a point costs AVOID_NEAR_COST
--     per yard inside `near`, and within `hard` another AVOID_HARD_COST --
--     only ADDED cost, so the heuristic stays admissible and the search stays
--     an A*. Straight through a foe is ~400 yd of extra cost; the half-circle
--     round a 10 yd zone is ~11 yd of extra walking.
--   * the string-pull may not cut a corner closer to a point than the raw
--     cells it replaces went (_avoidLineOk) -- or it would pull the bent
--     route straight back through the foe;
--   * a job is resumed only by a call with the SAME avoidance (every point
--     within AVOID_KEEP_YD of the job's), so a plain job never answers an
--     avoid call or the reverse; the fail cache key carries the points too;
--   * a finished avoid route is remembered for AVOID_CACHE_S and handed back
--     (a copy) to a call whose start, goal and points are each within
--     AVOID_SAME_YD: the band's route check and Steering's MoveTo ask the same
--     question in one tick, and the second must not search again.
-- ABSENT (nil opts, nil or empty avoid) NOTHING above runs: the path is
-- byte-for-byte today's (tools/test_arena_avoid.lua, and the real-map goldens
-- in tools/test_arena_grid_maps.lua). Module fields, not file locals.
ArenaNav.AVOID_NEAR_YD   = 10    -- yd: "extra cost within ~10 yd of a foe"
ArenaNav.AVOID_HARD_YD   = 8     -- yd: bot_move's MELEE_FLOOR -- steeply more inside it
ArenaNav.AVOID_NEAR_COST = 2.0   -- extra cost per step, per yard inside `near`
ArenaNav.AVOID_HARD_COST = 40.0  -- extra cost per step inside `hard`
-- 6, not 3 (review fix 2026-10-30, WARNING 4): foes move ~7 yd/s, and at 3 a
-- search needing a few slices was thrown away whenever one stepped across
-- the bound, so a long avoid route could keep restarting and never land.
-- The finished route is re-checked against the foes as they stand by its
-- caller (bot_move _wayKeepsOff), so a job priced on 6-yd-stale points
-- cannot walk the healer through anyone. PATH_GOAL_KEEP_YD's number.
ArenaNav.AVOID_KEEP_YD   = 6.0   -- a job resumes while each point moved less than this
ArenaNav.AVOID_SAME_YD   = 2.0   -- the result cache's tolerance, start/goal/points
ArenaNav.AVOID_CACHE_S   = 0.5   -- the result cache's life (bot_move's HOLD_TTL)

-- opts -> a normalised avoid list, or nil (nothing usable: today's search).
function ArenaNav._avoidOf(opts)
    local list = type(opts) == "table" and opts.avoid
    if type(list) ~= "table" or #list == 0 then return nil end
    local out = {}
    for i = 1, #list do
        local a = list[i]
        if type(a) == "table" then
            local x, y = tonumber(a.x), tonumber(a.y)
            if x and y then
                local hard = tonumber(a.hard) or ArenaNav.AVOID_HARD_YD
                local near = tonumber(a.near) or ArenaNav.AVOID_NEAR_YD
                if near < hard then near = hard end
                out[#out + 1] = { x = x, y = y, near = near, near2 = near * near, hard = hard }
            end
        end
    end
    if #out == 0 then return nil end
    return out
end

-- true when two avoid lists match within tol yd point for point. nil
-- matches only nil.
function ArenaNav._avoidSame(a, b, tol)
    if a == nil or b == nil then return a == b end
    if #a ~= #b then return false end
    local tt = tol * tol
    for i = 1, #a do
        local dx, dy = a[i].x - b[i].x, a[i].y - b[i].y
        if dx * dx + dy * dy > tt or a[i].near ~= b[i].near or a[i].hard ~= b[i].hard then return false end
    end
    return true
end

function ArenaNav._copyPath(pts)
    local out = { raw = pts.raw }
    for i = 1, #pts do out[i] = pts[i] end
    return out
end

function ArenaNav:PathTo(sx, sy, sz, ex, ey, ez, opts)
    local avoid = ArenaNav._avoidOf(opts)
    if sx and ex then
        local now = (GetTime and GetTime()) or 0
        if avoid then
            local c = self._avoidHit
            local tt = ArenaNav.AVOID_SAME_YD * ArenaNav.AVOID_SAME_YD
            if c and (now - c.at) < ArenaNav.AVOID_CACHE_S
                and ((c.sx - sx) ^ 2 + (c.sy - sy) ^ 2) <= tt
                and ((c.ex - ex) ^ 2 + (c.ey - ey) ^ 2) <= tt
                and ArenaNav._avoidSame(c.avoid, avoid, ArenaNav.AVOID_SAME_YD) then
                return ArenaNav._copyPath(c.pts)
            end
        end
        local key = failKey(sx, sy, ex, ey)
        if avoid then
            local parts = {}
            for i = 1, #avoid do
                parts[i] = string.format("%d:%d:%d", math.floor(avoid[i].x / 4),
                    math.floor(avoid[i].y / 4), avoid[i].near)
            end
            key = key .. "|a" .. table.concat(parts, ",")
        end
        if self:_failCached(key, now) then
            return nil, "fail"
        end
        local okP, res, status = pcall(function() return self:_pathTo(sx, sy, sz, ex, ey, ez, avoid) end)
        if okP and res and avoid then
            self._avoidHit = { sx = sx, sy = sy, ex = ex, ey = ey, avoid = avoid, at = now,
                pts = ArenaNav._copyPath(res) }
        end
        if okP and res then return res end
        -- A region rejection is already O(1); caching it would only make a
        -- later answer for the same buckets lose its status. A pending search
        -- has not failed.
        if okP and (status == "unreachable" or status == "pending") then return nil, status end
        -- An error mid-search leaves the job half-written; never resume it.
        if not okP then self._job = nil end
        self:_noteFail(key, now)
        return nil, "fail"
    end
    return self:_pathToRaw(sx, sy, sz, ex, ey, ez)
end

function ArenaNav:_pathToRaw(sx, sy, sz, ex, ey, ez)
    -- NOT routed to EZNav -- see the backend note above. GeneratePath is async
    -- and this contract is synchronous. Under EZNav we return the pre-bake's
    -- answer if a grid happens to be resident, else nil, and Steering:MoveTo
    -- falls back to a straight line. At arena distances that is a reasonable
    -- trade; long-route pathing is what EZNav still owes.
    local ok, res, status = pcall(function() return self:_pathTo(sx, sy, sz, ex, ey, ez) end)
    if ok then return res, status end
    return nil, "fail"
end

-- Milliseconds the current search has spent so far, or nil when no search is
-- pending. Cheap: for a caller deciding whether a false from MoveTo means "no
-- route" or "route not ready yet".
function ArenaNav:PendingMs()
    local job = self._job
    if not job then return nil end
    return job.spentMs
end

-- Returns pts | nil, status exactly as PathTo documents, minus the cache:
-- the A* (_astar), then the string-pull on a FINISHED path only. A
-- "pending" search has no path to smooth, and a resumed job finishes on the
-- same raw path a one-shot search would (the goldens in
-- tools/test_arena_grid_maps.lua pin _astar, not this), so smoothing never
-- sees a partial route.
--
-- The pull shares the slice (SMOOTHING IS PAID INSIDE THE SLICE): it runs
-- on what the search left of PATH_SLICE_MS, and when that is spent its state
-- is parked as job.smooth -- the job keeps its resume fields (start, goal,
-- grid, at), so the same resume rules apply -- and the call answers
-- "pending". With no clock it runs to the end, as the search does.
function ArenaNav:_pathTo(sx, sy, sz, ex, ey, ez, avoid)
    local raw, status, job = self:_astar(sx, sy, sz, ex, ey, ez, avoid)
    local clock = debugprofilestop
    local st, sliceStart
    if status == "smoothing" then
        st = job.smooth
        sliceStart = clock and clock() or nil
    elseif not raw then
        return nil, status
    else
        st = self:_smoothInit(raw, job and job.avoid or avoid)
        sliceStart = job and job.sliceStart
    end
    local done, used = self:_smoothRun(st, sliceStart)
    if done then
        if status == "smoothing" then self._job = nil end
        return st.out
    end
    job.spentMs = job.spentMs + used
    if not job.smooth then
        job.smooth = st
        job.open, job.gScore, job.cameFrom, job.nodeInfo, job.closed = nil, nil, nil, nil, nil
        self._job = job
    end
    return nil, "pending"
end

-- The A* itself: pts | nil, status, the raw cell-by-cell path (every point
-- also carries its cell, cx/cy, for _smooth).
--
-- THE JOB. The search state that used to be locals of one call lives in
-- self._job so the next call can carry on:
--   key       the snapped GOAL's 2 yd bucket (informational; the resume
--             test is gx, gy below)
--   gx, gy    the snapped goal it was started for; a resume is refused once
--             the caller's snapped goal is PATH_GOAL_KEEP_YD away from it
--   g         the grid it was built on (a reload means a new grid)
--   snx, sny  the snapped start it searches FROM; a resume is refused once
--             the caller's start is PATH_START_DRIFT_YD away from it
--   open, openN               the binary heap
--   gScore, cameFrom, nodeInfo, closed
--   expanded  pops counted against EXPAND_CAP, across all slices
--   goalId, gcx, gcy          the goal it is searching FOR -- a resume keeps
--                             the original goal cell
--   spentMs   clock time summed over slices, against PATH_TOTAL_MS
--   at        GetTime of the last call that touched it, against PATH_JOB_TTL
--   smooth    set once the search has FINISHED and only the string-pull is
--             left (_pathTo parks _smoothInit's state here when the slice ran
--             out); the heap and score tables are dropped then
--   sliceStart  the clock reading the finishing slice began at, so _pathTo
--               charges the pull to the same PATH_SLICE_MS
-- The expansion order and costs are exactly the one-shot search's: a slice
-- boundary only falls BETWEEN pops, so finishing over five calls returns the
-- same path byte for byte as finishing in one (tools/test_arena_grid_maps.lua
-- same_result_as_unsliced).
function ArenaNav:_astar(sx, sy, sz, ex, ey, ez, avoid)
    if not self:IsAvailable() then return nil, "fail" end
    local g = self._g

    local snx, sny, snz = self:_snap(sx, sy, sz, 6)
    if not snx then return nil, "fail" end
    local gnx, gny, gnz = self:_snap(ex, ey, ez, 6)
    if not gnx then return nil, "fail" end

    local scx, scy = self:CellOf(snx, sny)
    local gcx, gcy = self:CellOf(gnx, gny)
    if not (self:_walkable(scx, scy) and self:_walkable(gcx, gcy)) then return nil, "fail" end
    -- Different regions with no drop chain between them: the search below
    -- could only fail, after expanding everything it can reach. Say so now.
    if not self:RegionReachable(snx, sny, gnx, gny) then return nil, "unreachable" end

    local h = g.h
    local function nodeId(cx, cy) return cx * h + cy end
    local startId = nodeId(scx, scy)
    local goalId = nodeId(gcx, gcy)

    if startId == goalId then
        local wx, wy = self:_cellCenter(scx, scy)
        return { { x = wx, y = wy, z = snz, cx = scx, cy = scy } }
    end

    -- RESUME ON THE GOAL, NOT ON WHERE WE STAND. The key was the snapped
    -- start AND goal, but the character keeps moving while a job is pending
    -- (an older route still being walked, a Chase): ~0.7 yd a BotMove tick
    -- crosses a 2 yd start bucket every ~3 ticks, and every crossing threw the
    -- search away -- so a route needing more than a couple of slices could
    -- never land. The job keeps the start cell it began from and is resumed
    -- until the character is PATH_START_DRIFT_YD away from it. The finished
    -- path may then begin a few yards behind us; Steering's advance loop
    -- already drops waypoints the character has walked past (walkedPast in
    -- steering.lua), so nothing walks back to collect them.
    --
    -- The GOAL may move too, by up to PATH_GOAL_KEEP_YD from the one the job
    -- was started for (see there): the search carries on to its own goal.
    local now = (GetTime and GetTime()) or 0
    local key = string.format("%d:%d", math.floor(gnx / 2), math.floor(gny / 2))
    local job = self._job
    if job then
        local ddx, ddy = snx - job.snx, sny - job.sny
        local gdx, gdy = gnx - job.gx, gny - job.gy
        if job.g ~= g or (now - job.at) > PATH_JOB_TTL
            or (gdx * gdx + gdy * gdy) > PATH_GOAL_KEEP_YD * PATH_GOAL_KEEP_YD
            or (ddx * ddx + ddy * ddy) > PATH_START_DRIFT_YD * PATH_START_DRIFT_YD
            or not ArenaNav._avoidSame(job.avoid, avoid, ArenaNav.AVOID_KEEP_YD) then
            job = nil
        end
    end
    -- The search is done and only its string-pull is left: hand the job to
    -- _pathTo, which carries the pull on in this call's slice.
    if job and job.smooth then
        job.at = now
        return nil, "smoothing", job
    end
    local fresh = (job == nil)
    if fresh then
        job = {
            key = key, g = g, snx = snx, sny = sny, gx = gnx, gy = gny,
            open = {}, openN = 0,
            gScore = { [startId] = 0 },
            cameFrom = {},
            nodeInfo = { [startId] = { cx = scx, cy = scy, z = snz } },
            closed = {},
            expanded = 0,
            goalId = goalId, gcx = gcx, gcy = gcy,
            spentMs = 0,
            at = now,
            avoid = avoid,
        }
        self._job = job
    end
    job.at = now
    goalId, gcx, gcy = job.goalId, job.gcx, job.gcy

    local function heuristic(cx, cy)
        local dx, dy = gcx - cx, gcy - cy
        return math.sqrt(dx * dx + dy * dy) * g.cell
    end

    -- === BINARY HEAP, NOT A LINEAR SCAN ==================================
    --
    -- This popped the lowest f by scanning the whole open list, with the note
    -- "arenas are small, so a binary heap is not worth the extra code". Arenas
    -- are not small: the grids cover whole instances, and once the asymmetric
    -- climb rule reconnected them a search can hold thousands of open nodes, so
    -- the scan is O(n^2). MEASURED on map 2759 at the owner's position: 554 ms
    -- for a 105-waypoint route and 595 ms for a search that found nothing --
    -- a visible client stutter either way, and the same class of stall that
    -- froze arena movement earlier today.
    --
    -- A heap makes the pop O(log n) and the cost proportional to the work.
    -- The heap array lives in the job; openN is a local while this slice runs
    -- and is written back whenever the slice stops.
    local open, openN = job.open, job.openN
    local function push(id, f)
        openN = openN + 1
        open[openN] = { id = id, f = f }
        local i = openN
        while i > 1 do
            local parent = math.floor(i / 2)
            if open[parent].f <= open[i].f then break end
            open[parent], open[i] = open[i], open[parent]
            i = parent
        end
    end
    local function pop()
        if openN == 0 then return nil end
        local top = open[1]
        open[1] = open[openN]
        open[openN] = nil
        openN = openN - 1
        local i = 1
        while true do
            local l, r, best = i * 2, i * 2 + 1, i
            if l <= openN and open[l].f < open[best].f then best = l end
            if r <= openN and open[r].f < open[best].f then best = r end
            if best == i then break end
            open[best], open[i] = open[i], open[best]
            i = best
        end
        return top
    end
    if fresh then push(startId, heuristic(scx, scy)) end
    local gScore = job.gScore
    local cameFrom = job.cameFrom
    local nodeInfo = job.nodeInfo
    local closed = job.closed
    -- === NO WRAPPED CALLS PER STEP =======================================
    --
    -- The neighbour loop below runs up to eight times per expansion, and it
    -- used to go through the public API for each one: _walkable, FloorZ (a
    -- pcall closure plus IsAvailable plus a world->cell round trip) and EdgeDist
    -- (another pcall, and a ring search behind an edgeMemo table). All three
    -- are now direct reads of what _decode built -- the walk string, _zAt, and
    -- the edge map via _edgeAt -- with the lookups hoisted here. IsAvailable was
    -- checked once at the top. The answers are the same values the wrappers
    -- returned (tools/test_arena_grid_maps.lua: the paths are byte-identical).
    local walk, gw = self._walk, g.w
    local zAt, edgeAt = self._zAt, self._edgeAt
    local sbyte = string.byte
    -- The JOB's avoid list (resumed only under the same one -- see PathTo's
    -- opts.avoid), hoisted: nil on every plain search, which then pays one
    -- nil test per neighbour and nothing else.
    local avoidL = job.avoid
    local nAvoid = avoidL and #avoidL or 0
    local gox, goy, gcell = g.ox, g.oy, g.cell
    local nearCost, hardCost = ArenaNav.AVOID_NEAR_COST, ArenaNav.AVOID_HARD_COST
    -- No clock (a test harness, or an API gone missing): run to the end in
    -- this call, bounded by EXPAND_CAP alone, as the one-shot search did.
    local clock = debugprofilestop
    local sliceStart = clock and clock() or nil
    local sinceClock = 0
    local expanded = job.expanded

    while openN > 0 do
        -- Checked BEFORE the pop, so stopping here loses nothing: the heap is
        -- exactly as the next pop needs it, and the resume picks up the same
        -- node this call would have taken.
        if sliceStart then
            sinceClock = sinceClock + 1
            if sinceClock >= PATH_CLOCK_EVERY then
                sinceClock = 0
                local used = clock() - sliceStart
                if job.spentMs + used > PATH_TOTAL_MS then
                    self._job = nil
                    return nil, "fail"
                end
                if used > PATH_SLICE_MS then
                    job.openN = openN
                    job.expanded = expanded
                    job.spentMs = job.spentMs + used
                    return nil, "pending"
                end
            end
        end
        local cur = pop()
        if not cur then break end
        local curId = cur.id
        if not closed[curId] then
            closed[curId] = true
            expanded = expanded + 1
            if expanded > EXPAND_CAP then
                self._job = nil
                return nil, "fail"
            end

            if curId == goalId then
                local path, id = {}, curId
                while id do
                    local info = nodeInfo[id]
                    local wx, wy = self:_cellCenter(info.cx, info.cy)
                    table.insert(path, 1, { x = wx, y = wy, z = info.z, cx = info.cx, cy = info.cy })
                    id = cameFrom[id]
                end
                -- The job goes back to _pathTo too, with this slice's start,
                -- so the string-pull can run on what is left of the slice
                -- and be parked in it if the slice runs out.
                self._job = nil
                job.sliceStart = sliceStart
                return path, nil, job
            end

            local info = nodeInfo[curId]
            for dx = -1, 1 do
                for dy = -1, 1 do
                    if not (dx == 0 and dy == 0) then
                        local ncx, ncy = info.cx + dx, info.cy + dy
                        if ncx >= 0 and ncx < gw and ncy >= 0 and ncy < h
                            and sbyte(walk, ncx * h + ncy + 1) == 49 then
                            -- UNKNOWN HEIGHT != IMPASSABLE. FloorZ returns nil
                            -- for the baker's 0 sentinel (see FloorZ), which
                            -- covers 12-35% of every map. Rejecting those cells
                            -- -- or treating them as 0 yd -- is what reduced
                            -- this graph to 21 reachable cells. The walkable
                            -- mask is the authority on whether a cell is floor;
                            -- the height grid only exists to stop us treating a
                            -- DROP as a step. With no height sample we cannot
                            -- say there is a drop, so carry the current cell's
                            -- height forward (assume continuity) and let the
                            -- step through. Costs us drop-detection across
                            -- unsampled blocks; buys back the entire graph.
                            local nz = zAt(self, ncx, ncy)
                            local climbOk
                            local dropYd = 0
                            if nz then
                                local rise = nz - info.z          -- +up, -down
                                local dz = rise < 0 and -rise or rise
                                if rise < 0 then dropYd = -rise end
                                if dz >= ABSURD_DZ then
                                    -- A drop of ABSURD_DZ between two ADJACENT
                                    -- 2-yard cells is not terrain, it is a bad
                                    -- sample. pack_lua.py stores
                                    -- `min(layer heights)` per coarse block, so
                                    -- on a multi-level map a block can report
                                    -- geometry far below the floor we are
                                    -- standing on -- map 2547's z spans
                                    -- -1965..+1286 yd, which no arena does.
                                    -- Treat it as no reading: inherit and pass.
                                    nz = info.z
                                    climbOk = true
                                    dropYd = 0
                                elseif rise >= 0 then
                                    -- ASCENT: only what the coarse z grid can
                                    -- justify calling a slope.
                                    climbOk = (rise <= CLIMB_MAX)
                                else
                                    -- DESCENT: a ledge is passable downward.
                                    climbOk = (dropYd <= DROP_MAX)
                                end
                            else
                                nz = info.z
                                climbOk = true
                            end
                            if nz then
                                if climbOk then
                                    local nid = ncx * h + ncy
                                    if not closed[nid] then
                                        -- One byte from the edge map. This was
                                        -- a ring search per NEIGHBOUR behind a
                                        -- per-search memo, and the bulk of the
                                        -- 500 ms a failed search cost on 2759.
                                        local ne = edgeAt(self, ncx, ncy)
                                        local stepCost = ((dx ~= 0 and dy ~= 0) and SQRT2 or 1.0) * g.cell
                                        stepCost = stepCost + EDGE_WEIGHT / (ne + 1)
                                        -- Prefer a ramp. A drop stays legal but
                                        -- costs, so the route only takes a ledge
                                        -- when it is genuinely the way through
                                        -- rather than a shortcut.
                                        if dropYd > 0 then
                                            stepCost = stepCost + dropYd * DROP_COST
                                        end
                                        if avoidL then
                                            local wx = gox + (ncx + 0.5) * gcell
                                            local wy = goy + (ncy + 0.5) * gcell
                                            for k = 1, nAvoid do
                                                local a = avoidL[k]
                                                local ax, ay = wx - a.x, wy - a.y
                                                local d2 = ax * ax + ay * ay
                                                if d2 < a.near2 then
                                                    local d = math.sqrt(d2)
                                                    stepCost = stepCost + nearCost * (a.near - d)
                                                    if d < a.hard then stepCost = stepCost + hardCost end
                                                end
                                            end
                                        end
                                        local tentative = gScore[curId] + stepCost
                                        if not gScore[nid] or tentative < gScore[nid] then
                                            gScore[nid] = tentative
                                            cameFrom[nid] = curId
                                            nodeInfo[nid] = { cx = ncx, cy = ncy, z = nz }
                                            push(nid, tentative + heuristic(ncx, ncy))
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    -- Open list exhausted: everything reachable from the start was expanded.
    self._job = nil
    return nil, "fail"
end

-- === STRING-PULLED PATHS ==================================================
--
-- The A* answers in cell centres, 2 yd apart: a 40 yd route is 20+ points,
-- and across open floor it is a staircase of diagonal and straight steps that
-- Steering then walks waypoint by waypoint. _smooth pulls it tight: from each
-- kept point, skip ahead while the straight line to a later raw point is
-- WalkableLine-clear, and keep the last point that was. Open room corner to
-- corner -> 2 points; 617's 50 test routes 1597 cells -> 203 points.
--
-- Only RAW points are kept, so a turn the A* takes as a diagonal pair stays
-- two points: in a 3-wide L the A* squeezes past the blocked inner-corner
-- cell (it has no corner rule of its own) and no single raw cell sees down
-- both legs, so an L is start, two turn points, end (4 on 108 of 108 L
-- shapes tried, see l_corridor_turns_at_the_corner in the grid tests). A
-- non-raw corner cell would make it 3; that is not done here.
--
-- What a shortcut must not do (spec anti-goals), and what stops each:
--   * cut a corner the raw path went round -- WalkableLine walks the line's
--     SUPERCOVER (every cell it touches) and when the line passes exactly
--     through a lattice corner BOTH side cells must pass, so a diagonal
--     squeeze past a blocked cell is refused;
--   * come closer to a wall than the raw path did -- PER SEGMENT: a shortcut
--     from raw point i to raw point j may only cross cells whose _edgeAt is
--     at least the smallest edge of raw cells i..j (and PATH_CLEAR_YD). A
--     route that kept two cells off a pillar keeps that room; one that had
--     to brush a wall somewhere does not license brushing walls elsewhere;
--   * climb a ledge the raw path walked round, or step off one it did not --
--     every step along the line passes the A*'s height rule IN THE TRAVEL
--     DIRECTION, judged against the height CARRIED over unknown cells from
--     the raw point's own (carried) z (see carryStep), not the cell's own.
--
-- WHAT IT DOES NOT FIX: the A*'s own diagonal steps. The A* has no corner
-- rule, so a raw diagonal can pass a blocked cell's corner (or a side cell
-- that is a cliff). _smooth never re-tests an adjacent raw pair, so such a
-- step survives into the output unchanged -- no worse than raw, no better.

-- The step rule between two cells' own heights (REGION IDS states it; the
-- region build and the A* write it out inline in their hot loops): "two" both
-- ways, "down" a legal drop a -> b only, nil no step a -> b. Unknown height
-- (nil -- the 0 sentinel, or not walkable) and |dz| >= ABSURD_DZ pass.
local function stepRule(za, zb)
    if not (za and zb) then return "two" end
    local d = zb - za
    local ad = d < 0 and -d or d
    if ad >= ABSURD_DZ or ad <= CLIMB_MAX then return "two" end
    if d < 0 and ad <= DROP_MAX then return "down" end
    return nil
end

-- _stepOk(cxa, cya, cxb, cyb) -> "two" | "down" | nil: may you step from cell
-- a to its neighbour b. By the cells' OWN heights (_zAt), exactly as the
-- regions judge it -- not by the A*'s carried height (see NOT THE SAME GRAPH
-- AS THE A* under REGION IDS), so a raw path can contain a step this refuses.
-- WalkableLine does NOT use it: one step at a time, an unknown cell between
-- two floors passes both ways (see carryStep).
function ArenaNav:_stepOk(cxa, cya, cxb, cyb)
    return stepRule(self:_zAt(cxa, cya), self:_zAt(cxb, cyb))
end

-- One step of a line walk with a CARRIED height, exactly as the A* judges a
-- neighbour (see the ABSURD_DZ branch in _astar): pz is the height carried so
-- far (nil before any), qz the entered cell's own (_zAt, nil = unknown).
-- Returns ok, and the height to carry on.
--   unknown cell                          -> passes, pz carried on
--   no height yet                         -> passes, qz carried from here
--   |dz| >= ABSURD_DZ                     -> a bad sample: passes, pz kept
--   rise <= CLIMB_MAX or drop <= DROP_MAX -> passes, qz
--   otherwise                             -> refused
-- WHY CARRY: judged by each cell's own height, floor 0.5 -> unknown ->
-- plateau 20 is two passing steps (unknown passes both ways), and a shortcut
-- climbed a 19.5 yd ledge through a one-cell unknown strip the raw path had
-- walked round (review repro, ledge_not_cut_through_unknown). Unknown cells
-- are 12-35% of the shipped maps and cluster at edges.
local function carryStep(pz, qz)
    if not qz then return true, pz end
    if not pz then return true, qz end
    local rise = qz - pz
    local d = rise < 0 and -rise or rise
    if d >= ABSURD_DZ then return true, pz end
    if rise >= 0 then return rise <= CLIMB_MAX, qz end
    return d <= DROP_MAX, qz
end

-- Lattice-corner tolerance, in units of the line's parameter t (0..1). The
-- tie between tMaxX and tMaxY is reached by summing tDelta, so an exact
-- corner arrives a few ulps off; a near-miss treated as a corner only makes
-- the test stricter.
local CORNER_EPS = 1e-9

-- WalkableLine(x1, y1, x2, y2, clearYd, allow, z1) -> true | false | nil
--
-- Can a character walk the straight line between two world points on the
-- grid? True when every cell of the line's supercover is in-grid and
-- walkable, each step between consecutive cells passes the A*'s height rule
-- in the travel direction against the height carried along the line
-- (carryStep), and each cell has _edgeAt >= clearYd (default 0: walkable is
-- enough) or is in `allow` (a set { [cx * h + cy] = true }, optional). Where
-- the line crosses a lattice corner exactly, both side cells must pass, and
-- the steps into and out of each.
--
-- z1 (optional) is the height the walk starts from, as the A* starts from
-- the caller's z: pass the mover's z (Chase) or the raw point's carried z
-- (_smooth). Without it the start cell's own height is used, and when that
-- is unknown too the first cell with a height sets it -- so from an unknown
-- cell with no z1, a climb out of it is not seen.
--
-- nil = UNKNOWN: no grid is resident (EZNav, or not an arena / not decoded),
-- or a coordinate is missing. It is NOT "blocked" -- a caller with another
-- way to know (TraceLine, Chase's own sensing) must use that instead of
-- treating nil as a wall.
--
-- Cost: one pass over the cells the line touches (Amanatides-Woo), ~|dx|+|dy|
-- cells, byte reads plus one _zAt each.
function ArenaNav:WalkableLine(x1, y1, x2, y2, clearYd, allow, z1)
    local g, walk = self._g, self._walk
    if not (g and walk and x1 and y1 and x2 and y2) then return nil end
    clearYd = clearYd or 0
    local w, h, cell = g.w, g.h, g.cell
    local sbyte, edgeAt, zAt = string.byte, self._edgeAt, self._zAt

    -- Cell (qx, qy) is floor with the clearance asked for.
    local function cellOk(qx, qy)
        if qx < 0 or qx >= w or qy < 0 or qy >= h then return false end
        if sbyte(walk, qx * h + qy + 1) ~= 49 then return false end
        if clearYd > 0 and not (allow and allow[qx * h + qy]) and edgeAt(self, qx, qy) < clearYd then
            return false
        end
        return true
    end
    -- Step into (qx, qy) carrying height pz. Returns ok, the height carried on.
    local function enter(pz, qx, qy)
        if not cellOk(qx, qy) then return false end
        return carryStep(pz, zAt(self, qx, qy))
    end

    local gx1, gy1 = (x1 - g.ox) / cell, (y1 - g.oy) / cell
    local gx2, gy2 = (x2 - g.ox) / cell, (y2 - g.oy) / cell
    local cx, cy = math.floor(gx1), math.floor(gy1)
    local ex, ey = math.floor(gx2), math.floor(gy2)
    -- The start cell is not a step: the walk begins at z1 as the A* begins
    -- at the caller's z, whatever the cell's coarse sample says.
    if not cellOk(cx, cy) then return false end
    local ok
    local cz = z1 or zAt(self, cx, cy)

    local dx, dy = gx2 - gx1, gy2 - gy1
    local sx = (ex > cx) and 1 or ((ex < cx) and -1 or 0)
    local sy = (ey > cy) and 1 or ((ey < cy) and -1 or 0)
    local huge = math.huge
    local tDx = (sx ~= 0) and (1 / (dx < 0 and -dx or dx)) or huge
    local tDy = (sy ~= 0) and (1 / (dy < 0 and -dy or dy)) or huge
    local tMx = (sx > 0) and (cx + 1 - gx1) * tDx or ((sx < 0) and (gx1 - cx) * tDx or huge)
    local tMy = (sy > 0) and (cy + 1 - gy1) * tDy or ((sy < 0) and (gy1 - cy) * tDy or huge)

    -- Stepped by remaining cells, not by t: an axis that has reached its end
    -- cell is never stepped again, so float drift cannot walk past the end.
    while cx ~= ex or cy ~= ey do
        local moveX, moveY
        if cx == ex then moveY = true
        elseif cy == ey then moveX = true
        else
            local d = tMx - tMy
            if d < -CORNER_EPS then moveX = true
            elseif d > CORNER_EPS then moveY = true
            else moveX, moveY = true, true end
        end
        if moveX and moveY then
            -- Exact corner: the line touches both side cells. Each must be
            -- enterable from here, and the diagonal enterable from each.
            local ax, ay, bx, by = cx + sx, cy, cx, cy + sy
            local okA, za = enter(cz, ax, ay)
            if not okA then return false end
            local okB, zb = enter(cz, bx, by)
            if not okB then return false end
            local nx, ny = cx + sx, cy + sy
            local okD, nz = enter(za, nx, ny)
            if not okD then return false end
            if not enter(zb, nx, ny) then return false end
            cx, cy, cz = nx, ny, nz
            tMx, tMy = tMx + tDx, tMy + tDy
        elseif moveX then
            ok, cz = enter(cz, cx + sx, cy)
            if not ok then return false end
            cx = cx + sx
            tMx = tMx + tDx
        else
            ok, cz = enter(cz, cx, cy + sy)
            if not ok then return false end
            cy = cy + sy
            tMy = tMy + tDy
        end
    end
    return true
end

-- === CHASE LINE ===========================================================
--
-- Chase (Steering:_chaseTick, BotMove's healer follow) drives straight at its
-- goal while Lidar:LosBlocked says the line is clear. That ray is at CHEST
-- height (lidar.lua HIGH_Z), so anything below it -- a low wall, a crate, a
-- lip the grid baked as blocked -- reads "clear", Chase drives into it, and
-- only the stuck ladder notices (spec: "chase stuck ... jump"). The grid
-- knows those cells; this is its half of the question, OR-ed into BotMove's
-- lineBlocked beside the ray.
--
-- ChaseLineOk(px, py, pz, gx, gy, gz) -> true | false, "grid"
--
-- false, "grid" only on a DEFINITE no: WalkableLine with CHASE_CLEAR_YD
-- clearance returned false. Everything it cannot judge is true (today's
-- behaviour): no grid resident (EZNav, unbaked, decoding), or an end the
-- grid cannot place on floor within CHASE_SNAP_YD.
--
-- Both ends are snapped first when their own cell is blocked: a body clipped
-- into a wall edge -- or a target hugging a pillar -- stands on a cell the
-- 2 yd grid calls blocked, and an unsnapped line from there fails on its
-- first cell. pz is passed as WalkableLine's z1 (the mover's height, not the
-- snapped cell's coarse sample), so a climb out of an unknown-height start is
-- still seen.
--
-- CHASE_CLEAR_YD = 2.0, the same floor as PATH_CLEAR_YD: the edge map reads
-- 2 or 4 on walkable cells (see PATH_CLEAR_YD), so 2.0 rejects only what is
-- not floor. A higher bar would turn every chase along a wall into a route.
local CHASE_CLEAR_YD = 2.0
ArenaNav.CHASE_CLEAR_YD = CHASE_CLEAR_YD
local CHASE_SNAP_YD = 6

function ArenaNav:ChaseLineOk(px, py, pz, gx, gy, gz)
    if not (self._g and self._walk and px and py and gx and gy) then return true end
    if not self:_walkable(self:CellOf(px, py)) then
        local sx, sy = self:_snap(px, py, pz, CHASE_SNAP_YD)
        if not sx then return true end
        px, py = sx, sy
    end
    if not self:_walkable(self:CellOf(gx, gy)) then
        local sx, sy = self:_snap(gx, gy, gz, CHASE_SNAP_YD)
        if not sx then return true end
        gx, gy = sx, sy
    end
    if self:WalkableLine(px, py, gx, gy, CHASE_CLEAR_YD, nil, pz) == false then
        return false, "grid"
    end
    return true
end

-- _smooth(path) -> path: the string-pull described above, on a FINISHED raw
-- A* path whose points carry cx/cy. Kept points are the raw point tables
-- themselves, so their z is the raw path's. Always a new table, with the raw
-- path as .raw. With no grid, or points without cells, the points come back
-- unchanged (still a new table).
--
-- The clearance a shortcut anchor -> i needs is the smallest edge over raw
-- cells anchor..i (never below PATH_CLEAR_YD), kept as a running minimum and
-- recomputed over the three cells a fresh anchor starts with. No `allow`
-- set: the raw cells of the stretch meet that bar by definition, and raw
-- cells from elsewhere on the route must not lower it. Each line starts from
-- the anchor's z, the A*'s carried height there (WalkableLine's z1).
--
-- Each candidate shortcut is tested from the current anchor and reaches at
-- most SMOOTH_LOOKAHEAD raw cells past it, so the work is O(cells x 32) --
-- MEASURED on map 617's longest golden route (87 cells) in
-- tools/test_arena_grid_maps.lua smoothing_cost, and on a 140-cell hall in
-- smoothing_lookahead_capped. Uncapped it was quadratic: 11 ms on 2759.
function ArenaNav:_smooth(path)
    local st = self:_smoothInit(path)
    self:_smoothRun(st)
    return st.out
end

-- The pull's state, so it can stop between line tests and carry on in a
-- later call: the raw path, its edge per point, the output so far, the
-- anchor, the candidate i and the running clearance `need`. done = true when
-- there is nothing to pull (no grid, a point without a cell, <= 2 points):
-- out is then the points unchanged.
local function stretchMin(edge, a, b)
    local m = edge[a]
    for k = a + 1, b do if edge[k] < m then m = edge[k] end end
    return m
end

-- A shortcut raw[ia] -> raw[ib] must keep every avoid point at least as far
-- off as the raw cells ia..ib it replaces did (0.25 yd of slack for
-- cell-centre rounding). Only points the segment comes within `near` of are
-- checked, so on open floor away from every foe it is a few multiplications.
function ArenaNav:_avoidLineOk(avoid, path, ia, ib)
    local A, B = path[ia], path[ib]
    local sx, sy = B.x - A.x, B.y - A.y
    local len2 = sx * sx + sy * sy
    for k = 1, #avoid do
        local f = avoid[k]
        local t = 0
        if len2 > 1e-9 then
            t = ((f.x - A.x) * sx + (f.y - A.y) * sy) / len2
            if t < 0 then t = 0 elseif t > 1 then t = 1 end
        end
        local qx, qy = A.x + sx * t - f.x, A.y + sy * t - f.y
        local ds2 = qx * qx + qy * qy
        if ds2 < f.near2 then
            local rawMin = math.huge
            for j = ia, ib do
                local p = path[j]
                local dx, dy = p.x - f.x, p.y - f.y
                local d2 = dx * dx + dy * dy
                if d2 < rawMin then rawMin = d2 end
            end
            local rm = math.sqrt(rawMin) - 0.25
            if rm > 0 and ds2 < rm * rm then return false end
        end
    end
    return true
end

function ArenaNav:_smoothInit(path, avoid)
    local n = #path
    local st = { path = path, n = n, out = { raw = path }, avoid = avoid }
    local ok = (self._walk ~= nil) and self._g and n > 2
    local edge
    if ok then
        edge = {}
        for k = 1, n do
            local p = path[k]
            if not (p.cx and p.cy) then ok = false break end
            edge[k] = self:_edgeAt(p.cx, p.cy)
        end
    end
    if not ok then
        for k = 1, n do st.out[k] = path[k] end
        st.done = true
        return st
    end
    st.edge = edge
    st.out[1] = path[1]
    st.anchor, st.i = 1, 3
    st.need = stretchMin(edge, 1, 3)
    return st
end

-- Runs the pull from where st stopped. sliceStart (a debugprofilestop
-- reading) bounds it to PATH_SLICE_MS from then, checked every
-- PATH_CLOCK_EVERY line tests as the search checks every PATH_CLOCK_EVERY
-- pops -- so a call always makes progress, and overshoots by at most a few
-- lines of SMOOTH_LOOKAHEAD cells. nil = run to the end. True when done;
-- false, ms-used-this-slice when it stopped for the clock.
function ArenaNav:_smoothRun(st, sliceStart)
    if st.done then return true end
    local path, n, out, edge = st.path, st.n, st.out, st.edge
    local anchor, i, need = st.anchor, st.i, st.need
    local clock = sliceStart and debugprofilestop
    local sinceClock = 0
    while i <= n do
        if clock then
            sinceClock = sinceClock + 1
            if sinceClock >= PATH_CLOCK_EVERY then
                sinceClock = 0
                local used = clock() - sliceStart
                if used > PATH_SLICE_MS then
                    st.anchor, st.i, st.need = anchor, i, need
                    return false, used
                end
            end
        end
        local a, b = path[anchor], path[i]
        local clear = (need > PATH_CLEAR_YD) and need or PATH_CLEAR_YD
        if i - anchor <= SMOOTH_LOOKAHEAD
            and self:WalkableLine(a.x, a.y, b.x, b.y, clear, nil, a.z)
            and (not st.avoid or self:_avoidLineOk(st.avoid, path, anchor, i)) then
            i = i + 1
            if i <= n and edge[i] < need then need = edge[i] end
        else
            out[#out + 1] = path[i - 1]
            anchor = i - 1
            i = anchor + 2
            if i <= n then need = stretchMin(edge, anchor, i) end
        end
    end
    out[#out + 1] = path[n]
    st.done = true
    return true
end

-- === PASSIVE UNBAKED-ARENA LOGGER =========================================
--
-- Rather than block on a dedicated capture session, let the owner's normal
-- play seed the next offline bake: the first time BotMove ticks in an arena
-- not in AA.ArenaNavMaps, log the player's position once (per map id, per
-- session) as an ARENA_CENTER line in aa.log, which tools/arena_nav/bake.py's
-- crop step can use as a seed.
function ArenaNav:NoteUnbaked(mapId, x, y)
    if not mapId then return end
    if AA.ArenaNavMaps and AA.ArenaNavMaps[mapId] then return end
    self._noted = self._noted or {}
    if self._noted[mapId] then return end
    self._noted[mapId] = true
    if AA.Log and AA.Log.Info then
        -- Debug for the same reason as ARENA_EXTENT below: a seed for an OFFLINE
        -- bake is developer output, and INFO reaches the customer's chat.
        AA.Log:Debug("ArenaNav", "ARENA_CENTER %d %.1f %.1f: unbaked arena, seed for offline bake",
            mapId, tonumber(x) or 0, tonumber(y) or 0)
    end
end

-- === WHERE THE MATCH IS ACTUALLY PLAYED ===================================
--
-- Owner 2026-08-23: *"capturing the mapname / tile number when we enter a new
-- map, then just log the centre of all coords i have ran around... then its
-- only THAT single tile we need, not all the tiles"*.
--
-- The grids are baked over the WHOLE INSTANCE, not the arena. Measured across
-- the 18 shipped files: 617 is 184x186 yd (an arena), while 1911 is
-- 3698x3166 yd and 2373 is 6052x5440 yd -- six kilometres of terrain no match
-- ever touches. That is why five of them were too large to decode and why the
-- 9.10 MB payload keeps the grids out of the shipped bundle.
--
-- Cropping cannot be derived from the data: walkable cells span ~99% of the
-- grid extent on the big maps, so a bounding box is the whole map. It needs a
-- CENTRE, and playing the map is what produces one.
--
-- NoteUnbaked above was built for exactly this and returns early for any map
-- already in ArenaNavMaps -- which is all 18 -- so it had never once fired.
-- This records the played extent for EVERY arena instead: min/max of where we
-- actually stood, logged as an ARENA_EXTENT line that
-- tools/arena_nav/crop_grid.py consumes directly.
--
-- Costs two comparisons per call and one log line per map per session.
local extent = nil

-- How far from the established centre a reading may be before it is treated as
-- a bad read rather than a place we walked. An arena is ~200 yd across; 1000 is
-- far beyond any of them and still well inside a map.
local EXTENT_SANE_YD = 1000

function ArenaNav:NotePlayed(mapId, x, y)
    if not (mapId and type(x) == "number" and type(y) == "number") then return end

    -- === ZERO IS A NUMBER ================================================
    --
    -- MEASURED the first time this ran, map 572, 2026-08-23: it logged
    --     centre 649.4 872.5  half-extent 649 x 872
    -- for an arena that is ~200 yd across, because a position read during
    -- zone-in came back (0, 0) and anchored the running MINIMUM at the map
    -- origin. The maxima were real -- the player was at (1297.6, 1676.3) --
    -- so the "centre" was just half of the max, and a crop around it would have
    -- kept the wrong half of the map.
    --
    -- This is the exact trap already recorded in the v2-movement-pathing rule
    -- ("never write a live position back into a static record -- ZERO IS A
    -- NUMBER"), and it is only a nil-check away from looking correct: 0 is a
    -- perfectly good number, so `type(x) == "number"` passes it happily.
    if x > -1 and x < 1 and y > -1 and y < 1 then return end

    if extent and extent.mapId ~= mapId then extent = nil end
    if not extent then
        extent = { mapId = mapId, minx = x, maxx = x, miny = y, maxy = y, n = 0, at = 0,
                   lastx = nil, lasty = nil }
    else
        -- A reading a kilometre from everything else we have seen on this map is
        -- a bad read, not a sprint. Rejecting it keeps one glitch from widening
        -- the crop box to the whole instance -- which is the very thing the crop
        -- exists to avoid.
        local cx = (extent.minx + extent.maxx) * 0.5
        local cy = (extent.miny + extent.maxy) * 0.5
        local dx, dy = x - cx, y - cy
        if (dx * dx + dy * dy) > (EXTENT_SANE_YD * EXTENT_SANE_YD) then return end
    end

    if x < extent.minx then extent.minx = x end
    if x > extent.maxx then extent.maxx = x end
    if y < extent.miny then extent.miny = y end
    if y > extent.maxy then extent.maxy = y end
    extent.n = extent.n + 1

    -- Log occasionally rather than per tick: the value only matters once the
    -- extent has stopped growing, and a line every 30 s is enough to survive a
    -- session that ends in a disconnect.
    local now = (GetTime and GetTime()) or 0
    if extent.at == 0 then extent.at = now; return end
    if (now - extent.at) < 30 then return end
    extent.at = now
    local cx = (extent.minx + extent.maxx) * 0.5
    local cy = (extent.miny + extent.maxy) * 0.5
    -- Only log when the box actually grew. The first run emitted 26 identical
    -- lines in one match; the value only matters once it has stopped changing.
    if extent.lastx and math.abs(cx - extent.lastx) < 1
        and math.abs(cy - extent.lasty) < 1 then return end
    extent.lastx, extent.lasty = cx, cy
    local rx = (extent.maxx - extent.minx) * 0.5
    local ry = (extent.maxy - extent.miny) * 0.5
    -- === LOG THE ARENA'S NAME, NOT JUST ITS ID ===========================
    --
    -- Owner 2026-08-24: "the one i struggle on the most is called cage of
    -- carnage?" -- and there was no way to answer that from here. The repo's
    -- own aa/core/data/id_map.lua names only 13 of the 18 baked maps, and it
    -- is WRONG about at least one: it has MUGAMBALA = 1672 and
    -- BLACK_ROOK_HOLD = 1911, while the client, standing in it, reports
    -- `GetInstanceInfo() -> name "Mugambala", instanceID 1911`. I repeated that
    -- table's claim back to the owner as a correction and it was the table that
    -- was wrong.
    --
    -- So take the name from the client, which cannot be out of date, and put it
    -- in the line that already exists. One extra call per map per 30s.
    local mapName
    pcall(function() mapName = Host.GetInstanceInfo and Host.GetInstanceInfo() end)
    mapName = AA.Unwrap and AA.Unwrap(mapName) or mapName
    if type(mapName) ~= "string" or mapName == "" then mapName = "?" end

    -- DEBUG, NOT INFO. This is a DEVELOPER capture aid: it exists to hand
    -- someone a ready-to-paste crop_grid.py command while playing an unbaked
    -- map. INFO reaches the CUSTOMER'S CHAT FRAME, so every player on an
    -- uncropped map got a line of Python tooling in chat every 30 seconds.
    --
    -- Owner asked for this twice -- "why am i still getting arenanav prompts
    -- about cropping python tools?" and then "i asked for this to be removed so
    -- it doesnt print at all lol". It is dropped to Debug rather than deleted
    -- because the capture is still the only way an unbaked map's centre is
    -- ever learned (see NotePlayed above, and the cropping work at [NAV-16.6]),
    -- and the structured ring records Debug regardless -- so the data is still
    -- there for whoever is actually doing a crop, and costs nobody a line of
    -- chat.
    AA.Log:Debug("ArenaNav",
        "ARENA_EXTENT %d (%s) centre %.1f %.1f  half-extent %.0f x %.0f  (%d samples)"
        .. ". Crop: python tools/arena_nav/crop_grid.py %d %.0f %.0f --write",
        mapId, mapName, cx, cy, rx, ry, extent.n, mapId, cx, cy)
end

startWarmTicker()

return ArenaNav
