-- aa/scripts/route-recorder/grindcentre.lua -- a GRINDING route's radius zones.
--
-- Owner, 2026-11-07: "the grindfromcetre.. can we add that into the route
-- recorder lol? for grinding only of course". Then 2026-11-09: "can we keep
-- radius farm but make the lower UI the same as Looped route so we can set
-- MULTIPLE radius zones".
--
-- A Grinding route (WoW: Forever) has a STYLE, picked under Route is for:
--   Radius Farm  ("Farms all mobs in X radius.") -- a LIST OF RADIUS ZONES. Each
--                zone is a centre (x, y, z) and a radius in yards, with an
--                optional label. The list is edited with the recorder's own
--                waypoint table -- the same rows, Add my position, Up / Dn,
--                Here, X, Undo and Draw on map a Looped Route uses -- where each
--                row is a zone, with a radius box and a label box in place of the
--                nudge buttons. Record stays greyed: a zone is placed, not traced.
--   Looped Route ("Point to point forming a loop.") -- the NORMAL recorder; the
--                grinder walks the points as a loop.
-- It is the route file's `-- @grindstyle radius|loop` header (routes.lua).
--
-- THE ZONES ARE THE POINTS. On a Radius Farm RR.points IS the zone list: a point
-- is { x, y, z, r = radius, label = text } (recorder.lua keeps .r / .label
-- through every edit and through Undo). A point with no .r takes the route's
-- "New zone radius" (stamped on when it is added, and at Save). Switching style
-- keeps the points either way: a trail becomes zones, zones become a trail.
--
-- ROUTE-WIDE ARGUMENTS (RR.grindDraft): the new-zone radius, walk back to the
-- centre (or wait anywhere inside), how close counts as back, and how long a
-- zone may sit empty before the grinder moves on (multi-zone only).
--
-- THE FILE (aa/systems/routes.lua): one `@grindzone x, y, z, R | label` line per
-- zone, plus zone 1 as `@grindcentre` / `@grindradius` so a build from before
-- zones reads a valid one-centre farm, and `@grindreturn` / `@grindarrive` /
-- `@grindmoveon`. The route's points are the zone centres. An older file (one
-- centre, no @grindzone) loads as ONE zone; a route saved before the headers
-- keeps its profile row grinding.route_centres[key], read as one zone and moved
-- into the file on the next save.
--
-- THE GRINDER IS NOT HERE: aa/systems/grind_mode.lua farms zone 1 with the
-- one-centre rules of aa/systems/grind_centre.lua and moves to the next zone
-- when the current one has sat empty for the move-on time (its header).
--
-- WoW: Forever only. Loaded behind the classic gate in script.lua; on retail
-- RR.GrindCentre is nil and the recorder's hooks find nothing to call. Every
-- method also tests the flavour.
local Host, AA = ...

local RR = AA.RouteRecorder

local G = {}
RR.GrindCentre = G
RR.GrindArea = G

local HOOK = "route_recorder_grind_area"
local DEFAULT_ARRIVE = 6                 -- = AA.Grind.cfg.ARRIVE_YD
local LABEL_MAX = 40                     -- = AA.Routes.GRIND_ZONE_LABEL_MAX

local function forever()
    local ok, v = pcall(function()
        local F = AA.Flavour
        return F and F.IsClassic and F:IsClassic()
    end)
    return ok and v == true
end
G.IsForever = forever

-- The limits are the grinder's own (AA.Grind.AREA); these are the same numbers
-- for the case it is not loaded yet.
local function area()
    local A = AA.Grind and AA.Grind.AREA
    return A or { RADIUS_MIN = 5, RADIUS_MAX = 300, RADIUS_DEFAULT = 40,
                  PRESETS = { 20, 40, 80, 150 }, ARRIVE_MIN = 3, ARRIVE_MAX = 20,
                  MOVEON_MIN = 5, MOVEON_MAX = 600, MOVEON_DEFAULT = 30 }
end
G.Area = area

local function round(v) return math.floor((tonumber(v) or 0) + 0.5) end

local function finiteNum(v)
    v = tonumber(v)
    return v ~= nil and v == v and v ~= math.huge and v ~= -math.huge
end

-- ============================================================ pure helpers

