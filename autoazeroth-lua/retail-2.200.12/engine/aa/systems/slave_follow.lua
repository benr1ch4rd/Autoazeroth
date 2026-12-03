-- aa/systems/slave_follow.lua
-- AA.SlaveFollow -- where a slave stands behind its master, and when it walks.
-- Spec: docs/superpowers/specs/2026-10-15-slave-design.md, section 2.
-- The master is READ from the game (the caller passes its position); no
-- message carries a position. Re-routes only when the master has moved, so
-- the nav server is not asked every tick. Version 1 does not follow onto taxis,
-- zeppelins or lifts: it waits and says so once.
local Host, AA = ...

local F = { name = "SlaveFollow" }
F.cfg = { MOVED_YD = 4, OFF_YD = 8, ARRIVE_YD = 2, RETRY_SECS = 3, BCAST_FRESH_SECS = 10,
          -- Running WITH a moving master (2026-11-30), see F:Tick.
          SAMPLE_SECS = 0.4,   -- min gap between two master position samples
          SAMPLE_STALE = 2,    -- a sample older than this is not a speed
          MOVING_YDS = 1.5,    -- master speed (yd/s) that counts as moving
          LEAD_SECS = 0.6,     -- aim where he will be this far ahead...
          LEAD_MAX_YD = 6,     -- ...but never more than this far ahead
          DRIFT_YD = 3,        -- re-route when the wanted spot moved this far from the leg's
          REASK_SECS = 0.5,    -- and not more often than this
          MOUNTED_YDS = 8.5 }  -- faster than a run (7): he is mounted / in a travel form

-- === THE MASTER'S BROADCAST POSITION (2026-11-05) ===========================
-- Owner: "master out of reach, not in sight, waiting here -- why? we know where
-- the master is... we should just path to the master". The game stops giving a
-- party member's position once he is out of sight, so the master now says where
-- he is (link code P, encoded like every other message) while slaves are linked,
-- and a slave that cannot see him walks to that spot until he is in sight again.
-- Pure: PackPos / UnpackPos / WithBroadcast take and give plain values.
function F.PackPos(x, y, z, mapId, taxi)
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return nil end
    return ("%.1f,%.1f,%.1f,%s,%d"):format(x, y, z, tostring(mapId or 0), taxi == true and 1 or 0)
end

function F.UnpackPos(arg)
    if type(arg) ~= "string" then return nil end
    local x, y, z, m, t = arg:match("^(%-?[%d%.]+),(%-?[%d%.]+),(%-?[%d%.]+),(%d+),([01])$")
    x, y, z, m = tonumber(x), tonumber(y), tonumber(z), tonumber(m)
    if not (x and y and z and m) then return nil end
    return { x = x, y = y, z = z, map = m, taxi = (t == "1") }
end

-- master: the table ReadMaster built. b: the last unpacked broadcast with `at`.
-- Returns the master unchanged unless he is NOT visible and a fresh broadcast on
-- our own map exists; then his position is the broadcast's. An unreadable
-- visibility, map or age is a question: the master is returned as it was.
function F.WithBroadcast(master, b, now, myMap)
    if type(master) ~= "table" or type(b) ~= "table" then return master end
    if master.visible ~= false then return master end
    if type(b.at) ~= "number" or type(now) ~= "number" or (now - b.at) > F.cfg.BCAST_FRESH_SECS then return master end
    if type(myMap) ~= "number" or b.map ~= myMap then return master end
    local m = {}
    for k, v in pairs(master) do m[k] = v end
    m.x, m.y, m.z = b.x, b.y, b.z
    m.facing = nil
    m.taxi = b.taxi
    m.visible = true
    m.fromBroadcast = true
    return m
end

-- Polar fan behind the master: slaves spread 2+ yd apart, all 3-6 yd away.
function F.Spot(mx, my, mz, facing, index)
    index = math.max(1, math.floor(index or 1))
    local row = math.floor((index - 1) / 2)
    local side = (index % 2 == 1) and 1 or -1
    local radius = math.min(6, 4.5 + 0.5 * row)
    local angle = side * (25 + 25 * row) * (math.pi / 180)
    local dir = (facing or 0) + math.pi + angle
    return { x = mx + radius * math.cos(dir), y = my + radius * math.sin(dir), z = mz }
end

function F._now() return (GetTime and GetTime()) or 0 end
function F._player()
    local ok, x, y, z = pcall(Host.ObjectPosition, "player")
    if ok and type(x) == "number" then return x, y, z end
end
-- noAvoid: the slave walks the master's line, it does not plan its own way round
-- the aggro rings he walked straight past (owner, 2026-11-30: slaves lagging).
-- mountUp: he is mounted, so summon ours before the leg however short it is.
function F._moveTo(x, y, z, mountUp)
    local N = AA.Navigation
    if not (N and N.MoveTo) then return false end
    return pcall(function()
        N:MoveTo(x, y, z, function() end, nil,
            { owner = "slave", noAvoid = true, mountUp = mountUp == true or nil })
    end)
