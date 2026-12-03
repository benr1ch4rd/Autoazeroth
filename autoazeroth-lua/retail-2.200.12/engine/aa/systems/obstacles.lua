-- aa/systems/obstacles.lua -- game objects the navmesh does not have.
--
-- Owner, 2026-10-20, Orgrimmar: "bot is still getting stuck on objects lol" /
-- "this isnt good enough. we need to avoid all objects!?" -- and, an hour later,
-- "all objects in orgrimmar are a huge issue it seems".
--
-- Measured that morning: pinned at (1760, -4513) in The Drag, five jumps, "stuck
-- recovery exhausted". The only game object within 12 yd was "Gotri's Travelling
-- Gear" (GameObjectType 5) 2.1 yd away. Then at (1949, -4340), Valley of Wisdom,
-- a "STEP ahead" that no jump cleared, 7 yd from a "Mighty Blaze" (type 8).
--
-- WHY NOTHING SAW THEM:
--   * the mmaps are built from the map tiles and the vmaps -- terrain, WMOs and
--     the static M2 doodads placed in the ADTs (TrinityCore's vmap4extractor,
--     MDDF + WMO doodad sets). A game object the SERVER spawns is in none of
--     those: AANav's /column at Gotri's gear has open navmesh at its centre;
--   * TraceLine on this client is limited to flags 0x111; the M2-hit flags crash
--     classic_beta (MD memory "traceline-flags-crash"), so the Lidar cannot see
--     them either -- "path ahead reads open";
--   * everything in the client's object manager IS such a spawn: a static doodad
--     is not an object at all. So the object manager is exactly the list of what
--     the mesh is missing.
--
-- WHAT THIS MODULE DOES. Presses no keys, makes no requests; it answers:
--   Obstacles:Near(px, py, pz, range)   the footprints round a point
--   Obstacles:RouteCircles(map, ...)    the circles a route request carries as
--                                       `obstacles` (aa/systems/nav.lua) -- the
--                                       server bends every batch round them
--   Obstacles.SegmentHit / .Detour      the geometry Steering uses to walk round
--                                       one the route still crosses
--
-- THE FOOTPRINT. ObjectBoundingRadius answers garbage for a game object on this
-- client (measured 2026-10-20: -1e-07, 0, 8.8e+24 on three objects in a row), so
-- the radius is a per-type default, scaled by ObjectHeight (which IS plausible:
-- Mighty Blaze 2.8-5.6, Mailbox 2.1, a hanging sign 0.45), plus the player's own
-- half-width. A stall against an object teaches its real size (LearnSize, kept
-- per NAME, so all 68 Mighty Blazes in Orgrimmar learn from one).
--
-- An object the route is going TO is never a wall: a circle that holds the
-- destination is shrunk until it does not, and dropped if that leaves nothing.
local Host, AA = ...

local Obstacles = {}

Obstacles.PAD = 0.7            -- yd added to every footprint: our own half-width plus slack
Obstacles.MAX_R = 8.0          -- yd, never bigger than this (the server takes up to 12)
Obstacles.MAX_SENT = 64        -- circles on one route request (the server reads 64)
Obstacles.SCAN_S = 0.5         -- s between object-manager walks
Obstacles.ROUTE_RANGE = 100    -- yd from the start a route's circles are read
Obstacles.FLAT_H = 0.5         -- yd: an object this short is walked over (a decal, a rug)
Obstacles.OVERHEAD_YD = 2.2    -- an object whose base is this far above the feet is overhead
Obstacles.BELOW_YD = 3.0       -- ...and this far below them, on another floor
Obstacles.DEST_KEEP = 0.6      -- yd the destination is kept OUTSIDE a shrunk circle
Obstacles.MIN_R = 0.8          -- a shrunk circle smaller than this is dropped
local SIZES_KEY = "nav.object_sizes"