-- A typed radius -> a whole number inside the range, or nil (not a number:
-- refused, never guessed). Same for the arrive distance and the move-on time.
function G.ClampRadius(v)
    if not finiteNum(v) then return nil end
    local A = area()
    return math.max(A.RADIUS_MIN, math.min(A.RADIUS_MAX, round(v)))
end

function G.ClampArrive(v)
    if not finiteNum(v) then return nil end
    local A = area()
    return math.max(A.ARRIVE_MIN, math.min(A.ARRIVE_MAX, round(v)))
end

function G.ClampMoveOn(v)
    if not finiteNum(v) then return nil end
    local A = area()
    return math.max(A.MOVEON_MIN, math.min(A.MOVEON_MAX, round(v)))
end

-- A typed no-go radius -> a whole number 5..60, or nil.
function G.ClampBlacklistRadius(v)
    if not finiteNum(v) then return nil end
    local R = AA.Routes
    local lo, hi = R and R.BLACKLIST_MIN or 5, R and R.BLACKLIST_MAX or 60
    return math.max(lo, math.min(hi, round(v)))
end
G.BLACKLIST_RADIUS_DEFAULT = 20

-- A label typed into a zone row -> one line of printable ASCII, or nil.
function G.CleanLabel(s)
    if s == nil then return nil end
    s = tostring(s):gsub("[\r\n\t]", " "):gsub("[^\32-\126]", "?"):gsub("|", "/")
    s = s:gsub("^%s+", ""):gsub("%s+$", "")
    if #s > LABEL_MAX then s = s:sub(1, LABEL_MAX) end
    if s == "" then return nil end
    return s
end

-- One coordinate for a readout. Not a number -> "--".
function G.CoordText(v)
    v = tonumber(v)
    if not v then return "--" end
    return ("%.1f"):format(v)
end

-- ---- the words that explain the flow (all plain text; the tests read them)

G.STEP_TEXT = {
    "Route is for: Grinding",
    "Stand in a spot and press Add my position (one row per zone)",
    "Set each zone's radius (and a label if you like)",
    "Name it and press Save",
}
G.STEP_TEXT_LOOP = {
    "Route is for: Grinding",
    "Pick Looped Route",
    "Record or add points around the loop (at least 3)",
    "Name it and press Save",
}
G.LOOP_MIN_POINTS = 3
G.STYLE_LABEL = { radius = "Radius Farm", loop = "Looped Route" }
-- The first sentence of each tip is the owner's wording, verbatim.
G.STYLE_TIP = {
    radius = "Farms all mobs in X radius. Add one or more zones (a centre and a radius each): the bot "
        .. "fights everything inside the zone it is in, waits at its centre for respawns, and moves on "
        .. "to the next zone when the current one stays empty.",
    loop = "Point to point forming a loop. The bot walks the points you record, over and over, "
        .. "and fights what it meets on the way.",
}
G.LOOP_TIP = "The last point connects back to the first so the route repeats."
G.HINT_RADIUS = "Radius Farm: a list of radius zones, farmed one at a time - add a row per zone below."
G.HINT_LOOP = "Looped Route: record or add points around the loop; the bot walks them and fights on the way."
G.HINT_GRINDING = G.HINT_RADIUS
G.RECORD_TIP = "A Radius Farm is a list of zones, not a trail - stand in a zone and press Add my position "
    .. "(or Draw on map). Pick Looped Route under Grind style (or switch Route is for) to record a trail."
G.EMPTY_ZONES = "No zones yet -- stand in the middle of one and press Add my position, or Draw on map."
G.RADIUS_TIP = "How far from this zone's centre the bot will pull, in yards. Measured in 3D, so a mob "
    .. "on a cliff far above does not count."
G.LABEL_TIP = "A name for this zone (optional), shown in the world and the status line."
G.NEWRADIUS_TIP = "The radius a new zone starts with. Each zone's own radius is in its row."
G.BLACKADD_TIP = "Adds a no-go zone at your position: a place the bot will not go into or fight in. "
    .. "Works on a Radius Farm and a Looped Route."
