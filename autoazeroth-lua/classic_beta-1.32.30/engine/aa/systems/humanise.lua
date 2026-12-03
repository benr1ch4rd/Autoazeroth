-- aa/systems/humanise.lua -- one character, one WALKING STYLE, the same every session.
--
-- The style is a small set of numbers (how wide the heading wobbles, how often the
-- character stops, how early it commits to a turn ...) drawn from a SESSION-scoped
-- style id (math.random + GetTime, drawn once per load; never the player GUID and
-- no longer AA.Nav._journeyId): a fixed per-character style is itself a signature
-- that repeats every session. Later tasks read it from Steering / Nav; this file
-- only DERIVES it and hands out reproducible random streams. It presses nothing.
-- The only game state it reads beyond the flavour and one setting is Allowed()'s
-- (may the character pause here: combat, transport, swimming ...).
--
-- NEUTRAL is the "off" profile: every value reproduces today's steering constant
-- (turn rate 240 deg/s from steering.lua cfg.TURN_RATE, scale 1.0, amplitudes 0,
-- rates 0). It is used on every flavour but classic_beta (retail stays exactly as
-- it was: flavour changes stay in their flavour), with the nav.humanise setting
-- off, and whenever no style could be derived (never a definite style from nothing).
--
-- RANDOMNESS: the wobble, look-ahead and facing skew draw from a PRIVATE stream
-- (seeded from the style id), never the global math.random. Tests pin the global
-- stream and steering counts its calls, and a rotation may reseed it.
--
-- No bit operations in Lua 5.1: the hash and the PRNG are arithmetic in doubles,
-- kept far below 2^53.
local Host, AA = ...
AA = AA or (type(Host) == "table" and Host.AA) or {}

local Humanise = {}
local TWO_PI_H = math.pi * 2

-- Each entry is the span a character's value is drawn from. The six measurable
-- keys use the same names as Trail.fit() in tools/movement_trail.lua so a fitted
-- recording replaces them one for one.
Humanise.RANGES = {
    -- PROVISIONAL: replace from tools/fit_movement_profile.lua output
    wobble_amp_deg           = { lo = 1.0,  hi = 4.0,  provisional = true },
    -- PROVISIONAL: replace from tools/fit_movement_profile.lua output
    wobble_period_s          = { lo = 2.0,  hi = 6.0,  provisional = true },
    -- PROVISIONAL: replace from tools/fit_movement_profile.lua output
    turn_rate_deg_s          = { lo = 180,  hi = 300,  provisional = true },
    -- PROVISIONAL: replace from tools/fit_movement_profile.lua output
    -- (was 0.2-1.5; raised to 0.45-2.2 in the 2026-11 de-fingerprinting merge)
    pause_rate_per_min       = { lo = 0.45, hi = 2.2,  provisional = true },
    pause_len_s              = { lo = 0.4,  hi = 2.5,  provisional = true },
    -- PROVISIONAL: replace from tools/fit_movement_profile.lua output
    look_around_rate_per_min = { lo = 0.2,  hi = 1.2,  provisional = true },
    -- PROVISIONAL: replace from tools/fit_movement_profile.lua output
    turn_smoothness          = { lo = 0.6,  hi = 1.4,  provisional = true },
    -- PROVISIONAL: replace from tools/fit_movement_profile.lua output
    look_ahead_scale         = { lo = 0.8,  hi = 1.3,  provisional = true },
    -- PROVISIONAL: replace from tools/fit_movement_profile.lua output
    arrive_radius_bias       = { lo = 0.9,  hi = 1.6,  provisional = true },
    -- PROVISIONAL: replace from tools/fit_movement_profile.lua output
    error_rate_per_min       = { lo = 0.05, hi = 0.4,  provisional = true },
    -- PROVISIONAL: replace from tools/fit_movement_profile.lua output
    -- (hi 0.3, not the spec's 0.6: over 0.3 the walk turned back more than
    -- 0.5 times a bend beyond the plain walk on some 20-bend sim routes --
    -- tools/test_humanise_steering.lua walked_reversals_under_budget)
    inside_line              = { lo = 0.0,  hi = 0.3,  provisional = true },
    -- PROVISIONAL: replace from tools/fit_movement_profile.lua output
    fatigue_full_s           = { lo = 1800, hi = 5400, provisional = true },
    -- PROVISIONAL: replace from tools/fit_movement_profile.lua output
    break_s                  = { lo = 20,   hi = 90,   provisional = true },
}

-- Draw order is fixed (never pairs()): the same id must give the same profile.
local ORDER = { "wobble_amp_deg", "wobble_period_s", "turn_rate_deg_s", "pause_rate_per_min",
    "pause_len_s", "look_around_rate_per_min", "turn_smoothness", "look_ahead_scale",
    "arrive_radius_bias", "error_rate_per_min", "inside_line", "fatigue_full_s", "break_s" }

-- steering.lua cfg.TURN_RATE. turn_rate_mult is the profile's rate relative to it.
local TODAY_TURN_RATE = 240

Humanise.NEUTRAL = {
    neutral                  = true,
    wobble_amp_deg           = 0,
    wobble_period_s          = 4.0,
    turn_rate_deg_s          = TODAY_TURN_RATE,
    turn_rate_mult           = 1.0,
    pause_rate_per_min       = 0,
    pause_len_s              = 0,
    look_around_rate_per_min = 0,
    turn_smoothness          = 1.0,
    look_ahead_scale         = 1.0,
    arrive_radius_bias       = 1.0,
    error_rate_per_min       = 0,
    inside_line              = 0,
    fatigue_full_s           = 0,
    break_s                  = 0,
}

-- Park-Miller minimal standard generator: x' = 16807 * x mod (2^31 - 1).
-- 16807 * 2^31 < 2^46, exact in a double.
local MOD = 2147483647
local MUL = 16807

local function step(x) return math.fmod(x * MUL, MOD) end

-- id -> 31-bit seed. A salt keeps the profile stream and the run stream apart.
local function seedOf(idHex, salt)
    local h = 5381 + salt
    for i = 1, #idHex do
        h = math.fmod(h * 131 + idHex:byte(i), 2147483629)
    end
    h = math.fmod(h, MOD - 1) + 1          -- 1 .. MOD-1, never 0
    for _ = 1, 8 do h = step(h) end        -- mix a near-identical id apart
    return h
end

local function unit(x) return (x - 1) / (MOD - 1) end   -- [0,1)