-- GameObjectType -> base radius (yd, before PAD), or false = never an obstacle.
-- MD/03-api/unlocker-apis.md [UNL-3.12]. When unsure, it is an obstacle.
local TYPE_R = {
    [0]  = false,  -- Door: in the WMO, and open or shut on the day
    [1]  = false,  -- Button: levers in walls
    [2]  = 1.0,    -- Questgiver (a wanted board)
    [3]  = 0.9,    -- Chest (crates, barrels, lockboxes)
    [4]  = 1.0,    -- Binder
    [5]  = 1.0,    -- Generic: carts, gear piles, posts, braziers, signs on poles
    [6]  = false,  -- Trap: invisible
    [7]  = 0.6,    -- Chair
    [8]  = 1.2,    -- SpellFocus: fires, forges, anvils, cooking braziers
    [9]  = 0.6,    -- Text (a plaque on a stand)
    [10] = 1.0,    -- Goober
    [11] = false,  -- TransportElevator: walked ON
    [12] = false,  -- AreaDamage
    [13] = false,  -- Camera
    [14] = false,  -- Mapobject: walked on
    [15] = false,  -- MoTransportShip
    [16] = 0.5,    -- DuelFlag
    [17] = false,  -- FishingNode: in the water
    [18] = 1.0,    -- Ritual
    [19] = 0.8,    -- Mailbox
    [20] = false,
    [21] = 1.0,    -- GuardPost
    [22] = false,  -- SpellCaster: portals, walked into
    [23] = 1.5,    -- MeetingStone
    [24] = 0.8,    -- FlagStand
    [25] = false,  -- FishingHole
    [26] = false,  -- FlagDrop
    [29] = false,  -- ControlZone
    [30] = false,  -- AuraGenerator
    [31] = false,
    [32] = 0.8,    -- BarberChair
    [33] = false,  -- DestructibleBuilding: in the mesh's place, too big to circle
    [34] = 1.5,    -- GuildBank
    [35] = false,  -- Trapdoor: walked over
    [50] = 1.0,    -- GatheringNode (ore stands up; a herb is cheap to step round)
}
Obstacles.TYPE_R = TYPE_R

-- A tall object stands wider: base * (1 + HEIGHT_K * (h - 1)), h in yd, capped.
-- Measured anchors: a Mailbox (h 2.1) ~1 yd; a Mighty Blaze pit (h 5.6) pinned
-- us 5-7 yd from its centre (2026-10-14 and 2026-10-20).
local HEIGHT_K = 0.35

local function finite(v)
    return type(v) == "number" and v == v and v > -1e7 and v < 1e7 and (v - v) == 0
end

-- PURE. Base footprint radius (PAD included) for a type and height, or nil.
-- `t` nil (unreadable) counts as Generic; `h` nil (unreadable) as 1.5 yd.
function Obstacles.Footprint(t, h)
    local base = TYPE_R[t]
    if t == nil then base = TYPE_R[5] end
    if base == nil then base = 1.0 end           -- a type not in the table: an obstacle
    if base == false then return nil end
    if finite(h) then
        if h < Obstacles.FLAT_H then return nil end
    else
        h = 1.5
    end
    local scale = 1 + HEIGHT_K * math.max(0, h - 1)
    local r = base * math.min(scale, 3.5) + Obstacles.PAD
    if r > Obstacles.MAX_R then r = Obstacles.MAX_R end
    return math.floor(r * 10 + 0.5) / 10
end

-- === LEARNED SIZES ========================================================
local sizes, sizesLoaded = {}, false

local function sizesLoad()
    sizesLoaded = true
    if not (AA.Config and AA.Config.Get) then return end
    local saved
    pcall(function() saved = AA.Config:Get(SIZES_KEY, nil) end)
    if type(saved) ~= "table" then return end
    for name, r in pairs(saved) do
        if type(name) == "string" and finite(r) and r > 0 then
            sizes[name] = math.min(r, Obstacles.MAX_R)
        end
    end
end

-- A stall pinned us `r` yd from the centre of an object called `name`: every
-- object of that name is at least that big from now on. Returns true when the
-- size grew.
function Obstacles:LearnSize(name, r)
    if not sizesLoaded then sizesLoad() end
    if type(name) ~= "string" or name == "" or name == "?" or not finite(r) then return false end
    r = math.min(math.floor(r * 10 + 0.5) / 10, Obstacles.MAX_R)
    if (sizes[name] or 0) >= r then return false end
    sizes[name] = r
    if AA.Config and AA.Config.Set then pcall(function() AA.Config:Set(SIZES_KEY, sizes) end) end
    return true
end

function Obstacles:Sizes()
    if not sizesLoaded then sizesLoad() end
    return sizes
end

function Obstacles:ClearSizes()
    sizes, sizesLoaded = {}, true
    if AA.Config and AA.Config.Set then pcall(function() AA.Config:Set(SIZES_KEY, {}) end) end
end

