-- aa/ui/panels/objects_popout.lua
-- Detached larger window showing detailed object information.
-- Ported from V1 gui/panels/objects_popout.lua.
--
-- Same 11 columns, same sortable headers, same draggable window. It shares
-- ObjectsPanel.GatherAll(), so the data source is the new object manager and
-- the SetFocus-per-object read path is gone here too -- see objects.lua's
-- header for why that mattered.
--
-- The CLASS / RANK / TARGET / CMB columns come from the engine's object attributes
-- rather than UnitClass("focus") etc. Each is read individually and guarded, so
-- an attribute NilName does not carry leaves the cell blank instead of
-- taking the window down with it.
local Host, AA = ...

local Theme = AA.Theme
local c = Theme.c

local ROW_HEIGHT = 16
local SCROLLBAR_WIDTH = 6

local ObjectsPopout = {
    _frame = nil,
    _rows = {},
    _filter = "",
    _scrollOffset = 0,
    _lastData = {},
    _sortKey = "dist",
    _sortAsc = true,
    _maxVisibleRows = 0,
    _rowsCreated = false,
}

-- { key, label, width, justify } -- x positions are COMPUTED, never fixed.
--
-- They used to be hardcoded offsets, which meant a hidden column left a hole
-- the width of the column it used to occupy. Positions are now laid out left to
-- right over the VISIBLE columns only (see _relayout), so toggling one closes
-- the gap instead of leaving one.
local COLUMNS = {
    -- === ADD TO ESP =====================================================
    --
    -- Owner, 2026-09-25: "in object manager ... can we add a button in the
    -- table of objects 'Add too ESP'" -- then, after the first attempt: "object
    -- manager popout laso doesnt have the + for add to esp".
    --
    -- It did not, because the first attempt put the button in
    -- aa/ui/panels/objects.lua's inline row builder -- which `isAction = true`
    -- makes UNREACHABLE (that file says so itself: "Create below is never
    -- called"). The pop-out IS the object table; the inline one is a retained
    -- fallback behind a flag. Same button lives in both now, so flipping that
    -- flag back does not lose it.
    --
    -- A COLUMN rather than a pinned button, because this table scrolls
    -- HORIZONTALLY: anything anchored to the row's edge would sit on top of
    -- whichever column happened to scroll under it. _applyHScroll already
    -- repositions everything in row.cells by key and only calls ClearAllPoints
    -- / SetPoint / Show / Hide -- all of which a Button answers -- so a Button
    -- stored there is carried along for free.
    --
    -- Sorting by this header falls through to distance (makeSorter's else
    -- branch), which is harmless.
    { key = "esp",      label = "ESP",      width = 24,  justify = "LEFT" },
    { key = "type",     label = "TYPE",     width = 62,  justify = "LEFT" },
    { key = "name",     label = "NAME",     width = 130, justify = "LEFT" },
    { key = "level",    label = "LV",       width = 26,  justify = "RIGHT" },
    { key = "hp",       label = "HP",       width = 36,  justify = "RIGHT" },
    { key = "class",    label = "CLASS",    width = 80,  justify = "LEFT" },
    { key = "classify", label = "RANK",     width = 52,  justify = "LEFT" },
    { key = "target",   label = "TARGET",   width = 80,  justify = "LEFT" },
    -- CMB (UnitAffectingCombat) DROPPED on owner request 2026-07-30. It was
    -- also unreliable here: the value came from the object POINTER, and
    -- pointer-form Unit* reads do not work on NilName (measured -- see
    -- object_manager.lua TokenInfo), so it showed "-" almost always. The
    -- inspector reads it correctly because that path mints a focus token.
    { key = "pos",      label = "POSITION", width = 130, justify = "LEFT" },
    { key = "id",       label = "ID",       width = 60,  justify = "RIGHT" },
    { key = "gotype",   label = "GOTYPE",   width = 96,  justify = "LEFT" },
    { key = "dynflags", label = "DYNFLAGS", width = 70,  justify = "RIGHT" },
    { key = "dist",     label = "DIST",     width = 44,  justify = "RIGHT" },
}

local COL_GAP  = 6
local COL_LEFT = 10

-- type/name/dist are structural: the table is meaningless without them, so they
-- are not offered as toggles and always take part in the layout.
local ALWAYS = { type = true, name = true, dist = true }

local SORTABLE_KEYS = {
    type = true, name = true, level = true, hp = true,
    dist = true, class = true, id = true, gotype = true, dynflags = true,
}

-- === HORIZONTAL SCROLL ===================================================
--
-- The columns are FIXED-OFFSET FontStrings, which is why adding two of them
-- pushed the strip past the window edge. Rather than reflow (which would mean
-- recomputing every offset on every toggle), the whole strip shifts by a single
-- pixel offset and headers + cells are re-anchored together -- one number moves
-- the lot, and the fixed layout that made the columns cheap stays intact.
--
-- Driven by SHIFT+mousewheel, matching the vertical wheel already on the list,
-- plus a drag bar so it is discoverable without knowing the modifier.
-- Is a column currently shown? Structural ones always are.
local function colVisible(key)
    if ALWAYS[key] then return true end
    local F = AA.ObjectsFilter
    if not F then return true end
    return F:ColumnVisible(key)
end

-- Pack the VISIBLE columns left to right and record where each one starts.
-- Returns a signature so callers can tell whether the visible set changed
-- without diffing the layout itself.
function ObjectsPopout:_relayout()
    local x, layout, sig = COL_LEFT, {}, {}
    for _, col in ipairs(COLUMNS) do
        if colVisible(col.key) then
            layout[col.key] = x
            x = x + col.width + COL_GAP
            sig[#sig + 1] = col.key
        end
    end
    self._layout = layout
    self._contentW = x + 4
    self._colSig = table.concat(sig, ",")
    -- A narrower table may leave the view scrolled past the new end.
    local max = math.max(0, self._contentW - self:_visibleW())
    if (self._hScroll or 0) > max then self._hScroll = max end
    return self._colSig
end

function ObjectsPopout:_visibleW()
    return (self._frame and self._frame:GetWidth() or 820) - (SCROLLBAR_WIDTH + 20)
end

local function hMax(self)
    return math.max(0, (self._contentW or 0) - self:_visibleW())
end

function ObjectsPopout:_applyHScroll()
    local off = self._hScroll or 0
    local layout = self._layout or {}

    for _, hdr in ipairs(self._headers or {}) do
        local x = layout[hdr.key]
        if x then
            hdr.btn:ClearAllPoints()
            hdr.btn:SetPoint("TOPLEFT", self._frame, "TOPLEFT", x - off, hdr.y)
            hdr.btn:Show()
        else
            hdr.btn:Hide()   -- hidden columns take NO space
        end
    end

    for _, row in ipairs(self._rows or {}) do
        for _, col in ipairs(COLUMNS) do
            local fs = row.cells[col.key]
            if fs then
                local x = layout[col.key]
                if x then
                    fs:ClearAllPoints()
                    fs:SetPoint("LEFT", row.rowBtn, "LEFT", x - 8 - off, 0)
                    fs:Show()
                else
                    fs:Hide()
                end
            end
        end
    end

    if self._hThumb then
        local max = hMax(self)
        local track = (self._hTrack and self._hTrack:GetWidth() or 100)
        local content = math.max(1, self._contentW or 1)
        local frac = (max > 0) and (off / max) or 0
        local tw = math.max(30, track * math.min(1, self:_visibleW() / content))
        self._hThumb:SetWidth(tw)
        self._hThumb:ClearAllPoints()
        self._hThumb:SetPoint("LEFT", self._hTrack, "LEFT", frac * (track - tw), 0)
        -- No overflow means nothing to drag; hiding it says so plainly.
        if max <= 0 then self._hTrack:Hide() else self._hTrack:Show() end
    end
end

function ObjectsPopout:_scrollH(delta)
    local max = hMax(self)
    self._hScroll = math.max(0, math.min(max, (self._hScroll or 0) + delta))
    self:_applyHScroll()
end

local function typeColors()
    return (AA.ObjectsPanel and AA.ObjectsPanel.TYPE_COLORS) or {}
end
local function typeOrder()
    return (AA.ObjectsPanel and AA.ObjectsPanel.TYPE_ORDER) or {}
end

local CLASSIFY_COLORS = {
    worldboss = { 1.0, 0.5, 0.0 },
    rareelite = { 0.8, 0.5, 1.0 },
    rare      = { 0.6, 0.6, 1.0 },
    elite     = { 1.0, 0.84, 0.0 },
}

local function makeSorter(key, asc)
    local order = typeOrder()
    return function(a, b)
        local result = false
        pcall(function()
            local va, vb
            if key == "type" then
                va = order[a.type] or 99
                vb = order[b.type] or 99
            elseif key == "name" then
                va = (a.name or ""):lower()
                vb = (b.name or ""):lower()
            elseif key == "level" then
                va = tonumber(a.level) or 0
                vb = tonumber(b.level) or 0
            elseif key == "hp" then
                va = a.hp or 0
                vb = b.hp or 0
            elseif key == "class" then
                va = (a.creatureType or ""):lower()
                vb = (b.creatureType or ""):lower()
            elseif key == "combat" then
                va = a.inCombat and 1 or 0
                vb = b.inCombat and 1 or 0
            elseif key == "id" then
                va = a.npcId or 0
                vb = b.npcId or 0
            else
                va = a.dist or 0
                vb = b.dist or 0
            end
            if asc then result = va < vb else result = va > vb end
        end)
        return result
    end
end

local function fuzzyMatch(str, query)
    if AA.ObjectsPanel and AA.ObjectsPanel.fuzzyMatch then
        return AA.ObjectsPanel.fuzzyMatch(str, query)
    end
    return true
end

function ObjectsPopout:Toggle()
    if self._frame and self._frame:IsVisible() then
        self._frame:Hide()
    else
        self:Show()
    end
end

function ObjectsPopout:Show()
    if not self._frame then self:_create() end
    self._frame:Show()

    -- Opening the Object Manager IS the request for object data, so load the
    -- engine rather than showing an empty window and a scolding label.
    --
    -- Bootstrap deliberately does not load at boot ("so a failure is observed
    -- rather than turning into a boot loop"), and that still holds -- this is a
    -- deliberate user action, not a boot path. Guarded and one-shot: if the
    -- load fails, the label still explains why the window is empty.
    local host = AA.EngineHost
    if host and host.IsLoaded and not host:IsLoaded() and not self._triedLoad then
        self._triedLoad = true
        AA.Log:Info("Objects", "Loading the engine (the Object Manager was opened).")
        C_Timer.After(0, function()
            local ok, err = pcall(function() return host:Load() end)
            if not ok then
                AA.Log:Error("Objects", "Loading the engine failed: %s", tostring(err))
            end
            -- Allow another attempt on a later open if this one did not take.
            if host.IsLoaded and not host:IsLoaded() then ObjectsPopout._triedLoad = false end
        end)
    end
end

function ObjectsPopout:Hide()
    if self._frame then self._frame:Hide() end
end

local function createHeaderBtn(parent, col, yOff, panel)
    local btn = CreateFrame("Button", nil, parent)
    btn:SetHeight(14)
    -- Anchored via _applyHScroll so headers shift with the cells.
    btn:SetPoint("TOPLEFT", parent, "TOPLEFT", (panel._layout and panel._layout[col.key] or 0) - (panel._hScroll or 0), yOff)
    btn:SetWidth(col.width)

    local label = btn:CreateFontString(nil, "OVERLAY")
    label:SetFont(Theme.FONT, 9, "")
    label:SetTextColor(c("text_dim"))
    label:SetText(col.label)
    label:SetPoint(col.justify == "RIGHT" and "RIGHT"
        or (col.justify == "CENTER" and "CENTER" or "LEFT"), 0, 0)
    label:SetJustifyH(col.justify)

    if SORTABLE_KEYS[col.key] then
        btn:SetScript("OnClick", function()
            if panel._sortKey == col.key then
                panel._sortAsc = not panel._sortAsc
            else
                panel._sortKey = col.key
                panel._sortAsc = true
            end
            panel._scrollOffset = 0
        end)
        btn:SetScript("OnEnter", function() label:SetTextColor(c("cyan")) end)
        btn:SetScript("OnLeave", function()
            if panel._sortKey == col.key then
                label:SetTextColor(c("text_primary"))
            else
                label:SetTextColor(c("text_dim"))
            end
        end)
    end

    return { btn = btn, label = label, key = col.key, baseLabel = col.label,
             col = col, y = yOff }
end

function ObjectsPopout:_create()
    local W, H = 820, 500

    local f = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    f:SetSize(W, H)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    f:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8x8",
        edgeFile = "Interface\\Buttons\\WHITE8x8",
        edgeSize = 2,
    })
    f:SetBackdropColor(c("bg_deep"))
    f:SetBackdropBorderColor(c("border"))
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", f.StopMovingOrSizing)
    f:SetFrameStrata("DIALOG")
    -- CLIP TO THE WINDOW. WoW frames do not clip their children by default, so
    -- the column strip -- which is deliberately WIDER than the window now that
    -- it scrolls -- drew straight over the border and out into the UI. Guarded:
    -- SetClipsChildren is not on every frame type/build, and a missing clip is
    -- cosmetic where an error here would abort the whole window (see the
    -- OnDragUpdate note below for what that costs).
    pcall(function() f:SetClipsChildren(true) end)

    local titleBar = CreateFrame("Frame", nil, f)
    titleBar:SetPoint("TOPLEFT", 0, 0)
    titleBar:SetPoint("TOPRIGHT", 0, 0)
    titleBar:SetHeight(28)

    local icon = titleBar:CreateTexture(nil, "ARTWORK")
    icon:SetSize(16, 16)
    icon:SetPoint("LEFT", titleBar, "LEFT", 10, 0)
    icon:SetColorTexture(c("cyan"))

    local iconText = titleBar:CreateFontString(nil, "OVERLAY")
    iconText:SetFont(Theme.FONT, 8, "")
    iconText:SetPoint("CENTER", icon, "CENTER", 0, 0)
    iconText:SetText("AA")
    iconText:SetTextColor(0, 0, 0, 1)
    iconText:SetShadowOffset(0, 0)

    local title = titleBar:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(title, 12, "text_primary")
    title:SetPoint("LEFT", icon, "RIGHT", 8, 0)
    title:SetText("Object Manager")

    local closeBtn = Theme:CreateCloseButton(f)
    closeBtn:SetPoint("TOPRIGHT", f, "TOPRIGHT", -4, -4)

    -- Filter button. Opens the pane docked to this window's right edge.
    local filterBtn = Theme:CreateButton(f, "Filters", 66, 20)
    filterBtn:SetPoint("TOPRIGHT", closeBtn, "TOPLEFT", -6, -2)
    filterBtn:SetScript("OnClick", function()
        if AA.ObjectsFilter then AA.ObjectsFilter:Toggle() end
    end)

    -- Dock button. Both side panels can be dragged off to float anywhere; this
    -- is the way back, and the only one -- without it an undocked panel would
    -- have to be closed and reopened to find its way home.
    local dockBtn = Theme:CreateButton(f, "Dock", 52, 20)
    dockBtn:SetPoint("TOPRIGHT", filterBtn, "TOPLEFT", -6, 0)
    dockBtn:SetScript("OnClick", function()
        if AA.ObjectInspector then pcall(function() AA.ObjectInspector:Dock() end) end
        if AA.ObjectsFilter then pcall(function() AA.ObjectsFilter:Dock() end) end
    end)
    dockBtn:SetScript("OnEnter", function(self_)
        GameTooltip:SetOwner(self_, "ANCHOR_BOTTOMLEFT")
        GameTooltip:SetText("Re-dock Player Inspector and Filters windows")
        GameTooltip:Show()
    end)
    dockBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)

    -- The pane is anchored to this frame, so it must close with it -- an
    -- orphaned filter pane floating over the UI with its window gone is the
    -- obvious failure here.
    f:SetScript("OnHide", function()
        if AA.ObjectsFilter then pcall(function() AA.ObjectsFilter:Hide() end) end
        if AA.ObjectInspector then pcall(function() AA.ObjectInspector:Hide() end) end
    end)

    local yOff = -32

    local filterBox = Theme:CreateInput(f, 200, 20)
    filterBox:SetPoint("TOPLEFT", f, "TOPLEFT", 10, yOff)
    filterBox:SetPoint("TOPRIGHT", f, "TOPRIGHT", -60, yOff)
    filterBox:SetFont(Theme.FONT, 10, "")
    filterBox:SetMaxLetters(60)

    local placeholder = filterBox:CreateFontString(nil, "OVERLAY")
    placeholder:SetFont(Theme.FONT, 10, "")
    placeholder:SetPoint("LEFT", 8, 0)
    placeholder:SetTextColor(c("text_dim"))
    placeholder:SetText("Filter objects...")

    filterBox:SetScript("OnTextChanged", function(box)
        local text = box:GetText()
        ObjectsPopout._filter = text
        ObjectsPopout._scrollOffset = 0
        if text and text ~= "" then placeholder:Hide() else placeholder:Show() end
    end)
    filterBox:SetScript("OnEscapePressed", function(box) box:ClearFocus() end)

    local countStr = f:CreateFontString(nil, "OVERLAY")
    countStr:SetFont(Theme.FONT, 9, "")
    countStr:SetPoint("TOPRIGHT", f, "TOPRIGHT", -10, yOff - 5)
    countStr:SetTextColor(c("text_dim"))
    self._countStr = countStr

    yOff = yOff - 26

    self._headers = {}
    for _, col in ipairs(COLUMNS) do
        table.insert(self._headers, createHeaderBtn(f, col, yOff, self))
    end

    yOff = yOff - 16

    local div = Theme:CreateDivider(f)
    div:SetPoint("TOPLEFT", f, "TOPLEFT", 8, yOff)
    div:SetPoint("TOPRIGHT", f, "TOPRIGHT", -8, yOff)
    yOff = yOff - 3

    local clip = CreateFrame("Frame", nil, f)
    clip:SetPoint("TOPLEFT", f, "TOPLEFT", 0, yOff)
    clip:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -(SCROLLBAR_WIDTH + 4), 8)
    self._clipFrame = clip

    self._scrollbar = Theme:AttachListScrollbar(f, clip, {
        getTotal   = function() return #ObjectsPopout._lastData end,
        getVisible = function() return ObjectsPopout._maxVisibleRows end,
        getOffset  = function() return ObjectsPopout._scrollOffset end,
        onScroll   = function(v) ObjectsPopout._scrollOffset = v end,
    })

    -- Horizontal scrollbar. A thin draggable track under the rows -- the column
    -- strip is wider than the window now that GOTYPE and DYNFLAGS are in.
    local hTrack = CreateFrame("Frame", nil, f, "BackdropTemplate")
    hTrack:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 8, 3)
    hTrack:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -(SCROLLBAR_WIDTH + 6), 3)
    hTrack:SetHeight(6)
    hTrack:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8" })
    hTrack:SetBackdropColor(0.08, 0.08, 0.12, 1)
    self._hTrack = hTrack

    local hThumb = CreateFrame("Button", nil, hTrack)
    hThumb:SetHeight(6)
    hThumb:SetWidth(60)
    hThumb:SetPoint("LEFT", hTrack, "LEFT", 0, 0)
    local ht = hThumb:CreateTexture(nil, "ARTWORK")
    ht:SetAllPoints()
    ht:SetColorTexture(c("cyan"))
    self._hThumb = hThumb

    -- NOTE: there is no "OnDragUpdate" script in the WoW API. Setting one
    -- throws `Button:SetScript(): Doesn't have a "OnDragUpdate" script`, which
    -- aborted _create() entirely -- so the window built half-way, nothing
    -- populated and no scrolling worked. Dragging is handled by OnUpdate below.
    hThumb:RegisterForDrag("LeftButton")
    hThumb:SetScript("OnDragStart", function(self_)
        self_._dragX = select(1, GetCursorPosition())
        self_._dragFrom = ObjectsPopout._hScroll or 0
    end)
    hThumb:SetScript("OnUpdate", function(self_)
        if not self_._dragX then return end
        if not IsMouseButtonDown("LeftButton") then self_._dragX = nil return end
        local x = select(1, GetCursorPosition())
        local scale = self_:GetEffectiveScale()
        local track = hTrack:GetWidth()
        local delta = ((x - self_._dragX) / scale) / math.max(1, track - self_:GetWidth())
        ObjectsPopout._hScroll = math.max(0, math.min(hMax(ObjectsPopout),
            self_._dragFrom + delta * hMax(ObjectsPopout)))
        ObjectsPopout:_applyHScroll()
    end)

    -- SHIFT+wheel scrolls sideways; plain wheel keeps scrolling the list.
    --
    -- WRAPS the theme's handler rather than adding one to the outer frame.
    -- Theme:AttachListScrollbar puts its wheel handler on the ANCHOR (clip),
    -- which covers the rows -- so a handler on `f` would only fire in the
    -- margins, exactly where nobody scrolls. Wrapping keeps the vertical
    -- behaviour identical and adds the horizontal case in front of it.
    local prevWheel = clip:GetScript("OnMouseWheel")
    clip:EnableMouseWheel(true)
    clip:SetScript("OnMouseWheel", function(self_, delta, ...)
        if IsShiftKeyDown() then
            ObjectsPopout:_scrollH(-delta * 60)
        elseif prevWheel then
            prevWheel(self_, delta, ...)
        end
    end)

    -- Guarded, and it REPORTS. An unguarded error in _update kills the ticker
    -- outright, and the symptom is a window that simply never populates with no
    -- hint why -- which is exactly how the OnDragUpdate crash presented.
    C_Timer.NewTicker(0.5, function()
        if not f:IsVisible() then return end
        local ok, err = pcall(function() ObjectsPopout:_update() end)
        if not ok and not ObjectsPopout._warnedUpdate then
            ObjectsPopout._warnedUpdate = true
            AA.Log:Error("Objects", "Pop-out update failed: %s", tostring(err))
        end
    end)

    self._frame = f
