-- aa/systems/arena_scorecard.lua -- AA.ArenaScorecard: a flight recorder for
-- arena HEALER positioning, so every positioning change is judged by numbers
-- (tools/score_arena_positioning.py) instead of by feel.
--
-- === THIS ADDS NO BEHAVIOUR ==============================================
--
-- It OBSERVES. Every 0.5 s while IsInInstance() says "arena" it reads the
-- player's and every party/arena token's position, alive flags, AA.moveReason
-- (set by aa/systems/bot_move.lua), the player's CC and cast state and, for
-- each visible living foe, distance and line of sight to us. It never moves,
-- targets, casts, or writes to another system.
--
-- === WHAT IT WRITES ======================================================
--
--   <AA.ROOT>logs/arena_positioning.log  (one file, appended across sessions;
--   rotated to .prev past FILE_MAX bytes). One record per line, fields split
--   by "|":
--     M|<wall>|<mySpecId>|<healRange>     a match began (entered an arena)
--     R|<t>|<n>                           round n began (prep event / match start)
--     C|<t>|<slot>:<specId>,...           enemy comp (GetArenaOpponentSpec via
--                                         AA.ArenaCallout:_buildSlots)
--     S|<t>|<ph>|<dead>|<cc>|<cast>|<spd>|<x>,<y>,<z>|<party>|<foes>|<reason>
--         ph    c = player in combat, p = not (prep / between rounds)
--         dead/cc/cast  1 / 0 / ? (? = unreadable -- A NIL IS A QUESTION)
--         spd   GetUnitSpeed("player") (yd/s) or ?
--         party p1=x,y,z,alive;p2=...      (alive 1/0/?)
--         foes  a1=x,y,z,alive,dist,los;... (los 1 = foe sees us, 0 = blocked,
--               ? = not traced: out of budget, out of combat, or no TraceLine)
--         "p3=?" / "a2=?" = the token EXISTS (or UnitExists was unreadable)
--               but its position could not be read -- unknown, not absent
--         reason AA.moveReason, "|" and newlines stripped, or "-"
--     X|<t>                               left the arena
--   <t> is GetTime() seconds, so durations are differences of <t>.
--
-- === CLIENT-CRASH RULES (all from production incidents) ==================
--
--   * FIXED FILENAMES ONLY. Nothing here lists a directory (a timed ListFiles
--     crashed the client inside the loader, 2026-10-06).
--   * NO HANDLE IS HELD. Every write is one WriteFile call, batched: lines
--     buffer in memory and flush every FLUSH_SECS (and on leaving the arena),
--     never per sample.
--   * APPENDING TO A FILE THAT DOES NOT EXIST raises a Lua error popup even
--     inside pcall (aa/systems/island_expeditions.lua, 2026-10-26). So the
--     first flush of a session asks FileExists first and CREATES the file
--     (append=false) when it is missing or the answer is unknown.
--   * EVERY unit read AND every comparison of it is inside pcall: under
--     Midnight taint an arena unit read can be SECRET, and comparing or
--     formatting a secret throws. The tick itself is pcall'd; FAULT_LIMIT
--     faults in a row disable the recorder with ONE Warn.
--   * CHEAP: ~10 ObjectPosition reads and at most MAX_TRACES (5) line-of-sight
--     traces per sample, traces only while in combat. Out of an arena a tick is
--     one IsInInstance call.
--
-- === THE TOGGLE ==========================================================
--
-- Config "combat.arena_scorecard" (Settings > Combat, beside the quest
-- recorder), default ON. Read EVERY tick: off means the tick returns before
-- reading anything and the pending buffer is dropped, so it is not a placebo.
--
-- === WHY ITS OWN FILE, LOADED FROM load_engine.lua =======================
--
-- aa/core/load_engine.lua is the post-auth sequence and ships IN THE BUNDLE,
-- not in tools/pack_engine.py's LOADER_SET, so one req() line there is an
-- ordinary engine ship -- no new loader. Not folded into bot_move.lua (another
-- change in flight there) nor arena_callout.lua (a CANARY_SET file whose byte
-- layout the licence fingerprinting reorders).
local Host, AA = ...