-- === THE SCAN =============================================================
--
-- What never changes about an object (its type, height, name) is read once per
-- guid; its position is read on every scan. Natives through Host (rawget(_G) is
-- nil in a bundle -- MD memory), all under pcall, unwrapped.
local static = {}              -- guid -> { t, h, name, id }
local staticN = 0
local cache = { at = -1, list = {} }

local function num(v)
    if AA.UnwrapNum then
        local ok, u = pcall(AA.UnwrapNum, v)
        if ok then v = u end
    end
    return tonumber(v)
end

local function readStatic(ob, guid)
    local s = guid and static[guid]
    if s then return s end
    local ptr = rawget(ob, "truePointer") or rawget(ob, "pointer")
    local t, h, name, id
    if ptr then
        if type(Host.GameObjectType) == "function" then
            local ok, v = pcall(Host.GameObjectType, ptr)
            if ok then t = num(v) end
        end
        if type(Host.ObjectHeight) == "function" then
            local ok, v = pcall(Host.ObjectHeight, ptr)
            if ok then h = num(v) end
        end
    end
    pcall(function() name = ob.name end)
    if AA.Unwrap then
        local ok, u = pcall(AA.Unwrap, name)
        if ok then name = u end
    end
    pcall(function() id = ob.id end)
    -- An absurd height is a failed read, not a tower.
    if h and not (finite(h) and h >= 0 and h < 60) then h = nil end
    s = { t = t, h = h, name = (type(name) == "string") and name or nil, id = id }
    if guid then
        if staticN > 4000 then static, staticN = {}, 0 end
        static[guid] = s
        staticN = staticN + 1
    end
    return s
end

function Obstacles:Enabled()
    local on = true
    pcall(function() on = AA.Config:Get("nav.avoid_objects", true) ~= false end)
    return on
end

-- Every collidable spawned object the object manager holds now, each as
-- { x, y, z, r, h, t, name, id, guid }. Cached SCAN_S.
function Obstacles:Scan(now)
    now = now or (GetTime and GetTime()) or 0
    if (now - cache.at) < Obstacles.SCAN_S and cache.at >= 0 then return cache.list end
    cache.at = now
    local out = {}
    local OM = AA.ObjectManager
    -- "objects" is the engine key. OM:List("gameobjects") -- the AA name -- is
    -- always EMPTY (measured 2026-10-20: gameobjects=0 objects=192), which is
    -- why Steering:_noteObject never blamed an object for four days.
    local okL, list = pcall(function() return OM and OM:List("objects") end)
    if okL and type(list) == "table" then
        if not sizesLoaded then sizesLoad() end
        for _, ob in pairs(list) do
            local okP, x, y, z = pcall(function() return ob.position() end)
            if okP and finite(x) and finite(y) and not (x == 0 and y == 0) then
                local guid
                pcall(function() guid = ob.guid end)
                if type(guid) ~= "string" then guid = nil end
                local s = readStatic(ob, guid)
                local r = Obstacles.Footprint(s.t, s.h)
                if r and s.name and sizes[s.name] and sizes[s.name] > r then r = sizes[s.name] end
                if r then
                    out[#out + 1] = { x = x, y = y, z = finite(z) and z or nil, r = r, h = s.h,
                                      t = s.t, name = s.name, id = s.id, guid = guid }
                end
            end
        end
    end
    cache.list = out
    return out
end

-- Is this footprint on the floor a body at height `refZ` walks on?
-- An unreadable height on either side is a yes.
function Obstacles.AtHeight(o, refZ)
    if not (finite(refZ) and finite(o.z)) then return true end
    if o.z > refZ + Obstacles.OVERHEAD_YD then return false end
    local top = o.z + (finite(o.h) and o.h or 1.5)
    if top < refZ - Obstacles.BELOW_YD + 2 and o.z < refZ - Obstacles.BELOW_YD then return false end
    return true
end

