-- aa/scripts/route-recorder/window.lua -- the Route Recorder pop-up.
--
-- A small draggable window (owner request 2026-09-15): name + description +
-- what the route is FOR, the zone/expansion it was recorded in, a Record button
-- that becomes Stop while recording, and a live table of the recorded points
-- with per-point nudge (X/Y/Z), type-in coordinates, re-order, delete and
-- "set to my position", plus whole-list tools (reverse, start at nearest,
-- remove close points, clear, undo) and save / load / delete of route files.
--
-- All state lives in the model (recorder.lua); this file only draws it and
-- forwards clicks. Every builder is its own small function -- PUC-Lua 5.1 caps a
-- function at 60 upvalues / 200 locals, and one big builder would blow both.
--
-- The table is VIRTUAL: ROWS pooled row frames re-bound to whichever points are
-- scrolled into view, so a 2,000-point route costs the same frames as a
-- 10-point one.
local Host, AA = ...

local RR = AA.RouteRecorder
local Theme = AA.Theme
local UI = AA.UI

local W = { offset = 0 }
RR.Window = W

local WHITE = "Interface\\Buttons\\WHITE8x8"
local WIN_W, WIN_H = 760, 640
local ROWS, ROW_H = 14, 22
-- WoW: Forever only (RR.GrindArea exists only behind the classic gate): the
-- window grows by a hint line under "Route is for" and a few more list rows.
-- On retail none of this runs: 760 x 640, 14 rows.
-- HINT_H is the Grind style row (selector + one-line hint) and the Looped Route
-- step strip (two columns of two steps).
local HINT_H, EXTRA_ROWS = 62, 3
-- The no-go zone panel under the list (Forever only): head line, column heads, rows.
local BLACK_ROWS = 4
local BLACK_H = 24 + 16 + BLACK_ROWS * 22 + 12
local function forever()
    local G = RR.GrindArea
    return G ~= nil and G.IsForever ~= nil and G.IsForever() == true
end
local CFG_POS = "routerecorder.window_pos"
local CONFIRM_SECS = 4

local function say(text, color)
    local r, g, b = 0.75, 0.75, 0.75
    if color == "red" then r, g, b = 1, 0.35, 0.35
    elseif color == "green" then r, g, b = 0.35, 1, 0.45
    elseif color == "gold" then r, g, b = 1, 0.82, 0 end
    -- The big window's message line and the mini bar's.
    for _, fs in ipairs({ W.msg or false, W.miniMsg or false }) do
        if fs then fs:SetText(text or ""); fs:SetTextColor(r, g, b) end
    end
end
W.Say = say

-- A destructive action runs only when clicked twice within CONFIRM_SECS.
local function confirmed(tag, prompt)
    local now = GetTime()
    if W._confirmTag == tag and now - (W._confirmAt or 0) <= CONFIRM_SECS then
        W._confirmTag = nil
        return true
    end
    W._confirmTag, W._confirmAt = tag, now
    say(prompt, "gold")
    return false
end

local function btn(parent, label, w, onClick, color)
    return UI.Button(parent, { label = label, width = w, height = 20, fontSize = 10,
        color = color, onClick = onClick })
end

-- ============================================================ frame

