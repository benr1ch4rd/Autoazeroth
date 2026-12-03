-- aa/systems/water.lua
-- AA.Water: being in the water -- how we know, when to come up for air, and how
-- we get OUT of it onto something higher than the surface.
--
-- === WHY THIS FILE EXISTS (2026-10-15) ===================================
--
-- Owner, classic_beta: "Player underwater detection & exit needs reviewing",
-- and earlier the same day "i cant get out of water to an object thats much
-- higher than the water" (a Durotar dock, (1998, -4663)). The nav server got
-- its half of that fix (AANav e36a3a9: the wall-clearance pass no longer pushes
-- a water waypoint sideways onto a dock deck). This is the client's half.
--
-- WHAT THE REVIEW FOUND, in the code as it stood:
--
--   1. THE ASCEND KEY WAS NEVER LET GO. Steering pressed JumpOrAscendStart in
--      water (the drowning check, the idle watchdog, the stuck ladder's water
--      branch) and NOTHING in steering.lua ever pressed AscendStop. In water
--      that press is not a jump, it is "start ascending" and it stays held.
--      flight.lua had already measured what that does at the surface:
--      "jumping while the ascend key is still held just keeps bobbing at the
--      waterline". So every later "jump to get out" was a no-op press on a key
--      already down: the character bobbed at the dock's edge and never left the
--      water. That is the owner's dock.
--   2. NOTHING KNEW HOW HIGH THE EDGE WAS. The stuck ladder's water branch
--      jumped at whatever was ahead for 20 s, then handed to a ladder built for
--      land. A deck too tall to jump onto got 20 s of jumping and a give-up --
--      never "swim along the edge and try there", never "go to the beach".
--   3. BREATH: an absolute 30 s rule from GetMirrorTimerInfo's VALUE, which is
--      the value the timer was STARTED with (the live one is
--      GetMirrorTimerProgress); no hysteresis (it surfaced to 30.1 s and dived
--      again); unreadable breath meant "plenty of air"; and the ascend it held
--      was, again, never released.
--   4. AA.IsSubmerged (compat.lua) answers FALSE when it cannot read -- a nil
--      turned into "at the surface" (see [[nil is a question]]).
--   5. SUBMERGED ON A ROUTE. Steering has no pitch: a submerged character swims
--      level at whatever depth it is. Route waypoints over deep water sit at the
--      liquid surface (nav.lua snapZ), so a character that went under stayed
--      under and swam the sea floor below its route.
--
-- WHAT THIS FILE DOES -- one owner for the ascend key, and three callers:
--
--   BreathTick  (Steering's water watchdog, 2 Hz, runs even when the bot is
--               stopped -- drowning outranks who is driving): surface below
--               SURFACE_PCT of the bar, keep surfacing until RESUME_PCT.
--   FollowTick  (Steering:_tick, while a Follow is active): under water with
--               the route at or above us -> hold ascend until the head is out;
--               at the surface with the next waypoint above the water and
--               close -> tap jump (released) to climb out.
--   Escape      (Steering:_recoverStuck, the stall in water): surface ->
--               jump at this edge -> sidestep along the edge and jump there ->
--               swim to a shore point the ground rises out of -> give up to the
--               normal ladder. Bounded at every level.
--
-- The decisions are PURE (Water.BreathDecide, Water.FollowDecide,
-- Water.EscapeDecide, Water.PickShore) and pinned by tools/test_water.lua.
--
-- TRACES: only 0x111 (ground) and 0x10000 (liquid surface), the pair nav.lua's
-- snapZ already runs on every route batch on this flavour. Never any other
-- flag set ([CBAPI-39]: 0x100000 crashed the client).
local Host, AA = ...
-- These natives are on AA.Native, not on the real _G (boot.lua). Resolved at call time,
-- so an absent one behaves as before: issecretvalue -> false, the others raise.
local function issecretvalue(...)
    local f = (AA and AA.Native and AA.Native.issecretvalue) or (AA and AA.Host and AA.Host.issecretvalue)
    if f then return f(...) end
    return false
end

local Water = {}

