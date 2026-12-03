-- aa/systems/recovery.lua
-- Unattended death recovery: release -> corpse run -> resurrect.
--
-- Ported from V1 (engine/systems/recovery.lua, 422 lines). V1's version is
-- field-hardened -- most of its guards exist because a specific unattended run
-- failed in a specific way, and the incident dates are kept in the comments
-- below rather than being rediscovered. Do not simplify a guard without reading
-- the incident it cites.
--
-- Flow per death:
--   dead corpse  -> RepopMe() to release to the graveyard (become a ghost)
--   ghost        -> travel to GetCorpsePosition(), then Actions:RetrieveCorpse()
--   alive        -> reset
--
-- === WHAT CHANGED FROM V1 ================================================
--
--   1. Hostile scanning no longer uses SetFocus. V1 had to focus each nearby
--      unit because UnitReaction needs a unit token, and it documented that as
--      an "accepted exception" to the no-SetFocus-churn rule. V2 reads the engine's
--      object table directly -- `.reaction` and `.dead` are lazy fields on it
--      (aa/utils/objects.lua:866 for dead, the reaction handler alongside it),
--      so the whole scan is now token-free and the exception is retired.
--   2. Object shape. V1's ObjectManager entries were WRAPPERS (`entry.object`);
--      V2's buckets hand back engine object TABLES directly. Porting `.object`
--      across verbatim is exactly the bug that left the Gatherer blind on
--      2026-08-03 -- it reads the fields off the entry itself here.
--   3. `.all` does not exist in V2. The nearest bucket is `units` (BUCKETS at
--      object_manager.lua:62), which is the same "every nearby unit" set V1
--      wanted -- and it is still the right bucket for the same reason V1 gave:
--      as a ghost UnitCanAttack is false, so `enemies` is empty.
--   4. Movement teardown routes through AA.HaltMovement, so a reset cannot
--      leave Steering, ClickToMove, Travel, Flight or Interact still driving.
--   5. Straight-lining uses AA.ClickToMove:To rather than the bare native, so
--      it stops Steering first instead of fighting it for the same character.
local Host, AA = ...

local LOG = "Recovery"

local Recovery = {
    name = "Recovery",
    _active = false,
    _released = false,
    _decideAccum = 0,
}

