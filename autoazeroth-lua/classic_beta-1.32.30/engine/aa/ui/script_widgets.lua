-- aa/ui/script_widgets.lua
-- AA.UI -- the SANCTIONED widget vocabulary for script authors.
--
-- Owner instruction (2026-08-01): "all scripts should create a new main nav
-- button (similar to how gatherer does), this is where script creators can
-- provide settings to the user. they will only be able to follow our GUI
-- format and theme, so something like AA.Checkbox, AA.Slider, etc etc?"
--
-- This is that surface. It is a FROZEN AUTHOR CONTRACT in the same sense
-- AA.API:RegisterScript is: a published script is written against these names
-- and these argument shapes, so they may be added to but never renamed or
-- re-shaped.
--
-- === NAMESPACE: AA.UI.Checkbox, WITH AA.Checkbox AS AN ALIAS =============
--
-- The owner wrote the BARE form (AA.Checkbox). Both are published, and they are
-- the same function object -- AA.Checkbox == AA.UI.Checkbox is true, so either
-- spelling works and neither can drift from the other.
--
-- AA.UI.* is documented as the canonical one for a reason worth stating rather
-- than deciding silently: _G.AA is the WHOLE engine table -- AA.Config,
-- AA.Flight, AA.Navigation, AA.Threat, AA.Combat and every future system live
-- there. Putting eight generic nouns (Button, Input, Label, Divider...)
-- directly alongside them means the next system called AA.Panel or AA.Text
-- silently overwrites a widget every published script depends on. A namespace
-- costs authors three characters and makes that collision impossible. The bare
-- aliases exist because the owner asked for them and because they read well in
-- a short script; the namespace exists so they keep working in a year.
--
-- === WHY THESE ARE WRAPPERS, NOT WIDGETS =================================
--
-- Every constructor here delegates to AA.Theme -- ALL of them, since
-- 2026-09-07; the two dropdowns were the last exception and they are Theme's
-- now too. The only thing still taken from AA.Widgets is AttachTooltip, which
-- is the engine's single tooltip implementation and is already AA-themed
-- inside that file. NOTHING here draws a texture or picks a colour of its own. That is deliberate: the Theme is the single source of
-- truth for how AA looks, and a second implementation of a checkbox is a
-- second thing to keep in sync that will drift the first time the theme
-- changes. What this layer adds is a stable NAME, an options-table calling
-- convention that can gain fields without breaking callers, and a boundary an
-- author cannot reach around to draw something off-theme.
--
-- === THE GAP THAT USED TO BE HERE, AND IS CLOSED =========================
--
-- Script panels use Theme:CreateDropdown, the same control as travel.lua,
-- lists_widget.lua, lists_editor.lua and settings.lua.
--
--   AA.UI.Dropdown  is Theme:CreateDropdown. Same look as every other AA
--                   control on the page, and it carries Theme's SetOptions /
--                   SetValue / GetValue / SelectedOption / SetOnChange, plus a
--                   `disabled` row state.
--
--   AA.UI.CheckDropdown
--                   is Theme:CreateCheckDropdown -- the MULTI-SELECT shape of
--                   the same control. UI.Dropdown is single-value by
--                   construction; this one is a set of independent ticks
--                   behind one button. Added 2026-09-07 for the World Quests
--                   reward filter, and published here rather than living in
--                   that panel so the next page that needs "pick any of these
--                   five" has one.
--
--   AA.UI.Cycle     is the alternative for very short option lists: a button
--                   that advances through the options on each click. This is
--                   exactly what AA.SettingsRenderer renders for a "dropdown"
--                   spec, so a declarative panel and a hand-built one look the
--                   same. It is now a LAYOUT choice, not a theming workaround.
--
-- AA.Widgets.Dropdown still exists and is still legacy -- it is the
-- vendored look, and aa/ui/rotation_settings.lua's engine settings page is its
-- one remaining caller. Nothing in AA.UI reaches for it any more.
--
-- === THE SURFACE, IN ONE PLACE ===========================================
--
--   Text        AA.UI.Heading, AA.UI.Label, AA.UI.Divider
--   Controls    AA.UI.Checkbox, AA.UI.Slider, AA.UI.RangeSlider, AA.UI.Button,
--               AA.UI.Input, AA.UI.Dropdown, AA.UI.CheckDropdown,
--               AA.UI.TreeCheckDropdown, AA.UI.Cycle, AA.UI.Icon
--   Containers  AA.UI.ScrollFrame, AA.UI.Panel
--   Palette     AA.UI.Color
--   Declarative AA.UI.RenderSettings, AA.UI.ConfigAccessor
--
-- Icon and Color were added 2026-08-21 to close a MEASURED gap, not a
-- speculative one: docs/script-authoring.md tells authors not to reach past
-- AA.UI, and six shipped script panels reached for AA.Theme anyway --
-- arena-pvp.lua, battlegrounds-pvp.lua, delves/panel.lua, fishing/panel.lua,
-- gatherer/script.lua and petbattle/panel.lua. Every one of those reaches was
-- for a colour tuple, a font, or a texture, and there was no AA.UI spelling for
-- any of them. petbattle/panel.lua even documented the exception at the top of
-- its file and then took it anyway. The rule was right; the vocabulary was
-- short two words.
--
-- === CALLING CONVENTION ==================================================
--
-- Every constructor is (parent, opts) and returns the frame. Anchoring is the
-- CALLER's job -- these do not position themselves, because only the caller
-- knows its own layout. Common opts:
--
--   label     the visible text
--   value     the initial value
--   width     explicit width (else the caller anchors both edges)
--   tooltip   hover text
--   onChange  function(newValue) -- called on every user change, never on the
--             programmatic SetValue/SetChecked used to seed the control
--
-- A note on onChange that authors get wrong: it fires from the USER's click.
-- Seeding a control from saved config must not re-fire it, so the setters
-- below are silent by construction (that is Theme's behaviour, not something
-- added here) -- see Theme:CreateCheckbox's SetChecked, which does not call
-- _onChanged.
local Host, AA = ...

