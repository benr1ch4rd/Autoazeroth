-- aa/ui/settings_renderer.lua
-- Generic spec -> settings-rows renderer.
--
-- PORTED FROM V1 engine/gui/settings_renderer.lua (231 lines), essentially
-- unchanged. It renders a spec ARRAY into a two-column layout inside a
-- caller-supplied content frame, bound to an ACCESSOR rather than to any one
-- settings backend -- which is what let V1's Plugins panel and a downloaded
-- script's own settings page render identical UI from one implementation.
--
--   SettingsRenderer:Render(content, specs, contentW, accessor, logTag)
--
--   content   a frame to render into (normally the child of a scroll frame)
--   specs     { { type, key, label, default, min, max, step, options,
--                 optionsFn, numeric, maxLength, column, druidOnly, visibleIf,
--                 onClick } }
--   contentW  usable width, for the two-column split
--   accessor  duck-typed { Get = function(self, key), Set = function(self, key, v) }
--   logTag    string used for AA.Log:Warn when an action's onClick errors
--
--   returns   the total content height (pass straight to setHeight())
--
-- The gatherer already calls exactly this (aa/scripts/gatherer/script.lua:5159)
-- and has been waiting for it.
--
-- === WHAT CHANGED ON THE PORT ============================================
--
-- Only the widget namespace. V1's Theme and V2's Theme expose the same
-- constructors with the same contracts -- CreateCheckbox/SetChecked/OnChanged,
-- CreateSlider/SetValue/OnChanged, CreateInput (a raw EditBox, so SetNumeric
-- and SetMaxLetters are the native methods), CreateButton with :SetLabel and a
-- hand-made ._label, CreateDivider, SetFont -- so every branch below is V1's.
-- Verified against aa/ui/theme.lua before porting rather than assumed.
--
-- The "tree" branch needs AA.RotationFilter:CreateTreeDropdown, which V2 has
-- (aa/ui/rotation_filter.lua:243). Its degraded path is kept anyway: it is what
-- turns a stale loader into a visible warning instead of a dead selector.
local Host, AA = ...

local Theme = AA.Theme

local SettingsRenderer = {}