local function validId(idHex)
    return type(idHex) == "string" and #idHex == 16 and idHex:find("^%x+$") ~= nil
end

-- Pure: no AA environment. nil for a nil or non-16-hex id.
function Humanise.derive(idHex)
    if not validId(idHex) then return nil end
    idHex = idHex:lower()
    local x = seedOf(idHex, 0)
    local p = { id4 = idHex:sub(1, 4) }
    for _, k in ipairs(ORDER) do
        x = step(x)
        local r = Humanise.RANGES[k]
        p[k] = r.lo + unit(x) * (r.hi - r.lo)
    end
    p.turn_rate_mult = p.turn_rate_deg_s / TODAY_TURN_RATE
    return p
end

local function log(fmt, ...)
    local args = { ... }
    pcall(function()
        if AA.Log and AA.Log.Debug then AA.Log.Debug(AA.Log, "Humanise", fmt, unpack(args)) end
    end)
end

-- GetTime() or 0 for a pcall: hoisted, not a closure per call (LookAhead and
-- SkewFacing are asked on Steering's 50 Hz tick).
local function clockOr0() return GetTime() or 0 end

-- cached state; _reset() drops it (tests, and a flavour or setting change)
local profile, stream = nil, nil
local fallbackSeeded = false          -- stream came from the fixed seed, not a real id
local sessStart, lastActive = nil, nil -- fatigue clock; memory only, a reload starts at 0
local aux = nil                        -- private stream for wobble / look-ahead / skew
local wob = { v = 0, target = 0, nextAt = 0, at = nil, lat = 0 }
local look = { mult = 1, nextAt = 0 }
local skewOff, skewTarget, skewAbs, skewUntil, skewAt = 0, nil, nil, -1, nil
local skewTau = 0.6
local enabledScope, enabledMemo = nil, nil   -- Enabled()'s per-tick memo (see Enabled)
-- Test seam: a function returning a 16-hex style id. nil in production.
Humanise._idSource = nil

function Humanise._reset()
    profile, stream, fallbackSeeded, aux = nil, nil, false, nil
    sessStart, lastActive = nil, nil
    wob.v, wob.target, wob.nextAt, wob.at, wob.lat = 0, 0, 0, nil, 0
    look.mult, look.nextAt = 1, 0
    skewOff, skewTarget, skewAbs, skewUntil, skewAt, skewTau = 0, nil, nil, -1, nil, 0.6
    enabledScope, enabledMemo = nil, nil
end

-- Read the way steering.lua's tunable() reads settings. Default ON, and on
-- classic_beta only: retail and every other flavour keep today's walk (the
-- friend's de-fingerprinting patch ran it everywhere; here it is gated).
-- PER-TICK MEMO (perf, 2026-11-22). Steering's 50 Hz tick asks for the profile
-- ~7 times a tick (Profile -> Enabled each time), and every Enabled was two fresh
-- closures plus a Config:Get that splits its path into a new table. Steering:_tick
-- sets Humanise._tickScope to a fresh number for the length of ONE tick and clears
-- it after (nil outside a tick), so inside a tick the answer is read once; outside
-- one -- a panel, a test, any other caller -- every call reads afresh, as before.
-- A setting change can therefore never wait longer than the tick it lands in.
-- The scope numbers count on Humanise._tickSeq (here, not in Steering, so a hot
-- reload of steering.lua cannot hand out a number this memo already holds).
Humanise._tickScope, Humanise._tickSeq = nil, 0
local function readFlavour() return AA.Flavour and AA.Flavour:Get() end
local function readSetting() return AA.Config and AA.Config:Get("nav.humanise", nil) end
function Humanise:Enabled()
    local sc = Humanise._tickScope
    if sc ~= nil and sc == enabledScope then return enabledMemo end
    local v
    local ok, flav = pcall(readFlavour)
    if not ok or flav ~= "classic_beta" then
        v = false
    else
        v = true
        local okC, c = pcall(readSetting)
        if okC and c ~= nil then v = c and true or false end
    end
    if sc ~= nil then enabledScope, enabledMemo = sc, v end
    return v
end

-- Session-scoped style id. Never derive this from the player GUID: a GUID hash
-- gives the same wobble amplitude, period, phase and pause cadence to the same
-- character forever, which is trivial to correlate across sessions.
local function freshStyleId()
    if Humanise._idSource then
        local ok, id = pcall(Humanise._idSource)
        return ok and id or nil
    end
    local t = 0
    pcall(function() t = GetTime() or 0 end)
    local s = ("%.4f:%d:%d"):format(t, math.random(0, 2147483646), math.random(0, 2147483646))
    local h1, h2 = 5381, 52711
    for i = 1, #s do
        local b = s:byte(i)
        h1 = (h1 * 131 + b) % 4294967291
        h2 = (h2 * 137 + b + i) % 4294967279
    end
    return string.format("%08x%08x", h1, h2)
end

function Humanise:Profile()
    if not Humanise:Enabled() then return Humanise.NEUTRAL end
    if profile then return profile end
    local id = freshStyleId()
    local p = Humanise.derive(id)
    if not p then return Humanise.NEUTRAL end
    profile = p
    stream = seedOf(id:lower(), 977)
    aux = seedOf(id:lower(), 4243)
    fallbackSeeded = false                                     -- reseeded from the real id, once
    -- The id is shown as its first 4 hex digits only, never whole.
    log("style for %s...: wobble %.1f deg/%.1fs, turn %d deg/s, pause %.2f/min x %.1fs, look-around %.2f/min",
        p.id4, p.wobble_amp_deg, p.wobble_period_s, p.turn_rate_deg_s,
        p.pause_rate_per_min, p.pause_len_s, p.look_around_rate_per_min)
    return profile
end

-- A reproducible stream in [0,1): same id + same call sequence = same numbers.
-- Before an id is readable (neutral) it still returns numbers, from a fixed seed.
function Humanise:Next()
    if not stream or fallbackSeeded then
        Humanise:Profile()      -- on a real id this reseeds the stream (and clears fallbackSeeded)
        if not stream then stream = seedOf("0000000000000000", 977); fallbackSeeded = true end
    end
    stream = step(stream)
    return unit(stream)
end

-- Session fatigue 0..1: how long the character has been moving without a real
-- break. Steering calls NoteActivity(now) on every tick that holds a key; a gap of
-- the profile's break_s with no activity starts the clock again. `now` is
-- GetTime()-style seconds from the caller; nothing here reads the clock.
local function clockValues()
    local p = Humanise:Profile()
    if p.neutral then return nil end
    local r = Humanise.RANGES
    local brk = p.break_s or (r.break_s.lo + r.break_s.hi) / 2
    local full = p.fatigue_full_s or (r.fatigue_full_s.lo + r.fatigue_full_s.hi) / 2
    return brk, full
end

function Humanise:NoteActivity(now)
    if type(now) ~= "number" then return end
    local brk = clockValues()
    if not brk then return end
    if not sessStart or not lastActive or now - lastActive >= brk then sessStart = now end
    lastActive = now
end

function Humanise:Fatigue(now)
    if type(now) ~= "number" or not sessStart or not lastActive then return 0 end
    local brk, full = clockValues()
    if not brk or now - lastActive >= brk then return 0 end
    if full <= 0 or now <= sessStart then return 0 end
    local f = (now - sessStart) / full
    if f > 1 then return 1 end
    return f
end

-- === STEERING'S QUESTIONS (Task 5) =====================================
-- Each answers today's value when the profile is neutral, so retail and the
-- setting-off case walk exactly as before.

-- One draw from the private stream (see the header). Only reached on a
-- non-neutral profile, which seeds `aux`; the fixed fallback seed is a safety net.
local function rnd()
    if not aux then aux = seedOf("0000000000000000", 4243) end
    aux = step(aux)
    return unit(aux)
end

-- How far ahead the chord search aims. A single fixed value for a whole session
-- is itself a signature: the aim point sits at a constant distance from the
-- player, so the walked curvature spectrum is flat and identical every run.
-- Re-roll the multiplier every 4-12 s instead, so the lookahead breathes
-- (clamped to 0.65-1.45 x steering's cfg.LOOK_AHEAD). Neutral: `base` itself.
function Humanise:LookAhead(base)
    local p = Humanise:Profile()
    if p.neutral or type(base) ~= "number" then return base end
    local now = 0
    local okN, tn = pcall(clockOr0)
    if okN then now = tn end
    if now >= look.nextAt then
        look.mult = 0.72 + rnd() * 0.66
        look.nextAt = now + 4.0 + rnd() * 8.0
    end
    local scale = p.look_ahead_scale or 1
    local v = base * scale * look.mult
    if v < base * 0.65 then v = base * 0.65 elseif v > base * 1.45 then v = base * 1.45 end
    return v
end

-- The wobble never exceeds this (degrees). It is under HALF of steering.lua
-- cfg.FOLLOW_START (3): the drift then moves the wanted heading less than
-- FOLLOW_START peak to peak, so it can never start a correction by itself,
-- whatever facing it began from. The provisional wobble_amp_deg range reaches 4;
-- above 1.4 it is held at 1.4 until a fitted range replaces it.
-- (The de-fingerprinting patch raised this to 3.0 and the lateral cap to 0.6:
-- at 3.0 the drift alone spans 6 deg peak to peak, twice FOLLOW_START, so
-- steering would "correct" its own wobble, and 0.6 yd is over half the ~1.09 yd
-- wall clearance. Kept at the proven values; the new wobble is bounded by both.)
Humanise.WOBBLE_MAX_DEG = 1.4
-- How far the wobble alone may carry the character off the route's line
-- (yards, at run speed WOBBLE_RUN_YD_S). The server keeps a route ~1.09 yd from
-- walls; this is a quarter of it.
Humanise.WOBBLE_LAT_MAX_YD = 0.25
Humanise.WOBBLE_RUN_YD_S = 7

-- Heading wobble at `now` (GetTime seconds): radians, signed (+ = counter-
-- clockwise). NON-PERIODIC: re-draw a target in [-1, 1] every fraction of the
-- style period and ease toward it, so there is no fixed frequency and no fixed
-- phase to correlate (the old wobble was two fixed sines). amplitude is
-- wobble_amp_deg x (1 + 0.35 x fatigue), capped by WOBBLE_MAX_DEG.
-- Second value: the drift's sideways carry PER YARD/SECOND of speed (seconds x
-- radians): the running integral of the first, so speed x it is how far left of
-- the route the wobble has put the character. Steering shifts its idea of "the
-- line" by that much, so it does not steer the drift back out. It is kept within
-- WOBBLE_LAT_MAX_YD at run speed by (a) holding each draw no longer than it takes
-- a full-amplitude drift to cover that distance and (b) steering a draw back
-- across the line once the carry is past 0.2 of the cap. 0, 0 when neutral.
function Humanise:Wobble(now)
    local p = Humanise:Profile()
    if p.neutral or type(now) ~= "number" then return 0, 0 end
    local ampDeg = (p.wobble_amp_deg or 0) * (1 + 0.35 * Humanise:Fatigue(now))
    if ampDeg > Humanise.WOBBLE_MAX_DEG then ampDeg = Humanise.WOBBLE_MAX_DEG end
    local per = p.wobble_period_s or 4
    if ampDeg <= 0 or per <= 0 then return 0, 0 end
    local amp = math.rad(ampDeg)
    local run, latMax = Humanise.WOBBLE_RUN_YD_S, Humanise.WOBBLE_LAT_MAX_YD

    if now >= wob.nextAt then
        local t = rnd() * 2 - 1
        local latYd = wob.lat * run
        if latYd > latMax * 0.2 and t > 0 then t = -t
        elseif latYd < -latMax * 0.2 and t < 0 then t = -t end
        wob.target = t
        local hold = per * (0.35 + rnd() * 1.3)
        -- a full-amplitude drift's time to 0.45 of the cap (the rest is the walk's own
        -- tracking lag, which grows with speed: measured at 11-14 yd/s)
        local cap = 0.45 * latMax / (amp * run)
        if hold > cap then hold = cap end
        wob.nextAt = now + hold
    end
    local dt = now - (wob.at or now)
    wob.at = now
    if dt < 0 then dt = 0 elseif dt > 0.25 then dt = 0.25 end
    local tau = math.max(0.25, per * 0.22)
    wob.v = wob.v + (wob.target - wob.v) * math.min(1, dt / tau)
    wob.lat = wob.lat + amp * wob.v * dt
    return amp * wob.v, wob.lat