-- A hot reload (Host:Require) must not leave the old ticker appending beside
-- the new one: two tickers would write every sample twice.
do
    local old = AA.ArenaScorecard
    if type(old) == "table" then
        if old._ticker and old._ticker.Cancel then pcall(old._ticker.Cancel, old._ticker) end
        if old._frame and old._frame.UnregisterAllEvents then
            pcall(old._frame.UnregisterAllEvents, old._frame)
        end
        pcall(old._flush, old)
    end
end

local SC = { name = "ArenaScorecard" }
AA.ArenaScorecard = SC

local LOG = "ArenaScorecard"
local CONFIG_KEY = "combat.arena_scorecard"
local floor, sqrt = math.floor, math.sqrt

SC.CFG = {
    TICK = 0.5,             -- sample period (s)
    FLUSH_SECS = 5,         -- write the buffer at most this often
    BUFFER_MAX = 400,       -- hard cap; past it the oldest half is dropped
    MAX_TRACES = 5,         -- line-of-sight traces per sample
    LOS_RANGE = 60,         -- do not trace a foe further than this (yd)
    FAULT_LIMIT = 20,       -- consecutive tick faults before disabling
    WRITE_FAIL_LIMIT = 3,   -- failed writes (any spacing) before disabling
    FILE_MAX = 4000000,     -- rotate to .prev past this many bytes
    COMP_RETRY = 5,         -- seconds between comp reads until one succeeds
}
local C = SC.CFG

SC.PARTY = { "party1", "party2", "party3", "party4" }
SC.FOES = { "arena1", "arena2", "arena3", "arena4", "arena5" }

-- === PURE HELPERS (tested by tools/test_arena_scorecard.lua) ============

local function r1(v) return floor(v * 10 + 0.5) / 10 end
SC.r1 = r1

-- 1 / 0 / ? for a tri-state read.
function SC.flag(v)
    if v == nil then return "?" end
    return v and "1" or "0"
end

-- AA.moveReason as one field: tostring (never formats a secret), "|" and line
-- breaks removed so the record stays one line of fixed fields.
function SC.sanitize(s)
    if s == nil then return "-" end
    local str = tostring(s)
    str = str:gsub("[|\r\n]", " ")
    if str == "" then return "-" end
    return str
end

function SC.dist3(ax, ay, az, bx, by, bz)
    local dx, dy, dz = ax - bx, ay - by, (az or 0) - (bz or 0)
    return sqrt(dx * dx + dy * dy + dz * dz)
end

-- An arena unit we cannot see reads (0,0) (measured live 2026-10-30, arena1
-- before the gates). Treated as "no position", never as a real spot.
function SC.validPos(x, y)
    return type(x) == "number" and type(y) == "number" and not (x == 0 and y == 0)
end

