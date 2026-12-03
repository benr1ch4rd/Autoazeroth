-- aa/scripts/route-recorder/npcs.lua -- the Service NPC capture window.
--
-- CLASSIC BETA ONLY, and not as a preference. The generated service NPC table
-- for this flavour (aa/data/classic_beta/service_npcs.lua) is built from client
-- files alone, and its own header records that `repair` has ZERO rows and is
-- "NOT DERIVABLE from client data" -- repair is an npcFlag, npcFlags are server
-- state, UnitNpcFlags is nil on this client. No scraper run will ever produce
-- one. A player standing in front of the NPC is the only thing that knows.
-- (2026-10-31: NPCFlags reads flags on retail and is unmeasured on classic.)
--
-- Retail does not have that problem: its table comes from TrinityCore with the
-- flags intact, so the window would be busywork there. The gate is in
-- script.lua rather than here, so this file is never even loaded elsewhere.
--
-- SCAFFOLD, as asked (owner, 2026-09-24: "just set it up and ill expand on this
-- ask later"). What works today: pick a category, target the NPC, press
-- Capture, and the id + world position are written to user_npcs/<category>.lua
-- and merged live into AA.ServiceNPCData so Travel can walk to it. The list
-- below it shows what has been captured, with a two-click Remove.
--
-- All storage and merge logic is in the ENGINE (aa/systems/npc_capture.lua),
-- not here, for the same reason routes are: a capture must keep working with
-- this plugin unloaded.
local Host, AA = ...

local RR = AA.RouteRecorder
local Theme = AA.Theme
local UI = AA.UI

local N = { offset = 0, category = "repair" }
RR.NpcWindow = N

local WHITE = "Interface\\Buttons\\WHITE8x8"
local WIN_W, WIN_H = 560, 470
local ROWS, ROW_H = 10, 22
local CFG_POS = "routerecorder.npcwindow_pos"
local CONFIRM_SECS = 4

local function cap() return AA.NpcCapture end

local function say(text, color)
    if not N.msg then return end
    N.msg:SetText(text or "")
    local r, g, b = 0.75, 0.75, 0.75
    if color == "red" then r, g, b = 1, 0.35, 0.35
    elseif color == "green" then r, g, b = 0.35, 1, 0.45
    elseif color == "gold" then r, g, b = 1, 0.82, 0 end
    N.msg:SetTextColor(r, g, b)
end
N.Say = say

-- Destructive actions run only when clicked twice within CONFIRM_SECS. Same
-- device the route window uses -- a captured NPC is cheap to lose and annoying
-- to re-walk to.
local function confirmed(tag, prompt)
    local now = GetTime()
    if N._confirmTag == tag and now - (N._confirmAt or 0) <= CONFIRM_SECS then
        N._confirmTag = nil
        return true
    end
    N._confirmTag, N._confirmAt = tag, now
    say(prompt, "gold")
    return false
end

-- ============================================================ frame

function N:Build()
    if self.frame then return self.frame end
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
        f:SetPoint("CENTER", UIParent, "CENTER", 120, 0)
    end
    f:Hide()
    f:SetScript("OnShow", function() N:Refresh("show") end)
    self.frame = f

    local title = UI.Heading(f, { label = "Service NPCs", size = 13 })
    title:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -10)
    local close = Theme:CreateCloseButton(f)
    close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -4, -4)
    close:SetScript("OnClick", function() f:Hide() end)

    local y = -34
    y = self:_buildPicker(f, y)
    y = self:_buildCaptureBar(f, y)
    y = self:_buildTable(f, y)
    self:_buildStatus(f)
    return f
end

-- ============================================================ category picker

function N:_buildPicker(f, y)
    UI.Label(f, { label = "Kind of NPC", size = 10 })
        :SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)

    local C = cap()
    local options = {}
    if C then
        for i = 1, #C.CATEGORIES do
            local c = C.CATEGORIES[i]
            -- `key` is the STORED value and `label` the shown text -- see
            -- normalizeOptions in aa/ui/script_widgets.lua. Spelling it
            -- {text=,value=} silently stores nil and the dropdown then does
            -- nothing on selection.
            options[#options + 1] = { key = c.key, label = c.label }
        end
    end

    self.picker = UI.Dropdown(f, {
        width = 200,
        options = options,
        value = self.category,
        onChange = function(v)
            N.category = v
            N.offset = 0
            N:Refresh("category")
        end,
    })
    if self.picker then
        self.picker:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y - 16)
    end

    -- The per-category hint is the honest half of this window: it says what the
    -- generated data already knows and what it structurally cannot, so the user
    -- can tell which captures are filling a real hole.
    self.hint = UI.Label(f, { size = 10, color = "text_secondary", label = "" })
    self.hint:SetPoint("TOPLEFT", f, "TOPLEFT", 224, y - 12)
    self.hint:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    self.hint:SetJustifyH("LEFT")

    return y - 52
