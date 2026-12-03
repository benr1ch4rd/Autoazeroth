-- aa/systems/route_overlay.lua
-- AA.RouteOverlay -- the selected flight route, drawn in the world, always.
--
-- Owner, 2026-08-06: "the actual routes that we fly, in my dropdown list...
-- can we have those routes ALWAYS VISIBLE, the nodes, then a white line to
-- each node. the nodes will be Z (terrain) + Cruise altitude. we re-render
-- this 60hz."
--
-- Always visible means exactly that: it does NOT wait for the bot to be
-- running. The gatherer's own RouteMode.waypoints only exists once a run has
-- built the flight-line cache, so this reads the selection directly through
-- Gather.SelectedRouteWorldPoints() -- the same resolver the run uses, dropdown
-- / "auto" / per-zone fallback and all.
--
-- === THE TERRAIN HEIGHT IS CACHED, NOT PROBED PER FRAME ==================
--
-- A route is hundreds of points (the live one measured 249) and each node's
-- height needs a downward TraceLine. Tracing 249 rays every frame at 60Hz is
-- ~15,000 traces a second, which is precisely the kind of thing the owner had
-- just finished complaining about: "theyre killing FPS."
--
-- So the height is solved ONCE per node and kept. Solving is spread over
-- frames (SOLVE_PER_FRAME) so selecting a route never stutters, and the whole
-- cache is thrown away and rebuilt when the route selection changes. What
-- happens at 60Hz is only the DRAWING, which is what the owner asked to be
-- re-rendered anyway -- the geometry does not move, so recomputing it would
-- buy nothing but heat.
--
-- === "60HZ" IS ALREADY WHAT YOU GET, AND REBUILDING AT 60HZ IS NOT IT =====
--
-- The owner asked for a 60Hz re-render. On the vector backend that is what
-- happens for free: the layer is RETAINED and replayed every frame by
-- AA.VectorDraw's own painter (navigation.lua:2631). What this file controls is
-- how often the SHAPE LIST is rebuilt, and rebuilding it per frame costs real
-- work for no visible difference -- navigation.lua rebuilds at 15Hz for exactly
-- this reason and documents that it "still renders smoothly rather than
-- flickering at 15 Hz".
--
-- Route geometry does not move at all: the nodes are fixed world points. So the
-- rebuild is throttled and the render stays at frame rate. Given the owner
-- raised this in the same breath as "theyre killing FPS", spending frames
-- re-recording a static shape list would have been the wrong reading of the
-- request.
--
-- === AND ONLY WHAT IS NEAR YOU IS DRAWN ==================================
--
-- Beyond DRAW_RADIUS a node is a sub-pixel dot behind the camera or on the
-- other side of the map, costing a primitive to be invisible. The radius is
-- generous (1000 yd, matching the object scan) so the route still reads as a
-- continuous line ahead of you.
local Host, AA = ...

local LOG = "RouteOverlay"

local RouteOverlay = {
    _sig = nil,      -- signature of the cached route; a change rebuilds
    _nodes = nil,    -- { {x, y, z, solved=bool}, ... } in world coords
    _solveAt = 1,    -- next index to solve a height for
}

local LAYER = "aaroute"

-- White, per the owner's spec. The nodes take the same white at lower alpha so
-- the line reads as the primary shape and the nodes as stops along it.
local COL_LINE = { 1.0, 1.0, 1.0 }
local COL_NODE = { 1.0, 1.0, 1.0 }

local NODE_RADIUS   = 2.0     -- yd
local DRAW_RADIUS   = 1000    -- yd from the player; beyond this, skip
local SOLVE_PER_FRAME = 12    -- terrain probes per frame while warming the cache
local REBUILD_HZ    = 15      -- shape-list rebuilds/sec; the painter renders every frame
local PROBE_ABOVE   = 300     -- yd above the recorded point to start the down-trace

-- NOT the picker navigation.lua uses, and it must become it. This is the
-- vector-first pair: the vector backend when it is actually available, WorldDraw
-- as the textured fallback. `AA.VectorDraw or ...` is not equivalent -- the table
-- can exist while the vendored vector tree failed to load, and Available() is
-- what distinguishes those.
--
-- HANDOFF, final review 2026-09-26. This comment claimed to be the same picker
-- navigation.lua uses. It has not been since 2026-09-25, when navigation's picker
-- started reading nav.draw_backend -- and it is now false in a second way, because
-- that picker is one call away on AA.Navigation.Draw.geometryLib() and this file
-- demonstrably does not make it. Review finding 2 named five consumers on the
-- retired backend; only aa/systems/travel.lua:1472 was moved (it is the worked
-- example to copy). Still outstanding, each for its owner:
--   aa/systems/route_overlay.lua  -- this function: the same three-line
--                                    geometryLib() call travel.lua now makes.
--   aa/systems/fishing.lua:3063   -- returns outright with no VectorDraw, so it
--                                    needs a WorldDraw fallback branch FIRST.
--   aa/systems/flight.lua:6003    -- same vector-first pair in _initFlightDraw.
--   aa/scripts/route-recorder/recorder.lua -- DONE 2026-09-30: it is now a
--                                    hook on AA.Navigation's draw pass, not
--                                    a picker of its own.
-- Until then, setting nav.draw_backend to "texture" leaves three of the five
-- overlays on the vector pipeline, which is the frame-rate cost the switch exists
-- to remove.
local function drawBackend()
    if AA.VectorDraw and AA.VectorDraw:Available() then return AA.VectorDraw end
    return AA.WorldDraw
