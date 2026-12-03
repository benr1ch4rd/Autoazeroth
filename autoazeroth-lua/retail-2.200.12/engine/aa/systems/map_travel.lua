-- aa/systems/map_travel.lua -- click the world map, walk there.
--
-- Owner: "setup an agent for map click to world travel, this will be super
-- helpful in classic".
--
-- === WHAT THIS DOES AND DELIBERATELY DOES NOT DO ========================
--
-- It turns a MAP CLICK into a world destination and hands that destination to
-- aa/systems/travel.lua. It does NOT path, steer, or move anything itself.
--
-- The charter rule is "AANav does ALL pathing" (MD/CLAUDE.md), and Travel
-- already owns the route/steer/arrive machinery. A second walker here would be
-- a straight-line mover racing the real one -- which is the specific failure
-- this project has history with.
--
-- === THE THREE THINGS THAT MAKE THIS NON-OBVIOUS ========================
--
-- All measured live on Classic Beta 1.60.1.69913, MARKER=MAPTRAVEL3/4/5/6/7.
--
-- 1. TWO ID SPACES, and they are not interchangeable.
--
--    C_Map speaks uiMapID -- Elwynn Forest is 1429. Travel:GoToPoint compares
--    opts.mapId against Travel:PlayerMapID(), which reads GetMapID() /
--    GetInstanceInfo and answers the WORLD map id -- Eastern Kingdoms is 0.
--    Passing a uiMapID where a world id is expected reads as "you are on map 0,
--    that is on map 1429" and refuses every single click.
--
--    The bridge is free: GetWorldPosFromMapPos returns the continent id FIRST,
--    and that value IS the world map id. Measured: uiMap 1429 -> continent 0,
--    Travel:PlayerMapID() 0.
--
-- 2. GetWorldPosFromMapPos RETURNS TWO VALUES, continent then position.
--
--        local continentID, worldPos = C_Map.GetWorldPosFromMapPos(uiMap, pt)
--
--    Capturing one silently gets the continent id and never the position. A
--    sibling agent lost time to exactly this today. The position is a vector
--    object, not a table -- it needs :GetXY().
--
--    Accuracy is not in question: the player's own map position round-tripped
--    to -9473.18, 37.19, matching ObjectPosition to two decimals.
--
-- 3. THERE IS NO Z. The conversion is 2D, and Travel needs all three.
--
--    Z comes from a TraceLine ground probe -- see groundZ below, which is the
--    fiddliest part of this file and the part most likely to be "simplified"
--    into something wrong.
local Host, AA = ...
-- These natives are on AA.Native, not on the real _G (boot.lua). Resolved at call time,
-- so an absent one behaves as before: issecretvalue -> false, the others raise.
local function secretunwrap(...)
    local f = (AA and AA.Native and AA.Native.secretunwrap) or (AA and AA.Host and AA.Host.secretunwrap)
    return f(...)
end
local function issecretvalue(...)
    local f = (AA and AA.Native and AA.Native.issecretvalue) or (AA and AA.Host and AA.Host.issecretvalue)
    if f then return f(...) end
    return false
end

local MapTravel = {}

-- === LAUNDERING =========================================================
--
-- A secret value reads fine and throws on ARITHMETIC or COMPARISON, and cannot
-- be used as a table key. Cheap here, and the alternative is a crash in a
-- coordinate calculation that looks like a maths bug.
local function clean(v)
    if issecretvalue and issecretvalue(v) then return secretunwrap(v) end
    return v
end

local function num(v)
    local u = clean(v)
    return type(u) == "number" and u or nil
end

