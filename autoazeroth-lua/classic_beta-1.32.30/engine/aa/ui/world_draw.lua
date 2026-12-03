-- aa/ui/world_draw.lua
-- Projected world drawing: ground circles and world-space lines, independent of
-- the engine draw pipeline.
--
-- === WHY THIS EXISTS RATHER THAN AA.Engine.Draw ==============================
--
-- MEASURED 2026-07-30: AA.Engine.Draw(fn) registers correctly and the callback is
-- invoked with the right arguments, but NOTHING reaches the screen unless
-- AA._routine_loaded is true -- their dispatcher (drawings.lua:1897) bails
-- otherwise. That flag means "a rotation is running", and it is set by our own
-- bridge (engine_bridge.lua:330). Forcing it would ALSO hand object-refresh
-- duties to a heartbeat that is not ticking and start the rotation, so it is
-- not an option. Anything that must draw while the bot is off -- an inspector
-- marker, a nav path overlay -- cannot live on their pipeline.
--
-- DrawLib itself is a file-local in drawings.lua and is not exported, so it
-- cannot be reused either. What IS reachable is the projection, which is a
-- plain native, and their conventions, which are readable. Both are copied
-- faithfully below. See MD 02-engine/v2-systems.md [V2SYS-4].
local Host, AA = ...

local WorldDraw = {
    _canvas = nil,
    _pools  = {},   -- [poolName] = { textures = {}, lines = {}, texUsed, lineUsed }
}

-- === LAUNDERING AT THE BOUNDARY =========================================
--
-- Coordinates arrive from ObjectPosition and friends, which under
-- ForceTaint_Strong can hand back Secret Values -- and groundQuad does
-- `x - (offset * radius)` on the caller's value directly, which THROWS on a
-- secret. VectorDraw launders exactly this at its own boundary and says why;
-- this backend is now the DEFAULT for geometry and did not.
--
-- It matters more here than a dropped shape suggests, because not every caller
-- wraps each primitive: travel.lua draws a whole corridor inside ONE pcall, so
-- one bad coordinate aborted the rest of the corridor for that frame AND
-- skipped the WD:Finish that hides last frame's surplus shapes -- stale
-- geometry left on screen.
--
-- A secret that will not launder becomes nil, and a nil coordinate DROPS THE
-- SHAPE, which is the correct failure for an overlay.
local function num(v)
    local U = AA.UnwrapNum
    if not U then return type(v) == "number" and v or nil end
    local n = U(v)
    return type(n) == "number" and n or nil
end

-- The engine's own assets (assets/textures/ in the repo). They live in the WOW
-- INSTALL, <WoW>/_<flavour>_/Textures/, and are put there by
-- aa/systems/draw_textures.lua at engine load (and by deploy.ps1 on a dev
-- machine). Paths are relative to that root with the extension dropped, which
-- is why they look rootless -- searching the bot folder for them finds nothing.
-- A texture loaded from a path (rather than the game catalogue) reports a
-- NEGATIVE fileID, e.g. -9000, which is how to confirm it resolved.
WorldDraw.DISC_TEXTURE = "Textures\\filledcircle"
WorldDraw.RING_TEXTURE = "Textures\\outline"
-- Thicker ring, for when a thin one disappears against busy ground.
WorldDraw.RING_THICK_TEXTURE = "Textures\\outline-thick"

-- === WHY A LINE NEEDS A TEXTURE AT ALL ==================================
--
-- Owner, 2026-09-25: "is it possible to make these lines and circles any
-- smoother?" -- with a screenshot of a hard, stair-stepped yellow line.
--
-- Lines were drawn with SetColorTexture, which is a flat colour fill and has
-- no edge to filter: every pixel is fully on or fully off, so a near-vertical
-- line stair-steps and there is nothing WoW can do about it.
--
-- INSPECTED, not guessed (the TGA was decoded directly): LineTemplate.tga is
-- a 256x256 block of PURE WHITE at alpha 255 with a ONE-PIXEL TRANSPARENT
-- BORDER. The white is so it can be tinted by SetVertexColor; the border is
-- the whole trick -- it gives bilinear filtering something to blend towards
-- at the edge, so a scaled line fades out instead of ending on a hard pixel.
--
-- That is what the asset is FOR, and nothing was using it.
WorldDraw.LINE_TEXTURE = "Textures\\LineTemplate"

-- === PROJECTION ==========================================================
--
-- WorldToScreen(x, y, z) -> normalised x, y, isVisible. MEASURED for the
-- player's own position: 0.5, 0.544, true -- dead centre horizontally, 54%
-- down, which is exactly where an over-the-shoulder camera puts you.
--
-- The conversion to frame coordinates is the engine's (drawings.lua:1791): scale by
-- WorldFrame's size and scale, NEGATE Y under NilName, and anchor everything to
-- WorldFrame's TOPLEFT (their Line2D does SetStartPoint("TOPLEFT", relative)).
-- === BEHIND THE CAMERA MUST NOT DRAW, AND THE OLD GUARD NEVER FIRED =====
--
-- Owner, 2026-09-25: "when a circle texture is BEHIND me, my entire screen goes
-- the colour of that circle ... the lines are okay though".
--
-- MEASURED on classic_beta the same day, against a point placed 0/20/60 yards
-- BEHIND the camera:
--
--   behind the camera -> sx = -1,  sy = -1,  visible = nil
--   in front          -> sx = 0.5, sy = 0.56, visible = true
--
-- The guard was `visible == false`. The native says "not on screen" with NIL
-- and a -1,-1 sentinel, never with false -- so the guard never fired once, and
-- -1 is a perfectly good number that sails through the type check. Project
-- handed back a real frame coordinate for a point behind the player and the
-- ground quad was stretched across the entire screen.
--
-- THE LINES WERE FINE, and that asymmetry is the proof: a line whose ends BOTH
-- fail this way is zero-length and draws nothing, while a quad built from five
-- rim points that all collapse to the same corner is a full-screen triangle.
--
-- REQUIRE visible == true rather than patching the sentinel. It is what the
-- native actually reports, it needs no assumption about which magic number
-- means off-screen, and a point in front but past the screen edge is clipped by
-- WoW anyway -- so nothing that should draw is lost.
function WorldDraw.Project(x, y, z)
    local w2s = AA.Host.WorldToScreen
    if type(w2s) ~= "function" then return nil end
    local ok, sx, sy, visible = pcall(w2s, x, y, z)
    if not ok then return nil end
    -- Laundered: every other client read on this build can arrive secret, and
    -- comparing a secret boolean throws rather than answering.
    if AA.Unwrap then
        local okU, v = pcall(AA.Unwrap, visible)
        if okU then visible = v end
    end
    if visible ~= true then return nil end
    if type(sx) ~= "number" or type(sy) ~= "number" then return nil end
    local wf = WorldFrame
    local scale = wf:GetScale()
    local w, h = wf:GetSize()
    return (sx * w) * scale, -(sy * h) * scale
