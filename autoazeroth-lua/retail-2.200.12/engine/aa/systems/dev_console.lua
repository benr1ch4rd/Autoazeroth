-- Developer panel for in-process engine commands and diagnostic windows.
local _, AA = ...
local DevConsole = {}
local LOG = "DevConsole"

-- === THE COMMAND CATALOGUE ==============================================
--
-- Names are the raw argument strings the command modules match on, so they must
-- stay exactly as the modules expect (afk.lua:93 does `arg:lower() ~= "afk"`).
-- Only the LABEL is ours, and only the label is ever shown.
--
-- `dev` marks the ones the vendored help gated behind its developer flag
-- (cmds/help.lua:62). They are listed separately in the panel because they are
-- diagnostics, not features.
-- `flag` is the engine field that says whether it is RUNNING, so the panel can
-- colour the button. Read live every refresh -- these are toggled by the command
-- modules themselves and nothing notifies us.
--   TickProfiler / DrawProfiler / SpellProfiler / EventProfiler / TrackMana
--       plain booleans on the engine table.
--   Profiler.started    NOT a boolean: falsy when off, a GetTime() stamp when
--       running (cmds/profiler.lua:714-723). Truthiness is the test.
--   inspector           a window, not a flag; tracked by the handle captured
--       when it is created (see Run).
DevConsole.COMMANDS = {
    { cmd = "inspector",     label = "Inspector",        window = true,
      note = "Expression watch window -- evaluates Lua and refreshes it live." },
    { cmd = "profiler",      label = "Profiler",         flag = "Profiler.started",
      note = "Function-level timing across the engine." },
    { cmd = "profiler stacks", label = "Profiler + stacks", flag = "Profiler.stacksEnabled",
      note = "Same, with stack traces on each entry." },
    { cmd = "tickprofiler",  label = "Tick profiler",    flag = "TickProfiler",
      note = "Per-tick timing." },
    { cmd = "drawprofiler",  label = "Draw profiler",    flag = "DrawProfiler",
      note = "Timing for the draw callbacks." },
    { cmd = "spellprofiler", label = "Spell profiler",   flag = "SpellProfiler",
      note = "Timing for spell callbacks." },
    { cmd = "eventprofiler", label = "Event profiler",   flag = "EventProfiler",
      note = "Timing for event handlers." },
    { cmd = "track mana",    label = "Track mana",       flag = "TrackMana",
      note = "Mana tracking." },
}

-- Truthy when the entry's tool is currently running. Every read is pcall'd:
-- these fields live on the engine table, which is not guaranteed to be present
-- or plain, and a settings panel must never throw out of a refresh tick.
function DevConsole:IsRunning(entry)
    if type(entry) ~= "table" then return false end

    if entry.window then
        local f = self._windows and self._windows[entry.cmd]
        if not f then return false end
        local ok, shown = pcall(function() return f:IsShown() end)
        return (ok and shown) and true or false
    end

    local LN = AA.Engine
    if type(LN) ~= "table" or type(entry.flag) ~= "string" then return false end

    local head, tail = entry.flag:match("^(%w+)%.(%w+)$")
    local ok, v
    if head then
        ok, v = pcall(function()
            local t = LN[head]
            return type(t) == "table" and t[tail] or nil
        end)
    else
        ok, v = pcall(function() return LN[entry.flag] end)
    end
    return (ok and v) and true or false
end