G.BLACKNEW_TIP = "The radius a new no-go zone starts with, in yards (5 to 60). Each zone's own radius is in its row."
G.BLACKRADIUS_TIP = "How far from this spot the bot will refuse to go or fight, in yards (5 to 60)."
G.BLACKLABEL_TIP = "A name for this no-go zone (optional), shown in the world."
G.BACK_TIP = "On: with nothing left to fight the bot walks back to the zone's centre and waits there "
    .. "for respawns. Off: it waits wherever it stands, as long as that is inside the zone."
G.ARRIVE_TIP = "How close to a zone's centre the bot has to get before it stops walking back."
G.MOVEON_TIP = "With more than one zone: how long the bot waits at a zone's centre with nothing to "
    .. "fight before it walks to the next zone. One zone never moves on."

function G.StepText(style)
    return style == "loop" and G.STEP_TEXT_LOOP or G.STEP_TEXT
end

-- "Radius Farm - 60 yd" / "Radius Farm - 3 zones" / "Looped Route - 12 points"
-- for a Grinding route, else nil (the caller keeps its "(N)" point count).
-- r = an AA.Routes:List row. Retail never parses the grind headers, so
-- r.meta.grindstyle is nil there and nothing changes.
function G.CountText(r)
    local m = type(r) == "table" and type(r.meta) == "table" and r.meta or nil
    if not m then return nil end
    if m.grindstyle == "radius" then
        local zs = type(m.grindzones) == "table" and #m.grindzones or 0
        if zs > 1 then return ("Radius Farm - %d zones"):format(zs) end
        local g = m.grind
        if type(g) ~= "table" or not finiteNum(g.radius) then return nil end
        return ("Radius Farm - %d yd"):format(round(g.radius))
    elseif m.grindstyle == "loop" then
        local n = tonumber(r.points)
        if not n then return nil end
        return ("Looped Route - %d %s"):format(n, n == 1 and "point" or "points")
    end
    return nil
end

-- ============================================================ model

-- A Grinding route on Forever, whatever its style (the Grind style selector shows).
function RR:IsGrindingRoute()
    return forever() and type(self.meta) == "table" and self.meta.purpose == "grinding"
end

-- "radius" | "loop" on a Grinding route (Forever), else nil. A route with no
-- style yet (a fresh one) is a Radius Farm; a LOADED route has its style from
-- the file (routes.lua resolves the legacy cases).
function RR:GrindStyle()
    if not self:IsGrindingRoute() then return nil end
    return self.meta.grindstyle == "loop" and "loop" or "radius"
end

-- A Grinding route that is a RADIUS FARM: the points are zones, the rows show a
-- radius and a label, the rings draw, and Record is greyed. A Looped Route is
-- NOT one -- it is the normal recorder.
function RR:CanGrindCentre()
    return self:GrindStyle() == "radius"
end
RR.IsCentreRoute = RR.CanGrindCentre
RR.IsZoneRoute = RR.CanGrindCentre

-- Pick the style. Nothing is destroyed: the points stay (a trail becomes zones,
-- zones become a trail). A Looped Route chosen on a fresh route starts with Loop ON.
function RR:SetGrindStyle(style)
    if not self:IsGrindingRoute() then
        return false, "the grind style is for Grinding routes only (set 'Route is for' to Grinding)"
    end
    if style ~= "radius" and style ~= "loop" then return false, "unknown grind style" end
    if self.meta.grindstyle == style then return true end
    local fresh = self.key == nil and #self.points == 0
    self.meta.grindstyle = style
    if style == "loop" and fresh then self.meta.loop = true end
    if style == "radius" and self.recording then self:StopRecording() end
    self.dirty = true
    self:_changed("grindstyle")
    return true
end

-- { radius (for a new zone), back, arrive, moveon }: the route-wide arguments.
function RR:GetGrindArgs()
    local c = self.grindDraft or {}
    local A = area()
    return {
        radius = G.ClampRadius(c.radius) or A.RADIUS_DEFAULT,
        back = c.back ~= false,
        arrive = G.ClampArrive(c.arrive) or DEFAULT_ARRIVE,
        moveon = G.ClampMoveOn(c.moveon) or A.MOVEON_DEFAULT,
        blackradius = G.ClampBlacklistRadius(c.blackradius) or G.BLACKLIST_RADIUS_DEFAULT,
    }