end

-- Combat facing. Never sit dead-on a target: hold a small offset, re-draw it
-- every 1.1-3.4 s, and reject a draw that repeats either the previous offset or
-- the previous absolute angle. The offset (2.5-11 deg) is far inside any cast
-- cone and the facing system's own 8 deg deadzone is measured to the SKEWED
-- bearing, so the character is never more than ~19 deg off its target.
-- Neutral (retail, setting off): the bearing itself, untouched.
Humanise.SKEW_MIN_DEG = 2.5
Humanise.SKEW_MAX_DEG = 11.0
Humanise.SKEW_HOLD_MIN_S = 1.1
Humanise.SKEW_HOLD_MAX_S = 3.4
Humanise.SKEW_REPEAT_DEG = 1.5

local function wrapPi(a)
    a = a % TWO_PI_H
    if a > math.pi then a = a - TWO_PI_H end
    return a
end

function Humanise:SkewFacing(bearing)
    if type(bearing) ~= "number" then return bearing end
    if Humanise:Profile().neutral then return bearing end
    local now = 0
    local okN, tn = pcall(clockOr0)
    if okN then now = tn end

    if skewTarget == nil or now >= skewUntil then
        local lo = math.rad(Humanise.SKEW_MIN_DEG)
        local hi = math.rad(Humanise.SKEW_MAX_DEG)
        local rep = math.rad(Humanise.SKEW_REPEAT_DEG)
        local pick
        for _ = 1, 8 do
            local mag = lo + rnd() * (hi - lo)
            local cand = (rnd() < 0.5) and -mag or mag
            local abs = (bearing + cand) % TWO_PI_H
            local offOk = (skewTarget == nil) or math.abs(cand - skewTarget) > rep
            local absOk = (skewAbs == nil) or math.abs(wrapPi(abs - skewAbs)) > rep
            if offOk and absOk then pick = cand break end
        end
        if pick == nil then
            local mag = lo + rnd() * (hi - lo)
            pick = (rnd() < 0.5) and -mag or mag
        end
        skewTarget = pick
        skewTau = 0.45 + rnd() * 0.25
        skewUntil = now + Humanise.SKEW_HOLD_MIN_S
            + rnd() * (Humanise.SKEW_HOLD_MAX_S - Humanise.SKEW_HOLD_MIN_S)
    end

    -- Ease the offset so re-draws read as a head drift, not a twitch.
    local dt = now - (skewAt or now)
    skewAt = now
    if dt < 0 then dt = 0 elseif dt > 0.2 then dt = 0.2 end
    skewOff = skewOff + (skewTarget - skewOff) * math.min(1, dt / skewTau)

    skewAbs = (bearing + skewOff) % TWO_PI_H
    return skewAbs