-- === GROUND HEIGHT ======================================================
--
-- TraceLine(x, y, topZ, x, y, botZ, flags) returns the HIT POINT as three
-- values (x, y, z) -- so through pcall the hit z is the FOURTH result. Flags
-- 0x111 is the solid walkable surface (aa/systems/nav_api.lua, measured
-- 2026-09-01).
--
-- === WHY THIS DESCENDS IN STEPS RATHER THAN TRACING ONCE ================
--
-- A single trace from high up returns the FIRST thing it meets, which under a
-- roof or a tree is the roof or the tree. MEASURED standing in Goldshire, true
-- ground 58.69:
--
--     start +1    -> 58.69   correct
--     start +5    -> 63.00   a floor above
--     start +20   -> 75.11   the inn roof, 16yd out
--     start +100  -> 75.11   likewise
--
-- In the open it does not matter -- a point 40yd away answered 57.09 from
-- +5, +50, +500 and +1000 alike. But a map click lands anywhere, and a
-- destination 16yd in the air is one AANav will either refuse or snap
-- somewhere surprising.
--
-- So: trace, then restart just below whatever was hit, and repeat. Each pass
-- steps through one layer, and the answer converges on the lowest solid
-- surface. Measured at the player, the descent returns 57.68 from +20, +100
-- and +500 alike -- roughly a yard under the character origin, which is what
-- standing on a floor looks like.
local GROUND_FLAGS = 0x111
local DESCEND_STEPS = 8      -- layers to step through before giving up
local DESCEND_EPS   = 0.05   -- two hits this close together means we converged
local DESCEND_DROP  = 0.5    -- restart this far below the last hit
local FLOOR_Z       = -500   -- deeper than any world geometry

-- === THE CEILING IS AN ABSOLUTE WORLD Z, AND 1000 IS NOT ABOVE THE WORLD ===
--
-- Resolve used to call GroundZ(wx, wy, 1000), and `startZ` is an ABSOLUTE z --
-- not a height above the click. Anywhere the terrain sits above z = 1000 the
-- trace therefore STARTED UNDERGROUND and traced further down, hit nothing, and
-- Resolve refused the click with "could not find the ground at that point" --
-- before Travel or AANav was called at all, which is why the nav server showed
-- no request.
--
-- MEASURED 2026-09-26, owner standing in Teldrassil / Shadowglen at z = 1326.4:
--
--     GroundZ(startZ=1000)  -> nil          <- what Resolve called
--     GroundZ(startZ=1326)  -> nil
--     GroundZ(startZ=1400)  -> 1326.3743    <- works
--     TraceLine from z=1000 down to -500 -> nil
--     TraceLine from z=1400 down to -500 -> 1326.3743
--
-- Teldrassil is a tree you climb, so this broke map-click travel outright in
-- Teldrassil and Darnassus, and by the same arithmetic in Winterspring, Hyjal,
-- Blackrock Spire, the Un'Goro rim and the Thousand Needles tops.
--
-- 10000 is verified, not guessed. At a second position (z = 94.2) the descent
-- answered 59.4569 from 1400, 2000, 5000, 10000 and 50000 ALIKE, and agreed
-- with the old 1000 to four decimal places wherever 1000 worked -- so raising
-- the ceiling changes no answer it used to get right. A longer ray costs one
-- more descent layer at worst, and DESCEND_STEPS already allows eight.
--
-- The symmetry with FLOOR_Z is the point: that is "deeper than any world
-- geometry" and this is its opposite. Neither may be a height above anything.
local CEILING_Z     = 10000  -- higher than any world geometry (see above)

-- `startZ` is OPTIONAL and defaults to CEILING_Z. It is an ABSOLUTE world z, and
-- callers kept getting that wrong by passing a number that felt "high" -- see the
-- note on CEILING_Z. Passing it explicitly is still supported for the tests.
function MapTravel.GroundZ(x, y, startZ)
    x, y = num(x), num(y)
    startZ = num(startZ) or CEILING_Z
    if not (x and y) then return nil end
    if type(AA.Host.TraceLine) ~= "function" then return nil end

    local top, last = startZ, nil
    for _ = 1, DESCEND_STEPS do
        local ok, _hx, _hy, hz = pcall(AA.Host.TraceLine, x, y, top, x, y, FLOOR_Z, GROUND_FLAGS)
        hz = ok and num(hz) or nil
        if not hz then break end
        -- Converged: this layer is the same surface as the last one.
        if last and math.abs(hz - last) < DESCEND_EPS then break end
        last = hz
        top = hz - DESCEND_DROP
    end
    return last
