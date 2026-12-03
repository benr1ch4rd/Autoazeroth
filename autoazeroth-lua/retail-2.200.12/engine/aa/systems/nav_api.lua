-- aa/systems/nav_api.lua
-- Navigation helper GLOBALS that AA + vendored code expect to exist.
--
-- AA_DryLandNear -- the shore-solve the fishing swarm mode depends on. It was
-- REFERENCED throughout aa/systems/fishing.lua (and its own comments point here,
-- "systems/nav_api.lua") but was NEVER DEFINED -- the file did not exist. So
-- _solveLandingSpot's `pcall(_G.AA_DryLandNear, ...)` always errored "attempt to
-- call a nil value", every pool logged "No walkable shore found (n/3)" and was
-- blacklisted, and swarm fishing could not reach a single pool. Implemented here
-- 2026-09-01 from TraceLine, with the flags measured live that day:
--
--   0x111   = the solid WALKABLE surface (obstacles + buildings + terrain). At a
--             dry shore it hits the ground at ~water level; over water it passes
--             THROUGH the water and hits the LAKEBED (measured 3.2yd below the
--             surface at a bloom pool).
--   0x10000 = the LIQUID surface (nil where there is no water).
--
-- A candidate is DRY when its ground is at or above the liquid surface within
-- z_tolerance; ground well below the liquid is the submerged lakebed. Validated
-- live: a ring around a bloom pool yielded many correct shore points and zero
-- false positives in the open water.
local Host, AA = ...

local GROUND_FLAGS = 0x111     -- walkable top surface
local LIQUID_FLAGS = 0x10000   -- liquid surface only

local function traceZ(x, y, topZ, botZ, flags)
    local ok, _, _, hz = pcall(TraceLine, x, y, topZ, x, y, botZ, flags)
    if ok and type(hz) == "number" then return hz end
    return nil
end