end

function ObjectsPopout:_ensureRows()
    if self._rowsCreated then return end

    local clip = self._clipFrame
    local availHeight = clip:GetHeight()
    if not availHeight or availHeight < 10 then return end

    self._maxVisibleRows = math.floor(availHeight / ROW_HEIGHT)
    if self._maxVisibleRows < 1 then self._maxVisibleRows = 1 end

    local yOff = 0
    for i = 1, self._maxVisibleRows do
        local row = { cells = {} }

        local rowBtn = CreateFrame("Button", nil, clip)
        rowBtn:SetPoint("TOPLEFT", clip, "TOPLEFT", 8, yOff)
        rowBtn:SetPoint("TOPRIGHT", clip, "TOPRIGHT", -8, yOff)
        rowBtn:SetHeight(ROW_HEIGHT)
        rowBtn:EnableMouse(true)
        rowBtn:RegisterForClicks("AnyUp")

        local highlight = rowBtn:CreateTexture(nil, "BACKGROUND")
        highlight:SetAllPoints()
        highlight:SetColorTexture(1, 1, 1, 0.04)
        highlight:Hide()

        rowBtn:SetScript("OnEnter", function() highlight:Show() end)
        rowBtn:SetScript("OnLeave", function() highlight:Hide() end)
        -- CLICK = INSPECT. Nothing else.
        --
        -- It used to target the row's object, which was wrong on two counts:
        -- it crashed (Unlock("TargetUnit") recursed to a C stack overflow --
        -- see objects.lua targetObject), and targeting is a DISRUPTIVE side
        -- effect nobody asked for. It changes what the player is actually
        -- targeting mid-fight, and a bot retargeting on its own is a detection
        -- surface.
        --
        -- The inspector needs none of it: it mints a focus token, reads, and
        -- hands the previous focus straight back. Reading an object should not
        -- change the game state, and now it does not.
        rowBtn:SetScript("OnClick", function()
            local entry = row._entry
            if entry and entry.obj and AA.ObjectInspector then
                AA.ObjectInspector:Show(entry.obj)
            end
        end)
        row.rowBtn = rowBtn

        for _, col in ipairs(COLUMNS) do
            if col.key == "esp" then
                -- A child Button, so it captures its own click and the row's
                -- inspect-on-click is untouched.
                local b = CreateFrame("Button", nil, rowBtn)
                b:SetSize(col.width - 6, ROW_HEIGHT - 2)
                local bl = b:CreateFontString(nil, "OVERLAY")
                bl:SetFont(Theme.FONT, 11, "")
                bl:SetPoint("CENTER")
                bl:SetText("+")
                bl:SetTextColor(c("text_dim"))
                b:SetScript("OnEnter", function()
                    bl:SetTextColor(c("cyan"))
                    GameTooltip:SetOwner(b, "ANCHOR_RIGHT")
                    GameTooltip:AddLine("Add to ESP")
                    local e = row._entry
                    if e then
                        GameTooltip:AddLine((e.npcId and e.npcId > 0)
                            and ("id " .. e.npcId) or tostring(e.name), 0.7, 0.7, 0.7)
                    end
                    GameTooltip:Show()
                end)
                b:SetScript("OnLeave", function()
                    bl:SetTextColor(c("text_dim"))
                    GameTooltip:Hide()
                end)
                b:SetScript("OnClick", function()
                    local e = row._entry
                    if not e then return end
                    local L = AA.ESP and AA.ESP.List
                    if not L then
                        AA.Log:Warn("Objects", "The ESP plugin is not loaded, so there is nothing to add to.")
                        return
                    end
                    -- BY ID WHEN THERE IS ONE: exact, and it survives
                    -- localisation. Players and area triggers carry no id here
                    -- (measured), so those fall back to the name.
                    local ok, why = L:Add((e.npcId and e.npcId > 0)
                        and { id = e.npcId, label = e.name } or { match = e.name })
                    -- Said out loud either way: a button that silently no-ops
                    -- on a duplicate is one the user presses four more times.
                    AA.Log:Info("Objects", ok and ("Added " .. tostring(e.name) .. " to the ESP list.")
                        or (tostring(e.name) .. ": " .. tostring(why)))
                end)
                row.cells[col.key] = b
            else
            local fs = rowBtn:CreateFontString(nil, "OVERLAY")
            fs:SetFont(Theme.FONT, col.key == "name" and 10 or 9, "")
            fs:SetWidth(col.width)
            fs:SetJustifyH(col.justify)
            fs:SetWordWrap(false)
            -- Offsets are relative to the row, which starts 8px inside clip;
            -- headers are relative to the window. Subtract that 8 so a column
            -- and its header line up.
            fs:SetPoint("LEFT", rowBtn, "LEFT", (ObjectsPopout._layout and ObjectsPopout._layout[col.key] or 0) - 8 - (ObjectsPopout._hScroll or 0), 0)
            fs:SetTextColor(c("text_secondary"))
            row.cells[col.key] = fs
            end
        end

        row._entry = nil
        self._rows[i] = row
        yOff = yOff - ROW_HEIGHT
    end

    self._rowsCreated = true
    -- Rows are built lazily, so apply the current horizontal offset to the ones
    -- that just appeared -- otherwise they sit at offset 0 while the headers
    -- are scrolled, and the columns silently stop lining up.
    self:_applyHScroll()
