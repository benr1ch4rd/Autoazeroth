-- aa/ui/draw_occlusion.lua
-- AA.DrawOcclusion -- "is this drawn point / segment behind something?"
--
-- Owner, 2026-10-13: "can you ensure that 3d draws sit underneath the player?
-- so i can see my player over the draws? right now, i see the draws over the
-- player and over objects etc".
--
-- === WHAT THIS IS, AND WHAT IT IS NOT ====================================
--
-- Every world draw the bot makes is a UI texture or Line positioned by
-- projecting world points to the screen (aa/ui/world_draw.lua, mesh_draw.lua,
-- vector_draw.lua). A UI region is painted AFTER the 3D scene, whatever frame
-- it is parented to and whatever its strata: there is no depth buffer to test
-- against, and the unlocker has no draw of its own that renders in the scene
-- (its Draw library is the same kind of 2D line -- MD/03-api/unlocker-apis.md
-- [UNL-3.11]; probed 2026-10-13 on classic_beta 1.60.1: no native draw global).
-- So a drawing cannot be put "under" a model. What CAN be done is to not draw
-- the part of it that the model would have covered. That is all this file is:
--
--   CUT-OUT ("player")  Each character is a CAPSULE ON SCREEN, from its
--       projected feet to its projected head, as wide as the character at
--       its own depth and 15% generous. A drawn point is hidden when it falls
--       inside a capsule AND is further from the camera than that character.
--       A segment is split at the capsule's edge, not dropped. Done for the
--       player, the target, and the 12 nearest units within 40 yd.
--
--   WORLD ("full")  The cut-out, plus one line-of-sight ray from the camera to
--       the point (0.3 yd above it). Rays are the cost, so: at most RAY_BUDGET
--       a frame, answers kept RAY_TTL seconds per half-yard cell, thrown away
--       when the camera has moved CAM_MOVE yards, never for a point beyond
--       RAY_RANGE or off the screen.
--
-- It is an approximation and is honest about it: a capsule is not a tauren
-- with a polearm, a cloak or a mount's head will be drawn over, and a ray says
-- nothing about a tree's leaves (no collision) or another character's model.
--
-- === A NIL IS A QUESTION ================================================
--
-- Everything unreadable is VISIBLE. No camera position, no character position,
-- a throw, a ray that cannot answer, a point that will not project: the
-- drawing is drawn as it always was. The module never errors into a draw tick
-- and never hides something because it could not look.
--
-- === NO ALLOCATION IN THE HOT PATH =======================================
--
-- Silhouettes, the span list and the unit list are pooled tables mutated in
-- place; the ray cache is three number-keyed tables. Segment() returns the ONE
-- span list -- read it before asking again.
--
-- The natives are reached through O._camera / _player / _target / _units /
-- _project / _trace / _now / _mode, so tools/test_draw_occlusion.lua drives the
-- real decisions with a pinhole camera and no client.
local Host, AA = ...

local sqrt, floor = math.sqrt, math.floor

local O = {
    -- the silhouette
    WIDTH_FRAC     = 0.22,   -- half width as a share of height (2.1 yd tall -> 0.46)
    HALF_MIN       = 0.40,   -- yd
    HALF_MAX       = 1.60,   -- yd (a mounted character reads ~4.2 yd tall)
    GENEROUS       = 1.15,   -- the capsule is this much wider than the estimate
    HEIGHT_DEFAULT = 2.0,    -- yd, when ObjectHeight cannot be read
    FIRST_PERSON   = 1.5,    -- camera this close to the character: no model on screen
    -- other characters
    UNIT_RANGE     = 40,     -- yd
    UNIT_CAP       = 12,
    UNIT_SCAN_SECS = 0.5,    -- how often the unit list is re-read
    -- rays ("full")
    RAY_BUDGET     = 40,     -- per frame
    RAY_TTL        = 0.25,   -- seconds an answer is trusted
    RAY_STALE      = 2.0,    -- seconds an old answer is still shown while waiting its turn
    RAY_RANGE      = 80,     -- yd from the camera
    RAY_LIFT       = 0.3,    -- yd above the drawn point
    RAY_GRAZE      = 1.0,    -- a hit this close to the point is the ground it sits on
    RAY_FLAGS      = 0x111,  -- aa/systems/lidar.lua's line-of-sight set
    RAY_CACHE_MAX  = 4000,   -- cells; the cache is emptied past this
    CAM_MOVE       = 0.5,    -- yd of camera travel that makes every answer old
    MODE_SECS      = 0.5,    -- how often the setting is re-read
    RING_SAMPLES   = 16,
}