end

function WorldDraw:Canvas()
    if not self._canvas then
        local c = CreateFrame("Frame", nil, WorldFrame)
        c:SetAllPoints(WorldFrame)
        self._canvas = c
    end
    return self._canvas
end

-- === POOLS ===============================================================
--
-- One pool per logical overlay, so two callers cannot recycle each other's
-- objects. Begin() resets the high-water mark, Finish() hides whatever the
-- frame did not claim.
local function pool(self, name)
    local p = self._pools[name]
    if not p then
        p = { textures = {}, lines = {}, texts = {},
              texUsed = 0, lineUsed = 0, textUsed = 0 }
        self._pools[name] = p
    end
    -- Pools created before .texts existed (a /reload keeps the table) would
    -- index nil on the first Text call. One line, and it removes an entire
    -- class of "worked until you reloaded" bug.
    if not p.texts then p.texts, p.textUsed = {}, 0 end
    return p
end

function WorldDraw:Begin(name)
    if self._texOk == false then
        local VD = AA.VectorDraw
        if VD then pcall(function() VD:Begin(name) end) end
    end
    local p = pool(self, name)
    p.texUsed, p.lineUsed, p.textUsed = 0, 0, 0
    return p
end

function WorldDraw:Finish(name)
    if self._texOk == false then
        local VD = AA.VectorDraw
        if VD then pcall(function() VD:Finish(name) end) end
    end
    local p = pool(self, name)
    for i = p.texUsed + 1, #p.textures do p.textures[i]:Hide() end
    for i = p.lineUsed + 1, #p.lines do p.lines[i]:Hide() end
    for i = p.textUsed + 1, #p.texts do p.texts[i]:Hide() end
end

function WorldDraw:Clear(name)
    if self._texOk == false then
        local VD = AA.VectorDraw
        if VD then pcall(function() VD:Clear(name) end) end
    end
    if name then
        local p = self._pools[name]
        if not p then return end
        for _, t in ipairs(p.textures) do t:Hide() end
        for _, l in ipairs(p.lines) do l:Hide() end
        for _, f in ipairs(p.texts or {}) do f:Hide() end
        p.texUsed, p.lineUsed, p.textUsed = 0, 0, 0
        return
    end
    for k in pairs(self._pools) do self:Clear(k) end
end

-- BACKGROUND + ADD is the whole reason an overlay does not black out the
-- character. Nothing in the UI can render behind the 3D scene -- WorldFrame
-- children still draw after the models -- so the engine sidesteps it: additive
-- blending BRIGHTENS what is already on screen instead of replacing it, and the
-- model shows straight through. An opaque SetColorTexture sits on top like a
-- lid, which is exactly the bug this comment exists to prevent recurring.
local function takeTexture(self, p, texture)
    p.texUsed = p.texUsed + 1
    local t = p.textures[p.texUsed]
    if not t then
        t = self:Canvas():CreateTexture(nil, "BACKGROUND")
        t:SetDrawLayer("BACKGROUND")
        t:SetBlendMode("ADD")
        p.textures[p.texUsed] = t
    end
    t:SetTexture(texture)
    return t
end

local function takeLine(self, p)
    p.lineUsed = p.lineUsed + 1
    local l = p.lines[p.lineUsed]
    if not l then
        l = self:Canvas():CreateLine(nil, "BACKGROUND")
        p.lines[p.lineUsed] = l
    end
    l:SetDrawLayer("BACKGROUND")
    l:SetBlendMode("ADD")
    return l
end

-- === GROUND CIRCLES ======================================================
--
-- A square quad with a circular texture is ALWAYS a circle facing the camera. A
-- circle lying on the ground projects to an ELLIPSE -- squashed by camera
-- pitch, rotated by yaw -- and that ellipse is the entire difference between a
-- shadow on the floor and a sticker on the lens.
--
-- The engine does not assume the ellipse, it FITS one: five rim points (the minimum
-- that determines a conic), solve for the ellipse through them, then feed its
-- axes and rotation into SetTexCoord's 8-argument form -- the only way to draw
-- a rotated quad in WoW. Ported from DrawLib.FilledCircle / Outline /
-- Draw3DTexture (drawings.lua:1209-1534), names kept close to the source.
--
-- Verification trick: an untransformed quad has texcoords exactly
-- 0,0 0,1 1,0 1,1. A correctly ground-projected one does not.
local circleOffsets = {}
for i = 1, 5 do
    circleOffsets[(i * 2) - 1] = -math.cos(((2 * math.pi) / 5) * (i - 1))
    circleOffsets[i * 2] = math.sin(((2 * math.pi) / 5) * (i - 1))
end

