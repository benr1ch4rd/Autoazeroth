-- aa/ui/rotation_settings.lua
-- Renders a loaded rotation's OWN settings inside AA's window.
--
-- === HOW An engine ROTATION DECLARES ITS SETTINGS ===
--
-- outlaw/gui.lua:29 does
--
--     local gui, settings, l = AA.UI:New(i("example outlaw"), { ... })
--     ns.settings = settings
--     local tab_3 = gui:Tab("... - General")
--     tab_3:Checkbox({ text = "Use CDs after Sap in opener",
--                      var = "cdsAfterSapOpener", default = true, size = 11 })
--
-- and the rotation then reads `settings.cdsAfterSapOpener` while it runs.
--
-- UI:New returns `wrapper, workspace.saved, AA.cmd` (gui.lua:1050). The
-- workspace it appends to AA.Engine.gui.workspaces holds everything we need:
--
--     workspace.name            "example outlaw"
--     workspace.tabs[i].name    the tab label (may carry |T...|t escapes)
--     workspace.tabs[i].elements  the declared elements, in order
--     workspace.saved           the table the rotation reads
--
-- Each element is a plain table:
--     checkbox  { type, var, name, default, tooltip }         gui.lua:1205
--     slider    { type, var, text, min, max, step, default,
--                 valueType, percentage }                     gui.lua:1299
--     input     { type = "input", var, name, default,
--                 maxLength, transform, onChange, tooltip }   gui.lua:1414
--     dropdown  { type, var, header, options = {{label, value, tooltip}},
--                 default }                                   gui.lua:1344
--     text      { type, text, header, size, OnClick }          gui.lua:1444
--     separator { type = "separator", height, color,
--                 paddingTop/Bottom, marginLeft/Right }       gui.lua:1464
--     spacer    { type = "spacer", height }                    gui.lua:1482
--     button    { type, text/name, OnClick }                   gui.lua:1496
--     list      { type = "list", text, var, fields, defaultList,
--                 listType, lastUpdated }                     gui.lua:1582
--
-- TWO NAMES THAT ARE NOT WHAT THEY LOOK LIKE, both verified in gui.lua:
--
--   `tab:Sep()` does NOT produce type "sep". Sep is an ALIAS of Separator
--   (gui.lua:1494 `Element['Sep'] = Element['Separator']`) and the element it
--   appends carries type = "separator". Dispatching on "sep" matches nothing.
--
--   `tab:Row(opts, builder)` (gui.lua:1677) appends NO element of its own. It
--   runs the builder against the same element group, so the children land in
--   tab.elements as ordinary typed elements, and are then TAGGED:
--       el._row        shared { id, count, options }   (options gui.lua:232)
--       el._rowIndex   1..count
--       el._rowOptions { width = <number> }            (gui.lua:1710-1726)
--   So row children already reached this renderer -- what was missing was the
--   side-by-side layout, not the elements. `width` follows gui.lua:395-423:
--   a number in (0,1] is a FRACTION of the row, a number > 1 is pixels.
--
-- Seeding is already done for us: each constructor writes
-- `saved[var] = default` when the key is absent (gui.lua:1281-1283, 1332-1334,
-- and gui.lua:1431-1433 for input).
--
-- === WHY WE READ THE TREE INSTEAD OF INTERCEPTING UI:New ===
--
-- Reading it means the engine's own window keeps working untouched and ours is a
-- second view of the same data. Writing `saved[var]` is EXACTLY what their
-- checkbox's OnClick does, so a change made here reaches the rotation through
-- the same path with nothing else to wire up -- and the two views cannot
-- disagree, because there is only one table.
local Host, AA = ...

local Theme = AA.Theme
local W = AA.Widgets
local c = Theme.c

local RS = { _rows = {}, _tabBtns = {}, _checks = {} }

local ROW_GAP = 6

-- A tab whose name is only spaces is a SPACER in the engine's tab strip -- the
-- outlaw bundle declares eight of them (gui.lua:46-60: " ", "  ", "   "...).
-- They hold no elements and must not become buttons here.
local function isSpacer(name)
    if type(name) ~= "string" then return true end
    return name:gsub("%s+", "") == ""
end

-- Tab labels arrive dressed up:
--     "|T1214937:18:18:0:0|t - |cFFFFF569Outlaw Info|r"
-- Owner instruction (2026-07-30): tab buttons show the NAME only. So the
-- texture escape, the colour codes and the leading " - " separator all come
-- off. Element labels keep their icons -- those are spell icons and carry
-- meaning; a tab icon is decoration.
local function cleanLabel(name)
    local s = tostring(name or "")
    s = s:gsub("|T.-|t", "")        -- texture escapes
    s = s:gsub("|A.-|a", "")        -- atlas escapes
    s = s:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    s = s:gsub("^%s*[-|]%s*", "")   -- leading " - " or "| " separator
    s = s:gsub("^%s+", ""):gsub("%s+$", "")
    return s
end

-- A rotation's first tab is its info/talents page -- outlaw calls it "Outlaw
-- Info" and puts the importable builds on it. The owner's original instruction
-- was to call it "Build", and that was right at the time: it WAS the build tab.
--
-- 2026-08-23: it is not any more. aa/ui/rotation_build_tab.lua now renders a
-- real tab literally named "Build" from aa/systems/talent_builds.lua, and 48
-- bundles carry an "<Spec> Info" tab -- so the old rewrite put TWO tabs called
-- "Build" side by side on every one of them.
--
-- Normalised to "Info" instead. That keeps the whole point of the rewrite --
-- every rotation's info tab reads the same regardless of what its author
-- prefixed it with -- while leaving the name "Build" to the tab that now
-- actually holds the builds.
local function displayLabel(name)
    local s = cleanLabel(name)
    if s:match("%f[%w]Info$") then return "Info" end
    return s
end

local function labelWidth(fs, text)
    fs:SetText(text or "")
    return math.max(46, math.min(150, fs:GetStringWidth() + 16))
end

-- Tabs the owner does not want surfaced at all (2026-07-30). Matched on the
-- CLEANED name, so a tab keeps its icons and colour codes in the source and
-- still matches here.
local HIDDEN_TABS = { ["Macros"] = true }

