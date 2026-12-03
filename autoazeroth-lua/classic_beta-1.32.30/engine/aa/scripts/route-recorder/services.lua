-- aa/scripts/route-recorder/services.lua -- the route's Services window.
--
-- Grinding v1, spec D3 (docs/superpowers/specs/2026-10-21-grinding-v1-design.md).
-- A route can carry five optional service slots -- Vendor, Repair, Mailbox,
-- Bank, Ammo Vendor -- that the Grinding script walks to on a town trip instead of the
-- nearest one the travel table knows. This window sets them on the route
-- currently in the recorder:
--
--   Vendor / Repair / Bank   target the NPC, press Set (AA.NpcCapture.FromTarget)
--   Mailbox                  stand at it, press Set nearest
--                            (AA.NpcCapture.FromNearestMailbox, 10 yd)
--
-- Setting or clearing a slot marks the route dirty; the main window's Save
-- writes it into the route file (AA.Routes, `@vendor` / `@vendorid` / ...).
--
-- CLASSIC ONLY, loaded behind the same gate as npcs.lua (script.lua): Grinding
-- itself is @flavours classic_beta, so a slot means nothing elsewhere.
--
-- The model calls are RR:SetSlot / RR:ClearSlot (recorder.lua); every refusal
-- they return is printed on the status line, never swallowed.
local Host, AA = ...

local RR = AA.RouteRecorder
local Theme = AA.Theme
local UI = AA.UI

local S = {}
RR.ServicesWindow = S

local WHITE = "Interface\\Buttons\\WHITE8x8"
local WIN_W, WIN_H = 520, 280
local ROW_H = 30
local CFG_POS = "routerecorder.serviceswindow_pos"
local CONFIRM_SECS = 4

local LABELS = { vendor = "Vendor", repair = "Repair", mailbox = "Mailbox", bank = "Bank", ammo = "Ammo Vendor",
                 innkeeper = "Innkeeper" }

local function slots()
    return (AA.Routes and AA.Routes.SLOTS) or { "vendor", "repair", "mailbox", "bank", "ammo", "innkeeper" }
end

local function say(text, color)
    if not S.msg then return end
    S.msg:SetText(text or "")
    local r, g, b = 0.75, 0.75, 0.75
    if color == "red" then r, g, b = 1, 0.35, 0.35
    elseif color == "green" then r, g, b = 0.35, 1, 0.45
    elseif color == "gold" then r, g, b = 1, 0.82, 0 end
    S.msg:SetTextColor(r, g, b)
end
S.Say = say

-- Clear runs only when clicked twice within CONFIRM_SECS -- the same device
-- as npcs.lua. A slot is cheap to lose and a walk to re-capture.
local function confirmed(tag, prompt)
    local now = GetTime()
    if S._confirmTag == tag and now - (S._confirmAt or 0) <= CONFIRM_SECS then
        S._confirmTag = nil
        return true
    end
    S._confirmTag, S._confirmAt = tag, now
    say(prompt, "gold")
    return false
end

-- "Name (id)  x, y, z" or "not set". Pure, for the offline test.
function S.ValueText(slot)
    if type(slot) ~= "table" or not (tonumber(slot.x) and tonumber(slot.y) and tonumber(slot.z)) then
        return "not set"
    end
    local who = tostring(slot.name or "?")
    if tonumber(slot.id) then who = ("%s (%d)"):format(who, slot.id) end
    return ("%s  %.1f, %.1f, %.1f"):format(who, slot.x, slot.y, slot.z)
end

-- ============================================================ actions

function S:SetFrom(slot)
    local C = AA.NpcCapture
    if not C then return say("AA.NpcCapture is not loaded.", "red") end
    local row, why
    if slot == "mailbox" then row, why = C.FromNearestMailbox(10) else row, why = C.FromTarget() end
    if not row then return say(why or "could not read that", "red") end
    local ok, msg = RR:SetSlot(slot, row)
    if not ok then return say(msg or "could not set the slot", "red") end
    say(tostring(msg) .. " -- press Save in the route window to keep it.", "green")
end