-- === RESKINNING THE VENDORED WINDOWS ====================================
--
-- Owner: "the inspector window, can we use AA theme and not [the vendor's]".
-- REJECTED ONCE ALREADY: an earlier pass here changed only the font FACE and
-- the top-level backdrop colour, and left buttons, the checkbox, the close
-- button, the edit box, the scrollbar, the row frames, and every text colour
-- and size exactly as the vendor built them. "Verifying" that pass by reading
-- back the property it had just written was circular -- it never looked at
-- the widgets it hadn't touched. This revision touches all of them.
--
-- The window is built by a PORTED body, so it cannot be restyled at source
-- without breaking the byte-verify. Substituting the styling inputs was the
-- other option and mostly does not work: `AA.Engine._font` is captured at FILE
-- SCOPE, by VALUE, in both cmds/inspector.lua:54 and
-- interface/gui/widgets.lua:17 -- a later assignment to `AA.Engine._font` cannot
-- reach a local that already copied the old value. Font FACE therefore still
-- has to be fixed up per FontString, after creation (reskinRegions, below).
--
-- `AA.guiWidgets`, one file-scope capture down (cmds/inspector.lua:55,
-- `local guiWidgets = AA.guiWidgets`), is different: it is a TABLE
-- reference, not a value. Every button, checkbox, close button, edit box,
-- scrollbar and row background in the window is built by calling a function
-- OFF that table (guiWidgets.CreateTextButton, .CreateCheckbox, ...), looked
-- up on every call. Wrapping the functions on the table after engine load reaches
-- every one of those widgets without touching the ported file at all. See
-- DevConsole:WireGuiWidgets, further down.
--
-- `ui` (== AA.gui) is read per window too (inspector.lua:1559, :577), but
-- its color table is shared with every OTHER ported GUI file (list.lua,
-- macro.lua, gui.lua) that is not currently reachable through V2's stripped-
-- down UI surface -- rather than mutate a table with that much blast radius,
-- the widget factories below set colours directly on each widget they build.
--
-- The logo and the username watermark are stored on the frame by name
-- (interface/gui/widgets.lua:273, :280), so those are hidden directly rather
-- than guessed at from texture size.
--
-- reskinRegions/ReskinWindow (this pair) cover the FontStrings inspector.lua
-- creates INLINE -- the title, the column headers, the status line, the
-- placeholder, a row's expression/result text. They deliberately do NOT touch
-- Buttons, CheckButtons, Sliders or EditBoxes: those are fully owned by
-- WireGuiWidgets below, which sets colours their own OnEnter/OnLeave scripts
-- read (`self._bg`, `self._hoverBg`, ...) -- if reskinRegions repainted a
-- button's label too, it would race that script and the loser would flicker
-- back to whichever colour lost the next hover event.
local function styleFontString(fs)
    local Theme = AA.Theme
    if not Theme or not fs then return end
    local okType, t = pcall(function() return fs:GetObjectType() end)
    if not okType or t ~= "FontString" then return end
    local okText, text = pcall(function() return fs:GetText() end)
    text = (okText and type(text) == "string") and text or ""

    -- Static chrome text is identified by its fixed, known content (these
    -- labels never change); anything else -- the title, a row's expression,
    -- a row's result, the live status line -- falls through to text_primary.
    -- A row's result colour is semantic (red=error, green=true, ...) and is
    -- reasserted by the ported refresh tick every 0.10s regardless of what is
    -- written here, so a text_primary flash on it is invisible in practice.
    local colorName = "text_primary"
    if text == "On" or text == "Expression" or text == "Result"
        or text == "Action" or text == "" then
        colorName = "text_dim"
    elseif text == "Enter expression" then
        colorName = "text_dim"
    elseif text == "Inspector" or text == "Value" then
        colorName = "gold"
    end

    -- Keep the author's size and flags; only the FACE and COLOUR become ours,
    -- so a layout built around 9pt outlined headers still lines up.
    pcall(function()
        local _, size, flags = fs:GetFont()
        fs:SetFont(Theme.FONT, size or 10, flags or "")
        fs:SetTextColor(Theme.c(colorName))
    end)
end

local function reskinRegions(frame)
    -- Only plain Frames: see the note above about not racing a widget's own
    -- hover script for its label colour.
    local okType, t = pcall(function() return frame:GetObjectType() end)
    if not okType or t ~= "Frame" then return end
    local ok, regions = pcall(function() return { frame:GetRegions() } end)
    if not ok then return end
    for _, r in ipairs(regions) do
        styleFontString(r)
    end
end

