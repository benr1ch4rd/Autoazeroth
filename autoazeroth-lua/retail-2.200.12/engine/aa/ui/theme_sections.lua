-- aa/ui/theme_sections.lua
-- Collapsible-section helpers on the shared Theme: ExpanderHeader, Collapse,
-- FlowArrange, CollapsibleHeader, SectionFlow, FlowOf, RevealWidget.
--
-- WHY A FILE OF ITS OWN: aa/ui/theme.lua is FROZEN into the loader
-- (tools/pack_engine.py FROZEN list), so an engine ship never delivers an edit
-- to it. These helpers were first added there (2026-11-07) and testers got the
-- new Settings/Stats pages with the OLD Theme -- "attempt to call a nil value"
-- at stats.lua _addHeader and settings.lua Create. This file is delivered by
-- the engine and extends AA.Theme at load; a Theme that already has the
-- helpers (a later loader build) is left alone.
local Host, AA = ...
local Theme = AA and AA.Theme
if type(Theme) ~= "table" or Theme.SectionFlow then return end

-- theme.lua keeps its colour lookup file-local, so this file has its own copy
-- of the same behaviour: a known colour's tuple, else the secondary text colour.
local function c(name)
    local tuple = Theme.colors[name] or Theme.colors.text_secondary
    if type(tuple) ~= "table" then return 1, 1, 1, 1 end
    return unpack(tuple)
end

-- Theme:ExpanderHeader(parent, text, collapsed[, fontSize]) -- the Stats tab's
-- expander look, shared (Stats and the Settings section headers both use it):
-- a 12-wide ">" (collapsed) / "v" (open) glyph in text_dim, then the label in
-- gold (text_secondary below 12pt), cyan_light on hover. ASCII glyphs because
-- the client font has no triangle. Returns a 20-high Button the caller
-- positions and wires OnClick on; btn:SetExpanderState(collapsed) repaints the
-- glyph. btn.arrow / btn.label are the FontStrings.
function Theme:ExpanderHeader(parent, text, collapsed, fontSize)
    fontSize = fontSize or 12
    local labelColor = fontSize >= 12 and "gold" or "text_secondary"
    local btn = CreateFrame("Button", nil, parent)
    btn:SetHeight(20)
    local arrow = btn:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(arrow, fontSize, "text_dim")
    arrow:SetPoint("LEFT", btn, "LEFT", 0, 0)
    arrow:SetWidth(12)
    arrow:SetJustifyH("CENTER")
    arrow:SetText(collapsed and ">" or "v")
    local lbl = btn:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(lbl, fontSize, labelColor)
    lbl:SetPoint("LEFT", arrow, "RIGHT", 4, 0)
    lbl:SetText(text or "")
    btn.arrow, btn.label = arrow, lbl
    function btn:SetExpanderState(isCollapsed) arrow:SetText(isCollapsed and ">" or "v") end
    btn:SetScript("OnEnter", function() lbl:SetTextColor(c("cyan_light")) end)
    btn:SetScript("OnLeave", function() lbl:SetTextColor(c(labelColor)) end)
    return btn
end

-- === COLLAPSIBLE SECTIONS ================================================
--
-- Settings pages lay controls out with ONE running `y` and place every control
-- at an absolute (x, y) from the page's top-left. Collapsing a section means
-- the sections after it move up, so the pages use a SECTION FLOW instead of
-- re-doing every y:
--
--   * each section's controls are built, unchanged, on a BODY frame that covers
--     the page from its top-left, so a control's (x, y) is still the one the
--     builder computed;
--   * the flow slides the whole body up or down by one number (its anchor
--     offset), hides it when collapsed, and re-stacks the sections below;
--   * the header is a Button (arrow + the usual Theme:SectionHeader text) that
--     the flow positions -- builders no longer SetPoint it themselves.
--
-- Code order and display order are independent (Flow:Order), and a headless
-- block can be ATTACHED to another section: it shows and hides with it. That is
-- how a group built late in a long builder function can sit under an earlier
-- header without moving source text around.
--
-- COLLAPSED STATE is remembered per header in AA.Config under
-- "ui.collapsed.<key>" (true = collapsed). Unset is COLLAPSED (owner, 2026-11-07:
-- "have them all collapsed to begin with"); a saved choice, open or shut, wins.
-- A config that cannot be read also reads collapsed. Controls stay reachable:
-- the header opens on click and a settings-search jump opens it
-- (Theme:RevealWidget).
Theme.COLLAPSE_PREFIX = "ui.collapsed."
Theme.FLOW_HEAD_H = 24    -- height a collapsed section takes (its header row)
Theme.FLOW_GAP = 10       -- space between stacked sections

