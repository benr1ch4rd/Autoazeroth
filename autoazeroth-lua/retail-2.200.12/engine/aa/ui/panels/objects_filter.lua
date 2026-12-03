-- aa/ui/panels/objects_filter.lua
-- Filter pane for the Object Manager. A separate frame that docks to the right
-- edge of the pop-out and moves with it.
--
-- === MODELLED ON the engine's OWN OM FILTERS ==================================
--
-- Their set (cmds/object-manager.lua DEFAULTS, lines 35-47):
--
--   CATEGORY   units=true  players=false  objects=true  dynamic=false
--              missiles=false
--   DRAWING    lines=false  circle=true  direction=true  name=true
--   VALUE      filterDist=500   filterName="" (comma-separated substrings)
--
-- Two things worth copying outright:
--   * `dynamic` maps to `AA.triggers` on retail (object-manager.lua:169), so
--     their "Trigger" category IS our AreaTrigger bucket.
--   * their distance default is 500, well above the 100 the engine filters at.
--
-- Their four DRAWING toggles are deliberately NOT reproduced: lines/circle/
-- direction/name control their 3D world overlay, which we do not draw. Adding
-- dead checkboxes that toggle nothing would be worse than omitting them.
-- Column visibility is the meaningful analogue for a table and is here instead.
local Host, AA = ...

local Theme = AA.Theme
local c = Theme.c

local Filter = { _frame = nil, _boxes = {} }

-- Scan-distance bounds. STEP matches the slider's granularity so a typed value
-- and a dragged value round to the same set.
local MIN_DIST, MAX_DIST, STEP = 50, 1000, 25

-- Row pitch. 16 checkboxes plus headers, dividers and the slider have to fit
-- inside the Object Manager's height, since the pane is anchored top AND
-- bottom to it -- 19 fits a 500px window with room to spare.
local ROW = 19

-- Category key -> the row `type` it controls in the Objects table.
-- Order is display order.
Filter.CATEGORIES = {
    { key = "Enemy",       label = "Enemies",      default = true },
    { key = "Player",      label = "Players",      default = true },
    { key = "Friendly",    label = "Friendlies",   default = true },
    { key = "NPC",         label = "NPCs / Units", default = true },
    { key = "Object",      label = "Game Objects", default = true },
    { key = "AreaTrigger", label = "Area Triggers",default = true },
    { key = "Missile",     label = "Missiles",     default = true },
    { key = "Totem",       label = "Totems",       default = true },
    { key = "Loot",        label = "Lootable",     default = true },
}

Filter.COLUMNS = {
    { key = "level",    label = "Level",    default = true },
    { key = "hp",       label = "Health",   default = true },
    { key = "class",    label = "Class",    default = true },
    { key = "classify", label = "Rank",     default = true },
    { key = "target",   label = "Target",   default = true },
    { key = "pos",      label = "Position", default = true },
    { key = "id",       label = "ID",       default = true },
    -- Raw NilName readers. Off by default: they are diagnostic columns, and
    -- DYNFLAGS reads 0 on every unit in the open world ([UNL-1.5]), so leaving
    -- them on would fill two columns with "-" for most people.
    { key = "gotype",   label = "GameObjType", default = false },
    { key = "dynflags", label = "DynFlags",    default = false },
}

local function cfgKey(kind, key) return ("objects.filter.%s.%s"):format(kind, key) end

-- Read-side API. Both are called from the render path, so they must be cheap
-- and must never error -- a missing config key means "use the default", never
-- "hide everything".
function Filter:CategoryEnabled(typeName)
    for _, ct in ipairs(self.CATEGORIES) do
        if ct.key == typeName then
            return AA.Config:Get(cfgKey("cat", ct.key), ct.default) and true or false
        end
    end
    return true
end

function Filter:ColumnVisible(key)
    for _, col in ipairs(self.COLUMNS) do
        if col.key == key then
            return AA.Config:Get(cfgKey("col", col.key), col.default) and true or false
        end
    end
    return true
end

function Filter:Toggle()
    if self._frame and self._frame:IsVisible() then self:Hide() else self:Show() end
end

function Filter:Hide() if self._frame then self._frame:Hide() end end

-- === DOCKING =============================================================
--
-- TWO-POINT anchor, top AND bottom, against the pop-out's right edge, so the
-- pane is exactly the same height as the Object Manager and stays that way if
-- the window is resized. A fixed SetHeight had it overhanging the bottom edge.
function Filter:Dock()
    local f = self._frame
    local anchor = AA.ObjectsPopout and AA.ObjectsPopout._frame
    if not f then return false end
    if not anchor then
        if not self._placed then
            f:ClearAllPoints()
            f:SetHeight(500)
            f:SetPoint("CENTER", UIParent, "CENTER", 420, 0)
            self._placed = true
        end
        return false
    end
    f:ClearAllPoints()
    f:SetPoint("TOPLEFT", anchor, "TOPRIGHT", 4, 0)
    f:SetPoint("BOTTOMLEFT", anchor, "BOTTOMRIGHT", 4, 0)
    self._docked = true
    self._placed = true
    return true
