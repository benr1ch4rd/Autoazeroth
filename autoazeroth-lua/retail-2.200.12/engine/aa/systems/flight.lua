-- systems/flight.lua
-- Active flight controller for Dragonriding / Dynamic Flight
-- Only active when Nav._flightMode == true
local Host, AA = ...

local Flight = {
    name = "Flight",
    _state = "GROUNDED",
    _destX = 0,
    _destY = 0,
    _destZ = 0,
    _targetAltitude = 0,
    _stateTimer = 0,
    _terrainCheckTimer = 0,
    _fwdMatrixHigh = nil, -- cached forward terrain-matrix result (gather/flythrough/flight-form cruise only, see _forwardTerrainMatrix)
    _obsMatrix = nil, -- latest obstruction OCCUPANCY matrix classification (see _obstacleMatrix)
    _obsMatrixAt = nil, -- GetTime() the above was taken (staleness gate, cfg.OBS_MATRIX_FRESH_SECS)
    _lastCastTime = 0,
    -- Avoidance steering (SET fresh each scan, not accumulated)
    _steerYawOffset = 0,
    _steerPitchOffset = 0,
    -- Landing spot (may differ from dest if dest is indoors/covered)
    _landX = nil,
    _landY = nil,
    _landZ = nil,
    _landingIsOffset = false,
    -- Server-planned landing (from /plan-landing endpoint)
    _serverLandingPending = false,
    _serverLandingData = nil,
    -- Pre-calculated ground path for handoff
    _groundPathReady = false,
    _groundPath = nil,
    -- LIDAR scan data (populated once per approach)
    _lidarData = nil,
    -- Recover Vigor takeoff gate (nav.recover_vigor, default off) -- see
    -- the gate in StartFlight and _updateVigorWait.
    _vigorWaitPending = false,
    _vigorWaitLogTime = 0,
}

-- Flight spell names (with IDs as fallback)
-- If CastSpellByName doesn't work, we can switch to CastSpellByID
local SPELLS = {
    SKYWARD_ASCENT = "Skyward Ascent",      -- 372610
    SURGE_FORWARD  = "Surge Forward",       -- 372608
    WHIRLING_SURGE = "Whirling Surge",      -- 361584
    -- === AERIAL HALT WAS NEVER ONCE CAST =============================
    --
    -- Owner, 2026-08-06: "we run out of flying spells and then we end up not
    -- being able to climb above the wall... are we using aerial halt when we
    -- get literally 1yd above the nodes? this helps us recover spells... this
    -- is the entire problem i believe."
    --
    -- He was right, and the mechanism is worse than "sometimes skipped". All
    -- SEVEN call sites read the toggle as `AA.Config:Get("nav.fly_use_aerial_
    -- halt")` with NO DEFAULT, and Config:Get returns nil when a key is unset
    -- (config.lua:72-82). There is no UI control for the key anywhere, so
    -- nothing has ever written it. nil is falsy, so every one of those seven
    -- guards has been false for the entire life of this file.
    --
    -- CONFIRMED LIVE before changing anything: nav.fly_use_aerial_halt = nil.
    --
    -- Two consequences, and they are exactly the two failures that have taken
    -- up most of today:
    --
    --   * NO BRAKE ON APPROACH. Aerial Halt is the hard stop within
    --     GATHER_HALT_RADIUS. Without it the aircraft skims straight over the
    --     node -- "overshot Lightfused Tranquility Bloom (closest 0yd, now
    --     18yd) - bounced without landing", three times, then deferred.
    --
    --   * NO VIGOR RECOVERY. Aerial Halt refunds vigor, which is the resource
    --     every climb spends. Run out and the aircraft cannot gain height at
    --     all -- which is what leaves it grinding along a wall it is unable to
    --     rise over, and why "fly AROUND" kept being the owner's instinct.
    --
    -- Defaulted to TRUE at all seven sites. The key still turns it off.
    AERIAL_HALT    = "Aerial Halt",         -- 403092
    SECOND_WIND    = "Second Wind",         -- 459214
}
-- Water escape budget. Deliberately longer than TAKEOFF_TIMEOUT: rising from
-- the bottom of a lake is slow, and the old 5s abort is what dumped a swimming
-- druid back onto the ground path to swim in circles.
local WATER_ESCAPE_TIMEOUT = 15

local SPELL_IDS = {
    SKYWARD_ASCENT = 372610,
    SURGE_FORWARD  = 372608,
    WHIRLING_SURGE = 361584,
    AERIAL_HALT    = 403092,
    SECOND_WIND    = 425782,
}

-- Thresholds
-- CAST_THROTTLE read from config each cast (nav.fly_cast_throttle)

-- ============================================================
-- Gather-mode (herb/mining) nose-dive tuning. ONLY consulted when
-- self._gather is true (set by Navigation via StartFlight opts.gather).
-- Normal travel/quest flight never touches these -- cfg.DESCEND_DIST/
-- cfg.DESCEND_RADIUS/pitch caps above are untouched and still drive default flight.
-- ============================================================

-- ============================================================
-- Gather APPROACHING overshoot/zig-zag fix. Root cause: APPROACHING held
-- ~cruise horizontal speed (55-65yd/s) while committing to a late, steep
-- dive once close -- the aircraft's own momentum then carried it PAST the
-- node before it lost enough altitude, so it corrected back and forth
-- ("zig-zag") to re-center. Fix: actively brake horizontal speed down
-- proportionally as landHDist shrinks (instead of coasting on momentum
-- until the last moment) AND ramp the allowed dive steepness progressively
-- across APPROACHING (gentle glide-slope cap at entry -> full steep dive
-- only right at the end) instead of a single fixed cap from the moment
-- APPROACHING starts. ONLY consulted when self._gather (mounted or
-- flight-form) -- default travel/quest APPROACHING is untouched.
-- ============================================================

-- Node "pop" tuning: gather cruise now rides at cfg.GATHER_CRUISE_MARGIN(40) above
-- terrain (same ballpark as normal travel altitude), so most real-node diverts
-- already have plenty of altitude to shed. This still guarantees a minimum
-- altitude above the node itself (in case terrain dipped right before it) so
-- APPROACHING's dive always reads as a decisive nose-dive, never a shallow slide.

-- ============================================================
-- Flythrough (no-land line cruise): gathering plugins flying an optimized
-- line should gather ONLY at real live nodes along the way, not land on every
-- historical/ghost line waypoint. When self._flythrough is set (opts.flythrough,
-- threaded from Navigation), CRUISING uses the SAME gather cruise altitude
-- but NEVER transitions to APPROACHING/DESCENDING -- it fires the arrival
-- callback at a small horizontal radius and keeps flying, staying airborne for
-- the whole line. See CRUISING below for the gating.
-- ============================================================

-- Terrain-adaptive cruise tuning for gather/flythrough routes: "hug the
-- terrain contour, climb only for obstacles" -- but at a real cruise altitude,
-- not a low skim. The gather ROUTE (CRUISING/CLIMBING while self._gather or
-- self._flythrough) rides at terrain + cfg.GATHER_CRUISE_MARGIN continuously; the
-- ONLY descent is the deliberate node dive in APPROACHING/DESCENDING. Only
-- consulted when self._gather or self._flythrough.
-- BOUNDED climb-target guard (fixes the CLIMBING-never-transitions runaway
-- over Eversong-style tall trees/spires): the forward-fan/sphere terrain
-- scan can genuinely hit tall tree/spire collision far above real ground,
-- and as the bot climbs to clear it, MORE tall stuff enters the scan,
-- pushing the target ever higher (900+) -- it can never catch up. The gather
-- target must be bounded to the ground DIRECTLY below the player/path, not
-- an unbounded max() over whatever the scan found.
-- Climb-boost re-cast tuning (gather/flythrough/flight-form CLIMBING): pop
-- another Skyward Ascent charge promptly when the climb is failing, rather
-- than riding a weak passive climb until the stuck-climb watchdog gives up.
-- Airborne anti-wedge watchdog (gather/flythrough/flight-form; covers
-- CRUISING/APPROACHING/DESCENDING -- CLIMBING has its own stuck-climb
-- watchdog above). A wedge = airborne, ~zero speed, AND hDist to dest not
-- shrinking for a sustained window (pancaked nose-up into terrain/a wall,
-- clr~0, spd~0, hDist frozen -- the real "flight hangs forever" bug).
-- HOTFIX: "progressing" USED to be measuredSpeed>=WEDGE_SPEED_MAX OR hDist
-- shrinking -- but a bot grinding vertically against a wall (climbing the
-- wall FACE, not the destination) has real speed (7-9yd/s) while hDist stays
-- frozen, so the speed-OR made it read "progressing" forever and the wedge
-- NEVER triggered (real log: stuck 12+s, clr=1 the whole time, never
-- recovered). Fixed: progress is ONLY "hDist to the destination decreased" --
-- raw/omnidirectional speed is not evidence of progress by itself.

-- Avoidance tuning

-- TraceLine flags

local sin, cos, atan2, abs, max, min, pi = math.sin, math.cos, math.atan2, math.abs, math.max, math.min, math.pi

-- Flight writes facing and pitch every frame. It used to unlock
-- SendMovementHeartbeat right after each write, i.e. a 50 Hz pulse -- one of the
-- loudest machine signatures in the client. Route through the shared sparse
-- sync instead, capped at roughly one sync every 1-2.4 s.
local hbAt, hbNext = -1e9, 1.2
local function _syncMovement()
    local now = (GetTime and GetTime()) or 0
    if (now - hbAt) < hbNext then return end
    hbAt, hbNext = now, 1.0 + math.random() * 1.4
    local S = AA and AA.SyncMovement
    if type(S) == "function" then
        pcall(S, true)
    else
        pcall(function() Host.Unlock(Host.SendMovementHeartbeat) end)
    end
end

-- ============================================================
-- AA.Flight.config -- centralized tuning constants. Permanent fix for
-- the PUC-Lua 5.1 60-upvalue-per-function cap (memory
-- `puc-lua51-upvalue-limit`) AND the backing store for the Flight config
-- API below (docs/flight-config-api-spec.md). Every constant that used
-- to be its own `local NAME = value` module upvalue now lives in ONE
-- table (`cfg`), so any function needs a single upvalue (`cfg`) instead
-- of dozens.
--
-- DEFAULT_CONFIG is the hardcoded source of truth -- every value below is
-- EXACTLY today's live value (this refactor changes NO tuning, only where
-- it lives), except the 5 new fields at the end (TRAVEL_MAX_DIVE_PITCH/
-- MAX_CLIMB_PITCH promoted from inline literals, USE_SECOND_WIND/
-- LATERAL_AVOID_ENABLED/TURN_RATE are new, default-preserving toggles).
-- ============================================================
local DEFAULT_CONFIG = {
    APPROACH_DIST = 50, -- dead -- not referenced, kept centralized
    DESCEND_DIST = 100, -- non-gather hDist -> APPROACHING
    DESCEND_RADIUS = 15, -- non-gather hDist -> DESCENDING
    LANDING_OFFSET = 25, -- indoor-dest landing search radius
    LANDING_SEARCH_RAYS = 12, -- rays for offset-landing search
    MIN_CLEARANCE = 40, -- SetMinClearance -- minimum yards above terrain
    ALTITUDE_BUFFER = 20, -- TAKEOFF target buffer
    TAKEOFF_TIMEOUT = 5, -- TAKEOFF abort
    TERRAIN_CHECK_INTERVAL = 0.2, -- obstacle-scan throttle
    TERRAIN_LOOKAHEAD_DIST = 150, -- how far ahead to scan for terrain rises
    TERRAIN_LOOKAHEAD_STEPS = 5, -- number of sample points ahead
    MAX_LAND_Z_DIFF = 15, -- max vertical distance landing spot vs dest terrain
    WHIRLING_SURGE_MIN_DIST = 150, -- Whirling Surge vs Surge Forward
    TAKEOFF_JUMP_RETAP_INTERVAL = 0.35, -- ghost/flight-form ground takeoff retap cadence
    GATHER_DESCEND_DIST = 45, -- gather hDist -> APPROACHING
    GATHER_DESCEND_RADIUS = 8, -- gather hDist -> DESCENDING
    GATHER_MAX_DIVE_PITCH = -1.45, -- SetMaxDive -- steepest gather dive
    GATHER_PITCH_LERP_FAR = 0.30, -- dive-pitch lerp far (>40yd)
    GATHER_PITCH_LERP_NEAR = 0.45, -- dive-pitch lerp near (<=40yd)
    GATHER_FLARE_ALT = 6, -- SetFlareAltitude -- flare height above node
    GATHER_FLARE_PITCH = -0.25, -- SetFlarePitch -- max downward pitch once flaring
    GATHER_LAND_HDIST_TOL = 6, -- SetLandingTolerance
    GATHER_HALT_RADIUS = 5, -- gather: only fire the Aerial Halt hard-brake within this horizontal distance of the node (owner: "use it within 5yd") -- the APPROACHING speed ramp handles the gradual slowdown before this
    GATHER_HALT_MAX_DIVE_PITCH = -0.6, -- rad: skip the gather Aerial Halt brake when the CURRENT dive pitch is steeper (more negative) than this -- a steep nose-dive lands straight on the node on its own and a brake there only kills the descent (produces an unwanted hover); Aerial Halt is only for a shallow "skim" approach that would otherwise overshoot. Matches WEDGE_DIVE_PITCH_SUPPRESS below (-0.6), which already defines "intentional steep dive" for this same file -- reusing it keeps one steep-dive threshold instead of two disagreeing ones. Real telemetry showed the GATHER_OVERHEAD spam firing at pitch -0.6..-1.07 rad; this threshold excludes that whole range (curPitch > -0.6 is false at -0.6 itself).
    -- DESCENDING overshoot guard (see the DESCENDING state below): a
    -- committed node dive can hand off to DESCENDING already close
    -- horizontally (GATHER_DESCEND_RADIUS) while STILL carrying real glide
    -- speed and/or a lot of altitude above the node -- real telemetry
    -- showed the aircraft flying 50-100yd PAST the node before circling
    -- back. GATHER_OVERSHOOT_DIVE_PITCH is a steeper-than-normal (near-
    -- vertical) dive pitch used ONLY in that close-but-still-high overshoot
    -- window, so the horizontal velocity component (~v*cos(pitch)) collapses
    -- toward zero instead of continuing to carry the aircraft forward.
    -- GATHER_DESCEND_BRAKE_SPEED_MAX is currently UNUSED by the DESCENDING
    -- Aerial Halt cast (2026-07-15: switched back to a single one-shot burst
    -- gated on GATHER_HALT_RADIUS since Aerial Halt has a ~10s cooldown and
    -- re-casting on hSpeed every tick just failed on cooldown). Left defined
    -- in case a future re-cast strategy needs it.
    GATHER_OVERSHOOT_DIVE_PITCH = -1.55, -- rad (~-88.8deg); near-vertical DESCENDING pitch while close horizontally but still above flare altitude
    GATHER_DESCEND_BRAKE_SPEED_MAX = 8, -- yd/s; unused (see comment above) -- was: DESCENDING re-cast gate
    GATHER_VERTICAL_DROP_RADIUS = 3, -- gather: within this horizontal (X/Y) distance of the node, aim STRAIGHT DOWN (override the flare) so we drop onto the node instead of skimming past it. Owner: "if 1-3yd from node X/Y, aim down to land."
    GATHER_APPROACH_MAX_SPEED = 55, -- SetApproachSpeed
    GATHER_APPROACH_MIN_HDIST = 6, -- ramped speed->0 hDist
    -- Surge Forward is a big dragonriding BOOST, not a throttle. Below this
    -- horizontal distance it is actively harmful on a gather approach: the
    -- boost carries the character well past a node it has to stop within
    -- GATHER_DESCEND_RADIUS (8yd) of, so it overshoots, turns back, overshoots
    -- again -- observed live 2026-08-04 as the character circling a node with
    -- hDist GROWING 69 -> 81 while casting Surge Forward every 300ms (the cast
    -- throttle), which from outside looks like "looking left and right".
    --
    -- The old gate was a bare `landHDist > 50` -- only FIVE yards outside
    -- GATHER_DESCEND_DIST (45), i.e. it surged right up to the moment it began
    -- approaching. This keeps the boost for genuine distance and leaves the
    -- final approach to the ramped speed target.
    GATHER_SURGE_MIN_HDIST = 150, -- yd; no Surge Forward inside this on a gather approach
    GATHER_APPROACH_BRAKE_OVER = 8, -- over-target before Aerial Halt brakes
    GATHER_APPROACH_ENTRY_PITCH_CAP = -0.5, -- glide-slope cap at APPROACHING entry
    GATHER_APPROACH_DEADZONE = 4, -- anti-hunt horizontal deadzone
    GATHER_POP_DIST = 70, -- hDist to pop above node
    GATHER_POP_ALT = 30, -- min alt above node for pop
    FLYTHROUGH_ARRIVE_DIST = 10, -- hDist counted as flythrough arrival
    GATHER_CRUISE_MARGIN = 40, -- SetCruiseAltitude
    GATHER_MAX_POP = 50, -- capped extra clearance for obstacle ahead
    GATHER_MAX_CRUISE_EXTRA = 80, -- hard ceiling above ground-below for gather cruise
    -- Forward terrain MATRIX scan (gather/flythrough/flight-form cruise
    -- ONLY, see _forwardTerrainMatrix/_gatherForwardClearAlt): distances
    -- ahead (yd, along the flight heading) and lateral offsets (yd, +/-
    -- across the heading) sampled to find a BROAD wall rising ahead in
    -- time to climb over it in advance, instead of reacting only once
    -- already grinding against its base (the reported "wedge-sidestep for
    -- a full minute" bug -- see the module notes above the state machine).
    -- FORWARD_SCAN_DISTS caps out around what cruise speed covers in ~2s.
    FORWARD_SCAN_DISTS = { 20, 40, 60, 90, 120 }, -- yd ahead, sampled each throttled tick
    -- Widened 2026-08-01: +/-20yd meant the corridor sampled for altitude was
    -- only 40yd across, so a wall wider than that was judged on its middle
    -- alone. This is the ALTITUDE half only (it still collapses to a single
    -- max-height scalar by design -- "how high must I fly" IS a scalar); the
    -- SHAPE question is answered by _obstacleMatrix instead.
    -- The widening is DISTANCE-GATED, not rectangular: terrain 55yd off the
    -- centerline 20yd ahead is not on the flight path and buying it costs a
    -- 500yd down-trace (measured 0.053ms each) on every throttled tick
    -- forever. Wide offsets only sample at FORWARD_SCAN_WIDE_MIN_DIST and
    -- beyond, where a broad wall genuinely needs advance altitude.
    -- 3 near offsets x 5 dists + 2 wide offsets x 3 far dists = 21 probes
    -- (~1.12ms), up from 15 (~0.80ms).
    FORWARD_SCAN_LATERAL = { 0, -20, 20 }, -- yd either side of centerline, every distance
    FORWARD_SCAN_LATERAL_WIDE = { -55, 55 }, -- yd, sampled only at/after FORWARD_SCAN_WIDE_MIN_DIST
    FORWARD_SCAN_WIDE_MIN_DIST = 60, -- yd ahead before the wide offsets are worth their rays
    FORWARD_CLEAR_MARGIN = 40, -- yd of clearance demanded above the highest forward-matrix hit
    FORWARD_CLEAR_MAX_EXTRA = 200, -- hard ceiling above ground-below for the forward-matrix climb (bigger than GATHER_MAX_CRUISE_EXTRA -- this is the whole point: climb OVER a real wall the under-character margin can't see)
    CLIMB_STUCK_SECS = 3.5, -- CLIMBING watchdog seconds with no altitude progress
    CLIMB_PROGRESS_MIN = 2, -- yards counted as climb progress
    CLIMB_STUCK_CRUISE_ALT_MAX = 25, -- yd below target still ok for stuck->CRUISING
    CLIMB_STUCK_BLOCKED_CLR_MAX = 15, -- clr below this counts as genuinely blocked
    CLIMB_STUCK_MAX_EXTENSIONS = 2, -- cap on keep-climbing extensions
    CLIMB_BOOST_THROTTLE = 0.6, -- min seconds between boost re-casts
    CLIMB_BOOST_RATE_MIN = 5, -- yd/s climb rate below this counts as too slow
    CLIMB_BOOST_ALT_MIN = 15, -- only boost slow-climb this far below target
    CLIMB_BOOST_RATE_WINDOW = 0.3, -- climb-rate sampling window
    WEDGE_HDIST_PROGRESS_MIN = 1, -- yd hDist shrink counted as real progress
    WEDGE_WINDOW_SECS = 1.2, -- seconds of no progress before first recovery attempt
    WEDGE_WINDOW_SECS_TIGHT = 0.7, -- shortened window when clr is tiny
    WEDGE_CLR_TIGHT = 5, -- yd clearance counted as tight
    WEDGE_RETRY_WINDOW_SECS = 0.9, -- seconds between subsequent recovery attempts
    WEDGE_MAX_ATTEMPTS = 2, -- recovery attempts before aborting the leg
    WALL_PIN_BACK_MAX_SECS = 3.0, -- reverse for at most this long before judging the back-out failed (it used to stop the instant reversing produced speed, which is to say immediately)
    WALL_PIN_MAX_CYCLES = 3, -- failed back-outs before the leg is abandoned for a re-plan
    WEDGE_ESCAPE_SECS = 1.0, -- seconds of DIRECT reversal control per recovery attempt (see _wedgeEscapeTick)
    WEDGE_FWD_PROBE_DIST = 30, -- yd forward TraceLine probe distance for the real-obstruction gate/early-exit
    WEDGE_CLIMB_ALT_SUPPRESS = 20, -- yd altRemaining above which the wedge check is suppressed (actively climbing)
    WEDGE_DIVE_PITCH_SUPPRESS = -0.6, -- rad pitch <= this suppresses APPROACHING/DESCENDING wedge checks (intentional steep dive)
    WEDGE_GRACE_SECS = 1.2, -- seconds wedge check is suppressed after a fresh avoid commitment or an escape ends
    WEDGE_ESCAPE_LATERAL_ANGLE = 2.0, -- rad off the ideal heading for the escape side-step (lateral, not a 180 reversal)
    WEDGE_ESCAPE_MIN_SECS = 0.3, -- minimum hold before an escape is allowed to early-exit on cleared path
    -- Dive/climb stall override (see the wedge watchdog below, extends the
    -- existing Voidstorm-pit suppressClimb stall-fix to suppressDive too): a
    -- genuinely WEDGED aircraft can still read a steep dive/climb pitch --
    -- its own per-tick controller keeps commanding one since the node/
    -- target is still "there", just physically unreachable -- which
    -- satisfied suppressDive FOREVER and froze the whole wedge watchdog for
    -- 75+ real seconds in one real log (GATHER_OVERHEAD z/tgt/hDist pinned
    -- identical every tick, clr=0, spd=0, no recovery: the suppression only
    -- ever tracked altitude progress for the CLIMB case, never checked
    -- whether a "dive" was actually making any real progress at all).
    -- GATHER_STUCK_SECS bounds how long that suppression is honored without
    -- ANY real altitude movement before the normal obstruction/progress
    -- judgment below is allowed to run and force a recovery attempt.
    GATHER_STUCK_SECS = 3.0, -- seconds without real altitude movement before a suppressed dive/climb is re-judged for a wedge
    -- Grounded-in-GATHER_OVERHEAD handoff. See the block at the top of that
    -- state: landing short leaves an airborne state with no exit, because
    -- every branch there assumes altitude to spend.
    GATHER_GROUNDED_HANDOFF_YD = 40,   -- only hand off a genuine landing gap, not a long transit that clipped terrain
    GATHER_GROUNDED_HANDOFF_SECS = 1.0, -- settle time, so a slow hover mid-descent is not read as a landing
    -- Gather-dive wedge recovery (see _wedgeEscapeTick): the generic escape
    -- (a wide ~114deg lateral reversal + Surge Forward every tick + a
    -- Skyward Ascent launch) is fine for open-sky cruising, but on a
    -- committed node dive it FLINGS the aircraft 100+yd off the node (real
    -- log: hDist 8->16->47->109yd after one Ascent+Surge combo) -- exactly
    -- the overshoot-then-circle-back behavior reported. Gather dives use a
    -- much smaller sidestep angle and no forward-velocity casts at all --
    -- see the self._gather branch in _wedgeEscapeTick.
    GATHER_WEDGE_ESCAPE_ANGLE = 0.35, -- rad (~20deg) off the ideal (node-facing) heading -- gentle sidestep, not a reversal
    -- Node-on-a-slope arrival gate (GATHER_OVERHEAD committed dive only, see
    -- the closeToNode notes there and in the wedgeScope exclusion above):
    -- when landHDist AND altAbove both drop below this, a low clearance
    -- reading means we've essentially reached the node's own ground/slope,
    -- NOT a wall to route around. Real log (Eversong): clr dropped 18->1 at
    -- hDist=12 -> the generic obstacle-avoidance climb-and-accelerate
    -- reaction flattened the dive pitch to ~0 and shot the aircraft forward
    -- OVER the node (hDist 12->36->65->84yd), which then tripped the wedge
    -- watchdog into a circle-back. Below this radius, that reaction is
    -- suppressed entirely (kill speed, hold the steep dive pitch, settle
    -- straight down) and the wedge watchdog is excluded outright (mirrors
    -- the existing DESCENDING touchdown exclusion just above).
    GATHER_DIVE_ARRIVAL_HDIST = 30, -- yd
    GATHER_SKIM_MARGIN = 12, -- legacy/unused -- kept centralized
    GATHER_SKIM_FLOOR = 8, -- absolute min clearance above terrain below
    GATHER_SCAN_RADII = { 20, 40 }, -- tighter 360deg safety sweep for short hops
    -- Ceiling clearance (gather/flythrough cruise altitude only, see
    -- _ceilingAbove/_gatherCeilingClamp): a low roof/ledge/overhang above
    -- the normal terrain+GATHER_CRUISE_MARGIN target rams the bot into it.
    -- CEILING_PROBE_DIST bounds the straight-up ray (comfortably beyond
    -- GATHER_CRUISE_MARGIN so a roof just above normal cruise is still
    -- seen); CEILING_MIN_BUFFER is the "comfortably clear" threshold -- a
    -- ceiling closer than this to the normal target triggers the
    -- terrain/ceiling MIDPOINT retarget instead (user: "sit slap bang in
    -- the middle of the terrain and whatever is above us").
    CEILING_PROBE_DIST = 100, -- yd, max upward ray checked for a ceiling
    CEILING_MIN_BUFFER = 15, -- yd, ceiling within this of the normal target triggers the midpoint clamp
    SCAN_RANGE = 50, -- _scanObstacles ray range
    MAX_YAW_OFFSET = 0.6, -- max lateral steering deviation
    MAX_PITCH_OFFSET = 0.5, -- max vertical steering deviation
    AVOID_LERP = 0.3, -- how fast we blend toward new avoidance
    AVOID_RETURN = 0.15, -- how fast we return to ideal when clear
    TRACE_FLAGS = 0x111, -- full collision (obstacles, buildings, terrain)
    TRACE_TERRAIN_ONLY = 0x1, -- terrain only (ignores buildings/roofs)
    ASCENT_RESERVE = 1, -- SetVigorReserve
    -- Real dragonriding charge model (user-confirmed, replaces earlier guessed
    -- values): Surge Forward and Skyward Ascent both have 6 charges / 6s
    -- recharge PER charge (cheap/plentiful); Second Wind has 3 charges / 180s
    -- (3min) PER charge (restores ~1 Ascent + 1 Surge per use, see
    -- _castSecondWind); Whirling Surge has 1 charge / 30s (a long fast hop,
    -- NOT free-spam - it used to be cast via bare _cast with no tracking at
    -- all). Aerial Halt has no charge concept (brake/stop, gated by cast
    -- throttle only).
    CHARGE_MAX = {
        [SPELLS.SURGE_FORWARD] = 6,
        [SPELLS.SKYWARD_ASCENT] = 6,
        [SPELLS.SECOND_WIND] = 3,
        [SPELLS.WHIRLING_SURGE] = 1,
    }, -- nested table inside cfg
    CHARGE_RECHARGE_TIME = {
        [SPELLS.SURGE_FORWARD] = 6,
        [SPELLS.SKYWARD_ASCENT] = 6,
        [SPELLS.SECOND_WIND] = 180,
        [SPELLS.WHIRLING_SURGE] = 30,
    }, -- seconds per charge regen, PER SPELL (was one global 30s for all)
    SURGE_LOW_THRESHOLD = 1, -- tracked Surge charges <= this counts as "low" for _maybeSecondWind
    MAX_LAYERS = 5, -- _getAllSurfaces max layers
    LIDAR_H_STEPS = 24, -- every 15deg horizontal
    LIDAR_V_STEPS = 12, -- -80 to +80deg vertical
    LIDAR_RANGE = 80, -- yards per ray
    LIDAR_MAX_PIERCE = 2, -- max surfaces per ray
    LIDAR_CEILING_COVERAGE_MIN = 0.5, -- fraction of horizontal buckets required for hasCeiling
    SCAN_DIRECTIONS = 8, -- evenly spaced around 360 degrees
    SCAN_RADII = { 60, 150 }, -- near and far ring
    SCAN_FAN_SPREAD = pi * 0.6, -- 108deg total fan width
    SCAN_FAN_RAYS = 7, -- rays across the fan per distance step
    LATERAL_AVOID_ANGLE = 1.1, -- ~63deg off facing to probe left/right
    LATERAL_AVOID_DISTS = { 25, 55 }, -- yd probe distances on each side
    LATERAL_AVOID_TRIGGER_ALT = 18, -- yd obstacle climb requirement before avoidance engages
    LATERAL_AVOID_MARGIN = 10, -- yd score margin for side selection/hysteresis
    LATERAL_AVOID_YAW = 0.55, -- rad steer-toward-clear-side strength
    LATERAL_AVOID_COMMIT_SECS = 3.0, -- seconds a side commitment is hysteresis-protected
    CRUISE_BUFFER = 25, -- SetTravelCruiseBuffer
    ALT_LERP_UP = 0.15, -- how fast target alt rises
    ALT_LERP_DOWN = 0.04, -- how fast target alt drops
    DEST_BLEND_DIST = 300, -- yd from dest CRUISING blends to dest alt (non-gather)
    TRAVEL_MAX_CRUISE_ABOVE_DEST = 120, -- yd; HARD CAP on non-gather CLIMBING/CRUISING
        -- target altitude above self._destZ. Regression fix (Voidstorm/floating-
        -- island void zones): _scanTerrainAhead's non-gather aggregate counts a
        -- "no real hit" TraceLine fallback (scanTop - 100, i.e. ABOVE the player,
        -- see _getTerrainBelowChecked) toward nearbyHigh/lookaheadHigh, and
        -- scanTop tracks the player's OWN altitude (pz + 200) -- so over a void
        -- with nothing below, the fallback rises right along with the player
        -- every tick and wantAlt chases its own tail into an unbounded climb
        -- (real log: tgt 61->151->256->360->446->516->565->617, never arriving).
        -- self._destZ is always a known-good real-world reference, so the
        -- travel cruise/climb target is capped at destZ + this margin; a leg
        -- that genuinely can't reach even that (real obstruction) falls through
        -- to the existing stuck-climb/wedge abort instead of climbing forever.
    TRAVEL_MAX_DIVE_PITCH = -1.3, -- SetTravelMaxDive (was inline literal)
    MAX_CLIMB_PITCH = 0.7, -- SetMaxClimb (was inline literal)
    CLIMB_OVER_MAX_YD = 25, -- SetClimbOverMax -- climb-vs-around cost model: obstacles
        -- taller than this (estimated ascent needed to clear a forward collision
        -- hit, see _estimateClimbNeeded) are steered AROUND instead of climbed
        -- over, when a side reads clear/clearer. <=this yd behaves exactly as
        -- before (default-preserving climb-over).
    -- ---------------------------------------------------------------
    -- Obstruction OCCUPANCY MATRIX (see _obstacleMatrix). The old forward
    -- scan (_forwardTerrainMatrix) fires a grid and returns ONE scalar --
    -- the max terrain height -- so a thin pillar with clear air either side
    -- and a broad mountain wall produce an IDENTICAL number and the cruise
    -- logic cannot tell them apart. That is what pinned the character in
    -- Eversong on 2026-08-01 (z=301 tgt=311, clr=0 fwdClr=0, hDist frozen at
    -- 194, "sidestepping, attempt 1/2" forever): it tried to sidestep past
    -- something with no side to sidestep to.
    --
    -- This matrix keeps PER-CELL occupancy around the forward traceline
    -- intercept -- lateral OBS_MATRIX_LAT yd either side, vertical
    -- OBS_MATRIX_VERT_UP above / OBS_MATRIX_VERT_DOWN below -- so the shape
    -- survives and the manoeuvre can be classified and costed.
    --
    -- RESOLUTION / RAY BUDGET (deliberate, see _obstacleMatrix's header):
    -- a uniform 200x200 grid at 10yd spacing is 441 TraceLines, ~30x the
    -- existing 15-ray scan, and would stutter the frame. The ladders below
    -- are BOUNDARY-SEEKING instead of uniform: occupancy along each axis is
    -- effectively monotone (once clear at offset X it stays clear beyond),
    -- so walking outward and stopping at the first clear cell finds the same
    -- three answers -- left-clear offset, right-clear offset, top-clear
    -- offset -- in a worst case of 21 rays. Rungs are spaced fine near the
    -- decision boundary (CLIMB_OVER_MAX_YD = 25, where over-vs-around
    -- flips) and coarse far from it, because far-out precision changes no
    -- decision.
    OBS_MATRIX_RANGE = 150, -- yd, forward traceline that locates the intercept
    OBS_MATRIX_DEPTH = 40, -- yd a probe must reach PAST the intercept to count as clear (obstacles have depth)
    OBS_MATRIX_LAT = { 25, 60, 100 }, -- yd lateral rungs, walked outward until clear
    OBS_MATRIX_VERT_UP = { 12, 25, 50, 100 }, -- yd rungs above the sightline; fine around CLIMB_OVER_MAX_YD
    OBS_MATRIX_VERT_DOWN = { 25, 60 }, -- yd rungs below, CLAMPED to the terrain surface (never scan underground)
    OBS_MATRIX_FLOOR_MARGIN = 10, -- yd above the intercept's terrain surface a down-rung must stay to be worth a ray
    OBS_MATRIX_CONFIRM_LAT = 25, -- yd either side of a clear TOP that must also be clear (a top too narrow to cross is not a top)
    OBS_MATRIX_CONFIRM_VERT = 15, -- yd above/below a clear SIDE that must also be clear (not a lucky ray through a doorway)
    OBS_MATRIX_THIN_YD = 60, -- lateral clearance at or under this classifies the obstruction as THIN (pillar/tree/spire)
    OBS_MATRIX_CLIMB_MAX_YD = 120, -- absolute reachability limit for "is there a clear top at all"; NOT the
        -- over-vs-around preference boundary (that stays CLIMB_OVER_MAX_YD).
        -- Below CLIMB_OVER_MAX_YD, over always wins -- byte-identical to
        -- before. Between the two, over is chosen only when NO side is clear
        -- (around is infinitely expensive). Above it, there is no top in
        -- range and the answer is re-plan.
    OBS_MATRIX_REPLAN_COST = 400, -- yd-equivalent cost of aborting the leg; deliberately larger than any
        -- finite over/around cost so re-plan is strictly the last resort.
    OBS_MATRIX_FRESH_SECS = 2.0, -- a "blocked" verdict older than this no longer authorises the wedge abort
    -- ---------------------------------------------------------------
    -- Reactive steep climb (gather/flythrough/flight-form CLIMBING only):
    -- when a genuine forward obstacle is closing in (not the go-around --
    -- self._climbOverSuppressed always wins, see CLIMBING), ramp climbPitch
    -- up from the normal altRemaining-tier value toward CLIMB_REACTIVE_MAX_PITCH
    -- (~80deg) proportional to proximity within CLIMB_REACTIVE_TRIGGER_DIST.
    CLIMB_REACTIVE_MAX_PITCH = math.rad(80), -- rad, steep climb ceiling (vs MAX_CLIMB_PITCH's 40deg normal cap)
    CLIMB_REACTIVE_TRIGGER_DIST = 40, -- yd, forward probe distance that arms the reactive steep climb
    -- CRUISING wall-climb escalation (gather/flythrough/flight-form only,
    -- see the escalation block in CRUISING below): the forward MATRIX scan
    -- (_forwardTerrainMatrix/_gatherForwardClearAlt) only ever RAISES
    -- self._targetAltitude to clear a wall ahead -- it never makes CRUISING
    -- actually reach it, and CRUISING's own pure-pursuit pitch is capped at
    -- a shallow +-0.5rad (~28deg), far too weak to climb a real wall (real
    -- log: tgt=570 z=370, altRemaining=200, clr=1, spd=4-13, "Possible
    -- wedge - sidestepping" on repeat for a full minute, never gaining
    -- altitude). WALL_CLIMB_TRIGGER_YD gates how big the matrix-raised
    -- deficit must be, close to a real obstacle, before CRUISING escalates
    -- back into CLIMBING (which already drives MAX_CLIMB_PITCH/
    -- CLIMB_REACTIVE_MAX_PITCH's steep ascent, plus the Whirling Surge
    -- burst added there) instead of grinding forward on CRUISING's shallow
    -- pitch. WALL_CLIMB_ESCALATE_SUPPRESS_SECS is a short grace period
    -- after CLIMBING's own stuck-climb watchdog gives up on the SAME wall
    -- (forces a low-altitude CRUISING) so this can't immediately re-enter
    -- the exact climb CLIMBING just decided was unreachable this tick --
    -- lateral avoidance/the next scan gets a moment to try a different way
    -- around first.
    WALL_CLIMB_TRIGGER_YD = 25, -- yd altRemaining above which a close wall escalates CRUISING -> CLIMBING
    WALL_CLIMB_ESCALATE_SUPPRESS_SECS = 4, -- seconds escalation is suppressed after a forced stuck-climb give-up
    USE_SECOND_WIND = true, -- SetUseSecondWind
    LATERAL_AVOID_ENABLED = true, -- SetLateralAvoid
    TURN_RATE = math.rad(180), -- SetTurnRate, rad/s internal, deg/s public API
    -- Ceiling-egress tuning (gather/flythrough/flight-form takeoff under a
    -- roof/overhang only -- default mounted dragonriding takeoff is untouched,
    -- see the ceiling check in StartFlight). Bounded "walk to nearest open
    -- sky, then resume the real destination" instead of the old unbounded
    -- walk-toward-dest-and-hope that could end up orbiting a far point.
    CEILING_EGRESS_SEARCH_DIST = 60, -- yd, max radius searched for a nearby open-sky candidate
    CEILING_EGRESS_SEARCH_STEP = 15, -- yd, ring spacing for the egress search
    CEILING_EGRESS_DIRECTIONS = 8, -- angles sampled per ring (toward-dest direction first)
    CEILING_EGRESS_TIMEOUT = 20, -- seconds walking out before aborting the leg
    CEILING_EGRESS_MAX_WALK = 100, -- yd strayed from the ceiling-detection point before aborting (anti-orbit bound)
    CEILING_EGRESS_POLL = 0.5, -- seconds between live open-sky re-checks while walking out
    GATHER_NODE_DIVE_ALT_MARGIN = 10, -- yd; node-dive CLIMBING skip when targetAltitude <= current alt + this
    -- ============================================================
    -- NODE DIRECT HOMING DIVE (replaces the old fly-to-overhead-first
    -- approach for gather node legs -- see the GATHER_OVERHEAD state and
    -- the StartFlight node-commit lock below). A committed node dive
    -- (self._nodeCommitted, not self._flythrough) aims directly at the
    -- node's real 3D point every tick -- facing + dive pitch both re-aimed
    -- at the node every tick, horizontal AND vertical distance closing
    -- together on the same line -- instead of requiring horizontal
    -- overhead alignment first (that old requirement, combined with a
    -- low-altitude-only early exit, is exactly what produced the reported
    -- circling: the aircraft flew to line up above the node before ever
    -- descending, and a premature low-altitude handoff while still far
    -- out horizontally dumped residual momentum into DESCENDING's own
    -- re-aim, orbiting around the node instead of landing on it). Only
    -- the FINAL few yards of flare/touchdown are handed off to the
    -- existing, unmodified DESCENDING state (GATHER_DESCEND_RADIUS, not a
    -- low-altitude check), reusing already-tuned flare/touchdown code as
    -- is. The non-committed fallback (defensive only, see GATHER_OVERHEAD)
    -- keeps the original fly-to-overhead hold behavior byte-for-byte.
    -- ============================================================
    GATHER_OVERHEAD_TOL = 6, -- yd; non-committed fallback horizontal-alignment tolerance (defensive path only, see GATHER_OVERHEAD)
    GATHER_OVERHEAD_ALT_MARGIN = 25, -- yd; non-committed fallback minimum altitude held above the node (defensive path only)
    -- Approach-flavor RNG (self._approachSnap, rolled once per node commit
    -- in StartFlight): both branches are direct homing dives, never a
    -- circle either way -- this only varies the feel. SNAP faces the node
    -- instantly (bypasses the smooth facing slew) and dives at the full
    -- steep cap (GATHER_MAX_DIVE_PITCH); SMOOTH turns via the normal slew
    -- and dives at this slightly gentler cap instead.
    GATHER_SMOOTH_DIVE_PITCH_CAP = -1.15, -- rad; SMOOTH-roll dive pitch floor (gentler than GATHER_MAX_DIVE_PITCH's -1.45)
    -- Voidstorm-pit CRUISING stall fix (deep negative-Z zones): a climb
    -- toward a target altitude that is never actually gaining height
    -- (pinned against a wall/ceiling) must not stay wedge-suppressed
    -- forever just because altRemaining still looks big -- see the wedge
    -- suppression-window comment below.
    WEDGE_CLIMB_STALL_SECS = 2.5, -- seconds without real altitude gain before dropping the "still climbing" wedge suppression
    MAX_CLIMB_DELTA_YD = 100, -- yd; CLIMBING treats a still-huge, genuinely-blocked altitude deficit as unclimbable and aborts instead of forcing a doomed low CRUISING
}

Flight.config = {}
for k, v in pairs(DEFAULT_CONFIG) do
    if type(v) == "table" then
        local copy = {}
        for kk, vv in pairs(v) do copy[kk] = vv end
        Flight.config[k] = copy
    else
        Flight.config[k] = v
    end
end
local cfg = Flight.config

-- Persist/hydrate the user-facing subset under the "flight.*" namespace
-- (mirrors navigation.lua's RegisterDefaults pattern). Registered defaults
-- are derived from DEFAULT_CONFIG itself (math.deg on the true radian
-- constant) rather than a hand-rounded "nice" degree number, so a FRESH
-- install's hydration round-trips back to the exact original radian value
-- (deg->rad floating-point noise is ~1e-15, not a real behavior change) --
-- required for byte-identical default behavior.
if AA.Config and AA.Config.RegisterDefaults then
    AA.Config:RegisterDefaults("flight", {
        max_dive_deg = math.deg(-DEFAULT_CONFIG.GATHER_MAX_DIVE_PITCH),
        travel_max_dive_deg = math.deg(-DEFAULT_CONFIG.TRAVEL_MAX_DIVE_PITCH),
        max_climb_deg = math.deg(DEFAULT_CONFIG.MAX_CLIMB_PITCH),
        cruise_altitude_yd = DEFAULT_CONFIG.GATHER_CRUISE_MARGIN,
        travel_cruise_buffer_yd = DEFAULT_CONFIG.CRUISE_BUFFER,
        min_clearance_yd = DEFAULT_CONFIG.MIN_CLEARANCE,
        vigor_reserve = DEFAULT_CONFIG.ASCENT_RESERVE,
        use_second_wind = DEFAULT_CONFIG.USE_SECOND_WIND,
        approach_speed_yd_s = DEFAULT_CONFIG.GATHER_APPROACH_MAX_SPEED,
        flare_altitude_yd = DEFAULT_CONFIG.GATHER_FLARE_ALT,
        flare_pitch_deg = math.deg(-DEFAULT_CONFIG.GATHER_FLARE_PITCH),
        landing_tolerance_yd = DEFAULT_CONFIG.GATHER_LAND_HDIST_TOL,
        lateral_avoid = DEFAULT_CONFIG.LATERAL_AVOID_ENABLED,
        turn_rate_deg_s = math.deg(DEFAULT_CONFIG.TURN_RATE),
        climb_over_max_yd = DEFAULT_CONFIG.CLIMB_OVER_MAX_YD,
    })
end

-- Angles hydrate as a POSITIVE degree magnitude from AA.Config; `negate`
-- applies the internal dive-pitch sign convention (0=level,+up,-down).
local function _hydrateDeg(key, cfgField, negate)
    local ok, v = pcall(AA.Config.Get, AA.Config, "flight." .. key)
    if not ok or type(v) ~= "number" then return end
    local rad = math.rad(v)
    cfg[cfgField] = negate and -rad or rad
end
local function _hydrateYd(key, cfgField)
    local ok, v = pcall(AA.Config.Get, AA.Config, "flight." .. key)
    if ok and type(v) == "number" then cfg[cfgField] = v end
end
local function _hydrateBool(key, cfgField)
    local ok, v = pcall(AA.Config.Get, AA.Config, "flight." .. key)
    if ok and type(v) == "boolean" then cfg[cfgField] = v end
end
if AA.Config then
    _hydrateDeg("max_dive_deg", "GATHER_MAX_DIVE_PITCH", true)
    _hydrateDeg("travel_max_dive_deg", "TRAVEL_MAX_DIVE_PITCH", true)
    _hydrateDeg("max_climb_deg", "MAX_CLIMB_PITCH", false)
    _hydrateYd("cruise_altitude_yd", "GATHER_CRUISE_MARGIN")
    _hydrateYd("travel_cruise_buffer_yd", "CRUISE_BUFFER")
    _hydrateYd("min_clearance_yd", "MIN_CLEARANCE")
    do
        local ok, v = pcall(AA.Config.Get, AA.Config, "flight.vigor_reserve")
        if ok and type(v) == "number" then cfg.ASCENT_RESERVE = math.floor(v + 0.5) end
    end
    _hydrateBool("use_second_wind", "USE_SECOND_WIND")
    _hydrateYd("approach_speed_yd_s", "GATHER_APPROACH_MAX_SPEED")
    _hydrateYd("flare_altitude_yd", "GATHER_FLARE_ALT")
    _hydrateDeg("flare_pitch_deg", "GATHER_FLARE_PITCH", true)
    _hydrateYd("landing_tolerance_yd", "GATHER_LAND_HDIST_TOL")
    -- lateral_avoid is deliberately NOT hydrated (owner, 2026-08-05: "lateral
    -- obstacle avoidance should also always be true... remove all these toggles
    -- and ensure they are all true by default"). LATERAL_AVOID_ENABLED stays at
    -- its DEFAULT_CONFIG value of true, permanently.
    --
    -- Removing the hydrate is what makes that stick. Dropping only the checkbox
    -- would leave this line free to read a `false` saved by an earlier session
    -- and quietly switch avoidance back off with no UI left to notice it or turn
    -- it back on. Flight:SetLateralAvoid still exists for callers/tests.
    _hydrateYd("climb_over_max_yd", "CLIMB_OVER_MAX_YD")
    do
        local ok, v = pcall(AA.Config.Get, AA.Config, "flight.turn_rate_deg_s")
        if ok and type(v) == "number" then cfg.TURN_RATE = math.rad(v) end
    end
end

-- ============================================================
-- Flight config API (docs/flight-config-api-spec.md SS2). Every Set* CLAMPS
-- numeric input to its documented range (AA.Log:Warn on clamp) and REJECTS
-- non-number/non-bool input (returns false, reason -- value untouched).
-- Returns true, appliedValue on success. Every Get* returns the current
-- value unit-converted (degrees/yards, matching the setter's public unit).
-- Angle sign convention: public API always takes/returns a POSITIVE
-- magnitude in degrees; internal storage is radians with 0=level,
-- +up(climb), -down(dive) -- the setter applies the sign, users never see a
-- negative dive number.
-- ============================================================
local function _clampNum(v, lo, hi, label)
    if type(v) ~= "number" then return nil, "expected a number" end
    if v ~= v then return nil, "NaN not allowed" end
    local c = v
    if lo and c < lo then c = lo end
    if hi and c > hi then c = hi end
    if c ~= v then
        AA.Log:Warn("Flight", "%s: %.2f clamped to %.2f (range %s-%s)",
            label or "SetValue", v, c, tostring(lo), tostring(hi))
    end
    return c
end

local function _setDiveDeg(cfgField, deg, lo, hi, label)
    local c, err = _clampNum(deg, lo, hi, label)
    if not c then return false, err end
    Flight.config[cfgField] = -math.rad(c)
    return true, c
end
local function _getDiveDeg(cfgField)
    return math.deg(-Flight.config[cfgField])
end
local function _setClimbDeg(cfgField, deg, lo, hi, label)
    local c, err = _clampNum(deg, lo, hi, label)
    if not c then return false, err end
    Flight.config[cfgField] = math.rad(c)
    return true, c
end
local function _getClimbDeg(cfgField)
    return math.deg(Flight.config[cfgField])
end
local function _setYd(cfgField, yd, lo, hi, label)
    local c, err = _clampNum(yd, lo, hi, label)
    if not c then return false, err end
    Flight.config[cfgField] = c
    return true, c
end
local function _setBool(cfgField, v, label)
    if type(v) ~= "boolean" then
        return false, "expected a boolean"
    end
    Flight.config[cfgField] = v
    return true, v
end
local function _persist(key, value)
    if AA.Config then pcall(AA.Config.Set, AA.Config, "flight." .. key, value) end
end

function Flight:SetMaxDive(deg)
    local ok, v = _setDiveDeg("GATHER_MAX_DIVE_PITCH", deg, 5, 90, "SetMaxDive")
    if ok then _persist("max_dive_deg", v) end
    return ok, v
end
function Flight:GetMaxDive() return _getDiveDeg("GATHER_MAX_DIVE_PITCH") end

function Flight:SetTravelMaxDive(deg)
    local ok, v = _setDiveDeg("TRAVEL_MAX_DIVE_PITCH", deg, 5, 85, "SetTravelMaxDive")
    if ok then _persist("travel_max_dive_deg", v) end
    return ok, v
end
function Flight:GetTravelMaxDive() return _getDiveDeg("TRAVEL_MAX_DIVE_PITCH") end

function Flight:SetMaxClimb(deg)
    local ok, v = _setClimbDeg("MAX_CLIMB_PITCH", deg, 5, 90, "SetMaxClimb")
    if ok then _persist("max_climb_deg", v) end
    return ok, v
end
function Flight:GetMaxClimb() return _getClimbDeg("MAX_CLIMB_PITCH") end

function Flight:SetClimbOverMax(yd)
    local ok, v = _setYd("CLIMB_OVER_MAX_YD", yd, 5, 150, "SetClimbOverMax")
    if ok then _persist("climb_over_max_yd", v) end
    return ok, v
end
function Flight:GetClimbOverMax() return Flight.config.CLIMB_OVER_MAX_YD end

function Flight:SetFlarePitch(deg)
    local ok, v = _setDiveDeg("GATHER_FLARE_PITCH", deg, 0, 45, "SetFlarePitch")
    if ok then _persist("flare_pitch_deg", v) end
    return ok, v
end
function Flight:GetFlarePitch() return _getDiveDeg("GATHER_FLARE_PITCH") end

function Flight:SetCruiseAltitude(yd)
    local ok, v = _setYd("GATHER_CRUISE_MARGIN", yd, 15, 150, "SetCruiseAltitude")
    if ok then _persist("cruise_altitude_yd", v) end
    return ok, v
end
function Flight:GetCruiseAltitude() return Flight.config.GATHER_CRUISE_MARGIN end


function Flight:SetTravelCruiseBuffer(yd)
    local ok, v = _setYd("CRUISE_BUFFER", yd, 10, 150, "SetTravelCruiseBuffer")
    if ok then _persist("travel_cruise_buffer_yd", v) end
    return ok, v
end
function Flight:GetTravelCruiseBuffer() return Flight.config.CRUISE_BUFFER end

function Flight:SetMinClearance(yd)
    local ok, v = _setYd("MIN_CLEARANCE", yd, 10, 100, "SetMinClearance")
    if ok then _persist("min_clearance_yd", v) end
    return ok, v
end
function Flight:GetMinClearance() return Flight.config.MIN_CLEARANCE end

function Flight:SetVigorReserve(n)
    if type(n) ~= "number" then return false, "expected a number" end
    local c = math.floor(n + 0.5)
    if c < 0 then c = 0 elseif c > 2 then c = 2 end
    if c ~= n then
        AA.Log:Warn("Flight", "SetVigorReserve: %s clamped to %d (range 0-2)", tostring(n), c)
    end
    Flight.config.ASCENT_RESERVE = c
    _persist("vigor_reserve", c)
    return true, c
end
function Flight:GetVigorReserve() return Flight.config.ASCENT_RESERVE end

function Flight:SetUseSecondWind(v)
    local ok, r = _setBool("USE_SECOND_WIND", v, "SetUseSecondWind")
    if ok then _persist("use_second_wind", r) end
    return ok, r
end
function Flight:GetUseSecondWind() return Flight.config.USE_SECOND_WIND end

function Flight:SetApproachSpeed(ydps)
    local ok, v = _setYd("GATHER_APPROACH_MAX_SPEED", ydps, 10, 100, "SetApproachSpeed")
    if ok then _persist("approach_speed_yd_s", v) end
    return ok, v
end
function Flight:GetApproachSpeed() return Flight.config.GATHER_APPROACH_MAX_SPEED end

function Flight:SetFlareAltitude(yd)
    local ok, v = _setYd("GATHER_FLARE_ALT", yd, 2, 20, "SetFlareAltitude")
    if ok then _persist("flare_altitude_yd", v) end
    return ok, v
end
function Flight:GetFlareAltitude() return Flight.config.GATHER_FLARE_ALT end

function Flight:SetLandingTolerance(yd)
    local ok, v = _setYd("GATHER_LAND_HDIST_TOL", yd, 2, 15, "SetLandingTolerance")
    if ok then _persist("landing_tolerance_yd", v) end
    return ok, v
end
function Flight:GetLandingTolerance() return Flight.config.GATHER_LAND_HDIST_TOL end

function Flight:SetLateralAvoid(v)
    local ok, r = _setBool("LATERAL_AVOID_ENABLED", v, "SetLateralAvoid")
    if ok then _persist("lateral_avoid", r) end
    return ok, r
end
function Flight:GetLateralAvoid() return Flight.config.LATERAL_AVOID_ENABLED end

-- Smooth-turning max facing slew rate (degrees/second public, radians/second
-- internal). A very high rate approximates the old instant-snap behavior.
function Flight:SetTurnRate(degPerSec)
    local c, err = _clampNum(degPerSec, 45, 720, "SetTurnRate")
    if not c then return false, err end
    Flight.config.TURN_RATE = math.rad(c)
    _persist("turn_rate_deg_s", c)
    return true, c
end
function Flight:GetTurnRate() return math.deg(Flight.config.TURN_RATE) end

-- Friendly camelCase Configure({...}) -- applies each key via its own
-- setter; returns a table of key -> true|false,reason.
local CONFIGURE_MAP = {
    maxDive = "SetMaxDive", travelMaxDive = "SetTravelMaxDive", maxClimb = "SetMaxClimb",
    flarePitch = "SetFlarePitch", cruiseAltitude = "SetCruiseAltitude",
    travelCruiseBuffer = "SetTravelCruiseBuffer", minClearance = "SetMinClearance",
    vigorReserve = "SetVigorReserve", useSecondWind = "SetUseSecondWind",
    approachSpeed = "SetApproachSpeed", flareAltitude = "SetFlareAltitude",
    landingTolerance = "SetLandingTolerance", lateralAvoid = "SetLateralAvoid",
    turnRate = "SetTurnRate",
}
function Flight:Configure(t)
    local results = {}
    if type(t) ~= "table" then return results end
    for key, setterName in pairs(CONFIGURE_MAP) do
        if t[key] ~= nil then
            local ok, err = self[setterName](self, t[key])
            results[key] = ok or (false)
            if not ok then results[key] = false end
        end
    end
    return results
end

-- Reset ALL cfg (user + internal) back to DEFAULT_CONFIG, and re-persist the
-- user-facing "flight.*" keys to match.
function Flight:ResetDefaults()
    for k, v in pairs(DEFAULT_CONFIG) do
        if type(v) == "table" then
            local copy = {}
            for kk, vv in pairs(v) do copy[kk] = vv end
            Flight.config[k] = copy
        else
            Flight.config[k] = v
        end
    end
    if AA.Config then
        pcall(AA.Config.Set, AA.Config, "flight.max_dive_deg", self:GetMaxDive())
        pcall(AA.Config.Set, AA.Config, "flight.travel_max_dive_deg", self:GetTravelMaxDive())
        pcall(AA.Config.Set, AA.Config, "flight.max_climb_deg", self:GetMaxClimb())
        pcall(AA.Config.Set, AA.Config, "flight.cruise_altitude_yd", self:GetCruiseAltitude())
        pcall(AA.Config.Set, AA.Config, "flight.travel_cruise_buffer_yd", self:GetTravelCruiseBuffer())
        pcall(AA.Config.Set, AA.Config, "flight.min_clearance_yd", self:GetMinClearance())
        pcall(AA.Config.Set, AA.Config, "flight.vigor_reserve", self:GetVigorReserve())
        pcall(AA.Config.Set, AA.Config, "flight.use_second_wind", self:GetUseSecondWind())
        pcall(AA.Config.Set, AA.Config, "flight.approach_speed_yd_s", self:GetApproachSpeed())
        pcall(AA.Config.Set, AA.Config, "flight.flare_altitude_yd", self:GetFlareAltitude())
        pcall(AA.Config.Set, AA.Config, "flight.flare_pitch_deg", self:GetFlarePitch())
        pcall(AA.Config.Set, AA.Config, "flight.landing_tolerance_yd", self:GetLandingTolerance())
        -- THIS LIST MUST MATCH THE HYDRATE LIST ABOVE, and it did not.
        --
        -- climb_over_max_yd was HYDRATED but never reset, so a reset cleared it
        -- in memory and the next /reload read the user's stale saved value
        -- straight back in -- a reset that silently un-did itself one reload
        -- later, which is worse than no reset button at all.
        pcall(AA.Config.Set, AA.Config, "flight.climb_over_max_yd", self:GetClimbOverMax())
        -- lateral_avoid is NOT written here. It is deliberately never hydrated
        -- (see the note in the hydrate list: avoidance is permanently on by
        -- owner ruling), so persisting it wrote a key nothing ever reads --
        -- pure noise in the profile, and a trap for anyone who later restores
        -- the hydrate and finds a stale value waiting.
        pcall(AA.Config.Set, AA.Config, "flight.turn_rate_deg_s", self:GetTurnRate())
    end
    return true
end

-- Engineer escape hatch: writes cfg[field] directly in INTERNAL units (no
-- unit conversion, no sign flip) -- still clamps if `lo`/`hi` are given.
-- SESSION-ONLY. This is a live-tuning escape hatch, not a setting.
--
-- It used to write "flight.raw.<field>" and describe itself as persisting.
-- NOTHING HAS EVER HYDRATED THAT NAMESPACE, so every raw value was silently
-- lost at the next reload while the comment promised otherwise -- and because
-- GetRaw reads live memory, the loss was invisible until you relogged.
--
-- The fix is to stop claiming it rather than to add a hydrate loop, because
-- SetRaw takes an ARBITRARY field name: hydrating it would let one stale raw
-- value permanently override a tuned default, with no UI to see it or clear
-- it. That is exactly the trap the lateral_avoid note above records -- a saved
-- value stranding the user with nothing left to notice it.
function Flight:SetRaw(field, value, lo, hi)
    if type(field) ~= "string" or field == "" then return false, "field must be a string" end
    if type(value) == "number" and (lo or hi) then
        local c = value
        if lo and c < lo then c = lo end
        if hi and c > hi then c = hi end
        value = c
    elseif type(value) ~= "number" and type(value) ~= "boolean" and type(value) ~= "string" then
        return false, "unsupported value type"
    end
    Flight.config[field] = value
    return true, value
end
function Flight:GetRaw(field)
    return Flight.config[field]
end


local function _log(msg, ...)
    AA.Log:Debug("Flight", msg, ...)
end

local function _logState(from, to, extra)
    AA.Log:Debug("Flight", "state %s -> %s (%s)", from, to, extra or "")
end

-- Resolve spell ID from name
local function _spellID(spellName)
    for key, name in pairs(SPELLS) do
        if name == spellName then return SPELL_IDS[key] end
    end
    return nil
end

-- REAL charges, from the API that exists on this build.
--
-- Owner, 2026-08-06, laying out the actual resource model: "Surge Forward,
-- Skyward Ascent... have 6 charges each. Whirling Surge is a 30s cooldown, we
-- then have Second Wind 3 charges, which replenishes one Surge Forward AND
-- Skyward Ascent."
--
-- cfg.CHARGE_MAX already encodes exactly that (6/6/3/1), so the model was
-- right. The READ was not: this used the bare global GetSpellCharges, which is
-- NIL on this build -- the API moved to C_Spell.GetSpellCharges and returns a
-- TABLE rather than four values. MEASURED:
--
--   GetSpellCharges (bare global) = nil
--   C_Spell.GetSpellCharges       = function
--   C_Spell.GetSpellCharges(372610) -> currentCharges 5, maxCharges 6
--
-- So this returned 0,0 every time it was called, and the charge tracker never
-- once seeded or corrected itself from reality -- it assumed max at takeoff
-- and decremented by its own bookkeeping, free to drift for the whole flight
-- with nothing to pull it back.
local function _getCharges(spellName)
    local id = _spellID(spellName)
    local cur, mx
    if id and C_Spell and C_Spell.GetSpellCharges then
        pcall(function()
            local info = C_Spell.GetSpellCharges(id)
            if type(info) == "table" then
                cur = AA.UnwrapNum and AA.UnwrapNum(info.currentCharges) or info.currentCharges
                mx  = AA.UnwrapNum and AA.UnwrapNum(info.maxCharges) or info.maxCharges
            end
        end)
    end
    -- Pre-C_Spell builds kept the four-value global. Harmless where it is nil.
    if type(cur) ~= "number" and type(Host.GetSpellCharges) == "function" then
        pcall(function()
            local c, m = Host.Unlock(Host.GetSpellCharges, spellName)
            if not c and id then c, m = Host.Unlock(Host.GetSpellCharges, id) end
            cur, mx = c, m
        end)
    end
    return (type(cur) == "number" and cur) or 0, (type(mx) == "number" and mx) or 0
end

local function _canCast(spellName)
    local id = _spellID(spellName)

    -- Cooldown check via the canonical unwrap layer (AA.Spells already
    -- secretunwraps GetSpellCooldown's start/duration -- never a raw Unlock
    -- read here, which returns Secret numbers under ForceTaint_Strong).
    local onCd = false
    if AA.Spells and AA.Spells.IsOnCooldown then
        onCd = AA.Spells:IsOnCooldown(spellName)
        if not onCd and id then onCd = AA.Spells:IsOnCooldown(id) end
    end
    if onCd then
        return false
    end

    local charges = _getCharges(spellName)
    if charges and charges > 0 then return true end

    local usable = Host.Unlock(Host.IsUsableSpell, spellName)
    if not usable and id then
        usable = Host.Unlock(Host.IsUsableSpell, id)
    end
    if usable then return true end

    return false
end

local function _cast(spellName)
    local now = GetTime()
    local throttle = (AA.Config:Get("nav.fly_cast_throttle_ms") or 300) / 1000
    local tooSoon = false
    pcall(function() tooSoon = (now - Flight._lastCastTime) < throttle end)
    if tooSoon then return false end

    -- Skip _canCast gate -- Dragonriding spells return nil from
    -- GetSpellCharges/IsUsableSpell even when castable.
    -- Just try to cast and let WoW/pcall handle failures.

    local ok, err = pcall(Host.Unlock, Host.CastSpellByName, spellName)
    if ok then
        Flight._lastCastTime = now
        AA.Log:Debug("Flight", "cast %s", spellName)
        return true
    end

    -- Try by spell ID as fallback
    for key, name in pairs(SPELLS) do
        if name == spellName and SPELL_IDS[key] then
            local ok2, err2 = pcall(Host.Unlock, Host.CastSpellByID, SPELL_IDS[key])
            if ok2 then
                Flight._lastCastTime = now
                AA.Log:Debug("Flight", "cast %s by ID (%d)", spellName, SPELL_IDS[key])
                return true
            end
            AA.Log:Warn("Flight", "Cast %s failed (name: %s, ID: %s)", spellName, tostring(err), tostring(err2))
            return false
        end
    end

    AA.Log:Warn("Flight", "Cast %s failed: %s", spellName, tostring(err))
    return false
end

-- ============================================================
-- Self-tracked charge system
-- GetSpellCharges returns nil for Dragonriding spells, so we
-- track charges ourselves based on successful casts.
-- ============================================================

-- Internal charge state (reset on StartFlight)
Flight._charges = {}
Flight._chargeTimers = {}

-- ROOT CAUSE of "TAKEOFF never ascends" (bot skims the ground at z~0-7 while
-- hDist keeps growing): this used to unconditionally reset tracked charges to
-- assumed-max on EVERY StartFlight. Vigor/charges are a REAL resource that
-- regenerates slowly (cfg.CHARGE_RECHARGE_TIME) -- resetting to "full" on every
-- flight made the bot believe Skyward Ascent was always available even after
-- several quick back-to-back hops had genuinely drained it, so it kept firing
-- a doomed cast (silently rejected server-side) while MoveForwardStart alone
-- just runs it along the ground forever. Fix: only seed a spell's tracked
-- charge ONCE (first time we ever see it) -- after that, leave it alone and
-- let _getTrackedCharges' elapsed-time regen (which keeps ticking between
-- flights too, since _chargeTimers persists) do the accounting honestly.
function Flight:_initCharges()
    for spell, maxC in pairs(cfg.CHARGE_MAX) do
        if self._charges[spell] == nil then
            -- Try reading real charges first; fall back to assumed max
            local real = _getCharges(spell)
            self._charges[spell] = (real and real > 0) and real or maxC
            self._chargeTimers[spell] = GetTime()
        end
    end
end

function Flight:_getTrackedCharges(spellName)
    -- Regenerate charges over time
    local maxC = cfg.CHARGE_MAX[spellName]
    if not maxC then return 99 end  -- unknown spell, don't gate
    local cur = self._charges[spellName] or maxC
    local lastTime = self._chargeTimers[spellName] or GetTime()
    local elapsed = GetTime() - lastTime
    -- PER-SPELL recharge time now (was one global 30s for every spell) -
    -- Surge/Ascent regen a charge every 6s, Second Wind every 180s, Whirling
    -- Surge every 30s.
    local rechargeTime = cfg.CHARGE_RECHARGE_TIME[spellName] or 6
    local regen = math.floor(elapsed / rechargeTime)
    if regen > 0 and cur < maxC then
        cur = min(maxC, cur + regen)
        self._charges[spellName] = cur
        self._chargeTimers[spellName] = GetTime()
    end
    return cur
end

function Flight:_consumeCharge(spellName)
    local maxC = cfg.CHARGE_MAX[spellName]
    if not maxC then return end
    self._charges[spellName] = max(0, (self._charges[spellName] or maxC) - 1)
    -- Reset regen timer on use
    self._chargeTimers[spellName] = GetTime()
end

function Flight:_restoreCharge(spellName, amount)
    local maxC = cfg.CHARGE_MAX[spellName]
    if not maxC then return end
    self._charges[spellName] = min(maxC, (self._charges[spellName] or 0) + (amount or 1))
end

-- ============================================================
-- Real vigor read (best-effort, supplementary). Modern dynamic-flight vigor
-- is exposed as Enum.PowerType.AlternatePower on the player unit. Under
-- ForceTaint_Strong this may be nil/secret/blocked -- always pcall-guarded,
-- and only trusted when it comes back as a plain readable number. When
-- unreadable we fall back to the self-tracked charge heuristic above (the
-- "cooldown-based heuristic" -- Dragonriding spells return nil from
-- GetSpellCharges/IsUsableSpell so that's normally our only signal).
-- ============================================================
local function _readVigor()
    local cur, mx
    local ok = pcall(function()
        -- AlternateMount, NOT AlternatePower.
        --
        -- Enum.PowerType.AlternatePower DOES NOT EXIST on this build, so this
        -- returned at the guard below and _readVigor answered nil forever --
        -- meaning the "authoritative" vigor read was never once taken and the
        -- cooldown heuristic was always the only signal, despite the comment
        -- above describing the heuristic as the fallback.
        --
        -- MEASURED, dismounted at full charges:
        --   Enum.PowerType.AlternatePower = nil
        --   PowerType 25 (AlternateMount) -> cur=3 max=3     <- vigor
        --   PowerType 10 (Alternate)      -> cur=nil max=nil
        --
        -- And at that same moment, with three of three charges in hand,
        -- Flight:_vigorAvailable(reserve) returned FALSE. The heuristic was
        -- reporting an empty pool to a full one -- which is precisely the
        -- state that makes the aircraft refuse to climb and grind along a wall
        -- instead (owner: "we run out of flying spells and then we end up not
        -- being able to climb above the wall").
        local pt = Enum and Enum.PowerType
            and (Enum.PowerType.AlternateMount or Enum.PowerType.AlternatePower)
        if pt == nil then return end
        -- Canonical: AA.Unit.Power (token + secretunwrap) -- a raw Unlock(UnitPower/
        -- UnitPowerMax) read returns Secret numbers under ForceTaint_Strong.
        local c, m
        if AA.Unit and AA.Unit.Power then c, m = AA.Unit.Power("player", pt) end
        if type(c) == "number" and type(m) == "number" and m > 0 then
            cur, mx = c, m
        end
    end)
    if not ok then return nil, nil end
    return cur, mx
end

-- Is there at least `reserve+1` vigor/Ascent-charges available? Prefers the
-- real vigor pool when readable (authoritative); falls back to the
-- self-tracked per-spell heuristic otherwise. Centralizing this in one place
-- means every cast site (TAKEOFF's direct cast, _castTracked's gate) agrees
-- on the same answer instead of drifting out of sync.
function Flight:_vigorAvailable(reserve)
    reserve = reserve or 0

    -- THE SPELL'S OWN CHARGES ARE THE AUTHORITY, not the vigor power.
    --
    -- These are two different counters and they disagree. MEASURED at the same
    -- instant, dismounted:
    --
    --   Skyward Ascent charges  5/6      <- what a climb actually spends
    --   PowerType 25 "vigor"    3/3
    --
    -- This function exists to answer "can I cast Skyward Ascent", so the
    -- honest source is Skyward Ascent's charges. Reading the power instead was
    -- how 2.141.0 left it, and that was my error: I replaced a read that
    -- returned nil forever with one that returned a confident number about
    -- something else, which is worse than no reading at all.
    local realCharges = _getCharges(SPELLS.SKYWARD_ASCENT)
    if type(realCharges) == "number" and realCharges > 0 then
        return realCharges > reserve, realCharges
    end

    local realCur = _readVigor()
    if realCur ~= nil then
        local ok, avail = pcall(function() return realCur > reserve end)
        if ok then return avail, realCur end
    end
    local tracked = self:_getTrackedCharges(SPELLS.SKYWARD_ASCENT)
    return tracked > reserve, tracked
end

-- Cast with charge tracking; Ascent is gated by reserve (real vigor when
-- readable, tracked heuristic otherwise). Every OTHER tracked spell (Surge
-- Forward, Whirling Surge) is now gated by its own real tracked-charge count
-- too - Whirling Surge in particular used to bypass this entirely (bare
-- _cast, no charge tracking at all) despite having a real 1-charge/30s
-- cooldown, which is exactly the kind of spam this function exists to
-- prevent for Ascent.
local function _castTracked(spellName)
    if spellName == SPELLS.SKYWARD_ASCENT then
        local available = Flight:_vigorAvailable(cfg.ASCENT_RESERVE)
        if not available then return false end
    elseif cfg.CHARGE_MAX[spellName] then
        if Flight:_getTrackedCharges(spellName) <= 0 then return false end
    end
    local ok = _cast(spellName)
    if ok then Flight:_consumeCharge(spellName) end
    return ok
end

-- Cast Second Wind -- restores 1 Ascent + 1 Surge per use
local function _castSecondWind()
    local charges = Flight:_getTrackedCharges(SPELLS.SECOND_WIND)
    if charges <= 0 then return false end
    local ok = _cast(SPELLS.SECOND_WIND)
    if ok then
        Flight:_consumeCharge(SPELLS.SECOND_WIND)
        Flight:_restoreCharge(SPELLS.SKYWARD_ASCENT, 1)
        Flight:_restoreCharge(SPELLS.SURGE_FORWARD, 1)
    end
    return ok
end

-- Proactively top up vigor: cast Second Wind only when BOTH Ascent AND Surge
-- availability are low, so Skyward Ascent (and thus altitude gain) never
-- fully stalls out AND we don't drain a rare/slow-recharging (180s) Second
-- Wind charge just because Ascent alone dipped while Surge Forward - now
-- cheap and plentiful (6 charges/6s) - is still perfectly available to climb
-- with. This is what stopped the reported "Ascent+Second Wind hammered while
-- grounded at z=5" spam: previously ANY Ascent shortfall (reserve=0 at
-- TAKEOFF) triggered a Second Wind attempt every tick regardless of Surge.
-- Used by TAKEOFF (reserve=0 -- we need liftoff NOW) and CLIMBING/CRUISING
-- (reserve=cfg.ASCENT_RESERVE -- keep a safety charge topped).
function Flight:_maybeSecondWind(reserve)
    if not cfg.USE_SECOND_WIND then return false end
    local ascentAvailable = self:_vigorAvailable(reserve or cfg.ASCENT_RESERVE)
    if ascentAvailable then return false end
    local surgeCharges = self:_getTrackedCharges(SPELLS.SURGE_FORWARD)
    if surgeCharges > cfg.SURGE_LOW_THRESHOLD then return false end
    return _castSecondWind()
end

-- Ground TAKEOFF launch: cast Skyward Ascent to launch off the ground --
-- this is the actual skyriding/flight-form launch mechanic (it physically
-- shoots you up/forward and gets you airborne), not just a hold-Ascend key.
-- Deliberately bypasses the cfg.ASCENT_RESERVE gate (reserve=0, via
-- _vigorAvailable directly rather than _castTracked) -- refusing to spend a
-- "reserved" charge while still grounded would mean never taking off; the
-- reserve only matters once already flying. Ensures vigor via Second Wind
-- first so the launch isn't a dud. Used by BOTH mounted dragonriding and
-- flight-form ground takeoffs (real character, real spellbook -- NOT pure
-- ghost/no-mount flight, which has no spells to cast). Returns true if the
-- launch cast actually fired this tick.
function Flight:_launchAscent()
    local hasAscent = self:_vigorAvailable(0)
    if not hasAscent then
        self:_maybeSecondWind(0)
        hasAscent = self:_vigorAvailable(0)
    end
    if hasAscent and _cast(SPELLS.SKYWARD_ASCENT) then
        self:_consumeCharge(SPELLS.SKYWARD_ASCENT)
        return true
    end
    return false
end

local function _calcFacingPitch(px, py, pz, tx, ty, tz)
    local dx = tx - px
    local dy = ty - py
    local dz = tz - pz
    local hDist = (dx*dx + dy*dy) ^ 0.5
    local facing = atan2(dy, dx)
    local pitch = atan2(dz, max(hDist, 0.1))
    return facing, pitch, hDist, dz
end

local function _getTerrainBelow(x, y, z)
    local hitX, hitY, hitZ = Host.TraceLine(x, y, z, x, y, z - 500, cfg.TRACE_FLAGS)
    if hitZ then return hitZ end
    return z - 100
end

-- Same as above but also reports whether the result came from a REAL
-- TraceLine hit or the "found nothing" fallback (z - 100). The fallback
-- exists so callers always get SOME number, but when it's fed into a
-- highest-terrain aggregation (as the forward-fan scan does) it can read as
-- a phantom obstacle ABOVE the player (fallback from a high scanTop lands
-- well over pz) -- exactly the kind of reading that must NOT be treated as
-- "found terrain" for gather-mode altitude planning (see CLIMBING watchdog).
-- Public wrapper over this file's terrain probe, for aa/systems/route_overlay.lua
-- and aa/systems/recovery.lua's "am I on the floor" check.
--
-- DEFINED HERE, BELOW _getTerrainBelow, AND THAT IS THE WHOLE POINT.
-- The first version of this sat at line ~705, hundreds of lines ABOVE the
-- local it calls. Lua does not hoist locals, so `_getTerrainBelow` inside it
-- resolved as a GLOBAL -- nil -- and every call returned nil through the
-- pcall, silently. It compiled, loaded, and answered "I cannot read the
-- terrain" forever.
--
-- MEASURED after the fact: TerrainBelow(px,py,pz+5) = nil while a raw
-- TraceLine at the same point returned 25.37 against a player at z=25.4. The
-- route overlay had been quietly drawing every node at RECORDED z + cruise
-- rather than TERRAIN + cruise, and I had reported it verified.
function Flight:TerrainBelow(x, y, z)
    local out
    pcall(function() out = _getTerrainBelow(x, y, z) end)
    return out
end

local function _getTerrainBelowChecked(x, y, z)
    local hitX, hitY, hitZ = Host.TraceLine(x, y, z, x, y, z - 500, cfg.TRACE_FLAGS)
    if hitZ then return hitZ, true end
    return z - 100, false
end

-- ============================================================
-- Multi-layer vertical scan: find ALL surfaces at a given XY
-- by tracing repeatedly, starting below each hit.
-- Returns a list of Z values sorted high->low (all "floors").
-- ============================================================
local function _getAllSurfaces(x, y, topZ, bottomZ)
    local surfaces = {}
    local scanZ = topZ
    bottomZ = bottomZ or (topZ - 500)
    for _ = 1, cfg.MAX_LAYERS do
        local _, _, hitZ = Host.TraceLine(x, y, scanZ, x, y, bottomZ, cfg.TRACE_FLAGS)
        if not hitZ or hitZ <= bottomZ then break end
        table.insert(surfaces, hitZ)
        scanZ = hitZ - 2  -- start next trace just below this surface
    end
    return surfaces
end

-- ============================================================
-- LIDAR scan: dense sphere of piercing rays from a point.
-- Returns a raw point cloud + classified structure data.
-- ============================================================

local function _lidarScan(originX, originY, originZ, range, hSteps, vSteps, maxPierces)
    range      = range or cfg.LIDAR_RANGE
    hSteps     = hSteps or cfg.LIDAR_H_STEPS
    vSteps     = vSteps or cfg.LIDAR_V_STEPS
    maxPierces = maxPierces or cfg.LIDAR_MAX_PIERCE

    local hits = {}
    local hAngleStep = 2 * pi / hSteps
    local vAngleMin  = -1.4   -- ~-80 deg
    local vAngleMax  =  1.4   -- ~+80 deg
    local vAngleStep = (vAngleMax - vAngleMin) / max(vSteps - 1, 1)

    for h = 0, hSteps - 1 do
        local hAngle = h * hAngleStep
        local cosH = cos(hAngle)
        local sinH = sin(hAngle)
        for v = 0, vSteps - 1 do
            local vAngle = vAngleMin + v * vAngleStep
            local cosV = cos(vAngle)
            local sinV = sin(vAngle)

            local dirX = cosH * cosV
            local dirY = sinH * cosV
            local dirZ = sinV

            local endX = originX + dirX * range
            local endY = originY + dirY * range
            local endZ = originZ + dirZ * range

            -- Pierce through surfaces
            local sX, sY, sZ = originX, originY, originZ
            for pierce = 1, maxPierces do
                local hitX, hitY, hitZ = Host.TraceLine(sX, sY, sZ, endX, endY, endZ, cfg.TRACE_FLAGS)
                if not hitX then break end

                local dx2 = hitX - originX
                local dy2 = hitY - originY
                local dz2 = hitZ - originZ
                local hitDist = (dx2*dx2 + dy2*dy2 + dz2*dz2) ^ 0.5

                hits[#hits + 1] = {
                    x = hitX, y = hitY, z = hitZ,
                    dirX = dirX, dirY = dirY, dirZ = dirZ,
                    hAngle = hAngle, vAngle = vAngle,
                    layer = pierce, dist = hitDist,
                }

                sX = hitX + dirX * 2
                sY = hitY + dirY * 2
                sZ = hitZ + dirZ * 2
            end
        end
    end

    return hits
end

-- Classify LIDAR hits into ceiling / floor / walls and find best approach direction
-- Ceiling classification requires a WIDE, dense overhead signal (fraction of
-- horizontal buckets that saw at least one upward hit) before calling a spot
-- "indoors". A real roof hits nearly every upward ray across the full circle;
-- tree canopy over an open-world gather node only clips a sparse, patchy
-- handful of rays (lots of open sky visible between branches/leaves). The old
-- "any single upward ray hit anything" rule false-positived hard on canopy,
-- forcing outdoor gather nodes onto a (thrashing) ground path.

local function _classifyLidar(hits, originX, originY, originZ)
    local result = {
        hits         = hits,
        ceiling      = {},
        floor        = {},
        walls        = {},
        hasCeiling   = false,
        hasFloor     = false,
        bestApproachAngle = nil,
        ceilingMinZ  = nil,   -- lowest ceiling hit Z
        floorMaxZ    = nil,   -- highest floor hit Z
        ceilingCoverage = 0,  -- fraction of horizontal buckets with >=1 ceiling hit
    }

    local BUCKET_COUNT = 36
    local wallBuckets = {}  -- [bucket] = closest wall distance
    local ceilBuckets = {}  -- [bucket] = true if any ceiling hit landed here

    for _, hit in ipairs(hits) do
        if hit.vAngle > 0.3 then
            -- Ceiling
            result.ceiling[#result.ceiling + 1] = hit
            if not result.ceilingMinZ or hit.z < result.ceilingMinZ then
                result.ceilingMinZ = hit.z
            end
            local cbucket = math.floor(hit.hAngle / (2 * pi) * BUCKET_COUNT) % BUCKET_COUNT
            ceilBuckets[cbucket] = true
        elseif hit.vAngle < -0.3 then
            -- Floor
            result.floor[#result.floor + 1] = hit
            result.hasFloor = true
            if not result.floorMaxZ or hit.z > result.floorMaxZ then
                result.floorMaxZ = hit.z
            end
        else
            -- Wall / lateral obstacle
            result.walls[#result.walls + 1] = hit
            local bucket = math.floor(hit.hAngle / (2 * pi) * BUCKET_COUNT) % BUCKET_COUNT
            local prev = wallBuckets[bucket]
            if not prev or hit.dist < prev then
                wallBuckets[bucket] = hit.dist
            end
        end
    end

    -- Ceiling coverage: what fraction of horizontal buckets saw at least one
    -- upward hit? A real roof covers nearly all of them; sparse tree canopy
    -- only covers a patchy minority. Require the wider signal before
    -- declaring the spot enclosed.
    do
        local coveredCount = 0
        for i = 0, BUCKET_COUNT - 1 do
            if ceilBuckets[i] then coveredCount = coveredCount + 1 end
        end
        result.ceilingCoverage = coveredCount / BUCKET_COUNT
        result.hasCeiling = result.ceilingCoverage >= cfg.LIDAR_CEILING_COVERAGE_MIN
    end

    -- Find longest run of open (no-wall) buckets, handling wrap-around
    -- Double the array to handle circular wrap
    local open = {}
    for i = 0, BUCKET_COUNT - 1 do
        open[i] = not wallBuckets[i]
    end

    local bestStart, bestLen = 0, 0
    local runStart, runLen = nil, 0
    for i = 0, BUCKET_COUNT * 2 - 1 do
        local bi = i % BUCKET_COUNT
        if open[bi] then
            if not runStart then runStart = i end
            runLen = runLen + 1
            if runLen > bestLen then
                bestLen = runLen
                bestStart = runStart
            end
        else
            runStart = nil
            runLen = 0
        end
    end
    -- Cap at one full revolution
    bestLen = min(bestLen, BUCKET_COUNT)

    if bestLen > 0 then
        local centerBucket = (bestStart + math.floor(bestLen / 2)) % BUCKET_COUNT
        result.bestApproachAngle = (centerBucket / BUCKET_COUNT) * 2 * pi
        result.openArcDeg = (bestLen / BUCKET_COUNT) * 360
    end

    _log("LIDAR classified: %d hits | ceiling=%s cov=%.0f%% (minZ=%.0f) floor=%s (maxZ=%.0f) walls=%d | openArc=%.0f deg approach=%.0f deg",
        #hits,
        tostring(result.hasCeiling), (result.ceilingCoverage or 0) * 100, result.ceilingMinZ or 0,
        tostring(result.hasFloor), result.floorMaxZ or 0,
        #result.walls,
        result.openArcDeg or 0,
        result.bestApproachAngle and math.deg(result.bestApproachAngle) or -1)

    return result
end

-- Expose LIDAR functions globally so navigation.lua (and others) can use them
--
-- V2 CHANGE (2026-08-01) -- the ONE edit made to this file on porting from V1.
-- V1 published this as AA.Lidar. V2 already HAS an AA.Lidar
-- (aa/systems/lidar.lua): a different module with a different surface
-- (Scan/Ahead/BestDetour/DetourSide/Available, and Scan is a METHOD taking
-- px,py,pz,range, not this file's plain function). aa/systems/steering.lua
-- depends on it for stuck recovery -- bootstrap loads lidar BEFORE steering
-- with the comment "Steering asks it which way is open when stuck, so it must
-- exist first".
--
-- Assigning AA.Lidar here would therefore have silently replaced the module
-- Steering relies on, at flight-load time, and broken stuck recovery for the
-- whole session. Nothing inside this file reads AA.Lidar back -- it is
-- export-only -- so the rename is safe and behaviour here is unchanged.
AA.FlightLidar = {
    Scan     = _lidarScan,
    Classify = _classifyLidar,
}

-- Find the surface closest to a target Z from all layers
local function _getSurfaceNearZ(x, y, topZ, targetZ)
    local surfaces = _getAllSurfaces(x, y, topZ)
    if #surfaces == 0 then return targetZ end
    local bestZ = surfaces[1]
    local bestDiff = abs(bestZ - targetZ)
    for i = 2, #surfaces do
        local diff = abs(surfaces[i] - targetZ)
        if diff < bestDiff then
            bestZ = surfaces[i]
            bestDiff = diff
        end
    end
    return bestZ
end

local function _rayHit(ax, ay, az, bx, by, bz)
    local hx, hy, hz = Host.TraceLine(ax, ay, az, bx, by, bz, cfg.TRACE_FLAGS)
    if not hx then return nil end
    local dx, dy, dz = hx - ax, hy - ay, hz - az
    return (dx*dx + dy*dy + dz*dz) ^ 0.5
end

-- ============================================================
-- Ceiling probe (gather/flythrough cruise-altitude clamp only): like
-- _openSkyAbove but returns the absolute Z of whatever the upward ray
-- hits, not just a bool -- lets the gather cruise-altitude calc detect a
-- low roof/ledge/overhang and retarget below it (see _gatherCeilingClamp).
-- pcall-guarded: a TraceLine error or nil result never throws, it just
-- reads as "no ceiling found" (open sky), which is the safe default (no
-- behavior change from today).
-- ============================================================
local function _ceilingAbove(x, y, z, checkDist)
    checkDist = checkDist or cfg.CEILING_PROBE_DIST
    local ok, dist = pcall(_rayHit, x, y, z + 1.0, x, y, z + 1.0 + checkDist)
    if not ok or not dist then return nil end
    return z + 1.0 + dist
end

local function _normAngle(a)
    while a > pi do a = a - 2*pi end
    while a < -pi do a = a + 2*pi end
    return a
end

-- Lerp helper
local function _lerp(current, target, t)
    return current + (target - current) * t
end

-- ============================================================
-- Scan terrain in a full sphere around the player + along the
-- flight path. Returns highest ground elevation found.
-- Sphere: 8 directions at 2 radii. Path: forward samples weighted
-- toward destination so we still see cliffs coming.
-- ============================================================
-- Returns FOUR values:
--   nearbyHighest   = highest terrain within sphere scan (safety floor)
--   lookaheadHighest = highest terrain including forward fan (altitude planning)
--   fanData         = { samples={}, leftAvg, rightAvg, centerAvg, steerYaw }
--   fanHigh         = highest terrain from the forward fan ONLY (no sphere) -- the
--                      path-relative ground reference gather's adaptive skim
--                      altitude uses. Pass gatherMode=true to also tighten the
--                      sphere sweep (cfg.GATHER_SCAN_RADII) so distant unrelated
--                      hills don't factor into a short hop's altitude at all.
local function _scanTerrainAhead(px, py, pz, facing, destX, destY, gatherMode)
    local highestZ = _getTerrainBelow(px, py, pz)
    local fanHigh = highestZ
    local scanTop = pz + 200
    local radii = gatherMode and cfg.GATHER_SCAN_RADII or cfg.SCAN_RADII

    -- Full sphere: sample terrain in all directions at multiple radii.
    -- Gather mode only counts REAL hits toward highestZ -- a fallback ("found
    -- nothing", reported well above pz from the high scanTop) must read as
    -- "no data" here, not "terrain 100+ yards up" (see CLIMBING watchdog).
    -- Non-gather mode is completely unchanged (still counts every sample).
    local angleStep = 2 * pi / cfg.SCAN_DIRECTIONS
    for ring = 1, #radii do
        local radius = radii[ring]
        for d = 0, cfg.SCAN_DIRECTIONS - 1 do
            local angle = d * angleStep
            local sx = px + cos(angle) * radius
            local sy = py + sin(angle) * radius
            local sz, real = _getTerrainBelowChecked(sx, sy, scanTop)
            if (real or not gatherMode) and sz > highestZ then
                highestZ = sz
            end
        end
    end

    local nearbyHighest = highestZ  -- sphere-only result

    -- Forward fan: wide frontal sweep at multiple distances
    local totalDist = ((destX - px)^2 + (destY - py)^2) ^ 0.5
    local stepDist = min(cfg.TERRAIN_LOOKAHEAD_DIST / cfg.TERRAIN_LOOKAHEAD_STEPS, totalDist / cfg.TERRAIN_LOOKAHEAD_STEPS)
    local fanStep = cfg.SCAN_FAN_SPREAD / max(cfg.SCAN_FAN_RAYS - 1, 1)
    local fanStart = facing - cfg.SCAN_FAN_SPREAD * 0.5

    -- Collect per-ray data for lateral avoidance + visualization
    local fanSamples = {}  -- { x, y, z, terrainZ, angle, dist, rayIndex }
    local leftSum, leftCount = 0, 0    -- left side of fan
    local rightSum, rightCount = 0, 0  -- right side of fan
    local centerSum, centerCount = 0, 0
    local midRay = math.floor(cfg.SCAN_FAN_RAYS / 2)  -- center ray index

    for i = 1, cfg.TERRAIN_LOOKAHEAD_STEPS do
        local dist = stepDist * i
        for r = 0, cfg.SCAN_FAN_RAYS - 1 do
            local angle = fanStart + fanStep * r
            local sx = px + cos(angle) * dist
            local sy = py + sin(angle) * dist
            local sz, real = _getTerrainBelowChecked(sx, sy, scanTop)

            table.insert(fanSamples, {
                x = sx, y = sy, z = sz,
                angle = angle, dist = dist, ray = r
            })

            -- See sphere-scan comment above: gather mode ignores fallback
            -- ("no hit found") samples for the altitude-planning aggregates;
            -- non-gather mode is unchanged.
            if real or not gatherMode then
                if sz > highestZ then
                    highestZ = sz
                end
                if sz > fanHigh then
                    fanHigh = sz
                end
            end

            -- Accumulate per-side heights relative to player altitude
            local relH = sz - pz  -- positive = terrain above us
            if r < midRay then
                leftSum = leftSum + relH
                leftCount = leftCount + 1
            elseif r > midRay then
                rightSum = rightSum + relH
                rightCount = rightCount + 1
            else
                centerSum = centerSum + relH
                centerCount = centerCount + 1
            end
        end
    end

    -- Lateral avoidance: if center is blocked but a side is clear, steer that way
    local leftAvg = leftCount > 0 and (leftSum / leftCount) or 0
    local rightAvg = rightCount > 0 and (rightSum / rightCount) or 0
    local centerAvg = centerCount > 0 and (centerSum / centerCount) or 0

    -- steerYaw: negative = steer left, positive = steer right, 0 = go straight
    local steerYaw = 0
    local blockThreshold = -10  -- terrain must be within 10yd below us to matter
    if centerAvg > blockThreshold then
        -- Center path has high terrain -- consider going around
        local sideDiff = rightAvg - leftAvg
        if abs(sideDiff) > 5 then
            -- Steer toward the LOWER side (negative sideDiff = right is lower)
            steerYaw = sideDiff < 0 and 0.15 or -0.15
        end
    end

    local fanData = {
        samples = fanSamples,
        leftAvg = leftAvg,
        rightAvg = rightAvg,
        centerAvg = centerAvg,
        steerYaw = steerYaw,
    }

    return nearbyHighest, highestZ, fanData, fanHigh
end

-- ============================================================
-- Forward terrain MATRIX scan (gather/flythrough/flight-form cruise ONLY).
-- Root cause fixed here: cruise altitude used to be driven almost entirely
-- by terrain DIRECTLY under the character (see _gatherBoundedAlt's
-- groundRef) -- the existing _scanTerrainAhead forward fan looks ahead too,
-- but its influence on the cruise target is deliberately capped
-- (cfg.GATHER_MAX_POP/GATHER_MAX_CRUISE_EXTRA) to stop a scan-miss or a
-- distant tall spire from causing a runaway climb. That same cap is what
-- let the bot nose blind into a genuine broad terrain wall/mountain rising
-- above cruise altitude: it only saw/reacted to the wall once already
-- grinding against its base, at which point the near-field go-around
-- logic (_scanObstacles' climb-vs-around cost model) mistook the broad
-- wall for a thin obstacle with no clear side and sidestepped forever
-- (real log: 561yd out, clr=0, spd=0-16, "Possible wedge - sidestepping"
-- for a full minute -- user's diagnosis: "we are looking at what Z level
-- we should fly at DIRECTLY UNDER THE CHARACTER... it should do this
-- further in advance, a matrix scan").
--
-- This samples a GRID: cfg.FORWARD_SCAN_DISTS distances ahead along
-- `facing` x cfg.FORWARD_SCAN_LATERAL offsets across it (catches a wall
-- the exact centerline might thread), and returns the MAX real terrain
-- height found -- nil if every cell was a scan-miss (never coerced to 0 or
-- to the miss fallback, same discipline as _getTerrainBelowChecked's
-- gather-mode handling in _scanTerrainAhead above; a scan-miss gap must
-- never drag the result down OR fake a phantom hit).
-- Each sample is individually pcall-guarded (taint/TraceLine-safe) -- one
-- bad cell never aborts the rest of the grid.
-- Callers are expected to throttle this on cfg.TERRAIN_CHECK_INTERVAL
-- (same cadence as the existing obstacle scan) and cache the result
-- between throttled ticks -- this is NOT called every frame.
-- ============================================================
local function _forwardTerrainMatrix(px, py, pz, facing)
    local bestZ = nil
    local cosF, sinF = cos(facing), sin(facing)
    local perpX, perpY = -sinF, cosF -- unit vector perpendicular to facing
    local scanTop = pz + 200
    for _, dist in ipairs(cfg.FORWARD_SCAN_DISTS) do
        local fx = px + cosF * dist
        local fy = py + sinF * dist
        for _, lat in ipairs(cfg.FORWARD_SCAN_LATERAL) do
            local sx = fx + perpX * lat
            local sy = fy + perpY * lat
            local ok, sz, real = pcall(_getTerrainBelowChecked, sx, sy, scanTop)
            if ok and real and sz and (not bestZ or sz > bestZ) then
                bestZ = sz
            end
        end
        -- Wide offsets, far distances only (see the cfg comment): a broad
        -- wall well ahead needs advance altitude; terrain 55yd off the
        -- centerline just in front of us does not, and is not worth a
        -- 500yd down-trace every throttled tick.
        if dist >= cfg.FORWARD_SCAN_WIDE_MIN_DIST then
            for _, lat in ipairs(cfg.FORWARD_SCAN_LATERAL_WIDE) do
                local sx = fx + perpX * lat
                local sy = fy + perpY * lat
                local ok, sz, real = pcall(_getTerrainBelowChecked, sx, sy, scanTop)
                if ok and real and sz and (not bestZ or sz > bestZ) then
                    bestZ = sz
                end
            end
        end
    end
    return bestZ
end

-- ============================================================
-- Combine the forward-matrix result (above) with the existing
-- under-character bounded altitude (_gatherBoundedAlt's result, passed in
-- as `boundedAlt`). Only ever RAISES the target -- never overrides or
-- lowers it -- so this can only add proactive climbing, never fight the
-- existing anti-runaway ceiling/floor logic: the final wantAlt is
-- max(boundedAlt, forwardMaxZ + cfg.FORWARD_CLEAR_MARGIN), itself capped
-- at groundRef + cfg.FORWARD_CLEAR_MAX_EXTRA so a bogus/glitched real hit
-- still can't runaway. `forwardMaxZ` nil (every forward cell was a
-- scan-miss, i.e. clear sky ahead) leaves boundedAlt completely
-- unchanged. Callers still pass the result through _gatherCeilingClamp
-- LAST (never climb into a roof) exactly as before.
-- ============================================================
local function _gatherForwardClearAlt(groundRef, boundedAlt, forwardMaxZ)
    if not forwardMaxZ then return boundedAlt end
    local forwardAlt = min(forwardMaxZ + cfg.FORWARD_CLEAR_MARGIN, groundRef + cfg.FORWARD_CLEAR_MAX_EXTRA)
    if forwardAlt > boundedAlt then return forwardAlt end
    return boundedAlt
end

-- ============================================================
-- Gather/flythrough BOUNDED cruise/climb target. Base = ground DIRECTLY
-- below the player (groundRef) + cfg.GATHER_CRUISE_MARGIN -- NOT max(fanHigh,...)
-- where fanHigh can be a distant tall tree/spire (or, pre-fallback-fix, a
-- phantom scan-miss reading). A real obstacle ahead may pop the target up
-- to clear it, but the pop is capped (cfg.GATHER_MAX_POP) and the whole result
-- is hard-ceilinged at groundRef + cfg.GATHER_MAX_CRUISE_EXTRA, so nothing the
-- scan reports can ever drag the target into an unreachable runaway climb.
-- ============================================================
local function _gatherBoundedAlt(groundRef, fanHigh)
    local baseAlt = groundRef + cfg.GATHER_CRUISE_MARGIN
    local wantAlt = baseAlt
    if fanHigh and fanHigh > baseAlt then
        local popAlt = min(fanHigh + cfg.GATHER_SKIM_FLOOR, baseAlt + cfg.GATHER_MAX_POP)
        wantAlt = max(wantAlt, popAlt)
    end
    -- Hard ceiling regardless of what the scan found
    return min(wantAlt, groundRef + cfg.GATHER_MAX_CRUISE_EXTRA)
end

-- ============================================================
-- Ceiling-aware clamp for the gather/flythrough cruise/climb target above
-- (_gatherBoundedAlt's result). Probes straight up from the terrain point
-- directly below the player (groundRef); when a roof/ledge/overhang is
-- close enough that the normal target (wantAlt) would sit within
-- cfg.CEILING_MIN_BUFFER of it, retarget to the MIDPOINT of terrain and
-- ceiling instead -- "sit slap bang in the middle of the terrain and
-- whatever is above us" (user's words) -- clamped so at least
-- cfg.GATHER_SKIM_FLOOR of clearance remains on BOTH sides (floor and
-- ceiling). Open sky (no hit within cfg.CEILING_PROBE_DIST) or a
-- comfortably large gap returns wantAlt completely UNCHANGED -- this can
-- only ever pull the target DOWN out of a low ceiling's way, never push it
-- past what _gatherBoundedAlt already decided. Callers gate this on
-- self._gather/self._flythrough (matches _gatherBoundedAlt's own scope);
-- the node-committed dive in GATHER_OVERHEAD never calls _gatherBoundedAlt
-- at all (its own fixed landZ-relative target, see the state machine), so
-- this clamp can never fight it.
-- ============================================================
local function _gatherCeilingClamp(px, py, groundRef, wantAlt)
    local ceilingZ = _ceilingAbove(px, py, groundRef, cfg.CEILING_PROBE_DIST)
    if not ceilingZ then return wantAlt end
    if (ceilingZ - wantAlt) >= cfg.CEILING_MIN_BUFFER then
        return wantAlt -- comfortably large gap -- unchanged
    end
    local lo = groundRef + cfg.GATHER_SKIM_FLOOR
    local hi = ceilingZ - cfg.GATHER_SKIM_FLOOR
    if hi <= lo then
        -- Gap too tight to center safely with a full floor on both sides --
        -- hold the floor value; downstream safety floors (safetyFloor/
        -- GATHER_SKIM_FLOOR clamps already applied by every caller) take it
        -- from here exactly as they do today for any other tight spot.
        return lo
    end
    local mid = (groundRef + ceilingZ) / 2
    return max(lo, min(mid, hi))
end

-- ============================================================
-- Non-gather (default/travel/world-route) BOUNDED cruise/climb target.
-- Mirrors _gatherBoundedAlt's anti-runaway principle but keyed off the
-- DESTINATION altitude (self._destZ) instead of ground-directly-below,
-- since default travel legs fly a normal cruise-buffer-above-terrain
-- profile (not a ground-skim) -- see cfg.TRAVEL_MAX_CRUISE_ABOVE_DEST for
-- the full regression writeup. destZ nil/non-number (shouldn't happen once
-- StartFlight has run, but be defensive) leaves wantAlt unclamped rather
-- than erroring.
-- ============================================================
local function _travelBoundedAlt(wantAlt, destZ)
    if type(destZ) ~= "number" then return wantAlt end
    return min(wantAlt, destZ + cfg.TRAVEL_MAX_CRUISE_ABOVE_DEST)
end

-- ============================================================
-- Lateral obstacle avoidance (gather/flythrough/flight-form; config-gated
-- via nav.fly_lateral_avoid, DEFAULT ON). PROACTIVE steer-around: when the
-- forward-scanned obstacle ahead is tall/steep enough that we'd otherwise
-- have to climb over it, sample terrain to the LEFT and RIGHT and steer
-- toward whichever side is clearer instead of climbing -- going around is
-- almost always cheaper than climbing over, and removes the #1 cause of the
-- stuck-climb/anti-wedge watchdogs firing at all ("this object can just be
-- flown around"). Climbing over remains the fallback for a long ridge with
-- no clearly-better side (both samples similar -- no strong opinion here).
-- Hysteresis (a committed side + a score margin + a minimum commit time)
-- prevents flip-flopping; once the obstacle is no longer significant, the
-- caller's own EXISTING yaw-decay lerp (toward 0 / toward the direct
-- heading, already present in CLIMBING/CRUISING) re-converges onto the
-- destination -- no separate decay mechanism needed here.
--
-- NOTE (PUC-Lua 5.1 60-upvalue cap): this and _sampleSideClearance are kept
-- as SEPARATE module-level functions (not inlined into Flight:update) and
-- called only via colon syntax (self:_lateralAvoidSteer(...), a member
-- access the client's compiler does NOT count as an upvalue reference) --
-- and Flight:update never references the LATERAL_* constants directly, so
-- this whole feature adds ZERO upvalues to update()'s own budget.
-- ============================================================

-- Forward+lateral terrain probe: samples terrain height at `sideSign` (-1
-- left, +1 right) off `facing`, at a couple of distances, reusing
-- _getTerrainBelowChecked so a gather-mode scan-miss fallback can't skew the
-- side comparison either (same anti-runaway principle as the bounded climb
-- target). Returns the highest REAL terrain found on that side, or nil if
-- genuinely open (no real hit at all -- the best possible score).
local function _sampleSideClearance(px, py, pz, facing, sideSign, gatherMode)
    local scanTop = pz + 200
    local highest, foundAny = nil, false
    local angle = facing + sideSign * cfg.LATERAL_AVOID_ANGLE
    for _, dist in ipairs(cfg.LATERAL_AVOID_DISTS) do
        local sx = px + cos(angle) * dist
        local sy = py + sin(angle) * dist
        local sz, real = _getTerrainBelowChecked(sx, sy, scanTop)
        if real or not gatherMode then
            if not highest or sz > highest then highest = sz end
            foundAny = true
        end
    end
    if not foundAny then return nil end
    return highest
end

-- Decide whether to steer around an obstacle instead of climbing over it.
-- `obstacleHigh` = the terrain height the caller would otherwise have to
-- climb to clear (fanHigh/nearbyHigh from _scanTerrainAhead). Returns a yaw
-- BIAS (radians, +right/-left) for the caller to blend into
-- self._steerYawOffset via its own existing lerp -- 0 means "no lateral
-- opinion, do whatever you'd otherwise do" (climb-over / normal heading).
-- Caller is responsible for gather/flythrough/flightForm scope-gating
-- (matches this file's existing climbScope/climbBoostScope convention).
function Flight:_lateralAvoidSteer(px, py, pz, facing, obstacleHigh, gatherMode)
    -- Single source of truth: cfg.LATERAL_AVOID_ENABLED (SetLateralAvoid /
    -- the "flight.lateral_avoid" persisted key) -- this REPLACES the old
    -- standalone "nav.fly_lateral_avoid" AA.Config read so the API's
    -- SetLateralAvoid actually drives the behavior this code checks.
    local enabled = cfg.LATERAL_AVOID_ENABLED
    if not enabled then
        self._lateralAvoidSide = nil
        return 0
    end

    local altShort = (obstacleHigh or pz) - pz
    if altShort < cfg.LATERAL_AVOID_TRIGGER_ALT then
        -- Nothing worth avoiding -- clear any commitment so a real
        -- re-approach later starts fresh; the caller's own decay brings yaw
        -- back toward the direct heading.
        self._lateralAvoidSide = nil
        return 0
    end

    local leftH = _sampleSideClearance(px, py, pz, facing, -1, gatherMode)
    local rightH = _sampleSideClearance(px, py, pz, facing, 1, gatherMode)
    -- nil = no real terrain found on that side = fully open = best score.
    local veryOpen = pz - 1000
    local leftScore = leftH or veryOpen
    local rightScore = rightH or veryOpen

    local nowL = GetTime()
    local committed = self._lateralAvoidSide
    local committedUntil = self._lateralAvoidCommitUntil or 0
    local chosen

    if committed and nowL < committedUntil then
        -- Hysteresis: keep the committed side unless the OTHER side is
        -- clearer by more than the margin (prevents flip-flopping).
        local committedScore = (committed < 0) and leftScore or rightScore
        local otherScore = (committed < 0) and rightScore or leftScore
        if (committedScore - otherScore) > cfg.LATERAL_AVOID_MARGIN then
            chosen = -committed
        else
            chosen = committed
        end
    else
        if abs(leftScore - rightScore) < cfg.LATERAL_AVOID_MARGIN then
            -- Neither side is clearly better -- a long ridge with no good way
            -- around. No strong lateral opinion; let the normal climb-over
            -- logic (the caller's default behavior) handle it.
            self._lateralAvoidSide = nil
            return 0
        end
        chosen = (leftScore < rightScore) and -1 or 1
    end

    if chosen ~= self._lateralAvoidSide then
        -- Fresh episode -- the stuck-climb/anti-wedge watchdogs give a new
        -- commitment a fair shot before conceding to climb-over/CRUISING.
        self._lateralAvoidStartTime = nowL
    end
    self._lateralAvoidSide = chosen
    self._lateralAvoidCommitUntil = nowL + cfg.LATERAL_AVOID_COMMIT_SECS
    self._lateralAvoidTried = true
    return chosen * cfg.LATERAL_AVOID_YAW
end

-- ============================================================
-- Altitude management: reactive terrain following with smooth transitions
--
-- Simple approach:
-- 1. Scan nearby terrain (sphere scan, proven working)
-- 2. Target altitude = nearby terrain + buffer
-- 3. Lerp UP fast (safety), lerp DOWN slow (smooth descent)
-- 4. Near destination, blend toward dest altitude
-- No pre-planned profiles. Just follow the terrain smoothly.
-- ============================================================

-- ============================================================
-- Find open-air landing spot near destination
-- ============================================================
local function _findLandingSpot(destX, destY, destZ, scanAltitude)
    -- Check POI data first -- predefined landing spots are more reliable
    if AA.POI and AA.POI.FindNearest then
        local poi = AA.POI.FindNearest(destX, destY, destZ, 30)
        if poi and poi.indoor and poi.land then
            _log("POI '%s' is indoor, using predefined landing spot", poi.name)
            return poi.land.x, poi.land.y, poi.land.z, true
        end
    end

    local skyZ = scanAltitude or (destZ + 80)
    local roofHit = _rayHit(destX, destY, skyZ, destX, destY, destZ)
    if not roofHit then
        -- Multi-layer scan: find the surface closest to destZ
        -- This handles overhangs by finding all surfaces and picking the right one
        local groundZ = _getSurfaceNearZ(destX, destY, skyZ, destZ)
        if abs(groundZ - destZ) > cfg.MAX_LAND_Z_DIFF then
            _log("Best surface %.0fz is %.0f from dest %.0fz, scanning layers",
                groundZ, abs(groundZ - destZ), destZ)
        end
        return destX, destY, groundZ, false
    end

    _log("Dest under cover, searching for open landing spot")

    local bestX, bestY, bestZ = nil, nil, nil
    local bestScore = 999
    for i = 0, cfg.LANDING_SEARCH_RAYS - 1 do
        local angle = (2 * pi / cfg.LANDING_SEARCH_RAYS) * i
        local probeX = destX + cos(angle) * cfg.LANDING_OFFSET
        local probeY = destY + sin(angle) * cfg.LANDING_OFFSET
        local probeZ = _getTerrainBelow(probeX, probeY, skyZ)

        local blocked = _rayHit(probeX, probeY, skyZ, probeX, probeY, probeZ)
        if not blocked then
            local wallHit = _rayHit(probeX, probeY, probeZ + 2, destX, destY, destZ + 2)
            local score = cfg.LANDING_OFFSET + (wallHit and 50 or 0)
            if score < bestScore then
                bestScore = score
                bestX, bestY, bestZ = probeX, probeY, probeZ
            end
        end
    end

    if bestX then
        return bestX, bestY, bestZ, true
    end

    -- Try closer
    for i = 0, cfg.LANDING_SEARCH_RAYS - 1 do
        local angle = (2 * pi / cfg.LANDING_SEARCH_RAYS) * i
        local half = cfg.LANDING_OFFSET * 0.5
        local probeX = destX + cos(angle) * half
        local probeY = destY + sin(angle) * half
        local probeZ = _getTerrainBelow(probeX, probeY, skyZ)
        if not _rayHit(probeX, probeY, skyZ, probeX, probeY, probeZ) then
            return probeX, probeY, probeZ, true
        end
    end

    local fbX = destX + cfg.LANDING_OFFSET
    local fbZ = _getTerrainBelow(fbX, destY, skyZ)
    return fbX, destY, fbZ, true
end

-- ============================================================
-- Validate a landing spot -- checks it's open air and at a sane
-- altitude relative to the destination terrain
-- ============================================================
local function _validateLandingSpot(landX, landY, landZ, destX, destY, destZ, scanAlt)
    local skyZ = scanAlt or (landZ + 100)
    -- Check open air above landing spot
    local roofHit = _rayHit(landX, landY, skyZ, landX, landY, landZ)
    if roofHit then
        _log("Landing spot (%.0f,%.0f,%.0f) has roof above, invalid", landX, landY, landZ)
        return false, "roof"
    end
    -- Check terrain height at landing -- is it on a cliff/roof far above dest?
    local destTerrainZ = _getTerrainBelow(destX, destY, skyZ)
    local landTerrainZ = _getTerrainBelow(landX, landY, skyZ)
    local zDiff = landTerrainZ - destTerrainZ
    if zDiff > cfg.MAX_LAND_Z_DIFF then
        _log("Landing spot %.0fz is %.0f yards above dest terrain %.0fz, too high", landTerrainZ, zDiff, destTerrainZ)
        return false, "too_high"
    end
    -- Overhang check: scan all surfaces at the landing XY
    -- If there are multiple layers and a lower one is closer to destZ, we're on an overhang
    local surfaces = _getAllSurfaces(landX, landY, skyZ)
    if #surfaces > 1 then
        -- Multiple surfaces = potential overhang
        local bestForDest = surfaces[1]
        for _, sz in ipairs(surfaces) do
            if abs(sz - destZ) < abs(bestForDest - destZ) then
                bestForDest = sz
            end
        end
        -- If the best surface for dest is NOT the one we'd land on (top), it's an overhang
        if abs(bestForDest - landZ) > 5 and abs(bestForDest - destZ) < abs(landZ - destZ) then
            _log("Overhang: landing %.0fz but dest wants %.0fz (surface at %.0fz). %d layers found",
                landZ, destZ, bestForDest, #surfaces)
            return false, "overhang"
        end
    end
    -- Walk-path check: can we trace from landing spot to dest without a wall?
    local pathHit = _rayHit(landX, landY, landZ + 2, destX, destY, destZ + 2)
    if pathHit then
        if abs(destZ - landZ) > cfg.MAX_LAND_Z_DIFF then
            _log("Landing (%.0fz) blocked from dest (%.0fz) with wall, overhang", landZ, destZ)
            return false, "overhang_blocked"
        end
    end
    return true, "ok"
end

-- ============================================================
-- Climb-vs-around cost model: given a forward collision ray that already hit
-- something at `fwdHitDist`, estimate how many yards of ASCENT (climbNeeded)
-- would be required to clear it. Casts extra forward rays at increasing
-- pitch above idealPitch (fixed 0.25rad steps, cheap/bounded), capped at
-- cfg.MAX_CLIMB_PITCH -- the smallest pitch whose ray MISSES is the "clear
-- angle", and climbNeeded is the vertical rise that angle represents over
-- the original hit distance. Returns a huge sentinel (effectively
-- "unclimbable within the cap") if nothing up to cfg.MAX_CLIMB_PITCH clears.
-- Callers compare the result against cfg.CLIMB_OVER_MAX_YD (SetClimbOverMax).
-- Only called from inside _scanObstacles, which is already gated by the
-- caller's cfg.TERRAIN_CHECK_INTERVAL cadence -- this never adds per-frame
-- rays.
local function _estimateClimbNeeded(px, py, pz, idealFacing, idealPitch, fwdHitDist)
    local range = cfg.SCAN_RANGE
    local step = 0.25
    local pitch = idealPitch
    while pitch < cfg.MAX_CLIMB_PITCH - 0.001 do
        pitch = min(pitch + step, cfg.MAX_CLIMB_PITCH)
        local hCosP = cos(pitch)
        local px2 = px + cos(idealFacing) * hCosP * range
        local py2 = py + sin(idealFacing) * hCosP * range
        local pz2 = pz + sin(pitch) * range
        local hit = _rayHit(px, py, pz, px2, py2, pz2)
        if not hit then
            local dist = fwdHitDist or range
            return max(sin(pitch) * dist, 0)
        end
    end
    return 1e6 -- no clearing angle within the climb cap -- treat as unclimbable
end

-- ============================================================
-- Obstruction OCCUPANCY MATRIX + classification (cfg.OBS_MATRIX_*).
--
-- WHY: _forwardTerrainMatrix above fires 25 probes and returns ONE number,
-- the max terrain height. That answers "how high must I fly" and destroys
-- the SHAPE: a thin pillar with clear air either side and a broad mountain
-- wall produce an identical scalar. _scanObstacles' near-field left/right
-- rays are only +/-0.5rad at cfg.SCAN_RANGE, i.e. ~25yd of lateral reach --
-- so anything wider than that reads "no clear side" and the go-around
-- degenerates into a sidestep against something unsidesteppable. Observed
-- live 2026-08-01 in Eversong Woods (z=301 tgt=311, clr=0 fwdClr=0, hDist
-- FROZEN at 194 for minutes, "sidestepping, attempt 1/2" on repeat).
--
-- WHAT: finds where the forward traceline actually intercepts, then samples
-- an occupancy matrix CENTRED ON THAT INTERCEPT -- +/-100yd lateral,
-- +100/-60yd vertical -- keeping PER-CELL occupancy, not a scalar. Answers:
-- is there clear air left? right? above? below? and how far in each?
--
-- RESOLUTION -- justified, not guessed. A uniform 200x200 grid at 10yd
-- spacing is 441 TraceLines: ~30x the existing 15-ray scan, per throttled
-- tick, during flight. That would stutter. Instead each axis is walked as a
-- BOUNDARY-SEEKING LADDER and stops at the first clear rung, because
-- occupancy along an axis is effectively monotone (past the edge of a solid
-- it stays past it) -- so the three answers that actually drive a decision
-- (left-clear offset, right-clear offset, top-clear offset) fall out
-- without sampling the interior at all. Rungs are FINE near
-- cfg.CLIMB_OVER_MAX_YD (25yd), where over-vs-around flips, and COARSE
-- beyond, because precision out there changes no decision.
-- Measured in Eversong Woods 2026-08-01, 108 standing scans (36 headings x
-- 3 pitches), against a raw TraceLine cost of 0.060ms:
--   theoretical worst  24 rays  (nothing clear anywhere, every ladder run out)
--   measured worst     17 rays  1.07 ms
--   measured average    9 rays  0.50 ms
--   open sky            1 ray   0.06 ms  (intercept probe misses -- the common case)
-- vs 441 rays / ~26ms for the uniform 200x200 grid this replaces.
-- Downward rungs are clamped to the terrain surface at the intercept
-- (cfg.OBS_MATRIX_FLOOR_MARGIN): scanning underground is wasted rays.
--
-- COST MODEL: over = yards of climb needed; around = lateral offset x2 (out
-- and back); re-plan = cfg.OBS_MATRIX_REPLAN_COST, deliberately larger than
-- any finite manoeuvre so it is strictly the last resort. cfg.CLIMB_OVER_
-- MAX_YD is respected as the PREFERENCE boundary exactly as before: at or
-- under it, over always wins.
--
-- Called only from _scanObstacles' existing climb-vs-around branch (i.e.
-- only when a genuinely too-tall obstacle is already confirmed ahead), so
-- it inherits that path's cfg.TERRAIN_CHECK_INTERVAL throttle and adds ZERO
-- rays to open-sky cruising. Every ray individually pcall-guarded.
-- ============================================================
local function _obstacleMatrix(px, py, pz, facing, pitch)
    local prof = debugprofilestop
    local t0 = prof and prof() or 0
    local INF = 1e9
    local m = {
        kind = "clear", action = "none", side = 0,
        dist = nil, topYd = nil, leftYd = nil, rightYd = nil, underYd = nil,
        costOver = INF, costAround = INF, costReplan = cfg.OBS_MATRIX_REPLAN_COST,
        rays = 0, ms = 0,
    }
    pitch = pitch or 0
    local range = cfg.OBS_MATRIX_RANGE
    local depth = cfg.OBS_MATRIX_DEPTH
    local cosF, sinF = cos(facing), sin(facing)
    local cosP, sinP = cos(pitch), sin(pitch)
    local dirX, dirY, dirZ = cosF * cosP, sinF * cosP, sinP
    local perpX, perpY = -sinF, cosF

    -- 1. Locate the intercept. ONE ray. Open sky returns here.
    m.rays = 1
    local okC, hit = pcall(_rayHit, px, py, pz,
        px + dirX * range, py + dirY * range, pz + dirZ * range)
    if not okC or not hit then
        m.ms = prof and (prof() - t0) or 0
        return m
    end
    m.dist = hit
    local ix = px + dirX * hit
    local iy = py + dirY * hit
    local iz = pz + dirZ * hit

    -- 2. Terrain surface AT the intercept -- one ray, so the downward fan can
    --    be clamped instead of firing rays into solid ground.
    local floorZ
    m.rays = m.rays + 1
    local okF, fz = pcall(_getTerrainBelow, ix, iy, iz + 5)
    if okF then floorZ = fz end

    -- One matrix cell: is the air at (lat, vert) offset from the intercept
    -- clear all the way THROUGH it (hit + depth -- obstacles have depth, a
    -- probe stopping at the intercept plane proves nothing). A probe that
    -- errors reads as BLOCKED, which is the safe default.
    local function _cellClear(lat, vert)
        local vx = (ix + perpX * lat) - px
        local vy = (iy + perpY * lat) - py
        local vz = (iz + vert) - pz
        local len = (vx * vx + vy * vy + vz * vz) ^ 0.5
        if len < 1 then return false end
        local s = (hit + depth) / len
        m.rays = m.rays + 1
        local okR, h = pcall(_rayHit, px, py, pz, px + vx * s, py + vy * s, pz + vz * s)
        return (okR and h == nil) or false
    end

    -- 3. UP ladder: lowest rung with clear air. A top only counts if it is
    --    BROAD enough to actually fly across -- confirm +/-CONFIRM_LAT, or
    --    keep climbing (a narrow ledge is not a top).
    local ups = cfg.OBS_MATRIX_VERT_UP
    for i = 1, #ups do
        local v = ups[i]
        if _cellClear(0, v)
                and _cellClear(-cfg.OBS_MATRIX_CONFIRM_LAT, v)
                and _cellClear(cfg.OBS_MATRIX_CONFIRM_LAT, v) then
            m.topYd = v
            break
        end
    end

    -- 4. DOWN ladder, clamped to the terrain surface. Recorded for telemetry
    --    /diagnosis only -- diving under geometry near the ground is how you
    --    wedge, so it is deliberately not an action.
    local downs = cfg.OBS_MATRIX_VERT_DOWN
    for i = 1, #downs do
        local v = downs[i]
        if floorZ and (iz - v) < (floorZ + cfg.OBS_MATRIX_FLOOR_MARGIN) then break end
        if _cellClear(0, -v) then m.underYd = v break end
    end

    -- 5. LATERAL ladders, each walked outward to the first clear rung.
    local lats = cfg.OBS_MATRIX_LAT
    for i = 1, #lats do
        if _cellClear(-lats[i], 0) then m.leftYd = lats[i] break end
    end
    for i = 1, #lats do
        if _cellClear(lats[i], 0) then m.rightYd = lats[i] break end
    end

    -- 6. Confirm the CHEAPER side vertically: a single clear ray can be a
    --    doorway/arrow-slit, not a way past. Only the side we would actually
    --    use is confirmed -- confirming both would cost rays for an answer
    --    nothing reads.
    local bestSign, bestLat
    if m.leftYd and (not m.rightYd or m.leftYd <= m.rightYd) then
        bestSign, bestLat = -1, m.leftYd
    elseif m.rightYd then
        bestSign, bestLat = 1, m.rightYd
    end
    if bestLat then
        local cv = cfg.OBS_MATRIX_CONFIRM_VERT
        if not (_cellClear(bestSign * bestLat, cv) or _cellClear(bestSign * bestLat, -cv)) then
            if bestSign < 0 then m.leftYd = nil else m.rightYd = nil end
        end
    end

    -- 7. Cost and classify.
    if m.topYd and m.topYd <= cfg.OBS_MATRIX_CLIMB_MAX_YD then m.costOver = m.topYd end
    local latYd
    if m.leftYd and m.rightYd then
        latYd = min(m.leftYd, m.rightYd)
    else
        latYd = m.leftYd or m.rightYd
    end
    if latYd then
        m.side = (m.leftYd == latYd) and -1 or 1
        m.costAround = latYd * 2 -- out and back
    end

    if m.costOver <= cfg.CLIMB_OVER_MAX_YD then
        -- Preference boundary preserved exactly: at or under SetClimbOverMax,
        -- climbing over always wins, same as before this matrix existed.
        m.kind = (latYd and latYd <= cfg.OBS_MATRIX_THIN_YD) and "thin" or "wall"
        m.action = "over"
    elseif m.costAround < INF and m.costAround <= m.costOver then
        m.kind = (latYd <= cfg.OBS_MATRIX_THIN_YD) and "thin" or "broad"
        m.action = "around"
    elseif m.costOver < INF then
        -- Broad, no clear side, but a reachable top: climbing is the only
        -- finite option. Taller than SetClimbOverMax, so it is chosen only
        -- because around costs infinity -- never in preference to a side.
        m.kind = "wall"
        m.action = "over"
        m.side = 0
    else
        -- No side within +/-100yd, no top within reach. This is the Eversong
        -- case. Sidestepping cannot solve it -- abort the leg and let
        -- navigation re-plan.
        m.kind = "blocked"
        m.action = "replan"
        m.side = 0
    end

    m.ms = prof and (prof() - t0) or 0
    return m
end

-- Compact one-line rendering of a matrix result, for telemetry and for
-- calling by hand from a standing position to prove the classifier.
local function _obstacleMatrixStr(m)
    if not m then return "-" end
    return ("%s/%s d=%s top=%s L=%s R=%s U=%s cO=%s cA=%s rays=%d %.2fms"):format(
        m.kind, m.action,
        m.dist and ("%.0f"):format(m.dist) or "-",
        m.topYd and ("%.0f"):format(m.topYd) or "-",
        m.leftYd and ("%.0f"):format(m.leftYd) or "-",
        m.rightYd and ("%.0f"):format(m.rightYd) or "-",
        m.underYd and ("%.0f"):format(m.underYd) or "-",
        (m.costOver < 1e9) and ("%.0f"):format(m.costOver) or "inf",
        (m.costAround < 1e9) and ("%.0f"):format(m.costAround) or "inf",
        m.rays or 0, m.ms or 0)
end

-- Exposed on flight's OWN ray helper (AA.FlightLidar -- not a third helper,
-- and deliberately not V2's separate AA.Lidar module) so the matrix can be
-- called by hand from a standing position to verify the classifier against
-- real geometry without flying.
AA.FlightLidar.Matrix    = _obstacleMatrix
AA.FlightLidar.MatrixStr = _obstacleMatrixStr

-- ============================================================
-- Obstacle scanner -- scans in the IDEAL direction (toward dest)
-- Returns a DESIRED yaw and pitch offset to avoid obstacles, plus urgency,
-- a 4th value `climbOverSuppressed` (true when a tall/steep obstacle was
-- steered-around instead of climbed-over, see cfg.CLIMB_OVER_MAX_YD), and
-- a 5th value `fwdHit` -- the raw forward-ray hit distance (or nil, open)
-- at (idealFacing, idealPitch), reused by CLIMBING's reactive steep-climb
-- (cfg.CLIMB_REACTIVE_MAX_PITCH) instead of casting a duplicate ray -- and
-- a 6th value `obsM`, the _obstacleMatrix classification (or nil when no
-- too-tall obstacle was found, in which case the matrix never fired and
-- cost nothing).
-- Does NOT accumulate -- returns fresh values each call.
-- ============================================================
local function _scanObstacles(px, py, pz, idealFacing, idealPitch)
    -- Cast 5 key rays in the ideal flight direction
    local range = cfg.SCAN_RANGE
    local hCos = cos(idealPitch)

    -- Forward ray
    local fwdX = px + cos(idealFacing) * hCos * range
    local fwdY = py + sin(idealFacing) * hCos * range
    local fwdZ = pz + sin(idealPitch) * range
    local fwdHit = _rayHit(px, py, pz, fwdX, fwdY, fwdZ)

    -- If nothing ahead, no avoidance needed
    if not fwdHit then
        -- Just check terrain clearance
        local terrainZ = _getTerrainBelow(px, py, pz)
        local clearance = pz - terrainZ
        if clearance < cfg.MIN_CLEARANCE then
            return 0, 0.25, 0.3 -- pitch up gently
        end
        return 0, 0, 0
    end

    -- Something ahead -- figure out which way to go
    local proximity = 1.0 - (fwdHit / range)
    local urgency = proximity

    -- Check left and right to decide which way to steer
    local checkAngle = 0.5 -- ~30 degrees
    local leftX = px + cos(idealFacing - checkAngle) * hCos * range
    local leftY = py + sin(idealFacing - checkAngle) * hCos * range
    local leftZ = pz + sin(idealPitch) * range
    local leftHit = _rayHit(px, py, pz, leftX, leftY, leftZ)

    local rightX = px + cos(idealFacing + checkAngle) * hCos * range
    local rightY = py + sin(idealFacing + checkAngle) * hCos * range
    local rightZ = pz + sin(idealPitch) * range
    local rightHit = _rayHit(px, py, pz, rightX, rightY, rightZ)

    -- Check up
    local upX = px + cos(idealFacing) * cos(idealPitch + 0.4) * range
    local upY = py + sin(idealFacing) * cos(idealPitch + 0.4) * range
    local upZ = pz + sin(idealPitch + 0.4) * range
    local upHit = _rayHit(px, py, pz, upX, upY, upZ)

    local yawTarget = 0
    local pitchTarget = 0

    -- Yaw: steer toward the clearer side
    local leftClear = leftHit and (range - leftHit) or range
    local rightClear = rightHit and (range - rightHit) or range

    if not leftHit and rightHit then
        yawTarget = -cfg.MAX_YAW_OFFSET * proximity  -- steer left
    elseif not rightHit and leftHit then
        yawTarget = cfg.MAX_YAW_OFFSET * proximity   -- steer right
    elseif leftHit and rightHit then
        -- Both blocked -- pick the one with more room, or go up
        if leftClear < rightClear then
            yawTarget = cfg.MAX_YAW_OFFSET * proximity
        else
            yawTarget = -cfg.MAX_YAW_OFFSET * proximity
        end
    else
        -- Both clear but center blocked -- pick left by default
        yawTarget = -cfg.MAX_YAW_OFFSET * 0.5 * proximity
    end

    -- Pitch: prefer going up over obstacles (unless up is also blocked)
    if not upHit then
        pitchTarget = cfg.MAX_PITCH_OFFSET * proximity  -- go over it
    else
        pitchTarget = 0  -- can't go up, rely on yaw steering
    end

    -- Climb-vs-around cost model: everything above is the ORIGINAL
    -- climb-over-preferring logic, left completely untouched. Only when the
    -- forward obstacle needs MORE than cfg.CLIMB_OVER_MAX_YD of ascent to
    -- clear (tall pillar / cliff face, not a small berm/rise) do we override
    -- the climb-over decision above with a go-around. This guarantees
    -- obstacles <= CLIMB_OVER_MAX_YD behave IDENTICALLY to before. Gated on
    -- cfg.LATERAL_AVOID_ENABLED (SetLateralAvoid) -- same master toggle
    -- documented at the call sites as controlling ALL lateral dodging; when
    -- the user disables it, this new go-around feature falls back to the
    -- original climb-over-only behavior too.
    local climbOverSuppressed = false
    local obsM = nil
    if cfg.LATERAL_AVOID_ENABLED then
        local climbNeeded = _estimateClimbNeeded(px, py, pz, idealFacing, idealPitch, fwdHit)
        if climbNeeded > cfg.CLIMB_OVER_MAX_YD then
            climbOverSuppressed = true
            pitchTarget = 0 -- suppress the climb; turn instead of grinding up it

            -- Occupancy MATRIX (see _obstacleMatrix): the left/right rays
            -- above only reach ~25yd laterally, so "both sides blocked" from
            -- them means nothing about the real shape -- and acting on it is
            -- what produced the endless sidestep. Sample the shape properly
            -- (+/-100yd lateral, +100/-60yd vertical around the intercept)
            -- and let the SAME climb-vs-around cost model choose, rather than
            -- forking a second decision path. This is the only call site;
            -- it is reached only with a confirmed too-tall obstacle ahead,
            -- at the caller's cfg.TERRAIN_CHECK_INTERVAL cadence.
            local okM, mm = pcall(_obstacleMatrix, px, py, pz, idealFacing, idealPitch)
            obsM = okM and mm or nil

            if obsM and obsM.action == "over" then
                -- Broad obstruction WITH a reachable top: climbing is the
                -- cheaper (or only) option. Un-suppress the climb -- grinding
                -- sideways along a wall is exactly the failure being fixed.
                climbOverSuppressed = false
                pitchTarget = cfg.MAX_PITCH_OFFSET * proximity
                yawTarget = 0
            elseif obsM and obsM.action == "around" and obsM.side ~= 0 then
                -- Matrix found real clear air to one side, possibly well
                -- outside the +/-25yd the near rays can see. Commit hard.
                yawTarget = (obsM.side > 0) and cfg.MAX_YAW_OFFSET or -cfg.MAX_YAW_OFFSET
            elseif obsM and obsM.action == "replan" then
                -- No side within +/-100yd, no top within reach. Sidestepping
                -- CANNOT solve this. Steer nowhere and let the wedge watchdog
                -- (which honours this verdict) abort the leg for a re-plan.
                yawTarget = 0
            elseif not leftHit or not rightHit then
                -- At least one side genuinely open -- strong turn toward it,
                -- the actual go-around fix (overrides the climb-over yaw
                -- pick above, which was scaled by proximity and weaker).
                if not leftHit and rightHit then
                    yawTarget = -cfg.MAX_YAW_OFFSET
                elseif not rightHit and leftHit then
                    yawTarget = cfg.MAX_YAW_OFFSET
                else
                    -- both sides open (narrow obstacle dead ahead) -- pick left
                    yawTarget = -cfg.MAX_YAW_OFFSET
                end
            end
            -- else (matrix unavailable AND both near rays blocked): the
            -- original box-canyon fall-through -- keep the "more room"
            -- yawTarget picked above and let the progress-based stuck-climb/
            -- anti-wedge watchdogs decide. Only reachable now if the matrix
            -- itself errored out, since it always yields one of the three
            -- verdicts above.
        end
    end

    -- Terrain clearance override
    local terrainZ = _getTerrainBelow(px, py, pz)
    local clearance = pz - terrainZ
    if clearance < cfg.MIN_CLEARANCE then
        pitchTarget = max(pitchTarget, 0.3)
        urgency = max(urgency, 0.5)
    end

    return yawTarget, pitchTarget, urgency, climbOverSuppressed, fwdHit, obsM
end

-- ============================================================
-- Open-sky check: is there a clear, ceiling-free column above a point?
-- Used before ANY ground->air takeoff/relaunch (initial StartFlight AND the
-- post-gather instant relaunch) so we never try to climb straight into a
-- roof/overhang -- falls back to walking out to open sky first instead.
-- ============================================================
local function _openSkyAbove(x, y, z, checkDist)
    checkDist = checkDist or 100
    -- TraceLine is an NN read: called directly through Host, not Unlock. Missing = not known open.
    if type(Host.TraceLine) ~= "function" then return false end
    local hitX = Host.TraceLine(x, y, z + 1.0, x, y, z + checkDist, cfg.TRACE_FLAGS)
    return not hitX
end

-- ============================================================
-- Ceiling egress search (gather/flythrough/flight-form only): find the
-- NEAREST point with open sky overhead, bounded to cfg.CEILING_EGRESS_
-- SEARCH_DIST, instead of blindly walking toward the (possibly far, or
-- itself still-covered) real destination and hoping open sky appears
-- along the way. The direction straight at the real destination is tried
-- FIRST at each ring, so the common case -- finished a gather, the next
-- node is a few yards away and already in the open -- just walks straight
-- there. Returns nil (no candidate within the bound) if nothing opens up,
-- so the caller can abort the leg cleanly instead of wandering forever.
-- ============================================================
local function _findCeilingEgress(px, py, pz, destX, destY)
    local destFacing = atan2(destY - py, destX - px)
    local rings = max(1, math.floor(cfg.CEILING_EGRESS_SEARCH_DIST / cfg.CEILING_EGRESS_SEARCH_STEP))
    local dirs = cfg.CEILING_EGRESS_DIRECTIONS
    for ring = 1, rings do
        local dist = ring * cfg.CEILING_EGRESS_SEARCH_STEP
        for i = 0, dirs - 1 do
            local angle = destFacing + (2 * pi * i / dirs)
            local cx = px + cos(angle) * dist
            local cy = py + sin(angle) * dist
            local cz = _getTerrainBelow(cx, cy, pz + 50)
            if _openSkyAbove(cx, cy, cz, 100) then
                return cx, cy, cz, dist
            end
        end
    end
    return nil
end

-- ============================================================
-- State management
-- ============================================================
function Flight:_setState(newState, extra)
    local old = self._state
    self._state = newState
    self._stateTimer = 0
    self._steerYawOffset = 0
    self._steerPitchOffset = 0
    _logState(old, newState, extra)
end

-- ============================================================
-- Node-commit lock: once a real gather node-dive leg is underway
-- (self._nodeCommitted, set below the moment a genuine gather+non-
-- flythrough call starts), a LATE-arriving flythrough-only retarget must
-- never be allowed to silently steer the aircraft back to the far route
-- waypoint. Root cause this fixes: Navigation:MoveTo resolves flight
-- start ASYNCHRONOUSLY (via _ensureMounted's callback) -- when a node is
-- detected mid-flythrough-cruise, the plugin's divert issues a FRESH
-- MoveTo (gather=true, flythrough=false) while the route leg's own
-- earlier MoveTo call may still have a pending async callback in flight.
-- If that stale callback's StartFlight(routeWaypoint, flythrough=true)
-- lands AFTER the divert's StartFlight(node, gather=true), it silently
-- re-targets self._destX/Y back to the far waypoint -- the aircraft then
-- flies toward neither the node nor a stable point (CRUISING hDist
-- oscillating ~221-240yd for 30s+ observed in-game), and the plugin,
-- which already believes it committed to the node, waits forever. A
-- genuine node-dive call (opts.gather and not opts.flythrough) is NEVER
-- blocked -- it always wins and (re-)commits, including to a different
-- node on a legitimate re-approach.
-- ============================================================
-- Baneto trick: INSTANT Dragonriding pitch. Setting advFlyKeyboard{Min,Max}PitchFactor
-- high kills the pitch momentum/glide, so our SetPitch commands take effect crisply
-- instead of the mount gliding past the target -- the root cause of the gather-dive
-- overshoot/deflect/circle jank we've been patching symptom-by-symptom. Set ONCE per
-- session (CVars persist across /reload). Gated by nav.instant_flight_pitch (default ON);
-- factor nav.advfly_pitch_factor (default 10, Baneto's value; higher = snappier).
-- NOTE: this also makes MANUAL flying feel snappier while set (turn it off to restore).
local _instantPitchSet = false
local function _ensureInstantFlightPitch()
    if _instantPitchSet then return end
    _instantPitchSet = true
    if AA.Config and AA.Config:Get("nav.instant_flight_pitch") == false then return end
    local factor = tonumber(AA.Config and AA.Config:Get("nav.advfly_pitch_factor")) or 10
    local ok = pcall(function()
        Host.Unlock(Host.SetCVar, "advFlyKeyboardMinPitchFactor", factor)
        Host.Unlock(Host.SetCVar, "advFlyKeyboardMaxPitchFactor", factor)
    end)
    -- No bare RunMacroText("/console ...") fallback: from engine code it is
    -- ADDON_ACTION_FORBIDDEN (taint audit 2026-11-30). If Unlock refused, skip it.
    if not ok and AA.Log then
        AA.Log:Debug("Flight", "Instant Dragonriding pitch skipped: Unlock(SetCVar) failed")
        return
    end
    if AA.Log then AA.Log:Debug("Flight", "Instant Dragonriding pitch enabled (advFly pitch factor=%s)", tostring(factor)) end
end

function Flight:StartFlight(x, y, z, opts)
    -- Belt-and-suspenders guard: never engage the flight state machine toward
    -- (0,0,0) for a gather/flythrough leg -- a garbage live-position read
    -- upstream (e.g. a node's ObjectManager position momentarily reading
    -- (0,0,0)) has no business becoming a real flight destination; chasing
    -- it would send the bot thousands of yards toward the map origin.
    -- Navigation:MoveTo already refuses to call StartFlight with a bad dest
    -- (the primary/secondary fix), this is a second backstop in case
    -- StartFlight is ever invoked directly.
    if x == 0 and y == 0 and z == 0 and opts and (opts.gather or opts.flythrough) then
        AA.Log:Warn("Flight", "StartFlight refused: destination (0,0,0) looks like a bad position read, not a real target (gather=%s flythrough=%s)",
            tostring(opts.gather), tostring(opts.flythrough))
        return
    end
    -- On a taxi flight path: never try to take off (the "Takeoff timeout ->
    -- falling back to ground path" spam when a script runs mid-flight). Hold
    -- until landed; the caller re-ticks and we resume normally afterward.
    if AA.IsOnTaxi() then
        AA.Log:Debug("Flight", "StartFlight held: on a taxi flight path, waiting until landed")
        return
    end
    _ensureInstantFlightPitch()
    local incomingIsNodeDive = (opts and opts.gather) and not (opts and opts.flythrough)
    local incomingIsFlythrough = (opts and opts.flythrough) and not (opts and opts.gather)
    if self._nodeCommitted and self._state ~= "GROUNDED" and incomingIsFlythrough then
        AA.Log:Debug("Flight",
            "StartFlight: node commit active (dest %.0f,%.0f,%.0f), ignoring stale flythrough retarget to %.0f,%.0f,%.0f",
            self._destX or 0, self._destY or 0, self._destZ or 0, x, y, z)
        return
    end
    self._nodeCommitted = incomingIsNodeDive
    -- Approach-flavor RNG (see GATHER_OVERHEAD / cfg.GATHER_SMOOTH_DIVE_PITCH_CAP):
    -- rolled ONCE per genuine node commit, never per-tick, and only ever
    -- read while self._nodeCommitted is true -- a stale value from a prior
    -- node can't leak into a later commit's dive because it's re-rolled
    -- right here every time incomingIsNodeDive is true (including a
    -- legitimate re-approach to a different node, see the node-commit-lock
    -- comment above), and cleared on Stop/_abortGrounded.
    if incomingIsNodeDive then
        self._approachSnap = (math.random(1, 10) % 2 == 0)
    else
        self._approachSnap = nil
    end

    self._static = (opts and opts.static) and true or false   -- ghost/no-mount flight
    -- Gather mode (herb/mining): land ON the node, dive steeply. Only ever set by
    -- Navigation when the caller explicitly requests it (opts.gather) -- normal
    -- travel/questing flight never passes this and is completely unaffected.
    self._gather = (opts and opts.gather) and true or false
    -- Flythrough (no-land line cruise): per-call only (opts.flythrough, threaded
    -- from Navigation). Implies the gather LOW skim-altitude cruise profile even
    -- when opts.gather isn't also set, but NEVER lands -- see CRUISING/APPROACHING
    -- below, both gated on self._flythrough. self._flythroughArrived dedups the
    -- arrival callback per destination (reset here, on Stop, and whenever a new
    -- StartFlight targets a fresh point).
    self._flythrough = (opts and opts.flythrough) and true or false
    self._flythroughArrived = false
    -- Flight-FORM override (Druid Travel Form 783): per-call only (opts.flightForm,
    -- threaded from Navigation's opts.flightForm), never a global nav setting.
    -- Travel Form has no mount and no dragonriding spells -- propulsion is
    -- "hold Ascend to climb", identical to ghost/no-mount flight (self._static),
    -- so flight-form flight reuses that exact, already-tested state machine
    -- (TAKEOFF/CLIMBING/CRUISING/APPROACHING/DESCENDING all branch on _static).
    self._flightForm = (opts and opts.flightForm) or nil
    if self._flightForm then self._static = true end
    self._ascHeld = false
    -- Ground->air liftoff tracking (static/flight-form TAKEOFF tap-then-hold
    -- sequence -- see TAKEOFF below). Reset per flight so a fresh takeoff
    -- always re-measures its own ground level instead of reusing a stale one.
    self._takeoffGroundZ = nil
    self._lastJumpTap = nil
    self._flightFormRecastAt = nil
    self._gatherHaltCast = false
    self._overheadHaltCast = false
    -- Stuck-climb watchdog (see CLIMBING) -- reset per flight.
    self._climbLastZ = nil
    self._climbProgressTime = nil
    self._climbStuckExtensions = nil
    -- Non-gather travel deadlock guard (see CLIMBING) -- reset per flight.
    self._travelClimbLastZ = nil
    self._travelClimbProgressTime = nil
    -- Climb-boost re-cast tracking (see CLIMBING) -- reset per flight.
    self._climbBoostZ = nil
    self._climbBoostTime = nil
    self._lastClimbBoostTime = nil
    -- Wall-climb escalation grace window (see CRUISING) -- reset per flight.
    self._wallClimbSuppressUntil = nil
    -- Anti-wedge watchdog (see CRUISING/APPROACHING/DESCENDING) -- reset per flight.
    self._wedgeLastHDist = nil
    self._wedgeSinceTime = nil
    self._wedgeAttempts = nil
    self._wedgeClimbLastZ = nil
    self._wedgeClimbStallSince = nil
    self._wedgeAltErr = nil
    self._wedgeProgHDist = nil
    self._wedgeLastAvoidSide = nil
    self._wedgeEscapeUntil = nil
    self._wedgeEscapeFacing = nil
    self._wedgeEscapeClimb = nil
    self._wedgeEscapeAscentCast = nil
    self._wedgeEscapeArmedAt = nil
    self._wedgeGraceUntil = nil
    -- Lateral obstacle avoidance (see CLIMBING/CRUISING) -- reset per flight.
    self._lateralAvoidSide = nil
    self._lateralAvoidCommitUntil = nil
    self._lateralAvoidStartTime = nil
    self._lateralAvoidTried = nil
    -- Smooth-turning facing tracker (see _slewYaw) -- reset per flight; a
    -- fresh flight's first tick now seeds from the character's actual
    -- current facing and eases from there (no snap), including Route
    -- Mode's node-to-node StartFlight retargeting.
    self._slewFacing = nil
    -- Ceiling-egress budget (see the ceiling check below + CEILING_EGRESS):
    -- reset for a genuinely fresh call, but PRESERVED across our own
    -- internal "ceiling cleared, resume" re-entry (opts._ceilingResume) so
    -- a pathological clear/re-block flicker can't reset the anti-orbit
    -- time/distance bound over and over and loop forever.
    if not (opts and opts._ceilingResume) then
        self._egressStartTime = nil
        self._egressOriginX = nil
        self._egressOriginY = nil
    end
    self._destX = x
    self._destY = y
    self._destZ = z
    self._stateTimer = 0
    self._terrainCheckTimer = 0
    self._steerYawOffset = 0
    self._steerPitchOffset = 0
    self._climbOverSuppressed = false -- clear cross-leg staleness (refreshed each scan in CLIMBING)
    self._fwdMatrixHigh = nil -- clear cross-leg staleness (refreshed each throttled scan, see _forwardTerrainMatrix)
    self._obsMatrix = nil -- ditto for the occupancy matrix verdict (see _obstacleMatrix)
    self._obsMatrixAt = nil
    self._landX = nil
    self._landY = nil
    self._landZ = nil
    self._landingIsOffset = false
    self._groundPathReady = false
    self._groundPath = nil
    self._haltCast = false
    self._dismountForced = false
    self._lidarData = nil
    self._serverLandingPending = false
    self._serverLandingData = nil

    if self._gather then
        -- Land straight on the node -- skip the offset/covered-destination search
        -- entirely (that system is for indoor quest dests, not open-world nodes).
        -- Also skip the server-planned/local-landing-spot machinery below by
        -- pre-populating _landX/Y/Z so APPROACHING's "resolve once on entry"
        -- block (self._landX check) never triggers it.
        self._landX = x
        self._landY = y
        self._landZ = z
        self._landingIsOffset = false
    end

    local px, py, pz = Host.ObjectPosition(Host.Object("player"))
    if px then
        local terrainZ = _getTerrainBelow(px, py, pz)
        self._totalDist = ((x - px)^2 + (y - py)^2) ^ 0.5
        self._startX = px
        self._startY = py
        self._startZ = pz
        if self._gather or self._flythrough then
            -- Terrain-adaptive takeoff: climb to cruise height (terrain +
            -- cfg.GATHER_CRUISE_MARGIN) over the ground DIRECTLY below the player
            -- -- a real, BOUNDED cruise altitude, not a low skim and not an
            -- unbounded max() over whatever the scan found ahead (that's the
            -- CLIMBING-runaway bug -- see _gatherBoundedAlt). fanHigh (4th
            -- return) only allows a capped pop for a genuine obstacle.
            local okScan, _, _, _, fanHigh = pcall(_scanTerrainAhead,
                px, py, pz, atan2(y - py, x - px), x, y, true)
            self._targetAltitude = max(
                _gatherBoundedAlt(terrainZ, okScan and fanHigh or nil),
                terrainZ + cfg.GATHER_SKIM_FLOOR)
        else
            -- Initial target: just enough to clear nearby terrain, not the whole route
            self._targetAltitude = max(z + cfg.ALTITUDE_BUFFER, terrainZ + cfg.MIN_CLEARANCE)
        end
        -- Measured speed tracking
        self._lastPos = { x = px, y = py, z = pz }
        self._lastPosTime = GetTime()
        self._measuredSpeed = 0

        -- Request server-planned landing spot (async, arrives during flight).
        -- Skipped entirely in gather mode -- we already know the landing target
        -- (the node itself) and must not let an async callback overwrite the
        -- pre-set _landX/Y/Z with an offset/indoor landing spot mid-flight.
        -- Also skipped for flythrough -- it never lands, so a landing plan
        -- would just be wasted server work.
        -- AANav is the sole nav provider (the "nnav" GenerateLocalPath model
        -- was removed 2026-07-15), so this only needs to gate on AANavClient.
        if not self._gather and not self._flythrough and AA.AANavClient then
            self._serverLandingPending = true
            -- NOTE: pcall(Unlock, ...) prepends its ok boolean and shifted
            -- every return by one -- instanceId was actually capturing the 7th
            -- return (isDynamic), sending a garbage mapId to the landing
            -- planner. Call directly like every other GetInstanceInfo site.
            local instanceId = AA.GetMapID()
            local mapId = instanceId or 0
            AA.AANavClient:RequestPlanLanding(mapId, x, y, z, px, py, pz, function(data)
                self._serverLandingPending = false
                if data then
                    self._serverLandingData = data
                    AA.Log:Debug("Flight", "Server landing plan: indoor=%s found=%s dist=%.0f walkDist=%.0f approachAlt=%.0f",
                        tostring(data.indoor), tostring(data.found),
                        data.distance or 0, data.ground_path_dist or 0,
                        data.approach_altitude or 0)

                    if data.found and data.landing then
                        local landZ = data.landing[3] or data.landing_z
                        local zDiff = math.abs(landZ - z)
                        if zDiff > 40 then
                            AA.Log:Debug("Flight", "Server landing Z=%.0f is %.0fyd from dest Z=%.0f, rejecting (wrong level)",
                                landZ, zDiff, z)
                            self._serverLandingData = nil
                        else
                            self._landX = data.landing[1]
                            self._landY = data.landing[2]
                            self._landZ = landZ
                            self._landingIsOffset = data.indoor or false
                            if data.indoor then
                                AA.Log:Debug("Flight", "Server: dest is indoor, land at (%.0f,%.0f,%.0f) then walk %.0fyd",
                                    self._landX, self._landY, self._landZ, data.ground_path_dist or 0)
                            end
                        end
                    end
                end
            end)
        end
    else
        self._totalDist = 1000
        self._startX = x
        self._startY = y
        self._startZ = z
        self._targetAltitude = (self._gather or self._flythrough) and (z + cfg.GATHER_CRUISE_MARGIN) or (z + cfg.ALTITUDE_BUFFER)
        self._measuredSpeed = 0
    end

    -- Check for ceiling/overhang above player before attempting takeoff
    if px then
        local ceilHitX, ceilHitY, ceilHitZ
        if type(Host.TraceLine) == "function" then
            ceilHitX, ceilHitY, ceilHitZ = Host.TraceLine(px, py, pz + 1.0, px, py, pz + 100, cfg.TRACE_FLAGS)
        end
        if ceilHitX then
            local clearance = (ceilHitZ or pz) - pz
            local gatherScope = self._gather or self._flythrough or self._flightForm
            if gatherScope then
                -- Gather/flythrough/flight-form: search for the NEAREST open
                -- sky (bounded -- see _findCeilingEgress) and own the whole
                -- walk-out-then-resume sequence ourselves via CEILING_EGRESS
                -- below, instead of handing off to Navigation's
                -- _mountWhenOutdoors poll (dead code under the aanav
                -- provider -- never re-checked, so the old code either never
                -- resumed flight or resumed toward a stale/unrelated
                -- Navigation._destination -- the ~40s "orbits a far open-sky
                -- point" bug). We stay GROUNDED and keep walking until the
                -- ceiling is verifiably clear; only then do we ever take off.
                local egressX, egressY, egressZ, egressDist = _findCeilingEgress(px, py, pz, x, y)
                if not egressX then
                    AA.Log:Warn("Flight",
                        "Ceiling %.0fyd above, no open sky found within %.0fyd, aborting leg",
                        clearance, cfg.CEILING_EGRESS_SEARCH_DIST)
                    self:_abortGrounded("ceiling_no_egress")
                    return
                end
                AA.Log:Debug("Flight",
                    "Ceiling %.0fyd above, walking %.0fyd to nearest open sky before takeoff",
                    clearance, egressDist)
                self._egressStartTime = self._egressStartTime or GetTime()
                self._egressOriginX = self._egressOriginX or px
                self._egressOriginY = self._egressOriginY or py
                self._egressPollTimer = 0
                if AA.Navigation then
                    AA.Navigation._flightMode = false
                    -- Direct ClickToMove hop (Navigation:StartDirectHop, the
                    -- gather straight-shot primitive), NOT the full AANav
                    -- MoveTo -- a `path_blocked` navmesh response is exactly
                    -- the situation we're in when wedged under a ceiling, and
                    -- routing this ~15yd open-sky hop through the navmesh
                    -- session used to abort the whole leg INSTANTLY on that
                    -- error (real log: 1.7min livelock, re-triggered every 4s
                    -- by the gather watchdog). Navigation._callback still
                    -- holds the real gather leg's own failure callback at
                    -- this point (set back when the leg's original MoveTo was
                    -- issued) -- save/restore it around this transient hop so
                    -- it can't be clobbered by the hop's own completion, then
                    -- only _abortGrounded (below, or _updateCeilingEgress's
                    -- own 20s/100yd bound) ever actually fires it.
                    local navRef = AA.Navigation
                    local preservedCb = navRef._callback
                    navRef:StartDirectHop(egressX, egressY, egressZ, function(ok)
                        navRef._callback = preservedCb
                        -- self._state guard: if we're not still in
                        -- CEILING_EGRESS, something else already ended this
                        -- leg (e.g. _updateCeilingEgress's own 20s/100yd
                        -- bound already called _abortGrounded, which is what
                        -- delivered THIS callback in the first place, via
                        -- its stale-callback cleanup) -- don't re-abort an
                        -- already-aborted leg.
                        if ok == false and self._state == "CEILING_EGRESS" then
                            AA.Log:Warn("Flight",
                                "Ceiling egress: direct hop made no progress, aborting leg")
                            self:_abortGrounded("ceiling_egress_failed")
                        end
                    end, { owner = "travel", noFallback = true })
                end
                self:_setState("CEILING_EGRESS", ("egress to %.0f,%.0f (%.0fyd), resume dest %.0f,%.0f,%.0f"):format(
                    egressX, egressY, egressDist, x, y, z))
                return
            end

            -- Default (non-gather) behavior: unchanged -- walk toward the
            -- real destination and let Navigation's outdoors poll resume.
            AA.Log:Debug("Flight", "Ceiling %.0fyd above, walking out to open sky first", clearance)
            if AA.Navigation then
                AA.Navigation._flightMode = false
                AA.Navigation._mountWhenOutdoors = true
                AA.Navigation:_startAANavGround(x, y, z)
            end
            return
        end
    end

    self._egressStartTime = nil
    self._egressOriginX = nil
    self._egressOriginY = nil
    if not self._static then self:_initCharges() end

    -- ============================================================
    -- Recover Vigor takeoff gate (nav.recover_vigor, default OFF/false):
    -- gated on self._state == "GROUNDED" so this ONLY ever applies to a
    -- genuine ground->air launch, never a mid-flight retarget (Route
    -- Mode/flythrough call StartFlight again while already airborne --
    -- self._state is CLIMBING/CRUISING/etc there, isFlying is already
    -- true, and TAKEOFF's own isFlying check would skip straight to
    -- CLIMBING anyway; holding those grounded would be a bug, not a
    -- feature). When enabled, hold on the ground until Surge Forward
    -- (>=2), Skyward Ascent (>=2) and Second Wind (>=1) charges have
    -- regenerated, so the bot never launches on empty vigor and stalls/
    -- falls mid-climb (an obvious "bot" tell). pcall-guarded; a nil/
    -- unreadable charge is treated as NOT ready (fail closed -- never
    -- launch on a bad read). Charges seed to max in _initCharges just
    -- above, so a character that isn't actually vigor-limited (plain
    -- flying mount, ghost/static, flight form) always reads ready
    -- immediately here -- the gate only ever holds a genuinely
    -- vigor-drained dragonriding launch. Re-checked every Flight:update
    -- tick while GROUNDED (see _updateVigorWait) until ready, then
    -- proceeds to the exact same TAKEOFF below.
    -- ============================================================
    if AA.Config:Get("nav.recover_vigor") == true and self._state == "GROUNDED" then
        local ready = false
        pcall(function()
            local surge = self:_getTrackedCharges(SPELLS.SURGE_FORWARD)
            local ascent = self:_getTrackedCharges(SPELLS.SKYWARD_ASCENT)
            local second = self:_getTrackedCharges(SPELLS.SECOND_WIND)
            ready = (type(surge) == "number" and surge >= 2)
                and (type(ascent) == "number" and ascent >= 2)
                and (type(second) == "number" and second >= 1)
        end)
        if not ready then
            self._vigorWaitPending = true
            self._vigorWaitLogTime = self._vigorWaitLogTime or 0
            self:_setState("GROUNDED", "recover_vigor_wait")
            return
        end
    end
    self._vigorWaitPending = nil

    self:_setState("TAKEOFF", ("dest: %.0f, %.0f, %.0f"):format(x, y, z))
end

-- Static (ghost) propulsion: no mount, no vigor -- hold Ascend (space) to climb
-- toward the controller's computed target altitude, release to level off/descend.
-- Forward motion is the persistent MoveForwardStart set at takeoff; SetPitch
-- (done by each state) angles the climb/dive the same as dragonriding. This is
-- the ONLY propulsion difference between ghost flight and dragonriding -- all the
-- pathing/terrain-following/server-landing/draw is shared.
function Flight:_staticThrust(pz)
    local ta = self._targetAltitude or pz
    if pz < ta - 3 then
        if not self._ascHeld then
            pcall(function() Host.Unlock(Host.JumpOrAscendStart) end)
            self._ascHeld = true
        end
    elseif self._ascHeld then
        pcall(function() Host.Unlock(Host.AscendStop) end)
        self._ascHeld = false
    end
end

function Flight:Stop()
    -- Recover Vigor: an explicit Stop always cancels a pending wait, even
    -- though self._state is already "GROUNDED" during one (the guard below
    -- otherwise no-ops on GROUNDED, same as every other GROUNDED substate).
    -- No-op when the wait was never active (nav.recover_vigor off/unused).
    self._vigorWaitPending = nil
    if self._state ~= "GROUNDED" then
        Host.Unlock(Host.MoveForwardStop)
        if self._ascHeld then pcall(function() Host.Unlock(Host.AscendStop) end); self._ascHeld = false end
        self:_setState("GROUNDED", "stopped")
        self._gather = false
        self._flythrough = false
        self._flythroughArrived = false
        self._nodeCommitted = false
        self._approachSnap = nil
        self._flightForm = nil
        self._landX = nil
        self._landY = nil
        self._landZ = nil
        self._landingIsOffset = false
        self._groundPathReady = false
        self._groundPath = nil
        self._haltCast = false
        self._gatherHaltCast = false
        self._overheadHaltCast = false
        self._takeoffGroundZ = nil
        self._lastJumpTap = nil
        self._flightFormRecastAt = nil
        self._climbLastZ = nil
        self._climbProgressTime = nil
        self._climbStuckExtensions = nil
        self._travelClimbLastZ = nil
        self._travelClimbProgressTime = nil
        self._climbBoostZ = nil
        self._climbBoostTime = nil
        self._lastClimbBoostTime = nil
        self._wallClimbSuppressUntil = nil
        self._wedgeLastHDist = nil
        self._wedgeSinceTime = nil
        self._wedgeAttempts = nil
        self._wedgeClimbLastZ = nil
        self._wedgeClimbStallSince = nil
        self._wedgeAltErr = nil
        self._wedgeProgHDist = nil
        self._wedgeLastAvoidSide = nil
        self._wedgeEscapeUntil = nil
        self._wedgeEscapeFacing = nil
        self._wedgeEscapeClimb = nil
        self._wedgeEscapeAscentCast = nil
        self._wedgeEscapeArmedAt = nil
        self._wedgeGraceUntil = nil
        self._lateralAvoidSide = nil
        self._lateralAvoidCommitUntil = nil
        self._lateralAvoidStartTime = nil
        self._lateralAvoidTried = nil
        self._slewFacing = nil
        self._approachEntryZ = nil
        self._approachEntryDist = nil
        self._lastFanData = nil
        self._lidarData = nil
        self._serverLandingPending = false
        self._serverLandingData = nil
    end
end

function Flight:IsActive()
    -- Recover Vigor wait counts as active even though self._state is
    -- "GROUNDED" during it, so an external Stop() (Nav:Stop's
    -- IsActive()-gated call, in particular) still reaches Flight:Stop()
    -- and cancels the wait instead of leaving a stale pending takeoff that
    -- would otherwise fire later toward a destination the caller already
    -- abandoned. self._vigorWaitPending is only ever true while the
    -- feature is on and actively waiting, so this is a no-op (nil == true
    -- is false) on the default-off path.
    return self._state ~= "GROUNDED" or self._vigorWaitPending == true
end

-- Actively diving/braking onto a gather node (GATHER_OVERHEAD's committed
-- dive, or the DESCENDING leg that follows it). Callers use this to avoid
-- redirecting the aircraft mid-descent -- an external re-issue that lands on
-- the "short hop -> plain ground MoveTo" branch is horizontal-only and will
-- false-report "arrived" while still yards above the node, forcing
-- Flight:Stop() (state -> GROUNDED) while the character is still airborne.
function Flight:IsDescendingToNode()
    return self._state == "DESCENDING" or self._state == "GATHER_OVERHEAD"
end

-- ============================================================
-- Abort the current leg cleanly from a grounded/egress state (ceiling
-- egress found no candidate at all, or couldn't clear one within its
-- time/distance bound). Mirrors the airborne WEDGE-abort pattern (state
-- -> GROUNDED FIRST so Navigation:Stop() below can't recurse back into
-- Flight:Stop(), then release Navigation and fire the leg callback with
-- failure) so the caller (route/gather orchestration) is never left
-- hanging waiting on a callback that would otherwise never come.
-- ============================================================
function Flight:_abortGrounded(reason)
    pcall(Host.Unlock, Host.MoveForwardStop)
    if self._ascHeld then pcall(function() Host.Unlock(Host.AscendStop) end); self._ascHeld = false end
    self:_setState("GROUNDED", reason)
    local navRef = AA.Navigation
    if navRef then
        navRef._flightMode = false
        navRef._mountPending = false
        navRef._mountWhenOutdoors = false
        local cb = navRef._callback
        navRef:Stop()
        if cb then cb(false) end
    end
    self._gather = false
    self._flythrough = false
    self._flythroughArrived = false
    self._nodeCommitted = false
    self._approachSnap = nil
    self._flightForm = nil
    self._landX = nil
    self._landY = nil
    self._landZ = nil
    self._landingIsOffset = false
    self._groundPathReady = false
    self._groundPath = nil
    self._haltCast = false
    self._gatherHaltCast = false
    self._overheadHaltCast = false
    self._takeoffGroundZ = nil
    self._lastJumpTap = nil
    self._flightFormRecastAt = nil
    self._wedgeClimbLastZ = nil
    self._wedgeClimbStallSince = nil
    self._wedgeAltErr = nil
    self._wedgeProgHDist = nil
    -- The escape is a facing override, not a held key, so there is nothing to
    -- release -- but it must not survive the leg that started it, or the next
    -- leg begins pointed 180 degrees away from where it is going.
    self._ceilBacking = false
    self._ceilEscapeFacing = nil
    self._ceilPinSince = nil
    self._ceilBackSince = nil
    self._ceilLogged = false
    self._wallPinCycles = 0
    self._travelClimbLastZ = nil
    self._travelClimbProgressTime = nil
    self._egressStartTime = nil
    self._egressOriginX = nil
    self._egressOriginY = nil
end

-- ============================================================
-- CEILING_EGRESS tick: walking on the ground toward the nearest open-sky
-- candidate found by _findCeilingEgress. Polled at cfg.CEILING_EGRESS_POLL
-- (not every frame -- TraceLine-above-player is cheap but no need to hammer
-- it). Two things end this state:
--   1) Open sky confirmed above the player's CURRENT live position -> stop
--      the ground walk and resume the REAL destination (self._destX/Y/Z,
--      unchanged this whole time) via a fresh StartFlight -- this is what
--      makes a short leg (dest a few yards away, already in the open) just
--      go straight there instead of orbiting the egress point.
--   2) Anti-orbit bound tripped (cfg.CEILING_EGRESS_TIMEOUT seconds
--      elapsed, or strayed more than cfg.CEILING_EGRESS_MAX_WALK yards from
--      where the ceiling was first detected) -> abort the leg cleanly via
--      _abortGrounded instead of ever looping/hovering indefinitely.
-- ============================================================
function Flight:_updateCeilingEgress(elapsed)
    self._egressPollTimer = (self._egressPollTimer or 0) + elapsed
    if self._egressPollTimer < cfg.CEILING_EGRESS_POLL then return end
    self._egressPollTimer = 0

    local player = Host.Object("player")
    local px, py, pz = Host.ObjectPosition(player)
    if not px then return end

    local now = GetTime()
    local elapsedEgress = now - (self._egressStartTime or now)
    local strayDist = 0
    if self._egressOriginX then
        local dx, dy = px - self._egressOriginX, py - self._egressOriginY
        strayDist = (dx*dx + dy*dy) ^ 0.5
    end
    if elapsedEgress > cfg.CEILING_EGRESS_TIMEOUT or strayDist > cfg.CEILING_EGRESS_MAX_WALK then
        AA.Log:Warn("Flight",
            "Ceiling egress bound tripped (%.0fs, strayed %.0fyd), aborting leg instead of continuing to search",
            elapsedEgress, strayDist)
        self:_abortGrounded("ceiling_egress_timeout")
        return
    end

    -- Live check at the player's CURRENT position -- resume the instant
    -- it's actually clear, wherever that happens to be along the walk.
    if _openSkyAbove(px, py, pz, 100) then
        local dx, dy, dz = self._destX, self._destY, self._destZ
        local resumeOpts = {
            gather = self._gather, flythrough = self._flythrough,
            flightForm = self._flightForm, static = self._static,
            _ceilingResume = true,
        }
        AA.Log:Debug("Flight", "Ceiling egress clear, resuming destination (%.0f,%.0f,%.0f)", dx, dy, dz)
        if AA.Navigation then
            pcall(Host.Unlock, Host.MoveForwardStop)
            AA.Navigation._flightMode = true
        end
        self:StartFlight(dx, dy, dz, resumeOpts)
    end
end

-- ============================================================
-- Recover Vigor wait tick (nav.recover_vigor): entered only via the
-- StartFlight gate above (self._vigorWaitPending), and only ever while
-- self._state == "GROUNDED" -- called from the GROUNDED branch of
-- Flight:update every tick, so re-checking here is what lets a genuinely
-- vigor-drained launch eventually clear once charges regen. Does NOT
-- move the character (no MoveForwardStart/mount action) -- the character
-- simply stays exactly as grounded/idle as it already was; Navigation's
-- own stuck/anti-wedge watchdogs never see this because self._flightMode
-- is already true by this point, so Navigation:update returns before
-- ever reaching its ground-pathing stuck timer, and Flight's own
-- anti-wedge/stuck-climb watchdogs only run in CLIMBING/CRUISING/
-- APPROACHING/DESCENDING, never GROUNDED -- a deliberate vigor-wait can
-- never trip either.
-- ============================================================
function Flight:_updateVigorWait(elapsed)
    if not (self._vigorWaitPending and AA.Config:Get("nav.recover_vigor") == true) then
        self._vigorWaitPending = nil
        return
    end

    local ready = false
    local surgeC, ascentC, secondC = 0, 0, 0
    pcall(function()
        surgeC = self:_getTrackedCharges(SPELLS.SURGE_FORWARD) or 0
        ascentC = self:_getTrackedCharges(SPELLS.SKYWARD_ASCENT) or 0
        secondC = self:_getTrackedCharges(SPELLS.SECOND_WIND) or 0
        ready = (type(surgeC) == "number" and surgeC >= 2)
            and (type(ascentC) == "number" and ascentC >= 2)
            and (type(secondC) == "number" and secondC >= 1)
    end)

    if ready then
        self._vigorWaitPending = nil
        self:_setState("TAKEOFF", ("dest: %.0f, %.0f, %.0f (vigor ready)"):format(
            self._destX or 0, self._destY or 0, self._destZ or 0))
        return
    end

    self._vigorWaitLogTime = (self._vigorWaitLogTime or 0) + (elapsed or 0)
    if self._vigorWaitLogTime >= 2 then
        self._vigorWaitLogTime = 0
        AA.Log:Debug("Flight", "Recover Vigor: waiting (surge=%d ascent=%d secondwind=%d)",
            surgeC or 0, ascentC or 0, secondC or 0)
    end
end

-- ============================================================
-- Smooth turning: slew-rate-limit the BASE facing (toward-destination
-- heading, avoidance yaw already folded in by the caller) instead of
-- snapping instantly via a raw SetPlayerFacing(targetFacing) every tick.
-- Rotates the tracked facing toward `targetFacing` by at most
-- cfg.TURN_RATE (rad/s, public API deg/s) * elapsed this tick -- frame-rate
-- independent, angle-wrap aware (shortest way around +-pi via _normAngle on
-- the delta). Callers are responsible for gather/flightform scope-gating
-- (matches climbScope/lateralScope elsewhere) -- a very high TURN_RATE
-- approximates the old instant-snap behavior (superset, nothing lost).
--
-- self._slewFacing is reset to nil per-flight (StartFlight) and Route Mode
-- calls StartFlight again at every node retarget, so `cur` starting nil is
-- routine, not just a one-time startup case. On a nil tracker we SEED from
-- the character's actual current facing (via currentFacing, the caller's
-- already-cheap native ObjectFacing(player) read, falling back to a
-- pcall-guarded inline read) and ease from there, instead of snapping --
-- this is what removes the node-to-node facing snap in Route Mode.
-- ============================================================
function Flight:_slewYaw(targetFacing, elapsed, currentFacing)
    local cur = self._slewFacing
    if cur == nil then
        cur = currentFacing
        if cur == nil then
            local ok, f = pcall(Host.ObjectFacing, Host.Object("player"))
            if ok and f then cur = f end
        end
        if cur == nil then
            -- Couldn't read current facing at all -- fall back to the old
            -- snap so the flight tick can never stall or crash.
            self._slewFacing = targetFacing
            return targetFacing
        end
    end
    local diff = _normAngle(targetFacing - cur)
    local maxStep = cfg.TURN_RATE * max(elapsed or 0, 0)
    if diff > maxStep then
        diff = maxStep
    elseif diff < -maxStep then
        diff = -maxStep
    end
    local newFacing = _normAngle(cur + diff)
    self._slewFacing = newFacing
    return newFacing
end

-- ============================================================
-- Wedge-escape maneuver: step AWAY from the obstacle horizontally instead
-- of the old lateral-nudge-only recovery, which left the aircraft grinding
-- at spd=0/clr=0 against the same wall (real log evidence: "peel-off
-- attempt 1/2" then "2/2" both still spd=0/clr near 0, then WEDGED). Holds
-- DIRECT control of facing/pitch/thrust so CRUISING's own obstacle-
-- avoidance steering (which lerps self._steerYawOffset back toward its own
-- fallback every cfg.TERRAIN_CHECK_INTERVAL) can't erase the side-step
-- before it's had time to actually move the character - that lerp fighting
-- the wedge nudge every ~0.2s is why the old single-tick
-- self._steerYawOffset assignment never produced a real escape.
--
-- HOTFIX: a full 180deg reversal + unconditional Skyward Ascent EVERY tick
-- of the hold is what turned repeated false-positive triggers into a
-- runaway climb into the sky (real log: z 145->657 across successive
-- "WEDGED" legs) - the reversal fights the slew limiter (it takes ~1s to
-- turn back toward the destination, during which hDist grows and re-fires
-- the wedge), and stacking Skyward Ascent every tick pumps altitude far
-- past anything the situation needs. Fixed: a LATERAL side-step
-- (cfg.WEDGE_ESCAPE_LATERAL_ANGLE off the ideal heading, not a reversal)
-- so the aircraft doesn't fly away from the destination, and Skyward
-- Ascent is only cast ONCE per hold and ONLY for the genuinely-blocked-
-- underneath case (self._wedgeEscapeClimb, set by the caller from
-- clrBelowBad) - a pure lateral wall gets a bounded pitch-level, no climb
-- at all. self._wedgeEscapeFacing/_wedgeEscapeUntil are armed by the
-- anti-wedge watchdog below and consumed here each tick until the hold
-- expires or the bypass block's early-exit check clears it.
local function _wedgeEscapeTick(self, player, elapsed)
    -- Gather-dive GENTLE recovery (self._gather -- a committed node dive,
    -- GATHER_OVERHEAD or DESCENDING): the generic escape below is fine for
    -- open-sky cruising, but Surge Forward every tick + a Skyward Ascent
    -- launch FLINGS the aircraft 100+yd off the node (real log: hDist
    -- 8->16->47->109yd after one Ascent+Surge combo, then a long circle
    -- back) -- exactly the overshoot-then-circle-back the user hates. Kill
    -- horizontal speed, a small pitch nudge (only up if genuinely blocked
    -- underneath), and a gentle sidestep (GATHER_WEDGE_ESCAPE_ANGLE, ~20deg
    -- off the node-facing heading, vs the generic ~114deg) -- never a
    -- forward-velocity cast. The state's own per-tick re-aim (GATHER_
    -- OVERHEAD/DESCENDING, once this hold ends) pulls it back onto the node
    -- on its own; this only needs to break contact with whatever it's
    -- pinned against.
    if self._gather then
        Host.Unlock(Host.MoveForwardStop)
        self._fwdHeld = false
        local facing = self._wedgeEscapeFacing
        if facing then
            Host.Unlock(Host.SetPlayerFacing, self:_slewYaw(facing, elapsed, nil))
        end
        pcall(function()
            local curP = Host.GetPitch(player) or 0
            if self._wedgeEscapeClimb then
                Host.Unlock(Host.SetPitch, player, min(0.2, curP + 0.08)) -- small nudge up, not a launch
            else
                Host.Unlock(Host.SetPitch, player, _lerp(curP, 0, 0.3))
            end
        end)
        if self._wedgeEscapeClimb and not self._wedgeEscapeAscentCast then
            -- Still armed (see the "arm escape" comment above) but only a
            -- SLOW passive climb via Ascend-hold (self._ascHeld -- same flag
            -- static/ghost flight uses, released by the escape-end cleanup
            -- below AND every existing self._ascHeld cleanup path), never
            -- Skyward Ascent's burst launch -- bounded to this hold's
            -- duration only.
            self._wedgeEscapeAscentCast = true
            pcall(function() Host.Unlock(Host.JumpOrAscendStart) end)
            self._ascHeld = true
        end
        _syncMovement()
        if not self._static and AA.Config:Get("nav.fly_use_aerial_halt", true) then
            _cast(SPELLS.AERIAL_HALT)
        end
        return
    end

    local facing = self._wedgeEscapeFacing
    if facing then
        Host.Unlock(Host.SetPlayerFacing, self:_slewYaw(facing, elapsed, nil))
    end
    if self._wedgeEscapeClimb then
        -- Genuinely blocked underneath (terrain rising into us) - the one
        -- case that actually needs to climb over something. Bounded
        -- pitch-up, ONE Ascent cast for the whole hold (not every tick).
        pcall(function()
            local curP = Host.GetPitch(player) or 0
            Host.Unlock(Host.SetPitch, player, min(0.35, curP + 0.15))
        end)
        if not self._wedgeEscapeAscentCast then
            self._wedgeEscapeAscentCast = self:_launchAscent()
        end
    else
        -- Pure lateral wall: level off instead of climbing - climbing here
        -- is exactly what turned repeated triggers into a runaway ascent.
        pcall(function()
            local curP = Host.GetPitch(player) or 0
            Host.Unlock(Host.SetPitch, player, _lerp(curP, 0, 0.3))
        end)
    end
    _syncMovement()
    -- Surge Forward is cheap (6 charges/6s) - safe every tick of the hold
    -- to actually carry the side-step through.
    _castTracked(SPELLS.SURGE_FORWARD)
end

-- ============================================================
-- Main update
-- ============================================================
-- Telemetry logger -- fires every 0.5s during flight.
--
-- OFF BY DEFAULT (owner, 2026-08-04: "can you remove the flight telematic
-- prints please, ive got the HUD, so these lines of code can be commented out").
-- Gated rather than deleted, for two reasons:
--
--   * It is genuinely load-bearing for diagnosis. The comment below is right --
--     the Eversong wall-pin was found from these lines, and they are the only
--     view of the obstacle matrix's verdict.
--   * The volume was actively harmful, not just noisy. At ~2 lines/second in
--     flight it dominated the log: when the "dropped out of the sky to fight"
--     report came in earlier today, the form-drop had ALREADY been pushed out of
--     the buffer by TEL lines, so it had to be diagnosed from the code instead.
--
-- The gate is the first thing here, so switching it off also skips the terrain
-- raycast in _getTerrainBelow and the GetPitch read -- this ran twice a second
-- for the whole flight, so it is a real saving and not only a quieter log.
--
-- Turn back on with:  /run AA.Config:Set("flight.telemetry", true)
Flight._telemetryTimer = 0
local function _logTelemetry(self, px, py, pz, player, hDist)
    if not AA.Config:Get("flight.telemetry", false) then return end
    local pitch = Host.GetPitch(player) or 0
    local terrainZ = _getTerrainBelow(px, py, pz)
    local clearance = pz - terrainZ
    local speed = self._measuredSpeed or 0
    -- Obstruction classification + chosen manoeuvre (see _obstacleMatrix).
    -- An obstacle system you cannot observe is one you cannot debug -- this
    -- TEL line is how the Eversong pin was diagnosed in the first place.
    -- "-" means the matrix has not fired (no too-tall obstacle ahead) or the
    -- last verdict is older than cfg.OBS_MATRIX_FRESH_SECS.
    local obsStr = "-"
    if self._obsMatrix and self._obsMatrixAt
            and (GetTime() - self._obsMatrixAt) <= cfg.OBS_MATRIX_FRESH_SECS then
        obsStr = _obstacleMatrixStr(self._obsMatrix)
    end
    AA.Log:Debug("Flight",
        "TEL [%s] z=%.0f tgt=%.0f clr=%.0f pitch=%.2f spd=%.0f hDist=%.0f obs=%s",
        self._state, pz, self._targetAltitude, clearance,
        pitch, speed, hDist or 0, obsStr)
end

function Flight:update(elapsed)
    if self._state == "CEILING_EGRESS" then
        self:_updateCeilingEgress(elapsed)
        return
    end
    if self._state == "GROUNDED" then
        -- Recover Vigor gate (nav.recover_vigor): re-check while grounded,
        -- see _updateVigorWait and the gate in StartFlight above. No-op
        -- (self._vigorWaitPending is only ever set by that gate) when the
        -- setting is off, so this is a single nil-check with no other
        -- effect on the default-off byte-identical path.
        if self._vigorWaitPending then self:_updateVigorWait(elapsed) end
        return
    end

    self._stateTimer = self._stateTimer + elapsed
    self._terrainCheckTimer = self._terrainCheckTimer + elapsed

    local player = Host.Object("player")
    local px, py, pz = Host.ObjectPosition(player)
    if not px then return end

    -- Historically 1/nil returns (truthiness-safe even as secret numbers);
    -- guarded in case 12.x makes them secret BOOLEANS, where truthiness
    -- throws. Defaults: not flying/falling, still mounted (a wrong "mounted"
    -- beats a spurious knocked-off-mount abort).
    local isFlying = AA.SafeBool(false, IsFlying)
    local isFalling = AA.SafeBool(false, IsFalling)
    local isMounted = AA.SafeBool(true, IsMounted)

    -- Measured speed from position deltas (GetUnitSpeed returns 0 for Skyriding)
    local now = GetTime()
    if self._lastPos and self._lastPosTime then
        local dt = now - self._lastPosTime
        if dt > 0.05 then
            local mdx = px - self._lastPos.x
            local mdy = py - self._lastPos.y
            local mdz = pz - self._lastPos.z
            self._measuredSpeed = ((mdx*mdx + mdy*mdy + mdz*mdz) ^ 0.5) / dt
            -- Horizontal-only component (excludes the intentional vertical
            -- dive/climb rate) -- used by the gather APPROACHING speed-ramp
            -- braking below, so braking targets forward speed specifically
            -- rather than also fighting the wanted descent rate.
            self._measuredHSpeed = ((mdx*mdx + mdy*mdy) ^ 0.5) / dt
            self._lastPos = { x = px, y = py, z = pz }
            self._lastPosTime = now
        end
    else
        self._lastPos = { x = px, y = py, z = pz }
        self._lastPosTime = now
        self._measuredSpeed = 0
        self._measuredHSpeed = 0
    end

    -- Knockoff detection
    if self._state ~= "GROUNDED" and self._state ~= "TAKEOFF" then
        -- Ghost/flight-form propulsion has NO mount (`not isMounted` is always
        -- true), so the old check -- `(not isFlying) and (self._static or not
        -- isMounted)` -- aborted on ANY single tick isFlying blipped false,
        -- which is exactly what a perfectly healthy Travel Form flight does
        -- during small dips/transitions (no mount to fall back on as a second
        -- signal). That produced the false "CLIMBING -> GROUNDED (knocked_off)"
        -- reports. Fix: for static/flight-form, treat isFlying OR isFalling OR
        -- still being in the travel/flight shapeshift form as "still airborne"
        -- -- only a genuine loss (fully reverted form, not flying, not even
        -- falling -- i.e. actually standing on solid ground) counts. Mounted
        -- (non-static) flight is unchanged: isFlying + isMounted.
        local lost
        if self._static then
            local form = AA.Unit and AA.Unit.Form and AA.Unit.Form()
            local inFlightForm = (form == "travel" or form == "flight")
            lost = (not isFlying) and (not isFalling) and (not inFlightForm)
        else
            lost = (not isFlying) and (not isMounted)
        end
        if lost then self._koTicks = (self._koTicks or 0) + 1 else self._koTicks = 0 end
        -- Static flight gets a slightly longer grace window -- shapeshift-form
        -- reads can lag a tick or two behind the actual movement state.
        local koThreshold = self._static and 5 or 3
        if (self._koTicks or 0) >= koThreshold then
            AA.Log:Warn("Flight", "Lost mount/flight during %s, aborting to ground", self._state)
            Host.Unlock(Host.MoveForwardStop)
            self._koTicks = 0
            self:_setState("GROUNDED", "knocked_off")
            if AA.Navigation then
                -- RESUME THE LEG ON FOOT. Clearing _flightMode used to be all
                -- this did, which ORPHANED the caller: Navigation._active stays
                -- true, its _callback never fires, and whoever asked to be moved
                -- waits forever for an arrival that nothing is walking toward.
                --
                -- MEASURED 2026-09-07, and it is why cross-instance travel was
                -- believed broken. A world route Silvermoon -> Harandar flew leg
                -- 1, lost the mount mid-descent 8s in, aborted here, and then
                -- sat 24 yards from the portal for over two minutes: _active
                -- true, owner travel, destination correct, nothing moving. The
                -- world-quest engine reads that stall as "needs cross-instance
                -- travel" and refuses the quest -- so ONE missing handoff looked
                -- exactly like a navmesh fault, and was mis-diagnosed as one
                -- (world_quests.lua's reachability gate still cites a bad
                -- world-graph z that /snap has since shown to be correct).
                --
                -- Every OTHER abort in this file already hands back this way --
                -- the offset landing at the top of the file, the unreachable-node
                -- bail, the descent giveup. This was the one that did not.
                --
                -- Guarded on _flightMode rather than on _active: it is true only
                -- when Navigation itself launched this flight, so a flight
                -- started for any other reason cannot make the bot walk off to a
                -- destination nobody asked for.
                local navRef = AA.Navigation
                local resume = navRef._flightMode and type(self._destX) == "number"
                navRef._flightMode = false
                navRef._mountPending = false
                if resume then
                    -- Back on the ground under our own feet, so the next attempt
                    -- should not immediately re-launch into the same knockoff.
                    navRef._mountWhenOutdoors = true
                    navRef:_startAANavGround(self._destX, self._destY, self._destZ)
                end
            end
            return
        end
    end

    local dx = self._destX - px
    local dy = self._destY - py
    local dz = self._destZ - pz
    local dist3D = (dx*dx + dy*dy + dz*dz) ^ 0.5
    local hDist = (dx*dx + dy*dy) ^ 0.5
    local idealFacing = atan2(dy, dx)

    -- Telemetry logging (every 0.5s)
    self._telemetryTimer = (self._telemetryTimer or 0) + elapsed
    if self._telemetryTimer >= 0.5 then
        self._telemetryTimer = 0
        _logTelemetry(self, px, py, pz, player, hDist)
    end

    -- An armed wedge-escape maneuver holds DIRECT control (facing/pitch/
    -- thrust), bypassing the whole state dispatch below this tick - see
    -- _wedgeEscapeTick for why (CRUISING's own steering would otherwise
    -- lerp the side-step straight back out before it moves the character).
    -- The hold EXITS EARLY the moment the path ahead clears (forward probe
    -- + below-clearance) instead of always burning the full
    -- cfg.WEDGE_ESCAPE_SECS - a fixed-duration hold is exactly what let
    -- repeated false triggers chain into a runaway climb (each hold
    -- re-armed before the slew even finished turning back toward the
    -- destination). WEDGE_ESCAPE_SECS remains a hard cap either way.
    if self._wedgeEscapeUntil then
        local nowE = GetTime()
        local held = nowE - (self._wedgeEscapeArmedAt or nowE)
        local cleared = false
        if held >= cfg.WEDGE_ESCAPE_MIN_SECS and nowE < self._wedgeEscapeUntil then
            local fClr
            pcall(function()
                local fx = px + cos(idealFacing) * cfg.WEDGE_FWD_PROBE_DIST
                local fy = py + sin(idealFacing) * cfg.WEDGE_FWD_PROBE_DIST
                fClr = _rayHit(px, py, pz, fx, fy, pz)
            end)
            local clrBelow
            pcall(function() clrBelow = pz - _getTerrainBelow(px, py, pz) end)
            local aheadClear = (fClr == nil) or (fClr >= cfg.WEDGE_FWD_PROBE_DIST)
            local belowClear = (clrBelow == nil) or (clrBelow >= cfg.MIN_CLEARANCE)
            cleared = aheadClear and belowClear
        end
        if cleared or nowE >= self._wedgeEscapeUntil then
            -- Gather-dive escape (see _wedgeEscapeTick) holds Ascend
            -- (JumpOrAscendStart / self._ascHeld) instead of a Skyward
            -- Ascent burst -- that hold must be explicitly released here, or
            -- it keeps climbing after the escape ends.
            if self._gather and self._ascHeld then
                pcall(function() Host.Unlock(Host.AscendStop) end)
                self._ascHeld = false
            end
            self._wedgeEscapeUntil = nil
            self._wedgeEscapeFacing = nil
            self._wedgeEscapeClimb = nil
            self._wedgeEscapeAscentCast = nil
            self._wedgeEscapeArmedAt = nil
            -- Grace window: give the slew limiter time to finish turning
            -- back toward the destination before hDist progress is
            -- re-judged (prevents an immediate re-trigger).
            self._wedgeGraceUntil = nowE + cfg.WEDGE_GRACE_SECS
            self._wedgeLastHDist = hDist
            self._wedgeSinceTime = nowE
        else
            _wedgeEscapeTick(self, player, elapsed)
            return
        end
    end

    -- ============================================================
    -- Airborne anti-wedge watchdog (gather/flythrough/flight-form only):
    -- covers CRUISING/APPROACHING/DESCENDING -- CLIMBING has its own
    -- stuck-climb watchdog above. A wedge = airborne, ~zero speed, AND
    -- hDist to dest not shrinking for a sustained window: pancaked nose-up
    -- into terrain/a wall (clr~0, spd~0, hDist frozen) with flight then
    -- hanging forever until the user intervenes. clr~0 corroborates but
    -- isn't required (could wedge on a wall with real clearance below).
    -- DESCENDING is excluded once genuinely close to touchdown -- slowing to
    -- ~0 speed there is the CORRECT final-approach behavior, not a wedge.
    --
    -- HOTFIX (real-obstruction gate + suppression windows): the raw
    -- "hDist not shrinking" signal fired constantly on totally normal
    -- flight -- real log: clr=45/110/228/317 (nothing anywhere near the
    -- aircraft) and even mid-node-dive (pitch=-1.01, clr=53) -- because
    -- hDist legitimately does not shrink while climbing to cruise
    -- altitude, turning onto a new heading, or diving/flaring onto a
    -- node. Each false trigger then reversed 180deg + Skyward-Ascent
    -- climbed every tick, and because the slew limiter turns slowly the
    -- aircraft was still off-heading a second later, so hDist stayed
    -- stalled and it fired AGAIN -- a runaway climb (logged: z 145->657,
    -- clr 15->471) with every leg ending "WEDGED - aborting". Fixed:
    --   1) a stall only becomes a CANDIDATE wedge when the path is
    --      actually obstructed (forward TraceLine hit within
    --      WEDGE_FWD_PROBE_DIST, or clearance straight below under
    --      MIN_CLEARANCE) -- comfortable clearance never escalates no
    --      matter how long hDist stalls.
    --   2) the check is fully suppressed while no hDist progress is
    --      EXPECTED: actively climbing toward target altitude
    --      (altRemaining > WEDGE_CLIMB_ALT_SUPPRESS), an intentional
    --      steep dive on APPROACHING/DESCENDING (pitch <=
    --      WEDGE_DIVE_PITCH_SUPPRESS -- this is what preserves the
    --      legitimate nose-dive straight onto a node), and a short grace
    --      window (WEDGE_GRACE_SECS) after any fresh lateral-avoid
    --      commitment or right after a wedge-escape ends, so the slew has
    --      time to finish turning back before progress is re-judged.
    -- ============================================================
    local wedgeScope = (self._gather or self._flythrough or self._flightForm)
        and (self._state == "CRUISING" or self._state == "GATHER_OVERHEAD"
             or self._state == "APPROACHING" or self._state == "DESCENDING")
    if wedgeScope and self._state == "DESCENDING" then
        local landX = self._landX or self._destX
        local landY = self._landY or self._destY
        local landZ = self._landZ or self._destZ
        local landHDist = ((px - landX)^2 + (py - landY)^2) ^ 0.5
        local altAboveLand = pz - landZ
        if landHDist < 15 or altAboveLand < 15 then
            wedgeScope = false  -- genuinely close to touchdown -- expected to slow down
        end
    end
    -- GATHER_OVERHEAD arrival exclusion (see GATHER_DIVE_ARRIVAL_HDIST /
    -- closeToNode above): close-in on a committed node dive, a low-clr
    -- reading is the node's own ground/slope, not a stuck-against-a-wall
    -- wedge -- never let the watchdog fire an escape here (mirrors the
    -- DESCENDING touchdown exclusion just above).
    if wedgeScope and self._state == "GATHER_OVERHEAD" and self._nodeCommitted then
        local landX = self._landX or self._destX
        local landY = self._landY or self._destY
        local landZ = self._landZ or self._destZ
        local landHDist = ((px - landX)^2 + (py - landY)^2) ^ 0.5
        local altAboveLand = pz - landZ
        if landHDist < cfg.GATHER_DIVE_ARRIVAL_HDIST and altAboveLand < cfg.GATHER_DIVE_ARRIVAL_HDIST then
            wedgeScope = false  -- arriving at the node, not wedged against a wall
        end
    end

    if wedgeScope then
        local nowW = GetTime()

        -- Suppression windows -- no hDist progress is expected here, so
        -- treat this tick as "progressing" (reset the clock) without even
        -- looking at obstruction/clearance.
        local altRemaining = (self._targetAltitude or pz) - pz
        local suppressClimb = altRemaining > cfg.WEDGE_CLIMB_ALT_SUPPRESS

        local suppressDive = false
        if self._state == "APPROACHING" or self._state == "DESCENDING" or self._state == "GATHER_OVERHEAD" then
            -- GATHER_OVERHEAD added: a committed node dive (self._nodeCommitted,
            -- see there) now also drives a real steep dive pitch in that
            -- state, same as APPROACHING/DESCENDING already did -- without
            -- this it would misread the legitimate dive as a wedge. Only
            -- ever reached while self._gather is true (GATHER_OVERHEAD is
            -- unreachable otherwise), so non-gather flight is unaffected.
            local divePitch = Host.GetPitch(player)
            suppressDive = (divePitch ~= nil) and (divePitch <= cfg.WEDGE_DIVE_PITCH_SUPPRESS)
        end

        -- Voidstorm-pit / wedged-dive stall fix: "still climbing"/"still
        -- diving" must only stay suppressed while REAL altitude movement is
        -- happening. Two real logs: 90+s frozen in CRUISING (suppressClimb
        -- never dropped, pinned against a wall/ceiling in a deep negative-Z
        -- pit) AND 75+s frozen in GATHER_OVERHEAD mid-dive (suppressDive
        -- never dropped either -- a wedged dive's pitch reads exactly as
        -- steep as a real one; the old fix only ever tracked CLIMB progress
        -- and never re-judged a stalled DIVE at all, so GATHER_OVERHEAD had
        -- no working watchdog in practice despite being in wedgeScope).
        -- Track real z movement in EITHER direction (CLIMB_PROGRESS_MIN);
        -- if either suppression would otherwise apply but z hasn't moved by
        -- that much in GATHER_STUCK_SECS, drop BOTH suppressions so the
        -- normal obstruction/hDist-progress judgment below can run this
        -- tick (leading to a recovery attempt, then a clean abort if truly
        -- unrecoverable -- never a silent multi-second-plus freeze). A
        -- genuinely progressing climb or dive (z actually moving) keeps its
        -- suppression exactly as before.
        if suppressClimb or suppressDive then
            -- MOVEMENT IS NOT PROGRESS. This test used to reset the stall
            -- clock whenever z moved by CLIMB_PROGRESS_MIN "in EITHER
            -- direction" -- which a bot bobbing against a mountain face
            -- satisfies forever.
            --
            -- MEASURED, owner watching, 2026-08-06: THREE MINUTES pinned in
            -- GATHER_OVERHEAD, x fixed at 4938-4940 and y at -3512..-3519 --
            -- seven yards of plan movement in 184 seconds -- while z bobbed
            -- 257, 238, 236, 245, 230, 231, 229, 265. Most of those steps
            -- clear the 2 yd bar, so the clock reset on nearly every tick,
            -- suppressDive never dropped, and the wedge watchdog below --
            -- which is correct, and which judges progress toward the
            -- DESTINATION -- was never allowed to run at all.
            --
            -- So progress is now measured as GETTING CLOSER TO WHERE WE ARE
            -- TRYING TO BE, in altitude or in plan distance, and it RATCHETS:
            -- the baseline only moves when a reading beats the best so far.
            -- Bobbing returns to an error it has already had, never improves
            -- on it, and so no longer counts. A real climb or dive shrinks
            -- its altitude error tick after tick and keeps its suppression
            -- exactly as before -- altitude is still tracked, because a climb
            -- legitimately makes no horizontal progress while it climbs,
            -- which is why the original test looked at z in the first place.
            local tgtAlt = self._targetAltitude or self._destZ or pz
            local altErr = tgtAlt - pz
            if altErr < 0 then altErr = -altErr end

            local prevErr, prevH = self._wedgeAltErr, self._wedgeProgHDist
            local gainedAlt = (prevErr == nil)
                or ((prevErr - altErr) >= cfg.CLIMB_PROGRESS_MIN)
            local gainedH = (prevH == nil)
                or ((prevH - hDist) >= cfg.WEDGE_HDIST_PROGRESS_MIN)

            if gainedAlt or gainedH then
                if prevErr == nil or altErr < prevErr then self._wedgeAltErr = altErr end
                if prevH == nil or hDist < prevH then self._wedgeProgHDist = hDist end
                self._wedgeClimbLastZ = pz
                self._wedgeClimbStallSince = nowW
            end
            local stalledFor = nowW - (self._wedgeClimbStallSince or nowW)
            if stalledFor >= cfg.GATHER_STUCK_SECS then
                suppressClimb = false
                suppressDive = false
            end
        else
            self._wedgeClimbLastZ = nil
            self._wedgeClimbStallSince = nil
            -- Cleared with the rest, or the ratcheted bests would carry into
            -- the next suppression window and read as an instant stall.
            self._wedgeAltErr = nil
            self._wedgeProgHDist = nil
        end
        local suppressGrace = self._wedgeGraceUntil ~= nil and nowW < self._wedgeGraceUntil

        if suppressClimb or suppressDive or suppressGrace then
            self._wedgeLastHDist = hDist
            self._wedgeSinceTime = nowW
            self._wedgeAttempts = 0
            self._wedgeLastAvoidSide = self._lateralAvoidSide
        else
            local prevHDist = self._wedgeLastHDist
            local progressing = true
            if prevHDist ~= nil then
                -- Progress toward the DESTINATION only -- a bot with real 3D
                -- speed but a frozen/growing hDist (e.g. climbing a wall face)
                -- is NOT progressing; that omnidirectional-speed OR is exactly
                -- what let a real wall-grind read as "fine" forever.
                progressing = (prevHDist - hDist) >= cfg.WEDGE_HDIST_PROGRESS_MIN
            end

            -- Real-obstruction gate: clearance straight below AND a forward
            -- probe toward the destination heading. Only an actual reading of
            -- "something is close" counts as a candidate wedge -- comfortable
            -- clearance (the false-positive log: clr=45/110/228/317) never
            -- escalates no matter how long hDist stalls.
            local clrNow
            pcall(function() clrNow = pz - _getTerrainBelow(px, py, pz) end)
            local fwdClr
            pcall(function()
                local fx = px + cos(idealFacing) * cfg.WEDGE_FWD_PROBE_DIST
                local fy = py + sin(idealFacing) * cfg.WEDGE_FWD_PROBE_DIST
                fwdClr = _rayHit(px, py, pz, fx, fy, pz)
            end)
            local clrBelowBad = (clrNow ~= nil) and (clrNow < cfg.MIN_CLEARANCE)
            local fwdBad = (fwdClr ~= nil) and (fwdClr < cfg.WEDGE_FWD_PROBE_DIST)
            local obstructed = clrBelowBad or fwdBad

            local firstWindow = (clrNow and clrNow < cfg.WEDGE_CLR_TIGHT) and cfg.WEDGE_WINDOW_SECS_TIGHT or cfg.WEDGE_WINDOW_SECS

            -- Coordination with lateral avoidance: a FRESH commitment (a new
            -- steer-around direction just chosen, e.g. by CRUISING this same
            -- tick) deserves a moment to act before being judged part of a
            -- wedge -- treat it as progress this tick (resets the wedge clock)
            -- and opens a grace window so avoidance isn't preempted before
            -- it's had a chance to work.
            local avoidSide = self._lateralAvoidSide
            if avoidSide ~= nil and avoidSide ~= self._wedgeLastAvoidSide
                    and (self._wedgeAttempts or 0) == 0 then
                progressing = true
                self._wedgeGraceUntil = nowW + cfg.WEDGE_GRACE_SECS
            end
            -- The `== 0` guard is the whole point, and it was missing.
            --
            -- Sidestepping ALTERNATES the avoid side by design. Without the
            -- guard, every alternation differs from the last, so this branch
            -- forced progressing=true on every single wedge tick -- resetting
            -- _wedgeAttempts to 0 and re-opening the grace window. The counter
            -- could never reach WEDGE_MAX_ATTEMPTS, so "abort the leg and
            -- re-plan" was unreachable and the bot thrashed forever.
            --
            -- Observed live 2026-08-01, Eversong Woods: pinned under geometry
            -- at z=301 (target 311) with clr=0 fwdClr=0, hDist FROZEN at 194
            -- for minutes, logging "sidestepping, attempt 1/2" over and over --
            -- never 2/2, never aborting. Speed oscillated 0->5->0 as each
            -- sidestep nudged it, which is exactly the false progress signal
            -- this branch was converting into a reset.
            --
            -- A fresh commitment still gets its grace: before any wedge is
            -- declared (attempts == 0) the first side choice is honoured. Once
            -- recovery has actually begun, a side flip is part of the thrash,
            -- not evidence of progress -- only hDist closing counts then.
            self._wedgeLastAvoidSide = avoidSide

            -- === WALL PIN: BACK OUT AND CLIMB ===============================
            --
            -- MEASURED live 2026-08-04, a full minute of it:
            --   TEL [GATHER_OVERHEAD] z=41 tgt=49 clr=0 spd=0 hDist=92 fwdClr=1
            --   "Possible wedge ... sidestepping, attempt 1/2"   -- forever
            --
            -- Zero clearance ABOVE, one yard forward, zero speed, hDist frozen.
            -- The character is boxed under an overhang and Surge Forward is
            -- being cast into it several times a second.
            --
            -- Two things kept it there. Sidestep cannot help when the box is
            -- overhead rather than beside; and the attempt counter RESET every
            -- pass, because `not obstructed` was true -- one yard of forward
            -- clearance reads as unobstructed -- so it never escalated past 1/2
            -- to the abort that would have freed it.
            --
            -- Owner's recovery, and it is the right one: reverse out the way we
            -- came (that path is known traversable, which is more than can be
            -- said for any direction we probe), and the moment there is sky
            -- overhead, climb. Backing up is also the one move that cannot wedge
            -- us further.
            -- CORRECTION on first reading: `clr` in the telemetry is clearance
            -- BELOW (see clrBelowBad above), not overhead. clr=0 means sitting
            -- ON the terrain, and fwdClr=1 means a wall one yard ahead. So the
            -- live pin was not a ceiling -- it was a WALL, grounded, with the
            -- target 92yd out and 8yd up. The remedy the owner asked for is the
            -- same either way: back off the wall, then climb.
            local wallPinned = (fwdClr ~= nil and fwdClr <= cfg.WEDGE_FWD_PROBE_DIST)
                and ((self._measuredSpeed or 0) < 1)
            if wallPinned then
                self._ceilPinSince = self._ceilPinSince or nowW
                if (nowW - self._ceilPinSince) >= 1.5 then
                    -- TURN AROUND AND FLY OUT -- do not backpedal.
                    --
                    -- Owner, 2026-08-06: "rather than backing off, just turn
                    -- around.. do a 180 degree turn and then continue forward?"
                    -- He is right, and the reason is a hard client limit:
                    -- BACKWARD MOVEMENT IS CAPPED at a fraction of run speed,
                    -- and on a skyriding mount backpedalling barely moves you
                    -- at all. The previous version held MoveBackwardStart and
                    -- watched hDist sit at 132 for thirty seconds. Facing the
                    -- other way and flying is the same escape at full speed.
                    --
                    -- It is also SIMPLER, not more complex, because forward
                    -- motion is already held persistently from takeoff. There
                    -- is no key to press and none to release -- the manoeuvre
                    -- is purely a facing override, and the moment it stops
                    -- overriding, the controller steers back to the
                    -- destination by itself on the next tick.
                    --
                    -- The heading is captured ONCE, not recomputed per tick:
                    -- recomputing "current facing + 180" while turning chases
                    -- its own tail and the character spins on the spot.
                    if not self._ceilBacking then
                        local face
                        pcall(function() face = Host.ObjectFacing(player) end)
                        if type(face) ~= "number" then face = idealFacing end
                        self._ceilEscapeFacing = face + pi
                        self._ceilBackSince = nowW
                    end
                    self._ceilBacking = true

                    -- THE TIME CAP HAS TO BE CHECKED HERE, NOT ONLY ON EXIT.
                    --
                    -- It was only in the `elseif self._ceilBacking` branch --
                    -- which runs when the pin RELEASES. While the character
                    -- stays genuinely pinned (wall ahead, speed under 1) this
                    -- branch runs instead, so the cap was unreachable in
                    -- exactly the situation it exists for.
                    --
                    -- MEASURED, owner watching, 2026-08-06:
                    --   "WALL PIN: flew out 266s and fwdClr is still 0 (cycle 1/3)"
                    -- 266 seconds against a 3-second cap, and still only cycle
                    -- 1 of 3 -- so the abort that re-plans the leg was more
                    -- than ten minutes away.
                    if (nowW - (self._ceilBackSince or nowW)) >= cfg.WALL_PIN_BACK_MAX_SECS then
                        self._ceilBacking = false
                        self._ceilEscapeFacing = nil
                        self._ceilBackSince = nil
                        self._ceilPinSince = nil
                        self._ceilLogged = false
                        self._wallPinCycles = (self._wallPinCycles or 0) + 1
                        AA.Log:Debug("Flight",
                            "Wall pin: %.0fs of escape got nowhere (cycle %d/%d).",
                            cfg.WALL_PIN_BACK_MAX_SECS, self._wallPinCycles,
                            cfg.WALL_PIN_MAX_CYCLES)
                        if self._wallPinCycles >= cfg.WALL_PIN_MAX_CYCLES then
                            self._wallPinCycles = 0
                            AA.Log:Warn("Flight",
                                "Wall pin unrecoverable, aborting the leg to re-plan around it.")
                            self:_abortGrounded("wall_pin_no_egress")
                        end
                        return
                    end

                    -- Hold forward as well as facing. Forward is normally the
                    -- persistent MoveForwardStart from takeoff, but a wedge
                    -- recovery or an aerial halt may have released it -- and
                    -- turning to face open air achieves nothing if nothing is
                    -- driving the aircraft through it. Measured at spd 0-5
                    -- while "escaping", which is not a escape.
                    pcall(function() Host.Unlock(Host.MoveForwardStart) end)
                    if self._ascHeld then
                        pcall(function() Host.Unlock(Host.AscendStop) end); self._ascHeld = false
                    end
                    pcall(function() Host.Unlock(Host.SetPlayerFacing, self._ceilEscapeFacing) end)
                    if not self._ceilLogged then
                        self._ceilLogged = true
                        AA.Log:Debug("Flight",
                            "Wall pin (fwdClr=%.0f clr=%.0f spd=%.0f hDist=%.0f), turning 180 and flying out.",
                            fwdClr or -1, clrNow or -1, self._measuredSpeed or 0, hDist)
                    end
                    return
                end
            elseif self._ceilBacking then
                -- THE MANOEUVRE USED TO CANCEL ITS OWN PRECONDITION.
                --
                -- `wallPinned` requires speed < 1. Reversing PRODUCES speed --
                -- that is the entire point of it -- so on the very next tick
                -- wallPinned read false, this branch declared the pin cleared,
                -- and the bot climbed straight back into the same wall. Then
                -- it stopped, speed fell, and it pinned again. Forever.
                --
                -- MEASURED, from the log of the session that CRASHED THE
                -- CLIENT, 2026-08-06 -- and note the same second, and the
                -- reading it clears on:
                --
                --   14:57:55 WALL PIN (fwdClr=0 clr=0 spd=1 hDist=132) -- reversing
                --   14:57:55 WALL PIN cleared (fwdClr=0) -- climbing out.
                --   14:57:58 WALL PIN (fwdClr=0 clr=0 spd=0 hDist=132) -- reversing
                --   14:57:58 WALL PIN cleared (fwdClr=0) -- climbing out.
                --
                -- It announced the wall was CLEAR while printing fwdClr=0, the
                -- exact reading that means a wall is touching the probe. hDist
                -- sat at 132 for thirty seconds across the whole cycle.
                --
                -- So the exit test is now the WALL, not the pin state. Speed
                -- belongs to ENTERING the pin (a bot still moving is not
                -- stuck); it has no business deciding when backing out has
                -- worked. Backing continues until the forward probe is
                -- genuinely clear, or until the cap below gives up on it.
                local fwdOpen = (fwdClr == nil) or (fwdClr > cfg.WEDGE_FWD_PROBE_DIST)
                local backedFor = nowW - (self._ceilBackSince or nowW)
                self._ceilBackSince = self._ceilBackSince or nowW

                -- Keep flying out along the captured heading until the route
                -- toward the destination is actually open, or the budget says
                -- this escape has failed. Holding the facing here is what stops
                -- the controller re-aiming at the wall mid-escape.
                if not fwdOpen and backedFor < cfg.WALL_PIN_BACK_MAX_SECS then
                    if self._ceilEscapeFacing then
                        pcall(function() Host.Unlock(Host.SetPlayerFacing, self._ceilEscapeFacing) end)
                    end
                    return
                end

                self._ceilBacking = false
                self._ceilEscapeFacing = nil
                self._ceilPinSince = nil
                self._ceilLogged = false
                self._ceilBackSince = nil
                if not self._ascHeld then
                    -- JumpOrAscendStart, NOT AscendStart. PROBED IN THIS
                    -- FILE'S OWN ENVIRONMENT (getfenv(Flight.StartFlight),
                    -- which is _G here):
                    --
                    --   AscendStart             nil
                    --   AscendStop              function
                    --   JumpOrAscendStart       function
                    --
                    -- So this line was Unlock(nil): it threw inside its pcall,
                    -- set _ascHeld = true, and CLIMBED NOTHING. The recovery
                    -- has been logging "climbing out" and then not climbing
                    -- since it was written. Every other ascend in this file
                    -- (2861, 3231) already used JumpOrAscendStart -- this one
                    -- site was the odd one out, and being wrapped in a pcall
                    -- meant it never once complained.
                    --
                    -- Airborne here, so JumpOrAscendStart ascends rather than
                    -- jumping, which is what the other two sites rely on too.
                    pcall(function() Host.Unlock(Host.JumpOrAscendStart) end); self._ascHeld = true
                end
                if fwdOpen then
                    self._wallPinCycles = 0
                    AA.Log:Debug("Flight",
                        "Wall pin cleared (fwdClr=%s), climbing out.",
                        fwdClr and ("%.0f"):format(fwdClr) or "open")
                else
                    -- Reversed the whole budget and the wall is STILL there.
                    -- Backing out is not going to solve this one.
                    self._wallPinCycles = (self._wallPinCycles or 0) + 1
                    AA.Log:Debug("Flight",
                        "Wall pin: flew out %.0fs and fwdClr is still %.0f (cycle %d/%d).",
                        backedFor, fwdClr or -1, self._wallPinCycles,
                        cfg.WALL_PIN_MAX_CYCLES)
                    if self._wallPinCycles >= cfg.WALL_PIN_MAX_CYCLES then
                        -- Owner: "we should be backing up and going around the
                        -- mountain we are flying into." Backing up has now been
                        -- tried and has not worked, so this is the going-around
                        -- half: drop the leg and let Navigation re-plan a route
                        -- rather than grind here. The client CRASHED during one
                        -- of these grinds, so an unbounded retry is not a
                        -- neutral choice.
                        self._wallPinCycles = 0
                        AA.Log:Warn("Flight",
                            "Wall pin unrecoverable, aborting the leg to re-plan around it.")
                        self:_abortGrounded("wall_pin_no_egress")
                        return
                    end
                end
                return
            else
                self._ceilPinSince = nil
                self._ceilBackSince = nil
            end

            if progressing or not obstructed then
                self._wedgeLastHDist = hDist
                self._wedgeSinceTime = nowW
                -- Do NOT clear the counter while STATIONARY. "not obstructed"
                -- with spd=0 is not progress -- it is the pin above, and zeroing
                -- here is what held it at attempt 1/2 indefinitely.
                if (self._measuredSpeed or 0) >= 1 then
                    self._wedgeAttempts = 0
                end
            else
                local wedgedElapsed = nowW - (self._wedgeSinceTime or nowW)
                local attempts = self._wedgeAttempts or 0
                local windowNeeded = (attempts == 0) and firstWindow or cfg.WEDGE_RETRY_WINDOW_SECS
                if wedgedElapsed >= windowNeeded then
                    -- Occupancy-matrix re-plan gate: when the matrix has just
                    -- classified the obstruction as BLOCKED (no clear side
                    -- within +/-100yd, no clear top within reach) there is
                    -- nothing to sidestep to, so burning WEDGE_MAX_ATTEMPTS
                    -- sidesteps against it is pure thrash -- exactly the
                    -- Eversong pin. Abort straight to a re-plan instead.
                    -- Verdicts older than cfg.OBS_MATRIX_FRESH_SECS are
                    -- ignored (we may have moved since).
                    local mBlocked = self._obsMatrix and self._obsMatrix.action == "replan"
                        and self._obsMatrixAt
                        and (nowW - self._obsMatrixAt) <= cfg.OBS_MATRIX_FRESH_SECS
                    if attempts >= cfg.WEDGE_MAX_ATTEMPTS or mBlocked then
                        AA.Log:Warn("Flight",
                            "Wedged, aborting leg after %d recovery attempts (state=%s z=%.0f hDist=%.0f spd=%.0f) reason=%s obs=%s",
                            attempts, self._state, pz, hDist, self._measuredSpeed or 0,
                            mBlocked and "matrix-blocked" or "max-attempts",
                            _obstacleMatrixStr(self._obsMatrix))
                        Host.Unlock(Host.MoveForwardStop)
                        if self._ascHeld then pcall(function() Host.Unlock(Host.AscendStop) end); self._ascHeld = false end
                        self:_setState("GROUNDED", "wedged")
                        local navRef = AA.Navigation
                        if navRef then
                            navRef._flightMode = false
                            navRef._mountPending = false
                            local cb = navRef._callback
                            navRef:Stop()
                            if cb then cb(false) end
                        end
                        self._gather = false
                        self._flythrough = false
                        self._flythroughArrived = false
                        self._nodeCommitted = false
                        self._approachSnap = nil
                        self._flightForm = nil
                        self._landX = nil
                        self._landY = nil
                        self._landZ = nil
                        self._landingIsOffset = false
                        self._groundPathReady = false
                        self._groundPath = nil
                        self._haltCast = false
                        self._gatherHaltCast = false
                        self._overheadHaltCast = false
                        self._takeoffGroundZ = nil
                        self._lastJumpTap = nil
                        self._flightFormRecastAt = nil
                        self._climbLastZ = nil
                        self._climbProgressTime = nil
                        self._climbStuckExtensions = nil
                        self._travelClimbLastZ = nil
                        self._travelClimbProgressTime = nil
                        self._climbBoostZ = nil
                        self._climbBoostTime = nil
                        self._lastClimbBoostTime = nil
                        self._wallClimbSuppressUntil = nil
                        self._wedgeLastHDist = nil
                        self._wedgeSinceTime = nil
                        self._wedgeAttempts = nil
                        self._wedgeClimbLastZ = nil
                        self._wedgeClimbStallSince = nil
                        self._wedgeLastAvoidSide = nil
                        self._wedgeEscapeUntil = nil
                        self._wedgeEscapeFacing = nil
                        self._wedgeEscapeClimb = nil
                        self._wedgeEscapeAscentCast = nil
                        self._wedgeEscapeArmedAt = nil
                        self._wedgeGraceUntil = nil
                        self._lateralAvoidSide = nil
                        self._lateralAvoidCommitUntil = nil
                        self._lateralAvoidStartTime = nil
                        self._lateralAvoidTried = nil
                        self._slewFacing = nil
                        self._lidarData = nil
                        self._obsMatrix = nil
                        self._obsMatrixAt = nil
                        self._serverLandingPending = false
                        self._serverLandingData = nil
                        return
                    else
                        local lastBoost = self._lastClimbBoostTime or 0
                        if (nowW - lastBoost) >= cfg.CLIMB_BOOST_THROTTLE then
                            self._lastClimbBoostTime = nowW
                            self._wedgeAttempts = attempts + 1
                            self._wedgeSinceTime = nowW

                            -- Probe left/right to find the clearer side, biasing
                            -- the escape's side-step toward it.
                            local escapeSign = 1
                            pcall(function()
                                local probeDist = 20
                                local leftX = px + cos(idealFacing - 1.4) * probeDist
                                local leftY = py + sin(idealFacing - 1.4) * probeDist
                                local rightX = px + cos(idealFacing + 1.4) * probeDist
                                local rightY = py + sin(idealFacing + 1.4) * probeDist
                                local leftHit = _rayHit(px, py, pz, leftX, leftY, pz)
                                local rightHit = _rayHit(px, py, pz, rightX, rightY, pz)
                                local leftClear = leftHit or probeDist
                                local rightClear = rightHit or probeDist
                                escapeSign = (leftClear >= rightClear) and -1 or 1
                            end)

                            -- Arm the escape: a LATERAL side-step toward the
                            -- clearer side (cfg.WEDGE_ESCAPE_LATERAL_ANGLE off
                            -- the ideal heading) -- NOT a full 180deg reversal,
                            -- which fights the slew limiter and flies the bot
                            -- away from the destination (exactly what chained
                            -- false triggers into the runaway climb). Altitude
                            -- gain is only armed for the genuinely-blocked-
                            -- underneath case (clrBelowBad) -- a pure lateral
                            -- wall (fwdBad only, clearance below is fine) never
                            -- climbs at all (see _wedgeEscapeTick). Consumed
                            -- each tick at the top of this function until the
                            -- hold expires or clears early.
                            -- Gather dive: a much gentler sidestep angle
                            -- (GATHER_WEDGE_ESCAPE_ANGLE, ~20deg) than the
                            -- generic ~114deg -- see _wedgeEscapeTick's
                            -- gather branch for why (never fling off a
                            -- committed node).
                            local escapeAngle = self._gather and cfg.GATHER_WEDGE_ESCAPE_ANGLE or cfg.WEDGE_ESCAPE_LATERAL_ANGLE
                            self._wedgeEscapeFacing = _normAngle(idealFacing + escapeSign * escapeAngle)
                            self._wedgeEscapeUntil = nowW + cfg.WEDGE_ESCAPE_SECS
                            self._wedgeEscapeArmedAt = nowW
                            self._wedgeEscapeClimb = clrBelowBad
                            self._wedgeEscapeAscentCast = nil
                            self._steerPitchOffset = 0

                            AA.Log:Debug("Flight",
                                "Possible wedge (state=%s z=%.0f hDist=%.0f spd=%.0f clr=%.0f fwdClr=%.0f), sidestepping, attempt %d/%d",
                                self._state, pz, hDist, self._measuredSpeed or 0, clrNow or -1, fwdClr or -1,
                                self._wedgeAttempts, cfg.WEDGE_MAX_ATTEMPTS)

                            _wedgeEscapeTick(self, player, elapsed)
                            return
                        end
                    end
                end
            end
        end
    end

    -- ===================== TAKEOFF =====================
    if self._state == "TAKEOFF" then
        -- === WATER ESCAPE, BEFORE ANYTHING ELSE ==========================
        --
        -- MEASURED 2026-08-06: a druid swimming in Travel Form sat in TAKEOFF
        -- until the 5s abort, fell back to the ground path, and then swam in
        -- circles for minutes ("ESP: 0 nodes in range" x hundreds).
        --
        -- The reason is subtle and it is right below this block. Travel Form is
        -- ONE spell that renders as a seal underwater and a bird in the air, so
        -- while swimming the form check
        --
        --     local inForm = (curForm == "travel" or curForm == "flight")
        --
        -- is TRUE. Takeoff therefore believes it is already in flight form and
        -- ready to launch, holds the keys, and waits for a liftoff that cannot
        -- happen from under the surface. It was never going to recover; the
        -- timeout was the only exit.
        --
        -- The escape (owner's sequence): surface, jump, and only once actually
        -- airborne cast Skyward Ascent -- 372610, NOT 372608, which is Surge
        -- Forward. Probed live while swimming: Skyward Ascent reads
        -- usable=false underwater and only becomes usable off the surface,
        -- which is exactly why the order matters and why casting it early is
        -- wasted.
        --
        -- IsSubmerged vs IsSwimming is what makes "at the surface" detectable:
        -- both are true underwater, and IsSubmerged alone goes false when the
        -- head breaks the surface while still swimming.
        if AA.IsSwimming() and not isFlying then
            self._waterEscapeAt = self._waterEscapeAt or GetTime()
            local submerged = AA.IsSubmerged()

            if submerged then
                -- Rise. Ascend is held (not tapped) because a single tap only
                -- bobs; the hold is released the moment we surface.
                if not self._ascHeld then
                    pcall(function() Host.Unlock(Host.JumpOrAscendStart) end)
                    self._ascHeld = true
                end
                return
            end

            -- At the surface: stop rising, then jump. Releasing first matters
            -- -- jumping while the ascend key is still held just keeps
            -- bobbing at the waterline.
            if self._ascHeld then
                pcall(function() Host.Unlock(Host.AscendStop) end)
                self._ascHeld = false
                return
            end

            local nowW = GetTime()
            if not self._waterJumpAt or (nowW - self._waterJumpAt) > 1.0 then
                self._waterJumpAt = nowW
                pcall(function() Host.Unlock(Host.JumpOrAscendStart) end)
                pcall(function() Host.Unlock(Host.AscendStop) end)
                AA.Log:Debug("Flight", "water escape: surfaced, jumping to break out of aquatic form.")
            end
            return
        end

        -- Airborne out of the water: fire the launch immediately. Travel Form
        -- has flipped to the bird by now, so Skyward Ascent is finally usable.
        if self._waterEscapeAt and not AA.IsSwimming() then
            self._waterEscapeAt = nil
            self._waterJumpAt = nil
            if AA.SafeBool(false, IsFalling) then
                pcall(Host.Unlock, Host.CastSpellByID, SPELL_IDS.SKYWARD_ASCENT)
                AA.Log:Debug("Flight", "water escape: airborne, Skyward Ascent.")
            end
        end

        if isFlying then
            self._climbLastZ = nil
            self._climbProgressTime = nil
            self._climbStuckExtensions = nil
            self._climbBoostZ = nil
            self._climbBoostTime = nil
            self._lastClimbBoostTime = nil
            -- Node-dive shortcut (gather node legs only, NOT flythrough route
            -- waypoints): if the cruise-altitude CLIMBING would target is
            -- already at or below where we just launched from, climbing to
            -- it first is pure waste (vigor + time) -- the node is already
            -- reachable without a real climb. Skip CLIMBING/CRUISING entirely
            -- and go straight into GATHER_OVERHEAD (horizontal-only transit
            -- to directly above the node, then a straight-down handoff to
            -- DESCENDING -- see the NODE OVERHEAD+VERTICAL design note above
            -- the state machine; replaces the old direct-into-APPROACHING
            -- angled dive).
            local nodeDiveScope = self._gather and not self._flythrough
            if nodeDiveScope and self._targetAltitude <= pz + cfg.GATHER_NODE_DIVE_ALT_MARGIN then
                self:_setState("GATHER_OVERHEAD",
                    ("node dive shortcut: alt %.0f already >= target %.0f, skipping climb"):format(pz, self._targetAltitude))
                return
            end
            self:_setState("CLIMBING", ("altitude: %.0f, target: %.0f"):format(pz, self._targetAltitude))
            return
        end

        -- The water escape gets its own, longer budget. Surfacing from deep
        -- water can easily take more than TAKEOFF_TIMEOUT (5s), and aborting
        -- mid-rise drops us back to the ground path -- which, in water, is the
        -- swim-in-circles failure this whole block exists to end. Bounded
        -- separately rather than unbounded, so a genuinely stuck escape still
        -- gives up.
        local takeoffBudget = cfg.TAKEOFF_TIMEOUT
        if self._waterEscapeAt then
            takeoffBudget = math.max(takeoffBudget, WATER_ESCAPE_TIMEOUT)
        end

        if self._stateTimer >= takeoffBudget then
            if self._waterEscapeAt then
                AA.Log:Warn("Flight", "water escape timed out after %.0fs, still swimming.",
                    GetTime() - self._waterEscapeAt)
                self._waterEscapeAt, self._waterJumpAt = nil, nil
            end
            AA.Log:Warn("Flight", "Takeoff timeout, falling back to ground path")
            self:_setState("GROUNDED", "takeoff_timeout")
            if AA.Navigation then
                AA.Navigation._flightMode = false
                -- Nav:_generatePath delegates to the real AANav ground
                -- entry point (_startAANavGround) as of 2026-07-16 -- it
                -- used to be a dead no-op stub here, which left takeoff
                -- failures with nothing to fall back to.
                AA.Navigation:_generatePath(self._destX, self._destY, self._destZ)
            end
            return
        end

        -- Travel Form safety: never RUN forward until we're actually in
        -- Travel/Flight Form. In a flyable area Travel Form IS the flying
        -- (bird) form, but if it isn't active yet (e.g. combat knocked the
        -- Druid into Moonkin/caster form) holding MoveForwardStart just
        -- sprints us on foot -- straight off a cliff. So while flightForm is
        -- requested and we're not yet flying, hold everything, (re)establish
        -- the form, and wait -- the TAKEOFF_TIMEOUT abort above still bounds
        -- this so a stuck cast can't hang TAKEOFF forever.
        if self._flightForm and not isFlying then
            local curForm
            pcall(function() curForm = AA.Unit and AA.Unit.Form and AA.Unit.Form("player") end)
            local inForm = (curForm == "travel" or curForm == "flight")
            if not inForm then
                if self._fwdHeld then pcall(function() Host.Unlock(Host.MoveForwardStop) end); self._fwdHeld = false end
                if self._ascHeld then pcall(function() Host.Unlock(Host.AscendStop) end); self._ascHeld = false end
                -- Drop a WRONG shapeshift form (Moonkin/Cat/Bear) first, same
                -- as navigation.lua's _ensureMounted -- casting Travel Form
                -- over a real, different form can silently no-op.
                if curForm ~= nil then pcall(function() Host.Unlock(Host.CancelShapeshiftForm) end) end
                -- Throttle the (re)cast so a stuck TAKEOFF doesn't spam it
                -- every tick.
                local nowF = GetTime()
                if not self._flightFormRecastAt or (nowF - self._flightFormRecastAt) > 0.5 then
                    self._flightFormRecastAt = nowF
                    -- Resolve a locale-safe spell name from the ID, same
                    -- pattern as navigation.lua's _ensureMounted flight-form cast.
                    local spellName
                    if type(self._flightForm) == "number" then
                        local okName, info = pcall(function()
                            return C_Spell and C_Spell.GetSpellInfo and C_Spell.GetSpellInfo(self._flightForm)
                        end)
                        if okName and info and info.name then spellName = info.name end
                    elseif type(self._flightForm) == "string" then
                        spellName = self._flightForm
                    end
                    spellName = spellName or "Travel Form"
                    local castOk = pcall(Host.Unlock, Host.CastSpellByName, spellName)
                    if not castOk and type(self._flightForm) == "number" then
                        pcall(Host.Unlock, Host.CastSpellByID, self._flightForm)
                    end
                end
                return
            end
        end

        -- Get airborne: forward + launch. PRIMARY launch (both mounted
        -- dragonriding AND flight-form) is CASTING Skyward Ascent -- the
        -- actual skyriding "launch" mechanic that physically shoots you
        -- up/forward off the ground, not a bare hold-Ascend key. A held
        -- jump/ascend input from a dead stop only performs (at most) a
        -- single discrete Jump and then does nothing further -- that's the
        -- earlier "TAKEOFF never ascends" bug (z stays ~0-7, pitch ~0,
        -- hDist growing while MoveForwardStart just runs it along the
        -- ground). Jump-tap is now only a ~1s FALLBACK nudge alongside
        -- continued Ascent attempts, for the rare case Ascent alone doesn't
        -- get us up (still no vigor, cast blocked, etc). Retargeting while
        -- already airborne (isFlying true) skips this whole block via the
        -- isFlying check above.
        Host.Unlock(Host.MoveForwardStart)
        -- Tracks the persistent forward-hold's real on/off state (see the
        -- committed-dive overshoot fix in GATHER_OVERHEAD, further below) --
        -- a fresh takeoff always (re-)takes the hold.
        self._fwdHeld = true
        if self._static then
            local groundZ = self._takeoffGroundZ
            if not groundZ then
                groundZ = pz
                self._takeoffGroundZ = pz
            end
            local airborne = isFalling or (pz > groundZ + 1.0)

            if airborne then
                if not self._ascHeld then
                    pcall(function() Host.Unlock(Host.JumpOrAscendStart) end)
                    self._ascHeld = true
                end
            else
                self._takeoffGroundZ = pz
                if self._ascHeld then
                    pcall(function() Host.Unlock(Host.AscendStop) end)
                    self._ascHeld = false
                end

                if self._flightForm then
                    self:_launchAscent()

                    if self._stateTimer >= 1.0 then
                        local nowT = GetTime()
                        if not self._lastJumpTap or (nowT - self._lastJumpTap) > cfg.TAKEOFF_JUMP_RETAP_INTERVAL then
                            self._lastJumpTap = nowT
                            pcall(function() Host.Unlock(Host.JumpOrAscendStart) end)
                            pcall(function() Host.Unlock(Host.AscendStop) end)
                        end
                    end
                else
                    local nowT = GetTime()
                    if not self._lastJumpTap or (nowT - self._lastJumpTap) > cfg.TAKEOFF_JUMP_RETAP_INTERVAL then
                        self._lastJumpTap = nowT
                        pcall(function() Host.Unlock(Host.JumpOrAscendStart) end)
                        pcall(function() Host.Unlock(Host.AscendStop) end)
                    end
                end
            end
        else
            -- Mounted dragonriding: Skyward Ascent launches off the ground.
            if not self:_launchAscent() then
                _castTracked(SPELLS.SURGE_FORWARD)
            end
        end

    -- ===================== CLIMBING =====================
    elseif self._state == "CLIMBING" then
        -- Reactive terrain following: scan nearby terrain only (not full lookahead)
        -- During climb we just need to clear what's around us, not what's 150yd ahead
        local gatherCruise = self._gather or self._flythrough
        local nearbyHigh, _, _, fanHigh = _scanTerrainAhead(px, py, pz, idealFacing, self._destX, self._destY, gatherCruise)
        local wantAlt
        if gatherCruise then
            -- BOUNDED terrain-adaptive cruise: base = ground DIRECTLY below
            -- the player (NOT max(fanHigh, nearbyHigh) -- that's the runaway
            -- bug over tall trees/spires, see _gatherBoundedAlt), with only a
            -- capped pop for a genuine obstacle ahead.
            local groundRef = _getTerrainBelow(px, py, pz)
            wantAlt = _gatherBoundedAlt(groundRef, fanHigh)
            -- Forward MATRIX proactive climb (see _forwardTerrainMatrix/
            -- _gatherForwardClearAlt above): only ever RAISES wantAlt, to
            -- climb over a broad wall before reaching it. Throttled on the
            -- same cadence as the obstacle scan below (self._terrainCheckTimer
            -- / cfg.TERRAIN_CHECK_INTERVAL) -- reads the shared timer (never
            -- resets it, the obstacle-scan block below still owns that) and
            -- caches the result (self._fwdMatrixHigh) between throttled ticks
            -- so this never adds per-frame rays.
            if self._terrainCheckTimer >= cfg.TERRAIN_CHECK_INTERVAL then
                local okFwd, fwdZ = pcall(_forwardTerrainMatrix, px, py, pz, idealFacing)
                self._fwdMatrixHigh = (okFwd and fwdZ) or nil
            end
            wantAlt = _gatherForwardClearAlt(groundRef, wantAlt, self._fwdMatrixHigh)
            -- Ceiling clamp (gather/flythrough only, see _gatherCeilingClamp):
            -- a low roof/ledge close above retargets to the terrain/ceiling
            -- MIDPOINT instead of terrain+margin -- unchanged when open sky
            -- or a comfortably large gap. Applied LAST (after the forward
            -- climb boost above) so a low roof still wins over a wall
            -- further down the route. Never touches the node-committed
            -- dive (GATHER_OVERHEAD's own fixed landZ-relative target never
            -- calls _gatherBoundedAlt at all).
            wantAlt = _gatherCeilingClamp(px, py, groundRef, wantAlt)
        else
            -- BOUNDED at destZ + cfg.TRAVEL_MAX_CRUISE_ABOVE_DEST (see
            -- _travelBoundedAlt / cfg comment) -- garbage terrain-scan
            -- fallback readings over a void/floating-island gap can no
            -- longer drag this into an unbounded runaway climb.
            wantAlt = _travelBoundedAlt(nearbyHigh + cfg.CRUISE_BUFFER, self._destZ)
            -- Forward MATRIX proactive climb, flight-form-only (self._gather
            -- and self._flythrough are both false in this branch -- default
            -- mounted-dragonriding travel/quest flight, self._flightForm
            -- false too, is COMPLETELY UNTOUCHED, byte-identical: this whole
            -- sub-block never runs for it). Reuses the same scan/combine as
            -- the gather/flythrough branch above, based on the terrain
            -- directly below the player (mirrors _gatherBoundedAlt's own
            -- groundRef choice) since a flight-form leg has no gather-style
            -- destZ-relative cruise base of its own to raise.
            if self._flightForm then
                local groundRef = _getTerrainBelow(px, py, pz)
                if self._terrainCheckTimer >= cfg.TERRAIN_CHECK_INTERVAL then
                    local okFwd, fwdZ = pcall(_forwardTerrainMatrix, px, py, pz, idealFacing)
                    self._fwdMatrixHigh = (okFwd and fwdZ) or nil
                end
                wantAlt = _gatherForwardClearAlt(groundRef, wantAlt, self._fwdMatrixHigh)
            end
        end

        -- Lerp target UP fast (safety), keep it from dropping during climb
        if wantAlt > self._targetAltitude then
            self._targetAltitude = _lerp(self._targetAltitude, wantAlt, cfg.ALT_LERP_UP)
        end

        -- Ease climb pitch as we approach target altitude. Moved earlier
        -- (was after the facing block below) so the collision-based
        -- go-around check just below can use it as the forward probe pitch,
        -- and override it when suppressing a doomed climb-over. Pure
        -- function of altRemaining (already final at this point), no other
        -- code between the old and new location touches it -- relocation is
        -- behavior-neutral by itself.
        local altRemaining = self._targetAltitude - pz
        local climbPitch
        if altRemaining > 30 then
            climbPitch = cfg.MAX_CLIMB_PITCH  -- steep climb when far below (SetMaxClimb)
        elseif altRemaining > 10 then
            climbPitch = 0.4  -- moderate as we get close
        else
            climbPitch = 0.15 -- gentle leveling off
        end

        -- Lateral obstacle avoidance (gather/flythrough/flight-form): steer
        -- around a tall/steep obstacle instead of climbing over it -- the
        -- PRIMARY response to an obstacle ahead. Falls back to climbing
        -- straight at it (yaw bias 0) when disabled, out of scope, or when
        -- neither side reads clearly better (a long ridge). Default mounted
        -- dragonriding is byte-identical: lateralScope is false there, so
        -- lateralYaw is always 0 and this lerps 0->0, i.e. unchanged facing.
        local lateralScope = gatherCruise or self._flightForm
        local lateralYaw = lateralScope and self:_lateralAvoidSteer(px, py, pz, idealFacing, fanHigh, gatherCruise) or 0

        -- Collision-based tall-obstacle check (gather/flythrough/flight-form
        -- only): _lateralAvoidSteer above only sees the terrain HEIGHTMAP
        -- (fanHigh), so it's blind to a thin WMO pillar or sheer cliff face
        -- that never registers as a terrain rise -- the actual
        -- ram-into-pillars/grind-up-the-cliff bug. Reuse the CRUISING
        -- obstacle scanner (which now runs the climb-vs-around cost model,
        -- cfg.CLIMB_OVER_MAX_YD / SetClimbOverMax) so a real forward hit too
        -- tall to climb forces the same go-around here. Throttled on the
        -- existing per-tick obstacle-scan cadence
        -- (self._terrainCheckTimer / cfg.TERRAIN_CHECK_INTERVAL, shared with
        -- the CRUISING scan since only one state runs per tick) so this
        -- never adds per-frame rays. The collision decision WINS over the
        -- terrain-only lateralYaw/climbPitch above when it has an opinion
        -- (overrides them below); the terrain hint applies otherwise --
        -- same priority rule as the CRUISING path.
        if lateralScope and self._terrainCheckTimer >= cfg.TERRAIN_CHECK_INTERVAL then
            self._terrainCheckTimer = 0
            local yawTarget, pitchTarget, _, climbSuppressed, fwdHit, obsM = _scanObstacles(px, py, pz, idealFacing, climbPitch)
            self._climbOverSuppressed = climbSuppressed or false
            -- Latch the matrix verdict for telemetry and for the wedge
            -- watchdog's re-plan gate (see cfg.OBS_MATRIX_FRESH_SECS).
            if obsM then self._obsMatrix = obsM; self._obsMatrixAt = GetTime() end
            if climbSuppressed then
                lateralYaw = yawTarget
                climbPitch = pitchTarget -- 0: suppress the climb, turn instead
                self._lateralAvoidSide = ((yawTarget > 0) and 1) or ((yawTarget < 0) and -1) or self._lateralAvoidSide
                self._lateralAvoidCommitUntil = GetTime() + cfg.LATERAL_AVOID_COMMIT_SECS
            elseif fwdHit and fwdHit <= cfg.CLIMB_REACTIVE_TRIGGER_DIST and altRemaining > 10 then
                -- Reactive steep climb (gather/flythrough/flight-form only,
                -- same scope as the go-around above): a REAL forward
                -- obstacle is closing in (climbSuppressed is false here, so
                -- this is NOT a go-around candidate -- the go-around always
                -- wins via the branch above, per priority rule #1). Ramp
                -- climbPitch up from the normal altRemaining-tier value
                -- toward a steep pitchCap proportional to proximity (closer
                -- = steeper) -- "if looking flat at 0, increase angle to
                -- 80/90 depending on whats in front and how fast its coming"
                -- (user's words). pitchCap itself tapers back down to the
                -- normal MAX_CLIMB_PITCH once altRemaining < 20 -- this is
                -- what keeps the steep climb from ever driving us up into a
                -- ceiling the target was already capped to avoid (see
                -- _gatherCeilingClamp): a ceiling-lowered self._targetAltitude
                -- means altRemaining shrinks and hits that taper sooner, and
                -- once altRemaining <= 10 (checked above) this whole block
                -- is skipped and climbPitch reverts to the plain gentle-
                -- leveling tier regardless of proximity.
                local proximity = 1.0 - (fwdHit / cfg.CLIMB_REACTIVE_TRIGGER_DIST)
                local pitchCap = (altRemaining >= 20) and cfg.CLIMB_REACTIVE_MAX_PITCH or cfg.MAX_CLIMB_PITCH
                local steepPitch = climbPitch + (pitchCap - climbPitch) * proximity
                climbPitch = min(max(climbPitch, steepPitch), pitchCap)
            end
        end

        self._steerYawOffset = _lerp(self._steerYawOffset or 0, lateralYaw, cfg.AVOID_LERP)
        if abs(self._steerYawOffset) < 0.01 then self._steerYawOffset = 0 end
        -- Smooth turning (gather/flythrough/flight-form): ease the BASE
        -- facing toward the desired heading at cfg.TURN_RATE instead of
        -- snapping -- default mounted dragonriding is untouched (lateralScope
        -- false -> raw SetPlayerFacing, same as before).
        local desiredFacing = _normAngle(idealFacing + self._steerYawOffset)
        if lateralScope then
            Host.Unlock(Host.SetPlayerFacing, self:_slewYaw(desiredFacing, elapsed, Host.ObjectFacing(player)))
        else
            self._slewFacing = nil
            Host.Unlock(Host.SetPlayerFacing, desiredFacing)
        end
        local smoothRate = (AA.Config:Get("nav.fly_pitch_smooth_pct") or 15) / 100
        local currentPitch = Host.GetPitch(player) or 0
        Host.Unlock(Host.SetPitch, player, _lerp(currentPitch, climbPitch, smoothRate))
        _syncMovement()

        -- Gather/flythrough/flight-form CLIMBING: DEFAULT climb thrust is
        -- nose-up pitch + Surge Forward (thrust along the facing vector, so
        -- a nose-up pitch turns it into an efficient, vigor-cheap climb --
        -- much cheaper than spamming Skyward Ascent every tick) instead of
        -- Ascent-as-routine-thrust. Skyward Ascent is reserved for: (a)
        -- standstill/ground launch (TAKEOFF/_launchAscent, separate path),
        -- (b) urgent/steep vertical when something's directly ahead and
        -- there's no room for a forward-vector climb, and (c) the
        -- sinking/stall recovery re-pop (climb-boost block below). Default
        -- mounted dragonriding (no gather/flythrough/flightForm) and pure
        -- ghost flight (no spellbook) are UNCHANGED.
        local climbScope = gatherCruise or self._flightForm
        local hasSpellbook = (not self._static) or self._flightForm
        if climbScope and hasSpellbook then
            self:_maybeSecondWind(cfg.ASCENT_RESERVE)

            -- Urgent/blocked check: something close directly ahead at the
            -- current climb pitch means there's no room for a forward-vector
            -- climb -- Skyward Ascent's near-vertical launch is the right
            -- tool instead of flying straight at it under Surge Forward.
            -- Suppressed when the collision go-around above is active
            -- (self._climbOverSuppressed): a near-vertical Ascent launch
            -- there would just be climbing the pillar a different way --
            -- Surge Forward (thrust only, climbPitch already leveled and
            -- yaw already turning around it) is the right tool instead.
            local blockedAhead = false
            pcall(function()
                local aheadX = px + cos(idealFacing) * 25
                local aheadY = py + sin(idealFacing) * 25
                local aheadZ = pz + sin(climbPitch) * 25
                blockedAhead = _rayHit(px, py, pz, aheadX, aheadY, aheadZ) ~= nil
            end)

            if self._static then
                self:_staticThrust(pz)
            end

            if blockedAhead and not self._climbOverSuppressed then
                self:_launchAscent()
            else
                -- Wall-climb burst: a genuine big altitude deficit still to
                -- close (the matrix-raised wall-clear target from CRUISING's
                -- escalation above, cfg.WALL_CLIMB_TRIGGER_YD, or any other
                -- big climb) prefers Whirling Surge's fast forward+up burst
                -- over the plain Surge Forward thrust -- "when ascending
                -- FAST use Whirling Surge" (owner). Gated/throttled entirely
                -- by the existing 1-charge/30s tracking (_castTracked
                -- already refuses and returns false when no charge is up,
                -- same as every other tracked-spell call site), so this can
                -- never be spammed -- it falls straight back to Surge
                -- Forward (cheap/plentiful, 6 charges/6s) once the charge is
                -- spent, exactly the default climb thrust used the rest of
                -- the time.
                if not (altRemaining > cfg.WALL_CLIMB_TRIGGER_YD and _castTracked(SPELLS.WHIRLING_SURGE)) then
                    _castTracked(SPELLS.SURGE_FORWARD)
                end
            end
        elseif self._static then
            self:_staticThrust(pz)   -- hold Ascend toward target altitude
        else
            -- Skyward Ascent is PRIMARY for altitude gain, Surge Forward as
            -- fallback. Second Wind proactively tops up before we hit the
            -- reserve floor so climb never stalls mid-air.
            self:_maybeSecondWind(cfg.ASCENT_RESERVE)
            if not _castTracked(SPELLS.SKYWARD_ASCENT) then
                _castTracked(SPELLS.SURGE_FORWARD)
            end
        end

        -- Climb-boost re-cast (gather/flythrough/flight-form only): the
        -- default pitch+Surge-Forward climb above can still sink or crawl
        -- (weak thrust, bad angle, momentum loss). Skyward Ascent is the
        -- RECOVERY tool here -- pop a charge promptly, via the same
        -- vigor-ensuring _launchAscent path, whenever we're reversing
        -- (losing altitude) or climbing too slowly while still meaningfully
        -- below target -- i.e. exactly the "Surge-climb isn't gaining"
        -- fallback. This is the SAVE attempt before the stuck-climb
        -- watchdog below gives up: if it gets us climbing again, the
        -- watchdog's own progress tracking resets naturally and never trips.
        -- Skipped for pure ghost/no-mount flight (self._static without
        -- self._flightForm) -- no spellbook to cast with. Also skipped while
        -- the collision go-around above is suppressing the climb
        -- (self._climbOverSuppressed): re-popping Skyward Ascent here would
        -- undo the go-around by forcing altitude gain straight at the same
        -- unclimbable obstacle -- the existing stuck-climb watchdog below
        -- (progress-based, unmodified) is what decides to give up.
        local climbBoostScope = gatherCruise or self._flightForm
        if climbBoostScope and (not self._static or self._flightForm) and not self._climbOverSuppressed then
            local nowB = GetTime()
            local prevBoostZ = self._climbBoostZ
            local prevBoostT = self._climbBoostTime
            local descending = false
            local climbRate = nil
            if prevBoostZ and prevBoostT and (nowB - prevBoostT) >= cfg.CLIMB_BOOST_RATE_WINDOW then
                local dtB = nowB - prevBoostT
                climbRate = (pz - prevBoostZ) / dtB
                descending = (pz - prevBoostZ) < -0.05  -- small dead-zone vs float jitter
                self._climbBoostZ = pz
                self._climbBoostTime = nowB
            elseif not prevBoostZ then
                self._climbBoostZ = pz
                self._climbBoostTime = nowB
            end

            local altShort = self._targetAltitude - pz
            local climbFailing = descending
                or (climbRate ~= nil and climbRate < cfg.CLIMB_BOOST_RATE_MIN and altShort > cfg.CLIMB_BOOST_ALT_MIN)

            if climbFailing then
                local lastBoost = self._lastClimbBoostTime or 0
                if (nowB - lastBoost) >= cfg.CLIMB_BOOST_THROTTLE then
                    self._lastClimbBoostTime = nowB
                    self:_launchAscent()
                end
            end
        end

        -- Stuck-climb watchdog (gather/flythrough only, explicit user ask):
        -- the BOUNDED target above should normally be reachable, but as a
        -- safety net -- if altitude stops making real progress, don't loop
        -- CLIMBING forever chasing it. IMPORTANT: dumping straight to
        -- CRUISING while still well below target used to be exactly what
        -- caused a real sink-and-wedge (CRUISING pancaked into terrain and
        -- froze -- see the anti-wedge watchdog below). So: only ACCEPT the
        -- CRUISING handoff when we're actually near cruise altitude already
        -- or genuinely blocked; otherwise extend and keep climbing (the
        -- climb-boost above is already re-popping Ascent every tick it's
        -- failing) instead of forcing a low-altitude CRUISING.
        if gatherCruise then
            local prevZ = self._climbLastZ
            if not prevZ or pz > prevZ + cfg.CLIMB_PROGRESS_MIN then
                self._climbLastZ = pz
                self._climbProgressTime = GetTime()
                self._climbStuckExtensions = 0
            end
            local stuckElapsed = GetTime() - (self._climbProgressTime or GetTime())
            if stuckElapsed >= cfg.CLIMB_STUCK_SECS then
                local aheadClear = true
                pcall(function()
                    local aheadX = px + cos(idealFacing) * 40
                    local aheadY = py + sin(idealFacing) * 40
                    aheadClear = not _rayHit(px, py, pz, aheadX, aheadY, pz)
                end)
                local altShort = self._targetAltitude - pz
                local clrNow = pz - _getTerrainBelow(px, py, pz)
                local avoidanceActive = self._lateralAvoidSide ~= nil
                local avoidanceFairShot = avoidanceActive and self._lateralAvoidStartTime
                    and (GetTime() - self._lateralAvoidStartTime) >= cfg.CLIMB_STUCK_SECS
                local genuinelyBlocked = ((not aheadClear) or (clrNow < cfg.CLIMB_STUCK_BLOCKED_CLR_MAX))
                    and (not avoidanceActive or avoidanceFairShot)
                local extensions = self._climbStuckExtensions or 0

                -- Voidstorm-pit guard: genuinely blocked (wall/ceiling,
                -- clrNow tiny) AND still a huge (>MAX_CLIMB_DELTA_YD)
                -- altitude deficit means "forcing CRUISING" below would just
                -- relocate the exact same unclimbable wall into CRUISING's
                -- own altitude-seeking logic -- which is what produced the
                -- real 90s freeze (z pinned at -267, tgt=-187, clr=0, spd=0,
                -- never recovering because CRUISING's wedge check stayed
                -- suppressed the whole time). Abort the leg cleanly instead
                -- -- the plugin/nav layer re-paths on the ground (same
                -- pattern as the ceiling-egress no-candidate abort).
                if genuinelyBlocked and altShort > cfg.MAX_CLIMB_DELTA_YD then
                    AA.Log:Warn("Flight",
                        "CLIMBING blocked with a huge (%.0fyd) altitude deficit (z=%.0f tgt=%.0f clr=%.0f), aborting leg instead of forcing an unreachable CRUISING",
                        altShort, pz, self._targetAltitude, clrNow)
                    self:_abortGrounded("climb_blocked_huge_delta")
                    return
                end

                if altShort <= cfg.CLIMB_STUCK_CRUISE_ALT_MAX or genuinelyBlocked
                   or extensions >= cfg.CLIMB_STUCK_MAX_EXTENSIONS then
                    AA.Log:Debug("Flight",
                        "CLIMBING stuck (no progress %.1fs, z=%.0f tgt=%.0f altShort=%.0f blocked=%s ext=%d), forcing CRUISING",
                        stuckElapsed, pz, self._targetAltitude, altShort, tostring(genuinelyBlocked), extensions)
                    self._targetAltitude = pz + cfg.GATHER_SKIM_FLOOR
                    self._climbLastZ = nil
                    self._climbProgressTime = nil
                    self._climbStuckExtensions = nil
                    self._climbBoostZ = nil
                    self._climbBoostTime = nil
                    self._lastClimbBoostTime = nil
                    -- Suppress CRUISING's own wall-climb escalation (see
                    -- there) for a short grace window -- otherwise CRUISING
                    -- would recompute the same matrix-raised target next
                    -- tick and immediately re-enter the exact climb this
                    -- watchdog just gave up on, flapping CLIMBING<->CRUISING
                    -- forever instead of giving lateral avoidance/the next
                    -- scan a chance to find a different way around.
                    self._wallClimbSuppressUntil = GetTime() + cfg.WALL_CLIMB_ESCALATE_SUPPRESS_SECS
                    self:_setState("CRUISING", ("stuck-climb escape: z=%.0f"):format(pz))
                    return
                else
                    self._climbStuckExtensions = extensions + 1
                    self._climbProgressTime = GetTime()
                    self:_launchAscent()
                    AA.Log:Debug("Flight",
                        "CLIMBING stuck but %.0fyd below target and path clear, extending climb instead of forcing low CRUISING (attempt %d/%d)",
                        altShort, extensions + 1, cfg.CLIMB_STUCK_MAX_EXTENSIONS)
                end
            end
        else
            -- Non-gather (default/travel) deadlock guard: the target is now
            -- BOUNDED at destZ + cfg.TRAVEL_MAX_CRUISE_ABOVE_DEST (see
            -- _travelBoundedAlt), so CLIMBING should always reach it in the
            -- normal case. This is the fall-through safety net for the rare
            -- genuinely-blocked case (a real obstruction, not a garbage scan)
            -- so a leg that truly cannot climb never loops forever -- mirrors
            -- the gather Voidstorm-pit abort above, scoped ONLY to the
            -- abort path (never touches the gather-only extend/force-CRUISING
            -- tuning, which stays exactly as it was -- explicit prior user ask).
            local prevZ = self._travelClimbLastZ
            if not prevZ or pz > prevZ + cfg.CLIMB_PROGRESS_MIN then
                self._travelClimbLastZ = pz
                self._travelClimbProgressTime = GetTime()
            end
            local stuckElapsed = GetTime() - (self._travelClimbProgressTime or GetTime())
            if stuckElapsed >= cfg.CLIMB_STUCK_SECS then
                local altShort = self._targetAltitude - pz
                if altShort > cfg.MAX_CLIMB_DELTA_YD then
                    local aheadClear = true
                    pcall(function()
                        local aheadX = px + cos(idealFacing) * 40
                        local aheadY = py + sin(idealFacing) * 40
                        aheadClear = not _rayHit(px, py, pz, aheadX, aheadY, pz)
                    end)
                    local clrNow = pz - _getTerrainBelow(px, py, pz)
                    local genuinelyBlocked = (not aheadClear) or (clrNow < cfg.CLIMB_STUCK_BLOCKED_CLR_MAX)
                    if genuinelyBlocked then
                        AA.Log:Warn("Flight",
                            "CLIMBING (travel) blocked with a huge (%.0fyd) altitude deficit (z=%.0f tgt=%.0f clr=%.0f), aborting leg instead of climbing forever",
                            altShort, pz, self._targetAltitude, clrNow)
                        self:_abortGrounded("climb_blocked_huge_delta_travel")
                        return
                    end
                end
                -- Not (yet) genuinely blocked -- re-arm the window instead of
                -- spamming the checks above every tick.
                self._travelClimbLastZ = nil
                self._travelClimbProgressTime = nil
            end
        end

        if pz >= self._targetAltitude then
            self:_setState("CRUISING", ("altitude: %.0f, dist: %.0fyd"):format(pz, hDist))
        end

    -- ===================== CRUISING =====================
    -- Reactive terrain following: scan sphere, set target = terrain + buffer,
    -- lerp UP fast / DOWN slow for smooth flight. Pure-pursuit toward dest.
    elseif self._state == "CRUISING" then
        -- Scan terrain around and ahead (with fan data for lateral avoidance).
        -- Gather/flythrough pass gatherMode=true to tighten the sphere radii
        -- (cfg.GATHER_SCAN_RADII) so distant unrelated hills don't drag the skim
        -- altitude up; fanHigh is the path-only ground reference used below.
        local gatherCruise = self._gather or self._flythrough
        local nearbyHigh, lookaheadHigh, fanData, fanHigh = _scanTerrainAhead(px, py, pz, idealFacing, self._destX, self._destY, gatherCruise)
        local terrainBelow = _getTerrainBelow(px, py, pz)
        self._lastFanData = fanData  -- store for visualization

        local wantAlt
        if gatherCruise then
            -- BOUNDED terrain-adaptive ROUTE cruise: base = ground DIRECTLY
            -- below the player (terrainBelow), capped pop for a genuine
            -- obstacle ahead (fanHigh), hard-ceilinged -- see
            -- _gatherBoundedAlt. NOT max(fanHigh, ...): that unbounded form
            -- is what chased a runaway ~900yd target over tall trees/spires
            -- (CLIMBING could never catch up and looped forever). cfg.ALT_LERP_UP
            -- (fast, below) pops us over rises; cfg.ALT_LERP_DOWN (slow) eases
            -- back down once the obstacle is behind us. This is the ONLY
            -- altitude the gather/flythrough route flies at -- the ONLY
            -- descent is the deliberate node dive in APPROACHING/DESCENDING
            -- below. Flythrough uses this exact same cruise profile (it
            -- never lands, see below).
            local groundRef = terrainBelow
            wantAlt = _gatherBoundedAlt(groundRef, fanHigh)

            -- Real-node pop (non-flythrough gather ONLY): guarantee a minimum
            -- altitude above the node itself (in case terrain dipped right
            -- before it) so the upcoming APPROACHING dive always reads as a
            -- decisive nose-dive. Flythrough never pops -- it never dives.
            if self._gather and not self._flythrough and hDist < cfg.GATHER_POP_DIST then
                local nodeGroundZ = _getTerrainBelow(self._destX, self._destY, self._destZ + 100)
                wantAlt = max(wantAlt, nodeGroundZ + cfg.GATHER_POP_ALT)
            end

            -- Forward MATRIX proactive climb (see _forwardTerrainMatrix/
            -- _gatherForwardClearAlt above, and CLIMBING's identical call) --
            -- climb over a broad wall ahead of the route BEFORE arriving at
            -- it, instead of only reacting once already grinding against its
            -- base (the reported wedge-sidestep-forever bug). Only ever
            -- RAISES wantAlt. Throttled on the same cadence as the obstacle
            -- scan below (self._terrainCheckTimer / cfg.TERRAIN_CHECK_INTERVAL)
            -- -- reads the shared timer (never resets it, the obstacle-scan
            -- block below still owns that) and caches between throttled
            -- ticks so this never adds per-frame rays.
            if self._terrainCheckTimer >= cfg.TERRAIN_CHECK_INTERVAL then
                local okFwd, fwdZ = pcall(_forwardTerrainMatrix, px, py, pz, idealFacing)
                self._fwdMatrixHigh = (okFwd and fwdZ) or nil
            end
            wantAlt = _gatherForwardClearAlt(groundRef, wantAlt, self._fwdMatrixHigh)

            -- Ceiling clamp (see _gatherCeilingClamp / CLIMBING's identical
            -- call) -- applied LAST so it's the final word on wantAlt
            -- regardless of the node-pop/forward-climb above: a low roof
            -- over a node still gets centered, never re-popped back up into
            -- it.
            wantAlt = _gatherCeilingClamp(px, py, groundRef, wantAlt)
        else
            -- Desired altitude: highest scanned terrain + buffer, BOUNDED at
            -- destZ + cfg.TRAVEL_MAX_CRUISE_ABOVE_DEST (see _travelBoundedAlt)
            -- so a garbage/fallback terrain reading over a void gap can never
            -- drag this into an unbounded runaway climb (real regression:
            -- Voidstorm world-route leg climbed z 25->493+ chasing a target
            -- that ran 61->617 and never reached the ~227yd-away portal).
            wantAlt = _travelBoundedAlt(max(nearbyHigh, lookaheadHigh) + cfg.CRUISE_BUFFER, self._destZ)

            -- Forward MATRIX proactive climb, flight-form-only (self._gather
            -- and self._flythrough are both false in this branch -- default
            -- mounted-dragonriding travel/quest flight, self._flightForm
            -- false too, is COMPLETELY UNTOUCHED, byte-identical: this whole
            -- sub-block never runs for it). See CLIMBING's identical branch.
            if self._flightForm then
                local groundRef = terrainBelow
                if self._terrainCheckTimer >= cfg.TERRAIN_CHECK_INTERVAL then
                    local okFwd, fwdZ = pcall(_forwardTerrainMatrix, px, py, pz, idealFacing)
                    self._fwdMatrixHigh = (okFwd and fwdZ) or nil
                end
                wantAlt = _gatherForwardClearAlt(groundRef, wantAlt, self._fwdMatrixHigh)
            end

            -- Near destination, blend toward dest altitude so we don't overshoot high
            if hDist < cfg.DEST_BLEND_DIST then
                local destTerrainZ = _getTerrainBelow(self._destX, self._destY, self._destZ + 200)
                local destAlt = max(self._destZ, destTerrainZ) + 10
                local blendT = 1.0 - (hDist / cfg.DEST_BLEND_DIST)
                wantAlt = _lerp(wantAlt, destAlt, blendT)
            end
        end

        -- Lerp target: UP fast (safety), DOWN slow (smooth descent)
        if wantAlt > self._targetAltitude then
            self._targetAltitude = _lerp(self._targetAltitude, wantAlt, cfg.ALT_LERP_UP)
        else
            self._targetAltitude = _lerp(self._targetAltitude, wantAlt, cfg.ALT_LERP_DOWN)
        end

        -- Safety floor: never go below terrain + 15 (gather/flythrough use a lower
        -- but still safe floor since they're intentionally skimming close to the ground)
        local safetyFloor = gatherCruise and (terrainBelow + cfg.GATHER_SKIM_FLOOR) or (terrainBelow + 15)
        self._targetAltitude = max(self._targetAltitude, safetyFloor)

        -- Wall-climb escalation (gather/flythrough/flight-form CRUISING
        -- only, see cfg.WALL_CLIMB_TRIGGER_YD comment): the forward MATRIX
        -- above only ever RAISES self._targetAltitude to clear a wall ahead
        -- -- it never makes CRUISING actually reach it, and CRUISING's own
        -- pure-pursuit pitch a few lines below is clamped to a shallow
        -- +-0.5rad (~28deg) -- far too weak to climb a real wall the matrix
        -- just raised the target to clear, so the aircraft skimmed the
        -- slope instead of climbing it (real log: tgt=570 z=370, altRemaining
        -- =200, clr=1, spd=4-13, "Possible wedge - sidestepping" on repeat
        -- for a full minute, never gaining altitude). Escalate back into
        -- CLIMBING -- which already drives a proper steep ascent
        -- (MAX_CLIMB_PITCH tiers plus the reactive CLIMB_REACTIVE_MAX_PITCH
        -- ~80deg steep-climb, plus the Whirling Surge burst added there) --
        -- only when BOTH a genuine wall-clear is outstanding (altRemaining
        -- > WALL_CLIMB_TRIGGER_YD) AND we're actually close to an obstacle
        -- (low clearance below, or a real forward hit within
        -- CLIMB_REACTIVE_TRIGGER_DIST) -- a big altRemaining alone (e.g.
        -- right after the matrix just bumped the target) is not enough,
        -- that's the normal needAscent/_launchAscent handling below. Never
        -- runs during a committed node dive (self._nodeCommitted descends,
        -- it never wants to climb) or while self._climbOverSuppressed is
        -- actively steering AROUND a thin obstacle with a clear side (a
        -- real go-around, not a wall to climb over) -- and briefly
        -- suppressed right after CLIMBING's own stuck-climb watchdog just
        -- gave up on this same wall (self._wallClimbSuppressUntil) so this
        -- can't immediately re-enter the exact climb CLIMBING just decided
        -- was unreachable, flapping CLIMBING<->CRUISING forever.
        local wallClimbScope = gatherCruise or self._flightForm
        if wallClimbScope and not self._nodeCommitted and not self._climbOverSuppressed then
            local nowWC = GetTime()
            if not (self._wallClimbSuppressUntil and nowWC < self._wallClimbSuppressUntil) then
                local altRemaining = self._targetAltitude - pz
                if altRemaining > cfg.WALL_CLIMB_TRIGGER_YD then
                    local clrNow = pz - terrainBelow
                    local wallClose = clrNow < cfg.CLIMB_STUCK_BLOCKED_CLR_MAX
                    if not wallClose then
                        pcall(function()
                            local aheadX = px + cos(idealFacing) * cfg.CLIMB_REACTIVE_TRIGGER_DIST
                            local aheadY = py + sin(idealFacing) * cfg.CLIMB_REACTIVE_TRIGGER_DIST
                            wallClose = _rayHit(px, py, pz, aheadX, aheadY, pz) ~= nil
                        end)
                    end
                    if wallClose then
                        self:_setState("CLIMBING",
                            ("wall-climb escalation: z=%.0f tgt=%.0f altRemaining=%.0f clr=%.0f"):format(
                                pz, self._targetAltitude, altRemaining, clrNow))
                        return
                    end
                end
            end
        end

        -- Pure pursuit: aim toward dest at target altitude
        local lookX = self._destX
        local lookY = self._destY
        local lookZ = self._targetAltitude

        local lookDX = lookX - px
        local lookDY = lookY - py
        local lookDZ = lookZ - pz
        local lookHDist = (lookDX*lookDX + lookDY*lookDY) ^ 0.5
        local lookFacing = atan2(lookDY, lookDX)
        local lookPitch = atan2(lookDZ, max(lookHDist, 0.1))

        -- Clamp pitch to avoid harsh angles
        lookPitch = max(-0.5, min(0.5, lookPitch))

        -- Lateral terrain avoidance: steer around high terrain if a side is clear.
        -- Lateral obstacle avoidance (gather/flythrough/flight-form) takes
        -- PRIORITY over the coarser fan-based bias when it has an opinion --
        -- it's the deliberate, hysteresis-protected steer-around; fanSteer
        -- remains the fallback (and the only signal at all for default
        -- mounted dragonriding, byte-identical to before).
        -- cfg.LATERAL_AVOID_ENABLED (SetLateralAvoid) is the master toggle for
        -- ALL lateral dodging -- the fan-based bias, the yaw component of the
        -- close-range obstacle scan below, AND _lateralAvoidSteer. It does
        -- NOT touch pitch (the terrain-clearance safety net stays on always
        -- -- see pitchTarget below, never zeroed by this flag). Default true
        -- = byte-identical to pre-toggle behavior.
        local fanSteer = (fanData and fanData.steerYaw or 0)
        if not cfg.LATERAL_AVOID_ENABLED then fanSteer = 0 end
        local lateralScope = gatherCruise or self._flightForm
        local lateralYaw = lateralScope and self:_lateralAvoidSteer(px, py, pz, lookFacing, fanHigh, gatherCruise) or 0
        local steerFallback = (lateralYaw ~= 0) and lateralYaw or fanSteer

        -- Obstacle avoidance (close-range)
        if self._terrainCheckTimer >= cfg.TERRAIN_CHECK_INTERVAL then
            self._terrainCheckTimer = 0
            local yawTarget, pitchTarget, urgency, climbSuppressed, _, obsM = _scanObstacles(px, py, pz, lookFacing, lookPitch)
            if not cfg.LATERAL_AVOID_ENABLED then yawTarget = 0 end
            -- Latch the matrix verdict (see CLIMBING's identical capture).
            if obsM then self._obsMatrix = obsM; self._obsMatrixAt = GetTime() end
            if lateralScope then
                -- Keep self._climbOverSuppressed fresh from CRUISING's own
                -- obstacle scan too (gather/flythrough/flight-form only),
                -- not just CLIMBING's identical capture -- otherwise a
                -- go-around decided the LAST time CLIMBING ran could stay
                -- stale for the rest of a long CRUISING leg, permanently
                -- blocking the wall-climb escalation above (which honors
                -- this flag) even after the thin obstacle is long behind
                -- us. Default mounted dragonriding never reads this field.
                self._climbOverSuppressed = climbSuppressed or false
            end
            if urgency > 0.05 then
                self._steerYawOffset = _lerp(self._steerYawOffset, yawTarget, cfg.AVOID_LERP)
                self._steerPitchOffset = _lerp(self._steerPitchOffset, pitchTarget, cfg.AVOID_LERP)
            else
                self._steerYawOffset = _lerp(self._steerYawOffset, steerFallback, cfg.AVOID_RETURN)
                self._steerPitchOffset = _lerp(self._steerPitchOffset, 0, cfg.AVOID_RETURN)
            end
            if abs(self._steerYawOffset) < 0.01 then self._steerYawOffset = 0 end
            if abs(self._steerPitchOffset) < 0.01 then self._steerPitchOffset = 0 end
        end

        local finalFacing = _normAngle(lookFacing + self._steerYawOffset)
        local finalPitch = max(-0.5, min(0.5, lookPitch + self._steerPitchOffset))

        -- Pitch smoothing
        local smoothRate = (AA.Config:Get("nav.fly_pitch_smooth_pct") or 15) / 100
        local altDiff = abs(pz - self._targetAltitude)
        if altDiff > 15 then
            smoothRate = max(smoothRate, 0.4)
        end
        local currentPitch = Host.GetPitch(player) or 0
        local smoothedPitch = _lerp(currentPitch, finalPitch, smoothRate)

        -- Smooth turning (gather/flythrough/flight-form) -- see CLIMBING.
        if lateralScope then
            Host.Unlock(Host.SetPlayerFacing, self:_slewYaw(finalFacing, elapsed, Host.ObjectFacing(player)))
        else
            self._slewFacing = nil
            Host.Unlock(Host.SetPlayerFacing, finalFacing)
        end
        Host.Unlock(Host.SetPitch, player, smoothedPitch)
        _syncMovement()

        if self._static then
            self:_staticThrust(pz)   -- hold Ascend toward target altitude (forward is held)
        else
            -- Spells: boost forward, gain altitude when below target.
            -- Second Wind proactively tops up vigor before we hit reserve.
            -- ONE thrust-type cast per tick, mutually exclusive (was: a
            -- separate unconditional needAscent cast alongside the
            -- Whirling/Surge cast, relying only on the shared _cast
            -- throttle to avoid a genuine double-cast) - and Ascent is now
            -- reserved for a real deficit (steep/launch-scale), not routine
            -- cruise upkeep, matching the same "prefer pitch+Surge to climb"
            -- strategy CLIMBING already uses. Small deficits are handled by
            -- the pitch/altitude lerp above, same as before.
            local altShort = self._targetAltitude - pz
            local needAscent = altShort > 25

            self:_maybeSecondWind(cfg.ASCENT_RESERVE)

            if needAscent then
                self:_launchAscent()
            elseif abs(self._steerYawOffset) < 0.05 and hDist > cfg.WHIRLING_SURGE_MIN_DIST then
                -- Whirling Surge for long hops (covers ground faster than
                -- Surge Forward) - now charge-tracked (1 charge/30s) via
                -- _castTracked instead of a bare _cast, which used to let it
                -- fire as often as the shared cast throttle allowed despite
                -- its real cooldown (the reported "spell spam").
                _castTracked(SPELLS.WHIRLING_SURGE)
            elseif abs(self._steerYawOffset) < 0.3 then
                _castTracked(SPELLS.SURGE_FORWARD)
            end
        end

        -- Flythrough: NEVER leave CRUISING to land. Fire the arrival callback
        -- (once, deduped) at a small horizontal radius and keep flying at skim
        -- altitude -- the caller (a line-following gathering plugin) re-targets
        -- to the next line point, which calls StartFlight again (resetting
        -- _flythroughArrived); since we're already airborne, the fresh TAKEOFF
        -- state advances straight to CLIMBING/CRUISING next tick with no
        -- visible stop. The character never descends/lands while flythrough.
        if self._flythrough then
            if hDist <= cfg.FLYTHROUGH_ARRIVE_DIST and not self._flythroughArrived then
                self._flythroughArrived = true
                AA.Log:Debug("Flight", "Flythrough arrival at (%.0f,%.0f,%.0f) hDist=%.0f, staying airborne, no descent",
                    self._destX, self._destY, self._destZ, hDist)
                if AA.Navigation then
                    local cb = AA.Navigation._callback
                    if cb then cb(true) end
                end
            end
            return
        end

        -- Transition to APPROACHING (default travel) / GATHER_OVERHEAD (gather
        -- node legs -- horizontal-only transit to directly above the node,
        -- then a straight-down handoff to DESCENDING, see the NODE
        -- OVERHEAD+VERTICAL design note above the state machine) when close
        -- enough to the landing spot. Use server approach altitude if
        -- available, otherwise default 100yd. Gather mode uses a shorter
        -- transition distance (cfg.GATHER_DESCEND_DIST) so more altitude is
        -- still unshed when the overhead transit starts.
        local approachDist = self._gather and cfg.GATHER_DESCEND_DIST or cfg.DESCEND_DIST
        if self._serverLandingData and self._serverLandingData.approach_altitude then
            -- Already at or below approach altitude? Start sooner
            if pz <= self._serverLandingData.approach_altitude + 20 then
                approachDist = cfg.DESCEND_DIST
            end
        end
        if hDist < approachDist then
            if self._gather then
                self:_setState("GATHER_OVERHEAD", ("hDist: %.0fyd, alt: %.0f, tgtAlt: %.0f"):format(hDist, pz, self._targetAltitude))
            else
                self:_setState("APPROACHING", ("hDist: %.0fyd, alt: %.0f, tgtAlt: %.0f"):format(hDist, pz, self._targetAltitude))
            end
        end

    -- ===================== GATHER_OVERHEAD =====================
    -- NODE DIRECT HOMING DIVE (gather node legs ONLY -- flythrough route
    -- waypoints never reach here, and default travel/quest flight is
    -- completely untouched, still using APPROACHING/DESCENDING exactly as
    -- before). A committed node dive (nodeCommittedDive below) no longer
    -- flies to get horizontally overhead the node before descending -- it
    -- aims directly at the node's real 3D point every tick (facing AND
    -- dive pitch both re-aimed at landX/landY/landZ) so horizontal and
    -- vertical distance close together on the same line, same as a real
    -- dive-bomb approach. That is what kills the reported circling: the
    -- old "get overhead first" requirement, combined with a low-altitude-
    -- only early exit that could fire while still far out horizontally,
    -- handed a wide-out aircraft to DESCENDING with residual momentum --
    -- DESCENDING's own continuous re-aim then chased it around in a wide
    -- circle instead of landing (see the comment there). Now the handoff
    -- to DESCENDING only fires once truly close horizontally
    -- (GATHER_DESCEND_RADIUS, the flare radius) -- DESCENDING then only
    -- ever has to do the last few yards of flare/touchdown, reusing its
    -- already-tuned flare/dismount/touchdown logic completely as-is. The
    -- non-committed fallback (defensive only -- this state is never
    -- entered unless self._gather is true, which always implies
    -- self._nodeCommitted here, see below) keeps the original
    -- fly-to-overhead hold behavior byte-for-byte, including its own
    -- GATHER_OVERHEAD_TOL handoff.
    elseif self._state == "GATHER_OVERHEAD" then
        -- === GROUNDED IN AN AIRBORNE STATE = THE LEG IS OVER =============
        --
        -- MEASURED, frozen for 10s straight with the owner watching:
        --
        --   state=GATHER_OVERHEAD hDist=15.5 z=10.0 tgtZ=13.1 alt=-3.1 spd=0.0
        --
        -- Landed 15.5yd from the node and 3 yards BELOW it, speed zero, and
        -- the state never changed. GATHER_OVERHEAD exists to fly HORIZONTALLY
        -- to a point above the node and then descend -- every branch below
        -- assumes we are airborne with altitude to spend. Sitting on the
        -- ground under the node satisfies none of them, so there was no exit
        -- at all: the flight leg never completed, the gatherer stayed in
        -- 'moving', its job never began, and nothing moved again.
        --
        -- This is the owner's report exactly: "it lands a few yards outside
        -- interaction range and waits and does nothing."
        --
        -- Ending the leg here hands the last few yards to ground movement,
        -- which is what should close a gap this small anyway -- the gatherer's
        -- own walk-to-interact sub re-issues a groundOnly MoveTo for precisely
        -- this case.
        --
        -- Guarded on BOTH not-flying and near-zero speed so a legitimate slow
        -- hover mid-descent is not mistaken for a landing, and on a short
        -- horizontal distance so a genuine long transit that clips the ground
        -- still gets to recover rather than being abandoned far out.
        if not isFlying then
            local spd = AA.UnwrapNum(GetUnitSpeed("player")) or 0
            local gx = (self._landX or self._destX) - px
            local gy = (self._landY or self._destY) - py
            local gHDist = (gx * gx + gy * gy) ^ 0.5
            if spd < 0.5 and gHDist <= cfg.GATHER_GROUNDED_HANDOFF_YD then
                self._groundedAt = self._groundedAt or GetTime()
                if (GetTime() - self._groundedAt) >= cfg.GATHER_GROUNDED_HANDOFF_SECS then
                    AA.Log:Debug("Flight",
                        "grounded %.0fyd from the node in GATHER_OVERHEAD (alt %.0f, spd %.1f), ending the flight leg, walking the rest.",
                        gHDist, pz - (self._landZ or self._destZ), spd)
                    self._groundedAt = nil
                    self:_setState("GROUNDED", "landed short -- handing off to ground")
                    -- Reuses the LANDING state's own "landed near destination"
                    -- path rather than inventing a completion: hand the last
                    -- yards to AANav ground and clear the flight-mode flags,
                    -- exactly as an offset landing already does. (A first draft
                    -- called a self:_finishLeg() that does not exist anywhere in
                    -- this file -- it compiled, because Lua resolves that at
                    -- call time, and would have thrown the moment it ran.)
                    self._gather = false
                    self._flythrough = false
                    self._nodeCommitted = false
                    if AA.Navigation then
                        AA.Navigation._flightMode = false
                        AA.Navigation._mountPending = false
                        AA.Navigation:_startAANavGround(self._destX, self._destY, self._destZ)
                    end
                    return
                end
            else
                self._groundedAt = nil
            end
        else
            self._groundedAt = nil
        end

        local landX = self._landX or self._destX
        local landY = self._landY or self._destY
        local landZ = self._landZ or self._destZ
        local landDX = landX - px
        local landDY = landY - py
        local landHDist = (landDX*landDX + landDY*landDY) ^ 0.5
        local landFacing = atan2(landDY, landDX)
        local altAbove = pz - landZ

        local nearbyHigh, _, fanData, fanHigh = _scanTerrainAhead(px, py, pz, landFacing, landX, landY, true)
        local terrainBelow = _getTerrainBelow(px, py, pz)
        self._lastFanData = fanData

        -- Node-committed decisive dive (self._gather and self._nodeCommitted,
        -- never true while self._flythrough -- see the "disregard altitude
        -- clamp" fix note above the state machine). Once a node is
        -- committed, STOP tracking the terrain-follow/cruise-margin
        -- altitude (_gatherBoundedAlt) and the old landZ + OVERHEAD_ALT_MARGIN
        -- hold entirely -- that clamp is exactly what produced the reported
        -- nose-down-then-nose-up oscillation (aiming at the node, then
        -- getting pulled back up toward the held cruise-ish altitude).
        -- Instead the target is pinned directly at a fixed point just above
        -- the node (landZ never changes mid-leg for a committed node dive,
        -- so this can only ever get closer -- trivially monotonic, no
        -- bounce-back-up), and pitch is driven by the REAL dive angle to the
        -- node (same _calcFacingPitch APPROACHING/DESCENDING use), floored
        -- at cfg.GATHER_MAX_DIVE_PITCH instead of the old mild +-0.4 rad
        -- "level/gentle-climb only" clamp -- a genuine decisive nose-dive
        -- instead of a held glide. A minimal terrain-collision floor
        -- (terrainBelow + GATHER_SKIM_FLOOR, applied below regardless of
        -- branch) still guards against diving straight into intervening
        -- ground between here and the node -- that is basic collision
        -- safety, not the cruise/hold clamp being disregarded. The
        -- non-committed fallback below (defensive only -- this state is
        -- never entered unless self._gather is true, which always implies
        -- self._nodeCommitted here since GATHER_OVERHEAD is never entered
        -- while self._flythrough is set, see CRUISING) keeps the prior hold
        -- behavior byte-for-byte.
        local nodeCommittedDive = self._gather and self._nodeCommitted and not self._flythrough
        -- Node-on-a-slope arrival gate (see GATHER_DIVE_ARRIVAL_HDIST): once
        -- genuinely close to the committed node (small landHDist AND small
        -- altAbove), a low clearance reading below/ahead is the node's own
        -- ground/slope, not a wall -- see the obstacle-scan and thrust
        -- blocks below, both gated on this.
        local closeToNode = nodeCommittedDive
            and landHDist < cfg.GATHER_DIVE_ARRIVAL_HDIST
            and altAbove < cfg.GATHER_DIVE_ARRIVAL_HDIST
        local lookPitch
        if nodeCommittedDive then
            self._targetAltitude = landZ + cfg.GATHER_NODE_DIVE_ALT_MARGIN
            local _, idealDivePitch = _calcFacingPitch(px, py, pz, landX, landY, landZ)
            -- Approach-flavor RNG (self._approachSnap, rolled once per node
            -- commit in StartFlight): SNAP allows the full steep dive cap,
            -- SMOOTH floors at a slightly gentler cap. Both are still direct
            -- homing dives at the real 3D angle to the node -- this only
            -- varies how steep that angle is allowed to get, never whether
            -- we fly toward the node.
            local divePitchCap = self._approachSnap and cfg.GATHER_MAX_DIVE_PITCH or cfg.GATHER_SMOOTH_DIVE_PITCH_CAP
            lookPitch = max(idealDivePitch, divePitchCap)
        else
            -- BOUNDED terrain-adaptive altitude (identical shape to CRUISING's
            -- gather profile), additionally floored at landZ + OVERHEAD_ALT_MARGIN
            -- so this phase never dips low enough to start an early dive -- the
            -- ONLY descent happens after the handoff to DESCENDING below.
            local wantAlt = max(_gatherBoundedAlt(terrainBelow, fanHigh), landZ + cfg.GATHER_OVERHEAD_ALT_MARGIN)
            -- Forward MATRIX proactive climb (see _forwardTerrainMatrix/
            -- _gatherForwardClearAlt above, CLIMBING/CRUISING's identical
            -- call) -- gated on `not nodeCommittedDive` (this whole branch
            -- already is one), so the node-committed homing dive above
            -- never gets this forward-climb boost fighting its intentional
            -- descent. Only ever RAISES wantAlt.
            if self._terrainCheckTimer >= cfg.TERRAIN_CHECK_INTERVAL then
                local okFwd, fwdZ = pcall(_forwardTerrainMatrix, px, py, pz, landFacing)
                self._fwdMatrixHigh = (okFwd and fwdZ) or nil
            end
            wantAlt = _gatherForwardClearAlt(terrainBelow, wantAlt, self._fwdMatrixHigh)
            if wantAlt > self._targetAltitude then
                self._targetAltitude = _lerp(self._targetAltitude, wantAlt, cfg.ALT_LERP_UP)
            else
                self._targetAltitude = _lerp(self._targetAltitude, wantAlt, cfg.ALT_LERP_DOWN)
            end
            -- Pitch aims at a point ABOVE the node (the held target altitude),
            -- never at the node itself -- this phase is level/gentle-climb only.
            local lookDZ = self._targetAltitude - pz
            lookPitch = max(-0.4, min(0.4, atan2(lookDZ, max(landHDist, 0.1))))
        end
        self._targetAltitude = max(self._targetAltitude, terrainBelow + cfg.GATHER_SKIM_FLOOR)

        local fanSteer = (fanData and fanData.steerYaw or 0)
        if not cfg.LATERAL_AVOID_ENABLED then fanSteer = 0 end
        local lateralYaw = self:_lateralAvoidSteer(px, py, pz, landFacing, fanHigh, true)
        local steerFallback = (lateralYaw ~= 0) and lateralYaw or fanSteer

        if self._terrainCheckTimer >= cfg.TERRAIN_CHECK_INTERVAL then
            self._terrainCheckTimer = 0
            if closeToNode then
                -- Arrival, not obstacle (see closeToNode/GATHER_DIVE_ARRIVAL_HDIST
                -- above): _scanObstacles' urgency-driven climb-and-accelerate
                -- reaction is EXACTLY what flattened a real dive's pitch
                -- (-0.94 -> 0.00) and shot the aircraft forward over a node
                -- sitting on a slope (real log: hDist 12 -> 36 -> 65 -> 84yd
                -- in successive ticks, then a full wedge-watchdog circle-
                -- back). This close to the committed node, decay both
                -- offsets back toward 0/fallback instead of ever letting an
                -- obstacle reading drive a climb -- the steep dive pitch
                -- (lookPitch) and the speed kill below are what actually
                -- settle onto the node.
                self._steerYawOffset = _lerp(self._steerYawOffset, steerFallback, cfg.AVOID_RETURN)
                self._steerPitchOffset = _lerp(self._steerPitchOffset, 0, cfg.AVOID_RETURN)
            else
                local yawTarget, pitchTarget, urgency = _scanObstacles(px, py, pz, landFacing, lookPitch)
                if not cfg.LATERAL_AVOID_ENABLED then yawTarget = 0 end
                if urgency > 0.05 then
                    self._steerYawOffset = _lerp(self._steerYawOffset, yawTarget, cfg.AVOID_LERP)
                    self._steerPitchOffset = _lerp(self._steerPitchOffset, pitchTarget, cfg.AVOID_LERP)
                else
                    self._steerYawOffset = _lerp(self._steerYawOffset, steerFallback, cfg.AVOID_RETURN)
                    self._steerPitchOffset = _lerp(self._steerPitchOffset, 0, cfg.AVOID_RETURN)
                end
            end
            if abs(self._steerYawOffset) < 0.01 then self._steerYawOffset = 0 end
            if abs(self._steerPitchOffset) < 0.01 then self._steerPitchOffset = 0 end
        end

        local finalFacing = _normAngle(landFacing + self._steerYawOffset)
        -- Committed dive: floor only at the steep dive cap (obstacle-avoid
        -- climb-over still allowed up to +0.3, mirroring how APPROACHING
        -- combines its own dive pitch with steerPitchOffset) -- never
        -- re-clamped back to the mild +-0.4 hold. Non-committed fallback
        -- keeps the old symmetric +-0.4 clamp untouched.
        local finalPitch
        if nodeCommittedDive then
            finalPitch = max(lookPitch, min(0.3, lookPitch + self._steerPitchOffset))
        else
            finalPitch = max(-0.4, min(0.4, lookPitch + self._steerPitchOffset))
        end
        local currentPitch = Host.GetPitch(player) or 0
        local smoothedPitch = _lerp(currentPitch, finalPitch, 0.3)

        -- Approach-flavor RNG (self._approachSnap) applies to facing too,
        -- committed-dive only: SNAP faces the node instantly (bypasses the
        -- smooth _slewFacing turn-rate slew, matching the steeper dive
        -- pitch above); SMOOTH turns via the existing slew exactly as
        -- before. Non-committed fallback always uses the slew, unchanged.
        if nodeCommittedDive and self._approachSnap then
            Host.Unlock(Host.SetPlayerFacing, finalFacing)
            self._slewFacing = finalFacing
        else
            Host.Unlock(Host.SetPlayerFacing, self:_slewYaw(finalFacing, elapsed, Host.ObjectFacing(player)))
        end
        Host.Unlock(Host.SetPitch, player, smoothedPitch)
        _syncMovement()

        -- Handoff radius: the committed dive is aimed at the node itself
        -- (not overhead), so its own speed ramp and DESCENDING handoff both
        -- target GATHER_DESCEND_RADIUS (the flare radius) instead of the
        -- non-committed fallback's tighter overhead alignment tolerance.
        local overheadRadius = nodeCommittedDive and cfg.GATHER_DESCEND_RADIUS or cfg.GATHER_OVERHEAD_TOL

        -- Travel/Flight Form (self._flightForm) can skyride/brake here just
        -- like a real flying mount -- only pure ghost/corpse-run flight
        -- (self._static without self._flightForm, no spellbook) stays on the
        -- held-Ascend-only _staticThrust path below.
        if self._static and not self._flightForm then
            self:_staticThrust(pz)
        else
            self:_maybeSecondWind(cfg.ASCENT_RESERVE)
            local altShort = self._targetAltitude - pz
            if altShort > 25 then
                self:_launchAscent()
            else
                -- Horizontal speed ramp (same shape as APPROACHING's brake):
                -- thrust toward GATHER_APPROACH_MAX_SPEED far out, braking
                -- with Aerial Halt as landHDist closes on overheadRadius so
                -- we settle instead of overshooting it.
                local span = max(cfg.GATHER_DESCEND_DIST - overheadRadius, 1)
                local speedFrac = (landHDist - overheadRadius) / span
                speedFrac = max(0, min(1, speedFrac))
                local hSpeedTarget = speedFrac * cfg.GATHER_APPROACH_MAX_SPEED
                -- Arrival override (closeToNode): NEVER accelerate this
                -- close in, regardless of what the ramp's landHDist-based
                -- target says. The reported fly-into-terrain sequence had
                -- the obstacle-avoidance reaction balloon landHDist back up
                -- mid-approach, which fed straight back into THIS ramp and
                -- read as "far out, thrust up" -- exactly the runaway
                -- accelerate. With the obstacle-avoidance reaction itself
                -- suppressed above, this is now a pure backstop: kill the
                -- target speed to 0 so wantBrake is unconditionally true and
                -- the Surge Forward branch below can never fire close in.
                if closeToNode then hSpeedTarget = 0 end
                local curHSpeed = self._measuredHSpeed or 0
                local wantBrake = closeToNode or (curHSpeed > hSpeedTarget + cfg.GATHER_APPROACH_BRAKE_OVER)
                -- Overshoot fix (committed node dive only). ROOT CAUSE of the
                -- 5yd->33yd-in-one-tick overshoot: MoveForwardStart is a
                -- PERSISTENT hold set once at TAKEOFF (see the comment there)
                -- and was never released again until DESCENDING's own much
                -- narrower brake check (landHDist<~18 or altAbove<8) -- so
                -- this speed ramp's braking intent (hSpeedTarget -> 0 as
                -- landHDist -> overheadRadius) spent the WHOLE approach
                -- fighting a continuously-held accelerate key. Aerial Halt is
                -- a burst brake, not a sustained counter-thrust, so it can
                -- never out-fight a held key -- real telemetry showed
                -- measured speed pinned at 55-65yd/s right up to the
                -- DESCENDING handoff. Tie the forward-hold directly to this
                -- ramp's own want-brake/want-accelerate signal instead of
                -- leaving it permanently on: release it the moment we should
                -- be braking, and only re-take it if we genuinely need to
                -- close distance again (drifted back out).
                if nodeCommittedDive then
                    if wantBrake then
                        if self._fwdHeld ~= false then
                            Host.Unlock(Host.MoveForwardStop)
                            self._fwdHeld = false
                        end
                    elseif landHDist > overheadRadius and curHSpeed < hSpeedTarget and self._fwdHeld == false then
                        Host.Unlock(Host.MoveForwardStart)
                        self._fwdHeld = true
                    end
                end
                -- Aerial Halt gate (2026-07-15): this used to fire on every
                -- tick wantBrake was true (no latch, no radius/pitch check) --
                -- real telemetry showed 6+ "CAST: Aerial Halt" in a row during
                -- a committed node dive while pitch was -0.6..-1.07 (a steep
                -- nose-dive, which lands on the node on its own and needs no
                -- brake -- see GATHER_HALT_MAX_DIVE_PITCH). Now: latched
                -- (self._overheadHaltCast, shared with the handoff burst
                -- below so only ONE of the two ever fires per overhead pass),
                -- only within cfg.GATHER_HALT_RADIUS, and only when NOT
                -- steeply diving.
                if wantBrake and landHDist <= cfg.GATHER_HALT_RADIUS
                   and currentPitch > cfg.GATHER_HALT_MAX_DIVE_PITCH
                   and not self._overheadHaltCast and AA.Config:Get("nav.fly_use_aerial_halt", true) then
                    self._overheadHaltCast = true
                    _cast(SPELLS.AERIAL_HALT)
                elseif landHDist > overheadRadius and curHSpeed < hSpeedTarget then
                    _cast(SPELLS.SURGE_FORWARD)
                end
            end
        end

        -- Hand off to DESCENDING. Committed dive: horizontal proximity to
        -- the node ONLY (GATHER_DESCEND_RADIUS, the flare radius) -- the
        -- old "OR altAbove < 12" early exit is REMOVED for this branch, since
        -- that is exactly what let a still-far-out aircraft drop into
        -- DESCENDING and get carried past the node into the reported
        -- circling (see the state-header comment above). The homing dive
        -- itself already brings altitude down to GATHER_NODE_DIVE_ALT_MARGIN
        -- above the node as horizontal distance closes, so by the time
        -- landHDist alone reaches GATHER_DESCEND_RADIUS the aircraft is also
        -- already low -- DESCENDING then only has to fly the last few yards
        -- of flare/touchdown. Non-committed fallback keeps the original dual
        -- exit condition (horizontal OR low-altitude) byte-for-byte.
        local handoff, handoffMsg
        if nodeCommittedDive then
            handoff = landHDist <= overheadRadius
            handoffMsg = "node dive"
        else
            handoff = landHDist <= overheadRadius or altAbove < 12
            handoffMsg = "overhead node"
        end
        if handoff then
            if not self._overheadHaltCast and (not self._static or self._flightForm)
               and currentPitch > cfg.GATHER_HALT_MAX_DIVE_PITCH
               and AA.Config:Get("nav.fly_use_aerial_halt", true) then
                self._overheadHaltCast = true
                _cast(SPELLS.AERIAL_HALT)
            end
            self:_setState("DESCENDING",
                ("%s, hDist: %.0fyd, alt: %.0f above"):format(handoffMsg, landHDist, altAbove))
        end

    -- ===================== APPROACHING =====================
    -- Direct angle-of-attack dive to landing spot. No orbiting, no re-searching.
    -- Server /plan-landing provides the spot + approach altitude; we dive straight in.
    elseif self._state == "APPROACHING" then
        -- Ghost: stop holding Ascend so we can come down (pitch + gravity descend).
        if self._static and self._ascHeld then
            pcall(function() Host.Unlock(Host.AscendStop) end)
            self._ascHeld = false
        end
        -- Resolve landing spot once on entry
        if not self._landX then
            if self._serverLandingData and self._serverLandingData.found and self._serverLandingData.landing then
                local d = self._serverLandingData
                local sLandZ = d.landing[3] or d.landing_z
                local sZDiff = math.abs(sLandZ - self._destZ)
                if sZDiff > 40 then
                    AA.Log:Debug("Flight", "APPROACHING: server landing Z=%.0f too far from dest Z=%.0f, using local scan",
                        sLandZ, self._destZ)
                    self._serverLandingData = nil
                else
                    self._landX = d.landing[1]
                    self._landY = d.landing[2]
                    self._landZ = sLandZ
                    self._landingIsOffset = d.indoor or false
                    AA.Log:Debug("Flight", "Dive to server landing (%.0f,%.0f,%.0f) walkDist=%.0f",
                        self._landX, self._landY, self._landZ, d.ground_path_dist or 0)
                end
            end
            if not self._landX and not self._serverLandingPending then
                local lx, ly, lz, isOffset = _findLandingSpot(self._destX, self._destY, self._destZ, pz)

                if not self._lidarData then
                    local scanZ = self._destZ + 3
                    local hits = _lidarScan(self._destX, self._destY, scanZ)
                    self._lidarData = _classifyLidar(hits, self._destX, self._destY, scanZ)
                end

                local gatherLikeDest = self._gather or self._flythrough
                local ceilingConfirmed = self._lidarData and self._lidarData.hasCeiling
                    and (not gatherLikeDest or (self._lidarData.ceilingCoverage or 0) >= 0.8)

                if ceilingConfirmed and not isOffset then
                    local approachAngle = self._lidarData.bestApproachAngle
                    if approachAngle then
                        for mult = 1, 3 do
                            local probeX = self._destX + cos(approachAngle) * cfg.LANDING_OFFSET * mult
                            local probeY = self._destY + sin(approachAngle) * cfg.LANDING_OFFSET * mult
                            local probeZ = _getTerrainBelow(probeX, probeY, pz)
                            local valid = _validateLandingSpot(probeX, probeY, probeZ, self._destX, self._destY, self._destZ, pz)
                            if valid then
                                lx, ly, lz, isOffset = probeX, probeY, probeZ, true
                                break
                            end
                        end
                    end
                    if not isOffset then isOffset = true end
                end

                local localZDiff = math.abs(lz - self._destZ)
                if localZDiff > 40 then
                    AA.Log:Debug("Flight", "Local landing Z=%.0f is %.0fyd above dest Z=%.0f, using dest XY directly",
                        lz, localZDiff, self._destZ)
                    lx, ly, lz = self._destX, self._destY, self._destZ
                    isOffset = false
                end

                self._landX = lx
                self._landY = ly
                self._landZ = lz
                self._landingIsOffset = isOffset
                AA.Log:Debug("Flight", "Dive to local landing (%.0f,%.0f,%.0f) offset=%s",
                    lx, ly, lz, tostring(isOffset))
            end
        end

        if self._landX then
            local landX = self._landX
            local landY = self._landY
            local landZ = self._landZ
            local landHDist = ((px - landX)^2 + (py - landY)^2) ^ 0.5
            local altAbove = pz - landZ

            -- Compute direct angle-of-attack to the landing spot
            local facing, idealPitch = _calcFacingPitch(px, py, pz, landX, landY, landZ)

            -- Allow steep dives (up to ~75 degrees, ~83 in gather mode) but not full vertical.
            -- Gather mode ramps the ALLOWED dive steepness progressively across
            -- APPROACHING -- a gentle glide-slope cap at entry (far out),
            -- deepening to the full steep-dive cap only as we close in on the
            -- node -- instead of allowing the full steep cap from the moment
            -- APPROACHING starts (which, combined with still-high cruise
            -- momentum, produced a late steep plunge that overshot the node).
            local maxDivePitch
            if self._gather then
                local descendSpan = max(cfg.GATHER_DESCEND_DIST - cfg.GATHER_DESCEND_RADIUS, 1)
                local approachFrac = (landHDist - cfg.GATHER_DESCEND_RADIUS) / descendSpan
                approachFrac = max(0, min(1, approachFrac))
                maxDivePitch = _lerp(cfg.GATHER_MAX_DIVE_PITCH, cfg.GATHER_APPROACH_ENTRY_PITCH_CAP, approachFrac)
            else
                maxDivePitch = cfg.TRAVEL_MAX_DIVE_PITCH  -- SetTravelMaxDive
            end
            local targetPitch = max(idealPitch, maxDivePitch)

            -- Cast Aerial Halt once at start of approach to shed cruise speed.
            -- Gather mode skips this entry halt (fires far too early at
            -- ~cfg.GATHER_DESCEND_DIST ~45yd out) -- the speed ramp below
            -- handles gradual deceleration instead, and the gather-specific
            -- halt sites below only fire within cfg.GATHER_HALT_RADIUS of
            -- the node. Non-gather travel keeps the original entry halt.
            if not self._haltCast then
                self._haltCast = true
                if (not self._static or self._flightForm) and not self._gather and AA.Config:Get("nav.fly_use_aerial_halt", true) then
                    _cast(SPELLS.AERIAL_HALT)
                end
            end

            -- Gather-specific second Aerial Halt: only fire once close to
            -- the node horizontally (cfg.GATHER_HALT_RADIUS, ~5yd) so the
            -- hard-brake doesn't kill cruise speed far out -- the speed ramp
            -- below handles the gradual slowdown before this radius. Also
            -- gated on NOT steeply diving (curPitch, GATHER_HALT_MAX_DIVE_PITCH)
            -- -- a steep nose-dive lands straight on the node and a brake
            -- here just stops the descent into an unwanted hover; Aerial
            -- Halt is for a shallow "skim" approach that would overshoot.
            local curPitch = Host.GetPitch(player) or 0
            if self._gather and (not self._static or self._flightForm) and not self._gatherHaltCast
               and landHDist <= cfg.GATHER_HALT_RADIUS and curPitch > cfg.GATHER_HALT_MAX_DIVE_PITCH
               and AA.Config:Get("nav.fly_use_aerial_halt", true) then
                self._gatherHaltCast = true
                _cast(SPELLS.AERIAL_HALT)
            end

            -- Horizontal dead-zone / anti-hunt (gather only): once within a
            -- few yards of the node horizontally, stop re-aiming facing at
            -- the exact XY -- at close range small position noise makes the
            -- bearing swing wildly, and correcting every tick is exactly
            -- what produces the zig-zag hunting. Just hold heading and
            -- descend; the vertical/pitch logic below still runs normally.
            local inDeadzone = self._gather and landHDist <= cfg.GATHER_APPROACH_DEADZONE

            -- Light obstacle avoidance -- nudge around terrain but don't deviate much
            if not inDeadzone and self._terrainCheckTimer >= cfg.TERRAIN_CHECK_INTERVAL then
                self._terrainCheckTimer = 0
                local yawT, pitchT, urg = _scanObstacles(px, py, pz, facing, idealPitch)
                -- cfg.LATERAL_AVOID_ENABLED master toggle -- yaw only, pitch
                -- (terrain-clearance safety net) stays on always.
                if not cfg.LATERAL_AVOID_ENABLED then yawT = 0 end
                if urg > 0.05 then
                    self._steerYawOffset = _lerp(self._steerYawOffset, yawT, cfg.AVOID_LERP)
                    self._steerPitchOffset = _lerp(self._steerPitchOffset, pitchT, cfg.AVOID_LERP)
                else
                    self._steerYawOffset = _lerp(self._steerYawOffset, 0, cfg.AVOID_RETURN)
                    self._steerPitchOffset = _lerp(self._steerPitchOffset, 0, cfg.AVOID_RETURN)
                end
            elseif inDeadzone then
                self._steerYawOffset = 0
            end

            local fFacing = _normAngle(facing + self._steerYawOffset)
            local fPitch = max(targetPitch, min(0.3, targetPitch + self._steerPitchOffset))

            -- Smooth pitch transition -- lerp from current pitch toward dive angle
            -- Faster lerp when far out, gentler when close to avoid overcorrection.
            -- Gather mode lerps faster still so it snaps onto the nose-dive quickly.
            local smoothRate
            if self._gather then
                smoothRate = landHDist > 40 and cfg.GATHER_PITCH_LERP_FAR or cfg.GATHER_PITCH_LERP_NEAR
            else
                smoothRate = landHDist > 40 and 0.15 or 0.25
            end
            local currentPitch = Host.GetPitch(player) or 0
            local smoothedPitch = _lerp(currentPitch, fPitch, smoothRate)

            if not inDeadzone then
                -- Smooth turning (gather/flight-form) -- see CLIMBING.
                if self._gather or self._flightForm then
                    Host.Unlock(Host.SetPlayerFacing, self:_slewYaw(fFacing, elapsed, Host.ObjectFacing(player)))
                else
                    self._slewFacing = nil
                    Host.Unlock(Host.SetPlayerFacing, fFacing)
                end
            end
            Host.Unlock(Host.SetPitch, player, smoothedPitch)
            _syncMovement()

            if self._gather then
                -- Travel/Flight Form brakes/thrusts here too, same as the
                -- GATHER_OVERHEAD ramp above -- only pure ghost flight
                -- (self._static without self._flightForm) is excluded.
                if (not self._static) or self._flightForm then
                    local span = max(cfg.GATHER_DESCEND_DIST - cfg.GATHER_APPROACH_MIN_HDIST, 1)
                    local speedFrac = (landHDist - cfg.GATHER_APPROACH_MIN_HDIST) / span
                    speedFrac = max(0, min(1, speedFrac))
                    local hSpeedTarget = speedFrac * cfg.GATHER_APPROACH_MAX_SPEED
                    local curHSpeed = self._measuredHSpeed or 0

                    -- Same unlatched per-tick spam risk as the GATHER_OVERHEAD
                    -- ramp brake above (no latch, no radius/pitch gate would
                    -- fire every tick curHSpeed is over target) -- gated the
                    -- same way: latched (self._gatherHaltCast, shared with
                    -- the close-in halt above so only ONE Aerial Halt fires
                    -- per APPROACHING pass), only within cfg.GATHER_HALT_RADIUS,
                    -- and only when NOT steeply diving (curPitch computed above).
                    if curHSpeed > hSpeedTarget + cfg.GATHER_APPROACH_BRAKE_OVER
                       and landHDist <= cfg.GATHER_HALT_RADIUS and curPitch > cfg.GATHER_HALT_MAX_DIVE_PITCH
                       and not self._gatherHaltCast and AA.Config:Get("nav.fly_use_aerial_halt", true) then
                        self._gatherHaltCast = true
                        _cast(SPELLS.AERIAL_HALT)
                    elseif landHDist > cfg.GATHER_SURGE_MIN_HDIST and curHSpeed < hSpeedTarget then
                        _cast(SPELLS.SURGE_FORWARD)
                    end
                end
            else
                if not self._static and landHDist > cfg.GATHER_SURGE_MIN_HDIST then
                    _cast(SPELLS.SURGE_FORWARD)
                end
            end

            -- (Pre-calculated ground-path handoff via the legacy "nnav"
            -- GenerateLocalPath call was removed 2026-07-15 -- AANav is the
            -- sole nav provider and hands off landing via _startAANavGround,
            -- see the landing-complete block below.)

            -- Stop forward movement and transition to DESCENDING when close + low.
            -- Gather mode uses a smaller radius so it stays in the steep dive
            -- longer, only breaking off very close in (DESCENDING then flares).
            local descendRadius = self._gather and cfg.GATHER_DESCEND_RADIUS or cfg.DESCEND_RADIUS
            if landHDist < descendRadius or altAbove < 12 then
                self:_setState("DESCENDING", ("dive complete, hDist: %.0fyd, alt: %.0f above"):format(landHDist, altAbove))
            end
        end

    -- ===================== DESCENDING =====================
    -- Final touchdown -- we're close and low, just aim at the spot and land
    elseif self._state == "DESCENDING" then
        -- Ghost: release Ascend so we settle down onto the landing spot.
        if self._static and self._ascHeld then
            pcall(function() Host.Unlock(Host.AscendStop) end)
            self._ascHeld = false
        end
        local landX = self._landX or self._destX
        local landY = self._landY or self._destY
        local landZ = self._landZ or self._destZ
        local landHDist = ((px - landX)^2 + (py - landY)^2) ^ 0.5
        local altAbove = pz - landZ

        -- Stop forward movement when close to ground for clean touchdown.
        -- Gather mode ALSO brakes on horizontal proximity, not just altitude:
        -- DESCENDING's entry condition (APPROACHING's own exit check) is an
        -- OR of landHDist/altAbove, so a steep dive can enter DESCENDING
        -- already overhead (landHDist small) while still high up (altAbove
        -- well above 8) - real log evidence: DESCENDING entered at z=66
        -- above the node, then hDist hunted 3->74->12 for ~9s before finally
        -- settling. Root cause: forward thrust (held since TAKEOFF) kept
        -- running with nothing to brake it while still high, carrying the
        -- aircraft PAST the node; the continuous re-aim-at-target facing
        -- below then chased it back around in a wide circle. Braking on
        -- horizontal proximity too stops that overshoot-and-orbit instead of
        -- only ever reacting once altitude also happens to be low. Scoped to
        -- gather only - default travel/quest DESCENDING is untouched.
        local closeHoriz = self._gather and landHDist < (cfg.GATHER_LAND_HDIST_TOL * 3)
        if altAbove < 8 or closeHoriz then
            Host.Unlock(Host.MoveForwardStop)
            self._fwdHeld = false
            -- Braking (kill remaining glide momentum). Gather mode fires a
            -- single one-shot Aerial Halt burst once within
            -- cfg.GATHER_HALT_RADIUS (Aerial Halt has a ~10s cooldown, so a
            -- repeated re-cast-while-fast loop just fails on cooldown -- see
            -- the gather branch below). Default travel/quest DESCENDING
            -- keeps the original one-shot cast (no radius gate), untouched.
            if (not self._static or self._flightForm) and AA.Config:Get("nav.fly_use_aerial_halt", true) then
                if self._gather then
                    -- Aerial Halt has a ~10s cooldown -- re-casting every
                    -- tick just fails on cooldown, so this is a ONE-SHOT
                    -- burst (self._descendHalt latch, re-armed per descent
                    -- at the existing reset sites) fired once within
                    -- cfg.GATHER_HALT_RADIUS of the node. MoveForwardStop
                    -- above already cut thrust on the broader
                    -- altAbove/closeHoriz condition and has no cooldown, so
                    -- that continuous decel is unaffected. Also gated on NOT
                    -- steeply diving (curPitch, GATHER_HALT_MAX_DIVE_PITCH) --
                    -- a steep nose-dive lands on the node on its own and a
                    -- brake here just kills the descent into a hover.
                    local curPitch = Host.GetPitch(player) or 0
                    if landHDist <= cfg.GATHER_HALT_RADIUS and not self._descendHalt
                       and curPitch > cfg.GATHER_HALT_MAX_DIVE_PITCH then
                        self._descendHalt = true
                        _cast(SPELLS.AERIAL_HALT)
                    end
                elseif not self._descendHalt then
                    self._descendHalt = true
                    _cast(SPELLS.AERIAL_HALT)
                end
            end
        end

        -- Force dismount only for offset landings (need to walk indoors after)
        -- For direct destination landings, stay mounted
        if self._landingIsOffset and landHDist < 8 and altAbove > 1 and altAbove < 15 and isFlying then
            if not self._dismountForced then
                self._dismountForced = true
                AA.Log:Debug("Flight", "Forcing dismount (offset landing), hDist=%.0f altAbove=%.0f", landHDist, altAbove)
                pcall(Host.Unlock, Host.Dismount)
            end
        end

        -- Face the landing spot (lock facing when very close to prevent spinning)
        if landHDist > 3 then
            local facing = atan2(landY - py, landX - px)
            -- Smooth turning (gather/flight-form) -- see CLIMBING.
            if self._gather or self._flightForm then
                Host.Unlock(Host.SetPlayerFacing, self:_slewYaw(facing, elapsed, Host.ObjectFacing(player)))
            else
                self._slewFacing = nil
                Host.Unlock(Host.SetPlayerFacing, facing)
            end
        end

        -- Pitch directly at landing spot -- allow steep dives (steeper still in gather mode)
        local _, idealPitch = _calcFacingPitch(px, py, pz, landX, landY, landZ)
        local maxDivePitch = self._gather and cfg.GATHER_MAX_DIVE_PITCH or cfg.TRAVEL_MAX_DIVE_PITCH
        -- Overshoot guard (gather only). The committed-dive handoff into
        -- DESCENDING is horizontal-proximity-only (see GATHER_OVERHEAD), so
        -- it can fire while STILL well above the node (real telemetry: hDist
        -- 7yd/alt 78yd above, and hDist 8yd/alt 5yd above with z then
        -- CLIMBING while flying past). GATHER_MAX_DIVE_PITCH is tuned as the
        -- general approach cap and sits noticeably short of vertical --
        -- shallow enough that the horizontal velocity component
        -- (~v*cos(pitch)) keeps carrying the aircraft forward past the node
        -- instead of shedding altitude in place. While still above flare
        -- altitude (not yet touchdown-leveling) and already close
        -- horizontally, steepen toward a near-vertical drop so the
        -- horizontal component collapses toward zero.
        if self._gather and closeHoriz and altAbove >= cfg.GATHER_FLARE_ALT then
            maxDivePitch = cfg.GATHER_OVERSHOOT_DIVE_PITCH
        end
        local targetPitch = max(idealPitch, maxDivePitch)
        -- Gather flare: in the last few yards above the node, cap the dive angle
        -- so we level out and touch down under control instead of slamming in.
        if self._gather and altAbove < cfg.GATHER_FLARE_ALT then
            targetPitch = max(targetPitch, cfg.GATHER_FLARE_PITCH)
        end
        -- Final vertical drop: once horizontally on top of the node (X/Y within
        -- GATHER_VERTICAL_DROP_RADIUS), aim STRAIGHT DOWN regardless of the flare --
        -- the flare's shallow pitch is what lets residual glide carry us PAST the node
        -- and fail to interact. Dropping vertically here (after the Aerial Halt brake)
        -- kills the forward component and lands us ON the node. (owner request)
        if self._gather and landHDist <= cfg.GATHER_VERTICAL_DROP_RADIUS then
            targetPitch = cfg.GATHER_OVERSHOOT_DIVE_PITCH
        end
        local currentPitch = Host.GetPitch(player) or 0
        local pitchLerpRate = self._gather and 0.5 or 0.4
        local smoothPitch = _lerp(currentPitch, targetPitch, pitchLerpRate)
        Host.Unlock(Host.SetPitch, player, smoothPitch)
        _syncMovement()

        -- Landed: either dismounted on ground, or still mounted but close to landing spot.
        -- Gather mode uses a slightly wider horizontal tolerance so we don't hover
        -- forever chasing a tight radius right on top of the node.
        local touchedDown = (not isFlying and not isFalling)
        local landTol = self._gather and cfg.GATHER_LAND_HDIST_TOL or 5
        local mountedArrival = (not self._landingIsOffset and landHDist < landTol and altAbove < 3)
        if touchedDown or mountedArrival then
            self:_setState("GROUNDED", "arrived")
            if AA.Navigation then
                AA.Navigation._flightMode = false
                AA.Navigation._mountPending = false
                if self._landingIsOffset then
                    -- AANav is the sole nav provider (legacy nnav
                    -- self._path/GenerateLocalPath handoff removed 2026-07-15).
                    AA.Log:Info("Navigation", "Landed near destination, walking the rest")
                    AA.Navigation:_startAANavGround(self._destX, self._destY, self._destZ)
                else
                    AA.Log:Info("Navigation", "Flight complete, arrived at destination")
                    AA.Events:Fire("PATH_COMPLETE")
                    local cb = AA.Navigation._callback
                    AA.Navigation:Stop()
                    if cb then cb(true) end
                end
            end
            self._gather = false
            self._flythrough = false
            self._flythroughArrived = false
            self._nodeCommitted = false
            self._approachSnap = nil
            self._flightForm = nil
            self._landX = nil
            self._landY = nil
            self._landZ = nil
            self._landingIsOffset = false
            self._groundPathReady = false
            self._groundPath = nil
            self._haltCast = false
            self._gatherHaltCast = false
            self._overheadHaltCast = false
            self._descendHalt = false
            self._dismountForced = false
            self._lidarData = nil
            self._approachEntryZ = nil
            self._approachEntryDist = nil
            self._serverLandingPending = false
            self._serverLandingData = nil
            self._takeoffGroundZ = nil
            self._lastJumpTap = nil
            self._flightFormRecastAt = nil
            self._lateralAvoidSide = nil
            self._lateralAvoidCommitUntil = nil
            self._lateralAvoidStartTime = nil
            self._lateralAvoidTried = nil
            self._wedgeLastAvoidSide = nil
            self._wedgeEscapeUntil = nil
            self._wedgeEscapeFacing = nil
            self._wedgeEscapeClimb = nil
            self._wedgeEscapeAscentCast = nil
            self._wedgeEscapeArmedAt = nil
            self._wedgeGraceUntil = nil
            self._wedgeClimbLastZ = nil
            self._wedgeClimbStallSince = nil
            self._slewFacing = nil
            return
        end

    end
end

-- ============================================================
-- Flight path drawing
-- ============================================================
-- FIXED 2026-08-04. This block used to do:
--     Host:Require('/scripts/autoazeroth/aavec/aalib/init')
-- which is V1's ADDON PATH. V2 does not ship that tree, so the require threw,
-- the pcall swallowed it, _FShapes stayed nil, and _drawFlight returned on its
-- own nil check every single frame. The flight overlay has never rendered once
-- since the port -- silently, because every failure was guarded.
--
-- aavec now lives in-tree at aa/vec/ and is on AA (see the reqmod block in
-- aa/core/bootstrap.lua). Rather than drive Shapes' own canvas -- whose clear()
-- is a full ClearCanvas that would wipe the navigation and travel layers sharing
-- the surface -- flight gets its own retained layer on AA.VectorDraw. The shim
-- below keeps the Shapes CALL SHAPE (pos tables, {r,g,b,a} colours) so the ~150
-- lines of _drawFlight beneath it are untouched.
local _FShapes, _FColors = nil, nil
local _fDrawInitDone = false
local FLIGHT_LAYER = "flight"

-- NOTE the latch is set on SUCCESS, not on entry. The old version latched
-- immediately, so a first call that landed before the draw backend was up
-- disabled the overlay permanently. This retries until it actually binds.
local function _initFlightDraw()
    if _fDrawInitDone then return end

    local VD = AA.VectorDraw
    if not (VD and VD:Available()) then return end
    _FColors = AA.DrawColors
    if not _FColors then return end

    _fDrawInitDone = true

    local function col(c)
        if type(c) ~= "table" then return 1, 1, 1, 1 end
        return c.r or 1, c.g or 1, c.b or 1, c.a or 1
    end

    _FShapes = {
        clear = function()
            VD:Clear(FLIGHT_LAYER)
        end,

        circle = function(pos, radius, color, width, _segments)
            if type(pos) ~= "table" then return end
            local r, g, b, a = col(color)
            -- Circle takes a fill alpha and a ring alpha; there is no filled
            -- primitive, so both carry the same value and the ring wins.
            VD:Circle(FLIGHT_LAYER, pos.x, pos.y, pos.z, radius, r, g, b, a, a)
            return width
        end,

        line = function(a1, b1, color, width)
            if type(a1) ~= "table" or type(b1) ~= "table" then return end
            local r, g, b, a = col(color)
            VD:Line(FLIGHT_LAYER, a1.x, a1.y, a1.z, b1.x, b1.y, b1.z,
                r, g, b, a, width or 1)
        end,

        text = function(pos, str, color, _size)
            if type(pos) ~= "table" then return end
            local r, g, b, a = col(color)
            VD:Text(FLIGHT_LAYER, str, pos.x, pos.y, pos.z, r, g, b, a)
        end,

        -- APPROXIMATED, and deliberately so. drawlib has no sphere primitive and
        -- the only caller is the debug obstacle bubble. Three stacked horizontal
        -- rings read as a sphere from a flight camera at a fraction of the cost
        -- of a real wireframe globe; the widest ring sits on the equator so the
        -- rendered silhouette still matches the true radius.
        sphere = function(center, radius, color, width, segments)
            if type(center) ~= "table" or not radius then return end
            local r, g, b, a = col(color)
            local rings = { 0, 0.7, -0.7 }
            for i = 1, #rings do
                local off = rings[i] * radius
                local rr = math.sqrt(math.max(0, (radius * radius) - (off * off)))
                VD:Circle(FLIGHT_LAYER, center.x, center.y, center.z + off,
                    rr, r, g, b, a, a)
            end
            return width, segments
        end,
    }
end

function Flight:_drawFlight()
    -- Always clear first to prevent stale draws
    if _FShapes then _FShapes.clear() end

    if not AA.Config:Get("nav.draw") or self._state == "GROUNDED" then
        return
    end

    _initFlightDraw()
    if not _FShapes or not _FColors then return end

    local player = Host.Object("player")
    local px, py, pz = Host.ObjectPosition(player)
    if not px then return end

    local playerPos = { x = px, y = py, z = pz + 1 }

    -- Destination marker (orange)
    local destPos = { x = self._destX, y = self._destY, z = self._destZ + 1 }
    _FShapes.circle(destPos, 1.5, _FColors.Orange, 2)
    local destDist = ((px - self._destX)^2 + (py - self._destY)^2 + (pz - self._destZ)^2) ^ 0.5
    _FShapes.text({ x = self._destX, y = self._destY, z = self._destZ + 4 },
        ("DEST  %.0fyd  (%.0f,%.0f,%.0f)"):format(destDist, self._destX, self._destY, self._destZ),
        _FColors.Orange, 12)

    -- Landing spot (green if offset)
    if self._landX then
        local landPos = { x = self._landX, y = self._landY, z = (self._landZ or self._destZ) + 1 }
        local landColor = self._landingIsOffset and _FColors.Green or _FColors.Cyan
        _FShapes.circle(landPos, 1.0, landColor, 2)
        if self._landingIsOffset then
            _FShapes.text({ x = self._landX, y = self._landY, z = (self._landZ or self._destZ) + 3 },
                "LAND (walk from here)", _FColors.Green, 11)
            _FShapes.line(landPos, destPos, _FColors.alpha(_FColors.Green, 0.4), 1)
        end
    end

    -- Line from player to current target
    local targetX = self._landX or self._destX
    local targetY = self._landY or self._destY
    local targetZ = self._landZ or self._destZ
    _FShapes.line(playerPos, { x = targetX, y = targetY, z = targetZ + 1 },
        _FColors.alpha(_FColors.Cyan, 0.6), 1.5)

    -- HUD: state, altitude, clearance, steering, speed
    local terrainZ = _getTerrainBelow(px, py, pz)
    local clearance = pz - terrainZ
    local speed = self._measuredSpeed or 0
    _FShapes.text({ x = px, y = py, z = pz + 5 },
        ("[%s]  alt:%.0f  clr:%.0f  tgt:%.0f  spd:%.0f  steer:%.2f/%.2f"):format(
            self._state, pz, clearance, self._targetAltitude, speed,
            self._steerYawOffset, self._steerPitchOffset),
        _FColors.White, 11)

    -- Target altitude ring during climb/cruise/gather-overhead
    if self._state == "CLIMBING" or self._state == "CRUISING" or self._state == "GATHER_OVERHEAD" then
        local altColor = (pz < self._targetAltitude - 10) and _FColors.Red or _FColors.Yellow
        _FShapes.circle({ x = px, y = py, z = self._targetAltitude }, 3,
            _FColors.alpha(altColor, 0.4), 1)
    end

    -- ===== Frontal fan scan visualization =====
    -- Show fan rays with terrain dots, colored by threat level
    if (self._state == "CRUISING" or self._state == "GATHER_OVERHEAD")
       and self._lastFanData and AA.Config:Get("nav.fly_show_scan") then
        local fan = self._lastFanData
        local playerAlt = pz

        for _, s in ipairs(fan.samples) do
            local relH = s.z - playerAlt  -- positive = above us
            -- Color: green = clear below, yellow = near altitude, red = above us
            local dotColor
            if relH > -10 then
                dotColor = _FColors.alpha(_FColors.Red, 0.6)
            elseif relH > -25 then
                dotColor = _FColors.alpha(_FColors.Yellow, 0.5)
            else
                dotColor = _FColors.alpha(_FColors.Green, 0.3)
            end

            -- Terrain dot
            _FShapes.circle({ x = s.x, y = s.y, z = s.z + 0.5 }, 0.4, dotColor, 1, 6)
            -- Ray line from player to sample (faint)
            _FShapes.line(
                { x = px, y = py, z = pz },
                { x = s.x, y = s.y, z = s.z + 0.5 },
                _FColors.alpha(dotColor, 0.15), 0.5)
        end

        -- Lateral avoidance indicator
        if abs(fan.steerYaw) > 0.01 then
            local steerDir = fan.steerYaw < 0 and "LEFT" or "RIGHT"
            _FShapes.text({ x = px, y = py, z = pz + 8 },
                ("STEER %s  L:%.0f C:%.0f R:%.0f"):format(
                    steerDir, fan.leftAvg, fan.centerAvg, fan.rightAvg),
                _FColors.Yellow, 10)
        end
    end

    -- ===== Scan bubble (3D sphere) =====
    -- 3 orthogonal circles per radius: horizontal + 2 vertical
    if (self._state == "CRUISING" or self._state == "CLIMBING" or self._state == "GATHER_OVERHEAD")
       and AA.Config:Get("nav.fly_show_scan") then
        local center = { x = px, y = py, z = pz }
        for _, radius in ipairs(cfg.SCAN_RADII) do
            _FShapes.sphere(center, radius,
                _FColors.alpha(_FColors.Magenta, 0.15), 1, 16)
        end
    end

    -- ===== LIDAR point cloud visualization =====
    if self._lidarData and AA.Config:Get("nav.fly_show_scan") then
        local lidar = self._lidarData
        local scanOrigin = { x = self._destX, y = self._destY, z = self._destZ + 3 }

        -- Draw hit points colored by type
        for _, hit in ipairs(lidar.ceiling) do
            _FShapes.circle({ x = hit.x, y = hit.y, z = hit.z }, 0.3,
                _FColors.alpha(_FColors.Red, 0.5), 1, 4)
        end
        for _, hit in ipairs(lidar.floor) do
            _FShapes.circle({ x = hit.x, y = hit.y, z = hit.z }, 0.3,
                _FColors.alpha(_FColors.Green, 0.4), 1, 4)
        end
        for _, hit in ipairs(lidar.walls) do
            _FShapes.circle({ x = hit.x, y = hit.y, z = hit.z }, 0.3,
                _FColors.alpha(_FColors.Yellow, 0.5), 1, 4)
        end

        -- Best approach direction arrow
        if lidar.bestApproachAngle then
            local arrowLen = 20
            local arrowEnd = {
                x = self._destX + cos(lidar.bestApproachAngle) * arrowLen,
                y = self._destY + sin(lidar.bestApproachAngle) * arrowLen,
                z = self._destZ + 3,
            }
            _FShapes.line(scanOrigin, arrowEnd, _FColors.alpha(_FColors.Cyan, 0.8), 2)
            _FShapes.text(arrowEnd,
                ("APPROACH  arc:%.0f deg"):format(lidar.openArcDeg or 0),
                _FColors.Cyan, 10)
        end

        -- Summary at scan origin
        _FShapes.text({ x = self._destX, y = self._destY, z = self._destZ + 7 },
            ("LIDAR: %d pts  ceil=%s  walls=%d"):format(
                #lidar.hits, tostring(lidar.hasCeiling), #lidar.walls),
            _FColors.alpha(_FColors.White, 0.7), 10)
    end
end

-- Hook draw into update
local _origFlightUpdate = Flight.update
function Flight:update(elapsed)
    _origFlightUpdate(self, elapsed)
    pcall(Flight._drawFlight, self)
end

AA.Flight = Flight
table.insert(AA.systems, Flight)
