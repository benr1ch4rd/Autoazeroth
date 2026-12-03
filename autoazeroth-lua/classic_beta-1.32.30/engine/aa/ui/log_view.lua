-- aa/ui/log_view.lua
-- In-game log viewer: a scrollable, colour-coded view of AA.Log's structured
-- record ring, with level filters and a copy affordance. V1 had one; the owner
-- wants it back.
--
-- SELF-CONTAINED AND HOST-AGNOSTIC. It does not register a tab, does not own a
-- window and does not know where it lives. You hand it a frame:
--
--     local root = AA.LogView:Attach(someFrame)          -- fills someFrame
--     AA.LogView:Refresh()                               -- re-render on demand
--
-- === WHAT IT READS =========================================================
--
-- AA.Log.records, NOT AA.Log.history. history is the last 200 lines with the
-- chat colour code already baked into the string; you cannot filter a level out
-- of that. records is { t, level, system, msg } and is capped at 500. See the
-- STRUCTURED RECORD RING note in aa/core/logging.lua.
--
-- Records include lines the CHAT verbosity gate suppressed -- with log.level at
-- INFO, DEBUG lines still land in the ring and this viewer can show them. That
-- is the point of the viewer; the DEBUG button here is not the same switch as
-- Settings > log level, and turning DEBUG on here does not spam chat.
--
-- === WHY A ROW-INDEX LIST, NOT Theme:CreateScrollFrame =====================
--
-- theme.lua says it itself (the AttachListScrollbar header): CreateScrollFrame
-- is for pixel-scrolled content you lay out once. A log is 500 rows that change
-- several times a second. Re-laying-out 500 FontStrings per burst is exactly the
-- kind of per-tick cost this project has been bitten by, so this uses the same
-- virtualised pattern as objects.lua / objects_popout.lua: create only the rows
-- that fit, re-fill them from an offset, and let Theme:AttachListScrollbar do
-- the track/thumb/wheel maths.
local Host, AA = ...

local Theme = AA.Theme
local c = Theme.c

local LogView = {
    -- Which levels are rendered.
    --
    -- DEBUG IS OFF BY DEFAULT (changed 2.148.1). It used to be on, on the
    -- reasoning that "the first thing someone opening a log viewer wants is
    -- everything, then they narrow it". In practice a plain boot is ~60 lines
    -- of which ~35 are DEBUG, and the owner had to read past all of it to find
    -- the eight lines that say what happened -- 2026-08-08: "FAR TOO MANY DEBUG
    -- LINES?"
    --
    -- Nothing is lost by this. Log.recordAll keeps every DEBUG line in the ring
    -- whether or not it is displayed, which is the whole point of the ring, so
    -- turning DEBUG back on reveals history that was captured while it was off.
    -- That is exactly the property that made "hiding a level by default" safe
    -- here and unsafe for the chat/file gate.
    _show = { DEBUG = false, INFO = true, WARN = true, ERROR = true },
    _rows = {},          -- pooled row frames, index 1 = top of the viewport
    _view = {},          -- the filtered record list currently being shown
    _offset = 0,         -- 0-based index of the first visible record
    _visible = 0,        -- how many rows fit right now
    _stick = true,       -- follow the tail? see the note in _buildList
}

local LEVEL_ORDER = { "DEBUG", "INFO", "WARN", "ERROR" }
local ROW_H_DEFAULT = 13
local PAD_DEFAULT = 6
local TICK_SECONDS = 0.15
local MAX_COPY_DEFAULT = 500