-- Footprints within `range` of (px, py) at the feet's height, learned ones
-- (AA.Blocked's objects) included.
function Obstacles:Near(px, py, pz, range, now)
    local out = {}
    if not (finite(px) and finite(py)) then return out end
    range = range or 20
    if self:Enabled() then
        local list = self:Scan(now)
        for i = 1, #list do
            local o = list[i]
            local d = math.sqrt((o.x - px) ^ 2 + (o.y - py) ^ 2)
            if d <= range + o.r and Obstacles.AtHeight(o, pz) then out[#out + 1] = o end
        end
    end
    -- Learned blockers -- a stall against something, or an object a stall
    -- sized -- are kept by AA.Blocked; they apply whatever the setting.
    local B = AA.Blocked
    if B and B.Objects then
        local okB, objs = pcall(B.Objects, B)
        local map
        pcall(function() map = AA.Nav and AA.Nav.ResolveMapId and AA.Nav:ResolveMapId() end)
        if okB and type(objs) == "table" then
            for _, e in pairs(objs) do
                if type(e) == "table" and finite(e.x) and finite(e.y) and finite(e.r)
                    and (map == nil or e.map == nil or e.map == map) then
                    local d = math.sqrt((e.x - px) ^ 2 + (e.y - py) ^ 2)
                    if d <= range + e.r and Obstacles.AtHeight({ z = e.z, h = 2 }, pz) then
                        out[#out + 1] = { x = e.x, y = e.y, z = e.z, r = e.r, learned = true,
                                          name = e.name or "learned blocker", id = e.id }
                    end
                end
            end
        end
    end
    return out
end

-- === GEOMETRY (PURE) ======================================================

-- Distance from (cx, cy) to the segment a -> b, and the parameter t of the
-- nearest point.
local function segDist(ax, ay, bx, by, cx, cy)
    local dx, dy = bx - ax, by - ay
    local l2 = dx * dx + dy * dy
    local t = 0
    if l2 > 1e-9 then t = ((cx - ax) * dx + (cy - ay) * dy) / l2 end
    if t < 0 then t = 0 elseif t > 1 then t = 1 end
    local qx, qy = ax + dx * t, ay + dy * t
    return math.sqrt((qx - cx) ^ 2 + (qy - cy) ^ 2), t
end
Obstacles.SegDist = segDist

-- The first circle of `list` the segment a -> b passes through (strictly
-- inside its radius times `shrink`), nearest along the segment. A circle that
-- holds `a` is not "hit": we are standing in it (the stuck ladder's business),
-- and one that holds `b` -- the point being walked to -- is not either.
function Obstacles.SegmentHit(ax, ay, bx, by, list, shrink)
    shrink = shrink or 1
    local best, bestT
    for i = 1, #(list or {}) do
        local o = list[i]
        local r = o.r * shrink
        if math.sqrt((ax - o.x) ^ 2 + (ay - o.y) ^ 2) > r and math.sqrt((bx - o.x) ^ 2 + (by - o.y) ^ 2) > r then
            local d, t = segDist(ax, ay, bx, by, o.x, o.y)
            if d < r and (not bestT or t < bestT) then best, bestT = o, t end
        end
    end
    return best, bestT
end

-- The way round circle `c` from a to b on side `dir` (+1 counter-clockwise,
-- -1 clockwise): tangent from a, arc vertices no more than 45 deg apart at a
-- radius whose chords stay outside c.r + margin, tangent to b. Returns the
-- points BETWEEN a and b (not a or b themselves) and the length a -> ... -> b.
function Obstacles.Detour(ax, ay, bx, by, c, dir, margin)
    local R = c.r + (margin or 0.3)
    local function tangentAngle(px, py, leaving)
        local dx, dy = px - c.x, py - c.y
        local d = math.sqrt(dx * dx + dy * dy)
        local th = math.atan2(dy, dx)
        if d <= R then return th end
        local alpha = math.acos(R / d)
        -- Leaving a (going round in `dir`): ahead of a's angle; arriving at b: behind it.
        if leaving then return th + dir * alpha end
        return th - dir * alpha
    end
    local t0 = tangentAngle(ax, ay, true)
    local t1 = tangentAngle(bx, by, false)
    local sweep = (t1 - t0) * dir
    local TWO = 2 * math.pi
    sweep = sweep % TWO
    -- Near 2*pi is "no sweep" wrapped round by rounding.
    if sweep > TWO - 1e-6 then sweep = 0 end
    local n = math.max(1, math.ceil(sweep / (math.pi / 4)))
    local step = sweep / n
    local Rv = R / math.cos(step / 2)
    local pts = {}
    pts[1] = { x = c.x + R * math.cos(t0), y = c.y + R * math.sin(t0) }
    for k = 1, n - 1 do
        local a = t0 + dir * step * k
        pts[#pts + 1] = { x = c.x + Rv * math.cos(a), y = c.y + Rv * math.sin(a) }
    end
    if sweep > 1e-3 then
        pts[#pts + 1] = { x = c.x + R * math.cos(t1), y = c.y + R * math.sin(t1) }
    end
    -- Drop a point that sits on a or b (an end inside the margin).
    local out = {}
    for i = 1, #pts do
        local p = pts[i]
        if math.sqrt((p.x - ax) ^ 2 + (p.y - ay) ^ 2) > 0.2 and math.sqrt((p.x - bx) ^ 2 + (p.y - by) ^ 2) > 0.2 then
            out[#out + 1] = p
        end
    end
    local len, lx, ly = 0, ax, ay
    for i = 1, #out do
        len = len + math.sqrt((out[i].x - lx) ^ 2 + (out[i].y - ly) ^ 2)
        lx, ly = out[i].x, out[i].y
    end
    len = len + math.sqrt((bx - lx) ^ 2 + (by - ly) ^ 2)
    return out, len
end

-- PURE. Footprints -> the request's `obstacles` { {x, y, z, r}, ... }: at the
-- route's height, nearest the straight start -> end line first, at most
-- MAX_SENT; a circle holding the destination shrunk to leave it DEST_KEEP
-- outside (dropped when that leaves less than MIN_R). One holding the START is
-- sent as it is: the server walks a start inside a circle out round its rim.
function Obstacles.Circles(list, sx, sy, sz, ex, ey, ez)
    local keep = {}
    for i = 1, #(list or {}) do
        local o = list[i]
        if type(o) == "table" and finite(o.x) and finite(o.y) and finite(o.r) and o.r > 0 then
            if Obstacles.AtHeight(o, sz) or Obstacles.AtHeight(o, ez) then
                local r = o.r
                local dd = math.sqrt((o.x - ex) ^ 2 + (o.y - ey) ^ 2)
                if dd < r + Obstacles.DEST_KEEP then r = dd - Obstacles.DEST_KEEP end
                if r >= Obstacles.MIN_R then
                    local d = segDist(sx, sy, ex, ey, o.x, o.y)
                    keep[#keep + 1] = { o = o, r = math.min(r, Obstacles.MAX_R), d = d }
                end
            end
        end
    end
    table.sort(keep, function(a, b) return a.d < b.d end)
    local out = {}
    local function tenth(v) return math.floor(v * 10 + 0.5) / 10 end
    for i = 1, math.min(#keep, Obstacles.MAX_SENT) do
        local k = keep[i]
        out[i] = { tenth(k.o.x), tenth(k.o.y), tenth(finite(k.o.z) and k.o.z or (sz or 0)), tenth(k.r) }
    end
    return out
end

-- The circles for a route request from (sx, sy, sz) to (ex, ey, ez).
function Obstacles:RouteCircles(map, sx, sy, sz, ex, ey, ez)
    if not (finite(sx) and finite(sy) and finite(ex) and finite(ey)) then return {} end
    -- Objects round the start (the object manager reaches ~100 yd) and round
    -- the end when it is in range too.
    local list = self:Near(sx, sy, sz, Obstacles.ROUTE_RANGE)
    return Obstacles.Circles(list, sx, sy, sz, ex, ey, ez)
end

-- === /aa obstacles ========================================================
local function command(input)
    local cmd, arg = tostring(input or ""):lower():match("^%s*(%S+)%s*(%S*)")
    if cmd ~= "obstacles" then return end
    if arg == "clear" then
        Obstacles:ClearSizes()
        AA.Log:Info("Obstacles", "learned object sizes cleared.")
        return
    end
    local px, py, pz
    pcall(function() px, py, pz = AA.ObjectManager:GetPlayerPosition() end)
    local near = Obstacles:Near(px, py, pz, 30)
    AA.Log:Info("Obstacles", "%d obstacle(s) within 30 yd%s.", #near,
        Obstacles:Enabled() and "" or " (spawned-object avoidance is OFF: Settings > Navigation)")
    for i = 1, #near do
        local o = near[i]
        AA.Log:Info("Obstacles", "  %s type=%s h=%s r=%.1f at (%.1f, %.1f) %.1f yd%s",
            tostring(o.name), tostring(o.t), o.h and string.format("%.1f", o.h) or "?", o.r, o.x, o.y,
            math.sqrt((o.x - px) ^ 2 + (o.y - py) ^ 2), o.learned and " (learned)" or "")
    end
end
Obstacles.Command = command
if AA.Commands and AA.Commands.Register then
    pcall(function() AA.Commands:Register(command) end)
end

AA.Obstacles = Obstacles
return Obstacles
