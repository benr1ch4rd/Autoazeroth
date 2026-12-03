-- aa/systems/navigation.lua
-- The movement ROUTER: one call that gets the character to a world point,
-- flying when flying is right and walking when it is not.
--
-- === WHY THIS EXISTS, AND WHY IT IS NOT OPTIONAL =========================
--
-- This was written to unblock aa/scripts/gatherer/, but it turned out to be
-- load-bearing for something already shipped, and that is the real reason it
-- is here.
--
-- aa/systems/flight.lua is V1's flight controller ported verbatim. Grep it:
--
--     AA.Navigation / navRef      38 references
--
-- Every one is guarded (`if AA.Navigation then`), so flight has never thrown
-- without this file. What it has done instead is FLY AND NEVER TELL ANYONE IT
-- ARRIVED. Flight reports the outcome of a leg by reading a callback off this
-- object and calling it:
--
--     flight.lua:4898   local cb = AA.Navigation._callback   -- arrived
--     flight.lua:3238   local cb = navRef._callback          -- wedged, failed
--     flight.lua:2590   local cb = navRef._callback          -- grounded abort
--     flight.lua:4197   local cb = AA.Navigation._callback   -- flythrough arrival
--
-- With AA.Navigation nil those four are skipped and the leg completes into
-- silence. Any caller that starts a flight and waits for a completion callback
-- waits forever. So this file is not a convenience wrapper around Flight; it is
-- the half of the flight port that was left behind.
--
-- === THE CONTRACT FLIGHT EXPECTS =========================================
--
-- Measured off flight.lua, not guessed. It reads and WRITES these:
--
--   FIELDS   ._callback  ._flightMode  ._mountPending  ._mountWhenOutdoors
--   METHODS  :Stop()  :StartDirectHop(x,y,z,cb,opts)
--            :_startAANavGround(x,y,z[,gather])  :_generatePath(x,y,z)
--
-- The leading underscores are V1's and are kept deliberately. They are not
-- private here -- they are a published cross-module interface, and renaming
-- them would mean editing flight.lua, which is the one file this port is not
-- allowed to drift from.
--
-- === WHAT THIS IS BUILT ON ===============================================
--
-- V1's navigation.lua is 3679 lines because it carries its own AANav session
-- client, its own path smoother, its own draw backend, world routing with
-- teleports and flight masters, and a mount journal. V2 already has separate,
-- tested systems for most of that, so this routes to them instead of
-- reimplementing them:
--
--   air     AA.Flight        StartFlight/Stop/IsActive  (the verbatim port)
--   path    AA.Travel:Route  AANav corridor, cached via AA.Nav:PathFor
--   ground  AA.Steering      Follow(points) with stuck recovery + replan
--   short   AA.ClickToMove   one-shot point-and-go
--   draw    AA.WorldDraw     Circle/Line pools
--
-- The DECISION logic -- when to fly, what gather mode changes about that, the
-- owner arbiter, the flood coalescer, the (0,0,0) backstop -- is ported from
-- V1's Nav:MoveTo (navigation.lua:569-728) closely, because those are all
-- scar tissue from real failures and the comments explain which.
--
-- === CROSS-CONTINENT ROUTING (WorldMoveTo) ===============================
--
-- This used to be an explicit NOT PORTED stub. It is not any more: see the
-- WORLD ROUTING section near the bottom of this file, ported from V1
-- navigation.lua:1669-2830 in 2.54.0.
--
-- The route itself is NOT a table in this addon. It is a Dijkstra world graph
-- inside the AANav server, asked for over GET /world-route (AA.Nav:
-- RequestWorldRoute, aa/systems/nav.lua) and EXECUTED leg by leg here.
--
-- The flying-mount SUMMON used to be missing too. It is not any more: see
-- _ensureMounted below, ported from V1 navigation.lua:3120-3200 in 2.53.0.
-- Which mount is summoned comes from nav.flying_mount_id / nav.ground_mount_id,
-- set by the picker in Settings > Travel.
--
-- "Settings > Travel", NOT "> Navigation" (final review, 2026-09-26). There is no
-- Navigation sub-tab: aa/ui/panels/settings.lua:3503 lists SUB_TABS as General /
-- Combat / Inventory / Draws / Safety / Logging / Travel / Profiles, and the
-- builder behind "Travel" is _buildNavigation -- the builder kept its old name
-- when the tab was relabelled, and the mount picker is at settings.lua:1127/1131
-- inside it. The Warn in _ensureMounted below prints this breadcrumb at exactly
-- the moment a user needs to go set a mount, so pointing it at a page that does
-- not exist is the worst possible time to be wrong. tools/test_main_window_tabs
-- section 7 now includes this file in the breadcrumb bijection.
local Host, AA = ...

-- A CHUNK RUN WITHOUT AA MUST DIE HERE, NOT AT THE LAST LINE.
--
-- AA is touched only inside functions until `AA.Navigation = Nav` at the
-- bottom, so a load that forgot to pass it (Host:Require(path) by hand)
-- survived long enough to create the OnUpdate frame below and then died,
-- leaving a ticker whose every frame threw and whose error handler threw too:
-- live 2026-11-07, "[39 x660] navigation.lua:5281: attempt to index upvalue
-- 'AA' (a nil value)". Refuse before anything is registered.
if AA == nil then
    error("navigation.lua was loaded without AA (Host:Require(path, AA))", 0)
end

local Nav = {
    _active = false,
    _callback = nil,
    _destination = nil,
    _interactTarget = nil,
    _owner = nil,
    -- Written by flight.lua. Declared here so the shape is visible in one
    -- place rather than being conjured by whichever flight branch runs first.
    _flightMode = false,
    _mountPending = false,
    _mountWhenOutdoors = false,
    _drawHooks = {},
    -- Run generation. See Nav:Stop.
    _gen = 0,
    -- === WORLD ROUTE STATE ===============================================
    -- The in-flight cross-continent journey, or nil. Shape:
    --   { legs, legIndex, finalDest = {x,y,z}, finalMap, finalCallback, done }
    -- V1's field names (navigation.lua:66-68) are kept exactly, because they
    -- are what every ported comment below refers to.
    _worldRoute = nil,
    _worldRouteWaiting = false,  -- waiting for a map change (portal/boat/taxi)
    _worldRouteWaitMap = nil,    -- the map we expect to land on
    _worldRoutePending = nil,    -- see Nav:_parkWorldRoute
    _worldTimers = nil,          -- every ticker a leg owns, so Stop can kill them
}

local LOG = "Navigation"

-- Sentinel stored in nav.flying_mount_id when the user picks "Travel Form" in
-- the mount picker instead of a real mount. V1 navigation.lua:76 -- the value
-- is kept identical so a profile copied between the two engines still reads
-- right. Negative on purpose: it can never collide with a real mount id, and
-- every summon path below refuses it explicitly rather than passing it to
-- SummonByID.
Nav.TRAVEL_FORM_MOUNT_ID = -783

-- Owner priority, V1's (navigation.lua NAV_OWNER_PRI). Combat outranks a
-- gather approach outranks idle travel; a lower-priority mover cannot take the
-- feet away from a higher-priority one while its leg is live.
local NAV_OWNER_PRI = { combat = 3, interaction = 2, travel = 1 }
local NAV_OWNER_TTL = 10       -- seconds an owner claim survives without a re-issue
local REISSUE_WINDOW = 0.3     -- flood coalescer window
local REISSUE_DIST_SQ = 9      -- ...within 3 yards

-- === SMALL READS =========================================================

local function playerPos()
    local x, y, z
    if AA.ObjectManager and AA.ObjectManager.GetPlayerPosition then
        pcall(function() x, y, z = AA.ObjectManager:GetPlayerPosition() end)
    end
    return x, y, z
end

local function validXYZ(x, y, z)
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then
        return false
    end
    -- NaN is the only value not equal to itself. A partial live-position read
    -- off a target/object produces these, and V1 recorded a nil `y` reaching
    -- arrival arithmetic and crash-looping it every frame.
    if x ~= x or y ~= y or z ~= z then return false end
    return true
end

local function inCombat()
    return AA.SafeBool(false, UnitAffectingCombat, "player")
end

