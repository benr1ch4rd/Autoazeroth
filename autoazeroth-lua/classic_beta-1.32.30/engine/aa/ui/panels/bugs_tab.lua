-- aa/ui/panels/bugs_tab.lua -- AA.BugsTab: the Settings > Bugs page.
--
--   AA.BugsTab.Build(content, Theme) -> height   (Settings:_buildBugs hands off)
--   AA.BugsTab.Model                             pure logic, tested offline
--                                                (tools/test_bugs_tab.lua)
--
-- WHAT THE PAGE DOES. One button, "Capture bug report", calls
-- AA.BugCapture.Upload (aa/systems/bug_capture.lua). On success it shows the
-- one-time code the site returned, a Copy button and a live "Expires in MM:SS"
-- countdown. Below that, the tester's own reports from AA.BugCapture.Mine:
-- counts and up to 20 rows. The page never creates a report by itself: the
-- tester runs /bug in Discord with the code.
--
-- IT SHIPS DARK. Until the site's endpoints are deployed both calls answer
-- "unavailable" (or an unknown reason). The page then says "Bug reporting is
-- not available yet." in the muted style and disables the button -- no error
-- dialog, nothing thrown. A later good Mine (Refresh, or showing the page again
-- a minute on) brings the button back.
--
-- THE CLOCK. The site answers expiresAt as ISO-8601 UTC. It is turned into a
-- local deadline once, at capture, against time() (Unix epoch, UTC). A value
-- that cannot be parsed, or that is already past or more than 16 minutes out
-- (the PC clock is wrong), falls back to 15 minutes from the capture: the
-- countdown is a hint to the tester, the site is the judge.
--
-- THE TICKER is an OnUpdate on a child frame, throttled to 1 Hz. It is only
-- installed while a code is showing, removed when the code expires and when the
-- page is hidden (OnUpdate does not run on a hidden frame anyway; removing it
-- makes that explicit).
--
-- Nothing here is read at load time except AA itself: Theme is handed to Build,
-- and AA.BugCapture / AA.CopyBox are looked up when used, so load order against
-- the systems is not this file's to rely on.
local Host, AA = ...

local T = {}
local M = {}
T.Model = M

local floor = math.floor

M.FALLBACK_SEC = 900       -- the site's draft lifetime, used when expiresAt is unreadable
M.SKEW_MAX_SEC = 960       -- a fresh code further out than this means a wrong clock
M.MAX_ROWS = 20
M.MAX_TITLE = 70
M.NA_TEXT = "Bug reporting is not available yet."

-- === MESSAGES ==============================================================

local EXPIRED_TEXT = "Your session expired - reload the bot and try again."
local REASONS = {
    not_logged_in = "Log in first.",
    rate_limited = "Too many attempts, try again in a minute.",
    too_many_drafts = "You have made too many drafts this hour.",
    too_large = "The report was too large to send.",
    no_discord = "Link your Discord account on the website first.",
    expired = EXPIRED_TEXT,
    invalid_session = EXPIRED_TEXT,
    stale_session = EXPIRED_TEXT,
}

function M.reasonText(reason)
    if type(reason) == "string" and REASONS[reason] then return REASONS[reason] end
    return M.NA_TEXT
end

-- A reason the page does not know (or "unavailable" itself) means the feature
-- is not there yet: the button goes dark. A known reason is a real answer.
function M.isUnavailable(reason)
    return not (type(reason) == "string" and REASONS[reason] ~= nil)
end

function M.countdownText(secondsLeft)
    local s = tonumber(secondsLeft) or 0
    if s < 0 then s = 0 end
    s = floor(s)
    return string.format("%02d:%02d", floor(s / 60), s % 60)
end

-- === ISO-8601 (UTC) ========================================================