-- THE OLD TEXT HERE WAS FACTUALLY WRONG. It read "No addon can write to the
-- clipboard", above a comment asserting WoW has NO clipboard API "full stop".
-- MEASURED FALSE on build 120100 (2026-09-05): _G.CopyToClipboard is a real
-- function and issecurevariable("CopyToClipboard") returns true -- a secure
-- Blizzard global, reachable through the unlocker. aa/systems/copy_box.lua:199
-- (Copy.ToClipboard) tries it three ways, in the vendored engine's own order:
-- AA.Engine.protected.CopyToClipboard -> _G.Unlock("CopyToClipboard", text) ->
-- the bare global; that file's header carries the round trip that was measured
-- working (docs/VERSIONS.md:1565).
--
-- So this pane is now a FALLBACK, shown by LogView:Copy only when the clipboard
-- write failed. The hint must therefore explain why the user is looking at a
-- box instead of simply having the text, and must not claim copying is
-- impossible, because it usually just worked.
local COPY_HINT = "The clipboard copy did not go through, so here is the text "
    .. "instead -- already selected, press Ctrl+C now, then Esc or Close."

-- How long a copy confirmation owns the toolbar status line. Long enough to
-- read, short enough that the line is back to reporting the view before anyone
-- wonders whether it is stuck.
local STATUS_HOLD_SECONDS = 4

-- Colours come from the logger, not from a second copy of the hex codes here.
-- If COLORS in logging.lua changes, this follows.
local function levelColor(level)
    local L = AA.Log
    local cols = L and L.COLORS
    return (cols and cols[level]) or "|cffcccccc"
end

-- CONCATENATION, NOT string.format. rec.msg is arbitrary text that routinely
-- contains a literal % ("100% complete", "hp 43%"), and feeding that to format
-- as the format string throws -- rule 1 of aa/core/logging.lua's header. There
-- is no format string here at all, so there is nothing to get wrong.
local function rowText(rec)
    local col = levelColor(rec.level)
    return "|cff555555" .. (rec.t or "--:--:--") .. "|r "
        .. col .. (rec.level or "?") .. "|r "
        .. "|cff8899aa[" .. (rec.system or "?") .. "]|r "
        .. col .. (rec.msg or "") .. "|r"
end

-- The copy pane and the hover tooltip both want the line WITHOUT colour codes:
-- pasting "|cff33ff99" into a bug report helps nobody.
local function plainText(rec)
    return (rec.t or "--:--:--") .. "  " .. (rec.level or "?")
        .. "  [" .. (rec.system or "?") .. "] " .. (rec.msg or "")
end

function LogView:_maxOffset()
    local n = #self._view - (self._visible or 0)
    if n < 0 then return 0 end
    return n
end

-- === TOOLBAR ===============================================================
-- Returns the y offset (negative) at which the list may start.
function LogView:_buildToolbar(root)
    local BW, BH = 54, 20

    self._filterBtns = {}
    for i = 1, #LEVEL_ORDER do
        local lv = LEVEL_ORDER[i]
        -- Theme:CreateButton takes its label as an argument and builds the
        -- FontString itself. TRAP: do NOT "update" one of these with
        -- btn:SetText() later -- a Button with no SetFontString registered
        -- swallows SetText silently and you get a control that looks wired and
        -- is not. Use btn:SetLabel(), which the theme provides.
        local b = Theme:CreateButton(root, lv, BW, BH)
        b:SetPoint("TOPLEFT", root, "TOPLEFT", (i - 1) * (BW + 4), 0)
        if type(b.SetSelected) ~= "function" then
            AA.Log:Error("Log Viewer", "Theme button has no SetSelected, so "
                .. "the filter buttons cannot show their state.")
            return -(BH + 19)
        end
        b:SetSelected(self._show[lv])
        b:SetScript("OnClick", function(btn)
            LogView._show[lv] = not LogView._show[lv]
            btn:SetSelected(LogView._show[lv])
            -- Changing the filter changes what "the bottom" means, so jump
            -- back to the tail rather than leaving the view parked at an
            -- offset that now points somewhere unrelated.
            LogView._stick = true
            LogView:Refresh()
        end)
        self._filterBtns[lv] = b
    end

    local clear = Theme:CreateButton(root, "Clear", BW, BH)
    clear:SetPoint("TOPRIGHT", root, "TOPRIGHT", 0, 0)
    clear:SetScript("OnClick", function() LogView:Clear() end)

    -- Copy and Clear stay GHOST buttons (no SetColor). Gold is what a SELECTED
    -- filter looks like in this toolbar, so a gold action button next to four
    -- gold-when-active toggles reads as "Copy is switched on".
    local copy = Theme:CreateButton(root, "Copy", BW, BH)
    copy:SetPoint("TOPRIGHT", clear, "TOPLEFT", -4, 0)
    copy:SetScript("OnClick", function() LogView:Copy() end)

    local status = root:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(status, 9, "text_dim")
    status:SetPoint("TOPLEFT", root, "TOPLEFT", 2, -(BH + 3))
    status:SetPoint("TOPRIGHT", root, "TOPRIGHT", -2, -(BH + 3))
    status:SetJustifyH("LEFT")
    self._status = status

    local div = Theme:CreateDivider(root)
    div:SetPoint("TOPLEFT", root, "TOPLEFT", 0, -(BH + 16))
    div:SetPoint("TOPRIGHT", root, "TOPRIGHT", 0, -(BH + 16))

    return -(BH + 19)