-- ==========================================================================
-- PURE GEOMETRY -- no globals, no state. Screen units are whatever `project`
-- answers, as long as x and y are the same size (pixels, not 0..1 fractions).
-- ==========================================================================

-- How far along the view axis a world point is. view = { x, y, z, ax, ay, az }.
function O.DepthOf(view, x, y, z)
    return (x - view.x) * view.ax + (y - view.y) * view.ay + (z - view.z) * view.az
end

-- Fill `sil` for a character standing at fx, fy, fz. Returns true when there
-- is a silhouette to test against; sil.ok says the same.
--
-- The capsule runs from the feet to the head, pulled in by its own radius at
-- each end so that it stops AT the feet and the head rather than a radius
-- beyond them. Seen from straight above, feet and head project together and it
-- becomes a disc -- which is the model's footprint, and still right.
function O.Silhouette(sil, view, fx, fy, fz, height, halfWidth, project)
    sil.ok = false
    local mz = fz + height * 0.5
    local depth = O.DepthOf(view, fx, fy, mz)
    if not (depth > 0.5) then return false end

    local x1, y1 = project(fx, fy, fz)
    local x2, y2 = project(fx, fy, fz + height)
    local mx, my = project(fx, fy, mz)
    -- Feet under the bottom of the screen, or the head off the top: stand in
    -- the middle for whichever end would not project.
    if not x1 then x1, y1 = mx, my end
    if not x2 then x2, y2 = mx, my end
    if not (x1 and x2) then return false end

    -- The radius: project a point half a width to the side of the middle, at
    -- the same depth. "To the side" is across the view axis and level; looking
    -- straight down that is undefined, and any level direction will do.
    local sx, sy = view.ay, -view.ax
    local sl = sqrt(sx * sx + sy * sy)
    if sl < 1e-3 then sx, sy = 1, 0 else sx, sy = sx / sl, sy / sl end
    local r
    if mx then
        local ex, ey = project(fx + sx * halfWidth, fy + sy * halfWidth, mz)
        if not ex then ex, ey = project(fx - sx * halfWidth, fy - sy * halfWidth, mz) end
        if ex then
            local dx, dy = ex - mx, ey - my
            r = sqrt(dx * dx + dy * dy)
        end
    end
    local dx, dy = x2 - x1, y2 - y1
    local len = sqrt(dx * dx + dy * dy)
    if not r then r = len * halfWidth / height end
    r = r * O.GENEROUS
    if not (r > 0.5) then return false end

    if len > 2 * r then
        local k = r / len
        x1, y1, x2, y2 = x1 + dx * k, y1 + dy * k, x2 - dx * k, y2 - dy * k
    else
        x1, y1 = (x1 + x2) * 0.5, (y1 + y2) * 0.5
        x2, y2 = x1, y1
    end

    sil.x1, sil.y1, sil.x2, sil.y2, sil.r, sil.depth = x1, y1, x2, y2, r, depth
    sil.minx = (x1 < x2 and x1 or x2) - r
    sil.maxx = (x1 > x2 and x1 or x2) + r
    sil.miny = (y1 < y2 and y1 or y2) - r
    sil.maxy = (y1 > y2 and y1 or y2) + r
    sil.ok = true
    return true
end

local function inCapsule(sil, px, py)
    local x1, y1 = sil.x1, sil.y1
    local dx, dy = sil.x2 - x1, sil.y2 - y1
    local ll = dx * dx + dy * dy
    local t = 0
    if ll > 1e-9 then
        t = ((px - x1) * dx + (py - y1) * dy) / ll
        if t < 0 then t = 0 elseif t > 1 then t = 1 end
    end
    local ex, ey = px - (x1 + dx * t), py - (y1 + dy * t)
    return (ex * ex + ey * ey) <= sil.r * sil.r
end

-- Is the screen point (at that depth) behind this character?
function O.PointBehind(sil, sx, sy, depth)
    if not (depth > sil.depth) then return false end
    return inCapsule(sil, sx, sy)
end

-- The part of the screen segment a -> b that lies inside one disc, as t0, t1
-- (unclamped), or nil.
local function discSpan(ax, ay, dx, dy, cx, cy, r)
    local fx, fy = ax - cx, ay - cy
    local a = dx * dx + dy * dy
    local c = fx * fx + fy * fy - r * r
    if a < 1e-12 then
        if c <= 0 then return 0, 1 end
        return nil
    end
    local b = 2 * (fx * dx + fy * dy)
    local disc = b * b - 4 * a * c
    if disc < 0 then return nil end
    local root = sqrt(disc)
    return (-b - root) / (2 * a), (-b + root) / (2 * a)
