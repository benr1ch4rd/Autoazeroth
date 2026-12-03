-- aa/ui/panels/settings_logging.lua -- AA.LoggingPage: the Settings > Logging page.
--
--   AA.LoggingPage.Build(content, Theme, settings)  Settings:_buildLogging hands off
--   AA.LoggingPage.Model                            pure logic, tested offline
--                                                   (tools/test_logging_ui.lua)
--   AA.LoggingPage.ApplySaved()                     push saved levels into AA.Log
--
-- WHAT THE PAGE HAS, top to bottom:
--   * Two level pickers. "Show in chat" sets AA.Log.level (the chat gate),
--     "Write to log file" sets AA.Log.fileLevel. Beside them, one plain line
--     per level saying what it is for (the four levels of
--     docs/superpowers/plans/2026-11-03-logging-standard.md).
--   * The log file's path and a Copy path button.
--   * The viewer (aa/ui/log_view.lua, built with showToolbar = false): level
--     toggles, a system dropdown built from the systems in the ring, a search
--     box, a "Showing N of M" line, and Latest / Copy shown / Clear / Report a
--     bug buttons.
--
-- CHAT DEFAULTS TO INFO. The standard defines INFO as "what a customer reads",
-- a few lines a minute at most, so it is the right default; WARN would hide the
-- started / stopped / loaded confirmations customers expect to see.
--
-- DEBUG IN CHAT LASTS ONE SESSION. A persisted DEBUG chat level was a measured
-- trap (aa/core/bootstrap.lua, 2026-09-05: three of four profiles had booted
-- with DEBUG in chat for weeks after one click). Picking Debug here applies it
-- now and does NOT save it, and the option says "(until reload)".
--
-- CONFIG KEYS (per character, AA.Config):
--   logging.chat_level   "INFO" | "WARN" | "ERROR"   (never "DEBUG", see above)
--   logging.file_level   "DEBUG" | "INFO" | "WARN" | "ERROR"
--   logging.view.DEBUG / .INFO / .WARN / .ERROR      viewer level toggles
--   logging.view.system  "" = all systems, else one system name
-- The search box is deliberately not saved: a viewer that opens already
-- filtered by a word typed last week looks broken.
--
-- FRAME TIME. The viewer renders only the rows that fit (row-index scrolling,
-- no ScrollFrame -- this page is NO_SCROLL in settings.lua). A refresh walks
-- the ring once, and the ring is capped at AA.Log.RECORD_MAX (500). Search text
-- is lowercased once per record (weak-keyed cache), not once per refresh.
local Host, AA = ...

local P = {}
local M = {}
P.Model = M

M.LEVELS = { "DEBUG", "INFO", "WARN", "ERROR" }
M.CHAT_DEFAULT = "INFO"
M.FILE_DEFAULT = "DEBUG"
M.MAX_SYSTEMS = 24

-- One line per level, shown beside the pickers. Short enough not to truncate
-- at 9pt in the right-hand column.
M.LEVEL_HELP = {
    DEBUG = "Step-by-step detail for troubleshooting. Busy.",
    INFO  = "What the bot did: started, stopped, arrived.",
    WARN  = "Something went wrong and the bot carried on.",
    ERROR = "A feature failed and stopped.",
}

M.CHAT_OPTIONS = {
    { key = "DEBUG", text = "Debug (until reload)" },
    { key = "INFO",  text = "Info and above" },
    { key = "WARN",  text = "Warnings and errors" },
    { key = "ERROR", text = "Errors only" },
}
M.FILE_OPTIONS = {
    { key = "DEBUG", text = "Everything (Debug)" },
    { key = "INFO",  text = "Info and above" },
    { key = "WARN",  text = "Warnings and errors" },
    { key = "ERROR", text = "Errors only" },
}

local ALIASES = { WARNING = "WARN", ERR = "ERROR", INFORMATION = "INFO", DBG = "DEBUG" }

