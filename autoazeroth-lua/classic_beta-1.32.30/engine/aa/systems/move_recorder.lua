-- aa/systems/move_recorder.lua -- a dev-only recorder of how the character MOVES.
--
-- Walk the character by hand (or let the bot walk it) while this runs and the
-- trail lands in <AA.ROOT>/logs/moverec-<label>.csv, one row per sample, ~10 Hz:
--
--     t,x,y,z,facing,speed,fwd,mark
--
-- tools/movement_trail.lua (Trail.*) reads that file offline: it is how the
-- Humanise ranges are fitted to a human recording and how the bot's own trail is
-- checked against them.
--
-- SAMPLE-ONLY. It reads three unlocker natives (ObjectPosition, ObjectRotation,
-- GetUnitSpeed) and presses nothing. `mark` is reserved and written empty:
-- Steering has no advance hook, and this file does not add one.
--
-- `fwd` is 1 when the character is moving (speed above MOVING_SPEED), else 0.
-- There is no native that says whether the forward key is down for a human
-- driver, and speed is what a trail reader wants anyway.
--
-- HOW it moves (v2, 2026-11-21), worked out from what is READ, never from a
-- hook on Blizzard's movement functions (owner: nothing that can taint):
--   move   fwd|back|left|right|fl|fr|bl|br|idle -- the step since the last
--          sample against the facing, in 45 deg sectors (_moveKind). Empty on
--          the first sample, which has no step.
--   air    1 while IsFalling("player") (jumps and drops), else 0
--   mouse  1 while IsMouselooking() or the right button is down, else 0
--   turn   signed facing rate in rad/s, + = counter-clockwise (left)
--
-- A value that cannot be read is written EMPTY, never as 0: a nil is a question,
-- not a position at the origin.
--
-- Dev console only: `/aa moverec start <label>`, `/aa moverec route <label>` (see
-- ROUTE PREVIEW below) and `/aa moverec stop`, refused
-- unless the engine's developer flag is set. No UI, no saved setting.
--
-- Files: one FIXED name per label, appended to in chunks (WriteFile's third
-- argument is "append"). The directory is never listed and the file never read
-- back; both crash or block the client.
local Host, AA = ...
AA = AA or (type(Host) == "table" and Host.AA) or {}

local MoveRecorder = {}

local LOG = "MoveRecorder"
local HEADER = "t,x,y,z,facing,speed,fwd,mark,move,air,mouse,turn\n"
local HZ = 10                 -- samples per second
local FLUSH_ROWS = 50         -- rows buffered before one append
local MOVING_SPEED = 0.5      -- yd/s above which fwd is 1
local MIN_STEP_YD = 0.05      -- a step shorter than this has no heading
local MAX_ROWS = 18000        -- about 30 min at 10 Hz; a forgotten recording stops itself
local MAX_FAILS = 3           -- failed appends before the recording gives up

-- A recording belongs to ONE module instance. A reload loads a new one, which
-- stops the old (see the bottom of the file).
local rec = nil               -- the live recording: { label, path, t0, buf, rows, ticker }
local pending = nil           -- a route request in flight (a token)
local shown = nil             -- the drawn route: { from, points }
local clearRoute              -- defined with the route preview below

local function log(level, fmt, ...)
    local args = { ... }
    pcall(function()
        if AA.Log and AA.Log[level] then AA.Log[level](AA.Log, LOG, fmt, unpack(args)) end
    end)
end

local function now()
    local ok, t = pcall(GetTime)
    if ok and type(t) == "number" then return t end
    return nil
end

local function num(v)
    if AA.UnwrapNum then
        local ok, n = pcall(AA.UnwrapNum, v)
        if ok and type(n) == "number" then return n end
    end
    return tonumber(v)
end

local function fmt(v, f)
    if type(v) ~= "number" or v ~= v or v == math.huge or v == -math.huge then return "" end
    return f:format(v)
end

-- One step, never a loop: a garbage facing (inf, 1e9) cannot stall the frame.
local function wrap(d)
    return (d + math.pi) % (2 * math.pi) - math.pi
