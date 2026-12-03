-- aa/systems/lidar.lua
-- Horizontal ray-ring around the player: what is blocking us, and where is open.
--
-- === WHAT THIS IS FOR, AND WHAT IT IS NOT FOR ============================
--
-- USE IT: to decide how to recover from a CONFIRMED stuck.
-- DO NOT USE IT: as a continuous wall probe during pathing.
--
-- That distinction is the whole design, and it is not a style preference. V1
-- had a client-side wall probe in its movement loop and DELETED it
-- (AA/engine/systems/navigation.lua:1498):
--
--     A flat horizontal TraceLine can't distinguish a wall from a ramp/step, so
--     it false-positived on slopes (all over Orgrimmar) and triggered constant
--     replans -> zig-zag.
--
-- That verdict is correct and still stands: AANav's corridor is collision
-- checked server-side and does not need our help. But it was a verdict about
-- STEERING on the probe every tick. Here we are already stuck -- the cost of a
-- false positive is choosing a slightly worse recovery direction, against the
-- current alternative of a coin flip.
--
-- === HOW THE RAMP PROBLEM IS ANSWERED ====================================
--
-- Every bearing gets TWO rays, not one:
--
--     LOW  (ankle height)  -- a step, kerb, root or ramp blocks this
--     HIGH (chest height)  -- only a real wall blocks this
--
-- and the pair classifies the obstacle instead of merely detecting it:
--
--     low blocked, high clear  ->  STEP    -> jump; it is climbable
--     both blocked             ->  WALL    -> strafe; a jump will not help
--     neither                  ->  OPEN
--
-- So the exact ambiguity that killed V1's probe becomes the useful signal. This
-- is what lets the stuck ladder pick jump-vs-strafe from evidence rather than
-- trying them in a fixed order.
--
-- V1's own LIDAR (flight.lua:1088) is a 24x12 piercing SPHERE, ~576 traces, for
-- choosing a flight approach vector. Overkill on the ground: a ring is 32
-- traces and answers the ground question completely.
local Host, AA = ...

local Lidar = {}

local RAYS       = 16      -- every 22.5 degrees
local RANGE      = 4       -- yards; we care about what we are touching
local LOW_Z      = 0.4     -- ankle
local HIGH_Z     = 1.8     -- chest
local TRACE_FLAGS = 0x111  -- the flag set V1 used everywhere (flight, herb nodes)

local pi2 = math.pi * 2

-- NilName's TraceLine returns the HIT POSITION (x, y, z) and false when the
-- ray is clear ([V2SYS-7]), so "did it return a number" IS the hit test. Daemonic returns
-- (hit, x, y, z) and the shim normalises it -- see [UNL-1.3].
local function blocked(sx, sy, sz, ex, ey, ez)
    local tl = AA.Host.TraceLine
    if type(tl) ~= "function" then return nil end
    local ok, hx = pcall(tl, sx, sy, sz, ex, ey, ez, TRACE_FLAGS)
    if not ok then return nil end
    if type(hx) == "boolean" then return hx end   -- normalised (hit, x, y, z)
    return type(hx) == "number"
end

-- Public single-trace at chest height, for line-of-sight tests between two world
-- points (e.g. enemy -> candidate cover spot). Returns true if the ray is
-- blocked, false if clear, nil if TraceLine is unavailable. Chest height both
-- ends because that is roughly where a player model occludes -- an ankle trace
-- would call a knee-high lip "cover".
function Lidar:LosBlocked(sx, sy, sz, ex, ey, ez)
    return blocked(sx, sy, sz + HIGH_Z, ex, ey, ez + HIGH_Z)
end

