--[[
    aalib/vec2.lua -- 2D Vector Library for the host
    ===============================================
    Immutable-style 2D vector with operator overloading via metatables.
    All operations return new Vec2 instances.

    Usage:
        local Vec2 = Host:Require('/scripts/aalib/vec2')
        local a = Vec2(3, 4)
        local b = Vec2(1, 2)
        print(a + b)        --> Vec2(4, 6)
        print(a:length())   --> 5
]]

local Vec2 = {}
Vec2.__index = Vec2

-- Constructor
function Vec2.new(x, y)
    return setmetatable({ x = x or 0, y = y or 0 }, Vec2)
end

-- Allow Vec2(x, y) shorthand
setmetatable(Vec2, {
    __call = function(_, x, y)
        return Vec2.new(x, y)
    end
})

---------------------------------------------------------------------------
-- Static constructors
---------------------------------------------------------------------------

function Vec2.zero()    return Vec2(0, 0) end
function Vec2.one()     return Vec2(1, 1) end
function Vec2.up()      return Vec2(0, 1) end
function Vec2.down()    return Vec2(0, -1) end
function Vec2.left()    return Vec2(-1, 0) end
function Vec2.right()   return Vec2(1, 0) end

--- Create from angle in radians
function Vec2.fromAngle(angle, length)
    length = length or 1
    return Vec2(math.cos(angle) * length, math.sin(angle) * length)
end

--- Create from table {x, y} or {x = x, y = y}
function Vec2.fromTable(t)
    if t[1] ~= nil then
        return Vec2(t[1], t[2])
    end
    return Vec2(t.x or 0, t.y or 0)
end

---------------------------------------------------------------------------
-- Basic operations (all return new Vec2)
---------------------------------------------------------------------------

function Vec2:clone()
    return Vec2(self.x, self.y)
end

function Vec2:add(v)
    return Vec2(self.x + v.x, self.y + v.y)
end

function Vec2:sub(v)
    return Vec2(self.x - v.x, self.y - v.y)
end

function Vec2:mul(s)
    if type(s) == "table" then
        return Vec2(self.x * s.x, self.y * s.y)  -- component-wise
    end
    return Vec2(self.x * s, self.y * s)
end

function Vec2:div(s)
    if type(s) == "table" then
        return Vec2(self.x / s.x, self.y / s.y)
    end
    return Vec2(self.x / s, self.y / s)
end

function Vec2:neg()
    return Vec2(-self.x, -self.y)
end

function Vec2:abs()
    return Vec2(math.abs(self.x), math.abs(self.y))
end

function Vec2:floor()
    return Vec2(math.floor(self.x), math.floor(self.y))
end

function Vec2:ceil()
    return Vec2(math.ceil(self.x), math.ceil(self.y))
end

function Vec2:round()
    return Vec2(math.floor(self.x + 0.5), math.floor(self.y + 0.5))
end

function Vec2:lerp(v, t)
    return Vec2(
        self.x + (v.x - self.x) * t,
        self.y + (v.y - self.y) * t
    )
end

--- Clamp each component between min and max
function Vec2:clamp(minVal, maxVal)
    return Vec2(
        math.max(minVal, math.min(maxVal, self.x)),
        math.max(minVal, math.min(maxVal, self.y))
    )
end

--- Reflect vector across a normal
function Vec2:reflect(normal)
    local d = 2 * self:dot(normal)
    return Vec2(self.x - d * normal.x, self.y - d * normal.y)
end

--- Rotate by angle in radians
function Vec2:rotate(angle)
    local c, s = math.cos(angle), math.sin(angle)
    return Vec2(
        self.x * c - self.y * s,
        self.x * s + self.y * c
    )
end

---------------------------------------------------------------------------
-- Properties
---------------------------------------------------------------------------

--- Squared length (faster than length, use for comparisons)
function Vec2:lengthSq()
    return self.x * self.x + self.y * self.y
end

--- Euclidean length
function Vec2:length()
    return math.sqrt(self:lengthSq())
end

--- Return a normalized copy (length 1). Returns zero vec if length is 0.
function Vec2:normalized()
    local len = self:length()
    if len == 0 then return Vec2(0, 0) end
    return Vec2(self.x / len, self.y / len)
end

--- Angle in radians from positive X axis
function Vec2:angle()
    return math.atan2(self.y, self.x)
end

--- Angle between two vectors in radians
function Vec2:angleTo(v)
    return math.acos(math.max(-1, math.min(1, self:dot(v) / (self:length() * v:length()))))
end

---------------------------------------------------------------------------
-- Products
---------------------------------------------------------------------------

--- Dot product
function Vec2:dot(v)
    return self.x * v.x + self.y * v.y
end

--- 2D cross product (scalar -- positive = v is clockwise from self)
function Vec2:cross(v)
    return self.x * v.y - self.y * v.x
end

---------------------------------------------------------------------------
-- Distance
---------------------------------------------------------------------------

function Vec2:distanceTo(v)
    return (v - self):length()
end

function Vec2:distanceToSq(v)
    return (v - self):lengthSq()
end

---------------------------------------------------------------------------
-- Predicates
---------------------------------------------------------------------------

function Vec2:isZero(epsilon)
    epsilon = epsilon or 1e-9
    return math.abs(self.x) < epsilon and math.abs(self.y) < epsilon
end

function Vec2:equals(v, epsilon)
    epsilon = epsilon or 1e-9
    return math.abs(self.x - v.x) < epsilon and math.abs(self.y - v.y) < epsilon
end

function Vec2:isInsideRect(origin, size)
    return self.x >= origin.x and self.x <= origin.x + size.x
       and self.y >= origin.y and self.y <= origin.y + size.y
end

---------------------------------------------------------------------------
-- Swizzle / access
---------------------------------------------------------------------------

--- Convert to a plain table
function Vec2:toTable()
    return { x = self.x, y = self.y }
end

--- Convert to array {x, y}
function Vec2:toArray()
    return { self.x, self.y }
end

---------------------------------------------------------------------------
-- String representation
---------------------------------------------------------------------------

function Vec2:toString(fmt)
    fmt = fmt or "%.2f"
    return string.format("Vec2(" .. fmt .. ", " .. fmt .. ")", self.x, self.y)
end

function Vec2.__tostring(v)
    return v:toString()
end

---------------------------------------------------------------------------
-- Metamethods
---------------------------------------------------------------------------

Vec2.__add      = function(a, b) return a:add(b) end
Vec2.__sub      = function(a, b) return a:sub(b) end
Vec2.__mul      = function(a, b)
    if type(a) == "number" then return b:mul(a) end
    return a:mul(b)
end
Vec2.__div      = function(a, b)
    if type(b) == "number" then return a:div(b) end
    return a:div(b)
end
Vec2.__unm      = function(a) return a:neg() end
Vec2.__eq       = function(a, b) return a:equals(b) end
Vec2.__len      = function(a) return a:length() end  -- #v = length

return Vec2