local Theme = AA.Theme

local UI = {}

-- === A SCRIPT'S COLOUR NAME MUST NOT BE ABLE TO KILL A TAB ===============
--
-- Reported three times now, and the third one is what moved the guard here:
--
--   2026-09-2x  aa/ui/panels/stats.lua:378   -- fixed there, and nowhere else
--   2026-09-27  aa/scripts/grinding.lua:139  -- same key, same crash
--   2026-09-28  grinding.lua again, from a client whose AA.Theme was the
--               ENGINE's, not ours: the trace runs
--               script_widgets.lua:153 -> SetFont -> _autoazerothV2.nn:16957 ->
--               unpack(nil) at :16830, with name="text" in the locals.
--
-- THE GUARD WAS IN THE WRONG THEME. aa/ui/theme.lua's c() already falls back on
-- an unknown name, but that only helps when AA.Theme IS ours. The engine ships
-- its own Theme, and this file binds whatever AA.Theme happens to be at load --
-- so on any build or load order where the engine's wins, an unknown colour
-- unpacks nil and takes the WHOLE TAB's Create down with it. A wrong colour is
-- cosmetic; a blank page is not.
--
-- So it is checked HERE, in the vocabulary every published script is written
-- against, where it cannot depend on which Theme answered. There is no palette
-- to consult -- AA.Theme.colors is the only one and may not be ours -- so this
-- asks the palette when it can see one and passes the name through untouched
-- when it cannot. Passing through is right: this exists to stop a KNOWN-bad
-- name reaching SetFont, not to second-guess a palette it cannot read.
local SAFE_COLOR = "text_secondary"
local warnedColor = {}

local function safeColor(name)
    if name == nil then return nil end
    if type(name) ~= "string" then name = tostring(name) end
    local pal = Theme and Theme.colors
    if type(pal) ~= "table" then return name end
    if pal[name] then return name end
    if not warnedColor[name] then
        warnedColor[name] = true
        AA.Log:Warn("ScriptUI", "Unknown colour %q, using %s. The palette has "
            .. "text_primary / text_secondary / text_dim, gold, green, red, cyan.",
            name, SAFE_COLOR)
    end
    -- Only if the fallback is itself real; otherwise hand back the original and
    -- let the Theme decide, rather than swapping one missing key for another.
    return pal[SAFE_COLOR] and SAFE_COLOR or name
end

-- Tooltip attach, shared by every constructor that takes `tooltip`. Uses
-- AA.Widgets.AttachTooltip -- the only tooltip implementation in the engine.
local function attachTooltip(frame, text)
    if not text or text == "" then return end
    if AA.Widgets and AA.Widgets.AttachTooltip then
        pcall(AA.Widgets.AttachTooltip, frame, text)
    end
end

-- === TEXT ================================================================

-- A section heading. Gold, 12pt -- the same treatment every AA panel header
-- and every AA.SettingsRenderer "header" spec uses, so a hand-built page and a
-- declarative one are indistinguishable.
function UI.Heading(parent, opts)
    opts = opts or {}
    local fs = parent:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(fs, opts.size or 12, safeColor(opts.color) or "gold")
    fs:SetJustifyH(opts.justify or "LEFT")
    fs:SetText(opts.label or opts.text or "")
    return fs
end

-- Ordinary body text. Wraps by default: an author writing an explanation
-- should not have to discover SetWordWrap to stop it running off the panel.
function UI.Label(parent, opts)
    opts = opts or {}
    local fs = parent:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(fs, opts.size or 11, safeColor(opts.color) or "text_secondary")
    fs:SetJustifyH(opts.justify or "LEFT")
    fs:SetWordWrap(opts.wrap ~= false)
    if opts.width then fs:SetWidth(opts.width) end
    fs:SetText(opts.label or opts.text or "")
    return fs
end

