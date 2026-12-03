-- aa/systems/steering.lua
-- Key-steering: drive the character with the movement START/STOP primitives
-- rather than click-to-move.
--
-- === WHAT the engine ACTUALLY DOES, SO NOBODY "RESTORES" THIS LATER ===========
--
-- Engine navigation ultimately uses click-to-move (utils/nav.lua:362). Key
-- primitives cover stuck recovery, stopping and facing. This module adds
-- keyboard steering.
--
-- What IS copied is the idiom: call the protected start, call the opposite
-- stop, and never leave a key held -- their jiggle schedules its own stop
-- through AA.Engine.After for exactly that reason.
--
-- === WHY THIS DOES NOT TAKE AA.Engine.controlMovement ========================
--
-- controlMovement(duration) reads like the lock you take before driving. It is
-- the opposite. It _OVERRIDEs MoveForwardStart and friends -- lock/n.lua:48-55
-- replaces the global with `function() end` -- so the HUMAN cannot fight the
-- bot, and the engine's own bot treats the flag as "do not move": bg-bot.lua:462
-- calls StopMoving() and returns when it is set, and Spell.lua takes it to hold
-- still through a cast.
--
-- Taking it here would no-op the very primitives this module drives. So we
-- RESPECT AA.Engine.movementLocked and steer only while it is clear.
--
-- === NO engine DEPENDENCY FOR THE PRIMITIVES ==============================
--
-- The protected MoveForwardStart wrapper calls Unlock('MoveForwardStart')
-- (lock/n.lua:367). Steering resolves its own wrappers so it can run before
-- the engine loads. The movementLocked and CastingSpell reads are advisory.
--
-- === THE ONE THING THAT MUST NEVER HAPPEN ================================
--
-- These are key-DOWN / key-UP calls, not impulses. A key held with no matching
-- stop runs the character into a wall until a human notices. V1 shipped exactly
-- that and a review caught it -- an `AA.paused` early-out returned before
-- releasing a held key. So: every key transition goes through _reconcile(),
-- which is the ONLY thing that touches _held, and every exit path -- stop,
-- pause, gate off, movement lock, cast, death, error -- calls ReleaseAll().
-- The tick body is pcall-wrapped and releases on throw.
local Host, AA = ...

local Steering = {
    name = "Steering",
    _active = false,
    _points = nil,       -- { {x,y,z}, ... }
    _goal = nil,         -- opts.goal: the TRUE destination, not the corridor's end
    _exhaustReplans = 0, -- replans spent on a corridor that ran out short
    _lastShortfall  = nil, -- yd short at the previous exhaustion, or nil
    _index = 1,
    _startedAt = 0,
    _lastMoveAt = 0,
    _lastPos = nil,
    _yielded = false,
    _onDone = nil,
    _held = { forward = false, back = false, left = false, right = false,
              turnLeft = false, turnRight = false },
    -- abortsBy buckets aborts BY REASON, and it is the point of this table.
    --
    -- MEASURED 2026-08-24: follows=482, arrivals=1, aborts=208 -- and that could
    -- not be read. `_finish(false, why)` is where EVERY stop path lands, so a
    -- deliberate Stop, a mode switch in bot_move, and a superseded goal all count
    -- as "aborts" alongside genuine failures. For a healer whose goal moves every
    -- tick, supersession is the NORMAL case, so the raw count cannot distinguish
    -- "arena movement is broken" from "working exactly as designed".
    --
    -- The `why` string was always passed and always thrown away. Bucketing it
    -- turns a number nobody could act on into a diagnosis.
    -- skips / skipsFailed: waypoints skipped ahead to, and skips that then did
    -- not close (see _skipAhead).
    _stats = { follows = 0, arrivals = 0, stucks = 0, aborts = 0, abortsBy = {},
               skips = 0, skipsFailed = 0 },
}

-- Bundled so the tick captures ONE upvalue rather than a dozen: PUC-Lua 5.1
-- caps a function at 60 and the client silently drops a file that exceeds it
-- (tools/check_lua51.py is the gate). Same pattern as AA.Flight.config in V1.
local cfg = {
    -- Compute cadence. Reconcile only ISSUES a call when the desired key state
    -- differs from the held state, so most ticks cost nothing -- this is the
    -- rate at which we re-evaluate, not a call rate.
    -- 50Hz (owner 2026-08-13, seeing "little snaps" on arena target changes).
    -- Was 0.03 / 33Hz. Finer steps make every sweep smoother, and it is what
    -- makes the flick band below resolvable at all -- at 33Hz a 22 degree flick
    -- spread over its rate is only ~2 frames, which still reads as a jump.
    -- COST: SetPlayerFacing + SendMovementHeartbeat are Unlock calls and now run
    -- 50% more often while turning. Reconcile still only ISSUES a key call on a
    -- state CHANGE, so the movement side does not get 50% more expensive.
    TICK = 0.02,
    -- Facing tolerance before we bother turning at all (degrees). Too tight and
    -- the character hunts left-right forever around the bearing.
    TURN_DEADZONE = 8,
    FACE_LAZY_START_DEG = 35,  -- a held face (HoldFacing) waits this far off before turning; see FacePoint
    -- Boundary between a "flick" and a long sweep (degrees). BOTH are now
    -- rate-limited; this only selects WHICH rate applies.
    --
    -- It used to mean "apply this much instantly, in one frame" (`step = delta`),
    -- and that was the snap. A target swap in arena typically needs 8-22 degrees
    -- -- above TURN_DEADZONE, below FLICK_DEG -- so it landed squarely in the
    -- instant band and teleported. Big turns always looked fine, which is why
    -- this read as "little snaps" rather than obvious ones.
    FLICK_DEG = 22,
    -- Turn rate INSIDE the flick band, deg/sec. A human micro-adjust is fast but
    -- not instantaneous: at 900 a full 22 degree flick takes ~24ms, so it lands
    -- in 1-2 ticks at 50Hz -- still a flick to the eye, no single-frame jump.
    FLICK_RATE = 900,
    -- === CLOSE-RANGE TRACKING ============================================
    --
    -- Owner 2026-08-16: a rogue in melee circling the character produced "small
    -- camera turns [that] are so obvious".
    --
    -- The cause is geometry, not the turn code. Bearing to a target changes at a
    -- rate INVERSELY PROPORTIONAL TO DISTANCE: an enemy strafing at ~7 yd/s
    -- sweeps ~13 deg/s around you at 30 yards but ~130 deg/s at 3 yards. Against
    -- an 8 degree deadzone that means a correction almost every tick, and a
    -- stream of tiny corrections is exactly what reads as a bot.
    --
    -- A human does not track a circling melee precisely -- they hold a rough
    -- heading and let the error breathe. NEAR_DEADZONE is that tolerance. It
    -- costs nothing in game terms: WoW's facing requirement for abilities is a
    -- cone of roughly +/- 90 degrees, so being 30 degrees off still lands
    -- everything. The old 8 degrees was far tighter than the game ever asked for.
    --
    -- Scales with proximity so distant tracking stays precise (where it looks
    -- natural and the bearing moves slowly) and only close tracking loosens.
    NEAR_YD = 10,          -- within this, start widening the deadzone
    NEAR_TIGHT_YD = 3,     -- at or inside this, the deadzone is fully widened
    NEAR_DEADZONE = 30,    -- degrees of tolerated error at point-blank
    -- Base turn rate, deg/sec, before per-session personality and per-tick
    -- jitter. Keyboard turning in WoW is ~180; a mouse player is faster but not
    -- instant, so this sits just above the keyboard rate.
    TURN_RATE = 240,
    -- ...and the rate a bend in the route is taken at, running (owner, 2026-11-20: with the path
    -- followed exactly every bend is a pivot on one node, and at 240 deg/s it reads as sharp;
    -- measured on Sash, Westfall -> Stormwind: 6 bends of 21-48 deg). Exact-path Follow of a
    -- humanised walk (humStyled), forward held, only: a neutral walk, a turn on the spot, a fight,
    -- a face and a recovery keep TURN_RATE. It scales the session rate (personality, slider) rather
    -- than capping it, and it never moves the aim: the turn starts where it always did, at the node.
    ROUTE_TURN_RATE = 150,
    -- Hold forward once within this cone of the bearing (degrees). Outside it
    -- we turn in place, so we never orbit the waypoint.
    MOVE_CONE = 60,
    -- ...and once running, KEEP running until the heading error passes MOVE_CONE + this. Judged
    -- every tick against the bare cone, forward flickered on and off while the character turned
    -- through its edge (owner, 2026-11-19: "not very smooth"; measured: fwdHeld true/false, speed 7/0,
    -- tick after tick at 55-80 deg errors) -- a stutter-step instead of a curve.
    CONE_HYST = 20,
    -- Waypoint reached (yards). MovePath uses 0.35 + speed/7 and we match the
    -- shape of that: generous enough that a slightly-off corner still counts.
    ARRIVE = 2.0,
    -- Final waypoint gets a tighter radius -- arriving "roughly" at the
    -- destination is what makes a bot walk in small circles at the end.
    ARRIVE_FINAL = 1.5,
    -- Humanised only: the final radius is rolled in ARRIVE_FINAL x (1 - 0 .. this),
    -- floored at 1.1 yd (arriveRadius). 0 pins it to the exact disc.
    ARRIVE_FINAL_SPREAD = 0.27,
    -- Z is ignored beyond this for arrival: AANav waypoints sit on the mesh and
    -- the player capsule origin does not, so a strict 3D radius never trips.
    ARRIVE_Z = 4.0,
    -- Seconds inside ARRIVE of a corner at the wrong height before it is taken
    -- as reached anyway (the orbit guard in _tick's advance loop).
    ORBIT_S = 3.0,
    -- === HOW MUCH HEIGHT SEPARATES "THERE" FROM "UNDERNEATH IT" ==========
    --
    -- Arrival was tested in 2D only, everywhere. On flat ground that is right
    -- and this constant never fires. On a structure it is badly wrong: standing
    -- directly BENEATH the destination reads as standing ON it.
    --
    -- Measured live 2026-09-28 in Darnassus, which is a tree -- stacked
    -- walkways with the same x/y at many heights:
    --
    --   player  x=10425.1 y=783.6 z=1322.7
    --   goal    x=10458   y=828   z=1381        <- FIFTY-NINE YARDS UP
    --   Steering: already at destination -- not moving.
    --
    -- The owner's report was "its done a loop and falling down the same spot
    -- multiple times". It walked to the point under the target, declared
    -- arrival, was re-sent, and walked off the edge doing it.
    --
    -- === WHERE THIS APPLIES, AND WHERE IT DELIBERATELY DOES NOT ==========
    --
    -- ONLY Follow's entry test ("already at destination -- not moving"). NOT
    -- _exhausted's verdict, which stays 2D and is pinned by
    -- test_steering_arrival with a good reason of its own: a map-click or
    -- database z routinely sits several yards off the mesh, and gating the
    -- FINAL verdict on height would invent an "unreachable" out of a real
    -- arrival and defer the whole errand.
    --
    -- The asymmetry is the point. Refusing to start is cheap -- worst case we
    -- walk, and _exhausted still decides on arrival with the lenient rule.
    -- Refusing at the end is expensive. So the strict test goes where a mistake
    -- costs a walk, and the lenient one where a mistake costs the errand.
    --
    -- 12 yards: comfortably above the "several yards" of mesh and database
    -- noise that rule was written for, and far below a floor separation.
    ARRIVE_GOAL_Z = 12.0,
    -- How far OFF TO THE SIDE of the corridor's line the character may be and
    -- still have walkedPast() believe it. See the note above walkedPast for
    -- what the test is; this is the bound on how much damage a wrong answer
    -- can do, because a skip lets the driver cut the chord.
    --
    -- 5.0, which is AANav's own waypoint spacing (nav.lua:279 -- the server's
    -- densifier default, and what every corridor we get is built at). Two
    -- reasons, one from each side:
    --
    --   FLOOR. It has to clear the honest tracking error or the fix never
    --   fires. The loop already trusts cfg.ARRIVE (2.0 yd) as "on this
    --   waypoint", so the driver re-targets each new segment from up to 2.0 yd
    --   off its line and then converges (MOVE_CONE 60 deg, TURN_RATE 240
    --   deg/s closes 60 deg in 0.25 s, well inside the 0.7 s a 5 yd segment
    --   takes at run speed). 5.0 is 2.5x that and is never the binding
    --   constraint on a corridor being walked normally.
    --
    --   CEILING. One segment is the finest scale the corridor is resolved at
    --   -- two points closer together than the spacing are the same place as
    --   far as the path is concerned -- so a lateral error under one segment
    --   is "on route" by the path's own resolution and anything over it is
    --   not. Every case we must NOT skip for is far bigger than one segment:
    --   a WoW knockback throws ~20 yd, a detour round a wall is wider than the
    --   wall, a taxi is hundreds. None of them squeeze inside 5 yd.
    --
    --   THE "ONE SEGMENT" ARGUMENT NO LONGER PINS THIS TO 5.0. It was derived
    --   when AANav's default spacing was 5 yd; the server moved to v2.6.23 and
    --   /health now publishes default_spacing_yards = 2.0, so 5.0 is about two
    --   and a half segments. The value is KEPT because the ceiling that
    --   actually matters is the gap to the cases we must not skip for -- the
    --   nearest is a ~20 yd knockback, still four times this -- and because
    --   tightening toward 2.0 would start refusing skips for honest tracking
    --   error, which is the floor above and is what this bound exists to clear.
    --   Re-derive it against the live default rather than against this comment
    --   if the spacing moves again.
    PASSED_CORRIDOR = 5.0,
    -- REJOIN (owner, 2026-09-30): "if we run past the planned route / go off
    -- course, we should then path to the closest node before continuing ...
    -- rather than doubling all the way back". Off the line by more than
    -- PASSED_CORRIDOR, the driver rejoins at the nearest route point AHEAD --
    -- searching at most REJOIN_AHEAD yards of route from the current waypoint
    -- (so a knockback cannot skip a long stretch and cut through whatever the
    -- route was going round), and only if that point is within REJOIN_MAX_OFF
    -- (further off than that is a taxi / a fall, not "off course").
    REJOIN_AHEAD = 25.0,
    REJOIN_MAX_OFF = 25.0,
    -- Further candidates tried when the nearest is out of sight (see rejoinIndex).
    REJOIN_LOS_NEXT = 2,
    -- No horizontal progress for this long while holding forward = stuck.
    STUCK_S = 2.5,
    -- Progress that counts as "moved" for the stuck check (yards).
    STUCK_EPS = 0.5,
    -- How far from where a stall began counts as having got PAST it, which is
    -- what clears the stuck ladder (see the reset beside STUCK_EPS's use).
    STUCK_CLEAR_YD = 3.0,
    -- How long a Follow may go WITHOUT PROGRESS before it is a "timeout": the
    -- clock runs from the last time the character got PROGRESS_YD further along
    -- the route (Steering:_timedOut). It used to be an absolute per-Follow
    -- ceiling, which ended every route over ~840 yd (120 s at 7 yd/s) while it
    -- was making full progress (live, 2026-11-07, a 1842 yd Travel route).
    MAX_S = 120,
    PROGRESS_YD = 10,
    PROGRESS_EVERY = 1.0,
    -- ...and an absolute cap that scales with the route, so a bad path still
    -- cannot hold keys for ever: route length / (HARD_SPEED_FRAC of a run) +
    -- HARD_PAD_S, never under MAX_S, never over HARD_MAX_S. The route is the
    -- longer of the points and HARD_PATH_FACTOR x the straight line to the goal
    -- (a windowed route holds only the next stretch).
    HARD_RUN_YDPS = 7,
    HARD_SPEED_FRAC = 0.35,
    HARD_PAD_S = 60,
    HARD_MAX_S = 1800,
    HARD_PATH_FACTOR = 1.3,
    -- How many times a corridor that RAN OUT short of the goal may ask for a
    -- fresh one before we give up and say so. See _exhausted.
    --
    -- Two, for measured reasons. A replan is a Travel:Route poll worth up to
    -- ROUTE_TRIES * ROUTE_INTERVAL = 40 * 0.25 = 10 s (travel.lua:629-630), so
    -- two of them is ~20 s of retrying inside the 120 s MAX_S ceiling -- enough
    -- room for a server that declined once, and nowhere near enough to sit in a
    -- loop. An UNCAPPED replan against a target the mesh cannot reach holds the
    -- character still until MAX_S and then reports "timeout", which tells the
    -- caller nothing; an honest "path exhausted, N yd short" after two tries
    -- lets it pick something else.
    EXHAUST_REPLANS = 2,
    -- ...but a replan that recovered EXHAUST_PROGRESS of the gap is not counted
    -- against it: the server serves a long route in partial pieces (live,
    -- 2026-11-07, Redridge -> Stormwind: 2412 -> 2355 -> 2306 yd short, every
    -- piece real progress, dead on the third). The chain of such pieces is
    -- bounded by this, by the progress-aware timeout and by the hard cap.
    EXHAUST_CHAIN_MAX = 40,
    -- Yards a replan must claw back to count as progress. Below this the gap is
    -- treated as unchanged and the follow fails instead of replanning again.
    --
    -- THE STATED REASON FOR 5.0 WAS ALREADY STALE WHEN WRITTEN. It said "AANav's
    -- own default waypoint spacing is 5 yd, so anything smaller cannot even be
    -- one extra waypoint". The server moved to v2.6.23 the same night and
    -- /health now publishes default_spacing_yards = 2.0 (range 1.0-50.0), so
    -- 5.0 is two and a half waypoints, not one.
    --
    -- The VALUE is kept, because the argument it actually rests on is about
    -- MOVEMENT rather than waypoint count: a replan that recovers less than a
    -- few yards has not found a different way round, it has found the same way
    -- round. Tightening it toward the new 2.0 spacing would make the loop this
    -- guards against take longer to give up, which is the wrong direction.
    -- Measured after the server upgrade, the same Elwynn route answers
    -- identically -- 33 waypoints, complete=false, 192.3 yd short -- so nothing
    -- about the truncation this sits downstream of changed either.
    EXHAUST_PROGRESS = 5.0,
    -- === LOOK BEFORE YOU WALK ===========================================
    -- Constants for _blockedAhead. The reasoning lives there; these are the
    -- numbers and where each one came from.
    --
    -- Trace at 10 Hz, not 50. NOT for cost -- measured on the owner's live
    -- client, TraceLine is 0.017 ms per call, flat from 5 yd to 100 yd, so one
    -- per tick would be 0.085% of a 20 ms tick and is simply not worth
    -- throttling for. It is throttled for STABILITY (a wall is not a 20 ms
    -- event) and because lineHitsWall formats a cache key per call, and this
    -- file's rule is no new per-tick allocations.
    BLOCK_TRACE_S = 0.1,
    -- Do not trace to a waypoint further away than this. THE WHOLE FEATURE
    -- RESTS ON THIS NUMBER -- see _blockedAhead. Measured on the live client,
    -- eye-height-to-waypoint traces over 36 bearings on open walkable ground:
    --   5 yd 0/36 blocked   10 yd 0/36   20 yd 1/36 (2%)   40 yd 6/36 (16%)
    -- Beyond ~20 yd the answer stops being about obstacles and starts being
    -- about terrain, which is exactly what made V1 delete its probe. 15 yd
    -- sits inside the clean band with room to spare, and AANav's 5 yd spacing
    -- means the next waypoint is normally a third of it.
    BLOCK_TRACE_MAX = 15.0,
    -- How long a block must PERSIST before it is believed. Three traces at the
    -- rate above. A single blocked frame is a passing mob, a door mid-swing or
    -- the character's own footing, and acting on one would be the "constant
    -- replans -> zig-zag" V1 reported.
    BLOCK_CONFIRM_S = 0.3,
    -- Minimum gap between two blocked-recoveries, held in a FILE-LOCAL (see
    -- blockCooldownUntil) rather than on self. The lesson of ecb68a3a: a
    -- budget kept on the instance is reset by whatever re-enters Follow -- and
    -- the gatherer re-issues its move on failure, so something always does.
    -- A clock cannot be reset by re-entering anything. 5 s caps this feature
    -- at 12 interventions a minute in the worst case, and the cost of NOT
    -- firing is only that we wait for the 2.5 s stuck watchdog, i.e. exactly
    -- today's behaviour.
    BLOCK_COOLDOWN_S = 5.0,
    -- How far the character may travel while a block is being confirmed before
    -- the block stops counting as one. Over BLOCK_CONFIRM_S (0.3 s) a running
    -- character covers roughly 2 yd, so 1.0 is comfortably "moving" and well
    -- clear of the sub-yard drift of standing still against geometry.
    --
    -- The number only has to separate WALKING from WEDGED, not measure speed:
    -- the wedged case is the character pressed into a wall, where the position
    -- barely changes at all.
    BLOCK_MOVED_YD = 1.0,
    -- Lift, in yards, applied to BOTH ends of the block-trace ray.
    --
    -- The ray used to run player-z -> waypoint-z, i.e. foot height to foot
    -- height. That reads the GROUND as a wall twice over: on any upslope
    -- between here and the next corner, and -- the case the owner reported
    -- 2026-09-24 -- whenever a waypoint's own z is off. AANav's corners are
    -- snapped to the navmesh, not to the render mesh, so "floating or
    -- underground by 5-7 yd" is a normal amount of disagreement, and a corner
    -- 6 yd low turns the ray into a line fired into the hillside.
    --
    -- The consequence was not a missed detection, it was a CONFIDENT WRONG
    -- one: "waypoint 2 is behind solid geometry", a detour, a replan, and the
    -- same verdict again on the new corridor -- the owner's "a LOT of
    -- replanning which is nearly sending me backwards" and "causing bot to
    -- spin".
    --
    -- 1.5 yd is chest height and is the same lift AANav's own collision
    -- pipeline uses for exactly this reason ([NAV-5]: feet+0.5, chest+1.5).
    -- It does not weaken the check -- a real wall is still solid at chest
    -- height, which is the whole point of tracing there -- it stops the floor
    -- counting as one.
    BLOCK_TRACE_LIFT = 1.5,
    -- Largest turn a "detour" may be and still be a detour. Lidar:BestDetour
    -- returns the open bearing NEAREST the one we want, but when the only
    -- opening is behind us it returns that quite happily -- measured live at
    -- 135, 158 and 202 degrees. Past a right angle this is not going around an
    -- obstacle, it is abandoning the route and walking back down it, and the
    -- bot visibly reversed. Beyond this we decline and let the stuck watchdog
    -- take it 2.5 s later with the full recovery ladder behind it, which is
    -- the behaviour that existed before this trigger was added.
    BLOCK_DETOUR_MAX = math.pi / 2,
    -- How long a "the straight line hits a wall" verdict is trusted before it
    -- is re-traced. A caller in a movement loop re-issues the same move every
    -- tick, so an untimed re-trace would be ~60 TraceLines/sec against the
    -- ~10/sec bot_move.lua:3252 was written to stay under.
    LINEBLOCK_TTL = 1.5,
    -- === A WALL BEFORE CONTACT (2026-11-07) ==============================
    -- See Steering:_wallAhead. A chest-height trace from the character along
    -- the AIM line (the look-ahead output), AHEAD_TRACE_YD long, every
    -- AHEAD_TRACE_S. TraceLine flags 0x111 ONLY (Lidar's own): the 0x100000
    -- family crashed classic_beta inside M2HitTest.
    AHEAD_TRACE_YD = 3.0,
    AHEAD_TRACE_S = 0.1,
    -- ...but after a hit the next look comes this soon (3 yd is under half a second at a run).
    AHEAD_CONFIRM_S = 0.05,
    -- Never within this of _blockedAhead's last trace: the two share one 10 Hz.
    AHEAD_STAGGER_S = 0.04,
    -- Shortest ray worth casting (the ray stops 0.3 yd short of the waypoint).
    AHEAD_MIN_YD = 1.0,
    -- The knee-height ray sits this far below the chest ray (LosBlocked adds 1.8).
    AHEAD_LOW_DROP = 1.5,
    -- Hard cap on this check's traces: a bucket refilled at AHEAD_RATE per second,
    -- holding at most AHEAD_BUCKET. Every LosBlocked call it makes costs one.
    AHEAD_RATE = 10,
    AHEAD_BUCKET = 5,
    -- A character not closing on its hit (pressed on something) is looked at this seldom.
    AHEAD_STILL_S = 0.3,
    -- The chord result is reused this long for the same waypoint.
    AHEAD_CHORD_TTL = 0.5,
    -- Ray-originated recoveries allowed per Follow and per RAY_REC_YD of ground.
    RAY_REC_MAX = 1,
    RAY_REC_YD = 10,
    -- Forward is released this long when a wall is confirmed and nowhere to turn.
    AHEAD_HOLD_S = 0.5,
    -- Consecutive hits needed, no further apart than AHEAD_GAP_S, with the
    -- character having CLOSED at least AHEAD_CLOSE_YD toward the aim between
    -- them. A character that is not moving is the stall watchdog's, not this.
    AHEAD_HITS = 2,
    AHEAD_GAP_S = 0.5,
    AHEAD_CLOSE_YD = 0.3,
    -- A hit is dropped when the chord to the current waypoint is READABLY clear
    -- and the aim line points within this many degrees of that chord: both
    -- rays then run the same way and disagree, which is terrain, not a wall.
    AHEAD_CHORD_DEG = 15,
    -- A forward hit this recent says "solid ahead" to the stuck ladder, which
    -- then skips its jump rungs (a hit while pressed on a wall repeats at 10 Hz).
    SOLID_FRESH_S = 1.5,
    -- === CORNERS (2026-11-07) ============================================
    -- A waypoint is a CORNER when the route turns more than CORNER_TURN_DEG
    -- there, or the leg out of it (or the waypoint itself) is narrow / a door /
    -- off-mesh. Corners are reached at ARRIVE_CORNER yd (scaled down above
    -- CORNER_SPEED_REF yd/s, never under ARRIVE_CORNER_MIN) instead of ARRIVE,
    -- and within CORNER_NEAR_YD of one the forward cone is CORNER_CONE degrees
    -- instead of MOVE_CONE. Straight legs keep ARRIVE and MOVE_CONE.
    CORNER_TURN_DEG = 40,
    ARRIVE_CORNER = 0.8,
    ARRIVE_CORNER_MIN = 0.5,
    CORNER_SPEED_REF = 7,
    CORNER_CONE = 25,
    -- Humanised walks only (F5, humStyled): hold forward THROUGH a corner and arc it
    -- instead of stop -> pivot -> go. The cone near a corner is this wide, so
    -- forward is only let go when the route's aim is over ~90 deg off.
    CORNER_CONE_FLOW = 95,
    CORNER_NEAR_YD = 6,
    -- How long a destination stays refused after the stuck ladder gave up on
    -- it. Long enough that we stop re-issuing the doomed move, short enough
    -- that a gate opening (or the target simply moving) is picked up quickly.
    UNREACHABLE_S = 6.0,
    -- === THE SAME ROUTE FROM THE SAME SPOT (2026-10-10) ==================
    -- See Steering:_sameRouteAgain. A replan asked from within SAME_SPOT_YD
    -- of where the route being replaced was asked from, whose waypoints lie
    -- within SAME_ROUTE_YD of the old ones, is the old route.
    SAME_SPOT_YD = 2.0,
    SAME_ROUTE_YD = 1.0,
    -- The one back-off: how long the back key is held (a backpedal is ~4.5
    -- yd/s), how far behind us the ground is looked for first, and how far
    -- below our feet it may be and still be ground rather than a drop.
    BACKOFF_S = 1.0,
    BACKOFF_YD = 5.0,
    BACKOFF_DROP = 2.5,
    -- Having travelled this far since the last one, a same-route verdict is
    -- about a different snag and the back-off is allowed again.
    SAME_FORGET_YD = 10.0,
    -- === THE WORLD MOVED UNDER THE ROUTE (2026-10-15) ====================
    -- See Steering:_teleportGuard. A jump between two ticks further than
    -- TP_JUMP_YD + TP_JUMP_YDPS * dt (no ground speed is near 30 yd/s, so a
    -- frame hitch never trips it), a changed instance map (read at most every
    -- TP_MAP_EVERY s), or a fresh route whose first waypoint lies further than
    -- TP_FIRST_YD from us: the route is dropped, the keys released, and once
    -- the position has held within TP_SETTLE_YD for TP_SETTLE_S (never at the
    -- origin -- a loading screen reads (0, 0)) a route is asked from there.
    -- TP_HOLD_MAX / TP_REPLAN_MAX bound the wait and the ask.
    TP_JUMP_YD = 100,
    TP_JUMP_YDPS = 30,
    TP_FIRST_YD = 100,
    TP_MAP_EVERY = 1.0,
    TP_SETTLE_YD = 3,
    TP_SETTLE_S = 1.0,
    TP_SAME_YD = 3,
    -- The spot we stood on before the trip, read steady this long, is believed
    -- (a flipped map read, one wild tick -- review I1).
    TP_STAY_S = 2.0,
    -- The most of a gap between ticks the jump allowance grows by (review I2).
    TP_DT_MAX = 5,
    TP_HOLD_MAX = 30,
    TP_REPLAN_MAX = 15,
    -- === STEER AT THE ROUTE, NOT AT THE NEXT DOT (2026-10-10) ============
    -- See aimBearing and Steering:_followTurn; the reasoning and the measured
    -- numbers are there.
    --
    -- How far along the route the aim point sits, measured from the character
    -- (yards). Run speed is 7 yd/s, so this is ~0.85 s ahead; the waypoints are
    -- 2 yd apart, so it spans three of them.
    LOOK_AHEAD = 6.0,
    -- How far the line character -> aim point may pass from any waypoint it
    -- reaches over (yards). THE BOUND ON CORNER CUTTING: at a bend the aim
    -- point stops sliding along the far leg when the chord would miss the
    -- corner by more than this. Measured in tools/test_steering_track.lua: at
    -- 0.2 a 45 degree bend is cut 0.52 yd, what the old dot-to-dot driver cut
    -- (0.52); at 0.5 it was 0.80. Looser also forgives a ragged route more.
    LOOK_CUT = 0.2,
    -- How far off the line a look-ahead behind us may be re-taken from our foot ON the line (yards;
    -- aimBearing). Normal tracking error is 0.2-0.8 yd; further off it is left as it was, so a
    -- character well off the route does not aim across a corner. 1.0 -> 1.5 (2026-11-22): a humanised
    -- walk through a bend of 0.5 yd legs runs 1.0-1.2 yd off (Prie's live route,
    -- tools/test_steering_live_stutter.lua), and at 1.0 that tick's aim collapsed 128 deg sideways.
    LOOK_FROM_LINE = 1.5,
    -- A leg shorter than this (yards) is a dense route's: the only legs that rule applies on (the lead
    -- point runs ~1.5 yd ahead and a waypoint is ticked off within ~0.5 yd, so only legs under ~2 yd
    -- can be passed by the lead point before they are ticked off).
    LOOK_DENSE_LEG = 2.0,
    -- Sideways distance off the route that is not worth a correction (yards).
    -- Inside it the heading wanted is the route's own direction, so the
    -- character runs parallel to the line instead of weaving across it.
    TRACK_DEAD = 0.15,
    -- Heading error that starts a correction (degrees), and the smallest error
    -- a correction already under way still acts on. START is small because the
    -- wanted heading is now smooth; a correction is eased, never a snap.
    FOLLOW_START = 3,
    FOLLOW_STEP_MIN = 0.5,
    -- A correction stays live this long after its last step, then lands the
    -- heading exactly and goes quiet. Exact matters: a heading left 1 degree
    -- off drifts the character back across the line, which is the weave.
    FOLLOW_SETTLE_S = 0.3,
    -- Turn rate eases from full at this error down to a third (degrees).
    FOLLOW_EASE_DEG = 45,
    -- No turning back the other way within this long of the last step, unless
    -- the error is at least REVERSE_BIG degrees (a real corner, not a wobble).
    REVERSE_HOLD_S = 0.5,
    REVERSE_BIG = 15,
}

local pi, TWO_PI = math.pi, math.pi * 2
local atan2, sqrt, abs = math.atan2, math.sqrt, math.abs

-- === DO NOT WALK AT A WALL ===============================================
--
-- Owner, 2026-09-10, Black Rook Hold Arena (map 1504): "there are 3 gates, but
-- only 2 open. it gets stuck on the one gate in the middle that never opens...
-- it thinks it can run / cast through the middle gate, and it CAN NOT" -- plus
-- "sometimes on random maps we even get stuck in spawn".
--
-- WHY NO NAVMESH CAN ANSWER THIS. Both backends are baked STATIC geometry:
-- the pre-bake grid and EZNav's .mmtile alike. An arena gate is a DYNAMIC
-- GameObject, so at bake time there is no door there and the opening is plain
-- walkable floor. Swapping backends changes nothing, which is why "we are on
-- EZNav now" did not help. TrinityCore hits the same wall and needs a separate
-- DynamicMapTree keyed on gameobject state to answer it.
--
-- TraceLine IS the answer, and we already had it. aa/systems/lidar.lua:58-65
-- calls the unlocker's TraceLine -- the CLIENT'S OWN COLLISION. It knows the
-- middle gate is solid right now and it knows when a gate opens, because it
-- asks the game rather than a file. Until now LosBlocked was used only to pick
-- NICE positions (cover, keeping the team healable, bot_move.lua:3258) and was
-- never once asked the question that matters here: can I actually get there.
--
-- SCOPE, deliberately narrow: this gates the STRAIGHT-LINE FALLBACK only, not
-- routed moves. A real corridor goes around corners, and a corner blocks a
-- straight trace while being perfectly walkable -- tracing a routed path would
-- refuse good moves. At the fallback we already know no route exists, so the
-- line IS the move, and a blocked line means we are about to walk into
-- something.
--
-- FAILS OPEN. LosBlocked returns nil when TraceLine is unavailable (Daemonic
-- shim absent, API missing), and nil must mean "do not know", never "blocked" --
-- turning a missing primitive into a movement freeze is a worse bug than the
-- one being fixed.
local lineBlock = { key = nil, at = 0, blocked = false }

-- === REMEMBER WHAT BEAT US ===============================================
--
-- _recoverStuck already ends at `self._hardStuck = true` with the comment
-- "Published so other systems can escalate" -- and MEASURED 2026-09-10,
-- NOTHING ESCALATES: the only two readers outside this file (state.lua:163,
-- settings.lua:1063) display it. So the ladder gives up, the caller re-issues
-- the identical move on the next tick, and the bot grinds against the same
-- geometry until the match ends. That is the "stuck in spawn on random maps"
-- half of the report -- the surface varies, the loop does not.
--
-- Keyed on the DESTINATION, not the obstacle: we do not know what stopped us,
-- only that going there did not work. Coarse 2 yd buckets for the same reason
-- lineBlock uses them.
--
-- Bounded and self-pruning. A permanent blacklist would be a worse bug than
-- the one it fixes: gates open, players move, and a destination that was
-- unreachable ten seconds ago usually is not now.
local unreachable = {}

local function destKey(x, y)
    return string.format("%d:%d", (x or 0) / 2, (y or 0) / 2)
end

-- === ...AND TELL EVERYBODY ELSE (2026-10-10) =============================
--
-- The 6 s table above was read by Steering:MoveTo and nothing else, so the
-- quest engine, the node picker and vendor travel each re-issued the move the
-- ladder had just given up on. AA.Unreachable (aa/systems/unreachable.lua) is
-- the one list they all read now, and this is where Steering writes it: the
-- 6 s refusal becomes that list's first tier (30 s, then 2 min, then 5 min for
-- a destination that keeps failing; arriving clears it).
--
-- NOT IN AN ARENA. Everything the note above says about gates is still true
-- there -- "short enough that a gate opening is picked up quickly" -- and a
-- destination refused for minutes in a two minute match is a lost match. In
-- an arena the 6 s table is the whole rule, exactly as it was.
--
-- The 6 s table is still written everywhere: it is what stands when the list
-- is not loaded, or declines to count a failure (navigation blind).
function Steering:_tellUnreachable(x, y, z, why)
    local e
    pcall(function()
        local U, AN = AA.Unreachable, AA.ArenaNav
        if not (U and U.Mark) then return end
        if AN and AN.IsAvailable and AN:IsAvailable() then return end
        e = U:Mark(nil, x, y, z, nil, why or "stuck")
    end)
    return e
end

-- Returns the shared list's entry when it took the mark (its untilAt is how
-- long the refusal really lasts), else nil: the 6 s rule alone.
function Steering:_markUnreachable(x, y, z, why)
    local now = (GetTime and GetTime()) or 0
    unreachable[destKey(x, y)] = now
    -- Prune opportunistically -- no ticker, and the table can only hold as many
    -- distinct 2 yd buckets as we failed to reach inside one TTL window.
    for k, t in pairs(unreachable) do
        if (now - t) > cfg.UNREACHABLE_S then unreachable[k] = nil end
    end
    return self:_tellUnreachable(x, y, z, why)
end

function Steering:_destUnreachable(x, y)
    local now = (GetTime and GetTime()) or 0
    local t = unreachable[destKey(x, y)]
    if t then
        if (now - t) <= cfg.UNREACHABLE_S then return true end
        unreachable[destKey(x, y)] = nil
    end
    -- The shared list. Unreadable = not held: a nil is a question, and the
    -- move is allowed, as it was before there was a list.
    local held = false
    pcall(function()
        local U, AN = AA.Unreachable, AA.ArenaNav
        if not (U and U.Check) then return end
        if AN and AN.IsAvailable and AN:IsAvailable() then return end
        held = U:Check(nil, x, y, nil) ~= nil
    end)
    return held
end

local function lineHitsWall(px, py, pz, x, y, z)
    local L = AA.Lidar
    if not (L and L.LosBlocked) then return false end
    local now = (GetTime and GetTime()) or 0
    -- Coarse 2 yd buckets: a mover re-issuing the "same" goal never repeats the
    -- coordinates exactly (same reasoning as arena_nav.lua's pathFail key).
    local key = string.format("%d:%d:%d:%d",
        (px or 0) / 2, (py or 0) / 2, (x or 0) / 2, (y or 0) / 2)
    if lineBlock.key == key and (now - lineBlock.at) < cfg.LINEBLOCK_TTL then
        return lineBlock.blocked
    end
    local ok, hit = pcall(function() return L:LosBlocked(px, py, pz, x, y, z) end)
    if not ok then return false end
    lineBlock.key, lineBlock.at, lineBlock.blocked = key, now, (hit == true)
    return lineBlock.blocked
end

-- Earliest time a blocked-recovery may fire again. FILE-LOCAL on purpose, for
-- the reason cfg.BLOCK_COOLDOWN_S gives: a budget on `self` is reset by
-- anything that re-enters Follow, and the gatherer re-issues its move on every
-- failure. Same storage choice, for the same reason, as lineBlock and
-- unreachable above.
local blockCooldownUntil = 0

-- === PRIMITIVES ==========================================================
-- Resolved lazily and cached. Unlock is promoted by the adapter
-- (_autoazerothV2.lua:173) but this module can load before the game is ready,
-- and a nil captured at file scope is the exact defect class that cost us
-- Spell.lua:935 -- so nothing here is captured at load.
-- Natives and Unlock come off the host proxy (AA.Host), never _G. Each read of a Host name builds a
-- fresh wrapper closure, and this module asks every tick, so a resolved function is kept.
local nativeCache = {}
local function native(name)
    local f = nativeCache[name]
    if f then return f end
    local H = AA.Host
    f = H and H[name]
    if type(f) == "function" then
        nativeCache[name] = f
        return f
    end
    return nil
end

-- Unlock(function_object, ...): the protected call takes the FUNCTION, not its name, and raises on
-- failure. No Unlock -> refuse, no bare call.
local function press(name)
    local unlock, fn = native("Unlock"), native(name)
    if not (unlock and fn) then return false end
    return (pcall(unlock, fn))
end

-- Push the heading server-side, per the NilName doc's note on SetPlayerFacing.
--
-- RETAIL (and any flavour whose Flavour:IsRetail() is not false) keeps the old
-- behaviour exactly: one heartbeat per call. flavour changes stay in their flavour.
--
-- NON-RETAIL (classic_beta) is SPARSE and EVENT-DRIVEN. A heartbeat only adds the
-- facing to the server's idea of where we are, so it is sent once the facing has
-- accumulated ~HB.SYNC_RAD of turn (`step` is each call's facing change; a call
-- with no step, or `force`, is an explicit sync) and then not again for
-- HB.MIN_GAP..HB.MAX_GAP (a fresh draw each time; a forced one still waits
-- HB.FORCE_GAP). Key-state edges do NOT sync: the key packets carry position.
-- HB.STALE is the safety net the friend's version lacked: a character that has
-- been turning too little for HB.STALE still sends one, so a long straight run
-- never goes silent for longer than that.
-- (One table: the chunk is near Lua 5.1's 200-locals cap.)
local HB = {
    MIN_GAP = 0.9,             -- floor between routine syncs
    FORCE_GAP = 0.35,          -- floor for an explicit sync request
    MAX_GAP = 2.0,             -- longest routine draw
    SYNC_RAD = math.rad(20),   -- accumulated turn before a routine sync
    STALE = 4.0,               -- never silent longer than this while called
    lastAt = -1e9, nextGap = 0.9, accum = 0,
    stats = { n = 0, gaps = {} },
    isRetail = nil, seed = nil,
}
local function hbClassic()
    if HB.isRetail == nil and AA.Flavour and AA.Flavour.IsRetail then
        HB.isRetail = (AA.Flavour:IsRetail() == true)
    end
    return HB.isRetail == false
end

-- Is a humanised walk in force (AA.Humanise's own gate: classic_beta AND the
-- nav.humanise setting AND a derived style)? Retail and the setting-off case
-- answer false and walk exactly as before. Call at most once per tick.
local function humStyled()
    local h = AA.Humanise
    if not (h and h.Profile) then return false end
    local ok, p = pcall(h.Profile, h)
    return ok and type(p) == "table" and not p.neutral
end

-- A PRIVATE random stream (Park-Miller) for the non-retail humanisation draws
-- below: heartbeat gaps, jump gaps, turn-rate wander, arrival radius, coasting.
-- The humanise tests pin the global math.random stream and count its calls, and a
-- rotation may reseed it, so none of these touch it. Seeded once from the clock.
local function privRand()
    if not HB.seed then
        local t = (GetTime and GetTime()) or 0
        HB.seed = math.floor(t * 1000) % 2147483646 + 1
    end
    HB.seed = (HB.seed * 16807) % 2147483647
    return (HB.seed - 1) / 2147483646
end

-- step may be negative; only the magnitude of the facing change matters.
-- A heartbeat is only for turning on the spot: while the character moves, the
-- movement packets already carry position and facing. true = moving, false =
-- stood still, nil = unreadable (a question, not an answer: that sends).
local hbMoving
do
    -- (hoisted, not a fresh closure per call: this runs on every facing write)
    local function readMoving()
        local v = GetUnitSpeed("player")
        if type(v) ~= "number" then return nil end
        return v > 0
    end
    hbMoving = function()
        if not GetUnitSpeed then return nil end
        -- The speed can be a SECRET number under taint: type() still says "number" and the
        -- compare throws, which failed the whole steering tick and released the keys. The
        -- compare is inside the pcall, and a throw reads as unknown.
        local ok, moving = pcall(readMoving)
        if not ok then return nil end
        return moving
    end
end

local function heartbeat(force, step)
    local unlock, hb = native("Unlock"), native("SendMovementHeartbeat")
    if not (unlock and hb) then return end
    -- Seated by Rest: nothing is sent (a pending sync stays owed for after the meal).
    if Steering:_seated("heartbeat") then return end
    -- Moving: the movement packets carry the facing, nothing is owed.
    if hbMoving() == true then HB.pending = false HB.accum = 0 return end
    if hbClassic() then
        local now = (GetTime and GetTime()) or 0
        local gap = now - HB.lastAt
        -- A TURN INSIDE THE GAP WINDOW IS OWED, NOT DROPPED (#115, 2026-11-29). The step used to
        -- be counted only after the gap test, so a stationary turn finished inside it never
        -- reached the server: our facing read "on target", the server's did not, and every cast
        -- was refused "not in front" until the character next moved. Count it first; a sync the
        -- gap holds back is marked pending and the 50 Hz tick flushes it once the turn is done.
        local measured = type(step) == "number"
        if measured then HB.accum = HB.accum + math.abs(step) end
        -- gap < 0: the clock went backwards, send and re-anchor.
        if gap >= 0 and gap < (force and HB.FORCE_GAP or HB.nextGap) then
            if force or HB.accum >= HB.SYNC_RAD then HB.pending = true end
            return
        end
        if not force and measured and HB.accum < HB.SYNC_RAD and gap >= 0 and gap < HB.STALE then
            return
        end
        local st = HB.stats
        if st.n > 0 and gap >= 0 then
            local gaps = st.gaps
            if #gaps >= 256 then table.remove(gaps, 1) end
            gaps[#gaps + 1] = gap
        end
        st.n = st.n + 1
        HB.accum = 0
        HB.pending = false
        HB.nextGap = HB.MIN_GAP + privRand() * (HB.MAX_GAP - HB.MIN_GAP)
        HB.lastAt = now
    end
    pcall(unlock, hb)
end

-- Other systems (water, transport, fishing, flight) share this one entry so the
-- whole client keeps a single cadence (retail: unchanged, one per call).
AA.SyncMovement = function(force, step) heartbeat(force == true, step) end

-- The stuck ladder's jump. On land a plain press; IN WATER that press is
-- "start ascending" and stays held (the bobbing bug), so it goes through
-- AA.Water:TapJump, which releases ascend first and the jump after.
local function ladderJump()
    if AA.Water and AA.Water.TapJump and AA.IsSwimming and AA.IsSwimming() then
        local ok = pcall(AA.Water.TapJump, AA.Water)
        if ok then return end
    end
    press("JumpOrAscendStart")
end

-- === MATH ================================================================

-- Are we AT a destination? Horizontally within `within`, and -- when both
-- heights are readable -- on the same level rather than under it.
--
-- A nil z on either side FAILS OPEN to the old 2D answer: an unreadable height
-- must not turn a completed journey into an unreachable one. The height is only
-- ever used to REFUSE an arrival it would otherwise have granted.
local function atGoal(px, py, pz, goal, within, cfgT)
    if not (px and goal and goal.x and goal.y) then return false end
    local dx, dy = goal.x - px, goal.y - py
    if math.sqrt(dx * dx + dy * dy) > within then return false end
    -- goal.arriveZ: a caller's STRICT height (the quest engine's approach to a
    -- unit a floor above or below, Pal / Gretchen Dedmar 2026-11-22).
    if pz and goal.z and math.abs(goal.z - pz) > (tonumber(goal.arriveZ) or cfgT.ARRIVE_GOAL_Z) then
        return false
    end
    return true
end

local function playerPos()
    local f = native("ObjectPosition")
    if type(f) ~= "function" then return nil end
    local ok, x, y, z = pcall(f, "player")
    if not ok or type(x) ~= "number" then return nil end
    return x, y, z
end

-- Are we standing on (x, y, z)? THE test Follow makes on entry ("already at
-- destination -- not moving"), published so aa/systems/navigation.lua can ask
-- it BEFORE it asks the nav server for a route to the spot we are on. One
-- definition, so the two can never disagree. An unreadable position is false.
function Steering:AtGoal(x, y, z, arriveZ)
    if type(x) ~= "number" or type(y) ~= "number" then return false end
    local px, py, pz = playerPos()
    if not px then return false end
    return atGoal(px, py, pz, { x = x, y = y, z = z, arriveZ = tonumber(arriveZ) }, cfg.ARRIVE_FINAL, cfg)
end

-- Raw heading in radians, from the unlocker natives (plain numbers, no taint).
--
-- This comment used to say SetPlayerFacing was avoided because V1 measured it
-- turning the CAMERA rather than the body. That is DISPROVEN -- measured
-- directly: SetPlayerFacing(301.5 deg) moved ObjectFacing to exactly 301.5, and
-- walking forward then travelled 8.3 yd along 301.5. It turns the BODY, and the
-- turn block in _tick uses it, rate-limited so it never snaps.
--
-- ObjectFacing is the documented reader (0..2pi); ObjectRotation is the name
-- that actually resolves, so it is tried first. ObjectRawRotation is NOT a
-- NilName name and is not attempted.
local function playerFacing()
    local f = native("ObjectRotation") or native("ObjectFacing")
    if type(f) ~= "function" then return nil end
    local ok, r = pcall(f, "player")
    if not ok or type(r) ~= "number" then return nil end
    return r % TWO_PI
end

-- EVERY FACING STEERING WRITES IS A WORLD ANGLE, AND GOES THROUGH HERE.
-- Aboard a transport, SetPlayerFacing takes a TRANSPORT-RELATIVE angle while
-- ObjectRotation / GetPlayerFacing read back the WORLD angle -- MEASURED
-- 2026-10-22 on the Deeprun Tram's docked car 657022 (rot 1.5708):
-- SetPlayerFacing(0) read back 1.571. Unbiased, every turn on a car is off by
-- the car's rotation (live: the step off a tram walked along the car, not off
-- it). So the angle written is the world one minus AA.Transport:FacingBias()
-- -- the car's rotation while we stand on it, else 0, asked on EVERY call
-- (never latched: the moment we step off it is 0 again).
-- === NO TURN WHILE SEATED (owner 2026-11-29, Forever) ====================
--
-- Owner: "the player DOES stand up ... the buff does not go ... extra food is not being used".
-- A facing write while seated plays the stand-up on OUR client only: the server never hears a
-- movement, so it keeps us seated and the Food/Drink buff runs on -- a graphical stand that
-- looks like a cancelled meal. So while AA.Rest has the character seated (resting, a meal
-- running or the SIT emote done) and out of combat, every facing write and every heartbeat is
-- held. Combat lifts it at once (and Rest stops on combat anyway). Retail: unchanged.
-- One Info line per rest names the first writer held, so a live log says who was turning.
function Steering:_seated(who)
    local R = AA.Rest
    if not (R and R._resting) then return false end
    if not hbClassic() then return false end
    local okC, fight = pcall(function() return UnitAffectingCombat("player") == true end)
    if not okC or fight then return false end
    local okM, meal = pcall(R.MealOn, R)
    if not ((okM and meal == true) or R._sat == true) then return false end
    if self._seatLogFor ~= R._since then
        self._seatLogFor = R._since
        if AA.Log then AA.Log:Info("Steering", "seated (resting): held a %s, no facing write", tostring(who)) end
    end
    return true
end

local function setWorldFacing(sf, want)
    local bias = 0
    local T = AA.Transport
    if T and T.FacingBias then
        local ok, b = pcall(T.FacingBias, T)
        if ok and type(b) == "number" then bias = b end
    end
    -- `sf` is the SetPlayerFacing function object (native("SetPlayerFacing")); it is called THROUGH
    -- Unlock, and refused when Unlock is absent.
    local unlock = native("Unlock")
    if not (unlock and sf) then return false end
    if Steering:_seated("snap") then return false end
    return pcall(unlock, sf, (want - bias) % TWO_PI)
end
Steering._setWorldFacing = setWorldFacing

-- AA.Transport says "no stuck recovery" (aboard / boarding / stepping off a
-- tram car -- T:SuppressRecovery): no jump, no sidestep, no recovery facing,
-- no learned blocker. A stall then simply ends the Follow; the transport
-- episode judges it. Asked every time, never latched.
local function transportHold()
    local T = AA.Transport
    if not (T and T.SuppressRecovery) then return false end
    local ok, v = pcall(T.SuppressRecovery, T)
    return ok and v == true
end
Steering._transportHold = transportHold

-- Shortest signed difference, in (-pi, pi]. Positive = target bearing is
-- counter-clockwise from us.
local function angleDelta(from, to)
    local d = (to - from) % TWO_PI
    if d > pi then d = d - TWO_PI end
    return d
end

-- === PASSED IS NOT THE SAME QUESTION AS REACHED ==========================
--
-- The advance loop in _tick only ever asked "am I within cfg.ARRIVE (2.0 yd)
-- of this waypoint". A waypoint the character walked PAST at 3 yd was never
-- "reached", so the loop broke on it and the driver turned round and steered
-- BACKWARDS to it. Owner, 2026-09-24: "i still see the bot going back and
-- forth on nodes that have already been passed ... if we have passed the
-- point 1, we can get rid of it".
--
-- THE SHAPE THAT MAKES IT BITE, measured. AANav waypoint 1 is its SNAPPED
-- ENTRY onto the navmesh, not the player -- measured player (8200,-4375) vs
-- wp1 (8177,-4376), 23 yd BEHIND and in the opposite direction. Follow and
-- _requestReplan both start at index 2 for that reason, and that was enough
-- while wp1 was a lone point. It is NOT enough now: the server densifies to
-- nav.spacing (5.0 yd default, nav.lua:279), so those 23 yd arrive as ~5
-- waypoints behind the player, the index-2 heuristic eats exactly ONE, and
-- the remaining four are 5-18 yd away -- far outside the 2.0 yd bubble, so
-- the old loop could never clear them. The character walks 18 yd backwards
-- through them and then forwards again. That is the back-and-forth.
--
-- THE TEST. Beyond the plane through b, perpendicular to the segment a->b
-- that arrives at it: dot(player - b, unit(b - a)) > 0.
--
-- WHY THE OFFSET IS MEASURED AGAINST THE LINE AND NOT THE SEGMENT. Being far
-- ALONG the segment's line is the passed condition itself, so clamping the
-- distance to the segment's endpoints would veto every skip this exists to
-- make -- the 18-yd-behind case above would score 18 yd "off route" and never
-- fire. What we want to bound is the LATERAL error, and that is the cross
-- product, not the point-to-segment distance.
--
-- WHY IT IS BOUNDED AT ALL (cfg.PASSED_CORRIDOR). Naive projection with no
-- bound is how a knockback, a wall detour or a taxi cuts the whole corridor:
-- dragged sideways, the player projects "past" a long run of waypoints at
-- once and the driver then drives the chord through whatever the corridor was
-- going around. The bound also keeps the loop honest about parallel geometry
-- -- a bridge over a road runs the same way at the same lateral offset -- and
-- zOk (cfg.ARRIVE_Z, 4.0) is required alongside it for exactly that pair.
--
-- A hairpin needs no bound: the return leg points the OPPOSITE way, so its
-- waypoints score dot < 0 and are correctly not-passed.
local function walkedPast(px, py, ax, ay, bx, by)
    local dx, dy = bx - ax, by - ay
    local len = sqrt(dx * dx + dy * dy)
    -- No direction to project against. AANav can emit coincident points where
    -- two polys meet; the proximity test above is the only judge of those.
    if len < 0.01 then return false end
    dx, dy = dx / len, dy / len
    if ((px - bx) * dx + (py - by) * dy) <= 0 then return false end
    local wx, wy = px - ax, py - ay
    return abs(wx * dy - wy * dx) <= cfg.PASSED_CORRIDOR
end

local function dist2D(x1, y1, x2, y2)
    local dx, dy = x2 - x1, y2 - y1
    return sqrt(dx * dx + dy * dy)
end

-- Is `fresh` the corridor `old` again? Same length, and every waypoint within
-- cfg.SAME_ROUTE_YD of its twin (flat: nav.lua snaps z to the drawn ground and
-- may snap it differently twice). A window batch or a route from somewhere
-- else never matches, which is the safe way round.
local function sameRoute(old, fresh)
    if type(old) ~= "table" or type(fresh) ~= "table" or #old ~= #fresh or #old == 0 then
        return false
    end
    for i = 1, #old do
        local a, b = old[i], fresh[i]
        if not (a and b and a.x and b.x and a.y and b.y) then return false end
        if dist2D(a.x, a.y, b.x, b.y) > cfg.SAME_ROUTE_YD then return false end
    end
    return true
end

-- Is there ground behind us to back onto? Two rays straight down, half way and
-- all the way along the back-off. No TraceLine, or either ray finding nothing
-- within cfg.BACKOFF_DROP of our feet, is a NO: a nil is a question, and the
-- answer to "may I walk backwards blind" is not yes.
local function groundBehind(px, py, pz, facing)
    local tl = native("TraceLine")
    if type(tl) ~= "function" or not (px and pz and facing) then return false end
    for k = 1, 2 do
        local d = cfg.BACKOFF_YD * k / 2
        local bx, by = px - math.cos(facing) * d, py - math.sin(facing) * d
        local ok, a = pcall(tl, bx, by, pz + 2.0, bx, by, pz - cfg.BACKOFF_DROP, 0x111)
        -- NilName answers the hit position, the Daemonic shim (hit, x, y, z).
        local hit = ok and ((type(a) == "boolean" and a) or type(a) == "number")
        if not hit then return false end
    end
    return true
end

-- Closest point on segment a->b to (px,py): returns 2D distance and t (0..1).
local function segClosest(px, py, ax, ay, bx, by)
    local dx, dy = bx - ax, by - ay
    local len2 = dx * dx + dy * dy
    if len2 < 1e-6 then return dist2D(px, py, ax, ay), 1 end
    local t = ((px - ax) * dx + (py - ay) * dy) / len2
    if t < 0 then t = 0 elseif t > 1 then t = 1 end
    return dist2D(px, py, ax + dx * t, ay + dy * t), t
end

-- === WHERE AM I ON THIS ROUTE (2026-09-30) ================================
--
-- The index of the waypoint AHEAD of the player's nearest point on the route,
-- searching segments (pts[i-1] -> pts[i]) from i = fromIndex for at most
-- cfg.REJOIN_AHEAD yards of route. Same-floor only (cfg.ARRIVE_Z, the bridge
-- over the road), and only within cfg.REJOIN_MAX_OFF of the route. nil = no
-- confident answer; the caller keeps what it had.
--
-- allowFirst: when the nearest point is the very START of the first segment
-- searched, answer fromIndex - 1 -- that waypoint is still ahead of us (a
-- fresh batch whose waypoint 1 we have not reached yet).
local function rejoinIndex(pts, fromIndex, px, py, pz, allowFirst)
    if type(pts) ~= "table" or not px then return nil end
    local best, bestD, along = nil, nil, 0
    for i = math.max(2, fromIndex), #pts do
        local a, b = pts[i - 1], pts[i]
        if along > cfg.REJOIN_AHEAD then break end
        local d, t = segClosest(px, py, a.x, a.y, b.x, b.y)
        local zOk = true
        if pz and a.z and b.z then
            zOk = abs((a.z + (b.z - a.z) * t) - pz) <= cfg.ARRIVE_Z
        end
        if zOk and d <= cfg.REJOIN_MAX_OFF and (bestD == nil or d < bestD) then
            bestD = d
            best = (allowFirst and i == math.max(2, fromIndex) and t <= 0) and (i - 1) or i
        end
        along = along + dist2D(a.x, a.y, b.x, b.y)
    end
    -- LINE OF SIGHT to the candidate (2026-11-07). The nearest point on the
    -- route is nearest through a wall just as readily as across a field, and
    -- the character then walked INTO the wall to reach it. Only a trace that
    -- says BLOCKED refuses; no Lidar, no z, a throw or a nil is a question and
    -- the candidate stands. The callers' own fallback is the answer (index 1
    -- for a fresh batch, the waypoint already held for an off-route rejoin).
    -- The ray runs from the player's height to the candidate's own (it follows
    -- the ground between them, it is not level). A candidate whose ray the
    -- terrain itself blocks (stairs, a curved ramp) is not the end of it: the
    -- next cfg.REJOIN_LOS_NEXT along the route are tried, each tested the same
    -- way, before the answer is nil.
    if best and pz and AA.Lidar and AA.Lidar.LosBlocked then
        for k = best, math.min(#pts, best + cfg.REJOIN_LOS_NEXT) do
            local c = pts[k]
            local seen = true
            if c and c.x and c.y then
                local ok, blockedFlag = pcall(AA.Lidar.LosBlocked, AA.Lidar, px, py, pz, c.x, c.y, c.z or pz)
                seen = not (ok and blockedFlag == true)
            end
            if seen then return k end
        end
        return nil
    end
    return best
end
Steering._rejoinIndex = rejoinIndex

-- === A SWAPPED-IN WINDOW MUST NOT START BEHIND US (2026-11-20) ===========
--
-- The next window is asked for while the character keeps running (_prefetchWindow), and the
-- reply is swapped in 0.3-1 s later: 2-7 yd of running at 7 yd/s. Its first waypoints can
-- therefore lie BEHIND us, and rejoinIndex can answer nil (the line-of-sight refusal) or the
-- start of the batch (`or 1`). Aiming at a waypoint behind the character turned it round
-- while it kept running: measured live on the owner's client, the waypoint index fell from
-- ~19 to 1-2 every 4-5 s, the bearing to the new first waypoint jumped 50-150 deg, and the
-- facing swung back and forth for 2-3 s, a 270+ degree spin about every 10 s.
--
-- Walk the index on past leading waypoints that are behind us (we are already beyond them
-- along their own leg) or that we are standing on. Bounded, never past the last leg.
-- Where the current motion carries us after the client's facing->movement delay (see the aim in
-- _tick). Velocity is measured from our own position samples (smoothed), so it is the walk the
-- client is actually doing, not the facing we last wrote. Standing still, or a gap / teleport in
-- the samples, answers the present position.
Steering.AIM_LEAD_S = 0.2   -- the client moves along the facing from ~0.2 s earlier (measured live 2026-11-20)
Steering.EXACT_PATH = true  -- follow the nav path exactly: no wobble, line shift, corner cut, overshoot or coast
Steering.AIM_SIDE_GAIN = 1     -- share of the sideways error the heading corrects for (1 = the old full pursuit)
function Steering:_leadPos(px, py, now, facing)
    -- A SMITH PREDICTOR. Over the next AIM_LEAD_S the character will walk along the facings we have
    -- ALREADY written (the client applies each one ~AIM_LEAD_S late), so the position the aim should
    -- be taken from is the present one plus that stretch of facing history, at the measured speed.
    -- Using the present velocity instead (the facing from AIM_LEAD_S ago) left the heading wagging.
    local L = Steering.AIM_LEAD_S
    -- The previous sample is kept in ONE table rewritten in place, and the history
    -- entries are recycled through _leadPool: this runs at 50 Hz and two fresh tables
    -- a tick were a steady share of the tick's garbage (perf, 2026-11-22).
    local lp = self._leadPrev
    local lpx, lpy, lpt
    if lp then
        lpx, lpy, lpt = lp.x, lp.y, lp.t
        lp.x, lp.y, lp.t = px, py, now
    else
        self._leadPrev = { x = px, y = py, t = now }
    end
    local h = self._leadHist or {}
    self._leadHist = h
    if not (px and py and facing) or L <= 0 then return px, py end
    -- measured on classic_beta only; retail keeps the plain aim until it is measured there
    if AA.Flavour and AA.Flavour.IsRetail and AA.Flavour:IsRetail() then return px, py end
    local pool = self._leadPool
    if not pool then pool = {}; self._leadPool = pool end
    local e = pool[#pool]
    if e then
        pool[#pool] = nil
        e.t, e.f = now, facing
    else
        e = { t = now, f = facing }
    end
    h[#h + 1] = e
    while #h > 1 and (now - h[1].t) > L + 0.1 do pool[#pool + 1] = table.remove(h, 1) end
    -- measured speed (yd/s), smoothed; 0 while standing
    local spd = self._leadSpd or 0
    if lp then
        local dt = now - lpt
        if dt > 0 and dt <= 0.3 then
            local v = dist2D(px, py, lpx, lpy) / dt
            if v > 20 then v = spd end
            spd = spd + (v - spd) * math.min(1, dt / 0.1)
        elseif dt > 0.3 then
            spd = 0
        end
    end
    self._leadSpd = spd
    if spd < 0.5 then return px, py end
    -- the walk the client still owes us: each history sample's facing, for the time it is in force
    local qx, qy = px, py
    local from = now - L
    for k = 1, #h do
        local t0 = math.max(h[k].t, from)
        local t1 = (h[k + 1] and h[k + 1].t) or now
        if t1 > t0 then
            local d = spd * (t1 - t0)
            qx, qy = qx + math.cos(h[k].f) * d, qy + math.sin(h[k].f) * d
        end
    end
    return qx, qy
end
-- (In a block, and reached as Steering._skipBehind: this chunk is at Lua's 200-local limit.)
--
-- A NEW WINDOW IS A CONTINUATION, NOT A NEW ROUTE (2026-11-20). Measured live on the owner's client:
-- a window is swapped in every ~4 s (30 yd at run speed) and the server answers each one with a route
-- that starts at the live position and runs ~1-3 yd to the side of, and 20-30 deg off, the line
-- being walked. Taking its first waypoints made the character re-aim at a different line after
-- every swap: a lateral jump and a heading jolt every 4 s, the weave in the owner's route sketch.
-- Steering._spliceWindow keeps the old route ahead of us and takes the new window only from where
-- it first reaches the old route's last waypoint, so the line near the character does not move.
-- nil = could not splice (the new window diverges from the old end, or there is nothing beyond it,
-- or too little old route is left): the caller takes the new window as before.
do
    function Steering._spliceWindow(old, oi, new)
        if type(old) ~= "table" or type(new) ~= "table" or type(oi) ~= "number" then return nil end
        if oi < 1 or oi > #old or #new < 2 then return nil end
        local last = old[#old]
        if not (last and last.x) then return nil end
        local best, bestD
        for m = 1, #new do
            local d = dist2D(new[m].x, new[m].y, last.x, last.y)
            if not bestD or d < bestD then bestD, best = d, m end
        end
        if not best or bestD > 4.0 or best >= #new then return nil end
        local rem = 0
        for k = oi, #old - 1 do rem = rem + dist2D(old[k].x, old[k].y, old[k + 1].x, old[k + 1].y) end
        if rem < 8 then return nil end
        local from = math.max(1, oi - 1)
        local joined = {}
        for k = from, #old do joined[#joined + 1] = old[k] end
        for m = best + 1, #new do joined[#joined + 1] = new[m] end
        return joined, oi - from + 1
    end
end
-- A NODE BESIDE US IS NOT A NODE TO GO BACK FOR (2026-11-21). Measured live 2026-11-20 22:47:30
-- (Sash, Forever 1.29.7, grid router): a prefetched window that could not be spliced was taken whole,
-- and its node 1 lay 1.4-1.7 yd beside the running character, 70 deg off its facing, with node 2 only
-- 0.88 yd past it -- so node 1's humanised arrival circle was 0.44 yd (half the spacing). Node 1 is
-- neither behind (its leg points on, away from us) nor stood on (over SWAP_STAND_YD), so the index
-- stayed 1; waypoint 1 has no walked-past rescue (no incoming leg), and Steering circled it with forward
-- toggling for 119 s until the leg timed out (tools/test_steering_window_rejoin.lua replays it).
-- So, given `facing`, three more kinds of leading node are walked past at the swap:
--   * one inside cfg.ARRIVE (the plain mid-route arrival circle: an un-humanised walk would already
--     have ticked it off) that is not straight ahead (over SWAP_NEAR_TURN off the facing);
--   * one inside SWAP_SHARP_YD that needs a turn over SWAP_SHARP_TURN when the node after it needs less;
--   * with `turnR` (the running turning radius, speed / turn rate; the caller passes it only while
--     running) one INSIDE a turning circle: d < 2 R sin(turn). A running character cannot steer onto
--     it; it can only orbit it. At 7 yd/s and the 150 deg/s route rate R is 2.7 yd, so nothing past
--     5.3 yd is ever skipped this way.
-- A door / narrow / offmesh / water-exit node is never skipped by these: those are walked dot to dot.
-- Without `facing` (or unreadable) only the two original rules apply, exactly as before.
do
    local SWAP_SKIP_MAX = 8
    local SWAP_STAND_YD = 1.0
    local SWAP_NEAR_TURN = math.rad(45)
    local SWAP_SHARP_YD, SWAP_SHARP_TURN = 3.0, math.rad(100)
    function Steering._skipBehind(pts, idx, px, py, facing, turnR)
        if type(pts) ~= "table" or type(idx) ~= "number" or not (px and py) then return idx end
        local k = idx
        local limit = math.min(#pts - 1, idx + SWAP_SKIP_MAX)
        local function turnTo(p) return abs(angleDelta(facing, atan2(p.y - py, p.x - px))) end
        while k < limit do
            local a, b = pts[k], pts[k + 1]
            if not (a and b and a.x and b.x) then break end
            local behind = (a.x - px) * (b.x - a.x) + (a.y - py) * (b.y - a.y) < 0
            local d = dist2D(px, py, a.x, a.y)
            local onTop = d < SWAP_STAND_YD
            local beside = false
            if not (behind or onTop) and type(facing) == "number"
               and not (a.offmesh or a.door or a.narrow or a.waterExit) then
                local ta = turnTo(a)
                beside = (d < cfg.ARRIVE and ta > SWAP_NEAR_TURN)
                    or (d < SWAP_SHARP_YD and ta > SWAP_SHARP_TURN and turnTo(b) < ta)
                    or (type(turnR) == "number" and turnR > 0 and d < 2 * turnR * math.sin(ta))
            end
            if not (behind or onTop or beside) then break end
            k = k + 1
        end
        return k
    end
end

-- === KEY STATE ===========================================================
--
-- The ONLY function that may touch _held. Issues a call only on a transition,
-- so holding forward for ten seconds is one call, not three hundred.
local KEYS = {
    forward   = { "MoveForwardStart",  "MoveForwardStop"  },
    back      = { "MoveBackwardStart", "MoveBackwardStop" },
    left      = { "StrafeLeftStart",   "StrafeLeftStop"   },
    right     = { "StrafeRightStart",  "StrafeRightStop"  },
    turnLeft  = { "TurnLeftStart",     "TurnLeftStop"     },
    turnRight = { "TurnRightStart",    "TurnRightStop"    },
}

-- === STUCK RECOVERY ======================================================
--
-- Ladder, in order. Returns false only when it is out of ideas, at which point
-- the caller fails the Follow.
--
--   1  forward + JUMP           -- clears a lip, a step, a root, a doorframe
--   2  forward + JUMP again
--   3  JIGGLE                   -- strafe left/right, alternating
--   4  JIGGLE
--   5+ give up
--
-- WHY JUMP FIRST. The overwhelmingly common ground snag is vertical -- a kerb,
-- a stair nose, a tree root, a doorway lip -- and a jump clears it while still
-- travelling in the right direction, so it costs nothing when it works. A
-- jiggle abandons forward progress to shuffle sideways, so it is the wrong
-- first move even though it resolves the cases a jump cannot.
--
-- WHERE THIS COMES FROM. V1's ladder (AA/engine/systems/navigation.lua:1558)
-- was jump, jump, jump, then back-up-and-replan, then give up -- no jiggle at
-- all. The engine's is the opposite: no jump, straight to a strafe shimmy
-- (bg/bg-bot.lua JiggleMovement, at stuckFor() >= 2). This takes the front of
-- V1's and the back of the engine's, which is the owner's ruling and also the union
-- of what each one is good at.
--
-- The jiggle itself is the engine's, including the randomised flip interval
-- (math.random() * 0.4 + 0.2) -- which doubles as anti-pattern noise, since a
-- fixed strafe cadence is a signature.
local STUCK_JUMPS   = 2
local STUCK_JIGGLES = 2

-- RANDOMISED LADDER (2026-11-17). The old ladder was 2 jumps then 2 jiggles, every
-- time. Each ladder now draws its own counts and a first pause; STUCK_JUMPS and
-- STUCK_JIGGLES stay as the fallback shape. Worst case is still bounded:
-- STUCK_JUMPS_MAX + STUCK_JIGGLES_MAX rungs, then the hard-stuck give-up.
local STUCK_PAUSE_MIN_S, STUCK_PAUSE_MAX_S = 1.0, 2.0   -- rung 1: wait before acting
local STUCK_JUMPS_MIN,   STUCK_JUMPS_MAX   = 1, 3
local STUCK_JIGGLES_MIN, STUCK_JIGGLES_MAX = 1, 3
local STUCK_BACKOFF_FIRST_P = 0.5   -- chance the back-off + replan precedes the jumps
local STUCK_QUIET_YD        = 40    -- another player this close: wait/replan, do not hop
local STUCK_QUIET_PAUSES    = 2     -- extra waits allowed while someone watches
local STUCK_JUMP_DELAY_MAX_S = 0.35 -- random lag before a ladder jump

-- Water gets its own escape, ahead of the ladder and not counted by it.
-- Owner, 2026-08-06: "if we get stuck in water, we should be spamming jump
-- till we are out of water."
local WATER_ESCAPE_MAX_SECS = 20   -- give up and let the normal ladder try
local WATER_ESCAPE_LOG_EVERY = 3   -- seconds between log lines while escaping

-- Ray-ring first, blind ladder second.
--
-- The scan turns the ladder from "try things in a fixed order" into "look at
-- what is actually in the way". Two rays per bearing classify the obstacle --
-- a STEP blocks ankle height only and is jumpable, a WALL blocks chest height
-- too and never will be -- so jump-vs-strafe is decided by evidence, and the
-- strafe direction is the open bearing nearest where we were already heading
-- rather than a coin flip. See aa/systems/lidar.lua for why this is safe here
-- when V1 correctly removed the same probe from its steering loop.
-- How long a shoulder sidestep strafes (see the open branch below, 2026-10-01).
local SIDESTEP_S = 0.6

-- === BLOCKED SPOTS (2026-10-02) ==========================================
--
-- Owner, after the quest bot ran into the Lion's Pride Inn 126 times in five
-- minutes: "we need to somehow make an advanced stuck detection that reports
-- back to the nav server ... we have pathed to this XYZ before and have been
-- blocked ... then we blacklist that XYZ itself." And what it comes down to:
-- "can we go over it? can we go around it?"
--
-- aa/systems/blocked.lua DECIDES and remembers; aa/systems/nav.lua asks the
-- server; this is only the wiring. Design:
-- docs/superpowers/specs/2026-10-02-blocked-spot-detection-design.md.
--
-- The measured jump height: the tallest obstacle top a running jump clears. nil
-- = not measured on this flavour, and AA.Blocked then allows exactly what was
-- jumped before, so nothing gets worse until it is.
Steering.JUMP_TOP_MAX = nil

-- How many times a CONFIRMED block may send us for a new route to the same
-- destination before the move fails honestly (owner: "re-route once, twice at
-- most, then be honest"). FILE-LOCAL and keyed by the destination for the
-- reason cfg.BLOCK_COOLDOWN_S gives: callers re-issue Follow on every failure,
-- and a budget on `self` would be reset by that. Its own TTL, because
-- cfg.UNREACHABLE_S (6 s) is shorter than one re-route takes.
local BLOCKED_REROUTES = 2
local BLOCKED_BUDGET_S = 120
local blockedReroutes = {}          -- destKey -> { n, at }

-- === THE SAME WALL, ON ROUTE AFTER ROUTE (2026-11-06, issues 6 and 13) ====
-- "The server already routes round it" (Blocked.Confirm: route_fault) trusts the
-- NEXT route to be a different one. Live (Northshire, then Algaz Station) the
-- next route was the same corridor, the character walked it into the same wall
-- again, and the verdict stayed route_fault for ever: nothing counted it, so no
-- re-route budget ran out and nothing but the 120 s leg timeout ended the loop.
-- After ROUTE_FAULT_STRIKES separate approaches (each a fresh corridor) hit the
-- same wall the route is not "the fault" any more, it is the thing being
-- repeated: that spot gets a session-only avoid circle, so the next corridor
-- genuinely bends round it, and each further approach spends the SAME re-route
-- budget a confirmed block does (BLOCKED_REROUTES), after which the move fails
-- honestly ("blocked: ...") and the caller strikes the destination. Nothing is
-- reported to the server and nothing is saved: it is a session's own memory.
local ROUTE_FAULT_STRIKES = 3
-- 2 yd, NOT 5 (2026-11-21, Deathknell church, measured live): a doorway is 2-3 yd wide, and two
-- 5 yd circles on the jamb of the church door covered the whole doorway -- the nav server could
-- not bend round them, every replan came back the same, and the hand-in inside failed for 11
-- minutes. 2 yd still bends the next corridor off the jamb and leaves the doorway open.
local ROUTE_FAULT_R = 2

-- A "LOW" STALL ON STEEP PLANNED GROUND IS A STEEP STALL TOO (Redridge, 2026-11-29,
-- measured): the track north out of Lakeshire is planned at 43 deg; the ladder
-- read the rising face as a low obstacle ("blocked: low at (-9260, -2018, 77)"),
-- the spot was on our own polygon so it could not be avoided by polygon, and the
-- steep-climb retry (nav.lua STEEP-CLIMB RETRY) never armed because only the
-- not-closing check fed it. Asked with max_climb 39 the server takes the eastern
-- approach from the inn; with 30, from beside the spot too. So a low/wall stall
-- whose waypoints just ahead climb STEEP_LOW_SLOPE or more counts as two steep
-- stalls (as a STEEP_SURE face does): the next plan asks 39, the next 30.
-- (On the Steering table, not locals: this file's main chunk is at Lua's 200-local cap.)
Steering.STEEP_LOW_SLOPE = 38
Steering.STEEP_LOW_LOOK = 3         -- waypoints from the current one to read

function Steering:_steepAhead()
    local pts, i = self._points, tonumber(self._index)
    if type(pts) ~= "table" or not i then return nil end
    local best
    for k = math.max(1, i - 1), math.min(#pts, i + Steering.STEEP_LOW_LOOK) do
        local sl = type(pts[k]) == "table" and tonumber(pts[k].slope) or nil
        if sl and sl > 0 and (not best or sl > best) then best = sl end
    end
    return best
end

-- A stall: look at what is ahead, classify it, and -- if it is world geometry
-- -- note it and ask the server its questions. Safe to call from every place
-- that notices a stall: AA.Blocked counts one strike per stall EPISODE.
function Steering:_noteBlocked(px, py, bearing)
    if transportHold() then return end
    local B, L = AA.Blocked, AA.Lidar
    self._blk = nil
    if not (B and L and L.Ladder and bearing) then return end
    local _, _, pz = playerPos()
    if not pz then return end
    local ladder, lB, rB
    pcall(function()
        ladder = L:Ladder(px, py, pz, bearing)
        if L.Shoulders then lB, rB = L:Shoulders(px, py, pz, bearing) end
    end)
    local class, top = B.Classify(ladder, lB, rB)
    self._blk = { class = class, top = top }
    if not class then return end
    -- Nothing the rays can see, yet we are not moving: a game object the
    -- navmesh never had (the Orgrimmar posts). See Steering:_noteObject.
    if class == "clear" and self:_noteObject(px, py, pz, bearing) then return end
    local map
    pcall(function() map = AA.Nav and AA.Nav.ResolveMapId and AA.Nav:ResolveMapId() end)
    local dest = self._goal or (self._points and self._points[#self._points]) or {}
    local entry = B:Note({ map = map, sx = px, sy = py, sz = pz,
        hx = ladder and ladder.hx, hy = ladder and ladder.hy, hz = ladder and ladder.hz,
        class = class, top = top, destX = dest.x, destY = dest.y,
        approach = self._approach, now = GetTime() })
    self._blk.entry = entry
    if not entry then return end
    if entry._loggedAt ~= entry.episode then
        entry._loggedAt = entry.episode
        AA.Log:Debug("Steering", "stalled at (%.0f, %.0f): %s ahead at (%.0f, %.0f), strike %d.",
            px, py, tostring(class), entry.hx, entry.hy, entry.strikes)
        if (class == "low" or class == "wall") and dest.x and AA.Nav and AA.Nav.NoteSteepStall then
            local sl = self:_steepAhead()
            if sl and sl >= Steering.STEEP_LOW_SLOPE then
                pcall(AA.Nav.NoteSteepStall, AA.Nav, dest, px, py)
                pcall(AA.Nav.NoteSteepStall, AA.Nav, dest, px, py)
                AA.Log:Debug("Steering", "that %s stall is on ground planned at %.0f deg: counted as a steep "
                    .. "climb, the next plan asks a lower max_climb.", tostring(class), sl)
            end
        end
    end

    -- The answers come back on a LATER frame. By then this Follow may be over
    -- and another one under way, so the verdict is told which Follow asked.
    local seq = self._followSeq
    local function judge() Steering:_judgeBlocked(entry, map, seq) end

    -- ASKED ONCE PER STALL, not once per look: this function runs every time
    -- the blocked-line check fires, which can be several times a second, and
    -- each ProbeRoute opens a real session on the server.
    local Nav = AA.Nav
    if Nav and map and entry._askedAt ~= entry.episode then
        entry._askedAt = entry.episode
        -- The poly ids are wanted even for a spot already confirmed: one that
        -- was confirmed before /snap answered could otherwise never be avoided
        -- or reported.
        if Nav.PolyAt then
            if not entry.polyId then
                Nav:PolyAt(map, entry.hx, entry.hy, entry.hz or pz, function(id)
                    if id then entry.polyId = id; judge() end
                end)
            end
            if not entry.standPoly then
                Nav:PolyAt(map, px, py, pz, function(id)
                    if id then entry.standPoly = id; judge() end
                end)
            end
        end
        if not entry.confirmed and Nav.ProbeRoute then
            -- The 3 yd question: from where we stand to 1.5 yd BEYOND the obstacle.
            local bx = entry.hx + math.cos(bearing) * 1.5
            local by = entry.hy + math.sin(bearing) * 1.5
            Nav:ProbeRoute(map, px, py, pz, bx, by, entry.hz or pz, function(answer)
                if answer then entry.probe = answer end
                judge()
            end)
        end
    end
    -- A spot already proven needs no answer to act on.
    if entry.confirmed then judge() end
end

-- === PINNED ON SOMETHING THE RAYS CANNOT SEE (2026-10-14) ================
--
-- Owner, Orgrimmar: "bot keeps getting stuck on objects", with a screenshot of
-- the character pinned on a wooden post the route ran past. Measured: the post
-- is a server-spawned game object (id 659008, no name, 0.7 yd from where the
-- owner stood against it); the navmesh does not have it, and the stall at 21:03
-- logged "path ahead reads open" -- TraceLine at 0x111 does not hit it.
--
-- A stall the rays call clear, with a game object within OBJ_NEAR_YD and in
-- front of us (or so close that "in front" does not matter), is blamed on that
-- object: AA.Blocked keeps a circle round it that every later route request
-- carries (nav.lua), and this Follow turns away from it and asks for a new
-- corridor -- which now has the circle. Once per stall: a second look at the
-- same object inside the same Follow only widens the circle.
--
-- True when an object was blamed.
local OBJ_NEAR_YD = 2.5        -- centre within this of us
local OBJ_ANY_DIR_YD = 1.2     -- this close, its bearing does not matter
local OBJ_AHEAD_RAD = math.rad(75)
-- A rim the rays DID see (a low step two jumps could not clear): the object
-- that owns it is looked for round the HIT POINT, out to this far -- a fire
-- pit's centre is several yards beyond its stones. Owner, 2026-10-14, on a
-- Mighty Blaze: "fix the fire so it goes round it"; measured that evening, the
-- character pinned 1.8 yd short of the rim with the fire's centre 6.75 yd off.
local OBJ_HIT_NEAR_YD = 8.0

-- `hit` (optional) is { x, y }: where the rays met the obstacle. With it, the
-- object is the one nearest the hit point within OBJ_HIT_NEAR_YD, and its circle
-- is sized from its centre to that point; without it, the one nearest US within
-- OBJ_NEAR_YD (the post the rays cannot see), sized from where we stand.
function Steering:_noteObject(px, py, pz, bearing, hit)
    if transportHold() then return false end
    local B, OM = AA.Blocked, AA.ObjectManager
    if not (B and B.NoteObject and OM and OM.List) then return false end
    local best, bestD
    -- "objects" is the engine bucket key. This read "gameobjects" -- the AA
    -- name, which OM:List does not translate -- and so was ALWAYS EMPTY
    -- (measured 2026-10-20: gameobjects=0 objects=192): no object was ever
    -- blamed, and every stall on one jumped until the ladder ran out.
    local okL, list = pcall(function() return OM:List("objects") end)
    if not okL or type(list) ~= "table" then return false end
    -- Footprints by position, where AA.Obstacles knows them: an object's own
    -- size decides how close counts as "this one", not a fixed 2.5 yd.
    local fp = {}
    local O = AA.Obstacles
    if O and O.Scan then
        local okS, l = pcall(O.Scan, O)
        if okS and type(l) == "table" then
            for i = 1, #l do fp[string.format("%.1f:%.1f", l[i].x, l[i].y)] = l[i] end
        end
    end
    local cx, cy, near = px, py, OBJ_NEAR_YD
    local fromHit = false
    if type(hit) == "table" and type(hit.x) == "number" and type(hit.y) == "number" then
        cx, cy, near, fromHit = hit.x, hit.y, OBJ_HIT_NEAR_YD, true
    end
    for _, ob in pairs(list) do
        local okP, x, y, z = pcall(function() return ob.position() end)
        if okP and type(x) == "number" and type(y) == "number" then
            local d = dist2D(cx, cy, x, y)
            local f = fp[string.format("%.1f:%.1f", x, y)]
            -- An object AA.Obstacles calls flat, overhead or not solid (a
            -- door, a trap, a portal) is not what stopped us.
            local solid = (f ~= nil) or not (O and O.Scan)
            local reach = near
            if f and not fromHit then reach = math.max(near, f.r + 1.0) end
            if solid and d <= reach and (not bestD or d < bestD) then
                -- From a HIT POINT the direction test does not apply: the hit is
                -- already in front of us, and the object that owns it can stand
                -- to either side of our heading. Measured live 2026-10-14: the
                -- Mighty Blaze was 78 deg off the heading, refused at 75, and
                -- every replan came back through the fire.
                local ahead = fromHit or d <= OBJ_ANY_DIR_YD or (f and d <= f.r)
                if not ahead and bearing then
                    local off = math.abs(((math.atan2(y - py, x - px) - bearing) + math.pi) % TWO_PI - math.pi)
                    ahead = off <= OBJ_AHEAD_RAD
                end
                if ahead then
                    local okI, id = pcall(function() return ob.id end)
                    best = { x = x, y = y, z = z, id = okI and id or nil, name = f and f.name, fr = f and f.r, ob = ob }
                    bestD = d
                end
            end
        end
    end
    if not best then return false end
    local map
    pcall(function() map = AA.Nav and AA.Nav.ResolveMapId and AA.Nav:ResolveMapId() end)
    local o, new = B:NoteObject({ map = map, x = best.x, y = best.y, z = best.z,
        px = cx, py = cy, id = best.id, name = best.name })
    if not o then return false end
    -- Every object of this NAME is at least this big from now on (68 Mighty
    -- Blazes in Orgrimmar learn from one stall).
    if O and O.LearnSize and best.name and o.r and (not best.fr or o.r > best.fr) then
        pcall(O.LearnSize, O, best.name, o.r)
    end
    if self._blk then self._blk.class = "object" end
    if self._objNotedSeq == self._followSeq and self._objNoted == o then return true end
    -- Report it to the learned-objects queue: one report per object per stuck
    -- episode (the check above). Never allowed to change what we return.
    pcall(function()
        local R = AA.NavObjectReport
        if not (R and R.Queue) then return end
        -- UNMEASURED on gameobjects (client not running 2026-10-27): probe with
        -- live-client-probing before trusting h/yaw/type. Any failure is nil.
        local yaw, h, gtype
        pcall(function()
            local ptr = best.ob and (rawget(best.ob, "truePointer") or rawget(best.ob, "pointer"))
            if not ptr then return end
            local U = AA.UnwrapNum
            local function num(v)
                if U then v = U(v) end
                v = tonumber(v)
                if v and v == v and v > -math.huge and v < math.huge then return v end
            end
            local fr = native("ObjectRotation") or native("ObjectFacing")
            if type(fr) == "function" then
                local okY, v = pcall(fr, ptr)
                if okY then yaw = num(v) end
            end
            local objHeight = native("ObjectHeight")
            if objHeight then
                local okH, v = pcall(objHeight, ptr)
                if okH then h = num(v) end
            end
            local okT, d = pcall(function() return best.ob.gameObjectType end)
            if okT then gtype = num(d) end
        end)
        if h and h <= 0 then h = nil end
        R:Queue({ map = map, entry = best.id, name = best.name,
            x = best.x, y = best.y, z = best.z, yaw = yaw, h = h, r = o.r, type = gtype,
            px = px, py = py, pz = pz, reason = fromHit and "hit" or "near",
            episode = self._followSeq })
    end)
    self._objNotedSeq, self._objNoted = self._followSeq, o
    AA.Log:Warn("Steering", "stuck on an object the navmesh does not have (%s, id %s at %.1f, %.1f, "
        .. "%.1f yd from us). Routes keep %.1f yd from it from now on%s.",
        tostring(best.name or "no name"), tostring(best.id), best.x, best.y, bestD, o.r,
        new and "" or " (seen before)")
    if self._active and not self._recover and not self._replanning then
        self:_beginRecovery(math.atan2(py - best.y, px - best.x), "object in the way")
    end
    return true
end

-- === STUCK ON NOTHING ANYONE CAN SEE (2026-10-20) ========================
--
-- "path ahead reads open" with no game object near enough to blame: the rays
-- see nothing, the object manager holds nothing, and we are still not moving.
-- Something is there -- an object the client never listed, a lip the mesh
-- smoothed over. Its spot (a step ahead of us) becomes a small learned blocker
-- circle that every later route request carries, for this session only (it may
-- have been a body), and we turn away from it and replan.
local SPOT_AHEAD_YD = 1.2

function Steering:_noteSpot(px, py, pz, bearing)
    if transportHold() then return false end
    local B = AA.Blocked
    if not (B and B.NoteObject and bearing) then return false end
    local map
    pcall(function() map = AA.Nav and AA.Nav.ResolveMapId and AA.Nav:ResolveMapId() end)
    local sx, sy = px + math.cos(bearing) * SPOT_AHEAD_YD, py + math.sin(bearing) * SPOT_AHEAD_YD
    local o, new = B:NoteObject({ map = map, x = sx, y = sy, z = pz, px = px, py = py,
        id = "spot", spot = true })
    if not o then return false end
    if self._spotNotedSeq ~= self._followSeq or self._spotNoted ~= o then
        self._spotNotedSeq, self._spotNoted = self._followSeq, o
        AA.Log:Warn("Steering", "stuck at (%.0f, %.0f) on something neither the rays nor the object "
            .. "list can see. Routes keep %.1f yd from (%.1f, %.1f) this session%s.",
            px, py, o.r, sx, sy, new and "" or " (seen before)")
    end
    if self._active and not self._recover and not self._replanning then
        -- Away from it, a quarter turn to the side the route bends to.
        self:_beginRecovery(bearing + math.pi * 0.6, "unseen blocker")
    end
    return true
end

-- === A STALL THAT WAS NOT SOLVED LEAVES A MARK (2026-10-31) ==============
--
-- Owner, a tester's island run: "water -> land stuck again, rock was sticking
-- high out the water", and "re-route, avoid that area again, blacklist with a
-- radius". A rock in the sea is world geometry, so it is no object to blame, and
-- AA.Blocked's poly list needs two stalls and a poly we are not standing on. One
-- circle instead, from the first failure: AA.Obstacles sends learned circles on
-- every route (even from inside one) and the server bends round them, so the
-- next route already keeps off, and the mark is saved for the next run.
-- Never in an arena: a gate that has not opened is not a blocker.
local STUCK_SPOT_R = 6
local STUCK_SPOT_AHEAD_YD = 3

-- -> the circle, or nil when nothing was marked.
function Steering:_noteStuckSpot(px, py, pz, bearing, name)
    if transportHold() then return nil end
    local B, AN = AA.Blocked, AA.ArenaNav
    if not (B and B.NoteObject and bearing and pz) then return nil end
    if AN and AN.IsAvailable and AN:IsAvailable() then return nil end
    local map
    pcall(function() map = AA.Nav and AA.Nav.ResolveMapId and AA.Nav:ResolveMapId() end)
    local sx = px + math.cos(bearing) * STUCK_SPOT_AHEAD_YD
    local sy = py + math.sin(bearing) * STUCK_SPOT_AHEAD_YD
    local o = B:NoteObject({ map = map, x = sx, y = sy, z = pz, px = px, py = py,
        id = "spot", spot = true, name = name, r = STUCK_SPOT_R })
    if o then
        AA.Log:Warn("Steering", "%s at (%.0f, %.0f). Routes keep %.1f yd from (%.1f, %.1f) from now on.",
            tostring(name), px, py, o.r, sx, sy)
        local SU = AA.StuckUpload
        if SU and SU.Capture then
            pcall(SU.Capture, SU, name, { px = px, py = py, pz = pz, steer = self, circle = o })
        end
    end
    return o
end

-- The verdict. Called whenever an answer arrives, so everything in it is
-- written to happen once per stall however many times it runs. `seq` is the
-- Follow that noticed the stall: REMEMBERING and REPORTING are about the world
-- and happen regardless, but stopping and re-routing is only ever done to that
-- same Follow.
function Steering:_judgeBlocked(entry, map, seq)
    local B = AA.Blocked
    if not (B and entry) then return end
    local verdict = B.Confirm(entry, GetTime())
    if verdict == "route_fault" then
        if entry._faultAt ~= entry.episode then
            entry._faultAt = entry.episode
            AA.Log:Debug("Steering", "%s: the server already routes round it, so the route was "
                .. "the fault, not the spot. Nothing blacklisted.", B.Describe(entry))
        end
        if (entry.strikes or 0) >= ROUTE_FAULT_STRIKES then
            self:_routeFaultRepeat(entry, map, seq)
        end
        return
    end
    if verdict ~= "confirmed" then return end

    -- TELL THE SERVER. Only a spot it can avoid without taking the ground from
    -- under us (Blocked.Avoidable); once per POLY, because several 2 yd buckets
    -- along one wall share a poly and each reporting it would let one character
    -- reach the shared threshold alone; and marked reported only when the
    -- server actually answered, so a lost request is tried again next stall.
    if not entry.reported and not entry._reporting and B.Avoidable(entry)
       and AA.Nav and AA.Nav.ReportBlocked then
        if B:PolyReported(entry.polyId) then
            entry.reported = true
            B:Save()
        elseif entry._reportedAt ~= entry.episode then
            entry._reportedAt = entry.episode
            entry._reporting = true
            AA.Nav:ReportBlocked(map, entry.polyId, { x = entry.hx, y = entry.hy, z = entry.hz or 0 },
                entry.class, function(strikes, shared)
                    entry._reporting = nil
                    if not strikes then return end
                    entry.reported = true
                    B:Save()
                    AA.Log:Debug("Steering", "reported to the nav server: strike %d%s.", strikes,
                        shared and ", now avoided for everyone" or "")
                end)
        end
    end

    if entry._actedAt == entry.episode then return end

    -- Not the Follow that stalled (it ended, or another took its place while
    -- the answer was in the air): the spot is remembered, nothing is steered.
    if seq ~= self._followSeq or not self._active then
        entry._actedAt = entry.episode
        B:Save()
        AA.Log:Warn("Steering", "%s confirmed (stalled here %d times; the server says it is walkable).",
            B.Describe(entry), entry.strikes)
        return
    end
    -- A turn or a replan is already under way. Do not cut across it; the next
    -- look at this spot comes straight back here.
    if self._recover or self._replanning then return end

    entry._actedAt = entry.episode
    B:Save()
    AA.Log:Warn("Steering", "%s confirmed (stalled here %d times; the server says it is walkable)%s.",
        B.Describe(entry), entry.strikes,
        (entry.polyId and entry.standPoly and not B.Avoidable(entry))
            and " -- same nav polygon as where we stand, so it cannot be avoided by polygon" or "")

    -- ...BUT A POSITION CIRCLE CAN SAY "THIS SPOT" (#70, Valley of Strength): the learned
    -- circles go out on every route (AA.Obstacles), as _routeFaultRepeat already uses. Without
    -- one the replan returned the same corridor and stalled here again, strike 17 to 20.
    -- Forever only; not in an arena (its own grid router).
    local AN = AA.ArenaNav
    if not B.Avoidable(entry) and B.NoteObject and AA.Flavour and AA.Flavour.IsClassic
       and AA.Flavour:IsClassic() == true
       and type(entry.hx) == "number" and type(entry.hy) == "number"
       and type(entry.sx) == "number" and type(entry.sy) == "number"
       and not (AN and AN.IsAvailable and AN:IsAvailable()) then
        pcall(function()
            B:NoteObject({ map = map, x = entry.hx, y = entry.hy, z = entry.hz or entry.sz or 0,
                px = entry.sx, py = entry.sy, id = "spot", spot = true, name = "low", r = ROUTE_FAULT_R })
        end)
    end
    self:_spendReroute(entry, "blocked spot confirmed")
end

-- AROUND, BY ANOTHER ROUTE -- but only BLOCKED_REROUTES times per destination.
-- A chase has no destination to re-route to; leave it alone. Past the budget
-- the destination is marked unreachable and the move fails honestly.
function Steering:_spendReroute(entry, why)
    local B = AA.Blocked
    local dest = self._goal or (self._points and self._points[#self._points])
    if not (dest and dest.x) then return end
    local k = destKey(dest.x, dest.y)
    local now = GetTime()
    for dk, r in pairs(blockedReroutes) do
        if (now - r.at) > BLOCKED_BUDGET_S then blockedReroutes[dk] = nil end
    end
    local rec = blockedReroutes[k] or { n = 0, at = now }
    rec.n, rec.at = rec.n + 1, now
    blockedReroutes[k] = rec
    self._blockedWhy = B.Describe(entry)
    if rec.n > BLOCKED_REROUTES then
        self:_markUnreachable(dest.x, dest.y, dest.z, self._blockedWhy)
        return self:_finish(false, self._blockedWhy)
    end
    self:_beginRecovery(playerFacing() or 0, why)
end

-- The "route_fault" wall that keeps coming back (see ROUTE_FAULT_STRIKES). Once
-- per stall episode, and only for the Follow that stalled.
function Steering:_routeFaultRepeat(entry, map, seq)
    local B = AA.Blocked
    if not B or entry._actedAt == entry.episode then return end
    if seq ~= self._followSeq or not self._active then return end
    if self._recover or self._replanning or transportHold() then return end
    entry._actedAt = entry.episode
    local AN = AA.ArenaNav
    local circled = false
    if B.NoteObject and type(entry.hx) == "number" and type(entry.hy) == "number"
       and type(entry.sx) == "number" and type(entry.sy) == "number"
       and not (AN and AN.IsAvailable and AN:IsAvailable()) then
        local o = B:NoteObject({ map = map, x = entry.hx, y = entry.hy, z = entry.hz or entry.sz or 0,
            px = entry.sx, py = entry.sy, id = "spot", spot = true, name = "wall", r = ROUTE_FAULT_R })
        circled = o ~= nil
    end
    AA.Log:Warn("Steering", "%s: %d routes in a row walked into it although the server says it routes "
        .. "round it. %s", B.Describe(entry), entry.strikes or 0,
        circled and ("Routes keep " .. ROUTE_FAULT_R .. " yd off it for this session.")
                 or "No avoid circle could be placed.")
    self:_spendReroute(entry, "wall hit again on a fresh route")
end

-- We are moving again. If the last stall was a low obstacle we JUMPED, and we
-- are now beyond it, the "over" worked: record the pass, which takes the strike
-- back -- a spot we can jump is not a blocked spot. Merely moving (a jiggle, a
-- sidestep) is not getting past it, and proves nothing either way.
function Steering:_blockedProgress(px, py)
    local blk = self._blk
    if not blk then return end
    local e = blk.entry
    if e and blk.jumped and AA.Blocked then
        if dist2D(px, py, e.sx, e.sy) <= dist2D(e.hx, e.hy, e.sx, e.sy) + 0.5 then return end
        AA.Blocked:Passed(e)
        AA.Log:Debug("Steering", "jumped the obstacle at (%.0f, %.0f), pass recorded.", e.hx, e.hy)
    end
    self._blk = nil
end

-- A ladder jump a random beat after the rung fires, not on the tick it was decided.
local function ladderJumpLater()
    if Steering.StuckDeterministic or not (C_Timer and C_Timer.After) then return ladderJump() end
    local d = math.random() * STUCK_JUMP_DELAY_MAX_S
    if d < 0.03 then return ladderJump() end
    C_Timer.After(d, function()
        if Steering._active then ladderJump() end
    end)
end

-- Is any other player within `range` yards? true / false, or nil when the object
-- list or a position cannot be read (a nil is a question, not "nobody").
function Steering:_playersWithin(px, py, range)
    local list = AA.ObjectManager and AA.ObjectManager.players
    local pos = native("ObjectPosition")
    if type(list) ~= "table" or type(pos) ~= "function" then return nil end
    local unreadable = false
    for _, e in ipairs(list) do
        local ptr = (type(e) == "table") and (e.pointer or e.object) or e
        local ok, x, y = pcall(pos, ptr)
        if ok and type(x) == "number" and type(y) == "number" then
            if dist2D(px, py, x, y) <= range then return true end
        else
            unreadable = true
        end
    end
    if unreadable then return nil end
    return false
end

-- Keys up for `secs`, held up by the tick (_stuckPauseTick). Not an attempt.
function Steering:_beginStuckPause(secs, px, py, why)
    self._stuckPauseUntil = (GetTime and GetTime() or 0) + secs
    self:_reconcile({})
    AA.Log:Debug("Steering", "stuck at (%.0f, %.0f): waiting %.1fs (%s)", px, py, secs, why or "")
end

-- Per tick: hold the keys up until the pause ends, then give the stall clock a
-- fresh window. Always ends (a clock that runs backwards also ends it).
function Steering:_stuckPauseTick(now)
    local untilAt = self._stuckPauseUntil
    if not untilAt then return false end
    if now < untilAt and (untilAt - now) <= STUCK_PAUSE_MAX_S + 0.5 then
        self:_reconcile({})
        return true
    end
    self._stuckPauseUntil = nil
    self._lastMoveAt, self._lastPos = now, nil
    return false
end

function Steering:_recoverStuck(px, py, wantBearing)
    if transportHold() then return false end
    -- === WATER FIRST, AND IT DOES NOT SPEND THE LADDER ===================
    --
    -- Owner, 2026-08-06: "if we get stuck in water, we should be spamming jump
    -- till we are out of water."
    --
    -- The ladder below is built for terrain: two jumps, two jiggles, then HARD
    -- STUCK. Swimming out of a lake takes many more presses than that, so
    -- running water through the ladder burns the whole budget in four ticks and
    -- declares the bot unrecoverable while it is simply still in the water.
    -- MEASURED, owner watching: gathered a Mana Lily sitting at z=-5, and was
    -- then floating at z=-1 with "STUCK (attempt 1)" and nothing happening.
    --
    -- So this runs BEFORE the counter is touched and returns without
    -- incrementing it -- jumping in water is not a failed recovery attempt, it
    -- IS the recovery, and it needs to keep going until the water is behind us.
    -- Bounded all the same: after WATER_ESCAPE_MAX_SECS the normal ladder gets
    -- its turn, because "spam forever" and "never give up" are the same bug.
    --
    -- AA.Water (aa/systems/water.lua, 2026-10-15) runs this rung when loaded:
    -- surface, jump AND RELEASE at the edge, move along the edge, swim to a
    -- shore. The branch below is the fallback without it -- and it never let
    -- go of ascend, which is why the owner's dock could not be climbed.
    if AA.Water and AA.Water.Escape and AA.IsSwimming and AA.IsSwimming() then
        local _, _, wz = playerPos()
        local okW, handled = pcall(AA.Water.Escape, AA.Water, self, px, py, wz)
        if okW and handled then return true end
        if not okW then AA.Log:Debug("Steering", "water escape failed: %s", tostring(handled)) end
        -- false: the water rung is spent (or broke) -- the ladder below.
    elseif AA.IsSwimming and AA.IsSwimming() then
        local now = GetTime()
        self._waterEscapeSince = self._waterEscapeSince or now
        local escapingFor = now - self._waterEscapeSince
        if escapingFor < WATER_ESCAPE_MAX_SECS then
            if not self._waterEscapeLoggedAt
               or (now - self._waterEscapeLoggedAt) >= WATER_ESCAPE_LOG_EVERY then
                self._waterEscapeLoggedAt = now
                AA.Log:Debug("Steering",
                    "in water at (%.0f, %.0f), jumping to get out (%.0fs).",
                    px, py, escapingFor)
            end
            self:_reconcile({ forward = true })
            press("JumpOrAscendStart")
            return true
        end
        -- Budget spent. Fall through: whatever is holding us is not the water.
    else
        self._waterEscapeSince = nil
        self._waterEscapeLoggedAt = nil
    end

    self._stuckAttempts = (self._stuckAttempts or 0) + 1
    local raw = self._stuckAttempts
    if raw == 1 then
        self._stuckPos = { x = px, y = py }
        -- A fresh ladder draws its own shape (RANDOMISED LADDER, 2026-11-17): how
        -- long the first pause is, how many jumps and jiggles it will spend, and
        -- whether the back-off + replan comes before them. Fixed counts were a
        -- signature. Bounded: at most STUCK_JUMPS_MAX + STUCK_JIGGLES_MAX rungs.
        -- Steering.StuckDeterministic = true (offline tests only) restores the old
        -- fixed ladder: no first wait, STUCK_JUMPS / STUCK_JIGGLES, no quiet rung.
        self._lp = Steering.StuckDeterministic and { pause = 0, jumps = STUCK_JUMPS,
            jiggles = STUCK_JIGGLES, quietPauses = 0, fixed = true } or {
            pause   = STUCK_PAUSE_MIN_S + math.random() * (STUCK_PAUSE_MAX_S - STUCK_PAUSE_MIN_S),
            jumps   = math.random(STUCK_JUMPS_MIN, STUCK_JUMPS_MAX),
            jiggles = math.random(STUCK_JIGGLES_MIN, STUCK_JIGGLES_MAX),
            backFirst = math.random() < STUCK_BACKOFF_FIRST_P,
            quietPauses = 0,
        }
        self._stuckOff = 0
    end
    local lp = self._lp or { pause = 1.5, jumps = STUCK_JUMPS, jiggles = STUCK_JIGGLES, quietPauses = 0 }
    local JM, JG = lp.jumps, lp.jiggles
    local a = raw - (self._stuckOff or 0)

    -- WHAT IS IT? Looked at once, when the ladder starts (see _noteBlocked).
    if raw == 1 then
        self:_noteBlocked(px, py, wantBearing)
        -- The server's answer can arrive inside that call (it does in the
        -- offline tests) and end the Follow or start a recovery. Either way the
        -- ladder below must not then press keys for a move that is over.
        if not self._active or self._recover then return true end
        -- RUNG 1: WAIT FIRST. Many stalls are a door, a mob, another player or
        -- physics that sorts itself out. Keys up for 1-2 s (the tick holds them
        -- up, _stuckPauseTick); the pause is not an attempt, so the rungs below
        -- keep their numbering. Not on a chase (a mob is running away).
        if not lp.fixed and not self._chase and not self._backoff then
            self._stuckOff = 1
            self:_beginStuckPause(lp.pause, px, py, "first look")
            return true
        end
    end

    -- OTHER PLAYERS WITHIN STUCK_QUIET_YD: no visible jumping or jiggling. A
    -- silent replan (back-off, avoid circle) or one more wait goes first; the
    -- visible rungs only run when those are spent. nil (the list unreadable) is
    -- not "nobody" -- it counts as someone watching.
    if not lp.fixed and a >= 1 and a <= JM + JG - 1 and self:_playersWithin(px, py, STUCK_QUIET_YD) ~= false then
        local _, _, zq = playerPos()
        if not self._stuckBacked and self:_ladderBackoff(px, py, wantBearing, "players near") then
            return true
        end
        if not lp.quietSpot and wantBearing and self:_noteSpot(px, py, zq, wantBearing) then
            lp.quietSpot = true
            return true
        end
        if (lp.quietPauses or 0) < STUCK_QUIET_PAUSES then
            lp.quietPauses = (lp.quietPauses or 0) + 1
            self._stuckOff = (self._stuckOff or 0) + 1
            self:_beginStuckPause(STUCK_PAUSE_MIN_S + math.random() * (STUCK_PAUSE_MAX_S - STUCK_PAUSE_MIN_S),
                px, py, "players near")
            return true
        end
    end

    -- RUNG 2/3 (half the ladders, drawn at the start): step back along the route
    -- and re-approach from another angle, replanned from the spot (the server
    -- routes round what AA.Blocked / _noteBlocked marked, per poly). Once.
    if a == 1 and lp.backFirst and not self._stuckBacked then
        if self:_ladderBackoff(px, py, wantBearing, "backing off first") then return true end
    end

    if a > JM + JG then
        -- HARD STUCK: the ladder is spent and nothing it can do will free us.
        -- Published so other systems can escalate (owner, 2026-08-05: hearthstone
        -- if stuck, but "we must try to resolve the stuck first, this must be a
        -- HARD stuck"). This branch IS that condition -- every jump and every
        -- jiggle has already been tried and failed. Cleared wherever
        -- _stuckAttempts resets, i.e. the moment we move again.
        self._hardStuck = true
        -- AND ACT ON IT. Setting the flag was the whole escalation until now
        -- (see REMEMBER WHAT BEAT US at the top of this file): the caller
        -- re-issued the same move on the next tick and the ladder ran again,
        -- forever. Recording the DESTINATION stops the re-issue at
        -- Steering:MoveTo instead of here, which is the only place that can
        -- decline it before any keys go down.
        --
        -- _goal FIRST, and the corridor's tail only as a fallback. On a
        -- Travel/Navigation follow the corridor is usually ONE ~60 yd batch of
        -- a much longer route, so its last waypoint is tens of yards short of
        -- where the caller actually asked to go: marking it poisoned an
        -- innocent bucket somewhere along the route for UNREACHABLE_S and never
        -- marked the real destination at all -- so the caller re-issued the
        -- identical doomed leg, which is the loop this escalation exists to
        -- break. _goal is set by Follow and is on self at this moment.
        -- Steering:MoveTo is unaffected: its last waypoint IS the destination.
        local dest = self._goal or (self._points and self._points[#self._points])
        if dest and dest.x then
            local held = self:_markUnreachable(dest.x, dest.y, dest.z, "stuck")
            AA.Log:Warn("Steering",
                "stuck recovery exhausted (%d attempts) at (%.0f, %.0f). "
                .. "(%.0f, %.0f) marked unreachable for %ds.",
                a, px, py, dest.x, dest.y,
                held and held.untilAt and (held.untilAt - GetTime()) or cfg.UNREACHABLE_S)
        else
            AA.Log:Warn("Steering", "stuck recovery exhausted (%d attempts) at (%.0f, %.0f).",
                a, px, py)
        end
        return false
    end

    -- SOLID AHEAD: skip the jump rungs and go straight to back-off + replan
    -- (see _ladderBackoff). After a FAILED JUMP nothing is added here: the rung
    -- below blames an object or learns the spot and replans, and a replan that
    -- hands back the corridor we had already backs off (_sameRouteAgain) -- on
    -- the FIRST same-route answer, not at exhaustion (tools/test_steering_walls.lua
    -- pins that timing).
    do
        local nowS = (GetTime and GetTime()) or 0
        local solid = self._solidAt and (nowS - self._solidAt) <= cfg.SOLID_FRESH_S
        -- Remembered on THIS ladder's table, so the give-up below knows the
        -- evidence was fresh in this recovery, not left from an earlier one.
        if solid then lp.solidSeen = true end
        if solid and not self._stuckBacked then
            -- A game object that owns the obstacle is blamed first, by id, exactly
            -- as the rungs below would have (it turns away and replans itself).
            local _, _, zNow = playerPos()
            if self:_noteObject(px, py, zNow, wantBearing) then self._stuckBacked = true return true end
            if self:_ladderBackoff(px, py, wantBearing, "solid ahead") then return true end
        end
    end

    local scan
    if AA.Lidar and AA.Lidar:Available() then
        local _, _, pz = playerPos()
        if pz then
            local ok, res = pcall(function() return AA.Lidar:Scan(px, py, pz) end)
            if ok then scan = res end
        end
    end

    if scan and wantBearing then
        local ahead = AA.Lidar:Ahead(scan, wantBearing)

        -- Nothing in the way along our heading. The snag is something the ring
        -- cannot see -- geometry underfoot, a lip, a stuck server position --
        -- and a jump is the cheapest thing that shakes those loose.
        if ahead == "open" or ahead == nil then
            -- === A GAME OBJECT, NOT A LIP (2026-10-20) =====================
            -- "path ahead reads open" next to a spawned object is the object:
            -- the rays cannot see it (TraceLine 0x111). Gotri's Travelling Gear
            -- stood 2.1 yd from the stall that jumped five times and gave up.
            -- Blame it, step back away from it and replan -- the new route
            -- carries its circle. Asked on EVERY rung, not just the first: the
            -- first look (_noteBlocked) only runs it when the ladder classed
            -- the stall "clear".
            local _, _, zNow = playerPos()
            if self:_noteObject(px, py, zNow, wantBearing) then return true end
            -- === A POST ON ONE SHOULDER (2026-10-01) ======================
            -- Owner: "how is it possible that im running into a post?" The
            -- centre ray misses a thin post just off the line while the body
            -- clips it, so this branch jumped on the spot, forever. Body-width
            -- rays (Lidar:Shoulders) see it: strafe AWAY from the blocked side
            -- for a moment, forward still held, and slide past. Both sides
            -- blocked (a gap too narrow) or neither: the old jump.
            local lB, rB
            if AA.Lidar.Shoulders then
                local _, _, sz = playerPos()
                pcall(function() lB, rB = AA.Lidar:Shoulders(px, py, sz or 0, wantBearing) end)
            end
            if (lB and not rB) or (rB and not lB) then
                local away = lB and "right" or "left"
                AA.Log:Debug("Steering",
                    "stuck at (%.0f, %.0f): %s shoulder blocked (a post?), sidestepping %s (%d)",
                    px, py, lB and "left" or "right", away, a)
                self._sidestepKey = away
                self._sidestepUntil = (GetTime and GetTime() or 0) + SIDESTEP_S
                self:_reconcile({ forward = true, [away] = true })
                return true
            end
            -- One jump has not shaken it loose and nothing can be blamed:
            -- learn the spot itself and go round it (_noteSpot).
            if a >= 2 and self:_noteSpot(px, py, zNow, wantBearing) then return true end
            AA.Log:Debug("Steering",
                "stuck at (%.0f, %.0f): path ahead reads open, jumping (%d)", px, py, a)
            self:_reconcile({ forward = true })
            ladderJumpLater()
            return true
        end

        -- CAN WE GO OVER IT? The ring says "step" whenever the chest is clear;
        -- the ladder says how tall it is. A fence taller than a jump is a wall.
        if ahead == "step" and AA.Blocked and self._blk and self._blk.class == "low"
           and not AA.Blocked.CanGoOver("low", self._blk.top, Steering.JUMP_TOP_MAX) then
            AA.Log:Debug("Steering",
                "stuck at (%.0f, %.0f): the obstacle's top is at %.1f yd, too tall to jump",
                px, py, self._blk.top or 0)
            ahead = "wall"
        end

        -- TWO JUMPS HAVE NOT CLEARED IT: GO ROUND (2026-10-14). Owner, on a
        -- Mighty Blaze fire: "fix the fire so it goes round it". The rim reads
        -- as a low step every time, and this branch jumped at it on EVERY
        -- attempt until the ladder ran out. Past STUCK_JUMPS, the game object
        -- that owns the rim (if one stands just beyond it) gets an avoid
        -- circle and we turn away and replan; with no object there the step is
        -- treated as a wall, whose branch below finds the opening and replans.
        if ahead == "step" and a > JM then
            local e = self._blk and self._blk.entry
            local hit = (e and type(e.hx) == "number") and { x = e.hx, y = e.hy }
                or { x = px + math.cos(wantBearing) * 1.5, y = py + math.sin(wantBearing) * 1.5 }
            if self:_noteObject(px, py, nil, wantBearing, hit) then return true end
            AA.Log:Debug("Steering",
                "stuck at (%.0f, %.0f): %d jumps did not clear the step, going round it as a wall",
                px, py, JM)
            ahead = "wall"
        end

        if ahead == "step" then
            AA.Log:Debug("Steering",
                "stuck at (%.0f, %.0f): step ahead (low blocked, high clear), jumping (%d)",
                px, py, a)
            if self._blk then self._blk.jumped = true end   -- see _blockedProgress
            self:_reconcile({ forward = true })
            ladderJumpLater()
            return true
        end

        -- WALL: chest height is blocked, so no amount of jumping helps.
        -- STOP, FACE the opening, then REPLAN from where we stand. Strafing
        -- blind into a wall was the old behaviour and it was wrong twice over:
        -- it kept pushing forward, and it never questioned a corridor that had
        -- already been proven wrong by walking into it.
        local detour = AA.Lidar:BestDetour(scan, wantBearing)
        if detour then
            local facing = playerFacing() or wantBearing
            local side = AA.Lidar:DetourSide(detour, facing) or "left"
            AA.Log:Debug("Steering",
                "stuck at (%.0f, %.0f): wall ahead, detour %.0f deg (%s) (%d)",
                px, py, math.deg(detour), side, a)
            self:_beginRecovery(detour, "wall")
            return true
        end

        -- Ringed by walls with no opening at all. Nothing to face, so fall back
        -- to the shimmy and hope it shakes something loose.
        AA.Log:Debug("Steering",
            "stuck at (%.0f, %.0f): walled in (%d walls of %d), jiggling blind (%d)",
            px, py, scan.wallCount, scan.n, a)
        self:_jiggle()
        return true
    end

    -- No scan available (TraceLine missing, or no bearing yet): the original
    -- blind ladder, jump twice then jiggle.
    if a <= JM then
        AA.Log:Debug("Steering", "stuck at (%.0f, %.0f): jump %d/%d (no scan)",
            px, py, a, JM)
        -- Forward stays HELD through the jump: a jump on the spot clears the
        -- obstacle and then drops you back behind it.
        self:_reconcile({ forward = true })
        ladderJumpLater()
        return true
    end

    AA.Log:Debug("Steering", "stuck at (%.0f, %.0f): jiggle %d/%d (no scan)",
        px, py, a - JM, JG)
    self:_jiggle()
    return true
end

-- === BACK OFF EARLY (2026-11-07) =========================================
-- _sameRouteAgain backs the character off once the replan has come back with
-- the corridor we already had. When the forward trace says solid (self._solidAt,
-- see _wallAhead) there is nothing for a jump to clear, so the stuck ladder
-- takes the back-off at once instead of spending jump rungs first. It marks NO
-- avoid circle (a saved circle is for the give-up marker alone). Once per ladder (self._stuckBacked), only with a replanner
-- to ask and ground behind (groundBehind); false = carry on with the ladder.
function Steering:_ladderBackoff(px, py, bearing, why)
    if type(self._replan) ~= "function" or self._backoff or self._recover
       or self._replanning or self._stuckBacked then
        return false
    end
    local _, _, pz = playerPos()
    if not groundBehind(px, py, pz, playerFacing()) then return false end
    self._stuckBacked = true
    AA.Log:Debug("Steering", "stuck at (%.0f, %.0f): %s -- backing off %.0f s and replanning (no more jumps).",
        px, py, why, cfg.BACKOFF_S)
    self._backoff = GetTime() + cfg.BACKOFF_S
    self._backoffEarly = true
    return true
end

-- The engine's JiggleMovement, in our key model. Forward is dropped for the duration
-- -- pushing into whatever is blocking us is what got us here.
function Steering:_jiggle(side)
    -- An explicit side comes from the ray-ring; without one, alternate, which
    -- is the engine's behaviour.
    if side then
        self._jiggleDir = side
    else
        self._jiggleDir = (self._jiggleDir == "left") and "right" or "left"
    end
    local dir = self._jiggleDir
    local hold = math.random() * 0.4 + 0.2

    self:_reconcile({ [dir] = true })

    -- Released on a timer rather than next tick, so the strafe lasts a
    -- human-plausible fraction of a second instead of one frame. Guarded on
    -- _active: the Follow can end mid-jiggle, and ReleaseAll must win.
    -- ...and only when nothing blocks the feet NOW: a cast that began during
    -- the strafe must not be broken by this deferred forward press.
    C_Timer.After(hold, function()
        if Steering._active and not Steering:_blockedBy() then
            Steering:_reconcile({ forward = true })
        end
    end)
end

function Steering:_reconcile(want)
    local changed = false
    for key, pair in pairs(KEYS) do
        local desired = want and want[key] or false
        if desired ~= self._held[key] then
            -- Mark BEFORE the call. If the call throws, we still believe the
            -- key is held and ReleaseAll will send the stop -- the safe way to
            -- be wrong.
            self._held[key] = desired
            press(desired and pair[1] or pair[2])
            changed = true
        end
    end
    -- Key edges do not change facing and the key packets carry the position, so
    -- they no longer force a movement sync (HB_* above; retail never had one here).
end

-- === PERIODIC JUMPS ON A STRAIGHT RUN ====================================
--
-- Owner, 2026-09-29: "can we add periodic jumps when moving in a straight line?
-- not when we need to turn or anything though pls".
--
-- A bot that runs dead straight for two minutes without ever leaving the ground
-- looks like nothing a person does. The cost is one keypress, and the only thing
-- that makes it worth having is that it happens on an IRREGULAR cadence -- the
-- same reasoning the anti-AFK ping already follows, where a fixed 35 s interval
-- was the tell rather than the idle time itself.
--
-- WHY AN INTERVAL RANGE AND NOT A PERCENT CHANCE. The owner asked for a two-thumb
-- slider and offered "% chance 30 - 100 or whatever you think will work better".
-- A randomised probability is not a thing: drawing P uniformly from [30,100] and
-- then rolling against P is arithmetically identical to rolling against a single
-- fixed 65, so the second thumb would move nothing. A range of SECONDS is a real
-- two-thumb control -- it is what makes the cadence irregular, which is the whole
-- point -- so that is what the slider drives.
--
-- ONLY IN A STRAIGHT LINE, which is the explicit request. The gate is the facing
-- error the tick already computes: JUMP_CONE is much tighter than MOVE_CONE, so
-- "close enough to keep running" is not mistaken for "pointing where we mean to
-- go". A jump mid-turn also costs real distance, because the character keeps its
-- air velocity and cannot steer while off the ground.
--
-- NEVER WHILE SWIMMING OR FLYING. JumpOrAscendStart does not jump in either --
-- it bobs toward the surface, or it gains altitude, both of which are worse than
-- doing nothing. The swimming half is already known here (see _chaseTick).
local JUMP_CONE = 8        -- degrees; MOVE_CONE is far wider
-- Fallbacks when the setting is absent; the Settings page's slider defaults agree
-- (30-100 s, range 3-180). Was 9-26.
local JUMP_MIN_DEF, JUMP_MAX_DEF = 30, 100

-- Jumps are the one movement event a human never schedules. A fixed "every N
-- seconds" hop is a metronome; even a uniform random draw inside a range piles
-- up around the middle. Draw a gap, then bias it: sometimes a quick second hop
-- soon after the first (people jump twice while running), sometimes a much
-- longer lull where the player simply forgot. Both tails are what break the
-- histogram, and both are cheap.
local JG = {
    SHORT_CHANCE = 0.14,   -- quick follow-up hop
    SKIP_CHANCE  = 0.18,   -- long lull
    SHORT_LO = 0.22, SHORT_HI = 0.55,
    SKIP_LO = 1.35, SKIP_HI = 2.10,
}

-- Non-retail only: the clustered draw, from the private stream (privRand).
-- Retail keeps today's single uniform draw in [lo, hi].
local function nextJumpGap(lo, hi)
    if not humStyled() then return lo + math.random() * (hi - lo) end
    local span = hi - lo
    local gap = lo + privRand() * span
    local roll = privRand()
    if roll < JG.SHORT_CHANCE then
        gap = lo * (JG.SHORT_LO + privRand() * (JG.SHORT_HI - JG.SHORT_LO))
    elseif roll < JG.SHORT_CHANCE + JG.SKIP_CHANCE then
        gap = gap * (JG.SKIP_LO + privRand() * (JG.SKIP_HI - JG.SKIP_LO))
        local cap = hi * 1.6
        if gap > cap then gap = cap end
    end
    -- Small absolute jitter so a fixed lo==hi still does not land on a beat.
    gap = gap + (privRand() * 2 - 1) * 0.25
    if gap < 0.5 then gap = 0.5 end
    return gap
end

-- === SETTINGS READ ONCE PER TICK (perf, 2026-11-22) =====================
-- Config:Get splits its path into a new table on every call, and the tick read
-- the same few settings over and over. Steering._cfgTick(path) is
-- AA.Config:Get(path, nil) remembered for the rest of the CURRENT tick only:
-- _tick opens the scope (Steering._tc.open) and closes it on the way out, so a
-- read outside a tick is a plain read, and a slider moved between two ticks
-- counts on the next one. It answers the raw value (nil when unset): each
-- caller applies its own default exactly as Get(path, default) did, and an
-- error still reaches the caller (wrap it in pcall where the old read was).
-- (On Steering, not locals: this chunk is at Lua 5.1's 200-local limit.)
Steering._tc = Steering._tc or { seq = 0, open = false, stamp = {}, val = {} }
function Steering._cfgTick(path)
    local tc = Steering._tc
    if tc.open and tc.stamp[path] == tc.seq then return tc.val[path] end
    local v = AA.Config:Get(path, nil)
    if tc.open then tc.stamp[path], tc.val[path] = tc.seq, v end
    return v
end

function Steering:_periodicJump(degrees, running)
    if not running then self._jumpAt = nil; return end
    local C = AA.Config
    if C and C.Get then
        local okE, on = pcall(Steering._cfgTick, "nav.jump_enabled")
        if okE and on == nil then on = true end   -- Get(..., true)'s default
        if okE and on ~= true then self._jumpAt = nil; return end
    end
    if type(degrees) ~= "number" or degrees > JUMP_CONE then return end

    local t = GetTime()
    -- The range is only needed to ARM the next jump, so it is read only then:
    -- every other tick of a run is a clock compare (perf, 2026-11-22; reading a
    -- setting has no side effect, so when it is read changes nothing).
    if self._jumpAt and t < self._jumpAt then return end

    local lo, hi = JUMP_MIN_DEF, JUMP_MAX_DEF
    if C and C.Get then
        -- (as the one pcall this was: an error on the first read leaves both at their default)
        local okL, vl = pcall(Steering._cfgTick, "nav.jump_min")
        if okL then
            if vl == nil then vl = JUMP_MIN_DEF end
            lo = tonumber(vl) or JUMP_MIN_DEF
            local okH, vh = pcall(Steering._cfgTick, "nav.jump_max")
            if okH then
                if vh == nil then vh = JUMP_MAX_DEF end
                hi = tonumber(vh) or JUMP_MAX_DEF
            end
        end
    end
    if hi < lo then lo, hi = hi, lo end

    -- FIRST ARM IS A FULL INTERVAL, not immediate: jumping the instant a route
    -- starts would put one at the beginning of every single leg, which is its own
    -- pattern.
    if not self._jumpAt then
        self._jumpAt = t + nextJumpGap(lo, hi)
        return
    end

    -- Re-armed BEFORE the gates below, so a run spent entirely in water does not
    -- bank a jump and fire it the moment the character steps out.
    self._jumpAt = t + nextJumpGap(lo, hi)

    if AA.SafeBool(false, IsSwimming) then return end
    if AA.SafeBool(false, IsFlying) then return end
    press("JumpOrAscendStart")
end

-- === JUMP THE LOG BEFORE RUNNING INTO IT =================================
--
-- Owner, 2026-10-07: "we still need to implement the jump over obstacles too...
-- using trace line".
--
-- The stuck ladder already jumps a STEP -- after the character has stood
-- against it for cfg.STUCK_S. This looks first: while running straight, a
-- column of rays along the FACING (Lidar:Hurdle) says whether a low,
-- steep-faced obstacle is close ahead, and if so the jump goes in on the way.
--
-- THIS IS NOT V1's WALL PROBE COMING BACK. That probe (see _blockedAhead) was
-- deleted because a flat ray reads rising ground as a wall and every false
-- positive cost a replan. Here Lidar:Hurdle tells a hillside from a log by the
-- lean of its face, and a false positive costs one needless jump -- no stop, no
-- turn, no new route. Everything that is not a hurdle is left to the machinery
-- that already handles it.
--
-- ALONG THE FACING, not the bearing to the waypoint: a jump travels where the
-- character is pointing. HURDLE_CONE keeps the two close enough to be the same
-- question.
--
-- HOW TALL. Steering.JUMP_TOP_MAX when it has been measured. Until then
-- HURDLE_TOP_DEF, which is a GUESS and deliberately lower than the ladder's
-- "chest is clear" 2.0: the ladder jumps as a last resort, this jumps unasked.
-- Guessing low means a fence is left for the ladder, which is today's
-- behaviour.
--
-- HURDLE_JUMP_D is where the jump goes in. Further out the arc comes down on
-- top of the obstacle; the next look, 0.1 s on, is closer.
--
-- === OVER, OR AROUND ====================================================
--
-- Owner, same day: "can we also calculate if its better to jump over something
-- (if we can) or if we should just go AROUND the thing in the way? could be a
-- mountain? a building?"
--
-- OVER costs one keypress and no distance, so whenever it is possible it is
-- better; the calculation is whether it IS possible. Three things, all from
-- Lidar:Hurdle: the top is under the jump height, the face is a face and not a
-- hillside, and there is something beyond it to land on.
--
-- A building or a cliff blocks every ray, so it is never a hurdle and is never
-- jumped at: AROUND is already what happens, through _blockedAhead and the
-- route. What had no answer was the thing in between -- a fence too tall to
-- jump, a ledge with a drop behind it. The chest ray clears it, so
-- _blockedAhead sees nothing, and the stuck ladder reads it as a STEP and
-- jumps at it twice before it tries anything else. That case now goes AROUND,
-- through the same _goAround as a wall -- but only once the character is
-- pressed against it (HURDLE_AROUND_D) and has stopped making ground
-- (HURDLE_AROUND_S without covering cfg.BLOCK_MOVED_YD). A trace alone never
-- re-routes: that is the rule _blockedAhead learned on the Aldrassil ramp.
local HURDLE_CONE       = 12     -- degrees
local HURDLE_CHECK_S    = 0.1
local HURDLE_JUMP_D     = 2.2    -- yards
local HURDLE_COOLDOWN_S = 1.0    -- one jump per obstacle: we are in the air
local HURDLE_TOP_DEF    = 1.2
local HURDLE_AROUND_D   = 1.5    -- yards: touching it, near enough
local HURDLE_AROUND_S   = 0.6    -- at a run this is 4 yd of ground
-- === JUMP FIRST, GO ROUND SECOND (2026-10-19) ==========================
-- Owner, on the Tiragarde Keep dock edge: "it fails to just jump up, would
-- fix the issue". Lidar:Hurdle's `top` is the first CLEAR ray, so a face
-- that hits the 1.2 yd ray and misses the 1.6 one reads top = 1.6 although
-- its real top is anywhere in (1.2, 1.6]. Over HURDLE_TOP_DEF, so it went
-- AROUND -- a 180 degree detour and a replan to the same route -- and seconds
-- later the stuck ladder (which allows Blocked.JUMP_TOP_UNMEASURED, 2.0)
-- jumped the very same edge cleanly. So a top up to HURDLE_TRY_MAX, with
-- somewhere to land, gets ONE jump on the way in before anything else. Only a
-- stall at that same face afterwards (HURDLE_TRIED_YD, HURDLE_TRIED_S) sends
-- us round it. A measured JUMP_TOP_MAX, once there is one, is the whole
-- answer and nothing is tried above it.
local HURDLE_TRY_MAX    = 1.6    -- yards: quantised top; real top <= this
local HURDLE_TRIED_YD   = 2.5    -- same face if the obstacle point is this near
local HURDLE_TRIED_S    = 20     -- how long a tried jump is remembered
local HURDLE_REPEAT_MAX = 2      -- jumps at one face from one spot before going round it (#26, classic)

function Steering:_hurdleAhead(now, px, py, pz, facing, degrees, running)
    if transportHold() then return false end
    if not (running and pz and facing) then return false end
    if type(degrees) ~= "number" or degrees > HURDLE_CONE then return false end
    if self._hurdleAt and (now - self._hurdleAt) < HURDLE_COOLDOWN_S then return false end
    if self._hurdleCheckAt and (now - self._hurdleCheckAt) < HURDLE_CHECK_S then return false end
    self._hurdleCheckAt = now

    local C = AA.Config
    if C and C.Get then
        local okE, on = pcall(Steering._cfgTick, "nav.hurdle_enabled")   -- read once per tick
        if okE and on == nil then on = true end   -- Get(..., true)'s default
        if okE and on ~= true then return false end
    end

    -- JumpOrAscendStart does not jump in either -- see _periodicJump. And
    -- neither is a place to judge an obstacle from: the feet are not on it.
    if AA.SafeBool(false, IsSwimming) or AA.SafeBool(false, IsFlying) then
        self._hurdleStallAt = nil
        return false
    end

    local L = AA.Lidar
    if not (L and L.Hurdle) then return false end
    local ok, h = pcall(L.Hurdle, L, px, py, pz, facing)
    if not ok or type(h) ~= "table" or h.kind ~= "hurdle"
       or type(h.top) ~= "number" or type(h.d) ~= "number" then
        self._hurdleStallAt = nil
        return false
    end

    local measured = tonumber(Steering.JUMP_TOP_MAX)
    local limit = measured or HURDLE_TOP_DEF
    -- Where the face is, for remembering a jump tried at it.
    local ox, oy = px + math.cos(facing) * h.d, py + math.sin(facing) * h.d
    local tried = self._hurdleTried
    if tried and (now - tried.t) > HURDLE_TRIED_S then tried = nil; self._hurdleTried = nil end
    local triedHere = tried and dist2D(ox, oy, tried.x, tried.y) <= HURDLE_TRIED_YD
    -- === THE SAME FACE, JUMPED AGAIN AND AGAIN (GitHub #26, classic) ======
    -- "Tries impossible jumps on mountains and ledges": a rock lip under the
    -- jump height with a slope above it that cannot be stood on reads as a
    -- hurdle with somewhere to land every time, so the jump below went in once
    -- a second (HURDLE_COOLDOWN_S) at the same face while the character slid
    -- back to where it started. HURDLE_REPEAT_MAX jumps at one face from one
    -- spot (both within HURDLE_TRIED_YD) are the answer: the next look goes
    -- ROUND it, by the same path as a face too tall to jump. Classic only.
    local repeatFace = false
    if triedHere and (tried.n or 1) >= HURDLE_REPEAT_MAX and type(tried.px) == "number"
       and dist2D(px, py, tried.px, tried.py) <= HURDLE_TRIED_YD then
        repeatFace = AA.Flavour and AA.Flavour.IsClassic and AA.Flavour:IsClassic() == true or false
    end
    if h.top > limit and h.land == true and not measured
       and h.top <= HURDLE_TRY_MAX and not triedHere then
        self._hurdleStallAt = nil
        if h.d > HURDLE_JUMP_D then return false end
        self._hurdleAt = now
        self._hurdleTried = { x = ox, y = oy, t = now, px = px, py = py, n = 1 }
        AA.Log:Debug("Steering",
            "obstacle %.1f yd ahead, top under %.1f yd: over the safe guess, trying one jump before going round.",
            h.d, h.top)
        press("JumpOrAscendStart")
        return true
    end
    if h.top > limit or h.land ~= true or repeatFace then
        -- Cannot go over. Around -- once it has actually stopped us.
        if h.d > HURDLE_AROUND_D or self._recover or self._replanning
           or now < blockCooldownUntil then
            self._hurdleStallAt = nil
            return false
        end
        -- (repeatFace needs no stall clock: two jumps from this spot are the
        -- proof, and waiting HURDLE_AROUND_S more hands it to the stuck ladder.)
        if not repeatFace then
            if not self._hurdleStallAt
               or dist2D(px, py, self._hurdleStallX, self._hurdleStallY) > cfg.BLOCK_MOVED_YD then
                self._hurdleStallAt, self._hurdleStallX, self._hurdleStallY = now, px, py
                return false
            end
            if (now - self._hurdleStallAt) < HURDLE_AROUND_S then return false end
        end
        self._hurdleStallAt = nil
        -- Round it by the route we already have, if a later waypoint is in
        -- plain sight (_skipAhead), before asking for another.
        if self:_skipAhead(now, px, py, pz, "obstacle ahead") then return false end
        local what
        if repeatFace and h.top <= limit and h.land == true then
            what = string.format("the obstacle %.1f yd ahead was jumped %d times from here and never cleared",
                h.d, tried.n or HURDLE_REPEAT_MAX)
        elseif h.top > limit and triedHere then
            what = string.format("the obstacle %.1f yd ahead did not clear with a jump (clear from %.1f yd)", h.d, h.top)
        elseif h.top > limit then
            what = string.format("the obstacle %.1f yd ahead is too tall to jump (clear from %.1f yd)", h.d, h.top)
        else
            what = string.format("the obstacle %.1f yd ahead has nothing to land on beyond it", h.d)
        end
        return self:_goAround(now, px, py, pz, facing, what)
    end
    self._hurdleStallAt = nil
    if h.d > HURDLE_JUMP_D then return false end

    self._hurdleAt = now
    -- Counted per face and spot for the repeat rule above (classic only;
    -- elsewhere the record stays the JUMP FIRST try's alone, as before).
    if AA.Flavour and AA.Flavour.IsClassic and AA.Flavour:IsClassic() == true then
        local again = triedHere and type(tried.px) == "number" and dist2D(px, py, tried.px, tried.py) <= HURDLE_TRIED_YD
        self._hurdleTried = { x = ox, y = oy, t = now, px = again and tried.px or px, py = again and tried.py or py,
                              n = (again and (tried.n or 1) or 0) + 1 }
    end
    AA.Log:Debug("Steering", "obstacle %.1f yd ahead, top under %.1f yd, jumping it.", h.d, h.top)
    press("JumpOrAscendStart")
    return true
end

-- === NOT CLOSING ON THE NEXT NODE -- WHY? ================================
--
-- Owner, 2026-10-07: "we need slope detection tbh..... so bot follows path, we
-- arnet progressing to the next node, why? traceline to the terrain and then
-- follow the terrain to get the angle of the terrain.."
--
-- The stuck watchdog asks whether the character MOVED (cfg.STUCK_EPS in
-- cfg.STUCK_S). Against a wall that is the right question. On ground too steep
-- to climb it is the wrong one: the character slides, the position keeps
-- changing, and the watchdog is satisfied for as long as the slide lasts. The
-- question that catches it is the owner's -- is the waypoint we are running at
-- getting any CLOSER -- and it is asked only while forward is held and we are
-- pointing at it, so a turn or a recovery is never mistaken for a stall.
--
-- "Why" is then measured, not assumed: Lidar:Slope walks rays down onto the
-- terrain ahead. At or over the limit the slope is the reason, and the answer
-- is the same as for any confirmed block -- _goAround. Under it, this says so
-- in the log and does nothing: the stall is somebody else's.
--
-- THE LIMIT IS THE USER'S (2026-10-09). Tester: "Pathing, add a slider for
-- terrain slope tolerance as 44% is still an issue, add a slider and reduce
-- to 38%". DEGREES, whatever the report's "%" says: Lidar:Slope answers in
-- degrees, and the 44 is the nav server's kMaxClimbDeg (road_bias.h, the
-- uphill grade its route search refuses on classic_beta -- a compile-time
-- constant there, not a request field, so nothing here can move it). For the
-- record 38 degrees is a 78% grade and 44 degrees a 97% one.
--
-- Steering:SlopeMax() is the ONE reader, for _nodeStall below and for the
-- skip-ahead's ground check:
--   1. nav.slope_max, the Settings > Travel slider, clamped to
--      SLOPE_MIN..SLOPE_LIMIT_MAX;
--   2. unset -> Steering.SLOPE_MAX, the slot kept for a limit derived from
--      the catalogue below (nothing sets it yet);
--   3. neither, or the profile cannot be read -> SLOPE_STEEP_DEF.
-- An unreadable setting is a question, so it falls to the constant: never to
-- "no limit" and never to 0.
--
-- SLOPE_STEEP_DEF WAS 40 UNTIL 2026-10-09 and is 38 on the tester's number.
-- _nodeStall only consults it when the character has ALREADY failed to make
-- ground for NODE_STALL_S, so a lower limit costs a re-route that was probably
-- needed; the skip-ahead refuses to cut across anything at or over it.
Steering.SLOPE_MAX = nil
local NODE_STALL_S    = 2.0
local NODE_GAIN_YD    = 1.0    -- closer than this in NODE_STALL_S is not progress
local SLOPE_STEEP_DEF = 38     -- degrees
local SLOPE_KEY_MAX   = "nav.slope_max"
-- Published for the panel, so the slider's range and shown-when-unset value
-- cannot drift from the clamp applied here.
Steering.SLOPE_DEFAULT   = SLOPE_STEEP_DEF
Steering.SLOPE_MIN       = 25
Steering.SLOPE_LIMIT_MAX = 50

function Steering:SlopeMax()
    local v
    if AA.Config and AA.Config.Get then
        local ok, got = pcall(AA.Config.Get, AA.Config, SLOPE_KEY_MAX)
        if ok then v = tonumber(got) end
    end
    if v then
        if v < Steering.SLOPE_MIN then return Steering.SLOPE_MIN end
        if v > Steering.SLOPE_LIMIT_MAX then return Steering.SLOPE_LIMIT_MAX end
        return v
    end
    return tonumber(Steering.SLOPE_MAX) or SLOPE_STEEP_DEF
end
-- The same clock, read earlier: see SKIP AHEAD below _nodeStall.
local SKIP_STALL_S    = 1.0

-- === THE CATALOGUE =======================================================
--
-- Owner: "then we can start catalogging the correct terrain tollerance for up
-- hill slopes i guess, best way?"
--
-- By measuring both sides with the SAME instrument. Every half second of a
-- straight run the terrain ahead is measured; if the character then covers
-- that ground and gains the height, that angle was CLIMBED. When a stall is
-- blamed on the slope, that angle STALLED. Both are counted in 5 degree
-- buckets and kept in the profile, so the tolerance is not a number somebody
-- picked: it is the gap between the steepest bucket that is climbed and the
-- gentlest one that is not, on this client, with these rays.
-- Steering:SlopeCatalogue() reads it back.
local SLOPE_SAMPLE_S   = 0.5
local SLOPE_SAMPLE_RUN = 2.5   -- yards covered before the sample counts
local SLOPE_NOTE_MIN   = 20    -- degrees: gentler ground is not worth counting
local STEEP_SURE       = 50    -- degrees: a server slope this steep arms the climb retry on the first stall
local SLOPE_BUCKET     = 5
local SLOPE_SAVE_S     = 30
local SLOPE_KEY        = "nav.slope_catalogue"
local slopeSeen                -- { climbed = { [deg] = n }, stalled = { ... } }
local slopeSavedAt, slopeDirty = 0, false
local slopePrev = {}           -- the last sample, reused

local function slopeLoad()
    if slopeSeen then return slopeSeen end
    slopeSeen = { climbed = {}, stalled = {} }
    local saved
    if AA.Config and AA.Config.Get then
        pcall(function() saved = AA.Config:Get(SLOPE_KEY, nil) end)
    end
    if type(saved) == "table" then
        for _, kind in ipairs({ "climbed", "stalled" }) do
            if type(saved[kind]) == "table" then
                -- Keys are saved as strings: a table of sparse numeric keys does
                -- not survive every serialiser. One bad entry is skipped.
                for k, v in pairs(saved[kind]) do
                    local deg, n = tonumber(k), tonumber(v)
                    if deg and n and n > 0 then slopeSeen[kind][deg] = n end
                end
            end
        end
    end
    return slopeSeen
end

local function slopeSave(now, force)
    if not slopeDirty or not (AA.Config and AA.Config.Set) then return end
    if not force and (now - slopeSavedAt) < SLOPE_SAVE_S then return end
    slopeSavedAt, slopeDirty = now, false
    local out = { climbed = {}, stalled = {} }
    for _, kind in ipairs({ "climbed", "stalled" }) do
        for deg, n in pairs(slopeSeen[kind]) do out[kind][tostring(deg)] = n end
    end
    pcall(function() AA.Config:Set(SLOPE_KEY, out) end)
end

local function slopeNote(kind, angle, now)
    if type(angle) ~= "number" or angle < SLOPE_NOTE_MIN then return end
    local seen = slopeLoad()
    local deg = math.floor((angle + 0.01) / SLOPE_BUCKET) * SLOPE_BUCKET
    seen[kind][deg] = (seen[kind][deg] or 0) + 1
    slopeDirty = true
    -- A stall is rare and is the half of the answer that is hard to come by.
    slopeSave(now, kind == "stalled")
end

-- { climbed = { [deg] = n }, stalled = { [deg] = n }, climbedMax, stalledMin }.
-- climbedMax is the steepest bucket climbed, stalledMin the gentlest stalled;
-- the tolerance lies between them once both exist and do not overlap.
function Steering:SlopeCatalogue()
    local seen = slopeLoad()
    local out = { climbed = {}, stalled = {} }
    for deg, n in pairs(seen.climbed) do
        out.climbed[deg] = n
        if not out.climbedMax or deg > out.climbedMax then out.climbedMax = deg end
    end
    for deg, n in pairs(seen.stalled) do
        out.stalled[deg] = n
        if not out.stalledMin or deg < out.stalledMin then out.stalledMin = deg end
    end
    return out
end

-- One sample per SLOPE_SAMPLE_S of a straight run. See THE CATALOGUE.
function Steering:_slopeSample(now, px, py, pz, bearing, running)
    if not (running and pz) or self._recover then slopePrev.at = nil; return end
    if slopePrev.at and (now - slopePrev.at) < SLOPE_SAMPLE_S then return end
    if AA.SafeBool(false, IsSwimming) or AA.SafeBool(false, IsFlying) then
        slopePrev.at = nil
        return
    end
    local L = AA.Lidar
    if not (L and L.Slope) then return end
    -- Did we cover the ground the LAST sample measured, and gain its height?
    if slopePrev.at and slopePrev.angle
       and dist2D(px, py, slopePrev.x, slopePrev.y) >= SLOPE_SAMPLE_RUN
       and (pz - slopePrev.z) >= slopePrev.rise * 0.5 then
        slopeNote("climbed", slopePrev.angle, now)
    end
    slopePrev.at, slopePrev.x, slopePrev.y, slopePrev.z = now, px, py, pz
    slopePrev.angle, slopePrev.rise = nil, 0
    local ok, s = pcall(L.Slope, L, px, py, pz, bearing)
    if ok and type(s) == "table" and type(s.angle) == "number" and s.n == 4 then
        slopePrev.angle, slopePrev.rise = s.angle, s.rise
    end
    slopeSave(now, false)
end

function Steering:_nodeStall(now, px, py, pz, wp, bearing, running)
    if not (running and pz) or self._recover or self._replanning then
        self._nodeAt = nil
        return false
    end
    local d = dist2D(px, py, wp.x, wp.y)
    if not self._nodeAt or self._nodeIndex ~= self._index or d <= (self._nodeD - NODE_GAIN_YD) then
        self._nodeAt, self._nodeIndex, self._nodeD = now, self._index, d
        return false
    end
    -- SKIP AHEAD FIRST (2026-10-08): the first second of not closing asks
    -- whether a later waypoint can simply be walked to. Once per window.
    if (now - self._nodeAt) >= SKIP_STALL_S and self._skipLookAt ~= self._nodeAt then
        self._skipLookAt = self._nodeAt
        if self:_skipAhead(now, px, py, pz, "not closing") then return false end
    end
    if (now - self._nodeAt) < NODE_STALL_S then return false end
    -- Asked once per window, whatever the answer.
    self._nodeAt, self._nodeD = now, d
    if now < blockCooldownUntil then return false end
    if AA.SafeBool(false, IsSwimming) or AA.SafeBool(false, IsFlying) then return false end

    -- The server's own slope for this waypoint's poly (aa/systems/nav.lua keeps
    -- it as .slope). Issue 12: the face the tester stalled on was 54 degrees in
    -- the response and nothing here ever read it.
    local srv = type(wp.slope) == "number" and wp.slope or nil
    local L = AA.Lidar
    local ok, s = false, nil
    if L and L.Slope then ok, s = pcall(L.Slope, L, px, py, pz, bearing) end
    local angle
    if ok and type(s) == "table" and type(s.angle) == "number" then
        angle = s.angle
    elseif srv and srv >= Steering:SlopeMax() then
        -- Our own read failed (a nil is a question, not a no): the server's number
        -- answers it when it says steep.
        angle = srv
    else
        AA.Log:Debug("Steering",
            "not closing on waypoint %d (%.0f yd off) for %.0f s: the ground ahead cannot be read.",
            self._index, d, NODE_STALL_S)
        return false
    end
    local limit = Steering:SlopeMax()
    if angle < limit then
        AA.Log:Debug("Steering",
            "not closing on waypoint %d (%.0f yd off) for %.0f s: the ground ahead climbs "
            .. "%.0f deg, under the %.0f limit, so not the slope.", self._index, d, NODE_STALL_S, angle, limit)
        return false
    end
    slopeNote("stalled", angle, now)
    do  -- issue 6: two steep stalls here -> the next plan asks for a lower max_climb
        local g = self._goal or (self._points and self._points[#self._points])
        if g and AA.Nav and AA.Nav.NoteSteepStall then
            pcall(AA.Nav.NoteSteepStall, AA.Nav, g, px, py)
            -- The server says the same: a face over STEEP_SURE degrees is not
            -- worth waiting for a second stall to believe.
            if srv and srv >= STEEP_SURE then pcall(AA.Nav.NoteSteepStall, AA.Nav, g, px, py) end
        end
        -- GitHub #26 (impossible jumps): the line a tester sends with the report.
        -- Debug only, once per 5 s; behaviour is unchanged.
        if (now - (self._steepSaidAt or -1e9)) >= 5 then
            self._steepSaidAt = now
            local mc
            pcall(function() mc = AA.Nav.SteepLimit(AA.Nav._steep, g and g.x, g and g.y, now, true) end)
            AA.Log:Debug("Steering", "steep stall: at (%.1f, %.1f, %.1f) the ground ahead climbs %.0f deg "
                .. "(server slope %s), target %s, max_climb %s.", px, py, pz, angle, srv and string.format("%.0f", srv) or "?",
                g and string.format("(%.0f, %.0f)", g.x or 0, g.y or 0) or "?", mc and tostring(mc) or "default")
        end
    end
    return self:_goAround(now, px, py, pz, bearing, string.format(
        "not closing on waypoint %d: the ground ahead climbs %.0f deg", self._index, angle))
end

-- === SKIP AHEAD BEFORE FIGHTING THE WAYPOINT (2026-10-08) ================
--
-- Owner: "if we cant navigate to node 1, can we get to node 2? node 3? node 4?
-- just to keep pathing smooth and not running at a single node looking
-- botish... stuck on terrain.. or a wall.. or an object...."
--
-- Everything that noticed a stall so far answered it by fighting for the SAME
-- waypoint: jump at it, jiggle at it, turn round and ask for a new corridor to
-- it. A person who clips a rock on the way to a corner does none of that; they
-- carry on to the next bit of path they can see. So before any of it, look at
-- the next SKIP_AHEAD waypoints and take the NEAREST-INDEX one the character
-- can walk straight to from where it stands. Same Follow, same route, no
-- request: only self._index moves.
--
-- WHO ASKS. _nodeStall, at the first SKIP_STALL_S of not closing on the
-- waypoint (its own clock, read a second earlier than it acts on the slope);
-- _blockedAhead and _hurdleAhead, at the moment each would have turned round
-- and re-routed. Nothing asks while the character is making ground.
--
-- WHAT "CAN WALK STRAIGHT TO" MEANS -- every one of these must say yes, and a
-- reader that is missing or cannot say is a NO (a nil is a question):
--   * Lidar:ChaseClear -- within cfg.REJOIN_AHEAD in 2D, on the same level
--     (its own 3 yd rule), ankle AND chest traces clear. The rule a combat
--     chase already drives straight on; called, not copied.
--   * AA.WaterDepthAt every SKIP_SAMPLE_YD of the line, against
--     AA.WadeDepthMax: nothing deeper than the character can stand in.
--   * Lidar:Slope over every hop of the line: no stretch at or over the limit
--     _nodeStall refuses (Steering:SlopeMax(), the user's setting), up OR down --
--     a drop is a slope too -- and every ray landed.
-- TraceLine unavailable: no skip at all.
--
-- WHAT IS NEVER SKIPPED OVER. A waypoint flagged offmesh, door or narrow is on
-- the route for a reason a straight line cannot see, so the scan may stop AT
-- one and never passes one (the current waypoint included). The last waypoint
-- can be skipped TO; the index never goes past it, so arrival is judged where
-- it always was. A stretch that turns more than SKIP_TURN_MAX degrees in total
-- is a switchback, and the clear line across a switchback is usually a drop.
-- And not across an aggro ring this leg's route was sent round (see
-- skipCrossesRing).
--
-- BOUNDS. SKIP_PER_WINDOW in any SKIP_WINDOW_S -- a FILE-LOCAL clock, for the
-- reason cfg.BLOCK_COOLDOWN_S gives: callers re-issue Follow on every failure
-- -- and SKIP_PER_ROUTE per waypoint list. A skip that then fails to close is
-- a FAILED skip and that pair is not tried again on this list. Past any of
-- them, or with nothing clear, this answers false and the caller does exactly
-- what it did before this existed.
--
-- IT DOES NOT TOUCH THE STUCK CLOCK. A skip that frees the character shows up
-- as movement and resets the ladder the ordinary way; one that does not leaves
-- cfg.STUCK_S running from where it was, and once the ladder has started
-- (_stuckAttempts > 0) the feet are the ladder's.
--
-- corridor_width is NOT read. Nothing in aa/ treats a width as narrow, and it
-- cannot start here: a funnel corner is a vertex on the corridor's boundary
-- and reads 0.0 by construction ([NAV-28.5]), so a width test would refuse
-- every real corner. The server's own `narrow` flag is the signal.
local SKIP_AHEAD      = 4      -- waypoints looked at beyond the current one
local SKIP_TURN_MAX   = 100    -- degrees the skipped stretch may turn in total
local SKIP_SAMPLE_YD  = 2.0    -- yards between water samples along the line
local SKIP_WINDOW_S   = 10
local SKIP_PER_WINDOW = 3
local SKIP_PER_ROUTE  = 8
local skipTimes = {}           -- when the last few skips were taken

-- === WALK ROUND A GAME OBJECT THE ROUTE STILL CROSSES (2026-10-20) ======
--
-- Owner: "we need to avoid all objects!?". The route request carries every
-- spawned object's footprint (AA.Obstacles, `obstacles`) and the server bends
-- its batches round them -- but an older server ignores the key, a footprint
-- can appear after the route was asked (the object manager fills in as we
-- walk), and the server leaves a side it could not bend as it was. So at 5 Hz
-- the next OBJ_LOOK_YD of the route is tested against the footprints round us;
-- one the route walks into gets the route spliced round it here: tangent, arc,
-- tangent (AA.Obstacles.Detour), the shorter side whose every new leg a
-- chest-height trace finds open. Neither side open: left alone, said once --
-- the stuck ladder, which now blames objects, is behind it.
--
-- Never round the object we are walking TO (the goal inside its circle), never
-- across a door / off-mesh / narrow waypoint, at most OBJ_SPLICE_MAX splices
-- per waypoint list and one per object.
local OBJ_LOOK_YD = 12
local OBJ_LOOK_S = 0.2
local OBJ_SPLICE_MAX = 6
local OBJ_HIT_SHRINK = 0.9      -- a route grazing the outer tenth is the way round working
Steering.OBJ_LOOK_YD = OBJ_LOOK_YD

local function objFirstHit(ax, ay, bx, by, list, O)
    local best, bestT
    for i = 1, #list do
        local o = list[i]
        local r = o.r * OBJ_HIT_SHRINK
        if dist2D(ax, ay, o.x, o.y) >= r then
            local d, t = O.SegDist(ax, ay, bx, by, o.x, o.y)
            if d < r and (not bestT or t < bestT) then best, bestT = o, t end
        end
    end
    return best
end

local function legOpen(ax, ay, az, bx, by, bz)
    local L = AA.Lidar
    if not (L and L.LosBlocked) then return true end
    if not (az and bz) then return true end
    local lift = cfg.BLOCK_TRACE_LIFT
    local ok, hit = pcall(function() return L:LosBlocked(ax, ay, az + lift, bx, by, bz + lift) end)
    if not ok then return true end
    return hit ~= true
end

-- Floor under (x, y) within OBJ_FLOOR_DROP below z? One ray straight down (flags 0x111 only).
-- No TraceLine, or no hit, is a NO. Owner, 2026-12-01, Undercity's Trade Quarter: a Guild Vault's
-- 4.1 yd footprint is wider than the walkway beside the canal, the way round was out over the
-- slime, and the chest-height check above saw nothing in the air -- the bot walked off the edge.
-- (On the module table: this file's main chunk is at Lua's 200-local limit.)
Steering.OBJ_FLOOR_DROP = 2.0
function Steering._floorUnder(x, y, z)
    local tl = native("TraceLine")
    if type(tl) ~= "function" or not (x and y and z) then return false end
    local ok, a = pcall(tl, x, y, z + 2.0, x, y, z - Steering.OBJ_FLOOR_DROP, 0x111)
    -- NilName answers the hit position, the Daemonic shim (hit, x, y, z).
    return ok and ((type(a) == "boolean" and a) or type(a) == "number") or false
end

function Steering:_objectsAhead(now, px, py, pz)
    local O = AA.Obstacles
    if not (O and O.Near and O.Detour and O.SegDist) then return false end
    if self._recover or self._replanning or self._chase or self._backoff then return false end
    if self._objLookAt and (now - self._objLookAt) < OBJ_LOOK_S then return false end
    self._objLookAt = now
    local pts, i = self._points, self._index
    if type(pts) ~= "table" or type(i) ~= "number" or i < 1 or i > #pts then return false end
    local ok, near = pcall(O.Near, O, px, py, pz, OBJ_LOOK_YD + 4, now)
    if not ok or type(near) ~= "table" or #near == 0 then return false end
    local goal = self._goal or pts[#pts]
    local list = {}
    for k = 1, #near do
        local o = near[k]
        -- The object we are walking TO is never in the way.
        local toIt = goal and type(goal.x) == "number" and dist2D(goal.x, goal.y, o.x, o.y) < o.r + 0.6
        if not toIt then list[#list + 1] = o end
    end
    if #list == 0 then return false end
    local ax, ay, az = px, py, pz
    local left = OBJ_LOOK_YD
    for k = i, #pts do
        local p = pts[k]
        if type(p) ~= "table" or type(p.x) ~= "number" then return false end
        local o = objFirstHit(ax, ay, p.x, p.y, list, O)
        if o then return self:_spliceRound(o, k, ax, ay, az, pts, now) end
        if p.offmesh or p.door or p.narrow then return false end
        left = left - dist2D(ax, ay, p.x, p.y)
        if left <= 0 then return false end
        ax, ay, az = p.x, p.y, p.z or az
    end
    return false
end

-- Replace the route's points inside circle `o`, from the leg that enters it at
-- point k (entered from a = (ax, ay, az)), by the way round. True when spliced.
function Steering:_spliceRound(o, k, ax, ay, az, pts, now)
    local O = AA.Obstacles
    local st = self._objSplice
    if not st or st.pts ~= pts then
        st = { pts = pts, done = {}, n = 0 }
        self._objSplice = st
    end
    local key = string.format("%.0f:%.0f", o.x, o.y)
    if st.done[key] or st.n >= OBJ_SPLICE_MAX then return false end
    st.done[key] = true
    -- The first point past the circle; a door or an off-mesh point inside it
    -- is not something to splice across.
    local m = k
    while m <= #pts and dist2D(pts[m].x, pts[m].y, o.x, o.y) < o.r do
        if pts[m].offmesh or pts[m].door then return false end
        m = m + 1
    end
    if m > #pts then return false end
    local b = pts[m]
    local bz = b.z or az
    local cands = {}
    for _, dir in ipairs({ 1, -1 }) do
        local okD, dp, len = pcall(O.Detour, ax, ay, b.x, b.y, o, dir, 0.3)
        if okD and type(dp) == "table" and #dp > 0 then cands[#cands + 1] = { pts = dp, len = len } end
    end
    table.sort(cands, function(x, y) return x.len < y.len end)
    -- Heights along the way round: straight from a to b by distance walked.
    local chosen
    for c = 1, #cands do
        local dp, total = cands[c].pts, cands[c].len
        local walked, lx, ly, lz = 0, ax, ay, az
        local open = true
        for j = 1, #dp do
            walked = walked + dist2D(lx, ly, dp[j].x, dp[j].y)
            local z = (az and bz) and (az + (bz - az) * math.min(1, walked / math.max(total, 0.01))) or bz
            dp[j].z = z
            if not legOpen(lx, ly, lz, dp[j].x, dp[j].y, z) then open = false break end
            -- floor under the point and under the middle of the leg to it
            local mz = (lz and z) and (lz + z) / 2 or z
            if not (Steering._floorUnder(dp[j].x, dp[j].y, z)
                    and Steering._floorUnder((lx + dp[j].x) / 2, (ly + dp[j].y) / 2, mz)) then
                open = false break
            end
            lx, ly, lz = dp[j].x, dp[j].y, z
        end
        if open and legOpen(lx, ly, lz, b.x, b.y, bz) then chosen = dp break end
    end
    local what = string.format("%s (%s, %.1f yd)", tostring(o.name or "a game object"),
        o.learned and "learned" or ("type " .. tostring(o.t)), o.r)
    if not chosen then
        AA.Log:Debug("Steering", "the route walks into %s at (%.1f, %.1f) and neither way round "
            .. "is open, carrying on.", what, o.x, o.y)
        return false
    end
    -- In place: other code holds this table (the window extension appends to it).
    for _ = k, m - 1 do table.remove(pts, k) end
    for j = #chosen, 1, -1 do
        local q = chosen[j]
        table.insert(pts, k, { x = q.x, y = q.y, z = q.z, objDetour = true })
    end
    self._index = k
    self._nodeAt = nil
    self._skip = nil
    st.n = st.n + 1
    if type(self._stats) == "table" then
        self._stats.objDetours = (self._stats.objDetours or 0) + 1
    end
    AA.Log:Debug("Steering", "routing round %s at (%.1f, %.1f): %d point(s) in place of %d.",
        what, o.x, o.y, #chosen, m - k)
    return true
end

-- Would the straight line from (px, py) to waypoint j walk into a game object's
-- footprint? (A skip must not cut back through what the route went round.)
local function skipCrossesObject(px, py, pz, pts, j)
    local O = AA.Obstacles
    if not (O and O.Near and O.SegDist) then return false end
    local ok, near = pcall(O.Near, O, px, py, pz, cfg.REJOIN_AHEAD + 4)
    if not ok or type(near) ~= "table" then return false end
    return objFirstHit(px, py, pts[j].x, pts[j].y, near, O) ~= nil
end

local function skipFlagged(p)
    return (p.offmesh or p.door or p.narrow) and true or false
end

-- THE NODE THE LEAD POINT IS WALKING TO (2026-11-22). The aim is taken from the lead point (_leadPos,
-- 0.2 s ahead: 1.4-1.75 yd at run speed), but _index only moves on when the CHARACTER reaches a node
-- -- and a humanised arrival circle is half the node spacing (Humanise:ArriveRadius, ~0.45 yd on the
-- grid router's 0.9 yd routes). So on a dense route the lead point is 2-4 nodes past _index, the
-- look-ahead starts from a node behind it, and the aim comes out 150-180 deg off for a tick: forward
-- is dropped and re-pressed. Measured live 2026-11-22 on Pal / Sham / Prie: 1.1-3.9 releases a
-- second, and the owner's "pressing W over and over" (tools/test_steering_live_stutter.lua replays
-- two of those routes). 9d4bc1667 covered a lead point one node past; this covers any number.
-- Walks on from `i` past every node the lead point has passed -- beyond it along BOTH the leg in and
-- the leg out, so a bend or a hairpin is not jumped -- never past a door / narrow / offmesh / water
-- exit node, never past the last, at most LEAD_INDEX_YD of route on. Used for the AIM only: _index,
-- arrival and everything else keep the character's own node.
do
    local LEAD_INDEX_YD = 4.0
    function Steering._leadIndex(pts, i, lx, ly)
        if type(pts) ~= "table" or type(i) ~= "number" or type(lx) ~= "number" or type(ly) ~= "number" then
            return i
        end
        local k, run = i, 0
        while k < #pts do
            local a, b = pts[k], pts[k + 1]
            if not (a and b and a.x and b.x) or skipFlagged(a) or a.waterExit then break end
            local ox, oy = b.x - a.x, b.y - a.y
            if (lx - a.x) * ox + (ly - a.y) * oy <= 0 then break end
            -- node 1 has no leg in: it is never passed here (the spin guard owns a node 1 we cannot
            -- collect; aiming on past it would walk away from an index that never moves)
            local p = pts[k - 1]
            if not (p and p.x) or (lx - a.x) * (a.x - p.x) + (ly - a.y) * (a.y - p.y) <= 0 then break end
            run = run + sqrt(ox * ox + oy * oy)
            if run > LEAD_INDEX_YD then break end
            k = k + 1
        end
        return k
    end
end

-- Is waypoint i a CORNER: the route turns more than cfg.CORNER_TURN_DEG there,
-- or the waypoint or the leg out of it is narrow / a door / off-mesh? Never the
-- final waypoint (cfg.ARRIVE_FINAL's) and never one with nothing beyond it.
local function isCorner(pts, i)
    local wp, nxt = pts[i], pts[i + 1]
    if not (wp and nxt) then return false end
    if skipFlagged(wp) or skipFlagged(nxt) then return true end
    local a = pts[i - 1]
    if not a then return false end
    local d1x, d1y, d2x, d2y = wp.x - a.x, wp.y - a.y, nxt.x - wp.x, nxt.y - wp.y
    if (d1x * d1x + d1y * d1y) < 1e-4 or (d2x * d2x + d2y * d2y) < 1e-4 then return false end
    local turn = abs(angleDelta(atan2(d1y, d1x), atan2(d2y, d2x)))
    return math.deg(turn) > cfg.CORNER_TURN_DEG
end

-- The arrival radius at a corner: cfg.ARRIVE_CORNER, smaller above
-- cfg.CORNER_SPEED_REF yd/s (a mount covers the radius in a tick), never under
-- cfg.ARRIVE_CORNER_MIN. An unreadable speed is the reference speed: a nil is
-- a question, and the answer is the unscaled radius.
local cornerRadius
do
    -- (hoisted, not a fresh closure per call; the compare stays inside the pcall)
    local function speedScaled(r)
        local v = GetUnitSpeed and GetUnitSpeed("player")
        local spd = AA.UnwrapNum and AA.UnwrapNum(v) or tonumber(v)
        if type(spd) == "number" and spd > cfg.CORNER_SPEED_REF then
            return r * cfg.CORNER_SPEED_REF / spd
        end
        return r
    end
    cornerRadius = function()
        local r = cfg.ARRIVE_CORNER
        local ok, rr = pcall(speedScaled, r)
        if ok then r = rr end
        if r < cfg.ARRIVE_CORNER_MIN then r = cfg.ARRIVE_CORNER_MIN end
        return r
    end
end

-- The arrival radius the advance loop in _tick starts from: cfg.ARRIVE_FINAL for
-- the final waypoint, else a humanised character's per-waypoint radius
-- (AA.Humanise:ArriveRadius, drawn once and cached on the waypoint) or
-- cfg.ARRIVE. A corner, a door / narrow / offmesh waypoint and a water exit get
-- cfg.ARRIVE, so the corner rule after it shrinks them exactly as before.
-- Neutral (retail, nav.humanise off, no readable id): cfg.ARRIVE, nothing drawn.
-- Spacing is the distance to the nearer neighbour; unknown, Humanise's 2 yd.
local function arriveRadius(pts, i, wp, final)
    if final then
        -- Stop somewhere inside a band instead of on the exact same disc every
        -- time. Rolled once per waypoint and cached on it so the goal does not
        -- move under the driver mid-approach.
        if not humStyled() then return cfg.ARRIVE_FINAL end   -- not humanised: the exact disc, as today
        if type(wp._fr) == "number" then return wp._fr end
        -- 1.1 .. ARRIVE_FINAL, never above it: _exhausted judges the END of a route
        -- against ARRIVE_FINAL (or the caller's arriveWithin, never smaller), so a
        -- radius over it consumes the last waypoint and then reports "path exhausted,
        -- N yd short" -- a false failure. (The friend's patch drew 1.1-2.1.)
        local r = cfg.ARRIVE_FINAL * (1 - privRand() * cfg.ARRIVE_FINAL_SPREAD)
        if r < 1.1 then r = 1.1 elseif r > cfg.ARRIVE_FINAL then r = cfg.ARRIVE_FINAL end
        wp._fr = r
        return r
    end
    local h = AA.Humanise
    if not (h and h.ArriveRadius) or wp.waterExit then return cfg.ARRIVE end
    local e = wp.edge_dist
    if type(e) ~= "number" or e <= 0 then return cfg.ARRIVE end
    local sp
    local a, b = pts[i - 1], pts[i + 1]
    if a and a.x and a.y then sp = dist2D(a.x, a.y, wp.x, wp.y) end
    if b and b.x and b.y then
        local d = dist2D(wp.x, wp.y, b.x, b.y)
        if not sp or d < sp then sp = d end
    end
    if sp and sp < 0.01 then sp = nil end
    local flagged = skipFlagged(wp) or (i > 1 and isCorner(pts, i))
        or (b ~= nil and skipFlagged(b))
    local ok, r = pcall(h.ArriveRadius, h, wp, sp, flagged)
    if ok and type(r) == "number" and r > 0 then return r end
    return cfg.ARRIVE
end
Steering._arriveRadius = arriveRadius

-- Degrees the route turns through between arriving at waypoint i and arriving
-- at waypoint j. The heading INTO i is the route's own (i-1 -> i); with no
-- such segment, the character's.
local function skipTurn(pts, i, j, px, py)
    local ax, ay = px, py
    if i > 1 then ax, ay = pts[i - 1].x, pts[i - 1].y end
    local total, heading = 0, nil
    for k = i, j do
        local dx, dy = pts[k].x - ax, pts[k].y - ay
        if (dx * dx + dy * dy) > 1e-4 then
            local h = atan2(dy, dx)
            if heading then total = total + abs(angleDelta(heading, h)) end
            heading, ax, ay = h, pts[k].x, pts[k].y
        end
    end
    return total * 180 / pi
end

-- Water and slope along the straight line to `wp`, `d` yards away. True only
-- when every reader answered and none refused.
local function skipGroundClear(L, px, py, pz, wp, d)
    local depthAt, wadeMax = AA.WaterDepthAt, AA.WadeDepthMax
    local run, steps = tonumber(L.SLOPE_RUN), tonumber(L.SLOPE_STEPS)
    if not (depthAt and wadeMax and L.Slope and run and run > 0 and steps) then return false end
    if d < 0.01 then return false end
    local okW, wade = pcall(wadeMax)
    wade = okW and tonumber(wade) or nil
    if not wade then return false end
    local ux, uy, uz = (wp.x - px) / d, (wp.y - py) / d, (wp.z - pz) / d

    for k = 1, math.ceil(d / SKIP_SAMPLE_YD) do
        local s = math.min(k * SKIP_SAMPLE_YD, d)
        local ok, depth = pcall(depthAt, px + ux * s, py + uy * s, pz + uz * s)
        if not ok or type(depth) ~= "number" or depth > wade then return false end
    end

    -- Hop by hop, each starting on the ground the last one measured. The last
    -- hop is pulled back so that it ends AT the waypoint rather than beyond it.
    local limit = Steering:SlopeMax()
    local bearing = atan2(wp.y - py, wp.x - px)
    local z = pz
    for k = 0, math.max(1, math.ceil(d / run)) - 1 do
        local s = math.min(k * run, math.max(0, d - run))
        local ok, sl = pcall(L.Slope, L, px + ux * s, py + uy * s, z, bearing)
        if not ok or type(sl) ~= "table" or type(sl.angle) ~= "number" or sl.n ~= steps then
            return false
        end
        if abs(sl.angle) >= limit then return false end
        z = z + (tonumber(sl.rise) or 0)
    end
    return true
end

-- Would the straight line to waypoint j cross an aggro ring this leg's route
-- was sent ROUND? AA.Navigation._avoid.sent is what the server was told (guid
-- and where the mob stood); the ring itself, with its radius, is read as it is
-- now. A ring the route itself passes through is not one it went round.
-- Anything unreadable answers false: the skip is a few yards.
local function skipCrossesRing(px, py, pts, i, j)
    local N, A = AA.Navigation, AA.Aggro
    local sent = type(N) == "table" and type(N._avoid) == "table" and N._avoid.sent or nil
    if not (type(sent) == "table" and #sent > 0 and type(A) == "table"
            and A.SegmentHits and N._avoidRings) then
        return false
    end
    local ok, rings = pcall(N._avoidRings, N)
    if not ok or type(rings) ~= "table" then return false end
    local moved = type(N.AVOID) == "table" and tonumber(N.AVOID.MOVED_YD) or nil
    local known
    for r = 1, #rings do
        local g = rings[r]
        if type(g) == "table" and type(g.x) == "number" and type(g.y) == "number" then
            for s = 1, #sent do
                local e = sent[s]
                local same = false
                if g.guid ~= nil and e.guid ~= nil then
                    same = (g.guid == e.guid)
                elseif moved and type(e.x) == "number" and type(e.y) == "number" then
                    same = dist2D(g.x, g.y, e.x, e.y) <= moved
                end
                if same then
                    known = known or {}
                    known[#known + 1] = g
                    break
                end
            end
        end
    end
    if not known then return false end
    local ok2, hits = pcall(A.SegmentHits, px, py, pts[j].x, pts[j].y, known)
    if not ok2 or type(hits) ~= "table" then return false end
    for h = 1, #hits do
        local one = { hits[h] }
        local ax, ay, onRoute = px, py, false
        for k = i, j do
            local ok3, rh = pcall(A.SegmentHits, ax, ay, pts[k].x, pts[k].y, one)
            if ok3 and type(rh) == "table" and rh[1] then onRoute = true break end
            ax, ay = pts[k].x, pts[k].y
        end
        if not onRoute then return true end
    end
    return false
end

-- True when the index was moved on. `why` is the caller's half of the log line.
function Steering:_skipAhead(now, px, py, pz, why)
    local pts = self._points
    if not self._active or self._chase or type(pts) ~= "table" or not (px and pz) then return false end
    -- Somebody else has the feet.
    if self._recover or self._replanning or self._extending or self._yielded then return false end
    if (self._stuckAttempts or 0) > 0 then return false end
    if self._hurdleAt and (now - self._hurdleAt) < HURDLE_COOLDOWN_S then return false end
    if self._sidestepUntil and now < self._sidestepUntil then return false end
    if AA.SafeBool(false, IsSwimming) or AA.SafeBool(false, IsFlying) then return false end
    if IsFalling and AA.SafeBool(false, IsFalling) then return false end
    local busy = false
    pcall(function()
        busy = (AA.IsSwimming and AA.IsSwimming() and true)
            or (AA.IsOnTaxi and AA.IsOnTaxi("player") and true) or false
    end)
    if busy then return false end

    local L = AA.Lidar
    if not (L and L.ChaseClear and L.Available and L:Available()) then return false end

    local i, n = self._index, #pts
    if type(i) ~= "number" or i < 1 or i >= n then return false end

    -- Per waypoint LIST: a replan or a new window is a new list.
    local st = self._skip
    if not st or st.pts ~= pts then
        st = { pts = pts, n = 0, failed = {} }
        self._skip = st
    end
    -- Still on the waypoint the last skip chose, and asked again: it did not
    -- close. That pair is spent.
    if st.to == i and st.from then
        st.failed[st.from * 100000 + st.to] = true
        self._stats.skipsFailed = (self._stats.skipsFailed or 0) + 1
        AA.Log:Debug("Steering", "the skip %d -> %d did not close, not tried again on this route.",
            st.from, st.to)
    end
    st.to, st.from = nil, nil

    if st.n >= SKIP_PER_ROUTE then return false end
    for k = #skipTimes, 1, -1 do
        if (now - skipTimes[k]) >= SKIP_WINDOW_S then table.remove(skipTimes, k) end
    end
    if #skipTimes >= SKIP_PER_WINDOW then return false end

    local cur = pts[i]
    if skipFlagged(cur) then return false end
    local along = dist2D(px, py, cur.x, cur.y)
    for j = i + 1, math.min(i + SKIP_AHEAD, n) do
        local c = pts[j]
        along = along + dist2D(pts[j - 1].x, pts[j - 1].y, c.x, c.y)
        if along > cfg.REJOIN_AHEAD then break end
        -- Only ever grows with j: past the limit, every later one is too.
        if skipTurn(pts, i, j, px, py) > SKIP_TURN_MAX then break end
        if type(c.z) == "number" and not st.failed[i * 100000 + j] then
            local okC, clear = pcall(L.ChaseClear, L, px, py, pz, c.x, c.y, c.z, cfg.REJOIN_AHEAD)
            if okC and clear == true and not skipCrossesRing(px, py, pts, i, j)
                and not skipCrossesObject(px, py, pz, pts, j) then
                local d = dist2D(px, py, c.x, c.y)
                if skipGroundClear(L, px, py, pz, c, d) then
                    st.n, st.from, st.to = st.n + 1, i, j
                    skipTimes[#skipTimes + 1] = now
                    self._stats.skips = (self._stats.skips or 0) + 1
                    self._index = j
                    -- A new waypoint, a new not-closing clock. The stuck clock
                    -- is deliberately left alone.
                    self._nodeAt = nil
                    self._blockedSince, self._blockPx, self._blockPy = nil, nil, nil
                    AA.Log:Debug("Steering", "skipped waypoint %d -> %d: %s, clear line %.0f yd",
                        i, j, tostring(why), d)
                    return true
                end
            end
        end
        if skipFlagged(c) then break end
    end
    return false
end

-- === TURN KEYS, FOR OUTSIDE CALLERS ======================================
--
-- AA.Facing needs to hold a turn key to swing onto an attacker, and it must NOT
-- reach into _held to do it. Two owners of the key state is exactly the failure
-- this module is built to prevent: whoever writes _held last wins, and the loser
-- leaves a key physically down with nothing tracking it. So the turn pair is
-- published as a narrow pair of methods that go through the same bookkeeping as
-- everything else.
--
-- Deliberately NOT routed through _reconcile: that function owns the FULL key
-- set and would release forward/strafe as a side effect of a turn request,
-- stopping the character mid-path. This touches only the one key it is asked
-- about, so a turn can happen while a Follow is still driving forward.
function Steering:HoldTurn(dir)
    local key = (dir == "left" and "turnLeft") or (dir == "right" and "turnRight") or nil
    local other = (key == "turnLeft") and "turnRight" or "turnLeft"
    if self._held[other] then
        self._held[other] = false
        press(KEYS[other][2])
    end
    if not key then return end
    if not self._held[key] then
        self._held[key] = true
        press(KEYS[key][1])
    end
end

function Steering:ReleaseTurn()
    for _, key in ipairs({ "turnLeft", "turnRight" }) do
        if self._held[key] then
            self._held[key] = false
            press(KEYS[key][2])
        end
    end
end

function Steering:IsTurning()
    return (self._held.turnLeft or self._held.turnRight) and true or false
end

-- Unconditional. Sends every stop regardless of what we think is held, because
-- the failure we are guarding against is our belief being wrong.
function Steering:ReleaseAll()
    for key, pair in pairs(KEYS) do
        self._held[key] = false
        press(pair[2])
    end
    press("StopAutoRun")
    -- In water an ascend may be down (a jump press there is "start ascending"
    -- and stays held): let go of it too (aa/systems/water.lua owns it).
    if AA.IsSwimming and AA.IsSwimming() then
        if AA.Water and AA.Water.ReleaseAscend then
            pcall(AA.Water.ReleaseAscend, AA.Water)
        else
            press("AscendStop")
        end
    end
end

-- === EXTERNAL GATES ======================================================
--
-- Each condition can block steering. Guard engine reads because AA.Engine may
-- be incomplete when its gate is off. A stun, fear or other control effect
-- blocks facing, while a root still permits turning. Match bot_move.lua's
-- selfCCd check and treat unreadable state as unfrozen. Hoist the reads
-- out of the per-tick closure.
do
local function readFrozen(p) return (p.cc or p.stunned or p.feared) and true or false end
local function unitIsGhost() return UnitIsGhost("player") end
local function unitIsDead() return UnitIsDead("player") end
function Steering:_facingFrozen()
    if self:_blockedBy() then return true end
    local p = AA.Engine and AA.Engine.player
    if not p then return false end
    local frozen = false
    local okF, f = pcall(readFrozen, p)
    if okF then frozen = f end
    return frozen
end

function Steering:_blockedBy()
    if AA.paused then return "paused" end
    local LN = AA.Engine
    if LN then
        if LN.movementLocked then return "movementLocked" end
        if LN.facingBlocked then return "facingBlocked" end
    end
    -- The PLAYER is steering with right-mouse (aa/systems/face_owner.lua):
    -- every facing write would fight the mouse, so let go and keep the route.
    local FO = AA.FaceOwner
    if FO and FO.PlayerSteering and FO.PlayerSteering() then return "player steering" end
    -- Same correction as aa/systems/click_to_move.lua: UnitIsDeadOrGhost is TRUE
    -- for a released GHOST, and a ghost running back to its corpse must be able
    -- to walk. Only a corpse (dead, not released) is genuinely immobile.
    local isGhost = AA.SafeBool(false, unitIsGhost)
    if (not isGhost) and AA.SafeBool(false, unitIsDead) then
        return "dead"
    end
    -- A HARD CAST IN FLIGHT HOLDS THE FEET (Forever; owner: "when casting, dont
    -- move"). The framework refuses to START a cast-time spell or channel while
    -- moving, but nothing stopped the walk from resuming the next tick and
    -- cancelling it. Bounded: a cast flag that never clears (CAST_HOLD_MAX s)
    -- must not freeze the character -- the lesson of issue 40.
    if self:_castHold() then return "casting" end
    return nil
end

-- The bound now lives with the predicate (AA.CastHold, aa/classic/framework.lua):
-- keyed to the cast's own end time, 15 s at most when that does not read, and
-- stamped per cast. The old stamp here was only cleared on a tick that read "not
-- casting", so a cast that ended while Steering was stopped or blocked for some
-- other reason left it behind and the NEXT cast was not held at all.
function Steering:_castHold()
    local f = AA.CastHold
    if type(f) ~= "function" then return false end
    local ok, r = pcall(f)
    return ok and r == true
end
end   -- the gates' hoisted reads

-- === THE TICK ============================================================

-- === COMBAT WIGGLE =======================================================
--
-- Melee movement can alternate strafe direction during combat.
--
-- They did, and this is their cadence: alternate strafe direction on a random
-- 0.2-0.6s interval (bg/bg-bot.lua JiggleMovement, `math.random() * 0.4 + 0.2`).
-- The randomness is not decoration -- a fixed strafe cadence is a signature.
--
-- Stuck recovery stops when a melee character is already in range. Combat
-- wiggle uses that in-range state to strafe while engaged.
--
-- *** IT MUST NEVER RUN WHILE CASTING. *** Strafing is movement and movement
-- cancels a cast-time spell. That would be catastrophic on a caster -- every
-- Frostbolt clipped by our own footwork -- and _blockedBy does NOT reliably
-- catch it: it only sees LN.movementLocked, which is the engine's flag and is
-- not set for casts our own rotation starts. So the check is explicit and local.
local WIGGLE_MIN, WIGGLE_MAX = 0.2, 0.6

-- Minimum seconds between fan scans while deflecting around an obstacle. The
-- scan is the expensive call (a full ray fan, two rays per bearing) and it is
-- what froze the client when the healer brain fired it unthrottled. Chosen so a
-- deflection re-evaluates several times while walking past a pillar, but a long
-- obstructed run cannot turn into a scan-per-tick.
local DEFLECT_EVERY = 0.4
-- How often the cheap "is the line to the goal clear" test runs. _chaseTick is a
-- 50Hz loop, so an unthrottled check would be 100 traces/sec on its own to learn
-- something that changes slowly. The answer is cached between checks.
local LOS_EVERY = 0.1
-- Chase-path stuck detection. Shorter than the Follow ladder's STUCK_S (2.5s)
-- because a chase target is MOVING: two and a half seconds pinned against a
-- coffin while the enemy walks away is the whole game. Two jumps before escalating
-- -- one clears a kerb or a step, two covers a mistimed first attempt, and beyond
-- that jumping is not the answer and the full ladder should strafe instead.
local CHASE_STUCK_S = 1.2
local CHASE_JUMPS   = 2
-- PRESSED AGAINST THE TARGET IS NOT STUCK (2026-10-19). A melee chase asked to
-- stop at 1 yd cannot get nearer than the two bodies allow (~1.5-2 yd), so on
-- the Ridgeshade Lurkers it read "not moving" at 1-2 yd, jumped twice, handed
-- to the ladder, and did it again for 12 s -- through the fight and the loot.
-- Within CHASE_BODY_YD of the chase point nothing it can jump is in the way.
local CHASE_BODY_YD = 2.5

-- Deadzone in degrees for a face target `d` yards away. See the NEAR_* block.
-- d nil (an angle-only caller with no distance) keeps the tight default, so this
-- can never loosen tracking for a caller that did not opt in.
-- Owner-tunable overrides (Settings -> Safety -> Humaniser). Read at CALL time,
-- not captured, so a slider takes effect immediately with no reload. Falls back
-- to the shipped cfg value whenever the setting is absent or nonsense, so an
-- untouched install behaves exactly as before.
local function tunable(key, fallback)
    local v = AA.Config and Steering._cfgTick("safety." .. key)   -- once per tick (_cfgTick)
    v = tonumber(v)
    if not v or v <= 0 then return fallback end
    return v
end

local function nearDeadzone() return tunable("near_deadzone", cfg.NEAR_DEADZONE) end
local function baseTurnRate() return tunable("turn_rate", cfg.TURN_RATE) end

-- The per-session +/-20% "personality" is kept, but as a STORED MULTIPLIER
-- rather than a stored rate. Caching the finished rate (the old
-- `self._turnRate = self._turnRate or ...`) meant a slider change could not take
-- effect until a reload -- i.e. the control would look inert, which is exactly
-- the placebo-toggle failure this tab is meant to avoid.
--
-- A humanised character (aa/systems/humanise.lua, classic_beta) has its OWN
-- rate multiplier, the same every session: it REPLACES the random draw (never
-- multiplies it). Neutral answers nil and the draw below runs exactly as before.
-- For a humanised character the sustained yaw also WANDERS (a fixed 240 deg/s, or
-- one roll per follow, gives every turn the same angular velocity; real
-- mouse-look does not): a target multiplier re-rolled every 0.4-1.2 s and eased
-- toward, from the private stream. It replaces the per-session draw; the style
-- multiplier stays. Neutral (retail, setting off) never reaches it.
local TW = { MIN = 0.70, MAX = 1.10, TAU = 0.35 }

local function turnRateNow(self)
    local base = baseTurnRate()
    local h = AA.Humanise
    local styled = false
    if h and h.TurnRateScale then
        local ok, s = pcall(h.TurnRateScale, h)
        if ok and type(s) == "number" and s > 0 then base = base * s; styled = true end
    end
    if not styled then
        self._turnJitter = self._turnJitter or (0.8 + math.random() * 0.4)
        return base * self._turnJitter
    end

    local now = (GetTime and GetTime()) or 0
    local target = self._turnScaleTarget
    if not target or (now - (self._turnScaleAt or 0)) > (self._turnScaleHold or 0) then
        target = TW.MIN + privRand() * (TW.MAX - TW.MIN)
        self._turnScaleTarget = target
        self._turnScaleHold = 0.4 + privRand() * 0.8
        self._turnScaleAt = now
    end

    local cur = self._turnScale
    if cur == nil then
        cur = target
    else
        local dt = now - (self._turnScaleStepAt or now)
        if dt < 0 then dt = 0 elseif dt > 0.1 then dt = 0.1 end
        cur = cur + (target - cur) * (dt / TW.TAU)
    end
    self._turnScale = cur
    self._turnScaleStepAt = now
    -- Keep the realised yaw inside a plausible mouse-look band even when the
    -- style multiplier and the wander stack.
    if cur < 0.60 then cur = 0.60 elseif cur > 1.15 then cur = 1.15 end
    return base * cur
end

local function deadzoneFor(d)
    local near = nearDeadzone()
    if type(d) ~= "number" or d >= cfg.NEAR_YD then return cfg.TURN_DEADZONE end
    if d <= cfg.NEAR_TIGHT_YD then return near end
    local t = (cfg.NEAR_YD - d) / (cfg.NEAR_YD - cfg.NEAR_TIGHT_YD)
    return cfg.TURN_DEADZONE + (near - cfg.TURN_DEADZONE) * t
end

-- === STEER AT THE ROUTE, NOT AT THE NEXT DOT (2026-10-10) ================
--
-- Owner: "the bot doesn't sync with the direction of our path, so it clicks A,
-- overshoots the angle of pathing, clicks D, overshoots, rinse repeat".
--
-- No turn key is involved -- a Follow turns with SetPlayerFacing and always
-- has. What overshot was the AIM. The heading wanted was the bearing to the
-- CURRENT waypoint, which is 2-4 yd away (2 yd spacing, cfg.ARRIVE 2.0), and
-- nothing was done until it was cfg.TURN_DEADZONE (8 deg) off; then the flick
-- band (900 deg/s, 15-18 deg a tick) put the character exactly on it in one
-- frame. Pointing at a dot 3 yd ahead from beside the line means pointing
-- ACROSS the line, so the character crossed it, the next dot came up 8 deg off
-- on the other side, and it snapped back. Simulated on a dead straight route
-- (tools/test_steering_track.lua) that never ends: 354 deg, 2 deg, 354 deg,
-- 2 deg, an 8 degree snap every 0.5-1.2 s for as long as the route lasts.
--
-- Three changes, all for a Follow only (chase, face-point and the recovery
-- turn keep their own code):
--
--   1. THE AIM IS A POINT cfg.LOOK_AHEAD YARDS ALONG THE ROUTE (lookAhead).
--      It never reaches past the last waypoint, never past or onto a leg that
--      ends at an offmesh / door / narrow waypoint (those are walked dot to
--      dot as before), and never so far round a bend that the straight line to
--      it misses a waypoint by more than cfg.LOOK_CUT.
--   2. A SMALL SIDEWAYS ERROR IS LEFT ALONE (aimBearing). The bearing is taken
--      from the character moved up to cfg.TRACK_DEAD yards toward the route,
--      so inside that band the heading wanted is the route's own direction.
--   3. THE TURN IS EASED AND LANDS EXACTLY (Steering:_followTurn).
--
-- chordClear starts at pts[i - 1] on purpose. A waypoint counts as reached
-- 2 yd early, so the corner just "reached" is normally still AHEAD of the
-- character; dropping it from the test the moment the index moved on let the
-- aim swing 20 degrees at once and the character cut 0.85 yd inside a 45
-- degree bend. A waypoint behind the character (t <= 0) has nothing to say.
local function chordClear(pts, i, k, px, py, cx, cy, cut)
    local lim = cut or cfg.LOOK_CUT
    local dx, dy = cx - px, cy - py
    local len2 = dx * dx + dy * dy
    if len2 < 1e-6 then return true end
    -- With a humanised inside line's wider cut, one waypoint further back too:
    -- the corner it cut is still near, and dropping it the moment the index
    -- moved let the aim jump on round the bend (a fresh correction each time).
    local j0 = (i > 1) and (i - 1) or i
    if cut and j0 > 1 then j0 = j0 - 1 end
    for j = j0, k do
        local p = pts[j]
        local t = ((p.x - px) * dx + (p.y - py) * dy) / len2
        if t > 0 then
            if t > 1 then t = 1 end
            if dist2D(p.x, p.y, px + dx * t, py + dy * t) > lim then return false end
        end
    end
    return true
end

-- cfg.LOOK_AHEAD, scaled by a humanised character's look_ahead_scale
-- (AA.Humanise:LookAhead). Neutral, or no module: cfg.LOOK_AHEAD itself.
local function lookAheadYd()
    local h = AA.Humanise
    if h and h.LookAhead then
        local ok, v = pcall(h.LookAhead, h, cfg.LOOK_AHEAD)
        if ok and type(v) == "number" and v > 0 then return v end
    end
    return cfg.LOOK_AHEAD
end

local function lookAhead(pts, i, px, py, cut)
    local wp = pts[i]
    local ax, ay = wp.x, wp.y
    local budget = lookAheadYd() - dist2D(px, py, ax, ay)
    local k = i
    while budget > 0 and k < #pts do
        local a, b = pts[k], pts[k + 1]
        if skipFlagged(a) or skipFlagged(b) then break end
        local seg = dist2D(a.x, a.y, b.x, b.y)
        if seg >= 0.01 then
            local t = (budget >= seg) and 1 or (budget / seg)
            local dx, dy = b.x - a.x, b.y - a.y
            if not chordClear(pts, i, k, px, py, a.x + dx * t, a.y + dy * t, cut) then
                -- As far along this leg as the corner allows. t = 0 is the
                -- corner itself, which the previous leg already cleared.
                local lo, hi = 0, t
                for _ = 1, 6 do
                    local mid = (lo + hi) / 2
                    if chordClear(pts, i, k, px, py, a.x + dx * mid, a.y + dy * mid, cut) then
                        lo = mid
                    else
                        hi = mid
                    end
                end
                return a.x + dx * lo, a.y + dy * lo
            end
            ax, ay = a.x + dx * t, a.y + dy * t
            if t < 1 then break end
            budget = budget - seg
        end
        k = k + 1
    end
    return ax, ay
end

-- The heading a Follow wants while walking to pts[i]. Radians, 0..2pi.
-- `lat` (yards, optional; humanised wobble only) moves the line and the aim
-- point that far to the LEFT of the current leg: where the heading wobble has
-- carried the character, so it is not steered back out (_wobbleFor). nil or 0:
-- exactly the bearing it always was.
-- `cut` (yards, optional; the humanised inside line, _insideLine) replaces
-- cfg.LOOK_CUT in lookAhead's chord test: the aim may go further round a bend,
-- so the walk turns in earlier and takes the inside of it. nil: cfg.LOOK_CUT.
local function aimBearing(pts, i, px, py, lat, cut)
    local ax, ay = lookAhead(pts, i, px, py, cut)
    -- A LOOK-AHEAD BEHIND US IS RE-TAKEN FROM THE ROUTE (2026-11-21). The aim is taken from the lead
    -- point (_leadPos, ~1.5 yd ahead at run speed) while a waypoint is ticked off only within ~0.5 yd,
    -- and the server's routes put one every 0.5-1 yd. For the last tick before a waypoint the lead
    -- point is past it; lookAhead's chord test (cfg.LOOK_CUT 0.2 yd from every waypoint on the way)
    -- then cannot clear the first leg from a point 0.3-0.8 yd off the line and falls back to the
    -- waypoint itself -- BEHIND us along the route. The aim flipped 150-179 deg for one tick, the cone
    -- dropped forward, the next tick pressed it again: the owner's "pressing W over and over",
    -- measured live as a full stop about twice a second (tools/test_steering_aim_lead.lua replays one
    -- such tick). Only that case changes: the look-ahead is taken again from our foot on the current
    -- leg's line (within cfg.LOOK_FROM_LINE of it), the corner test still against the route. Every
    -- look-ahead that is not behind us -- corners lining up on purpose included -- is as it was.
    if i > 1 then
        local a, b = pts[i - 1], pts[i]
        local dx, dy = b.x - a.x, b.y - a.y
        local len2 = dx * dx + dy * dy
        -- the look-ahead points back along the leg AND the lead point has passed waypoint i (the
        -- mechanism above); a waypoint behind us for any other reason (an overshoot, a new window)
        -- is still turned back to, as before
        -- Only on a DENSE leg (under cfg.LOOK_DENSE_LEG): the mechanism needs waypoints closer
        -- together than the lead distance, and sparse routes are left exactly as they were.
        -- AND NOT ONLY BEHIND: SIDEWAYS TOO (2026-11-22). Half a yard off a dense route the chord test
        -- (cfg.LOOK_CUT 0.2 yd) cannot clear the first node from the point we aim from either, and the
        -- look-ahead collapses onto the node level with us: the aim swung 84-95 deg sideways for a tick
        -- and forward dropped (tools/test_steering_live_stutter.lua, Prie's live route). On a dense leg
        -- a look-ahead that has COLLAPSED (onto the node, or under half LOOK_AHEAD) AND points more than
        -- ~45 deg off the leg is taken again from our foot on the leg's line. Only then: retaken on every
        -- tick it made the walk drift twice as far off the line (test_humanise_steering cross_track).
        if len2 > 1e-4 and len2 < cfg.LOOK_DENSE_LEG * cfg.LOOK_DENSE_LEG
           and ((ax - px) * dx + (ay - py) * dy < 0 and (px - b.x) * dx + (py - b.y) * dy > 0
                or ((dist2D(ax, ay, b.x, b.y) < 0.05 or dist2D(px, py, ax, ay) < 0.5 * lookAheadYd())
                    and ((ax - px) * dx + (ay - py) * dy) < 0.7 * dist2D(px, py, ax, ay) * sqrt(len2))) then
            local t = ((px - a.x) * dx + (py - a.y) * dy) / len2
            local fx, fy = a.x + dx * t, a.y + dy * t
            if dist2D(px, py, fx, fy) <= cfg.LOOK_FROM_LINE then ax, ay = lookAhead(pts, i, fx, fy, cut) end
        end
    end
    local vx, vy = px, py
    if i > 1 then
        local a, b = pts[i - 1], pts[i]
        local dx, dy = b.x - a.x, b.y - a.y
        local len2 = dx * dx + dy * dy
        if len2 > 1e-4 then
            -- The LINE, not the segment: a waypoint counts as reached 2 yd
            -- early, so the character is normally still short of this leg's
            -- start, and it is the sideways error that is wanted.
            local t = ((px - a.x) * dx + (py - a.y) * dy) / len2
            local cx, cy = a.x + dx * t, a.y + dy * t
            if lat and lat ~= 0 then
                local k = lat / sqrt(len2)
                cx, cy = cx - dy * k, cy + dx * k
                ax, ay = ax - dy * k, ay + dx * k
            end
            local off = dist2D(px, py, cx, cy)
            if off > 1e-4 then
                local s = math.min(off, cfg.TRACK_DEAD) / off
                vx, vy = px + (cx - px) * s, py + (cy - py) * s
                -- HOLD THE PATH'S HEADING (owner, 2026-11-20: "we should face the same angle as the
                -- path"). Taken from the bare position, the aim corrects the whole sideways error
                -- within one look-ahead -- with the client's ~0.2 s facing->movement delay that
                -- over-corrected into a weave. Steering.AIM_SIDE_GAIN is the share of the sideways
                -- error the heading corrects for: the heading is the route's own direction plus a
                -- gentle pull back onto the line. 1 = the old aim.
                local g = Steering.AIM_SIDE_GAIN or 1
                if g < 1 then vx, vy = cx + (vx - cx) * g, cy + (vy - cy) * g end
            end
        end
    end
    -- On top of the aim point there is no direction to take from it.
    if dist2D(vx, vy, ax, ay) < 0.05 then vx, vy = px, py end
    return atan2(ay - vy, ax - vx) % TWO_PI
end
Steering._aimBearing = aimBearing


-- One tick of turning toward a Follow's heading. `delta` is signed radians,
-- `degrees` its size, `dt` the seconds since the last tick.
--
-- A correction STARTS above cfg.FOLLOW_START, and once started keeps acting on
-- anything over cfg.FOLLOW_STEP_MIN until cfg.FOLLOW_SETTLE_S has passed with
-- nothing to do; then it puts the heading exactly on the bearing and stops.
-- Every step is rate-limited (the session turn rate, eased down to a third as
-- the error closes) and never larger than the error, so it cannot overshoot.
-- It does not turn back the other way within cfg.REVERSE_HOLD_S of its last
-- step for less than cfg.REVERSE_BIG degrees.
-- `routeRun` (exact-path Follow, forward held): the rate is scaled to cfg.ROUTE_TURN_RATE.
function Steering:_followTurn(now, facing, delta, degrees, dt, routeRun)
    if degrees > cfg.FOLLOW_START then
        self._trackUntil = now + cfg.FOLLOW_SETTLE_S
    end
    if not self._trackUntil then return end
    if now > self._trackUntil then
        -- Still something to land: land it and stay live. A correction
        -- only goes quiet once a whole settle has passed with the heading
        -- already exact, i.e. the wanted heading has stopped moving.
        if degrees <= 0.1 then
            self._trackUntil = nil
            if degrees <= 0.01 then return end
        else
            self._trackUntil = now + cfg.FOLLOW_SETTLE_S
        end
    elseif degrees <= cfg.FOLLOW_STEP_MIN then
        return
    else
        self._trackUntil = now + cfg.FOLLOW_SETTLE_S
    end

    local dir = (delta > 0) and 1 or -1
    if self._turnDir and dir ~= self._turnDir and degrees < cfg.REVERSE_BIG
       and (now - (self._turnDirAt or 0)) < cfg.REVERSE_HOLD_S then
        return
    end

    local ease = math.min(1, math.max(0.33, degrees / cfg.FOLLOW_EASE_DEG))
    local rate = self._turnRate
    -- (humanised walks only: their corner cone is CORNER_CONE_FLOW, so the slower turn flows through
    -- the bend; under the plain 25 deg CORNER_CONE it let go of forward more often -- a stop-pivot)
    if routeRun and humStyled() then rate = rate * cfg.ROUTE_TURN_RATE / cfg.TURN_RATE end
    if self._fm then
        -- Tracking a mob in melee is a smooth mouse follow, not a whip-pan.
        -- Cap the facemove yaw rate below the travel rate, and vary it slightly
        -- so the ramp is not a constant slope.
        -- (non-retail only: retail keeps its rate)
        if humStyled() then
            local FACE_CAP = 150
            if rate > FACE_CAP then rate = FACE_CAP end
            rate = rate * (0.82 + privRand() * 0.36)
        end
    end
    local maxStep = math.rad(rate * ease * dt) * (0.9 + math.random() * 0.2)
    local step = (delta > 0) and math.min(delta, maxStep) or math.max(delta, -maxStep)
    local sf = native("SetPlayerFacing")
    if type(sf) == "function" then
        setWorldFacing(sf, (facing + step) % TWO_PI)
        heartbeat(false, step)
        self._turnDir, self._turnDirAt = dir, now
        return true     -- turned this tick (read by _wobbleNudge only)
    end
end

-- === HEADING WOBBLE (aa/systems/humanise.lua, classic_beta) ==============
--
-- A humanised character's heading drifts about a degree either side of the
-- route while walking straight: AA.Humanise:Wobble, a slow re-drawn, eased drift (non-periodic). It is
-- for a Follow only (never chase, face-point, the recovery turn or FaceMove),
-- and it is ADDED to the heading wanted after aimBearing, before _followTurn.
--
-- How it reaches the facing. The wobble is under half of cfg.FOLLOW_START, so
-- _followTurn never STARTS a correction for it -- a drift must not look like a
-- correction burst. A correction already under way lands on aim + wobble, and
-- otherwise the drift is written as small nudges (_wobbleNudge) of the
-- wobble's own change since the facing last took it.
--
-- Why the line moves with it. A degree held for a few seconds carries the
-- character a few tenths of a yard sideways, past cfg.TRACK_DEAD, and the aim
-- would then steer it back in 3 degree corrections that fight the drift: on a
-- 30 s straight that was 13-20 reversals where the drift itself turns 11 times.
-- So aimBearing is handed the drift's own sideways carry (Wobble's second
-- value, x speed): the line and the aim point move with it, the drift is not
-- an error, and the walked trail turns back only where the drift does
-- (tools/test_humanise_steering.lua measures it).
--
-- self._wob is the offset the facing carries, self._wobLat the line's shift,
-- self._wobPend the drift not yet written, self._wobK the fade 0..1. Frozen
-- (not moved) while forward is not held. Faded out over WOB_FADE_S on the legs
-- before an offmesh / door / narrow waypoint and exactly 0 on the legs either
-- side of one, so the facing is on the route's own line through the gap.
local WOB_FADE_S = 0.8        -- fade in / out time
local WOB_RATE_DEG_S = 4      -- fastest the applied wobble may move (deg/s)
local WOB_LAT_RATE = 0.4      -- fastest the line's shift may move (yd/s)
local WOB_NUDGE_DEG = 0.15    -- smallest drift nudge written (deg); coarser lags the
                              -- facing behind the drift and the walk overshoots the line
local WOB_GATE_AHEAD = 4      -- waypoints ahead a flagged one starts the fade
local WOB_NUDGE_GAP_S = 0.25  -- fewest seconds between two drift nudges (each is
                              -- a SetPlayerFacing + heartbeat): at most 4 a second

local function moveToward(cur, want, most)
    if want - cur > most then return cur + most end
    if cur - want > most then return cur - most end
    return want
end

-- The character's speed (yd/s); unreadable or 0: Humanise's run speed.
local function wobSpeed(h)
    local spd
    pcall(function()
        local v = GetUnitSpeed and GetUnitSpeed("player")
        spd = AA.UnwrapNum and AA.UnwrapNum(v) or tonumber(v)
    end)
    if type(spd) ~= "number" or spd <= 0 then spd = tonumber(h.WOBBLE_RUN_YD_S) or 7 end
    return spd
end

-- Swimming, falling or on a transport (the detectors steering already uses for
-- those states): the drift is let go, but gently, and the line is NOT taken back
-- to the route's own -- the character is still where the drift carried it, and
-- pulling the line out from under it is a correction (measured: a 1.3 deg step
-- and five more writes while held). So while one holds:
--   * the offset the facing carries is taken to 0 in a straight line over
--     WOB_FADE_S from the value it had when the state began (the drift itself
--     no longer moves it, so no step is bigger than |offset| / WOB_FADE_S per
--     second -- slower than the drift's own swing);
--   * the line follows what that fading offset still carries the body.
-- When it ends, the drift is picked up again where it next crosses 0, so the
-- first step back is the drift's own, never a catch-up. The line keeps the
-- difference it had then (self._wobC) and carries on from there.
local function wobHolds()
    return (AA.IsSwimming and AA.IsSwimming() and true)
        or AA.SafeBool(false, IsFalling)
        or transportHold()
end

function Steering:_wobbleReset()
    self._wob, self._wobLat, self._wobPend, self._wobK = nil, nil, nil, nil
    self._inRoomAll = nil
    self._wobFrom, self._wobHeld, self._wobPrevW, self._wobC = nil, nil, nil, nil
    self._inLat, self._inCut = nil, nil   -- the inside line (_insideLine) goes with it
    self._os = nil                        -- and an overshoot (_overshoot) with its turn
end

function Steering:_wobbleFor(now, pts, px, py)
    local cur, curL = self._wob or 0, self._wobLat or 0
    local h = AA.Humanise
    if not (h and h.Wobble) then return cur, curL end
    local dt = now - (self._wobAt or now)
    self._wobAt = now
    if not (self._held and self._held.forward) then return cur, curL end
    if dt <= 0 or dt > 0.5 then dt = cfg.TICK end
    local i = self._index or 1
    local gate, hard = false, false
    for k = i - 1, i + WOB_GATE_AHEAD do
        local p = pts[k]
        if p and skipFlagged(p) then
            gate = true
            if k <= i then hard = true end
        end
    end
    local nw, nl
    if not gate and wobHolds() then
        -- === held: fade the facing's offset out on its own, line follows ===
        if not self._wobFrom then self._wobFrom = cur end
        nw = moveToward(cur, 0, abs(self._wobFrom) * dt / WOB_FADE_S)
        nl = curL + wobSpeed(h) * dt * math.sin(nw)
        self._wobK, self._wobHeld, self._wobPrevW = 0, true, nil
    else
        self._wobFrom = nil
        local fade = self._wobK or 0
        if gate then fade = math.max(0, fade - dt / WOB_FADE_S) else fade = math.min(1, fade + dt / WOB_FADE_S) end
        if hard then fade = 0 end
        local tw, tl = 0, 0
        local ok, w, lps = false, nil, nil
        if fade > 0 or self._wobHeld then ok, w, lps = pcall(h.Wobble, h, now) end
        if ok and type(w) == "number" then
            -- under HALF of FOLLOW_START (see Humanise.WOBBLE_MAX_DEG): the drift alone
            -- must never start a correction. (The friend's patch had 0.95.)
            local cap = math.rad(cfg.FOLLOW_START * 0.48)
            if w > cap then w = cap elseif w < -cap then w = -cap end
            local spd = wobSpeed(h)
            -- Humanise sizes the drift for run speed (WOBBLE_RUN_YD_S, 7). Faster
            -- (a mount) the same angle carries further, so BOTH the heading and
            -- the line shift scale by run / speed: the sideways reach stays at
            -- Humanise.WOBBLE_LAT_MAX_YD, and heading and line still agree.
            local run = tonumber(h.WOBBLE_RUN_YD_S) or 7
            local k = (spd > run) and (run / spd) or 1
            local lat = (tonumber(lps) or 0) * spd * k
            if self._wobHeld and not gate then
                -- picking the drift up again: only where it crosses 0
                local prev = self._wobPrevW
                self._wobPrevW = w
                if prev ~= nil and (w == 0 or (prev > 0) ~= (w > 0)) then
                    self._wobHeld, self._wobPrevW = nil, nil
                    self._wobC = curL - lat
                    fade = 1
                else
                    fade = 0
                end
            end
            if not self._wobHeld then
                -- A narrow corridor (the inside line's roomAll, edge_dist - 0.5 near
                -- here, last tick's) scales the drift down so its reach fits:
                -- heading and line together, through the same rate limits.
                local ra = self._inRoomAll
                if type(ra) == "number" then
                    local reach = tonumber(h.WOBBLE_LAT_MAX_YD) or 0.25
                    if ra < reach then fade = fade * math.max(0, ra) / reach end
                end
                tw, tl = fade * w * k, fade * (lat + (self._wobC or 0))
            end
        end
        if self._wobHeld and not gate then
            nw, nl = cur, curL                          -- waiting for the crossing
        else
            if gate then self._wobHeld, self._wobPrevW = nil, nil end
            nw = moveToward(cur, tw, math.rad(WOB_RATE_DEG_S) * dt)
            nl = moveToward(curL, tl, WOB_LAT_RATE * dt)
        end
        if hard then nw, nl, self._wobC = 0, 0, nil end
        self._wobK = fade
    end
    if nw ~= cur then self._wobPend = (self._wobPend or 0) + (nw - cur) end
    self._wob, self._wobLat = nw, nl
    return nw, nl
end

-- Write the drift the facing has not taken yet. A tick _followTurn turned
-- already took it (its target was aim + wobble).
-- At most one nudge per WOB_NUDGE_GAP_S; the drift waiting meanwhile is written
-- whole by the next one.
function Steering:_wobbleNudge(turned, facing, now)
    local pend = self._wobPend
    if not pend then return end
    if turned then self._wobPend = nil return end
    if (self._wob or 0) ~= 0 and abs(pend) < math.rad(WOB_NUDGE_DEG) then return end
    if self._wobNudgeAt and now and (now - self._wobNudgeAt) < WOB_NUDGE_GAP_S
       and now >= self._wobNudgeAt then return end
    local sf = native("SetPlayerFacing")
    if type(sf) ~= "function" then return end
    setWorldFacing(sf, (facing + pend) % TWO_PI)
    heartbeat(false, pend)
    self._wobPend, self._wobNudgeAt = nil, now
end

-- === INSIDE LINE (aa/systems/humanise.lua LateralBias, classic_beta) =====
--
-- A humanised character takes the inside of a bend and is back in the middle
-- after it. AA.Humanise:LateralBias gives the offset wanted (yards, + = left of
-- travel) from the route's geometry and the profile only (no draw).
--
-- HOW: folded into lookAhead's chord test. The SIZE of the offset (eased at
-- INSIDE_RATE, held under its bound) is added to cfg.LOOK_CUT for this
-- character's aim (aimBearing's `cut`): through a bend the aim point may go
-- further round, so the walk turns in earlier and cuts the inside by up to
-- that much more, and on a straight the chord test never binds and nothing
-- changes. The side needs no sign -- a chord cuts the inside of whichever way
-- the route turns -- so an S-bend's change of side is not a shrink and regrow.
-- The heading still turns one way through each bend (no turn out and back),
-- which is why this replaced the first two builds, a moved line and then a
-- heading-carried offset: each added a turn out and a turn back per bend.
--
-- THE CORRIDOR: the size never exceeds the bound -- LateralBias's room
-- (edge_dist - 0.3 - Humanise.INSIDE_SLACK_YD of every waypoint in the
-- look-ahead window, 0 near a door / narrow / offmesh waypoint, a tight corner
-- or a missing edge_dist) and roomAll less the wobble's reach there (the
-- wobble itself is scaled to fit roomAll in _wobbleFor). It eases up at
-- INSIDE_RATE and down as fast as the bound can fall; the bound holds at once.
-- tools/test_humanise_steering.lua walks six 20-bend routes against it.
--
-- The target is 0 unless Humanise:Allowed passed on this very tick (read by
-- _pauseMaybe: neutral, combat, chase, FaceMove, recovery, transport,
-- swimming, falling ... all say no) and no wobble hold applies; it then eases
-- out. Frozen while forward is not held (a pause). A new route starts at 0,
-- and so does another turner taking the facing (_wobbleReset). Above run speed
-- it shrinks by run / speed, as the wobble does.
-- Neutral: LateralBias answers 0, 0, nil and the call returns wlat, nil having
-- written self._inRoomAll = nil and self._inCut / _inLat = nil only.
local INSIDE_RATE = 0.4       -- fastest the inside line may move (yd/s), as WOB_LAT_RATE
local INSIDE_EDGE_YD = 0.02   -- the line keeps this far under its bound

function Steering:_insideLine(now, pts, px, py, wlat)
    local h = AA.Humanise
    if not (h and h.LateralBias) then return wlat, nil end
    local ok, tgt, room, roomAll = pcall(h.LateralBias, h, pts, self._index, px, py)
    if not ok or type(tgt) ~= "number" then tgt, room, roomAll = 0, 0, nil end
    self._inRoomAll = roomAll            -- the wobble's narrow-corridor scale (_wobbleFor)
    -- The chord's extra allowance is a SIZE: which side is the inside, the
    -- chord test finds by itself, so an S-bend's change of side is not a dip
    -- through 0 (a shrink and regrow of the cut, each a turn back).
    local cur = self._inCut or 0
    if self._inPts ~= pts then cur = 0 end
    if tgt == 0 and cur == 0 then
        self._inCut, self._inLat = nil, nil
        return wlat, nil
    end
    local dt = now - (self._inAt or now)
    self._inAt, self._inPts = now, pts
    -- The bound: the bias's own room, and what roomAll leaves beside the
    -- wobble's largest reach there (_wobbleFor scales that reach to fit
    -- roomAll). Geometry only, never this tick's wobble.
    room = tonumber(room) or 0
    local hi = room
    if type(roomAll) == "number" then
        local reach = math.min(math.max(roomAll, 0), tonumber(h.WOBBLE_LAT_MAX_YD) or 0.25)
        if roomAll - reach < hi then hi = roomAll - reach end
    end
    if hi < 0 then hi = 0 end
    local want = abs(tgt)
    if self._held and self._held.forward then
        if dt <= 0 or dt > 0.5 then dt = cfg.TICK end
        if want ~= 0 and (wobHolds() or self._hAllowedAt ~= now or self._hAllowed ~= true) then want = 0 end
        -- Faster than a run (a mount) the plain steering already swings wider
        -- round a bend: the inside line shrinks by run / speed, as the wobble does.
        local spd = wobSpeed(h)
        local run = tonumber(h.WOBBLE_RUN_YD_S) or 7
        if spd > run then want = want * run / spd end
        -- a hair under the bound, so the bound's own small steps (a waypoint
        -- advance moves the window) do not land on the line as a step
        if want > hi - INSIDE_EDGE_YD then want = math.max(0, hi - INSIDE_EDGE_YD) end
        -- Down as fast as the bound can fall: it lowers by INSIDE_SLOPE per yard
        -- walked toward a narrow spot or a gate, which outruns INSIDE_RATE above
        -- 0.4 / INSIDE_SLOPE yd/s (a mount); a line held over its bound would be
        -- the corridor given up for smoothness.
        local rate = INSIDE_RATE
        if want < cur then
            local fall = (tonumber(h.INSIDE_SLOPE) or 0) * spd * 1.1
            if fall > rate then rate = fall end
        end
        cur = moveToward(cur, want, rate * dt)
    end
    -- the bound holds at once (it is the corridor)
    if cur > hi then cur = hi end
    if cur <= 0 then
        self._inCut, self._inLat = nil, nil
        return wlat, nil
    end
    self._inCut = cur
    -- _inLat: the same, signed to the side the bias names (+ = left): what the
    -- walk tests read. Steering itself uses the size only.
    local sg = (tgt < 0 and -1) or (tgt > 0 and 1) or (((self._inLat or 0) < 0) and -1 or 1)
    self._inLat = sg * cur
    return wlat, cfg.LOOK_CUT + cur
end

-- === THE RARE OVERSHOOT (aa/systems/humanise.lua OvershootDeg, classic_beta)
--
-- Now and then a humanised turn carries a few degrees past the new bearing and
-- comes back, like a mouse flicked a bit too far. Humanise decides whether and
-- how far (rarely: error_rate_per_min of walking, never near a door / narrow /
-- offmesh waypoint, in a narrow corridor, in combat ...); this realises it on
-- the eased turner, adding no call of its own:
--   * it watches the facing turn (self._os: one table). A run is the facing's
--     net turn one way; it ends when the facing turns back OS_RUN_BACK_DEG from
--     its furthest, or stays still for OS_QUIET_S.
--   * when a run of OVERSHOOT_MIN_TURN_DEG or more LANDS -- the error to the
--     wanted heading under OS_LAND_DEG, the wanted heading itself still (within
--     OS_SETTLE_DEG for OS_SETTLE_S), the route ahead straight on it
--     (osStraightAhead) and the facing's last move the run's own way -- it
--     asks Humanise once for that run.
--   * a yes adds the overshoot, in the run's own direction, to the wanted
--     heading handed to _followTurn, so the facing simply carries on past (rate
--     capped, eased, never a step larger than the error). Once the facing is
--     there (within OS_REACHED_DEG, or past it) or OS_HOLD_S has passed, the
--     offset is gone and
--     _followTurn brings it back; the reversal hold is lifted for that one
--     turn back (a flick back is quick), so it is over well inside 0.5 s.
-- Only while Humanise:Allowed passed on this very tick (_pauseMaybe's
-- self._hAllowed): neutral never sets that, so neutral computes nothing,
-- draws nothing and writes nothing; a gate that turns false mid-overshoot
-- drops the offset at once. Forward stays held (the overshoot is far inside
-- the cone), so no stuck or progress clock sees it.
local OS_RUN_START_DEG = 1      -- a run takes its direction past this
local OS_RUN_BACK_DEG = 3       -- turned back this far from its furthest: the run is over
local OS_QUIET_S = 1.0          -- the facing still this long: the run is over
local OS_QUIET_DEG = 0.05       -- a facing change under this per tick is "still"
local OS_LAND_DEG = 1.5         -- the turn has landed: error under this ...
local OS_SETTLE_DEG = 1         -- ... and the wanted heading within this ...
local OS_SETTLE_S = 0.25        -- ... for this long
local OS_REACHED_DEG = 0.3      -- the facing has reached the overshoot
local OS_HOLD_S = 0.3           -- the offset is let go after this at the latest
local OS_AHEAD_YD = 10          -- the route this far ahead ...
local OS_STRAIGHT_DEG = 5       -- ... runs within this of the wanted heading: the turn is over

-- The turn is over: every leg from the one walked (pts[i-1] -> pts[i]) on for
-- OS_AHEAD_YD runs within OS_STRAIGHT_DEG of `want`. Inside a bend the wanted
-- heading moves in steps (a waypoint advance swings the aim) and stands still
-- between them; the route ahead does not lie.
local function osStraightAhead(pts, i, want)
    if type(pts) ~= "table" or type(i) ~= "number" or i < 2 or i > #pts then return false end
    local lim, along = OS_STRAIGHT_DEG * pi / 180, 0
    for j = i, #pts do
        local a, b = pts[j - 1], pts[j]
        local L = dist2D(a.x, a.y, b.x, b.y)
        if L > 1e-3 and abs(angleDelta(want, atan2(b.y - a.y, b.x - a.x))) > lim then return false end
        along = along + L
        if along >= OS_AHEAD_YD then break end
    end
    return true
end

-- === THE OCCASIONAL COAST (F3, humanised walks only) ==============================
-- The walk corrected its heading every tick toward a 6 yd aim, which is a
-- servo, not a hand: it never lets the heading alone for a moment. Now and then
-- (every COAST_EVERY_MIN..MAX s of walking, from the private stream) the
-- facing is simply LEFT for COAST_LEN_MIN..MAX s, forward still held.
-- Only while Humanise:Allowed passed this very tick (so: humanised, not in
-- combat / chase / recovery / transport / water ...), on a clear straight:
-- error to the wanted heading under COAST_START_DEG, the route straight ahead
-- (osStraightAhead), no door / narrow / offmesh waypoint near (WOB_GATE_AHEAD),
-- the corridor known and at least COAST_ROOM_YD wide each side (an unreadable
-- edge_dist is a question, not a wide corridor). It ends the moment the error
-- passes COAST_ABORT_DEG or any of those stops holding. Facing is not written
-- during it, so no heartbeat either. Not humanised: never.
local COAST_EVERY_MIN, COAST_EVERY_MAX = 14, 45
local COAST_LEN_MIN, COAST_LEN_MAX = 0.4, 1.1
local COAST_START_DEG, COAST_ABORT_DEG = 3, 6
local COAST_ROOM_YD = 1.0

function Steering:_coasting(now, facing, wd, wdeg, pts, px, py)
    if not hbClassic() then return false end
    if self._hAllowedAt ~= now or self._hAllowed ~= true then self._coastUntil = nil return false end
    local i = self._index or 1
    local until_ = self._coastUntil
    local ok = wdeg <= (until_ and COAST_ABORT_DEG or COAST_START_DEG)
        and not wobHolds()
        and type(self._inRoomAll) == "number" and self._inRoomAll >= COAST_ROOM_YD
        and self._held and self._held.forward
    if ok then
        for k = i - 1, i + WOB_GATE_AHEAD do
            local p = pts[k]
            if p and skipFlagged(p) then ok = false break end
        end
    end
    if ok and not osStraightAhead(pts, i, (facing + wd) % TWO_PI) then ok = false end
    if until_ then
        if ok and now < until_ then return true end
        self._coastUntil = nil
        self._coastNext = now + COAST_EVERY_MIN + privRand() * (COAST_EVERY_MAX - COAST_EVERY_MIN)
        return false
    end
    local nxt = self._coastNext
    if not nxt then
        self._coastNext = now + COAST_EVERY_MIN + privRand() * (COAST_EVERY_MAX - COAST_EVERY_MIN)
        return false
    end
    if now < nxt or not ok then return false end
    self._coastUntil = now + COAST_LEN_MIN + privRand() * (COAST_LEN_MAX - COAST_LEN_MIN)
    return true
end

-- The offset (radians, signed) to add to the wanted heading this tick, or 0.
-- wd: the signed error to the wanted heading without it.
function Steering:_overshoot(now, facing, wd, px, py)
    if self._hAllowedAt ~= now then
        if self._os then self._os = nil end
        return 0
    end
    local o = self._os
    if not o or o.pts ~= self._points then
        local w0 = (facing + wd) % TWO_PI
        self._os = { pts = self._points, f0 = facing, last = facing, dir = 0, peak = 0, movedAt = now,
                     want = w0, wRef = w0, wRefAt = now }
        return 0
    end
    local want = (facing + wd) % TWO_PI
    o.want = want
    if abs(angleDelta(o.wRef, want)) * 180 / pi > OS_SETTLE_DEG then o.wRef, o.wRefAt = want, now end
    local stepF = angleDelta(o.last, facing)
    if abs(stepF) * 180 / pi > OS_QUIET_DEG then o.movedAt, o.stepDir = now, (stepF > 0) and 1 or -1 end
    o.last = facing
    if o.off then
        -- the error left to the overshoot, in its own direction (<= 0: there or past)
        local left = ((o.off > 0) and (wd + o.off) or -(wd + o.off)) * 180 / pi
        if self._hAllowed ~= true or now - o.at >= OS_HOLD_S or left <= OS_REACHED_DEG then
            -- let go: the eased turner brings it back, not held by the reversal rule
            o.off, o.backAt = nil, now
            o.f0, o.dir, o.peak, o.movedAt = facing, 0, 0, now
            self._turnDir = nil
            return 0
        end
        return o.off
    end
    local net = angleDelta(o.f0, facing)
    if o.dir == 0 and abs(net) * 180 / pi > OS_RUN_START_DEG then o.dir = (net > 0) and 1 or -1 end
    local along = o.dir * net
    if along > o.peak then o.peak = along end
    if (o.dir ~= 0 and along * 180 / pi < o.peak * 180 / pi - OS_RUN_BACK_DEG) or now - o.movedAt > OS_QUIET_S then
        o.f0, o.dir, o.peak, o.movedAt = facing, 0, 0, now
        return 0
    end
    local h = AA.Humanise
    if self._hAllowed ~= true or o.dir == 0 or not (h and h.OvershootDeg) then return 0 end
    local turnDeg = o.peak * 180 / pi
    if turnDeg < (tonumber(h.OVERSHOOT_MIN_TURN_DEG) or 25) then return 0 end
    if abs(wd) * 180 / pi > OS_LAND_DEG or now - o.wRefAt < OS_SETTLE_S then return 0 end
    if not osStraightAhead(self._points, self._index, want) then return 0 end
    -- the facing's last move was the turn's own way: carrying on past is one
    -- motion, not a turn back and forth
    if o.stepDir ~= o.dir then return 0 end
    -- landed: asked once for this run, whatever the answer
    local dir = o.dir
    o.f0, o.dir, o.peak, o.movedAt = facing, 0, 0, now
    local ok, deg = pcall(h.OvershootDeg, h, turnDeg, self, px, py, now)
    if not ok or type(deg) ~= "number" or deg <= 0 then return 0 end
    local most = tonumber(h.OVERSHOOT_MAX_DEG) or 8
    if deg > most then deg = most end
    o.off, o.at, o.deg = dir * deg * pi / 180, now, deg
    AA.Log:Debug("Steering", "overshooting a %.0f deg turn by %.1f deg", turnDeg, deg)
    return o.off
end

-- === PAUSES AND LOOK-AROUNDS (aa/systems/humanise.lua, classic_beta) =====
--
-- A humanised Follow stops now and then on a long walk -- AA.Humanise decides
-- when and for how long -- and hesitates a moment before a sharp corner. Asked
-- only on the tick a waypoint is reached with forward held (_pauseMaybe), and
-- only when Humanise:Allowed says this is a plain mid-route walk: not near the
-- goal, not the final leg, not a gatherer's arriveWithin, no chase / FaceMove /
-- recovery, not on a transport, swimming, falling, in combat ... Neutral (retail,
-- nav.humanise off, no readable id): _pauseMaybe returns at its first test and
-- nothing is drawn, so the tick is the one it always was.
--
-- A pause releases the keys the way a back-off does and holds every "not
-- moving" clock for its length (_pauseHold), so standing still on purpose is
-- never read as a stall: the stuck watchdog's _lastMoveAt / _lastPos, the
-- progress ceiling's _startedAt / _progressAt (_timedOut), the orbit guard's
-- _zOrbit.since, _nodeStall's _nodeAt, _hurdleAhead's _hurdleStallAt and
-- _blockedAhead's _blockedSince. A pause ends `ok`-neutral: it never finishes the
-- move, so nothing reaches AA.StuckReport or AA.Unreachable through it. If the
-- gate turns false mid-pause (combat, a chase ...) the pause ends that tick.
--
-- The only facing writes while paused are the look-around's: a turn of the head
-- to one side and back, A x sin^2(pi t / span), eased both ways, no faster than
-- LOOK_PEAK_DEG_S, back exactly on the heading the pause began with
-- LOOK_SETTLE_S before forward resumes. The wobble is frozen meanwhile (forward
-- is not held), and the facing it carried is the one the look returns to.
local PRELOOK_TURN_DEG = 50     -- a corner sharper than this may get a hesitation
local LOOK_PEAK_DEG_S = 120     -- fastest a look-around turns (deg/s)
local LOOK_MIN_PAUSE_S = 0.6    -- shortest pause that carries a look
local LOOK_SETTLE_S = 0.25      -- the look is back this long before the pause ends

-- Waypoint c is a corner over PRELOOK_TURN_DEG, and neither leg through it is
-- flagged (door / narrow / offmesh keep the plain corner rule).
local function prelookCorner(pts, c)
    local a, wp, b = pts[c - 1], pts[c], pts[c + 1]
    if not (a and wp and b) then return false end
    if skipFlagged(a) or skipFlagged(wp) or skipFlagged(b) then return false end
    local d1x, d1y, d2x, d2y = wp.x - a.x, wp.y - a.y, b.x - wp.x, b.y - wp.y
    if (d1x * d1x + d1y * d1y) < 1e-4 or (d2x * d2x + d2y * d2y) < 1e-4 then return false end
    return math.deg(abs(angleDelta(atan2(d1y, d1x), atan2(d2y, d2x)))) > PRELOOK_TURN_DEG
end

-- Hold every clock that reads standing still as a stall (see above).
function Steering:_pauseHold(now, dt)
    self._lastMoveAt, self._lastPos, self._zeroSpeedSince = now, nil, nil
    if not (dt and dt > 0) then return end
    if self._startedAt then self._startedAt = self._startedAt + dt end
    if self._progressAt then self._progressAt = self._progressAt + dt end
    local o = self._zOrbit
    if o and o.since then o.since = o.since + dt end
    if self._nodeAt then self._nodeAt = self._nodeAt + dt end
    if self._hurdleStallAt then self._hurdleStallAt = self._hurdleStallAt + dt end
    if self._blockedSince then self._blockedSince = self._blockedSince + dt end
end

-- After the advance loop: a waypoint was just reached -- pause here? true when
-- a pause began this tick (the keys are already released).
function Steering:_pauseMaybe(now, px, py, facing, pts)
    local h = AA.Humanise
    if not (h and h.Profile and h.Allowed and h.PauseFor) then return false end
    local okP, p = pcall(h.Profile, h)
    if not okP or type(p) ~= "table" or p.neutral then return false end
    -- The walking clock the pause rate counts in: only ticks walked with forward
    -- held where a pause COULD be allowed (a short route, the final leg, combat
    -- walking ... never bank time for later). _hFollowWalk is the same, for this
    -- Follow only: no pause until PAUSE_FOLLOW_MIN_S of it.
    local allowed = false
    if self._held.forward then
        local okA, a = pcall(h.Allowed, h, self, px, py)
        allowed = okA and a == true
    end
    self._hAllowed, self._hAllowedAt = allowed, now   -- the inside line's gate (_insideLine)
    local lastAt = self._hWalkAt
    self._hWalkAt = now
    if lastAt and allowed then
        local dt = now - lastAt
        if dt > 0 and dt <= 0.5 then
            if h.NoteWalking then pcall(h.NoteWalking, h, dt) end
            self._hFollowWalk = (self._hFollowWalk or 0) + dt
        end
    end
    local i = self._index
    local seen, seenPts = self._hIdx, self._hPts
    self._hIdx, self._hPts = i, pts
    if seenPts ~= pts or not seen or i <= seen or not allowed then return false end
    if (self._hFollowWalk or 0) < (tonumber(h.PAUSE_FOLLOW_MIN_S) or 8) then return false end
    -- A sharp corner just reached or now the target (~ a waypoint ahead): asked
    -- once per corner (_hpl, cached on the waypoint like the radius's _hr).
    local kind = "junction"
    for c = math.max(2, seen), i do
        local q = pts[c]
        if q and not q._hpl and prelookCorner(pts, c) then q._hpl = true; kind = "prelook" end
    end
    local okL, len = pcall(h.PauseFor, h, kind, now)
    if not okL or type(len) ~= "number" or len <= 0 then return false end
    local look
    if kind == "junction" and len >= LOOK_MIN_PAUSE_S and h.LookAround then
        local okK, a = pcall(h.LookAround, h, now)
        if okK and type(a) == "number" and a ~= 0 then
            -- A sin^2 turns fastest at A pi / span: cap A so that is LOOK_PEAK_DEG_S.
            local most = math.min(math.rad(tonumber(h.LOOK_MAX_DEG) or 40),
                math.rad(LOOK_PEAK_DEG_S) * (len - LOOK_SETTLE_S) / pi)
            if a > most then a = most elseif a < -most then a = -most end
            look = a
        end
    end
    self._pause = { kind = kind, at = now, last = now, len = len, untilAt = now + len, base = facing, look = look,
                    wrote = facing }
    self._sidestepUntil, self._sidestepKey = nil, nil
    self:_reconcile(nil)
    self:_pauseHold(now, 0)
    AA.Log:Debug("Steering", "pausing %.1f s at waypoint %d (%s%s)", len, i, kind,
        look and string.format(", looking %.0f deg", math.deg(look)) or "")
    return true
end

-- Every tick while paused, ahead of the waypoint machinery. true = paused this
-- tick; false = the pause is over (or never was) and the tick carries on.
function Steering:_pauseTick(now, px, py, facing)
    local ps = self._pause
    if not ps then return false end
    -- Held for the time inside the pause window only: a yield (a cast) that ran
    -- past its end is not paused time.
    local dt = math.min(now, ps.untilAt) - (ps.last or now)
    ps.last = now
    self:_pauseHold(now, dt)
    local h = AA.Humanise
    local okA, allowed = false, false
    if h and h.Allowed then okA, allowed = pcall(h.Allowed, h, self, px, py) end
    if not (okA and allowed == true) or now >= ps.untilAt then
        self._pause = nil
        return false
    end
    if self._held.forward or self._held.back or self._held.left or self._held.right then self:_reconcile(nil) end
    if ps.look then self:_lookStep(now, facing, ps, h) end
    return true
end

-- One tick of the look-around. The facing is ours only while nothing else has
-- touched it: the look is DROPPED for the rest of the pause (no further write,
-- no settle) when the facing is not what it last wrote (the player turned with
-- the mouse during a yield, a cast face ...), when FaceOwner holds the turn or
-- the facing is frozen, and when the character has a target. Every write is a
-- step of at most LOOK_PEAK_DEG_S x one tick toward the eased target -- a gap
-- after a yield counts as ONE tick, never as a licence to jump -- settle included.
local LOOK_OWNED_RAD = math.rad(0.5)   -- the facing still reads as our last write
function Steering:_lookStep(now, facing, ps, h)
    local drop
    if abs(angleDelta(facing, ps.wrote or facing)) > LOOK_OWNED_RAD then drop = "the facing was turned"
    elseif self:_facingFrozen() then drop = "facing frozen"
    else
        local FO = AA.FaceOwner
        if FO and FO.MoveMayTurn then
            local okT, may = pcall(FO.MoveMayTurn, FO, now)
            if okT and may == false then drop = "another turner owns the facing" end
        end
        if not drop and h and h.Targeting then
            local okG, t = pcall(h.Targeting, h)
            if not okG or t ~= false then drop = "targeting" end
        end
    end
    if drop then
        ps.look = nil
        AA.Log:Debug("Steering", "look-around dropped: %s", drop)
        return
    end
    local dt = now - (ps.lookAt or ps.at)
    ps.lookAt = now
    if dt <= 0 or dt > 0.1 then dt = cfg.TICK end
    local span = ps.len - LOOK_SETTLE_S
    local u = (span > 0) and ((now - ps.at) / span) or 1
    local want, settle = ps.base, true
    if u < 1 then
        local v = math.sin(pi * u)
        want, settle = (ps.base + ps.look * v * v) % TWO_PI, false
    end
    local d = angleDelta(facing, want)
    local most = math.rad(LOOK_PEAK_DEG_S) * dt
    if d > most then d = most elseif d < -most then d = -most end
    if (settle and abs(d) > 1e-9) or abs(d) > math.rad(0.01) then
        local sf = native("SetPlayerFacing")
        if type(sf) == "function" then
            local to = (facing + d) % TWO_PI
            if settle and abs(angleDelta(to, want)) <= 1e-9 then to = want end
            setWorldFacing(sf, to)
            heartbeat(false, d)
            ps.wrote = to
        end
    end
end

-- === FACE THE MOB WHILE MOVING (aa/systems/face_move.lua) ================
--
-- Owner, 2026-10-15: walk away from a mob (a drag, a kite step, the rogue's
-- Gouge-behind) BACKWARDS or strafing, still looking at it. While a caller
-- holds an AA.FaceMove lease, _tick and _chaseTick turn toward the mob (the
-- same eased turner, the same FaceOwner gate) and drive FaceMove.KeysFor
-- instead of plain forward. No lease, or combat.facemove off: nil, and the
-- tick is exactly what it was.
--
-- The plan for this tick, or nil. distLeft is a function (only evaluated
-- once a lease is up -- it walks the route). chase: the move is a Chase.
function Steering:_fmPlan(now, px, py, facing, aim, distLeft, chase)
    local FM = AA.FaceMove
    if not (FM and FM.Active and FM.Plan) then self._fm = nil return nil end
    if chase then
        if self._fmChaseDropUntil and now < self._fmChaseDropUntil then self._fm = nil return nil end
    elseif self._fmDropSeq ~= nil and self._fmDropSeq == self._followSeq then
        self._fm = nil
        return nil
    end
    local okA, lease = pcall(FM.Active, FM, now)
    if not (okA and lease) then self._fm = nil return nil end
    -- SPIN GUARD (2026-11-09, tester: "spinning in circles"): turning toward
    -- the mob for 540+ degrees in 6 s without translating -> follow the route
    -- heading only for SPIN_HOLD_S. Unreadable inputs never trip it.
    if self._fmSpinUntil and now < self._fmSpinUntil then self._fm = nil return nil end
    if FM.SpinStep then
        self._fmSpin = self._fmSpin or {}
        local okS, spun = pcall(FM.SpinStep, self._fmSpin, facing, px, py, now)
        if okS and spun == true then
            self._fmSpinUntil = now + (FM.SPIN_HOLD_S or 3)
            self._fmSpin = {}
            self._fm = nil
            AA.Log:Warn("Steering", "turning in circles toward the mob without moving -- following the route heading only for %ds.",
                FM.SPIN_HOLD_S or 3)
            return nil
        end
    end
    -- Not in water or the air: there the keys mean something else.
    if AA.SafeBool(false, IsSwimming) or AA.SafeBool(false, IsFlying) then
        self._fm = nil
        return nil
    end
    local left
    if type(distLeft) == "function" then pcall(function() left = distLeft() end) else left = distLeft end
    local mx, my = FM.SourcePos(lease.src)
    local ep = self._fm
    if mx == nil and ep and ep.who == lease.who and ep.plan
       and (now - (ep.at or -math.huge)) <= (FM.NIL_HOLD_SECS or 0.5) then
        -- THE MOB'S POSITION DID NOT READ THIS TICK (review L1): one flicker
        -- must not release the back key, re-press it and log a new episode.
        -- Keep looking where we last saw it, for at most NIL_HOLD_SECS; the
        -- keys still follow the route from the facing we have now.
        local held = { face = ep.plan.face, mobD = ep.plan.mobD, rel = math.deg(angleDelta(facing, aim)) }
        held.keys = FM.KeysFor(held.rel)
        if ep.plan.align and FM.AlignedKeys then
            held.align = true
            held.keys = FM.AlignedKeys(facing, ep.plan.face, aim)   -- a backpedal stays a backpedal
        end
        if FM.Note then FM:Note(lease.who, held.keys, now) end
        return held
    end
    local okP, plan = pcall(FM.Plan, { px = px, py = py, facing = facing, mx = mx, my = my, aim = aim,
        distLeft = left, mob = lease.info, maxYd = FM:MaxYdSetting(), engaged = ep ~= nil })
    if not (okP and plan) then self._fm = nil return nil end
    if not ep or ep.who ~= lease.who then
        -- ONE LINE PER EPISODE, never per tick.
        ep = { who = lease.who }
        self._fm = ep
        local k = plan.keys
        local verb = k.back and "backing" or ((k.left or k.right) and "strafing") or "walking"
        local info = lease.info
        AA.Log:Debug("Steering", "facemove: %s %.0f yd from %s, keys %s (%s)", verb, tonumber(left) or -1,
            tostring(type(info) == "table" and info.name or "the mob"), FM.KeyText(k), lease.who)
    end
    ep.plan, ep.at = plan, now
    if FM.Note then FM:Note(lease.who, plan.keys, now) end
    return plan
end

-- The turn toward the mob this tick, signed radians (may exceed pi: the long
-- way round). Review L6: with the mob about behind us, a bearing that
-- jitters across the exact-behind line must not turn us left one tick and
-- right the next -- past FaceMove.LOCK_DEG the side first chosen is kept until
-- the turn is back inside it.
function Steering:_fmTurnDelta(facing, face)
    local H = AA.Humanise
    if H and H.SkewFacing then
        local okS, skewed = pcall(H.SkewFacing, H, face)
        if okS and type(skewed) == "number" then face = skewed end
    end
    local d = angleDelta(facing, face)
    local ep = self._fm
    if not ep then return d end
    local FM = AA.FaceMove
    local lock = math.rad((FM and FM.LOCK_DEG) or 120)
    if abs(d) > lock then
        if not ep.dir then ep.dir = (d >= 0) and 1 or -1 end
        if d * ep.dir < 0 then d = d + ep.dir * TWO_PI end
    else
        ep.dir = nil
    end
    return d
end

-- A stuck while face-moving: back to the plain run for the rest of this
-- Follow (a Chase: for FaceMove.DROP_SECS), and the normal ladder.
function Steering:_fmDrop(why, chase)
    if not self._fm then return end
    self._fm = nil
    local FM = AA.FaceMove
    if chase then
        self._fmChaseDropUntil = GetTime() + ((FM and FM.DROP_SECS) or 3)
    else
        self._fmDropSeq = self._followSeq
    end
    AA.Log:Debug("Steering", "facemove: dropped for this move (%s), back to the normal stuck ladder", tostring(why))
end

-- CACHED PER FRAME. This is called from _wiggleKey, which runs on EVERY tick of
-- a 50Hz loop -- so uncached it was two WoW API calls 50 times a second, 100/sec,
-- purely to answer a question that cannot change within a frame. GetTime is
-- frame-granular, so keying the cache on it is exactly one evaluation per frame.
--
-- Owner reported "crazy fps issues" in a RATED solo shuffle with this loop
-- running. The BotMove SLOW TICK watchdog showed zero, which is what pointed
-- here: it only wraps BotMove:_tick, and Steering's 50Hz loop was never
-- instrumented at all.
local _castingAt, _castingVal = -1, false
local function castingNow()
    local now = (GetTime and GetTime()) or 0
    if now == _castingAt then return _castingVal end
    _castingAt = now
    local ok, casting = pcall(function()
        return (UnitCastingInfo and UnitCastingInfo("player")) ~= nil
            or (UnitChannelInfo and UnitChannelInfo("player")) ~= nil
    end)
    _castingVal = ok and casting or false
    return _castingVal
end

-- on=true while the caller wants a wiggle (engaged and holding). Cheap to call
-- every tick; the flip schedule lives here, not in the caller.
function Steering:SetWiggle(on)
    self._wiggle = on and true or false
    if not self._wiggle then self._wiggleDir = nil end
end

-- Returns "left" | "right" | nil. nil means "do not strafe this tick".
function Steering:_wiggleKey()
    if not self._wiggle then return nil end
    if castingNow() then return nil end
    local now = (GetTime and GetTime()) or 0
    if not self._wiggleAt or now >= self._wiggleAt then
        self._wiggleDir = (self._wiggleDir == "left") and "right" or "left"
        self._wiggleAt = now + WIGGLE_MIN + math.random() * (WIGGLE_MAX - WIGGLE_MIN)
    end
    return self._wiggleDir
end

-- === CHASE (GLUE) ========================================================
--
-- Owner 2026-08-13: "we need to GLUE... within 5 yards of them at ALL times."
--
-- WHY THIS EXISTS RATHER THAN ANOTHER MoveTo. MoveTo paths to a FIXED point and
-- Follow() runs a waypoint list to completion. Against a moving target that is
-- structurally wrong, and the skirmish log shows exactly how it fails:
--   22:46:37 following 3 waypoints / arrived (3 waypoints)
--   22:46:38 following 3 waypoints / arrived (3 waypoints)
-- Arrive, re-plant, arrive, re-plant -- because by the time the path is walked
-- the target has moved. Every re-issue also rebuilt the path and reset the
-- progress tracker, which is where the bogus "goal unreachable" came from.
--
-- Chase holds a LIVE point instead. The caller refreshes it every tick, and the
-- tick turns toward it and holds forward -- no waypoint list, no arrival, no
-- Follow() teardown, so there is nothing to thrash. It never completes; only
-- StopChase or a Stop ends it.
--
-- NO PATHFINDING, deliberately. This drives straight at the target, which is
-- correct for glue: we are within a few yards, and a mesh path to something that
-- has already moved is worse than useless. Long-range travel still goes through
-- MoveTo -- callers should only chase once reasonably close.
-- faceX/faceY are OPTIONAL and face a different point than the one being walked
-- to. A rogue moving to a spot BEHIND its target must still look AT the target or
-- nothing lands -- without this it would walk backwards into the target's back
-- while facing away from it.
-- untilAt is OPTIONAL: a GetTime() after which the chase ends ITSELF (released
-- from this module's own 50Hz tick). For a caller asking for a spot for a
-- moment (AA.PullControl:RequestMeleeSpot) -- if that caller stops ticking, the
-- character is not left parked on the spot. Omitted: runs until StopChase/Stop,
-- exactly as before.
function Steering:Chase(x, y, z, stopDist, faceX, faceY, untilAt)
    self._chase = { x = x, y = y, z = z, stop = stopDist or 4,
                    fx = faceX, fy = faceY, untilAt = tonumber(untilAt) }
    if not self._active then
        self._active = true
        self._startedAt = GetTime()
        self._lastMoveAt = GetTime()
        self._points = nil
        self._index = 1
        self._keepAnchor = nil
    end
    return true
end

function Steering:StopChase()
    if not self._chase then return false end
    self._chase = nil
    self._active = false
    self:ReleaseAll()
    return true
end

function Steering:IsChasing() return self._chase ~= nil end

-- === GLUE: A CHASE THAT TRACKS A UNIT AND DOES NOT STOP-START (2026-11-29) ===
--
-- Owner, 2026-11-29: "melee characters.. they should GLUE to the enemy, similar
-- to how we have it in retail for arena pvp glue, we stick as close as possible
-- and just follow the enemy, no step a few yards, stop, step a few yards stop".
--
-- Retail's arena glue (bot_move.lua, MELEE POSITIONING) holds ONE Chase for the
-- whole fight and refreshes its point every tick, so the 50Hz tick resumes the
-- instant the target moves. The WoW: Forever quest engine instead stopped the
-- chase on every in-reach tick (faceStop -> Navigation:Stop -> Steering:Stop)
-- and only restarted it once the mob was past approach + slack on its next
-- 0.4 s tick, from a chase point already up to 0.4 s stale. Glue is Chase plus
-- three things, all on the chase table (no new state outside it):
--   track   optional fn -> x, y, z: the unit's LIVE position, read every tick,
--           so the chase never runs to where the mob was. A nil or a throw
--           keeps the last point (a nil is a question, not "it vanished").
--   inner   the park radius (centre to centre). A chase driving in stops here;
--           a parked one resumes only past `stop` (the resume radius) while the
--           target stands still -- a mob shuffling in place does not restart
--           the feet -- and past inner + GLUE_RESUME_SLACK while it MOVES, so a
--           walking mob is followed at arm's length, not by the yard.
--   back    Steering:GlueBack(secs): a parked glue steps back for a moment
--           (the Classic framework's overlap back-off, which may not touch the
--           keys of an active Steering).
-- untilAt (Chase's own) bounds it: a caller that stops refreshing does not
-- leave the character glued to a corpse. Cleared by StopChase / Stop like any
-- chase. Retail never calls this.
Steering.GLUE_RESUME_SLACK = 0.3     -- yd past `inner` a MOVING target may get
Steering.GLUE_MOVING_SPEED = 0.8     -- yd/s: the target counts as moving above this
Steering.GLUE_MOVING_HOLD = 0.3      -- s a movement reading lasts
function Steering:Glue(x, y, z, park, resume, track, untilAt)
    local old = self._chase
    park = tonumber(park) or 2.5
    resume = tonumber(resume) or park
    if resume < park then resume = park end
    self:Chase(x, y, z, resume, nil, nil, untilAt)
    local c = self._chase
    c.inner, c.track, c.glue = park, track, true
    -- A refresh is the same glue: keep its latch and its motion reading, or each
    -- 0.4 s refresh would forget it was parked and that the mob was walking.
    if old and old.glue then
        c.parked, c.lx, c.ly, c.lt, c.movingUntil = old.parked, old.lx, old.ly, old.lt, old.movingUntil
        if track == nil and old.track then c.track = old.track end
    end
    return true
end

function Steering:IsGlued() return (self._chase and self._chase.glue) == true end

-- Step back for `secs` IF a glue is parked (true), else false and nothing done.
function Steering:GlueBack(secs)
    local c = self._chase
    if not (c and c.glue and c.parked) then return false end
    self._glueBackUntil = GetTime() + (tonumber(secs) or 0.5)
    return true
end

-- The glue's per-tick reads, on the chase table: live position, motion, and the
-- radius this tick parks at. Returns the effective stop radius.
function Steering:_glueRadius(c, px, py)
    local now = GetTime()
    if c.track then
        local ok, tx, ty, tz = pcall(c.track)
        if ok and type(tx) == "number" and type(ty) == "number" then
            c.x, c.y = tx, ty
            if type(tz) == "number" then c.z = tz end
        end
    end
    if c.lt and now > c.lt then
        local sp = dist2D(c.lx, c.ly, c.x, c.y) / (now - c.lt)
        if sp > Steering.GLUE_MOVING_SPEED then c.movingUntil = now + Steering.GLUE_MOVING_HOLD end
    end
    if not c.lt or now > c.lt then c.lx, c.ly, c.lt = c.x, c.y, now end
    local moving = c.movingUntil ~= nil and now < c.movingUntil
    local d = dist2D(px, py, c.x, c.y)
    local r
    if c.parked then
        r = moving and math.min(c.stop, c.inner + Steering.GLUE_RESUME_SLACK) or c.stop
    else
        r = c.inner
    end
    c.parked = d <= r
    return r
end

-- One tick of chase. Returns true when it handled the tick (caller returns).
function Steering:_chaseTick(px, py, facing)
    local c = self._chase
    if not c then return false end
    -- A chase with an end time ends itself (see Chase).
    if c.untilAt and GetTime() >= c.untilAt then
        self:StopChase()
        return true
    end

    -- A glue reads its unit's live position and picks this tick's radius (see
    -- Glue); a plain chase stops at c.stop exactly as before.
    local stop = c.stop
    if c.glue then stop = self:_glueRadius(c, px, py) end
    local d = dist2D(px, py, c.x, c.y)
    local bearing = atan2(c.y - py, c.x - px) % TWO_PI

    -- Always turn toward the target, in range or not -- a glued melee that is
    -- not facing its target cannot land anything, and FaceAngle is rate-limited
    -- so this is a sweep, never a snap. When a separate face point was given,
    -- look THERE and not at where we are walking (rogue behind: walk to the back,
    -- keep looking at the target).
    -- Pass the DISTANCE so close-range tracking uses the wide deadzone. This is
    -- the melee glue path, so it is the exact case the owner reported: an enemy
    -- circling at 3 yards.
    -- FACE THE MOB WHILE MOVING (see _fmPlan): a kite step, a melee spot.
    -- Only while walking (outside the stop radius).
    local fmPlan
    if d > stop then
        fmPlan = self:_fmPlan(GetTime(), px, py, facing, bearing, d - stop, true)
    else
        self._fm = nil
    end
    -- STANDING IN THE STOP RADIUS: lazy, and never while controlled (owner,
    -- 2026-10-30, "fix shaking"). Measured over one Solo Shuffle after the
    -- held-face fix: 39 shakes left, nearly all this call alternating with the
    -- held face -- a healer flipping between "staying with the team" (this
    -- chase, facing the teammate) and "parked" (facing its point) every half
    -- second, re-turning each time. Walking to the target keeps the exact face.
    local still = d <= stop
    if fmPlan then
        -- The side of a long turn is kept (see _fmTurnDelta); FaceAngle takes
        -- the short way, so it is handed a point at most 170 deg round on it.
        local fd = self:_fmTurnDelta(facing, fmPlan.face)
        local cap = math.rad(170)
        if abs(fd) > cap then fd = (fd > 0) and cap or -cap end
        self:FaceAngle((facing + fd) % TWO_PI, fmPlan.mobD)
    elseif still and self:_facingFrozen() then
        -- stunned / feared / cc'd in place: no turn at all
    elseif c.fx then
        self:FaceAngle(atan2(c.fy - py, c.fx - px) % TWO_PI, dist2D(px, py, c.fx, c.fy), still)
    else
        self:FaceAngle(bearing, d, still)
    end

    -- Inside the stop radius: hold still, keep facing. Outside: drive forward
    -- once roughly lined up, exactly as the waypoint path does.
    if d <= stop then
        -- Parked in range: wiggle instead of standing perfectly still. Suppressed
        -- automatically while casting (see _wiggleKey) so an instant-cast melee
        -- strafes freely while a caster only wiggles between casts.
        -- A glue asked to step back (GlueBack) backs for its moment instead.
        local w = self:_wiggleKey()
        if c.glue and self._glueBackUntil and GetTime() < self._glueBackUntil then
            self:_reconcile({ back = true })
        else
            self:_reconcile(w and { [w] = true } or {})
        end
        self._lastMoveAt = GetTime()
        return true
    end

    -- === PROACTIVE DEFLECTION ==========================================
    --
    -- Owner 2026-08-16: "some of these maps have huge pillars, which yes, they
    -- do have walkable mesh under them... most of these nav meshes have walkable
    -- mesh UNDER things!"
    --
    -- Exactly right, and it is why mesh walkability alone is not enough. The
    -- mesh answers "is there FLOOR here", not "can I GET there" -- floor under a
    -- pillar is still floor. _validateDest only ever validated the destination
    -- POINT (snap + ledge margin), never the line to it, and under EZNav
    -- Steering:MoveTo produces no waypoints, so we drive straight at the goal.
    -- Result: we walk into the pillar and only the STUCK LADDER notices, after
    -- the fact.
    --
    -- Fixed by checking the line before committing to it, and deflecting toward
    -- the nearest open bearing when it is blocked.
    --
    -- COST DISCIPLINE, because this is the system that once froze the client at
    -- ~2000-3600 traces/sec: the common case is ONE LosBlocked call (two rays).
    -- The expensive fan scan runs ONLY when that one call says something is in
    -- the way, and no more than DEFLECT_EVERY seconds apart. So an unobstructed
    -- run costs two rays per tick and nothing else.
    local want = bearing
    local Lidar = AA.Lidar
    if Lidar and Lidar.LosBlocked and Lidar.Available and Lidar:Available() then
        local pz = select(3, playerPos())
        local now2 = GetTime()
        -- Throttle the CHEAP check too. _chaseTick runs at 50Hz, so an
        -- unthrottled LosBlocked is 2 rays x 50 = 100 traces/sec just to learn
        -- something that changes slowly. At LOS_EVERY it is ~20/sec, and the
        -- answer is cached between checks.
        if pz and (now2 - (self._losAt or 0)) >= LOS_EVERY then
            self._losAt = now2
            self._losBlocked = Lidar:LosBlocked(px, py, pz, c.x, c.y, c.z or pz)
        end
        if pz and self._losBlocked then
            if (now2 - (self._deflectAt or 0)) >= DEFLECT_EVERY then
                self._deflectAt = now2
                -- Scan as far as the goal, 4..10 yd. Lidar's default reach
                -- is 4 ("what we are touching"), so against a pillar wider
                -- than that every bearing that clears the near face still
                -- reads open and the detour picked runs into the far side.
                -- Out to the goal (capped at 10, the same ray count -- range
                -- costs nothing per ray) a bearing is open only if it clears
                -- the whole obstacle; under 4 yd the old reach is kept.
                --
                -- ARENA GRID ONLY. _chaseTick is every Chase user's tick
                -- (open-world/dungeon melee glue, follow). Out there a 10 yd
                -- side ray that clears the pillar can meet the next wall, and
                -- on a slope the LOW_Z ray meets the ground ("step"), and
                -- BestDetour takes only "open" -- fewer detours, changed
                -- behaviour. So the wide reach is gated on the arena grid
                -- being resident (flat floors, baked walls); elsewhere range
                -- stays nil -- Lidar's default, exactly as before.
                local AN = AA.ArenaNav
                local range = (AN and AN._walk) and math.min(math.max(d, 4), 10) or nil
                local scan = Lidar:Scan(px, py, pz, range)
                local open = scan and Lidar:BestDetour(scan, bearing)
                self._deflectTo = open        -- nil = nothing open, go straight
                -- LOG IT. Shipped without this first time round, which made
                -- "did the avoidance work?" unanswerable from the log -- zero
                -- stuck-recoveries reads identically whether we deflected
                -- perfectly or were never blocked at all. Debug level, and only
                -- on a fresh scan (max one per DEFLECT_EVERY), so it cannot spam.
                -- THESE LINES DELIBERATELY CARRY NO src=/wp=.
                --
                -- They used to. The intent was right -- a deflection means we
                -- drove INTO geometry, so "what told us to drive there" is the
                -- question -- but this is _chaseTick, and CHASE HAS NO ROUTE.
                -- Chase() nils _points when it starts from idle (steering.lua:656)
                -- and leaves a stale list otherwise, and no chase code ever
                -- writes _pathSrc (only MoveTo does: steering.lua:1467, 1546,
                -- 1565, 1615). MEASURED LIVE: idx=1 pts=nil active=false
                -- src=grid -- src still read "grid" with no path in hand.
                --
                -- So both fields described a route we were not following, in the
                -- exact lines that get read as evidence about the route. chase=1
                -- is the honest answer: there is no waypoint source to name.
                if open then
                    AA.Log:Debug("Steering", "deflect: line blocked, steering %.0f deg off (%d open of %d rays) chase=1",
                        math.deg(abs(angleDelta(bearing, open))),
                        (scan and scan.openCount) or 0, (scan and scan.n) or 0)
                else
                    AA.Log:Debug("Steering", "deflect: line blocked and nothing open (%d walls), driving straight chase=1",
                        (scan and scan.wallCount) or 0)
                end
            end
            if self._deflectTo then want = self._deflectTo end
        else
            if self._deflectTo then
                AA.Log:Debug("Steering", "deflect: line clear again, resuming direct")
            end
            self._deflectTo = nil             -- line is clear; drop any deflection
        end
    end

    local degrees = math.deg(abs(angleDelta(facing, want)))
    local driving = (degrees <= cfg.MOVE_CONE)
    if fmPlan and AA.FaceMove then
        -- Face-moving: the keys for where we walk (the deflected bearing)
        -- relative to where we look (the mob).
        local k
        if fmPlan.align and AA.FaceMove.AlignedKeys then
            k = AA.FaceMove.AlignedKeys(facing, fmPlan.face, want)   -- kite: backpedal once facing the mob
        else
            k = AA.FaceMove.KeysFor(math.deg(angleDelta(facing, want)))
        end
        self:_reconcile(k)
        driving = (k.forward or k.back or k.left or k.right) and true or false
    else
        self:_reconcile({ forward = driving })
    end

    -- === STUCK DETECTION ON THE CHASE PATH ==============================
    --
    -- Owner 2026-08-16: "i just watched the bot run into the centre of an arena,
    -- look at a coffin and stand still. you can actually jump ontop of this
    -- coffin".
    --
    -- That is this function's fault. When Chase replaced plant-and-path it also
    -- replaced the whole Follow state machine, and the stuck ladder lives in
    -- THERE -- I wrote "no stuck tracking" in the comment above as though it were
    -- a simplification. It is not: under Chase (all melee glue and healer
    -- team-follow) walking into something had NOTHING watching, so the character
    -- pushed forward against it indefinitely.
    --
    -- The owner's detail is the proof and the fix: you can JUMP onto that coffin,
    -- and jump is rung one of the ladder. It would have cleared it immediately.
    --
    -- Kept deliberately simpler than _recoverStuck: that ladder is built around a
    -- waypoint corridor it can re-plan, and a chase has no corridor -- the goal
    -- moves. So this is jump-first (clears kerbs, steps, coffins, doorway lips),
    -- then hand off to the full ladder only if jumping twice did not help.
    if driving and d <= CHASE_BODY_YD then
        self._chaseLastPos, self._chaseStuckAt, self._chaseJumps = nil, nil, 0
    elseif driving then
        local lp = self._chaseLastPos
        if lp and dist2D(lp.x, lp.y, px, py) > cfg.STUCK_EPS then
            self._chaseLastPos = { x = px, y = py }
            self._chaseStuckAt = nil
            self._chaseJumps = 0
        else
            if not lp then self._chaseLastPos = { x = px, y = py } end
            local now3 = GetTime()
            self._chaseStuckAt = self._chaseStuckAt or now3
            if (now3 - self._chaseStuckAt) >= CHASE_STUCK_S then
                self._chaseStuckAt = now3
                -- Stuck while face-moving: the plain run from here (for this
                -- step), then the chase's own jumps and ladder.
                if self._fm then self:_fmDrop("chase stuck", true) end
                self._chaseJumps = (self._chaseJumps or 0) + 1
                -- NEVER JUMP WHILE SWIMMING. JumpOrAscendStart does not clear
                -- an obstacle in water -- it makes the character bob toward
                -- the surface and sink again, which produces no horizontal
                -- progress, so the stuck timer re-fires and it bobs forever.
                -- Owner, 2026-09-24: "in water im still jumping lol....
                -- jumping and fighting isnt good" -- this is the chase path,
                -- which is exactly the one running during a fight.
                --
                -- The jump budget is still SPENT, deliberately: a chase that
                -- cannot make progress in water should reach the real ladder
                -- (which can strafe and ultimately declare a hard stuck)
                -- rather than sit here silently doing nothing at all.
                local swimming = AA.SafeBool(false, IsSwimming)
                if swimming then
                    AA.Log:Debug("Steering", "chase stuck but swimming, not jumping")
                elseif self._chaseJumps <= CHASE_JUMPS then
                    press("JumpOrAscendStart")
                    AA.Log:Debug("Steering", "chase stuck %.1fs, jump %d/%d",
                        CHASE_STUCK_S, self._chaseJumps, CHASE_JUMPS)
                else
                    -- Jumping did not clear it. Fall through to the real ladder,
                    -- which can strafe and, at the end, declare a hard stuck.
                    AA.Log:Debug("Steering", "chase stuck past %d jumps, handing to the ladder",
                        CHASE_JUMPS)
                    self._chaseLastPos, self._chaseStuckAt, self._chaseJumps = nil, nil, 0
                    self:_recoverStuck(px, py, want)
                end
            end
        end
    else
        -- Turning in place is not being stuck; do not accumulate against it.
        self._chaseLastPos, self._chaseStuckAt = nil, nil
    end

    self._lastMoveAt = GetTime()
    return true
end

-- === ONE TICK'S SCRATCH (perf, 2026-11-22) ===============================
-- The 50 Hz tick allocated 7-12 KB a tick, measured live; on a slow PC the
-- collector's share of that is real frame time. What is in this block is reused
-- across ticks instead of rebuilt: the per-tick settings scope (Steering._cfgTick
-- and Humanise's Enabled memo), the key-set handed to _reconcile (it only READS
-- it), the stuck watchdog's last position, the speed read, and the face-move
-- route-left callback (its inputs set just before the one call that may use it).
-- None of it changes what the tick decides.
do
local wantKeys = {}   -- _reconcile's argument, refilled every time it is used
local function wantOnly(fwd, side)
    wantKeys.forward, wantKeys.back, wantKeys.left, wantKeys.right = fwd, nil, nil, nil
    wantKeys.turnLeft, wantKeys.turnRight = nil, nil
    if side then wantKeys[side] = true end
    return wantKeys
end
-- The stuck watchdog's last position, rewritten in place (nil stays nil until set).
local function notePos(self, px, py)
    local lp = self._lastPos
    if lp then lp.x, lp.y = px, py else self._lastPos = { x = px, y = py } end
end
local function readSpeed()
    local v = GetUnitSpeed and GetUnitSpeed("player")
    return AA.UnwrapNum and AA.UnwrapNum(v) or tonumber(v)
end
-- _fmPlan's distLeft: only called once a FaceMove lease is up, so its inputs are
-- parked here rather than captured by a closure built on every tick.
local fmDL = {}
local function fmDistLeft()
    local px, py, wp, idx, pts = fmDL.px, fmDL.py, fmDL.wp, fmDL.idx, fmDL.pts
    local left = dist2D(px, py, wp.x, wp.y)
    for k = idx + 1, #pts do left = left + dist2D(pts[k - 1].x, pts[k - 1].y, pts[k].x, pts[k].y) end
    local g, last = fmDL.self._goal, pts[#pts]
    if g and last then left = left + dist2D(last.x, last.y, g.x, g.y) end
    return left
end
-- Close the tick's settings scope on the way out, passing every result through.
local function tickClose(...)
    Steering._tc.open = false
    local H = AA.Humanise
    if H then H._tickScope = nil end
    return ...
end

function Steering:_tick()
    -- Open this tick's settings scope (see _cfgTick and Humanise:Enabled). A throw
    -- inside leaves it open only until the next tick opens a fresh one.
    local tc = Steering._tc
    tc.seq, tc.open = tc.seq + 1, true
    local H = AA.Humanise
    if H then
        H._tickSeq = (tonumber(H._tickSeq) or 0) + 1
        H._tickScope = H._tickSeq
    end
    return tickClose(self:_tickBody())
end

function Steering:_tickBody()
    if not self._active then
        -- FACE-ONLY MODE. Not moving, but a caller (a healer holding position)
        -- wants to keep looking at a world point. Turn toward it here, at the full
        -- 50Hz loop rate, so it is smooth -- driving it from a 10Hz caller stepped
        -- in visible jerks (owner 2026-08-10: "that turning is FAR TOO CHOPPY").
        -- NEVER WHILE CONTROLLED (owner, 2026-10-30: "the bot shakes left and
        -- right (turns not moves) when stunned or end of game ... looks real bot
        -- like"). Recorded live in Solo Shuffle: this call, at 50 Hz, kept
        -- turning a stunned healer toward its held point -- a character that
        -- turns while stunned is the plainest bot tell there is. The route path
        -- below yields on _blockedBy; this branch never asked. Lazy as well (see
        -- FacePoint): a held face is for a healer standing still, and the target
        -- staying inside the cast cone is all it needs.
        if self._faceGoal and not self:_facingFrozen() then
            self:FacePoint(self._faceGoal.x, self._faceGoal.y, true)
        end
        -- A sparse FaceAngle caller's turn is carried on here, a frame at a time (see FaceAngle).
        local ag = self._angleGoal
        if ag then
            local tNow = (GetTime and GetTime()) or 0
            if (tNow - ag.at) > Steering.FACE_CARRY_S or self:_facingFrozen() then
                self._angleGoal = nil
            else
                self:FaceAngle(ag.want, ag.dist, nil, true)
            end
        end
        -- A stationary turn the heartbeat throttle held back is synced once the turn is done
        -- and FORCE_GAP allows (#115; see heartbeat). Classic only: retail never sets pending.
        if HB.pending and self._angleGoal == nil then heartbeat(true) end
        -- WIGGLE WHILE HOLDING POSITION. This is the caster/healer case: they are
        -- not steering anywhere (_active false) but are parked facing a point, so
        -- without this they stand perfectly still. Melee gets the same treatment
        -- inside _chaseTick.
        --
        -- Only wiggles while there is a face goal -- i.e. deliberately holding on
        -- something -- so an idle bot out of combat does not shuffle on the spot.
        -- _reconcile is called whenever a strafe key is HELD even if the wiggle
        -- just turned off, otherwise that key would stay down with nothing left
        -- to release it (the exact "key held with no matching stop" failure the
        -- header of this file exists to prevent).
        local w = self._faceGoal and self:_wiggleKey() or nil
        if w or self._held.left or self._held.right then
            self:_reconcile(w and wantOnly(nil, w) or wantOnly(nil))
        end
        return
    end

    local now = GetTime()

    -- Feed the session clock so fatigue actually accumulates. This was never
    -- called, which is why Humanise:Fatigue() always read zero.
    local H = AA.Humanise
    if H and H.NoteActivity then pcall(H.NoteActivity, H, now) end

    local blocked = self:_blockedBy()
    if blocked then
        -- Release, but STAY active: a cast finishing or a stun ending should
        -- resume the same path, not abandon it.
        --
        -- Latched, because ReleaseAll is 7 Unlock calls and this runs at 50Hz --
        -- a 3s cast would otherwise cost ~700 calls to re-release keys already
        -- released.
        if not self._yielded then
            self._yielded = true
            self:ReleaseAll()
            AA.Log:Debug("Steering", "yielding: %s", blocked)
        end
        -- The teleport guard forgets the last position (a long hold must not
        -- widen its jump allowance); the first tick after it judges the
        -- route instead (_teleportGuard, review I2).
        if self._tpLast then self._tpResume, self._tpLast = self._tpLast, nil end
        -- Hold the stuck clock open. Without this a cast longer than STUCK_S
        -- means the first tick after it resumes reads as "no progress for 3
        -- seconds" and aborts the path -- standing still was the correct
        -- behaviour, not a stuck.
        self._lastMoveAt = now
        return
    end
    self._yielded = false
    self:_prefetchWindow(now)
    -- MAX_S is a guard against a bad PATH holding keys forever. Chase has no path
    -- and no destination to fail to reach -- it is meant to run for a whole match
    -- -- so the timeout must not apply, or glue would drop after MAX_S.
    if not self._chase and self:_timedOut(now) then
        return self:_finish(false, "timeout")
    end

    local px, py, pz = playerPos()
    local facing = playerFacing()
    if not px or not facing then
        -- Unreadable position or heading: stop moving rather than drive blind.
        self:ReleaseAll()
        return
    end
    local SU = AA.StuckUpload
    if SU and SU.Sample then pcall(SU.Sample, SU, px, py, pz) end

    -- Chase runs INSTEAD of the waypoint machinery: no list, no arrival, no
    -- stuck tracking (there is no fixed goal to make progress toward, and the
    -- tracker is what produced the spurious "goal unreachable" spam).
    if self:_chaseTick(px, py, facing) then return end

    -- Teleported, or walking a route planned from somewhere else: see
    -- _teleportGuard. Ahead of everything that steers by the route.
    if self:_teleportGuard(now, px, py) then return end

    -- Backing off a route that was handed back unchanged (_sameRouteAgain).
    if self._backoff and self:_backoffTick(now) then return end

    if self._stuckPauseUntil and self:_stuckPauseTick(now) then return end

    -- A humanised pause under way (_pauseTick): the keys stay up, the clocks held.
    if self._pause and self:_pauseTick(now, px, py, facing) then return end

    -- Advance past every waypoint already REACHED (inside the arrival radius)
    -- or already PASSED (walked by, outside it). A fast character can clear
    -- more than one in a tick, and steering toward one behind us is how a bot
    -- ends up doubling back. This comment described both halves long before
    -- the code did either; walkedPast is the second half.
    -- BELT AND BRACES on top of the Follow fix above. _active true with no chase
    -- AND no points is a wedge with no correct behaviour -- there is nothing to
    -- steer toward -- so end the run rather than throw on `#nil`. The Follow path
    -- was the measured way in; this makes every other way in harmless too,
    -- because a driver that cannot say where it is going must not hold keys.
    local pts = self._points
    if type(pts) ~= "table" then
        AA.Log:Debug("Steering", "driver active with no waypoints, stopping")
        return self:_finish(false, "no waypoints")
    end
    while self._index <= #pts do
        local i = self._index
        local wp = pts[i]
        -- A shore the water escape chose (aa/systems/water.lua) is only done
        -- with once we are OUT of the water -- reaching it by radius or
        -- walking past it while still swimming is the edge we came from.
        if wp.waterExit and AA.IsSwimming and AA.IsSwimming() then break end
        local final = (i == #pts)
        local base = final and cfg.ARRIVE_FINAL or cfg.ARRIVE
        local radius = arriveRadius(pts, i, wp, final)
        local humanR = (radius ~= base)
        local flat = dist2D(px, py, wp.x, wp.y)
        -- A corner is taken tight (cfg.ARRIVE_CORNER): 2 yd early at a doorway
        -- or a sharp bend is the corner cut that ends in the jamb.
        if (not final) and flat <= radius and i > 1 and isCorner(pts, i) then
            radius = cornerRadius()
        end
        -- The orbit guard below keeps today's radius for a humanised one: a
        -- 0.5-1 yd circle is easily passed without entering it, and a wrong-height
        -- waypoint has no walkedPast rescue (that needs zOk). Neutral and corners
        -- (never humanised): orbitR == radius, exactly as before.
        local orbitR = humanR and math.max(radius, base) or radius
        local zOk = (not wp.z) or (not pz) or abs(wp.z - pz) <= cfg.ARRIVE_Z
        -- THE SERVER'S HEIGHT COUNTS TOO (2026-10-20, Stonebull Lake bridge).
        -- wp.z is the client's re-snap (nav.lua snapZ); wp.mesh_z is the floor
        -- the corridor was planned on. A re-snap that fell through a bridge deck
        -- put corners 4.6 yd under it, and a character standing on the deck
        -- beside one could never tick it off. Standing at the planned height
        -- is standing on the planned floor.
        if not zOk and pz and wp.mesh_z and abs(wp.mesh_z - pz) <= cfg.ARRIVE_Z then
            zOk = true
        end
        -- ORBIT GUARD. Inside the radius but at the wrong height, with no way to
        -- climb or drop to it, the driver turns in place round the corner with
        -- forward withheld -- and the stuck watchdog only watches while forward
        -- is held, so nothing ended it before MAX_S. On firm ground (not
        -- swimming, not falling) ORBIT_S of that means the height is wrong, not
        -- the position: take the corner as reached and walk on.
        local orbitTook = false
        if (not zOk) and flat <= orbitR then
            local o = self._zOrbit
            if not o or o.i ~= i or o.pts ~= pts then
                self._zOrbit = { i = i, pts = pts, since = GetTime() }
            elseif (GetTime() - o.since) >= cfg.ORBIT_S
                and not (AA.IsSwimming and AA.IsSwimming())
                and not AA.SafeBool(false, IsFalling) then
                AA.Log:Debug("Steering", "waypoint %d is %.1f yd %s us and %.1f yd across, taking it as reached.",
                    i, abs(wp.z - pz), wp.z < pz and "below" or "above", flat)
                self._zOrbit = nil
                zOk, orbitTook = true, true
            end
        end
        -- orbitTook: taken by the guard, which may be outside a humanised radius
        -- (never outside it on the neutral path, where orbitR == radius).
        if (flat <= radius or orbitTook) and zOk then
            self._index = i + 1
        elseif (not final) and zOk and i > 1
            and walkedPast(px, py, pts[i - 1].x, pts[i - 1].y, wp.x, wp.y) then
            -- Walked past without ever coming inside `radius`. The comment
            -- above has always claimed this loop did that; until now only
            -- proximity did, so a waypoint clipped at 3 yd pulled the driver
            -- backwards. See walkedPast.
            --
            -- `not final` IS THE ARRIVAL GUARANTEE, and it is structural
            -- rather than a tolerance. Projection can raise _index to at most
            -- #pts, never past it, so this branch can NEVER reach _exhausted
            -- and can never manufacture the "arrived" verdict that cb726363
            -- was written to stop. Overshooting the last waypoint by a yard
            -- turns the character round to collect it, which is right: the
            -- last waypoint is the end of the route, and opts.goal stays the
            -- only authority on whether that is the destination.
            --
            -- `i > 1` because waypoint 1 has no incoming segment to project
            -- against. It does not need one -- see the index-2 note in Follow.
            self._index = i + 1
        else
            break
        end
    end

    -- OFF COURSE -> REJOIN AHEAD (owner, 2026-09-30). The walked-past skip
    -- above only fires within cfg.PASSED_CORRIDOR of the line; further off, the
    -- driver used to turn round and walk back to the waypoint it missed. Rejoin
    -- at the nearest route point AHEAD instead -- never backwards, never past
    -- the final waypoint (rejoinIndex returns at most #pts).
    -- NOT at index 1 (2026-10-01): with no incoming segment, "off course" could
    -- only be measured as the distance to waypoint 1 itself -- and a waypoint 9
    -- yd AHEAD is simply the next corner. Measured live: every new batch logged
    -- "off course by 9-10 yd -- rejoining at waypoint 2" and cut that corner.
    if self._index > 1 and self._index <= #pts then
        local i = self._index
        local cur, prev = pts[i], pts[i - 1]
        local off = segClosest(px, py, prev.x, prev.y, cur.x, cur.y)
        if off > cfg.PASSED_CORRIDOR then
            local j = rejoinIndex(pts, i, px, py, pz, false)
            -- Never rejoin past a water-exit shore while still swimming.
            if j and j > i and AA.IsSwimming and AA.IsSwimming() then
                for k = i, j - 1 do
                    if pts[k].waterExit then j = k break end
                end
            end
            if j and j > i then
                AA.Log:Debug("Steering", "off course by %.0f yd, rejoining at waypoint %d (was %d).", off, j, i)
                self._index = j
            end
        end
    end

    if self._index > #pts then
        return self:_exhausted(px, py)
    end

    -- Spinning on one waypoint without getting anywhere: give it up (_spinGuard).
    if self:_spinGuard(now, px, py, facing, pts) then
        if not self._active then return end
        pts = self._points
        if self._index > #pts then return self:_exhausted(px, py) end
    end

    -- A waypoint just reached: a humanised pause may begin here (_pauseMaybe;
    -- neutral returns at once).
    if self:_pauseMaybe(now, px, py, facing, pts) then return end

    local wp = pts[self._index]
    local bearing = atan2(wp.y - py, wp.x - px) % TWO_PI

    -- In the water: rise when under, jump out at an edge (aa/systems/water.lua).
    if AA.Water and AA.Water.FollowTick then
        pcall(AA.Water.FollowTick, AA.Water, self, now, px, py, pz, wp)
    end

    -- Look before walking into it. Placed HERE, above the `recovering` read
    -- below, so that a recovery this starts takes effect on THIS tick -- the
    -- block below picks up self._recover and swaps the bearing for the detour
    -- immediately, rather than letting one more tick of forward go in first.
    -- A game object the route walks into is walked round (_objectsAhead). It
    -- can change the point list: re-read the waypoint and bearing after it.
    if self:_objectsAhead(now, px, py, pz) then
        pts = self._points
        wp = pts[self._index]
        bearing = atan2(wp.y - py, wp.x - px) % TWO_PI
    end
    self:_blockedAhead(now, px, py, pz, wp, bearing)
    if self._active then self:_wallAhead(now, px, py, pz, pts, wp) end
    -- _blockedAhead can END the Follow (a confirmed block with its re-routes
    -- spent). Its return value was ignored here, so the tick carried on,
    -- pressed forward again, and nothing was left to release it (review,
    -- 2026-10-02). Nothing below may run for a move that is over.
    if not self._active then return end

    -- === RECOVERY OVERRIDES THE BEARING =================================
    --
    -- MEASURED DEFECT: recovery used to act directly on the keys and was then
    -- immediately undone. The tick reconciles to `forward = <in cone>` on EVERY
    -- pass (0.03 s), so a strafe set by the recovery survived about one frame
    -- and the character carried straight on into the obstacle -- exactly what
    -- the log showed. A recovery that fights the tick always loses.
    --
    -- So recovery is a STATE the tick honours, not a set of key presses. While
    -- it is active the target bearing becomes the detour, forward is withheld,
    -- and the stuck watchdog is paused so the recovery is not itself judged as
    -- a stuck.
    local recovering = self._recover ~= nil
    if recovering then
        if now >= self._recover.deadline then
            -- Turned as far as we are going to; hand over to the replan.
            self:_endRecovery("timeout")
            recovering = false
        else
            bearing = self._recover.bearing
        end
    end

    -- A Follow steers at a point further along the route, not at the waypoint
    -- itself (aimBearing). `bearing` stays the waypoint's: the stuck ladder,
    -- the slope sample and the stall check below are all about that waypoint.
    local aim = bearing
    -- AIM FROM WHERE WE WILL BE, NOT WHERE WE ARE (2026-11-20). Measured live: the direction the
    -- character actually travels matches its facing from ~0.2 s EARLIER -- a facing write only bends
    -- the walk after the client's own movement update. Steering at the line from the present position
    -- with that delay in the loop over-corrected into a weave: on the owner's client the facing turned
    -- 88 deg per 10 yd on routes that turn 23 (115 on a dead-straight one), up to 2.5 yd off the line.
    -- tools/livemon/route_vs_trace.lua measures it; a 0.2 s delay reproduces it offline.
    -- So the aim is taken from the position the current motion will carry us to after that delay.
    local apx, apy = self:_leadPos(px, py, now, facing)
    -- ...EXCEPT while FaceMove drives the keys (self._fm: last tick's plan). The character then
    -- strafes or backpedals with the facing on the mob, so the facing history is not the walk and
    -- the projection lands off to the side: the aim swung and the keys came out as a brief back key.
    -- The history and speed above still update, so the lead is warm again when the lease ends.
    if self._fm then apx, apy = px, py end
    -- ...and from the node THAT point is walking to (Steering._leadIndex), not the character's.
    -- A lead point already PAST the final node is no place to aim from (the aim from it points back
    -- at the end, 180 deg, and forward dropped a yard short of every destination): aim from where we
    -- stand until the character itself arrives.
    if not recovering then
        -- (no lead point -- retail, standing still -- is the plain aim, exactly as before)
        local hasLead = apx ~= px or apy ~= py
        local li = hasLead and Steering._leadIndex(pts, self._index, apx, apy) or self._index
        local zb, za = pts[#pts], pts[#pts - 1]
        if hasLead and li == #pts and za and ((apx - zb.x) * (zb.x - za.x) + (apy - zb.y) * (zb.y - za.y) > 0
                                  or dist2D(apx, apy, zb.x, zb.y) < 1.0) then
            apx, apy = px, py
        end
        aim = aimBearing(pts, li, apx, apy)
    end
    local delta = angleDelta(facing, aim)
    local degrees = abs(delta) * 180 / pi

    if recovering then
        -- Facing achieved. Stop turning and replan from where we now stand.
        if degrees <= cfg.TURN_DEADZONE then
            self:_endRecovery("faced")
            return
        end
    end

    -- Stuck watchdog. Only meaningful while we are actually asking to move --
    -- forward, or any keys a face-move held (_fmMoving; position based, so a
    -- backpedal is watched exactly like a run).
    if (not recovering) and (self._held.forward or self._fmMoving) then
        -- === FORWARD HELD BUT NOT MOVING (2026-10-01) ====================
        --
        -- MEASURED live mid-stuck on classic_beta: forward held, facing the
        -- target exactly (207 vs 207 deg), GetUnitSpeed("player") = 0. Run
        -- speed reads 7 even when running INTO a wall, so 0 means the game is
        -- not moving the character at all -- the forward key was released
        -- behind our back (a cast, a loot window, sitting...). Keys are only
        -- pressed on OUR transitions, so it was never pressed again and the
        -- stuck ladder jumped at an open road. Re-press it: release, then
        -- press, at most once a second. An unreadable speed does nothing.
        local spd
        local okS, sv = pcall(readSpeed)
        if okS then spd = sv end
        if spd == 0 then
            self._zeroSpeedSince = self._zeroSpeedSince or now
            if (now - self._zeroSpeedSince) >= 0.3
               and (now - (self._lastRepressAt or 0)) >= 1.0 then
                self._lastRepressAt = now
                self._zeroSpeedSince = nil
                -- Every movement key we hold, not only forward (review L4):
                -- a face-move backpedal or strafe the client dropped is
                -- re-pressed the same way.
                local again = {}
                for _, key in ipairs({ "forward", "back", "left", "right" }) do
                    if self._held[key] then
                        press(KEYS[key][2])
                        press(KEYS[key][1])
                        again[#again + 1] = key
                    end
                end
                AA.Log:Debug("Steering", "%s held but not moving, re-pressing.", table.concat(again, "+"))
            end
        else
            self._zeroSpeedSince = nil
        end
        local lp = self._lastPos
        if lp and dist2D(lp.x, lp.y, px, py) > cfg.STUCK_EPS then
            self._lastMoveAt = now
            notePos(self, px, py)
            -- Real progress clears the ladder. Without this, five separate
            -- snags over a long route would escalate straight to give-up even
            -- though every one of them was recovered from.
            --
            -- REAL means PAST THE STALL, not merely moved (2026-10-14). Owner,
            -- stuck on a Mighty Blaze fire in Durotar: the log read
            --   stuck at (1950, -4340) -- STEP ahead ..., jumping (1)
            -- seven times, four seconds apart. Each failed jump moved the
            -- character more than STUCK_EPS -- up, and back off the rim -- so
            -- the ladder cleared and the next stall began again at attempt 1:
            -- it never reached the sidestep or the detour. Once a ladder has
            -- started, only getting STUCK_CLEAR_YD from where it began clears it.
            local sp = self._stuckPos
            if (self._stuckAttempts or 0) == 0 or not sp
               or dist2D(sp.x, sp.y, px, py) > cfg.STUCK_CLEAR_YD then
                self._stuckAttempts, self._hardStuck = 0, false
                self._stuckPos = nil
                self._stuckBacked = nil
            end
            self:_blockedProgress(px, py)
    self._waterEscapeSince, self._waterEscapeLoggedAt = nil, nil
        elseif not lp then
            self._lastMoveAt = now
            notePos(self, px, py)
        elseif (now - self._lastMoveAt) > cfg.STUCK_S then
            if self._fm then self:_fmDrop("stuck") end
            if not self:_recoverStuck(px, py, bearing) then
                self._stats.stucks = self._stats.stucks + 1
                -- Only what the rays saw: "clear" can be a mob or a player in the
                -- way, and a named object already has its own circle.
                local seen = self._blk and self._blk.class
                -- A FRESH "solid ahead" in this same ladder counts too, on Forever
                -- (#117: a low log read "solid ahead", strike 1 was route_fault and
                -- the give-up left no mark, so the next plan ran the same corridor).
                if seen ~= "wall" and seen ~= "low" and self._hardStuck and self._lp and self._lp.solidSeen
                   and AA.Flavour and AA.Flavour.IsClassic and AA.Flavour:IsClassic() == true then
                    seen = "wall"
                end
                if seen == "wall" or seen == "low" then
                    local _, _, gz = playerPos()
                    self:_noteStuckSpot(px, py, gz, bearing, "gave up stuck")
                end
                -- Say WHAT stopped us when we know (aa/systems/blocked.lua).
                return self:_finish(false, self._blockedWhy or "stuck")
            end
            -- _recoverStuck can end the Follow itself (a confirmed block that
            -- has used up its re-routes); nothing below may run for a move
            -- that is over.
            if not self._active then return end
            -- Restart the clock so the recovery gets a full window to work in.
            self._lastMoveAt = now
            notePos(self, px, py)
        end
    else
        self._lastMoveAt = now
        notePos(self, px, py)
    end

    -- FACE THE MOB WHILE MOVING (see _fmPlan). Never while recovering, nor on
    -- a leg that must leave the water first.
    local fmPlan
    if (not recovering) and not wp.waterExit then
        fmDL.px, fmDL.py, fmDL.wp, fmDL.idx, fmDL.pts, fmDL.self = px, py, wp, self._index, pts, self
        fmPlan = self:_fmPlan(now, px, py, facing, aim, fmDistLeft)
    else
        self._fm = nil
    end

    -- === TURNING: RATE-LIMITED, NEVER SNAPPED ============================
    --
    -- SetPlayerFacing is MEASURED to turn the BODY, not the camera:
    --   facing 211.5 -> 301.5 (wanted 301.5, off 0.0)
    --   walked 8.3 yd toward 301.5 deg, off wanted by 0.0
    -- (V1's fishing note said camera-only; that is wrong on NilName.)
    --
    -- But it is used as a RATE-LIMITED STEPPER, never a teleport (owner,
    -- explicit: "we DO NOT want to SNAP FACE, we want it to look human as
    -- possible"). An instant 180 is the single most obvious bot tell there is.
    --
    -- The model is a mouse-look player:
    --   * inside FLICK_DEG -- apply it directly. A human micro-adjusting with
    --     the mouse covers this in one frame anyway, so stepping it would look
    --     MORE robotic, not less.
    --   * beyond that -- turn at a capped rate that EASES with the remaining
    --     angle: quick while far, slowing as it lines up, exactly like a hand
    --     decelerating onto a target rather than a servo running to a stop.
    --   * the rate carries a per-session personality (+/-20%) so two sessions
    --     never turn identically, and the whole thing is jittered per tick.
    self._turnRate = turnRateNow(self)

    local dt = now - (self._lastTurnAt or now)
    self._lastTurnAt = now
    -- THE TURN CREDITS AT MOST A FEW FRAMES, however long since the last tick (2026-11-20). Every
    -- step below is `rate * dt`, and this only reset dt when the gap passed 0.5 s: at a route start
    -- _lastTurnAt is still the PREVIOUS route's time and after any frame hitch the gap is 0.1-0.5 s,
    -- so the first step was up to 0.5 s of turning at once -- measured live as 100-180 degree snaps
    -- (500-1,600 deg/s in one 0.1 s sample) at every `i2` route start and fight start. A hitch now
    -- just delays the turn, like a frozen frame would for a hand on a mouse.
    if dt <= 0 or dt > 0.5 then dt = cfg.TICK elseif dt > 0.06 then dt = 0.06 end

    -- ONE FACING OWNER PER TICK (aa/systems/face_owner.lua): a rotation's cast
    -- face holds the turn for a bounded window, so the two do not alternate
    -- tick by tick. Not turning is not being stuck -- hold the clock open.
    local FO = AA.FaceOwner
    local mayTurn = true
    if FO and FO.MoveMayTurn then
        local okT, may = pcall(FO.MoveMayTurn, FO, now)
        mayTurn = (not okT) or may ~= false
    end
    -- The heading error the forward cone below judges: the route's aim, or a
    -- humanised walk's own wanted heading (its line moved by the wobble, its aim
    -- taken further round a bend by the inside line) -- the facing follows that
    -- one, and judging it against the plain aim held forward off for good once
    -- (the two are tens of degrees apart close to a bend). Neutral: `degrees`.
    local moveDeg = degrees
    -- Another turner owns the facing this tick: it lands its own heading, so
    -- the facing no longer carries the wobble (see _wobbleFor).
    if not mayTurn or fmPlan or recovering then
        self:_wobbleReset()
        self._coastUntil = nil
    end
    if not mayTurn then
        self._lastMoveAt = now
    elseif fmPlan then
        -- Face-moving: the same eased turner, toward the MOB.
        local fd = self:_fmTurnDelta(facing, fmPlan.face)
        self:_followTurn(now, facing, fd, abs(fd) * 180 / pi, dt)
    elseif not recovering and Steering.EXACT_PATH then
        -- FOLLOW THE NAV PATH DOWN TO THE T (owner, 2026-11-20: "the nav server gives us a path...
        -- we should then follow that path down to the T. no in game variation ... i dont want the
        -- bot to traverse OFF the path"). No heading wobble, no sideways line shift, no inside-line
        -- corner cut, no overshoot, no coast: each of those moves the character off the route on
        -- purpose. The aim is the route itself, read from where the delayed movement will put us
        -- (_leadPos). Micro-breaks (pauses, look-arounds) and jumps live elsewhere and stay.
        self:_wobbleReset()
        self._coastUntil = nil
        -- A bend taken running turns at cfg.ROUTE_TURN_RATE; standing (a route start, a stop at a
        -- corner) the turn on the spot keeps the full rate. _fwdLatch is last tick's forward (one tick
        -- stale at a route start or a resume: one 0.06 s-capped step at the lower rate, nothing more).
        self:_followTurn(now, facing, delta, degrees, dt, self._fwdLatch == true)
    elseif not recovering then
        -- Walking a route: eased, exact, and no deadzone-then-flick. See
        -- _followTurn. The block below is the recovery turn, unchanged.
        -- A humanised heading wobble rides on the wanted heading (_wobbleFor;
        -- 0 when neutral, and then this is exactly the call it always was).
        local wob, wlat = self:_wobbleFor(now, pts, px, py)
        -- and the inside line beside it (_insideLine; neutral: wlat as is, 0, 0)
        local icut
        wlat, icut = self:_insideLine(now, pts, px, py, wlat)
        local wd, wdeg = delta, degrees
        if wob ~= 0 or wlat ~= 0 or icut then
            wd = angleDelta(facing, (aimBearing(pts, self._index, apx, apy, wlat, icut) + wob) % TWO_PI)
            wdeg = abs(wd) * 180 / pi
            moveDeg = wdeg
        end
        -- and, rarely, an overshoot past the bearing (_overshoot; neutral: 0)
        local osOff = self:_overshoot(now, facing, wd, px, py)
        if osOff ~= 0 then
            wd = angleDelta(0, wd + osOff)
            wdeg = abs(wd) * 180 / pi
            moveDeg = wdeg
        end
        -- An occasional brief COAST (F3, humanised walks only): forward held, the facing left
        -- alone for a short spell on a clear straight (_coasting).
        local coasting = self:_coasting(now, facing, wd, wdeg, pts, px, py)
        local turned = false
        if not coasting then turned = self:_followTurn(now, facing, wd, wdeg, dt) end
        if self._wobPend and not coasting then self:_wobbleNudge(turned, facing, now) end
    elseif degrees > cfg.TURN_DEADZONE then
        local step
        if degrees <= cfg.FLICK_DEG then
            -- Rate-limited, NOT instant. This branch used to be `step = delta`,
            -- which teleported the 8-22 degree band -- exactly the size of an
            -- arena target swap, and the source of the reported snapping.
            local maxStep = math.rad(cfg.FLICK_RATE * dt) * (0.9 + math.random() * 0.2)
            step = (delta > 0) and math.min(delta, maxStep) or math.max(delta, -maxStep)
        else
            -- Ease: full rate at >=90 deg out, tapering to a third near the end.
            local ease = math.min(1, math.max(0.33, degrees / 90))
            local maxStep = math.rad(self._turnRate * ease * dt)
            -- Per-tick jitter so the sweep is not perfectly linear.
            maxStep = maxStep * (0.9 + math.random() * 0.2)
            step = (delta > 0) and math.min(delta, maxStep) or math.max(delta, -maxStep)
        end

        local target = (facing + step) % TWO_PI
        local sf = native("SetPlayerFacing")
        if type(sf) == "function" then
            setWorldFacing(sf, target)
            -- Push it server-side, per the NilName doc's note on SetPlayerFacing.
            heartbeat(false, step)
        end
    end

    -- Movement stays on HELD KEYS (owner: "id prefer using keys being held").
    -- Only forward is driven; turning is handled above, so the turn keys are
    -- never held and cannot fight the facing.
    -- Withheld while recovering: the whole point is to STOP pushing into the
    -- thing that stopped us, turn, and re-route.
    -- A corner close ahead narrows the cone (cfg.CORNER_CONE): line up with it
    -- before running at it, instead of 60 degrees of slack into the jamb.
    local cone = cfg.MOVE_CONE
    if (not recovering) and self._index > 1 and wp and not fmPlan
       and dist2D(px, py, wp.x, wp.y) <= cfg.CORNER_NEAR_YD and isCorner(pts, self._index) then
        -- A door / narrow / offmesh waypoint keeps the tight cone: that is the jamb
        -- the cone was narrowed for. Only a plain bend flows.
        cone = (not skipFlagged(wp)) and humStyled() and cfg.CORNER_CONE_FLOW or cfg.CORNER_CONE
    end
    -- (only the plain cone: a corner's tightened cone exists to line up before the jamb)
    local coneNow = (self._fwdLatch and cone == cfg.MOVE_CONE) and (cone + cfg.CONE_HYST) or cone
    local runningStraight = (not recovering) and (moveDeg <= coneNow)
        and not (self._wallHoldUntil and now < self._wallHoldUntil)
    self._fwdLatch = runningStraight and not fmPlan or false
    local jumpRun, moving = runningStraight, runningStraight
    if fmPlan then
        -- Face-moving: the keys KeysFor picked. A jump or a hurdle look only
        -- on a plain forward run -- both look along the FACING, and a jump
        -- while backing or strafing is not a run's jump.
        local k = fmPlan.keys
        self._sidestepUntil, self._sidestepKey = nil, nil
        self:_reconcile(k)
        moving = (k.forward or k.back or k.left or k.right) and true or false
        jumpRun = (k.forward and not (k.back or k.left or k.right)) and true or false
    -- A shoulder sidestep (see _recoverStuck) holds its strafe for SIDESTEP_S
    -- through this per-tick rebuild, which would otherwise drop it next frame.
    elseif self._sidestepUntil and now < self._sidestepUntil and runningStraight then
        self:_reconcile(wantOnly(true, self._sidestepKey))
    else
        self._sidestepUntil, self._sidestepKey = nil, nil
        self:_reconcile(wantOnly(runningStraight))
    end
    self._fmMoving = (fmPlan ~= nil) and moving
    -- Only ever while forward is actually held: a jump belongs to a run, and the
    -- tick reaches here while recovering or turning too.
    self:_periodicJump(degrees, jumpRun)
    self:_hurdleAhead(now, px, py, pz, facing, degrees, jumpRun)
    if not self._active then return end
    self:_slopeSample(now, px, py, pz, bearing, moving)
    self:_nodeStall(now, px, py, pz, wp, bearing, moving)
end
end   -- one tick's scratch

-- === THE CEILING IS ABOUT PROGRESS (2026-11-07) =========================
-- Distance ALONG the route: the legs up to the waypoint behind the target plus
-- the character's signed projection on the current leg. _timedOut keeps the
-- BEST value seen (a high-water mark that only rises) and counts progress only
-- when this beats it by cfg.PROGRESS_YD, so a character that loops or
-- oscillates inside that margin gains nothing. A replan or window swap hands
-- over a new points table: the best value is rebased to the new table, and the
-- clock is not touched.
local function routeAlong(pts, idx, px, py)
    if idx <= 1 then return 0 end
    local along = 0
    for i = 2, idx - 1 do along = along + dist2D(pts[i - 1].x, pts[i - 1].y, pts[i].x, pts[i].y) end
    local a, b = pts[idx - 1], pts[idx]
    if not (a and b) then return along end
    local dx, dy = b.x - a.x, b.y - a.y
    local len = sqrt(dx * dx + dy * dy)
    if len < 1e-4 then return along end
    local t = ((px - a.x) * dx + (py - a.y) * dy) / len
    if t > len then t = len end
    return along + t
end

-- True when this Follow has made no real progress for cfg.MAX_S, or has outlived
-- the route-scaled hard cap. Sampled every cfg.PROGRESS_EVERY: it costs a loop
-- over the waypoints behind us. An unreadable position is "no sample", never a
-- timeout by itself.
function Steering:_timedOut(now)
    local startedAt = self._startedAt or now
    if not self._chk or now - self._chk >= cfg.PROGRESS_EVERY then
        self._chk = now
        local pts = self._points
        local px, py = playerPos()
        if type(pts) == "table" and px and (self._index or 1) <= #pts then
            local along = routeAlong(pts, self._index or 1, px, py)
            self._hardCap = nil
            if self._progPts ~= pts then
                -- A new route (a replan) rebases the yardstick; the clock keeps running,
                -- so a replan loop gains nothing.
                self._progPts, self._progBest = pts, along
            elseif along >= (self._progBest or 0) + cfg.PROGRESS_YD then
                self._progBest, self._progressAt = along, now
            end
        end
    end
    local since = self._progressAt or startedAt
    if (now - since) > cfg.MAX_S then return true end
    if (now - startedAt) <= cfg.MAX_S then return false end
    local cap = self._hardCap
    if not cap then
        local pts = self._points
        local len = 0
        if type(pts) == "table" then
            for i = 2, #pts do len = len + dist2D(pts[i - 1].x, pts[i - 1].y, pts[i].x, pts[i].y) end
        end
        local g, sp = self._goal, self._startPos
        if g and g.x and sp then len = math.max(len, cfg.HARD_PATH_FACTOR * dist2D(sp.x, sp.y, g.x, g.y)) end
        cap = len / (cfg.HARD_SPEED_FRAC * cfg.HARD_RUN_YDPS) + cfg.HARD_PAD_S
        cap = math.min(cfg.HARD_MAX_S, math.max(cfg.MAX_S, cap))
        self._hardCap = cap   -- recomputed at the next sample
    end
    return (now - startedAt) > cap
end

-- === LOOK BEFORE YOU WALK ================================================
--
-- Owner, 2026-09-24, twice: "should we not still be using traceline to ensure
-- we dont run straight into shit lol" and "ray tracing needed for if im
-- running head into anything too".
--
-- === THIS PARTLY REVERSES V1, AND HERE IS THE MEASUREMENT THAT EARNS IT ==
--
-- V1 had a client-side wall probe in its movement loop and DELETED it. Its
-- note is quoted verbatim in travel.lua:86-93 and in lidar.lua's header:
--
--     A flat horizontal TraceLine can't distinguish a wall from a ramp/step,
--     so it false-positived on slopes (all over Orgrimmar) and triggered
--     constant replans -> zig-zag.
--
-- That verdict is CORRECT, and it is a verdict about a FLAT HORIZONTAL ray.
-- Measured on the owner's live classic_beta client, standing on open walkable
-- ground, 36 bearings per range:
--
--   FLAT (both ends at the player's own z + 1.7, V1's shape):
--       20 yd  38% blocked      50 yd  57% blocked     100 yd  70% blocked
--   TO THE WAYPOINT'S OWN GROUND Z (this function's shape):
--        5 yd   0/36             10 yd   0/36
--       20 yd   1/36 (2%)        40 yd   6/36 (16%)
--
-- Same native, same flags, same spot: 38% against 0%. The false positives
-- were the ray flying level into rising ground, and a waypoint sits ON the
-- mesh, so tracing to ITS z follows the terrain instead of cutting into it.
-- A ramp no longer reads as a wall because the ray goes up the ramp.
--
-- The second half of the reversal is 02a936a0. V1 traced to whatever corner
-- was next, which on a sparse corridor was tens of yards away -- out in the
-- 16%-and-worse band where the number above says the answer is untrustworthy.
-- AANav now densifies to ~5 yd and the client no longer simplifies that away,
-- so "the next waypoint" is a short hop, and cfg.BLOCK_TRACE_MAX (15 yd)
-- refuses the question entirely whenever it is not.
--
-- Chest height (Lidar:LosBlocked traces at +1.8 both ends) is the third
-- guard, and it is why there is no step/ramp branch here: a kerb, a stair
-- nose or a root blocks ankle height only, so a chest-height ray ignores the
-- whole class of obstacle that a jump would clear anyway.
--
-- ONE THING THE NUMBERS ABOVE DO NOT COVER, stated so nobody reads more into
-- them than they say. They were measured with flags 1048849 -- what
-- AA.Engine.collisionFlags and losFlags both read on the live client -- while
-- the call this function actually makes goes through Lidar:LosBlocked, which
-- traces with lidar.lua's own TRACE_FLAGS = 0x111 (273, "the flag set V1 used
-- everywhere"). Same native, same geometry, possibly a different mask. The
-- SHAPE of the finding is what earns the reversal and does not depend on the
-- mask -- flat-versus-terrain-following is a geometry result -- but the exact
-- 0/36 at 5 yd is not a measurement of the shipped call. Re-measure with 273
-- before quoting those figures as this path's own. Routing through
-- Lidar:LosBlocked rather than calling TraceLine directly is still the right
-- call: one flag convention in the file beats two that can drift.
--
-- === TRIGGER, NOT VETO ==================================================
--
-- A veto -- refuse to steer while the trace says blocked -- is the wrong
-- shape and would be the worse bug. It has no way out: the trace keeps
-- saying blocked, so the character stands still forever, and the one thing
-- that reliably clears a bad reading is MOVING. A bot that will not move
-- because a native said so is worse than one that bumps a rock.
--
-- So this is a trigger, and it triggers the machinery that ALREADY runs. The
-- stuck watchdog reaches the same verdict by a different road -- no progress
-- for cfg.STUCK_S (2.5 s) -- and hands it to _recoverStuck, which scans,
-- picks an opening and calls _beginRecovery, which ends in _requestReplan.
-- All this does is get there ~2.5 s sooner, without spending a rung of the
-- stuck ladder. Nothing new is invented: same recovery, same replan, same
-- bounds, earlier.
--
-- === IT FAILS SAFE AT EVERY STEP ========================================
--
-- Every exit below is "carry on walking", and that is deliberate. No
-- TraceLine, an unreadable z, a pcall that throws, no Lidar, no opening to
-- turn toward -- all of them return false, which is precisely today's
-- behaviour with the stuck watchdog still 2.5 s behind as the backstop. The
-- worst case of this whole function is that it does nothing.
function Steering:_blockedAhead(now, px, py, pz, wp, bearing)
    -- Nothing to do while already recovering or already waiting on a route,
    -- and pz is required: without it there is no ray to cast.
    if self._recover or self._replanning or not pz then return false end
    if now < blockCooldownUntil then return false end

    -- Out of the range the measurement supports. Forget any part-confirmed
    -- block with it -- it was about a different question.
    if dist2D(px, py, wp.x, wp.y) > cfg.BLOCK_TRACE_MAX then
        self._blockedSince = nil
        return false
    end

    if self._blockTraceAt and (now - self._blockTraceAt) < cfg.BLOCK_TRACE_S then
        return false
    end
    self._blockTraceAt = now

    -- lineHitsWall already pcalls, already caches, and already returns FALSE
    -- for "TraceLine unavailable" and for a throw -- it was written for the
    -- straight-line fallback with the same fail-open rule this needs.
    -- Chest height at BOTH ends -- see cfg.BLOCK_TRACE_LIFT. Foot-to-foot made
    -- ordinary terrain, and any waypoint whose z is a few yards out, read as a
    -- wall.
    local lift = cfg.BLOCK_TRACE_LIFT
    if not lineHitsWall(px, py, pz + lift, wp.x, wp.y, (wp.z or pz) + lift) then
        self._blockedSince = nil
        return false
    end

    -- Blocked. Believe it only once it has persisted -- see BLOCK_CONFIRM_S.
    self._blockedSince = self._blockedSince or now
    if (now - self._blockedSince) < cfg.BLOCK_CONFIRM_S then
        -- Remember where we were when the block was first seen, so the check
        -- below can ask whether it has cost us anything.
        self._blockPx, self._blockPy = self._blockPx or px, self._blockPy or py
        return false
    end

    -- === A BLOCKED LINE IS NOT A BLOCKED ROUTE IF WE ARE STILL WALKING ====
    --
    -- Owner, 2026-09-29, on the Aldrassil tree: "seem to be struggling now to
    -- climb this tree... its giving me a route, bot is running the route and
    -- then path spawns behind the polayer again so it spins aroudn!!!!!!!!!!!!!!"
    -- The log, three lines in a row:
    --
    --   [Steering] waypoint 2 is behind solid geometry at 8 yd -- detouring 315
    --   [Steering] recovery faced -- replanning from current position.
    --   [Steering] replanned, 33 waypoints.
    --
    -- THE TRACE WAS RIGHT AND THE CONCLUSION WAS WRONG. Aldrassil is a spiral
    -- ramp around a trunk, so the straight line from here to a waypoint further
    -- up the spiral goes THROUGH the tree -- by construction, on every single
    -- tick, for the whole climb. The corridor is routing around solid geometry,
    -- which is its job; the chest-height ray reports that geometry, which is
    -- its job; and putting the two together as "this corridor is no good"
    -- detoured 315 degrees, replanned, and produced a fresh corridor with the
    -- same property. Hence the spin, and hence a route that appears to start
    -- behind the player -- it was replanned while facing backwards.
    --
    -- [NAV-23] already says TraceLine is a TRIGGER, not a veto. This is the
    -- missing half of that: the trigger only means something when the character
    -- is ALSO getting nowhere. Walking into a wall stops the character, so the
    -- position stops changing; walking a curved corridor does not.
    --
    -- The same "walking is not stalling" rule the kill approach and the turn-in
    -- ladder both had to learn -- and for the same reason, that lateral progress
    -- around an obstacle is indistinguishable from failure if you only look at
    -- the distance to the goal.
    local sx, sy = self._blockPx or px, self._blockPy or py
    if dist2D(px, py, sx, sy) > cfg.BLOCK_MOVED_YD then
        self._blockedSince = nil
        self._blockPx, self._blockPy = nil, nil
        return false
    end

    self._blockedSince = nil
    self._blockPx, self._blockPy = nil, nil

    -- This waypoint is behind something and we are not moving. Before turning
    -- round for a new corridor: is a LATER one in plain sight? (_skipAhead)
    if self:_skipAhead(now, px, py, pz, "line blocked") then return false end

    return self:_goAround(now, px, py, pz, bearing, string.format(
        "waypoint %d is behind solid geometry at %.0f yd", self._index, dist2D(px, py, wp.x, wp.y)))
end

-- === A WALL BEFORE CONTACT (2026-11-07) =================================
--
-- _blockedAhead traces player -> the CURRENT waypoint, and throws its 0.3 s
-- confirmation away if the character moved more than a yard, so at run speed it
-- never confirms until the character is pressed against the wall (the 2.5 s
-- stall watchdog is then the real fallback). This looks where the character is
-- GOING instead: a ray cfg.AHEAD_TRACE_YD long along the aim line (the
-- look-ahead output). Flags 0x111 only: it goes through Lidar:LosBlocked, whose
-- TRACE_FLAGS is 0x111. The 0x100000 family crashed classic_beta in M2HitTest.
--
-- STILL A TRIGGER, NEVER A VETO ("a trace alone never re-routes": the Aldrassil
-- ramp, see _blockedAhead). A HIT is a chest-height ray AND a second ray at
-- knee height both blocked: an awning, a lintel or a hanging sign blocks the
-- chest ray only and never counts. It acts only on
--   * PERSISTENCE: cfg.AHEAD_HITS consecutive hits,
--   * CLOSING: the character covered cfg.AHEAD_CLOSE_YD toward the aim between
--     them (a character standing still is the stall watchdog's business),
--   * a chord to the current waypoint that is not READABLY clear while pointing
--     the same way (cfg.AHEAD_CHORD_DEG): two rays along one line that
--     disagree are terrain, not a wall.
-- The ray never reaches past the current waypoint (a waypoint nearer than the
-- ray is a ramp's foot or crest as often as not: the ray stops 0.3 yd short of
-- it, and under cfg.AHEAD_MIN_YD there is nothing to look at), and its far end
-- follows the height toward that waypoint. Every unreadable answer (no
-- TraceLine, a throw, nil) is "unknown": the count restarts and the character
-- keeps walking. Nothing runs under a transport hold, in water, flying or on a
-- taxi, and it shares _blockedAhead's trace clock so the two never fire on the
-- same tick.
--
-- What it does on a confirmed wall is the machinery that already runs: a later
-- waypoint in plain sight (_skipAhead), else _goAround (turn to the opening,
-- replan). With NO opening it does not stop and replan on a ray's word alone:
-- it only lets go of forward for cfg.AHEAD_HOLD_S and leaves the rest to the
-- stall watchdog and _blockedAhead. Not a strike for AA.Blocked: nothing held
-- us up yet. A CONFIRMED hit (cfg.AHEAD_HITS in a row, not necessarily closing)
-- stamps self._solidAt, which tells the stuck ladder "solid ahead" (see
-- _recoverStuck); a hit while pressed on the wall repeats, so it stays fresh.
-- (The state read and the trace are hoisted, not closures built per call; perf 2026-11-22.)
do
local function wallBusy()
    return AA.SafeBool(false, IsSwimming) or AA.SafeBool(false, IsFlying)
        or (AA.IsSwimming and AA.IsSwimming() and true)
        or (AA.IsOnTaxi and AA.IsOnTaxi("player") and true) or false
end
-- One trace from the token bucket `tok`; out of tokens or a throw = unknown (nil).
local function aheadTrace(tok, L, ...)
    if tok.n < 1 then return nil end          -- out of tokens = unknown
    tok.n = tok.n - 1
    local okT, v = pcall(L.LosBlocked, L, ...)
    if not okT then return nil end
    return v
end
function Steering:_wallAhead(now, px, py, pz, pts, wp)
    if self._recover or self._replanning or self._backoff or not pz or not wp then
        self._ahead = nil
        return false
    end
    local L = AA.Lidar
    if not (L and L.LosBlocked) then return false end
    if self._aheadDue and now < self._aheadDue then return false end
    -- Any cooldown (a recovery just ran, or we just eased off): no traces at all.
    if now < blockCooldownUntil or (self._aheadCoolUntil and now < self._aheadCoolUntil) then
        self._ahead = nil
        return false
    end
    -- Stagger with _blockedAhead (its clock is self._blockTraceAt).
    if self._blockTraceAt and (now - self._blockTraceAt) < cfg.AHEAD_STAGGER_S then return false end
    if transportHold() then self._ahead = nil return false end
    local busy = false
    local okB, b = pcall(wallBusy)
    if okB then busy = b end
    if busy then self._ahead = nil return false end
    self._aheadDue = now + cfg.AHEAD_TRACE_S

    -- The token bucket: every trace below costs one.
    local tok = self._tok
    if not tok then tok = { n = cfg.AHEAD_BUCKET, at = now } self._tok = tok end
    tok.n = math.min(cfg.AHEAD_BUCKET, tok.n + (now - tok.at) * cfg.AHEAD_RATE)
    tok.at = now

    local ax, ay = lookAhead(pts, self._index, px, py)
    local dx, dy = ax - px, ay - py
    local d = sqrt(dx * dx + dy * dy)
    local dw = dist2D(px, py, wp.x, wp.y)
    -- The ray stops short of the current waypoint: past it the route turns, and
    -- the ground may rise or fall.
    local len = math.min(cfg.AHEAD_TRACE_YD, d, dw - 0.3)
    if len < cfg.AHEAD_MIN_YD then self._ahead = nil return false end
    local ux, uy = dx / d, dy / d
    local ez = pz
    if wp.z and dw > 0.01 then ez = pz + (wp.z - pz) * math.min(1, len / dw) end

    -- Chest height, then knee height (LosBlocked adds the chest lift itself).
    local hit = aheadTrace(tok, L, px, py, pz, px + ux * len, py + uy * len, ez)
    if hit == nil then self._ahead = nil return false end   -- unknown
    if hit == true then
        local low = aheadTrace(tok, L, px, py, pz - cfg.AHEAD_LOW_DROP, px + ux * len, py + uy * len, ez - cfg.AHEAD_LOW_DROP)
        if low == nil then self._ahead = nil return false end
        hit = (low == true)
    end
    if hit ~= true then self._ahead = nil return false end

    local prev, n, hits = self._ahead, 1, 1
    if prev and (now - prev.at) <= cfg.AHEAD_GAP_S then
        hits = prev.hits + 1
        if ((px - prev.px) * ux + (py - prev.py) * uy) >= cfg.AHEAD_CLOSE_YD then n = prev.n + 1 end
    end
    self._ahead = { n = n, hits = hits, at = now, px = px, py = py }
    -- A first hit is looked at again at once; a character not closing on it
    -- (pressed on something) is looked at seldom.
    if hits < cfg.AHEAD_HITS then
        self._aheadDue = now + cfg.AHEAD_CONFIRM_S
        return false
    end
    if n < cfg.AHEAD_HITS then self._aheadDue = now + cfg.AHEAD_STILL_S end

    -- The chord to the waypoint, same way, readably clear: terrain, not a wall.
    -- Cached for cfg.AHEAD_CHORD_TTL per waypoint.
    if dw > 1.0 and dw <= cfg.BLOCK_TRACE_MAX then
        local c = self._chordAt
        if not (c and c.wp == wp and (now - c.at) < cfg.AHEAD_CHORD_TTL) then
            c = { wp = wp, at = now, v = aheadTrace(tok, L, px, py, pz, wp.x, wp.y, wp.z or pz) }
            self._chordAt = c
        end
        if c.v == false
           and math.deg(abs(angleDelta(atan2(uy, ux), atan2(wp.y - py, wp.x - px)))) <= cfg.AHEAD_CHORD_DEG then
            self._ahead = nil
            return false
        end
    end
    self._solidAt = now
    if n < cfg.AHEAD_HITS then return false end

    self._ahead = nil
    if self:_skipAhead(now, px, py, pz, "wall ahead") then return false end

    -- A recovery on a ray's word is allowed cfg.RAY_REC_MAX times per Follow
    -- and per cfg.RAY_REC_YD of ground. Past that the ray only eases off, and
    -- the stall watchdog / _blockedAhead adjudicate (a closed-but-passable door
    -- or thin clutter on the route must not loop here for ever).
    local at = self._rayRecAt
    if at and dist2D(px, py, at.x, at.y) > cfg.RAY_REC_YD then self._rayRecN, self._rayRecAt = 0, nil end
    if (self._rayRecN or 0) < cfg.RAY_REC_MAX then
        local bearing = atan2(uy, ux) % TWO_PI
        if self:_goAround(now, px, py, pz, bearing, string.format(
            "wall %.0f yd ahead of the aim line", len), true) then
            self._rayRecN = (self._rayRecN or 0) + 1
            self._rayRecAt = self._rayRecAt or { x = px, y = py }
            return true
        end
    end
    -- No opening, or the allowance is spent: let go of forward for a moment.
    self._aheadCoolUntil = now + cfg.BLOCK_COOLDOWN_S
    self._wallHoldUntil = now + cfg.AHEAD_HOLD_S
    AA.Log:Debug("Steering", "wall %.0f yd ahead and no recovery left: easing off.", len)
    return false
end
end   -- _wallAhead's hoisted helpers

-- A CONFIRMED block, whoever confirmed it: note the spot, find the opening,
-- turn to it and ask for a fresh corridor. Two callers -- the chest-height
-- trace to the waypoint above, and the look-ahead that found something low
-- that no jump clears (_hurdleAhead). `what` is the caller's half of the log
-- line; it is only built once a block is confirmed.
function Steering:_goAround(now, px, py, pz, bearing, what, noNote)
    -- This is a stall too, and usually the FIRST place one is noticed -- the
    -- ladder in _recoverStuck only runs 2.5 s later, and often never, because
    -- the replan below gets there first. So the spot is noted here as well;
    -- AA.Blocked counts one strike per stall whichever path saw it.
    -- `noNote`: the caller saw a wall AHEAD, not a stall (_wallAhead). A strike
    -- is for a character that was held up; one from a trace alone would feed
    -- the shared blacklist with every false positive.
    if not noNote then self:_noteBlocked(px, py, bearing) end
    if not self._active or self._recover then return true end

    -- Confirmed. Ask the ring where the opening is, exactly as the WALL branch
    -- of _recoverStuck does -- 32 traces at 0.017 ms is 0.54 ms, which is
    -- affordable HERE because it happens at most once per BLOCK_COOLDOWN_S,
    -- and would not be affordable per tick.
    local detour
    if AA.Lidar and AA.Lidar.Available and AA.Lidar:Available() then
        local ok, scan = pcall(function() return AA.Lidar:Scan(px, py, pz) end)
        if ok and scan then
            local ok2, d = pcall(function() return AA.Lidar:BestDetour(scan, bearing) end)
            if ok2 then detour = d end
        end
    end

    -- A detour that turns us most of the way round is not a detour. See
    -- cfg.BLOCK_DETOUR_MAX. Measured live at 135/158/202 degrees, each one
    -- followed by a replan, which is what the bot reversing looked like.
    --
    -- BUT DECLINING OUTRIGHT WAS WORSE, and that is measured too. The first
    -- cut of this guard just returned false and left it to the stuck ladder --
    -- so the character kept walking into the same wall, jumped its way up the
    -- ladder and hit "stuck recovery exhausted (5 attempts)" 40 s later
    -- (owner: "randomly jumping but its not stuck on anything? its just not
    -- walking forward"). Trading a wrong turn for no progress at all is not a
    -- fix.
    --
    -- The block is REAL either way -- the ray hit something at chest height.
    -- What is unreliable at this angle is the RING's answer about where to go,
    -- not the finding that this corridor is no good. So: keep the replan, drop
    -- the turn. A fresh corridor from where we stand is exactly what is
    -- wanted, and it is the server's job to route around the obstacle rather
    -- than ours to guess by facing backwards.
    if detour then
        local turn = math.abs(((detour - bearing + math.pi) % TWO_PI) - math.pi)
        if turn > cfg.BLOCK_DETOUR_MAX then
            blockCooldownUntil = now + cfg.BLOCK_COOLDOWN_S
            AA.Log:Debug("Steering",
                "%s: the only opening is %.0f deg away, replanning without turning back.",
                what, math.deg(turn))
            -- Routed through _beginRecovery with the CURRENT facing rather than
            -- a bare _requestReplan, and the difference matters: this
            -- function's return value is ignored by the caller, so the tick
            -- carries straight on into the bearing block below. Only _recover
            -- makes it stop. Handing it the facing we already have means the
            -- turn is a no-op that completes on the next tick, and the existing
            -- recovery path then does the replan -- same tested machinery as
            -- the ordinary detour, minus the turn we do not trust at this
            -- angle.
            self:_beginRecovery(playerFacing() or bearing, "blocked (no safe detour)")
            return true
        end
    end

    -- No ring, or ringed in with no opening. Do NOTHING rather than stop:
    -- turning to face a direction we have not established is open is not a
    -- recovery, it is a guess, and the stuck watchdog will take this in 2.5 s
    -- with the full ladder behind it.
    if not detour then return false end

    blockCooldownUntil = now + cfg.BLOCK_COOLDOWN_S
    AA.Log:Debug("Steering",
        "%s: detouring %.0f deg and replanning.", what, math.deg(detour))
    self:_beginRecovery(detour, "blocked")
    return true
end

-- === RECOVERY STATE ======================================================

-- Stop, then turn to `bearing` using the normal rate-limited stepper -- the
-- turn still has to look human, and a recovery is no reason to snap.
function Steering:_beginRecovery(bearing, why)
    if transportHold() then return end
    self:_reconcile({})   -- movement stops immediately; turning continues
    self._recover = {
        bearing  = bearing % TWO_PI,
        -- Ceiling so a facing that can never be reached (knocked around,
        -- rooted, mid-air) cannot wedge us here.
        deadline = GetTime() + 2.5,
        why      = why,
    }
    AA.Log:Debug("Steering", "recovery: stopping and facing %.0f deg (%s)",
        math.deg(bearing), tostring(why))
end

-- === ONE REPLANNER, TWO CALLERS ==========================================
--
-- The wall-stop recovery has always ended by asking for a fresh corridor from
-- where we now stand. A corridor that RAN OUT short of the goal wants exactly
-- the same request, so this is that request factored out rather than a second
-- half-copy of it living next door and drifting.
--
-- The two callers differ in ONE place: what "we got nothing" means. Recovery
-- still has route left and carries on walking it; an exhausted corridor has
-- none left and must report the shortfall. So `onEmpty(why)` is the only hook,
-- and it fires for BOTH "no replanner was supplied" and "the replanner came
-- back with nothing usable".
function Steering:_requestReplan(onEmpty)
    if type(self._replan) ~= "function" then
        return onEmpty("no replanner")
    end
    local replan = self._replan
    self._replanning = true
    replan(function(points)
        Steering._replanning = false
        if not Steering._active then return end
        if type(points) == "table" and #points >= 2 then
            AA.Log:Debug("Steering", "replanned: %d waypoints.", #points)
            -- STUCK, NOT MOVED, AND HANDED THE ROUTE WE ALREADY HAD: see
            -- _sameRouteAgain. Only under a stuck verdict (_stuckAttempts is
            -- cleared the moment the character makes ground): the look-ahead's
            -- replans and the exhaustion ladder's are judged where they always
            -- were, and a route that merely looks the same while we are walking
            -- it is nobody's problem.
            local qx, qy, qz = playerPos()
            local from = Steering._routeFrom
            if (Steering._stuckAttempts or 0) > 0 and qx and from
               and dist2D(qx, qy, from.x, from.y) < cfg.SAME_SPOT_YD
               and sameRoute(Steering._points, points) then
                if Steering:_sameRouteAgain(#points, qx, qy, qz) then return end
            end
            Steering._routeFrom = qx and { x = qx, y = qy } or nil
            Steering._points = points
            -- START AT 2, for the reason Follow starts at 2 -- this used to be
            -- 1 and that was a latent bug, caught by the exhaustion test in
            -- tools/test_steering_arrival.lua.
            --
            -- A replanned corridor comes from the same source in the same
            -- shape: waypoint 1 is AANav's SNAPPED ENTRY onto the navmesh, not
            -- the player's position. MEASURED, from the note on Follow: player
            -- at (8200,-4375), corridor wp1 at (8177,-4376) -- 23 yards BEHIND,
            -- in the opposite direction to the destination. Steering from index
            -- 1 therefore walks backwards to reach it.
            --
            -- It hid in the recovery path because the snap is usually within a
            -- yard or two of a stationary player and the advance loop eats it
            -- on the first tick. It does not hide on the exhaustion path: there
            -- the fresh corridor is the one we just failed to finish, so wp1 is
            -- a whole corridor behind us and the character turns round.
            Steering._index = (#points >= 2) and 2 or 1
            -- A fresh corridor is a fresh APPROACH: walking it into the same
            -- wall is a second strike (aa/systems/blocked.lua).
            Steering._approach = (Steering._approach or 0) + 1
            Steering._lastMoveAt = GetTime()
            Steering._lastPos = nil
        else
            onEmpty("replan produced nothing")
        end
    end)
end

-- === THE WORLD MOVED UNDER THE ROUTE (2026-10-15) ========================
--
-- Measured live, classic_beta, a hearth from Undercity to Razor Hill: the
-- quest engine's travel was planned while the position still read Undercity
-- ("5238yd away"), and this driver walked that route for ~16 s with its
-- waypoints 1481-5199 yd off -- the position went Undercity, then (0, 0)
-- through the loading screen, then Razor Hill -- into a wall, until a stall
-- recovery finally replanned. The quest engine now waits for the landing to
-- read true (quest_engine.lua HEARTH.settled); this is the defence in depth
-- for every other way in (a teleport, a summon, a release, a route planned
-- from a stale read):
--
--   * the position jumps further between two ticks than any ground speed
--     covers (cfg.TP_JUMP_YD + cfg.TP_JUMP_YDPS * dt), or
--   * the instance map changes, or
--   * a FRESH route's first waypoint (AANav's snapped start, normally a few
--     yards off) lies more than cfg.TP_FIRST_YD from us (see Follow),
--
-- -> the keys are released, the route is not walked, and once the position
-- reads believable (not the origin) and steady -- cfg.TP_SETTLE_S somewhere
-- new, cfg.TP_STAY_S on the spot we tripped from (review I1) -- a route is
-- asked from THERE. One Info line per event. After a hold (paused, dead,
-- movement locked) the last position is forgotten and the first tick judges
-- the route's distance instead (review I2).
--
-- KNOWN, LEFT (review M2): a recovery replan already in flight when the trip
-- happens can land after tp.asked and be taken as the guard's answer. Low:
-- Travel:Route's PathFor checks the cached corridor's start against the live
-- position, so that late answer is normally the fresh corridor anyway; a
-- per-ask token would make it exact.
--
-- NEVER FOR A RIDE: only a Follow that carries a replanner (an AANav route)
-- is watched -- Transport's and Lift's one-point walks onto a deck carry
-- none -- and a taxi or a Transport ride in progress is exempt outright.
function Steering:_tpMapRead(now)
    if self._tpMapAt and (now - self._tpMapAt) < cfg.TP_MAP_EVERY then return nil end
    self._tpMapAt = now
    local v
    pcall(function()
        local Nav = AA.Nav
        if Nav and Nav.ResolveMapId then v = tonumber(Nav:ResolveMapId()) end
    end)
    return v
end

function Steering:_tpExempt()
    if AA.IsOnTaxi then
        local ok, v = pcall(AA.IsOnTaxi, "player")
        if ok and v == true then return true end
    end
    local T = AA.Transport
    if T and T.OnBoard then
        local ok, v = pcall(T.OnBoard, T)
        if ok and v == true then return true end
    end
    return false
end

-- Yards from us to the leg being walked (waypoint index-1 -> index), or nil
-- when there is no such leg to judge.
function Steering:_tpRouteGap(px, py)
    local pts, i = self._points, self._index
    if type(pts) ~= "table" or type(i) ~= "number" then return nil end
    local cur = pts[i] or pts[#pts]
    if not (cur and cur.x and cur.y) then return nil end
    local prev = pts[i - 1]
    if prev and prev.x and prev.y then return segClosest(px, py, prev.x, prev.y, cur.x, cur.y) end
    return dist2D(px, py, cur.x, cur.y)
end

-- Was this fresh corridor asked from where we stand? AA.Nav's cache keeps
-- the start each corridor was asked FROM (nav.lua, `Nav._cache.start`). True:
-- it was, and a far first waypoint is the server's own snap -- asking again
-- from here only repeats the ask (and feeds nav.lua's loop guard; review M1).
-- False: it was asked from elsewhere (a stale read). nil: cannot tell.
function Steering:_tpAskedFromHere(points, px, py)
    local C = AA.Nav and AA.Nav._cache
    if type(C) ~= "table" or type(C.start) ~= "table" or type(C.points) ~= "table" then return nil end
    local c1, p1 = C.points[1], points[1]
    if not (type(c1) == "table" and tonumber(c1.x) and tonumber(c1.y)) then return nil end
    if dist2D(c1.x, c1.y, p1.x, p1.y) > 1 then return nil end      -- not this corridor
    local sx, sy = tonumber(C.start.x), tonumber(C.start.y)
    if not (sx and sy) then return nil end
    return dist2D(px, py, sx, sy) <= cfg.TP_SAME_YD
end

function Steering:_tpBegin(now, why, fromX, fromY)
    self._tp = { at = now, fromX = fromX, fromY = fromY }
    self._recover, self._backoff = nil, nil
    self:ReleaseAll()
    AA.Log:Info("Steering", "%s while following a route, dropping it. A new one is asked for "
        .. "once the position settles.", why)
end

-- True while it holds the tick (the caller must do nothing more this tick).
function Steering:_teleportGuard(now, px, py)
    if type(self._replan) ~= "function" then self._tpLast = nil return false end
    local tp = self._tp
    if not tp then
        local last, why, from = self._tpLast, nil, self._tpLast
        if last then
            local dt = now - last.t
            if dt < 0 then dt = 0 end
            -- CAPPED (review I2): a long gap between ticks must never make a
            -- hearth fit inside the allowance. 5 s still covers a mounted hitch.
            if dt > cfg.TP_DT_MAX then dt = cfg.TP_DT_MAX end
            local d = dist2D(px, py, last.x, last.y)
            if d > cfg.TP_JUMP_YD + cfg.TP_JUMP_YDPS * dt then
                why = ("the position jumped %.0f yd in %.1f s"):format(d, now - last.t)
            end
        elseif self._tpResume then
            -- FIRST TICK AFTER A HOLD (paused, dead, movement locked): no
            -- last position to compare -- so is the route still beside us?
            from = self._tpResume
            local d = self:_tpRouteGap(px, py)
            if d and d > cfg.TP_FIRST_YD then
                why = ("after a hold the route is %.0f yd away"):format(d)
            end
        end
        self._tpResume = nil
        local m = self:_tpMapRead(now)
        if m then
            if not why and self._tpMapId and m ~= self._tpMapId then
                why = ("the map changed (%d -> %d)"):format(self._tpMapId, m)
            end
            self._tpMapId = m
        end
        if not why or self:_tpExempt() then
            if last then last.x, last.y, last.t = px, py, now
            else self._tpLast = { x = px, y = py, t = now } end
            return false
        end
        self:_tpBegin(now, why, from and from.x, from and from.y)
        tp = self._tp
    end
    -- HOLDING. Standing still on purpose is not "no progress".
    self._lastMoveAt, self._lastPos = now, nil
    if tp.asked then
        if not self._replanning then
            -- The new route landed (_requestReplan installed it): walk it.
            self._tp = nil
            self._tpLast = { x = px, y = py, t = now }
            return false
        end
        if (now - tp.asked) > cfg.TP_REPLAN_MAX then
            self:_finish(false, "teleported -- no route from here")
        end
        return true
    end
    -- STEADY: a readable position, not the loading screen's origin, held
    -- within TP_SETTLE_YD. Somewhere new is believed after TP_SETTLE_S. The
    -- spot we were on before the trip is believed only after TP_STAY_S
    -- (review I1): it may be a stale read through a load -- the measured
    -- hearth -- but a map read that flipped, or one wild tick, also leave us
    -- standing on it, and a defence must never be what fails a healthy move.
    -- (A stale read replanned from here is caught again when it jumps.)
    if abs(px) < 1 and abs(py) < 1 then
        tp.ax = nil
    elseif not tp.ax or dist2D(px, py, tp.ax, tp.ay) > cfg.TP_SETTLE_YD then
        tp.ax, tp.ay, tp.since = px, py, now
    end
    local ready = false
    if tp.ax then
        local atFrom = tp.fromX and dist2D(px, py, tp.fromX, tp.fromY) <= cfg.TP_SAME_YD
        ready = (now - tp.since) >= (atFrom and cfg.TP_STAY_S or cfg.TP_SETTLE_S)
    end
    if not ready then
        if (now - tp.at) > cfg.TP_HOLD_MAX then
            AA.Log:Warn("Steering", "the position did not read steady in %d s, giving this move up.",
                cfg.TP_HOLD_MAX)
            self:_finish(false, "teleported -- the position never settled")
        end
        return true
    end
    tp.asked = now
    AA.Log:Debug("Steering", "position settled at (%.0f, %.0f), asking for a route from here.", px, py)
    self:_requestReplan(function(why)
        Steering:_finish(false, "teleported -- " .. tostring(why))
    end)
    return true
end

-- === A REPLAN THAT CHANGES NOTHING IS NOT A RECOVERY (2026-10-10) ========
--
-- Tester, at the foot of a Crossroads watch tower's plank ramp, the nav
-- server's own console:
--
--   19:28:08 route (-480.0,-2602.0,103.6) -> (-474.9,-2607.7,127.8) OK 66 yd
--   19:28:08   batch 1/~2 -> (-480.0,-2601.6,104.5)
--   19:28:11 route (-480.0,-2602.1,103.6) -> (-474.9,-2607.7,127.8) OK 66 yd
--   ... :13, :16, :19, :22, the start never changing.
--
-- The route begins ON the ramp -- its first waypoint is half a yard away and
-- 0.9 yd up -- and the character is on the ground beside the plank. It runs at
-- the ramp, goes nowhere, and the stuck ladder's answer to a wall is the
-- right one in general: stop, turn, ask for a corridor from where we stand.
-- From the SAME spot the server gives the SAME corridor, which is walked into
-- the same plank. Four rungs of that, "stuck", the caller issues the move
-- again, Follow starts a fresh ladder: bounded at every level and endless as a
-- whole. (tools/test_nav_loop.lua drives exactly that through the real files:
-- 24 identical requests in a minute, one every 2-3.5 s.)
--
-- Asking again from where we stand can only help if where we stand changes.
-- So, when the character is stuck, has not moved since the route it holds was
-- asked for, and the fresh route is that route:
--
--   1. BACK OFF, once: cfg.BACKOFF_S on the back key -- V1's ladder ended in
--      exactly this, "back up and replan" -- and ask again from there. Only
--      onto ground that is there (groundBehind): no TraceLine, or nothing
--      under the rays, and this rung is skipped.
--   2. The same answer again, or no ground to back onto: the move is GIVEN UP,
--      with a Warn and a reason of its own, so the caller's strikes can count
--      it. Nothing is gained by walking that route a third time.
--
-- Returns true when the move was ended (the caller must touch nothing more).
function Steering:_sameRouteAgain(n, px, py, pz)
    local at = self._sameAt
    if at and dist2D(px, py, at.x, at.y) > cfg.SAME_FORGET_YD then self._sameReplans = 0 end
    self._sameAt = { x = px, y = py }
    self._sameReplans = (self._sameReplans or 0) + 1
    if self._sameReplans == 1 and groundBehind(px, py, pz, playerFacing()) then
        AA.Log:Debug("Steering",
            "stuck at (%.0f, %.0f) and the fresh route is the one we had. Backing off %.0f s and asking again.",
            px, py, cfg.BACKOFF_S)
        self._backoff = GetTime() + cfg.BACKOFF_S
        self._backoffEarly = nil
        return false
    end
    self._stats.stucks = self._stats.stucks + 1
    AA.Log:Warn("Steering",
        "stuck at (%.0f, %.0f): replanned from the same spot and was given the same route "
        .. "(%d waypoints), not moving. Giving this move up.", px, py, n)
    self:_finish(false, "same route from the same spot")
    return true
end

-- The back-off's own tick: hold the back key until the time is up, then let go
-- and ask for a route from where that left us. True while it has the feet.
function Steering:_backoffTick(now)
    local untilAt = self._backoff
    if not untilAt then return false end
    -- Nothing here is "no progress": the stuck clock is held open.
    self._lastMoveAt, self._lastPos = now, nil
    if now < untilAt then
        self:_reconcile(self._backKeys)
        return true
    end
    self._backoff = nil
    self:_reconcile(nil)
    -- An EARLY back-off (_ladderBackoff) was not a same-route verdict: an empty
    -- answer there just hands the feet back to the ladder, which goes on to its
    -- own verdict ("stuck") as it always did.
    local early = self._backoffEarly
    self._backoffEarly = nil
    self:_requestReplan(function(why)
        if early then
            AA.Log:Debug("Steering", "backed off and asked again: %s. Carrying on with the ladder.", tostring(why))
            Steering._lastMoveAt = GetTime()
            Steering._lastPos = nil
            return
        end
        -- Nothing came back (the nav loop guard refusing a fourth identical
        -- ask lands here): there is no other route to try.
        AA.Log:Warn("Steering", "backed off and asked again: %s. Giving this move up.", tostring(why))
        Steering:_finish(false, "same route from the same spot")
    end)
    return true
end
Steering._backKeys = { back = true }

-- Turn finished (or gave up). Ask for a fresh route from where we now stand.
function Steering:_endRecovery(how)
    local rec = self._recover
    self._recover = nil
    if not rec then return end

    -- No replanner supplied: the corridor we have is all there is, so carry on
    -- along it from the new facing. Same for a replanner that answered with
    -- nothing. The Debug/Warn split is kept from before this shared a body with
    -- the exhaustion path: "no replanner" is a supported configuration, a
    -- replanner returning nothing is not.
    local resume = function(why)
        if why == "no replanner" then
            AA.Log:Debug("Steering", "recovery %s, no replanner, resuming route.", tostring(how))
        else
            AA.Log:Warn("Steering", "replan produced nothing, continuing on the old route.")
        end
        Steering._lastMoveAt = GetTime()
        Steering._lastPos = nil
    end

    if type(self._replan) == "function" then
        AA.Log:Debug("Steering", "recovery %s, replanning from current position.", tostring(how))
    end
    self:_requestReplan(resume)
end

-- === ASK FOR THE NEXT WINDOW BEFORE THE CURRENT ONE RUNS OUT ==============
--
-- AANav serves a route ~60 yd at a time (/session/start, then /session/advance). The window used
-- to be requested only when the waypoints had RUN OUT (_exhausted), so every ~60 yd the character
-- slowed to a stop while a request went out and came back (owner, 2026-11-19: "we run 60 yds,
-- little stop, then we get the next nodes"). The server batch size is not something the client can
-- ask to change, so ask EARLIER instead: when PREFETCH_YD of the batch is left, request the next
-- one while still running and swap it in. The advance is computed from the character's LIVE
-- position (Nav:Continue), exactly as at exhaustion, so the swap needs the same rejoin.
-- A reply with nothing in it (the last window, or a failure) ends the extending for THIS route, as it
-- does at exhaustion: the exhaustion path still decides at the real end.
local PREFETCH_YD, PREFETCH_EVERY = 30, 0.7
-- The radius of the circle a RUNNING character turns on (yards): run speed over the turn rate a
-- running Follow uses (cfg.ROUTE_TURN_RATE on a humanised exact-path walk, else the session rate).
-- nil while forward is not held or the speed is unreadable: a standing character turns on the spot.
function Steering:_runTurnRadius()
    if not (self._held and self._held.forward) then return nil end
    local spd
    pcall(function()
        local v = GetUnitSpeed and GetUnitSpeed("player")
        spd = AA.UnwrapNum and AA.UnwrapNum(v) or tonumber(v)
    end)
    if type(spd) ~= "number" or spd <= 0 then return nil end
    local rate = (Steering.EXACT_PATH and humStyled()) and cfg.ROUTE_TURN_RATE or (self._turnRate or cfg.TURN_RATE)
    if type(rate) ~= "number" or rate <= 0 then return nil end
    return spd / math.rad(rate)
end

-- === A SPIN ON ONE WAYPOINT IS GIVEN UP, AND SAID (2026-11-21) ===========
--
-- Measured live 2026-11-20 22:47:30 (Sash, Forever 1.29.7): Steering sat on waypoint 1 of a fresh
-- window, 0.8 yd beside the character, and for 119 s threw its facing +-70-160 deg every ~0.5 s with
-- forward toggling -- 27,343 deg of turning, almost no ground gained. Nothing caught it: the stuck
-- watchdog only runs while forward is held and the character DID move a little each time forward went
-- down; the leg's own timeout ended it, and nothing was logged. _skipBehind now keeps a fresh window
-- off such a node; this is the backstop for any other way into the same orbit.
--
-- On one waypoint (same index, same points table), inside SPIN_WINDOW_S and without SPIN_MOVE_YD of
-- net movement: SPIN_DEG of turning, or SPIN_REVERSALS swings of at least SPIN_SWING_DEG that reverse
-- the turn with SPIN_REV_DEG of turning, is a spin. The live orbit turned ~230 deg/s for 119 s (about
-- 900 deg per window); the busiest humanised corner pivot in tools/test_humanise_steering.lua turns at
-- most ~315 deg with 4 reversals before it has moved 3 yd, so both thresholds sit well above it (the
-- first cut, 360 deg OR 4 reversals, fired on those pivots and was raised). Then the waypoint is dropped
-- for the next one ahead (_skipBehind from i + 1, so a passed one after it goes too) with a Warn. On the
-- final waypoint, or on a door / narrow / offmesh one (walked dot to dot, never skipped), a replan is
-- asked for instead -- once per waypoint, so a replan that hands back the same thing does not repeat
-- every window; with no replanner a door is skipped as the last resort and the final one is only said.
-- Normal walking cannot trip it: at run speed SPIN_MOVE_YD is covered in under half a second, which
-- restarts the window, and a turn on the spot at a route start is at most 180 deg with no reversal. A
-- recovery, a stuck ladder, a back-off, a face-move, a chase, a pause, a facing another owner holds and
-- a wrong-height waypoint the ORBIT guard is already timing (_zOrbit) are not judged.
Steering.SPIN_WINDOW_S, Steering.SPIN_MOVE_YD = 4.0, 3.0
Steering.SPIN_DEG, Steering.SPIN_REVERSALS, Steering.SPIN_SWING_DEG, Steering.SPIN_REV_DEG = 540, 6, 15, 360
function Steering:_spinGuard(now, px, py, facing, pts)
    local FO = AA.FaceOwner
    local held = false
    if FO and FO.MoveMayTurn then
        local okT, may = pcall(FO.MoveMayTurn, FO, now)
        held = okT and may == false
    end
    local i = self._index
    local zo = self._zOrbit
    if held or self._recover or self._chase or self._fm or self._backoff or self._pause
       or self._stuckPauseUntil or (self._stuckAttempts or 0) > 0 or type(facing) ~= "number"
       or type(pts) ~= "table" or type(i) ~= "number" or not pts[i]
       or (zo and zo.i == i and zo.pts == pts) then
        self._spin = nil
        return false
    end
    local s = self._spin
    if not s or s.i ~= i or s.pts ~= pts or (now - s.t0) > Steering.SPIN_WINDOW_S
       or dist2D(px, py, s.x, s.y) >= Steering.SPIN_MOVE_YD then
        -- (a fresh window rewrites the one table in place: nothing else holds it)
        if s then
            s.i, s.pts, s.t0, s.x, s.y, s.f, s.rot, s.run, s.rev, s.sg = i, pts, now, px, py, facing, 0, 0, 0, nil
        else
            self._spin = { i = i, pts = pts, t0 = now, x = px, y = py, f = facing, rot = 0, run = 0, rev = 0 }
        end
        return false
    end
    local d = angleDelta(s.f, facing)
    s.f = facing
    local ad = abs(d) * 180 / pi
    s.rot = s.rot + ad
    if ad > 0.05 then
        local sg = (d > 0) and 1 or -1
        if s.sg and sg ~= s.sg then
            if s.run >= Steering.SPIN_SWING_DEG then s.rev = s.rev + 1 end
            s.run = 0
        end
        s.sg, s.run = sg, s.run + ad
    end
    if s.rot < Steering.SPIN_DEG
       and not (s.rev >= Steering.SPIN_REVERSALS and s.rot >= Steering.SPIN_REV_DEG) then
        return false
    end
    self._spin = nil
    local n, wp = #pts, pts[i]
    local moved, secs = dist2D(px, py, s.x, s.y), now - s.t0
    local what = ("turned %.0f deg, %d reversals in %.1f s, %.1f yd moved"):format(s.rot, s.rev, secs, moved)
    local flagged = (wp.offmesh or wp.door or wp.narrow) and true or false
    local canReplan = type(self._replan) == "function" and not self._replanning
    if (i >= n or flagged) and canReplan and self._spinSaid ~= wp then
        self._spinSaid = wp
        AA.Log:Warn("Steering", "spinning on %s waypoint %d of %d at (%.0f, %.0f): %s. Replanning from here.",
            (i >= n) and "the final" or "a door/narrow", i, n, px, py, what)
        self:_requestReplan(function(why)
            AA.Log:Warn("Steering", "the replan after a spin brought nothing (%s); carrying on.", tostring(why))
        end)
        return true
    end
    if i < n then
        local j = Steering._skipBehind(pts, i + 1, px, py, facing)
        AA.Log:Warn("Steering", "spinning on waypoint %d of %d at (%.0f, %.0f): %s. Going on to waypoint %d.",
            i, n, px, py, what, j)
        self._index = j
        self._lastMoveAt, self._lastPos = now, nil
        return true
    end
    -- (said once per waypoint: nothing here changes, so it would only repeat)
    if self._spinSaid ~= wp then
        self._spinSaid = wp
        AA.Log:Warn("Steering", "spinning on the final waypoint (%d) at (%.0f, %.0f): %s; no replan to ask for, carrying on.",
            i, px, py, what)
    end
    return false
end
function Steering:_prefetchWindow(now)
    if self._prefetchDone or self._chase or self._recover or self._replanning or self._extending then return end
    if type(self._extend) ~= "function" or type(self._points) ~= "table" then return end
    if self._prefetchAt and (now - self._prefetchAt) < PREFETCH_EVERY then return end
    local pts, i = self._points, tonumber(self._index) or 1
    local n = #pts
    if n < 1 or i > n then return end
    local px, py = playerPos()
    if not (px and py) then return end
    local left = dist2D(px, py, pts[i].x, pts[i].y)
    for k = i, n - 1 do
        left = left + dist2D(pts[k].x, pts[k].y, pts[k + 1].x, pts[k + 1].y)
        if left > PREFETCH_YD then return end   -- already too far to ask: the rest cannot shrink it
    end
    if left > PREFETCH_YD then return end
    self._prefetchAt = now
    self._extending = true
    self._extend(function(points)
        Steering._extending = false
        if not Steering._active then return end
        -- A WINDOW THAT ADDS NOTHING IS NOT TAKEN (2026-11-22). On a leg shorter than PREFETCH_YD the
        -- server answers every advance with the remaining route again, from where we now stand, ending
        -- where the route we are walking ends. It cannot be spliced (it reaches nothing beyond our last
        -- node), so it REPLACED the route: index back to 1-2, an aim jolt, forward dropped -- every
        -- 0.7 s for the whole leg (live, Pal 2026-11-22: 8 routes in 5 s; test_steering_live_stutter).
        -- Its end within cfg.ARRIVE of ours: keep the route we have and ask no more for it.
        local oldPts = Steering._points
        local oz = type(oldPts) == "table" and oldPts[#oldPts]
        local nz = type(points) == "table" and points[#points]
        if oz and nz and nz.x and dist2D(oz.x, oz.y, nz.x, nz.y) <= cfg.ARRIVE then
            Steering._prefetchDone = true
            return
        end
        if type(points) == "table" and #points >= 1 then
            local qx, qy, qz = playerPos()
            local joined, jIdx = Steering._spliceWindow(Steering._points, Steering._index, points)
            if joined then
                Steering._points, Steering._index = joined, jIdx
            else
                Steering._points = points
                Steering._index = Steering._skipBehind(points, rejoinIndex(points, 2, qx, qy, qz, true) or 1, qx, qy,
                    playerFacing(), Steering:_runTurnRadius())
            end
            Steering._lastMoveAt = GetTime()
            Steering._exhaustReplans = 0
            Steering._exhaustChain = 0
            Steering._lastShortfall = nil
            AA.Log:Debug("Steering", "window prefetched: %d more waypoints (%.0f yd were left).", #points, left)
        else
            -- nothing more owed, or the window failed: as at exhaustion, stop asking for this
            -- route and let the ordinary exhaustion path (replan ladder, honest failure) decide.
            Steering._prefetchDone = true
            Steering._extend = nil
        end
    end)
end

-- === RUNNING OUT OF WAYPOINTS IS NOT ARRIVING ============================
--
-- This used to be `return self:_finish(true, "arrived")`, unconditionally. The
-- last waypoint is the end of the CORRIDOR, and the corridor is not the
-- destination whenever the route was cut short -- so "we consumed the list"
-- was being reported as "we got there".
--
-- MEASURED, classic_beta, 2026-09-23, owner's live log:
--
--   23:16:23 [Travel] Elwynn Forest (-9541,-81,58) at 144 yd, via the given position.
--   23:16:28 [Travel] ...: AANav corridor, 4 waypoints.
--   23:16:33 [Travel] ...: arrived (arrived)
--
-- Ten seconds, four waypoints, and a confident "arrived" from 144 yards out.
-- Travel then fired its arrival handler on a destination it was nowhere near.
-- The cause that day was AANav's /session/start returning only its first batch
-- (33 waypoints, complete=false, last one 192.3 yd short of the target, probed
-- directly against the live server) -- but that is only the loudest way to get
-- a short corridor. A server decline, a partial route and a failed replan all
-- produce one too, and claiming arrival is wrong in every case. So the test
-- here is against the GOAL, not against the length of the list.
--
-- TOLERANCE IS cfg.ARRIVE_FINAL, deliberately, and not a new constant:
--   * it is already this file's definition of "arrived at the END of a route"
--     -- it is the radius the final waypoint is judged by, ~15 lines up;
--   * it is already the constant used by the only other player-versus-
--     DESTINATION test in the file, the "already at destination" short-circuit
--     in Follow. That test answers the identical question in the identical 2D
--     form, and the two must agree: a goal Follow accepts as "already there" on
--     the way IN must not be rejected as "short" on the way OUT.
--   * cfg.ARRIVE (2.0) is the looser MID-corridor radius, deliberately generous
--     so a slightly cut corner still counts. The endpoint is deliberately
--     tighter, because arriving "roughly" is what makes a bot circle.
--   * cfg.ARRIVE_Z is a Z band, not a horizontal tolerance, and the goal is
--     NOT gated on it -- for the same reason Follow's entry test is 2D. A goal
--     z from a map click or a database row is routinely several yards off the
--     mesh the player is standing on, and gating on it would manufacture a
--     shortfall out of a perfectly good arrival.
--
-- Travel's interact destinations do not depend on this verdict either way:
-- _watchInteractRange stops the trip and interacts at 4.5 yd, or at "as close
-- as we can get" inside 12 yd, long before the corridor runs out
-- (travel.lua:813-860). This callback is the fallback for the destinations that
-- have no interact -- the map-click case above -- where it is the only signal
-- there is, and so the only place the lie could land.
function Steering:_exhausted(px, py)
    local goal = self._goal

    -- NO GOAL SUPPLIED = TODAY'S BEHAVIOUR, EXACTLY. Several callers hand over
    -- a corridor without being able to name a destination (TestForward walks a
    -- heading; the EZNav re-Follow inherits one). For them the end of the list
    -- is the only definition of arrival there is, and inventing a failure mode
    -- for them would break movement that works.
    if not goal then
        return self:_finish(true, "arrived")
    end

    local short = dist2D(px, py, goal.x, goal.y)
    -- opts.arriveWithin -- the CALLER's tolerance, because only the caller
    -- knows what it needs the distance for. cfg.ARRIVE_FINAL (1.5 yd) is a
    -- steering tolerance; a gatherer only needs to be inside interact range
    -- (5 yd) and a talk-to-NPC leg needs less still.
    --
    -- Measured live 2026-09-24, repeatedly, and it is the owner's "it didnt
    -- get into interactable range either for the node, i had to manually move":
    --
    --   waypoints ran out 4 yd short of the goal -- replanning (1/2).
    --   replanned: 2 waypoints.
    --   replan did not close the gap (4 yd -> 4 yd) -- giving up.
    --   Gather: flight leg wedged/unreachable ... deferring to next lap
    --
    -- Four yards from a herb the bot can reach at five, reported as
    -- unreachable and deferred. The route was FINISHED; only the yardstick
    -- disagreed.
    -- DELIBERATELY 2D, and it stays 2D. This is the FINAL verdict after the
    -- walking is done, so being wrong here turns a real arrival into
    -- "unreachable" and defers the whole errand -- and a map-click or database
    -- z routinely sits several yards off the mesh the player is standing on.
    -- test_steering_arrival pins it. The height guard belongs in Follow's
    -- entry test instead, where being wrong only costs a walk.
    -- ...UNLESS THE CALLER ASKED FOR A STRICT HEIGHT (goal.arriveZ): an approach
    -- to a unit a floor above or below is not over standing under it.
    local zOff = false
    if goal.arriveZ and goal.z then
        local _, _, pz = playerPos()
        zOff = type(pz) == "number" and math.abs(goal.z - pz) > goal.arriveZ
    end
    if short <= (self._arriveWithin or cfg.ARRIVE_FINAL) and not zOff then
        return self:_finish(true, "arrived")
    end

    -- === THE CORRIDOR IS A WINDOW, NOT THE WHOLE PATH ====================
    --
    -- Before anything else: if the server still owes us corridor for THIS
    -- route, running out of waypoints is not a failure and not a reason to
    -- replan -- it is simply the end of a batch. Ask for the next one.
    --
    -- AANav answers /session/start with ~60 YARDS of path and `complete =
    -- false` ([NAV-22.3]); the rest arrives through /session/advance. Until
    -- this call existed every route longer than a batch died here, which is
    -- what the owner saw as "it ran 6 waypoints then waited for all 6 to be
    -- done before asking for more" and "the window didnt move". The replan
    -- path below could never substitute for it: a replan re-asks from a
    -- STANDSTILL, so the shortfall is unchanged, which trips the
    -- did-not-close-the-gap guard and gives up -- every long route ending ~60
    -- yd in, with a burst of replanning on the spot first.
    if type(self._extend) == "function" and not self._extending then
        self._extending = true
        self:_reconcile(nil)
        self._extend(function(points)
            Steering._extending = false
            if not Steering._active then return end
            if type(points) == "table" and #points >= 1 then
                AA.Log:Debug("Steering", "window advanced: %d more waypoints.", #points)
                Steering._points = points
                -- Index 1, NOT 2 -- but NOT blindly 1 either (2026-09-30). The
                -- batch was computed from where we WERE when it was asked
                -- for; we kept running, so its first waypoints can arrive
                -- BEHIND us and index 1 turned the bot round for them every
                -- ~60 yd (owner: "run the path and then spin around to go back
                -- to the first node"). Start at the waypoint ahead of us; when
                -- we have not reached waypoint 1 yet, that IS waypoint 1.
                -- This is the opposite of the replan/Follow
                -- rule and for the same underlying reason: those start at 2 to
                -- skip AANav's snapped mesh ENTRY, which sits behind a player
                -- who has just asked for a fresh corridor. A continuation
                -- carries no entry point -- it resumes the corridor we are
                -- already walking, from our live position -- so skipping its
                -- first waypoint throws away real path.
                local qx, qy, qz = playerPos()
                Steering._index = Steering._skipBehind(points, rejoinIndex(points, 2, qx, qy, qz, true) or 1, qx, qy, playerFacing())
                Steering._lastMoveAt = GetTime()
                -- A batch that arrives is progress, so the exhaustion ladder
                -- starts clean: the next genuine shortfall is this route's
                -- first, not its third.
                Steering._exhaustReplans = 0
                Steering._exhaustChain = 0
                Steering._lastShortfall = nil
                return
            end
            -- Nothing more owed (or the window failed): fall through to the
            -- ordinary exhaustion path on the next tick, which still has the
            -- replan ladder and the honest failure at the end of it.
            Steering._extend = nil
        end)
        return
    end
    if self._extending then
        self:_reconcile(nil)
        return
    end

    -- A replan is already out. The corridor is spent so there is nothing to
    -- steer toward; hold still and wait for it rather than firing a second
    -- request on each of the 50 ticks a second this runs at.
    --
    -- _reconcile(nil), not _reconcile({}): this is a per-tick path and `{}`
    -- would allocate 50 tables a second for the life of the request. A nil
    -- `want` reads as "no key desired" for every key (see _reconcile), which is
    -- the same release, for nothing.
    if self._replanning then
        self:_reconcile(nil)
        return
    end

    local why = ("path exhausted, %.0f yd short"):format(short)

    -- === A REPLAN THAT DOES NOT CLOSE THE GAP IS NOT A REPLAN ===========
    --
    -- The count alone did NOT hold this. Measured live 2026-09-24, six replans
    -- inside one second, every one short by the SAME distance:
    --
    --   00:35:23 waypoints ran out 169 yd short -- replanning (1/2).
    --   00:35:23 replanned: 2 waypoints.
    --   00:35:23 waypoints ran out 169 yd short -- replanning (2/2).
    --   00:35:23 replanned: 2 waypoints.
    --   00:35:23 waypoints ran out 169 yd short -- replanning (1/2).  <- reset
    --
    -- Two independent faults. The budget resets in Follow (line ~1471) and the
    -- replan path re-enters it, so the cap never bites; and Nav serves the
    -- SAME corridor back, because Travel:Route asks for the same destination
    -- and Nav caches on that key for PATH_TTL (1.5s) -- so every replan inside
    -- that window is the corridor that just ran out. Closed loop by
    -- construction, and the owner saw it as the bot walking back and forth
    -- over nodes it had already passed.
    --
    -- So the gate is DISTANCE, not a counter: ground truth that cannot be
    -- reset by re-entering anything. If a replan did not bring the goal
    -- materially closer, replanning again cannot help either. The counter
    -- stays as a second bound for the case where progress is real but tiny.
    if self._lastShortfall and short > (self._lastShortfall - cfg.EXHAUST_PROGRESS) then
        AA.Log:Warn("Steering",
            "replan did not close the gap (%.0f yd -> %.0f yd), giving up.",
            self._lastShortfall, short)
        return self:_finish(false, why)
    end

    -- The previous replan closed the gap (the check above did not end it): real
    -- progress, so it does not count against EXHAUST_REPLANS. A replan that
    -- closed less than EXHAUST_PROGRESS never gets here -- it ended above.
    if self._lastShortfall then
        self._exhaustReplans = 0
        self._exhaustChain = (self._exhaustChain or 0) + 1
        if self._exhaustChain >= cfg.EXHAUST_CHAIN_MAX then
            AA.Log:Warn("Steering", "replanned %d pieces of a long route and it is still %.0f yd short, giving up.",
                self._exhaustChain, short)
            return self:_finish(false, why .. (" (replan chain of %d pieces spent)"):format(self._exhaustChain))
        end
    end
    if self._exhaustReplans >= cfg.EXHAUST_REPLANS then
        return self:_finish(false, why)
    end
    self._lastShortfall = short
    self._exhaustReplans = self._exhaustReplans + 1
    AA.Log:Debug("Steering",
        "waypoints ran out %.0f yd short of the goal, replanning (%d/%d, piece %d).",
        short, self._exhaustReplans, cfg.EXHAUST_REPLANS, (self._exhaustChain or 0) + 1)
    self:_reconcile(nil)
    self:_requestReplan(function()
        -- No replanner, or it had nothing. Either way the route is spent and we
        -- are not where we were asked to be, so say so instead of claiming the
        -- arrival. `short` is the distance measured at exhaustion, and we have
        -- been standing still ever since, so it is still true.
        Steering:_finish(false, why)
    end)
end

-- === HOW A MOVE ENDED IS TOLD TO SOMEBODY ================================
--
-- _finish is where EVERY move ends, and until 2026-10-10 a stuck ending told
-- nobody: _hardStuck was cleared by the next Follow, "PATH_FAILED" had a
-- listener and no emitter, and _stats.stucks was shown nowhere. AA.StuckReport
-- (aa/systems/stuck_report.lua) is told here -- every arrival, and every
-- failure whose reason is a stuck. It only records; it never acts inside this
-- call, so the caller's own callback below still hears the real reason.
--
-- AND THE DESTINATION IS WRITTEN DOWN (AA.Unreachable, see _tellUnreachable):
-- a move that ended "stuck", "blocked: ..." or "same route from the same
-- spot" marks its TRUE goal, so whoever asked for it -- and whoever would ask
-- next -- picks something else. An arrival clears what is held where we stand
-- and at the goal we were sent to.
--
-- A deliberate Stop is the common ending by far (a healer re-positions every
-- tick), and costs nothing here: no position is read for it.
function Steering:_reportEnd(ok, why)
    local SR, U = AA.StuckReport, AA.Unreachable
    -- AA.StuckUpload is told too: the ending of any report still waiting, and a
    -- stuck-family failure that no earlier hook caught. Never allowed to matter.
    local SU = AA.StuckUpload
    if SU and SU.Resolve then
        if ok then
            pcall(SU.Resolve, SU, "arrived")
        elseif SR and SR.IsStuckFamily and SR.IsStuckFamily(why) and not transportHold() then
            pcall(SU.Capture, SU, why, { steer = self, outcome = why })
            pcall(SU.Resolve, SU, why)
        end
    end
    if not (SR or U) then return end
    local goal = self._goal or (self._points and self._points[#self._points])
    if ok then
        if SR and SR.Arrived then pcall(SR.Arrived, SR) end
        if U and U.Arrived then
            local px, py, pz = playerPos()
            pcall(U.Arrived, U, nil, px, py, pz)
            if goal and goal.x then pcall(U.Arrived, U, nil, goal.x, goal.y, goal.z) end
        end
        return
    end
    if U and U.Counts and U.Counts(why) and goal and goal.x then
        self:_tellUnreachable(goal.x, goal.y, goal.z, why)
    end
    if not (SR and SR.Note and SR.IsStuckFamily and SR.IsStuckFamily(why)) then return end
    local px, py, pz = playerPos()
    local map
    pcall(function() map = AA.Nav and AA.Nav.ResolveMapId and AA.Nav:ResolveMapId() end)
    SR:Note(why, px, py, pz, map, goal, self._blk and self._blk.class or nil)
end

function Steering:_finish(ok, why)
    self._active = false
    self._recover = nil
    -- Clear the chase too. Every generic stop path lands here (Stop, timeout,
    -- ReleaseAll callers, the mode switch in bot_move), and leaving _chase set
    -- against _active = false is a wedge: the tick early-returns on inactive, so
    -- the glue would silently never resume while IsChasing() still claimed it was.
    self._chase = nil
    -- Drop any hold we were serving. A route landing after a Stop must not
    -- start the character moving again on a goal the caller has abandoned.
    self._ezPending = nil
    -- Same wedge class as _chase above: an extender belongs to the route that
    -- is now over. Left set, a later Follow that supplies no extend of its own
    -- would inherit this one and splice the PREVIOUS journey's corridor onto
    -- itself. _extending is cleared too so an in-flight continuation landing
    -- after this finish cannot leave the next route unable to extend.
    self._extend, self._extending = nil, false
    -- ...and the replan latch, for the same reason. _requestReplan sets it and
    -- only its own callback clears it, so a replan still in flight when the
    -- route ends left it true forever: _blockedAhead returns immediately while
    -- it is set (so wall detection stopped working) and IsRecovering() kept
    -- claiming a recovery that had already finished.
    self._replanning = false
    -- ...and a back-off under way: ReleaseAll lets go of the key, this stops
    -- the next route inheriting the rest of it.
    self._backoff = nil
    -- ...and a face-move episode (review L3): the next move starts clean.
    self._fm, self._fmMoving, self._fmChaseDropUntil = nil, false, nil
    -- ...and the teleport guard's hold and memory (_teleportGuard).
    self._tp, self._tpLast, self._tpResume = nil, nil, nil
    -- ...and a humanised pause (_pauseTick).
    self._pause = nil
    self:ReleaseAll()
    if ok then
        self._stats.arrivals = self._stats.arrivals + 1
        AA.Log:Debug("Steering", "arrived (%d waypoints)", self._points and #self._points or 0)
    else
        self._stats.aborts = self._stats.aborts + 1
        -- Bucket by reason. Normalised to a short key so the table cannot grow
        -- unbounded from formatted strings carrying distances or coordinates --
        -- an unbounded stats table on a 50Hz system is a slow leak.
        local key = "?"
        pcall(function()
            local w = tostring(why or "?"):lower()
            w = w:gsub("[^a-z ]", ""):gsub("^%s+", ""):gsub("%s+$", "")
            if w == "" then w = "?" end
            key = w:sub(1, 24)
        end)
        local by = self._stats.abortsBy
        by[key] = (by[key] or 0) + 1
        -- Debug, not Info: a healer holding position stops every reposition, so at
        -- Info this spammed "stopped: stopped" endlessly (owner 2026-08-10).
        AA.Log:Debug("Steering", "stopped: %s", tostring(why))
    end
    -- SAY HOW IT ENDED, before _goal is dropped below. See _reportEnd.
    pcall(self._reportEnd, self, ok, why)
    local cb = self._onDone
    -- _goal goes with _points: it belongs to the run that just ended, and a
    -- Chase (which sets _active without going through Follow) must not inherit
    -- a destination from the journey before it.
    self._points, self._onDone, self._goal = nil, nil, nil
    self._keepAnchor = nil
    if cb then pcall(cb, ok, why) end
end

-- === PUBLIC ==============================================================

-- points: array of {x=,y=,z=}. Index 1 is assumed to be near the player (it is
-- what AA.Engine.path returns), and is skipped the moment it reads as reached.
function Steering:Follow(points, onDone, opts)
    if type(points) ~= "table" or #points < 1 then
        AA.Log:Warn("Steering", "Follow: need at least one waypoint.")
        return false
    end
    -- Take over cleanly from any previous run rather than stacking two drivers.
    if self._active then self:ReleaseAll() end
    -- A live chase MUST end here. _chaseTick runs before the waypoint machinery
    -- and returns, so a stale chase would silently swallow every tick of this new
    -- path -- the character would drive at the old chase point while the caller
    -- believed it was walking the route it just handed over. Real case: melee
    -- loses its target and falls back to _prepFollow.
    self._chase = nil
    -- Fresh route, fresh recovery ladder. A previous journey that ended half way
    -- up it must not have this one give up early.
    self._stuckAttempts, self._hardStuck = 0, false
    self._stuckPauseUntil = nil
    self._stuckPos = nil
    self._stuckBacked, self._solidAt, self._ahead = nil, nil, nil
    self._rayRecN, self._rayRecAt, self._aheadCoolUntil = 0, nil, nil
    self._chordAt, self._tok = nil, nil
    -- Nor carry the last route's "what stopped us" into this one's verdict.
    self._blockedWhy, self._blk = nil, nil
    -- Which Follow this is (async verdicts check it) and which APPROACH --
    -- AA.Blocked counts one strike per approach to a spot.
    self._followSeq = (self._followSeq or 0) + 1
    -- Per-move humanisation caches. These live on the waypoint tables, which can
    -- be reused from a route cache; clearing them per move stops one arrival
    -- radius sticking to a waypoint (and therefore to an account) forever.
    for k = 1, #points do
        local p = points[k]
        if type(p) == "table" then p._hr = nil; p._fr = nil end
    end
    self._approach = (self._approach or 0) + 1
    -- A new route has no keep anchor until MoveTo gives it one (_keepRoute).
    self._keepAnchor = nil
    -- Part-confirmed block from the last route, discarded with it. NOT the
    -- cooldown -- that is a file-local precisely so this line cannot clear it.
    self._blockedSince, self._blockTraceAt = nil, nil
    self._blockPx, self._blockPy = nil, nil
            self._waterEscapeSince, self._waterEscapeLoggedAt = nil, nil
    self._recover = nil
    -- opts.replan(cb) -- asked for a fresh corridor after a wall stop. Optional:
    -- without it the recovery still stops and turns, it just cannot re-route.
    self._replan = opts and opts.replan or nil

    -- opts.extend(cb) -- asked for the NEXT BATCH of the route already being
    -- walked, when the waypoint list runs out and the server still owes
    -- corridor. Distinct from replan: replan throws the route away and asks
    -- again, extend continues it. Optional -- without it the old
    -- exhaust-and-replan behaviour is unchanged. See _exhausted.
    self._extend = opts and opts.extend or nil
    self._extending = false
    self._prefetchDone, self._prefetchAt = false, nil

    -- opts.arriveWithin -- how close the CALLER needs to get, in yards.
    -- Defaults to steering's own ARRIVE_FINAL. A gatherer passes its interact
    -- range so a route that ends 4 yd from a node it can reach at 5 counts as
    -- arrived instead of unreachable.
    local aw = tonumber(opts and opts.arriveWithin)
    self._arriveWithin = (aw and aw > 0) and math.max(aw, cfg.ARRIVE_FINAL) or nil
    -- opts.noHumanise -- walk this move plainly: no humanised pause (Humanise:Allowed).
    -- And no pause carried over from the last move.
    self._noHumanise = (opts and opts.noHumanise) and true or nil
    self._pause, self._hIdx, self._hPts, self._hFollowWalk = nil, nil, nil, 0
    self._os = nil        -- nor a turn (or an overshoot) of the last move's (_overshoot)

    -- opts.goal = {x=,y=,z=} -- the caller's TRUE destination.
    --
    -- Steering cannot derive this. The last waypoint is the end of the corridor
    -- it was handed, which is a different point entirely once the route has been
    -- truncated -- 192.3 yd different in the case measured on 2026-09-23. So the
    -- caller, which knows where it asked to go, has to say. _exhausted is the
    -- only reader; with no goal it keeps the old "list ran out = arrived" rule.
    --
    -- COPIED, not aliased: this is held across an async replan, and a caller
    -- that reuses one table for successive destinations would otherwise move
    -- the goal out from under a journey already in flight.
    local g = opts and opts.goal
    if type(g) == "table" and tonumber(g.x) and tonumber(g.y) then
        self._goal = { x = tonumber(g.x), y = tonumber(g.y), z = tonumber(g.z), arriveZ = tonumber(g.arriveZ) }
    else
        self._goal = nil
    end
    self._exhaustReplans = 0
    self._exhaustChain = 0
    -- Cleared with the budget: a NEW follow is a new goal, and last route's
    -- shortfall must not veto this one's first replan.
    self._lastShortfall = nil
    -- ...nor its same-route verdicts (_sameRouteAgain): one back-off per Follow.
    self._sameReplans, self._sameAt, self._backoff, self._routeFrom = 0, nil, nil, nil
    -- ...nor a correction it was half way through (_followTurn).
    self._trackUntil, self._turnDir, self._turnDirAt = nil, nil, nil
    -- ...nor a face-move episode (review L3).
    self._fm, self._fmMoving, self._fmChaseDropUntil = nil, false, nil
    -- ...nor the teleport guard's (_teleportGuard): this route is judged
    -- from where we stand now, on the map we read from here.
    self._tp, self._tpLast, self._tpMapId, self._tpMapAt = nil, nil, nil, nil
    self._tpResume = nil

    -- Already standing on the destination? Then there is nothing to steer, and
    -- trying holds forward into whatever is there until the stuck watchdog
    -- fires. Callers get the same success they would have got by walking.
    do
        -- THE GOAL, NOT THE CORRIDOR'S END. This file already says why, twenty
        -- lines up, about _exhausted: "the last waypoint is the end of the
        -- corridor it was handed, which is a different point entirely once the
        -- route has been truncated -- 192.3 yd different". That note called
        -- _exhausted "the only reader" of _goal, and this short-circuit is
        -- exactly the second one it should always have had.
        --
        -- Measured live 2026-09-28 in Darnassus. The server kept handing back
        -- stub corridors that ended beside us:
        --
        --   waypoints ran out 62 yd short of the goal -- replanning (1/2).
        --   replanned: 5 waypoints.
        --   waypoints ran out 58 yd short of the goal -- replanning (1/2).
        --   already at destination -- not moving.          <- 58 yards short
        --
        -- The caller was told it had ARRIVED and moved on to the next step, on
        -- a loop, at the top of a ramp. Testing the goal makes that impossible:
        -- a stub corridor can no longer masquerade as a finished journey.
        local dest = self._goal or points[#points]
        local px, py, pz = playerPos()
        if px and dest and dest.x then
            if atGoal(px, py, pz, dest, cfg.ARRIVE_FINAL, cfg) then
                self:ReleaseAll()
                -- *** _active MUST BE CLEARED HERE. *** Measured live in a rated
                -- arena, 2026-08-27: "steering.lua:891 attempt to get length of
                -- local 'pts' (a nil value)".
                --
                -- The wedge: Chase() sets _active = true and _points = nil. This
                -- function then clears _chase above and returns HERE, before
                -- `self._points = points` below ever runs -- and ReleaseAll only
                -- releases KEYS, it does not clear _active. So the driver stays
                -- active with _chase nil AND _points nil, _chaseTick declines the
                -- tick, and the waypoint loop below does `#nil`.
                --
                -- Pre-existing, but only reachable once something calls Follow
                -- with a destination we are already stood on WHILE a chase runs.
                -- The healer brain drives Chase; the four _moveFor callers added
                -- in 2.187.62-66 (escape_silence, scream_setup, flee_aoe) all
                -- route to MoveTo -> Follow and can pick a goal inside
                -- ARRIVE_FINAL of the player. That is what surfaced it.
                self._active = false
                AA.Log:Debug("Steering", "already at destination, not moving.")
                if onDone then pcall(onDone, true, "already there") end
                return true
            end
        end
    end

    self._points = points
    -- START AT 2, NOT 1. Waypoint 1 is the path's START -- AANav's snapped
    -- entry onto the navmesh, which is NOT the player's position.
    --
    -- MEASURED: player at (8200,-4375), corridor wp1 at (8177,-4376) -- 23
    -- yards BEHIND, in the opposite direction to the destination. Steering from
    -- index 1 therefore walked backwards to reach it and hit the stuck
    -- watchdog: "vendor FAILED: travel: stuck" with a perfectly good 7-point
    -- path in hand.
    --
    -- The engine's MovePath loops `for i = 2, #path` for exactly this reason
    -- (utils/nav.lua:377). That detail was in the code I read and I did not
    -- carry it over.
    --
    -- KEPT after walkedPast landed, and the two do not overlap. Projection
    -- needs an INCOMING segment, so it can judge wp2..wpN and never wp1;
    -- this line is the only thing that can drop wp1. Disjoint jobs, so they
    -- cannot fight -- and dropping this line would put back the measured 23
    -- yd walk-backwards for every corridor whose entry snap is a lone point
    -- rather than a densified tail.
    self._index = (#points >= 2) and 2 or 1
    -- Where this corridor was asked from, near enough: see _sameRouteAgain.
    do
        local fx, fy = playerPos()
        self._routeFrom = fx and { x = fx, y = fy } or nil
    end
    self._active = true
    self._startedAt = GetTime()
    self._progressAt, self._progBest, self._progPts, self._chk = self._startedAt, nil, nil, nil
    do
        local sx, sy = playerPos()
        self._startPos = sx and { x = sx, y = sy } or nil
    end
    self._lastMoveAt = GetTime()
    self._lastPos = nil
    self._yielded = false
    self._onDone = onDone
    self._stats.follows = self._stats.follows + 1
    AA.Log:Debug("Steering", "following %d waypoints", #points)
    -- A ROUTE THAT STARTS SOMEWHERE ELSE was planned from a stale read (see
    -- _teleportGuard): not walked; asked again once the position settles.
    -- Only an AANav route (it carries a replanner, and its waypoint 1 is the
    -- snapped start beside us) -- a one-point walk has no start to judge.
    if #points >= 2 and type(self._replan) == "function" and self._routeFrom then
        local p1 = points[1]
        local x1, y1 = tonumber(p1 and p1.x), tonumber(p1 and p1.y)
        if x1 and y1 then
            local d = dist2D(self._routeFrom.x, self._routeFrom.y, x1, y1)
            if d > cfg.TP_FIRST_YD and not self:_tpExempt() then
                if self:_tpAskedFromHere(points, self._routeFrom.x, self._routeFrom.y) == true then
                    -- The server's own snap from here: re-asking would only
                    -- repeat the ask (review M1). Walked, as it always was.
                    AA.Log:Debug("Steering", "the route's first waypoint is %.0f yd away, but it was "
                        .. "asked from here, so walking it.", d)
                else
                    self:_tpBegin(GetTime(), ("the route's first waypoint is %.0f yd away"):format(d))
                end
            end
        end
    end
    return true
end

-- Path to a point through AANav, then steer it. Falls back to a straight line
-- when the engine (and so AA.Engine.path) is not loaded -- steering a straight line
-- is still useful for a short hop and for testing.
--
-- ARENA OVERRIDE (plan docs/superpowers/plans/2026-08-11-arena-navmesh.md,
-- Task 9): inside a meshed arena (AA.ArenaNav:IsAvailable()) the corridor
-- comes from the LOCAL grid A* instead of AA.Engine.path -- no runtime HTTP, no
-- server round trip, and no straight line across a ledge the grid knows is a
-- drop. If PathTo cannot find a route, we do NOT fall through to the
-- straight-line fallback below (that is exactly the "ran straight off the
-- ledge" behaviour this feature replaces) -- take one snapped, verified-
-- walkable short step toward the goal, or hold and report false.
-- === THE STRAIGHT-LINE FALLBACK IS NOW EXPLICIT (2026-08-21) =============
--
-- This function is NOT a pathfinder. It asks whatever path source applies and
-- then drives Steering:Follow. When no source answers it invents a two-point
-- line from here to there -- which is a straight line into whatever is between.
--
-- THAT FALLBACK USED TO BE SILENT AND UNDETECTABLE. The engine path function
-- returns `{start, end}` on failure, this accepted anything with `#res >= 2`,
-- and so the "no path" log at the bottom almost never fired. The pet battler
-- straight-lined into a building for hours on exactly this, and the audit found
-- the same trap still live in interact, bot_move and travel.
--
-- Owner rule: AANav does ALL pathing (MD/CLAUDE.md). So a caller that wants a
-- real route must use AA.Navigation:MoveTo, which goes to AANav and brings a
-- replanner. This function now REFUSES to invent a line unless the caller says
-- it may, with `opts.allowStraightLine = true`.
--
-- WHY NOT JUST DELETE THE FALLBACK. One caller legitimately depends on it:
-- arena. ArenaNav:PathTo returns nil whenever EZNav is the backend -- deliberate
-- and documented at arena_nav.lua:79-85, because EZNav's GeneratePath is ASYNC
-- and this call is synchronous -- and the straight line is what makes arena
-- movement work at all today. Refusing outright would have stopped every arena
-- reposition on a customer install. So arena opts IN, in one place, visibly.
--
-- The refusal returns false, which every caller already handles: they all treat
-- a false return as "could not issue a move".
-- === EZNAV ASYNC ROUTING (Tier 1) ========================================
--
-- Spec: docs/superpowers/specs/2026-09-04-eznav-async-steering.md
--
-- On an arena map where EZNav is the backend, ArenaNav:PathTo returns nil BY
-- DESIGN (arena_nav.lua:124) because EZNav's GeneratePath is asynchronous and
-- this call is not. The fallback below then builds a TWO-POINT path, which is a
-- straight line, and the character walks at the goal through whatever is in the
-- way. That is the "stuck on ledges and walls" report.
--
-- So: keep the straight line as the BRIDGE (refusing to move until a route lands
-- would stop every arena reposition for the search duration -- the exact failure
-- the 2026-08-24 fix was about), fire an async request alongside it, and upgrade
-- the move in place when the route arrives.
--
-- *** THE REQUEST POLICY IS LOAD-BEARING, NOT A DETAIL. *** eznav.lua:1430 keeps
-- ONE search slot: a new GeneratePath REPLACES the one in flight. An unthrottled
-- caller re-issuing per tick would clobber it forever, never finish a search,
-- keep the straight line anyway and burn the CPU doing it -- strictly worse than
-- today. Hence: one in flight, latest-wins, a floor between requests, and a
-- goal-moved test before re-asking.
local EZ_REQ_MIN_INTERVAL = 0.5   -- seconds between requests, at most
local EZ_REQ_TIMEOUT      = 4.0   -- an in-flight request older than this is stale
local EZ_GOAL_DRIFT       = 3.0   -- yards; goal moved less than this -> do not re-ask
local EZ_MIN_POINTS       = 3     -- fewer than 3 points is a straight line already
local EZ_MIN_GAIN         = 1.15  -- route must be >=15% longer than the direct line
-- How long we will stand still waiting for a route WHEN THE DIRECT LINE IS
-- KNOWN BLOCKED. Only ever paid on an obstructed move; a clear line never waits.
-- Kept short on purpose: refusing to move is a worse failure than a bad step,
-- and 1,515 refusals / 0 moves is exactly what the 2026-08-24 incident was.
local EZ_HOLD_GRACE       = 1.0   -- seconds

-- Upgrade only when the route is MATERIALLY different from the line we are
-- already walking. On open ground EZNav returns essentially the direct path, and
-- swapping to it would cost a Follow() -> ReleaseAll() key drop (a visible
-- stutter, see bot_move.lua:127) to arrive at the same place. No obstacle, no
-- upgrade.
local function ezWorthUpgrading(points, sx, sy, ex, ey)
    if type(points) ~= "table" or #points < EZ_MIN_POINTS then return false end
    local direct = ((ex - sx) ^ 2 + (ey - sy) ^ 2) ^ 0.5
    if direct < 1 then return false end
    local total, px, py = 0, nil, nil
    for i = 1, #points do
        local p = points[i]
        if type(p) == "table" and p.x and p.y then
            if px then total = total + ((p.x - px) ^ 2 + (p.y - py) ^ 2) ^ 0.5 end
            px, py = p.x, p.y
        end
    end
    if total <= 0 then return false end
    return (total / direct) >= EZ_MIN_GAIN
end

function Steering:_ezMaybeRequest(sx, sy, sz, gx, gy, gz)
    local EZ = AA.EZNav
    if not (EZ and type(EZ.GeneratePath) == "function") then return end

    -- WHERE WE ACTUALLY WANT TO BE, RIGHT NOW. Recorded before every early
    -- return below, because the callback validates its route against this and
    -- a throttled re-ask must not leave it stale. It holds the SNAPPED goal
    -- (the same value st.goal holds), not MoveTo's raw argument -- comparing a
    -- raw goal against a snapped one can differ by the 4y snap radius, which
    -- exceeds EZ_GOAL_DRIFT and would reject good routes.
    --
    -- The previous version read `self._lastGoal`, which is a BotMove field and
    -- is never set on Steering: the drift guard was dead code that always
    -- passed. Caught in review 2026-09-05.
    local lg = self._ezLiveGoal
    if lg then lg.x, lg.y, lg.z = gx, gy, gz
    else self._ezLiveGoal = { x = gx, y = gy, z = gz } end

    local st = self._ez
    if not st then
        st = { id = 0, at = 0, inFlight = false }
        self._ez = st
    end

    -- steering.lua has no file-scope now(); GetTime is read inline here exactly
    -- as at :593 and :615.
    local tnow = (GetTime and GetTime()) or 0
    -- Same goal as the request already in flight (or just made)? Leave it alone.
    if st.goal then
        local dx, dy = gx - st.goal.x, gy - st.goal.y
        if (dx * dx + dy * dy) ^ 0.5 < EZ_GOAL_DRIFT then
            if st.inFlight and (tnow - st.at) < EZ_REQ_TIMEOUT then return end
            if (tnow - st.at) < EZ_REQ_MIN_INTERVAL then return end
        end
    end
    if (tnow - st.at) < EZ_REQ_MIN_INTERVAL then return end

    st.id = st.id + 1
    st.at = tnow
    st.inFlight = true
    st.goal = { x = gx, y = gy, z = gz }
    local myId = st.id

    -- Everything inside the callback is guarded: it runs on EZNav's ticker, well
    -- after this function returned, and a throw there would land in the nav
    -- system rather than here.
    local ok = pcall(function()
        EZ.GeneratePath(sx, sy, sz, gx, gy, gz, function(points)
            pcall(function()
                local s = self._ez
                if not s or s.id ~= myId then return end   -- superseded: drop it
                s.inFlight = false
                -- DO NOT clear _ezPending on a nil route. Clearing it reset the
                -- hold clock, so on a goal EZNav cannot answer (a SnapToMesh
                -- miss at either end) the pend was re-armed every 0.5s and the
                -- 1.0s grace never elapsed -- an indefinite refusal to move.
                -- Leaving it set lets the grace expire and the straight line be
                -- taken, which is the whole point of having a grace.
                if not points then return end

                -- Apply while ACTIVE (upgrading a move in flight) or while
                -- PENDING (we deliberately stood still because the direct line
                -- was blocked -- this route is the whole reason we waited).
                -- Checking only _active would have thrown away every route the
                -- hold was waiting for, which is the one case it exists to serve.
                local pend = self._ezPending
                if not self._active and not pend then return end

                -- Validate against the LIVE goal, not the token: by now the
                -- healer's target may have moved somewhere else entirely.
                local live = self._ezLiveGoal or s.goal
                if live then
                    local dx, dy = live.x - s.goal.x, live.y - s.goal.y
                    if (dx * dx + dy * dy) ^ 0.5 > EZ_GOAL_DRIFT then return end
                end

                local px, py = playerPos()
                if not px then return end

                -- THE PENDING CASE IS NOT THE UPGRADE CASE, and applying the
                -- same test to both would deadlock it.
                --
                -- ezWorthUpgrading exists to avoid swapping paths mid-move for
                -- no gain, because the swap costs a Follow() -> ReleaseAll() key
                -- drop the player sees as a stutter. When we are HOLDING, there
                -- is no move to stutter and we are deliberately standing still:
                -- rejecting the route there would leave the character frozen
                -- until the grace expired, which is worse than any path it could
                -- have followed. So when pending, take ANY usable route.
                if pend then
                    self._ezPending = nil
                    if #points >= 2 then
                        self._stats.ezHoldRoutes = (self._stats.ezHoldRoutes or 0) + 1
                        AA.Log:Debug("Steering",
                            "EZNav route landed while holding (%d pts), moving", #points)
                        self:Follow(points, self._onDone)
                    end
                    return
                end

                if not ezWorthUpgrading(points, px, py, s.goal.x, s.goal.y) then
                    self._stats.ezSkipped = (self._stats.ezSkipped or 0) + 1
                    return
                end

                self._stats.ezUpgrades = (self._stats.ezUpgrades or 0) + 1
                AA.Log:Debug("Steering", "EZNav route landed (%d pts), upgrading",
                    #points)
                self:Follow(points, self._onDone)
            end)
        end)
    end)
    if not ok then st.inFlight = false end
end

-- === KEEP THE ROUTE WHEN THE GOAL BARELY MOVES ==========================
--
-- Arena movers re-issue MoveTo every BotMove tick, and their goals jitter: a
-- healer's centroid, a kite point, a chase spot a step to the side. Every call
-- used to search the grid again and re-Follow the answer -- a new _followSeq,
-- a fresh stuck ladder, and an 8 ms slice (PATH_SLICE_MS) spent re-deriving
-- the route already being walked, or worse a "pending" that held the mover
-- while it re-derived it. Measured in tools/test_steering_keeproute.lua: 30
-- goal moves of < 3 yd at BotMove rate cost 30 PathTo calls; kept, 0.
--
-- So the current grid route is KEPT, its last point moved to the new goal,
-- when all of these hold:
--   - Steering is driving a grid route (_pathSrc "grid"): an AANav corridor,
--     a line-snap or a straight line is replanned exactly as before;
--   - the snapped goal is within KEEP_GOAL_YD of the goal the route was
--     SEARCHED for (self._keepAnchor), so only the final leg changes. The
--     anchor never moves on a keep. Measuring against the route's current
--     end instead -- which every keep overwrites -- bounds only the step per
--     call: a goal drifting 1 yd a tick would never force a replan, and the
--     route would decay into the old corners plus one straight line from
--     the second-last corner to wherever the goal had wandered (a target
--     circling a pillar back to our side, and us still walking to the far
--     corner and back). The anchor is set only when MoveTo Follows a grid
--     route, cleared by every Follow and every end of a run, and bound to
--     that route's points table, so anything else that installs points
--     (a Chase, a replan) can never be kept against a stale anchor;
--   - the player is within KEEP_CORRIDOR_YD of the leg being walked
--     (points[index-1] -> points[index]): off it -- knocked back, feared,
--     detoured -- the route no longer starts where we are;
--   - the new final leg, from the corner before the end to the new goal, is
--     a walkable line at PATH_CLEAR_YD, the clearance _smooth gives its own
--     shortcuts. WalkableLine's nil (no grid) is a question, not a yes: it
--     replans, which is today's behaviour;
--   - ON THE LAST LEG (_index == #points) the line from where we STAND to the
--     new goal is walkable too: that is the line Steering then drives, and
--     we may be up to KEEP_CORRIDOR_YD off the prev->end line -- more than
--     the 2 yd clearance -- so prev->goal alone could pass while our own line
--     clips a wall corner or crosses a ledge edge. Replanning from the player
--     never had that exposure; this check keeps it that way.
-- KEEP_CORRIDOR_YD is 3: one-and-a-half 2 yd cells, and inside walkedPast's
-- 5 yd lateral bound (cfg.PASSED_CORRIDOR), so a kept route never sends us
-- back for a point. _index, _followSeq and the stuck state are untouched --
-- that is the point.
--
-- KEEP_GOAL_YD is 6, NOT 3. It was 3, the same as bot_move's REISSUE_DRIFT:
-- BotMove:_steerTo does not call MoveTo at all until its goal has moved 3 yd
-- from the last one it issued, so every MoveTo that reached here from BotMove
-- -- the arena movers' only caller -- had already moved >= 3 yd, and route
-- keeping never fired for it (final review, Important 2). What makes a
-- longer final leg safe is not the distance but the two WalkableLine checks
-- above, which still pass or replan exactly as before. 6 is also
-- ArenaNav's PATH_GOAL_KEEP_YD: a search may finish on a goal up to 6 yd
-- from the one now asked for, and MoveTo moves its last leg with this.
--
-- AN UNREACHABLE RETARGET IS KEPT TOO. When the asked-for goal was
-- unreachable, MoveTo walks to NearestReachable instead, and the anchor
-- records the REQUEST (rx, ry) beside the reachable end. The next tick asks
-- for the same unreachable goal; measured against the reachable end it is
-- far off, so it was replanned -- the unreachable answer, NearestReachable
-- and a full search back to the same spot, every tick. A request within
-- KEEP_REQ_YD (one 2 yd cell) of the recorded one keeps the route as it is.
--
-- The goal is snapped with AN:_snap, the grid's own, not the public
-- SnapToWalkable: with the EZNav toggle on that routes to EZNav SnapToMesh
-- (~3 ms a call) and answers from a different mesh than the route's.
local KEEP_GOAL_YD     = 6.0
local KEEP_CORRIDOR_YD = 3.0
local KEEP_REQ_YD      = 2.0

function Steering:_keepRoute(px, py, x, y, z, pz)
    if not (self._active and self._pathSrc == "grid") then return false end
    local pts, i = self._points, self._index
    if type(pts) ~= "table" or #pts < 2 or not i or i < 2 or i > #pts then return false end
    local anchor = self._keepAnchor
    if not (anchor and anchor.pts == pts) then return false end
    local AN = AA.ArenaNav
    if not (AN and AN.WalkableLine and AN._snap and px and x and y) then return false end

    -- Distance to the SEGMENT, not its line: past either end of the leg is
    -- off the corridor too.
    local a, b = pts[i - 1], pts[i]
    if not (a and b and a.x and b.x) then return false end
    local sx, sy = b.x - a.x, b.y - a.y
    local len2 = sx * sx + sy * sy
    local t = 0
    if len2 > 1e-6 then
        t = ((px - a.x) * sx + (py - a.y) * sy) / len2
        if t < 0 then t = 0 elseif t > 1 then t = 1 end
    end
    if dist2D(px, py, a.x + sx * t, a.y + sy * t) > KEEP_CORRIDOR_YD then return false end

    -- The same unreachable goal the route was retargeted from: keep it as
    -- it is (see AN UNREACHABLE RETARGET IS KEPT TOO).
    if anchor.rx and dist2D(anchor.rx, anchor.ry, x, y) <= KEEP_REQ_YD then
        AA.Log:Debug("Steering", "arena: route kept (same unreachable goal)")
        return true
    end

    -- The same snap the search makes of a goal (_astar: 6 yd).
    local okS, gx, gy, gz = pcall(AN._snap, AN, x, y, z, 6)
    if not (okS and gx) then return false end
    local moved = dist2D(anchor.x, anchor.y, gx, gy)
    if moved > KEEP_GOAL_YD then return false end

    local prev = pts[#pts - 1]
    if not (prev and prev.x) then return false end
    local ok, line = pcall(AN.WalkableLine, AN, prev.x, prev.y, gx, gy, AN.PATH_CLEAR_YD, nil, prev.z)
    if not (ok and line == true) then return false end
    if i == #pts then
        ok, line = pcall(AN.WalkableLine, AN, px, py, gx, gy, AN.PATH_CLEAR_YD, nil, pz)
        if not (ok and line == true) then return false end
    end

    local np = { x = gx, y = gy, z = gz }
    if AN.CellOf then
        local okC, cx, cy = pcall(AN.CellOf, AN, gx, gy)
        if okC then np.cx, np.cy = cx, cy end
    end
    pts[#pts] = np
    AA.Log:Debug("Steering", "arena: route kept (goal moved %.1f yd)", moved)
    return true
end

-- === A PENDING SEARCH MAY HOLD FOR 0.75 s, NOT FOR EVER ==================
--
-- "pending" holds the mover (BotMove's _routeAroundBlock stands still on it
-- rather than Chase down a blocked line). Each ask for a goal more than
-- PATH_GOAL_KEEP_YD from the running job's replaces that job, so a goal that
-- keeps moving could keep a search pending, and the healer standing, for as
-- long as it kept moving (final review, Important 1; spec: no holding stall
-- over 1 s). This clock is Steering's, so it survives job replacement:
-- _pendSince is when the current unbroken run of pending answers began, and
-- past PEND_MAX_S the answer is treated as "fail" -- the line-snap, or the
-- EZ hold whose grace is then counted from _pendSince, so the whole
-- stand-still stays inside EZ_HOLD_GRACE. A gap of PEND_GAP_S with no
-- pending ask (the mover stopped asking: casting, arrived, another branch)
-- ends the run; a route, a kept route, or any other answer clears it.
local PEND_MAX_S = 0.75
local PEND_GAP_S = 0.5

function Steering:MoveTo(x, y, z, onDone, opts)
    -- True only when THIS call returned false because the arena route is
    -- still being searched (see the "pending" branch below).
    self._arenaPending = nil
    -- Set when a pending run outlived PEND_MAX_S this call: the EZ hold's
    -- grace then starts at _pendSince (see PEND_MAX_S).
    local holdSince
    -- The goal as ASKED, before an unreachable retarget changes x, y.
    local reqX, reqY, retargeted = x, y, false
    -- The player as read in the arena branch, for the post-Follow keep.
    local apx, apy, apz
    -- === A DESTINATION THAT ALREADY BEAT US =============================
    --
    -- FIRST, before either branch, because BOTH can pick the same doomed goal.
    --
    -- MEASURED 2026-09-10, owner's Solo Shuffle: the arena branch below ALREADY
    -- traces the direct line (Lidar:LosBlocked, ~40 lines down) and already
    -- holds for a route when it is blocked -- and then, by explicit design,
    -- "falls through and takes the line" when EZ_HOLD_GRACE expires, on the
    -- reasoning that "walking into a wall is bad, refusing to move at all is
    -- worse". That trade is RIGHT for a pillar: the route lands, or you shuffle
    -- into it for a moment and walk on.
    --
    -- It is wrong for Black Rook Hold's middle gate, and that is the whole bug.
    -- The gate never opens, so no route can ever come back -- the navmesh has
    -- the opening as walkable floor -- so the grace expires EVERY time and the
    -- bot takes the blocked line EVERY time, forever.
    --
    -- The missing input was never "is the line blocked" (we knew) but "did
    -- going there already fail". _recoverStuck now records exactly that, and
    -- checking it here is what turns one wasted attempt into one wasted attempt
    -- instead of an infinite series of them.
    if self:_destUnreachable(x, y) then
        AA.Log:Debug("Steering",
            "MoveTo declined: (%.0f, %.0f) beat the stuck ladder recently.",
            x or 0, y or 0)
        return false
    end
    local pts
    local AN = AA.ArenaNav
    local inArena = AN and AN.IsAvailable and AN:IsAvailable()
    if inArena then
        local px, py, pz = playerPos()
        if not px then
            AA.Log:Warn("Steering", "MoveTo: player position unreadable.")
            return false
        end
        -- BEFORE PathTo, so a kept route starts no search at all (see
        -- _keepRoute). _arenaPending was cleared on entry and stays clear: we
        -- are moving. A pending job for some other goal is left to its own
        -- rules (replaced by the next different goal, dropped after
        -- PATH_JOB_TTL) -- it steers nothing. The caller's onDone is
        -- installed as Follow would have.
        apx, apy, apz = px, py, pz
        -- FOE AVOIDANCE (opts.avoid, the arena healer's route safety, see
        -- ArenaNav:PathTo): handed to every PathTo below, and it switches off
        -- the two things that cannot honour it -- a KEPT route (its last leg
        -- moves with the goal and nothing re-prices it against foes that have
        -- moved since) and the line-snap/straight-line fallback (a straight
        -- line is exactly the walk through the enemy this exists to stop).
        -- Absent, nothing here changes: pathOpts is nil and PathTo runs as
        -- it always has.
        local avoiding = type(opts) == "table" and type(opts.avoid) == "table" and #opts.avoid > 0
        local pathOpts = avoiding and { avoid = opts.avoid } or nil
        if not avoiding and self:_keepRoute(px, py, x, y, z, pz) then
            self._onDone = onDone
            self._pendSince, self._pendLast = nil, nil
            return true
        end
        local status
        pts, status = AN:PathTo(px, py, pz, x, y, z, pathOpts)
        -- === TWO ANSWERS THAT ARE NOT "NO ROUTE" ==========================
        --
        -- PathTo's statuses are documented at ArenaNav:PathTo. Two of them
        -- must NOT reach the line-snap/hold logic below, which exists for a
        -- search that ran and found nothing:
        --
        -- "unreachable": the goal's region cannot be reached from ours (the
        -- far side of a ledge we cannot climb, a sealed pocket). Line-snapping
        -- there walks at a wall or a cliff face for ever. Go to the closest
        -- spot we CAN reach instead -- ONCE: if that is unreachable too, the
        -- region data and we disagree, and a second retarget would only chase
        -- the disagreement.
        if not pts and status == "unreachable" then
            local rx, ry, rz
            if AN.NearestReachable then
                pcall(function() rx, ry, rz = AN:NearestReachable(px, py, pz, x, y, z) end)
            end
            if not rx then
                AA.Log:Debug("Steering", "arena: goal unreachable and nothing reachable near it, holding")
                return false
            end
            AA.Log:Debug("Steering", "arena: goal unreachable, going to nearest reachable spot")
            x, y, z = rx, ry, rz
            retargeted = true
            pts, status = AN:PathTo(px, py, pz, x, y, z, pathOpts)
            if not pts and status == "unreachable" then return false end
        end
        -- "pending": the search is time-sliced (8 ms a call) and has not
        -- finished. It is not a failure, so no straight line and no hold
        -- clock; the next MoveTo with the same goal resumes it. Returning
        -- false STOPS NOTHING by itself -- whatever was already steering keeps
        -- going -- so self._arenaPending says why it was false, and a caller
        -- with a fallback of its own (bot_move's Chase on a blocked line) must
        -- hold instead of taking it.
        --
        -- COALESCED like the refusal lines below: a pending route is re-asked
        -- every tick, so the first line of a burst prints and the rest are
        -- counted into one tail line.
        --
        -- BOUNDED by PEND_MAX_S (see there): past it this falls through as a
        -- "fail" to the line-snap / EZ hold below.
        if not pts and status == "pending" then
            local tnow = (GetTime and GetTime()) or 0
            if not self._pendSince or not self._pendLast or (tnow - self._pendLast) > PEND_GAP_S then
                self._pendSince = tnow
            end
            self._pendLast = tnow
            if (tnow - self._pendSince) <= PEND_MAX_S then
                self._arenaPending = true
                local ms = (AN.PendingMs and AN:PendingMs()) or 0
                local w = self._pendingLog
                if not w or (tnow - w.at) > 5 then
                    if w and w.n > 1 then
                        AA.Log:Debug("Steering", "...and %d more route-pending ticks in that burst", w.n - 1)
                    end
                    self._pendingLog = { at = tnow, n = 1 }
                    AA.Log:Debug("Steering", "arena: route pending (%.0f ms so far)", ms)
                else
                    w.n = w.n + 1
                end
                return false
            end
            holdSince = self._pendSince
            AA.Log:Debug("Steering",
                "arena: route still pending after %.2fs, taking the fallback", tnow - holdSince)
            status = "fail"
        else
            self._pendSince, self._pendLast = nil, nil
        end
        -- PATH PROVENANCE. Recorded at every assignment below too. When the bot
        -- wedges against geometry the first question is "what was it walking,
        -- and who produced it" -- and until now the log could not answer it: a
        -- grid corridor and a raw straight line both printed as a waypoint
        -- count. ArenaNav:PathTo is grid-or-nil BY DESIGN (it is synchronous and
        -- EZNav's GeneratePath is not), so "src=line" inside an arena means the
        -- grid was absent -- a different bug from "src=grid" and still stuck.
        self._pathSrc = pts and "grid" or nil
        if not pts and avoiding then
            AA.Log:Debug("Steering", "arena: no route that keeps off the foes -- holding")
            return false
        end
        if not pts then
            local nx, ny, nz = AN:SnapToWalkable(x, y, z, 4)
            if nx and AN:IsWalkable(nx, ny, nz) then
                -- === WAIT FOR A ROUTE ONLY WHEN THE LINE IS WRONG ==========
                --
                -- Owner, after the first live round: "the arena movement seems
                -- the same still". Correct, and this is why. Tier 1 upgrades the
                -- TAIL of a move: the character starts on the straight line
                -- immediately and a route lands ~0.5s later. The pillar you clip
                -- is the one right next to you, so by the time the route arrives
                -- you are already in it. Upgrading late cannot fix a bad first
                -- step.
                --
                -- So: check whether the direct line is actually obstructed. If it
                -- is CLEAR, the straight line was always the right answer -- go
                -- now, exactly as before, no delay, no regression in the common
                -- case. If it is BLOCKED, the straight line is KNOWN WRONG, and
                -- standing still for a moment beats walking into geometry.
                --
                -- Lidar:LosBlocked is the same primitive FindCoverSpot already
                -- uses, so this costs one trace, not a new subsystem.
                local blocked = false
                local Lidar = AA.Lidar
                if Lidar and Lidar.LosBlocked then
                    pcall(function()
                        blocked = Lidar:LosBlocked(px, py, pz, nx, ny, nz) and true or false
                    end)
                end

                if blocked then
                    pcall(function() self:_ezMaybeRequest(px, py, pz, nx, ny, nz) end)
                    -- Hold, but NOT forever. If EZNav cannot answer within the
                    -- grace we take the straight line anyway -- walking into a
                    -- wall is bad, refusing to move at all is worse, and that
                    -- second failure is exactly what the 2026-08-24 fix was about.
                    -- THE CLOCK MUST KEEP RUNNING. The first version of this
                    -- could hold FOREVER, in two independent ways, and both
                    -- recreate the 1,515-commands / 0-moves failure:
                    --
                    --   (a) a nil route cleared _ezPending, so the next tick
                    --       armed a FRESH pend with waited=0 and the grace was
                    --       never reached;
                    --   (b) `self._ezPending = self._ezPending or {...}` kept a
                    --       STALE pend while `waited` was only computed when the
                    --       new goal sat within EZ_GOAL_DRIFT of it -- so once
                    --       the goal moved (a healer's centroid moves every
                    --       tick) waited stayed 0 permanently.
                    --
                    -- So: retarget the pend in place when the goal drifts, and
                    -- KEEP pend.at. The grace measures "how long have we been
                    -- refusing to move", which is the thing that must be bounded
                    -- -- not "how long since we last asked about this exact
                    -- point".
                    local tnow = (GetTime and GetTime()) or 0
                    local pend = self._ezPending
                    if pend then
                        local dx, dy = nx - pend.x, ny - pend.y
                        if (dx * dx + dy * dy) ^ 0.5 >= EZ_GOAL_DRIFT then
                            pend.x, pend.y, pend.z = nx, ny, nz
                        end
                    else
                        -- After an expired pending run the stand-still began
                        -- at _pendSince, not now (see PEND_MAX_S).
                        pend = { x = nx, y = ny, z = nz, at = holdSince or tnow }
                        self._ezPending = pend
                    end
                    local waited = tnow - pend.at

                    if waited < EZ_HOLD_GRACE then
                        self._stats.ezHolds = (self._stats.ezHolds or 0) + 1
                        AA.Log:Debug("Steering",
                            "arena: direct line blocked, holding %.2fs for a route", waited)
                        return false
                    end
                    -- Grace expired: fall through and take the line.
                    self._stats.ezHoldExpired = (self._stats.ezHoldExpired or 0) + 1
                    self._ezPending = nil
                end

                pts = { { x = px, y = py, z = pz }, { x = nx, y = ny, z = nz } }
                self._pathSrc = "line-snap"
                if not blocked then
                    -- Line is clear, so this move is fine as-is. Still ask, in
                    -- case the route differs materially further along.
                    pcall(function() self:_ezMaybeRequest(px, py, pz, nx, ny, nz) end)
                end
            else
                AA.Log:Debug("Steering", "arena: no walkable path, holding")
                return false
            end
        end
    end
    if not pts then
        -- Unchanged non-arena behaviour: AANav's own path, then straight line.
        local LN = AA.Engine
        if LN and type(LN.path) == "function" and LN.player then
            local ok, res = pcall(LN.path, LN.player, { x = x, y = y, z = z })
            if ok and type(res) == "table" and #res >= 2 then
                pts = res
                self._pathSrc = "aanav"
            end
        end
        -- A TWO-POINT ANSWER IS THE STRAIGHT LINE, not a corridor. The engine hands
        -- back {start, end} when it has nothing, so `#res >= 2` cannot tell a
        -- real route from a refusal -- treat exactly-two as no-path.
        if pts and #pts <= 2 then pts = nil end

        if not pts then
            if not (opts and opts.allowStraightLine) then
                -- LOUD, and Warn not Debug: a silent Debug line is precisely how
                -- this hid. Naming the caller makes the next one findable.
                --
                -- COALESCED, because the caller is a movement loop. bot_move
                -- re-issues the same move every tick, so a three-second refusal
                -- window produced ~30 identical WARN lines and read like a
                -- catastrophe (owner, 2026-08-21: "why do i get a failed force
                -- move to with steering in arena??? wth!"). It was a transient
                -- -- see the availability-cache fix in aa/systems/arena_nav.lua.
                --
                -- The FIRST refusal of a burst still prints immediately and in
                -- full: this suppresses repetition, never the signal. The tail
                -- line then reports how many were folded away, so a genuinely
                -- persistent refusal still looks persistent instead of quiet.
                local owner = tostring(opts and opts.owner or "unknown")
                local now = (GetTime and GetTime()) or 0
                local w = self._moveRefuseWarn
                if not w or w.owner ~= owner or (now - w.at) > 5 then
                    if w and w.n > 1 then
                        AA.Log:Warn("Steering",
                            "...and %d more refusals for %s in that burst",
                            w.n - 1, w.owner)
                    end
                    self._moveRefuseWarn = { owner = owner, at = now, n = 1 }
                    AA.Log:Warn("Steering",
                        "MoveTo refused: no real path to (%.0f, %.0f) and straight-line "
                        .. "is not allowed here. Use AA.Navigation:MoveTo for a routed "
                        .. "move (caller: %s)",
                        x or 0, y or 0, owner)
                else
                    w.n = w.n + 1
                end
                return false
            end
            local px, py, pz = playerPos()
            if not px then
                AA.Log:Warn("Steering", "MoveTo: player position unreadable.")
                return false
            end
            -- THE LINE IS THE MOVE HERE, so trace it before walking it. See the
            -- DO NOT WALK AT A WALL block at the top of this file. Refusing
            -- returns false, which every caller already treats as "could not
            -- issue a move" -- the same contract the allowStraightLine refusal
            -- above uses.
            -- Unreachability is already checked at the top of MoveTo for both
            -- branches; this is the NON-ARENA line trace. The arena branch does
            -- its own (Lidar:LosBlocked, with the EZNav hold) further up.
            if lineHitsWall(px, py, pz, x, y, z) then
                local owner = tostring(opts and opts.owner or "unknown")
                local now = (GetTime and GetTime()) or 0
                local w = self._wallRefuseWarn
                if not w or w.owner ~= owner or (now - w.at) > 5 then
                    if w and w.n > 1 then
                        AA.Log:Warn("Steering",
                            "...and %d more wall refusals for %s in that burst",
                            w.n - 1, w.owner)
                    end
                    self._wallRefuseWarn = { owner = owner, at = now, n = 1 }
                    AA.Log:Warn("Steering",
                        "MoveTo refused: solid geometry between us and (%.0f, %.0f) "
                        .. "and no route to go round it (caller: %s)",
                        x or 0, y or 0, owner)
                else
                    w.n = w.n + 1
                end
                return false
            end
            pts = { { x = px, y = py, z = pz }, { x = x, y = y, z = z } }
            self._pathSrc = "line"
            AA.Log:Debug("Steering", "straight line (allowed by %s).",
                tostring(opts and opts.owner or "caller"))
        end
    end
    -- SAY WHAT KIND OF PATH THIS IS, in one place, before we walk it.
    --
    -- Callers have always had to infer the outcome from the SHAPE of `pts`, and
    -- the comment on the AANav branch above spells out why that fails: a
    -- two-point answer IS the straight line, not a corridor, and `#pts >= 2`
    -- cannot tell them apart. That confusion produced "AANav gave no corridor"
    -- while the server was working perfectly.
    --
    -- LOGGING ONLY, deliberately. Nothing branches on this yet: the enum earns
    -- trust from a few arena sessions of logs before it is allowed to change a
    -- movement decision.
    pcall(function()
        local N = AA.Nav
        if N and N.ClassifyPath then
            local t, n = N:ClassifyPath(pts)
            AA.Log:Debug("Steering", "path: %s (%d waypoints) src=%s",
                N:PathTypeName(t), n, tostring(self._pathSrc or "?"))
        end
    end)
    -- NO opts.goal HERE, DELIBERATELY, even though (x, y, z) is right there.
    --
    -- MoveTo is the SHORT-HOP mover -- arena repositions, a few yards to an
    -- interactable, the healer's escape moves -- and its callers treat a false
    -- return as "could not move" and pick something else. Arming a shortfall
    -- failure on it would put a new abort into the combat movement path to fix
    -- a defect only ever measured on long Travel/Navigation routes, where the
    -- corridor comes back truncated. The two long-route callers pass a goal;
    -- this one keeps today's behaviour until there is a measurement that says
    -- otherwise. Same reasoning for the EZNav re-Follow above, which re-enters
    -- Follow with no opts at all.
    local followed = self:Follow(pts, onDone)
    -- The goal this grid route was searched FOR: its end, the snapped goal
    -- cell. _keepRoute measures every later goal against it (see there).
    -- Follow cleared any previous one; only a grid route that is actually
    -- being driven gets a new one.
    if followed and self._pathSrc == "grid" and self._active and self._points == pts then
        local e = pts[#pts]
        if e and e.x then
            self._keepAnchor = { x = e.x, y = e.y, pts = pts }
            -- The request it came from, when that was unreachable and this
            -- route goes to the nearest reachable spot instead.
            if retargeted then self._keepAnchor.rx, self._keepAnchor.ry = reqX, reqY end
            -- A resumed search finishes on ITS goal, which may be up to
            -- PATH_GOAL_KEEP_YD from the one asked for now (arena_nav.lua):
            -- move the last leg to this goal under the usual keep rules. A
            -- refusal leaves the route as found -- it still ends within 6 yd.
            -- Past one 2 yd cell only: a goal inside the end's own cell is
            -- that cell's centre already, and re-keeping it would only log.
            if apx and dist2D(e.x, e.y, x, y) > 2.0 then
                pcall(self._keepRoute, self, apx, apy, x, y, z, apz)
            end
        end
    end
    return followed
end

-- Trivial in-game test: walk N yards along the current heading. Proves the
-- primitives drive the character without needing a nav server or a target.
function Steering:TestForward(yards)
    yards = tonumber(yards) or 20
    local px, py, pz = playerPos()
    local facing = playerFacing()
    if not px or not facing then
        AA.Log:Warn("Steering", "TestForward: position or heading unreadable.")
        return false
    end
    local tx = px + math.cos(facing) * yards
    local ty = py + math.sin(facing) * yards
    AA.Log:Info("Steering", "test: %d yards forward from (%.1f, %.1f)", yards, px, py)
    return self:Follow({ { x = px, y = py, z = pz }, { x = tx, y = ty, z = pz } })
end

-- Face a world point WITHOUT moving -- ONE rate-limited, human turn step per
-- call, meant to be called each tick while stationary. A bot that holds position
-- otherwise keeps staring at its last movement heading (a wall) while it heals
-- 360 degrees. Owner 2026-08-10: "we dont face the direction we are casting...
-- looking at a wall and healing people behind me". Same never-snap ease/jitter
-- model as the turn block in _tick, so it reads as a mouse-look player watching
-- the fight, not a servo. Does nothing while a move is active (that owns facing).
-- `lazy` (the held face, HoldFacing): start turning only once the point is
-- more than FACE_LAZY_START_DEG off, then turn all the way in to the normal
-- deadzone. Every caster cone is 180 deg, so 35 off is still in front.
-- Measured live 2026-10-30: a healer parked between short kite steps re-faced
-- its point after every step and corrected every few degrees after a moving
-- target -- 3 to 22 left-right reversals inside one to ten seconds. Every other
-- caller (a quest cast, an interact) still gets the exact face.
function Steering:FacePoint(x, y, lazy)
    if self._active then self._faceTurning = false return end
    if self:_seated("turn") then self._faceTurning = false return end
    local sf = native("SetPlayerFacing")
    if type(sf) ~= "function" then return end
    -- Never against a held right-mouse; never against a rotation turning onto
    -- its own target (in a fight the rotation's target wins); and when it does
    -- turn, PointMayTurn records it so AA.Facing stays out of the way
    -- (aa/systems/face_owner.lua).
    local FO = AA.FaceOwner
    if FO and FO.PlayerSteering and FO.PlayerSteering() then return end
    if FO and FO.PointMayTurn then
        local okP, may = pcall(FO.PointMayTurn, FO)
        if okP and may == false then return end
    end
    local px, py = playerPos()
    local facing = playerFacing()
    if not px or not facing then return end

    local want = atan2(y - py, x - px) % TWO_PI
    -- Never point dead-on a target: hold a small, re-drawn offset.
    local H = AA.Humanise
    if H and H.SkewFacing then
        local okS, skewed = pcall(H.SkewFacing, H, want)
        if okS and type(skewed) == "number" then want = skewed end
    end
    local delta = angleDelta(facing, want)
    local degrees = math.deg(abs(delta))

    -- Proximity-scaled tolerance. A circling melee sweeps bearing ~10x faster at
    -- 3 yards than at 30, so a fixed 8 degree deadzone means a correction nearly
    -- every tick down there -- the "small camera turns" tell.
    local dist = dist2D(px, py, x, y)
    local dz = deadzoneFor(dist)
    if degrees <= dz then self._faceTurning = false self._faceSweep = nil return end   -- already on it; don't fidget
    if lazy and not self._faceTurning and degrees <= cfg.FACE_LAZY_START_DEG then return end
    -- A turn that started as a sweep ends as one: see FaceAngle (2026-11-29 tail snap).
    if not self._faceTurning then self._faceSweep = degrees > cfg.FLICK_DEG end
    self._faceTurning = true

    local now = (GetTime and GetTime()) or 0
    local dt = now - (self._lastFaceAt or now)
    self._lastFaceAt = now
    -- A call credits at most a few frames, however long since the last one (see FaceAngle).
    if dt <= 0 or dt > 0.5 then dt = cfg.TICK elseif dt > 0.06 then dt = 0.06 end

    self._turnRate = turnRateNow(self)
    local step
    -- NO FLICKS AT CLOSE RANGE. The flick band exists so a human-sized
    -- micro-adjust does not get stepped out over several frames. Against a
    -- circling melee it does the opposite: each correction snaps at 900 deg/s and
    -- another is needed immediately, which is the jerk being reported. Inside
    -- NEAR_YD, corrections use the ordinary eased sweep instead.
    if degrees <= cfg.FLICK_DEG and not self._faceSweep and (type(dist) ~= "number" or dist >= cfg.NEAR_YD) then
        -- Rate-limited, same as _tick. FacePoint is the path a target change
        -- actually takes, so leaving this one instant would have kept the snap
        -- even with _tick fixed.
        local maxStep = math.rad(cfg.FLICK_RATE * dt) * (0.9 + math.random() * 0.2)
        step = (delta > 0) and math.min(delta, maxStep) or math.max(delta, -maxStep)
    else
        local ease = math.min(1, math.max(0.33, degrees / 90))
        local maxStep = math.rad(self._turnRate * ease * dt) * (0.9 + math.random() * 0.2)
        step = (delta > 0) and math.min(delta, maxStep) or math.max(delta, -maxStep)
    end
    setWorldFacing(sf, (facing + step) % TWO_PI)
    heartbeat(false, step)
end

-- Hold a facing on a world point while stationary. Cheap -- just records the
-- goal; the 50Hz _tick turns toward it smoothly. Call each tick to track a moving
-- target (the bearing is recomputed live in FacePoint). StopFacing clears it.
function Steering:HoldFacing(x, y) self._faceGoal = { x = x, y = y } end
function Steering:StopFacing() self._faceGoal = nil end

-- Turn toward an ABSOLUTE heading (radians), rate-limited, one step per call.
--
-- The point-based FacePoint above cannot serve this: the engine's own facing
-- path (AA.FaceDirection, lock/n.lua:657) is handed an ANGLE, and by the time it
-- has one the point it came from is gone.
--
-- Exists so aa/core/engine_host.lua can route the vendored FaceDirection through
-- the same rate limiter as everything else instead of letting it call
-- SetPlayerFacing outright. Same maths as FacePoint -- deadzone, flick band,
-- eased sweep, per-tick jitter -- so a cast-time face looks identical to a
-- steering turn rather than a teleport.
--
-- ONE STEP per call, deliberately: callers are one-shot (a cast is about to
-- happen), and the residual is carried by _faceGoal when something set one. It
-- will not fully complete a 180 in a single call, which is the entire point.
-- `dist` is OPTIONAL: how far away the thing being faced is, in yards. Supplying
-- it enables the proximity-scaled deadzone (see the NEAR_* block) so tracking a
-- circling melee stops producing a correction every tick. Omitting it keeps the
-- tight default, so no existing caller changes behaviour by accident.
-- `lazy`: as FacePoint's -- wait until FACE_LAZY_START_DEG off, then turn all
-- the way in. Only the chase passes it, and only while standing in its stop
-- radius.
--
-- A SPARSE CALLER'S FACE IS A SWEEP, NEVER A SNAP (2026-11-20). Live, in a fight with Steering
-- inactive, the facing jumped 100-150 degrees in ONE frame -- the owner's "randomly spins in a
-- circle". The rotation asks to face its target every 0.2-0.45 s, and this credited the WHOLE gap
-- since the previous call as the turn's dt (anything up to 0.5 s), so one call wrote 39-104 degrees
-- (tools/test_steering_face_sweep.lua measures it). A call now credits at most 0.06 s (a few frames);
-- the 50 Hz tick carries the turn on (_angleGoal, only while no route is being followed) until the
-- heading is reached or the request goes stale after FACE_CARRY_S. `carry` marks that tick-driven call.
Steering.FACE_CARRY_S = 0.8     -- a field, not a local: this chunk is at Lua's 200-local limit
function Steering:FaceAngle(want, dist, lazy, carry)
    if type(want) ~= "number" then return false end
    -- Seated by Rest (see Steering:_seated). true = handled: the engine wrapper and
    -- Classic.Spell:Cast must not fall back to a raw SetPlayerFacing.
    if self:_seated("turn") then self._angleTurning = false self._angleGoal = nil return true end
    local sf = native("SetPlayerFacing")
    if type(sf) ~= "function" then return false end
    -- Never against a held right-mouse (aa/systems/face_owner.lua). true:
    -- the request is handled -- the engine wrapper must not fall back to its
    -- own raw snap.
    local FO = AA.FaceOwner
    if FO and FO.PlayerSteering and FO.PlayerSteering() then return true end
    local facing = playerFacing()
    if not facing then return false end

    want = want % TWO_PI
    local delta = angleDelta(facing, want)
    local degrees = math.deg(abs(delta))
    if degrees <= deadzoneFor(dist) then self._angleTurning = false self._angleSweep = nil self._angleGoal = nil return true end   -- already on it
    if lazy and not self._angleTurning and degrees <= cfg.FACE_LAZY_START_DEG then return true end
    -- A TURN THAT STARTED AS A SWEEP ENDS AS ONE (owner 2026-11-29, "stuttery turn when facing
    -- mobs"). Measured live: a melee face swept ~3 deg a frame until it was under FLICK_DEG off,
    -- then the flick rate landed the last 21.5 deg in ONE frame (245.2 -> 223.7). The flick rate is
    -- for a turn that BEGINS small; the tail of a long sweep keeps the sweep's rate.
    if not self._angleTurning then self._angleSweep = degrees > cfg.FLICK_DEG end
    self._angleTurning = true

    local now = (GetTime and GetTime()) or 0
    local dt = now - (self._lastFaceAngleAt or now)
    self._lastFaceAngleAt = now
    if dt <= 0 or dt > 0.5 then dt = cfg.TICK elseif dt > 0.06 then dt = 0.06 end
    if not carry then self._angleGoal = { want = want, dist = dist, at = now } end

    self._turnRate = turnRateNow(self)
    -- No flick rate at close range -- see the matching note in FacePoint. A 900
    -- deg/s snap followed immediately by another is the jerk being fixed.
    local closeIn = (type(dist) == "number" and dist < cfg.NEAR_YD)
    local rate = (degrees <= cfg.FLICK_DEG and not closeIn and not self._angleSweep) and cfg.FLICK_RATE
        or (self._turnRate * math.min(1, math.max(0.33, degrees / 90)))
    local maxStep = math.rad(rate * dt) * (0.9 + math.random() * 0.2)
    local step = (delta > 0) and math.min(delta, maxStep) or math.max(delta, -maxStep)

    setWorldFacing(sf, (facing + step) % TWO_PI)
    heartbeat(false, step)
    return true
end

function Steering:Stop()
    -- CANCEL ANY PENDING EZNAV ROUTE FIRST, on BOTH paths.
    --
    -- While holding for a route we are not _active, so Stop() took the early
    -- ReleaseAll branch and never reached _finish -- the only thing that cleared
    -- _ezPending. The in-flight route then landed on a stopped bot, saw a live
    -- pend, and called Follow(): the character walked off to a goal that had
    -- already been abandoned. Bumping the token makes any route still in flight
    -- arrive stale and be discarded.
    self._ezPending = nil
    if self._ez then self._ez.id = self._ez.id + 1; self._ez.inFlight = false end

    if not self._active then self:ReleaseAll(); return end
    self:_finish(false, "stopped")
end

function Steering:IsActive() return self._active end

-- === WHY THESE TWO ARE PUBLIC ============================================
--
-- BotMove runs its OWN goal-progress watchdog (bot_move.lua:_trackStuck) on top
-- of this driver, and it was judging "no progress" during the two periods where
-- standing still is the CORRECT behaviour. Both are already handled inside this
-- file; the outer watchdog had no way to ask about them without reaching into a
-- private field from another module, so it did not ask at all.

-- TRUE while an external gate (AA.paused, movementLocked, facingBlocked, dead)
-- has us deliberately stopped with the path still held. _tick latches _yielded
-- at steering.lua:880 and holds its own stuck clock open at :888 for exactly
-- this reason. The live _blockedBy() re-check catches a gate that closed since
-- the last steering tick -- the latch is only as fresh as the last _tick.
-- The live re-check is pcall'd and its COMPARISON is inside that pcall: this is
-- called from BotMove's tick, which is not itself guarded, and _blockedBy reads
-- unit state that can be SECRET under engine taint. A failed read answers
-- "not yielded", which is the SAFE default here -- it only means the caller
-- judges the goal on its normal timer, never that anything stops moving.
function Steering:IsYielded()
    if self._yielded then return true end
    local blocked = false
    pcall(function() blocked = (self:_blockedBy() ~= nil) end)
    return blocked
end

-- TRUE while the inner recovery is mid-flight and must be allowed to finish.
-- Covers the WALL rung of the ladder (_beginRecovery, steering.lua:1073 -- stop,
-- face the opening, replan) and the replan round trip it hands off to
-- (_endRecovery, steering.lua:1101). Both are bounded: the recovery carries a
-- 2.5s deadline and _tick ends it at steering.lua:959.
--
-- The jump/jiggle rungs are NOT reported here on purpose -- they are single
-- presses with no state to wait on, and the caller's timing margin covers them.
function Steering:IsRecovering()
    return (self._recover ~= nil) or (self._replanning == true)
end

function Steering:Status()
    return {
        active = self._active,
        waypoint = self._index,
        total = self._points and #self._points or 0,
        held = self._held,
        blocked = self:_blockedBy(),
        stats = self._stats,
    }
end

--- Pacing report for movement heartbeats. Use it to confirm the cadence is
--- sparse: a healthy run has a handful of samples per minute, min >= 0.35 s
--- (forced) or 0.9 s (routine), and no repeated clock-locked gap.
function Steering:HeartbeatStats()
    local n = HB.stats.n
    local gaps = HB.stats.gaps
    local out = { count = n, samples = #gaps }
    if #gaps == 0 then return out end
    local min, max, sum, sum2 = math.huge, 0, 0, 0
    for i = 1, #gaps do
        local g = gaps[i]
        if g < min then min = g end
        if g > max then max = g end
        sum = sum + g
        sum2 = sum2 + g * g
    end
    local mean = sum / #gaps
    local var = (sum2 / #gaps) - (mean * mean)
    out.min, out.max, out.mean = min, max, mean
    out.sd = var > 0 and math.sqrt(var) or 0
    return out
end

-- Which driver owns movement. Default "ctm" -- the engine's click-to-move path is
-- the proven one and stays in charge until steering has been watched in-game.
function Steering:Mode() return AA.Config:Get("movement.mode", "ctm") end
function Steering:SetMode(mode)
    if mode ~= "ctm" and mode ~= "steer" then
        AA.Log:Warn("Steering", "mode must be 'ctm' or 'steer'.")
        return false
    end
    if mode == "ctm" then self:Stop() end
    AA.Config:Set("movement.mode", mode)
    -- Debug, not Info: Interact flips this twice per run and logs its own
    -- lifecycle, so at Info it was two redundant lines per action.
    AA.Log:Debug("Steering", "movement mode -> %s", mode)
    return true
end

function Steering:Init()
    C_Timer.NewTicker(cfg.TICK, function()
        -- SLOW-TICK WATCHDOG. BotMove has had one since the original freeze;
        -- this loop never did, which is why an FPS complaint could show "SLOW
        -- TICK 0" and still be caused by work in here. It runs at 50Hz, so it is
        -- the hotter of the two by a wide margin.
        --
        -- GetTime is FRAME-GRANULAR: it cannot measure a single sub-frame tick.
        -- So this measures ACCUMULATED time in this callback across a one-second
        -- window instead, which is the number that actually matters -- "how much
        -- of each second is this loop consuming". Reported once per second and
        -- only when it crosses the budget, so a healthy loop is silent.
        local t0 = debugprofilestop and debugprofilestop() or nil
        local ok, err = pcall(Steering._tick, Steering)   -- no closure per tick
        if t0 then
            local ms = debugprofilestop() - t0
            Steering._budgetMs = (Steering._budgetMs or 0) + ms
            Steering._budgetN = (Steering._budgetN or 0) + 1
            local now = (GetTime and GetTime()) or 0
            if (now - (Steering._budgetAt or 0)) >= 1 then
                if Steering._budgetMs > 40 then   -- >4% of a second in one loop
                    -- AGGREGATED (issue #93: 240 of 2289 log lines were this
                    -- Warn, one per second while walking). The first over-budget
                    -- second reports at once, then at most one line a minute
                    -- with how many seconds ran over, their mean and the worst.
                    local hw = Steering._hot
                    if not hw then hw = { n = 0, sum = 0, worst = 0, at = -1e9 }; Steering._hot = hw end
                    hw.n, hw.sum = hw.n + 1, hw.sum + Steering._budgetMs
                    hw.ticks = (hw.ticks or 0) + (Steering._budgetN or 0)
                    if Steering._budgetMs > hw.worst then hw.worst = Steering._budgetMs end
                    if (now - hw.at) >= 60 then
                        AA.Log:Warn("Steering",
                            "Hot loop: %d second(s) over budget, mean %.0f / worst %.0f ms/sec in the steering tick, %.2f ms per tick at %.0f ticks/s (active=%s chase=%s wiggle=%s)",
                            hw.n, hw.sum / hw.n, hw.worst, hw.sum / math.max(1, hw.ticks), hw.ticks / hw.n,
                            tostring(Steering._active),
                            tostring(Steering._chase ~= nil), tostring(Steering._wiggle))
                        hw.n, hw.sum, hw.worst, hw.ticks, hw.at = 0, 0, 0, 0, now
                    end
                end
                Steering._budgetMs, Steering._budgetN, Steering._budgetAt = 0, 0, now
            end
        end
        if not ok then
            -- Release FIRST, then report. A throw with keys held is the
            -- runaway-character case this module exists to make impossible.
            pcall(function() Steering:ReleaseAll() end)
            Steering._active = false
            AA.Log:Error("Steering", "tick failed (keys released): %s", tostring(err))
        end
    end)

    -- The bot being stopped must drop the keys even if nothing calls Stop().
    AA.Events:On("SESSION_EXPIRED", function() pcall(function() Steering:Stop() end) end)

    AA.Log:Debug("Steering", "ready (mode=%s)", self:Mode())
end

-- =========================================================================
-- === WATER WATCHDOG -- INDEPENDENT OF WHETHER WE ARE TRYING TO MOVE ======
-- =========================================================================
--
-- Owner, 2026-08-06: "in water again and not flying off or trying to move....
-- WHY" -- after an earlier "if we get stuck in water, we should be spamming
-- jump till we are out of water".
--
-- THE FIRST ATTEMPT WAS IN THE WRONG PLACE, and this is why it never fired.
-- It went into Steering:_recoverStuck, which only runs when steering is
-- ACTIVELY MOVING and failing to make progress. MEASURED at the moment of the
-- complaint:
--
--   pos 7353,-2959,-1.8  spd=0.00
--   movementFlags = 1048576 (0x100000)   AA.IsSwimming=true  submerged=true
--   gState=idle  steering active=FALSE  stuckAttempts=nil
--
-- Detection was never the problem -- the flag constant is exactly right and
-- every swim signal read true. The problem is that there was NO MOVEMENT
-- ATTEMPT TO GET STUCK. The bot was floating, idle, with steering switched
-- off, so the stuck ladder that holds the escape was never reached. A
-- recovery that only runs while you are trying is no use to a bot that has
-- stopped trying.
--
-- So this is its own ticker: while the bot is RUNNING and the character is
-- swimming, jump. It does not ask what the gatherer is doing, whether
-- steering is active, or whether anything considers itself stuck.
--
-- Jump while submerged swims UP; jump at the surface with forward held is
-- what actually leaves the water. Both are the same press, so the escape is
-- one action repeated rather than two states to get right.
--
-- BOUNDED: after WATER_WATCHDOG_MAX_SECS it stops pressing and says so, so a
-- character in water it genuinely cannot leave (a deep pit, a fish-only zone)
-- produces one warning rather than an infinite keypress loop.
local WATER_WATCHDOG_HZ       = 2      -- presses per second
local WATER_WATCHDOG_MAX_SECS = 30     -- give up (and log) after this
local WATER_WATCHDOG_LOG_EVERY = 5
-- A WADE IS NOT A STUCK (owner, 2026-11-19: "bot is in water, no breath bar, so why the fuck are we jumping"): a route
-- across a river's shallows read as swimming for a moment and the watchdog jumped at 0 s, stepped out, and did it
-- again every two seconds. It now waits this long in the water before it presses anything. Drowning is decided above
-- and is immediate.
local WATER_WATCHDOG_GRACE_SECS = 2
-- A player swimming by hand keeps the water this long after the last movement key (issue 97).
-- On the table, not a local: the main chunk is at Lua 5.1's 200-local limit.
Steering.WATER_HAND_S = 5

-- Seconds of air left before this stops caring what else the bot is doing.
local BREATH_PANIC_SECS = 30

-- Remaining breath in seconds, or nil when we are not underwater.
--
-- GetMirrorTimerInfo reports "UNKNOWN" for an inactive slot and "BREATH" with
-- a remaining value in MILLISECONDS while submerged -- confirmed live: all
-- three slots read UNKNOWN/0 standing on land.
local function breathSecs()
    if type(GetMirrorTimerInfo) ~= "function" then return nil end
    local out
    pcall(function()
        for i = 1, 3 do
            local kind, value = GetMirrorTimerInfo(i)
            if kind == "BREATH" then
                local v = AA.UnwrapNum and AA.UnwrapNum(value) or tonumber(value)
                if type(v) == "number" and v > 0 then out = v / 1000 end
                return
            end
        end
    end)
    return out
end

function Steering:_waterWatchdogTick()
    -- === DROWNING OUTRANKS EVERYTHING, INCLUDING "IS THE BOT RUNNING" ====
    --
    -- Owner, 2026-08-06: "why am i dead, what happened?" -- found as a ghost,
    -- corpse at z=-1.77, after the last logged action was approaching a Mana
    -- Lily at water level. NOTHING IN THIS BOT WATCHED THE BREATH BAR: a grep
    -- for MirrorTimer/breath/drown across the whole tree returned only
    -- areatrigger spell NAMES. The bot would happily hold position under water
    -- until the character drowned, which is what it did.
    --
    -- Checked BEFORE the AA.running gate below, deliberately. The rest of this
    -- watchdog stays hands-off while the bot is stopped, because the character
    -- belongs to the owner then -- but a character drowning is not a
    -- preference about who is driving. Jumping is also the one input that
    -- cannot make the situation worse.
    --
    -- AA.Water (2026-10-15) when loaded: a share of the bar with hysteresis,
    -- the LIVE breath value, unreadable breath treated as a question, and the
    -- ascend it holds RELEASED once there is air again. Below is the fallback.
    local okB = false
    if AA.Water and AA.Water.BreathTick then
        local surfacing
        -- `not AA.running`: stopped, the water module surfaces at the first sight
        -- of the bar on Forever (Water._cfgFor); running, the normal threshold.
        okB, surfacing = pcall(AA.Water.BreathTick, AA.Water, GetTime(), not AA.running)
        if okB and surfacing then return end
    end
    -- Without AA.Water, or when its BreathTick threw: the old absolute check.
    local air = (not okB) and breathSecs() or nil
    if air and air <= BREATH_PANIC_SECS then
        if not self._breathLoggedAt or (GetTime() - self._breathLoggedAt) >= 2 then
            self._breathLoggedAt = GetTime()
            AA.Log:Warn("Steering",
                "Drowning: %.0fs of air left, surfacing.", air)
        end
        press("JumpOrAscendStart")
        return
    end
    self._breathLoggedAt = nil

    if not AA.running then
        self._waterSince, self._waterLoggedAt, self._waterGaveUp = nil, nil, nil
        return
    end

    -- === SOMETIMES THE WATER IS THE POINT ================================
    --
    -- Fishing parks the character at the edge of a pool ON PURPOSE -- the cast
    -- range is ~5yd and pools sit in water, so the only way to reach one is to
    -- stand in it. This watchdog and that system were directly fighting:
    -- measured 2026-09-01, "in water -- jumping to get out" fired every ~1.5s
    -- while Fishing cast into the same pool, and every cast was interrupted --
    -- 8 casts, 0 catches, then "Cast failed 8 times (face the water?)".
    --
    -- PULL, not push: we ask the system that knows, rather than having it set a
    -- flag here that could be left stale by a crash or a missed teardown. It
    -- answers true only while ACTIVE and PARKED at a claimed pool, never while
    -- travelling, so a bot that swims off course is still rescued.
    --
    -- Deliberately BELOW the drowning check above: choosing to stand in water
    -- is a preference, running out of air is not, and drowning still wins.
    local deliberate = false
    pcall(function()
        deliberate = AA.Fishing and AA.Fishing.WantsToBeInWater
            and AA.Fishing:WantsToBeInWater() and true or false
    end)
    -- === ...AND SO IS QUESTING, WHILE THE ENGINE IS DRIVING =============
    --
    -- Owner, 2026-10-01: "water is an issue, as soon as we go in water its
    -- trying to jump out, look at logs, so its fighting, jumping and just stuck
    -- lol". Quest 99143, a Junk Pile at z 57.9 with the lake surface at 57.92:
    --
    --   click: matched object Junk Pile                    x12
    --   in water (Ns) -- jumping to get out.               x12
    --   out of the water after Ns.                         x12
    --
    -- The engine was walking TO the pile; this fought it the whole way in --
    -- 46 seconds to cover a few yards -- and a jump every half second interrupts
    -- the cast that opens the pile, which is exactly what it did to Fishing.
    -- Same remedy, same PULL: ask the system that knows. The engine answers
    -- true only while it is running and actually driving the character (not
    -- stopped, paused or dead), so a bot left floating is still rescued, and
    -- Steering's own stuck ladder keeps its water escape for a route that is
    -- genuinely stuck. A reader that throws is "no".
    if not deliberate then
        pcall(function()
            deliberate = AA.QuestEngine and AA.QuestEngine.WantsToBeInWater
                and AA.QuestEngine:WantsToBeInWater() and true or false
        end)
    end
    -- === ...AND SO IS A SLAVE FOLLOWING ITS MASTER ======================
    --
    -- Tester, 2026-11-06: three slaves on "A Net Disaster" jumped nonstop in
    -- the lake, the log a pair of "in water -- jumping" / "out of the water
    -- after 0s" lines every half second. The master was in the lake and the
    -- slaves were standing where it put them; the engine is held for them
    -- (ExternalHold), so it does not answer above. Water:FollowTick rises for
    -- the step from water to land; this watchdog has nothing to add while the
    -- link to the master is up.
    if not deliberate then
        pcall(function()
            deliberate = AA.Slave and AA.Slave._hookExternalHold
                and AA.Slave._hookExternalHold() and true or false
        end)
    end
    -- === ...AND SO IS A PLAYER SWIMMING BY HAND ==========================
    --
    -- Tester, issue 97 (WoW: Forever 1.30.0, a rotation only -- no script,
    -- Steering idle): "it wouldn't let me go under the water and it kept jumping
    -- while swimming". The movement keys were held (Rest: "done resting: movement
    -- keys held"), and every few seconds this jumped / held ascend under them.
    -- PHYSICAL keys (Rest._keysHeld is false while the BOT moves, which presses no
    -- key) hand the water to the player, and it stays theirs WATER_HAND_S after
    -- the last key, so a player floating between strokes is not jumped. Drowning
    -- is decided above and still surfaces. Classic flavours only; a reader that
    -- throws is "no".
    if not deliberate then
        pcall(function()
            if not (AA.Flavour and AA.Flavour:IsClassic() == true) then return end
            if AA.Rest and AA.Rest._keysHeld and AA.Rest._keysHeld() then
                self._waterHandAt = GetTime()
            end
            deliberate = self._waterHandAt ~= nil
                and (GetTime() - self._waterHandAt) < Steering.WATER_HAND_S
        end)
    end
    if deliberate then
        self._waterSince, self._waterLoggedAt, self._waterGaveUp = nil, nil, nil
        return
    end

    local swimming = false
    pcall(function() swimming = AA.IsSwimming and AA.IsSwimming() and true or false end)
    if not swimming then
        if self._waterSince then
            AA.Log:Debug("Steering", "out of the water after %.0fs.",
                GetTime() - self._waterSince)
        end
        self._waterSince, self._waterLoggedAt, self._waterGaveUp = nil, nil, nil
        return
    end

    local now = GetTime()
    self._waterSince = self._waterSince or now
    local inFor = now - self._waterSince

    if inFor < WATER_WATCHDOG_GRACE_SECS then return end

    if inFor >= WATER_WATCHDOG_MAX_SECS then
        if not self._waterGaveUp then
            self._waterGaveUp = true
            AA.Log:Warn("Steering",
                "still in water after %.0fs of jumping. Stopping, this is not an escapable edge.",
                inFor)
        end
        return
    end

    if not self._waterLoggedAt or (now - self._waterLoggedAt) >= WATER_WATCHDOG_LOG_EVERY then
        self._waterLoggedAt = now
        AA.Log:Debug("Steering", "in water (%.0fs), jumping to get out.", inFor)
    end
    -- Not over a cast in flight (AA.CastHold): a jump breaks it. Drowning is
    -- decided above and still surfaces.
    if self:_castHold() then return end
    -- Rise when under, and at the surface a jump that is RELEASED -- a held
    -- ascend only bobs at the waterline (aa/systems/water.lua).
    if AA.Water and AA.Water.IdleEscape then
        if pcall(AA.Water.IdleEscape, AA.Water, now) then return end
    end
    press("JumpOrAscendStart")
end

-- === THE MOVEMENT LOCK CANNOT OUTLIVE THE ENGINE (issue 40, 2026-11-07) =====
--
-- Tester, 1.25.6, a warlock: "moving one w-tap every 5-10 seconds. Can't manual
-- override. When stopping rotation, I have to reload to move again." Status line:
-- `steer active ... blocked:movementLocked`.
--
-- AA.controlMovement (aa/ported/dep/control.lua) overrides the movement keys and
-- stamps a release time; the ONLY thing that gives the keys back is an AA.onTick
-- handler of the ENGINE's own tick. Stop the rotation (the engine tick stops) while
-- the lock is held, or hold it every tick, and the keys stay overridden until a
-- reload -- the player cannot move at all. This is a HOST-side ticker, so it still
-- runs then: a stopped bot never holds the keys (2 s of grace), and a running one
-- never holds them 30 s on end (every real hold is a few seconds). WoW: Forever
-- only (the file is shared with retail, which keeps its behaviour); unknown
-- flavour counts as retail.
local LOCK_STOPPED_S, LOCK_RUNNING_S = 2, 30
function Steering:_lockFailsafe()
    local classic = false
    pcall(function() classic = AA.Flavour ~= nil and AA.Flavour:IsClassic() == true end)
    if not classic then return end
    local LN = AA.Engine
    if not (LN and LN.movementLocked) then self._lockSince = nil; return end
    local now = GetTime()
    self._lockSince = self._lockSince or now
    local limit = AA.running and LOCK_RUNNING_S or LOCK_STOPPED_S
    if (now - self._lockSince) < limit then return end
    self._lockSince = nil
    if type(LN.releaseMovement) == "function" then
        pcall(LN.releaseMovement)
        AA.Log:Warn("Steering", "the movement lock was still held %s -- released it so the "
            .. "character can move.", AA.running and ("after " .. limit .. "s") or "with the bot stopped")
    end
end

if C_Timer and C_Timer.NewTicker then
    C_Timer.NewTicker(1 / WATER_WATCHDOG_HZ, function()
        pcall(function() Steering:_waterWatchdogTick() end)
        pcall(function() Steering:_lockFailsafe() end)
    end)
end

Steering._cfg = cfg   -- tests flip CORNER_CONE_FLOW off to compare against an older walk
Steering._tw = TW     -- ... and pin the turn-rate wander multiplier
AA.Steering = Steering
table.insert(AA.systems, Steering)
return Steering