end

-- The part of the screen segment a -> b inside the capsule, as t0, t1 within
-- 0..1, or nil. A capsule is convex, so the part inside is ONE stretch: the
-- union of the stretches inside its two end discs and the band between them.
local function capsuleSpan(sil, ax, ay, bx, by)
    local dx, dy = bx - ax, by - ay
    local r = sil.r
    local lo, hi
    local t0, t1 = discSpan(ax, ay, dx, dy, sil.x1, sil.y1, r)
    if t0 then lo, hi = t0, t1 end
    local ux, uy = sil.x2 - sil.x1, sil.y2 - sil.y1
    local len = sqrt(ux * ux + uy * uy)
    if len > 1e-6 then
        t0, t1 = discSpan(ax, ay, dx, dy, sil.x2, sil.y2, r)
        if t0 then
            if not lo or t0 < lo then lo = t0 end
            if not hi or t1 > hi then hi = t1 end
        end
        -- The band: along the capsule (0..len) and across it (-r..r).
        ux, uy = ux / len, uy / len
        local fx, fy = ax - sil.x1, ay - sil.y1
        local u0, du = fx * ux + fy * uy, dx * ux + dy * uy
        local v0, dv = fy * ux - fx * uy, dy * ux - dx * uy
        local s0, s1, inside = 0, 1, true
        -- 0 <= u0 + t*du <= len
        if du > 1e-12 or du < -1e-12 then
            local a, b = (0 - u0) / du, (len - u0) / du
            if a > b then a, b = b, a end
            if a > s0 then s0 = a end
            if b < s1 then s1 = b end
        elseif u0 < 0 or u0 > len then
            inside = false
        end
        -- -r <= v0 + t*dv <= r
        if inside then
            if dv > 1e-12 or dv < -1e-12 then
                local a, b = (-r - v0) / dv, (r - v0) / dv
                if a > b then a, b = b, a end
                if a > s0 then s0 = a end
                if b < s1 then s1 = b end
            elseif v0 < -r or v0 > r then
                inside = false
            end
        end
        if inside and s0 <= s1 then
            if not lo or s0 < lo then lo = s0 end
            if not hi or s1 > hi then hi = s1 end
        end
    end
    if not lo then return nil end
    if lo < 0 then lo = 0 end
    if hi > 1 then hi = 1 end
    if lo >= hi then return nil end
    return lo, hi
end
O.CapsuleSpan = capsuleSpan

-- The part of the screen segment a -> b that is BEHIND this character: inside
-- the capsule and further away. da, db are the two ends' depths. t0, t1 or nil.
--
-- Depth along a segment is not linear across the screen -- the far half of a
-- line is squeezed -- but 1/depth is, so the place where the segment passes the
-- character's depth is found on 1/depth.
function O.HiddenSpan(sil, ax, ay, da, bx, by, db)
    local D = sil.depth
    if not (da > 0.05 and db > 0.05) then return nil end
    if da <= D and db <= D then return nil end
    local lo, hi = capsuleSpan(sil, ax, ay, bx, by)
    if not lo then return nil end
    if da > D and db > D then return lo, hi end
    local ia, ib, iD = 1 / da, 1 / db, 1 / D
    local cross = (iD - ia) / (ib - ia)
    if da > D then
        if cross < hi then hi = cross end      -- behind from a up to the crossing
    else
        if cross > lo then lo = cross end      -- behind from the crossing to b
    end
    if lo >= hi then return nil end
    return lo, hi
end

-- A fraction along the WORLD segment, as a fraction along its screen image.
local function worldToScreenT(u, da, db)
    local den = (1 - u) * da + u * db
    if not (den > 1e-9) then return u end
    return u * db / den
end

-- === THE VISIBLE PIECES OF A SEGMENT =====================================
-- A flat list: sp[1], sp[2] is the first piece (screen fractions 0..1),
-- sp[3], sp[4] the second ... sp.n pieces. Kept in order, never overlapping.
local SPAN_MIN = 0.002      -- a piece or a cut shorter than this is not worth a widget

function O.SpansReset(sp)
    sp.n = 1
    sp[1], sp[2] = 0, 1
    return sp
end

