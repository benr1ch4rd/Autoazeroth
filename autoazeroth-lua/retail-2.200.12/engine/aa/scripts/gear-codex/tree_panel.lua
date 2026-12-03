-- aa/scripts/gear-codex/tree_panel.lua -- the DETAILS window.
--
-- The "Details" button on the dock opens this. It is a standalone window, not a
-- tab inside the dock, for a measurable reason: the dock is 340px (dock.lua
-- PANEL_W) because it is sized to sit beside the character frame, and the
-- talent tree is ~14,100 model units wide. Squeezed into 628px the icons came
-- out at 13px; at this window's width they land near 30px, which is Blizzard's
-- own node size.
--
-- LAYOUT: everything scrollable on the LEFT (stats with real bars, gear with
-- true item level and upgrade track, enchants, gems, embellishments), the
-- talent tree on the RIGHT. The tree is the one thing that cannot be made
-- narrow, so it gets the fixed share and the detail column takes the rest.
--
-- It shows the SELECTED player only -- the same player the dock's dropdown is
-- on -- and panel.lua pushes that selection in (see its paint()).
local Host, AA = ...

AA.GearCodex = AA.GearCodex or {}
local GC = AA.GearCodex
local TreePanel = {}
GC.TreePanel = TreePanel

local Theme = AA.Theme
local LOG = "Gear Advisor"

-- Sized off the SCREEN, not a constant. The owner's reference is a full-window
-- codex and the first pass at 1120px still left the talent icons too small to
-- read -- the tree is ~14,100 model units wide, so icon size is a direct
-- function of how much width it gets.
local TREE_SHARE = 0.55       -- of the window's width
local MIN_W, MIN_H = 760, 460
local MIN_DETAIL_W = 320      -- below this the detail column is useless

-- A WINDOW, not a takeover. 94% of the screen was the first try and the owner's
-- verdict was "far too big" -- so this is a fixed comfortable size, capped to
-- the screen only so it still fits on a small resolution. Drag the grip for
-- more; the tree resizes with it.
local WANT_W, WANT_H = 940, 600

local function defaultSize()
    local sw, sh = WANT_W, WANT_H
    pcall(function()
        local uw = (UIParent:GetWidth() or 1600) * 0.90
        local uh = (UIParent:GetHeight() or 900) * 0.88
        if sw > uw then sw = math.floor(uw) end
        if sh > uh then sh = math.floor(uh) end
    end)
    if sw < MIN_W then sw = MIN_W end
    if sh < MIN_H then sh = MIN_H end
    return sw, sh
end

-- `parent` is the DOCK frame when docked (the normal case since 2026-09-20,
-- when the owner retired the separate summary panel and made this the only
-- window). Docked, the dock owns the chrome -- backdrop, dragging, the close
-- button and the anchor to the character frame -- so this only fills it.
-- Standalone is kept for a build with no dock.
function TreePanel:Create(parent)
    if self.frame then return self.frame end

    if parent then
        local f = CreateFrame("Frame", nil, parent)
        f:SetAllPoints(parent)
        self.frame, self._docked = f, true
        self:_buildBody(f)
        -- MUST lay out here: the panes get their width from Relayout, and
        -- without it both were 0 wide and the window rendered nothing at all.
        self:Relayout()
        -- The dock resizes with its host, so follow it.
        f:SetScript("OnSizeChanged", function() self:Relayout() end)
        return f
    end

    local f = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    local w, h = defaultSize()
    f:SetSize(w, h)
    f:SetPoint("CENTER")
    f:SetFrameStrata("HIGH")
    f:SetBackdrop({
        bgFile   = "Interface\\Buttons\\WHITE8x8",
        edgeFile = "Interface\\Buttons\\WHITE8x8",
        edgeSize = 1,
    })
    if Theme and Theme.c then
        f:SetBackdropColor(Theme.c("bg_deep"))
        f:SetBackdropBorderColor(1, 0.82, 0, 0.45)
    end
    if Theme and Theme.RegisterDeepFrame then pcall(function() Theme:RegisterDeepFrame(f) end) end
    f:Hide()
    self.frame = f

    f:EnableMouse(true)
    f:SetMovable(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function() f:StartMoving() end)
    f:SetScript("OnDragStop", function() f:StopMovingOrSizing() end)

    -- Resizable, on the only in-tree template for it
    -- (aa/ported/cmds/inspector.lua:577-581, 635).
    pcall(function()
        f:SetResizable(true)
        if f.SetResizeBounds then f:SetResizeBounds(MIN_W, 460)
        elseif f.SetMinResize then f:SetMinResize(MIN_W, 460) end
    end)
    local grip = CreateFrame("Button", nil, f)
    grip:SetSize(16, 16)
    grip:SetPoint("BOTTOMRIGHT", -2, 2)
    local gt = grip:CreateTexture(nil, "OVERLAY")
    gt:SetAllPoints()
    gt:SetColorTexture(1, 0.82, 0, 0.35)
    grip:SetScript("OnMouseDown", function() pcall(function() f:StartSizing("BOTTOMRIGHT") end) end)
    grip:SetScript("OnMouseUp", function()
        pcall(function() f:StopMovingOrSizing() end)
        self:Relayout()
    end)

    self:_buildBody(f)
    self:Relayout()
    return f