end

local function finite(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

-- The step (dx, dy) against the facing, in 45 deg sectors. nil when the facing
-- or speed will not read; "idle" when standing or the step is too short to
-- have a heading.
local SECTORS = { "fwd", "fl", "left", "bl", "back", "br", "right", "fr" }
function MoveRecorder._moveKind(dx, dy, facing, speed)
    if not (finite(facing) and finite(speed) and finite(dx) and finite(dy)) then return nil end
    if speed <= MOVING_SPEED or (dx * dx + dy * dy) < MIN_STEP_YD * MIN_STEP_YD then return "idle" end
    local rel = wrap(math.atan2(dy, dx) - facing)
    local i = math.floor((rel + math.pi / 8) / (math.pi / 4)) % 8
    return SECTORS[i + 1]
end

-- Signed facing rate (rad/s), the short way round. nil when unreadable.
function MoveRecorder._turnRate(prevFacing, facing, dt)
    if not (finite(prevFacing) and finite(facing)) then return nil end
    if not finite(dt) or dt <= 0 then return nil end
    return wrap(facing - prevFacing) / dt
end

-- "1"/"0", or "" when the client will not answer.
local function readAir()
    local ok, v = pcall(function() return IsFalling("player") end)
    if not ok then return "" end
    return v and "1" or "0"
end

-- Mouse steering: mouselook, or the right button held. "" when neither reads.
local function readMouse()
    local answered, down = false, false
    local ok, v = pcall(function() return IsMouselooking() end)
    if ok then answered, down = true, v and true or false end
    if not down then
        ok, v = pcall(function() return IsMouseButtonDown("RightButton") end)
        if ok then answered, down = true, v and true or false end
    end
    if not answered then return "" end
    return down and "1" or "0"
end

-- Where the route preview plans to: the owner's map pin, else the Polestar
-- arrow. { mapId, x, y, z, source = "pin"|"polestar" }, or nil and why.
-- pz is our own height: the target's height is the ground layer nearest it
-- (GroundZNear), not the lowest -- in a city the lowest is the terrain buried
-- under the street.
local function nearZ(x, y, pz)
    local z
    if pz then pcall(function() z = AA.MapTravel.GroundZNear(x, y, pz) end) end
    return num(z)
end

function MoveRecorder._destination(pz)
    local pin
    pcall(function()
        if C_Map.HasUserWaypoint() then pin = C_Map.GetUserWaypoint() end
    end)
    if type(pin) == "table" and pin.uiMapID and type(pin.position) == "table" then
        local pos, nx, ny = pin.position, nil, nil
        if type(pos.GetXY) == "function" then
            pcall(function() nx, ny = pos:GetXY() end)
        else
            nx, ny = pos.x, pos.y
        end
        local MT = AA.MapTravel
        if not (MT and MT.Resolve) then return nil, "map travel is not loaded" end
        local dest, why = MT:Resolve(pin.uiMapID, num(nx), num(ny))
        if not dest then return nil, why end
        return { mapId = dest.mapId, x = dest.x, y = dest.y, z = nearZ(dest.x, dest.y, pz) or dest.z, source = "pin" }
    end

    local wp
    pcall(function() wp = AA.Polestar.Waypoint() end)
    if type(wp) ~= "table" then return nil, "no map pin and no Polestar arrow" end
    local mapId
    pcall(function() mapId = AA.Travel:PlayerMapID() end)
    if type(mapId) ~= "number" then return nil, "could not read our map" end
    if type(wp.mapId) == "number" and wp.mapId ~= mapId then
        return nil, ("the Polestar arrow is on map %d and you are on map %d"):format(wp.mapId, mapId)
    end
    local z = wp.z
    if type(z) ~= "number" then z = nearZ(wp.x, wp.y, pz) end
    if type(z) ~= "number" then
        pcall(function() z = AA.MapTravel.GroundZ(wp.x, wp.y) end)
    end
    if type(z) ~= "number" then return nil, "could not find the ground at the arrow" end
    return { mapId = mapId, x = wp.x, y = wp.y, z = z, source = "polestar" }
end

local function cleanLabel(label)
    label = tostring(label or ""):gsub("[^%w_%-]", "")
    if label == "" then label = "rec" end
    return label:sub(1, 40)
end

local function pathFor(label)
    return tostring(AA.ROOT or ".") .. "/logs/moverec-" .. label .. ".csv"
end

local function sidecarFor(label)
    return tostring(AA.ROOT or ".") .. "/logs/moverec-" .. label .. "-route.csv"
end

local function append(path, text, isAppend)
    if type(WriteFile) ~= "function" then return false end
    local ok, res = pcall(WriteFile, path, text, isAppend and true or false)
    return ok and res ~= false
end

local function flush()
    if not rec or #rec.buf == 0 then return end
    local text = table.concat(rec.buf)
    -- Emptied BEFORE the write: a failing append loses those rows, it never
    -- lets the buffer grow without limit.
    rec.buf = {}
    if not append(rec.path, text, true) then
        rec.failed = (rec.failed or 0) + 1
        if rec.failed == 1 then log("Warn", "could not append to %s", rec.path) end
        return false
    end
    return true
end

local function devEnabled()
    local dc = AA.DevConsole
    if type(dc) ~= "table" or type(dc.DevEnabled) ~= "function" then return false end
    local ok, v = pcall(dc.DevEnabled, dc)
    if ok and v then return true end
    -- The flag lives on the engine and is set only when the engine LOADS
    -- (engine_host.lua, LN.__dev), so straight after a /reload it is unset
    -- until the bot or a rotation starts -- a nil, not a "no" (owner hit this
    -- twice, 2026-11-21). Unset there: answer with the setting the engine will
    -- apply, engine.dev, which is on unless set false. A flag the loaded engine
    -- holds as false stays a refusal.
    local unset = false
    pcall(function() unset = type(AA.Engine) == "table" and AA.Engine.__dev == nil end)
    if not unset then return false end
    local cfgOk, cfg = pcall(function() return AA.Config:Get("engine.dev", nil) end)
    if not cfgOk then return false end
    return cfg ~= false
end

function MoveRecorder:_bufLen()
    return rec and #rec.buf or 0
end

-- One sample. Public (underscore) so the offline test can drive it.
function MoveRecorder:_sample()
    if not rec then return false end
    if not devEnabled() then
        log("Info", "developer flag is off; stopping the recording.")
        self:Stop()
        return false
    end
    local t = now()
    if not t then return false end

    local x, y, z
    pcall(function() x, y, z = ObjectPosition("player") end)
    x, y, z = num(x), num(y), num(z)
    if not (x and y) then return false end   -- not in the world: no row

    local facing
    -- Same call form as steering.lua playerFacing(): ObjectRotation, else
    -- ObjectFacing, each given the "player" token.
    pcall(function()
        local f = ObjectRotation or ObjectFacing
        facing = f("player")
    end)
    facing = num(facing)

    local speed
    pcall(function() speed = GetUnitSpeed("player") end)
    speed = num(speed)

    local fwd = ""
    if speed then fwd = (speed > MOVING_SPEED) and "1" or "0" end

    local move, turn = "", nil
    local p = rec.prev
    if p then
        move = MoveRecorder._moveKind(x - p.x, y - p.y, facing, speed) or ""
        turn = MoveRecorder._turnRate(p.facing, facing, t - p.t)
    end
    rec.prev = { x = x, y = y, facing = facing, t = t }

    rec.buf[#rec.buf + 1] = table.concat({
        fmt(t - rec.t0, "%.3f"), fmt(x, "%.3f"), fmt(y, "%.3f"), fmt(z, "%.3f"),
        fmt(facing, "%.4f"), fmt(speed, "%.2f"), fwd, "",
        move, readAir(), readMouse(), fmt(turn, "%.3f"),
    }, ",") .. "\n"
    rec.rows = rec.rows + 1
    if #rec.buf >= FLUSH_ROWS then flush() end
    if rec.rows >= MAX_ROWS then
        log("Warn", "reached %d rows; stopping the recording.", MAX_ROWS)
        self:Stop()
    elseif (rec.failed or 0) >= MAX_FAILS then
        log("Warn", "%d failed appends; stopping the recording.", MAX_FAILS)
        self:Stop()
    end
    return true