end

-- The turn-rate multiplier that replaces steering's random per-session 0.8-1.2
-- draw: the profile's turn_rate_mult. nil when neutral -- steering then keeps
-- its own draw exactly as today (it is never multiplied with this).
function Humanise:TurnRateScale()
    local p = Humanise:Profile()
    if p.neutral then return nil end
    return p.turn_rate_mult
end

-- === ARRIVAL RADIUS (Task 6) ===========================================
-- A non-final, unflagged waypoint is "reached" at a radius drawn once per
-- waypoint from 0.5 .. min(spacing/2, edge_dist - ARRIVE_MARGIN_YD, 2): about 1 yd
-- in open ground at the server's 2 yd spacing, tighter near a wall. The draw is
-- biased by the profile's arrive_radius_bias and cached on the waypoint (_hr),
-- so it never re-rolls per tick. Steering's walked-past rule still advances a
-- waypoint the character passes outside the smaller circle.
--
-- nil (steering keeps today's cfg.ARRIVE): neutral, no edge_dist (or <= 0),
-- `flagged` (door / narrow / offmesh / corner: those keep the tight corner rule),
-- a water exit. Steering never asks for the final waypoint.
Humanise.ARRIVE_MIN_YD = 0.5
Humanise.ARRIVE_MAX_YD = 2.0      -- the spec's 0.5-2 yd range; steering's cfg.ARRIVE
Humanise.ARRIVE_MARGIN_YD = 0.3
Humanise.ARRIVE_FLOOR_YD = 0.3
Humanise.ARRIVE_SPACING_DEF = 2.0

function Humanise:ArriveRadius(wp, spacing, flagged)
    if type(wp) ~= "table" or flagged or wp.waterExit then return nil end
    local e = wp.edge_dist
    if type(e) ~= "number" or e <= 0 then return nil end
    local p = Humanise:Profile()
    if p.neutral then return nil end
    if type(wp._hr) == "number" then return wp._hr end
    if type(spacing) ~= "number" or spacing <= 0 then spacing = Humanise.ARRIVE_SPACING_DEF end
    local cap = math.min(spacing / 2, e - Humanise.ARRIVE_MARGIN_YD, Humanise.ARRIVE_MAX_YD)
    local r
    if cap < Humanise.ARRIVE_MIN_YD then
        r = math.max(cap, Humanise.ARRIVE_FLOOR_YD)    -- no draw: there is no span to draw from
    else
        -- The bias skews the draw inside the span (u ^ (1/bias): above 1 leans
        -- wide, below 1 leans tight) rather than multiplying the radius, which
        -- would pile every wide-biased draw up at the cap.
        local lo = Humanise.ARRIVE_MIN_YD
        local bias = p.arrive_radius_bias
        if type(bias) ~= "number" or bias <= 0 then bias = 1 end
        r = lo + (Humanise:Next() ^ (1 / bias)) * (cap - lo)
        if r < lo then r = lo end
        if r > cap then r = cap end
    end
    wp._hr = r
    return r
end

-- === INSIDE LINE (Task 8) ==============================================
-- A person walking a winding path keeps to the inside of a bend and drifts
-- back to the middle on the straight after it. LateralBias says how far, as a
-- sideways offset of the line steering follows, INSIDE the corridor the server
-- returned: no server field, no change to how often routes are planned (HUM-4).
--
-- SIGN: yards, + = LEFT of travel (counter-clockwise of the leg's direction).
-- The inside of a left bend is its left, so a left bend gives +, a right bend -.
-- Steering (Steering:_insideLine) applies the SIZE as extra cut allowance in
-- its look-ahead chord test, which takes the inside of whichever way the route
-- turns; the sign is for callers and tests that want the side.
--
-- A pure function of the route, the character's place on it and the profile:
-- no draw from Next(), no clock. Steering eases it in time and bounds it.
--
--   sharpness  S = sum over the waypoints near the character of the route's
--              signed turn there x a tent weight 1 - |d - INSIDE_LEAD_YD| /
--              INSIDE_BEND_YD (d = the waypoint's distance along the route from
--              the character, + ahead, - behind). Magnitude inside_line x
--              min(1, |S| / INSIDE_SAT_DEG), sign that of S: 0 on a straight,
--              rising with the bend's angle, full from INSIDE_SAT_DEG.
--              The tent is centred 8 yd PAST the bend (LEAD -8): the target
--              starts to rise 8 yd before the bend, is largest just after it
--              and is gone 24 yd on, so the extra chord cut is there through
--              the whole bend and eases off on the straight after it, where the
--              chord test no longer binds (an ease-off while it still binds
--              would swing the aim back: a turn back). Through an S-bend the
--              earlier bend's share fades out over the last INSIDE_FADE_YD to
--              the next one, so the sign is the coming bend's at its apex.
--   clearance  never more than edge_dist - INSIDE_MARGIN_YD - INSIDE_SLACK_YD
--              of any waypoint within the look-ahead window (|d| <=
--              INSIDE_NEAR_YD x look_ahead_scale); 0 when any waypoint there has
--              no edge_dist (or <= 0), is flagged (door / narrow / offmesh) or
--              is a corner over INSIDE_TIGHT_DEG (steering's isCorner). Beyond
--              the window a waypoint's limit relaxes by INSIDE_SLOPE per yard,
--              so a narrow spot or a gate coming up lowers the bias ahead of
--              time, at about the rate steering lets it move, not as a step.
--
-- Returns bias, room, roomAll: room is the bias's own limit (>= 0); roomAll the
-- same limit from edge_dist alone (no gates: the wobble has its own), which
-- steering shares between the heading wobble's reach (the wobble is scaled to
-- fit it) and the inside line, or nil when a waypoint in the look-ahead window
-- has no edge_dist (the wobble then keeps its own behaviour). Neutral: 0, 0, nil.
Humanise.INSIDE_MARGIN_YD = 0.3
-- The plain walk already cuts a bend by up to steering's cfg.LOOK_CUT (0.2),
-- on top of which the inside line adds its size: this keeps that much clear so
-- the WALKED path stays inside edge_dist - INSIDE_MARGIN_YD
-- (tools/test_humanise_steering.lua measures it on six 20-bend routes).
Humanise.INSIDE_SLACK_YD = 0.2
Humanise.INSIDE_NEAR_YD = 6        -- steering cfg.LOOK_AHEAD (scaled by look_ahead_scale)
Humanise.INSIDE_BEND_YD = 16       -- the tent's half width (yd)
Humanise.INSIDE_LEAD_YD = -8       -- the tent peaks when the bend is this far ahead (- = behind)
Humanise.INSIDE_FADE_YD = 8        -- an S-bend: the bend before fades out over the last 8 yd to the next
Humanise.INSIDE_SAT_DEG = 90       -- a bend this sharp gets the full inside_line
Humanise.INSIDE_TIGHT_DEG = 40     -- steering cfg.CORNER_TURN_DEG (isCorner)
Humanise.INSIDE_SLOPE = 0.05       -- yd of limit per yd beyond the window (0.35 yd/s at run)

local function turnAt(pts, j)
    local a, w, b = pts[j - 1], pts[j], pts[j + 1]
    if not (a and w and b) then return 0 end
    local d1x, d1y, d2x, d2y = w.x - a.x, w.y - a.y, b.x - w.x, b.y - w.y
    if (d1x * d1x + d1y * d1y) < 1e-4 or (d2x * d2x + d2y * d2y) < 1e-4 then return 0 end
    return math.atan2(d1x * d2y - d1y * d2x, d1x * d2x + d1y * d2y)
end

local function flaggedWp(w)
    return (w.offmesh or w.door or w.narrow) and true or false
end

-- One call's running state (LateralBias is not re-entrant; nothing it calls
-- calls it back). Module locals, so a tick allocates no closure.
local vS, vSg, vOld, vFirst, vRoom, vAll, vUnk = 0, 0, 0, nil, 0, nil, false
-- A turn smaller than this does not start a new bend (S-bend rule below).
local SIGN_MIN = math.rad(2)

local function visitWp(pts, j, d, near, bendW, slope, keep, tight, lead)
    local q = pts[j]
    local ad = (d < 0) and -d or d
    local e = q.edge_dist
    local known = type(e) == "number" and e > 0
    local th = turnAt(pts, j)
    local gate = flaggedWp(q) or th > tight or th < -tight
    local far = (ad > near) and slope * (ad - near) or 0
    local clear = known and math.max(0, e - keep) or 0
    local lim = (gate and 0 or clear) + far
    if lim < vRoom then vRoom = lim end
    if known then
        if not vAll or clear + far < vAll then vAll = clear + far end
    elseif ad <= near then
        vUnk = true
    end
    local dc = d - lead
    if dc < 0 then dc = -dc end
    if dc < bendW then
        -- Visited in route order. A bend the other way starts a new run: the
        -- earlier runs (vOld) count in full while the new bend's first vertex
        -- is still INSIDE_FADE_YD or more ahead and not at all once the character
        -- reaches it (LateralBias), so through an S-bend the line moves over to
        -- the inside of the bend coming up, continuously, and is never on the
        -- outside of it at its apex because the previous bend weighs more.
        if th > SIGN_MIN or th < -SIGN_MIN then
            local sg = (th > 0) and 1 or -1
            if sg ~= vSg then
                if vSg ~= 0 then vOld, vFirst = vOld + vS, d end
                vS, vSg = 0, sg
            end
        end
        vS = vS + th * (1 - dc / bendW)
    end
end

function Humanise:LateralBias(pts, i, px, py)
    local p = Humanise:Profile()
    if p.neutral then return 0, 0, nil end
    local scale = tonumber(p.inside_line) or 0
    if type(pts) ~= "table" or type(i) ~= "number" or type(px) ~= "number" or type(py) ~= "number" then
        return 0, 0, nil
    end
    local n = #pts
    if n < 2 or i < 1 or i > n then return 0, 0, nil end
    local near = Humanise.INSIDE_NEAR_YD * (tonumber(p.look_ahead_scale) or 1)
    local bendW = Humanise.INSIDE_BEND_YD
    local slope = Humanise.INSIDE_SLOPE
    local keep = Humanise.INSIDE_MARGIN_YD + Humanise.INSIDE_SLACK_YD
    local tight = math.rad(Humanise.INSIDE_TIGHT_DEG)
    -- far enough that a limit beyond it can no longer bind the bias or the wobble
    local lead = Humanise.INSIDE_LEAD_YD
    local reach = math.max(bendW + ((lead < 0) and -lead or lead), near + (scale + 0.5) / slope)
    -- Along-route distance of pts[i] from the character: the character's place
    -- is its projection on the leg in (pts[i-1] -> pts[i]), so the distances do
    -- not jump when the index moves on.
    local di
    local w = pts[i]
    if i > 1 then
        local a = pts[i - 1]
        local dx, dy = w.x - a.x, w.y - a.y
        local L = math.sqrt(dx * dx + dy * dy)
        if L > 1e-6 then
            di = L - ((px - a.x) * dx + (py - a.y) * dy) / L
        end
    end
    if not di then di = math.sqrt((w.x - px) ^ 2 + (w.y - py) ^ 2) end
    vS, vSg, vOld, vFirst, vRoom, vAll, vUnk = 0, 0, 0, nil, scale, nil, false
    -- One pass in route order: back to `reach` behind, then on to `reach` ahead.
    local j0, d = i, di
    while j0 > 1 do
        local a, b = pts[j0 - 1], pts[j0]
        local dd = d - math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2)
        if dd < -reach then break end
        j0, d = j0 - 1, dd
    end
    for j = j0, n do
        if j > j0 then
            local a, b = pts[j - 1], pts[j]
            d = d + math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2)
        end
        if d > reach then break end
        visitWp(pts, j, d, near, bendW, slope, keep, tight, lead)
    end
    local S, room, roomAll, unknownNear = vS, vRoom, vAll, vUnk
    if vFirst then
        local f = vFirst / Humanise.INSIDE_FADE_YD
        if f > 1 then f = 1 elseif f < 0 then f = 0 end
        S = S + vOld * f
    end
    if unknownNear then roomAll = nil end
    if room < 0 then room = 0 end
    local mag = scale * math.min(1, math.abs(S) / math.rad(Humanise.INSIDE_SAT_DEG))
    if mag > room then mag = room end
    if mag <= 0 then return 0, room, roomAll end
    return (S > 0) and mag or -mag, room, roomAll