end

-- One route-wide argument: "radius" (the new-zone radius; not saved, so the
-- route is not dirtied) | "back" | "arrive" | "moveon" (saved with the route).
function RR:SetGrindArg(name, value)
    if name == "blackradius" then
        if not self:IsGrindingRoute() then return false, "not a Grinding route" end
        local b = G.ClampBlacklistRadius(value)
        if not b then return false, "the radius must be a number" end
        local a = self:GetGrindArgs()
        a.blackradius = b
        self.grindDraft = a
        self:_changed("grindarg")
        return true
    end
    if not self:CanGrindCentre() then return false, "not a Radius Farm" end
    local args = self:GetGrindArgs()
    if name == "radius" then
        local r = G.ClampRadius(value)
        if not r then return false, "the radius must be a number" end
        args.radius = r
    elseif name == "arrive" then
        local a = G.ClampArrive(value)
        if not a then return false, "that must be a number" end
        args.arrive = a
    elseif name == "moveon" then
        local m = G.ClampMoveOn(value)
        if not m then return false, "that must be a number of seconds" end
        args.moveon = m
    elseif name == "back" then
        args.back = value ~= false
    else
        return false, "unknown argument"
    end
    self.grindDraft = args
    if name ~= "radius" then self.dirty = true end
    self:_changed("grindarg")
    return true
end

-- recorder.lua's AddPoint hook: a new zone takes the new-zone radius.
function RR:StampZone(p)
    if type(p) == "table" and p.r == nil and self:CanGrindCentre() then p.r = self:GetGrindArgs().radius end
end

-- Zone i's radius: its own, else the new-zone radius. nil when there is no zone i.
function RR:ZoneRadius(i)
    local p = self.points[i]
    if type(p) ~= "table" then return nil end
    return G.ClampRadius(p.r) or self:GetGrindArgs().radius
end

-- Typed into a row. -> true | false, reason.
function RR:SetZoneRadius(i, value)
    if not self:CanGrindCentre() then return false, "not a Radius Farm" end
    local p = self.points[i]
    if type(p) ~= "table" then return false, "no such zone" end
    local r = G.ClampRadius(value)
    if not r then return false, "the radius must be a number" end
    if p.r == r then return true end
    self:_snapshot()
    p.r = r
    self.dirty = true
    self:_changed("edit")
    return true
end

function RR:SetZoneLabel(i, text)
    if not self:CanGrindCentre() then return false, "not a Radius Farm" end
    local p = self.points[i]
    if type(p) ~= "table" then return false, "no such zone" end
    local l = G.CleanLabel(text)
    if p.label == l then return true end
    self:_snapshot()
    p.label = l
    self.dirty = true
    self:_changed("edit")
    return true
end

-- -> { { x, y, z, radius, label }, ... } (zone order) | nil when not a Radius Farm.
function RR:GetGrindZones()
    if not self:CanGrindCentre() then return nil end
    local out = {}
    for i, p in ipairs(self.points) do
        local x, y = tonumber(p[1]), tonumber(p[2])
        if x and y then
            out[#out + 1] = { x = x, y = y, z = tonumber(p[3]) or 0, radius = self:ZoneRadius(i), label = p.label }
        end
    end
    return out
end

-- ---- blacklist (no-go) zones: a list on the recorder, for either grind style.

-- -> { { x, y, z, radius, label }, ... } (a copy; edit through the methods).
function RR:GetBlacklist()
    local out = {}
    for i, b in ipairs(self.blacklist or {}) do
        out[i] = { x = b.x, y = b.y, z = b.z, radius = b.radius, label = b.label }
    end
    return out
end

function RR:_addBlacklistAt(x, y, z, label, what)
    if not self:IsGrindingRoute() then return false, "not a Grinding route" end
    if not finiteNum(x) or not finiteNum(y) then return false, what .. " is unreadable" end
    self:_snapshot()
    self.blacklist = self.blacklist or {}
    self.blacklist[#self.blacklist + 1] = { x = x, y = y, z = tonumber(z) or 0,
        radius = self:GetGrindArgs().blackradius, label = label }
    self.dirty = true
    self:_changed("edit")
    return true
end

function RR:AddBlacklistCurrent()
    local x, y, z = RR.PlayerPosition()
    return self:_addBlacklistAt(x, y, z, nil, "your position")
end

-- A zone centred on the targeted unit, named after it. The row is
-- AA.NpcCapture.FromTarget's (the object manager's position for the target).
function RR:AddBlacklistTarget()
    local C = AA.NpcCapture
    if not (C and C.FromTarget) then return false, "AA.NpcCapture is not loaded" end
    local row, why = C.FromTarget()
    if not row then return false, why or "could not read the target" end
    return self:_addBlacklistAt(tonumber(row.x), tonumber(row.y), tonumber(row.z),
        G.CleanLabel(row.n), "the target's position")