-- s = { t, combat, dead, cc, cast, speed, x, y, z,
--       party = { {tok, x, y, z, alive}, ... },
--       foes  = { {tok, x, y, z, alive, dist, los}, ... }, reason }
function SC.FormatSample(s)
    local p = {}
    for i = 1, #(s.party or {}) do
        local u = s.party[i]
        if u.unknown then
            p[#p + 1] = (u.tok:gsub("party", "p")) .. "=?"
        else
            p[#p + 1] = ("%s=%s,%s,%s,%s"):format(u.tok:gsub("party", "p"), r1(u.x), r1(u.y), r1(u.z or 0),
                SC.flag(u.alive))
        end
    end
    local f = {}
    for i = 1, #(s.foes or {}) do
        local u = s.foes[i]
        if u.unknown then
            f[#f + 1] = (u.tok:gsub("arena", "a")) .. "=?"
        else
            f[#f + 1] = ("%s=%s,%s,%s,%s,%s,%s"):format(u.tok:gsub("arena", "a"), r1(u.x), r1(u.y),
                r1(u.z or 0), SC.flag(u.alive), u.dist and r1(u.dist) or "?", SC.flag(u.los))
        end
    end
    local pos = s.x and ("%s,%s,%s"):format(r1(s.x), r1(s.y), r1(s.z or 0)) or "?"
    return ("S|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s"):format(
        r1(s.t), s.combat and "c" or "p", SC.flag(s.dead), SC.flag(s.cc), SC.flag(s.cast),
        s.speed and r1(s.speed) or "?", pos, table.concat(p, ";"), table.concat(f, ";"),
        SC.sanitize(s.reason))
end

function SC.FormatComp(t, slots)
    local parts = {}
    for i = 1, #(slots or {}) do
        local e = slots[i]
        parts[#parts + 1] = ("%s:%s"):format(tostring(e.slot), tostring(e.specID))
    end
    return ("C|%s|%s"):format(r1(t), table.concat(parts, ","))
end

-- === READS (each one pcall'd, comparison inside) ========================

local function now()
    local ok, t = pcall(GetTime)
    if ok and type(t) == "number" then return t end
    return 0
end

function SC._inArena()
    local ok, yes = pcall(function()
        if type(IsInInstance) ~= "function" then return false end
        return select(2, IsInInstance()) == "arena"
    end)
    return ok and yes == true
end

local function pos(tok)
    local f = Host and Host.ObjectPosition
    if type(f) ~= "function" then return nil end
    local ok, x, y, z = pcall(function()
        local a, b, c = f(tok)
        if type(a) ~= "number" or type(b) ~= "number" then return nil end
        -- An unseen unit reads (0,0); the player's own position never does.
        if tok ~= "player" and a == 0 and b == 0 then return nil end
        return a + 0, b + 0, (type(c) == "number") and (c + 0) or 0
    end)
    if ok and x then return x, y, z end
    return nil
end

-- true alive / false dead / nil unknown.
local function alive(tok)
    local ok, v = pcall(function()
        if type(UnitIsDeadOrGhost) ~= "function" then return nil end
        if UnitIsDeadOrGhost(tok) then return false end
        return true
    end)
    if ok then return v end
    return nil
end

-- true / false / nil (unreadable).
local function exists(tok)
    local ok, v = pcall(function()
        if type(UnitExists) ~= "function" then return nil end
        return UnitExists(tok) and true or false
    end)
    if ok then return v end
    return nil
end

-- The SAME signal bot_move.lua's selfCCd() reads (AA.Engine.player's cc /
-- stunned / rooted / feared, truthiness, never "== true"), plus its own
-- verdict string "held -- controlled". nil = unreadable.
function SC._selfCC(reason)
    if reason == "held -- controlled" then return true end
    local LN = AA.Engine
    local p = LN and LN.player
    if not p then return nil end
    -- Unlike bot_move (whose safe default is "do not freeze"), a measurement
    -- must not turn "nothing readable" into "not controlled": all four nil is
    -- nil, not false.
    local ok, bad = pcall(function()
        local cc, st, ro, fe = p.cc, p.stunned, p.rooted, p.feared
        if cc == nil and st == nil and ro == nil and fe == nil then return nil end
        return (cc or st or ro or fe) and true or false
    end)
    if ok then return bad end
    return nil
end

local function casting()
    local ok, v = pcall(function()
        return (UnitCastingInfo and UnitCastingInfo("player")) ~= nil
            or (UnitChannelInfo and UnitChannelInfo("player")) ~= nil
    end)
    if ok then return v and true or false end
    return nil
end

local function speed()
    local ok, v = pcall(function()
        if type(GetUnitSpeed) ~= "function" then return nil end
        local s = GetUnitSpeed("player")
        if type(s) ~= "number" then return nil end
        return s + 0
    end)
    if ok then return v end
    return nil
end

local function inCombat()
    local ok, v = pcall(function()
        return UnitAffectingCombat and UnitAffectingCombat("player") and true or false
    end)
    return ok and v == true
end

-- true = the foe can see us (ray clear), false = blocked, nil = unknown.
local function losTo(fx, fy, fz, px, py, pz)
    local L = AA.Lidar
    if not (L and type(L.LosBlocked) == "function") then return nil end
    local ok, blocked = pcall(L.LosBlocked, L, fx, fy, fz, px, py, pz)
    if not ok or blocked == nil then return nil end
    return not blocked
end

-- === SAMPLING ============================================================

function SC:_sample(t)
    local s = { t = t - (self._t0 or t), combat = inCombat(), party = {}, foes = {} }
    s.reason = AA.moveReason
    s.x, s.y, s.z = pos("player")
    local a = alive("player")
    if a == nil then s.dead = nil else s.dead = not a end
    s.cc = SC._selfCC(s.reason)
    s.cast = casting()
    s.speed = speed()

    -- A token that EXISTS but has no readable position (unseen, stealthed,
    -- secret) is written as "?" so the scorer can tell "nobody near" from
    -- "somebody we could not place". A token that does not exist is omitted.
    for i = 1, #SC.PARTY do
        local tok = SC.PARTY[i]
        local x, y, z = pos(tok)
        if x then s.party[#s.party + 1] = { tok = tok, x = x, y = y, z = z, alive = alive(tok) }
        elseif exists(tok) ~= false then s.party[#s.party + 1] = { tok = tok, unknown = true } end
    end

    local traces = 0
    for i = 1, #SC.FOES do
        local tok = SC.FOES[i]
        local x, y, z = pos(tok)
        if not x and exists(tok) ~= false then
            s.foes[#s.foes + 1] = { tok = tok, unknown = true }
        end
        if x then
            local u = { tok = tok, x = x, y = y, z = z, alive = alive(tok) }
            if s.x then
                local okD, d = pcall(SC.dist3, x, y, z, s.x, s.y, s.z)
                if okD then u.dist = d end
            end
            if s.combat and u.alive ~= false and u.dist and u.dist <= C.LOS_RANGE
                    and traces < C.MAX_TRACES then
                traces = traces + 1
                u.los = losTo(x, y, z, s.x, s.y, s.z)
            end
            s.foes[#s.foes + 1] = u
        end
    end
    return s
end

-- === FILE ================================================================

function SC:_path() return tostring(AA.ROOT or "/scripts/autoazerothV2/") .. "logs/arena_positioning.log" end

function SC:_push(line)
    local b = self._buf
    b[#b + 1] = line
    if #b > C.BUFFER_MAX then
        local keep = {}
        for i = floor(#b / 2) + 1, #b do keep[#keep + 1] = b[i] end
        self._buf = keep
    end
end

-- First write of a session: never append to a missing file (popup), rotate
-- an oversized one. One FileExists + at most one ReadFile per session.
function SC:_openSession(path)
    if type(AA.EnsureDir) == "function" then
        pcall(AA.EnsureDir, tostring(AA.ROOT or "/scripts/autoazerothV2/") .. "logs")
    end
    local exists = false
    if type(FileExists) == "function" then
        local okE, e = pcall(FileExists, path)
        exists = okE and e and true or false
    end
    if not exists then return false end      -- create it
    -- The size is read ONCE per session; a later re-open after a failed write
    -- does not re-read a multi-megabyte file.
    if self._sizeKnown then return true end
    self._sizeKnown = true
    self._bytes = 0
    if type(ReadFile) == "function" then
        local okR, body = pcall(ReadFile, path)
        if okR and type(body) == "string" then
            self._bytes = #body
            if #body > C.FILE_MAX then
                pcall(WriteFile, path .. ".prev", body, false)
                return false                  -- start fresh
            end
        end
    end
    return true
end

function SC:_flush()
    local b = self._buf
    if #b == 0 then return end
    self._buf = {}
    if type(WriteFile) ~= "function" then return end
    local path = self:_path()
    local blob = table.concat(b, "\n") .. "\n"
    -- NO ROTATION HERE: a flush can land mid-fight, and rotating would split a
    -- match (the scorer drops S lines with no M line) and do a multi-megabyte
    -- read+write in combat. Rotation happens only at a match start (_rotateIfBig).
    local append = self._appendOk
    if self._forceCreate then
        append, self._bytes = false, 0
    elseif not append then
        append = self:_openSession(path)
        if not append then self._bytes = 0 end
    end
    local ok = pcall(WriteFile, path, blob, append and true or false)
    if ok then
        self._appendOk, self._forceCreate = true, false
        self._bytes = (self._bytes or 0) + #blob
    else
        self._appendOk = false
        -- Counted apart from tick faults (which a clean tick resets), so a
        -- write that keeps failing disables the recorder instead of retrying
        -- for ever.
        self._writeFails = (self._writeFails or 0) + 1
        self._lastErr = "write: WriteFile failed"
        if self._writeFails >= C.WRITE_FAIL_LIMIT and not self._disabled then
            self._disabled = true
            self._buf = {}
            if AA.Log then pcall(AA.Log.Warn, AA.Log, LOG, "disabled: %d writes to %s failed",
                self._writeFails, path) end
        end
    end
end

-- At a match start only (prep, never mid-fight): past FILE_MAX, the file moves
-- to .prev and the next flush creates a fresh one.
function SC:_rotateIfBig()
    if not (self._appendOk and (self._bytes or 0) > C.FILE_MAX) then return end
    if type(ReadFile) ~= "function" or type(WriteFile) ~= "function" then return end
    local path = self:_path()
    local okR, body = pcall(ReadFile, path)
    if okR and type(body) == "string" then pcall(WriteFile, path .. ".prev", body, false) end
    self._appendOk, self._bytes = false, 0
    self._sizeKnown = true          -- the fresh file's size is 0; do not re-read
    self._forceCreate = true
end

-- === MATCH / ROUND =======================================================

function SC:_mySpec()
    local HP = AA.HealerProfiles
    local spec, range = "-", "-"
    if HP and type(HP.Current) == "function" then
        local ok, p = pcall(HP.Current, HP)
        if ok and type(p) == "table" then
            spec = tostring(p.specId)
            if type(p.healRange) == "number" then range = tostring(p.healRange) end
        end
    end
    return spec, range
end

function SC:_startMatch(t)
    self:_rotateIfBig()
    self._inMatch, self._t0, self._round = true, t, 0
    local okW, wall = pcall(date, "%Y-%m-%d_%H:%M:%S")
    local spec, range = self:_mySpec()
    self:_push(("M|%s|%s|%s"):format(okW and tostring(wall) or "?", spec, range))
    self:_newRound(t)
end

function SC:_newRound(t)
    self._round = (self._round or 0) + 1
    self._compDone, self._compAt = false, nil
    self._roundCombat = false
    self:_push(("R|%s|%d"):format(r1(t - (self._t0 or t)), self._round))
end

function SC:_endMatch(t)
    if not self._inMatch then return end
    self._inMatch = false
    self:_push(("X|%s"):format(r1(t - (self._t0 or t))))
    self:_flush()
end

function SC:_tryComp(t)
    if self._compDone then return end
    if self._compAt and t - self._compAt < C.COMP_RETRY then return end
    self._compAt = t
    local AC = AA.ArenaCallout
    if not (AC and type(AC._buildSlots) == "function") then self._compDone = true; return end
    local ok, slots = pcall(AC._buildSlots, AC)
    if ok and type(slots) == "table" and #slots > 0 then
        self:_push(SC.FormatComp(t - (self._t0 or t), slots))
        self._compDone = true
    end
end

-- === TICK ================================================================

function SC:_enabled()
    if not AA.Config then return false end
    local ok, v = pcall(AA.Config.Get, AA.Config, CONFIG_KEY, true)
    return ok and v and true or false
end

function SC:_fault(where, err)
    self._faults = (self._faults or 0) + 1
    self._lastErr = tostring(where) .. ": " .. tostring(err)
    if self._faults >= C.FAULT_LIMIT and not self._disabled then
        self._disabled = true
        if AA.Log then pcall(AA.Log.Warn, AA.Log, LOG, "disabled after %d faults: %s",
            self._faults, self._lastErr) end
    end
end

function SC:_tick()
    if self._disabled then return end
    if not self:_enabled() then
        -- Off means off: nothing is read and nothing pending is written.
        if self._inMatch then self._inMatch = false end
        self._buf = {}
        return
    end
    local t = now()
    if not SC._inArena() then
        if self._inMatch then self:_endMatch(t) end
        return
    end
    if not self._inMatch then self:_startMatch(t) end
    self:_tryComp(t)
    local s = self:_sample(t)
    self:_push(SC.FormatSample(s))
    self._samples = (self._samples or 0) + 1
    if s.combat then self._roundCombat = true end
    if not self._lastFlush or t - self._lastFlush >= C.FLUSH_SECS then
        self._lastFlush = t
        self:_flush()
    end
end

function SC:_safeTick()
    local ok, err = pcall(self._tick, self)
    if ok then self._faults = 0 else self:_fault("tick", err) end
end

function SC:_onEvent(event)
    if self._disabled or not self:_enabled() then return end
    if event == "ARENA_PREP_OPPONENT_SPECIALIZATIONS" then
        -- Fires at each Solo Shuffle round's prep as well as the match's, so
        -- it is the round boundary. A new round only once the current one has
        -- seen COMBAT: the match's own first prep event (which can land a tick
        -- or more after zone-in) and a repeated prep event stay in the round
        -- they belong to instead of opening an empty one.
        if self._inMatch and self._roundCombat then
            self:_newRound(now())
        end
    elseif event == "PLAYER_LEAVING_WORLD" or event == "PLAYER_LOGOUT" then
        self:_endMatch(now())
        self:_flush()
    end
end

function SC:Status()
    return { enabled = self:_enabled(), disabled = self._disabled == true, inMatch = self._inMatch == true,
             round = self._round, samples = self._samples or 0, buffered = #self._buf,
             bytes = self._bytes or 0, faults = self._faults or 0, last_error = self._lastErr,
             file = self:_path() }
end

SC.EVENTS = { "ARENA_PREP_OPPONENT_SPECIALIZATIONS", "PLAYER_LEAVING_WORLD", "PLAYER_LOGOUT" }

function SC:Init()
    if self._inited then return end
    self._inited = true
    self._buf = {}
    local mk = (Host and type(Host.CreateEventFrame) == "function" and Host.CreateEventFrame)
        or CreateFrame
    if type(mk) == "function" then
        local okF, f = pcall(mk, "Frame")
        if okF and f then
            for i = 1, #SC.EVENTS do pcall(f.RegisterEvent, f, SC.EVENTS[i]) end
            pcall(f.SetScript, f, "OnEvent", function(_, event)
                local ok, err = pcall(SC._onEvent, SC, event)
                if not ok then SC:_fault("event " .. tostring(event), err) end
            end)
            self._frame = f
        end
    end
    local T = C_Timer
    if type(T) == "table" and type(T.NewTicker) == "function" then
        self._ticker = T.NewTicker(C.TICK, function() SC:_safeTick() end)
    end
end

-- Retail only: no other flavour has the arena this observes, so no ticker or event frame there.
if not (AA and AA.Flavour and AA.Flavour.IsRetail) or AA.Flavour:IsRetail() then
    pcall(SC.Init, SC)
end

return SC