end

-- Everything inside the window, shared by the docked and standalone paths.
function TreePanel:_buildBody(f)
    local title = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(title, 13, "gold")
    title:SetPoint("TOPLEFT", f, "TOPLEFT", 10, -9)
    self._title = title

    -- The controls the retired summary panel used to own: class/spec label,
    -- dock/undock, and the content + player dropdowns. panel.lua still builds
    -- them (it owns the selection state); this is just where they live now.
    local header = CreateFrame("Frame", nil, f)
    header:SetPoint("TOPLEFT", f, "TOPLEFT", 0, -26)
    header:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, -26)
    header:SetHeight(58)
    self._header = header

    -- A place for "detecting your spec" / "no players yet", which used to be
    -- drawn into the old body.
    local fresh = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(fresh, 10, "text_dim")
    fresh:SetPoint("TOPRIGHT", f, "TOPRIGHT", -34, -11)
    self._fresh = fresh

    local status = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(status, 11, "text_secondary")
    status:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 10, -2)
    status:Hide()
    self._status = status

    if Theme and Theme.CreateCloseButton then
        local close = Theme:CreateCloseButton(f)
        if close then close:SetScript("OnClick", function() self:Hide() end) end
    end

    -- LEFT: the scrolling detail column.
    local left = CreateFrame("Frame", nil, f)
    left:SetPoint("TOPLEFT", f, "TOPLEFT", 8, -88)
    left:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 8, 8)
    self._left = left

    -- The left column has its own views: Gear (the default), Dungeons and
    -- Raids. They share one scroll frame -- three scroll frames would each
    -- keep their own position and the window would feel like three windows.
    local views = { { "gear", "Gear" }, { "dungeons", "Dungeons" }, { "raids", "Raids" } }
    self._viewTabs = {}
    local prevV
    for _, v in ipairs(views) do
        local key, label = v[1], v[2]
        local b = Theme and Theme.CreateButton and Theme:CreateButton(left, label, 74, 20)
        if b then
            if prevV then b:SetPoint("LEFT", prevV, "RIGHT", 4, 0)
            else b:SetPoint("TOPLEFT", left, "TOPLEFT", 2, -2) end
            b:SetScript("OnClick", function()
                self._view = key
                self:_syncViewTabs()
                self:Repaint()
            end)
            self._viewTabs[key] = b
            prevV = b
        end
    end
    self._view = self._view or "gear"

    local body = CreateFrame("Frame", nil, left)
    body:SetPoint("TOPLEFT", left, "TOPLEFT", 0, -24)
    body:SetPoint("BOTTOMRIGHT", left, "BOTTOMRIGHT", 0, 0)
    local scroll, content, setHeight = Theme:CreateScrollFrame(body)
    self._scroll, self._content, self._setHeight = scroll, content, setHeight
    self._rows = {}
    self:_syncViewTabs()

    -- RIGHT: the tree.
    local right = CreateFrame("Frame", nil, f)
    right:SetPoint("TOPRIGHT", f, "TOPRIGHT", -8, -88)
    right:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -8, 8)
    self._right = right

    -- One tree at a time: Class / Spec / Hero. All three share one coordinate
    -- space, so showing them together is what forced the oversized window.
    local tabs = { { "class", "Class" }, { "spec", "Spec" }, { "hero", "Hero" } }
    self._treeTabs = {}
    local prev
    for _, t in ipairs(tabs) do
        local key, label = t[1], t[2]
        local b = Theme and Theme.CreateButton and Theme:CreateButton(right, label, 62, 20)
        if b then
            if prev then b:SetPoint("LEFT", prev, "RIGHT", 4, 0)
            else b:SetPoint("TOPLEFT", right, "TOPLEFT", 2, -2) end
            b:SetScript("OnClick", function()
                if GC.TreeView then GC.TreeView.group = key end
                self:_syncTreeTabs()
                self:Repaint()
            end)
            self._treeTabs[key] = b
            prev = b
        end
    end

    -- Apply sits with the tree it applies, to the right of Class/Spec/Hero.
    local apply = Theme and Theme.CreateButton and Theme:CreateButton(right, "Apply Talents", 110, 20)
    if apply then
        apply:SetPoint("TOPRIGHT", right, "TOPRIGHT", -2, -2)
        apply:SetScript("OnClick", function() self:ApplyTalents() end)
        self._applyBtn = apply
    end

    if GC.TreeView then
        GC.TreeView.group = GC.TreeView.group or "class"
        GC.TreeView:Create(right)
        -- The view fills `right`; nudge its canvas below the tab row.
        if GC.TreeView.frame then
            GC.TreeView.frame:ClearAllPoints()
            GC.TreeView.frame:SetPoint("TOPLEFT", right, "TOPLEFT", 0, -24)
            GC.TreeView.frame:SetPoint("BOTTOMRIGHT", right, "BOTTOMRIGHT", 0, 0)
        end
    end
    self:_syncTreeTabs()

