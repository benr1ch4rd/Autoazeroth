-- aa/scripts/route-recorder/recorder.lua -- the Route Recorder MODEL.
--
-- Everything the window does goes through here: record/stop, the point list and
-- every edit on it, save/load through AA.Routes. No UI code lives in this file,
-- so tools/test_route_recorder.lua runs it offline with a fake position source.
--
-- Points are { x, y, z } arrays in WORLD coordinates -- AA.Routes' on-disk shape.
-- On a Radius Farm (WoW: Forever, grindcentre.lua) each point is a radius ZONE
-- and may also carry .r (its radius, yards) and .label; every edit below keeps
-- them, so the zone list is edited exactly like a Looped Route's points.
local Host, AA = ...

AA.RouteRecorder = AA.RouteRecorder or {}
local RR = AA.RouteRecorder

local LOG = "Route Recorder"
local UNDO_MAX = 30
local TICK = 0.2                  -- s between recording samples

RR.DEFAULT_SPACING = 10           -- yd between auto-recorded points
RR.NUDGE_STEPS = { 0.5, 1, 2, 5, 10 }

-- ---------------------------------------------------------------- state

local function blankMeta()
    return { name = "", description = "", purpose = "gathering", uimap = 0, zone = "",
             zones = {}, map = 0, expansion = "Other", created = "", author = "", loop = true,
             slots = {} }
end

local function copySlots(slots)
    local out = {}
    if type(slots) ~= "table" then return out end
    for k, s in pairs(slots) do
        if type(s) == "table" then
            out[k] = { x = s.x, y = s.y, z = s.z, id = s.id, name = s.name }
        end
    end
    return out
end

function RR:New()
    self.meta = blankMeta()
    self.points = {}
    self.key = nil               -- AA.Routes key once saved / loaded
    self.selected = nil
    self.recording = false
    self.dirty = false
    self.expansionLocked = false -- the user picked an expansion by hand
    self.blacklist = {}          -- Forever: a Grinding route's no-go zones (grindcentre.lua)
    self.grindDraft = nil        -- Forever: a Radius Farm's route-wide arguments (grindcentre.lua)
    self.spacing = self.spacing or RR.DEFAULT_SPACING
    self.nudgeStep = self.nudgeStep or 1
    self._undo = {}
    self:_changed("new")
end

-- ---------------------------------------------------------------- listeners

