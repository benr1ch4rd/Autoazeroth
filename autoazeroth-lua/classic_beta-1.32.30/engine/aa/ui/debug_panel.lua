-- aa/ui/debug_panel.lua
-- AA.DebugPanel -- watch a live value with one line.
--
--     AA.DebugPanel:AddRow("Target HP", function() return AA.target.hp end)
--
-- That line builds a movable panel and refreshes the row ten times a second.
-- Nothing exists until the first AddRow, and a hidden panel costs nothing because
-- the refresh hangs off OnUpdate. For a second panel:
--
--     local p = AA.DebugPanel:New("Nav")
--     p:AddRow("Corridor", fn)     p:RemoveRow("Corridor")
--     p:Clear()  p:Show()  p:Hide()
--
-- Host code and engine code use the same name: AA.Engine.DebugPanel is this table,
-- so `AA.DebugPanel` works inside aa/ported and rotation bundles as well.
--
-- A SAME-TITLE ROW IS REPLACED, not stacked, so a probe can be re-run while it is
-- being tuned.
--
-- THE CALLBACK RUNS OUTSIDE THE ENGINE TICK, in tainted code, at 10 Hz. It is
-- pcall'd, and what it returns is laundered before it is shown. A nil shows "?"
-- because a nil is "do not know", never 0 or false.
local Host, AA = ...

local REFRESH_S = 0.1
local WIDTH     = 260
local ROW_H     = 16
local HEAD_H    = 24
local PAD       = 8

local DebugPanel = { _panels = {} }

local Panel = {}
Panel.__index = Panel

local function slug(title)
    return (tostring(title):lower():gsub("[^%w]+", "_"))
end

-- The text for a value. Everything happens inside the pcall: a secret reads
-- type "number" and only throws once it is compared or formatted.
function DebugPanel.Format(v)
    local text
    local ok = pcall(function()
        if AA.Unwrap then v = AA.Unwrap(v) end
        if v == nil then
            text = "?"
        elseif type(v) == "number" and v % 1 ~= 0 then
            text = string.format("%.2f", v)
        else
            text = tostring(v)
        end
    end)
    if ok and type(text) == "string" then return text end
    return "?"
end

-- === THE FRAME ===========================================================
local function cfgKey(panel, field)
    return "debugpanel." .. panel.slug .. "." .. field
end

local function savePosition(panel)
    if not AA.Config then return end
    local point, _, relPoint, x, y = panel.frame:GetPoint()
    AA.Config:Set(cfgKey(panel, "point"), point)
    AA.Config:Set(cfgKey(panel, "relPoint"), relPoint)
    AA.Config:Set(cfgKey(panel, "x"), x)
    AA.Config:Set(cfgKey(panel, "y"), y)
end

-- All four or the default, for the same reason as the micro dock: offsets mean
-- nothing without the anchor they were measured from.
local function restorePosition(panel)
    local f = panel.frame
    f:ClearAllPoints()
    local C = AA.Config
    if C then
        local point, relPoint = C:Get(cfgKey(panel, "point")), C:Get(cfgKey(panel, "relPoint"))
        local x, y = C:Get(cfgKey(panel, "x")), C:Get(cfgKey(panel, "y"))
        if type(point) == "string" and type(relPoint) == "string"
            and type(x) == "number" and type(y) == "number" then
            if pcall(function() f:SetPoint(point, UIParent, relPoint, x, y) end) then return end
            f:ClearAllPoints()
        end
    end
    f:SetPoint("CENTER", UIParent, "CENTER", 320, 120)
end

function Panel:_build()
    if self.frame then return end
    local f = CreateFrame("Frame", nil, UIParent)
    self.frame = f
    f:SetWidth(WIDTH)
    f:SetFrameStrata("HIGH")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(s) s:StartMoving() end)
    f:SetScript("OnDragStop", function(s)
        s:StopMovingOrSizing()
        savePosition(self)
    end)

    local bg = f:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0, 0, 0, 0.65)

    local head = f:CreateFontString(nil, "OVERLAY")
    AA.Theme:SetFont(head, 11, "gold")
    head:SetPoint("TOPLEFT", f, "TOPLEFT", PAD, -6)
    head:SetText(self.title)

    local close = AA.Theme:CreateCloseButton(f)
    close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -2, -2)
    close:SetScript("OnClick", function() self:Hide() end)

    local acc = 0
    f:SetScript("OnUpdate", function(_, dt)
        acc = acc + (dt or 0)
        if acc < REFRESH_S then return end
        acc = 0
        self:_refresh()
    end)
    restorePosition(self)