end

function ObjectsPopout:_update()
    self:_ensureRows()
    if not self._rowsCreated then return end

    for _, hdr in ipairs(self._headers) do
        if hdr.key == self._sortKey then
            hdr.label:SetText(hdr.baseLabel .. (self._sortAsc and " ^" or " v"))
            hdr.label:SetTextColor(c("text_primary"))
        else
            hdr.label:SetText(hdr.baseLabel)
            hdr.label:SetTextColor(c("text_dim"))
        end
    end

    local all = (AA.ObjectsPanel and AA.ObjectsPanel.GatherAll and AA.ObjectsPanel.GatherAll()) or {}
    table.sort(all, makeSorter(self._sortKey, self._sortAsc))

    local filtered = {}
    for _, e in ipairs(all) do
        local hay = (e.type or "") .. " " .. (e.name or "") .. " " ..
                    (e.creatureType or "") .. " " .. tostring(e.npcId or "")
        if fuzzyMatch(hay, self._filter) then filtered[#filtered + 1] = e end
    end
    self._lastData = filtered

    if self._countStr then
        -- Say WHY it is empty. The engine loads on demand, so after a /reload
        -- every bucket is {} and this window rendered blank with no reason
        -- given -- which read as a regression when it was an unloaded engine.
        local host = AA.EngineHost
        if host and host.IsLoaded and not host:IsLoaded() then
            self._countStr:SetText("|cffff9944engine not loaded|r")
        else
            self._countStr:SetText(tostring(#filtered) .. "/" .. tostring(#all))
        end
    end

    local maxOffset = math.max(0, #filtered - self._maxVisibleRows)
    if self._scrollOffset > maxOffset then self._scrollOffset = maxOffset end
    if self._scrollbar then self._scrollbar:Update() end

    -- REFLOW when the visible set changes. Recomputing the layout is cheap;
    -- doing it every frame would not be, so it is gated on the signature.
    local sig = self:_relayout()
    if sig ~= self._appliedSig then
        self._appliedSig = sig
        self:_applyHScroll()
    end

    local colors = typeColors()
    local offset = self._scrollOffset
    for i = 1, self._maxVisibleRows do
        local row = self._rows[i]
        if not row then break end
        local e = filtered[offset + i]

        if e then
            row._entry = e
            local cells = row.cells

            local tc = colors[e.type] or { 0.6, 0.6, 0.6 }
            cells.type:SetText(e.type)
            cells.type:SetTextColor(tc[1], tc[2], tc[3])

            if e.dead then
                cells.name:SetText("|cff555555" .. (e.name or "?") .. "|r")
            else
                cells.name:SetText(e.name or "?")
                cells.name:SetTextColor(c("text_primary"))
            end

            cells.level:SetText((e.level and e.level ~= 0) and tostring(e.level) or "-")

            if (e.hp or -1) >= 0 then
                local hpColor = e.hp > 50 and "4ade80" or (e.hp > 25 and "facc15" or "ff4444")
                cells.hp:SetText(("|cff%s%d%%|r"):format(hpColor, e.hp))
            else
                cells.hp:SetText("-")
            end

            cells.class:SetText(e.creatureType ~= "" and e.creatureType or "-")

            local cl = (e.classification or ""):lower()
            local cc = CLASSIFY_COLORS[cl]
            cells.classify:SetText(cl ~= "" and cl or "-")
            if cc then
                cells.classify:SetTextColor(cc[1], cc[2], cc[3])
            else
                cells.classify:SetTextColor(c("text_dim"))
            end

            cells.target:SetText(e.targetName ~= "" and e.targetName or "-")

            cells.pos:SetText(("%.0f, %.0f, %.0f"):format(e.x or 0, e.y or 0, e.z or 0))
            cells.id:SetText((e.npcId and e.npcId ~= 0) and tostring(e.npcId) or "-")
            -- GameObjectType is meaningful only on gameobjects (it is documented
            -- as unique to them and distinct from ObjectType), so a nil here is
            -- correct for units rather than a failed read.
            -- Name, not a number: "19" says nothing, "Mailbox" says everything.
            -- Only gameobjects carry one, so "-" on a unit is correct.
            local goName = e.goType and AA.ObjectManager
                and AA.ObjectManager:GameObjectTypeName(e.goType)
            cells.gotype:SetText(goName or "-")
            -- Decoded bit names where they are KNOWN, `b<N>` where they are not.
            -- Unit bits come from the documented enum; gameobject bits are
            -- deliberately unnamed until one has been watched changing across a
            -- known transition -- see ObjectManager:DynamicFlagsText.
            cells.dynflags:SetText(
                (AA.ObjectManager and AA.ObjectManager:DynamicFlagsText(
                    e.dynFlags, e.goType ~= nil)) or "-")
            cells.dist:SetText(("%.1f"):format(e.dist or 0))


            row.rowBtn:Show()
        else
            row._entry = nil
            row.rowBtn:Hide()
        end
    end
end

AA.ObjectsPopout = ObjectsPopout
return ObjectsPopout
