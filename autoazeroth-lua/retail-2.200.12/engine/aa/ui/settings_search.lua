-- aa/ui/settings_search.lua
-- The search box at the top of the Settings panel (owner, 2026-10-15: "Fuzzy
-- filter search for settings - enables users to quickly search settings").
--
-- THREE PARTS, in this order:
--
--   1. THE MATCHER (pure, no frames): Normalize / ScoreToken / Score / Rank.
--      Case-insensitive. Every word of the query has to land somewhere -- on the
--      control's label, its section, its sub-tab name, or its tooltip -- or the
--      control is not a result. Per word, best first: whole word, word prefix,
--      substring, then (label and section only) an in-order subsequence that
--      rewards hitting word starts, so "ars" finds "Auto Repair Sell". The
--      tooltip only takes word/prefix/substring hits: a 300-character tooltip
--      contains almost every short subsequence, and letting it in would rank
--      noise above real hits.
--
--   2. THE REGISTRY, filled by ONE HOOK. settings.lua calls BeginCapture before
--      it runs the page builders and EndCapture after. In between, the handful
--      of Theme constructors the builders use (CreateCheckbox, CreateSlider,
--      CreateRangeSlider, CreateDropdown, CreateInput, CreateButton,
--      SectionHeader) are wrapped so each control records itself with the
--      sub-tab and section it was built under. The originals are put back at
--      EndCapture, so nothing outside the Settings build ever sees a wrapper.
--      theme.lua and widgets.lua are loader files and are NOT edited. Tooltips
--      arrive through settings.lua's attachTip, which calls NoteTip.
--
--      Dropdowns and inputs have no label argument: their label is the
--      FontString the builder made just before them (every one in settings.lua
--      is built that way -- "Orientation", "When hard stuck", ...). It is read
--      back from the parent's regions at EndCapture, when every SetText has run.
--
--   3. THE UI: the box itself (BuildBox), a results overlay over the page body
--      (BuildResults), and Jump -- open the sub-tab, scroll the control into
--      view, flash a gold band round it. Esc or emptying the box hides the
--      overlay and leaves the page exactly as it was.
local Host, AA = ...
AA = AA or {}

local M = AA.SettingsSearch or {}
AA.SettingsSearch = M

-- =========================================================================
-- 1. MATCHER
-- =========================================================================

-- Lower-case, every run of non-alphanumerics becomes one space, trimmed.
function M.Normalize(s)
    if type(s) ~= "string" then return "" end
    s = s:lower():gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    s = s:gsub("[^%w]+", " ")
    return (s:gsub("^ +", ""):gsub(" +$", ""))
end

local function splitWords(s)
    local out = {}
    for w in s:gmatch("%S+") do out[#out + 1] = w end
    return out
end
M.SplitWords = splitWords

-- In-order subsequence of `tok` inside normalized `text`. Scored so a hit on
-- a word start or a run of consecutive letters beats letters strewn across the
-- string. Capped below a substring hit (55) so it never outranks one.
local function subseqScore(tok, text)
    local ti, n = 1, #text
    local score, prev, starts = 0, nil, 0
    for k = 1, #tok do
        local ch = tok:sub(k, k)
        local found
        while ti <= n do
            if text:sub(ti, ti) == ch then found = ti; break end
            ti = ti + 1
        end
        if not found then return nil end
        local atStart = (found == 1) or (text:sub(found - 1, found - 1) == " ")
        if atStart then score = score + 6; starts = starts + 1 end
        if prev and found == prev + 1 then score = score + 3 end
        if prev then score = score - math.min(4, (found - prev - 1) * 0.25) end
        prev = found
        ti = found + 1
    end
    if starts == 0 then score = score - 4 end
    score = 10 + score
    if score > 45 then score = 45 end
    if score < 1 then score = 1 end
    return score
end

-- One query word against one normalized text. nil = no hit.
--   100 whole word, 80 word prefix (+5 on the first word), 55 substring,
--   1..45 subsequence (only when allowSubseq). A one-letter word only ever
--   matches a word start: "a" is inside nearly every label.
function M.ScoreToken(tok, text, allowSubseq)
    if tok == "" or text == "" then return nil end
    local best
    local first = true
    for w in text:gmatch("%S+") do
        local s
        if w == tok then
            s = 100
        elseif w:sub(1, #tok) == tok then
            s = 80
        end
        if s then
            if first then s = s + 5 end
            if not best or s > best then best = s end
        end
        first = false
    end
    if best then return best end
    if #tok >= 2 and text:find(tok, 1, true) then return 55 end
    if allowSubseq and #tok >= 2 then
        return subseqScore(tok, text)
    end
    return nil
end

local W_LABEL, W_SECTION, W_TAB, W_TIP = 1.0, 0.6, 0.5, 0.35

-- An entry's searchable fields, normalized once and cached on it.
local function fields(e)
    if not e._n then
        e._n = {
            label   = M.Normalize(e.label),
            section = M.Normalize(e.section),
            tab     = M.Normalize(e.tab),
            tip     = M.Normalize(e.tip),
        }
    end
    return e._n
end

-- Score one entry against a query. nil = not a result.
function M.Score(query, e)
    local q = M.Normalize(query)
    if q == "" or type(e) ~= "table" then return nil end
    local f = fields(e)
    if f.label == "" then return nil end
    local total = 0
    for _, tok in ipairs(splitWords(q)) do
        local best
        local s = M.ScoreToken(tok, f.label, true)
        if s then best = s * W_LABEL end
        s = M.ScoreToken(tok, f.section, true)
        if s and (not best or s * W_SECTION > best) then best = s * W_SECTION end
        s = M.ScoreToken(tok, f.tab, false)
        if s and (not best or s * W_TAB > best) then best = s * W_TAB end
        s = M.ScoreToken(tok, f.tip, false)
        if s and (not best or s * W_TIP > best) then best = s * W_TIP end
        if not best then return nil end
        total = total + best
    end
    -- The whole query as one phrase in the label is the strongest signal.
    if f.label:sub(1, #q) == q then
        total = total + 40
    elseif f.label:find(q, 1, true) then
        total = total + 20
    end
    -- Shorter label wins a tie: "Auto Repair" before "Auto Repair threshold".
    total = total - #f.label * 0.05
    -- A section heading is a signpost, not a setting: just below a control
    -- with the same score.
    if e.kind == "section" then total = total - 2 end
    return total
end

-- Ranked results: { {entry=, score=}, ... }, best first. Ties keep sub-tab
-- order, then build order. `keep(entry)` (optional) filters before scoring.
function M.Rank(query, entries, limit, keep)
    local out = {}
    for i = 1, #(entries or {}) do
        local e = entries[i]
        if not keep or keep(e) then
            local s = M.Score(query, e)
            if s then out[#out + 1] = { entry = e, score = s } end
        end
    end
    table.sort(out, function(a, b)
        if a.score ~= b.score then return a.score > b.score end
        local ta, tb = a.entry.tabIndex or 0, b.entry.tabIndex or 0
        if ta ~= tb then return ta < tb end
        return (a.entry.order or 0) < (b.entry.order or 0)
    end)
    if limit and #out > limit then
        for i = #out, limit + 1, -1 do out[i] = nil end
    end
    return out
end

-- "Combat > Avoidance > Route around aggro rings"
function M.Path(e)
    local parts = { e.tab or "?" }
    if e.section and e.section ~= "" and e.kind ~= "section" then
        parts[#parts + 1] = e.section
    end
    parts[#parts + 1] = e.label or "?"
    return table.concat(parts, " > ")
end

-- =========================================================================
-- 2. REGISTRY + CAPTURE HOOK
-- =========================================================================

function M:Reset()
    self._entries = {}
    self._byWidget = setmetatable({}, { __mode = "k" })
    self._cap = nil
end

function M:Entries()
    return self._entries or {}
end

function M:ByWidget(w)
    return self._byWidget and self._byWidget[w] or nil
end

-- Called by settings.lua at the top of each sub-tab's build.
function M:BeginPage(index, name)
    if not self._entries then self:Reset() end
    self._cap = { tab = name, tabIndex = index, section = nil }
end

-- Record one control. No-op outside a capture (a row built later by a list
-- refresh is not a setting and is not indexed).
function M:Add(kind, label, widget, extra)
    local cap = self._cap
    if not cap or widget == nil then return nil end
    local e = {
        kind = kind, label = label, widget = widget,
        tab = cap.tab, tabIndex = cap.tabIndex, section = cap.section,
        order = #self._entries + 1,
    }
    if extra then for k, v in pairs(extra) do e[k] = v end end
    self._entries[#self._entries + 1] = e
    self._byWidget[widget] = e
    return e
end

function M:NoteSection(text, widget)
    local cap = self._cap
    if not cap then return end
    if type(text) ~= "string" or text == "" then return end
    cap.section = text
    self:Add("section", text, widget)
end

-- From settings.lua's attachTip. Ignored for a widget that was not captured.
function M:NoteTip(widget, text)
    local e = self._byWidget and self._byWidget[widget]
    if not e or type(text) ~= "string" or text == "" then return end
    if e.tip and e.tip ~= "" then e.tip = e.tip .. " " .. text else e.tip = text end
    e._n = nil
end

local WRAPPED = {
    -- name              kind        first arg after parent is the label?
    { "CreateCheckbox",    "check",    true  },
    { "CreateSlider",      "slider",   true  },
    { "CreateRangeSlider", "slider",   true  },
    { "CreateButton",      "button",   true  },
    { "CreateDropdown",    "dropdown", false },
    { "CreateInput",       "input",    false },
}

local function regionCount(parent)
    if not parent or not parent.GetRegions then return 0 end
    local ok, n = pcall(function() return select("#", parent:GetRegions()) end)
    return ok and n or 0
end

function M:_afterCreate(kind, label, parent, w, ...)
    pcall(function()
        if label ~= nil then
            if type(label) == "string" and label ~= "" then self:Add(kind, label, w) end
        else
            -- Label resolved at EndCapture from the FontString built before it.
            self:Add(kind, nil, w, { _lblParent = parent, _lblN = regionCount(parent) })
        end
    end)
    return w, ...
end

-- The last FontString with text among the first `n` regions of `parent`,
-- looking back at most 4 regions (the label sits right before the control).
local function precedingLabel(parent, n)
    if not parent or not parent.GetRegions or n <= 0 then return nil end
    local regions = { parent:GetRegions() }
    local stop = math.max(1, n - 3)
    for k = math.min(n, #regions), stop, -1 do
        local r = regions[k]
        if r and r.GetObjectType and r:GetObjectType() == "FontString" and r.GetText then
            local t = r:GetText()
            if type(t) == "string" and t ~= "" then return t end
        end
    end
    return nil
end
M._precedingLabel = precedingLabel

function M:BeginCapture(theme)
    self:EndCapture()
    self:Reset()
    if type(theme) ~= "table" then return end
    self._theme = theme
    self._saved = {}
    for _, row in ipairs(WRAPPED) do
        local name, kind, hasLabel = row[1], row[2], row[3]
        local orig = theme[name]
        if type(orig) == "function" then
            self._saved[name] = orig
            theme[name] = function(t, parent, a, ...)
                return M:_afterCreate(kind, hasLabel and (a or "") or nil, parent,
                    orig(t, parent, a, ...))
            end
        end
    end
    local origHdr = theme.SectionHeader
    if type(origHdr) == "function" then
        self._saved.SectionHeader = origHdr
        theme.SectionHeader = function(t, parent, text, ...)
            local h = origHdr(t, parent, text, ...)
            pcall(function() M:NoteSection(text, h) end)
            return h
        end
    end
end

-- Run one page builder under the capture. A builder that throws must not
-- leave Theme's constructors wrapped for every panel built after Settings:
-- end the capture (restoring Theme), log, then rethrow so Create still fails
-- the way it always did.
function M:Guarded(fn, ...)
    local res = { pcall(fn, ...) }
    if res[1] then return unpack(res, 2, table.maxn(res)) end
    pcall(self.EndCapture, self)
    local L = AA.Log
    if L and L.Error then pcall(L.Error, L, "Settings", "page builder failed: %s", tostring(res[2])) end
    error(res[2], 0)
end

function M:EndCapture()
    local theme, saved = self._theme, self._saved
    if theme and saved then
        for name, fn in pairs(saved) do theme[name] = fn end
    end
    self._theme, self._saved, self._cap = nil, nil, nil
    -- Resolve the deferred labels now that every SetText has run, then drop
    -- the entries that found none.
    local entries = self._entries
    if not entries then return end
    local kept = {}
    for i = 1, #entries do
        local e = entries[i]
        if e._lblParent then
            local ok, t = pcall(precedingLabel, e._lblParent, e._lblN or 0)
            e.label = ok and t or nil
            e._lblParent, e._lblN = nil, nil
        end
        if type(e.label) == "string" and e.label ~= "" then
            e.order = #kept + 1
            kept[#kept + 1] = e
        elseif self._byWidget then
            self._byWidget[e.widget] = nil
        end
    end
    self._entries = kept
end

-- =========================================================================
-- 3. UI
-- =========================================================================

M.BOX_H = 28
local ROW_H = 20
local MAX_RESULTS = 60

local function color(name, fallback)
    local Theme = AA.Theme
    if Theme and Theme.c then
        local ok, r, g, b, a = pcall(Theme.c, name)
        if ok and r then return r, g, b, a end
    end
    return unpack(fallback or { 1, 1, 1, 1 })
end

local function setFont(fs, size, col)
    local Theme = AA.Theme
    if Theme and Theme.SetFont then
        Theme:SetFont(fs, size, col)
    elseif fs.SetFontObject then
        fs:SetFontObject("GameFontNormalSmall")
    end
end

-- A control that its page currently hides (a gated sub-option, a stale list
-- row) is not offered: jumping to it would land on empty space.
local function isLive(e)
    local w = e.widget
    if not w then return false end
    if w.IsShown then
        local ok, shown = pcall(w.IsShown, w)
        if ok and shown == false then return false end
    end
    return true
end
M._isLive = isLive

function M:Query(text)
    return M.Rank(text, self:Entries(), MAX_RESULTS, isLive)
end

-- The search row. Returns the height it takes at the top of `root`.
function M:BuildBox(settings, root)
    local Theme = AA.Theme
    if not Theme or not Theme.CreateInput then return 0 end
    self._settings = settings

    local row = CreateFrame("Frame", nil, root)
    row:SetPoint("TOPLEFT", root, "TOPLEFT", 0, 0)
    row:SetPoint("TOPRIGHT", root, "TOPRIGHT", 0, 0)
    row:SetHeight(M.BOX_H)

    local box = Theme:CreateInput(row, 260, 22)
    box:SetPoint("TOPLEFT", row, "TOPLEFT", 6, -2)
    box:SetMaxLetters(60)
    self._box = box

    local hint = box:CreateFontString(nil, "OVERLAY")
    setFont(hint, 11, "text_dim")
    hint:SetPoint("LEFT", box, "LEFT", 9, 0)
    hint:SetText("Search settings...")
    self._hint = hint

    local clear = CreateFrame("Button", nil, row)
    clear:SetSize(18, 18)
    clear:SetPoint("LEFT", box, "RIGHT", 4, 0)
    local x = clear:CreateFontString(nil, "OVERLAY")
    setFont(x, 12, "text_secondary")
    x:SetPoint("CENTER", clear, "CENTER", 0, 0)
    x:SetText("x")
    clear:SetScript("OnClick", function() M:Clear() end)
    clear:SetScript("OnEnter", function() x:SetTextColor(color("gold")) end)
    clear:SetScript("OnLeave", function() x:SetTextColor(color("text_secondary")) end)
    clear:Hide()
    self._clear = clear

    local count = row:CreateFontString(nil, "OVERLAY")
    setFont(count, 10, "text_dim")
    count:SetPoint("LEFT", clear, "RIGHT", 6, 0)
    count:SetText("")
    self._count = count

    box:SetScript("OnTextChanged", function(b) M:_onText(b:GetText() or "") end)
    box:SetScript("OnEscapePressed", function() M:Clear() end)
    box:SetScript("OnEnterPressed", function(b)
        local r = M._results and M._results[1]
        if r then M:Jump(r.entry) else b:ClearFocus() end
    end)
    box:HookScript("OnEditFocusGained", function(b)
        hint:Hide()
        if (b:GetText() or "") ~= "" then M:_onText(b:GetText()) end
    end)
    box:HookScript("OnEditFocusLost", function(b)
        if (b:GetText() or "") == "" then hint:Show() end
    end)
    return M.BOX_H
end

-- The results list, laid over the page body so the page under it keeps its
-- scroll position and state. Called once, after every page is built.
function M:BuildResults(settings, body)
    self._settings = settings
    if not body then return end
    local ov = CreateFrame("Frame", nil, body)
    ov:SetAllPoints(body)
    ov:SetFrameLevel((body:GetFrameLevel() or 0) + 100)
    ov:EnableMouse(true)
    ov:EnableMouseWheel(true)
    local bg = ov:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0.04, 0.055, 0.09, 0.97)
    ov:Hide()
    self._overlay = ov
    self._rows = {}
    self._offset = 0

    local empty = ov:CreateFontString(nil, "OVERLAY")
    setFont(empty, 11, "text_secondary")
    empty:SetPoint("TOPLEFT", ov, "TOPLEFT", 10, -10)
    empty:SetText("No settings match.")
    empty:Hide()
    self._empty = empty

    ov:SetScript("OnMouseWheel", function(_, d)
        local n = #(M._results or {})
        local vis = M:_visibleRows()
        local maxOff = math.max(0, n - vis)
        M._offset = math.max(0, math.min(maxOff, (M._offset or 0) - d * 3))
        M:_render()
    end)

    -- Clicking a sub-tab while results are up means "take me there": the
    -- overlay steps aside, the text stays for the next look.
    for _, t in ipairs(settings._subTabs or {}) do
        if t.btn and t.btn.HookScript then
            t.btn:HookScript("OnClick", function() M:HideResults() end)
        end
    end
end

function M:_visibleRows()
    local ov = self._overlay
    local h = ov and ov.GetHeight and ov:GetHeight() or 0
    local n = math.floor((h - 8) / ROW_H)
    if n < 1 then n = 14 end
    return n
end

function M:_row(i)
    local r = self._rows[i]
    if r then return r end
    local ov = self._overlay
    r = CreateFrame("Button", nil, ov)
    r:SetHeight(ROW_H)
    r:SetPoint("TOPLEFT", ov, "TOPLEFT", 4, -4 - (i - 1) * ROW_H)
    r:SetPoint("TOPRIGHT", ov, "TOPRIGHT", -4, -4 - (i - 1) * ROW_H)
    local hl = r:CreateTexture(nil, "BACKGROUND")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 0.82, 0, 0.12)
    hl:Hide()
    local path = r:CreateFontString(nil, "OVERLAY")
    setFont(path, 11, "text_primary")
    path:SetPoint("LEFT", r, "LEFT", 6, 0)
    path:SetPoint("RIGHT", r, "RIGHT", -6, 0)
    path:SetJustifyH("LEFT")
    if path.SetWordWrap then path:SetWordWrap(false) end
    r._path = path
    r:SetScript("OnEnter", function() hl:Show() end)
    r:SetScript("OnLeave", function() hl:Hide() end)
    r:SetScript("OnClick", function(self_)
        if self_._entry then M:Jump(self_._entry) end
    end)
    self._rows[i] = r
    return r
end

local function clip(s, n)
    if #s > n then return s:sub(1, n - 3) .. "..." end
    return s
end

function M:_render()
    if not self._overlay then return end
    local res = self._results or {}
    local vis = self:_visibleRows()
    local off = self._offset or 0
    for i = 1, vis do
        local r = self:_row(i)
        local hit = res[off + i]
        if hit then
            local e = hit.entry
            local pre = e.tab or "?"
            if e.section and e.section ~= "" and e.kind ~= "section" then
                pre = pre .. " > " .. clip(e.section, 40)
            end
            r._entry = e
            r._path:SetText("|cff888888" .. pre .. " >|r " .. clip(e.label or "?", 70))
            r:Show()
        else
            r._entry = nil
            r:Hide()
        end
    end
    for i = vis + 1, #self._rows do self._rows[i]:Hide() end
    if self._empty then
        if #res == 0 then self._empty:Show() else self._empty:Hide() end
    end
end

function M:_onText(text)
    local has = M.Normalize(text) ~= ""
    if self._clear then if text ~= "" then self._clear:Show() else self._clear:Hide() end end
    if self._hint then
        if text ~= "" then self._hint:Hide()
        elseif not (self._box and self._box.HasFocus and self._box:HasFocus()) then self._hint:Show() end
    end
    if not has then
        self._results = {}
        if self._count then self._count:SetText("") end
        self:HideResults()
        return
    end
    self._results = self:Query(text)
    self._offset = 0
    if self._count then
        local n = #self._results
        self._count:SetText(n == 1 and "1 match" or (n .. " matches"))
    end
    if self._overlay then self._overlay:Show() end
    self:_render()
end

function M:HideResults()
    if self._overlay then self._overlay:Hide() end
end

-- Esc / the x button: empty the box, drop the overlay, leave the page alone.
function M:Clear()
    if self._box then
        self._box:SetText("")
        self._box:ClearFocus()
    end
    self:_onText("")
    if self._hint then self._hint:Show() end
end

-- The gold band that marks the control after a jump. One frame, reused.
function M:_flash(w)
    local parent = w.GetParent and w:GetParent()
    if not parent then return end
    local hl = self._flashFrame
    if not hl then
        hl = CreateFrame("Frame", nil, parent)
        local fill = hl:CreateTexture(nil, "BACKGROUND")
        fill:SetAllPoints()
        fill:SetColorTexture(1, 0.82, 0, 0.14)
        local edges = {
            { "TOPLEFT", "TOPRIGHT", nil, 1 },
            { "BOTTOMLEFT", "BOTTOMRIGHT", nil, 1 },
            { "TOPLEFT", "BOTTOMLEFT", 1, nil },
            { "TOPRIGHT", "BOTTOMRIGHT", 1, nil },
        }
        for _, ed in ipairs(edges) do
            local t = hl:CreateTexture(nil, "BORDER")
            t:SetPoint(ed[1], hl, ed[1], 0, 0)
            t:SetPoint(ed[2], hl, ed[2], 0, 0)
            if ed[3] then t:SetWidth(ed[3]) else t:SetHeight(ed[4]) end
            t:SetColorTexture(1, 0.82, 0, 0.9)
        end
        hl:SetScript("OnUpdate", function(self_, el)
            self_._left = (self_._left or 0) - (el or 0)
            if self_._left <= 0 then self_:Hide(); return end
            self_:SetAlpha(math.min(1, self_._left / 0.8))
        end)
        self._flashFrame = hl
    end
    hl:SetParent(parent)
    hl:ClearAllPoints()
    hl:SetPoint("TOPLEFT", w, "TOPLEFT", -4, 3)
    hl:SetPoint("RIGHT", parent, "RIGHT", -4, 0)
    local h = (w.GetHeight and w:GetHeight()) or 16
    hl:SetHeight(math.max(22, h + 6))
    if hl.SetFrameLevel and parent.GetFrameLevel then
        hl:SetFrameLevel((parent:GetFrameLevel() or 0) + 20)
    end
    hl._left = 2.4
    hl:SetAlpha(1)
    hl:Show()
end

-- Scroll the page so `w` sits near the top of the viewport.
function M:_scrollTo(page, w)
    if not page or not page.GetScrollChild or not w.GetTop then return end
    local content = page:GetScrollChild()
    if not content or not content.GetTop then return end
    local ct, wt = content:GetTop(), w:GetTop()
    if not ct or not wt then return end
    local off = (ct - wt) - 24
    local maxS = math.max(0, (content:GetHeight() or 0) - (page:GetHeight() or 0))
    if off > maxS then off = maxS end
    if off < 0 then off = 0 end
    page:SetVerticalScroll(off)
    -- Theme's scroll frame keeps its thumb in a closure; its wheel handler
    -- with a zero delta re-clamps and repaints the thumb without moving.
    local wheel = page.GetScript and page:GetScript("OnMouseWheel")
    if wheel then pcall(wheel, page, 0) end
end

function M:Jump(e)
    local S = self._settings
    if not e or not S then return end
    self:HideResults()
    if self._box then self._box:ClearFocus() end
    if S.SelectSubTab then S:SelectSubTab(e.tabIndex) end
    local page = S._subPages and S._subPages[e.tabIndex]
    local w = e.widget
    -- A hit inside a collapsed section opens that section first, or the jump
    -- would land on a hidden control (Theme:RevealWidget).
    pcall(function()
        local T = AA and AA.Theme
        if T and T.RevealWidget then T:RevealWidget(w) end
    end)
    local function finish()
        pcall(function()
            M:_scrollTo(page, w)
            M:_flash(w)
        end)
    end
    -- A page that has just been shown has not been laid out yet: GetTop
    -- answers nil (or stale) until the next frame.
    if C_Timer and C_Timer.After then C_Timer.After(0, finish) else finish() end
end

return M
