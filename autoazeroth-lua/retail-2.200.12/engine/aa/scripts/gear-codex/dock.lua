-- aa/scripts/gear-codex/dock.lua -- attaching the panel to the character window.
--
-- Modelled on the ClassCodex addon's dock, at the owner's request. AA.MicroDock
-- already establishes the precedent of copying that addon's dock model.
--
-- TAINT LAW FOR THIS FILE. AA runs inside the unlocker's tainted environment
-- and the project rule is that Blizzard-UI taint errors are ours. Therefore:
--   * we only READ Blizzard frame state and ANCHOR to it;
--   * HookScript only, never SetScript, on a Blizzard frame;
--   * SetPoint/SetParent/SetFrameStrata are called on OUR panel, never on
--     CharacterFrame or PaperDollFrame;
--   * we never call CharacterFrame:Hide()/:Show() -- HideUIPanel refuses to run
--     for insecure callers in combat. We hide our own frame instead.
--
-- WHY TWO HOSTS. Opening the character window on a Reputation/PvP/Pet tab
-- shows CharacterFrame WITHOUT PaperDollFrame, so a PaperDoll-only rule leaves
-- the panel hidden until the user switches tabs. Measured live: IsShown() is
-- per-frame and not ancestor-derived, so PaperDollFrame:IsShown() can be true
-- while CharacterFrame:IsShown() is false.
--
-- ACTIVEHOST USES IsVisible(), NOT IsShown(). Measured live 2026-09-09 with
-- the character window CLOSED: CharacterFrame shown=false, but
-- PaperDollFrame shown=true anyway -- IsShown() is only the frame's own flag
-- and does not fold in ancestor state. IsVisible() does (frame AND every
-- ancestor shown), which is the actual question "is this host on screen right
-- now?". That bug made the dock panel visible forever.
--
-- THE DOCK FRAME IS THE PANEL'S PARENT. script.lua calls
-- GC.Panel:Create(GC.Dock.frame) right after Init, so this frame is not an
-- empty box: it owns the geometry and the panel fills it.
local Host, AA = ...

AA.GearCodex = AA.GearCodex or {}
local GC = AA.GearCodex
local Dock = { _hosts = {} }
GC.Dock = Dock

local LOG = "Gear Advisor"
local CFG_FLOATING = "gearcodex.floating"
local CFG_FLOAT_X = "gearcodex.float_x"
local CFG_FLOAT_Y = "gearcodex.float_y"
local Theme = AA.Theme

-- Measured live 2026-09-08: CharacterFrame and PaperDollFrame are both
-- 378 x 424 at strata HIGH, so the panel sits at DIALOG to stay above them.
-- SIZED FOR THE DETAILS WINDOW. This was 340x424 when the dock held the old
-- summary panel; the owner retired that panel (2026-09-20) in favour of the
-- Details view, which carries the talent tree and therefore cannot be narrow.
local PANEL_W, MIN_H = 960, 600

local function inCombat()
    local c = false
    pcall(function() c = InCombatLockdown and InCombatLockdown() and true or false end)
    return c
end

function Dock:RegisterHost(frame, opts)
    if not frame then return end
    opts = opts or {}
    self._hosts[#self._hosts + 1] = {
        frame = frame,
        point = opts.point or "TOPLEFT",
        relativePoint = opts.relativePoint or "TOPRIGHT",
        xOffset = opts.xOffset or -5,
        yOffset = opts.yOffset or 0,
        priority = opts.priority or 0,
    }
    table.sort(self._hosts, function(a, b) return a.priority > b.priority end)
end

function Dock:ActiveHost()
    for i = 1, #self._hosts do
        local h = self._hosts[i]
        local visible = false
        pcall(function() visible = h.frame:IsVisible() and true or false end)
        if visible then return h end
    end
    return nil
end

function Dock:IsFloating()
    return AA.Config and AA.Config:Get(CFG_FLOATING, false) and true or false
end

function Dock:Anchor()
    if self._down then return end
    if not self.frame or self:IsFloating() then return end
    local h = self:ActiveHost()
    if not h then return end
    self.frame:ClearAllPoints()
    self.frame:SetPoint(h.point, h.frame, h.relativePoint, h.xOffset, h.yOffset)
    -- Match the host's height, but NEVER shrink below MIN_H. The character
    -- frame is ~424px and the window now holds the talent tree, which is
    -- unreadable at that height -- matching the host exactly was right for the
    -- old 340px summary panel and is wrong for this one.
    local hh = MIN_H
    pcall(function() hh = h.frame:GetHeight() or MIN_H end)
    if type(hh) ~= "number" or hh < MIN_H then hh = MIN_H end
    self.frame:SetHeight(hh)