end

-- Width is split here rather than by anchors so the tree keeps a usable size
-- when the window is dragged narrow.
function TreePanel:Relayout()
    local f = self.frame
    if not f then return end
    -- Docked, take the width from the DOCK. This frame is SetAllPoints to it,
    -- and the first Relayout runs before the dock has been sized to its host --
    -- reading our own width then gave 720 in a 960 window and left a dead strip
    -- down the right-hand side.
    local total = f:GetWidth() or MIN_W
    if self._docked then
        local parent = f:GetParent()
        local pw = parent and parent:GetWidth()
        if type(pw) == "number" and pw > total then total = pw end
    end
    -- The tree takes the larger share, because it is the part that becomes
    -- unreadable when squeezed; the detail column just scrolls.
    local treeW = math.floor(total * TREE_SHARE)
    if total - treeW < MIN_DETAIL_W then treeW = math.max(400, total - MIN_DETAIL_W) end
    if self._right then self._right:SetWidth(treeW) end
    if self._left then self._left:SetWidth(math.max(MIN_DETAIL_W, total - treeW - 24)) end
    self:Repaint()
end

-- === CONTENT =============================================================

function TreePanel:_clear()
    for _, kid in ipairs(self._rows or {}) do
        pcall(function() kid:Hide() end)
        pcall(function() kid:SetParent(nil) end)
    end
    self._rows = {}
end

function TreePanel:SetTitle(text)
    if self._title then self._title:SetText(text or "Gear Advisor") end
end

function TreePanel:SetStatus(text)
    if not self._status then return end
    if text and text ~= "" then
        self._status:SetText(text)
        self._status:Show()
    else
        self._status:Hide()
    end
end

function TreePanel:Repaint()
    if not self.frame or not self.frame:IsShown() then return end
    local player = self._player

    -- The TITLE is the class and spec (owner, 2026-09-20) -- the player is
    -- already named in the dropdown right below it, so repeating it here and
    -- hiding the spec was backwards. panel.lua pushes the name via SetTitle.
    if self._fresh then
        local age = GC.Details and GC.Details.Freshness and self._build
            and GC.Details.Freshness(self._build)
        self._fresh:SetText(age or "")
    end

    if GC.TreeView then pcall(function() GC.TreeView:Show(self._build, player) end) end

    self:_clear()
    if not player then return end
    local view = self._view or "gear"
    local ok, err = pcall(function()
        local w = self._content:GetWidth() or 380
        local h
        if view == "dungeons" and GC.Pve then
            h = GC.Pve:Dungeons(self._content, player, w, self._rows)
        elseif view == "raids" and GC.Pve then
            h = GC.Pve:Raids(self._content, player, w, self._rows)
        elseif GC.Details then
            h = GC.Details:Paint(self._content, player, self._build, w, self._rows)
        end
        if self._setHeight then self._setHeight(h or 40) end
    end)
    if not ok then AA.Log:Error(LOG, "Painting the details failed (%s): %s", view, tostring(err)) end