end

-- === LIST ==================================================================
function LogView:_buildList(root, yTop)
    local clip = CreateFrame("Frame", nil, root)
    clip:SetPoint("TOPLEFT", root, "TOPLEFT", 0, yTop)
    clip:SetPoint("BOTTOMRIGHT", root, "BOTTOMRIGHT", -Theme.SCROLLBAR_INSET, 0)
    clip:EnableMouse(true)
    self._clip = clip

    self._scrollbar = Theme:AttachListScrollbar(root, clip, {
        getTotal   = function() return #LogView._view end,
        getVisible = function() return LogView._visible end,
        getOffset  = function() return LogView._offset end,
        onScroll   = function(v)
            LogView._offset = v
            -- AUTO-SCROLL WITHOUT YANKING THE VIEW.
            -- "Follow the tail" is not a mode with its own button -- it is a
            -- consequence of where the user parked the list. Sitting at the
            -- bottom means follow; scrolled up by even one row means hold
            -- still, because the user is reading. Refresh() re-derives the
            -- offset from this flag, so a burst of new lines cannot rip the
            -- view out from under them.
            LogView._stick = (v >= LogView:_maxOffset())
            LogView:_fillRows()
        end,
    })

    -- The panel this lives in is usually sized AFTER Attach (the host anchors
    -- it, or the tab is shown later), so the row count is computed here rather
    -- than once at build time -- zero height at Attach would otherwise mean
    -- zero rows forever.
    clip:SetScript("OnSizeChanged", function()
        LogView:Refresh()
    end)
end

function LogView:_makeRow(clip, i)
    local rowH = self._rowH or ROW_H_DEFAULT
    local y = -((i - 1) * rowH)

    local f = CreateFrame("Frame", nil, clip)
    f:SetPoint("TOPLEFT", clip, "TOPLEFT", 2, y)
    f:SetPoint("TOPRIGHT", clip, "TOPRIGHT", -2, y)
    f:SetHeight(rowH)
    f:EnableMouse(true)

    local hl = f:CreateTexture(nil, "BACKGROUND")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 1, 1, 0.04)
    hl:Hide()

    local fs = f:CreateFontString(nil, "OVERLAY")
    fs:SetPoint("LEFT", f, "LEFT", 0, 0)
    fs:SetPoint("RIGHT", f, "RIGHT", 0, 0)
    fs:SetJustifyH("LEFT")
    -- WORD WRAP OFF, DELIBERATELY. One record must occupy exactly one row or
    -- the offset-to-row maths above is a lie and the scrollbar drifts. Long
    -- lines therefore truncate -- which is what the hover tooltip and the Copy
    -- pane are for.
    fs:SetWordWrap(false)
    -- No colour passed: the text carries its own |cff codes from the logger,
    -- and an escape sequence beats SetTextColor anyway.
    Theme:SetFont(fs, 10)

    f:SetScript("OnEnter", function(row)
        hl:Show()
        if not row._full or row._full == "" then return end
        -- AA-themed and right-docked, like the rest of the GUI. WIDER than the
        -- 260px default: this shows a full log line, which is the one tooltip
        -- in the window that is genuinely long, and wrapping it into a narrow
        -- column would make it taller than the window it is docked to.
        local W_ = AA.Widgets
        if W_ and W_.ShowTooltip then
            W_.ShowTooltip(row, row._full, { width = 460 })
        elseif GameTooltip then
            GameTooltip:SetOwner(row, "ANCHOR_BOTTOMLEFT")
            GameTooltip:SetText(row._full, 1, 1, 1, 1, true)
            GameTooltip:Show()
        end
    end)
    f:SetScript("OnLeave", function()
        hl:Hide()
        local W_ = AA.Widgets
        if W_ and W_.HideTooltip then W_.HideTooltip() end
        if GameTooltip then GameTooltip:Hide() end
    end)

    return { frame = f, fs = fs }