-- HOW DEEP CAN WE STAND BEFORE WE SWIM? MEASURED 2026-09-14 (tools/probes/swim_depth.lua,
-- owner walking in from a shore, 10 Hz, depth = liquid - ground at the player's x/y):
--
--   character   ObjectHeight   deepest wading   swimming from   share of height
--   dwarf           1.61          1.11yd          1.17yd          0.69 - 0.72
--   night elf       2.34          1.48yd          1.56yd          0.63 - 0.66
--
-- It SCALES WITH THE CHARACTER -- one fixed depth either drowns a short character or
-- keeps a tall one needlessly far out (the old flat 1.8yd put both of them swimming).
-- Against the DB2 collision height (CreatureModelData, dwarf 1.607 / night elf 2.031)
-- both fit ~0.73, but that height is not readable live; ObjectHeight is, and follows
-- mounts and scaling. 0.55 x ObjectHeight sits below the LOWEST measured share (0.63):
-- dwarf 0.89yd (0.22 under the swim line), night elf 1.29yd (0.19 under). 0x10000 and
-- 0x20000 agreed on every one of 672 samples, so LIQUID_FLAGS stays as it is.
local WADE_FRACTION = 0.55
local WADE_FALLBACK = 0.95   -- yd, when ObjectHeight is unreadable (a dwarf-safe value)

-- ON-FOOT HEIGHT ONLY. Measured live 2026-09-14: the first shore spot of a fishing
-- run logged "stand limit 4.15yd" -- the spot is solved at CLAIM time, usually while
-- still mounted or flying, and ObjectHeight then includes the mount (4.15 / 0.55 =
-- 7.5yd "tall"), which would admit water far over the character's head. A druid
-- travel form has the same problem. So the height is only trusted when on foot and
-- in no shapeshift form; otherwise the last on-foot height seen is used, and before
-- one has been seen, the dwarf-safe fallback. Every read fails SAFE (treated as
-- mounted/shapeshifted), because the wrong answer here is "deeper".
local lastFootHeight = nil

local function onFootNormalForm()
    local mounted = AA and AA.SafeBool and AA.SafeBool(true, IsMounted)
    if mounted == nil then mounted = true end
    local flying = AA and AA.SafeBool and AA.SafeBool(true, IsFlying)
    if flying == nil then flying = true end
    if mounted or flying then return false end
    local form
    local ok = pcall(function()
        local v = GetShapeshiftFormID and GetShapeshiftFormID()
        if AA and AA.UnwrapNum then v = AA.UnwrapNum(v) end
        form = v
    end)
    if not ok then return false end
    return form == nil or form == 0
end

local function wadeMax()
    if onFootNormalForm() then
        local h
        pcall(function() h = ObjectHeight("player") end)
        h = tonumber(h)
        if h and h > 0.3 and h < 20 then lastFootHeight = h end
    end
    if lastFootHeight then return WADE_FRACTION * lastFootHeight end
    return WADE_FALLBACK
end

-- Water depth at x,y: 0 on dry land, liquid - ground in water, nil when the ground
-- itself cannot be traced (a nil is "unknown", never "dry"). z anchors the trace
-- window; pass the player's z for points near the player.
local function waterDepthAt(x, y, z)
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return nil end
    local g = traceZ(x, y, z + 50, z - 100, GROUND_FLAGS)
    if not g then return nil end
    local lq = traceZ(x, y, z + 50, z - 100, LIQUID_FLAGS)
    if not lq or lq <= g then return 0 end
    return lq - g
end

-- AA_DryLandNear(sx, sy, sz, opts) -> {x, y, z} | nil
--   opts.min_dist / max_dist  -- ring radii range (yd) around the pool
--   opts.rings                -- number of radii sampled in that range
--   opts.dirs                 -- compass directions sampled per ring
--   opts.z_tolerance          -- ground-vs-liquid slack for "dry" (yd)
--   opts.angle_offset         -- radians; rotate the whole search (retry variety)
--   opts.prefer_dist          -- yd; when set, the ring CLOSEST to this radius wins
--                                and the player's walk only breaks ties (fishing
--                                passes the ~13yd throw, so the bobber lands on
--                                the pool centre -- 2026-09-14)
-- Returns the dry candidate NEAREST the player (shortest walk) -- or, with
-- prefer_dist, the one on the best ring -- or nil if the pool sits in open
-- water with no dry shore in range (caller then skips it).
local function dryLandNear(sx, sy, sz, opts)
    if type(sx) ~= "number" or type(sy) ~= "number" or type(sz) ~= "number" then
        return nil
    end
    opts = opts or {}
    local minD  = tonumber(opts.min_dist) or 14
    local maxD  = tonumber(opts.max_dist) or 24
    local rings = math.max(1, math.floor(tonumber(opts.rings) or 5))
    local dirs  = math.max(1, math.floor(tonumber(opts.dirs) or 12))
    local tol   = tonumber(opts.z_tolerance) or 1.5
    local a0    = tonumber(opts.angle_offset) or 0
    local prefer = tonumber(opts.prefer_dist)

    local px, py, pz
    pcall(function() px, py, pz = ObjectPosition("player") end)

    -- ROBUST VERTICAL ANCHOR. The pool object's z (sz) reads 0 / secret in some
    -- zones (measured Silvermoon 2026-09-01: pool z=0 while the ground was ~1),
    -- which put the trace window in the wrong slice and found only the submerged
    -- lakebed -> it reported "no dry land" where there plainly was some. The
    -- player is standing near the pool at ground level, so the PLAYER's z is a
    -- reliable anchor; fall back to sz only if we cannot read it.
    local anchor = pz or sz or 0
    local top, bot = anchor + 50, anchor - 100

    -- STANDABLE = dry land OR SHALLOW water you can WADE in -- NOT deep water you
    -- would swim in (owner 2026-09-02: "we can stand in water, but only close to
    -- shorelines, otherwise we end up swimming"). Water depth at a candidate =
    -- liquid surface - ground; wadeable up to WADE_MAX, deeper => swimming =>
    -- reject. No liquid at all => dry land => standable. The _canCastNow
    -- swim-gate is the live backstop if a "shallow" trace is actually deep.
    -- Prefer the standable point nearest the player (they are on the shore).
    -- Was a flat 1.8yd -- deeper than either measured swim line (see wadeMax).
    local WADE_MAX = tonumber(opts.wade_max) or wadeMax()
    local best, bestDist, bestDev
    for ri = 0, rings - 1 do
        local r = (rings == 1) and minD or (minD + (maxD - minD) * (ri / (rings - 1)))
        for di = 0, dirs - 1 do
            local a = a0 + (di / dirs) * 2 * math.pi
            local cx, cy = sx + r * math.cos(a), sy + r * math.sin(a)
            local g = traceZ(cx, cy, top, bot, GROUND_FLAGS)
            if g then
                local lq = traceZ(cx, cy, top, bot, LIQUID_FLAGS)
                if (lq == nil) or ((lq - g) <= WADE_MAX) then   -- dry, or shallow enough to stand
                    local dist = (px and py) and ((cx - px) ^ 2 + (cy - py) ^ 2) or (r * r)
                    -- Ring deviation from prefer_dist, rounded to 0.1yd so rings
                    -- compare exactly; 0 for every ring when no preference.
                    local dev = prefer and math.floor(math.abs(r - prefer) * 10 + 0.5) or 0
                    if not bestDist or dev < bestDev or (dev == bestDev and dist < bestDist) then
                        best, bestDist, bestDev = { x = cx, y = cy, z = g,
                            depth = lq and math.max(0, lq - g) or 0, wadeMax = WADE_MAX }, dist, dev
                    end
                end
            end
        end
    end
    return best
end

-- Published on AA only: nothing named AA_* is put on the client's _G.
if AA then
    AA.DryLandNear = dryLandNear
    AA.WadeDepthMax = wadeMax        -- yd the local player can stand in without swimming
    AA.WaterDepthAt = waterDepthAt   -- 0 dry / depth in water / nil unknown
end

return dryLandNear