local function draw3DTexture(tex, p1, p2, p3, p4, p5, r, g, b, alpha, maxRadius)
    local x1, y1 = p1.x, p1.y
    local x2, y2 = p2.x, p2.y
    local x3, y3 = p3.x, p3.y
    local x4, y4 = p4.x, p4.y
    local x5, y5 = p5.x, p5.y

    local a1, b1, c1 = y1 - y2, x2 - x1, (x1 * y2) - (y1 * x2)
    local a2, b2, c2 = y2 - y3, x3 - x2, (x2 * y3) - (y2 * x3)
    local a3, b3, c3 = y3 - y4, x4 - x3, (x3 * y4) - (y3 * x4)
    local a4, b4, c4 = y4 - y5, x5 - x4, (x4 * y5) - (y4 * x5)

    local cx, cy, cz = (b1 * c4) - (c1 * b4), (c1 * a4) - (a1 * c4), (a1 * b4) - (b1 * a4)
    local a5, b5, c5 = a2, b2, c2
    local a6, b6, c6 = a3, b3, c3

    local ox, oy, oz = x1, y1, 1
    local tx, ty, tz = x5, y5, 1

    local m11, m12, m13 = ty * oz, tz * oy, tz * oz
    local m14, m15, m16 = ty * oy, tx * oz, tz * ox
    local m17, m18, m19 = tx * ox, ty * ox, tx * oy

    local m21, m22, m23 = a5 * a6, a5 * b6, a5 * c6
    local m24, m25, m26 = b5 * a6, b5 * b6, b5 * c6
    local m27, m28, m29 = c5 * a6, c5 * b6, c5 * c6

    local det1 = ((((((-cx * m21 * m11) + (cx * m21 * m12)) - (cy * m24 * m11)) - (cy * m27 * m13)) + (cy * m22 * m12) + (cy * m23 * m13) + (cz * m24 * m14) + (cz * m27 * m12)) - (cz * m22 * m14)) - (cz * m23 * m11)
    local det2 = ((((((((cx * m28 * m13) + (cx * m22 * m15)) - (cx * m26 * m13)) - (cx * m24 * m16)) + (cy * m25 * m15)) - (cy * m25 * m16)) + (cz * m26 * m15) + (cz * m24 * m17)) - (cz * m28 * m16)) - (cz * m22 * m17)
    local det3 = ((((((((cx * m27 * m18) + (cx * m28 * m14)) - (cx * m23 * m19)) - (cx * m26 * m14)) - (cy * m27 * m17)) - (cy * m28 * m19)) + (cy * m23 * m17) + (cy * m26 * m18)) - (cz * m29 * m19)) + (cz * m29 * m18)
    local det4 = ((((((((((((((cx * m27 * m13) + (cx * m21 * m15)) - (cx * m22 * m11)) - (cx * m23 * m13)) - (cx * m21 * m16)) + (cx * m24 * m12) + (cy * m24 * m15)) - (cy * m25 * m11)) - (cy * m28 * m13)) - (cy * m22 * m16)) + (cy * m25 * m12) + (cy * m26 * m13)) - (cz * m26 * m11)) - (cz * m24 * m19)) - (cz * m24 * m18)) - (cz * m27 * m16)) + (cz * m28 * m12) + (cz * m22 * m19) + (cz * m22 * m18) + (cz * m23 * m15)
    local det5 = (((((((((((((-cx * m27 * m11) + (cx * m21 * m18) + (cx * m22 * m14) + (cx * m23 * m12)) - (cx * m21 * m19)) - (cx * m24 * m14)) + (cy * m24 * m18) + (cy * m27 * m16) + (cy * m27 * m15) + (cy * m28 * m12)) - (cy * m22 * m19)) - (cy * m23 * m16)) - (cy * m23 * m15)) - (cy * m26 * m11)) + (cz * m26 * m14) + (cz * m29 * m12)) - (cz * m27 * m19)) - (cz * m28 * m14)) - (cz * m29 * m11)) + (cz * m23 * m18)
    local det6 = ((((((((((((-cx * m27 * m16) - (cx * m28 * m11)) - (cx * m28 * m12)) - (cx * m22 * m19)) + (cx * m23 * m15) + (cx * m26 * m11) + (cx * m26 * m12) + (cx * m24 * m18)) - (cy * m24 * m17)) - (cy * m25 * m19)) + (cy * m28 * m15) + (cy * m22 * m17) + (cy * m25 * m18)) - (cy * m26 * m16)) - (cz * m26 * m19)) + (cz * m29 * m15) + (cz * m27 * m17) + (cz * m28 * m18)) - (cz * m29 * m16)) - (cz * m23 * m17)

    if det1 ~= 0 then
        det4, det2, det5, det6, det3, det1 =
            det4 / det1, det2 / det1, det5 / det1, det6 / det1, det3 / det1, 1
    elseif det4 ~= 0 then
        det2, det5, det6, det3, det4 = det2 / det4, det5 / det4, det6 / det4, det3 / det4, 1
    elseif det2 ~= 0 then
        det5, det6, det3, det2 = det5 / det2, det6 / det2, det3 / det2, 1
    elseif det5 ~= 0 then
        det6, det3, det5 = det6 / det5, det3 / det5, 1
    elseif det6 ~= 0 then
        det3, det6 = det3 / det6, 1
    else
        return false
    end

    det4, det5, det6 = det4 / 2, det5 / 2, det6 / 2

    local A = (det4 * det4) - (det1 * det2)
    if A == 0 then return false end
    local centerX = ((det2 * det5) - (det4 * det6)) / A
    local centerY = ((det1 * det6) - (det4 * det5)) / A

    local B = 2 * ((((det1 * det6 * det6) + (det2 * det5 * det5) + (det3 * det4 * det4)) - (2 * det4 * det5 * det6)) - (det1 * det2 * det3))
    local C = math.sqrt(((det1 - det2) * (det1 - det2)) + (4 * det4 * det4))

    local d1 = A * (C - (det1 + det2))
    local d2 = A * (-C - (det1 + det2))
    if d1 == 0 or d2 == 0 then return false end
    -- CHECKED BEFORE THE ROOT, NOT AFTER. The NaN guard below assumes sqrt of a
    -- negative answers NaN. On this client it THROWS -- measured 2026-10-10 on
    -- classic_beta 1.60.1, from a ground ring seen at a low camera angle:
    --   world_draw.lua:314: bad argument #1 to 'sqrt' (expected non-negative
    --   argument, got -2786724.220779)
    -- (the five rim points no longer fit an ellipse once the rim crosses the
    -- camera plane). So the guard never ran, and the throw took out whatever
    -- else the caller was drawing in the same pcall. Written as `not (>= 0)` so
    -- a NaN quotient is refused too.
    local q1, q2 = B / d1, B / d2
    if not (q1 >= 0 and q2 >= 0) then return false end
    local radius1 = math.sqrt(q1)
    local radius2 = math.sqrt(q2)
    -- NaN guard, which the original does without: sqrt of a negative fails self
    -- equality and would poison every number downstream.
    if radius1 ~= radius1 or radius2 ~= radius2 then return false end

    local angle
    if det4 == 0 then
        angle = (det1 < det2) and 0 or (0.5 * math.pi)
    elseif det1 < det2 then
        if det4 < 0 then
            angle = 0.5 * ((0.5 * math.pi) - math.atan((det1 - det2) / (2 * det4)))
        else
            angle = 0.5 * ((-(0.5 * math.pi)) - math.atan((det1 - det2) / (2 * det4)))
        end
    elseif det4 < 0 then
        angle = 0.5 * ((math.pi - (0.5 * math.pi)) - math.atan((det1 - det2) / (2 * det4)))
    else
        angle = 0.5 * ((math.pi + (0.5 * math.pi)) - math.atan((det1 - det2) / (2 * det4)))
    end

    local radius = math.max(radius1, radius2)
    -- Reject an ill-conditioned fit rather than draw a circle the size of the
    -- screen. See THE DISTANCE GUARD above.
    if maxRadius and radius > maxRadius then return false end
    radius1, radius2 = radius1 * 2, radius2 * 2
    tex:ClearAllPoints()
    tex:SetPoint("TOPLEFT", WorldFrame, "TOPLEFT", centerX - radius, centerY + radius)
    tex:SetPoint("BOTTOMRIGHT", WorldFrame, "TOPLEFT", centerX + radius, centerY - radius)

    local cosAngle, sinAngle = math.cos(-angle), math.sin(-angle)
    radius = radius * 2
    radius1, radius2 = radius1 / radius, radius2 / radius

    local m1 = cosAngle * radius1
    local m2 = -sinAngle * radius2
    local m3 = sinAngle * radius1
    local m4 = cosAngle * radius2

    local texScale = radius1 * radius2 * 2
    if texScale < 0.0003 or texScale ~= texScale then
        tex:Hide()
        return false
    end

    tex:SetTexCoord(
        0.5 + ((m2 - m4) / texScale),  0.5 + ((-m1 + m3) / texScale),
        0.5 + ((-m2 - m4) / texScale), 0.5 + ((m1 + m3) / texScale),
        0.5 + ((m4 + m2) / texScale),  0.5 + ((-m3 - m1) / texScale),
        0.5 + ((m4 - m2) / texScale),  0.5 + ((-m3 + m1) / texScale))

    tex:SetVertexColor(r, g, b, math.max(0, math.min(1, alpha)))
    tex:Show()
    return true