function SettingsRenderer:Render(content, specs, contentW, accessor, logTag)
    contentW = contentW or 360
    logTag = logTag or "Settings"

    if not (content and accessor and accessor.Get and accessor.Set) then
        AA.Log:Warn(logTag, "SettingsRenderer:Render called without a content frame or a Get/Set accessor.")
        return 0
    end

    local leftX = 12
    local midX = contentW / 2
    local rightX = midX + 4
    local leftEdgeX = midX - 8        -- right edge of the left column
    local rightEdgeX = contentW - 12  -- right edge of the right column

    local syL, syR = -4, -4

    -- Fail-safe class read for druidOnly specs (the gatherer's "Use Travel
    -- Form", which does not apply outside Druid). Defaults to TRUE (show), so
    -- an unreadable/secret class result never wrongly HIDES a real Druid's
    -- control -- only a positively-read non-Druid token flips it to false.
    local isDruidRenderer = true
    pcall(function()
        local _, classToken = UnitClass("player")
        classToken = AA.Unwrap and AA.Unwrap(classToken) or classToken
        if type(classToken) == "string" and classToken ~= "" then
            isDruidRenderer = (classToken == "DRUID")
        end
    end)

    -- GENERIC VISIBILITY PREDICATE. `spec.visibleIf` is a function returning
    -- false to hide the row. Added because druidOnly above is the same idea
    -- hard-coded for one class, and the Arena panel now needs "healer only"
    -- (aa/scripts/arena-pvp.lua) -- inventing a second bespoke flag per
    -- question does not scale.
    --
    -- SAME FAIL-OPEN POLARITY AS druidOnly, and for the same reason: the
    -- predicate is pcall'd and ONLY a clean `false` hides the row. A predicate
    -- that throws, or that reads a value the client has not resolved yet, must
    -- never be the thing that makes a real setting unfindable -- "where is this
    -- slider then? i dont see it on any gui?" (owner, 2026-08-13) is the bug
    -- this polarity exists to prevent.
    local function specVisible(spec)
        if type(spec.visibleIf) ~= "function" then return true end
        local ok, shown = pcall(spec.visibleIf)
        if not ok then
            AA.Log:Error(logTag, "Setting '%s': visibleIf raised an error (%s), showing it.",
                tostring(spec.key), tostring(shown))
            return true
        end
        return shown ~= false
    end

    for _, spec in ipairs(specs or {}) do
      if not specVisible(spec) then
        -- Hidden: no widget AND no layout advance, so the column offsets are
        -- untouched and nothing leaves a gap. Same handling as druidOnly.
      elseif spec.druidOnly and not isDruidRenderer then
        -- Confirmed non-Druid: skip entirely. No widget AND no layout advance,
        -- so the column offsets are untouched and nothing leaves a gap.
      else
        local col2 = (spec.column == 2)
        local x = col2 and rightX or leftX
        local edgeX = col2 and rightEdgeX or leftEdgeX
        local sy = col2 and syR or syL

        if spec.type == "header" then
            local hdr = content:CreateFontString(nil, "OVERLAY")
            Theme:SetFont(hdr, 12, "gold")
            hdr:SetPoint("TOPLEFT", content, "TOPLEFT", x, sy)
            hdr:SetText(spec.label)

            local hdrDiv = Theme:CreateDivider(content)
            hdrDiv:SetPoint("TOPLEFT", content, "TOPLEFT", x, sy - 14)
            hdrDiv:SetPoint("TOPRIGHT", content, "TOPLEFT", edgeX, sy - 14)

            sy = sy - 22

        else
            local value = accessor:Get(spec.key)
            if value == nil then value = spec.default end

            if spec.type == "checkbox" then
                local cb = Theme:CreateCheckbox(content, spec.label)
                cb:SetPoint("TOPLEFT", content, "TOPLEFT", x, sy)
                cb:SetChecked(value)
                cb:OnChanged(function(checked)
                    accessor:Set(spec.key, checked)
                end)
                sy = sy - 24

            elseif spec.type == "slider" then
                local sl = Theme:CreateSlider(content, spec.label, spec.min, spec.max, spec.step or 1)
                sl:SetPoint("TOPLEFT", content, "TOPLEFT", x, sy)
                sl:SetPoint("TOPRIGHT", content, "TOPLEFT", edgeX, sy)
                sl:SetValue(value)
                sl:OnChanged(function(v)
                    accessor:Set(spec.key, v)
                end)
                sy = sy - 40

            elseif spec.type == "input" then
                local lbl = content:CreateFontString(nil, "OVERLAY")
                Theme:SetFont(lbl, 10, "text_secondary")
                lbl:SetPoint("TOPLEFT", content, "TOPLEFT", x, sy)
                lbl:SetText(spec.label)

                -- numeric=true -> a compact digit-only box sized to the digit
                -- cap, stored as a NUMBER clamped to spec min/max. Plain text
                -- inputs keep the original full-width string behaviour.
                local numeric = spec.numeric and true or false
                local inpWidth
                if numeric then
                    local digits = tonumber(spec.maxLength) or 3
                    inpWidth = math.min(edgeX - x, math.max(44, 20 + digits * 14))
                else
                    inpWidth = math.max(60, (edgeX - x))
                end
                local inp = Theme:CreateInput(content, inpWidth, 22)
                inp:SetPoint("TOPLEFT", content, "TOPLEFT", x, sy - 14)
                if numeric then
                    inp:SetNumeric(true)
                    if type(spec.maxLength) == "number" then inp:SetMaxLetters(spec.maxLength) end
                end
                inp:SetText(tostring(value))

                local function commit(box)
                    if numeric then
                        local n = tonumber(box:GetText())
                        if n == nil then
                            -- blank or garbage: restore the stored value
                            box:SetText(tostring(accessor:Get(spec.key)))
                            return
                        end
                        if type(spec.min) == "number" and n < spec.min then n = spec.min end
                        if type(spec.max) == "number" and n > spec.max then n = spec.max end
                        box:SetText(tostring(n))
                        accessor:Set(spec.key, n)
                    else
                        accessor:Set(spec.key, box:GetText())
                    end
                end
                inp:SetScript("OnEnterPressed", function(box)
                    commit(box)
                    box:ClearFocus()
                end)
                inp:SetScript("OnEditFocusLost", commit)
                sy = sy - 40

            elseif spec.type == "dropdown" then
                local function labelFor(v)
                    return spec.label .. ": " .. tostring(v)
                end
                -- A stored value that is not one of the options -- stale, or a
                -- table written by a mis-declared spec -- would render as its
                -- raw tostring ("table: 0x..."). Fall back to a real option so
                -- the control is never garbage and one click always fixes it.
                local function isOption(v)
                    for _, o in ipairs(spec.options) do if o == v then return true end end
                    return false
                end
                if not isOption(value) then
                    value = spec.default
                    if not isOption(value) then value = spec.options[1] end
                end
                local btnWidth = math.max(60, (edgeX - x))
                local btn = Theme:CreateButton(content, labelFor(value), btnWidth, 20)
                btn:SetPoint("TOPLEFT", content, "TOPLEFT", x, sy)
                btn._label:SetFont(Theme.FONT, 9, "")
                btn:SetScript("OnClick", function()
                    local cur = accessor:Get(spec.key)
                    local idx = 1
                    for oi, opt in ipairs(spec.options) do
                        if opt == cur then
                            idx = oi
                            break
                        end
                    end
                    local nextOpt = spec.options[(idx % #spec.options) + 1]
                    btn:SetLabel(labelFor(nextOpt))
                    accessor:Set(spec.key, nextOpt)
                end)
                sy = sy - 26

            elseif spec.type == "tree" then
                -- Two-level tree dropdown (expandable groups + leaves).
                -- Options are dynamic via spec.optionsFn(); the selected key is
                -- persisted through the accessor.
                local RF = AA.RotationFilter
                local ddW = math.max(60, (edgeX - x))
                if RF and RF.CreateTreeDropdown then
                    local dd = RF:CreateTreeDropdown(content, ddW, 22)
                    dd:SetPoint("TOPLEFT", content, "TOPLEFT", x, sy)
                    local function refresh()
                        local opts = (spec.optionsFn and spec.optionsFn()) or spec.options or {}
                        dd:SetOptions(opts)
                        dd:SetValue(accessor:Get(spec.key) or spec.default)
                    end
                    refresh()
                    dd:SetOnChange(function(v) accessor:Set(spec.key, v) end)
                    -- Re-scan on open, so a route recorded mid-session appears
                    -- without a reload.
                    if spec.optionsFn then
                        dd:HookScript("OnClick", function()
                            if dd._popup and dd._popup:IsShown() then refresh() end
                        end)
                    end
                    sy = sy - 30
                else
                    -- Degraded: read-only label AND a warning, so a stuck
                    -- selector is never silent.
                    AA.Log:Warn(logTag,
                        "Setting '%s': the tree dropdown is unavailable (AA.RotationFilter:CreateTreeDropdown missing), showing it read-only.",
                        tostring(spec.key))
                    local fs = content:CreateFontString(nil, "OVERLAY")
                    fs:SetFont(Theme.FONT, 9, "")
                    fs:SetPoint("TOPLEFT", content, "TOPLEFT", x, sy)
                    fs:SetText(tostring(spec.label) .. ": " .. tostring(accessor:Get(spec.key) or spec.default))
                    fs:SetTextColor(0.7, 0.7, 0.7)
                    sy = sy - 20
                end

            elseif spec.type == "treecheck" then
                -- MULTI-SELECT tree: collapsible groups to any depth with a
                -- tick box on every leaf and a tri-state box on every group.
                -- This is NOT spec.type == "tree" above: that one is
                -- single-pick with no tick boxes at all, and its node shape is
                -- { group = }, not { text = }. Backed by UI.TreeCheckDropdown
                -- (Theme:CreateTreeCheckDropdown), the control the Fishing
                -- panel's Expansion > Zone > Swarm filter already uses.
                --
                -- The spec owns its own state rather than routing through the
                -- accessor, because one logical thing can appear under several
                -- parents (a herb grows in eleven zones) and the truth has to
                -- live in one place that every appearance is re-derived from:
                --   spec.optionsFn()  -> the tree
                --   spec.valuesFn()   -> { [leafKey] = bool }; MISSING = TICKED
                --   spec.onChange(changes, picker) -> apply, then the renderer
                --      re-pushes valuesFn() so every other appearance follows.
                local ddW = math.max(60, (edgeX - x))
                local picker
                -- AA.UI, resolved at render time, NOT a file-local: this file
                -- takes only (Host, AA) and AA.UI is published later by
                -- aa/ui/script_widgets.lua. Caching it at load would capture nil.
                local UIW = AA.UI
                if UIW and UIW.TreeCheckDropdown then
                    picker = UIW.TreeCheckDropdown(content, {
                        label = spec.label, width = ddW, height = 22,
                        visibleRows = spec.visibleRows or 14,
                        options = (spec.optionsFn and spec.optionsFn()) or spec.options or {},
                        values = (spec.valuesFn and spec.valuesFn()) or {},
                        tooltip = spec.tooltip,
                        onChange = function(changes)
                            if spec.onChange then
                                local okc, errc = pcall(spec.onChange, changes)
                                if not okc then
                                    AA.Log:Error(logTag, "Treecheck '%s' onChange error: %s",
                                        tostring(spec.key), tostring(errc))
                                end
                            end
                            if picker and spec.valuesFn then
                                pcall(function() picker:SetValues(spec.valuesFn()) end)
                            end
                        end,
                    })
                end
                if picker then
                    picker:ClearAllPoints()
                    picker:SetPoint("TOPLEFT", content, "TOPLEFT", x, sy)
                    sy = sy - 28
                else
                    -- Degraded LOUDLY. A filter that silently fails to render
                    -- looks like "there is nothing to filter".
                    AA.Log:Warn(logTag,
                        "Setting '%s': AA.UI.TreeCheckDropdown is unavailable, so the filter was not rendered.",
                        tostring(spec.key))
                    local fs = content:CreateFontString(nil, "OVERLAY")
                    fs:SetFont(Theme.FONT, 9, "")
                    fs:SetPoint("TOPLEFT", content, "TOPLEFT", x, sy)
                    fs:SetText(tostring(spec.label) .. ": picker unavailable on this build")
                    fs:SetTextColor(0.7, 0.7, 0.7)
                    sy = sy - 20
                end

            elseif spec.type == "action" then
                local btnWidth = math.max(60, (edgeX - x))
                local btn = Theme:CreateButton(content, spec.label, btnWidth, 20)
                btn:SetPoint("TOPLEFT", content, "TOPLEFT", x, sy)
                btn._label:SetFont(Theme.FONT, 9, "")
                btn:SetScript("OnClick", function()
                    local ok, err = pcall(spec.onClick)
                    if not ok then
                        AA.Log:Error(logTag, "Setting action '%s' error: %s", tostring(spec.key), tostring(err))
                    end
                end)
                sy = sy - 26
            end
        end

        if col2 then syR = sy else syL = sy end
      end
    end

    return math.max(-syL, -syR) + 8
end

AA.SettingsRenderer = SettingsRenderer
return SettingsRenderer
