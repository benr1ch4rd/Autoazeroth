-- aa/systems/transport.lua
-- AA.Transport -- boarding and leaving zeppelins, boats and the Deeprun Tram.
--
-- Owner, 2026-10-14, step 35 of 10-12 Durotar ("Go up the Zeppelin Tower /
-- Take the Zeppelin to Tirisfal Glades"): the bot walked to the tower's foot,
-- passed the step (the `.zone` half was never read), ran out of guide and went
-- off "searching the area" 600 yd away. "we also now need to work on code for
-- zeppelin / boat boarding and departing".
--
-- === WHAT WAS MEASURED (owner's client, classic_beta 1.60.1, 2026-10-14) ===
--
--   * A zeppelin is an ordinary game object in the object manager, type
--     MOTransport, with a LIVE position: "Zeppelin - Orgrimmar to Undercity"
--     id 164871, "Zeppelin - Grom'Gol-Orgrimar" id 175080.
--   * Away from the tower it is NOT in the list at all (out of range), and it
--     comes into it ~660 yd out.
--   * It slows over its last ~10 yd and stops dead: 164871 docked at
--     (1318.11, -4658.05, 71.86) -- the owner's reading and the recorder's agree.
--   * Its position is its ORIGIN, 18 yd above the deck: the owner stood on the
--     platform at (1329.81, -4649.39, 54.35) and on the deck at
--     (1315.29, -4653.65, 54.07) -- the deck is level with the platform, and
--     was walked onto about 4 s after the zeppelin stopped.
--   * The nav server's mesh has the platform (ground, z ~53.8 beside the dock)
--     and not the deck.
--
-- === THE ROUTES (2026-10-15, classic world routes) =========================
--
-- Every boat and zeppelin comes from AA.ClassicTransports (GENERATED from the
-- client's TaxiPathNode rows: aa/data/classic_beta/transports.lua, keyed by
-- TaxiPath id). That file loads AFTER this one and only on classic_beta, so
-- the routes are (re)built lazily the first time they are asked for after it
-- appears. What was MEASURED by hand (wait / deck / exit) lives in
-- T.OVERRIDES and is merged onto the data's ends by map + dock -- never by
-- order. With no data file at all, the overrides alone are the routes.
--
-- A spot nobody has measured is derived, and each derivation is logged ONCE
-- at Info with the route and the coordinates so it can be measured and curated:
--   wait  the nearest walkable point within 15 yd of the dock (Nav:SnapNear),
--         asked from deck level (a zeppelin's origin is 18 yd above its deck)
--   deck  walk toward the transport's origin (MIDDLE_YD); the spot we stood on
--         when aboard is logged with its offset from the origin
--   exit  the nearest walkable point to where we stand on arrival
--
-- FINDING THE TRANSPORT (T._findTransport): a route whose GO entry is known
-- (`id`) is found by that entry. The generated data has no entry for most
-- routes (the entry -> path link is server-side, facts C3), so for those the
-- transport is the game object, nearest the dock, that is an MOTransport by
-- GameObjectType, or is named like one (zeppelin/boat/ship/ferry/turtle), or
-- has been SEEN TO MOVE more than MOVED_YD across the ground. Once it docks it
-- is bound by key (guid/pointer) for the rest of the ride. NOT LIVE-CHECKED.
--
-- === THE EPISODE ==========================================================
--
--   approach  walk (the engine's own nav walk) to the dock's WAIT spot
--   wait      stand there; the transport is DOCKED when it is within DOCK_YD of
--             its dock and has moved under STILL_YD for STILL_SECS
--   board     walk straight onto the deck (the deck spot when known, else
--             toward the transport's middle); missed -> wait again
--   ride      stand still until the map is the destination and the transport
--             has stopped again AT THE FAR DOCK (so same-map routes work)
--   exit      walk straight to the nearest walkable point (the platform), or
--             the dock's measured exit spot
--
-- NEVER RUNS OFF. Anything this cannot do ends the episode as FAILED with a
-- sentence, and the quest engine pauses the bot on it rather than passing the
-- step and wandering. While board / ride / exit (T:OnBoard) nothing else may
-- move the character or replace the episode, and the owner's pause freezes
-- every phase clock (T:Freeze) -- see those functions.
--
-- The natives are reached through T._* so tools/test_transport.lua drives the
-- real decisions offline.
local Host, AA = ...

local T = { name = "Transport" }
local LOG = "Transport"

T.cfg = {
    WAIT_YD       = 2.5,    -- at the wait spot (the drift-back slack is this + 2)
    -- ARRIVED at a navmesh-walk spot (wait / platform / pit way out / portal):
    -- this close (2D) on the same floor (ARRIVE_DZ) -- or NAV_ARRIVE_YD when the
    -- world route's walk last ended there (T:NoteWalkArrived). Live run 6,
    -- 2026-10-22: 2.7 yd from A's platform spot, a 2.5 yd radius asked AANav
    -- for a 2.7 yd route four times ("we are already there"), and the world
    -- route aborted. Never ask Nav for a walk we are already at the end of.
    ARRIVE_YD     = 3.5,
    ARRIVE_DZ     = 2,
    NAV_ARRIVE_YD = 5,
    DOCK_YD       = 2.0,    -- transport this near its dock
    STILL_YD      = 0.3,    -- ...and moved less than this
    STILL_SECS    = 3.0,    -- ...for this long: docked
    BOARD_SECS    = 15,     -- to get on once docked
    DECK_YD       = 1.5,    -- at a known deck spot
    MIDDLE_YD     = 5.0,    -- toward the middle when the deck spot is unknown
    WAIT_MAX_SECS = 900,    -- 15 min for one to come (two round trips)
    RIDE_MAX_SECS = 900,
    EXIT_SECS     = 25,
    EXIT_YD       = 1.5,
    -- Stepping off and the transport has moved this far from where it stood when we began: it is
    -- leaving with us aboard -- stand still and ride on.
    EXIT_MOVED_YD = 1.0,
    FELL_YD       = 8,      -- this far below the deck: we are not on it
    SNAP_YD       = 15,     -- a derived wait spot is at most this far from the dock
    SNAP_SECS     = 20,     -- no answer from the nav server in this long: none
    MATCH_YD      = 10,     -- an override end belongs to the data end whose dock is this near
    FIND_YD       = 700,    -- an unlisted transport is looked for this far from its dock
    MOVED_YD      = 3,      -- ...and counts as one once seen to move this far (2D)
    -- The deck is this far below the origin (CBAPI-41: 18 yd on 164871).
    -- A boat's is not measured: its dock is asked from the origin itself.
    DECK_DROP     = { zeppelin = 18 },
    -- Where to step onto the deck, in the transport's own frame (x, y yd from its origin; turned
    -- by its live rotation). ObjectRawPosition with the mover on: (-5.39, 0.26) and (-4.79, 0.27)
    -- aboard the Orgrimmar <-> Undercity zeppelin (NilName 2026-11-30, Daemonic 2026-12-01), and
    -- (-4.71, 0.40) where the owner stood to board the Grom'gol <-> Orgrimmar one at Orgrimmar
    -- (2026-12-01). (0.30, 0.88) also read on there, but that is the deck's edge.
    DECK_LOCAL    = { zeppelin = { -4.75, 0.33 } },
    -- With the mover readable, board THROUGH the deck spot: aim this far past it, along the way
    -- we are walking on, and stop the moment the mover reads on. Owner, 2026-12-01: "it needs
    -- to walk ON and further in" -- the spot itself left the character on the platform's edge
    -- at Orgrimmar's Grom'gol side, 1 yd short, and the zeppelin left.
    BOARD_THROUGH_YD = 2.5,
    -- Through the gangway, in the transport's own frame: square in front of the gap, in the gap
    -- (DECK_LOCAL), then on the deck inside the rail. Owner, 2026-12-01: "its not going into that
    -- gap on ANY zeppelin" / "it walks into a wall/ropes" -- a straight line from the wait spot
    -- met the rail, the mover read on against the hull's lip, and the bot rode (and fell) outside
    -- the rail. Aboard = the mover on AND at the last point. Riding, the deck read on at local
    -- (-3.3, -5.45), (-5.18, -1.0), (-6.47, -2.0): the deck runs to -y.
    -- In front of the gap is 4 yd out: at 2 yd, Undercity's Grom'gol side, the mover still read on.
    -- The last point is mid-deck, not just inside: at -3.0 the bot stopped at -1.8 (DECK_YD), 2 yd
    -- from the stairwell gap, and Orgrimmar -> Undercity dropped it 30 s after the map changed
    -- (2026-12-01; the next ride the server re-placed it at -3.9 instead).
    -- The airship (Skywatcher <-> Zephras): its platform is local +y (y >= 10 at Skywatcher, by a
    -- floor trace with it docked), the deck z 2.0 symmetric about y = 0, solid at (6..8, +-4), a
    -- raised block at (6..10, +-2). Boarded at the rail (y 7..9) it was dropped after the map
    -- changed, from y 12.3 (2026-12-01); the last point is on the deck, clear of the rail.
    DECK_PATH     = { zeppelin = { { -4.75, 4.0 }, { -4.75, 0.33 }, { -4.75, -4.5 } },
                      -- The gangway at x ~0: on at Dalaran at (0.7, -8.1), off at Zephras Isle by
                      -- (-0.7, 9.3) -> (-1.1, 13.0); at x 5.5 Dalaran's lamp post stopped the walk.
                      airship  = { { 0.5, 12.0 }, { 0.5, 8.5 }, { 6.0, 4.0 } } },
    -- An airship docks either way round: Dalaran's platform is its -y side (boarded at local
    -- (0.7, -8.1)), Zephras Isle's +y. Taken on +y at Dalaran the walk off went over the far rail
    -- (2026-12-01). Mirrored to the side the end's platform spot lies on.
    DECK_PATH_MIRROR = { airship = true },
    -- A boat's way across its deck, in its own frame: along x = BOAT_LANE_X to y = +-BOAT_EDGE_Y on
    -- the pier's side, then off. The pier is on the other side at each end of the Ratchet <-> Booty
    -- Bay boat (boarded at local y +11.6 at Booty Bay, -8.8 at Ratchet), and a straight line across
    -- met the mast: stuck at local (-0.58, -3.23) and the boat sailed (2026-12-01). The lane was
    -- clear: off at Booty Bay in 3 s.
    BOAT_LANE_X   = -4,
    BOAT_EDGE_Y   = 9,
    -- A lane point is passed within this: over Steering's ARRIVE_FINAL (1.5), where a one-point
    -- walk stops.
    LANE_STEP_YD  = 2.0,
    -- Begun aboard: the transport under us is this route's when within this of its departure dock.
    ABOARD_DOCK_YD = 15,
    MOVER_SAME_YD = 3,
    MOVER_STILL_YD = 0.3,   -- per tick: more than this and the transport under us is moving
    -- Aboard with no measured deck: within MIDDLE_YD of the origin AND at deck
    -- level (origin z - DECK_DROP, this close; DECK_Z_YD_OTHER for a boat) ...
    DECK_Z_YD     = { zeppelin = 3 },
    DECK_Z_YD_OTHER = 4,
    -- ... OR carried by it: over WITH_SECS, it moved MIN_YD+ and we moved with it
    -- (our displacement within WITH_YD of its).
    WITH_SECS     = 1.0,
    WITH_MIN_YD   = 0.5,
    WITH_YD       = 1.0,
    OFF_YD        = 15,     -- riding, this far from the origin (2D): not on it
    IGNORE_YD     = 50,     -- a reading this far from us is not the one we are on
    -- Riding: read within IGNORE_YD this recently, or not on board. NOT 10:
    -- the owner's 302 ride (tools/fixtures/zeppelin_org_uc.lua) has the
    -- zeppelin unreadable for 15.4 s across the continent change (140976 ->
    -- 140991.6) and an 18.5 s hole at 140939.5 -> 140958.
    EVIDENCE_SECS = 30,
    FELL_TICKS    = 2,      -- off on this many ticks running before we believe it
    MAX_MISSES    = 3,      -- missed boardings / falls before the episode fails
    -- A boat's wait spot and way off: the nearest ground within LAND_YD of the dock that is a
    -- PIER, z >= dock z + LAND_ABOVE (the dock is the water line), searched on a ring and asked
    -- at pier height (dock z + LAND_ASK_DZ). Booty Bay, 2026-12-01: with z >= dock z - 2 the
    -- sea's surface beside the dock (0.23) won, and the wait spot was in the water. The measured
    -- piers in the data stand 4.6 - 6.1 yd above their docks.
    LAND_YD       = 25,
    LAND_ABOVE    = 2.5,
    LAND_ASK_DZ   = 5,
    LAND_RING     = { 8, 16, 24 },   -- Booty Bay's pier is 15.5 yd from the boat's origin
    -- Per-kind overrides of the numbers above (T.cfg.KIND[kind][key], read through kc).
    -- THE DEEPRUN TRAM (live capture 2026-10-22, aa/data/classic_beta/transports.lua
    -- ["deeprun"].trains; the episode is T:_tramTick): two trains, each docked when its
    -- MIDDLE car is within DOCK_YD (2D) of that train's own dock at the end and still for
    -- STILL_SECS. A car stands ~11.2 s (dwell): boarding starts only while BOARD_MARGIN s of
    -- it are left after an arrival we SAW (a car already standing when we came has unknown
    -- time left -- a car that pulls out under a half-step is a fall into the track pit), and
    -- must be done in BOARD_SECS. The other train is switched to when it can be boarded
    -- SWITCH_SECS sooner and we can walk to its platform in time (RUN_YDS, WALK_DETOUR).
    -- Off the far end: once the middle car has STOPPED at the far dock (tramHalted: still to
    -- HALT_YD over HALT_READS readings -- not creeping in; the dwell is ~11 s), turn to face the step-off spot (FACE_DEG,
    -- at most FACE_SECS) and step STRAIGHT onto it (`alight`, ~11 yd from the track -- live
    -- 2026-10-22 a step toward the owner's spot 7 yd from B's track went off the platform's lip:
    -- Steering runs forward while still turning inside its 60 deg cone, so an unfaced step
    -- arcs), then walk to the exit portal's walk-in spot (LEAVE_YD, LEAVE_SECS). In the PIT
    -- (z under the platform floor by PIT_DROP_YD, within STATION_YD of an end -- the car runs
    -- far deeper mid-tunnel), see tramPit: walk out by the navmesh, never end the journey.
    KIND = {
        -- Skywatcher Plateau <-> Zephras Isle, 2026-12-01: the airship stops 2.07 yd from the
        -- dock the client's tables give for Zephras Isle, never "docked" at 2.0, and sailed on.
        airship = { DOCK_YD = 4 },
        tram = { DOCK_YD = 6, STILL_SECS = 1.0, BOARD_SECS = 8, BOARD_MARGIN = 4,
                 WAIT_MAX_SECS = 330, RIDE_MAX_SECS = 180, SWITCH_SECS = 10, SWITCH_CONFIRM_SECS = 4,
                 RUN_YDS = 7, WALK_DETOUR = 1.5, LEAVE_YD = 2.5, LEAVE_SECS = 90, READ_SECS = 3,
                 ARRIVE_STILL_SECS = 0.4, FACE_DEG = 10, FACE_SECS = 1.5,
                 PIT_DROP_YD = 4, STATION_YD = 80, PIT_SECS = 90,
                 FACING_BIAS = true, ABOARD_X = 2.5, ABOARD_X_CARRIED = 4.5, CAR_HALF_YD = 10, ABOARD_DZ = { 8, 13.5 },
                 LINE_YD = 1.0, STEP_STALL_SECS = 1.5, TUNNEL_END_YD = 60,
                 HALT_READS = 3, HALT_SPAN_SECS = 0.6, HALT_YD = 0.05, HALT_DOCK_YD = 0.5,
                 HALT_LONG_SECS = 1.5, LINE_DRIFT_YD = 1.5, REDIRECTS = 2, DRIFT_WAIT_SECS = 0.2,
                 FACE_LATCH_DEG = 5, STEP_STOP_YD = 0.9, BIAS_ON_X = 2.0, BIAS_OFF_X = 3.0 },
    },
}

-- T.cfg[key], or the route kind's own value (T.cfg.KIND) when it has one. A
-- per-kind table in T.cfg itself (DECK_DROP, DECK_Z_YD) is read by the kind.
local function kc(r, key)
    local kind = r and type(r.kind) == "string" and r.kind or ""
    local k = T.cfg.KIND and T.cfg.KIND[kind]
    if type(k) == "table" and k[key] ~= nil then return k[key] end
    local v = T.cfg[key]
    if type(v) == "table" then return v[kind] end
    return v
end
T._kc = kc

local GO_MOTRANSPORT = 15   -- GameObjectType (object_manager.lua's type names)
local OBJ_GAMEOBJECT = 8    -- the object record's `type` for a game object (CBAPI-30.8)

-- === THE MEASURED SPOTS ======================================================
--
-- Keyed by TaxiPath id. `maps` are the C_Map ui map ids each end serves
-- (C_Map.GetBestMapForUnit); `map` the instance map. A dock's `wait`, `deck`
-- and `exit` are absolute positions measured with the transport docked.
T.OVERRIDES = {
    [302] = {
        id = 164871, kind = "zeppelin", faction = "H", name = "Zeppelin - Orgrimmar to Undercity",
        ends = {
            {   -- Orgrimmar's tower, Durotar. Measured 2026-10-14 (the owner's
                -- ride, sampled every 2 s): docked ~60 s, 140866 -> 140928.
                map = 1, label = "Orgrimmar",
                maps = { [1411] = true, [1454] = true },
                dock = { x = 1318.11, y = -4658.05, z = 71.86 },
                wait = { x = 1329.81, y = -4649.39, z = 54.35 },
                deck = { x = 1315.29, y = -4653.65, z = 54.07 },
                exit = { x = 1329.81, y = -4649.39, z = 54.35 },
            },
            {   -- Undercity's tower, Tirisfal Glades. Same ride: the map read
                -- 1420 from mid-flight (no loading screen), docked from 141058;
                -- the owner stepped off 7.7 yd south.
                map = 0, label = "Undercity",
                maps = { [1420] = true, [1458] = true },
                dock = { x = 2062.38, y = 293.00, z = 114.97 },
                wait = { x = 2066.59, y = 286.92, z = 97.03 },
                deck = { x = 2067.33, y = 294.63, z = 97.19 },
                exit = { x = 2066.59, y = 286.92, z = 97.03 },
            },
        },
    },
    [11398] = {
        kind = "airship", faction = "B", name = "Dalaran <-> Zephras Isle airship",
        ends = {
            {   -- Dalaran. Floor trace (z 125 -> 85, 2 yd grid, 2026-12-01): the platform is z 110
                -- west of x ~533; the data's wait/exit (532.8, 424.2) is on its east edge. Waiting
                -- there, Shamans was carried 5 yd east over it and fell 75 yd before the airship
                -- was in sight (2026-12-01): every airship end waits where it gets off, inside.
                map = 0, label = "Dalaran",
                dock = { x = 544.8, y = 424.21, z = 107.04 },
                wait = { x = 524.0, y = 424.0, z = 110.2 },
                exit = { x = 524.0, y = 424.0, z = 110.2 },
            },
            {   -- Zephras Isle, the Dalaran dock. Same trace (z 662 -> 620): z 644 east of an edge
                -- through (1856, 577) and (1862, 565); the data's (1858.3, 573.1) is on it.
                map = 2991, label = "Zephras Isle",
                dock = { x = 1848.28, y = 569.15, z = 642.68 },
                wait = { x = 1866.0, y = 572.0, z = 644.6 },
                exit = { x = 1866.0, y = 572.0, z = 644.6 },
            },
        },
    },
    [11457] = {
        kind = "airship", faction = "B", name = "Skywatcher Plateau <-> Zephras Isle airship",
        -- Its own gangway, not 11398's (x 0.5): on it at Skywatcher at (5.65, 8.71) and (6.07,
        -- 8.76), both ends clean both ways (2026-12-01); at x 0.5 Shamans walked off Skywatcher's
        -- platform edge, never reaching the hull.
        deckPath = { { 5.5, 12.0 }, { 5.5, 8.5 }, { 7.0, 4.0 } },
        ends = {
            {   -- Skywatcher Plateau. A floor trace (z 205 -> 150, 2 yd grid, 2026-12-01) put the
                -- platform at z 190 east of a diagonal edge through (-795, 374) and (-787, 364);
                -- the data's wait/exit (-792, 370.5) is ON that edge, the dock 10 yd west of it
                -- over the air. Stepping off to the edge, Shamans fell. Exit 6 yd inside.
                map = 1, label = "Skywatcher Plateau",
                dock = { x = -802.03, y = 366.52, z = 187.96 },
                wait = { x = -786.0, y = 372.0, z = 190.3 },
                exit = { x = -786.0, y = 372.0, z = 190.3 },
            },
            {   -- Zephras Isle. The data's exit (1962.5, 1015.1, 663.1) is on the docked airship's
                -- edge: Shamans stood there at local z 3.3 with the mover on, twice. The trace
                -- (z 680 -> 630, airship docked) put the island at z 664 east of x 1966 for
                -- y 998..1014, the deck at 662 west of it. Exit in that block.
                map = 2991, label = "Zephras Isle",
                dock = { x = 1952.54, y = 1019.13, z = 659.88 },
                wait = { x = 1971.0, y = 1009.0, z = 664.1 },
                exit = { x = 1971.0, y = 1009.0, z = 664.1 },
            },
        },
    },
    [285] = {
        id = 175080, kind = "zeppelin", faction = "H", name = "Grom'gol <-> Orgrimmar zeppelin",
        -- At Grom'gol it docks STERN-on to the tower (the owner's spots below); before those, the
        -- side-gap path put the bot over the sea (2026-12-01). Ridden both ways since, across
        -- the deck by its walk grid (T._deckRoute).
        ends = {
            {   -- Orgrimmar's tower, its Grom'gol side. The owner stood the boarding spot
                -- 2026-12-01 (Shamans, Daemonic): the derived one (1359.57, -4632.19) is
                -- 2.5 yd north, at the deck's edge.
                map = 1, label = "Orgrimmar",
                maps = { [1411] = true, [1454] = true },
                dock = { x = 1360.85, y = -4631.31, z = 71.86 },
                wait = { x = 1360.41, y = -4634.55, z = 53.57 },
                deck = { x = 1363.18, y = -4635.43, z = 53.97 },   -- the owner stood it, docked: local -4.71, 0.40
                exit = { x = 1360.41, y = -4634.55, z = 53.57 },
            },
            {   -- Grom'gol. The tower meets this zeppelin's STERN (local -y), not the side gap the
                -- other zeppelins use: the owner stood the wait at local (-5.27, -18.97) and the
                -- deck at (-4.78, -13.62), docked, 2026-12-01 (Shamans, Daemonic); the side-gap
                -- path put the bot over the sea.
                map = 0, label = "Grom'gol",
                dock = { x = -12464.01, y = 231.56, z = 49.53 },
                wait = { x = -12449.76, y = 217.98, z = 31.60 },
                deck = { x = -12454.25, y = 220.93, z = 31.81 },
                exit = { x = -12450.22, y = 218.93, z = 31.62 },   -- the owner stood it, arriving
                deckPath = { { -5.27, -18.97 }, { -4.78, -13.62 } },
            },
        },
    },
}

-- === NATIVES ===============================================================
local function num(v)
    if AA.UnwrapNum then return AA.UnwrapNum(v) end
    return tonumber(v)
end
local function str(v)
    if AA.Unwrap then v = AA.Unwrap(v) end
    return type(v) == "string" and v or nil
end
function T._now() local f = GetTime return f and f() or 0 end
function T._player()
    local ok, x, y, z = pcall(Host.ObjectPosition, "player")
    if ok and type(x) == "number" then return x, y, z end
end
function T._uiMap()
    local v
    pcall(function() v = C_Map.GetBestMapForUnit("player") end)
    return num(v)
end
-- The INSTANCE map we are on (0 Eastern Kingdoms, 1 Kalimdor, ...), or nil
-- when it cannot be read -- which is a question, never "elsewhere".
function T._instMap()
    local v
    local Nav = AA.Nav
    if Nav and Nav.ResolveMapId then pcall(function() v = Nav:ResolveMapId() end) end
    if type(v) ~= "number" and AA.GetMapID then pcall(function() v = AA.GetMapID() end) end
    v = num(v)
    return type(v) == "number" and v or nil
end
-- The object manager's game objects. "objects" FIRST: on classic_beta
-- OM:List("gameobjects") answered 0 rows on a tick "objects" answered 70
-- (CBAPI-30.8 -- List does not convert the bucket name).
function T._objectList()
    local OM = AA.ObjectManager
    if not (OM and OM.List) then return nil end
    for _, bucket in ipairs({ "objects", "gameobjects" }) do
        local ok, list = pcall(OM.List, OM, bucket)
        if ok and type(list) == "table" and next(list) ~= nil then return list end
    end
end
-- x, y, z of the transport with this GO entry, or nil when it is not in range.
function T._transport(id)
    local list = T._objectList()
    if not list then return nil end
    for _, ob in pairs(list) do
        local okI, oid = pcall(function() return ob.id end)
        if okI and num(oid) == id then
            local okP, x, y, z = pcall(function() return ob.position() end)
            if okP and type(x) == "number" then return x, y, z, T._objRotation(ob) end
        end
    end
end
-- x, y, z, entry of the transport, among the GO entries `ids`, nearest (2D) to
-- (cx, cy) -- only `boundId` when given -- or nil when none is in range. A
-- route with several cars (the Deeprun Tram's six) is found this way.
function T._transportAmong(ids, cx, cy, boundId)
    local list = T._objectList()
    if not list then return nil end
    local want = {}
    for _, id in ipairs(ids) do want[id] = true end
    local bestD, bx, by, bz, bid
    for _, ob in pairs(list) do
        local okI, oid = pcall(function() return ob.id end)
        oid = okI and num(oid) or nil
        if oid and want[oid] and (boundId == nil or oid == boundId) then
            local okP, x, y, z = pcall(function() return ob.position() end)
            if okP and type(x) == "number" and type(y) == "number" then
                local d = cx and math.sqrt((x - cx) ^ 2 + (y - cy) ^ 2) or 0
                if not bestD or d < bestD then bestD, bx, by, bz, bid = d, x, y, z, oid end
            end
        end
    end
    if bestD then return bx, by, bz, bid end
end
-- Plain rows for the unlisted-transport finder:
--   { key, ptrKey (key is only a pointer), name, x, y, z,
--     goType (nil = unread), isGO (nil = unread) }
-- Only objects within `maxYd` (2D) of (cx, cy) when given: the position is
-- read first and the rest -- GameObjectType above all -- only for those.
function T._objectRows(cx, cy, maxYd)
    local list = T._objectList()
    if not list then return nil end
    local out = {}
    for _, ob in pairs(list) do
        if type(ob) == "table" then
            local row = {}
            pcall(function()
                local x, y, z = ob.position()
                if type(x) == "number" and type(y) == "number" then row.x, row.y, row.z = x, y, z end
            end)
            if row.x and cx and maxYd and math.sqrt((row.x - cx) ^ 2 + (row.y - cy) ^ 2) > maxYd then
                row.x = nil
            end
            if row.x then
                pcall(function() row.key = str(ob.guid) end)
                if not row.key then
                    pcall(function() local p = ob.pointer if p ~= nil then row.key, row.ptrKey = tostring(p), true end end)
                end
                pcall(function() row.name = str(ob.name) end)
                pcall(function()
                    local t = num(ob.type)
                    if t then row.isGO = (t == OBJ_GAMEOBJECT) end
                end)
                pcall(function()
                    local f, p = Host.GameObjectType, ob.pointer
                    if type(f) == "function" and p ~= nil then row.goType = num(f(p)) end
                end)
                row.rot = T._objRotation(ob)
                if row.key then out[#out + 1] = row end
            end
        end
    end
    return out
end
-- Turn toward (x, y) in place, one rate-limited step (Steering:FaceAngle).
-- true = facing it (within `deg`), false = turned a step, nil = the facing
-- cannot be read or turned -- a question, so the caller walks anyway.
function T._faceToward(x, y, deg)
    local px, py = T._player()
    if not px then return nil end
    -- WORLD facing (aboard, SetPlayerFacing is car-relative -- T:FacingBias;
    -- this read is world either way). Read once a transport tick, so a turn
    -- step written last tick has landed (it lags a frame or more).
    local cur
    for _, f in ipairs({ Host.ObjectRotation or Host.ObjectFacing, GetPlayerFacing }) do
        if cur == nil and type(f) == "function" then
            local ok, v = pcall(f, "player")
            v = ok and num(v) or nil
            if type(v) == "number" then cur = v end
        end
    end
    if type(cur) ~= "number" then return nil end
    local TWO = 2 * math.pi
    local want = math.atan2(y - py, x - px) % TWO
    local d = (want - cur) % TWO
    if d > math.pi then d = d - TWO end
    if math.abs(d) <= math.rad(deg or 10) then return true end
    local S = AA.Steering
    if not (S and S.FaceAngle) then return nil end
    local okF, done = pcall(S.FaceAngle, S, want)
    if not okF or done == false then return nil end
    return false
end
-- The player's WORLD facing (radians), or nil -- a question.
function T._readFacing()
    for _, f in ipairs({ Host.ObjectRotation or Host.ObjectFacing, GetPlayerFacing }) do
        if type(f) == "function" then
            local ok, v = pcall(f, "player")
            v = ok and num(v) or nil
            if type(v) == "number" then return v end
        end
    end
end
-- SPIN WATCH (tester #30, 2026-11-07: "riding the boat to Darkshore, the bot
-- is spinning and does not leave the boat"). A boat's / zeppelin's deck is
-- ASSUMED to take a transport-relative SetPlayerFacing like the tram's
-- (T:FacingBias is 0 for it -- never measured). If it does, every Steering
-- turn step writes (world facing + step) unbiased and the deck adds its own
-- rotation: the turn never lands and the character circles. This only SAYS so:
-- when the world facing has swept SPIN_DEG degrees in all within SPIN_SECS
-- while riding or stepping off, one rate-limited Warn with what decides the
-- arrival check. It changes nothing. Tram episodes have their own tick.
T.cfg.SPIN_DEG, T.cfg.SPIN_SECS, T.cfg.SPIN_WARN_GAP = 720, 30, 60
function T._spinWatch(e, r, now, px, py, pz, tx, ty, tz)
    local f = T._readFacing()
    if type(f) ~= "number" then return end   -- unreadable: a question, not a spin
    local TWO = 2 * math.pi
    local last = e.spinLast
    e.spinLast = f
    if type(last) ~= "number" then e.spinT0, e.spinAcc = now, 0 return end
    local d = (f - last) % TWO
    if d > math.pi then d = d - TWO end
    if not e.spinT0 or (now - e.spinT0) > T.cfg.SPIN_SECS then e.spinT0, e.spinAcc = now, 0 end
    e.spinAcc = (e.spinAcc or 0) + math.abs(math.deg(d))
    if e.spinAcc < T.cfg.SPIN_DEG then return end
    local swept = e.spinAcc
    e.spinT0, e.spinAcc = now, 0
    if e.spinWarnAt and (now - e.spinWarnAt) < T.cfg.SPIN_WARN_GAP then return end
    e.spinWarnAt = now
    local to = e.to
    local g = e.exitGoal or (to and to.exit)
    AA.Log:Warn(LOG, "the character turned %.0f deg in %ds on the %s (phase %s): world facing %.2f, "
        .. "facing bias %s, at (%.1f, %.1f, %.1f), %s from the transport, exit goal %s, walked %s, "
        .. "on the far map %s. SetPlayerFacing is probably transport-relative here.",
        swept, T.cfg.SPIN_SECS, tostring(r.name), tostring(e.phase), f, tostring(T:FacingBias()),
        px, py, pz, tx and ("%.1f yd"):format(math.sqrt((px - tx) ^ 2 + (py - ty) ^ 2)) or "unread",
        g and ("(%.1f, %.1f, %.1f)"):format(g.x, g.y, g.z or 0) or "none", tostring(e.walked),
        tostring(to and to.maps and T._uiMap() and to.maps[T._uiMap()] == true))
end
-- ONE raw facing write (the caller has taken the bias off already).
function T._rawFace(a)
    local H = AA.Host
    local sf = H and H.SetPlayerFacing
    if not (H and type(H.Unlock) == "function" and type(sf) == "function") then return false end
    local ok = pcall(H.Unlock, sf, a % (2 * math.pi))
    if AA.SyncMovement then
        AA.SyncMovement()
    elseif type(H.SendMovementHeartbeat) == "function" then
        pcall(H.Unlock, H.SendMovementHeartbeat)
    end
    return ok
end
-- Hold / release forward (the latched step drives the feet itself).
function T._forward(on)
    local H = AA.Host
    local u = H and H.Unlock
    if type(u) ~= "function" then return false end
    local mv = on and H.MoveForwardStart or H.MoveForwardStop
    if type(mv) ~= "function" then return false end
    return pcall(u, mv)
end
-- A latched straight step began toward (x, y, z) -- the test seam.
function T._stepStarted(x, y, z) end
-- An object's rotation by its pointer, or nil.
function T._objRotation(ob)
    local v
    pcall(function()
        local f, ptr = Host.ObjectRotation or Host.ObjectFacing, ob.pointer
        if type(f) == "function" and ptr ~= nil then v = num(f(ptr)) end
    end)
    return v
end
-- Walk straight at a point (the deck is not on the mesh). Returns true if issued.
-- Walk straight through several points (the deck is not on the mesh). Returns true if issued.
-- Steering:Follow starts at waypoint 2 (waypoint 1 is AANav's snapped entry: steering.lua "START AT
-- 2"), so where we stand goes first -- else a deck path's first point is never walked. A boat's
-- lane start beside the hull was dropped that way and the walk cut across the deck into the mast
-- (Southshore, 2026-12-01: stuck at local (-0.58, -3.23) for 25 s).
function T._walkPath(pts, z)
    local S = AA.Steering
    if not (S and S.Follow) then return false end
    local list = {}
    local px, py, pz = T._player()
    if px then list[1] = { x = px, y = py, z = pz or z } end
    for _, q in ipairs(pts) do list[#list + 1] = { x = q[1], y = q[2], z = z } end
    return (pcall(function() S:Follow(list, function() end, { owner = "transport" }) end))
end
function T._walkStraight(x, y, z)
    local S = AA.Steering
    if not (S and S.Follow) then return false end
    local ok = pcall(function() S:Follow({ { x = x, y = y, z = z } }, function() end, { owner = "transport" }) end)
    return ok
end
-- Deck walk grids by kind: the collision model's FileDataID (tools/transport_decks; the
-- grids are in the transport's own frame, measured identical to ObjectRawPosition's).
T.DECK_MODEL = { zeppelin = 116342, airship = 7704160 }
-- World waypoints across the deck from (px, py) towards (gx, gy), the corners only, or nil
-- (no grid, no route, or a straight line already). 285's riding spot is at the stern, its
-- side gap past the stairwell: walked straight, the bot hit the stairwell wall (2026-12-01).
function T._deckRoute(r, tx, ty, rot, px, py, gx, gy)
    local fid = r and T.DECK_MODEL[r.kind]
    if not (fid and tx and ty and rot and px and gx) then return nil end
    if T._deck == nil then
        local ok1, DP = pcall(function() return AA.Host:Require(AA.ROOT .. "aa/systems/transport_deck.lua", AA) end)
        local ok2, data = pcall(function() return AA.Host:Require(AA.ROOT .. "aa/data/classic_beta/transport_decks.lua", AA) end)
        T._deck = (ok1 and type(DP) == "table" and DP.Route and ok2 and type(data) == "table" and data.models)
            and { DP = DP, data = data } or false
        if not T._deck then AA.Log:Warn(LOG, "no deck walk grids (%s / %s).", tostring(DP), tostring(data)) end
    end
    if not T._deck then return nil end
    local c, s = math.cos(rot), math.sin(rot)
    local function toL(x, y) local dx, dy = x - tx, y - ty return c * dx + s * dy, -s * dx + c * dy end
    local ax, ay = toL(px, py)
    local bx, by = toL(gx, gy)
    local ok, w = pcall(T._deck.DP.Route, T._deck.data, fid, ax, ay, bx, by)
    if not (ok and type(w) == "table" and #w >= 3) then return nil end
    local out = {}
    for i = 2, #w - 1 do local q = w[i] out[#out + 1] = { tx + c * q[1] - s * q[2], ty + s * q[1] + c * q[2] } end
    return out
end
function T._stop()
    pcall(function() if AA.Steering and AA.Steering.Stop then AA.Steering:Stop() end end)
end
-- Nearest walkable point to (x, y, z), async: cb({x,y,z}) or cb(nil).
-- `radius` (optional) caps the distance; `map` (optional) is the INSTANCE map
-- to ask on, else the one we are on.
function T._snapNear(x, y, z, cb, radius, map)
    local Nav = AA.Nav
    if not (Nav and Nav.SnapNear) then return cb(nil) end
    if type(map) ~= "number" then
        if not Nav.ResolveMapId then return cb(nil) end
        pcall(function() map = Nav:ResolveMapId() end)
    end
    if type(map) ~= "number" then return cb(nil) end
    Nav:SnapNear(map, x, y, z, function(p)
        if radius and type(p) == "table" and type(p.x) == "number"
           and math.sqrt((p.x - x) ^ 2 + (p.y - y) ^ 2 + ((p.z or z) - z) ^ 2) > radius then
            p = nil
        end
        cb(p)
    end)
end

local function d2(ax, ay, bx, by) return math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2) end
local function d3(a, x, y, z) return math.sqrt((a.x - x) ^ 2 + (a.y - y) ^ 2 + ((a.z or z) - z) ^ 2) end

-- At walk spot `w`: within ARRIVE_YD (2D, |dz| < ARRIVE_DZ), or within
-- NAV_ARRIVE_YD when the world route's walk to (about) this spot last ended
-- with us there (e.navArrived, T:NoteWalkArrived) -- "nav loop" / "already
-- there" included.
local function atSpot(e, px, py, pz, w, yd)
    if not (px and w) then return false end
    local c = T.cfg
    local d, dz = d2(px, py, w.x, w.y), math.abs(pz - (w.z or pz))
    if d <= (yd or c.ARRIVE_YD) and dz < c.ARRIVE_DZ then return true end
    local n = e and e.navArrived
    return n ~= nil and d2(n.x, n.y, w.x, w.y) <= 1 and d <= c.NAV_ARRIVE_YD and dz < 3
end

-- STOPPED, the fine test. Live run 7 (2026-10-22): a step off begun while
-- train A still crept into the Stormwind dock (two readings under STILL_YD
-- 0.3 apart) drifted +3.7 y and dropped into the pit. Now a car has stopped
-- at end j only when its last HALT_READS readings, spanning HALT_SPAN_SECS or
-- more, are all within HALT_YD of the newest, AND it is within HALT_DOCK_YD of
-- that dock's y -- or, for a dock whose y is only derived (B's Ironforge), has
-- held that still for HALT_LONG_SECS. The dwell is ~11 s: there is time.
local function tramHalted(r, s, tr, j, now)
    if not (s and s.pos and s.atEnd == j and type(s.hist) == "table") then return false end
    local h, n = s.hist, kc(r, "HALT_READS")
    if #h < n then return false end
    local last, tol = h[#h], kc(r, "HALT_YD")
    local from = #h
    for k = #h, 1, -1 do
        if d3(h[k], last.x, last.y, last.z) > tol then break end
        from = k
    end
    local reads, span = #h - from + 1, last.t - h[from].t
    if reads < n or span < kc(r, "HALT_SPAN_SECS") then return false end
    if math.abs(last.y - tr.ends[j].dock.y) <= kc(r, "HALT_DOCK_YD") then return true end
    return span >= kc(r, "HALT_LONG_SECS")
end

-- ON A TRAM CAR? The train and the car (any of its three) whose footprint we
-- stand in -- within ABOARD_X of its track across, CAR_HALF_YD of its origin
-- along (the cars are 20 yd apart: the whole train, first car - 10 to last +
-- 10), ABOARD_DZ yd below its origin (the deck: ~10.5; live 12.3 at the car's
-- end) -- the nearest such car; or nil. `cars` = { [train] = { car rows } }
-- (T._tramRead's .cars). MEASURED 2026-10-22: riders at +1.7 / +2.0 x of the
-- track, z 10.3-12.3 under the origin; a platform is 7+ yd off the track and
-- the pit floor 20+ under it, so neither reads as aboard.
local function tramCarUnder(r, cars, px, py, pz)
    if not (r and r.trains and type(cars) == "table" and px and pz) then return nil end
    local ax, half, dz = kc(r, "ABOARD_X"), kc(r, "CAR_HALF_YD"), kc(r, "ABOARD_DZ")
    -- CARRIED (Ironforge, 2026-12-01: the mover read on while we stood 2.9 yd off the car's
    -- line): the client says we ride something, so the car's full width counts as on it.
    if T._moverState() == "on" then ax = math.max(ax, kc(r, "ABOARD_X_CARRIED") or ax) end
    local bestD, bi, bc
    for i = 1, #r.trains do
        for _, c in ipairs(cars[i] or {}) do
            local below = (c.z or 0) - pz
            if math.abs(px - c.x) <= ax and math.abs(py - c.y) <= half and below >= dz[1] and below <= dz[2] then
                local d = math.sqrt((px - c.x) ^ 2 + (py - c.y) ^ 2)
                if not bestD or d < bestD then bestD, bi, bc = d, i, c end
            end
        end
    end
    return bi, bc
end

-- Once per session per key: a derived spot is worth one line, not one a tick.
T._said = {}
local function sayOnce(key, fmt, ...)
    if T._said[key] then return end
    T._said[key] = true
    AA.Log:Debug(LOG, fmt, ...)
end
local function warnOnce(key, fmt, ...)
    if T._said[key] then return end
    T._said[key] = true
    AA.Log:Warn(LOG, fmt, ...)
end

-- === BUILDING THE ROUTES =====================================================

local function xyz(p)
    if type(p) ~= "table" then return nil end
    local x, y, z = p.x or p[1], p.y or p[2], p.z or p[3]
    if type(x) == "number" and type(y) == "number" then return { x = x, y = y, z = tonumber(z) or 0 } end
end
local function copySet(s)
    local o = {}
    if type(s) == "table" then for k, v in pairs(s) do if v then o[k] = true end end end
    return o
end

-- One route from a generated entry, with the measured spots merged on.
-- Two ends or more (11167 Menethil / Southshore / Auberdine has three); the
-- data's own wait / exit spots (navmesh-derived, curated in the script) are
-- used where nothing was measured -- a measured spot always wins.
local function fromData(pathId, d, ov)
    local r = { routeId = pathId, id = num(d.id), kind = d.kind, faction = d.faction, ends = {} }
    local base = type(d.name) == "string" and d.name or ("route " .. tostring(pathId))
    local named = type(d.kind) == "string" and base:lower():find(d.kind:lower(), 1, true) ~= nil
    r.name = (d.kind and not named) and (base .. " " .. tostring(d.kind)) or base
    if type(d.ids) == "table" then
        r.ids = {}
        for _, v in ipairs(d.ids) do local n = num(v) if n then r.ids[#r.ids + 1] = n end end
        if #r.ids == 0 then r.ids = nil end
    end
    r.period, r.dwell, r.travel, r.speed = num(d.period), num(d.dwell), num(d.travel), num(d.speed)
    -- The tram's trains (the Deeprun Tram's two): each with its middle car, its
    -- cars, and per end its own dock / platform (wait) / deck. All or nothing:
    -- a train missing a spot is not one the episode can ride.
    if type(d.trains) == "table" then
        local trains, byCar = {}, {}
        for _, dt in ipairs(d.trains) do
            local tr = type(dt) == "table" and { label = dt.label, middle = num(dt.middle), cars = {}, ends = {} }
            if tr and type(dt.cars) == "table" then
                for _, c in ipairs(dt.cars) do local n = num(c) if n then tr.cars[#tr.cars + 1] = n end end
            end
            if tr and tr.middle and type(dt.ends) == "table" then
                for j, te in ipairs(dt.ends) do
                    if type(te) == "table" then
                        tr.ends[j] = { dock = xyz(te.dock), wait = xyz(te.wait), deck = xyz(te.deck),
                                       alight = xyz(te.alight) or xyz(te.wait) }
                    end
                end
            end
            local okT = tr and tr.middle and #tr.ends >= 2
            if okT then
                for _, te in ipairs(tr.ends) do if not (te.dock and te.wait and te.deck) then okT = false end end
            end
            if okT then
                trains[#trains + 1] = tr
                tr.idx = #trains
                for _, c in ipairs(tr.cars) do byCar[c] = tr end
                byCar[tr.middle] = tr
            end
        end
        if #trains > 0 then r.trains, r.carTrain = trains, byCar end
    end
    local matched = {}
    local n = type(d.ends) == "table" and #d.ends or 0
    if n < 2 then return nil end
    for i = 1, n do
        local de = d.ends[i]
        if type(de) ~= "table" then return nil end
        local e = { idx = i, map = num(de.map), maps = copySet(de.uiMaps), dock = xyz(de.dock),
                    delay = num(de.delay), label = de.label,
                    wait = xyz(de.wait), deck = xyz(de.deck), exit = xyz(de.exit) }
        if not e.dock then return nil end
        -- The measured end that is THIS end: same instance map, dock beside it.
        if ov then
            for j, oe in ipairs(ov.ends) do
                if (oe.map == nil or e.map == nil or oe.map == e.map) and oe.dock
                   and d2(oe.dock.x, oe.dock.y, e.dock.x, e.dock.y) <= T.cfg.MATCH_YD then
                    e.wait, e.deck, e.exit = oe.wait or e.wait, oe.deck or e.deck, oe.exit or e.exit
                    e.deckPath = oe.deckPath
                    for k in pairs(oe.maps or {}) do e.maps[k] = true end
                    matched[j] = true
                end
            end
        end
        r.ends[i] = e
    end
    if not r.id and ov then r.id = ov.id end
    -- A measured end the data no longer has (moved dock, other map): its
    -- spots are dropped, and that is worth saying.
    if ov then
        for j, oe in ipairs(ov.ends) do
            if not matched[j] then
                warnOnce("unmatched:" .. tostring(pathId) .. ":" .. j,
                    "the measured %s end of route %s matches no dock in the data, so its spots are not used.",
                    tostring(oe.label or j), tostring(pathId))
            end
        end
    end
    return r
end

local function fromOverride(pathId, ov)
    local r = { routeId = pathId, id = ov.id, kind = ov.kind, faction = ov.faction, name = ov.name, ends = {} }
    for i, oe in ipairs(ov.ends) do
        r.ends[i] = { idx = i, map = oe.map, maps = copySet(oe.maps), dock = oe.dock, label = oe.label,
                      wait = oe.wait, deck = oe.deck, exit = oe.exit }
    end
    return r
end

-- Every route, data + overrides, ordered by TaxiPath id. Rebuilt when the
-- generated table appears or is replaced (it loads after this file).
function T.Build()
    local data = type(AA.ClassicTransports) == "table" and AA.ClassicTransports or nil
    local byId, ids = {}, {}
    if data then
        for pathId, d in pairs(data) do
            if type(d) == "table" then
                local r = fromData(pathId, d, T.OVERRIDES[pathId])
                if r then byId[pathId] = r ids[#ids + 1] = pathId end
            end
        end
    end
    for pathId, ov in pairs(T.OVERRIDES) do
        if not byId[pathId] then byId[pathId] = fromOverride(pathId, ov) ids[#ids + 1] = pathId end
    end
    -- TaxiPath ids are numbers; a stray other key sorts by text, never throws.
    table.sort(ids, function(a, b)
        if type(a) == "number" and type(b) == "number" then return a < b end
        return tostring(a) < tostring(b)
    end)
    local list = {}
    for i, k in ipairs(ids) do list[i] = byId[k] end
    T.ROUTES, T._byId, T._builtFrom = list, byId, data or false
    return list
end

function T._routes()
    local data = type(AA.ClassicTransports) == "table" and AA.ClassicTransports or false
    if T._builtFrom == nil or T._builtFrom ~= data then T.Build() end
    return T.ROUTES
end

function T.RouteById(routeId)
    T._routes()
    return T._byId[routeId] or T._byId[tonumber(routeId) or routeId]
end

-- The route and the two ends for a destination UI map, or nil.
--   1. a route whose other end serves `fromMap` (the ui map we are on) --
--      Undercity is reached from Orgrimmar AND from Grom'gol;
--   2. else one whose other end is on the INSTANCE map we are on, the end
--      nearest us first;
--   else nil -- and nil too when the instance map cannot be read: a
--   `.zone` ride on another continent is a world route, not this.
function T.RouteTo(toMap, fromMap)
    local routes = {}
    for _, r in ipairs(T._routes()) do
        local ov = T.OVERRIDES[r.routeId]
        if not (ov and ov.unusable) then routes[#routes + 1] = r end
    end
    for _, r in ipairs(routes) do
        local to
        for _, e in ipairs(r.ends) do if e.maps[toMap] then to = e break end end
        if to and fromMap then
            for _, e in ipairs(r.ends) do
                if e ~= to and e.maps[fromMap] then return r, e, to end
            end
        end
    end
    local inst = T._instMap()
    if type(inst) ~= "number" then return nil end
    local px, py = T._player()
    local bestR, bestF, bestT, bestD
    for _, r in ipairs(routes) do
        local to
        for _, e in ipairs(r.ends) do if e.maps[toMap] then to = e break end end
        if to then
            for _, e in ipairs(r.ends) do
                if e ~= to and e.map == inst then
                    local d = (px and e.dock) and d2(px, py, e.dock.x, e.dock.y) or math.huge
                    if not bestD or d < bestD then bestR, bestF, bestT, bestD = r, e, to, d end
                end
            end
        end
    end
    if bestR then return bestR, bestF, bestT end
end

-- Does a guide line ask for a transport?
local WORDS = { "zeppelin", "boat", "ship", "ferry", "turtle" }
function T.IsTransportText(text)
    if type(text) ~= "string" then return false end
    local s = text:lower()
    for _, w in ipairs(WORDS) do if s:find(w, 1, true) then return true end end
    return false
end

-- === FINDING THE TRANSPORT =================================================

-- x, y, z of route `route`'s transport, looked for near end `endIdx`'s dock.
-- `e` (the episode) carries what was seen across ticks: e.seen (first sighting
-- per object), e.cand (the candidate this returned), e.bound (bound once it
-- docked -- from then on only that object answers).
--
-- Only objects within FIND_YD of e.nearX/e.nearY (where we are, while riding)
-- or else of the dock are looked at. Selection is nearest the dock.
-- A transport known only by its POINTER is not lost to a map change (a
-- pointer need not survive one): bound by pointer, missing, and the map has
-- changed since binding (e.mapNow ~= e.boundMap) -> re-acquired as the
-- candidate nearest the dock, and re-bound.
function T._findTransport(route, endIdx, e)
    if route.id then return T._transport(route.id) end
    e = e or {}
    -- Several known entries (the tram's cars): the nearest one of them, then
    -- only the bound one -- by entry, which survives any pointer churn.
    if type(route.ids) == "table" then
        local endR = route.ends[endIdx]
        local cx, cy = e.nearX, e.nearY
        if not cx and endR and endR.dock then cx, cy = endR.dock.x, endR.dock.y end
        local x, y, z, id = T._transportAmong(route.ids, cx, cy, e.bound)
        if not e.bound then e.cand, e.candPtr = id, nil end
        return x, y, z
    end
    local endT = route.ends[endIdx]
    local dock = endT and endT.dock
    local cx, cy = e.nearX, e.nearY
    if not cx and dock then cx, cy = dock.x, dock.y end
    local rows = T._objectRows(cx, cy, T.cfg.FIND_YD)
    if not rows then return nil end
    e.seen = e.seen or {}
    local kind = type(route.kind) == "string" and route.kind:lower() or nil
    local best, bestD
    for _, row in ipairs(rows) do
        local s = e.seen[row.key]
        if not s then s = { x = row.x, y = row.y } e.seen[row.key] = s
        elseif not s.moved and d2(s.x, s.y, row.x, row.y) > T.cfg.MOVED_YD then s.moved = true end
        if e.bound and row.key == e.bound then return row.x, row.y, row.z, row.rot end
        local named = row.name and (T.IsTransportText(row.name)
            or (kind and row.name:lower():find(kind, 1, true) ~= nil))
        local cand = row.isGO ~= false and (row.goType == GO_MOTRANSPORT or named or s.moved)
        if row.goType ~= nil and row.goType ~= GO_MOTRANSPORT and not s.moved then cand = false end
        if cand and dock then
            local d = d2(dock.x, dock.y, row.x, row.y)
            if not bestD or d < bestD then best, bestD = row, d end
        end
    end
    e.cand, e.candPtr = best and best.key or nil, best and best.ptrKey or nil
    if e.bound then
        -- Bound and out of sight: never another one -- unless the map changed under us and
        -- either only its pointer was known, or we stand on a transport (the mover on): a GUID
        -- carries the map (GameObject-0-38845-1-...). The airship to Zephras Isle (map 2991) was
        -- bound by GUID at Skywatcher; at Zephras that key was gone, it never read as docked and
        -- Shamans rode it back (2026-12-01).
        local moved = e.mapNow ~= nil and e.boundMap ~= nil and e.mapNow ~= e.boundMap
        if not (moved and (e.boundPtr or T._moverState() == "on")) then
            return nil
        end
        if not best then return nil end
        T._bind(e)
    end
    if best then return best.x, best.y, best.z, best.rot end
end

-- (gx, gy) carried `yd` further along the line from (px, py) through it; itself when we stand on it.
function T.Through(px, py, gx, gy, yd)
    local dx, dy = gx - px, gy - py
    local L = math.sqrt(dx * dx + dy * dy)
    if L < 0.05 or type(yd) ~= "number" then return gx, gy end
    return gx + dx / L * yd, gy + dy / L * yd
end

-- A boat's way across to the side `goal` is on: { {x, y} ... } in the world, from where we stand
-- along the lane to its edge -- listed edge-first, the order the exit code walks backwards from.
-- nil without the boat's rotation or a goal.
function T.BoatLane(px, py, goal, tx, ty, rot)
    if not (goal and type(tx) == "number" and type(rot) == "number" and rot == rot) then return nil end
    local c, s = math.cos(rot), math.sin(rot)
    local function toL(wx, wy) local dx, dy = wx - tx, wy - ty return c * dx + s * dy, -s * dx + c * dy end
    local function toW(lx, ly) return tx + c * lx - s * ly, ty + s * lx + c * ly end
    local _, gly = toL(goal.x, goal.y)
    local _, ply = toL(px, py)
    local sgn = gly >= 0 and 1 or -1
    local lane = T.cfg.BOAT_LANE_X
    local ex, ey = toW(lane, sgn * T.cfg.BOAT_EDGE_Y)
    local sx, sy = toW(lane, ply)
    -- reversed below by the exit code: [edge, start] -> walked as start -> edge
    return { { ex, ey }, { sx, sy } }
end

-- DECK_PATH for its kind turned into the world: { {x, y}, ... }, or nil without a rotation.
-- `side` (optional): a spot on that end's platform ({x, y}); a kind with DECK_PATH_MIRROR takes
-- the path on whichever side of its frame that spot lies.
function T.DeckPath(r, tx, ty, rot, side, endT)
    local ov = r and T.OVERRIDES[r.routeId]
    local l = (type(endT) == "table" and endT.deckPath) or (ov and ov.deckPath) or kc(r, "DECK_PATH")
    if not (type(l) == "table" and type(tx) == "number" and type(ty) == "number"
            and type(rot) == "number" and rot == rot) then return nil end
    local c, s = math.cos(rot), math.sin(rot)
    local flip = 1
    if kc(r, "DECK_PATH_MIRROR") and type(side) == "table" and side.x and side.y then
        if (-s * (side.x - tx) + c * (side.y - ty)) < 0 then flip = -1 end
    end
    local out = {}
    for i, q in ipairs(l) do
        local qy = q[2] * flip
        out[i] = { tx + c * q[1] - s * qy, ty + s * q[1] + c * qy }
    end
    return out
end
-- The path's points from the first one not yet passed: the nearest, or the one after it when
-- we stand within `yd` of it.
function T.PathAhead(path, px, py, yd)
    local best, bd = 1, math.huge
    for i, q in ipairs(path) do
        local d = d2(px, py, q[1], q[2])
        if d < bd then best, bd = i, d end
    end
    if bd <= yd and best < #path then best = best + 1 end
    local out = {}
    for i = best, #path do out[#out + 1] = path[i] end
    return out
end

-- The deck spot from a transport's origin (tx, ty) and rotation: DECK_LOCAL for its kind turned
-- into the world (world = origin + (cos*lx - sin*ly, sin*lx + cos*ly)). nil without both.
function T.DeckPoint(r, tx, ty, rot)
    local l = kc(r, "DECK_LOCAL")
    if not (type(l) == "table" and type(tx) == "number" and type(ty) == "number"
            and type(rot) == "number" and rot == rot) then return nil end
    local c, s = math.cos(rot), math.sin(rot)
    return tx + c * l[1] - s * l[2], ty + s * l[1] + c * l[2]
end

-- Bind the episode to the candidate the finder last returned.
function T._bind(e)
    if not e.cand then return end
    e.bound, e.boundPtr, e.boundMap = e.cand, e.candPtr, e.mapNow
end

-- === THE DEEPRUN TRAM'S TRAINS =============================================
--
-- MEASURED 2026-10-22 (owner + agent bridge, the capture behind the data's
-- ["deeprun"].trains): two trains of three cars on two tracks; the cars are
-- type 11 "Subway" game objects whose `ob.id` is the entry (657021 ...), only
-- in the list within object range. A stands at one end while B stands at the
-- other, so a train is at each end every period / 2, A and B in turn. Each is
-- read by its MIDDLE car (the one boarded); with only its two end cars in
-- range, by the point between them.

-- { [train idx] = { x, y, z } } this tick; a train out of range is absent.
function T._tramRead(r)
    local out = {}
    local list = T._objectList()
    if not (list and r.carTrain) then return out end
    local pos = {}
    for _, ob in pairs(list) do
        local okI, oid = pcall(function() return ob.id end)
        oid = okI and num(oid) or nil
        if oid and r.carTrain[oid] then
            local okP, x, y, z = pcall(function() return ob.position() end)
            if okP and type(x) == "number" and type(y) == "number" then
                pos[oid] = { x = x, y = y, z = tonumber(z) or 0, id = oid }
                -- its rotation (the facing bias aboard it): nil = unread
                pos[oid].rot = T._objRotation(ob)
            end
        end
    end
    out.cars = {}
    for i, tr in ipairs(r.trains) do
        local rows = {}
        for _, c in ipairs(tr.cars) do if pos[c] then rows[#rows + 1] = pos[c] end end
        out.cars[i] = rows
        local m = pos[tr.middle]
        if not m then
            local a, b
            for _, c in ipairs(tr.cars) do
                if c ~= tr.middle and pos[c] then if a then b = pos[c] else a = pos[c] end end
            end
            -- (no rotation: the end cars are not all turned the same way)
            if a and b then m = { x = (a.x + b.x) / 2, y = (a.y + b.y) / 2, z = (a.z + b.z) / 2 } end
        end
        out[i] = m
    end
    return out
end

-- Fold this tick's readings into e.tr[i]:
--   pos, at        the last reading and its time (nil: not in range)
--   vy             yd/s along the track from the last two readings (nil: unknown)
--   stillSince     standing since (nil: moving, or not read twice)
--   seenMoving     seen to move since it came into range
--   atEnd          the end whose dock (this train's own) it is within DOCK_YD of
--   docked         atEnd, and still for STILL_SECS
--   arrival        { endIdx, at } of this stop -- `at` only when we SAW it arrive
-- A stop we saw is remembered on e.tramStop = { train, endIdx, at } for the
-- schedule. Out of range forgets the train's motion, never the schedule.
function T._tramObserve(e, r, reads, now)
    e.tr = e.tr or {}
    local tol, still = kc(r, "DOCK_YD"), kc(r, "STILL_SECS")
    for i, tr in ipairs(r.trains) do
        local s = e.tr[i] or {}
        e.tr[i] = s
        local p = reads[i]
        if not p then
            s.pos, s.at, s.vy, s.stillSince, s.seenMoving, s.atEnd, s.docked, s.arrival =
                nil, nil, nil, nil, nil, nil, false, nil
            s.hist = nil
        elseif not (s.at and now <= s.at) then
            -- the last readings, for the fine stop test (tramHalted)
            s.hist = s.hist or {}
            s.hist[#s.hist + 1] = { x = p.x, y = p.y, z = p.z, t = now }
            if #s.hist > 12 then table.remove(s.hist, 1) end
            if s.pos then
                local moved = d3(s.pos, p.x, p.y, p.z)
                if moved <= T.cfg.STILL_YD then
                    s.stillSince = s.stillSince or s.at
                    s.vy = 0
                else
                    s.stillSince, s.seenMoving = nil, true
                    s.vy = (p.y - s.pos.y) / (now - s.at)
                end
            end
            s.pos, s.at = p, now
            s.atEnd = nil
            for j, te in ipairs(tr.ends) do
                if d2(te.dock.x, te.dock.y, p.x, p.y) <= tol then s.atEnd = j end
            end
            local was = s.docked
            s.docked = s.atEnd ~= nil and s.stillSince ~= nil and (now - s.stillSince) >= still
            if s.docked and not was then
                s.arrival = { endIdx = s.atEnd, at = s.seenMoving and s.stillSince or nil }
                if s.arrival.at then e.tramStop = { train = i, endIdx = s.atEnd, at = s.arrival.at } end
            elseif not s.docked and s.stillSince == nil then
                s.arrival = nil
            end
        end
    end
end

-- Seconds until train `i` can be boarded at end `f`, and until when (seconds
-- from now) boarding may still START on that visit -- or nil (unknown). From
-- its live reading; else from the other train's (antiphase: half a period
-- apart); else from the last stop we saw (the schedule). Never a guess.
function T._tramEtas(e, r, f, now)
    local P, DW, TR = r.period or 143.333, r.dwell or 11.233, r.travel or 58.634
    local V = (r.speed and r.speed > 0) and r.speed or 42
    local margin, still = kc(r, "BOARD_MARGIN"), kc(r, "STILL_SECS")
    local g = (f == 1) and 2 or 1
    local eta, last = {}, {}
    for i, tr in ipairs(r.trains) do
        local s = e.tr and e.tr[i]
        local p = s and s.pos
        -- standing (or settling) at a dock: since `a` when we saw it arrive
        local a = p and s.stillSince and s.seenMoving and s.stillSince or nil
        if p and s.atEnd == f and s.stillSince then
            if a and (DW - (now - a)) >= margin then
                eta[i] = math.max(0, a + still - now)     -- 0 once docked
                last[i] = DW - margin - (now - a)
            else
                -- too little (or unknown) time left: its next visit
                eta[i] = P - (a and (now - a) or DW / 2)
            end
        elseif p and s.atEnd == g and s.stillSince then
            eta[i] = math.max(0, DW - (a and (now - a) or DW / 2)) + TR
        elseif p and s.vy and math.abs(s.vy) > 1 then
            -- by its heading along the track, not by which side of a dock it
            -- is on (it settles a little past or short of it)
            local dF, dG = tr.ends[f].dock, tr.ends[g].dock
            if s.vy * (dF.y - dG.y) > 0 then eta[i] = math.max(0, math.abs(dF.y - p.y) / V)
            else eta[i] = math.abs(dG.y - p.y) / V + DW + TR end
        end
    end
    local n = #r.trains
    if n == 2 then
        local half = P / 2
        for i = 1, 2 do
            local o = 3 - i
            if eta[i] == nil and eta[o] ~= nil then
                -- antiphase: half a period either way, the next one ahead
                local x = eta[o] - half
                if x < -DW then x = x + P end
                eta[i] = math.max(0, x)
            end
        end
        if eta[1] == nil and eta[2] == nil and e.tramStop and type(e.tramStop.at) == "number" then
            local st = e.tramStop
            local base = st.at + ((st.endIdx == f) and 0 or half)
            eta[st.train] = (base - now) % P
            eta[3 - st.train] = (eta[st.train] + half) % P
        end
    end
    for i = 1, n do
        if eta[i] ~= nil and last[i] == nil then last[i] = eta[i] + DW - margin end
    end
    return eta, last
end

-- Seconds to walk from (px, py) to train i's platform at end f (0 when there).
local function tramWalkSecs(r, i, f, px, py)
    local w = r.trains[i].ends[f].wait
    local d = d2(px, py, w.x, w.y)
    if d <= T.cfg.WAIT_YD then return 0 end
    return d * kc(r, "WALK_DETOUR") / kc(r, "RUN_YDS")
end

-- The train to wait for at end f: the one that can be boarded soonest that we
-- can walk to in time (one we cannot reach counts its next visit, a period
-- later). The current choice is kept unless the other is SWITCH_SECS sooner.
-- Nothing known: the current choice, else the nearer platform. Third value:
-- whether anything was known.
function T._tramPick(e, r, f, now, px, py)
    local eta, last = T._tramEtas(e, r, f, now)
    local P = r.period or 143.333
    local eff = {}
    for i = 1, #r.trains do
        if eta[i] ~= nil then
            eff[i] = (last[i] >= tramWalkSecs(r, i, f, px, py)) and eta[i] or (eta[i] + P)
        end
    end
    local cur = e.train
    local best
    for i = 1, #r.trains do
        if eff[i] ~= nil and (best == nil or eff[i] < eff[best]) then best = i end
    end
    if best == nil then
        if cur then return cur, eta, false end
        local bd
        for i = 1, #r.trains do
            local d = tramWalkSecs(r, i, f, px, py)
            if bd == nil or d < bd then best, bd = i, d end
        end
        return best, eta, false
    end
    if cur and cur ~= best and eff[cur] ~= nil and eff[best] + kc(r, "SWITCH_SECS") >= eff[cur] then
        e.switchTo = nil
        return cur, eta, true
    end
    -- A CHANGE MUST HOLD (Stormwind, 2026-12-01, twice): train A dropped out of sight for a
    -- tick (no eta), B won at once, A was back a second later -- and the walk went across
    -- the station and back. The other train has to keep winning SWITCH_CONFIRM_SECS first.
    if cur and best ~= cur then
        if e.switchTo ~= best then e.switchTo, e.switchAt = best, now end
        if (now - e.switchAt) < kc(r, "SWITCH_CONFIRM_SECS") then return cur, eta, true end
    end
    e.switchTo = nil
    return best, eta, true
end

-- === THE EPISODE ===========================================================

local function indexOf(r, endT)
    for i, x in ipairs(r.ends) do if x == endT then return i end end
end

-- Start (or continue) the ride to `toMap`. Returns the episode.
function T:Begin(toMap, label)
    local e = self._e
    if e and e.toMap == toMap then return e end
    -- On board another ride: that one is kept (minor 5) -- never reset to
    -- "approach" under the character.
    if e and self:OnBoard() then
        warnOnce("begin-onboard:" .. tostring(toMap),
            "asked for a ride to map %s while on board the %s, staying on this one.",
            tostring(toMap), tostring(e.route and e.route.name or "transport"))
        return e
    end
    local fromMap = T._uiMap()
    local r, from, to = T.RouteTo(toMap, fromMap)
    e = { toMap = toMap, label = label, route = r, from = from, to = to,
          fromIdx = r and indexOf(r, from), toIdx = r and indexOf(r, to),
          phase = "approach", at = T._now() }
    self._e = e
    if r then
        AA.Log:Info(LOG, "taking the %s to map %s.", r.name, tostring(toMap))
    end
    return e
end

-- Start (or continue) a ride on a known route (TaxiPath id) from end `fromEnd`
-- to end `toEnd` (1 or 2, as on the world graph's edges). true, or false, why.
function T:BeginRoute(routeId, fromEnd, toEnd)
    local r = T.RouteById(routeId)
    if not r then return false, ("no boat or zeppelin route %s is known"):format(tostring(routeId)) end
    local from, to = r.ends[fromEnd], r.ends[toEnd]
    if not (from and to) or from == to then
        return false, ("route %s has no ends %s -> %s"):format(tostring(routeId), tostring(fromEnd), tostring(toEnd))
    end
    local e = self._e
    if e and e.route == r and e.from == from and e.to == to then return true end
    -- Never replace an episode that is on board (minor 5): two callers would
    -- reset each other to "approach" with the character on a moving deck.
    if e and self:OnBoard() then
        return false, ("already on board the %s -- not starting another ride"):format(
            tostring(e.route and e.route.name or "transport"))
    end
    self._e = { routeId = r.routeId, route = r, from = from, to = to, fromIdx = fromEnd, toIdx = toEnd,
                label = to.label, phase = "approach", at = T._now() }
    AA.Log:Info(LOG, "taking the %s from %s to %s.", r.name, tostring(from.label), tostring(to.label))
    T._lastOff = nil
    T._forgetCarBlockers(self._e)
    T._startAboard(self._e)
    return true
end

-- Does a WALK on `map` from y `fromY` to y `toY` go through a tram's tunnel?
-- true + the route's name when the target is more than TUNNEL_END_YD from both
-- ends' docks along the track, or the walk runs from one end's station to the
-- other's. (From inside the tunnel out to an end is allowed: that is the way
-- out.) The navmesh has the tracks; the bot never walks them.
function T.TunnelWalk(map, fromY, toY)
    if type(toY) ~= "number" then return false end
    for _, r in ipairs(T._routes()) do
        if r.trains and r.ends[1] and r.ends[1].map == map then
            local y1, y2 = r.trains[1].ends[1].dock.y, r.trains[1].ends[2].dock.y
            local m = kc(r, "TUNNEL_END_YD")
            local lo, hi = math.min(y1, y2) + m, math.max(y1, y2) - m
            if toY > lo and toY < hi then return true, r.name end
            if type(fromY) == "number" and ((fromY <= lo and toY >= hi) or (fromY >= hi and toY <= lo)) then
                return true, r.name
            end
        end
    end
    return false
end

-- ALREADY ON A CAR when the episode starts (a reload or crash mid-ride): the
-- navmesh cannot plan from a car (live: "same route asked 4 times from the
-- same spot"), so the episode starts "aboard" -- hold still, no steering,
-- until the train stands at an end (T:_tramTick).
function T._startAboard(e)
    local r = e.route
    if r and not r.trains then return T._startAboardShip(e) end
    if not (r and r.trains) then return end
    local px, py, pz = T._player()
    local reads = T._tramRead(r)
    local i = tramCarUnder(r, reads.cars, px, py, pz)
    if i then
        e.phase, e.train, e.cars = "aboard", i, reads.cars
        AA.Log:Info(LOG, "already on the %s (%s), holding still until it stands at an end.",
            r.name, "train " .. tostring(r.trains[i].label or i))
    end
end

-- The tram route we stand on a car of (one object scan), or nil.
function T:AboardTram()
    local inst = T._instMap()
    local px, py, pz = T._player()
    if not px then return nil end
    for _, r in ipairs(T._routes()) do
        if r.trains and (inst == nil or r.ends[1].map == nil or inst == r.ends[1].map) then
            local reads = T._tramRead(r)
            if tramCarUnder(r, reads.cars, px, py, pz) then return r.routeId end
        end
    end
end

-- Only get OFF the tram (a world-route leg that is not a ride found us on a
-- car): off at whichever end it next stands at, onto that train's platform.
-- Not on a car: an episode that is done on its first tick.
function T:BeginAlight(routeId)
    local r = T.RouteById(routeId)
    if not (r and r.trains) then return false, ("no tram route %s is known"):format(tostring(routeId)) end
    local e = self._e
    if e and e.route == r and e.alightOnly then return true end
    if e and self:OnBoard() then
        return false, ("already on board the %s -- not starting another ride"):format(tostring(r.name))
    end
    self._e = { routeId = r.routeId, route = r, from = r.ends[1], to = r.ends[2], fromIdx = 1, toIdx = 2,
                label = r.ends[2].label, phase = "aboard", alightOnly = true, at = T._now() }
    T._lastOff = nil
    T._forgetCarBlockers(self._e)
    T._startAboard(self._e)
    AA.Log:Info(LOG, "getting off the %s.", r.name)
    return true
end

-- THE FACING BIAS (radians). Aboard a transport SetPlayerFacing takes an
-- angle RELATIVE to it while every facing read is the WORLD angle -- MEASURED
-- 2026-10-22 on the Deeprun Tram (car 657022, rot 1.5708: SetPlayerFacing(0)
-- read back 1.571). Steering writes world angle - this. It is the car's
-- rotation of the car we STAND ON -- any of the train's three (tramCarUnder:
-- live, a rider 7.6 yd from the middle car's origin was on the front car), by
-- that car's own rotation -- else 0; asked on every write, never latched, so
-- it is 0 the moment we step off. Only routes
-- whose kind has FACING_BIAS (the tram, the one measured); a boat's or a
-- zeppelin's deck is ASSUMED to behave the same and is not switched on.
-- The car's position is the last tick's reading; unread rotation: 0.
--
-- HYSTERETIC (owner-observed camera spin, 2026-10-22): crossing a car's edge
-- mid-step flipped the bias between the car's rotation and 0 tick to tick, so
-- every facing write swung 90 deg back and forth and the camera spun. On a car
-- now takes |dx| <= BIAS_ON_X of its track; once on, off takes |dx| > BIAS_OFF_X.
-- ANY TRANSPORT WE STAND ON (measured 2026-11-30, NilName, Forever): aboard the
-- Undercity -> Orgrimmar zeppelin, SetPlayerFacing(1.0) put ObjectRotation
-- ("player") at 1.0 + the zeppelin's rotation (4.1148 = 1.0 + 3.1148), and
-- ObjectMover("player") answered the zeppelin's own handle (0 on the ground).
-- Unbiased, every facing Steering wrote aboard was off by the transport's
-- rotation and the spin guard fired on every boarding and stepping off
-- ("spinning on the final waypoint ... turned 655 deg in 0.3 s") -- on the
-- Thunder Bluff and Undercity lifts too. The tram keeps its own measured path
-- below; everything else asks the mover.
function T._moverRotation()
    local H = AA.Host
    if not (H and H.ObjectMover and H.ObjectRotation) then return 0 end
    local ok, rot = pcall(function()
        local m = H.ObjectMover("player")
        if m == nil or m == 0 or m == false then return 0 end
        local r = H.ObjectRotation(m)
        return type(r) == "number" and r or 0
    end)
    return (ok and type(rot) == "number") and rot or 0
end

-- ARE WE CARRIED BY A TRANSPORT? "on" / "off", or nil when the mover cannot be
-- read (no native, or it answered nothing). Measured 2026-11-30 at Orgrimmar's
-- Grom'gol tower: the derived wait spot sits 1.5 yd from the zeppelin's origin,
-- at deck height, so when it docked the geometric test (over the origin, 18 yd
-- below it) said "on board" while the character stood on the tower floor inside
-- its footprint -- ObjectMover 0 -- and the ride began with us left behind.
function T._moverState()
    local H = AA.Host
    if not (H and H.ObjectMover) then return nil end
    local ok, m = pcall(H.ObjectMover, "player")
    if not ok or m == nil or m == false then return nil end
    if m == 0 then return "off" end
    return "on"
end

function T:FacingBias()
    local e = self._e
    local r = e and e.route
    if not (r and r.trains and e.cars and kc(r, "FACING_BIAS")) then return T._moverRotation() end
    local px, py, pz = T._player()
    if not (px and pz) then return 0 end
    local lim = e.biasOn and kc(r, "BIAS_OFF_X") or kc(r, "BIAS_ON_X")
    local half, dz = kc(r, "CAR_HALF_YD"), kc(r, "ABOARD_DZ")
    local best, bd
    for i = 1, #r.trains do
        for _, c in ipairs(e.cars[i] or {}) do
            local below = (c.z or 0) - pz
            if math.abs(px - c.x) <= lim and math.abs(py - c.y) <= half and below >= dz[1] and below <= dz[2] then
                local d = d2(px, py, c.x, c.y)
                if not bd or d < bd then best, bd = c, d end
            end
        end
    end
    e.biasOn = best ~= nil
    if best and type(best.rot) == "number" then return best.rot end
    -- No car matched (Ironforge, 2026-12-01: stood 2.9 yd off the car's line, past BIAS_ON_X),
    -- yet the mover says we are carried: its rotation is the bias (measured on the moving car:
    -- raw 0 -> world 1.571, raw pi/2 -> world 3.142, mover rotation 1.571). A 0 here turned
    -- every step off 90 deg, along the track. Off a transport this is 0.
    return T._moverRotation()
end
T._tramCarUnder = tramCarUnder
T._tramHalted = tramHalted

-- STEERING'S STUCK RECOVERY IS OFF while we board, ride or step off a tram
-- car (and while holding still aboard): its jumps, sidesteps, recovery
-- facings and "unseen blocker" memory are all wrong there -- live run 4, a
-- step blocked by the car's side jumped, turned to 108 / 468 deg and wrote
-- "routes keep 2.0 yd from (-42.5, 2500.2) this session", poisoning later
-- routes. A stalled straight step is the episode's to judge (exit's retry).
function T:SuppressRecovery()
    local e = self._e
    return e ~= nil and e.route ~= nil and e.route.trains ~= nil and T.ON_BOARD[e.phase] == true
end

-- Forget learned blockers (AA.Blocked's object circles) on the tram's map
-- within ABOARD_X + 2 yd of either track -- the cars' footprint: a stall on a
-- car is the car, not the world. Once per episode.
function T._forgetCarBlockers(e)
    local r = e and e.route
    if not (r and r.trains) or e.forgotBlockers then return end
    e.forgotBlockers = true
    local B = AA.Blocked
    if not (B and B.ForgetObjects) then return end
    local map = r.ends[1] and r.ends[1].map
    local w = kc(r, "ABOARD_X") + 2
    local n = 0
    pcall(function()
        n = B:ForgetObjects(map, function(o)
            for _, tr in ipairs(r.trains) do
                local tx = tr.ends[1] and tr.ends[1].dock.x
                if tx and math.abs(o.x - tx) <= w then return true end
            end
            return false
        end) or 0
    end)
    if n > 0 then AA.Log:Debug(LOG, "forgot %d learned blocker(s) on the %s's cars.", n, r.name) end
end

-- The world route's walk to (x, y) for this episode ended with us there
-- (arrived, or "nav loop" / "already there" within its NAV_ARRIVE_YD).
function T:NoteWalkArrived(x, y)
    local e = self._e
    if e and type(x) == "number" and type(y) == "number" then e.navArrived = { x = x, y = y } end
end

function T:End() self._e = nil end
function T:Active() return self._e ~= nil end

-- === ON BOARD (2026-10-15 final review, I1/I4) ===============================
--
-- Boarding, riding or stepping off: the character is on (or onto) a moving
-- deck. Nothing may walk it anywhere else, stop the episode under it, or
-- re-plan from here -- a walk issued now is a walk off the side. The quest
-- engine fights in place and holds every other arm while this is true; the
-- world-route executor keeps the journey through a Stop.
T.ON_BOARD = { board = true, ride = true, exit = true, aboard = true }
-- The client's own word that we stand on a transport, or nil (cannot tell).
-- Nothing measured on classic_beta answers it yet (client-api.md has no
-- on-transport read; UnitOnTaxi is a flight path, not a deck), so this is nil
-- and the evidence below is the transport's own position. The test seam.
-- The client's own answer, from the mover (T._moverState): true / false, nil unreadable.
function T._onTransport()
    local s = T._moverState and T._moverState()
    if s == "on" then return true elseif s == "off" then return false end
    return nil
end
-- RIDING NEEDS EVIDENCE (re-review N1): riding / stepping off counts only
-- while the transport was read within IGNORE_YD of us in the last
-- EVIDENCE_SECS (or the client says we are on one). A stale episode -- the
-- bot stopped mid-ride and restarted on the ground, an undetected fall -- is
-- not "on board" and must not hold the quest engine; T:Tick fails it with
-- "lost the <transport> -- not on board".
function T._evidence(e, now)
    if not (e and (e.phase == "ride" or e.phase == "exit")) then return true end
    if T._onTransport() == true then return true end
    local seen = math.max(tonumber(e.seenNearAt) or -math.huge, tonumber(e.rideAt) or -math.huge)
    return ((now or T._now()) - seen) <= T.cfg.EVIDENCE_SECS
end
-- A boat or zeppelin episode begun ON its deck (owner, 2026-12-01: a ride started with the
-- character already aboard at Orgrimmar walked it back off toward the wait spot). The mover
-- reads on, and what carries us stands at this route's departure dock: ride it.
function T._startAboardShip(e)
    if T._moverState() ~= "on" then return end
    local H = AA.Host
    local okM, m = pcall(H.ObjectMover, "player")
    if not (okM and m) then return end
    local okP, mx, my, mz = pcall(H.ObjectPosition, m)
    local dock = e.from and e.from.dock
    if not (okP and type(mx) == "number" and dock) then return end
    if d2(mx, my, dock.x, dock.y) > T.cfg.ABOARD_DOCK_YD then
        -- Not at the departure dock, but what carries us IS this route's boat (Feathermoon,
        -- 2026-12-01: a teleport onto the docked ferry, which then sailed; approach asked to walk
        -- off a moving deck). Ride it: ride gets off only once it stands at the far dock.
        -- No entry id (303 has none): a moving transport (GO type 15) under a boat route is
        -- its boat -- a lift (type 11) is not.
        local rid = e.route and e.route.id
        local ours
        if rid then
            local okT, bx, by = pcall(T._transport, rid)
            ours = okT and type(bx) == "number" and d2(mx, my, bx, by) <= T.cfg.MOVER_SAME_YD
        else
            local okG, gt = pcall(H.GameObjectType, m)
            ours = okG and num(gt) == GO_MOTRANSPORT
        end
        if not ours then return end
    end
    local px, py, pz = T._player()
    e.phase, e.rideAt, e.deckZ = "ride", T._now(), pz
    e.deckOff = (pz and type(mz) == "number") and (pz - mz) or nil
    AA.Log:Info(LOG, "already on board the %s at %s, riding it.", e.route.name, tostring(e.from.label))
end

-- Is the transport we stand on moving? true when the mover reads on and its origin moved more
-- than MOVER_STILL_YD since the last call (the first call on a transport counts as moving: no
-- step until it is seen still). false off a transport; nil = unreadable, walk as before.
function T._moverMoving(e)
    local s = T._moverState()
    if s ~= "on" then e.mvLast = nil return s == "off" and false or nil end
    local okM, m = pcall(AA.Host.ObjectMover, "player")
    local okP, mx, my, mz = false
    if okM and m then okP, mx, my, mz = pcall(AA.Host.ObjectPosition, m) end
    if not (okP and type(mx) == "number") then return nil end
    local last = e.mvLast
    e.mvLast = { x = mx, y = my, z = mz }
    return not last or d3(last, mx, my, mz) > T.cfg.MOVER_STILL_YD
end

function T:OnBoard()
    local e = self._e
    -- CARRIED AWAY (tester #30, 2026-11-10): the episode still says approach /
    -- wait / board but the map is the FAR end's -- the boat left with us on it
    -- (a stalled walk to the dock spot) and whoever walks the bot (a vendor
    -- errand) stopped ticking Transport, so nothing adopted the ride and
    -- Steering walked a route over a moving deck, its facing writes never
    -- landing. The map is the evidence a boat or zeppelin leaves (a tram has its
    -- own episode); adopt the ride, stop the feet, and let the tick judge it.
    if e and e.route and not e.route.trains and e.to and e.from
       and (e.phase == "approach" or e.phase == "wait" or e.phase == "board") then
        local map = T._uiMap()
        if map and e.to.maps and e.to.maps[map] and not (e.from.maps and e.from.maps[map]) then
            e.phase, e.rideAt, e.walked = "ride", T._now(), false
            e.seenNearAt = T._now()
            T._stop()
            AA.Log:Warn(LOG, "on the far map (%s) while still %s the %s: it left with us aboard, riding it out.",
                tostring(map), "approaching", tostring(e.route.name))
        end
    end
    if not (e ~= nil and T.ON_BOARD[e.phase] == true) then return false end
    -- Paused: the clocks are frozen, so is the evidence's age.
    local now = e.pausedAt or T._now()
    return T._evidence(e, now)
end
function T:Phase()
    local e = self._e
    return e and e.phase or nil
end
-- Something stopped the character's feet (a Nav:Stop ran Steering:Stop): the
-- straight walk onto the deck / off it is issued again on the next tick. While
-- stepping off, the dock is checked first (re-review N2): see T:Tick's exit.
function T:Rewalk()
    local e = self._e
    if e then
        -- a Stop released every key: a latched step starts again
        e.walked, e.ls = false, nil
        if e.phase == "exit" then e.recheckDock = true end
    end
end

-- === THE OWNER'S PAUSE (I2) ==================================================
--
-- Paused time is not the episode's time: the board / ride / exit / wait
-- clocks stop with the bot. T:Freeze marks the start of a pause (the quest
-- engine and the world-route executor call it while paused instead of
-- ticking); T:Tick itself does too when ticked paused. The first tick after
-- shifts every clock by the paused time and forgets the stillness samples (the
-- transport moved meanwhile), and the straight walk is issued again.
function T:Freeze()
    local e = self._e
    if e and not e.pausedAt then e.pausedAt = T._now() end
    -- a latched step's forward key is ours: let go while paused
    if e and e.ls then
        if e.ls.moving then T._forward(false) end
        e.ls, e.walked = nil, false
    end
end
local CLOCKS = { "at", "waitAt", "boardAt", "rideAt", "exitAt", "waitAsked", "seenNearAt", "leaveAt" }
local function thaw(e, now)
    local d = now - (e.pausedAt or now)
    e.pausedAt = nil
    if d <= 0 then return end
    for _, k in ipairs(CLOCKS) do
        if type(e[k]) == "number" then e[k] = e[k] + d end
    end
    for _, slot in ipairs({ "waitLand", "exitLand" }) do
        local s = e[slot]
        if type(s) == "table" and type(s.at) == "number" then s.at = s.at + d end
    end
    e.stillSince, e.lastT, e.stopSince, e.lastS, e.wSample, e.offTicks = nil, nil, nil, nil, nil, 0
    e.walked = false
    -- The tram's trains ran on in real time: what we saw of their motion is
    -- forgotten (the schedule, e.tramStop, is real time and stays).
    e.tr = nil
    -- Stepping off when the pause began: it may have left the dock since.
    if e.phase == "exit" then e.recheckDock = true end
    e.prog = nil
end

-- Is the transport docked at `dock`? Tracks stillness across calls on `e`.
-- `tol` / `still` (optional): the route kind's DOCK_YD / STILL_SECS.
function T._docked(e, dock, x, y, z, now, tol, still)
    if not (x and dock) then e.stillSince, e.lastT = nil, nil return false end
    if d3(dock, x, y, z) > (tol or T.cfg.DOCK_YD) then e.stillSince, e.lastT = nil, nil return false end
    local l = e.lastT
    e.lastT = { x = x, y = y, z = z }
    if l and d3(l, x, y, z) <= T.cfg.STILL_YD then
        e.stillSince = e.stillSince or now
    else
        e.stillSince = nil
    end
    return e.stillSince ~= nil and (now - e.stillSince) >= (still or T.cfg.STILL_SECS)
end

-- Stillness anywhere (the far end's dock is not known until we reach it).
function T._stopped(e, x, y, z, now)
    if not x then e.stopSince, e.lastS = nil, nil return false end
    local l = e.lastS
    e.lastS = { x = x, y = y, z = z }
    if l and d3(l, x, y, z) <= T.cfg.STILL_YD then
        e.stopSince = e.stopSince or now
    else
        e.stopSince = nil
    end
    return e.stopSince ~= nil and (now - e.stopSince) >= T.cfg.STILL_SECS
end

local function fail(self, e, why)
    if e and e.ls then
        if e.ls.moving then T._forward(false) end
        e.ls = nil
    end
    self._e = nil
    T._stop()
    AA.Log:Warn(LOG, "%s", why)
    return { state = "fail", why = why }
end

local function hasAny(set) return next(set or {}) ~= nil end

local function isBoat(r) return r.kind == "boat" end

-- Ground near a boat's dock that is NOT under the water: the nearest walkable
-- point to the dock and to each point of a ring round it, keeping only answers
-- at least LAND_ABOVE over the dock's z (the dock is the water line: a pier, never the sea) within
-- `maxYd` of it; the nearest to the dock wins. Async: the search lives on
-- e[slot] = { left, best, at }; done when every answer is in (or SNAP_SECS).
local function landSearch(e, slot, dock, maxYd, map, now)
    local s = { left = 0, at = now }
    e[slot] = s
    local pts = { { dock.x, dock.y } }
    for _, rad in ipairs(T.cfg.LAND_RING) do
        for k = 0, 7 do
            local a = k * math.pi / 4
            pts[#pts + 1] = { dock.x + rad * math.cos(a), dock.y + rad * math.sin(a) }
        end
    end
    s.left = #pts
    local floorZ = (dock.z or 0) + T.cfg.LAND_ABOVE
    for _, q in ipairs(pts) do
        T._snapNear(q[1], q[2], (dock.z or 0) + T.cfg.LAND_ASK_DZ, function(p)
            s.left = s.left - 1
            if type(p) == "table" and type(p.x) == "number" and type(p.y) == "number" then
                local pz = tonumber(p.z)
                local d = d2(dock.x, dock.y, p.x, p.y)
                if pz and pz >= floorZ and d <= maxYd and (not s.bestD or d < s.bestD) then
                    s.best, s.bestD = { x = p.x, y = p.y, z = pz }, d
                end
            end
        end, nil, map)
    end
    return s
end
local function landDone(s, now)
    return s.left <= 0 or (now - s.at) > T.cfg.SNAP_SECS
end

-- The waiting spot at `from`: measured, or derived once (async) and kept on e.
-- Returns spot, or nil + a result table to return from Tick.
local function waitSpot(self, e, now)
    local r, from = e.route, e.from
    if from.wait then return from.wait end
    if e.waitSpot then return e.waitSpot end
    local where = r.name .. (from.label and (" at " .. from.label) or "")
    if e.waitFailed then
        return nil, fail(self, e, ("no wait spot near the dock of %s, so the bot cannot board it yet."):format(where))
    end
    local function got(p)
        e.waitSpot = p
        sayOnce("wait:" .. tostring(r.routeId) .. ":" .. tostring(from.label),
            "derived wait spot for the %s (route %s, %s): (%.2f, %.2f, %.2f), unmeasured.",
            r.name, tostring(r.routeId), tostring(from.label), p.x, p.y, p.z)
    end
    -- A boat: ground beside the dock, never the sea floor under it.
    if isBoat(r) then
        local s = e.waitLand or landSearch(e, "waitLand", from.dock, T.cfg.LAND_YD, from.map, now)
        if landDone(s, now) then
            if s.best then got(s.best) return e.waitSpot end
            e.waitFailed = true
            return waitSpot(self, e, now)
        end
        return nil, { state = "hold", reason = "finding a spot to wait for the " .. r.name }
    end
    if not e.waitAsked then
        e.waitAsked = now
        local dk = from.dock
        local qz = (dk.z or 0) - (kc(r, "DECK_DROP") or 0)
        T._snapNear(dk.x, dk.y, qz, function(p)
            if type(p) == "table" and type(p.x) == "number" and type(p.y) == "number" then
                got({ x = p.x, y = p.y, z = tonumber(p.z) or qz })
            else
                e.waitFailed = true
            end
        end, T.cfg.SNAP_YD, from.map)
        if e.waitSpot then return e.waitSpot end
        if e.waitFailed then return waitSpot(self, e, now) end
    elseif (now - e.waitAsked) > T.cfg.SNAP_SECS then
        e.waitFailed = true
        return waitSpot(self, e, now)
    end
    return nil, { state = "hold", reason = "finding a spot to wait for the " .. r.name }
end

-- Missed it (left without us, could not get on, fell off): back to wait for
-- the next one -- MAX_MISSES of those and the episode fails.
local function missed(self, e, why)
    local r = e.route
    if e.ls then
        if e.ls.moving then T._forward(false) end
        e.ls = nil
    end
    T._stop()
    e.misses = (e.misses or 0) + 1
    if e.misses >= T.cfg.MAX_MISSES then
        return fail(self, e, ("missed the %s %d times (last: %s), giving up."):format(r.name, e.misses, why))
    end
    AA.Log:Warn(LOG, "missed the %s (%s), waiting for the next one.", r.name, why)
    e.phase, e.walked, e.bound, e.wSample = "approach", false, nil, nil
    e.stillSince, e.lastT = nil, nil
    return { state = "hold", reason = "missed it (" .. why .. ")" }
end

-- Aboard, with no measured deck spot? Either over the origin at deck level
-- (zeppelin: origin z - DECK_DROP within DECK_Z_YD; anything else: within
-- DECK_Z_YD_OTHER of the origin z) or carried by it: across WITH_SECS it moved
-- WITH_MIN_YD+ and we moved the same way (within WITH_YD). e.wSample holds the
-- reference reading.
local function aboardUnmeasured(e, r, px, py, pz, tx, ty, tz, now)
    local c = T.cfg
    local dxy = d2(px, py, tx, ty)
    local drop = kc(r, "DECK_DROP")
    local tol = kc(r, "DECK_Z_YD") or c.DECK_Z_YD_OTHER
    local mid = kc(r, "MIDDLE_YD")
    if dxy <= mid and math.abs(pz - (tz - (drop or 0))) <= tol then return true end
    local s = e.wSample
    if dxy <= mid * 2 then
        if s and (now - s.t) >= c.WITH_SECS then
            local tdx, tdy = tx - s.tx, ty - s.ty
            local pdx, pdy = px - s.px, py - s.py
            if math.sqrt(tdx * tdx + tdy * tdy) >= c.WITH_MIN_YD
               and math.sqrt((pdx - tdx) ^ 2 + (pdy - tdy) ^ 2) <= c.WITH_YD then
                return true
            end
            s = nil
        end
        if not s then e.wSample = { t = now, px = px, py = py, tx = tx, ty = ty } end
    else
        e.wSample = nil
    end
    return false
end

-- === THE TRAM'S EPISODE ====================================================
--
-- The Deeprun Tram (route.trains): in through the city's portal, then
--   approach / wait  choose the train (T._tramPick -- again every tick: the
--                    other one may come first) and stand on ITS platform at
--                    our end (train A east of its track, B west of its own)
--   board            its middle car docked at our end, an arrival we SAW,
--                    BOARD_MARGIN s of the dwell left: straight onto its deck
--   ride             stay on until the middle car stands at the far end's dock
--   exit             straight off onto that train's platform there
--   leave            walk (navmesh) to the exit portal's walk-in spot -- not on
--                    board any more; the world route then walks into the trigger
local function trainName(tr) return "train " .. tostring(tr.label or tr.idx) end

-- The end whose station pit we are in, or nil: within STATION_YD (along the
-- track) of that end's docks and more than PIT_DROP_YD under its platform
-- floor (the lowest platform spot there). Only near an end -- the cars run
-- 100+ yd deeper mid-tunnel, with us on them.
local function tramPitEnd(r, px, py, pz)
    for j = 1, #r.trains[1].ends do
        local floor, near
        for _, tr in ipairs(r.trains) do
            local te = tr.ends[j]
            if te then
                floor = math.min(floor or te.wait.z, te.wait.z)
                if math.abs(py - te.dock.y) <= kc(r, "STATION_YD") then near = true end
            end
        end
        if near and floor and pz < floor - kc(r, "PIT_DROP_YD") then return j end
    end
end

-- THE LATCHED STRAIGHT STEP (board, along the train, off it). Owner-observed
-- camera spin, 2026-10-22: Steering's turner rewrote the facing every tick and
-- the car-relative bias flapped at the car's edge, so the facing (and camera)
-- swung 90 deg back and forth. Now: at the step's start the world heading to
-- the target is computed once and written ONCE (minus the bias read then);
-- forward is held only once the world facing reads within FACE_LATCH_DEG of it
-- (or FACE_SECS pass -- an unreadable facing is a question, not a "no"); and
-- nothing writes the facing again until the step ends -- STEP_STOP_YD short of
-- the target along the step's own line (0.25 s a tick at 7 yd/s ends it within
-- a yard). No Steering, no turner, no stuck ladder.
local TWO_PI_T = 2 * math.pi
local function angErr(a, b)
    local d = (a - b) % TWO_PI_T
    if d > math.pi then d = d - TWO_PI_T end
    return math.abs(d)
end
local function endStep(e)
    if e and e.ls then
        if e.ls.moving then T._forward(false) end
        e.ls = nil
    end
end
T._endStep = endStep
local function latchedStep(e, r, x, y, z, now)
    local px, py = T._player()
    if not px then return end
    local ls = e.ls
    if ls and (math.abs(ls.x - x) > 0.05 or math.abs(ls.y - y) > 0.05) then endStep(e) ls = nil end
    if ls and ls.done then return end
    if not ls then
        local want = math.atan2(y - py, x - px) % TWO_PI_T
        local bias = T:FacingBias()
        T._rawFace(want - bias)
        e.ls = { x = x, y = y, z = z, want = want, bias = bias, at = now,
                 ux = math.cos(want), uy = math.sin(want) }
        e.walked = true
        T._stepStarted(x, y, z)
        return
    end
    local rem = (x - px) * ls.ux + (y - py) * ls.uy
    if not ls.moving then
        if rem <= kc(r, "STEP_STOP_YD") then ls.done = true return end
        local cur = T._readFacing()
        if (cur ~= nil and angErr(cur, ls.want) <= math.rad(kc(r, "FACE_LATCH_DEG")))
           or (now - ls.at) >= kc(r, "FACE_SECS") then
            T._forward(true)
            ls.moving, e.prog = true, nil
        end
        return
    end
    if rem <= kc(r, "STEP_STOP_YD") then
        T._forward(false)
        ls.moving, ls.done = false, true
    end
end

-- In the pit at end j. MEASURED 2026-10-22 at the Stormwind end: from
-- (-39.4, 2490.9, -13.9) the nav server gave a complete 180 yd path to B's
-- step-off spot (-34.5, 2492.7, -4.3) -- along the pit floor, up a ramp at
-- y ~2463.5 (x -51.5 -> -68), north along x -68 and onto the platform -- and
-- Nav:MoveTo walked it in ~30 s. The Ironforge end is ASSUMED mirrored (not
-- measured); the navmesh walk finds whatever is there. So the journey never
-- ends here: at our own end, back to the platform (approach walks there by
-- the navmesh) and wait again; at the far end, walk out to the step-off spot
-- (phase "pit"), then on to the portal. Bounded: PIT_SECS, then a sentence.
local function tramPit(self, e, r, j, px, py, pz, now)
    endStep(e)
    AA.Log:Warn(LOG, "fell into the %s pit at (%.1f, %.1f, %.1f), walking out.", r.name, px, py, pz)
    T._stop()
    e.walked, e.offTicks = false, 0
    if j == e.fromIdx and e.phase ~= "exit" then
        e.pitAt = e.pitAt or now
        if e.phase == "board" or e.phase == "ride" then return missed(self, e, "fell into the pit") end
        e.phase = "approach"
        return { state = "hold", reason = "in the pit -- back to the platform" }
    end
    e.phase, e.pitAt = "pit", now
    return { state = "hold", reason = "in the pit -- walking out" }
end

function T:_tramTick(e, now, px, py, pz, inst)
    local r, from, to = e.route, e.from, e.to
    local f, g = e.fromIdx, e.toIdx
    if not (f and g and f ~= g and r.trains[1].ends[f] and r.trains[1].ends[g]) then
        return fail(self, e, ("the %s has no ends %s -> %s."):format(r.name, tostring(f), tostring(g)))
    end

    if e.phase == "pit" then
        local tr = r.trains[e.train]
        local a = tr.ends[g].alight
        if (now - (e.pitAt or now)) > kc(r, "PIT_SECS") then
            return fail(self, e, ("fell into the tram pit at (%.1f, %.1f, %.1f) and needs a hand."):format(px, py, pz))
        end
        if atSpot(e, px, py, pz, a) then
            e.phase, e.leaveAt, e.walked, e.pitAt = "leave", now, false, nil
            AA.Log:Info(LOG, "out of the %s pit at %s.", r.name, tostring(to.label))
            return self:_tramTick(e, now, px, py, pz, inst)
        end
        return { state = "walk", x = a.x, y = a.y, z = a.z, radius = T.cfg.ARRIVE_YD - 0.5,
                 reason = ("walking out of the %s pit"):format(r.name) }
    end

    if e.phase == "leave" then
        local p = to.exit
        if p and (now - (e.leaveAt or now)) > kc(r, "LEAVE_SECS") then
            return fail(self, e, ("off the %s, but could not walk to the %s exit in %ds."):format(
                r.name, tostring(to.label), kc(r, "LEAVE_SECS")))
        end
        local yd = kc(r, "LEAVE_YD")
        if not p or atSpot(e, px, py, pz, p, math.max(yd, T.cfg.ARRIVE_YD)) then
            self._e = nil
            T._lastOff = { route = r.routeId, endIdx = g, label = to.label }
            AA.Log:Info(LOG, "off the %s at the %s exit (%.1f, %.1f, %.1f).", r.name, tostring(to.label), px, py, pz)
            return { state = "done" }
        end
        return { state = "walk", x = p.x, y = p.y, z = p.z, radius = yd - 0.5,
                 reason = ("walking to the %s exit"):format(tostring(to.label)) }
    end

    local reads = T._tramRead(r)
    T._tramObserve(e, r, reads, now)
    e.cars = reads.cars or {}

    -- ABOARD FROM THE START (T._startAboard): hold still -- no steering, no
    -- move issued, ever -- until the train stands at an end. There: the end we
    -- get off at (our leg's far end, or any end when we only need off) ->
    -- step off; the end we leave FROM -> ride on.
    if e.phase == "aboard" then
        local onI = tramCarUnder(r, e.cars, px, py, pz)
        if not onI then
            if e.alightOnly then
                self._e = nil
                AA.Log:Debug(LOG, "not on the %s, nothing to get off.", r.name)
                return { state = "done" }
            end
            e.phase = "approach"
            return { state = "hold", reason = ("off the %s -- to the platform"):format(r.name) }
        end
        e.train = onI
        local s = e.tr[onI]
        local at = s and s.pos and s.atEnd and tramHalted(r, s, r.trains[onI], s.atEnd, now) and s.atEnd or nil
        if at and e.alightOnly and at ~= e.toIdx then
            e.fromIdx, e.toIdx = e.toIdx, e.fromIdx
            e.from, e.to = r.ends[e.fromIdx], r.ends[e.toIdx]
            f, g, from, to = e.fromIdx, e.toIdx, e.from, e.to
        end
        e.rideAt, e.seenNearAt, e.deckZ, e.offTicks = e.rideAt or now, now, e.deckZ or pz, 0
        if at and at == g then
            e.phase, e.exitAt, e.walked, e.lineY = "exit", now, false, nil
            AA.Log:Debug(LOG, "the %s stands at %s, getting off.", r.name, tostring(to.label))
            return self:_tramTick(e, now, px, py, pz, inst)
        end
        if at and at == f then
            e.phase, e.rideAt = "ride", now
            AA.Log:Debug(LOG, "on the %s at %s, going the other way, riding.", r.name, tostring(from.label))
        end
        return { state = "hold", reason = ("riding the %s (aboard -- holding still)"):format(r.name) }
    end

    -- In the pit at our own end (a step that missed): walk back out by the
    -- navmesh (approach's walk) and wait again -- bounded by PIT_SECS. On board
    -- the car's own checks decide (ride's fall test, exit's below).
    if e.phase == "approach" or e.phase == "wait" or e.phase == "board" then
        local j = tramPitEnd(r, px, py, pz)
        if j then
            if e.pitAt and (now - e.pitAt) > kc(r, "PIT_SECS") then
                return fail(self, e, ("fell into the tram pit at (%.1f, %.1f, %.1f) and needs a hand."):format(px, py, pz))
            end
            if not e.pitAt or e.phase == "board" then return tramPit(self, e, r, j, px, py, pz, now) end
        else
            e.pitAt = nil
        end
    end

    if e.phase == "approach" or e.phase == "wait" then
        if inst and from.map and inst ~= from.map then
            return fail(self, e, ("not in the %s (on map %s, it is map %s), so the bot cannot walk to its "
                .. "platform from here."):format(r.name, tostring(inst), tostring(from.map)))
        end
        local waitMax = kc(r, "WAIT_MAX_SECS")
        if e.waitAt and (now - e.waitAt) > waitMax then
            return fail(self, e, ("waited %d min for the %s and it never docked."):format(
                math.max(1, math.floor(waitMax / 60)), r.name))
        end
        local pick, eta, known = T._tramPick(e, r, f, now, px, py)
        -- A train in sight whose motion is not read yet (one reading): a
        -- moment (READ_SECS) before the first choice, not a walk the wrong way.
        if not e.train and not known then
            local inSight = false
            for i = 1, #r.trains do if e.tr[i] and e.tr[i].pos then inSight = true end end
            e.readAt = e.readAt or now
            if inSight and (now - e.readAt) < kc(r, "READ_SECS") then
                return { state = "hold", reason = ("waiting for the %s (reading the trains)"):format(r.name) }
            end
        end
        if pick ~= e.train then
            if e.train then
                AA.Log:Debug(LOG, "the %s: %s comes first, going to its platform.", r.name, trainName(r.trains[pick]))
            end
            e.train = pick
        end
        local tr = r.trains[e.train]
        local w = tr.ends[f].wait
        local here = (e.phase == "wait") and (d2(px, py, w.x, w.y) <= T.cfg.WAIT_YD + 2 and math.abs(pz - w.z) <= 3)
            or atSpot(e, px, py, pz, w)
        if not here then
            e.phase = "approach"
            return { state = "walk", x = w.x, y = w.y, z = w.z, radius = T.cfg.ARRIVE_YD - 0.5,
                     reason = ("walking to the %s platform of the %s"):format(trainName(tr), r.name) }
        end
        -- The wait clock runs from the FIRST time on a platform: a miss or a
        -- switch of train does not restart it.
        e.phase, e.waitAt = "wait", e.waitAt or now
        local s = e.tr[e.train]
        if not (s and s.docked and s.atEnd == f and eta[e.train] == 0 and tramHalted(r, s, tr, f, now)) then
            local n = eta[e.train]
            return { state = "hold", reason = ("waiting for the %s (%s%s)"):format(r.name, trainName(tr),
                         n and (", in ~%ds"):format(math.floor(n + 0.5))
                         or ((s and s.pos) and "" or ", not in sight")) }
        end
        e.phase, e.boardAt, e.walked = "board", now, false
        AA.Log:Debug(LOG, "the %s's %s has docked, boarding.", r.name, trainName(tr))
    end

    if e.phase == "board" then
        local tr = r.trains[e.train]
        local deck = tr.ends[f].deck
        local s = e.tr[e.train]
        if d2(px, py, deck.x, deck.y) <= T.cfg.DECK_YD and math.abs(pz - deck.z) < 3 then
            endStep(e)
            T._stop()
            e.phase, e.rideAt, e.deckZ, e.walked, e.offTicks = "ride", now, pz, false, 0
            e.deckOff = (s and s.pos) and (pz - s.pos.z) or nil
            e.seenNearAt = now
            AA.Log:Info(LOG, "on board the %s (%s).", r.name, trainName(tr))
            return { state = "hold", reason = "on board" }
        end
        -- Pulling out (moved, off its dock, out of sight) with us not on the
        -- deck: wait for the next one, never a step after a moving car.
        local gone = not (s and s.pos) or s.atEnd ~= f or s.stillSince == nil
        if gone or (now - e.boardAt) > kc(r, "BOARD_SECS") then
            return missed(self, e, gone and "it left" or "could not reach the deck")
        end
        latchedStep(e, r, deck.x, deck.y, deck.z, now)
        return { state = "hold", reason = "boarding the " .. r.name }
    end

    if e.phase == "ride" or e.phase == "exit" then
        local s = e.tr[e.train]
        local dt = (s and s.pos) and d2(px, py, s.pos.x, s.pos.y) or nil
        if dt and dt <= T.cfg.IGNORE_YD then e.seenNearAt = now end
        if not T._evidence(e, now) then
            return fail(self, e, ("lost the %s, not on board."):format(r.name))
        end
    end

    if e.phase == "exit" then
        local tr = r.trains[e.train]
        local s = e.tr[e.train]
        -- STEP OFF FROM A CAR'S CENTRE LINE. MEASURED live 2026-10-22 (run 4):
        -- from 7.6 yd along the train (between the middle and front cars) the
        -- straight step off went nowhere ("not closing ... stuck ... jumping")
        -- while run 1's step from the middle car's centre walked off. The car
        -- sides are LIKELY railed except an opening at each car's centre y
        -- (ASSUMED -- the owner's confirmation is pending). So: first straight
        -- ALONG the track to the nearest car's centre y (docked only -- this
        -- whole phase is), then straight off at right angles to the step-off x
        -- at that y. A step from a car that is not the middle one and makes no
        -- progress in STEP_STALL_SECS is retried ONCE from the middle car's
        -- centre. Each straight walk is a latched step (latchedStep): one facing write.
        local al = tr.ends[g].alight
        local cars = e.cars[e.train] or {}
        local mid
        for _, c in ipairs(cars) do if c.id == tr.middle then mid = c end end
        local midY = mid and mid.y or tr.ends[g].dock.y
        local lineYd = kc(r, "LINE_YD")
        local function setLine(y, isMid)
            endStep(e)
            e.lineY, e.lineMid, e.lineX = y, isMid, px
            e.along = math.abs(py - y) > lineYd
            e.stepAt, e.walked, e.prog = now, false, nil
        end
        if not e.lineY then
            local best
            for _, c in ipairs(cars) do
                if not best or math.abs(py - c.y) < math.abs(py - best.y) then best = c end
            end
            e.retried, e.redirects = nil, nil
            setLine(best and best.y or midY, best == nil or best == mid)
        end
        -- Along the train at the car's centre: now the step off.
        if e.along and math.abs(py - e.lineY) <= lineYd and not (e.ls and e.ls.moving) then
            endStep(e)
            e.along, e.stepAt, e.walked, e.prog = false, now, false, nil
        end
        local plat = { x = al.x, y = e.lineY, z = al.z }
        local goal = e.along and { x = e.lineX, y = e.lineY, z = pz } or plat
        local gd = d2(px, py, goal.x, goal.y)
        if not e.prog or gd < e.prog.d - 0.3 then e.prog = { d = gd, at = now } end
        if e.ls and e.ls.moving and (now - e.prog.at) > kc(r, "STEP_STALL_SECS") and not e.lineMid and not e.retried then
            T._stop()
            AA.Log:Debug(LOG, "the step off the %s at y %.1f made no progress, trying again from the middle car.",
                r.name, e.lineY)
            setLine(midY, true)
            e.retried = true
            plat = { x = al.x, y = e.lineY, z = al.z }
            goal = e.along and { x = e.lineX, y = e.lineY, z = pz } or plat
        end
        local onPlat = d2(px, py, plat.x, plat.y) <= T.cfg.EXIT_YD and math.abs(pz - plat.z) < 3
        local standing = s and s.pos and s.atEnd == g and s.stillSince ~= nil
        -- Still on the car and it is pulling out (also the check after a
        -- pause / a Stop, e.recheckDock): ride on -- it comes back. Half-way
        -- across to the platform when it goes: keep walking.
        local onCar = tramCarUnder(r, e.cars, px, py, pz) ~= nil
        if not onPlat and not standing and onCar then
            endStep(e)
            T._stop()
            e.phase, e.rideAt, e.exitAt, e.walked, e.recheckDock, e.lineY = "ride", now, nil, false, nil, nil
            AA.Log:Debug(LOG, "the %s is not at the dock any more, riding on.", r.name)
            return { state = "hold", reason = ("riding the %s"):format(r.name) }
        end
        e.recheckDock = nil
        -- Off the lip into the pit (live 2026-10-22): walk out, not "could not get off".
        local pj = not onCar and tramPitEnd(r, px, py, pz)
        if pj then return tramPit(self, e, r, pj, px, py, pz, now) end
        if onPlat and not (e.ls and e.ls.moving) then
            endStep(e)
            T._stop()
            e.phase, e.leaveAt, e.walked = "leave", now, false
            AA.Log:Info(LOG, "off the %s onto the %s platform at %s.", r.name, trainName(tr), tostring(to.label))
            return self:_tramTick(e, now, px, py, pz, inst)
        end
        if (now - e.exitAt) > T.cfg.EXIT_SECS then
            return fail(self, e, ("could not get off the %s in %ds."):format(r.name, T.cfg.EXIT_SECS))
        end
        -- HOLD THE LINE (live run 7): a step that drifts more than
        -- LINE_DRIFT_YD off its line (across the track when walking along it,
        -- along the track when stepping off) is STOPPED, left DRIFT_WAIT_SECS,
        -- and started again -- one facing write, with the bias read then
        -- (hysteretic, T:FacingBias) -- at most REDIRECTS times a stop. Never
        -- a re-face mid-step (owner-observed camera spin, 2026-10-22).
        if e.ls and e.ls.moving and (e.redirects or 0) < kc(r, "REDIRECTS") then
            local drift = e.along and math.abs(px - e.lineX) or math.abs(py - e.lineY)
            if drift > kc(r, "LINE_DRIFT_YD") then
                endStep(e)
                e.redirects = (e.redirects or 0) + 1
                e.walked, e.prog = false, nil
                e.driftUntil = now + kc(r, "DRIFT_WAIT_SECS")
                AA.Log:Debug(LOG, "the step off the %s drifted %.1f yd off its line, stopping, then trying once more.",
                    r.name, drift)
            end
        end
        if e.driftUntil and now < e.driftUntil then
            return { state = "hold", reason = "getting off the " .. r.name }
        end
        e.driftUntil = nil
        latchedStep(e, r, goal.x, goal.y, goal.z, now)
        return { state = "hold", reason = "getting off the " .. r.name }
    end

    if e.phase == "ride" then
        local rideMax = kc(r, "RIDE_MAX_SECS")
        if (now - e.rideAt) > rideMax then
            return fail(self, e, ("on the %s for %d min and it never arrived."):format(
                r.name, math.max(1, math.floor(rideMax / 60))))
        end
        -- Off it: away from the middle car, or below where we stood on it
        -- (FELL_TICKS running). In the tunnel there is no "wait again" -- the
        -- platform we came from may be a mile back: say so and stop.
        local s = e.tr[e.train]
        local off
        if e.cars[e.train] and #e.cars[e.train] > 0 then
            -- on ANY car of our train (off-centre after a reload is still aboard)
            off = tramCarUnder(r, e.cars, px, py, pz) ~= e.train
        elseif s and s.pos then
            off = d2(px, py, s.pos.x, s.pos.y) > T.cfg.OFF_YD
                or (e.deckOff ~= nil and pz < s.pos.z + e.deckOff - T.cfg.FELL_YD)
        elseif e.deckZ then
            off = pz < e.deckZ - T.cfg.FELL_YD
        end
        e.offTicks = off and ((e.offTicks or 0) + 1) or 0
        if e.offTicks >= T.cfg.FELL_TICKS then
            local pj = tramPitEnd(r, px, py, pz)
            if pj then return tramPit(self, e, r, pj, px, py, pz, now) end
            return fail(self, e, ("fell off the %s (%s), not on board."):format(r.name, trainName(r.trains[e.train])))
        end
        -- STOPPED at the far dock: the fine test (tramHalted) -- not creeping.
        if tramHalted(r, s, r.trains[e.train], g, now) then
            e.phase, e.exitAt, e.walked, e.lineY = "exit", now, false, nil
            AA.Log:Debug(LOG, "the %s has stopped at %s, getting off.", r.name, tostring(to.label))
            return self:_tramTick(e, now, px, py, pz, inst)
        end
        -- Pulling in at the far dock: tick fast (not a "riding" hold) so the
        -- stop is seen the moment it comes.
        if s and s.pos and s.atEnd == g then
            return { state = "hold", reason = ("stopping at %s"):format(tostring(to.label)) }
        end
        return { state = "hold", reason = ("riding the %s"):format(r.name) }
    end

    return { state = "hold", reason = "transport" }
end

-- One tick. Returns:
--   { state = "walk", x, y, z, radius }   walk there by the navmesh (engine)
--   { state = "hold", reason }            stand still (we are moving it, or waiting)
--   { state = "done" }                    off at the far end
--   { state = "fail", why }               cannot -- pause and say so
-- NEVER A WALK ON A MOVING TRANSPORT, for every kind (owner, 2026-12-01: "when the boat is
-- moving the bot should not be moving"): a "walk" asked for while what carries us moves is
-- turned into a hold and the feet stopped. The tram's approach asked for one on a car that
-- had just pulled in at Ironforge (2026-12-01).
function T:Tick()
    local res = self:_tick()
    local e = self._e
    if e and type(res) == "table" and res.state == "walk" and T._moverMoving(e) then
        T._stop()
        return { state = "hold", reason = "on a moving transport -- standing still" }
    end
    return res
end

function T:_tick()
    local e = self._e
    if not e then return { state = "fail", why = "no transport episode" } end
    local now = T._now()
    -- The owner's pause: hold, clocks frozen (see T:Freeze). Nothing issued.
    if AA.paused == true then
        T:Freeze()
        return { state = "hold", reason = "paused" }
    end
    if e.pausedAt then thaw(e, now) end
    local r, from, to = e.route, e.from, e.to
    if not r then
        return fail(self, e, ("no zeppelin or boat is known to map %s (%s), so the bot cannot "
            .. "board it yet. Take it by hand and resume."):format(tostring(e.toMap), tostring(e.label)))
    end
    local px, py, pz = T._player()
    if not px then return { state = "hold", reason = "position unreadable" } end
    local map = T._uiMap()
    local onTo = map and to.maps[map]
    -- On the far end's map and not the near end's (a same-map route is never "there" by map).
    local farMap = onTo and not from.maps[map]
    local inst = T._instMap()
    e.mapNow = inst or (map and ("ui" .. tostring(map))) or nil
    -- The tram: its own episode (two trains, each with its own platform).
    if r.trains then return self:_tramTick(e, now, px, py, pz, inst) end

    if e.phase == "approach" then
        -- Already there (a reload mid-ride): the far end is handled by ride.
        if farMap then e.phase = "ride" e.rideAt = now return { state = "hold", reason = "arrived" } end
        -- On another continent from this dock: not a walk -- a world route.
        if inst and from.map and inst ~= from.map then
            return fail(self, e, ("not on %s's map (on map %s, the dock is on %s), so the %s cannot be "
                .. "walked to from here."):format(tostring(from.label), tostring(inst), tostring(from.map), r.name))
        end
        local w, res = waitSpot(self, e, now)
        if not w then return res end
        if not atSpot(e, px, py, pz, w) then
            -- NEVER WALK ON A MOVING DECK (owner, 2026-12-01: "when the boat is moving the bot
            -- should not be moving"; Feathermoon walked off its ferry into the sea): stand still
            -- until what carries us stops, then start the episode over from there.
            if T._moverMoving(e) then
                T._stop()
                return { state = "hold", reason = "on a moving transport -- standing still" }
            end
            return { state = "walk", x = w.x, y = w.y, z = w.z, radius = T.cfg.ARRIVE_YD - 0.5,
                     reason = "walking up to the " .. r.name }
        end
        -- The wait clock runs from the FIRST wait: a miss does not restart it.
        e.phase, e.waitAt = "wait", e.waitAt or now
        e.stillSince, e.lastT = nil, nil
    end

    -- No object scan until we are waiting at the dock.
    local riding = e.phase == "ride" or e.phase == "exit"
    if riding then e.nearX, e.nearY = px, py else e.nearX, e.nearY = nil, nil end
    local tx, ty, tz, trot = T._findTransport(r, riding and e.toIdx or e.fromIdx, e)

    -- RIDING NEEDS EVIDENCE (see T._evidence): read beside us now, or within
    -- EVIDENCE_SECS -- else this is not a ride, and nobody is held by it.
    if riding then
        if tx and d2(px, py, tx, ty) <= T.cfg.IGNORE_YD then e.seenNearAt = now end
        if not T._evidence(e, now) then
            return fail(self, e, ("lost the %s, not on board."):format(r.name))
        end
    end

    if riding then T._spinWatch(e, r, now, px, py, pz, tx, ty, tz) end

    if e.phase == "wait" then
        local waitMax = kc(r, "WAIT_MAX_SECS")
        if (now - (e.waitAt or now)) > waitMax then
            return fail(self, e, ("waited %d min for the %s and it never docked."):format(
                math.max(1, math.floor(waitMax / 60)), r.name))
        end
        -- Drifted off the spot (pushed, a fight): walk back.
        local w = from.wait or e.waitSpot
        if d2(px, py, w.x, w.y) > T.cfg.WAIT_YD + 2 then e.phase = "approach" return self:Tick() end
        local docked = T._docked(e, from.dock, tx, ty, tz, now, kc(r, "DOCK_YD"), kc(r, "STILL_SECS"))
        if docked then
            e.phase, e.boardAt, e.walked, e.wSample = "board", now, false, nil
            if not e.bound then T._bind(e) end
            AA.Log:Debug(LOG, "the %s has docked, boarding.", r.name)
        else
            return { state = "hold", reason = tx and ("waiting for the %s to dock"):format(r.name)
                     or ("waiting for the %s (not in sight)"):format(r.name) }
        end
    end

    if e.phase == "board" then
        local deck = from.deck
        local gx, gy, gz, aboard
        local mv = T._moverState()
        local path = (mv ~= nil) and T.DeckPath(r, tx, ty, trot, from.wait or from.exit, from) or nil
        if path then
            local L = path[#path]
            gx, gy, gz = L[1], L[2], pz
            aboard = mv == "on" and d2(px, py, L[1], L[2]) <= T.cfg.DECK_YD
        elseif deck then
            gx, gy, gz = deck.x, deck.y, deck.z
            aboard = d2(px, py, gx, gy) <= T.cfg.DECK_YD
        elseif tx then
            gx, gy, gz = tx, ty, pz
            local dx, dy = T.DeckPoint(r, tx, ty, trot)
            if dx then gx, gy = dx, dy end
            aboard = aboardUnmeasured(e, r, px, py, pz, tx, ty, tz, now)
        end
        -- The mover is the truth when it can be read (T._moverState): in the
        -- footprint is not on the deck.
        if mv == "off" then aboard = false
        elseif mv == "on" and not path and tx and d2(px, py, tx, ty) <= kc(r, "MIDDLE_YD") * 2 then aboard = true end
        -- On it and it has left its dock: aboard wherever we stand -- a walk in world points on a
        -- moving deck slides across it (owner, 2026-12-01: "when the boat is moving the bot should
        -- not be moving").
        if mv == "on" and tx and from.dock and d3(from.dock, tx, ty, tz) > kc(r, "DOCK_YD") + T.cfg.EXIT_MOVED_YD then
            aboard = true
        end
        if aboard then
            T._stop()
            e.phase, e.rideAt, e.deckZ = "ride", now, pz
            e.deckOff = tz and (pz - tz) or nil
            e.stopSince, e.lastS = nil, nil
            AA.Log:Info(LOG, "on board the %s.", r.name)
            if not deck then
                sayOnce("deck:" .. tostring(r.routeId) .. ":" .. tostring(from.label),
                    "boarded the %s (route %s, %s) at (%.2f, %.2f, %.2f), %s, deck unmeasured.",
                    r.name, tostring(r.routeId), tostring(from.label), px, py, pz,
                    tx and ("(%.2f, %.2f, %.2f) from its origin"):format(px - tx, py - ty, pz - tz) or "origin unread")
            end
            return { state = "hold", reason = "on board" }
        end
        -- It left without us, or we could not get on in time: wait for the
        -- next. Not "left" while we are still beside it: we may be riding it
        -- out with an unmeasured deck, which the carried test sees next tick.
        local gone = (not tx) or (d3(from.dock, tx, ty, tz) > kc(r, "DOCK_YD") + 1
            and (deck or d2(px, py, tx, ty) > kc(r, "MIDDLE_YD")))
        if gone or (now - e.boardAt) > kc(r, "BOARD_SECS") then
            return missed(self, e, gone and "it left" or "could not reach the deck")
        end
        if not gx then return { state = "hold", reason = "boarding: transport not readable" } end
        if path then
            if not e.walked then e.walked = T._walkPath(T.PathAhead(path, px, py, 1.0), pz) end
            return { state = "hold", reason = "boarding the " .. r.name .. " through the gangway" }
        end
        if mv == "off" and not deck then gx, gy = T.Through(px, py, gx, gy, T.cfg.BOARD_THROUGH_YD) end
        if not e.walked then e.walked = T._walkStraight(gx, gy, gz) end
        return { state = "hold", reason = "boarding the " .. r.name }
    end

    if e.phase == "ride" then
        local rideMax = kc(r, "RIDE_MAX_SECS")
        if (now - e.rideAt) > rideMax then
            return fail(self, e, ("on the %s for %d min and it never arrived."):format(
                r.name, math.max(1, math.floor(rideMax / 60))))
        end
        -- Off it: more than OFF_YD from its origin, or below where we stood
        -- on it -- both read against the transport when we can (a zeppelin
        -- climbs and sinks with us aboard), but never against a reading over
        -- IGNORE_YD away (not the one we are on); else below where we boarded
        -- (not on the far map: it descends). FELL_TICKS running, not one.
        local off
        local dt = tx and d2(px, py, tx, ty)
        local mvR = T._moverState()
        if mvR ~= nil then
            -- The mover, when readable, is the only judge. Skywatcher Plateau's airship,
            -- 2026-12-01: 10 yd from an origin read off the airship's big frame passed OFF_YD
            -- with the mover on, "fell off" sent us back to approach, and that walk took the
            -- character off the deck in mid-air.
            off = mvR == "off"
        elseif dt and dt <= T.cfg.IGNORE_YD then
            off = dt > T.cfg.OFF_YD or (e.deckOff ~= nil and pz < tz + e.deckOff - T.cfg.FELL_YD)
        elseif e.deckZ then
            off = pz < e.deckZ - T.cfg.FELL_YD and not farMap
        end
        e.offTicks = off and ((e.offTicks or 0) + 1) or 0
        if e.offTicks >= T.cfg.FELL_TICKS then
            e.offTicks = 0
            return missed(self, e, "fell off")
        end
        -- No ui maps for that end: the dock is the only test there is.
        local there = onTo or not hasAny(to.maps)
        -- The map changes MID-FLIGHT (measured: 1420 two minutes before the
        -- dock), so "there" alone is not arrival: it has to have stopped --
        -- at its known dock when we have one, anywhere still otherwise.
        local stopped
        if to.dock then stopped = T._docked(e, to.dock, tx, ty, tz, now, kc(r, "DOCK_YD"), kc(r, "STILL_SECS"))
        else stopped = T._stopped(e, tx, ty, tz, now) end
        if there and stopped then
            e.phase, e.exitAt, e.exitGoal, e.walked = "exit", now, nil, false
            e.exitT = tx and { x = tx, y = ty, z = tz } or nil
            AA.Log:Debug(LOG, "the %s has docked at the far end, getting off.", r.name)
            if not to.dock and tx then
                AA.Log:Debug(LOG, "learned: the %s docks at (%.2f, %.2f, %.2f) on map %s.",
                    r.name, tx, ty, tz, tostring(map))
            end
        else
            return { state = "hold", reason = there and "arrived -- waiting for it to stop"
                                                     or ("riding the %s"):format(r.name) }
        end
    end

    if e.phase == "exit" then
        -- AFTER A PAUSE OR A STOP (re-review N2): never re-walk blindly. Still
        -- at its dock (the dock half of T._docked: within DOCK_YD of the far
        -- dock, or of where it stood when we began to step off) -> walk off;
        -- else it has left with us aboard -> back to ride, where the docked /
        -- stillness test runs again before the next attempt.
        if e.recheckDock then
            e.recheckDock = nil
            local dk = to.dock or e.exitT
            if not (tx and dk and d3(dk, tx, ty, tz) <= kc(r, "DOCK_YD")) then
                T._stop()
                e.phase, e.exitAt, e.walked = "ride", nil, false
                e.viaWalked, e.viaDone, e.lane, e.laneI = nil, nil, nil, nil
                e.stillSince, e.lastT, e.stopSince, e.lastS = nil, nil, nil, nil
                AA.Log:Debug(LOG, "the %s is not at the dock any more, riding on.", r.name)
                return { state = "hold", reason = ("riding the %s"):format(r.name) }
            end
        end
        -- IT MOVES, WE STAND STILL (owner, 2026-12-01: "when the boat is moving the bot should not
        -- be moving"). Still on it and it has left where it stood when we began to step off: stop
        -- now and ride on. The walk is in world points, so on a moving deck they slide across it --
        -- Auberdine, 2026-12-01: up the stairs, then off the side into the sea.
        if tx and e.exitT and T._moverState() == "on" and d3(e.exitT, tx, ty, tz) > T.cfg.EXIT_MOVED_YD then
            T._stop()
            e.phase, e.exitAt, e.walked, e.exitGoal, e.exitThrough = "ride", nil, false, nil, nil
            e.viaWalked, e.viaDone, e.viaX, e.viaY, e.lane, e.laneI = nil, nil, nil, nil, nil, nil
            e.stillSince, e.lastT, e.stopSince, e.lastS = nil, nil, nil, nil
            AA.Log:Info(LOG, "the %s moved off with us still aboard: standing still, riding on.", r.name)
            return { state = "hold", reason = ("riding the %s"):format(r.name) }
        end
        if (now - e.exitAt) > T.cfg.EXIT_SECS then
            return fail(self, e, ("could not get off the %s in %ds."):format(r.name, T.cfg.EXIT_SECS))
        end
        local g = to.exit or e.exitGoal
        -- No measured exit: the point in front of the gangway, never the nearest walkable point to
        -- where we stand on the deck -- that lies under the deck (Undercity, 2026-12-01: it walked
        -- back on, then timed out in the gap).
        if not g then
            local path = T.DeckPath(r, tx, ty, trot, to.wait, to)
            if path then
                e.exitGoal = { x = path[1][1], y = path[1][2], z = pz }
                g = e.exitGoal
                sayOnce("exit:" .. tostring(r.routeId) .. ":" .. tostring(to.label),
                    "derived exit spot for the %s (route %s, %s): (%.2f, %.2f, %.2f), in front of the gangway, unmeasured.",
                    r.name, tostring(r.routeId), tostring(to.label), g.x, g.y, g.z)
            end
        end
        if not g and isBoat(r) and to.dock then
            -- A boat: the nearest ground to the far dock that is above the water.
            local s = e.exitLand or landSearch(e, "exitLand", to.dock, T.cfg.LAND_YD, to.map, now)
            if not landDone(s, now) then return { state = "hold", reason = "finding the pier" } end
            if not s.best then
                return fail(self, e, ("arrived on the %s but found no ground above the water within %d yd "
                    .. "of the dock."):format(r.name, T.cfg.LAND_YD))
            end
            e.exitGoal, g = s.best, s.best
            sayOnce("exit:" .. tostring(r.routeId) .. ":" .. tostring(to.label),
                "derived exit spot for the %s (route %s, %s): (%.2f, %.2f, %.2f), unmeasured.",
                r.name, tostring(r.routeId), tostring(to.label), g.x, g.y, g.z)
        end
        if not g then
            if not e.asked then
                e.asked = true
                T._snapNear(px, py, pz, function(p)
                    if type(p) == "table" and type(p.x) == "number" then
                        e.exitGoal = p
                        sayOnce("exit:" .. tostring(r.routeId) .. ":" .. tostring(to.label),
                            "derived exit spot for the %s (route %s, %s): (%.2f, %.2f, %.2f), unmeasured.",
                            r.name, tostring(r.routeId), tostring(to.label), p.x, p.y, tonumber(p.z) or 0)
                    else e.exitFailed = true end
                end, nil, to.map)
            end
            if e.exitFailed then
                return fail(self, e, ("arrived on the %s but found no ground to step off onto."):format(r.name))
            end
            g = e.exitGoal
            if not g then return { state = "hold", reason = "finding the platform" } end
        end
        -- At the spot but the mover still reads on (a derived spot under the deck -- Grom'gol,
        -- 2026-12-01: "off" was said a step before the character left the deck): walk on THROUGH
        -- it, once, the way we came.
        local atGoal = d2(px, py, g.x, g.y) <= T.cfg.EXIT_YD and math.abs(pz - (g.z or pz)) < 3
        if atGoal and T._moverState() == "on" then
            if not e.exitThrough then
                local fx, fy = e.viaX or px, e.viaY or py
                local gx2, gy2 = T.Through(fx, fy, g.x, g.y, T.cfg.BOARD_THROUGH_YD)
                e.exitThrough = { x = gx2, y = gy2, z = g.z }
                T._walkStraight(gx2, gy2, g.z)
            end
            return { state = "hold", reason = "stepping off the " .. r.name }
        end
        if atGoal then
            T._stop()
            self._e = nil
            AA.Log:Info(LOG, "off the %s at (%.1f, %.1f, %.1f).", r.name, px, py, pz)
            return { state = "done" }
        end
        -- Off by the gangway: from anywhere else on the deck, first to the boarding spot. The deck
        -- is not on the navmesh and a straight line across a zeppelin's deck runs into the
        -- stairwell hatch in its middle (owner, 2026-12-01, Grom'gol: "it has to walk around
        -- the stairs roof").
        if not e.viaDone and T._moverState() == "on" then
            local path = T.DeckPath(r, tx, ty, trot, to.exit or to.wait, to)
            if not path and isBoat(r) then
                -- A boat's lane, ONE POINT AT A TIME and fixed where it was first laid: handed to
                -- Steering as a path, the lane's start beside the hull was skipped and the walk
                -- aimed straight at its far end, into the stairs (Southshore, 2026-12-01, twice).
                -- A one-point walk cannot be skipped.
                if not e.lane then
                    local l = T.BoatLane(px, py, g, tx, ty, trot)
                    if l then e.lane, e.laneI = { l[2], l[1] }, 1 end
                end
                local lane = e.lane
                if lane then
                    while e.laneI < #lane and d2(px, py, lane[e.laneI][1], lane[e.laneI][2]) <= T.cfg.LANE_STEP_YD do
                        e.laneI, e.viaWalked = e.laneI + 1, nil
                    end
                    local q = lane[e.laneI]
                    e.viaX, e.viaY = lane[1][1], lane[1][2]
                    if d2(px, py, lane[#lane][1], lane[#lane][2]) > T.cfg.DECK_YD then
                        if not e.viaWalked then e.viaWalked = T._walkStraight(q[1], q[2], pz) end
                        return { state = "hold", reason = "off the " .. r.name .. " along its deck lane" }
                    end
                    if e.viaWalked then T._stop() end
                    e.viaDone = true
                end
            end
            if e.viaDone then
                -- the lane is walked: on to the pier below
            elseif path then
                -- Out the way we came in: deck -> gap -> square in front of it.
                local out = {}
                for i = #path, 1, -1 do out[#out + 1] = path[i] end
                local front = out[#out]
                e.viaX, e.viaY = out[#out - 1][1], out[#out - 1][2]
                if d2(px, py, front[1], front[2]) > T.cfg.DECK_YD then
                    if not e.viaWalked then
                        -- Across the deck to the path first, round whatever stands between.
                        local ahead = T.PathAhead(out, px, py, 1.0)
                        local pre = T._moverState() == "on" and ahead[1]
                            and T._deckRoute(r, tx, ty, trot, px, py, ahead[1][1], ahead[1][2]) or nil
                        if pre then
                            for i = #pre, 1, -1 do table.insert(ahead, 1, pre[i]) end
                            AA.Log:Debug(LOG, "across the %s's deck by %d corners.", r.name, #pre)
                        end
                        e.viaWalked = T._walkPath(ahead, pz)
                    end
                    return { state = "hold", reason = "off the " .. r.name .. " through the gangway" }
                end
            else
                local vx, vy
                if to.deck then vx, vy = to.deck.x, to.deck.y else vx, vy = T.DeckPoint(r, tx, ty, trot) end
                e.viaX, e.viaY = vx, vy
                if vx and d2(px, py, vx, vy) > T.cfg.DECK_YD then
                    if not e.viaWalked then e.viaWalked = T._walkStraight(vx, vy, pz) end
                    return { state = "hold", reason = "to the " .. r.name .. "'s gangway" }
                end
            end
            if e.viaWalked then T._stop() end
            e.viaDone = true
        end
        if not e.walked then e.walked = T._walkStraight(g.x, g.y, g.z) end
        return { state = "hold", reason = "getting off the " .. r.name }
    end

    return { state = "hold", reason = "transport" }
end

function T:Init()
    pcall(T._routes)
    AA.Log:Debug(LOG, "ready (%d routes)", #(T.ROUTES or {}))
end

T.Build()
AA.Transport = T
if AA.systems then table.insert(AA.systems, T) end
return T
