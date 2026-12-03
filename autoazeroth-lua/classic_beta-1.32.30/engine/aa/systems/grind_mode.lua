-- aa/systems/grind_mode.lua -- AA.GrindMode, the runtime of Grinding v1.
--
-- docs/superpowers/specs/2026-10-21-grinding-v1-design.md, D1 and D5. This is
-- the quest engine's grind SOURCE: Grinding's OnStart calls
-- GrindMode:Begin(route, cfg), which starts AA.QuestEngine with
-- { grind = GrindMode }. The engine keeps its whole Tick -- defend, flee,
-- rest, loot, pull control, death recovery, the town stop and the vendor
-- gate -- and asks this file three things:
--
--   Act(qe)       what to do when nothing above owns the tick: grind the
--                 leash circle round the current waypoint, walk to it, or hold
--   Accept(unit)  is this unit worth pulling (GrindLogic.Accept on its facts)
--   Arrived(qe)   the walk reached the waypoint: the cursor moves on
--
-- plus the town-trip hooks (ErrandTick, BeforeVendor, VendorSlot), which are
-- AA.GrindErrands' (aa/systems/grind_errands.lua).
--
-- Act's order: stop guard (the ladder finished) -> ladder -> a PvP-flagged
-- enemy player (AA.FlaggedResponse) -> rare first -> grind or walk. Every decision is GrindLogic's
-- (pure); this file reads the client and keeps the state.
--
-- NOT HERE: stop at level / after minutes / after deaths are Settings >
-- Safety's (aa/systems/safety.lua, on AA.running whatever script runs), and
-- the Exploration errands are AA.Exploration's, asked by the engine's own
-- gate ABOVE Act -- so they run while grinding as they do while questing.
local Host, AA = ...

local GM = { name = "GrindMode" }
AA.GrindMode = GM

local LOG = "Grinding"