function W:Build()
    if self.frame then return self.frame end
    self.forever = forever()
    if self.forever then
        WIN_H, ROWS = 640 + HINT_H + EXTRA_ROWS * ROW_H + BLACK_H, 14 + EXTRA_ROWS
    else
        WIN_H, ROWS = 640, 14
    end
    local f = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    f:SetSize(WIN_W, WIN_H)
    f:SetFrameStrata("DIALOG")
    f:SetToplevel(true)
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    f:SetMovable(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(s) s:StartMoving() end)
    f:SetScript("OnDragStop", function(s)
        s:StopMovingOrSizing()
        local x, y = s:GetLeft(), s:GetTop()
        if x and y and AA.Config then AA.Config:Set(CFG_POS, { x = x, y = y }) end
    end)
    f:SetBackdrop({ bgFile = WHITE, edgeFile = WHITE, edgeSize = 1 })
    f:SetBackdropColor(0.04, 0.055, 0.09, 0.97)
    f:SetBackdropBorderColor(1, 0.82, 0, 0.6)
    local pos = AA.Config and AA.Config:Get(CFG_POS)
    if type(pos) == "table" and pos.x and pos.y then
        f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", pos.x, pos.y)
    else
        f:SetPoint("CENTER", UIParent, "CENTER", 0, 40)
    end
    f:Hide()
    f:SetScript("OnShow", function() RR.windowShown = true; W:Refresh("show") end)
    f:SetScript("OnHide", function()
        if W._swapping then return end   -- minimised: the mini bar takes over
        RR.windowShown = false
        -- A stray map click later must not add points nobody is watching.
        if AA.RouteMapDraw then AA.RouteMapDraw:SetEnabled(false); W:Refresh("mapdraw") end
    end)
    self.frame = f

    local title = UI.Heading(f, { label = "Route Recorder", size = 13 })
    title:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -10)
    local close = Theme:CreateCloseButton(f)
    close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -4, -4)
    close:SetScript("OnClick", function() f:Hide() end)
    W._glyph(f, "-", "Minimise to a small recording bar", function() W:Minimise() end)
        :SetPoint("RIGHT", close, "LEFT", -2, 0)

    local y = -34
    y = self:_buildMeta(f, y)
    -- The waypoint section sits in its own group (same origin and size as `f`,
    -- so every offset below is unchanged). A Radius Farm (WoW: Forever) uses
    -- the SAME list: each row is a radius zone (owner, 2026-11-09: "make the
    -- lower UI the same as Looped route so we can set MULTIPLE radius zones").
    local wp = CreateFrame("Frame", nil, f)
    wp:SetAllPoints(f)
    self.waypoints = wp
    -- The Record bar sits on the window, not in the group.
    y = self:_buildRecordBar(f, y)
    y = self:_buildTools(wp, y)
    y = self:_buildSelectedBar(wp, y)
    y = self:_buildTable(wp, y)
    if self.forever then y = self:_buildBlackPanel(f, y) end
    -- The zone rings (grindcentre.lua; RR.GrindArea exists only behind the classic gate).
    if RR.GrindArea and RR.GrindArea.EnsureHook then pcall(RR.GrindArea.EnsureHook, RR.GrindArea) end
    self:_buildFileBar(f)
    if AA.RouteMapDraw then AA.RouteMapDraw.say = say end

    RR:OnChange(function(why) W:Refresh(why); W:_refreshMini() end)
    return f
end

-- ============================================================ route details

function W:_buildMeta(f, y)
    UI.Label(f, { label = "Name", size = 10 }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    UI.Label(f, { label = "Route is for", size = 10 }):SetPoint("TOPLEFT", f, "TOPLEFT", 400, y)
    UI.Label(f, { label = "Expansion", size = 10 }):SetPoint("TOPLEFT", f, "TOPLEFT", 590, y)
    y = y - 14
    self.nameBox = UI.Input(f, { width = 376, maxLength = 60, value = RR.meta.name,
        onChange = function(v) RR:SetMeta("name", v) end })
    self.nameBox:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)

    local purposes = {}
    for _, p in ipairs(AA.Routes and AA.Routes.PURPOSES or {}) do
        purposes[#purposes + 1] = { key = p.key, label = p.label }
    end
    self.purposeDD = UI.Dropdown(f, { width = 180, options = purposes, value = RR.meta.purpose,
        onChange = function(k) RR:SetMeta("purpose", k) end })
    self.purposeDD:SetPoint("TOPLEFT", f, "TOPLEFT", 400, y - 1)
    local hintH = 0
    if forever() then
        hintH = HINT_H
        self:_buildGrindStyle(f, y - 28)
    end

    self.expDD = UI.Dropdown(f, { width = 158, options = AA.Routes and AA.Routes.ExpansionNames() or { "Other" },
        value = RR.meta.expansion, onChange = function(k) RR:SetExpansion(k) end })
    self.expDD:SetPoint("TOPLEFT", f, "TOPLEFT", 590, y - 1)
    y = y - 28 - hintH

    UI.Label(f, { label = "Description", size = 10 }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    y = y - 14
    self.descBox = UI.Input(f, { width = WIN_W - 24, maxLength = 200, value = RR.meta.description,
        onChange = function(v) RR:SetMeta("description", v) end })
    self.descBox:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    y = y - 28

    self.zoneText = UI.Label(f, { size = 10, color = "text_dim", width = WIN_W - 130, wrap = false })
    self.zoneText:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y - 4)
    local upd = btn(f, "Update zone", 100, function() RR:CaptureLocation(); say("Zone updated.", "green") end)
    upd:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, y)
    return y - 28
end

-- WoW: Forever only. The Grind style row under "Route is for": the two-button
-- selector (Radius Farm / Looped Route, each with the owner's tooltip), the
-- one-line hint for the chosen style, and the Looped Route step strip below
-- them. All of it is hidden unless the route is for Grinding (_applyGrindBar).
function W:_buildGrindStyle(f, by)
    local G = RR.GrindArea
    self.styleObjs = {}
    local lbl = UI.Label(f, { label = "Grind style", size = 10 })
    lbl:SetPoint("TOPLEFT", f, "TOPLEFT", 12, by - 5)
    self.styleObjs[#self.styleObjs + 1] = lbl
    self.styleBtns = {}
    local x = 90
    for _, k in ipairs({ "radius", "loop" }) do
        local b = UI.Button(f, { label = G.STYLE_LABEL[k], width = 100, height = 22, fontSize = 10,
            tooltip = G.STYLE_TIP[k], onClick = function() W:PickGrindStyle(k) end })
        b:SetPoint("TOPLEFT", f, "TOPLEFT", x, by)
        self.styleBtns[k] = b
        self.styleObjs[#self.styleObjs + 1] = b
        x = x + 104
    end
    -- Two lines at most; empty unless Grinding is picked.
    self.purposeHint = UI.Label(f, { size = 9, color = "text_secondary", label = "", width = WIN_W - 330, wrap = true })
    self.purposeHint:SetPoint("TOPLEFT", f, "TOPLEFT", 306, by - 2)

    local strip = CreateFrame("Frame", nil, f)
    strip:SetAllPoints(f)
    self.loopStrip = strip
    self.loopRows = {}
    local text = G.STEP_TEXT_LOOP
    for i = 1, 4 do
        local x0 = 12 + ((i - 1) % 2) * 324
        local yy = by - 32 - math.floor((i - 1) / 2) * 14
        local row = {}
        row.tick = UI.Label(strip, { size = 10, color = "text_dim", label = "[ ]", wrap = false })
        row.tick:SetPoint("TOPLEFT", f, "TOPLEFT", x0, yy)
        row.num = UI.Label(strip, { size = 10, color = "gold", label = tostring(i), wrap = false })
        row.num:SetPoint("TOPLEFT", f, "TOPLEFT", x0 + 24, yy)
        row.text = UI.Label(strip, { size = 9, color = "text_dim", label = text[i], wrap = false, width = 282 })
        row.text:SetPoint("TOPLEFT", f, "TOPLEFT", x0 + 38, yy)
        self.loopRows[i] = row
    end
end

-- Pick a style (the buttons, and what the tests drive). Says what happens to the
-- other style's data, in the status line.
function W:PickGrindStyle(k)
    local ok, why = RR:SetGrindStyle(k)
    if not ok then say(why or "could not change the grind style", "red"); return end
    if k == "loop" then
        if #RR.points > 0 then
            say("Looped Route: the rows are now points of the loop (their radius is kept but not used).", "gold")
        else
            say("Looped Route: record or add points around the loop.")
        end
    elseif #RR.points > 0 then
        say(("Radius Farm: each of the %d rows is now a zone -- set its radius in the row."):format(#RR.points), "gold")
    else
        say("Radius Farm: stand in the middle of a zone and press Add my position.")
    end
end

-- ============================================================ record bar

function W:_buildRecordBar(f, y)
    local div = UI.Divider(f)
    div:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y + 4)
    div:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, y + 4)
    y = y - 6

    local rec = Theme:CreateButton(f, "Record", 130, 26)
    rec:SetColor("green")
    rec:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    rec:SetScript("OnClick", function()
        if W.recWhy then say(W.recWhy, "gold"); return end
        pcall(function() RR:ToggleRecording() end)
        say(RR.recording and "Recording -- move along the route." or "Recording stopped.",
            RR.recording and "green" or nil)
    end)
    self.recBtn = rec
    -- On a Grinding route (WoW: Forever) Record is greyed, not hidden, and the
    -- tooltip says why. recWhy is set by Refresh; nil everywhere else.
    pcall(function()
        rec:HookScript("OnEnter", function(b)
            if W.recWhy and AA.Widgets and AA.Widgets.ShowTooltip then
                AA.Widgets.ShowTooltip(b, W.recWhy, { title = "Record is off for a Radius Farm" })
            end
        end)
        rec:HookScript("OnLeave", function()
            if W.recWhy and AA.Widgets and AA.Widgets.HideTooltip then AA.Widgets.HideTooltip() end
        end)
    end)

    self.spacingLbl = UI.Label(f, { label = "Point every (yd)", size = 10 })
    self.spacingLbl:SetPoint("LEFT", rec, "RIGHT", 12, 0)
    self.spacingBox = UI.Input(f, { width = 44, numeric = true, maxLength = 3, min = 1, max = 200,
        value = RR.spacing, onChange = function(v) RR.spacing = v end })
    self.spacingBox:SetPoint("LEFT", rec, "RIGHT", 112, 0)

    self.loopCB = UI.Checkbox(f, { label = "Loop (last point back to first)", value = RR.meta.loop ~= false,
        tooltip = forever() and RR.GrindArea.LOOP_TIP or nil,
        onChange = function(v) RR:SetMeta("loop", v and true or false) end })
    self.loopCB:SetPoint("LEFT", rec, "RIGHT", 170, 0)

    self.drawCB = UI.Checkbox(f, { label = "Show in world", value = RR.showDraw ~= false,
        onChange = function(v)
            RR.showDraw = v and true or false
            -- The map overlay redraws on a revision bump, not per frame.
            if AA.RouteMapDraw then AA.RouteMapDraw._rev = (AA.RouteMapDraw._rev or 0) + 1 end
        end })
    self.drawCB:SetPoint("LEFT", rec, "RIGHT", 380, 0)

    y = y - 32
    self.statusText = UI.Label(f, { size = 10, color = "text_secondary", width = WIN_W - 24, wrap = false })
    self.statusText:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    if forever() then self:_buildZoneBar(f, rec, y) end
    return y - 18
end

-- WoW: Forever only. A Radius Farm's route-wide settings, in the Record bar's
-- trail-only slots (Point every / the status line), shown only on a Radius
-- Farm (_applyGrindBar). Each zone's own radius and label are in its row.
function W:_buildZoneBar(f, rec, y)
    local G = RR.GrindArea
    local objs = {}
    self.zoneObjs = objs
    local function keep(o) objs[#objs + 1] = o; return o end
    -- A raw Theme input (not UI.Input): UI.Input skips a commit equal to ITS last
    -- value, which goes stale when a Load repaints the box. The model clamps.
    local function num(w, key, tip, x, anchor)
        local box = Theme:CreateInput(f, w, 18)
        pcall(function() box:SetNumeric(true) end)
        box:SetMaxLetters(3)
        box:SetText(tostring(RR:GetGrindArgs()[key]))
        local function commit(b)
            local ok, why = RR:SetGrindArg(key, b:GetText())
            if not ok and why then say(why, "red") end
            b:SetText(tostring(RR:GetGrindArgs()[key]))
        end
        box:SetScript("OnEnterPressed", function(b) commit(b); b:ClearFocus() end)
        box:SetScript("OnEditFocusLost", commit)
        box:SetScript("OnEscapePressed", function(b) b:SetText(tostring(RR:GetGrindArgs()[key])); b:ClearFocus() end)
        pcall(function()
            if AA.Widgets and AA.Widgets.AttachTooltip then AA.Widgets.AttachTooltip(box, tip) end
        end)
        if anchor then box:SetPoint("LEFT", anchor, "RIGHT", x, 0) else box:SetPoint("TOPLEFT", f, "TOPLEFT", x, y + 2) end
        return keep(box)
    end
    keep(UI.Label(f, { label = "New zone radius (yd)", size = 10 })):SetPoint("LEFT", rec, "RIGHT", 12, 0)
    self.zoneRadiusBox = num(40, "radius", G.NEWRADIUS_TIP, 124, rec)
    self.zoneBackCB = keep(UI.Checkbox(f, { label = "Walk back to the centre", value = true, tooltip = G.BACK_TIP,
        onChange = function(v) if not W._zoneBusy then RR:SetGrindArg("back", v and true or false) end end }))
    self.zoneBackCB:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y + 4)
    keep(UI.Label(f, { label = "Back within (yd)", size = 10 })):SetPoint("TOPLEFT", f, "TOPLEFT", 190, y)
    self.zoneArriveBox = num(36, "arrive", G.ARRIVE_TIP, 286)
    keep(UI.Label(f, { label = "Next zone after (s) empty", size = 10 })):SetPoint("TOPLEFT", f, "TOPLEFT", 336, y)
    self.zoneMoveBox = num(40, "moveon", G.MOVEON_TIP, 478)
    self.zoneStatus = keep(UI.Label(f, { size = 10, color = "text_secondary", width = 124, wrap = false }))
    self.zoneStatus:SetPoint("TOPLEFT", f, "TOPLEFT", 528, y)
    for _, o in ipairs(objs) do o:Hide() end
end

-- ============================================================ list tools

function W:_buildTools(f, y)
    UI.Label(f, { label = "List:", size = 10 }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y - 4)
    local x = 48
    local function add(label, w, fn, color)
        local b = btn(f, label, w, fn, color)
        b:SetPoint("TOPLEFT", f, "TOPLEFT", x, y)
        x = x + w + 4
        return b
    end
    add("Add my position", 108, function()
        if RR:AddCurrent() then say("Point added.", "green") else say("Position unreadable.", "red") end
    end)
    add("Reverse", 62, function() if RR:Reverse() then say("Order reversed.") end end)
    add("Start at nearest", 98, function()
        if RR:StartAtNearest() then say("Nearest point is now #1.") else say("Already starts at the nearest point.") end
    end)
    add("Remove close (<2yd)", 110, function()
        say(string.format("Removed %d point(s) closer than 2yd.", RR:RemoveClose(2)))
    end)
    add("Clear", 52, function()
        if confirmed("clear", "Click Clear again to remove every point.") then
            RR:Clear(); say("Cleared (Undo brings it back).")
        end
    end, "red")
    self.undoBtn = add("Undo", 52, function() if RR:Undo() then say("Undone.") end end)
    -- Click-on-map drawing (mapdraw.lua). Off by default; closing this window
    -- turns it off so a stray map click later cannot add points unseen.
    self.mapBtn = add("Draw on map", 88, function()
        local MD = AA.RouteMapDraw
        if not MD then say("Map drawing is not loaded.", "red") return end
        MD:SetEnabled(not MD:Enabled())
        say(MD:Enabled() and "Draw on map ON -- left-click the world map to add points."
            or "Draw on map off.", MD:Enabled() and "green" or nil)
        W:Refresh("mapdraw")
    end, "gold")
    return y - 26
end

-- ============================================================ selected point

function W:_buildSelectedBar(f, y)
    self.selText = UI.Label(f, { label = "Selected: none", size = 10, width = 110, wrap = false })
    self.selText:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y - 4)
    local x = 124
    local function add(label, w, fn, color)
        local b = btn(f, label, w, fn, color)
        b:SetPoint("TOPLEFT", f, "TOPLEFT", x, y)
        x = x + w + 4
        return b
    end
    add("Top", 40, function() RR:Move(RR.selected, "top"); W:_follow() end)
    add("Up", 36, function() RR:Move(RR.selected, -1); W:_follow() end)
    add("Down", 44, function() RR:Move(RR.selected, 1); W:_follow() end)
    add("Bottom", 54, function() RR:Move(RR.selected, "bottom"); W:_follow() end)
    add("Here", 44, function()
        if not RR:SetToCurrent(RR.selected) then say("Select a point first.", "red") end
    end)
    add("Delete", 52, function() RR:Remove(RR.selected) end, "red")

    local steps = {}
    for _, s in ipairs(RR.NUDGE_STEPS) do steps[#steps + 1] = { key = s, label = "Nudge " .. s .. "yd" } end
    local cyc = UI.Cycle(f, { options = steps, value = RR.nudgeStep, width = 110,
        onChange = function(v) RR.nudgeStep = v end })
    if cyc then cyc:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, y) end
    return y - 28
end

-- ============================================================ the table

local function coordText(v) return string.format("%.2f", tonumber(v) or 0) end

function W:_rowCoordBox(row, i, axis, x)
    local box = Theme:CreateInput(row, 74, 18)
    box:SetPoint("LEFT", row, "LEFT", x, 0)
    box:SetMaxLetters(12)
    box:SetScript("OnEnterPressed", function(b)
        RR:SetCoord(row.index, axis, b:GetText())
        b:ClearFocus()
    end)
    box:SetScript("OnEscapePressed", function(b) b:ClearFocus(); W:Refresh("edit") end)
    box:SetScript("OnEditFocusGained", function() RR:Select(row.index) end)
    row[axis] = box
end

function W:_rowNudge(row, axis, x)
    local minus = btn(row, axis:upper() .. "-", 26, function()
        RR:Nudge(row.index, axis, -(tonumber(RR.nudgeStep) or 1))
    end)
    minus:SetPoint("LEFT", row, "LEFT", x, 0)
    local plus = btn(row, axis:upper() .. "+", 26, function()
        RR:Nudge(row.index, axis, tonumber(RR.nudgeStep) or 1)
    end)
    plus:SetPoint("LEFT", row, "LEFT", x + 28, 0)
    row.nudges[#row.nudges + 1] = minus
    row.nudges[#row.nudges + 1] = plus
end

-- WoW: Forever only. A Radius Farm row is a zone: its radius and its label sit
-- where the nudge buttons are (the coordinates stay typeable, Here moves it).
function W:_rowZoneBoxes(row)
    local G = RR.GrindArea
    local rad = Theme:CreateInput(row, 44, 18)
    rad:SetPoint("LEFT", row, "LEFT", 280, 0)
    rad:SetMaxLetters(3)
    rad:SetScript("OnEnterPressed", function(b)
        local ok, why = RR:SetZoneRadius(row.index, b:GetText())
        if not ok and why then say(why, "red") end
        b:ClearFocus()
        W:Refresh("edit")
    end)
    rad:SetScript("OnEscapePressed", function(b) b:ClearFocus(); W:Refresh("edit") end)
    rad:SetScript("OnEditFocusGained", function() RR:Select(row.index) end)
    local lbl = Theme:CreateInput(row, 126, 18)
    lbl:SetPoint("LEFT", row, "LEFT", 328, 0)
    lbl:SetMaxLetters(40)
    lbl:SetScript("OnEnterPressed", function(b)
        RR:SetZoneLabel(row.index, b:GetText())
        b:ClearFocus()
        W:Refresh("edit")
    end)
    lbl:SetScript("OnEscapePressed", function(b) b:ClearFocus(); W:Refresh("edit") end)
    lbl:SetScript("OnEditFocusGained", function() RR:Select(row.index) end)
    pcall(function()
        if AA.Widgets and AA.Widgets.AttachTooltip then
            AA.Widgets.AttachTooltip(rad, G.RADIUS_TIP, { title = "Zone radius" })
            AA.Widgets.AttachTooltip(lbl, G.LABEL_TIP, { title = "Zone label" })
        end
    end)
    rad:Hide(); lbl:Hide()
    row.rad, row.lbl = rad, lbl
end

function W:_makeRow(parent, r)
    local row = CreateFrame("Button", nil, parent)
    row:SetHeight(ROW_H)
    row:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -((r - 1) * ROW_H))
    row:SetPoint("RIGHT", parent, "RIGHT", -14, 0)
    local bg = row:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(1, 1, 1, (r % 2 == 0) and 0.03 or 0)
    row.bg = bg
    row:SetScript("OnClick", function() RR:Select(row.index) end)
    row.nudges = {}             -- _rowNudge fills it; a Radius Farm row hides them
    row:EnableMouseWheel(true)
    row:SetScript("OnMouseWheel", function(_, d) W:Scroll(-d * 3) end)

    local idx = row:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(idx, 10, "text_secondary")
    idx:SetPoint("LEFT", row, "LEFT", 4, 0)
    idx:SetWidth(34)
    idx:SetJustifyH("RIGHT")
    row.idx = idx

    self:_rowCoordBox(row, r, "x", 44)
    self:_rowCoordBox(row, r, "y", 122)
    self:_rowCoordBox(row, r, "z", 200)
    self:_rowNudge(row, "x", 280)
    self:_rowNudge(row, "y", 338)
    self:_rowNudge(row, "z", 396)
    if self.forever then self:_rowZoneBoxes(row) end
    btn(row, "Up", 30, function() RR:Move(row.index, -1); W:_follow() end):SetPoint("LEFT", row, "LEFT", 458, 0)
    btn(row, "Dn", 30, function() RR:Move(row.index, 1); W:_follow() end):SetPoint("LEFT", row, "LEFT", 490, 0)
    btn(row, "Here", 40, function() RR:SetToCurrent(row.index) end):SetPoint("LEFT", row, "LEFT", 524, 0)
    btn(row, "X", 22, function() RR:Remove(row.index) end, "red"):SetPoint("LEFT", row, "LEFT", 568, 0)
    row:Hide()
    return row
end

function W:_buildTable(f, y)
    local head = {
        { "#", 20 }, { "X", 70 }, { "Y", 148 }, { "Z", 226 },
        { "nudge X", 282 }, { "nudge Y", 340 }, { "nudge Z", 398 }, { "order", 470 },
    }
    self.headTrail, self.headZone = {}, {}
    for _, h in ipairs(head) do
        local l = UI.Label(f, { label = h[1], size = 10, color = "text_dim" })
        l:SetPoint("TOPLEFT", f, "TOPLEFT", 12 + h[2], y)
        if h[2] >= 282 and h[2] < 470 then self.headTrail[#self.headTrail + 1] = l end
    end
    -- WoW: Forever only: a Radius Farm's columns over the radius / label boxes.
    if self.forever then
        for _, h in ipairs({ { "radius (yd)", 282 }, { "label", 330 } }) do
            local l = UI.Label(f, { label = h[1], size = 10, color = "text_dim" })
            l:SetPoint("TOPLEFT", f, "TOPLEFT", 12 + h[2], y)
            l:Hide()
            self.headZone[#self.headZone + 1] = l
        end
    end
    y = y - 16

    local list = CreateFrame("Frame", nil, f, "BackdropTemplate")
    list:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    list:SetSize(WIN_W - 24, ROWS * ROW_H + 4)
    list:SetBackdrop({ bgFile = WHITE, edgeFile = WHITE, edgeSize = 1 })
    list:SetBackdropColor(0, 0, 0, 0.3)
    list:SetBackdropBorderColor(1, 1, 1, 0.08)
    list:EnableMouseWheel(true)
    list:SetScript("OnMouseWheel", function(_, d) W:Scroll(-d * 3) end)
    self.list = list

    self.rows = {}
    for r = 1, ROWS do self.rows[r] = self:_makeRow(list, r) end

    -- Scrollbar: a track you click to jump, and a thumb sized to the view.
    local track = CreateFrame("Button", nil, list)
    track:SetPoint("TOPRIGHT", list, "TOPRIGHT", -2, -2)
    track:SetPoint("BOTTOMRIGHT", list, "BOTTOMRIGHT", -2, 2)
    track:SetWidth(8)
    local tbg = track:CreateTexture(nil, "BACKGROUND")
    tbg:SetAllPoints()
    tbg:SetColorTexture(1, 1, 1, 0.05)
    local thumb = track:CreateTexture(nil, "OVERLAY")
    thumb:SetWidth(8)
    thumb:SetColorTexture(0.3, 0.75, 1, 0.6)
    track:SetScript("OnClick", function(s)
        local _, cy = GetCursorPosition()
        local scale = s:GetEffectiveScale() or 1
        local top, h = s:GetTop() or 0, s:GetHeight() or 1
        local frac = math.max(0, math.min(1, (top - cy / scale) / h))
        W:ScrollTo(math.floor(frac * math.max(0, #RR.points - ROWS) + 0.5))
    end)
    self.track, self.thumb = track, thumb

    self.emptyTrail = "No points yet -- press Record and move along the route, or Add my position."
    self.emptyText = UI.Label(list, { label = self.emptyTrail, size = 10, color = "text_dim" })
    self.emptyText:SetPoint("CENTER", list, "CENTER", 0, 0)
    return y - (ROWS * ROW_H + 10)
end

-- ============================================================ blacklist (no-go) list
-- WoW: Forever only. A compact second table under the main list: places the bot
-- will not go or fight in. Own scroll offset (BLACK_ROWS visible); shown on a
-- Grinding route of either style (_applyGrindBar), hidden everywhere else.

local function blackTip(key, fallback)
    local G = RR.GrindArea
    return (G and G[key]) or fallback
end

function W:_makeBlackRow(parent, r)
    local row = CreateFrame("Frame", nil, parent)
    row:SetHeight(ROW_H)
    row:SetPoint("TOPLEFT", parent, "TOPLEFT", 12, parent.blackTop - ((r - 1) * ROW_H))
    row:SetWidth(WIN_W - 24)
    row:EnableMouseWheel(true)
    row:SetScript("OnMouseWheel", function(_, d) W:ScrollBlack(-d) end)
    row.idx = row:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(row.idx, 10, "text_secondary")
    row.idx:SetPoint("LEFT", row, "LEFT", 4, 0)
    row.idx:SetWidth(24)
    row.idx:SetJustifyH("RIGHT")
    row.pos = row:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(row.pos, 10, "text_secondary")
    row.pos:SetPoint("LEFT", row, "LEFT", 34, 0)
    row.pos:SetWidth(150)
    row.pos:SetJustifyH("LEFT")
    local rad = Theme:CreateInput(row, 44, 18)
    rad:SetPoint("LEFT", row, "LEFT", 190, 0)
    rad:SetMaxLetters(3)
    rad:SetScript("OnEnterPressed", function(b)
        local ok, why = RR:SetBlacklistRadius(row.index, b:GetText())
        if not ok and why then say(why, "red") end
        b:ClearFocus()
        W:_paintBlackRows()   -- a clamped or unchanged value must still repaint
    end)
    rad:SetScript("OnEscapePressed", function(b) b:ClearFocus(); W:_paintBlackRows() end)
    local lbl = Theme:CreateInput(row, 200, 18)
    lbl:SetPoint("LEFT", row, "LEFT", 240, 0)
    lbl:SetMaxLetters(40)
    lbl:SetScript("OnEnterPressed", function(b)
        RR:SetBlacklistLabel(row.index, b:GetText())
        b:ClearFocus()
        W:_paintBlackRows()
    end)
    lbl:SetScript("OnEscapePressed", function(b) b:ClearFocus(); W:_paintBlackRows() end)
    pcall(function()
        if AA.Widgets and AA.Widgets.AttachTooltip then
            AA.Widgets.AttachTooltip(rad, blackTip("BLACKRADIUS_TIP", "A place the bot will not go or fight in."), { title = "No-go radius" })
            AA.Widgets.AttachTooltip(lbl, blackTip("BLACKLABEL_TIP", "A name for this no-go zone."), { title = "No-go label" })
        end
    end)
    row.rad, row.lbl = rad, lbl
    row.rm = btn(row, "X", 22, function()
        if row.index then RR:RemoveBlacklist(row.index) end
    end, "red")
    row.rm:SetPoint("LEFT", row, "LEFT", 446, 0)
    row:Hide()
    return row
end

function W:_buildBlackPanel(f, y)
    local G = RR.GrindArea
    local objs = {}
    self.blackObjs = objs
    local function keep(o) objs[#objs + 1] = o; return o end
    keep(UI.Label(f, { label = "No-go zones", size = 10 })):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y - 4)
    self.blackBtn = keep(btn(f, "Add blacklist here", 112, function()
        local ok, why = RR:AddBlacklistCurrent()
        if ok then say("No-go zone added here.", "green")
        else say("Could not add a no-go zone: " .. tostring(why or "unknown"), "red") end
    end))
    self.blackBtn:SetPoint("TOPLEFT", f, "TOPLEFT", 90, y)
    pcall(function()
        if AA.Widgets and AA.Widgets.AttachTooltip then
            AA.Widgets.AttachTooltip(self.blackBtn, blackTip("BLACKADD_TIP", "A place the bot will not go or fight in."))
        end
    end)
    self.blackTargetBtn = keep(btn(f, "Add at target", 92, function()
        local ok, why = RR:AddBlacklistTarget()
        if ok then say("No-go zone added at your target.", "green")
        else say("Could not add a no-go zone: " .. tostring(why or "unknown"), "red") end
    end))
    self.blackTargetBtn:SetPoint("TOPLEFT", f, "TOPLEFT", 206, y)
    pcall(function()
        if AA.Widgets and AA.Widgets.AttachTooltip then
            AA.Widgets.AttachTooltip(self.blackTargetBtn, blackTip("BLACKTARGET_TIP",
                "Target a mob or NPC, then press this: a no-go zone is centred on it, named after it."))
        end
    end)
    keep(UI.Label(f, { label = "New radius (yd)", size = 10 })):SetPoint("TOPLEFT", f, "TOPLEFT", 310, y - 4)
    -- A raw Theme input, as the new-zone radius box (the model clamps).
    local box = Theme:CreateInput(f, 40, 18)
    pcall(function() box:SetNumeric(true) end)
    box:SetMaxLetters(3)
    box:SetText(tostring(RR:GetGrindArgs().blackradius))
    local function commit(b)
        local ok, why = RR:SetGrindArg("blackradius", b:GetText())
        if not ok and why then say(why, "red") end
        b:SetText(tostring(RR:GetGrindArgs().blackradius))
    end
    box:SetScript("OnEnterPressed", function(b) commit(b); b:ClearFocus() end)
    box:SetScript("OnEditFocusLost", commit)
    box:SetScript("OnEscapePressed", function(b) b:SetText(tostring(RR:GetGrindArgs().blackradius)); b:ClearFocus() end)
    pcall(function()
        if AA.Widgets and AA.Widgets.AttachTooltip then
            AA.Widgets.AttachTooltip(box, blackTip("BLACKNEW_TIP", "The radius a new no-go zone starts with."))
        end
    end)
    box:SetPoint("TOPLEFT", f, "TOPLEFT", 396, y - 2)
    self.blackRadiusBox = keep(box)
    y = y - 24
    for _, h in ipairs({ { "#", 18 }, { "position", 46 }, { "radius", 202 }, { "label", 252 } }) do
        keep(UI.Label(f, { label = h[1], size = 10, color = "text_dim" })):SetPoint("TOPLEFT", f, "TOPLEFT", 12 + h[2], y)
    end
    y = y - 16
    f.blackTop = y
    self.blackOffset = 0
    self.blackRows = {}
    for r = 1, BLACK_ROWS do self.blackRows[r] = self:_makeBlackRow(f, r) end
    self.blackEmpty = UI.Label(f, { label = "No no-go zones - stand in one and press Add blacklist here.",
        size = 10, color = "text_dim" })
    self.blackEmpty:SetPoint("TOPLEFT", f, "TOPLEFT", 16, y - 4)
    self.blackEmpty:Hide()
    for _, o in ipairs(objs) do o:Hide() end
    return y - (BLACK_ROWS * ROW_H + 4)
end

function W:ScrollBlack(delta)
    local n = #RR:GetBlacklist()
    self.blackOffset = math.max(0, math.min(math.max(0, n - BLACK_ROWS), (self.blackOffset or 0) + delta))
    self:_paintBlackRows()
end

function W:_paintBlackRows()
    if not self.blackRows then return end
    local on = self.blackPanelOn == true
    local list = on and RR:GetBlacklist() or {}
    local n = #list
    self.blackOffset = math.max(0, math.min(math.max(0, n - BLACK_ROWS), self.blackOffset or 0))
    for r = 1, BLACK_ROWS do
        local row, i = self.blackRows[r], (self.blackOffset or 0) + r
        local b = list[i]
        if b then
            row.index = i
            row.idx:SetText(tostring(i))
            row.pos:SetText(string.format("%.1f, %.1f", tonumber(b.x) or 0, tonumber(b.y) or 0))
            if not row.rad:HasFocus() then row.rad:SetText(tostring(b.radius or "")) end
            if not row.lbl:HasFocus() then row.lbl:SetText(b.label or "") end
            row:Show()
        else
            row.index = nil
            row:Hide()
        end
    end
    if self.blackEmpty then self.blackEmpty:SetShown(on and n == 0) end
end

function W:ScrollTo(offset)
    local maxOff = math.max(0, #RR.points - ROWS)
    self.offset = math.max(0, math.min(maxOff, tonumber(offset) or 0))
    self:_paintRows()
end

function W:Scroll(delta) self:ScrollTo(self.offset + delta) end

-- Keep the selected point on screen after a move.
function W:_follow()
    local s = RR.selected
    if not s then return end
    if s <= self.offset then self:ScrollTo(s - 1)
    elseif s > self.offset + ROWS then self:ScrollTo(s - ROWS) end
end

function W:_paintRows()
    if not self.rows then return end
    local pts, n = RR.points, #RR.points
    local zones = self.zoneMode == true
    for r = 1, ROWS do
        local row, i = self.rows[r], self.offset + r
        local p = pts[i]
        if p then
            row.index = i
            row.idx:SetText(tostring(i))
            for a, axis in ipairs({ "x", "y", "z" }) do
                if not row[axis]:HasFocus() then row[axis]:SetText(coordText(p[a])) end
            end
            if self.forever and row.rad then
                row.rad:SetShown(zones); row.lbl:SetShown(zones)
                for _, b in ipairs(row.nudges or {}) do b:SetShown(not zones) end
                if zones then
                    if not row.rad:HasFocus() then row.rad:SetText(tostring(RR:ZoneRadius(i) or "")) end
                    if not row.lbl:HasFocus() then row.lbl:SetText(p.label or "") end
                end
            end
            if i == RR.selected then row.bg:SetColorTexture(1, 0.82, 0, 0.18)
            else row.bg:SetColorTexture(1, 1, 1, (r % 2 == 0) and 0.03 or 0) end
            row:Show()
        else
            row.index = nil
            row:Hide()
        end
    end
    self.emptyText:SetShown(n == 0)
    if self.forever then
        self.emptyText:SetText(zones and RR.GrindArea.EMPTY_ZONES or self.emptyTrail)
    end
    local h = self.track:GetHeight() or (ROWS * ROW_H)
    if n <= ROWS then
        self.thumb:Hide()
    else
        local th = math.max(16, h * ROWS / n)
        self.thumb:SetHeight(th)
        self.thumb:ClearAllPoints()
        self.thumb:SetPoint("TOP", self.track, "TOP", 0, -((h - th) * self.offset / (n - ROWS)))
        self.thumb:Show()
    end
end

-- ============================================================ file bar

function W:_routeOptions()
    local opts = {}
    for _, r in ipairs(AA.Routes and AA.Routes:List() or {}) do
        local count = RR.GrindArea and RR.GrindArea.CountText and RR.GrindArea.CountText(r) or tostring(r.points or 0)
        opts[#opts + 1] = { key = r.key, label = string.format("[%s] %s (%s)", r.purpose, tostring(r.name), count) }
    end
    return opts
end

function W:_buildFileBar(f)
    local y = 12
    self.loadDD = UI.Dropdown(f, { width = 250, options = self:_routeOptions(), placeholder = "Load a saved route...",
        onChange = function(k)
            if not k or k == RR.key then return end
            if RR.dirty and #RR.points > 0 and not confirmed("load:" .. k, "Unsaved changes -- pick the route again to discard them.") then
                W.loadDD:SetValue(nil)
                return
            end
            local ok, err = RR:Load(k)
            if ok then W:ScrollTo(0); say("Loaded.", "green") else say("Load failed: " .. tostring(err), "red") end
        end })
    self.loadDD:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, y + 22)
    btn(f, "Refresh", 62, function() W.loadDD:SetOptions(W:_routeOptions()) end)
        :SetPoint("LEFT", self.loadDD, "RIGHT", 4, 0)
    btn(f, "New", 50, function()
        if RR.dirty and #RR.points > 0 and not confirmed("new", "Unsaved changes -- click New again to discard them.") then return end
        RR:New(); W:ScrollTo(0); W.loadDD:SetValue(nil); say("New route.")
    end):SetPoint("LEFT", self.loadDD, "RIGHT", 70, 0)
    btn(f, "Delete file", 80, function()
        if not RR.key then say("This route has not been saved.", "red"); return end
        if not confirmed("delete", "Click Delete file again to delete it from disk.") then return end
        local ok, err = RR:DeleteSaved()
        W.loadDD:SetOptions(W:_routeOptions())
        say(ok and "Route file deleted (the points are still here -- Save writes a new file)." or ("Delete failed: " .. tostring(err)),
            ok and "gold" or "red")
    end, "red"):SetPoint("LEFT", self.loadDD, "RIGHT", 124, 0)
    -- The route's service slots (grinding v1). Only where services.lua loaded
    -- -- the classic gate in script.lua -- so the button cannot open nothing.
    if RR.ServicesWindow then
        btn(f, "Services...", 64, function() RR.ServicesWindow:Toggle() end)
            :SetPoint("LEFT", self.loadDD, "RIGHT", 208, 0)
    end
    local save = Theme:CreateButton(f, "Save", 110, 24)
    save:SetColor("green")
    save:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, y + 20)
    save:SetScript("OnClick", function() W:SaveRoute() end)

    self.msg = UI.Label(f, { size = 10, color = "text_secondary", width = WIN_W - 24, wrap = false })
    self.msg:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, y - 2)
end

-- Save (the big window's Save button and the mini bar's).
function W:SaveRoute()
    pcall(function() W.nameBox:ClearFocus(); W.descBox:ClearFocus() end)
    local key, err = RR:Save()
    if key then
        pcall(function()
            W.loadDD:SetOptions(W:_routeOptions())
            W.loadDD:SetValue(key)
        end)
        say("Saved -- Fishing, Gatherer and Mount Farms can now pick it (" .. key .. ").", "green")
    else
        say("Not saved: " .. tostring(err), "red")
    end
end

-- ============================================================ mini bar
-- The minimise button (title bar) swaps the big window for a small recording
-- bar: Record / Stop, Add point, Delete last, Undo, Save, and a status line.
-- While minimised the route still draws in the world (RR.windowShown stays
-- true) and Draw on map stays as it was; closing the bar is closing the window.

local CFG_MINI_POS = "routerecorder.mini_pos"
local CFG_MINI = "routerecorder.minimised"
local MINI_W, MINI_H = 452, 76

-- A title-bar glyph button in the close button's style.
local function glyphButton(parent, glyph, tip, onClick)
    local b = CreateFrame("Button", nil, parent)
    b:SetSize(20, 20)
    local fs = b:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(fs, 14, "text_dim")
    fs:SetPoint("CENTER", 0, 0)
    fs:SetText(glyph)
    b:SetScript("OnEnter", function(s)
        fs:SetTextColor(1, 0.82, 0)
        pcall(function()
            if AA.Widgets and AA.Widgets.ShowTooltip then AA.Widgets.ShowTooltip(s, tip) end
        end)
    end)
    b:SetScript("OnLeave", function()
        Theme:SetFont(fs, 14, "text_dim")
        pcall(function() if AA.Widgets and AA.Widgets.HideTooltip then AA.Widgets.HideTooltip() end end)
    end)
    b:SetScript("OnClick", onClick)
    return b
end
W._glyph = glyphButton

local function setConfig(key, value)
    pcall(function() if AA.Config then AA.Config:Set(key, value) end end)
end

function W:_buildMini()
    if self.mini then return self.mini end
    local m = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    m:SetSize(MINI_W, MINI_H)
    m:SetFrameStrata("DIALOG")
    m:SetToplevel(true)
    m:SetClampedToScreen(true)
    m:EnableMouse(true)
    m:SetMovable(true)
    m:RegisterForDrag("LeftButton")
    m:SetScript("OnDragStart", function(s) s:StartMoving() end)
    m:SetScript("OnDragStop", function(s)
        s:StopMovingOrSizing()
        local x, y = s:GetLeft(), s:GetTop()
        if x and y then setConfig(CFG_MINI_POS, { x = x, y = y }) end
    end)
    m:SetBackdrop({ bgFile = WHITE, edgeFile = WHITE, edgeSize = 1 })
    m:SetBackdropColor(0.04, 0.055, 0.09, 0.97)
    m:SetBackdropBorderColor(1, 0.82, 0, 0.6)
    local pos = AA.Config and AA.Config:Get(CFG_MINI_POS)
    if type(pos) == "table" and pos.x and pos.y then
        m:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", pos.x, pos.y)
    else
        m:SetPoint("TOP", UIParent, "TOP", 0, -120)
    end
    m:Hide()
    m:SetScript("OnShow", function() RR.windowShown = true; W:_refreshMini() end)
    m:SetScript("OnHide", function()
        if W._swapping then return end
        RR.windowShown = false
        if AA.RouteMapDraw then AA.RouteMapDraw:SetEnabled(false) end
    end)
    self.mini = m

    local title = UI.Label(m, { label = "Route Recorder", size = 10, color = "gold" })
    title:SetPoint("TOPLEFT", m, "TOPLEFT", 8, -7)
    self.miniStatus = UI.Label(m, { size = 10, color = "text_secondary", width = MINI_W - 160, wrap = false })
    self.miniStatus:SetPoint("TOPLEFT", m, "TOPLEFT", 110, -7)
    local close = Theme:CreateCloseButton(m)
    close:SetPoint("TOPRIGHT", m, "TOPRIGHT", -2, -2)
    close:SetScript("OnClick", function() W:Hide() end)
    glyphButton(m, "+", "Expand to the full Route Recorder", function() W:Restore() end)
        :SetPoint("RIGHT", close, "LEFT", -2, 0)

    local rec = Theme:CreateButton(m, "Record", 104, 22)
    rec:SetColor("green")
    rec:SetPoint("TOPLEFT", m, "TOPLEFT", 8, -24)
    rec:SetScript("OnClick", function()
        if W.recWhy then say(W.recWhy, "gold"); return end
        pcall(function() RR:ToggleRecording() end)
        say(RR.recording and "Recording -- move along the route." or "Recording stopped.",
            RR.recording and "green" or nil)
    end)
    self.miniRec = rec
    local x = 116
    local function add(label, w, fn, color)
        local b = UI.Button(m, { label = label, width = w, height = 22, fontSize = 10, color = color, onClick = fn })
        b:SetPoint("TOPLEFT", m, "TOPLEFT", x, -24)
        x = x + w + 4
        return b
    end
    add("Add point", 70, function()
        if RR:AddCurrent() then say("Point added.", "green") else say("Position unreadable.", "red") end
    end)
    add("Delete last", 78, function()
        if RR:Remove(#RR.points) then say(("Last point removed (%d left)."):format(#RR.points))
        else say("No points to remove.") end
    end, "red")
    add("Undo", 50, function() if RR:Undo() then say("Undone.") else say("Nothing to undo.") end end)
    add("Save", 106, function() W:SaveRoute() end, "green")

    self.miniMsg = UI.Label(m, { size = 10, color = "text_secondary", width = MINI_W - 16, wrap = false })
    self.miniMsg:SetPoint("TOPLEFT", m, "TOPLEFT", 8, -54)
    return m
end

function W:_refreshMini()
    if not (self.mini and self.mini:IsShown()) then return end
    if self.forever then
        self.recWhy = RR.RecordBlockedReason and RR:RecordBlockedReason() or nil
        if self.recWhy then self.miniRec:Disable() else self.miniRec:Enable() end
    end
    if RR.recording then
        self.miniRec:SetLabel("Stop"); self.miniRec:SetColor("red")
    else
        self.miniRec:SetLabel("Record"); self.miniRec:SetColor("green")
    end
    self.miniStatus:SetText(string.format("%s  %d pts  %.0f yd%s",
        RR.recording and "|cff55ff55REC|r" or "Stopped", #RR.points, RR:Length(),
        RR.dirty and "  |cffffd100unsaved|r" or ""))
end

function W:Minimise()
    self:Build()
    self:_buildMini()
    self._swapping = true
    self.frame:Hide()
    self._swapping = false
    setConfig(CFG_MINI, true)
    self.mini:Show()
end

function W:Restore()
    self:Build()
    self._swapping = true
    if self.mini then self.mini:Hide() end
    self._swapping = false
    setConfig(CFG_MINI, false)
    self.frame:Show()
end

-- ============================================================ refresh

function W:Refresh(why)
    if not (self.frame and self.frame:IsShown()) then return end
    local m = RR.meta
    -- WoW: Forever only: a Radius Farm's rows are zones (radius + label in
    -- place of the nudges) and its settings take the trail-only slots.
    if self.forever then self:_applyGrindBar() end
    if why ~= "point" and why ~= "select" and why ~= "edit" then
        if not self.nameBox:HasFocus() then self.nameBox:SetText(m.name or "") end
        if not self.descBox:HasFocus() then self.descBox:SetText(m.description or "") end
        self.purposeDD:SetValue(m.purpose)
        self.expDD:SetValue(m.expansion)
        self.loopCB:SetChecked(m.loop ~= false)
    end
    self.zoneText:SetText(string.format("Zone: %s  (uiMap %s, map %s)   Passes through: %s",
        (m.zone ~= "" and m.zone or "not captured"), tostring(m.uimap), tostring(m.map),
        (#m.zones > 0 and table.concat(m.zones, ", ") or "--")))

    if RR.recording then
        self.recBtn:SetLabel("Stop recording"); self.recBtn:SetColor("red")
    else
        self.recBtn:SetLabel("Record"); self.recBtn:SetColor("green")
    end
    if self.forever then   -- Forever only; retail never touches the button state
        if self.recWhy then self.recBtn:Disable() else self.recBtn:Enable() end
    end
    self.statusText:SetText(string.format("%s   %d points   %.0f yd   %s%s",
        RR.recording and "|cff55ff55RECORDING|r" or "Stopped",
        #RR.points, RR:Length(),
        RR.key and ("file " .. RR.key:gsub("^user:", "")) or "not saved",
        RR.dirty and "  |cffffd100(unsaved changes)|r" or ""))
    if self.mapBtn then
        local on = AA.RouteMapDraw and AA.RouteMapDraw:Enabled() or false
        pcall(function()
            self.mapBtn:SetLabel(on and "Drawing: ON" or "Draw on map")
            self.mapBtn:SetColor(on and "green" or "gold")
        end)
    end
    self.selText:SetText(RR.selected and ("Selected: #" .. RR.selected) or "Selected: none")
    if RR.recording and why == "point" then
        self.offset = math.max(0, #RR.points - ROWS)   -- follow the newest point
    elseif why == "loaded" or why == "new" then
        self.offset = 0
    end
    self:ScrollTo(self.offset)
end

-- WoW: Forever only (self.areaCard / self.purposeHint exist only there). On a
-- Grinding route: the Grind style row is up with its hint; on a Radius Farm
-- Record is greyed with its reason and the trail-only bits of the Record bar
-- step aside; a Looped Route is the normal recorder plus its step strip.
-- Anywhere else all of it is as it always was.
function W:_applyGrindBar()
    local why = RR.RecordBlockedReason and RR:RecordBlockedReason() or nil
    self.recWhy = why
    if self.purposeHint then self.purposeHint:SetText(RR.GrindHint and RR:GrindHint() or "") end
    if self.styleObjs then
        local grinding = RR.IsGrindingRoute and RR:IsGrindingRoute() or false
        local style = RR.GrindStyle and RR:GrindStyle() or nil
        for _, o in ipairs(self.styleObjs) do o:SetShown(grinding) end
        for k, b in pairs(self.styleBtns) do b:SetSelected(style == k) end
        local loop = style == "loop"
        self.loopStrip:SetShown(loop)
        if loop then
            local G = RR.GrindArea
            for i, st in ipairs(RR:GrindSteps()) do
                local row = self.loopRows[i]
                row.done = st.done
                row.text:SetText(st.text)
                row.tick:SetText(st.done and "[x]" or "[ ]")
                if G.Paint then
                    G.Paint(row.tick, st.done and "green" or "text_dim")
                    G.Paint(row.text, st.done and "text_primary" or "text_dim")
                end
            end
        end
    end
    -- A Radius Farm: the zone settings take the trail-only slots (Point every,
    -- the status line); Loop stays -- it decides how the zones are cycled.
    local trail = why == nil
    for _, o in ipairs({ self.spacingLbl, self.spacingBox, self.statusText }) do
        if o then o:SetShown(trail) end
    end
    local zones = RR.CanGrindCentre and RR:CanGrindCentre() or false
    self.zoneMode = zones
    if self.loopCB then
        self.loopCB:SetShown(true)
        -- The checkbox's own label FontString (theme.lua CreateCheckbox: _label).
        pcall(function()
            local fs = self.loopCB._label
            if fs and fs.SetText then
                fs:SetText(zones and "Loop (last zone back to zone 1)" or "Loop (last point back to first)")
            end
        end)
    end
    -- No-go zones: a Grinding route of either style, Forever only.
    if self.blackObjs then
        local on = RR.IsGrindingRoute and RR:IsGrindingRoute() or false
        self.blackPanelOn = on
        for _, o in ipairs(self.blackObjs) do o:SetShown(on) end
        if on and self.blackRadiusBox then
            pcall(function()
                if not self.blackRadiusBox:HasFocus() then
                    self.blackRadiusBox:SetText(tostring(RR:GetGrindArgs().blackradius))
                end
            end)
        end
        self:_paintBlackRows()
    end
    for _, o in ipairs(self.zoneObjs or {}) do o:SetShown(zones) end
    for _, o in ipairs(self.headZone or {}) do o:SetShown(zones) end
    for _, o in ipairs(self.headTrail or {}) do o:SetShown(not zones) end
    if zones and self.zoneObjs then
        local a = RR:GetGrindArgs()
        W._zoneBusy = true
        pcall(function()
            if not self.zoneRadiusBox:HasFocus() then self.zoneRadiusBox:SetText(tostring(a.radius)) end
            if not self.zoneArriveBox:HasFocus() then self.zoneArriveBox:SetText(tostring(a.arrive)) end
            if not self.zoneMoveBox:HasFocus() then self.zoneMoveBox:SetText(tostring(a.moveon)) end
            self.zoneBackCB:SetChecked(a.back)
            self.zoneStatus:SetText(RR.GrindArea.StatusText(#RR.points, RR.dirty))
        end)
        W._zoneBusy = false
    end
end

-- Show opens whichever form was last used (big window or mini bar).
function W:Show()
    local mini = AA.Config and AA.Config:Get(CFG_MINI) == true
    if mini then self:Minimise() else self:Restore() end
end
function W:Hide()
    if self.frame then self.frame:Hide() end
    if self.mini then self.mini:Hide() end
end
function W:IsShown()
    return (self.frame and self.frame:IsShown()) or (self.mini and self.mini:IsShown()) or false
end
function W:Toggle()
    if self:IsShown() then self:Hide() else self:Show() end
end

return W