end

function LogView:_ensureRows()
    local clip = self._clip
    if not clip then return end
    local h = clip:GetHeight() or 0
    local rowH = self._rowH or ROW_H_DEFAULT
    local want = math.floor(h / rowH)
    if want < 1 then want = 1 end
    self._visible = want

    local rows = self._rows
    for i = #rows + 1, want do
        rows[i] = self:_makeRow(clip, i)
    end
    -- Rows past the viewport are hidden, never destroyed: the frame pool grows
    -- to the largest size the panel has ever been and then stops.
    for i = want + 1, #rows do
        rows[i].frame:Hide()
    end
end

function LogView:_fillRows()
    local rows, view = self._rows, self._view
    local vis = self._visible or 0
    local off = self._offset or 0
    for i = 1, #rows do
        local row = rows[i]
        local rec = (i <= vis) and view[off + i] or nil
        if rec then
            row.fs:SetText(rowText(rec))
            row.frame._full = plainText(rec)
            row.frame:Show()
        else
            row.fs:SetText("")
            row.frame._full = nil
            row.frame:Hide()
        end
    end
    if self._scrollbar then self._scrollbar:Update() end
end

-- A one-off message on the toolbar status line. This is the viewer's ONLY
-- on-screen affordance for "something just happened", and it is deliberately
-- not a chat print: INFO and above reach the customer's chat frame (the policy
-- block at the top of aa/core/logging.lua), and a confirmation that the log
-- viewer copied its own contents has no business in it.
--
-- HELD, NOT JUST SET. _updateStatus rewrites this FontString on every Refresh,
-- and Refresh runs off a 0.15s ticker whenever a line lands, so a plain
-- SetText here would usually be gone before the eye caught it.
--
-- The hold is released by a timer rather than by comparing a stored timestamp
-- on every render: one scheduled call instead of a clock read per frame of
-- logging, and no clock to get wrong.
function LogView:_flashStatus(msg)
    if not self._status then return end
    self._status:SetText(msg)

    -- No scheduler (an offline harness, or C_Timer stripped): show it anyway
    -- and let the next Refresh take the line back. Degraded, not broken -- and
    -- crucially NOT held forever, which would look like a frozen status line.
    if type(C_Timer) ~= "table" or not C_Timer.After then
        self._statusHeld = false
        return
    end

    self._statusHeld = true
    -- Generation counter: a second Copy during the hold must not have its
    -- message wiped early by the FIRST click's timer landing.
    self._statusFlash = (self._statusFlash or 0) + 1
    local gen = self._statusFlash
    C_Timer.After(STATUS_HOLD_SECONDS, function()
        if LogView._statusFlash ~= gen then return end
        LogView._statusHeld = false
        pcall(function() LogView:Refresh() end)
    end)
end