end

-- Both anchors have to go before StartMoving will do anything: a frame pinned
-- top and bottom has its height derived from those points, and WoW will not
-- move a frame whose geometry is defined by another frame. Height is captured
-- first so releasing them does not collapse it.
function Filter:Undock()
    local f = self._frame
    if not f or not self._docked then return end
    local l, t = f:GetLeft(), f:GetTop()
    local w, h = f:GetWidth(), f:GetHeight()
    f:ClearAllPoints()
    f:SetWidth(w)
    f:SetHeight(h)
    f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", l, t)
    self._docked = false
end

function Filter:IsDocked() return self._docked and true or false end

function Filter:Show()
    if not self._frame then self:_create() end
    -- Retry the dock: the OM often does not exist yet when _create runs.
    if self._docked ~= false then self:Dock() end
    self:_sync()
    self._frame:Show()
end

function Filter:_sync()
    for _, box in ipairs(self._boxes) do
        box.cb:SetChecked(AA.Config:Get(cfgKey(box.kind, box.key), box.default))
    end
    local d = (AA.ObjectManager and AA.ObjectManager:ScanDistance()) or 250
    self._applying = true
    if self._distSlider then self._distSlider:SetValue(d) end
    if self._distBox then self._distBox:SetText(tostring(math.floor(d))) end
    self._applying = false
end

