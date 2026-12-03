--[[
    aalib/drawlib.lua -- Extended world-draw API surface for aavec
    ==========================================================================
    Adds a competitor-DrawLib-shaped capability set on TOP of the existing
    aavec Shapes/LibDraw machinery (engine/aavec/aalib/shapes.lua), as its own
    independent module -- ADDITIVE, does not touch Shapes/Vec2/Vec3/Colors and
    does not change their behavior. See MD/06-srcengine/srcengine-port-plan.md section 5 for the
    why (reads camera/world positions only, not tainted unit state -- the
    lowest-friction lift in the whole adoption program) and docs/aavec-api.md
    for the parent library this extends.

    Ported from the competitor's `interface_drawings.lua` (1940 lines), with
    THREE deliberate departures from a literal port:

      1. Screen anchoring. The source library anchors its canvas TOPLEFT and
         normalizes WorldToScreen's return to a 0..1 fraction of screen width/
         height before use (`screenX * self.width * scale`). Every primitive
         here anchors "CENTER", self.relative, "CENTER", sx, sy instead, so
         :WorldToScreen converts the fraction to a CENTRE-RELATIVE PIXEL
         OFFSET of self.relative and hands that to the primitives.

         CORRECTED 2026-09-26. This paragraph used to claim "our own
         WorldToScreen contract is ALREADY pixel-space" and performed no
         rescale at all. That claim came from the docs (docs/aavec-api.md
         section 2, MD/03-api/aa-api-reference.md:808, unlocker-apis.md:508 --
         all three say "world -> screen PIXEL"), and the docs are wrong for
         this host: two independent live measurements in this repo say a
         0..1 FRACTION. See the banner on :WorldToScreen below.

      2. Native-first dispatch. Daemonic's Host.Utils.Draw ALREADY implements
         most of this surface natively (FilledCircle/Arc/FilledArc/Rectangle/
         FilledRectangle/Cylinder/Cross/Arrow/Outline/Texture/CameraPosition/
         RotateX/Y/Z/HexToRGB -- see MD/03-api/unlocker-apis.md's Draw class). NilName's
         LibDraw method surface beyond Line/Circle/Text/Triangle/SetColor/
         SetWidth/ClearCanvas is UNDOCUMENTED (MD/03-api/unlocker-apis.md
         only captures the LibDraw *namespace*, not its methods) -- so every
         primitive below is native-checked (`self.lib.MethodName` existence
         probe, pcall-guarded) FIRST, and only falls back to a ported pure-Lua
         implementation when the native method is absent or throws. This is
         the "guilty until proven safe" rule from MD/CLAUDE.md applied to a
         drawing library: never assume a method exists on an unlocker's
         LibDraw instance just because it exists on the other's.

      3. Deferred scope (see the DEFERRED PRIMITIVES banner below): the mesh
         renderer (Object/RotateObject/LaplacianSmoothing) and the pixel-quad
         projective-texture trick (Draw3DTexture/Triangle2D) that the source
         engine's FilledCircle/FilledArc/FilledRectangle fall back on are
         NOT ported this pass. Filled shapes instead degrade to their
         wireframe/Outline equivalent when no native Filled* primitive exists
         on the active adapter. See the banner comment for the full reasoning.

    WorldToScreen / CameraPosition: this module reads the bare globals
    (`WorldToScreen`, `GetCameraPosition`) directly, exactly like the existing
    aavec Shapes.lua does (`shapes.lua`'s `toScreen()` helper) -- NOT via
    `AA.Platform.Draw`, so aalib stays a portable, AA-independent module (its
    existing convention: plain modules, no `Host`/`AA` vararg). The labeled
    `AA.Platform.Draw.WorldToScreen` / `.CameraPosition` ops exist alongside
    this for any AA system that wants the labeled-per-adapter style instead of
    a bare global (see docs/platform-api.md); both point at the same globals.

    Usage:
        local DrawLib = Host:Require('/scripts/autoazeroth/aavec/aalib/drawlib')
        -- optional: wire a native Host.Utils.Draw instance for the fast path
        local libInst = (Host.Utils and Host.Utils.Draw) and Host.Utils.Draw:New() or nil
        local ctx = DrawLib.New(libInst)

        -- every frame, from YOUR OWN pcall-wrapped update tick (mirrors the
        -- existing Shapes.clear()/Shapes.line() convention -- this module
        -- does not run its own OnUpdate loop):
        ctx:ClearCanvas()
        ctx:SetColor(255, 60, 60, 200)
        ctx:Line(x1, y1, z1, x2, y2, z2)
        ctx:Circle(x, y, z, 3)

        -- off-screen "enemy is that way" indicator (the headline ask): bisect
        -- from a KNOWN-VISIBLE world point (e.g. the player) toward an
        -- off-screen target, then paint at the screen-edge crossing point:
        local ex, ey = ctx:ClipToScreenEdge(px, py, pz, tx, ty, tz)
        if ex then ctx:ScreenMarker(ex, ey, 10) end
]]

-- ---------------------------------------------------------------------------
-- Module-level locals, declared BEFORE any function body that closes over
-- them. This is the ForceTaint local-declaration-order discipline (project
-- memory `aavec-draw-forcetaint`, also called out explicitly in
-- docs/aavec-api.md and demonstrated in engine/systems/navigation.lua around
-- its `_Shapes/_Colors` locals): under ForceTaint_Strong, a function defined
-- BEFORE a same-named local exists resolves that name as a GLOBAL (an _ENV
-- table access) rather than an upvalue, and reading a global from inside a
-- tainted per-frame draw callback throws "attempt to iterate a table that is
-- tainted". Every free variable this file's functions touch is captured here,
-- at the top, before the first `function DrawLib:...` definition below.
-- ---------------------------------------------------------------------------
local WorldToScreen   = WorldToScreen
local GetCameraPos    = GetCameraPosition
local CreateFrame     = CreateFrame
local UIParent        = UIParent

local math_abs, math_sqrt, math_sin, math_cos, math_floor, math_min, math_max, math_pi, math_atan2, math_rad, math_huge =
    math.abs, math.sqrt, math.sin, math.cos, math.floor, math.min, math.max, math.pi, math.atan2, math.rad, math.huge

local type, tonumber, pairs, ipairs, setmetatable = type, tonumber, pairs, ipairs, setmetatable
local tinsert, tremove = table.insert, table.remove
local string_gsub, string_len, string_sub = string.gsub, string.len, string.sub

-- ---------------------------------------------------------------------------
-- Pure-math helpers (no game-state reads)
-- ---------------------------------------------------------------------------

local function isFiniteNumber(value)
    return type(value) == "number" and value == value and value ~= math_huge and value ~= -math_huge
end

-- Hex string (#RGB / #RRGGBB / #RRGGBBAA, "#" optional) -> r,g,b,a (0-255 ints).
-- Pure-Lua fallback for when the native lib instance has no HexToRGB method.
local function hexToRgbInternal(hexColor)
    hexColor = string_gsub(hexColor, "#", "")
    local len = string_len(hexColor)
    if len == 3 then
        local r = tonumber("0x" .. string_sub(hexColor, 1, 1) .. string_sub(hexColor, 1, 1))
        local g = tonumber("0x" .. string_sub(hexColor, 2, 2) .. string_sub(hexColor, 2, 2))
        local b = tonumber("0x" .. string_sub(hexColor, 3, 3) .. string_sub(hexColor, 3, 3))
        return r, g, b, 255
    elseif len == 6 then
        local r = tonumber("0x" .. string_sub(hexColor, 1, 2))
        local g = tonumber("0x" .. string_sub(hexColor, 3, 4))
        local b = tonumber("0x" .. string_sub(hexColor, 5, 6))
        return r, g, b, 255
    elseif len == 8 then
        local r = tonumber("0x" .. string_sub(hexColor, 1, 2))
        local g = tonumber("0x" .. string_sub(hexColor, 3, 4))
        local b = tonumber("0x" .. string_sub(hexColor, 5, 6))
        local a = tonumber("0x" .. string_sub(hexColor, 7, 8))
        return r, g, b, a
    end
    return nil, nil, nil, nil
end

local function dist3(x1, y1, z1, x2, y2, z2)
    if not (isFiniteNumber(x1) and isFiniteNumber(y1) and isFiniteNumber(z1)
        and isFiniteNumber(x2) and isFiniteNumber(y2) and isFiniteNumber(z2)) then
        return math_huge
    end
    local dx, dy, dz = x2 - x1, y2 - y1, z2 - z1
    return math_sqrt(dx * dx + dy * dy + dz * dz)
end

-- Generic point rotation around an arbitrary center, one axis at a time.
-- Pure math, ported verbatim from the source library (its DrawLib.RotateX/Y/Z).
-- Kept as free functions (not methods) since they need no draw-context state.
local function rotateAroundX(cx, cy, cz, px, py, pz, angle)
    if not angle then return px, py, pz end
    local s, c = math_sin(angle), math_cos(angle)
    px, py, pz = px - cx, py - cy, pz - cz
    local nx = px + cx
    local ny = ((py * c) - (pz * s)) + cy
    local nz = (py * s) + (pz * c) + cz
    return nx, ny, nz
end

local function rotateAroundY(cx, cy, cz, px, py, pz, angle)
    if not angle then return px, py, pz end
    local s, c = math_sin(angle), math_cos(angle)
    px, py, pz = px - cx, py - cy, pz - cz
    local nx = (pz * s) + (px * c) + cx
    local ny = py + cy
    local nz = ((pz * c) - (px * s)) + cz
    return nx, ny, nz
end

local function rotateAroundZ(cx, cy, cz, px, py, pz, angle)
    if not angle then return px, py, pz end
    local s, c = math_sin(angle), math_cos(angle)
    px, py, pz = px - cx, py - cy, pz - cz
    local nx = ((px * c) - (py * s)) + cx
    local ny = (px * s) + (py * c) + cy
    local nz = pz + cz
    return nx, ny, nz
end

-- ---------------------------------------------------------------------------
-- Native-lib dispatch helper: call a method on the optional Host.Utils.Draw
-- instance ONLY if it actually exists on that instance (never assume), and
-- pcall it so a throwing/broken native method degrades to the pure-Lua
-- fallback instead of erroring the caller's draw tick.
-- Returns true if the native call ran successfully.
-- ---------------------------------------------------------------------------
local function tryNative(lib, methodName, ...)
    if not lib then return false end
    local fn = lib[methodName]
    if type(fn) ~= "function" then return false end
    local ok = pcall(fn, lib, ...)
    return ok
end

-- Visibility as a tri-state: 1 visible, -1 not visible, 0 not reported.
-- A SEPARATE NAMED FUNCTION, not an inline closure, for two reasons. It is
-- pcall'd -- `isVisible == true` on a Secret Value THROWS, and the comparison
-- has to be inside the pcall, not just the read -- and pcall(f, arg) allocates
-- nothing where a closure with upvalues allocates one per evaluation, which
-- matters on a per-shape-per-frame path (the same trap navigation.lua's
-- Draw.marker documents).
local function visState(v)
    if v == true then return 1 end
    if v == false then return -1 end
    return 0
end

-- ---------------------------------------------------------------------------
-- DrawLib context (mirrors the source library's `self` context object).
-- ---------------------------------------------------------------------------
local DrawLib = {}
DrawLib.__index = DrawLib

--- Create a new draw context.
--- @param hostDrawInstance table|nil  Optional Host.Utils.Draw:New() instance
---        (the native LibDraw canvas). When present, every primitive below
---        tries it first. When nil, every primitive uses the pure-Lua
---        pooled-object fallback (own canvas, CENTER-relative to `parentFrame`).
--- @param parentFrame Frame|nil  Defaults to UIParent (matches the existing
---        aavec/navigation.lua CENTER-relative-to-UIParent convention).
function DrawLib.New(hostDrawInstance, parentFrame)
    local relative = parentFrame or UIParent
    local self = setmetatable({
        lib = hostDrawInstance,
        relative = relative,
        canvas = CreateFrame("Frame", nil, relative),
        color = { 1, 1, 1, 1 },   -- 0..1 per channel, matches aalib/colors.lua's convention
        line_width = 1,
        lines = {}, lines_used = {},
        texts = {}, texts_used = {},
        textures = {}, textures_used = {},
        arcSegments = 24,
        lineClampIters = 6,
        clipSamples = 4,
        _objectWarnDone = false,
    }, DrawLib)
    self.canvas:SetAllPoints(relative)
    return self
end

-- ---------------------------------------------------------------------------
-- Projection primitives (the highest-value, adapter-agnostic core)
-- ---------------------------------------------------------------------------

--- World -> screen. Returns sx, sy as a PIXEL OFFSET FROM THE CENTRE of
--- self.relative -- which is exactly what every primitive below anchors with --
--- or nil, nil when the point does not project.
---
--- === THE NATIVE RETURNS A 0..1 FRACTION, NOT PIXELS =====================
---
--- MEASURED on this host (classic_beta, nilname), recorded in
--- aa/ui/world_draw.lua:78-82 for the player's own position: 0.5, 0.544, true
--- -- dead centre horizontally, 54% down. world_draw.lua:125-128 rescales by
--- WorldFrame's size, and aa/ui/panels/object_inspector.lua arrived at the same
--- rescale independently. Three docs say "pixel" (see departure #1 in the
--- header); two live measurements against the running client say fraction, and
--- a measurement beats a doc.
---
--- Unscaled, a 0..1 fraction anchored as a pixel offset puts EVERY pure-Lua
--- primitive inside a half-pixel of screen centre. That path is live here, not
--- theoretical: nilname's LibDraw surface beyond Line/Circle/Text/Triangle/
--- SetColor/SetWidth/ClearCanvas is UNDOCUMENTED, which is precisely why every
--- primitive below is native-PROBED at runtime (see departure #2 in the header) --
--- so for Texture, the fishing pool icon and the gatherer ESP node icon, the
--- pure-Lua projection has to be correct whether or not a native exists.
---
--- UNDOCUMENTED, NOT ABSENT (corrected in the final review, 2026-09-26). This
--- said "carries Line/Circle/Text/Triangle only (MD/03-api/unlocker-apis.md)",
--- citing that doc as the measurement. The doc says the opposite: line 165 gives
--- NilName "Namespace only: NoName.Utils.Draw:New() (LibDraw). No methods
--- documented -- the library page was never captured", flagged "do not assume the
--- Daemonic method names port". An unanswered question had been written down as a
--- confident no, contradicting this file's own header 230 lines above -- the
--- nil-is-a-question rule applied to documentation. The projection below does not
--- change either way; only the reason for trusting it does, and a live
--- UsingNative() probe on nilname is still owed.
---
--- === OFF-SCREEN IS REPORTED WITH nil, NOT false =========================
---
--- MEASURED the same day (world_draw.lua:87-111) against a point 0/20/60 yd
--- BEHIND the camera: sx = -1, sy = -1, visible = nil. The guard here was
--- `isVisible == false`, so it never fired once and -1,-1 came back as a
--- perfectly good coordinate pair. Worse than one mis-placed shape:
--- ClipToScreenEdge below decides "the target is already visible" from this
--- same call, so the off-screen clipping this module exists for never bisected.
---
--- So: the FLAG decides when the host reports one, and the host that does not
--- report one (documented NilName two-return form, unlocker-apis.md
--- "WorldToScreen(x,y,z) -> x, y") is not silently stripped of every shape --
--- a nil is a question, not an answer. The fraction answers it instead: an
--- on-screen fraction lies in 0..1, and the measured -1,-1 sentinel does not.
--- One assumption (fractions, measured) settles both the rescale and this.
function DrawLib:WorldToScreen(x, y, z)
    -- A table -- or the boolean false -- reaching a native is a memory access
    -- violation that no pcall catches; it killed the client on 2026-09-24. This
    -- is a native call on the hot path, so the type guard is the only guard.
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then
        return nil, nil
    end
    local sx, sy, isVisible = WorldToScreen(x, y, z)
    -- Rejects a Secret coordinate too: type() answers something other than
    -- "number" for one, and nothing below then compares against it.
    if type(sx) ~= "number" or type(sy) ~= "number" then return nil, nil end
    local okVis, state = pcall(visState, isVisible)
    if not okVis then state = 0 end
    if state < 0 then return nil, nil end
    if state == 0 and (sx < 0 or sx > 1 or sy < 0 or sy > 1) then
        return nil, nil
    end
    local rel = self.relative
    local w, h = rel:GetSize()
    if type(w) ~= "number" or type(h) ~= "number" then return nil, nil end
    local scale = rel:GetScale()
    if type(scale) ~= "number" then scale = 1 end
    -- Y is inverted: the fraction grows DOWNWARD from the top of the frame,
    -- while a CENTER-relative WoW offset grows upward.
    return (sx - 0.5) * w * scale, (0.5 - sy) * h * scale
end

--- Raw projection: the native's own return, unconverted -- a 0..1 fraction on
--- this host, plus the -1,-1 sentinel and a nil flag for a point that is not on
--- screen (see the banner above). NOT used by ClipToScreenEdge: bisection needs
--- only the yes/no, never the off-screen point's coordinates, so there is
--- nothing to gain by handing it a sentinel to average.
function DrawLib:WorldToScreenRaw(x, y, z)
    return WorldToScreen(x, y, z)
end

--- Current camera world position. Native on both adapters:
---   NilName  : GetCameraPosition() -> x, y, z  (documented, no shim needed)
---   Daemonic : GetCameraPosition() -> x, y, z  (mapped by daemonic_shim.lua's
---              passthrough("GetCameraPosition", "GetCameraPosition"))
function DrawLib:CameraPosition()
    return GetCameraPos()
end

function DrawLib:Distance(x1, y1, z1, x2, y2, z2)
    return dist3(x1, y1, z1, x2, y2, z2)
end

-- ---------------------------------------------------------------------------
-- ClipToScreenEdge / ClipWorldSegmentToScreen -- iterative-bisection clipping
-- of a world segment onto the visible screen border. THE headline capability
-- this port exists for: "enemy is that way" off-screen indicators. Pure math
-- over WorldToScreen calls -- no native equivalent exists on either adapter,
-- so this is always our own implementation regardless of backend. Ported
-- near-verbatim from the source library (both functions only ever call
-- `self:WorldToScreen`, so the port carries essentially zero semantic risk).
-- ---------------------------------------------------------------------------

--- Binary-search from a KNOWN-VISIBLE point A toward an off-screen point B to
--- find the screen-edge crossing. Returns screenX, screenY, worldX, worldY,
--- worldZ of the last-visible sample, or nil, nil if A itself isn't visible.
function DrawLib:ClipToScreenEdge(ax, ay, az, bx, by, bz, customIters)
    local screenAX, screenAY = self:WorldToScreen(ax, ay, az)
    if not (screenAX and screenAY) then
        return nil, nil -- starting point must be visible
    end

    local screenBX, screenBY = self:WorldToScreen(bx, by, bz)
    if screenBX and screenBY then
        return screenBX, screenBY, bx, by, bz -- target is already visible
    end

    local lx, ly, lz = ax, ay, az
    local hx, hy, hz = bx, by, bz
    local iters = customIters or self.lineClampIters or 6
    local edgeSX, edgeSY = screenAX, screenAY
    local edgeWX, edgeWY, edgeWZ = ax, ay, az

    for _ = 1, iters do
        local mx, my, mz = (lx + hx) * 0.5, (ly + hy) * 0.5, (lz + hz) * 0.5
        local sX, sY = self:WorldToScreen(mx, my, mz)
        if sX and sY then
            edgeSX, edgeSY = sX, sY
            edgeWX, edgeWY, edgeWZ = mx, my, mz
            lx, ly, lz = mx, my, mz
        else
            hx, hy, hz = mx, my, mz
        end
    end

    return edgeSX, edgeSY, edgeWX, edgeWY, edgeWZ
end

--- Robustly clip a world-space segment to the visible screen using sampling +
--- bisection. Returns up to two 2D screen points ({x=,y=} pairs) in segment
--- order, or nil if no portion of the segment is visible.
function DrawLib:ClipWorldSegmentToScreen(ax, ay, az, bx, by, bz)
    local aSX, aSY = self:WorldToScreen(ax, ay, az)
    local bSX, bSY = self:WorldToScreen(bx, by, bz)

    if aSX and aSY and bSX and bSY then
        return { { x = aSX, y = aSY }, { x = bSX, y = bSY } }
    end

    if aSX and aSY and not (bSX and bSY) then
        local eSX, eSY = self:ClipToScreenEdge(ax, ay, az, bx, by, bz)
        if eSX and eSY then
            return { { x = aSX, y = aSY }, { x = eSX, y = eSY } }
        else
            return { { x = aSX, y = aSY } }
        end
    elseif bSX and bSY and not (aSX and aSY) then
        local eSX, eSY = self:ClipToScreenEdge(bx, by, bz, ax, ay, az)
        if eSX and eSY then
            return { { x = eSX, y = eSY }, { x = bSX, y = bSY } }
        else
            return { { x = bSX, y = bSY } }
        end
    end

    -- Both endpoints are off-screen. Sample along the segment to find any
    -- visible span, then bisection-refine the entry/exit boundaries.
    local samples = self.clipSamples or 4
    local vis, ts = {}, {}
    local function worldAt(t)
        return ax + (bx - ax) * t, ay + (by - ay) * t, az + (bz - az) * t
    end
    local function projVisible(t)
        local wx, wy, wz = worldAt(t)
        local sx, sy = self:WorldToScreen(wx, wy, wz)
        if sx and sy then return true, sx, sy end
        return false, nil, nil
    end

    for i = 0, samples do
        local t = i / samples
        ts[i] = t
        vis[i] = projVisible(t)
    end

    local iStart, iEnd
    for i = 0, samples do
        if vis[i] then
            iStart = i
            iEnd = i
            while (iEnd + 1) <= samples and vis[iEnd + 1] do
                iEnd = iEnd + 1
            end
            break
        end
    end

    if not iStart then
        return nil -- no visible portion on this segment
    end

    local enterLowT = (iStart > 0) and ts[iStart - 1] or 0
    local enterHighT = ts[iStart]
    local exitLowT = ts[iEnd]
    local exitHighT = (iEnd < samples) and ts[iEnd + 1] or 1

    local iters = self.lineClampIters or 8
    local eSX, eSY, xSX, xSY

    for _ = 1, iters do
        local mid = (enterLowT + enterHighT) * 0.5
        local ok, sx, sy = projVisible(mid)
        if ok then
            eSX, eSY = sx, sy
            enterHighT = mid
        else
            enterLowT = mid
        end
    end

    for _ = 1, iters do
        local mid = (exitLowT + exitHighT) * 0.5
        local ok, sx, sy = projVisible(mid)
        if ok then
            xSX, xSY = sx, sy
            exitLowT = mid
        else
            exitHighT = mid
        end
    end

    if eSX and eSY and xSX and xSY then
        return { { x = eSX, y = eSY }, { x = xSX, y = xSY } }
    end

    return nil
end

-- ---------------------------------------------------------------------------
-- Color / style state
-- ---------------------------------------------------------------------------

--- Accepts (r,g,b,a) as 0-255 numbers, a hex string ("#RRGGBB"[AA]), or a
--- {r,g,b,a} / {r,g,b} array (0-255 per element). Mirrors the source
--- library's polymorphic SetColor signature. Stores 0..1 internally (matches
--- aalib/colors.lua) and mirrors the same color into the native lib instance
--- (if present) so native-dispatched primitives (Circle/FilledCircle/etc.)
--- use the same color as our own pure-Lua fallback primitives.
function DrawLib:SetColor(r, g, b, a)
    if type(r) == "string" then
        r, g, b, a = self:HexToRGB(r)
    elseif type(r) == "table" then
        r, g, b, a = r[1], r[2], r[3], g
    end
    r, g, b, a = r or 255, g or 255, b or 255, a or 255
    self.color[1] = r / 255
    self.color[2] = g / 255
    self.color[3] = b / 255
    self.color[4] = a / 255
    tryNative(self.lib, "SetColor", r, g, b, a)
end

--- Same as SetColor but takes already-0..1 floats (or a {r,g,b,a} 0..1 table)
--- -- i.e. the aalib/colors.lua convention directly, no /255 conversion.
function DrawLib:SetColorRaw(r, g, b, a)
    if type(r) == "table" then
        self.color[1], self.color[2], self.color[3], self.color[4] = r[1], r[2], r[3], r[4] or 1
    else
        self.color[1], self.color[2], self.color[3], self.color[4] = r, g, b, a
    end
    tryNative(self.lib, "SetColor",
        (self.color[1] or 1) * 255, (self.color[2] or 1) * 255,
        (self.color[3] or 1) * 255, (self.color[4] or 1) * 255)
end

function DrawLib:SetAlpha(alpha)
    alpha = alpha or 255
    self.color[4] = alpha / 255
    tryNative(self.lib, "SetAlpha", alpha)
end

function DrawLib:SetWidth(width)
    self.line_width = width
    tryNative(self.lib, "SetWidth", width)
end

--- Hex string -> r,g,b,a (0-255 ints). Native-first (Daemonic's Draw:HexToRGB
--- returns r,g,b only per its doc table -- we always compute `a` ourselves
--- from the pure-Lua path so a caller gets a consistent 4-value contract
--- regardless of adapter).
function DrawLib:HexToRGB(hexColor)
    if self.lib and type(self.lib.HexToRGB) == "function" then
        local ok, r, g, b = pcall(self.lib.HexToRGB, self.lib, hexColor)
        if ok and r then
            local _, _, _, a = hexToRgbInternal(hexColor)
            return r, g, b, a or 255
        end
    end
    return hexToRgbInternal(hexColor)
end

-- ---------------------------------------------------------------------------
-- Pure-Lua pooled-object fallback primitives (own canvas, CENTER-relative to
-- self.relative -- matches the existing FR pool convention in
-- engine/systems/navigation.lua and the "pre-allocate, recycle, never grow
-- per-frame" pooling rule in docs/aavec-api.md section 4). Used only when
-- `self.lib` is absent, or the equivalent native method threw/is missing.
-- ---------------------------------------------------------------------------

--- Screen-space line, native-first (Daemonic's Draw:Line2D(sx,sy,ex,ey) per
--- MD/03-api/unlocker-apis.md), pure-Lua pooled fallback otherwise. PUBLIC on purpose:
--- this is the only way to actually paint something AT the screen coordinate
--- ClipToScreenEdge/ClipWorldSegmentToScreen hand back -- those two return
--- screen coords precisely because the underlying world point is off-screen,
--- so there is no valid world position left to hand to Line/Text/Texture.
function DrawLib:Line2D(x1, y1, x2, y2)
    if not (x1 and y1 and x2 and y2) then return end
    if tryNative(self.lib, "Line2D", x1, y1, x2, y2) then return end

    local ln = tremove(self.lines)
    if not ln then ln = self.canvas:CreateLine() end
    ln:SetColorTexture(self.color[1], self.color[2], self.color[3],
        math_min(1, math_max(0, self.color[4] or 1)))
    if self.line_width then ln:SetThickness(self.line_width) end
    ln:ClearAllPoints()
    ln:SetStartPoint("CENTER", self.relative, x1, y1)
    ln:SetEndPoint("CENTER", self.relative, x2, y2)
    ln:Show()
    tinsert(self.lines_used, ln)
end

--- Small screen-space marker (filled square) at raw screen coordinates --
--- e.g. an off-screen "enemy is that way" dot at the point ClipToScreenEdge
--- returns. Pure-Lua pooled texture; no native equivalent is documented for
--- a bare screen-space dot on either adapter, so this is always our own
--- implementation (cheap: one pooled texture, no WorldToScreen call needed
--- since the input is already screen-space).
function DrawLib:ScreenMarker(sx, sy, size)
    if not (sx and sy) then return end
    size = size or 6
    local tex = tremove(self.textures)
    if not tex then tex = self.canvas:CreateTexture(nil, "OVERLAY") end
    tex:ClearAllPoints()
    tex:SetColorTexture(self.color[1], self.color[2], self.color[3],
        math_min(1, math_max(0, self.color[4] or 1)))
    tex:SetSize(size, size)
    tex:SetPoint("CENTER", self.relative, "CENTER", sx, sy)
    tex:Show()
    tinsert(self.textures_used, tex)
end

--- Line between two world points. Subdivides recursively past `maxDistance`
--- (default 500y, matches the source library) so a very long segment doesn't
--- get a single straight (and potentially very-wrong-looking) chord, then
--- clips a partially-offscreen segment onto the visible edge via
--- ClipToScreenEdge rather than simply refusing to draw it.
function DrawLib:Line(x1, y1, z1, x2, y2, z2, maxDistance)
    if not (isFiniteNumber(x1) and isFiniteNumber(y1) and isFiniteNumber(z1)
        and isFiniteNumber(x2) and isFiniteNumber(y2) and isFiniteNumber(z2)) then
        return
    end

    if tryNative(self.lib, "Line", x1, y1, z1, x2, y2, z2) then return end

    if not maxDistance or maxDistance <= 0 then maxDistance = 500 end
    if dist3(x1, y1, z1, x2, y2, z2) > maxDistance then
        local mx, my, mz = (x1 + x2) / 2, (y1 + y2) / 2, (z1 + z2) / 2
        self:Line(x1, y1, z1, mx, my, mz, maxDistance)
        self:Line(mx, my, mz, x2, y2, z2, maxDistance)
        return
    end

    local sx1, sy1 = self:WorldToScreen(x1, y1, z1)
    local sx2, sy2 = self:WorldToScreen(x2, y2, z2)

    if sx1 and sy1 and sx2 and sy2 then
        self:Line2D(sx1, sy1, sx2, sy2)
        return
    end
    if (not sx1 or not sy1) and (not sx2 or not sy2) then
        return -- both endpoints off-screen: nothing to draw
    elseif not sx1 or not sy1 then
        local ex, ey = self:ClipToScreenEdge(x2, y2, z2, x1, y1, z1)
        if ex and ey then self:Line2D(sx2, sy2, ex, ey) end
    else
        local ex, ey = self:ClipToScreenEdge(x1, y1, z1, x2, y2, z2)
        if ex and ey then self:Line2D(sx1, sy1, ex, ey) end
    end
end

-- ---------------------------------------------------------------------------
-- Circle / Arc (native-first, wireframe pure-Lua fallback)
-- ---------------------------------------------------------------------------

function DrawLib:Circle(x, y, z, radius, steps)
    if not (x and y and z and radius) then return end
    if tryNative(self.lib, "Circle", x, y, z, radius, steps) then return end

    steps = steps or 24
    local step = (2 * math_pi) / steps
    local lastX, lastY
    for i = 0, steps do
        local angle = i * step
        local nx, ny = x + math_cos(angle) * radius, y + math_sin(angle) * radius
        if lastX then self:Line(lastX, lastY, z, nx, ny, z) end
        lastX, lastY = nx, ny
    end
end

--- Filled circle. DEFERRED: no pure-Lua fill port this pass (the source
--- library's fallback is Draw3DTexture, a ~230-line projective pixel-quad
--- texture-mapping routine bound to its own TOPLEFT/normalized-scale canvas
--- convention -- see the DEFERRED PRIMITIVES banner at the bottom of this
--- file). Native-first when the adapter has a real FilledCircle; degrades to
--- the wireframe Circle otherwise so something is always visible (fails
--- safe, never silently draws nothing AND never errors).
function DrawLib:FilledCircle(x, y, z, radius)
    if not (x and y and z and radius) then return end
    if tryNative(self.lib, "FilledCircle", x, y, z, radius) then return end
    self:Circle(x, y, z, radius)
end

--- Outline: source library's own degrade path for FilledCircle when no
--- native fill is available AND the 5-rim native-texture quick path (also
--- deferred) doesn't apply -- here that is simply the same wireframe Circle,
--- kept as a distinct name for call-site parity with the source API and any
--- future overlay port that calls Outline() specifically expecting a
--- (possibly thicker) ring rather than a generic Circle.
function DrawLib:Outline(x, y, z, radius)
    if tryNative(self.lib, "Outline", x, y, z, radius) then return end
    local prevWidth = self.line_width
    self:SetWidth(math_max(2, math_min(6, radius / 3)))
    self:Circle(x, y, z, radius)
    self:SetWidth(prevWidth)
end

function DrawLib:Arc(centerX, centerY, centerZ, radius, angleDegrees, startAngle)
    if not (centerX and centerY and centerZ and radius and angleDegrees) then return end
    if tryNative(self.lib, "Arc", centerX, centerY, centerZ, radius, angleDegrees, startAngle) then return end

    startAngle = startAngle or 0
    local halfAngle = angleDegrees * 0.5
    local segments = self.arcSegments or 24
    local step = angleDegrees / segments
    local startDeg = -halfAngle

    local prevX, prevY, firstX, firstY
    for i = 0, segments do
        local deg = startDeg + (i * step)
        local rad = startAngle + math_rad(deg)
        local sx, sy = self:WorldToScreen(
            centerX + (math_cos(rad) * radius),
            centerY + (math_sin(rad) * radius),
            centerZ)
        if prevX and sx then
            self:Line2D(prevX, prevY, sx, sy)
        elseif not firstX then
            firstX, firstY = sx, sy
        end
        if sx then prevX, prevY = sx, sy end
    end

    local cx, cy = self:WorldToScreen(centerX, centerY, centerZ)
    if cx and prevX then self:Line2D(cx, cy, prevX, prevY) end
    if cx and firstX then self:Line2D(cx, cy, firstX, firstY) end
end

--- Filled arc. DEFERRED (same reasoning as FilledCircle): native-first,
--- degrades to the wireframe Arc (which already closes both radii to the
--- center, so the degrade still reads as a wedge, just unfilled).
function DrawLib:FilledArc(centerX, centerY, centerZ, radius, angleDegrees, startAngle)
    if tryNative(self.lib, "FilledArc", centerX, centerY, centerZ, radius, angleDegrees, startAngle) then return end
    self:Arc(centerX, centerY, centerZ, radius, angleDegrees, startAngle)
end

-- ---------------------------------------------------------------------------
-- Rectangle / Cylinder (wireframe -- pure math + self:Line, cheap to port in full)
-- ---------------------------------------------------------------------------

local function rotateXY(cx, cy, px, py, cosA, sinA)
    local dx, dy = px - cx, py - cy
    return cx + (dx * cosA) - (dy * sinA), cy + (dx * sinA) + (dy * cosA)
end

--- Wireframe rectangle. `halfWidth`/`halfHeight` (matches the source
--- library's own convention, NOT the native adapter's full-width/length
--- convention -- see the native-dispatch line below, which doubles them).
function DrawLib:Rectangle(centerX, centerY, centerZ, halfWidth, halfHeight, rotation)
    if not (centerX and halfWidth and halfHeight) then return end
    if tryNative(self.lib, "Rectangle", centerX, centerY, centerZ,
        halfWidth * 2, halfHeight * 2, rotation or 0) then return end

    rotation = rotation or 0
    local cosA, sinA = math_cos(rotation), math_sin(rotation)
    local tlX, tlY = rotateXY(centerX, centerY, centerX - halfWidth, centerY + halfHeight, cosA, sinA)
    local trX, trY = rotateXY(centerX, centerY, centerX + halfWidth, centerY + halfHeight, cosA, sinA)
    local blX, blY = rotateXY(centerX, centerY, centerX - halfWidth, centerY - halfHeight, cosA, sinA)
    local brX, brY = rotateXY(centerX, centerY, centerX + halfWidth, centerY - halfHeight, cosA, sinA)

    self:Line(tlX, tlY, centerZ, trX, trY, centerZ)
    self:Line(trX, trY, centerZ, brX, brY, centerZ)
    self:Line(brX, brY, centerZ, blX, blY, centerZ)
    self:Line(blX, blY, centerZ, tlX, tlY, centerZ)
end

--- Alias matching the task's requested primitive name ("Rect").
DrawLib.Rect = DrawLib.Rectangle

--- Filled rectangle. DEFERRED fill (same Draw3DTexture reasoning); degrades
--- to the wireframe Rectangle.
function DrawLib:FilledRectangle(centerX, centerY, centerZ, halfWidth, halfHeight, rotation)
    if tryNative(self.lib, "FilledRectangle", centerX, centerY, centerZ,
        halfWidth * 2, halfHeight * 2, rotation or 0) then return end
    self:Rectangle(centerX, centerY, centerZ, halfWidth, halfHeight, rotation)
end

function DrawLib:Cylinder(centerX, centerY, baseZ, radius, height, steps)
    if tryNative(self.lib, "Cylinder", centerX, centerY, baseZ, radius, height) then return end

    steps = steps or 16
    local step = (2 * math_pi) / steps
    local prevX, prevY
    for i = 0, steps do
        local angle = i * step
        local curX, curY = centerX + (math_cos(angle) * radius), centerY + (math_sin(angle) * radius)
        if prevX then
            self:Line(prevX, prevY, baseZ, curX, curY, baseZ)
            self:Line(prevX, prevY, baseZ + height, curX, curY, baseZ + height)
        end
        self:Line(curX, curY, baseZ, curX, curY, baseZ + height)
        prevX, prevY = curX, curY
    end
end

function DrawLib:Cross(x, y, z, size)
    if tryNative(self.lib, "Cross", x, y, z, size) then return end
    size = size or 1
    self:Line(x - size, y, z, x + size, y, z)
    self:Line(x, y - size, z, x, y + size, z)
end

function DrawLib:Arrow(x, y, z, rot, size)
    if tryNative(self.lib, "Arrow", x, y, z, rot, size) then return end
    size = size or 1
    rot = rot or 0
    local tipX, tipY = x + math_cos(rot) * size, y + math_sin(rot) * size
    local wing1X, wing1Y = x + math_cos(rot + 2.6) * size * 0.5, y + math_sin(rot + 2.6) * size * 0.5
    local wing2X, wing2Y = x + math_cos(rot - 2.6) * size * 0.5, y + math_sin(rot - 2.6) * size * 0.5
    self:Line(x, y, z, tipX, tipY, z)
    self:Line(wing1X, wing1Y, z, tipX, tipY, z)
    self:Line(wing2X, wing2Y, z, tipX, tipY, z)
end

-- ---------------------------------------------------------------------------
-- Text / Texture
-- ---------------------------------------------------------------------------

function DrawLib:Text(text, font, x, y, z)
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return end
    if tryNative(self.lib, "Text", text, font, x, y, z) then return end

    local sx, sy = self:WorldToScreen(x, y, z)
    if not sx or not sy then return end

    local fs = tremove(self.texts)
    if not fs then fs = self.canvas:CreateFontString(nil, "OVERLAY") end
    fs:SetFontObject(font or "GameFontNormal")
    fs:SetText(text)
    fs:SetTextColor(self.color[1], self.color[2], self.color[3], self.color[4] or 1)
    fs:ClearAllPoints()
    fs:SetPoint("CENTER", self.relative, "CENTER", sx, sy)
    fs:Show()
    tinsert(self.texts_used, fs)
end

--- textureData: { texture = path, width =, height =, left=, right=, top=,
--- bottom=, scale=, alpha= } -- matches the source library's shape. `scale`
--- auto-computes from camera distance (width / distance-to-camera) when not
--- given, same as the source.
function DrawLib:Texture(textureData, x, y, z, alphaOverride)
    if not textureData then return end
    if tryNative(self.lib, "Texture", textureData, x, y, z, alphaOverride) then return end

    local path = textureData.texture
    local width = textureData.width
    local height = textureData.height
    if not path or not width or not height or not x or not y or not z then return end

    local scale = textureData.scale
    if not scale then
        local camX, camY, camZ = self:CameraPosition()
        if camX then
            local d = dist3(x, y, z, camX, camY, camZ)
            scale = (d > 0) and (width / d) or 1
        else
            scale = 1
        end
    end

    local sx, sy = self:WorldToScreen(x, y, z)
    if not sx or not sy then return end

    local tex = tremove(self.textures)
    if not tex then
        tex = self.canvas:CreateTexture(nil, "OVERLAY")
    end
    tex:ClearAllPoints()
    tex:SetTexture(path)
    tex:SetTexCoord(textureData.left or 0, textureData.right or 1,
        textureData.top or 0, textureData.bottom or 1)
    local w, h = width * scale, height * scale
    tex:SetSize(math_max(1, w), math_max(1, h))
    tex:SetPoint("CENTER", self.relative, "CENTER", sx, sy)
    tex:SetVertexColor(1, 1, 1, 1)
    tex:SetAlpha(textureData.alpha or alphaOverride or 1)
    tex:Show()
    tinsert(self.textures_used, tex)
end

-- ---------------------------------------------------------------------------
-- Generic point rotation (RotateX/Y/Z) -- pure math, native-first
-- ---------------------------------------------------------------------------

-- NOTE: RotateX/Y/Z do NOT use the tryNative() boolean-only helper above --
-- unlike every other primitive in this file, a rotate call's whole point is
-- its RETURN VALUE (the rotated x,y,z), which tryNative's pcall-and-discard
-- contract throws away. Each one pcalls the native method directly instead.
function DrawLib:RotateX(cx, cy, cz, px, py, pz, angle)
    if self.lib and type(self.lib.RotateX) == "function" then
        local ok, x, y, z = pcall(self.lib.RotateX, self.lib, cx, cy, cz, px, py, pz, angle)
        if ok and x then return x, y, z end
    end
    return rotateAroundX(cx, cy, cz, px, py, pz, angle)
end

function DrawLib:RotateY(cx, cy, cz, px, py, pz, angle)
    if self.lib and type(self.lib.RotateY) == "function" then
        local ok, x, y, z = pcall(self.lib.RotateY, self.lib, cx, cy, cz, px, py, pz, angle)
        if ok and x then return x, y, z end
    end
    return rotateAroundY(cx, cy, cz, px, py, pz, angle)
end

function DrawLib:RotateZ(cx, cy, cz, px, py, pz, angle)
    if self.lib and type(self.lib.RotateZ) == "function" then
        local ok, x, y, z = pcall(self.lib.RotateZ, self.lib, cx, cy, cz, px, py, pz, angle)
        if ok and x then return x, y, z end
    end
    return rotateAroundZ(cx, cy, cz, px, py, pz, angle)
end

--- Array of {x1,y1,z1,x2,y2,z2} line segments, offset by an origin and
--- optionally rotated per-axis before drawing. Ported verbatim (pure math +
--- self:Line/self:RotateX/Y/Z, no other dependency).
function DrawLib:Array(lineArray, originX, originY, originZ, rotationX, rotationY, rotationZ)
    for _, seg in ipairs(lineArray) do
        local sx, sy, sz = originX + seg[1], originY + seg[2], originZ + seg[3]
        local ex, ey, ez = originX + seg[4], originY + seg[5], originZ + seg[6]
        if rotationX then
            sx, sy, sz = self:RotateX(originX, originY, originZ, sx, sy, sz, rotationX)
            ex, ey, ez = self:RotateX(originX, originY, originZ, ex, ey, ez, rotationX)
        end
        if rotationY then
            sx, sy, sz = self:RotateY(originX, originY, originZ, sx, sy, sz, rotationY)
            ex, ey, ez = self:RotateY(originX, originY, originZ, ex, ey, ez, rotationY)
        end
        if rotationZ then
            sx, sy, sz = self:RotateZ(originX, originY, originZ, sx, sy, sz, rotationZ)
            ex, ey, ez = self:RotateZ(originX, originY, originZ, ex, ey, ez, rotationZ)
        end
        self:Line(sx, sy, sz, ex, ey, ez)
    end
end

-- ---------------------------------------------------------------------------
-- Delaunay-triangulated filled polygons (2D point set -> world triangles)
-- ---------------------------------------------------------------------------

--- Lazily loads the aalib/delaunay module. `hostRequire` is the caller's
--- `Host.Require` function (or `Host:Require`-bound closure) -- passed in
--- rather than captured globally, since this module (like the rest of aalib)
--- takes no Host/AA vararg of its own.
function DrawLib:EnableDelaunay(hostRequire)
    if self._delaunay then return true end
    if type(hostRequire) ~= "function" then return false end
    local ok, mod = pcall(hostRequire, '/scripts/autoazeroth/aavec/aalib/delaunay')
    if ok and mod then
        self._delaunay = mod
        return true
    end
    return false
end

--- Draw a filled polygon from a flat set of 2D world points at a common
--- world Z. Requires EnableDelaunay to have been called once. Fill rendering
--- itself DEFERS to a wireframe triangle outline when no native filled-
--- triangle primitive exists on the active adapter (see the DEFERRED
--- PRIMITIVES banner) -- the triangulation math is fully ported and correct;
--- only the pixel-fill step is a wireframe degrade without native support.
function DrawLib:FilledPolygon(points2D, z)
    if not self._delaunay or not points2D or #points2D < 3 then return end
    local Point = self._delaunay.Point
    local dpts = {}
    for i, p in ipairs(points2D) do
        dpts[i] = Point(p.x, p.y)
    end
    local ok, tris = pcall(self._delaunay.triangulate, dpts)
    if not ok or not tris then return end
    for _, tri in ipairs(tris) do
        -- No confirmed native "filled 3D triangle" primitive on either
        -- adapter (see report) -- wireframe outline per triangle.
        self:Line(tri.p1.x, tri.p1.y, z, tri.p2.x, tri.p2.y, z)
        self:Line(tri.p2.x, tri.p2.y, z, tri.p3.x, tri.p3.y, z)
        self:Line(tri.p3.x, tri.p3.y, z, tri.p1.x, tri.p1.y, z)
    end
end

-- ---------------------------------------------------------------------------
-- Canvas lifecycle
-- ---------------------------------------------------------------------------

--- Recycle every pooled object this context owns, AND clear the native lib's
--- own canvas if one is wired -- both must be cleared each frame or stale
--- shapes from the previous frame accumulate (matches the existing
--- Shapes.clear() convention every real aavec consumer already follows).
function DrawLib:ClearCanvas()
    for i = #self.lines_used, 1, -1 do
        self.lines_used[i]:Hide()
        tinsert(self.lines, tremove(self.lines_used))
    end
    for i = #self.texts_used, 1, -1 do
        self.texts_used[i]:Hide()
        tinsert(self.texts, tremove(self.texts_used))
    end
    for i = #self.textures_used, 1, -1 do
        self.textures_used[i]:Hide()
        self.textures_used[i]:SetTexture(nil)
        tinsert(self.textures, tremove(self.textures_used))
    end
    if self.lib and type(self.lib.ClearCanvas) == "function" then
        pcall(self.lib.ClearCanvas, self.lib)
    end
end

--[[
    ---------------------------------------------------------------------
    DEFERRED PRIMITIVES -- not ported this pass, see the top-of-file banner
    and the task report for the full reasoning. Summary:

      Object(model, offsetX, offsetY, offsetZ, scale, useBaseColor)
      RotateObject(model, pitch, yaw, roll)
      LaplacianSmoothing(model, iterations)
      Draw3DTexture(...) / Triangle2D(...) / Triangle(...) / TriangleAbsolut(...)

    Why: the source library's mesh renderer draws an arbitrary OBJ-style
    {v=vertices, f=faces, materials=} model by triangulating each face,
    sorting triangles back-to-front by camera distance, and painting each
    triangle via a hand-rolled projective texture-mapping trick
    (Draw3DTexture, ~230 lines of dense homography math) that maps a
    single stretched/rotated "triangle.blp" texture onto 3 arbitrary screen
    points. That trick is tightly coupled to the source library's own
    TOPLEFT-anchored, normalized-scale canvas convention (see the top-of-
    file banner, departure #1) -- porting it correctly means re-deriving
    the whole determinant/ellipse-fit computation against OUR CENTER-
    relative, non-normalized convention, which is a large, error-prone,
    single-purpose undertaking.

    ROI check: neither documented adapter (NilName's LibDraw method surface
    is unconfirmed beyond Line/Circle/Text/Triangle/SetColor/SetWidth/
    ClearCanvas; Daemonic's documented Draw class per MD/03-api/unlocker-apis.md has
    NO Object/mesh method at all) exposes an equivalent native primitive
    either, so there is no cheap native-first path here the way there was
    for FilledCircle/Arc/Rectangle/Cylinder above. And none of the 13
    consumer overlays listed in MD/06-srcengine/srcengine-port-plan.md section 5 (targets,
    gui, collapsing-void, aoe, bg-enemies, bursting, port, defensives,
    bg-powerups, status, cast-circles, melee, range) actually call Object()
    either -- it is unused by every real consumer in the source dump.

    If a future overlay genuinely needs in-world mesh rendering, port this
    as its own follow-up change with its own review pass, not bundled into
    the projection/primitives/clipping delivery this file is scoped to.
    ---------------------------------------------------------------------
]]

return DrawLib