end

function RouteOverlay:Enabled()
    -- DEFAULTS OFF. It shipped defaulting ON, because "ALWAYS VISIBLE" is what
    -- was asked for -- and the owner's reaction to seeing it was "lets remove
    -- all those draws for the route that looks insane!!!". A 249-node route
    -- drawn as discs and lines is a wall of geometry, not a readable path.
    --
    -- The code stays: the feature works, was verified live (249 nodes, all
    -- heights solved), and the objection is to how it LOOKS rather than to
    -- whether it functions. Flip nav.show_route to true to bring it back, and
    -- it wants a lighter presentation -- fewer nodes, a thinner line, or only
    -- the stretch ahead -- before it is worth looking at again.
    local v = AA.Config and AA.Config:Get("nav.show_route", false)
    return v == true
end

-- Rebuild when the selection changes. Cheap no-op otherwise.
function RouteOverlay:_sync()
    local G = AA._HerbMinerGather
    if not (G and G.SelectedRouteWorldPoints) then
        self._sig, self._nodes = nil, nil
        return false
    end

    local pts, sig
    local ok = pcall(function() pts, sig = G.SelectedRouteWorldPoints() end)
    if not ok or type(pts) ~= "table" or #pts == 0 then
        self._sig, self._nodes = nil, nil
        return false
    end

    if sig ~= self._sig then
        self._sig = sig
        self._nodes = {}
        for i = 1, #pts do
            self._nodes[i] = { x = pts[i].x, y = pts[i].y, z = pts[i].z, solved = false }
        end
        self._solveAt = 1
        AA.Log:Debug(LOG, "route overlay: %d node(s) [%s], solving heights.",
            #self._nodes, tostring(sig))
    end
    return true
end

-- Terrain + cruise altitude, a few nodes per frame.
function RouteOverlay:_solveSome()
    local nodes = self._nodes
    if not nodes or self._solveAt > #nodes then return end
    local F = AA.Flight
    if not (F and F.TerrainBelow) then return end

    local cruise = 40
    pcall(function() cruise = tonumber(F:GetCruiseAltitude()) or 40 end)

    local done = 0
    while self._solveAt <= #nodes and done < SOLVE_PER_FRAME do
        local n = nodes[self._solveAt]
        self._solveAt = self._solveAt + 1
        done = done + 1
        if not n.solved then
            -- Trace from well ABOVE the recorded point. A route point recorded
            -- at ground level would otherwise start its down-trace already
            -- underneath an overhang and find the wrong surface.
            local ground = F:TerrainBelow(n.x, n.y, n.z + PROBE_ABOVE)
            if type(ground) == "number" then
                n.z = ground + cruise
            else
                n.z = n.z + cruise
            end
            n.solved = true
        end
    end

    if self._solveAt > #nodes then
        AA.Log:Debug(LOG, "route overlay: heights solved for %d node(s).", #nodes)
    end
end

function RouteOverlay:_draw()
    local WD = drawBackend()
    local nodes = self._nodes
    if not (WD and nodes and #nodes > 0) then return end

    local px, py, pz
    pcall(function()
        if AA.ObjectManager and AA.ObjectManager.GetPlayerPosition then
            px, py, pz = AA.ObjectManager:GetPlayerPosition()
        end
    end)
    if not px then return end

    WD:Begin(LAYER)

    local r2 = DRAW_RADIUS * DRAW_RADIUS
    local prev, prevNear = nil, false
    for i = 1, #nodes do
        local n = nodes[i]
        if n.solved then
            local dx, dy = px - n.x, py - n.y
            local near = (dx * dx + dy * dy) <= r2
            if near then
                WD:Circle(LAYER, n.x, n.y, n.z, NODE_RADIUS,
                    COL_NODE[1], COL_NODE[2], COL_NODE[3], 0.18, 0.85)
            end
            -- Draw the segment when EITHER end is in range, so the line runs
            -- to the edge of the radius rather than stopping a node early and
            -- leaving a visible gap.
            if prev and (near or prevNear) then
                WD:Line(LAYER, prev.x, prev.y, prev.z, n.x, n.y, n.z,
                    COL_LINE[1], COL_LINE[2], COL_LINE[3], 0.9, 2)
            end
            prev, prevNear = n, near
        end
    end

    WD:Finish(LAYER)
end

function RouteOverlay:Clear()
    local WD = drawBackend()
    if not WD then return end
    pcall(function() WD:Begin(LAYER) WD:Finish(LAYER) end)
end

function RouteOverlay:Init()
    if self._driver then return end
    local driver = CreateFrame("Frame", nil, UIParent)
    local wasDrawing = false
    local accum = 0
    driver:SetScript("OnUpdate", function(_, elapsed)
        accum = accum + (elapsed or 0)
        if accum < (1 / REBUILD_HZ) then return end
        accum = 0
        if not RouteOverlay:Enabled() then
            if wasDrawing then RouteOverlay:Clear() wasDrawing = false end
            return
        end
        if not RouteOverlay:_sync() then
            if wasDrawing then RouteOverlay:Clear() wasDrawing = false end
            return
        end
        RouteOverlay:_solveSome()
        RouteOverlay:_draw()
        wasDrawing = true
    end)
    self._driver = driver
end

AA.RouteOverlay = RouteOverlay
RouteOverlay:Init()

return RouteOverlay