function DevConsole:ReskinWindow(frame, depth)
    if not frame or (depth or 0) > 8 then return end
    local Theme = AA.Theme
    if not Theme then return end

    -- bg_deep, NOT bg_panel. bg_panel is {1,1,1,0.03} -- a 3% white OVERLAY that
    -- assumes an opaque dark base underneath it (theme.lua:54). A window has no
    -- such base, so using it here left the inspector almost fully transparent.
    -- bg_deep {0.04,0.055,0.09,0.95} is the window base AA's own frames use.
    -- gold_dim matches the edge on Theme:CreatePanel (theme.lua:222).
    if depth == nil or depth == 0 then
        pcall(function() frame:SetBackdropColor(Theme.c("bg_deep")) end)
        pcall(function() frame:SetBackdropBorderColor(Theme.c("gold_dim")) end)
    end

    pcall(function()
        if frame.backgroundLogo then frame.backgroundLogo:Hide() end
        if frame.backgroundUsername then frame.backgroundUsername:Hide() end
    end)

    reskinRegions(frame)

    local ok, kids = pcall(function() return { frame:GetChildren() } end)
    if ok then
        for _, kid in ipairs(kids) do
            self:ReskinWindow(kid, (depth or 0) + 1)
        end
    end
end

-- === WIDGET-LEVEL RESKINNING (buttons, checkbox, close button, edit box, ==
-- === scrollbar, row frames) ==============================================
--
-- These are exactly the items the owner listed as still-vendor. Every one of
-- them is built by a `guiWidgets.CreateXxx`/`StyleXxx` call
-- (interface/gui/widgets.lua), so DevConsole:WireGuiWidgets wraps each
-- function ON `AA.Engine.guiWidgets` -- the same table `inspector.lua`
-- captured a REFERENCE to at file scope, so the wrap is visible through that
-- reference without editing the ported file (see the big comment above).
--
-- Every wrapper calls the ORIGINAL first -- every click handler, size and
-- behaviour stays exactly as ported -- then paints AA colours on top of what
-- it built. Idempotent: guarded by a marker on the table itself, so the retry
-- ticker at the bottom of this file can call WireGuiWidgets every 3 seconds
-- when the engine loads.
--
-- TWO HOOK POINTS DO MOST OF THE WORK, BECAUSE OF *WHEN* THEY FIRE:
--
--   CreateTextButton, when called with label "X" and variant "danger" -- the
--   unique signature of a ROW'S DELETE BUTTON (cmds/inspector.lua:1428) --
--   is the LAST guiWidgets call CreateRow makes. By the time it fires, that
--   row's expression/result FontStrings (created inline, not via guiWidgets)
--   already exist as siblings, so this is also where those two get styled.
--   That makes it correct for rows added LATER via the "Add" button too, not
--   just the ones present when the window first opened -- nothing here is
--   time-limited the way a single deferred pass would be.
--
--   StyleScrollbar is the LAST guiWidgets call in BOTH window-builders
--   (CreateFrame for the main window, CreateViewer for a "view table"
--   popup -- inspector.lua:1940, :668). By the time it fires, that window's
--   header labels and title (and, for a popup, the value dump) all exist, so
--   walking up from the scrollbar to its top-level ancestor and running the
--   existing ReskinWindow on it catches the rest -- INCLUDING popups, which
--   DevConsole:Run below never sees (they are opened later, by a row's own
--   click handler, not by a slash dispatch, so they never appear in a
--   before/after top-level-frame diff).
local function topLevelAncestor(f)
    local depth = 0
    while f and depth < 20 do
        local ok, p = pcall(function() return f:GetParent() end)
        if not ok or not p or p == UIParent then return f end
        f = p
        depth = depth + 1
    end
    return f
end

-- Restyles the two loose FontStrings (expression, result) that live directly
-- on a row frame. Not reachable via reskinRegions/ReskinWindow's timed pass
-- because a row can be created long after that pass ran (the "Add" button).
local function styleRowFontStrings(rowFrame)
    local Theme = AA.Theme
    if not Theme or not rowFrame then return end
    local ok, regions = pcall(function() return { rowFrame:GetRegions() } end)
    if not ok then return end
    for _, r in ipairs(regions) do
        local okT, t = pcall(function() return r:GetObjectType() end)
        if okT and t == "FontString" then
            pcall(function()
                local _, size, flags = r:GetFont()
                r:SetFont(Theme.FONT, size or 10, flags or "")
                r:SetTextColor(Theme.c("text_primary"))
            end)
        end
    end