end

function MoveRecorder:IsRecording()
    return rec ~= nil
end

-- Returns the file path, or nil and a reason.
function MoveRecorder:Start(label)
    if not devEnabled() then return nil, "the developer flag is off" end
    if rec then return nil, "already recording to " .. rec.path end
    if pending then return nil, "a route is being planned" end
    local t0 = now()
    if not t0 then return nil, "no clock" end
    label = cleanLabel(label)
    local path = pathFor(label)
    if AA.EnsureDir then pcall(AA.EnsureDir, tostring(AA.ROOT or ".") .. "/logs") end
    -- Not an append: a new recording under a label replaces the old file.
    if not append(path, HEADER, false) then return nil, "could not write " .. path end
    -- A new recording under this label makes an older route file stale: emptied
    -- (an empty route file reads as "no route"). /aa moverec route writes the
    -- fresh one right after this.
    append(sidecarFor(label), "", false)
    rec = { label = label, path = path, t0 = t0, buf = {}, rows = 0 }
    if C_Timer and C_Timer.NewTicker then
        local ok, tk = pcall(C_Timer.NewTicker, 1 / HZ, function()
            -- A reloaded module replaced this one: this ticker is an orphan.
            if AA.MoveRecorder ~= MoveRecorder then MoveRecorder:Stop() return end
            MoveRecorder:_sample()
        end)
        if ok then rec.ticker = tk end
    end
    log("Info", "recording to %s", path)
    return path