end

function RR:SetBlacklistRadius(i, value)
    local b = self.blacklist and self.blacklist[i]
    if not b then return false, "no such zone" end
    local r = G.ClampBlacklistRadius(value)
    if not r then return false, "the radius must be a number" end
    if b.radius == r then return true end
    self:_snapshot()
    b.radius = r
    self.dirty = true
    self:_changed("edit")
    return true
end

function RR:SetBlacklistLabel(i, text)
    local b = self.blacklist and self.blacklist[i]
    if not b then return false, "no such zone" end
    local l = G.CleanLabel(text)
    if b.label == l then return true end
    self:_snapshot()
    b.label = l
    self.dirty = true
    self:_changed("edit")
    return true
end

function RR:RemoveBlacklist(i)
    if not (self.blacklist and self.blacklist[i]) then return false, "no such zone" end
    self:_snapshot()
    table.remove(self.blacklist, i)
    self.dirty = true
    self:_changed("edit")
    return true
end

-- Zone 1 with the route-wide back / arrive (what a one-centre reader wants), or nil.
function RR:GetGrindCentre()
    local zs = self:GetGrindZones()
    local z = zs and zs[1]
    if not z then return nil end
    local a = self:GetGrindArgs()
    return { x = z.x, y = z.y, z = z.z, radius = z.radius, back = a.back, arrive = a.arrive }
end