-- A horizontal rule. Anchor BOTH edges (TOPLEFT and TOPRIGHT) or it has no
-- width -- it is a texture, not a frame.
function UI.Divider(parent)
    return Theme:CreateDivider(parent)
end

-- === CONTROLS ============================================================

function UI.Checkbox(parent, opts)
    opts = opts or {}
    local cb = Theme:CreateCheckbox(parent, opts.label or "")
    cb:SetChecked(opts.value and true or false)
    if opts.onChange then cb:OnChanged(opts.onChange) end
    if opts.disabled then cb:Disable() end
    attachTooltip(cb, opts.tooltip)
    return cb
end

function UI.Slider(parent, opts)
    opts = opts or {}
    local sl = Theme:CreateSlider(parent, opts.label or "",
        opts.min or 0, opts.max or 100, opts.step or 1)
    if opts.width then sl:SetWidth(opts.width) end
    sl:SetValue(opts.value or opts.min or 0)
    if opts.onChange then sl:OnChanged(opts.onChange) end
    attachTooltip(sl, opts.tooltip)
    return sl
end

-- A low/high RANGE on one track (Theme:CreateRangeSlider): two thumbs, the span
-- between them filled amber. opts: label, min, max, step, low, high,
-- onChange(lo, hi), format(lo, hi) -> readout string, tooltip, width, disabled.
-- The widget guarantees lo <= hi, so onChange never has to re-check.
--
-- OLD-LOADER FALLBACK, NOT DEAD CODE: aa/ui/theme.lua ships in the LOADER
-- (tools/pack_engine.py LOADER_SET) while this file ships in the engine bundle.
-- A customer whose loader predates CreateRangeSlider would otherwise throw
-- "attempt to call a nil value" and lose the whole panel. They get two plain
-- Theme sliders instead -- same values, same onChange, same lo <= hi rule --
-- until their loader self-updates. The fallback is TALLER (two rows), so size
-- the next row from the returned widget's GetHeight(), not a constant.
function UI.RangeSlider(parent, opts)
    opts = opts or {}
    local lo0 = opts.low or opts.min or 0
    local hi0 = opts.high or opts.max or 100

    if type(Theme.CreateRangeSlider) == "function" then
        local rs = Theme:CreateRangeSlider(parent, opts.label or "",
            opts.min or 0, opts.max or 100, opts.step or 1)
        if opts.width then rs:SetWidth(opts.width) end
        if opts.format then rs:SetFormatter(opts.format) end
        rs:SetValues(lo0, hi0)
        if opts.onChange then rs:OnChanged(opts.onChange) end
        if opts.disabled then rs:SetEnabled(false) end
        attachTooltip(rs, opts.tooltip)
        return rs
    end

    local box = CreateFrame("Frame", nil, parent)
    box:SetHeight(68)
    if opts.width then box:SetWidth(opts.width) end
    local base = opts.label or ""
    local sLo = Theme:CreateSlider(box, base .. " (min)", opts.min or 0, opts.max or 100, opts.step or 1)
    local sHi = Theme:CreateSlider(box, base .. " (max)", opts.min or 0, opts.max or 100, opts.step or 1)
    sLo:SetPoint("TOPLEFT", box, "TOPLEFT", 0, 0)
    sLo:SetPoint("RIGHT", box, "RIGHT", 0, 0)
    sHi:SetPoint("TOPLEFT", box, "TOPLEFT", 0, -36)
    sHi:SetPoint("RIGHT", box, "RIGHT", 0, 0)
    sLo:SetValue(lo0)
    sHi:SetValue(hi0)
    local busy = false
    local function fire()
        if busy then return end
        local lo, hi = sLo:GetValue(), sHi:GetValue()
        if opts.onChange then opts.onChange(lo, hi) end
    end
    sLo:OnChanged(function(v)
        if not busy and v > sHi:GetValue() then busy = true; sHi:SetValue(v); busy = false end
        fire()
    end)
    sHi:OnChanged(function(v)
        if not busy and v < sLo:GetValue() then busy = true; sLo:SetValue(v); busy = false end
        fire()
    end)
    function box:GetValues() return sLo:GetValue(), sHi:GetValue() end
    function box:SetValues(lo, hi) busy = true; sLo:SetValue(lo); sHi:SetValue(hi); busy = false end
    function box:SetEnabled(on) sLo:SetEnabled(on); sHi:SetEnabled(on) end
    if opts.disabled then box:SetEnabled(false) end
    attachTooltip(box, opts.tooltip)
    return box
end