-- Days from 1970-01-01 to a civil date (Howard Hinnant's days_from_civil).
-- Pure arithmetic: os.time would read the date as LOCAL time.
local function daysFromCivil(y, m, d)
    if m <= 2 then y = y - 1 end
    local era = floor(y / 400)
    local yoe = y - era * 400
    local mp = (m + 9) % 12
    local doy = floor((153 * mp + 2) / 5) + d - 1
    local doe = yoe * 365 + floor(yoe / 4) - floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end

local ISO = "^(%d%d%d%d)%-(%d%d)%-(%d%d)[T ](%d%d):(%d%d):(%d%d)(.*)$"

local function zoneOffset(rest)
    rest = rest:gsub("^%.%d+", "")
    if rest == "" or rest == "Z" or rest == "z" then return 0 end
    local sign, hh, mm = rest:match("^([%+%-])(%d%d):?(%d%d)$")
    if not sign then return nil end
    local off = tonumber(hh) * 3600 + tonumber(mm) * 60
    return sign == "-" and -off or off
end

function M.parseIso(s)
    if type(s) ~= "string" then return nil end
    local y, mo, d, h, mi, se, rest = s:match(ISO)
    if not y then return nil end
    y, mo, d = tonumber(y), tonumber(mo), tonumber(d)
    h, mi, se = tonumber(h), tonumber(mi), tonumber(se)
    if mo < 1 or mo > 12 or d < 1 or d > 31 or h > 23 or mi > 59 or se > 60 then return nil end
    local off = zoneOffset(rest)
    if not off then return nil end
    return daysFromCivil(y, mo, d) * 86400 + h * 3600 + mi * 60 + se - off
end

-- Seconds from nowEpoch to expiresAtIso. Unparsable: FALLBACK_SEC from
-- capturedAt (default nowEpoch).
function M.secondsLeft(expiresAtIso, nowEpoch, capturedAt)
    local now = tonumber(nowEpoch) or 0
    local e = M.parseIso(expiresAtIso)
    if e then return e - now end
    return (tonumber(capturedAt) or now) + M.FALLBACK_SEC - now
end

-- === HISTORY ===============================================================

local STATUS = {
    open = { "Open", "yellow" },
    resolved = { "Resolved", "green" },
    duplicate = { "Duplicate", "text_secondary" },
}

function M.statusLabel(status)
    local s = type(status) == "string" and STATUS[status]
    if s then return s[1], s[2] end
    return "Unknown", "text_dim"
end

-- Clip to MAX_TITLE bytes with "...", never through a UTF-8 character; control
-- characters become spaces and "|" is escaped so a title cannot carry a WoW
-- colour or texture code onto the page.
local function clipTitle(t)
    if type(t) ~= "string" or t == "" then return "(untitled)" end
    t = t:gsub("%c", " ")
    if #t > M.MAX_TITLE then
        local cut = M.MAX_TITLE - 3
        while cut > 0 do
            local b = t:byte(cut + 1)
            if not b or b < 0x80 or b > 0xBF then break end
            cut = cut - 1
        end
        t = t:sub(1, cut) .. "..."
    end
    return (t:gsub("|", "||"))
end

local function count(counts, k)
    if type(counts) ~= "table" then return nil end
    local n = tonumber(counts[k])
    return n and floor(n) or nil
end

function M.summarise(mineData)
    local data = type(mineData) == "table" and mineData or {}
    local out = {
        open = count(data.counts, "open"),
        resolved = count(data.counts, "resolved"),
        total = count(data.counts, "total"),
        rows = {},
    }
    local reports = type(data.reports) == "table" and data.reports or {}
    for i = 1, #reports do
        if #out.rows >= M.MAX_ROWS then break end
        local r = reports[i]
        if type(r) == "table" then
            local text, color = M.statusLabel(r.status)
            local n = tonumber(r.issueNumber)
            out.rows[#out.rows + 1] = {
                title = clipTitle(r.title),
                statusText = text,
                color = color,
                issue = (n and n > 0) and ("#" .. floor(n)) or "",
            }
        end
    end
    return out
end

function M.countsText(sum)
    local function f(n) return n and tostring(n) or "?" end
    sum = type(sum) == "table" and sum or {}
    return "Open: " .. f(sum.open) .. "   Resolved: " .. f(sum.resolved)
        .. "   Total: " .. f(sum.total)
end

-- === STATE MACHINE =========================================================
--
--   idle --press--> capturing --ok--> showing --deadline--> expired
--                       |--fail (known reason)--> idle (message)
--                       |--fail (not available)--> unavailable
--   unavailable --good Mine--> idle
-- press is accepted from idle, showing and expired; ignored while capturing
-- and while unavailable. An upload answer outside capturing is ignored.

local State = {}
State.__index = State

function M.NewState()
    return setmetatable({ phase = "idle" }, State)
end

function State:buttonEnabled()
    return self.phase ~= "capturing" and self.phase ~= "unavailable"
end

function State:press(now)
    if not self:buttonEnabled() then return false end
    self.phase = "capturing"
    self.code, self.deadline, self.message = nil, nil, nil
    self.pressedAt = now
    return true
end

function State:uploadDone(ok, codeOrReason, expiresAt, now)
    if self.phase ~= "capturing" then return end
    now = tonumber(now) or 0
    if ok and type(codeOrReason) == "string" and codeOrReason ~= "" then
        local left = M.secondsLeft(expiresAt, now, now)
        if left <= 0 or left > M.SKEW_MAX_SEC then left = M.FALLBACK_SEC end
        self.phase, self.code, self.deadline = "showing", codeOrReason, now + left
        self.message = nil
        return
    end
    local reason = (not ok) and codeOrReason or "unavailable"
    self.message = M.reasonText(reason)
    self.phase = M.isUnavailable(reason) and "unavailable" or "idle"
end

-- A throw from the call itself: say not available, keep the button usable.
function State:uploadThrew()
    if self.phase ~= "capturing" then return end
    self.phase, self.message = "idle", M.NA_TEXT
end

function State:tick(now)
    if self.phase ~= "showing" then return 0 end
    local left = (self.deadline or 0) - (tonumber(now) or 0)
    if left <= 0 then
        self.phase = "expired"
        return 0
    end
    return left
end

function State:mineDone(ok, dataOrReason)
    if ok then
        self.summary = M.summarise(dataOrReason)
        self.mineMessage = nil
        if self.phase == "unavailable" then self.phase, self.message = "idle", nil end
        return
    end
    self.mineMessage = M.reasonText(dataOrReason)
    if M.isUnavailable(dataOrReason) and (self.phase == "idle" or self.phase == "expired") then
        self.phase, self.message = "unavailable", M.NA_TEXT
    end
end

-- === WIDGETS ===============================================================

T.now = function()
    local ok, v = pcall(function() return time() end)
    if ok and type(v) == "number" then return v end
    return os.time()
end

local HELP = "Press Capture to bundle this session's log, your settings and character details into a "
    .. "private draft. You get a code that is valid for 15 minutes. Then run /bug in "
    .. "the Discord bugs channel and paste the code. Nothing is sent to us until you do."

local ROW_H = 16
local RECHECK_SEC = 60

local function text(parent, Theme, size, color, x, y)
    local fs = parent:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(fs, size, color)
    fs:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    fs:SetJustifyH("LEFT")
    return fs
end

local function paint(fs, Theme, color, s)
    Theme:SetFont(fs, fs._aaSize or 10, color)
    fs:SetText(s or "")
end

local function paintStatus(V)
    local S, Th, fs = V.S, V.Theme, V.status
    if S.phase == "unavailable" then
        paint(fs, Th, "text_secondary", S.message or M.NA_TEXT)
    elseif S.message then
        paint(fs, Th, "yellow", S.message)
    elseif S.phase == "capturing" then
        paint(fs, Th, "text_secondary", "Capturing...")
    else
        paint(fs, Th, "text_secondary", "")
    end
end

local function paintCode(V)
    local S, Th = V.S, V.Theme
    local showing = S.phase == "showing"
    if showing or S.phase == "expired" then
        V.code:SetText(S.code or "")
        V.code:Show()
        V.countdown:Show()
    else
        V.code:Hide(); V.countdown:Hide(); V.copyNote:Hide()
    end
    if showing then
        V.copy:Show()
        local left = (S.deadline or 0) - T.now()
        paint(V.countdown, Th, "text_primary", "Expires in " .. M.countdownText(left))
    else
        V.copy:Hide()
        if S.phase == "expired" then
            paint(V.countdown, Th, "red", "Code expired - capture again")
            V.copyNote:Hide()
        end
    end
end

local function paintRows(V)
    local S, Th = V.S, V.Theme
    local sum = S.summary
    V.counts:SetText(sum and M.countsText(sum) or "")
    if S.mineMessage then
        paint(V.mineMsg, Th, "text_secondary", S.mineMessage); V.mineMsg:Show()
    elseif sum and #sum.rows == 0 then
        paint(V.mineMsg, Th, "text_secondary", "No reports yet."); V.mineMsg:Show()
    else
        V.mineMsg:Hide()
    end
    local rows = sum and sum.rows or {}
    for i = 1, M.MAX_ROWS do
        local w, r = V.rows[i], rows[i]
        if r then
            w.title:SetText(r.title); w.title:Show()
            paint(w.status, Th, r.color, r.statusText); w.status:Show()
            w.issue:SetText(r.issue); w.issue:Show()
        else
            w.title:Hide(); w.status:Hide(); w.issue:Hide()
        end
    end
end

local function render(V)
    local S = V.S
    V.capture:SetLabel(S.phase == "capturing" and "Capturing..." or "Capture bug report")
    if S:buttonEnabled() then V.capture:Enable() else V.capture:Disable() end
    paintStatus(V)
    paintCode(V)
    paintRows(V)
end

local function safeRender(V)
    pcall(render, V)
end

local function refreshMine(V)
    local S = V.S
    S.lastMine = T.now()
    local BC = AA.BugCapture
    if not (BC and type(BC.Mine) == "function") then
        S:mineDone(false, "unavailable")
        return safeRender(V)
    end
    local ok = pcall(BC.Mine, function(okM, data)
        S:mineDone(okM, data)
        safeRender(V)
    end)
    if not ok then S:mineDone(false, "unavailable"); safeRender(V) end
end

local function onTick(self, elapsed)
    local V = self._aaView
    self._aaAcc = (self._aaAcc or 0) + (tonumber(elapsed) or 0)
    if self._aaAcc < 1 then return end
    self._aaAcc = 0
    V.S:tick(T.now())
    safeRender(V)
    if V.S.phase ~= "showing" then self:SetScript("OnUpdate", nil) end
end

local function startTicker(V)
    V.ticker._aaAcc = 0
    V.ticker:SetScript("OnUpdate", onTick)
end

local function onUploaded(V, ok, a, b)
    V.S:uploadDone(ok, a, b, T.now())
    if V.S.phase == "showing" then
        V.copyNote:Hide()
        startTicker(V)
        refreshMine(V)
    end
    safeRender(V)
end

local function onCapture(V)
    local S = V.S
    if not S:press(T.now()) then return end
    safeRender(V)
    local BC = AA.BugCapture
    if not (BC and type(BC.Upload) == "function") then
        S:uploadDone(false, "unavailable", nil, T.now())
        return safeRender(V)
    end
    local ok = pcall(BC.Upload, function(okU, a, b) onUploaded(V, okU, a, b) end)
    if not ok then S:uploadThrew(); safeRender(V) end
end

local function onCopy(V)
    local code = V.S.code
    if V.S.phase ~= "showing" or type(code) ~= "string" then return end
    local CB = AA.CopyBox
    local copied = false
    if CB and type(CB.ToClipboard) == "function" then
        local ok, r = pcall(CB.ToClipboard, code)
        copied = ok and r and true or false
    end
    local note
    if copied then
        note = "Copied"
    elseif CB and type(CB.Show) == "function" and pcall(CB.Show, CB, code, "Bug report code") then
        note = "Could not copy automatically - copy it from the box."
    else
        note = "Could not copy - type the code by hand."
    end
    paint(V.copyNote, V.Theme, copied and "green" or "yellow", note)
    V.copyNote:Show()
end

local function onShow(V)
    local S = V.S
    local now = T.now()
    if not S.lastMine or (S.phase == "unavailable" and now - S.lastMine >= RECHECK_SEC) then
        refreshMine(V)
    end
    if S.phase == "showing" then
        S:tick(now)
        if S.phase == "showing" then startTicker(V) end
    end
    safeRender(V)
end

local function onHide(V)
    V.ticker:SetScript("OnUpdate", nil)
end

-- Heading, help text, button, status line. Returns the next y.
local function buildTop(V, content, Theme, y)
    local hdr = Theme:SectionHeader(content, "Bug reports", "gold")
    hdr:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y)
    y = y - 24
    local help = text(content, Theme, 10, "text_secondary", 8, y)
    help:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y)
    help:SetWordWrap(true)
    help:SetSpacing(2)
    help:SetText(HELP)
    y = y - 48
    local btn = Theme:CreateButton(content, "Capture bug report", 180, 24)
    btn:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    btn:SetScript("OnClick", function(self)
        if self._disabled then return end
        onCapture(V)
    end)
    V.capture = btn
    y = y - 30
    V.status = text(content, Theme, 10, "text_secondary", 8, y)
    V.status._aaSize = 10
    V.status:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y)
    V.status:SetWordWrap(true)
    return y - 22