GM.cfg = {
    ARRIVE_YD = 6,          -- a waypoint is reached within this (spec D5, call)
    EDGE_YD = 10,           -- a mob counts this far inside the leash (QE's GRIND_EDGE_YD)
    FACT_TTL = 5,           -- s a unit's facts are trusted (spec risk 3)
    BORROWS_PER_TICK = 6,   -- token borrows for new facts per Act / pull lookup burst
    UNENGAGED_WALK_S = 8,   -- s of walking after a grind act engaged nothing
    CFG_REFRESH_S = 2,      -- s between re-reads of the panel's settings
    IDLE_GAP_S = 2,         -- a longer gap between Acts restarts a zone's idle clock
    EMPTY_ZONE_S = 2,       -- s inside a zone with nothing to pull before the next zone
}

local function now()
    local t = 0
    pcall(function() t = GetTime() end)
    return tonumber(t) or 0
end

-- Run fn on the next frame (out of the engine's own tick), or now.
local function defer(fn)
    local okT = pcall(function() C_Timer.After(0, fn) end)
    if not okT then pcall(fn) end
end

local function unwrap(v)
    if AA.Unwrap then
        local ok, u = pcall(AA.Unwrap, v)
        if ok then return u end
        return nil
    end
    return v
end

local function unum(v)
    if AA.UnwrapNum then
        local ok, u = pcall(AA.UnwrapNum, v)
        if ok then return tonumber(u) end
        return nil
    end
    return tonumber(v)
end

local function playerPos()
    local x, y, z
    pcall(function() x, y, z = AA.ObjectManager:GetPlayerPosition() end)
    x, y, z = tonumber(x), tonumber(y), tonumber(z)
    if not (x and y) then return nil end
    return x, y, z or 0
end

local function playerLevel()
    local lv
    pcall(function() lv = unum(UnitLevel("player")) end)
    if lv and lv > 0 then return lv end
    return nil
end

local function ptrOf(u)
    local p
    pcall(function() p = u.truePointer or u.pointer end)
    if p == nil or type(p) == "table" or type(p) == "boolean" then return nil end
    return p
end

local function npcIdOf(g)
    if type(g) ~= "string" then return nil end
    return tonumber(g:match("^%a+%-%d+%-%d+%-%d+%-%d+%-(%d+)%-"))
end

local function pt(p)
    if type(p) ~= "table" then return nil end
    return tonumber(p.x or p[1]), tonumber(p.y or p[2]), tonumber(p.z or p[3]) or 0
end

-- ---------------------------------------------------------------- lifecycle

function GM:Active() return self._st ~= nil end

-- The circle in which mobs are the grind's own business and are NOT avoided
-- (owner / tester, 2026-11-10: "during grind, any mobs within the radius +10
-- radius should NOT be avoided"). It is the leash circle the scan picks from:
-- a Radius Farm centre's radius + EDGE_YD, a route point's effective leash.
-- -> { x, y, r } or nil (not grinding, or no point to read).
function GM:AvoidExemptCircle()
    local st = self._st
    if not st then return nil end
    local cen = st.centre
    if cen and type(cen.x) == "number" and type(cen.y) == "number" and tonumber(cen.radius) then
        return { x = cen.x, y = cen.y, r = cen.radius + self.cfg.EDGE_YD }
    end
    local x, y = pt(st.points and st.points[st.cursor])
    if not (x and y) then return nil end
    local cfg = self:Cfg()
    local ranged = false
    pcall(function() ranged = AA.QuestMover and AA.QuestMover.Mode and AA.QuestMover:Mode() == "ranged" end)
    local leash = AA.GrindLogic.EffectiveLeash(cfg.leash, cfg.rangedBonus, ranged)
    return { x = x, y = y, r = leash }
end

-- The settings, re-read from `self._cfgSrc` (a function) every CFG_REFRESH_S
-- so a panel change takes effect on a running grind.
function GM:Cfg()
    local st = self._st
    if not st then return (AA.GrindLogic and AA.GrindLogic.Defaults()) or {} end
    local t = now()
    if type(self._cfgSrc) == "function" and (not st.cfgAt or t - st.cfgAt >= self.cfg.CFG_REFRESH_S) then
        local okC, c = pcall(self._cfgSrc)
        if okC and type(c) == "table" then st.cfgVal = c end
        st.cfgAt = t
    end
    return st.cfgVal or {}
end

local function loadRoute(key)
    if not (AA.Routes and AA.Routes.Points) then return nil, "AA.Routes is not loaded" end
    if type(key) ~= "string" or key == "" or key == "none" then return nil, "no grind route selected" end
    local okP, pts, meta = pcall(AA.Routes.Points, AA.Routes, key)
    if not okP or type(pts) ~= "table" then return nil, ("route %s could not be read"):format(tostring(key)) end
    -- A route that carries a grind centre (Route Recorder > Grind centre, WoW:
    -- Forever only -- GetRouteCentre answers nil elsewhere) is grinded round
    -- that point, so one recorded point is enough.
    -- A Radius Farm can hold several zones (AA.Grind.GetRouteZones; zone 1 is
    -- the centre above): one point per zone is enough.
    local centre, zones, moveon
    pcall(function() centre = AA.Grind and AA.Grind.GetRouteCentre and AA.Grind.GetRouteCentre(key) end)
    if centre then
        pcall(function() zones, moveon = AA.Grind.GetRouteZones(key) end)
        if not (type(zones) == "table" and #zones > 0) then zones = { centre } end
    end
    if #pts < (centre and 1 or 2) then
        return nil, ("route %s has %d point(s) -- it needs at least 2"):format(tostring(key), #pts)
    end
    return pts, meta or {}, centre, zones, moveon
end

-- ---------------------------------------------------------------- blacklist zones
--
-- docs/superpowers/specs/2026-11-11-grind-blacklist-zones-design.md. A grinding
-- route's @grindblacklist lines (meta.grindblacklist, routes.lua) are circles
-- the bot stays out of: a mob inside one is not pulled (Accept), a route point
-- or Radius Farm zone centre inside one is skipped FORWARD (never back). Built
-- once per launch / route switch onto st.black; gone with the run (End), so
-- they never reach questing or any other script. No rows -> st.black is nil and
-- every path below is the old one.
local BLACK_PAD = 3   -- yd a mob must be clear of a circle's edge (spec: the 3 yd hysteresis)

-- meta.grindblacklist rows { x, y, z, radius, label } -> circles { x, y, z, r, label } | nil.
local function readCircles(meta)
    local rows = type(meta) == "table" and meta.grindblacklist or nil
    if type(rows) ~= "table" then return nil end
    local out = {}
    for _, row in ipairs(rows) do
        if type(row) == "table" then
            local x, y, z = tonumber(row.x), tonumber(row.y), tonumber(row.z)
            local r = tonumber(row.radius or row.r)
            if x and y and r and r > 0 then
                local lbl = (type(row.label) == "string" and row.label ~= "") and row.label or nil
                out[#out + 1] = { x = x, y = y, z = z, r = r, label = lbl }
            end
        end
    end
    if #out == 0 then return nil end
    return out
end

-- The circle holding (x, y, z) grown by `pad`, or nil. An unreadable z is not a
-- clear: the circle is tested flat (the 15 yd height gate skipped).
local function circleAt(circles, x, y, z, pad)
    if not (circles and x and y) then return nil end
    local G = AA.GrindLogic
    if z then return G.InCircle(circles, x, y, z, pad) end
    for i = 1, #circles do
        local c = circles[i]
        if c and G.InCircle({ c }, x, y, tonumber(c.z) or 0, pad) then return c end
    end
    return nil
end

-- The circle covering a route point / zone centre, or nil.
local function covering(circles, p)
    if not circles or type(p) ~= "table" then return nil end
    return circleAt(circles, tonumber(p.x or p[1]), tonumber(p.y or p[2]), tonumber(p.z or p[3]), 0)
end

local function circleName(c)
    return (c and c.label) and (" '" .. c.label .. "'") or ""
end

-- One log line per key for the life of the route (st.blackLogged).
local function noteOnce(st, key, warn, fmt, ...)
    st.blackLogged = st.blackLogged or {}
    if st.blackLogged[key] then return end
    st.blackLogged[key] = true
    if warn then AA.Log:Warn(LOG, fmt, ...) else AA.Log:Info(LOG, fmt, ...) end
end

-- The first entry of `list` at or ahead of index i (travelling like NextIndex:
-- a loop wraps, an open list ping-pongs -- its travel direction is "forward")
-- that no circle covers. Each covered entry passed calls onCovered(j, circle).
-- -> i, dir | nil (every entry covered).
local function forwardOutside(list, i, dir, loop, circles, onCovered)
    local c = covering(circles, list[i])
    if not c then return i, dir end
    if onCovered then onCovered(i, c) end
    local G, n = AA.GrindLogic, #list
    if loop ~= false then
        -- A loop: GrindLogic.NextOutside (one pass forward); dir stays 1.
        local j = G.NextOutside(list, i, 1, true, circles)
        if onCovered and j then
            local k = i % n + 1
            while k ~= j do
                local ck = covering(circles, list[k])
                if ck then onCovered(k, ck) end
                k = k % n + 1
            end
        end
        if j then return j, 1 end
        return nil
    end
    local j, d = i, dir
    for _ = 1, 2 * n do
        j, d = G.NextIndex(j, n, false, d)
        local cj = covering(circles, list[j])
        if not cj then return j, d end
        if onCovered then onCovered(j, cj) end
    end
    return nil
end

-- Looped Route: the cursor (i, dir) moved forward out of every circle. With no
-- point outside, it stays where it is (logged once; the fight break-off owns
-- the bot inside a circle). -> i, dir.
local function routeOutside(st, i, dir)
    if not st.black then return i, dir end
    local from = i
    local j, d = forwardOutside(st.points, i, dir, st.loop, st.black)
    if j then
        if j ~= from then
            local c = covering(st.black, st.points[from])
            noteOnce(st, c or "point", false, "route point %d is inside blacklist zone%s -- skipping ahead to point %d.",
                from, circleName(c), j)
        end
        return j, d
    end
    noteOnce(st, "allpoints", true, "every point of route '%s' is inside a blacklist zone -- holding at point %d.",
        tostring(st.meta and st.meta.name or st.key), from)
    return from, dir
end

-- Radius Farm: zone i (dir) moved forward to a zone whose centre is outside
-- every circle; each covered zone is logged once. -> i, dir | nil (all covered).
local function zoneOutside(st, i, dir)
    if not (st.black and st.zones) then return i, dir end
    return forwardOutside(st.zones, i, dir, st.loop, st.black, function(k, c)
        local z = st.zones[k]
        noteOnce(st, "zone:" .. k, false, "radius zone %d%s is inside blacklist zone%s -- skipped.",
            k, (z and z.label) and (" '" .. z.label .. "'") or "", circleName(c))
    end)
end

-- The zone to start on: the one whose centre is nearest the player, else 1.
local function startZone(zones)
    local px, py = playerPos()
    if not (px and type(zones) == "table" and #zones > 1) then return 1 end
    return AA.GrindLogic.Nearest(zones, px, py) or 1
end

-- Put a zone list on the state: the current zone, its centre, the move-on clock.
-- A start zone inside a blacklist circle moves forward to the next one outside;
-- with none outside st.allCovered is set (the caller ends the grind).
local function setZones(st, zones, moveon)
    st.zones = zones
    st.zone = zones and startZone(zones) or nil
    st.zoneDir, st.idleSince, st.lastActAt = 1, nil, nil
    st.allCovered = nil
    if zones and st.zone and st.black then
        local zi, zd = zoneOutside(st, st.zone, 1)
        if zi then st.zone, st.zoneDir = zi, zd else st.allCovered = true end
    end
    st.centre = zones and zones[st.zone] or nil
    st.moveon = moveon
    st.noWalkUntil, st.walkFails = nil, nil
    st.zoneStruck, st.allStruckLog = nil, nil
end

-- Nowhere legal to grind: every Radius Farm zone centre (setZones' allCovered)
-- or every Looped Route point inside a blacklist circle. The grind is refused
-- / ended with this reason rather than walking into a circle. -> why | nil.
local function allCoveredWhy(st, key)
    local name = tostring(st.meta and st.meta.name or key)
    if st.allCovered then
        return ("every radius zone of route '%s' is inside a blacklist zone"):format(name)
    end
    if not st.centre and st.black and type(st.points) == "table" and #st.points > 0
        and not forwardOutside(st.points, 1, 1, st.loop, st.black) then
        return ("every point of route '%s' is inside a blacklist zone"):format(name)
    end
    return nil
end

-- Load the route, put the cursor on the nearest point, start the engine.
-- `cfg` is the GrindLogic cfg table, or a function that returns it.
-- `step` is the ladder step this route is (GM:StartLadder), or nil.
-- -> ok, why.
function GM:Begin(routeKey, cfg, step)
    local pts, meta, centre, zones, moveon = loadRoute(routeKey)
    if not pts then return false, meta end
    return self:_launch(routeKey, pts, meta, zones, moveon, cfg, step)
end

-- Grind round an AREA that is no route file: `zone` = { x, y, z, radius }
-- (Grind Current Area, aa/scripts/grind-current-area.lua). The same runtime and
-- rules as a one-zone Radius Farm; opts = { key, name } (stats key / label).
-- -> ok, why.
function GM:BeginArea(zone, cfg, opts)
    opts = type(opts) == "table" and opts or {}
    local z = AA.Grind and AA.Grind.CleanArea and AA.Grind.CleanArea(zone)
    if not z then return false, "the area needs a readable centre and a radius" end
    local map
    pcall(function() map = tonumber(AA.Nav and AA.Nav:ResolveMapId()) end)
    local meta = { name = opts.name or "Current area", map = map, slots = {}, loop = true }
    return self:_launch(opts.key or "area:current", { { x = z.x, y = z.y, z = z.z } }, meta, { z }, nil, cfg, nil)
end

-- Move or resize the running AREA grind in place (BeginArea only).
-- -> ok, why.
function GM:UpdateArea(zone)
    local st = self._st
    if not (st and st.area) then return false, "no area grind is running" end
    local z = AA.Grind and AA.Grind.CleanArea and AA.Grind.CleanArea(zone)
    if not z then return false, "the area needs a readable centre and a radius" end
    st.points = { { x = z.x, y = z.y, z = z.z } }
    setZones(st, { z }, nil)
    return true
end

-- NO ROTATION, NO GRIND (Redridge test, 2026-11-29: a warrior with no rotation
-- loaded -- none starred to auto-load, so a reload left it bare -- was sent into
-- a gnoll camp and died three times on white swings, the only sign one log
-- line). The grinding scripts ask this before they start and refuse with an
-- on-screen message. A NIL IS A QUESTION: only a readable "no rotation" refuses;
-- with AA.Combat missing or its answer unreadable the start goes ahead.
GM.NO_ROTATION = "no combat rotation is loaded. Load one on the Rotations tab "
    .. "(star it to load it automatically on login), then start again"
function GM.RotationMissing()
    local C = AA.Combat
    if not (C and type(C.HasRotation) == "function") then return nil end
    local ok, has = pcall(C.HasRotation, C)
    if ok and has == false then return GM.NO_ROTATION end
    return nil
end

function GM:_launch(routeKey, pts, meta, zones, moveon, cfg, step)
    if not (AA.QuestEngine and AA.QuestEngine.Start) then return false, "the quest engine is not loaded" end
    local G = AA.GrindLogic
    if not G then return false, "AA.GrindLogic is not loaded" end
    self._cfgSrc = (type(cfg) == "function") and cfg or function() return cfg end
    local px, py = playerPos()
    self._st = {
        key = routeKey, points = pts, meta = meta, slots = meta.slots or {},
        loop = meta.loop ~= false, map = tonumber(meta.map),
        cursor = (px and G.Nearest(pts, px, py)) or 1, dir = 1,
        startedAt = now(), seen = {}, step = tonumber(step), ladderDue = true,
        facts = {}, budget = { at = -1, n = 0 },
        area = (type(routeKey) == "string" and routeKey:find("^area:") ~= nil) or nil,
        black = readCircles(meta),
    }
    setZones(self._st, zones, moveon)
    local why = allCoveredWhy(self._st, routeKey)
    if why then
        self._st = nil
        AA.Log:Warn(LOG, "%s -- not grinding it.", why)
        return false, why
    end
    if not self._st.centre then
        self._st.cursor, self._st.dir = routeOutside(self._st, self._st.cursor, 1)
    end
    local centre = self._st.centre
    self._st.cfgVal = nil
    self:Cfg()
    if AA.GrindStats and AA.GrindStats.Begin then
        pcall(AA.GrindStats.Begin, AA.GrindStats, routeKey)
    end
    local okS, err = pcall(AA.QuestEngine.Start, AA.QuestEngine, { grind = self })
    if not okS then
        self._st = nil
        return false, "the quest engine failed to start: " .. tostring(err)
    end
    pcall(function() if AA.GrindOverrides then AA.GrindOverrides:Install() end end)
    local nz = zones and #zones or 0
    if centre and nz > 1 then
        AA.Log:Info(LOG, "grinding route '%s': %d radius zones, starting at zone %d (%.0f, %.0f, %.0f), radius %d yd.",
            tostring(meta.name or routeKey), nz, self._st.zone, centre.x, centre.y, centre.z, centre.radius)
    elseif centre then
        AA.Log:Info(LOG, "grinding route '%s' round its centre (%.0f, %.0f, %.0f), radius %d yd.",
            tostring(meta.name or routeKey), centre.x, centre.y, centre.z, centre.radius)
    else
        AA.Log:Info(LOG, "grinding route '%s' (%d points), starting at point %d.",
            tostring(meta.name or routeKey), #pts, self._st.cursor)
    end
    return true
end

function GM:End(reason)
    local st = self._st
    if not st then return false end
    self._st = nil
    -- A flagged-player response dies with the grind (the druid's form hold with it).
    pcall(function() if AA.FlaggedResponse and st.fr then AA.FlaggedResponse:_reset(st.fr) end end)
    pcall(function() if AA.GrindOverrides then AA.GrindOverrides:Uninstall() end end)
    if AA.GrindErrands and AA.GrindErrands.Abort then
        pcall(AA.GrindErrands.Abort, AA.GrindErrands, reason or "grinding stopped")
    end
    if AA.GrindStats and AA.GrindStats.End then pcall(AA.GrindStats.End, AA.GrindStats) end
    local QE = AA.QuestEngine
    if QE and QE._grind == self and QE.Stop then pcall(QE.Stop, QE) end
    AA.Log:Info(LOG, "grinding ended (%s).", tostring(reason or "stopped"))
    return true
end

-- Reload the route in place: the engine keeps running (spec D5, Ladder).
function GM:SwitchRoute(key)
    local st = self._st
    if not st then return false, "not grinding" end
    local pts, meta, centre, zones, moveon = loadRoute(key)
    if not pts then return false, meta end
    st.key, st.points, st.meta, st.slots = key, pts, meta, meta.slots or {}
    st.area = nil
    -- The new route's own circles (nil when it has none); its log lines start fresh.
    st.black, st.blackLogged = readCircles(meta), nil
    st.loop, st.map = meta.loop ~= false, tonumber(meta.map)
    setZones(st, zones, moveon)
    local why = allCoveredWhy(st, key)
    if why then
        -- st.stopping makes every Act until then a hold (_stopGuard / the ladder rung).
        st.stopping = why
        AA.Log:Warn(LOG, "%s -- stopping.", why)
        -- Deferred, as _stopGuard: the ladder switches routes from inside the
        -- engine's own tick. StopBot ends the script (its OnStop calls GM:End);
        -- the End here covers a stop that did not reach us.
        defer(function()
            pcall(AA.StopBot, "Grinding: " .. why)
            if self._st == st then self:End(why) end
        end)
        return false, why
    end
    local px, py = playerPos()
    st.cursor = (px and AA.GrindLogic.Nearest(pts, px, py)) or 1
    st.dir, st.walkUntil = 1, nil
    if not st.centre then st.cursor, st.dir = routeOutside(st, st.cursor, 1) end
    if AA.GrindStats and AA.GrindStats.Switch then pcall(AA.GrindStats.Switch, AA.GrindStats, key) end
    return true
end

-- ---------------------------------------------------------------- unit facts

-- { name, id, level, playerLevel, reaction, classification, ctype } for an
-- object-manager unit. The four unit reads need a live TOKEN: the OM entry
-- answers creatureType "None" on classic (client-api.md, the entry/token
-- table), so they go through OM:WithToken, in pcall, laundered before they
-- are stored. Cached per GUID string for FACT_TTL s -- only an answer the
-- borrow actually produced; a borrow that did not happen is asked again.
-- Borrows are BUDGETED per GetTime() tick: a unit past the budget answers
-- with its unread facts, which Accept rejects for now.
function GM:Facts(u)
    local st = self._st
    local facts = { playerLevel = playerLevel() }
    if type(u) ~= "table" then return facts end
    local g = unwrap(u.guid)
    if type(g) ~= "string" or g == "" then g = nil end
    local nm = unwrap(u.name)
    facts.name = type(nm) == "string" and nm or nil
    facts.id = npcIdOf(g)
    if not (st and g) then return facts end
    local t = now()
    local c = st.facts[g]
    if c and (t - c.at) < self.cfg.FACT_TTL then
        for k, v in pairs(c.f) do facts[k] = v end
        return facts
    end
    local b = st.budget
    if b.at ~= t then b.at, b.n = t, 0 end
    if b.n >= self.cfg.BORROWS_PER_TICK then return facts end
    b.n = b.n + 1
    local ptr = ptrOf(u)
    local OM = AA.ObjectManager
    if not (ptr and OM and OM.WithToken) then return facts end
    local read = {}
    local ran = OM:WithToken(ptr, g, function(tok)
        pcall(function()
            local lv = unum(UnitLevel(tok))
            if lv and lv > 0 then read.level = lv elseif lv then read.level = -1 end
        end)
        pcall(function()
            local r = unum(UnitReaction(tok, "player"))
            if r and r >= 1 and r <= 8 then read.reaction = r end
        end)
        pcall(function()
            local cl = unwrap(UnitClassification(tok))
            if type(cl) == "string" and cl ~= "" then read.classification = cl end
        end)
        pcall(function()
            local ct = unwrap(UnitCreatureType(tok))
            if type(ct) == "string" and ct ~= "" then read.ctype = (AA.CanonCreatureType and AA.CanonCreatureType(ct)) or ct end
        end)
        return true
    end)
    if ran then
        st.facts[g] = { f = read, at = t }
        for k, v in pairs(read) do facts[k] = v end
    end
    return facts
end

-- The Grinding settings' filter on the unit's facts (no position).
function GM:_acceptFacts(u)
    if not self._st then return false end
    local G = AA.GrindLogic
    if not G then return false end
    local okA, yes = pcall(G.Accept, self:Facts(u), self:Cfg())
    return okA and yes == true
end

-- The running route's blacklist circles { { x, y, z, r, label }, ... } (built
-- once per launch / route switch), or nil: not grinding, or the route has none.
-- For the nav avoid list, looting and the fight break-off.
function GM:BlacklistCircles()
    local st = self._st
    return st and st.black or nil
end

-- For the fight break-off (QuestEngine:_grindBlacklistRung) and Rest: the circle
-- holding (x, y, z) with NO pad (spec: "we re-enter-check at radius - 0 only for
-- the fight break-off"), or nil. An unreadable z is tested flat. `pad` (yd,
-- default 0) grows every circle: BLACK_PAD for an attacker, a stop margin for a
-- walk's destination.
function GM:CircleAt(x, y, z, pad)
    local st = self._st
    if not (st and st.black) then return nil end
    return circleAt(st.black, tonumber(x), tonumber(y), tonumber(z), tonumber(pad) or 0)
end

-- Where the break-off prefers to walk: the next FORWARD route point (Looped
-- Route; an open route forward is its ping-pong) or Radius Farm zone centre
-- outside every circle. -> x, y, z | nil (no circles, or none outside).
-- (px, py, pz: the player, for callers; the pick is the route's own order.)
function GM:BreakOffPoint(px, py, pz)
    local st = self._st
    if not (st and st.black) then return nil end
    local list, i, dir
    if st.centre and type(st.zones) == "table" then
        list, i, dir = st.zones, st.zone, st.zoneDir
    else
        list, i, dir = st.points, st.cursor, st.dir
    end
    if type(list) ~= "table" or not tonumber(i) or not list[i] then return nil end
    local j = forwardOutside(list, i, dir or 1, st.loop, st.black)
    if not j then return nil end
    return pt(list[j])
end

-- One log line per key for the life of the route (st.blackLogged), for the
-- quest engine's break-off rung. warn = Warn, else Info.
function GM:BlackNote(key, warn, fmt, ...)
    local st = self._st
    if not st then return end
    noteOnce(st, key, warn, fmt, ...)
end

-- Is the unit standing inside a blacklist circle (its position, grown by
-- BLACK_PAD)? -> true = do not pull it. With circles present an unreadable (or
-- throwing) x / y is a question, not a clear: true, so Accept refuses it this
-- tick and asks again on a later one. Never throws; an unreadable z is tested
-- flat. No circles -> false (as before).
function GM:_inBlacklist(u)
    local st = self._st
    local circles = st and st.black
    if not circles or type(u) ~= "table" then return false end
    local ux, uy, uz
    local okP = pcall(function() ux, uy, uz = u.position() end)
    if not okP then return true end
    ux, uy, uz = tonumber(ux), tonumber(uy), tonumber(uz)
    if not (ux and uy) then return true end
    return circleAt(circles, ux, uy, uz, BLACK_PAD) ~= nil
end

-- With a grind CENTRE (Grind Current Area, a Radius Farm) the whole area rule
-- (GM:Eligible), so the quest engine's pull lookup (_grindAccept) carries the
-- area test too; a route without a centre is the filter alone, as before.
--
-- LINE OF SIGHT IS A PREFERENCE, NOT A VETO (live 2026-11-22, Hunt in Kharanos):
-- a grind started in the Thunderbrew Distillery had its centre indoors, every
-- trace from there hit the inn's walls, every bear outside was refused, and the
-- bot held at the centre "waiting for mobs" for good. A mob in sight is taken
-- before one out of sight; with NONE in sight (_scan sets st.sightFallback) the
-- out-of-sight ones are accepted too, and the quest engine's own approach
-- (QuestEngine:_sightGate, "approach": AANav plans, per-mob budget) walks us to it.
function GM:Accept(u)
    local st = self._st
    if not st then return false end
    if not self:_acceptBase(u) then return false end
    if self:_inSight(u) then return true end
    return st.sightFallback == true
end

-- Everything Accept asks but the line of sight.
function GM:_acceptBase(u)
    local st = self._st
    if not st then return false end
    -- A blacklist zone first: it covers every pull, a Radius Farm's and a route's.
    if self:_inBlacklist(u) then return false end
    if st.centre then return (self:Eligible(u)) == true end
    return self:_acceptFacts(u)
end

-- true = in sight (or the question failed: a failed question is not a "no").
function GM:_inSight(u)
    local ok, clear = pcall(self._sightOk, self, u)
    if not ok then return true end
    return clear == true
end

-- === LINE OF SIGHT TO A MOB BEFORE IT IS A TARGET ===========================
-- A mob behind a wall is not pulled or chased. TraceLine, eye to eye, flags 0x111
-- ONLY (any other family crashed classic_beta). The engine's own AA.Host.TraceLine
-- (answers the hit position, false for none, as mesh_draw's sightBlocked reads it);
-- AA.TraceLine turns a nil into "no hit", which would pass a question as clear.
-- A nil / error is UNKNOWN: re-asked next tick, and after SIGHT_UNKNOWN_MAX in a row
-- the unit passes (the fight code still tests its own LoS) so a transient nil never
-- skips it for good. A BLOCKED unit is not blacklisted: the cache is short and the
-- scan re-asks as the bot moves, so it becomes eligible when the wall is gone.
GM.cfg.SIGHT_TTL = 1.5          -- s a definite answer is trusted per guid
GM.cfg.SIGHT_UNKNOWN_MAX = 4    -- consecutive unknown answers before it passes
GM.cfg.SIGHT_NEAR_YD = 3        -- this close the question is moot
GM.cfg.RARE_DELAY_MIN, GM.cfg.RARE_DELAY_MAX = 0.8, 2.0
local SIGHT_FLAGS, EYE_YD = 0x111, 1.7

-- -> true clear | false blocked | nil unknown
local function traceSight(ax, ay, az, bx, by, bz)
    local tl = AA.Host and AA.Host.TraceLine
    if type(tl) ~= "function" then return nil end
    local ok, hit = pcall(tl, ax, ay, az + EYE_YD, bx, by, bz + EYE_YD, SIGHT_FLAGS)
    if not ok or hit == nil then return nil end
    if type(hit) == "boolean" then return not hit end
    if type(hit) == "number" then return false end
    return nil
end

function GM:_sightOk(u)
    local g = unwrap(u.guid)
    if type(g) ~= "string" or g == "" then return true end
    local c = self._sight
    if not c then c = {}; self._sight = c end
    local t = now()
    local e = c[g]
    if e and e.ok ~= nil and t - e.at < self.cfg.SIGHT_TTL then return e.ok end
    local px, py, pz = playerPos()
    local ux, uy, uz = u.position()
    ux, uy, uz = tonumber(ux), tonumber(uy), tonumber(uz)
    if not (px and ux and uy) then return true end   -- nothing to ask with: leave the old behaviour
    if (ux - px) ^ 2 + (uy - py) ^ 2 < self.cfg.SIGHT_NEAR_YD ^ 2 then return true end
    local res = traceSight(px, py, pz, ux, uy, uz or pz)
    e = e or { unk = 0 }
    c[g] = e
    e.at = t
    if res == nil then
        e.ok = nil
        e.unk = (e.unk or 0) + 1
        return e.unk >= self.cfg.SIGHT_UNKNOWN_MAX
    end
    e.unk, e.ok = 0, res
    -- keep the cache small
    if (self._sightN or 0) > 300 then self._sight, self._sightN = { [g] = e }, 1 else self._sightN = (self._sightN or 0) + 1 end
    return res
end

-- A rare is turned toward only after a short human beat from first sight.
function GM:_rareReady(u)
    local g = unwrap(u.guid)
    if type(g) ~= "string" or g == "" then return true end
    local seen = self._rareSeen
    if not seen then seen = {}; self._rareSeen = seen end
    local t = now()
    local e = seen[g]
    if not e then
        local lo, hi = self.cfg.RARE_DELAY_MIN, self.cfg.RARE_DELAY_MAX
        e = { at = t, wait = lo + math.random() * (hi - lo) }
        seen[g] = e
    end
    e.last = t
    return t - e.at >= e.wait
end

-- === WHO IN THE AREA MAY BE KILLED (owner, 2026-11-09) ====================
--
-- "mobs z -5 / +10 away are being skipped but are fine to kill if we can PATH
-- to them". ONE rule, used by the scan, the quest engine's pull lookup (through
-- Accept) and the diamonds the Grind Current Area script draws over the mobs it
-- will kill, so what is marked is what is attacked:
--   alive; inside the FLAT radius round the centre (a cylinder -- height is not
--   distance); the Grinding settings' filter; QuestEngine._mayAttack (tapped,
--   friendly, an enemy player's pet); not held / out of sight / unreachable
--   (QuestEngine._isStuck). No route question to the nav server (owner,
--   2026-11-10; the route-reach module is gone): height does not decide.
-- WoW: Forever only (grind centres are Forever's); elsewhere the old 3D
-- sphere stands in (height counts there).
-- -> true | false, why.
function GM:Eligible(u)
    local st = self._st
    local cen = st and st.centre
    if not cen then return false, "no grind area" end
    if type(u) ~= "table" then return false, "no unit" end
    if u.dead == true then return false, "dead" end
    local ux, uy, uz = u.position()
    ux, uy, uz = tonumber(ux), tonumber(uy), tonumber(uz)
    if not (ux and uy) then return false, "its position cannot be read" end
    local cx, cy, r = tonumber(cen.x), tonumber(cen.y), tonumber(cen.radius)
    if not (cx and cy and r) then return false, "the area cannot be read" end
    if (ux - cx) ^ 2 + (uy - cy) ^ 2 > r * r then return false, "outside the area" end
    local classic = false
    pcall(function() classic = AA.Flavour and AA.Flavour:IsClassic() == true end)
    if not classic then
        if AA.Grind and AA.Grind.Within and not AA.Grind.Within(cx, cy, tonumber(cen.z), r, ux, uy, uz) then
            return false, "outside the area"
        end
    end
    if not self:_acceptFacts(u) then return false, "the Grinding settings skip it" end
    local QE = AA.QuestEngine
    local g = unwrap(u.guid)
    if type(g) ~= "string" or g == "" then g = nil end
    if QE and QE._mayAttack and not QE._mayAttack(u) then return false, "it cannot be attacked" end
    if QE and QE._isStuck and QE._isStuck(nil, g, u) then return false, "set aside for now" end
    -- NO "CAN THE NAV SERVER WALK TO IT" QUESTION (owner, 2026-11-10: "just remove
    -- the nav check and just path there"). A mob above or below us was held for the
    -- answer and another mob taken meanwhile -- the back and forth the testers
    -- reported. The route to it is planned when it is walked to.
    return true
end

-- The best accepted unit in the leash circle round (cx, cy): a rare first when
-- prioRares is on, else the nearest. -> unit, isRare, name.
function GM:_scan(cx, cy, leash, prioRares, sphere)
    local OM = AA.ObjectManager
    if not (OM and OM.List) then return nil end
    local okL, list = pcall(OM.List, OM, "units")
    if not okL or type(list) ~= "table" then return nil end
    local r = math.max((tonumber(leash) or 60) - self.cfg.EDGE_YD, 0)
    -- Two tiers: [1] in sight, [2] out of sight. Tier 2 is used only when tier 1
    -- is empty (see "LINE OF SIGHT IS A PREFERENCE" above Accept).
    local best, bestD, rares, rareDs = {}, {}, {}, {}
    for _, u in ipairs(list) do
        pcall(function()
            if u.dead == true then return end
            local ux, uy = u.position()
            ux, uy = tonumber(ux), tonumber(uy)
            if not (ux and uy) then return end
            if (ux - cx) ^ 2 + (uy - cy) ^ 2 > r * r then return end
            local d = tonumber(u.distance)
            if not d then return end
            -- A grind centre: the area rule (GM:Eligible, via _acceptBase). Without one, the filter.
            if not self:_acceptBase(u) then return end
            local k = self:_inSight(u) and 1 or 2
            local f = self:Facts(u)
            if prioRares and AA.GrindLogic.IsRare(f) then
                -- a newly seen rare waits a short human beat before it is turned to
                if not self:_rareReady(u) then return end
                if not rareDs[k] or d < rareDs[k] then rares[k], rareDs[k] = u, d end
            end
            if not bestD[k] or d < bestD[k] then best[k], bestD[k] = u, d end
        end)
    end
    local k = (best[1] or rares[1]) and 1 or ((best[2] or rares[2]) and 2) or nil
    local st = self._st
    if st then
        local fb = k == 2
        if fb and not st.sightFallback and not (st.sightSaidAt and now() - st.sightSaidAt < 30) then
            st.sightSaidAt = now()
            AA.Log:Info(LOG, "no mob in the grind area is in sight from here -- going to the nearest one out of sight.")
        end
        st.sightFallback = fb
    end
    if not k then return nil end
    local rare = rares[k]
    best = best[k]
    if rare then
        local nm = unwrap(rare.name)
        return rare, true, type(nm) == "string" and nm or nil
    end
    return best, false, nil
end

-- ---------------------------------------------------------------- the act

-- Grinding's one stop of its own: the ladder finished. Stop at level, a time
-- limit and a death limit are Settings > Safety's (aa/systems/safety.lua),
-- bot-wide, and need nothing from here (owner, 2026-10-21).
function GM:_stopGuard(st, cfg, t)
    if st.stopping then return st.stopping end
    local why = AA.GrindLogic.StopReason({ ladderDone = st.ladderDone })
    if not why then return nil end
    st.stopping = why
    -- The configured outcome, not a failure: Info. Deferred so the engine's
    -- own tick is not torn down from inside itself.
    AA.Log:Info(LOG, "stop condition met: %s. Stopping.", why)
    defer(function() pcall(AA.StopBot, "Grinding: " .. why) end)
    return why
end

-- ---------------------------------------------------------------- the ladder
--
-- An ORDERED list of grinding routes, "grind <route> UNTIL level L" (owner,
-- 2026-10-21; GrindLogic.LadderStart / LadderAdvance decide). Start runs the
-- first step whose until-level is above ours; reaching a step's until-level
-- moves to the NEXT step only, in place (GM:SwitchRoute -- the engine keeps
-- running); the last step's until-level stops the bot ("ladder finished");
-- 0 is forever.
--
-- NO SCRIPT STEPS (owner, 2026-10-21: "only show grinding scripts in this
-- dropdown"). The ladder used to be able to switch to another script and
-- carried itself across that switch in a watcher (GM._handoff); both went
-- with the script steps. GrindLogic.LadderSteps drops a saved script step.

-- Enter step i: switch to the route it names. The route already running
-- reloads nothing; a blank target carries on.
function GM:_enterStep(st, i, steps, lv)
    local step = steps[i]
    st.step = i
    if step.target == "" then
        AA.Log:Info(LOG, "level %d: ladder step %d has no route set, carrying on.", lv, i)
        return
    end
    if step.target == st.key then return end
    local okR, why = self:SwitchRoute(step.target)
    if okR then
        pcall(function() AA.Config:Set("grinding.route", step.target) end)
        AA.Log:Info(LOG, "level %d: ladder step %d, switched to route %s.", lv, i, step.target)
    else
        AA.Log:Warn(LOG, "level %d: ladder step %d could not switch to route %s: %s",
            lv, i, tostring(step.target), tostring(why))
    end
end

-- -> a hold act while the ladder's stop is on its way, or nil.
function GM:_ladder(st, cfg, t)
    if not st.ladderDue then return nil end
    local G = AA.GrindLogic
    local steps = G.LadderSteps(cfg.ladder)
    if #steps == 0 then st.ladderDue = false return nil end
    -- PLAYER_LEVEL_UP carries the new level; UnitLevel can lag it a moment.
    local lv = playerLevel()
    if st.levelSeen and (not lv or st.levelSeen > lv) then lv = st.levelSeen end
    -- An unreadable level is a question, not a decision: stay due, ask again.
    if not lv then return nil end
    st.ladderDue = false
    local nxt
    if not st.step then
        local i, why = G.LadderStart(steps, lv)
        nxt = i or why
    else
        nxt = G.LadderAdvance(steps, st.step, lv)
    end
    if nxt == "finished" then
        st.ladderDone = true
        local stop = self:_stopGuard(st, cfg, t)
        return stop and { action = "hold", why = "stopping: " .. stop } or nil
    end
    if type(nxt) ~= "number" then return nil end
    self:_enterStep(st, nxt, steps, lv)
    return nil
end

-- Grinding's OnStart asks this before Begin. -> routeKey, step (Begin with
-- them), or nil, nil, "ladder finished". An unreadable level starts
-- `defaultRoute` and leaves the step to Act.
function GM:StartLadder(defaultRoute, cfg)
    local G = AA.GrindLogic
    local steps = G.LadderSteps(type(cfg) == "table" and cfg.ladder or nil)
    if #steps == 0 then return defaultRoute, nil end
    local i, why = G.LadderStart(steps, playerLevel())
    if why == "finished" then return nil, nil, "ladder finished" end
    if not i then return defaultRoute, nil end
    local step = steps[i]
    if step.target == "" then return defaultRoute, i end
    pcall(function() AA.Config:Set("grinding.route", step.target) end)
    return step.target, i
end

-- The current ladder step, or nil when not grinding.
function GM:LadderStatus()
    if self._st then return self._st.step end
    return nil
end

-- A PVP-FLAGGED ENEMY PLAYER near us (Settings > Combat, safety.flagged.*, default OFF;
-- docs/superpowers/specs/2026-11-10-flagged-player-response-design.md). Replaces the old
-- "Another player nearby" (any player, any faction), whose saved values are not read.
-- AA.FlaggedResponse decides and acts; WoW: Forever only (it answers nil on retail).
-- -> a hold / walk act or nil.
function GM:_flagged(st, cfg, t)
    local FR = AA.FlaggedResponse
    if not (FR and FR.Tick) then return nil end
    st.fr = st.fr or {}
    local okT, act = pcall(FR.Tick, FR, st.fr, FR:Config(t), t, self, st)
    if okT then return act end
    if not st.frErr then
        st.frErr = true
        AA.Log:Warn(LOG, "the flagged-player response failed: %s", tostring(act))
    end
    return nil
end

-- The "move on" response: a Radius Farm with several zones moves on to the next
-- zone; a route skips a third of its points ahead. One centre has nowhere to go:
-- false (the caller pauses instead). -> moved?
function GM:_moveOn(st, t, why)
    if st.centre then
        if st.zones and #st.zones > 1 then
            self:_nextZone(st, why)
            return true
        end
        return false
    end
    local n = #st.points
    local jump = math.ceil(n / 3)
    for _ = 1, jump do st.cursor, st.dir = AA.GrindLogic.NextIndex(st.cursor, n, st.loop, st.dir) end
    st.cursor, st.dir = routeOutside(st, st.cursor, st.dir)
    st.walkUntil = t + self.cfg.UNENGAGED_WALK_S
    AA.Log:Info(LOG, "%s, moving on %d points to %d.", tostring(why), jump, st.cursor)
    return true
end

function GM:Act(qe)
    local st = self._st
    if not st then return nil end
    local G = AA.GrindLogic
    local cfg = self:Cfg()
    local t = now()
    -- Stats sample (rate-limited inside: every GrindStats.cfg.SAMPLE_S).
    if AA.GrindStats and AA.GrindStats.Sample then pcall(AA.GrindStats.Sample, AA.GrindStats, t) end
    local stop = self:_stopGuard(st, cfg, t)
    if stop then return { action = "hold", why = "stopping: " .. stop } end
    local lad = self:_ladder(st, cfg, t)
    if lad then return lad end
    -- A ladder switch onto a route whose every zone is blacklisted is ending the grind.
    if st.stopping then return { action = "hold", why = "stopping: " .. st.stopping } end
    local fl = self:_flagged(st, cfg, t)
    if fl then return fl end

    -- A ROUTE WITH A GRIND CENTRE: everything the settings accept inside the
    -- sphere round it, and back to it when nothing is there (grind_centre.lua's
    -- Within / IdleAct, the same rules as grindfromcentre). The waypoints are
    -- not walked. Services, town trips and the ladder are this file's, as ever.
    local cen = st.centre
    if cen then
        -- A gap in Act calls (a fight, loot, rest, a town trip) restarts the
        -- multi-zone idle clock: only an unbroken idle at the centre counts.
        if st.lastActAt and t - st.lastActAt > self.cfg.IDLE_GAP_S then st.idleSince, st.emptySince = nil, nil end
        st.lastActAt = t
        if not (st.walkUntil and t < st.walkUntil) then
            local leash = cen.radius + self.cfg.EDGE_YD
            local u, isRare, rareName = self:_scan(cen.x, cen.y, leash, cfg.prioRares, cen)
            if u then
                st.state = "grinding"
                st.idleSince, st.emptySince = nil, nil
                return { action = "grind", wx = cen.x, wy = cen.y, leash = leash,
                         names = (isRare and rareName) and { rareName } or nil }
            end
            -- AN EMPTY ZONE IS LEFT, NOT WAITED IN (owner, 2026-11-27: "if no
            -- mobs in the zone we are in, dont go to the centre? we go to the
            -- next zone"). With other zones to go to, standing INSIDE this one
            -- with nothing to pull for EMPTY_ZONE_S moves on to the next. Not
            -- from outside it: on the way in, the far side is not in sight yet.
            if st.zones and #st.zones > 1 then
                local px, py = playerPos()
                local r = tonumber(cen.radius) or 0
                if px and py and (px - cen.x) ^ 2 + (py - cen.y) ^ 2 <= r * r then
                    st.emptySince = st.emptySince or t
                    if t - st.emptySince >= self.cfg.EMPTY_ZONE_S then
                        self:_nextZone(st, "no mobs in it")
                        return AA.Grind.IdleAct(st, st.centre, t)
                    end
                else
                    st.emptySince = nil
                end
            end
        end
        local act = AA.Grind.IdleAct(st, cen, t)
        if type(act) == "table" and act.home then
            st.idleSince = st.idleSince or t
            if AA.Grind.ZoneExhausted(st.idleSince, t, st.moveon, st.zones and #st.zones or 0) then
                self:_nextZone(st, ("nothing to fight for %d s"):format(AA.Grind.ClampMoveOn(st.moveon)))
                return AA.Grind.IdleAct(st, st.centre, t)
            end
        else
            st.idleSince = nil
        end
        return act
    end
    -- Back from a fight (a grind act, or a gap in Act calls: defend, loot, rest
    -- owned the tick): rejoin the route at the nearest point ahead, not the one
    -- the mob was seen from (GrindLogic.Rejoin). Plain walking never re-picks,
    -- so no waypoint is skipped on the way.
    if st.routeActAt and t - st.routeActAt > self.cfg.IDLE_GAP_S then st.rejoin = true end
    st.routeActAt = t
    if st.rejoin and not (st.walkUntil and t < st.walkUntil) then
        st.rejoin = nil
        local px, py = playerPos()
        if px then
            local from = st.cursor
            st.cursor, st.dir = G.Rejoin(st.points, st.cursor, st.dir, st.loop, px, py)
            if st.cursor ~= from then
                AA.Log:Info(LOG, "back from a fight: rejoining the route at point %d (was %d).", st.cursor, from)
            end
        end
    end
    -- A cursor inside a blacklist circle (a knockback, a route switch) moves forward first.
    if st.black then st.cursor, st.dir = routeOutside(st, st.cursor, st.dir) end
    local x, y, z = pt(st.points[st.cursor])
    if not (x and y) then
        st.cursor = 1
        return nil
    end
    if not (st.walkUntil and t < st.walkUntil) then
        -- A ranged class selects from further out (grinding.ranged_bonus) and opens from range.
        local ranged = false
        pcall(function() ranged = AA.QuestMover and AA.QuestMover.Mode and AA.QuestMover:Mode() == "ranged" end)
        local leash = AA.GrindLogic.EffectiveLeash(cfg.leash, cfg.rangedBonus, ranged)
        local u, isRare, rareName = self:_scan(x, y, leash, cfg.prioRares)
        if u then
            st.rejoin = true
            return { action = "grind", wx = x, wy = y, leash = leash,
                     names = (isRare and rareName) and { rareName } or nil }
        end
    end
    return { action = "walk", x = x, y = y, z = z, arrive = self.cfg.ARRIVE_YD,
             why = ("walking the grind route -- point %d of %d"):format(st.cursor, #st.points) }
end

-- The next radius zone (a multi-zone Radius Farm): GrindLogic.NextIndex, so a
-- looped route wraps and an open one ping-pongs, as a Looped Route's points do.
-- The walk-back strikes and the idle clock belong to the old zone and reset.
-- A ZONE THAT COULD NOT BE REACHED IS NOT TRIED AGAIN until its retry timer
-- runs out (st.zoneStruck[k] = that time, set in Arrived). When EVERY other
-- zone is still struck the grinder STAYS where it is and grinds what comes
-- (Redridge test, 2026-11-29: three struck zones were cycled once a second for
-- minutes, the bot standing still). -> moved?
local function zoneStruck(st, k, t)
    local u = st.zoneStruck and st.zoneStruck[k]
    return u ~= nil and t < u
end
GM._zoneStruck = zoneStruck

function GM:_nextZone(st, why)
    local n = st.zones and #st.zones or 0
    if n < 2 then return false end
    local from = st.zone or 1
    local t = now()
    local zi, zd = from, st.zoneDir
    local found = false
    for _ = 1, 2 * n do
        zi, zd = AA.GrindLogic.NextIndex(zi, n, st.loop, zd)
        -- A zone whose centre is inside a blacklist circle is skipped forward.
        if st.black then
            local bi, bd = zoneOutside(st, zi, zd)
            if not bi then break end
            zi, zd = bi, bd
        end
        if zi ~= from and not zoneStruck(st, zi, t) then
            found = true
            break
        end
    end
    if not found then
        if not st.allStruckLog or t - st.allStruckLog >= 30 then
            st.allStruckLog = t
            local wait = 0
            for k = 1, n do
                local u = st.zoneStruck and st.zoneStruck[k]
                if u and u - t > wait then wait = u - t end
            end
            AA.Log:Warn(LOG, "zone %d done (%s), but no other zone can be reached right now; "
                .. "staying here and grinding what comes, trying again in %d s.", from, tostring(why),
                math.ceil(wait))
        end
        return false
    end
    st.zone, st.zoneDir = zi, zd
    st.allStruckLog = nil
    st.centre = st.zones[st.zone]
    st.idleSince, st.noWalkUntil, st.walkFails, st.walkUntil, st.emptySince = nil, nil, nil, nil, nil
    st.paused, st.goneAt = nil, nil
    AA.Log:Info(LOG, "zone %d done (%s), moving on to zone %d of %d%s.", from, tostring(why), st.zone, n,
        st.centre.label and (" '" .. st.centre.label .. "'") or "")
    return true
end

function GM:Arrived(qe)
    local st = self._st
    if not st then return end
    -- A walk the flagged-player response asked for (to a town) is its business, not
    -- the route's: the cursor stays where it was.
    local FR = AA.FlaggedResponse
    if FR and FR.Owns and FR:Owns(st.fr) then
        if FR.Arrived then pcall(FR.Arrived, FR, st.fr) end
        return
    end
    if st.centre then
        if AA.Grind and AA.Grind.NoteArrived then AA.Grind.NoteArrived(st, st.centre) end
        st.walkUntil = nil
        -- Three failed walks to this zone's centre: with other zones to go to,
        -- skip it rather than wait out the retry timer.
        if st.noWalkUntil and st.zones and #st.zones > 1 then
            st.zoneStruck = st.zoneStruck or {}
            st.zoneStruck[st.zone or 1] = st.noWalkUntil
            self:_nextZone(st, "its centre could not be reached")
        end
        return
    end
    local i, d = AA.GrindLogic.NextIndex(st.cursor, #st.points, st.loop, st.dir)
    st.cursor, st.dir = routeOutside(st, i, d)
    st.walkUntil = nil
end

function GM:Unengaged(qe)
    local st = self._st
    if not st then return end
    st.walkUntil = now() + self.cfg.UNENGAGED_WALK_S
end

-- Town-trip hooks: AA.GrindErrands' when it is loaded (Task 9).
function GM:ErrandTick(qe)
    local E = AA.GrindErrands
    if not (self._st and E and E.Tick) then return nil end
    if not E:Active() and E.FullBagsCheck then
        local why = E:FullBagsCheck(self)
        if why then return why end
    end
    return E:Tick(self, qe)
end

function GM:BeforeVendor(qe)
    local E = AA.GrindErrands
    if not (self._st and E and E.BeforeVendor) then return nil end
    return E:BeforeVendor(self, qe)
end

function GM:VendorSlot(preset)
    local E = AA.GrindErrands
    if not (self._st and E and E.VendorSlot) then return nil end
    return E:VendorSlot(self, preset)
end

function GM:StateLabel()
    local st = self._st
    if not st then return "stopped" end
    local name = (st.meta and st.meta.name) or st.key
    local what = "starting"
    local QE = AA.QuestEngine
    pcall(function()
        local s = QE and QE:State()
        local r = QE and QE._status and QE._status.reason
        what = tostring(s or "?") .. (r and (" -- " .. tostring(r)) or "")
    end)
    if st.centre and st.zones and #st.zones > 1 then
        local lbl = st.centre.label and (" '" .. st.centre.label .. "'") or ""
        return ("Grinding '%s' -- zone %d%s of %d (%d yd) -- %s"):format(tostring(name), st.zone, lbl,
            #st.zones, st.centre.radius, what)
    end
    if st.centre then
        return ("Grinding '%s' round its centre (%d yd) -- %s"):format(tostring(name), st.centre.radius, what)
    end
    return ("Grinding '%s' -- point %d of %d -- %s"):format(tostring(name), st.cursor, #st.points, what)
end

-- ---------------------------------------------------------------- events

function GM.OnEvent(event, a1)
    local st = GM._st
    if not st then return end
    if event == "PLAYER_LEVEL_UP" then
        st.ladderDue = true
        local lv = unum(a1)
        if lv and lv > 0 then st.levelSeen = lv end
    end
end

do
    local okF, f = pcall(function()
        return (Host and Host.CreateEventFrame and Host.CreateEventFrame("Frame")) or CreateFrame("Frame")
    end)
    if okF and f and f.RegisterEvent then
        pcall(function()
            f:RegisterEvent("PLAYER_LEVEL_UP")
            f:SetScript("OnEvent", function(_, event, a1) GM.OnEvent(event, a1) end)
        end)
    end
end

return GM