end

-- ============================================================ capture bar

function N:_buildCaptureBar(f, y)
    local capture = UI.Button(f, {
        label = "Capture target", width = 140, height = 24, color = "green",
        onClick = function() N:CaptureTarget() end,
    })
    capture:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)

    self.targetLabel = UI.Label(f, { size = 10, color = "text_secondary", label = "" })
    self.targetLabel:SetPoint("LEFT", capture, "RIGHT", 10, 0)
    self.targetLabel:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    self.targetLabel:SetJustifyH("LEFT")

    return y - 34
end

-- Read the current target and store it under the selected category.
--
-- EVERY REFUSAL IS PRINTED. AA.NpcCapture.FromTarget returns a sentence rather
-- than nil, precisely so a button press can never look like it did nothing --
-- which is indistinguishable from a broken button.
function N:CaptureTarget()
    local C = cap()
    if not C then return say("AA.NpcCapture is not loaded.", "red") end
    local row, why = C.FromTarget()
    if not row then return say(why or "could not read that target", "red") end

    local ok, msg = C:Add(self.category, row)
    if not ok then return say(msg or "save failed", "red") end
    self:Refresh("captured")
    say(msg, "green")
end

-- ============================================================ table

function N:_buildTable(f, y)
    UI.Label(f, { label = "Captured", size = 10 })
        :SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    y = y - 16

    self.rows = {}
    for i = 1, ROWS do
        local row = CreateFrame("Frame", nil, f)
        row:SetSize(WIN_W - 24, ROW_H)
        row:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y - (i - 1) * ROW_H)

        row.idx = UI.Label(row, { size = 10, color = "text_secondary", label = "" })
        row.idx:SetPoint("LEFT", row, "LEFT", 0, 0)
        row.idx:SetWidth(22)

        row.name = UI.Label(row, { size = 11, label = "" })
        row.name:SetPoint("LEFT", row, "LEFT", 24, 0)
        row.name:SetWidth(190)
        row.name:SetJustifyH("LEFT")

        row.where = UI.Label(row, { size = 10, color = "text_secondary", label = "" })
        row.where:SetPoint("LEFT", row, "LEFT", 218, 0)
        row.where:SetWidth(230)
        row.where:SetJustifyH("LEFT")

        row.del = UI.Button(row, {
            label = "X", width = 22, height = 18, fontSize = 10, color = "red",
            onClick = function()
                local index = row._index
                if not index then return end
                if not confirmed("del" .. index, "Click X again to remove it.") then return end
                local C = cap()
                if not C then return end
                local ok, msg = C:Remove(N.category, index)
                say(msg or (ok and "removed" or "could not remove"), ok and "green" or "red")
                N:Refresh("removed")
            end,
        })
        row.del:SetPoint("RIGHT", row, "RIGHT", 0, 0)

        row:Hide()
        self.rows[i] = row
    end

    return y - ROWS * ROW_H - 8
end

function N:_buildStatus(f)
    self.msg = UI.Label(f, { size = 10, color = "text_secondary", label = "" })
    self.msg:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 10)
    self.msg:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    self.msg:SetJustifyH("LEFT")
end

-- ============================================================ paint

function N:Refresh()
    if not self.frame then return end
    local C = cap()

    if self.hint and C then
        for i = 1, #C.CATEGORIES do
            local c = C.CATEGORIES[i]
            if c.key == self.category then self.hint:SetText(c.hint or "") break end
        end
    end

    if self.targetLabel then
        local name
        if AA.SafeBool(false, UnitExists, "target") then
            local raw = UnitName and UnitName("target")
            if AA.Unwrap then local ok, u = pcall(AA.Unwrap, raw) if ok then raw = u end end
            if type(raw) == "string" then name = raw end
        end
        self.targetLabel:SetText(name and ("Target: " .. name) or "No target.")
    end

    local rows = (C and C:List(self.category)) or {}
    for i = 1, ROWS do
        local r = self.rows[i]
        local index = self.offset + i
        local e = rows[index]
        if e then
            r._index = index
            r.idx:SetText(tostring(index))
            r.name:SetText(tostring(e.n or "?") .. (e.s and (" <" .. e.s .. ">") or ""))
            r.where:SetText(("%.0f, %.0f, %.0f  map %s%s"):format(
                e.x or 0, e.y or 0, e.z or 0, tostring(e.m or "?"),
                e.id and ("  id " .. e.id) or ""))
            r:Show()
        else
            r._index = nil
            r:Hide()
        end
    end
end

function N:Show()
    self:Build()
    self.frame:Show()
    self:Refresh("show")
end
function N:Hide() if self.frame then self.frame:Hide() end end
function N:Toggle()
    self:Build()
    if self.frame:IsShown() then self:Hide() else self:Show() end
end

return N