-- Returns a scan table, or nil when TraceLine is unavailable:
--   { n, blocked = { [i] = "open"|"step"|"wall" }, bearing = { [i] = radians },
--     openArc = <radians, centre of widest open run>, openWidth = <radians>,
--     stepCount, wallCount }
function Lidar:Scan(px, py, pz, range)
    if type(AA.Host.TraceLine) ~= "function" then return nil end
    range = range or RANGE

    local scan = { n = RAYS, blocked = {}, bearing = {},
                   stepCount = 0, wallCount = 0, openCount = 0 }

    for i = 0, RAYS - 1 do
        local a = (i / RAYS) * pi2
        local dx, dy = math.cos(a) * range, math.sin(a) * range
        scan.bearing[i] = a

        local lo = blocked(px, py, pz + LOW_Z,  px + dx, py + dy, pz + LOW_Z)
        local hi = blocked(px, py, pz + HIGH_Z, px + dx, py + dy, pz + HIGH_Z)

        local kind
        if hi then
            kind = "wall"
            scan.wallCount = scan.wallCount + 1
        elseif lo then
            kind = "step"
            scan.stepCount = scan.stepCount + 1
        else
            kind = "open"
            scan.openCount = scan.openCount + 1
        end
        scan.blocked[i] = kind
    end

    -- Widest run of consecutive open bearings, wrapping. Same approach as V1's
    -- classifier (flight.lua:1212): walk the ring twice so a run that straddles
    -- index 0 is found like any other.
    local bestStart, bestLen, runStart, runLen = 0, 0, nil, 0
    for i = 0, RAYS * 2 - 1 do
        local bi = i % RAYS
        -- A step is passable -- we can jump it -- so it does not break a run.
        if scan.blocked[bi] ~= "wall" then
            if not runStart then runStart = i end
            runLen = runLen + 1
            if runLen > bestLen then bestLen, bestStart = runLen, runStart end
        else
            runStart, runLen = nil, 0
        end
    end
    if bestLen > RAYS then bestLen = RAYS end

    if bestLen > 0 then
        local centre = (bestStart + math.floor(bestLen / 2)) % RAYS
        scan.openArc   = (centre / RAYS) * pi2
        scan.openWidth = (bestLen / RAYS) * pi2
    end

    return scan
end

-- What is directly ahead along `bearing`? Answers the jump-vs-strafe question.
function Lidar:Ahead(scan, bearing)
    if not scan then return nil end
    local i = math.floor(((bearing % pi2) / pi2) * scan.n + 0.5) % scan.n
    return scan.blocked[i]
end

-- The open bearing CLOSEST to where we actually want to go.
--
-- Deliberately not the widest arc's centre on its own: the widest opening is
-- often straight back the way we came, and walking backwards out of a stuck
-- just re-approaches the same obstacle. Preferring the open direction nearest
-- our travel bearing sidesteps the obstacle while still making progress.
function Lidar:BestDetour(scan, wantBearing)
    if not (scan and scan.openCount and scan.openCount > 0) then return nil end
    local best, bestDelta
    for i = 0, scan.n - 1 do
        if scan.blocked[i] == "open" then
            local a = scan.bearing[i]
            local d = math.abs(((a - wantBearing + math.pi) % pi2) - math.pi)
            if not bestDelta or d < bestDelta then best, bestDelta = a, d end
        end
    end
    return best, bestDelta
end

-- "left" or "right": which side the detour sits on, for a strafe.
function Lidar:DetourSide(detour, facing)
    if not detour then return nil end
    local d = ((detour - facing + math.pi) % pi2) - math.pi
    return (d > 0) and "left" or "right"
end