-- opts.color is a Theme colour NAME ("green", "red", "gold", ...) and gives a
-- solid fill; omit it for the default ghost button. opts.onClick is called with
-- no arguments and is pcall'd, so an author's error cannot take the panel down
-- with it.
function UI.Button(parent, opts)
    opts = opts or {}
    local btn = Theme:CreateButton(parent, opts.label or "", opts.width or 100, opts.height or 20)
    if opts.fontSize then btn._label:SetFont(Theme.FONT, opts.fontSize, "") end
    if opts.color then btn:SetColor(safeColor(opts.color)) end
    if opts.selected ~= nil then btn:SetSelected(opts.selected) end
    if opts.onClick then
        btn:SetScript("OnClick", function()
            local ok, err = pcall(opts.onClick)
            if not ok then
                AA.Log:Error("ScriptUI", "Button '%s' onClick error: %s",
                    tostring(opts.label), tostring(err))
            end
        end)
    end
    if opts.disabled then btn:Disable() end
    attachTooltip(btn, opts.tooltip)
    return btn
end

-- Text or number entry. numeric=true makes it digit-only and delivers a NUMBER
-- to onChange, clamped to opts.min/opts.max; otherwise onChange gets a string.
--
-- Commits on Enter AND on focus loss, both, because a user who clicks away
-- from a box expects the value to stick and losing it silently is the single
-- most annoying thing a settings page can do.
function UI.Input(parent, opts)
    opts = opts or {}
    local numeric = opts.numeric and true or false
    local box = Theme:CreateInput(parent, opts.width or 120, opts.height or 22)
    if numeric then
        box:SetNumeric(true)
        if type(opts.maxLength) == "number" then box:SetMaxLetters(opts.maxLength) end
    elseif type(opts.maxLength) == "number" then
        box:SetMaxLetters(opts.maxLength)
    end
    box:SetText(tostring(opts.value ~= nil and opts.value or ""))

    local last = opts.value
    local function commit(self)
        local v
        if numeric then
            v = tonumber(self:GetText())
            if v == nil then
                -- Blank or garbage: put the last good value back rather than
                -- storing nil.
                self:SetText(tostring(last ~= nil and last or ""))
                return
            end
            if type(opts.min) == "number" and v < opts.min then v = opts.min end
            if type(opts.max) == "number" and v > opts.max then v = opts.max end
            self:SetText(tostring(v))
        else
            v = self:GetText()
        end
        if v == last then return end
        last = v
        if opts.onChange then
            local ok, err = pcall(opts.onChange, v)
            if not ok then
                AA.Log:Error("ScriptUI", "Input '%s' onChange error: %s",
                    tostring(opts.label), tostring(err))
            end
        end
    end
    box:SetScript("OnEnterPressed", function(self) commit(self); self:ClearFocus() end)
    box:SetScript("OnEditFocusLost", commit)
    box:SetScript("OnEscapePressed", function(self)
        self:SetText(tostring(last ~= nil and last or ""))
        self:ClearFocus()
    end)
    attachTooltip(box, opts.tooltip)
    return box
end