-- Any stored or typed level -> "DEBUG".."ERROR", or `default` when unreadable.
-- Accepts any case, surrounding spaces, the aliases above and the numbers 1-4
-- (AA.Log.LEVELS' values).
function M.ParseLevel(v, default)
    if type(v) == "number" then
        return M.LEVELS[v] or default
    end
    if type(v) ~= "string" then return default end
    local s = v:gsub("^%s+", ""):gsub("%s+$", ""):upper()
    s = ALIASES[s] or s
    for i = 1, #M.LEVELS do
        if M.LEVELS[i] == s then return s end
    end
    local n = tonumber(s)
    if n then return M.LEVELS[n] or default end
    return default
end

-- What a chat pick writes to config: nil for DEBUG (session only, see header).
function M.ChatLevelToSave(level)
    if level == "DEBUG" then return nil end
    return level
end

-- get(path) -> value. Returns chatLevel, fileLevel to apply at load.
-- logging.chat_level wins; the pre-2026-11 key log.level is read as a fallback
-- so an existing WARN or ERROR choice survives. DEBUG is clamped to INFO.
function M.ResolveSaved(get)
    local chat = M.ParseLevel(get("logging.chat_level"), nil)
    if not chat then chat = M.ParseLevel(get("log.level"), M.CHAT_DEFAULT) end
    if chat == "DEBUG" then chat = M.CHAT_DEFAULT end
    local file = M.ParseLevel(get("logging.file_level"), M.FILE_DEFAULT)
    return chat, file
end

-- get(path) -> value. The viewer's saved filter: show (level -> bool), system.
-- DEBUG starts hidden in the viewer, the rest shown (log_view.lua's defaults).
function M.ResolveView(get)
    local show = {}
    for i = 1, #M.LEVELS do
        local lv = M.LEVELS[i]
        local v = get("logging.view." .. lv)
        if v == nil then v = (lv ~= "DEBUG") end
        show[lv] = v and true or false
    end
    local sys = get("logging.view.system")
    if type(sys) ~= "string" then sys = "" end
    return show, sys
end

-- The searchable text of a record, lowercased: "[system] message".
function M.SearchText(rec)
    return ("[" .. tostring(rec.system or "") .. "] " .. tostring(rec.msg or "")):lower()
end

-- A filter: { show = {level -> bool}, system = "" | name, needle = lowered }.
function M.NewFilter(show, system, search)
    local needle = ""
    if type(search) == "string" then
        needle = search:gsub("^%s+", ""):gsub("%s+$", ""):lower()
    end
    return { show = show or {}, system = system or "", needle = needle }
end

-- Is the filter narrower than "every level, every system, no search"?
function M.IsNarrowed(f)
    if f.system ~= "" or f.needle ~= "" then return true end
    for i = 1, #M.LEVELS do
        if f.show[M.LEVELS[i]] == false then return true end
    end
    return false
end

-- rec passes f? lowerOf(rec) returns M.SearchText(rec), possibly cached.
-- A level the filter has never heard of shows (~= false), as in log_view.lua.
-- The search is a PLAIN find: a user typing "50%" or "(" must not hit a
-- pattern error.
function M.Matches(rec, f, lowerOf)
    if f.show[rec.level] == false then return false end
    if f.system ~= "" and rec.system ~= f.system then return false end
    if f.needle ~= "" then
        local text = (lowerOf or M.SearchText)(rec)
        if not text:find(f.needle, 1, true) then return false end
    end
    return true
end

-- records -> the matching subset, in order, and its size.
function M.BuildView(records, f, lowerOf)
    local out = {}
    for i = 1, #records do
        local r = records[i]
        if M.Matches(r, f, lowerOf) then out[#out + 1] = r end
    end
    return out, #out
end

-- The systems seen in the ring, for the dropdown. The MAX_SYSTEMS busiest are
-- kept, then sorted by name (case-insensitive). `keep` (the selected system)
-- is always included, even after its lines have aged out of the ring, so the
-- dropdown can still show and clear it.
function M.SystemsIn(records, keep)
    local count, names = {}, {}
    for i = 1, #records do
        local s = records[i].system
        if type(s) == "string" and s ~= "" then
            if not count[s] then count[s] = 0; names[#names + 1] = s end
            count[s] = count[s] + 1
        end
    end
    table.sort(names, function(a, b)
        if count[a] ~= count[b] then return count[a] > count[b] end
        return a < b
    end)
    local out, seen = {}, {}
    for i = 1, math.min(#names, M.MAX_SYSTEMS) do
        out[#out + 1] = names[i]; seen[names[i]] = true
    end
    if type(keep) == "string" and keep ~= "" and not seen[keep] then
        out[#out + 1] = keep
    end
    table.sort(out, function(a, b)
        local la, lb = a:lower(), b:lower()
        if la ~= lb then return la < lb end
        return a < b
    end)
    return out
end

-- The status line under the toolbar.
function M.StatusText(total, shown, following, narrowed)
    local s
    if total == 0 then
        s = "No log lines yet."
    elseif shown == total and not narrowed then
        s = "Showing all " .. total .. " lines."
    else
        s = "Showing " .. shown .. " of " .. total .. " lines."
    end
    if not following and shown > 0 then
        s = s .. "  |cffffcc00Paused: scrolled up.|r"
    end
    return s
end

-- === LEVELS INTO AA.Log ====================================================

local function cfgGet(path)
    if AA.Config and AA.Config.Get then return AA.Config:Get(path) end
    return nil
end

local function cfgSet(path, value)
    if AA.Config and AA.Config.Set then pcall(AA.Config.Set, AA.Config, path, value) end
end

local function applyChat(level)
    local L = AA.Log
    if L and L.SetLevel then L:SetLevel(level) end
end

local function applyFile(level)
    local L = AA.Log
    if not L then return end
    if L.SetFileLevel then L:SetFileLevel(level)
    elseif L.LEVELS and L.LEVELS[level] then L.fileLevel = L.LEVELS[level] end
end

-- Push the saved levels into AA.Log and repaint the pickers. Runs at load and
-- on every profile switch (the character profile binds at PLAYER_LOGIN, after
-- this file has loaded).
function P.ApplySaved()
    local chat, file = M.ResolveSaved(cfgGet)
    -- A session-only DEBUG chat pick survives a profile re-bind in the same
    -- session; only a reload drops it.
    if not P._sessionDebug then applyChat(chat) end
    applyFile(file)
    P.SyncPickers()
end

function P.SyncPickers()
    local ui = P._ui
    if not ui then return end
    local L = AA.Log
    if ui.chat and L and L.LevelName then ui.chat:SetValue(L:LevelName()) end
    if ui.file and L and L.FileLevelName then ui.file:SetValue(L:FileLevelName()) end
end

-- === VIEWER FILTER =========================================================

-- Weak keys: a record that ages out of the ring takes its cached text with it.
local lowerCache = setmetatable({}, { __mode = "k" })
local function cachedLower(rec)
    local s = lowerCache[rec]
    if not s then s = M.SearchText(rec); lowerCache[rec] = s end
    return s
end

local function liveRecords()
    return (AA.Log and AA.Log.records) or {}
end

function P._viewer() return AA.LogView end

-- Rebuild the matcher from the current toggles, system and search, and hand
-- it to the viewer. Called on every filter change, never per frame.
function P.ApplyFilter()
    local LV = P._viewer()
    if not (LV and LV.SetMatcher) then return end
    local f = M.NewFilter(LV._show, P._system or "", P._search or "")
    P._filter = f
    LV:SetMatcher(function(rec) return M.Matches(rec, f, cachedLower) end)
end

function P.OnStatus(total, shown, following)
    local ui = P._ui
    if not ui then return end
    local narrowed = P._filter and M.IsNarrowed(P._filter) or false
    if ui.status then ui.status:SetText(M.StatusText(total, shown, following, narrowed)) end
    if ui.latest then
        if following then ui.latest:Hide() else ui.latest:Show() end
    end
end

-- The system dropdown's options, rebuilt only when the set of systems changed:
-- WoW frames cannot be destroyed, so every SetOptions leaks its old rows.
function P.RefreshSystems()
    local ui = P._ui
    if not (ui and ui.system) then return end
    local names = M.SystemsIn(liveRecords(), P._system)
    local sig = table.concat(names, "\1")
    if sig == P._systemsSig then return end
    P._systemsSig = sig
    local opts = { { key = "", text = "All systems" } }
    for i = 1, #names do opts[#opts + 1] = { key = names[i], text = names[i] } end
    ui.system:SetOptions(opts)
    ui.system:SetValue(P._system or "")
end

-- === BUILD =================================================================

local function tooltip(frame, text)
    local W = AA.Widgets
    if W and W.AttachTooltip then W.AttachTooltip(frame, text, { width = 300 }) end
end

local function label(Theme, parent, text, size, color)
    local fs = parent:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(fs, size or 10, color or "text_secondary")
    fs:SetJustifyH("LEFT")
    fs:SetText(text or "")
    return fs
end

local function flash(msg)
    local LV = P._viewer()
    if LV and LV._flashStatus then LV:_flashStatus(msg) end
end

local PICK_LABEL_W = 104
local PICK_W = 150
local ROW_H = 22

-- The two pickers (left) and the level legend (right). Returns the new y.
function P._buildPickers(content, Theme, y)
    local ui = P._ui

    local chatLbl = label(Theme, content, "Show in chat", 10, "text_primary")
    chatLbl:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y - 4)
    local chat = Theme:CreateDropdown(content, PICK_W, 20)
    chat:SetPoint("TOPLEFT", content, "TOPLEFT", 8 + PICK_LABEL_W, y)
    chat:SetOptions(M.CHAT_OPTIONS)
    chat:SetOnChange(function(lv)
        P._sessionDebug = (lv == "DEBUG")
        applyChat(lv)
        local save = M.ChatLevelToSave(lv)
        if save then cfgSet("logging.chat_level", save) end
    end)
    tooltip(chat, "Which lines also appear in your chat frame. Info and above is "
        .. "recommended. Debug is very busy and goes back to Info when you reload.")
    ui.chat = chat

    local fileLbl = label(Theme, content, "Write to log file", 10, "text_primary")
    fileLbl:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y - ROW_H - 6)
    local file = Theme:CreateDropdown(content, PICK_W, 20)
    file:SetPoint("TOPLEFT", content, "TOPLEFT", 8 + PICK_LABEL_W, y - ROW_H - 2)
    file:SetOptions(M.FILE_OPTIONS)
    file:SetOnChange(function(lv)
        applyFile(lv)
        cfgSet("logging.file_level", lv)
    end)
    tooltip(file, "Which lines are written to the log file on disk. Keep this on "
        .. "Everything: bug reports include this file, and the detail is what "
        .. "lets us fix the problem.")
    ui.file = file

    -- The legend: each level in its own colour, one plain line each.
    local cols = (AA.Log and AA.Log.COLORS) or {}
    local legendX = 8 + PICK_LABEL_W + PICK_W + 14
    for i = 1, #M.LEVELS do
        local lv = M.LEVELS[i]
        local fs = label(Theme, content, nil, 9, "text_secondary")
        fs:SetPoint("TOPLEFT", content, "TOPLEFT", legendX, y - (i - 1) * 11)
        fs:SetPoint("TOPRIGHT", content, "TOPRIGHT", -8, y - (i - 1) * 11)
        fs:SetWordWrap(false)
        fs:SetText((cols[lv] or "") .. lv .. "|r  " .. M.LEVEL_HELP[lv])
    end

    P.SyncPickers()
    return y - 2 * ROW_H - 4
end

-- The log file line. Returns the new y.
function P._buildFileRow(content, Theme, y)
    local path = (AA.Log and AA.Log.LogPath and AA.Log:LogPath()) or "aa.log"

    local copy = Theme:CreateButton(content, "Copy path", 76, 18)
    copy:SetPoint("TOPRIGHT", content, "TOPRIGHT", -8, y)
    copy:SetScript("OnClick", function()
        local CB = AA.CopyBox
        if CB and CB.ToClipboard and CB.ToClipboard(path) then
            flash("|cff33ff99Log file path copied to the clipboard.|r")
        elseif CB and CB.Show then
            CB:Show(path, "Log file path")
        end
    end)

    local fs = label(Theme, content, "Log file:  " .. path
        .. "   (the last session is kept as aa.log.prev)", 9, "text_secondary")
    fs:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y - 4)
    fs:SetPoint("RIGHT", copy, "LEFT", -8, 0)
    fs:SetWordWrap(false)
    return y - 24
end

-- Level toggles, system dropdown, search box. Returns the new y.
function P._buildFilters(host, Theme, y)
    local ui = P._ui
    local LV = P._viewer()
    local BW, BH = 48, 20

    for i = 1, #M.LEVELS do
        local lv = M.LEVELS[i]
        local b = Theme:CreateButton(host, lv, BW, BH)
        b:SetPoint("TOPLEFT", host, "TOPLEFT", (i - 1) * (BW + 4), y)
        b:SetSelected(LV._show[lv] ~= false)
        b:SetScript("OnClick", function(btn)
            local on = not (LV._show[lv] ~= false)
            LV._show[lv] = on
            btn:SetSelected(on)
            cfgSet("logging.view." .. lv, on)
            P.ApplyFilter()
        end)
        tooltip(b, "Show or hide " .. lv .. " lines here. This does not change "
            .. "what reaches chat or the log file.")
    end

    local sysX = 4 * (BW + 4) + 6
    local sys = Theme:CreateDropdown(host, 128, BH, { rowHeight = 14, placeholder = "All systems" })
    sys:SetPoint("TOPLEFT", host, "TOPLEFT", sysX, y)
    sys:SetScript("PreClick", function() P.RefreshSystems() end)
    sys:SetOnChange(function(key)
        P._system = key or ""
        cfgSet("logging.view.system", P._system)
        P.ApplyFilter()
    end)
    tooltip(sys, "Only show lines from one part of the bot.")
    ui.system = sys
    P.RefreshSystems()

    local search = Theme:CreateInput(host, 100, BH)
    search:SetPoint("TOPLEFT", host, "TOPLEFT", sysX + 128 + 6, y)
    search:SetPoint("TOPRIGHT", host, "TOPRIGHT", 0, y)
    search:SetFont(Theme.FONT, 10, "")
    search:SetMaxLetters(60)
    local hint = label(Theme, search, "Search messages", 10, "text_dim")
    hint:SetPoint("LEFT", search, "LEFT", 8, 0)
    local function syncHint()
        local t = search:GetText() or ""
        if t == "" and not search:HasFocus() then hint:Show() else hint:Hide() end
    end
    search:SetScript("OnTextChanged", function(box)
        P._search = box:GetText() or ""
        syncHint()
        P.ApplyFilter()
    end)
    search:HookScript("OnEditFocusGained", syncHint)
    search:HookScript("OnEditFocusLost", syncHint)
    search:SetScript("OnEscapePressed", function(box) box:SetText(""); box:ClearFocus() end)
    search:SetScript("OnEnterPressed", function(box) box:ClearFocus() end)
    ui.search = search
    return y - BH - 4
end

-- Status line and the action buttons. Returns the new y.
function P._buildActions(host, Theme, y, settings)
    local ui = P._ui
    local LV = P._viewer()
    local BH = 20

    local right = nil
    local function place(btn)
        if right then btn:SetPoint("TOPRIGHT", right, "TOPLEFT", -4, 0)
        else btn:SetPoint("TOPRIGHT", host, "TOPRIGHT", 0, y) end
        right = btn
    end

    -- Link to the Bugs page; it owns bug capture, this page does not.
    if AA.BugsTab and settings and settings.SelectSubTab then
        local bug = Theme:CreateButton(host, "Report a bug", 84, BH)
        place(bug)
        bug:SetScript("OnClick", function()
            local tabs = settings.SUB_TABS or {}
            for i = 1, #tabs do
                if tabs[i] == "Bugs" then settings:SelectSubTab(i); return end
            end
        end)
        tooltip(bug, "Open the Bugs page to send us a report. It includes the "
            .. "log file, so there is no need to copy lines by hand.")
    end

    local clear = Theme:CreateButton(host, "Clear", 50, BH)
    place(clear)
    clear:SetScript("OnClick", function() LV:Clear() end)
    tooltip(clear, "Empty this view. The log file on disk is not touched.")

    local copy = Theme:CreateButton(host, "Copy shown", 80, BH)
    place(copy)
    copy:SetScript("OnClick", function() LV:Copy() end)
    tooltip(copy, "Copy every line that matches the filters to the clipboard.")

    local latest = Theme:CreateButton(host, "Latest", 54, BH)
    place(latest)
    latest:SetScript("OnClick", function() LV:FollowTail() end)
    latest:Hide()
    ui.latest = latest

    local status = label(Theme, host, "", 9, "text_dim")
    status:SetPoint("TOPLEFT", host, "TOPLEFT", 2, y - 5)
    status:SetPoint("RIGHT", latest, "LEFT", -6, 0)
    status:SetWordWrap(false)
    ui.status = status
    return y - BH - 4
end

-- AA.LoggingPage.Build(content, Theme, settings). Fills `content` (a plain,
-- unscrolled frame). Returns a nominal height; NO_SCROLL pages ignore it.
function P.Build(content, Theme, settings)
    P._ui = {}
    local y = -6

    local head = Theme:SectionHeader(content, "Logging", "gold")
    head:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y)
    y = y - 22

    y = P._buildPickers(content, Theme, y)
    y = P._buildFileRow(content, Theme, y)

    local div = Theme:CreateDivider(content)
    div:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y)
    div:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y)
    y = y - 6

    local LV = P._viewer()
    if not (LV and LV.Attach and LV.SetMatcher) then
        local missing = label(Theme, content,
            "Log viewer unavailable (aa/ui/log_view.lua did not load).", 10, "red")
        missing:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y - 4)
        return -y + 12
    end

    -- The saved filter goes into the viewer's own level table so its Copy and
    -- Clear keep working from the same state.
    local show, sys = M.ResolveView(cfgGet)
    P._system = sys
    P._search = ""

    local host = CreateFrame("Frame", nil, content)
    host:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y)
    host:SetPoint("BOTTOMRIGHT", content, "BOTTOMRIGHT", -6, 6)
    for i = 1, #M.LEVELS do LV._show[M.LEVELS[i]] = show[M.LEVELS[i]] end

    local fy = P._buildFilters(host, Theme, 0)
    fy = P._buildActions(host, Theme, fy, settings)

    local list = CreateFrame("Frame", nil, host)
    list:SetPoint("TOPLEFT", host, "TOPLEFT", 0, fy - 2)
    list:SetPoint("BOTTOMRIGHT", host, "BOTTOMRIGHT", 0, 0)
    local bg = list:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(0, 0, 0, 0.25)

    LV:Attach(list, { showToolbar = false, padding = 2, levels = show,
        statusLine = P._ui.status, onStatus = P.OnStatus })
    if P._ui.system then P._ui.system:SetValue(P._system) end
    P.ApplyFilter()
    return -y + 12
end

AA.LoggingPage = P

-- Apply the saved levels now, and again whenever the character profile binds
-- or is copied.
pcall(P.ApplySaved)
if AA.Events and AA.Events.On then
    AA.Events:On("CONFIG_PROFILE_CHANGED", function() pcall(P.ApplySaved) end)
end

return P