local cutTmp = {}
function O.SpansCut(sp, t0, t1)
    if not (t1 - t0 >= SPAN_MIN) then return sp end
    -- Into a scratch list and back: one piece can become two, so writing in
    -- place would run over a piece not yet read.
    local n, w = sp.n, 0
    for k = 1, n do
        local a, b = sp[2 * k - 1], sp[2 * k]
        if t1 <= a or t0 >= b then
            w = w + 1
            cutTmp[2 * w - 1], cutTmp[2 * w] = a, b
        else
            if t0 - a >= SPAN_MIN then
                w = w + 1
                cutTmp[2 * w - 1], cutTmp[2 * w] = a, t0
            end
            if b - t1 >= SPAN_MIN then
                w = w + 1
                cutTmp[2 * w - 1], cutTmp[2 * w] = t1, b
            end
        end
    end
    for k = 1, 2 * w do sp[k] = cutTmp[k] end
    sp.n = w
    return sp
end

-- ==========================================================================
-- THE NATIVES -- each replaceable, each answering nil for "could not read".
-- All of them run inside the one pcall round the frame build.
-- ==========================================================================

local function num(v)
    local U = AA.UnwrapNum
    if U then v = U(v) end
    if type(v) == "number" then return v end
    return nil
end

function O._now()
    local f = GetTime
    return f and f() or 0
end

function O._mode()
    local v = AA.Config and AA.Config.Get and AA.Config:Get("draw.occlusion", "player")
    if v == "off" or v == false then return "off" end
    if v == "full" then return "full" end
    return "player"
end

function O._camera()
    local f = AA.Host.GetCameraPosition
    if type(f) ~= "function" then return nil end
    local x, y, z = f()
    x, y, z = num(x), num(y), num(z)
    if not (x and y and z) then return nil end
    return x, y, z
end

-- Same conversion as WorldDraw.Project, so a caller there can hand over the
-- screen points it already has.
function O._project(x, y, z)
    local WD = AA.WorldDraw
    if WD and WD.Project then return WD.Project(x, y, z) end
    return nil
end

local function heightOf(unit)
    local f = AA.Host.ObjectHeight
    if type(f) ~= "function" or unit == nil then return nil end
    local ok, h = pcall(f, unit)
    h = ok and num(h) or nil
    if h and h > 0.3 and h < 15 then return h end
    return nil
end

local playerHeight, playerHeightAt = nil, -1
function O._player()
    local pos = AA.Host.ObjectPosition
    if type(pos) ~= "function" then return nil end
    local x, y, z = pos("player")
    x, y, z = num(x), num(y), num(z)
    if not (x and y and z) then return nil end
    -- Once a second: it changes on mounting and shapeshifting, not per frame.
    local now = O._now()
    if now - playerHeightAt >= 1 or now < playerHeightAt then
        playerHeightAt = now
        playerHeight = heightOf("player")
    end
    return x, y, z, playerHeight
end

local targetHeight, targetHeightAt = nil, -1
function O._target()
    local pos = AA.Host.ObjectPosition
    if type(pos) ~= "function" then return nil end
    local ok, x, y, z = pcall(pos, "target")
    if not ok then return nil end
    x, y, z = num(x), num(y), num(z)
    if not (x and y and z) then return nil end
    local now = O._now()
    if now - targetHeightAt >= 1 or now < targetHeightAt then
        targetHeightAt = now
        targetHeight = heightOf("target")
    end
    return x, y, z, targetHeight
end

-- The nearest `cap` living units within `range` of the character, into `out`
-- as { x, y, z, h }. Re-read from the object manager when `rescan`; between
-- scans the kept units' positions are refreshed so a walking mob's cut-out
-- walks with it. Every unit read is its own pcall: a despawned unit throws.
local kept, keptN = {}, 0            -- { u =, d2 = } nearest first
local readX, readY, readZ
local function pointerOf(u) return u.pointer end
local function readUnit(u)
    readX = nil
    if u.dead == true then return end
    local x, y, z = u.position()
    readX, readY, readZ = num(x), num(y), num(z)
end

