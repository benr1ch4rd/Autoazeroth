--[[
    aalib/vec3.lua -- 3D Vector Library for the host
    ===============================================
    Immutable-style 3D vector with full operator overloading.
    Designed for WoW world coordinates (X, Y, Z).

    Usage:
        local Vec3 = Host:Require('/scripts/aalib/vec3')
        local pos  = Vec3(ObjectPosition("player"))
        local target = Vec3(ObjectPosition("target"))
        local dist = pos:distanceTo(target)
        local dir  = (target - pos):normalized()
]]

local Vec3 = {}
Vec3.__index = Vec3

-- Constructor
function Vec3.new(x, y, z)
    return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, Vec3)
end

setmetatable(Vec3, {
    __call = function(_, ...)
        local args = { ... }
        if #args == 1 and type(args[1]) == "table" then
            return Vec3.fromTable(args[1])
        end
        return Vec3.new(args[1], args[2], args[3])
    end
})

---------------------------------------------------------------------------
-- Static constructors
---------------------------------------------------------------------------

function Vec3.zero()    return Vec3(0, 0, 0) end
function Vec3.one()     return Vec3(1, 1, 1) end

--- WoW coordinate system helpers
function Vec3.origin()  return Vec3(0, 0, 0) end

--- Create from ObjectPosition() return values
--- Usage: Vec3(ObjectPosition("player"))
function Vec3.fromTable(t)
    if t[1] ~= nil then
        return Vec3(t[1], t[2], t[3])
    end
    return Vec3(t.x or 0, t.y or 0, t.z or 0)
end

--- Create from a Host object identifier
--- Usage: Vec3.fromObject(Object("target"))
function Vec3.fromObject(obj)
    local x, y, z = ObjectPosition(obj)
    return Vec3(x, y, z)
end

--- Create from spherical coordinates (radius, theta, phi)
function Vec3.fromSpherical(radius, theta, phi)
    return Vec3(
        radius * math.sin(theta) * math.cos(phi),
        radius * math.sin(theta) * math.sin(phi),
        radius * math.cos(theta)
    )
end

--- Create a direction vector from a yaw angle (radians)
function Vec3.fromYaw(yaw)
    return Vec3(math.cos(yaw), math.sin(yaw), 0)
end

---------------------------------------------------------------------------
-- Basic operations (all return new Vec3)
---------------------------------------------------------------------------

function Vec3:clone()
    return Vec3(self.x, self.y, self.z)
end

function Vec3:add(v)
    return Vec3(self.x + v.x, self.y + v.y, self.z + v.z)
end

function Vec3:sub(v)
    return Vec3(self.x - v.x, self.y - v.y, self.z - v.z)
end

function Vec3:mul(s)
    if type(s) == "table" then
        return Vec3(self.x * s.x, self.y * s.y, self.z * s.z)
    end
    return Vec3(self.x * s, self.y * s, self.z * s)
end

function Vec3:div(s)
    if type(s) == "table" then
        return Vec3(self.x / s.x, self.y / s.y, self.z / s.z)
    end
    return Vec3(self.x / s, self.y / s, self.z / s)
end

function Vec3:neg()
    return Vec3(-self.x, -self.y, -self.z)
end

function Vec3:abs()
    return Vec3(math.abs(self.x), math.abs(self.y), math.abs(self.z))
end

function Vec3:floor()
    return Vec3(math.floor(self.x), math.floor(self.y), math.floor(self.z))
end

function Vec3:ceil()
    return Vec3(math.ceil(self.x), math.ceil(self.y), math.ceil(self.z))
end

function Vec3:round()
    return Vec3(
        math.floor(self.x + 0.5),
        math.floor(self.y + 0.5),
        math.floor(self.z + 0.5)
    )
end

function Vec3:lerp(v, t)
    t = math.max(0, math.min(1, t))
    return Vec3(
        self.x + (v.x - self.x) * t,
        self.y + (v.y - self.y) * t,
        self.z + (v.z - self.z) * t
    )
end

--- Smooth step interpolation
function Vec3:smoothLerp(v, t)
    t = t * t * (3 - 2 * t)
    return self:lerp(v, t)
end

--- Clamp each component
function Vec3:clamp(minVal, maxVal)
    return Vec3(
        math.max(minVal, math.min(maxVal, self.x)),
        math.max(minVal, math.min(maxVal, self.y)),
        math.max(minVal, math.min(maxVal, self.z))
    )
end

--- Clamp vector length
function Vec3:clampLength(maxLen)
    local len = self:length()
    if len > maxLen then
        return self:normalized():mul(maxLen)
    end
    return self:clone()
end

--- Reflect across a normal
function Vec3:reflect(normal)
    local d = 2 * self:dot(normal)
    return Vec3(
        self.x - d * normal.x,
        self.y - d * normal.y,
        self.z - d * normal.z
    )
end

--- Project vector onto another
function Vec3:project(v)
    local d = v:dot(v)
    if d == 0 then return Vec3.zero() end
    local s = self:dot(v) / d
    return v:mul(s)
end

--- Rotate around Y axis (yaw) -- horizontal plane rotation
--- This is the main rotation for WoW movement
function Vec3:rotateYaw(angle)
    local c, s = math.cos(angle), math.sin(angle)
    return Vec3(
        self.x * c - self.y * s,
        self.x * s + self.y * c,
        self.z
    )
end