end

function Dock:SetFloating(on)
    on = on and true or false
    if AA.Config then AA.Config:Set(CFG_FLOATING, on) end
    if not self.frame then return end
    if on then
        self.frame:SetParent(UIParent)
        self.frame:SetFrameStrata("HIGH")
        self.frame:SetMovable(true)
        self.frame:ClearAllPoints()
        -- Restore a saved drag position when one exists (ClassCodex dock shape:
        -- TOPLEFT anchored off UIParent's BOTTOMLEFT by the raw GetLeft/GetTop
        -- values, which round-trips correctly); fall back to centring when the
        -- user has never dragged it.
        local x, y
        if AA.Config then
            x = AA.Config:Get(CFG_FLOAT_X, nil)
            y = AA.Config:Get(CFG_FLOAT_Y, nil)
        end
        if x and y then
            self.frame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", x, y)
        else
            self.frame:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
        end
        self.frame:SetHeight(MIN_H)
        self.frame:Show()
    else
        self.frame:SetMovable(false)
        self.frame:SetFrameStrata("DIALOG")
        self:Anchor()
    end
end

function Dock:Toggle() self:SetFloating(not self:IsFloating()) end

function Dock:Sync()
    -- _down is the whole reason the surviving Blizzard hooks are harmless. See
    -- Shutdown.
    if self._down then return end
    if not self.frame then return end
    -- _dismissed is the close button's "user dismissed it" flag: session state,
    -- never persisted. It is cleared by the OnShow hook path (see hostShown
    -- below), the next time a host actually becomes visible -- that is what
    -- makes the close button read as "gone now, back next time you open your
    -- character window" instead of doing nothing (the very next Sync() driven
    -- by the OnShow/anchor-refresh path would otherwise re-show it at once).
    if self._dismissed then
        self.frame:Hide()
        return
    end
    if self:IsFloating() then return end
    if self:ActiveHost() then
        self:Anchor()
        self.frame:Show()
    else
        -- OUR frame, never the Blizzard one.
        self.frame:Hide()
    end
end

-- Close button handler: hide the panel now and return it to docked mode, so
-- the next character-window open comes back docked rather than floating.
function Dock:OnClose()
    self._dismissed = true
    self:SetFloating(false)
    if self.frame then pcall(function() self.frame:Hide() end) end
end

-- The OnSizeChanged hook fires in combat. Re-anchoring then is a distraction
-- for the same reason a mid-pull relayout is, so it is held and released by
-- OnCombatEnd rather than dropped.
function Dock:OnCombatEnd()
    if self._down then return end
    if not self._pendingAnchor then return end
    self._pendingAnchor = false
    if self:IsFloating() then return end
    self:Anchor()
end

-- HOOK INSTALLATION IS ONCE PER SESSION, NOT ONCE PER LOAD.
--
-- Host:Require re-executes this chunk on every load, so `Dock` above is a FRESH
-- table with _inited false each time. A per-table guard would therefore let a
-- load/unload/load cycle install a SECOND pair of hooks on the Blizzard frames
-- while the first closures still held the old, dead frame -- and HookScript
-- cannot be undone. So the guard lives on AA.GearCodex, which survives a
-- reload, and every hook resolves GC.Dock at CALL time. That gives both halves
-- for free: the surviving hooks drive whichever Dock is current, and they go
-- inert the moment that Dock is shut down.
local function liveDock()
    local d = GC.Dock
    if d and not d._down then return d end
    return nil
end

local function hookShowHide(frame, onShow, onHide)
    if not frame or not frame.HookScript then return end
    -- HookScript, never SetScript: their handler must keep running.
    frame:HookScript("OnShow", onShow)
    frame:HookScript("OnHide", onHide)
end

local function installHooks()
    if GC._hooksInstalled then return end
    GC._hooksInstalled = true

    local function sync()
        local d = liveDock()
        if d then pcall(function() d:Sync() end) end
    end
    -- The close button's "user dismissed it" flag must clear the moment a host
    -- actually becomes visible again -- BEFORE Sync() decides -- so a reopened
    -- character window comes back docked instead of staying hidden forever.
    local function hostShown()
        local d = liveDock()
        if d then pcall(function()
            d._dismissed = false
            d:Sync()
        end) end
    end
    hookShowHide(PaperDollFrame, hostShown, sync)
    hookShowHide(CharacterFrame, hostShown, sync)

    if CharacterFrame and CharacterFrame.HookScript then
        CharacterFrame:HookScript("OnSizeChanged", function()
            local d = liveDock()
            if not d then return end
            pcall(function()
                if d:IsFloating() then return end
                if inCombat() then d._pendingAnchor = true; return end
                d:Anchor()
            end)
        end)
    end