end

-- Axis-aligned fallback: a plain circle facing the camera, at a measured pixel
-- radius. Used when the conic fit is ill-conditioned (see below).
local function simpleQuad(tex, cx, cy, pr, r, g, b, alpha)
    tex:ClearAllPoints()
    tex:SetTexCoord(0, 1, 0, 1)
    tex:SetPoint("TOPLEFT", WorldFrame, "TOPLEFT", cx - pr, cy + pr)
    tex:SetPoint("BOTTOMRIGHT", WorldFrame, "TOPLEFT", cx + pr, cy - pr)
    tex:SetVertexColor(r, g, b, math.max(0, math.min(1, alpha)))
    tex:Show()
    return true
end

-- One ground quad (fill or ring). All five rim points must project or nothing
-- is drawn -- a partial fit produces a wildly wrong ellipse, so all-or-nothing
-- is the correct behaviour, and is what the engine does too.
--
-- === THE DISTANCE GUARD ==================================================
--
-- MEASURED: the same call that renders a 1.5 yd circle correctly at 100 px when
-- it is 1.5 yd away renders it at 553 px when it is 23.8 yd away -- five times
-- BIGGER for something five times further off.
--
-- The cause is the conic fit itself. Five points determine an ellipse, but as
-- the circle recedes and flattens toward the horizon those five projected
-- points approach collinear, and a near-degenerate conic sends the solved major
-- axis to infinity. The engine does not hit this because their circles sit under
-- units in combat range; a nav corridor runs to the horizon.
--
-- So the fit is sanity-checked against a directly measured screen radius. When
-- it disagrees wildly the fit is wrong, not the measurement, and we fall back
-- to an axis-aligned quad -- at which distance the ground-plane squash is not
-- visible anyway.
local FIT_TOLERANCE = 2.5

-- SOLVED ONCE, PAINTED TWICE. A marker is a filled disc UNDER an outline ring
-- at the same centre and the same radius, and this used to be one groundQuad
-- call per texture -- so every marker projected the SAME six world points
-- twice: 12 Project calls (each a WorldToScreen + GetScale + GetSize), ~36
-- native calls and 12 fresh tables, half of it re-solving what the first call
-- had already solved. In the path the switch to textures was made to make
-- cheaper. So the conic solve is split from the paint, and the five rim points
-- live in a module-level scratch mutated in place rather than being reallocated
-- per shape. Safe to share: draw3DTexture and simpleQuad read p.x/p.y on entry
-- and keep no reference, and nothing re-solves between the two paints.
local quadPts = { {}, {}, {}, {}, {} }

