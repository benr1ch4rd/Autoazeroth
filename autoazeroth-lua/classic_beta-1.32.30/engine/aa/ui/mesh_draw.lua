local Host, AA = ...

local MeshDraw = {
    BUDGET_MS    = 2.0,     -- of one frame; config draw.mesh_budget_ms
    NEAR_YD      = 20,      -- inside this an object is redrawn every frame
    MAX_DISTANCE = 100,     -- default cull distance; per object: opts.maxDistance
    _shapes  = {},
    _objects = {},
    _stats   = { ms = 0, objects = 0, drawn = 0, skipped = 0, culled = 0, still = 0, held = 0, unseen = 0,
                 faces = 0, lines = 0, projections = 0 },
    CALM_HALF = true,
    LOS = true,
    ENABLED = true,
    LOD = true,
    LOS_INTERVAL = 0.2,
    RAW_PROJECTION = true,  
    _frameNo = 0,
    _turn    = 0,
}

local cos, sin, sqrt, pi = math.cos, math.sin, math.sqrt, math.pi
local TWO_PI = pi * 2

local function num(v)
    local U = AA.UnwrapNum
    if not U then return type(v) == "number" and v or nil end
    local n = U(v)
    return type(n) == "number" and n or nil
end

local function clock()
    local f = debugprofilestop
    return f and f() or 0
end