local C = {
    -- Breath, as a share of the bar (GetMirrorTimerInfo's max). Hysteresis so
    -- a character does not bob at the line.
    SURFACE_PCT = 0.35,
    RESUME_PCT  = 0.90,
    -- When the bar's max is unreadable but seconds are: absolute fallbacks.
    PANIC_SECS  = 20,
    RESUME_SECS = 50,
    -- Breath unreadable altogether (nil is a question, never "plenty of air"):
    -- submerged this long -> surface; at the surface this long -> refilled.
    -- 35 s is under the shortest breath bar (60 s) by a wide margin.
    BLIND_SUBMERGED_S = 35,
    BLIND_UP_S        = 4,
    -- A waypoint more than this BELOW the feet is deliberately deeper (an
    -- underwater objective): no automatic rise toward the surface.
    FLOOR_DZ = 1.5,
    -- A waypoint at least this far ABOVE the feet is "out of the water".
    RISE_MIN = 1.0,
    -- How close (2D) to such a waypoint the proactive climb-jump fires.
    EDGE_NEAR = 3.5,
    -- Highest lip above the liquid surface a jump out of water is TRIED on.
    -- UNMEASURED on classic_beta (see the report / todo): a ground jump clears
    -- ~1.6 yd; out of water it is no more than that.
    LIP_MAX = 1.6,
    JUMP_EVERY_S = 1.2,
    -- The stall ladder (Escape): jumps at one edge spot, sidesteps along the
    -- edge (each followed by its own jumps), shore swims, surface attempts.
    JUMPS_PER_EDGE = 2,
    SIDES_MAX      = 2,
    SIDESTEP_S     = 1.2,
    SHORE_MAX      = 2,
    SURFACE_TRIES  = 3,
    SURFACE_HOLD_S = 3.0,
    -- Shore search: rings around the player, and what counts as a way out.
    SHORE_RINGS    = { 3, 6, 10, 15, 20, 26 },
    SHORE_DIRS     = 16,
    SHORE_STEP_MAX = 0.8,    -- ground at most this above the surface walks out
    SHORE_DROP_MAX = 3.0,    -- and not more than this below it (another basin)
    SHORE_TRIED_YD = 5.0,
    WADE_FALLBACK  = 0.95,   -- nav_api.lua's dwarf-safe value
    -- Jump tap timing: release ascend, wait, press, release.
    TAP_GAP_S     = 0.15,
    TAP_RELEASE_S = 0.10,
    -- How long out of the water ends an escape episode.
    EPISODE_DRY_S = 1.5,
    SAMPLE_S      = 0.1,     -- FollowTick re-reads at most this often
    SURFACE_CACHE_S = 1.0,
    LOG_EVERY     = 3,
    -- ROUTE SWIMMING (classic only, 2026-11-09). A route over open water has its
    -- waypoints AT the liquid surface; a character that is under it by more than
    -- SURF_DEPTH yd is swimming the sea floor and must come up. Air < ROUTE_AIR_PCT
    -- and draining: come up now, not at SURFACE_PCT.
    SURF_DEPTH    = 3.0,   -- only genuinely deep (feet float at ~-1.8 with the head out)
    ROUTE_EPISODE_S = 3.0, -- min gap between route-ascend episodes (one press each)
    ROUTE_AIR_PCT = 0.50,
    ROUTE_REPRESS_S = 1.0,   -- an air-driven rise is not re-pressed this soon after a release
    -- PITCH (classic). Swimming moves along the facing PITCH and Steering only sets
    -- yaw, so a character left looking down dives (owner: "bot is facing DOWN hence
    -- why it swims under the water"). Level it every sample while swimming a route.
    PITCH_TOL     = 0.05,    -- rad: re-set only when further off than this
    PITCH_UP      = 0.10,    -- rad: gentle nose-up while submerged on a surface route
    PITCH_MAX     = 0.50,
    WD_SECS       = 8,       -- swimming on a route, moved < WD_MOVE_YD in this long = stalled
    WD_MOVE_YD    = 3,
    WD_DROP_AFTER = 3,       -- consecutive stalls in one swim before the destination is given up
    PITCH_BLIND_S = 1.0,     -- pitch unreadable: still set, at most this often
    SWIM_YPS      = 4.7,     -- swim speed, for the "can this leg be held on one breath" log
}
Water.cfg = C

local GROUND_FLAGS = 0x111
local LIQUID_FLAGS = 0x10000

-- ======================================================================
-- READERS. Each answers true / false / nil, and nil means "could not tell".
-- ======================================================================

local function now_() return (GetTime and GetTime()) or 0 end

local function isSecret(v)
    local f = issecretvalue
    if type(f) ~= "function" then return false end
    local ok, s = pcall(f, v)
    return ok and s == true
end

local function num(v)
    if v == nil then return nil end
    if AA and AA.UnwrapNum then
        local ok, n = pcall(AA.UnwrapNum, v)
        if ok and type(n) == "number" then return n end
    end
    if isSecret(v) then return nil end
    return tonumber(v)
end

local function str(v)
    if v == nil then return nil end
    if AA and AA.Unwrap then
        local ok, s = pcall(AA.Unwrap, v)
        if ok and type(s) == "string" then return s end
    end
    if isSecret(v) then return nil end
    return type(v) == "string" and v or nil
end

-- A client boolean, or nil when it could not be read plainly.
local function plainBool(fn)
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn)
    if not ok or isSecret(v) then return nil end
    if v == true or v == 1 then return true end
    if v == false then return false end
    return nil
end

-- Swimming? AA.IsSwimming (compat.lua) prefers the movement-flag bit and is the
-- authority when it says TRUE. Its FALSE is also its answer for "could not
-- read", so a false is only believed when one of its sources was readable.
function Water.Swimming()
    local yes = false
    pcall(function() yes = AA.IsSwimming and AA.IsSwimming() and true or false end)
    if yes then return true end
    local flags
    pcall(function()
        local p = AA.Engine and AA.Engine.player
        if p then flags = num(p.movementFlags) end
    end)
    if type(flags) == "number" then return false end
    local api = plainBool(IsSwimming)
    if api ~= nil then return api end
    return nil
end

-- The breath bar. Returns
--   { ms = <air left>, max = <bar max or nil>, scale = <n or nil>, paused = bool }
--   false  -- the timers were readable and none is BREATH: full air
--   nil    -- could not tell
-- The LIVE value is GetMirrorTimerProgress; GetMirrorTimerInfo's second return
-- is the value the timer was started with, and is only the fallback.
function Water.Breath()
    local info = GetMirrorTimerInfo
    if type(info) ~= "function" then return nil end
    local out, answered = nil, false
    pcall(function()
        for i = 1, 3 do
            local kind, val, maxv, scale, paused = info(i)
            kind = str(kind)
            if kind ~= nil then answered = true end
            if kind == "BREATH" then
                local cur
                local prog = GetMirrorTimerProgress
                if type(prog) == "function" then
                    local ok, p = pcall(prog, "BREATH")
                    if ok then cur = num(p) end
                end
                local v, m = num(val), num(maxv)
                if cur == nil or (m and m > 0 and cur > m) then cur = v end
                out = { ms = cur, max = (m and m > 0) and m or nil, scale = num(scale),
                        paused = (paused == true or paused == 1) }
                return
            end
        end
    end)
    if out then return out end
    if answered then return false end
    return nil
end

-- Submerged? IsSubmerged when it answers plainly; otherwise the breath bar's
-- direction (draining = under, refilling = head above). nil when neither says.
function Water.Submerged(b)
    local v = plainBool(IsSubmerged)
    if v ~= nil then return v end
    if type(b) == "table" and type(b.scale) == "number" and not b.paused then
        if b.scale < 0 then return true end
        if b.scale > 0 then return false end
    end
    return nil
end

local function traceZ(x, y, topZ, botZ, flags)
    local tl = Host.TraceLine
    if type(tl) ~= "function" then return nil end
    local ok, _, _, hz = pcall(tl, x, y, topZ, x, y, botZ, flags)
    if ok and type(hz) == "number" then return hz end
    return nil
end

-- Liquid surface z at x,y (nil: no water there, or unreadable -- a question).
function Water.LiquidZ(x, y, z)
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return nil end
    return traceZ(x, y, z + 10, z - 10, LIQUID_FLAGS)
end

-- Ground and liquid at a candidate, for the shore search.
local function liveProbe(x, y, z)
    local g = traceZ(x, y, z + 30, z - 30, GROUND_FLAGS)
    if not g then return nil, nil end
    return g, traceZ(x, y, z + 30, z - 30, LIQUID_FLAGS)
end

local function wadeMax()
    if AA and AA.WadeDepthMax then
        local ok, w = pcall(AA.WadeDepthMax)
        if ok and tonumber(w) then return tonumber(w) end
    end
    return C.WADE_FALLBACK
end

-- ======================================================================
-- PURE DECISIONS
-- ======================================================================

-- Should we be surfacing for air? `mem` carries the latch between calls.
-- Returns surfacing (bool), why (string, only on the tick it latched/released).
function Water.BreathDecide(mem, b, submerged, now, cfg)
    cfg = cfg or C
    -- STOPPED = ONE SURFACE EPISODE (owner, 2026-11-08: "if the bot is stopped and
    -- we are underwater, surface till the breath bar goes ONCE and then done").
    -- Once a stopped episode has been released the early (100%) threshold is spent:
    -- the character bobbing back under at the waterline, with the bar draining,
    -- must not latch it again. Only air that is genuinely low (the normal
    -- SURFACE_PCT) starts another. BreathTick clears the flag on start / on land.
    if cfg.STOPPED and mem.stoppedDone then cfg = C end
    if submerged == true then
        mem.subSince = mem.subSince or now
        mem.upSince = nil
    elseif submerged == false then
        mem.subSince = nil
        mem.upSince = mem.upSince or now
    end

    local pct, secs, paused
    if type(b) == "table" then
        paused = b.paused
        if type(b.ms) == "number" then
            secs = b.ms / 1000
            if type(b.max) == "number" and b.max > 0 then pct = b.ms / b.max end
        end
    end

    if mem.surfacing then
        local release
        if b == false then release = "breath bar gone -- full air"
        elseif paused then release = "breath timer paused"
        elseif pct and pct >= cfg.RESUME_PCT then release = ("air back to %d%%"):format(math.floor(pct * 100))
        elseif (not pct) and secs and secs >= cfg.RESUME_SECS then release = ("air back to %.0fs"):format(secs)
        elseif b == nil and mem.upSince and (now - mem.upSince) >= cfg.BLIND_UP_S then
            release = "breath unreadable; at the surface long enough to refill"
        end
        if release then
            mem.surfacing = false
            if cfg.STOPPED then mem.stoppedDone = true end
            return false, release
        end
        return true, nil
    end

    if paused then return false, nil end
    -- Only latch when the air is actually running out: under water, or the
    -- bar draining. A refilling bar with the head out (or on land after a
    -- swim) is not a drowning, whatever its level.
    local draining = type(b) == "table" and type(b.scale) == "number" and b.scale < 0
    local refilling = type(b) == "table" and type(b.scale) == "number" and b.scale > 0
    if not draining and (submerged == false or refilling) then return false, nil end
    local why
    if pct and pct <= cfg.SURFACE_PCT then
        why = ("%d%% air left (%.0fs)"):format(math.floor(pct * 100), secs or 0)
    elseif (not pct) and secs and secs <= cfg.PANIC_SECS then
        why = ("%.0fs of air left"):format(secs)
    elseif b == nil and mem.subSince and (now - mem.subSince) >= cfg.BLIND_SUBMERGED_S then
        why = ("breath unreadable and under water for %.0fs"):format(now - mem.subSince)
    end
    if why then
        mem.surfacing = true
        return true, why
    end
    return false, nil
end

-- While a route is being walked in water. ctx:
--   submerged (true/false/nil), rise (wp.z - feet z, or nil), flat (2D yd to
--   the waypoint), lip (wp.z - liquid surface, or nil), forward (held?),
--   sinceJump (s since our last jump tap)
-- Returns "ascend", "jump" or nil.
function Water.FollowDecide(ctx, cfg)
    cfg = cfg or C
    if ctx.submerged == true then
        -- The route is at or above us: come up. A waypoint well BELOW is an
        -- underwater objective and the dive is the caller's.
        -- Owner, 2026-10-20: "i need to go under water for the quest too".
        -- A route whose END is under the water is a dive: hold depth on a
        -- level stretch and come up only for a waypoint really above us.
        -- (Running out of air is BreathDecide's, not this.)
        if ctx.destUnder == true then
            if ctx.rise ~= nil and ctx.rise >= cfg.RISE_MIN then return "ascend" end
            return nil
        end
        if ctx.rise == nil or ctx.rise >= -cfg.FLOOR_DZ then return "ascend" end
        return nil
    end
    if ctx.submerged ~= false then return nil end   -- cannot tell: press nothing
    if not (ctx.rise and ctx.rise >= cfg.RISE_MIN) then return nil end
    if not (ctx.flat and ctx.flat <= cfg.EDGE_NEAR) then return nil end
    if not ctx.forward then return nil end
    if ctx.lip and ctx.lip > cfg.LIP_MAX then return nil end   -- the stall ladder sends us to a shore
    if ctx.sinceJump and ctx.sinceJump < cfg.JUMP_EVERY_S then return nil end
    return "jump"
end

-- ROUTE SWIMMING: FollowDecide said "ascend" but the next waypoint is in the water.
-- On Crystal Lake (lake-floor route) that was suppressed -- right for a waypoint
-- BELOW the surface -- but it also suppressed it for a waypoint AT the surface, so a
-- character at z -4 under a surface route never came up (2026-11-09, Echo Isles).
-- ctx: submerged, onSurface (wp within the surface wobble), destUnder, depth (yd
-- below the surface, nil unknown), holding (we already hold ascend), pct, draining.
-- Returns "ascend", why  or nil.
function Water.RouteSurfaceDecide(ctx, cfg)
    cfg = cfg or C
    if ctx.submerged ~= true or ctx.destUnder == true or ctx.onSurface ~= true then return nil end
    -- IsSubmerged can read true with the head out (feet float at ~-1.8): the breath
    -- timer running is the proof of a head under. Unreadable breath -> not proven.
    if ctx.headUnder ~= true then return nil end
    if ctx.holding == true then return "ascend", "depth" end          -- keep going until the head is out
    if ctx.sinceRelease and ctx.sinceRelease < cfg.ROUTE_EPISODE_S then return nil end
    if ctx.draining == true and type(ctx.pct) == "number" and ctx.pct < cfg.ROUTE_AIR_PCT then
        return "ascend", "air"
    end
    if ctx.depth == nil or ctx.depth >= cfg.SURF_DEPTH then return "ascend", "depth" end
    return nil
end

-- Pitch to hold on a route that stays at the surface. Never downward: submerged
-- -> nose up toward the waypoint (at least PITCH_UP, at most PITCH_MAX); head out -> 0.
-- headUnder (optional, 2026-11-09): true only when the breath timer proves the
-- head is under. A route that is NOT above us (rise < RISE_MIN) with the head
-- out is a swim along the surface: level, never nose-up (IsSubmerged reads true
-- with the feet floating, and a held nose-up pitch hovered the swimmer in place).
function Water.PitchTarget(submerged, rise, flat, cfg, headUnder)
    cfg = cfg or C
    if submerged ~= true then return 0 end
    if type(rise) == "number" and rise > -cfg.FLOOR_DZ and rise < cfg.RISE_MIN and headUnder ~= true then return 0 end
    local a = cfg.PITCH_UP
    if type(rise) == "number" and type(flat) == "number" then
        a = math.atan2(rise, math.max(flat, 1))
    end
    return math.max(cfg.PITCH_UP, math.min(cfg.PITCH_MAX, a))
end

-- WATER STALL WATCHDOG (pure, 2026-11-09). Tester: "left motionless on the water
-- surface". wd is a table kept by the caller; returns true once the swimmer has
-- stayed within WD_MOVE_YD of one anchor for WD_SECS, then re-anchors so the
-- next trip is another WD_SECS away. Unreadable input never trips it.
function Water.StallCheck(wd, px, py, now, cfg)
    cfg = cfg or C
    if type(wd) ~= "table" or type(px) ~= "number" or type(py) ~= "number" or type(now) ~= "number" then
        return false
    end
    if not wd.x or math.sqrt((px - wd.x) ^ 2 + (py - wd.y) ^ 2) >= cfg.WD_MOVE_YD then
        wd.x, wd.y, wd.t = px, py, now
        return false
    end
    if (now - wd.t) >= cfg.WD_SECS then
        wd.x, wd.y, wd.t = px, py, now
        return true
    end
    return false
end

-- Yards of the remaining route (2D, from the player) -- for the dive budget log.
function Water.RemainingLen(points, idx, px, py)
    if type(points) ~= "table" or type(idx) ~= "number" then return 0 end
    local len, x, y = 0, px, py
    for i = idx, #points do
        local p = points[i]
        if p and type(p.x) == "number" and type(x) == "number" then
            len = len + math.sqrt((p.x - x) ^ 2 + (p.y - y) ^ 2)
            x, y = p.x, p.y
        end
    end
    return len
end

-- Yards swimmable under water before the SURFACE_PCT line, from a breath reading.
function Water.DiveBudgetYd(b, cfg)
    cfg = cfg or C
    if type(b) ~= "table" or type(b.ms) ~= "number" then return nil end
    local reserve = (type(b.max) == "number") and (cfg.SURFACE_PCT * b.max) or (cfg.PANIC_SECS * 1000)
    return math.max(0, (b.ms - reserve) / 1000) * cfg.SWIM_YPS
end

-- One rung of the in-water stall ladder. `m` is the episode's memory. ctx:
--   submerged, rise, lip (as above).
-- Returns { act = "surface"|"jump"|"edge"|"shore"|"giveup", side, dur, why }.
function Water.EscapeDecide(m, ctx, cfg)
    cfg = cfg or C
    m.jumps, m.sides, m.shores = m.jumps or 0, m.sides or 0, m.shores or 0
    m.surfaceTries = m.surfaceTries or 0
    if m.gaveUp then return { act = "giveup", why = "already given up in this water" } end

    if ctx.submerged == true and m.surfaceTries < cfg.SURFACE_TRIES then
        m.surfaceTries = m.surfaceTries + 1
        return { act = "surface", why = "under water -- surfacing first" }
    end

    local above = (ctx.rise ~= nil) and ctx.rise >= cfg.RISE_MIN
    local canShore = above and not m.noShore and m.shores < cfg.SHORE_MAX

    if above and ctx.lip and ctx.lip > cfg.LIP_MAX then
        if canShore then
            m.shores, m.jumps, m.sides = m.shores + 1, 0, 0
            return { act = "shore",
                     why = ("the edge is %.1f yd above the water -- too high to climb"):format(ctx.lip) }
        end
        m.gaveUp = true
        return { act = "giveup", why = ("the edge is %.1f yd above the water and no shore to swim to"):format(ctx.lip) }
    end

    if m.jumps < cfg.JUMPS_PER_EDGE then
        m.jumps = m.jumps + 1
        return { act = "jump", why = ("jumping out at this edge (%d/%d)"):format(m.jumps, cfg.JUMPS_PER_EDGE) }
    end
    if m.sides < cfg.SIDES_MAX then
        m.sides, m.jumps = m.sides + 1, 0
        local side = (m.sides % 2 == 1) and "left" or "right"
        -- Each side a little further than the last, so the second try on a
        -- side is not the first spot again.
        local dur = cfg.SIDESTEP_S * math.ceil(m.sides / 2)
        return { act = "edge", side = side, dur = dur,
                 why = ("this edge will not let us out -- moving along it to the %s"):format(side) }
    end
    if canShore then
        m.shores, m.jumps, m.sides = m.shores + 1, 0, 0
        return { act = "shore", why = "no way out along this edge" }
    end
    m.gaveUp = true
    return { act = "giveup", why = "every way out of this water was tried" }
end

local function d2(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return math.sqrt(dx * dx + dy * dy)
end

-- The best way out of the water near (px, py). probe(x, y) -> groundZ, liquidZ
-- (groundZ nil = unreadable, skipped -- never "dry"). blockedFn(x, y, z) ->
-- true when the swim line to it is blocked (optional). goal: where we were
-- trying to get to (prefers shores on the way). tried: shores already used.
-- Returns { x, y, z } or nil.
function Water.PickShore(px, py, surfaceZ, goal, tried, probe, blockedFn, wade, cfg)
    cfg = cfg or C
    if type(px) ~= "number" or type(surfaceZ) ~= "number" or type(probe) ~= "function" then
        return nil
    end
    wade = tonumber(wade) or cfg.WADE_FALLBACK
    local best, bestCost
    for _, r in ipairs(cfg.SHORE_RINGS) do
        for k = 0, cfg.SHORE_DIRS - 1 do
            local a = (k / cfg.SHORE_DIRS) * 2 * math.pi
            local cx, cy = px + r * math.cos(a), py + r * math.sin(a)
            local ok, g, lq = pcall(probe, cx, cy)
            if ok and type(g) == "number" then
                local standable = (lq == nil) or (lq <= g) or ((lq - g) <= wade)
                local walkOut = g <= surfaceZ + cfg.SHORE_STEP_MAX
                    and g >= surfaceZ - cfg.SHORE_DROP_MAX
                local fresh = true
                for t = 1, #(tried or {}) do
                    if d2(cx, cy, tried[t].x, tried[t].y) < cfg.SHORE_TRIED_YD then fresh = false break end
                end
                if standable and walkOut and fresh then
                    local cost = r
                    if goal and type(goal.x) == "number" then cost = cost + d2(cx, cy, goal.x, goal.y) end
                    if not bestCost or cost < bestCost then
                        local blocked = false
                        if blockedFn then
                            local okB, b = pcall(blockedFn, cx, cy, g)
                            blocked = okB and b == true
                        end
                        if not blocked then
                            best, bestCost = { x = cx, y = cy, z = g }, cost
                        end
                    end
                end
            end
        end
    end
    return best
end

-- ======================================================================
-- THE ASCEND KEY -- this file is its only owner in water
-- ======================================================================

local function press(name)
    local H = AA.Host
    local unlock = H and H.Unlock
    if type(unlock) ~= "function" or type(H[name]) ~= "function" then return false end
    return (pcall(unlock, H[name]))
end

Water._ascHeld = false
Water._breath = {}
Water._followUntil = 0
Water._escUntil = 0
Water._tapUntil = 0
Water._lastJumpAt = nil

local function flightOwns()
    local busy = false
    pcall(function() busy = AA.Flight and AA.Flight.IsActive and AA.Flight:IsActive() and true or false end)
    return busy
end

-- Every reason to hold ascend ends at the surface: held there, it only bobs
-- and blocks the jump out.
function Water:_wantAscend(now, submerged)
    if submerged == false then return false end
    if self._breath.surfacing then return true end
    if now < (self._followUntil or 0) then return true end
    if now < (self._escUntil or 0) then return true end
    return false
end

-- Let go of ascend whatever we believe is held (Steering:ReleaseAll in water:
-- a press elsewhere may have left it down). A breath latch re-takes it on the
-- next reconcile if the air still needs it.
function Water:ReleaseAscend()
    press("AscendStop")
    self._ascHeld = false
    self._followUntil, self._escUntil = 0, 0
end

function Water:_reconcileAscend(now, submerged, swimming)
    if now < (self._tapUntil or 0) then return end   -- a jump tap owns it
    if flightOwns() then                              -- flight's water escape does
        if self._ascHeld then press("AscendStop"); self._ascHeld = false end
        return
    end
    local want = (swimming ~= false) and self:_wantAscend(now, submerged)
    if want and not self._ascHeld then
        -- Stopped: the head flickering above/below the waterline must not turn into a
        -- jump press every tick.
        if self._breath.stopped and self._breath.surfacing
            and (now - (self._ascRelAt or -1e9)) < C.STOPPED_REPRESS_S then return end
        if press("JumpOrAscendStart") then self._ascHeld = true end
    elseif (not want) and self._ascHeld then
        press("AscendStop")
        self._ascHeld = false
        self._ascRelAt = now
        if submerged == false then self._followUntil = 0 end   -- head out: the 0.5 s linger is spent
    end
end

-- A JUMP, not a hold: let go of ascend first (a held ascend just bobs at the
-- waterline), then press and release. Returns true when a jump was started.
-- PURE. Is a waypoint IN the water -- at or below the liquid surface there (+ a
-- margin for the surface's wobble)? Unreadable is NOT "in the water": a jump is
-- only ever withheld on a definite reading.
C.WATER_POINT_MARGIN = 0.5
function Water.PointInWater(wpZ, surfaceZ, margin)
    if type(wpZ) ~= "number" or type(surfaceZ) ~= "number" then return false end
    return wpZ <= surfaceZ + (tonumber(margin) or C.WATER_POINT_MARGIN)
end

-- Is the route's CURRENT waypoint in the water? Then the move is water to water
-- and no jump helps it: owner, 2026-11-05, "if we are going from poly water to
-- poly water, dont jump -- water to land I get". A waypoint above the surface
-- (the lip of a dock, the shore) is the exit a jump is for.
function Water:_nextPointInWater()
    local S = AA.Steering
    local pts, idx = S and S._points, S and S._index
    local wp = (type(pts) == "table" and type(idx) == "number") and pts[idx] or nil
    if not (wp and type(wp.x) == "number" and type(wp.y) == "number" and type(wp.z) == "number") then
        return false
    end
    local ok, s = pcall(Water.LiquidZ, wp.x, wp.y, wp.z)
    if not ok then return false end
    return Water.PointInWater(wp.z, s)
end

-- Is the route's CURRENT waypoint AT the liquid surface (not under it)?
function Water:_nextPointOnSurface()
    local S = AA.Steering
    local pts, idx = S and S._points, S and S._index
    local wp = (type(pts) == "table" and type(idx) == "number") and pts[idx] or nil
    if not (wp and type(wp.x) == "number" and type(wp.y) == "number" and type(wp.z) == "number") then
        return false
    end
    local ok, s = pcall(Water.LiquidZ, wp.x, wp.y, wp.z)
    if not ok or type(s) ~= "number" then return false end
    return Water.PointInWater(wp.z, s) and wp.z >= s - C.WATER_POINT_MARGIN
end

-- Level (or lift) the character's pitch. Cheap: one read, a write only when off.
-- GetPitch/SetPitch take the player OBJECT (NilName); no argument reads nil.
local function playerArg()
    local o = Host.Object
    if type(o) == "function" then
        local ok, p = pcall(o, "player")
        if ok and p ~= nil then return p end
    end
    return "player"
end
function Water:LevelPitch(now, target)
    local gp, sp = Host.GetPitch, Host.SetPitch
    if type(sp) ~= "function" then return false end
    local me = playerArg()
    local cur
    if type(gp) == "function" then
        local ok, v = pcall(gp, me)
        if ok and type(v) == "number" then cur = v end
    end
    if cur == nil and type(Host.GetPitchRaw) == "function" then
        local ok, v = pcall(Host.GetPitchRaw, me)
        if ok and type(v) == "number" then cur = v end
    end
    if cur ~= nil then
        if math.abs(cur - target) <= C.PITCH_TOL then return false end
    elseif (now - (self._pitchBlindAt or -1e9)) < C.PITCH_BLIND_S then
        return false                           -- nil is a question: still set, but not every tick
    end
    self._pitchBlindAt = (cur == nil) and now or nil
    local H = AA.Host
    if not (H and type(H.Unlock) == "function") then return false end
    pcall(H.Unlock, sp, me, target)
    if AA.SyncMovement then
        AA.SyncMovement()
    elseif type(H.SendMovementHeartbeat) == "function" then
        pcall(H.Unlock, H.SendMovementHeartbeat)
    end
    self._pitchSet = true
    return true
end

function Water:TapJump(now)
    now = now or now_()
    if now < (self._tapUntil or 0) then return false end
    if self:_nextPointInWater() then return false end
    local After = C_Timer and C_Timer.After
    local function jump()
        press("JumpOrAscendStart")
        if type(After) == "function" then
            After(C.TAP_RELEASE_S, function() press("AscendStop") end)
        else
            press("AscendStop")
        end
    end
    self._followUntil, self._escUntil = 0, 0
    if self._ascHeld then
        press("AscendStop")
        self._ascHeld = false
        if type(After) == "function" then After(C.TAP_GAP_S, jump) else jump() end
    else
        jump()
    end
    self._tapUntil = now + C.TAP_GAP_S + C.TAP_RELEASE_S + 0.05
    self._lastJumpAt = now
    return true
end

-- Liquid surface at the player, cached briefly (two traces per call).
function Water:SurfaceZ(px, py, pz, now)
    now = now or now_()
    local c = self._surf
    if c and (now - c.at) < C.SURFACE_CACHE_S and d2(px, py, c.x, c.y) < 2 then return c.z end
    local z = Water.LiquidZ(px, py, pz)
    self._surf = { at = now, x = px, y = py, z = z }
    return z
end

local function log(level, fmt, ...)
    if AA and AA.Log and AA.Log[level] then pcall(AA.Log[level], AA.Log, "Water", fmt, ...) end
end

-- ======================================================================
-- CALLERS
-- ======================================================================

-- Steering's watchdog, 2 Hz, bot running or not. True while surfacing for air
-- (the caller then does nothing else this tick).
-- THE BOT IS STOPPED (owner, 2026-11-07: "if breath bar shows we need to try and
-- surface before we die... even if the bot stops, it should swim to the top and
-- then stop fully"). Nothing is steering the character then, so there is no
-- objective to protect under water and waiting for the bar to fall to
-- SURFACE_PCT only spends air. WoW: Forever (classic) ONLY -- this file is shared
-- with retail, whose behaviour must not change: on retail, or an unreadable
-- flavour, the stopped threshold is simply the running one.
-- water.stopped_surface_pct (default 100 = as soon as the bar shows; 0 turns the
-- early surface off). The hysteresis is the normal one: it holds the ascend until
-- the air is back (RESUME_PCT) or the bar is gone, then releases it.
C.STOPPED_SURFACE_PCT = 100
C.STOPPED_DRY_S = 5          -- out of the water this long re-arms the one stopped episode
C.STOPPED_REPRESS_S = 2      -- stopped: no ascend re-press this soon after a release (waterline)
function Water._cfgFor(stopped)
    if stopped ~= true then return C end
    local classic = false
    pcall(function() classic = AA.Flavour ~= nil and AA.Flavour:IsClassic() == true end)
    if not classic then return C end
    local pct = C.STOPPED_SURFACE_PCT
    pcall(function()
        local v = AA.Config and AA.Config:Get("water.stopped_surface_pct", pct)
        if tonumber(v) then pct = tonumber(v) end
    end)
    if pct <= 0 then return C end
    if pct > 100 then pct = 100 end
    -- THE RELEASE POINT MUST BE ABOVE THE LATCH POINT (issue 47, tester log: "DROWNING
    -- RISK: 99% air left" / "breathing again: air back to 99%" once a second). With the
    -- latch at 100% and the release at the normal 90%, the hold released the moment it
    -- latched and latched again a tick later: ascend flapping and a Warn every second.
    -- Holding until the air is FULL (or the bar is gone) is what "swim to the top and
    -- stop" means.
    local share = pct / 100
    return setmetatable({ SURFACE_PCT = share, RESUME_PCT = math.max(C.RESUME_PCT, share), STOPPED = true },
        { __index = C })
end

function Water:BreathTick(now, stopped)
    now = now or now_()
    local b = Water.Breath()
    local sub = Water.Submerged(b)
    local cfg = Water._cfgFor(stopped)
    local mem = self._breath
    mem.stopped = (cfg.STOPPED == true)
    -- A new stopped episode is allowed after a START, or after >= STOPPED_DRY_S out
    -- of the water (a head bobbing at the waterline is not "out").
    if stopped ~= true then
        mem.stoppedDone, mem.dryFrom = nil, nil
    elseif Water.Swimming() == false then
        mem.dryFrom = mem.dryFrom or now
        if (now - mem.dryFrom) >= C.STOPPED_DRY_S then mem.stoppedDone = nil end
    else
        mem.dryFrom = nil
    end
    local surfacing, why = Water.BreathDecide(self._breath, b, sub, now, cfg)
    if why then
        if surfacing then
            -- Surfacing early because the bot is stopped is not a drowning risk: say what
            -- it is, once, at Info; the real warning is for air that is actually running out.
            if cfg ~= C and cfg.SURFACE_PCT > C.SURFACE_PCT and not mem.stoppedDone then
                log("Info", "breath bar up with the bot stopped (%s) -- surfacing.", why)
            else
                log("Warn", "DROWNING RISK: %s -- surfacing.", why)
            end
        else
            log("Info", "breathing again: %s.", why)
        end
    end
    local swimming = Water.Swimming()
    -- Out of the water with nobody on a route: the next entry is a new one,
    -- so FollowTick clears a stale ascend again (e.g. one left down across a
    -- /reload, which resets our belief but not the client's key).
    if swimming == false then self._inWater = false; self._airLogged, self._budgetLogged = nil, nil end
    self:_reconcileAscend(now, sub, swimming)
    return surfacing
end

-- The idle watchdog's press, made a real escape: under water, rise; at the
-- surface, a jump that is released.
function Water:IdleEscape(now)
    now = now or now_()
    local sub = Water.Submerged(Water.Breath())
    if sub == true then
        self._escUntil = now + C.SURFACE_HOLD_S
        self:_reconcileAscend(now, sub, true)
        return
    end
    if self._lastJumpAt and (now - self._lastJumpAt) < C.JUMP_EVERY_S then return end
    self:TapJump(now)
end

-- What earlier episodes in the same water already tried, so a character that
-- climbs out, falls back in and stalls again does not repeat every rung.
-- Kept REMEMBER_S per spot (REMEMBER_YD); shores within SHORE_RINGS' reach.
C.REMEMBER_S, C.REMEMBER_YD = 120, 10
Water._past = {}

function Water:_remember(e, now)
    if not (e and e.x) then return end
    local keep = {}
    for _, p in ipairs(self._past) do
        if (now - p.at) < C.REMEMBER_S then keep[#keep + 1] = p end
    end
    keep[#keep + 1] = { x = e.x, y = e.y, at = now, tried = e.tried,
                        sides = e.sides, shores = e.shores, noShore = e.noShore }
    self._past = keep
end

-- A new episode at (x, y) inherits what was tried near there lately.
function Water:_inherit(e, now)
    if not e.x then return end
    for _, p in ipairs(self._past) do
        if (now - p.at) < C.REMEMBER_S then
            for _, t in ipairs(p.tried or {}) do
                if d2(e.x, e.y, t.x, t.y) <= C.SHORE_RINGS[#C.SHORE_RINGS] + C.REMEMBER_YD then
                    e.tried[#e.tried + 1] = t
                end
            end
            if d2(e.x, e.y, p.x, p.y) <= C.REMEMBER_YD then
                e.sides = math.max(e.sides or 0, p.sides or 0)
                e.shores = math.max(e.shores or 0, p.shores or 0)
                e.noShore = e.noShore or p.noShore
            end
        end
    end
end

-- === A STALL THE JUMPS DID NOT SOLVE (2026-10-31) =========================
--
-- Owner: "water -> land stuck again, rock was sticking high out the water".
-- Measured on the nav server, Snowblossom (2237, -91): 2m22s in the shallows, 45
-- routes back at the same rock, and no target dropped. The ladder alone only
-- repeats the rock, so each stall past the first jumps now does what it can:
--   1. marks a circle on the rock (Steering:_noteStuckSpot),
--   2. goes back to water we really swam (`_crumbs`), so the new route does not
--      start pressed against it, then replans. With no crumb, replans from here;
--   3. a second stall at the same spot drops the destination for this move.
C.STALL_SPOT_YD = 10         -- one spot, per stretch and across episodes
C.STALL_KEEP_S = 900         -- how long a stall counts toward the second one
C.STALLS_TO_DROP = 2
C.CRUMB_YD = 4               -- a crumb every this far
C.CRUMBS = 16
C.RETREAT_MIN_YD = 8         -- a crumb nearer than this is the same trouble
C.RETREAT_MAX_YD = 60        -- further is a stale trail, not "just behind us"
C.RETREAT_CLEAR_YD = 1.5     -- outside the circle by this much
C.RETREAT_NEAR_YD = 3        -- arrived
local STUCK_WHY = "blocked: stuck in the water"
Water._crumbs = {}
Water._stalls = {}

function Water:_crumb(px, py, pz)
    if type(px) ~= "number" or type(py) ~= "number" then return end
    local c, last = self._crumbs, self._crumbs[#self._crumbs]
    if last and d2(px, py, last.x, last.y) < C.CRUMB_YD then return end
    c[#c + 1] = { x = px, y = py, z = pz }
    if #c > C.CRUMBS then table.remove(c, 1) end
end

-- Newest crumb far enough from us and outside the circle. PURE. nil: none.
function Water.PickRetreat(px, py, crumbs, circle, cfg)
    cfg = cfg or C
    for i = #crumbs, 1, -1 do
        local p = crumbs[i]
        local d = d2(px, py, p.x, p.y)
        if d >= cfg.RETREAT_MIN_YD and d <= cfg.RETREAT_MAX_YD
            and (not circle or d2(p.x, p.y, circle.x, circle.y) >= circle.r + cfg.RETREAT_CLEAR_YD) then
            return p
        end
    end
    return nil
end

-- How many stalls at this spot, this one included.
function Water:_countStall(px, py, now)
    local keep, n = {}, 1
    for _, s in ipairs(self._stalls) do
        if (now - s.at) < C.STALL_KEEP_S then
            keep[#keep + 1] = s
            if d2(px, py, s.x, s.y) <= C.STALL_SPOT_YD then n = math.max(n, s.n + 1) end
        end
    end
    keep[#keep + 1] = { x = px, y = py, at = now, n = n }
    self._stalls = keep
    return n
end

local function askReplan(steer)
    if type(steer._replan) == "function" and not steer._replanning and steer._requestReplan then
        pcall(steer._requestReplan, steer, function() end)
        return true
    end
    return false
end

-- Tells AA.StuckUpload. Never allowed to matter.
local function tellUpload(steer, e, px, py, pz, circle, rung, outcome)
    local SU = AA.StuckUpload
    if not (SU and SU.Capture) then return end
    pcall(SU.Capture, SU, "stuck in the water", { px = px, py = py, pz = pz, steer = steer,
        water = e, circle = circle, rung = rung, outcome = outcome })
end

-- Once per stretch of shore. `shoreComing`: the ladder has a shore to swim to,
-- which beats going back, so this only marks the rock. True when this took the
-- stall (and the rung is spent).
function Water:_noteStall(steer, e, px, py, pz, wp, now, shoreComing)
    if type(px) ~= "number" or type(py) ~= "number" or not (wp and type(wp.x) == "number") then return false end
    if e.stallAt and d2(px, py, e.stallAt.x, e.stallAt.y) < C.STALL_SPOT_YD then return false end
    local circle
    if not (e.markAt and d2(px, py, e.markAt.x, e.markAt.y) < C.STALL_SPOT_YD) then
        e.markAt = { x = px, y = py }
        circle = steer._noteStuckSpot
            and steer:_noteStuckSpot(px, py, pz, math.atan2(wp.y - py, wp.x - px), "stuck in the water")
    end
    -- A shore still to try is not a failure of this spot yet.
    if shoreComing then
        tellUpload(steer, e, px, py, pz, circle, "water: shore next")
        return false
    end
    e.stallAt = { x = px, y = py }
    if self:_countStall(px, py, now) >= C.STALLS_TO_DROP then
        tellUpload(steer, e, px, py, pz, circle, "water: second stall", "dropped destination")
        local goal = steer._goal or (type(steer._points) == "table" and steer._points[#steer._points]) or nil
        log("Warn", "stuck in the water at (%.0f, %.0f) again -- dropping this destination.", px, py)
        if goal and goal.x and steer._markUnreachable then
            steer:_markUnreachable(goal.x, goal.y, goal.z, STUCK_WHY)
        end
        if steer._finish then steer:_finish(false, STUCK_WHY) end
        return true
    end
    local back = Water.PickRetreat(px, py, self._crumbs, circle, C)
    local pts, idx = steer._points, steer._index
    if back and type(pts) == "table" and type(idx) == "number" then
        local p = { x = back.x, y = back.y, z = back.z, waterExit = true }
        e.retreat = p
        table.insert(pts, idx, p)
        steer._lastMoveAt = now
        tellUpload(steer, e, px, py, pz, circle, "water: retreat")
        log("Info", "going back to (%.0f, %.0f) to come at it another way.", p.x, p.y)
        if steer._reconcile then steer:_reconcile({ forward = true }) end
        return true
    end
    tellUpload(steer, e, px, py, pz, circle, "water: replan")
    return askReplan(steer)
end

-- Episode memory for the stall ladder: one per stretch of water.
function Water:_episode(now, swimming, px, py)
    local e = self._esc
    if swimming == false then
        if e then
            e.dryAt = e.dryAt or now
            if (now - e.dryAt) >= C.EPISODE_DRY_S then
                self:_remember(e, now)
                self._esc = nil
            end
        end
        return self._esc
    end
    if swimming == true then
        if not e then
            e = { tried = {}, startedAt = now }
            self._esc = e
        end
        if not e.x and type(px) == "number" and type(py) == "number" then
            e.x, e.y = px, py
            self:_inherit(e, now)
        end
        e.dryAt = nil
    end
    return e
end

-- Called from Steering:_tick on every tick of an active Follow, after the
-- waypoint is chosen. Cheap when dry: one flag read.
function Water:FollowTick(steer, now, px, py, pz, wp)
    local swimming = Water.Swimming()
    local e = self:_episode(now, swimming, px, py)
    self:_crumb(px, py, pz)
    if e and e.retreat and type(px) == "number"
        and d2(px, py, e.retreat.x, e.retreat.y) <= C.RETREAT_NEAR_YD then
        e.retreat = nil
        log("Info", "back clear of it -- replanning.")
        askReplan(steer)
    end

    if swimming ~= true then
        -- Left the water by way of a shore we chose: the route we hold still
        -- runs from the water to that edge, so ask for one from dry land.
        if swimming == false and e and e.shorePending and not e.replanned then
            e.replanned = true
            e.shorePending = nil
            if type(steer._replan) == "function" and not steer._replanning and steer._requestReplan then
                log("Info", "out of the water at the shore -- replanning from dry land.")
                pcall(steer._requestReplan, steer, function() end)
            end
        end
        if swimming == false then
            if self._pitchSet then
                self._pitchSet = nil
                local classic = false
                pcall(function() classic = AA.Flavour ~= nil and AA.Flavour:IsClassic() == true end)
                if classic then self:LevelPitch(now, 0) end
            end
            self._followUntil = 0
            self._inWater = false
            self._wd, self._wdN = nil, nil
            self:_reconcileAscend(now, false, false)
        end
        return
    end
    if flightOwns() then return end

    if not self._inWater then
        self._inWater = true
        -- A land jump elsewhere may have left ascend down (nothing released
        -- it); entering the water with it held is the bobbing bug.
        if not self._ascHeld and now >= (self._tapUntil or 0) then press("AscendStop") end
        log("Debug", "in the water at (%.0f, %.0f) on a route.", px or 0, py or 0)
    end

    if self._sampleAt and (now - self._sampleAt) < C.SAMPLE_S then return end
    self._sampleAt = now

    local sub = Water.Submerged(Water.Breath())
    -- WATCHDOG (classic only): swimming a route, 3 yd in 8 s -> a different action,
    -- whatever the stuck detector thinks. Escape = surface / jump out / edge / a
    -- shore (PickShore); when that is spent, a replan; the third stall in one
    -- swim gives this DESTINATION up as unreachable (the hunt rotates; the quest
    -- is never marked passed).
    do
        local classic = false
        pcall(function() classic = AA.Flavour ~= nil and AA.Flavour:IsClassic() == true end)
        if classic and steer and type(wp) == "table" and type(px) == "number" then
            self._wd = self._wd or {}
            if Water.StallCheck(self._wd, px, py, now, C) then
                self._wdN = (self._wdN or 0) + 1
                log("Warn", "water watchdog: under %d yd in %ds at (%.0f, %.0f) on a route (stall %d) -- trying another way.",
                    C.WD_MOVE_YD, C.WD_SECS, px, py, self._wdN)
                if self._wdN >= C.WD_DROP_AFTER then
                    self._wdN = 0
                    local goal = steer._goal or (type(steer._points) == "table" and steer._points[#steer._points]) or nil
                    if goal and goal.x and steer._markUnreachable then
                        pcall(steer._markUnreachable, steer, goal.x, goal.y, goal.z, STUCK_WHY)
                    end
                    if steer._finish then pcall(steer._finish, steer, false, STUCK_WHY) end
                    return
                end
                local okE, handled = pcall(self.Escape, self, steer, px, py, pz)
                if not (okE and handled == true) then askReplan(steer) end
            end
        end
    end
    local rise, flat, lip
    if wp and type(wp.z) == "number" and type(pz) == "number" then rise = wp.z - pz end
    if wp and type(px) == "number" then flat = d2(px, py, wp.x, wp.y) end
    if rise and rise >= C.RISE_MIN and flat and flat <= C.EDGE_NEAR then
        local s = self:SurfaceZ(px, py, pz, now)
        if s then lip = wp.z - s end
    end
    -- PITCH: level it for any swim that is not a deliberate dive (classic only).
    do
        local classic = false
        pcall(function() classic = AA.Flavour ~= nil and AA.Flavour:IsClassic() == true end)
        if classic then
            local diveRoute = false
            local last = steer and type(steer._points) == "table" and steer._points[#steer._points]
            if last and type(last.z) == "number" and type(pz) == "number" then
                local s = self:SurfaceZ(px, py, pz, now)
                if s and last.z < s - C.FLOOR_DZ then diveRoute = true end
            end
            if not diveRoute then
                local bb = Water.Breath()
                local headUnder = (type(bb) == "table" and not bb.paused and type(bb.scale) == "number" and bb.scale < 0) or nil
                self:LevelPitch(now, Water.PitchTarget(sub, rise, flat, C, headUnder))
            end
        end
    end
    local held = steer and steer._held and steer._held.forward
    -- Is the route's LAST point under the water here? Then this is a dive.
    local destUnder
    if sub == true and steer and type(steer._points) == "table" and type(pz) == "number" then
        local last = steer._points[#steer._points]
        if last and type(last.z) == "number" then
            local s = self:SurfaceZ(px, py, pz, now)
            if s then destUnder = last.z < s - C.FLOOR_DZ end
        end
    end
    local act = Water.FollowDecide({
        submerged = sub, rise = rise, flat = flat, lip = lip, forward = held, destUnder = destUnder,
        sinceJump = self._lastJumpAt and (now - self._lastJumpAt) or nil,
    }, C)
    -- WATER TO WATER IS NOT AN ASCENT (issue 9, 2026-11-05, Crystal Lake: "bot
    -- just jumps constantly"). A route over a lake floor has waypoints at or
    -- below the surface; each time the swimmer drew level with one the rule
    -- above said "the route is at or above us: come up", it popped up, swam
    -- down to the next, and bobbed for ever. Only a waypoint ABOVE the water
    -- (the shore, a dock lip) is a reason to rise; air is BreathDecide's.
    if act == "ascend" and self:_nextPointInWater() then
        act = nil
        -- ... except a waypoint AT the surface: that route is swum on top (classic only).
        local classic = false
        pcall(function() classic = AA.Flavour ~= nil and AA.Flavour:IsClassic() == true end)
        if classic and sub == true and self:_nextPointOnSurface() then
            local b = Water.Breath()
            local pct, draining
            if type(b) == "table" then
                if type(b.ms) == "number" and type(b.max) == "number" and b.max > 0 then pct = b.ms / b.max end
                draining = type(b.scale) == "number" and b.scale < 0
            end
            local surf = self:SurfaceZ(px, py, pz, now)
            local r, why = Water.RouteSurfaceDecide({
                submerged = true, onSurface = true, destUnder = destUnder,
                depth = (surf and type(pz) == "number") and (surf - pz) or nil,
                holding = self._ascHeld and now < (self._followUntil or 0) or false, pct = pct, draining = draining,
                headUnder = (type(b) == "table" and not b.paused and draining == true) or nil,
                sinceRelease = self._ascRelAt and (now - self._ascRelAt) or nil,
            }, C)
            if r == "ascend" and not (why == "air" and not self._ascHeld
                and (now - (self._ascRelAt or -1e9)) < C.ROUTE_REPRESS_S) then
                act = "ascend"
                if why == "air" and not self._airLogged then
                    self._airLogged = true
                    log("Warn", "air at %d%% on a water route -- surfacing before going on.",
                        math.floor((pct or 0) * 100))
                end
            end
        end
    end
    -- A dive that cannot be held on one breath: say so, once per swim.
    if sub == true and destUnder == true and not self._budgetLogged and steer then
        self._budgetLogged = true
        local budget = Water.DiveBudgetYd(Water.Breath(), C)
        local need = Water.RemainingLen(steer._points, steer._index, px, py)
        if budget and need > budget then
            log("Warn", "dive leg is %.0f yd but the air holds ~%.0f yd below the %d%% line -- the breath watchdog will surface it.",
                need, budget, math.floor(C.SURFACE_PCT * 100))
        end
    end
    if act == "ascend" then
        if now >= (self._followUntil or 0) then
            log("Debug", "under water on a route -- rising to the surface.")
        end
        self._followUntil = now + 0.5
    elseif act == "jump" then
        log("Info", "at the water's edge (%.1f yd up%s) -- jumping out.",
            rise or 0, lip and (", lip %.1f"):format(lip) or "")
        self:TapJump(now)
    end
    self:_reconcileAscend(now, sub, true)
end

-- The stall in water (Steering:_recoverStuck). True when this rung handled
-- it; false hands the stall to the normal ladder.
function Water:Escape(steer, px, py, pz)
    local now = now_()
    local swimming = Water.Swimming()
    if swimming ~= true then return false end
    local e = self:_episode(now, true, px, py)

    local pts, idx = steer._points, steer._index
    local wp = (type(pts) == "table" and type(idx) == "number") and pts[idx] or nil
    -- Stalled on the way back: the route from here is the best there is.
    if e.retreat then
        e.retreat = nil
        if askReplan(steer) then return true end
    end
    if e.gaveUp then return self:_noteStall(steer, e, px, py, pz, wp, now) end
    local sub = Water.Submerged(Water.Breath())
    local surfaceZ = (type(px) == "number" and type(pz) == "number") and self:SurfaceZ(px, py, pz, now) or nil
    local rise, lip
    if wp and type(wp.z) == "number" and type(pz) == "number" then
        rise = wp.z - pz
        if surfaceZ then lip = wp.z - surfaceZ end
    end

    local d = Water.EscapeDecide(e, { submerged = sub, rise = rise, lip = lip }, C)
    if d.act ~= "surface" and d.act ~= "jump" then
        if self:_noteStall(steer, e, px, py, pz, wp, now, d.act == "shore") then return true end
    end
    if d.act == "shore" then
        local okW, wade = pcall(wadeMax)
        local L = AA.Lidar
        local blockedFn
        if L and L.LosBlocked then
            blockedFn = function(x, y, z)
                return L:LosBlocked(px, py, surfaceZ, x, y, z) == true
            end
        end
        local shore = surfaceZ and Water.PickShore(px, py, surfaceZ, wp, e.tried,
            function(x, y) return liveProbe(x, y, surfaceZ) end, blockedFn, okW and wade or nil, C)
        if shore then
            shore.waterExit = true
            e.tried[#e.tried + 1] = shore
            e.shorePending, e.replanned = shore, false
            table.insert(pts, idx, shore)
            steer._lastMoveAt = now
            log("Info", "%s -- swimming to the shore at (%.0f, %.0f), %.0f yd away.",
                d.why, shore.x, shore.y, d2(px, py, shore.x, shore.y))
            if steer._reconcile then steer:_reconcile({ forward = true }) end
            return true
        end
        e.noShore = true
        log("Info", "%s -- and no shore found near (%.0f, %.0f)%s.", d.why, px or 0, py or 0,
            surfaceZ and "" or " (water surface unreadable)")
        d = Water.EscapeDecide(e, { submerged = sub, rise = rise, lip = lip }, C)
    end

    if d.act == "giveup" then
        if not e.gaveUpLogged then
            e.gaveUpLogged = true
            log("Warn", "stuck in the water at (%.0f, %.0f): %s -- handing over to the stuck ladder.",
                px or 0, py or 0, d.why)
        end
        return false
    end

    if not e.loggedAt or (now - e.loggedAt) >= C.LOG_EVERY or d.act ~= e.lastAct then
        e.loggedAt, e.lastAct = now, d.act
        log("Info", "stuck in the water at (%.0f, %.0f): %s.", px or 0, py or 0, d.why)
    end

    if d.act == "surface" then
        self._escUntil = now + C.SURFACE_HOLD_S
        if steer._reconcile then steer:_reconcile({ forward = true }) end
        self:_reconcileAscend(now, sub, true)
    elseif d.act == "jump" then
        if steer._reconcile then steer:_reconcile({ forward = true }) end
        self:TapJump(now)
    elseif d.act == "edge" then
        steer._sidestepKey = d.side
        steer._sidestepUntil = now + d.dur
        if steer._reconcile then steer:_reconcile({ forward = true, [d.side] = true }) end
    end
    return true
end

AA.Water = Water
return Water