-- Split "|T13750:18:18:0:0|t Use CDs after Sap in opener" into its leading
-- icon escape and the text after it. Element labels keep their icon -- it is a
-- spell icon and carries meaning -- but the icon and the words are drawn as
-- separate objects so a divider can sit between them.
local function splitIcon(name)
    local s = tostring(name or "")
    local icon = s:match("^%s*(|T.-|t)")
    if not icon then
        return nil, (s:gsub("^%s+", ""))
    end
    local rest = s:sub(#s:match("^%s*") + #icon + 1)
    -- AA.Engine.textureEscape emits a trailing "|r" AFTER the |T...|t, so the
    -- remainder starts with a colour RESET. Left alone that renders as a
    -- literal "r": the label came out as "rUse CDs after Sap in opener".
    -- Strip leading resets, colour openers and " - "/"|" joiners until stable,
    -- but leave any colour codes further inside the string -- those are the
    -- author highlighting part of their own text.
    local prev
    repeat
        prev = rest
        rest = rest:gsub("^%s+", "")
        rest = rest:gsub("^|r", "")
        rest = rest:gsub("^|c%x%x%x%x%x%x%x%x", "")
        rest = rest:gsub("^[-|]%s*", "")
    until rest == prev
    return icon, rest
end

function RS:Create(parent)
    local f = CreateFrame("Frame", nil, parent)
    f:SetAllPoints(parent)
    f:Hide()
    self.frame = f

    -- ===== Header: back, title, load/unload =====
    local back = Theme:CreateButton(f, "< Back", 58, 18)
    back:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -8)
    back._label:SetFont(Theme.FONT, 9, "")
    back:SetScript("OnClick", function()
        if AA.Panels and AA.Panels.Rotations then AA.Panels.Rotations:ShowList() end
    end)

    local title = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(title, 13, "gold")
    title:SetPoint("LEFT", back, "RIGHT", 10, 0)
    title:SetJustifyH("LEFT")
    self._title = title

    local action = Theme:CreateButton(f, "Load", 66, 18)
    action:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, -8)
    action._label:SetFont(Theme.FONT, 9, "")
    self._action = action

    -- ===== Sub-header: creator, tier gem, version =====
    local by = f:CreateFontString(nil, "OVERLAY")
    by:SetFont(Theme.FONT, 10, "")
    by:SetTextColor(c("text_secondary"))
    by:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -30)
    by:SetJustifyH("LEFT")
    self._by = by

    local ver = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(ver, 10, "text_dim")
    ver:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, -31)
    ver:SetJustifyH("RIGHT")
    self._ver = ver

    self._badgeHost = CreateFrame("Frame", nil, f)
    self._badgeHost:SetSize(1, 14)
    self._badgeHost:SetPoint("TOPRIGHT", ver, "TOPLEFT", -10, 1)

    local div = Theme:CreateDivider(f)
    div:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -48)
    div:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, -48)

    -- ===== Tab strip =====
    self._tabStrip = CreateFrame("Frame", nil, f)
    self._tabStrip:SetPoint("TOPLEFT", f, "TOPLEFT", 10, -52)
    self._tabStrip:SetPoint("TOPRIGHT", f, "TOPRIGHT", -10, -52)
    self._tabStrip:SetHeight(22)
    -- Measuring FontString, never shown: GetStringWidth needs a real object.
    self._measure = self._tabStrip:CreateFontString(nil, "OVERLAY")
    self._measure:SetFont(Theme.FONT, 9, "")
    self._measure:Hide()

    -- Divider and body hang off the BOTTOM of the strip, not a fixed offset:
    -- the strip wraps onto as many rows as the tabs need, and everything below
    -- has to move with it.
    local div2 = Theme:CreateDivider(f)
    div2:SetPoint("TOPLEFT", self._tabStrip, "BOTTOMLEFT", 2, -4)
    div2:SetPoint("TOPRIGHT", self._tabStrip, "BOTTOMRIGHT", -2, -4)

    -- ===== Scrolling settings body =====
    local scroller, child, setHeight = Theme:CreateScrollFrame(f)
    scroller:ClearAllPoints()
    scroller:SetPoint("TOPLEFT", div2, "BOTTOMLEFT", -4, -6)
    scroller:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT",
        -(8 + (Theme.SCROLLBAR_INSET or 10)), 10)
    self._scroller, self._child, self._setHeight = scroller, child, setHeight

    return f
end

-- The workspaces this rotation registered, or nil when it is not loaded.
function RS:_workspaces(entry)
    local rot = AA.EngineBridge and AA.EngineBridge:GetRotation()
    if not rot then return nil end
    -- BUNDLE IS PART OF THE IDENTITY. A spec can hold several bundles now, so
    -- comparing only tier/class/spec would call a DIFFERENT bundle's settings
    -- ours and show the wrong workspace. nil == nil for the single-bundle
    -- layout, so this is unchanged for every existing rotation.
    if rot.tier ~= entry.tier or rot.class ~= entry.class or rot.spec ~= entry.spec
       or rot.bundle ~= entry.bundle then
        return nil
    end
    local ws = rot.workspaces
    if type(ws) ~= "table" or #ws == 0 then return nil end
    return ws
end

function RS:Show(entry)
    self._entry = entry
    if not self.frame then return end
    self.frame:Show()

    self._title:SetText(("%s %s"):format(entry.specName, entry.className))
    self._by:SetText(entry.author and entry.author ~= "" and ("by " .. entry.author) or "")
    self._ver:SetText(entry.version and entry.version ~= "" and ("v" .. entry.version) or "")

    if self._badge then self._badge:Hide(); self._badge:SetParent(nil) end
    self._badge = AA.RowControls.CreateTierBadge(self._badgeHost, entry.tier)
    self._badge:SetPoint("RIGHT", self._badgeHost, "RIGHT", 0, 0)

    self:_syncAction()
    self:_buildTabs()
    self:_startCheckSync()
end

function RS:Hide()
    -- Flush before the page goes away: a value changed and then immediately
    -- followed by closing the window (or a /reload) would otherwise still be
    -- sitting inside the debounce window and never reach disk.
    self:FlushPending()
    self:_stopCheckSync()
    if self.frame then self.frame:Hide() end
end

function RS:_syncAction()
    local e = self._entry
    if not e then return end
    local rot = AA.EngineBridge and AA.EngineBridge:GetRotation()
    -- Bundle too, as the list row does (rotations.lua _makeRow): two bundles
    -- in one spec folder -- two marketplace listings for Frost, say -- must
    -- not both read as the running one.
    local isActive = rot and rot.tier == e.tier and rot.class == e.class and rot.spec == e.spec
        and rot.bundle == e.bundle
    local btn = self._action
    btn:SetLabel(isActive and "Unload" or "Load")
    btn:SetColor(isActive and "red" or nil)
    btn:SetScript("OnClick", function()
        local bridge = AA.EngineBridge
        if not bridge then return end
        -- Both directions go through AA.RotationPrefs, like the list row's
        -- button: Release gives a marketplace rotation's memory back (the
        -- bridge alone would leave it in Delivery.files with nothing pointing
        -- at it), and Select fetches one that is not loaded yet. For every
        -- other rotation they are the plain bridge calls they replace.
        if isActive then
            AA.RotationPrefs:Release()
            RS:Show(e)
            return
        end
        -- ENTITLEMENT: a sold bundle this account does not own (or a
        -- dev/unlisted one for a non-admin) is refused with the reason. A free
        -- rotation always passes; no AA.Entitlements is a question, not a no.
        -- The path and reason come from AA.Entitlements:AllowsRotation (one
        -- spelling for every gate).
        local Ent = AA.Entitlements
        if Ent and Ent.AllowsRotation then
            local yes, why = Ent:AllowsRotation(e.tier, e.class, e.spec, e.bundle)
            if not yes then
                AA.Log:Warn("Rotation Settings", "%s/%s/%s%s refused: %s.",
                    tostring(e.tier), tostring(e.class), tostring(e.spec),
                    e.bundle and ("/" .. tostring(e.bundle)) or "", tostring(why))
                if AA.Toast then AA.Toast(tostring(why), "warning", "script") end
                return
            end
        end
        btn:Disable()
        C_Timer.After(0.05, function()
            AA.RotationPrefs:Select(e.tier, e.class, e.spec, e.bundle, function()
                btn:Enable()
                RS:Show(e)
            end)
        end)
    end)