local function compile(data)
    local shape = { verts = {}, faces = {}, wire = data.wire, defaults = data.defaults or {} }
    local verts, faces = shape.verts, shape.faces
    local cx, cy, cz, n = 0, 0, 0, #data.verts
    local lo, hi = math.huge, -math.huge
    for i = 1, n do
        local v = data.verts[i]
        verts[i] = { v[1], v[2], v[3] }
        cx, cy, cz = cx + v[1], cy + v[2], cz + v[3]
        if v[3] < lo then lo = v[3] end
        if v[3] > hi then hi = v[3] end
    end
    if n == 0 then return nil end
    cx, cy, cz = cx / n, cy / n, cz / n
    shape.cx, shape.cy, shape.cz = cx, cy, cz
    -- For culling: the furthest corner from the middle.
    local radius = 0
    for i = 1, n do
        local v = verts[i]
        local d = sqrt((v[1] - cx) ^ 2 + (v[2] - cy) ^ 2 + (v[3] - cz) ^ 2)
        if d > radius then radius = d end
    end
    shape.radius = radius

    local groups = {}
    for fi, src in ipairs(data.faces or {}) do
        local f = { src[1], src[2], src[3], src[4] or src[3], g = (not src.decal) and src.g or nil,
                    col = src.col, decal = src.decal and true or nil }
        faces[fi] = f
        -- Newell's method: a normal for any polygon, repeated corners and all.
        local nx, ny, nz, mx, my, mz = 0, 0, 0, 0, 0, 0
        for i = 1, 4 do
            local p, q = verts[f[i]], verts[f[(i % 4) + 1]]
            nx = nx + (p[2] - q[2]) * (p[3] + q[3])
            ny = ny + (p[3] - q[3]) * (p[1] + q[1])
            nz = nz + (p[1] - q[1]) * (p[2] + q[2])
            mx, my, mz = mx + p[1], my + p[2], mz + p[3]
        end
        local len = sqrt(nx * nx + ny * ny + nz * nz)
        if len < 1e-9 then len = 1 end
        nx, ny, nz = nx / len, ny / len, nz / len
        mx, my, mz = mx / 4, my / 4, mz / 4
        local ox, oy, oz = mx - cx, my - cy, mz - cz
        if src.out then ox, oy, oz = src.out[1], src.out[2], src.out[3] end
        if nx * ox + ny * oy + nz * oz < 0 then nx, ny, nz = -nx, -ny, -nz end
        f.nx, f.ny, f.nz, f.mx, f.my, f.mz, f.k = nx, ny, nz, mx, my, mz, src.k
        if f.decal then f.k = nil end
        if f.g then
            local acc = groups[f.g]
            if not acc then acc = {}; groups[f.g] = acc end
            for i = 1, 4 do
                local a = acc[f[i]]
                if not a then a = { 0, 0, 0 }; acc[f[i]] = a end
                a[1], a[2], a[3] = a[1] + nx, a[2] + ny, a[3] + nz
            end
        end
    end

    local function cornerNormal(f, vi)
        local a = f.g and groups[f.g][vi]
        if not a then return f.nx, f.ny, f.nz end
        local len = sqrt(a[1] * a[1] + a[2] * a[2] + a[3] * a[3])
        if len < 1e-9 then return f.nx, f.ny, f.nz end
        return a[1] / len, a[2] / len, a[3] / len
    end
    for _, f in ipairs(faces) do
        f.lx, f.ly, f.lz = cornerNormal(f, f[1])
        f.rx, f.ry, f.rz = cornerNormal(f, f[4])
    end

    local anyK = false
    for _, f in ipairs(faces) do if f.k then anyK = true break end end
    if anyK then
        local vk = {}
        for pass = 1, 2 do
            local sum, cnt = {}, {}
            for _, f in ipairs(faces) do
                if not f.decal then
                    local k = f.k or 1
                    if pass == 2 then k = (vk[f[1]] + vk[f[2]] + vk[f[3]] + vk[f[4]]) / 4 end
                    for c = 1, 4 do
                        local v = f[c]
                        sum[v], cnt[v] = (sum[v] or 0) + k, (cnt[v] or 0) + 1
                    end
                end
            end
            for v, total in pairs(sum) do vk[v] = total / cnt[v] end
        end
        for _, f in ipairs(faces) do
            if not f.decal then
                f.kl = (vk[f[1]] + vk[f[2]]) / 2
                f.kr = (vk[f[4]] + vk[f[3]]) / 2
            end
        end
    end

    local edges, byKey = {}, {}
    for fi, f in ipairs(faces) do
        for i = 1, 4 do
            local a, b = f[i], f[(i % 4) + 1]
            if a ~= b and not f.decal then
                local l, h = a < b and a or b, a < b and b or a
                local key = l * 100000 + h
                local e = byKey[key]
                if not e then
                    e = { l, h, fi }
                    byKey[key] = e
                    edges[#edges + 1] = e
                elseif not e[4] and e[3] ~= fi then
                    e[4] = fi
                    local o = faces[e[3]]
                    e.crease = (o.g ~= f.g or f.g == nil)
                        and (o.nx * f.nx + o.ny * f.ny + o.nz * f.nz) < 0.95
                end
            end
        end
    end
    shape.edges = edges
    shape.faceCount, shape.vertCount = #faces, n

    if type(data.lods) == "table" and not data._isLod then
        local lods = {}
        for _, l in ipairs(data.lods) do
            if type(l) == "table" and type(l.distance) == "number" and type(l.verts) == "table" then
                local sub = compile({ verts = l.verts, faces = l.faces, wire = l.wire, _isLod = true })
                if sub then
                    sub.distance = l.distance
                    lods[#lods + 1] = sub
                end
            end
        end
        table.sort(lods, function(a, b) return a.distance < b.distance end)
        if #lods > 0 then shape.lods = lods end
    end
    return shape
end
MeshDraw._compile = compile

function MeshDraw:Define(name, data)
    if type(name) ~= "string" or type(data) ~= "table" or type(data.verts) ~= "table" then
        return false
    end
    local ok, shape = pcall(compile, data)
    if not ok or not shape then
        if AA.Log then AA.Log:Warn("MeshDraw", "shape %q did not compile: %s", name, tostring(shape)) end
        return false
    end
    shape.name = name
    self._shapes[name] = shape
    return true
end

function MeshDraw:Shapes()
    local out = {}
    for name in pairs(self._shapes) do out[#out + 1] = name end
    table.sort(out)
    return out
end

local CW, CH = 1, 1
local GRADIENT, LINE_TEX, DISC_TEX, RING_TEX    -- resolved on first use, see caps()

function MeshDraw:Canvas()
    if not self._canvas then
        local c = CreateFrame("Frame", nil, WorldFrame)
        c:SetAllPoints(WorldFrame)
        -- The strata is the ADAPTER's to say (Host.caps.drawStrata): a route ribbon on a BACKGROUND canvas
        -- was built, shown and never visible on one unlocker (measured 2026-11-19, WoW Forever), while MEDIUM,
        -- where WorldDraw's canvas sits, draws it. Shared code asks for a capability, never for an unlocker.
        local caps = AA.Host and AA.Host.caps
        c:SetFrameStrata(caps and caps.drawStrata or "BACKGROUND")
        self._canvas = c
    end
    return self._canvas
end

local capsKnown = false
local function caps(self)
    if capsKnown then return end
    capsKnown = true
    local canvas = self:Canvas()
    local probe = canvas:CreateTexture(nil, "ARTWORK")
    probe:SetColorTexture(1, 1, 1, 0)
    GRADIENT = CreateColor ~= nil and probe.SetGradient ~= nil and pcall(function()
        probe:SetGradient("HORIZONTAL", CreateColor(1, 1, 1, 0), CreateColor(1, 1, 1, 0))
    end) or false
    MeshDraw.VERTEX_OFFSET = probe.SetVertexOffset ~= nil
    probe:Hide()
    pcall(function()
        local WD = AA.WorldDraw
        if WD and WD.LineTextureAvailable and WD:LineTextureAvailable() then
            LINE_TEX = WD.LINE_TEXTURE
        end
        if WD and WD.TexturesAvailable and WD:TexturesAvailable() then
            DISC_TEX, RING_TEX = WD.DISC_TEXTURE, WD.RING_TEXTURE
        end
    end)
    MeshDraw.GRADIENT, MeshDraw.LINE_TEXTURE = GRADIENT, LINE_TEX
    MeshDraw.DISC_TEXTURE, MeshDraw.RING_TEXTURE = DISC_TEX, RING_TEX
end

local function unsnap(region)
    if region.SetSnapToPixelGrid then region:SetSnapToPixelGrid(false) end
    if region.SetTexelSnappingBias then region:SetTexelSnappingBias(0) end
end

local stats = MeshDraw._stats
local sightBlocked

local RAW = true
local function project(x, y, z)
    stats.projections = stats.projections + 1
    local sx, sy, vis = AA.Host.WorldToScreen(x, y, z)
    if not RAW and AA.Unwrap then vis = AA.Unwrap(vis) end
    if vis ~= true then return nil end
    if sx ~= sx or sy ~= sy then return nil end
    if not (sx > -8 and sx < 9 and sy > -8 and sy < 9) then return nil end
    return sx * CW, -(sy * CH)
end

local occS, occFrame = 1, -1
local function occlusion()
    local O = AA.DrawOcclusion
    if not O then return nil end
    local ok, on = pcall(O.Active, O)
    if not (ok and on == true) then return nil end
    if occFrame ~= MeshDraw._frameNo then
        occFrame = MeshDraw._frameNo
        local gs = WorldFrame and WorldFrame.GetScale
        local s = gs and gs(WorldFrame) or 1
        occS = (type(s) == "number" and s > 0) and s or 1
    end
    return O
end
-- behind a character? (never a ray)
local function occCut(O, x, y, z, sx, sy)
    local ok, cut = pcall(O.CutOut, O, x, y, z, sx * occS, sy * occS)
    return ok and cut == true
end
-- behind a character, or (in "full") behind the world?
local function occHidden(O, x, y, z, sx, sy)
    local ok, shown = pcall(O.PointVisible, O, x, y, z, sx * occS, sy * occS)
    return ok and shown == false
end
-- is a character anywhere near this part of the screen?
local function occNear(O, sx, sy, pad)
    local ok, near = pcall(O.Near, O, sx * occS, sy * occS, pad * occS)
    return ok and near == true
end
-- "full" only: is the world in front of this point?
local function occBlocked(O, x, y, z)
    local ok, blocked = pcall(O.Blocked, O, x, y, z)
    return ok and blocked == true
end
-- the visible pieces of a segment (nil = all of it), as screen fractions
local function occSpans(O, x1, y1, z1, x2, y2, z2, ax, ay, bx, by)
    local ok, sp = pcall(O.Segment, O, x1, y1, z1, x2, y2, z2,
        ax * occS, ay * occS, bx * occS, by * occS)
    if ok then return sp end
    return nil
end

local function occNextLook(t)
    local O = AA.DrawOcclusion
    if not O then return nil end
    local ok, pending = pcall(O.Pending, O)
    if ok and pending == true then return t end
    return t + 0.5
end

local function quad(o, ax, ay, bx, by, cx, cy, dx, dy, r1, g1, b1, r2, g2, b2, a, flat)
    local i = o._q + 1
    o._q = i
    local t = o._quads[i]
    if not t then
        t = o._frame:CreateTexture(nil, "ARTWORK")
        t:SetAllPoints(MeshDraw._canvas)
        t:SetColorTexture(1, 1, 1, 1)
        unsnap(t)
        if GRADIENT then t.c1, t.c2 = CreateColor(1, 1, 1, 1), CreateColor(1, 1, 1, 1) end
        o._quads[i] = t
    end
    -- Corners of the un-dragged texture: UL (0,0)  LL (0,-H)  UR (W,0)  LR (W,-H).
    t:SetVertexOffset(1, ax, ay)
    t:SetVertexOffset(2, bx, by + CH)
    t:SetVertexOffset(4, cx - CW, cy + CH)
    t:SetVertexOffset(3, dx - CW, dy)
    -- A texture that has EVER carried a gradient keeps being given one: it is
    -- not established that a plain colour call clears it, and a face showing
    -- the last face's gradient is worse than three calls.
    if GRADIENT and (t.grad or not flat) then
        t.grad = true
        t.c1:SetRGBA(r1, g1, b1, a)
        t.c2:SetRGBA(r2, g2, b2, a)
        t:SetGradient("HORIZONTAL", t.c1, t.c2)
    else
        t:SetVertexColor((r1 + r2) / 2, (g1 + g2) / 2, (b1 + b2) / 2, a)
    end
    if not t.shown then t.shown = true; t:Show() end
    stats.faces = stats.faces + 1
end

local function line(o, x1, y1, x2, y2, r, g, b, a, thick, add)
    local i = o._l + 1
    o._l = i
    local l = o._lines[i]
    if not l then
        l = o._frame:CreateLine(nil, "OVERLAY")
        if LINE_TEX then l:SetTexture(LINE_TEX) else l:SetColorTexture(1, 1, 1, 1) end
        unsnap(l)
        o._lines[i] = l
    end
    l:SetVertexColor(r, g, b, a)
    -- Only state that changed: every setter is a call into the client.
    add = add and true or false
    if l.add ~= add then l.add = add; l:SetBlendMode(add and "ADD" or "BLEND") end
    if l.thick ~= thick then l.thick = thick; l:SetThickness(thick) end
    l:SetStartPoint("TOPLEFT", MeshDraw._canvas, x1, y1)
    l:SetEndPoint("TOPLEFT", MeshDraw._canvas, x2, y2)
    if not l.shown then l.shown = true; l:Show() end
    stats.lines = stats.lines + 1
end

local function hideSurplus(o)
    for i = o._q + 1, #o._quads do
        local t = o._quads[i]
        if not t.shown then break end
        t.shown = false; t:Hide()
    end
    for i = o._l + 1, #o._lines do
        local l = o._lines[i]
        if not l.shown then break end
        l.shown = false; l:Hide()
    end
end

local function hideObject(o)
    if o._visible then
        o._visible = false
        o._frame:Hide()
    end
end

-- === LIGHT ===============================================================
local LX, LY, LZ = 0.42, 0.32, 0.85
do
    local l = sqrt(LX * LX + LY * LY + LZ * LZ)
    LX, LY, LZ = LX / l, LY / l, LZ / l
end

local function shade(nx, ny, nz)
    local lit = nx * LX + ny * LY + nz * LZ
    if lit < 0 then lit = lit * 0.25 end
    local k = 0.5 + 0.5 * lit
    if lit > 0.82 then k = k + (lit - 0.82) * 1.6 end
    return k
end

-- === DRAWING ONE OBJECT ==================================================
local depth, marks, fresh = {}, {}, {}
MeshDraw._depth = depth

local function drawObject(o, m, wx, wy, wz, camX, camY, camZ)
    local c, s = cos(o.yaw), sin(o.yaw)
    local scale = o.scale
    local px, py = o._px, o._py
    local verts = m.verts
    for i = 1, #verts do
        local v = verts[i]
        local sx, sy = project(wx + (v[1] * c - v[2] * s) * scale,
                               wy + (v[1] * s + v[2] * c) * scale,
                               wz + v[3] * scale)
        if not sx then return false end
        px[i], py[i] = sx, sy
    end

    local occO, occCz = nil, wz + (o.shape and o.shape.cz or 0) * scale
    do
        local O = occlusion()
        if O then
            if occBlocked(O, wx, wy, occCz) then return false end
            if o._c1x then
                local d = sqrt(o._dist or 1)
                if d < 1 then d = 1 end
                local reach = (o.shape and o.shape.radius or 1) * scale * CH * 1.2 / d
                if occNear(O, o._c1x, o._c1y, reach) then occO = O end
            end
        end
    end
    o._q, o._l = 0, 0

    local faces, front = m.faces, o._front
    local order, seen = o._order, o._seen
    if o._orderFor ~= m then
        o._orderFor, o._orderN = m, 0
        for k in pairs(seen) do seen[k] = nil end
    end
    local stamp = (o._stamp or 0) + 1
    o._stamp = stamp
    local last = stamp - 1
    local nMarks, nFresh = 0, 0
    for fi = 1, #faces do
        local f = faces[fi]
        local nx = f.nx * c - f.ny * s
        local ny = f.nx * s + f.ny * c
        local vx = camX - (wx + (f.mx * c - f.my * s) * scale)
        local vy = camY - (wy + (f.mx * s + f.my * c) * scale)
        local vz = camZ - (wz + f.mz * scale)
        if nx * vx + ny * vy + f.nz * vz > 0 then
            front[fi] = true
            if f.decal then
                nMarks = nMarks + 1
                marks[nMarks] = fi
            else
                depth[fi] = vx * vx + vy * vy + vz * vz
                if seen[fi] ~= last then
                    nFresh = nFresh + 1
                    fresh[nFresh] = fi
                end
                seen[fi] = stamp
            end
        else
            front[fi] = false
        end
    end
    -- Those still toward us, in the order they were in; then the newcomers;
    -- then put right what has drifted. Far to near.
    local n = 0
    for i = 1, o._orderN do
        local fi = order[i]
        if seen[fi] == stamp then n = n + 1; order[n] = fi end
    end
    for i = 1, nFresh do n = n + 1; order[n] = fresh[i] end
    o._orderN = n
    for i = 2, n do
        local v = order[i]
        local d = depth[v]
        local j = i - 1
        while j >= 1 and depth[order[j]] < d do
            order[j + 1] = order[j]
            j = j - 1
        end
        order[j + 1] = v
    end

    local r, g, b, alpha = o.r, o.g, o.b, o.alpha
    -- Ordinary faces far to near, then the markings on top of them.
    for i = 1, n + nMarks do
        local f = faces[i <= n and order[i] or marks[i - n]]
        local k1 = shade(f.lx * c - f.ly * s, f.lx * s + f.ly * c, f.lz) * (f.kl or 1)
        local k2 = shade(f.rx * c - f.ry * s, f.rx * s + f.ry * c, f.rz) * (f.kr or 1)
        local fa, fb, fc, fd = f[1], f[2], f[3], f[4]
        local cr, cg, cb = r, g, b
        if f.col then cr, cg, cb = f.col[1], f.col[2], f.col[3] end
        -- DrawOcclusion hook (2026-10-13): a face whose centre is behind a character is not drawn
        if not (occO and occCut(occO,
                wx + (f.mx * c - f.my * s) * scale, wy + (f.mx * s + f.my * c) * scale, wz + f.mz * scale,
                (px[fa] + px[fb] + px[fc] + px[fd]) * 0.25, (py[fa] + py[fb] + py[fc] + py[fd]) * 0.25)) then
        quad(o, px[fa], py[fa], px[fb], py[fb], px[fc], py[fc], px[fd], py[fd],
             cr * k1, cg * k1, cb * k1, cr * k2, cg * k2, cb * k2, alpha, k1 == k2)
        end
    end
    o._marksDrawn = nMarks

    local er, eg, eb, ea, thick = o.er, o.eg, o.eb, o.ea, o.thick
    if m.wire and o.wire ~= false then
        -- A wide faint additive pass for glow, then the line itself.
        for i = 1, #m.wire do
            local e = m.wire[i]
            local x1, y1, x2, y2 = px[e[1]], py[e[1]], px[e[2]], py[e[2]]
            -- DrawOcclusion hook (2026-10-13): an edge whose middle is behind a character is not drawn
            if not (occO and occCut(occO, wx, wy, occCz, (x1 + x2) * 0.5, (y1 + y2) * 0.5)) then
            if o.glow then line(o, x1, y1, x2, y2, er, eg, eb, ea * 0.28, thick * 3.2, true) end
            line(o, x1, y1, x2, y2, er, eg, eb, ea, thick, false)
            end
        end
    elseif o.outline then
        -- The silhouette -- every edge between a face we see and one we do
        -- not -- over the hard edge of the fill; and real corners, faintly.
        local edges = m.edges
        for i = 1, #edges do
            local e = edges[i]
            -- An edge with ONE face (an open shape's rim, a panel of the box)
            -- counts its missing neighbour as unseen: `nil` there made a
            -- back-facing panel's edges "differ" and drew them through the shape.
            local f1, f2 = front[e[3]], (e[4] and front[e[4]]) or false
            -- DrawOcclusion hook (2026-10-13): the same for a silhouette or crease edge
            if occO and (f1 ~= f2 or (f1 and e.crease)) and occCut(occO, wx, wy, occCz,
                    (px[e[1]] + px[e[2]]) * 0.5, (py[e[1]] + py[e[2]]) * 0.5) then
                f1, f2 = false, false
            end
            if f1 ~= f2 then
                line(o, px[e[1]], py[e[1]], px[e[2]], py[e[2]], er, eg, eb, ea, thick, false)
            elseif f1 and e.crease then
                line(o, px[e[1]], py[e[1]], px[e[2]], py[e[2]], er, eg, eb, ea * 0.45, thick * 0.7, false)
            end
        end
    end
    hideSurplus(o)
    return true
end

-- === OBJECTS =============================================================
local Object = {}
Object.__index = Object

local function applyOpts(o, opts)
    if opts.color then o.r, o.g, o.b = opts.color[1], opts.color[2], opts.color[3] end
    if opts.edge then
        o.er, o.eg, o.eb = opts.edge[1], opts.edge[2], opts.edge[3]
        o.ea = opts.edge[4] or o.ea or 1
    end
    if opts.alpha ~= nil then o.alpha = opts.alpha end
    if opts.scale ~= nil then o.scale = opts.scale end
    if opts.spin ~= nil then o.spin = opts.spin end
    if opts.yaw ~= nil then o.yaw = opts.yaw % TWO_PI end
    if opts.bob ~= nil then o.bob = opts.bob end
    if opts.bobSpeed ~= nil then o.bobSpeed = opts.bobSpeed end
    if opts.lift ~= nil then o.lift = opts.lift end
    if opts.thickness ~= nil then o.thick = opts.thickness end
    if opts.outline ~= nil then o.outline = opts.outline and true or false end
    if opts.wire ~= nil then o.wire = opts.wire end
    if opts.glow ~= nil then o.glow = opts.glow and true or false end
    if opts.maxDistance ~= nil then o.maxDistance = opts.maxDistance end
    if opts.los ~= nil then o.los = opts.los and true or false; o._losHits = 0; o._losAt = nil end
    if opts.tag ~= nil then o.tag = opts.tag end
    if opts.at ~= nil then o.at = opts.at end
    if o.paint then
        for key in pairs(o._knobs or MeshDraw.ORBIT_DEFAULTS) do
            if opts[key] ~= nil and key ~= "color" and key ~= "color2" and key ~= "marker" then
                o[key] = opts[key]
            end
        end
        if opts.color2 then o.r2, o.g2, o.b2 = opts.color2[1], opts.color2[2], opts.color2[3] end
        if opts.radius ~= nil and o.shape then o.shape.radius = o.radius end
    end
    if opts.x ~= nil then
        local x, y, z = num(opts.x), num(opts.y), num(opts.z)
        if x and y and z then o.x, o.y, o.z, o.at = x, y, z, opts.at end
    end
    o._dirty = true
end

function Object:Set(opts)
    if type(opts) == "table" and not self._removed then applyOpts(self, opts) end
    return self
end

function Object:Move(x, y, z)
    x, y, z = num(x), num(y), num(z)
    if x and y and z then
        self.x, self.y, self.z, self.at = x, y, z, nil
        self._dirty = true
    end
    return self
end

-- fn() -> x, y, z, read every frame the object is drawn. Nil hides it.
function Object:Follow(fn)
    if type(fn) == "function" then self.at = fn; self._dirty = true end
    return self
end

function Object:Hide()
    self.hidden = true
    hideObject(self)
    return self
end

function Object:Show()
    self.hidden = false
    self._dirty = true
    return self
end

function Object:Remove()
    if self._removed then return end
    self._removed = true
    hideObject(self)
    local list = MeshDraw._objects
    for i = #list, 1, -1 do
        if list[i] == self then table.remove(list, i) break end
    end
    -- Frames cannot be destroyed, so this one is kept for the next object.
    if self.paint then
        -- An orbit's widgets carry other textures: kept apart from the meshes'.
        local free = MeshDraw._freeOrbit
        if not free then free = {}; MeshDraw._freeOrbit = free end
        free[#free + 1] = { frame = self._frame, strips = self._strips, cells = self._cells, dots = self._dots }
    else
        local free = MeshDraw._free
        if not free then free = {}; MeshDraw._free = free end
        free[#free + 1] = { frame = self._frame, quads = self._quads, lines = self._lines }
    end
    MeshDraw:_arm()
end


function MeshDraw:Add(shapeName, opts)
    local shape = self._shapes[shapeName]
    if not shape then
        if AA.Log then AA.Log:Warn("MeshDraw", "no shape named %q", tostring(shapeName)) end
        return nil
    end
    opts = opts or {}
    caps(self)
    if not MeshDraw.VERTEX_OFFSET then return nil end   -- this client cannot fill a face
    local d = shape.defaults
    local dc, de = d.color or { 1, 1, 1 }, d.edge or { 1, 1, 1, 1 }
    local o = setmetatable({
        shape = shape,
        scale = 1, yaw = 0, spin = d.spin or 0, bob = d.bob or 0, bobSpeed = 1.7, lift = 0, phase = 0,
        r = dc[1], g = dc[2], b = dc[3], alpha = d.alpha or 0.96,
        er = de[1], eg = de[2], eb = de[3], ea = de[4] or 1,
        thick = d.thickness or 1.6,
        outline = d.outline and true or false,
        glow = d.glow and true or false,
        _px = {}, _py = {}, _front = {}, _q = 0, _l = 0,
        _order = {}, _seen = {}, _orderN = 0,
        _visible = false, _dirty = true, _drawnAt = -1,
    }, Object)
    local spare = self._free and table.remove(self._free)
    if spare then
        o._frame, o._quads, o._lines = spare.frame, spare.quads, spare.lines
    else
        o._frame = CreateFrame("Frame", nil, self:Canvas())
        o._frame:SetAllPoints(self._canvas)
        o._quads, o._lines = {}, {}
    end
    o._frame:Hide()
    applyOpts(o, opts)
    if not (o.x or o.at) then return nil end
    self._objects[#self._objects + 1] = o
    self:_arm()
    return o
end

function MeshDraw:Clear(tag)
    for i = #self._objects, 1, -1 do
        local o = self._objects[i]
        if tag == nil or o.tag == tag then o:Remove() end
    end
end

function MeshDraw:Count() return #self._objects end

function MeshDraw:Stats()
    local s = self._stats
    return { ms = s.ms, objects = #self._objects, drawn = s.drawn, skipped = s.skipped,
             culled = s.culled, still = s.still, held = s.held, unseen = s.unseen,
             los = self._losNow and true or false, faces = s.faces, lines = s.lines,
             projections = s.projections, budget = self.BUDGET_MS }
end

-- === THE FRAME ===========================================================
local visible = {}                       -- scratch: objects with a picture up
local function byDistance(a, b)
    local ua, ub = a.under or 0, b.under or 0
    if ua ~= ub then return ua > ub end
    return a._dist > b._dist
end

-- === SETTINGS ============================================================
MeshDraw.SETTINGS = {
    { key = "draw.mesh_enabled",      field = "ENABLED",      kind = "boolean" },
    { key = "draw.mesh_calm_half",    field = "CALM_HALF",    kind = "boolean" },
    { key = "draw.mesh_lod",          field = "LOD",          kind = "boolean" },
    { key = "draw.mesh_budget_ms",    field = "BUDGET_MS",    kind = "number" },
    { key = "draw.mesh_max_distance", field = "MAX_DISTANCE", kind = "number" },
}
local now = {}                           -- the settings in force, by field
local settingsAt = -1
local function settings(t)
    if t >= settingsAt then
        settingsAt = t + 0.5
        local C = AA.Config
        for _, s in ipairs(MeshDraw.SETTINGS) do
            local v = MeshDraw[s.field]
            if C and C.Get then
                local ok, got = pcall(C.Get, C, s.key, v)
                if ok and type(got) == s.kind and (s.kind ~= "number" or got > 0) then v = got end
            end
            now[s.field] = v
        end
        now.LOS = MeshDraw.LOS
    end
    return now
end
-- A change made through the page (or /aamesh) takes effect on the next frame.
function MeshDraw:SettingsChanged() settingsAt = -1 end

local accMs, accN = 0, 0

-- One object's turn. Returns true if it was actually redrawn.
local function step(o, dt, camX, camY, camZ, t)
    -- Animation runs on the clock whether or not the picture is refreshed, so
    -- an object that missed turns does not slow down.
    local since = (o._lastT and (t - o._lastT)) or dt
    o._lastT = t
    if o.spin ~= 0 then o.yaw = (o.yaw + o.spin * since) % TWO_PI end
    local animated = o.spin ~= 0 or o.bob ~= 0 or o.always
    if o.bob ~= 0 then o.phase = o.phase + since * o.bobSpeed end

    local wx, wy, wz = o.x, o.y, o.z
    if o.at then
        local ok, ax, ay, az = pcall(o.at)
        ax, ay, az = num(ax), num(ay), num(az)
        if not (ok and ax and ay and az) then hideObject(o); return false end
        if ax ~= o._ax or ay ~= o._ay or az ~= o._az then
            o._ax, o._ay, o._az, o._dirty = ax, ay, az, true
        end
        wx, wy, wz = ax, ay, az
    end
    wz = wz + o.lift + (o.bob ~= 0 and sin(o.phase) * o.bob or 0)

    local m = o.shape
    local dx, dy, dz = camX - wx, camY - wy, camZ - (wz + m.cz * o.scale)
    local dist2 = dx * dx + dy * dy + dz * dz
    o._dist = dist2
    local maxD = o.maxDistance or MeshDraw._maxNow or MeshDraw.MAX_DISTANCE
    if dist2 > maxD * maxD then
        stats.culled = stats.culled + 1
        hideObject(o)
        return false
    end
    -- LINE OF SIGHT. See the block above _tick.
    local wantLos = o.los
    if wantLos == nil then wantLos = MeshDraw._losNow end
    if wantLos and MeshDraw._eyeX then
        if t >= (o._losAt or 0) then
            o._losAt = t + MeshDraw.LOS_INTERVAL
            local reach = m.cz * o.scale
            if reach < 1 then reach = 1 end
            local blocked = sightBlocked(MeshDraw._eyeX, MeshDraw._eyeY, MeshDraw._eyeZ, wx, wy, wz + reach)
            if blocked == true then o._losHits = (o._losHits or 0) + 1 else o._losHits = 0 end
        end
        if (o._losHits or 0) >= 2 then
            stats.unseen = stats.unseen + 1
            hideObject(o)
            return false
        end
    end
    if o.wide then
        if not animated and not o._dirty and o._visible and (MeshDraw._calmFrames or 0) > 0
           and not (o._occNext and t >= o._occNext) then
            stats.still = stats.still + 1
            return false
        end
    else
        -- The middle of the shape, and a point above it: off screen culls the
        -- object for one projection, and together they say whether the camera
        -- has moved since the last picture.
        local c1x, c1y = project(wx, wy, wz + m.cz * o.scale)
        if not c1x then
            stats.culled = stats.culled + 1
            hideObject(o)
            return false
        end
        if not animated and not o._dirty and o._visible then
            local c2x, c2y = project(wx, wy, wz + (m.cz + m.radius) * o.scale)
            if c2x and c1x == o._c1x and c1y == o._c1y and c2x == o._c2x and c2y == o._c2y
               and camX == o._camX and camY == o._camY and camZ == o._camZ then
                stats.still = stats.still + 1
                return false
            end
            o._c2x, o._c2y = c2x, c2y
        else
            o._c2x = nil
        end
        o._c1x, o._c1y, o._camX, o._camY, o._camZ = c1x, c1y, camX, camY, camZ
    end

    local painted
    if o.paint then painted = o.paint(o, wx, wy, wz, t)
    else
        -- Which version of the shape, by distance. A LOD is left 10% nearer
        -- than it is entered, so an object on the line does not flicker
        -- between two.
        local version = m
        if m.lods and MeshDraw._lodNow ~= false then
            local d = sqrt(dist2) / o.scale
            local had, pick = o._lod or 0, 0
            for i = 1, #m.lods do
                if d > m.lods[i].distance * (had >= i and 0.9 or 1) then pick = i end
            end
            o._lod = pick
            if pick > 0 then version = m.lods[pick] end
        end
        painted = drawObject(o, version, wx, wy, wz, camX, camY, camZ)
    end
    if not painted then
        stats.culled = stats.culled + 1
        hideObject(o)
        return false
    end
    o._dirty = false
    o._drawnAt = MeshDraw._frameNo
    if not o._visible then
        o._visible = true
        o._frame:Show()
    end
    stats.drawn = stats.drawn + 1
    return true
end


local EYE_YD = 1.7
function sightBlocked(ex, ey, ez, tx, ty, tz)
    local tl = AA.Host.TraceLine
    if type(tl) ~= "function" then return nil end
    local ok, hit = pcall(tl, ex, ey, ez, tx, ty, tz, 0x111)      -- lidar.lua's flag set
    if not ok then return nil end
    if type(hit) == "boolean" then return hit end                 -- a (hit, x, y, z) shim
    return type(hit) == "number"                                  -- NilName: the hit position
end

local function held(o, i, calm, frameNo)
    if calm and o._visible and not o._dirty and not o.at and (frameNo + i) % 2 == 1
       and (o.spin ~= 0 or o.bob ~= 0 or o.always) then
        stats.held = stats.held + 1
        return true
    end
    return false
end

function MeshDraw:_tick(dt)
    local t0 = clock()
    local objects = self._objects
    local n = #objects
    self._frameNo = self._frameNo + 1
    self._time = (self._time or 0) + (dt or 0)
    local t = self._time
    stats.drawn, stats.skipped, stats.culled, stats.still, stats.held = 0, 0, 0, 0, 0
    stats.unseen = 0
    stats.faces, stats.lines, stats.projections = 0, 0, 0
    if n == 0 then return end

    CW, CH = WorldFrame:GetSize()
    local camX, camY, camZ = AA.Host.GetCameraPosition()
    camX, camY, camZ = num(camX), num(camY), num(camZ)
    if not (camX and camY and camZ) then return end

    local set = settings(t)
    -- THE MASTER SWITCH. Off: every picture comes down and nothing else runs.
    -- The objects stay registered, so switching back on restores them.
    if not set.ENABLED then
        for i = 1, n do hideObject(objects[i]) end
        return
    end
    local limit = set.BUDGET_MS
    local near2 = self.NEAR_YD * self.NEAR_YD

    -- Line of sight: is it wanted, and where is the character's head. Read
    -- once a frame; step() does the rest.
    self._losNow = set.LOS and true or false
    self._lodNow, self._maxNow = set.LOD, set.MAX_DISTANCE
    self._eyeX = nil
    local pos = AA.Host.ObjectPosition
    if type(pos) == "function" then
        local ok, ex, ey, ez = pcall(pos, "player")
        ex, ey, ez = num(ex), num(ey), num(ez)
        if ok and ex and ey and ez then self._eyeX, self._eyeY, self._eyeZ = ex, ey, ez + EYE_YD end
    end

    local calm = false
    do
        local w2s, ref = AA.Host.WorldToScreen, self._camRef
        if not ref then ref = {}; self._camRef = ref end
        local same = (camX == ref.x and camY == ref.y and camZ == ref.z)
        ref.x, ref.y, ref.z = camX, camY, camZ
        for i = 1, 4 do
            local ox = (i == 1 and 10) or (i == 2 and -10) or 0
            local oy = (i == 3 and 10) or (i == 4 and -10) or 0
            local sx, sy = w2s(camX + ox, camY + oy, camZ)
            if not RAW and AA.Unwrap then sx, sy = AA.Unwrap(sx), AA.Unwrap(sy) end
            if sx ~= ref[i * 2 - 1] or sy ~= ref[i * 2] then same = false end
            ref[i * 2 - 1], ref[i * 2] = sx, sy
        end
        self._calmFrames = same and ((self._calmFrames or 0) + 1) or 0
        calm = set.CALM_HALF and self._calmFrames >= 2
    end

    local frameNo = self._frameNo


    for i = 1, n do
        local o = objects[i]
        if not o.hidden and (o._dist == nil or o._dist <= near2) then
            if not held(o, i, calm, frameNo) then step(o, dt, camX, camY, camZ, t) end
            o._turnDone = self._frameNo
        end
    end

    local start = self._turn
    for k = 1, n do
        local i = ((start + k - 1) % n) + 1
        local o = objects[i]
        if not o.hidden and o._turnDone ~= self._frameNo and not held(o, i, calm, frameNo) then
            if (clock() - t0) >= limit then
                stats.skipped = stats.skipped + 1
            else
                step(o, dt, camX, camY, camZ, t)
                self._turn = i
            end
        end
    end

    local v = 0
    for i = 1, n do
        local o = objects[i]
        if o._visible then v = v + 1; visible[v] = o end
    end
    for i = v + 1, #visible do visible[i] = nil end
    if v > 1 then table.sort(visible, byDistance) end
    for i = 1, v do
        local o = visible[i]
        if o._level ~= i then
            o._level = i
            o._frame:SetFrameLevel(i < 9000 and i or 9000)
        end
    end

    accMs, accN = accMs + (clock() - t0), accN + 1
    if accN >= 30 then stats.ms, accMs, accN = accMs / accN, 0, 0 end
end

-- The OnUpdate exists only while there is something to draw.
function MeshDraw:_arm()
    local canvas = self:Canvas()
    local want = #self._objects > 0
    if want == (self._armed or false) then return end
    self._armed = want
    if want then
        canvas:Show()
        canvas:SetScript("OnUpdate", function(_, dt)
            local ok, err = pcall(MeshDraw._tick, MeshDraw, dt)
            if not ok and RAW then
                -- The first failure is put down to an unlaundered value and
                -- costs exactly one frame: from here on every point is
                -- laundered. If that was not the cause, the next frame fails
                -- too and is reported below.
                RAW, MeshDraw.RAW_PROJECTION = false, false
                if AA.Log then
                    AA.Log:Warn("MeshDraw", "a frame failed with raw projection (%s) -- laundering from now on.",
                        tostring(err))
                end
            elseif not ok and MeshDraw._lastError ~= err then
                MeshDraw._lastError = err
                if AA.Log then AA.Log:Warn("MeshDraw", "frame failed: %s", tostring(err)) end
            end
        end)
    else
        canvas:SetScript("OnUpdate", nil)
    end
end

-- === ORBITS ==============================================================
MeshDraw.ORBIT_DEFAULTS = {
    radius   = 3.0,    -- yards
    speed    = 1.6,    -- radians a second; negative runs the other way
    count    = 1,      -- orbiters, evenly spaced
    tail     = 2.2,    -- radians of ribbon behind each
    segments = 14,
    width    = 0.22,   -- yards, at the head
    taper    = 1.2,    -- how fast the ribbon narrows
    ring     = 0,      -- alpha of a whole-orbit ring; 0 = none
    pulse    = 0.3,    -- how much the ring breathes
    tilt     = 0,      -- radians off the ground
    tiltDir  = 0,      -- which way it leans
    precess  = 0,      -- radians a second the lean swings round
    sparks   = 5,
    head     = true,
    color    = { 1.0, 0.72, 0.15 },
    -- color2 = { r, g, b }: what the tail fades to (default: the same colour)
}

local RING_FIT  = 1.03
local RING_GRID = 3

local function pooled(o, pool, texture, layer)
    local i = pool.n + 1
    pool.n = i
    local t = pool[i]
    if not t then
        t = o._frame:CreateTexture(nil, layer)
        if texture then t:SetTexture(texture) else t:SetColorTexture(1, 1, 1, 1) end
        unsnap(t)
        if GRADIENT then t.c1, t.c2 = CreateColor(1, 1, 1, 1), CreateColor(1, 1, 1, 1) end
        pool[i] = t
    end
    if not t.shown then t.shown = true; t:Show() end
    return t
end

-- A textured quad with a colour AND alpha at each end. `uv` is a key for the
-- texture coordinates, set only when it changes.
local function texQuad(o, pool, texture, ax, ay, bx, by, cx, cy, dx, dy,
                       r1, g1, b1, a1, r2, g2, b2, a2, add, uv, u0, u1, v0, v1)
    local t = pooled(o, pool, texture, "ARTWORK")
    if not t.spread then t.spread = true; t:SetAllPoints(MeshDraw._canvas) end
    if t.uv ~= uv then t.uv = uv; t:SetTexCoord(u0, u1, v0, v1) end
    if t.add ~= add then t.add = add; t:SetBlendMode(add and "ADD" or "BLEND") end
    t:SetVertexOffset(1, ax, ay)
    t:SetVertexOffset(2, bx, by + CH)
    t:SetVertexOffset(4, cx - CW, cy + CH)
    t:SetVertexOffset(3, dx - CW, dy)
    if GRADIENT then
        t.c1:SetRGBA(r1, g1, b1, a1)
        t.c2:SetRGBA(r2, g2, b2, a2)
        t:SetGradient("HORIZONTAL", t.c1, t.c2)
    else
        t:SetVertexColor((r1 + r2) / 2, (g1 + g2) / 2, (b1 + b2) / 2, (a1 + a2) / 2)
    end
    stats.faces = stats.faces + 1
end

local function dot(o, x, y, size, r, g, b, a)
    if not DISC_TEX then return end
    -- A size worked out from two projected points can run away when they are
    -- close to the camera. See the guard in project().
    if not (size > 0) then return end
    if size > 256 then size = 256 end
    local t = pooled(o, o._dots, DISC_TEX, "OVERLAY")
    if not t.add then t.add = true; t:SetBlendMode("ADD") end
    t:SetSize(size, size)
    t:ClearAllPoints()
    t:SetPoint("CENTER", MeshDraw._canvas, "TOPLEFT", x, y)
    t:SetVertexColor(r, g, b, a)
    stats.faces = stats.faces + 1
end

local function hidePool(pool)
    for i = pool.n + 1, #pool do
        local t = pool[i]
        if not t.shown then break end
        t.shown = false; t:Hide()
    end
end

-- scratch, shared: one orbit at a time
local ptX, ptY, ptZ, ptS = {}, {}, {}, {}
local inX, inY, outX, outY = {}, {}, {}, {}
local gInX, gInY, gOutX, gOutY = {}, {}, {}, {}
local gridX, gridY = {}, {}
local occAt = {}                        -- DrawOcclusion hook (2026-10-13): scratch, per cross-section

local function paintOrbit(o, wx, wy, wz, t)
    o._strips.n, o._cells.n, o._dots.n = 0, 0, 0
    local R = o.radius
    -- The orbit's plane: u along the ground, v leaned up out of it by `tilt`.
    local p = o.tiltDir + o.precess * t
    local ct, st = cos(o.tilt), sin(o.tilt)
    local ux, uy = cos(p), sin(p)
    local vx, vy, vz = -sin(p) * ct, cos(p) * ct, st
    local r, g, b, alpha = o.r, o.g, o.b, o.alpha
    local r2, g2, b2 = o.r2 or r, o.g2 or g, o.b2 or b

    -- DrawOcclusion hook (2026-10-13) -- BEGIN: the whole orbit
    -- occO stays nil unless a character is near the orbit on screen.
    local occO = nil
    do
        local O = occlusion()
        if O then
            if occBlocked(O, wx, wy, wz) then return false end
            local csx, csy = project(wx, wy, wz)
            if csx then
                local d = sqrt(o._dist or 1)
                if d < 1 then d = 1 end
                if occNear(O, csx, csy, (R + o.width) * 1.3 * CH * 1.2 / d) then occO = O end
            else
                occO = O        -- its middle is off screen: ask piece by piece
            end
        end
    end
    -- DrawOcclusion hook (2026-10-13) -- END

    -- THE RING.
    if o.ring > 0 and RING_TEX then
        local G, ext = RING_GRID, R * RING_FIT
        for j = 0, G do
            for i = 0, G do
                local a, bq = ((i / G) * 2 - 1) * ext, ((j / G) * 2 - 1) * ext
                local sx, sy = project(wx + ux * a + vx * bq, wy + uy * a + vy * bq, wz + vz * bq)
                local k = j * (G + 1) + i
                gridX[k], gridY[k] = sx, sy
            end
        end
        local ra = o.ring * alpha * (1 + o.pulse * sin(t * 2.2 + (o.seed or 0)))
        for j = 0, G - 1 do
            for i = 0, G - 1 do
                local k1, k2 = j * (G + 1) + i, (j + 1) * (G + 1) + i
                -- DrawOcclusion hook (2026-10-13): `and not (occO and occCut(...))` -- a ring cell, by its centre
                local ca_, cb_ = (((i + 0.5) / G) * 2 - 1) * ext, (((j + 0.5) / G) * 2 - 1) * ext
                if gridX[k1] and gridX[k2] and gridX[k1 + 1] and gridX[k2 + 1]
                   and not (occO and occCut(occO, wx + ux * ca_ + vx * cb_, wy + uy * ca_ + vy * cb_, wz + vz * cb_,
                        (gridX[k1] + gridX[k2] + gridX[k1 + 1] + gridX[k2 + 1]) * 0.25,
                        (gridY[k1] + gridY[k2] + gridY[k1 + 1] + gridY[k2 + 1]) * 0.25)) then
                    texQuad(o, o._cells, RING_TEX,
                        gridX[k1], gridY[k1], gridX[k2], gridY[k2],
                        gridX[k2 + 1], gridY[k2 + 1], gridX[k1 + 1], gridY[k1 + 1],
                        r, g, b, ra, r, g, b, ra, false,
                        j * G + i + 1, i / G, (i + 1) / G, j / G, (j + 1) / G)
                end
            end
        end
    end

    -- THE COMETS.
    local SEG, dir = o.segments, (o.speed < 0) and -1 or 1
    local phase = t * o.speed + (o.seed or 0)
    for c = 0, o.count - 1 do
        local head = phase + c * (TWO_PI / o.count)
        for j = 0, SEG do
            local f = j / SEG
            local a = head - dir * f * o.tail
            local ca, sa = cos(a), sin(a)
            -- outward, in the plane
            local ox, oy, oz = ux * ca + vx * sa, uy * ca + vy * sa, vz * sa
            local half = o.width * 0.5 * (1 - f) ^ o.taper
            local rIn, rOut = R - half, R + half
            inX[j], inY[j]   = project(wx + ox * rIn,  wy + oy * rIn,  wz + oz * rIn)
            outX[j], outY[j] = project(wx + ox * rOut, wy + oy * rOut, wz + oz * rOut)
            local gIn, gOut = R - half * 3.2, R + half * 3.2
            gInX[j], gInY[j]   = project(wx + ox * gIn,  wy + oy * gIn,  wz + oz * gIn)
            gOutX[j], gOutY[j] = project(wx + ox * gOut, wy + oy * gOut, wz + oz * gOut)
            -- DrawOcclusion hook (2026-10-13): is the ribbon's centre line behind a character here?
            occAt[j] = (occO and inX[j] and outX[j] and occCut(occO, wx + ox * R, wy + oy * R, wz + oz * R,
                (inX[j] + outX[j]) * 0.5, (inY[j] + outY[j]) * 0.5)) or false
        end
        for j = 0, SEG - 1 do
            local f1, f2 = j / SEG, (j + 1) / SEG
            local a1, a2 = alpha * (1 - f1) ^ 2.2, alpha * (1 - f2) ^ 2.2
            local c1r, c1g, c1b = r + (r2 - r) * f1, g + (g2 - g) * f1, b + (b2 - b) * f1
            local c2r, c2g, c2b = r + (r2 - r) * f2, g + (g2 - g) * f2, b + (b2 - b) * f2
            local k = j + 1
            -- DrawOcclusion hook (2026-10-13): `occShow` -- a piece with either end behind a character is dropped
            local occShow = not (occAt[j] or occAt[k])
            if occShow and gInX[j] and gOutX[j] and gInX[k] and gOutX[k] then
                texQuad(o, o._strips, LINE_TEX,
                    gInX[j], gInY[j], gOutX[j], gOutY[j], gOutX[k], gOutY[k], gInX[k], gInY[k],
                    c1r, c1g, c1b, a1 * 0.3, c2r, c2g, c2b, a2 * 0.3, true, 1, 0.4, 0.6, 0, 1)
            end
            if occShow and inX[j] and outX[j] and inX[k] and outX[k] then
                texQuad(o, o._strips, LINE_TEX,
                    inX[j], inY[j], outX[j], outY[j], outX[k], outY[k], inX[k], inY[k],
                    c1r, c1g, c1b, a1, c2r, c2g, c2b, a2, false, 1, 0.4, 0.6, 0, 1)
            end
        end
        -- THE HEAD, sized from the ribbon's own width on screen.
        -- DrawOcclusion hook (2026-10-13): `and not occAt[0]`
        if o.head and inX[0] and outX[0] and not occAt[0] then
            local hx, hy = (inX[0] + outX[0]) / 2, (inY[0] + outY[0]) / 2
            local px = sqrt((inX[0] - outX[0]) ^ 2 + (inY[0] - outY[0]) ^ 2)
            local big, small = px * 5, px * 1.9
            if big < 16 then big = 16 end
            if small < 6 then small = 6 end
            dot(o, hx, hy, big, r, g, b, 0.38 * alpha)
            dot(o, hx, hy, small, 1, 1, 1, 0.92 * alpha)
        end
        -- SPARKS shed along the tail: each drifts back, flickers and dies.
        for i = 1, o.sparks do
            local seed = (i * 0.618 + c * 0.37) % 1
            local s = (seed + t * 0.55) % 1
            local a = head - dir * s * o.tail * 1.15
            local ca, sa = cos(a), sin(a)
            local rr = R + (seed - 0.5) * o.width * 2.4
            -- DrawOcclusion hook (2026-10-13): the point is named so that it can be asked about
            local kx, ky, kz = wx + (ux * ca + vx * sa) * rr, wy + (uy * ca + vy * sa) * rr,
                               wz + vz * sa * rr + (0.5 - seed) * o.width
            local sx, sy = project(kx, ky, kz)
            if sx and not (occO and occCut(occO, kx, ky, kz, sx, sy)) then
                local flick = 0.55 + 0.45 * sin(t * 11 + seed * 40)
                dot(o, sx, sy, 5 + seed * 5, r2 * 0.5 + 0.5, g2 * 0.5 + 0.5, b2 * 0.5 + 0.5,
                    (1 - s) * flick * 0.85 * alpha)
            end
        end
    end
    hidePool(o._strips); hidePool(o._cells); hidePool(o._dots)
    return true
end

function MeshDraw:AddOrbit(opts)
    opts = opts or {}
    caps(self)
    if not MeshDraw.VERTEX_OFFSET then return nil end
    local D = self.ORBIT_DEFAULTS
    local o = setmetatable({
        paint = paintOrbit, always = true,
        scale = 1, yaw = 0, spin = 0, bob = 0, bobSpeed = 1.7, lift = 0.15, phase = 0,
        r = D.color[1], g = D.color[2], b = D.color[3], alpha = 0.95,
        er = 1, eg = 1, eb = 1, ea = 1, thick = 1, outline = false, glow = false,
        seed = (self._orbitSeed or 0),
        _visible = false, _dirty = true, _drawnAt = -1,
    }, Object)
    self._orbitSeed = (self._orbitSeed or 0) + 2.399          -- the golden angle: never in step
    for key, value in pairs(D) do
        if key ~= "color" then o[key] = value end
    end
    local spare = self._freeOrbit and table.remove(self._freeOrbit)
    if spare then
        o._frame, o._strips, o._cells, o._dots = spare.frame, spare.strips, spare.cells, spare.dots
    else
        o._frame = CreateFrame("Frame", nil, self:Canvas())
        o._frame:SetAllPoints(self._canvas)
        o._strips, o._cells, o._dots = { n = 0 }, { n = 0 }, { n = 0 }
    end
    o._frame:Hide()
    -- What step() reads off a shape: where the middle is and how big it is.
    o.shape = { cz = 0, radius = opts.radius or D.radius, defaults = {} }
    applyOpts(o, opts)
    o.shape.radius = o.radius
    if not (o.x or o.at) then return nil end
    self._objects[#self._objects + 1] = o
    self:_arm()
    return o
end

-- Three leaning orbits round one point. Returns the three handles in a table
-- with its own :Remove().
function MeshDraw:AddAtom(opts)
    opts = opts or {}
    local group = {}
    for i = 0, 2 do
        local one = {}
        for k, v in pairs(opts) do one[k] = v end
        one.tilt = opts.tilt or 1.05
        one.tiltDir = (opts.tiltDir or 0) + i * (TWO_PI / 3)
        one.precess = opts.precess or 0.35
        one.speed = (opts.speed or 2.4) * (i == 1 and -1 or 1)
        group[#group + 1] = self:AddOrbit(one)
    end
    -- Nothing could be drawn (no place to be, or a client that cannot fill a
    -- face): answer nil like AddOrbit does, not an empty group that reads as
    -- success to a caller testing `~= nil`.
    if #group == 0 then return nil end
    function group:Remove()
        for i = 1, #self do self[i]:Remove() end
    end
    return group
end

-- === PATHS ===============================================================
local playerFront                      -- defined with PREVIEWS, used by PreviewPath
MeshDraw.PATH_DEFAULTS = {
    width     = 0.55,   -- yards
    window    = 90,     -- yards of route drawn ahead of the character
    flow      = true,   -- the orbs flowing along it
    flowSpeed = 9,      -- yards a second
    flowGap   = 7,      -- yards between orbs
    sparks    = true,   -- small flickering points drifting along the ribbon
    dots      = true,   -- corner dots
    glow      = true,
    -- OFF. Owner, once the ribbon was drawing real routes: "no arrow though,
    -- dont like that tbh". Any shape's name here (or on one path) puts it
    -- over the destination; the switch on the page uses MARKER_SHAPE.
    marker    = false,
    -- Owner, 2026-10-19: "raise its Z so the player fits underneath it ...
    -- change the colour to a good colour". Yards above the destination's
    -- ground (a character is ~2 yd tall) and a warm gold against the green.
    markerLift  = 3.2,
    markerColor = { 1.0, 0.78, 0.15 },
    -- Owner, 2026-10-19: "the ribbon path, can we make this a niceeee green".
    color     = { 0.10, 0.95, 0.40 },
    color2    = { 0.55, 1.0, 0.30 },
}
-- === PATH SETTINGS =======================================================
MeshDraw.PATH_KNOBS = {
    { key = "flow",      label = "Show orbs",          kind = "toggle",
      tip = "The glowing orbs that flow along the path toward the destination." },
    { key = "sparks",    label = "Show sparks",        kind = "toggle",
      tip = "Small flickering points drifting along the path." },
    { key = "dots",      label = "Corner dots",        kind = "toggle",
      tip = "A dot wherever the path turns." },
    { key = "glow",      label = "Glow",               kind = "toggle",
      tip = "The wide soft halo under the ribbon. Off draws half as many pieces." },
    { key = "marker",    label = "Destination arrow",  kind = "toggle",
      tip = "The spinning arrow over the end of the path." },
    { key = "width",     label = "Width",       kind = "slider", min = 0.2, max = 1.6, step = 0.05, fmt = "%.2f yd" },
    { key = "flowSpeed", label = "Orb speed",   kind = "slider", min = 2,   max = 24,  step = 1,    fmt = "%d yd/s" },
    { key = "flowGap",   label = "Orb spacing", kind = "slider", min = 3,   max = 24,  step = 1,    fmt = "%d yd" },
}

function MeshDraw:PathValue(key)
    local v = self.PATH_DEFAULTS[key]
    if key == "marker" then v = v and true or false end
    if AA.Config and AA.Config.Get then
        local ok, got = pcall(AA.Config.Get, AA.Config, "draw.path." .. key, v)
        if ok and type(got) == type(v) then v = got end
    end
    return v
end

function MeshDraw:SetPathValue(key, value)
    if self.PATH_DEFAULTS[key] == nil then return false end
    if AA.Config and AA.Config.Set then pcall(AA.Config.Set, AA.Config, "draw.path." .. key, value) end
    local paths = self._paths or {}
    for i = #paths, 1, -1 do
        local g = paths[i]
        if g.ribbon._removed then table.remove(paths, i)        -- taken down by Clear(tag)
        else g:Set({ [key] = value }) end
    end
    return true
end
local PATH_LIFT, PATH_FADE_IN, PATH_FADE_OUT, PATH_CORNER = 0.3, 3, 8, 0.4

MeshDraw.PATH_MARKER_SHAPE = "arrow"   -- what "Destination arrow" switches on

local function pathLoad(path, points)
    local n, total = 0, 0
    for _, p in ipairs(points or {}) do
        local x, y, z = num(p.x or p[1]), num(p.y or p[2]), num(p.z or p[3])
        if x and y and z then
            if n > 0 then
                local dx, dy, dz = x - path.x[n], y - path.y[n], z - path.z[n]
                local len = sqrt(dx * dx + dy * dy + dz * dz)
                if len > 0.01 then
                    total = total + len
                    n = n + 1
                    path.x[n], path.y[n], path.z[n], path.s[n] = x, y, z, total
                end
            else
                n = 1
                path.x[1], path.y[1], path.z[1], path.s[1] = x, y, z, 0
            end
        end
    end
    for i = n + 1, #path.x do path.x[i], path.y[i], path.z[i], path.s[i] = nil, nil, nil, nil end
    path.n, path.total, path.start, path.headS = n, total, 1, 0
end

local function pathAdvance(path, px, py, pz)
    local i = path.start
    local t = 0
    while i < path.n do
        local ax, ay, bx, by = path.x[i], path.y[i], path.x[i + 1], path.y[i + 1]
        local dx, dy = bx - ax, by - ay
        local len2 = dx * dx + dy * dy
        t = len2 > 0 and (((px - ax) * dx + (py - ay) * dy) / len2) or 1
        if t >= 1 then
            local ex, ey, ez = px - bx, py - by, pz - path.z[i + 1]
            if ex * ex + ey * ey + ez * ez > 100 then t = 1 break end
            i = i + 1
            t = 0
        else
            if t < 0 then t = 0 end
            break
        end
    end
    path.start = i
    if i >= path.n then path.headS = path.total
    else
        local head = path.s[i] + t * (path.s[i + 1] - path.s[i])
        if head > path.headS then path.headS = head end
    end
end

-- The point `s` yards along the route.
local function pathAt(path, s)
    local i = path.start
    if i >= path.n then return path.x[path.n], path.y[path.n], path.z[path.n], 1, 0 end
    while i < path.n - 1 and s > path.s[i + 1] do i = i + 1 end
    local span = path.s[i + 1] - path.s[i]
    local t = span > 0 and ((s - path.s[i]) / span) or 0
    if t < 0 then t = 0 elseif t > 1 then t = 1 end
    local dx, dy = path.x[i + 1] - path.x[i], path.y[i + 1] - path.y[i]
    local len = sqrt(dx * dx + dy * dy)
    if len < 1e-6 then dx, dy, len = 1, 0, 1 end
    -- x, y, z, and the unit direction of travel across the ground
    return path.x[i] + dx * t, path.y[i] + dy * t,
           path.z[i] + (path.z[i + 1] - path.z[i]) * t, dx / len, dy / len
end

-- The ribbon's colour and alpha `s` yards along: start colour to end colour
-- over what is left of the route, faded in at the character and out at the cut.
local function pathShade(o, s, hs, left, endS, truncated)
    local f = left > 0 and ((s - hs) / left) or 0
    local a = o.alpha
    local fin = (s - hs) / PATH_FADE_IN
    if fin < 1 then a = a * fin end
    if truncated then
        local fout = (endS - s) / PATH_FADE_OUT
        if fout < 1 then a = a * fout end
    end
    local r, g, b = o.r, o.g, o.b
    return r + ((o.r2 or r) - r) * f, g + ((o.g2 or g) - g) * f, b + ((o.b2 or b) - b) * f, a
end

local function pathPieces(o, sp, a, n, c1r, c1g, c1b, a1, c2r, c2g, c2b, a2)
    local glow = o.glow and gInX[a] and gOutX[a] and gInX[n] and gOutX[n]
    for i = 1, sp.n do
        local t0, t1 = sp[2 * i - 1], sp[2 * i]
        local r0, g0, b0, al0 = c1r + (c2r - c1r) * t0, c1g + (c2g - c1g) * t0, c1b + (c2b - c1b) * t0, a1 + (a2 - a1) * t0
        local r1, g1, b1, al1 = c1r + (c2r - c1r) * t1, c1g + (c2g - c1g) * t1, c1b + (c2b - c1b) * t1, a1 + (a2 - a1) * t1
        if glow then
            local ix, iy, ox, oy = gInX[n] - gInX[a], gInY[n] - gInY[a], gOutX[n] - gOutX[a], gOutY[n] - gOutY[a]
            texQuad(o, o._strips, LINE_TEX,
                gInX[a] + ix * t0, gInY[a] + iy * t0, gOutX[a] + ox * t0, gOutY[a] + oy * t0,
                gOutX[a] + ox * t1, gOutY[a] + oy * t1, gInX[a] + ix * t1, gInY[a] + iy * t1,
                r0, g0, b0, al0 * 0.25, r1, g1, b1, al1 * 0.25, true, 1, 0.4, 0.6, 0, 1)
        end
        local ix, iy, ox, oy = inX[n] - inX[a], inY[n] - inY[a], outX[n] - outX[a], outY[n] - outY[a]
        texQuad(o, o._strips, LINE_TEX,
            inX[a] + ix * t0, inY[a] + iy * t0, outX[a] + ox * t0, outY[a] + oy * t0,
            outX[a] + ox * t1, outY[a] + oy * t1, inX[a] + ix * t1, inY[a] + iy * t1,
            r0, g0, b0, al0, r1, g1, b1, al1, false, 1, 0.4, 0.6, 0, 1)
    end
end
-- DrawOcclusion hook (2026-10-13) -- END

local function paintPath(o, wx, wy, wz, t)
    local path = o.path
    local occO = occlusion()                -- DrawOcclusion hook (2026-10-13)
    o._strips.n, o._cells.n, o._dots.n = 0, 0, 0
    if o.at then pathAdvance(path, wx, wy, wz) end
    local hs = path.headS
    local endS = hs + o.window
    local truncated = endS < path.total
    if not truncated then endS = path.total end
    local left = path.total - hs

    -- The points to draw: the head, every waypoint ahead of it, the cut.
    local k = 0
    if path.n >= 2 and endS - hs > 0.2 then
        k = 1
        ptX[1], ptY[1], ptZ[1] = pathAt(path, hs)
        ptS[1] = hs
        for j = path.start + 1, path.n do
            local sj = path.s[j]
            if sj >= endS then break end
            if sj > hs + 0.05 then
                k = k + 1
                ptX[k], ptY[k], ptZ[k], ptS[k] = path.x[j], path.y[j], path.z[j], sj
            end
        end
        k = k + 1
        ptX[k], ptY[k], ptZ[k] = pathAt(path, endS)
        ptS[k] = endS
    end
    if k < 2 then
        hidePool(o._strips); hidePool(o._cells); hidePool(o._dots)
        return true
    end

    -- Each point's two edges: across the direction of travel, which at a corner
    -- is the direction from the point before to the point after.
    local half = o.width * 0.5
    for a = 1, k do
        local p, q = (a > 1) and (a - 1) or 1, (a < k) and (a + 1) or k
        local dx, dy = ptX[q] - ptX[p], ptY[q] - ptY[p]
        local len = sqrt(dx * dx + dy * dy)
        if len < 1e-6 then dx, dy, len = 1, 0, 1 end
        local nx, ny = -dy / len, dx / len
        local z = ptZ[a] + PATH_LIFT
        inX[a], inY[a]   = project(ptX[a] + nx * half, ptY[a] + ny * half, z)
        outX[a], outY[a] = project(ptX[a] - nx * half, ptY[a] - ny * half, z)
        if o.glow then
            gInX[a], gInY[a]   = project(ptX[a] + nx * half * 2.8, ptY[a] + ny * half * 2.8, z)
            gOutX[a], gOutY[a] = project(ptX[a] - nx * half * 2.8, ptY[a] - ny * half * 2.8, z)
        end
    end

    for a = 1, k - 1 do
        local c1r, c1g, c1b, a1 = pathShade(o, ptS[a], hs, left, endS, truncated)
        local c2r, c2g, c2b, a2 = pathShade(o, ptS[a + 1], hs, left, endS, truncated)
        local n = a + 1
        -- DrawOcclusion hook (2026-10-13) -- BEGIN: which parts of this strip may be seen (nil = all)
        local occSp = nil
        if occO and inX[a] and outX[a] and inX[n] and outX[n] then
            occSp = occSpans(occO, ptX[a], ptY[a], ptZ[a] + PATH_LIFT, ptX[n], ptY[n], ptZ[n] + PATH_LIFT,
                (inX[a] + outX[a]) * 0.5, (inY[a] + outY[a]) * 0.5,
                (inX[n] + outX[n]) * 0.5, (inY[n] + outY[n]) * 0.5)
        end
        if occSp then
            pathPieces(o, occSp, a, n, c1r, c1g, c1b, a1, c2r, c2g, c2b, a2)
        else
        -- DrawOcclusion hook (2026-10-13) -- END (the two quads below are the strip drawn whole, as before)
        if o.glow and gInX[a] and gOutX[a] and gInX[n] and gOutX[n] then
            texQuad(o, o._strips, LINE_TEX,
                gInX[a], gInY[a], gOutX[a], gOutY[a], gOutX[n], gOutY[n], gInX[n], gInY[n],
                c1r, c1g, c1b, a1 * 0.25, c2r, c2g, c2b, a2 * 0.25, true, 1, 0.4, 0.6, 0, 1)
        end
        if inX[a] and outX[a] and inX[n] and outX[n] then
            texQuad(o, o._strips, LINE_TEX,
                inX[a], inY[a], outX[a], outY[a], outX[n], outY[n], inX[n], inY[n],
                c1r, c1g, c1b, a1, c2r, c2g, c2b, a2, false, 1, 0.4, 0.6, 0, 1)
        end
        end                                 -- DrawOcclusion hook (2026-10-13)
    end

    -- A dot where the route turns.
    if o.dots then
        for a = 2, k - 1 do
            if inX[a] and outX[a] then
                local ax, ay = ptX[a] - ptX[a - 1], ptY[a] - ptY[a - 1]
                local bx, by = ptX[a + 1] - ptX[a], ptY[a + 1] - ptY[a]
                local la, lb = sqrt(ax * ax + ay * ay), sqrt(bx * bx + by * by)
                if la > 0 and lb > 0 then
                    local turn = (ax * bx + ay * by) / (la * lb)
                    -- DrawOcclusion hook (2026-10-13): `and not (occO and occHidden(...))`, asked only of a real corner
                    if turn < cos(PATH_CORNER) and not (occO and occHidden(occO, ptX[a], ptY[a],
                            ptZ[a] + PATH_LIFT, (inX[a] + outX[a]) * 0.5, (inY[a] + outY[a]) * 0.5)) then
                        local px = sqrt((inX[a] - outX[a]) ^ 2 + (inY[a] - outY[a]) ^ 2)
                        local size = px * 1.9
                        if size < 5 then size = 5 end
                        local cr, cg, cb, ca = pathShade(o, ptS[a], hs, left, endS, truncated)
                        dot(o, (inX[a] + outX[a]) / 2, (inY[a] + outY[a]) / 2, size, cr, cg, cb, ca)
                    end
                end
            end
        end
    end
    o._occNext = occNextLook(t)             -- DrawOcclusion hook (2026-10-13)
    hidePool(o._strips); hidePool(o._cells); hidePool(o._dots)
    return true
end

local function paintFlow(o, wx, wy, wz, t)
    local path = o.path
    o._strips.n, o._cells.n, o._dots.n = 0, 0, 0
    if o.at then pathAdvance(path, wx, wy, wz) end
    local hs = path.headS
    local endS = hs + o.window
    if endS > path.total then endS = path.total end
    local cam = MeshDraw._camRef
    local occO = occlusion()                -- DrawOcclusion hook (2026-10-13)
    -- SPARKS: one every three yards or so, each on its own lane beside the
    -- ribbon, drifting slowly forward, flickering. Placed by a fixed fraction
    -- per spark (the golden ratio, so they never line up), not by random():
    -- a spark must be in the same place next frame.
    if o.sparks and path.n >= 2 and endS - hs > 2 then
        local span = endS - hs
        local count = math.floor(span / 3)
        if count > 26 then count = 26 end
        for i = 1, count do
            local seed = (i * 0.6180339) % 1
            local lane = ((i * 0.7548776) % 1) - 0.5
            local s = hs + ((seed * span + t * 2.2) % span)
            local x, y, z, dx, dy = pathAt(path, s)
            local off = lane * o.width * 2.4
            -- DrawOcclusion hook (2026-10-13): the point is named so that it can be asked about
            local kx, ky, kz = x - dy * off, y + dx * off, z + PATH_LIFT + 0.1 + ((i * 0.3819660) % 1) * 0.45
            local sx, sy = project(kx, ky, kz)
            if sx and not (occO and occHidden(occO, kx, ky, kz, sx, sy)) then
                local cx, cy, cz = (cam and cam.x or x) - x, (cam and cam.y or y) - y, (cam and cam.z or z) - z
                local dist = sqrt(cx * cx + cy * cy + cz * cz)
                if dist < 1 then dist = 1 end
                local size = (0.1 + seed * 0.1) * CH * 0.9 / dist
                if size < 3 then size = 3 elseif size > 12 then size = 12 end
                local a = o.alpha * (0.5 + 0.5 * sin(t * 9 + seed * 40))
                local fin, fout = (s - hs) / PATH_FADE_IN, (endS - s) / 5
                if fin < 1 then a = a * fin end
                if fout < 1 then a = a * fout end
                local r2, g2, b2 = o.r2 or o.r, o.g2 or o.g, o.b2 or o.b
                dot(o, sx, sy, size, r2 * 0.5 + 0.5, g2 * 0.5 + 0.5, b2 * 0.5 + 0.5, a)
            end
        end
    end
    if o.flow and path.n >= 2 and endS - hs > 2 then
        local gap = o.flowGap
        local s = hs + ((t * o.flowSpeed) % gap)
        while s < endS do
            local x, y, z = pathAt(path, s)
            local sx, sy = project(x, y, z + PATH_LIFT + 0.05)
            -- DrawOcclusion hook (2026-10-13): `and not (occO and occHidden(...))`
            if sx and not (occO and occHidden(occO, x, y, z + PATH_LIFT + 0.05, sx, sy)) then
                -- Sized by distance, as the ribbon under it is.
                local dx, dy, dz = (cam and cam.x or x) - x, (cam and cam.y or y) - y, (cam and cam.z or z) - z
                local dist = sqrt(dx * dx + dy * dy + dz * dz)
                if dist < 1 then dist = 1 end
                local size = o.width * 1.5 * CH * 0.9 / dist
                if size < 4 then size = 4 elseif size > 44 then size = 44 end
                local a = o.alpha
                local fin, fout = (s - hs) / PATH_FADE_IN, (endS - s) / 5
                if fin < 1 then a = a * fin end
                if fout < 1 then a = a * fout end
                dot(o, sx, sy, size * 2.3, o.r2 or o.r, o.g2 or o.g, o.b2 or o.b, 0.35 * a)
                dot(o, sx, sy, size, 1, 1, 1, 0.9 * a)
            end
            s = s + gap
        end
    end
    hidePool(o._strips); hidePool(o._cells); hidePool(o._dots)
    return true
end

-- points: { {x=,y=,z=} | {x,y,z}, ... } in walking order.
-- opts: PATH_DEFAULTS, plus  at = fn -> the character's x, y, z (without it the
--       whole route is drawn from its first point), alpha, maxDistance, tag, los.
-- Returns a handle: :SetPoints(points)  :Set(opts)  :Remove()  :Progress()
function MeshDraw:AddPath(points, opts)
    opts = opts or {}
    caps(self)
    if not MeshDraw.VERTEX_OFFSET then return nil end
    local D = self.PATH_DEFAULTS
    local path = { x = {}, y = {}, z = {}, s = {}, n = 0, start = 1, headS = 0, total = 0 }
    pathLoad(path, points)
    if path.n < 2 then return nil end
    -- A copy: the caller's table is not ours to fill in, and this one is kept --
    -- Set() adds to it, and the moving parts are rebuilt from it.
    local given = opts
    opts = {}
    for k, v in pairs(given) do opts[k] = v end
    for _, knob in ipairs(self.PATH_KNOBS) do
        if opts[knob.key] == nil then opts[knob.key] = self:PathValue(knob.key) end
    end

    local function make(paint, under, always)
        local o = setmetatable({
            paint = paint, always = always, wide = true, under = under, path = path, _knobs = D,
            scale = 1, yaw = 0, spin = 0, bob = 0, bobSpeed = 1.7, lift = 0, phase = 0,
            r = D.color[1], g = D.color[2], b = D.color[3], alpha = 0.85,
            r2 = D.color2[1], g2 = D.color2[2], b2 = D.color2[3],
            er = 1, eg = 1, eb = 1, ea = 1, thick = 1, outline = false,
            maxDistance = 250,
            _visible = false, _dirty = true, _drawnAt = -1,
        }, Object)
        for key, value in pairs(D) do
            if key ~= "color" and key ~= "color2" and key ~= "marker" then o[key] = value end
        end
        local spare = self._freeOrbit and table.remove(self._freeOrbit)
        if spare then
            o._frame, o._strips, o._cells, o._dots = spare.frame, spare.strips, spare.cells, spare.dots
        else
            o._frame = CreateFrame("Frame", nil, self:Canvas())
            o._frame:SetAllPoints(self._canvas)
            o._strips, o._cells, o._dots = { n = 0 }, { n = 0 }, { n = 0 }
        end
        o._frame:Hide()
        o.shape = { cz = 0, radius = 1, defaults = {} }
        o.x, o.y, o.z = path.x[1], path.y[1], path.z[1]
        applyOpts(o, opts)
        self._objects[#self._objects + 1] = o
        return o
    end

    local group = { path = path }
    local library = self
    group.ribbon = make(paintPath, 2, false)

    -- THE MOVING PARTS AND THE MARKER COME AND GO with their settings, so that
    -- a path with no orbs and no sparks has no per-frame object at all.
    local function wantMarker()
        local m = opts.marker
        if m == true then m = library.PATH_MARKER_SHAPE end
        return (m and library._shapes[m]) and m or nil
    end
    function group:_parts()
        local moving = opts.flow or opts.sparks
        if moving and not self.flow then
            self.flow = make(paintFlow, 1, true)
        elseif not moving and self.flow then
            self.flow:Remove()
            self.flow = nil
        end
        local m = wantMarker()
        if self.marker and (not m or self.marker.shape.name ~= m) then
            self.marker:Remove()
            self.marker = nil
        end
        if m and not self.marker and path.n >= 1 then
            local D = library.PATH_DEFAULTS
            self.marker = library:Add(m, {
                x = path.x[path.n], y = path.y[path.n],
                z = path.z[path.n] + (opts.markerLift or D.markerLift or 0),
                color = opts.markerColor or D.markerColor,
                scale = opts.markerScale or 0.8, tag = opts.tag, los = opts.los,
            })
        end
        library:_arm()
    end
    group:_parts()
    self._paths = self._paths or {}
    self._paths[#self._paths + 1] = group

    function group:SetPoints(newPoints)
        pathLoad(path, newPoints)
        self.ribbon._dirty = true
        if self.marker and path.n >= 1 then
            self.marker:Move(path.x[path.n], path.y[path.n], path.z[path.n]
                + (opts.markerLift or library.PATH_DEFAULTS.markerLift or 0))
        end
        return path.n >= 2
    end
    function group:Set(o2)
        for k, v in pairs(o2) do opts[k] = v end       -- what the parts are rebuilt from
        self.ribbon:Set(o2)
        if self.flow then self.flow:Set(o2) end
        self:_parts()
        return self
    end
    function group:Remove()
        self.ribbon:Remove()
        if self.flow then self.flow:Remove() end
        if self.marker then self.marker:Remove() end
        self.flow, self.marker = nil, nil
        local paths = library._paths
        for i = #paths, 1, -1 do
            if paths[i] == self then table.remove(paths, i) end
        end
    end
    -- yards walked, yards in all
    function group:Progress() return path.headS, path.total end
    return group
end

-- A sample route to look at: an S-bend from the character's feet, forty yards
-- ahead, on the level it is standing on. The pulses and the fade need a
-- character position, so it follows the real one -- walk it and it shortens.
function MeshDraw:PreviewPath(on)
    self:Clear("path:preview")
    if not on then return false end
    local x, y, z, fx, fy = playerFront()
    if not x then return false end
    local pos = AA.Host.ObjectPosition
    local points = {}
    for i = 0, 16 do
        local ahead = i * 2.6
        local side = sin(i / 16 * TWO_PI) * 4.5
        points[#points + 1] = { x = x + fx * ahead - fy * side, y = y + fy * ahead + fx * side, z = z }
    end
    return self:AddPath(points, {
        tag = "path:preview",
        at = function()
            local ok, px, py, pz = pcall(pos, "player")
            if ok then return px, py, pz end
        end,
    }) ~= nil
end

function MeshDraw:PreviewingPath()
    for _, o in ipairs(self._objects) do
        if o.tag == "path:preview" then return true end
    end
    return false
end

-- === PREVIEWS: EVERY SHAPE AND ORBIT, ONE AT A TIME ======================
local PREVIEW_AHEAD, PREVIEW_GAP = 7, 3.6

function playerFront()
    local pos = AA.Host.ObjectPosition
    if type(pos) ~= "function" then return nil end
    local ok, x, y, z = pcall(pos, "player")
    x, y, z = num(x), num(y), num(z)
    if not (ok and x and y and z) then return nil end
    local facing = 0
    pcall(function()
        local f = num((AA.Host.ObjectRotation or AA.Host.ObjectFacing)("player"))
        if f then facing = f end
    end)
    return x, y, z, cos(facing), sin(facing)
end

local function tagged(tag)
    for _, o in ipairs(MeshDraw._objects) do
        if o.tag == tag then return true end
    end
    return false
end

-- Put one shape up in front of the character, or take it down.
function MeshDraw:Preview(name, on)
    local tag = "preview:" .. tostring(name)
    self:Clear(tag)
    if not on or not self._shapes[name] then return false end
    local x, y, z, fx, fy = playerFront()
    if not x then return false end
    local names = self:Shapes()
    local slot = 1
    for i, n in ipairs(names) do if n == name then slot = i end end
    local side = (slot - (#names + 1) / 2) * PREVIEW_GAP
    return self:Add(name, {
        x = x + fx * PREVIEW_AHEAD - fy * side, y = y + fy * PREVIEW_AHEAD + fx * side, z = z,
        tag = tag,
    }) ~= nil
end

function MeshDraw:Previewing(name) return tagged("preview:" .. tostring(name)) end

-- THE THREE ORBITS. `where` is what each circles; `opts` its look. A NEGATIVE
-- speed runs it the other way -- the knob on the page is the size of the speed,
-- and the direction stays the orbit's own.
MeshDraw.ORBITS = {
    { id = "inner", label = "Inner orbit (gold)", where = "feet",
      opts = { radius = 3.0, speed = 1.7, count = 2, tail = 2.2, sparks = 5,
               color = { 1.0, 0.72, 0.15 }, color2 = { 1.0, 0.3, 0.05 } } },
    { id = "outer", label = "Outer orbit (teal)", where = "feet",
      opts = { radius = 5.5, speed = -1.0, count = 2, tail = 1.6, sparks = 5,
               color = { 0.35, 0.95, 0.85 }, color2 = { 0.2, 0.45, 1.0 } } },
    { id = "atom", label = "Atom (purple, three rings)", where = "chest", atom = true,
      opts = { radius = 2.0, speed = 2.4, count = 1, tail = 2.6, sparks = 3, width = 0.12, lift = 0,
               color = { 0.8, 0.6, 1.0 }, color2 = { 0.4, 0.5, 1.0 } } },
}
-- What the page offers for each. `count` is the comets on the ring.
MeshDraw.ORBIT_KNOBS = {
    { key = "count",  label = "Comets",       min = 1,   max = 5,  step = 1,   fmt = "%d" },
    { key = "radius", label = "Radius",       min = 1,   max = 12, step = 0.5, fmt = "%.1f yd" },
    { key = "speed",  label = "Speed",        min = 0.2, max = 6,  step = 0.2, fmt = "%.1f" },
    { key = "tail",   label = "Trail length", min = 0.4, max = 5,  step = 0.2, fmt = "%.1f" },
    { key = "sparks", label = "Sparks",       min = 0,   max = 10, step = 1,   fmt = "%d" },
}

local function orbitPreset(id)
    for _, p in ipairs(MeshDraw.ORBITS) do
        if p.id == id then return p end
    end
end

-- The knob's value: the profile's, else the orbit's own. Speed is its SIZE.
function MeshDraw:OrbitValue(id, key)
    local p = orbitPreset(id)
    if not p then return nil end
    local v = p.opts[key]
    if key == "speed" and type(v) == "number" then v = math.abs(v) end
    if AA.Config and AA.Config.Get then
        local ok, got = pcall(AA.Config.Get, AA.Config, "draw.orbit." .. id .. "." .. key, v)
        if ok and type(got) == "number" then v = got end
    end
    return v
end

-- Set a knob: saved, and applied to that orbit at once if it is up.
function MeshDraw:SetOrbitValue(id, key, value)
    local p = orbitPreset(id)
    value = tonumber(value)
    if not (p and value) then return false end
    if AA.Config and AA.Config.Set then pcall(AA.Config.Set, AA.Config, "draw.orbit." .. id .. "." .. key, value) end
    local tag = "orbit:" .. id
    for _, o in ipairs(self._objects) do
        if o.tag == tag then
            local v = value
            if key == "speed" then v = value * ((o.speed < 0) and -1 or 1) end
            o:Set({ [key] = v })
        end
    end
    return true
end

function MeshDraw:PreviewingOrbit(id) return tagged("orbit:" .. tostring(id)) end

-- Put one of the three orbits up round the character (it follows), or take it down.
function MeshDraw:PreviewOrbit(id, on)
    local p = orbitPreset(id)
    local tag = "orbit:" .. tostring(id)
    self:Clear(tag)
    if not (on and p) then return false end
    local pos = AA.Host.ObjectPosition
    if type(pos) ~= "function" then return false end
    local lift = (p.where == "chest") and 1.3 or 0
    local function where()
        local ok, x, y, z = pcall(pos, "player")
        z = num(z)
        if ok and z then return x, y, z + lift end
    end
    local opts = { at = where, tag = tag }
    for k, v in pairs(p.opts) do opts[k] = v end
    for _, knob in ipairs(self.ORBIT_KNOBS) do
        local v = self:OrbitValue(id, knob.key)
        if v ~= nil then opts[knob.key] = v end
    end
    -- OrbitValue answers the size of the speed; the direction is the orbit's own.
    if (p.opts.speed or 0) < 0 then opts.speed = -opts.speed end
    if p.atom then return self:AddAtom(opts) ~= nil end
    return self:AddOrbit(opts) ~= nil
end

-- Everything at once: /aamesh, /aamesh orbit.
function MeshDraw:DemoOrbits(on)
    for _, p in ipairs(self.ORBITS) do self:PreviewOrbit(p.id, on ~= false) end
end

function MeshDraw:Demo(on)
    local names = self:Shapes()
    for _, name in ipairs(names) do self:Preview(name, on ~= false) end
    return (on ~= false) and #names or 0
end

pcall(function()

    MeshDraw.Command = function(msg)  -- not a slash command; reach it from the agent bridge
        msg = (msg or ""):lower()
        if msg == "off" then
            MeshDraw:Demo(false)
            MeshDraw:DemoOrbits(false)
            MeshDraw:PreviewPath(false)
        elseif msg == "path" then
            local on = not MeshDraw:PreviewingPath()
            MeshDraw:PreviewPath(on)
            print("[AA] MeshDraw: sample path " .. (on and "placed in front of you -- walk along it." or "removed."))
        elseif msg == "orbit" or msg == "orbits" then
            MeshDraw:DemoOrbits(true)
            print("[AA] MeshDraw: orbits placed round you. /aamesh off to clear.")
        elseif msg == "los" then
            local on = not MeshDraw._losNow
            MeshDraw.LOS = on
            MeshDraw:SettingsChanged()
            print("[AA] MeshDraw: line of sight " .. (on and "ON -- shapes your character cannot see are hidden."
                or "OFF for this session -- shapes show through walls. It is on again after a reload."))
        elseif msg == "stats" then
            local s = MeshDraw:Stats()
            print(string.format("[AA] MeshDraw: %.2f ms/frame (budget %.1f), %d objects, %d drawn, "
                .. "%d held (camera still), %d skipped (over budget), %d still, %d culled, "
                .. "%d out of sight (los %s), %d faces, %d lines",
                s.ms, s.budget, s.objects, s.drawn, s.held, s.skipped, s.still, s.culled,
                s.unseen, s.los and "on" or "off", s.faces, s.lines))
        else
            print("[AA] MeshDraw: " .. MeshDraw:Demo(true) .. " shapes placed in front of you. "
                .. "/aamesh orbit for orbits, /aamesh los to hide what is out of sight, "
                .. "/aamesh off to clear, /aamesh stats for the cost.")
        end
    end
end)

AA.MeshDraw = MeshDraw
return MeshDraw