function S:Clear(slot)
    if not (RR.meta.slots and RR.meta.slots[slot]) then return say(LABELS[slot] .. " is not set.") end
    if not confirmed("clear" .. slot, "Click Clear again to clear " .. LABELS[slot] .. ".") then return end
    RR:ClearSlot(slot)
    say(LABELS[slot] .. " cleared -- press Save in the route window to keep it.", "green")
end

-- ============================================================ frame

function S:Build()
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
        f:SetPoint("CENTER", UIParent, "CENTER", 140, -40)
    end
    f:Hide()
    f:SetScript("OnShow", function() S:Refresh("show") end)
    self.frame = f

    local title = UI.Heading(f, { label = "Route services", size = 13 })
    title:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -10)
    local close = Theme:CreateCloseButton(f)
    close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -4, -4)
    close:SetScript("OnClick", function() f:Hide() end)

    self.routeLabel = UI.Label(f, { size = 10, color = "text_secondary", label = "" })
    self.routeLabel:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -30)
    self.routeLabel:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    self.routeLabel:SetJustifyH("LEFT")

    self.rows = {}
    local y = -50
    for i, key in ipairs(slots()) do
        local row = CreateFrame("Frame", nil, f)
        row:SetSize(WIN_W - 24, ROW_H)
        row:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y - (i - 1) * ROW_H)

        row.label = UI.Label(row, { size = 11, label = LABELS[key] or key })
        row.label:SetPoint("LEFT", row, "LEFT", 0, 0)
        row.label:SetWidth(84)
        row.label:SetJustifyH("LEFT")

        row.value = UI.Label(row, { size = 10, color = "text_secondary", label = "" })
        row.value:SetPoint("LEFT", row, "LEFT", 86, 0)
        row.value:SetWidth(250)
        row.value:SetJustifyH("LEFT")

        local setLabel = (key == "mailbox") and "Set nearest" or "Set"
        row.set = UI.Button(row, { label = setLabel, width = 84, height = 20, fontSize = 10,
            color = "green", onClick = function() S:SetFrom(key) end })
        row.set:SetPoint("RIGHT", row, "RIGHT", -60, 0)
        row.clear = UI.Button(row, { label = "Clear", width = 54, height = 20, fontSize = 10,
            color = "red", onClick = function() S:Clear(key) end })
        row.clear:SetPoint("RIGHT", row, "RIGHT", 0, 0)
        self.rows[key] = row
    end

    local hint = UI.Label(f, { size = 10, color = "text_dim", label =
        "Vendor, Repair, Bank, Ammo Vendor, Innkeeper: target the NPC, then Set. Mailbox: stand at it, then Set nearest." })
    hint:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 28)
    hint:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    hint:SetJustifyH("LEFT")

    self.msg = UI.Label(f, { size = 10, color = "text_secondary", label = "" })
    self.msg:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 10)
    self.msg:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    self.msg:SetJustifyH("LEFT")
    return f
end

-- ============================================================ paint

function S:Refresh()
    if not (self.frame and self.frame:IsShown()) then return end
    local m = RR.meta or {}
    local name = (m.name and m.name ~= "") and m.name or "unnamed route"
    self.routeLabel:SetText(("Route: %s  (map %s)%s"):format(name, tostring(m.map or 0),
        RR.dirty and "  -- unsaved changes" or ""))
    local set = m.slots or {}
    for key, row in pairs(self.rows) do
        row.value:SetText(S.ValueText(set[key]))
    end
end

-- RR:ClearListeners (plugin unload) replaces the listener table, so the
-- refresh hook is re-added whenever the table it was added to is gone.
function S:_listen()
    if self._listenTable == RR._listeners then return end
    self._listenTable = RR._listeners
    RR:OnChange(function() S:Refresh() end)
end

function S:Show()
    self:Build()
    self:_listen()
    self.frame:Show()
    self:Refresh("show")
end
function S:Hide() if self.frame then self.frame:Hide() end end
function S:Toggle()
    self:Build()
    if self.frame:IsShown() then self:Hide() else self:Show() end
end

return S