end
function F._stop() pcall(function() if AA.Navigation and AA.Navigation.Stop then AA.Navigation:Stop() end end) end

local function dist(ax, ay, bx, by) return math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2) end

function F:Reset() self._asked, self._said, self._samp, self._vel = nil, nil, nil, nil end

-- The master's velocity from his own positions, sampled at least SAMPLE_SECS
-- apart: { x, y, speed } in yd/s, or nil when it cannot be told (first sample,
-- a gap long enough to be stale, a broadcast position -- those come every 2 s
-- and are not a speed). nil means "not known to be moving", never "standing".
function F:_velocity(master, now)
    if master.fromBroadcast or type(now) ~= "number" then
        self._samp, self._vel = nil, nil
        return nil
    end
    local s = self._samp
    if not s then
        self._samp = { x = master.x, y = master.y, t = now }
        return nil
    end
    local dt = now - s.t
    if dt < F.cfg.SAMPLE_SECS then return self._vel end
    self._samp = { x = master.x, y = master.y, t = now }
    if dt > F.cfg.SAMPLE_STALE then self._vel = nil return nil end
    local vx, vy = (master.x - s.x) / dt, (master.y - s.y) / dt
    self._vel = { x = vx, y = vy, speed = math.sqrt(vx * vx + vy * vy) }
    return self._vel
end

function F._selfMounted()
    local ok, m = pcall(function() return AA.IsMounted and AA.IsMounted() end)
    return ok and m == true
end

-- master = { x, y, z, facing, visible, taxi, index }
--
-- RUN WITH HIM, NOT TO WHERE HE WAS (owner, 2026-11-30: "the slaves seem to be
-- heavily delayed from the master ... they should run WITH the master"). The
-- old walk aimed at a spot behind his CURRENT position and asked again only
-- after he had moved MOVED_YD: every ~0.5 s a fresh leg to a spot already
-- behind him, and arriving at it (ARRIVE_YD) stopped the slave until the next.
-- Stop-and-go, every few yards. Now, while he is moving:
--   * the spot is taken behind where he will be LEAD_SECS from now, facing his
--     direction of travel (not his facing, which can point anywhere);
--   * reaching it is not "here" -- the slave keeps going;
--   * a new leg is asked when the wanted spot has drifted DRIFT_YD from the
--     current leg's end (at most every REASK_SECS), so the old leg is still
--     running when the new one lands and the feet never stop.
-- A standing master is followed exactly as before.
function F:Tick(master)
    if type(master) ~= "table" then return nil end
    if master.visible == false or master.taxi == true then
        if not self._said then
            self._said = true
            AA.Log:Warn("Slave", "Master out of reach (%s), waiting here.",
                master.taxi and "on a taxi, zeppelin or lift" or "not in sight")
        end
        if self._asked then F._stop(); self._asked = nil end
        return "wait"
    end
    if master.visible ~= true or type(master.x) ~= "number" then return nil end
    self._said = nil
    local px, py = F._player()
    if not px then return nil end
    local now = F._now()
    local v = self:_velocity(master, now)
    local moving = v ~= nil and v.speed >= F.cfg.MOVING_YDS
    local tx, ty, facing = master.x, master.y, master.facing
    if moving then
        local lead = math.min(v.speed * F.cfg.LEAD_SECS, F.cfg.LEAD_MAX_YD)
        tx = master.x + v.x / v.speed * lead
        ty = master.y + v.y / v.speed * lead
        facing = math.atan2(v.y, v.x)
    end
    local spot = F.Spot(tx, ty, master.z, facing, master.index)
    local off = dist(px, py, spot.x, spot.y)
    if not moving and off <= F.cfg.ARRIVE_YD then self._asked = nil; return "here" end
    local a = self._asked
    local ask
    if not a then
        ask = true
    elseif moving then
        ask = now - a.time >= F.cfg.REASK_SECS and dist(a.sx, a.sy, spot.x, spot.y) > F.cfg.DRIFT_YD
    else
        ask = dist(a.mx, a.my, master.x, master.y) > F.cfg.MOVED_YD
            or (off > F.cfg.OFF_YD and now - a.time >= F.cfg.RETRY_SECS)
    end
    if ask then
        local mountUp = moving and v.speed >= F.cfg.MOUNTED_YDS and not F._selfMounted()
        if F._moveTo(spot.x, spot.y, spot.z, mountUp) then
            self._asked = { mx = master.x, my = master.y, sx = spot.x, sy = spot.y, time = now }
        end
    end
    return "walk"
end

function F:Init() end
AA.SlaveFollow = F
return F
