-- aa/ui/vector_draw.lua
-- AA.VectorDraw -- world-space VECTOR drawing for navigation overlays.
--
-- === WHY THIS EXISTS ALONGSIDE AA.WorldDraw ==============================
--
-- AA.WorldDraw draws ground circles as two stacked TEXTURES (a filled disc and
-- an outline ring, both from the engine's downloaded asset pack). That is the right
-- primitive for an object/NPC marker -- a flat billboarded blob that reads at a
-- glance -- and it stays there. It is the WRONG primitive for navigation: a
-- route is a chain of world-space segments, and a texture disc cannot express
-- one. OWNER DIRECTIVE 2026-08-04: "for all navigation draws, can we use aavec
-- / the drawing tool the engine uses ... rather than using textures. textures should
-- stay for NPC's and stuff, not navigation drawings."
--
-- === WHAT BACKS IT =======================================================
--
-- aa/vec/drawlib.lua tries each primitive on Host.Utils.Draw first. When a
-- native method is missing it uses its Lua projection for that shape.
-- Circles consist of 24 line segments.
--
-- === WHY NOT AA.Engine.Draw ==================================================
--
-- Two independent reasons, both measured:
--
--   1. drawings.lua:1897 -- the shared draw context's Sync callback returns
--      early unless `AA._session_valid and AA._routine_loaded`. That gate
--      wraps ONLY the `AA.DrawCallbacks` loop, so anything registered via
--      AA.Engine.Draw() is invisible whenever no rotation is running. A nav overlay
--      must draw with the bot idle.
--   2. drawings.lua:38 -- `local DrawLib = {...}`. Their DrawLib is a file-local
--      and is never exported, so a second, ungated instance cannot be built from
--      it either. aavec's port exists precisely to close that hole.
--
-- Our DrawLib instance has no dispatcher of its own to be gated by: it is a
-- plain canvas plus object pools, driven by the OnUpdate below. It always draws.
--
-- === RETAINED LAYERS, IMMEDIATE REPLAY ===================================
--
-- DrawLib's pools are per-instance and ClearCanvas() wipes ALL of them, so
-- consumers cannot each own a slice and clear it independently the way
-- WorldDraw's named pools allow. Rather than force every call site onto a
-- painter-callback model, layers are RETAINED: a consumer records shapes into
-- its named layer at whatever rate it likes, and this module replays every
-- layer, every frame, onto the one canvas. The public method names and argument
-- order are deliberately WorldDraw's, so a call site migrates by swapping the
-- object and nothing else.
local Host, AA = ...

local VectorDraw = {
    _lib     = nil,
    _layers  = {},    -- [name] = { n = <live count>, [1..] = cmd table (pooled) }
    _order   = {},    -- insertion order, so layer paint order is stable
    _ticker  = nil,
    _native  = nil,   -- true/false once probed; nil = not probed yet
}

local UnwrapNum = AA.UnwrapNum

-- Coordinates arrive from ObjectPosition and friends, which under
-- ForceTaint_Strong can hand back Secret Values. DrawLib's own isFiniteNumber
-- does `value == value` and `value ~= math.huge` -- ARITHMETIC COMPARISONS,
-- which throw on a secret -- and it is not pcall-guarded internally. Launder at
-- this boundary so nothing unwrapped ever reaches it. A secret that will not
-- launder becomes nil, and a nil coordinate makes the shape drop out silently,
-- which is the correct failure for an overlay.
local function num(v, fallback)
    local n = UnwrapNum(v)
    if n == nil then return fallback end
    return n
end

-- === BACKEND =============================================================

-- The engine's native draw instance, when the host exposes one. Probed ONCE and
-- cached including the negative result: Host.Utils.Draw is absent on some hosts
-- and re-testing it every frame would be pure waste. Passing nil is fully
-- supported -- DrawLib then serves every primitive from its own pure-Lua path.
local function nativeInstance()
    local ok, inst = pcall(function()
        local U = Host and Host.Utils
        local D = U and U.Draw
        if D and D.New then return D:New() end
        return nil
    end)
    if ok then return inst end
    return nil
end

function VectorDraw:Lib()
    if self._lib then return self._lib end
    local DrawLib = AA.DrawLib
    if not DrawLib or not DrawLib.New then return nil end

    local native = nativeInstance()
    self._native = native and true or false

    -- Parented to WorldFrame, not UIParent: the overlay belongs behind the UI,
    -- and WorldFrame is also the frame DrawLib's projection math is calibrated
    -- against (see its WorldToScreen notes).
    local ok, lib = pcall(DrawLib.New, native, WorldFrame)
    if not ok or not lib then
        if AA.Log then
            AA.Log:Error("VectorDraw", "DrawLib.New failed: %s", tostring(lib))
        end
        return nil
    end
    self._lib = lib

    if AA.Log then
        AA.Log:Debug("VectorDraw", "Backend ready (native=%s).", tostring(self._native))
    end
    return lib
end

-- Truthy only when there is something real to draw into. Consumers gate their
-- whole ESP/route tick on this, so it must never report ready on a nil lib.
function VectorDraw:Available()
    return self:Lib() ~= nil
end

-- True when the engine's native draw is doing the per-shape work, false when our own
-- pure-Lua fallback is. Diagnostic only -- both paths render.
function VectorDraw:UsingNative()
    self:Lib()
    return self._native == true
end

-- === LAYERS ==============================================================

local function layerOf(self, name)
    local layer = self._layers[name]
    if not layer then
        layer = { n = 0 }
        self._layers[name] = layer
        self._order[#self._order + 1] = name
    end
    return layer
end

-- Command tables are POOLED, never discarded: a layer keeps its array and only
-- moves `n`. Slots above `n` hold last frame's values and are simply not
-- replayed. Overlays redraw every tick, so allocating a fresh table per shape
-- per tick would churn the collector for no benefit.
local function push(self, name, kind, a, b, c, d, e, f, g, h, i, j, k)
    local layer = layerOf(self, name)
    local at = layer.n + 1
    local cmd = layer[at]
    if not cmd then
        cmd = {}
        layer[at] = cmd
    end
    cmd.kind = kind
    cmd[1], cmd[2], cmd[3], cmd[4] = a, b, c, d
    cmd[5], cmd[6], cmd[7], cmd[8] = e, f, g, h
    cmd[9], cmd[10], cmd[11] = i, j, k
    layer.n = at
    self:Start()
end

-- Drop everything in a layer. Cheap: resets the live count, keeps the pool.
function VectorDraw:Clear(name)
    local layer = self._layers[name]
    if layer then layer.n = 0 end
end

-- Begin/Finish mirror AA.WorldDraw's names so call sites port unchanged. Begin
-- opens a fresh recording of the layer; Finish is a no-op marker kept for
-- symmetry -- shapes are live the moment they are pushed, because the replay
-- reads `n` rather than a committed flag.
function VectorDraw:Begin(name)
    self:Clear(name)
end

function VectorDraw:Finish(_name)
end

-- === SHAPES ==============================================================
--
-- Signatures match AA.WorldDraw's, colours as 0..1 floats. Circle takes both a
-- fill alpha and a ring alpha for call-site compatibility; there is no filled
-- primitive here (drawlib's FilledCircle degrades to the wireframe by design),
-- so the two are merged -- the stronger of the pair wins, which keeps a caller
-- that only set fillAlpha from drawing an invisible ring.

function VectorDraw:Circle(name, x, y, z, radius, r, g, b, fillAlpha, ringAlpha)
    x, y, z = num(x), num(y), num(z)
    if not (x and y and z) then return end
    local fa, ra = num(fillAlpha, 0.35), num(ringAlpha, 0.8)
    local alpha = (fa > ra) and fa or ra
    push(self, name, "circle", x, y, z, num(radius, 1.0),
         num(r, 1), num(g, 1), num(b, 1), alpha)
end

function VectorDraw:Line(name, x1, y1, z1, x2, y2, z2, r, g, b, alpha, thickness)
    x1, y1, z1 = num(x1), num(y1), num(z1)
    x2, y2, z2 = num(x2), num(y2), num(z2)
    if not (x1 and y1 and z1 and x2 and y2 and z2) then return end
    push(self, name, "line", x1, y1, z1, x2, y2, z2,
         num(r, 1), num(g, 1), num(b, 1), num(alpha, 0.8), num(thickness, 2))
end

-- World-space text. AA.WorldDraw has no text primitive at all and documents its
-- Nav.Draw.text as a deliberate no-op for that reason; drawlib DOES have one, so
-- node labels are real here rather than silently dropped.
function VectorDraw:Text(name, text, x, y, z, r, g, b, alpha, font)
    x, y, z = num(x), num(y), num(z)
    if not (x and y and z) or text == nil then return end
    push(self, name, "text", x, y, z, tostring(text),
         num(r, 1), num(g, 1), num(b, 1), num(alpha, 1),
         font or "GameFontNormalSmall")
end

-- World-space icon. This is the ONE texture primitive here, and it is not a
-- contradiction of "navigation draws vectors": an icon IS a bitmap, there is no
-- vector form of it, and the directive was about route GEOMETRY -- circles and
-- lines -- not about labels. `icon` is a texture fileID (what
-- C_Item.GetItemIconByID returns) or a texture path.
--
-- `size` is fed to drawlib as both width and height, and drawlib scales by
-- width/distance, so the on-screen pixel size works out as size^2/distance --
-- i.e. it shrinks with range like every other world shape rather than staying a
-- fixed-size sticker.
function VectorDraw:Icon(name, icon, x, y, z, size, alpha)
    x, y, z = num(x), num(y), num(z)
    if not (x and y and z) or icon == nil then return end
    push(self, name, "icon", x, y, z, icon, num(size, 32), num(alpha, 1))
end

-- === REPLAY ==============================================================

local function replay(lib, cmd)
    local kind = cmd.kind
    if kind == "circle" then
        lib:SetColorRaw(cmd[5], cmd[6], cmd[7], cmd[8])
        lib:SetWidth(2)
        lib:Circle(cmd[1], cmd[2], cmd[3], cmd[4])
    elseif kind == "line" then
        lib:SetColorRaw(cmd[7], cmd[8], cmd[9], cmd[10])
        lib:SetWidth(cmd[11])
        lib:Line(cmd[1], cmd[2], cmd[3], cmd[4], cmd[5], cmd[6])
    elseif kind == "text" then
        lib:SetColorRaw(cmd[5], cmd[6], cmd[7], cmd[8])
        lib:Text(cmd[4], cmd[9], cmd[1], cmd[2], cmd[3])
    elseif kind == "icon" then
        -- The descriptor table is rebuilt per replay rather than cached on the
        -- command: drawlib mutates nothing on it, but it also reads `scale`,
        -- `alpha` and the TexCoord fields, and a shared table would leak one
        -- caller's overrides into the next.
        lib:Texture({ texture = cmd[4], width = cmd[5], height = cmd[5] },
            cmd[1], cmd[2], cmd[3], cmd[6])
    end
end

-- One frame: wipe the canvas, then replay every layer. ClearCanvas is
-- unconditional -- skipping it on an empty frame would leave the previous
-- frame's geometry frozen on screen, which is exactly the stale-draw bug the
-- flight overlay had to guard against by hand.
function VectorDraw:Paint()
    local lib = self:Lib()
    if not lib then return end

    pcall(lib.ClearCanvas, lib)

    for oi = 1, #self._order do
        local layer = self._layers[self._order[oi]]
        if layer and layer.n > 0 then
            for ci = 1, layer.n do
                -- Per-SHAPE pcall, not per-layer: one bad coordinate that slips
                -- past the launder must cost that shape only, not the rest of
                -- the route behind it.
                pcall(replay, lib, layer[ci])
            end
        end
    end
end

-- The ticker starts on first use and stays up. Painting an empty canvas costs a
-- ClearCanvas over empty pools, so there is nothing to gain by tearing it down
-- and re-arming it every time an overlay toggles off.
function VectorDraw:Start()
    if self._ticker then return end
    if not self:Available() then return end
    local C_Timer = C_Timer
    if not (C_Timer and C_Timer.NewTicker) then return end
    local ok, ticker = pcall(C_Timer.NewTicker, 0, function()
        VectorDraw:Paint()
    end)
    if ok then self._ticker = ticker end
end

function VectorDraw:Stop()
    if self._ticker then
        pcall(function() self._ticker:Cancel() end)
        self._ticker = nil
    end
    if self._lib then pcall(self._lib.ClearCanvas, self._lib) end
end

AA.VectorDraw = VectorDraw

return VectorDraw