end

-- === PAUSES AND LOOK-AROUNDS (Task 7) ==================================
-- A person walking a long way stops now and then -- at a junction, to look
-- round -- and hesitates a moment before a sharp corner. Steering asks at a
-- waypoint it has just reached: Allowed(steer) first (nothing is drawn unless it
-- says yes), then PauseFor(kind), then for a junction pause LookAround(now).
--
-- Kinds:
--   "junction"  every pause_rate_per_min per minute WALKED on average: the gap
--               to the next is 60/rate x (0.4 .. 1.6), drawn when the last one
--               starts. Length pause_len_s x (0.6 .. 1.4).
--   "prelook"   before a corner over 50 deg (steering judges the corner):
--               PRELOOK_CHANCE (scaled by the pause rate) of a hesitation of
--               0.15 .. 0.3 x pause_len_s, never over PRELOOK_MAX_S.
--   "areaload"  always nil. Nothing reachable from Steering says a loading
--               screen has just ended (the teleport guard sees a position jump,
--               which is also a blink or a knock-back), so there is nothing to
--               attach it to.
-- Any pause: never within PAUSE_GAP_S of the end of the last one, never over
-- PAUSE_MAX_S. Neutral: nil, and no draw. Fatigue does not scale them yet.
-- Steering feeds NoteWalking only on ticks a pause could be allowed, and asks
-- for none until PAUSE_FOLLOW_MIN_S of the CURRENT Follow has been walked so.
Humanise.PAUSE_MAX_S = 3.0
Humanise.PAUSE_GAP_S = 8.0
Humanise.PAUSE_FOLLOW_MIN_S = 4.5   -- (was 8.0, = the gap) a route may pause once 4.5 s of it is walked; PAUSE_GAP_S still spaces pauses
Humanise.PAUSE_NEAR_GOAL_YD = 18    -- (was 30)
Humanise.PRELOOK_CHANCE = 0.35
Humanise.PRELOOK_MAX_S = 0.6
Humanise.LOOK_MIN_DEG = 12
Humanise.LOOK_MAX_DEG = 40
local PAUSE_RATE_MID = (Humanise.RANGES.pause_rate_per_min.lo + Humanise.RANGES.pause_rate_per_min.hi) / 2

