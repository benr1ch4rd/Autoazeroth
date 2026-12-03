-- aa/systems/quest_mover.lua
-- The questing movement brain. Travel (AANav via AA.Navigation) + position for the
-- kill (melee routes via AANav to `glue` range then Steering:Chase for the last
-- few yards, or ranged get-within-CAST_RANGE).
-- Reuses the existing Navigation router + Steering actuator + BotMove:Archetype;
-- deliberately excludes all PvP/arena/CC positioning. Spec:
-- docs/superpowers/specs/2026-08-27-data-driven-questing-design.md sec 4.
local Host, AA = ...

local QuestMover = { name = "QuestMover" }

local CFG = "quest.move."
local DEF = { stick = 3, castRange = 30, interact = 5, repath = 1.5, glue = 8 }
local function cfg(key) return AA.Config:Get(CFG .. key, DEF[key]) end
QuestMover.STICK_DIST     = DEF.stick
QuestMover.CAST_RANGE     = DEF.castRange
QuestMover.INTERACT_RANGE = DEF.interact
QuestMover.REPATH_INTERVAL = DEF.repath

-- Classes that are ranged even before a spec exists. A low-level char (no spec
-- until 10) has no GetSpecialization, so BotMove:Archetype() returns nil and the
-- spec-role path cannot tell melee from ranged -- fall back to class. (Hunter is
-- ranged for BM/MM; Survival is melee but only reachable at 10+, where the spec
-- archetype resolves and wins below.)
local RANGED_CLASSES = { HUNTER = true, MAGE = true, WARLOCK = true, PRIEST = true, EVOKER = true }

-- Pure: positioning mode. CASTER holds at range. A known melee/tank/healer spec
-- closes to melee (owner: get near, the rotation does the rest, mobs come to us).
-- With NO spec yet (archetype nil, low level) the class decides -- so a level-1
-- hunter is ranged, not wrongly meleed. Spec wins over class when it is known.
--
-- DRUID (classic only; the caller passes `form` only there): the leveling rotation's
-- Auto form fights as a caster (Wrath / Moonfire / Entangling Roots) and only
-- shifts to bear/cat when mana is low, so a druid is ranged exactly while
-- GetShapeshiftForm() == 0. Any other form is melee; an unreadable form (nil) is
-- a question, not a yes, so it stays melee (the old behaviour).
function QuestMover._mode(archetype, class, form)
    if class == "DRUID" and form ~= nil then
        return (form == 0) and "ranged" or "melee"
    end
    if archetype == "CASTER" then return "ranged" end
    if archetype == "MELEE" or archetype == "TANK" or archetype == "HEALER" then return "melee" end
    if class and RANGED_CLASSES[class] then return "ranged" end
    return "melee"
end

-- Pure anti-spam gate: only (re)issue a nav route when the destination really moved
-- or when we are genuinely stalled (not navigating) and the repath interval has
-- elapsed. now/isNavigating are injected. The caller updates state.lastDest/lastAt
-- when this returns true. Stops the V1 100-sessions/sec freeze (spec failure-mode d).
local MOVED = 2       -- yards; a smaller nudge is not a real destination change
function QuestMover._shouldReissue(state, dest, now, isNavigating)
    local ld = state.lastDest
    if not ld then return true end
    local dx, dy, dz = dest.x - ld.x, dest.y - ld.y, dest.z - ld.z
    if math.sqrt(dx * dx + dy * dy + dz * dz) > MOVED then return true end
    if not isNavigating and (now - (state.lastAt or 0)) >= QuestMover.REPATH_INTERVAL then
        return true
    end
    return false
end

-- === LIVE TRAVEL LAYER (verified in game) ================================
-- The clock: no AA.Time in this build, GetTime() is the engine's own base too
-- (engine_host.lua:1176 LN.time = GetTime()).
local function now() return GetTime() end

