-- aa/systems/nav.lua
-- AANav for V2: a purpose-built shim, not a port of V1's client.
--
-- === THE ONE SEAM ========================================================
--
-- The engine's whole movement stack bottoms out in a single call (utils/nav.lua:157):
--
--     path = GenerateLocalPath(mapId, sx, sy, sz, ex, ey, ez, nil, smooth)
--     path = path or { {x=sx,y=sy,z=sz}, {x=ex,y=ey,z=ez} }   -- straight line
--
-- and everything above it -- AA.Engine.path -> AA.Engine.MovePath -> MoveTo, the bgbot
-- loop, rotation movement -- is already written and working. So we replace that
-- ONE function and the entire engine navigates on AANav with no edits to
-- the engine's code. This is what V1's _AANavBridge did (MD/07-navigation/nav.md
-- [NAV-11.7]), and it is why the nav server exists at all: [NAV-2] says
-- outright that it "replaces NilName's opaque GenerateLocalPath".
--
-- The shim is installed into the engine ENVIRONMENT ONLY. LNENV inherits
-- GenerateLocalPath from _G (rawget(LNENV,...) is nil), so assigning it here
-- shadows it for the engine and leaves the client's global untouched -- the same
-- rule taint.lua states in capitals about never installing over _G.
--
-- === WHY /session/start AND NOT /next ====================================
--
-- /next reads like the better match for the engine -- it is documented as
-- "continuous re-pathing" ([NAV-4.2]) and the engine re-asks every tick. It was the
-- first choice here for exactly that reason, and it was WRONG:
--
--   POST /health         -> 200 {"status":"ok","build_version":"v2.6.15",...}
--   POST /session/start  -> 200 {"code":"invalid_pos", ...}   (a real answer)
--   POST /next           -> HANGS. 40s timeout, no response.
--
-- Measured against the live server from inside the game AND from PowerShell
-- outside it, so it is the server, not our HTTP. /next is dead on v2.6.15; the
-- session API is what the docs call "the current path" ([NAV-4.1]) and it is
-- what answers.
--
-- We use only /session/start per re-path and end the session afterwards. The
-- full corridor protocol (/advance with consumed_index) assumes a client that
-- owns and walks the corridor; the engine owns its own movement and just wants a
-- path from where it is standing. Sessions are not free -- /health reports a
-- live count -- so every one we open is closed.
--
-- === WHY IT MAY RETURN nil ===============================================
--
-- GenerateLocalPath is SYNCHRONOUS and HTTP is not. So this keeps an async
-- cache: a call returns the cached path for the current destination and fires a
-- refresh when that goes stale. With nothing cached it returns nil, and the engine
-- straight-lines for that tick -- which is a better failure than blocking the
-- client, and better than V1's bridge, which returned empty paths with no
-- fallback at all.
local Host, AA = ...

local http = Host and Host.HTTP
local json = Host and Host.Utils and Host.Utils.JSON

local Nav = {
    _url = nil,
    _online = false,
    _build = nil,
    _cache = nil,        -- { key, points, at, target = {x,y,z} }
    _inflight = false,
    _inflightAt = 0,
    _backoffUntil = 0,
    _fails = 0,
    _stats = { hits = 0, misses = 0, requests = 0, errors = 0 },
}

local FALLBACK_HOST, FALLBACK_PORT = "127.0.0.1", 9920

-- A request that never calls back would wedge _inflight forever.
local REQUEST_TIMEOUT = 5
-- How long a cached path stays usable. The engine re-asks every tick; refreshing on
-- roughly a human reaction time keeps the corridor current without a request
-- per frame.
local PATH_TTL = 1.5
-- PathFor serves a cached corridor only while the player is within this many
-- yards of where it was requested (running at 7 yd/s through a ~2 s reply is
-- ~14 yd). See the note in PathFor.
local CACHE_START_MAX = 20
-- How long to hold off after the server says a map's tiles are still loading.
-- Long enough that we are not re-asking many times a second, short enough that
-- we start moving promptly once the load lands. See the `loading` branch below.
local LOADING_BACKOFF = 2.0
-- Re-path when the destination moves more than this (yards, squared below).
local TARGET_MOVED = 3
-- Circuit breaker. The engine calls this at tick rate; without a backoff a dead
-- server means a request every 0.1s forever.
local BACKOFF_BASE, BACKOFF_MAX = 2, 30

