-- aa/systems/dive.lua  (classic_beta quest work under water; pure maths + one driver)
--
-- "Collect Gnomish Tools from Gnomish Toolbox 0/3 -- Found all over this area:
-- 7 spots -- Underwater" (Durotar shore): the objects lie in a wreck under the
-- sea. That is a SWIM task, not an unreachable one -- and one that must never
-- drown the character.
--
-- BREATH BUDGET (all PURE, tools/test_dive.lua):
--   total  = the breath timer's MAX (ms / 1000), never an assumed 60 s
--   left   = the LIVE value (Water.Breath: GetMirrorTimerProgress, else the
--            started-with value); unreadable = nil = SURFACE NOW
--   surfaceSecs(depth, speed) = depth / swim speed (speed read, not assumed)
--   mustSurface  left <= surfaceSecs * SAFETY_MULT + SAFETY_SECS
--   a leg may start only if  left >= legSecs + returnSecs * SAFETY_MULT + SAFETY_SECS
--   recover at the surface until left >= total * FULL_PCT (the timer refills fast)
--   hurt (combat / damage taken) or a breath/depth/speed that cannot be read: surface.
--
-- Decide(ctx) -> action, why:
--   "surface"  swim up now          "recover"  stay at the surface, air refilling
--   "approach" go to the surface point above the object
--   "dive"     swim toward the object (down)  "interact"  within reach, open it
--   "abort"    the leg can never fit in one breath: the caller rotates the object
local Host, AA = ...

local D = { name = "Dive" }

D.SAFETY_MULT = 1.5
D.SAFETY_SECS = 6
D.FULL_PCT = 0.97       -- recovered when left >= total * this
D.WARN_SECS = 10        -- a Warn if breath ever reads below this under water
D.FLAT_YD = 6           -- horizontally this close to the object: the dive starts
D.REACH_YD = 4.5        -- 3D distance at which it is opened
D.UNDER_DZ = 3          -- an object this far below the surface is underwater
D.DEFAULT_SPEED = 4.0   -- yd/s used ONLY when the speed is unreadable (pessimistic; base swim is 4.7)

-- PURE. Is this task / object an underwater one?
--   text: the task or objective words ("... Underwater"); objZ, surfaceZ: heights.
-- true = underwater, false = not, nil = cannot tell.
function D.IsUnderwater(text, objZ, surfaceZ)
    if type(text) == "string" and text:lower():find("underwater", 1, true) then return true end
    if type(objZ) == "number" and type(surfaceZ) == "number" then
        return objZ < surfaceZ - D.UNDER_DZ
    end
    return nil
end

-- PURE. Breath table (Water.Breath shape: { ms, max, scale, paused } | false | nil)
-- -> totalSecs, leftSecs (either may be nil = unreadable).
function D.Secs(b)
    if type(b) ~= "table" then return nil, nil end
    local left = type(b.ms) == "number" and b.ms >= 0 and b.ms / 1000 or nil
    local total = type(b.max) == "number" and b.max > 0 and b.max / 1000 or nil
    return total, left
end

function D.SurfaceSecs(depth, speed)
    if type(depth) ~= "number" then return nil end
    if depth < 0 then depth = 0 end
    if type(speed) ~= "number" or speed <= 0 then speed = D.DEFAULT_SPEED end
    return depth / speed
end

function D.Margin(secs) return (secs or 0) * D.SAFETY_MULT + D.SAFETY_SECS end

-- PURE. ctx = {
--   left, total   seconds of air (nil unreadable)
--   submerged     true / false / nil
--   hurt          combat or damage taken
--   speed         swim speed yd/s (nil -> DEFAULT_SPEED)
--   ourDepth      surface z - our z (>= 0 under water)
--   objDepth      surface z - object z
--   flat          2D yd to the object
--   dist3         3D yd to the object
-- }
function D.Decide(ctx)
    local speed = ctx.speed
    if ctx.hurt == true then return "surface", "combat or damage" end
    if ctx.submerged == nil then return "surface", "cannot tell if we are under water" end
    if type(ctx.left) ~= "number" or type(ctx.total) ~= "number" then
        return "surface", "breath unreadable"
    end
    if type(ctx.objDepth) ~= "number" or type(ctx.ourDepth) ~= "number" then
        return "surface", "depth unreadable"
    end
    local backUp = D.SurfaceSecs(ctx.objDepth, speed)
    if ctx.submerged == true then
        local up = D.SurfaceSecs(ctx.ourDepth, speed)
        if ctx.left <= D.Margin(up) then
            return "surface", ("air %.0fs <= %.0fs needed to come up with margin"):format(ctx.left, D.Margin(up))
        end
        if type(ctx.dist3) == "number" and ctx.dist3 <= D.REACH_YD then return "interact", "in reach" end
        local leg = (type(ctx.dist3) == "number" and ctx.dist3 or 0) / ((type(speed) == "number" and speed > 0) and speed or D.DEFAULT_SPEED)
        if ctx.left < leg + D.Margin(backUp) then
            return "surface", ("air %.0fs would not cover %.0fs more plus the way up"):format(ctx.left, leg)
        end
        return "dive", "air covers the leg"
    end
    -- At the surface (or above it).
    if type(ctx.flat) == "number" and ctx.flat > D.FLAT_YD then return "approach", "walk/swim to the surface point" end
    if ctx.left < ctx.total * D.FULL_PCT then return "recover", ("air %.0f of %.0fs"):format(ctx.left, ctx.total) end
    local dist3 = type(ctx.dist3) == "number" and ctx.dist3 or ctx.objDepth
    local sp = (type(speed) == "number" and speed > 0) and speed or D.DEFAULT_SPEED
    local need = dist3 / sp + D.Margin(backUp)
    if ctx.total < need then return "abort", ("a full breath (%.0fs) cannot cover a leg (%.0fs)"):format(ctx.total, need) end
    return "dive", "full air, the leg fits"
end

-- ----------------------------------------------------------- live readers
function D.Breath()
    local W = AA.Water
    local b
    if W and W.Breath then pcall(function() b = W.Breath() end) end
    return b
end

-- Swim speed in yd/s, or nil (unreadable -> DEFAULT_SPEED in the maths).
function D.SwimSpeed()
    local v
    pcall(function()
        local f = GetUnitSpeed
        if type(f) ~= "function" then return end
        local _, _, _, swim = f("player")
        swim = AA.UnwrapNum and AA.UnwrapNum(swim) or tonumber(swim)
        if type(swim) == "number" and swim > 0 then v = swim end
    end)
    return v
end

AA.Dive = D
return D
