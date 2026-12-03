--[[
    aalib/delaunay.lua -- Delaunay triangulation (Bowyer-Watson) for the host
    ==========================================================================
    Pure math module: turns a flat set of 2D points into a triangle mesh.
    No game-state reads at all (no ObjectPosition/WorldToScreen/etc.) -- this
    is why it ported near-verbatim from the competitor's DrawLib source
    (interface_delaunay.lua, 336 lines) with only cosmetic renames (no
    `<ns>.*` references, ASCII-only comments). See MD/06-srcengine/srcengine-port-plan.md
    section 5 and docs/aavec-api.md for the parent aavec library this feeds.

    Usage:
        local Delaunay = Host:Require('/scripts/autoazeroth/aavec/aalib/delaunay')
        local Point = Delaunay.Point
        local pts = { Point(0,0), Point(4,0), Point(4,4), Point(0,4) }
        local tris = Delaunay.triangulate(pts)   -- array of Triangle (p1/p2/p3)

    Notes:
        - `triangulate(points)` MUTATES the input array (appends 3 super-
          triangle points, then pops them again) and requires more than 3
          points (n > 3 -- for exactly 3 points it short-circuits to a single
          triangle, matching the source behavior).
        - Point/Edge/Triangle instances are cached and reused by (x,y)/
          identity key across calls; a periodic C_Timer ticker sweeps the
          caches so long play sessions don't grow them unbounded. The ticker
          registration is pcall-guarded in case C_Timer is ever unavailable
          in a host context (e.g. a future non-WoW test harness).
]]

-- ---------------------------------------------------------------------------
-- Locals declared BEFORE any function body that closes over them (ForceTaint
-- local-declaration-order discipline -- see docs/aavec-api.md and project
-- memory `aavec-draw-forcetaint`: a function defined before its captured
-- local exists resolves that name as a GLOBAL instead of an upvalue, and
-- reading an ordinary global from inside a tainted per-frame draw callback
-- throws under ForceTaint_Strong. This module has no per-frame game-state
-- reads, but the discipline is kept uniformly across the whole aalib surface
-- so nothing here becomes a foot-gun if it is ever called from a draw tick.)
-- ---------------------------------------------------------------------------
local setmt, tostr, aassert = setmetatable, tostring, assert
local m_max, m_sqrt, m_pairs, m_ipairs = math.max, math.sqrt, pairs, ipairs
local t_remove = table.remove

-- Caches
local pointCache = {}
local edgeCache = {}
local triangleCache = {}
local triangulations = {}

-- Heron's helper (returns 4*Area of triangle given side lengths)
local function heron(a, b, c)
    local v = (a + b + c) * (a + b - c) * (a - b + c) * (-a + b + c)
    return m_sqrt(v)
end

-- 2D cross product helper to check orientation
local function cross(p, q, r)
    local ax, ay = q.x - p.x, q.y - p.y
    local bx, by = r.x - q.x, r.y - q.y
    return (ax * by) - (ay * bx)
end

-- Point class
local Point = {}
Point.__index = Point

function Point.new(x, y)
    local key = x .. y -- keep original keying scheme (positional string concat)
    local cached = pointCache[key]
    if cached then
        return cached
    end
    local self = setmt({ x = x, y = y, id = 0 }, Point)
    pointCache[key] = self
    return self
end

function Point:__eq(other)
    return (self.x == other.x) and (self.y == other.y)
end

function Point:__tostring()
    return ("Point (%s) x: %.2f y: %.2f"):format(self.id, self.x, self.y)
end

function Point:dist2(other)
    local dx, dy = self.x - other.x, self.y - other.y
    return (dx * dx) + (dy * dy)
end

function Point:dist(other)
    return m_sqrt(self:dist2(other))
end

function Point:isInCircle(cx, cy, r)
    local dx = cx - self.x
    local dy = cy - self.y
    return ((dx * dx) + (dy * dy)) <= (r * r)
end

setmt(Point, { __call = function(_, x, y)
    return Point.new(x, y)
end })

-- Edge class
local Edge = {}
Edge.__index = Edge