-- Project the rim and the centre. Returns pts, cx, cy, bound -- or nil when any
-- rim point is off screen, which is the same refusal the old code made.
local function solveGroundQuad(x, y, z, radius)
    for i = 1, 5 do
        local sx, sy = WorldDraw.Project(
            x - (circleOffsets[(i * 2) - 1] * radius),
            y - (circleOffsets[i * 2] * radius), z)
        if not sx then return nil end
        quadPts[i].x, quadPts[i].y = sx, sy
    end

    -- Directly measured bound: centre plus the furthest rim point.
    local cx, cy = WorldDraw.Project(x, y, z)
    local bound
    if cx then
        bound = 0
        for i = 1, 5 do
            local dx, dy = quadPts[i].x - cx, quadPts[i].y - cy
            local d = math.sqrt(dx * dx + dy * dy)
            if d > bound then bound = d end
        end
        if bound < 2 then bound = 2 end
    end
    return quadPts, cx, cy, bound
end

-- Paint one texture over an already-solved quad.
local function paintGroundQuad(self, p, texture, pts, cx, cy, bound, r, g, b, alpha)
    local tex = takeTexture(self, p, texture)
    local ok = draw3DTexture(tex, pts[1], pts[2], pts[3], pts[4], pts[5],
        r, g, b, alpha, bound and (bound * FIT_TOLERANCE) or nil)
    if ok then return true end
    if cx and bound then return simpleQuad(tex, cx, cy, bound, r, g, b, alpha) end
    tex:Hide()
    return false
end

-- Solve + paint, for the callers that draw exactly one texture (Icon).
local function groundQuad(self, p, texture, x, y, z, radius, r, g, b, alpha)
    local pts, cx, cy, bound = solveGroundQuad(x, y, z, radius)
    if not pts then return false end
    return paintGroundQuad(self, p, texture, pts, cx, cy, bound, r, g, b, alpha)
end

-- Filled disc + outline ring, the pairing the engine's own modules use
-- (drawings_targets.lua:57-60): fill at low alpha under a stronger ring.
-- === ARE THE ASSETS ACTUALLY THERE? =====================================
--
-- The textures above are NOT Blizzard assets and are not in any addon: they are
-- loose files in the WoW install's Textures folder. MEASURED 2026-08-04 --
-- filledcircle -> -8939, outline -> -8944, negative fileIDs, i.e. loaded from a
-- path rather than the game catalogue. ON A CLEAN INSTALL THEY ARE ABSENT and
-- every textured circle would silently draw nothing.
--
-- The engine fetched them at runtime from ITS OWN SERVER (dep/resource.lua:86), which
-- is not an option for a product that has de-merged from the engine. Since
-- 2026-10-08 V2 carries them in its own engine bundle and
-- aa/systems/draw_textures.lua (AA.DrawTextures) writes any that are missing
-- into the WoW folder at engine load. That does NOT make this probe redundant:
-- a file written this session is not visible to the client until WoW is
-- restarted, and the write can fail. So we still detect, and fall back to
-- vector geometry -- which is ours, needs no assets, and is already how
-- navigation draws -- and the warning says WHICH of those it was.
--
-- Probed ONCE and cached, including the negative result. A texture that
-- resolves reports a non-nil id; one that does not reports nil.
--
-- "Textures\filledcircle" -> "filledcircle.tga", the name AA.DrawTextures
-- knows the file by. Every asset probed here is a .tga.
local function assetFile(texturePath)
    local name = tostring(texturePath):match("([^\\/]+)$")
    return name and (name .. ".tga") or nil
end

-- Why a texture that should be there did not resolve, as the tail of a Warn.
-- AA.DrawTextures is read at CALL time and may be absent (an engine whose load
-- order predates it), in which case this says only what is known.
local function whyMissing(texturePath)
    local DT = AA.DrawTextures
    if not (DT and DT.Explain) then return "not installed" end
    local state, why = "unknown", nil
    pcall(function() state, why = DT:Explain(assetFile(texturePath)) end)
    if state == "installed" then
        return "installed this session -- restart WoW to load it"
    elseif state == "failed" then
        return "could not be installed: " .. tostring(why)
    elseif state == "present" then
        return "on disk but not loaded by the client -- restart WoW"
    end
    return "not installed"
end
function WorldDraw:TexturesAvailable()
    if self._texOk ~= nil then return self._texOk end
    local ok = false
    pcall(function()
        local probe = self:Canvas():CreateTexture(nil, "BACKGROUND")
        probe:SetTexture(self.DISC_TEXTURE)
        ok = probe:GetTexture() ~= nil
        probe:Hide()
    end)
    self._texOk = ok
    if not ok and AA.Log then
        AA.Log:Warn("WorldDraw",
            "The disc/ring textures (%s) are %s. Circles fall back to vector drawing until then.",
            tostring(self.DISC_TEXTURE), whyMissing(self.DISC_TEXTURE))
    end
    return ok
end

-- === PROBE THE ASSET YOU ARE ABOUT TO SET, NOT A SIBLING ================
--
-- Probe LINE_TEXTURE directly. An installation can have the disc texture
-- while LineTemplate is still missing or waiting for a client restart.
-- Checking DISC_TEXTURE here would bypass the SetColorTexture fallback
-- and leave connecting lines invisible.
--
-- Cached separately, negative result included, exactly like the disc probe.
function WorldDraw:LineTextureAvailable()
    if self._lineTexOk ~= nil then return self._lineTexOk end
    local ok = false
    pcall(function()
        local probe = self:Canvas():CreateTexture(nil, "BACKGROUND")
        probe:SetTexture(self.LINE_TEXTURE)
        ok = probe:GetTexture() ~= nil
        probe:Hide()
    end)
    self._lineTexOk = ok
    if not ok and AA.Log then
        AA.Log:Warn("WorldDraw",
            "The line texture (%s) is %s. Lines fall back to a hard flat fill "
            .. "until then; circles use a different asset.",
            tostring(self.LINE_TEXTURE), whyMissing(self.LINE_TEXTURE))
    end
    return ok