end

function Panel:_layout()
    if not self.frame then return end
    for i, row in ipairs(self.rows) do
        local y = -(HEAD_H + (i - 1) * ROW_H)
        row.titleFS:ClearAllPoints()
        row.titleFS:SetPoint("TOPLEFT", self.frame, "TOPLEFT", PAD, y)
        row.valueFS:ClearAllPoints()
        row.valueFS:SetPoint("TOPRIGHT", self.frame, "TOPRIGHT", -PAD, y)
    end
    self.frame:SetHeight(HEAD_H + #self.rows * ROW_H + PAD)
end

-- One bad row must not stop the rest, and must not log ten lines a second.
function Panel:_refreshRow(row)
    local ok, v = pcall(row.fn)
    if ok then
        row.valueFS:SetText(DebugPanel.Format(v))
        return
    end
    row.valueFS:SetText("error")
    if not row.warned then
        row.warned = true
        if AA.Log then
            AA.Log:Error("Debug Panel", "Row '%s' failed: %s", row.title, tostring(v))
        end
    end
end

function Panel:_refresh()
    for _, row in ipairs(self.rows) do self:_refreshRow(row) end
end

-- === THE API =============================================================
function Panel:AddRow(title, fn)
    title = tostring(title)
    if type(fn) ~= "function" then
        fn = function() return nil end
    end
    for _, row in ipairs(self.rows) do
        if row.title == title then
            row.fn, row.warned = fn, nil
            return row
        end
    end
    local first = (self.frame == nil)
    self:_build()
    local row = { title = title, fn = fn }
    row.titleFS = self.frame:CreateFontString(nil, "OVERLAY")
    AA.Theme:SetFont(row.titleFS, 10, "text_secondary")
    row.titleFS:SetText(title)
    row.valueFS = self.frame:CreateFontString(nil, "OVERLAY")
    AA.Theme:SetFont(row.valueFS, 10, "text_primary")
    row.valueFS:SetText("?")
    self.rows[#self.rows + 1] = row
    self:_layout()
    if first or self._showOnNext then
        self._showOnNext = nil
        self:Show()
    end
    return row
end

function Panel:RemoveRow(title)
    title = tostring(title)
    for i, row in ipairs(self.rows) do
        if row.title == title then
            row.titleFS:Hide()
            row.valueFS:Hide()
            table.remove(self.rows, i)
            break
        end
    end
    self:_layout()
    if #self.rows == 0 then self:Hide() end
end

-- Emptied by code, so the next row brings the panel back. A panel the user
-- closed stays closed.
function Panel:Clear()
    for _, row in ipairs(self.rows) do
        row.titleFS:Hide()
        row.valueFS:Hide()
    end
    self.rows = {}
    self:_layout()
    self:Hide()
    self._showOnNext = true
end

function Panel:Show()
    if self.frame then
        self.frame:Show()
        self:_refresh()
    end
end

function Panel:Hide()
    if self.frame then self.frame:Hide() end
end

-- One panel per title. Builds nothing until it has a row.
function DebugPanel:New(title)
    title = tostring(title or "Debug")
    local key = slug(title)
    local p = self._panels[key]
    if not p then
        p = setmetatable({ title = title, slug = key, rows = {} }, Panel)
        self._panels[key] = p
    end
    return p
end

function DebugPanel:Panel() return self:New("Debug") end

function DebugPanel:AddRow(title, fn) return self:Panel():AddRow(title, fn) end

AA.DebugPanel = DebugPanel

-- Engine code's `AA` is AA.Engine. Set now if it is up, and again once it has
-- loaded, because this file does not depend on which came first.
local function mirror()
    if type(AA.Engine) == "table" then AA.Engine.DebugPanel = DebugPanel end
end
mirror()
if AA.Events and AA.Events.On then AA.Events:On("AA_ENGINE_LOADED", mirror) end

return DebugPanel
