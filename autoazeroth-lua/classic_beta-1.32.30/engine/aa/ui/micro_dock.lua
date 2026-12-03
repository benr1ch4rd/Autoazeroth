-- aa/ui/micro_dock.lua
-- AA.MicroDock -- a small, draggable, always-on-top VERTICAL strip of icon
-- buttons for quick control without opening the main window. Modelled on the
-- ClassCodex floating loadout dock (a spec-matched floating widget): a spec-icon
-- drag handle on top, then one icon button per quick action below it.
--
-- Owner spec (2026-09-01): vertical strip; buttons = Start/Stop, Pause, the four
-- combat-mode toggles (Burst/Bloom/Flee/Drink, only the ones the current spec
-- supports), and Open Rotation Settings. Button art is placeholder Interface
-- icons -- easy to swap once seen in game.
--
-- HOST module: `local Host, AA = ...`. Everything it drives already exists --
-- AA.StartBot / AA.StopBot / AA.SetPaused (halt.lua), the modes.* config the
-- combat_modes tick reads (aa/systems/combat_modes.lua), and the main window's
-- Rotations drill-down.
local Host, AA = ...

local Theme = AA.Theme
local c = Theme and Theme.c

local BTN_DEFAULT = 26   -- default button size; ~ the rotations-row spec-icon box
local GAP  = 3
local PAD  = 4

-- Layout is user-configurable (Settings > General > Micro Dock). HORIZONTAL is
-- the default (owner, 2026-09-01): the first cut shipped vertical, which on a
-- 1920-wide UI is a 34px sliver hard against the right edge and easy to miss
-- entirely.
local ORIENT_DEFAULT   = "horizontal"
local PER_LINE_DEFAULT = 8    -- buttons along the primary axis before wrapping
local PER_LINE_MAX     = 8
local BTN_MIN, BTN_MAX = 18, 40

local Dock = { _buttons = {} }
AA.MicroDock = Dock

-- === CONFIG ==============================================================
local function cfg(k, d)
    if not AA.Config then return d end
    local v = AA.Config:Get("microdock." .. k, d)
    if v == nil then return d end
    return v
end
local function setCfg(k, v) if AA.Config then AA.Config:Set("microdock." .. k, v) end end

-- === STATE READS (pcall-guarded -- unit/mode reads can be secret in combat) ==
local function isRunning()
    local r = false
    pcall(function() r = AA.running == true end)
    return r
end
local function isPaused()
    local p = false
    pcall(function() p = AA.paused == true end)
    return p
end
local function modeOn(flag)
    local v = false
    pcall(function() v = AA.Config and AA.Config:Get("modes." .. flag, false) == true end)
    return v
end
local function modeSupported(flag)
    if not (AA.CombatModes and AA.CombatModes.Supports) then return true end
    local ok, s = pcall(function() return AA.CombatModes:Supports(flag) end)
    return ok and s and true or (ok and s ~= false)
end

-- === PER-SPEC QUICK BUTTONS ==============================================
--
-- Right-click a checkbox on a rotation's settings page and it is pinned here, for
-- this spec only. A click flips the setting; a right-click unpins it. A pin is
-- { ns, var, text } under microdock.spec_pins.<CLASS>_<spec>. Rotations are not
-- asked to declare anything, so this works on every vendored bundle as it stands.
--
-- A pin on a rotation that is not loaded is hidden. Its namespace has no live
-- settings table, so a click would have nothing true to flip.
Dock.MAX_PINS = 8
local PIN_ICON = "Interface\\ICONS\\INV_Misc_Note_01"

-- nil is "do not know": a Retail spec that will not read shows no pins rather
-- than the wrong spec's. A client with no spec system is a real answer, so it
-- keys by class alone (<CLASS>_0).
function Dock.SpecKey()
    local cls, idx
    pcall(function()
        cls = UnitClassBase and UnitClassBase("player")
        idx = GetSpecialization and GetSpecialization()
    end)
    if AA.Unwrap then cls = AA.Unwrap(cls) end
    if AA.UnwrapNum then idx = AA.UnwrapNum(idx) end
    local key
    pcall(function()
        if type(cls) ~= "string" or cls == "" then return end
        if type(idx) ~= "number" then
            local classic = false
            pcall(function() classic = AA.Flavour:IsClassic() == true end)
            if GetSpecialization and not classic then return end
            idx = 0
        end
        key = cls:upper() .. "_" .. math.floor(idx)
    end)
    return key
