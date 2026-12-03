-- PORTED TO AA -- aa/ported/utils/nav.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/utils/nav.lua.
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

local unlocker, AA = ...
local tinsert, type = tinsert, type
local sqrt, cos, sin, pi = math.sqrt, math.cos, math.sin, math.pi
local ObjectPosition = AA.ObjectPosition or ObjectPosition

local function getSquaredDistance2D(point1, point2, axis1, axis2)
    local dx = point1[axis1] - point2[axis1]
    local dy = point1[axis2] - point2[axis2]
    return (dx * dx) + (dy * dy)
end

local function getPointToSegmentDistanceSquared(point, segmentStart, segmentEnd, axis1, axis2)
    local startX = segmentStart[axis1]
    local startY = segmentStart[axis2]
    local deltaX = segmentEnd[axis1] - startX
    local deltaY = segmentEnd[axis2] - startY

    if (deltaX ~= 0 or deltaY ~= 0) then
        local t = ((point[axis1] - startX) * deltaX + (point[axis2] - startY) * deltaY) / (deltaX * deltaX + deltaY * deltaY)
        if (t > 1) then
            startX = segmentEnd[axis1]
            startY = segmentEnd[axis2]
        elseif (t > 0) then
            startX = startX + deltaX * t
            startY = startY + deltaY * t
        end
    end

    deltaX = point[axis1] - startX
    deltaY = point[axis2] - startY
    return deltaX * deltaX + deltaY * deltaY
end

local function simplifyRadialDistance(points, tolerance, axis1, axis2)
    local previousPoint = points[1]
    local newPoints = { previousPoint }
    local point

    for i = 2, #points do
        point = points[i]
        if (getSquaredDistance2D(point, previousPoint, axis1, axis2) > tolerance) then
            tinsert(newPoints, point)
            previousPoint = point
        end
    end

    if (previousPoint ~= point) then
        tinsert(newPoints, point)
    end

    return newPoints
end

local function simplifyDouglasPeuckerStep(points, first, last, tolerance, simplified, axis1, axis2)
    local maxDistance = tolerance
    local index

    for i = first + 1, last do
        local distance = getPointToSegmentDistanceSquared(points[i], points[first], points[last], axis1, axis2)
        if (distance > maxDistance) then
            index = i
            maxDistance = distance
        end
    end

    if (maxDistance > tolerance) then
        if (index - first > 1) then
            simplifyDouglasPeuckerStep(points, first, index, tolerance, simplified, axis1, axis2)
        end
        tinsert(simplified, points[index])
        if (last - index > 1) then
            simplifyDouglasPeuckerStep(points, index, last, tolerance, simplified, axis1, axis2)
        end
    end
end

local function simplifyDouglasPeucker(points, tolerance, axis1, axis2)
    local last = #points
    local simplified = { points[1] }

    simplifyDouglasPeuckerStep(points, 1, last, tolerance, simplified, axis1, axis2)
    tinsert(simplified, points[last])

    return simplified
end

local immerseOL = AA['immerseOL']

