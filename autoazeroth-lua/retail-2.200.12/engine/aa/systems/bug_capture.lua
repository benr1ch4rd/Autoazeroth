-- aa/systems/bug_capture.lua -- AA.BugCapture: what a tester's bug report carries
-- off this machine, and the two site calls that use it.
--
--   AA.BugCapture.Build(env)            -> bundle table (never throws)
--   AA.BugCapture.TailLog(text, nowSec, windowSec, capBytes) -> string
--   AA.BugCapture.SessionLog(text, capBytes, headBytes) -> string | nil
--   AA.BugCapture.ReportLog(text, nowSec, capBytes) -> string
--   AA.BugCapture.Upload(cb)            cb(ok, code | reason, expiresAt)
--   AA.BugCapture.Mine(cb)              cb(ok, { counts, reports } | reason)
--   AA.BugCapture.Screenshot(cb)        cb(jpegBytes | nil)
--
-- THE BUNDLE (the site, the guardian bot and the GitHub issue all read these
-- exact keys):
--   character = { class, spec, race, level, faction, zone, subzone, x, y, z,
--                 instance, group }
--   bot       = { script, rotation, plugins, status, nav }
--   build     = { unlocker, client, flavour, loader, engine, aa, nav }  (unlocker =
--               nilname/daemonic, or unavailable; nav = the nav SERVER:
--               "build 2.6.30, hosted, maps 24", "offline, hosted", or unavailable)
--   profile   = one compact JSON string of the loaded settings profile (see
--               THE PROFILE below); absent when it cannot be read
--   client_errors = one string, the client's own errors this session (BugGrabber
--               if installed, plus blocked/forbidden/warning events): see CLIENT
--               ERRORS below. "none seen" or "unavailable" when there are none
-- Every value is a string or a number. A value that cannot be read is the
-- string "unavailable" -- never nil, never an error. A NIL IS A QUESTION: it is
-- reported as unavailable, never guessed into a "no".
--
-- Build takes an `env` of small read functions (one per field, plus `position`
-- answering x, y, z) so the offline test hands it fakes. DefaultEnv builds the
-- real one. Every WoW read is in pcall and goes through AA.Unwrap before it is
-- concatenated or compared: a secret value reaching ".." throws.
--
-- THE LOG: AA.Log:Flush(), then ONE pcall(ReadFile, AA.Log:LogPath()) at button
-- press (never on a timer, never a tail). A refused or empty read falls back to
-- the in-memory ring AA.Log.records. The file sink writes
--   "HH:MM:SS [AA] [System] message"
-- (aa/core/logging.lua Log:_toFile, colours stripped). SessionLog keeps the WHOLE
-- CURRENT SESSION (from the last "=== AutoAzeroth V2" line); over CAP_BYTES it
-- keeps the newest lines plus the first HEAD_BYTES, joined by one marker line, cut
-- on line boundaries. With no session-start line, TailLog keeps the last
-- WINDOW_SEC by the stamp, capped the same way (ReportLog picks).
--
-- REDACTION: every string in the bundle and the log goes through
-- AA.BugRedact.Scrub with the session token and email as named secrets, the log
-- both before and after the cut. The session_token FIELD of the request is the
-- credential and is not scrubbed. Without AA.BugRedact nothing is sent.
--
-- SCREENSHOT: UNPROVEN LIVE AND SHIPPED OFF (ENABLE_SCREENSHOT = false). The
-- Task 11b spike could not run (the client was not ticking), so nobody has seen
-- ReadFile return a JPEG intact on either flavour. The whole path is here and
-- tested offline with fakes; with the flag off Screenshot answers nil at once
-- and touches nothing. When on: Screenshot() under pcall, then FileExists ONLY
-- (never ListFiles: a directory listing crashed the client) on the names for
-- t-1, t and t+1 over at most SHOT_POLL_MAX deferred polls, ONE ReadFile of the
-- hit, FF D8 and SHOT_CAP_BYTES required, base64 in slices across frames. It
-- runs after the draft succeeded and can never change Upload's answer.
local Host, AA = ...
-- These natives are on AA.Native, not on the real _G (boot.lua). Resolved at call time,
-- so an absent one behaves as before: issecretvalue -> false, the others raise.
local function issecretvalue(...)
    local f = (AA and AA.Native and AA.Native.issecretvalue) or Host.issecretvalue
    if f then return f(...) end
    return false
end

local C = {}

C.URL_BASE = "https://autoazeroth.com/api/bugs"
C.URL_DRAFT = C.URL_BASE .. "/draft"
C.URL_SHOT = C.URL_BASE .. "/draft/screenshot"
C.URL_MINE = C.URL_BASE .. "/mine"

C.WINDOW_SEC = 600          -- the fallback window when the log has no session-start line
C.CAP_BYTES = 1500000       -- 1.5 MB of log: the whole session, newest kept
C.HEAD_BYTES = 20480        -- the session's first 20 KB (versions, loads, auth) kept when the tail cuts
C.MAX_BODY_BYTES = 2500000  -- the site's draft body cap (2.5 MB: bundle + profile + session log)
C.SESSION_MARK = "=== AutoAzeroth V2"
C.MAX_FIELD = 200           -- one bundle value
C.UNAVAILABLE = "unavailable"

C.ENABLE_SCREENSHOT = false -- see the header: unproven live
C.SHOT_CAP_BYTES = 1500000
C.SHOT_DIR = "Screenshots/"
C.SHOT_POLL_SEC = 0.1
C.SHOT_POLL_MAX = 20        -- about two seconds of FileExists probes
C.B64_SLICE = 30000         -- bytes encoded per frame

C.SCHEMA = {
    { "character", { "class", "spec", "race", "level", "faction", "zone", "subzone",
                     "x", "y", "z", "instance", "group" } },
    { "bot", { "script", "rotation", "plugins", "status", "nav" } },
    { "build", { "unlocker", "client", "flavour", "loader", "engine", "aa", "nav" } },
}
-- A schema key whose env reader has another name (env.nav is bot.nav, the steering line).
local ENV_KEY = { ["build.nav"] = "navserver" }

local UNAV = C.UNAVAILABLE
local byte, floor = string.byte, math.floor

-- === SMALL SAFE READS =====================================================

-- A value with secrets laundered; nil if it stays secret or the unwrap throws.
local function plain(v)
    if v == nil then return nil end
    local ok, out = pcall(function()
        local x = v
        if AA.Unwrap then x = AA.Unwrap(x) end
        local sec = issecretvalue
        if type(sec) == "function" and sec(x) then return nil end
        return x
    end)
    if ok then return out end
    return nil