--- Rotate around X axis (pitch)
function Vec3:rotatePitch(angle)
    local c, s = math.cos(angle), math.sin(angle)
    return Vec3(
        self.x,
        self.y * c - self.z * s,
        self.y * s + self.z * c
    )
end

--- Rotate around Z axis (roll)
function Vec3:rotateRoll(angle)
    local c, s = math.cos(angle), math.sin(angle)
    return Vec3(
        self.x * c - self.y * s,
        self.x * s + self.y * c,
        self.z
    )
end

--- Move towards target by maxDistance
function Vec3:moveTowards(target, maxDistance)
    local diff = target - self
    local dist = diff:length()
    if dist <= maxDistance or dist == 0 then
        return target:clone()
    end
    return self:add(diff:normalized():mul(maxDistance))
end

---------------------------------------------------------------------------
-- Properties
---------------------------------------------------------------------------

--- Squared length (fast comparison)
function Vec3:lengthSq()
    return self.x * self.x + self.y * self.y + self.z * self.z
end

--- Euclidean length
function Vec3:length()
    return math.sqrt(self:lengthSq())
end

--- Length of X/Y only (horizontal distance, ignores Z)
function Vec3:lengthHorizontal()
    return math.sqrt(self.x * self.x + self.y * self.y)
end

--- Normalized copy (length 1)
function Vec3:normalized()
    local len = self:length()
    if len == 0 then return Vec3(0, 0, 0) end
    return Vec3(self.x / len, self.y / len, self.z / len)
end

--- Yaw angle (radians) -- angle on the horizontal plane
function Vec3:yaw()
    return math.atan2(self.y, self.x)
end

--- Pitch angle (radians) -- vertical angle
function Vec3:pitch()
    return math.atan2(self.z, self:lengthHorizontal())
end

---------------------------------------------------------------------------
-- Products
---------------------------------------------------------------------------

--- Dot product
function Vec3:dot(v)
    return self.x * v.x + self.y * v.y + self.z * v.z
end

--- Cross product
function Vec3:cross(v)
    return Vec3(
        self.y * v.z - self.z * v.y,
        self.z * v.x - self.x * v.z,
        self.x * v.y - self.y * v.x
    )
end

--- Triple scalar product (a:triple(b, c))
function Vec3:triple(b, c)
    return self:dot(b:cross(c))
end

---------------------------------------------------------------------------
-- Distance
---------------------------------------------------------------------------

function Vec3:distanceTo(v)
    return (v - self):length()
end

function Vec3:distanceToSq(v)
    return (v - self):lengthSq()
end

--- Horizontal distance (X/Y only, ignores Z/height difference)
function Vec3:distanceToHorizontal(v)
    local dx = v.x - self.x
    local dy = v.y - self.y
    return math.sqrt(dx * dx + dy * dy)
end

---------------------------------------------------------------------------
-- Predicates
---------------------------------------------------------------------------

function Vec3:isZero(epsilon)
    epsilon = epsilon or 1e-9
    return math.abs(self.x) < epsilon
       and math.abs(self.y) < epsilon
       and math.abs(self.z) < epsilon
end

function Vec3:equals(v, epsilon)
    epsilon = epsilon or 1e-9
    return math.abs(self.x - v.x) < epsilon
       and math.abs(self.y - v.y) < epsilon
       and math.abs(self.z - v.z) < epsilon
end

--- Is this position within a sphere?
function Vec3:isInSphere(center, radius)
    return self:distanceTo(center) <= radius
end

--- Is this position within a box?
function Vec3:isInBox(minCorner, maxCorner)
    return self.x >= minCorner.x and self.x <= maxCorner.x
       and self.y >= minCorner.y and self.y <= maxCorner.y
       and self.z >= minCorner.z and self.z <= maxCorner.z
end

---------------------------------------------------------------------------
-- Conversion / WoW helpers
---------------------------------------------------------------------------

function Vec3:toTable()
    return { x = self.x, y = self.y, z = self.z }
end

function Vec3:toArray()
    return { self.x, self.y, self.z }
end

--- Pass to ClickToMove or GenerateLocalPath
--- Usage: pos:unpack() -> x, y, z
function Vec3:unpack()
    return self.x, self.y, self.z
end

---------------------------------------------------------------------------
-- String representation
---------------------------------------------------------------------------

function Vec3:toString(fmt)
    fmt = fmt or "%.1f"
    return string.format("Vec3(" .. fmt .. ", " .. fmt .. ", " .. fmt .. ")",
        self.x, self.y, self.z)
end

function Vec3:toCoordString(fmt)
    fmt = fmt or "%.1f"
    return string.format("X:" .. fmt .. " Y:" .. fmt .. " Z:" .. fmt,
        self.x, self.y, self.z)
end

function Vec3.__tostring(v)
    return v:toString()
end

---------------------------------------------------------------------------
-- Metamethods
---------------------------------------------------------------------------

Vec3.__add      = function(a, b) return a:add(b) end
Vec3.__sub      = function(a, b) return a:sub(b) end
Vec3.__mul      = function(a, b)
    if type(a) == "number" then return b:mul(a) end
    return a:mul(b)
end
Vec3.__div      = function(a, b)
    if type(b) == "number" then return a:div(b) end
    return a:div(b)
end
Vec3.__unm      = function(a) return a:neg() end
Vec3.__eq       = function(a, b) return a:equals(b) end
Vec3.__len      = function(a) return a:length() end  -- #v = length

return Vec3