local walked, nextAfter, pauseEnd = 0, nil, nil
local baseReset = Humanise._reset
function Humanise._reset()
    baseReset()
    walked, nextAfter, pauseEnd = 0, nil, nil
end

-- Steering: `dt` seconds of a Follow tick with forward held where Allowed passed.
function Humanise:NoteWalking(dt)
    if type(dt) == "number" and dt > 0 then walked = walked + dt end
end

local function anyPause(p)
    return (p.pause_rate_per_min or 0) > 0 and (p.pause_len_s or 0) > 0
end

local function drawGap(rate)
    local g = 60 / rate * (0.4 + 1.2 * Humanise:Next())
    if g < Humanise.PAUSE_GAP_S then g = Humanise.PAUSE_GAP_S end
    return g
end

function Humanise:PauseFor(kind, now)
    local p = Humanise:Profile()
    if p.neutral or not anyPause(p) then return nil end
    if kind ~= "junction" and kind ~= "prelook" then return nil end   -- "areaload": see above
    now = tonumber(now) or 0
    if pauseEnd and now < pauseEnd + Humanise.PAUSE_GAP_S then return nil end
    local len
    if kind == "junction" then
        if not nextAfter then
            -- The first gap is a uniform part of one: the walk is joined part way
            -- through a gap, so a window of walking counts rate x minutes on
            -- average rather than one pause short.
            nextAfter = drawGap(p.pause_rate_per_min) * Humanise:Next()
            if nextAfter < Humanise.PAUSE_GAP_S then nextAfter = Humanise.PAUSE_GAP_S end
            walked = 0   -- the gap counts from here, not from load
            return nil
        end
        if walked < nextAfter then return nil end
        len = p.pause_len_s * (0.6 + 0.8 * Humanise:Next())
        walked, nextAfter = 0, drawGap(p.pause_rate_per_min)
    else
        local chance = Humanise.PRELOOK_CHANCE * p.pause_rate_per_min / PAUSE_RATE_MID
        if chance > 0.8 then chance = 0.8 end
        if Humanise:Next() >= chance then return nil end
        len = p.pause_len_s * (0.15 + 0.15 * Humanise:Next())
        if len > Humanise.PRELOOK_MAX_S then len = Humanise.PRELOOK_MAX_S end
    end
    if len > Humanise.PAUSE_MAX_S then len = Humanise.PAUSE_MAX_S end
    pauseEnd = now + len
    return len