end

function RS:_buildTabs()
    for i = 1, #self._tabBtns do
        self._tabBtns[i]:Hide(); self._tabBtns[i]:SetParent(nil)
    end
    self._tabBtns = {}

    local ws = self:_workspaces(self._entry)
    self._tabs = {}
    if ws then
        for i = 1, #ws do
            local tabs = ws[i].tabs
            if type(tabs) == "table" then
                for j = 1, #tabs do
                    local t = tabs[j]
                    if not isSpacer(t.name) and type(t.elements) == "table"
                            and #t.elements > 0
                            and not HIDDEN_TABS[cleanLabel(t.name)] then
                        -- Tabs from EVERY workspace are flattened into one list,
                        -- so a tab would otherwise lose which namespace it came
                        -- from -- and that namespace is half of the config key
                        -- the declare path reads back. Stamp it here, the only
                        -- place both are still in scope.
                        t._ns = t._ns or ws[i].name
                        self._tabs[#self._tabs + 1] = t
                    end
                end
            end
        end
    end

    if #self._tabs == 0 then
        self._activeTab = nil
        self:_renderBody()
        return
    end

    -- Keep the selected tab across a re-show where possible.
    local keep = 1
    for i = 1, #self._tabs do
        if self._tabs[i] == self._activeTab then keep = i end
    end
    self._activeTab = self._tabs[keep]

    -- WRAPS onto as many rows as it takes. A single row silently dropped two of
    -- outlaw's nine tabs (Macros and Drawings) off the right edge -- measured
    -- in-game as btnCount=7 of 9 -- which is a settings page you cannot reach.
    local ROW_H, GAP = 20, 3
    local stripW = self._tabStrip:GetWidth()
    if not stripW or stripW < 60 then stripW = 420 end

    local x, rows = 0, 1
    for i = 1, #self._tabs do
        local t = self._tabs[i]
        local label = displayLabel(t.name)
        local wdt = labelWidth(self._measure, label)
        if x > 0 and (x + wdt) > stripW then
            x = 0
            rows = rows + 1
        end
        local b = Theme:CreateButton(self._tabStrip, label, wdt, ROW_H)
        b._label:SetFont(Theme.FONT, 9, "")
        b:SetPoint("TOPLEFT", self._tabStrip, "TOPLEFT", x, -((rows - 1) * (ROW_H + GAP)))
        b:SetSelected(t == self._activeTab)
        b:SetScript("OnClick", function()
            RS._activeTab = t
            for k = 1, #RS._tabBtns do
                RS._tabBtns[k]:SetSelected(RS._tabBtns[k]._tab == t)
            end
            RS:_renderBody()
        end)
        b._tab = t
        self._tabBtns[#self._tabBtns + 1] = b
        x = x + wdt + GAP
    end
    self._tabStrip:SetHeight(rows * ROW_H + (rows - 1) * GAP)

    self:_renderBody()
end

-- Where an element's value lives. Elements carry their own `saved` reference
-- (gui.lua:1212, 1308), which is the tab's table or the workspace's -- use it
-- when present so a tab created with its own savedKey still writes to the right
-- place.
local function store(el, tab)
    return el.saved or tab.saved
end

-- === PERSISTENCE =========================================================
--
-- THE BUG THIS FIXES: every control on this page wrote ONLY to the in-memory
-- `saved` table, so a rotation setting survived exactly as long as the session.
-- On /reload the declare path in aa/core/ui_declarative.lua (:173, :319) reads
-- AA.Config:Get(storeKey(ns, var)), finds nothing, and falls back to
-- `cfg.default` -- so every choice the user made silently reverted.
--
-- The write half had been BUILT and never wired: AA.UI:Set exists at
-- ui_declarative.lua and had zero call sites in the entire tree, and that
-- file's own header already documents values as "restored from AA.Config on
-- creation and persisted on change". Only the restore was real.
--
-- We persist through AA.UI:Persist rather than :Set because the live write
-- belongs here -- an element carries its own `saved` reference (see store()
-- above), which may be a tab-scoped table rather than the namespace's, and
-- :Set would write a second, possibly different table behind us.
local PERSIST_DEBOUNCE = 0.75

-- DEBOUNCED ON PURPOSE. AA.Config:Set writes the WHOLE profile JSON to disk on
-- every call (config.lua:84-96), and a slider's onChange fires continuously,
-- on every drag step. Persisting each one would put a full file write in a
-- mouse-move handler. The LIVE table is still written synchronously,
-- so the rotation -- which reads it every frame -- sees the change instantly;
-- only the disk write coalesces.
local _pending, _flushQueued = {}, false

local function flushPending()
    _flushQueued = false
    local pending = _pending
    _pending = {}
    -- NEVER drop silently. This file loads BEFORE ui_declarative.lua
    -- (load_engine.lua:680 vs :691), which is fine because Persist is resolved
    -- at click time, not load time -- but if it is ever genuinely missing, a
    -- quiet return would lose the user's settings exactly the way the bug this
    -- fixes did.
    if not (AA.UI and AA.UI.Persist) then
        AA.Log:Error("Rotation Settings",
            "AA.UI:Persist is unavailable, so the rotation settings were not saved this time.")
        return
    end
    for ns, vars in pairs(pending) do
        for var, value in pairs(vars) do
            local ok, err = pcall(function() AA.UI:Persist(ns, var, value) end)
            if not ok then
                AA.Log:Error("Rotation Settings", "Saving %s.%s failed: %s",
                    tostring(ns), tostring(var), tostring(err))
            end
        end
    end
end

local function queuePersist(ns, var, value)
    -- No namespace means we cannot build the key the declare path will read
    -- back, and a key that does not round-trip is worse than no key at all.
    if type(ns) ~= "string" or ns == "" then return end
    if type(var) ~= "string" or var == "" then return end
    if value == nil then return end
    _pending[ns] = _pending[ns] or {}
    _pending[ns][var] = value
    if _flushQueued then return end
    _flushQueued = true
    if C_Timer and C_Timer.After then
        C_Timer.After(PERSIST_DEBOUNCE, flushPending)
    else
        flushPending()
    end
end

-- The one write path for every control on this page: live table now, disk soon.
local function commitValue(el, tab, value)
    local saved = store(el, tab)
    if saved then saved[el.var] = value end
    queuePersist(tab and tab._ns, el.var, value)
end

-- Same write path, for an element that owns SEVERAL vars rather than one.
--
-- doubleSlider is the only such element: it has no `el.var` at all, writing a
-- `varMin` and a `varMax` instead (gui.lua:1588-1620). commitValue would store
-- under the key `nil` and persist nothing, so it needs the var named explicitly.
local function commitNamed(el, tab, varName, value)
    if type(varName) ~= "string" then return end
    local saved = store(el, tab)
    if saved then saved[varName] = value end
    queuePersist(tab and tab._ns, varName, value)
end

-- Flush anything still queued -- called when the page closes, so a change made
-- and immediately followed by a /reload is not lost inside the debounce window.
function RS:FlushPending()
    if _flushQueued then flushPending() end
end

-- An element type we do not draw must LEAVE A TRACE. Silently skipping is how
-- separators went missing on every rotation page for as long as this file has
-- existed -- a blank space tells you nothing, a log line names the type. Once
-- per type per session, so a tab with forty of them logs one entry.
local warnedTypes = {}
local function noteUnhandled(t, tabName)
    local key = tostring(t)
    if warnedTypes[key] then return end
    warnedTypes[key] = true
    AA.Log:Debug("Rotation Settings",
        "Unhandled element type '%s' on tab '%s', not rendered.",
        key, tostring(tabName))
end

-- Row width semantics, copied from gui.lua:395-423 (parsePercentValue /
-- parseAbsoluteValue): (0,1] is a fraction, "50%" is a percent string, and
-- anything above 1 is an absolute pixel width. Returns a fraction or nil.
local function rowFraction(el, avail)
    local o = el and el._rowOptions
    local v = o and o.width
    if type(v) == "string" then
        local n = tonumber((v:gsub("%%", "")))
        if n and v:find("%%") then return math.max(n, 0) / 100 end
        v = n
    end
    if type(v) ~= "number" then return nil end
    if v > 0 and v <= 1 then return v end
    if v > 1 and avail and avail > 0 then return v / avail end
    return nil
end

-- === SEPARATOR (gui.lua:1464, aliased from Sep at gui.lua:1494) ===========
-- 217 uses across the rotation dump and not one of them drew, which is why
-- dense settings pages read as an undifferentiated wall.
--
-- Their default colour is pure white at full alpha (gui.lua:1469). We paint
-- AA's `divider` instead, for the same reason the checkbox branch below uses
-- AA's checkbox: this line sits inside AA's window next to AA's own dividers,
-- and a white 1px rule at alpha 1 is louder than anything else on the page.
-- The MEASUREMENTS are theirs -- height, padding and margins are read off the
-- element, so an author who asked for a thick or tight rule still gets one.
function RS:_renderSep(child, el, y, xL, xR)
    local top = tonumber(el.paddingTop) or 8
    local h = tonumber(el.height) or 1
    local tex = Theme:CreateDivider(child)
    tex:SetHeight(h)
    tex:SetPoint("TOPLEFT", child, "TOPLEFT", xL + (tonumber(el.marginLeft) or 10), y - top)
    tex:SetPoint("TOPRIGHT", child, "TOPRIGHT", xR - (tonumber(el.marginRight) or 10), y - top)
    self._rows[#self._rows + 1] = tex
    return top + h + (tonumber(el.paddingBottom) or 8)
end

-- === INPUT (gui.lua:1414, drawn at gui.lua:4882-5013) =====================
-- Theme:CreateInput is a bare EditBox (theme.lua:322), so SetMaxLetters and
-- SetText are the frame's own methods -- there is no wrapper to go through.
--
-- Writing saved[var] on change is EXACTLY what their OnTextChanged does
-- (gui.lua:4985), which is the whole reason this renderer can be a second view
-- of one table rather than a copy that has to be synced.
--
-- ONE DELIBERATE DIVERGENCE: theirs trims the string on every keystroke
-- (gui.lua:4944/4956), which makes a trailing space impossible to type -- you
-- cannot get from "Feral" to "Feral Druid" because the space is eaten as you
-- press it. We trim on COMMIT (enter/focus loss) instead, and run the author's
-- `transform` and the `maxLength` clamp there too; SetMaxLetters still limits
-- typing as it happens. Escape puts back the stored value.
function RS:_renderInput(child, el, y, saved, xL, xR, tab)
    local lbl = child:CreateFontString(nil, "OVERLAY")
    lbl:SetFont(Theme.FONT, 10, "")
    lbl:SetTextColor(c("text_secondary"))
    lbl:SetPoint("TOPLEFT", child, "TOPLEFT", xL, y)
    lbl:SetPoint("TOPRIGHT", child, "TOPRIGHT", xR, y)
    lbl:SetJustifyH("LEFT")
    lbl:SetText(el.name or el.text or el.label or el.var)
    self._rows[#self._rows + 1] = lbl

    local box = Theme:CreateInput(child, 200, 22)
    box:SetPoint("TOPLEFT", child, "TOPLEFT", xL, y - 15)
    box:SetPoint("TOPRIGHT", child, "TOPRIGHT", xR, y - 15)
    box:SetFont(Theme.FONT, 11, "")

    local maxLetters = tonumber(el.maxLength) or 64
    box:SetMaxLetters(maxLetters)

    local function asText(v)
        if type(v) == "string" then return v end
        return v ~= nil and tostring(v) or ""
    end

    local function put(text)
        box._suppress = true
        box:SetText(text)
        box:SetCursorPosition(#text)
        box._suppress = false
    end

    put(asText(saved[el.var]))

    -- COMMIT ON ENTER / FOCUS LOSS ONLY, never per keystroke. A per-keystroke
    -- `transform` rewrote the text under the cursor (the talent-string
    -- boxes strip ALL whitespace, so a pasted string jumped about while being
    -- edited) and every keystroke queued a disk write. The text is trimmed,
    -- passed through the author's transform, clamped, then stored.
    local function finish(self_2)
        local txt = (self_2:GetText() or ""):gsub("^%s+", ""):gsub("%s+$", "")
        if type(el.transform) == "function" then
            local ok, out = pcall(el.transform, txt, el)
            if ok and type(out) == "string" then txt = out end
        end
        if #txt > maxLetters then txt = txt:sub(1, maxLetters) end
        if txt ~= self_2:GetText() then put(txt) end
        if txt == asText(saved[el.var]) then return end
        commitValue(el, tab, txt)
        if type(el.onChange) == "function" then
            local ok, err = pcall(el.onChange, txt, el)
            if not ok then
                AA.Log:Error("Rotation Settings", "Input onChange failed: %s", tostring(err))
            end
        end
    end
    box:SetScript("OnEnterPressed", function(self_2)
        finish(self_2)
        self_2:ClearFocus()
    end)
    -- HOOKED, not set: Theme:CreateInput owns OnEditFocusLost for its border.
    box:HookScript("OnEditFocusLost", finish)
    -- Escape restores the STORED value first, so the focus loss that follows
    -- finds nothing changed and commits nothing.
    box:SetScript("OnEscapePressed", function(self_2)
        put(asText(saved[el.var]))
        self_2:ClearFocus()
    end)

    if el.tooltip then W.AttachTooltip(box, el.tooltip) end
    self._rows[#self._rows + 1] = box
    return 39
end

-- === LIST (gui.lua:1582, drawn at gui.lua:5166-5222) ======================
-- PLACEHOLDER, ON PURPOSE. A list element is only a BUTTON in the engine too -- the
-- editor behind it is AA.ListFrame:New(el, el, saved) (gui.lua:5217), a
-- whole profile-aware table editor whose data lives OUTSIDE `saved`:
--     AA.settings.global_lists[var] = { activeProfile, profiles, indexFields }
--     AA.listDefaults[var]          = el.defaultList     (gui.lua:1612-1637)
-- AA is porting that feature separately. Standing up a second editor here
-- would mean two writers on one profile table, which is exactly the kind of
-- split-brain this file was written to avoid.
--
-- So it draws as a DISABLED button that names the list and says where it is
-- edited. Disabled is a real state on a Theme button (theme.lua:315/250) --
-- greyed fill, dim label, no hover response -- so this cannot be mistaken for
-- a control that is merely not working.
function RS:_renderList(child, el, y, xL, xR)
    local n = 0
    if type(el.defaultList) == "table" then
        for _ in pairs(el.defaultList) do n = n + 1 end
    end

    local b = Theme:CreateButton(child, el.text or el.name or "List", 190, 20)
    b._label:SetFont(Theme.FONT, 10, "")
    b:SetPoint("TOPLEFT", child, "TOPLEFT", xL, y)
    b:Disable()
    W.AttachTooltip(b, ("Spell/item list '%s'.\n%d default entries.\nEdited from AA's Lists panel, not from this page.")
        :format(tostring(el.var), n))
    self._rows[#self._rows + 1] = b

    local note = child:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(note, 10, "text_dim")
    -- LEFT only. A second anchor to the child's RIGHT would over-constrain the
    -- string vertically (RIGHT carries a y as well as an x) and skew it.
    note:SetPoint("LEFT", b, "RIGHT", 8, 0)
    note:SetJustifyH("LEFT")
    note:SetText("edited in the Lists panel")
    self._rows[#self._rows + 1] = note
    return 20
end

-- === A BOX FOLLOWS THE VALUE BEHIND IT ==================================
--
-- Owner, 2026-10-09: "if charge is enabled for pulling then throw must be
-- disabled, if throw is enabled, charge is disabled... force that". A rotation
-- may switch one of its own settings off (the warrior's two openers are
-- mutually exclusive, enforced in its actor). The box was painted once and
-- stayed ticked until the tab was redrawn, so the panel showed a setting the
-- rotation was no longer using. While the page is open this compares each
-- drawn checkbox with the stored value a few times a second and repaints the
-- ones that differ. SetChecked does not fire OnChanged, so a repaint commits
-- nothing by itself; the value is then queued through commitValue so the
-- panel's own delayed save cannot write the stale tick back to disk.
function RS:_syncChecks()
    local list = self._checks
    if type(list) ~= "table" then return 0 end
    local fixed = 0
    for i = 1, #list do
        local c = list[i]
        local ok, want = pcall(function() return c.saved[c.var] and true or false end)
        if ok then
            local okG, shown = pcall(function() return c.cb:GetChecked() and true or false end)
            if okG and shown ~= want then
                pcall(function() c.cb:SetChecked(want) end)
                pcall(commitValue, c.el, c.tab, want)
                fixed = fixed + 1
            end
        end
    end
    return fixed
end

local CHECK_SYNC_SECS = 0.3
function RS:_startCheckSync()
    if self._checkTicker or not (C_Timer and C_Timer.NewTicker) then return end
    self._checkTicker = C_Timer.NewTicker(CHECK_SYNC_SECS, function()
        if not (RS.frame and RS.frame:IsShown()) then return end
        pcall(RS._syncChecks, RS)
    end)
end

function RS:_stopCheckSync()
    if self._checkTicker then
        pcall(function() self._checkTicker:Cancel() end)
        self._checkTicker = nil
    end
end

-- Right-click on a checkbox: pin it to the micro dock for this spec. The dock
-- writes through AA.UI:Set, which writes the namespace's table, so a control
-- backed by any other table is refused rather than toggled to no effect.
function RS:_pinToDock(el, tab, saved)
    local function say(text, kind)
        if AA.Toast then AA.Toast(text, kind, "script") end
    end
    local ns = tab and tab._ns
    local live = ns and AA.UI and AA.UI.Settings and AA.UI:Settings(ns)
    if not (AA.MicroDock and AA.MicroDock.TogglePin) or live == nil or live ~= saved then
        say("This setting cannot be pinned to the micro dock.", "warning")
        return
    end
    local _, words = splitIcon(el.name or el.var)
    local done, how = AA.MicroDock:TogglePin(ns, el.var, words)
    if done then say(tostring(words) .. " " .. how .. " on the micro dock.", "info")
    else say("Not pinned: " .. tostring(how) .. ".", "warning") end
end

function RS:_renderBody()
    for i = 1, #self._rows do
        self._rows[i]:Hide(); self._rows[i]:SetParent(nil)
    end
    self._rows = {}
    self._checks = {}

    local child = self._child
    if not child then return end
    local y = -6

    -- Row state. While a row is open, addRow REMEMBERS the tallest member
    -- instead of advancing y -- every member draws at the same baseline, and y
    -- drops once by the tallest of them when the row closes. Outside a row this
    -- behaves exactly as it always did.
    local rowOpen, rowTopY, rowMaxH, rowLeftW, rowGap = false, 0, 0, 0, 12

    -- Consume `height` of page. Inside a row that means "this member is this
    -- tall"; outside it means "move the cursor down".
    local function advance(height)
        if rowOpen then
            if height > rowMaxH then rowMaxH = height end
        else
            y = y - height
        end
    end

    local function addRow(frame, height)
        self._rows[#self._rows + 1] = frame
        advance(rowOpen and height or (height + ROW_GAP))
    end

    local tab = self._activeTab
    if not tab then
        local msg = child:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(msg, 11, "text_dim")
        msg:SetPoint("TOPLEFT", child, "TOPLEFT", 10, y)
        msg:SetPoint("TOPRIGHT", child, "TOPRIGHT", -10, y)
        msg:SetJustifyH("LEFT")
        msg:SetWordWrap(true)
        local loaded = self:_workspaces(self._entry) ~= nil
        msg:SetText(loaded
            and "This rotation registered no settings."
            or "Load this rotation to see its settings.\n\nA rotation declares its own controls while it loads, so there is nothing to show until it has.")
        self._rows[#self._rows + 1] = msg
        self._setHeight(120)
        return
    end

    -- Column arithmetic needs a real width. During the very first layout pass
    -- the scroll child may not have one yet, so fall back to the width the tab
    -- strip assumes (see _buildTabs) rather than dividing by zero.
    local bodyW = child:GetWidth()
    if not bodyW or bodyW < 120 then bodyW = 420 end

    local els = tab.elements
    -- A tab that carries a talent tree (classic Build tab) shows ONLY the tree.
    local onlyTree = false
    for i = 1, #els do
        if els[i].type == "talenttree" then onlyTree = true break end
    end
    for i = 1, #els do
        local el = els[i]
        local t = el.type
        if onlyTree and t ~= "talenttree" then t = "__skip" end
        local saved = store(el, tab)

        -- `ey` is where THIS element draws. Inside a row every member draws at
        -- the row's baseline, so ey and y part company; outside a row they are
        -- the same value. Branches below must position against ey, never y.
        local ey = y
        local xL, xR = 12, -12

        -- ROW LAYOUT (gui.lua:1677). Two members side by side is the only shape
        -- this two-column body can express honestly, so that is the only shape
        -- it takes. A row of one, three or more DEGRADES TO STACKED -- which is
        -- what those elements already did, and is still every element on screen
        -- rather than a clever layout that drops some of them.
        local rm = el._row
        if type(rm) == "table" and rm.count == 2 and el._rowIndex then
            local content = bodyW - 24
            if el._rowIndex == 1 then
                rowOpen, rowTopY, rowMaxH = true, y, 0
                rowGap = (rm.options and tonumber(rm.options.gap)) or 12
                local frac = rowFraction(el, content - rowGap) or 0.5
                if frac < 0.15 then frac = 0.15 elseif frac > 0.85 then frac = 0.85 end
                rowLeftW = math.floor((content - rowGap) * frac)
                xR = -(12 + rowGap + (content - rowGap - rowLeftW))
            else
                ey = rowTopY
                xL = 12 + rowLeftW + rowGap
            end
        end

        -- Skip the first element when it is header text. A bundle may use it for
        -- its own title, which the page already shows beside the creator and version.
        local isOwnTitle = (i == 1 and t == "text" and el.header)
        if isOwnTitle then t = "__skip" end

        -- Hide instructions for the old settings window and its hidden Macros tab.
        --
        -- Matched on a SLASH-COMMAND token (a "/" immediately followed by a
        -- letter) in a text element that has no OnClick. That keeps the two
        -- "[Click to copy]" talent-import lines, which are the reason this tab
        -- exists, and will not eat a label like "HP % / Mana %" -- the space
        -- after the slash means it does not match.
        if t == "text" and not el.OnClick then
            local plain = tostring(el.text or el.name or "")
            if plain:find("/%a") then t = "__skip" end
        end

        if t == "checkbox" and type(el.var) == "string" then
            -- AA's own checkbox, not the legacy one (owner, 2026-07-30):
            -- these sit inside AA's window alongside AA's other panels, so they
            -- follow AA's theme -- 16px box, cyan fill, border_hover on hover.
            local cb = Theme:CreateCheckbox(child, "")
            cb:SetPoint("TOPLEFT", child, "TOPLEFT", xL, ey)
            cb:SetChecked(saved[el.var] and true or false)
            cb:OnChanged(function(on) commitValue(el, tab, on) end)
            -- Remembered so RS:_syncChecks can repaint it when the ROTATION
            -- changes the value behind it (see there).
            RS._checks[#RS._checks + 1] = { cb = cb, saved = saved, var = el.var, el = el, tab = tab }
            cb:HookScript("OnMouseUp", function(_, button)
                if button == "RightButton" then RS:_pinToDock(el, tab, saved) end
            end)

            -- Layout: [box]  gap  [icon] | [name]
            local icon, words = splitIcon(el.name or el.var)
            local anchor, GAP = cb, 12
            if icon then
                local ic = cb:CreateFontString(nil, "OVERLAY")
                ic:SetFont(Theme.FONT, 11, "")
                ic:SetPoint("LEFT", cb, "RIGHT", GAP, 0)
                ic:SetText(icon)
                anchor = ic

                local sep = cb:CreateTexture(nil, "ARTWORK")
                sep:SetColorTexture(c("divider"))
                sep:SetSize(1, 12)
                sep:SetPoint("LEFT", ic, "RIGHT", 6, 0)
                anchor = sep
            end
            cb._label:ClearAllPoints()
            cb._label:SetPoint("LEFT", anchor, "RIGHT", icon and 6 or GAP, 0)
            cb._label:SetJustifyH("LEFT")
            cb._label:SetText(words)

            if el.tooltip then W.AttachTooltip(cb, el.tooltip) end
            addRow(cb, 16)

        elseif t == "slider" and type(el.var) == "string" then
            local cur = saved[el.var]
            if type(cur) ~= "number" then cur = el.default or el.min or 0 end
            local sl = W.Slider(child, {
                label = el.text or el.name or el.var,
                min = el.min, max = el.max, step = el.step,
                value = cur,
                suffix = el.valueType or (el.percentage and "%") or "",
                tooltip = el.tooltip,
                onChange = function(v) commitValue(el, tab, v) end,
            })
            sl:SetPoint("TOPLEFT", child, "TOPLEFT", xL, ey)
            sl:SetPoint("TOPRIGHT", child, "TOPRIGHT", xR, ey)
            addRow(sl, 30)

        elseif t == "doubleSlider"
            and type(el.varMin) == "string" and type(el.varMax) == "string" then
            -- TWO-THUMB RANGE. Added 2026-09-21: this type was declared by
            -- rotation authors (gui.lua:1588) and rendered by the vendored engine
            -- window, but THIS renderer did not know it -- so on an AA settings
            -- page every DoubleSlider was a silent hole, logged by noteUnhandled
            -- and drawn as nothing. The comment at the bottom of this chain named
            -- doubleSlider as exactly that kind of gap.
            --
            -- Theme:CreateRangeSlider is AA's own two-thumb widget and is already
            -- proven on this client -- aa/scripts/fishing/panel.lua:215 uses it
            -- for the recast-delay range on classic_beta. It guarantees
            -- lo <= hi, so nothing here re-checks the ordering.
            local lo = saved[el.varMin]
            local hi = saved[el.varMax]
            if type(lo) ~= "number" then lo = el.defaultMin or el.min or 0 end
            if type(hi) ~= "number" then hi = el.defaultMax or el.max or 100 end
            local label = el.text or el.name or el.label or "Range"
            local lmin, lmax = el.min or 0, el.max or 100
            local sfx = el.valueType or (el.percentage and "%") or ""
            local function push(a, b)
                commitNamed(el, tab, el.varMin, a)
                commitNamed(el, tab, el.varMax, b)
            end

            if type(Theme.CreateRangeSlider) == "function" then
                local rs = Theme:CreateRangeSlider(child, label, lmin, lmax,
                    el.step or 1)
                rs:SetPoint("TOPLEFT", child, "TOPLEFT", xL, ey)
                rs:SetPoint("TOPRIGHT", child, "TOPRIGHT", xR, ey)
                -- Suffix the readout the way the single slider does, so a pair
                -- of percentage controls reads the same whichever kind it is.
                if sfx ~= "" then
                    rs:SetFormatter(function(a, b)
                        return ("%d%s \226\128\147 %d%s"):format(
                            math.floor(a + 0.5), sfx, math.floor(b + 0.5), sfx)
                    end)
                end
                rs:SetValues(lo, hi)
                rs:OnChanged(push)
                if el.tooltip then W.AttachTooltip(rs, el.tooltip) end
                addRow(rs, rs.GetHeight and rs:GetHeight() or 32)
            else
                -- OLD-LOADER FALLBACK, NOT DEAD CODE. aa/ui/theme.lua ships in
                -- the LOADER (tools/pack_engine.py LOADER_SET) while this file
                -- ships in the engine bundle, so a customer whose loader predates
                -- CreateRangeSlider would otherwise get "attempt to call a nil
                -- value" and lose the whole settings page. Two plain sliders,
                -- same two vars, same values -- until their loader self-updates.
                -- Same trade as UI.RangeSlider (aa/ui/script_widgets.lua:195).
                local curLo, curHi = lo, hi
                local slLo = W.Slider(child, {
                    label = label .. " (min)", min = lmin, max = lmax,
                    step = el.step, value = curLo, suffix = sfx,
                    tooltip = el.tooltip,
                    onChange = function(v)
                        curLo = v
                        if curLo > curHi then curHi = curLo end
                        push(curLo, curHi)
                    end,
                })
                slLo:SetPoint("TOPLEFT", child, "TOPLEFT", xL, ey)
                slLo:SetPoint("TOPRIGHT", child, "TOPRIGHT", xR, ey)
                addRow(slLo, 30)
                local slHi = W.Slider(child, {
                    label = label .. " (max)", min = lmin, max = lmax,
                    step = el.step, value = curHi, suffix = sfx,
                    tooltip = el.tooltip,
                    onChange = function(v)
                        curHi = v
                        if curHi < curLo then curLo = curHi end
                        push(curLo, curHi)
                    end,
                })
                -- Anchored to the first slider, NOT to `ey`: addRow has already
                -- advanced the layout cursor past it, so the captured `ey` is
                -- stale by one row and the two would be drawn on top of each
                -- other.
                slHi:SetPoint("TOPLEFT", slLo, "BOTTOMLEFT", 0, -4)
                slHi:SetPoint("TOPRIGHT", slLo, "BOTTOMRIGHT", 0, -4)
                addRow(slHi, 34)
            end

        elseif t == "dropdown" and type(el.var) == "string" then
            -- The header is part of THIS element's block, so it moves ey down
            -- and its 15px goes into the height handed to addRow. It used to
            -- move the shared y, which a row member must never do.
            local extra = 0
            if el.header and el.header ~= "" then
                local hdr = child:CreateFontString(nil, "OVERLAY")
                hdr:SetFont(Theme.FONT, 10, "")
                hdr:SetTextColor(c("text_secondary"))
                hdr:SetPoint("TOPLEFT", child, "TOPLEFT", xL, ey)
                hdr:SetJustifyH("LEFT")
                hdr:SetText(el.header)
                self._rows[#self._rows + 1] = hdr
                ey = ey - 15
                extra = 15
            end
            -- Their option key is `value`; ours is `key`.
            local opts = {}
            local src = el.options or {}
            for k = 1, #src do
                opts[k] = { key = src[k].value, label = src[k].label }
            end
            local dd = W.Dropdown(child, {
                options = opts,
                value = saved[el.var],
                onChange = function(v) commitValue(el, tab, v) end,
            })
            dd:SetPoint("TOPLEFT", child, "TOPLEFT", xL, ey)
            dd:SetPoint("TOPRIGHT", child, "TOPRIGHT", xR, ey)
            addRow(dd, 20 + extra)

        elseif t == "text" then
            -- A text element may carry an OnClick -- outlaw's two talent-import
            -- lines do, and they are the whole point of the Build tab. A
            -- FontString CANNOT take a click, so a clickable one is wrapped in
            -- a Button and the string parented to that. Rendering it as a bare
            -- FontString (as this did at first) leaves a line that says
            -- "[Click to copy]" and does nothing when clicked.
            local holder, fs
            local tbList, tbSpecId, tbChosen
            if el.OnClick then
                holder = CreateFrame("Button", nil, child)
                holder:SetPoint("TOPLEFT", child, "TOPLEFT", xL, ey)
                holder:SetPoint("TOPRIGHT", child, "TOPRIGHT", xR, ey)
                holder:RegisterForClicks("AnyUp")
                fs = holder:CreateFontString(nil, "OVERLAY")
                fs:SetAllPoints(holder)

                -- TALENT STRING OVERRIDE (owner 2026-08-17: "i also need updated
                -- talent strings ... the click to copy").
                --
                -- The string a rotation copies is a bare local inside its own
                -- gui.lua -- outlaw/gui.lua:27-28 -- and those files are VENDORED,
                -- so tools/vendor_rotation.py erases any edit on the next capture.
                -- That is why the strings go stale: there was nowhere to put a new
                -- one that survived.
                --
                -- aa/systems/talent_builds.lua is host-owned and does survive. If
                -- it carries an entry matching this line's label, we copy THAT
                -- instead of the vendored literal. The rotation's own OnClick is
                -- left untouched and still runs when there is no override, so this
                -- is inert until a string is actually added.
                local lineLabel = tostring(el.text or el.name or "")
                local overrideText
                pcall(function()
                    overrideText = AA.TalentBuilds and AA.TalentBuilds:For(lineLabel)
                end)

                -- MULTIPLE BUILDS (owner 2026-08-21: "if multiple, add a
                -- dropdown with aa theme and list what the talent strings are
                -- for"). ClassCodex gives 7-11 builds per spec -- PvP 3v3/2v2/
                -- RBG, Mythic+ and Raid, from two sources -- so one line can no
                -- longer stand for one string.
                --
                -- tbChosen is read INSIDE OnClick rather than captured, so the
                -- click always copies what the dropdown currently shows. Copying
                -- a stale selection is exactly the silent failure this whole
                -- feature exists to end.
                pcall(function()
                    if AA.TalentBuilds and AA.TalentBuilds.BuildsFor then
                        tbList, tbSpecId = AA.TalentBuilds:BuildsFor(lineLabel)
                        if tbList then tbChosen = AA.TalentBuilds:Chosen(tbSpecId) end
                    end
                end)

                if overrideText or tbList then
                    el = setmetatable({
                        OnClick = function()
                            local text = overrideText
                            if tbList and tbList[tbChosen] then
                                text = tbList[tbChosen].value or text
                            end
                            if not text or text == "" then return end

                            local LN = AA.Engine
                            local prot = LN and LN.protected
                            local copied = false
                            if prot and type(prot.CopyToClipboard) == "function" then
                                pcall(function()
                                    copied = prot.CopyToClipboard(text) and true or false
                                end)
                            end
                            local what = (tbList and tbList[tbChosen] and tbList[tbChosen].label)
                                or "talent build"
                            if copied then
                                AA.Log:Info("Talent Builds", "Copied %s.", what)
                                if LN and LN.alert then
                                    pcall(function()
                                        LN.alert("Copied: " .. what)
                                    end)
                                end
                            else
                                -- Never fail silently on a copy: the user clicks,
                                -- pastes, and gets whatever was already on the
                                -- clipboard. Say so instead.
                                AA.Log:Warn("Talent Builds",
                                    "Clipboard copy is unavailable (engine gate off?).")
                            end
                        end,
                    }, { __index = el })
                end
            else
                fs = child:CreateFontString(nil, "OVERLAY")
                fs:SetPoint("TOPLEFT", child, "TOPLEFT", xL, ey)
                fs:SetPoint("TOPRIGHT", child, "TOPRIGHT", xR, ey)
            end

            fs:SetFont(Theme.FONT, el.size or 11, el.header and "OUTLINE" or "")
            fs:SetJustifyH("LEFT")
            fs:SetWordWrap(true)
            fs:SetText(el.text or el.name or "")

            local baseR, baseG, baseB
            if el.header then
                baseR, baseG, baseB = c("gold")
            elseif el.OnClick then
                baseR, baseG, baseB = c("cyan")     -- reads as actionable
            else
                baseR, baseG, baseB = c("text_secondary")
            end
            fs:SetTextColor(baseR, baseG, baseB)

            local h = math.max(14, fs:GetStringHeight() + 2)
            if holder then
                holder:SetHeight(h)
                holder:SetScript("OnEnter", function() fs:SetTextColor(c("cyan_light")) end)
                holder:SetScript("OnLeave", function() fs:SetTextColor(baseR, baseG, baseB) end)
                holder:SetScript("OnClick", function()
                    local ok, err = pcall(el.OnClick)
                    if not ok then
                        AA.Log:Error("Rotation Settings", "Element OnClick failed: %s", tostring(err))
                    end
                end)
                if el.tooltip then W.AttachTooltip(holder, el.tooltip) end
            end

            -- The build picker sits directly under its copy line. Only drawn
            -- when there is genuinely a choice to make: with one build the line
            -- already says what it copies, and an empty-looking dropdown next to
            -- it would just be noise.
            --
            -- Theme:CreateDropdown, NOT W.Dropdown -- the owner asked for AA's
            -- own theme, and aa/ui/theme.lua is in pack_engine.py's LOADER_SET,
            -- so this control is already present on every installed client and
            -- needs no loader re-ship to use.
            local extraH = 0
            if holder and tbList and #tbList > 1 then
                local opts = {}
                for i = 1, #tbList do
                    opts[i] = { key = i, text = tbList[i].label or ("Build " .. i) }
                end
                local dd = Theme:CreateDropdown(child, 220, 18, { fontSize = 9 })
                dd:SetPoint("TOPLEFT", child, "TOPLEFT", xL, ey - h - 2)
                dd:SetPoint("TOPRIGHT", child, "TOPRIGHT", xR, ey - h - 2)
                dd:SetOptions(opts)
                dd:SetValue(tbChosen)
                dd:SetOnChange(function(key)
                    tbChosen = tonumber(key) or 1
                    pcall(function()
                        if AA.TalentBuilds and AA.TalentBuilds.SetChosen then
                            AA.TalentBuilds:SetChosen(tbSpecId, tbChosen)
                        end
                    end)
                end)
                self._rows[#self._rows + 1] = dd
                extraH = 22
            end

            -- Goes through addRow like everything else so a text element can
            -- sit in a row column without advancing the shared baseline.
            addRow(holder or fs, h + extraH)

        elseif t == "button" then
            local b = W.Button(child, el.text or el.name or "Button", 130, 20)
            b:SetPoint("TOPLEFT", child, "TOPLEFT", xL, ey)
            if el.OnClick then
                b:SetScript("OnClick", function() pcall(el.OnClick) end)
            end
            addRow(b, 20)

        elseif t == "separator" then
            -- gui.lua:1494 -- tab:Sep() appends type "separator", not "sep".
            -- The helper carries its own paddingTop/Bottom (gui.lua:1470-1471),
            -- so no ROW_GAP on top of it.
            advance(self:_renderSep(child, el, ey, xL, xR))

        elseif t == "spacer" then
            -- gui.lua:1482. Nothing to draw, but the gap it asks for is part of
            -- the author's layout, so it still costs height.
            advance(tonumber(el.height) or 20)

        elseif t == "input" and type(el.var) == "string" then
            advance(self:_renderInput(child, el, ey, saved, xL, xR, tab)
                + (rowOpen and 0 or ROW_GAP))

        elseif t == "list" then
            advance(self:_renderList(child, el, ey, xL, xR)
                + (rowOpen and 0 or ROW_GAP))

        elseif t == "talenttree" then
            -- Classic Build tab: the read-only talent tree, drawn inline by
            -- aa/ui/classic_talent_view.lua. ONE holder frame carries every
            -- piece of it, so tracking that one row in self._rows releases it all.
            local drawn = false
            pcall(function()
                local V = AA.ClassicTalentView
                if V and V.Embed then
                    local h, holder = V.Embed(child, xL, ey, bodyW - 24, el.classToken, el.builds)
                    if h and holder then
                        addRow(holder, h)
                        drawn = true
                    end
                end
            end)
            if not drawn then
                local fs = child:CreateFontString(nil, "OVERLAY")
                Theme:SetFont(fs, 11, "text_dim")
                fs:SetPoint("TOPLEFT", child, "TOPLEFT", xL, ey)
                fs:SetText("The talent tree is not available for this spec.")
                addRow(fs, 16)
            end

        elseif t ~= "__skip" then
            -- The gap catcher. Anything new an author reaches for -- a
            -- multiDropdown, a colour picker, a doubleSlider -- now shows up in
            -- the log viewer by name instead of as a hole in the page.
            noteUnhandled(t, tab.name)
        end

        -- Close the row on its last member. rowMaxH was fed by whichever
        -- members actually drew, so a row whose second element is skipped still
        -- leaves room for the first.
        if rowOpen and el._rowIndex and el._row and el._rowIndex >= el._row.count then
            rowOpen = false
            y = rowTopY - rowMaxH - ROW_GAP
        end
    end

    -- A row left open by the last element (count says 2, only one arrived)
    -- would otherwise never pay its height back and the page would scroll one
    -- row short.
    if rowOpen then
        rowOpen = false
        y = rowTopY - rowMaxH - ROW_GAP
    end

    self._setHeight(-y + 8)
    self._scroller:SetVerticalScroll(0)
end

AA.RotationSettings = RS
return RS