end

-- GroundZ answers the LOWEST layer, which is right for "where is the ground"
-- and wrong for "where is the floor I am walking to": in Stormwind the descent
-- passes the street (z ~95) and lands on the buried terrain at 59.5 (measured
-- above at "z = 94.2 ... 59.4569"). The live log on 2026-10-05 showed quest
-- travel asking AANav for (-8826.5, 640.0, 59.5) from z 94.2, 3 yd away, and
-- failing route after route. Owner: "using the lowest z value obviously isnt
-- the right way to get z".
--
-- GroundZNear keeps every layer the descent passes and answers the one closest
-- to refZ (normally the player's own z). No refZ -> the lowest, as GroundZ.
function MapTravel.GroundZNear(x, y, refZ)
    x, y, refZ = num(x), num(y), num(refZ)
    if not (x and y) then return nil end
    if type(AA.Host.TraceLine) ~= "function" then return nil end
    local top, last, best = CEILING_Z, nil, nil
    for _ = 1, DESCEND_STEPS do
        local ok, _hx, _hy, hz = pcall(AA.Host.TraceLine, x, y, top, x, y, FLOOR_Z, GROUND_FLAGS)
        hz = ok and num(hz) or nil
        if not hz then break end
        if last and math.abs(hz - last) < DESCEND_EPS then break end
        last = hz
        if refZ and (not best or math.abs(hz - refZ) < math.abs(best - refZ)) then best = hz end
        top = hz - DESCEND_DROP
    end
    if refZ then return best end
    return last
end

-- EVERY floor the descent passes at (x, y), highest first. A keep, a bridge, a
-- cave roof: one x,y, several walkable heights. nil when TraceLine is not
-- there (a question, not "no floors"); an empty table when it answered nothing.
function MapTravel.GroundLayers(x, y)
    x, y = num(x), num(y)
    if not (x and y) then return nil end
    if type(AA.Host.TraceLine) ~= "function" then return nil end
    local top, last, out = CEILING_Z, nil, {}
    for _ = 1, DESCEND_STEPS do
        local ok, _hx, _hy, hz = pcall(AA.Host.TraceLine, x, y, top, x, y, FLOOR_Z, GROUND_FLAGS)
        hz = ok and num(hz) or nil
        if not hz then break end
        if last and math.abs(hz - last) < DESCEND_EPS then break end
        last = hz
        out[#out + 1] = hz
        top = hz - DESCEND_DROP
    end
    return out
end

-- === MAP POINT -> WORLD POINT ===========================================
--
-- Returns worldMapId, x, y or nil, why. NEVER invents a coordinate: an
-- unreadable conversion is a refusal, because a made-up destination is a bot
-- walking confidently at the wrong thing.
function MapTravel.WorldFromMap(uiMapID, nx, ny)
    uiMapID, nx, ny = num(uiMapID), num(nx), num(ny)
    if not uiMapID then return nil, "no map id" end
    if not (nx and ny) then return nil, "no cursor position" end
    -- Normalised map coordinates are 0..1 by definition; anything else means
    -- the click was outside the canvas.
    if nx < 0 or nx > 1 or ny < 0 or ny > 1 then
        return nil, "click was outside the map"
    end

    local C = C_Map
    if not (C and C.GetWorldPosFromMapPos) then
        return nil, "C_Map.GetWorldPosFromMapPos unavailable"
    end

    -- Called directly the client throws "unable to find mixin or metatable
    -- (Vector2DMixin)" (classic_beta 1.26.20, issue #77: every map click and Pin
    -- Walker refused with "the map conversion threw"). Through Unlock it answers
    -- (measured live: continent 1 + a position). Unlock is the ONLY way: there
    -- is no direct fallback, so without it the click is refused.
    local unlock = AA and AA.Host and AA.Host.Unlock
    if type(unlock) ~= "function" then return nil, "Unlock unavailable" end
    local continent, wx, wy
    local ok = pcall(function()
        -- TWO RETURNS, continent FIRST. See the header.
        local cont, pos = unlock(C.GetWorldPosFromMapPos, uiMapID, { x = nx, y = ny })
        continent = num(cont)
        if type(pos) == "table" and pos.GetXY then
            local a, b = pos:GetXY()
            wx, wy = num(a), num(b)
        end
    end)
    if not ok then return nil, "the map conversion threw" end
    if not continent then return nil, "no continent for that map" end
    if not (wx and wy) then return nil, "no world position for that point" end
    return continent, wx, wy
end

-- === WORLD -> MAP, FOR DRAWING ON THE MAP ================================
--
-- The Route Recorder draws its route on the world map (2026-09-30). There is
-- no world->map API on classic_beta, so this solves the affine transform from
-- three WorldFromMap corners and inverts the 2x2 -- the same maths as the
-- gatherer's ZoneLeash (gatherer/script.lua), written once here because that
-- chunk is at PUC-Lua's 200-local ceiling. Cached per uiMap: map geometry
-- does not move.
--
-- Returns nx, ny, continent -- NOT clamped, the caller culls -- or nil, why.
MapTravel._xf = MapTravel._xf or {}
function MapTravel.MapFromWorld(uiMapID, wx, wy)
    uiMapID, wx, wy = num(uiMapID), num(wx), num(wy)
    if not (uiMapID and wx and wy) then return nil, "bad arguments" end
    local t = MapTravel._xf[uiMapID]
    if t == nil then
        local c0, x00, y00 = MapTravel.WorldFromMap(uiMapID, 0, 0)
        local _, x10, y10 = MapTravel.WorldFromMap(uiMapID, 1, 0)
        local _, x01, y01 = MapTravel.WorldFromMap(uiMapID, 0, 1)
        if c0 and num(x10) and num(x01) then
            local ax, ay = x10 - x00, y10 - y00
            local bx, by = x01 - x00, y01 - y00
            local det = ax * by - ay * bx
            if det ~= 0 then
                t = { ox = x00, oy = y00, ax = ax, ay = ay, bx = bx, by = by,
                      det = det, continent = c0 }
            end
        end
        -- false, not nil: a map that cannot be inverted is remembered as such
        -- rather than re-probed on every redraw.
        MapTravel._xf[uiMapID] = t or false
    end
    if not t then return nil, "this map cannot be converted" end
    local dx, dy = wx - t.ox, wy - t.oy
    return (dx * t.by - dy * t.bx) / t.det, (t.ax * dy - t.ay * dx) / t.det, t.continent
end

-- === ZONE NAME, FOR THE CONFIRMATION ====================================
function MapTravel.MapName(uiMapID)
    local n
    pcall(function()
        local C = C_Map
        local info = C and C.GetMapInfo and C.GetMapInfo(uiMapID)
        if type(info) == "table" then n = clean(info.name) end
    end)
    return (type(n) == "string" and n ~= "") and n or nil
end

-- === RESOLVE A CLICK ====================================================
--
-- Everything up to (but not including) actually travelling. Split out so the
-- panel can show where a click WOULD send us, and so the refusal paths are
-- testable without a game.
--
-- Returns a destination table, or nil + a reason fit to show a human.
function MapTravel:Resolve(uiMapID, nx, ny)
    local worldMap, wx, wy = MapTravel.WorldFromMap(uiMapID, nx, ny)
    if not worldMap then return nil, wx end       -- wx carries the reason

    -- CROSS-CONTINENT IS REFUSED BY TRAVEL, so refuse it HERE, with a sentence
    -- that names both places. Travel:GoToPoint would reject it anyway
    -- ("cross-continent travel is not available in V2"), but only after the
    -- click looked like it had been accepted.
    local here = AA.Travel and AA.Travel:PlayerMapID()
    if here and worldMap ~= here then
        return nil, ("that point is on map %d and you are on map %d -- "
            .. "cross-continent travel is not available"):format(worldMap, here)
    end

    -- Z. Start the descent above anything in the world so the first trace always
    -- begins in open air; the step-down handles the roofs. NO NUMBER HERE: the
    -- ceiling is CEILING_Z's business, and a literal at this call site is what
    -- put 1000 below Teldrassil's terrain and refused every click in the zone.
    local z = MapTravel.GroundZ(wx, wy)
    if not z then
        -- HONEST REFUSAL. We could hand Travel the player's own z and let
        -- AANav snap, but that is inventing a coordinate -- and when it snaps
        -- to the wrong floor of a building nobody will connect it to this.
        -- The third return is the click WITHOUT a z, so GoTo can ask the
        -- server for the real ground (see FAR CLICKS below).
        return nil, "could not find the ground at that point", {
            mapId = worldMap, uiMapID = uiMapID, x = wx, y = wy,
            zone = MapTravel.MapName(uiMapID),
        }
    end

    return {
        mapId = worldMap,
        uiMapID = uiMapID,
        x = wx, y = wy, z = z,
        zone = MapTravel.MapName(uiMapID),
    }
end

-- A one-line description of a resolved destination, for the panel and the log.
function MapTravel.Describe(dest)
    if type(dest) ~= "table" then return "nowhere" end
    return ("%s (%.0f, %.0f, %.0f)"):format(
        dest.zone or ("map " .. tostring(dest.uiMapID)),
        dest.x or 0, dest.y or 0, dest.z or 0)
end

-- === TRAVEL =============================================================
--
-- Hands off to Travel and reports what happened. The route itself, the
-- steering, the arrival and the corridor drawing are all Travel's.
-- === FAR CLICKS: THE SERVER FINDS THE GROUND ===
--
-- MEASURED 2026-10-18 on classic_beta, owner in Durotar: the client's trace
-- answers out to ~550 yd and nil from ~700 yd in every direction -- terrain
-- beyond that is not loaded. So every click further than that was refused
-- before AANav was asked. When the client sees no ground, ask the server,
-- which holds the whole map's mesh: Nav:SnapGround is the Route Recorder's
-- proven /heightmap -> /snap pair and returns a point we can stand on. The
-- server finding nothing is still an honest refusal. A newer click wins: a slow
-- answer for an older one is dropped (_seq). tools/test_map_travel.lua.
function MapTravel:GoTo(uiMapID, nx, ny)
    self._seq = (self._seq or 0) + 1
    local dest, why, unresolved = self:Resolve(uiMapID, nx, ny)
    if not dest and unresolved and AA.Nav and AA.Nav.SnapGround then
        local seq = self._seq
        AA.Log:Debug("MapTravel", "%s is beyond loaded terrain, asking AANav for the ground",
            MapTravel.Describe(unresolved))
        AA.Nav:SnapGround(unresolved.mapId, { { x = unresolved.x, y = unresolved.y } }, function(res, err)
            if seq ~= self._seq then return end
            local p = type(res) == "table" and res[1]
            if type(p) ~= "table" or not (num(p.x) and num(p.y) and num(p.z)) then
                AA.Log:Warn("MapTravel", "cannot go there: AANav found no ground at that point (%s)",
                    tostring(err or (type(p) == "table" and p.err) or "no result"))
                return
            end
            unresolved.x, unresolved.y, unresolved.z = num(p.x), num(p.y), num(p.z)
            self:_travel(unresolved)
        end)
        return true, "asking AANav for the ground"
    end
    if not dest then
        AA.Log:Warn("MapTravel", "cannot go there: %s", tostring(why))
        return false, why
    end
    return self:_travel(dest)
end

function MapTravel:_travel(dest)
    self._last = dest

    if not AA.Travel then
        return false, "the travel system is not loaded"
    end

    local label = MapTravel.Describe(dest)
    local ok, err = AA.Travel:GoToPoint(dest.x, dest.y, dest.z, {
        label = label,
        name = dest.zone,
        mapId = dest.mapId,
        source = "map click",
    })
    if not ok then
        AA.Log:Warn("MapTravel", "travel refused: %s", tostring(err))
        return false, err or "travel refused"
    end
    AA.Log:Info("MapTravel", "travelling to %s", label)
    return true, dest
end

function MapTravel:Stop()
    if AA.Travel then pcall(function() AA.Travel:Stop() end) end
end

function MapTravel:Last() return self._last end

-- === THE MAP HOOK =======================================================
--
-- ARMED, AND MODIFIER-GATED. A bare left-click on the world map already means
-- something to the game, and silently repurposing it would make the map feel
-- broken. Travel only happens when the feature is switched on AND the click
-- carries the modifier -- two deliberate acts, because the consequence is the
-- character walking off.
local hooked = false

function MapTravel:Enabled()
    return AA.Config:Get("map_travel.enabled", false) and true or false
end

function MapTravel:SetEnabled(on)
    AA.Config:Set("map_travel.enabled", on and true or false)
end

function MapTravel:Modifier()
    local m = AA.Config:Get("map_travel.modifier", "ctrl")
    return (type(m) == "string" and m) or "ctrl"
end

local function modifierHeld(which)
    local ok, held = pcall(function()
        if which == "alt" then return IsAltKeyDown() end
        if which == "shift" then return IsShiftKeyDown() end
        return IsControlKeyDown()
    end)
    return (ok and held) and true or false
end

-- Normalised cursor position within the map canvas, or nil.
function MapTravel.CursorOnMap()
    local WMF = WorldMapFrame
    local sc = WMF and WMF.ScrollContainer
    if not (sc and sc.GetNormalizedCursorPosition) then return nil end
    local nx, ny
    local ok = pcall(function() nx, ny = sc:GetNormalizedCursorPosition() end)
    if not ok then return nil end
    return num(nx), num(ny)
end

function MapTravel:_onMapClick(button)
    if not self:Enabled() then return end
    if button ~= "LeftButton" then return end
    if not modifierHeld(self:Modifier()) then return end

    local WMF = WorldMapFrame
    local uiMapID
    pcall(function() uiMapID = WMF and WMF:GetMapID() end)
    local nx, ny = MapTravel.CursorOnMap()
    self:GoTo(uiMapID, nx, ny)
end

function MapTravel:Install()
    if hooked then return true end
    local WMF = WorldMapFrame
    local sc = WMF and WMF.ScrollContainer
    if not (sc and sc.HookScript) then return false end
    local ok = pcall(function()
        sc:HookScript("OnMouseUp", function(_, button)
            pcall(function() MapTravel:_onMapClick(button) end)
        end)
    end)
    hooked = ok and true or false
    if hooked then
        AA.Log:Debug("MapTravel", "world map click hook installed")
    else
        -- Loud, because the failure is otherwise invisible: the toggle would
        -- sit there switched on and nothing would ever happen.
        AA.Log:Error("MapTravel", "could not hook the world map, so "
            .. "map-click travel will not respond.")
    end
    return hooked
end

function MapTravel:IsHooked() return hooked end

-- The world map frame may not exist when the engine loads, so install on
-- PLAYER_ENTERING_WORLD as well as now. Ordinary event, registrable from here
-- (unlike COMBAT_LOG_EVENT_UNFILTERED, which is refused under taint).
local frame = CreateFrame("Frame")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:SetScript("OnEvent", function()
    pcall(function() MapTravel:Install() end)
end)
pcall(function() MapTravel:Install() end)

AA.MapTravel = MapTravel
return MapTravel
