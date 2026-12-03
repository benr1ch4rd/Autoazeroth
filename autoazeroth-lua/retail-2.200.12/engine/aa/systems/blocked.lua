-- aa/systems/blocked.lua -- what is in front of us, and is the SPOT to blame?
--
-- Owner, 2026-10-02, after the quest bot ran into the Lion's Pride Inn 126 times
-- in five minutes: "we need to somehow make an advanced stuck detection that
-- reports back to the nav server ... we have pathed to this XYZ before and have
-- been blocked ... then we blacklist that XYZ itself". And the two questions it
-- all comes down to: "can we go over it? can we go around it?"
--
-- Design: docs/superpowers/specs/2026-10-02-blocked-spot-detection-design.md.
--
-- THIS MODULE PRESSES NO KEYS AND MAKES NO REQUESTS. It is asked a question and
-- answers it; the mover that asked (aa/systems/steering.lua) acts on the answer
-- and aa/systems/nav.lua talks to the server. That is what lets every rule here
-- run offline (tools/test_blocked.lua).
--
-- THE RULES, each one from the spec:
--   * class "clear" blames nothing -- a mob or a player in the way is not world
--     geometry, and no spot is to blame for it;
--   * a spot is CONFIRMED only on two witnesses: the server says the short path
--     across it is walkable, AND we have stalled there on two separate
--     approaches. The owner's words: "we have pathed to this XYZ before";
--   * a confirmed spot NEVER expires (owner: "never remove it from the
--     blacklist, otherwise we will hit it over and over"); an unconfirmed one
--     is held for UNCONFIRMED_TTL and then forgotten, and is never reported;
--   * when the server already routes AROUND the spot, the navmesh knows about
--     the obstacle and the fault was the route we were given -- that is a
--     "route_fault", and it never blacklists anything.
local Host, AA = ...

local Blocked = {}

Blocked.KEY_YD = 2                  -- an entry is a 2 yd bucket of the HIT point
Blocked.KEY_Z_YD = 4                -- and a 4 yd band of height: floors differ
Blocked.UNCONFIRMED_TTL = 600       -- seconds an unproven stall is remembered
Blocked.EPISODE_S = 10              -- notes closer together than this are ONE stall
Blocked.MAX_AVOID = 8               -- most polys sent on one route request
Blocked.NEAR_YD = 300               -- only spots this close to the route's ends are sent
Blocked.END_GUARD_YD = 12           -- never avoid a spot this close to EITHER end of the route
Blocked.JUMP_TOP_UNMEASURED = 2.0   -- "chest is clear": exactly what was jumped before
local CONFIG_KEY = "nav.blocked"

local entries = {}                  -- key -> entry
-- The saved list is read on FIRST USE, not at file load: this file loads before
-- the character's profile is the active one, and by the time anything stalls,
-- asks for a route or lists the spots, it is.
local loaded = false
local function ensureLoaded()
    if loaded then return end
    loaded = true
    Blocked:Load()
end
local BLAMABLE = { wall = true, low = true }

local function key(map, x, y, z)
    return string.format("%d:%d:%d:%d", map or -1,
        math.floor((x or 0) / Blocked.KEY_YD),
        math.floor((y or 0) / Blocked.KEY_YD),
        math.floor((z or 0) / Blocked.KEY_Z_YD))
end

-- === WHAT IS IT ==========================================================
-- ladder.rays is bottom-first (aa/systems/lidar.lua Ladder). Returns class, top.
function Blocked.Classify(ladder, leftBlocked, rightBlocked)
    if type(ladder) ~= "table" or type(ladder.rays) ~= "table" then return nil end
    local rays, n = ladder.rays, #ladder.rays
    local hits, lowest, highest = 0, nil, nil
    for i = 1, n do
        if rays[i].hit then
            hits = hits + 1
            lowest = lowest or i
            highest = i
        end
    end
    if hits == 0 then
        -- One shoulder only is a post beside the line. Both is a gap we are
        -- squeezing through, and neither is nothing at all.
        if (leftBlocked and not rightBlocked) or (rightBlocked and not leftBlocked) then
            return "narrow"
        end
        return "clear"
    end
    if hits == n then return "wall" end
    if lowest > 1 then return "overhead" end
    -- Blocked from the ground up. A gap in the middle (a fence under an awning)
    -- is not something a jump clears, so only a CONTIGUOUS run is "low".
    if highest == hits then return "low", rays[highest + 1].h end
    return "wall"
end

-- === CAN WE GO OVER IT ===================================================
function Blocked.CanGoOver(class, top, jumpMax)
    if class ~= "low" or type(top) ~= "number" then return false end
    return top <= (tonumber(jumpMax) or Blocked.JUMP_TOP_UNMEASURED)
end

-- === THE LIST ============================================================
-- ONE STALL IS ONE STRIKE. Steering notes a stall from two places -- the
-- blocked-line check and the stuck ladder -- and a ladder runs for many seconds,
-- so a note within EPISODE_S of the last one for the same spot is the same
-- stall: it refreshes the entry and adds nothing. Counting here rather than in
-- the caller is what makes "one stall can never confirm by itself" true
-- whichever path noticed it.
function Blocked:Note(ev)
    ensureLoaded()
    if type(ev) ~= "table" or not BLAMABLE[ev.class] then return nil end
    if type(ev.hx) ~= "number" or type(ev.hy) ~= "number" then return nil end
    local k = key(ev.map, ev.hx, ev.hy, ev.hz)
    local e = entries[k]
    if not e then
        e = { map = ev.map, sx = ev.sx, sy = ev.sy, sz = ev.sz,
              hx = ev.hx, hy = ev.hy, hz = ev.hz,
              first = ev.now, strikes = 0, passes = 0, confirmed = false, reported = false }
        entries[k] = e
    end
    e.class, e.top = ev.class, ev.top
    e.destX, e.destY = ev.destX, ev.destY
    -- WHAT MAKES IT A NEW STALL. The caller says which APPROACH this is (a new
    -- Follow, or a fresh corridor after a replan): a different approach is a new
    -- stall however soon it comes, and the same approach is the same stall
    -- however long it grinds. Review, 2026-10-02: with only a time window, a bot
    -- re-planning into the same wall every five seconds re-noted inside the
    -- window for ever and never earned the second strike -- the very case this
    -- module exists for. The time window remains for a caller with no approach.
    local sameStall
    if ev.approach ~= nil then
        sameStall = (e.approach == ev.approach)
    else
        sameStall = e.last and ev.now and (ev.now - e.last) < Blocked.EPISODE_S
    end
    e.approach = ev.approach
    e.last = ev.now
    if not sameStall then
        e.strikes = e.strikes + 1
        -- The stall's identity. Callers key "once per stall" on this, NOT on
        -- `last`, which moves with every note inside the same stall.
        e.episode = ev.now
    end
    return e
end

-- An "over" that worked. The spot is passable by jumping, so the stall that
-- preceded it is not evidence against it.
function Blocked:Passed(e)
    if type(e) ~= "table" then return end
    e.passes = (e.passes or 0) + 1
    if not e.confirmed and (e.strikes or 0) > 0 then e.strikes = e.strikes - 1 end
end

-- === TWO WITNESSES =======================================================
function Blocked.Confirm(e, now)
    if type(e) ~= "table" then return "pending" end
    if e.confirmed then return "confirmed" end
    if e.probe == "detour" or e.probe == "none" then
        e.expires = (now or 0) + Blocked.UNCONFIRMED_TTL
        return "route_fault"
    end
    if e.probe == "walkable" and (e.strikes or 0) >= 2 and BLAMABLE[e.class] then
        e.confirmed = true
        e.expires = nil
        return "confirmed"
    end
    e.expires = (now or 0) + Blocked.UNCONFIRMED_TTL
    return "pending"
end

function Blocked:Expire(now)
    for k, e in pairs(entries) do
        if not e.confirmed and e.expires and now > e.expires then entries[k] = nil end
    end
end

-- === WHAT TO AVOID ON THIS ROUTE =========================================
-- Poly ids as STRINGS -- they are 16 digits and must never meet a number
-- formatter (aa/systems/nav.lua _withPolyList writes them into the body).
--
-- NOT the spot beside the destination: a poly is bigger than a spot, and
-- avoiding the one the destination stands on (an NPC against a wall) turns "go
-- round" into "no route".
--
-- AND NOT A SPOT ON THE POLY WE STOOD ON. MEASURED on the live server,
-- 2026-10-02: /session/start with the standing poly in `blacklist` answered
-- partial, 7.6 yd -- avoiding it removed the ground under our own feet. A poly
-- is yards across, so an obstacle 2 yd ahead is very often on the same one, and
-- then "avoid this poly" cannot express "avoid this spot". Such an entry is
-- still remembered and still ends the grinding (the re-route budget in
-- steering.lua), but it is neither sent nor reported until the server can avoid
-- by POSITION -- see the spec's server phase.
function Blocked.Avoidable(e)
    if type(e) ~= "table" or not e.polyId or not e.standPoly then return false end
    return e.polyId ~= e.standPoly
end

--
-- ONLY CONFIRMED SPOTS, AND NEVER ONE NEAR AN END OF THE ROUTE (review,
-- 2026-10-02). The first cut sent every entry that had both polys -- an
-- unconfirmed stall, a route_fault, a kerb we had jumped -- so one bump against
-- a wall avoided a whole poly for ten minutes. And Avoidable() is a fact about
-- where we stood AT THE STALL: later the character can be standing on the
-- avoided poly, or be sent to a destination on it. Nothing here can ask which
-- poly a position is on, so a spot within a poly's width (END_GUARD_YD) of
-- either the start or the destination is left out.
function Blocked:AvoidPolys(map, fromX, fromY, destX, destY, now)
    ensureLoaded()
    self:Expire(now or 0)
    local out, seen = {}, {}
    local near2 = Blocked.NEAR_YD * Blocked.NEAR_YD
    local guard2 = Blocked.END_GUARD_YD * Blocked.END_GUARD_YD
    for _, e in pairs(entries) do
        if e.map == map and e.confirmed and Blocked.Avoidable(e) and not seen[e.polyId] then
            local dd = (e.hx - destX) ^ 2 + (e.hy - destY) ^ 2
            local df = (e.hx - fromX) ^ 2 + (e.hy - fromY) ^ 2
            if dd > guard2 and df > guard2 and (dd <= near2 or df <= near2) then
                seen[e.polyId] = true
                out[#out + 1] = { id = e.polyId, d = df }
            end
        end
    end
    table.sort(out, function(a, b) return a.d < b.d end)
    local ids = {}
    for i = 1, math.min(#out, Blocked.MAX_AVOID) do ids[i] = out[i].id end
    return ids
end

-- Has ANY entry on this poly been reported? Several 2 yd buckets along one
-- wall share a poly, and each reporting it would let one character reach the
-- server's shared threshold alone.
function Blocked:PolyReported(polyId)
    if not polyId then return false end
    for _, e in pairs(entries) do
        if e.polyId == polyId and e.reported then return true end
    end
    return false
end

function Blocked.Describe(e)
    if type(e) ~= "table" then return "blocked" end
    return string.format("blocked: %s at (%.0f, %.0f, %.0f)", tostring(e.class or "?"),
        e.hx or 0, e.hy or 0, e.hz or 0)
end

function Blocked:List()
    ensureLoaded()
    local out = {}
    for _, e in pairs(entries) do out[#out + 1] = e end
    table.sort(out, function(a, b) return (a.last or 0) > (b.last or 0) end)
    return out
end

-- === PERSISTENCE -- confirmed entries only ===============================
function Blocked:Save()
    if not (AA.Config and AA.Config.Set) then return end
    local out = {}
    for _, e in pairs(entries) do
        if e.confirmed then
            out[#out + 1] = { map = e.map, sx = e.sx, sy = e.sy, sz = e.sz,
                hx = e.hx, hy = e.hy, hz = e.hz, class = e.class, top = e.top,
                destX = e.destX, destY = e.destY, first = e.first, last = e.last,
                strikes = e.strikes, passes = e.passes, polyId = e.polyId,
                standPoly = e.standPoly,
                confirmed = true, reported = e.reported }
        end
    end
    pcall(function() AA.Config:Set(CONFIG_KEY, out) end)
end

function Blocked:Load()
    loaded = true
    if not (AA.Config and AA.Config.Get) then return end
    local saved
    pcall(function() saved = AA.Config:Get(CONFIG_KEY, nil) end)
    if type(saved) ~= "table" then return end
    for i = 1, #saved do
        local e = saved[i]
        -- A profile is a file a person can edit. One bad entry is skipped; it
        -- must never throw out of here into the tick that called Note().
        pcall(function()
            if type(e) ~= "table" or e.confirmed ~= true then return end
            if type(e.hx) ~= "number" or type(e.hy) ~= "number" then return end
            if e.map ~= nil and type(e.map) ~= "number" then return end
            if e.hz ~= nil and type(e.hz) ~= "number" then return end
            e.strikes, e.passes = tonumber(e.strikes) or 2, tonumber(e.passes) or 0
            -- Poly ids must already be digit STRINGS; anything else is dropped
            -- rather than passed through a number formatter.
            if type(e.polyId) ~= "string" or not e.polyId:match("^%d+$") then e.polyId = nil end
            if type(e.standPoly) ~= "string" or not e.standPoly:match("^%d+$") then e.standPoly = nil end
            e.probe = "walkable"
            -- Clock stamps do not survive a restart: GetTime() starts again, and
            -- a stale `last` would make the first stall here look like a
            -- continuation of one from another session.
            e.first, e.last, e.episode, e.approach = nil, nil, nil, nil
            entries[key(e.map, e.hx, e.hy, e.hz)] = e
        end)
    end
end

function Blocked:Clear()
    entries = {}
    loaded = true        -- the cleared list IS the state; do not re-read the old one
    self:Save()
    self:ClearObjects()
end

-- === OBJECTS THE RAYS CANNOT SEE (2026-10-14) ============================
--
-- Owner, Orgrimmar: "bot keeps getting stuck on objects", and "not THE same
-- post, but bot also gets caught on this one too". Measured that evening:
--
--   * the post is a server-spawned game object (id 659008, no name) -- the
--     navmesh has never had it: a route replayed past the first one read
--     edge_dist 5 (open ground) 2.8 yd from where the character was pinned;
--   * TraceLine at 0x111 does not hit it either -- the stall logged "path ahead
--     reads open" -- so Classify answers "clear", which blames nothing, and the
--     poly list above cannot help anyway: in an open square the post stands on
--     the same poly as the character (Avoidable() is false);
--   * the server DOES avoid by position: an `avoid` circle of 1.5 yd round that
--     post moved a route that passed 2.1 yd from it out to 5.9 yd, and left the
--     routes that already kept clear of it as they were.
--
-- So: a stall the rays call clear, with a game object right in front of us, is
-- blamed on THAT OBJECT, and its position goes out as a small avoid circle on
-- every route near it. ONE stall is enough -- a circle costs a detour of a few
-- yards, never the route (a route that comes back partial with circles is asked
-- again without them, exactly as with the poly list) -- and it is kept, like a
-- confirmed spot: the object does not move.
Blocked.OBJ_KEY_YD = 1              -- objects closer than this are one entry
Blocked.OBJ_R_MIN = 1.5             -- measured: 1.5 yd took a 2.1 yd pass out to 5.9
Blocked.OBJ_R_MAX = 8.0             -- a fire pit's rim is ~5 yd from its centre
Blocked.OBJ_R_PAD = 0.8             -- past where we were pinned, from its centre
Blocked.OBJ_MAX = 16                -- most circles sent on one route request
Blocked.OBJ_END_PAD = 1.0           -- a circle this close to an end is not sent
local OBJ_CONFIG_KEY = "nav.blocked_objects"

local objects = {}                  -- key -> { map, x, y, z, r, id, stalls }
local objLoaded = false

local function objKey(map, x, y)
    return string.format("%d:%d:%d", map or -1,
        math.floor(x / Blocked.OBJ_KEY_YD + 0.5), math.floor(y / Blocked.OBJ_KEY_YD + 0.5))
end

-- The radius: how close to its centre we were stopped, plus a margin, bounded.
function Blocked.ObjectRadius(pinnedYd)
    local r = (tonumber(pinnedYd) or 0) + Blocked.OBJ_R_PAD
    if r < Blocked.OBJ_R_MIN then r = Blocked.OBJ_R_MIN end
    if r > Blocked.OBJ_R_MAX then r = Blocked.OBJ_R_MAX end
    return math.floor(r * 10 + 0.5) / 10
end

-- ev = { map, x, y, z (the object's), px, py (where we were pinned), id }.
-- Returns the entry, and true when it is new.
function Blocked:NoteObject(ev)
    if not objLoaded then self:LoadObjects() end
    if type(ev) ~= "table" or type(ev.x) ~= "number" or type(ev.y) ~= "number" then return nil end
    if type(ev.px) ~= "number" or type(ev.py) ~= "number" then return nil end
    local pinned = math.sqrt((ev.x - ev.px) ^ 2 + (ev.y - ev.py) ^ 2)
    -- The same object is the nearest entry within OBJ_KEY_YD, NOT the same
    -- grid bucket: a bucket edge splits two reads 0.1 yd apart into two posts.
    local k, o
    local best = Blocked.OBJ_KEY_YD * Blocked.OBJ_KEY_YD
    for kk, e in pairs(objects) do
        if e.map == ev.map then
            local d2 = (e.x - ev.x) ^ 2 + (e.y - ev.y) ^ 2
            if d2 <= best then best, k, o = d2, kk, e end
        end
    end
    k = k or objKey(ev.map, ev.x, ev.y)
    local new = (o == nil)
    if new then
        o = { map = ev.map, x = ev.x, y = ev.y, z = ev.z, id = ev.id, stalls = 0, r = 0,
              name = ev.name, spot = ev.spot and true or nil }
        objects[k] = o
    end
    -- A real object blamed where a "spot" was learned: it is the object.
    if not ev.spot and o.spot then o.spot, o.id, o.name = nil, ev.id, ev.name end
    o.stalls = o.stalls + 1
    -- Pinned further out on a later stall: the object is bigger than we thought.
    -- ev.r: the caller knows the size (a rock the rays cannot measure from the water).
    local r = tonumber(ev.r) and math.min(tonumber(ev.r), Blocked.OBJ_R_MAX) or Blocked.ObjectRadius(pinned)
    if r > o.r then o.r = r end
    self:SaveObjects()
    return o, new
end

-- Circles for a route from (fromX, fromY) to (destX, destY): { {x, y, z, r} },
-- nearest the start first. Not one whose circle (plus a margin) holds either
-- end -- an NPC standing by a post must stay reachable.
function Blocked:AvoidCircles(map, fromX, fromY, destX, destY)
    if not objLoaded then self:LoadObjects() end
    if type(fromX) ~= "number" or type(destX) ~= "number" then return {} end
    local near2 = Blocked.NEAR_YD * Blocked.NEAR_YD
    local out = {}
    for _, o in pairs(objects) do
        if o.map == map then
            local df = (o.x - fromX) ^ 2 + (o.y - fromY) ^ 2
            local dd = (o.x - destX) ^ 2 + (o.y - destY) ^ 2
            local guard = (o.r + Blocked.OBJ_END_PAD) ^ 2
            if df > guard and dd > guard and (df <= near2 or dd <= near2) then
                out[#out + 1] = { o = o, d = df, r = o.r }
            elseif df <= guard and dd > guard and dd <= near2 then
                -- STANDING INSIDE THE CIRCLE (tester #42, 2026-11-10, Darkmoon
                -- wagons): a stall against an object is by definition inside the
                -- circle it just learned, so the replan right after it was asked
                -- WITHOUT the circle and came back the same ("the fresh route is
                -- the one we had"). Send it shrunk to leave the start just
                -- outside; too small a circle to mean anything is still left out.
                local r = math.floor((math.sqrt(df) - 0.3) * 10) / 10
                if r >= Blocked.OBJ_R_MIN then out[#out + 1] = { o = o, d = df, r = r } end
            end
        end
    end
    table.sort(out, function(a, b) return a.d < b.d end)
    local circles = {}
    for i = 1, math.min(#out, Blocked.OBJ_MAX) do
        local o = out[i].o
        circles[i] = { o.x, o.y, o.z or 0, out[i].r }
    end
    return circles
end

function Blocked:Objects()
    if not objLoaded then self:LoadObjects() end
    local out = {}
    for _, o in pairs(objects) do out[#out + 1] = o end
    return out
end

function Blocked:SaveObjects()
    if not (AA.Config and AA.Config.Set) then return end
    local out = {}
    for _, o in pairs(objects) do
        -- A "spot" (Steering:_noteSpot -- stuck on nothing anything can see) is
        -- for this session only: it may have been a body standing there.
        if not o.spot then
            out[#out + 1] = { map = o.map, x = o.x, y = o.y, z = o.z, r = o.r, id = o.id,
                              stalls = o.stalls, name = o.name }
        end
    end
    pcall(function() AA.Config:Set(OBJ_CONFIG_KEY, out) end)
end

function Blocked:LoadObjects()
    objLoaded = true
    if not (AA.Config and AA.Config.Get) then return end
    local saved
    pcall(function() saved = AA.Config:Get(OBJ_CONFIG_KEY, nil) end)
    if type(saved) ~= "table" then return end
    for i = 1, #saved do
        local o = saved[i]
        pcall(function()
            if type(o) ~= "table" or type(o.x) ~= "number" or type(o.y) ~= "number" then return end
            if o.map ~= nil and type(o.map) ~= "number" then return end
            local r = tonumber(o.r)
            if not r then return end
            if r < Blocked.OBJ_R_MIN then r = Blocked.OBJ_R_MIN end
            if r > Blocked.OBJ_R_MAX then r = Blocked.OBJ_R_MAX end
            objects[objKey(o.map, o.x, o.y)] = { map = o.map, x = o.x, y = o.y,
                z = tonumber(o.z), r = r, id = o.id, stalls = tonumber(o.stalls) or 1,
                name = type(o.name) == "string" and o.name or nil }
        end)
    end
end

-- Forget the object circles on `map` that `fn(o)` picks (AA.Transport: the
-- stalls on a tram car's footprint are the car, not the world). The count.
function Blocked:ForgetObjects(map, fn)
    if not objLoaded then self:LoadObjects() end
    local n = 0
    for k, o in pairs(objects) do
        if o.map == map and fn(o) then objects[k] = nil n = n + 1 end
    end
    if n > 0 then self:SaveObjects() end
    return n
end

function Blocked:ClearObjects()
    objects = {}
    objLoaded = true
    self:SaveObjects()
end

-- === /aa blocked ==========================================================
-- `/aa blocked` lists every spot; `/aa blocked clear` forgets them all. A
-- confirmed spot never expires (owner, 2026-10-02), so this is the way one is
-- removed -- a door that was shut on the day, a mesh since rebuilt.
local function command(input)
    local cmd, arg = tostring(input or ""):lower():match("^%s*(%S+)%s*(%S*)")
    if cmd ~= "blocked" then return end
    if arg == "clear" then
        Blocked:Clear()
        AA.Log:Info("Blocked", "list cleared.")
        return
    end
    local list = Blocked:List()
    AA.Log:Info("Blocked", "%d blocked spot(s).", #list)
    for i = 1, #list do
        local e = list[i]
        AA.Log:Info("Blocked", "%s  strikes=%d passes=%d confirmed=%s avoidable=%s poly=%s",
            Blocked.Describe(e), e.strikes or 0, e.passes or 0, e.confirmed and "yes" or "no",
            Blocked.Avoidable(e) and "yes" or "no", tostring(e.polyId))
    end
end
Blocked.Command = command
if AA.Commands and AA.Commands.Register then
    pcall(function() AA.Commands:Register(command) end)
end

AA.Blocked = Blocked
return Blocked
