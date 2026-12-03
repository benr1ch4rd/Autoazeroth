-- aa/systems/grind_centre.lua -- AA.Grind, "grind everything round a fixed point".
--
--   AA.Grind:FromCentre(x, y, z, radius [, opts])  -> true | false, reason
--   grindfromcentre(x, y, z, radius [, opts])       same, as a global
--   AA.Grind:Stop([reason])  :IsRunning()  :Status()
--
-- The centre is a FIXED ANCHOR. The radius is yards from the CENTRE (not from
-- the player), measured in 3D (dx, dy, dz) when both heights read, flat
-- otherwise. A mob is a pull target only while it stands inside that sphere;
-- one that leaves it is no longer a candidate (a mob that has already hit us
-- is still fought -- that is the quest engine's defend rung, which never asks
-- this filter). With nothing to pull the bot walks back to the centre (AANav
-- plans, Steering drives: QuestEngine._navTo) and waits there.
--
-- opts (all optional):
--   include = { "Boar", 1234 }   only these (string = exact name, number = npc id)
--   exclude = { "Elder Boar" }   never these (same shapes)
--   minLevel, maxLevel           mob level window (numbers); default none
--   allowElites = false          elites / rare elites / bosses are skipped; true pulls them
--   allowPlayersFlagged = false  a hostile PLAYER is never pulled
--   skipGrey = true              mobs that give no experience are skipped; false pulls them
--   mapId                        refuse to start when we are on another map
--   maxKills, maxSeconds, untilLevel, untilBagsFull    stop conditions
--   onFinish = function(reason, status)   called (in a pcall) when a stop condition ends the grind
--   skipNavCheck = false         true skips the up-front AANav reachability check of the centre
--
-- NOT A SECOND COMBAT LOOP. This file is a grind SOURCE for AA.QuestEngine,
-- exactly like AA.GrindMode (aa/systems/grind_mode.lua): it starts the engine
-- with { grind = AA.Grind } and answers the same contract (Act / Accept /
-- Arrived / Unengaged / ErrandTick / BeforeVendor / VendorSlot). Target
-- choice (nearestUnit), pulling, fighting, looting, resting, flee, avoid,
-- the vendor/repair gate and death recovery are the engine's own, unchanged.
-- Unit facts (level, reaction, classification, creature type) are read by
-- AA.GrindMode.Facts, and the mob filter is AA.GrindLogic.Accept.
--
-- STOP CONDITIONS end the GRIND only; they do not stop the bot (no AA.StopBot).
-- The quest-engine grind source is released, the reason is logged, Status() reads
-- state = "finished" with the reason in `why`, and opts.onFinish(reason, status)
-- is called inside a pcall. Bot-wide stops (Settings > Safety: stop at level,
-- run time, deaths) keep working underneath, whatever runs.
--   untilBagsFull = free bag slots at or below Settings > Inventory >
--   Vendoring's free-slot count (the SAME threshold the vendor gate uses).
--
-- CENTRE PRE-CHECK. Before starting, AANav (AA.Nav:RouteFacts: the existing client
-- call, which stamps the flavour -- classic_beta requests carry 'classic_beta')
-- is asked for a route from the player to the centre. A DEFINITE no (the server
-- answered: no route, off the mesh, or a partial route ending more than
-- GAVE_UP_YD short) returns false, "centre unreachable: <reason>" and nothing
-- starts. NO ANSWER (server down, loading, timeout, no map or position, no Nav)
-- is UNKNOWN, not "no": a warning is logged and the grind starts anyway; the
-- three-strikes walk-back error stays the backstop. The reply is asynchronous
-- when the server is really asked: FromCentre then returns true and the grind
-- starts (state "checking" until then) -- or, on a late definite no, ends at
-- once as "finished" with the reason and onFinish is called.
--
-- A NIL IS A QUESTION. An unreadable position, level or counter is never a
-- stop and never "no mobs": the unit is skipped THIS tick and asked again, a
-- counter that cannot be read stops nothing. Bad arguments return
-- false, reason; nothing here throws into the caller.
local Host, AA = ...

local C = { name = "Grind" }
AA.Grind = C

local LOG = "Grind"

C.cfg = {
    ARRIVE_YD = 6,           -- the centre is reached within this
    EDGE_YD = 10,            -- the engine's GRIND_EDGE_YD: a mob counts this far inside the leash
    GAVE_UP_YD = 12,         -- a walk that ends farther than this did not get there
    MAX_RADIUS = 300,
    MAX_COORD = 20000,       -- |x|,|y| beyond this is no map this game has
    SCAN_S = 0.5,            -- idle: how often the unit list is rescanned
    WAIT_LOG_S = 30,         -- idle: one log line per this
    UNENGAGED_S = 6,         -- after a pull that engaged nothing, stand down this long
    RETRY_WALK_S = 120,      -- after MAX_WALK_FAILS failed returns, stop trying this long
    MAX_WALK_FAILS = 3,
    SWEEP_POINTS = 4,        -- after a kill with nothing in sight: this many points round the area before going home
    SWEEP_FRAC = 0.6,        -- a sweep point sits this fraction of the radius from the centre
    SWEEP_ARRIVE_YD = 8,     -- a sweep point is reached within this
    SWEEP_MIN_YD = 8,        -- no sweep when the radius is under twice this
    FACT_TTL = 5,            -- read by AA.GrindMode.Facts (self.cfg)
    BORROWS_PER_TICK = 6,    -- read by AA.GrindMode.Facts (self.cfg)
}