end

-- During a junction pause: a turn of the head (facing) to one side and back,
-- or nil. Chance per pause look_around_rate / pause_rate (so looks come at about
-- the profile's own rate while pauses allow), size LOOK_MIN_DEG .. LOOK_MAX_DEG,
-- signed radians. Steering eases it out and back inside the pause. Never with a
-- target (Targeting): a plain pause still happens, without the look.
function Humanise:LookAround(now)
    local p = Humanise:Profile()
    if p.neutral or not anyPause(p) then return nil end
    if Humanise:Targeting() ~= false then return nil end
    local lr = p.look_around_rate_per_min or 0
    if lr <= 0 then return nil end
    local chance = lr / p.pause_rate_per_min
    if Humanise:Next() >= chance then return nil end
    local deg = Humanise.LOOK_MIN_DEG + Humanise:Next() * (Humanise.LOOK_MAX_DEG - Humanise.LOOK_MIN_DEG)
    if Humanise:Next() < 0.5 then deg = -deg end
    return math.rad(deg)
end

-- Has the player a target? The unlocker native UnitTarget through the engine env
-- (MD/classic_beta/client-api.md: boolean false with none, else the target's
-- object pointer; the host _G answers false for everything on a pointer, so the
-- env is the one asked). false = no target; true = a target; nil = unreadable,
-- which callers treat as a target (no look on a guess).
-- (hoisted, not a closure per call: Targeting and Allowed run on Steering's tick)
local function readUnitTarget()
    local E = AA.EngineHost and AA.EngineHost.ENV
    if E then return E.UnitTarget end
end
function Humanise:Targeting()
    local f
    local okF, ef = pcall(readUnitTarget)
    if okF then f = ef end
    if type(f) ~= "function" then return nil end
    local ok, t = pcall(f, "player")
    if not ok then return nil end
    if AA.Unwrap then
        local okU, u = pcall(AA.Unwrap, t)
        if okU then t = u end
    end
    if t == false or t == 0 then return false end
    if t == nil then return nil end
    return true
end

-- May the character stop here? false + a reason for every excluded state (the
-- spec's "Excluded states" plus the controller's rulings): neutral; a move that
-- is not a plain humanised Follow (not active, opts.noHumanise, an
-- arriveWithin caller -- a gatherer or an interaction); a chase or a FaceMove
-- lease; any recovery (turn, back-off, the stuck ladder, a sidestep, a wall
-- hold, a re-plan, the teleport hold, a yield); the final leg, or the goal 30 yd
-- or less away (so 30 yd of route or less, too); then the game state:
-- a transport (steering's own transportHold and AA.Transport:Active), a vehicle,
-- an arena, swimming, falling, flying, combat, dead or a ghost. A state read
-- that errors is "not allowed" (a nil is a question); an API this client does
-- not have (IsFlying, UnitInVehicle) is a state it cannot be in.
-- px, py: where the character stands (else the waypoint it walks to).
local function readClock() return GetTime() end
local function deadOrGhost() return UnitIsDead("player") or UnitIsGhost("player") end
function Humanise:Allowed(steer, px, py)
    local p = Humanise:Profile()
    if p.neutral then return false, "neutral" end
    if not anyPause(p) then return false, "no pauses in this style" end
    if type(steer) ~= "table" or not steer._active then return false, "not moving" end
    if steer._noHumanise then return false, "noHumanise" end
    if steer._arriveWithin then return false, "arriveWithin" end
    if steer._chase then return false, "chasing" end
    if steer._fm or steer._fmMoving then return false, "facemove" end
    local t = 0
    local okT, tv = pcall(readClock)
    if okT then t = tv end
    local FM = AA.FaceMove
    if FM and FM.Active then
        local ok, lease = pcall(FM.Active, FM, t)
        if not ok or lease then return false, "facemove lease" end
    end
    if steer._recover or steer._backoff or steer._replanning or steer._tp or steer._yielded
       or (steer._stuckAttempts or 0) > 0 or steer._hardStuck
       or (steer._sidestepUntil and t < steer._sidestepUntil)
       or (steer._wallHoldUntil and t < steer._wallHoldUntil) then
        return false, "recovering"
    end
    local pts, i = steer._points, steer._index
    if type(pts) ~= "table" or type(i) ~= "number" or i >= #pts then return false, "final leg" end
    local wp = pts[i]
    if type(px) ~= "number" or type(py) ~= "number" then px, py = wp.x, wp.y end
    local near = Humanise.PAUSE_NEAR_GOAL_YD
    local g = steer._goal or pts[#pts]
    if not (g and g.x and g.y) then return false, "no goal" end
    -- The straight line is enough: the route left (here -> waypoints -> goal) is
    -- never shorter than it, so 30 yd of line or less covers 30 yd of route or less.
    if ((g.x - px) ^ 2 + (g.y - py) ^ 2) ^ 0.5 <= near then return false, "near the goal" end
    if type(steer._transportHold) == "function" then
        local ok, v = pcall(steer._transportHold)
        if not ok or v then return false, "transport" end
    end
    local T = AA.Transport
    if T and T.Active then
        local ok, v = pcall(T.Active, T)
        if not ok or v then return false, "transport" end
    end
    local SB = AA.SafeBool
    if type(SB) ~= "function" then return false, "no state reads" end
    if type(UnitInVehicle) == "function" and SB(true, UnitInVehicle, "player") then return false, "vehicle" end
    local AN = AA.ArenaNav
    if AN and AN.IsAvailable then
        local ok, v = pcall(AN.IsAvailable, AN)
        if not ok or v then return false, "arena" end
    end
    if AA.IsSwimming then
        local ok, v = pcall(AA.IsSwimming)
        if not ok or v then return false, "swimming" end
    end
    if SB(true, IsFalling) then return false, "falling" end
    if type(IsFlying) == "function" and SB(true, IsFlying) then return false, "flying" end
    if SB(true, UnitAffectingCombat, "player") then return false, "combat" end
    if SB(true, deadOrGhost) then
        return false, "dead"
    end
    return true
end

-- === RARE ERRORS: THE OVERSHOOT (Task 9) ===============================
-- Now and then a person flicks the mouse a little too far at the end of a turn
-- and brings it back. Steering asks OvershootDeg(turnDegrees, steer, px, py,
-- now) once per turn of the facing, as the turn lands (Steering:_overshoot); a
-- number is how far (degrees, OVERSHOOT_MIN_DEG .. OVERSHOOT_MAX_DEG) the facing
-- carries PAST the new bearing before the eased turner brings it back.
--
-- How often: error_rate_per_min per minute WALKED (the pause clock's rule:
-- NoteWalking counts only ticks a pause could be allowed). The gap to the next
-- error is 60 / rate x (0.4 .. 1.6) of walking, drawn when the last one fires,
-- never under ERROR_MIN_GAP_S; the first is a uniform part of one (the walk is
-- joined part way through a gap), also never under ERROR_MIN_GAP_S. Never
-- within ERROR_SPACING_S (clock) of the last error, whatever was walked.
--
-- nil, and NOTHING drawn, unless every gate passes: not neutral, a rate over 0,
-- a turn of at least OVERSHOOT_MIN_TURN_DEG, no pause or look-around running,
-- Allowed(steer, px, py) (combat, chase, FaceMove, recovery, transport,
-- swimming, falling, arriveWithin, the final leg, the goal 30 yd or less ...),
-- and a wide, plain corridor: every waypoint from the one behind the character
-- through the next leg's end and on through the look-ahead window
-- (INSIDE_NEAR_YD x look_ahead_scale) has a known edge_dist of at least
-- ERROR_EDGE_MIN_YD and is not flagged (door / narrow / offmesh).
Humanise.OVERSHOOT_MIN_TURN_DEG = 25
Humanise.OVERSHOOT_MIN_DEG = 2
Humanise.OVERSHOOT_MAX_DEG = 8
Humanise.ERROR_MIN_GAP_S = 60       -- walked seconds between two errors, at least
Humanise.ERROR_SPACING_S = 20       -- clock seconds after an error with none
Humanise.ERROR_EDGE_MIN_YD = 1.5

local errWalked, errNext, errLastAt = 0, nil, nil
local resetBeforeErrors = Humanise._reset
function Humanise._reset()
    resetBeforeErrors()
    errWalked, errNext, errLastAt = 0, nil, nil
end

local noteBeforeErrors = Humanise.NoteWalking
function Humanise:NoteWalking(dt)
    noteBeforeErrors(self, dt)
    if type(dt) == "number" and dt > 0 then errWalked = errWalked + dt end
end

-- The corridor round the character is wide and plain (see above).
local function errorRoom(pts, i, px, py, p)
    if type(pts) ~= "table" or type(i) ~= "number" then return false end
    local n = #pts
    if i < 1 or i > n then return false end
    local near = Humanise.INSIDE_NEAR_YD * (tonumber(p.look_ahead_scale) or 1)
    local minE = Humanise.ERROR_EDGE_MIN_YD
    local d = math.sqrt((pts[i].x - px) ^ 2 + (pts[i].y - py) ^ 2)
    for j = math.max(1, i - 1), n do
        local q = pts[j]
        if j > i then
            local a = pts[j - 1]
            d = d + math.sqrt((q.x - a.x) ^ 2 + (q.y - a.y) ^ 2)
            if j > i + 1 and d > near then break end
        end
        if flaggedWp(q) then return false end
        local e = q.edge_dist
        if type(e) ~= "number" or e < minE then return false end
    end
    return true
end

local function errorGap(rate)
    local g = 60 / rate * (0.4 + 1.2 * Humanise:Next())
    if g < Humanise.ERROR_MIN_GAP_S then g = Humanise.ERROR_MIN_GAP_S end
    return g
end

function Humanise:OvershootDeg(turnDegrees, steer, px, py, now)
    local p = Humanise:Profile()
    if p.neutral then return nil end
    local rate = tonumber(p.error_rate_per_min) or 0
    if rate <= 0 then return nil end
    if type(turnDegrees) ~= "number" or turnDegrees < Humanise.OVERSHOOT_MIN_TURN_DEG then return nil end
    if type(steer) ~= "table" or steer._pause then return nil end
    now = tonumber(now) or 0
    if errLastAt and now < errLastAt + Humanise.ERROR_SPACING_S then return nil end
    if Humanise:Allowed(steer, px, py) ~= true then return nil end
    if type(px) ~= "number" or type(py) ~= "number" then return nil end
    if not errorRoom(steer._points, steer._index, px, py, p) then return nil end
    if not errNext then
        errNext = errorGap(rate) * Humanise:Next()
        if errNext < Humanise.ERROR_MIN_GAP_S then errNext = Humanise.ERROR_MIN_GAP_S end
        errWalked = 0           -- the gap counts from here, not from load
        return nil
    end
    if errWalked < errNext then return nil end
    local lo, hi = Humanise.OVERSHOOT_MIN_DEG, Humanise.OVERSHOOT_MAX_DEG
    local deg = lo + (hi - lo) * Humanise:Next()
    errWalked, errNext, errLastAt = 0, errorGap(rate), now
    return deg
end

-- === INTERACTION TIMING ==================================================
--
-- How long a person takes before pressing the next button on an NPC window
-- (accept, turn in, a gossip option, a vendor or trainer action). Heavy-tailed:
-- a log-normal around 1.5 s clamped to 1..3 s, and about 1 time in 20 a longer
-- "reading the text" pause of 4..8 s (only when `reading` is asked for: quest and
-- gossip text). Answers 0 whenever Enabled() is false (retail, or nav.humanise
-- off), so the caller's behaviour is exactly today's there. Pure arithmetic on
-- math.random: it never touches the walking stream above, so adding a draw here
-- cannot change how a character walks. It sleeps nothing; the caller schedules.
--   Humanise:InteractDelay([reading]) -> seconds (0 when disabled)
--   Humanise:LootGap()                -> seconds, 0.3..1.2 (0 when disabled)
local function gauss()
    local u1, u2 = math.random(), math.random()
    if u1 < 1e-9 then u1 = 1e-9 end
    return math.sqrt(-2 * math.log(u1)) * math.cos(TWO_PI_H * u2)
end

function Humanise:InteractDelay(reading)
    if not Humanise:Enabled() then return 0 end
    if reading and math.random() < 0.05 then return 4 + math.random() * 4 end
    local d = math.exp(math.log(1.5) + 0.35 * gauss())
    if d < 1 then d = 1 elseif d > 3 then d = 3 end
    return d
end

function Humanise:LootGap()
    if not Humanise:Enabled() then return 0 end
    return 0.3 + math.random() * 0.9
end

AA.Humanise = Humanise
return Humanise