end

-- Fallback target. VectorDraw is retained-mode with named layers where this is
-- immediate-mode with pools, so Begin/Finish/Clear forward too -- otherwise a
-- caller's clear would leave the fallback geometry frozen on screen.
local function vectorFallback()
    local VD = AA.VectorDraw
    if VD and VD.Available and VD:Available() then return VD end
    return nil
end

-- === NOT OVER THE CHARACTER ============================================
--
-- Owner, 2026-10-13: "can you ensure that 3d draws sit underneath the player?
-- ... right now, i see the draws over the player and over objects etc".
--
-- Nothing here can be drawn UNDER a model (see the BACKGROUND + ADD note
-- above), so the part a model would cover is not drawn at all.
-- AA.DrawOcclusion (aa/ui/draw_occlusion.lua) answers which part that is; this
-- file only asks. Absent, switched off, or throwing, everything draws exactly
-- as it did -- the pcalls are argument-passing, so asking allocates nothing.
-- Read at CALL time: the module loads after this file.
local function occlusion()
    return AA.DrawOcclusion
end

-- May a thing drawn AT this point be drawn? (A marker, a label, an icon: one
-- quad or one string, which is shown or not -- it cannot be cut.)
local function pointShown(x, y, z, sx, sy)
    local occ = occlusion()
    if not occ then return true end
    local ok, shown = pcall(occ.PointVisible, occ, x, y, z, sx, sy)
    return not (ok and shown == false)
end

-- A circle bigger than this is not "at" its centre any more: it is judged by
-- its rim, like a ring.
local MARKER_MAX_RADIUS = 2

function WorldDraw:Circle(poolName, x, y, z, radius, r, g, b, fillAlpha, ringAlpha)
    x, y, z, radius = num(x), num(y), num(z), num(radius)
    if not (x and y and z and radius) then return false end
    if not self:TexturesAvailable() then
        local VD = vectorFallback()
        if VD then
            -- Coerced to a boolean: VectorDraw:Circle returns nothing, and this
            -- function's contract is "did anything draw". Returning its nil
            -- would read as failure to any caller that checks.
            VD:Circle(poolName, x, y, z, radius, r, g, b, fillAlpha, ringAlpha)
            return true
        end
        return false
    end
    local p = pool(self, poolName)
    local pts, cx, cy, bound = solveGroundQuad(x, y, z, radius)
    if not pts then return false end
    if radius <= MARKER_MAX_RADIUS then
        if not pointShown(x, y, z, cx, cy) then return false end
    else
        -- A filled disc cannot be split into segments, so a part-hidden one
        -- is drawn whole and only a wholly hidden one is dropped.
        local occ = occlusion()
        if occ then
            local ok, what = pcall(occ.Ring, occ, x, y, z, radius, cx, cy, bound)
            if ok and what == "hide" then return false end
        end
    end
    local okFill = paintGroundQuad(self, p, self.DISC_TEXTURE, pts, cx, cy, bound,
        r, g, b, fillAlpha or 0.35)
    local okRing = paintGroundQuad(self, p, self.RING_TEXTURE, pts, cx, cy, bound,
        r, g, b, ringAlpha or 0.85)
    return okFill or okRing
end

-- Outline only: ONE ground quad, no disc under it. For a ring that marks a
-- boundary rather than a thing -- a filled disc per aggro radius stacks into a
-- red sheet over a camp. `thick` picks the heavier outline asset.
--
-- Returns false when nothing drew, and that is a real answer the caller is
-- expected to act on: solveGroundQuad refuses unless all five rim points are
-- on screen, which for a 20 yd ring is exactly when the player stands near or
-- inside it. No vector fallback in here for that reason -- the caller already
-- has to own one.
--
-- A SECOND WAY TO ANSWER FALSE (2026-10-13). One textured quad cannot be cut
-- where a character stands in front of it, so a ring whose rim passes behind
-- one answers false and the caller's segments -- which ARE cut, one by one, in
-- WorldDraw:Line -- draw it instead. A ring that is hidden ALTOGETHER answers
-- false, "hidden": the caller should draw nothing, not thirty-two segments
-- that would each be refused in turn.
function WorldDraw:Ring(poolName, x, y, z, radius, r, g, b, alpha, thick)
    x, y, z, radius = num(x), num(y), num(z), num(radius)
    if not (x and y and z and radius) then return false end
    if not self:TexturesAvailable() then return false end
    local pts, cx, cy, bound = solveGroundQuad(x, y, z, radius)
    if not pts then return false end
    local occ = occlusion()
    if occ then
        local ok, what = pcall(occ.Ring, occ, x, y, z, radius, cx, cy, bound)
        if ok and what == "hide" then return false, "hidden" end
        if ok and what == "split" then return false end
    end
    return paintGroundQuad(self, pool(self, poolName),
        thick and self.RING_THICK_TEXTURE or self.RING_TEXTURE,
        pts, cx, cy, bound, r, g, b, alpha or 0.85)
end

-- === A HALF-VISIBLE SEGMENT IS CLIPPED, NOT DROPPED =====================
--
-- Project REFUSES a point behind the camera, and it must -- drawing one sends
-- the segment shooting across the screen (that is what the -1,-1 sentinel did
-- before the banner above was written). But refusing the whole SEGMENT because
-- one end is behind the camera drops exactly the segment nearest the player:
-- the one from the node just walked past to the next one. Texture is the
-- DEFAULT backend for navigation's Draw.line now, so that was the common case,
-- and it read as the route overlay breaking up as the camera turned.
--
-- drawlib.lua:275-308 already had the answer and this is its shape: bisect
-- toward the end that does not project and draw as far as the last point that
-- does. Bisection only ever needs the yes/no from Project -- never the
-- off-screen point's own coordinates -- so no "raw" projection variant is
-- needed, and 8 halvings put the crossing within 1/256 of the segment (four
-- inches on a 50 yd nav hop).
local CLIP_ITERS = 8
-- 20 yd, squared. Below this a segment is too short to have both ends behind
-- the camera and any part of it in front, so it is dropped without the probe --
-- see the comment at the bottom of WorldDraw:Line.
local STRADDLE_MIN_SQ = 400