end

local function str(v)
    v = plain(v)
    if type(v) == "string" and v ~= "" then return v end
    return nil
end

local function num(v)
    v = plain(v)
    if type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge then return v end
    return nil
end

local function bool(v)
    v = plain(v)
    if type(v) == "boolean" then return v end
    return nil
end

local function try(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, v = pcall(fn, ...)
    if ok then return v end
    return nil
end

-- A bundle value: a finite number or a non-empty string, else nil. NOT capped
-- here: a cut before the scrub can leave a fragment of a token or an email that
-- exact-match removal no longer recognises. Upload scrubs, then clips.
local function value(v)
    local n = num(v)
    if n then return n end
    local s = str(v)
    if s then return s end
    local b = bool(v)
    if b ~= nil then return b and "true" or "false" end
    return nil
end

local function read(fn)
    if type(fn) ~= "function" then return UNAV end
    local ok, v = pcall(fn)
    if not ok then return UNAV end
    local okV, out = pcall(value, v)
    if okV and out ~= nil then return out end
    return UNAV
end

-- Calls cb at most once, and a callback that throws cannot reach the caller.
local function once(cb)
    local fired = false
    return function(...)
        if fired then return end
        fired = true
        if type(cb) == "function" then pcall(cb, ...) end
    end
end

-- === THE BUNDLE ===========================================================

local function blank()
    local out = {}
    for _, sec in ipairs(C.SCHEMA) do
        local t = {}
        for _, k in ipairs(sec[2]) do t[k] = UNAV end
        out[sec[1]] = t
    end
    return out
end

local POS = { x = true, y = true, z = true }

local function tenth(v) return floor(v * 10 + 0.5) / 10 end

local function build(env)
    local out = blank()
    for _, sec in ipairs(C.SCHEMA) do
        local t = out[sec[1]]
        for _, k in ipairs(sec[2]) do
            if not POS[k] then t[k] = read(env[ENV_KEY[sec[1] .. "." .. k] or k]) end
        end
    end
    local fn = env.position
    if type(fn) == "function" then
        local ok, x, y, z = pcall(fn)
        if ok then
            local ch = out.character
            local okX, nx = pcall(num, x)
            local okY, ny = pcall(num, y)
            local okZ, nz = pcall(num, z)
            if okX and nx then ch.x = tenth(nx) end
            if okY and ny then ch.y = tenth(ny) end
            if okZ and nz then ch.z = tenth(nz) end
        end
    end
    return out
end

function C.Build(env)
    if type(env) ~= "table" then env = {} end
    local ok, out = pcall(build, env)
    if ok and type(out) == "table" then return out end
    return blank()
end

-- === THE REAL READS =======================================================
-- Each returns a plain value or nil; Build turns nil into "unavailable".

local function readRotation()
    local parts = {}
    local B = AA.EngineBridge
    local rot = B and try(B.GetRotation, B)
    if type(rot) == "table" then
        local label = str(rot.label)
        if not label then
            local bits = {}
            for _, k in ipairs({ "tier", "class", "spec", "bundle" }) do
                local v = str(rot[k])
                if v then bits[#bits + 1] = v end
            end
            if #bits > 0 then label = table.concat(bits, "/") end
        end
        parts[#parts + 1] = label or "loaded"
    else
        parts[#parts + 1] = "none"
    end
    local Cm = AA.Combat
    if Cm then
        local actors = try(Cm.GetRotation, Cm)
        if type(actors) == "table" then parts[#parts + 1] = "actors:" .. tostring(#actors) end
        local classic = num(try(Cm.ClassicActorCount, Cm))
        if classic and classic > 0 then parts[#parts + 1] = "classic:" .. tostring(classic) end
    end
    local P = AA.RotationPrefs
    local star = P and str(try(P.GetAutoload, P))
    if star then parts[#parts + 1] = "autoload:" .. star end
    return table.concat(parts, " ")
end

local function readPlugins()
    local SM = AA.ScriptManager
    local map = SM and SM._plugins
    if type(map) ~= "table" then return nil end
    local names = {}
    for slug, entry in pairs(map) do
        local n = (type(entry) == "table" and str(entry.name)) or str(slug)
        if n then names[#names + 1] = n end
    end
    if #names == 0 then return "none" end
    table.sort(names)
    return table.concat(names, ", ")
end

local function readNav()
    local parts = {}
    local St = AA.Steering
    local s = St and try(St.Status, St)
    if type(s) == "table" then
        local seg = "steer " .. (s.active and "active" or "idle")
        local wp, tot = num(s.waypoint), num(s.total)
        if wp and tot then seg = seg .. " wp " .. tostring(wp) .. "/" .. tostring(tot) end
        local blk = str(s.blocked)
        if blk then seg = seg .. " blocked:" .. blk end
        parts[#parts + 1] = seg
    end
    local SR = AA.StuckReport
    local r = SR and try(SR.Status, SR)
    if type(r) == "table" then
        local seg = "stucks " .. tostring(num(r.count) or "?") .. " streak " .. tostring(num(r.streak) or "?")
        local pend = str(r.pending)
        if pend then seg = seg .. " pending:" .. pend end
        parts[#parts + 1] = seg
    end
    if #parts == 0 then return nil end
    return table.concat(parts, "; ")
end

local function readGroup()
    local raid = bool(IsInRaid())
    local party = bool(IsInGroup())
    local n = num(try(GetNumGroupMembers))
    local count = n and tostring(n) or "?"
    if raid == true then return "raid:" .. count end
    if raid == nil then return nil end      -- in a group, but which kind is a question
    if party == true then return "party:" .. count end
    if party == false then return "solo" end
    return nil
end

local function readInstance()
    local _, kind = IsInInstance()
    kind = str(kind)
    if not kind then return nil end
    local AN = AA.ArenaNav
    if AN and try(AN.IsAvailable, AN) == true then kind = kind .. " (arena nav)" end
    return kind
end

local function readSpec()
    local CP = AA.CharPrefs
    local id = CP and try(CP.Identity, CP)
    if type(id) ~= "table" then return nil end
    local folder = str(id.specFolder)
    if not folder then return nil end       -- classic has no specs: unavailable
    local sid = num(id.specId)
    if sid then return folder .. " (" .. tostring(sid) .. ")" end
    return folder
end

local function readClient()
    local F = AA.Flavour
    if not (F and F.Build) then return nil end
    local v, b = F:Build()
    v = str(v)
    if not v then return nil end
    local bs = str(b) or (num(b) and tostring(num(b)))
    if bs then return v .. " (" .. bs .. ")" end
    return v
end

-- The nav SERVER the bot talks to, from the nav layer's own /health data:
-- "build <version>, hosted|local, maps <n>". Offline is a known answer
-- ("offline"); a layer that cannot be read, or never answered, is nil
-- (unavailable): never guessed into a "no".
local function readNavServer()
    local N = AA.Nav
    if type(N) ~= "table" then return nil end
    local online = N.IsOnline and try(N.IsOnline, N)
    local build = str(N._build) or (num(N._build) and tostring(num(N._build)))
    local kind
    local def = bool(N._hostIsDefault)
    if def == true then kind = "hosted" elseif def == false then kind = "local" end
    if online == false then
        return "offline" .. (kind and (", " .. kind) or "")
    end
    if not build then return nil end
    local parts = { "build " .. build }
    if kind then parts[#parts + 1] = kind end
    local maps = num(N._maps)
    if maps then parts[#parts + 1] = "maps " .. tostring(maps) end
    return table.concat(parts, ", ")
end

function C.DefaultEnv()
    local E = {}
    E.class = function() local _, tok = UnitClass("player"); return str(tok) end
    E.spec = readSpec
    E.race = function() local name, tok = UnitRace("player"); return str(tok) or str(name) end
    E.level = function() return num(UnitLevel("player")) end
    E.faction = function() return str((UnitFactionGroup("player"))) end
    E.zone = function() return str(GetZoneText()) end
    E.subzone = function() return str(GetSubZoneText()) end
    E.position = function()
        local ok, x, y, z = pcall(Host.ObjectPosition, "player")
        if not ok then return nil end
        return num(x), num(y), num(z)
    end
    E.instance = readInstance
    E.group = readGroup
    E.script = function()
        local SM = AA.ScriptManager
        if not (SM and SM.GetActive) then return nil end
        local e = SM:GetActive()
        if e == nil then return "none" end
        if type(e) == "table" then return str(e.name) or str(e.slug) end
        return nil
    end
    E.rotation = readRotation
    E.plugins = readPlugins
    E.status = function() local S = AA.State; return S and S.Label and str(S:Label()) end
    E.nav = readNav
    E.navserver = readNavServer
    E.client = readClient
    E.flavour = function()
        local F = AA.Flavour
        return (F and str(try(F.Get, F))) or str(AA.FLAVOUR)
    end
    -- Which UNLOCKER this client runs on (nilname/daemonic), so a report lands
    -- against the right side. AA.Unlocker:Get (aa/core/unlocker.lua) is the clean
    -- source: it validates and answers nil for an unknown client. AA.UNLOCKER
    -- (boot.lua) is the fallback but DEFAULTS TO THE STRING "unknown", so that is
    -- filtered to nil. NIL IS A QUESTION: an unrecognised client stays
    -- unavailable rather than being guessed onto a side.
    E.unlocker = function()
        local U = AA.Unlocker
        local u = U and U.Get and str(try(U.Get, U))
        if u then return u end
        u = str(AA.UNLOCKER)
        if u and u ~= "unknown" then return u end
        return nil
    end
    -- source_index.lua sets LOADER_VERSION only when the delivered engine
    -- differs from the loader, so with a ready delivery a nil means the loader
    -- IS AA.VERSION. Without a delivery (dev stub) it is a question.
    E.loader = function()
        local lv = AA.LOADER_VERSION
        if lv ~= nil then return lv end
        local ready = false
        pcall(function()
            local D = AA.Delivery
            ready = type(D) == "table" and D.state == "ready"
        end)
        if ready then return AA.VERSION end
        return nil
    end
    E.engine = function()
        local D = AA.Delivery
        if type(D) == "table" and D.state == "ready" then return D.version end
        return nil
    end
    E.aa = function() return AA.VERSION end
    return E
end

-- === THE LOG ==============================================================

-- Seconds since midnight from a leading "HH:MM:SS", or nil.
local function stampOf(line)
    local h, m, s = line:match("^(%d%d):(%d%d):(%d%d)")
    if not h then return nil end
    local nxt = line:sub(9, 9)
    if nxt ~= "" and nxt:find("%d") then return nil end
    h, m, s = tonumber(h), tonumber(m), tonumber(s)
    if h > 23 or m > 59 or s > 59 then return nil end
    return h * 3600 + m * 60 + s
end

-- The last capBytes of s, starting on a line. One line longer than the cap
-- keeps its own tail.
local function capTail(s, cap)
    if #s <= cap then return s end
    if cap <= 0 then return "" end
    local start = #s - cap + 1
    local t = s:sub(start)
    if s:sub(start - 1, start - 1) == "\n" then return t end
    local nl = t:find("\n", 1, true)
    if nl and nl < #t then return t:sub(nl + 1) end
    return t
end

local DAY = 86400
local SKEW = 60   -- a stamp this far "ahead" of now is now; a step back this far is a day

local function tail(text, nowSec, windowSec, capBytes)
    if type(text) ~= "string" or text == "" then return "" end
    if type(windowSec) ~= "number" or windowSec < 0 then windowSec = C.WINDOW_SEC end
    if type(capBytes) ~= "number" or capBytes < 0 then capBytes = C.CAP_BYTES end

    -- Records: a stamped line plus the unstamped lines after it. Unstamped
    -- lines before the first stamp (the session header) go with that stamp.
    local recs, lead = {}, {}
    for line in text:gmatch("[^\n]+") do
        line = line:gsub("\r$", "")
        if line ~= "" then
            local sec = stampOf(line)
            if sec then
                local r = { sec = sec, lines = {} }
                if #recs == 0 then
                    for i = 1, #lead do r.lines[#r.lines + 1] = lead[i] end
                end
                r.lines[#r.lines + 1] = line
                recs[#recs + 1] = r
            elseif #recs > 0 then
                local r = recs[#recs]
                r.lines[#r.lines + 1] = line
            else
                lead[#lead + 1] = line
            end
        end
    end
    if #recs == 0 then
        -- No stamp anywhere: not the format we know. Better the newest text
        -- than nothing at all.
        if #lead == 0 then return "" end
        return capTail(table.concat(lead, "\n") .. "\n", capBytes)
    end
    if type(nowSec) ~= "number" then nowSec = recs[#recs].sec end

    -- Newest to oldest. The file is in time order, so ages only grow going
    -- back; a stamp that suddenly reads younger is from a day earlier. That is
    -- what makes a window across midnight, and a session over a day, both right.
    local first, prev, extra = #recs + 1, nil, 0
    for i = #recs, 1, -1 do
        local age = (nowSec - recs[i].sec) % DAY
        if age > DAY - SKEW then age = 0 end
        age = age + extra
        if prev and age < prev - SKEW then
            extra = extra + DAY
            age = age + DAY
        end
        if age > windowSec then break end
        if not prev or age > prev then prev = age end
        first = i
    end
    if first > #recs then return "" end

    local out = {}
    for i = first, #recs do
        local ls = recs[i].lines
        for j = 1, #ls do out[#out + 1] = ls[j] end
    end
    return capTail(table.concat(out, "\n") .. "\n", capBytes)
end

-- THE WHOLE SESSION: everything from the last session-start line
-- ("=== AutoAzeroth V2 <version> -- session start HH:MM:SS ==="). Over capBytes
-- the newest lines are kept, plus the session's first headBytes (the startup
-- lines) when they fit, joined by one marker line. Cuts fall on line
-- boundaries. Returns nil when the text holds no session-start line (the
-- caller falls back to the time window).
local function sessionOf(text)
    local mark, start, pos = C.SESSION_MARK, nil, 1
    while true do
        local i = text:find(mark, pos, true)
        if not i then break end
        if i == 1 or text:sub(i - 1, i - 1) == "\n" then start = i end
        pos = i + 1
    end
    if not start then return nil end
    return text:sub(start)
end

local function sessionLog(text, capBytes, headBytes)
    if type(text) ~= "string" or text == "" then return nil end
    if type(capBytes) ~= "number" or capBytes < 0 then capBytes = C.CAP_BYTES end
    if type(headBytes) ~= "number" or headBytes < 0 then headBytes = C.HEAD_BYTES end
    local s = sessionOf((text:gsub("\r\n", "\n")))
    if not s then return nil end
    if s:sub(-1) ~= "\n" then s = s .. "\n" end
    if #s <= capBytes then return s end
    -- A marker sized for the biggest possible count, so the join never exceeds cap.
    local function marker(n) return "[... " .. tostring(n) .. " bytes of the middle omitted ...]\n" end
    local reserve = #marker(#s)
    local head = math.min(headBytes, math.floor(capBytes / 4))
    if capBytes - head - reserve < 1 then return capTail(s, capBytes) end
    local h = ""
    if head > 0 then
        local cut = s:sub(1, head)
        if s:sub(head + 1, head + 1) == "\n" then
            h = cut .. "\n"
        else
            local last, p = nil, 0
            while true do
                p = cut:find("\n", p + 1, true)
                if not p then break end
                last = p
            end
            if last then h = cut:sub(1, last) end
        end
    end
    local t = capTail(s, capBytes - #h - reserve)
    local omitted = #s - #h - #t
    if #h == 0 or omitted <= 0 then return capTail(s, capBytes) end
    return h .. marker(omitted) .. t
end

function C.SessionLog(text, capBytes, headBytes)
    local ok, out = pcall(sessionLog, text, capBytes, headBytes)
    if ok and (out == nil or type(out) == "string") then return out end
    return nil
end

-- The report's log: this session when the file says where it began, else the
-- last WINDOW_SEC seconds.
function C.ReportLog(text, nowSec, capBytes)
    return C.SessionLog(text, capBytes) or C.TailLog(text, nowSec, C.WINDOW_SEC, capBytes)
end

function C.TailLog(text, nowSec, windowSec, capBytes)
    local ok, out = pcall(tail, text, nowSec, windowSec, capBytes)
    if ok and type(out) == "string" then return out end
    return ""
end

-- The ring as file-format lines (plus the level, which the file does not carry).
local function ringText()
    local L = AA.Log
    local recs = L and L.records
    if type(recs) ~= "table" then return "" end
    local out = {}
    for i = 1, #recs do
        local r = recs[i]
        if type(r) == "table" then
            local ok, line = pcall(function()
                return tostring(r.t or "--:--:--") .. " [AA] [" .. tostring(r.system or "?") .. "] "
                    .. tostring(r.level or "") .. " " .. tostring(r.msg or "")
            end)
            if ok and type(line) == "string" then out[#out + 1] = line end
        end
    end
    if #out == 0 then return "" end
    return table.concat(out, "\n") .. "\n"
end

-- The whole log text and where it came from ("file" or "ring").
function C.ReadLog()
    local L = AA.Log
    if L and L.Flush then pcall(L.Flush, L) end
    local path = L and try(L.LogPath, L)
    if type(path) == "string" and path ~= "" and type(ReadFile) == "function" then
        -- ONE read, and keep the value from the call we checked (logging.lua).
        local ok, text = pcall(ReadFile, path)
        if ok and type(text) == "string" and text ~= "" then return text, "file" end
    end
    return ringText(), "ring"
end

-- Local seconds since midnight, the clock the file sink stamps with.
function C.NowSec()
    local ok, s = pcall(date, "%H:%M:%S")
    if not ok or type(s) ~= "string" then return nil end
    local h, m, x = s:match("^(%d%d):(%d%d):(%d%d)$")
    if not h then return nil end
    return tonumber(h) * 3600 + tonumber(m) * 60 + tonumber(x)
end

-- === THE WIRE =============================================================

local function encode(t)
    local J = Host.Utils and Host.Utils.JSON
    local out = J.encode(t)
    if type(out) ~= "string" then error("encode") end
    return out
end

C.TIMEOUT_SEC = 20

-- POST and hand onReply the decoded reply table, or nil for anything that is
-- not a 200 with a JSON object. onReply runs at most once.
--
-- A TRANSPORT THAT NEVER CALLS BACK IS AN ANSWER TOO: after TIMEOUT_SEC the
-- reply is nil, so the caller can say "not available yet" instead of waiting
-- forever (the same silent failure gear-codex/data.lua arms its timeout for).
-- `once` makes a late reply after the timeout, and the timeout after a reply,
-- both no-ops. No C_Timer: no timeout, and no error.
local function post(url, body, onReply)
    local reply = once(onReply)
    pcall(function()
        local T = C_Timer
        if type(T) == "table" and type(T.After) == "function" then
            T.After(C.TIMEOUT_SEC, function() reply(nil) end)
        end
    end)
    local ok = pcall(function()
        Host.HTTP:POST(url, body, function(status, data)
            local t
            if tonumber(status) == 200 then
                if type(data) == "table" then
                    t = data
                elseif type(data) == "string" then
                    local J = Host.Utils and Host.Utils.JSON
                    local okD, v = pcall(J.decode, data)
                    if okD and type(v) == "table" then t = v end
                end
            end
            reply(t)
        end)
    end)
    if not ok then reply(nil) end
end

local function sessionToken()
    local tok
    pcall(function() tok = AA.Auth:GetSessionToken() end)
    if type(tok) == "string" and tok ~= "" then return tok end
    return nil
end

local function secretsFor(token)
    local list = { token }
    pcall(function()
        local A = AA.Auth
        if type(A._sessionToken) == "string" then list[#list + 1] = A._sessionToken end
        if type(A._email) == "string" then list[#list + 1] = A._email end
    end)
    -- The nav server address is private too (owner 2026-11-11): scrubbed, never reported.
    pcall(function()
        local host, port = AA.Nav:Resolve()
        if type(host) == "string" and host ~= "" then list[#list + 1] = host end
        if type(host) == "string" and host ~= "" and port ~= nil then
            list[#list + 1] = host .. ":" .. tostring(port)
        end
    end)
    return list
end

-- The first n bytes of s, never ending inside a UTF-8 character: when the byte
-- after the cut is a continuation byte (10xxxxxx), back up to before its lead.
local function clipUtf8(s, n)
    if #s <= n then return s end
    local k = n
    local back = 0
    while k > 0 and back < 4 do
        local c = byte(s, k + 1)
        if not (c and c >= 0x80 and c <= 0xBF) then break end
        k = k - 1
        back = back + 1
    end
    if back >= 4 then k = n end      -- not UTF-8 at all: a plain byte cut
    return s:sub(1, k)
end
C.ClipUtf8 = clipUtf8

-- Scrub FIRST, then clip: a secret straddling the cap is removed whole.
local function scrubBundle(bundle, scrub, secrets)
    for _, sec in ipairs(C.SCHEMA) do
        local t = bundle[sec[1]]
        for _, k in ipairs(sec[2]) do
            if type(t[k]) == "string" then
                local s = clipUtf8(scrub(t[k], secrets), C.MAX_FIELD)
                t[k] = (s ~= "") and s or UNAV
            end
        end
    end
end


-- === THE PROFILE ==========================================================
-- The loaded AA settings profile (AA.Config._data, plus the settings of every
-- loaded rotation/script store) as ONE compact JSON string, bundle.profile, so
-- the people triaging a report can see combat.*, quest.* and the rotation
-- settings the tester ran with. All keys are sent, not only non-defaults: the
-- defaults live in code paths, not in the profile.
--
-- REDACTED: a key whose name holds key/token/secret/password/webhook/email/
-- recipient/licen[sc]e has its VALUE replaced by "[redacted]" (the key stays, so
-- "set" vs "empty" is visible); inventory.mail_recipient is the same rule. Every
-- remaining string is scrubbed by AA.BugRedact. rotation_prefs / script_prefs
-- keep ONLY the logged-in character's record, as "this_character"; any other
-- GUID-shaped key or value is dropped, and the character's Name-Realm is a named
-- secret. An unreadable value is left out, never turned into a false/0.
C.PROFILE_CAP = 100000      -- bytes of profile JSON
C.PROFILE_STR_MAX = 300     -- one string value
C.PROFILE_MAX_DEPTH = 12
C.PROFILE_MAX_NODES = 20000
C.REDACTED = "[redacted]"

local SENSITIVE = { "key", "token", "secret", "password", "passwd", "webhook",
                    "email", "recipient", "licence", "license" }
local function sensitiveKey(k)
    if type(k) ~= "string" then return false end
    local l = k:lower()
    for i = 1, #SENSITIVE do
        if l:find(SENSITIVE[i], 1, true) then return true end
    end
    return false
end
C.SensitiveKey = sensitiveKey

local function guidShaped(s)
    return type(s) == "string" and s:match("^Player%-%d+%-%x+$") ~= nil
end

local function isArray(t)
    local n = 0
    for k in pairs(t) do
        if type(k) ~= "number" or k < 1 or k % 1 ~= 0 then return false end
        n = n + 1
    end
    if n == 0 then return false end
    for i = 1, n do if t[i] == nil then return false end end
    return true
end

-- A cleaned copy of v (nil = leave out). `st` carries scrub, secrets, nodes.
local function cleanValue(v, depth, st)
    st.nodes = st.nodes + 1
    if st.nodes > C.PROFILE_MAX_NODES or depth > C.PROFILE_MAX_DEPTH then return nil end
    local t = type(v)
    if t == "boolean" then return v end
    if t == "number" then
        if v == v and v ~= math.huge and v ~= -math.huge then return v end
        return nil
    end
    if t == "string" then
        local s = clipUtf8(st.scrub((v:gsub("Player%-%d+%-%x+", "[guid]")), st.secrets), C.PROFILE_STR_MAX)
        return s
    end
    if t ~= "table" then return nil end
    local out, any = {}, false
    if isArray(v) then
        for i = 1, #v do
            local c = cleanValue(v[i], depth + 1, st)
            if c ~= nil then out[#out + 1] = c; any = true end
        end
        if not any then return {} end
        return out
    end
    for k, x in pairs(v) do
        local ks = (type(k) == "string" or type(k) == "number") and tostring(k) or nil
        if ks and not guidShaped(ks) then
            if sensitiveKey(ks) then
                if x ~= nil and x ~= "" and x ~= false then out[ks] = C.REDACTED end
            else
                local c = cleanValue(x, depth + 1, st)
                if c ~= nil then out[st.scrub(ks, st.secrets)] = c end
            end
        end
    end
    return out
end

-- rotation_prefs/script_prefs = { chars = { [guid] = {...} } }: only this
-- character's record, under a fixed name.
local function ownRecords(data, guid)
    for _, sec in ipairs({ "rotation_prefs", "script_prefs" }) do
        local s = data[sec]
        if type(s) == "table" then
            local rec = (type(guid) == "string" and type(s.chars) == "table") and s.chars[guid] or nil
            local keep = {}
            for k, x in pairs(s) do if k ~= "chars" then keep[k] = x end end
            if type(rec) == "table" then keep.this_character = rec end
            data[sec] = keep
        end
    end
end

-- Shallow copy so ownRecords never edits the live profile.
local function shallow(t)
    local o = {}
    for k, v in pairs(t) do o[k] = v end
    return o
end

-- The profile table to send, from env.profile() = { data =, stores =, guid =, name = }.
local function profileTable(src, scrub, secrets)
    if type(src) ~= "table" or type(src.data) ~= "table" then return nil end
    local data = shallow(src.data)
    ownRecords(data, src.guid)
    local list = secrets
    if type(src.name) == "string" and src.name ~= "" then
        list = {}
        for i = 1, #secrets do list[i] = secrets[i] end
        list[#list + 1] = src.name
    end
    local st = { scrub = scrub, secrets = list, nodes = 0 }
    local out = cleanValue(data, 0, st)
    if type(out) ~= "table" then return nil end
    if type(src.stores) == "table" then
        local stores = cleanValue(src.stores, 0, st)
        if type(stores) == "table" and next(stores) ~= nil then out.stores = stores end
    end
    return out
end

-- Compact JSON of the profile within PROFILE_CAP, or nil. Over the cap, whole
-- top-level sections are replaced by an omission note, largest first.
function C.ProfileJson(src, scrub, secrets)
    local okT, tbl = pcall(profileTable, src, scrub, secrets)
    if not okT or type(tbl) ~= "table" then return nil end
    local okE, s = pcall(encode, tbl)
    if not okE or type(s) ~= "string" then return nil end
    local guard = 0
    while #s > C.PROFILE_CAP and guard < 200 do
        guard = guard + 1
        local bigK, bigN = nil, 0
        for k, v in pairs(tbl) do
            if not (type(v) == "string" and v:sub(1, 9) == "[omitted:") then
                local okS, enc = pcall(encode, v)
                local n = okS and #enc or 0
                if n > bigN then bigK, bigN = k, n end
            end
        end
        if not bigK then return nil end
        tbl[bigK] = "[omitted: " .. tostring(bigN) .. " bytes]"
        okE, s = pcall(encode, tbl)
        if not okE or type(s) ~= "string" then return nil end
    end
    if #s > C.PROFILE_CAP then return nil end
    return s
end

local function realProfile()
    local Cfg = AA.Config
    if type(Cfg) ~= "table" or type(Cfg._data) ~= "table" then return nil end
    local src = { data = Cfg._data }
    local CP = AA.CharPrefs
    local id = CP and try(CP.Identity, CP)
    if type(id) == "table" then src.guid = str(id.key) end
    src.name = str(Cfg._bound)
    local stores = {}
    if type(Cfg._stores) == "table" then
        for _, s in pairs(Cfg._stores) do
            if type(s) == "table" and type(s._settings) == "table" and s._kind and s._slug then
                stores[tostring(s._kind) .. "/" .. tostring(s._slug)] = s._settings
            end
        end
    end
    src.stores = stores
    return src
end

-- A reply handler that throws still answers the caller: unavailable.
local function guarded(done, handler)
    return function(t)
        if not pcall(handler, t) then done(false, UNAV) end
    end
end

-- === SCREENSHOT (flagged off; see the header) =============================

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local B64C = {}
for i = 1, 64 do B64C[i - 1] = B64:sub(i, i) end

-- s[i..j] as base64; j - i + 1 is a multiple of 3 unless j is the end of s.
local function b64Slice(s, i, j)
    local out, n = {}, 0
    for p = i, j, 3 do
        local a, b, c = byte(s, p, p + 2)
        local v = a * 65536 + (b or 0) * 256 + (c or 0)
        out[n + 1] = B64C[floor(v / 262144)]
        out[n + 2] = B64C[floor(v / 4096) % 64]
        out[n + 3] = b and B64C[floor(v / 64) % 64] or "="
        out[n + 4] = c and B64C[v % 64] or "="
        n = n + 4
    end
    return table.concat(out)
end

local function sliceSize()
    local n = floor((tonumber(C.B64_SLICE) or 30000) / 3) * 3
    if n < 3 then n = 3 end
    return n
end

function C.Base64(s)
    if type(s) ~= "string" then return "" end
    local parts, step = {}, sliceSize()
    for i = 1, #s, step do parts[#parts + 1] = b64Slice(s, i, math.min(i + step - 1, #s)) end
    return table.concat(parts)
end

-- One slice per frame, so a 1.5 MB image never blocks the client.
function C.Base64Async(s, cb)
    local done = once(cb)
    local T = C_Timer
    if type(s) ~= "string" or not (type(T) == "table" and type(T.After) == "function") then
        done(nil)
        return
    end
    local step, i, parts = sliceSize(), 1, {}
    local tick
    tick = function()
        local ok = pcall(function()
            if i <= #s then
                local j = math.min(i + step - 1, #s)
                parts[#parts + 1] = b64Slice(s, i, j)
                i = j + 1
            end
            if i > #s then done(table.concat(parts)) else T.After(0, tick) end
        end)
        if not ok then done(nil) end
    end
    tick()
end

C._time = function() return time() end

local function shotExt()
    local fmt = str(try(GetCVar, "screenshotFormat"))
    if not fmt then return "jpg" end
    fmt = fmt:lower()
    if fmt == "jpeg" then return "jpg" end
    return fmt
end

local function readShot(path)
    local ok, bytes = pcall(ReadFile, path)
    if not ok or type(bytes) ~= "string" then return nil end
    if #bytes < 2 or #bytes > C.SHOT_CAP_BYTES then return nil end
    local a, b = byte(bytes, 1, 2)
    if a ~= 0xFF or b ~= 0xD8 then return nil end
    return bytes
end

local function shoot(done)
    -- The site takes JPEG only; another format would be read just to be refused.
    local ext = shotExt()
    if ext ~= "jpg" then return done(nil) end
    local T = C_Timer
    if not (type(T) == "table" and type(T.After) == "function") then return done(nil) end
    local t = try(C._time)
    if type(t) ~= "number" then return done(nil) end
    if not pcall(Screenshot) then return done(nil) end
    local names = {}
    for _, d in ipairs({ 0, 1, -1 }) do
        local okN, stamp = pcall(date, "%m%d%y_%H%M%S", t + d)
        if okN and type(stamp) == "string" then
            names[#names + 1] = C.SHOT_DIR .. "WoWScrnShot_" .. stamp .. "." .. ext
        end
    end
    if #names == 0 then return done(nil) end
    local tries = 0
    local poll
    poll = function()
        tries = tries + 1
        for i = 1, #names do
            local okF, hit = pcall(FileExists, names[i])
            if okF and hit then
                -- One more frame so the client has finished writing it.
                T.After(C.SHOT_POLL_SEC, function()
                    local okR, bytes = pcall(readShot, names[i])
                    done(okR and bytes or nil)
                end)
                return
            end
        end
        if tries >= C.SHOT_POLL_MAX then return done(nil) end
        T.After(C.SHOT_POLL_SEC, function()
            if not pcall(poll) then done(nil) end
        end)
    end
    T.After(C.SHOT_POLL_SEC, function()
        if not pcall(poll) then done(nil) end
    end)
end

function C.Screenshot(cb)
    local done = once(cb)
    if not C.ENABLE_SCREENSHOT then return done(nil) end
    if not pcall(shoot, done) then done(nil) end
end

-- Best effort, after the code is already shown. Nothing here reports back.
local function sendShot(token, code)
    C.Screenshot(function(bytes)
        if type(bytes) ~= "string" then return end
        C.Base64Async(bytes, function(b64)
            if type(b64) ~= "string" then return end
            local ok, body = pcall(encode, { session_token = token, code = code, image_b64 = b64 })
            if ok then post(C.URL_SHOT, body, function() end) end
        end)
    end)
end

-- === CLIENT ERRORS ========================================================
-- #110 (2026-11-27): a tester saw "Your AddOns are experiencing a large number of
-- errors" and the report carried nothing to go on. With error display off
-- (scriptErrors 0) the client keeps no error text, and our log never sees it.
-- bundle.client_errors is what CAN be had PASSIVELY, without touching the error
-- handler (seterrorhandler would put our code on every secure error path):
--   * BugGrabber's own record of this session, when the tester runs it. Read
--     only, the same read as Agent:DumpErrors: never cleared, never filtered.
--   * ADDON_ACTION_BLOCKED / ADDON_ACTION_FORBIDDEN / LUA_WARNING, heard on our
--     own event frame from the engine's load on. Each kind+text is kept once
--     with a count, and its first sighting is also written to the log.
-- One string, newest last. "unavailable" only when no source could be read at
-- all; "none seen" when the listener ran and BugGrabber (if present) was empty.
--
-- TAINT CULPRIT (2026-11-30). A refused protected call always reads
--   ADDON_ACTION_FORBIDDEN: *** ForceTaint_Strong *** | UNKNOWN()
-- so the text alone names nothing, and BugGrabber reports only the FIRST one per
-- session (it dedupes on that addon name). But the event fires SYNCHRONOUSLY,
-- inside the refused call: a debugstack() taken in our OnEvent still holds the
-- caller. MEASURED on Daemonic: a bare pcall(CastSpellByName, ...) from the
-- bridge gave a stack whose first Lua frame was the bridge chunk's exact line.
-- So for ADDON_ACTION_* the stack is kept (first STACK_LINES Lua frames, [C]
-- and this file skipped), and repeats are counted per CULPRIT line, not per text.
C.CLIENT_EVENTS = { "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN", "LUA_WARNING" }
C.CLIENT_RING_MAX = 30       -- distinct event lines kept
C.GRABBER_MAX = 15           -- newest BugGrabber entries copied
C.CLIENT_LINE_MAX = 600      -- one entry, stack included
C.CLIENT_ERRORS_CAP = 12000  -- the whole field
C.STACK_LINES = 6            -- Lua frames kept per taint event

-- The stack at the moment of a blocked/forbidden event, as a list of Lua frame
-- lines with the client's own [C] frames and this file dropped. nil when the
-- client has no debugstack (a question: the event is still recorded).
function C.CulpritStack(raw)
    if raw == nil then
        local ds = (Host and Host.debugstack) or debugstack
        if type(ds) ~= "function" then return nil end
        local ok, s = pcall(ds, 2, 40, 0)
        if not ok or type(s) ~= "string" then return nil end
        raw = s
    end
    local out = {}
    for line in tostring(raw):gmatch("[^\r\n]+") do
        if not line:find("^%s*%[C%]") and not line:find("bug_capture", 1, true) then
            out[#out + 1] = line
            if #out >= C.STACK_LINES then break end
        end
    end
    return #out > 0 and out or nil
end

local ring, ringIndex = {}, {}
C._ring = ring
local listening = false

local function argText(v)
    if AA.Unwrap then pcall(function() v = AA.Unwrap(v) end) end
    local okS, secret = pcall(issecretvalue, v)
    if not okS or secret then return nil end
    local t = type(v)
    if t == "string" then return v ~= "" and v or nil end
    if t == "number" or t == "boolean" then return tostring(v) end
    return nil
end

-- `stack` (optional) is a C.CulpritStack list; the listener passes it for
-- ADDON_ACTION_* events. NoteClientEvent(event, ...) keeps its old shape.
function C.NoteClientEventAt(stack, event, ...)
    local parts = {}
    for i = 1, select("#", ...) do
        local s = argText((select(i, ...)))
        if s then parts[#parts + 1] = s end
    end
    local text = tostring(event) .. (#parts > 0 and (": " .. table.concat(parts, " | ")) or "")
    local key = text
    if type(stack) == "table" and stack[1] then key = text .. " @ " .. stack[1] end
    local e = ringIndex[key]
    if e then e.count = e.count + 1; return end
    if #ring >= C.CLIENT_RING_MAX then
        local old = table.remove(ring, 1)
        ringIndex[old.key] = nil
    end
    local stamp = try(date, "%H:%M:%S") or "?"
    local st = type(stack) == "table" and stack[1] and table.concat(stack, " / ") or nil
    e = { text = text, key = key, count = 1, at = stamp, stack = st }
    ring[#ring + 1] = e
    ringIndex[key] = e
    -- "client error" so the guardian's error summary picks the line out of the log.
    if AA.Log and AA.Log.Warn then
        pcall(AA.Log.Warn, AA.Log, "BugCapture", "client error: %s%s", text, st and (" || at " .. st) or "")
    end
end

function C.NoteClientEvent(event, ...)
    return C.NoteClientEventAt(nil, event, ...)
end

local function listen()
    local mk = Host.CreateEventFrame
    if type(mk) ~= "function" then return end
    local f = mk("Frame")
    if not f then return end
    local any = false
    for _, ev in ipairs(C.CLIENT_EVENTS) do
        -- One at a time: an event this client does not know must not stop the rest.
        if pcall(f.RegisterEvent, f, ev) then any = true end
    end
    if not any then return end
    f:SetScript("OnEvent", function(_, event, ...)
        -- The stack is taken HERE, first thing: the event fires inside the
        -- refused call, so the culprit is still on it (see TAINT CULPRIT).
        local stack
        if event == "ADDON_ACTION_FORBIDDEN" or event == "ADDON_ACTION_BLOCKED" then
            local okS, st = pcall(C.CulpritStack)
            if okS then stack = st end
        end
        pcall(C.NoteClientEventAt, stack, event, ...)
    end)
    C._frame = f
    listening = true
end
pcall(listen)

local function oneLine(s)
    return (tostring(s):gsub("\r", ""):gsub("\n", " / "))
end

-- BugGrabber's errors for this session, newest last; nil when it is absent or
-- its DB has an unknown shape (a question, not "no errors").
local function grabberLines()
    local bg = BugGrabber
    local db = (type(bg) == "table" and type(bg.GetDB) == "function" and bg:GetDB()) or BugGrabberDB
    local errs = type(db) == "table" and (db.errors or db.session or db) or nil
    if type(errs) ~= "table" then return nil end
    local session = type(bg) == "table" and type(bg.GetSessionId) == "function" and bg:GetSessionId() or nil
    local picked = {}
    for i = #errs, 1, -1 do
        local e = errs[i]
        if type(e) == "table" and (session == nil or e.session == session) then
            local msg = type(e.message) == "string" and e.message or nil
            if msg then
                local line = ("[x%s] %s"):format(tostring(e.counter or 1), oneLine(msg))
                if type(e.stack) == "string" and e.stack ~= "" then
                    local st, n = {}, 0
                    for l in e.stack:gmatch("[^\n]+") do
                        n = n + 1
                        if n > 4 then break end
                        st[#st + 1] = l
                    end
                    line = line .. " || " .. table.concat(st, " / ")
                end
                table.insert(picked, 1, line)
                if #picked >= C.GRABBER_MAX then break end
            end
        end
    end
    return picked
end

function C.ClientErrors(scrub, secrets)
    local out = {}
    local okG, g = pcall(grabberLines)
    if not okG then g = nil end
    if g then
        for _, l in ipairs(g) do out[#out + 1] = "BugGrabber " .. l end
    end
    for _, e in ipairs(ring) do
        out[#out + 1] = ("%s %s%s%s"):format(e.at, e.text, e.count > 1 and (" (x" .. e.count .. ")") or "",
            e.stack and (" || at " .. e.stack) or "")
    end
    if #out == 0 then
        if not g and not listening then return UNAV end
        return "none seen" .. (g and "" or " (no BugGrabber; blocked/forbidden/warning events only)")
    end
    for i = 1, #out do
        local s = out[i]
        if type(scrub) == "function" then s = scrub(s, secrets) end
        out[i] = clipUtf8(s, C.CLIENT_LINE_MAX)
    end
    local s = table.concat(out, "\n")
    if #s > C.CLIENT_ERRORS_CAP then s = clipUtf8(s:sub(-C.CLIENT_ERRORS_CAP), C.CLIENT_ERRORS_CAP) end
    return s
end

-- === UPLOAD AND HISTORY ===================================================

local function upload(done)
    local token = sessionToken()
    if not token then return done(false, "not_logged_in") end
    local R = AA.BugRedact
    local scrub = R and R.Scrub
    if type(scrub) ~= "function" then return done(false, UNAV) end
    local secrets = secretsFor(token)

    local bundle = C.Build(C._env or C.DefaultEnv())
    scrubBundle(bundle, scrub, secrets)

    -- The profile: its own JSON string, already scrubbed value by value. A
    -- profile that cannot be read or built is simply absent -- a question, not
    -- a "no" -- and never fails the report.
    local okP, profile = pcall(function()
        local src = C._profile and C._profile() or realProfile()
        return C.ProfileJson(src, scrub, secrets)
    end)
    if okP and type(profile) == "string" and profile ~= "" then bundle.profile = profile end

    -- Client errors (see CLIENT ERRORS): scrubbed per line inside ClientErrors.
    local okE, ce = pcall(C.ClientErrors, scrub, secrets)
    bundle.client_errors = (okE and type(ce) == "string" and ce ~= "") and ce or UNAV

    local raw = scrub(C.ReadLog(), secrets)
    local now = C.NowSec()
    local cap = C.CAP_BYTES
    local body
    while true do
        -- Scrubbed again after the cut: a secret split by the cut is caught whole.
        local log = scrub(C.ReportLog(raw, now, cap), secrets)
        body = encode({ session_token = token, bundle = bundle, log = log })
        if #body <= C.MAX_BODY_BYTES then break end
        if log == "" then return done(false, "too_large") end
        -- Halve the cap so this always shrinks; the bundle and profile stay.
        cap = floor(cap / 2)
    end

    post(C.URL_DRAFT, body, guarded(done, function(t)
        if type(t) ~= "table" then return done(false, UNAV) end
        local exp = t.expiresAt
        if t.ok == true and type(t.code) == "string" and t.code ~= ""
            and (type(exp) == "string" or type(exp) == "number") then
            done(true, t.code, exp)
            if C.ENABLE_SCREENSHOT then pcall(sendShot, token, t.code) end
            return
        end
        if t.ok == false and type(t.reason) == "string" and t.reason ~= "" then
            return done(false, t.reason)
        end
        done(false, UNAV)
    end))
end

function C.Upload(cb)
    local done = once(cb)
    if not pcall(upload, done) then done(false, UNAV) end
end

local COUNTS = { "open", "resolved", "total" }

local function mine(done)
    local token = sessionToken()
    if not token then return done(false, "not_logged_in") end
    local body = encode({ session_token = token })
    post(C.URL_MINE, body, guarded(done, function(t)
        if type(t) ~= "table" then return done(false, UNAV) end
        if t.ok == false and type(t.reason) == "string" and t.reason ~= "" then
            return done(false, t.reason)
        end
        if t.ok ~= true or type(t.counts) ~= "table" or type(t.reports) ~= "table" then
            return done(false, UNAV)
        end
        local counts = {}
        for _, k in ipairs(COUNTS) do
            local n = tonumber(t.counts[k])
            if not n then return done(false, UNAV) end
            counts[k] = n
        end
        local reports = {}
        for i = 1, #t.reports do
            if type(t.reports[i]) == "table" then reports[#reports + 1] = t.reports[i] end
        end
        done(true, { counts = counts, reports = reports })
    end))
end

function C.Mine(cb)
    local done = once(cb)
    if not pcall(mine, done) then done(false, UNAV) end
end

AA.BugCapture = C
return C