AA.simplifyPath = function(points, tolerance, highQuality, axis1, axis2)
    if (#points <= 2) then
        return points
    end

    local squaredTolerance = ((tolerance ~= nil) and (tolerance ^ 2)) or 1
    axis1 = axis1 or "x"
    axis2 = axis2 or "y"

    points = (highQuality and points) or simplifyRadialDistance(points, squaredTolerance, axis1, axis2)
    points = simplifyDouglasPeucker(points, squaredTolerance, axis1, axis2)

    immerseOL(points)
    return points
end

local PathTypes = AA.PathTypes
local flightFibSphereCache

AA.path = function(start, target, options)
    options = options or {}
    if options.smooth == nil then
        options.smooth = true
    end
    if options.water == nil then
        options.water = true
    end

    local startX, startY, startZ
    local endX, endY, endZ

    if type(start) == "table" then
        if start.position then
            startX, startY, startZ = start.position()
        elseif start.x and start.y and start.z then
            startX, startY, startZ = start.x, start.y, start.z
        end
    end

    if type(target) == "table" then
        if target.position then
            endX, endY, endZ = target.position()
        elseif target.x and target.y and target.z then
            endX, endY, endZ = target.x, target.y, target.z
        end
    end

    if not (startX and startY and startZ and endX and endY and endZ) then
        return false
    end

    if type(startX) ~= "number" or type(startY) ~= "number" or type(startZ) ~= "number" or
            type(endX) ~= "number" or type(endY) ~= "number" or type(endZ) ~= "number" then
        return false
    end

    if startX ~= startX or startY ~= startY or startZ ~= startZ or
            endX ~= endX or endY ~= endY or endZ ~= endZ then
        return false
    end

    local mapId = AA.mapID
    if not mapId then
        return false
    end

    if (AA.__unlocker == "noname") then
        local path = GenerateLocalPath(mapId, startX, startY, startZ, endX, endY, endZ, nil, options.smooth)
        path = path or { { x = startX, y = startY, z = startZ }, { x = endX, y = endY, z = endZ } }

        if path then
            for i = 1, #path do
                if path[i] then
                    if type(path[i].x) == "string" then
                        path[i].x = tonumber(path[i].x)
                    end
                    if type(path[i].y) == "string" then
                        path[i].y = tonumber(path[i].y)
                    end
                    if type(path[i].z) == "string" then
                        path[i].z = tonumber(path[i].z)
                    end
                end
            end
        end

        immerseOL(path)
        return path
    else
        local path, pathType

        if IsFlying() then
            path = AA.GetFlightRoute(startX, startY, startZ, endX, endY, endZ)
            pathType = PathTypes.PATHFIND_NOT_USING_PATH
        else
            path, pathType = GeneratePath(startX, startY, startZ, endX, endY, endZ, mapId, options)

            if (pathType == PathTypes.PATHFIND_NOPATH and not path) then
                return false
            end
        end

        path = path or {}
        immerseOL(path)
        return path, pathType
    end
end

AA['Nav'] = AA['Path']

AA.GetFlightRoute = function(startX, startY, startZ, endX, endY, endZ)
    local flyDistanceCheck = 25
    local flyCollisionFlags = bit.bor(0x1, 0x2, 0x10, 0x20, 0x100, 0x10000, 0x20000, 0x100000, 0x200000)
    if AA.ClampTraceFlags then flyCollisionFlags = AA.ClampTraceFlags(flyCollisionFlags) end -- classic: 0x111 only
    local fibSphere = flightFibSphereCache
    local function isFinite(value)
        return value == value and value ~= math.huge and value ~= -math.huge
    end

    if not fibSphere then
        fibSphere = {}
        local phi = pi * (3.0 - sqrt(5.0))

        for i = 1, 500 do
            local y = 1 - ((i - 1) / 499) * 2
            local radiusSquared = 1 - y * y
            if radiusSquared < 0 then
                radiusSquared = 0
            end
            local radius = sqrt(radiusSquared)
            local theta = phi * i
            local pointX = cos(theta) * radius
            local pointZ = sin(theta) * radius
            if isFinite(pointX) and isFinite(y) and isFinite(pointZ) then
                tinsert(fibSphere, {
                    x = pointX,
                    y = y,
                    z = pointZ,
                })
            end
        end

        flightFibSphereCache = fibSphere
    end

    local function lineCollides(startPx, startPy, startPz, endPx, endPy, endPz)
        if not (isFinite(startPx) and isFinite(startPy) and isFinite(startPz) and isFinite(endPx) and isFinite(endPy) and isFinite(endPz)) then
            return true
        end
        local hitX, hitY, hitZ = TraceLine(startPx, startPy, startPz, endPx, endPy, endPz, flyCollisionFlags)
        return not (hitX == 0 and hitY == 0 and hitZ == 0)
    end

    local function buildTraceSphere(centerX, centerY, centerZ, dist, destX2, destY2, destZ2)
        local sphere = {}
        for i = 1, #fibSphere do
            local point = fibSphere[i]
            local pointX = centerX + (point.x * dist)
            local pointY = centerY + (point.y * dist)
            local pointZ = centerZ + (point.z * dist)
            if isFinite(pointX) and isFinite(pointY) and isFinite(pointZ) then
                tinsert(sphere, { pointX, pointY, pointZ })
            end
        end
        if destX2 and destY2 and destZ2 and isFinite(destX2) and isFinite(destY2) and isFinite(destZ2) then
            tinsert(sphere, { destX2, destY2, destZ2 })
        end
        return sphere
    end

    local function filterSphere(centerX, centerY, centerZ, sphere)
        local goodDirections = {}
        for i = 1, #sphere do
            local point = sphere[i]
            if not lineCollides(centerX, centerY, centerZ, point[1], point[2], point[3]) then
                tinsert(goodDirections, point)
            end
        end
        return goodDirections
    end

    local function closestToDestination(sphere)
        local closestPoint
        local closestDistance = math.huge
        local px, py, pz = ObjectPosition("player")

        for i = 1, #sphere do
            local point = sphere[i]
            if isFinite(point[1]) and isFinite(point[2]) and isFinite(point[3]) then
                local distance = AA.Distance(point[1], point[2], point[3], endX, endY, endZ)
                if isFinite(distance) then
                    if point[3] >= endZ and point[3] > pz then
                        distance = distance * 0.8
                    end

                    if distance < closestDistance then
                        closestPoint = point
                        closestDistance = distance
                    end
                end
            end
        end

        return closestPoint
    end

    local path = {
        { x = startX, y = startY, z = startZ },
    }
    local seededStartZ = startZ + (ObjectHeight("player") / 2)
    local lastPoint = closestToDestination(filterSphere(startX, startY, seededStartZ, buildTraceSphere(startX, startY, seededStartZ, flyDistanceCheck)))
    if not lastPoint then
        tinsert(path, {
            x = endX,
            y = endY,
            z = endZ,
        })
        return path
    end

    tinsert(path, {
        x = lastPoint[1],
        y = lastPoint[2],
        z = lastPoint[3],
    })

    local attempts = 0
    while AA.Distance(lastPoint[1], lastPoint[2], lastPoint[3], endX, endY, endZ) > flyDistanceCheck and attempts < 100 do
        local nextPoint = closestToDestination(
                filterSphere(
                        lastPoint[1],
                        lastPoint[2],
                        lastPoint[3],
                        buildTraceSphere(lastPoint[1], lastPoint[2], lastPoint[3], flyDistanceCheck, endX, endY, endZ)
                )
        )
        if not nextPoint then
            break
        end
        lastPoint = nextPoint
        tinsert(path, {
            x = lastPoint[1],
            y = lastPoint[2],
            z = lastPoint[3],
        })
        attempts = attempts + 1
    end

    tinsert(path, {
        x = endX,
        y = endY,
        z = endZ,
    })

    return path
end

local lastMoveToTime = 0
local lastMoveToX, lastMoveToY, lastMoveToZ = 0, 0, 0

local function smartMoveTo(x, y, z)
    local now = GetTime()
    if now - lastMoveToTime < 0.1 then
        return true
    end

    local dx = x - lastMoveToX
    local dy = y - lastMoveToY
    local dz = z - lastMoveToZ
    if (dx * dx + dy * dy + dz * dz) < 1 and AA.player.moving then
        return true
    end

    MoveTo(x, y, z)
    lastMoveToTime = now
    lastMoveToX, lastMoveToY, lastMoveToZ = x, y, z
    return true
end

AA.MovePath = function(path)
    if type(path) ~= "table" or #path < 2 then
        return false
    end

    local player = AA.player
    local speed = player.speed2 or 7
    local threshold = 0.35 + (speed / 7)

    for i = 2, #path do
        local point = path[i]
        local dx = point.x - player.x
        local dy = point.y - player.y
        local dz = point.z - player.z
        local dist = sqrt(dx * dx + dy * dy + dz * dz)

        if dist > threshold then
            if dist < (1 + threshold) and i < #path then
                local nextPoint = path[i + 1]
                local px, py, pz = player.position()
                local angle = AA.anglesBetween(px, py, pz, nextPoint.x, nextPoint.y, nextPoint.z)
                return smartMoveTo(point.x + cos(angle) * threshold, point.y + sin(angle) * threshold, point.z)
            end

            return smartMoveTo(point.x, point.y, point.z)
        end
    end

    local last = path[#path]
    return smartMoveTo(last.x, last.y, last.z)
end

local GetBestMapForUnit = C_Map.GetBestMapForUnit
local GetPlayerMapPosition = AA.protected.GetPlayerMapPosition
local GetWorldPosFromMapPos = AA.protected.GetWorldPosFromMapPos
local GetMapWorldSize = C_Map.GetMapWorldSize

AA.MapToWorldPosition = function(mapID, mapX, mapY)
    local playerMapID = GetBestMapForUnit("player")
    local playerMapPosition = GetPlayerMapPosition(playerMapID, "player")

    local playerContinentID, playerWorldPosition = GetWorldPosFromMapPos(playerMapID, playerMapPosition)
    local destContinentID, destWorldPosition = GetWorldPosFromMapPos(mapID, { x = mapX, y = mapY })

    local eastYards, southYards

    if playerContinentID and destContinentID and playerContinentID == destContinentID then
        eastYards = destWorldPosition.x - playerWorldPosition.x
        southYards = destWorldPosition.y - playerWorldPosition.y
    else
        local resolveMapID = mapID
        local playerPos = playerMapPosition

        if playerMapID ~= mapID then
            playerPos = GetPlayerMapPosition(mapID, "player")
            if not playerPos then
                playerPos = playerMapPosition
                resolveMapID = playerMapID
            end
        end

        local width, height = GetMapWorldSize(resolveMapID)
        if not width or width == 0 then
            return
        end

        local destX, destY = mapX, mapY
        if resolveMapID ~= mapID then
            destX, destY = nil, nil
        end

        if not destX then
            return
        end

        eastYards = (destX - playerPos.x) * width
        southYards = (destY - playerPos.y) * height
    end

    return AA.player.x - southYards, AA.player.y - eastYards, AA.player.z
end

AA.DrawPath = function(path)
    if (type(path) ~= "table") then
        return
    end

    if (not path[1] or not path[1]['x']) then
        return
    end

    tinsert(AA.PathsToDraw, path)
end