function LogView:_updateStatus(total, shown)
    -- A host that drew its own toolbar (Settings > Logging) formats the line
    -- itself; it still gets the copy-confirmation hold below for free.
    local onStatus = self._onStatus
    if onStatus then
        if self._statusHeld then return end
        pcall(onStatus, total, shown, self._stick)
        return
    end
    if not self._status then return end
    -- A copy confirmation owns the line for a few seconds (see _flashStatus).
    if self._statusHeld then return end
    local s = tostring(shown) .. " shown / " .. tostring(total) .. " kept"
    if not self._stick then
        s = s .. "   |cffffcc00scrolled up -- not following new lines|r"
    end
    self._status:SetText(s)
end

-- === COPY PANE =============================================================
-- Overlays the list area. Hidden until the Copy button is pressed.
function LogView:_buildCopyPane(root)
    local pane = Theme:CreatePanel(root, nil)
    pane:SetPoint("TOPLEFT", self._clip, "TOPLEFT", 0, 0)
    pane:SetPoint("BOTTOMRIGHT", root, "BOTTOMRIGHT", 0, 0)
    pane:SetFrameLevel(root:GetFrameLevel() + 10)
    -- Eats clicks so a stray click does not land on a log row underneath.
    pane:EnableMouse(true)
    pane:Hide()
    self._copyPane = pane

    local close = Theme:CreateButton(pane, "Close", 54, 20)
    close:SetPoint("TOPRIGHT", pane, "TOPRIGHT", -6, -6)
    close:SetScript("OnClick", function() LogView:HideCopy() end)

    local hint = pane:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(hint, 10, "yellow")
    hint:SetPoint("TOPLEFT", pane, "TOPLEFT", 8, -6)
    hint:SetPoint("TOPRIGHT", pane, "TOPRIGHT", -66, -6)
    -- Fixed height rather than letting the wrap decide, so the box below always
    -- starts at a known y and can never creep up under the Close button.
    hint:SetHeight(26)
    hint:SetJustifyH("LEFT")
    hint:SetJustifyV("TOP")
    hint:SetWordWrap(true)
    hint:SetText(COPY_HINT)

    local scroll = CreateFrame("ScrollFrame", nil, pane)
    scroll:SetPoint("TOPLEFT", pane, "TOPLEFT", 8, -38)
    scroll:SetPoint("BOTTOMRIGHT", pane, "BOTTOMRIGHT", -8, 8)
    scroll:EnableMouseWheel(true)
    self._copyScroll = scroll

    -- NOT Theme:CreateInput. That primitive is the single-line, 100-letter,
    -- backdropped form field, and two of those three are wrong here. It also
    -- carries its own backdrop, which -- as a ScrollFrame's scroll child --
    -- would scroll away with the text and drag a border across the pane. The
    -- surrounding panel IS a Theme:CreatePanel, so the look is still the
    -- theme's; only this one control is built directly.
    local box = CreateFrame("EditBox", nil, scroll)
    if type(box.SetMultiLine) ~= "function" then
        -- Reported, not pcall'd away. A single-line box here would still show
        -- text and still respond to Ctrl+C, so the failure would look like
        -- "copy only grabs one line" -- exactly the kind of half-wired control
        -- that costs an afternoon.
        AA.Log:Error("Log Viewer", "EditBox:SetMultiLine is missing, so the copy pane "
            .. "will be single-line.")
    else
        box:SetMultiLine(true)
    end
    box:SetAutoFocus(false)
    box:SetMaxLetters(0)          -- 0 = unlimited; the default would truncate
    box:SetFont(Theme.FONT, 10, "")
    box:SetTextColor(c("text_primary"))
    box:SetTextInsets(4, 4, 4, 4)
    box:SetWidth(1)
    box:SetScript("OnEscapePressed", function() LogView:HideCopy() end)
    -- A multi-line EditBox used as a scroll child grows its own height to fit
    -- its text, but the ScrollFrame does not learn the new extent until it is
    -- told -- without this the box holds 500 lines and only the first screenful
    -- can ever be reached.
    box:SetScript("OnTextChanged", function() scroll:UpdateScrollChildRect() end)
    scroll:SetScrollChild(box)
    self._copyBox = box

    scroll:SetScript("OnSizeChanged", function(_, w) box:SetWidth(w or 1) end)
    scroll:SetScript("OnMouseWheel", function(sf, d)
        local maxS = (box:GetHeight() or 0) - (sf:GetHeight() or 0)
        if maxS < 0 then maxS = 0 end
        local nv = (sf:GetVerticalScroll() or 0) - d * 30
        if nv < 0 then nv = 0 elseif nv > maxS then nv = maxS end
        sf:SetVerticalScroll(nv)
    end)