-- The four steps and whether each is done, from the recorder's own state (no
-- stored flags). -> { { n, text, done }, ... }.
function RR:GrindSteps()
    local style = self:GrindStyle() or "radius"
    local saved = self.key ~= nil and not self.dirty
    local done
    if style == "loop" then
        done = { true, true, #self.points >= G.LOOP_MIN_POINTS, saved }
    else
        local n = #self.points
        local radii = n > 0
        for _, p in ipairs(self.points) do
            if p.r ~= nil and not finiteNum(p.r) then radii = false end
        end
        done = { self:IsGrindingRoute(), n > 0, radii, saved }
    end
    local text = G.StepText(style)
    local out = {}
    for i = 1, 4 do out[i] = { n = i, text = text[i], done = done[i] and true or false } end
    return out
end

-- The line under the Grind style selector: only on Forever with Grinding picked.
function RR:GrindHint()
    local style = self:GrindStyle()
    if not style then return nil end
    return style == "loop" and G.HINT_LOOP or G.HINT_RADIUS
end

-- Why Record is greyed, or nil when it is available (and always nil off Forever).
function RR:RecordBlockedReason()
    if not self:CanGrindCentre() then return nil end
    return G.RECORD_TIP
end

-- Save hook (recorder.lua). Radius Farm: the zones go into the file headers and
-- their centres are the route's points (no zone: refused). Looped Route: the
-- route's own points as usual, at least 2 (what the grinder needs). Either way
-- the file is told the style.
-- -> points | nil, reason (nil, nil = save the route's own points, as before).
function RR:GrindCentrePoints()
    local style = self:GrindStyle()
    if not style then return nil end
    if style == "loop" then
        if #self.points < 2 then
            return nil, "A Looped Route needs at least 2 points (3 or more make a proper loop)."
        end
        self.meta.grindstyle = "loop"
        self.meta.grind, self.meta.grindzones, self.meta.grindmoveon = nil, nil, nil
        self.meta.grindblacklist = self:GetBlacklist()
        return nil
    end
    local zones = self:GetGrindZones() or {}
    if #zones == 0 then return nil, "Add a zone first: stand in it and press Add my position." end
    local a = self:GetGrindArgs()
    local pts = {}
    for i, p in ipairs(self.points) do
        if p.r == nil then p.r = zones[i] and zones[i].radius or a.radius end   -- saved as shown
    end
    for i, z in ipairs(zones) do pts[i] = { z.x, z.y, z.z } end
    self.meta.grindstyle = "radius"
    self.meta.grindzones = zones
    self.meta.grind = { x = zones[1].x, y = zones[1].y, z = zones[1].z, radius = zones[1].radius,
                        back = a.back, arrive = a.arrive }
    self.meta.grindmoveon = a.moveon
    self.meta.grindblacklist = self:GetBlacklist()
    return pts
end

-- Called by recorder.lua after a successful Save (nil on retail): the zones are
-- in the file now, so the old profile row is dropped (the migration), and the
-- in-memory copies made for Serialize go (the points are the model).
function RR:GrindCentreSaved(key)
    self.meta.grind, self.meta.grindzones, self.meta.grindmoveon = nil, nil, nil
    self.meta.grindblacklist = nil
    local A = AA.Grind
    if A and A.ClearRouteCentre and forever() then A.ClearRouteCentre(key) end
end

-- After Load: the file's zones become the points (a one-centre file, or the old
-- profile row, is one zone), and the route-wide arguments come back.
function RR:GrindCentreLoaded(key)
    local zones, g, moveon = self.meta.grindzones, self.meta.grind, self.meta.grindmoveon
    self.meta.grind, self.meta.grindzones, self.meta.grindmoveon = nil, nil, nil
    self.grindDraft = nil
    -- the no-go zones: the recorder's list is the model, the meta copy goes
    local black = self.meta.grindblacklist
    self.meta.grindblacklist = nil
    self.blacklist = {}
    if forever() and self.meta.purpose == "grinding" and type(black) == "table" then
        for _, b in ipairs(black) do
            local r = G.ClampBlacklistRadius(b.radius)
            if finiteNum(tonumber(b.x)) and finiteNum(tonumber(b.y)) and r then
                self.blacklist[#self.blacklist + 1] = { x = tonumber(b.x), y = tonumber(b.y), z = tonumber(b.z) or 0,
                                                        radius = r, label = G.CleanLabel(b.label) }
            end
        end
    end
    if not forever() or self.meta.purpose ~= "grinding" then return end
    local A = AA.Grind
    -- The profile row (a route saved before the headers) means Radius Farm; a file
    -- that names its style, loop included, is not overruled by it.
    if not g and not self.meta.grindstyleExplicit and A and A.GetLegacyCentre then
        g = A.GetLegacyCentre(key)
        if g then self.meta.grindstyle = "radius"; zones = nil end
    end
    if self.meta.grindstyle ~= "radius" then return end
    if not (type(zones) == "table" and #zones > 0) and type(g) == "table" then zones = { g } end
    if type(zones) == "table" and #zones > 0 then
        local pts = {}
        for _, z in ipairs(zones) do
            pts[#pts + 1] = { tonumber(z.x) or 0, tonumber(z.y) or 0, tonumber(z.z) or 0,
                              r = G.ClampRadius(z.radius), label = G.CleanLabel(z.label) }
        end
        self.points = pts
    end
    self.grindDraft = {
        radius = zones and zones[1] and G.ClampRadius(zones[1].radius) or nil,
        back = not (type(g) == "table" and g.back == false),
        arrive = type(g) == "table" and g.arrive or nil,
        moveon = moveon,
    }
end

-- ============================================================ the rings in the world
--
-- Drawn on AA.Navigation's draw pass (the hook Route Recorder's waypoints and the
-- aggro rings use): Draw.ring is one texture and honours Settings > Travel >
-- Route Drawing's backend; the line fallback is what Aggro uses when a ring is
-- partly off screen. Nothing is drawn unless the window is open, the route is a
-- Radius Farm with a zone, and "Show in world" is on. recorder.lua draws the
-- zone centres and the order line; this draws each near zone's ring (the
-- selected one thick, with its walk-back ring) and its label.