function O._units(out, px, py, pz, range, cap, rescan)
    if rescan then
        keptN = 0
        local OM = AA.ObjectManager
        if not (OM and OM.List) then return 0 end
        local ok, list = pcall(OM.List, OM, "units")
        if not ok or type(list) ~= "table" then return 0 end
        local r2 = range * range
        for i = 1, #list do
            local u = list[i]
            if pcall(readUnit, u) and readX and readY and readZ then
                local dx, dy, dz = readX - px, readY - py, readZ - pz
                local d2 = dx * dx + dy * dy + dz * dz
                -- d2 > 0.04: the character itself, when the list carries it.
                if d2 <= r2 and d2 > 0.04 and (keptN < cap or d2 < kept[keptN].d2) then
                    -- Insert in distance order; the last slot's table is reused.
                    local n = keptN < cap and keptN + 1 or cap
                    local e = kept[n]
                    if not e then e = {}; kept[n] = e end
                    local j = n
                    while j > 1 and kept[j - 1].d2 > d2 do
                        kept[j] = kept[j - 1]
                        j = j - 1
                    end
                    kept[j] = e
                    e.u, e.d2, e.h = u, d2, nil
                    keptN = n
                end
            end
        end
        for i = 1, keptN do
            local e = kept[i]
            local okP, ptr = pcall(pointerOf, e.u)
            e.h = okP and heightOf(ptr) or nil
        end
    end
    local n = 0
    for i = 1, keptN do
        local e = kept[i]
        if pcall(readUnit, e.u) and readX and readY and readZ then
            n = n + 1
            local o = out[n]
            if not o then o = {}; out[n] = o end
            o.x, o.y, o.z, o.h = readX, readY, readZ, e.h
        end
    end
    return n
end

-- nil = could not answer, false = clear, true (+ where) = something in the way.
-- NilName's TraceLine answers the HIT POSITION, and false when there is none
-- (probed 2026-10-13: camera to the character's feet -> false; camera straight
-- down -> x, y, z).
function O._trace(x1, y1, z1, x2, y2, z2)
    local tl = AA.Host.TraceLine
    if type(tl) ~= "function" then return nil end
    local a, b, c, d = tl(x1, y1, z1, x2, y2, z2, O.RAY_FLAGS)
    if a == false then return false end
    if type(a) == "number" and type(b) == "number" and type(c) == "number" then
        return true, a, b, c
    end
    if a == true then return true, b, c, d end      -- a (hit, x, y, z) shim
    return nil
end

-- ==========================================================================
-- THE FRAME -- built once per frame, on the first question asked in it.
-- ==========================================================================

local view = { x = 0, y = 0, z = 0, ax = 1, ay = 0, az = 0 }
local sils, silN = {}, 0
local units, unitsAt = {}, -1e9
local spans = { n = 0 }

local frameAt, active = nil, false
local mode, modeAt = "off", -1e9
local standDownUntil = -1e9
local said = {}                       -- reasons already logged, once each

-- rays
local rayVal, rayAt, rayEpoch, rayCells = {}, {}, {}, 0
local epoch, epochX, epochY, epochZ = 0, nil, nil, nil
local rayUsed, rayOrdinal, rayCursor, rayLastGrant, rayDeniedAbove = 0, 0, 0, 0, false
local rayDeniedAny = false            -- did ANY question go unanswered this frame
local now = 0

local stats = { rays = 0, silhouettes = 0, frames = 0, raysTotal = 0, cells = 0 }

-- ONE Debug line per kind of failure for the session, never one per frame.
local function say(kind, detail)
    if said[kind] then return end
    said[kind] = true
    if AA.Log and AA.Log.Debug then
        AA.Log:Debug("DrawOcclusion",
            "Drawing behind characters is off for now: " .. tostring(detail)
            .. ". Draws are shown over everything.")
    end
end

local function addSil(x, y, z, h)
    h = h or O.HEIGHT_DEFAULT
    local half = h * O.WIDTH_FRAC
    if half < O.HALF_MIN then half = O.HALF_MIN elseif half > O.HALF_MAX then half = O.HALF_MAX end
    local s = sils[silN + 1]
    if not s then s = {}; sils[silN + 1] = s end
    if O.Silhouette(s, view, x, y, z, h, half, O._project) then silN = silN + 1 end
end

-- true, or a string saying why there is nothing to test against this frame.
local function build()
    local cx, cy, cz = O._camera()
    if not cx then return "the camera position cannot be read" end
    local px, py, pz, ph = O._player()
    if not px then return "the character's position cannot be read" end
    ph = ph or O.HEIGHT_DEFAULT

    -- The view axis: camera -> the middle of the character. The camera orbits
    -- the character, so this is its forward direction to within a few degrees,
    -- and it is the only one there is to be had (no camera facing native).
    local dx, dy, dz = px - cx, py - cy, pz + ph * 0.5 - cz
    local d = sqrt(dx * dx + dy * dy + dz * dz)
    if d < O.FIRST_PERSON then return "first person" end
    view.x, view.y, view.z = cx, cy, cz
    view.ax, view.ay, view.az = dx / d, dy / d, dz / d

    silN = 0
    addSil(px, py, pz, ph)
    local tx, ty, tz, th = O._target()
    if tx then addSil(tx, ty, tz, th) end
    local rescan = (now - unitsAt) >= O.UNIT_SCAN_SECS or now < unitsAt
    if rescan then unitsAt = now end
    local n = O._units(units, px, py, pz, O.UNIT_RANGE, O.UNIT_CAP, rescan) or 0
    for i = 1, n do
        local u = units[i]
        addSil(u.x, u.y, u.z, u.h)
    end

    -- Rays: a camera that has travelled makes every answer old.
    if not epochX then
        epochX, epochY, epochZ = cx, cy, cz
    else
        local mx, my, mz = cx - epochX, cy - epochY, cz - epochZ
        if mx * mx + my * my + mz * mz > O.CAM_MOVE * O.CAM_MOVE then
            epoch = epoch + 1
            epochX, epochY, epochZ = cx, cy, cz
        end
    end
    return true