end

-- The text BOTH copy paths use -> text, lineCount.
--
-- ONE BUILDER, TWO CONSUMERS. The clipboard write and the fallback box have to
-- put exactly the same thing in front of the user, or text pasted from one
-- would not match a screenshot of the other. plainText() strips the |cff codes
-- for the same reason -- see its note.
function LogView:_copyText()
    local view = self._view
    local maxLines = self._maxCopyLines or MAX_COPY_DEFAULT
    local first = #view - maxLines + 1
    if first < 1 then first = 1 end

    local out = {}
    for i = first, #view do out[#out + 1] = plainText(view[i]) end
    return table.concat(out, "\n"), #out
end

-- What the Copy button does now.
--
-- CLIPBOARD FIRST, BOX ONLY IF THAT FAILS. The pane below used to be the whole
-- feature, because this file believed no addon could write the clipboard. That
-- was measured false on 2026-09-05 -- see the COPY_HINT note above.
-- AA.CopyBox.ToClipboard (aa/systems/copy_box.lua:199) returns true only if a
-- call was made without erroring, which is the best signal available since the
-- native returns a number rather than a success flag; false is what puts the
-- old box back, unchanged.
--
-- AA.CopyBox is looked up at CLICK time, not captured at build time: this
-- viewer is built by the settings panel and must not hard-depend on a systems
-- module having loaded first (it does today -- load_engine.lua:176 before :701
-- -- but that ordering is not this file's to rely on).
function LogView:Copy()
    local text, n = self:_copyText()

    -- Nothing matched the filter. Neither writing "(no log lines...)" onto the
    -- clipboard nor throwing a pane at the user is useful; say so on the status
    -- line and stop.
    if n == 0 then
        self:_flashStatus("|cffffcc00nothing to copy -- no lines match the "
            .. "current filter|r")
        return
    end

    local CB = AA.CopyBox
    local ok = false
    if CB and type(CB.ToClipboard) == "function" then
        ok = CB.ToClipboard(text) and true or false
    end

    if ok then
        self:_flashStatus("|cff33ff99copied " .. tostring(n)
            .. " lines to the clipboard|r")
        return
    end
    self:ShowCopy()
end

function LogView:ShowCopy()
    local pane, box = self._copyPane, self._copyBox
    if not (pane and box) then return end

    local text, n = self:_copyText()
    if n == 0 then text = "(no log lines match the current filter)" end

    -- THE ORDER HERE IS THE WHOLE TRICK, and every step of it has a failure
    -- mode that looks like "the Copy button does nothing":
    --   1. Show the pane FIRST. SetFocus on a hidden frame is a no-op, so
    --      Ctrl+C would go to the game instead of the box.
    --   2. SetText BEFORE HighlightText. Highlighting an empty box selects
    --      nothing and Ctrl+C copies nothing.
    --   3. SetFocus LAST, because HighlightText on an unfocused box is fine
    --      but focus is what makes the keypress land here.
    pane:Show()
    box:SetText(text)
    if self._copyScroll then self._copyScroll:SetVerticalScroll(0) end
    box:HighlightText()
    box:SetFocus()
end

function LogView:HideCopy()
    local pane, box = self._copyPane, self._copyBox
    if not pane then return end
    if box then
        box:ClearFocus()
        -- Drop the text: 500 lines is tens of kilobytes held for nothing while
        -- the pane is closed.
        box:SetText("")
    end
    pane:Hide()
end

-- === PUBLIC API ============================================================

function LogView:Clear()
    local L = AA.Log
    if not (L and type(L.ClearRecords) == "function") then
        -- Loud. A Clear button that silently does nothing is precisely the
        -- defect class this project keeps paying for.
        if L then
            L:Error("Log Viewer", "AA.Log:ClearRecords is missing, so Clear did nothing.")
        end
        return
    end
    L:ClearRecords()
    self._offset = 0
    self._stick = true
    self:Refresh()
end

-- Host hooks, used when Attach was given showToolbar = false and the host
-- draws its own filters (Settings > Logging, aa/ui/panels/settings_logging.lua).
--   SetMatcher(fn)       fn(record) -> bool replaces the level check; nil restores it
--   SetLevelShown(lv,on) the level toggles a matcher may read via LogView._show
--   FollowTail()         jump to the newest line and follow again
function LogView:SetMatcher(fn)
    self._match = (type(fn) == "function") and fn or nil
    self._stick = true
    self:Refresh()
end

function LogView:SetLevelShown(lv, on)
    self._show[lv] = on and true or false
    self._stick = true
    self:Refresh()
end

function LogView:FollowTail()
    self._stick = true
    self:Refresh()
end

-- AA.LogView:Refresh()
-- Re-render from AA.Log.records. Cheap enough to call from a ticker: it walks
-- the ring once to filter, then writes at most _visible FontStrings.
function LogView:Refresh()
    if not self._root then return end
    self:_ensureRows()

    local recs = (AA.Log and AA.Log.records) or {}
    local show = self._show
    local match = self._match
    local view = {}
    -- Bounded: the ring is capped at AA.Log.RECORD_MAX (500), so this walk is
    -- too, however hard the bot is logging.
    for i = 1, #recs do
        local r = recs[i]
        if match then
            -- The host's predicate owns the whole decision, levels included
            -- (Settings > Logging passes LogView._show into it).
            if match(r) then view[#view + 1] = r end
        -- ~= false, not == true: a level this viewer has never heard of shows
        -- rather than vanishing without trace.
        elseif show[r.level] ~= false then view[#view + 1] = r end
    end
    self._view = view

    -- KNOWN, ACCEPTED: the offset is an index into a ring. Once 500 records are
    -- held, every new line evicts the oldest, so a view parked half-way up
    -- drifts down by one row per new line. Compensating would mean tracking a
    -- record identity across evictions for a case that only bites while both
    -- scrolled up AND at the cap AND logging hard. Not worth the machinery --
    -- but do not report it as a scrollbar bug, it is this.
    local maxOff = self:_maxOffset()
    if self._stick or self._offset > maxOff then
        self._offset = maxOff
    end

    self:_fillRows()
    self:_updateStatus(#recs, #view)
    self._dirty = false
end

-- Subscribe once per session and re-render on a throttle.
function LogView:_startTicker()
    if self._hooked then return end
    self._hooked = true

    local L = AA.Log
    if not (L and type(L.OnRecord) == "function") then
        if L then
            L:Error("Log Viewer", "AA.Log:OnRecord is missing, so the viewer will not "
                .. "update live. Press a filter button to re-read.")
        end
        return
    end

    -- The hook only raises a flag. A stuck-recovery burst can emit 40 lines in
    -- a few frames and that must cost ONE re-render, not 40 -- and the hook
    -- runs inside Log:_log, on the caller's thread, so it must stay trivial.
    L:OnRecord(function() LogView._dirty = true end)

    if type(C_Timer) ~= "table" or not C_Timer.NewTicker then return end
    -- Created once for the life of the session. WoW tickers cannot be
    -- cancelled from a re-Attach cleanly, and this one costs a flag test per
    -- tick while nothing is happening, so it simply keeps running.
    C_Timer.NewTicker(TICK_SECONDS, function()
        if not LogView._dirty then return end
        local root = LogView._root
        if not root or not root:IsVisible() then return end   -- stays dirty
        local ok, err = pcall(function() LogView:Refresh() end)
        if not ok and not LogView._warnedRefresh then
            LogView._warnedRefresh = true
            AA.Log:Error("Log Viewer", "Refresh failed: %s", tostring(err))
        end
    end)
end

-- AA.LogView:Attach(parent, opts) -> rootFrame (or nil on failure)
--
-- Builds the viewer INTO `parent`, filling it (TOPLEFT/BOTTOMRIGHT anchors with
-- `padding` inset), so a host can hand over a bare frame and do nothing else.
--
-- opts (all optional):
--   levels      = { DEBUG = false, INFO = true, ... }  initial filter state;
--                 only the keys present are applied, the rest stay on.
--   rowHeight   = 13    pixels per log row.
--   padding     = 6     inset from every edge of `parent`.
--   showToolbar = true  false builds the list alone -- no filter buttons, no
--                 Copy, no Clear, no status line. Only do that if the host
--                 provides its own controls; Refresh() still works.
--   maxCopyLines = 500  most lines the Copy pane will put in the EditBox.
--   statusLine  = FontString  where copy confirmations flash when the host
--                 drew its own toolbar (showToolbar = false).
--   onStatus    = function(total, shown, following)  formats that line on
--                 every refresh instead of the built-in "N shown / M kept".
--
-- ONE VIEWER PER SESSION. The filter/offset/stick state is module-level, so a
-- second Attach hides the previous root and rebuilds. Frames cannot be
-- destroyed in WoW, so the old one leaks -- acceptable for a re-Attach that
-- happens at most once or twice, not something to call in a loop.
function LogView:Attach(parent, opts)
    opts = opts or {}

    if type(parent) ~= "table" or type(parent.CreateFontString) ~= "function" then
        if AA.Log then
            AA.Log:Error("Log Viewer", "Attach needs a frame parent, got %s.", type(parent))
        end
        return nil
    end

    -- Fail loudly if the theme predates this file. Every control below depends
    -- on these; a missing one otherwise surfaces as a control that draws and
    -- does nothing.
    local needed = { "CreateButton", "CreatePanel", "CreateDivider",
                     "SetFont", "AttachListScrollbar" }
    for i = 1, #needed do
        if type(Theme[needed[i]]) ~= "function" then
            AA.Log:Error("Log Viewer", "Theme:%s is missing, so the viewer was not built.", needed[i])
            return nil
        end
    end

    if self._root then
        self._root:Hide()
        self._root:ClearAllPoints()
        self._root = nil
        self._rows = {}
        self._visible = 0
    end

    local pad = tonumber(opts.padding) or PAD_DEFAULT
    self._rowH = tonumber(opts.rowHeight) or ROW_H_DEFAULT
    self._maxCopyLines = tonumber(opts.maxCopyLines) or MAX_COPY_DEFAULT
    if type(opts.levels) == "table" then
        for i = 1, #LEVEL_ORDER do
            local lv = LEVEL_ORDER[i]
            if opts.levels[lv] ~= nil then
                self._show[lv] = opts.levels[lv] and true or false
            end
        end
    end

    local root = CreateFrame("Frame", nil, parent)
    root:SetPoint("TOPLEFT", parent, "TOPLEFT", pad, -pad)
    root:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -pad, pad)
    self._root = root

    local yTop = 0
    self._onStatus = nil
    if opts.showToolbar ~= false then
        yTop = self:_buildToolbar(root)
    else
        self._status = opts.statusLine
        if type(opts.onStatus) == "function" then self._onStatus = opts.onStatus end
    end
    self:_buildList(root, yTop)
    self:_buildCopyPane(root)

    -- The throttled ticker skips work while hidden, so re-showing the tab would
    -- otherwise wait up to TICK_SECONDS for the backlog. Refresh immediately.
    root:SetScript("OnShow", function()
        pcall(function() LogView:Refresh() end)
    end)

    self:_startTicker()
    self:Refresh()
    return root
end

AA.LogView = LogView
return LogView
