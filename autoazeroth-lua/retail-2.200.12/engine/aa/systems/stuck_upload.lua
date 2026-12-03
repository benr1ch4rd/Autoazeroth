-- aa/systems/stuck_upload.lua -- AA.StuckUpload: every stuck goes to the website
-- with enough to replay it. (AA.StuckReport, aa/systems/stuck_report.lua, is the
-- different thing: it decides what a stuck MEANS on this client.)
--
-- Owner, 2026-10-31: a tester's bot sits on an island, in water, on a rock, and
-- we have no data on who, where or what. The site groups these into spots; three
-- reports at a spot queue it for an admin, and an approved spot reaches every
-- nav server the way an approved learned object does.
--
-- THE HOOKS: Steering:_noteStuckSpot, Water:_noteStall, Steering:_reportEnd and
-- the island clocks (IE:_tellStuck). They call Capture; Steering's tick and the
-- island tick feed Sample.
--
-- FIRE-AND-FORGET, LIKE aa/systems/nav_object_report.lua: every hook is in
-- pcall, the buffer is cleared before the POST, nothing retries, nothing goes to
-- disk. A lost report costs a report. It cannot cost a step: this file presses
-- no keys, starts no route and changes no state outside itself.
--
-- A REPORT WAITS FOR ITS ENDING. It is captured at the stall, when nobody knows
-- yet how it ends, and is held for an outcome: a later hook at the same spot adds
-- its rungs to the open report, and Resolve writes how the move ended. After
-- HOLD_S it goes anyway. No outcome field means we never heard, not that it
-- failed.
--
-- A NIL IS A QUESTION: an unreadable value is left OUT of the report (the site
-- stores null). false is only sent when the client said false.
--
-- THE SERIAL KEY IS NOT SENT. The session token identifies the licence on the
-- site. A player's name is never sent either: a player target reads "player".
local Host, AA = ...
-- These natives are on AA.Native, not on the real _G (boot.lua). Resolved at call time,
-- so an absent one behaves as before: issecretvalue -> false, the others raise.
local function issecretvalue(...)
    local f = (AA and AA.Native and AA.Native.issecretvalue) or (AA and AA.Host and AA.Host.issecretvalue)
    if f then return f(...) end
    return false
end

local json = Host.Utils.JSON
local http = Host.HTTP

local U = {}

U.URL = "https://autoazeroth.com/api/nav/stuck/report"
U.MAX_BUFFER = 10        -- also the site's per-POST cap
U.FLUSH_EVERY = 60       -- seconds between sends
U.TICK = 15
U.HOLD_S = 45            -- how long a report waits for its outcome
U.SPOT_YD = 10           -- one spot, the same as Water's stall spot
U.SPOT_KEEP_S = 300      -- a sent spot is not reported again for this long
U.MAX_PER_HOUR = 20      -- under the site's own 30
U.MOVED_YD = 30          -- this far from it and it no longer has us
U.TRAIL = 20             -- positions kept
U.TRAIL_GAP_S = 1        -- at most one a second...
U.TRAIL_MOVE_YD = 1      -- ...and only when we moved...
U.TRAIL_BEAT_S = 5       -- ...or this long has passed, so standing still shows
U.MAX_WAYPOINTS = 30
U.MAX_CIRCLES = 24
U.MAX_RUNGS = 16
U.MAX_TEXT = 48

U._buf = {}
U._trail = {}
U._trailAt = nil
U._recent = {}           -- spots already sent: { map, x, y, at }
U._lastFlush = nil
U._hourAt, U._hourN = nil, 0