-- === SHOULDER RAYS (2026-10-01) ==========================================
--
-- Owner: "how is it possible that im running into a post?" MEASURED live: the
-- route passes ~1 yd from a lamp post's centre; the post IS in the collision
-- data (client TraceLine and the server's /los hit it at the same point), but
-- every "is the way clear" test here was ONE infinitely thin ray, which misses
-- a thin post while the character's body clips it. Two rays parallel to the
-- heading, offset half a body-width either side, see it.
--
-- Returns leftBlocked, rightBlocked (left = bearing + 90 deg, the same
-- convention as every bearing here), or nil when TraceLine is unavailable --
-- nil is a question, never "clear".
local SHOULDER_HALF  = 0.5    -- yards either side of the centre line
local SHOULDER_RANGE = 2.5    -- yards ahead; we care about what we are touching
local SHOULDER_MID_Z = 1.0    -- waist: posts, trunks and poles are tall

function Lidar:Shoulders(px, py, pz, bearing)
    if type(AA.Host.TraceLine) ~= "function" then return nil end
    local fx, fy = math.cos(bearing), math.sin(bearing)
    local lx, ly = math.cos(bearing + math.pi / 2), math.sin(bearing + math.pi / 2)
    local function side(sign)
        local sx, sy = px + lx * SHOULDER_HALF * sign, py + ly * SHOULDER_HALF * sign
        local ex, ey = sx + fx * SHOULDER_RANGE, sy + fy * SHOULDER_RANGE
        return (blocked(sx, sy, pz + LOW_Z, ex, ey, pz + LOW_Z)
            or blocked(sx, sy, pz + SHOULDER_MID_Z, ex, ey, pz + SHOULDER_MID_Z)) and true or false
    end
    return side(1), side(-1)
end

-- === THE LADDER (2026-10-02) =============================================
--
-- Owner: "can we go over it? can we go around it? -- these are what we need to
-- figure out basically". Scan's two heights say step-or-wall; they cannot say
-- how TALL the step is, so "over" was a guess: anything with a clear chest was
-- jumped at, including a fence no jump clears. Six rays up one vertical line
-- give the height of the obstacle's top, and the nearest hit gives where it IS
-- -- which is what gets remembered and reported (aa/systems/blocked.lua).
--
-- Returns nil when TraceLine is unavailable (a question, never "clear").
local LADDER_HEIGHTS = { 0.4, 0.8, 1.2, 1.6, 2.0, 2.4 }
local LADDER_RANGE   = 2.5    -- yards ahead; the same reach as the shoulder rays

-- Like blocked(), but keeps the hit position. NilName returns (x, y, z) on a
-- hit and nothing when clear; a normalising shim returns (hit, x, y, z).
local function trace(sx, sy, sz, ex, ey, ez)
    local tl = AA.Host.TraceLine
    if type(tl) ~= "function" then return nil end
    local ok, a, b, c, d = pcall(tl, sx, sy, sz, ex, ey, ez, TRACE_FLAGS)
    if not ok then return nil end
    if type(a) == "boolean" then
        if a then return true, b, c, d end
        return false
    end
    if type(a) == "number" then return true, a, b, c end
    return false
end

function Lidar:Ladder(px, py, pz, bearing, range)
    if type(AA.Host.TraceLine) ~= "function" then return nil end
    range = range or LADDER_RANGE
    local ex, ey = px + math.cos(bearing) * range, py + math.sin(bearing) * range
    local out = { rays = {}, range = range }
    for i = 1, #LADDER_HEIGHTS do
        local h = LADDER_HEIGHTS[i]
        local hit, hx, hy, hz = trace(px, py, pz + h, ex, ey, pz + h)
        out.rays[i] = { h = h, hit = (hit == true) }
        if hit == true and type(hx) == "number" and type(hy) == "number" then
            local d = math.sqrt((hx - px) ^ 2 + (hy - py) ^ 2)
            if not out.d or d < out.d then
                out.hx, out.hy, out.hz, out.d = hx, hy, hz, d
            end
        end
    end
    return out
end

-- === THE HURDLE (2026-10-07) =============================================
--
-- Owner: "we still need to implement the jump over obstacles too... using trace
-- line". The ladder above is asked once we are ALREADY stuck. This one is asked
-- while running, so that a log or a low fence is jumped on the way in rather
-- than after 2.5 s stood against it.
--
-- Asked while running, it meets the thing the header of this file warns about:
-- rising ground blocks an ankle ray exactly as a kerb does. What separates them
-- is the FACE. Each ray keeps its own hit distance; up a hillside the hits walk
-- away from us as the rays climb, up a log they stack on one vertical line.
-- HURDLE_FACE_COT is the most a face may lean back, in yards per yard of
-- height, and still be a face: 0.6 is about 59 degrees, steeper than anything
-- walkable, so a slope the character can simply run up is never jumped at.
--
-- Two rays must hit. One alone is a lip the client steps up by itself -- and a
-- hillside whose second ray lands out of range, which has no face to measure.
--
-- kind: "clear" | "lip" | "slope" | "hurdle" | "overhead" | "wall". `top` (the
-- first clear height above the obstacle), `d` (the nearest hit) and `land` are
-- set for a hurdle only. Returns nil when TraceLine is unavailable.
--
-- `land`: IS THERE ANYTHING TO COME DOWN ON? Owner, same day: "can we also
-- calculate if its better to jump over something (if we can) or if we should
-- just go AROUND". Low enough is half of "can"; the other half is the far
-- side. One ray straight down, HURDLE_LAND_PAST beyond the face, from above the
-- obstacle's top to HURDLE_LAND_DROP below our feet. It lands on the obstacle
-- itself when that is deep (a ledge, a boulder: we come down on top of it) and
-- on the ground behind when it is thin (a log, a fence). Nothing hit is a drop
-- or open water, and that is not jumped into. Unreadable is false: a nil is a
-- question, and the safe answer to "may I jump off this" is no.
--
-- THE RESULT IS ONE REUSED TABLE. This is asked ten times a second during a
-- run, and steering.lua's rule is no per-tick allocations. Read it, do not
-- keep it.
local HURDLE_HEIGHTS  = { 0.2, 0.4, 0.8, 1.2, 1.6, 2.0 }
local HURDLE_RANGE    = 3.5
local HURDLE_FACE_COT = 0.6
local HURDLE_LAND_PAST = 2.0   -- yards beyond the face
local HURDLE_LAND_UP   = 1.0   -- yards above the obstacle's top the ray starts
local HURDLE_LAND_DROP = 3.0   -- yards below our feet it gives up
local hurdle = {}
local hurdleD = {}

function Lidar:Hurdle(px, py, pz, bearing, range)
    if type(AA.Host.TraceLine) ~= "function" then return nil end
    range = range or HURDLE_RANGE
    local ex, ey = px + math.cos(bearing) * range, py + math.sin(bearing) * range
    local n = #HURDLE_HEIGHTS
    local hits, lowest, highest = 0, nil, nil
    for i = 1, n do
        local h = HURDLE_HEIGHTS[i]
        local hit, hx, hy = trace(px, py, pz + h, ex, ey, pz + h)
        hurdleD[i] = false
        if hit == true then
            hits = hits + 1
            lowest = lowest or i
            highest = i
            if type(hx) == "number" and type(hy) == "number" then
                hurdleD[i] = math.sqrt((hx - px) ^ 2 + (hy - py) ^ 2)
            end
        end
    end
    hurdle.kind, hurdle.top, hurdle.d, hurdle.land = "clear", nil, nil, nil
    if hits == 0 then return hurdle end
    if hits == n then hurdle.kind = "wall"; return hurdle end
    if lowest > 2 then hurdle.kind = "overhead"; return hurdle end
    -- BLOCKED TO THE TOP RAY IS A WALL, even when the lowest ray slips under
    -- it. Found reading the code on 2026-10-12: with the 0.2 yd ray clear and
    -- the five above it all hitting, `hits` is 5 of 6, so the "every ray hit"
    -- test above passed it on -- and `top`, the first clear height ABOVE the
    -- obstacle, was HURDLE_HEIGHTS[7], which is nil. The landing ray then did
    -- arithmetic on nil and threw. Steering calls this under pcall, so it read
    -- as "no hurdle", but it left the shared result saying kind = "hurdle".
    -- There is no clear height above it, so nothing here can be jumped.
    if highest == n then hurdle.kind = "wall"; return hurdle end
    -- A gap in the middle (a rail under an awning) is not something a jump clears.
    if (highest - lowest + 1) ~= hits then hurdle.kind = "wall"; return hurdle end
    if hits < 2 then hurdle.kind = "lip"; return hurdle end
    local near, far = hurdleD[lowest], hurdleD[highest]
    -- A hit with no readable position cannot be measured, and an unmeasured
    -- face is not a reason to jump.
    if not (near and far) then hurdle.kind = "slope"; return hurdle end
    local span = HURDLE_HEIGHTS[highest] - HURDLE_HEIGHTS[lowest]
    if (far - near) > HURDLE_FACE_COT * span then hurdle.kind = "slope"; return hurdle end
    hurdle.kind, hurdle.top = "hurdle", HURDLE_HEIGHTS[highest + 1]
    for i = lowest, highest do
        local d = hurdleD[i]
        if d and (not hurdle.d or d < hurdle.d) then hurdle.d = d end
    end
    hurdle.land = false
    if hurdle.d then
        local reach = hurdle.d + HURDLE_LAND_PAST
        local lx, ly = px + math.cos(bearing) * reach, py + math.sin(bearing) * reach
        hurdle.land = (trace(lx, ly, pz + hurdle.top + HURDLE_LAND_UP,
                             lx, ly, pz - HURDLE_LAND_DROP) == true)
    end
    return hurdle
end

-- === THE SLOPE (2026-10-07) ==============================================
--
-- Owner: "we need slope detection tbh..... so bot follows path, we arnet
-- progressing to the next node, why? traceline to the terrain and then follow
-- the terrain to get the angle of the terrain.."
--
-- Every other ray in this file is horizontal, and a horizontal ray cannot
-- measure a hill: it reports the first place the ground rises to meet it and
-- nothing about what the ground does after that. So this one goes DOWN. One
-- ray under the feet, then SLOPE_STEPS more at SLOPE_STEP intervals along the
-- bearing, each starting SLOPE_UP above where the LAST one landed -- which is
-- what "follow the terrain" means, and what lets it climb a hillside far
-- taller than any single ray could start above. A step whose ray finds nothing
-- (it started inside the hill: steeper than ~73 degrees, or a wall) ends the
-- walk; what was measured up to there still stands.
--
-- `angle` is the climb over the whole measured run, in degrees, negative
-- downhill; nil when not even one step landed. `rise` is the height gained and
-- `n` the steps that landed. ONE REUSED TABLE, as Hurdle. Returns nil when
-- TraceLine is unavailable.
local SLOPE_STEP  = 0.75   -- yards between rays
local SLOPE_STEPS = 4      -- 3 yd of ground
local SLOPE_UP    = 2.5    -- yards above the last landing each ray starts
local SLOPE_DOWN  = 4.0    -- yards below it the ray gives up
local slope = {}
-- For a caller that walks a longer line hop by hop (Steering:_skipAhead): the
-- ground one call covers, and the `n` that means every ray of it landed.
Lidar.SLOPE_RUN, Lidar.SLOPE_STEPS = SLOPE_STEP * SLOPE_STEPS, SLOPE_STEPS

function Lidar:Slope(px, py, pz, bearing)
    if type(AA.Host.TraceLine) ~= "function" then return nil end
    local fx, fy = math.cos(bearing), math.sin(bearing)
    -- The ground under the feet, not the feet: mid-jump they are not on it.
    local hit, _, _, gz = trace(px, py, pz + 1.0, px, py, pz - SLOPE_DOWN)
    local z0 = (hit == true and type(gz) == "number") and gz or pz
    local z, n = z0, 0
    for i = 1, SLOPE_STEPS do
        local x, y = px + fx * SLOPE_STEP * i, py + fy * SLOPE_STEP * i
        local h, _, _, hz = trace(x, y, z + SLOPE_UP, x, y, z - SLOPE_DOWN)
        if h ~= true or type(hz) ~= "number" then break end
        z, n = hz, i
    end
    slope.n, slope.rise, slope.angle = n, z - z0, nil
    if n > 0 then slope.angle = math.deg(math.atan2(z - z0, SLOPE_STEP * n)) end
    return slope
end

function Lidar:Available() return type(AA.Host.TraceLine) == "function" end

-- May a combat chase drive STRAIGHT at a mob instead of asking AANav?
--
-- Owner, 2026-10-05: "the chase running away NPCs should be done with in game
-- object manager, not aanav i guess, too slow" -- a fleeing mob moves every
-- second and a route per second is always behind it. Owner, 2026-09-24: "if we
-- have to PATH somewhere AT ALL, we must use the full navigation" -- a 30 yd
-- straight chase had driven into buildings. Both hold when the straight line is
-- only taken if NOTHING is in the way: within maxD (2D), on the same level
-- (|dz| <= 3 yd), and both an ankle and a chest trace clear -- a fence stops
-- legs, an overhang stops a chest. TraceLine unavailable is NOT clear: a nil is
-- a question, and the safe answer is to route.
local CHASE_MAX_DZ = 3.0
function Lidar:ChaseClear(px, py, pz, ux, uy, uz, maxD)
    if not (px and ux) then return false end
    local dx, dy = ux - px, uy - py
    if (dx * dx + dy * dy) > (maxD or 25) ^ 2 then return false end
    if math.abs((uz or pz) - pz) > CHASE_MAX_DZ then return false end
    local lo = blocked(px, py, pz + LOW_Z, ux, uy, uz + LOW_Z)
    if lo ~= false then return false end
    local hi = blocked(px, py, pz + HIGH_Z, ux, uy, uz + HIGH_Z)
    return hi == false
end

AA.Lidar = Lidar
return Lidar