end

local function ensureFrame()
    local t = O._now()
    if t == frameAt then return active end
    frameAt, now = t, t
    stats.frames = stats.frames + 1
    stats.rays = 0
    -- Going round: when last frame ran out of rays with questions still
    -- waiting BEYOND where it stopped, this frame starts there.
    if rayDeniedAbove then rayCursor = rayLastGrant else rayCursor = 0 end
    rayUsed, rayOrdinal, rayLastGrant, rayDeniedAbove = 0, 0, 0, false
    rayDeniedAny = false

    if (t - modeAt) >= O.MODE_SECS or t < modeAt then
        modeAt = t
        local ok, m = pcall(O._mode)
        mode = ok and m or "off"
    end
    if mode == "off" or t < standDownUntil then
        active = false
        return false
    end
    local ok, res = pcall(build)
    if ok and res == true then
        active = true
        stats.silhouettes = silN
        return true
    end
    active = false
    silN = 0
    stats.silhouettes = 0
    if not ok then
        say("threw", res)
        standDownUntil = t + 5
    elseif res ~= "first person" then
        say(res, res)
        standDownUntil = t + 2
    end
    return false
end

-- Is something solid between the camera and this point? true / false / nil.
local function blocked(x, y, z)
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return nil end
    local dx, dy, dz = x - view.x, y - view.y, z - view.z
    if dx * dx + dy * dy + dz * dz > O.RAY_RANGE * O.RAY_RANGE then return nil end
    -- A half-yard cell: two draws at the same place share one answer.
    local key = ((floor(x * 2 + 0.5) + 65536) * 131072 + (floor(y * 2 + 0.5) + 65536)) * 32768
        + (floor(z * 2 + 0.5) + 16384)
    -- Counted for EVERY question, answered from the cache or not, so that a
    -- question keeps its place in the round from one frame to the next.
    rayOrdinal = rayOrdinal + 1
    local at = rayAt[key]
    if at and rayEpoch[key] == epoch and (now - at) < O.RAY_TTL and now >= at then
        return rayVal[key]
    end
    if rayUsed < O.RAY_BUDGET and rayOrdinal > rayCursor then
        rayUsed = rayUsed + 1
        rayLastGrant = rayOrdinal
        stats.rays = stats.rays + 1
        stats.raysTotal = stats.raysTotal + 1
        local tz = z + O.RAY_LIFT
        local ok, hit, hx, hy, hz = pcall(O._trace, view.x, view.y, view.z, x, y, tz)
        local v = false
        if ok and hit == true then
            v = true
            if type(hx) == "number" and type(hy) == "number" and type(hz) == "number" then
                local ex, ey, ez = hx - x, hy - y, hz - tz
                if ex * ex + ey * ey + ez * ez <= O.RAY_GRAZE * O.RAY_GRAZE then v = false end
            end
        end
        if not at then
            rayCells = rayCells + 1
            if rayCells > O.RAY_CACHE_MAX then
                for k in pairs(rayAt) do rayAt[k], rayVal[k], rayEpoch[k] = nil, nil, nil end
                rayCells = 1
            end
            stats.cells = rayCells
        end
        rayVal[key], rayAt[key], rayEpoch[key] = v, now, epoch
        return v
    end
    if rayOrdinal > rayCursor then rayDeniedAbove = true end
    rayDeniedAny = true
    -- Not its turn: the last answer, if it is recent, rather than a flicker.
    if at and (now - at) < O.RAY_STALE and now >= at then return rayVal[key] end
    return nil
end