local function finite(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function tenth(v) return math.floor(v * 10 + 0.5) / 10 end

local function now()
    local t
    pcall(function() t = GetTime() end)
    return finite(t) and t or nil
end

local function dist(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return math.sqrt(dx * dx + dy * dy)
end

-- A read that throws, or a secret, is nil.
local function plain(v)
    if v == nil then return nil end
    local ok, out = pcall(function()
        if AA.Unwrap then v = AA.Unwrap(v) end
        local sec = issecretvalue
        if type(sec) == "function" and sec(v) then return nil end
        return v
    end)
    if ok then return out end
    return nil
end

local function text(v, max)
    v = plain(v)
    if type(v) ~= "string" then return nil end
    local ok, out = pcall(function()
        if v == "" then return nil end
        return v:gsub("[^%w%s%p]", "?"):sub(1, max or U.MAX_TEXT)
    end)
    if ok then return out end
    return nil
end

-- AA.SafeBool answers its DEFAULT for an unreadable value, so asking twice with
-- opposite defaults tells a real answer from no answer (stuck_report.lua).
local function tri(fn, ...)
    if type(fn) ~= "function" or not AA.SafeBool then return nil end
    local a, b = AA.SafeBool(true, fn, ...), AA.SafeBool(false, fn, ...)
    if a ~= b then return nil end
    return a
end

local function try(fn, ...)
    local ok, v = pcall(fn, ...)
    if ok then return v end
    return nil
end

local function point(x, y, z)
    if not (finite(x) and finite(y) and finite(z)) then return nil end
    return { tenth(x), tenth(y), tenth(z) }
end

-- A { x, y, z } or { x, y, z, r } array as a route request carries them.
local function numbers(list, max)
    if type(list) ~= "table" then return nil end
    local out = {}
    for i = 1, math.min(#list, max) do
        local c = list[i]
        if type(c) == "table" and finite(c[1]) and finite(c[2]) and finite(c[3]) then
            local one = { tenth(c[1]), tenth(c[2]), tenth(c[3]) }
            if finite(c[4]) then one[4] = tenth(c[4]) end
            out[#out + 1] = one
        end
    end
    if #out > 0 then return out end
    return nil
end

-- The tuning knobs the route was asked with, for the replay.
local function knobs(cfg)
    if type(cfg) ~= "table" then return nil end
    local out, any = {}, false
    for k, v in pairs(cfg) do
        if type(k) == "string" and (finite(v) or type(v) == "boolean") then
            out[k], any = v, true
        end
    end
    if any then return out end
    return nil
end

-- === THE TRAIL ============================================================
-- Called from Steering's 50 Hz tick, so the common path is one comparison.
function U:Sample(x, y, z)
    local t = now()
    if not t then return end
    local at = self._trailAt
    if at and (t - at) < U.TRAIL_GAP_S then return end
    if not (finite(x) and finite(y) and finite(z)) then return end
    local tr = self._trail
    local last = tr[#tr]
    if last and at and (t - at) < U.TRAIL_BEAT_S
        and dist(x, y, last[1], last[2]) < U.TRAIL_MOVE_YD then return end
    self._trailAt = t
    tr[#tr + 1] = { tenth(x), tenth(y), tenth(z) }
    if #tr > U.TRAIL then table.remove(tr, 1) end
end

-- === THE READS ============================================================
local function classToken()
    local fn = UnitClass
    if type(fn) ~= "function" then return nil end
    local _, tok = fn("player")
    tok = text(tok, 16)
    if tok and tok:find("^%u+$") then return tok end
    return nil
end

local function targetLabel()
    if tri(UnitExists, "target") ~= true then return nil end
    if tri(UnitIsPlayer, "target") ~= false then return "player" end
    return text(UnitName and UnitName("target"))
end

local function zoneName()
    local SR = AA.StuckReport
    if SR and SR._env and SR._env.zone then return text(SR._env.zone()) end
    return nil
end

local function activity()
    local S = AA.State
    if S and S.Label then return text(S:Label()) end
    return nil
end

local function rungsOf(S, e)
    local out = {}
    if S then
        local n = plain(S._stuckAttempts)
        if finite(n) and n > 0 then out[#out + 1] = "ladder " .. tostring(n) end
        if S._hardStuck == true then out[#out + 1] = "hard stuck" end
        local blk = S._blk and text(S._blk.class, 16)
        if blk then out[#out + 1] = "rays: " .. blk end
    end
    if type(e) == "table" then
        out[#out + 1] = ("water jumps %s sides %s shores %s"):format(tostring(e.jumps or 0),
            tostring(e.sides or 0), tostring(e.shores or 0))
    end
    return out
end

local function addRung(rep, r)
    r = text(r)
    if not r then return end
    local list = rep.rungs
    for i = 1, #list do
        if list[i] == r then return end
    end
    if #list < U.MAX_RUNGS then list[#list + 1] = r end
end

-- The route: what the server was last asked (Nav._lastAsk) and what we are
-- walking. Each read alone, so one bad field costs that field.
local function routeInto(rep, S, map)
    local Nav = AA.Nav
    local ask = Nav and Nav._lastAsk
    if type(ask) == "table" and ask.map == map then
        if type(ask.start) == "table" then
            rep.start = point(ask.start[1], ask.start[2], ask.start[3])
        end
        if type(ask.target) == "table" then
            rep.dest = point(ask.target[1], ask.target[2], ask.target[3])
        end
        rep.avoid = numbers(ask.avoid, U.MAX_CIRCLES)
        rep.obstacles = numbers(ask.obstacles, U.MAX_CIRCLES)
        rep.config = knobs(ask.config)
    end
    local pts, idx = S and S._points, S and S._index
    if type(pts) == "table" then
        if not rep.start and pts[1] then rep.start = point(pts[1].x, pts[1].y, pts[1].z) end
        local goal = S._goal or pts[#pts]
        if not rep.dest and goal then rep.dest = point(goal.x, goal.y, goal.z) end
        local first = finite(idx) and math.max(1, idx - 5) or 1
        local wps = {}
        for i = first, math.min(#pts, first + U.MAX_WAYPOINTS - 1) do
            local p = pts[i]
            local one = p and point(p.x, p.y, p.z)
            if one then wps[#wps + 1] = one end
        end
        if #wps > 0 then rep.waypoints = wps end
        if finite(idx) then rep.wp_index = idx - first + 1 end
    end
    if Nav then
        local sid = Nav._session and Nav._session.id or Nav._lastSid
        rep.nav_session = text(sid, 64)
        rep.nav_version = text(Nav._build, 32)
    end
end

local function waterInto(rep, px, py, pz, S, t)
    local W = AA.Water
    if not W then return end
    if W.Swimming then
        local sw = W.Swimming()
        if type(sw) == "boolean" then rep.swimming = sw end
    end
    if W.Submerged and W.Breath then
        local sub = W.Submerged(W.Breath())
        if type(sub) == "boolean" then rep.submerged = sub end
    end
    if rep.swimming ~= true or not W.SurfaceZ then return end
    local sz = W:SurfaceZ(px, py, pz, t)
    if not finite(sz) then return end
    rep.surface_z = tenth(sz)
    local wp = S and type(S._points) == "table" and S._points[S._index or 0]
    if wp and finite(wp.z) then rep.edge_h = tenth(wp.z - sz) end
end

-- === CAPTURE ==============================================================
local function findOpen(self, map, x, y)
    for i = 1, #self._buf do
        local r = self._buf[i]
        if r.map == map and dist(x, y, r.x, r.y) <= U.SPOT_YD then return r end
    end
    return nil
end

local function sentLately(self, map, x, y, t)
    local keep, hit = {}, false
    for i = 1, #self._recent do
        local s = self._recent[i]
        if (t - s.at) < U.SPOT_KEEP_S then
            keep[#keep + 1] = s
            if s.map == map and dist(x, y, s.x, s.y) <= U.SPOT_YD then hit = true end
        end
    end
    self._recent = keep
    return hit
end

local function hourFull(self, t)
    if not self._hourAt or (t - self._hourAt) >= 3600 then
        self._hourAt, self._hourN = t, 0
    end
    return self._hourN >= U.MAX_PER_HOUR
end

local function merge(rep, ctx)
    if ctx.rung then addRung(rep, ctx.rung) end
    if ctx.outcome and rep.outcome == nil then rep.outcome = text(ctx.outcome) end
    if ctx.circle and not rep.mark then
        local c = ctx.circle
        if finite(c.x) and finite(c.y) and finite(c.r) then
            rep.mark = { tenth(c.x), tenth(c.y), tenth(finite(c.z) and c.z or rep.z), tenth(c.r) }
        end
    end
end

-- ctx (all optional): px, py, pz; steer; circle (the keep-out just marked, with
-- x y z r); water (Water's episode memory); rung; outcome; target.
-- -> the open report, or nil when none was taken.
function U:Capture(trigger, ctx)
    ctx = ctx or {}
    local t = now()
    if not t then return nil end
    local AN = AA.ArenaNav
    if AN and AN.IsAvailable and AN:IsAvailable() then return nil end

    local px, py, pz = ctx.px, ctx.py, ctx.pz
    if not (finite(px) and finite(py) and finite(pz)) then
        local f = Host.ObjectPosition
        if type(f) == "function" then px, py, pz = f("player") end
    end
    if not (finite(px) and finite(py) and finite(pz)) then return nil end

    local map = try(function() return AA.Nav and AA.Nav.ResolveMapId and AA.Nav:ResolveMapId() end)
    if not finite(map) then map = nil end

    local open = findOpen(self, map, px, py)
    if open then merge(open, ctx); return open end
    if #self._buf >= U.MAX_BUFFER or sentLately(self, map, px, py, t) or hourFull(self, t) then
        return nil
    end
    self._hourN = self._hourN + 1

    local S = ctx.steer or AA.Steering
    local rep = { at = t, trigger = text(trigger), map = map,
                  x = tenth(px), y = tenth(py), z = tenth(pz), rungs = {} }
    rep.zone = try(zoneName)
    rep.class = try(classToken)
    rep.mounted = try(tri, IsMounted)
    rep.flying = try(tri, IsFlying)
    rep.activity = try(activity)
    rep.target = text(ctx.target) or try(targetLabel)
    rep.bot_version = text(AA.VERSION, 32)
    pcall(waterInto, rep, px, py, pz, S, t)
    pcall(routeInto, rep, S, map)
    local rungs = try(rungsOf, S, ctx.water)
    if rungs then
        for i = 1, #rungs do addRung(rep, rungs[i]) end
    end
    merge(rep, ctx)
    local tr = {}
    for i = 1, #self._trail do tr[i] = self._trail[i] end
    if #tr > 0 then rep.trail = tr end
    self._buf[#self._buf + 1] = rep
    return rep
end

-- How the move ended, for every report still waiting. A report that already has
-- an ending keeps it.
function U:Resolve(outcome)
    outcome = text(outcome)
    if not outcome then return end
    for i = 1, #self._buf do
        local r = self._buf[i]
        if r.outcome == nil then r.outcome = outcome end
    end
end

-- === SEND =================================================================
local function ready(rep, t)
    return rep.outcome ~= nil or (t - rep.at) >= U.HOLD_S
end

local function wire(self, rep, t)
    local out = {}
    for k, v in pairs(rep) do
        if k ~= "at" then out[k] = v end
    end
    if #rep.rungs == 0 then out.rungs = nil end
    if out.outcome == nil then
        -- Nobody told us. Past MOVED_YD it let us go; otherwise it is unknown.
        local last = self._trail[#self._trail]
        if last and dist(last[1], last[2], rep.x, rep.y) >= U.MOVED_YD then
            out.outcome = "moved away"
        end
    end
    out.age_s = math.floor(t - rep.at)
    return out
end

function U:Flush(when)
    if #self._buf == 0 then return false end
    local logout = when == "logout"
    if not logout then
        if not finite(when) then return false end
        if self._lastFlush and when - self._lastFlush < U.FLUSH_EVERY then return false end
    end
    local t = now() or (finite(when) and when) or 0
    local token
    pcall(function() token = AA.Auth:GetSessionToken() end)
    if type(token) ~= "string" or token == "" then return false end
    local flavour
    pcall(function() flavour = AA.Flavour:Get() end)

    local batch, keep = {}, {}
    for i = 1, #self._buf do
        local r = self._buf[i]
        if logout or ready(r, t) then
            batch[#batch + 1] = wire(self, r, t)
            self._recent[#self._recent + 1] = { map = r.map, x = r.x, y = r.y, at = t }
        else
            keep[#keep + 1] = r
        end
    end
    if #batch == 0 then return false end
    self._buf = keep
    if finite(when) then self._lastFlush = when end
    pcall(function()
        local body = json.encode({ session_token = token, flavour = flavour, reports = batch })
        http:POST(U.URL, body, function() end)
    end)
    return true
end

function U:Init()
    if self._inited then return end
    self._inited = true
    local T = C_Timer
    if type(T) == "table" and type(T.NewTicker) == "function" then
        pcall(function()
            self._ticker = T.NewTicker(U.TICK, function()
                pcall(U.Flush, U, now())
            end)
        end)
    end
    local mk = (type(Host.CreateEventFrame) == "function" and Host.CreateEventFrame) or CreateFrame
    if type(mk) == "function" then
        local okF, f = pcall(mk, "Frame")
        if okF and f then
            pcall(f.RegisterEvent, f, "PLAYER_LOGOUT")
            pcall(f.SetScript, f, "OnEvent", function() pcall(U.Flush, U, "logout") end)
            self._frame = f
        end
    end
end

pcall(U.Init, U)

AA.StuckUpload = U
return U