-- V2's AA.Config has NO RegisterDefaults. V1's did, and porting its call
-- across verbatim is what made this module fail to load on first deploy --
-- "attempt to call a nil value". The gatherer records the same gap at
-- script.lua:23 and flight.lua:526 guards for it. V2's convention is that a
-- default is supplied at the READ site, so they live in one table here and
-- every read goes through cfg(). Reading with NO default is the worse half of
-- the same bug: Get returns nil, nil is falsy, and an enabled-by-default
-- system silently never runs.
local DEFAULTS = {
    corpse_run = true,
    retrieve_range = 35,    -- yd: resurrect range is ~39, leave margin
    safe_radius = 25,       -- yd: don't resurrect with a live hostile this close
    safe_wait_timeout = 60, -- s: after waiting this long, resurrect anyway (don't ghost forever)
    corpse_run_max = 240,   -- s: wall-clock ceiling on one corpse run before the Spirit Healer fallback; 0 disables
    corpse_leg_fails = 2,   -- consecutive failed corpse legs (refused/timeout/nav loop) with no progress before the Spirit Healer fallback; 0 disables
}

local function cfg(key)
    return AA.Config:Get("recovery." .. key, DEFAULTS[key])
end

-- === A NUMERIC SETTING IS NEVER USED RAW =================================
--
-- AA.Config hands back whatever was SAVED, and every one of these three values
-- lands in a COMPARISON: `d > range` in update(), `dist <= radius` inside
-- _liveHostilesNear, `waited < timeout` in _retrieveAtCorpse. A string there
-- throws in Lua 5.1 (and a Secret Value throws harder), and the throw does not
-- merely mis-answer one question -- it unwinds the whole tick, every tick, into
-- this file's "tick error" line. This ticker is the ONLY thing that ever
-- releases the spirit or accepts the corpse, so the cost is a bot dead on the
-- floor for the rest of the session rather than one wrong decision.
--
-- No panel declares these four keys today (grepped aa/ui and aa/core: nothing
-- writes recovery.*), which is exactly how a reader like this stays wrong
-- quietly until the first settings row is added. looting.lua shipped the same
-- bug on notice_range and it took out the entire loot sweep.
--
-- Falls back to the DEFAULT, never to zero: an unparseable retrieve_range of 0
-- would mean "never close enough to resurrect", which is the same permanent
-- ghost by a different route.
local function cfgNum(key)
    return tonumber(cfg(key)) or DEFAULTS[key]
end

-- Progress watchdog + last-resort straight-line (see the "run to it" branch of
-- update() below): if beyond retrieve_range and neither ghost-flight nor
-- Navigation:MoveTo close the distance-to-corpse by more than
-- PROGRESS_MIN_IMPROVEMENT within PROGRESS_STALL_TIMEOUT, the current strategy
-- is treated as a dead end and we drop to a direct line at the corpse instead
-- (a ghost can swim and passes most obstacles, so this covers cases neither
-- flight nor AANav can reach, e.g. an off-navmesh open-water corpse -- see the
-- 2026-07-16 livelock incident, zone 2537). STRAIGHT_LINE_STUCK_TIMEOUT bounds
-- a second, louder escalation if even the straight line makes no progress, so
-- an unattended bot surfaces "needs help" instead of spinning silently forever.
local PROGRESS_MIN_IMPROVEMENT    = 3     -- yd: distance-to-corpse must shrink by more than this to count as progress
local PROGRESS_STALL_TIMEOUT      = 15    -- s: no improvement for this long before escalating to the straight line
-- A ROUTE MAY GO AWAY FROM THE CORPSE (owner, 2026-10-14). See _travelToCorpse.
local ROUTE_MOVE_YD               = 3     -- yd the ghost must cover on a running route to count as moving
local ROUTE_DETOUR_MAX            = 90    -- s: longest a moving route may go without getting nearer
local STRAIGHT_LINE_REISSUE       = 1.0   -- s: re-issue cadence once straight-lining
local STRAIGHT_LINE_STUCK_TIMEOUT = 60    -- s: further no-progress while straight-lining before a second, louder notification
local STATUS_EVERY             = 30    -- s: cadence of the corpse-run progress line
local RETRIEVE_REISSUE            = 3.0   -- s: completion-latch cadence for RetrieveCorpse() -- see its call site below
-- Yards of air beneath us that still counts as standing on the floor. Small,
-- because the player position sits at the feet -- this is slop for a slope or
-- a step, not for hovering.
local GROUND_CLEARANCE_YD         = 2.5

-- Debounce after confirming "alive again": ForceTaint_Strong can occasionally
-- yield one unreadable/secret UnitIsDeadOrGhost tick right after a real
-- resurrect, which (defaulting fail-safe to "still dead" below) would otherwise
-- re-launch a full corpse run against a stale GetCorpsePosition() while
-- genuinely alive and standing still -- observed in the field as "Alive again"
-- immediately followed by "Flyable zone -- flying to corpse.". Ignore "dead"
-- reads for this long right after an alive transition.
local ALIVE_DEBOUNCE = 2  -- s

function Recovery:IsRecovering()
    return self._active
end

-- === WHAT IT IS DOING, FOR WHOEVER SHOWS IT ==============================
--
-- Owner, 2026-10-09: "can we change IDLE to RECOVER when we are recovering
-- too". IsRecovering is one bit for the whole of a death -- lying on the floor
-- waiting to release, the run back, the wait at the corpse, the resurrect --
-- and the Quest Sequence window showed all of it as DEAD.
--
-- Answers a phase and the words for it, or nil when not recovering:
--
--   "release"    dead; the spirit is not released yet, or the first decision
--                of this death has not been taken
--   "healer"     the guide asked for the Spirit Healer and that errand is on
--   "run"        a ghost on its way back to the corpse
--   "wait"       at the corpse, held off resurrecting (a hostile's ring, or
--                still in the air)
--   "resurrect"  the corpse has been asked for
--
-- READ-ONLY, and derived from the fields update() already keeps -- nothing in
-- the corpse run reads this or is changed by it.
function Recovery:Phase()
    if not self._active then return nil end
    if self._retrieveIssuedAt then return "resurrect", "resurrecting at the corpse" end
    if self._safeWaitStart or self._stand then
        return "wait", "at the corpse -- waiting for a safe moment to resurrect"
    end
    if self._spiritHealer and self._shSince then return "healer", "going to the Spirit Healer" end
    if self._wdBestDist or self._flyMode or self._straightLine then
        return "run", "running back to the corpse"
    end
    return "release", "releasing spirit"
end

-- === PVP GATE ============================================================
--
-- Never run PvE death recovery inside an arena OR a battleground: an arena
-- round auto-resurrects the player, and there is no legitimate "release to
-- graveyard" action mid-round at all -- releasing and running a corpse run
-- mid-round is the 2026-07-21 real arena log bug (RepopMe fired mid-match, then
-- a multi-second ghost corpse run played out while two live enemies stood on
-- the corpse).
--
-- PRIMARY: AA.ArenaState:IsInArena() when available. V2 has no ArenaState
-- module yet, so today this always falls through -- the guard stays because the
-- fallback alone is the weaker read and this is a "never do this" gate, which
-- must never rest on a single source of truth.
-- FALLBACK: a direct IsInInstance(), checking BOTH "arena" and "pvp". Its 2nd
-- return can be a SECRET STRING under ForceTaint_Strong (truthiness is safe,
-- == throws) -- hence the nested pcall.
local function _inPvpInstance()
    if AA.ArenaState and AA.ArenaState.IsInArena then
        local ok, inArena = pcall(function() return AA.ArenaState:IsInArena() end)
        if ok and inArena then return true end
    end
    local isPvpInstance = false
    pcall(function()
        local _, instType = IsInInstance()
        pcall(function() isPvpInstance = (instType == "arena") or (instType == "pvp") end)
    end)
    return isPvpInstance
end
-- For the other PvE systems that have no business running in arena or a BG.
AA.InPvpInstance = _inPvpInstance

-- === GHOST FLIGHT ========================================================
--
-- Ghosts fly wherever flying is allowed (no mount needed). IsFlyableArea is the
-- gate; unreadable defaults to NOT flyable (fall back to the ground run). The
-- flight itself is driven by the shared Flight controller in STATIC mode -- same
-- pathing, server-planned landing, terrain-following and path draw as normal
-- flight travel, it just propels with hold-Ascend instead of dragonriding casts.
function Recovery:_canGhostFly()
    return AA.SafeBool(false, IsFlyableArea)
        and AA.Flight and AA.Flight.StartFlight and true or false
end

function Recovery:_ghostFlyStop()
    if AA.Flight and AA.Flight.IsActive and AA.Flight:IsActive() then
        pcall(AA.Flight.Stop, AA.Flight)
    end
end

-- === HOSTILE SCAN ========================================================
--
-- Which live hostile mobs are near, to avoid resurrecting straight into an
-- aggro pack -- ghostThreats, below. It scans the `units` bucket (every nearby
-- unit) rather than `enemies`, because as a ghost UnitCanAttack is false and
-- the normal enemy classification is therefore empty.
--
-- reaction <= 3 counts as hostile here, NOT the engine's own combat definition of
-- <= 2. This is deliberate and matches V1: the question at a corpse is "will
-- anything here aggro me the moment I stand up", and unfriendly (3) will.
--
-- Every field read is pcall'd and laundered. `.reaction` and `.dead` are lazy
-- fields that compute on access, and under ForceTaint_Strong they can hand back
-- Secret Values that throw the moment they are compared. Unreadable is treated
-- as HOSTILE -- fail-safe here means wait, not resurrect.
--
-- (This was _liveHostilesNear(radius), a flat count inside safe_radius, until
-- 2026-10-06. The rules in this block are unchanged and ghostThreats applies
-- them; what changed is that each mob now carries its own radius. See below.)

-- === DO NOT STAND UP INSIDE AN AGGRO RING ================================
--
-- Owner, 2026-10-06, three deaths in the Longshore murloc camp ("identify ways
-- to keep the bot alive"). The third corpse run, from the log:
--
--   21:56:35 At corpse but unsafe (falling=true flying=false clearance=3.5 hostiles=3) -- waiting 0s.
--   21:56:36 At corpse but unsafe (falling=true flying=false clearance=5.7 hostiles=1) -- waiting 1s.
--   21:56:37 Corpse retrieved -- resurrecting.
--
-- WHAT WENT WRONG IS NOT THE TIMEOUT. The 60 s budget was untouched: the wait
-- ended because the test went quiet. It was one sample a second of "no live
-- hostile within safe_radius of wherever the ghost stopped", the first sample
-- that read zero was taken, and in a camp of wandering mobs the count went 3,
-- 1, 0 in two seconds. And while it waited it STOOD -- the very first lines of
-- _retrieveAtCorpse stop navigation on every tick -- so the only thing that
-- could change the answer was the mobs.
--
-- So, in _retrieveAtCorpse (AS OF 2026-10-06 -- the walk described in the
-- second point was replaced on 2026-10-09, see PICK WHERE TO STAND below; the
-- rest is now the rule for when the mobs cannot be placed on the map):
--
--   * THE TEST IS THE MOB'S OWN RING, not a flat radius. A hostile, living
--     unit blocks when its aggro radius (AA.Aggro.Radius -- 20 yd at
--     equal level, +/-1 per level; 45 when the level will not read) plus
--     RING_MARGIN_YD reaches the ghost. With no AA.Aggro the radius is
--     safe_radius, which is what the test was before.
--   * THE GHOST MOVES, to a point within reach of the corpse on the corpse's
--     level, with AA.Navigation:MoveTo. It prefers the side we CAME FROM (the
--     trail kept by update() while alive: that ground was walked through
--     moments before the death), and with no trail the side away from the
--     hostiles.
--   * A CLEAR READING HAS TO HOLD. Once anything has blocked, clear must read
--     for SAFE_SETTLE seconds running before the resurrect is taken.
--   * safe_wait_timeout (60 s) IS STILL THE VALVE, measured from the first
--     blocked tick: past it the ghost stands up anyway, with a Warn.
--
-- NOT AA.Aggro:Rings(). That list is built for the living: it requires
-- `hostile == true`, which is UnitCanAttack, which is false for a ghost (the
-- HOSTILE SCAN note above). The rings here come from the same reaction
-- test that function uses. (On classic_beta that list DID answer for a ghost
-- on 2026-10-09 -- navigation sent 19 rings on a corpse run -- but that is one
-- flavour, and an empty list that claims to be a reading is the worst answer
-- this file could be given.)
local RING_MARGIN_YD = 4    -- yd past the ring edge: mobs wander, and we stand up at half health
local RING_SCAN_YD   = 90   -- units farther than this cannot reach any candidate spot
local SAFE_SETTLE    = 2    -- s a clear reading must hold after a blocked one
local SPOT_ARRIVE_YD = 3
local LEVEL_TOL_YD   = 8    -- a spot whose ground is further than this from the corpse's z is another floor
local TRAIL_STEP     = 1    -- s between looks at where we are, while alive
local TRAIL_GAP_YD   = 6    -- a breadcrumb is dropped only this far from the last one
local TRAIL_KEEP     = 20   -- breadcrumbs: the last ~120 yd walked, however long it took
local TRAIL_MIN_YD   = 10   -- a trail that never left the corpse says nothing about direction

-- === PICK WHERE TO STAND, THEN ACCEPT (2026-10-09) =======================
--
-- Third death of a session, a level 18 warrior among Stormscale naga:
--
--   00:18:26 [Navigation] aggro ring ahead on the route (Stormscale Sorceress, 32 yd off) ...
--   00:18:27 [Actions] Corpse retrieved -- resurrecting.
--   00:18:27 [Recovery] Alive again -- recovery complete.
--   00:18:31 defend: Stormscale Sorceress at 5yd   (hp 49%)   ... 00:18:56 dead
--
-- NOT ONE RECOVERY LINE between the release and the resurrect, with Debug on
-- (the next death, three minutes later, wrote ten). The 2026-10-06 rule above
-- asked one question -- "is a ring, plus 4 yd, over the ghost RIGHT NOW" -- and
-- only did anything when the answer was yes. Here it was no: the ghost had just
-- come inside retrieve_range, 35 yd from the corpse and a few yards outside the
-- Sorceress's 22 yd ring, and the first tick took the resurrect right there. A
-- thin miss was treated exactly like an empty field, the rest of the reach was
-- never looked at, and the living character -- half health, walking on at
-- once -- was in her ring three seconds later.
--
-- So the question is now WHERE, and it is asked before every resurrect:
--
--   * CANDIDATES: where the ghost stands, the corpse, and STAND_BEARINGS points
--     on each of STAND_RADII round the corpse. A candidate needs a floor that
--     READS (AA.MapTravel.GroundZNear) within LEVEL_TOL_YD of the corpse's.
--   * THE BEST is the one with the most room past the nearest ring edge
--     (the mob's own Aggro.Radius, no margin added: the room IS the margin).
--     Room past STAND_ENOUGH_YD is not worth walking for, so above it the tie
--     goes to the side we came from, then to the shorter walk.
--   * THE GHOST WALKS THERE (opts.noAvoid: a ghost cannot be attacked, and ring
--     avoidance would fight a walk whose whole subject is the rings) and
--     accepts on arrival. Nothing else calls AA.Actions:RetrieveCorpse.
--   * NOWHERE OUTSIDE EVERY RING: the least bad spot, and a WAIT there for the
--     mobs to move, looked at again every STAND_REEVAL seconds, for at most
--     STAND_WAIT_MAX. A wait ends early only on STAND_PREFER_YD of room.
--   * EVERY STEP IS BOUNDED. A spot the route refuses is struck off and the
--     next tried, STAND_MAX_FAILS times; a walk that does not close for
--     STAND_WALK_STALL seconds is dropped; either way the ghost then judges
--     where it stands. STAND_HARD_CAP ends the whole stage regardless.
--   * A NIL IS A QUESTION. If the unit list will not read, or a hostile cannot
--     be put on the map, nothing is chosen: the 2026-10-06 rule (a ring over
--     us blocks, 60 s valve) runs instead, said once at Debug.
--
-- STAND_REACH_YD IS 34. The client lets a corpse be taken from about 39 yd by
-- repute; MD/classic_beta/client-api.md has no figure and nobody has measured
-- it here. 34 keeps 5 yd of that in hand and sits inside retrieve_range (35),
-- which is the 3D test that sends the ghost back to _travelToCorpse -- a spot
-- is refused if its 3D distance would trip it. And because the number is
-- repute: a resurrect that has not landed STAND_TAKE_TIMEOUT seconds after it
-- was asked for sends the ghost to the corpse itself (not while the client is
-- counting a reclaim delay down -- GetCorpseRecoveryDelay).
local STAND_REACH_YD     = 34
local STAND_RADII        = { 12, 24, 34 }
local STAND_BEARINGS     = 8
local STAND_PREFER_YD    = 8    -- room that ends a wait
local STAND_ENOUGH_YD    = 20   -- room past which more is not worth a walk
local STAND_SWITCH_YD    = 6    -- a new spot must beat the current one by this
local STAND_REEVAL       = 2    -- s between looks while walking or waiting
local STAND_WAIT_MAX     = 45   -- s as a ghost inside a ring, total
local STAND_WALK_STALL   = 10   -- s of a walk that is not closing
local STAND_MAX_FAILS    = 3    -- walks that ended short
local STAND_HARD_CAP     = 75   -- s for the whole stage: the wait plus the walks
local STAND_TAKE_TIMEOUT = 10   -- s for a resurrect asked for at the spot to land
local STAND_WALK_SLACK_YD = 15  -- yd past retrieve_range our own walk may stray (see update)

-- Every hostile, living unit near the ghost, as { x, y, r, ring, name, d }.
-- `ring` is the mob's own aggro radius; `r` is that plus RING_MARGIN_YD (or
-- safe_radius with no AA.Aggro) and is what the 2026-10-06 rule tests. x/y are
-- nil when the position will not read; d is the object manager's distance from
-- US. Unreadable reaction counts as hostile, as above.
--
-- NO GREY CUT, since aggro.lua dropped its own (2026-10-08, "remove that cap
-- and just use all levels"): a low mob has a SMALL ring, floor 5 yd, not none.
-- Aggro.GREY_CAP = true puts the old rule back here as it does there.
--
-- Second return: can these be PLACED? True only when the list read, AA.Aggro
-- can size a ring, and every hostile in range gave a position. The same
-- meaning as Aggro:Rings' second return, kept separately because that list
-- wants UnitCanAttack, which a ghost does not reliably have.
local function ghostThreats()
    local OM = AA.ObjectManager
    if not (OM and OM.Units) then return {}, false end
    local ok, list = pcall(function() return OM:Units() end)
    if not ok or type(list) ~= "table" then return {}, false end
    local Aggro = AA.Aggro
    local pl
    pcall(function() pl = tonumber(AA.UnwrapNum(UnitLevel("player"))) end)
    local flat = cfgNum("safe_radius")
    local placed = (Aggro and Aggro.Radius) and true or false
    local out = {}
    for i = 1, #list do
        local obj = list[i]
        if type(obj) == "table" then
            local dist
            pcall(function() dist = AA.UnwrapNum(obj.distance) end)
            if dist and dist <= RING_SCAN_YD then
                local hostileAlive, lvl = true, nil
                pcall(function()
                    if AA.Unwrap(obj.dead) == true then hostileAlive = false; return end
                    local reaction = AA.UnwrapNum(obj.reaction)
                    if reaction and reaction > 3 then hostileAlive = false; return end
                    lvl = AA.UnwrapNum(obj.level)
                end)
                if hostileAlive and Aggro and Aggro.GREY_CAP == true
                    and Aggro.IsGrey and Aggro.IsGrey(lvl, pl) then
                    hostileAlive = false
                end
                if hostileAlive then
                    local r, ring = flat, nil
                    if Aggro and Aggro.Radius then
                        ring = Aggro.Radius(lvl, pl)
                        r = ring + RING_MARGIN_YD
                    end
                    local x, y
                    pcall(function()
                        local ux, uy = obj.position()
                        x, y = AA.UnwrapNum(ux), AA.UnwrapNum(uy)
                    end)
                    if not (x and y) then x, y, placed = nil, nil, false end
                    local name
                    pcall(function()
                        local n = AA.Unwrap(obj.name)
                        if type(n) == "string" and n ~= "" then name = n end
                    end)
                    out[#out + 1] = { x = x, y = y, r = r, ring = ring, name = name, d = dist }
                end
            end
        end
    end
    return out, placed
end

-- Room at a point: yards past the nearest ring EDGE (negative inside one), and
-- whose ring that is. math.huge and nil with nobody about. Placed threats only.
local function roomAt(threats, x, y)
    local worst, who = math.huge, nil
    for i = 1, #threats do
        local t = threats[i]
        local c = ((x - t.x) ^ 2 + (y - t.y) ^ 2) ^ 0.5 - t.ring
        if c < worst then worst, who = c, t end
    end
    return worst, who
end

-- The floor at a candidate, or nil when it is no place to stand. With
-- AA.MapTravel a floor must READ: a point over a hole in the world answers nil
-- and is refused. Without it (an old build, a test) AA.Flight:TerrainBelow is
-- asked the way the 2026-10-06 code asked it, and with neither the corpse's
-- own height is used.
local function floorAt(x, y, cz)
    local MT = AA.MapTravel
    if MT and MT.GroundZNear then
        local ok, g = pcall(MT.GroundZNear, x, y, cz)
        g = ok and tonumber(g) or nil
        if not g or math.abs(g - cz) > LEVEL_TOL_YD then return nil end
        return g
    end
    if AA.Flight and AA.Flight.TerrainBelow then
        local ok, g = pcall(AA.Flight.TerrainBelow, AA.Flight, x, y, cz + 10)
        if ok and type(g) == "number" then
            if math.abs(g - cz) > LEVEL_TOL_YD then return nil end
            return g
        end
    end
    return cz
end

local function spotKey(x, y)
    return math.floor(x + 0.5) .. ":" .. math.floor(y + 0.5)
end

-- The best place round the corpse to stand up, or nil when none has a floor.
-- { x, y, z, room, score }. `bad` holds the spots a route already refused;
-- `maxD` is the 3D distance from the corpse a spot may not exceed.
--
-- The sort keys are QUANTISED and compared exactly: an epsilon comparison is
-- not a strict weak ordering, and table.sort throws "invalid order function"
-- on one of those.
local function pickStand(threats, cx, cy, cz, gx, gy, prefer, bad, reach, maxD)
    local cands = {}
    local function add(x, y, a, R)
        if bad[spotKey(x, y)] then return end
        local room = roomAt(threats, x, y)
        local score = math.min(room, STAND_ENOUGH_YD)
        local ang = 0
        if R <= 0 then
            ang = math.pi / 2
        elseif prefer then
            ang = math.abs(a - prefer) % (2 * math.pi)
            if ang > math.pi then ang = 2 * math.pi - ang end
        end
        cands[#cands + 1] = {
            x = x, y = y, R = R, room = room, score = score,
            q = math.floor(score * 2 + 0.5), angq = math.floor(ang * 1000 + 0.5),
            walk = math.floor(((x - gx) ^ 2 + (y - gy) ^ 2) ^ 0.5 * 10 + 0.5), i = #cands + 1,
        }
    end
    add(cx, cy, 0, 0)
    local last
    for ri = 1, #STAND_RADII do
        local R = math.min(STAND_RADII[ri], reach)
        if R > 0 and R ~= last then
            last = R
            for k = 0, STAND_BEARINGS - 1 do
                local a = k * 2 * math.pi / STAND_BEARINGS
                add(cx + R * math.cos(a), cy + R * math.sin(a), a, R)
            end
        end
    end
    table.sort(cands, function(p, q)
        if p.q ~= q.q then return p.q > q.q end
        if p.angq ~= q.angq then return p.angq < q.angq end
        if p.walk ~= q.walk then return p.walk < q.walk end
        return p.i < q.i
    end)
    -- The floor is read only for the ones that could win: it is a ray trace.
    for i = 1, #cands do
        local c = cands[i]
        local z = (c.R <= 0) and cz or floorAt(c.x, c.y, cz)
        if z and (c.R * c.R + (z - cz) ^ 2) <= maxD * maxD then
            c.z = z
            return c
        end
    end
    return nil
end

-- How many of those rings reach the point? A threat whose position will not
-- read is judged on its distance from us, and counts against EVERY other point
-- (unknown is not clear).
local function ringsOver(threats, x, y, isSelf)
    local n = 0
    for i = 1, #threats do
        local t = threats[i]
        if t.x then
            local dx, dy = x - t.x, y - t.y
            if dx * dx + dy * dy < t.r * t.r then n = n + 1 end
        elseif not isSelf or t.d <= t.r then
            n = n + 1
        end
    end
    return n
end

-- (pickSafeSpot stood here until 2026-10-09: AA.Aggro.ClearSpot with the
-- ghost's rings. ClearSpot answers the first spot NO ring covers and nil when
-- there is none; standing up needs the spot with the MOST room and, when none
-- is clear, the least bad one -- a different question, so pickStand above
-- answers it. The pull gate and a retreat still share ClearSpot.)

-- === RESET ===============================================================
--
-- One reset, called from every abort path. V1 open-coded this block four times
-- and the copies had already drifted (the PvP branch cleared a different subset
-- than the bot-stopped branch). A field missed here leaks into the NEXT death.
function Recovery:_reset(alsoHalt)
    self._active = false
    self._released = false
    self._failCount = 0
    self._safeWaitStart = nil
    self._clearSince = nil
    self._stand, self._standBlindLogged = nil, nil
    -- Release Descend the moment we stop waiting, by either route (judged safe,
    -- or the timeout valve). A held key must never outlive the reason for it.
    if self._descHeld then
        self._descHeld = nil
        local H = AA.Host
        if H and type(H.Unlock) == "function" and type(H.DescendStop) == "function" then
            pcall(H.Unlock, H.DescendStop)
        end
    end
    self._flyMode = false
    self._flyStuck = false
    self._wdBestDist = nil
    self._wdBestDistAt = nil
    self._wdMove = nil
    self._straightLine = false
    self._straightLineStopped = nil
    self._straightLineGoAt, self._straightLineGap = nil, nil
    self._straightLineAt = nil
    self._straightLineStuckNotified = false
    self._straightLineLastIssue = nil
    self._retrieveIssuedAt = nil
    self._spiritHealer, self._shSince, self._shLogged = nil, nil, nil
    self._runSince, self._ceilingFired, self._statusAt = nil, nil, nil
    self._graveyard, self._shForced, self._healerPos = nil, nil, nil
    self._legFails, self._legTrip, self._legFired = nil, nil, nil
    self:_ghostFlyStop()
    -- Only on the abort paths. The normal "alive again" completion must NOT
    -- halt movement: whatever the bot was doing before it died is free to
    -- resume the moment recovery lets go.
    if alsoHalt and AA.HaltMovement then
        pcall(AA.HaltMovement, "recovery reset")
    end
end

function Recovery:update(elapsed)
    if not cfg("corpse_run") then return end

    -- Arena/battleground: never engage (see _inPvpInstance above). While
    -- suppressed, log ONCE per death (dedup on _pvpSuppressLogged) purely for
    -- diagnosability -- this never changes behaviour, only whether a line is
    -- written.
    if _inPvpInstance() then
        if self._active then self:_reset(true) end
        local isDead = AA.SafeBool(false, UnitIsDeadOrGhost, "player")
        if isDead and not self._pvpSuppressLogged then
            self._pvpSuppressLogged = true
            AA.Log:Debug(LOG,
                "Arena/battleground detected, death recovery suppressed (round/match handles resurrection).")
        elseif not isDead then
            self._pvpSuppressLogged = false
        end
        return
    end

    -- Always-tick system: only act while the bot is actually running.
    if not AA.running then
        if self._active then self:_reset(true) end
        return
    end

    if not AA.SafeBool(true, UnitIsDeadOrGhost, "player") then
        if self._active then
            self:_reset(false)
            AA.Log:Info(LOG, "Alive again, recovery complete.")
            if AA.Navigation and AA.Navigation:IsNavigating() then
                pcall(AA.Navigation.Stop, AA.Navigation)
            end
            AA.Events:Fire("RECOVERY_COMPLETE")
            self._aliveSince = GetTime()
            -- Recovery.LastResurrectAt: whichever way we stood up (the corpse,
            -- the Spirit Healer, somebody's spell).
            self._lastResAt = self._aliveSince
            -- The trail describes the walk INTO that death; the next one starts
            -- from here.
            self._trail, self._trailAt = nil, nil
        end
        -- WHERE WE HAVE JUST BEEN. _standTick stands a ghost up on the side
        -- it came from, and the living use the same trail to back out of a
        -- camp (the pull gate's rest, a retreat -- see Recovery:Trail). A
        -- breadcrumb every TRAIL_GAP_YD of GROUND, not every few seconds: a
        -- two-minute fight on one spot would otherwise overwrite the whole
        -- way in with copies of where we are standing. Nothing is recorded
        -- while dead -- this branch is the living one.
        local t = GetTime()
        if not self._trailAt or (t - self._trailAt) >= TRAIL_STEP then
            self._trailAt = t
            local tx, ty, tz
            pcall(function()
                if AA.ObjectManager and AA.ObjectManager.GetPlayerPosition then
                    tx, ty, tz = AA.ObjectManager:GetPlayerPosition()
                end
            end)
            tx, ty, tz = AA.UnwrapNum(tx), AA.UnwrapNum(ty), AA.UnwrapNum(tz)
            if tx and ty and not (tx == 0 and ty == 0) then
                local trail = self._trail or {}
                local last = trail[#trail]
                local far = true
                if last then
                    local dx, dy = tx - last.x, ty - last.y
                    far = (dx * dx + dy * dy) >= TRAIL_GAP_YD * TRAIL_GAP_YD
                end
                if far then
                    trail[#trail + 1] = { x = tx, y = ty, z = tz }
                    if #trail > TRAIL_KEEP then table.remove(trail, 1) end
                    self._trail = trail
                end
            end
        end
        return
    end

    -- See ALIVE_DEBOUNCE above: a single flaky "still dead" read right after we
    -- just confirmed alive must not be trusted.
    if self._aliveSince and (GetTime() - self._aliveSince) < ALIVE_DEBOUNCE then
        return
    end

    if not self._active then
        self._active = true
        -- === RELEASE THE FEET ON THE DEATH EDGE, ONCE ====================
        --
        -- NOTHING ELSE DOES. Nav:IsNavigating() is just `_active == true`
        -- (navigation.lua:441) and only Nav:Stop or Nav:_finish clears it; no
        -- module in aa/ Stops on a death transition (grepped navigation.lua,
        -- steering.lua and aa/core/ for PLAYER_DEAD and UnitIsDeadOrGhost --
        -- comments only), and Steering keeps walking a ghost BY DESIGN
        -- (steering.lua:817-822). _reset's HaltMovement is on the abort paths
        -- only (alsoHalt), which a normal death never reaches.
        --
        -- So the leg that was running when we died kept driving the ghost, and
        -- the corpse route below was skipped for the whole time because
        -- `not IsNavigating()` is its only gate. The progress watchdog then saw
        -- no improvement and escalated to the last-resort straight line
        -- PROGRESS_STALL_TIMEOUT later: fifteen seconds of walking wherever the
        -- bot had been going, paid for with a DEGRADED corpse run.
        --
        -- Nav:Stop deliberately does not fire the callback it drops
        -- (navigation.lua:387-393), and for a death that is the correct
        -- reading: we chose to abandon that leg, it was not unreachable.
        --
        -- NOT AA.HaltMovement, which also Stops QuestEngine and QuestMover
        -- (aa/core/halt.lua) and would end hands-off questing for the session.
        -- Releasing a claim is all that is wanted here.
        if AA.Navigation and AA.Navigation.IsNavigating
           and AA.Navigation:IsNavigating() then
            pcall(AA.Navigation.Stop, AA.Navigation)
        end
        AA.Events:Fire("RECOVERY_START")
    end

    -- Don't fight resurrection timers (e.g. just after retrieving).
    -- ...BUT ONLY A TIMER THAT IS RUNNING (2026-11-20, Forever, live): ResurrectHasTimer()
    -- read true for 4+ minutes on a ghost standing on its corpse while
    -- GetCorpseRecoveryDelay() read 0 -- the ghost never asked for its body. A
    -- readable delay of 0 is no wait; an unreadable one keeps the old hold.
    if ResurrectHasTimer and ResurrectHasTimer() then
        local delay
        pcall(function() delay = AA.UnwrapNum(GetCorpseRecoveryDelay()) end)
        if not (type(delay) == "number" and delay <= 0) then return end
    end

    -- Decide once a second; the corpse run itself is driven by Navigation/Flight.
    self._decideAccum = self._decideAccum + (elapsed or 0)
    if self._decideAccum < 1.0 then return end
    self._decideAccum = 0

    -- A corpse position only exists once we have released, so it separates the
    -- "fresh corpse, must release" phase from "ghost, run to corpse".
    local cx, cy, cz
    if GetCorpsePosition then
        pcall(function() cx, cy, cz = GetCorpsePosition() end)
    end
    cx, cy, cz = AA.UnwrapNum(cx), AA.UnwrapNum(cy), AA.UnwrapNum(cz)
    local haveCorpse = cx and cy and cz and not (cx == 0 and cy == 0)

    if not haveCorpse then
        if not self._released then
            self._released = true
            AA.Log:Warn(LOG, "Died, releasing spirit.")
            local H = AA.Host
            if H and type(H.Unlock) == "function" and type(H.RepopMe) == "function" then pcall(H.Unlock, H.RepopMe) end
        end
        return
    end

    -- WHERE THE GRAVEYARD IS. A ghost appears at the graveyard it released at,
    -- and that is where the Spirit Healer stands, so the first ghost position of
    -- a death is a healer position the repo has no table for. Kept for the
    -- ceiling below (issue 22). Unreadable = not recorded, not a guess.
    if not self._graveyard then
        local gx, gy, gz
        if AA.ObjectManager and AA.ObjectManager.GetPlayerPosition then
            pcall(function() gx, gy, gz = AA.ObjectManager:GetPlayerPosition() end)
        end
        gx, gy, gz = AA.UnwrapNum(gx), AA.UnwrapNum(gy), AA.UnwrapNum(gz)
        if gx and gy and gz then self._graveyard = { x = gx, y = gy, z = gz } end
    end

    -- THE SPIRIT HEALER'S OWN POSITION (owner, issue 32/36: "we must capture the
    -- spirit healer's XYZ before running away so we can get back"). Taken from
    -- the first ticks as a ghost, while the healer is still in view, and kept for
    -- this death. The graveyard above is the fallback when it was never seen.
    if not self._healerPos then
        local hu = self:_findHealer()
        if hu then
            local hx, hy, hz
            pcall(function() hx, hy, hz = hu.position() end)
            hx, hy, hz = AA.UnwrapNum(hx), AA.UnwrapNum(hy), AA.UnwrapNum(hz)
            if hx and hy and hz then self._healerPos = { x = hx, y = hy, z = hz } end
        end
    end

    -- === A CORPSE RUN HAS A CEILING ====================================
    --
    -- Issue 22: a level 9 warlock died once in Duskwood and sat in 'phase=run'
    -- for ~31 minutes. Every inner watchdog (15 s straight line, 60 s hand-back,
    -- the moving-route detour allowance) RESTARTS its own clock, so none of them
    -- bounds the run. This one is wall clock from the first tick as a ghost with
    -- a corpse, and it sits BEFORE the position read on purpose: an unreadable
    -- position is a question, not a reason to stop counting.
    self._runSince = self._runSince or GetTime()
    if not self._ceilingFired and not self._spiritHealer
       and not (self._retrieveIssuedAt or self._safeWaitStart or self._stand) then
        local ceiling = cfgNum("corpse_run_max")
        if ceiling > 0 and (GetTime() - self._runSince) >= ceiling then
            self._ceilingFired = true
            self:_corpseRunCeiling(ceiling, cx, cy, cz)
        end
    end

    -- CORPSE LEGS THE NAV SERVER KEEPS FAILING (issues 32, 36). See
    -- _corpseLegFailed: the leg callback only records; the decision is here.
    if self._legTrip and not self._legFired and not self._spiritHealer
       and not (self._retrieveIssuedAt or self._safeWaitStart or self._stand) then
        self._legFired = true
        self:_corpseLegsGiveUp(self._legTrip, cx, cy, cz)
    end
    self._legTrip = nil

    -- The guide asked for the Spirit Healer instead -- see _spiritHealerTick.
    -- It answers false once it has given up, and the corpse run below takes
    -- over on this same tick.
    if self._spiritHealer and self:_spiritHealerTick() then return end

    -- Ghost with a known corpse: run to it, then retrieve.
    -- ALL THREE, AND ALL THREE NUMBERS. OM:GetPlayerPosition type-checks only x
    -- (object_manager.lua) and hands y and z back as it got them, and the next
    -- line is ARITHMETIC on all three -- a string or a Secret Value in y or z
    -- throws the whole tick rather than costing one decision. Guarded on the
    -- object manager itself for the same reason: this ticker is not gated on
    -- load order, and it is the only thing that ever resurrects the character.
    local px, py, pz
    if AA.ObjectManager and AA.ObjectManager.GetPlayerPosition then
        pcall(function() px, py, pz = AA.ObjectManager:GetPlayerPosition() end)
    end
    px, py, pz = AA.UnwrapNum(px), AA.UnwrapNum(py), AA.UnwrapNum(pz)
    if not (px and py and pz) then return end
    local d = ((px - cx) ^ 2 + (py - cy) ^ 2 + (pz - cz) ^ 2) ^ 0.5
    local range = cfgNum("retrieve_range")

    -- OUR OWN WALK TO THE CHOSEN SPOT MAY BOW OUT PAST THE RANGE. Every spot is
    -- inside it, but a route between two of them need not be. _travelToCorpse
    -- would read that through a progress clock that stopped when we arrived --
    -- "no progress for 15 s" -- and cancel the walk for a straight line at the
    -- corpse. STAND_WALK_SLACK_YD of slack while that walk runs, no more.
    local standWalk = self._stand and self._stand.spot and self._stand.spot.moving
    if d > range and not (standWalk and d <= range + STAND_WALK_SLACK_YD) then
        self:_travelToCorpse(d, cx, cy, cz)
    else
        self:_retrieveAtCorpse(cx, cy, cz, px, py, pz)
    end
end

-- === THE SPIRIT HEALER, WHEN THE GUIDE ASKS FOR IT =====================
--
-- Owner, 2026-10-01: "can we also make a 'die and spawn at spirit healer' --
-- this is used in rxp a lot". RXP's `.deathskip` is a travel shortcut: die,
-- release, and take the Spirit Healer's resurrection at the graveyard INSTEAD
-- of running back to the body. The quest engine calls RequestSpiritHealer when
-- the character dies on such a step; the request lasts for that one death and
-- _reset drops it.
--
-- WHAT IS PRESSED IS RXP'S OWN, transcribed from RXPGuides/functions.lua:
--   :2882  targets = { "Spirit Healer", "Alithea", "Anara", "Koiter" }
--   :2602  the gossip option of type "healer"; on a build whose options carry
--          no type, icon 132054 when it is the ONLY option
--   :2890  C_PlayerInteractionManager.ConfirmationInteraction(SpiritHealer),
--          then ClearInteraction; the old client's _G.AcceptXPLoss otherwise
--
-- RXP presses the same two things itself while its step is active, so on a
-- client where it runs these are belt and braces; they are harmless twice.
--
-- BOUNDED. A healer that cannot be found, reached or persuaded inside
-- SPIRIT_HEALER_TIMEOUT hands the ghost back to the ordinary corpse run -- a
-- shortcut that fails must never be the reason a character stays dead.
--
-- NOT MEASURED IN GAME as of writing: nothing here has been watched resurrect a
-- character. The fallback is what makes that safe to ship.
local SPIRIT_HEALER_NAMES   = { "Spirit Healer", "Alithea", "Anara", "Koiter" }
local SPIRIT_HEALER_TIMEOUT = 60    -- s as a ghost before the corpse run takes over
local SPIRIT_HEALER_FORCED_TIMEOUT = 240  -- ...when the corpse-run ceiling sent us
local SPIRIT_HEALER_REACH   = 3     -- yd: inside the interact window
local HEALER_GOSSIP_ICON    = 132054

function Recovery:RequestSpiritHealer()
    self._spiritHealer = true
end

-- The nearest Spirit Healer unit the object manager can see, or nil.
function Recovery:_findHealer()
    local OM = AA.ObjectManager
    if not (OM and OM.NearestByName) then return nil end
    for i = 1, #SPIRIT_HEALER_NAMES do
        local h
        pcall(function() h = OM:NearestByName("units", SPIRIT_HEALER_NAMES[i]) end)
        if h then return h end
    end
    return nil
end

local function pressHealerGossip()
    local G = C_GossipInfo
    if not (G and G.GetOptions) then return end
    local opts
    if not (pcall(function() opts = G.GetOptions() end) and type(opts) == "table") then return end
    for i = 1, #opts do
        local o = opts[i]
        local hit = false
        pcall(function()
            local ty = AA.Unwrap(o.type)
            if ty == "healer" then hit = true; return end
            if ty ~= nil then return end
            hit = (AA.UnwrapNum(o.icon) == HEALER_GOSSIP_ICON) and #opts == 1
        end)
        if hit then
            local id = o.gossipOptionID
            pcall(function()
                if id ~= nil and G.SelectOption then G.SelectOption(id)
                elseif G.SelectOptionByIndex then G.SelectOptionByIndex(i)
                elseif SelectGossipOption then SelectGossipOption(i) end
            end)
            return
        end
    end
    -- NO OPTION CARRIED THE HEALER TYPE OR ICON: take option 1. This only runs
    -- while standing at a Spirit Healer (_spiritHealerTick), whose gossip is the
    -- resurrection ("choose gossip 1, then accept" -- owner). Said once, with the
    -- options, so the first live run shows what the client really offers.
    if #opts >= 1 then
        if not Recovery._gossipSaid then
            Recovery._gossipSaid = true
            local o = opts[1]
            local ty, ic, nm
            pcall(function() ty, ic, nm = AA.Unwrap(o.type), AA.Unwrap(o.icon), AA.Unwrap(o.name) end)
            AA.Log:Info(LOG, "Spirit Healer gossip: %d option(s), no healer-typed one, taking "
                .. "option 1 (type=%s icon=%s name=%s).", #opts, tostring(ty), tostring(ic), tostring(nm))
        end
        local id
        pcall(function() id = opts[1].gossipOptionID end)
        pcall(function()
            if id ~= nil and G.SelectOption then G.SelectOption(id)
            elseif G.SelectOptionByIndex then G.SelectOptionByIndex(1)
            elseif SelectGossipOption then SelectGossipOption(1) end
        end)
    end
end

local function confirmSpiritHealer()
    -- Only with the popup up, where the client can tell us it is. Confirming an
    -- interaction that is not pending is at best nothing.
    --
    -- MEASURED 2026-11-07 (owner standing at the Elwynn healer): after option 1 the
    -- popup is StaticPopup1 with which = "XP_LOSS_NO_SICKNESS_NO_DURABILITY" -- NOT
    -- "XP_LOSS" -- and C_PlayerInteractionManager.ConfirmationInteraction(18) then
    -- ClearInteraction(18) resurrected the character. The client has four variants
    -- of this popup (with / without sickness and durability loss), so any visible
    -- popup whose name starts XP_LOSS counts.
    local visible = true
    if type(StaticPopup_Visible) == "function" then
        visible = false
        pcall(function()
            for i = 1, 4 do
                local f = AA.Host["StaticPopup" .. i]
                local w = f and f.IsShown and f:IsShown() and f.which
                if type(w) == "string" and w:find("^XP_LOSS") then visible = true; return end
            end
            visible = (StaticPopup_Visible("XP_LOSS") or StaticPopup_Visible("CONFIRM_XP_LOSS"))
                and true or false
        end)
    end
    if not visible then return end
    pcall(function()
        local PIM = C_PlayerInteractionManager
        local kind = Enum and Enum.PlayerInteractionType
            and Enum.PlayerInteractionType.SpiritHealer
        if PIM and PIM.ConfirmationInteraction and kind then
            PIM.ConfirmationInteraction(kind)
            if PIM.ClearInteraction then PIM.ClearInteraction(kind) end
        elseif AcceptXPLoss then
            AcceptXPLoss()
        end
    end)
end

-- The corpse run has used up recovery.corpse_run_max. Fires ONCE per death
-- (_ceilingFired, cleared by _reset). The healer errand is a fallback only when
-- a Spirit Healer is in the object manager's view: there is no table of healer
-- positions in aa/, so with none in sight there is nowhere to send the ghost
-- and holding it still for SPIRIT_HEALER_TIMEOUT would only make the run slower.
-- Either way the Warn is the point -- a stalled run was invisible.
function Recovery:_corpseRunCeiling(ceiling, cx, cy, cz)
    local OM = AA.ObjectManager
    local px, py, pz
    if OM and OM.GetPlayerPosition then
        pcall(function() px, py, pz = OM:GetPlayerPosition() end)
    end
    px, py, pz = AA.UnwrapNum(px), AA.UnwrapNum(py), AA.UnwrapNum(pz)
    local d = (px and py and pz)
        and ((px - cx) ^ 2 + (py - cy) ^ 2 + (pz - cz) ^ 2) ^ 0.5 or nil
    local swimming = "?"
    if type(IsSwimming) == "function" then
        pcall(function() swimming = tostring(IsSwimming() and true or false) end)
    end
    local navving = "?"
    if AA.Navigation and AA.Navigation.IsNavigating then
        pcall(function() navving = tostring(AA.Navigation:IsNavigating() and true or false) end)
    end
    local healer
    if OM and OM.NearestByName then
        for i = 1, #SPIRIT_HEALER_NAMES do
            pcall(function() healer = OM:NearestByName("units", SPIRIT_HEALER_NAMES[i]) end)
            if healer then break end
        end
    end
    AA.Log:Warn(LOG, "Corpse run still going after %ds: ghost (%s, %s, %s) corpse "
        .. "(%.0f, %.0f, %.0f) dist %s swimming=%s navigating=%s mode=%s -- %s.",
        ceiling, px and string.format("%.0f", px) or "?", py and string.format("%.0f", py) or "?",
        pz and string.format("%.0f", pz) or "?", cx, cy, cz,
        d and string.format("%.0f", d) or "?", swimming, navving,
        self._flyMode and "fly" or (self._straightLine and "straight" or "route"),
        healer and "taking the Spirit Healer instead"
            or ((self._healerPos or self._graveyard) and "walking back to the Spirit Healer"
                or "no Spirit Healer in sight and no graveyard position, the corpse run goes on"))
    if healer or self._healerPos or self._graveyard then
        self._spiritHealer = true
        self._shForced = true
        self._shSince = GetTime()
        -- The stalled corpse leg is still the navigator; the healer errand only
        -- walks when nothing is navigating, so let the leg go first.
        if AA.Navigation and AA.Navigation.Stop then
            pcall(AA.Navigation.Stop, AA.Navigation)
        end
    end
end

-- One decide-tick of the Spirit Healer errand. Returns true while it owns the
-- ghost, false once it has given up (and cleared the request).
function Recovery:_spiritHealerTick()
    local now = GetTime()
    self._shSince = self._shSince or now
    -- The ceiling's walk back to the graveyard can be a long way: give it longer.
    local limit = self._shForced and SPIRIT_HEALER_FORCED_TIMEOUT or SPIRIT_HEALER_TIMEOUT
    if (now - self._shSince) >= limit then
        AA.Log:Warn(LOG, "No Spirit Healer resurrection after %ds, running to "
            .. "the corpse instead.", limit)
        self._spiritHealer, self._shSince, self._shLogged = nil, nil, nil
        if AA.Navigation and AA.Navigation:IsNavigating() then
            pcall(AA.Navigation.Stop, AA.Navigation)
        end
        return false
    end

    local OM = AA.ObjectManager
    local healer
    if OM and OM.NearestByName then
        for i = 1, #SPIRIT_HEALER_NAMES do
            pcall(function() healer = OM:NearestByName("units", SPIRIT_HEALER_NAMES[i]) end)
            if healer then break end
        end
    end
    -- Not seen yet: the object manager can lag the release by a moment. Wait
    -- here rather than start a corpse run we would then have to abandon.
    if not healer then
        -- Sent here by the ceiling and the healer is out of sight: walk to where
        -- this death's ghost first appeared, the graveyard.
        local g = self._shForced and (self._healerPos or self._graveyard)
        if g and AA.Navigation and AA.Navigation.MoveTo
           and not (AA.Navigation.IsNavigating and AA.Navigation:IsNavigating()) then
            AA.Navigation:MoveTo(g.x, g.y, g.z, function() end, nil,
                { arriveWithin = SPIRIT_HEALER_REACH - 1, groundOnly = true })
        end
        return true
    end

    local hx, hy, hz
    pcall(function() hx, hy, hz = healer.position() end)
    hx, hy, hz = AA.UnwrapNum(hx), AA.UnwrapNum(hy), AA.UnwrapNum(hz)
    local px, py, pz
    if OM.GetPlayerPosition then
        pcall(function() px, py, pz = OM:GetPlayerPosition() end)
    end
    px, py, pz = AA.UnwrapNum(px), AA.UnwrapNum(py), AA.UnwrapNum(pz)
    if not (hx and hy and hz and px and py and pz) then return true end

    if not self._shLogged then
        self._shLogged = true
        AA.Log:Info(LOG, "The guide asked for a Spirit Healer resurrection, so "
            .. "going to the healer, not the corpse.")
    end

    local d = ((px - hx) ^ 2 + (py - hy) ^ 2 + (pz - hz) ^ 2) ^ 0.5
    if d > SPIRIT_HEALER_REACH then
        if AA.Navigation and not AA.Navigation:IsNavigating() then
            AA.Navigation:MoveTo(hx, hy, hz, function() end, nil,
                { arriveWithin = SPIRIT_HEALER_REACH - 1, groundOnly = true })
        end
        return true
    end

    local QI = AA.QuestInteraction
    if QI and QI.SoftInteract then
        pcall(function() QI:SoftInteract(healer) end)
    end
    pressHealerGossip()
    confirmSpiritHealer()
    return true
end

-- One corpse leg failed (Navigation's second callback argument says why:
-- "refused", "timeout", "nav loop", "path exhausted"...). Counted while the
-- ghost makes no net progress toward the corpse: a failure after getting more
-- than LEG_PROGRESS_YD nearer than at the previous one restarts the count, so a
-- long run that is slowly getting there is never cut short. Only records; the
-- decision is taken on the next decide tick (update). A nil distance is not
-- "no progress": it counts the failure but never claims the ghost is stuck.
local LEG_PROGRESS_YD = 40
function Recovery:_corpseLegFailed(why, cx, cy, cz)
    -- A move REFUSED BECAUSE THE BOT IS PAUSED is not a leg the nav server failed (live
    -- 2026-11-16: paused mid-flee, died, then "2 legs failed in a row (paused, paused)"
    -- sent a ghost 604 yd from its corpse to the Spirit Healer -- durability and
    -- resurrection sickness for nothing). Not counted; the run goes on when resumed.
    if why == "paused" then return end
    local px, py, pz
    pcall(function()
        local OM = AA.ObjectManager
        if OM and OM.GetPlayerPosition then px, py, pz = OM:GetPlayerPosition() end
    end)
    px, py, pz = AA.UnwrapNum(px), AA.UnwrapNum(py), AA.UnwrapNum(pz)
    local d = (px and py and pz)
        and ((px - cx) ^ 2 + (py - cy) ^ 2 + (pz - cz) ^ 2) ^ 0.5 or nil
    local lf = self._legFails
    if not lf or (d and lf.d and d < lf.d - LEG_PROGRESS_YD) then
        lf = { n = 0, reasons = {} }
        self._legFails = lf
    end
    if d and (not lf.d or d < lf.d) then lf.d = d end
    lf.n = lf.n + 1
    lf.reasons[#lf.reasons + 1] = tostring(why or "no reason given")
    local limit = cfgNum("corpse_leg_fails")
    if limit > 0 and lf.n >= limit then
        self._legTrip = { n = lf.n, reasons = lf.reasons, d = d }
    end
end

-- The nav server has failed corpse_leg_fails legs in a row: stop asking and take
-- the Spirit Healer now (resurrection sickness is the price; set the key to 0 to
-- refuse the trade). Same errand as the ceiling's, same fallbacks.
function Recovery:_corpseLegsGiveUp(trip, cx, cy, cz)
    local OM = AA.ObjectManager
    local healer
    if OM and OM.NearestByName then
        for i = 1, #SPIRIT_HEALER_NAMES do
            pcall(function() healer = OM:NearestByName("units", SPIRIT_HEALER_NAMES[i]) end)
            if healer then break end
        end
    end
    AA.Log:Warn(LOG, "Corpse run: %d legs failed in a row (%s), dist to corpse %s -- %s.",
        trip.n, table.concat(trip.reasons, ", "),
        trip.d and string.format("%.0f", trip.d) or "?",
        healer and "taking the Spirit Healer instead"
            or ((self._healerPos or self._graveyard) and "walking back to the Spirit Healer"
                or "no Spirit Healer in sight and no graveyard position, the corpse run goes on"))
    if healer or self._healerPos or self._graveyard then
        self._spiritHealer = true
        self._shForced = true
        self._shSince = GetTime()
        if AA.Navigation and AA.Navigation.Stop then
            pcall(AA.Navigation.Stop, AA.Navigation)
        end
    end
end

-- === TRAVEL ==============================================================

function Recovery:_travelToCorpse(d, cx, cy, cz)
    -- A stalled run must be visible: one progress line per STATUS_EVERY, which
    -- states no failure (the stall escalations below have their own Warns).
    if GetTime() - (self._statusAt or 0) >= STATUS_EVERY then
        self._statusAt = GetTime()
        local navving = "?"
        if AA.Navigation and AA.Navigation.IsNavigating then
            pcall(function() navving = tostring(AA.Navigation:IsNavigating() and true or false) end)
        end
        AA.Log:Info(LOG, "Corpse run: %.0f yd to go, mode=%s navigating=%s.", d,
            self._flyMode and "fly" or (self._straightLine and "straight" or "route"), navving)
    end
    -- Progress watchdog: a tick that gets meaningfully closer to the corpse
    -- resets the clock; stalling doesn't reset anything -- it is what feeds both
    -- escalation levels below.
    if not self._wdBestDist or d < self._wdBestDist - PROGRESS_MIN_IMPROVEMENT then
        self._wdBestDist = d
        self._wdBestDistAt = GetTime()
    end
    local stalledFor = self._wdBestDistAt and (GetTime() - self._wdBestDistAt) or 0

    -- === A ROUTE THAT GOES ROUND IS NOT A STUCK ROUTE ======================
    --
    -- Owner, 2026-10-14: "its giving me a path... asking for next batch then
    -- going back to first batch ??? ... stuck running into walls". The corpse
    -- lay up a slope at (977,-4682) the route reaches by going round: AANav's
    -- 749 yd route from the graveyard walked west and south of it, so for a
    -- stretch every step took the ghost FURTHER from the corpse. Measured on
    -- the owner's run, three times in a row:
    --
    --   12:43:14 following 24 waypoints ... 7 batches, all served
    --   12:44:06 No progress toward corpse for 15s -- dropping to a direct line
    --   (ClickToMove at the corpse, into the slope, back the way it came)
    --   12:44:22 following 25 waypoints   -- a new route from back there
    --   12:44:37 No progress toward corpse for 15s ...
    --
    -- The straight-line distance is the wrong measure while a route is
    -- running. So: while Navigation is running a route and the ghost is
    -- covering ground (ROUTE_MOVE_YD in PROGRESS_STALL_TIMEOUT), the route is
    -- making progress -- for up to ROUTE_DETOUR_MAX without getting nearer,
    -- the bound that keeps a route walking in circles from holding the ghost.
    -- Not in straight-line mode: there the corpse distance is the only measure.
    if not self._straightLine then
        -- THE CORPSE ROUTE only: a route to somewhere else (the walk out of a
        -- ring to a safe spot) is not the corpse run's progress.
        local navving = false
        pcall(function()
            local N = AA.Navigation
            if not (N and N:IsNavigating() and N.GetDestination) then return end
            local dst = N:GetDestination()
            if type(dst) == "table" and type(dst.x) == "number" and type(dst.y) == "number" then
                navving = ((dst.x - cx) ^ 2 + (dst.y - cy) ^ 2) <= 25
            end
        end)
        local px, py
        if navving then
            pcall(function()
                local OM = AA.ObjectManager
                if OM and OM.GetPlayerPosition then
                    local x, y = OM:GetPlayerPosition()
                    px, py = AA.UnwrapNum(x), AA.UnwrapNum(y)
                end
            end)
        end
        if navving and px and py then
            local a = self._wdMove
            if not a or ((px - a.x) ^ 2 + (py - a.y) ^ 2) >= ROUTE_MOVE_YD * ROUTE_MOVE_YD then
                self._wdMove = { x = px, y = py, at = GetTime() }
                a = self._wdMove
            end
            local movingFor = GetTime() - a.at
            if stalledFor < ROUTE_DETOUR_MAX and movingFor < stalledFor then
                stalledFor = movingFor
            end
        else
            self._wdMove = nil
        end
    end

    -- NO DIRECT LINE ON A STALL ALONE (owner, 2026-11-20: "we shouldn't use direct lines, that's
    -- how we get stuck on shit"). A stall with nothing navigating is usually a route that was
    -- CANCELLED (the anti-AFK kill switch and a Travel stop both do it: "Travel: stopped",
    -- "navigating=false", then 15 s later "dropping to a direct line"), not a route that cannot be
    -- walked. The direct line is for a corpse the router has repeatedly said it cannot reach: it
    -- needs failed route legs behind it. A bare stall asks for the route again instead; the
    -- MoveTo at the bottom of this function does that once nothing is navigating.
    if (not self._straightLine) and stalledFor >= PROGRESS_STALL_TIMEOUT and (self._failCount or 0) < 3 then
        AA.Log:Warn(LOG, "No progress toward the corpse for %.0fs, asking for the route again (%d failed legs).",
            PROGRESS_STALL_TIMEOUT, self._failCount or 0)
        if AA.Navigation and AA.Navigation.Stop and AA.Navigation:IsNavigating() then
            pcall(AA.Navigation.Stop, AA.Navigation)
        end
        self._wdBestDist = d
        self._wdBestDistAt = GetTime()
        self._wdMove = nil
        stalledFor = 0
    end

    if self._straightLine or stalledFor >= PROGRESS_STALL_TIMEOUT then
        if not self._straightLine then
            self._straightLine = true
            self._straightLineAt = GetTime()
            AA.Log:Warn(LOG,
                "No progress toward corpse for %.0fs (flight/ground pathing stuck), dropping to a direct line (last resort).",
                PROGRESS_STALL_TIMEOUT)
        end

        -- Drop whatever normal pathing was doing (flight refused, AANav
        -- off-navmesh, or a MoveTo silently making no progress are all dead ends
        -- here) and drive straight at the corpse instead. A ghost can swim and
        -- passes most obstacles, and open water is exactly the case the navmesh
        -- cannot cover. Re-issued on a throttle, not every decide tick.
        if self._flyMode then self._flyMode = false; self:_ghostFlyStop() end

        -- STOP NAVIGATION ONCE, ON ENTRY -- NOT ON EVERY TICK.
        --
        -- This used to run unconditionally each pass, which made straight-line
        -- mode a trap rather than a fallback: nothing could ever move the
        -- character again, because anything that started navigating was
        -- cancelled within a tick. MEASURED, owner watching, 2026-08-06 -- a
        -- ground route issued straight at the corpse from outside Recovery:
        --
        --   [Steering] following 7 waypoints
        --   ... 8 seconds later: moved 0.0 yd, steering=false, navActive=false
        --
        -- AANav had a perfectly good 7-point route to a corpse 103 YARDS away.
        -- Recovery cancelled it, every tick, while re-issuing a ClickToMove
        -- that was moving the ghost nowhere at all.
        if not self._straightLineStopped then
            self._straightLineStopped = true
            if AA.Navigation and AA.Navigation:IsNavigating() then
                pcall(AA.Navigation.Stop, AA.Navigation)
            end
        end
        -- NOT A METRONOME (2026-11-17): the first click waits a random 1-2 s after the
        -- mode starts (a ghost run that stalls is often a door or a body that clears
        -- by itself), and the re-issue gap is drawn per click. Both bounded, and
        -- the stall watchdog below keeps running, so this still ends.
        if not self._straightLineGoAt then
            self._straightLineGoAt = GetTime() + 1.0 + math.random()
        end
        local slGap = self._straightLineGap or STRAIGHT_LINE_REISSUE
        if GetTime() >= self._straightLineGoAt
           and GetTime() - (self._straightLineLastIssue or 0) >= slGap then
            self._straightLineGap = STRAIGHT_LINE_REISSUE * (0.8 + math.random() * 0.8)
            -- Via AA.ClickToMove rather than the bare native: it stops Steering
            -- before handing over, so the two do not fight for the character.
            -- No bare-native fallback: a gated call goes through AA.ClickToMove (Unlock) or not at all.
            if AA.ClickToMove and AA.ClickToMove.To then
                pcall(function() AA.ClickToMove:To(cx, cy, cz) end)
            end
            self._straightLineLastIssue = GetTime()
        end

        -- THE STRAIGHT LINE GETS ITS OWN TURN. Its stall is counted from when
        -- it began as if it had begun at PROGRESS_STALL_TIMEOUT -- the timing
        -- it always had -- so a straight line entered after a long route
        -- detour (stalledFor already past STRAIGHT_LINE_STUCK_TIMEOUT) is not
        -- handed back in the same tick it started.
        local slFor = GetTime() - (self._straightLineAt or GetTime()) + PROGRESS_STALL_TIMEOUT
        if slFor < stalledFor then stalledFor = slFor end

        -- Bounded second escalation: even the straight line is not closing the
        -- gap -- surface it loudly, but KEEP RETRYING. A corpse run must never
        -- silently give up.
        -- GO BACK TO PATHING RATHER THAN STRAIGHT-LINING FOREVER.
        --
        -- The straight line is a fallback for the case pathing cannot express
        -- (open water, off-navmesh). When it ALSO fails to close the gap, the
        -- honest conclusion is not "the corpse is unreachable" -- it is "this
        -- particular method is not working", and the other one deserves
        -- another turn. It was latched permanently before, so a run that
        -- entered straight-line mode and stalled stayed there until the
        -- character was resurrected by hand.
        if stalledFor >= STRAIGHT_LINE_STUCK_TIMEOUT then
            AA.Log:Warn(LOG,
                "Straight line made no progress for %.0fs, handing back to pathing.",
                STRAIGHT_LINE_STUCK_TIMEOUT)
            self._straightLine = false
            self._straightLineStopped = nil
            self._straightLineGoAt, self._straightLineGap = nil, nil
            self._straightLineLastIssue = nil
            self._straightLineStuckNotified = nil
            self._wdBestDist = nil
            self._wdBestDistAt = GetTime()
            self._wdMove = nil
            return
        end

        if not self._straightLineStuckNotified and stalledFor >= STRAIGHT_LINE_STUCK_TIMEOUT then
            self._straightLineStuckNotified = true
            AA.Log:Warn(LOG,
                "Straight-line corpse run still not progressing after %.0fs. The corpse may be unreachable.",
                STRAIGHT_LINE_STUCK_TIMEOUT)
        end
        return
    end

    -- Flyable zone + not wedged: FLY to the corpse via the shared Flight
    -- controller (static/ghost mode) -- full pathing, server-planned landing,
    -- terrain-following and path draw. Otherwise ground-run.
    if self:_canGhostFly() and not self._flyStuck then
        if not self._flyMode then
            self._flyMode = true
            if AA.Navigation and AA.Navigation:IsNavigating() then
                pcall(AA.Navigation.Stop, AA.Navigation)
            end
            -- opts.ghost=true (distinct from opts.static, which Druid Travel
            -- Form also uses): tells flight.lua this is a corpse run, not a
            -- mounted travel leg -- gates the lower, terrain-appropriate cruise
            -- altitude AND the dedicated ghost stuck-watchdog. A ghost cannot
            -- die, so that watchdog is deliberately aggressive and never lets
            -- this leg sit stuck for more than a few seconds.
            pcall(function() AA.Flight:StartFlight(cx, cy, cz, { static = true, ghost = true }) end)
            AA.Log:Info(LOG, "Flyable zone, flying to corpse (static flight).")
        elseif AA.Flight and AA.Flight.IsActive and not AA.Flight:IsActive() then
            -- Flight ended (landed / gave up) but we are still beyond retrieve
            -- range: it could not reach the grave -- fall back to the ground path.
            self._flyMode = false
            self._flyStuck = true
            AA.Log:Info(LOG, "Flight ended short of corpse, taking the ground path.")
        end
        return
    end

    if self._flyMode then self._flyMode = false; self:_ghostFlyStop() end
    if AA.Navigation and not AA.Navigation:IsNavigating() then
        AA.Navigation:MoveTo(cx, cy, cz, function(success, why)
            if success then
                self._failCount = 0
                self._legFails = nil
            else
                self:_corpseLegFailed(why, cx, cy, cz)
                -- Keep retrying (a corpse run must not give up), but escalate
                -- once so an unreachable corpse surfaces instead of looping
                -- silently.
                self._failCount = (self._failCount or 0) + 1
                if self._failCount == 5 then
                    AA.Log:Warn(LOG, "Corpse appears unreachable, still retrying.")
                end
            end
        end)
    end
end

-- === RESURRECT ===========================================================

-- The side to lean toward: the way we came (the trail's oldest point that is
-- clear of the corpse); failing that, away from the centre of the hostiles.
local function standPrefer(trail, threats, cx, cy)
    if trail then
        for i = 1, #trail do
            local dx, dy = trail[i].x - cx, trail[i].y - cy
            if dx * dx + dy * dy >= TRAIL_MIN_YD * TRAIL_MIN_YD then
                return math.atan2(dy, dx)
            end
        end
    end
    local sx, sy, n = 0, 0, 0
    for i = 1, #threats do
        local t = threats[i]
        if t.x then sx, sy, n = sx + t.x, sy + t.y, n + 1 end
    end
    if n > 0 then
        local dx, dy = cx - sx / n, cy - sy / n
        if dx * dx + dy * dy >= 1 then return math.atan2(dy, dx) end
    end
    return nil
end

-- One decide-tick of choosing where to stand up. TRUE means "ask for the
-- corpse now" -- it is the only thing between a ghost in range and
-- AA.Actions:RetrieveCorpse. See PICK WHERE TO STAND, above ghostThreats.
--
-- `threats` are all PLACED (the caller checked ghostThreats' second return).
-- State is self._stand, dropped by _reset:
--   since      when the stage began (STAND_HARD_CAP runs from it)
--   spot       where we mean to stand: { x, y, z, moving, unreachable, bestD,
--              bestAt }, or { isSelf = true } for "right here"
--   waitFrom   when we first had nowhere outside every ring
--   fails/bad  walks that ended short, and the spots a route refused
--   here       walking is over: judge where we stand
--   go         decided -- nothing below runs again for this death
-- UNDER LEVEL 10 A PACK ON THE CORPSE SENDS THE GHOST TO THE SPIRIT HEALER (2026-11-22). Measured:
-- Droid in Fel Rock resurrected on the same three sprites at 06:07, 06:17, 06:19 and 06:38 (the Dark
-- Sprite came back at 54%) and died each time. Below 10 the healer costs nothing. Only when the
-- level reads definitely under 10 and a healer is known; an unreadable level or no healer keeps the
-- old "stand up anyway". True when the errand was switched on.
function Recovery:_healerOverPack(waited, who)
    if self._spiritHealer or not (self._healerPos or self._graveyard) then return false end
    local lvl
    pcall(function() lvl = AA.UnwrapNum(UnitLevel("player")) end)
    if type(lvl) ~= "number" or lvl >= 10 then return false end
    AA.Log:Warn(LOG, "Waited %.0fs at the corpse with %s still on it -- level %d, taking the Spirit "
        .. "Healer instead of standing up in it.", waited or 0, tostring(who or "a hostile"), lvl)
    self._safeWaitStart, self._clearSince, self._stand = nil, nil, nil
    self._spiritHealer = true
    self._shForced = true
    self._shSince = GetTime()
    return true
end

function Recovery:_standTick(threats, cx, cy, cz, gx, gy, gz)
    local now = GetTime()
    local Nav = AA.Navigation
    local st = self._stand
    if not st then
        st = { since = now, fails = 0, bad = {}, prefer = standPrefer(self._trail, threats, cx, cy) }
        if not (Nav and Nav.MoveTo) then st.here = true end
        self._stand = st
    end

    if st.go then
        -- ASKED, AND STILL A GHOST? The 34 yd reach rests on a figure nobody
        -- measured. Standing at a spot the client will not resurrect from is a
        -- permanent ghost, so after STAND_TAKE_TIMEOUT go to the corpse itself.
        if not st.homing and Nav and Nav.MoveTo then
            local delay
            pcall(function() delay = tonumber(AA.UnwrapNum(GetCorpseRecoveryDelay())) end)
            if delay and delay > 0 then
                st.goAt = now       -- the client is making us wait; nothing has failed
            elseif (now - st.goAt) >= STAND_TAKE_TIMEOUT then
                st.homing = true
                AA.Log:Warn(LOG, "The resurrect has not landed %ds after asking from here, "
                    .. "walking to the corpse itself.", STAND_TAKE_TIMEOUT)
                local rec = { x = cx, y = cy, z = cz, moving = true }
                st.spot = rec
                Nav:MoveTo(cx, cy, cz, function() rec.moving = false end, nil, { noAvoid = true })
            end
        end
        local s = st.spot
        if s and s.moving and Nav and Nav.IsNavigating and not Nav:IsNavigating() then
            s.moving = false
        end
        return true
    end

    local hereRoom, hereWho = roomAt(threats, gx, gy)

    local function stopWalk()
        local s = st.spot
        if s and s.moving then
            s.moving = false
            if Nav and Nav.IsNavigating and Nav:IsNavigating() then pcall(Nav.Stop, Nav) end
        end
    end
    local function at(s)
        local dx, dy = gx - s.x, gy - s.y
        return (dx * dx + dy * dy) <= SPOT_ARRIVE_YD * SPOT_ARRIVE_YD
    end
    -- ONE Info line per resurrection: where, and how much room.
    local function accept()
        if hereWho and hereRoom < 0
           and self:_healerOverPack(st.waitFrom and (now - st.waitFrom) or 0, hereWho.name) then
            stopWalk()
            return false
        end
        stopWalk()
        st.go, st.goAt = true, now
        local fromCorpse = ((gx - cx) ^ 2 + (gy - cy) ^ 2) ^ 0.5
        local tail = st.note and (" (" .. st.note .. ")") or ""
        if not hereWho then
            AA.Log:Info(LOG, "resurrecting at a spot %.0f yd from the corpse, no hostile mob in sight%s",
                fromCorpse, tail)
        elseif hereRoom >= 0 then
            AA.Log:Info(LOG, "resurrecting at a spot %.0f yd from the corpse, %.0f yd clear of the nearest mob (%s)%s",
                fromCorpse, hereRoom, hereWho.name or "a hostile", tail)
        else
            AA.Log:Info(LOG, "no clear spot within reach: waited %.0fs, resurrecting %.0f yd from %s%s",
                st.waitFrom and (now - st.waitFrom) or 0, hereRoom + hereWho.ring,
                hereWho.name or "a hostile", tail)
        end
        return true
    end
    -- Good enough to stand up on? Outside every ring -- and once we have had to
    -- WAIT, with STAND_PREFER_YD of room: a mob that has only just stepped off
    -- us is the 3, 1, 0 of 2026-10-06 again.
    local function roomEnough()
        return hereRoom >= ((st.waitFrom and STAND_PREFER_YD) or 0)
    end

    -- How the walk is going.
    local s = st.spot
    if s and s.moving and Nav and Nav.IsNavigating and not Nav:IsNavigating() then
        -- Nav:Stop drops a callback without firing it (navigation.lua). A leg
        -- nobody is walking is not "moving", whatever our flag says.
        s.moving = false
    end
    if s and not s.isSelf and not at(s) then
        if s.unreachable then
            st.bad[spotKey(s.x, s.y)] = true
            st.fails = st.fails + 1
            s = nil
        elseif not s.moving then
            st.fails = st.fails + 1     -- ended short, or stopped by someone else
            s = nil
        else
            local d = ((gx - s.x) ^ 2 + (gy - s.y) ^ 2) ^ 0.5
            if not s.bestD or d < s.bestD - 1 then s.bestD, s.bestAt = d, now end
            if (now - s.bestAt) >= STAND_WALK_STALL then
                stopWalk()
                st.here, st.note = true, "could not reach the chosen spot"
                s = nil
            end
        end
        if not s and not st.here and st.fails >= STAND_MAX_FAILS then
            st.here, st.note = true, "could not reach the chosen spot"
        end
        st.spot = s
        -- A walk that is over is a reason to look now, not in two seconds.
        if not s then st.evalAt = nil end
    end
    if not st.spot or st.here then
        st.spot = { x = gx, y = gy, z = gz, isSelf = true, moving = false }
    end
    s = st.spot

    -- There, and it will do.
    if not s.isSelf and at(s) and roomEnough() then return accept() end
    -- Out of time, by either clock: where we stand is where we stand up.
    --
    -- ...BUT NOT IN A RING WITH NO WAIT BEHIND US (Fargodeep Mine, 2026-11-05).
    -- STAND_HARD_CAP runs from the first look and the WALKS are spent out of it:
    -- two stalled walks (STAND_WALK_STALL each) plus the route to the corpse
    -- used all 75 s, the cap fired with waitFrom never set, and the ghost
    -- stood up "waited 0s, 9 yd from Kobold Miner" -- three Miners, dead in 8 s,
    -- twice. Over the cap and still inside a ring, the walking stops and the
    -- ordinary bounded wait (STAND_WAIT_MAX, from now) runs where we stand, so a
    -- stand-up in a ring has always had its full wait. Outside every ring the
    -- cap still takes it at once.
    local overCap = (now - st.since) >= STAND_HARD_CAP
    if (st.waitFrom and (now - st.waitFrom) >= STAND_WAIT_MAX) or (overCap and hereRoom >= 0) then
        return accept()
    end
    if overCap and not st.here then
        stopWalk()
        st.here, st.evalAt = true, nil
        st.spot = { x = gx, y = gy, z = gz, isSelf = true, moving = false }
        s = st.spot
        if not st.capSaid then
            st.capSaid = true
            AA.Log:Info(LOG, "the walks used the whole %ds and %.0f yd of ring is still over us (%s): "
                .. "waiting up to %ds for it to move before standing up.",
                STAND_HARD_CAP, -hereRoom, hereWho and hereWho.name or "a hostile", STAND_WAIT_MAX)
        end
    end

    -- Look (again): is there somewhere better than where we are headed?
    if not st.here and (not st.evalAt or (now - st.evalAt) >= STAND_REEVAL) then
        st.evalAt = now
        local curRoom = s.isSelf and hereRoom or roomAt(threats, s.x, s.y)
        local cur = math.min(curRoom, STAND_ENOUGH_YD)
        local best
        if cur < STAND_ENOUGH_YD then
            local range = cfgNum("retrieve_range")
            best = pickStand(threats, cx, cy, cz, gx, gy, st.prefer, st.bad,
                math.min(STAND_REACH_YD, range - 1), range - 0.5)
        end
        -- Inside a ring, any real gain is worth the walk; outside one, only a
        -- gain of STAND_SWITCH_YD is -- or two near-equal spots trade places
        -- every look and the ghost paces between them.
        if best and best.score > cur + ((curRoom < 0) and 2 or STAND_SWITCH_YD) then
            stopWalk()
            local rec = { x = best.x, y = best.y, z = best.z, moving = true, bestAt = now }
            st.spot = rec
            s = rec
            curRoom = best.room
            AA.Log:Debug(LOG, "%.0f yd of room where we stand, walking %.0f yd to a spot with %.0f before resurrecting.",
                hereRoom, ((gx - rec.x) ^ 2 + (gy - rec.y) ^ 2) ^ 0.5, best.room)
            Nav:MoveTo(rec.x, rec.y, rec.z, function(success)
                -- Arrived or not, the leg is over; the next tick judges it.
                rec.moving = false
                if success == false then rec.unreachable = true end
            end, nil, { noAvoid = true, groundOnly = true })
        end
        -- Headed for (or standing on) a spot inside a ring: the wait is on, and
        -- the walk to it is spent out of the same 45 s.
        if curRoom < 0 then st.waitFrom = st.waitFrom or now end
    end

    if s.isSelf or at(s) then
        if roomEnough() then return accept() end
        st.waitFrom = st.waitFrom or now
        AA.Log:Debug(LOG, "At the least bad spot with %.0f yd of room from %s, waiting for it to move (%.0fs of %ds).",
            hereRoom, hereWho and hereWho.name or "a hostile", now - st.waitFrom, STAND_WAIT_MAX)
    end
    return false
end

function Recovery:_retrieveAtCorpse(cx, cy, cz, gx, gy, gz)
    if self._flyMode then self._flyMode = false; self:_ghostFlyStop() end
    -- NOT WHILE OUR OWN WALK TO THE CHOSEN SPOT IS RUNNING. This stop runs every
    -- tick, which is right for the corpse route that brought us here and would
    -- cancel _standTick's route a second after it was issued.
    local ourWalk = self._stand and self._stand.spot and self._stand.spot.moving
    if not ourWalk and AA.Navigation and AA.Navigation:IsNavigating() then
        pcall(AA.Navigation.Stop, AA.Navigation)
    end

    -- Don't resurrect into danger: wait until we have actually LANDED (not
    -- falling AND not still flying -- the ghost flight controller stopped a
    -- moment ago on this same tick, and IsFlying can read true for a tick or two
    -- of residual state right after that cutoff) and no live hostile is within
    -- aggro range, or we would just die again. A timeout valve resurrects anyway
    -- so we never stay a ghost forever.
    local falling = false
    local flying = false
    pcall(function() falling = IsFalling and IsFalling() end)
    pcall(function() flying = IsFlying and IsFlying() end)

    -- === ARE WE ACTUALLY ON THE FLOOR? ===================================
    --
    -- Owner, 2026-08-06: "when we die, and go back to grave.. can we make sure
    -- we are on the floor before accepting res? otherwise we fall and hurt
    -- ourselves."
    --
    -- IsFalling and IsFlying do not answer that question. A ghost hovering a
    -- few yards over the terrain reads FALSE for both -- it is neither falling
    -- nor flying, it is simply not standing on anything -- and accepting the
    -- corpse there drops the living character the rest of the way, which is
    -- the fall the owner is describing.
    --
    -- So measure it: trace down and compare. A direct reading of "how far is
    -- the floor" beats two flags that only describe motion.
    --
    -- Trusted as the PRIMARY signal when it reads, and deliberately not
    -- combined with the flags as an AND -- if the trace says we are standing
    -- on terrain, we are, whatever a stale IsFlying tick claims. When it does
    -- not read we fall back to the flags exactly as before, rather than
    -- blocking: refusing to resurrect because a probe failed would trade a
    -- fall for a permanent ghost.
    local clearance
    if AA.Flight and AA.Flight.TerrainBelow then
        local px, py, pz
        pcall(function()
            if AA.ObjectManager and AA.ObjectManager.GetPlayerPosition then
                px, py, pz = AA.ObjectManager:GetPlayerPosition()
            end
        end)
        if px and pz then
            local ground = AA.Flight:TerrainBelow(px, py, pz + 5)
            if type(ground) == "number" then clearance = pz - ground end
        end
    end

    local airborne
    if type(clearance) == "number" then
        airborne = clearance > GROUND_CLEARANCE_YD
    else
        airborne = falling or flying
    end
    -- A ghost walking to its spot steps off a kerb and reads "falling" for a
    -- tick. That is not a reason to stop choosing, or to hold Descend.
    if ourWalk then airborne = false end

    -- SWIMMING IS NOT AIRBORNE (issue 57). A corpse in a lake: the trace above
    -- lands on the LAKEBED, so a ghost afloat on the surface reads yards of
    -- "clearance" and sat out the whole safe-wait standing in water. Water holds
    -- a swimmer up; accepting the corpse there drops nobody. Only a definite
    -- TRUE counts, and not when the flags say flying -- an unreadable swim state
    -- (A NIL IS A QUESTION) leaves today's answer. Classic only.
    local swimming
    pcall(function()
        if AA.Water and AA.Water.Swimming then swimming = AA.Water.Swimming()
        elseif type(IsSwimming) == "function" then swimming = IsSwimming() end
    end)
    if swimming ~= true and swimming ~= false then swimming = nil end
    local retail = false
    pcall(function() retail = AA.Flavour and AA.Flavour:IsRetail() and true or false end)
    if swimming == true and not retail and not flying then airborne = false end

    -- WHERE ARE THE MOBS? When every one of them can be put on the map,
    -- _standTick chooses where to stand (PICK WHERE TO STAND, above
    -- ghostThreats) and `nearby` stays 0: the hostiles are its business.
    --
    -- When they cannot -- the list will not read, there is no AA.Aggro to size
    -- a ring, or one hostile gave no position -- A NIL IS A QUESTION and no spot
    -- is chosen on a guess. Then the 2026-10-06 rule below runs as it always
    -- did: a ring over the ghost blocks (a hostile without a position is judged
    -- on its own distance from us), and safe_wait_timeout is the valve.
    local threats, placed = ghostThreats()
    local choose = placed and type(gx) == "number" and type(gy) == "number"
    local nearby = 0
    if not choose then
        if not self._standBlindLogged then
            self._standBlindLogged = true
            AA.Log:Debug(LOG, "cannot place the mobs round the corpse on the map, so "
                .. "no spot is chosen; resurrecting on the ring-over-us rule.")
        end
        if type(gx) == "number" and type(gy) == "number" then
            nearby = ringsOver(threats, gx, gy, true)
        else
            for i = 1, #threats do
                if threats[i].d <= threats[i].r then nearby = nearby + 1 end
            end
        end
    end
    local forced = false
    local blocked = airborne or nearby > 0
    local timeout = cfgNum("safe_wait_timeout")
    if not blocked and self._safeWaitStart then
        -- ONE CLEAR SAMPLE IS NOT SAFE. Measured: hostiles 3, 1, 0 on three
        -- consecutive ticks, and the zero was taken. Once anything has blocked,
        -- clear has to hold for SAFE_SETTLE seconds running. The 60 s valve is
        -- not weakened by it: that fires on a BLOCKED tick and keeps counting
        -- from the first one, and a reading that flickers is blocked again
        -- within the second.
        local now = GetTime()
        self._clearSince = self._clearSince or now
        if (now - self._clearSince) < SAFE_SETTLE then
            AA.Log:Debug(LOG, "At corpse and clear, holding %.0fs to be sure.", SAFE_SETTLE)
            return
        end
    end
    if blocked then
        self._clearSince = nil
        self._safeWaitStart = self._safeWaitStart or GetTime()
        local waited = GetTime() - self._safeWaitStart
        -- (The walk out from under a ring was issued here until 2026-10-09. It
        -- is _standTick's now, below, and runs whether or not a ring is over
        -- us. On this path the mobs could not be placed, so there is nowhere
        -- to walk TO.)
        -- DESCEND WHILE WAITING, DO NOT JUST WAIT.
        --
        -- The clearance check added in 2.132.0 does its job -- it correctly
        -- refused to resurrect while airborne -- but refusing is only half of
        -- it. MEASURED on the very first corpse run after it shipped:
        --
        --   19:09:51 At corpse but unsafe (flying=true clearance=34.6) -- waiting 55s
        --   19:09:57 Waited 61s at corpse, still unsafe -- resurrecting anyway
        --
        -- Sixty seconds of hovering 34 yards up, then the timeout valve fired
        -- and it resurrected there anyway -- which is exactly the fall the
        -- check exists to prevent, arrived at a minute later. Nothing was ever
        -- going to bring the ghost down, because nothing was trying.
        --
        -- So bring it down: stop any ghost flight still running (the flight
        -- controller can re-engage after the one call at the top of this
        -- function) and hold Descend. Cheap, idempotent, and released the
        -- moment we are judged safe.
        if airborne then
            self:_ghostFlyStop()
            -- SitStandOrDescendStart, NOT DescendStart. PROBED, because the
            -- naming here is not symmetric and guessing it wrong is silent:
            --
            --   DescendStart            nil
            --   DescendStop             function
            --   AscendStart             nil
            --   AscendStop              function
            --   SitStandOrDescendStart  function
            --
            -- Unlock(nil) throws inside the pcall and does nothing at all, so
            -- a wrong name here would have looked exactly like a ghost that
            -- simply refused to come down.
            local H = AA.Host
            if not self._descHeld and H and type(H.Unlock) == "function" and type(H.SitStandOrDescendStart) == "function" then
                self._descHeld = true
                pcall(H.Unlock, H.SitStandOrDescendStart)
            end
        end

        if waited < timeout then
            AA.Log:Debug(LOG, "At corpse but unsafe (falling=%s flying=%s swimming=%s clearance=%s hostiles=%d), waiting %.0fs.",
                tostring(falling), tostring(flying), tostring(swimming),
                type(clearance) == "number" and ("%.1f"):format(clearance) or "?",
                nearby, waited)
            return
        end
        -- UNDER LEVEL 10 THE VALVE TAKES THE SPIRIT HEALER (2026-11-22). Measured: Droid in Fel
        -- Rock resurrected on the same three sprites at 06:07, 06:17 and 06:19 (the Dark Sprite came
        -- back at 54%) and died each time. Below 10 the healer costs nothing, so a pack still on the
        -- corpse sends the ghost there. Only when the level reads definitely under 10 and a healer
        -- is known; an unreadable level or no healer keeps the old valve.
        if not airborne and nearby > 0 and self:_healerOverPack(waited, nearby .. " hostile(s)") then
            return
        end
        AA.Log:Warn(LOG, "Waited %.0fs at corpse, still unsafe. Resurrecting anyway.", waited)
        forced = true
    end
    self._safeWaitStart, self._clearSince = nil, nil

    -- === THE GATE ========================================================
    --
    -- On the ground, in range, and the mobs are on the map: nothing asks for
    -- the corpse until _standTick has chosen a spot and the ghost is on it (or
    -- one of its bounds has run out). Not after the valve above has fired --
    -- that ghost has already waited its minute.
    if choose and not forced and not self:_standTick(threats, cx, cy, cz, gx, gy, gz or cz) then
        return
    end

    -- Completion latch: this branch re-runs every 1s for as long as
    -- UnitIsDeadOrGhost still reads true, which can be one or more extra ticks
    -- after a successful RetrieveCorpse() while the resurrect sickness/timer
    -- state has not posted yet. Without a latch that re-issued the retrieve (and
    -- re-logged it) every single tick until the alive transition landed --
    -- 2026-07-21 real arena log: 4+ repeats for one death. RETRIEVE_REISSUE
    -- bounds the retry cadence instead of gating on success/failure, because
    -- RetrieveCorpse has no reliable success signal of its own here.
    local now = GetTime()
    if not self._retrieveIssuedAt or (now - self._retrieveIssuedAt) >= RETRIEVE_REISSUE then
        self._retrieveIssuedAt = now
        if AA.Actions then AA.Actions:RetrieveCorpse() end
    end
end

-- === TICK ================================================================
--
-- V1 drove this from a central OnUpdate over AA.systems, with Recovery in the
-- ALWAYS_TICK set. V2 HAS NO SUCH CENTRAL LOOP -- AA.systems exists as a table
-- but nothing iterates it (see the note above the flight ticker in
-- aa/core/bootstrap.lua:312), so porting `table.insert(AA.systems, Recovery)`
-- across on its own would have registered a system that never ticked and a
-- death recovery that never ran. Every V2 system owns its ticker; this is ours.
--
-- Always-on, not gated on AA.running: update() does its own `AA.running` check
-- and needs to tick regardless so that stopping the bot mid-corpse-run still
-- reaches the reset path.
-- The ground walked over on the way here, oldest first: { { x, y, z }, ... },
-- a point every ~6 yd, about 120 yd of it. nil before anything is recorded.
-- A COPY of the list (the points are shared, and nobody writes to them).
function Recovery:Trail()
    local trail = self._trail
    if not trail then return nil end
    local out = {}
    for i = 1, #trail do out[i] = trail[i] end
    return out
end

-- When we last stood up from a death (GetTime seconds), or nil if we have not
-- this session. READ-ONLY, and takes no self: Recovery.LastResurrectAt() and
-- Recovery:LastResurrectAt() answer the same. For the quest engine, which
-- does not use it yet.
function Recovery.LastResurrectAt()
    return Recovery._lastResAt
end

AA.Recovery = Recovery

-- === THE MAIN WINDOW'S STATUS WORD ======================================
--
-- Owner, 2026-10-09: "can we change IDLE to RECOVER when we are recovering
-- too". aa/systems/state.lua (AA.State, the main window's status bar) is a
-- separate label from the quest engine's. Its one death provider answers
-- DEAD "corpse run" at priority 100 for the whole of a recovery, and nothing
-- at all for a character lying dead with recovery not running.
--
-- state.lua ships in the LOADER (tools/pack_engine.py LOADER_SET), which an
-- engine ship does not deliver, so it is not edited: these two are registered
-- from here -- the file's own convention -- one step ABOVE its DEAD, and they
-- split it the way the quest engine's label is split (QuestEngine:Tick):
--
--   RECOVER  Recovery has the character and is past the release: the run
--            back, the wait at the corpse, the resurrect, the Spirit Healer
--            -- or alive again with recovery not yet let go.
--   DEAD     lying dead: not released yet, or recovery is not running.
--
-- READ-ONLY, from Phase(). A NIL IS A QUESTION: the dead/ghost read claims
-- DEAD only on a definite true, and RECOVER's "alive again" only on a
-- definite false; anything unreadable falls through to state.lua's own DEAD.
if AA.State and AA.State.Register then
    AA.State:Register("RECOVER", 101, function()
        local phase, doing = Recovery:Phase()
        if phase == nil then return nil end
        if phase ~= "release" then return doing or true end
        if AA.SafeBool(true, UnitIsDeadOrGhost, "player") == false then
            return "alive again, standing up"
        end
        return nil
    end)
    AA.State:Register("DEAD", 101, function()
        if AA.SafeBool(false, UnitIsDeadOrGhost, "player") ~= true then return nil end
        local phase, doing = Recovery:Phase()
        if phase == nil then return "recovery is not running" end
        if phase == "release" then return doing or true end
        return nil
    end)
end

if AA.systems then table.insert(AA.systems, Recovery) end

local _recoveryTicker = CreateFrame("Frame")
_recoveryTicker:SetScript("OnUpdate", function(_, elapsed)
    if not (AA and AA.Recovery) then return end
    local ok, err = pcall(Recovery.update, Recovery, elapsed)
    if not ok then
        local L = AA.Log
        if L then pcall(L.Error, L, LOG, "tick error: %s", tostring(err)) end
    end
end)

return Recovery
