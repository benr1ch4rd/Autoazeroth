-- aa/scripts/route-recorder/mapdraw.lua -- draw a route by clicking the map.
--
-- Owner, 2026-09-30: "click on map to draw a route and then convert to world
-- xyz", Z from the nav server, and show the route ON the map. Spec:
-- docs/superpowers/specs/2026-09-30-route-recorder-map-draw-design.md.
--
-- CLICK -> POINT: MapTravel.WorldFromMap (x, y, continent) -> AA.Nav:SnapGround
-- (/heightmap hint, then /snap) -> RR:AddPoint. One click in flight at a time;
-- a second is refused, never queued, so points cannot land out of order.
--
-- A plain left click ONLY. A held modifier is MapTravel's (ctrl+click travel)
-- and is ignored here, so one click can never both travel and add a point.
--
-- ON THE MAP: textures and lines parented to the map's zoomable canvas
-- (ScrollContainer.Child), so pan and zoom come free. No AddDataProvider, no
-- pins, no hooksecurefunc -- those reach into Blizzard's secure map code and
-- risk tainting the map. Redrawn on change only; the OnUpdate below is a cheap
-- change detector (map id, canvas size, route revision), not a redraw.
local Host, AA = ...
local RR = AA.RouteRecorder
local LOG = "Route Recorder"

AA.RouteMapDraw = AA.RouteMapDraw or {}
local MD = AA.RouteMapDraw

MD._on = false
MD._busy = false
MD._rev = MD._rev or 0
MD.say = MD.say or function(text) AA.Log:Info(LOG, "%s", tostring(text)) end

local DOT_PX, SEL_PX = 8, 12
local COL_DOT  = { 0.2, 0.8, 1.0, 0.95 }
local COL_SEL  = { 1.0, 0.82, 0.0, 1.0 }
local COL_LINE = { 1.0, 1.0, 1.0, 0.9 }
local COL_DIM  = { 1.0, 1.0, 1.0, 0.35 }

function MD:Enabled() return self._on end
function MD:SetEnabled(on)
    self._on = on and true or false
    if not self._on then self:_cancel() end
end

-- Drop the click still resolving, if any. Its answer is then ignored when it
-- lands: turning draw mode off, closing the window, New or Load must not have
-- a point appear afterwards -- and a cancelled click must not land AFTER a
-- newer one and put the route out of order (final review, 2026-09-30).
function MD:_cancel()
    self._pending = nil
    self._busy = false
end

-- Pixels the cursor may move between mouse-down and mouse-up and still be a
-- click. Beyond it the gesture was a pan drag of a zoomed map.
local DRAG_PX = 4

-- The continent a route is on: meta.map once it has points, else nil (adopt).
local function routeContinent()
    if #RR.points == 0 then return nil end
    return tonumber(RR.meta.map)
end

local function refuse(msg)
    MD.say(msg, "red")
    AA.Log:Debug(LOG, "Map click refused: %s", msg)
    return false, msg
end