end

-- A dark, opaque tone for widgets that force full alpha regardless of what we
-- hand them (the vendor checkbox hardcodes alpha=1 in its own OnEnter/OnLeave
-- -- interface/gui/widgets.lua:537,540,509 -- reading only the RGB out of
-- `self._ctrlBg`). Theme.c("bg_panel") is NOT usable here: its RGB is white,
-- meant to be seen through a 3% alpha, and would paint the checkbox solid
-- white. Not a Theme.colors entry because nothing else needs this exact
-- tone -- it exists only to stand in for the vendor "control" concept where
-- opacity is forced, one shade lighter than Theme's bg_deep so it reads as a
-- distinct surface against the (now opaque) window body.
local CONTROL_TONE       = { 0.10, 0.13, 0.17 }
local CONTROL_TONE_HOVER = { 0.16, 0.20, 0.26 }

local WIDGETS_WRAPPED_MARK = "_aaReskinWrapped"

function DevConsole:WireGuiWidgets()
    local LN = AA.Engine
    local GW = type(LN) == "table" and LN.guiWidgets
    if type(GW) ~= "table" then return false end
    if GW[WIDGETS_WRAPPED_MARK] then return true end
    local Theme = AA.Theme
    if not Theme then return false end

    -- Close button: text "X", hardcoded white idle / black hover
    -- (interface/gui/widgets.lua:393,397,400) -- neither colour comes from a
    -- table, so both are just overwritten. Full SetScript replacement (not
    -- HookScript) is fine here: the vendor handler is two lines with no
    -- private state to preserve, unlike StyleEditBox below.
    local origCloseButton = GW.CreateWindowCloseButton
    if type(origCloseButton) == "function" then
        GW.CreateWindowCloseButton = function(parent, onClick)
            local btn = origCloseButton(parent, onClick)
            pcall(function()
                if btn.text then
                    local _, size, flags = btn.text:GetFont()
                    btn.text:SetFont(Theme.FONT, size or 14, flags or "")
                    btn.text:SetTextColor(Theme.c("text_dim"))
                end
                btn:SetScript("OnEnter", function(self)
                    if self.text then self.text:SetTextColor(Theme.c("red")) end
                end)
                btn:SetScript("OnLeave", function(self)
                    if self.text then self.text:SetTextColor(Theme.c("text_dim")) end
                end)
            end)
            return btn
        end
    end

    -- Text buttons (Add, Run, and each row's run/view, edit, delete). The
    -- vendor picks a hardcoded palette per variant (getButtonVariantPalette,
    -- widgets.lua:164) -- none of it is table-sourced, so it cannot be
    -- reached by patching a shared colour table either; every button gets
    -- explicit AA colours here. `btn._bg`/`_hoverBg`/`_text` are OVERWRITTEN
    -- rather than left alone: the vendor's own OnEnter/OnLeave READ those
    -- fields on every hover (widgets.lua:473-480), so overwriting them is
    -- what keeps our colours live through hover/press, not a one-off paint.
    local origTextButton = GW.CreateTextButton
    if type(origTextButton) == "function" then
        GW.CreateTextButton = function(ui, parent, label, width, height, textColor)
            local btn = origTextButton(ui, parent, label, width, height, textColor)
            pcall(function()
                local colorName = "cyan" -- gold accent -- "info" and the default
                if textColor == "danger" then colorName = "red"
                elseif textColor == "success" then colorName = "green"
                elseif textColor == "warning" then colorName = "yellow"
                end
                local r, g, b = Theme.c(colorName)
                btn._bg = { r, g, b, 0.18 }
                btn._hoverBg = { r, g, b, 0.38 }
                btn._text = { 1, 1, 1 }
                btn:SetBackdropColor(unpack(btn._bg))
                btn:SetBackdropBorderColor(r, g, b, 0.6)
                if btn.text then
                    local _, size, flags = btn.text:GetFont()
                    btn.text:SetFont(Theme.FONT, size or 10, flags or "")
                    btn.text:SetTextColor(1, 1, 1, 1)
                end
            end)
            -- Row delete button ("X"/"danger") -- see the header comment
            -- above: this is the last guiWidgets call CreateRow makes.
            if label == "X" and textColor == "danger" then
                pcall(function() styleRowFontStrings(parent) end)
            end
            return btn
        end
    end

    -- Checkbox: background is forced opaque by the vendor
    -- (widgets.lua:509,537,540 all hardcode alpha=1), so CONTROL_TONE is used
    -- rather than a translucent Theme colour. `_ctrlBg`/`_hoverBg` are the
    -- fields the vendor's own OnEnter/OnLeave read (widgets.lua:536-541), so
    -- overwriting them keeps AA's colours live through hover the same way
    -- the button fields do above. Border alpha 0.06 matches Theme's OWN
    -- checkbox border exactly (theme.lua CreateCheckbox).
    local origCheckbox = GW.CreateCheckbox
    if type(origCheckbox) == "function" then
        GW.CreateCheckbox = function(ui, parent, onToggle)
            local checkbox = origCheckbox(ui, parent, onToggle)
            pcall(function()
                checkbox._ctrlBg = { CONTROL_TONE[1], CONTROL_TONE[2], CONTROL_TONE[3] }
                checkbox._hoverBg = { CONTROL_TONE_HOVER[1], CONTROL_TONE_HOVER[2], CONTROL_TONE_HOVER[3] }
                checkbox:SetBackdropColor(checkbox._ctrlBg[1], checkbox._ctrlBg[2], checkbox._ctrlBg[3], 1)
                checkbox:SetBackdropBorderColor(Theme.c("border"))
                if checkbox.checkmark then
                    checkbox.checkmark:SetColorTexture(Theme.c("gold"))
                end
            end)
            return checkbox
        end
    end

    -- Edit box. StyleEditBox wires the hover/focus colour swap through
    -- WireHoverFocusBackdrop (widgets.lua:191), whose normal/hover tables are
    -- closure-local to that call -- there is no field to overwrite the way
    -- there is for buttons/checkbox. It DOES use real HookScript though
    -- (widgets.lua:26-29 prefers frame:HookScript when available, and an
    -- EditBox has one), and HookScript handlers fire in REGISTRATION ORDER
    -- after the base handler -- so hooking the same four events again here,
    -- AFTER calling the original, makes ours run second and win. Same trick
    -- theme.lua's SetLabel-not-SetText note describes for a themed button.
    --
    -- Background uses Theme.c("bg_panel") AS-IS, alpha and all (0.03) --
    -- unlike the checkbox, the vendor does NOT force alpha=1 here (bgAlpha
    -- is threaded through from the caller's opts, widgets.lua:315-319), so
    -- this reproduces Theme:CreateInput's own look exactly: a near-invisible
    -- fill over the (now opaque) window body, with the border doing the
    -- work. Border swaps border/cyan on focus, matching Theme:CreateInput's
    -- own OnEditFocusGained/Lost (theme.lua CreateInput) exactly.
    local origStyleEditBox = GW.StyleEditBox
    if type(origStyleEditBox) == "function" then
        GW.StyleEditBox = function(ui, editBox, opts)
            local already = editBox._aaStyledEditBox
            local result = origStyleEditBox(ui, editBox, opts)
            if already then return result end -- vendor no-ops on a restyle; so do we
            pcall(function()
                local function applyFill()
                    editBox:SetBackdropColor(Theme.c("bg_panel"))
                end
                local function applyNormalBorder()
                    editBox:SetBackdropBorderColor(Theme.c("border"))
                end
                local function applyFocusBorder()
                    editBox:SetBackdropBorderColor(Theme.c("cyan"))
                end
                applyFill()
                applyNormalBorder()
                editBox:HookScript("OnEnter", applyFill)
                editBox:HookScript("OnLeave", applyFill)
                editBox:HookScript("OnEditFocusGained", applyFocusBorder)
                editBox:HookScript("OnEditFocusLost", applyNormalBorder)

                local _, size, flags = editBox:GetFont()
                editBox:SetFont(Theme.FONT, size or 11, flags or "")
                editBox:SetTextColor(Theme.c("text_primary"))

                -- The placeholder ("Enter expression") is a FontString region
                -- OF the edit box (inspector.lua:1636), so it is reachable
                -- here even though EditBox is not a "Frame" and reskinRegions
                -- skips it (see the note above styleFontString).
                local okR, regions = pcall(function() return { editBox:GetRegions() } end)
                if okR then
                    for _, r in ipairs(regions) do
                        local okT, t = pcall(function() return r:GetObjectType() end)
                        if okT and t == "FontString" then
                            local _, phSize, phFlags = r:GetFont()
                            r:SetFont(Theme.FONT, phSize or 10, phFlags or "")
                            r:SetTextColor(Theme.c("text_dim"))
                        end
                    end
                end
            end)
            return result
        end
    end

    -- Scrollbar (main window and each viewer popup). StyleScrollbar disables
    -- the backdrop entirely (widgets.lua:611, `SetBackdrop(nil)`), so only
    -- the thumb is visibly paintable -- gold, matching Theme's own scrollbar
    -- thumb colour (theme.lua CreateScrollFrame uses c("cyan") too).
    --
    -- This is also the "last call in this window" hook described in the
    -- header comment above: after painting the thumb, it walks up to the
    -- top-level frame and runs the existing ReskinWindow on it, which is
    -- what reaches a popup's title/backdrop/border without DevConsole:Run
    -- ever having seen that frame get created.
    local origStyleScrollbar = GW.StyleScrollbar
    if type(origStyleScrollbar) == "function" then
        GW.StyleScrollbar = function(ui, scrollbar, opts)
            local result = origStyleScrollbar(ui, scrollbar, opts)
            pcall(function()
                local thumb = scrollbar.GetThumbTexture and scrollbar:GetThumbTexture()
                if thumb then thumb:SetVertexColor(Theme.c("gold")) end
                if scrollbar.Thumb then scrollbar.Thumb:SetVertexColor(Theme.c("gold")) end
            end)
            pcall(function()
                local top = topLevelAncestor(scrollbar)
                if top then DevConsole:ReskinWindow(top, 0) end
            end)
            return result
        end
    end

    -- Row background. StyleRowFrame always disables hover
    -- (widgets.lua:592-594, `opts.hover = false`), so unlike the checkbox and
    -- buttons there is no live OnEnter/OnLeave to fight -- setting the
    -- backdrop colour once, directly, is permanent. bg_panel is correct here
    -- (not CONTROL_TONE): rows sit on the now-opaque bg_deep window, which is
    -- exactly the dark base bg_panel's 3% white overlay is designed to sit on.
    local origStyleRowFrame = GW.StyleRowFrame
    if type(origStyleRowFrame) == "function" then
        GW.StyleRowFrame = function(ui, frame, opts)
            local result = origStyleRowFrame(ui, frame, opts)
            pcall(function()
                frame:SetBackdropColor(Theme.c("bg_panel"))
                frame:SetBackdropBorderColor(Theme.c("border"))
            end)
            return result
        end
    end

    -- Background logo/username watermark: hidden at the source instead of
    -- guessed at from the frame later (ReskinWindow still does this too, as
    -- a belt-and-suspenders for windows built before this wrapper installed).
    local origBackgroundLogo = GW.CreateBackgroundLogo
    if type(origBackgroundLogo) == "function" then
        GW.CreateBackgroundLogo = function(parent, size, alpha)
            local logo, username = origBackgroundLogo(parent, size, alpha)
            pcall(function()
                if logo then logo:Hide() end
                if username then username:Hide() end
            end)
            return logo, username
        end
    end

    GW[WIDGETS_WRAPPED_MARK] = true
    AA.Log:Debug(LOG, "guiWidgets factories reskinned to AA theme")
    return true
end

-- Top-level frames, so a window created by a command can be spotted by diff.
--
-- === WHY THIS IS NOT AN EnumerateFrames WALK ==============================
--
-- It was one, and it tripped Blizzard's "script ran too long" watchdog twice in
-- one session -- both times mid-walk inside Blizzard's own frame tree (the
-- second landed on WorldMapFrame's children). MEASURED live 2026-08-25:
--
--   UIParent:GetChildren()      474 frames, 0.10 ms
--   EnumerateFrames() walk      DID NOT FINISH -- a BARE walk, with no pcall
--                               and no closure at all, still hit the watchdog
--
-- EnumerateFrames visits EVERY frame the client has: the whole Blizzard UI plus
-- every addon's. The old body then allocated a fresh closure AND ran a pcall
-- PER FRAME, and Run() calls this TWICE per command (before and after). At this
-- client's frame count that could not fit in the watchdog budget, so the
-- theming diff took the console down with it.
--
-- UIParent:GetChildren() IS the top-level set. The walk existed only to keep
-- frames whose parent == UIParent, and "a frame whose parent is UIParent" is
-- the definition of a UIParent child -- so this is the same answer in one call
-- with no per-frame allocation. A frame parented to something else (or to
-- nothing) was missed by the old filter too, so nothing regresses.
local function topLevelSet()
    local set = {}
    -- ONE pcall around the whole thing rather than one per frame. That was the
    -- expensive part, and it bought nothing: GetChildren either answers or it
    -- does not, and the only cost of an empty answer is a new window that goes
    -- unthemed for this run.
    pcall(function()
        local kids = { UIParent:GetChildren() }
        for i = 1, #kids do
            set[kids[i]] = true
        end
    end)
    return set
end

-- Runs a command through the engine's own dispatcher -- the same list the
-- removed slash command fed, so behaviour is identical to typing it.
function DevConsole:Run(cmd)
    if type(cmd) ~= "string" or cmd == "" then return false, "no command" end
    local LN = AA.Engine
    if type(LN) ~= "table" then return false, "engine not loaded" end

    local dispatch
    local okF = pcall(function() dispatch = LN.DispatchCommand end)
    if not okF or type(dispatch) ~= "function" then
        return false, "dispatcher unavailable -- is the engine loaded?"
    end

    local before = topLevelSet()

    local ok, err = pcall(dispatch, cmd)
    if not ok then
        AA.Log:Warn(LOG, "Command '%s' errored: %s", cmd, tostring(err))
        return false, tostring(err)
    end

    -- Any window the command just put up gets our theme. Deferred one frame:
    -- the inspector builds its children during creation, and reskinning before
    -- they exist would miss every one of them.
    local after = topLevelSet()
    local fresh = {}
    for f in pairs(after) do
        if not before[f] then fresh[#fresh + 1] = f end
    end
    if #fresh > 0 then
        -- Remembered so the button can show whether the window is up. Only the
        -- FIRST creation is captured: these windows are built once and then
        -- shown/hidden, so a later toggle produces no new frame.
        self._windows = self._windows or {}
        if not self._windows[cmd] then self._windows[cmd] = fresh[1] end

        if C_Timer and C_Timer.After then
            C_Timer.After(0, function()
                for _, f in ipairs(fresh) do DevConsole:ReskinWindow(f, 0) end
            end)
        end
        self._reskinned = (self._reskinned or 0) + #fresh
    end

    AA.Log:Info(LOG, "Ran '%s'", cmd)
    return true
end

-- True when the engine's developer flag is set. The command modules check this
-- themselves and refuse when false, so the panel greys out rather than lying.
function DevConsole:DevEnabled()
    local LN = AA.Engine
    if type(LN) ~= "table" then return false end
    local ok, v = pcall(function() return LN.__dev end)
    return (ok and v) and true or false
end

AA.DevConsole = DevConsole

-- Some loading paths publish widget factories after the login or engine event.
local function wireWidgets()
    DevConsole:WireGuiWidgets()
end

wireWidgets()
if AA.Events then
    AA.Events:On("LOGIN_SUCCESS", wireWidgets)
    AA.Events:On("AA_ENGINE_LOADED", wireWidgets)
end
if C_Timer and C_Timer.NewTicker then
    C_Timer.NewTicker(3, wireWidgets)
end

return DevConsole