function Edge.new(p1, p2)
    local cached = edgeCache[p1] and edgeCache[p1][p2]
    if cached then
        return cached
    end
    local self = setmt({ p1 = p1, p2 = p2 }, Edge)
    if not edgeCache[p1] then
        edgeCache[p1] = {}
    end
    edgeCache[p1][p2] = self
    return self
end

function Edge:__eq(other)
    return (self.p1 == other.p1) and (self.p2 == other.p2)
end

function Edge:__tostring()
    return ("Edge :\n  %s\n  %s"):format(tostr(self.p1), tostr(self.p2))
end

function Edge:same(other)
    return ((self.p1 == other.p1) and (self.p2 == other.p2))
            or ((self.p1 == other.p2) and (self.p2 == other.p1))
end

function Edge:length()
    return self.p1:dist(self.p2)
end

function Edge:getMidPoint()
    local mx = self.p1.x + ((self.p2.x - self.p1.x) / 2)
    local my = self.p1.y + ((self.p2.y - self.p1.y) / 2)
    return mx, my
end

setmt(Edge, { __call = function(_, p1, p2)
    return Edge.new(p1, p2)
end })

-- Triangle class
local Triangle = {}
Triangle.__index = Triangle

function Triangle.new(p1, p2, p3)
    if not p1 or not p2 or not p3 then
        return nil
    end
    local cached = triangleCache[p1] and triangleCache[p1][p2] and triangleCache[p1][p2][p3]
    if cached then
        return cached
    end
    if not triangleCache[p1] then
        triangleCache[p1] = {}
    end
    if not triangleCache[p1][p2] then
        triangleCache[p1][p2] = {}
    end
    local self = setmt({
        p1 = p1, p2 = p2, p3 = p3,
        e1 = Edge(p1, p2),
        e2 = Edge(p2, p3),
        e3 = Edge(p3, p1),
    }, Triangle)
    triangleCache[p1][p2][p3] = self
    return self
end

function Triangle:__tostring()
    return ("Triangle: \n  %s\n  %s\n  %s"):format(tostr(self.p1), tostr(self.p2), tostr(self.p3))
end

function Triangle:isCW()
    return cross(self.p1, self.p2, self.p3) < 0
end

function Triangle:isCCW()
    return cross(self.p1, self.p2, self.p3) > 0
end

function Triangle:getSidesLength()
    return self.e1:length(), self.e2:length(), self.e3:length()
end

function Triangle:getCenter()
    local cx = (self.p1.x + self.p2.x + self.p3.x) / 3
    local cy = (self.p1.y + self.p2.y + self.p3.y) / 3
    return cx, cy
end

function Triangle:getCircumCenter()
    local p1, p2, p3 = self.p1, self.p2, self.p3
    local d = ((p1.x * (p2.y - p3.y)) + (p2.x * (p3.y - p1.y)) + (p3.x * (p1.y - p2.y))) * 2
    local ux = (((p1.x * p1.x + p1.y * p1.y) * (p2.y - p3.y))
            + ((p2.x * p2.x + p2.y * p2.y) * (p3.y - p1.y))
            + ((p3.x * p3.x + p3.y * p3.y) * (p1.y - p2.y)))
    local uy = (((p1.x * p1.x + p1.y * p1.y) * (p3.x - p2.x))
            + ((p2.x * p2.x + p2.y * p2.y) * (p1.x - p3.x))
            + ((p3.x * p3.x + p3.y * p3.y) * (p2.x - p1.x)))
    return ux / d, uy / d
end

function Triangle:getCircumRadius()
    local s1, s2, s3 = self:getSidesLength()
    return (s1 * s2 * s3) / heron(s1, s2, s3)
end

function Triangle:getCircumCircle()
    local cx, cy = self:getCircumCenter()
    return cx, cy, self:getCircumRadius()
end

function Triangle:getArea()
    local s1, s2, s3 = self:getSidesLength()
    return heron(s1, s2, s3) / 4
end

function Triangle:inCircumCircle(p)
    return p:isInCircle(self:getCircumCircle())
end

setmt(Triangle, { __call = function(_, p1, p2, p3)
    return Triangle.new(p1, p2, p3)
end })