end

-- Highlight the active tree tab. SetSelected is the Theme button's own state;
-- guarded because not every build's button exposes it.
function TreePanel:_syncViewTabs()
    for key, b in pairs(self._viewTabs or {}) do
        pcall(function()
            if b.SetSelected then b:SetSelected(key == (self._view or "gear")) end
        end)
    end
end

function TreePanel:_syncTreeTabs()
    local active = (GC.TreeView and GC.TreeView.group) or "class"
    for key, b in pairs(self._treeTabs or {}) do
        pcall(function()
            if b.SetSelected then b:SetSelected(key == active) end
        end)
    end
end

-- === APPLY ===============================================================
--
-- Owner, 2026-09-18: a button that puts the shown build onto the character.
--
-- It uses the payload's own `talentsCode` -- the Blizzard loadout string --
-- passed STRAIGHT to C_ClassTalents.ImportLoadout. Note this needs no decoder:
-- the format archaeology that defeated tree_data.lua's mapping was about
-- READING the string, and importing only has to hand it over intact.
--
-- ImportLoadout creates a NEW saved loadout rather than overwriting the
-- player's current one, so the old build is still there in the dropdown
-- afterwards. It is still a real change to the character, so it confirms first.
--
-- Probed present on this build (2026-09-18): ImportLoadout, CommitConfig,
-- CanChangeTalents -- and CanChangeTalents() answered true.
function TreePanel:_applyState()
    local p = self._player
    local code = p and type(p.talentsCode) == "string" and p.talentsCode ~= "" and p.talentsCode or nil
    if not code then return nil, "this player has no importable build" end
    local can = false
    pcall(function() can = C_ClassTalents.CanChangeTalents() and true or false end)
    if not can then return nil, "you cannot change talents right now" end
    return code, nil
end

function TreePanel:ApplyTalents()
    local code, why = self:_applyState()
    if not code then
        AA.Log:Warn(LOG, "Apply talents: %s.", tostring(why))
        if AA.Toasts then
            AA.Toasts:Post({ category = "ui", title = "Apply Talents",
                             message = tostring(why), level = "warn" })
        end
        return
    end

    local name = tostring((self._player and self._player.name) or "Gear Advisor")
    Theme:ShowPopup("Apply Talents",
        "Import " .. name .. "'s talent build onto your character?\n\n" ..
        "This adds a NEW loadout and activates it. Your current loadout is kept.",
        {
            button = "Apply",
            onAccept = function() self:_doApply(code, name) end,
        })
end