-- Is this point behind one of this frame's silhouettes? The screen box is
-- tested FIRST: nearly every drawn point is nowhere near a character, and for
-- those this is four comparisons per silhouette and no arithmetic at all.
--
-- The world coordinates are only type-checked where they are first USED, for
-- the same reason: six type() calls per question were most of what a question
-- cost (measured in the client, 2026-10-13), and the usual question never
-- touches them.
local function behindAny(sx, sy, x, y, z)
    local depth
    for i = 1, silN do
        local s = sils[i]
        if sx >= s.minx and sx <= s.maxx and sy >= s.miny and sy <= s.maxy then
            if not depth then
                if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then
                    return false
                end
                depth = (x - view.x) * view.ax + (y - view.y) * view.ay + (z - view.z) * view.az
            end
            if depth > s.depth and inCapsule(s, sx, sy) then return true end
        end
    end
    return false
end

-- ==========================================================================
-- WHAT THE DRAW CODE ASKS
-- ==========================================================================

-- Is there anything to ask this frame? False when the setting is off, in
-- first person, or when the camera / character cannot be read.
function O:Active() return ensureFrame() end

function O:Mode()
    ensureFrame()
    return mode
end

-- May this world point be drawn? sx, sy: its screen position if the caller
-- has it (WorldDraw.Project's units), else it is projected here.
function O:PointVisible(x, y, z, sx, sy)
    if not ensureFrame() then return true end
    if not sx then
        if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return true end
        sx, sy = O._project(x, y, z)
        if not sx then return true end
    end
    if behindAny(sx, sy, x, y, z) then return false end
    if mode == "full" and blocked(x, y, z) == true then return false end
    return true
end

-- === FOR A DRAWING THAT IS MADE OF MANY PIECES (aa/ui/mesh_draw.lua) =====
--
-- A shape is hundreds of faces and an orbit dozens of points, redrawn every
-- frame. Asking PointVisible of each would cast rays at points that move every
-- frame, so those drawings ask in two steps instead: once for the whole thing
-- (Near, Blocked), then -- only when a character is close by on screen --
-- CutOut for each piece, which is the capsule test alone and never a ray.

-- Is a silhouette within `pad` (screen units) of this screen point?
function O:Near(sx, sy, pad)
    if not ensureFrame() then return false end
    for i = 1, silN do
        local s = sils[i]
        if sx + pad >= s.minx and sx - pad <= s.maxx and sy + pad >= s.miny and sy - pad <= s.maxy then
            return true
        end
    end
    return false
end

-- Is this point behind a CHARACTER? (No ray, in any mode.) True = do not draw.
function O:CutOut(x, y, z, sx, sy)
    if not ensureFrame() then return false end
    if not sx then
        if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return false end
        sx, sy = O._project(x, y, z)
        if not sx then return false end
    end
    return behindAny(sx, sy, x, y, z)
end

-- Is this point behind the WORLD? Only ever true in "full" mode, and only on
-- a ray that answered.
function O:Blocked(x, y, z)
    if not ensureFrame() or mode ~= "full" then return false end
    return blocked(x, y, z) == true
end

-- Did a ray question go unanswered this frame (the budget ran out)? A drawing
-- that is NOT redrawn every frame asks this after painting: true means "what
-- you just drew may be missing answers -- paint again next frame".
function O:Pending()
    if not ensureFrame() then return false end
    return rayDeniedAny
end

-- Which parts of the world segment may be drawn?
--   nil            all of it (the usual answer, and the cheap one)
--   a span list    sp.n visible pieces, sp[2i-1] .. sp[2i], as FRACTIONS ALONG
--                  THE SEGMENT ON SCREEN -- interpolate the two screen ends.
--                  sp.n == 0: none of it. One shared table: read it at once.
-- ax, ay, bx, by: the ends' screen positions if the caller has them.
function O:Segment(x1, y1, z1, x2, y2, z2, ax, ay, bx, by)
    if not ensureFrame() then return nil end
    local checked = false
    if not (ax and bx) then
        if type(x1) ~= "number" or type(y1) ~= "number" or type(z1) ~= "number"
           or type(x2) ~= "number" or type(y2) ~= "number" or type(z2) ~= "number" then
            return nil
        end
        checked = true
        if not ax then
            ax, ay = O._project(x1, y1, z1)
            if not ax then return nil end
        end
        if not bx then
            bx, by = O._project(x2, y2, z2)
            if not bx then return nil end
        end
    end

    -- THE USUAL CASE LEAVES HERE: the segment's screen box touches no
    -- silhouette's, which is four comparisons each and nothing else. The
    -- depths are only worked out for a segment that comes near one.
    local full = mode == "full"
    local cut = false
    local da, db
    local minx, maxx = ax < bx and ax or bx, ax > bx and ax or bx
    local miny, maxy = ay < by and ay or by, ay > by and ay or by
    for i = 1, silN do
        local s = sils[i]
        if maxx >= s.minx and minx <= s.maxx and maxy >= s.miny and miny <= s.maxy then
            if not da then
                if not checked and (type(x1) ~= "number" or type(y1) ~= "number"
                   or type(z1) ~= "number" or type(x2) ~= "number" or type(y2) ~= "number"
                   or type(z2) ~= "number") then
                    return nil
                end
                checked = true
                da, db = O.DepthOf(view, x1, y1, z1), O.DepthOf(view, x2, y2, z2)
                if not (da > 0.05 and db > 0.05) then return nil end
            end
            if da > s.depth or db > s.depth then
                local t0, t1 = O.HiddenSpan(s, ax, ay, da, bx, by, db)
                if t0 then
                    if not cut then cut = true; O.SpansReset(spans) end
                    O.SpansCut(spans, t0, t1)
                end
            end
        end
    end

    if full then
        if not da then
            if not checked and (type(x1) ~= "number" or type(y1) ~= "number"
               or type(z1) ~= "number" or type(x2) ~= "number" or type(y2) ~= "number"
               or type(z2) ~= "number") then
                return nil
            end
            da, db = O.DepthOf(view, x1, y1, z1), O.DepthOf(view, x2, y2, z2)
            if not (da > 0.05 and db > 0.05) then return nil end
        end
        -- Both ends and the middle. Each answers for its own stretch of the
        -- WORLD segment: the first quarter, the middle half, the last quarter.
        local ba = blocked(x1, y1, z1) == true
        local bb = blocked(x2, y2, z2) == true
        local bm
        local lx, ly, lz = x2 - x1, y2 - y1, z2 - z1
        if lx * lx + ly * ly + lz * lz < 4 then
            bm = ba and bb                  -- under 2 yd: the ends speak for the middle
        else
            bm = blocked((x1 + x2) * 0.5, (y1 + y2) * 0.5, (z1 + z2) * 0.5) == true
        end
        if ba or bm or bb then
            if not cut then cut = true; O.SpansReset(spans) end
            local q1, q3 = worldToScreenT(0.25, da, db), worldToScreenT(0.75, da, db)
            if ba then O.SpansCut(spans, 0, q1) end
            if bm then O.SpansCut(spans, q1, q3) end
            if bb then O.SpansCut(spans, q3, 1) end
        end
    end

    if not cut then return nil end
    if spans.n == 1 and spans[1] == 0 and spans[2] == 1 then return nil end
    return spans
end

-- A ground ring drawn as ONE textured quad cannot be clipped, so the question
-- for a ring is which of three things to do with it:
--   "show"   nothing of its rim is hidden: draw the texture
--   "hide"   all of its rim is hidden: draw nothing
--   "split"  part of it is: do not draw the texture; draw it as line segments,
--            which CAN be clipped (aa/systems/aggro.lua already has that path)
-- scx, scy, bound: the ring's screen centre and furthest rim distance if the
-- caller has them -- a ring whose screen box touches no silhouette is "show"
-- without a single projection.
local ringCos, ringSin = {}, {}
for k = 1, O.RING_SAMPLES do
    local a = 2 * math.pi * (k - 1) / O.RING_SAMPLES
    ringCos[k], ringSin[k] = math.cos(a), math.sin(a)
end

function O:Ring(x, y, z, radius, scx, scy, bound)
    if not ensureFrame() then return "show" end
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number"
       or type(radius) ~= "number" then
        return "show"
    end
    local full = mode == "full"
    if not full and scx and bound then
        local nearOne = false
        for i = 1, silN do
            local s = sils[i]
            if scx + bound >= s.minx and scx - bound <= s.maxx
               and scy + bound >= s.miny and scy - bound <= s.maxy then
                nearOne = true
                break
            end
        end
        if not nearOne then return "show" end
    end
    -- Rays are the cost: half the samples in full mode.
    local step = full and 2 or 1
    local asked, hidden = 0, 0
    for k = 1, O.RING_SAMPLES, step do
        local wx, wy = x + radius * ringCos[k], y + radius * ringSin[k]
        asked = asked + 1
        local sx, sy = O._project(wx, wy, z)
        if sx then
            if behindAny(sx, sy, wx, wy, z) then
                hidden = hidden + 1
            elseif full and blocked(wx, wy, z) == true then
                hidden = hidden + 1
            end
        end
    end
    if hidden == 0 then return "show" end
    if hidden == asked then return "hide" end
    return "split"
end

-- For a probe or a test: this frame's rays and silhouettes, and running totals.
function O:Stats() return stats end

AA.DrawOcclusion = O
return O
