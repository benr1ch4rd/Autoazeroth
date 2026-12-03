--[[
    aalib/shapes.lua -- Predefined Drawing Shapes for the host
    =========================================================
    Shape primitives that project 3D world positions to 2D screen space
    using WorldToScreen(). Can optionally wrap LibDraw if available.

    Usage:
        local Vec3, Shapes, Colors = Host:Require('/scripts/aalib')
        local pos = Vec3(ObjectPosition("player"))

        -- Draw a circle around the player
        Shapes.circle(pos, 3, Colors.Green, 1.5)

        -- Draw a line from player to target
        local target = Vec3(ObjectPosition("target"))
        Shapes.line(pos, target, Colors.Red, 2)

        -- Draw an arrow
        Shapes.arrow(pos, target, Colors.Yellow, 2, 0.3)

    Internals:
        All shapes use WorldToScreen() for 3D->2D projection.
        If LibDraw is available (Host.Utils.Draw), shapes can
        optionally render using it for persistent overlays.
]]

local Vec3 = nil  -- lazy loaded from init.lua
local backend = nil

local function colorOrDefault(color)
    return color or { r = 1, g = 1, b = 1, a = 1 }
end

local function setBackendColor(color)
    if not backend or not backend.setColor then return end
    local c = colorOrDefault(color)
    backend.setColor(c)
end

local function toRawChannel(value)
    if value == nil then return 255 end
    if value <= 1 then
        return math.floor(value * 255 + 0.5)
    end
    return value
end

---------------------------------------------------------------------------
-- Internal helpers
---------------------------------------------------------------------------

local function ensureVec3(v)
    if Vec3 then return v end
    -- fallback: treat as table {x, y, z}
    return v
end

--- Check if a world position is on screen, return screen coords or nil
local function toScreen(pos)
    local x, y = WorldToScreen(pos.x or pos[1], pos.y or pos[2], pos.z or pos[3])
    if x and y then
        return x, y
    end
    return nil, nil
end

--- WoW SetClampedTextureColor works with 0-1 RGBA
local function applyColor(color)
    -- Color is {r, g, b, a} table with 0-1 values
    -- This is a no-op helper; actual rendering depends on the draw backend
end

---------------------------------------------------------------------------
-- Shape definitions
---------------------------------------------------------------------------

local Shapes = {}

---------------------------------------------------------------------------
-- Primitives
---------------------------------------------------------------------------

--- Draw a point (small dot) at a world position
--- @param pos Vec3|table  World position {x, y, z}
--- @param color table     Color {r, g, b, a}
--- @param size number     Dot size in pixels (default 4)
function Shapes.point(pos, color, size)
    size = size or 4
    if backend and backend.point then
        setBackendColor(color)
        backend.point(pos, size)
        return true
    end
    local sx = toScreen(pos)
    if not sx then return false end
    return true
end

--- Draw a line between two world positions
--- @param from Vec3|table  Start position
--- @param to Vec3|table    End position
--- @param color table       Color {r, g, b, a}
--- @param thickness number  Line thickness in pixels (default 2)
function Shapes.line(from, to, color, thickness)
    thickness = thickness or 2
    if backend and backend.line then
        setBackendColor(color)
        backend.line(from, to, thickness)
        return true
    end
    local x1, y1 = toScreen(from)
    local x2, y2 = toScreen(to)
    if not x1 or not x2 then return false end
    return true
end

--- Draw a line with fade-out from start to end
function Shapes.lineFade(from, to, color, thickness)
    thickness = thickness or 2
    if backend and backend.line then
        local dx = to.x - from.x
        local dy = to.y - from.y
        local dz = to.z - from.z
        local segments = 8
        for i = 0, segments - 1 do
            local t1 = i / segments
            local t2 = (i + 1) / segments
            local p1 = {
                x = from.x + dx * t1,
                y = from.y + dy * t1,
                z = from.z + dz * t1,
            }
            local p2 = {
                x = from.x + dx * t2,
                y = from.y + dy * t2,
                z = from.z + dz * t2,
            }
            local fadeColor = { r = color.r, g = color.g, b = color.b, a = color.a * (1 - t1) }
            setBackendColor(fadeColor)
            backend.line(p1, p2, thickness)
        end
        return true
    end
    local x1, y1 = toScreen(from)
    local x2, y2 = toScreen(to)
    if not x1 or not x2 then return false end
    local segments = 8
    for i = 0, segments - 1 do
        local t1 = i / segments
        local t2 = (i + 1) / segments
        local sx1 = x1 + (x2 - x1) * t1
        local sy1 = y1 + (y2 - y1) * t1
        local sx2 = x1 + (x2 - x1) * t2
        local sy2 = y1 + (y2 - y1) * t2
        local fadeColor = {r = color.r, g = color.g, b = color.b, a = color.a * (1 - t1)}
        applyColor(fadeColor)
    end
    return true