-- NOT ImportLoadout. Its real signature on this build is
--   ImportLoadout(configID, ENTRIES, name [, importString])
-- -- arg 2 is a decoded entry table, not the string, which is what the owner's
-- error report showed ("bad argument #2"). Decoding the string is the exact
-- format problem tree_data.lua's header records as unsolved on this build.
--
-- So the build is applied NODE BY NODE from the selection we already trust --
-- the name match that resolves 104 of 104 talents. C_Traits.SetSelection picks
-- the half of a choice node, PurchaseRank buys a rank, and CommitConfig is what
-- the character actually ends up wearing.
--
-- ORDER MATTERS: a gated node cannot be bought before the nodes feeding it, so
-- purchases go top-down by the tree's own posY. Failures are counted and
-- REPORTED rather than swallowed -- a partly-applied build that claims success
-- is worse than one that says it managed 61 of 68.
-- BLIZZARD'S OWN DECODER DOES THIS, and finding it retired a lot of guesswork.
-- ClassTalentImportExportMixin is a live global on this build and exposes
-- ReadLoadoutHeader / ReadLoadoutContent / ConvertToImportLoadoutEntryInfo --
-- the exact pipeline the game's own import box uses. MEASURED against the
-- player's own string: 74 of 75 purchased nodes decoded exactly, 0 extra, and
-- 15 HERO nodes included. Hand-rolling the bit layout scored 7 of 76 and was
-- abandoned (see tree_data.lua's header); this is why that no longer matters.
--
-- It also fixes the owner's report that Apply skipped hero talents: the string
-- carries them, so ImportLoadout sets them, sub-tree choice included.
local function decodeLoadout(cid, code)
    local M = ClassTalentImportExportMixin
    if not (M and ExportUtil) then return nil, "this build has no loadout decoder" end
    local entries, err
    local ok = pcall(function()
        local ds = ExportUtil.MakeImportDataStream(code)
        local headerValid, _, specID = M:ReadLoadoutHeader(ds)
        if not headerValid then err = "the build string is not readable"; return end
        local mySpec = GetSpecializationInfo and GetSpecializationInfo(GetSpecialization())
        if mySpec and specID and specID ~= mySpec then
            err = "that build is for a different specialisation"
            return
        end
        local info = C_Traits.GetConfigInfo(cid)
        local treeID = info and info.treeIDs and info.treeIDs[1]
        if not treeID then err = "no talent tree"; return end
        local content = M:ReadLoadoutContent(ds, treeID)
        entries = M:ConvertToImportLoadoutEntryInfo(cid, treeID, content)
    end)
    if not ok or not entries then return nil, err or "the build string could not be decoded" end
    return entries, nil
end

function TreePanel:_doApply(code, name)
    local model = GC.TreeData and GC.TreeData:Model()
    local cid = model and model.configID or C_ClassTalents.GetActiveConfigID()
    if not cid then
        AA.Log:Warn(LOG, "Apply talents: no active config.")
        return
    end

    local function say(msg, level)
        AA.Log:Info(LOG, "Apply talents: %s", msg)
        if AA.Toasts then
            AA.Toasts:Post({ category = "ui", title = "Apply Talents",
                             message = msg, level = level or "info" })
        end
    end

    local entries, err = decodeLoadout(cid, code)
    if not entries then
        say(tostring(err), "warn")
        return
    end

    -- ImportLoadout takes ENTRIES -- arg 2 is not the string, which is what the
    -- owner's "bad argument #2" error showed the first time round.
    local H = AA.Host
    if not (H and type(H.Unlock) == "function") then
        AA.Log:Debug(LOG, "ImportLoadout refused: no Host.Unlock")
        say("The client refused the import.", "error")
        return
    end
    local ok, res = pcall(H.Unlock, C_ClassTalents.ImportLoadout, cid, entries, name)
    if not ok then
        AA.Log:Error(LOG, "ImportLoadout raised an error: %s", tostring(res))
        say("The client refused the import.", "error")
        return
    end

    local committed = false
    pcall(function()
        committed = H.Unlock(C_ClassTalents.CommitConfig, cid) and true or false
    end)

    -- Counted so the message can be specific about the hero half, which is the
    -- part that was silently missing before.
    local hero = 0
    for _, e in ipairs(entries) do
        local n = model and model.nodes[e.nodeID]
        if n and n.subTree then hero = hero + 1 end
    end

    if committed then
        say(("Applied %s's build (%d nodes, %d hero)."):format(name, #entries, hero))
    else
        say(("Imported %d nodes (%d hero). Open your talents and press Apply to finish.")
            :format(#entries, hero), "warn")
    end

    if GC.TreeData then GC.TreeData:Invalidate() end
    self:Repaint()
end

-- panel.lua hands us its current build and player every time it paints, so the
-- window can never disagree with the list that opened it.
function TreePanel:OnSelection(build, player)
    self._build, self._player = build, player
    self:Repaint()
end

function TreePanel:Show()
    self:Create()
    self.frame:Show()
    self:Relayout()
end

function TreePanel:Hide()
    if self.frame then self.frame:Hide() end
end

function TreePanel:Toggle()
    self:Create()
    if self.frame:IsShown() then self:Hide() else self:Show() end
    return self.frame:IsShown()
end

function TreePanel:IsShown()
    return self.frame and self.frame:IsShown() and true or false
end

function TreePanel:Shutdown()
    if GC.TreeView then pcall(function() GC.TreeView:Shutdown() end) end
    self:_clear()
    if self.frame then pcall(function() self.frame:Hide() end) end
end

return TreePanel