end

function Dock:Init()
    if self._inited then return end
    self._inited = true
    self._down = false
    self._dismissed = false

    -- STANDALONE WINDOW, NOT AN INSET PANEL. Theme:CreatePanel paints bg_panel
    -- (white at 3% alpha) with a gold_dim border -- correct for a panel sitting
    -- on an already-dark surface, but this dock floats/docks on its own, so
    -- that combination reads as "a gold outline around a see-through white
    -- box" (owner report, live, 2026-09-09). The house pattern for a
    -- standalone window is main_window.lua:258-269: bg_deep, the only opaque
    -- surface in the palette, with a thin soft gold border.
    if Theme and Theme.c then
        self.frame = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
        self.frame:SetBackdrop({
            bgFile   = "Interface\\Buttons\\WHITE8x8",
            edgeFile = "Interface\\Buttons\\WHITE8x8",
            edgeSize = 1,
        })
        self.frame:SetBackdropColor(Theme.c("bg_deep"))
        self.frame:SetBackdropBorderColor(1, 0.82, 0, 0.45)  -- thin soft gold, no glow
    else
        self.frame = CreateFrame("Frame", nil, UIParent)
    end
    self.frame:SetWidth(PANEL_W)
    self.frame:SetHeight(MIN_H)
    self.frame:Hide()
    -- Set AFTER the colour above, so the user's opacity slider still drives
    -- bg_deep the way it drives every other standalone window.
    if Theme and Theme.RegisterDeepFrame then pcall(function() Theme:RegisterDeepFrame(self.frame) end) end

    -- Draggable ONLY while floating -- house pattern from
    -- aa/ui/main_window.lua:272-274. OUR frame only, never a Blizzard one.
    self.frame:EnableMouse(true)
    self.frame:RegisterForDrag("LeftButton")
    self.frame:SetScript("OnDragStart", function()
        if not self:IsFloating() then return end
        self.frame:StartMoving()
    end)
    self.frame:SetScript("OnDragStop", function()
        self.frame:StopMovingOrSizing()
        -- Only persist a position that came from an actual float-drag; a
        -- spurious OnDragStop while docked (mouse released without the guard
        -- above ever starting a move) must not clobber a saved float spot with
        -- the docked frame's anchored geometry.
        if not self:IsFloating() then return end
        local x, y
        pcall(function() x = self.frame:GetLeft() end)
        pcall(function() y = self.frame:GetTop() end)
        if AA.Config and x and y then
            AA.Config:Set(CFG_FLOAT_X, x)
            AA.Config:Set(CFG_FLOAT_Y, y)
        end
    end)

    -- Close button: the only way back from floating, so it must be visible in
    -- both docked and floating modes. It is a child of self.frame, so it
    -- follows the frame's own Show/Hide automatically.
    if Theme and Theme.CreateCloseButton then
        self.closeBtn = Theme:CreateCloseButton(self.frame)
        self.closeBtn:ClearAllPoints()
        self.closeBtn:SetPoint("TOPRIGHT", self.frame, "TOPRIGHT", -4, -4)
        -- Sit above the panel content (added later by Panel:Create) so clicks
        -- reach the button rather than the content underneath it.
        pcall(function()
            local lvl = self.frame:GetFrameLevel()
            if lvl then self.closeBtn:SetFrameLevel(lvl + 10) end
        end)
        self.closeBtn:Show()
        -- Theme:CreateCloseButton's default OnClick is a plain parent:Hide();
        -- ours also has to re-dock and set the dismissed flag, so override it.
        self.closeBtn:SetScript("OnClick", function() self:OnClose() end)
    end

    -- PaperDollFrame outranks CharacterFrame so the Paper Doll tab wins when
    -- both are up; CharacterFrame is the fallback for the other tabs.
    self:RegisterHost(PaperDollFrame, { priority = 10, xOffset = -5, yOffset = 0 })
    self:RegisterHost(CharacterFrame, { priority = 0, xOffset = -5, yOffset = -1 })

    installHooks()

    self:SetFloating(self:IsFloating())
    self:Sync()
end

function Dock:Shutdown()
    -- WoW frames cannot be destroyed and HookScript cannot be undone, so the
    -- OnShow/OnHide/OnSizeChanged hooks outlive us. They do NOT "no-op once the
    -- frame is hidden" -- Sync() would happily Show() it again the next time the
    -- user opened the character window, resurrecting an unloaded plugin's
    -- panel. _down is what actually makes them inert: Sync and Anchor honour it,
    -- and liveDock() refuses to hand a shut-down Dock to a hook at all.
    self._down = true
    self._pendingAnchor = false
    if self.frame then pcall(function() self.frame:Hide() end) end
end