end

-- === ROUTE PREVIEW: /aa moverec route <label> ===========================
--
-- The owner walks the bot's planned route by hand. The route comes from the
-- same AANav session Steering would be handed (Nav:DrainRoute), the character
-- is NOT moved, and the line stays drawn until Stop. Its points land once in
-- moverec-<label>-route.csv:
--     # map=<mapId> source=<pin|polestar> dest=<x>,<y>,<z>
--     i,x,y,z
-- The player's own position at the request starts the drawn line and is the
-- header's from= (not a route row); tools/movement_trail.lua puts it back first.
local ROUTE_HOOK = "moverec"
local ROUTE_LINE = { 0.2, 0.8, 1.0, 0.9 }
local ROUTE_END = { 1.0, 0.85, 0.2, 0.9 }

clearRoute = function()
    shown = nil
    pcall(function() AA.Navigation:RemoveDrawHook(ROUTE_HOOK) end)
end

local function drawRoute()
    local s = shown
    if not s then return end
    local D = AA.Navigation and AA.Navigation.Draw
    if not D then return end
    local prev = s.from
    for i = 1, #s.points do
        local p = s.points[i]
        D.line(prev, p, ROUTE_LINE, 3)
        prev = p
    end
    D.marker(s.points[#s.points], 1.5, ROUTE_END)
end

local function routeText(dest, from, points)
    local out = { ("# map=%s source=%s dest=%s,%s,%s from=%s,%s,%s\n"):format(tostring(dest.mapId), tostring(dest.source),
        fmt(dest.x, "%.3f"), fmt(dest.y, "%.3f"), fmt(dest.z, "%.3f"),
        fmt(from.x, "%.3f"), fmt(from.y, "%.3f"), fmt(from.z, "%.3f")), "i,x,y,z\n" }
    for i, p in ipairs(points) do
        out[#out + 1] = ("%d,%s,%s,%s\n"):format(i, fmt(p.x, "%.3f"), fmt(p.y, "%.3f"), fmt(p.z, "%.3f"))
    end
    return table.concat(out)
end

-- Async: done(path) once recording, or done(nil, why).
function MoveRecorder:StartRoute(label, done)
    done = type(done) == "function" and done or function() end
    if not devEnabled() then return done(nil, "the developer flag is off") end
    if rec then return done(nil, "already recording to " .. rec.path) end
    if pending then return done(nil, "a route is already being planned") end
    local px, py, pz
    pcall(function() px, py, pz = ObjectPosition("player") end)
    px, py, pz = num(px), num(py), num(pz)
    if not (px and py and pz) then return done(nil, "could not read our position") end
    local dest, why = MoveRecorder._destination(pz)
    if not dest then return done(nil, why) end
    local Nav = AA.Nav
    if not (Nav and Nav.DrainRoute) then return done(nil, "nav is not loaded") end
    label = cleanLabel(label)
    local token = {}
    pending = token
    local okC = pcall(Nav.DrainRoute, Nav, dest.mapId, { px, py, pz }, { dest.x, dest.y, dest.z }, function(points, why2, _, partial)
        -- Stopped, superseded or reloaded while the server answered: not ours.
        if pending ~= token or AA.MoveRecorder ~= MoveRecorder then return end
        pending = nil
        if type(points) ~= "table" or #points == 0 then
            return done(nil, "no route: " .. tostring(why2 or "no waypoints"))
        end
        -- A partial route is not the line the bot would walk to the target.
        if partial then return done(nil, "the planner only found part of the way there") end
        -- Recording FIRST, then its route file: a Start that fails leaves no
        -- route file behind, and one that cannot be written stops the recording.
        local path, why3 = MoveRecorder:Start(label)
        if not path then return done(nil, why3) end
        local side = sidecarFor(label)
        if not append(side, routeText(dest, { x = px, y = py, z = pz }, points), false) then
            MoveRecorder:Stop()
            return done(nil, "could not write " .. side)
        end
        shown = { from = { x = px, y = py, z = pz }, points = points }
        pcall(function() AA.Navigation:AddDrawHook(ROUTE_HOOK, drawRoute) end)
        log("Info", "route of %d points to %s (%s); walk it, then /aa moverec stop", #points,
            ("%.0f,%.0f"):format(dest.x, dest.y), dest.source)
        done(path)
    end)
    if not okC then
        pending = nil
        done(nil, "the route request threw")
    end
end

-- Returns the file path (nil when nothing was recording).
function MoveRecorder:Stop()
    pending = nil
    clearRoute()
    if not rec then return nil end
    flush()
    local r = rec
    rec = nil
    if r.ticker and r.ticker.Cancel then pcall(r.ticker.Cancel, r.ticker) end
    log("Info", "stopped: %d rows in %s", r.rows, r.path)
    return r.path
end

-- /aa moverec start <label> | stop
function MoveRecorder.Command(input)
    local cmd, sub, label = tostring(input or ""):match("^%s*(%S+)%s*(%S*)%s*(%S*)")
    if not cmd or cmd:lower() ~= "moverec" then return end
    sub = sub:lower()
    if sub == "start" then
        local path, why = MoveRecorder:Start(label)
        if not path then log("Warn", "moverec start refused: %s", tostring(why)) end
    elseif sub == "route" then
        MoveRecorder:StartRoute(label, function(path, why)
            if not path then log("Warn", "moverec route refused: %s", tostring(why)) end
        end)
    elseif sub == "stop" then
        if not MoveRecorder:Stop() then log("Info", "moverec: nothing was recording.") end
    else
        log("Info", "usage: /aa moverec start <label> | /aa moverec route <label> | /aa moverec stop")
    end
end

-- Reload: a recording still running in the module being replaced is stopped
-- (its file flushed, its ticker cancelled) before this one takes its place.
if AA.MoveRecorder and AA.MoveRecorder.Stop then
    pcall(AA.MoveRecorder.Stop, AA.MoveRecorder)
end

if AA.Commands and AA.Commands.Register then
    pcall(function() AA.Commands:Register(MoveRecorder.Command) end)
end

AA.MoveRecorder = MoveRecorder
return MoveRecorder