function Filter:_addCheckbox(parent, kind, key, label, default, y)
    local cb = Theme:CreateCheckbox(parent, label)
    cb:SetPoint("TOPLEFT", parent, "TOPLEFT", 12, y)
    cb:SetChecked(AA.Config:Get(cfgKey(kind, key), default))
    -- Replace the theme's default handler so the toggle PERSISTS. Without this
    -- the box flips visually and forgets on the next open.
    cb:SetScript("OnClick", function(self_)
        local nv = not self_:GetChecked()
        self_:SetChecked(nv)
        AA.Config:Set(cfgKey(kind, key), nv)
    end)
    self._boxes[#self._boxes + 1] = { cb = cb, kind = kind, key = key, default = default }
    return cb
end

function Filter:_create()
    -- Held for the WHOLE of construction. Laying out a slider fires
    -- OnValueChanged with whatever value it happens to hold, and without this
    -- guard that stray event reached SetScanDistance and silently rewrote an
    -- engine-wide setting just because the pane was opened -- observed as the
    -- box reading 175 when the real distance was 250.
    self._applying = true

    local anchor = AA.ObjectsPopout and AA.ObjectsPopout._frame
    local f = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    f:SetWidth(190)
    f:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8x8",
        edgeFile = "Interface\\Buttons\\WHITE8x8",
        edgeSize = 2,
    })
    f:SetBackdropColor(c("bg_deep"))
    f:SetBackdropBorderColor(c("border"))
    f:SetFrameStrata("DIALOG")
    f:SetFrameLevel((anchor and anchor:GetFrameLevel() or 10) + 5)

    self._frame = f
    self:Dock()

    -- Draggable, which undocks it. The Dock button on the Object Manager brings
    -- it back.
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(self_)
        Filter:Undock()
        self_:StartMoving()
    end)
    f:SetScript("OnDragStop", function(self_) self_:StopMovingOrSizing() end)

    local title = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(title, 12, "text_primary")
    title:SetPoint("TOPLEFT", 12, -10)
    title:SetText("Filters")

    local close = Theme:CreateCloseButton(f)
    close:SetPoint("TOPRIGHT", -4, -4)
    close:SetScript("OnClick", function() Filter:Hide() end)

    local div = Theme:CreateDivider(f)
    div:SetPoint("TOPLEFT", 8, -28)
    div:SetPoint("TOPRIGHT", -8, -28)

    local y = -38

    local catHdr = f:CreateFontString(nil, "OVERLAY")
    catHdr:SetFont(Theme.FONT, 9, "")
    catHdr:SetPoint("TOPLEFT", 12, y)
    catHdr:SetTextColor(c("text_dim"))
    catHdr:SetText("SHOW")
    y = y - 16

    for _, ct in ipairs(self.CATEGORIES) do
        self:_addCheckbox(f, "cat", ct.key, ct.label, ct.default, y)
        y = y - ROW
    end

    y = y - 6
    local div2 = Theme:CreateDivider(f)
    div2:SetPoint("TOPLEFT", 8, y)
    div2:SetPoint("TOPRIGHT", -8, y)
    y = y - 12

    local colHdr = f:CreateFontString(nil, "OVERLAY")
    colHdr:SetFont(Theme.FONT, 9, "")
    colHdr:SetPoint("TOPLEFT", 12, y)
    colHdr:SetTextColor(c("text_dim"))
    colHdr:SetText("COLUMNS")
    y = y - 16

    for _, col in ipairs(self.COLUMNS) do
        self:_addCheckbox(f, "col", col.key, col.label, col.default, y)
        y = y - ROW
    end

    y = y - 6
    local div3 = Theme:CreateDivider(f)
    div3:SetPoint("TOPLEFT", 8, y)
    div3:SetPoint("TOPRIGHT", -8, y)
    y = y - 14

    -- Scan distance. This is the engine's pve_object_distance, the real engine-side
    -- filter -- NOT a display cut. Raising it genuinely finds more objects
    -- (measured: 100 -> 22 objects, 250 -> 170), and it costs every engine
    -- sweep, which is why it is a deliberate control rather than a default.
    -- Header drawn HERE rather than through Theme:CreateSlider's own label.
    -- The slider label is FONT 11 / text_secondary, while SHOW and COLUMNS are
    -- FONT 9 / text_dim -- using it made this one section look like it belonged
    -- to a different window. Same three properties as the other two headers.
    local distHdr = f:CreateFontString(nil, "OVERLAY")
    distHdr:SetFont(Theme.FONT, 9, "")
    distHdr:SetPoint("TOPLEFT", 12, y)
    distHdr:SetTextColor(c("text_dim"))
    distHdr:SetText("SCAN DISTANCE (YD)")

    -- Editable value, on the HEADER row and deliberately small. At 52x18 on the
    -- slider row it collided with both the label and the track; 40x15 sits
    -- clear of the header text and above the track.
    local box = Theme:CreateInput(f, 40, 15)
    box:ClearAllPoints()
    box:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, y + 3)
    box:SetFont(Theme.FONT, 10, "")
    box:SetTextInsets(3, 3, 0, 0)
    box:SetMaxLetters(4)
    box:SetAutoFocus(false)
    box:SetJustifyH("CENTER")
    self._distBox = box

    y = y - 18

    -- Themed slider, not Blizzard's OptionsSliderTemplate -- the first cut used
    -- the stock template and stood out against everything else in the window.
    -- Label left EMPTY: the header above is the label.
    local slider = Theme:CreateSlider(f, "", MIN_DIST, MAX_DIST, STEP)
    slider:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    slider:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    -- Its built-in value text is replaced by the edit box above.
    if slider._valText then slider._valText:Hide() end
    self._distSlider = slider

    -- _applying guards the round trip. Slider -> box is a plain SetText and
    -- harmless, but box -> SetValue re-enters OnChanged, and without the guard
    -- a typed value would fight the slider's own step rounding.
    local function apply(v)
        v = math.floor((tonumber(v) or MIN_DIST) / STEP + 0.5) * STEP
        if v < MIN_DIST then v = MIN_DIST elseif v > MAX_DIST then v = MAX_DIST end
        if AA.ObjectManager and AA.ObjectManager.ScanDistance
            and AA.ObjectManager:ScanDistance() ~= v then
            AA.ObjectManager:SetScanDistance(v)
        end
        return v
    end

    slider:OnChanged(function(v)
        if Filter._applying then return end
        Filter._applying = true
        local applied = apply(v)
        if Filter._distBox and not Filter._distBox:HasFocus() then
            Filter._distBox:SetText(tostring(applied))
        end
        Filter._applying = false
    end)

    local function commit()
        local v = apply(box:GetText())
        box:SetText(tostring(v))
        box:ClearFocus()
        Filter._applying = true
        slider:SetValue(v)
        Filter._applying = false
    end
    box:SetScript("OnEnterPressed", commit)
    -- Theme:CreateInput installs its own OnEditFocusLost to drop the cyan focus
    -- border. Overwriting it outright would leave the box permanently
    -- highlighted, so restore the border here as well as committing.
    box:SetScript("OnEditFocusLost", function(self_)
        self_:SetBackdropBorderColor(c("border"))
        commit()
    end)
    box:SetScript("OnEscapePressed", function(self_)
        self_:ClearFocus()
        Filter:_sync()
    end)

    self._frame = f
    -- Construction over: real user input may now apply. _sync() runs next (see
    -- Show) and seeds both controls from the actual scan distance.
    self._applying = false
end

AA.ObjectsFilter = Filter
return Filter
