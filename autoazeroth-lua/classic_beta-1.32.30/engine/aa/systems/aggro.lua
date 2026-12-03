-- aa/systems/aggro.lua -- each hostile mob's own aggro ring.
--
-- Spec: docs/superpowers/specs/2026-10-05-aggro-rings-design.md (part 1 of
-- rings -> route around rings -> pull control). Owner, 2026-10-05: "show a ring
-- around the enemies near us with their agro radius ... even if avoidance
-- doesnt work, the agro rings themselves would be perfect."
--
-- The radius and grey rules are the classic community rules, NOT measured on
-- Forever yet; the spec's live calibration step decides whether they stand.
local Host, AA = ...

local Aggro = {}
AA.Aggro = Aggro

local floor = math.floor

local function known(level)
    return type(level) == "number" and level > 0
end

-- 20 yd at equal level; -1 yd per level the player is above the mob, +1 per
-- level below; clamped [5, 45]. Unknown -> 45: a nil is a question, and the
-- safe answer is the biggest ring.
function Aggro.Radius(mobLevel, playerLevel)
    if not (known(mobLevel) and known(playerLevel)) then return 45 end
    local r = 20 + (mobLevel - playerLevel)
    if r < 5 then return 5 end
    if r > 45 then return 45 end
    return r
end

function Aggro.IsGrey(mobLevel, playerLevel)
    if not (known(mobLevel) and known(playerLevel)) then return false end
    local p = playerLevel
    local greyAtOrBelow
    if p <= 5 then return false
    elseif p <= 39 then greyAtOrBelow = p - floor(p / 10) - 5
    elseif p <= 59 then greyAtOrBelow = p - floor(p / 5) - 1
    else greyAtOrBelow = 48 end
    return mobLevel <= greyAtOrBelow
end