end

---------------------------------------------------------------------------
-- Polygon / Circle
---------------------------------------------------------------------------

--- Generate circle points in world space at a given height
--- @param center Vec3|table  Center world position
--- @param radius number      Radius in yards
--- @param segments number    Number of segments (default 32)
--- @param flat boolean       If true, circle is on the XZ (horizontal) plane (default true)
--- @return table             Array of {x, y, z} world positions
function Shapes.circlePoints(center, radius, segments, flat)
    radius = radius or 3
    segments = segments or 32
    flat = flat ~= false
    local points = {}
    for i = 0, segments do
        local angle = (i / segments) * math.pi * 2
        local dx = math.cos(angle) * radius
        local dz = math.sin(angle) * radius
        if flat then
            -- Horizontal circle (XZ plane at center's Z height)
            table.insert(points, {
                x = center.x + dx,
                y = center.y + dz,  -- WoW: Y is the other horizontal axis
                z = center.z
            })
        else
            -- Vertical circle (XY plane)
            table.insert(points, {
                x = center.x + dx,
                y = center.y + math.sin(angle) * radius,
                z = center.z
            })
        end
    end
    return points
end

--- Draw a circle at a world position
--- @param center Vec3|table  Center world position
--- @param radius number      Radius in yards
--- @param color table        Color {r, g, b, a}
--- @param thickness number   Line thickness (default 2)
--- @param segments number    Resolution (default 32)
function Shapes.circle(center, radius, color, thickness, segments)
    thickness = thickness or 2
    segments = segments or 32
    local points = Shapes.circlePoints(center, radius, segments, true)
    for i = 1, #points - 1 do
        Shapes.line(points[i], points[i + 1], color, thickness)
    end
    return true
end

--- Draw a filled circle (approximated with filled polygon segments)
function Shapes.circleFilled(center, radius, color, segments)
    segments = segments or 32
    local points = Shapes.circlePoints(center, radius, segments, true)
    if backend and backend.triangle then
        setBackendColor(color)
        for i = 1, #points - 1 do
            backend.triangle(center, points[i], points[i + 1], color)
        end
        return true
    end
    local centerX = toScreen(center)
    if not centerX then return false end
    return true
end

--- Draw an arc (partial circle)
--- @param center Vec3|table  Center world position
--- @param radius number      Radius in yards
--- @param startAngle number  Start angle in radians
--- @param endAngle number    End angle in radians
--- @param color table        Color {r, g, b, a}
--- @param thickness number   Line thickness (default 2)
--- @param segments number    Resolution (default 24)
function Shapes.arc(center, radius, startAngle, endAngle, color, thickness, segments)
    thickness = thickness or 2
    segments = segments or 24
    local points = {}
    for i = 0, segments do
        local t = i / segments
        local angle = startAngle + (endAngle - startAngle) * t
        local dx = math.cos(angle) * radius
        local dz = math.sin(angle) * radius
        table.insert(points, {
            x = center.x + dx,
            y = center.y + dz,
            z = center.z
        })
    end
    for i = 1, #points - 1 do
        Shapes.line(points[i], points[i + 1], color, thickness)
    end
    return true
end

---------------------------------------------------------------------------
-- Arrow
---------------------------------------------------------------------------

--- Draw an arrow from one world position to another
--- @param from Vec3|table  Start position
--- @param to Vec3|table    End position
--- @param color table       Color {r, g, b, a}
--- @param thickness number  Line thickness (default 2)
--- @param headSize number   Arrow head size ratio (default 0.2)
function Shapes.arrow(from, to, color, thickness, headSize)
    thickness = thickness or 2
    headSize = headSize or 0.2
    -- Main line
    Shapes.line(from, to, color, thickness)
    -- Arrow head
    local dx = to.x - from.x
    local dy = to.y - from.y
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 0.01 then return true end
    local headLen = len * headSize
    local ux, uy = dx / len, dy / len  -- unit direction
    -- Two head wings
    local wing1 = {
        x = to.x - ux * headLen + uy * headLen * 0.5,
        y = to.y - uy * headLen - ux * headLen * 0.5,
        z = to.z
    }
    local wing2 = {
        x = to.x - ux * headLen - uy * headLen * 0.5,
        y = to.y - uy * headLen + ux * headLen * 0.5,
        z = to.z
    }
    Shapes.line(wing1, to, color, thickness)
    Shapes.line(wing2, to, color, thickness)
    return true
end

---------------------------------------------------------------------------
-- Rectangle / Box
---------------------------------------------------------------------------

--- Draw a rectangle on the ground (horizontal plane)
--- @param center Vec3|table  Center world position
--- @param width number       Width in yards (X axis)
--- @param depth number       Depth in yards (Y axis)
--- @param color table        Color {r, g, b, a}
--- @param thickness number   Line thickness (default 2)
function Shapes.rect(center, width, depth, color, thickness)
    thickness = thickness or 2
    local hw, hd = width / 2, depth / 2
    local corners = {
        { x = center.x - hw, y = center.y - hd, z = center.z },
        { x = center.x + hw, y = center.y - hd, z = center.z },
        { x = center.x + hw, y = center.y + hd, z = center.z },
        { x = center.x - hw, y = center.y + hd, z = center.z },
        { x = center.x - hw, y = center.y - hd, z = center.z },  -- close
    }
    for i = 1, #corners - 1 do
        Shapes.line(corners[i], corners[i + 1], color, thickness)
    end
    return true
end

--- Draw a 3D box (wireframe) in world space
--- @param center Vec3|table  Center world position
--- @param width number       Width (X axis)
--- @param depth number       Depth (Y axis)
--- @param height number      Height (Z axis)
--- @param color table        Color {r, g, b, a}
--- @param thickness number   Line thickness (default 2)
function Shapes.box(center, width, depth, height, color, thickness)
    thickness = thickness or 2
    local hw, hd, hh = width / 2, depth / 2, height / 2
    -- Bottom face
    local b = center.z - hh
    local t = center.z + hh
    local bottom = {
        { x = center.x - hw, y = center.y - hd, z = b },
        { x = center.x + hw, y = center.y - hd, z = b },
        { x = center.x + hw, y = center.y + hd, z = b },
        { x = center.x - hw, y = center.y + hd, z = b },
    }
    local top = {
        { x = center.x - hw, y = center.y - hd, z = t },
        { x = center.x + hw, y = center.y - hd, z = t },
        { x = center.x + hw, y = center.y + hd, z = t },
        { x = center.x - hw, y = center.y + hd, z = t },
    }
    -- Draw bottom face
    for i = 1, 4 do
        Shapes.line(bottom[i], bottom[i % 4 + 1], color, thickness)
    end
    -- Draw top face
    for i = 1, 4 do
        Shapes.line(top[i], top[i % 4 + 1], color, thickness)
    end
    -- Draw vertical edges
    for i = 1, 4 do
        Shapes.line(bottom[i], top[i], color, thickness)
    end
    return true
end

---------------------------------------------------------------------------
-- Cone / Wedge
---------------------------------------------------------------------------

--- Draw a cone (wedge/facing indicator)
--- @param origin Vec3|table  Origin world position
--- @param facing number      Facing in radians
--- @param length number      Cone length in yards
--- @param halfAngle number   Half-angle of cone in radians
--- @param color table        Color {r, g, b, a}
--- @param thickness number   Line thickness (default 2)
--- @param segments number    Resolution (default 16)
function Shapes.cone(origin, facing, length, halfAngle, color, thickness, segments)
    thickness = thickness or 2
    segments = segments or 16
    local startAngle = facing - halfAngle
    local endAngle = facing + halfAngle
    local points = {}
    for i = 0, segments do
        local t = i / segments
        local angle = startAngle + (endAngle - startAngle) * t
        table.insert(points, {
            x = origin.x + math.cos(angle) * length,
            y = origin.y + math.sin(angle) * length,
            z = origin.z
        })
    end
    -- Left edge
    Shapes.line(origin, points[1], color, thickness)
    -- Right edge
    Shapes.line(origin, points[#points], color, thickness)
    -- Arc
    for i = 1, #points - 1 do
        Shapes.line(points[i], points[i + 1], color, thickness)
    end
    return true
end

---------------------------------------------------------------------------
-- Cross / Marker
---------------------------------------------------------------------------

--- Draw a crosshair at a world position
--- @param pos Vec3|table   World position
--- @param size number      Cross arm length in yards (default 1)
--- @param color table      Color {r, g, b, a}
--- @param thickness number Line thickness (default 2)
function Shapes.cross(pos, size, color, thickness)
    thickness = thickness or 2
    size = size or 1
    local arms = {
        { x = pos.x - size, y = pos.y, z = pos.z },
        { x = pos.x + size, y = pos.y, z = pos.z },
        { x = pos.x, y = pos.y - size, z = pos.z },
        { x = pos.x, y = pos.y + size, z = pos.z },
    }
    Shapes.line(arms[1], arms[2], color, thickness)
    Shapes.line(arms[3], arms[4], color, thickness)
    return true
end

--- Draw an X marker at a world position
--- @param pos Vec3|table   World position
--- @param size number      X arm length in yards (default 1)
--- @param color table      Color {r, g, b, a}
--- @param thickness number Line thickness (default 2)
function Shapes.xMarker(pos, size, color, thickness)
    thickness = thickness or 2
    size = size or 1
    Shapes.line(
        { x = pos.x - size, y = pos.y - size, z = pos.z },
        { x = pos.x + size, y = pos.y + size, z = pos.z },
        color, thickness
    )
    Shapes.line(
        { x = pos.x + size, y = pos.y - size, z = pos.z },
        { x = pos.x - size, y = pos.y + size, z = pos.z },
        color, thickness
    )
    return true
end

---------------------------------------------------------------------------
-- Ring (double circle)
---------------------------------------------------------------------------

--- Draw a ring (two concentric circles)
--- @param center Vec3|table  Center world position
--- @param outerRadius number Outer radius in yards
--- @param innerRadius number Inner radius in yards
--- @param color table        Color {r, g, b, a}
--- @param thickness number   Line thickness (default 2)
--- @param segments number    Resolution (default 32)
function Shapes.ring(center, outerRadius, innerRadius, color, thickness, segments)
    Shapes.circle(center, outerRadius, color, thickness, segments)
    Shapes.circle(center, innerRadius, color, thickness, segments)
    -- Connect with radial lines
    local outerPts = Shapes.circlePoints(center, outerRadius, 8, true)
    for i = 1, #outerPts - 1 do
        local angle = (i - 1) / (#outerPts - 1) * math.pi * 2
        local innerPt = {
            x = center.x + math.cos(angle) * innerRadius,
            y = center.y + math.sin(angle) * innerRadius,
            z = center.z
        }
        Shapes.line(outerPts[i], innerPt, color, thickness)
    end
    return true
end

---------------------------------------------------------------------------
-- Dotted circle
---------------------------------------------------------------------------

--- Draw a dashed/dotted circle
--- @param center Vec3|table  Center world position
--- @param radius number      Radius in yards
--- @param color table        Color {r, g, b, a}
--- @param thickness number   Line thickness (default 2)
--- @param segments number    Total segments (default 32)
--- @param dashRatio number   Ratio of on/off (default 0.5 = 50% on)
function Shapes.dashedCircle(center, radius, color, thickness, segments, dashRatio)
    segments = segments or 32
    dashRatio = dashRatio or 0.5
    local allPoints = Shapes.circlePoints(center, radius, segments, true)
    local drawing = true
    local dashLen = math.max(1, math.floor(segments * dashRatio))
    local gapLen = math.max(1, segments - dashLen)
    local counter = 0
    local segmentLength = dashLen

    for i = 1, #allPoints - 1 do
        if drawing then
            Shapes.line(allPoints[i], allPoints[i + 1], color, thickness)
        end
        counter = counter + 1
        if counter >= segmentLength then
            counter = 0
            drawing = not drawing
            segmentLength = drawing and dashLen or gapLen
        end
    end
    return true
end

---------------------------------------------------------------------------
-- Sphere outline (3 circles at 90 deg intervals)
---------------------------------------------------------------------------

--- Draw a sphere outline (3 orthogonal great circles)
--- @param center Vec3|table  Center world position
--- @param radius number      Radius in yards
--- @param color table        Color {r, g, b, a}
--- @param thickness number   Line thickness (default 2)
--- @param segments number    Resolution (default 24)
function Shapes.sphere(center, radius, color, thickness, segments)
    segments = segments or 24
    -- Horizontal circle
    Shapes.circle(center, radius, color, thickness, segments)
    -- Vertical circle (along X axis)
    local vertPoints = {}
    for i = 0, segments do
        local angle = (i / segments) * math.pi * 2
        table.insert(vertPoints, {
            x = center.x + math.cos(angle) * radius,
            y = center.y,
            z = center.z + math.sin(angle) * radius
        })
    end
    for i = 1, #vertPoints - 1 do
        Shapes.line(vertPoints[i], vertPoints[i + 1], color, thickness)
    end
    -- Vertical circle (along Y axis)
    local vertPoints2 = {}
    for i = 0, segments do
        local angle = (i / segments) * math.pi * 2
        table.insert(vertPoints2, {
            x = center.x,
            y = center.y + math.cos(angle) * radius,
            z = center.z + math.sin(angle) * radius
        })
    end
    for i = 1, #vertPoints2 - 1 do
        Shapes.line(vertPoints2[i], vertPoints2[i + 1], color, thickness)
    end
    return true
end

---------------------------------------------------------------------------
-- Path visualization
---------------------------------------------------------------------------

--- Draw a path (array of world positions) as a connected line
--- @param path table         Array of {x, y, z} world positions
--- @param color table        Color {r, g, b, a}
--- @param thickness number   Line thickness (default 2)
--- @param drawPoints boolean Draw dots at each waypoint (default false)
--- @param pointColor table   Color for waypoint dots (default same as line)
function Shapes.path(path, color, thickness, drawPoints, pointColor)
    thickness = thickness or 2
    pointColor = pointColor or color
    if #path < 2 then return false end
    for i = 1, #path - 1 do
        Shapes.line(path[i], path[i + 1], color, thickness)
    end
    if drawPoints then
        for i = 1, #path do
            Shapes.point(path[i], pointColor, 3)
        end
    end
    return true
end

--- Draw a path with color gradient from start to end
function Shapes.pathGradient(path, colorFrom, colorTo, thickness)
    thickness = thickness or 2
    if #path < 2 then return false end
    for i = 1, #path - 1 do
        local t = i / (#path - 1)
        local r = colorFrom.r + (colorTo.r - colorFrom.r) * t
        local g = colorFrom.g + (colorTo.g - colorFrom.g) * t
        local b = colorFrom.b + (colorTo.b - colorFrom.b) * t
        local a = colorFrom.a + (colorTo.a - colorFrom.a) * t
        Shapes.line(path[i], path[i + 1], {r = r, g = g, b = b, a = a}, thickness)
    end
    return true
end

---------------------------------------------------------------------------
-- Text / Labels (screen-space)
---------------------------------------------------------------------------

--- Draw text at a world position (projects to screen)
--- @param pos Vec3|table   World position
--- @param text string      Text to display
--- @param color table      Color {r, g, b, a}
--- @param size number      Font size (default 12)
--- @param offsetY number   Vertical pixel offset (default 0)
function Shapes.text(pos, text, color, size, offsetY)
    size = size or 12
    offsetY = offsetY or 0
    if backend and backend.text then
        setBackendColor(color)
        backend.text(pos, text, size, offsetY)
        return true
    end
    local sx, sy = toScreen(pos)
    if not sx then return false end
    return true
end

--- Draw a label with background at a world position
function Shapes.label(pos, text, color, bgColor, size)
    bgColor = bgColor or {r = 0, g = 0, b = 0, a = 0.6}
    if backend and backend.text then
        setBackendColor(color)
        backend.text(pos, text, size or 12, 0)
        return true
    end
    local sx, sy = toScreen(pos)
    if not sx then return false end
    return true
end

---------------------------------------------------------------------------
-- Beam / Cylinder
---------------------------------------------------------------------------

--- Draw a beam (cylinder) between two positions
--- @param from Vec3|table  Start position
--- @param to Vec3|table    End position
--- @param radius number    Beam radius in yards (default 1)
--- @param color table      Color {r, g, b, a}
--- @param segments number  Resolution (default 16)
function Shapes.beam(from, to, radius, color, segments)
    radius = radius or 1
    segments = segments or 16
    local dx, dy, dz = to.x - from.x, to.y - from.y, to.z - from.z
    local len = math.sqrt(dx * dx + dy * dy + dz * dz)
    if len < 0.01 then return false end
    -- Draw circles at both ends
    Shapes.circle(from, radius, color, 1, segments)
    Shapes.circle(to, radius, color, 1, segments)
    -- Connect with lines
    local fromPts = Shapes.circlePoints(from, radius, segments, true)
    local toPts = Shapes.circlePoints(to, radius, segments, true)
    for i = 1, #fromPts - 1 do
        Shapes.line(fromPts[i], toPts[i], color, 1)
    end
    return true
end

---------------------------------------------------------------------------
-- Triangle
---------------------------------------------------------------------------

--- Draw a triangle from 3 world positions
function Shapes.triangle(p1, p2, p3, color, thickness)
    thickness = thickness or 2
    Shapes.line(p1, p2, color, thickness)
    Shapes.line(p2, p3, color, thickness)
    Shapes.line(p3, p1, color, thickness)
    return true
end

--- Draw a filled triangle
function Shapes.triangleFilled(p1, p2, p3, color)
    if backend and backend.triangle then
        setBackendColor(color)
        backend.triangle(p1, p2, p3, color)
        return true
    end
    local sx1, sy1 = toScreen(p1)
    local sx2, sy2 = toScreen(p2)
    local sx3, sy3 = toScreen(p3)
    if not sx1 or not sx2 or not sx3 then return false end
    return true
end

---------------------------------------------------------------------------
-- Polygon (arbitrary vertices)
---------------------------------------------------------------------------

--- Draw a polygon from an array of world positions
function Shapes.polygon(points, color, thickness, closed)
    thickness = thickness or 2
    closed = closed ~= false
    if #points < 2 then return false end
    for i = 1, #points - 1 do
        Shapes.line(points[i], points[i + 1], color, thickness)
    end
    if closed and #points > 2 then
        Shapes.line(points[#points], points[1], color, thickness)
    end
    return true
end

---------------------------------------------------------------------------
-- Star
---------------------------------------------------------------------------

--- Draw a star at a world position
--- @param center Vec3|table  Center position
--- @param outerRadius number  Outer point radius in yards
--- @param innerRadius number  Inner point radius in yards
--- @param points number       Number of star points (default 5)
--- @param color table         Color {r, g, b, a}
--- @param thickness number    Line thickness (default 2)
function Shapes.star(center, outerRadius, innerRadius, points, color, thickness)
    points = points or 5
    thickness = thickness or 2
    local verts = {}
    for i = 0, points * 2 - 1 do
        local angle = (i / (points * 2)) * math.pi * 2 - math.pi / 2
        local r = (i % 2 == 0) and outerRadius or innerRadius
        table.insert(verts, {
            x = center.x + math.cos(angle) * r,
            y = center.y + math.sin(angle) * r,
            z = center.z
        })
    end
    return Shapes.polygon(verts, color, thickness, true)
end

---------------------------------------------------------------------------
-- WoW-specific shapes
---------------------------------------------------------------------------

--- Draw a facing cone (for NPCs/player facing direction)
--- @param obj number        Host object identifier
--- @param length number     Cone length in yards
--- @param halfAngle number  Half-angle in radians (default math.pi / 6 = 30 deg)
--- @param color table       Color {r, g, b, a}
--- @param thickness number  Line thickness (default 2)
function Shapes.facingCone(obj, length, halfAngle, color, thickness)
    halfAngle = halfAngle or math.pi / 6
    local ox, oy, oz = ObjectPosition(obj)
    local facing = ObjectFacing(obj)
    return Shapes.cone(
        { x = ox, y = oy, z = oz },
        facing, length, halfAngle,
        color, thickness
    )
end

--- Draw a range circle around an object
--- @param obj number        Host object identifier
--- @param range number      Range in yards
--- @param color table       Color {r, g, b, a}
--- @param thickness number  Line thickness (default 2)
function Shapes.rangeCircle(obj, range, color, thickness)
    local ox, oy, oz = ObjectPosition(obj)
    return Shapes.circle(
        { x = ox, y = oy, z = oz },
        range, color, thickness
    )
end

--- Draw a line from player to a target with distance label
--- @param obj number        Host object identifier
--- @param color table       Color {r, g, b, a}
--- @param thickness number  Line thickness (default 2)
function Shapes.distanceLine(obj, color, thickness)
    local px, py, pz = ObjectPosition("player")
    local ox, oy, oz = ObjectPosition(obj)
    local dist = math.sqrt((ox-px)^2 + (oy-py)^2 + (oz-pz)^2)
    Shapes.line(
        {x = px, y = py, z = pz},
        {x = ox, y = oy, z = oz},
        color, thickness
    )
    -- Label at midpoint
    local mx, my, mz = (px+ox)/2, (py+oy)/2, (pz+oz)/2
    Shapes.text(
        {x = mx, y = my, z = mz},
        string.format("%.1f yd", dist),
        color, 14, -12
    )
    return true
end

--- Draw aggro range circle and facing cone for all nearby enemies
--- @param range number     Max scan range in yards (default 40)
--- @param aggroRange number Aggro radius in yards (default 15)
--- @param coneColor table  Cone color
--- @param circleColor table Circle color
function Shapes.enemyOverlays(range, aggroRange, coneColor, circleColor)
    range = range or 40
    aggroRange = aggroRange or 15
    coneColor = coneColor or {r = 1, g = 0.3, b = 0.3, a = 0.4}
    circleColor = circleColor or {r = 1, g = 0, b = 0, a = 0.3}
    local px, py, pz = ObjectPosition("player")
    local objects = Objects()
    for i = 1, #objects do
        local o = objects[i]
        if ObjectType(o) == 5 then
            local ox, oy, oz = ObjectPosition(o)
            local dist = math.sqrt((ox-px)^2 + (oy-py)^2 + (oz-pz)^2)
            if dist <= range then
                Shapes.facingCone(o, aggroRange, math.pi / 6, coneColor)
                Shapes.rangeCircle(o, aggroRange, circleColor)
            end
        end
    end
end

---------------------------------------------------------------------------
-- LibDraw initialization
---------------------------------------------------------------------------

--- Initialize with a LibDraw instance for rendering
--- Call this once in your script setup:
---   Shapes.initDraw(Host.Utils.Draw:New())
function Shapes.initDraw(drawInstance)
    Shapes._draw = drawInstance

    if not drawInstance then
        backend = nil
        return
    end

    backend = {
        setColor = function(color)
            local r = toRawChannel(color.r or 1)
            local g = toRawChannel(color.g or 1)
            local b = toRawChannel(color.b or 1)
            local a = toRawChannel(color.a or 1)
            if drawInstance.SetColorRaw then
                drawInstance:SetColorRaw(r, g, b, a)       -- legacy raw setter
            elseif drawInstance.SetColor then
                drawInstance:SetColor(r, g, b, a)          -- Daemonic Draw (0-255)
            end
        end,
        point = function(pos, size)
            if drawInstance.Circle then
                drawInstance:Circle(pos.x, pos.y, pos.z, math.max(0.1, (size or 4) * 0.1))
            end
        end,
        line = function(from, to, thickness)
            if drawInstance.SetWidth then
                drawInstance:SetWidth(thickness or 2)
            end
            if drawInstance.Line then
                drawInstance:Line(from.x, from.y, from.z, to.x, to.y, to.z)
            end
        end,
        text = function(pos, text, size, offsetY)
            if drawInstance.Text then
                drawInstance:Text(text, "GameFontNormal", pos.x, pos.y, pos.z + ((offsetY or 0) * 0.01))
            end
        end,
        triangle = function(p1, p2, p3, color)
            if drawInstance.Triangle then
                drawInstance:Triangle(p1.x, p1.y, p1.z, p2.x, p2.y, p2.z, p3.x, p3.y, p3.z, color)
            elseif drawInstance.Line then
                drawInstance:Line(p1.x, p1.y, p1.z, p2.x, p2.y, p2.z)
                drawInstance:Line(p2.x, p2.y, p2.z, p3.x, p3.y, p3.z)
                drawInstance:Line(p3.x, p3.y, p3.z, p1.x, p1.y, p1.z)
            end
        end,
        clear = function()
            if drawInstance.ClearCanvas then
                drawInstance:ClearCanvas()
            elseif drawInstance.Clear then
                drawInstance:Clear()
            elseif drawInstance.clearCanvas then
                drawInstance:clearCanvas()
            end
        end,
    }
end

function Shapes.clear()
    if backend and backend.clear then
        backend.clear()
    end
end

return Shapes