end

local function pinsFor(key)
    local out = {}
    local raw = key and cfg("spec_pins." .. key, nil)
    if type(raw) ~= "table" then return out end
    for _, p in ipairs(raw) do
        if type(p) == "table" and type(p.ns) == "string" and type(p.var) == "string" then
            out[#out + 1] = p
        end
    end
    return out
end

local function pinSettings(pin)
    local s
    pcall(function() s = AA.UI:Settings(pin.ns) end)
    return type(s) == "table" and s or nil
end

-- Two letters on the button tell pins apart: they all share one placeholder icon.
local function pinMark(pin)
    local text = tostring(pin.text or pin.var)
    text = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("[^%w%s]", "")
    local a, b = text:match("^(%w)%w*%s+(%w)")
    return ((a and (a .. b)) or text:sub(1, 2)):upper()
end

-- Add the pin, or take it off if it is already there. Returns true + what
-- happened, or false + why not, so the caller can say so.
function Dock:TogglePin(ns, var, text)
    local key = Dock.SpecKey()
    if not key then return false, "cannot read your spec yet" end
    local pins = pinsFor(key)
    for i, p in ipairs(pins) do
        if p.ns == ns and p.var == var then
            table.remove(pins, i)
            setCfg("spec_pins." .. key, pins)
            self:Refresh()
            return true, "unpinned"
        end
    end
    if #pins >= Dock.MAX_PINS then
        return false, "the dock holds " .. Dock.MAX_PINS .. " pins per spec"
    end
    pins[#pins + 1] = { ns = ns, var = var, text = text }
    setCfg("spec_pins." .. key, pins)
    self:Refresh()
    return true, "pinned"
end

-- === ACTIONS =============================================================
-- Right-click target: jump straight to this dock's own controls. Without it the
-- settings are discoverable only by already knowing they exist -- which is how
-- this dock managed to be invisible against the screen edge.
local function openDockSettings()
    if not AA.MainWindow then return end
    pcall(function() AA.MainWindow:Show() end)
    pcall(function()
        if AA.MainWindow.Restore then AA.MainWindow:Restore() end
    end)
    local panels = AA.MainWindow._panels or {}
    for i = 1, #panels do
        if panels[i].name == "Settings" then
            pcall(function() AA.MainWindow:SelectTab(i) end)
            break
        end
    end
    -- SECOND STEP: THE GENERAL SUB-TAB, or this lands on the wrong page.
    --
    -- Settings remembers the sub-tab you left: Settings:Create ends with
    -- self:SelectSubTab(self._activeSub or 1) and _activeSub lives on the Settings
    -- table across visits (aa/ui/panels/settings.lua). The Micro Dock block is on
    -- GENERAL specifically, so selecting the Settings tab alone dropped a user who
    -- last visited Profiles onto a page of import/export controls -- the exact
    -- discoverability failure the comment above says this right-click exists to
    -- fix. openRotationSettings below already drills a second step the same way.
    --
    -- INDEX FOUND BY NAME IN Settings.SUB_TABS, never hardcoded: the tab order has
    -- already been rearranged once (Travel was moved and relabelled) and a literal
    -- index would have silently started pointing at a different page. A missing
    -- "General" leaves the sub-tab alone rather than guessing -- SelectSubTab
    -- falls back to page 1 on an unknown index, and page 1 is not necessarily
    -- General after a reorder.
    pcall(function()
        local S = AA.Panels and AA.Panels.Settings
        if not (S and S.SelectSubTab and S.SUB_TABS) then return end
        for i = 1, #S.SUB_TABS do
            if S.SUB_TABS[i] == "General" then
                S:SelectSubTab(i)
                return
            end
        end
    end)
end

local function openRotationSettings()
    if not AA.MainWindow then return end
    pcall(function() AA.MainWindow:Show() end)
    -- EXPAND IF COLLAPSED. Show() does not un-minimize, and a minimized window
    -- hides its tabs AND its content (main_window.lua:_setMinimized), so the
    -- drill-down below ran against a collapsed window and nothing appeared --
    -- the reported "rotation settings dont actually show".
    pcall(function()
        if AA.MainWindow.Restore then AA.MainWindow:Restore() end
    end)
    -- Find and select the Rotations tab, then drill into the active rotation.
    local panels = AA.MainWindow._panels or {}
    for i = 1, #panels do
        if panels[i].name == "Rotations" then
            pcall(function() AA.MainWindow:SelectTab(i) end)
            break
        end
    end
    if AA.Panels and AA.Panels.Rotations and AA.Panels.Rotations.ShowActiveDetail then
        pcall(function() AA.Panels.Rotations:ShowActiveDetail() end)
    end
end

-- Each button: id, icon, tooltip, onClick, and optional active()/visible().
local DENY_GREEN = { 0.2, 0.9, 0.35 }   -- start / active mode glow
local DENY_RED   = { 1.0, 0.25, 0.25 }  -- stop

-- The player's MAIN-HAND item icon (inventory slot 16) -- the Start/Stop button's
-- art (owner, 2026-09-14). A file id, or nil when the slot is empty or the read
-- fails; the caller falls back to the old Charge/Kick icons rather than showing
-- a blank button. Re-read on every Refresh, so a weapon swap updates it.
local function mainHandIcon()
    local tex
    pcall(function() tex = GetInventoryItemTexture("player", 16) end)
    if type(tex) == "number" or (type(tex) == "string" and tex ~= "") then return tex end
    return nil
end

local function makeButtons()
    return {
        {
            id = "power",
            tooltip = function() return isRunning() and "Stop the bot" or "Start the bot" end,
            icon = function()
                return mainHandIcon()
                    or (isRunning() and "Interface\\ICONS\\Ability_Kick"
                        or "Interface\\ICONS\\Ability_Warrior_Charge")
            end,
            -- State at a glance with the weapon art: full colour + green glow
            -- while running, greyed out while stopped.
            desaturate = function() return not isRunning() end,
            glow = function() return isRunning() and DENY_GREEN or nil end,
            onClick = function()
                if isRunning() then
                    if AA.StopBot then AA.StopBot("micro dock") end
                else
                    if AA.StartBot then AA.StartBot() end
                end
                Dock:Refresh()
            end,
        },
        {
            id = "pause",
            tooltip = function() return isPaused() and "Resume" or "Pause" end,
            icon = function() return "Interface\\ICONS\\Spell_Nature_TimeStop" end,
            glow = function() return isPaused() and { 1.0, 0.75, 0.1 } or nil end,
            onClick = function()
                if AA.SetPaused then AA.SetPaused() end   -- toggles
                Dock:Refresh()
            end,
        },
        { id = "burst", mode = "burst", tooltip = function() return "Burst" end,
          icon = function() return "Interface\\ICONS\\Spell_Nature_BloodLust" end },
        { id = "bloom", mode = "bloom", tooltip = function() return "Bloom" end,
          icon = function() return "Interface\\ICONS\\Spell_Nature_Rejuvenation" end },
        { id = "flee", mode = "flee", tooltip = function() return "Flee" end,
          icon = function() return "Interface\\ICONS\\Ability_Rogue_Sprint" end },
        { id = "drink", mode = "drink", tooltip = function() return "Drink" end,
          icon = function() return 134852 end },   -- owner-chosen icon id, 2026-09-14
        {
            id = "rotset",
            tooltip = function() return "Open rotation settings" end,
            icon = function() return "Interface\\ICONS\\INV_Misc_Gear_01" end,
            onClick = openRotationSettings,
        },
    }
end

-- A combat-mode button's shared behaviour (visible only if supported; glows when
-- on; click flips the modes.* config the combat_modes tick reads).
local function wireModeButton(spec)
    spec.visible = function() return modeSupported(spec.mode) end
    spec.glow = function() return modeOn(spec.mode) and DENY_GREEN or nil end
    spec.onClick = function()
        if AA.Config then AA.Config:Set("modes." .. spec.mode, not modeOn(spec.mode)) end
        Dock:Refresh()
    end
end

-- === BUILD ===============================================================
function Dock:_buildButton(spec)
    local b = CreateFrame("Button", nil, self.frame)
    b:SetSize(BTN_DEFAULT, BTN_DEFAULT)   -- provisional; Dock:_layout sizes it from cfg
    -- GLOW GOES UNDER THE ICON (owner, 2026-09-01: "rather than covering it
    -- in green, can we not use a glow around the spell icon?"). It was on
    -- the OVERLAY layer at 0.85 alpha covering the whole button, which
    -- washed the artwork out instead of highlighting it. On BACKGROUND, and
    -- inset OUTWARD from the icon, only the rim shows past the icon's edge
    -- -- a coloured halo with the art left untouched.
    local glow = b:CreateTexture(nil, "BACKGROUND")
    glow:SetPoint("TOPLEFT", -3, 3)
    glow:SetPoint("BOTTOMRIGHT", 3, -3)
    glow:SetColorTexture(1, 1, 1, 0)
    b._glow = glow
    local ico = b:CreateTexture(nil, "ARTWORK")
    ico:SetAllPoints()
    ico:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    b._icon = ico
    b:SetScript("OnClick", function() if spec.onClick then spec.onClick() end end)
    -- AA-themed like the rest of the UI. PLACEMENT stays owner-relative:
    -- ShowTooltip only docks to the main window's edge for controls inside
    -- it, and the dock is its own floating window that the user may have
    -- parked anywhere -- a tooltip flying off to the main window's edge
    -- would be worse than useless.
    b:SetScript("OnEnter", function(self2)
        local text = spec.tooltip and spec.tooltip() or spec.id
        local W = AA.Widgets
        if W and W.ShowTooltip then
            W.ShowTooltip(self2, text)
        elseif GameTooltip then
            GameTooltip:SetOwner(self2, "ANCHOR_RIGHT")
            GameTooltip:SetText(text)
            GameTooltip:Show()
        end
    end)
    b:SetScript("OnLeave", function()
        local W = AA.Widgets
        if W and W.HideTooltip then W.HideTooltip() end
        if GameTooltip then GameTooltip:Hide() end
    end)
    spec._btn = b
    return b
end

-- One reusable slot per pin. The slot reads spec.pin at click time, so a spec
-- change only swaps what the slots hold.
function Dock:_quickSlot(i)
    self._quick = self._quick or {}
    local spec = self._quick[i]
    if spec then return spec end
    spec = { id = "quick" .. i, quick = true }
    spec.visible = function() return spec.pin ~= nil and pinSettings(spec.pin) ~= nil end
    spec.tooltip = function()
        local p = spec.pin
        return tostring(p and (p.text or p.var)) .. "\nClick to toggle. Right-click to unpin."
    end
    spec.icon = function() return PIN_ICON end
    spec.glow = function()
        local s = spec.pin and pinSettings(spec.pin)
        return (s and s[spec.pin.var] == true) and DENY_GREEN or nil
    end
    spec.onClick = function()
        local s = spec.pin and pinSettings(spec.pin)
        if not s then return end
        pcall(function() AA.UI:Set(spec.pin.ns, spec.pin.var, not (s[spec.pin.var] == true)) end)
        Dock:Refresh()
    end
    local b = self:_buildButton(spec)
    b:SetScript("OnMouseUp", function(_, button)
        if button == "RightButton" and spec.pin then
            Dock:TogglePin(spec.pin.ns, spec.pin.var, spec.pin.text)
        end
    end)
    local mark = b:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(mark, 10, "text_primary")
    mark:SetPoint("CENTER", b, "CENTER", 0, 0)
    b._mark = mark
    self._quick[i] = spec
    self._specs[#self._specs + 1] = spec
    return spec
end

function Dock:_syncQuick()
    local pins = pinsFor(Dock.SpecKey())
    for i = 1, #pins do
        local spec = self:_quickSlot(i)
        spec.pin = pins[i]
        spec._btn._mark:SetText(pinMark(pins[i]))
    end
    for i = #pins + 1, #(self._quick or {}) do self._quick[i].pin = nil end
end

-- What the quick buttons depend on, as one comparable string. Checked on the
-- 0.25s repaint because a rotation loading or a spec change has no event here.
function Dock:_quickState()
    local key = Dock.SpecKey()
    local parts = { tostring(key) }
    for _, p in ipairs(pinsFor(key)) do
        parts[#parts + 1] = p.ns .. "." .. p.var .. "=" .. tostring(pinSettings(p) ~= nil)
    end
    return table.concat(parts, "|")
end

function Dock:Create()
    if self.frame then return self.frame end
    local f = CreateFrame("Frame", nil, UIParent)
    f:SetFrameStrata("HIGH")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", function(self2)
        self2:StopMovingOrSizing()
        -- SAVE THE WHOLE ANCHOR, NOT JUST THE OFFSETS.
        --
        -- This used to store x/y only, and _restorePosition then applied them
        -- against a hardcoded CENTER -> BOTTOMLEFT. But the offsets GetPoint
        -- hands back are relative to whatever point the frame is ACTUALLY
        -- anchored by -- which starts as RIGHT -> RIGHT (the default placement
        -- below) and is whatever StopMovingOrSizing leaves after a drag. Two
        -- different anchor pairs, same numbers: the dock reappeared somewhere
        -- other than where it was left, which is the bug being fixed.
        --
        -- Storing point + relPoint + x + y and restoring all four is the same
        -- thing main_window.lua does for the main window (gui.pos.*).
        local point, _, relPoint, x, y = self2:GetPoint()
        setCfg("point", point)
        setCfg("relPoint", relPoint)
        setCfg("x", x)
        setCfg("y", y)
    end)

    local bg = f:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0, 0, 0, 0.55)
    self.frame = f

    -- NO SPEC/CLASS ICON (owner, 2026-09-01: "we dont need the users class or
    -- spec icon on the micro bar"). It used to double as the drag handle, so the
    -- WHOLE FRAME is the drag surface now -- f is already movable and
    -- mouse-enabled above, so dragging works from any gap around the buttons.
    -- Removing it also reclaims one cell of length.
    f:SetScript("OnMouseUp", function(_, button)
        if button == "RightButton" then openDockSettings() end
    end)

    self._specs = makeButtons()
    for _, spec in ipairs(self._specs) do
        if spec.mode then wireModeButton(spec) end
        self:_buildButton(spec)
    end

    self:_syncQuick()
    self:_layout()
    self:_restorePosition()
    self:Refresh()

    -- Keep active glows + supported set current: spec change rebuilds the strip,
    -- and a light ticker repaints the toggle/mode states.
    local ev = CreateFrame("Frame")
    ev:RegisterEvent("PLAYER_SPECIALIZATION_CHANGED")
    ev:SetScript("OnEvent", function() Dock:_layout(); Dock:Refresh() end)
    local acc = 0
    f:SetScript("OnUpdate", function(_, dt)
        acc = acc + dt
        if acc >= 0.25 then acc = 0; Dock:Refresh() end
    end)

    if not cfg("shown", true) then f:Hide() end
    return f
end

-- Position visible buttons top-to-bottom; hide unsupported ones and re-flow.
function Dock:_layout()
    local horiz   = (cfg("orient", ORIENT_DEFAULT) ~= "vertical")
    local perLine = tonumber(cfg("per_line", PER_LINE_DEFAULT)) or PER_LINE_DEFAULT
    if perLine < 1 then perLine = 1 elseif perLine > PER_LINE_MAX then perLine = PER_LINE_MAX end
    local btn = tonumber(cfg("size", BTN_DEFAULT)) or BTN_DEFAULT
    if btn < BTN_MIN then btn = BTN_MIN elseif btn > BTN_MAX then btn = BTN_MAX end

    -- Collect the visible buttons FIRST, then place them. The old version placed
    -- as it walked, so a hidden button (an unsupported combat mode) still burned
    -- its slot and left a hole in the strip.
    local vis = {}
    for _, spec in ipairs(self._specs or {}) do
        local shown = (not spec.visible) or spec.visible()
        local b = spec._btn
        if b then
            if shown then vis[#vis + 1] = b else b:Hide() end
        end
    end

    local n = #vis
    if n == 0 then
        self.frame:SetSize(btn + PAD * 2, btn + PAD * 2)
        return
    end

    -- Wrap after perLine along the PRIMARY axis. ONE number, not an explicit
    -- rows x cols: a grid can be set inconsistently with the button count and
    -- then silently drops buttons, which is a worse failure than a short row.
    local along  = math.min(n, perLine)
    local across = math.ceil(n / perLine)

    for i = 1, n do
        local b    = vis[i]
        local idx  = i - 1
        local a    = idx % perLine
        local line = math.floor(idx / perLine)
        local ox, oy
        if horiz then
            ox = PAD + a * (btn + GAP)
            oy = -(PAD + line * (btn + GAP))
        else
            ox = PAD + line * (btn + GAP)
            oy = -(PAD + a * (btn + GAP))
        end
        b:SetSize(btn, btn)
        b:ClearAllPoints()
        b:SetPoint("TOPLEFT", self.frame, "TOPLEFT", ox, oy)
        b:Show()
    end

    local cellsX = horiz and along or across
    local cellsY = horiz and across or along
    self.frame:SetSize(
        PAD * 2 + cellsX * btn + (cellsX - 1) * GAP,
        PAD * 2 + cellsY * btn + (cellsY - 1) * GAP)
end

-- Re-read the layout settings and repaint. Settings > General > Micro Dock
-- calls this whenever one of its controls changes.
function Dock:ApplySettings()
    if not self.frame then return end
    self:_layout()
    self:Refresh()
end

-- Put the dock back exactly where the user left it. Called from Create, and
-- the frame is SetClampedToScreen so a position saved at a resolution the user
-- no longer runs is pulled back on screen rather than being lost off the edge.
function Dock:_restorePosition()
    self.frame:ClearAllPoints()

    local point    = cfg("point", nil)
    local relPoint = cfg("relPoint", nil)
    local x, y     = cfg("x", nil), cfg("y", nil)

    -- ALL FOUR OR NONE. A profile saved before this fix has x/y but no anchor,
    -- and those offsets are meaningless without the point they were measured
    -- from -- applying them anyway is exactly the misplacement being fixed. So
    -- an incomplete record falls back to the default once, and the next drag
    -- writes a complete one.
    if type(point) == "string" and type(relPoint) == "string"
        and type(x) == "number" and type(y) == "number" then
        -- SetPoint throws on an unknown anchor string, and config is a file a
        -- user can edit, so a bad value must not leave the dock unanchored.
        local ok = pcall(function()
            self.frame:SetPoint(point, UIParent, relPoint, x, y)
        end)
        if ok then return end
        self.frame:ClearAllPoints()
    end

    self.frame:SetPoint("RIGHT", UIParent, "RIGHT", -12, 0)
end

-- Repaint icons + active glows (cheap; runs on the throttled ticker).
function Dock:Refresh()
    if not self.frame then return end
    local state = self:_quickState()
    if state ~= self._quickSeen then
        self._quickSeen = state
        self:_syncQuick()
        self:_layout()
    end
    for _, spec in ipairs(self._specs or {}) do
        local b = spec._btn
        if b and b:IsShown() then
            if spec.icon then b._icon:SetTexture(spec.icon()) end
            b._icon:SetDesaturated((spec.desaturate and spec.desaturate()) and true or false)
            local g = spec.glow and spec.glow()
            if g then b._glow:SetColorTexture(g[1], g[2], g[3], 0.85)
            else b._glow:SetColorTexture(1, 1, 1, 0) end
        end
    end
end

function Dock:Toggle()
    if not self.frame then self:Create() end
    if self.frame:IsShown() then
        self.frame:Hide(); setCfg("shown", false)
    else
        self.frame:Show(); setCfg("shown", true); self:Refresh()
    end
end

return Dock