-- The AA.UI option shape spells the visible string `label`; Theme:CreateDropdown
-- spells it `text`, and a plain array of bare values is also in use (UI.Cycle
-- has always accepted one). This normalises all three into Theme's shape.
--
-- COPIES rather than mutating in place: the caller's option table is often a
-- module-level constant (world-quests' REWARD_FILTER_OPTIONS) and writing a
-- `text` field into it would leak this layer's spelling back out. Every other
-- field is carried across, so Theme's `color` and `disabled` still work and a
-- panel's own payload (map id, coordinates) survives to SelectedOption().
local function normalizeOptions(list)
    local out = {}
    if type(list) ~= "table" then return out end
    for i = 1, #list do
        local o = list[i]
        if type(o) == "table" then
            local copy = {}
            for k, v in pairs(o) do copy[k] = v end
            copy.text = o.text or o.label or tostring(o.key)
            out[i] = copy
        else
            -- Bare value: it is both the stored key and the shown label.
            out[i] = { key = o, text = tostring(o) }
        end
    end
    return out
end

-- Popup option list. opts.options is { { key = <stored value>, label = <shown> }, ... }
-- (or the { key =, text = } spelling, or a plain array -- see normalizeOptions).
--
-- Use Theme:CreateDropdown so script panels match the other AA panels.
--
-- The returned control keeps AA.Widgets.Dropdown's SetValue/GetValue pair AND
-- gains Theme's SetOptions / SetOnChange / SelectedOption, so a panel that
-- repopulates its list no longer has to reach past AA.UI for it.
function UI.Dropdown(parent, opts)
    opts = opts or {}
    local dd = Theme:CreateDropdown(parent, opts.width or 160, opts.height or 20, {
        rowHeight   = opts.rowHeight,
        fontSize    = opts.fontSize,
        placeholder = opts.placeholder,
        icon        = opts.icon,
    })

    -- SetOptions is wrapped, not just called once at construction: a panel that
    -- repopulates the list later (world-quests' zone picker) hands in the SAME
    -- `label` shape, and an unwrapped Theme setter would render every row blank.
    local themeSetOptions = dd.SetOptions
    function dd:SetOptions(list)
        return themeSetOptions(self, normalizeOptions(list))
    end
    dd:SetOptions(opts.options)
    if opts.value ~= nil then dd:SetValue(opts.value) end

    if opts.onChange then
        -- pcall'd exactly like UI.Button's, so an author's error cannot take
        -- the panel down with it. Theme calls _onChange raw.
        dd:SetOnChange(function(key)
            local ok, err = pcall(opts.onChange, key)
            if not ok then
                AA.Log:Error("ScriptUI", "Dropdown '%s' onChange error: %s",
                    tostring(opts.label), tostring(err))
            end
        end)
    end

    attachTooltip(dd, opts.tooltip)
    return dd
end

-- MULTI-SELECT popup list: one button that opens a list of independently
-- CHECKABLE rows and summarises the ticked count ("Rewards: 3 of 5").
--
-- opts.options is the same { { key =, label = }, ... } UI.Dropdown takes.
-- opts.values is { [key] = true/false }; a MISSING key reads as TICKED, so a
-- control seeded from config keys that default true shows them on.
-- opts.onChange is function(key, checked, values) and fires on USER clicks
-- only -- SetValues/SetChecked are silent, like every other setter here.
-- Methods: SetOptions, SetValues, SetChecked, IsChecked, GetValues (a copy).
--
-- WHERE THE DRAWING LIVES, and why it is not in this file. Every constructor
-- in here delegates -- see the header's "these are wrappers, not widgets". The
-- control itself is Theme:CreateCheckDropdown, built next to
-- Theme:CreateDropdown out of the same primitives, because that is the only way
-- it can be pixel-identical beside the single-select dropdown a panel will put
-- it next to.
--
-- IT WAS IN aa/ui/widgets.lua FOR ONE DAY AND THAT WAS THE BUG. Built there
-- 2026-09-07 next to AA.Widgets.Dropdown -- correct reasoning, wrong neighbour:
-- widgets.lua is the engine's vendored look, so the control inherited the engine's
-- palette and shipped into the World Quests panel visibly off-theme, which is
-- what the owner noticed. Matching the dropdown beside it was always the rule;
-- the dropdown beside it is now Theme's.
--
-- Returns NIL only if the Theme is somehow unavailable. There is no degraded
-- stand-in on purpose (UI.Cycle is single-value, which is the exact thing this
-- control exists because Dropdown already is), and inventing one would silently
-- give the caller a control with different semantics. A caller must handle nil
-- -- the same contract UI.Icon already has for an unusable parent.
function UI.CheckDropdown(parent, opts)
    opts = opts or {}
    if not (Theme and Theme.CreateCheckDropdown) then
        AA.Log:Warn("ScriptUI", "AA.UI.CheckDropdown unavailable (AA.Theme not loaded).")
        return nil
    end
    local dd = Theme:CreateCheckDropdown(parent, opts.width or 160, opts.height or 20, {
        options   = normalizeOptions(opts.options),
        values    = opts.values,
        label     = opts.label,
        allLabel  = opts.allLabel,
        noneLabel = opts.noneLabel,
        rowHeight = opts.rowHeight,
        fontSize  = opts.fontSize,
    })

    -- Same wrap-and-normalise as UI.Dropdown: a later SetOptions arrives in the
    -- AA.UI `label` spelling and must not render as blank rows.
    local themeSetOptions = dd.SetOptions
    function dd:SetOptions(list)
        return themeSetOptions(self, normalizeOptions(list))
    end

    -- Passed straight through, NOT wrapped in another pcall the way
    -- UI.Dropdown's is: Theme:CreateCheckDropdown already pcalls this handler
    -- at the click site (a throw there would leave the popup stuck open), so a
    -- second wrapper would only add a frame to the traceback.
    if opts.onChange then dd:SetOnChange(opts.onChange) end

    attachTooltip(dd, opts.tooltip)
    return dd
end

-- Multi-select over a TREE (Theme:CreateTreeCheckDropdown): collapsible groups,
-- a tick per leaf, a tri-state box per group that toggles everything under it.
-- opts: options (tree: groups { text=, children= }, leaves { key=, text= }),
-- values ({ [leafKey] = bool }, missing = ticked), label, width, height,
-- visibleRows, onChange(changes, values) where `changes` holds every leaf the
-- click flipped, tooltip. Returns SetOptions / SetValues / GetValues.
--
-- OLD-LOADER FALLBACK: theme.lua is LOADER_SET; this file is not. Without the
-- tree constructor the tree is flattened into a plain CheckDropdown whose rows
-- read "Group / Sub / Leaf" -- same keys, same values, and onChange still gets
-- the `changes` table shape, so the caller never branches.
function UI.TreeCheckDropdown(parent, opts)
    opts = opts or {}
    if not Theme then
        AA.Log:Warn("ScriptUI", "AA.UI.TreeCheckDropdown unavailable (AA.Theme not loaded).")
        return nil
    end
    if type(Theme.CreateTreeCheckDropdown) == "function" then
        local dd = Theme:CreateTreeCheckDropdown(parent, opts.width or 160, opts.height or 20, {
            options     = opts.options,
            values      = opts.values,
            label       = opts.label,
            visibleRows = opts.visibleRows,
            rowHeight   = opts.rowHeight,
            fontSize    = opts.fontSize,
            onChange    = opts.onChange,
        })
        attachTooltip(dd, opts.tooltip)
        return dd
    end

    local function flat(nodes, path, out)
        for _, node in ipairs(nodes or {}) do
            if node.children then
                flat(node.children, (path ~= "" and (path .. " / ") or "") .. tostring(node.text), out)
            elseif node.key ~= nil then
                out[#out + 1] = { key = node.key,
                    text = (path ~= "" and (path .. " / ") or "") .. tostring(node.text or node.key) }
            end
        end
        return out
    end
    local dd = Theme:CreateCheckDropdown(parent, opts.width or 160, opts.height or 20, {
        options = flat(opts.options, "", {}),
        values = opts.values,
        label = opts.label,
        rowHeight = opts.rowHeight,
        fontSize = opts.fontSize,
    })
    local themeSetOptions = dd.SetOptions
    function dd:SetOptions(tree) return themeSetOptions(self, flat(tree, "", {})) end
    if opts.onChange then
        dd:SetOnChange(function(key, checked, values)
            opts.onChange({ [key] = checked }, values)
        end)
    end
    attachTooltip(dd, opts.tooltip)
    return dd
end

-- Theme-styled picker: a button that advances through opts.options on each
-- click and shows "label: value". Identical to what AA.SettingsRenderer draws
-- for a "dropdown" spec, so the two never look different on one page.
--
-- opts.options may be a plain array of values, or the { key=, label= } form
-- UI.Dropdown takes -- both, so an author can swap between the two controls
-- without rewriting the data.
function UI.Cycle(parent, opts)
    opts = opts or {}
    local src = opts.options or {}
    local keys, labels = {}, {}
    for i = 1, #src do
        local o = src[i]
        if type(o) == "table" then
            keys[i] = o.key
            labels[i] = tostring(o.label or o.key)
        else
            keys[i] = o
            labels[i] = tostring(o)
        end
    end

    local idx = 1
    for i = 1, #keys do
        if keys[i] == opts.value then idx = i break end
    end

    local function text()
        local shown = labels[idx] or ""
        if opts.label and opts.label ~= "" then
            return opts.label .. ": " .. shown
        end
        return shown
    end

    local btn = Theme:CreateButton(parent, text(), opts.width or 140, opts.height or 20)
    btn._label:SetFont(Theme.FONT, opts.fontSize or 9, "")
    btn:SetScript("OnClick", function()
        if #keys == 0 then return end
        idx = (idx % #keys) + 1
        btn:SetLabel(text())
        if opts.onChange then
            local ok, err = pcall(opts.onChange, keys[idx])
            if not ok then
                AA.Log:Error("ScriptUI", "Cycle '%s' onChange error: %s",
                    tostring(opts.label), tostring(err))
            end
        end
    end)
    -- Programmatic set, no onChange -- same silent-seed rule as every other
    -- control here.
    function btn:SetValue(v)
        for i = 1, #keys do
            if keys[i] == v then idx = i break end
        end
        btn:SetLabel(text())
    end
    function btn:GetValue() return keys[idx] end
    attachTooltip(btn, opts.tooltip)
    return btn
end

-- === ICONS ===============================================================
--
-- AA.UI had NO texture primitive at all, which is why every panel that wanted
-- to show a spell/pet/item icon fell straight out of the vocabulary and
-- hand-rolled CreateFrame + CreateTexture. aa/scripts/petbattle/panel.lua
-- carried exactly that as a documented exception in its own header ("AA.UI has
-- no texture or icon primitive... if AA.UI ever grows an icon widget, that
-- block should move onto it") -- its team preview draws a pet icon plus a
-- six-slot ability strip per row. That is the concrete case this closes.
--
-- IT IS ALWAYS A FRAME, NEVER A BARE TEXTURE. A Texture cannot take OnEnter or
-- OnClick -- the same lesson aa/ui/panels/rotations.lua records, where the
-- clickable row had to be a real mouse-enabled frame and the icon/FontString
-- drawn on it could not carry the click. So an icon that might ever want a
-- tooltip or a click has to own a frame, and handing back a texture in the
-- plain case and a frame in the interactive one is how a caller ends up calling
-- SetScript on something that does not have it. ONE shape: a Frame, or a Button
-- when opts.onClick is given. The texture itself is at frame.texture.
--
--   opts.texture       fileID or texture path
--   opts.atlas         atlas name (instead of texture)
--   opts.size          square size in px (default 16); or width/height
--   opts.trim          false to keep the file's own edges (default: trimmed)
--   opts.desaturated   grey it out
--   opts.layer         draw layer (default "ARTWORK")
--   opts.tooltip       hover body text; opts.tooltipTitle for a bold first line
--   opts.onClick       makes it a Button -- see above for why that matters
--
-- Methods: SetIcon(textureOrFileID), SetAtlas(name), SetDesaturated(bool),
-- SetVertexColor(r,g,b,a), SetTooltip(text[, title]).
--
-- MOUSE IS OFF until something needs it (a tooltip or a click). An icon sitting
-- on a clickable row must not swallow the row's click -- that is precisely how
-- rotations.lua's rows are built, where the star/heart/Load children take
-- clicks on purpose and the plain row icon does not.

-- Blizzard icon art carries a border baked into the file; cropping to the
-- middle 84% is the trim every icon in this tree already uses (rotations.lua's
-- row icon, petbattle's team preview) so a new one cannot read differently.
local ICON_TRIM_LO, ICON_TRIM_HI = 0.08, 0.92

-- Hover text is wired LAZILY and reads a field rather than a captured string,
-- because AA.Widgets.AttachTooltip closes over the text it is handed and an
-- icon pool repaints: petbattle's ability strip is six frames built once and
-- re-filled on every refresh, each with a different spell name on it. A
-- captured string would show the first pet's abilities forever.
local function ensureIconTooltip(frame)
    if frame._tipHooked then return end
    frame._tipHooked = true
    frame:EnableMouse(true)
    frame:SetScript("OnEnter", function(self)
        if not self._tooltip or self._tooltip == "" then return end
        if AA.Widgets and AA.Widgets.ShowTooltip then
            AA.Widgets.ShowTooltip(self, self._tooltip, { title = self._tooltipTitle })
        end
    end)
    frame:SetScript("OnLeave", function()
        if AA.Widgets and AA.Widgets.HideTooltip then AA.Widgets.HideTooltip() end
    end)
end

function UI.Icon(parent, opts)
    opts = opts or {}
    -- Returns nil rather than rendering something broken: CreateFrame with a
    -- non-frame parent throws, and a throw inside Panel:Create leaves a tab
    -- registered with nothing in it. A warning and a missing icon is the
    -- recoverable half of that trade.
    if type(parent) ~= "table" or type(parent.CreateTexture) ~= "function" then
        AA.Log:Warn("ScriptUI", "AA.UI.Icon: the parent cannot hold a texture, nothing created.")
        return nil
    end

    local frame = CreateFrame(opts.onClick and "Button" or "Frame", nil, parent)
    frame:SetSize(opts.width or opts.size or 16, opts.height or opts.size or 16)
    -- A plain icon must be mouse-TRANSPARENT (see the "mouse is off" note
    -- above), but a Button whose mouse is disabled never fires OnClick at all --
    -- it would look wired and do nothing, which is the exact failure this
    -- codebase keeps paying for. So only the non-clickable case is turned off.
    frame:EnableMouse(opts.onClick and true or false)

    local tex = frame:CreateTexture(nil, opts.layer or "ARTWORK")
    tex:SetAllPoints()
    frame.texture = tex
    frame._trim = opts.trim ~= false

    -- Re-applied on every SetIcon, not once at build: SetAtlas installs the
    -- atlas's own texcoords, so an icon that showed an atlas and then a file
    -- texture would otherwise keep the atlas crop and draw the wrong art.
    function frame:SetIcon(t)
        if t == nil then self.texture:SetTexture(nil) return end
        self.texture:SetTexture(t)
        if self._trim then
            self.texture:SetTexCoord(ICON_TRIM_LO, ICON_TRIM_HI, ICON_TRIM_LO, ICON_TRIM_HI)
        end
    end

    -- No trim here on purpose -- an atlas is already a sub-rectangle of a
    -- sheet, and cropping it again shows 84% of the wrong thing.
    function frame:SetAtlas(name)
        if name == nil then return end
        self.texture:SetAtlas(name)
    end

    -- pcall'd because petbattle/panel.lua pcall'd every one of its own
    -- SetDesaturated calls -- greying an icon is cosmetic and must never be the
    -- thing that takes a panel down.
    function frame:SetDesaturated(on)
        pcall(function() self.texture:SetDesaturated(on and true or false) end)
    end

    function frame:SetVertexColor(r, g, b, a)
        self.texture:SetVertexColor(r, g, b, a)
    end

    function frame:SetTooltip(text, title)
        self._tooltip, self._tooltipTitle = text, title
        if text and text ~= "" then ensureIconTooltip(self) end
    end

    if opts.atlas then frame:SetAtlas(opts.atlas) end
    if opts.texture then frame:SetIcon(opts.texture) end
    if opts.desaturated then frame:SetDesaturated(true) end
    if opts.tooltip then frame:SetTooltip(opts.tooltip, opts.tooltipTitle) end

    -- pcall'd exactly like UI.Button's, so an author's error cannot take the
    -- panel down with it.
    if opts.onClick then
        frame:SetScript("OnClick", function()
            local ok, err = pcall(opts.onClick)
            if not ok then
                AA.Log:Error("ScriptUI", "Icon onClick error: %s", tostring(err))
            end
        end)
    end

    return frame
end

-- === PALETTE =============================================================
--
-- AA.UI.Color(name) -> r, g, b, a
--
-- The read-only half of AA.Theme.colors, and the other reason panels were
-- importing an engine internal. arena-pvp.lua:896 and battlegrounds-pvp.lua:360
-- each reached for AA.Theme to make ONE call -- c("text_dim"), to grey a status
-- line that has gone back to idle. That is a whole engine table taken as a
-- dependency in order to get four numbers.
--
-- SCALARS, NOT THE TABLE, deliberately: Theme.colors holds LIVE tables --
-- Theme:SetWindowOpacity writes bg_deep[4] in place while the user drags the
-- Settings > Interface slider -- so handing back the table hands out a mutable
-- engine palette. Four returned numbers cannot be written back, and reading
-- them fresh on each call still picks up the current opacity.
--
-- Names: gold, gold_dim, gold_glow, cyan, cyan_light, cyan_dark, cyan_bg,
-- cyan_glow (the cyan* keys are INTENTIONAL ALIASES of gold* -- see theme.lua),
-- text_primary, text_secondary, text_dim, green, red, yellow, bg_deep,
-- bg_panel, border, border_hover, divider.
--
-- An unknown name warns and falls back to text_primary. This is the one spot
-- where the file's "return nil rather than render something broken" rule is the
-- wrong trade: nil would turn a caller's fs:SetTextColor(AA.UI.Color("typo"))
-- into a throw inside Panel:Create, and a script panel that throws in Create
-- leaves a registered tab with no contents. A legible-but-wrong colour plus a
-- log line is recoverable; a dead tab is not.
function UI.Color(name)
    local palette = Theme and Theme.colors
    local col = palette and palette[name]
    if type(col) ~= "table" then
        AA.Log:Warn("ScriptUI", "AA.UI.Color: unknown colour '%s', using text_primary.",
            tostring(name))
        col = palette and palette.text_primary
        if type(col) ~= "table" then return 1, 1, 1, 1 end
    end
    return col[1], col[2], col[3], col[4] or 1
end

-- === CONTAINERS ==========================================================

-- A scrolling body. Returns scroller, content, setHeight -- pass setHeight the
-- total height your content used, or the scrollbar will not know how far to
-- go. This is the same three-value contract every AA panel already uses.
function UI.ScrollFrame(parent)
    return Theme:CreateScrollFrame(parent)
end

-- A bordered sub-panel, for grouping controls inside a page.
function UI.Panel(parent, name)
    return Theme:CreatePanel(parent, name)
end

-- === DECLARATIVE ESCAPE HATCH ============================================
--
-- An author with a plain list of settings should not hand-build any of the
-- above. This renders a spec array (the shape documented in
-- aa/ui/settings_renderer.lua) into a two-column page and returns the height,
-- which is what the Gatherer's own panel does.
function UI.RenderSettings(content, specs, contentW, accessor, logTag)
    if not AA.SettingsRenderer then
        AA.Log:Warn("ScriptUI", "AA.SettingsRenderer is unavailable, nothing rendered.")
        return 0
    end
    return AA.SettingsRenderer:Render(content, specs, contentW, accessor, logTag)
end

-- A ready-made accessor over AA.Config for a spec array, namespaced per
-- script so two scripts cannot collide on a key. Get falls back to the spec's
-- own `default` when unset, so defaults are never written into the profile and
-- a later change to a default is picked up rather than shadowed.
function UI.ConfigAccessor(namespace, specs)
    local prefix = tostring(namespace) .. "."
    specs = specs or {}
    return {
        Get = function(_, key)
            local v = AA.Config:Get(prefix .. key)
            if v ~= nil then return v end
            for i = 1, #specs do
                if specs[i].key == key then return specs[i].default end
            end
            return nil
        end,
        Set = function(_, key, value)
            AA.Config:Set(prefix .. key, value)
        end,
    }
end

AA.UI = UI

-- The bare aliases the owner named. SAME FUNCTION OBJECTS, so the two
-- spellings can never diverge. Listed explicitly rather than copied in a loop
-- so that what lands on the engine table is visible here in one place.
AA.Heading   = UI.Heading
AA.Label     = UI.Label
AA.Divider   = UI.Divider
AA.Checkbox  = UI.Checkbox
AA.Slider    = UI.Slider
AA.Button    = UI.Button
AA.Input     = UI.Input
AA.Dropdown  = UI.Dropdown
AA.Cycle     = UI.Cycle
-- NO bare AA.Icon / AA.Color. The owner named the nine above; these two were
-- added later, and "Icon"/"Color" are exactly the generic nouns the namespace
-- note at the top of this file exists to keep off the engine table. AA.UI.Icon
-- and AA.UI.Color are the only spellings, so a future AA.Color system cannot
-- silently overwrite a widget every published script depends on.

return UI