-- === WHERE THE NAV ADDRESS LIVES ==========================================
--
-- ONE account-wide file, config/nav.aa (encrypted, in this flavour's tree), set
-- from Settings > Travel > Nav server. It is deliberately NOT per character: the
-- server belongs to the machine, and a per-character key made every alt retype
-- it. It is NOT a global either: a global is readable with `/dump AANAV_HOST`
-- and no engine access at all, which handed over the server's address.
--
-- LEGACY IMPORT. Older _config.lua files still publish _G.AANAV_HOST / _G.AANAV_PORT
-- (re-run on every /reload). While the file has never been written they are
-- taken once, stored, and cleared on every path they can be found on. After that
-- the file wins and a republished global is only scrubbed, so a user who clears
-- the boxes to get the default back is not undone by an old _config.lua.
-- SecureFile stores nav.aa beside this name. Built per call: AA.ROOT may not exist yet at load.
local function ADDR_PATH() return tostring(AA.ROOT or "") .. "config/nav.json" end
local _addr          -- { host=, port=, imported=true } once loaded; nil = not read yet

local function legacyGlobal(name, keep)
    local v
    do
        local ok, fromEnv = pcall(function()
            local env = getfenv(1)
            return env and env[name]
        end)
        if ok then v = fromEnv end
    end
    if v == nil or keep then return v end
    -- Each clear is guarded: the env may be a proxy that refuses writes, and a scrub
    -- must never throw inside a caller.
    if Host and Host.ClearGlobal then pcall(Host.ClearGlobal, name) end
    pcall(function()
        local env = getfenv(1)
        if env then env[name] = nil end
    end)
    return v
end

-- nil from the file is a QUESTION: "missing" means nothing was ever saved, but
-- "unreadable" means one exists and could not be decoded, and must not be
-- replaced by an import or defaults behind the user's back.
local function loadAddr()
    if _addr then return _addr end
    local SF = AA.SecureFile
    if not (SF and SF.Read) then return nil end
    local t, why = SF.Read(ADDR_PATH())
    if type(t) == "table" then
        _addr = { host = t.host, port = t.port, imported = t.imported and true or false }
    elseif why == "missing" then
        _addr = { imported = false }
    else
        return nil   -- unreadable: use defaults this call, retry next call
    end
    return _addr
end

local function saveAddr()
    local SF = AA.SecureFile
    if not (SF and SF.Write and _addr) then return false end
    return SF.Write(ADDR_PATH(), { host = _addr.host, port = _addr.port, imported = _addr.imported })
end

local function nonEmpty(v)
    if v ~= nil and v ~= "" then return tostring(v) end
    return nil
end

-- Take a legacy global once, and always scrub it. Stored before scrubbed.
local function importLegacy(a)
    local h, p = legacyGlobal("AANAV_HOST", true), legacyGlobal("AANAV_PORT", true)
    if h == nil and p == nil then return end
    if not a.imported then
        a.host, a.port, a.imported = nonEmpty(h), nonEmpty(p), true
        if not saveAddr() then return end   -- keep the globals if it did not stick
    end
    legacyGlobal("AANAV_HOST"); legacyGlobal("AANAV_PORT")
end

-- The saved address as typed (nil when unset), for the Settings boxes.
function Nav:GetAddress()
    local a = loadAddr()
    if not a then return nil, nil end
    return nonEmpty(a.host), nonEmpty(a.port)
end

-- Settings > Travel > Nav server Save. Empty strings clear a value (default again).
-- Returns false when it could not be written.
function Nav:SetAddress(host, port)
    local a = loadAddr()
    if not a then a = { imported = true }; _addr = a end
    a.host, a.port, a.imported = nonEmpty(host), nonEmpty(port), true
    local ok = saveAddr()
    self:AddressChanged()
    return ok
end

-- THE one resolver (the License panel and Settings call through it).
-- Read LATE and never cached beyond the file's own value: this can run before
-- the file layer is up, and then it must answer the fallback, not remember it.
function Nav:Resolve()
    local a = loadAddr()
    if a then importLegacy(a) end
    -- _hostIsDefault: nothing set the host, so the fallback is in use (the
    -- Settings > Travel block says "not set" rather than show it as a real address).
    local host, port = a and nonEmpty(a.host), a and nonEmpty(a.port)
    self._hostIsDefault, self._portIsDefault = host == nil, port == nil
    return host or tostring(FALLBACK_HOST), port or tostring(FALLBACK_PORT)
end

-- The address was changed in Settings: forget what we knew about the old server so
-- the first request to the new one is not held back by its backoff or judged by
-- its health. (A session open on the old server is not ended -- that request would
-- go to the new address; the old server expires it itself.)
function Nav:AddressChanged()
    self._fails, self._backoffUntil = 0, 0
    self._online, self._flavourMismatch = false, false
    if self.CheckHealth then pcall(self.CheckHealth, self) end
end

-- RESOLVED FRESH EVERY CALL, never cached.
--
-- NilName auto-executes _-prefixed files in scripts\ and _autoazerothV2.lua
-- sorts BEFORE _config.lua, so at boot _G.AANAV_HOST is guaranteed nil. Caching
-- the first answer pinned the URL to the 127.0.0.1 fallback for the whole
-- session even though _config.lua sets 192.168.4.182 moments later -- measured
-- exactly that. The License panel already had this lesson written on it ("read
-- LATE, never cached at load time") and this file ignored it.
--
-- The cost is three table reads on a path that runs at most once per cache miss.
function Nav:Url()
    local host, port = self:Resolve()
    -- Daemonic (caps.httpsOnly): dmc.InetRequest is HTTPS on 443 ONLY -- measured
    -- 2026-11-28, host:port and http:// both fail -- so the port is dropped on
    -- purpose; a self-hosted server needs the AANav Manager's HTTPS proxy.
    -- Port 443 is the hosted server behind Cloudflare (nav.autoazeroth.com,
    -- 2026-10-30), which answers plain http with a redirect the client does
    -- not follow; everything else is plain http://host:port.
    local caps = (AA.Host and AA.Host.caps) or {}
    if caps.httpsOnly or tostring(port) == "443" then
        return "https://" .. host
    end
    return ("http://%s:%s"):format(host, port)
end

-- === WHICH GAME ARE WE ASKING ABOUT? =====================================
--
-- Owner: "we need to tell the nav what flavor wow we are playing so it knows
-- what mmaps to read etc".
--
-- MAP IDS COLLIDE ACROSS FLAVOURS. Map 0 is Azeroth on retail and on Classic,
-- and the meshes are entirely different worlds. A request that does not say
-- which game it is for can be answered from the wrong one -- and that failure
-- is silent: the route comes back well-formed and walks the character into
-- geometry that is not there.
--
-- So every request carries the flavour, and the server refuses anything that is
-- not its own with `flavour_mismatch` (HTTP 409) rather than guessing.
--
-- NOT CACHED AT LOAD, for the same reason Url() is not: this file can load
-- before AA.Flavour exists. Read late, every time; it is a memoised table read
-- on the far side.
--
-- Returns nil when the flavour cannot be determined, and the field is then
-- OMITTED rather than sent as "unknown" or defaulted to retail. An omitted
-- flavour is served as before (the server counts it), whereas a wrong one would
-- be refused -- and on an unrecognised client, being served is the better
-- failure than being locked out of navigation entirely.
function Nav:Flavour()
    local F = AA.Flavour
    if not (F and F.Get) then return nil end
    local ok, f = pcall(function() return F:Get() end)
    if not ok or type(f) ~= "string" or f == "" then return nil end
    return f
end

-- Add the flavour to a request table, in place. Centralised so a new endpoint
-- cannot quietly forget it.
function Nav:_stamp(body)
    local f = self:Flavour()
    if f then body.flavour = f end
    return body
end

-- === THE /session/start TUNING KNOBS =====================================
--
-- Sent as `config` on /session/start, snake_case. NOT read by /next -- that is
-- a separate, simpler code path on the server that calls neither the full-path
-- computation nor the densifier. We never call /next (see the note at the top
-- of this file), so that distinction costs us nothing, but it is why a GUI
-- driving movement through /next would see these settings do nothing.
--
-- FIXED FOR THE LIFE OF A SESSION. /session/replan reuses whatever
-- /session/start was given, so a slider moved mid-path takes effect on the
-- NEXT route, not this one. We open one session per re-path and end it
-- immediately after, so in practice every route already picks up the current
-- values -- there is nothing to invalidate.
--
-- Defaults match the server's own, so a fresh install behaves identically
-- whether or not it sends these at all.
-- === AN UNSET KNOB IS OMITTED, NOT DEFAULTED =============================
--
-- We send a knob ONLY when the user has actually set one. An unset knob is
-- left out of the request entirely and the server applies its own default.
--
-- This is not tidiness, it is the fix for the bug that motivated the whole
-- change. The old code hardcoded `roadWeight = 5.0` on every request, and
-- because the server never read that spelling, nobody ever experienced it.
-- Measured on the live server (classic_beta, identical start/target), sending
-- road_weight EXPLICITLY is not the same as omitting it:
--
--   field omitted          5 waypoints, 146.60 yd
--   road_weight = 1.0      5 waypoints, 146.60 yd   <- matches omitted
--   road_weight = 2.0      5 waypoints, 147.26 yd
--   road_weight = 5.0      6 waypoints, 151.85 yd
--   road_weight = 0.0      7 waypoints, 141.96 yd
--
-- So the server's default is ~1.0, and simply fixing the spelling while
-- keeping 5.0 would have silently re-pathed every user toward roads. Omitting
-- reproduces today's behaviour exactly, and means a client-side "default" can
-- never drift away from the server's the way that one did.
--
-- `default` below is therefore the value the GUI SHOWS for an unset knob, not
-- a value that is ever transmitted.
--
-- CORRECTED 2026-09-29. `shown` and `max` must be the SERVER'S, or the GUI
-- displays a number the server is not using. They had drifted: road_weight
-- showed 1.0 against the server's 0.8 (json_protocol.h kRoadWeightDefault)
-- and allowed 1000 against its clamp of 10; spacing showed 5.0 against 2.0
-- (kSpacingYardsDefault). Cosmetic only because an unset knob is omitted --
-- but the whole point of `shown` is to be the number actually in use.
-- edge_caution is unclamped server-side; 20 is the GUI's cap, so the value we
-- send can never be one the slider could not have produced.
local TUNING = {
    -- key in AA.Config          wire name        shown   min    max
    -- A cost multiplier on off-road ground (road_bias.cpp: ground 1+w/2,
    -- grass 1+w). Higher = sticks to roads harder. 0 = roads ignored, AND
    -- road-band centring switched off (session_cache.cpp only centres on a
    -- road when this is > 0).
    { "nav.road_weight",         "road_weight",     2.0,   0.0,    10.0 },   -- server default 0.8 -> 2.0 on 2026-10-06
    { "nav.edge_caution",        "edge_caution",    3.0,   0.0,    20.0 },
    -- PERCENT, not a toggle. 0 = waypoints sit exactly on the Detour funnel
    -- path (guaranteed inside the navmesh corridor, most angular); 100 = full
    -- Catmull-Rom curve; between = blend. The server's safety gates -- indoor,
    -- short paths, narrow corridors, shallow turns, line-of-sight on the final
    -- position -- apply at ANY non-zero value and are not scaled by it, so
    -- asking for 100 in a doorway still will not curve into the frame.
    { "nav.smooth",              "smooth",          0,     0,     100 },
    -- Max yards between consecutive waypoints. Lower is smoother and much
    -- larger: 1.0 on a 1200 yd route is ~1200 waypoints. The server CLAMPS
    -- rather than rejects, so a bad value degrades instead of failing.
    { "nav.spacing",             "spacing",         2.0,   1.0,   50.0 },
}

-- Clamp here as well as on the server, so the value we DISPLAY and the value
-- we SEND agree. Relying on the echo alone would show the user their own bad
-- number until the first response came back.
function Nav:_tuning()
    if not (AA.Config and AA.Config.Get) then return nil end
    local cfg, any = {}, false
    for i = 1, #TUNING do
        local key, wire, _, lo, hi = TUNING[i][1], TUNING[i][2],
            TUNING[i][3], TUNING[i][4], TUNING[i][5]
        -- Read with NO default, so "unset" is distinguishable from "set to the
        -- value that happens to be our default". A config read that throws is
        -- treated as unset for the same reason: the server's own default is a
        -- better answer than a number we invented.
        local ok, got = pcall(AA.Config.Get, AA.Config, key)
        local v = ok and tonumber(got) or nil
        if v then
            if v < lo then v = lo elseif v > hi then v = hi end
            cfg[wire] = v
            any = true
        end
    end
    -- A ghost takes the shortest way back. Owner, 2026-10-06: "when we are dead
    -- and running back to our corpse, dont need to follow roads, take shortest
    -- path". Roads exist to keep a LIVING character out of mob camps, and a
    -- ghost cannot be attacked. 0 is the server's "roads ignored, centring
    -- off" (see TUNING above), and it overrides the user's own setting for
    -- exactly as long as the character is dead.
    --
    -- Decided HERE, not by an option threaded down from Recovery, so every
    -- route asked for while dead gets it -- the corpse run, the spirit healer
    -- walk, a re-path after a stall -- and there is no flag left set if
    -- Recovery is interrupted. Unreadable reads as alive: roads as usual.
    -- A RETREAT RUNS TO THE ROAD AND ALONG IT. Owner, 2026-10-07, after a
    -- retreat that crossed open ground in 40 yd hops and was caught: "it
    -- should run to road and run along the road until we are out of combat".
    -- For exactly as long as AA.Fleeing:IsFleeing() every route asks for at
    -- least FLEE_ROAD_WEIGHT -- on the REQUEST only, never written to the
    -- user's setting, and a user who already asks for more keeps it. Decided
    -- here for the same reason as the ghost below: every route asked for
    -- during the run gets it (the first, a re-plan, a stuck recovery) and
    -- there is no flag left set if the retreat is interrupted. The ghost rule
    -- comes second and wins: a character that died mid-retreat is a ghost.
    if self:_fleeRun() and (cfg.road_weight or 0) < Nav.FLEE_ROAD_WEIGHT then
        cfg.road_weight = Nav.FLEE_ROAD_WEIGHT
        any = true
    end
    if self:_deadRun() then
        cfg.road_weight = 0
        any = true
    end
    -- THE ROUTE IS CHECKED AGAINST THE GROUND IT IS WALKED OVER. AANav v2.6.42+
    -- takes `grade_check`: it reads the surface along the returned path every
    -- half yard and plans round any 2 yd stretch steeper than its uphill limit
    -- (measured over 26 real legs: 88 such stretches -> 17, +1.0% length; the
    -- stuck spots at Darkshore (6697,-47) and Westfall (-10493,1176) are gone).
    -- Classic only -- retail's profile has no uphill limit to check against --
    -- and an older server ignores the field. `nav.slope_max` is deliberately
    -- NOT sent as `max_climb`: the same measurement found the check works
    -- worse under a lowered limit (searches abandoned, one 164 yd leg grew to
    -- 431). nav.grade_check = false switches it off; nothing else does.
    if Nav._gradeCheckOn() then
        cfg.grade_check = true
        any = true
    end
    -- KEEP AWAY FROM WALLS AND OBJECTS. AANav v2.6.46+ takes `wall_clearance`
    -- (yards, clamped to 3.0 server-side): routes stay that far from walls,
    -- posts, signs and other obstacles. Sent on EVERY flavour -- a server that
    -- does not know the key ignores it -- and only when > 0 (0 = off).
    local wall = Nav._wallClearance()
    if wall > 0 then
        cfg.wall_clearance = wall
        any = true
    end
    -- KEEP OFF ROAD EDGES (`road_clearance`, yards, server clamp 3.0) and WALK
    -- THE MIDDLE OF NARROW THINGS (`centre_width`, yards, server clamp 12; the
    -- server only acts on it with wall_clearance > 0, so it is not sent
    -- without). Every flavour, only when > 0.
    local road = Nav._roadClearance()
    if road > 0 then
        cfg.road_clearance = road
        any = true
    end
    local centre = wall > 0 and Nav._centreWidth() or 0
    if centre > 0 then
        cfg.centre_width = centre
        any = true
    end
    -- ROUTE POINTS ON THE GROUND. AANav v2.6.47+ takes `snap_z` (boolean): it
    -- gives every waypoint its true ground height instead of one interpolated
    -- between corners (testers saw points floating over dips and sunk into
    -- hills). Every flavour; only ever sent as true -- off is the key absent.
    if Nav._snapZOn() then
        cfg.snap_z = true
        any = true
    end
    -- ROUTE ON GRID TILES (developer toggle, classic_beta only). The server's
    -- `grid_route` (boolean) asks for the tile router; absent / false = the
    -- Detour planner exactly as before. Only ever sent as true, and never on
    -- retail (see Nav._gridRouteOn: a nil or unreadable value is OFF).
    if Nav._gridRouteOn() then
        cfg.grid_route = true
        any = true
    end
    -- WHO IS WALKING. AANav v2.6.73+ takes `journey_id` (a short opaque string)
    -- and mixes it into the route seed, so bots behind ONE public address that
    -- walk to the same place each get their own corridor instead of sharing
    -- one. A hash of the character GUID, never the GUID; an older server
    -- ignores it. Not sent when the GUID is not readable yet (nil = "not known
    -- yet", the server then falls back to the address alone). Sent only
    -- alongside another knob: it changes nothing on its own.
    if any then
        local jid = Nav._journeyId()
        if jid then cfg.journey_id = jid end
    end
    -- No config object at all rather than an empty one -- identical to what
    -- the client sent before any of this existed.
    if not any then return nil end
    return cfg
end

-- Two 31-bit-safe rolling hashes of the character GUID, as 16 hex digits.
-- Pure arithmetic (no bit library), stable across sessions, cached once read.
function Nav._journeyId()
    if Nav._journeyIdCache then return Nav._journeyIdCache end
    local guid
    pcall(function()
        local g = UnitGUID and UnitGUID("player")
        if AA.Unwrap then g = AA.Unwrap(g) end
        guid = g
    end)
    if type(guid) ~= "string" or guid == "" then return nil end
    local h1, h2 = 5381, 52711
    for i = 1, #guid do
        local b = guid:byte(i)
        h1 = (h1 * 131 + b) % 4294967291
        h2 = (h2 * 137 + b + i) % 4294967279
    end
    Nav._journeyIdCache = string.format("%08x%08x", h1, h2)
    return Nav._journeyIdCache
end

Nav.FLEE_ROAD_WEIGHT = 6

-- === STEEP-CLIMB RETRY (issue 6) ============================================
-- classic_beta: the server refuses uphill steeper than 44 deg, but its plan can
-- still cross a face the client cannot climb (-9139,-463,88 -> -9138,-484,97:
-- "ground ahead climbs 51 deg", stall, oscillate, destination struck). The
-- client does NOT send `max_climb` by default (see _tuning: measured worse).
-- Only after the character has STALLED TWICE on a too-steep climb near one spot
-- on the way to one destination is the next plan for that destination asked for
-- with max_climb = STEEP_RETRY_CLIMB; it lapses after STEEP_RETRY_TTL or when
-- the destination changes. Pure functions between the markers are unit-tested.
Nav.STEEP_RETRY_CLIMB = 39      -- server clamps 25..50; falls back to 44 if incomplete
Nav.STEEP_RETRY_TTL = 300       -- seconds the lowered limit stays armed
Nav.STEEP_RETRY_SPOT = 30       -- yd: stalls this close count as "the same place"
Nav.STEEP_RETRY_CLIMB2 = 30     -- second step: the first limit did not clear the face
Nav.STEEP_RETRY_ESCALATE = 4    -- stalls (counting from the first) before the second step
Nav.STEEP_RETRY_DEST = 10       -- yd: same destination
--[[STEEP_PURE_BEGIN]]
local function steepNear(ax, ay, bx, by, r)
    local dx, dy = ax - bx, ay - by
    return dx * dx + dy * dy <= r * r
end
-- A stall on a too-steep climb at (px,py) heading for dest. Returns the new state.
function Nav.SteepNote(state, dest, px, py, now)
    if not (dest and dest.x and dest.y and px and py and now) then return state end
    local R, D, TTL = Nav.STEEP_RETRY_SPOT, Nav.STEEP_RETRY_DEST, Nav.STEEP_RETRY_TTL
    if state and state.dx and steepNear(state.dx, state.dy, dest.x, dest.y, D)
       and (now - state.at) <= TTL and steepNear(state.sx, state.sy, px, py, R) then
        state.n = state.n + 1
        if state.n >= 2 and not state.armedAt then state.armedAt = now end
        return state
    end
    return { dx = dest.x, dy = dest.y, sx = px, sy = py, n = 1, at = now }
end
--[[SWIM_START_BEGIN]]
-- A SWIMMING character's route starts at the liquid SURFACE, not at its feet.
-- Live 2026-11-08 (Burning Blade cave pool, classic_beta): swimming at z 62.8 over
-- a basin whose floor poly is z 61.7 and whose water poly is z 64.8, /session/start
-- snapped the start to the floor poly -- an island once swimming is excluded -- and
-- answered a 1-waypoint partial "unknown" for every destination; the same ask from
-- z 64.8 was a complete 133 yd route. -> the z to send (sz unchanged when not
-- swimming, when the surface is unreadable, or when it is not above the feet).
function Nav.SwimStartZ(sz, swimming, surfaceZ, classic)
    if classic ~= true or swimming ~= true then return sz end
    if type(sz) ~= "number" or type(surfaceZ) ~= "number" then return sz end
    -- A surface far above is another body of water (a lake over a tunnel): not ours.
    if surfaceZ > sz and surfaceZ - sz <= 6 then return surfaceZ end
    return sz
end
--[[SWIM_START_END]]
-- The max_climb to send for a request to (ex,ey), or nil (send nothing extra).
function Nav.SteepLimit(state, ex, ey, now, classic)
    if classic ~= true or not (state and state.armedAt and ex and ey and now) then return nil end
    if (now - state.armedAt) > Nav.STEEP_RETRY_TTL then return nil end
    if not steepNear(state.dx, state.dy, ex, ey, Nav.STEEP_RETRY_DEST) then return nil end
    -- Issue 12 (Dun Morogh, 2026-11-05): armed at 39 and four more plans still led
    -- up the same 51 degree face, so a further stall lowers it again.
    if (state.n or 0) >= Nav.STEEP_RETRY_ESCALATE then return Nav.STEEP_RETRY_CLIMB2 end
    return Nav.STEEP_RETRY_CLIMB
end

-- === THE SERVER'S OWN "steep" MARK, ACTED ON BEFORE WALKING (2026-11-10) =====
-- GitHub #64 (Barrens wall) and #47 (Orgrimmar Valley of Wisdom). The response
-- marks each waypoint `area:"steep"` and carries `steep_remaining`. #64: the
-- first ask came back a complete 297 yd route whose first ~31 waypoints were
-- steep (to 52 deg); max_climb 30 gave 453 yd with none. The client only asked
-- for 30 after TWO stalls and kept re-sending the stalled route. #47: a PARTIAL
-- 6.7 yd stub, every waypoint steep, replanned for ever.
--   * leading steep waypoints + steep_remaining > 0 -> ask again at once with 30;
--   * 30 was already sent and the route still opens steep -> no route (the
--     existing no-route path strikes the target);
--   * a partial that is all steep AND climbs, or a stub under STEEP_STUB_YD far from
--     the target (either way it runs) -> no route; never walk the stub. The Valley
--     of Wisdom is reachable: this is about that dead-end stub, never the area.
--   * only steep UPHILL waypoints count toward the first and third rules (below).
-- Unreadable fields (no area, no steep_remaining) = today's behaviour.
Nav.STEEP_LEAD_MIN = 3        -- leading steep waypoints that make a route "opens steep"
Nav.STEEP_STUB_YD = 10        -- a partial shorter than this ...
Nav.STEEP_STUB_FAR_YD = 15    -- ... that ends this far from the target is a stub
-- DIRECTION (owner 2026-11-10: "a steep slope DOWN is fine, but a steep slope UP
-- defo not"): only a steep waypoint on a CLIMB counts. The climb is read from the
-- route's own z -- segment i -> i+1, the last waypoint uses i-1 -> i -- because the
-- server's per-waypoint `slope` is not a reliable sign (its pipeline writes both a
-- signed atan2 and an abs() value). A rise under STEEP_RISE_MIN yd is noise.
-- An unreadable z on either end, or a lone point, is UNKNOWN and counts as UPHILL:
-- a nil is a question, and the answer that fails toward the old behaviour is "up".
Nav.STEEP_RISE_MIN = 0.5
local function steepUp(points, i)
    local p = points[i]
    if type(p) ~= "table" or p.area ~= "steep" then return false end
    local a, b = points[i], points[i + 1]
    if not b then a, b = points[i - 1], points[i] end
    local za = type(a) == "table" and (tonumber(a.mesh_z) or tonumber(a.z)) or nil
    local zb = type(b) == "table" and (tonumber(b.mesh_z) or tonumber(b.z)) or nil
    if not (za and zb) then return true end
    return (zb - za) >= Nav.STEEP_RISE_MIN
end
-- The leading run of steep waypoints (it ends at the first non-steep one, whichever
-- way the steep ones run): returns how many of them climb, and the run's length.
local function steepLeading(points)
    local ups, run = 0, 0
    for i = 1, #points do
        if type(points[i]) == "table" and points[i].area == "steep" then
            run = run + 1
            if steepUp(points, i) then ups = ups + 1 end
        else break end
    end
    return ups, run
end
local function steepPathLen(points)
    local len = 0
    for i = 2, #points do
        local dx, dy = points[i].x - points[i - 1].x, points[i].y - points[i - 1].y
        len = len + (dx * dx + dy * dy) ^ 0.5
    end
    return len
end
-- points: toPoints() output. resp: the decoded answer. sentClimb: the max_climb
-- this ask carried (nil = none). dist: flat yards from start to target (nil =
-- unknown). Returns nil (walk it) | "retry" (ask again at STEEP_RETRY_CLIMB2)
-- | "refuse", why.
function Nav.SteepJudge(points, resp, sentClimb, classic, dist)
    if classic ~= true or type(points) ~= "table" or type(resp) ~= "table" or #points == 0 then
        return nil
    end
    local lead, run = steepLeading(points)
    if resp.partial then
        -- all steep AND it climbs somewhere; an all-steep partial that only descends
        -- is not refused for being steep (the short-stub rule below still may)
        if run == #points and lead > 0 then return "refuse", "partial route ends on a steep stub short of the target" end
        if type(dist) == "number" and dist > Nav.STEEP_STUB_FAR_YD
           and steepPathLen(points) < Nav.STEEP_STUB_YD then
            return "refuse", "partial stub shorter than " .. Nav.STEEP_STUB_YD .. " yd", "short"
        end
        return nil
    end
    if lead < Nav.STEEP_LEAD_MIN then return nil end
    if sentClimb == Nav.STEEP_RETRY_CLIMB2 then
        return "refuse", "still opens on steep ground at max_climb " .. Nav.STEEP_RETRY_CLIMB2
    end
    local rem = tonumber(resp.steep_remaining)
    if rem and rem > 0 then return "retry", "opens on steep ground" end
    return nil
end
-- Arm the lowest limit for this destination at once (the escalation a second and
-- fourth stall would have reached). Returns the new state.
function Nav.SteepArm(state, dest, px, py, now)
    local s = Nav.SteepNote(state, dest, px, py, now)
    if not s then return state end
    if (s.n or 0) < Nav.STEEP_RETRY_ESCALATE then s.n = Nav.STEEP_RETRY_ESCALATE end
    s.armedAt = now
    return s
end
--[[STEEP_PURE_END]]
Nav._steep = nil
function Nav:NoteSteepStall(dest, px, py)
    local classic = false
    pcall(function() classic = AA.Flavour and AA.Flavour:IsClassic() == true end)
    if not classic then return end
    Nav._steep = Nav.SteepNote(Nav._steep, dest, px, py, GetTime())
    if Nav._steep and Nav._steep.n == 2 then
        AA.Log:Debug("AANav", "stalled twice on a too-steep climb near (%.0f, %.0f): the next plan "
            .. "for (%.0f, %.0f) asks for max_climb %d.", px, py, dest.x, dest.y, Nav.STEEP_RETRY_CLIMB)
    elseif Nav._steep and Nav._steep.n == Nav.STEEP_RETRY_ESCALATE then
        AA.Log:Debug("AANav", "still stalling on that climb near (%.0f, %.0f): the next plan "
            .. "for (%.0f, %.0f) asks for max_climb %d.", px, py, dest.x, dest.y, Nav.STEEP_RETRY_CLIMB2)
    end
end

-- Ask the server to check the walked line for steep ground? Only an affirmative
-- "this is a classic client" turns it on; an unreadable flavour or a setting
-- explicitly false leaves the request exactly as it was before the field existed.
function Nav._gradeCheckOn()
    local F = AA.Flavour
    if not (F and F.IsClassic) then return false end
    local okF, classic = pcall(function() return F:IsClassic() end)
    if not (okF and classic == true) then return false end
    if AA.Config and AA.Config.Get then
        local okC, v = pcall(AA.Config.Get, AA.Config, "nav.grade_check")
        if okC and v == false then return false end
    end
    return true
end

-- A yards setting read as 0..max: `default` unset, a non-numeric stored value
-- reads as the default, a read that throws sends nothing (like every other
-- knob here), <= 0 / NaN is off.
local function yardsSetting(key, default, max)
    local v = default
    if AA.Config and AA.Config.Get then
        local ok, got = pcall(AA.Config.Get, AA.Config, key, v)
        if not ok then return 0 end
        got = tonumber(got)
        if got then v = got end
    end
    if v ~= v or v <= 0 then return 0 end
    if v > max then v = max end
    return v
end

-- nav.wall_clearance: yards, default 1.0, clamped 0..3 (the server's clamp).
Nav.WALL_CLEARANCE_DEFAULT = 1.0
Nav.WALL_CLEARANCE_MAX = 3.0
function Nav._wallClearance()
    return yardsSetting("nav.wall_clearance", Nav.WALL_CLEARANCE_DEFAULT, Nav.WALL_CLEARANCE_MAX)
end

-- nav.road_clearance: yards, default 2.0, clamped 0..3.
Nav.ROAD_CLEARANCE_DEFAULT = 2.0
Nav.ROAD_CLEARANCE_MAX = 3.0
function Nav._roadClearance()
    return yardsSetting("nav.road_clearance", Nav.ROAD_CLEARANCE_DEFAULT, Nav.ROAD_CLEARANCE_MAX)
end

-- nav.centre_width: yards, default 8, clamped 0..12.
Nav.CENTRE_WIDTH_DEFAULT = 8
Nav.CENTRE_WIDTH_MAX = 12
function Nav._centreWidth()
    return yardsSetting("nav.centre_width", Nav.CENTRE_WIDTH_DEFAULT, Nav.CENTRE_WIDTH_MAX)
end

-- nav.snap_z: boolean, default ON; only an explicit false turns it off. A read
-- that throws sends nothing, like every other knob here.
function Nav._snapZOn()
    if AA.Config and AA.Config.Get then
        local ok, v = pcall(AA.Config.Get, AA.Config, "nav.snap_z", true)
        if not ok then return false end
        if v == false then return false end
    end
    return true
end

-- nav.grid_route: developer boolean, default OFF, classic_beta ONLY. On only
-- when the flavour reads exactly "classic_beta" AND the setting reads exactly
-- true. A throw, a nil, a string, a number or a table all read OFF: a value that
-- cannot be read is a question, and the answer to "may I use the experimental
-- router?" is no. Retail never sends the key.
function Nav._gridRouteOn()
    local F = AA.Flavour
    if not (F and F.Get) then return false end
    local okF, flavour = pcall(F.Get, F)
    if not (okF and flavour == "classic_beta") then return false end
    if not (AA.Config and AA.Config.Get) then return false end
    local okC, v = pcall(AA.Config.Get, AA.Config, "nav.grid_route", false)
    return okC and v == true
end

-- The grid router's answer: "in use" is said ONCE per session and each
-- fallback reason ONCE per session (a new reason is said, a repeat is not).
-- Tolerant: every field may be missing (an older server echoes nothing), and a
-- malformed answer is silence, never an error. The echo is top-level
-- grid_route_ran / grid_route_reason; config.* is accepted as a fallback.
function Nav:_noteGridRoute(decoded, req)
    if type(req) ~= "table" or type(req.config) ~= "table" then return end
    if req.config.grid_route ~= true then return end
    if type(decoded) ~= "table" then return end
    local cfgT = type(decoded.config) == "table" and decoded.config or {}
    local function pick(k)
        local v = decoded[k]
        if v == nil then v = cfgT[k] end
        return v
    end
    local ran = pick("grid_route_ran")
    local reason = pick("grid_route_reason")
    if ran == true then
        if not Nav._gridRanSaid then
            Nav._gridRanSaid = true
            AA.Log:Info("AANav", "grid route in use for this session.")
        end
        return
    end
    if type(reason) ~= "string" or reason == "" then
        reason = (cfgT.grid_route == true or decoded.grid_route == true)
            and "no_reason_given" or "not_echoed"
    end
    Nav._gridReasonSeen = Nav._gridReasonSeen or {}
    if Nav._gridReasonSeen[reason] then return end
    Nav._gridReasonSeen[reason] = true
    AA.Log:Warn("AANav", "grid route not used, Detour planned instead (%s).", reason)
end

-- A server that honours a knob echoes config.<key> (only when in force); an
-- older one ignores the key and echoes nothing. ONE Warn per session covers
-- every knob that was sent and not echoed, so an old server is one line.
-- Said the same way as the aggro-ring advertisement (navigation.lua _avoidAnswer).
function Nav:_noteWallClearance(decoded, req)
    if type(req) ~= "table" or type(req.config) ~= "table" then return end
    if type(decoded) ~= "table" then return end
    local src = type(decoded.config) == "table" and decoded.config or decoded
    local missing = {}
    local knobs = { { "wall_clearance", "wall clearance" },
                    { "road_clearance", "road clearance" },
                    { "centre_width", "centre width" } }
    for _, k in ipairs(knobs) do
        if (tonumber(req.config[k[1]]) or 0) > 0 and not tonumber(src[k[1]]) then
            missing[#missing + 1] = k[2]
        end
    end
    -- snap_z is a boolean, echoed as true when honoured. It arrived one
    -- version after the clearances, so the line asks for the newest version
    -- any MISSING feature needs.
    local needs = "v2.6.46"
    if req.config.snap_z == true and src.snap_z ~= true then
        missing[#missing + 1] = "ground height"
        needs = "v2.6.47"
    end
    if #missing == 0 or Nav._wallWarned then return end
    Nav._wallWarned = true
    local have = Nav._build
    AA.Log:Warn("AANav", "AANav server not up to date%s, not compatible with feature: "
        .. "%s (needs %s or newer). Restart the nav server so it updates.",
        type(have) == "string" and (" (it is " .. have .. ")") or "",
        table.concat(missing, ", "), needs)
end

-- A throw is "not fleeing": this must never be why a route is refused.
function Nav:_fleeRun()
    local F = AA.Fleeing
    if not (F and F.IsFleeing) then return false end
    local ok, fleeing = pcall(F.IsFleeing, F)
    return (ok and fleeing) and true or false
end

function Nav:_deadRun()
    local dead = UnitIsDeadOrGhost
    if type(dead) ~= "function" or not AA.SafeBool then return false end
    return AA.SafeBool(false, dead, "player") == true
end

-- What the GUI shows for a knob the user has never touched. Not transmitted;
-- see the note on TUNING above.
function Nav:TuningDisplayDefault(wire)
    -- What the server REPORTED on /health wins: v2.6.35 moved its smooth
    -- default 0 -> 50, and an unset knob is never sent, so the table below
    -- would show 0 while the server applies 50. The table is the fallback
    -- before /health has answered, or for a server too old to report.
    local reported = (wire == "smooth" and self._smoothDefault)
        or (wire == "road_weight" and self._roadDefault)
        or (wire == "edge_caution" and self._edgeDefault)
    if type(reported) == "number" then return reported end
    for i = 1, #TUNING do
        if TUNING[i][2] == wire then return TUNING[i][3] end
    end
    return nil
end

-- What the server said it ACTUALLY used, after its own clamping. Populated
-- from the /session/start response; nil until one has come back. The GUI shows
-- this rather than the request, so `spacing = 0.1` displays as the 1.0 that was
-- really used instead of the number that was asked for.
function Nav:EffectiveTuning()
    return self._effectiveTuning
end

function Nav:_noteEffectiveTuning(decoded)
    if type(decoded) ~= "table" then return end
    -- Accept either an echoed `config` object or the values promoted to the
    -- top level -- the contract says they are echoed but not in which shape,
    -- and guessing one would silently record nothing if it were the other.
    local src = type(decoded.config) == "table" and decoded.config or decoded
    local out
    for i = 1, #TUNING do
        local wire = TUNING[i][2]
        local v = tonumber(src[wire])
        if v then
            out = out or {}
            out[wire] = v
        end
    end
    if out then
        self._effectiveTuning = out
        self:_fireTuningInfo()
    end
end

-- Tell the GUI when something it displays about the tuning knobs has changed
-- underneath it: an echo from a route response, or a /health reply that says
-- which knobs this server and flavour can honour. Without this the panel only
-- learns on its next build, and the first route after login -- the one that
-- actually populates EffectiveTuning -- almost always lands after that.
--
-- Keyed, not appended: the Settings page registers from its builder, and a
-- rebuilt page must REPLACE its old closure (which points at dead widgets)
-- rather than pile another one on top of it.
function Nav:OnTuningInfo(key, fn)
    self._tuningListeners = self._tuningListeners or {}
    self._tuningListeners[key] = (type(fn) == "function") and fn or nil
end

function Nav:_fireTuningInfo()
    -- pcall'd per listener: a panel whose frames have gone away must not stop
    -- the route response that triggered this from being handled.
    for _, fn in pairs(self._tuningListeners or {}) do pcall(fn) end
end

-- Same, for the GET endpoints that carry their arguments in the query string.
function Nav:_stampQuery(url)
    local f = self:Flavour()
    if not f then return url end
    local sep = url:find("?", 1, true) and "&" or "?"
    return url .. sep .. "flavour=" .. f
end

-- === GROUND Z FOR POINTS FAR FROM THE PLAYER =============================
--
-- For the Route Recorder's click-on-map drawing (2026-09-30). TraceLine only
-- sees loaded terrain (~40 yd measured), and a map click can be anywhere on the
-- continent, so the height comes from the server's mesh instead.
--
-- TWO CALLS, AND THE ORDER IS THE POINT. Measured live (v2.6.23) on Teldrassil
-- (9947, 2482): /snap with no z answers no_poly -- its search starts at z 0 --
-- and widening search_radius to 2000 answers a CONFIDENT WRONG point 440 yd
-- away at z 28. /heightmap needs no hint and answered ground_z 1316.18; /snap
-- given that as z answered 1316.80. So: heightmap for the hint, snap for the
-- walkable point. search_radius is never widened.
--
-- /snap may move x,y a few yards onto the mesh; the SNAPPED position is what
-- we return, because that is where the bot can stand.
--
-- cb(results) -- results[i] = {x,y,z} or {err=reason}, same order as points.
-- cb(nil, reason) on transport failure. Called exactly once.
function Nav:SnapGround(mapId, points, cb)
    cb = type(cb) == "function" and cb or function() end
    if not (http and json) then return cb(nil, "no HTTP transport") end
    if self._flavourMismatch then self:_recheckMismatch() return cb(nil, "flavour mismatch") end
    if self:_licenceHeld() then return cb(nil, Nav.LICENCE_CODE) end
    if type(points) ~= "table" or #points == 0 then return cb(nil, "no points") end

    local done = false
    local function finish(r, why)
        if done then return end
        done = true
        cb(r, why)
    end
    C_Timer.After(REQUEST_TIMEOUT * 2, function() finish(nil, "no response") end)

    local function post(path, body, onOk)
        local ok = pcall(function()
            http:POST(self:Url() .. path, json.encode(self:_stamp(body)), function(status, data)
                if done then return end
                if Nav:_isLicenceRefusal(status, data) then return finish(nil, Nav.LICENCE_CODE) end
                if status ~= 200 or not data or data == "" then
                    return finish(nil, "HTTP " .. tostring(status))
                end
                local okDec, decoded = pcall(json.decode, data)
                if not okDec or type(decoded) ~= "table" or decoded.status ~= "ok" then
                    return finish(nil, "unparseable")
                end
                onOk(decoded)
            end)
        end)
        if not ok then finish(nil, "POST threw") end
    end

    local hm = {}
    for i = 1, #points do hm[i] = { x = points[i].x, y = points[i].y } end
    post("/heightmap", { map = mapId, points = hm }, function(h)
        local samples = type(h.samples) == "table" and h.samples or {}
        local sp = {}
        for i = 1, #points do
            local s = samples[i]
            local gz = type(s) == "table" and tonumber(s.ground_z) or nil
            -- No ground_z: send NO z (the server's own back-compatible path),
            -- never a guess.
            sp[i] = { x = points[i].x, y = points[i].y, z = gz }
        end
        post("/snap", { map = mapId, points = sp }, function(s)
            local res = type(s.results) == "table" and s.results or {}
            local out = {}
            for i = 1, #points do
                local r = res[i]
                local pos = type(r) == "table" and r.pos
                if type(pos) == "table" and tonumber(pos[1]) and tonumber(pos[2]) and tonumber(pos[3]) then
                    out[i] = { x = tonumber(pos[1]), y = tonumber(pos[2]), z = tonumber(pos[3]) }
                else
                    out[i] = { err = (type(r) == "table" and r.error) or "no result" }
                end
            end
            finish(out, nil)
        end)
    end)
end

-- === THREE SMALL CALLS FOR aa/systems/blocked.lua (2026-10-02) ===========
--
-- Each is ONE request with its own callback, fired at most once, and none of
-- them touches Nav's route state (_inflight, the open session, the cache): a
-- probe must never disturb the route the character is walking.
local function postOnce(self, path, body, onReply, cb)
    cb = type(cb) == "function" and cb or function() end
    if self._flavourMismatch then self:_recheckMismatch() return cb(nil) end
    if not (http and json) or type(body) ~= "string" then return cb(nil) end
    if self:_licenceHeld() then return cb(nil) end   -- a nil is a question, never "no route"
    local done = false
    local function finish(...) if not done then done = true; cb(...) end end
    C_Timer.After(REQUEST_TIMEOUT, function() finish(nil) end)
    local ok = pcall(function()
        http:POST(self:Url() .. path, body, function(status, data)
            if done then
                -- A REPLY AFTER THE TIMEOUT (review 2026-11-30): nobody reads it,
                -- but a /session/start it answers opened a server session that
                -- only we know about -- close it (DrainRoute's rule), or a slow
                -- server's session slots fill with abandoned probes.
                if status == 200 and type(data) == "string" and data ~= "" then
                    local okL, late = pcall(json.decode, data)
                    local lsid = okL and type(late) == "table" and (late.session_id or late.sessionId) or nil
                    if type(lsid) == "string" then Nav:_endSession(lsid) end
                end
                return
            end
            if Nav:_isLicenceRefusal(status, data) then return finish(nil) end
            if status ~= 200 or type(data) ~= "string" or data == "" then return finish(nil) end
            local okDec, decoded = pcall(json.decode, data)
            if not okDec or type(decoded) ~= "table" then return finish(nil) end
            onReply(decoded, data, finish)
        end)
    end)
    if not ok then finish(nil) end
end

-- === THE ROAD NETWORK INSIDE A BOX ======================================
--
-- For the questing retreat (aa/systems/fleeing.lua). Owner, 2026-10-07: "the
-- safe place is the road... no enemies on the road". The server (v2.6.40)
-- answers POST /roads { map, bounds = { minX, minY, maxX, maxY } } with the
-- road-poly adjacency edges inside the box -- roads are their own polys on the
-- classic mesh, baked and painted -- as ONE FLAT ARRAY, six numbers an edge:
--
--     { "segments": [ x1,y1,z1, x2,y2,z2,  x1,y1,z1, x2,y2,z2, ... ] }
--
-- thinned to at most 2000 edges. Measured live 2026-10-07 round Darkshore
-- (4552, 329) +-300 yd: 389 edges, 0.5 to 20 yd each, 335 distinct end points.
--
-- cb(segments) -- the array exactly as sent, possibly EMPTY (no road in the
-- box is an answer). cb(nil) for no answer at all: transport failure, an error
-- reply, a ragged array. A nil is a question -- the caller must not read it as
-- "no roads here".
function Nav:Roads(mapId, minX, minY, maxX, maxY, cb)
    cb = type(cb) == "function" and cb or function() end
    if type(mapId) ~= "number" then return cb(nil) end
    local body = json and json.encode(self:_stamp({
        map = mapId, bounds = { minX, minY, maxX, maxY },
    }))
    postOnce(self, "/roads", body, function(decoded, _, finish)
        local seg = decoded.segments
        if decoded.status ~= "ok" or type(seg) ~= "table" or (#seg % 6) ~= 0 then
            return finish(nil)
        end
        finish(seg)
    end, cb)
end

-- The nearest walkable point to a 3D position: cb({x, y, z}) or cb(nil). /snap
-- WITH the z, so the search starts at our own height -- the platform beside a
-- zeppelin's deck, not the ground under it (AA.Transport's way off; measured
-- 2026-10-14 at Orgrimmar's tower: (1322, -4655, 54) -> the platform at 53.82).
-- Never further than SNAP_NEAR_MAX_YD: past that it is somewhere else.
local SNAP_NEAR_MAX_YD = 15
function Nav:SnapNear(mapId, x, y, z, cb)
    cb = type(cb) == "function" and cb or function() end
    if not json then return cb(nil) end
    local body = json.encode(self:_stamp({ map = mapId, points = { { x = x, y = y, z = z } } }))
    postOnce(self, "/snap", body, function(decoded, _raw, finish)
        local r = type(decoded.results) == "table" and decoded.results[1]
        local pos = type(r) == "table" and r.pos
        if decoded.status ~= "ok" or type(pos) ~= "table" then return finish(nil) end
        local sx, sy, sz = tonumber(pos[1]), tonumber(pos[2]), tonumber(pos[3])
        if not (sx and sy and sz) then return finish(nil) end
        if math.sqrt((sx - x) ^ 2 + (sy - y) ^ 2 + (sz - z) ^ 2) > SNAP_NEAR_MAX_YD then return finish(nil) end
        finish({ x = sx, y = sy, z = sz })
    end, cb)
end

local POLY_AT_MAX_YD = 3     -- further than this and it is a different piece of ground

-- Which navmesh poly is at this position? cb(polyIdString) or cb(nil).
-- Read from the RAW reply, not the decoded number -- see _withPolyList.
function Nav:PolyAt(mapId, x, y, z, cb)
    local body = json and json.encode(self:_stamp({ map = mapId, points = { { x = x, y = y, z = z } } }))
    postOnce(self, "/snap", body, function(decoded, raw, finish)
        local id = raw:match('"poly_id"%s*:%s*(%d+)')
        if not (id and id:match("[1-9]")) then return finish(nil) end
        -- /snap answers with the NEAREST poly, which for a point on a wall face
        -- can be yards away. That is not the poly at this point, and naming it
        -- would avoid (or report) the wrong ground.
        local r = type(decoded.results) == "table" and decoded.results[1]
        local pos = type(r) == "table" and r.pos
        if type(pos) == "table" and tonumber(pos[1]) and tonumber(pos[2]) then
            local d = math.sqrt((pos[1] - x) ^ 2 + (pos[2] - y) ^ 2)
            if d > POLY_AT_MAX_YD then return finish(nil) end
        end
        finish(id)
    end, cb)
end

-- Does the server think the short hop a -> b is walkable?
--   "walkable"  a complete route about as long as the straight line
--   "detour"    a route, but a long or partial one: the mesh knows the obstacle
--   "none"      the server answered, and has no route
--   nil         no answer -- a question, NEVER "none"
function Nav:ProbeRoute(mapId, sx, sy, sz, ex, ey, ez, cb)
    local straight = math.sqrt((ex - sx) ^ 2 + (ey - sy) ^ 2)
    local body = json and json.encode(self:_stamp({
        map = mapId, start = { sx, sy, sz }, target = { ex, ey, ez }, blacklist = {},
    }))
    postOnce(self, "/session/start", body, function(decoded, _raw, finish)
        -- The probe opened a session of its own; close it, never Nav's.
        if type(decoded.session_id) == "string" then
            pcall(function()
                http:POST(self:Url() .. "/session/end",
                    json.encode(self:_stamp({ session_id = decoded.session_id })), function() end)
            end)
        end
        if decoded.status ~= "ok" then
            -- A server still loading its tiles has not said "no route"; it has
            -- said nothing yet. (Nav:_request special-cases this code too.)
            local code = decoded.code or decoded.error_code
            if code == "loading" then return finish(nil) end
            return finish("none")
        end
        local total = tonumber(decoded.total_distance)
        if decoded.partial or not total then return finish("detour") end
        -- "About as long as the straight line". The first cut allowed
        -- straight + 4 yd, which a route bending round a post or a fence end
        -- still fits inside -- and that route is the mesh KNOWING about the
        -- obstacle, the opposite of what "walkable" is a witness to.
        if total <= math.max(1.5 * straight, straight + 1.5) then return finish("walkable") end
        finish("detour")
    end, cb)
end

-- === CAN THIS FAR-OFF PLACE BE WALKED TO AT ALL? (2026-10-09) ============
--
-- For aa/systems/travel.lua, before it commits to a service NPC picked out of
-- a table. Live log 2026-10-07 and again 2026-10-08, questing in Darkshore:
--
--   [Travel] Repair (Brannol Eaglemoon) at 3252 yd, via the guide.
--   [Steering] blocked: wall at (6697, -47, 31) CONFIRMED (stalled here 200 times ...
--
-- Brannol Eaglemoon is in Teldrassil: the same map id as Darkshore and a
-- separate island. The route request the trip makes anyway already says so --
-- `partial`, or an error code -- but nothing read the answer before walking.
--
-- ProbeRoute above answers a different question (is a 3 yd hop about as long
-- as the straight line) and folds the facts into one word. This hands them
-- back as they came:
--
--   cb({ ok = true,  partial = bool, total = yd or nil, reason = string or nil })
--   cb({ ok = false, code = string or nil })   the server answered: no route
--   cb(nil)                                    NO ANSWER -- a transport failure,
--       a timeout, a server still loading its tiles, a wrong-flavour server.
--       A nil is a question: the caller must not read it as "unreachable".
--
-- One request with a session of its own, closed at once; Nav's route state is
-- not touched (postOnce).
function Nav:RouteFacts(mapId, sx, sy, sz, ex, ey, ez, cb, opts)
    cb = type(cb) == "function" and cb or function() end
    if type(mapId) ~= "number" then return cb(nil) end
    if type(opts) == "table" and opts.wantGap then
        local outer = cb
        cb = function(f)
            if not (type(f) == "table" and f.ok and f.partial) then return outer(f) end
            Nav:_gapDrain(mapId, { sx, sy, sz }, { ex, ey, ez }, function(w)
                local p = type(w) == "table" and (w.pos or w.position)
                local x, y, z
                if type(p) == "table" then x, y, z = tonumber(p[1] or p.x), tonumber(p[2] or p.y), tonumber(p[3] or p.z) end
                if x and y and z then
                    f.gap = math.sqrt((x - ex) ^ 2 + (y - ey) ^ 2)
                    f.gapZ = math.abs(z - ez)
                end
                outer(f)
            end)
        end
    end
    local body = json and json.encode(self:_stamp({
        map = mapId, start = { sx, sy, sz }, target = { ex, ey, ez }, blacklist = {},
    }))
    postOnce(self, "/session/start", body, function(decoded, _raw, finish)
        if type(decoded.session_id) == "string" then
            pcall(function()
                http:POST(self:Url() .. "/session/end",
                    json.encode(self:_stamp({ session_id = decoded.session_id })), function() end)
            end)
        end
        if decoded.status ~= "ok" then
            local code = decoded.code or decoded.error_code
            -- Neither of these says anything about the route.
            if code == "loading" or code == "flavour_mismatch" then return finish(nil) end
            -- Not "ok" and not "error": a reply this file does not know.
            if decoded.status ~= "error" then return finish(nil) end
            return finish({ ok = false, code = type(code) == "string" and code or nil })
        end
        local facts = {
            ok = true,
            partial = decoded.partial and true or false,
            total = tonumber(decoded.total_distance),
            reason = type(decoded.reason) == "string" and decoded.reason or nil,
        }
        finish(facts)
    end, cb)
end

-- WHERE A PARTIAL ROUTE ENDS (2026-11-07). Stormwind's auction house is a street
-- route that stops 2-3 yd short of a mesh island: that is a walk, not a refusal.
-- Opt-in (opts.wantGap): Travel's candidate check is the only caller that pays
-- for it. The partial route is drained for its LAST waypoint and the facts gain
--   gap   flat yards from there to the target
--   gapZ  the height difference
-- Nothing readable (no waypoints, a failed drain, the budget spent) leaves both
-- nil: unknown, never a guess, and never a nil answer -- the facts about the
-- route (ok, partial, reason, total) are already in hand and are delivered.
--
-- The drain has its OWN deadline (Nav.DRAIN_BUDGET_S) from when it starts, since
-- the 5 s timer of the first reply cannot cover up to FACTS_BATCHES round
-- trips. It stops asking when the deadline passes and ends the session it
-- opened on every exit, the deadline's included. Worst case per errand:
-- MAX_CANDIDATES 3 x (start + end + start + 24 advances + end) = 84 calls.
Nav.FACTS_BATCHES = 24
Nav.DRAIN_BUDGET_S = 12

function Nav:_gapDrain(mapId, a, b, cb)
    self:DrainRoute(mapId, a, b, function(_, _, lastRaw) cb(lastRaw) end)
end

-- The WHOLE route a session would hand Steering, walked out of the server
-- without moving: cb(points, why), points = { {x=,y=,z=}, ... } in walk order,
-- or nil and why ("error", "timeout", "budget", "no waypoints"). A third
-- argument is the last waypoint exactly as the server sent it (_gapDrain's
-- answer), a fourth is true when the server said the route is partial (it
-- stops short of the target). Used by the movement recorder's route preview (/aa moverec route).
-- Same budget and the same session hygiene as above: one deadline from the
-- start, the session it opened ended on every exit, a late reply's closed too.
function Nav:DrainRoute(mapId, a, b, cb)
    local done, sid, last, batches, consumed = false, nil, nil, 0, 0
    local points, partial = {}, false
    local function finish(why)
        if done then return end
        done = true
        if sid then Nav:_endSession(sid) end
        if why then return cb(nil, why) end
        if #points == 0 then return cb(nil, "no waypoints") end
        cb(points, nil, last, partial)
    end
    C_Timer.After(Nav.DRAIN_BUDGET_S, function() finish("timeout") end)
    local send
    local function onAnswer(status, data)
        local okD, d = false, nil
        if status == 200 and type(data) == "string" and data ~= "" then okD, d = pcall(json.decode, data) end
        if done then
            -- A reply after the deadline: the session it opened is still ours to close.
            if okD and type(d) == "table" and type(d.session_id) == "string" and not sid then
                Nav:_endSession(d.session_id)
            end
            return
        end
        if Nav:_isLicenceRefusal(status, data) then return finish(Nav.LICENCE_CODE) end
        if not okD or type(d) ~= "table" or d.status == "error" then return finish("error") end
        if batches == 0 then sid = d.session_id or d.sessionId end
        if d.partial == true then partial = true end
        local w = d.waypoints
        local cnt = type(w) == "table" and #w or 0
        if cnt > 0 then last = w[cnt]; consumed = consumed + cnt end
        for i = 1, cnt do
            local p = type(w[i]) == "table" and (w[i].pos or w[i].position)
            local x, y, z
            if type(p) == "table" then x, y, z = tonumber(p[1] or p.x), tonumber(p[2] or p.y), tonumber(p[3] or p.z) end
            if x and y and z then points[#points + 1] = { x = x, y = y, z = z } end
        end
        if d.complete == false and sid and cnt > 0 then
            if batches >= Nav.FACTS_BATCHES then return finish("budget") end
            batches = batches + 1
            local p = type(last) == "table" and (last.pos or last.position)
            local px, py, pz = p and (p[1] or p.x), p and (p[2] or p.y), p and (p[3] or p.z)
            return send("/session/advance", { session_id = sid, consumed_index = consumed,
                                              current_pos = { px, py, pz } })
        end
        return finish(nil)
    end
    send = function(path, body)
        local okP = pcall(function()
            http:POST(Nav:Url() .. path, json.encode(Nav:_stamp(body)), onAnswer)
        end)
        if not okP then finish("error") end
    end
    send("/session/start", { map = mapId, start = a, target = b, blacklist = {}, config = self:_tuning() })
end

-- The circle a block report carries with its poly, in yards. The server's
-- /feedback reads `radius` and keeps the larger one on the entry; once the
-- entry is shared it is matched by position and radius, so neighbouring polys
-- of the same wall are avoided too. Kept small ON PURPOSE: the server never
-- expires a non-manual radius entry and expands it to every poly inside it.
Nav.BLOCK_REPORT_R = 2

-- Tell the server this poly beat us. It counts strikes and shares the spot once
-- enough reports agree. cb(strikes, blacklisted) or cb(nil).
function Nav:ReportBlocked(mapId, polyId, pos, location, cb)
    if type(polyId) ~= "string" or not polyId:match("^%d+$") or type(pos) ~= "table" then
        if type(cb) == "function" then cb(nil) end
        return
    end
    local body = json and json.encode(self:_stamp({
        map = mapId, polyId = 0, pos = { pos.x, pos.y, pos.z },
        location = location or "", reportedAt = (time and time()) or 0, radius = Nav.BLOCK_REPORT_R,
    }))
    if type(body) == "string" then
        local n
        body, n = body:gsub('"polyId"%s*:%s*[%d%.]+', function() return '"polyId":' .. polyId end, 1)
        -- The id could not be written in: say so and send NOTHING, rather than
        -- report poly 0.
        if n ~= 1 then
            AA.Log:Warn("AANav", "could not write the poly id into the block report, not sent.")
            if type(cb) == "function" then cb(nil) end
            return
        end
    end
    postOnce(self, "/feedback", body, function(decoded, _raw, finish)
        finish(tonumber(decoded.strikes) or 0, decoded.blacklisted == true)
    end, cb)
end

-- === MAP ID ==============================================================
--
-- The engine passes AA.mapID, which is set by utils/tick.lua -- whose heartbeat is
-- gated on AA.Engine._routine_loaded. With the bot stopped it reads 0, and asking
-- AANav for a path on map 0 is asking about the wrong world. Resolve it
-- ourselves and only trust the caller's value when ours cannot answer.
-- GetMapID is an UNLOCKER NATIVE and returns the nav map id (0 EK / 1 Kalimdor
-- / 530 / 571 ...) -- which is what AANav keys its navmesh on. V1 read it first
-- and only fell back to Unlock(GetInstanceInfo)'s 8th return
-- (wow_compat.lua:317-327). That fallback is the INSTANCE id, which is 0 in the
-- open world, so trusting it would ask the server about Eastern Kingdoms while
-- the player stands in Eversong.
-- Every native is read through AA.Host EXPLICITLY.
--
-- A bare `GetInstanceInfo(...)` inside this module resolved to nil, so the pcall
-- swallowed it, resolveMapId returned nil, and GenerateLocalPath bailed before
-- it ever counted a request -- measured as req=0/miss=0 with the shim provably
-- installed. Same class as CombatLogGetCurrentEventInfo (engine_host.lua:38-50):
-- a module loaded through Require does not necessarily inherit the environment
-- that holds the client globals. `AA.Host.X` goes through the proxy's __index where
-- a bare read does not.
-- === WHICH ID SPACE THIS CLIENT'S GetMapID LIVES IN ======================
--
-- Everything above is true on RETAIL and FALSE on Forever 1.60. Measured on
-- the live client 2026-09-27, standing in Teldrassil:
--
--   GetMapID()                     -> 1438    <- the UiMapID for Teldrassil
--   C_Map.GetBestMapForUnit(player)-> 1438    <- the same number, so it IS a UiMap
--   select(8, GetInstanceInfo())   -> 1       <- Kalimdor, the continent
--
-- AANav keys its navmesh on the CONTINENT/INSTANCE id, so every local path
-- request on this build asked for map 1438 and was answered
-- `no_tile: Failed to load map 1438`. Replayed by hand against the same
-- server, same start and target: map 1438 -> no_tile, map 1 -> a 17 waypoint,
-- 32.2 yard path. Nav:Stats() read requests=447 hits=0 misses=1312 -- not one
-- path had EVER been served on this client.
--
-- IT IS NOT A COSMETIC FAILURE. With no path the character does not move, so
-- quest_engine's work-stall ladder counted 50 dispatch ticks with no objective
-- progress and blacklisted the quest ("no progress in 50 work ticks"), leaving
-- the engine IDLE beside a mob 32 yards away. That is the reported "it knows
-- the quest id but just stands there".
--
-- THE ORDER IS FLAVOUR SCOPED ON PURPOSE. Retail's GetMapID is the unlocker
-- native the comment above describes, and there GetInstanceInfo's 8th return
-- really is 0 in the open world -- flipping the order globally would break the
-- flavour that works to fix the one that does not, and no retail client was
-- running to measure it. Only classic_beta was measured; the other three
-- classic flavours share its client lineage, and the disagreement warning
-- below makes a wrong guess say so out loud instead of costing another
-- afternoon of no_tile.
function Nav:ResolveMapId(passed)
    local classicFirst = false
    do
        local F = AA.Flavour
        if F and F.IsClassic then
            local okF, v = pcall(function() return F:IsClassic() end)
            classicFirst = (okF and v) and true or false
        end
    end

    -- Host.GetInstanceInfo is captured by the ADAPTER, in the auto-exec chunk
    -- that definitely holds the client globals, and handed over explicitly --
    -- the same route CombatLogGetCurrentEventInfo takes. Reading it from here
    -- by any other path returns nil.
    --
    -- A bare call is tried FIRST and Unlock only as a fallback: on 1.60 the
    -- bare call works (measured: name=Kalimdor, 8th=1), and V1's
    -- Unlock(GetInstanceInfo) route (wow_compat.lua:322) is what retail needs.
    -- The error is kept in _mapErr rather than discarded, because "it just
    -- returns nil" cost an hour here.
    local gii = (Host and Host.GetInstanceInfo) or (AA.Host and AA.Host.GetInstanceInfo)
    local instId
    if type(gii) == "function" then
        -- ONE VALUE, by assignment to a local. `tonumber(select(8, gii()))` passed
        -- the 9th return (instanceGroupSize) as tonumber's BASE: select(n, ...)
        -- returns the nth value AND EVERYTHING AFTER IT, and GetInstanceInfo
        -- returns ten. So this call threw "base out of range" on every tick --
        -- measured in _mapErr on the owner's client, 2026-10-02 -- and the id
        -- only ever arrived through the Unlock fallback below. Where that does
        -- not answer, the resolver fell through to GetMapID, a UiMapID on this
        -- build: a tester's whole session was "no path (map 1436): no_tile".
        -- (In a five-man group it did not even throw: it read the id in base 5.)
        local ok, err = pcall(function()
            local id8 = select(8, gii())
            instId = tonumber(id8)
        end)
        if not ok then self._mapErr = tostring(err) end
        if not instId then
            local unlock = AA.Host and AA.Host.Unlock
            if type(unlock) == "function" then
                local ok2, err2 = pcall(function()
                    local a, b, c, d, e, f, g, h = unlock(gii)
                    instId = tonumber(h)
                end)
                if not ok2 then self._mapErr = tostring(err2) end
            end
        end
    end

    local get = AA.Host and AA.Host.GetMapID
    local mapId
    if type(get) == "function" then
        pcall(function() mapId = tonumber(get()) end)
    end

    -- SAY SO WHEN THEY DISAGREE, on every flavour, once. Silence is what let
    -- 1312 consecutive misses look like a quiet server.
    if mapId and instId and mapId ~= instId and not self._warnedMapSrc then
        self._warnedMapSrc = true
        -- === WARN ONLY WHERE IT IS NEWS ==================================
        --
        -- Owner, 2026-09-28, on seeing this in chat every session: "i keep
        -- seeing this too". Fair -- and it was my line.
        --
        -- On a CLASSIC client the two ids disagreeing is the NORMAL, EXPECTED,
        -- ALREADY-HANDLED state of this build: GetMapID is a UiMapID here, we
        -- know it, and the branch below deliberately asks for the instance id
        -- instead. Shouting about a condition we have already dealt with
        -- correctly trains people to ignore the log, which costs far more than
        -- it ever saves -- so there it is a Debug line, kept for a trace.
        --
        -- On RETAIL it stays a WARN, because there the disagreement WOULD be
        -- news: retail's GetMapID is the unlocker native that returns the nav
        -- map id, and a mismatch means either that stopped being true or the
        -- flavour was misdetected. That is the case this line was written for.
        local asked = classicFirst and instId or mapId
        if classicFirst then
            AA.Log:Debug("AANav", "GetMapID()=%d is a UiMapID on this build; "
                .. "asking for the instance id %d instead.", mapId, instId)
        else
            AA.Log:Warn("AANav", "GetMapID()=%d but GetInstanceInfo()=%d, asking for "
                .. "%d. AANav keys tiles on the instance id, so a no_tile for %d means "
                .. "this client's GetMapID is a UiMapID, not a nav map id.",
                mapId, instId, asked, mapId)
        end
    end

    -- _lastMapId is READ BY QuestEngine:Status() so the Quest Sequence window can
    -- print "no_tile on map 1438" -- the id and the error are only useful together.
    if classicFirst and instId then
        self._mapSrc = "GetInstanceInfo"
        self._lastMapId = instId
        return instId
    end
    -- NO INSTANCE ID ON A CLASSIC CLIENT: ask the map which continent it is on
    -- before falling back to GetMapID. On this lineage GetMapID is a UiMapID,
    -- and a UiMapID is the one thing that must never be sent -- the server keys
    -- tiles on the continent and answers no_tile for ever. C_Map.
    -- GetWorldPosFromMapPos returns the CONTINENT first (measured 2026-10-02:
    -- Dun Morogh 1426 -> 0, Teldrassil 1438 -> 1). Retail never comes here: its
    -- GetMapID is the nav id already.
    if classicFirst and mapId then
        local C = C_Map
        if C and C.GetWorldPosFromMapPos then
            local cont
            pcall(function()
                -- Unlock only: called directly it throws (Vector2DMixin), no fallback.
                local unlock = AA.Host and AA.Host.Unlock
                if type(unlock) ~= "function" then return end
                local c = unlock(C.GetWorldPosFromMapPos, mapId, { x = 0.5, y = 0.5 })
                cont = tonumber(c)
            end)
            if cont then
                if not self._warnedNoInst then
                    self._warnedNoInst = true
                    AA.Log:Warn("AANav", "GetInstanceInfo gave no instance id (%s); using the "
                        .. "continent %d that map %d is on.", tostring(self._mapErr or "no error"),
                        cont, mapId)
                end
                self._mapSrc = "C_Map"
                self._lastMapId = cont
                return cont
            end
        end
    end
    -- 0 is a REAL map (Eastern Kingdoms), so a caller's 0 is not "unset" -- but
    -- AA.Engine.mapID is 0 whenever tick.lua is gated, which is indistinguishable.
    -- Prefer our own reads and only fall back to what we were handed.
    if mapId then self._mapSrc = "GetMapID"; self._lastMapId = mapId; return mapId end
    if instId then self._mapSrc = "GetInstanceInfo"; self._lastMapId = instId; return instId end

    if type(passed) == "number" then
        self._mapSrc = "caller"
        self._lastMapId = passed
        return passed
    end
    self._mapSrc = "none"
    return nil
end

-- === REQUEST =============================================================

function Nav:_fail(why)
    self._fails = self._fails + 1
    self._stats.errors = self._stats.errors + 1
    self._online = false
    local wait = math.min(BACKOFF_MAX, BACKOFF_BASE * self._fails)
    self._backoffUntil = GetTime() + wait
    AA.Log:Debug("AANav", "%s, backing off %ds", tostring(why), wait)
end

function Nav:_ok()
    if self._fails > 0 then
        AA.Log:Info("AANav", "server reachable again.")
    end
    self._fails = 0
    self._busyN = 0
    self._backoffUntil = 0
    self._online = true
end

-- THE WRONG-WORLD LATCH IS RE-ASKED, NOT LEFT (review 2026-11-30). While it is
-- set no route request goes out, so no route answer can ever clear it; only a
-- /health that agrees does (CheckHealth), and nothing called that after boot
-- unless a settings panel was opened. A latched _request now re-asks /health
-- at most every MISMATCH_RECHECK seconds, and the latch clears on its answer.
local MISMATCH_RECHECK = 30
function Nav:_recheckMismatch()
    local t = GetTime()
    if (t - (self._mismatchCheckAt or -1e9)) < MISMATCH_RECHECK then return end
    self._mismatchCheckAt = t
    pcall(function() self:CheckHealth() end)
end

-- A SHORT HOLD FOR A SERVER THAT IS UP BUT NOT READY (review 2026-11-30): 503
-- server_busy (all heavy slots taken) or loading, a 429 from it or a proxy in
-- front of it. It is alive, so this is not _fail's outage (it is not marked
-- down), but busy answers in a row double the hold from LOADING_BACKOFF up to
-- BACKOFF_MAX; any answer (Nav:_ok) resets the count. A 429's retry_after is
-- honoured, up to BACKOFF_MAX, when it is longer.
function Nav:_busy(why, retryAfter)
    self._busyN = (self._busyN or 0) + 1
    local wait = math.min(BACKOFF_MAX, LOADING_BACKOFF * 2 ^ (self._busyN - 1))
    local ra = tonumber(retryAfter)
    if ra and ra > wait then wait = math.min(ra, BACKOFF_MAX) end
    self._online = true
    self._backoffUntil = GetTime() + wait
    AA.Log:Debug("AANav", "nav server busy (%s), asking again in %.1fs", tostring(why), wait)
end

-- THE NAV SERVER CANNOT VERIFY ITS LICENCE (AANav licence grace, 2026-11-30):
-- once its heartbeat to autoazeroth.com has failed for 15 minutes it answers
-- every route with 503 {"code":"licence_unverified"} and resumes by itself when
-- the heartbeat recovers. A TEMPORARY OUTAGE: backed off through _fail, said at
-- Warn (once a minute), and never read as "no world graph" or "the server
-- lacks data" -- those are remembered as lacks, and this clears on its own.
-- The probes (postOnce, SnapGround) hold for the same backoff.
Nav.LICENCE_CODE = "licence_unverified"
function Nav:_licenceDown()
    self:_fail(Nav.LICENCE_CODE)
    self._lastError = Nav.LICENCE_CODE
    self._licenceHoldUntil = self._backoffUntil
    local t = GetTime()
    if not self._licenceSaid or (t - self._licenceSaid) > 60 then
        self._licenceSaid = t
        AA.Log:Warn("AANav", "the nav server cannot verify its licence with the AutoAzeroth site "
            .. "(503 licence_unverified): it refuses routes until it can, then resumes by itself. "
            .. "Check the nav PC's internet connection; asking again in %ds.",
            math.floor((self._backoffUntil or t) - t + 0.5))
    end
end

-- true (and Nav:_licenceDown) when a non-200 answer is the licence refusal.
-- Reads `code` and `error_code`; an unparseable or empty body is not it.
function Nav:_isLicenceRefusal(status, data)
    if status == 200 or type(data) ~= "string" or data == "" or not json then return false end
    local ok, d = pcall(json.decode, data)
    if not (ok and type(d) == "table") then return false end
    if d.code ~= Nav.LICENCE_CODE and d.error_code ~= Nav.LICENCE_CODE then return false end
    self:_licenceDown()
    return true
end

-- true while a licence refusal's backoff holds the probes.
function Nav:_licenceHeld()
    return GetTime() < (self._licenceHoldUntil or 0)
end

-- === SNAP A WAYPOINT'S Z TO THE GROUND UNDER IT ==========================
--
-- AANav's corners sit on the NAVMESH, and the navmesh is a simplified surface
-- baked from the collision mesh -- not the ground the client draws. On a slope
-- the two disagree by several yards, and the owner saw exactly that
-- 2026-09-24: waypoints drawn floating above the hillside, or sunk into it,
-- "only incorrect by like 5-7 yds up or down, but causing bot to spin".
--
-- IT IS NOT COSMETIC. Two places consume waypoint z and both break on it:
--
--   * steering.lua's advance loop gates BOTH its reached branch and its
--     passed branch on `zOk` -- abs(wp.z - pz) <= cfg.ARRIVE_Z, and ARRIVE_Z
--     is 4.0. A waypoint 5-7 yd out therefore can NEVER be ticked off: the
--     character stands on it, fails the z test, keeps steering at it. That is
--     the spin.
--   * the block-trace fires a ray at wp.z; a sunk waypoint points it into the
--     hillside and reads as "behind solid geometry" (steering.lua handles its
--     own half of that with cfg.BLOCK_TRACE_LIFT).
--
-- So snap once, here, where waypoints are built -- which covers /session/start
-- and /session/advance alike -- rather than in each consumer.
--
-- FAILS SAFE, three ways. No TraceLine, no hit, or a correction larger than
-- SNAP_MAX_YD all keep the server's z untouched. The cap is the important one:
-- a big jump means the downward ray found a DIFFERENT SURFACE -- the floor
-- below a bridge, the ground under a roof -- and there the server's navmesh z
-- is the better answer, because it is the one the corridor was actually
-- planned on.
--
-- Cost is one trace per waypoint per batch, not per tick: ~31 traces at the
-- 0.017 ms measured in [NAV-23.5] is ~0.5 ms, once, when the batch lands.
local SNAP_TRACE_FLAGS = 0x111    -- walkable surface; passes THROUGH water
local SNAP_LIQUID_FLAGS = 0x10000 -- liquid surface only ([NAV-11.12])
local SNAP_UP_YD        = 6.0     -- start the ray this far above the corner
local SNAP_DOWN_YD      = 24.0    -- and end it this far below
local SNAP_MAX_YD       = 10.0    -- refuse a DOWNWARD correction bigger than this
-- === UP IS NOT THE SAME AS DOWN ==========================================
--
-- Owner, 2026-09-28, with a screenshot of the drawn route running along the
-- ceiling of a cave in Shadowglen: "anything we can do about this pathing being
-- on the roof of the cave??"
--
-- THE RAY STARTS ABOVE THE WAYPOINT. traceDown begins at z + SNAP_UP_YD (6 yd)
-- so it can find ground that the navmesh floats above. Inside a cave with a
-- ceiling lower than that, the ray starts ABOVE THE ROOF and the first thing it
-- hits on the way down IS the roof -- and a 10 yd symmetric cap happily accepts
-- a 6-to-10 yd correction, so the corner is snapped UP onto the ceiling.
--
-- The two directions are not the same kind of answer:
--   DOWN  the navmesh is a simplified surface that commonly floats above the
--         drawn ground. This is the case SNAP_UP_YD exists for, and 10 yd of it
--         is the measured allowance.
--   UP    the ground is ABOVE a navmesh corner far less often, and the things
--         that are above one indoors are ceilings, overhangs and bridge decks.
--
-- So an upward correction gets a much tighter allowance. 2.0 yd still absorbs
-- the ordinary navmesh-sags-into-a-slope case that the original cap was widened
-- for, and refuses the ceiling. A refused snap keeps the SERVER's z, which is a
-- corner on the mesh -- in a cave, on the cave floor, which is where we want it.
--
-- THE WATER CASE IS EXEMPT and must stay exempt: snapping UP to a liquid surface
-- is the documented fix for the 2026-09-24 "jumping and spinning in deep water"
-- report, and it is gated on an actual liquid hit, so it cannot be a ceiling.
local SNAP_UP_MAX_YD    = 2.0
local SNAP_WADE_FALLBACK = 1.5    -- yd, used only when AA.WadeDepthMax is absent
-- === A BRIDGE DECK IS INVISIBLE TO THE RAY (2026-10-20) ==================
--
-- Owner, on the Stonebull Lake bridge in Mulgore: "the nav gets stuck on it"
-- and "the path is on the floor, not the bridge". Measured live, map 1: the
-- server's corners sat ON the deck (-7.9 .. -9.8) and 0x111 went straight
-- THROUGH the deck -- it hit the lakebed at -13.5 / -17.3 / -21.4 and the
-- water at -15.2. Both of those were inside the 10 yd downward allowance (or
-- picked as "deep water, snap to the surface"), so corners were moved 4.6-6.5
-- yd UNDER the deck. Steering then stood on the deck 2 yd from a corner it
-- could never tick off (abs(wp.z - pz) > ARRIVE_Z), turned in place round it
-- with forward withheld -- so the stuck watchdog never ran -- for the full 120 s
-- MAX_S, twice: "Steering following 25 waypoints" ... "stopped: timeout".
--
-- Two rules, both generic to every deck, pier and walkway over water:
--   * a LIQUID SURFACE BELOW the corner is never a target. The deep-water snap
--     lifts a corner on a lakebed UP to the surface; water below a corner means
--     the corner is above the water -- on a deck -- and that is where it stays.
--   * once the server has put the corner on the ground itself (it echoed
--     config.snap_z, AANav v2.6.47+), the navmesh-floats-above-the-ground case
--     the 10 yd allowance exists for is already handled, so a surface further
--     DOWN than SNAP_DOWN_GROUNDED_YD is a different floor -- what is under a
--     bridge -- and the server's z is kept.
local SNAP_DOWN_GROUNDED_YD = 1.5
local SNAP_LIQUID_BELOW_YD  = 0.5  -- a surface this far under the corner still counts as "at" it

local function traceDown(x, y, z, flags)
    if type(AA.Host.TraceLine) ~= "function" then return nil end
    local ok, hz = pcall(function()
        local _, _, hitZ = AA.Host.TraceLine(x, y, z + SNAP_UP_YD,
                                        x, y, z - SNAP_DOWN_YD, flags)
        return hitZ
    end)
    return ok and tonumber(hz) or nil
end

local function snapZ(x, y, z, grounded)
    local ground = traceDown(x, y, z, SNAP_TRACE_FLAGS)
    if not ground then return z end

    -- === DEEP WATER: SNAP TO THE SURFACE, NOT THE LAKEBED ================
    --
    -- 0x111 is the WALKABLE-SURFACE mask and it passes straight THROUGH water
    -- to the bottom -- measured at ~3.2 yd down in [NAV-11.12]. So over a lake
    -- this function was snapping every waypoint to the LAKEBED while the
    -- character swam along the surface several yards above it.
    --
    -- The damage was not subtle, and it is the owner's report from 2026-09-24:
    -- "when pathing across deep watter ... the Z snap is snapping to the
    -- terrain, under deep water, causing jumping and spinning around". Two
    -- mechanisms, both downstream of the wrong z:
    --   * steering's advance loop gates on abs(wp.z - pz) <= ARRIVE_Z (4.0),
    --     so a waypoint on the bottom of anything deeper than that can NEVER
    --     be ticked off -- the character circles it, which is the spin;
    --   * everything that tries to close a vertical gap starts jumping.
    --
    -- The rule is the one already measured for fishing and swim depth: you
    -- STAND on the bottom up to AA.WadeDepthMax and SWIM above it. So a
    -- corner in water deeper than that belongs at the liquid surface, and one
    -- in shallow water still belongs on the ground you are standing on.
    local liquid = traceDown(x, y, z, SNAP_LIQUID_FLAGS)
    local target = ground
    -- Water under the corner, not over it: see "A BRIDGE DECK IS INVISIBLE".
    -- Water BETWEEN the corner and the hit means the hit is a lakebed under a
    -- deck -- nothing to stand on -- so the server's z stands, on any server.
    if liquid and liquid < z - SNAP_LIQUID_BELOW_YD then
        if liquid > ground then return z end
        liquid = nil
    end
    if liquid and liquid > ground then
        local wade = SNAP_WADE_FALLBACK
        if AA.WadeDepthMax then
            local okW, w = pcall(AA.WadeDepthMax)
            if okW and tonumber(w) then wade = tonumber(w) end
        end
        if (liquid - ground) > wade then target = liquid end
    end

    -- "The ray found a DIFFERENT SURFACE" -- the floor under a bridge, the roof
    -- over a tunnel -- where the server's navmesh z is the better answer. The
    -- allowance is ASYMMETRIC: see SNAP_UP_MAX_YD above for why a correction
    -- upward is a different claim from one downward.
    --
    -- A liquid target keeps the wider allowance: it is gated on a real liquid
    -- hit, so it cannot be a ceiling, and the deep-water fix depends on it.
    local delta = target - z
    if delta > 0 and target ~= liquid then
        if delta > SNAP_UP_MAX_YD then return z end
    elseif math.abs(delta) > SNAP_MAX_YD then
        return z
    elseif grounded and delta < -SNAP_DOWN_GROUNDED_YD then
        return z
    end
    return target
end

-- AANav answers with waypoints carrying `pos` as an ARRAY ([NAV-4.1/4.2]).
-- The engine wants points with .x/.y/.z, so convert once, here, rather than making
-- every consumer know the wire shape.
local function toPoints(resp)
    local out = {}
    local wps = resp and resp.waypoints
    if type(wps) ~= "table" then return nil end
    -- The server put these corners on the ground itself (v2.6.47+ echoes
    -- config.snap_z only when it honoured it): see SNAP_DOWN_GROUNDED_YD.
    local grounded = type(resp.config) == "table" and resp.config.snap_z == true
    for i = 1, #wps do
        local w = wps[i]
        local p = w and (w.pos or w.position)
        local x, y, z
        if type(p) == "table" then
            x, y, z = p[1] or p.x, p[2] or p.y, p[3] or p.z
        else
            x, y, z = w.x, w.y, w.z
        end
        x, y, z = tonumber(x), tonumber(y), tonumber(z)
        if x and y and z then
            -- Carry the per-node metadata through. AANav returns area,
            -- corridor_width, door, edge_dist, narrow, offmesh, on_road,
            -- poly_id, slope, speed and wobble_safe ([NAV-4.1]); dropping them
            -- to a bare {x,y,z} threw away the only signal that says WHY a
            -- corner sits where it does. The engine reads .x/.y/.z and ignores the
            -- rest, so this is additive and changes nothing for it.
            --
            -- edge_dist is the interesting one: it is the distance to a true
            -- mesh edge, i.e. how hard the server's avoidEdge/avoidObjects pass
            -- had to shove this corner away from a wall or drop.
            out[#out + 1] = {
                -- z snapped to the ground under the corner -- see snapZ. The
                -- server's value is kept as mesh_z so nothing downstream loses
                -- what the corridor was actually planned against.
                x = x, y = y, z = snapZ(x, y, z, grounded),
                mesh_z         = z,
                edge_dist      = tonumber(w.edge_dist),
                corridor_width = tonumber(w.corridor_width),
                slope          = tonumber(w.slope),
                area           = type(w.area) == "string" and w.area or nil,   -- "steep" etc (Nav.SteepJudge)
                narrow         = w.narrow and true or false,
                door           = w.door and true or false,
                offmesh        = w.offmesh and true or false,
                on_road        = w.on_road and true or false,
                wobble_safe    = w.wobble_safe and true or false,
            }
        end
    end
    if #out == 0 then return nil end
    return out
end

-- === THE GREEN LINE: CLIENT-SIDE ROUTE SMOOTHING (2026-11-22) ===========
--
-- Owner, 2026-11-22: "currently the nav gives us the purple line, the bot walks the purple line,
-- very clunky, very square, but what we really need is the greenline. smooth it all out, make it look
-- natural." The purple line is the server's route as it comes back -- on the grid router a staircase
-- of 0.9 yd cell steps and zig-zags; the green one is one flowing curve through the same corridor.
-- Standing rule: variation is route-level -- a route is straight and gently smoothed, never jittered.
--
-- Nav.SmoothRoute(points, los) -> a NEW list (the input is never modified). Three passes:
--   1. STRING-PULL between anchors: from each kept node, walk on to the furthest node a straight line
--      can reach while every node skipped stays within its tolerance of that line (and within Z_TOL of
--      the line's height), the line is under MAX_CHORD, and `los` does not call it blocked.
--   2. ROUND THE CORNERS that remain (Chaikin, CUT_PASSES passes, each cut at most CUT_MAX yd along a
--      leg); a cut whose new points -- or the middle of the new leg -- leave the tolerance, or that
--      `los` calls blocked, keeps its corner.
--   3. RESAMPLE each stretch between anchors at about SPACING yd, heights interpolated along it.
-- TOLERANCE is the server's own corridor: edge_dist (yards to the mesh edge -- a wall, a drop) minus
-- EDGE_MARGIN, capped at MAX_DEV; NO_EDGE_TOL where it sent none. ANCHORS are kept exactly, with
-- nothing inserted between two neighbouring anchors: the first and last node; a door, narrow, offmesh
-- or water-exit node and the nodes either side of it; a water / steep / lava area node and its
-- neighbours; both nodes of a rise or drop over Z_STEP; any node with no room (tolerance under
-- MIN_TOL). Aggro-ring detours survive by construction: no point moves more than MAX_DEV off the route
-- and a ring is many times that across.
-- `los(ax, ay, az, bx, by, bz)` (ground heights): true = blocked, false = clear, nil = unknown (the
-- corridor tolerance alone then decides). Anything unreadable in the route (a NaN, a missing z)
-- returns the input as it is. tools/test_nav_smooth.lua.
do
    local SM = {
        MAX_DEV = 1.2,       -- yards: furthest a smoothed point may sit from the server's route
        EDGE_MARGIN = 0.8,   -- yards left between a cut and the mesh edge
        NO_EDGE_TOL = 0.3,   -- tolerance where the server gave no edge_dist
        MIN_TOL = 0.15,      -- under this a node has no room: an anchor
        Z_TOL = 0.8,         -- a node further than this off the line's height is not cut over
        Z_STEP = 1.5,        -- a rise or drop this big between neighbours anchors both
        MAX_CHORD = 30,      -- longest straight one cut may make (yards)
        CUT_MAX = 2.5,       -- yards cut off each leg at a rounded corner, at most
        CUT_PASSES = 3,
        CUT_MIN_DEG = 2,     -- a corner gentler than this is left alone
        SPACING = 1.75,      -- yards between resampled points
    }
    Nav.SMOOTH = SM
    local AREA_ANCHOR = { water = true, steep = true, lava = true, slime = true, magma = true, deep = true }
    local COPY = { "edge_dist", "corridor_width", "slope", "on_road", "wobble_safe" }

    local function finite(v) return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge end
    local function flagged(p) return (p.door or p.narrow or p.offmesh or p.waterExit) and true or false end
    local function hyp(ax, ay, bx, by) local dx, dy = bx - ax, by - ay return math.sqrt(dx * dx + dy * dy) end
    local function segProj(px, py, ax, ay, bx, by)
        local dx, dy = bx - ax, by - ay
        local L2 = dx * dx + dy * dy
        local t = 0
        if L2 > 1e-12 then
            t = ((px - ax) * dx + (py - ay) * dy) / L2
            if t < 0 then t = 0 elseif t > 1 then t = 1 end
        end
        return hyp(px, py, ax + dx * t, ay + dy * t), t
    end
    local function tolOf(p)
        if flagged(p) then return 0 end
        local e = tonumber(p.edge_dist)
        local t = (e and e > 0) and (e - SM.EDGE_MARGIN) or SM.NO_EDGE_TOL
        if t > SM.MAX_DEV then t = SM.MAX_DEV end
        if t < 0 then t = 0 end
        return t
    end
    -- distance from (x, y) to the original route between nodes lo..hi (one node either side too)
    local function offRoute(P, lo, hi, x, y)
        lo, hi = math.max(1, lo - 1), math.min(#P, hi + 1)
        local best = math.huge
        for k = lo, hi - 1 do
            local d = segProj(x, y, P[k].x, P[k].y, P[k + 1].x, P[k + 1].y)
            if d < best then best = d end
        end
        return best
    end
    local function minTol(tol, lo, hi)
        local m = math.huge
        for k = math.max(1, lo), math.min(#tol, hi) do if tol[k] < m then m = tol[k] end end
        return m
    end
    local function blockedBy(los, a, b)
        if type(los) ~= "function" then return false end
        local ok, hit = pcall(los, a.x, a.y, a.z, b.x, b.y, b.z)
        return ok and hit == true
    end

    function Nav.SmoothRoute(points, los)
        if type(points) ~= "table" then return points end
        local n = #points
        if n < 3 then return points end
        for i = 1, n do
            local p = points[i]
            if type(p) ~= "table" or not (finite(p.x) and finite(p.y) and finite(p.z)) then return points end
        end
        local P = points

        -- anchors and tolerances
        local anchor, tol = {}, {}
        for i = 1, n do tol[i] = tolOf(P[i]) end
        local function pin(i) if i >= 1 and i <= n then anchor[i] = true end end
        pin(1); pin(n)
        for i = 1, n do
            local p = P[i]
            local area = type(p.area) == "string" and p.area:lower() or nil
            if flagged(p) or (area and AREA_ANCHOR[area]) then pin(i - 1); pin(i); pin(i + 1) end
            if tol[i] < SM.MIN_TOL then pin(i) end
            if i < n and math.abs(P[i + 1].z - p.z) > SM.Z_STEP then pin(i); pin(i + 1) end
        end

        -- 1. string-pull between consecutive anchors
        local function chordOk(i, j)
            local a, b = P[i], P[j]
            if hyp(a.x, a.y, b.x, b.y) > SM.MAX_CHORD then return false end
            for k = i + 1, j - 1 do
                local p = P[k]
                local d, t = segProj(p.x, p.y, a.x, a.y, b.x, b.y)
                if d > tol[k] + 1e-9 then return false end
                if math.abs(p.z - (a.z + (b.z - a.z) * t)) > SM.Z_TOL then return false end
            end
            return true
        end
        -- Q: vertices { x, y, z, src = original node, lo, hi = the original nodes it stands for, fixed }
        local Q = {}
        local function vert(i) return { x = P[i].x, y = P[i].y, z = P[i].z, mz = P[i].mesh_z, src = P[i], lo = i, hi = i,
                                         fixed = anchor[i] or false, orig = true } end
        Q[1] = vert(1)
        local i = 1
        while i < n do
            -- the next anchor bounds this stretch
            local e = i + 1
            while e < n and not anchor[e] do e = e + 1 end
            if anchor[i] and anchor[e] and e == i + 1 then
                Q[#Q + 1] = vert(e); i = e
            else
                local best = i + 1
                for j = i + 2, e do
                    if chordOk(i, j) then best = j else break end
                end
                while best > i + 1 and blockedBy(los, P[i], P[best]) do best = best - 1 end
                local v = vert(best)
                v.lo = i + 1                      -- it stands for the nodes it skipped too
                Q[#Q + 1] = v
                i = best
            end
        end

        -- 2. round the corners (fixed vertices never move)
        for _ = 1, SM.CUT_PASSES do
            local R = { Q[1] }
            for k = 2, #Q - 1 do
                local pv, v, nx = Q[k - 1], Q[k], Q[k + 1]
                local done = false
                if not v.fixed then
                    local Lp, Ln = hyp(v.x, v.y, pv.x, pv.y), hyp(v.x, v.y, nx.x, nx.y)
                    local turn = math.abs(math.deg((math.atan2(nx.y - v.y, nx.x - v.x) - math.atan2(v.y - pv.y, v.x - pv.x)
                        + math.pi) % (2 * math.pi) - math.pi))
                    if Lp > 1e-3 and Ln > 1e-3 and turn > SM.CUT_MIN_DEG then
                        local fp, fn = math.min(0.25 * Lp, SM.CUT_MAX) / Lp, math.min(0.25 * Ln, SM.CUT_MAX) / Ln
                        local a = { x = v.x + (pv.x - v.x) * fp, y = v.y + (pv.y - v.y) * fp, z = v.z + (pv.z - v.z) * fp,
                                    src = v.src, lo = math.min(pv.lo, v.lo), hi = v.hi, fixed = false }
                        local b = { x = v.x + (nx.x - v.x) * fn, y = v.y + (nx.y - v.y) * fn, z = v.z + (nx.z - v.z) * fn,
                                    src = v.src, lo = v.lo, hi = math.max(nx.hi, v.hi), fixed = false }
                        if v.mz and pv.mz then a.mz = v.mz + (pv.mz - v.mz) * fp end
                        if v.mz and nx.mz then b.mz = v.mz + (nx.mz - v.mz) * fn end
                        local lo, hi = math.min(a.lo, b.lo), math.max(a.hi, b.hi)
                        local lim = minTol(tol, lo, hi) + 1e-9
                        -- the whole new leg, not only its ends: sampled at eighths
                        local inside = true
                        for q = 0, 8 do
                            local f = q / 8
                            if offRoute(P, lo, hi, a.x + (b.x - a.x) * f, a.y + (b.y - a.y) * f) > lim then
                                inside = false
                                break
                            end
                        end
                        if inside and not blockedBy(los, a, b) then
                            R[#R + 1] = a; R[#R + 1] = b
                            done = true
                        end
                    end
                end
                if not done then R[#R + 1] = v end
            end
            R[#R + 1] = Q[#Q]
            Q = R
        end

        -- 3. resample each stretch between fixed vertices at about SPACING
        local out = { P[1] }
        local s = 1
        while s < #Q do
            local e = s + 1
            while e < #Q and not Q[e].fixed do e = e + 1 end
            local A, B = Q[s], Q[e]
            if e == s + 1 and A.orig and B.orig and B.lo == B.hi and A.hi + 1 == B.lo then
                -- two neighbouring original nodes: nothing inserted between them
            else
                local len, cum = 0, { 0 }
                for k = s + 1, e do
                    len = len + hyp(Q[k - 1].x, Q[k - 1].y, Q[k].x, Q[k].y)
                    cum[#cum + 1] = len
                end
                local m = math.max(1, math.floor(len / SM.SPACING + 0.5))
                local k = s
                for q = 1, m - 1 do
                    local at = len * q / m
                    while k < e - 1 and cum[k - s + 2] < at do k = k + 1 end
                    local c0, c1 = cum[k - s + 1], cum[k - s + 2]
                    local f = (c1 > c0) and (at - c0) / (c1 - c0) or 0
                    local u, w = Q[k], Q[k + 1]
                    local np = { x = u.x + (w.x - u.x) * f, y = u.y + (w.y - u.y) * f, z = u.z + (w.z - u.z) * f,
                                 smoothed = true }
                    if u.mz and w.mz then np.mesh_z = u.mz + (w.mz - u.mz) * f end
                    local src = (f < 0.5) and u.src or w.src
                    for _, key in ipairs(COPY) do np[key] = src[key] end
                    if type(src.area) == "string" and not AREA_ANCHOR[src.area:lower()] then np.area = src.area end
                    out[#out + 1] = np
                end
            end
            out[#out + 1] = B.src
            s = e
        end

        -- the whole result, once more, against the original route: anything outside MAX_DEV and the
        -- route is returned as the server sent it
        for k = 1, #out do
            if offRoute(P, 1, n, out[k].x, out[k].y) > SM.MAX_DEV + 1e-6 then return points end
        end
        return out
    end
end

-- nav.client_smooth: default ON on the classic flavours, OFF on retail (measured and asked for on
-- Forever only; flavour changes stay in flavour). Only an explicit false turns it off.
function Nav._clientSmoothOn()
    local F = AA.Flavour
    local classic = false
    if F and F.IsClassic then
        local ok, v = pcall(F.IsClassic, F)
        classic = ok and v == true
    elseif F and F.Get then
        local ok, v = pcall(F.Get, F)
        classic = ok and type(v) == "string" and v ~= "retail"
    end
    if not classic then return false end
    if AA.Config and AA.Config.Get then
        local ok, v = pcall(AA.Config.Get, AA.Config, "nav.client_smooth", true)
        if not ok or v == false then return false end
    end
    return true
end

-- The walk's copy of a route: smoothed when on, with AA.Lidar's chest-height line of sight (TraceLine
-- flags 0x111 only) as the cut check. Never throws; a failure is the route as it came.
function Nav._forWalk(points)
    if type(points) ~= "table" or #points < 3 or not Nav._clientSmoothOn() then return points end
    local L = AA.Lidar
    local los = (L and L.LosBlocked) and function(ax, ay, az, bx, by, bz)
        return L:LosBlocked(ax, ay, az, bx, by, bz)
    end or nil
    local ok, out = pcall(Nav.SmoothRoute, points, los)
    if not ok or type(out) ~= "table" then return points end
    if out ~= points and AA.Log then
        pcall(AA.Log.Debug, AA.Log, "AANav", "route smoothed: %d -> %d waypoints.", #points, #out)
    end
    return out
end

-- Drop the cached corridor so the NEXT route request actually asks the server.
--
-- WHY THIS HAD TO EXIST. Nav caches on the destination key for PATH_TTL (1.5s),
-- which is right for the normal case -- a chasing target re-asking every tick.
-- It is exactly wrong for a REPLAN, because a replan asks for the SAME
-- destination and so is served the very corridor it is trying to replace.
-- Measured live 2026-09-24: six replans inside one second, each returning the
-- same 2 waypoints and each short by the same 169 yd, because every one of them
-- was a cache hit on the spent path.
function Nav:Invalidate()
    self._cache = nil
    -- The open window belongs to the corridor being thrown away. Keeping it
    -- would let a later Continue() splice the OLD route onto a new follow.
    self:EndSession()
end

-- Fire-and-forget close. Sessions are a server-side resource (/health reports
-- a live count) so every exit path ends one; nothing useful can be done with a
-- failure to close, hence the empty callback.
function Nav:_endSession(sid)
    if not (http and json and sid) then return end
    pcall(function()
        http:POST(self:Url() .. "/session/end",
            json.encode(self:_stamp({ session_id = sid })), function() end)
    end)
end

function Nav:EndSession()
    local s = self._session
    self._session = nil
    if s and s.id then self:_endSession(s.id) end
end

-- True when the server still owes us corridor for the path last handed out.
function Nav:HasMore()
    return (self._session ~= nil) and (self._session.id ~= nil)
end

-- === THE SLIDING WINDOW ==================================================
--
-- Continue(cb) -> cb(points|nil, why). Asks the OPEN session for the next
-- batch of the SAME route, from wherever the character actually is now. This
-- is what makes a route longer than one batch (~60 yd) finishable at all --
-- see the measured stream on the /session/start handler above.
--
-- REQUEST SHAPE IS THE WHOLE TRICK, and getting it wrong is why this was
-- twice written off as impossible ([NAV-23.7], and the retired "DO NOT drain"
-- note). The server takes `session_id`, `consumed_index` and `current_pos`
-- ([NAV-4.1]). Send `pos` instead of `current_pos`, or omit `consumed_index`,
-- and it answers with a single waypoint BEHIND the start -- which reads
-- exactly like a broken endpoint and is really a dropped field, the same shape
-- as the camelCase tuning knobs in [NAV-11.13].
--
-- current_pos is read LIVE rather than taken from the last waypoint: the
-- character has been walking while the batch was consumed, and the server
-- advances its corridor from where we say we are. A stale position is how a
-- window fails to move.
function Nav:Continue(cb)
    cb = type(cb) == "function" and cb or function() end
    local s = self._session
    if not (http and json and s and s.id) then return cb(nil, "no session") end
    -- IN-FLIGHT, WITH A DEADLINE. The flag used to be cleared ONLY inside the
    -- POST callback, so a callback that never fired -- server wedged mid
    -- request, connection dropped -- refused every later Continue for the rest
    -- of the session, and only a /reload recovered. Steering._extending never
    -- cleared either, so the character stood still until cfg.MAX_S timed out
    -- and thereafter every route longer than one ~60 yd batch degraded to
    -- walk-60-yards-then-replan.
    --
    -- Identical shape to _inflight/_inflightAt below, whose comment says the
    -- same thing: "A callback that never fires would wedge this permanently."
    if self._continuing then
        if GetTime() - (self._continuingAt or 0) < REQUEST_TIMEOUT then return cb(nil, "busy") end
        self._continuing = false
    end

    local px, py, pz
    pcall(function() px, py, pz = AA.ObjectManager:GetPlayerPosition() end)
    if not (tonumber(px) and tonumber(py) and tonumber(pz)) then
        return cb(nil, "no position")
    end

    self._continuing = true
    self._continuingAt = GetTime()
    self._contSeq = (self._contSeq or 0) + 1
    local mySeq = self._contSeq
    local body = json.encode(self:_stamp({
        session_id     = s.id,
        consumed_index = s.consumed or 0,
        current_pos    = { px, py, pz },
    }))

    local ok = pcall(function()
        http:POST(self:Url() .. "/session/advance", body, function(status, data)
            -- A REPLY AFTER ITS DEADLINE (review 2026-11-30): a newer advance
            -- went out meanwhile, on this session or another. Dropped without
            -- touching the latch (it is the newer one's) or s.consumed (both
            -- would count their batch into it).
            if Nav._contSeq ~= mySeq then return cb(nil, "superseded") end
            Nav._continuing = false
            -- IS THIS STILL THE SESSION WE ASKED ABOUT? Nav:_request calls
            -- EndSession() unconditionally on every new route and opens a fresh
            -- one, so a slow advance can land after the window it belongs to is
            -- gone. Without this guard its error paths called the generic
            -- EndSession(), which reads self._session -- the NEW one -- and
            -- closed a perfectly healthy route's sliding window; and its
            -- success path mutated the orphaned s.consumed and handed the OLD
            -- route's waypoints back to a caller that installs them verbatim.
            if Nav._session ~= s then return cb(nil, "superseded") end
            if Nav:_isLicenceRefusal(status, data) then
                Nav:EndSession()
                return cb(nil, Nav.LICENCE_CODE)
            end
            if status ~= 200 or not data or data == "" then
                Nav:EndSession()
                return cb(nil, "HTTP " .. tostring(status))
            end
            local decoded
            local okDec, res = pcall(json.decode, data)
            if okDec then decoded = res end
            if type(decoded) ~= "table" or decoded.status == "error" then
                Nav:EndSession()
                return cb(nil, decoded and (decoded.code or decoded.error_code or "error") or "unparseable")
            end
            local points = toPoints(decoded)
            -- The session is still ours only while the server says there is
            -- more. `complete` true means this was the last batch, so close it
            -- here rather than leaving it to time out server-side.
            if decoded.complete == false and points and #points > 0 then
                s.consumed = (s.consumed or 0) + #points
                s.at = GetTime()
            else
                Nav:EndSession()
            end
            -- (the walk gets the smoothed copy; s.consumed above counted the server's own waypoints)
            if points and #points > 0 then return cb(Nav._forWalk(points), nil) end
            return cb(nil, "empty batch")
        end)
    end)
    if not ok then
        self._continuing = false
        self:EndSession()
        cb(nil, "POST threw")
    end
end

-- === POLY IDS ARE 16 DIGITS -- WRITE THEM, DO NOT FORMAT THEM ============
--
-- A poly id is e.g. 4504757121058129. That is inside a double's exact range but
-- beyond what a "%.14g" number formatter prints, and the server reads the list
-- with get<uint64_t>, which throws on a string. Host.Utils.JSON is the
-- unlocker's library and what it does with a number that large is not something
-- this file may depend on. So ids are held as STRINGS and written into the
-- already-encoded body as bare integer literals -- whichever way the encoder
-- wrote the empty table, and whatever spacing it used.
function Nav._withPolyList(bodyJson, field, ids)
    if type(bodyJson) ~= "string" or type(ids) ~= "table" then return bodyJson end
    local clean = {}
    for i = 1, #ids do
        local s = tostring(ids[i])
        if s:match("^%d+$") then clean[#clean + 1] = s end
    end
    if #clean == 0 then return bodyJson end
    local list = '"' .. field .. '":[' .. table.concat(clean, ",") .. "]"
    local out, n = bodyJson:gsub('"' .. field .. '"%s*:%s*%[%s*%]', function() return list end, 1)
    if n == 0 then
        out = bodyJson:gsub('"' .. field .. '"%s*:%s*{%s*}', function() return list end, 1)
    end
    return out
end

-- === AGGRO RINGS TO ROUTE AROUND =========================================
--
-- Spec docs/superpowers/specs/2026-10-07-route-around-rings-design.md,
-- "Protocol". The route request is built down here, behind AA.Engine.path's shim,
-- where nothing knows WHY a route is being asked for -- so the caller that
-- does (aa/systems/navigation.lua) arms it first:
--
--   Nav:SetAvoid({ x, y, z,            the destination these circles are for
--                  circles = { { x, y, z, r }, ... },   world coords, r in yd
--                  retryBare = true,   optional -- see "A RETREAT" below
--                  onAnswer = function(applied, crossed, sent, info) end })
--   Nav:SetAvoid(nil)                  disarm
--
-- KEYED TO THE DESTINATION, not consumed: one route is several _request calls
-- (the in-flight latch, a backoff, the blocked-poly retry) and one that was
-- eaten by the first would leave the rest bare. A request for any OTHER
-- destination -- a retreat, a combat chase, the travel planner -- never
-- carries it.
--
-- An empty list sends NO field. The unlocker's encoder may write an empty
-- table as {} (see _withPolyList), and a new session has no circles anyway.
--
-- onAnswer fires on an ok answer only. `applied` nil means the server did not
-- say avoid_applied: it is too old to know the field, and ignored it. `info`
-- is { partial = bool, retriedBare = bool } (added 2026-10-09; a caller that
-- takes three arguments is unaffected).
--
-- A RETREAT CANNOT WAIT FOR A ROUTE. With retryBare = true -- the caller sets
-- it for a fleeing leg and for nothing else -- a request that carried these
-- circles and came back with no path, or PARTIAL (a partial route during a
-- flee dead-ends in front of the mobs), is asked again IMMEDIATELY without
-- them: the same shape as the blocked-poly retry in _request. Then, and only
-- then, onAnswer is also called for an answer that is NOT a route:
--   onAnswer(nil, nil, sent, { retriedBare = true, partial = bool, why = code })
-- and the spec is disarmed, so nothing later re-sends circles that have just
-- cost this destination its route. The caller re-arms if it wants them back.
-- Without retryBare every request and every fallback is what it always was.
--
-- === A RETREAT NEVER RUNS THROUGH A CAMP (2026-10-20) ====================
--
-- Ruling 9fd0a507: a retreat avoids every ring in every mode. retryBare broke
-- that ruling at the one moment it mattered -- today's deaths, quest recorder
-- and aa.log: 7 retreats between 13:02 and 13:46, every one of them asked
-- round the rings, came back PARTIAL, was re-asked BARE and ran through the
-- camps; 6 of the 7 died, two of them with a fresh add picked up on the way
-- (12:08:05 Dustwind Cave, 16 rings, 4 -> 5 -> 6 on us). Across the day 17 of
-- the 21 deaths that began with a retreat had the bare re-ask in their log.
--
-- So a spec may carry `judge` instead (navigation.lua sets it on a retreat
-- leg; retryBare then plays no part):
--
--   judge(kind, points, info) -> "accept" | "refuse" | "bare"
--     kind    "partial"  a ringed route that stops short. `points` is its
--                        first batch (the corridor to walk)
--             "nopath"   a ringed ask with no route at all. `points` nil
--             "crossed"  a complete ringed route the server says still enters
--                        info.crossed ring(s) (the rings are a COST to it,
--                        never a wall)
--     "accept"  walk it: settled as an ordinary answer (partial or not)
--     "refuse"  NOT walked and NOT re-asked bare: see REFUSED below
--     "bare"    the retryBare re-ask (anything else, or a throw, is "refuse"
--               for nopath and "accept" for the other two -- the judge's
--               mistake must never cost a retreat its rings OR its route)
--
-- REFUSED. The session is ended, the spec disarmed, and this destination is
-- held for REFUSE_HOLD seconds: no request to it is sent (_request) and
-- Nav:RefusedFor answers true, which AA.Travel:Route reads to fail the move AT
-- ONCE ("refused") instead of polling ten seconds for an answer that is not
-- coming. The caller is told through onAnswer:
--   onAnswer(nil, nil, sent, { refused = true, kind = <kind>, partial = bool,
--            crossed = n or nil, why = code })
-- and goes somewhere else (fleeing.lua tries the next way out).
local AVOID_SAME_DEST = 2      -- yd: "the same destination"
local REFUSE_HOLD     = 3      -- s a refused destination is not asked again

function Nav:SetAvoid(spec)
    self._avoid = (type(spec) == "table") and spec or nil
end

local function routeKey(mapId, ex, ey, ez)
    return ("%d:%d:%d:%d"):format(mapId, math.floor(ex), math.floor(ey), math.floor(ez))
end

-- Was a ringed route to (ex, ey, ez) refused by its judge a moment ago? (See
-- A RETREAT NEVER RUNS THROUGH A CAMP above.) False when it cannot tell.
function Nav:RefusedFor(ex, ey, ez, mapId)
    local rf = self._refused
    if type(rf) ~= "table" or type(ex) ~= "number" or type(ey) ~= "number" or type(ez) ~= "number" then
        return false
    end
    if (GetTime() - (rf.at or -1e9)) >= REFUSE_HOLD then return false end
    local resolved = self:ResolveMapId(mapId)
    if not resolved then return false end
    return rf.key == routeKey(resolved, ex, ey, ez)
end

local function avoidFor(self, ex, ey, ez)
    local av = self._avoid
    if type(av) ~= "table" or type(av.circles) ~= "table" or #av.circles == 0 then return nil end
    if type(av.x) ~= "number" or type(av.y) ~= "number" or type(ex) ~= "number" or type(ey) ~= "number" then
        return nil
    end
    local dx, dy = av.x - ex, av.y - ey
    if (dx * dx + dy * dy) > (AVOID_SAME_DEST * AVOID_SAME_DEST) then return nil end
    if type(av.z) == "number" and type(ez) == "number" and math.abs(av.z - ez) > 5 then return nil end
    return av
end

-- === THE SAME ROUTE, FROM THE SAME SPOT, AGAIN (2026-10-10) ==============
--
-- Tester, classic_beta 1.19.0, the nav server's own console: one unchanged
-- /session/start every 2-3 s, for ever, from a character that was not moving.
--
--   19:25:50 route (-510.7,-2583.2,111.5) -> (-511.0,-2582.0,110.9) OK 1 yd
--   19:25:52 route (-510.7,-2583.2,111.5) -> (-511.0,-2582.0,110.9) OK 1 yd ...
--
-- Every layer above this one is bounded on its own -- Steering's stuck ladder,
-- its exhaustion replans, the quest engine's 1.5 s throttle -- and the whole is
-- not: a move fails or "arrives", its caller issues it again, and the identical
-- question goes to the server once more. The answer cannot be different, so
-- asking is the bug whatever the reason for it.
--
-- So this is the BACKSTOP, in the one place every route request passes: the
-- same ask (start within LOOP_SAME_YD, target within LOOP_SAME_YD) goes out at
-- most LOOP_MAX times in LOOP_WINDOW_S. The next one is not sent, is said ONCE
-- as a Warn, and is counted in _loopSeq -- which is how AA.Travel:TryRoute
-- knows its ask was refused and fails the move ("nav loop") instead of polling
-- ten seconds for an answer that was never requested. Having moved
-- LOOP_MOVED_YD the count starts over.
--
-- A WINDOW, NOT A LATCH. A latch held until the character moves would turn
-- "pressed Start twice on the same spot" into a bot that never routes again.
--
-- The retries _request makes of its OWN ask (without the avoid list, without
-- the rings) are part of that ask and are not judged.
local LOOP_MAX      = 3
local LOOP_WINDOW_S = 15
local LOOP_SAME_YD  = 1.0
local LOOP_SAME_Z   = 3.0      -- a jump on the spot is the same spot
local LOOP_MOVED_YD = 2.0
local LOOP_ENTRIES  = 8

local function loopNear(ax, ay, az, bx, by, bz, yd)
    local dx, dy = ax - bx, ay - by
    return (dx * dx + dy * dy) <= (yd * yd) and math.abs(az - bz) <= LOOP_SAME_Z
end

-- How many route asks the guard has refused. A caller reads it before and
-- after asking: a change means "that one was not sent".
function Nav:LoopSeq() return self._loopSeq or 0 end

-- An ask from within this of its own target (flat, the same level) that the
-- guard refuses is told as "already there", not as a loop.
local LOOP_THERE_YD = 3.0

-- What the mover last did, in its own words, from aa/systems/navigation.lua
-- (how the last leg ended; that Steering is replanning where it stands). Only
-- ever used to finish the guard's one sentence.
function Nav:LoopHint(text)
    self._loopHint = { text = tostring(text), at = GetTime() }
end

local function loopReason(self, now)
    local h = self._loopHint
    local hint = (type(h) == "table" and (now - (h.at or 0)) <= LOOP_WINDOW_S * 2) and h.text or nil
    if self._lastError then
        local said = ("the server answers %s"):format(tostring(self._lastError))
        return hint and (said .. "; " .. hint) or said
    end
    return hint or "reason unknown"
end

-- true = send it. false = the same ask has gone out LOOP_MAX times already.
function Nav:_loopAllow(sx, sy, sz, ex, ey, ez)
    if not (type(sx) == "number" and type(sy) == "number" and type(sz) == "number"
            and type(ex) == "number" and type(ey) == "number" and type(ez) == "number") then
        return true       -- a nil is a question: not ours to judge
    end
    local now = GetTime()
    local L = self._loop
    if not L then L = {}; self._loop = L end
    local hit
    for i = #L, 1, -1 do
        local e = L[i]
        local dx, dy = sx - e.sx, sy - e.sy
        if (dx * dx + dy * dy) >= (LOOP_MOVED_YD * LOOP_MOVED_YD)
           or (now - e.last) > LOOP_WINDOW_S then
            -- Moved off it, or nobody has asked for a whole window: over.
            table.remove(L, i)
        elseif not hit and loopNear(sx, sy, sz, e.sx, e.sy, e.sz, LOOP_SAME_YD)
           and loopNear(ex, ey, ez, e.ex, e.ey, e.ez, LOOP_SAME_YD) then
            hit = e
        end
    end
    if not hit then
        if #L >= LOOP_ENTRIES then table.remove(L, 1) end
        L[#L + 1] = { sx = sx, sy = sy, sz = sz, ex = ex, ey = ey, ez = ez,
                      sent = { now }, asks = 1, last = now }
        return true
    end
    hit.last = now
    hit.asks = hit.asks + 1
    local sent = hit.sent
    for i = #sent, 1, -1 do
        if (now - sent[i]) >= LOOP_WINDOW_S then table.remove(sent, i) end
    end
    if #sent < LOOP_MAX then
        sent[#sent + 1] = now
        return true
    end
    self._loopSeq = (self._loopSeq or 0) + 1
    -- === A FEW YARDS FROM IT IS THERE, NOT A LOOP (2026-10-20) ============
    -- Kranal Fiss, step 4 of 10-12 Durotar: a 2 yd ask, four times, from a
    -- character standing in arm's reach of the NPC -- and this said "not
    -- moving" as if something were wrong with the place. The refusal stands
    -- (the answer cannot change), but it is told as what it is: the caller
    -- should act, not walk (quest_engine NAVEND.inReach does).
    local fdx, fdy = sx - ex, sy - ey
    local flat = (fdx * fdx + fdy * fdy) ^ 0.5
    local there = flat <= LOOP_THERE_YD and math.abs(sz - ez) <= LOOP_SAME_Z
    if not hit.warned then
        hit.warned = true
        if there then
            AA.Log:Debug("AANav", "same %.1f yd route asked %d times from the same spot: "
                .. "we are already there (%s)", flat, hit.asks, loopReason(self, now))
        else
            AA.Log:Warn("AANav", "same route asked %d times from the same spot, not moving; %s",
                hit.asks, loopReason(self, now))
        end
    end
    return false
end

-- === A ROUTE UP THAT RUNS OUT IS ASKED ANOTHER WAY (2026-10-20) ==========
--
-- Owner: "its not going to the correct place for step 112??". Thatog, the
-- Meal Appeal giver, stands upstairs in an Orgrimmar building at
-- (1598.6, -4460.2, 36.6). Every route the bot asked from the street came back
-- PARTIAL (out_of_nodes), 64 yd long, ending at (1597.1, -4463.5, 18.1) -- the
-- floor UNDER him. Steering walked it, "waypoints ran out 5 yd short of the
-- goal" (2D; he was 19 yd overhead), replanned on the spot, was handed the
-- same partial, and the loop guard below ended it: "nav loop", struck.
--
-- Measured against the live server (v2.6.53, classic_beta, map 1):
--
--   street (1587,-4447,6) -> Thatog    PARTIAL out_of_nodes   64 yd
--   Thatog -> street                   COMPLETE              118 yd, 74 wp
--
-- and each point of that complete route, asked forward:
--
--   point -> Thatog   complete from the stair flight (z 18.9 and up),
--                     PARTIAL from the landing below it (z 17.9 and down)
--   street -> point   complete up to z 21.1, PARTIAL above
--
-- although the 3 yd hop across that landing is complete both ways. The mesh
-- joins the floors; the server's forward search does not find the join from
-- far enough below. That is the server's to fix. Until it does, a partial
-- route is not the last word:
--
--   1. ask the same route from the FAR END (target -> us). When it can be
--      walked backwards -- complete, ends where we stand, no off-mesh link (a
--      jump-down is one way), no leg that is a climb up a drop -- walk it.
--      (Thatog's cannot: it comes down a 6 yd drop the forward search rightly
--      refuses to climb.)
--   2. otherwise use it as a map: find a point on it that the target can be
--      reached from forward (the farthest such, by bisection) and that we can
--      reach forward too, and walk the two complete halves end to end.
--
-- Otherwise the forward partial is settled exactly as before. A target this
-- failed for is not asked about again for REVERSE_FAIL_S.
Nav.REVERSE_MAX_YD     = 300   -- 2D: a longer partial is a different problem
Nav.REVERSE_BATCHES    = 16    -- /session/advance calls per drain at most (~60 yd each)
Nav.REVERSE_END_YD     = 5     -- the reverse route must end this near us (2D) ...
Nav.REVERSE_END_Z      = 4     -- ... and this near our height
Nav.REVERSE_DROP_RISE  = 1.2   -- yd: a backwards leg rising more than this ...
Nav.REVERSE_DROP_GRADE = 1.73  -- ... at more than this rise/run (60 deg) is a drop
Nav.REVERSE_FAIL_S     = 30
Nav.VIA_PROBES         = 14    -- route asks the via search may spend

-- A partial the AANav climb hold cut (reason "climb_cut", classic_beta only): the route ends at the
-- foot of a face the character cannot climb. NEVER asked from the far end: that ask is DOWNHILL,
-- the server's uphill-only hold answers it clean and complete, and walking it backwards climbs
-- the face. (The index's definite reason "climb" is another thing and is not matched.)
function Nav._climbCut(d)
    return type(d) == "table" and d.partial == true and d.reason == "climb_cut"
end

function Nav._reverseWanted(sx, sy, sz, ex, ey, ez)
    if not (type(sx) == "number" and type(sy) == "number" and type(sz) == "number"
            and type(ex) == "number" and type(ey) == "number" and type(ez) == "number") then
        return false
    end
    local dx, dy = ex - sx, ey - sy
    if (dx * dx + dy * dy) > (Nav.REVERSE_MAX_YD * Nav.REVERSE_MAX_YD) then return false end
    local f = Nav._revFail
    if f and (GetTime() - f.at) < Nav.REVERSE_FAIL_S then
        local fx, fy = f.x - ex, f.y - ey
        if (fx * fx + fy * fy) <= 9 and math.abs(f.z - ez) <= 3 then return false end
    end
    return true
end

local function wpPos(w)
    local p = type(w) == "table" and (w.pos or w.position)
    local x, y, z
    if type(p) == "table" then x, y, z = p[1] or p.x, p[2] or p.y, p[3] or p.z
    elseif type(w) == "table" then x, y, z = w.x, w.y, w.z end
    return tonumber(x), tonumber(y), tonumber(z)
end

-- PURE. wps: the reverse route's raw waypoints, target -> start, in order.
-- Returns the list reversed (start -> target, ending ON the target), or nil
-- and why it cannot be walked that way.
function Nav._reversePath(wps, sx, sy, sz, ex, ey, ez)
    if type(wps) ~= "table" or #wps == 0 then return nil, "no waypoints" end
    for i = 1, #wps do
        if type(wps[i]) ~= "table" or wps[i].offmesh then return nil, "an off-mesh link" end
        if not wpPos(wps[i]) then return nil, "an unreadable waypoint" end
    end
    local lx, ly, lz = wpPos(wps[#wps])
    local dx, dy = lx - sx, ly - sy
    if (dx * dx + dy * dy) > (Nav.REVERSE_END_YD * Nav.REVERSE_END_YD)
       or math.abs(lz - sz) > Nav.REVERSE_END_Z then
        return nil, ("it ends %.0f yd from us"):format(math.sqrt(dx * dx + dy * dy))
    end
    local out = {}
    for i = #wps, 1, -1 do out[#out + 1] = wps[i] end
    -- The server leaves the route's own start (the target) off its list.
    local fx, fy, fz = wpPos(wps[1])
    local tx, ty = fx - ex, fy - ey
    if (tx * tx + ty * ty) > 0.25 or math.abs(fz - ez) > 1 then
        out[#out + 1] = { pos = { ex, ey, ez } }
    end
    for i = 2, #out do
        local ax, ay, az = wpPos(out[i - 1])
        local bx, by, bz = wpPos(out[i])
        local rise = bz - az
        local run = math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2)
        if rise > Nav.REVERSE_DROP_RISE and rise > run * Nav.REVERSE_DROP_GRADE then
            return nil, ("a %.1f yd drop at (%.0f, %.0f) it would have to climb"):format(rise, ax, ay)
        end
    end
    return out
end

-- Ask a -> b ({x,y,z} lists). drain = false: one answer, cb(nil, why, partial)
-- -- a probe. drain = true: every batch, cb(waypoints|nil, why, partial).
-- Every session it opens is closed. `onSend` runs before each POST (the
-- caller keeps its in-flight latch fresh with it).
function Nav:_routeAsk(mapId, a, b, drain, onSend, cb)
    local all, sid, batches, partial = {}, nil, 0, nil
    local function done(why)
        if sid then Nav:_endSession(sid) end
        if why then return cb(nil, why, partial) end
        return cb(drain and all or nil, nil, partial)
    end
    local send
    local function onAnswer(status, data)
        if Nav:_isLicenceRefusal(status, data) then return done(Nav.LICENCE_CODE) end
        if status ~= 200 or not data or data == "" then return done("HTTP " .. tostring(status)) end
        local okD, d = pcall(json.decode, data)
        if not okD or type(d) ~= "table" then return done("unparseable") end
        if d.status == "error" then return done(tostring(d.code or d.error_code or "error")) end
        if batches == 0 then
            sid = d.session_id or d.sessionId
            partial = d.partial and true or false
            if not drain then return done(nil) end
        end
        local w = d.waypoints
        local n = type(w) == "table" and #w or 0
        for i = 1, n do all[#all + 1] = w[i] end
        if d.complete == false and sid and n > 0 then
            if batches >= Nav.REVERSE_BATCHES then return done("too long") end
            batches = batches + 1
            local px, py, pz = wpPos(all[#all])
            return send("/session/advance", { session_id = sid, consumed_index = #all,
                                              current_pos = { px, py, pz } })
        end
        return done(nil)
    end
    send = function(path, body)
        if onSend then onSend() end
        local okP = pcall(function()
            http:POST(Nav:Url() .. path, json.encode(Nav:_stamp(body)), onAnswer)
        end)
        if not okP then return done("POST threw") end
    end
    send("/session/start", { map = mapId, start = a, target = b, blacklist = {},
                             config = self:_tuning() })
end

-- The via search (2. above). rev: the reverse route's raw waypoints, target
-- -> start. cb(waypoints|nil, why, via): the two halves joined, start -> target.
function Nav:_viaRoute(mapId, S, T, rev, onSend, cb)
    local n = #rev
    local budget = Nav.VIA_PROBES
    local function P(i) local x, y, z = wpPos(rev[i]); return { x, y, z } end
    local function probe(a, b, k)
        if budget <= 0 then return k(nil) end
        budget = budget - 1
        Nav:_routeAsk(mapId, a, b, false, onSend, function(_, why, partial)
            if why then return k(nil) end
            return k(partial == false)
        end)
    end
    local lo, hi = 1, n
    local lower, halves
    -- Largest i with rev[i] -> T complete (rev[1] is beside T).
    local function upper()
        if lo >= hi then return lower() end
        local mid = math.ceil((lo + hi) / 2)
        probe(P(mid), T, function(okT)
            if okT == nil then return cb(nil, "out of route asks") end
            if okT then lo = mid else hi = mid - 1 end
            return upper()
        end)
    end
    -- Is there a j <= lo with S -> rev[j] complete? The smallest, by bisection.
    lower = function()
        local a, b = 1, lo
        local function step()
            if a >= b then
                probe(S, P(a), function(okS)
                    if not okS then
                        return cb(nil, ("no point on it that both halves reach (the target's side "
                            .. "ends at point %d of %d)"):format(lo, n))
                    end
                    return halves()
                end)
                return
            end
            local mid = math.floor((a + b) / 2)
            probe(S, P(mid), function(okS)
                if okS == nil then return cb(nil, "out of route asks") end
                if okS then b = mid else a = mid + 1 end
                return step()
            end)
        end
        return step()
    end
    -- S -> via and via -> T, both complete, end to end. The via is the point
    -- farthest from the target that the target's half still reaches (lo):
    -- the less climbing left to the second half, the less it can go wrong.
    halves = function()
        local via = P(lo)
        Nav:_routeAsk(mapId, S, via, true, onSend, function(w1, why1, p1)
            if not w1 or p1 then return cb(nil, "first half: " .. tostring(why1 or "partial")) end
            Nav:_routeAsk(mapId, via, T, true, onSend, function(w2, why2, p2)
                if not w2 or p2 then return cb(nil, "second half: " .. tostring(why2 or "partial")) end
                local out = {}
                for i = 1, #w1 do out[#out + 1] = w1[i] end
                for i = 1, #w2 do out[#out + 1] = w2[i] end
                return cb(out, nil, via)
            end)
        end)
    end
    return upper()
end

-- The forward answer `fwd` was partial: try 1. and 2. above, then settle with
-- whichever is the route. Holds the in-flight latch while it asks.
function Nav:_askReverse(mapId, sx, sy, sz, ex, ey, ez, fwd, settle)
    local gen = self._reqGen
    self._inflight = true
    self._inflightAt = GetTime()
    local function onSend() if Nav._reqGen == gen then Nav._inflightAt = GetTime() end end
    local S, T = { sx, sy, sz }, { ex, ey, ez }
    local fwdSid = fwd.session_id or fwd.sessionId
    local function finish(wps, how, why)
        if Nav._reqGen ~= gen then
            -- A newer ask went out meanwhile (the latch timed out): this
            -- answer is for a route nobody is waiting on.
            if fwdSid then Nav:_endSession(fwdSid) end
            return
        end
        Nav._inflight = false
        if not wps then
            Nav._revFail = { x = ex, y = ey, z = ez, at = GetTime() }
            AA.Log:Debug("AANav", "route to (%.0f, %.0f, %.0f) came back partial (%s) and no other "
                .. "way round was found (%s), walking the partial.", ex, ey, ez,
                tostring(fwd.reason or "no reason given"), tostring(why))
            return settle(fwd)
        end
        if fwdSid then Nav:_endSession(fwdSid) end
        Nav._revFail = nil
        AA.Log:Debug("AANav", "route to (%.0f, %.0f, %.0f) came back partial (%s); %s, walking "
            .. "that (%d waypoints).", ex, ey, ez, tostring(fwd.reason or "no reason given"),
            tostring(how), #wps)
        local r = {}
        for k, v in pairs(fwd) do r[k] = v end
        r.waypoints, r.partial, r.complete = wps, false, true
        r.session_id, r.sessionId, r.rerouted = nil, nil, true
        return settle(r)
    end
    self:_routeAsk(mapId, T, S, true, onSend, function(rev, why, partial)
        if Nav._reqGen ~= gen then return finish(nil) end
        if not rev or partial or #rev == 0 then
            return finish(nil, nil, "from the far end: " .. tostring(why or "partial as well"))
        end
        local back, bwhy = Nav._reversePath(rev, sx, sy, sz, ex, ey, ez)
        if back then return finish(back, "the same route asked from the far end is complete") end
        Nav:_viaRoute(mapId, S, T, rev, onSend, function(wps, vwhy, via)
            if Nav._reqGen ~= gen then return finish(nil) end
            if not wps then
                return finish(nil, nil, ("from the far end: %s; through it: %s"):format(
                    tostring(bwhy), tostring(vwhy)))
            end
            return finish(wps, ("the route asked from the far end has %s, so it is walked in two "
                .. "complete halves through (%.0f, %.0f, %.0f)"):format(tostring(bwhy),
                via[1], via[2], via[3]))
        end)
    end)
end

function Nav:_request(mapId, sx, sy, sz, ex, ey, ez, key, target, noAvoid, noRings, steepPass)
    if not (http and json) then return end
    -- WRONG-WORLD LATCH. Set when the server refuses us with
    -- flavour_mismatch, cleared by a /health that agrees (or by a
    -- pre-flavour server). Returning no route is the only safe answer: a path
    -- computed on another game's mesh is well-formed and wrong, which is worse
    -- than no path at all. CheckHealth keeps running, so this recovers by
    -- itself once the config is fixed.
    if self._flavourMismatch then self:_recheckMismatch() return end
    -- Swimming: ask from the liquid surface (see Nav.SwimStartZ). Unreadable = unchanged.
    pcall(function()
        local W = AA.Water
        if not (W and W.Swimming and W.LiquidZ) then return end
        local classic = AA.Flavour and AA.Flavour:IsClassic() == true
        if not classic or W.Swimming() ~= true then return end
        sz = Nav.SwimStartZ(sz, true, W.LiquidZ(sx, sy, sz), true)
    end)
    -- A destination whose ringed route its judge has just REFUSED is not asked
    -- again, ringed or bare, for REFUSE_HOLD seconds (see Nav:RefusedFor).
    do
        local rf = self._refused
        if type(rf) == "table" and rf.key == key and (GetTime() - (rf.at or -1e9)) < REFUSE_HOLD then
            return
        end
    end
    if self._inflight then
        -- A callback that never fires would wedge this permanently.
        if GetTime() - self._inflightAt < REQUEST_TIMEOUT then return end
        self._inflight = false
        -- NO ANSWER IN REQUEST_TIMEOUT IS A FAILURE (review 2026-11-30): it was
        -- re-sent on the next tick, every 5 s for as long as the server stayed
        -- slow. It now backs off like any other failure, and the late reply
        -- is dropped (the generation check in the callback below).
        self:_fail("no answer in " .. REQUEST_TIMEOUT .. "s")
    end
    if GetTime() < self._backoffUntil then return end
    -- The same ask, from the same spot, too many times: see _loopAllow.
    -- (steepPass: the one immediate re-ask at max_climb 30 is part of the same ask.)
    if not (noAvoid or noRings or steepPass) and not self:_loopAllow(sx, sy, sz, ex, ey, ez) then return end

    -- /session/start keys: start / target (NOT pos), tuning knobs in a
    -- `config` OBJECT with snake_case names.
    --
    -- === THE camelCase KNOBS WERE NEVER READ =============================
    --
    -- This used to send `roadWeight = 5.0, edgeCaution = 3.0` at the TOP
    -- LEVEL. The server reads neither. Measured against the live server
    -- (v2.6.21, classic_beta, identical start/target, three runs each, fully
    -- deterministic):
    --
    --   no tuning                        5 waypoints, 146.60 yd
    --   roadWeight = 500 (top level)     5 waypoints, 146.60 yd   IGNORED
    --   config.road_weight = 500         6 waypoints, 151.33 yd   HONOURED
    --
    -- An extreme value that changes nothing is the proof: the field was being
    -- dropped. It stayed invisible for so long because 5.0 and 3.0 are also
    -- the server's own defaults, so sending them and sending nothing produced
    -- the same path.
    local req = {
        map = mapId,
        start = { sx, sy, sz },
        target = { ex, ey, ez },
        blacklist = {},
        config = self:_tuning(),
    }
    do  -- steep-climb retry: this request only, classic only (see STEEP-CLIMB RETRY)
        local classic = false
        pcall(function() classic = AA.Flavour and AA.Flavour:IsClassic() == true end)
        local mc = Nav.SteepLimit(Nav._steep, ex, ey, GetTime(), classic)
        if mc then
            req.config = req.config or {}
            req.config.max_climb = mc
            AA.Log:Debug("AANav", "plan for (%.0f, %.0f) sent with max_climb %d", ex, ey, mc)
        end
    end
    -- Aggro rings to route around, when the caller armed some for THIS
    -- destination (see Nav:SetAvoid). A server that does not know the field
    -- ignores it.
    --
    -- `noRings` is the bare re-ask of a retreat (ringRetry below): it never
    -- carries circles, whatever is armed, so it cannot loop.
    local rings = (not noRings) and avoidFor(self, ex, ey, ez) or nil
    if rings then req.avoid = rings.circles end
    -- Objects we have been pinned against that neither the navmesh nor our
    -- rays know about (AA.Blocked:NoteObject -- the Orgrimmar posts). Added
    -- AFTER the rings, in a new table: rings.circles is the caller's. Dropped
    -- with the poly list by avoidRetry below when the route comes back
    -- partial or with no path.
    local objCircles
    if not noAvoid and AA.Blocked and AA.Blocked.AvoidCircles then
        local okO, c = pcall(function() return AA.Blocked:AvoidCircles(mapId, sx, sy, ex, ey) end)
        if okO and type(c) == "table" and #c > 0 then objCircles = c end
    end
    if objCircles then
        local all = {}
        if req.avoid then for i = 1, #req.avoid do all[#all + 1] = req.avoid[i] end end
        for i = 1, #objCircles do all[#all + 1] = objCircles[i] end
        req.avoid = all
    end
    -- SPAWNED GAME OBJECTS (aa/systems/obstacles.lua, 2026-10-20): every
    -- collidable object the object manager holds round this route, plus the
    -- learned blockers, as HARD keep-out circles. `avoid` is a cost on polys and
    -- does nothing for a 2 yd circle on an open square (measured: Gotri's
    -- Travelling Gear, avoid_crossed 1, the route straight through it);
    -- `obstacles` (AANav v2.6.54+) bends every batch round each circle, and
    -- never costs the route -- a side it cannot bend is left as it was. So it
    -- is NOT dropped by any retry below: not the rings' bare re-ask, not the
    -- blocked-poly one. An older server ignores the key.
    if AA.Obstacles and AA.Obstacles.RouteCircles then
        local okC, oc = pcall(function()
            return AA.Obstacles:RouteCircles(mapId, sx, sy, sz, ex, ey, ez)
        end)
        if okC and type(oc) == "table" and #oc > 0 then req.obstacles = oc end
    end
    -- What was last asked, read by AA.StuckUpload for the replay. Nothing else
    -- reads it and it is never sent from here.
    self._lastAsk = req
    local body = json.encode(self:_stamp(req))

    -- Spots this character has found blocked are sent as polys to avoid
    -- (aa/systems/blocked.lua). The field was always sent, and always empty.
    -- A throw in there must never cost us the route request itself.
    --
    -- `noAvoid` is the second half of that: a poly is bigger than a spot, so an
    -- avoid list can leave no way through. When the route that carried one
    -- comes back partial or as an error, it is asked for ONCE more without it
    -- (see avoidRetry below) rather than walking a dead end.
    local sentAvoid = objCircles ~= nil
    if not noAvoid and AA.Blocked and AA.Blocked.AvoidPolys then
        local okA, ids = pcall(function()
            return AA.Blocked:AvoidPolys(mapId, sx, sy, ex, ey, GetTime())
        end)
        if okA and type(ids) == "table" and #ids > 0 then
            local with = Nav._withPolyList(body, "blacklist", ids)
            local wrote = (with ~= body)
            sentAvoid = sentAvoid or wrote
            if not wrote then
                AA.Log:Warn("AANav", "could not write %d avoided poly(s) into the route request, "
                    .. "sent without them.", #ids)
            end
            body = with
        end
    end
    local function avoidRetry(why, sessionId)
        if not sentAvoid then return false end
        AA.Log:Debug("AANav", "route with blocked spots avoided came back %s, asking again "
            .. "without the avoid list.", tostring(why))
        if type(sessionId) == "string" then
            pcall(function()
                http:POST(Nav:Url() .. "/session/end",
                    json.encode(Nav:_stamp({ session_id = sessionId })), function() end)
            end)
        end
        Nav._inflight = false
        Nav:_request(mapId, sx, sy, sz, ex, ey, ez, key, target, true, noRings)
        return true
    end
    -- The rings' own fallback, for a spec that asked for it (retryBare: a
    -- retreat leg). Tried BEFORE avoidRetry: when a request carried both, the
    -- rings go first and the blacklist stays; the bare ask, if it fails too,
    -- then drops the blacklist as it always did. `noRings` rides through both,
    -- so the worst case is three requests -- ringed, bare, bare with no
    -- blacklist -- and never a fourth.
    --
    -- No backoff is armed: no_path and a partial route are ANSWERS (Nav:_ok),
    -- and a dead server never reaches here.
    -- A RETREAT'S JUDGE (see A RETREAT NEVER RUNS THROUGH A CAMP above).
    -- Returns "accept" (walk this answer), true (refused: handled, nothing
    -- more to do), or nil (no judge, or it asked for the old bare re-ask).
    local function ringJudge(kind, why, sessionId, decoded)
        if not (rings and type(rings.judge) == "function") then return nil end
        local crossed = decoded and tonumber(decoded.avoid_crossed) or nil
        local okJ, verdict = pcall(rings.judge, kind, decoded and toPoints(decoded) or nil,
            { crossed = crossed, why = Nav._lastError, sx = sx, sy = sy, sz = sz, ex = ex, ey = ey, ez = ez })
        if not okJ then verdict = nil end
        if verdict == "bare" then return nil end
        if verdict ~= "refuse" and kind ~= "nopath" then return "accept" end
        -- REFUSED: no bare re-ask, no walk.
        AA.Log:Debug("AANav", "route round %d aggro ring(s) came back %s, refused: a retreat "
            .. "does not run through a camp.", #rings.circles, tostring(why))
        if type(sessionId) == "string" then
            pcall(function()
                http:POST(Nav:Url() .. "/session/end",
                    json.encode(Nav:_stamp({ session_id = sessionId })), function() end)
            end)
        end
        if Nav._avoid == rings then Nav._avoid = nil end
        Nav._refused = { key = key, at = GetTime() }
        Nav._inflight = false
        if type(rings.onAnswer) == "function" then
            pcall(rings.onAnswer, nil, nil, #rings.circles,
                { refused = true, kind = kind, partial = kind == "partial", crossed = crossed,
                  why = Nav._lastError })
        end
        return true
    end

    local function ringRetry(why, sessionId, partial)
        if not (rings and rings.retryBare == true) then return false end
        AA.Log:Debug("AANav", "route round %d aggro ring(s) came back %s, asking again "
            .. "without them.", #rings.circles, tostring(why))
        if type(sessionId) == "string" then
            pcall(function()
                http:POST(Nav:Url() .. "/session/end",
                    json.encode(Nav:_stamp({ session_id = sessionId })), function() end)
            end)
        end
        -- Disarm BEFORE telling the caller, so a caller that re-arms wins.
        if Nav._avoid == rings then Nav._avoid = nil end
        if type(rings.onAnswer) == "function" then
            pcall(rings.onAnswer, nil, nil, #rings.circles,
                { retriedBare = true, partial = partial and true or false, why = Nav._lastError })
        end
        Nav._inflight = false
        Nav:_request(mapId, sx, sy, sz, ex, ey, ez, key, target, noAvoid, true)
        return true
    end

    -- A new route supersedes any window still open on the old one. Closing it
    -- here (not just on Invalidate) keeps the server's session count bounded
    -- when a caller re-routes without going through the cache invalidation.
    self:EndSession()

    self._inflight = true
    self._inflightAt = GetTime()
    -- Which ask is current: a late reverse answer (_askReverse) for an older
    -- one is dropped.
    self._reqGen = (self._reqGen or 0) + 1
    local gen = self._reqGen
    self._stats.requests = self._stats.requests + 1

    local url = self:Url() .. "/session/start"
    local ok = pcall(function()
        http:POST(url, body, function(status, data)
            -- IS THIS STILL THE CURRENT ASK? (review 2026-11-30) A reply that
            -- lands after its latch timed out belongs to a request that has
            -- been superseded -- possibly for another destination. Taken, it
            -- cleared the NEWER request's in-flight latch and overwrote the
            -- cache and the open session with the old route, which Continue
            -- then spliced onto the current walk. Dropped, and the session it
            -- opened is ended (nobody else knows its id).
            if Nav._reqGen ~= gen then
                if status == 200 and type(data) == "string" and data ~= "" then
                    local okL, late = pcall(json.decode, data)
                    local lsid = okL and type(late) == "table" and (late.session_id or late.sessionId) or nil
                    if type(lsid) == "string" then Nav:_endSession(lsid) end
                end
                AA.Log:Debug("AANav", "a late route answer (HTTP %s) for a superseded ask, dropped.",
                    tostring(status))
                return
            end
            Nav._inflight = false
            -- BUSY IS NOT DOWN, AND A 4xx IS NOT AN OUTAGE (review 2026-11-30).
            -- 503 server_busy / loading and 429 get a short hold (Nav:_busy);
            -- 400/422 is the server refusing THIS request as malformed --
            -- logged with its code, held briefly so it is not re-sent every
            -- tick, and the server is not marked down for it. Every other
            -- non-200 (401/403/404..., 5xx, no answer at all = status 0)
            -- still goes to _fail and its backoff.
            if status ~= 200 and status ~= 409 then
                local eb
                if type(data) == "string" and data ~= "" then
                    local okB, res = pcall(json.decode, data)
                    if okB and type(res) == "table" then eb = res end
                end
                local code = eb and (eb.code or eb.error_code) or nil
                if eb and (eb.code == Nav.LICENCE_CODE or eb.error_code == Nav.LICENCE_CODE) then
                    Nav:_licenceDown()
                    return
                end
                if status == 429 or (status == 503 and (code == "server_busy" or code == "loading")) then
                    Nav:_busy(tostring(code or ("HTTP " .. tostring(status))), eb and eb.retry_after)
                    return
                end
                -- 403 browser_refused: the server's browser gate saw an Origin /
                -- Sec-Fetch-Site header, so THIS unlocker's HTTP sends one. Not
                -- fixable by retrying; said loudly (throttled) so a tester's log
                -- names it, then backed off like any refusal.
                if status == 403 and code == "browser_refused" then
                    Nav._lastError = code
                    local t = GetTime()
                    if not Nav._browserSaid or (t - Nav._browserSaid) > 60 then
                        Nav._browserSaid = t
                        AA.Log:Error("AANav", "the nav server refused us as a BROWSER (403 browser_refused): "
                            .. "this unlocker's HTTP sends an Origin / Sec-Fetch-Site header, which the "
                            .. "server's browser gate rejects. Navigation will not work until the "
                            .. "transport stops sending it or the server allows it.")
                    end
                end
                if status == 400 or status == 422 then
                    Nav._lastError = code or ("HTTP " .. tostring(status))
                    local t = GetTime()
                    if not Nav._badReqSaid or (t - Nav._badReqSaid) > 10 then
                        Nav._badReqSaid = t
                        AA.Log:Warn("AANav", "the nav server refused the route request: HTTP %s %s (%s)",
                            tostring(status), tostring(code or "?"), tostring(eb and eb.message or ""))
                    end
                    Nav._online = true
                    Nav._backoffUntil = GetTime() + LOADING_BACKOFF
                    return
                end
            end
            -- 409 IS AN ANSWER, NOT AN OUTAGE, so its body must be read.
            --
            -- Bailing on every non-200 before parsing sent flavour_mismatch
            -- (409) down the _fail path, where it reads as a dead server:
            -- backoff, retry, backoff, forever -- against a server that is
            -- alive and correctly refusing us. The one useful sentence in the
            -- body never got looked at.
            local refused = (status == 409)
            if (status ~= 200 and not refused) or not data or data == "" then
                Nav:_fail("HTTP " .. tostring(status))
                return
            end
            local decoded
            local okDec, res = pcall(json.decode, data)
            if okDec then decoded = res end
            if type(decoded) ~= "table" then
                Nav:_fail("unparseable response")
                return
            end
            if decoded.status == "error" then
                -- no_tile / invalid_pos / no_path are ANSWERS, not outages --
                -- backing off on them would punish the server for telling us
                -- the truth about one spot. The field is `code` on the session
                -- API and `error_code` on the older one; report whichever came.
                Nav:_ok()
                Nav._lastError = decoded.code or decoded.error_code

                -- === WRONG SERVER: SAY SO, LOUDLY, AND STOP ================
                --
                -- flavour_mismatch means this nav server serves a different
                -- game than the one we are playing. Retrying cannot fix it --
                -- no amount of waiting turns a retail server into a Classic
                -- one -- and the ONLY safe answer is no route at all, because
                -- a route computed on the wrong world looks perfectly valid
                -- and walks the character into geometry that is not there.
                --
                -- Error, not Warn: this is a misconfiguration that will not
                -- resolve itself, and it names both sides so the fix is
                -- obvious from one log line.
                if Nav._lastError == "flavour_mismatch" then
                    Nav._flavourMismatch = true
                    AA.Log:Error("AANav",
                        "flavour mismatch: this server serves '%s' but we are playing '%s' "
                        .. "(the nav server). Point the nav address (Settings > Travel > Nav server) at a '%s' server, or start one with "
                        .. "--flavour %s. Navigation is disabled until then.",
                        tostring(decoded.server_flavour),
                        tostring(decoded.requested_flavour or Nav:Flavour()),
                        tostring(Nav:Flavour()), tostring(Nav:Flavour()))
                    return
                end

                -- === "loading" IS THE ONE ERROR WORTH WAITING FOR ==========
                --
                -- The server reads every tile of a map before it can answer for
                -- it, which on a large map outlasts our own REQUEST_TIMEOUT. It
                -- used to do that INSIDE the request, so a cold map produced a
                -- timeout that we reported as "no route" and then re-asked on
                -- the very next tick -- each retry queueing behind the same
                -- load. `loading` is the server saying "not yet, but soon"
                -- (owner, 2026-09-07: "so the bot knows that tiles are loading
                -- and not to continue to spam the nav server").
                --
                -- A SHORT backoff, not the outage one: the map really is coming,
                -- and the failure mode to avoid is re-asking 10x a second, not
                -- asking again in a moment. Info rather than Debug because a
                -- bot that appears to stall on a zone border is otherwise
                -- silent about the reason.
                if Nav._lastError == "loading" then
                    Nav._backoffUntil = GetTime() + LOADING_BACKOFF
                    AA.Log:Debug("AANav",
                        "map %s still loading its tiles, holding %.1fs before re-asking",
                        tostring(mapId), LOADING_BACKOFF)
                    return
                end

                if ringJudge("nopath", "with no path (" .. tostring(Nav._lastError) .. ")", nil, nil) == true then
                    return
                end
                if ringRetry("with no path (" .. tostring(Nav._lastError) .. ")", nil, false) then return end
                if avoidRetry("with no path (" .. tostring(Nav._lastError) .. ")", nil) then return end

                AA.Log:Debug("AANav", "no path (map %s): %s",
                    tostring(mapId), tostring(Nav._lastError))
                return
            end
            -- A retreat's judge sees a partial ringed route, and a complete one
            -- that still enters rings, BEFORE anything else happens to it.
            local judged
            if decoded.partial then
                judged = ringJudge("partial", "PARTIAL", decoded.session_id, decoded)
            elseif rings and (tonumber(decoded.avoid_crossed) or 0) > 0 then
                judged = ringJudge("crossed", "crossing " .. tostring(decoded.avoid_crossed)
                    .. " ring(s)", decoded.session_id, decoded)
            end
            if judged == true then return end
            if judged ~= "accept" then
                if decoded.partial and ringRetry("PARTIAL", decoded.session_id, true) then return end
                if decoded.partial and avoidRetry("PARTIAL", decoded.session_id) then return end
            end
            -- THE SERVER'S "steep" MARK (see Nav.SteepJudge, 2026-11-10): ask again at
            -- max_climb 30 at once, or answer "no route" for a route that still opens
            -- on a wall / a partial stub. The no-route path is the one every caller
            -- already strikes (AA.Unreachable, NAVEND); nothing new is invented here.
            do
                local classic = false
                pcall(function() classic = AA.Flavour and AA.Flavour:IsClassic() == true end)
                local pts = classic and toPoints(decoded) or nil
                local fx, fy = ex - sx, ey - sy
                local verdict, why, kind = Nav.SteepJudge(pts, decoded,
                    req.config and req.config.max_climb or nil, classic, (fx * fx + fy * fy) ^ 0.5)
                if verdict == "refuse" and kind == "short" and Nav._reverseWanted(sx, sy, sz, ex, ey, ez) then
                    verdict = nil     -- the far-end ask below may still make a walk of it
                end
                if verdict then
                    if type(decoded.session_id) == "string" then
                        pcall(function()
                            http:POST(Nav:Url() .. "/session/end",
                                json.encode(Nav:_stamp({ session_id = decoded.session_id })), function() end)
                        end)
                    end
                    local now = GetTime()
                    if verdict == "retry" then
                        Nav._steep = Nav.SteepArm(Nav._steep, { x = ex, y = ey }, sx, sy, now)
                        AA.Log:Debug("AANav", "route to (%.0f, %.0f) %s (steep_remaining %s): asking again with "
                            .. "max_climb %d.", ex, ey, why, tostring(decoded.steep_remaining), Nav.STEEP_RETRY_CLIMB2)
                        Nav._inflight = false
                        Nav:_request(mapId, sx, sy, sz, ex, ey, ez, key, target, noAvoid, noRings, true)
                        return
                    end
                    -- REFUSED: no route. A stale corridor for this key is not served either.
                    Nav:_ok()
                    Nav._lastError = "steep_route"
                    if Nav._cache and Nav._cache.key == key then Nav._cache = nil end
                    Nav._inflight = false
                    if not Nav._steepSaid or (now - Nav._steepSaid) > 10 then
                        Nav._steepSaid = now
                        AA.Log:Debug("AANav", "route to (%.0f, %.0f) refused: %s -- no route.", ex, ey, why)
                    end
                    return
                end
            end
            -- Everything an ok answer does, as one step: the reverse ask below
            -- (A ROUTE UP THAT RUNS OUT IS ASKED DOWN) settles with ITS answer.
            local function settle(decoded)
                Nav:_ok()
                Nav._lastError = nil
                -- Record what the server said it actually used, so the GUI can
                -- show the clamped value rather than the requested one.
                Nav:_noteEffectiveTuning(decoded)
                Nav:_noteWallClearance(decoded, req)
                Nav:_noteGridRoute(decoded, req)
                -- What became of the object circles (obstacles_applied absent =
                -- a server too old to know them: said once, like the knobs).
                if req.obstacles then
                    local ap = tonumber(decoded.obstacles_applied)
                    Nav._obstaclesLast = { sent = #req.obstacles, applied = ap,
                        crossed = tonumber(decoded.obstacles_crossed), at = GetTime() }
                    if ap == nil and not Nav._obstaclesOldSaid then
                        Nav._obstaclesOldSaid = true
                        AA.Log:Warn("AANav", "AANav server not up to date, not compatible with feature: "
                            .. "route round game objects (needs v2.6.54 or newer). Steering still walks "
                            .. "round them. Restart the nav server so it updates.")
                    elseif ap ~= nil then
                        Nav._obstaclesOldSaid = nil
                        AA.Log:Debug("AANav", "objects: sent %d, applied %s, still crossed %s",
                            #req.obstacles, tostring(ap), tostring(decoded.obstacles_crossed))
                    end
                end
                -- What became of the rings we sent. avoid_applied absent = a server
                -- too old to know `avoid`; the caller decides what to say.
                local points = toPoints(decoded)
                if rings and type(rings.onAnswer) == "function" then
                    -- total / map / start / target: the detour cap's measurement
                    -- (navigation.lua _avoidDetour). Added 2026-10-15.
                    -- points: the corners, so the caller can tell WHICH of its
                    -- circles the route crosses (grind blacklist zones, 2026-11-11).
                    pcall(rings.onAnswer, tonumber(decoded.avoid_applied),
                        tonumber(decoded.avoid_crossed), #rings.circles,
                        { partial = decoded.partial and true or false, retriedBare = false,
                          total = tonumber(decoded.total_distance), map = mapId,
                          sx = sx, sy = sy, sz = sz, ex = ex, ey = ey, ez = ez, points = points })
                end
                if points then
                    -- `start` is where this corridor was asked FROM -- PathFor
                    -- refuses it once the player is elsewhere (2026-10-01).
                    -- the walk's copy is smoothed (Nav._forWalk); the session's consumed count below
                    -- stays the server's own waypoint count
                    Nav._cache = { key = key, points = Nav._forWalk(points), at = GetTime(), target = target,
                                   start = { x = sx, y = sy, z = sz } }
                end
                -- === THE SESSION IS A WINDOW, AND WE USED TO THROW IT AWAY =====
                --
                -- This closed the session unconditionally, with the note "we only
                -- ever wanted the first batch". A batch is NOT the whole path
                -- ([NAV-22.3]): the server answers with ~60 YARDS of corridor and
                -- sets `complete = false`, and the rest only ever arrives through
                -- /session/advance. Ending the session here made that continuation
                -- impossible, so every route longer than a batch stopped ~60 yd in
                -- and the follow reported "waypoints ran out N yd short".
                --
                -- MEASURED against the live server 2026-09-24 (classic_beta, map 0,
                -- (-9183,115,75) -> (-9350,247,64), spacing 2.0):
                --
                --   /session/start   31 wp, complete=false, 151.6 yd short
                --   /session/advance 31 wp, complete=false,  90.8 yd short
                --   /session/advance 31 wp, complete=false,  31.7 yd short
                --   /session/advance 17 wp, complete=false,   0.0 yd short
                --   /session/advance  1 wp, complete=TRUE
                --   -> 111 waypoints, 214.6 yd delivered of a 216.9 yd route
                --
                -- That also RETIRES the "DO NOT drain /session/advance" note that
                -- used to sit on Nav:PathFor, and [NAV-23.7]'s finding that advance
                -- "walks BACKWARDS". Both were real observations of the WRONG
                -- REQUEST SHAPE. Reproduced exactly: sending `pos` and omitting
                -- `consumed_index` returns one waypoint 257.6 yd from the target,
                -- BEHIND the start. The documented keys are `session_id`,
                -- `consumed_index`, `current_pos` ([NAV-4.1]) -- with those it
                -- streams the route cleanly, in order, to completion.
                --
                -- So: keep the session open while there is more to come, and close
                -- it the moment there is not. Sessions are still a server-side
                -- resource (/health counts them), which is why every exit path --
                -- completion, a new request, Invalidate, failure -- ends it.
                local sid = decoded.session_id or decoded.sessionId
                Nav._lastSid = sid
                if sid and decoded.complete == false then
                    Nav._session = {
                        id       = sid,
                        consumed = points and #points or 0,
                        target   = target,
                        mapId    = mapId,
                        key      = key,
                        at       = GetTime(),
                    }
                else
                    Nav._session = nil
                    if sid then Nav:_endSession(sid) end
                end
            end
            -- NOT for a partial a retreat's judge has accepted: the far-end ask
            -- carries no rings, and a complete answer from it would REPLACE
            -- the ring-clean part with a route through the camps.
            if decoded.partial and judged ~= "accept" and not Nav._climbCut(decoded)
               and Nav._reverseWanted(sx, sy, sz, ex, ey, ez) then
                Nav:_askReverse(mapId, sx, sy, sz, ex, ey, ez, decoded, settle)
                return
            end
            settle(decoded)
        end)
    end)
    if not ok then
        self._inflight = false
        self:_fail("POST threw")
    end
end

-- === THE SHIM ============================================================

local function sq(a, b) local d = a - b return d * d end

function Nav:GenerateLocalPath(mapId, sx, sy, sz, ex, ey, ez, _unused, _smooth)
    if type(sx) ~= "number" or type(ex) ~= "number" then return nil end

    local resolved = self:ResolveMapId(mapId)
    if not resolved then return nil end

    local key = ("%d:%d:%d:%d"):format(resolved,
        math.floor(ex), math.floor(ey), math.floor(ez))

    local c = self._cache
    local fresh = false
    if c and c.key == key and (GetTime() - c.at) < PATH_TTL then
        fresh = true
    elseif c and c.target then
        -- Same destination, moved slightly (a chasing target): keep using the
        -- path while the refresh is in flight rather than dropping to a
        -- straight line every time the enemy takes a step.
        local moved = sq(c.target.x, ex) + sq(c.target.y, ey) + sq(c.target.z, ez)
        if moved <= (TARGET_MOVED * TARGET_MOVED) and (GetTime() - c.at) < PATH_TTL then
            fresh = true
        end
    end

    if not fresh then
        local seq = self._loopSeq
        self:_request(resolved, sx, sy, sz, ex, ey, ez, key,
            { x = ex, y = ey, z = ez })
        -- REFUSED BY THE LOOP GUARD (_loopAllow): the identical ask has gone out
        -- three times already. For a caller that only wants the corridor (a
        -- rotation polling path() at a target that is standing still) the last
        -- answer to that very ask IS the answer, so it is served rather than
        -- degraded to the engine's straight line. A MOVE is failed by its own layer:
        -- AA.Travel:TryRoute reads LoopSeq and never looks at this return.
        if self._loopSeq ~= seq and c and c.key == key and c.points and c.start
           and type(sy) == "number" and type(sz) == "number"
           and loopNear(sx, sy, sz, c.start.x, c.start.y, c.start.z, LOOP_SAME_YD) then
            return c.points
        end
    end

    -- ONLY serve the cache when it is a path to the place being ASKED FOR.
    --
    -- DEFECT, found 2026-07-31 walking mailbox -> bank: this used to be
    -- `if c and c.points then return c.points end` with no key check at all, so
    -- the first request for a NEW destination was answered with the PREVIOUS
    -- destination's corridor. `fresh` was computed correctly right above and
    -- then ignored. The bot walked confidently back to the mailbox it had just
    -- left, and every consumer -- the engine, steering, Travel -- had no way to tell,
    -- because a path to the wrong place looks exactly like a path.
    --
    -- `fresh` already means "cached, for this key (or a target that has barely
    -- moved), and not stale", which is precisely the condition for serving it.
    if fresh and c and c.points then
        self._stats.hits = self._stats.hits + 1
        return c.points
    end
    self._stats.misses = self._stats.misses + 1
    -- nil is a real answer: the engine substitutes a straight line for this tick.
    return nil
end

-- The cached corridor for a SPECIFIC destination, or nil. Lets a one-shot
-- caller poll for its own route without having to trust that whatever is in the
-- cache belongs to it.
-- === TYPED PATH OUTCOMES =================================================
--
-- Callers currently infer what happened from the SHAPE of the return: nil means
-- no route, one waypoint means... something. That inference is the source of the
-- long-running "out of waypoints but Xyd from dest" confusion, and of the 2026-08-20
-- bug where a one-waypoint corridor -- a correct answer for a straight shot --
-- was rejected as no route at all (see the comment inside PathFor).
--
-- So name the outcomes. ADDITIVE ONLY: PathFor's return is unchanged and no
-- existing caller has to move. Consumers that want to branch on the outcome ask
-- ClassifyPath; consumers that do not, carry on as before.
--
-- Deliberately NOT a copy of TrinityCore's PathType bitmask. We only distinguish
-- what we can actually observe from an AANav response, and inventing states we
-- cannot detect would be worse than having none -- a caller would branch on a
-- value that never occurs.
Nav.PathType = {
    NONE    = 0,   -- no route: nil points, or an empty list
    DIRECT  = 1,   -- exactly one waypoint: a straight shot, nothing to turn around
    ROUTED  = 2,   -- two or more waypoints: real corners to follow
    PARTIAL = 4,   -- the server said partial -- it goes SOME of the way, not all
}

-- Classify a PathFor result. `resp` is optional: pass the raw response and a
-- partial route is reported as PARTIAL, omit it and the classification is based
-- on the waypoint list alone.
--
-- Returns type, waypointCount.
function Nav:ClassifyPath(points, resp)
    local T = Nav.PathType
    local n = (type(points) == "table") and #points or 0
    if n == 0 then return T.NONE, 0 end
    local partial = false
    if type(resp) == "table" then
        pcall(function() partial = resp.partial and true or false end)
    end
    if partial then return T.PARTIAL, n end
    -- A TWO-POINT PATH IS A STRAIGHT LINE. It is start plus destination with
    -- nothing between them, so calling it ROUTED made the logs claim the mesh
    -- had routed us around geometry when it had done no such thing -- and
    -- "did the route bend, or did we walk through the pillar" is the exact
    -- question this classifier was added to answer.
    if n <= 2 then return T.DIRECT, n end
    return T.ROUTED, n
end

-- Human-readable, for logs and probes.
function Nav:PathTypeName(t)
    local T = Nav.PathType
    if t == T.NONE then return "NONE" end
    if t == T.DIRECT then return "DIRECT" end
    if t == T.ROUTED then return "ROUTED" end
    if t == T.PARTIAL then return "PARTIAL" end
    return "?"
end

function Nav:PathFor(ex, ey, ez, mapId)
    local resolved = self:ResolveMapId(mapId)
    if not resolved then return nil end
    local key = ("%d:%d:%d:%d"):format(resolved,
        math.floor(ex), math.floor(ey), math.floor(ez))
    local c = self._cache
    -- ONE WAYPOINT IS A VALID CORRIDOR (fixed 2026-08-20).
    --
    -- This required >= 2 and returned nil otherwise, which rejected every short
    -- route the server answers correctly. AANav emits the CORNERS to walk, from
    -- findStraightPath -- so a straight shot with nothing to turn around has
    -- exactly one: "go to the target". session_cache.cpp:521 says so outright:
    -- "0 corners means we're right on top of the corridor start or very close to
    -- the target. Synthesize a waypoint to the target."
    --
    -- MEASURED: a 10-yard hop on map 2444 answers status=ok, corridor=true,
    -- partial=false, waypoints=[1]. Rejecting that surfaced as "AANav gave no
    -- corridor (AANav returned no route)" while the server was working perfectly.
    --
    -- ~~DO NOT "fix" this by draining /session/advance for more waypoints.~~
    -- SUPERSEDED 2026-09-24, and the correction matters more than the note.
    -- `total_waypoints` IS the corridor's poly count, so that half stands. But
    -- "draining would loop collecting duplicates, because nothing moves while
    -- it drains" described draining ON THE SPOT with a stale position and the
    -- wrong field names -- not a window advanced from the character's LIVE
    -- position as it walks. Measured to completion against the live server
    -- with the documented keys: see Nav:Continue and the stream recorded on
    -- the /session/start handler above. The window is now built; a batch is
    -- ~60 yd of corridor and `complete` is what says whether more is owed.
    if c and c.key == key and type(c.points) == "table" and #c.points >= 1 then
        -- === ONLY FROM WHERE IT WAS ASKED (2026-10-01) =====================
        --
        -- MEASURED live: a trip to (-9098,411,92) asked from (-9326,132) was
        -- served the corridor cached two minutes earlier for the SAME
        -- destination from (-9434,48) -- 137 yd away -- because this cache was
        -- keyed on the destination alone. Travel took it before the fresh reply
        -- landed and the bot ran ~60 yd the wrong way to the old start, then
        -- U-turned (owner: "runs the path and then spins around"). A corridor
        -- is an answer to "from HERE to there".
        --
        -- A fresher request for this route still in flight wins: wait for it.
        if self._inflight and (self._inflightAt or 0) > (c.at or 0) then return nil end
        -- An unknown start is not trusted -- a nil is a question.
        local st = c.start
        if not st then return nil end
        local px, py
        pcall(function() px, py = AA.ObjectManager:GetPlayerPosition() end)
        if not px then return nil end
        local dx, dy = px - st.x, py - st.y
        if (dx * dx + dy * dy) > (CACHE_START_MAX * CACHE_START_MAX) then return nil end
        return c.points
    end
    return nil
end

-- === WORLD ROUTE =========================================================
--
-- GET /world-route -- the cross-continent plan. This is the ONE endpoint here
-- that is not part of the GenerateLocalPath shim above: the shim answers "how
-- do I walk across THIS map", /world-route answers "which maps do I cross, and
-- by what -- boat, portal, flight master, teleport". The plan comes back as a
-- `legs` array plus a SEPARATE advisory `teleports` array; executing them is
-- aa/systems/navigation.lua's job (Nav:WorldMoveTo), not this file's.
--
-- PORTED FROM V1 aanav_client.lua:581 (AANavClient:RequestWorldRoute): same
-- query string, same "200 AND resp.status == 'ok'" acceptance test. Three
-- things are V2's rather than V1's, each for a stated reason:
--
--   * the URL comes from self:Url(), so the httpsOnly/Daemonic-proxy case and
--     the "resolve LATE, never cache at load" rule the rest of this file is
--     built on apply here too. V1's GetUrl() had neither.
--
--   * a TIMEOUT LATCH, which V1 has nowhere. This endpoint specifically is
--     known to WEDGE: docs/superpowers/plans/2026-08-01-aanav-worldroute-fix-
--     and-rollout.md traces a 0-byte, never-answering /world-route to the
--     server blocking inside printf on an undrained stdout pipe
--     (main.cpp:3054-3063 print BEFORE set_content at 3064). A callback that
--     never fires would leave the journey waiting forever with nothing in the
--     log, which is the exact failure mode this project keeps paying for. The
--     latch turns it into a named, logged failure. Same device CheckHealth
--     already uses below.
--
--   * failures do NOT go through Nav:_fail. That is the PATH shim's circuit
--     breaker; backing local pathing off for 30s because the world graph is
--     unloaded would punish an endpoint that is working perfectly.
--
-- A 503/no_graph answer is a REAL, EXPECTED runtime state, not a bug in this
-- call: main.cpp:1171 disables /world-route outright when world_graph.json
-- fails to load, and says so on the server console. It is reported by name so
-- the log says "the server has no world graph" rather than "route failed".
--
-- CALLBACK CONTRACT: callback(resp, err).
--   success -> resp = the decoded body (.legs, .teleports, .total_cost), err nil
--   failure -> resp = nil, err = a short non-nil reason string
-- Never both, never neither, and exactly once.
local WORLD_ROUTE_TIMEOUT = 20

-- ONE GET, IN THE SHAPE THIS UNLOCKER TAKES (review 2026-11-30). Every other
-- call in this file is a POST, whose shape (url, body, cb) is the same on both
-- unlockers. GET is not:
--   NilName  Host.HTTP is NilName's own HTTP object, documented as
--            HTTP:GET(url, headers, callback) -- headers a TABLE of strings
--            (MD/03-api/unlocker-apis.md [UNL-2.14]). A 2-argument call hands
--            the callback over as the headers and passes no callback at all.
--   Daemonic adapters/daemonic/payload.lua's HTTP:GET(url, cb) -- the Host
--            contract's shape (adapters/HOST-CONTRACT.md).
-- An unrecognised host gets the contract's shape.
function Nav:_get(url, cb)
    local u = Host and (Host.unlocker or Host.name)
    if type(u) == "string" and u:lower() == "nilname" then
        return http:GET(url, { "Accept: application/json" }, cb)
    end
    return http:GET(url, cb)
end

function Nav:RequestWorldRoute(fromMap, fromX, fromY, toMap, toX, toY, faction, callback)
    local function done(resp, err)
        if callback then pcall(callback, resp, err) end
    end

    if not (http and json) then
        AA.Log:Warn("AANav", "world route: no HTTP transport")
        done(nil, "no HTTP transport")
        return
    end

    local url = self:_stampQuery(self:Url() .. "/world-route"
        .. "?from_map=" .. tostring(fromMap)
        .. "&from_x=" .. tostring(fromX)
        .. "&from_y=" .. tostring(fromY)
        .. "&to_map=" .. tostring(toMap)
        .. "&to_x=" .. tostring(toX)
        .. "&to_y=" .. tostring(toY)
        .. "&faction=" .. tostring(faction))

    -- One-shot latch shared by the timeout and the response, so exactly one of
    -- them can deliver.
    local fired = false
    local function deliver(resp, err)
        if fired then return end
        fired = true
        done(resp, err)
    end

    C_Timer.After(WORLD_ROUTE_TIMEOUT, function()
        if fired then return end
        AA.Log:Error("AANav",
            "world route: no response after %ds from the nav server. The server may be wedged "
            .. "(known /world-route stdout-pipe hang), or unreachable.",
            WORLD_ROUTE_TIMEOUT)
        deliver(nil, "no response")
    end)

    local okCall = pcall(function()
        Nav:_get(url, function(status, data)
            if fired then return end

            local decoded
            if data and data ~= "" then
                local okDec, res = pcall(json.decode, data)
                if okDec and type(res) == "table" then decoded = res end
            end

            if status ~= 200 then
                -- The server's own error body names the cause; 503/no_graph is
                -- "world graph not loaded", which is a configuration state on
                -- the server, not a transient outage. serializeError puts it in
                -- `code`; the in-handler error branch uses `error`. Read both.
                local code = decoded and (decoded.code or decoded.error)
                local msg  = decoded and decoded.message
                -- NOT "no graph": the licence refusal is a temporary outage
                -- (Nav:_licenceDown), and its reason must not be remembered as
                -- the server lacking the feature (quest_engine _xmapServerLacks).
                if decoded and (decoded.code == Nav.LICENCE_CODE or decoded.error_code == Nav.LICENCE_CODE) then
                    Nav:_licenceDown()
                    deliver(nil, Nav.LICENCE_CODE)
                    return
                end
                if code == "no_graph" or status == 503 then
                    AA.Log:Error("AANav",
                        "world route unavailable: the nav server has no world graph loaded "
                        .. "(/world-route is disabled server-side). %s",
                        tostring(msg or "world_graph.json missing or failed to parse"))
                    deliver(nil, "no_graph")
                    return
                end
                AA.Log:Error("AANav", "world route failed: HTTP %s%s",
                    tostring(status),
                    code and (" (" .. tostring(code) .. ": " .. tostring(msg) .. ")") or "")
                deliver(nil, "HTTP " .. tostring(status))
                return
            end

            if type(decoded) ~= "table" then
                AA.Log:Error("AANav", "world route: unparseable response body")
                deliver(nil, "unparseable response")
                return
            end

            if decoded.status ~= "ok" then
                -- A routing ANSWER, not an outage: no_route / no_node / bad
                -- params. Reported at Warn, with the server's own words.
                local code = decoded.error or decoded.code or "?"
                AA.Log:Warn("AANav", "world route: %s (%s)",
                    tostring(code), tostring(decoded.message or ""))
                deliver(nil, tostring(code))
                return
            end

            local n = 0
            if type(decoded.legs) == "table" then n = #decoded.legs end
            AA.Log:Debug("AANav", "world route: %d legs, cost=%s", n,
                tostring(decoded.total_cost or "?"))
            deliver(decoded, nil)
        end)
    end)

    if not okCall then
        AA.Log:Error("AANav", "world route: GET threw")
        deliver(nil, "GET threw")
    end
end

-- Shadow the native inside the engine's environment only. LNENV inherits the real
-- one from _G, so this never touches the client global -- other addons and
-- NilName's own scripts keep the untouched native.
function Nav:Install()
    local host = AA.EngineHost
    local env = host and host.ENV
    if not env then
        AA.Log:Warn("AANav", "engine env unavailable, shim not installed.")
        return false
    end
    if self._installed then return true end
    self._native = rawget(env, "GenerateLocalPath") or env.GenerateLocalPath
    env.GenerateLocalPath = function(...) return Nav:GenerateLocalPath(...) end
    self._installed = true
    AA.Log:Debug("AANav", "GenerateLocalPath routed to the nav server")
    return true
end

function Nav:Uninstall()
    local host = AA.EngineHost
    local env = host and host.ENV
    if not (env and self._installed) then return end
    -- rawset to nil so the inherited native shows through again.
    rawset(env, "GenerateLocalPath", nil)
    self._installed = false
    AA.Log:Debug("AANav", "GenerateLocalPath restored to the native.")
end

function Nav:CheckHealth(callback)
    if not (http and json) then
        if callback then callback(false, "no HTTP transport") end
        return
    end
    local done = false
    C_Timer.After(REQUEST_TIMEOUT, function()
        if done then return end
        done = true
        Nav._online = false
        if callback then callback(false, "no response") end
    end)
    pcall(function()
        http:POST(self:Url() .. "/health", "", function(status, data)
            if done then return end
            done = true
            if status == 200 and data and data ~= "" then
                local ok, resp = pcall(json.decode, data)
                if ok and type(resp) == "table" and resp.status == "ok" then
                    Nav._online = true
                    Nav._build = resp.build_version
                    Nav._maps = resp.maps_loaded
                    -- Server-published tuning defaults, so the GUI can show
                    -- the real range instead of hardcoding one that drifts.
                    -- ABSENT ON A PRE-SMOOTHING SERVER -- v2.6.21 publishes
                    -- neither, measured -- so nil here means "this build does
                    -- not support smoothing", not "the value is zero", and
                    -- the panel must not render a 0-100 slider off it.
                    Nav._smoothDefault = tonumber(resp.default_smooth_pct)
                    Nav._smoothRange = type(resp.smooth_pct_range) == "table"
                        and resp.smooth_pct_range or nil
                    Nav._supportsSmoothing = (Nav._smoothDefault ~= nil)
                    -- Road + edge contract (server spec C5), same reasoning.
                    -- road_overlay is keyed BY FLAVOUR: it is how the panel
                    -- tells "road centring is off because you asked" from
                    -- "this flavour has no road data" (classic_beta, until
                    -- its roads_all.json exists).
                    --
                    -- TRI-STATE, and nil is a question, not a no: a server
                    -- that predates C5 (v2.6.23 and older, measured) says
                    -- nothing about roads. That must leave the slider live --
                    -- retail HAS road data on those builds -- rather than
                    -- greying it out on a guess. Only an explicit false
                    -- disables it.
                    Nav._roadDefault = tonumber(resp.default_road_weight)
                    Nav._roadRange = type(resp.road_weight_range) == "table"
                        and resp.road_weight_range or nil
                    Nav._edgeDefault = tonumber(resp.default_edge_caution)
                    Nav._edgeRange = type(resp.edge_caution_range) == "table"
                        and resp.edge_caution_range or nil
                    local overlay = nil
                    if type(resp.road_overlay) == "table" then
                        local v = resp.road_overlay[Nav:Flavour() or ""]
                        if type(v) == "boolean" then overlay = v end
                    end
                    Nav._roadOverlay = overlay
                    -- === THE FLAVOUR LATCH CLEARS HERE ====================
                    --
                    -- /health is deliberately exempt from the server's flavour
                    -- check, precisely so it can still be reached when we are
                    -- locked out -- otherwise the one call that could tell us
                    -- we are pointed at the wrong server would be refused by
                    -- the wrong server.
                    --
                    -- A server that does not report a flavour is a PRE-FLAVOUR
                    -- build: it is served as before, so the latch is cleared
                    -- rather than left stuck on an older deployment.
                    Nav._serverFlavour = resp.flavour
                    local mine = Nav:Flavour()
                    local declared = (type(resp.flavour) == "string"
                        and resp.flavour ~= "" and resp.flavour) or nil

                    -- === A PRE-FLAVOUR SERVER IS ONLY SAFE FOR RETAIL =====
                    --
                    -- CORRECTED 2026-09-21. This used to treat ANY server that
                    -- does not declare a flavour as "serve it as before", which
                    -- is right for retail and actively dangerous everywhere
                    -- else: every mesh that server holds was built from retail,
                    -- and MAP IDS COLLIDE -- map 0 is Azeroth on retail AND on
                    -- Classic.
                    --
                    -- DEMONSTRATED against the live server (v2.6.19, which
                    -- reports no flavour), asking as classic_beta from the test
                    -- character's real position in Elwynn:
                    --
                    --     POST /session/start {"map":0,...,"flavour":"classic_beta"}
                    --     -> HTTP 200, status ok, 60 waypoints, corridor:true,
                    --        terrain:"indoor"
                    --
                    -- A confident route, on the wrong world's geometry, with
                    -- "indoor" returned for an open field. Worse still, retail's
                    -- map 0 is POST-Cataclysm and 1.60 is vanilla, so this is
                    -- not a near-miss -- it is a different continent in places.
                    --
                    -- Refusing costs a Classic client nothing it actually had:
                    -- there are no Classic meshes on that server to lose. It
                    -- turns a silently wrong path into an honest "no route",
                    -- which is the only answer that can be debugged.
                    --
                    -- UNKNOWN FLAVOUR STILL SERVES, matching every other
                    -- flavour decision in this codebase: `mine` is nil on a
                    -- client we cannot identify, and there the retail path is
                    -- the only one that has ever worked.
                    -- === A MULTI-FLAVOUR SERVER ADVERTISES A LIST =========
                    --
                    -- ADDED 2026-09-23 for AANav v2.6.21, which serves more than
                    -- one flavour from a single process and loads each on demand.
                    -- Its /health now carries BOTH:
                    --
                    --     "flavour":  "retail"                      <- the one live now
                    --     "flavours": ["retail","classic_beta"]     <- all it can serve
                    --     "flavours_live": 1
                    --
                    -- Comparing only against `flavour` refused such a server for
                    -- every flavour except whichever happened to be loaded first
                    -- -- measured: a classic_beta client was refused by a server
                    -- that served it correctly when asked directly.
                    --
                    -- VERIFIED before writing this, on the live server, same
                    -- coordinates, both flavours:
                    --
                    --   flavour=classic_beta -> 9 waypoints,  48.2yd, indoor
                    --   flavour=retail       -> 10 waypoints, 44.2yd, outdoor
                    --
                    -- Two different answers for identical input is the proof it
                    -- is really holding two meshes, not relabelling one.
                    --
                    -- The list is checked FIRST and the single field remains the
                    -- fallback, so a pre-2.6.21 server behaves exactly as before.
                    local serves = {}
                    if type(resp.flavours) == "table" then
                        for i = 1, #resp.flavours do
                            local f = resp.flavours[i]
                            if type(f) == "string" and f ~= "" then serves[f] = true end
                        end
                    end
                    Nav._serverFlavours = next(serves) and serves or nil

                    local ok
                    if not mine then
                        -- Unknown client: the retail path is the only one that
                        -- has ever worked. Unchanged.
                        ok = true
                    elseif next(serves) then
                        ok = serves[mine] and true or false
                    elseif declared then
                        ok = (declared == mine)
                    else
                        ok = (mine == "retail")
                    end

                    if ok then
                        if Nav._flavourMismatch then
                            AA.Log:Info("AANav", "flavour matches again (%s), "
                                .. "navigation re-enabled.", tostring(declared or "undeclared"))
                        end
                        Nav._flavourMismatch = false
                    else
                        if not Nav._flavourMismatch then
                            if next(serves) then
                                local names = {}
                                for f in pairs(serves) do names[#names + 1] = f end
                                table.sort(names)
                                AA.Log:Error("AANav", "this server serves [%s] "
                                    .. "and we are '%s', navigation refused.",
                                    table.concat(names, ", "), tostring(mine))
                            elseif declared then
                                AA.Log:Error("AANav", "this server serves '%s' "
                                    .. "meshes and we are '%s', navigation refused.",
                                    tostring(declared), tostring(mine))
                            else
                                AA.Log:Error("AANav", "this server declares no "
                                    .. "flavour, so its meshes are retail, and we "
                                    .. "are '%s', so navigation is refused. Map ids "
                                    .. "collide, so it would answer with a "
                                    .. "confident route through geometry that is "
                                    .. "not there.", tostring(mine))
                            end
                        end
                        Nav._flavourMismatch = true
                    end
                    Nav:_fireTuningInfo()
                    if callback then callback(true, resp) end
                    return
                end
            end
            Nav._online = false
            if callback then callback(false, "bad response") end
        end)
    end)
end

function Nav:IsOnline() return self._online end
function Nav:Stats() return self._stats end

function Nav:Init()
    -- Deferred: _config.lua has not run yet at boot (see Url above), so an
    -- immediate check would probe the fallback host and log a misleading
    -- "unreachable" for a server that is fine.
    C_Timer.After(3, function() pcall(function() Nav:_firstCheck() end) end)
end

function Nav:_firstCheck()
    self:CheckHealth(function(ok, resp)
        if ok then
            AA.Log:Debug("AANav", "server online %s (%s maps loaded)",
                tostring(Nav._build or "?"), tostring(Nav._maps or "?"))
        else
            AA.Log:Warn("AANav", "nav server unreachable (%s)",
                tostring(resp))
        end
    end)
end

AA.Nav = Nav
return Nav