-- Public module
local Delaunay = { Point = Point, Edge = Edge, Triangle = Triangle, convexMultiplier = 1000 }

-- Simple fingerprint of point set to cache triangulations
local function fingerprint(points)
    local a, b = 31, 59
    local h = 0
    for _, pt in m_ipairs(points) do
        h = (h * a) + pt.x
        h = (h * b) + pt.y
    end
    return tostr(h)
end

local scratchEdges = {}

function Delaunay.triangulate(points)
    local n = #points
    aassert(n > 2, "Cannot triangulate, needs more than 3 vertices")

    local fp = fingerprint(points)
    local cached = triangulations[fp]
    if cached then
        return cached
    end

    if n == 3 then
        local tri = { Triangle(points[1], points[2], points[3]) }
        triangulations[fp] = tri
        return tri
    end

    local maxTris = n * 4

    -- Bounding box and assign ids
    local minx, miny = points[1].x, points[1].y
    local maxx, maxy = minx, miny
    for id = 1, #points do
        local p = points[id]
        p.id = id
        if p.x < minx then minx = p.x end
        if p.y < miny then miny = p.y end
        if p.x > maxx then maxx = p.x end
        if p.y > maxy then maxy = p.y end
    end

    local mul = Delaunay.convexMultiplier
    local dx, dy = (maxx - minx) * mul, (maxy - miny) * mul
    local dmax = m_max(dx, dy)
    local cx, cy = (minx + maxx) * 0.5, (miny + maxy) * 0.5

    -- Super triangle
    local p1 = Point(cx - (2 * dmax), cy - dmax)
    local p2 = Point(cx, cy + (2 * dmax))
    local p3 = Point(cx + (2 * dmax), cy - dmax)
    p1.id, p2.id, p3.id = n + 1, n + 2, n + 3
    points[p1.id], points[p2.id], points[p3.id] = p1, p2, p3

    local tris = { Triangle(points[n + 1], points[n + 2], points[n + 3]) }

    -- Bowyer-Watson
    for i = 1, n do
        local p = points[i]
        -- clear scratch edges
        for k = #scratchEdges, 1, -1 do
            scratchEdges[k] = nil
        end

        local tcount = #tris
        for t = tcount, 1, -1 do
            local tri = tris[t]
            if tri:inCircumCircle(p) then
                scratchEdges[#scratchEdges + 1] = tri.e1
                scratchEdges[#scratchEdges + 1] = tri.e2
                scratchEdges[#scratchEdges + 1] = tri.e3
                t_remove(tris, t)
            end
        end

        -- remove duplicate edges
        for a = #scratchEdges - 1, 1, -1 do
            for b = #scratchEdges, a + 1, -1 do
                if scratchEdges[a] and scratchEdges[b] and scratchEdges[a]:same(scratchEdges[b]) then
                    t_remove(scratchEdges, a)
                    t_remove(scratchEdges, b - 1)
                end
            end
        end

        -- re-triangulate the cavity
        for e = 1, #scratchEdges do
            local count = #tris
            aassert(count <= maxTris, "Generated more than needed triangles")
            tris[count + 1] = Triangle(scratchEdges[e].p1, scratchEdges[e].p2, p)
        end
    end

    -- remove triangles sharing super-triangle vertices
    for t = #tris, 1, -1 do
        local tri = tris[t]
        if (tri.p1.id > n) or (tri.p2.id > n) or (tri.p3.id > n) then
            t_remove(tris, t)
        end
    end

    -- pop super points
    for _ = 1, 3 do
        t_remove(points)
    end

    triangulations[fp] = tris
    return tris
end

-- Periodically clear caches so a long play session doesn't grow them
-- unbounded. pcall-guarded: C_Timer is a standard WoW API and should always
-- be present, but this module has no other dependency on the game client at
-- all, so the guard costs nothing and keeps it safely loadable anywhere.
pcall(function()
    C_Timer.NewTicker(5, function()
        wipe(triangleCache)
        wipe(edgeCache)
        wipe(pointCache)
        wipe(triangulations)
    end)
end)

return Delaunay