-- === GENERATION STAMP ====================================================
--
-- Same device as aa/systems/interact.lua's. Every asynchronous continuation
-- below (the mount poll, the route callback, the steering completion) captures
-- the generation it was started under and drops itself if the generation has
-- moved on. Bumping the counter is what actually cancels them -- there is no
-- handle to cancel, because AA.Travel:Route's poller and AA.Steering's
-- completion are owned by those systems, not by us.
--
-- This project has fixed two stop-path bugs already (AA.HaltMovement in
-- 2.48.0, Interact's retry loop in 2.50.2). This is the same class of defect
-- and this is the countermeasure for it.
local function bumpGen(self)
    self._gen = (self._gen or 0) + 1
    return self._gen
end

local function stale(self, gen)
    return self._gen ~= gen
end

-- === DRAW ADAPTER ========================================================
--
-- V1's gatherer draws its node ESP by registering a hook here and calling
-- Nav.Draw.marker/.line/.text. That is a published shape (the gatherer's
-- comment at herb_and_miner.lua:4728 names the {r=,g=,b=,a=} colour form), so
-- it is reproduced rather than redesigned.
--
-- BACKEND CHANGED 2026-08-04, on owner directive: navigation draws through
-- AA.VectorDraw (aa/vec/drawlib.lua, the vendored aavec port of the engine's own
-- draw library) instead of AA.WorldDraw. WorldDraw renders a circle as two
-- stacked TEXTURES -- correct for an NPC/object blob, wrong for route geometry.
-- VectorDraw's Circle is 24 real world-space line segments, and every primitive
-- is offered to the engine's native Host.Utils.Draw first and only falls back to the
-- pure-Lua path when the native lacks that method. Textures stay where they
-- belong: the object ESP and the inspector marker are still on WorldDraw.
--
-- .text IS NOW REAL. It was a documented no-op only because WorldDraw has no
-- text primitive; drawlib has one (DrawLib:Text -> world-projected FontString),
-- so node labels render rather than silently vanishing.
local DRAW_POOL = "navigation"

local Draw = {}

-- Truthy when a draw backend is actually available. The gatherer's ESP tick
-- gates on `Draw.backend` before doing any work, so this must be nil -- not
-- false, and not a table -- when there is nothing to draw into.
Draw.backend = nil

-- === TEXTURES ARE THE DEFAULT AGAIN, AND THE REASON IS FRAME RATE =======
--
-- Owner, 2026-09-25: "we need to use the worlddraw rather than aavec, aavec is
-- causing frame rate issues".
--
-- That reverses the 2026-08-04 directive above, and the arithmetic is why.
-- VectorDraw renders ONE circle as 24 world-space line segments. A 30-node
-- route with circles and connecting line is 30*24 + 29 = 749 line objects,
-- every one of them re-projected every frame. WorldDraw renders the same
-- circle as TWO textured ground quads, so the same route is 60 quads + 29
-- lines -- an order of magnitude less per-frame work.
--
-- PER PRIMITIVE, NOT PER BACKEND. A blanket swap would have silently broken
-- two things: WorldDraw has no Text and no Icon (its own header says so), so
-- node labels and world icons would have stopped rendering with nothing in the
-- log to say why. Each primitive therefore picks the best library that can
-- actually draw it, which is the same capability rule .text and .icon already
-- followed.
--
-- The escape hatch is a setting rather than an edit: nav.draw_backend accepts
-- "texture" (default), "vector", or "auto" for the old vector-first order. It
-- exists because "which backend costs less on YOUR machine" is a question only
-- a measurement on that machine answers, and re-shipping the engine to A/B it
-- is a bad way to find out.
local function drawPref()
    local v = AA.Config and AA.Config:Get("nav.draw_backend", "texture") or "texture"
    return tostring(v)
end

local function vectorLib()
    if AA.VectorDraw and AA.VectorDraw:Available() then return AA.VectorDraw, "vector" end
    return nil, nil
end

local function textureLib()
    if AA.WorldDraw then return AA.WorldDraw, "worlddraw" end
    return nil, nil
end

-- The library for GEOMETRY (markers and lines) -- the hot path, and the only
-- one the frame-rate complaint is about.
--
-- WorldDraw is safe to prefer even with the disc/ring textures absent: its own
-- Circle delegates to VectorDraw when TexturesAvailable() is false, so the
-- worst case here is the previous behaviour, reached one call later.
local function backendLib()
    local pref = drawPref()
    if pref == "vector" then
        local lib, kind = vectorLib()
        if lib then return lib, kind end
        return textureLib()
    end
    if pref == "auto" then
        local lib, kind = vectorLib()
        if lib then return lib, kind end
        return textureLib()
    end
    local lib, kind = textureLib()
    if lib then return lib, kind end
    return vectorLib()
end

-- The library for a given primitive, honouring the SAME preference the
-- geometry path uses -- otherwise text and icons would quietly stay on the
-- vector pipeline and keep it alive every frame, which is the cost the switch
-- exists to remove. WorldDraw grew Text and Icon on 2026-09-25 for exactly
-- this reason; before that it had neither and the split was forced.
--
-- Asked by CAPABILITY, never by backend name: a library that gains the method
-- later is picked up without an edit here, and one that loses it degrades to
-- the other instead of erroring.
local function libWith(method)
    local first, second
    if drawPref() == "texture" then
        first, second = textureLib(), vectorLib()
    else
        first, second = vectorLib(), textureLib()
    end
    if first and first[method] then return first end
    if second and second[method] then return second end
    return nil
end

local function refreshBackend()
    local _, kind = backendLib()
    Draw.backend = kind
    return Draw.backend
end

-- === ONE PICKER, AND EVERY OVERLAY ASKS IT ==============================
--
-- REVIEW FINDING, 2026-09-26: there were THREE backend pickers in the repo and
-- only this one read nav.draw_backend. The other two --
-- aa/systems/travel.lua's ground corridor and aa/systems/route_overlay.lua's
-- recorded route -- were both the identical two lines
--
--     if AA.VectorDraw and AA.VectorDraw:Available() then return AA.VectorDraw end
--     return AA.WorldDraw
--
-- so the owner's 2026-09-25 "use worlddraw rather than aavec, aavec is causing
-- frame rate issues" reached exactly one of the three overlays, and setting
-- nav.draw_backend to "texture" changed nothing on the corridor he sees on
-- every single journey. A setting that does nothing is worse than no setting.
--
-- EXPORTED AS A FUNCTION, not as a resolved library. drawPref() is a live
-- Config read and the picker also re-checks Available() -- caching the answer
-- would freeze whichever backend happened to be up the first time an overlay
-- drew a frame, which is the opposite of an escape hatch.
--
-- geometryLib is for MARKERS AND LINES -- the hot path the frame-rate complaint
-- is about. libWith is for a caller that needs ONE SPECIFIC PRIMITIVE: it picks
-- the PREFERRED library that can actually draw that primitive, and crosses to the
-- other only when the preferred one lacks the method (see its own header at the
-- definition above for why preference comes first, and Draw.text for a caller).
--
-- Said the other way round until the final review on 2026-09-26 -- "wants
-- capability, not preference, to decide" -- twelve lines from a header that says
-- the opposite and a body that orders by drawPref() before testing the method.
-- The danger was not the wrong word: a reader who believed this banner would
-- "simplify" the preference branch away and silently put text and icons back on
-- the vector pipeline every frame, which is the exact cost the backend switch
-- exists to remove, and no assertion in tools/test_nav_travel_contracts.lua
-- currently exercises libWith with pref = "vector" and both libraries capable,
-- so nothing would have stopped them.
Draw.geometryLib = function() return backendLib() end
Draw.libWith     = function(method) return libWith(method) end

-- CLEARS BOTH, ALWAYS. Primitives are split across two libraries now, so
-- clearing only the geometry one would leave the other's text and icons frozen
-- on screen for the life of the session -- and a stale overlay that looks live
-- is worse than no overlay.
--
-- BUILT BY APPEND, for the reason spelled out at _runDrawHooks: a nil first
-- element in a table literal makes ipairs stop at index 1, so with VectorDraw
-- absent this cleared nothing at all.
function Draw.clear()
    local libs = {}
    local v = vectorLib()
    if v then libs[#libs + 1] = v end
    local t = textureLib()
    if t then libs[#libs + 1] = t end
    for _, lib in ipairs(libs) do
        pcall(function() lib:Clear(DRAW_POOL) end)
    end
end

local function colorOf(color)
    if type(color) ~= "table" then return 1, 1, 1, 1 end
    -- Accept BOTH conventions: named {r=,g=,b=,a=} (gatherer ESP) AND the
    -- array form {r,g,b,a} (the path visualiser + the M+ danger plugin). Reading
    -- only named fields silently rendered every array-colour draw WHITE.
    return tonumber(color.r or color[1]) or 1, tonumber(color.g or color[2]) or 1,
           tonumber(color.b or color[3]) or 1, tonumber(color.a or color[4]) or 1
end

function Draw.marker(pos, radius, color, _width)
    local lib = backendLib()
    if not (lib and type(pos) == "table") then return end
    local r, g, b, a = colorOf(color)
    -- ARGUMENT-PASSING pcall, not a wrapped closure. In PUC-Lua 5.1 a function
    -- expression with upvalues allocates a NEW CLOSURE on every evaluation, and
    -- these primitives run per hit per frame from the ESP hooks -- so the draw
    -- pass that core.lua's header says "allocates NOTHING" was allocating three
    -- closures per drawn node per frame. pcall(f, ...) allocates none.
    pcall(lib.Circle, lib, DRAW_POOL, pos.x, pos.y, pos.z,
        tonumber(radius) or 1.0, r, g, b, a * 0.35, a)
end

-- Outline-only ground ring, as one texture. Returns TRUE ONLY WHEN IT DREW:
-- the texture path refuses a ring whose rim is partly off screen (see
-- WorldDraw:Ring), and with nav.draw_backend = "vector" there is no texture
-- path at all -- either way the caller draws its own segments instead.
--
-- EXCEPT WHEN THE SECOND VALUE IS "hidden" (2026-10-13): the whole ring is
-- behind a character or the world (aa/ui/draw_occlusion.lua) and the caller
-- should draw NOTHING -- its segments would each be refused in turn.
function Draw.ring(pos, radius, color, thick)
    if drawPref() == "vector" then return false end
    local lib = textureLib()
    if not (lib and lib.Ring and type(pos) == "table") then return false end
    local r, g, b, a = colorOf(color)
    -- Argument-passing pcall -- see Draw.marker for why.
    local ok, drew, why = pcall(lib.Ring, lib, DRAW_POOL, pos.x, pos.y, pos.z,
        tonumber(radius) or 1.0, r, g, b, a, thick == true)
    if ok and drew == true then return true end
    if ok and why == "hidden" then return false, "hidden" end
    return false
end

function Draw.line(a, b, color, width)
    local lib = backendLib()
    if not (lib and type(a) == "table" and type(b) == "table") then return end
    local cr, cg, cb, ca = colorOf(color)
    -- Argument-passing pcall -- see Draw.marker for why.
    pcall(lib.Line, lib, DRAW_POOL, a.x, a.y, a.z, b.x, b.y, b.z,
        cr, cg, cb, ca, tonumber(width) or 2)
end

-- World-space icon (a texture fileID, e.g. from C_Item.GetItemIconByID, or a
-- path). V1's aalib Shapes had no texture primitive and recorded that as the
-- reason node ESP drew no icon; drawlib does, so this is real. Same
-- capability-guard shape as .text -- no-op on the WorldDraw fallback.
--
-- PINNED TO VectorDraw UNTIL THE UNITS AGREE -- deliberately NOT libWith("Icon").
-- `size` here is a drawlib PIXEL width: the one caller (gatherer ESP,
-- script.lua) passes 34, and VectorDraw:Icon feeds that to drawlib as
-- width/height scaled by width/distance -- tens of screen pixels. WorldDraw
-- grew an :Icon on 2026-09-25 that takes the same argument as a world RADIUS
-- and hands it straight to groundQuad, so once it existed libWith picked it
-- under the default "texture" preference and every node drew a 68-YARD ground
-- quad. WorldDraw's FIT_TOLERANCE guard cannot catch that: `bound` is measured
-- from the same 34-yard rim points, so the fit agrees with the measurement.
--
-- This is exactly the pre-2026-09-25 behaviour (VectorDraw, or no icon at all).
-- Unpin it when WorldDraw:Icon grows a screen-pixel billboard path in
-- VectorDraw:Icon's units, not before.
function Draw.icon(pos, icon, size, alpha)
    local lib = vectorLib()
    if not (lib and lib.Icon and type(pos) == "table") then return end
    -- Argument-passing pcall -- see Draw.marker for why.
    pcall(lib.Icon, lib, DRAW_POOL, icon, pos.x, pos.y, pos.z, size, alpha)
end

-- Real when the vector backend is up; still a no-op on the WorldDraw fallback,
-- which genuinely has no text primitive. Guarded on the method rather than on
-- the backend name so it degrades on capability, not on a string compare.
function Draw.text(pos, text, color)
    local lib = libWith("Text")
    if not (lib and type(pos) == "table") then return end
    local r, g, b, a = colorOf(color)
    -- Argument-passing pcall -- see Draw.marker for why.
    pcall(lib.Text, lib, DRAW_POOL, text, pos.x, pos.y, pos.z, r, g, b, a)
end

Nav.Draw = Draw

function Nav:AddDrawHook(name, fn)
    if type(name) ~= "string" or type(fn) ~= "function" then return end
    self._drawHooks[name] = fn
end

function Nav:RemoveDrawHook(name)
    self._drawHooks[name] = nil
end

-- === STOP ================================================================
--
-- Stops every mover this system can have started, clears the leg, and bumps
-- the generation so nothing already scheduled can act afterwards.
--
-- CLEARS _callback WITHOUT INVOKING IT. That is V1's contract and the gatherer
-- depends on it in a specific way worth stating: it uses "callback fired with
-- false" to mean "genuinely could not get there" and Stop() to mean "we chose
-- to abandon this" (a combat yield). If Stop fired the callback with false,
-- every combat interruption would be misread as an unreachable node and the
-- node would get blacklisted. See herb_and_miner.lua:3390.
--
-- Flight's own success path reads _callback BEFORE calling Stop and invokes it
-- after, which is why that ordering still delivers an arrival.
function Nav:Stop()
    -- A LIFT EPISODE (2026-11-30, Nav:_liftGate). lift.lua's own Stop, from
    -- inside our tick, stops the feet and nothing else; any other Stop ends
    -- the episode (and AA.Lift's) with its callback unfired, as below.
    if self._liftTicking then
        if self._liftQuiet then self:_liftQuiet() end
        return
    end
    if self._liftEp and self._liftCancel then self:_liftCancel(true) end

    bumpGen(self)

    self._active = false
    self._callback = nil
    self._destination = nil
    self._interactTarget = nil
    self._owner = nil
    self._flightMode = false
    if self._groundSummon then
        -- A Stop mid-cast: it does not take, so back off before the next try.
        self._groundSummon = nil
        self._groundMountBackoffUntil = GetTime() + Nav.GROUND_MOUNT_BACKOFF
    end
    self._mountPending = false
    self._mountWhenOutdoors = false

    -- The mount-summon poller. bumpGen above already makes it drop itself on
    -- its next fire, but a ticker left running is a ticker that fires -- and
    -- three "kept going after STOP" bugs in this project say do both.
    if self._mountPollTimer then
        pcall(function() self._mountPollTimer:Cancel() end)
        self._mountPollTimer = nil
    end

    -- Flight is stopped through IsActive() so a Stop that arrives from inside
    -- flight's own arrival handler (flight.lua:4899 calls Stop after setting
    -- state GROUNDED) cannot recurse back into Flight:Stop.
    if AA.Flight and AA.Flight.IsActive then
        local active = false
        pcall(function() active = AA.Flight:IsActive() end)
        if active then pcall(function() AA.Flight:Stop() end) end
    end

    if AA.Steering then pcall(function() AA.Steering:Stop() end) end
    if AA.ClickToMove then pcall(function() AA.ClickToMove:Stop() end) end

    -- The aggro-ring look-ahead and the rings armed on the AANav request.
    if self._avoidEnd then self:_avoidEnd() end

    -- The cross-continent journey, if one is running. This is NOT a simple
    -- teardown -- see the block comment on Nav:_parkWorldRoute for why Stop
    -- cannot tell a user halt from a flight arrival at this instant, and what
    -- it does about it. Guarded on the method existing so the ordering of this
    -- file's definitions can never turn Stop into a throw.
    if self._parkWorldRoute then
        pcall(function() self:_parkWorldRoute() end)
    end

    Draw.clear()
end

function Nav:IsNavigating()
    -- A lift episode is navigating while it waits, rides and steps off too.
    return self._active == true or self._liftEp ~= nil
end

-- See the taxi gate in Nav:MoveTo. One poller per flight; it replays the
-- newest held request after landing and then drops itself.
function Nav:_holdForTaxi(x, y, z, callback, interactTarget, opts)
    local first = self._taxiHeld == nil
    self._taxiHeld = { x = x, y = y, z = z, cb = callback, it = interactTarget, opts = opts }
    if first then
        AA.Log:Debug(LOG, "On a flight path, ground movement held until we land (owner=%s)",
            tostring(opts and opts.owner))
    end
    if AA.Steering then pcall(function() AA.Steering:Stop() end) end
    Draw.clear()
    if self._taxiPoll then return end
    local function poll()
        if AA.IsOnTaxi("player") then
            self._taxiPoll = C_Timer.After(1, poll) or true
            return
        end
        self._taxiPoll = nil
        local h = self._taxiHeld
        self._taxiHeld = nil
        if h and not AA.paused then
            AA.Log:Debug(LOG, "Landed, resuming held movement (owner=%s)", tostring(h.opts and h.opts.owner))
            self:MoveTo(h.x, h.y, h.z, h.cb, h.it, h.opts)
        end
    end
    self._taxiPoll = C_Timer.After(1, poll) or true
end

function Nav:GetDestination()
    return self._destination
end

-- === GROUND ==============================================================

-- Ask AANav for a corridor and walk it. This is the V2 replacement for V1's
-- _startAANavGround, which drove its own AANav session; here AA.Travel already
-- owns the request/cache dance (including the "trust the cache keyed on THIS
-- destination" fix that stopped a route to the bank coming back as the path to
-- the mailbox) and AA.Steering already owns following and stuck recovery.
--
-- `gather` is accepted for signature parity with flight.lua's call sites and
-- is not currently used to change the ground path. Recorded rather than
-- dropped so the seam stays visible.
function Nav:_startAANavGround(x, y, z, gather, _forceNavmesh)
    if not validXYZ(x, y, z) then
        self:_finish(false, "bad destination")
        return
    end

    local gen = self._gen
    self._active = true
    self._flightMode = false

    if not (AA.Travel and AA.Steering) then
        AA.Log:Warn(LOG, "ground path unavailable (Travel=%s Steering=%s)",
            tostring(AA.Travel ~= nil), tostring(AA.Steering ~= nil))
        self:_finish(false, "no ground mover")
        return
    end

    -- === ALREADY THERE: NO ROUTE IS ASKED FOR (2026-10-10) ================
    --
    -- Tester, the nav server's console, a character standing still:
    --
    --   19:25:50 route (-510.7,-2583.2,111.5) -> (-511.0,-2582.0,110.9) OK 1 yd
    --   ... the identical line every 2 s, for ever.
    --
    -- The order was: ask the server, wait for the corridor, hand it to
    -- Steering:Follow -- whose first act is "already at destination -- not
    -- moving", an arrival. So a move to the spot we stand on cost a server
    -- session to be told nothing, and a caller whose own "am I there" test is
    -- stricter than Steering's (the quest engine re-issues after 1.5 s when
    -- nothing is in flight) repeated it without end.
    --
    -- Steering:AtGoal is the SAME test Follow makes on entry -- flat distance
    -- within its final-arrival radius, and not a floor above or below
    -- (cfg.ARRIVE_GOAL_Z) -- so this changes no verdict: every move it ends
    -- here ended as "already there" before, one request later. A caller's
    -- wider arriveWithin is deliberately NOT applied: such a move walked in to
    -- the route's end before, and still does.
    --
    -- Steering is stopped first, as Follow's own takeover did: a Follow still
    -- running to the PREVIOUS destination must not carry on under an arrival.
    local SG = AA.Steering
    if SG.AtGoal and SG:AtGoal(x, y, z, self._arriveZ) then
        pcall(function() SG:Stop() end)
        AA.Log:Debug(LOG, "already at the destination, no route asked (owner=%s)", tostring(self._owner))
        self:_finish(true, "already there")
        return
    end

    -- Aggro rings to route around, armed on the request before it is built.
    self:_avoidArm(x, y, z)

    AA.Travel:Route(x, y, z, function(pts, err)
        if stale(self, gen) then return end
        if not pts and err == "nav loop" then
            -- AA.Nav would not send it: the same ask from the same spot has
            -- gone out three times in 15 s (nav.lua _loopAllow, which has said
            -- so once, as a Warn). The move FAILS, with a reason of its own, so
            -- a caller that counts failures can act on this one -- and nothing
            -- is logged here, because a caller that does not will be back every
            -- second or two. When the server's last word on this ask was an
            -- error it is the ordinary "no route", reached in under a second
            -- instead of after a ten second poll.
            local srvErr = AA.Nav and AA.Nav._lastError
            self:_finish(false, srvErr and "no route" or "nav loop")
            return
        end
        if not pts and err == "refused" then
            -- A RETREAT'S JUDGE REFUSED EVERY ROUTE TO THIS SPOT (it ran
            -- through a camp; nav.lua, A RETREAT NEVER RUNS THROUGH A CAMP).
            -- The leg fails at once and Fleeing tries another way out. Said by
            -- _avoidAnswer; nothing more here.
            self:_finish(false, "refused")
            return
        end
        if not pts then
            -- AVOIDANCE NEVER COSTS A RETREAT ITS ROUTE. A retreat leg whose
            -- ask carried rings and came back with nothing is asked ONCE more
            -- without them, and stays bare for the rest of the leg (see
            -- _avoidArm / _avoidLook). Retreat legs only: a travel leg that
            -- fails is its caller's to re-plan, as it always was.
            --
            -- THE LAST-RESORT BELT, NOT THE MECHANISM (2026-10-09). This only
            -- fires after AA.Travel:Route's poll has given up -- 40 x 0.25 s,
            -- and a fleeing character with no route for 10 s is dead. The real
            -- fallback is in aa/systems/nav.lua (retryBare, armed by _avoidArm):
            -- the ringed answer itself triggers the bare ask, and
            -- _avoidAnswer sets a.bare when it does -- so `not a.bare` below
            -- is also what stops this asking a second time on top of it. What
            -- is left for the belt is a ringed ask that got NO answer at all
            -- (a timeout, a dead server).
            -- NOT FOR A JUDGED LEG (2026-10-20): a retreat whose caller judges
            -- its ringed answers never goes bare -- an unanswered ask fails the
            -- leg, and the caller picks another way out.
            local a = self._avoid
            if a and a.retreat and not a.judge and not a.bare and type(a.sent) == "table" and #a.sent > 0 then
                a.bare = true
                AA.Log:Debug(LOG, "fleeing: no route round %d aggro ring(s) (%s), asking again without them",
                    #a.sent, tostring(err))
                if AA.Nav and AA.Nav.Invalidate then pcall(function() AA.Nav:Invalidate() end) end
                self:_startAANavGround(x, y, z, gather, _forceNavmesh)
                return
            end
            AA.Log:Warn(LOG, "AANav gave no corridor (%s)", tostring(err))
            self:_finish(false, "no route")
            return
        end

        -- Replanner, handed to steering so a wall means "ask for a corridor
        -- from where we actually are" rather than shuffling along a route
        -- already proven wrong. Same shape AA.Travel:GoTo uses.
        local replan = function(cb)
            if stale(self, gen) then cb(nil) return end
            -- ASK THE SERVER, do not re-serve the spent corridor. Travel:Route
            -- goes through Nav's destination-keyed cache and a replan asks for
            -- the SAME destination, so without this it is handed back the very
            -- path that just ran out and exhausts again immediately. AA.Travel
            -- :GoTo's replanner has carried this since the six-replans-in-one-
            -- second measurement ([NAV-23.3]); this twin never got it, which is
            -- why the gatherer's log shows "replanned: 2 waypoints" followed by
            -- "replan did not close the gap" on route after route.
            if AA.Nav and AA.Nav.Invalidate then
                pcall(function() AA.Nav:Invalidate() end)
            end
            -- RE-CHECK INSIDE THE CALLBACK TOO, not only on entry. Travel:Route
            -- polls for up to ROUTE_TRIES*ROUTE_INTERVAL, and if Navigation:Stop
            -- bumps the generation and a new leg starts inside that window, this
            -- leg's late corridor was delivered unguarded -- _requestReplan's
            -- callback only checks Steering._active, which is true for the NEW
            -- leg, so it assigned leg A's points against leg B's goal. The
            -- extend closure just below already re-checks inside its callback,
            -- and travel.lua re-checks its journey token for the same reason.
            --
            -- The rings as they are NOW go with it -- this is the path the
            -- aggro look-ahead re-plans through, and a wall-stop replan should
            -- not walk into a camp either.
            self:_avoidArm(x, y, z)
            -- ...and so does the reason, should this be the ask the loop guard
            -- refuses (nav.lua _loopAllow): Steering only replans where it
            -- stands when it is stuck, blocked or out of waypoints.
            if AA.Nav and AA.Nav.LoopHint then
                local SR = AA.Steering
                pcall(AA.Nav.LoopHint, AA.Nav, "Steering is replanning where it stands ("
                    .. tostring((SR._tp and "the world moved under the route")
                        or SR._blockedWhy or ((SR._stuckAttempts or 0) > 0 and "stuck")
                        or "blocked, or out of waypoints") .. ")")
            end
            AA.Travel:Route(x, y, z, function(fresh, rerr)
                if stale(self, gen) then cb(nil) return end
                if not fresh and rerr == "nav loop" then
                    -- The guard would not send it: a fourth identical ask from
                    -- a character that has not moved. There is no fresh
                    -- corridor and the old one is the one that failed, so the
                    -- leg ENDS here, with the loop's own reason, rather than
                    -- being walked into the same wall for the rest of the
                    -- ladder. The generation is bumped first so Steering's own
                    -- "stopped" does not arrive as this leg's verdict.
                    bumpGen(self)
                    pcall(function() AA.Steering:Stop() end)
                    self:_finish(false, "nav loop")
                    return
                end
                cb(fresh)
            end)
        end

        -- Window extender -- continues THIS corridor from the open AANav
        -- session rather than throwing it away. See steering.lua
        -- Steering:_exhausted and nav.lua Nav:Continue. Without it a route
        -- longer than one ~60 yd batch can never finish, which is what the
        -- gatherer reported as "flight leg wedged/unreachable" on every node
        -- more than a batch away.
        local extend = function(cb)
            if stale(self, gen) then cb(nil) return end
            if not (AA.Nav and AA.Nav.Continue and AA.Nav:HasMore()) then return cb(nil) end
            AA.Nav:Continue(function(morePts)
                if stale(self, gen) then cb(nil) return end
                cb(morePts)
            end)
        end

        -- goal: the destination we ASKED for, which is not `pts[#pts]` when the
        -- corridor comes back truncated. Without it steering reports "arrived"
        -- on running out of waypoints, and _finish(true) here is what hands that
        -- lie to the caller. See steering.lua Steering:_exhausted.
        --
        -- The aggro look-ahead starts with the walk, and knows this leg's
        -- Follow by its replanner. Before Follow: an "already there" Follow
        -- finishes the leg synchronously, and _finish must find it to end it.
        if self._avoid then
            self._avoid.replanFn = replan
            self:_avoidWatch(gen)
        end
        AA.Steering:Follow(pts, function(ok, why)
            if stale(self, gen) then return end
            self:_finish(ok and true or false, why)
        end, { replan = replan, extend = extend, goal = { x = x, y = y, z = z, arriveZ = self._arriveZ },
               -- From the CALLER's MoveTo (the gatherer passes its interact
               -- range), so a corridor that ends 4 yd from a node reachable at
               -- 5 is an arrival rather than "unreachable".
               arriveWithin = self._arriveWithin })
    end)
end

-- One-shot point-and-go, no path and no stuck recovery. flight.lua uses this
-- for a ceiling-egress hop (flight.lua:2387) and it is the right primitive for
-- closing a few yards.
function Nav:StartDirectHop(x, y, z, callback, _opts)
    if not validXYZ(x, y, z) then
        if callback then callback(false) end
        return
    end
    if not AA.ClickToMove then
        if callback then callback(false) end
        return
    end
    local ok = false
    pcall(function() ok = AA.ClickToMove:To(x, y, z) and true or false end)
    if callback then callback(ok) end
end

-- flight.lua:3390 calls this when it wants the ground path recomputed toward
-- the current destination mid-leg. AA.Travel:Route is already the thing that
-- (re)asks AANav and caches per destination, so this warms that cache and
-- returns nothing. It exists so flight's call site is real rather than guarded
-- away; it deliberately does NOT start walking, because flight is still flying
-- when it calls this.
function Nav:_generatePath(tx, ty, tz)
    if not (AA.Travel and validXYZ(tx, ty, tz)) then return nil end
    local pts
    pcall(function() pts = AA.Travel:TryRoute(tx, ty, tz) end)
    return pts
end

-- Deliver the outcome of a leg exactly once, and tear the leg down first so a
-- callback that immediately issues a fresh MoveTo is not fighting stale state.
function Nav:_finish(success, why)
    local cb = self._callback
    self._callback = nil
    self._active = false
    self._owner = nil
    self._flightMode = false
    -- Before the callback: it may issue the next MoveTo, which arms its own.
    if self._avoidEnd then self:_avoidEnd() end
    -- How the leg ended, for the loop guard's one sentence (nav.lua _loopAllow).
    if AA.Nav and AA.Nav.LoopHint then
        pcall(AA.Nav.LoopHint, AA.Nav, success
            and ("the last move ended as arrived (" .. tostring(why or "arrived") .. ")")
            or ("the last move failed: " .. tostring(why or "no reason given")))
    end
    if why and not success then
        AA.Log:Debug(LOG, "leg failed: %s", tostring(why))
    end
    -- `why` is passed as a SECOND argument, added 2026-08-04. Every existing
    -- callback takes one parameter and ignores it, so this is additive -- but it
    -- is what lets a caller tell "AANav had no corridor here" apart from "the
    -- walk was tried and failed", which is the difference between "give up on
    -- this node" and "fly around instead". See startGatherApproach's ground ->
    -- flight escalation in aa/scripts/gatherer/script.lua.
    if cb then pcall(cb, success and true or false, why) end
end

-- === GETTING AIRBORNE ====================================================
--
-- V1's _ensureMounted (navigation.lua:2892-3200, ~310 lines) does three jobs:
-- detect that we are already airworthy, cast a flight FORM if one was asked
-- for, and otherwise SUMMON a flying mount out of the mount journal.
--
-- ALL THREE ARE NOW PORTED.
--
-- This block used to carry, in capitals, "V2 CANNOT SUMMON A FLYING MOUNT",
-- which was true when it was written and stopped being true when the summon
-- landed below. It is corrected rather than deleted because a stale capitalised
-- "cannot" sitting directly above working code is worse than no comment at all
-- -- it gets believed and relayed as fact.
--
-- The summon reads nav.flying_mount_id / nav.ground_mount_id (set from the
-- Navigation settings mount picker) and goes through AA.Actions:MountById rather
-- than a bare C_MountJournal.SummonByID, so it inherits the same validation and
-- failure reporting as every other action. A nil id means exactly "no mount
-- configured" and is never turned into a summon call -- see the guard at the
-- mountId read below.
--
-- What that means in practice for gathering:
--   - Druid with Travel Form ticked        -> flies (form).
--   - Already on a flying mount at Start   -> flies (no summon needed).
--   - Flying mount picked in settings      -> flies (summoned).
--   - On foot, nothing configured          -> walks, and says so once in the log.
--
-- callback(useGround) -- truthy first argument means "could not get airborne,
-- use the ground path". Every success path calls back with NO arguments, which
-- is V1's convention and is what flight's caller branches on.
--
-- === "NO ARGUMENT" MEANS AIRBORNE HERE, NOT "WALK" =======================
--
-- REVIEW FINDING, 2026-09-26, and the reason the branches below changed. V1's
-- caller treated a bare callback() as "nothing happened, walk it"; V2's sole
-- caller is _launchFlight, and its branch is `if useGround then ground else
-- StartFlight`. So in V2 a bare callback() is a positive assertion that WE ARE
-- UP, and every branch that reaches the caller from a NOT-airworthy state has to
-- pass true.
--
-- Three branches did not: no mount configured, summon refused, and mount
-- timeout all read `callback(noMountFallback and true or nil)`, which passed nil
-- on any non-gather leg -- so an ordinary travel leg with no mount picked set
-- _flightMode and handed an UNMOUNTED, GROUNDED character to
-- AA.Flight:StartFlight. StartFlight has no not-mounted precheck (its only
-- refusals are a (0,0,0) gather target, being on a taxi, and a node-commit
-- retarget), so TAKEOFF held run-forward and cast Skyward Ascent at a character
-- standing on the dirt until TAKEOFF_TIMEOUT expired and flight.lua fell back to
-- the ground path anyway. The in-combat/indoors branch had the same shape.
--
-- noMountFallback IS GONE rather than left unread. Once every not-airworthy exit
-- passes true, the flag's two branches are the same branch -- and a parameter
-- with no reader is exactly the thing that makes the next reader believe the
-- distinction still exists. Its comment claimed a gather leg wanted true and an
-- ordinary leg wanted callback(); both of those meant WALK, which is what true
-- means here, so nothing is lost by collapsing them.
--
-- The project had already recorded this hazard from the other end --
-- aa/systems/quest_engine.lua:490-497, "THE FLIGHT BRANCH STAYED LIVE ... it
-- has not bitten yet only because a non-gather IsFlyableArea read defaults
-- FALSE, which is luck rather than intent".
local function resolveSpellName(spellId)
    if type(spellId) == "string" then return spellId end
    local name
    pcall(function()
        if C_Spell and C_Spell.GetSpellInfo then
            local info = C_Spell.GetSpellInfo(spellId)
            if info and info.name then name = info.name end
        end
    end)
    return name
end

local _warnedNoSummon = false

-- `mopts` (optional): { isStale = function() -> bool }. The summon poll asks it
-- instead of the leg generation. The flightless ground summon (_groundMountFirst)
-- passes one, because the quest engine re-issues MoveTo every few seconds and a
-- re-issue bumps the generation -- a ~3 s cast must survive that.
function Nav:_ensureMounted(mountType, callback, flightForm, mopts)
    -- Reentrancy guard, ported for the reason V1 records: MoveTo is re-issued
    -- every tick while a gather approach is live, and an unguarded async mount
    -- attempt spawned a fresh poll timer on every one of those re-issues.
    -- Dozens overlapping is the "Mount timeout after 3s" flood -- each timer
    -- was honouring its own timeout, there were just dozens at once.
    if self._mountPending then return end

    local gen = self._gen

    -- General-nav Travel Form sentinel. PORTED FROM V1 navigation.lua:2914.
    -- When the caller did NOT thread a per-call flightForm (that is the
    -- gatherer's path, opts.flightForm) and the user picked "Travel Form" in
    -- the mount picker, ordinary travel should fly by Travel Form rather than
    -- summon a mount. Class-gated, failing safe to the normal mount path on an
    -- unreadable class read or a non-Druid.
    if mountType == "flying" and not flightForm then
        local flyId = tonumber(AA.Config:Get("nav.flying_mount_id"))
        if flyId == Nav.TRAVEL_FORM_MOUNT_ID then
            local isDruid = false
            pcall(function()
                local _, token = UnitClass("player")
                token = AA.Unwrap and AA.Unwrap(token) or token
                isDruid = (token == "DRUID")
            end)
            if isDruid then flightForm = 783 end
        end
    end

    -- Already airworthy? Then there is nothing to do, and doing something
    -- would be actively harmful: casting Travel Form on top of Travel Form
    -- TOGGLES IT OFF, which is V1's recorded "starting the gatherer while
    -- already in Travel Form cancels it" bug.
    --
    -- Gate on several independent signals, never on one. Under
    -- ForceTaint_Strong the shapeshift-index read can come back nil while
    -- genuinely in the form, so a nil form means "this signal is
    -- inconclusive", not "not in the form". We only proceed to cast when every
    -- signal affirmatively says no.
    --
    -- V1 has a FOURTH signal here, the Travel Form buff via AA.Auras. V2 has
    -- no AA.Auras, so this runs on three. That makes a false "not airworthy"
    -- marginally more likely than in V1; it cannot make a false "airworthy".
    local curForm
    pcall(function()
        if AA.Unit and AA.Unit.Form then curForm = AA.Unit.Form("player") end
    end)
    local formOk = (curForm == "travel" or curForm == "flight")
    local mountedAlready = AA.IsMounted and AA.IsMounted() or false
    local flyingAlready = AA.SafeBool(false, IsFlying)

    if mountedAlready or flyingAlready or formOk then
        AA.Log:Debug(LOG, "already airworthy (mounted=%s flying=%s form=%s)",
            tostring(mountedAlready), tostring(flyingAlready), tostring(curForm))
        if callback then callback() end
        return
    end

    -- Flight FORM (Druid Travel Form 783, threaded per-call from opts. Never a
    -- global setting). A Druid gets airborne by holding Ascend in Travel Form
    -- over a flyable area, which auto-morphs to Flight Form -- the same
    -- no-mount propulsion flight.lua already runs for ghost flight, which is
    -- why flight reuses that proven branch once the form is up.
    if flightForm and mountType == "flying" then
        local spellName = resolveSpellName(flightForm) or "Travel Form"
        self._mountPending = true

        local cast = false
        pcall(function()
            local H = AA.Host
            if H and type(H.Unlock) == "function" and type(H.CastSpellByName) == "function" then
                H.Unlock(H.CastSpellByName, spellName)
                cast = true
            else
                AA.Log:Debug(LOG, "CastSpellByName refused: Unlock or Host.CastSpellByName is unavailable.")
            end
        end)

        if not cast then
            self._mountPending = false
            AA.Log:Warn(LOG, "could not cast %s, falling back to ground", spellName)
            if callback then callback(true) end
            return
        end

        -- One poll, not a ticker: a ticker is a handle to leak and this has a
        -- single deadline. The generation check is what makes a Stop during
        -- the cast window actually stop it.
        C_Timer.After(1.2, function()
            self._mountPending = false
            if stale(self, gen) then return end

            local f
            pcall(function()
                if AA.Unit and AA.Unit.Form then f = AA.Unit.Form("player") end
            end)
            local up = (f == "travel" or f == "flight")
                or AA.SafeBool(false, IsFlying)
                or (AA.IsMounted and AA.IsMounted() or false)

            if up then
                if callback then callback() end
            else
                AA.Log:Debug(LOG, "%s did not take, using ground", spellName)
                if callback then callback(true) end
            end
        end)
        return
    end

    -- === THE MOUNT SUMMON ================================================
    --
    -- PORTED FROM V1 navigation.lua:3120-3200. Until 2.53.0 this was the point
    -- where V2 gave up and walked, which meant the gatherer only ever flew for
    -- a Druid in Travel Form or a player who had mounted by hand -- the gap
    -- the file header used to call out, now closed.
    --
    -- Reached when there is no usable flight form: wrong class, in combat,
    -- indoors, or the form cast above never applied and re-entered here with
    -- flightForm = nil.
    --
    -- Which mount: nav.flying_mount_id / nav.ground_mount_id, set from the
    -- Settings panel's picker (aa/ui/panels/settings.lua). V1's policy is kept
    -- exactly -- a real flying mount is summoned ONLY for an explicitly
    -- configured id. Nothing here ever summons "whatever": an unconfigured
    -- picker means walk, which is a choice the user can see and change, and a
    -- surprise random mount is not.

    -- Already mounted: nothing to do. (The airworthy gate at the top of this
    -- function has usually caught this; this is the re-entry path from the
    -- flight-form poll, where the state may have changed underneath us.)
    if AA.IsMounted and AA.IsMounted() then
        if callback then callback() end
        return
    end

    -- Cannot mount in combat or indoors -- so WALK THIS LEG. V1 called back
    -- with no argument here and meant exactly that; in V2 no argument means "we
    -- are airborne" (see the contract note above the function), so the same
    -- intent is spelled callback(true). The distinction V1's comment was
    -- protecting still holds: this is "use the ground path", never "the
    -- destination is unreachable", so a temporary indoors reading still costs a
    -- walk rather than a blacklisted node.
    local inCombat = AA.SafeBool(false, UnitAffectingCombat, "player")
    if inCombat or not (AA.IsOutdoors and AA.IsOutdoors()) then
        if callback then callback(true) end
        return
    end

    local mountId
    if mountType == "flying" then
        mountId = AA.Config:Get("nav.flying_mount_id")
    else
        mountId = AA.Config:Get("nav.ground_mount_id")
    end
    mountId = tonumber(mountId)

    -- The Travel Form sentinel is NEVER a summonable mount id. If it reaches
    -- here -- a non-Druid picked it, or the form cast above never applied --
    -- it means exactly "no mount configured", never a SummonByID with a
    -- negative id.
    if not mountId or mountId == 0 or mountId == Nav.TRAVEL_FORM_MOUNT_ID then
        -- WALK IT. Nothing got us off the ground, so the caller must be told to
        -- take the ground path -- for a gather leg AND for an ordinary travel
        -- leg, which is the correction described above the function.
        if not _warnedNoSummon then
            _warnedNoSummon = true
            AA.Log:Warn(LOG,
                "no %s mount selected. Pick one in Settings > Travel, or use a flight form. Walking.",
                tostring(mountType))
        else
            AA.Log:Debug(LOG, "no %s mount configured, walking", tostring(mountType))
        end
        -- true == "use the ground path". The log above already said "walking";
        -- until today the argument said "fly".
        if callback then callback(true) end
        return
    end

    -- Stop moving first: a summon cast while running is cancelled by the
    -- movement itself.
    pcall(function()
        local H = AA.Host
        if H and type(H.Unlock) == "function" and type(H.MoveForwardStop) == "function" then
            H.Unlock(H.MoveForwardStop)
        end
    end)

    self._mountPending = true
    AA.Events:Fire("MOUNT_STARTED", mountType)
    AA.Log:Debug(LOG, "summoning %s mount (id=%d)", tostring(mountType), mountId)

    -- The summon itself goes through AA.Actions:MountById (aa/systems/
    -- actions.lua) rather than a bare C_MountJournal.SummonByID here, so the
    -- dead/in-combat/indoors/already-mounted validation lives in ONE place and
    -- both callers get it. Falls back to the raw call if Actions is somehow
    -- absent, because navigation must not become unable to mount just because
    -- a sibling module failed to load.
    local summoned, why
    if AA.Actions and AA.Actions.MountById then
        summoned, why = AA.Actions:MountById(mountId, mountType)
    else
        local ok = pcall(function()
            local H = AA.Host
            if not (H and type(H.Unlock) == "function" and H.C_MountJournal) then
                error("Unlock or C_MountJournal is unavailable")
            end
            return H.Unlock(H.C_MountJournal.SummonByID, mountId)
        end)
        summoned, why = ok, (not ok) and "execution_error" or nil
    end

    if not summoned then
        self._mountPending = false
        AA.Log:Warn(LOG, "mount summon refused (%s), walking", tostring(why))
        AA.Events:Fire("MOUNT_FAILED", mountType, why or "summon_error")
        -- Refused summon: still on the ground, so walk it.
        if callback then callback(true) end
        return
    end

    -- Poll for the mount to land. 15 * 0.2s = 3s, V1's window -- for a flying
    -- mount. A GROUND mount gets 25 * 0.2s = 5s (#93-1b): Forever's ground
    -- summon is a ~3 s cast, and a 3 s window raced it.
    --
    -- GENERATION-STAMPED, and the ticker is tracked so Nav:Stop can cancel it.
    -- Both matter: a leg abandoned mid-summon must not have its poller resume
    -- into the NEXT leg's callback, which is the exact defect class this
    -- project has already fixed three times (2.48.0, 2.50.2, and the halt
    -- list). The generation check is the belt; the Cancel in Stop is the
    -- braces, because a ticker can fire once after a Cancel that raced it.
    local attempts = 0
    local pollTicks = (mountType == "ground") and (Nav.GROUND_MOUNT_POLL_TICKS or 25) or 15
    local isStale = (type(mopts) == "table" and type(mopts.isStale) == "function") and mopts.isStale
        or function() return stale(self, gen) end
    local pollTimer
    pollTimer = C_Timer.NewTicker(0.2, function()
        if isStale() then
            pcall(function() pollTimer:Cancel() end)
            if mopts and self._mountPollTimer == pollTimer then
                -- Our own summon, abandoned: do not leave the guard shut.
                self._mountPollTimer = nil
                self._mountPending = false
            end
            return
        end
        attempts = attempts + 1
        if AA.IsMounted and AA.IsMounted() then
            pcall(function() pollTimer:Cancel() end)
            self._mountPollTimer = nil
            self._mountPending = false
            AA.Log:Debug(LOG, "mounted successfully (%s)", tostring(mountType))
            AA.Events:Fire("MOUNT_COMPLETE", mountType)
            if callback then callback() end
        elseif attempts >= pollTicks then
            pcall(function() pollTimer:Cancel() end)
            self._mountPollTimer = nil
            self._mountPending = false
            AA.Log:Warn(LOG, "mount timeout after %.0fs, proceeding on foot", pollTicks * 0.2)
            AA.Events:Fire("MOUNT_FAILED", mountType, "timeout")
            -- 3s and no mount: walk it. "Proceeding on foot" is what the warning
            -- above promises, and now what the caller is told.
            if callback then callback(true) end
        end
    end)
    self._mountPollTimer = pollTimer
end

-- === GROUND MOUNT ON A FLIGHTLESS CLIENT (#93-1b) =========================
--
-- On Forever (HasNoFlying) every MoveTo is a ground walk, and the only summon
-- in this file lived in the FLIGHT branch -- so the ground mount the Settings
-- picker promises was never summoned, and after a swim nothing remounted. This
-- is that summon, before the ground walk, for a long enough leg.
--
-- RE-ISSUES. The quest engine re-asks MoveTo every few seconds, and each new
-- ask bumps the leg generation. So the summon is NOT tied to the generation:
-- while it casts, a new ask only replaces the destination the summon walks to
-- once it ends (gs.cont), never casts again and never starts walking (walking
-- cancels the cast). A Stop (and a combat ask) abandons it.
--
-- BACK-OFF. A summon that does not take (refused, unconfigured, timed out,
-- abandoned) is not tried again for GROUND_MOUNT_BACKOFF seconds, and a summon
-- that did take is not re-tried for GROUND_MOUNT_REGAP -- a rotation that
-- dismounts us on every pull must not turn every re-issue into stop-and-cast.
Nav.GROUND_MOUNT_MIN_DIST = 80     -- yards; shorter legs just walk
Nav.GROUND_MOUNT_BACKOFF = 30      -- seconds after a summon that did not take
Nav.GROUND_MOUNT_REGAP = 10        -- seconds between summon attempts at all
Nav.GROUND_MOUNT_POLL_TICKS = 25   -- * 0.2 s: the ground summon's poll window
Nav.GROUND_MOUNT_MAX_WAIT = 8      -- seconds a pending summon may hold a re-issue

-- Can this leg start with a ground summon? Answers the configured mount id, or
-- nil and a reason. Pure reads; nothing is cast.
function Nav:_groundMountWanted(dist, gatherLike, now)
    if gatherLike then return nil, "gather leg" end
    if not (AA.Config:Get("nav.use_mounts", true)) then return nil, "mounts off" end
    if (tonumber(dist) or 0) < Nav.GROUND_MOUNT_MIN_DIST then return nil, "short leg" end
    if (self._groundMountBackoffUntil or 0) > now then return nil, "backing off" end
    if self._groundMountLastTry and now - self._groundMountLastTry < Nav.GROUND_MOUNT_REGAP then
        return nil, "tried a moment ago"
    end
    if self._mountPending then return nil, "a summon is already pending" end
    local id = tonumber(AA.Config:Get("nav.ground_mount_id"))
    if not id or id <= 0 then return nil, "no ground mount picked" end
    if AA.IsMounted and AA.IsMounted() then return nil, "mounted" end
    if inCombat() then return nil, "in combat" end
    if AA.SafeBool(false, UnitIsDeadOrGhost, "player") then return nil, "dead" end
    if AA.SafeBool(false, IsSwimming) then return nil, "swimming" end
    if AA.IsOnTaxi and AA.IsOnTaxi("player") then return nil, "on a taxi" end
    if not (AA.IsOutdoors and AA.IsOutdoors()) then return nil, "indoors" end
    return id
end

-- Called by MoveTo on a flightless client right before the ground walk. true =
-- this function owns the leg now (it walks once the summon ends); false = the
-- caller walks at once.
function Nav:_groundMountFirst(x, y, z, gather, gen, dist, gatherLike)
    local now = GetTime()
    local gs = self._groundSummon
    if gs then
        if inCombat() or now - gs.startedAt > Nav.GROUND_MOUNT_MAX_WAIT then
            -- Combat wants the feet now, or the summon outlived any cast:
            -- abandon it (its poll drops itself) and walk.
            self:_groundMountAbandon(inCombat() and "combat" or "summon took too long")
            return false
        end
        -- Casting: the newest ask is what we walk to once it ends.
        gs.cont = { x = x, y = y, z = z, gather = gather, gen = gen }
        return true
    end

    local mountId, why = self:_groundMountWanted(dist, gatherLike, now)
    if not mountId then
        -- Said once per reason: the quest engine re-asks every few seconds.
        if why ~= "short leg" and why ~= "mounted" and why ~= "gather leg" and why ~= "mounts off"
           and why ~= self._groundMountLastWhy then
            AA.Log:Debug(LOG, "ground mount: not summoning (%s)", tostring(why))
        end
        self._groundMountLastWhy = why
        return false
    end

    gs = { startedAt = now, cont = { x = x, y = y, z = z, gather = gather, gen = gen } }
    self._groundSummon = gs
    self._groundMountLastTry = now
    -- The previous leg's Follow is still holding the keys: stop it, or the
    -- first step cancels the cast.
    if AA.Steering then pcall(function() AA.Steering:Stop() end) end
    AA.Log:Debug(LOG, "ground mount: summoning before a %.0f yd walk", tonumber(dist) or 0)

    self:_ensureMounted("ground", function(useGround)
        if self._groundSummon ~= gs then return end   -- Stopped / abandoned
        self._groundSummon = nil
        if useGround then
            self._groundMountBackoffUntil = GetTime() + Nav.GROUND_MOUNT_BACKOFF
        end
        local c = gs.cont
        if stale(self, c.gen) then return end
        self:_startAANavGround(c.x, c.y, c.z, c.gather)
    end, nil, { isStale = function() return self._groundSummon ~= gs end })
    return true
end

-- Drop a pending ground summon: its poll stops on its next tick, and the next
-- try waits out the back-off.
function Nav:_groundMountAbandon(why)
    if not self._groundSummon then return end
    self._groundSummon = nil
    self._groundMountBackoffUntil = GetTime() + Nav.GROUND_MOUNT_BACKOFF
    self._mountPending = false
    if self._mountPollTimer then
        pcall(function() self._mountPollTimer:Cancel() end)
        self._mountPollTimer = nil
    end
    AA.Log:Debug(LOG, "ground mount: summon abandoned (%s)", tostring(why))
end

-- === ROUTE AROUND AGGRO RINGS ============================================
--
-- Spec docs/superpowers/specs/2026-10-07-route-around-rings-design.md, "Bot
-- behaviour". Owner, 2026-10-07: "it tried pathing right through a pack of
-- mobs? so it would have died... i had to stop and move myself" -- a 421 yd
-- travel leg to a turn-in went through the Twilight camp.
--
-- TWO HALVES, and this file owns both:
--
--   PLAN TIME   before every AANav ask of a leg (the first, and every replan)
--               the rings from AA.Aggro:Rings(100) are armed on AA.Nav
--               (Nav:SetAvoid, aa/systems/nav.lua), which writes them into the
--               /session/start body as `avoid`. The server prices them; they
--               are never a wall.
--   LOOK-AHEAD  at 5 Hz while the leg is walked, the next 25 yd of what is
--               LEFT of Steering's polyline is tested against the rings as
--               they are NOW. A ring the server was not told about, or one
--               whose mob has moved more than 5 yd since, asks Steering for a
--               re-plan -- its own replanner, the closure _startAANavGround
--               hands it, so there is still exactly one mover.
--
-- self._avoid is the LEG's state, set by MoveTo and nil for a leg that must
-- never avoid: a combat-owned move is a combat chase, the pull-back walk or a
-- fight-spot move. Everything that can change mid-leg -- the setting, combat, a
-- retreat starting -- is asked again at every arm and every tick.
--
-- A RETREAT LEG IS THE ONE EXCEPTION (tester, 2026-10-09: "when fleeing, bot
-- does not avoid agro rings"; the 2026-10-07 session report: "fled into a
-- fresh camp"). Fleeing says opts.avoidInFlight = true on its own MoveTo and
-- that leg gets self._avoid.retreat: armed and looked ahead of although the
-- character is in combat and a retreat is on. What it routes round is exactly
-- what a retreat must not run into -- AA.Aggro:Rings drops every mob that is
-- already fighting, so the list is the camps NOT yet on us -- less anything in
-- AA.Threat's attacker set (a chaser whose combat flag would not read). WHERE
-- to run is still Fleeing's alone.
--
-- UNREADABLE IS NOT "NOBODY ABOUT". Rings' second return false -> nothing is
-- sent and nothing is re-planned: the leg behaves exactly as it did before
-- this existed.
local AVOID = {
    RANGE      = 100,   -- yd of rings read at plan time and each look
    MAX        = 32,    -- circles per request (the server ignores more)
    MAX_R      = 60,    -- yd: the server drops a bigger circle
    LOOK_YD    = 25,    -- yd of remaining route tested each look
    LOOK_SECS  = 0.2,   -- 5 Hz
    MOVED_YD   = 5,     -- a sent mob this far from where it was sent is news
    BLACK_Z_YD = 15,    -- a blacklist zone ignores what is further above / below its z (the server's rule)
    RING_Z_YD  = 15,    -- ...and so does an aggro ring (avoid_circles.h kVerticalGateYd); the look-ahead uses it
    REPLAN_GAP = 0.5,   -- s between look-ahead re-plans
    REPLAN_MAX = 6,     -- look-ahead re-plans per destination (a COMMITMENT); then it carries on
                        -- (Aggressive has no such count, only REPLAN_GAP_STRICT -- see THE RE-PLAN CAP)
    REPLAN_GAP_STRICT = 2.0, -- s between re-plans at Aggressive once past REPLAN_MAX
    -- The detour cap (Settings > Combat > Avoidance, combat.avoid_detour_pct).
    DETOUR_MIN_YD = 30, -- a way round that adds less than this is always kept
    DETOUR_CHECKS = 3,  -- straight-through comparisons asked per destination, at most
    -- THE COMMITMENT (2026-10-20, see "ONE PLAN PER DESTINATION" below).
    COMMIT_YD   = 15,   -- a new move whose destination is this close to a recent one's continues it
    COMMIT_SECS = 30,   -- ...when that destination was asked for this recently
    COMMIT_LIFE = 120,  -- s: a commitment is forgotten this long after it was made, used or not
    COMMIT_KEEP = 4,    -- destinations remembered at once (two callers alternating keep one each)
    LOOK_EXIT   = 0.85, -- the look-ahead tests a ring at this fraction of its planned radius
    AWAY_SECS   = 1.0,  -- a mob's distance read longer ago than this says nothing about its heading
}
Nav.AVOID = AVOID

-- === THE TUNING (Settings > Combat > Avoidance, 2026-10-15) ==============
--
-- Tester: "avoid agro rings is taking REALLY long paths to avoid mobs". Owner
-- wishlist: "avoid only mobs of certain levels (manual input, 1-2 digit)" and
-- "toggle Elite avoidance regardless of level". Every key is read AT USE TIME
-- (each arm, each look), so a change applies to the leg being walked.
--
--   combat.avoid_level_below  nil = every hostile mob (today). N = only mobs
--                             at least (my level - N); a mob or a player
--                             level that will not read keeps its ring.
--   combat.avoid_elites       true (default): an elite is avoided whatever the
--                             level filter says. false: it is filtered like
--                             any other mob.
--   combat.avoid_ring_pct     50..150, default 100: the radius SENT to the nav
--                             server and tested by the look-ahead. The drawn
--                             ring is NOT scaled -- it is the estimate of how
--                             far the mob notices you, which pull control and
--                             the pull-back walk also use.
--   combat.avoid_range        40..150 yd, default 100 (AVOID.RANGE): how far
--                             from the character rings are collected.
--   combat.avoid_detour_pct   0 = never give up. N: when the way round is more
--                             than N% (and DETOUR_MIN_YD) longer than the way
--                             straight through, this leg stops avoiding.
--
-- A RETREAT LEG IGNORES ALL FIVE: it routes round every camp at full size out
-- to AVOID.RANGE, exactly as before. A flee happens at low health, where a mob
-- below the level filter still kills, and a longer run beats a fresh pull; a
-- retreat that cannot get round already goes bare by itself (retryBare).
local function avoidCfgNum(key, default, lo, hi)
    local v = tonumber(AA.Config:Get(key, default))
    if not v or v ~= v then return default end
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

-- === THE STRENGTH (Settings > Combat > Avoidance, combat.avoid_strength, 2026-11-08) ===
--
-- Owner: rings can be so strict the bot cannot reach what it needs. ONE
-- slider, 1..5, applied ON TOP of avoid_ring_pct / avoid_detour_pct (a tuned
-- value keeps working). 3 = Balanced = exactly the behaviour before it existed.
--   1 Smoothed   still avoids, but only accepts the shortest way round: rings
--                sent at 40%, the detour allowance at 0.1x (100% -> 10%)
--                with a 5 yd floor, so a way round more than a few yards
--                longer than straight through goes bare.
--   5 Aggressive a wide berth: rings at 130%, a 6x detour allowance.
-- Client-only: the server's 8x ring cost is fixed. A retreat leg ignores it.
local STRENGTH = {
    --        ring mult, detour mult, detour floor (yd)
    [1] = { 0.40, 0.10, 5 },
    [2] = { 0.70, 0.50, 15 },
    [3] = { 1.00, 1.00, 30 },
    [4] = { 1.15, 2.50, 30 },
    [5] = { 1.30, 6.00, 30 },
}

-- PURE. level (anything) -> ringMult, detourMult, detourMinYd. Not an integer
-- 1..5 (nil, a string, 2.5, NaN) = 3, today's behaviour.
function Nav._avoidStrengthMods(level)
    local row = STRENGTH[tonumber(level) or 3] or STRENGTH[3]
    return row[1], row[2], row[3]
end

-- PURE. Does the avoidance strength let EVERY quest in the log exempt its mobs
-- from the rings (owner, 2026-11-09)? At 5 (Aggressive) the user asked for a
-- wide berth: only the CURRENT step's mobs (SetWantedMobs) stay exempt there.
-- Tester Le_potato: "avoidance strength at aggressive still going into
-- enemies". An unreadable level is Balanced: today's behaviour.
function Nav._avoidExemptAllQuests(level)
    local n = tonumber(level)
    return not (n and n == n and n >= 5)
end

-- === AGGRESSIVE MEANS NO RING IS CROSSED (2026-11-10) ===
--
-- Owner, 2026-11-10 (tester Le_potato: "set to Aggressive and the bot still
-- walks over mobs"): "when its on aggressive, it should not cross a aggro
-- ring". At 5 the three allowances that let a route cross a ring are gone:
--   * the detour cap (a way round more than 6x longer went bare): none, the
--     way round is taken however long -- as combat.avoid_detour_pct = 0 does;
--   * "Some" mode's crossing of the weakest single mobs: none (cross = 0), so
--     "Some" and a timed quest's relaxation both read as "all" at 5;
--   * the quest-log-wide exemption (Nav._avoidExemptAllQuests).
-- STAYS exempt: the current step's mobs and the mob this leg walks to with its
-- pack (it has to be reached), the explicit modes "Elites only" / "Off" (the
-- user chose them; 5 strengthens "all" and "some" only), the level filter, a
-- retreat leg. When the nav server finds NO ring-free route the bot walks the
-- one it has at once (owner: "if there is simply no other way, walk through")
-- and says why, once. Exactly 5 only: nil / 2.5 / "junk" is Balanced.
function Nav._avoidStrict(level)
    local n = tonumber(level)
    return n ~= nil and n == n and n == 5
end

-- The configured strength as an integer 1..5; anything unreadable is 3.
function Nav._avoidLevel()
    local ok, v = pcall(AA.Config.Get, AA.Config, "combat.avoid_strength", 3)
    local n = ok and tonumber(v) or nil
    if n and STRENGTH[n] then return n end
    return 3
end

-- WHY A ROUTE CROSSES A RING, or a ring is left uncrossed only by a rule
-- (Debug lines, rate limited per reason and destination, never per tick).
Nav.AVOID_WHY = { ["step-exempt"] = true, ["destination-pack"] = true, ["detour-cap"] = true,
                  ["mode"] = true, ["level-filter"] = true, ["no-route-fallback"] = true,
                  ["retreat"] = true, ["replan-uncapped"] = true }

-- === THE RE-PLAN CAP, LIFTED AT AGGRESSIVE (2026-11-10) ===
--
-- Owner, 2026-11-10: at Aggressive "a route must never cross an aggro ring
-- unless there is simply NO other way". The look-ahead gave up after
-- REPLAN_MAX (6) re-plans per destination and then walked through any ring
-- ahead even with a ring-free route available. At 5 that COUNT is gone (a
-- non-retreat leg only; 1-4 and every retreat keep the 6). What bounds it:
--   * RATE: REPLAN_GAP (0.5 s) as before, REPLAN_GAP_STRICT (2 s) once past
--     the old six, so a camp cannot make the nav server a metronome;
--   * NO OTHER WAY: the nav server answering the SAME ring-crossing route
--     (same crossings, same length) twice in a row means no ring-free route
--     exists; the destination is marked (noWay), the look stops, the bot walks
--     the route it has (why=no-route-fallback). A ring-free answer clears it.
function Nav._avoidReplanOK(level, replans, retreat)
    if retreat ~= true and Nav._avoidStrict(level) then return true end
    return (tonumber(replans) or 0) < AVOID.REPLAN_MAX
end
function Nav._avoidReplanGap(level, replans, retreat)
    if retreat ~= true and Nav._avoidStrict(level) and (tonumber(replans) or 0) >= AVOID.REPLAN_MAX then
        return AVOID.REPLAN_GAP_STRICT
    end
    return AVOID.REPLAN_GAP
end
-- PURE (given `st`). Note one answer; true when it repeats the one before.
function Nav._avoidNoteAnswer(st, crossed, total)
    if type(st) ~= "table" then return false end
    if type(crossed) ~= "number" or crossed <= 0 then st.crossSig, st.noWay = nil, nil return false end
    local sig = string.format("%d|%d", crossed, (type(total) == "number" and total == total and total > -1e9 and total < 1e9) and math.floor(total + 0.5) or -1)
    if st.crossSig == sig then st.noWay = true return true end
    st.crossSig = sig
    return false
end
local WHY_GAP_SECS = 30
Nav._avoidWhyBook = Nav._avoidWhyBook or {}

-- PURE (given `book`). May this (reason, destination) line go out at `now`?
function Nav._avoidWhyAllow(book, key, now, gap)
    if type(book) ~= "table" or type(key) ~= "string" or type(now) ~= "number" then return false end
    local last = book[key]
    if last and (now - last) >= 0 and (now - last) < (gap or WHY_GAP_SECS) then return false end
    local n = 0
    for _ in pairs(book) do n = n + 1 end
    if n >= 64 then for k in pairs(book) do book[k] = nil end end
    book[key] = now
    return true
end

-- PURE. "A, B, C (+2)" of the ring names (unwrapped; "a mob" when unreadable).
function Nav._avoidNames(rings, max)
    local out, seen, extra = {}, {}, 0
    max = max or 4
    for i = 1, #(rings or {}) do
        local n = type(rings[i]) == "table" and rings[i].name or nil
        if AA.Unwrap and n ~= nil then
            local okU, plain = pcall(AA.Unwrap, n)
            n = okU and plain or nil
        end
        n = type(n) == "string" and n or "a mob"
        if not seen[n] then
            seen[n] = true
            if #out < max then out[#out + 1] = n else extra = extra + 1 end
        end
    end
    local s = table.concat(out, ", ")
    if extra > 0 then s = s .. " (+" .. extra .. ")" end
    return s
end

-- PURE. The line. `reason` is one of Nav.AVOID_WHY; `extra` is free text.
function Nav._avoidWhyLine(reason, level, mode, names, extra)
    return string.format("aggro rings [why=%s strength=%s mode=%s]: %s%s", tostring(reason),
        tostring(level), tostring(mode), (names and names ~= "") and names or "no mob named",
        extra and (" -- " .. extra) or "")
end

-- Say it, at most once per (reason, destination) per WHY_GAP_SECS.
-- === A ROGUE STEALTHS THROUGH A RING IT CANNOT GO ROUND (2026-11-20, classic) ===
--
-- Live, Westfall L15: every way to the Riverpaw Miners crossed a camp of 5-6
-- Defias, and a walk to a search point passed 4 yd from three Trappers -- eleven
-- deaths in an hour, each a pack pulled on the way in. When the only route crosses
-- a ring whose edge is within STEALTH_NEAR_YD, a Rogue that is out of combat,
-- alive, not mounted, knows Stealth and is DEFINITELY not stealthed casts Stealth
-- (an unreadable IsStealthed is a question: casting while hidden toggles it off).
-- Once per leg. true when Stealth was cast.
Nav.STEALTH_NEAR_YD = 40
Nav.STEALTH_ID = 1784
function Nav:_stealthThrough(rings)
    if not (AA.Flavour and AA.Flavour.IsClassic and AA.Flavour:IsClassic() == true) then return false end
    local H = AA.Host
    if not H then return false end
    local ok = pcall(function()
        local _, cls = UnitClass("player")
        cls = AA.Unwrap and AA.Unwrap(cls) or cls
        if cls ~= "ROGUE" then error("not a rogue", 0) end
        if AA.SafeBool(true, UnitAffectingCombat, "player") then error("in combat", 0) end
        if AA.SafeBool(true, UnitIsDeadOrGhost, "player") then error("dead", 0) end
        if AA.SafeBool(true, IsMounted) then error("mounted", 0) end
        local known = H.IsPlayerSpell and H.IsPlayerSpell(Nav.STEALTH_ID)
        if (AA.Unwrap and AA.Unwrap(known) or known) ~= true then error("no Stealth", 0) end
        local hidden = H.IsStealthed and H.IsStealthed()
        hidden = AA.Unwrap and AA.Unwrap(hidden) or hidden
        if hidden ~= false then error("already hidden (or unreadable)", 0) end
    end)
    if not ok then return false end
    local px, py = playerPos()
    if type(px) ~= "number" then return false end
    local near
    for i = 1, type(rings) == "table" and #rings or 0 do
        local g = rings[i]
        if type(g) == "table" and not g.black and type(g.x) == "number" and type(g.y) == "number" then
            local edge = ((g.x - px) ^ 2 + (g.y - py) ^ 2) ^ 0.5 - (tonumber(g.r) or 0)
            if edge <= Nav.STEALTH_NEAR_YD then near = g break end
        end
    end
    if not near then return false end
    local cast = pcall(function()
        if not (type(H.Unlock) == "function" and type(H.CastSpellByID) == "function") then
            error("Host.Unlock/CastSpellByID unavailable", 0)
        end
        H.Unlock(H.CastSpellByID, Nav.STEALTH_ID)
    end)
    if cast then
        local n = near.name
        if AA.Unwrap then pcall(function() n = AA.Unwrap(n) end) end
        AA.Log:Info(LOG, "stealth: the only way crosses aggro range (%s), sneaking through.", tostring(n or "a mob"))
        self:_stealthWatch()
    end
    return cast
end

-- ...AND STEPS OUT OF IT ONCE PAST (owner, 2026-11-20: "walks hella slow when its stealthed
-- and no where near mobs"). Only a Stealth this file cast: once a second, out of combat and
-- still hidden, with no aggro ring's edge within STEALTH_NEAR_YD for STEALTH_CLEAR_SECS, or
-- the route over, Stealth is cast again (it toggles off). A rotation's own pre-pull Stealth
-- is never touched (the watch ends the moment we are not hidden, or a fight starts).
Nav.STEALTH_CLEAR_SECS = 3
function Nav:_stealthWatch()
    if self._stealthTicker then return end
    local clearSince
    local function stop()
        if self._stealthTicker and self._stealthTicker.Cancel then pcall(self._stealthTicker.Cancel, self._stealthTicker) end
        self._stealthTicker = nil
    end
    self._stealthTicker = C_Timer.NewTicker(1, function()
        local H = AA.Host
        local hidden
        pcall(function() hidden = H.IsStealthed and H.IsStealthed(); hidden = AA.Unwrap and AA.Unwrap(hidden) or hidden end)
        if hidden ~= true or AA.SafeBool(true, UnitAffectingCombat, "player") then return stop() end
        local near = false
        local px, py = playerPos()
        local rings = self:_avoidRingsRaw(Nav.STEALTH_NEAR_YD + 40)
        if type(px) ~= "number" or not rings then near = true            -- cannot tell: stay hidden
        else
            for i = 1, #rings do
                local g = rings[i]
                if type(g) == "table" and type(g.x) == "number" and type(g.y) == "number"
                    and ((g.x - px) ^ 2 + (g.y - py) ^ 2) ^ 0.5 - (tonumber(g.r) or 0) <= Nav.STEALTH_NEAR_YD then
                    near = true break
                end
            end
        end
        local now = GetTime()
        local moving = self:IsNavigating()
        -- Arrived among mobs (a kill target, most likely): the rotation's opener wants the
        -- Stealth. Stop watching, leave it on.
        if near and not moving then return stop() end
        if near then clearSince = nil return end
        clearSince = clearSince or now
        if (now - clearSince) < Nav.STEALTH_CLEAR_SECS and moving then return end
        local ok = pcall(function() H.Unlock(H.CastSpellByID, Nav.STEALTH_ID) end)
        if ok then AA.Log:Info(LOG, "stealth: past the camp, stepping out of Stealth.") end
        stop()
    end)
end

function Nav:_avoidWhy(reason, rings, extra)
    local d = self._destination
    local t = GetTime and GetTime()
    local key = tostring(reason) .. "|" .. (d and string.format("%d,%d", math.floor((d.x or 0) / 10),
        math.floor((d.y or 0) / 10)) or "-")
    if not Nav._avoidWhyAllow(Nav._avoidWhyBook, key, t, WHY_GAP_SECS) then return end
    AA.Log:Debug(LOG, "%s", Nav._avoidWhyLine(reason, Nav._avoidLevel(), Nav._avoidMode(),
        type(rings) == "string" and rings or Nav._avoidNames(rings), extra))
end

function Nav._avoidSettings()
    local below = tonumber(AA.Config:Get("combat.avoid_level_below", nil))
    if below and below == below then
        below = math.floor(below)
        if below < 0 then below = 0 elseif below > 99 then below = 99 end
    else
        below = nil
    end
    local rawLevel = AA.Config:Get("combat.avoid_strength", 3)
    local ringMult, detourMult, detourMin = Nav._avoidStrengthMods(rawLevel)
    local detour = avoidCfgNum("combat.avoid_detour_pct", 100, 0, 1000) * detourMult
    local strict = Nav._avoidStrict(rawLevel)
    if strict then detour = 0 end   -- Aggressive: no detour cap, the way round is taken however long
    local scale = avoidCfgNum("combat.avoid_ring_pct", 100, 50, 150) / 100
    if ringMult ~= 1 then scale = math.max(0.3, math.min(2.0, scale * ringMult)) end
    return {
        below  = below,
        elites = AA.Config:Get("combat.avoid_elites", true) ~= false,
        scale  = scale,
        range  = avoidCfgNum("combat.avoid_range", AVOID.RANGE, 40, 150),
        detour = (detour > 0) and detour or nil,
        detourMin = detourMin,
        strict = strict,
    }
end

-- === THE MODE (Settings > Combat > Avoidance, combat.avoid_mode, 2026-10-20) ===
--
-- Owner, 2026-10-20: "add some options for aggro rings ... avoid all, avoid
-- elites, avoid some (allow intersection of 1-2 rings ...) or per path, avoid
-- no aggro rings = avoidance off".
--
--   all     every ring the filters above leave (the behaviour until now; default)
--   elites  only the rings of elite, rare-elite and world-boss mobs. A mob
--           whose classification will not read is treated as NOT elite, and
--           that is said once (a nil is a question; this mode asks for the
--           sure ones only)
--   some    as "all", but each destination's route may walk through up to
--           combat.avoid_cross (1-2) rings: the weakest SINGLE mobs on the
--           straight line to it -- not elite, no other mob within
--           PullControl's pack link, lowest level first. Picked once per
--           destination (the commitment), so the choice does not wander
--   off     no avoidance at all (the old "Route around aggro rings" unticked;
--           combat.avoid_rings = false still reads as this)
--
-- A RETREAT LEG ignores the mode -- it goes round every camp in ALL modes,
-- Off included (coordinator ruling 2026-10-20: running into a second pack
-- while fleeing is how characters die). Until then an unticked checkbox
-- turned a retreat's avoidance off too.
Nav.AVOID_MODES = { all = true, elites = true, some = true, off = true }

-- A TIMED QUEST'S LEG (QuestEngine:_routeTick, 2026-10-20) may relax "all" to
-- "some" -- walk through the weakest single ring rather than the long way
-- round with a clock running. Refreshed every route tick; dead after 3 s, so
-- it can never outlive the leg. Never tightens a mode and never touches the
-- other three.
local AVOID_OVERRIDE_SECS = 3
function Nav._avoidMode()
    local m = AA.Config:Get("combat.avoid_mode", nil)
    if not (type(m) == "string" and Nav.AVOID_MODES[m]) then
        m = (AA.Config:Get("combat.avoid_rings", true) == false) and "off" or "all"
    end
    if m == "all" then
        local o = Nav._avoidOverride
        local t = GetTime and GetTime()
        if type(o) == "table" and o.mode == "some" and type(o.at) == "number"
            and type(t) == "number" and (t - o.at) >= 0 and (t - o.at) < AVOID_OVERRIDE_SECS then
            return "some"
        end
    end
    return m
end

function Nav._avoidCrossN()
    return math.floor(avoidCfgNum("combat.avoid_cross", 1, 1, 2))
end

-- PURE. How many rings "Some" may cross: combat.avoid_cross (n), but none at
-- Aggressive (2026-11-10, see AGGRESSIVE MEANS NO RING IS CROSSED).
function Nav._avoidCrossBudget(n, level)
    if Nav._avoidStrict(level) then return 0 end
    return tonumber(n) or 0
end

-- PURE (but for the one log line). Elites only.
function Nav._avoidElitesOnly(rings)
    if type(rings) ~= "table" then return rings end
    local out, unread = {}, 0
    for i = 1, #rings do
        local g = rings[i]
        if type(g) == "table" then
            if g.elite == true then
                out[#out + 1] = g
            elseif g.cls == nil then
                unread = unread + 1
            end
        end
    end
    if unread > 0 and not Nav._avoidClsLogged then
        Nav._avoidClsLogged = true
        if AA.Log and AA.Log.Info then
            AA.Log:Debug(LOG, "aggro rings (Elites only): %d mob(s) whose classification would not read "
                .. "are treated as not elite", unread)
        end
    end
    return out
end

-- (finite() is declared further down; this block runs before it is in scope.)
local function isFinite(v)
    return type(v) == "number" and v == v and v > -1e7 and v < 1e7 and (v - v) == 0
end

-- PURE. "Some": the guids (a set, at most n) of the rings a route to
-- (ex, ey) from (px, py) may walk through. Only a ring the straight line
-- enters; never an elite; never a mob with company (another ring's mob
-- within linkYd); a known level before an unreadable one, lowest first, then
-- the nearest. Returns the set and the chosen rings in order.
function Nav._avoidPickCross(rings, n, px, py, ex, ey, linkYd)
    local set, picked = {}, {}
    if type(rings) ~= "table" or not (isFinite(px) and isFinite(py) and isFinite(ex) and isFinite(ey)) then
        return set, picked
    end
    n = tonumber(n) or 0
    if n <= 0 then return set, picked end
    local link2 = (tonumber(linkYd) or 18) ^ 2
    local onLine = AA.Aggro and AA.Aggro.SegmentHits and AA.Aggro.SegmentHits(px, py, ex, ey, rings) or {}
    local cand = {}
    for i = 1, #onLine do
        local g = onLine[i]
        if g.guid ~= nil and g.elite ~= true and isFinite(g.x) and isFinite(g.y) then
            local solo = true
            for j = 1, #rings do
                local h = rings[j]
                if h ~= g and isFinite(h.x) and isFinite(h.y) and (h.x - g.x) ^ 2 + (h.y - g.y) ^ 2 <= link2 then
                    solo = false
                    break
                end
            end
            if solo then
                cand[#cand + 1] = { g = g, lvl = tonumber(g.level), d2 = (g.x - px) ^ 2 + (g.y - py) ^ 2 }
            end
        end
    end
    table.sort(cand, function(a, b)
        if (a.lvl ~= nil) ~= (b.lvl ~= nil) then return a.lvl ~= nil end
        if a.lvl and b.lvl and a.lvl ~= b.lvl then return a.lvl < b.lvl end
        return a.d2 < b.d2
    end)
    for i = 1, math.min(n, #cand) do
        set[cand[i].g.guid] = true
        picked[#picked + 1] = cand[i].g
    end
    return set, picked
end

-- PURE. The rings this leg routes round, given the settings `s` (as
-- _avoidSettings returns them) and the player's level (nil = unreadable).
-- Returns the SAME list when nothing is filtered or scaled, so a default
-- setup is today's list, table for table; otherwise a new list, and a scaled
-- ring is a COPY (the original is AA.Aggro's cached entry, which the drawing
-- and pull control read).
function Nav._avoidFilter(rings, s, pLevel)
    if type(rings) ~= "table" or type(s) ~= "table" then return rings end
    local scale = tonumber(s.scale) or 1
    local below = tonumber(s.below)
    local floorLvl = (below and type(pLevel) == "number" and pLevel > 0) and (pLevel - below) or nil
    if not floorLvl and scale == 1 then return rings end
    local out = {}
    for i = 1, #rings do
        local g = rings[i]
        local keep = true
        if floorLvl and type(g) == "table" and not (g.elite == true and s.elites ~= false) then
            local lvl = tonumber(g.level)
            -- An unreadable level is a question: the ring stays.
            if lvl and lvl > 0 and lvl < floorLvl then keep = false end
        end
        if keep then
            if scale ~= 1 and type(g) == "table" and type(g.r) == "number" then
                local c = {}
                for k, v in pairs(g) do c[k] = v end
                c.r = math.min(g.r * scale, AVOID.MAX_R)
                g = c
            end
            out[#out + 1] = g
        end
    end
    return out
end

-- PURE. Is a route of `ringed` yd too long against `plain` yd, at `pct`%?
-- `minYd` (the strength's detour floor) defaults to AVOID.DETOUR_MIN_YD.
function Nav._avoidTooLong(ringed, plain, pct, minYd)
    if type(ringed) ~= "number" or type(plain) ~= "number" or type(pct) ~= "number" then return false end
    if pct <= 0 or plain < 0 then return false end
    if type(minYd) ~= "number" then minYd = AVOID.DETOUR_MIN_YD end
    return ringed > plain * (1 + pct / 100) and (ringed - plain) > minYd
end

-- A world coordinate or a radius: a real number of sane size. Written as a
-- RANGE test, not a comparison with math.huge: the vendored tools/lua51 build
-- answers 1/0 == math.huge FALSE. (That build also compares NaN equal to
-- everything, so no offline test can show the NaN half; v == v and v - v == 0
-- are what drop it on the client's IEEE compare.)
local function finite(v)
    return type(v) == "number" and v == v and v > -1e7 and v < 1e7 and (v - v) == 0
end

local function tenth(v) return math.floor(v * 10 + 0.5) / 10 end

-- The sendable entries of `list`, nearest to (px, py) first.
local function avoidNearest(list, px, py)
    local keep = {}
    for i = 1, #(list or {}) do
        local g = list[i]
        if type(g) == "table" and finite(g.x) and finite(g.y) and finite(g.r)
            and g.r > 0 and g.r <= AVOID.MAX_R then
            local dx, dy = g.x - px, g.y - py
            keep[#keep + 1] = { g = g, d2 = dx * dx + dy * dy }
        end
    end
    table.sort(keep, function(a, b) return a.d2 < b.d2 end)
    return keep
end

-- PURE. rings -> circles { { x, y, z, r }, ... } nearest to (px, py) first, at
-- most AVOID.MAX, plus the rings they came from in the same order. An entry
-- the server would drop (non-finite, r <= 0, r > 60) is never sent.
--
-- `forced` (2026-11-11, grind blacklist zones; spec 2026-11-11-grind-blacklist-
-- zones-design.md): circles { x, y, z, r } that go FIRST, nearest first, so it
-- is the aggro rings that are trimmed to fit the 32. nil: exactly as before.
function Nav._avoidCircles(rings, px, py, forced)
    local keep = avoidNearest(rings, px, py)
    local first = forced and avoidNearest(forced, px, py) or {}
    local circles, from = {}, {}
    local function add(g)
        local n = #circles + 1
        circles[n] = { tenth(g.x), tenth(g.y), tenth(finite(g.z) and g.z or 0), tenth(g.r) }
        from[n] = g
    end
    for i = 1, math.min(#first, AVOID.MAX) do add(first[i].g) end
    local nForced = #circles
    for i = 1, #keep do
        if #circles >= AVOID.MAX then break end
        add(keep[i].g)
    end
    return circles, from, nForced
end

-- PURE. The blacklist circles a RETREAT may carry: none that holds (px, py,
-- pz) -- 2D inside r, within AVOID.BLACK_Z_YD of its z (an unreadable z on
-- either side is tested flat). Fleeing judges every ringed answer, and a zone
-- the character is standing in is crossed by every way out, so carrying it
-- would refuse them all in turn. An unreadable position cannot say which zone
-- holds us: none goes. nil when nothing is left.
function Nav._avoidBlackForRetreat(black, px, py, pz)
    if type(black) ~= "table" or not (finite(px) and finite(py)) then return nil end
    local out
    for i = 1, #black do
        local g = black[i]
        if type(g) == "table" and finite(g.x) and finite(g.y) and finite(g.r) then
            local dx, dy = g.x - px, g.y - py
            local inside = (dx * dx + dy * dy) <= g.r * g.r
            if inside and finite(pz) and finite(g.z) and math.abs(pz - g.z) > AVOID.BLACK_Z_YD then
                inside = false
            end
            if not inside then
                out = out or {}
                out[#out + 1] = g
            end
        end
    end
    return out
end

-- The running grind route's blacklist circles ({ x, y, z, r, label }, cached by
-- AA.GrindMode -- not copied here), or nil: no grind run, no zones, no
-- GrindMode, or a throw. Questing and every other script never see them.
-- Classic flavours only (the zones are a Forever feature): nil -- an
-- unrecognised client -- is not an affirmative.
local function avoidBlacklist()
    if not (AA.Flavour and AA.Flavour.IsClassic and AA.Flavour:IsClassic() == true) then return nil end
    local GM = AA.GrindMode
    if type(GM) ~= "table" or type(GM.BlacklistCircles) ~= "function" then return nil end
    local ok, c = pcall(GM.BlacklistCircles, GM)
    if ok and type(c) == "table" and #c > 0 then return c end
    return nil
end

-- May this leg avoid RIGHT NOW? Asked at every arm and every look.
function Nav:_avoidAllowed()
    if not self._avoid then return false end
    -- Off is off for every leg but a retreat: running into a second pack while
    -- fleeing is how characters die, so a retreat avoids whatever the setting.
    if Nav._avoidMode() == "off" and self._avoid.retreat ~= true then return false end
    -- Classic flavours only for now (spec). nil -- an unrecognised client --
    -- is not an affirmative.
    if not (AA.Flavour and AA.Flavour.IsClassic and AA.Flavour:IsClassic() == true) then return false end
    -- A retreat leg (opts.avoidInFlight) is in combat by definition.
    local retreat = self._avoid.retreat == true
    if not retreat and inCombat() then return false end
    -- A ghost cannot be attacked. Owner, 2026-10-09: "during death run, we can
    -- enter the agro rings, as we are dead, it dont matter" -- the corpse run
    -- was detouring and re-planning round mobs that could not touch it. WHERE
    -- to resurrect is Recovery's question, not this file's. Only a plain true
    -- stands the avoidance down; an unreadable answer keeps it.
    do
        local okD, dead = pcall(function()
            return UnitIsDeadOrGhost and UnitIsDeadOrGhost("player")
        end)
        if okD then
            if AA.Unwrap then
                local okU, plain = pcall(AA.Unwrap, dead)
                if okU then dead = plain end
            end
            if dead == true then return false end
        end
    end
    -- A retreat owns the feet: no OTHER leg avoids while one is on. Read off
    -- the fields rather than through IsFleeing(), which also retires a stale
    -- retreat -- not this file's job.
    if retreat then return true end
    local F = AA.Fleeing
    if type(F) == "table" and (F._fleeing or F._retreat) then return false end
    return true
end

-- === THE MOBS THE STEP WANTS (2026-10-20) ================================
--
-- Owner, 2026-10-20: "why did the bot just avoid an aggro ring of a quest
-- mob?" Guide 06-12 Mulgore, step 22 "work 766" (Mazzranache, 0/1 Swoop
-- Gizzard), aa.log 18:23:
--
--   aggro ring ahead on the route (Swoop, 41 yd off) -- re-planning round it (1 of 6)
--
-- Only the leg's own target (opts.avoidExceptGuid) was ever left out, so a
-- walk across the hunting ground went round the very mobs the step is there
-- to kill. Walking into their rings is how they are pulled; WHICH ones are
-- engaged stays the quest engine's pull logic (least-linked first, max pull,
-- pack and camp rules).
--
-- THE QUEST ENGINE SAYS WHO, navigation never reads quest state: it calls
-- Nav:SetWantedMobs({ label = "step 22", match = fn(ring) -> wanted,
-- eliteOk }) every route tick of a step with open kill/loot work, and the
-- spec lapses WANTED_SECS after the last call. Still avoided:
--   * an elite, unless match says the objective is that elite (eliteOk)
--   * a wanted mob whose pack (PullControl.Pack) is bigger than max pull, or
--     has an elite in it it was not cleared for -- and the pack's other mobs
--     are never exempted by a wanted neighbour
--   * EVERYTHING on a retreat leg (_avoidRings returns the raw list there)
local WANTED_SECS = 6
function Nav:SetWantedMobs(spec)
    if type(spec) ~= "table" or type(spec.match) ~= "function" then
        Nav._wanted = nil
        return
    end
    local t = GetTime and GetTime()
    Nav._wanted = { label = spec.label, match = spec.match,
                    at = type(t) == "number" and t or 0,
                    secs = tonumber(spec.secs) or WANTED_SECS }
end

function Nav._wantedLive(now)
    local w = Nav._wanted
    if type(w) ~= "table" or type(now) ~= "number" then return nil end
    local age = now - (w.at or 0)
    if age < 0 or age >= (w.secs or WANTED_SECS) then return nil end
    return w
end

-- PURE (match aside). rings -> the rings still avoided, and the wanted ones
-- left out (in ring order). A match that throws is "not wanted".
function Nav._avoidWanted(rings, w, maxPull)
    if type(rings) ~= "table" or type(w) ~= "table" or type(w.match) ~= "function" then
        return rings, {}
    end
    maxPull = tonumber(maxPull) or 2
    local PC = AA.PullControl
    local out, freed = {}, {}
    for i = 1, #rings do
        local g = rings[i]
        local free = false
        if type(g) == "table" then
            local okM, want, eliteOk = pcall(w.match, g)
            if okM and want == true and (g.elite ~= true or eliteOk == true) then
                local members, packElite
                if PC and PC.Pack then
                    local okP, m, e = pcall(PC.Pack, g, rings)
                    if okP then members, packElite = m, e end
                end
                -- A pack that cannot be told is a question: keep avoiding.
                if type(members) == "table" and (1 + #members) <= maxPull then
                    local otherElite = false
                    if packElite == true then
                        for j = 1, #members do
                            if members[j].elite == true then otherElite = true break end
                        end
                    end
                    free = not otherElite
                end
            end
        end
        if free then freed[#freed + 1] = g else out[#out + 1] = g end
    end
    return out, freed
end

-- The rings to avoid as they are now, less the mob this leg is walking to and
-- its pack, then filtered and sized by the settings (not on a retreat leg).
-- nil when they cannot be read.
function Nav:_avoidRings()
    local retreat = self._avoid and self._avoid.retreat
    if retreat then
        local raw = self:_avoidRingsRaw(AVOID.RANGE)
        if raw and #raw > 0 then
            self:_avoidWhy("retreat", raw, "a retreat ignores strength, mode, filters and exemptions: every ring is routed round")
        end
        return raw
    end
    local s = Nav._avoidSettings()
    local rings = self:_avoidRingsRaw(s.range)
    if not rings then return nil end
    -- GRINDING: THE MOBS INSIDE THE GRIND'S OWN CIRCLE ARE NOT AVOIDED (tester,
    -- 2026-11-10: "a lot of back and forth ... the avoidance is flagging mobs
    -- during grind too"). Those mobs are what the grind came for; routing round
    -- them is the back and forth. An ELITE stays avoided (grind never picks one),
    -- and a ring whose position cannot be read stays too (a nil is a question).
    do
        local GM = AA.GrindMode
        if GM and GM.AvoidExemptCircle then
            local okC, c = pcall(GM.AvoidExemptCircle, GM)
            if okC and type(c) == "table" and tonumber(c.r) then
                local kept, dropped = {}, 0
                for i = 1, #rings do
                    local g = rings[i]
                    local inside = false
                    if type(g) == "table" and g.elite ~= true and type(g.x) == "number" and type(g.y) == "number" then
                        local dx, dy = g.x - c.x, g.y - c.y
                        inside = (dx * dx + dy * dy) <= (c.r * c.r)
                    end
                    if inside then dropped = dropped + 1 else kept[#kept + 1] = g end
                end
                if dropped > 0 then
                    rings = kept
                    if not Nav._grindAvoidSaid then
                        Nav._grindAvoidSaid = true
                        AA.Log:Debug(LOG, "aggro rings: grinding -- %d mob(s) inside the grind circle (%.0f yd) are not avoided", dropped, c.r)
                    end
                end
            end
        end
    end
    -- THE STEP'S OWN MOBS ARE NOT AVOIDED (see SetWantedMobs).
    local w = Nav._wantedLive(GetTime and GetTime())
    -- ... AND NEITHER IS ANY MOB OF A QUEST WE HAVE, whichever step is active
    -- (owner, 2026-11-09). The quest engine answers; a throw or a nil is no
    -- extra exemption, never "avoid everything".
    do
        local QE = AA.QuestEngine
        local okLv, lv = pcall(AA.Config.Get, AA.Config, "combat.avoid_strength", 3)
        local allQuests = Nav._avoidExemptAllQuests(okLv and lv or nil)
        if not allQuests and not Nav._avoidScopeSaid then
            Nav._avoidScopeSaid = true
            AA.Log:Debug(LOG, "aggro rings: avoidance strength is Aggressive -- only the current step's mobs are walked into, not every quest in the log")
        end
        if allQuests and type(QE) == "table" and type(QE.AvoidExemptMatch) == "function" then
            local stepMatch = w and w.match
            local label = w and w.label or "quests in the log"
            w = { label = label, at = w and w.at or 0, secs = w and w.secs,
                  match = function(g)
                      if stepMatch then
                          local okS, a, e = pcall(stepMatch, g)
                          if okS and a == true and e == true then return true, true end
                          if okS and a == true then
                              local okQ, a2, e2 = pcall(QE.AvoidExemptMatch, g)
                              return true, (okQ and a2 == true and e2 == true) or false
                          end
                      end
                      local okQ, a, e = pcall(QE.AvoidExemptMatch, g)
                      if okQ and a == true then return true, e end
                      return false
                  end }
        end
    end
    if w then
        local maxPull = 2
        local PC = AA.PullControl
        if PC and PC.MaxPull then
            local okX, v = pcall(PC.MaxPull, PC)
            if okX and tonumber(v) then maxPull = tonumber(v) end
        end
        local freed
        rings, freed = Nav._avoidWanted(rings, w, maxPull)
        local a = self._avoid
        if a and #freed > 0 and not a.wantedSaid then
            a.wantedSaid = true
            local names, seenN = {}, {}
            for i = 1, #freed do
                local n = freed[i].name
                if AA.Unwrap then
                    local okU, plain = pcall(AA.Unwrap, n)
                    n = okU and plain or nil
                end
                n = type(n) == "string" and n or "a mob"
                if not seenN[n] then seenN[n] = true; names[#names + 1] = n end
            end
            AA.Log:Debug(LOG, "aggro rings: not avoiding %d quest mob(s) for %s (%s)", #freed,
                tostring(w.label or "the quest"), table.concat(names, ", "))
            self:_avoidWhy("step-exempt", table.concat(names, ", "),
                "wanted by " .. tostring(w.label or "the quest") .. ", walked into on purpose")
        end
    end
    -- Filtered AFTER the target's pack is taken out: pack membership is about
    -- who joins a pull, which a level filter does not change.
    local pLevel
    if s.below then
        local okL, v = pcall(UnitLevel, "player")
        if okL then
            if AA.UnwrapNum then
                local okU, n = pcall(AA.UnwrapNum, v)
                v = okU and n or nil
            end
            pLevel = tonumber(v)
        end
    end
    local beforeFilter = rings
    rings = Nav._avoidFilter(rings, s, pLevel)
    if self._avoid and #beforeFilter > #rings then
        self:_avoidWhy("level-filter", Nav._avoidDropped(beforeFilter, rings), "below the level filter, not routed round")
    end
    if Nav._avoidMode() == "elites" then
        local beforeElites = rings
        rings = Nav._avoidElitesOnly(rings)
        if self._avoid and #beforeElites > #rings then
            self:_avoidWhy("mode", Nav._avoidDropped(beforeElites, rings), "Elites only: normal mobs are not routed round")
        end
    end
    return rings
end

-- PURE. The rings of `before` whose guid is missing from `after` (a ring with
-- no guid cannot be matched and is never reported).
function Nav._avoidDropped(before, after)
    local have, out = {}, {}
    for i = 1, #(after or {}) do
        local g = after[i]
        if type(g) == "table" and g.guid ~= nil then have[g.guid] = true end
    end
    for i = 1, #(before or {}) do
        local g = before[i]
        if type(g) == "table" and g.guid ~= nil and not have[g.guid] then out[#out + 1] = g end
    end
    return out
end

function Nav:_avoidRingsRaw(range)
    local Aggro = AA.Aggro
    if not (Aggro and Aggro.Rings) then return nil end
    local ok, rings, readable = pcall(Aggro.Rings, Aggro, range)
    if not ok or type(rings) ~= "table" or readable ~= true then return nil end
    -- A RETREAT LEG: NEVER A MOB THAT IS ALREADY ON US. Rings drops a mob
    -- whose own combat flag reads true, and keeps one whose flag will not read
    -- (a nil is a question). A chaser kept that way stands on top of the
    -- character and its circle would price the very ground the run starts on,
    -- so AA.Threat's attacker set is the second answer. A set that cannot be
    -- read (nil, or a throw) leaves the list as Rings gave it.
    if self._avoid and self._avoid.retreat then
        local set
        pcall(function()
            set = AA.Threat and AA.Threat.AttackerSet and AA.Threat:AttackerSet() or nil
        end)
        if type(set) == "table" then
            local out = {}
            for i = 1, #rings do
                local g = rings[i]
                if not (g.guid ~= nil and set[g.guid]) then out[#out + 1] = g end
            end
            rings = out
        end
    end
    local except = self._avoid and self._avoid.except
    if except == nil then return rings end
    local target, at
    for i = 1, #rings do
        if rings[i].guid ~= nil and rings[i].guid == except then target, at = rings[i], i break end
    end
    if not target then return rings end
    local skip
    local PC = AA.PullControl
    if PC and PC.Pack then
        local okP, _, _, taken = pcall(PC.Pack, target, rings)
        if okP and type(taken) == "table" then skip = taken end
    end
    skip = skip or { [at] = true }
    local out, left = {}, {}
    for i = 1, #rings do
        if not skip[i] then out[#out + 1] = rings[i] else left[#left + 1] = rings[i] end
    end
    -- Not an exemption of the step: the mob this leg walks TO, at every strength.
    if #left > 0 then
        self:_avoidWhy("destination-pack", left, "the mob being walked to and its pack, never routed round")
    end
    return out
end

local function avoidLog(fmt, ...)
    if AA.Log and AA.Log.Info then AA.Log:Debug(LOG, fmt, ...) end
end

-- === ONE PLAN PER DESTINATION (2026-10-20) ===============================
--
-- Owner, 2026-10-20: "we need some better way of pathing around aggro rings
-- too, the bot seems VERY indecisive sometimes ... kept going back and forth
-- loads, eventually found a clearing and ran in". Measured from that evening's
-- logs (Durotar, Tiragarde Keep, quest "For Honor"), the indecision was not
-- the server's -- every one of its answers was sound -- it was THIS file
-- forgetting what it had decided:
--
--   * Every MoveTo was a new leg, and the quest layer re-issues its move every
--     1-3 s (a target that steps 3 yd is a new destination). Each new leg
--     re-read the rings, re-asked round them and re-ran the detour cap. 23:57:08
--     the cap said "the way round is 407 yd, straight through is 194 -- not
--     avoiding on this leg"; five seconds later a move to the SAME spot asked
--     round the rings again. 23:59:52-58: 13 asks in 6 s at the Keep, the
--     route flipping between 486-533 yd round and 264-278 yd through, the cap
--     deciding "through" at 23:59:57 and the next move forgetting it at :58.
--   * The ring set changed under every ask (5, 13, 14, 18 rings in 5 s) as
--     the 100 yd window slid and mobs came and went, so each answer went round
--     a different set and came back a different way.
--
-- So a destination now has ONE COMMITMENT, shared by every leg asked to
-- within AVOID.COMMIT_YD of it while it is in use (AVOID.COMMIT_SECS since it
-- was last asked for, AVOID.COMMIT_LIFE in all):
--
--   bare          the detour cap's "go straight through" stands for every
--                 later leg to that spot -- it is never re-argued.
--   frozen        the rings the FIRST plan went round (guid -> radius). A
--                 later plan -- a re-issued move, a wall-stop replan -- goes
--                 round those same mobs, where they now stand, at the radius
--                 first planned with (no radius flicker). A mob joins the set
--                 only when the look-ahead finds it ON the route ahead -- a
--                 mob that has walked INTO the corridor.
--   replans, detourChecks   the look-ahead's six and the cap's three are per
--                 destination, not per MoveTo; then it carries on.
--
-- A RETREAT LEG NEVER COMMITS: it is a different question (where is safe NOW),
-- asked at most a few times, and its fallbacks are its own.
Nav._avoidCommits = Nav._avoidCommits or {}

-- PURE (given `now`). The live commitment for a destination, or nil. Stale
-- ones are dropped from the list on the way.
function Nav._avoidCommitFind(list, x, y, now)
    if type(list) ~= "table" or type(x) ~= "number" or type(y) ~= "number" then return nil end
    local best, bestD2
    local lim2 = AVOID.COMMIT_YD * AVOID.COMMIT_YD
    for i = #list, 1, -1 do
        local c = list[i]
        if (now - (c.used or c.made)) > AVOID.COMMIT_SECS or (now - c.made) > AVOID.COMMIT_LIFE then
            table.remove(list, i)
        else
            local dx, dy = c.x - x, c.y - y
            local d2 = dx * dx + dy * dy
            if d2 <= lim2 and (not bestD2 or d2 < bestD2) then best, bestD2 = c, d2 end
        end
    end
    return best
end

-- The commitment for a new leg to (x, y): the live one, or a fresh one.
function Nav:_avoidCommitOpen(x, y, now)
    local list = Nav._avoidCommits
    local c = Nav._avoidCommitFind(list, x, y, now)
    if c then
        c.used = now
        c.legs = (c.legs or 1) + 1
        return c
    end
    c = { x = x, y = y, made = now, used = now, legs = 1, replans = 0, detourChecks = 0 }
    list[#list + 1] = c
    while #list > AVOID.COMMIT_KEEP do table.remove(list, 1) end
    return c
end

-- PURE. The rings a committed plan goes round, out of `rings` (as
-- _avoidRings returns them). The first plan takes them all; every later one
-- only the frozen mobs (and any ring with no guid, which cannot be tracked),
-- each at its frozen radius. A ring whose radius changes is a COPY.
function Nav._avoidCommitRings(c, rings)
    if type(c) ~= "table" or type(rings) ~= "table" or not c.frozen then return rings end
    local out = {}
    for i = 1, #rings do
        local g = rings[i]
        if type(g) == "table" then
            if g.guid == nil then
                out[#out + 1] = g
            else
                local fr = c.frozen[g.guid]
                if fr then
                    if type(fr) == "number" and fr ~= g.r then
                        local cp = {}
                        for k, v in pairs(g) do cp[k] = v end
                        cp.r = fr
                        g = cp
                    end
                    out[#out + 1] = g
                end
            end
        end
    end
    return out
end

-- Remember what was planned round. `from` is the ring list actually sent.
local function commitFreeze(c, from)
    if type(c) ~= "table" then return end
    c.frozen = c.frozen or {}
    for i = 1, #(from or {}) do
        local g = from[i]
        if g.guid ~= nil and c.frozen[g.guid] == nil then c.frozen[g.guid] = g.r end
    end
end

-- PURE. The zones on a leg's `sent` list (entries marked .black, with x, y, r
-- and maybe z) that the answer's route passes through: a corner-to-corner
-- segment coming within r of the centre (2D; both corners more than
-- AVOID.BLACK_Z_YD above or below a zone's z is not in it). info.points are
-- the corners; without them, the straight line start -> target. -> list.
function Nav._blackCrossed(sent, info)
    local out = {}
    if type(sent) ~= "table" or type(info) ~= "table" then return out end
    local pts = info.points
    if type(pts) ~= "table" or #pts < 2 then
        if not (finite(info.sx) and finite(info.sy) and finite(info.ex) and finite(info.ey)) then return out end
        pts = { { x = info.sx, y = info.sy, z = info.sz }, { x = info.ex, y = info.ey, z = info.ez } }
    end
    for k = 1, #sent do
        local g = sent[k]
        if type(g) == "table" and g.black and finite(g.x) and finite(g.y) and finite(g.r) then
            for i = 1, #pts - 1 do
                local p, q = pts[i], pts[i + 1]
                if type(p) == "table" and type(q) == "table" and finite(p.x) and finite(p.y)
                    and finite(q.x) and finite(q.y) then
                    local vx, vy = q.x - p.x, q.y - p.y
                    local l2 = vx * vx + vy * vy
                    local s = 0
                    if l2 > 0 then s = math.max(0, math.min(1, ((g.x - p.x) * vx + (g.y - p.y) * vy) / l2)) end
                    local cx, cy = p.x + s * vx - g.x, p.y + s * vy - g.y
                    local inZ = true
                    if finite(g.z) and finite(p.z) and finite(q.z)
                        and math.abs(p.z - g.z) > AVOID.BLACK_Z_YD and math.abs(q.z - g.z) > AVOID.BLACK_Z_YD then
                        inZ = false
                    end
                    if inZ and (cx * cx + cy * cy) <= g.r * g.r then
                        out[#out + 1] = g
                        break
                    end
                end
            end
        end
    end
    return out
end

-- Say each crossed zone once per grind run: through the run's own once-per-key
-- note (AA.GrindMode:BlackNote) when it has one, else once per zone list.
function Nav._blackCrossSay(zones)
    local GM = AA.GrindMode
    local fmt = "route crosses blacklist zone %s -- no cheaper way round it, walking through."
    for i = 1, #zones do
        local g = zones[i]
        local key = ("%.0f,%.0f"):format(g.x, g.y)
        local label = (type(g.name) == "string" and g.name ~= "") and ("'" .. g.name .. "'") or key
        if type(GM) == "table" and type(GM.BlackNote) == "function" then
            pcall(GM.BlackNote, GM, "navcross:" .. key, false, fmt, label)
        else
            local list = avoidBlacklist()
            local said = Nav._blackCrossSaid
            if not said or said.list ~= list then said = { list = list, keys = {} }; Nav._blackCrossSaid = said end
            if not said.keys[key] then
                said.keys[key] = true
                AA.Log:Info(LOG, fmt, label)
            end
        end
    end
end

-- What the server said about the circles it was sent, for leg `a`. `info` is
-- nav.lua's { partial, retriedBare, why } (absent from an older nav.lua).
-- `black` (2026-11-11) is what that ask carried of a grind run's blacklist
-- zones: nil none, true some (with aggro rings), "only" nothing but zones.
function Nav:_avoidAnswer(a, applied, crossed, info, black)
    if type(info) == "table" and info.refused == true then
        -- REFUSED by the retreat's judge: no bare re-ask, the leg fails
        -- (AA.Travel:Route reads Nav:RefusedFor), the rings stay on for
        -- whatever the retreat asks next. Said once per leg.
        if a and not a.refusedSaid then
            a.refusedSaid = true
            AA.Log:Debug(LOG, "fleeing: the way round %d aggro ring(s) to this spot %s, not running "
                .. "through them, trying another way out",
                type(a.sent) == "table" and #a.sent or 0,
                info.kind == "crossed" and ("still crosses " .. tostring(info.crossed or "?"))
                    or info.kind == "partial" and "stops short" or "does not exist")
        end
        return
    end
    if type(info) == "table" and info.retriedBare == true then
        -- NOT an answer about the server's age: the ringed ask came back with
        -- no route (or a partial one) and nav.lua has ALREADY asked again
        -- without the circles (retryBare, a retreat leg only). The leg stays
        -- bare from here -- _avoidArm and _avoidLook both read a.bare -- and
        -- the slow belt in _startAANavGround stands down.
        if a and not a.bare then
            a.bare = true
            AA.Log:Debug(LOG, "fleeing: no route round %d aggro ring(s) (%s), asking again without them",
                type(a.sent) == "table" and #a.sent or 0,
                info.partial and "partial route" or tostring(info.why or "no path"))
        end
        if AA.Nav and AA.Nav.SetAvoid then pcall(function() AA.Nav:SetAvoid(nil) end) end
        return
    end
    if applied == nil then
        -- Too old to know `avoid`: it ignored the field. Re-planning round
        -- rings it cannot see would only stutter the walk, so the look-ahead
        -- stands down until an answer says otherwise.
        Nav._avoidOldServer = true
        if not Nav._avoidOldLogged then
            Nav._avoidOldLogged = true
            -- Owner, 2026-10-08: "say it clearly in the logs: AANav server
            -- not up to date, not compatible with feature: X". The version it
            -- reported (AA.Nav._build, from /health) goes with it when known.
            local have = AA.Nav and AA.Nav._build
            AA.Log:Warn(LOG, "AANav server not up to date%s, not compatible with feature: "
                .. "Route around aggro rings (needs v2.6.41 or newer). Restart the nav "
                .. "server so it updates.",
                type(have) == "string" and (" (it is " .. have .. ")") or "")
        end
        return
    end
    Nav._avoidOldServer = false
    -- A ROUTE THROUGH A ZONE IS SAID (final review I-3): the server crosses a
    -- circle only when no cheaper way round exists, and the spec wants that
    -- clipped leg logged once per zone. Which zones: those the route's corners
    -- pass through (the server counts crossings, it does not name them).
    local zonesCrossed = 0
    if black and a and type(crossed) == "number" and crossed > 0 then
        local okZ, zs = pcall(Nav._blackCrossed, a.sent, info)
        if okZ and type(zs) == "table" and #zs > 0 then
            zonesCrossed = math.min(#zs, crossed)
            pcall(Nav._blackCrossSay, zs)
        end
    end
    -- Zones and nothing else (mode Off, a fight, rings unreadable, a leg the
    -- detour cap made bare): no aggro rings went, so none of what follows --
    -- the ring logs, "no way round", the detour cap -- is about this answer.
    if black == "only" then return end
    -- Said once per leg, so a log can answer "were the rings sent, and did the
    -- server take them" (tester report 2026-10-08: "it doesnt avoid Aggro
    -- rings at all"). applied == 0 with rings sent means the server could not
    -- read what we wrote. (The counts in the TEXT are the rings: zones sent
    -- with them, and the zones the route crosses, are left out.)
    local nRings = 0
    for i = 1, type(a and a.sent) == "table" and #a.sent or 0 do
        if not a.sent[i].black then nRings = nRings + 1 end
    end
    local ringsCrossed = (type(crossed) == "number") and math.max(0, crossed - zonesCrossed) or crossed
    if a and not a.answerLogged then
        a.answerLogged = true
        avoidLog("aggro rings: sent %d, the nav server applied %s, still crossed %s",
            nRings, tostring(applied), tostring(ringsCrossed))
    end
    -- Remembered for the quest engine's final approach to an object: a
    -- destination with no way round is walked straight (QuestEngine._finalApproach).
    if type(crossed) == "number" and crossed > 0 and self._destination then
        Nav._avoidNoWay = { x = self._destination.x, y = self._destination.y, at = GetTime(), crossed = crossed }
    end
    if type(crossed) == "number" and crossed > 0 and a and not a.crossedLogged then
        a.crossedLogged = true
        if ringsCrossed > 0 then avoidLog("route crosses %d aggro ring(s), no way round", ringsCrossed) end
        -- WHY, with the mobs (the server counts crossings, it does not name
        -- them: these are the rings it was sent). Aggressive walks through at
        -- once -- owner: "if there is simply no other way, walk through".
        if not a.retreat then
            local nm = {}
            for i = 1, type(a.sent) == "table" and #a.sent or 0 do nm[i] = { name = a.sent[i].name } end
            self:_avoidWhy("no-route-fallback", nm, string.format("the only route crosses %d ring(s), "
                .. "no ring-free way exists; walking through (names are the rings in the way, not all crossed)", crossed))
        end
    end
    if a and not a.retreat and ringsCrossed and ringsCrossed > 0 and not a.stealthAsked then
        if self:_stealthThrough(a.sent) then a.stealthAsked = true end
    end
    -- Aggressive, no cap on re-plans: the same ring-crossing answer twice in a
    -- row is "no other way" (see THE RE-PLAN CAP); _avoidLook then stands down.
    if a and not a.retreat and Nav._avoidStrict(Nav._avoidLevel()) then
        local st = a.commit or a
        if Nav._avoidNoteAnswer(st, crossed, type(info) == "table" and info.total or nil) and not st.noWaySaid then
            st.noWaySaid = true
            self:_avoidWhy("no-route-fallback", "the rings in the way", string.format("the same route crosses "
                .. "%d ring(s) twice in a row: no ring-free way exists, no more re-plans, walking through", crossed))
        end
    end
    -- NO DETOUR CAP WITH ZONES ON (2026-11-11). Its plain route (RouteFacts)
    -- cannot carry the zones, so a zone's deliberate way round would read as a
    -- ring detour and make the destination bare -- turning off ring avoidance
    -- for it, and nothing gained: the zones stay on a bare leg anyway.
    if black then return end
    self:_avoidDetour(a, applied, info)
end

-- === THE DETOUR CAP (combat.avoid_detour_pct) ============================
--
-- WHY THE WAY ROUND GETS SO LONG: the server prices every navmesh poly a
-- circle overlaps at 8x (spec 2026-10-07, AVOID_MULT, fixed server-side), so
-- crossing a 40 yd ring "costs" 320 yd and any way round shorter than ~280 yd
-- extra wins. A camp of overlapping rings is worse, and a poly is often wider
-- than the ring, so the priced area is bigger than the drawn one.
--
-- MEASURED WITHOUT DOUBLING EVERY ASK. The ringed answer carries its own
-- length (total_distance, the whole route, not the first batch). The way
-- straight through is at least the straight line, so a ringed route within
-- the cap of the STRAIGHT LINE is within the cap of the plain route too and
-- nothing more is asked -- that is nearly every leg. Only a route that fails
-- that test is compared with the real plain route: ONE AA.Nav:RouteFacts ask,
-- its own session, closed at once, Nav's route state untouched. The ringed
-- route is walked meanwhile. When the plain one is much shorter the leg goes
-- bare (a.bare, as a retreat does when its rings cost it the route) and the
-- look-ahead asks Steering's replanner for the plain route (a.detourReplan).
-- No answer, an error, or a partial plain route: keep avoiding (a nil is a
-- question, and a partial plain route is no better).
--
-- Not on a retreat leg (see the head of THE TUNING). At most DETOUR_CHECKS
-- comparisons per leg, one in flight at a time.
function Nav:_avoidDetour(a, applied, info)
    -- The count and the one-in-flight flag are the DESTINATION's (the
    -- commitment's) when the leg has one: a move re-issued while the
    -- comparison is out must neither ask a second one nor lose the answer.
    local st = a and (a.commit or a)
    -- (A time, not a flag: an answer that never comes frees it after 10 s.)
    if not a or a.retreat or a.bare or self._avoid ~= a then return end
    if st.detourAsking and (GetTime() - st.detourAsking) < 10 then return end
    if type(info) ~= "table" or info.partial == true then return end
    if type(applied) ~= "number" or applied <= 0 then return end
    local avS = Nav._avoidSettings()
    local pct, minYd = avS.detour, avS.detourMin
    if not pct then return end
    local total = info.total
    local sx, sy, sz, ex, ey, ez = info.sx, info.sy, info.sz, info.ex, info.ey, info.ez
    if not (finite(total) and finite(sx) and finite(sy) and finite(sz)
            and finite(ex) and finite(ey) and finite(ez)) then return end
    local straight = ((ex - sx) ^ 2 + (ey - sy) ^ 2 + (ez - sz) ^ 2) ^ 0.5
    if not Nav._avoidTooLong(total, straight, pct, minYd) then return end
    if (st.detourChecks or 0) >= AVOID.DETOUR_CHECKS then return end
    local W = AA.Nav
    if not (W and W.RouteFacts) or type(info.map) ~= "number" then return end
    st.detourChecks = (st.detourChecks or 0) + 1
    st.detourAsking = GetTime()
    local okR = pcall(W.RouteFacts, W, info.map, sx, sy, sz, ex, ey, ez, function(res)
        st.detourAsking = nil
        -- Whose leg is it now? This one, or a later one to the same spot.
        local cur = self._avoid
        local ours = cur ~= nil and (cur == a or (a.commit ~= nil and cur.commit == a.commit))
        if a.commit == nil and not ours then return end
        if (ours and cur.bare) or (a.commit and a.commit.bare) then return end
        if type(res) ~= "table" or res.ok ~= true or res.partial == true or not finite(res.total) then return end
        if not Nav._avoidTooLong(total, res.total, pct, minYd) then return end
        -- DECIDED, for the destination: every later leg to it starts bare.
        if a.commit then a.commit.bare = true end
        avoidLog("aggro rings: the way round is %.0f yd, straight through is %.0f yd (+%.0f%%, the limit "
            .. "is %.0f%%), not avoiding on the way to this spot", total, res.total,
            res.total > 0 and (total / res.total - 1) * 100 or 0, pct)
        self:_avoidWhy("detour-cap", "rings on this leg", string.format("way round %.0f yd vs straight %.0f yd, "
            .. "over the %.0f%% allowance: walking straight through", total, res.total, pct))
        if not ours then return end
        cur.bare = true
        cur.detourReplan = true
        if AA.Nav and AA.Nav.SetAvoid then pcall(function() AA.Nav:SetAvoid(nil) end) end
    end)
    if not okR then st.detourAsking = nil end
end

-- Arm (or disarm) the AANav request for this leg's destination. Called
-- immediately before EVERY AA.Travel:Route of the leg.
function Nav:_avoidArm(x, y, z)
    local W = AA.Nav
    if not (W and W.SetAvoid) then return end
    local a = self._avoid
    if not a then W:SetAvoid(nil) return end
    a.sent = nil
    -- A destination the detour cap has decided to walk straight to stays
    -- decided (ONE PLAN PER DESTINATION), whichever leg asks.
    local c = a.commit
    if c and c.bare then a.bare = true end
    -- GRIND BLACKLIST ZONES (2026-11-11): a grind run's circles ride every
    -- ask of the leg, ahead of the rings, whatever the avoid mode, in a fight,
    -- and when the rings cannot be read. Still keyed to this destination and
    -- still a COST to the server (never a wall), so nothing here can hang.
    local black = avoidBlacklist()
    if black and (a.retreat == true or a.combatBlack) then black = Nav._avoidBlackForRetreat(black, playerPos()) end
    -- A retreat leg that already lost a route to its rings stays bare.
    if a.bare then
        if c and c.bare and not c.bareSaid and (c.legs or 1) > 1 then
            c.bareSaid = true
            avoidLog("aggro rings: another move to the same spot, still going straight through, "
                .. "as decided %.0f s ago", GetTime() - c.made)
        end
        -- The detour cap gave up on the RINGS; the blacklist stays. A retreat
        -- that lost its route stays wholly bare: getting away comes first.
        if not (black and a.retreat ~= true) then W:SetAvoid(nil) return end
        local bx, by = playerPos()
        if not (finite(bx) and finite(by)) then bx, by = x, y end
        local circles, from = Nav._avoidCircles(nil, bx, by, black)
        local sent = {}
        for i = 1, #from do
            sent[i] = { x = from[i].x, y = from[i].y, z = from[i].z, r = from[i].r, name = from[i].label, black = true }
        end
        a.sent = sent
        if #circles == 0 then W:SetAvoid(nil) return end
        W:SetAvoid({ x = x, y = y, z = z, circles = circles,
            onAnswer = function(applied, crossed, _, info) Nav:_avoidAnswer(a, applied, crossed, info, "only") end })
        return
    end
    local rings, px, py
    if self:_avoidAllowed() then
        rings = self:_avoidRings()
        px, py = playerPos()
    elseif Nav._avoidMode() == "off" and a.retreat ~= true then
        self:_avoidWhy("mode", "all rings", "Off: no avoidance on this leg")
    end
    if not (rings and px) then
        if not black then W:SetAvoid(nil) return end
        rings = nil
    end
    -- The reference the nearest-first order is measured from: the character,
    -- or (unreadable) the destination.
    if not (finite(px) and finite(py)) then px, py = playerPos() end
    if not (finite(px) and finite(py)) then px, py = x, y end
    -- The first plan to a destination freezes the mobs it went round; every
    -- later one goes round those same mobs (plus any the look-ahead added).
    if c and rings then
        if c.frozen and not c.keepSaid and (c.legs or 1) > 1 then
            c.keepSaid = true
            avoidLog("aggro rings: another move to the same spot, planning round the same mobs "
                .. "as before, not a new set")
        end
        -- "Some": this destination's allowed crossings, chosen once.
        if Nav._avoidMode() == "some" then
            if c.cross == nil then
                local picked
                local PC = AA.PullControl
                c.cross, picked = Nav._avoidPickCross(rings, Nav._avoidCrossBudget(Nav._avoidCrossN(), Nav._avoidLevel()),
                    px, py, x, y, PC and PC.PACK_LINK_YD or 18)
                if #picked > 0 then
                    self:_avoidWhy("mode", picked, "Some: this route may cross these (weakest single mobs on the line)")
                    local names = {}
                    for i = 1, #picked do
                        names[i] = string.format("%s (level %s)", tostring(picked[i].name or "a mob"),
                            tostring(picked[i].level or "?"))
                    end
                    avoidLog("aggro rings (Some): this route may cross %s", table.concat(names, ", "))
                end
            end
            local kept = {}
            for i = 1, #rings do
                local g = rings[i]
                if not (g.guid ~= nil and c.cross[g.guid]) then kept[#kept + 1] = g end
            end
            rings = kept
        end
        rings = Nav._avoidCommitRings(c, rings)
    end
    local circles, from, nBlack = Nav._avoidCircles(rings, px, py, black)
    -- What this ask carries of the zones, for its answer (see _avoidAnswer).
    local blackKind = nil
    if nBlack and nBlack > 0 then blackKind = (#circles > nBlack) and true or "only" end
    -- (A blacklist circle has no guid: commitFreeze passes it over.)
    if c and rings then commitFreeze(c, from) end
    -- What the server was told, and where each mob stood when it was.
    local sent = {}
    for i = 1, #from do
        sent[i] = { guid = from[i].guid, x = from[i].x, y = from[i].y, name = from[i].name or from[i].label }
        -- (The first nBlack are the zones: the answer tells them from the rings.)
        if i <= (nBlack or 0) then sent[i].black, sent[i].z, sent[i].r = true, from[i].z, from[i].r end
    end
    a.sent = sent
    if #circles == 0 then W:SetAvoid(nil) return end
    -- The caller's "rings went with this ask" hook (Fleeing says it once per
    -- retreat). Fired at every arm; counting is the caller's.
    if type(a.onSent) == "function" then pcall(a.onSent, #circles) end
    -- retryBare: a RETREAT leg only. nav.lua then re-asks without the circles
    -- the moment a ringed ask comes back with no route or a partial one, and
    -- says so through onAnswer's `info`. Every other leg sends the field nil,
    -- and its request and fallbacks are exactly what they were.
    --
    -- judge (2026-10-20): a retreat leg whose caller judges its ringed answers
    -- sends that instead, and then never goes bare (nav.lua, A RETREAT NEVER
    -- RUNS THROUGH A CAMP).
    W:SetAvoid({ x = x, y = y, z = z, circles = circles,
        retryBare = (a.retreat == true and a.judge == nil) or nil,
        judge = (a.retreat == true) and a.judge or nil,
        onAnswer = function(applied, crossed, _, info) Nav:_avoidAnswer(a, applied, crossed, info, blackKind) end })
end

-- Was the server told about this ring, where it now stands?
local function avoidKnown(sent, g)
    if type(sent) ~= "table" then return false end
    local m2 = AVOID.MOVED_YD * AVOID.MOVED_YD
    for i = 1, #sent do
        local s = sent[i]
        if g.guid == nil or s.guid == nil or s.guid == g.guid then
            local dx, dy = s.x - g.x, s.y - g.y
            if (dx * dx + dy * dy) <= m2 then return true end
            -- Same mob, moved: news. (No guid on either side: keep looking.)
            if g.guid ~= nil and s.guid == g.guid then return false end
        end
    end
    return false
end

-- ONE LOOK. Returns true when it asked for a re-plan. Cheap when there is
-- nothing to do: every early exit is above the ring read, the ring read is
-- AA.Aggro's 0.2 s cache, and the polyline is only walked against rings that
-- reach within LOOK_YD of the character.
function Nav:_avoidLook(now)
    local a = self._avoid
    if not a or not self._active or self._flightMode then return false end
    -- The detour cap gave up on this leg's rings: one re-plan, bare, through
    -- this leg's own replanner once Steering is free to take it.
    if a.detourReplan then
        local S = AA.Steering
        if not (S and S._active and type(S._points) == "table") or S._chase then return false end
        if a.replanFn == nil or S._replan ~= a.replanFn then return false end
        if S._replanning or S._recover or S._extending then return false end
        a.detourReplan = nil
        S:_requestReplan(function() end)
        return true
    end
    if a.bare then return false end
    if Nav._avoidOldServer then return false end
    -- The six are the DESTINATION's (ONE PLAN PER DESTINATION) when the leg
    -- has a commitment, so a move re-issued every second does not get six more.
    local st = a.commit or a
    -- (Aggressive: no count, a rate and a "no other way" stop instead.)
    local level = Nav._avoidLevel()
    local retreat = a.retreat == true
    if not Nav._avoidReplanOK(level, st.replans, retreat) then return false end
    if st.noWay and not retreat then return false end
    if (now - a.replanAt) < Nav._avoidReplanGap(level, st.replans, retreat) then return false end
    local S = AA.Steering
    if not (S and S._active and type(S._points) == "table") or S._chase then return false end
    -- Only a Follow that is THIS leg's, and only when its replanner is idle.
    if a.replanFn == nil or S._replan ~= a.replanFn then return false end
    if S._replanning or S._recover or S._extending then return false end
    if not self:_avoidAllowed() then return false end
    local px, py = playerPos()
    if not finite(px) or not finite(py) then return false end
    local rings = self:_avoidRings()
    -- A grind run's blacklist circles are looked for too (a leg planned before
    -- they were installed, or one asked without them), even with the rings
    -- unreadable. Once sent they are known (no guid, so by position) and
    -- never re-plan again. Only those the server would take (r <= MAX_R).
    local black = avoidBlacklist()
    -- (A retreat never carries the zone it stands in, so never looks for it.)
    if black and retreat then black = Nav._avoidBlackForRetreat(black, playerPos()) end
    if not rings and not black then return false end
    rings = rings or {}

    -- HEADING, FROM TWO LOOKS. A mob further from the character than it was a
    -- look ago is walking away faster than we close on it -- a patrol leaving,
    -- a wanderer turning off -- and will not be where the route meets it. It
    -- is not a reason to re-plan (2026-10-20: wandering scorpids asked four
    -- re-plans in 45 s of one leg, 593 yd walked for 218 yd of straight line).
    -- A mob standing still, or coming on, is.
    local seen = st.seen or {}
    st.seen = seen
    -- "Some": a ring this destination may cross is not a reason to re-plan.
    local cross = (a.commit and a.commit.cross and Nav._avoidMode() == "some") and a.commit.cross or nil
    local near
    for i = 1, #(black or {}) do
        local g = black[i]
        if type(g) == "table" and finite(g.x) and finite(g.y) and finite(g.r)
            and g.r > 0 and g.r <= AVOID.MAX_R then
            local dx, dy = g.x - px, g.y - py
            local reach = AVOID.LOOK_YD + g.r
            if dx * dx + dy * dy < reach * reach and not avoidKnown(a.sent, g) then
                near = near or {}
                near[#near + 1] = { x = g.x, y = g.y, r = g.r * AVOID.LOOK_EXIT,
                    src = { x = g.x, y = g.y, r = g.r, name = g.label or "a blacklist zone" } }
            end
        end
    end
    for i = 1, #rings do
        local g = rings[i]
        if finite(g.x) and finite(g.y) and finite(g.r) and g.r > 0
            and not (cross and g.guid ~= nil and cross[g.guid]) then
            local dx, dy = g.x - px, g.y - py
            local d2 = dx * dx + dy * dy
            local reach = AVOID.LOOK_YD + g.r
            if d2 < reach * reach then
                local away = false
                if g.guid ~= nil then
                    local prev = seen[g.guid]
                    if prev and (now - prev.t) <= AVOID.AWAY_SECS and d2 ^ 0.5 > prev.d + 0.25 then
                        away = true
                    end
                    seen[g.guid] = { d = d2 ^ 0.5, t = now }
                end
                if not away and not avoidKnown(a.sent, g) then
                    -- HYSTERESIS: planned round at full size, re-planned for
                    -- only when the route really enters it. A route that
                    -- grazes a ring's rim is the way round working.
                    local t = { x = g.x, y = g.y, r = g.r * AVOID.LOOK_EXIT, src = g }
                    near = near or {}
                    near[#near + 1] = t
                end
            end
        end
    end
    if not near then return false end

    local hit, hitList
    local pts, left = S._points, AVOID.LOOK_YD
    local ax, ay = px, py
    -- THE SERVER'S VERTICAL GATE, HERE TOO (GitHub #39, Westfall above
    -- Jangolode Mine: "can't decide which side of the mountain to go round",
    -- mobs "under the terrain"). AANav ignores a ring whose z is more than
    -- AVOID.RING_Z_YD from the route's height (avoid_circles.h kVerticalGateYd),
    -- so a mob in the mine under the hill never bends the route -- but this
    -- look tested rings flat, saw the hilltop route "enter" every mine mob's
    -- ring, and re-planned for each one to get the same route back. A stretch
    -- whose height (either end, or between them) is within the gate of the
    -- mob's z is a hit; an unreadable z on either side is tested flat (a nil
    -- is a question).
    local _, _, az = playerPos()
    for i = math.max(1, tonumber(S._index) or 1), #pts do
        local p = pts[i]
        if type(p) == "table" and finite(p.x) and finite(p.y) then
            local bx, by = p.x, p.y
            local bz = finite(p.z) and p.z or nil
            local len = ((bx - ax) ^ 2 + (by - ay) ^ 2) ^ 0.5
            if len > left then
                local t = left / len
                bx, by = ax + (bx - ax) * t, ay + (by - ay) * t
                if bz and finite(az) then bz = az + (bz - az) * t end
            end
            local hits = AA.Aggro.SegmentHits(ax, ay, bx, by, near)
            for j = #hits, 1, -1 do
                local gz = hits[j].src and hits[j].src.z
                if finite(gz) and finite(az) and bz then
                    local lo, hi = math.min(az, bz), math.max(az, bz)
                    local dz = (gz < lo) and (lo - gz) or ((gz > hi) and (gz - hi) or 0)
                    if dz > AVOID.RING_Z_YD then table.remove(hits, j) end
                end
            end
            if hits[1] then
                hit = hit or hits[1].src
                -- Every mob the next stretch walks into joins the plan, not
                -- just the first: one re-plan, not one per mob.
                hitList = hitList or {}
                for j = 1, #hits do
                    local g = hits[j].src
                    hitList[#hitList + 1] = g
                    if a.commit and g.guid ~= nil then
                        a.commit.frozen = a.commit.frozen or {}
                        if a.commit.frozen[g.guid] == nil then a.commit.frozen[g.guid] = g.r end
                    end
                end
            end
            left = left - len
            if left <= 0 then break end
            ax, ay, az = bx, by, bz
        end
    end
    if not hit then return false end
    -- ...and its company: a mob whose ring overlaps one we are about to walk
    -- into joins with it, so the re-plan goes round the camp at once instead
    -- of discovering it one mob (and one re-plan) at a time.
    if a.commit and a.commit.frozen and hitList then
        local fz = a.commit.frozen
        for i = 1, #rings do
            local g = rings[i]
            if g.guid ~= nil and fz[g.guid] == nil and finite(g.x) and finite(g.y) and finite(g.r)
                and not (cross and cross[g.guid]) then
                for j = 1, #hitList do
                    local h = hitList[j]
                    if (g.x - h.x) ^ 2 + (g.y - h.y) ^ 2 < (g.r + h.r) ^ 2 then fz[g.guid] = g.r break end
                end
            end
        end
    end

    if not retreat and (st.replans or 0) >= AVOID.REPLAN_MAX and Nav._avoidStrict(level) and not st.uncapSaid then
        st.uncapSaid = true
        self:_avoidWhy("replan-uncapped", { hit }, string.format("past the usual %d re-plans: Aggressive keeps "
            .. "re-planning (at most one per %.0f s) while a ring-free route may exist", AVOID.REPLAN_MAX, AVOID.REPLAN_GAP_STRICT))
    end
    st.replans = (st.replans or 0) + 1
    a.replanAt = now
    avoidLog("aggro ring ahead on the route (%s, %.0f yd off), re-planning round it (%d of %s)",
        tostring(hit.name or hit.guid or "a mob"),
        ((hit.x - px) ^ 2 + (hit.y - py) ^ 2) ^ 0.5, st.replans,
        (not retreat and Nav._avoidStrict(level)) and "no limit" or tostring(AVOID.REPLAN_MAX))
    -- Steering's own replanner: the closure from _startAANavGround, which
    -- re-arms (the committed mobs, now with this one) before it asks. A replan
    -- that comes back empty leaves the route we have, which is "never blocked".
    S:_requestReplan(function() end)
    return true
end

-- Start / stop the 5 Hz look for the current leg. No ticker at all for a leg
-- that starts with the setting off or on a flavour that does not avoid, so
-- retail pays nothing; the setting is picked up again on the next leg.
function Nav:_avoidWatch(gen)
    local a = self._avoid
    if not a then return end
    if self._avoidTicker then
        pcall(function() self._avoidTicker:Cancel() end)
        self._avoidTicker = nil
    end
    if Nav._avoidMode() == "off" and a.retreat ~= true then return end
    if not (AA.Flavour and AA.Flavour.IsClassic and AA.Flavour:IsClassic() == true) then return end
    local t
    t = C_Timer.NewTicker(AVOID.LOOK_SECS, function()
        if stale(self, gen) or self._avoid ~= a then
            if t then pcall(function() t:Cancel() end) end
            return
        end
        local ok, err = pcall(self._avoidLook, self, GetTime())
        if not ok then AA.Log:Debug(LOG, "aggro look-ahead threw: %s", tostring(err)) end
    end)
    self._avoidTicker = t
end

function Nav:_avoidEnd()
    self._avoid = nil
    if self._avoidTicker then
        pcall(function() self._avoidTicker:Cancel() end)
        self._avoidTicker = nil
    end
    if AA.Nav and AA.Nav.SetAvoid then pcall(function() AA.Nav:SetAvoid(nil) end) end
end

-- === THE ROUTER ==========================================================
--
-- Ported from V1 Nav:MoveTo (navigation.lua:569-728). The guards below are all
-- scar tissue; each keeps the comment saying which failure it is scarred from.
--
--   opts.owner       "combat" | "interaction" | "travel"   (default travel)
--   opts.gather      land ON the destination, dive steeply
--   opts.flythrough  cruise the point and NEVER land
--   opts.groundOnly  never take off
--   opts.flightForm  spell id to shapeshift into instead of mounting
-- === PURE: MAY THIS LEG FLY? =============================================
--
-- Extracted so the decision can be tested without stubbing the whole of MoveTo,
-- the same way _lootGate and _stall are pure in quest_engine.lua. The whole
-- reason it exists as a function is the ORDER of the two clauses:
--
--   * `gatherLike or (useMounts and flyEnabled)` -- gather DELIBERATELY bypasses
--     both settings on retail: "gather means fly if you can".
--   * so a flavour gate written as another `or` term, or applied only to the
--     right-hand side, is routed around by the gather bypass. It has to wrap the
--     WHOLE expression.
--
-- noFlight must be an affirmative answer. AA.Flavour:HasNoFlying() returns nil
-- for an unrecognised client, and nil must NOT ground it -- an unknown client may
-- well have flight, and the caller passes `== true` for exactly that reason.
--
-- HasNoFlying is also the RIGHT question, and this comment used to name
-- IsClassic() -- the predicate the first cut of the call site wrongly used, which
-- review caught the same day. A comment naming the wrong predicate directly above
-- the gate is how the wrong one gets re-adopted: anniversary (TBC) and classic
-- (MoP) are Classic flavours that DO fly.
function Nav._flightGate(gatherLike, useMounts, flyEnabled, noFlight)
    if noFlight == true then return false end
    if gatherLike then return true end
    return (useMounts and flyEnabled) and true or false
end

-- === A LIFT BETWEEN THE TWO LEVELS, FOR EVERY MOVER (2026-11-30) =========
--
-- AA.Lift (aa/systems/lift.lua) rides Undercity's and Thunder Bluff's lifts,
-- and until today only QuestEngine._walk asked it to: verified live for all
-- seven lifts, but every other mover -- a world route's last walk leg (the
-- zeppelin tower in Tirisfal -> the Undercity floor), the grinder, town and
-- vendor stops, slave follow -- went straight to AANav, which has no route
-- between the levels (the lifts are server-spawned objects, not mesh), and
-- walked round on the wrong one.
--
-- So MoveTo asks the same question QE does. A destination on the other level
-- of a lift site (L.Wanted) starts an EPISODE instead of a route: a ticker
-- (LIFT.TICK_SECS) runs L:Tick, and
--   "walk"  -> an ordinary same-level MoveTo to that spot (opts.noLift, and
--              opts._liftEp naming the episode so it is known as ours),
--              re-issued only when the spot changes or the last walk ended;
--   "hold"  -> nothing (waiting, boarding, riding, stepping off);
--   "done"  -> the ORIGINAL MoveTo again, which now plans on the far level;
--   "fail"  -> callback(false, "lift: <why>").
-- A re-issue to the same destination (callers re-ask on their own cadence)
-- only refreshes the callback: it must never restart a wait or a ride. A new
-- destination across the same lift re-aims the episode; one that needs no lift
-- ends it -- unless we are aboard (L:Committed), where the ride finishes first.
--
-- opts.noLift from anyone else means "I drive the lift myself": QuestEngine._walk
-- (which owns its lift block -- see there) passes it on every walk, so the two
-- can never tick the same lift at once.
--
-- L:Tick calls AA.Navigation:Stop() itself (lift.lua L._stop) as it reaches
-- the door, steps aboard and steps off. That Stop, from inside OUR tick, is
-- only a stop of the feet (Nav:_liftQuiet): a full Stop would end the episode
-- it is part of and park the world route whose walk leg this is.
Nav.LIFT = {
    TICK_SECS    = 0.25,
    MAX_SECS     = 300,   -- one episode, walk to the door included
    WALK_FAILS   = 3,     -- walks to the lift that may fail in a row
    MAX_RIDES    = 2,     -- rides toward one destination inside RIDES_SECS...
    RIDES_SECS   = 120,   -- ...before a third is refused (a ride loop)
    SAME_YD      = 3,     -- a re-issue this close to the episode's goal is the same ask
}

local function liftSame(a, x, y, z)
    local dx, dy, dz = a.x - x, a.y - y, a.z - z
    return (dx * dx + dy * dy + dz * dz) <= Nav.LIFT.SAME_YD * Nav.LIFT.SAME_YD
end

-- Ends our episode. endLift: also AA.Lift's own (never when the lift is now
-- someone else's to drive, or it has already ended it itself).
function Nav:_liftCancel(endLift)
    local ep = self._liftEp
    if not ep then return end
    self._liftEp = nil
    if ep.ticker then pcall(function() ep.ticker:Cancel() end) end
    ep.ticker = nil
    if endLift and AA.Lift and AA.Lift.End then pcall(function() AA.Lift:End() end) end
end

-- The feet stop and the current leg is dropped (its callback unfired, its
-- continuations stale), but nothing else: no world-route park, no episode end.
function Nav:_liftQuiet()
    bumpGen(self)
    self._active = false
    self._callback = nil
    self._destination = nil
    self._interactTarget = nil
    self._owner = nil
    if AA.Steering then pcall(function() AA.Steering:Stop() end) end
    if AA.ClickToMove then pcall(function() AA.ClickToMove:Stop() end) end
    if self._avoidEnd then self:_avoidEnd() end
    if self._liftEp then self._liftEp.walking = false end
end

-- endLift: AA.Lift's episode is still up (lift.lua's own "fail" has ended it).
-- The feet stop either way: a walk to the door must not outlive the episode.
function Nav:_liftFail(ep, why, endLift)
    if self._liftEp ~= ep then return end
    self:_liftCancel(endLift)
    self:_liftQuiet()
    AA.Log:Warn(LOG, "lift: %s (goal %.0f, %.0f, %.0f)", tostring(why), ep.x, ep.y, ep.z)
    if ep.cb then pcall(ep.cb, false, "lift: " .. tostring(why)) end
end

-- One tick of an episode.
function Nav:_liftStep(ep)
    if self._liftEp ~= ep then
        if ep.ticker then pcall(function() ep.ticker:Cancel() end) end
        return
    end
    if AA.paused then return end
    local Lf, C = AA.Lift, Nav.LIFT
    if not (Lf and Lf.Tick) then return self:_liftFail(ep, "the lift module is not loaded", true) end
    if (GetTime() - ep.started) > C.MAX_SECS then
        return self:_liftFail(ep, ("no ride %s in %ds"):format(tostring(ep.dir), C.MAX_SECS), true)
    end
    self._liftTicking = true
    local ok, r = pcall(Lf.Tick, Lf, ep.dir)
    self._liftTicking = false
    if self._liftEp ~= ep then return end
    if not ok or type(r) ~= "table" then
        return self:_liftFail(ep, "tick threw: " .. tostring(r), true)
    end

    if r.state == "walk" then
        local rx, ry, rz = tonumber(r.x), tonumber(r.y), tonumber(r.z)
        if not validXYZ(rx, ry, rz) then return self:_liftFail(ep, "no spot to walk to", true) end
        local key = ("%.1f,%.1f,%.1f"):format(rx, ry, rz)
        if ep.walking and ep.walkKey == key then return end
        ep.walkKey, ep.walking = key, true
        local tok = {}
        ep.walkTok = tok
        local o = ep.opts or {}
        local inner = { owner = o.owner, groundOnly = o.groundOnly, noAvoid = o.noAvoid,
                        avoidExceptGuid = o.avoidExceptGuid, arriveWithin = tonumber(r.radius),
                        noLift = true, _liftEp = ep }
        local accepted = self:MoveTo(rx, ry, rz, function(done, why)
            if self._liftEp ~= ep or ep.walkTok ~= tok then return end
            ep.walking = false
            if done then ep.walkFails = 0 return end
            ep.walkFails = ep.walkFails + 1
            if ep.walkFails >= C.WALK_FAILS then
                self:_liftFail(ep, ("could not walk to the lift (%s)"):format(tostring(why)), true)
            end
        end, nil, inner)
        -- Refused by the owner arbiter: ask again next tick.
        if accepted == false and self._liftEp == ep and ep.walkTok == tok then ep.walking = false end
        return
    end
    if r.state == "hold" then return end
    if r.state == "fail" then
        -- lift.lua has already ended its episode and said why.
        return self:_liftFail(ep, tostring(r.why or "the ride failed"), false)
    end
    if r.state == "done" then
        self:_liftCancel(false)
        local now = GetTime()
        local rec = self._liftRides
        if rec and (now - rec.at) <= C.RIDES_SECS and liftSame(rec, ep.x, ep.y, ep.z) then
            rec.n, rec.at = rec.n + 1, now
        else
            self._liftRides = { x = ep.x, y = ep.y, z = ep.z, n = 1, at = now }
        end
        -- Off at the far level and the goal STILL wants a lift: never ride again.
        local px, py, pz = playerPos()
        local okW, again = pcall(Lf.Wanted, px, py, pz, ep.x, ep.y, ep.z)
        if px and okW and again then
            AA.Log:Warn(LOG, "lift: rode %s and (%.0f, %.0f, %.0f) still wants the lift %s -- not riding again",
                tostring(ep.dir), ep.x, ep.y, ep.z, tostring(again))
            if ep.cb then pcall(ep.cb, false, "lift: still on the wrong level after the ride") end
            return
        end
        AA.Log:Debug(LOG, "lift: off at the far level, walking on to (%.0f, %.0f, %.0f)", ep.x, ep.y, ep.z)
        self:MoveTo(ep.x, ep.y, ep.z, ep.cb, ep.it, ep.opts)
    end
end

-- A caller that drives AA.Lift itself (opts.noLift, not our own walk) takes
-- the feet: our episode ends, AA.Lift's is left for it. Called before MoveTo's
-- flood coalescer, which would otherwise fold that caller's walk to the lift's
-- door into OUR walk to the same door and leave both ticking the lift.
function Nav:_liftYield(opts)
    if self._liftEp and opts and opts.noLift and opts._liftEp ~= self._liftEp then
        self:_liftCancel(false)
    end
end

-- MoveTo's question. Answers handled, result: handled = MoveTo returns `result`
-- and routes nothing; not handled = route as ever.
function Nav:_liftGate(x, y, z, callback, interactTarget, opts)
    local ep = self._liftEp
    if opts and opts.noLift then
        -- Our own walk to the lift, or a caller that drives the lift itself
        -- (that one has already ended our episode: Nav:_liftYield).
        return false
    end
    local Lf = AA.Lift
    if not (Lf and type(Lf.Wanted) == "function" and type(Lf.Tick) == "function") then
        if ep then self:_liftCancel(false) end
        return false
    end
    if ep and liftSame(ep, x, y, z) then
        -- The newest ask's goal (a drifting mob) and callback; nothing restarts.
        ep.x, ep.y, ep.z, ep.opts = x, y, z, opts
        if callback then ep.cb = callback end
        if interactTarget then ep.it = interactTarget end
        return true, true
    end
    local px, py, pz = playerPos()
    local dir
    if px then
        local okW, w = pcall(Lf.Wanted, px, py, pz, x, y, z)
        if okW then dir = w end
    end
    -- Aboard OUR ride, it finishes whatever the new goal is (lift.lua L:Committed).
    if ep and Lf.Committed then
        local okC, c = pcall(Lf.Committed, Lf)
        if okC and c then dir = c end
    end
    if dir ~= "up" and dir ~= "down" then
        if ep then self:_liftCancel(true) end
        return false
    end
    if ep then
        ep.x, ep.y, ep.z, ep.dir = x, y, z, dir
        ep.cb, ep.it, ep.opts = callback, interactTarget, opts
        return true, true
    end

    local now = GetTime()
    local rec = self._liftRides
    if rec and (now - rec.at) <= Nav.LIFT.RIDES_SECS and liftSame(rec, x, y, z)
       and rec.n >= Nav.LIFT.MAX_RIDES then
        AA.Log:Warn(LOG, "lift: rode %d times toward (%.0f, %.0f, %.0f) in %ds -- refusing another",
            rec.n, x, y, z, Nav.LIFT.RIDES_SECS)
        if callback then pcall(callback, false, "lift: ride loop") end
        return true, nil
    end

    self:_liftQuiet()
    ep = { x = x, y = y, z = z, dir = dir, cb = callback, it = interactTarget, opts = opts,
           started = now, walkFails = 0 }
    self._liftEp = ep
    self._lastMoveToAt = now
    AA.Log:Info(LOG, "(%.0f, %.0f, %.0f) is on the other level: taking the lift %s first", x, y, z, dir)
    if C_Timer and C_Timer.NewTicker then
        ep.ticker = C_Timer.NewTicker(Nav.LIFT.TICK_SECS, function() self:_liftStep(ep) end)
    end
    self:_liftStep(ep)
    return true, true
end

function Nav:MoveTo(x, y, z, callback, interactTarget, opts)
    -- === PAUSED MEANS DO NOT START DRIVING ==============================
    --
    -- Owner, 2026-09-25: "pausing does not stop pathing". Steering gates on
    -- AA.paused and drops its keys, but that is the last link in the chain --
    -- every caller above it kept requesting routes, so AANav sessions opened,
    -- corridors landed and Travel kept handing them to a Steering that would
    -- not walk them. The user sees planning and re-planning continue after
    -- pressing pause, which is indistinguishable from pause not working.
    --
    -- Refused HERE because this is the one door every mover goes through --
    -- questing, the gatherer, travel, flight, world routes. Gating each caller
    -- is how one gets missed.
    --
    -- The callback is invoked with failure rather than dropped: a caller that
    -- waits forever on a callback that never comes is a wedge, and pause must
    -- not create one.
    if AA.paused then
        AA.Log:Debug(LOG, "MoveTo refused: paused (owner=%s)", tostring(opts and opts.owner))
        if callback then pcall(callback, false, "paused") end
        return
    end

    -- ON A TAXI (owner, 2026-10-05: "im on a flight path and its trying to
    -- path and nav?"). The quest engine re-issued a ground route every 1-2 s
    -- for the whole flight and Steering pressed keys against the gryphon.
    -- HOLD, like resting below, for the same reason: a refusal fires the
    -- callback and its callers penalise it. Only the LATEST request is kept,
    -- and replayed once UnitOnTaxi reads false. AA.IsOnTaxi defaults false
    -- when unreadable, so an unreadable read never holds a move. Steering is
    -- stopped, not Nav:Stop -- that would also stop Flight, which owns its
    -- own taxi handling (flight.lua StartFlight holds on IsOnTaxi).
    if AA.IsOnTaxi and AA.IsOnTaxi("player") then
        self:_holdForTaxi(x, y, z, callback, interactTarget, opts)
        return true
    end

    -- RESTING (2026-09-30, aa/systems/rest.lua): HOLD, do not refuse. A refusal
    -- fires the callback synchronously and nine callers penalise it -- the
    -- gatherer re-issues inside the same call chain and burns all 3 node
    -- strikes at once, looting backs corpses off, fishing abandons chests,
    -- vendor runs start a 300 s cooldown (plan 2026-09-30-consumables-rest,
    -- "MoveTo caller audit"). A held request is accepted and replayed when the
    -- rest ends; a combat-owned move (flee) ends the rest instead and falls
    -- through.
    if AA.Rest and AA.Rest.ShouldHold and AA.Rest:ShouldHold(opts) then
        AA.Rest:HoldMove(self, x, y, z, callback, interactTarget, opts)
        AA.Log:Debug(LOG, "MoveTo held while resting (owner=%s)", tostring(opts and opts.owner))
        return true
    end

    -- APPLYING A WEAPON STONE (2026-12-01, aa/systems/consumable_upkeep.lua):
    -- the same hold as resting, for the few seconds a stone or oil goes on.
    -- A combat move cancels the apply and falls through.
    if AA.ConsumableUpkeep and AA.ConsumableUpkeep.ShouldHold and AA.ConsumableUpkeep:ShouldHold(opts) then
        AA.ConsumableUpkeep:HoldMove(self, x, y, z, callback, interactTarget, opts)
        AA.Log:Debug(LOG, "MoveTo held while applying a weapon stone (owner=%s)", tostring(opts and opts.owner))
        return true
    end

    -- How close this caller actually needs to get, in yards. Stashed on self
    -- rather than threaded through _startAANavGround/_launchFlight, both of
    -- which are reached from several call sites that have no opts of their own.
    -- Set on EVERY MoveTo (nil when unspecified) so a previous caller's
    -- tolerance can never leak into the next journey.
    self._arriveWithin = tonumber(opts and opts.arriveWithin)
    -- A STRICT arrival height (yd), the same way: the quest engine's approach to a
    -- unit a floor above or below (Pal / Gretchen Dedmar, 2026-11-22). nil =
    -- Steering's own ARRIVE_GOAL_Z, as before.
    self._arriveZ = tonumber(opts and opts.arriveZ)
    if not validXYZ(x, y, z) then
        local now = GetTime()
        if now - (self._lastBadDestWarnAt or 0) > 5 then
            self._lastBadDestWarnAt = now
            AA.Log:Debug(LOG, "MoveTo refused: malformed destination (%s,%s,%s) owner=%s",
                tostring(x), tostring(y), tostring(z), tostring(opts and opts.owner))
        end
        if callback then callback(false) end
        return
    end

    -- (0,0,0) backstop. A node's ObjectManager position momentarily reading
    -- the origin previously sent V1 flying thousands of yards toward map
    -- centre chasing it. Scoped to interaction/gather callers so a legitimate
    -- travel move is never second-guessed.
    if x == 0 and y == 0 and z == 0 and opts and (opts.owner == "interaction" or opts.gather) then
        AA.Log:Debug(LOG,
            "MoveTo refused: (0,0,0) looks like a bad position read, not a real target (owner=%s gather=%s)",
            tostring(opts.owner), tostring(opts.gather))
        if callback then callback(false) end
        return
    end

    local now = GetTime()

    -- A caller driving the lift itself ends our lift episode (Nav:_liftYield).
    self:_liftYield(opts)

    -- Flood coalescer. A per-frame caller must not tear down and restart the
    -- routing every tick; V1 measured hundreds of AANav sessions a second and
    -- the server answering http_602/604. Only blocks a same-spot re-issue
    -- inside the window -- a real re-path or a resume passes straight through.
    if self._active and self._destination and self._lastMoveToAt
       and (now - self._lastMoveToAt) < REISSUE_WINDOW
       and not (opts and opts.noAvoid and self._avoid) then   -- a leg dropping its rings is a new ask
        local dx = (self._destination.x or 0) - x
        local dy = (self._destination.y or 0) - y
        local dz = (self._destination.z or 0) - z
        if (dx * dx + dy * dy + dz * dz) < REISSUE_DIST_SQ then
            if callback then self._callback = callback end
            if interactTarget then self._interactTarget = interactTarget end
            return
        end
    end

    -- Movement arbiter: one owner of the feet at a time. This is what stops a
    -- kill handler (travel) and a combat pull both restarting legs to chase
    -- the same mob without needing four separate throttles.
    local reqOwner = (opts and opts.owner) or "travel"
    if self._active and self._owner
       and (NAV_OWNER_PRI[reqOwner] or 1) < (NAV_OWNER_PRI[self._owner] or 1)
       and (now - (self._lastMoveToAt or 0)) < NAV_OWNER_TTL then
        -- SAY SO, AND SAY NO. This used to `return` bare -- no callback, no log
        -- line -- so a mover whose request was dropped for up to NAV_OWNER_TTL
        -- (10 s) had no way to know: it assumed the leg was in flight and did
        -- not re-ask. QuestEngine hit exactly this (its owner string was not
        -- even a key here, so every quest move sat at priority 1 behind
        -- looting's "interaction"), and the symptom was a character walking to
        -- a corpse while being beaten on, with nothing in any log.
        --
        -- `false` is the first RETURN VALUE MoveTo has ever had; every existing
        -- caller ignores it, so this is additive.
        AA.Log:Debug("Navigation",
            "MoveTo refused: owner %s (pri %d) cannot take the feet from %s (pri %d), claim %.1fs old",
            tostring(reqOwner), NAV_OWNER_PRI[reqOwner] or 1,
            tostring(self._owner), NAV_OWNER_PRI[self._owner] or 1,
            now - (self._lastMoveToAt or 0))
        return false
    end

    -- THE OTHER LEVEL OF A LIFT SITE: ride it first (Nav:_liftGate, above
    -- MoveTo). After the arbiter, so a lift never takes the feet from a
    -- higher-priority owner; before the leg below, which it replaces.
    local liftHandled, liftResult = self:_liftGate(x, y, z, callback, interactTarget, opts)
    if liftHandled then return liftResult end

    -- A genuinely new leg. Bump the generation so any continuation still
    -- pending from the previous leg drops itself instead of finishing into
    -- this one.
    local gen = bumpGen(self)

    -- AA.ConsumableUpkeep reads _lastMoveToAt (set only on an ACCEPTED move) to drop a stale held-move replay.
    self._lastMoveToAt = now
    self._owner = reqOwner
    self._destination = { x = x, y = y, z = z }
    self._callback = callback
    self._interactTarget = interactTarget
    self._flightMode = false
    self._active = true

    opts = opts or {}

    -- ROUTE AROUND AGGRO RINGS: this leg's state, or none. A combat-owned move
    -- (a combat chase, the pull-back walk, a fight-spot move) never avoids --
    -- UNLESS it is a retreat, which says so itself: opts.avoidInFlight = true
    -- (aa/systems/fleeing.lua; see the head of the AVOID section). Only a plain
    -- true. opts.avoidExceptGuid names the mob a caller is walking TO (it and
    -- its pack are not avoided); opts.noAvoid opts a leg out;
    -- opts.onAvoidSent(n) is told each time n rings go with an ask.
    self:_avoidEnd()
    local inFlight = opts.avoidInFlight == true
    if (reqOwner ~= "combat" or inFlight) and not opts.noAvoid then
        self._avoid = { except = opts.avoidExceptGuid, replans = 0, replanAt = -1e9,
                        retreat = inFlight or nil,
                        -- A retreat's verdict on a ringed answer that is not a
                        -- clean way round (nav.lua's spec.judge). Retreat legs only.
                        judge = (inFlight and type(opts.ringJudge) == "function") and opts.ringJudge or nil,
                        onSent = type(opts.onAvoidSent) == "function" and opts.onAvoidSent or nil }
        -- ONE PLAN PER DESTINATION: a move to (near) a spot asked for a
        -- moment ago continues that spot's commitment -- its rings, its
        -- verdict, its re-plan budget. Never a retreat's (see that section).
        if not inFlight then
            local c = self:_avoidCommitOpen(x, y, now)
            self._avoid.commit = c
            if c.bare then self._avoid.bare = true end
        end
    elseif not opts.noAvoid and avoidBlacklist() then
        -- ...BUT A GRIND RUN'S BLACKLIST ZONES RIDE IT (final review I-1, 2026-11-11):
        -- the defend approach, the pull-back drag and the unreachable-retreat walk
        -- are combat-owned, and walked straight into a zone. A bare leg sends the
        -- zones alone (_avoidArm), never a ring; like a retreat it leaves out any
        -- zone we stand in (a.combatBlack). No circles: no state, exactly as before.
        self._avoid = { bare = true, combatBlack = true, replans = 0, replanAt = -1e9 }
    end

    local groundOnly = opts.groundOnly or false
    local gather = opts.gather or false
    local flythrough = opts.flythrough or false
    local flightForm = opts.flightForm
    local gatherLike = gather or flythrough

    -- Flyable-area read. Gather mode treats an unreadable result as FLYABLE:
    -- gather nodes are outdoors, and a taint false negative that grounds the
    -- bot is a real recorded failure. Non-gather keeps the safe false default.
    local flyable
    if gatherLike then
        flyable = AA.SafeBool(true, IsFlyableArea)
    else
        flyable = AA.SafeBool(false, IsFlyableArea)
    end

    local useMounts = AA.Config:Get("nav.use_mounts", true)
    local flyEnabled = AA.Config:Get("nav.fly_enabled", true)
    -- 50 by owner instruction, 2026-08-06 ("within 50 yards"). Was 100, back
    -- when this was a pure distance test with no grounded check beside it.
    -- tonumber, NOT a bare `or 50`: the `or` catches nil/false and passes a
    -- STRING straight through to `dist <= flyMinDist` below, which throws
    -- inside the one door every mover uses. The GUI that writes this key
    -- already launders it on read (aa/ui/panels/settings.lua:917, :3346);
    -- the engine reader was the odd one out.
    local flyMinDist = tonumber(AA.Config:Get("nav.fly_min_distance", 50)) or 50

    local dist = 0
    local px, py, pz = playerPos()
    if px then
        local dx, dy, dz = px - x, py - y, pz - z
        dist = (dx * dx + dy * dy + dz * dz) ^ 0.5
    end

    -- === NO FLIGHT ON A CLASSIC CLIENT, AND NOT VIA A SETTING ============
    --
    -- Owner, 2026-09-26: flying is "none in this build". The Navigation settings
    -- page now hides the three flight controls on a Classic flavour -- but
    -- hiding a control is not a gate, and the control it hid was the only off
    -- switch. The decision has to live where the decision is taken.
    --
    -- Two things made this reachable rather than theoretical:
    --   * `flyable` above is AA.SafeBool(TRUE, IsFlyableArea) for a gather-like
    --     leg, so an UNREADABLE answer reads as "yes, fly". 1.60's answer is not
    --     measured (MD/classic_beta/captures/gathering-professions.md:920).
    --   * flightGate was `gatherLike or (useMounts and flyEnabled)`, so a
    --     gather leg bypassed fly_enabled outright -- the bypass is deliberate
    --     on retail ("gather means fly if you can") and wrong here.
    -- Together: a gather leg on 1.60 entered the flight branch, _ensureMounted
    -- ("flying") ran, and aa/systems/actions.lua's `if #flying == 0 then flying
    -- = ground end` summoned a GROUND mount to fly with.
    --
    -- (A paragraph here still named IsClassic() and ended "Only an affirmative
    -- Classic answer closes the gate." That is FALSE -- an affirmative Classic
    -- answer for anniversary (TBC 2.5) or classic (MoP 5.5) must NOT close it --
    -- and it sat two lines above the gate it claimed to describe, immediately
    -- followed by its own correction. Deleted in the final review, 2026-09-26.
    -- The nil-is-not-an-answer reasoning it carried is kept below, on the right
    -- predicate: HasNoFlying() is read `== true`, so a nil from an unrecognised
    -- client reaches the gate as false and flight stays available.)
    --
    -- HasNoFlying, NOT IsClassic. Review caught the first cut of this using
    -- IsClassic(), which would have taken flying away from anniversary (TBC 2.5,
    -- flying in Outland) and classic (MoP 5.5, flying broadly) -- both of which
    -- have it. Only the 1.x clients have none. See aa/core/flavour.lua.
    local noFlight = (AA.Flavour and AA.Flavour.HasNoFlying and AA.Flavour:HasNoFlying()) == true
    local flightGate = Nav._flightGate(gatherLike, useMounts, flyEnabled, noFlight)
    if noFlight and not self._warnedNoFlight then
        self._warnedNoFlight = true
        AA.Log:Debug(LOG, "flight is disabled on this flavour, ground routing only")
    end
    local outdoors = AA.IsOutdoors and AA.IsOutdoors() or true

    if gatherLike then
        -- "gather leg", not "gather flight": this is logged BEFORE the
        -- fly-or-walk decision below, and on a groundOnly / no-flying leg it is
        -- always a walk (issue #81 read a walk-to-interact as a flight).
        AA.Log:Debug(LOG,
            "gather leg: flyable=%s outdoors=%s dist=%.0f flightForm=%s flythrough=%s groundOnly=%s noFlight=%s",
            tostring(flyable), tostring(outdoors), dist,
            tostring(flightForm), tostring(flythrough), tostring(groundOnly), tostring(noFlight))
    end

    if not groundOnly and flightGate and flyable and outdoors and not inCombat() then
        local mode = {
            gather = gather, flightForm = flightForm,
            flythrough = flythrough, gatherLike = gatherLike,
        }
        -- === ALWAYS FLY, WITH ONE EXCEPTION ==========================
        --
        -- Owner, 2026-08-06: "we should ALWAYS fly, unless we are already
        -- landed and can quickly walk to a node within 50 yards, ignore the
        -- time to travel now, that wasnt the best idea really."
        --
        -- BOTH HALVES ARE REQUIRED. Distance alone was the old rule; being
        -- already ON THE GROUND is what makes walking cheap, because the cost
        -- being avoided is the takeoff, not the yards. Airborne, there is no
        -- takeoff left to save -- so a node 10 yd away is still flown to,
        -- rather than landing in order to walk the last few steps.
        local grounded = not AA.SafeBool(false, IsFlying)
        if not (grounded and dist <= flyMinDist) then
            self:_launchFlight(x, y, z, gen, mode)
            return
        end
    end

    -- Flightless client (Forever): a long leg starts with the ground mount.
    -- opts.mountUp (a slave following a mounted master, slave_follow.lua) mounts
    -- for a leg of any length; every other gate in _groundMountWanted still holds.
    local mountDist = (opts.mountUp == true) and math.huge or dist
    if noFlight and self:_groundMountFirst(x, y, z, gather, gen, mountDist, gatherLike) then return end

    self:_startAANavGround(x, y, z, gather)
end

-- =========================================================================
-- === FLIGHT LAUNCH =======================================================
-- =========================================================================
--
-- Pulled out of MoveTo so the fly-or-walk decision above reads as a decision
-- rather than as a wall of mounting callbacks.
--
-- A travel-TIME comparison lived here briefly (2.119.0): it measured the AANav
-- corridor, divided both routes by their speeds, and picked the faster. It
-- worked -- the bot chose ground for a 153 yd corridor at 12s against 20s in
-- the air -- and the owner withdrew it the same day: "ignore the time to
-- travel now, that wasnt the best idea really". Recorded because the code was
-- correct and the DECISION was the problem; anyone rediscovering the idea
-- should know it has been tried and rejected, not merely never attempted.
Nav.ETA_POLL = 0.1

function Nav:_launchFlight(x, y, z, gen, mode)
    self:_ensureMounted("flying", function(useGround)
        if stale(self, gen) then return end
        if useGround then
            self:_startAANavGround(x, y, z, mode.gather)
        elseif AA.Flight then
            self._flightMode = true
            self._active = true
            local fopts
            if mode.gatherLike or mode.flightForm then
                fopts = { gather = mode.gather, flightForm = mode.flightForm,
                          flythrough = mode.flythrough }
            end
            pcall(function() AA.Flight:StartFlight(x, y, z, fopts) end)
        else
            AA.Log:Warn(LOG, "flight controller not available, using ground")
            self:_startAANavGround(x, y, z, mode.gather)
        end
    -- mode.gatherLike USED TO BE THREADED HERE as _ensureMounted's
    -- noMountFallback. It no longer exists: every exit that leaves us on the
    -- ground now reports "use the ground path" whether the leg is a gather leg or
    -- not, so there is nothing left for the flag to select. See the contract note
    -- above _ensureMounted.
    end, mode.flightForm)
end

-- =========================================================================
-- === WORLD ROUTING =======================================================
-- =========================================================================
--
-- Ported from V1 navigation.lua:1642-2830. This is the half of navigation that
-- gets the character to ANOTHER MAP: boats, zeppelins, portals, flight masters
-- and teleport items/spells.
--
-- === WHERE THE ROUTE COMES FROM ==========================================
--
-- Not from a table in this addon. The route lives in the AANav server as a
-- Dijkstra world graph; we ask for a plan (GET /world-route, wrapped by
-- AA.Nav:RequestWorldRoute in aa/systems/nav.lua) and EXECUTE the legs it hands
-- back. That split is deliberate and is V1's: the graph is 4000+ nodes of DB2
-- extract, and a client-side copy would be stale the day an expansion ships.
--
-- The reply has TWO parts:
--
--   legs       the Dijkstra path -- walk / flight / portal / boat / zeppelin /
--              transit / flight_master / taxi, in order.
--   teleports  an ADVISORY array, not part of the path. Hearthstones, toys and
--              self-cast portals have no fixed graph source node, and a hearth
--              destination is DYNAMIC -- the server cannot know which inn this
--              character is bound to (V1's note at navigation.lua:2211). So the
--              server lists what MIGHT shortcut the journey and this client
--              decides, by evaluating each entry's `requires` against the
--              actual character.
--
-- === WHAT AN UNEXECUTABLE LEG DOES =======================================
--
-- It ABORTS THE JOURNEY. Every failure path below ends in the caller's callback
-- being invoked with false and a reason, and a line in the log saying which leg
-- and why. Nothing here ever "skips a leg and carries on": the legs after a
-- portal are coordinates on the OTHER SIDE of that portal, so continuing past a
-- portal that was never clicked hands MoveTo a destination on a map we are not
-- standing on -- which is a character flying into the ocean.
--
-- That is ONE DELIBERATE DIVERGENCE FROM V1, and it is called out here rather
-- than buried: V1 navigation.lua:1909-1914 SKIPS an unrecognised leg type and
-- advances. See Nav:_executeNextWorldLeg's else branch.
--
-- === THE CONFIG KEYS =====================================================
--
-- Two sets of names exist for the same five switches and both are read, panel
-- name first. V1's names are what the ported code was written against
-- (nav.use_portals / nav.use_mage_portals / nav.use_flightmaster). The Settings
-- panel (aa/ui/panels/settings.lua, "Cross-Continent Travel") renders the same
-- five under nav.cc_enabled / nav.cc_boats / nav.cc_flightmasters /
-- nav.cc_portals / nav.cc_hearthstone and currently writes NONE of them,
-- because it was built while this function was a stub and it says so on screen.
-- Reading both means enabling those checkboxes is the only change that panel
-- needs. No key is invented here: every one already exists in one of the two
-- files.
local function worldCfg(panelKey, v1Key, default)
    local v = AA.Config:Get(panelKey)
    if v ~= nil then return v end
    if v1Key then
        v = AA.Config:Get(v1Key)
        if v ~= nil then return v end
    end
    return default
end

-- Timings, all V1's, kept as named constants so the numbers are readable
-- instead of scattered through the code as bare literals.
local WORLD = {
    PORTAL_TICK          = 0.5,
    PORTAL_TRIES         = 30,    -- 15s to find and reach the portal object
    PORTAL_RANGE         = 5,     -- yards: close enough to interact
    -- How far the DESTINATION-TAIL fallback in _findAndUsePortal may look.
    -- Deliberately tiny next to the 300yd exact-name search: the fallback is a
    -- looser needle, so it is only allowed to see the ground we have already
    -- walked to. See the note there.
    PORTAL_FALLBACK_RANGE = 40,
    PORTAL_TRANSIT_TRIES = 20,    -- 20 * 0.5s = 10s for the loading screen
    TRANSIT_MAX_SECS     = 300,   -- 5 min for a boat/zeppelin to come round
    -- Classic boat/zeppelin legs driven by AA.Transport. Transport has its own
    -- per-phase budgets (wait 15 min, ride, exit); this is only the backstop
    -- for a tick that holds forever (e.g. a position that never reads).
    TRANSPORT_TICK       = 0.25,
    TRANSPORT_MAX_SECS   = 2700,  -- 45 min
    TRANSPORT_WALK_FAILS = 3,     -- consecutive failed walks to a transport spot
    TRANSPORT_REWALK_YD  = 3,     -- a walk goal that moved this far is re-issued
    TRANSPORT_SLOW_TICK  = 0.5,   -- while waiting for it to dock / riding
    TRANSPORT_REARRIVE_SECS = 2,  -- no new walk to a just-arrived goal for this long
    TRANSPORT_REARRIVE_MAX  = 5,  -- arrive -> same walk again, in a row, then fail
    TRANSPORT_STALE_WALK_SECS = 10, -- an unanswered walk with Nav idle is re-issued
    TRANSPORT_LOOP_YD    = 5,     -- a failed walk that ends this near its spot arrived
    -- Classic teleport triggers (the Deeprun Tram's four): walk into one, wait
    -- for the map to change. Bounded: AT_MAX_SECS of unpaused time in all.
    AT_TICK              = 0.25,
    AT_MAX_SECS          = 60,
    AT_WALK_FAILS        = 3,     -- failed walks to the trigger, then the leg fails
    AT_NUDGE_SECS        = 3,     -- arrived, not through: a straight step to the centre this often
    AT_NUDGES            = 3,
    AT_STRAIGHT_YD       = 20,    -- no path, but the trigger this close and level: walk straight in
    AT_STRAIGHT_DZ       = 4,
    AT_SETTLE            = 2.0,   -- after the map changed: the loading screen
    -- Classic only: a same-map trip at least this long asks the world graph
    -- whether a ride (the tram, an island boat) beats the walk.
    SAME_MAP_ASK_YD      = 800,
    FM_TICK              = 0.5,
    FM_TRIES             = 30,    -- 15s to find and approach the NPC
    FM_RANGE             = 6,     -- yards
    -- Forever (#121): 5.5 yd drew "too far away" and the taxi map never opened
    -- (35 s of clicks from one spot); QuestInteraction opens the same flight
    -- master at 2.2 yd -- the interact range there is ~3 yd.
    FM_RANGE_CLASSIC     = 3,
    FM_APPROACH_TRIES    = 60,    -- 30s to get into range once one is locked
    FM_HANDOFF_YD        = 20,    -- a failed walk this near a flight master's leg hands over to it
    TAXI_BOARD_TICK      = 2.5,
    TAXI_BOARD_TRIES     = 14,    -- 14 * 2.5s = 35s
    -- 20 min absolute safety cap (only a stuck UnitOnTaxi read should ever reach it).
    -- Was 420: Moonglade -> Thunder Bluff runs past 7 minutes, and the world route
    -- gave up in the air over Stonetalon (2026-12-01, Daemonic druid, "Back to
    -- Thunder Bluff"); classic's longest flights are over 10.
    TAXI_FLIGHT_MAX      = 1200,
    TP_TRIES             = 10,    -- ~5s of retries on a transient block
    TP_CONFIRM_TRIES     = 8,     -- 8 * 0.25s = 2s to see a cast bar start
    TP_CASTEND_TRIES     = 60,    -- 60 * 0.25s = 15s, covers long channels
    TP_TRANSIT_TRIES     = 120,   -- 120 * 0.5s = 60s, generous for a load screen
    JUMP_YARDS           = 100,   -- a position jump this big IS a transit
}

-- === SMALL OBJECT READS ==================================================
--
-- V2 hands objects around in two shapes: an engine bucket object (has
-- .truePointer/.pointer and a position() method) and a plain long-range record
-- from AA.ObjectManager:FindFar (has .pointer/.x/.y/.z). Both arrive here, so
-- these three normalise over them. Same shape aa/systems/interact.lua:112-140
-- uses, which is where the pattern was copied from.

-- NEVER HAND A LUA TABLE TO A NATIVE -- see the same fix in
-- quest_interaction.lua and interact.lua. The `or o` fallback returned the
-- TABLE when both rawgets missed, and rawget misses on every engine object
-- because its traits arrive through __index ([CBGATH-4.9], [CBAPI-17]).
-- ObjectInteract / ObjectExists then dereference it as an address: a memory
-- access violation that pcall cannot catch, which is exactly how the client
-- died on 2026-09-24.
--
-- This one reaches PORTALS and FLIGHT MASTERS -- units, not gameobjects -- so
-- it is the same crash one world-travel leg away.
local function objPointer(o)
    if type(o) ~= "table" then return o end
    local p
    pcall(function() p = o.truePointer or o.pointer end)
    if p == nil or type(p) == "table" then return nil end
    return p
end

local function objLivePos(o)
    if o == nil then return nil end
    local x, y, z
    local ptr = (type(o) == "table") and (rawget(o, "truePointer") or rawget(o, "pointer")) or nil
    if ptr and type(AA.Host.ObjectPosition) == "function" then
        local ok, a, b, c = pcall(AA.Host.ObjectPosition, ptr)
        if ok and type(a) == "number" then x, y, z = a, b, c end
    end
    if type(x) ~= "number" and type(o) == "table" then
        pcall(function() x, y, z = o.position() end)
        if type(x) ~= "number" then x, y, z = o.x, o.y, o.z end
    end
    if type(x) ~= "number" then return nil end
    return x, y, z
end

-- Does this handle still refer to something? DEFAULTS TRUE when the probe
-- cannot answer. A nil/absent ObjectExists means "not visible from here", never
-- "the flight master vanished" -- and treating an unreadable probe as gone
-- would abandon a leg that was fine.
local function objAlive(o)
    local f = AA.Host.ObjectExists
    if type(f) ~= "function" then return true end
    local ptr = objPointer(o)
    -- No pointer is UNREADABLE, not gone -- the same fail-open this function
    -- already applies to a throwing probe, and for the stated reason: treating
    -- an unreadable object as vanished abandons a leg that was fine.
    if ptr == nil then return true end
    local ok, yes = pcall(f, ptr)
    if not ok then return true end
    return yes and true or false
end

local function interactWith(o)
    local H = AA.Host
    if not (H and type(H.Unlock) == "function" and type(H.ObjectInteract) == "function") then
        AA.Log:Error(LOG, "ObjectInteract is not available, cannot use portals or flight masters")
        return false
    end
    local ptr = objPointer(o)
    -- Fail CLOSED here, unlike objAlive above: refusing to interact costs a
    -- retry, interacting on a bad pointer costs the client.
    if ptr == nil then return false end
    return pcall(H.Unlock, H.ObjectInteract, ptr) and true or false
end

-- Walk toward a point during a search loop.
--
-- V1 re-issues ClickToMove(x,y,z) on every 0.5s search tick (navigation.lua
-- :2450 for the flight master, :2821 for the portal). Same here, through V2's
-- wrapper -- it is idempotent, and AA.ClickToMove:To stops Steering first so the
-- two movers can never both own the character (click_to_move.lua:122-126).
--
-- When click-to-move is not available on this build, hand the approach to
-- Steering instead -- the same mover aa/systems/interact.lua:298 uses to close
-- on a target -- and only when it is not already running, because Steering
-- OWNS a leg and restarting it every tick would mean it never finishes one.
local function approachPoint(x, y, z)
    if not validXYZ(x, y, z) then return false end
    if AA.ClickToMove then
        local avail = false
        pcall(function() avail = AA.ClickToMove:Available() and true or false end)
        if avail then
            local ok = false
            pcall(function() ok = AA.ClickToMove:To(x, y, z, { jitter = true }) and true or false end)
            if ok then return true end
        end
    end
    if AA.Steering then
        local active = false
        pcall(function() active = AA.Steering:IsActive() and true or false end)
        if not active then
            -- allowStraightLine, deliberately: this helper is a short NUDGE to
            -- a point we can already see (a flight master, a portal), not a
            -- journey -- which is why it prefers ClickToMove above, itself
            -- unrouted. Refusing here would leave it doing nothing on a build
            -- without CTM. A real routed move is Nav:MoveTo, further down.
            pcall(function()
                AA.Steering:MoveTo(x, y, z, function() end,
                    { allowStraightLine = true, owner = "navigation:approachPoint" })
            end)
        end
        return true
    end
    return false
end

-- Stop dead before an interact or a cast. V1 does `pcall(Unlock,
-- MoveForwardStop)`; V2's ClickToMove:Stop issues that AND the other five stop
-- primitives AND StopAutoRun, which is the one that actually clears a
-- click-to-move destination -- and a CTM destination outlives the call that set
-- it, so releasing the forward key alone would leave the server still walking us.
local function haltForAction()
    if AA.Steering then pcall(function() AA.Steering:ReleaseAll() end) end
    if AA.ClickToMove then pcall(function() AA.ClickToMove:Stop() end) end
end

-- === TRANSIT DETECTION ===================================================
--
-- Ported from V1 navigation.lua:1956 (_makeTransitDetector). Reports
-- (true, mapId) once the map changes OR the player jumps more than 100 yards
-- from where the detector was made.
--
-- The position half is not belt-and-braces, it is REQUIRED: orbs and portals
-- INSIDE one instance map -- Silvermoon <-> Undercity, both on Eastern Kingdoms
-- (map 0) -- never change the map id at all, and a map-only detector would time
-- out on a portal that worked perfectly.
local function makeTransitDetector()
    local startMap = AA.GetMapID() or 0
    local sx, sy, sz = playerPos()
    return function()
        local curMap = AA.GetMapID() or 0
        if curMap ~= startMap then return true, curMap end
        local cx, cy, cz = playerPos()
        if cx and sx then
            local jumped = false
            pcall(function()
                local dx, dy, dz = cx - sx, cy - sy, cz - sz
                jumped = (dx * dx + dy * dy + dz * dz) > (WORLD.JUMP_YARDS * WORLD.JUMP_YARDS)
            end)
            if jumped then return true, curMap end
        end
        return false, curMap
    end
end

-- === NAME RESOLUTION =====================================================
-- V1 navigation.lua:1923 / :1939. C_Spell.GetSpellName is the modern API and
-- GetSpellInfo().name is the fallback; both pcall-guarded.

local function spellNameFromId(spellId)
    if type(spellId) == "string" then return spellId end
    local name
    pcall(function()
        if C_Spell and C_Spell.GetSpellName then
            name = AA.Unwrap(C_Spell.GetSpellName(spellId))
        end
    end)
    if type(name) == "string" and name ~= "" then return name end
    return resolveSpellName(spellId)
end

local function itemNameFromId(itemId)
    if type(itemId) == "string" then return itemId end
    local name
    pcall(function()
        local raw
        if C_Item and C_Item.GetItemInfo then
            raw = C_Item.GetItemInfo(itemId)
        elseif GetItemInfo then
            raw = GetItemInfo(itemId)
        end
        raw = AA.Unwrap and AA.Unwrap(raw) or raw
        if type(raw) == "string" then name = raw end
    end)
    if type(name) == "string" and name ~= "" then return name end
    return nil
end

-- === TIMER REGISTRY ======================================================
--
-- Every ticker a world leg owns is registered here so Nav:Stop can actually
-- kill it. V1 does NOT do this -- its portal/boat/taxi tickers are anonymous
-- and a Stop mid-transit leaves them running until their own timeout. This
-- project has fixed the "kept going after STOP" defect three times already
-- (2.48.0, 2.50.2, and the halt list), and an anonymous ticker that keeps
-- clicking a flight master after the kill switch fired is the same defect.

function Nav:_worldTicker(interval, fn)
    local t = C_Timer.NewTicker(interval, fn)
    self._worldTimers = self._worldTimers or {}
    self._worldTimers[#self._worldTimers + 1] = t
    return t
end

function Nav:_cancelWorldTimers()
    local list = self._worldTimers
    self._worldTimers = {}
    if type(list) ~= "table" then return end
    for i = 1, #list do
        local t = list[i]
        pcall(function() t:Cancel() end)
    end
end

-- === JOURNEY TEARDOWN ====================================================
--
-- Deliver the outcome of a whole world route EXACTLY ONCE and tear the journey
-- down first. `wr.done` is the latch: several failure paths can race (a ticker
-- timing out while a Stop watchdog fires), and firing a caller's callback twice
-- would advance the gatherer's treasure route two steps for one failure.
--
-- `wr.onEnd` is a leg's own teardown for state that lives OUTSIDE this file
-- (the classic boat leg's AA.Transport episode). Cancelling the tickers stops
-- this file driving; it does not end an episode another module holds. Run once.
local function endLegOwned(wr)
    local f = wr.onEnd
    wr.onEnd = nil
    if type(f) == "function" then pcall(f) end
end

local function finishWorldRoute(self, wr, ok, why)
    if type(wr) ~= "table" or wr.done then return end
    wr.done = true
    if self._worldRoute == wr then self._worldRoute = nil end
    if self._worldRoutePending == wr then self._worldRoutePending = nil end
    self._worldRouteWaiting = false
    self._worldRouteWaitMap = nil
    self:_cancelWorldTimers()
    endLegOwned(wr)
    if ok then
        AA.Log:Info(LOG, "world route complete")
    else
        AA.Log:Error(LOG, "world route aborted: %s", tostring(why or "?"))
    end
    local cb = wr.finalCallback
    wr.finalCallback = nil
    if cb then pcall(cb, ok and true or false, why) end
end

-- Give up on the SERVER'S plan and ask for a fresh one from wherever we are
-- actually standing. V1 does this in three places (navigation.lua:1831, :2233,
-- :2351) and the reasoning is the same at all three: a portal, teleport or taxi
-- landed somewhere the graph did not predict, so every remaining leg's
-- coordinates belong to a map we are not on. Re-planning is the only correct
-- move; walking the stale legs is the ocean.
--
-- The caller's callback is HANDED OVER to the new journey rather than fired, so
-- it still gets exactly one answer.
--
-- === TWO STORM GUARDS, NEITHER OF WHICH IS IN V1 =========================
--
-- Each individual re-plan above is correct. Repeating one is not: a graph that
-- keeps predicting the wrong arrival map would bounce between "land" and
-- "re-plan" forever and drag the character round the world doing it, with every
-- single log line looking reasonable. V1 has no cap and this is exactly the
-- class of runaway this project has paid for before, so:
--
--   1. MAX_REPLANS re-plans inside one journey, then the journey fails loudly.
--      The counter ages out after REPLAN_WINDOW so a later, unrelated trip
--      starts fresh.
--   2. A re-plan SUPPRESSES teleport shortcuts for a minute. Almost every
--      re-plan is triggered by a teleport landing somewhere unpredicted, and
--      the very next plan would offer the same hearthstone -- which is now on
--      cooldown, so it would be "used" successfully, never fire, and burn the
--      full 60s transit timeout before failing. Walking the legs is the correct
--      answer once the shortcut has been spent.
local MAX_REPLANS = 4
local REPLAN_WINDOW = 600      -- seconds; older re-plans do not count
local TELEPORT_SUPPRESS = 60   -- seconds after a re-plan

function Nav:_rerouteFromHere(wr, delay, why)
    if type(wr) ~= "table" or wr.done then return end

    local now = GetTime()
    if now - (self._worldReplanAt or 0) > REPLAN_WINDOW then self._worldReplans = 0 end
    self._worldReplans = (self._worldReplans or 0) + 1
    self._worldReplanAt = now
    self._suppressTeleportUntil = now + TELEPORT_SUPPRESS

    if self._worldReplans > MAX_REPLANS then
        finishWorldRoute(self, wr, false,
            ("re-planned %d times without converging (last: %s) -- refusing to keep "
             .. "dragging the character around"):format(self._worldReplans, tostring(why)))
        return
    end

    wr.done = true
    if self._worldRoute == wr then self._worldRoute = nil end
    if self._worldRoutePending == wr then self._worldRoutePending = nil end
    self._worldRouteWaiting = false
    self._worldRouteWaitMap = nil
    self:_cancelWorldTimers()
    endLegOwned(wr)
    local dest, map, cb = wr.finalDest, wr.finalMap, wr.finalCallback
    wr.finalCallback = nil
    AA.Log:Warn(LOG, "world route: %s, re-planning from where we actually are (%d/%d)",
        tostring(why or "?"), self._worldReplans, MAX_REPLANS)
    C_Timer.After(tonumber(delay) or 1.5, function()
        -- Marks the next WorldMoveTo as a CONTINUATION of this journey rather
        -- than a fresh request, so the re-plan counter is not reset by the very
        -- call it is counting.
        Nav._worldReplanChain = true
        Nav:WorldMoveTo(dest.x, dest.y, dest.z, map, cb)
    end)
end

-- === STOP, AND THE ONE THING IT MUST NOT BREAK ===========================
--
-- Nav:Stop is BOTH the user's halt path (aa/core/halt.lua names AA.Navigation in
-- its mover list) AND the teardown a FLIGHT ARRIVAL runs on itself: flight reads
-- ._callback, calls Stop, then invokes the callback (see this file's header).
-- So at the instant Stop runs, "the user pressed STOP" and "a walk leg just
-- arrived" are indistinguishable.
--
-- V1 hit exactly this and wrote the scar down at navigation.lua:1778 --
--
--     "MoveTo's arrival path calls Stop(), which clears self._worldRoute --
--      restore it from this closure or the next leg silently never executes
--      (portal never clicked)."
--
-- -- and every leg continuation below re-installs self._worldRoute = wr for
-- that reason. That is ported verbatim.
--
-- What V1 left open is the other half: a GENUINE halt mid-route then left the
-- journey's callback unfired and the caller waiting forever, with nothing in the
-- log. One frame later the two cases are trivially different -- an arrival has
-- re-installed the route, a halt has not -- so the route is PARKED and
-- re-checked, and a real halt ends in callback(false) like every other failure
-- in this file.
function Nav:_parkWorldRoute()
    -- A same-map question still out (Nav:_sameMapCrossing): a Stop is a stop.
    if type(self._sameMapAsk) == "table" then
        self._sameMapAsk.why = "stopped"
        self._sameMapAsk = nil
    end
    local wr = self._worldRoute
    self._worldRoute = nil
    self._worldRouteWaiting = false
    self._worldRouteWaitMap = nil
    self:_cancelWorldTimers()
    if type(wr) ~= "table" or wr.done then return end
    -- ON A MOVING DECK (final review I1): a Stop while the classic transport
    -- leg is boarding, riding or stepping off -- a fight's face-stop, a loot or
    -- rest that stops the feet -- must not end the journey: ending it ends
    -- the AA.Transport episode mid-ride, and the retry re-plans from the deck
    -- and walks off it. The leg keeps its journey and its episode (parkHold
    -- re-installs both and restarts its ticker). Only a halt of the BOT
    -- (AA.running cleared first: AA.StopBot) still ends it.
    if type(wr.parkHold) == "function" and AA.running ~= false then
        local okH, held = pcall(wr.parkHold)
        if okH and held then
            self._worldRoute = wr
            if self._worldRoutePending == wr then self._worldRoutePending = nil end
            return
        end
    end
    self._worldRoutePending = wr
    C_Timer.After(0.25, function()
        if wr.done then return end
        if Nav._worldRoute == wr then return end          -- an arrival put it back
        if Nav._worldRoutePending ~= wr then return end   -- a newer journey owns us
        finishWorldRoute(Nav, wr, false, "stopped")
    end)
end

-- === FACTION =============================================================
--
-- The world graph is faction-filtered ("A"/"H"/"B") -- an Alliance character
-- must not be routed onto the Orgrimmar zeppelin.
--
-- CHANGED FROM V1, DELIBERATELY. V1 (navigation.lua:1647) reads UnitRace and
-- looks the race token up in a hardcoded Horde set, which lists Pandaren and
-- Dracthyr as Horde -- both can be EITHER faction, so a Pandaren Alliance
-- character is routed through Horde-only transports. UnitFactionGroup answers
-- the question directly and is already V2's way of asking it
-- (aa/cmds/auto-repair.lua:23). V1's race table is kept UNDERNEATH it, exactly
-- as written, for the case where UnitFactionGroup is unreadable -- a wrong
-- answer there is recoverable (the server returns a route we cannot board and
-- the leg fails loudly); no answer at all is not.
local HORDE_RACES = {
    Orc = true, Troll = true, Tauren = true, Scourge = true,
    BloodElf = true, Goblin = true, Pandaren = true,
    HighmountainTauren = true, Nightborne = true, MagharOrc = true,
    ZandalariTroll = true, Vulpera = true, Dracthyr = true,
}

function Nav:_getPlayerFaction()
    local grp
    pcall(function()
        if type(UnitFactionGroup) ~= "function" then return end
        local g = UnitFactionGroup("player")
        g = (AA.Unwrap and AA.Unwrap(g)) or g
        if type(g) == "string" then grp = g end
    end)
    if grp == "Horde" then return "H" end
    if grp == "Alliance" then return "A" end

    local race
    pcall(function()
        local _, token = UnitRace("player")
        token = (AA.Unwrap and AA.Unwrap(token)) or token
        if type(token) == "string" then race = token end
    end)
    if race and HORDE_RACES[race] then return "H" end
    return "A"
end

-- Does getting to this destination need the world graph at all? V1
-- navigation.lua:1658. Advisory: WorldMoveTo makes the same decision itself, so
-- a caller does not have to ask first.
function Nav:_needsWorldRoute(_destX, _destY, _destZ, destMapId)
    destMapId = tonumber(destMapId)
    if not destMapId then return false end
    if (AA.GetMapID() or 0) == destMapId then return false end
    if worldCfg("nav.cc_enabled", "nav.use_portals", true) == false then return false end
    return true
end

-- === REQUIREMENT GATES ===================================================
--
-- V1 navigation.lua:1983. Evaluate a leg's `requires` object before SPENDING
-- the leg: { minLevel, itemId (owned), spellId (known), questId (completed),
-- faction }. Returns true, or false plus a reason naming the first miss.
--
-- Every read is pcall-guarded. V1's note is kept because it is this build's
-- rule, not a style preference: most of these are plain values, but the
-- environment throws on a Secret comparison, so treat all of them as suspect.
-- V1's AA.ScrubNumber becomes AA.UnwrapNum, which is V2's name for the same
-- laundering (aa/core/taint.lua:322-325).
function Nav:_evaluateLegRequires(requires)
    if type(requires) ~= "table" then return true end

    if requires.minLevel then
        local lvl
        pcall(function() lvl = AA.UnwrapNum(UnitLevel("player")) end)
        if not lvl or lvl < requires.minLevel then
            return false, ("level %s < required %s"):format(tostring(lvl), tostring(requires.minLevel))
        end
    end

    if requires.faction then
        local mine = self:_getPlayerFaction()
        local want = tostring(requires.faction):upper()
        if want == "HORDE" then want = "H"
        elseif want == "ALLIANCE" then want = "A"
        else want = want:sub(1, 1) end
        if mine ~= want then
            return false, ("faction %s != required %s"):format(mine, want)
        end
    end

    if requires.spellId then
        local known = false
        pcall(function()
            if type(IsSpellKnown) == "function" then
                known = AA.SafeBool(false, IsSpellKnown, requires.spellId)
            end
        end)
        if not known then
            pcall(function()
                if type(IsPlayerSpell) == "function" then
                    known = AA.SafeBool(false, IsPlayerSpell, requires.spellId)
                end
            end)
        end
        if not known then
            return false, ("spell %s not known"):format(tostring(requires.spellId))
        end
    end

    if requires.itemId then
        local count = 0
        pcall(function()
            if type(GetItemCount) == "function" then
                count = AA.UnwrapNum(GetItemCount(requires.itemId, false, false)) or 0
            end
        end)
        if not count or count < 1 then
            return false, ("item %s not owned"):format(tostring(requires.itemId))
        end
    end

    if requires.questId then
        local done = false
        pcall(function()
            if C_QuestLog and C_QuestLog.IsQuestFlaggedCompleted then
                done = AA.SafeBool(false, C_QuestLog.IsQuestFlaggedCompleted, requires.questId)
            end
        end)
        if not done then
            return false, ("quest %s not completed"):format(tostring(requires.questId))
        end
    end

    return true
end

-- Pick the cheapest advisory teleport this character can actually use, or nil.
-- V1 navigation.lua:2051.
--
-- The server has ALREADY filtered `teleports` to entries that either land on the
-- destination map or are dynamic (home/garrison/nearest-FM) -- see main.cpp
-- :3092-3094 -- so every entry is a priori worth considering and only `requires`
-- decides whether THIS character can use it.
--
-- OPT-IN, and that is V1's design not an oversight: a shortcut has a real side
-- effect the walked route never has (it burns a hearthstone or toy cooldown, or
-- a mage's limited portal). V1's comment says "default OFF"; V1's CODE tests
-- `== false`, which only disables on an explicit false. V2's Config:Get returns
-- nil for an unset key, so testing `== false` here would make it default ON and
-- silently spend a hearth the first time a route happened to qualify. The
-- documented INTENT wins: default false.
function Nav:_pickUsableTeleport(teleports)
    if type(teleports) ~= "table" or #teleports == 0 then return nil end
    -- Spent one already this trip -- see the storm guards on _rerouteFromHere.
    if GetTime() < (self._suppressTeleportUntil or 0) then
        AA.Log:Debug(LOG,
            "world route: skipping teleport shortcuts because one was just used and we had to re-plan")
        return nil
    end
    if worldCfg("nav.cc_hearthstone", "nav.use_mage_portals", false) == false then
        AA.Log:Debug(LOG,
            "world route: %d teleport shortcut(s) offered but teleports are off "
            .. "(nav.cc_hearthstone / nav.use_mage_portals), walking the legs instead",
            #teleports)
        return nil
    end
    local best
    for i = 1, #teleports do
        local tp = teleports[i]
        local ok = self:_evaluateLegRequires(tp.requires)
        if ok and (not best or (tonumber(tp.cost) or math.huge) < (tonumber(best.cost) or math.huge)) then
            best = tp
        end
    end
    return best
end

-- === THE ENTRY POINT =====================================================
--
-- Nav:WorldMoveTo(destX, destY, destZ, destMapId, callback)
--
--   destX/Y/Z   WORLD coordinates (yards) on the destination map.
--   destMapId   the NAV / INSTANCE map id -- 0 Eastern Kingdoms, 1 Kalimdor,
--               530 Outland, 571 Northrend ... This is what AA.GetMapID()
--               returns and what the world graph is keyed on. It is NOT a UI
--               map id.
--   callback    callback(success, why). Fired exactly once. `why` is a short
--               reason string on failure and nil on success.
--   opts        optional. opts.rideOnly (CLASSIC, same map): the caller walks
--               itself -- take the graph's plan only when it crosses by a ride
--               or a trigger, and otherwise (short trip, plan without one, no
--               answer) callback(false, "no_ride ...") instead of a MoveTo.
--               The quest engine's long same-map gotos use it.
--
--   returns     true when a journey was started (or handed to MoveTo because
--               the destination is already on this map);
--               false, why when it was refused synchronously -- in which case
--               the callback has ALREADY been fired with false.
--
-- === A KNOWN CALLER BUG THIS CANNOT FIX ==================================
--
-- aa/scripts/gatherer/script.lua:4753 passes `step.uiMap` as destMapId. A UI map
-- id (84 = Stormwind City) is not a nav map id, so the server is asked to route
-- to a map the world graph has no nodes on and answers no_route. That FAILS
-- LOUDLY -- the character is never sent anywhere wrong -- but treasure routes
-- across a continent boundary will not work until that call site converts the UI
-- map to a nav map. Recorded here rather than silently compensated for, because
-- guessing a UI->instance translation is how this project has shipped wrong ids
-- before.
function Nav:WorldMoveTo(destX, destY, destZ, destMapId, callback, opts)
    local rideOnly = type(opts) == "table" and opts.rideOnly == true
    local function refuse(why)
        AA.Log:Error(LOG, "WorldMoveTo refused: %s (to %s,%s,%s map=%s)",
            tostring(why), tostring(destX), tostring(destY), tostring(destZ),
            tostring(destMapId))
        if callback then pcall(callback, false, why) end
        return false, why
    end

    if not validXYZ(destX, destY, destZ) then return refuse("malformed destination") end
    destMapId = tonumber(destMapId)
    if not destMapId then return refuse("no destination map id") end

    -- A fresh caller request starts the re-plan budget over; a continuation
    -- issued by _rerouteFromHere does not (that is what it is counting).
    if self._worldReplanChain then
        self._worldReplanChain = false
    else
        self._worldReplans = 0
    end

    -- Supersede anything already in flight. Its caller gets an answer; it does
    -- not get to keep driving the character while this journey runs.
    if self._worldRoute then
        finishWorldRoute(self, self._worldRoute, false, "superseded by a new world route")
    end
    if self._worldRoutePending then
        finishWorldRoute(self, self._worldRoutePending, false, "superseded by a new world route")
    end
    if type(self._sameMapAsk) == "table" then
        self._sameMapAsk.why = "superseded by a new world route"
        self._sameMapAsk = nil
    end
    self:_cancelWorldTimers()

    local currentMap = AA.GetMapID() or 0

    -- ALREADY THERE. Not a world route at all -- hand it to the ordinary router,
    -- which is what the destination being on this map means. V1 keeps this test
    -- in a separate _needsWorldRoute that its callers are expected to ask first;
    -- V2's one caller does not, so it lives here where it cannot be skipped.
    if currentMap == destMapId then
        -- CLASSIC: a long same-map trip asks the graph first -- Stormwind ->
        -- Ironforge is one map and the Deeprun Tram; an island is one map and
        -- a boat. Only a plan with such a crossing is taken; anything else,
        -- or no answer, is the ordinary MoveTo below.
        if self:_sameMapCrossing(destX, destY, destZ, destMapId, callback, rideOnly) then return true end
        if rideOnly then
            -- Not asked (retail, short, no client): the caller walks.
            if callback then pcall(callback, false, "no_ride (not asked)") end
            return false, "no_ride (not asked)"
        end
        AA.Log:Debug(LOG, "WorldMoveTo: destination is on this map (%d), ordinary MoveTo",
            destMapId)
        self:MoveTo(destX, destY, destZ, function(ok)
            if callback then pcall(callback, ok and true or false,
                (not ok) and "could not reach destination on this map" or nil) end
        end)
        return true
    end

    if worldCfg("nav.cc_enabled", "nav.use_portals", true) == false then
        return refuse("cross-continent travel is switched off (nav.cc_enabled / nav.use_portals)")
    end

    if not (AA.Nav and AA.Nav.RequestWorldRoute) then
        return refuse("AANav client unavailable -- cannot ask for a world route")
    end

    local px, py, pz = playerPos()
    if not validXYZ(px, py, pz) then return refuse("player position unreadable") end

    local faction = self:_getPlayerFaction()
    AA.Log:Debug(LOG, "world route: map %d (%.0f,%.0f) -> map %d (%.0f,%.0f) faction=%s",
        currentMap, px, py, destMapId, destX, destY, faction)

    -- World coordinates go on the wire: the server's findNearest keys on wx/wy
    -- (V1 aanav_client.lua:578).
    AA.Nav:RequestWorldRoute(currentMap, px, py, destMapId, destX, destY, faction,
        function(data, err)
            if type(data) ~= "table" then
                -- The server LACKING the feature (no_graph / 503) is already
                -- an Error from the AANav client, and the caller says what it
                -- does about it: a third line saying the same is noise.
                local say = AA.Log.Error
                if tostring(err or ""):find("no_graph", 1, true) then say = AA.Log.Debug end
                -- licence_unverified: AANav's own Warn names it (Nav:_licenceDown).
                if tostring(err or ""):find("licence_unverified", 1, true) then say = AA.Log.Debug end
                say(AA.Log, LOG, "no world route to map %d (%s)", destMapId, tostring(err))
                if callback then pcall(callback, false, err or "no_route") end
                return
            end
            -- FLIGHT MASTERS OFF (#94-3): the server plans with no flight flag,
            -- so a plan can hold a flight leg the owner switched off. Refuse it
            -- HERE, before leg 1 is walked -- not at the flight master, which is
            -- where _executeFlightMasterLeg used to discover it. Classic only:
            -- retail keeps its old behaviour (refused at the leg).
            if Nav:_isClassicFlavour() and Nav._planFliesWhileOff(data) then
                local why = "flight_masters_off: the planned route needs a flight master leg"
                AA.Log:Info(LOG,
                    "world route to map %d needs a flight, and Flight Masters is switched off in Settings -- not starting it",
                    destMapId)
                if callback then pcall(callback, false, why) end
                return
            end
            Nav:_beginWorldRoute(data, destX, destY, destZ, destMapId, callback)
        end)

    return true
end

-- Does a plan contain a crossing a plain MoveTo cannot make: a classic ride
-- AA.Transport knows (tram, boat, zeppelin, airship), a teleport trigger, or
-- a flight? Owner, 2026-10-23: Ironforge -> Stormwind from the flight master
-- planned the flight, this answered false, and the bot WALKED the continent
-- (~620s) instead of flying (~214s). The graph chose the flight because it is
-- cheaper than the walk; refusing it can only ever pick the worse of the two.
--
-- A flight leg counts ONLY while Flight Masters (nav.cc_flightmasters) is on
-- (#94-3): with it off, a plan whose one crossing is a flight is no reason to
-- leave the walk.
local function isFlightLeg(L)
    return type(L) == "table" and (L.type == "flight_master" or L.type == "taxi")
end

local function flightMastersOn()
    return worldCfg("nav.cc_flightmasters", "nav.use_flightmaster", true) ~= false
end

function Nav._planCrossesClassic(data)
    local legs = type(data) == "table" and data.legs
    if type(legs) ~= "table" then return false end
    local fly = flightMastersOn()
    for i = 1, #legs do
        local L = legs[i]
        if Nav._classicTransportLeg(L) or Nav._areaTriggerLeg(L) then return true end
        if fly and isFlightLeg(L) then return true end
    end
    return false
end

-- Does a plan hold a flight leg while Flight Masters is switched off? Such a
-- plan is never started: the same-map ask walks instead, the cross-map ask
-- refuses (classic). Without the setting off this is always false.
function Nav._planFliesWhileOff(data)
    if flightMastersOn() then return false end
    local legs = type(data) == "table" and data.legs
    if type(legs) ~= "table" then return false end
    for i = 1, #legs do
        if isFlightLeg(legs[i]) then return true end
    end
    return false
end

-- An affirmative classic answer, or false (a nil is not classic).
function Nav:_isClassicFlavour()
    local F = AA.Flavour
    local classic = false
    pcall(function() classic = (F and F.IsClassic and F:IsClassic() == true) and true or false end)
    return classic
end

-- CLASSIC ONLY. A same-map trip of SAME_MAP_ASK_YD or more: ask the world
-- graph, and take its plan only when it crosses by a ride or a trigger.
-- false = not asked (the caller does its ordinary MoveTo). true = asked: the
-- answer decides, and `callback` fires exactly once either way. A newer
-- WorldMoveTo or a Stop while the question is out cancels it.
-- Would a same-map trip to (destX, destY) be ASKED of the graph? Classic,
-- travel switched on, the AANav client present, our position readable and
-- SAME_MAP_ASK_YD or more away. Answers px, py, dist -- or nil (not asked:
-- the ordinary walk). Shared by _sameMapCrossing and the quest engine.
function Nav:SameMapAskable(destX, destY)
    local F = AA.Flavour
    local classic = false
    pcall(function() classic = (F and F.IsClassic and F:IsClassic() == true) and true or false end)
    if not classic then return nil end
    if worldCfg("nav.cc_enabled", "nav.use_portals", true) == false then return nil end
    if not (AA.Nav and AA.Nav.RequestWorldRoute) then return nil end
    destX, destY = tonumber(destX), tonumber(destY)
    if not (destX and destY) then return nil end
    local px, py, pz = playerPos()
    if not validXYZ(px, py, pz) then return nil end
    local dx, dy = destX - px, destY - py
    local d2 = dx * dx + dy * dy
    if d2 < WORLD.SAME_MAP_ASK_YD * WORLD.SAME_MAP_ASK_YD then return nil end
    return px, py, math.sqrt(d2)
end

function Nav:_sameMapCrossing(destX, destY, destZ, destMapId, callback, rideOnly)
    local px, py, dist = self:SameMapAskable(destX, destY)
    if not px then return false end
    local token = {}
    self._sameMapAsk = token
    AA.Log:Debug(LOG, "world route: map %d, %.0f yd, asking whether a ride beats the walk",
        destMapId, dist)
    local function walk(err)
        if rideOnly then
            -- The caller walks itself: say so, never a MoveTo of ours.
            if callback then pcall(callback, false, "no_ride (" .. tostring(err or "no ride in the plan") .. ")") end
            return
        end
        Nav:MoveTo(destX, destY, destZ, function(ok)
            if callback then pcall(callback, ok and true or false,
                (not ok) and "could not reach destination on this map" or nil) end
        end)
    end
    local okR = pcall(function()
        AA.Nav:RequestWorldRoute(destMapId, px, py, destMapId, destX, destY, self:_getPlayerFaction(),
            function(data, err)
                -- A Stop (and so AA.StopBot, via the halt) sets token.why. AA.running
                -- is NOT asked: it is the bot's master switch, off while the owner
                -- drives Travel by hand, and reading it here threw the plan away.
                if token.why then
                    if callback then pcall(callback, false, token.why) end
                    return
                end
                if Nav._sameMapAsk == token then Nav._sameMapAsk = nil end
                if Nav._planFliesWhileOff(data) then
                    -- Flight Masters off (#94-3): the plan wants a flight; the
                    -- walk is what the owner asked for.
                    AA.Log:Info(LOG,
                        "world route: the plan on map %d flies, and Flight Masters is switched off -- walking instead",
                        destMapId)
                    return walk("the plan needs a flight and Flight Masters is off")
                end
                if Nav._planCrossesClassic(data) then
                    AA.Log:Debug(LOG, "world route: a ride is shorter on map %d, taking it", destMapId)
                    return Nav:_beginWorldRoute(data, destX, destY, destZ, destMapId, callback)
                end
                walk(type(data) ~= "table" and (err or "no answer") or nil)
            end)
    end)
    if not okR then
        if self._sameMapAsk == token then self._sameMapAsk = nil end
        return false
    end
    return true
end

-- Turn the server's answer into a journey and start it.
function Nav:_beginWorldRoute(data, destX, destY, destZ, destMapId, callback)
    local wr = {
        legs = (type(data.legs) == "table") and data.legs or {},
        legIndex = 1,
        finalDest = { x = destX, y = destY, z = destZ },
        finalMap = destMapId,
        finalCallback = callback,
        done = false,
    }

    -- The teleport shortcut is tried FIRST and, when taken, REPLACES the whole
    -- leg sequence -- a hearth to Stormwind is not a step on the way to the
    -- boat, it is instead of the boat.
    local shortcut = self:_pickUsableTeleport(data.teleports)
    if shortcut then
        AA.Log:Info(LOG,
            "world route: taking teleport shortcut '%s' (cost %s) instead of %d leg(s)",
            tostring(shortcut.label or shortcut.kind or "?"),
            tostring(shortcut.cost or "?"), #wr.legs)
        wr.legs = {}
        self._worldRoute = wr
        self._worldRouteWaiting = false
        self._worldRouteWaitMap = nil
        self:_executeTeleportLeg(shortcut, wr)
        return
    end

    if #wr.legs == 0 then
        finishWorldRoute(self, wr, false,
            ("the server planned no legs to map %s"):format(tostring(destMapId)))
        return
    end

    AA.Log:Info(LOG, "world route: %d legs, cost=%s", #wr.legs, tostring(data.total_cost or "?"))
    for i = 1, #wr.legs do
        local leg = wr.legs[i]
        AA.Log:Debug(LOG, "  leg %d: %s  map %s -> %s  to=(%s,%s,%s) %s",
            i, tostring(leg.type), tostring(leg.from_map), tostring(leg.to_map),
            tostring(leg.to_wx), tostring(leg.to_wy), tostring(leg.to_wz),
            tostring(leg.to_label or ""))
    end

    self._worldRoute = wr
    self._worldRouteWaiting = false
    self._worldRouteWaitMap = nil
    self:_executeNextWorldLeg()
end

-- === THE DISPATCHER ======================================================
--
-- V1 navigation.lua:1752. Deliberately kept to a dispatch and nothing else --
-- each leg type is its own function below, because V1's single 160-line
-- if/elseif chain is what made its portal branch accumulate seven paragraphs of
-- "actually, the previous leg walked us here" comment before the code.
function Nav:_executeNextWorldLeg()
    local wr = self._worldRoute
    if type(wr) ~= "table" or wr.done then return end

    local leg = wr.legs[wr.legIndex]
    if not leg then
        -- Every leg done. We are on the destination map; walk/fly the last bit.
        -- _worldRoute stays installed through this final leg so a halt during it
        -- is still caught by the Stop watchdog.
        AA.Log:Debug(LOG, "world route: all legs complete, final approach")
        self:MoveTo(wr.finalDest.x, wr.finalDest.y, wr.finalDest.z, function(ok)
            finishWorldRoute(self, wr, ok and true or false,
                (not ok) and "final approach failed" or nil)
        end)
        return
    end

    local t = tostring(leg.type or "?")

    -- ON A TRAM CAR AND THIS LEG IS NOT THE RIDE (a reload mid-ride, live
    -- 2026-10-22): the navmesh cannot plan from a car ("same route asked 4
    -- times from the same spot"), so first an AA.Transport leg that only gets
    -- off -- at the end the train next stands at -- then this leg from the
    -- platform. Classic and a known tram route only (AboardTram finds none
    -- elsewhere).
    if t ~= "tram" and not leg.alight then
        local T = AA.Transport
        local rid
        pcall(function() if T and T.AboardTram and T.BeginAlight then rid = T:AboardTram() end end)
        if rid ~= nil then
            local off = { type = "tram", alight = true, from_map = 369, to_map = 369,
                          to_label = "off the Deeprun Tram", transport = { route = rid, alight = true } }
            if Nav._classicTransportLeg(off) then
                AA.Log:Debug(LOG, "world route: on a tram car, getting off before leg %d", wr.legIndex)
                table.insert(wr.legs, wr.legIndex, off)
                leg, t = off, "tram"
            end
        end
    end

    -- THE WALK TO A CLASSIC DOCK IS AA.TRANSPORT'S (final review C1). The
    -- graph's dock node is the TaxiPathNode stop = the transport's ORIGIN when
    -- docked: 18 yd above a zeppelin's deck, on the water beside a boat's pier.
    -- A MoveTo there never arrives and the journey aborted before the ride.
    -- AA.Transport's approach walks (groundOnly) to the measured or derived
    -- WAIT spot from anywhere on that instance map, and fails cleanly if we are
    -- not on it -- so a walk leg straight before a ride it will take is skipped.
    -- Also covers a walk BETWEEN two rides (Auberdine dock -> dock).
    -- The same for a classic teleport trigger (the Deeprun Tram's): the trigger
    -- leg walks into it itself, and a MoveTo that ends inside it ends on
    -- another map.
    local nextLeg = wr.legs[wr.legIndex + 1]
    if t == "walk" and (Nav._classicTransportLeg(nextLeg) or Nav._areaTriggerLeg(nextLeg)) then
        AA.Log:Debug(LOG, "world route: leg %d/%d skipped: the walk to %s is the %s's own approach",
            wr.legIndex, #wr.legs, tostring(leg.to_label or "?"),
            tostring(nextLeg.type))
        wr.legIndex = wr.legIndex + 1
        return self:_executeNextWorldLeg()
    end

    AA.Log:Info(LOG, "world route: leg %d/%d, %s to %s",
        wr.legIndex, #wr.legs, t, tostring(leg.to_label or "?"))

    if t == "walk" or t == "flight" then
        self:_worldLegWalk(leg, wr)
    elseif t == "portal" then
        self:_worldLegPortal(leg, wr)
    elseif (t == "boat" or t == "zeppelin" or t == "airship" or t == "tram")
           and Nav._classicTransportLeg(leg) then
        -- "airship" / "tram" exist only in the classic graph with a route
        -- AA.Transport knows; retail's two zygor "tram" edges carry no
        -- `transport` and still end as an unknown leg type below.
        self:_worldLegTransport(leg, wr)
    elseif t == "areatrigger" and Nav._areaTriggerLeg(leg) then
        self:_worldLegAreaTrigger(leg, wr)
    elseif t == "boat" or t == "zeppelin" or t == "transit" then
        self:_worldLegTransit(leg, wr)
    elseif t == "flight_master" or t == "taxi" then
        self:_executeFlightMasterLeg(leg, wr)
    elseif t == "teleport" then
        self:_executeTeleportLeg(leg, wr)
    else
        -- DELIBERATE DIVERGENCE FROM V1. V1 (navigation.lua:1909-1914) warns and
        -- SKIPS an unknown leg type, advancing to the next one. That is unsafe
        -- for the reason the section header gives: the legs after the skipped
        -- one are coordinates on the far side of whatever it was, so skipping a
        -- map-crossing leg hands MoveTo a destination on a map we are not on.
        -- An unknown leg type means the server grew a capability this client
        -- does not have, and the honest answer to that is to stop.
        finishWorldRoute(self, wr, false, ("unknown leg type '%s'"):format(t))
    end
end

-- === LEG: walk / flight ==================================================
-- V1 navigation.lua:1768.
-- NEVER A WALK THROUGH THE TRAM'S TUNNEL (live run 5, 2026-10-22): the 369
-- navmesh lets you walk the tracks, and a stale leg "walk to the Stormwind
-- exit" from the Ironforge platform walked 300+ yd down the tunnel until the
-- trigger leg gave up. On the tram's map a walk whose target is in the tunnel,
-- or that runs from one end to the other (AA.Transport.TunnelWalk), is
-- refused and the journey re-planned from here (it takes the tram).
function Nav:_tunnelWalk(wr, tx, ty, what)
    local T = AA.Transport
    if not (T and T.TunnelWalk) then return false end
    local hit, name
    pcall(function()
        local _, py = playerPos()
        hit, name = T.TunnelWalk(AA.GetMapID(), py, ty)
    end)
    if not hit then return false end
    self:_rerouteFromHere(wr, 1.0, ("refused %s to (%.0f, %.0f) -- it runs through the %s's tunnel"):format(
        tostring(what), tonumber(tx) or 0, tonumber(ty) or 0, tostring(name)))
    return true
end

function Nav:_worldLegWalk(leg, wr)
    local wx = tonumber(leg.to_wx) or 0
    local wy = tonumber(leg.to_wy) or 0
    local wz = tonumber(leg.to_wz) or 0
    -- A last leg with no server-side coordinates means "the rest is just the
    -- destination" -- V1's note at navigation.lua:1772.
    if wx == 0 and wy == 0 and wz == 0 then
        wx, wy, wz = wr.finalDest.x, wr.finalDest.y, wr.finalDest.z
    end
    if self:_tunnelWalk(wr, wx, wy, "a walk") then return end

    self:MoveTo(wx, wy, wz, function(success)
        if wr.done then return end
        -- A "FAILED" WALK THAT ENDED AT THE SPOT is an arrival, as the transport
        -- walk already rules (TRANSPORT_LOOP_YD). Into a flight master's leg the
        -- band is wider: that leg finds the NPC itself and walks the last yards
        -- (live 2026-11-20: 5.4 yd from Dungar Longdrink, "nav loop", journey
        -- aborted and the bot walked 1,750 yd to Westfall).
        if not success then
            local nxt = wr.legs and wr.legs[wr.legIndex + 1]
            local nt = type(nxt) == "table" and tostring(nxt.type) or ""
            local band = (nt == "flight_master" or nt == "taxi") and WORLD.FM_HANDOFF_YD or WORLD.TRANSPORT_LOOP_YD
            local px, py, pz = playerPos()
            if type(px) == "number" and type(py) == "number" then
                local d = math.sqrt((px - wx) ^ 2 + (py - wy) ^ 2)
                if d <= band and math.abs((tonumber(pz) or wz) - wz) < 3 then
                    AA.Log:Debug(LOG, "world route: leg %d walk ended %.1f yd from its spot, arrived", wr.legIndex, d)
                    success = true
                end
            end
        end
        if not success then
            finishWorldRoute(self, wr, false,
                ("leg %d (%s) could not be walked to (%.0f,%.0f,%.0f)")
                    :format(wr.legIndex, tostring(leg.type), wx, wy, wz))
            return
        end
        wr.legIndex = wr.legIndex + 1
        -- V1 navigation.lua:1778, verbatim reasoning: MoveTo's arrival path
        -- calls Stop(), which clears self._worldRoute -- restore it from this
        -- closure or the next leg silently never executes (portal never
        -- clicked). See Nav:_parkWorldRoute.
        self._worldRoute = wr
        self:_executeNextWorldLeg()
    end)
end

-- === LEG: portal =========================================================
--
-- V1 navigation.lua:1790. The previous walk leg has already brought us to the
-- portal room; this leg finds the portal OBJECT and clicks it.
--
-- The name to look for is `to_interact`, and V1's note on why that field is
-- named for the DESTINATION rather than the source is worth keeping: the server
-- always populates to_label/to_interact from the edge's arrival node
-- (world_graph.cpp's leg builder), which happens to be right for a portal
-- because WoW itself names a portal for where it goes -- "Portal to Orgrimmar"
-- stands in Stormwind.
function Nav:_worldLegPortal(leg, wr)
    if worldCfg("nav.cc_portals", nil, true) == false then
        finishWorldRoute(self, wr, false, "portal legs are switched off (nav.cc_portals)")
        return
    end

    local interactName = leg.to_interact
    if type(interactName) ~= "string" or interactName == "" then
        finishWorldRoute(self, wr, false, "portal leg carries no interact target")
        return
    end

    AA.Log:Debug(LOG, "world route: looking for portal '%s'", interactName)
    self._worldRouteWaiting = true
    self._worldRouteWaitMap = tonumber(leg.to_map)

    self:_findAndUsePortal(interactName, tonumber(leg.to_map), function(success, actualMap)
        if wr.done then return end
        self._worldRouteWaiting = false
        self._worldRouteWaitMap = nil

        if not success then
            finishWorldRoute(self, wr, false,
                ("could not use portal '%s'"):format(interactName))
            return
        end

        local expect = tonumber(leg.to_map)
        if actualMap and expect and actualMap ~= expect then
            self:_rerouteFromHere(wr, 2.0,
                ("portal landed on map %d, the graph said %d"):format(actualMap, expect))
            return
        end

        wr.legIndex = wr.legIndex + 1
        -- Let the loading screen finish before the next leg reads a position.
        C_Timer.After(2.0, function()
            if wr.done then return end
            Nav._worldRoute = wr   -- survive any Stop() during transit
            Nav:_executeNextWorldLeg()
        end)
    end)
end

-- Find a portal by name, walk to it, click it, and wait for the transit.
-- V1 navigation.lua:2722.
--
-- The scan uses AA.ObjectManager:FindFar, which is V2's raw-sweep name search
-- (object_manager.lua:363) -- the same primitive V1 built by hand out of
-- ObjectManager(8) + ObjectName + ObjectPosition, except it is not capped by
-- the engine's 100 yd bucket filter. That cap matters here: a portal room is often
-- further than the bucket reaches, and V1's own comment on the bucket
-- (object_manager.lua:306-328) is that gameobjects stay tracked far past it.
function Nav:_findAndUsePortal(portalName, expectedMap, callback)
    local OM = AA.ObjectManager
    if not (OM and OM.FindFar) then
        AA.Log:Error(LOG, "no object manager, cannot look for portal '%s'", tostring(portalName))
        if callback then callback(false) end
        return
    end

    -- === THE LABEL IS THE SERVER'S GUESS, THE DESTINATION IS THE FACT =====
    --
    -- portalName comes from the world graph's to_interact, which is zygor-
    -- derived, and WoW does not promise every portal is called "Portal to X".
    -- MEASURED 2026-09-07 in Silvermoon: the graph says "Portal to Harandar",
    -- the object in the world is called "Rootway to Harandar", and since
    -- OM:FindFar is a SUBSTRING match the full label can never hit it. The
    -- route walked to the portal correctly and then failed with "could not use
    -- portal", which the world-quest engine reports as "needs cross-instance
    -- travel" -- a naming mismatch wearing a navigation error's clothes.
    --
    -- So: exact label first (it is right wherever the data is right), then the
    -- DESTINATION TAIL -- everything after the last " to ". "Portal to
    -- Harandar" -> "Harandar", which substring-matches "Rootway to Harandar"
    -- and every other wording Blizzard may use for the same crossing.
    --
    -- NOT a general loosening. Falling back to the leading noun instead would
    -- be actively dangerous: measured at the same spot, searching "Portal"
    -- returns "Rootlands Portal Tree" 7.7yd away -- a DIFFERENT object that
    -- would be clicked with confidence. The destination name is the part that
    -- identifies the crossing; the noun in front of it is decoration.
    --
    -- THE FALLBACK SEARCHES SHORT, and that -- not the needle's length -- is
    -- what makes it safe. The preceding walk leg has already put us ON the
    -- portal (measured: 3.1yd), so the real object is metres away, while a
    -- coincidental name match is not. A tail as short as "Val" would be
    -- reckless across the 300yd the exact-name search uses and is entirely
    -- safe across PORTAL_FALLBACK_RANGE -- and "Portal to Val" is a real
    -- Midnight crossing, so a length guard that excluded it would leave the
    -- Voidstorm route broken to protect against a risk the radius removes.
    local fallbackName
    do
        local tail = tostring(portalName):match("^.*%s[Tt][Oo]%s+(.+)$")
        if tail and #tail >= 3 and tail:lower() ~= tostring(portalName):lower() then
            fallbackName = tail
        end
    end

    local attempts = 0
    local transited = makeTransitDetector()
    local timer
    timer = self:_worldTicker(WORLD.PORTAL_TICK, function()
        attempts = attempts + 1

        -- Some portals fire on PROXIMITY -- we may already be through before we
        -- ever click anything. Check first, every tick. V1 navigation.lua:2754.
        local done, curMap = transited()
        if done then
            pcall(function() timer:Cancel() end)
            AA.Log:Debug(LOG, "portal transit complete (map %s)", tostring(curMap))
            if callback then callback(true, curMap) end
            return
        end

        local hit
        pcall(function() hit = OM:FindFar(portalName, 300) end)
        if not hit and fallbackName then
            pcall(function() hit = OM:FindFar(fallbackName, WORLD.PORTAL_FALLBACK_RANGE) end)
            if hit then
                -- Logged at Info, once per find, because a route that only
                -- works through the fallback means the world graph's label is
                -- WRONG for this crossing and someone should fix it there. A
                -- silent recovery would hide that permanently.
                AA.Log:Debug(LOG,
                    "portal '%s' not found; matched '%s' by destination '%s'",
                    tostring(portalName), tostring(hit.name), fallbackName)
            end
        end

        if hit then
            local dist = tonumber(hit.distance) or math.huge
            if dist < WORLD.PORTAL_RANGE then
                pcall(function() timer:Cancel() end)
                AA.Log:Debug(LOG, "interacting with portal '%s' (%.1f yd)",
                    tostring(hit.name or portalName), dist)
                haltForAction()
                self:_ensureDismounted(function()
                    interactWith(hit)
                    Nav:_awaitPortalTransit(transited, expectedMap, callback)
                end)
                return
            end
            approachPoint(hit.x, hit.y, hit.z)
        elseif attempts >= WORLD.PORTAL_TRIES then
            pcall(function() timer:Cancel() end)
            AA.Log:Error(LOG, "could not find portal '%s' after %d attempts (%.1fs)",
                tostring(portalName), WORLD.PORTAL_TRIES,
                WORLD.PORTAL_TRIES * WORLD.PORTAL_TICK)
            if callback then callback(false) end
        end
    end)
end

-- Wait for the click to actually move us. V1 navigation.lua:2795.
function Nav:_awaitPortalTransit(transited, expectedMap, callback)
    local waits = 0
    local timer
    timer = self:_worldTicker(0.5, function()
        waits = waits + 1
        local done, curMap = transited()
        if done then
            pcall(function() timer:Cancel() end)
            if expectedMap and curMap ~= expectedMap then
                AA.Log:Warn(LOG,
                    "portal transit complete but landed on map %s (graph expected %s). "
                    .. "The arrival data needs fixing", tostring(curMap), tostring(expectedMap))
            else
                AA.Log:Debug(LOG, "portal transit complete, now on map %s", tostring(curMap))
            end
            if callback then callback(true, curMap) end
        elseif waits >= WORLD.PORTAL_TRANSIT_TRIES then
            pcall(function() timer:Cancel() end)
            AA.Log:Error(LOG, "portal transit timeout: no map change and no position jump")
            if callback then callback(false) end
        end
    end)
end

-- === LEG: boat / zeppelin / transit ======================================
--
-- V1 navigation.lua:1857. There is nothing to click: the previous walk leg put
-- us on the dock or the zeppelin tower, and a WoW transport picks up whoever is
-- standing on it. So this leg is a WATCH, not an action -- poll until the map
-- becomes the one the graph promised.
function Nav:_worldLegTransit(leg, wr)
    if worldCfg("nav.cc_boats", nil, true) == false then
        finishWorldRoute(self, wr, false,
            ("%s legs are switched off (nav.cc_boats)"):format(tostring(leg.type)))
        return
    end

    local toMap = tonumber(leg.to_map)
    if not toMap then
        finishWorldRoute(self, wr, false,
            ("%s leg carries no destination map"):format(tostring(leg.type)))
        return
    end

    AA.Log:Debug(LOG,
        "world route: waiting for the %s to map %d (%s). Transports carry on proximity, "
        .. "so this only watches for the map to change",
        tostring(leg.type), toMap, tostring(leg.to_label or "?"))

    self._worldRouteWaiting = true
    self._worldRouteWaitMap = toMap

    local waited = 0
    local timer
    timer = self:_worldTicker(1.0, function()
        if wr.done then pcall(function() timer:Cancel() end) return end
        waited = waited + 1

        local cur = AA.GetMapID() or 0
        if cur == toMap then
            pcall(function() timer:Cancel() end)
            self._worldRouteWaiting = false
            self._worldRouteWaitMap = nil
            AA.Log:Debug(LOG, "transport arrived, now on map %d", cur)
            C_Timer.After(3.0, function()
                if wr.done then return end
                wr.legIndex = wr.legIndex + 1
                Nav._worldRoute = wr   -- survive any Stop() during transit
                Nav:_executeNextWorldLeg()
            end)
        elseif waited >= WORLD.TRANSIT_MAX_SECS then
            pcall(function() timer:Cancel() end)
            finishWorldRoute(self, wr, false,
                ("the %s never arrived after %ds -- are we standing on the dock?")
                    :format(tostring(leg.type), WORLD.TRANSIT_MAX_SECS))
        elseif waited % 30 == 0 then
            AA.Log:Debug(LOG, "still waiting for the %s... (%ds)", tostring(leg.type), waited)
        end
    end)
end

-- === LEG: classic boat / zeppelin (AA.Transport) =========================
--
-- On a classic flavour the map-change watch above is wrong three ways
-- (facts D, CBAPI-41): the deck has to be WALKED ONTO once it has docked, the
-- instance map flips to the destination ~2 min before it docks (the next walk
-- leg would start mid-air), and same-map routes (Auberdine, Feathermoon,
-- Ratchet <-> Booty Bay) never change the map at all. AA.Transport already
-- knows how to wait for the full stop, board, ride and step off; this leg
-- just drives its Tick and hands the feet to MoveTo when it says walk.
--
-- Taken only when ALL of: the flavour says classic (nil is not classic), the
-- leg carries the server's `transport = {route, from, to}`, and AA.Transport
-- knows that route. Anything else keeps the map-change watch.
function Nav._classicTransportLeg(leg)
    if type(leg) ~= "table" or type(leg.transport) ~= "table" then return false end
    local F = AA.Flavour
    local classic = false
    pcall(function() classic = (F and F.IsClassic and F:IsClassic() == true) and true or false end)
    if not classic then return false end
    local T = AA.Transport
    if not (T and T.RouteById and T.BeginRoute and T.Tick) then return false end
    local known = false
    pcall(function() known = T.RouteById(tonumber(leg.transport.route) or leg.transport.route) ~= nil end)
    return known
end

function Nav:_worldLegTransport(leg, wr)
    if worldCfg("nav.cc_boats", nil, true) == false then
        finishWorldRoute(self, wr, false,
            ("%s legs are switched off (nav.cc_boats)"):format(tostring(leg.type)))
        return
    end

    local T = AA.Transport
    local tr = leg.transport
    local routeId = tonumber(tr.route) or tr.route
    local okB, began, why = pcall(function()
        if tr.alight and T.BeginAlight then return T:BeginAlight(routeId) end
        return T:BeginRoute(routeId, tonumber(tr.from), tonumber(tr.to))
    end)
    if not okB or began ~= true then
        finishWorldRoute(self, wr, false, ("%s leg (route %s): %s"):format(tostring(leg.type),
            tostring(routeId), tostring(okB and why or began)))
        return
    end
    local episode = T._e

    -- The episode is AA.Transport's; a journey that ends any other way (halt,
    -- supersede, re-plan) must not leave it running for the next caller. Only
    -- OUR episode is ended -- another caller may have started its own since.
    wr.onEnd = function()
        wr.transportEpisode, wr.parkHold = nil, nil
        if T._e ~= nil and T._e == episode then
            pcall(function() T._stop() end)
            pcall(function() T:End() end)
        end
    end
    -- Whose episode it is: the quest engine holds (and does not tick) an
    -- episode a live journey drives.
    wr.transportEpisode = episode

    self._worldRouteWaiting = true
    self._worldRouteWaitMap = tonumber(leg.to_map)

    local gen = 0
    local timer, timerIv
    local walkGoal          -- {x,y,z,at}: our MoveTo still in flight, or nil
    local walkFails = 0
    local lastArrived       -- {x,y,z,at}: the goal Nav last called arrived
    local reArrive = 0      -- arrive -> walk to the same goal again, in a row
    local legOver = false   -- done/fail reached: late callbacks are ignored
    local activeSecs, lastTickAt = 0, GetTime()   -- backstop clock, paused time excluded

    local function near(g, x, y, z)
        local dx, dy, dz = g.x - x, g.y - y, g.z - z
        return (dx * dx + dy * dy + dz * dz) < WORLD.TRANSPORT_REWALK_YD ^ 2
    end

    -- Nav:Stop (which a MoveTo ARRIVAL runs on itself) parks the journey and
    -- cancels every world ticker, this one included. So every place that may
    -- have run Stop re-installs the journey and restarts the ticker -- the same
    -- re-install every other leg continuation does (see _parkWorldRoute). `gen`
    -- makes a superseded ticker drop itself, so a restart can never double up.
    -- `iv`: 0.25 s while walking/boarding/stepping off, 0.5 s while it only
    -- waits for the dock or rides (nothing to steer, and a ride is minutes).
    local tick, start
    function start(iv)
        if wr.done or legOver then return end
        iv = iv or timerIv or WORLD.TRANSPORT_TICK
        gen = gen + 1
        local mine = gen
        if timer then local old = timer pcall(function() old:Cancel() end) end
        -- A Stop on the way here (an arrival, our own hold-stop) cleared these.
        Nav._worldRouteWaiting = true
        Nav._worldRouteWaitMap = tonumber(leg.to_map)
        local t
        t = self:_worldTicker(iv, function()
            if mine ~= gen then pcall(function() t:Cancel() end) return end
            tick()
        end)
        timer, timerIv = t, iv
    end

    local function halt()
        gen = gen + 1
        if timer then local old = timer pcall(function() old:Cancel() end) end
        timer = nil
    end

    local function abort(msg)
        legOver = true
        halt()
        finishWorldRoute(Nav, wr, false, msg)
    end

    -- A Stop while OUR episode is on board (see _parkWorldRoute): keep the
    -- journey, restart the ticker, and have Transport re-issue its straight
    -- walk (the Stop ran Steering:Stop under it). Not on board -- walking up,
    -- waiting at the dock -- a Stop is a Stop.
    wr.parkHold = function()
        if wr.done or legOver or T._e ~= episode then return false end
        local onBoard = false
        pcall(function() onBoard = T.OnBoard ~= nil and T:OnBoard() == true end)
        if not onBoard then return false end
        walkGoal = nil
        pcall(function() if T.Rewalk then T:Rewalk() end end)
        AA.Log:Debug(LOG, "world route: a stop on board the %s, the ride goes on", tostring(leg.type))
        start()
        return true
    end

    -- Stop OUR walk (a hold arrived while MoveTo was driving to the spot).
    -- Never touches a Steering run AA.Transport started itself (boarding,
    -- stepping off): those are not ours, and walkGoal is nil for them.
    local function stopWalk()
        if not walkGoal then return end
        walkGoal = nil
        if Nav._active then
            pcall(function() Nav:Stop() end)
            Nav._worldRoute = wr     -- survive our own Stop
            start()
        end
    end

    local function walkTo(x, y, z, radius)
        if AA.paused then return end
        local now = GetTime()
        -- One request per goal. Still in flight (Nav driving it, or HELD by a
        -- rest -- Nav is idle then, so _active is not the test): leave it. An
        -- unanswered request with Nav idle for long is re-issued.
        if walkGoal and near(walkGoal, x, y, z)
           and (Nav._active or (now - walkGoal.at) < WORLD.TRANSPORT_STALE_WALK_SECS) then
            return
        end
        -- Nav said ARRIVED here, Transport still says walk: Nav's arrival
        -- tolerance and Transport's disagree. Never re-ask at tick rate (each
        -- MoveTo is an AANav request): wait out a cool-down, and after a few
        -- in a row give up and say why.
        if lastArrived and near(lastArrived, x, y, z) then
            if (now - lastArrived.at) < WORLD.TRANSPORT_REARRIVE_SECS then return end
            reArrive = reArrive + 1
            if reArrive >= WORLD.TRANSPORT_REARRIVE_MAX then
                abort(("cannot reach the %s's spot at (%.0f, %.0f, %.0f) -- Nav and Transport "
                    .. "disagree on arrival"):format(tostring(leg.type), x, y, z))
                return
            end
        else
            reArrive = 0
        end
        local goal = { x = x, y = y, z = z, at = now }
        walkGoal = goal
        local function arrived(success)
            if wr.done or legOver then return end
            if walkGoal == goal then walkGoal = nil end
            -- A "failed" walk that ended at the spot ("nav loop", "already
            -- there" -- live run 6: 2.7 yd off, asked four times, ABORTED) is
            -- an arrival: within TRANSPORT_LOOP_YD, same floor.
            if not success then
                local px, py, pz = playerPos()
                if type(px) == "number" and type(py) == "number"
                   and math.sqrt((px - x) ^ 2 + (py - y) ^ 2) <= WORLD.TRANSPORT_LOOP_YD
                   and math.abs((tonumber(pz) or z) - z) < 3 then
                    AA.Log:Debug(LOG, "world route: the walk to the %s's spot ended %.1f yd from it, arrived",
                        tostring(leg.type), math.sqrt((px - x) ^ 2 + (py - y) ^ 2))
                    success = true
                end
            end
            if success then
                pcall(function() if T.NoteWalkArrived then T:NoteWalkArrived(x, y) end end)
                walkFails = 0
                lastArrived = { x = x, y = y, z = z, at = GetTime() }
            elseif not AA.paused then
                walkFails = walkFails + 1
            end
            Nav._worldRoute = wr     -- an arrival runs Stop, which parked us
            if walkFails >= WORLD.TRANSPORT_WALK_FAILS then
                abort(("could not walk to the %s's spot at (%.0f, %.0f, %.0f)")
                    :format(tostring(leg.type), x, y, z))
                return
            end
            start()
        end
        local r = Nav:MoveTo(x, y, z, arrived, nil,
            { owner = "travel", groundOnly = true, arriveWithin = tonumber(radius) or 2 })
        if r == false and walkGoal == goal then
            -- Refused without a callback (another owner holds the feet).
            walkGoal = nil
        end
    end

    -- Waiting for the dock or riding: Transport's own hold reasons for its
    -- wait and ride phases (transport.lua T:Tick). Anything else -- walking,
    -- boarding, stepping off, finding a spot -- ticks fast.
    local function slowPhase(r)
        if r.state ~= "hold" then return false end
        local why = tostring(r.reason or "")
        return why:find("^waiting for the ") ~= nil or why:find("^riding the ") ~= nil
            or why:find("^arrived") ~= nil or why == "on board"
    end

    function tick()
        if wr.done or legOver then halt() return end
        local now = GetTime()
        if not AA.paused then activeSecs = activeSecs + math.max(0, now - lastTickAt) end
        lastTickAt = now
        if activeSecs > WORLD.TRANSPORT_MAX_SECS then
            abort(("the %s leg ran %d min without finishing"):format(
                tostring(leg.type), math.floor(WORLD.TRANSPORT_MAX_SECS / 60)))
            return
        end
        -- THE OWNER'S PAUSE (final review I2): nothing is decided while
        -- paused -- Transport's clocks are frozen (T:Freeze) and this leg can
        -- neither walk nor fail until the bot is resumed.
        if AA.paused then
            if T.Freeze then pcall(function() T:Freeze() end) end
            return
        end
        local okT, r = pcall(function() return T:Tick() end)
        if not okT or type(r) ~= "table" then
            abort(("%s leg: transport threw: %s"):format(tostring(leg.type), tostring(r)))
            return
        end
        if r.state == "walk" then
            walkTo(r.x, r.y, r.z, r.radius)
        elseif r.state == "hold" then
            reArrive = 0
            stopWalk()
        elseif r.state == "done" then
            legOver = true
            halt()
            wr.onEnd, wr.transportEpisode, wr.parkHold = nil, nil, nil
            self._worldRouteWaiting = false
            self._worldRouteWaitMap = nil
            -- OFF AT AN END THE PLAN DID NOT EXPECT (live run 5): a journey
            -- planned on a moving car had "walk to the Stormwind exit" left
            -- after getting off at Ironforge. After a get-off-only leg (the plan
            -- was made from the car) or an end other than the leg's, never the
            -- stale legs: re-plan from the platform we are on.
            local off = T._lastOff
            local wantTo = tonumber(tr.to)
            if type(off) == "table" and off.endIdx ~= nil
               and (tr.alight or (wantTo ~= nil and off.endIdx ~= wantTo)) then
                Nav._worldRoute = wr
                return self:_rerouteFromHere(wr, 1.0, ("off the %s at %s -- the rest of the plan was made "
                    .. "from elsewhere"):format(tostring(leg.type), tostring(off.label or off.endIdx)))
            end
            AA.Log:Debug(LOG, "world route: off the %s at %s", tostring(leg.type),
                tostring(leg.to_label or "?"))
            wr.legIndex = wr.legIndex + 1
            Nav._worldRoute = wr
            Nav:_executeNextWorldLeg()
            return
        else
            abort(("%s leg: %s"):format(tostring(leg.type), tostring(r.why or "transport failed")))
            return
        end
        if wr.done or legOver then return end
        local want = slowPhase(r) and WORLD.TRANSPORT_SLOW_TICK or WORLD.TRANSPORT_TICK
        if want ~= timerIv then start(want) end
    end

    AA.Log:Debug(LOG, "world route: taking the %s (route %s, end %s -> %s) via AA.Transport",
        tostring(leg.type), tostring(routeId), tostring(tr.from), tostring(tr.to))
    start(WORLD.TRANSPORT_TICK)
end

-- === LEG: classic teleport trigger (the Deeprun Tram) ====================
--
-- Walk INTO the trigger (leg.transport = { trigger, map, x, y, z, radius }:
-- the client's AreaTrigger row) and watch for the instance map to become
-- leg.to_map. The destination is server-side, so arriving anywhere on that map
-- is through; the next leg starts from where we actually stand. Bounded:
-- AT_MAX_SECS of unpaused time, AT_WALK_FAILS failed walks; a stale plan (we
-- are on neither map) re-plans from here. Classic only, and only for a leg
-- that carries the trigger's position.
function Nav._areaTriggerLeg(leg)
    if type(leg) ~= "table" or leg.type ~= "areatrigger" or type(leg.transport) ~= "table" then return false end
    local F = AA.Flavour
    local classic = false
    pcall(function() classic = (F and F.IsClassic and F:IsClassic() == true) and true or false end)
    if not classic then return false end
    local tr = leg.transport
    return tonumber(tr.x) ~= nil and tonumber(tr.y) ~= nil and tonumber(leg.to_map) ~= nil
end

function Nav:_worldLegAreaTrigger(leg, wr)
    if worldCfg("nav.cc_portals", nil, true) == false then
        finishWorldRoute(self, wr, false, "teleport-trigger legs are switched off (nav.cc_portals)")
        return
    end
    local tr = leg.transport
    local tx, ty, tz = tonumber(tr.x), tonumber(tr.y), tonumber(tr.z) or 0
    local toMap = tonumber(leg.to_map)
    local fromMap = tonumber(tr.map) or tonumber(leg.from_map)
    local what = ("trigger %s"):format(tostring(tr.trigger or "?"))
    local cur = AA.GetMapID()
    if cur == toMap then
        AA.Log:Debug(LOG, "world route: already through the %s (on map %s)", what, tostring(cur))
        wr.legIndex = wr.legIndex + 1
        return self:_executeNextWorldLeg()
    end
    if cur ~= nil and fromMap ~= nil and cur ~= fromMap then
        return self:_rerouteFromHere(wr, 1.0, ("the %s is on map %d, we are on map %d"):format(what, fromMap, cur))
    end
    if self:_tunnelWalk(wr, tx, ty, "the walk into the " .. what) then return end
    AA.Log:Debug(LOG, "world route: into the %s at (%.0f, %.0f, %.0f) -> map %d (%s)",
        what, tx, ty, tz, toMap, tostring(leg.to_label or "?"))

    local legOver, gen, timer = false, 0, nil
    local activeSecs, lastTickAt = 0, GetTime()
    local walking, walkFails, arrivedAt, nudges = false, 0, nil, 0
    local tick

    local function halt()
        gen = gen + 1
        if timer then local old = timer pcall(function() old:Cancel() end) end
        timer = nil
    end
    local function abort(msg)
        legOver = true
        halt()
        finishWorldRoute(Nav, wr, false, msg)
    end
    -- A Stop (a MoveTo arrival runs one on itself) cancels every world ticker:
    -- every continuation re-installs the journey and restarts this one.
    local function start()
        if wr.done or legOver then return end
        gen = gen + 1
        local mine = gen
        if timer then local old = timer pcall(function() old:Cancel() end) end
        Nav._worldRouteWaiting = true
        Nav._worldRouteWaitMap = toMap
        local t
        t = self:_worldTicker(WORLD.AT_TICK, function()
            if mine ~= gen then pcall(function() t:Cancel() end) return end
            tick()
        end)
        timer = t
    end
    local function through(now)
        legOver = true
        halt()
        -- Our walk may still be steering at the old map's coordinates. Its
        -- Stop parks the journey: put it straight back.
        if walking or Nav._active then pcall(function() Nav:Stop() end) end
        walking = false
        Nav._worldRoute = wr
        if Nav._worldRoutePending == wr then Nav._worldRoutePending = nil end
        Nav._worldRouteWaiting = false
        Nav._worldRouteWaitMap = nil
        AA.Log:Debug(LOG, "world route: through the %s, now on map %s", what, tostring(now))
        wr.legIndex = wr.legIndex + 1
        C_Timer.After(WORLD.AT_SETTLE, function()
            if wr.done then return end
            Nav._worldRoute = wr
            Nav:_executeNextWorldLeg()
        end)
    end

    function tick()
        if wr.done or legOver then halt() return end
        local now = GetTime()
        if not AA.paused then activeSecs = activeSecs + math.max(0, now - lastTickAt) end
        lastTickAt = now
        local m = AA.GetMapID()
        if m == toMap then return through(m) end
        if AA.paused then return end
        if activeSecs > WORLD.AT_MAX_SECS then
            return abort(("walked into the %s at (%.0f, %.0f, %.0f) and was not taken to map %d in %ds")
                :format(what, tx, ty, tz, toMap, WORLD.AT_MAX_SECS))
        end
        if walking then return end
        if arrivedAt then
            -- At the spot and still here: a straight step to the centre, a few times.
            if (now - arrivedAt) >= WORLD.AT_NUDGE_SECS and nudges < WORLD.AT_NUDGES then
                nudges, arrivedAt = nudges + 1, now
                approachPoint(tx, ty, tz)
            end
            return
        end
        walking = true
        local r = Nav:MoveTo(tx, ty, tz, function(success)
            if wr.done or legOver then return end
            walking = false
            Nav._worldRoute = wr     -- an arrival runs Stop, which parked us
            if AA.GetMapID() == toMap then return through(toMap) end
            if success then
                arrivedAt = GetTime()
                approachPoint(tx, ty, tz)
            elseif not AA.paused then
                -- CLOSE AND LEVEL: step straight in (Deeprun Tram, Stormwind exit, 2026-12-01:
                -- 15 yd down a straight hall from the tram's exit spot to trigger 2171, and
                -- AANav answered partial_drop four times -- the journey died at the door). A
                -- trigger is a spot to walk INTO, within AT_STRAIGHT_YD and AT_STRAIGHT_DZ.
                local px, py, pz = playerPos()
                if px and pz and math.sqrt((tx - px) ^ 2 + (ty - py) ^ 2) <= WORLD.AT_STRAIGHT_YD
                   and math.abs(tz - pz) <= WORLD.AT_STRAIGHT_DZ and nudges < WORLD.AT_NUDGES then
                    AA.Log:Debug(LOG, "world route: no path into the %s, %.0f yd ahead: stepping straight in",
                        what, math.sqrt((tx - px) ^ 2 + (ty - py) ^ 2))
                    nudges, arrivedAt = nudges + 1, GetTime()
                    approachPoint(tx, ty, tz)
                    return start()
                end
                walkFails = walkFails + 1
                if walkFails >= WORLD.AT_WALK_FAILS then
                    return abort(("could not walk to the %s at (%.0f, %.0f, %.0f)"):format(what, tx, ty, tz))
                end
            end
            start()
        end, nil, { owner = "travel", groundOnly = true, arriveWithin = 1.5 })
        if r == false then walking = false end
    end

    start()
    tick()      -- the walk starts now, not a tick from now
end

-- === LEG: teleport (spell / item) ========================================
--
-- V1 navigation.lua:2077. Two shapes both land here:
--   1. an inline leg.type == "teleport" element of the Dijkstra `legs` array
--      (forward-compatible -- the server does not emit this shape today), and
--   2. an entry from the SEPARATE top-level `data.teleports` advisory array,
--      which is what /world-route actually returns (main.cpp:3089-3108).
--
-- Field names are confirmed from that handler: kind, label, cost, dynamic,
-- dest_map, dest_node_id, spell_id, item_id, requires, note. The camelCase
-- equivalents are checked too so an inline leg using different naming works.
--
-- An unmet `requires` ABORTS THE JOURNEY rather than guessing an alternative.
-- Client-side re-routing around a failed requirement is not implemented, in V1
-- or here.
function Nav:_executeTeleportLeg(leg, wr)
    local spellId = leg.spellId or leg.spell_id
    local itemId  = leg.itemId or leg.item_id
    leg.to_map = leg.to_map or leg.dest_map

    -- A SELF-CAST teleport spell is the gated one. An item-based hearth or toy
    -- is not a limited spell-known gamble, but it does burn a cooldown, so V2
    -- gates both behind the same switch -- and see _pickUsableTeleport for why
    -- that switch defaults OFF.
    if worldCfg("nav.cc_hearthstone", "nav.use_mage_portals", false) == false then
        finishWorldRoute(self, wr, false,
            "teleport leg wants a spell/item but teleports are off "
            .. "(nav.cc_hearthstone / nav.use_mage_portals)")
        return
    end

    local ok, reason = self:_evaluateLegRequires(leg.requires)
    if not ok then
        finishWorldRoute(self, wr, false,
            ("teleport leg requirements unmet (%s)"):format(tostring(reason)))
        return
    end

    local name, isSpell
    if spellId then
        name, isSpell = spellNameFromId(spellId), true
    elseif itemId then
        name, isSpell = itemNameFromId(itemId), false
    end
    if not name then
        finishWorldRoute(self, wr, false,
            ("teleport leg has no resolvable spell/item name (spellId=%s itemId=%s)")
                :format(tostring(spellId), tostring(itemId)))
        return
    end

    self._worldRouteWaiting = true
    self._worldRouteWaitMap = tonumber(leg.to_map)

    local attempts = 0
    local tryUse
    tryUse = function()
        if wr.done then return end
        attempts = attempts + 1

        if AA.IsMoving("player") then haltForAction() end

        if AA.SafeBool(false, UnitAffectingCombat, "player") then
            if attempts < WORLD.TP_TRIES then
                C_Timer.After(0.5, tryUse)
                return
            end
            finishWorldRoute(self, wr, false,
                ("teleport '%s' blocked -- still in combat after %d attempts")
                    :format(name, WORLD.TP_TRIES))
            return
        end

        local success, failReason
        if not (AA.Actions and AA.Actions.UseSpell and AA.Actions.UseItem) then
            finishWorldRoute(self, wr, false, "AA.Actions unavailable -- cannot cast a teleport")
            return
        end
        if isSpell then
            success, failReason = AA.Actions:UseSpell(name)
        else
            success, failReason = AA.Actions:UseItem(name)
        end

        if success then
            AA.Log:Debug(LOG, "world route: teleport '%s' issued, confirming the cast", name)
            Nav:_confirmTeleportCast(leg, wr, name)
        elseif attempts < WORLD.TP_TRIES then
            C_Timer.After(0.5, tryUse)
        else
            finishWorldRoute(self, wr, false,
                ("teleport '%s' failed after %d attempts (%s)")
                    :format(name, WORLD.TP_TRIES, tostring(failReason)))
        end
    end
    tryUse()
end

-- Confirm the cast actually STARTED. V1 navigation.lua:2166.
--
-- UseSpell/UseItem only confirm that the CALL was issued, not that the game
-- accepted it -- a client-side block produces no error and no cast. An instant
-- cast (no bar ever appears) is treated as already complete once the confirm
-- window lapses, which is why this cannot simply fail on "no bar".
function Nav:_confirmTeleportCast(leg, wr, name)
    local tries = 0
    local timer
    timer = self:_worldTicker(0.25, function()
        if wr.done then pcall(function() timer:Cancel() end) return end
        tries = tries + 1
        local casting = AA.Actions and AA.Actions.IsCasting and AA.Actions:IsCasting()
        if casting then
            pcall(function() timer:Cancel() end)
            Nav:_waitTeleportCastEnd(leg, wr, name)
        elseif tries >= WORLD.TP_CONFIRM_TRIES then
            pcall(function() timer:Cancel() end)
            AA.Log:Debug(LOG,
                "world route: teleport '%s' never showed a cast bar (instant, or blocked), "
                .. "treating it as complete", name)
            Nav:_waitTeleportTransit(leg, wr)
        end
    end)
end

-- Wait for the confirmed cast/channel to finish. V1 navigation.lua:2187.
function Nav:_waitTeleportCastEnd(leg, wr, name)
    local tries = 0
    local timer
    timer = self:_worldTicker(0.25, function()
        if wr.done then pcall(function() timer:Cancel() end) return end
        tries = tries + 1
        local casting = AA.Actions and AA.Actions.IsCasting and AA.Actions:IsCasting()
        if not casting then
            pcall(function() timer:Cancel() end)
            AA.Log:Debug(LOG, "world route: teleport '%s' cast complete, waiting for transit", name)
            Nav:_waitTeleportTransit(leg, wr)
        elseif tries >= WORLD.TP_CASTEND_TRIES then
            pcall(function() timer:Cancel() end)
            finishWorldRoute(Nav, wr, false,
                ("teleport '%s' cast never finished (interrupted?)"):format(name))
        end
    end)
end

-- Wait for the world transit itself. V1 navigation.lua:2218.
--
-- HEARTHSTONE DESTINATIONS ARE DYNAMIC. The server cannot predict which inn this
-- character is bound to, so a dynamic entry (leg.dynamic == true, or no
-- to_map/dest_map) accepts landing ANYWHERE as arrival, with no map check -- and
-- the journey then re-plans from wherever that turned out to be. A mismatch
-- against a KNOWN destination map is a different thing (a mage portal that went
-- somewhere unexpected) and re-plans too.
function Nav:_waitTeleportTransit(leg, wr)
    local toMap = tonumber(leg.to_map or leg.dest_map)
    local isDynamic = (leg.dynamic == true) or not toMap or toMap == 0
    local transited = makeTransitDetector()
    local tries = 0
    local timer
    timer = self:_worldTicker(0.5, function()
        if wr.done then pcall(function() timer:Cancel() end) return end
        tries = tries + 1
        local done, actualMap = transited()

        if done then
            pcall(function() timer:Cancel() end)
            Nav._worldRouteWaiting = false
            Nav._worldRouteWaitMap = nil

            if not isDynamic and actualMap ~= toMap then
                Nav:_rerouteFromHere(wr, 1.5,
                    ("teleport landed on map %s, expected %s"):format(
                        tostring(actualMap), tostring(toMap)))
                return
            end

            AA.Log:Debug(LOG, "world route: teleport arrived (map %s)", tostring(actualMap))

            -- A DYNAMIC teleport has no predicted arrival, so the remaining legs
            -- (which were planned from the ORIGINAL position) no longer describe
            -- where we are. Re-plan rather than walk them.
            if isDynamic then
                Nav:_rerouteFromHere(wr, 1.5,
                    ("dynamic teleport arrived on map %s"):format(tostring(actualMap)))
                return
            end

            wr.legIndex = wr.legIndex + 1
            C_Timer.After(1.5, function()
                if wr.done then return end
                Nav._worldRoute = wr   -- survive any Stop() during transit
                Nav:_executeNextWorldLeg()
            end)
        elseif tries >= WORLD.TP_TRANSIT_TRIES then
            pcall(function() timer:Cancel() end)
            finishWorldRoute(Nav, wr, false,
                "teleport transit timeout -- no map change and no position jump")
        end
    end)
end

-- === LEG: flight master / taxi ===========================================
--
-- V1 navigation.lua:2278. Field names are defensive against the server side, and
-- V1's finding about them is load-bearing enough to carry across in full:
--
--   `to_label` / `to_interact` are ALWAYS populated from the edge's TO (arrival)
--   node, never the FROM (departure) node -- there is no from_label/from_interact
--   at all. That is fine for a portal (WoW names a portal for its destination)
--   but actively MISLEADING for a flight master: the NPC we must click stands at
--   the FROM point, and to_interact names something at the far end. Confirmed
--   separately from generate_flight_master_nodes.py: FM graph nodes are emitted
--   with "interact": "" anyway.
--
-- So to_interact/to_label are DELIBERATELY EXCLUDED from resolving the NPC's
-- name, and the finder falls back to "a flight master near the board point"
-- rather than hard-failing. `to_label` IS still correct for the TAXI NODE we are
-- flying to, and that is what it is used for.
function Nav:_executeFlightMasterLeg(leg, wr)
    if worldCfg("nav.cc_flightmasters", "nav.use_flightmaster", true) == false then
        finishWorldRoute(self, wr, false,
            "flight master legs are switched off (nav.cc_flightmasters / nav.use_flightmaster)")
        return
    end

    -- Build the contiguous flight RUN starting at this leg. In game a single
    -- boarding auto-flies THROUGH intermediate nodes and only lands at the last
    -- one, so we board ONCE to the farthest reachable node rather than hopping
    -- FM to FM (land, re-interact, re-board at every stop). Stop the run at the
    -- first leg whose requires are unmet or whose taxi node name is missing --
    -- we can only board to nodes at or before that point.
    local run = {}
    for i = wr.legIndex, #wr.legs do
        local L = wr.legs[i]
        if L.type ~= "flight_master" and L.type ~= "taxi" then break end
        if not self:_evaluateLegRequires(L.requires) then break end
        local nodeName = L.to_taxi_node or L.taxi_node or L.dest_node or L.node_name or L.to_label
        -- The TaxiNodes id (#93-2), when the server sends one: matched before
        -- any name, so a German client or a renamed node still boards.
        local taxiId = Nav._legTaxiId(L)
        if (type(nodeName) ~= "string" or nodeName == "") and taxiId then
            nodeName = ("taxi node %d"):format(taxiId)
        end
        if type(nodeName) ~= "string" or nodeName == "" then break end
        run[#run + 1] = { name = nodeName, idx = i, toMap = tonumber(L.to_map), taxiId = taxiId }
    end

    if #run == 0 then
        local okReq, reason = self:_evaluateLegRequires(leg.requires)
        if not okReq then
            finishWorldRoute(self, wr, false,
                ("flight master leg requirements unmet (%s)"):format(tostring(reason)))
        else
            finishWorldRoute(self, wr, false,
                "flight master leg carries no destination taxi node name")
        end
        return
    end

    if #run > 1 then
        AA.Log:Debug(LOG, "world route: coalescing %d flight legs into one boarding -> '%s'",
            #run, run[#run].name)
    end

    local fmName = leg.from_interact or leg.npc_name or leg.flight_master or leg.interact
    if type(fmName) ~= "string" or fmName == "" then fmName = nil end

    -- Position hint for the nameless case: the taxi stand is the FIRST leg's
    -- FROM side, matching the boat/zeppelin from_wx/from_wy/from_wz convention.
    local hintPos
    if tonumber(leg.from_wx) and tonumber(leg.from_wy) and tonumber(leg.from_wz) then
        hintPos = { x = tonumber(leg.from_wx), y = tonumber(leg.from_wy), z = tonumber(leg.from_wz) }
    end

    AA.Log:Debug(LOG, "world route: looking for a flight master (%s), farthest destination '%s'",
        fmName and ("'" .. fmName .. "'") or "no name -- NPC-flag / nearest fallback",
        run[#run].name)

    self._worldRouteWaiting = true
    self._worldRouteWaitMap = run[#run].toMap

    self:_findAndBoardFlightMaster(fmName, run, function(success, failReason, actualMap, boarded)
        if wr.done then return end
        if not success then
            finishWorldRoute(self, wr, false,
                ("flight master leg failed (%s)"):format(tostring(failReason)))
            return
        end

        self._worldRouteWaiting = false
        self._worldRouteWaitMap = nil
        boarded = boarded or run[#run]

        local expectMap = boarded.toMap
        if expectMap and expectMap ~= 0 and actualMap and actualMap ~= expectMap then
            self:_rerouteFromHere(wr, 1.0,
                ("taxi landed on map %d, the graph expected %d"):format(actualMap, expectMap))
            return
        end

        -- Consume every leg up to and including the one we actually boarded to.
        -- A PARTIAL boarding (the farthest node was unreachable or unaffordable)
        -- lands earlier, and the next dispatch continues from that flight master.
        wr.legIndex = boarded.idx + 1
        C_Timer.After(1.0, function()
            if wr.done then return end
            Nav._worldRoute = wr   -- survive any Stop() during transit
            Nav:_executeNextWorldLeg()
        end)
    end, hintPos)
end

-- Locate a flight master. V1 navigation.lua:2386 (scanForFM), reworked onto
-- V2's object manager in one respect that is worth stating:
--
-- V2 CAN IDENTIFY A FLIGHT MASTER BY WHAT IT IS, ON RETAIL. OM:NearestService
-- tests UNIT_NPC_FLAG_FLIGHTMASTER 0x2000 through NPCFlags, which is what
-- aa/systems/interact.lua's "flightmaster" preset already uses. That test only
-- ran from 2026-10-31, and the 0x2000 bit itself has not been sampled live.
-- Classic is unmeasured and matches titles. V1 had no flag
-- reader and had to guess by "nearest NPC to the board point, bounded to 25 yd",
-- which is a coin flip in a busy city. The service lookup is tried FIRST; V1's two
-- fallbacks are kept UNDER it, in V1's order, because a nil flag read means
-- "not readable from here", never "this NPC is not a flight master".
--
-- === ON CLASSIC, THE CLAIMED NPC ID COMES FIRST (issue #117, 2026-11-29) ===
-- Undead rogue at Crossroads, world route to Thunder Bluff: Devrak (npc 3615)
-- is titled "Wind Rider Master", no title keyword matched, and the bare
-- "nearest creature to the spot" fallback locked some other unit 1.2 yd away.
-- The taxi map never opened (taxi_map_not_open) and the bot walked ~2900 yd.
-- Classic has no npc-flag reader ([CBAPI-21]), so the first test there is the
-- service claims' flight-master id set guide_interact already builds
-- (GI._flightMasterIds, the Sindrayl fix), and the 25 yd fallback no longer
-- takes a unit whose READ creature id is not in that set. Retail never builds
-- the set (no claims data), so retail runs exactly the old three steps.
function Nav:_findFlightMaster(wantName, hintPos)
    local OM = AA.ObjectManager
    if not OM then return nil end

    local ids = self:_flightMasterIdSet()
    if ids then
        local hit = self:_claimedFlightMasterNear(ids, hintPos, 200)
        if hit then return hit end
    end

    if OM.NearestService then
        local obj
        pcall(function() obj = OM:NearestService("flightmaster", 200) end)
        if obj then return obj end
    end

    if wantName and OM.FindFar then
        local hit
        pcall(function() hit = OM:FindFar(wantName, 300) end)
        if hit then return hit end
    end

    if hintPos then return self:_nearestObjectTo(hintPos, 25, ids) end
    return nil
end

-- The claimed flight-master npc ids ({ [id] = true }), on classic only; nil
-- off classic, before the claims load, or when the set is empty.
function Nav:_flightMasterIdSet()
    local F = AA.Flavour
    local classic = false
    pcall(function() classic = (F and F.IsClassic and F:IsClassic() == true) and true or false end)
    if not classic then return nil end
    local GI = AA.GuideInteract
    local set
    pcall(function() set = GI and GI._flightMasterIds and GI._flightMasterIds() end)
    if type(set) ~= "table" or next(set) == nil then return nil end
    return set
end

-- A unit's creature id, the way guide_interact reads it on Forever:
-- QuestEngine._npcIdOf of the unwrapped guid (the entry's guid, else
-- ObjectGUID of its pointer). Returns (id, guidRead): a guid that READ but
-- holds no creature id (a player) is (nil, true); an unreadable guid is
-- (nil, false), which says nothing about the unit.
function Nav:_creatureIdOf(o)
    local QE = AA.QuestEngine
    if not (QE and type(QE._npcIdOf) == "function") then return nil, false end
    local g
    if type(o) == "table" then pcall(function() g = o.guid end) end
    if g == nil then
        local ptr = o
        if type(o) == "table" then
            ptr = nil
            pcall(function() ptr = o.truePointer or o.pointer end)
        end
        local f = AA.Host and AA.Host.ObjectGUID
        if ptr ~= nil and type(ptr) ~= "table" and type(f) == "function" then
            pcall(function() g = f(ptr) end)
        end
    end
    if g ~= nil and AA.Unwrap then
        local ok, plain = pcall(AA.Unwrap, g)
        if ok then g = plain end
    end
    if type(g) ~= "string" or g == "" then return nil, false end
    local id
    pcall(function() id = QE._npcIdOf(g) end)
    return id, true
end

-- The nearest object-manager unit whose creature id is a claimed flight
-- master, within maxDist of hintPos (of the player when no spot is given).
function Nav:_claimedFlightMasterNear(ids, hintPos, maxDist)
    local OM = AA.ObjectManager
    if not (ids and OM and OM.List) then return nil end
    local units
    pcall(function() units = OM:List("units") end)
    if type(units) ~= "table" then return nil end
    local best, bestD
    for i = 1, #units do
        local u = units[i]
        local id = self:_creatureIdOf(u)
        if id and ids[id] then
            local d
            if hintPos then
                local ox, oy, oz = objLivePos(u)
                if ox then
                    local dx, dy, dz = hintPos.x - ox, hintPos.y - oy, (hintPos.z or oz or 0) - (oz or hintPos.z or 0)
                    d = (dx * dx + dy * dy + dz * dz) ^ 0.5
                end
            else
                pcall(function() d = tonumber(AA.Unwrap and AA.Unwrap(u.distance) or u.distance) end)
            end
            if d and d <= maxDist and (not bestD or d < bestD) then best, bestD = u, d end
        end
    end
    return best, bestD
end

-- Nearest object to a point, off the RAW unlocker sweep. V1 navigation.lua:2388
-- asks for TYPE 5 (units); that is kept, with an unfiltered sweep behind it,
-- because a typed sweep this build does not support would come back empty and
-- silently find nothing at all rather than erroring.
--
-- onlyIds (classic, issue #117): when given, a pointer whose guid READS and is
-- not a creature in that set is skipped -- a guard or a player is not a flight
-- master. A guid that cannot be read is kept: unreadable is not "no".
function Nav:_nearestObjectTo(hintPos, maxDist, onlyIds)
    local sweep = AA.Host.ObjectManager
    local getPos = AA.Host.ObjectPosition
    if type(sweep) ~= "function" or type(getPos) ~= "function" then return nil end

    local list
    pcall(function() list = sweep(5) end)
    if type(list) ~= "table" or #list == 0 then
        list = nil
        pcall(function() list = sweep() end)
    end
    if type(list) ~= "table" then return nil end

    local best, bestD
    for i = 1, #list do
        local ptr = list[i]
        local ok, ox, oy, oz = pcall(getPos, ptr)
        if ok and type(ox) == "number" then
            local dx, dy, dz = hintPos.x - ox, hintPos.y - oy, hintPos.z - (oz or hintPos.z)
            local d = (dx * dx + dy * dy + dz * dz) ^ 0.5
            local skip = false
            if onlyIds and d <= maxDist then
                local id, read = self:_creatureIdOf(ptr)
                skip = read and not (id and onlyIds[id])
            end
            if not skip and d <= maxDist and (not bestD or d < bestD) then
                best, bestD = { pointer = ptr, x = ox, y = oy, z = oz }, d
            end
        end
    end
    return best, bestD
end

-- Approach the flight master and board. V1 navigation.lua:2380.
--
-- Once picked, the SAME handle is re-verified each tick rather than re-picked,
-- so a transient object-manager reordering cannot swap targets mid-approach.
-- Never interacts mid-motion (the same AA.IsMoving gate interact.lua uses) and
-- dismounts first, because a mounted interaction silently fails.
-- callback(success, failReason, actualMapId, boardedRunEntry)
function Nav:_findAndBoardFlightMaster(fmName, run, callback, hintPos)
    local attempts = 0
    local approachTicks = 0
    local wantName = (type(fmName) == "string" and fmName ~= "") and fmName or nil
    local locked
    local timer

    timer = self:_worldTicker(WORLD.FM_TICK, function()
        attempts = attempts + 1

        if locked and not objAlive(locked) then locked = nil end
        if not locked then locked = Nav:_findFlightMaster(wantName, hintPos) end

        if not locked then
            if attempts >= WORLD.FM_TRIES then
                pcall(function() timer:Cancel() end)
                AA.Log:Error(LOG,
                    "could not find a flight master (%s) after %d attempts. Not visible "
                    .. "from here, or this continent is not discovered yet",
                    wantName and ("'" .. wantName .. "'") or "no name given, flag/nearest fallback",
                    WORLD.FM_TRIES)
                if callback then callback(false, "flightmaster_not_found") end
            end
            return
        end

        local px, py, pz = playerPos()
        local ox, oy, oz = objLivePos(locked)
        if not (px and ox) then return end

        local dx, dy, dz = px - ox, py - oy, pz - (oz or pz)
        local dist = (dx * dx + dy * dy + dz * dz) ^ 0.5
        local fmRange = WORLD.FM_RANGE
        pcall(function()
            if AA.Flavour and AA.Flavour:IsClassic() == true then fmRange = WORLD.FM_RANGE_CLASSIC end
        end)
        if dist >= fmRange then
            -- A locked flight master that cannot be reached (behind a counter,
            -- the tighter Forever range) fails the leg rather than waiting on
            -- it forever: the caller falls back to the walk.
            if fmRange == WORLD.FM_RANGE_CLASSIC then approachTicks = approachTicks + 1 end
            if approachTicks >= WORLD.FM_APPROACH_TRIES then
                pcall(function() timer:Cancel() end)
                AA.Log:Warn(LOG, "could not get within %.0f yd of the flight master (%.1f yd after %d tries)",
                    fmRange, dist, approachTicks)
                if callback then callback(false, "flightmaster_unreachable") end
                return
            end
            approachPoint(ox, oy, oz)
            return
        end

        -- In range. Still decelerating? Wait for the stop rather than clicking
        -- through it.
        if AA.IsMoving("player") then
            haltForAction()
            return
        end

        pcall(function() timer:Cancel() end)
        local fm = locked
        AA.Log:Debug(LOG, "at the flight master (%.1f yd), opening the taxi map", dist)
        Nav:_ensureDismounted(function()
            Nav:_boardTaxiAtNode(fm, run, callback)
        end)
    end)
end

-- === TAXI LIST MATCHING ==================================================

-- Scan the OPEN taxi list for a destination node. V1 navigation.lua:2468.
-- Exact (case-insensitive) name wins; otherwise a substring match in either
-- direction, because the DB2 label "Stormwind, Elwynn" is a PREFIX of the live
-- name "Stormwind, Elwynn Forest". Prefers a REACHABLE node over a known but
-- unreachable one. Returns matchIdx, unreachableIdx (either may be nil).
-- No side effects.
--
-- #93-2 ADDITIONS:
--   * BY ID FIRST. A run entry with `taxiId` (the leg's to_taxi_id) is looked up
--     in C_TaxiMap.GetAllTaxiNodes -- the TaxiNodes id does not change with the
--     client's language. Only a slot the list confirms is used; anything else
--     falls through to the name match.
--   * CLASSIC NAME NORMALISATION. "Crossroads, The Barrens" and "The
--     Crossroads, The Barrens" are one node: every comma part drops a leading
--     "the " and extra spacing before comparing. And when the town part (before
--     the first comma) matches exactly ONE node on the list and nothing better
--     matched, that node is taken -- the served labels carry retail zone names
--     ("Northern Barrens") the 1.x list does not.

-- The TaxiNodes id a leg names, or nil.
function Nav._legTaxiId(L)
    if type(L) ~= "table" then return nil end
    local id = tonumber(L.to_taxi_id) or tonumber(L.taxi_id) or tonumber(L.to_taxi_node_id)
    if id and id > 0 and id == math.floor(id) then return id end
    return nil
end

-- Lower-case, each comma part without a leading "the ", single spaces.
function Nav._normTaxiName(name)
    if type(name) ~= "string" then return nil end
    local parts = {}
    for part in (name:lower() .. ","):gmatch("([^,]*),") do
        part = part:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
        part = part:gsub("^the ", "")
        parts[#parts + 1] = part
    end
    return table.concat(parts, ", ")
end

local function taxiTown(norm)
    return norm and (norm:match("^([^,]*)") or norm) or nil
end

-- The open taxi list by TaxiNodes id: { [nodeID] = { slot=, name=, state= } },
-- or nil when C_TaxiMap.GetAllTaxiNodes is absent or answers nothing usable.
-- UNMEASURED ON FOREVER: every field is guarded, and a row without a numeric
-- nodeID AND slotIndex is skipped -- a nil is a question, never an answer.
function Nav:_taxiNodesById()
    local T = C_TaxiMap
    if type(T) ~= "table" or type(T.GetAllTaxiNodes) ~= "function" then return nil end
    local function num(v)
        if AA.UnwrapNum then
            local n = AA.UnwrapNum(v)
            if n ~= nil then return n end
        end
        return tonumber(v)
    end
    local mapID
    pcall(function()
        if type(GetTaxiMapID) == "function" then mapID = num(GetTaxiMapID()) end
    end)
    if not mapID then
        pcall(function()
            if C_Map and type(C_Map.GetBestMapForUnit) == "function" then
                mapID = num(C_Map.GetBestMapForUnit("player"))
            end
        end)
    end
    local list
    pcall(function() list = T.GetAllTaxiNodes(mapID) end)
    if type(list) ~= "table" and mapID ~= nil then
        pcall(function() list = T.GetAllTaxiNodes() end)
    end
    if type(list) ~= "table" then return nil end
    local byId, n = {}, 0
    for _, row in pairs(list) do
        if type(row) == "table" then
            local id, slot = num(row.nodeID), num(row.slotIndex)
            if id and slot then
                local nm = row.name
                if AA.Unwrap then nm = AA.Unwrap(nm) end
                byId[id] = { slot = slot, name = (type(nm) == "string") and nm or nil,
                             state = row.state }
                n = n + 1
            end
        end
    end
    if n == 0 then return nil end
    return byId
end

-- Is the taxi slot reachable? ASSUME REACHABLE when the API is not exposed or
-- answers nil. A nil probe means "not visible from here", not "you cannot fly
-- there"; guessing unreachable would strand a route that would work.
local function taxiSlotReachable(i)
    local reachable = true
    pcall(function()
        if type(TaxiNodeGetType) == "function" then
            local t = AA.Unwrap and AA.Unwrap(TaxiNodeGetType(i)) or TaxiNodeGetType(i)
            if t ~= nil then reachable = (t == "REACHABLE" or t == "CURRENT") end
        end
    end)
    return reachable
end

-- Every node name on the open list by slot (false for an unreadable one).
function Nav:_taxiListNames(numNodes)
    local names = {}
    for i = 1, numNodes do
        local nm
        pcall(function()
            if type(TaxiNodeName) == "function" then
                nm = AA.Unwrap and AA.Unwrap(TaxiNodeName(i)) or TaxiNodeName(i)
            end
        end)
        names[i] = (type(nm) == "string" and nm ~= "") and nm or false
    end
    return names
end

-- `want` is the wanted name (any case); `wantId` / `byId` are the optional
-- TaxiNodes id and the _taxiNodesById table; `names` an optional
-- _taxiListNames result (read here when absent).
function Nav:_findTaxiMatchIndex(want, numNodes, wantId, byId, names)
    -- BY ID. GetAllTaxiNodes' own state, when it reads as a number, decides
    -- reachability (Enum.FlightPathState: 0 current, 1 reachable, 2
    -- unreachable); otherwise TaxiNodeGetType does, as for a name match.
    if wantId and type(byId) == "table" and byId[wantId] then
        local e = byId[wantId]
        local slot = e.slot
        if slot >= 1 and slot <= numNodes then
            local st = e.state
            if AA.UnwrapNum then
                local n = AA.UnwrapNum(st)
                if n ~= nil then st = n end
            end
            local reachable
            if st == 0 or st == 1 then reachable = true
            elseif st == 2 then reachable = false
            else reachable = taxiSlotReachable(slot) end
            if reachable then return slot, nil end
            return nil, slot
        end
    end

    want = type(want) == "string" and want:lower() or ""
    if want == "" then return nil, nil end
    local wantNorm = Nav._normTaxiName(want)
    local wantTown = taxiTown(wantNorm)
    names = names or self:_taxiListNames(numNodes)

    local exactIdx, normIdx, fuzzyIdx, unreachableIdx
    local townIdx, townCount = nil, 0
    for i = 1, numNodes do
        local nm = names[i]
        if type(nm) == "string" then
            local nmLower = nm:lower()
            local nmNorm = Nav._normTaxiName(nmLower)
            local tier
            if nmLower == want then tier = "exact"
            elseif nmNorm == wantNorm then tier = "norm"
            elseif nmLower:find(want, 1, true) or want:find(nmLower, 1, true)
                or nmNorm:find(wantNorm, 1, true) or wantNorm:find(nmNorm, 1, true) then
                tier = "fuzzy"
            elseif wantTown and wantTown ~= "" and taxiTown(nmNorm) == wantTown then
                tier = "town"
            end
            if tier == "town" then
                townCount = townCount + 1
                townIdx = townIdx or i
            elseif tier then
                if taxiSlotReachable(i) then
                    if tier == "exact" then exactIdx = exactIdx or i
                    elseif tier == "norm" then normIdx = normIdx or i
                    else fuzzyIdx = fuzzyIdx or i end
                else
                    unreachableIdx = unreachableIdx or i
                end
            end
        end
    end
    local match = exactIdx or normIdx or fuzzyIdx
    if not match and not unreachableIdx and townCount == 1 then
        -- One node in that town and nothing better: it is the one.
        if taxiSlotReachable(townIdx) then match = townIdx else unreachableIdx = townIdx end
    end
    return match, unreachableIdx
end

-- Can we pay the fare for taxi node `slot`? V1 navigation.lua:2523.
--
-- TaxiNodeCost is copper for the WHOLE auto-flown flight, charged up front, so
-- it is the exact price of boarding here. Both reads FAIL OPEN -- an unreadable
-- price returns affordable=true, because the worst case of a wrong "yes" is the
-- old silent no-op, while a wrong "no" strands a character that has the gold.
--
-- GetMoney is a genuine WoW API and CAN come back a Secret Number on this build.
-- A bare tonumber() on a Secret returns nil, which threw away the real balance;
-- AA.UnwrapNum launders it first. Returns affordable, costCopper, moneyCopper.
function Nav:_canAffordTaxi(slot)
    local cost, money
    pcall(function()
        if type(TaxiNodeCost) == "function" then
            cost = AA.UnwrapNum(TaxiNodeCost(slot)) or tonumber(TaxiNodeCost(slot))
        end
    end)
    pcall(function()
        if type(GetMoney) == "function" then
            local raw = GetMoney()
            money = (AA.UnwrapNum and AA.UnwrapNum(raw)) or tonumber(raw)
        end
    end)
    if cost == nil or money == nil then return true, cost, money end
    return money >= cost, cost, money
end

-- Copper -> "Ng Ns Nc" for logs. V1 navigation.lua:2539.
function Nav:_moneyStr(copper)
    if type(copper) ~= "number" then return "?" end
    return ("%dg %ds %dc"):format(
        math.floor(copper / 10000), math.floor((copper % 10000) / 100), copper % 100)
end

-- Farthest reachable AND affordable entry in the run. V1 navigation.lua:2549.
-- The game auto-flies intermediates in one boarding, so the farthest single hop
-- is always preferred; an unaffordable farthest node falls through to a nearer,
-- cheaper hop that still makes progress rather than dooming the run.
-- Returns taxiSlot, runPos, anyUnreachable, anyUnaffordable.
function Nav:_findFarthestReachableInRun(run, numNodes)
    local anyUnreachable = false
    local anyUnaffordable = false
    local byId
    for r = 1, #run do
        if run[r].taxiId then byId = self:_taxiNodesById(); break end
    end
    local names = self:_taxiListNames(numNodes)
    for r = #run, 1, -1 do
        local matchIdx, unreachableIdx = self:_findTaxiMatchIndex(run[r].name, numNodes,
            run[r].taxiId, byId, names)
        if matchIdx then
            local afford, cost, money = self:_canAffordTaxi(matchIdx)
            if afford then
                return matchIdx, r, anyUnreachable, anyUnaffordable
            end
            anyUnaffordable = true
            AA.Log:Warn(LOG, "taxi to '%s' costs %s but we carry %s, trying a nearer hop",
                run[r].name, self:_moneyStr(cost), self:_moneyStr(money))
        elseif unreachableIdx then
            anyUnreachable = true
        end
    end
    return nil, nil, anyUnreachable, anyUnaffordable
end

-- === BOARDING ============================================================
--
-- V1 navigation.lua:2581, and this is the piece NOT to tidy up.
--
-- A single TakeTaxiNode() FREQUENTLY NO-OPS if the taxi map is not fully
-- actionable yet. So this RE-TAKES every ~2.5s -- re-interacting the flight
-- master to re-open the map if it closed -- until UnitOnTaxi flips true, rather
-- than firing once and passively waiting. That is Baneto's behaviour and V1
-- copied it after measuring the single-shot version failing.
--
-- TakeTaxiNode is a PROTECTED action: a bare call from our tainted context is
-- silently blocked (the reads all work, the flight simply never starts), so it
-- goes through Unlock like every other protected action here.
function Nav:_boardTaxiAtNode(fmObj, run, callback)
    local farName = run[#run].name
    local attempts = 0
    local sawOpenMap = false
    local sawKnownNode = false
    local unreachableOnly = false
    local unaffordableOnly = false
    local unaffordableStreak = 0
    local boardedPos
    local lastSeenNames   -- the list's names on the last tick nothing matched

    local function giveUp(reason, msg)
        AA.Log:Error(LOG, "%s", msg)
        if callback then callback(false, reason) end
        return true
    end

    local function tryOnce()
        -- Already flying? Done -- report which run entry we boarded to.
        if AA.IsOnTaxi and AA.IsOnTaxi("player") then
            local pos = boardedPos or #run
            AA.Log:Info(LOG, "boarded the taxi to '%s', holding until arrival", run[pos].name)
            Nav:_holdUntilTaxiLands(function(ok, reason, actualMap)
                if callback then callback(ok, reason, actualMap, run[pos]) end
            end)
            return true
        end

        attempts = attempts + 1
        if attempts > WORLD.TAXI_BOARD_TRIES then
            if not sawOpenMap then
                return giveUp("taxi_map_not_open",
                    ("the taxi map never opened at this flight master (wanted '%s')"):format(farName))
            elseif unaffordableOnly then
                return giveUp("taxi_unaffordable",
                    "the flight is reachable but unaffordable from this flight master (need more gold)")
            elseif unreachableOnly then
                return giveUp("taxi_node_unreachable",
                    "the destination is known but unreachable from this flight master (wrong continent, or no route)")
            elseif not sawKnownNode then
                -- NOT "not discovered" (#93-2): only the NAMES failed to match.
                -- The served label may be another client's name for the node
                -- (retail zone names, an English label on a German client), so
                -- say what the list held and let the reader judge.
                local wantList = {}
                for r = 1, #run do
                    wantList[#wantList + 1] = run[r].taxiId
                        and ("'%s' (id %d)"):format(run[r].name, run[r].taxiId)
                        or ("'%s'"):format(run[r].name)
                end
                return giveUp("taxi_node_not_matched",
                    ("no taxi node on this flight master's list matched %s. The list held: %s. "
                     .. "The flight point may be named differently on this client, or not discovered yet")
                        :format(table.concat(wantList, ", "),
                            (lastSeenNames and #lastSeenNames > 0) and table.concat(lastSeenNames, "; ")
                                or "no readable names"))
            end
            return giveUp("taxi_board_timeout",
                ("never boarded the taxi to '%s' after %d attempts"):format(farName, WORLD.TAXI_BOARD_TRIES))
        end

        -- The flight master must still exist to (re)open the map.
        if not objAlive(fmObj) then
            return giveUp("flightmaster_vanished", "the flight master is gone, cannot board")
        end

        -- ONE CALL, TWO READINGS. This was
        -- `AA.UnwrapNum(NumTaxiNodes()) or tonumber(NumTaxiNodes()) or 0`, which
        -- calls the native TWICE per tick and reads two different moments of a
        -- list this very function knows is populated asynchronously ("the list may
        -- have been mid-populate", below). The value is captured once and both
        -- readings are applied to it.
        --
        -- `or 0` IS SAFE HERE, AND ONLY HERE, because zero is not treated as an
        -- answer: it means "map not open" and the branch below re-interacts and
        -- retries, ending in taxi_board_timeout rather than in a wrong action. An
        -- unreadable node count must never become a confident "no flights".
        local numNodes = 0
        pcall(function()
            if type(NumTaxiNodes) == "function" then
                local raw = NumTaxiNodes()
                numNodes = AA.UnwrapNum(raw) or tonumber(raw) or 0
            end
        end)

        if numNodes <= 0 then
            -- Map not open, or it closed. On classic_beta the flight master opens a
            -- GOSSIP menu first (as trainers do; the taxi option is icon 132057 with
            -- no type) and the map follows only its selection, so a menu that is up
            -- is answered before the master is clicked again.
            local pressed = false
            if AA.Interact and AA.Interact.PressGossip and AA.Trainer and AA.Trainer.GossipUp
                and AA.Trainer.GossipUp() == true then
                local okP, did = pcall(AA.Interact.PressGossip, "taxi")
                pressed = okP and did == true
                if pressed then AA.Log:Debug(LOG, "flight master: chose the taxi option in its gossip menu") end
            end
            if not pressed then interactWith(fmObj) end
            return false
        end

        sawOpenMap = true
        local slot, pos, anyUnreachable, anyUnaffordable = Nav:_findFarthestReachableInRun(run, numNodes)
        if not slot and not anyUnreachable and not anyUnaffordable then
            lastSeenNames = {}
            local seen = Nav:_taxiListNames(numNodes)
            for i = 1, numNodes do
                if seen[i] then lastSeenNames[#lastSeenNames + 1] = seen[i] end
            end
        end

        if slot then
            sawKnownNode = true
            unreachableOnly = false
            unaffordableOnly = false
            unaffordableStreak = 0
            boardedPos = pos
            pcall(AA.Host.Unlock, AA.Host.TakeTaxiNode, slot)
        elseif anyUnaffordable and not anyUnreachable then
            -- The list is populated and shows our reachable node(s), but none is
            -- affordable and there is no still-populating unreachable node that
            -- might yet resolve. Gold does not grow while we stand here, so fail
            -- fast after one confirming retry instead of burning the full board
            -- timeout on a flight we can never pay for.
            sawKnownNode = true
            unreachableOnly = false
            unaffordableOnly = true
            unaffordableStreak = unaffordableStreak + 1
            if unaffordableStreak >= 2 then
                return giveUp("taxi_unaffordable",
                    ("cannot afford any reachable hop toward '%s', need more gold"):format(farName))
            end
        elseif anyUnreachable then
            sawKnownNode = true
            unreachableOnly = true
            unaffordableOnly = false
            unaffordableStreak = 0
            interactWith(fmObj)   -- the list may have been mid-populate
        end
        return false
    end

    -- Kick immediately, then retry on an interval.
    if tryOnce() then return end
    local ticker
    ticker = self:_worldTicker(WORLD.TAXI_BOARD_TICK, function()
        local ok, finished = pcall(tryOnce)
        if not ok then
            pcall(function() ticker:Cancel() end)
            AA.Log:Error(LOG, "taxi boarding threw: %s", tostring(finished))
            if callback then callback(false, "taxi_board_error") end
            return
        end
        if finished then pcall(function() ticker:Cancel() end) end
    end)
end

-- Hold until the taxi lands. V1 navigation.lua:2697.
--
-- No navigation is issued here and nothing ticks against it -- Nav._active stays
-- whatever the previous leg left it, exactly as for the portal and boat legs.
--
-- The UnitOnTaxi read DEFAULTS TRUE while unreadable, which is the opposite
-- polarity to AA.IsOnTaxi (aa/core/compat.lua:64, which defaults false so flight
-- tries to fly). That is deliberate and is why AA.IsOnTaxi is not used here: a
-- transient Secret read must not be mistaken for "landed" and resume ground
-- navigation mid-air.
function Nav:_holdUntilTaxiLands(callback)
    local elapsedSecs = 0
    local timer
    timer = self:_worldTicker(1.0, function()
        elapsedSecs = elapsedSecs + 1
        local stillFlying = AA.SafeBool(true, UnitOnTaxi, "player")
        if not stillFlying then
            pcall(function() timer:Cancel() end)
            local actualMap = AA.GetMapID() or 0
            AA.Log:Info(LOG, "taxi landed (map %d)", actualMap)
            if callback then callback(true, nil, actualMap) end
        elseif elapsedSecs >= WORLD.TAXI_FLIGHT_MAX then
            pcall(function() timer:Cancel() end)
            AA.Log:Error(LOG, "taxi flight exceeded %ds without landing, giving up",
                WORLD.TAXI_FLIGHT_MAX)
            if callback then callback(false, "taxi_flight_timeout") end
        end
    end)
end

-- === DISMOUNT ============================================================
-- V1 navigation.lua:3201. A mounted interaction silently fails, so every
-- interact path above goes through this first. Routed through AA.Actions so the
-- dead/not-mounted validation lives in one place, with the raw call behind it
-- for a host where Actions failed to load.
function Nav:_ensureDismounted(callback)
    if not (AA.IsMounted and AA.IsMounted()) then
        if callback then callback() end
        return
    end
    AA.Log:Debug(LOG, "dismounting before interaction")
    if AA.Actions and AA.Actions.Dismount then
        pcall(function() AA.Actions:Dismount() end)
    else
        pcall(function()
            local H = AA.Host
            if H and type(H.Unlock) == "function" and type(H.Dismount) == "function" then
                H.Unlock(H.Dismount)
            end
        end)
    end
    C_Timer.After(0.3, function() if callback then callback() end end)
end

-- === TICK ================================================================
--
-- One frame tick. It runs the registered draw hooks and nothing else -- the
-- movement itself is driven by AA.Flight and AA.Steering, both of which own
-- their own always-on ticks already. Adding a second driver here is how a
-- character ends up with two systems steering it.
--
-- Draw rate is throttled: each shape costs real texture/line work, so rebuilding
-- the shape list at frame rate is a measurable FPS cost for no visible gain.
-- This throttles the RECORDING only. On the vector backend the recorded layer is
-- retained and replayed every frame by AA.VectorDraw's own painter, so a 15 Hz
-- rebuild still renders smoothly rather than flickering at 15 Hz.
-- Kept for the route/corridor consumers that still reference this cadence in
-- their own comments; the hook pass no longer uses it (see Nav:update).
local DRAW_HZ = 15

-- DRAW HOOKS RUN AT FRAME RATE.
--
-- Owner, 2026-08-06: "the ESP draws for nodes too, can we upadte this to 60hz,
-- the bugging lines drives me nuts."
--
-- The 15Hz throttle that used to sit here was reasoned about elsewhere in this
-- file as being safe because "the recorded layer is retained and replayed every
-- frame by AA.VectorDraw's own painter, so a 15 Hz rebuild still renders
-- smoothly rather than flickering at 15 Hz".
--
-- THAT IS TRUE ONLY FOR STATIC GEOMETRY. The gatherer's ESP draws a line FROM
-- THE PLAYER to each node, so one end of every line moves whenever the
-- character does. Replaying a retained line does not move its endpoint --
-- only rebuilding it does. At 15Hz that endpoint is up to ~66ms stale, so the
-- lines lag and snap behind the camera while flying, which is exactly the
-- "bugging lines" being described. For player-anchored shapes, replay is not a
-- substitute for recompute.
--
-- CORRECTION TO MY OWN FIRST ATTEMPT AT THIS: I initially kept the throttle,
-- describing it as protecting a separate nav-route rebuild. There is no such
-- rebuild here. DRAW_HZ only ever gated this one hook pass -- update() did
-- nothing else -- so keeping it would have left a dead branch guarding
-- nothing, justified by a comment that was not true. The route corridor is
-- drawn by travel.lua's own driver, and the route overlay by its own, both of
-- which keep their throttles for the static-geometry reason above.
function Nav:update(elapsed)
    self:_runDrawHooks()
end

-- The hook pass, lifted out of update() so it can run on its own cadence.
-- Behaviour is unchanged: clear once, let every hook add its shapes back into
-- the same pass, and leave the pool completely alone when nothing is
-- registered (which is what lets another consumer own the overlay).
function Nav:_runDrawHooks()
    refreshBackend()
    if not Draw.backend then return end

    local any = false
    for _ in pairs(self._drawHooks) do any = true break end
    if not any then return end

    -- BRACKET BOTH LIBRARIES. A hook may draw geometry through one and text
    -- through the other in the same pass; Begin resets a pool's high-water mark
    -- and Finish hides whatever was not claimed, so a library left unbracketed
    -- never releases last frame's objects.
    --
    -- BUILT BY APPEND, NOT AS A LITERAL. `{ (vectorLib()), (textureLib()) }`
    -- puts nil at index 1 whenever AA.VectorDraw is absent or not Available,
    -- and ipairs STOPS at the first hole -- so WorldDraw was never bracketed at
    -- all. Begin is the only thing that resets texUsed/lineUsed/textUsed, and
    -- takeTexture/takeLine/takeText create a brand-new CreateTexture/CreateLine
    -- /CreateFrame whenever the pool slot is nil, so with the counters only ever
    -- rising every shape of every frame allocated a new frame object that was
    -- never hidden or reused -- thousands per second with the ESP hook running.
    local libs = {}
    local vlib = vectorLib()
    if vlib then libs[#libs + 1] = vlib end
    local tlib = textureLib()
    if tlib then libs[#libs + 1] = tlib end
    Draw.clear()
    for _, lib in ipairs(libs) do
        pcall(function() if lib.Begin then lib:Begin(DRAW_POOL) end end)
    end
    for name, fn in pairs(self._drawHooks) do
        local ok, err = pcall(fn)
        if not ok then
            AA.Log:Debug(LOG, "draw hook %s threw: %s", tostring(name), tostring(err))
        end
    end
    for _, lib in ipairs(libs) do
        pcall(function() if lib.Finish then lib:Finish(DRAW_POOL) end end)
    end
end

-- === BUILT-IN PATH VISUALISER ============================================
--
-- Draw the active AANav route so the nodes the bot is heading to are VISIBLE --
-- previously nothing registered a draw hook for travel, so the pool was empty
-- and the path was invisible even while navigation was active. Reads the live
-- waypoint list off AA.Travel:Path() (world x/y/z, stamped with .i order),
-- markers each node + a line between them. Gated by nav.draw_path (default on);
-- draws nothing when there is no active route, so it is free when idle.

-- Path visualiser colours. FILE LOCALS: drawActivePath runs every frame and
-- these are constants -- rebuilding two tables per frame (plus two more per
-- waypoint via the old wrapped pcalls) is the per-frame-rebuild class the
-- gatherer measured as the dominant cost of the whole ESP pass.
local PATH_NODE_COLOR = { 0.2, 1.0, 0.3, 1.0 }   -- green
local PATH_LINE_COLOR = { 0.2, 1.0, 0.3, 0.6 }

-- === THE ROUTE IS A RIBBON NOW (AA.MeshDraw) =============================
--
-- Owner, 2026-10-10, of the sample ribbon: "perfect, can we now replace
-- existing nav draws with this for both classic AND retail".
--
-- The route used to be a marker and a line per waypoint, rebuilt here every
-- frame. It is now ONE AA.MeshDraw path that this function only has to keep
-- pointed at the right waypoints:
--
--   * The path is told where the character is (`at`), so it trims what has
--     been walked, fades in at the feet and stops redrawing altogether while
--     the character and the camera are still. None of that is done here.
--   * It is handed new points only when the ROUTE changes -- a different
--     waypoint list, a longer one (a new batch), or Steering moving on to the
--     next waypoint. A frame where nothing changed costs four comparisons.
--   * How it looks is Settings > Draws > Path (draw.path.*), the same settings
--     as every other path the library draws. nav.draw_path is still the
--     switch for whether the route is drawn at all.
--
-- THE OLD DRAWING IS STILL BELOW, as what runs when the library cannot draw on
-- this client (no AA.MeshDraw, or AddPath answers nil because the client lacks
-- Texture:SetVertexOffset). That is the only thing the three old keys
-- (nav.draw_path_circles, _line, _circle_size) still govern.
local ribbon                              -- the AA.MeshDraw path handle
local ribbonFor = {}                      -- what it was last given: path, n, start, last
local ribbonPts = {}                      -- scratch: the points handed over
local ribbonMe = { x = 0, y = 0, z = 0 }  -- scratch: the character, as a first point

local function ribbonAt()
    local pos = AA.Host.ObjectPosition
    if type(pos) ~= "function" then return nil end
    local ok, x, y, z = pcall(pos, "player")
    if ok then return x, y, z end
end

local function ribbonDrop()
    if ribbon then
        pcall(function() ribbon:Remove() end)
        ribbon = nil
    end
    ribbonFor.path = nil
end

-- true = the ribbon is showing this route; false = it cannot, use the old drawing.
local function ribbonShow(path, from)
    local MD = AA.MeshDraw
    if not (MD and MD.AddPath) then return false end
    -- Somebody cleared every shape (/aamesh off, MeshDraw:Clear()): ours went too.
    if ribbon and ribbon.ribbon._removed then ribbon = nil; ribbonFor.path = nil end

    local n = #path
    -- `from` is the waypoint being walked TO, so the leg under the character's
    -- feet starts at the one before it.
    local start = (from > 1) and (from - 1) or 1
    local last = path[n]
    if ribbon and ribbonFor.path == path and ribbonFor.n == n
       and ribbonFor.start == start and ribbonFor.last == last then
        return true
    end

    local k = 0
    for i = start, n do
        local p = path[i]
        if type(p) == "table" and p.x and p.y and p.z then
            k = k + 1
            ribbonPts[k] = p
        end
    end
    for i = k + 1, #ribbonPts do ribbonPts[i] = nil end
    if k == 1 then
        -- One waypoint left and nothing before it: draw from the character.
        local x, y, z = ribbonAt()
        if not (x and y and z) then ribbonDrop(); return true end
        ribbonMe.x, ribbonMe.y, ribbonMe.z = x, y, z
        ribbonPts[2] = ribbonPts[1]
        ribbonPts[1] = ribbonMe
        k = 2
    end
    if k < 2 then ribbonDrop(); return true end

    if ribbon then
        ribbon:SetPoints(ribbonPts)
    else
        ribbon = MD:AddPath(ribbonPts, { at = ribbonAt, tag = "nav:route" })
        if not ribbon then return false end
    end
    ribbonFor.path, ribbonFor.n, ribbonFor.start, ribbonFor.last = path, n, start, last
    return true
end

-- Is the route being drawn as a ribbon right now? AA.Travel asks, so that its
-- own corridor drawing does not go down on top of it.
function Nav:RouteIsRibbon() return ribbon ~= nil end

local function drawActivePath()
    local cfgGet = AA.Config and function(k, d) return AA.Config:Get(k, d) end
        or function(_, d) return d end
    if cfgGet("nav.draw_path", true) == false then ribbonDrop(); return end

    -- === DRAW WHAT IS LEFT, NOT WHAT WAS WALKED =========================
    --
    -- Owner, 2026-09-25: "nodes are not disapearing again after being walked".
    --
    -- This drew the WHOLE of AA.Travel:Path() every frame -- including every
    -- waypoint already consumed -- so the trail behind the character stayed
    -- lit for the life of the route and the overlay read as stuck.
    --
    -- Steering is the thing that actually knows where we are in the corridor:
    -- _points is the list being followed and _index the one being walked to.
    -- Preferred for exactly that reason; Travel:Path() stays the fallback for
    -- when Steering is not the active driver (flight legs, click-to-move
    -- recovery), where drawing the whole plan is still the honest picture.
    local path, from = nil, 1
    local S = AA.Steering
    if S and S.IsActive and S:IsActive() and type(S._points) == "table" and #S._points > 0 then
        path, from = S._points, math.max(1, tonumber(S._index) or 1)
    else
        path = AA.Travel and AA.Travel.Path and AA.Travel:Path()
    end
    if type(path) ~= "table" or #path == 0 then ribbonDrop(); return end

    if ribbonShow(path, from) then return end

    -- THE OLD DRAWING, for a client the library cannot draw on.
    local showCircles = cfgGet("nav.draw_path_circles", true) ~= false
    local showLine    = cfgGet("nav.draw_path_line", true) ~= false
    if not (showCircles or showLine) then return end
    local radius = tonumber(cfgGet("nav.draw_path_circle_size", 0.6)) or 0.6

    -- NODE/LINE are FILE LOCALS (above), not rebuilt here: this runs every
    -- frame and both are constants. Same reason the pcalls below take the
    -- argument form rather than wrapping a closure -- a closure with upvalues
    -- allocates on every evaluation in PUC-Lua 5.1, and this loop evaluates two
    -- of them per waypoint per frame.
    local prev
    for i = from, #path do
        local p = path[i]
        if type(p) == "table" and p.x and p.y and p.z then
            if showCircles then pcall(Draw.marker, p, radius, PATH_NODE_COLOR) end
            if showLine and prev then pcall(Draw.line, prev, p, PATH_LINE_COLOR, 3) end
            prev = p
        end
    end
end
Nav:AddDrawHook("aa_active_path", drawActivePath)

local _ticker = CreateFrame("Frame")
_ticker:SetScript("OnUpdate", function(_, elapsed)
    local ok, err = pcall(function() Nav:update(elapsed) end)
    if not ok then
        -- The handler must not be able to throw: it runs every frame.
        local L = AA and AA.Log
        if L then pcall(L.Debug, L, LOG, "update threw: %s", tostring(err)) end
    end
end)

AA.Navigation = Nav
return Nav
