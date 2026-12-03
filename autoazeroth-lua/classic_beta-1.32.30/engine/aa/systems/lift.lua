-- aa/systems/lift.lua
-- AA.Lift -- Undercity's lifts ("Undervator") and their doors.
--
-- Owner, 2026-10-14: "need to add support for the undercity elevator and
-- doors", "if you look at game objects you can see lowerLdoor move up to open
-- and down to close", "you can also see Undervator (the elevator itself)",
-- "upperLdoor ... z55 is closed, z60 open".
--
-- === WHAT WAS MEASURED (owner's client, classic_beta, 2026-10-14) =========
--
-- The owner rode lift A up while the agent bridge sampled every object named
-- *door / *vator once a second:
--
--   * three lifts, each an "Undervator" game object with a "lowerLdoor" and an
--     "upperLdoor" beside it (table below). Undercity has no other way between
--     the city and the Ruins of Lordaeron above, and the navmesh has none:
--     the lifts are server-spawned objects;
--   * a lift stands at z -40.78 (the city) or 55.72 (the Ruins), travels in
--     about 3-4 s and WAITS about 4-5 s at each end -- a 16 s round trip;
--   * a door is down (closed) at its level -- lower -40.48, upper 55.40 -- and
--     slides up to open (-32.35, 60.05) only while its lift waits there;
--   * the owner waited at (1531.08, 240.93, -41.39), walked onto the lift to
--     (1543.70, 240.40) in about 2 s, rode it 0.46 yd below its origin, and
--     walked out at the top to (1556.80, 240.76, 55.24). Those spots sit on the
--     line from the lift through its door, 1.27x (below) and 1.39x (above) the
--     door's distance out -- which is how the other two lifts' spots are made.
--
-- === THE EPISODE =========================================================
--
--   approach  walk (the engine's own navmesh walk) to the waiting spot outside
--             this level's door of the nearest lift
--   wait      until that lift stands at this level, still, with this level's
--             door OPEN
--   board     walk straight onto it -- the door is open ~4 s; if it closes or
--             the lift leaves first, back to wait (the next one is 16 s away)
--   ride      stand still until it stands at the other level with that door open
--   exit      walk straight out to the spot past the other door
--
-- FAILS WITH A SENTENCE, never into a wander: QuestEngine._walk returns the
-- walk as refused and the engine's own ladder takes it from there.
--
-- === MORE THAN ONE PLACE: SITES (2026-10-20) ============================
--
-- Live, 06-12 Mulgore: bags full at the foot of Thunder Bluff, and every
-- merchant in reach stood on the mesas, which only the lifts reach. AANav
-- confirms a true disconnect, not a search that gave up early: a route from
-- the plain (-1675,145) to Kuruk on the mesa comes back PARTIAL (out_of_nodes)
-- ending at the cliff foot, while a route across the mesa is whole. The lifts
-- are server-spawned transports, so no navmesh joins the two.
--
-- So a lift is now one kind of thing at a SITE: Undercity (above, measured)
-- and Thunder Bluff. A site says which ground is its low side and which its
-- high side (L.Side) and holds lifts. A lift either carries its numbers in
-- this file (Undercity's, with doors) or was LEARNED on this install.
--
-- === LEARNED, NEVER GUESSED ===============================================
--
-- Thunder Bluff's lift positions are not in Forever's client tables (server
-- spawns, like Undercity's), and TrinityCore's are not Forever's -- so they
-- are measured. While the character is inside a learning site, L:Learn
-- samples the game objects once a second:
--   * an object that stays put on the flat but moves 20 yd or more up and
--     down is a lift: its id, name, x/y and the heights it rests at;
--   * when the character RIDES one (walked on by hand, as the owner rode
--     Undercity's), where it stood just before stepping on and just after
--     stepping off are that lift's boarding spots, and how far below the
--     lift's origin it rode is the floor.
-- A learned lift is used only once BOTH spots are known. Learned lifts
-- persist in the character's config (lift.learned) and are logged at Info,
-- so they can be read back into this file.
local Host, AA = ...

local L = { name = "Lift" }
local LOG = "Lift"

L.LEVELS = { bottom = -40.78, top = 55.72 }
L.FLOOR = { bottom = -41.3, top = 55.24 }    -- where a character stands at each
L.OUT = { bottom = 1.27, top = 1.39 }       -- spot = lift + (door - lift) * OUT
L.cfg = {
    LEVEL_YD   = 1.0,    -- the lift within this of a level: at it
    STILL_YD   = 0.2,
    STILL_SECS = 0.5,
    OPEN_YD    = 3.0,    -- a door this far above its lift's level: open
    WAIT_YD    = 2.0,
    ON_YD      = 2.5,    -- on the lift: this near its centre, at its height
    EXIT_YD    = 1.5,
    WAIT_MAX   = 60,     -- nearly four round trips
    BOARD_MAX  = 6,
    RIDE_MAX   = 20,
    EXIT_MAX   = 10,
    -- Undercity: the city is everything near its centre below this height.
    CITY_X = 1580, CITY_Y = 240, CITY_R = 450, CITY_Z = 10,
}

L.LIFTS = {
    { lift = 644421, x = 1544.24, y = 240.77, lower = { 1533.88, 240.82 }, upper = { 1553.30, 240.65 } },
    { lift = 644415, x = 1596.15, y = 291.80, lower = { 1596.21, 302.40 }, upper = { 1596.04, 282.74 } },
    { lift = 644418, x = 1595.26, y = 188.64, lower = { 1595.21, 178.69 }, upper = { 1595.38, 197.70 } },
}
-- Undercity's lifts belong to its site (L.SITES below).
for _, l in ipairs(L.LIFTS) do l.site = "undercity" end

-- === THUNDER BLUFF, MEASURED (owner's client, Forever, 2026-11-30) =========
--
-- All four "Mesa Elevator" transports, two pairs, sampled at 4 Hz and each
-- ridden up by a click-to-move script:
--   * a 30 s round trip: ~10 s of travel, ~4.8 s stopped at each end; the
--     two lifts of a pair run 5 s apart (47296 with 4171, 47297 with 4170);
--   * no doors; the character rides 0.04 yd above the lift's origin, and a
--     click to the centre straight after the stop is aboard in ~1.3 s;
--   * bottom spots are where the rides waited; TOP spots are where the OWNER
--     stood and said "get off here".
-- Hazards seen: a straight walk between the two WEST top spots crosses open
-- air (fell into the pit under 4170, z ~59); a straight walk between the
-- EAST top spots is blocked. Only walk straight between a lift and its OWN
-- spots; anything else goes by the navmesh.
local function tbLift(id, x, y, lo, hi, bottom, top)
    return { lift = id, site = "thunderbluff", x = x, y = y,
             levels = { bottom = lo, top = hi },
             floor = { bottom = lo + 0.04, top = hi + 0.04 },
             spots = { bottom = bottom, top = top } }
end
L.LIFTS[#L.LIFTS + 1] = tbLift(47296, -1028.04, -28.36, 69.02, 140.50,
    { -1020.28, -22.31, 69.25 }, { -1033.30, -25.51, 140.70 })
L.LIFTS[#L.LIFTS + 1] = tbLift(47297, -1037.27, -49.24, 69.27, 140.49,
    { -1035.21, -56.93, 69.25 }, { -1043.57, -46.28, 140.70 })
L.LIFTS[#L.LIFTS + 1] = tbLift(4170, -1286.24, 189.72, 68.84, 130.08,
    { -1280.60, 195.70, 68.55 }, { -1285.06, 183.24, 129.99 })
L.LIFTS[#L.LIFTS + 1] = tbLift(4171, -1308.38, 185.29, 68.59, 130.08,
    { -1314.97, 181.52, 68.55 }, { -1307.96, 179.41, 129.99 })

-- low/high: what Side answers for each side. reach: a high-side target wants
-- the lift from anywhere this much further out (the approach walks to the
-- lift's foot by the navmesh). learn: L:Learn watches the site.
L.SITES = {
    undercity = { x = 1580, y = 240, r = 450, z = 10, low = "city", high = "surface",
                  reach = 1000, outside = "surface" },
    -- Thunder Bluff's mesas stand 90-150 yd up; the plain at their foot is
    -- below 20 (AANav's classic_beta mesh, 2026-10-20: the cliff foot at
    -- (-1636,143,-12), the mesa at (-1299,109,97) and (-1293,110,147)).
    thunderbluff = { x = -1250, y = 120, r = 520, z = 75, low = "plain", high = "mesa",
                     reach = 1500, outside = "plain", learn = true },
}
L.LEARN = {
    RANGE_YD  = 160,   -- objects this near the character are watched
    MOVE_Z    = 20,    -- a z range this big is a lift
    STILL_XY  = 2.0,   -- ...while its x/y stays within this
    BOARD_YD  = 3.0,   -- riding: this near its centre, on the flat
    RIDE_DZ   = 3.0,   --   and within this of its height
    SPOT_MAX  = 25,    -- a spot further than this from the lift is not one
    TICK_SECS = 1.0,
}
L.learned = {}         -- [id] = lift record; see L:_adopt

-- The door object ids, for the live reads.
L.DOORS = {
    [644421] = { lower = 644423, upper = 644422 },
    [644415] = { lower = 644417, upper = 644416 },
    [644418] = { lower = 644420, upper = 644419 },
}

-- THE SAME OBJECTS UNDER OTHER ENTRY IDS (measured 2026-11-30, Forever): the
-- three Undervators and their doors now answer with the original classic
-- entries 20649-20657, at exactly the positions measured under the 644xxx ids
-- on 2026-10-14. Nothing matched, so the bot never saw a lift in Undercity.
-- Every read accepts either id.
L.ALT_IDS = {
    [644421] = 20655, [644423] = 20657, [644422] = 20656,   -- lift A (west)
    [644415] = 20649, [644417] = 20651, [644416] = 20650,   -- north
    [644418] = 20652, [644420] = 20654, [644419] = 20653,   -- south
}

-- === NATIVES (swapped by tools/test_lift.lua) ==============================
local function num(v)
    if AA.UnwrapNum then return AA.UnwrapNum(v) end
    return tonumber(v)
end
function L._now() local f = GetTime return f and f() or 0 end
function L._player()
    local ok, x, y, z = pcall(AA.Host.ObjectPosition, "player")
    if ok and type(x) == "number" then return x, y, z end
end
-- The object manager's game objects. "objects" FIRST: on classic_beta
-- OM:List("gameobjects") answered 0 rows on a tick "objects" answered 70
-- (CBAPI-30.8 -- List does not convert the bucket name).
function L._objectList()
    local OM = AA.ObjectManager
    if not (OM and OM.List) then return nil end
    for _, bucket in ipairs({ "objects", "gameobjects" }) do
        local ok, list = pcall(OM.List, OM, bucket)
        if ok and type(list) == "table" and next(list) ~= nil then return list end
    end
end
-- z of the game object with this id, or nil when it is not in range.
function L._objZ(id)
    local list = L._objectList()
    if not list then return nil end
    local alt = L.ALT_IDS[id]
    for _, ob in pairs(list) do
        local okI, oid = pcall(function() return ob.id end)
        oid = okI and num(oid)
        if oid and (oid == id or oid == alt) then
            local okP, _, _, z = pcall(function() return ob.position() end)
            if okP and type(z) == "number" then return z end
        end
    end
end
-- Steering only: never click-to-move (owner, 2026-12-01).
function L._walkStraight(x, y, z)
    local S = AA.Steering
    if not (S and S.Follow) then return false end
    return pcall(function() S:Follow({ { x = x, y = y, z = z } }, function() end, { owner = "lift" }) end)
end
function L._stop()
    pcall(function() if AA.Navigation and AA.Navigation.Stop then AA.Navigation:Stop() end end)
    pcall(function() if AA.Steering and AA.Steering.Stop then AA.Steering:Stop() end end)
end

-- === PURE ==================================================================

-- The site a spot is inside (its reach added when `wide`), and its key.
function L.SiteAt(x, y, wide)
    if not (type(x) == "number" and type(y) == "number") then return nil end
    for key, s in pairs(L.SITES) do
        local r = s.r + (wide and (s.reach or 0) or 0)
        if (x - s.x) ^ 2 + (y - s.y) ^ 2 <= r * r then return s, key end
    end
end

-- The side of its site a spot is on ("city"/"surface" for Undercity,
-- "plain"/"mesa" for Thunder Bluff), and the site's key; nil outside them all.
function L.Side(x, y, z)
    if not (type(x) == "number" and type(y) == "number" and type(z) == "number") then return nil end
    local s, key = L.SiteAt(x, y)
    if not s then return nil end
    return (z < s.z) and s.low or s.high, key
end

-- Does the site hold a lift the bot can ride? Undercity's always; a learning
-- site only once a lift there is learned with both spots.
function L.Ready(key)
    for _, l in ipairs(L.LIFTS) do if l.site == key then return true end end
    for _, l in pairs(L.learned) do if l.site == key and l.spots then return true end end
    return false
end

-- Does a walk from (px,py,pz) to (x,y,z) need a lift? "down", "up" or nil.
-- From far outside Undercity: only once we are on the surface above it. Round
-- a site that REACHES (Thunder Bluff), a high-side target is "up" from the
-- plain around it too.
-- Outside a site but within its reach a spot is on its OUTSIDE level:
-- Mulgore's plain round Thunder Bluff, Tirisfal's surface round Undercity
-- (2026-11-30: from the zeppelin tower, 490 yd out, a Trade Quarter target
-- wanted no lift and the walk ended at the Ruins; 2026-12-01 the reverse,
-- Trade Quarter to the tower, wanted none either).
local function levelAt(x, y, z)
    local side, key = L.Side(x, y, z)
    if side then return side, key end
    local s, k = L.SiteAt(x, y, true)
    if s and s.reach then return s.outside or s.low, k end
end
function L.Wanted(px, py, pz, x, y, z)
    if not (type(z) == "number" and type(pz) == "number") then return nil end
    local b, key = levelAt(x, y, z)
    if not b then return nil end
    local s = L.SITES[key]
    local a, keyA = levelAt(px, py, pz)
    if not a or keyA ~= key or a == b then return nil end
    if not L.Ready(key) then return nil end
    return (a == s.high) and "down" or "up"
end

-- The spot outside a lift's door at a level ("bottom" / "top").
function L.Spot(lift, level)
    if lift.spots then
        local p = lift.spots[level]
        return { x = p[1], y = p[2], z = p[3] }
    end
    local door = (level == "bottom") and lift.lower or lift.upper
    local k = L.OUT[level]
    return { x = lift.x + (door[1] - lift.x) * k, y = lift.y + (door[2] - lift.y) * k, z = L.FLOOR[level] }
end

-- The nearest rideable lift, of the site `key` when one is given.
function L.Nearest(px, py, key)
    local best, bd
    local function try(l)
        if key and l.site ~= key then return end
        local d = (l.x - px) ^ 2 + (l.y - py) ^ 2
        if not bd or d < bd then best, bd = l, d end
    end
    local fixed = {}
    for _, l in ipairs(L.LIFTS) do fixed[l.lift] = true try(l) end
    -- A lift measured into this file beats one learned on this install.
    for _, l in pairs(L.learned) do if l.spots and not fixed[l.lift] then try(l) end end
    return best
end

-- A lift's own heights, or Undercity's.
local function levelOf(lift, level) return (lift.levels or L.LEVELS)[level] end
local function floorOf(lift, level) return (lift.floor or L.FLOOR)[level] end

-- === THE EPISODE ===========================================================

function L:Active() return self._e ~= nil end
-- Boarding, riding or stepping off: the episode must run to the end whatever
-- Wanted now says. Mid-ride the character's height crosses the site's split
-- (Thunder Bluff's z 75 sits halfway up the shaft), so Wanted goes nil and
-- the caller would end the ride and start a navmesh walk off a moving lift.
-- Answers the direction to keep ticking, or nil.
function L:Committed()
    local e = self._e
    if e and (e.phase == "board" or e.phase == "ride" or e.phase == "exit") then return e.dir end
end
function L:End() self._e = nil end

local function d2(ax, ay, bx, by) return math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2) end

-- Is `lift` standing at `level` with that level's door open? Tracks stillness on e.
local function ready(e, lift, level, now)
    local z = L._objZ(lift.lift)
    local want = levelOf(lift, level)
    if not z or math.abs(z - want) > L.cfg.LEVEL_YD then e.stillAt, e.lastZ = nil, nil return false end
    if e.lastZ and math.abs(z - e.lastZ) <= L.cfg.STILL_YD then e.stillAt = e.stillAt or now
    else e.stillAt = nil end
    e.lastZ = z
    -- A lift with no doors (Thunder Bluff's) is open whenever it stands there.
    local doors = L.DOORS[lift.lift]
    local open = true
    if doors then
        local dz = L._objZ(doors[level == "bottom" and "lower" or "upper"])
        open = dz and (dz - want) >= L.cfg.OPEN_YD
    end
    return e.stillAt ~= nil and (now - e.stillAt) >= L.cfg.STILL_SECS and open == true
end

local function fail(self, why)
    self._e = nil
    L._stop()
    AA.Log:Warn(LOG, "%s", why)
    return { state = "fail", why = why }
end

-- One tick toward `dir` ("down" / "up"). Returns:
--   { state = "walk", x, y, z, radius }  the engine walks there by the navmesh
--   { state = "hold", reason }           stand still / we are moving it
--   { state = "done" }                   off the lift at the other level
--   { state = "fail", why }
function L:Tick(dir)
    local now = L._now()
    local e = self._e
    if not e or e.dir ~= dir then
        local px, py = L._player()
        if not px then return { state = "hold", reason = "position unreadable" } end
        local _, key = L.SiteAt(px, py, true)
        local lift = L.Nearest(px, py, key)
        if not lift then return fail(self, "no lift known here to ride.") end
        local from = (dir == "down") and "top" or "bottom"
        local to = (dir == "down") and "bottom" or "top"
        e = { dir = dir, lift = lift, from = from, to = to, phase = "approach", at = now }
        self._e = e
        AA.Log:Info(LOG, "Taking the lift %s (lift %d).", dir, lift.lift)
    end
    local px, py, pz = L._player()
    if not px then return { state = "hold", reason = "position unreadable" } end
    local lift, c = e.lift, L.cfg

    if e.phase == "approach" then
        local w = L.Spot(lift, e.from)
        if d2(px, py, w.x, w.y) > c.WAIT_YD or math.abs(pz - w.z) > 3 then
            return { state = "walk", x = w.x, y = w.y, z = w.z, radius = c.WAIT_YD - 0.5,
                     reason = "walking to the lift" }
        end
        L._stop()
        e.phase, e.waitAt, e.stillAt, e.lastZ, e.sawAway = "wait", now, nil, nil, nil
    end

    if e.phase == "wait" then
        if (now - e.waitAt) > c.WAIT_MAX then
            return fail(self, ("waited %ds at lift %d and it never opened here."):format(c.WAIT_MAX, lift.lift))
        end
        -- ONLY A STOP WE SAW ARRIVE. Replaying the owner's ride, the bot
        -- reached the spot near the END of a 4-5 s stop, started across, and
        -- the lift left a second later -- at the bottom that is a closed door;
        -- at the top it is an empty shaft. The walk on takes ~2 s, so a stop
        -- whose arrival we watched is safe; one already standing there is let
        -- go, and the next is 16 s away.
        local lz = L._objZ(lift.lift)
        if lz and math.abs(lz - levelOf(lift, e.from)) > c.LEVEL_YD then e.sawAway = true end
        if not e.sawAway or not ready(e, lift, e.from, now) then
            return { state = "hold", reason = "waiting for the lift" }
        end
        e.phase, e.boardAt, e.walked = "board", now, false
    end

    if e.phase == "board" then
        if d2(px, py, lift.x, lift.y) <= c.ON_YD and math.abs(pz - floorOf(lift, e.from)) < 2 then
            L._stop()
            e.phase, e.rideAt, e.stillAt, e.lastZ = "ride", now, nil, nil
            return { state = "hold", reason = "on the lift" }
        end
        -- The door shut or it left without us: wait for the next one.
        if not ready(e, lift, e.from, now) or (now - e.boardAt) > c.BOARD_MAX then
            L._stop()
            AA.Log:Info(LOG, "Missed lift %d, waiting for it to come back.", lift.lift)
            e.phase, e.sawAway = "approach", nil
            return { state = "hold", reason = "missed the lift" }
        end
        if not e.walked then e.walked = L._walkStraight(lift.x, lift.y, floorOf(lift, e.from)) end
        return { state = "hold", reason = "stepping onto the lift" }
    end

    if e.phase == "ride" then
        if (now - e.rideAt) > c.RIDE_MAX then
            return fail(self, ("on lift %d for %ds and it never opened at the other end."):format(lift.lift, c.RIDE_MAX))
        end
        -- Not on it after all (it left without us): back to the start.
        if d2(px, py, lift.x, lift.y) > c.ON_YD + 2 then
            e.phase = "approach"
            return { state = "hold", reason = "not on the lift" }
        end
        if not ready(e, lift, e.to, now) then return { state = "hold", reason = "riding the lift" } end
        e.phase, e.exitAt, e.walked = "exit", now, false
    end

    if e.phase == "exit" then
        local x = L.Spot(lift, e.to)
        if d2(px, py, x.x, x.y) <= c.EXIT_YD then
            self._e = nil
            L._stop()
            AA.Log:Info(LOG, "Off lift %d at the %s.", lift.lift, e.to)
            return { state = "done" }
        end
        if (now - e.exitAt) > c.EXIT_MAX then
            return fail(self, ("could not step off lift %d in %ds."):format(lift.lift, c.EXIT_MAX))
        end
        if not e.walked then e.walked = L._walkStraight(x.x, x.y, x.z) end
        return { state = "hold", reason = "stepping off the lift" }
    end
    return { state = "hold", reason = "lift" }
end

-- === LEARNING A SITE'S LIFTS (see the header) ===============================

-- Every game object near (px, py) as { id, name, x, y, z }. Swapped by tests.
function L._objects(px, py, range)
    local list = L._objectList()
    if not list then return nil end
    local out = {}
    for _, ob in pairs(list) do
        local okP, x, y, z = pcall(function() return ob.position() end)
        if okP and type(x) == "number" and type(y) == "number" and type(z) == "number"
            and (x - px) ^ 2 + (y - py) ^ 2 <= range * range then
            local _, id = pcall(function() return ob.id end)
            local _, name = pcall(function() return ob.name end)
            out[#out + 1] = { id = num(id), name = type(name) == "string" and name or nil,
                              x = x, y = y, z = z }
        end
    end
    return out
end
function L._save(id, rec)
    pcall(function()
        if AA.Config and AA.Config.Set then AA.Config:Set("lift.learned." .. tostring(id), rec) end
    end)
end
function L._loadSaved()
    local ok, t = pcall(function()
        return AA.Config and AA.Config.Get and AA.Config:Get("lift.learned", nil)
    end)
    return ok and type(t) == "table" and t or nil
end

-- A saved or freshly learned record as a lift. Rideable once it has spots.
function L:_adopt(rec)
    local id = type(rec) == "table" and tonumber(rec.id)
    if not (id and rec.site and L.SITES[rec.site] and tonumber(rec.x) and tonumber(rec.y)
            and tonumber(rec.lo) and tonumber(rec.hi)) then
        return nil
    end
    local l = L.learned[id] or {}
    l.lift, l.site, l.x, l.y, l.name = id, rec.site, rec.x, rec.y, rec.name
    l.levels = { bottom = rec.lo, top = rec.hi }
    local off = tonumber(rec.off) or 0
    l.floor = { bottom = rec.lo + off, top = rec.hi + off }
    if type(rec.spotLo) == "table" and type(rec.spotHi) == "table" then
        l.spots = { bottom = rec.spotLo, top = rec.spotHi }
    end
    L.learned[id] = l
    return l
end

local function r2(v) return math.floor(v * 100 + 0.5) / 100 end

-- One sample. Outside a learning site it costs one position read.
function L:Learn()
    local px, py, pz = L._player()
    if not px then return end
    local site, key = L.SiteAt(px, py)
    if not (site and site.learn) then self._ride = nil return end
    local c = L.LEARN
    local obs = L._objects(px, py, c.RANGE_YD)
    if not obs then return end
    self._watch = self._watch or {}
    self._recs = self._recs or {}
    for _, o in ipairs(obs) do
        if o.id then
            local w = self._watch[o.id]
            if not w then
                w = { x = o.x, y = o.y, lo = o.z, hi = o.z }
                self._watch[o.id] = w
            end
            -- Two of the same object at different spots, or one that wanders:
            -- not a lift.
            if math.abs(o.x - w.x) > c.STILL_XY or math.abs(o.y - w.y) > c.STILL_XY then
                w.moved = true
            end
            if o.z < w.lo then w.lo = o.z end
            if o.z > w.hi then w.hi = o.z end
            w.prevZ, w.z = w.z, o.z
            if not w.moved and (w.hi - w.lo) >= c.MOVE_Z and not self._recs[o.id] then
                self._recs[o.id] = { id = o.id, site = key, name = o.name, x = r2(o.x), y = r2(o.y) }
                AA.Log:Debug(LOG, "learned a lift at %s: %s (%d) at (%.2f, %.2f), z %.2f to %.2f.",
                    key, tostring(o.name), o.id, o.x, o.y, w.lo, w.hi)
            end
            local rec = self._recs[o.id]
            if rec and not w.moved then
                -- Its resting heights are its extremes, once it has been to both.
                rec.lo, rec.hi = r2(w.lo), r2(w.hi)
                self:_rideWatch(rec, w, px, py, pz)
            end
        end
    end
end

-- Where the character steps on and off a lift it rides (see the header).
function L:_rideWatch(rec, w, px, py, pz)
    local c = L.LEARN
    local dc = d2(px, py, rec.x, rec.y)
    local on = dc <= c.BOARD_YD and math.abs(pz - w.z) <= c.RIDE_DZ
    local rd = self._ride
    if on then
        if not (rd and rd.id == rec.id) then
            local last = self._lastOff
            rd = { id = rec.id, from = (last and last.id == rec.id) and last.p or nil }
            self._ride = rd
        end
        rd.off = pz - w.z
        if w.prevZ and math.abs(w.z - w.prevZ) > 0.3 then rd.moved = true end
        return
    end
    if rd and rd.id == rec.id then
        self._ride = nil
        if rd.moved and rd.from and dc <= c.SPOT_MAX then
            local to = { r2(px), r2(py), r2(pz) }
            if math.abs(rd.from[3] - rec.lo) < math.abs(rd.from[3] - rec.hi) then
                rec.spotLo, rec.spotHi = rd.from, to
            else
                rec.spotHi, rec.spotLo = rd.from, to
            end
            rec.off = r2(rd.off or 0)
            L._save(rec.id, rec)
            local l = self:_adopt(rec)
            AA.Log:Info(LOG, "Learned how to ride lift %d at %s: on from (%.2f, %.2f, %.2f), "
                .. "off at (%.2f, %.2f, %.2f), riding %.2f off its origin: %s.", rec.id, rec.site,
                rd.from[1], rd.from[2], rd.from[3], to[1], to[2], to[3], rec.off,
                (l and l.spots) and "the bot rides it from now on" or "not usable yet")
        end
    end
    if dc <= c.SPOT_MAX then self._lastOff = { id = rec.id, p = { r2(px), r2(py), r2(pz) } } end
end

function L:Init()
    local saved = L._loadSaved()
    if saved then
        for _, rec in pairs(saved) do
            local l = self:_adopt(rec)
            if l then
                AA.Log:Debug(LOG, "learned lift %d at %s%s.", l.lift, l.site,
                    l.spots and "" or " (no spots yet)")
            end
        end
    end
    if C_Timer and C_Timer.NewTicker and not self._learnTicker then
        self._learnTicker = C_Timer.NewTicker(L.LEARN.TICK_SECS, function()
            pcall(function() L:Learn() end)
        end)
    end
    AA.Log:Debug(LOG, "ready")
end

AA.Lift = L
if AA.systems then table.insert(AA.systems, L) end
return L