local SEG = 48
local CS, SN = {}, {}
for k = 1, SEG do
    local t = 2 * math.pi * (k - 1) / SEG
    CS[k], SN[k] = math.cos(t), math.sin(t)
end
local NEAR_YD = 150                      -- a ring is drawn when you are this close to its edge
local COL_RING  = { 1.0, 0.82, 0.0, 0.9 }
local COL_DIM   = { 1.0, 0.82, 0.0, 0.5 }
local COL_ARR   = { 1.0, 0.82, 0.0, 0.4 }
local COL_BLACK = { 1, 0.15, 0.15, 0.9 }
local COL_TEXT  = { 1.0, 1.0, 1.0, 1.0 }
local A_, B_, P_ = { x = 0, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }

function G:ShouldDraw()
    if not RR.windowShown then return false end
    if RR.showDraw == false then return false end
    if RR:IsGrindingRoute() and #(RR.blacklist or {}) > 0 then return true end
    if not RR:CanGrindCentre() then return false end
    return #RR.points > 0
end

local function drawRing(D, c, r, color, thick)
    P_.x, P_.y, P_.z = c.x, c.y, c.z
    local drew, why
    if D.ring then drew, why = D.ring(P_, r, color, thick) end
    if drew == true or why == "hidden" or not D.line then return end
    A_.z, B_.z = c.z, c.z
    for k = 1, SEG do
        local k2 = k < SEG and k + 1 or 1
        A_.x, A_.y = c.x + r * CS[k], c.y + r * SN[k]
        B_.x, B_.y = c.x + r * CS[k2], c.y + r * SN[k2]
        D.line(A_, B_, color, thick and 3 or 2)
    end
end

-- "Zone 2 - 60 yd  Boar field"
function G.ZoneText(i, z)
    local s = ("Zone %d - %d yd"):format(i, round(z.radius))
    if z.label then s = s .. "  " .. z.label end
    return s
end

function G:Draw()
    if not self:ShouldDraw() then return end
    local Nv = AA.Navigation
    local D = Nv and Nv.Draw
    if not D then return end
    local zones = RR:GetGrindZones() or {}
    local args = RR:GetGrindArgs()
    local px, py = RR.PlayerPosition()
    for _, b in ipairs(RR.blacklist or {}) do
        local far = px and py and ((px - b.x) ^ 2 + (py - b.y) ^ 2) > (b.radius + NEAR_YD) ^ 2
        if not far then
            drawRing(D, b, b.radius, COL_BLACK, false)
            if D.text then
                P_.x, P_.y, P_.z = b.x, b.y, b.z + 2
                D.text(P_, b.label and ("No-go - " .. b.label) or "No-go", COL_BLACK)
            end
        end
    end
    for i, z in ipairs(zones) do
        local far = px and py and ((px - z.x) ^ 2 + (py - z.y) ^ 2) > (z.radius + NEAR_YD) ^ 2
        local sel = (i == RR.selected) or (#zones == 1)
        if not far or i == RR.selected then
            drawRing(D, z, z.radius, sel and COL_RING or COL_DIM, sel)
            if sel and args.back then drawRing(D, z, args.arrive, COL_ARR, false) end
            if D.text then
                P_.x, P_.y, P_.z = z.x, z.y, z.z + 2
                D.text(P_, G.ZoneText(i, z), COL_TEXT)
            end
        end
    end
end

function G:EnsureHook()
    local Nv = AA.Navigation
    if not (Nv and Nv.AddDrawHook) then return false end
    Nv:AddDrawHook(HOOK, function() G:Draw() end)
    self._hooked = true
    return true
end
G._ensureHook = G.EnsureHook

-- RR:Shutdown calls this: with every hook gone Nav skips the pass, so the rings
-- must be unhooked too, not just hidden.
function RR:GrindCentreShutdown()
    local Nv = AA.Navigation
    if Nv and Nv.RemoveDrawHook then Nv:RemoveDrawHook(HOOK) end
    G._hooked = false
end

-- The short status on a Radius Farm's settings row: "3 zones" / "1 zone  unsaved".
function G.StatusText(n, dirty)
    n = tonumber(n) or 0
    return ("%d %s%s"):format(n, n == 1 and "zone" or "zones", dirty and "  |cffffd100unsaved|r" or "")
end

return G