-- Travel to a world point via AANav (AA.Navigation routes; we never straight-line).
-- Throttled through _shouldReissue so we never restart the route every tick -- the
-- V1 100-sessions/sec freeze. pos = {x,y,z[,mapId]}; mapId present -> cross-map.
-- arriveRange decides "arrived". Returns the status string.
function QuestMover:TravelTo(pos, arriveRange)
    arriveRange = arriveRange or cfg("interact")
    local nav = AA.Navigation
    if not (nav and pos and pos.x) then return self._status or "idle" end
    self._travel = self._travel or {}
    local st = self._travel
    local navigating = (nav.IsNavigating and nav:IsNavigating()) and true or false
    if QuestMover._shouldReissue(st, pos, now(), navigating) then
        st.lastDest, st.lastAt = { x = pos.x, y = pos.y, z = pos.z }, now()
        self._status = "traveling"
        AA.Log:Debug("QuestMover", "travel: -> %.0f,%.0f,%.0f arrive<=%.1f%s",
            pos.x, pos.y, pos.z or 0, arriveRange, pos.mapId and (" map " .. tostring(pos.mapId)) or "")
        -- Nav fires the callback on FAILURE too (cb(success, why)); only flip to
        -- arrived on a real success, else stay traveling -- the distance backstop
        -- below and the repath throttle recover a dropped/failed route.
        if pos.mapId and nav.WorldMoveTo then
            pcall(function() nav:WorldMoveTo(pos.x, pos.y, pos.z, pos.mapId, function(okc) if okc then self._status = "arrived" end end) end)
        else
            pcall(function() nav:MoveTo(pos.x, pos.y, pos.z, function(okc) if okc then self._status = "arrived" end end) end)
        end
    end
    -- Arrival by distance too, in case the callback is missed.
    local px, py, pz = Host.ObjectPosition("player")
    if px then
        local dx, dy, dz = px - pos.x, py - pos.y, pz - pos.z
        local dd = math.sqrt(dx * dx + dy * dy + dz * dz)
        if dd <= arriveRange and self._status ~= "arrived" then
            AA.Log:Debug("QuestMover", "travel: arrived (%.1fyd <= %.1f)", dd, arriveRange)
        end
        if dd <= arriveRange then self._status = "arrived" end
    end
    return self._status
end

function QuestMover:Status() return self._status or "idle" end

-- Stop is what aa/core/halt.lua's mover list calls. Clears our intent AND stops the
-- actuators we drive (Steering) and the router (Navigation) -- halt also stops
-- those directly, but clearing our own state stops us re-issuing on the next tick.
function QuestMover:Stop()
    self._travel = nil
    self._status = "idle"
    if AA.Steering then
        pcall(function() AA.Steering:StopChase() end)
        -- ranged Engage sets HoldFacing; Steering:Stop clears chase/keys but NOT the
        -- face goal, so without this the char keeps turning + wiggling at 50Hz after
        -- a halt -- the exact residual motion the halt mover-list exists to prevent.
        pcall(function() AA.Steering:StopFacing() end)
        pcall(function() AA.Steering:Stop() end)
    end
    if AA.Navigation and AA.Navigation.Stop then pcall(function() AA.Navigation:Stop() end) end
end

function QuestMover:Init()
    -- Halt integration is a static entry in aa/core/halt.lua's mover list (that
    -- file uses a hardcoded list, not a RegisterMover API). Nothing to do here but
    -- announce readiness; QuestMover:Stop() is what the list calls.
    AA.Log:Debug("QuestMover", "ready")
end

-- The live player's positioning mode, "melee" or "ranged": _mode fed from the
-- client. Shared with quest_engine.lua, which picks its kill approach range by it.
function QuestMover:Mode()
    local class
    local cok, c = pcall(function() local _, t = UnitClass("player"); return AA.Unwrap and AA.Unwrap(t) or t end)
    if cok then class = c end
    -- Only trust the spec archetype when a REAL spec exists. A low-level char has
    -- no chosen spec: GetSpecialization() returns the "initial spec" sentinel (5 on
    -- this build), which is > GetNumSpecializations(), and BotMove:Archetype() then
    -- defaults to MELEE regardless of class. Treat only 1..GetNumSpecializations()
    -- as real; otherwise pass nil and let _mode fall back to class (hunter->ranged).
    local arch
    pcall(function()
        local s = GetSpecialization and AA.UnwrapNum(GetSpecialization())
        local n = (GetNumSpecializations and AA.UnwrapNum(GetNumSpecializations())) or 4
        if s and s >= 1 and s <= n then arch = AA.BotMove and AA.BotMove:Archetype() end
    end)
    local form
    if class == "DRUID" then
        local classic = false
        pcall(function() classic = AA.Flavour ~= nil and AA.Flavour:IsClassic() == true end)
        if classic then
            pcall(function()
                local f = GetShapeshiftForm and AA.UnwrapNum(GetShapeshiftForm())
                if type(f) == "number" then form = f end
            end)
        end
    end
    return QuestMover._mode(arch, class, form)
end