-- lo is KNOWN to project (asx, asy is its projection); hi is known not to.
local function clipToEdge(asx, asy, ax, ay, az, bx, by, bz)
    local lx, ly, lz = ax, ay, az
    local hx, hy, hz = bx, by, bz
    local ex, ey = asx, asy
    for _ = 1, CLIP_ITERS do
        local mx, my, mz = (lx + hx) * 0.5, (ly + hy) * 0.5, (lz + hz) * 0.5
        local sx, sy = WorldDraw.Project(mx, my, mz)
        if sx then
            ex, ey = sx, sy
            lx, ly, lz = mx, my, mz
        else
            hx, hy, hz = mx, my, mz
        end
    end
    -- ... and the last point that DID project, in the world: paintVisible
    -- needs both ends there to ask what stands in front of the piece.
    return ex, ey, lx, ly, lz
end

local function paintLine(self, p, ax, ay, bx, by, r, g, b, alpha, thickness)
    local l = takeLine(self, p)
    l:SetThickness(thickness or 3)
    -- SOFT EDGE WHERE THERE IS AN ASSET, HARD ONE WHERE THERE IS NOT.
    --
    -- SetColorTexture is a flat fill with no edge to filter, so it stair-steps.
    -- LINE_TEXTURE is white with a 1px transparent border, which bilinear
    -- filtering blends towards -- the same trick every smooth in-game line
    -- uses. Tinted with SetVertexColor because the asset is pure white.
    --
    -- Falls back to the flat fill when the pack is not installed, because a
    -- hard line is still a line and a missing texture would draw nothing at all.
    -- LineTextureAvailable, NOT TexturesAvailable: this branch sets
    -- LINE_TEXTURE, so LINE_TEXTURE is what has to be there.
    if self:LineTextureAvailable() then
        l:SetTexture(self.LINE_TEXTURE)
        l:SetVertexColor(r, g, b, alpha or 0.8)
    else
        l:SetColorTexture(r, g, b, alpha or 0.8)
    end
    l:SetStartPoint("TOPLEFT", WorldFrame, ax, ay)
    l:SetEndPoint("TOPLEFT", WorldFrame, bx, by)
    l:Show()
    return true
end

-- Paint what may be seen of a segment whose two ends both project. Usually
-- that is all of it, as one line; where a character (or, in "full" mode, the
-- world) stands in front of part of it, the visible pieces either side. The
-- pieces are fractions along the segment ON SCREEN, so they are interpolated
-- between the two screen ends -- a straight line projects to a straight line.
local function paintVisible(self, p, x1, y1, z1, x2, y2, z2, ax, ay, bx, by,
                            r, g, b, alpha, thickness)
    local occ = occlusion()
    if occ then
        local ok, sp = pcall(occ.Segment, occ, x1, y1, z1, x2, y2, z2, ax, ay, bx, by)
        if ok and sp then
            local dx, dy = bx - ax, by - ay
            local drew = false
            for i = 1, sp.n do
                local t0, t1 = sp[2 * i - 1], sp[2 * i]
                paintLine(self, p, ax + dx * t0, ay + dy * t0, ax + dx * t1, ay + dy * t1,
                    r, g, b, alpha, thickness)
                drew = true
            end
            return drew
        end
    end
    return paintLine(self, p, ax, ay, bx, by, r, g, b, alpha, thickness)
end

-- One end projects, the other does not: paint from the visible end to the
-- camera crossing.
local function paintClipped(self, p, vsx, vsy, vx, vy, vz, ox, oy, oz,
                            r, g, b, alpha, thickness)
    local ex, ey, lx, ly, lz = clipToEdge(vsx, vsy, vx, vy, vz, ox, oy, oz)
    return paintVisible(self, p, vx, vy, vz, lx, ly, lz, vsx, vsy, ex, ey,
        r, g, b, alpha, thickness)
end

-- A world-space line between two points.
function WorldDraw:Line(poolName, x1, y1, z1, x2, y2, z2, r, g, b, alpha, thickness)
    x1, y1, z1 = num(x1), num(y1), num(z1)
    x2, y2, z2 = num(x2), num(y2), num(z2)
    if not (x1 and y1 and z1 and x2 and y2 and z2) then return false end
    local p = pool(self, poolName)
    local ax, ay = WorldDraw.Project(x1, y1, z1)
    local bx, by = WorldDraw.Project(x2, y2, z2)
    if ax and bx then
        return paintVisible(self, p, x1, y1, z1, x2, y2, z2, ax, ay, bx, by,
            r, g, b, alpha, thickness)
    end
    if ax then
        return paintClipped(self, p, ax, ay, x1, y1, z1, x2, y2, z2,
            r, g, b, alpha, thickness)
    end
    if bx then
        return paintClipped(self, p, bx, by, x2, y2, z2, x1, y1, z1,
            r, g, b, alpha, thickness)
    end
    -- NEITHER end projects. Usually there is genuinely nothing to draw -- and
    -- the banner on Project notes that a both-ends-behind line drawing nothing
    -- is what kept LINES from washing the screen while circles did. But a
    -- segment long enough to pass IN FRONT of the camera with both ends behind
    -- it exists (a long travel hop running past the player), and dropping that
    -- one leaves a gap straddling the whole screen. ONE midpoint probe finds
    -- it; each half then has a visible end, so the clip above handles them and
    -- nothing recurses.
    --
    -- LENGTH-GATED, because the drop path is the BULK path and this would
    -- otherwise be pure cost. route_overlay draws to a 1000 yd radius over a
    -- 249-node route, so on any frame most segments are behind the camera and
    -- are meant to be dropped; an unconditional probe would add a Project (a
    -- WorldToScreen plus a GetScale and a GetSize) to every one of them, every
    -- frame. A segment CANNOT straddle the camera unless it is long enough to
    -- reach past it, and nav hops are metres apart, so only the long ones are
    -- worth the question. Squared, to keep the square root out of it.
    if ((x2 - x1) ^ 2 + (y2 - y1) ^ 2 + (z2 - z1) ^ 2) < STRADDLE_MIN_SQ then
        return false
    end
    local mx, my, mz = (x1 + x2) * 0.5, (y1 + y2) * 0.5, (z1 + z2) * 0.5
    local msx, msy = WorldDraw.Project(mx, my, mz)
    if not msx then return false end
    local okA = paintClipped(self, p, msx, msy, mx, my, mz, x1, y1, z1,
        r, g, b, alpha, thickness)
    local okB = paintClipped(self, p, msx, msy, mx, my, mz, x2, y2, z2,
        r, g, b, alpha, thickness)
    return okA or okB