Theme.Collapse = {}
function Theme.Collapse.Get(key)
    if not key then return false end
    if not AA.Config or not AA.Config.Get then return true end
    local ok, v = pcall(AA.Config.Get, AA.Config, Theme.COLLAPSE_PREFIX .. key, true)
    if not ok or v == nil then return true end
    return v ~= false
end
function Theme.Collapse.Set(key, on)
    if not key or not AA.Config or not AA.Config.Set then return end
    pcall(AA.Config.Set, AA.Config, Theme.COLLAPSE_PREFIX .. key, on and true or false)
end

-- Pure arithmetic, no frames. `list` is the sections in DISPLAY order, each
-- { top, bottom, collapsed, attached } with top/bottom the y the builder had
-- when it began / finished the section (negative, down the page). `base` is the
-- y of the first section. Returns shifts[i] (add to the build y to get the
-- display y), hidden[i], and the page height.
--
-- A collapsed section takes `headH`; an expanded one its built height. An
-- attached block follows the last section that is not attached: hidden while
-- that one is collapsed, taking no room.
function Theme.FlowArrange(list, base, gap, headH)
    gap = gap or Theme.FLOW_GAP
    headH = headH or Theme.FLOW_HEAD_H
    local pos, fold = base, false
    local shifts, hidden = {}, {}
    for i = 1, #list do
        local s = list[i]
        local built = s.top - s.bottom
        if s.attached then
            hidden[i] = fold
            if fold then
                shifts[i] = 0
            else
                shifts[i] = pos - s.top
                pos = pos - built - gap
            end
        else
            fold = s.collapsed and true or false
            hidden[i] = false
            shifts[i] = pos - s.top
            pos = pos - (fold and headH or built) - gap
        end
    end
    return shifts, hidden, -pos + 2
end

-- Theme:CollapsibleHeader(parent, text[, colorKey[, cfgKey]])
-- A Theme:ExpanderHeader (the Stats tab's look; colorKey is kept for callers
-- but the look is the shared one) that toggles on click. Returns a
-- Button the caller (normally a Flow) positions. :IsCollapsed() / :SetCollapsed(b)
-- / :Toggle() / :OnToggle(fn(collapsed)). With cfgKey the state is read from and
-- written to AA.Config (see above); without, it lives on the button (open).
function Theme:CollapsibleHeader(parent, text, colorKey, cfgKey)
    local state = false
    if cfgKey then state = Theme.Collapse.Get(cfgKey) end
    local btn = Theme:ExpanderHeader(parent, text, state)
    btn.cfgKey = cfgKey
    btn._state = state

    local function paint() btn:SetExpanderState(btn._state) end
    function btn:IsCollapsed() return self._state and true or false end
    function btn:SetCollapsed(on)
        on = on and true or false
        self._state = on
        if self.cfgKey then Theme.Collapse.Set(self.cfgKey, on) end
        paint()
        if self._onToggle then self._onToggle(on) end
    end
    function btn:Toggle() self:SetCollapsed(not self._state) end
    function btn:OnToggle(fn) self._onToggle = fn end
    btn:SetScript("OnClick", function() btn:Toggle() end)
    return btn
end

local Flow = {}
Flow.__index = Flow

-- Theme:SectionFlow(root[, pageKey]) -- a flow over the page frame `root`.
-- Builders find it again from `root` (or any of its bodies) with Theme:FlowOf.
function Theme:SectionFlow(root, pageKey)
    local fl = setmetatable({ root = root, pageKey = pageKey or "", secs = {}, byKey = {}, order = nil }, Flow)
    root._aaFlow = fl
    return fl
end

function Theme:FlowOf(frame)
    local f = frame
    for _ = 1, 4 do
        if not f then return nil end
        if f._aaFlow then return f._aaFlow end
        f = f._aaFlowRoot
    end
    return nil
end