-- The limits of a route's grind area (Route Recorder > Grind area card). The
-- radius is Validate's own range; the preset chips are the card's.
C.AREA = {
    RADIUS_MIN = 5, RADIUS_MAX = 300, RADIUS_DEFAULT = 40,
    PRESETS = { 20, 40, 80, 150 },
    ARRIVE_MIN = 3, ARRIVE_MAX = 20,
    -- A Radius Farm with several zones: seconds at a zone's centre with nothing
    -- to pull before the grinder moves on to the next zone (= routes.lua's
    -- @grindmoveon bounds).
    MOVEON_MIN = 5, MOVEON_MAX = 600, MOVEON_DEFAULT = 30,
}

-- ---------------------------------------------------------------- reads

local function now()
    local t = 0
    pcall(function() t = GetTime() end)
    return tonumber(t) or 0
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
    return x, y, z
end

-- The blacklist circle ({ x, y, z, r }, AA.GrindMode's st.black) holding
-- (x, y, z), or nil. No circles -> nil at once. An unreadable z is tested flat.
local function blackHit(circles, x, y, z, pad)
    if type(circles) ~= "table" or circles[1] == nil then return nil end
    local G = AA.GrindLogic
    if not (G and G.InCircle) then return nil end
    z = tonumber(z)
    if z then return G.InCircle(circles, x, y, z, pad) end
    for i = 1, #circles do
        local c = circles[i]
        if c and G.InCircle({ c }, x, y, tonumber(c.z) or 0, pad) then return c end
    end
    return nil
end

local function playerLevel()
    local lv
    pcall(function() lv = unum(UnitLevel("player")) end)
    if lv and lv > 0 then return lv end
    return nil
end

local function currentMap()
    local m
    pcall(function() m = tonumber(AA.Nav and AA.Nav:ResolveMapId()) end)
    return m
end

local function killsNow()
    local k
    pcall(function()
        local c = AA.SessionReport and AA.SessionReport:Counts()
        k = c and tonumber(c.kills)
    end)
    return k
end

local function freeSlots()
    local n
    pcall(function() n = unum(AA.Looting:FreeBagSlots()) end)
    return n
end

local function bagThreshold()
    local at
    pcall(function() at = tonumber(AA.VendorCfg:Get("free_slots")) end)
    return at or 2
end

local function defer(fn)
    local okT = pcall(function() C_Timer.After(0, fn) end)
    if not okT then pcall(fn) end
end

-- ---------------------------------------------------------------- pure

local function finite(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function list(name, v)
    if v == nil then return {} end
    if type(v) ~= "table" then return nil, name .. " must be a list" end
    local out = {}
    for _, e in ipairs(v) do
        if type(e) == "string" and e ~= "" then
            out[#out + 1] = { name = e }
        elseif type(e) == "number" and e > 0 and e == math.floor(e) then
            out[#out + 1] = { id = e }
        else
            return nil, name .. " entries must be a name (string) or an npc id (number)"
        end
    end
    return out
end

-- Check the arguments. -> spec | nil, reason. Never throws.
function C.Validate(x, y, z, radius, opts)
    local M = C.cfg
    if not (finite(x) and finite(y) and finite(z)) then
        return nil, "the centre x, y, z must be finite numbers"
    end
    if math.abs(x) > M.MAX_COORD or math.abs(y) > M.MAX_COORD or math.abs(z) > M.MAX_COORD then
        return nil, "the centre is outside any map this game has"
    end
    if not finite(radius) or radius <= 0 then return nil, "the radius must be a number above 0" end
    if radius > M.MAX_RADIUS then
        return nil, ("the radius %d is above the maximum of %d yards"):format(radius, M.MAX_RADIUS)
    end
    if opts ~= nil and type(opts) ~= "table" then return nil, "opts must be a table" end
    opts = opts or {}
    local sp = { x = x, y = y, z = z, radius = radius, opts = opts }
    for _, k in ipairs({ "allowElites", "allowPlayersFlagged", "skipGrey", "untilBagsFull", "skipNavCheck" }) do
        if opts[k] ~= nil and type(opts[k]) ~= "boolean" then return nil, k .. " must be true or false" end
    end
    if opts.onFinish ~= nil and type(opts.onFinish) ~= "function" then return nil, "onFinish must be a function" end
    for _, k in ipairs({ "minLevel", "maxLevel", "maxKills", "maxSeconds", "untilLevel", "mapId" }) do
        local v = opts[k]
        if v ~= nil and not (finite(v) and v > 0) then return nil, k .. " must be a number above 0" end
    end
    if opts.minLevel and opts.maxLevel and opts.minLevel > opts.maxLevel then
        return nil, "minLevel is above maxLevel"
    end
    local inc, why = list("include", opts.include)
    if not inc then return nil, why end
    local exc, why2 = list("exclude", opts.exclude)
    if not exc then return nil, why2 end
    local G = AA.GrindLogic
    local cfg = G and G.Defaults() or {}
    -- Everything the level window would drop is ours to decide here: widen
    -- GrindLogic's window to "any", then apply minLevel / maxLevel.
    cfg.below, cfg.above, cfg.grey = 200, 200, opts.skipGrey == false
    cfg.skipElites = opts.allowElites ~= true
    cfg.allow, cfg.block = inc, exc
    cfg.prioRares = false
    sp.cfg = cfg
    return sp
end

-- Is (ux, uy, uz) inside the sphere round (cx, cy, cz)? 3D when both heights
-- read, flat when either does not. An unreadable x or y is false (asked again).
function C.Within(cx, cy, cz, r, ux, uy, uz)
    ux, uy = tonumber(ux), tonumber(uy)
    if not (ux and uy) then return false end
    local d2 = (ux - cx) ^ 2 + (uy - cy) ^ 2
    uz = tonumber(uz)
    if uz and cz then d2 = d2 + (uz - cz) ^ 2 end
    return d2 <= r * r
end

-- s = { kills, seconds, level, free, threshold }, spec -> reason | nil.
-- Any unreadable input (nil) stops nothing.
function C.StopReason(opts, s)
    if type(opts) ~= "table" or type(s) ~= "table" then return nil end
    if opts.maxKills and s.kills and s.kills >= opts.maxKills then
        return ("%d kills reached"):format(opts.maxKills)
    end
    if opts.maxSeconds and s.seconds and s.seconds >= opts.maxSeconds then
        return ("%d seconds elapsed"):format(opts.maxSeconds)
    end
    if opts.untilLevel and s.level and s.level >= opts.untilLevel then
        return ("level %d reached"):format(opts.untilLevel)
    end
    if opts.untilBagsFull and s.free and s.threshold and s.free <= s.threshold then
        return "bags are full"
    end
    return nil
end

-- AANav's answer (Nav:RouteFacts) -> "yes" | "no", reason | nil (unknown).
--   nil facts                 unknown (no answer is a question)
--   { ok = false, code }      "no"  (the server answered: no route / off mesh)
--   { ok, partial }           "no" when the route ends more than GAVE_UP_YD short;
--                             "yes" when within it; unknown when the gap is unread
--   { ok }                    "yes"
function C.NavVerdict(facts)
    if type(facts) ~= "table" then return nil end
    if facts.ok == false then
        return "no", ("no route (%s)"):format(tostring(facts.code or "no path"))
    end
    if facts.ok ~= true then return nil end
    if facts.partial then
        local gap = tonumber(facts.gap)
        if not gap then return nil end
        if gap > C.cfg.GAVE_UP_YD then
            return "no", ("the route ends %d yd short of it"):format(gap)
        end
    end
    return "yes"
end

-- ---------------------------------------------------------------- the API

function C:IsRunning()
    if self._pending then return true end
    if not self._st then return false end
    local QE = AA.QuestEngine
    if QE and QE._grind ~= self then
        -- The engine was stopped or taken by another source behind our back.
        self:_close("the engine stopped")
        return false
    end
    return true
end

function C:FromCentre(x, y, z, radius, opts)
    local okV, sp, why = pcall(C.Validate, x, y, z, radius, opts)
    if not okV then return false, "bad arguments: " .. tostring(sp) end
    if not sp then return false, why end
    if self:IsRunning() then return false, "already grinding from a centre (call AA.Grind:Stop() first)" end
    if AA.GrindMode and AA.GrindMode.Active and AA.GrindMode:Active() then
        return false, "the Grinding script is running (stop it first)"
    end
    local QE = AA.QuestEngine
    if not (QE and QE.Start) then return false, "the quest engine is not loaded" end
    if not (AA.GrindMode and AA.GrindMode.Facts and AA.GrindLogic) then
        return false, "AA.GrindMode / AA.GrindLogic are not loaded"
    end
    local wantMap = sp.opts.mapId
    if wantMap then
        local m = currentMap()
        if m and m ~= wantMap then
            return false, ("the centre is on map %d and we are on map %d"):format(wantMap, m)
        end
    end
    if sp.opts.skipNavCheck == true then return self:_begin(sp) end

    -- The up-front reachability check (see the header).
    local token = {}
    local sync, decided, failReason = true, false, nil
    local function resolve(facts)
        if self._pending ~= token then return end
        self._pending = nil
        decided = true
        local v, r = C.NavVerdict(facts)
        if v == "no" then
            failReason = "centre unreachable: " .. r
            if not sync then
                AA.Log:Error(LOG, "%s. Not grinding.", failReason)
                self._last = { kills = 0, seconds = 0, reason = failReason, state = "finished" }
                C._fire(sp.opts, failReason, self:Status())
            end
            return
        end
        if v == nil then
            AA.Log:Warn(LOG, "AANav gave no answer about the centre (%.0f, %.0f, %.0f); starting anyway.",
                sp.x, sp.y, sp.z)
        end
        if not sync then self:_begin(sp) end
    end
    self._pending = token
    self._pendingSince = now()
    local px, py, pz = playerPos()
    local map = sp.opts.mapId or currentMap()
    local Nav = AA.Nav
    local asked = false
    if Nav and Nav.RouteFacts and map and px and py and pz then
        asked = pcall(Nav.RouteFacts, Nav, map, px, py, pz, sp.x, sp.y, sp.z, resolve, { wantGap = true })
    end
    if not asked then resolve(nil) end
    sync = false
    if decided then
        if failReason then return false, failReason end
        return self:_begin(sp)
    end
    return true, "checking that the centre is reachable"
end

-- The start proper: the engine takes this object as its grind source.
function C:_begin(sp)
    local QE = AA.QuestEngine
    local wantMap = sp.opts.mapId
    self.cfg = setmetatable({}, { __index = C.cfg })
    self._st = {
        spec = sp, startedAt = now(), kills0 = killsNow(), state = "starting",
        slots = {}, map = wantMap or currentMap(),     -- AA.GrindErrands reads these
        facts = {}, budget = { at = -1, n = 0 }, walkFails = 0,
    }
    self._last = nil
    local okS, err = pcall(QE.Start, QE, { grind = self })
    if not okS then
        self._st = nil
        return false, "the quest engine failed to start: " .. tostring(err)
    end
    C._overridesOn()
    AA.Log:Info(LOG, "grinding from the centre (%.0f, %.0f, %.0f), radius %d yd.", sp.x, sp.y, sp.z, sp.radius)
    return true
end

-- opts.onFinish(reason, status), never allowed to throw into the engine.
function C._fire(opts, reason, status)
    local fn = type(opts) == "table" and opts.onFinish
    if type(fn) ~= "function" then return end
    local ok, err = pcall(fn, reason, status)
    if not ok then AA.Log:Warn(LOG, "onFinish threw: %s", tostring(err)) end
end

function C:_close(reason, state)
    local st = self._st
    if not st then return false end
    self._st = nil
    C._overridesOff()
    self._last = { kills = self:_kills(st), seconds = now() - st.startedAt, reason = reason, state = state }
    if AA.GrindErrands and AA.GrindErrands.Abort then
        pcall(AA.GrindErrands.Abort, AA.GrindErrands, reason or "grinding stopped")
    end
    AA.Log:Info(LOG, "grinding from the centre ended (%s): %s kills in %d s.",
        tostring(reason or "stopped"), tostring(self._last.kills or "?"), self._last.seconds)
    return true
end

function C:Stop(reason)
    if self._pending then
        self._pending = nil      -- a late nav answer is then ignored
        return true
    end
    local st = self._st
    if not st then return false end
    self:_close(reason or "stopped")
    local QE = AA.QuestEngine
    if QE and QE._grind == self and QE.Stop then pcall(QE.Stop, QE) end
    return true
end

function C:_kills(st)
    local k = killsNow()
    if k and st.kills0 and k >= st.kills0 then return k - st.kills0 end
    return nil
end

-- -> { running, state, kills, seconds, centre, radius, why }; after a stop
-- the last session's numbers with running = false.
function C:Status()
    local st = self._st
    if self._pending then
        return { running = true, state = "checking", seconds = now() - (self._pendingSince or now()),
                 why = "asking AANav whether the centre is reachable" }
    end
    if not (st and self:IsRunning()) then
        local l = self._last or {}
        return { running = false, state = l.state or "stopped", kills = l.kills, seconds = l.seconds, why = l.reason }
    end
    local sp = st.spec
    return { running = true, state = st.state, kills = self:_kills(st), seconds = now() - st.startedAt,
             centre = { x = sp.x, y = sp.y, z = sp.z }, radius = sp.radius, why = st.why }
end

-- ---------------------------------------------------------------- the source

-- Is this unit a pull target? Position first (cheap, and the radius test),
-- then the unit's facts through the shared filter.
function C:Accept(u)
    local st = self._st
    if not st or type(u) ~= "table" then return false end
    local sp = st.spec
    local ux, uy, uz
    local okP = pcall(function() ux, uy, uz = u.position() end)
    if not okP or not C.Within(sp.x, sp.y, sp.z, sp.radius, ux, uy, uz) then return false end
    local g = unwrap(u.guid)
    if sp.opts.allowPlayersFlagged ~= true and type(g) == "string" and g:find("^Player%-") then return false end
    local f = AA.GrindMode.Facts(self, u)
    local okA, yes = pcall(AA.GrindLogic.Accept, f, sp.cfg)
    if not (okA and yes == true) then return false end
    if sp.opts.minLevel or sp.opts.maxLevel then
        local lv = tonumber(f.level)
        if not lv then return false end
        if sp.opts.minLevel and lv < sp.opts.minLevel then return false end
        if sp.opts.maxLevel and lv > sp.opts.maxLevel then return false end
    end
    return true
end

-- The nearest-to-the-player accepted unit inside the sphere, or nil.
function C:_scan()
    local OM = AA.ObjectManager
    if not (OM and OM.List) then return nil end
    local okL, units = pcall(OM.List, OM, "units")
    if not okL or type(units) ~= "table" then return nil end
    local best, bestD
    for _, u in ipairs(units) do
        pcall(function()
            if u.dead == true then return end
            if not self:Accept(u) then return end
            local d = tonumber(u.distance) or 1e9
            if not bestD or d < bestD then best, bestD = u, d end
        end)
    end
    return best
end

function C:_stopGuard(st, t)
    if st.stopping then return st.stopping end
    local why = C.StopReason(st.spec.opts, {
        kills = self:_kills(st), seconds = t - st.startedAt, level = playerLevel(),
        free = freeSlots(), threshold = bagThreshold(),
    })
    if not why then return nil end
    st.stopping, st.state = why, "stopping"
    AA.Log:Info(LOG, "stop condition met: %s. Ending the grind (the bot keeps running).", why)
    defer(function() self:_finish(why) end)
    return why
end

-- A stop condition: end the grind only. The bot is left running and idle.
function C:_finish(why)
    local st = self._st
    if not st then return end
    local opts = st.spec.opts
    self:_close(why, "finished")
    local QE = AA.QuestEngine
    if QE and QE._grind == self and QE.Stop then pcall(QE.Stop, QE) end
    C._fire(opts, why, self:Status())
end

function C:Act(qe)
    local st = self._st
    if not st then return nil end
    local sp, M = st.spec, C.cfg
    local t = now()
    local stop = self:_stopGuard(st, t)
    if stop then return { action = "hold", why = "stopping: " .. stop } end

    if not (st.standDownUntil and t < st.standDownUntil) then
        if not (st.nextScan and t < st.nextScan) then
            local u = self:_scan()
            if u then
                st.nextScan, st.idle = nil, nil
                st.state = "grinding"
                -- leash = radius + the engine's own 10 yd margin, so the
                -- engine's flat circle is exactly `radius` from the centre.
                return { action = "grind", wx = sp.x, wy = sp.y, leash = sp.radius + M.EDGE_YD }
            end
            st.nextScan = t + M.SCAN_S
        end
    end

    return C.IdleAct(st, sp, t, self:_kills(st))
end

-- The "back at the centre" distance of a grind area: its own `arrive` (clamped), else ARRIVE_YD.
function C.ArriveOf(sp)
    local a = type(sp) == "table" and tonumber(sp.arrive) or nil
    if a and a == a then return math.max(C.AREA.ARRIVE_MIN, math.min(C.AREA.ARRIVE_MAX, a)) end
    return C.cfg.ARRIVE_YD
end

-- Nothing to pull: walk back to the centre, or hold there. SHARED with
-- AA.GrindMode, which runs a route that carries a centre (st = the caller's
-- state table; sp = { x, y, z, radius }). Sets st.state / st.lastWaitLog.
function C.IdleAct(st, sp, t, kills)
    local M = C.cfg
    local px, py = playerPos()
    if not (px and py) then
        st.state = "waiting"
        return { action = "hold", why = "position unreadable -- holding" }
    end
    local d = ((px - sp.x) ^ 2 + (py - sp.y) ^ 2) ^ 0.5
    -- A route's grind area can carry two arguments (C.AREA): `arrive`, how close
    -- to the centre counts as back (default ARRIVE_YD), and back = false, which
    -- makes anywhere inside the radius home. Absent = the rules above, unchanged.
    local arrive = C.ArriveOf(sp)
    -- JUST FINISHED A FIGHT with nothing else in sight: sweep the area for the
    -- next mob before going home (tester: the bot walked back to the centre after
    -- every kill instead of looking). A fresh grind with no kill yet is unchanged.
    if st.state == "grinding" then st.sweep, st.sweepWalk = { n = 0 }, false end
    local sw = st.sweep
    local canSweep = sw and sp.back ~= false and not (st.zones and #st.zones > 1)
        and not (st.noWalkUntil and t < st.noWalkUntil)
        and (tonumber(sp.radius) or 0) >= 2 * M.SWEEP_MIN_YD
    if canSweep and sw.n < M.SWEEP_POINTS then
        -- A sweep point inside a blacklist circle (st.black: AA.GrindMode's run
        -- only; nil for grindfromcentre) is not walked to: the next one is
        -- taken, and with every one covered the sweep is over. Tested grown by
        -- SWEEP_ARRIVE_YD: the walk stops anywhere within that of the point, and
        -- that stop must not be inside (final review M-3).
        while not sw.target and sw.n < M.SWEEP_POINTS do
            sw.base = sw.base or math.random() * 2 * math.pi
            local a = sw.base + sw.n * 2 * math.pi / M.SWEEP_POINTS
            local r = sp.radius * M.SWEEP_FRAC
            local tx, ty = sp.x + r * math.cos(a), sp.y + r * math.sin(a)
            if blackHit(st.black, tx, ty, sp.z, M.SWEEP_ARRIVE_YD) then
                sw.n = sw.n + 1
            else
                sw.target = { x = tx, y = ty }
            end
        end
    end
    if canSweep and sw.n < M.SWEEP_POINTS and sw.target then
        st.state, st.sweepWalk = "sweeping", true
        return { action = "walk", x = sw.target.x, y = sw.target.y, z = sp.z, arrive = M.SWEEP_ARRIVE_YD,
                 why = ("searching the grind area for mobs -- point %d of %d"):format(sw.n + 1, M.SWEEP_POINTS) }
    end
    st.sweepWalk = false
    local home = d <= arrive
    if sp.back == false then home = d <= (tonumber(sp.radius) or arrive) end
    if not home and not (st.noWalkUntil and t < st.noWalkUntil) then
        st.state = "returning"
        return { action = "walk", x = sp.x, y = sp.y, z = sp.z, arrive = arrive,
                 why = ("returning to the grind centre -- %d yd away"):format(d) }
    end
    st.state = "waiting"
    if not st.lastWaitLog or t - st.lastWaitLog >= M.WAIT_LOG_S then
        st.lastWaitLog = t
        AA.Log:Info(LOG, "no valid mobs within %d yd of the centre, waiting (%s kills so far).",
            sp.radius, tostring(kills or "?"))
    end
    -- home = true: holding AT the area with nothing to pull (the multi-zone
    -- move-on clock in AA.GrindMode counts only this hold).
    return { action = "hold", why = "waiting for mobs near the grind centre", home = true }
end

-- ---------------------------------------------------------------- radius zones
--
-- A RADIUS FARM CAN HOLD SEVERAL ZONES (owner, 2026-11-09: "can we keep radius
-- farm but make the lower UI the same as Looped route so we can set MULTIPLE
-- radius zones"). Each zone is a centre and a radius; the grinder farms ONE zone
-- at a time with exactly the one-centre rules above (Within / IdleAct /
-- NoteArrived). THE NEXT-ZONE RULE (AA.GrindMode): one centre never "finishes"
-- -- it waits for respawns -- so a zone counts as EXHAUSTED once the bot has
-- held at its centre (IdleAct's home hold) with nothing to pull for `moveon`
-- seconds; then it walks to the next zone in the list (GrindLogic.NextIndex:
-- wraps on a loop, ping-pongs on an open route -- the Looped Route rule). A zone
-- whose centre proves unreachable (NoteArrived's three strikes) is skipped the
-- same way. With ONE zone nothing moves: the old radius farm, unchanged.

-- moveon seconds -> a clamped whole number, or the default (nil / junk).
function C.ClampMoveOn(v)
    local A = C.AREA
    v = tonumber(v)
    if not finite(v) then return A.MOVEON_DEFAULT end
    return math.max(A.MOVEON_MIN, math.min(A.MOVEON_MAX, math.floor(v + 0.5)))
end

-- Pure: has the bot idled at this zone long enough to move on?
-- idleSince = when the home hold began (nil = not idling); n = zone count.
function C.ZoneExhausted(idleSince, t, moveon, n)
    if (tonumber(n) or 0) < 2 then return false end
    idleSince, t = tonumber(idleSince), tonumber(t)
    if not (idleSince and t) then return false end
    return t - idleSince >= C.ClampMoveOn(moveon)
end

-- A list of zone rows -> clean zones { x, y, z, radius, back, arrive, label }
-- (bad rows dropped). back / arrive are the route's, shared by every zone.
function C.CleanZones(rows, back, arrive)
    local out = {}
    if type(rows) ~= "table" then return out end
    for _, row in ipairs(rows) do
        local z = C.CleanArea(type(row) == "table" and {
            x = row.x, y = row.y, z = row.z, radius = row.radius, back = back, arrive = arrive } or nil)
        if z then
            if type(row.label) == "string" and row.label ~= "" then z.label = row.label end
            out[#out + 1] = z
        end
    end
    return out
end

-- Called by the engine when a walk act ended: we got there, or the engine
-- struck the point (unreachable) / stopped as near as it gets.
function C:Arrived(qe)
    local st = self._st
    if not st then return end
    C.NoteArrived(st, st.spec)
end

-- A walk to the centre ended. SHARED with AA.GrindMode (see IdleAct).
function C.NoteArrived(st, sp)
    local M = C.cfg
    -- A sweep point reached (or struck): the next one, no verdict on the centre.
    if st.sweepWalk and st.sweep then
        st.sweepWalk = false
        st.sweep.n, st.sweep.target = st.sweep.n + 1, nil
        return
    end
    local px, py = playerPos()
    if not (px and py) then return end
    local d = ((px - sp.x) ^ 2 + (py - sp.y) ^ 2) ^ 0.5
    if d <= M.GAVE_UP_YD then
        st.walkFails = 0
        return
    end
    st.walkFails = (st.walkFails or 0) + 1
    AA.Log:Warn(LOG, "could not walk back to the centre (%.0f yd short), attempt %d of %d.",
        d, st.walkFails, M.MAX_WALK_FAILS)
    if st.walkFails >= M.MAX_WALK_FAILS then
        st.walkFails = 0
        st.noWalkUntil = now() + M.RETRY_WALK_S
        AA.Log:Error(LOG, "the centre (%.0f, %.0f, %.0f) is unreachable from here; not walking back for %d s. "
            .. "Still grinding mobs inside the radius from where we stand.", sp.x, sp.y, sp.z, M.RETRY_WALK_S)
    end
end

function C:Unengaged(qe)
    local st = self._st
    if st then st.standDownUntil = now() + C.cfg.UNENGAGED_S end
end

-- Town-trip hooks: AA.GrindErrands' (it reads self._st.slots / .map; there are
-- no route slots here, so the vendor gate uses its own nearest-NPC errand).
function C:ErrandTick(qe)
    local st = self._st
    if not st then return nil end
    local stop = self:_stopGuard(st, now())
    if stop then return "stopping: " .. stop end
    local E = AA.GrindErrands
    if not (E and E.Tick) then return nil end
    return E:Tick(self, qe)
end

function C:BeforeVendor(qe) return nil end
function C:VendorSlot(preset) return nil end

-- ---------------------------------------------------------------- route centres
--
-- A GRINDING ROUTE CAN CARRY A CENTRE (owner, 2026-11-07: "the grindfromcetre..
-- can we add that into the route recorder lol? for grinding only of course").
-- Set in Route Recorder > Grind area; stored IN THE ROUTE FILE (the @grindcentre /
-- @grindradius / @grindreturn / @grindarrive headers, aa/systems/routes.lua,
-- Forever only) so a shared route carries it. Routes saved before that keep
-- their profile row grinding.route_centres = { [routeKey] = { x, y, z, radius } },
-- still READ as a fallback and migrated into the file on the next save.
-- AA.GrindMode reads it when it starts the route: the route's own points are
-- then only the centre's neighbourhood, and the bot grinds everything the
-- Grinding settings accept inside the sphere (this file's Within / IdleAct /
-- NoteArrived -- the same rules grindfromcentre uses), walking back to the
-- centre when nothing is there.
--
-- WoW: Forever only. On any other flavour (or one that cannot be classified)
-- Get answers nil and Set refuses, so a stored centre is inert there.
C.KEY_ROUTE_CENTRES = "grinding.route_centres"

local function isForever()
    local ok, v = pcall(function()
        local F = AA.Flavour
        return F and F.IsClassic and F:IsClassic()
    end)
    return ok and v == true
end
C.IsForever = isForever

local function storedCentres()
    local t
    pcall(function() t = AA.Config:Get(C.KEY_ROUTE_CENTRES, nil) end)
    if type(t) ~= "table" then return {} end
    return t
end

-- A row (the route file's meta.grind, or the old profile row) -> a clean
-- { x, y, z, radius, back, arrive } | nil. A bad row is no centre, never a guess.
local function cleanRow(row)
    if type(row) ~= "table" then return nil end
    local x, y, z, r = tonumber(row.x), tonumber(row.y), tonumber(row.z), tonumber(row.radius)
    local okV, sp = pcall(C.Validate, x, y, z, r, nil)
    if not (okV and sp) then return nil end
    local out = { x = x, y = y, z = z, radius = r, back = row.back ~= false }
    if tonumber(row.arrive) then out.arrive = C.ArriveOf(row) end
    return out
end
C.CleanArea = cleanRow

-- -> { x, y, z, radius, back, arrive } | nil. nil also for a Looped Route.
-- THE ROUTE FILE FIRST (the
-- @grindcentre headers, aa/systems/routes.lua -- a shared route carries its
-- centre); else the profile row grinding.route_centres[key] kept for routes
-- saved before the headers existed. The recorder migrates such a row into the
-- file on that route's next save and clears it.
function C.GetRouteCentre(routeKey)
    if not isForever() or type(routeKey) ~= "string" or routeKey == "" then return nil end
    local fromFile, loopStyle
    pcall(function()
        local r = AA.Routes and AA.Routes.Load and AA.Routes:Load(routeKey)
        if r and r.meta and r.meta.purpose == "grinding" then
            -- A Looped Route (@grindstyle loop) walks its points: no centre, and
            -- no profile-row fallback either (the file said which style it is).
            if r.meta.grindstyleExplicit and r.meta.grindstyle == "loop" then loopStyle = true end
            fromFile = cleanRow(r.meta.grind)
        end
    end)
    if loopStyle then return nil end
    if fromFile then return fromFile end
    return cleanRow(storedCentres()[routeKey])
end

-- -> zones, moveon | nil. Every radius zone of a Radius Farm route, zone 1
-- first (the file's @grindzone lines; a file with one centre, or only the old
-- profile row, is ONE zone). nil for a Looped Route or no centre at all --
-- exactly when GetRouteCentre is nil.
function C.GetRouteZones(routeKey)
    local c = C.GetRouteCentre(routeKey)
    if not c then return nil end
    local zones, moveon
    pcall(function()
        local r = AA.Routes and AA.Routes.Load and AA.Routes:Load(routeKey)
        local m = r and r.meta
        if m and m.purpose == "grinding" and type(m.grindzones) == "table" then
            zones = C.CleanZones(m.grindzones, c.back, c.arrive)
            moveon = m.grindmoveon
        end
    end)
    if not (zones and #zones > 0) then zones = { c } end
    return zones, C.ClampMoveOn(moveon)
end

-- The profile-row fallback alone (the recorder reads it to migrate).
function C.GetLegacyCentre(routeKey)
    if not isForever() or type(routeKey) ~= "string" or routeKey == "" then return nil end
    return cleanRow(storedCentres()[routeKey])
end

-- -> true | false, reason. The same bounds as grindfromcentre (Validate).
function C.SetRouteCentre(routeKey, x, y, z, radius)
    if not isForever() then return false, "grind centres are WoW: Forever only" end
    if type(routeKey) ~= "string" or routeKey == "" then return false, "save the route first" end
    local okV, sp, why = pcall(C.Validate, x, y, z, radius, nil)
    if not okV then return false, "bad arguments" end
    if not sp then return false, why end
    local all = {}
    for k, v in pairs(storedCentres()) do all[k] = v end
    all[routeKey] = { x = x, y = y, z = z, radius = radius }
    local okS = pcall(function() AA.Config:Set(C.KEY_ROUTE_CENTRES, all) end)
    if not okS then return false, "could not save" end
    return true
end

function C.ClearRouteCentre(routeKey)
    if type(routeKey) ~= "string" then return false end
    local cur = storedCentres()
    if cur[routeKey] == nil then return true end
    local all = {}
    for k, v in pairs(cur) do if k ~= routeKey then all[k] = v end end
    pcall(function() AA.Config:Set(C.KEY_ROUTE_CENTRES, all) end)
    return true
end

-- ---------------------------------------------------------------- preview
--
-- "What would the grinder pull here?" for the Route Recorder's live summary.
-- The SAME test the Grinding script applies to a route with a centre: inside the
-- sphere (C.Within), then AA.GrindMode:Accept with the Grinding settings
-- (AA.Grinding.Cfg) -- the probe is a GrindMode with a state of its own, so the
-- running grind's fact cache and borrow budget are never touched.
--
-- -> { count, lmin, lmax, unread } | nil, why. NIL IS A QUESTION: no grinder
-- code, no unit list, no settings = nil (the card prints "?"), never 0. A unit
-- whose level cannot be read yet is counted in `unread`, not guessed at.
function C.PreviewScan(cen)
    if not isForever() then return nil, "not WoW: Forever" end
    if type(cen) ~= "table" then return nil, "no centre" end
    local cx, cy, cz, r = tonumber(cen.x), tonumber(cen.y), tonumber(cen.z), tonumber(cen.radius)
    if not (cx and cy and r) then return nil, "no centre" end
    local GM = AA.GrindMode
    local OM = AA.ObjectManager
    local src = AA.Grinding and AA.Grinding.Cfg
    if not (GM and GM.Accept and GM.Facts and type(src) == "function" and OM and OM.List) then
        return nil, "the grinder is not loaded"
    end
    local okL, units = pcall(OM.List, OM, "units")
    if not okL or type(units) ~= "table" then return nil, "the unit list cannot be read" end
    local probe = C._probe
    if not probe or probe._src ~= src or probe._gm ~= GM then
        probe = setmetatable({ _src = src, _gm = GM, _cfgSrc = src,
            _st = { facts = {}, budget = { at = -1, n = 0 } } }, { __index = GM })
        C._probe = probe
    end
    local res = { count = 0, unread = 0 }
    for _, u in ipairs(units) do
        pcall(function()
            if u.dead == true then return end
            local ux, uy, uz = u.position()
            if not C.Within(cx, cy, cz, r, ux, uy, uz) then return end
            local f = probe:Facts(u)
            local lv = tonumber(f.level)
            if not (lv and lv > 0) then res.unread = res.unread + 1 end
            if not probe:Accept(u) then return end
            res.count = res.count + 1
            if lv and lv > 0 then
                if not res.lmin or lv < res.lmin then res.lmin = lv end
                if not res.lmax or lv > res.lmax then res.lmax = lv end
            end
        end)
    end
    return res
end

-- The override resolver's ring-mode wrapper rides along for the length of a grind.
local function overridesOn()
    pcall(function() if AA.GrindOverrides then AA.GrindOverrides:Install() end end)
end
local function overridesOff()
    pcall(function() if AA.GrindOverrides then AA.GrindOverrides:Uninstall() end end)
end
C._overridesOn, C._overridesOff = overridesOn, overridesOff

-- Scripts call AA.Grind:FromCentre(...). It is NOT published as a global: a name
-- like grindfromcentre on the client's _G is a fingerprint.

return C