RR._listeners = RR._listeners or {}
function RR:OnChange(fn) self._listeners[#self._listeners + 1] = fn end
function RR:ClearListeners() self._listeners = {} end
function RR:_changed(why)
    for i = 1, #self._listeners do
        local ok, err = pcall(self._listeners[i], why)
        if not ok then AA.Log:Error(LOG, "Listener error: %s", tostring(err)) end
    end
end

-- ---------------------------------------------------------------- position

-- Overridable for the offline test.
function RR.PlayerPosition()
    local x, y, z
    pcall(function() x, y, z = AA.ObjectManager:GetPlayerPosition() end)
    if type(x) == "number" and type(y) == "number" then return x, y, z or 0 end
    return nil
end

function RR.Location()
    return AA.Routes and AA.Routes.CurrentLocation() or { uimap = 0, zone = "", map = 0, expansion = "Other" }
end

local function dist3(a, b)
    local dx, dy, dz = a[1] - b[1], a[2] - b[2], (a[3] or 0) - (b[3] or 0)
    return (dx * dx + dy * dy + dz * dz) ^ 0.5
end
RR.Dist = dist3

-- ---------------------------------------------------------------- undo

local function copyPoints(pts)
    local out = {}
    for i, p in ipairs(pts) do out[i] = { p[1], p[2], p[3], r = p.r, label = p.label } end
    return out
end

function RR:_snapshot()
    local u = self._undo
    local bl = {}
    for i, b in ipairs(self.blacklist or {}) do bl[i] = { x = b.x, y = b.y, z = b.z, radius = b.radius, label = b.label } end
    u[#u + 1] = { points = copyPoints(self.points), selected = self.selected, blacklist = bl }
    if #u > UNDO_MAX then table.remove(u, 1) end
end

function RR:CanUndo() return #self._undo > 0 end

function RR:Undo()
    local s = table.remove(self._undo)
    if not s then return false end
    self.points, self.selected = s.points, s.selected
    if s.blacklist then self.blacklist = s.blacklist end
    self.dirty = true
    self:_changed("undo")
    return true
end

-- ---------------------------------------------------------------- location / zones

-- Zone meta is captured when recording starts (or on demand). The expansion
-- follows the zone unless the user chose one by hand.
function RR:CaptureLocation()
    local loc = RR.Location()
    self.meta.uimap, self.meta.zone, self.meta.map = loc.uimap or 0, loc.zone or "", loc.map or 0
    if not self.expansionLocked then self.meta.expansion = loc.expansion or "Other" end
    self:_noteZone(loc.zone)
    self.dirty = true
    self:_changed("location")
end

function RR:_noteZone(zone)
    if type(zone) ~= "string" or zone == "" then return end
    for _, z in ipairs(self.meta.zones) do if z == zone then return end end
    self.meta.zones[#self.meta.zones + 1] = zone
end

function RR:SetExpansion(name)
    self.meta.expansion = name or "Other"
    self.expansionLocked = true
    self.dirty = true
    self:_changed("meta")
end

function RR:SetMeta(field, value)
    self.meta[field] = value
    self.dirty = true
    -- A Radius Farm (WoW: Forever) is a list of zones, not a trail: no recording on.
    if self.recording and self.IsCentreRoute and self:IsCentreRoute() then self:StopRecording() end
    self:_changed("meta")
end

-- ---------------------------------------------------------------- recording

function RR:StartRecording()
    if self.recording then return end
    -- WoW: Forever only (grindcentre.lua defines IsCentreRoute; nil elsewhere).
    if self.IsCentreRoute and self:IsCentreRoute() then return end
    if (self.meta.uimap or 0) == 0 then self:CaptureLocation() end
    self.recording = true
    self:_snapshot()
    self:_appendCurrent(true)
    self:_ensureTicker()
    AA.Log:Info(LOG, "Recording started (every %s yd).", tostring(self.spacing))
    self:_changed("record")
end

function RR:StopRecording()
    if not self.recording then return end
    self.recording = false
    AA.Log:Info(LOG, "Recording stopped (%d points).", #self.points)
    self:_changed("record")
end

function RR:ToggleRecording()
    if self.recording then self:StopRecording() else self:StartRecording() end
end

-- Append the player position when `force`, or when it is at least `spacing`
-- from the last point. -> true when a point was added.
function RR:_appendCurrent(force)
    local x, y, z = RR.PlayerPosition()
    if not x then return false end
    local p = { x, y, z }
    local last = self.points[#self.points]
    if not force and last and dist3(last, p) < (tonumber(self.spacing) or RR.DEFAULT_SPACING) then
        return false
    end
    self.points[#self.points + 1] = p
    self.selected = #self.points
    self.dirty = true
    local loc = RR.Location()
    self:_noteZone(loc.zone)
    return true
end

-- One recording sample. Public so the test can drive it without a frame.
function RR:Sample()
    if not self.recording then return false end
    if self:_appendCurrent(false) then
        self:_changed("point")
        return true
    end
    return false
end

function RR:_ensureTicker()
    if self._ticker or type(CreateFrame) ~= "function" then return end
    local f = CreateFrame("Frame")
    local acc = 0
    f:SetScript("OnUpdate", function(_, elapsed)
        acc = acc + (elapsed or 0)
        if acc < TICK then return end
        acc = 0
        if RR.recording then pcall(function() RR:Sample() end) end
    end)
    self._ticker = f
    -- Drawing is NOT on this tick -- see "world draw" below. Registered here
    -- too so a recording started before OnLoad's registration still draws.
    if not self._hooked then pcall(function() RR:_ensureDrawHook() end) end
end

-- ---------------------------------------------------------------- edits

local function valid(self, i) return type(i) == "number" and self.points[i] ~= nil end

function RR:Select(i)
    if valid(self, i) then self.selected = i else self.selected = nil end
    self:_changed("select")
end

-- Add a point after the selected one (or at the end). The map-drawing path
-- (mapdraw.lua) passes a point that is NOT the player's, with the zone of the
-- map that was clicked -- so the zone is the caller's to give.
function RR:AddPoint(x, y, z, zone)
    if type(x) ~= "number" or type(y) ~= "number" then return false end
    if type(z) ~= "number" then z = 0 end
    self:_snapshot()
    local at = valid(self, self.selected) and (self.selected + 1) or (#self.points + 1)
    local p = { x, y, z }
    -- A Radius Farm zone gets the "new zone radius" (grindcentre.lua; nil elsewhere).
    if self.StampZone then pcall(self.StampZone, self, p) end
    table.insert(self.points, at, p)
    self.selected = at
    self.dirty = true
    self:_noteZone(zone)
    self:_changed("edit")
    return true
end

-- Add the player position after the selected point (or at the end).
function RR:AddCurrent()
    local x, y, z = RR.PlayerPosition()
    if not x then return false end
    return self:AddPoint(x, y, z, RR.Location().zone)
end

function RR:Remove(i)
    if not valid(self, i) then return false end
    self:_snapshot()
    table.remove(self.points, i)
    if #self.points == 0 then self.selected = nil
    elseif self.selected and self.selected > #self.points then self.selected = #self.points end
    self.dirty = true
    self:_changed("edit")
    return true
end

-- Move point i by `delta` places (clamped); "top"/"bottom" as strings.
function RR:Move(i, delta)
    if not valid(self, i) then return false end
    local n = #self.points
    local j
    if delta == "top" then j = 1
    elseif delta == "bottom" then j = n
    else j = math.max(1, math.min(n, i + (tonumber(delta) or 0))) end
    if j == i then return false end
    self:_snapshot()
    local p = table.remove(self.points, i)
    table.insert(self.points, j, p)
    self.selected = j
    self.dirty = true
    self:_changed("edit")
    return true
end

local AXIS = { x = 1, y = 2, z = 3 }
function RR:Nudge(i, axis, amount)
    local a = AXIS[axis]
    if not (valid(self, i) and a) then return false end
    self:_snapshot()
    local p = self.points[i]
    p[a] = (p[a] or 0) + (tonumber(amount) or 0)
    self.selected = i
    self.dirty = true
    self:_changed("edit")
    return true
end

-- Set one coordinate to an exact value (typed into the table).
function RR:SetCoord(i, axis, value)
    local a, v = AXIS[axis], tonumber(value)
    if not (valid(self, i) and a and v) then return false end
    self:_snapshot()
    self.points[i][a] = v
    self.dirty = true
    self:_changed("edit")
    return true
end

function RR:SetToCurrent(i)
    local x, y, z = RR.PlayerPosition()
    if not (x and valid(self, i)) then return false end
    self:_snapshot()
    local old = self.points[i]
    self.points[i] = { x, y, z, r = old.r, label = old.label }
    self.selected = i
    self.dirty = true
    self:_changed("edit")
    return true
end

function RR:Reverse()
    local n = #self.points
    if n < 2 then return false end
    self:_snapshot()
    for a = 1, math.floor(n / 2) do
        local b = n - a + 1
        self.points[a], self.points[b] = self.points[b], self.points[a]
    end
    if self.selected then self.selected = n - self.selected + 1 end
    self.dirty = true
    self:_changed("edit")
    return true
end

-- Rotate the list so the point nearest the player is first (order preserved).
function RR:StartAtNearest()
    local x, y, z = RR.PlayerPosition()
    local n = #self.points
    if not x or n < 2 then return false end
    local me, best, bestD = { x, y, z }, 1, nil
    for i, p in ipairs(self.points) do
        local d = dist3(p, me)
        if not bestD or d < bestD then best, bestD = i, d end
    end
    if best == 1 then return false end
    self:_snapshot()
    local out = {}
    for k = 0, n - 1 do out[#out + 1] = self.points[((best - 1 + k) % n) + 1] end
    self.points = out
    self.selected = 1
    self.dirty = true
    self:_changed("edit")
    return true
end

-- Drop every point closer than `minDist` to the point kept before it.
-- -> number removed.
function RR:RemoveClose(minDist)
    minDist = tonumber(minDist) or 2
    if #self.points < 2 then return 0 end
    local out, removed = { self.points[1] }, 0
    for i = 2, #self.points do
        if dist3(self.points[i], out[#out]) >= minDist then out[#out + 1] = self.points[i]
        else removed = removed + 1 end
    end
    if removed == 0 then return 0 end
    self:_snapshot()
    self.points = out
    self.selected = nil
    self.dirty = true
    self:_changed("edit")
    return removed
end

function RR:Clear()
    if #self.points == 0 then return false end
    self:_snapshot()
    self.points = {}
    self.selected = nil
    self.dirty = true
    self:_changed("edit")
    return true
end

-- Total path length in yards (closing leg included when loop is on).
function RR:Length()
    local n, total = #self.points, 0
    for i = 2, n do total = total + dist3(self.points[i - 1], self.points[i]) end
    if self.meta.loop ~= false and n > 2 then total = total + dist3(self.points[n], self.points[1]) end
    return total
end

-- ---------------------------------------------------------------- persistence

-- -> key or nil, err
function RR:Save()
    if not AA.Routes then return nil, "AA.Routes unavailable" end
    local name = AA.Routes.Clean(self.meta.name or "")
    if name == "" then return nil, "Give the route a name first." end
    -- A Radius Farm (WoW: Forever) saves its zone centres as the route's
    -- points; the zones and arguments ride in the file headers (routes.lua).
    local points = self.points
    if self.GrindCentrePoints then
        local pts, why = self:GrindCentrePoints()
        if why then return nil, why end
        if pts then points = pts end
    end
    if #points == 0 then return nil, "Record some points first." end
    if (self.meta.created or "") == "" then
        local ok, d = pcall(date, "%Y-%m-%d")
        self.meta.created = ok and d or ""
    end
    pcall(function()
        local nm = UnitName("player")
        nm = AA.Unwrap and AA.Unwrap(nm) or nm
        if (self.meta.author or "") == "" and type(nm) == "string" then self.meta.author = nm end
    end)
    local key, err = AA.Routes:Save(self.meta, points, self.key)
    if not key then return nil, err end
    self.key = key
    self.dirty = false
    -- WoW: Forever only (grindcentre.lua defines the method; nil elsewhere).
    if self.GrindCentreSaved then pcall(self.GrindCentreSaved, self, key) end
    self:_changed("saved")
    return key
end

function RR:Load(key)
    if not AA.Routes then return false, "AA.Routes unavailable" end
    local r, err = AA.Routes:Load(key)
    if not r then return false, err end
    self:StopRecording()
    self.meta = blankMeta()
    for k, v in pairs(r.meta) do self.meta[k] = v end
    self.meta.slots = copySlots(r.meta.slots)
    if self.meta.purpose == "" then self.meta.purpose = "gathering" end
    self.points = copyPoints(r.points)
    self.blacklist = {}
    self.key = key
    self.selected = nil
    self.dirty = false
    self.expansionLocked = true      -- a saved expansion is a decision already made
    self._undo = {}
    if self.GrindCentreLoaded then pcall(self.GrindCentreLoaded, self, key) end
    self:_changed("loaded")
    return true
end

function RR:DeleteSaved()
    if not (self.key and AA.Routes) then return false, "This route has not been saved." end
    local ok, err = AA.Routes:Delete(self.key)
    if not ok then return false, err end
    AA.Log:Info(LOG, "Deleted route file %s.", tostring(self.key))
    self.key = nil
    self.dirty = true
    self:_changed("deleted")
    return true
end

-- ---------------------------------------------------------------- service slots
--
-- Grinding v1, spec D3: a route's optional Vendor / Repair / Mailbox / Bank
-- NPCs. `row` is an AA.NpcCapture row ({n,id,x,y,z,m,s}). The slot is stored
-- on the route (saved with the existing Save button) AND appended to the
-- global capture category, so every other system's "nearest vendor" learns
-- it too -- NpcCapture:Add dedupes, it never overwrites anything else.
RR.SLOT_CATEGORY = { vendor = "vendor", repair = "repair", mailbox = "mailbox", bank = "banker",
                        ammo = "ammo_vendor",   -- not a capture category: the slot is route-only
                        innkeeper = "innkeeper" }

function RR:SetSlot(slot, row)
    local cat = RR.SLOT_CATEGORY[slot]
    if not cat then return false, "unknown slot " .. tostring(slot) end
    if type(row) ~= "table" or not (tonumber(row.x) and tonumber(row.y) and tonumber(row.z)) then
        return false, "nothing to set"
    end
    -- A slot on another map could never be walked to (Travel:GoToPoint
    -- refuses to change maps). Map 0 on the route means "not captured yet".
    local routeMap = tonumber(self.meta.map) or 0
    local rowMap = tonumber(row.m)
    if routeMap ~= 0 and rowMap ~= routeMap then
        return false, ("you are on map %s, the route is map %d -- a slot must be on the route's map")
            :format(tostring(rowMap), routeMap)
    end
    self.meta.slots = self.meta.slots or {}
    self.meta.slots[slot] = { x = tonumber(row.x), y = tonumber(row.y), z = tonumber(row.z),
                              id = tonumber(row.id), name = type(row.n) == "string" and row.n or nil }
    self.dirty = true
    local msg = ("%s set to %s"):format(slot, tostring(row.n or "?"))
    if AA.NpcCapture and AA.NpcCapture.Add and cat ~= "ammo_vendor" then
        local okA, addOk, why = pcall(AA.NpcCapture.Add, AA.NpcCapture, cat, row)
        if not (okA and addOk) then
            AA.Log:Warn(LOG, "Slot %s set, but adding it to the %s captures failed: %s",
                slot, cat, tostring(okA and why or addOk))
        end
    end
    self:_changed("slot")
    return true, msg
end

function RR:ClearSlot(slot)
    if not RR.SLOT_CATEGORY[slot] then return false end
    if self.meta.slots and self.meta.slots[slot] then
        self.meta.slots[slot] = nil
        self.dirty = true
        self:_changed("slot")
    end
    return true
end

-- ---------------------------------------------------------------- world draw
--
-- === ON NAVIGATION'S DRAW PASS, NOT ITS OWN VECTOR LAYER (2026-09-30) ====
--
-- Owner: "route recorder script... its using old draws still and lags the
-- fuck out the game".
--
-- This drew through AA.VectorDraw directly, which renders ONE circle as 24
-- world-space line segments re-projected every frame. Recording drops a point
-- every 10 yd, so a few minutes of recording is hundreds of circles -- a
-- 300-point route is ~7,500 projected lines a frame, growing the longer you
-- record. Same cost the 2026-09-25 switch ("use the worlddraw rather than
-- aavec") removed everywhere else; aa/systems/route_overlay.lua's handoff
-- named this file as one of the overlays the switch never reached.
--
-- Now it is a hook on AA.Navigation's draw pass -- the one Settings > Travel >
-- Route Drawing uses. Nav.Draw picks the backend from nav.draw_backend
-- (textured discs by default: 2 quads a circle, not 24 lines), brackets both
-- libraries, and redraws every frame. Every frame is REQUIRED, not a choice:
-- WorldDraw projects at call time, so a shape list rebuilt on the old 0.2 s
-- sampling tick would trail the camera. The ticker is sampling-only now.
--
-- AND ONLY WHAT IS NEAR YOU. A point 400 yd away is a sub-pixel dot or behind
-- the camera, and still costs a projection. Points beyond DRAW_RADIUS are
-- skipped; a segment is drawn when EITHER end is in range, so the line runs to
-- the edge rather than stopping a point early. The selected point is always
-- drawn -- it is what the nudge buttons are moving.
--
-- AA.Navigation, NOT AA.Nav: AA.Nav is the AANav HTTP client and has no draw
-- pass (travel.lua makes the same point).

local HOOK = "route_recorder"
local DRAW_RADIUS = 150           -- yd from the player
local COL_NODE = { 0.2, 0.8, 1.0, 0.9 }
local COL_SEL  = { 1.0, 0.82, 0.0, 1.0 }
local COL_LINE = { 1.0, 1.0, 1.0, 0.85 }
local COL_LOOP = { 1.0, 1.0, 1.0, 0.35 }
local COL_TEXT = { 1.0, 1.0, 1.0, 1.0 }
-- Scratch positions, mutated in place. This runs every frame over every point
-- and Nav.Draw reads .x/.y/.z on entry and keeps no reference, so allocating
-- a table per point per frame would be pure garbage.
local A, B, T = {}, {}, {}

local function set(dst, p, dz)
    dst.x, dst.y, dst.z = p[1], p[2], (p[3] or 0) + dz
    return dst
end

-- A Radius Farm draws too: its zones' centres in visiting order (the rings
-- round them are grindcentre.lua's).
function RR:ShouldDraw()
    return (self.recording or (self.windowShown and self.showDraw ~= false))
        and #self.points > 0
end

-- The hook body. Nav clears the pool before every pass, so drawing nothing
-- IS the clear -- there is no layer of ours to forget.
function RR:Draw()
    if not self:ShouldDraw() then return end
    local Nv = AA.Navigation
    local D = Nv and Nv.Draw
    if not (D and D.marker and D.line) then return end

    local px, py = RR.PlayerPosition()
    local r2 = DRAW_RADIUS * DRAW_RADIUS
    local pts, n, selIdx = self.points, #self.points, self.selected

    local function near(p)
        if not px then return true end
        local dx, dy = px - p[1], py - p[2]
        return (dx * dx + dy * dy) <= r2
    end

    local prevNear = false
    for i = 1, n do
        local p = pts[i]
        local sel = (i == selIdx)
        local isNear = near(p)
        if isNear or sel then
            D.marker(set(A, p, 0), sel and 1.2 or 0.6, sel and COL_SEL or COL_NODE)
            if (i == 1 or sel) and D.text then
                D.text(set(T, p, 1.5), tostring(i), COL_TEXT)
            end
        end
        if i > 1 and (isNear or prevNear) then
            D.line(set(A, pts[i - 1], 0.2), set(B, p, 0.2), COL_LINE, 2)
        end
        prevNear = isNear
    end
    if self.meta.loop ~= false and n > 2 and (near(pts[n]) or near(pts[1])) then
        D.line(set(A, pts[n], 0.2), set(B, pts[1], 0.2), COL_LOOP, 1)
    end
end

-- Registered once per load. Keyed, so a /reload replaces rather than stacks.
-- The hook costs one boolean test a frame while there is nothing to show.
function RR:_ensureDrawHook()
    local Nv = AA.Navigation
    if not (Nv and Nv.AddDrawHook) then return false end
    Nv:AddDrawHook(HOOK, function() RR:Draw() end)
    self._hooked = true
    return true
end

function RR:Shutdown()
    self:StopRecording()
    if self.GrindCentreShutdown then pcall(self.GrindCentreShutdown, self) end
    if self._ticker then self._ticker:SetScript("OnUpdate", nil); self._ticker = nil end
    local Nv = AA.Navigation
    if Nv and Nv.RemoveDrawHook then Nv:RemoveDrawHook(HOOK) end
    self._hooked = false
    -- Wipe what the last pass drew: with every hook gone Nav skips the pass
    -- entirely, and nothing else would hide our shapes.
    if Nv and Nv.Draw and Nv.Draw.clear then pcall(Nv.Draw.clear) end
end

if not RR.points then RR:New() end

return RR
