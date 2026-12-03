-- PORTED TO AA -- aa/ported/interface/drawings.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/interface/drawings.lua.
--
-- The body is the vendored one with ONE mechanical change: the second vararg is
-- named `AA`, not the vendor's name (2.145.0, owner: "can we flip all to local
-- unlocker, AA"). That is a LOCAL PARAMETER rename and nothing else -- proven
-- rather than asserted, because renaming a local cannot change stripped bytecode
-- and `luac -s` output is byte-identical before and after.
--
-- Nothing else is rewritten, deliberately. A perfect port is behaviour-identical
-- by definition, so every further deviation would be a regression and never an
-- improvement. What changed is ownership -- this file is AA's now, maintained
-- here, and no longer replaced by the next vendor drop.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.
--
-- Re-prove with: python tools/port_module.py --bytecode <ref-before-your-change>

local unlocker, AA = ...;

local usingNoName = AA.__unlocker == "noname"

local math = math;
local abs, sqrt_2, rad_5, sin, cos, floor, min, max, pi, pi2, atan = math.abs, math.sqrt, math.rad, math.sin, math.cos, math.floor, math.min, math.max, math.pi, math.pi * 2, math.atan;
local type, len, tonumber, pairs, ipairs = type, string.len, tonumber, pairs, ipairs;
local tinsert, tremove, tsort = table.insert, table.remove, table.sort;

local CameraPosition = AA.CameraPosition or CameraPosition;
local WorldToScreen = AA.WorldToScreen or WorldToScreen;

local Distance = AA.Distance;
local player = AA.player
local delaunay = AA.delaunay or {};
local triangulate = delaunay.triangulate;
local Point = delaunay.Point;

local function isFiniteNumber(value)
    return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function hexToRgbInternal(colorString)
    colorString = colorString:gsub("#", "")
    colorString = colorString:gsub("|cFF", "")

    local red = tonumber("0x" .. colorString:sub(1, 2))
    local green = tonumber("0x" .. colorString:sub(3, 4))
    local blue = tonumber("0x" .. colorString:sub(5, 6))

    return red, green, blue
end
AA.hexToRgb = AA.cch:new(1000, hexToRgbInternal)

local getRect = AA.getRect;
local triangleVertexTemplate = { v1 = { 0, 0, 0 }, v2 = { 0, 0, 0 }, v3 = { 0, 0, 0 } };
AA.PathsToDraw = {};
local DrawLib = { colors = { white = { 255, 255, 255 }, red = { 255, 80, 80 }, orange = { 255, 141, 80 }, yellow = { 255, 228, 80 }, green = { 80, 255, 141 }, teal = { 80, 255, 228 }, blue = { 80, 141, 255 }, purple = { 141, 80, 255 }, pink = { 255, 80, 105 }, grey = { 141, 141, 141 } } };
DrawLib.CameraPosition = function(self)
    return CameraPosition();
end;
DrawLib.Map = function(self, value, from_min, from_max, to_min, to_max)
    return to_min + (((value - from_min) * (to_max - to_min)) / (from_max - from_min));
end;
DrawLib.SetColor = function(self, r, g, b, a)
    if (type(r) == "string") then
        r, g, b, a = self:HexToRGB(r);
    elseif (type(r) == "table") then
        r, g, b, a = r[1], r[2], r[3], g;
    end
    self.color[1] = r / 255;
    self.color[2] = g / 255;
    self.color[3] = b / 255;
    self.color[4] = (a or 255) / 255;
end;
DrawLib.SetColorRaw = function(self, r, g, b, a)
    if (type(r) == "table") then
        self.color[1] = r[1];
        self.color[2] = r[2];
        self.color[3] = r[3];
        self.color[4] = r[4] or 1;
    else
        self.color[1] = r;
        self.color[2] = g;
        self.color[3] = b;
        self.color[4] = a;
    end
end;
DrawLib.SetAlpha = function(self, alpha)
    self.color[4] = (alpha or 255) / 255;
end;
DrawLib.Distance = function(self, x1, y1, z1, x2, y2, z2)
    if not (isFiniteNumber(x1) and isFiniteNumber(y1) and isFiniteNumber(z1) and isFiniteNumber(x2) and isFiniteNumber(y2) and isFiniteNumber(z2)) then
        return math.huge
    end
    return Distance(x1, y1, z1, x2, y2, z2);
end;
DrawLib.SetWidth = function(self, width)
    self.line_width = width;
end;
local function rotatePoint(point, pitch, yaw, roll)
    pitch = pitch or 0;
    yaw = yaw or 0;
    roll = roll or 0;

    local sin_pitch = math.sin(pitch);
    local cos_pitch = math.cos(pitch);
    local sin_yaw = math.sin(yaw);
    local cos_yaw = math.cos(yaw);
    local sin_roll = math.sin(roll);
    local cos_roll = math.cos(roll);

    local x = (point.x * cos_yaw) - (point.z * sin_yaw);
    local z = (point.x * sin_yaw) + (point.z * cos_yaw);
    local y = (point.y * cos_pitch) - (z * sin_pitch);
    z = (point.y * sin_pitch) + (z * cos_pitch);

    local temp_x = x;
    x = (temp_x * cos_roll) - (y * sin_roll);
    y = (temp_x * sin_roll) + (y * cos_roll);

    return { x = x, y = y, z = z };
end
local function rotateObjectVertices(object, pitch, yaw, roll)
    local rotatedVertices = {};
    for i, vertex in ipairs(object.v) do
        tinsert(rotatedVertices, rotatePoint(vertex, pitch, yaw, roll));
    end
    object.v = rotatedVertices;
end
DrawLib.RotateObject = function(self, object, pitch, yaw, roll)
    rotateObjectVertices(object, pitch, yaw, roll);
end;
DrawLib.Object = function(context, model, offsetX, offsetY, offsetZ, scale, useBaseColor)
    scale = scale or 1;
    local faces = model['f'];
    local vertices = model['v'];
    local materials = model['materials'] or {};
    local camX, camY, camZ = context:CameraPosition();
    local triangles = {};
    local alpha = context['color'][4] or 1;
    local red, green, blue = context['color'][1], context['color'][2], context['color'][3];

    -- Process each face and triangulate it
    for _, face in ipairs(faces) do
        local faceVertices = {};
        for __2, vertexRef in ipairs(face) do
            local vertex = vertices[vertexRef['v']];
            local scaledPoint = Point(vertex['x'] * scale, vertex['y'] * scale);
            scaledPoint['z'] = vertex['z'] * scale;
            tinsert(faceVertices, scaledPoint);
        end

        local triangulatedFace = triangulate(faceVertices);
        for __2, triangle in ipairs(triangulatedFace) do
            -- Calculate world positions for each triangle vertex
            local p1x, p1y, p1z = triangle['p1']['x'] + offsetX, triangle['p1']['y'] + offsetY, triangle['p1']['z'] + offsetZ;
            local p2x, p2y, p2z = triangle['p2']['x'] + offsetX, triangle['p2']['y'] + offsetY, triangle['p2']['z'] + offsetZ;
            local p3x, p3y, p3z = triangle['p3']['x'] + offsetX, triangle['p3']['y'] + offsetY, triangle['p3']['z'] + offsetZ;

            -- Calculate distance from camera to each vertex
            local dx1, dy1, dz1 = camX - p1x, camY - p1y, camZ - p1z;
            local dx2, dy2, dz2 = camX - p2x, camY - p2y, camZ - p2z;
            local dx3, dy3, dz3 = camX - p3x, camY - p3y, camZ - p3z;

            local dist1 = math.sqrt((dx1 * dx1) + (dy1 * dy1) + (dz1 * dz1));
            local dist2 = math.sqrt((dx2 * dx2) + (dy2 * dy2) + (dz2 * dz2));
            local dist3 = math.sqrt((dx3 * dx3) + (dy3 * dy3) + (dz3 * dz3));

            local triangleData = {
                p1 = triangle['p1'],
                p2 = triangle['p2'],
                p3 = triangle['p3'],
                mat = face['material'],
                distance = (dist1 + dist2 + dist3) / 3
            };
            tinsert(triangles, triangleData);
        end
    end

    -- Sort triangles by distance (back to front)
    tsort(triangles, function(a, b)
        return a['distance'] < b['distance'];
    end);

    local triangleCount = #triangles;
    local quarterCount = triangleCount / 4;
    local currentMaterial;

    -- Render triangles with depth-based layers
    for index, triangle in ipairs(triangles) do
        -- Determine render layer based on distance  
        local layer = ((index < (quarterCount / 2.8)) and "OVERLAY") or
                ((index < (quarterCount / 2)) and "ARTWORK") or
                ((index < (quarterCount * 2)) and "BORDER") or
                "BACKGROUND";

        local materialId = triangle['mat'];
        if materialId and (currentMaterial ~= materialId) then
            currentMaterial = materialId;
            local material = materials[materialId];
            if material then
                local diffuse = material['Kd'];
                if diffuse then
                    local matR, matG, matB = diffuse['r'], diffuse['g'], diffuse['b'];
                    if (useBaseColor and (matR > 0.7) and (matG > 0.7) and (matB > 0.7)) then
                        context:SetColor(red * 255, green * 255, blue * 255, alpha * 255);
                    else
                        context:SetColor(matR * 255, matG * 255, matB * 255, alpha * 255);
                    end
                end
            end
        end

        -- Set triangle vertices
        triangleVertexTemplate['v1']['x'] = triangle['p1']['x'] + offsetX;
        triangleVertexTemplate['v1']['y'] = triangle['p1']['y'] + offsetY;
        triangleVertexTemplate['v1']['z'] = triangle['p1']['z'] + offsetZ;

        triangleVertexTemplate['v2']['x'] = triangle['p2']['x'] + offsetX;
        triangleVertexTemplate['v2']['y'] = triangle['p2']['y'] + offsetY;
        triangleVertexTemplate['v2']['z'] = triangle['p2']['z'] + offsetZ;

        triangleVertexTemplate['v3']['x'] = triangle['p3']['x'] + offsetX;
        triangleVertexTemplate['v3']['y'] = triangle['p3']['y'] + offsetY;
        triangleVertexTemplate['v3']['z'] = triangle['p3']['z'] + offsetZ;

        context:Triangle(0, 0, 0, triangleVertexTemplate.v1, triangleVertexTemplate.v2, triangleVertexTemplate.v3, true, false, layer);
    end

    context:SetColor(red, green, blue);