end

-- The code, Copy button and countdown. Returns the next y.
local function buildCode(V, content, Theme, y)
    V.code = text(content, Theme, 20, "gold", 8, y)
    V.code._aaSize = 20
    local copy = Theme:CreateButton(content, "Copy code", 90, 22)
    copy:SetPoint("TOPLEFT", content, "TOPLEFT", 170, y)
    copy:SetScript("OnClick", function() onCopy(V) end)
    V.copy = copy
    V.copyNote = text(content, Theme, 10, "green", 270, y - 4)
    V.copyNote._aaSize = 10
    y = y - 28
    V.countdown = text(content, Theme, 10, "text_primary", 8, y)
    V.countdown._aaSize = 10
    return y - 22
end

-- Counts, Refresh, the rows. Returns the next y.
local function buildHistory(V, content, Theme, y)
    local div = Theme:CreateDivider(content)
    div:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y)
    div:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y)
    y = y - 10
    local hdr = Theme:SectionHeader(content, "Your reports", "text_primary")
    hdr:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y)
    local refresh = Theme:CreateButton(content, "Refresh", 80, 20)
    refresh:SetPoint("TOPRIGHT", content, "TOPRIGHT", -8, y + 2)
    refresh:SetScript("OnClick", function() refreshMine(V); safeRender(V) end)
    V.refresh = refresh
    y = y - 24
    V.counts = text(content, Theme, 10, "text_primary", 8, y)
    y = y - 18
    V.mineMsg = text(content, Theme, 10, "text_secondary", 8, y)
    V.mineMsg._aaSize = 10
    y = y - 18
    V.rows = {}
    for i = 1, M.MAX_ROWS do
        local w = {}
        w.title = text(content, Theme, 10, "text_primary", 8, y)
        w.title:SetPoint("TOPRIGHT", content, "TOPRIGHT", -150, y)
        w.title:SetWordWrap(false)
        w.status = text(content, Theme, 10, "text_secondary", 0, y)
        w.status:ClearAllPoints()
        w.status:SetPoint("TOPLEFT", content, "TOPRIGHT", -140, y)
        w.status._aaSize = 10
        w.issue = content:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(w.issue, 10, "text_secondary")
        w.issue:SetPoint("TOPRIGHT", content, "TOPRIGHT", -8, y)
        w.issue:SetJustifyH("RIGHT")
        V.rows[i] = w
        y = y - ROW_H
    end
    return y
end

function T.Build(content, Theme)
    local V = { Theme = Theme, S = M.NewState() }
    local BC = AA.BugCapture
    if not (BC and type(BC.Upload) == "function") then
        V.S.phase, V.S.message = "unavailable", M.NA_TEXT
    end
    local holder = CreateFrame("Frame", nil, content)
    holder:SetAllPoints(content)
    holder:SetScript("OnShow", function() onShow(V) end)
    holder:SetScript("OnHide", function() onHide(V) end)
    V.holder = holder
    local ticker = CreateFrame("Frame", nil, holder)
    ticker._aaView = V
    V.ticker = ticker

    local y = buildTop(V, content, Theme, -6)
    y = buildCode(V, content, Theme, y)
    y = buildHistory(V, content, Theme, y)
    safeRender(V)
    T._view = V
    return -y + 12
end

AA.BugsTab = T
return T