end

-- === TEXT: A FONTSTRING, NOT A FONT ATLAS ===============================
--
-- Owner, 2026-09-25: "is it better to add more textures for text lol?"
--
-- No. Text as textures means a glyph atlas -- one quad per CHARACTER, manual
-- kerning, and blurry scaling -- where a FontString is ONE region that WoW
-- renders with its own font engine for free. A 20-character label would be 20
-- textured quads against 1 FontString, which is the opposite of the trade that
-- brought us to WorldDraw in the first place.
--
-- This exists so the vector library does not have to be kept alive purely for
-- Text and Icon. With both here, VectorDraw is a genuine fallback rather than
-- a second pipeline running every frame alongside this one.
local function takeText(self, p)
    p.textUsed = p.textUsed + 1
    local f = p.texts[p.textUsed]
    if not f then
        -- Its own frame, because a FontString cannot be positioned by
        -- SetPoint against WorldFrame with the negated Y this projection
        -- produces unless it has a parent to anchor within.
        local holder = CreateFrame("Frame", nil, self:Canvas())
        holder:SetSize(1, 1)
        f = holder:CreateFontString(nil, "OVERLAY")
        f.holder = holder
        if AA.Theme and AA.Theme.SetFont then
            pcall(function() AA.Theme:SetFont(f, 11, "text_primary") end)
        else
            f:SetFontObject("GameFontNormalSmall")
        end
        p.texts[p.textUsed] = f
    end
    return f
end

-- World-space label. Same signature as AA.VectorDraw:Text so the two are
-- interchangeable behind aa/systems/navigation.lua's Draw facade.
function WorldDraw:Text(poolName, text, x, y, z, r, g, b, a)
    x, y, z = num(x), num(y), num(z)
    if not (x and y and z) then return false end
    local sx, sy = WorldDraw.Project(x, y, z)
    if not sx then return false end
    if not pointShown(x, y, z, sx, sy) then return false end
    local f = takeText(self, pool(self, poolName))
    f.holder:ClearAllPoints()
    f.holder:SetPoint("TOPLEFT", WorldFrame, "TOPLEFT", sx, sy)
    f:ClearAllPoints()
    f:SetPoint("CENTER", f.holder, "CENTER", 0, 0)
    f:SetText(tostring(text or ""))
    f:SetTextColor(r or 1, g or 1, b or 1, a or 1)
    f.holder:Show()
    f:Show()
    return true
end

-- === ICON: ALREADY A TEXTURE, SO THIS IS NEARLY FREE ====================
--
-- A world-space icon is one textured ground quad with a different texture --
-- exactly what Circle already does twice. `size` is a world RADIUS, matching
-- Circle's units, so an icon and a marker at the same number are the same size
-- on screen; a screen-pixel size would drift apart with camera distance.
--
-- THE UNITS DISAGREE WITH AA.VectorDraw:Icon, AND THAT IS NOT SETTLED. Its
-- `size` is a drawlib PIXEL width defaulting to 32 (vector_draw.lua:222-226),
-- so the same number means a ground quad tens of yards across here and a
-- sensible sticker there. navigation.lua:340-352 pins Draw.icon to VectorDraw
-- for exactly that reason -- when this method appeared, libWith("Icon") picked
-- it under the default texture preference and every gatherer node drew a 68-YARD
-- quad. FIT_TOLERANCE cannot catch it: `bound` is measured from the same 34-yard
-- rim points, so the fit agrees with the measurement.
--
-- This method therefore has NO caller today (whole-tree grep 2026-09-26: the two
-- Icon call sites, gatherer/script.lua:8154 and fishing.lua:3134, both pass 34
-- through VectorDraw). Unifying the unit means changing both call sites and
-- lifting navigation's pin, which is an owner-sequenced change, not a drive-by.
-- Until then: do not point a pixel-width caller at this without converting.
--
-- NO TexturesAvailable() GATE, deliberately. That probe asks whether the engine's
-- downloaded disc/ring pack is present. An icon's texture is supplied by the
-- CALLER -- a game fileID from C_Item.GetItemIconByID, say -- and gating it on
-- an unrelated asset pack would hide every icon on an install that simply has
-- no route-circle textures.
function WorldDraw:Icon(poolName, icon, x, y, z, size, alpha)
    if icon == nil then return false end
    x, y, z = num(x), num(y), num(z)
    if not (x and y and z) then return false end
    if not pointShown(x, y, z) then return false end
    return groundQuad(self, pool(self, poolName), icon, x, y, z,
        num(size) or 1.0, 1, 1, 1, alpha or 1.0)
end

AA.WorldDraw = WorldDraw
return WorldDraw