-- Position for the kill, gated by spec role. Melee: route in from range, then hand
-- to Steering:Chase glue at stick distance (Steering wiggles in range -- the jiggle);
-- no behind-walk. Ranged: get within cast range + LoS and stop (owner: no active
-- maintenance, mobs close the gap). Distances read via cfg() so a Settings override
-- applies live. Chase is glue for the last few yards ONLY -- a far mob routes via
-- TravelTo first. dest to TravelTo is always a {x,y,z} table (never a bare unit).
function QuestMover:Engage(unit)
    if not unit then return "idle" end
    local mode = self:Mode()
    local ok, ux, uy, uz = pcall(function() return unit.position() end)
    if not (ok and ux) then return "positioning" end
    -- native two-position distance (reliable; the object .distance field can read
    -- slightly negative when overlapping).
    local d = 999
    local px, py, pz = Host.ObjectPosition("player")
    if px then local dx, dy, dz = px - ux, py - uy, pz - uz; d = math.sqrt(dx * dx + dy * dy + dz * dz) end
    local stick = cfg("stick")
    local castR = cfg("castRange")

    if mode == "melee" then
        -- === ROUTE UNTIL GLUE RANGE, THEN CHASE =========================
        --
        -- This used to hand over to Chase as soon as the mob was inside
        -- castRange -- THIRTY YARDS -- so the last 30 yd of every melee
        -- approach was driven by a follower with no corridor. Owner,
        -- 2026-09-24: "if we have to PATH somehwere AT ALL, we must use the
        -- full navigation and steering modules".
        --
        -- That is the charter rule, and Chase is not pathing. Steering's own
        -- chase tick says so: under EZNav "Steering:MoveTo produces no
        -- waypoints, so we drive straight at the goal", and what it has
        -- instead is a REACTIVE deflection -- one LoS ray, then a fan scan for
        -- the nearest open bearing. That deflects around a pillar; it does not
        -- route around a building. Thirty yards of it is the same shape as the
        -- petbattle _closeGap defect CLAUDE.md records, where every approach
        -- "fell through to AA.Steering:MoveTo and straight-lined into a
        -- building for hours".
        --
        -- So the handoff drops to `glue` (8 yd): far enough that Chase still
        -- owns the twitchy last few yards against a MOVING target -- which is
        -- what it is for, and what AANav cannot do at 50 Hz -- and short
        -- enough that it can no longer substitute for a route.
        --
        -- It is a cfg key, not a constant, because the right glue radius is a
        -- judgement about mob movement speed, and the panel can now move it.
        local glue = cfg("glue")
        AA.Log:Debug("QuestMover", "engage melee: %.0fyd (glue %.0f, stick %.0f) -> %s",
            d, glue, stick, (d > glue) and "AANav route" or "chase glue")
        -- 2026-10-05 (owner: chasing runners through AANav is "too slow"): past
        -- glue range, still drive straight when Lidar:ChaseClear says the line is
        -- open (<= 25 yd, same level, ankle + chest traces clear). Anything in
        -- the way is still an AANav route, so the 2026-09-24 rule holds.
        local straight = d > glue and AA.Lidar and AA.Lidar.ChaseClear and px
            and AA.Lidar:ChaseClear(px, py, pz, ux, uy, uz, 25)
        if d > glue and not straight then
            return (self:TravelTo({ x = ux, y = uy, z = uz }, stick) == "arrived") and "in_range" or "positioning"
        end
        if AA.Steering then pcall(function() AA.Steering:Chase(ux, uy, uz, stick) end) end
        return (d <= stick + 2) and "in_range" or "positioning"
    else -- ranged
        local inRange = d <= castR
        local losBlocked = false
        if inRange and AA.Lidar and AA.Lidar.LosBlocked and px then
            losBlocked = AA.Lidar:LosBlocked(px, py, pz, ux, uy, uz) and true or false
            if losBlocked then inRange = false end
        end
        AA.Log:Debug("QuestMover", "engage ranged: %.0fyd (cast %.0f) losBlocked=%s -> %s",
            d, castR, tostring(losBlocked), inRange and "hold + face" or "AANav route")
        if inRange then
            if AA.Steering then
                pcall(function() AA.Steering:StopChase() end)
                pcall(function() AA.Steering:HoldFacing(ux, uy) end)
            end
            self._status = "idle"
            return "in_range"
        end
        -- Out of cast range: a mob within a clear straight line (a runner) is
        -- chased on its live position; otherwise route. See the melee branch.
        if not losBlocked and AA.Lidar and AA.Lidar.ChaseClear and px and AA.Steering
            and AA.Lidar:ChaseClear(px, py, pz, ux, uy, uz, castR + 15) then
            pcall(function() AA.Steering:Chase(ux, uy, uz, castR - 3) end)
            return "positioning"
        end
        return (self:TravelTo({ x = ux, y = uy, z = uz }, castR - 3) == "arrived") and "in_range" or "positioning"
    end
end

AA.QuestMover = QuestMover
return QuestMover