end;
DrawLib.LaplacianSmoothing = function(self, model, iterations)
    -- Check if already smoothed to avoid redundant processing
    if model['smoothed'] then
        return ;
    end
    model['smoothed'] = true;

    iterations = iterations or 1;

    -- Perform smoothing iterations
    for iteration = 1, iterations do
        local smoothedVertices = {};

        -- Process each vertex
        for vertexIndex, vertex in ipairs(model.v) do
            -- Find all neighboring vertices
            local neighbors = {};
            for _, face in ipairs(model.f) do
                for __2, vertexRef in ipairs(face) do
                    if (vertexRef['v'] == vertexIndex) then
                        -- Add all other vertices in this face as neighbors
                        for __3, neighborRef in ipairs(face) do
                            if (neighborRef['v'] ~= vertexIndex) then
                                tinsert(neighbors, model['v'][neighborRef['v']]);
                            end
                        end
                    end
                end
            end

            -- Calculate average position of neighbors
            if (#neighbors > 0) then
                local sumX, sumY, sumZ = 0, 0, 0;
                for _, neighbor in ipairs(neighbors) do
                    sumX = sumX + neighbor['x'];
                    sumY = sumY + neighbor['y'];
                    sumZ = sumZ + neighbor['z'];
                end
                smoothedVertices[vertexIndex] = {
                    x = (sumX / #neighbors),
                    y = (sumY / #neighbors),
                    z = (sumZ / #neighbors)
                };
            else
                -- Keep original vertex if no neighbors found
                smoothedVertices[vertexIndex] = vertex;
            end
        end

        -- Update model with smoothed vertices
        model['v'] = smoothedVertices;
    end
end;
DrawLib.RotateX = function(self, centerX, centerY, centerZ, pointX, pointY, pointZ, angle)
    if not angle then
        return pointX, pointY, pointZ;
    end

    local sinAngle = sin(angle);
    local cosAngle = cos(angle);

    -- Translate to origin
    pointX, pointY, pointZ = pointX - centerX, pointY - centerY, pointZ - centerZ;

    -- Rotate around X axis
    local newX = pointX + centerX;
    local newY = ((pointY * cosAngle) - (pointZ * sinAngle)) + centerY;
    local newZ = (pointY * sinAngle) + (pointZ * cosAngle) + centerZ;

    return newX, newY, newZ;
end;
DrawLib.RotateY = function(self, centerX, centerY, centerZ, pointX, pointY, pointZ, angle)
    if not angle then
        return pointX, pointY, pointZ;
    end

    local sinAngle = sin(angle);
    local cosAngle = cos(angle);

    -- Translate to origin
    pointX, pointY, pointZ = pointX - centerX, pointY - centerY, pointZ - centerZ;

    -- Rotate around Y axis
    local newX = (pointZ * sinAngle) + (pointX * cosAngle) + centerX;
    local newY = pointY + centerY;
    local newZ = ((pointZ * cosAngle) - (pointX * sinAngle)) + centerZ;

    return newX, newY, newZ;
end;
DrawLib.RotateZ = function(self, centerX, centerY, centerZ, pointX, pointY, pointZ, angle)
    if not angle then
        return pointX, pointY, pointZ;
    end

    local sinAngle = sin(angle);
    local cosAngle = cos(angle);

    -- Translate to origin
    pointX, pointY, pointZ = pointX - centerX, pointY - centerY, pointZ - centerZ;

    -- Rotate around Z axis
    local newX = ((pointX * cosAngle) - (pointY * sinAngle)) + centerX;
    local newY = (pointX * sinAngle) + (pointY * cosAngle) + centerY;
    local newZ = pointZ + centerZ;

    return newX, newY, newZ;
end;

-- Helper: Binary search to find the last visible point along a line from point A to point B
-- Used by Line, FilledArc, and other functions that need to find screen edges
-- Returns: screenX, screenY, worldX, worldY, worldZ
DrawLib.ClipToScreenEdge = function(self, ax, ay, az, bx, by, bz, customIters)
    -- First check if A is visible
    local screenAX, screenAY = self:WorldToScreen(ax, ay, az)
    if not (screenAX and screenAY) then
        return nil, nil  -- Starting point must be visible
    end

    -- Check if B is already visible
    local screenBX, screenBY = self:WorldToScreen(bx, by, bz)
    if screenBX and screenBY then
        return screenBX, screenBY, bx, by, bz  -- Target is already visible
    end


    -- Binary search to find edge
    local lx, ly, lz = ax, ay, az
    local hx, hy, hz = bx, by, bz
    local iters = customIters or self.lineClampIters or 4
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

-- Robustly clip a world-space segment to the visible screen using sampling + bisection
-- Returns up to two 2D screen points in segment order, or nil if no visible portion
DrawLib.ClipWorldSegmentToScreen = function(self, ax, ay, az, bx, by, bz)
    -- Quick paths when at least one endpoint is visible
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

    -- Both endpoints are off-screen. Sample along the segment to find any visible span.
    local samples = self.clipSamples or 4  -- coarse sampling count (configurable for performance)
    local vis = {}
    local ts = {}
    local function worldAt(t)
        return ax + (bx - ax) * t, ay + (by - ay) * t, az + (bz - az) * t
    end
    local function projVisible_2(t)
        local wx, wy, wz = worldAt(t)
        local sx, sy = self:WorldToScreen(wx, wy, wz)
        if sx and sy then
            return true, sx, sy
        end
        return false, nil, nil
    end

    for i = 0, samples do
        local t = i / samples
        ts[i] = t
        local projVisible = projVisible_2(t)
        vis[i] = projVisible
    end

    -- Find first contiguous visible block [iStart, iEnd]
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
        return nil  -- No visible portion on this segment
    end

    -- Bisection refine on the entry boundary between (iStart-1) -> iStart
    local enterLowT = (iStart > 0) and ts[iStart - 1] or 0
    local enterHighT = ts[iStart]
    local exitLowT = ts[iEnd]
    local exitHighT = (iEnd < samples) and ts[iEnd + 1] or 1

    local iters = self.lineClampIters or 8
    local eSX_2, eSY_2, xSX, xSY

    for _ = 1, iters do
        local mid = (enterLowT + enterHighT) * 0.5
        local ok, sx, sy = projVisible_2(mid)
        if ok then
            eSX_2, eSY_2 = sx, sy
            enterHighT = mid
        else
            enterLowT = mid
        end
    end

    for _ = 1, iters do
        local mid = (exitLowT + exitHighT) * 0.5
        local ok, sx, sy = projVisible_2(mid)
        if ok then
            xSX, xSY = sx, sy
            exitLowT = mid
        else
            exitHighT = mid
        end
    end

    if eSX_2 and eSY_2 and xSX and xSY then
        return { { x = eSX_2, y = eSY_2 }, { x = xSX, y = xSY } }
    end

    return nil
end

DrawLib.Line = function(self, x1, y1, z1, x2, y2, z2, maxDistance, isRecursiveCall)
    -- Input validation
    if not x1 or not y1 or not z1 or not x2 or not y2 or not z2 then
        return
    end
    if not (isFiniteNumber(x1) and isFiniteNumber(y1) and isFiniteNumber(z1) and isFiniteNumber(x2) and isFiniteNumber(y2) and isFiniteNumber(z2)) then
        return
    end

    -- Default max distance if not provided
    if not maxDistance or maxDistance <= 0 then
        maxDistance = 500
    end

    -- If distance exceeds threshold, subdivide the line
    if self:Distance(x1, y1, z1, x2, y2, z2) > maxDistance then
        -- Calculate midpoint
        local midX, midY, midZ = (x1 + x2) / 2, (y1 + y2) / 2, (z1 + z2) / 2

        -- Recursively draw first half
        self:Line(x1, y1, z1, midX, midY, midZ, maxDistance, true)

        -- Recursively draw second half
        self:Line(midX, midY, midZ, x2, y2, z2, maxDistance, true)
        return
    else
        -- Convert 3D world coordinates to 2D screen coordinates
        local screenX1, screenY1 = self:WorldToScreen(x1, y1, z1)
        local screenX2, screenY2 = self:WorldToScreen(x2, y2, z2)

        -- If both points are visible, draw normally
        if screenX1 and screenY1 and screenX2 and screenY2 then
            self:Line2D(screenX1, screenY1, screenX2, screenY2)
            return
        end

        -- Handle cases where one or both points are off-screen
        if (not screenX1 or not screenY1) and (not screenX2 or not screenY2) then
            -- Both points are off-screen, skip drawing
            return
        elseif not screenX1 or not screenY1 then
            -- First point is off-screen, clip from visible second toward first
            local edgeX, edgeY = self:ClipToScreenEdge(x2, y2, z2, x1, y1, z1)
            if edgeX and edgeY then
                self:Line2D(screenX2, screenY2, edgeX, edgeY)
            end
        elseif not screenX2 or not screenY2 then
            -- Second point is off-screen, clip from visible first toward second
            local edgeX, edgeY = self:ClipToScreenEdge(x1, y1, z1, x2, y2, z2)
            if edgeX and edgeY then
                self:Line2D(screenX1, screenY1, edgeX, edgeY)
            end
        end
    end
end

DrawLib.LineRaw = function(self, x1, y1, z1, x2, y2, z2)
    -- Input validation
    if not x1 or not y1 or not z1 or not x2 or not y2 or not z2 then
        return
    end
    if not (isFiniteNumber(x1) and isFiniteNumber(y1) and isFiniteNumber(z1) and isFiniteNumber(x2) and isFiniteNumber(y2) and isFiniteNumber(z2)) then
        return
    end

    -- Convert 3D world coordinates to 2D screen coordinates
    local screenX1, screenY1 = self:WorldToScreen(x1, y1, z1)
    local screenX2, screenY2 = self:WorldToScreen(x2, y2, z2)

    -- Validate screen coordinates
    if screenX1 == false or screenY1 == false or screenX2 == false or screenY2 == false then
        return
    end

    -- Draw the 2D line on screen
    self:Line2D(screenX1, screenY1, screenX2, screenY2)
end

DrawLib.Line2D = function(self, x1, y1, x2, y2)
    -- Input validation
    if not x1 or not y1 or not x2 or not y2 then
        return
    end

    -- Round coordinates to integers
    x1, y1, x2, y2 = math.floor(x1), math.floor(y1), math.floor(x2), math.floor(y2)

    -- Get a line object from the pool or create a new one
    local line = table.remove(self.lines) or false
    if line == false then
        line = self.canvas:CreateLine()
    end

    -- Set line properties
    line:SetColorTexture(
            self.color[1], -- Red
            self.color[2], -- Green
            self.color[3], -- Blue
            math.min(1, math.max(0, self.color[4]))  -- Alpha (clamped between 0 and 1)
    )

    if self.line_width then
        line:SetThickness(self.line_width)
    end

    line:SetStartPoint("TOPLEFT", self.relative, x1, y1)
    line:SetEndPoint("TOPLEFT", self.relative, x2, y2)

    -- Show the line and add it to used lines collection
    line:Show()
    table.insert(self.lines_used, line)
end

local rad = rad_5(360);
local rad_2 = rad_5(9);
local rad_3 = rad_5(24);
DrawLib.Circle = function(self, x, y, z, radius, stepSize)
    if not x then
        return
    end
    stepSize = stepSize or rad_2

    local lastX, lastY, nextX, nextY = false, false, false, false
    for angle = 0, rad, stepSize do
        nextX, nextY = x + (cos(angle) * radius), y + (sin(angle) * radius)
        self:Line(lastX, lastY, z, nextX, nextY, z)
        lastX, lastY = nextX, nextY
    end
end;

DrawLib.Arc = function(self, centerX, centerY, centerZ, radius, angleDegrees, startAngle)
    local prevScreenX, prevScreenY, currScreenX, currScreenY, firstScreenX, firstScreenY = false, false, false, false, false, false;
    local halfAngle = angleDegrees * 0.5;
    local angleStep = angleDegrees / halfAngle;
    local startDegree, endDegree = -halfAngle, halfAngle;

    -- Draw arc segments
    for degree = startDegree, endDegree, angleStep do
        if degree then
            -- Calculate point on arc
            currScreenX, currScreenY = self:WorldToScreen(
                    centerX + (cos(startAngle + rad_5(degree)) * radius),
                    centerY + (sin(startAngle + rad_5(degree)) * radius),
                    centerZ
            );

            -- Draw line segment if both points are visible
            if (prevScreenX and prevScreenY and currScreenX and currScreenY) then
                self:Line2D(prevScreenX, prevScreenY, currScreenX, currScreenY);
            else
                -- Store first visible point for closing the arc
                firstScreenX, firstScreenY = currScreenX, currScreenY;
            end

            -- Update previous point
            prevScreenX, prevScreenY = currScreenX, currScreenY;
        end
    end

    -- Draw lines from center to arc endpoints if visible
    local centerScreenX, centerScreenY = self:WorldToScreen(centerX, centerY, centerZ);
    if (prevScreenX and prevScreenY and firstScreenX and firstScreenY) then
        self:Line2D(centerScreenX, centerScreenY, prevScreenX, prevScreenY);
        self:Line2D(centerScreenX, centerScreenY, firstScreenX, firstScreenY);
    end
end;

DrawLib.FilledArc = function(self, centerX, centerY, centerZ, radius, angleDegrees, startAngle)
    if not centerX or not angleDegrees or angleDegrees <= 0 or radius <= 0 then
        return
    end

    local sweep = math.min(angleDegrees, 360)
    if sweep < 0 then
        sweep = -sweep
    end

    -- Segment count
    local segments = self.arcSegments or 48

    -- Always use a ring - inner radius is 0 (becomes filled) or small value
    local cx, cy = self:WorldToScreen(centerX, centerY, centerZ)
    local innerRadius = cx and cy and 0 or (radius * (self.arcInnerRadius or 0.01))

    -- Draw as a ring (works for both on/off screen)
    local startRad = startAngle - rad_5(sweep * 0.5)
    local stepRad = rad_5(sweep / segments)

    for i = 0, segments - 1 do
        local a1 = startRad + i * stepRad
        local a2 = startRad + (i + 1) * stepRad

        -- Calculate the 4 corners of this segment
        local cos1, sin1 = cos(a1), sin(a1)
        local cos2, sin2 = cos(a2), sin(a2)

        -- Outer edge points
        local ox1 = centerX + cos1 * radius
        local oy1 = centerY + sin1 * radius
        local ox2 = centerX + cos2 * radius
        local oy2 = centerY + sin2 * radius

        -- Inner edge points
        local ix1 = centerX + cos1 * innerRadius
        local iy1 = centerY + sin1 * innerRadius
        local ix2 = centerX + cos2 * innerRadius
        local iy2 = centerY + sin2 * innerRadius

        -- Get screen positions for all 4 points
        local so1x, so1y = self:WorldToScreen(ox1, oy1, centerZ)
        local so2x, so2y = self:WorldToScreen(ox2, oy2, centerZ)
        local si1x, si1y = self:WorldToScreen(ix1, iy1, centerZ)
        local si2x, si2y = self:WorldToScreen(ix2, iy2, centerZ)

        -- Handle off-screen points by clipping the segments
        if not so1x or not so2x or not si1x or not si2x then
            -- Clip the 4 edges of this quad (skip inner arc if radius is tiny)
            local edges = {
                { ix1, iy1, ox1, oy1 }, -- Left radial
                { ox1, oy1, ox2, oy2 }, -- Outer arc
                { ox2, oy2, ix2, iy2 }, -- Right radial
            }
            -- Only add inner arc edge if it's not essentially a point
            if innerRadius > radius * 0.02 then
                edges[4] = { ix2, iy2, ix1, iy1 }  -- Inner arc
            end

            local poly = {}
            for _, edge in ipairs(edges) do
                local seg = self:ClipWorldSegmentToScreen(
                        edge[1], edge[2], centerZ,
                        edge[3], edge[4], centerZ
                )
                if seg then
                    for __2, pt in ipairs(seg) do
                        -- Avoid duplicates
                        if #poly == 0 or
                                (abs(poly[#poly].x - pt.x) > 1 or abs(poly[#poly].y - pt.y) > 1) then
                            poly[#poly + 1] = pt
                        end
                    end
                end
            end

            -- Triangulate the polygon
            if #poly >= 3 then
                for j = 2, #poly - 1 do
                    self:Triangle2D(poly[1].x, poly[1].y, poly[j].x, poly[j].y, poly[j + 1].x, poly[j + 1].y)
                end
            end
        else
            -- All points visible: draw as two triangles
            self:Triangle2D(si1x, si1y, so1x, so1y, so2x, so2y)
            self:Triangle2D(si1x, si1y, so2x, so2y, si2x, si2y)
        end
    end
end

DrawLib.Rectangle = function(self, centerX, centerY, centerZ, halfWidth, halfHeight, rotation)
    -- Define rectangle corners (before rotation)
    local topLeft = { x = (centerX - halfWidth), y = (centerY + halfHeight) };
    local topRight = { x = (centerX + halfWidth), y = (centerY + halfHeight) };
    local bottomLeft = { x = (centerX - halfWidth), y = (centerY - halfHeight) };
    local bottomRight = { x = (centerX + halfWidth), y = (centerY - halfHeight) };

    -- Apply rotation to each corner
    local cosAngle = math.cos(rotation);
    local sinAngle = math.sin(rotation);

    -- Rotate top-left corner
    local tlX = ((cosAngle * (topLeft['x'] - centerX)) - (sinAngle * (topLeft['y'] - centerY))) + centerX;
    local tlY = (sinAngle * (topLeft['x'] - centerX)) + (cosAngle * (topLeft['y'] - centerY)) + centerY;

    -- Rotate bottom-left corner
    local blX = ((cosAngle * (bottomLeft['x'] - centerX)) - (sinAngle * (bottomLeft['y'] - centerY))) + centerX;
    local blY = (sinAngle * (bottomLeft['x'] - centerX)) + (cosAngle * (bottomLeft['y'] - centerY)) + centerY;

    -- Rotate top-right corner
    local trX = ((cosAngle * (topRight['x'] - centerX)) - (sinAngle * (topRight['y'] - centerY))) + centerX;
    local trY = (sinAngle * (topRight['x'] - centerX)) + (cosAngle * (topRight['y'] - centerY)) + centerY;

    -- Rotate bottom-right corner
    local brX = ((cosAngle * (bottomRight['x'] - centerX)) - (sinAngle * (bottomRight['y'] - centerY))) + centerX;
    local brY = (sinAngle * (bottomRight['x'] - centerX)) + (cosAngle * (bottomRight['y'] - centerY)) + centerY;

    -- Draw rectangle edges
    self:Line(tlX, tlY, centerZ, trX, trY, centerZ);
    self:Line(trX, trY, centerZ, brX, brY, centerZ);
    self:Line(brX, brY, centerZ, blX, blY, centerZ);
    self:Line(blX, blY, centerZ, tlX, tlY, centerZ);
end;

DrawLib.FilledRectangle = function(self, centerX, centerY, centerZ, halfWidth, halfHeight, rotation, unused)
    if not centerX or not halfWidth or halfWidth <= 0 or not halfHeight or halfHeight <= 0 then
        return
    end

    rotation = rotation or 0
    local cosR = cos(rotation)
    local sinR = sin(rotation)

    -- Helper to rotate point
    local function rotatePoint_2(dx, dy)
        local rx = cosR * dx - sinR * dy
        local ry = sinR * dx + cosR * dy
        return centerX + rx, centerY + ry
    end

    -- Check if center is visible
    local cx, cy = self:WorldToScreen(centerX, centerY, centerZ)

    -- Check if ALL corners are visible
    local allCornersVisible = true
    local corners = {}
    local offsets = {
        { -halfWidth, -halfHeight },
        { halfWidth, -halfHeight },
        { halfWidth, halfHeight },
        { -halfWidth, halfHeight }
    }

    for i, offset in ipairs(offsets) do
        local wx, wy = rotatePoint_2(offset[1], offset[2])
        local sx, sy = self:WorldToScreen(wx, wy, centerZ)
        if sx and sy then
            corners[i] = { x = sx, y = sy }
        else
            allCornersVisible = false
            break
        end
    end

    if allCornersVisible then
        -- ALL CORNERS VISIBLE: Simple two triangles
        self:Triangle2D(corners[1].x, corners[1].y, corners[2].x, corners[2].y, corners[3].x, corners[3].y)
        self:Triangle2D(corners[1].x, corners[1].y, corners[3].x, corners[3].y, corners[4].x, corners[4].y)
        return
    end

    -- ANY CORNER OFF-SCREEN: Use ring/frame approach with subdivisions
    local innerScale = cx and cy and 0 or (self.rectInnerScale or 0.01)
    local segmentsPerSide = self.rectSegmentsPerSide or 12

    -- Draw each side as multiple quads
    for side = 0, 3 do
        local angle = side * math.pi / 2

        for seg = 0, segmentsPerSide - 1 do
            local t1 = seg / segmentsPerSide
            local t2 = (seg + 1) / segmentsPerSide

            -- Calculate positions along this side
            local outer1x, outer1y, outer2x, outer2y
            local inner1x, inner1y, inner2x, inner2y

            if side == 0 then
                -- Bottom
                local x1 = -halfWidth + (2 * halfWidth * t1)
                local x2 = -halfWidth + (2 * halfWidth * t2)
                outer1x, outer1y = rotatePoint_2(x1, -halfHeight)
                outer2x, outer2y = rotatePoint_2(x2, -halfHeight)
                inner1x, inner1y = rotatePoint_2(x1 * innerScale, -halfHeight * innerScale)
                inner2x, inner2y = rotatePoint_2(x2 * innerScale, -halfHeight * innerScale)
            elseif side == 1 then
                -- Right
                local y1 = -halfHeight + (2 * halfHeight * t1)
                local y2 = -halfHeight + (2 * halfHeight * t2)
                outer1x, outer1y = rotatePoint_2(halfWidth, y1)
                outer2x, outer2y = rotatePoint_2(halfWidth, y2)
                inner1x, inner1y = rotatePoint_2(halfWidth * innerScale, y1 * innerScale)
                inner2x, inner2y = rotatePoint_2(halfWidth * innerScale, y2 * innerScale)
            elseif side == 2 then
                -- Top
                local x1 = halfWidth - (2 * halfWidth * t1)
                local x2 = halfWidth - (2 * halfWidth * t2)
                outer1x, outer1y = rotatePoint_2(x1, halfHeight)
                outer2x, outer2y = rotatePoint_2(x2, halfHeight)
                inner1x, inner1y = rotatePoint_2(x1 * innerScale, halfHeight * innerScale)
                inner2x, inner2y = rotatePoint_2(x2 * innerScale, halfHeight * innerScale)
            else
                -- Left
                local y1 = halfHeight - (2 * halfHeight * t1)
                local y2 = halfHeight - (2 * halfHeight * t2)
                outer1x, outer1y = rotatePoint_2(-halfWidth, y1)
                outer2x, outer2y = rotatePoint_2(-halfWidth, y2)
                inner1x, inner1y = rotatePoint_2(-halfWidth * innerScale, y1 * innerScale)
                inner2x, inner2y = rotatePoint_2(-halfWidth * innerScale, y2 * innerScale)
            end

            -- Get screen positions
            local so1x, so1y = self:WorldToScreen(outer1x, outer1y, centerZ)
            local so2x, so2y = self:WorldToScreen(outer2x, outer2y, centerZ)
            local si1x, si1y = self:WorldToScreen(inner1x, inner1y, centerZ)
            local si2x, si2y = self:WorldToScreen(inner2x, inner2y, centerZ)

            if not so1x or not so2x or not si1x or not si2x then
                -- Clip edges and build polygon
                local edges = {
                    { outer1x, outer1y, outer2x, outer2y },
                    { outer2x, outer2y, inner2x, inner2y },
                    { inner2x, inner2y, inner1x, inner1y },
                    { inner1x, inner1y, outer1x, outer1y }
                }

                local poly = {}
                for _, edge in ipairs(edges) do
                    local seg_2 = self:ClipWorldSegmentToScreen(
                            edge[1], edge[2], centerZ,
                            edge[3], edge[4], centerZ
                    )
                    if seg_2 then
                        for __2, pt in ipairs(seg_2) do
                            if #poly == 0 or
                                    (abs(poly[#poly].x - pt.x) > 1 or abs(poly[#poly].y - pt.y) > 1) then
                                poly[#poly + 1] = pt
                            end
                        end
                    end
                end

                if #poly >= 3 then
                    for j = 2, #poly - 1 do
                        self:Triangle2D(poly[1].x, poly[1].y, poly[j].x, poly[j].y, poly[j + 1].x, poly[j + 1].y)
                    end
                end
            else
                -- All visible: draw as two triangles
                self:Triangle2D(si1x, si1y, so1x, so1y, so2x, so2y)
                self:Triangle2D(si1x, si1y, so2x, so2y, si2x, si2y)
            end
        end
    end
end;

DrawLib.Cylinder = function(self, centerX, centerY, baseZ, radius, height)
    local prevX, prevY, currX, currY = false, false, false, false;

    -- Draw cylinder by connecting points around the circumference
    -- Note: v61 and v63 are globals defined elsewhere (likely start/end angles and step)
    for angle = 0, rad, rad_3 do
        -- Calculate next point on circumference
        currX, currY = centerX + (cos(angle) * radius), centerY + (sin(angle) * radius);

        -- Draw bottom circle edge
        self:Line(prevX, prevY, baseZ, currX, currY, baseZ);

        -- Draw vertical line from bottom to top
        self:Line(prevX, prevY, baseZ, prevX, prevY, baseZ + height);

        -- Draw top circle edge
        self:Line(prevX, prevY, baseZ + height, currX, currY, baseZ + height);

        -- Update previous point
        prevX, prevY = currX, currY;
    end
end;
DrawLib.Array = function(self, lineArray, originX, originY, originZ, rotationX, rotationY, rotationZ)
    -- Draw an array of lines with optional rotation
    for _, lineCoords in ipairs(lineArray) do
        -- Extract start and end points from line array
        -- Line format: {x1, y1, z1, x2, y2, z2}
        local startX, startY, startZ = originX + lineCoords[1], originY + lineCoords[2], originZ + lineCoords[3];
        local endX, endY, endZ = originX + lineCoords[4], originY + lineCoords[5], originZ + lineCoords[6];

        -- Apply X-axis rotation if specified
        if rotationX then
            startX, startY, startZ = self:RotateX(originX, originY, originZ, startX, startY, startZ, rotationX);
            endX, endY, endZ = self:RotateX(originX, originY, originZ, endX, endY, endZ, rotationX);
        end

        -- Apply Y-axis rotation if specified
        if rotationY then
            startX, startY, startZ = self:RotateY(originX, originY, originZ, startX, startY, startZ, rotationY);
            endX, endY, endZ = self:RotateY(originX, originY, originZ, endX, endY, endZ, rotationY);
        end

        -- Apply Z-axis rotation if specified
        if rotationZ then
            startX, startY, startZ = self:RotateZ(originX, originY, originZ, startX, startY, startZ, rotationZ);
            endX, endY, endZ = self:RotateZ(originX, originY, originZ, endX, endY, endZ, rotationZ);
        end

        -- Draw the transformed line
        self:Line(startX, startY, startZ, endX, endY, endZ);
    end
end;

function DrawLib.Text(context, text, font, worldX, worldY, worldZ)
    if type(worldX) ~= "number" or type(worldY) ~= "number" or type(worldZ) ~= "number" then
        return
    end

    local screenX, screenY = context:WorldToScreen(worldX, worldY, worldZ)

    if not (screenX and screenY) or screenX == 0 or screenY == 0 then
        return
    end

    local fontString = tremove(context.strings) or context.canvas:CreateFontString(nil, "BACKGROUND")

    fontString:SetFontObject(font)

    fontString:SetText(text)
    fontString:SetTextColor(
            context.color[1],
            context.color[2],
            context.color[3],
            context.color[4]
    )

    fontString:SetPoint("TOPLEFT", context.relative, "TOPLEFT", screenX - (fontString:GetStringWidth() * 0.5), screenY)

    fontString:Show()

    tinsert(context.strings_used, fontString)
end

DrawLib.Triangle = function(self, originX, originY, originZ, vertex1, vertex2, vertex3, cullBackface, drawOutline, layer)
    -- Validate vertices
    if (not vertex1 or not vertex2 or not vertex3) then
        return ;
    end

    -- Set default values
    if (cullBackface == nil) then
        cullBackface = true;
    end
    if (drawOutline == nil) then
        drawOutline = false;
    end

    -- Convert 3D vertices to screen coordinates
    local screen1X, screen1Y = self:WorldToScreen(originX + vertex1['x'], originY + vertex1['y'], originZ + vertex1['z']);
    local screen2X, screen2Y = self:WorldToScreen(originX + vertex2['x'], originY + vertex2['y'], originZ + vertex2['z']);
    local screen3X, screen3Y = self:WorldToScreen(originX + vertex3['x'], originY + vertex3['y'], originZ + vertex3['z']);

    -- Check if all vertices are visible
    if (not screen1X or not screen1Y or not screen2X or not screen2Y or not screen3X or not screen3Y) then
        return ;
    end

    if cullBackface then
        -- Calculate cross product for backface culling
        local edge1X = screen3X - screen1X;
        local edge1Y = screen3Y - screen1Y;
        local edge2X = screen3X - screen2X;
        local edge2Y = screen3Y - screen2Y;
        local crossProduct = (edge1X * edge2Y) - (edge1Y * edge2X);

        -- Only draw if triangle is facing camera
        if (crossProduct > 0) then
            self:Triangle2D(screen1X, screen1Y, screen2X, screen2Y, screen3X, screen3Y, layer);

            if drawOutline then
                local savedColor = self.color;
                self:SetColor(self.colors.green);
                self:Line2D(screen1X, screen1Y, screen2X, screen2Y);
                self:Line2D(screen2X, screen2Y, screen3X, screen3Y);
                self:Line2D(screen3X, screen3Y, screen1X, screen1Y);
                self:SetColor(savedColor);
            end
        end
    else
        -- Draw triangle without backface culling
        self:Triangle2D(screen1X, screen1Y, screen2X, screen2Y, screen3X, screen3Y, layer);

        if drawOutline then
            local savedColor = self.color;
            self:SetColor(self.colors.green);
            self:Line2D(screen1X, screen1Y, screen2X, screen2Y);
            self:Line2D(screen2X, screen2Y, screen3X, screen3Y);
            self:Line2D(screen3X, screen3Y, screen1X, screen1Y);
            self:SetColor(savedColor);
        end
    end
end;
DrawLib.TriangleAbsolut = function(self, vertex1, vertex2, vertex3)
    -- Convert absolute 3D vertices to screen coordinates
    local screen1X, screen1Y = self:WorldToScreen(vertex1.x, vertex1.y, vertex1.z);
    local screen2X, screen2Y = self:WorldToScreen(vertex2.x, vertex2.y, vertex2.z);
    local screen3X, screen3Y = self:WorldToScreen(vertex3.x, vertex3.y, vertex3.z);

    -- Draw the triangle in 2D screen space
    self:Triangle2D(screen1X, screen1Y, screen2X, screen2Y, screen3X, screen3Y);
end;

local triangleUVScale = 0.99609375
local triangleUVOffset = 0.001953125
DrawLib.Triangle2D = function(self, x1, y1, x2, y2, x3, y3, layer)
    -- Validate input coordinates
    if (not x1 or not y1 or not x2 or not y2 or not x3 or not y3) then
        return
    end

    -- Preserve original floating coordinates for small triangles
    local fx1, fy1, fx2, fy2, fx3, fy3 = x1, y1, x2, y2, x3, y3

    -- Float-space bounds and size
    local fMinX = min(fx1, fx2, fx3)
    local fMinY = min(fy1, fy2, fy3)
    local fMaxX = max(fx1, fx2, fx3)
    local fMaxY = max(fy1, fy2, fy3)
    local fWidth = fMaxX - fMinX
    local fHeight = fMaxY - fMinY

    -- Only snap to integer pixels if the triangle is large enough; keep floats for tiny slivers
    local doSnap = (fWidth >= 1.0 and fHeight >= 1.0)
    if doSnap then
        local function snap(v)
            return math.floor(v + 0.5)
        end
        x1, y1, x2, y2, x3, y3 = snap(x1), snap(y1), snap(x2), snap(y2), snap(x3), snap(y3)
    else
        x1, y1, x2, y2, x3, y3 = fx1, fy1, fx2, fy2, fx3, fy3
    end

    -- Zero-area triangles render nothing and break the UV math below
    if (x2 - x1) * (y3 - y1) == (x3 - x1) * (y2 - y1) then
        return
    end

    -- Calculate bounding box (use snapped if snapped, otherwise float bounds)
    local minX = doSnap and min(x1, x2, x3) or fMinX
    local minY = doSnap and min(y1, y2, y3) or fMinY
    local maxX = doSnap and max(x1, x2, x3) or fMaxX
    local maxY = doSnap and max(y1, y2, y3) or fMaxY

    local width = maxX - minX
    local height = maxY - minY

    -- Ensure at least a pixel of size to avoid culling after rounding
    if width < 1 then
        maxX = minX + 1;
        width = 1
    end
    if height < 1 then
        maxY = minY + 1;
        height = 1
    end

    -- Calculate UV coordinates for texture mapping
    local ratioX, offsetY1, offsetY2, offsetY3 = nil;
    if (x1 == minX) then
        if (x2 == maxX) then
            ratioX, offsetY1, offsetY2, offsetY3 = (x3 - minX) / width, maxY - y1, maxY - y2, maxY - y3;
        else
            ratioX, offsetY1, offsetY2, offsetY3 = (x2 - minX) / width, maxY - y1, maxY - y3, maxY - y2;
        end
    elseif (x2 == minX) then
        if (x1 == maxX) then
            ratioX, offsetY1, offsetY2, offsetY3 = (x3 - minX) / width, maxY - y2, maxY - y1, maxY - y3;
        else
            ratioX, offsetY1, offsetY2, offsetY3 = (x1 - minX) / width, maxY - y2, maxY - y3, maxY - y1;
        end
    elseif (x2 == maxX) then
        ratioX, offsetY1, offsetY2, offsetY3 = (x1 - minX) / width, maxY - y3, maxY - y2, maxY - y1;
    else
        ratioX, offsetY1, offsetY2, offsetY3 = (x2 - minX) / width, maxY - y3, maxY - y1, maxY - y2;
    end

    local scale = -triangleUVScale / ((offsetY3 - (ratioX * offsetY2)) + ((ratioX - 1) * offsetY1));
    local totalHeight = height * scale;

    -- Transform coordinates for UV mapping
    x1 = triangleUVOffset - (scale * ratioX * offsetY1);
    x2 = triangleUVOffset + (scale * offsetY1);
    x3 = (totalHeight * ratioX) + x1;
    y1 = scale * (offsetY2 - offsetY1);
    y2 = scale * (offsetY1 - offsetY3);
    y3 = -totalHeight + x2;

    -- Skip if height is too large (would cause rendering issues)
    if (abs(totalHeight) >= 9000) then
        return ;
    end

    -- Get or create triangle texture
    local triangleTexture = tremove(self.triangles) or false;
    if not triangleTexture then
        triangleTexture = self.canvas:CreateTexture(nil, layer or "BACKGROUND");
        triangleTexture:SetTexture("Textures\\triangle");
    else
        triangleTexture:SetDrawLayer(layer or "BACKGROUND");
    end

    -- Pixel snapping and tiling settings to reduce seams
    if triangleTexture.SetTexelSnapping then
        triangleTexture:SetTexelSnapping(true)
    end
    if triangleTexture.SetSnapToPixelGrid then
        triangleTexture:SetSnapToPixelGrid(true)
    end
    if triangleTexture.SetHorizTile then
        triangleTexture:SetHorizTile(false)
    end
    if triangleTexture.SetVertTile then
        triangleTexture:SetVertTile(false)
    end

    -- Dynamic seamEps based on alpha to reduce overlap artifacts with translucent rendering
    local alpha = self.color[4] or 1
    local seamEps = alpha < 0.9 and (self.seamEps * 0.1) or self.seamEps
    local blx = minX - seamEps;
    local bly = minY - seamEps;
    local trx = maxX + seamEps;
    local try_ = maxY + seamEps;

    -- Position and configure the triangle
    triangleTexture:ClearAllPoints();
    triangleTexture:SetPoint("BOTTOMLEFT", self.relative, "TOPLEFT", blx, bly);
    triangleTexture:SetPoint("TOPRIGHT", self.relative, "TOPLEFT", trx, try_);
    triangleTexture:SetTexCoord(x1, x2, x3, y3, x1 + y2, x2 + y1, y2 + x3, y1 + y3);
    triangleTexture:SetVertexColor(self.color[1], self.color[2], self.color[3], self.color[4]);
    triangleTexture:Show();

    tinsert(self.triangles_used, triangleTexture);
end;

DrawLib.WorldToScreenClampFrom = function(self, ax, ay, az, bx, by, bz, iters)
    local aSX, aSY = self:WorldToScreen(ax, ay, az)
    if not (aSX and aSY) then
        return nil, nil
    end
    local bSX, bSY = self:WorldToScreen(bx, by, bz)
    if bSX and bSY then
        return bSX, bSY, bx, by, bz
    end
    local lx, ly, lz = ax, ay, az
    local hx, hy, hz = bx, by, bz
    local vSX, vSY = aSX, aSY
    iters = iters or (self.lineClampIters or 12)
    for _ = 1, iters do
        local mx, my, mz = (lx + hx) * 0.5, (ly + hy) * 0.5, (lz + hz) * 0.5
        local mSX, mSY = self:WorldToScreen(mx, my, mz)
        if mSX and mSY then
            vSX, vSY = mSX, mSY
            lx, ly, lz = mx, my, mz
        else
            hx, hy, hz = mx, my, mz
        end
    end
    return vSX, vSY, lx, ly, lz
end

local circleOffsets = {}
for i = 1, 5 do
    circleOffsets[(i * 2) - 1] = -cos(((2 * pi) / 5) * (i - 1))
    circleOffsets[i * 2] = sin(((2 * pi) / 5) * (i - 1))
end

DrawLib.FilledCircle = function(self, x, y, z, radius)
    if not (x and y and z and radius) then
        return
    end

    -- Precompute 5 rim world points
    local rims = {
        { wx = x - (circleOffsets[1] * radius), wy = y - (circleOffsets[2] * radius), wz = z },
        { wx = x - (circleOffsets[3] * radius), wy = y - (circleOffsets[4] * radius), wz = z },
        { wx = x - (circleOffsets[5] * radius), wy = y - (circleOffsets[6] * radius), wz = z },
        { wx = x - (circleOffsets[7] * radius), wy = y - (circleOffsets[8] * radius), wz = z },
        { wx = x - (circleOffsets[9] * radius), wy = y - (circleOffsets[10] * radius), wz = z },
    }

    -- Try to project all five rim points without clamping
    local points = {}
    local allVisible = true
    for i = 1, 5 do
        local sx, sy = self:WorldToScreen(rims[i].wx, rims[i].wy, rims[i].wz)
        if not (sx and sy) then
            allVisible = false
            break
        end
        points[i] = { x = sx, y = sy }
    end

    if allVisible then
        -- Texture fill looks correct when fully on-screen
        self:Draw3DTexture(points[1], points[2], points[3], points[4], points[5], false, "Textures\\filledcircle")
        return
    end

    -- Fallback: robust fill using triangle fan around anchor (same machinery as FilledArc)
    self:FilledArc(x, y, z, radius, 360, 0)
end;

DrawLib.FillingCircle = function(self, x, y, z, radius, castTimeComplete, castTime)
    if not x or not y or not z or not radius or not castTimeComplete or not castTime or castTime <= 0 then
        return
    end

    self:Outline(x, y, z, radius)

    local fillPercent = (castTimeComplete / castTime) * 100
    fillPercent = min(max(fillPercent, 0), 100)

    if fillPercent > 0 then
        local fillRadius = radius * (fillPercent / 100)
        self:FilledCircle(x, y, z, fillRadius)
    end
end;

DrawLib.Outline = function(self, x, y, z, radius)
    if not (x and y and z and radius) then
        return
    end

    local rims = {
        { wx = x - (circleOffsets[1] * radius), wy = y - (circleOffsets[2] * radius), wz = z },
        { wx = x - (circleOffsets[3] * radius), wy = y - (circleOffsets[4] * radius), wz = z },
        { wx = x - (circleOffsets[5] * radius), wy = y - (circleOffsets[6] * radius), wz = z },
        { wx = x - (circleOffsets[7] * radius), wy = y - (circleOffsets[8] * radius), wz = z },
        { wx = x - (circleOffsets[9] * radius), wy = y - (circleOffsets[10] * radius), wz = z },
    }

    local points = {}
    local allVisible = true
    for i = 1, 5 do
        local sx, sy = self:WorldToScreen(rims[i].wx, rims[i].wy, rims[i].wz)
        if not (sx and sy) then
            allVisible = false
            break
        end
        points[i] = { x = sx, y = sy }
    end

    if allVisible then
        self:Draw3DTexture(points[1], points[2], points[3], points[4], points[5], false, "Textures\\outline")
        return
    end

    local widthScale = radius / 3
    local previousWidth = self.lineWidth or 1
    self:SetWidth(math.max(3, math.min(10, widthScale)))
    self:Circle(x, y, z, radius)
    self:SetWidth(previousWidth)
end;

DrawLib.Draw3DTexture = function(drawContext, point1, point2, point3, point4, point5, use3DTransform, textureSource)
    -- Extract coordinates from the points
    local x1, y1 = point1.x, point1.y
    local x2, y2 = point2.x, point2.y
    local x3, y3 = point3.x, point3.y
    local x4, y4 = point4.x, point4.y
    local x5, y5 = point5.x, point5.y

    -- Calculate line equations for the quadrilateral (a*x + b*y + c = 0)
    local a1, b1, c1 = y1 - y2, x2 - x1, (x1 * y2) - (y1 * x2)
    local a2, b2, c2 = y2 - y3, x3 - x2, (x2 * y3) - (y2 * x3)
    local a3, b3, c3 = y3 - y4, x4 - x3, (x3 * y4) - (y3 * x4)
    local a4, b4, c4 = y4 - y5, x5 - x4, (x4 * y5) - (y4 * x5)

    -- Calculate cross products of line segments
    local crossX, crossY, crossZ = (b1 * c4) - (c1 * b4), (c1 * a4) - (a1 * c4), (a1 * b4) - (b1 * a4)

    -- Store calculated values
    local cx, cy, cz = crossX, crossY, crossZ
    local a5, b5, c5 = a2, b2, c2
    local a6, b6, c6 = a3, b3, c3

    -- Set coordinates for texture mapping
    local ox, oy, oz = x1, y1, 1
    local tx, ty, tz = x5, y5, 1

    -- Calculate texture mapping matrix values
    local m11 = ty * oz
    local m12 = tz * oy
    local m13 = tz * oz
    local m14 = ty * oy
    local m15 = tx * oz
    local m16 = tz * ox
    local m17 = tx * ox
    local m18 = ty * ox
    local m19 = tx * oy

    -- Intermediate matrix calculations
    local m21 = a5 * a6
    local m22 = a5 * b6
    local m23 = a5 * c6
    local m24 = b5 * a6
    local m25 = b5 * b6
    local m26 = b5 * c6
    local m27 = c5 * a6
    local m28 = c5 * b6
    local m29 = c5 * c6

    -- Calculate texture transformation parameters
    local m1, m2, m3, m4

    -- Calculate determinants for perspective transformation
    local det1 = ((((((-cx * m21 * m11) + (cx * m21 * m12)) - (cy * m24 * m11)) - (cy * m27 * m13)) + (cy * m22 * m12) + (cy * m23 * m13) + (cz * m24 * m14) + (cz * m27 * m12)) - (cz * m22 * m14)) - (cz * m23 * m11)

    local det2 = ((((((((cx * m28 * m13) + (cx * m22 * m15)) - (cx * m26 * m13)) - (cx * m24 * m16)) + (cy * m25 * m15)) - (cy * m25 * m16)) + (cz * m26 * m15) + (cz * m24 * m17)) - (cz * m28 * m16)) - (cz * m22 * m17)

    local det3 = ((((((((cx * m27 * m18) + (cx * m28 * m14)) - (cx * m23 * m19)) - (cx * m26 * m14)) - (cy * m27 * m17)) - (cy * m28 * m19)) + (cy * m23 * m17) + (cy * m26 * m18)) - (cz * m29 * m19)) + (cz * m29 * m18)

    local det4 = ((((((((((((((cx * m27 * m13) + (cx * m21 * m15)) - (cx * m22 * m11)) - (cx * m23 * m13)) - (cx * m21 * m16)) + (cx * m24 * m12) + (cy * m24 * m15)) - (cy * m25 * m11)) - (cy * m28 * m13)) - (cy * m22 * m16)) + (cy * m25 * m12) + (cy * m26 * m13)) - (cz * m26 * m11)) - (cz * m24 * m19)) - (cz * m24 * m18)) - (cz * m27 * m16)) + (cz * m28 * m12) + (cz * m22 * m19) + (cz * m22 * m18) + (cz * m23 * m15)

    local det5 = (((((((((((((-cx * m27 * m11) + (cx * m21 * m18) + (cx * m22 * m14) + (cx * m23 * m12)) - (cx * m21 * m19)) - (cx * m24 * m14)) + (cy * m24 * m18) + (cy * m27 * m16) + (cy * m27 * m15) + (cy * m28 * m12)) - (cy * m22 * m19)) - (cy * m23 * m16)) - (cy * m23 * m15)) - (cy * m26 * m11)) + (cz * m26 * m14) + (cz * m29 * m12)) - (cz * m27 * m19)) - (cz * m28 * m14)) - (cz * m29 * m11)) + (cz * m23 * m18)

    local det6 = ((((((((((((-cx * m27 * m16) - (cx * m28 * m11)) - (cx * m28 * m12)) - (cx * m22 * m19)) + (cx * m23 * m15) + (cx * m26 * m11) + (cx * m26 * m12) + (cx * m24 * m18)) - (cy * m24 * m17)) - (cy * m25 * m19)) + (cy * m28 * m15) + (cy * m22 * m17) + (cy * m25 * m18)) - (cy * m26 * m16)) - (cz * m26 * m19)) + (cz * m29 * m15) + (cz * m27 * m17) + (cz * m28 * m18)) - (cz * m29 * m16)) - (cz * m23 * m17)

    -- Normalize determinants
    if (det1 ~= 0) then
        det4 = det4 / det1
        det2 = det2 / det1
        det5 = det5 / det1
        det6 = det6 / det1
        det3 = det3 / det1
        det1 = 1
    elseif (det4 ~= 0) then
        det2 = det2 / det4
        det5 = det5 / det4
        det6 = det6 / det4
        det3 = det3 / det4
        det4 = 1
    elseif (det2 ~= 0) then
        det5 = det5 / det2
        det6 = det6 / det2
        det3 = det3 / det2
        det2 = 1
    elseif (det5 ~= 0) then
        det6 = det6 / det5
        det3 = det3 / det5
        det5 = 1
    elseif (det6 ~= 0) then
        det3 = det3 / det6
        det6 = 1
    else
        return -- Exit if all determinants are zero (degenerate case)
    end

    -- Scale determinants
    det4 = det4 / 2
    det5 = det5 / 2
    det6 = det6 / 2

    -- Calculate transformation parameters
    local A = (det4 * det4) - (det1 * det2)
    local centerX = ((det2 * det5) - (det4 * det6)) / A
    local centerY = ((det1 * det6) - (det4 * det5)) / A

    -- Calculate ellipse parameters
    local B = 2 * ((((det1 * det6 * det6) + (det2 * det5 * det5) + (det3 * det4 * det4)) - (2 * det4 * det5 * det6)) - (det1 * det2 * det3))
    local sqrt = sqrt_2(((det1 - det2) * (det1 - det2)) + (4 * det4 * det4))

    -- === NOT EVERY PROJECTED CIRCLE IS AN ELLIPSE ========================
    --
    -- Reported by a tester 2026-09-27:
    --
    --   bad argument #1 to 'sqrt_2' (expected non-negative argument,
    --   got -41746.823942693)
    --     drawings.lua:1433 in Draw3DTexture
    --     drawings.lua:1265 in FilledCircle
    --     drawings_targets.lua:80 in callback
    --
    -- The FIRST root above cannot fail -- (a-b)^2 + 4c^2 is never negative. The
    -- two below can, and the arithmetic says exactly when.
    --
    -- This is conic-section maths: a circle in the world projects to a CONIC on
    -- screen, and `A` is its discriminant. An ellipse needs A < 0. When the
    -- circle crosses the camera plane -- part of it in front of the eye and part
    -- behind -- the conic degenerates into a parabola or a HYPERBOLA, the
    -- radicand goes negative, and there is no screen-space ellipse to draw. The
    -- tester's -41746 is that case: a target circle on a unit at the camera
    -- plane.
    --
    -- Two more ways these go bad, both real: A == 0 makes the division 0/0 or
    -- x/0, so the radicand arrives as NaN or infinity, and sqrt of infinity is
    -- infinity rather than an error -- a garbage rectangle smeared across the
    -- screen, which is the owner's own 2026-09-25 report about a circle behind
    -- the camera washing the screen in its colour.
    --
    -- So the radicands are computed BEFORE the roots and checked. The negative
    -- and the infinity are caught here outright: negative fails `v >= 0`, and
    -- infinity fails `v < math.huge`.
    --
    -- NaN IS PLATFORM-DEPENDENT AND IS COVERED EITHER WAY. Do not "tidy" this
    -- into a plain `v < 0`, and do not assume the usual IEEE rule that every
    -- comparison against NaN is false -- MEASURED 2026-09-27 in this repo's own
    -- tools/lua51 interpreter (Windows/MSVC), 0/0 is `-nan(ind)` and:
    --
    --     nan ~= nan  -> FALSE      (IEEE says true)
    --     nan < 0     -> TRUE       and nan >= 0 -> TRUE, both at once
    --     math.huge == 1/0 -> FALSE
    --
    -- So on an IEEE Lua the negated conjunction below rejects NaN, and on a
    -- build like that one it does not -- but there sqrt(NaN) returns NaN instead
    -- of throwing, and the `texScale < 0.0003 or texScale ~= texScale` guard
    -- further down then discards the texture. NaN cannot get through both.
    -- Written as a negated conjunction rather than `v < 0` because that is the
    -- form that is correct on an IEEE build, which is the one that throws.
    --
    -- A bare `return` is this function's own idiom for a shape it cannot draw --
    -- see the all-determinants-zero exit a few lines above. Skipping one frame
    -- of one circle is invisible; throwing takes the whole draw callback down,
    -- and with it every other overlay in the same Update.
    local r1sq = B / (A * (sqrt - (det1 + det2)))
    local r2sq = B / (A * (-sqrt - (det1 + det2)))
    if not (r1sq >= 0 and r1sq < math.huge
        and r2sq >= 0 and r2sq < math.huge) then
        return
    end

    local radius1 = sqrt_2(r1sq)
    local radius2 = sqrt_2(r2sq)

    -- Calculate rotation angle
    local angle
    if (det4 == 0) then
        if (det1 < det2) then
            angle = 0
        else
            angle = 0.5 * math.pi
        end
    elseif (det1 < det2) then
        if (det4 < 0) then
            angle = 0.5 * ((0.5 * math.pi) - math.atan((det1 - det2) / (2 * det4)))
        else
            angle = 0.5 * ((-(0.5 * math.pi)) - math.atan((det1 - det2) / (2 * det4)))
        end
    elseif (det4 < 0) then
        angle = 0.5 * ((math.pi - (0.5 * math.pi)) - math.atan((det1 - det2) / (2 * det4)))
    else
        angle = 0.5 * ((math.pi + (0.5 * math.pi)) - math.atan((det1 - det2) / (2 * det4)))
    end

    -- Get or create texture object
    local textureObj = table.remove(drawContext.textures) or false
    if not textureObj then
        textureObj = drawContext.canvas:CreateTexture(nil, "BACKGROUND")
        textureObj:SetDrawLayer("BACKGROUND")
    end
    textureObj:Hide()

    -- Set texture position and size
    local radius = math.max(radius1, radius2)
    radius1 = radius1 * 2
    radius2 = radius2 * 2
    textureObj:SetPoint("TOPLEFT", drawContext.canvas, "TOPLEFT", centerX - radius, centerY + radius)
    textureObj:SetPoint("BOTTOMRIGHT", drawContext.canvas, "TOPLEFT", centerX + radius, centerY - radius)
    textureObj:SetTexture(textureSource)
    textureObj:SetBlendMode("ADD")

    -- Calculate rotation matrix
    local cosAngle = math.cos(-angle)
    local sinAngle = math.sin(-angle)

    -- Double the radius for texture coordinates
    radius = radius * 2
    radius1 = radius1 / radius
    radius2 = radius2 / radius

    -- Apply 3D transform if requested
    if use3DTransform then
        -- Calculate transformed center point
        local dx = (x1 - centerX) / radius
        local dy = (y1 - centerY) / radius

        -- Calculate ellipse parameters in transformed space
        local ellipse1 = sqrt_2(((cosAngle * cosAngle * radius1 * radius1) + (sinAngle * sinAngle * radius2 * radius2)) - (4 * dx * dx))
        local ellipse2 = sqrt_2(((cosAngle * cosAngle * radius2 * radius2) + (sinAngle * sinAngle * radius1 * radius1)) - (4 * dy * dy))

        -- Calculate rotation angle for transformed ellipse
        local rotAngle = (2 * math.atan(((cosAngle * radius1) - ellipse1) / ((sinAngle * radius2) + (2 * dx)))) % (2 * math.pi)
        local testAngle1 = ((2 * math.atan(((-sinAngle * radius1) - ellipse2) / ((cosAngle * radius2) - (2 * dy)))) + math.pi) % (2 * math.pi)
        local testAngle2 = ((2 * math.atan(((-sinAngle * radius1) + ellipse2) / ((cosAngle * radius2) - (2 * dy)))) + math.pi) % (2 * math.pi)

        -- Choose correct angle based on test points
        if (math.abs(rotAngle - testAngle1) < 0.0000001) then
            -- Keep rotAngle as is
        elseif (math.abs(rotAngle - testAngle2) < 1E-07) then
            -- Keep rotAngle as is
        else
            rotAngle = (2 * math.atan(((cosAngle * radius1) + ellipse1) / ((sinAngle * radius2) + (2 * dx)))) % (2 * math.pi)
        end

        -- Calculate sine and cosine of rotation angle
        local cosRot = math.cos(rotAngle)
        local sinRot = math.sin(rotAngle)

        -- Calculate matrix values for perspective transformation
        m1 = (cosAngle * cosRot * radius1) - (sinAngle * sinRot * radius2)
        m2 = (-cosRot * sinAngle * radius2) - (cosAngle * sinRot * radius1)
        m3 = (cosAngle * sinRot * radius2) + (cosRot * sinAngle * radius1)
        m4 = (cosAngle * cosRot * radius2) - (sinAngle * sinRot * radius1)
    else
        -- Simple 2D transformation matrix
        m1 = cosAngle * radius1
        m2 = -sinAngle * radius2
        m3 = sinAngle * radius1
        m4 = cosAngle * radius2
    end

    -- Calculate texture coordinate scaling factor
    local texScale = radius1 * radius2 * 2

    -- Skip if texture is too small or invalid
    if ((texScale < 0.0003) or (texScale ~= texScale)) then
        textureObj:Hide()
        table.insert(drawContext.textures_used, textureObj)
        return
    end

    -- Set texture coordinates for perspective mapping
    textureObj:SetTexCoord(
            0.5 + ((m2 - m4) / texScale),
            0.5 + ((-m1 + m3) / texScale),
            0.5 + ((-m2 - m4) / texScale),
            0.5 + ((m1 + m3) / texScale),
            0.5 + ((m4 + m2) / texScale),
            0.5 + ((-m3 - m1) / texScale),
            0.5 + ((m4 - m2) / texScale),
            0.5 + ((-m3 + m1) / texScale)
    )

    -- Apply color
    local alpha = drawContext.color[4]
    if (alpha < 0) then
        alpha = 0
    elseif (alpha > 1) then
        alpha = 1
    end
    textureObj:SetVertexColor(drawContext.color[1], drawContext.color[2], drawContext.color[3], alpha)

    -- Show and track texture
    textureObj:Show()
    table.insert(drawContext.textures_used, textureObj)

    return textureObj
end

DrawLib.Texture = function(self, textureData, worldX, worldY, worldZ, alphaOverride)
    -- Extract texture properties
    local texturePath = textureData['texture'];
    local width = textureData['width'];
    local height = textureData['height'];
    local texLeft = textureData['left'];
    local texRight = textureData['right'];
    local texTop = textureData['top'];
    local texBottom = textureData['bottom'];
    local scale = textureData['scale'];
    local alpha = textureData['alpha'] or alphaOverride or 1;

    -- Validate required parameters
    if (not texturePath or not width or not height or not worldX or not worldY or not worldZ) then
        return ;
    end

    -- Set default texture coordinates if not provided
    if (not texLeft or not texRight or not texTop or not texBottom) then
        texLeft = 0;
        texRight = 1;
        texTop = 0;
        texBottom = 1;
    end

    -- Calculate scale if not provided
    if not scale then
        local camX, camY, camZ = self:CameraPosition();
        scale = width / self:Distance(worldX, worldY, worldZ, camX, camY, camZ);
    end

    -- Convert world position to screen coordinates
    local screenX, screenY = self:WorldToScreen(worldX, worldY, worldZ);
    if (not screenX or not screenY) then
        return ;
    end

    -- Calculate scaled dimensions
    local scaledWidth = width * scale;
    local scaledHeight = height * scale;

    -- Center the texture
    screenX = screenX - (scaledWidth * 0.5);
    screenY = screenY + (scaledHeight * 0.5);

    -- Calculate bottom-right corner
    local bottomX = screenX + scaledWidth;
    local bottomY = screenY - scaledHeight;

    -- Get or create texture object
    local textureObj = tremove(self.textures) or false;
    if not textureObj then
        textureObj = self.canvas:CreateTexture(nil, "BACKGROUND");
        textureObj:SetDrawLayer("BACKGROUND");
    end

    -- Configure texture
    textureObj:ClearAllPoints();
    textureObj:SetTexture(texturePath);
    textureObj:SetTexCoord(texLeft, texRight, texTop, texBottom);
    textureObj:SetWidth(width);
    textureObj:SetHeight(height);

    -- Handle degenerate case where texture has no size
    if ((screenX == bottomX) and (screenY == bottomY)) then
        textureObj:SetPoint("TOPLEFT", self.relative, "TOPLEFT", screenX, screenY);
        textureObj:SetPoint("BOTTOMRIGHT", self.relative, "TOPLEFT", bottomX + 1, bottomY - 1);
    end

    -- Position texture on screen
    textureObj:SetPoint("TOPLEFT", self.relative, "TOPLEFT", screenX, screenY);
    textureObj:SetPoint("BOTTOMRIGHT", self.relative, "TOPLEFT", bottomX, bottomY);
    textureObj:SetVertexColor(1, 1, 1, 1);
    textureObj:SetAlpha(alpha);
    textureObj:Show();

    tinsert(self.textures_used, textureObj);
end;
DrawLib.ClearCanvas = function(self)
    -- Clear all used lines
    for i = #self.lines_used, 1, -1 do
        self.lines_used[i]:Hide();
        tinsert(self.lines, tremove(self.lines_used));
    end

    -- Clear all used strings
    for i = #self.strings_used, 1, -1 do
        self.strings_used[i]:Hide();
        tinsert(self.strings, tremove(self.strings_used));
    end

    -- Clear all used textures
    for i = #self.textures_used, 1, -1 do
        self.textures_used[i]:Hide();
        self.textures_used[i]:SetTexture("");
        self.textures_used[i]:SetTexCoord(0, 1, 0, 1);
        tinsert(self.textures, tremove(self.textures_used));
    end

    -- Clear all used triangles
    for i = #self.triangles_used, 1, -1 do
        self.triangles_used[i]:Hide();
        tinsert(self.triangles, tremove(self.triangles_used));
    end
end;
DrawLib.Update = function(self)
    -- Clear the canvas before redrawing
    self:ClearCanvas();

    -- Execute all registered callbacks
    for _, callback in ipairs(self.callbacks) do
        callback(self);
    end
end;
local rad_4 = rad_5(45);
local v86 = { { 0, 0, 0, 1.5, 0, 0 }, { 1.5, 0, 0, 1.2000000000000455, 0.2, -0.2 }, { 1.5, 0, 0, 1.2000000000000455, -0.2, 0.2 } };
local v87 = { { 0, 0, 0, 0, 1.5, 0 }, { 0, 1.5, 0, 0.2, 1.2000000000000002, -0.2 }, { 0, 1.5, 0, -0.20000000000004547, 1.2, 0.2 } };
local v88 = { { 0, 0, 0, 0, 0, 1.5 }, { 0, 0, 1.5, 0.2, -0.2, 1.2000000000000002 }, { 0, 0, 1.5, -0.20000000000004547, 0.19999999999998863, 1.2000000000000002 } };
DrawLib.HexToRGB = function(self, hexColor)
    -- Remove # if present
    hexColor = hexColor:gsub("#", "");

    if (len(hexColor) == 3) then
        -- 3-character hex (RGB) - expand each character
        return tonumber("0x" .. hexColor:sub(1, 1) .. hexColor:sub(1, 1)),
        tonumber("0x" .. hexColor:sub(2, 2) .. hexColor:sub(2, 2)),
        tonumber("0x" .. hexColor:sub(3, 3) .. hexColor:sub(3, 3)),
        255;
    elseif (len(hexColor) == 6) then
        -- 6-character hex (RRGGBB)
        return tonumber("0x" .. hexColor:sub(1, 2)),
        tonumber("0x" .. hexColor:sub(3, 4)),
        tonumber("0x" .. hexColor:sub(5, 6)),
        255;
    elseif (len(hexColor) == 8) then
        -- 8-character hex (RRGGBBAA) with alpha
        return tonumber("0x" .. hexColor:sub(1, 2)),
        tonumber("0x" .. hexColor:sub(3, 4)),
        tonumber("0x" .. hexColor:sub(5, 6)),
        tonumber("0x" .. hexColor:sub(7, 8));
    end
end;

DrawLib.Helper = function(self)
    -- Get player position and dimensions
    local playerX, playerY, playerZ = AA['player'].position();
    local playerHeight = AA['player']['height'];

    -- Save current drawing state
    local savedR, savedG, savedB, savedA, savedWidth = self.color[1], self.color[2], self.color[3], self.color[4], self.line_width;

    -- Draw X axis (red)
    self:SetColor(self.colors.red);
    self:SetWidth(1);
    self:Array(v86, playerX, playerY, playerZ, rad_4, false, false);
    self:Text("X", "GameFontNormal", playerX + playerHeight, playerY, playerZ);

    -- Draw Y axis (green)
    self:SetColor(self.colors.green);
    self:SetWidth(1);
    self:Array(v87, playerX, playerY, playerZ, false, -rad_4, false);
    self:Text("Y", "GameFontNormal", playerX, playerY + playerHeight, playerZ);

    -- Draw Z axis (blue)
    self:SetColor(self.colors.blue);
    self:SetWidth(1);
    self:Array(v88, playerX, playerY, playerZ, false, false, false);
    self:Text("Z", "GameFontNormal", playerX, playerY, playerZ + playerHeight);

    -- Restore original drawing state
    self.color[1], self.color[2], self.color[3], self.color[4], self.line_width = savedR, savedG, savedB, savedA, savedWidth;
end;

DrawLib.Enable = function(self)
    -- Set up the update callback
    self.canvas:SetScript("OnUpdate", function()
        self:Update();
    end);
    self.enabled = true;
end;

DrawLib.Disable = function(self)
    -- Clear the canvas first
    self:ClearCanvas();

    -- Remove update callback
    self.canvas:SetScript("OnUpdate", function()
    end);
    self.enabled = false;

    -- Reset all collections
    self.callbacks = {};
    self.lines = {};
    self.lines_used = {};
    self.strings = {};
    self.strings_used = {};
    self.textures = {};
    self.textures_used = {};
    self.triangles = {};
    self.triangles_used = {};

    -- Reset drawing state
    self.color = { 0.17, 0.72, 0.87 };  -- Default color
    self.line_width = 1;
end;
DrawLib.Enabled = function(self)
    return self.enabled;
end;
DrawLib.Sync = function(self, callback)
    tinsert(self.callbacks, callback);
end;

DrawLib.New = function(parent, frame)
    local drawer = {
        canvas = CreateFrame("Frame", nil, frame or WorldFrame),
        callbacks = {},
        lines = {},
        lines_used = {},
        strings = {},
        strings_used = {},
        textures = {},
        textures_used = {},
        triangles = {},
        triangles_used = {},
        color = { parent:HexToRGB("50c3ff") },
        line_width = 1,
        enabled = false,
        relative = (frame or WorldFrame),
        arcSegments = 24, -- Number of segments for arcs/circles
        arcInnerRadius = 0.01, -- Inner radius ratio when center off-screen (1%)
        -- Rectangle configuration  
        rectSegmentsPerSide = 1, -- Subdivision per side when clamping
        rectInnerScale = 0.01, -- Inner rectangle scale when off-screen (1%)
        -- Clipping configuration
        clipSamples = 1, -- Number of samples for segment visibility detection (minimal)
        lineClampIters = 4, -- Binary search iterations for edge clamping (reduced)
        seamEps = 0.35              -- Triangle seam epsilon for overlap prevention
    }

    drawer.scale = drawer.relative:GetScale()
    drawer.width, drawer.height = drawer.relative:GetSize()
    drawer.canvas:SetAllPoints(drawer.relative)

    drawer.WorldToScreen = function(self, x, y, z)
        local screenX, screenY, isVisible = WorldToScreen(x, y, z)

        if isVisible == false then
            return false
        end

        local scale = self.scale
        screenX = (screenX * self.width) * scale
        if usingNoName then
            screenY = -(screenY * self.height) * scale
            local margin = 400
            if (screenX > (self.width + margin) or screenX < -margin) then
                return false
            end
            if (screenY > margin or abs(screenY) > (self.height + margin)) then
                return false
            end
            return screenX, screenY
        end

        local height = self.height * scale
        screenY = height - (screenY * self.height) * scale

        return screenX, -screenY
    end

    -- Raw projection: returns screenX, screenY even when off-screen.
    -- Third return is the original visibility flag (may be false).
    drawer.WorldToScreenRaw = function(self, x, y, z)
        local screenX, screenY, isVisible = WorldToScreen(x, y, z)
        local scale = self.scale
        screenX = (screenX * self.width) * scale
        if usingNoName then
            screenY = -(screenY * self.height) * scale
            return screenX, screenY, isVisible
        end

        local height = self.height * scale
        screenY = height - (screenY * self.height) * scale
        return screenX, -screenY, isVisible
    end

    return setmetatable(drawer, { __index = parent })
end

do
    -- Initialize the main drawing context
    local drawContext = DrawLib:New();
    local originalRectangle = drawContext.Rectangle;

    -- Create a modified Rectangle function that offsets the position
    local function offsetRectangle(self, centerX, centerY, centerZ, halfWidth, halfHeight, rotation)
        -- Adjust dimensions
        halfHeight = halfHeight / 2;
        halfWidth = halfWidth / 2;

        -- Apply rotation-based offset
        rotation = AA.rotate(rotation, -pi * 2);
        centerX = centerX + (halfHeight * cos(rotation));
        rotation = AA.rotate(rotation, -pi / 2);
        centerY = centerY + (halfHeight * sin(rotation));

        -- Call original Rectangle with modified parameters
        return originalRectangle(self, centerX, centerY, centerZ, halfWidth, halfHeight, rotation);
    end

    drawContext.Rectangle = offsetRectangle;

    -- Register the main drawing callback
    drawContext:Sync(function(context)
        player = player or AA.player;

        if AA.saved.debug_drawings then
            for _, friend in pairs(AA.friends) do
                local x, y, z = friend.position()
                context:SetColor(100, 225, 100, 55)
                context:FilledCircle(x, y, z, 2)

                if friend.class2 then
                    local color = friend.classColor
                    if color then
                        context:SetColor(color[1], color[2], color[3], 245)
                        context:Outline(x, y, z, 2)
                    end
                end
            end

            for _, enemy in pairs(AA.enemies) do
                local x, y, z = enemy.position()
                context:SetColor(225, 100, 100, 55)
                context:FilledCircle(x, y, z, 2)

                if enemy.class2 then
                    local color = enemy.classColor
                    if color then
                        context:SetColor(color[1], color[2], color[3], 245)
                        context:Outline(x, y, z, 2)
                    end
                end
            end
        end

        if (AA.debugSmartAoE and AA.pointsDraw) then
            context:SetColor(255, 1, 1, 255);
            for index, point in ipairs(AA.pointsDraw) do
                local x, y, z = point.x, point.y, point.z;
                if (index > 1) then
                    local alpha = (((#AA.pointsDraw - index) / #AA.pointsDraw) * 78) + 5;
                    context:SetColor(255, 255, 255, alpha);
                end
                context:FilledCircle(x, y, z, 0.15);
            end
        end

        if not AA.saved.disableDrawings then
            if not AA._session_valid or not AA._routine_loaded then
                return
            end

            if not AA.lastTick then
                return
            end

            for _, callback in ipairs(AA.DrawCallbacks) do
                if AA.DrawProfiler then
                    -- Match spell-profiler timing: debugprofilestart/stop in ms
                    local __2 = debugprofilestart()  -- starts measuring
                    callback(context)
                    local elapsed = debugprofilestop()  -- elapsed since start, in ms
                    AA.ProfileDraw(callback, elapsed)
                else
                    callback(context)
                end
            end
        end
    end);

    drawContext:Enable();
end

-- Register path drawing callback
AA.Draw(function(context)
    context:SetColor(255, 200, 60, 200);
    context:SetWidth(1.0);

    -- Draw all registered paths
    for _, path in ipairs(AA.PathsToDraw) do
        for index, point in ipairs(path) do
            local nextPoint = path[index + 1];
            if nextPoint then
                context:Line(point.x, point.y, point.z, nextPoint.x, nextPoint.y, nextPoint.z);
            end
        end
    end
end);