function Aggro.Overlaps(x, y, rings)
    local out = {}
    for i = 1, #(rings or {}) do
        local g = rings[i]
        local dx, dy = x - g.x, y - g.y
        if dx * dx + dy * dy < g.r * g.r then out[#out + 1] = g end
    end
    return out
end

-- Rings whose interior the 2D segment a->b enters (tangent does not count).
function Aggro.SegmentHits(ax, ay, bx, by, rings)
    local out = {}
    local vx, vy = bx - ax, by - ay
    local len2 = vx * vx + vy * vy
    for i = 1, #(rings or {}) do
        local g = rings[i]
        local t = 0
        if len2 > 0 then
            t = ((g.x - ax) * vx + (g.y - ay) * vy) / len2
            if t < 0 then t = 0 elseif t > 1 then t = 1 end
        end
        local cx, cy = ax + t * vx - g.x, ay + t * vy - g.y
        if cx * cx + cy * cy < g.r * g.r then out[#out + 1] = g end
    end
    return out
end

-- === WHERE IS IT CLEAR? ==================================================
--
-- One answer for the three callers that ask it (owner, 2026-10-06, the
-- keep-the-bot-alive work): the ghost choosing where to stand up
-- (recovery.lua), the pull gate walking out of the rings before it rests
-- (quest_engine.lua), and a retreat (fleeing.lua). PURE: the caller supplies
-- the rings, so a ghost -- for whom Aggro:Rings() is empty, see _readUnit's
-- `hostile` test -- can hand in its own.
--
-- opts:
--   cx, cy     centre of the search (the corpse; or where we stand)
--   reach      a spot may be at most this far from the centre
--   rings      { { x, y, r }, ... }. NIL IS "CANNOT TELL" AND ANSWERS NIL --
--              an empty list is the caller saying "nothing to avoid"
--   trail      optional { { x, y, z }, ... } oldest first: ground we walked over.
--              Tried FIRST, newest point first -- the nearest way back out
--   prefer     optional bearing (radians) the circle candidates lean toward
--   radii      optional list of circle radii; default reach, 2/3 and 1/3 of it
--   avoid      optional { { x, y }, ... } to stay avoidYd away from (attackers)
--   minOut     optional: at least this far from the centre
--   accept     optional function(x, y) -> false to veto, a number for the z to
--              use, anything else truthy to keep the default. A throw vetoes
--   z          default z for a circle candidate
--
-- Returns { x, y, z, from = "trail" | "circle" } or nil. Among circle
-- candidates: nearest in bearing to `prefer`, then the one with most room.
local SPOT_BEARINGS = 16

local function spotClear(x, y, rings, avoid, avoidYd)
    for i = 1, #rings do
        local g = rings[i]
        local dx, dy = x - g.x, y - g.y
        if dx * dx + dy * dy < g.r * g.r then return false end
    end
    if avoid and avoidYd then
        for i = 1, #avoid do
            local dx, dy = x - avoid[i].x, y - avoid[i].y
            if dx * dx + dy * dy < avoidYd * avoidYd then return false end
        end
    end
    return true
end

local function spotAccept(accept, x, y)
    if not accept then return true end
    local ok, v = pcall(accept, x, y)
    if not ok or not v then return false end
    return v
end

function Aggro.ClearSpot(opts)
    local rings = opts and opts.rings
    if type(rings) ~= "table" then return nil end
    local cx, cy = opts.cx, opts.cy
    if type(cx) ~= "number" or type(cy) ~= "number" then return nil end
    local avoid, avoidYd = opts.avoid, tonumber(opts.avoidYd)
    local minOut = tonumber(opts.minOut) or 0
    local reach = tonumber(opts.reach)

    local trail = opts.trail
    if type(trail) == "table" then
        for i = #trail, 1, -1 do
            local p = trail[i]
            if type(p) == "table" and type(p.x) == "number" and type(p.y) == "number" then
                local dx, dy = p.x - cx, p.y - cy
                local d2 = dx * dx + dy * dy
                if d2 >= minOut * minOut and (not reach or d2 <= reach * reach)
                    and spotClear(p.x, p.y, rings, avoid, avoidYd) then
                    local v = spotAccept(opts.accept, p.x, p.y)
                    if v then
                        return { x = p.x, y = p.y, z = type(v) == "number" and v or p.z or opts.z,
                                 from = "trail" }
                    end
                end
            end
        end
    end

    local radii = opts.radii
    if type(radii) ~= "table" then
        if not reach then return nil end
        radii = { reach, reach * 2 / 3, reach / 3 }
    end
    local prefer = tonumber(opts.prefer)
    local best, bestAng, bestRoom
    for ri = 1, #radii do
        local R = radii[ri]
        if R >= minOut and (not reach or R <= reach + 1e-6) then
            for k = 0, SPOT_BEARINGS - 1 do
                local a = k * 2 * math.pi / SPOT_BEARINGS
                local x, y = cx + R * math.cos(a), cy + R * math.sin(a)
                if spotClear(x, y, rings, avoid, avoidYd) then
                    local v = spotAccept(opts.accept, x, y)
                    if v then
                        local room = math.huge
                        for i = 1, #rings do
                            local g = rings[i]
                            local dx, dy = x - g.x, y - g.y
                            local edge = (dx * dx + dy * dy) ^ 0.5 - g.r
                            if edge < room then room = edge end
                        end
                        local ang = 0
                        if prefer then
                            ang = math.abs(a - prefer) % (2 * math.pi)
                            if ang > math.pi then ang = 2 * math.pi - ang end
                        end
                        if not best or ang < bestAng - 1e-6
                            or (math.abs(ang - bestAng) <= 1e-6 and room > bestRoom) then
                            best = { x = x, y = y, z = type(v) == "number" and v or opts.z,
                                     from = "circle" }
                            bestAng, bestRoom = ang, room
                        end
                    end
                end
            end
        end
    end
    return best
end

-- === LOOK AHEAD: THE FIGHT A WALK IN WOULD START (owner, 2026-11-22) =====
--
-- "really we need to look ahead and see if we run in there to loot it, will we die and
-- then avoid that." War (human warrior L9, a grey two-hander) died about every five
-- minutes going for the Junk Piles (quest 99143) in the Crystal Lake murloc camps:
-- 3-5 murlocs on him each time. PURE, the caller supplies the rings.
--
-- The fight standing at (tx, ty) would start: every ring that covers that spot, and every
-- ring the LAST approachYd of the straight walk from (px, py) to it enters (further back
-- the walk is travel, which routes round rings). A ring on another level (|dz| > levelYd,
-- when both heights read) does not come. Each mob weighs DangerWeight(level, ours, elite).
-- Returns { n, score, mobs }.
Aggro.DANGER = { approachYd = 30, levelYd = 8, unknown = 1.5, elite = 3, default = 2,
                 caps = { MAGE = 1.5, PRIEST = 1.5, WARLOCK = 1.5, EVOKER = 1.5 } }

function Aggro.DangerWeight(mobLevel, myLevel, elite)
    local K = Aggro.DANGER
    local w
    if not (known(mobLevel) and known(myLevel)) then
        w = K.unknown
    else
        local d = mobLevel - myLevel
        if d <= -5 then w = 0.25
        elseif d <= -3 then w = 0.5
        elseif d <= -1 then w = 0.75
        elseif d == 0 then w = 1
        elseif d == 1 then w = 1.25
        elseif d == 2 then w = 1.5
        else w = 2 end
    end
    if elite then w = w * K.elite end
    return w
end

-- How much this character takes on at once: a warrior (and every other melee) 2, a hunter
-- 2 with its pet and 1 without, a warlock 2 with its pet, a cloth caster 1.5. An unreadable
-- pet (nil) is a question: the cloth figure.
function Aggro.DangerCap(class, hasPet)
    local K = Aggro.DANGER
    if class == "HUNTER" then
        if hasPet == true then return 2 end
        if hasPet == false then return 1 end
        return 1.5
    end
    if class == "WARLOCK" and hasPet == true then return 2 end
    return K.caps[class] or K.default
end

-- (tooMany, effectiveCap). Below 70% health the cap shrinks, to half at 35% and under.
-- Unreadable health leaves the cap alone (the rest gates own a hurt character).
function Aggro.DangerVerdict(score, cap, hpPct)
    local eff = tonumber(cap) or Aggro.DANGER.default
    local hp = tonumber(hpPct)
    if hp and hp < 70 then
        local f = 0.5 + 0.5 * (math.max(hp, 35) - 35) / 35
        eff = eff * f
    end
    return (tonumber(score) or 0) > eff + 1e-9, eff
end

function Aggro.FightEstimate(o)
    if type(o) ~= "table" or type(o.rings) ~= "table" then return nil end
    local px, py, tx, ty = o.px, o.py, o.tx, o.ty
    if type(tx) ~= "number" or type(ty) ~= "number" then return nil end
    local K = Aggro.DANGER
    local ax, ay = tx, ty
    if type(px) == "number" and type(py) == "number" then
        local dx, dy = px - tx, py - ty
        local len = (dx * dx + dy * dy) ^ 0.5
        local a = tonumber(o.approachYd) or K.approachYd
        if len > a then dx, dy = dx * a / len, dy * a / len end
        ax, ay = tx + dx, ty + dy
    end
    local tz, levelYd = tonumber(o.z), tonumber(o.levelYd) or K.levelYd
    local out = { n = 0, score = 0, mobs = {} }
    local walk = Aggro.SegmentHits(ax, ay, tx, ty, o.rings)
    local hit = {}
    for i = 1, #walk do hit[walk[i]] = true end
    for i = 1, #o.rings do
        local g = o.rings[i]
        if type(g) == "table" and type(g.x) == "number" and type(g.y) == "number" and type(g.r) == "number" then
            local dx, dy = tx - g.x, ty - g.y
            local inside = dx * dx + dy * dy < g.r * g.r
            local gz = tonumber(g.z)
            local level = not (tz and gz) or math.abs(gz - tz) <= levelYd
            if level and (inside or hit[g]) then
                out.n = out.n + 1
                out.score = out.score + Aggro.DangerWeight(tonumber(g.level), tonumber(o.level), g.elite == true)
                out.mobs[#out.mobs + 1] = g
            end
        end
    end
    return out
end

Aggro._clock = function() return GetTime and GetTime() or 0 end
local CACHE_SECS = 0.2
local ELITE = { elite = true, rareelite = true, worldboss = true }

-- Argument-form pcall everywhere below (pcall(f, ...)): a function expression
-- with upvalues allocates a new closure on every evaluation in PUC-Lua 5.1.
local function playerLevel()
    local ok, v = pcall(UnitLevel, "player")
    return ok and tonumber(v) or nil
end

local function field(t, k) return t[k] end

-- UnitReaction(unit, "player"): 1-3 hostile shades, 4 neutral, 5-8 friendly.
-- `hostile` is UnitCanAttack (objects.lua handlers.hostile), TRUE for an
-- attackable neutral mob, so it alone rings every yellow mob in the zone.
-- Threshold matches recovery.lua _liveHostilesNear: > 3 is not hostile;
-- unfriendly (3) still aggroes. Measured live on classic: "Mangy Wolf
-- hostile=true reaction=2". A nil or unreadable reaction is a question, not
-- a neutral answer -- the ring stays.
local function notHostileByReaction(u)
    local okR, rv = pcall(field, u, "reaction")
    if not okR then return false end
    local n
    if AA.UnwrapNum then
        local okU, v = pcall(AA.UnwrapNum, rv)
        n = okU and v or nil
    elseif type(rv) == "number" then
        n = rv
    end
    return type(n) == "number" and n > 3
end

-- Owner, 2026-10-06: "when we are in combat with an enemy, we dont need a
-- ring". A mob that is already fighting has no proximity aggro left to warn
-- about. Read as the mob's OWN combat flag, not "is it targeting me": mob
-- targets are unreadable on classic_beta (client-api.md [CBAPI-27]), so a
-- target test would never drop a ring there. It also drops a mob fighting
-- someone else, which is equally not going to aggro on proximity. Only a
-- plain true drops the ring -- nil or a throw is a question, and it stays.
local function inCombat(u)
    local ok, v = pcall(field, u, "combat")
    if not ok then return false end
    if AA.Unwrap then
        local okU, plain = pcall(AA.Unwrap, v)
        if not okU then return false end
        v = plain
    end
    return v == true
end

-- One unit -> a ring or nil. Every read is pcall'd: a despawned unit throws.
-- `withGrey` (Aggro:Mobs' scan): a GREY mob is answered too, flagged
-- grey = true, instead of dropped -- see Aggro:Mobs for why. Without it the
-- answer is what it always was: a grey mob has no ring.
-- Live probe owed: game not running (Task 2 Step 1 timed out). The UnitLevel-on-
-- pointer fallback below is harmless when u.level reads, needed if it does not.
function Aggro._readUnit(u, pLevel, withGrey)
    local ring
    pcall(function()
        if u.hostile ~= true or u.dead == true then return end
        -- A PLAYER'S PET HAS NO RING (classic; owner, 2026-11-10): its danger depends on its
        -- owner's PvP flag, which does not read -- unknown is no ring, never a detour.
        local TPl = AA.TargetPlayers
        if TPl and TPl.NoRing and TPl.NoRing(u) == true then return end
        if notHostileByReaction(u) then return end
        if inCombat(u) then return end
        -- Kept although classic reads creatureType "None": retail answers it.
        if u.creatureType == "Critter" then return end
        local x, y, z = u.position()
        if type(x) ~= "number" or type(y) ~= "number" then return end
        local lvl = tonumber(u.level)
        if not lvl and u.pointer and UnitLevel then
            local okL, v = pcall(UnitLevel, u.pointer)
            lvl = okL and tonumber(v) or nil
        end
        -- NO LEVEL CAP. Owner, 2026-10-08: "the bug about agro rings not being
        -- avoided ... its because of the level cap we said for agro rings ...
        -- remove that cap and just use all levels". A grey mob used to get no
        -- ring at all (answer B, 2026-10-05), so nothing drew, nothing was
        -- routed round, and the bot walked through low-level camps that still
        -- aggro at short range. Every hostile mob now has a ring; a low one is
        -- simply SMALL (Aggro.Radius, floor 5 yd). Aggro.GREY_CAP = true puts
        -- the old rule back. `grey` stays a flag nothing sets while it is off,
        -- which makes Rings and Mobs the same list.
        local grey = Aggro.GREY_CAP == true and Aggro.IsGrey(lvl, pLevel) or false
        if grey and not withGrey then return end
        -- The guid LAUNDERED, like every other reader's (AA.Threat's attacker
        -- set, the quest engine's candidates): a ring is matched to "is this
        -- the target / is this already fighting us" by this string, and a raw
        -- value that did not compare equal would make every target count
        -- itself as its own company.
        local guid = u.guid
        if AA.Unwrap then
            local okG, plain = pcall(AA.Unwrap, guid)
            if okG then guid = plain end
        end
        -- UnitClassification through the object (objects.lua handlers.
        -- classification; live 2026-10-20: "Dire Mottled Boar=normal/string").
        -- `cls` is the plain string, or nil when it would not read -- a
        -- question, which Navigation's "Elites only" mode answers as "not
        -- elite" and says so once.
        local cls
        local okC, rawC = pcall(field, u, "classification")
        if okC then
            if AA.Unwrap then
                local okU, plain = pcall(AA.Unwrap, rawC)
                rawC = okU and plain or nil
            end
            if type(rawC) == "string" then cls = rawC end
        end
        ring = { guid = guid, name = u.name, x = x, y = y, z = z or 0,
                 level = lvl, elite = ELITE[cls] == true, cls = cls,
                 r = Aggro.Radius(lvl, pLevel) }
        -- The unit itself, for the DRAWING only (see _drawFrame): the ring is
        -- drawn where the mob is THIS FRAME, not where the 5 Hz scan left it.
        ring.unit = u
        if grey then ring.grey = true end
    end)
    return ring
end

-- ONE SCAN, TWO LISTS, ONE CACHE ENTRY PER RANGE.
--
--   rings  hostile, living, not fighting, NOT GREY: what is drawn and what is
--          walked around. Aggro:Rings.
--   mobs   the same PLUS the grey ones, each flagged grey = true: what a pull
--          is sized from. Aggro:Mobs. The non-grey entries are the very same
--          tables as in `rings`.
--
-- ONE ENTRY PER RANGE. The drawing asks for 60 yd every frame and the route
-- look-ahead (navigation.lua) for 100 yd at 5 Hz; a single slot keyed on the
-- last range made each evict the other, so every look-ahead tick cost two
-- scans of the unit list instead of one.
--
-- `readable`: was this a READING? An empty list means "nobody about" only
-- when we could look. With no object manager, no player position or a failed
-- list read it means "could not look", and a caller deciding something on it
-- (aa/systems/pull_control.lua -- is this pull 1? may we Charge?) must treat
-- that as unknown, never as clear. Review, 2026-10-08. The drawing ignores
-- it: nothing to draw is nothing to draw.
local function scan(range)
    local now = Aggro._clock()
    local all = Aggro._cache
    local c = type(all) == "table" and all[range] or nil
    if c and (now - c.at) < CACHE_SECS then return c end
    local rings, mobs, readable = {}, {}, false
    local OM = AA.ObjectManager
    local okP, px, py = pcall(Host.ObjectPosition, "player")
    if OM and OM.List and okP and type(px) == "number" and type(py) == "number" then
        local pl = playerLevel()
        local ok, units = pcall(OM.List, OM, "units")
        readable = (ok and type(units) == "table") and true or false
        for _, u in ipairs(ok and units or {}) do
            local g = Aggro._readUnit(u, pl, true)
            if g then
                local dx, dy = g.x - px, g.y - py
                local d2 = dx * dx + dy * dy
                if d2 <= range * range then
                    mobs[#mobs + 1] = g
                    if not g.grey then
                        -- Colour once per rebuild (5 Hz), never per frame.
                        g.color = Aggro._color(g, d2 ^ 0.5)
                        rings[#rings + 1] = g
                    end
                end
            end
        end
    end
    if type(all) ~= "table" then all = {}; Aggro._cache = all end
    c = { at = now, rings = rings, mobs = mobs, readable = readable }
    all[range] = c
    return c
end

-- The aggro rings: never a grey mob. Second return: was it a reading?
function Aggro:Rings(range)
    local c = scan(range or 60)
    return c.rings, c.readable
end

-- EVERY hostile, living, not-fighting mob -- the grey ones too, flagged
-- grey = true -- as { guid, name, x, y, z, level, elite, r, grey }. Second
-- return as Rings': was it a reading?
--
-- FOR PULL SIZING ONLY (aa/systems/pull_control.lua). A grey mob does not
-- aggro from range, so it has no ring to draw or to walk around -- and it
-- JOINS WHEN ITS PACK-MATE IS PULLED. Live, 2026-10-08 16:24, a level 18
-- warrior: the Den Mother (19) stood with four Thistle Cubs (9-10, grey at
-- 18). The ring list held one mob, the pull was sized 1, Charge was allowed,
-- and five were on the character six seconds later; it died. Anything that
-- DRAWS or AVOIDS must keep asking Rings: an `r` on a grey entry is the ring
-- it would have had, not one it has.
function Aggro:Mobs(range)
    local c = scan(range or 60)
    return c.mobs, c.readable
end

-- Red, fading with distance so a camp at 50 yd does not paint the screen; an
-- elite is a darker, more opaque red.
function Aggro._color(ring, dist)
    local fade = 1 - math.min(math.max((dist or 0) / 60, 0), 1) * 0.7
    if ring.elite then return { r = 0.6, g = 0, b = 0, a = 0.9 * fade } end
    return { r = 1, g = 0.15, b = 0.15, a = 0.7 * fade }
end

-- TEXTURE FIRST, SEGMENTS WHEN IT REFUSES. Owner, 2026-10-06: "can we use the
-- new texture drawing rather than this style of drawing". Draw.ring is one
-- outline texture per mob (WorldDraw:Ring) -- no disc, so a camp does not stack
-- into a red sheet the way Draw.marker did.
--
-- The N-segment ring below is kept as the fallback, not as dead code: the
-- texture path gives up when ANY rim point fails to project, so a big ring
-- vanishes exactly when the player stands near or inside it -- the one moment
-- it matters most. Segments clip instead, so that ring is drawn with them.
-- Unit-circle tables are built once at load; nothing below allocates per frame.
local function unitCircle(n)
    local cs, sn = {}, {}
    for k = 1, n do
        local t = 2 * math.pi * (k - 1) / n
        cs[k], sn[k] = math.cos(t), math.sin(t)
    end
    return { n = n, cos = cs, sin = sn }
end
local CIRCLE_BIG, CIRCLE_SMALL = unitCircle(32), unitCircle(20)   -- r >= 10 / below
local SCRATCH_A, SCRATCH_B = { x = 0, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }
local SCRATCH_C = { x = 0, y = 0, z = 0 }
local SCRATCH_T = { x = 0, y = 0, z = 0 }
local DEFAULT_COLOR = { r = 1, g = 0.15, b = 0.15, a = 0.7 }
local warnedNoLine = false

local function livePos(u) return u.position() end

-- === THE RING LIES ON THE TERRAIN (owner, 2026-11-19: "can we have the ring on the terrain, rather than just circle
-- floating", both flavours) ============================================
--
-- The textured ring is ONE flat quad at the mob's height, so on a slope half of it floats in the air or sinks into the
-- hill. The ring is now drawn as the same N segments the fallback always used, but each rim point carries the GROUND
-- height under it. Terrain does not change, so the heights are cached by ring cell (centre rounded to RIM_CELL yd, and
-- the radius): a standing mob costs nothing after the first frames, and the probes (MapTravel.GroundZNear, a few
-- TraceLines each) are spent RIM_BUDGET points per frame in total, the rest of the rim staying at the mob's own
-- height until its turn. A probe that answers more than RIM_MAX_DZ off the mob's height is a cave roof or a floor
-- below, not the ground it stands on, and is ignored. No TraceLine -> the textured ring as before.
local RIM_CELL, RIM_BUDGET, RIM_MAX_DZ, RIM_CAP = 2, 4, 8, 64
local rimCache, rimCount, rimLeft = {}, 0, RIM_BUDGET

-- The heights of the n rim points for the ring at (cx, cy, cz) of radius r: an array of n numbers, each the ground
-- height under that point, or cz where it is not known yet. `probe(x, y, refZ)` -> z|nil. Spends from rimLeft.
function Aggro._rimZ(cx, cy, cz, r, n, cs, sn, probe)
    local key = math.floor(cx / RIM_CELL + 0.5) .. "," .. math.floor(cy / RIM_CELL + 0.5) .. "," .. math.floor(r + 0.5)
    local e = rimCache[key]
    if not e then
        if rimCount >= RIM_CAP then rimCache, rimCount = {}, 0 end
        e = { z = {}, next = 1, n = n }
        for k = 1, n do e.z[k] = cz end
        rimCache[key], rimCount = e, rimCount + 1
    end
    -- the cached heights are the ground at the CELL's centre ring; a ring that stands a little off it is close enough
    while rimLeft > 0 and e.next <= n and type(probe) == "function" do
        local k = e.next
        e.next = k + 1
        local z = probe(cx + r * cs[k], cy + r * sn[k], cz)
        rimLeft = rimLeft - 1
        if type(z) == "number" and math.abs(z - cz) <= RIM_MAX_DZ then e.z[k] = z end
    end
    return e.z
end

function Aggro._rimReset() rimCache, rimCount, rimLeft = {}, 0, RIM_BUDGET end
function Aggro._rimBudget(n) rimLeft = n end

local function groundProbe()
    local MT = AA.MapTravel
    local TL = AA.Host and AA.Host.TraceLine
    if not (MT and MT.GroundZNear and type(TL) == "function") then return nil end
    return MT.GroundZNear
end

function Aggro._drawFrame()
    if AA.running ~= true then return end
    if not (AA.Config and AA.Config:Get("combat.aggro_rings", true)) then return end
    local Nav = AA.Navigation
    local Draw = Nav and Nav.Draw
    local line = Draw and Draw.line
    if not line then
        if not warnedNoLine then
            warnedNoLine = true
            if AA.Log and AA.Log.Debug then
                AA.Log:Debug("Aggro", "AA.Navigation.Draw.line unavailable, aggro rings not drawn.")
            end
        end
        return
    end
    local ring = Draw.ring
    local text = Draw.text
    local rings = Aggro:Rings(60)
    rimLeft = RIM_BUDGET
    local probe = groundProbe()
    local a, b, c, t = SCRATCH_A, SCRATCH_B, SCRATCH_C, SCRATCH_T
    -- Where we stand, once per frame, for the labels. Unreadable -> no labels.
    local ppx, ppy
    if text and #rings > 0 then
        local okP, x, y = pcall(Host.ObjectPosition, "player")
        if okP and type(x) == "number" and type(y) == "number" then ppx, ppy = x, y end
    end
    for i = 1, #rings do
        local g = rings[i]
        local cx, cy, cz, r = g.x, g.y, g.z or 0, g.r
        -- LIVE POSITION, PER FRAME. Owner, 2026-10-09: "make the aggro ring
        -- texture move more smoothly with the enemies". The list is rebuilt at
        -- 5 Hz, so a walking mob's ring hopped five times a second. One guarded
        -- position read per ring per frame; a unit that has gone (the read
        -- throws or answers nothing) keeps the scan's position until the next
        -- rebuild drops it. g.x / g.y are NOT written: routing and pull sizing
        -- keep reading one consistent snapshot.
        local u = g.unit
        if u ~= nil then
            local okP, lx, ly, lz = pcall(livePos, u)
            if okP and type(lx) == "number" and type(ly) == "number" then
                cx, cy = lx, ly
                if type(lz) == "number" then cz = lz end
            end
        end
        local color = g.color or DEFAULT_COLOR
        -- NAME AND LEVEL, on the ring's edge nearest us. Owner, 2026-10-09:
        -- "on the aggro ring, can we also add the enemies name, and level".
        -- On the edge rather than on the mob, where the nameplate already is.
        -- The string is built once per ring (g.label), never per frame.
        if text and ppx then
            local label = g.label
            if label == nil then
                label = tostring(g.name or "?") .. "  " .. (g.level and tostring(g.level) or "??")
                g.label = label
            end
            local dx, dy = ppx - cx, ppy - cy
            local d = (dx * dx + dy * dy) ^ 0.5
            if d > 0.01 then
                t.x, t.y, t.z = cx + dx / d * r, cy + dy / d * r, cz
                pcall(text, t, label, color)
            end
        end
        c.x, c.y, c.z = cx, cy, cz
        -- `why == "hidden"`: the whole ring is behind a character or the world
        -- (Draw.ring), so there is nothing to draw -- not even the segments.
        -- A ring only PARTLY behind one answers plain false, and the segments
        -- below are each cut where the character stands (WorldDraw:Line).
        local drew, why = false, nil
        -- With a ground probe the ring is ALWAYS the draped segments (the textured quad is flat); without one it is
        -- the textured ring first and the flat segments when that refuses, as before.
        if ring and not probe then drew, why = ring(c, r, color, g.elite) end
        if drew ~= true and why ~= "hidden" then
            local circ = r >= 10 and CIRCLE_BIG or CIRCLE_SMALL
            local n, cs, sn = circ.n, circ.cos, circ.sin
            local width = g.elite and 3 or 2
            local zs = probe and Aggro._rimZ(cx, cy, cz, r, n, cs, sn, probe) or nil
            for k = 1, n do
                local k2 = k < n and k + 1 or 1
                a.x, a.y = cx + r * cs[k], cy + r * sn[k]
                b.x, b.y = cx + r * cs[k2], cy + r * sn[k2]
                if zs then a.z, b.z = zs[k], zs[k2] else a.z, b.z = cz, cz end
                line(a, b, color, width)
            end
        end
    end
end

function Aggro:Init()
    if AA.Navigation and AA.Navigation.AddDrawHook then
        AA.Navigation:AddDrawHook("aa_aggro_rings", Aggro._drawFrame)
    end
end

Aggro:Init()

return Aggro