-- JUDGE A CLICK BY ITS MOUSE-DOWN. The OnMouseUp hook runs AFTER Blizzard's
-- handler, which by then may have navigated a continent map into a zone (so
-- the map id and the cursor position are the NEW map's), and a pan drag of a
-- zoomed map also ends in a plain left mouse-up. Both would add a point the
-- user never asked for. So the down records where the click started, and the
-- up is refused if the map changed or the cursor travelled.
function MD:HandleDown(uiMapID, nx, ny, sx, sy)
    self._down = { id = uiMapID, nx = nx, ny = ny, sx = sx, sy = sy }
end

function MD:HandleClick(button, uiMapID, nx, ny, modHeld, sx, sy)
    local down = self._down
    self._down = nil
    if not self._on then return false, "off" end
    if button ~= "LeftButton" then return false, "not a left click" end
    if modHeld then return false, "modifier held" end
    if down then
        if down.sx and sx and ((sx - down.sx) ^ 2 + (sy - down.sy) ^ 2) > DRAG_PX * DRAG_PX then
            return false, "drag"
        end
        if down.id ~= uiMapID then return false, "the map changed under the click" end
        nx, ny = down.nx, down.ny
    end
    if self._busy then return refuse("still placing the last point, one moment") end

    local MT = AA.MapTravel
    local cont, wx, wy = MT.WorldFromMap(uiMapID, nx, ny)
    if not cont then return refuse(tostring(wx)) end
    local want = routeContinent()
    if want and want ~= cont then
        return refuse(("that point is on map %d and this route is on map %d"):format(cont, want))
    end
    if not (AA.Nav and AA.Nav.SnapGround) then return refuse("the nav client is not loaded") end

    self._busy = true
    local tok = {}
    self._pending = tok
    local zone = MT.MapName and MT.MapName(uiMapID) or nil
    MD.say("placing point...", nil)
    AA.Nav:SnapGround(cont, { { x = wx, y = wy } }, function(results, why)
        if MD._pending ~= tok then return end        -- cancelled meanwhile
        MD._pending = nil
        MD._busy = false
        if not results then return refuse("nav server: " .. tostring(why)) end
        local r = results[1]
        if not (r and r.z) then
            return refuse("no walkable ground there" .. (r and r.err and (" (" .. r.err .. ")") or ""))
        end
        -- RE-CHECK AT LANDING: the route may have been replaced meanwhile.
        local now = routeContinent()
        if now and now ~= cont then
            return refuse("the route changed continent while that point was placing")
        end
        if #RR.points == 0 then
            RR.meta.map, RR.meta.uimap = cont, uiMapID
            RR.meta.zone = zone or RR.meta.zone
            local E = AA.UiMapExpansion
            local ex = E and E.NameFor and E.NameFor(uiMapID)
            if ex and not RR.expansionLocked then RR.meta.expansion = ex end
        end
        RR:AddPoint(r.x, r.y, r.z, zone)
        MD.say(("Point %d placed (z %.1f)."):format(RR.selected or #RR.points, r.z), "green")
    end)
    return true
end

-- Pure layout: what to draw, in canvas pixels (y down). No frames touched.
function MD:Layout(uiMapID, w, h)
    local out = {}
    w, h = tonumber(w) or 0, tonumber(h) or 0
    if w <= 0 or h <= 0 then return out end
    -- Not while the plugin is unloaded: RR.points survives an unload, and the
    -- overlay would otherwise keep drawing a frozen route all session.
    if not RR._loaded or RR.showDraw == false or #RR.points == 0 then return out end
    local MT = AA.MapTravel
    local pts, n = RR.points, #RR.points
    local P = {}
    for i = 1, n do
        local nx, ny, cont = MT.MapFromWorld(uiMapID, pts[i][1], pts[i][2])
        if not nx then return {} end                        -- unconvertible map
        if tonumber(RR.meta.map) and cont ~= tonumber(RR.meta.map) then return {} end
        P[i] = { x = nx * w, y = ny * h, on = nx >= 0 and nx <= 1 and ny >= 0 and ny <= 1 }
    end
    local function leg(a, b, dim)
        if P[a].on or P[b].on then
            out[#out + 1] = { kind = "line", x1 = P[a].x, y1 = P[a].y, x2 = P[b].x, y2 = P[b].y, dim = dim }
        end
    end
    for i = 2, n do leg(i - 1, i, false) end
    if RR.meta.loop ~= false and n > 2 then leg(n, 1, true) end
    for i = 1, n do
        if P[i].on then
            out[#out + 1] = { kind = "dot", x = P[i].x, y = P[i].y, sel = (i == RR.selected),
                              label = (i == 1) and "1" or nil }
        end
    end
    return out
end

-- ---------------------------------------------------------------- frames

local function canvas()
    local WMF = WorldMapFrame
    local sc = WMF and WMF.ScrollContainer
    return WMF, sc, sc and sc.Child
end

function MD:_ensureLayer()
    if self._layer then return self._layer end
    local _, _, child = canvas()
    if not (child and CreateFrame) then return nil end
    local f = CreateFrame("Frame", nil, child)
    f:SetAllPoints(child)
    -- ABOVE THE MAP ART, BELOW THE PINS THAT MATTER. The map is drawn as pins
    -- at high frame levels -- measured live on classic_beta 1.60 with the
    -- canvas child at 3: MapExplorationPin 2002, FogOfWar 2006, MapHighlight
    -- 2009, three unnamed frames 2023, QuestPin 2740, player arrow 2920. This
    -- shipped at child + 50 = 53 and the map painted over every dot and line
    -- (owner: "i didnt see no dots/lines on my map"). +2500 clears the art
    -- and leaves quest pins and the player arrow on top.
    f:SetFrameLevel((child:GetFrameLevel() or 1) + 2500)
    f._tex, f._lines, f._lbl = {}, {}, nil
    local last = {}
    f:SetScript("OnUpdate", function()
        local WMF = WorldMapFrame
        local id; pcall(function() id = WMF:GetMapID() end)
        local cw, ch = child:GetWidth(), child:GetHeight()
        if id ~= last.id or cw ~= last.w or ch ~= last.h or MD._rev ~= last.rev then
            last.id, last.w, last.h, last.rev = id, cw, ch, MD._rev
            pcall(function() MD:Redraw() end)
        end
    end)
    self._layer = f
    return f
end

function MD:Redraw()
    local f = self:_ensureLayer()
    if not f then return end
    local WMF, _, child = canvas()
    local id; pcall(function() id = WMF:GetMapID() end)
    local shapes = id and self:Layout(id, child:GetWidth(), child:GetHeight()) or {}
    local ti, li = 0, 0
    if f._lbl then f._lbl:Hide() end
    for _, s in ipairs(shapes) do
        if s.kind == "line" then
            li = li + 1
            local l = f._lines[li]
            if not l then l = f:CreateLine(nil, "OVERLAY"); f._lines[li] = l end
            local c = s.dim and COL_DIM or COL_LINE
            l:SetColorTexture(c[1], c[2], c[3], c[4])
            l:SetThickness(2)
            l:SetStartPoint("TOPLEFT", f, s.x1, -s.y1)
            l:SetEndPoint("TOPLEFT", f, s.x2, -s.y2)
            l:Show()
        else
            ti = ti + 1
            local t = f._tex[ti]
            if not t then t = f:CreateTexture(nil, "OVERLAY", nil, 7); f._tex[ti] = t end
            local c = s.sel and COL_SEL or COL_DOT
            local px = s.sel and SEL_PX or DOT_PX
            t:SetColorTexture(c[1], c[2], c[3], c[4])
            t:SetSize(px, px)
            t:ClearAllPoints()
            t:SetPoint("CENTER", f, "TOPLEFT", s.x, -s.y)
            t:Show()
            if s.label then
                if not f._lbl then f._lbl = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall") end
                f._lbl:ClearAllPoints()
                f._lbl:SetPoint("BOTTOM", t, "TOP", 0, 2)
                f._lbl:SetText(s.label)
                f._lbl:Show()
            end
        end
    end
    for i = li + 1, #f._lines do f._lines[i]:Hide() end
    for i = ti + 1, #f._tex do f._tex[i]:Hide() end
end

-- Route edits bump the revision the layer's change detector watches.
-- (Re)registered on every Install, not at file scope: script unload runs
-- RR:ClearListeners(), which would silently drop a file-scope registration and
-- leave the map overlay frozen after a plugin reload. OnUnload clears
-- _listening so the next OnLoad's Install registers afresh.
function MD:_listen()
    if self._listening then return end
    RR:OnChange(function(why)
        MD._rev = MD._rev + 1
        -- A route replaced while a click resolves: that point belongs to the
        -- route it was clicked for, which is gone.
        if why == "new" or why == "loaded" then MD:_cancel() end
    end)
    self._listening = true
end

function MD:Install()
    self:_listen()
    if self._hooked then return true end
    local _, sc = canvas()
    if not (sc and sc.HookScript) then return false end
    local ok = pcall(function()
        -- Where the click STARTED -- see MD:HandleDown. Screen pixels from
        -- GetCursorPosition, so the drag test does not depend on map zoom.
        sc:HookScript("OnMouseDown", function()
            pcall(function()
                if not MD._on then return end
                local id; pcall(function() id = WorldMapFrame:GetMapID() end)
                local nx, ny = AA.MapTravel.CursorOnMap()
                local sx, sy = GetCursorPosition()
                MD:HandleDown(id, nx, ny, sx, sy)
            end)
        end)
        sc:HookScript("OnMouseUp", function(_, button)
            pcall(function()
                if not MD._on then return end
                local id; pcall(function() id = WorldMapFrame:GetMapID() end)
                local nx, ny = AA.MapTravel.CursorOnMap()
                local sx, sy = GetCursorPosition()
                local mod = (IsControlKeyDown() or IsShiftKeyDown() or IsAltKeyDown()) and true or false
                MD:HandleClick(button, id, nx, ny, mod, sx, sy)
            end)
        end)
    end)
    self._hooked = ok and true or false
    pcall(function() MD:_ensureLayer() end)
    return self._hooked
end

return MD