-- Begin a section at build-time y `y`. Returns header, body: build the
-- section's controls on `body` (same coordinates as before), then call End(y).
-- opts.attach = key of another section: a headless block that follows it.
function Flow:Begin(key, title, colorKey, y, opts)
    local root = self.root
    local attach = opts and opts.attach
    local s = { key = key, top = y, bottom = y, attached = attach and true or false,
                parentKey = attach, seq = #self.secs + 1 }
    local body = CreateFrame("Frame", nil, root)
    body:SetPoint("TOPLEFT", root, "TOPLEFT", 0, 0)
    body:SetPoint("TOPRIGHT", root, "TOPRIGHT", 0, 0)
    body:SetHeight(1)
    body._aaFlowRoot = root
    body._aaSection = s
    s.body = body
    if not attach then
        local cfgKey = (self.pageKey ~= "" and (self.pageKey .. ".") or "") .. key
        local hdr = Theme:CollapsibleHeader(root, title, colorKey, cfgKey)
        hdr:OnToggle(function(on)
            s.collapsed = on
            self:Relayout()
        end)
        s.hdr = hdr
        s.collapsed = hdr:IsCollapsed()
        s.divider = Theme:CreateDivider(root)
    end
    self.secs[#self.secs + 1] = s
    self.byKey[key] = s
    self.cur = s
    return s.hdr, body
end

-- Finish the section opened by Begin at build-time y `y`. Returns the page root
-- so a builder can write `content = fl:End(y)`.
function Flow:End(y)
    if self.cur then self.cur.bottom = y; self.cur = nil end
    return self.root
end

-- Display order of the headed sections (keys); unnamed ones follow in build
-- order. Attached blocks always follow their section.
function Flow:Order(keys) self.order = keys end

function Flow:_ordered()
    local heads, out, seen = {}, {}, {}
    for _, s in ipairs(self.secs) do if not s.attached then heads[#heads + 1] = s end end
    local function add(s)
        if seen[s] then return end
        seen[s] = true
        out[#out + 1] = s
        for _, a in ipairs(self.secs) do
            if a.attached and a.parentKey == s.key and not seen[a] then
                seen[a] = true
                out[#out + 1] = a
            end
        end
    end
    for _, k in ipairs(self.order or {}) do
        local s = self.byKey[k]
        if s and not s.attached then add(s) end
    end
    for _, s in ipairs(heads) do add(s) end
    -- an attached block whose section was never built (e.g. flavour-gated) is
    -- shown on its own rather than lost
    for _, a in ipairs(self.secs) do
        if not seen[a] then
            seen[a] = true
            if not self.byKey[a.parentKey] then a.attached = false end
            out[#out + 1] = a
        end
    end
    return out
end

-- Place every header and body, return the page height.
function Flow:Layout()
    local list = self:_ordered()
    -- The page starts where its highest built section started.
    local base
    for _, s in ipairs(self.secs) do if not base or s.top > base then base = s.top end end
    base = base or -6
    local shifts, hidden, height = Theme.FlowArrange(list, base)
    local root = self.root
    for i, s in ipairs(list) do
        local sh = shifts[i]
        s.shift, s.hidden = sh, hidden[i]
        s.body:ClearAllPoints()
        s.body:SetPoint("TOPLEFT", root, "TOPLEFT", 0, sh)
        s.body:SetPoint("TOPRIGHT", root, "TOPRIGHT", 0, sh)
        s.body:SetHeight(math.max(1, s.top - s.bottom))
        local showBody = not hidden[i] and not (s.hdr and s.collapsed)
        if showBody then s.body:Show() else s.body:Hide() end
        if s.hdr then
            s.hdr:ClearAllPoints()
            s.hdr:SetPoint("TOPLEFT", root, "TOPLEFT", 6, s.top + sh)
            s.hdr:SetPoint("TOPRIGHT", root, "TOPRIGHT", -6, s.top + sh)
            s.divider:ClearAllPoints()
            s.divider:SetPoint("TOPLEFT", root, "TOPLEFT", 6, s.top + sh + 5)
            s.divider:SetPoint("TOPRIGHT", root, "TOPRIGHT", -6, s.top + sh + 5)
            -- no rule above the first header on the page
            if i == 1 then s.divider:Hide() else s.divider:Show() end
            s.hdr:Show()
        end
    end
    self.height = height
    return height
end

-- After a toggle: re-place everything and tell the scroll frame.
function Flow:Relayout()
    local h = self:Layout()
    local root = self.root
    if root._aaSetHeight then root._aaSetHeight(h)
    elseif root.SetHeight then root:SetHeight(math.max(h, 1)) end
    return h
end

-- Open whatever collapsed section holds `widget` (search jumps use this).
-- Returns true when something was opened.
function Theme:RevealWidget(widget)
    local f, opened = widget, false
    for _ = 1, 12 do
        if not f then break end
        local s = f._aaSection
        if s then
            local owner = s
            if s.attached then owner = (f._aaFlowRoot and f._aaFlowRoot._aaFlow
                and f._aaFlowRoot._aaFlow.byKey[s.parentKey]) or s end
            if owner.hdr and owner.collapsed then
                owner.hdr:SetCollapsed(false)
                opened = true
            end
            return opened
        end
        f = f.GetParent and f:GetParent() or nil
    end
    return opened
end
