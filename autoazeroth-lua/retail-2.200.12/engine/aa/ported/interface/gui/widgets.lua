-- PORTED TO AA -- aa/ported/interface/gui/widgets.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/interface/gui/widgets.lua.
--
-- The body is the vendored one with ONE mechanical change: the second vararg is
-- named `AA`, not the vendor's name (2.145.0, owner: "can we flip all to local
-- unlocker, AA"). That is a LOCAL PARAMETER rename and nothing else -- proven
-- rather than asserted, because renaming a local cannot change stripped bytecode
-- and `luac -s` output is byte-identical before and after.
--
-- Nothing else is rewritten, deliberately. A perfect port is behaviour-identical
-- by definition, so every further deviation would be a regression and never an
-- improvement. What changed is ownership -- this file is AA's now, maintained
-- here, and no longer replaced by the next vendor drop.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.
--
-- Re-prove with: python tools/port_module.py --bytecode <ref-before-your-change>

local unlocker, AA = ...

local font = AA._font

local CreateFrame = CreateFrame
local BackdropTemplateMixin = BackdropTemplateMixin
local Mixin = Mixin
local unpack = unpack

AA.guiWidgets = AA.guiWidgets or {}

local function hookScript(frame, scriptName, fn)
    if frame.HookScript then
        frame:HookScript(scriptName, fn)
        return
    end

    local existing = frame:GetScript(scriptName)
    if existing then
        frame:SetScript(scriptName, function(...)
            existing(...)
            fn(...)
        end)
    else
        frame:SetScript(scriptName, fn)
    end
end

local privateTooltip

local function getPrivateTooltip()
    if privateTooltip then
        return privateTooltip
    end

    privateTooltip = CreateFrame("Frame", nil, UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    privateTooltip:SetFrameStrata("TOOLTIP")
    if BackdropTemplateMixin then
        Mixin(privateTooltip, BackdropTemplateMixin)
    end
    privateTooltip.title = privateTooltip:CreateFontString(nil, "OVERLAY")
    privateTooltip.title:SetFont(font, 11, "")
    privateTooltip.title:SetPoint("TOPLEFT", privateTooltip, "TOPLEFT", 8, -7)
    privateTooltip.title:SetJustifyH("LEFT")
    privateTooltip.title:SetTextColor(1, 1, 1, 1)

    privateTooltip.body = privateTooltip:CreateFontString(nil, "OVERLAY")
    privateTooltip.body:SetFont(font, 10, "")
    privateTooltip.body:SetPoint("TOPLEFT", privateTooltip.title, "BOTTOMLEFT", 0, -4)
    privateTooltip.body:SetJustifyH("LEFT")
    privateTooltip.body:SetTextColor(0.8, 0.8, 0.8, 1)
    privateTooltip:Hide()
    return privateTooltip
end

local function stylePrivateTooltip(tooltip, ui, opts)
    opts = opts or {}
    local bgR, bgG, bgB, bgA = 0.05, 0.05, 0.05, 0.95
    local borderR, borderG, borderB, borderA = bgR, bgG, bgB, bgA
    if ui and ui.colors and ui.colors.background then
        bgR, bgG, bgB, bgA = unpack(ui.colors.background)
        borderR, borderG, borderB, borderA = bgR, bgG, bgB, bgA or 0.95
    end

    tooltip:SetBackdrop((ui and ui.backdrops and ui.backdrops.main) or {
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        tile = true,
        tileEdge = true,
        tileSize = 16,
        edgeSize = 1,
        insets = { left = 3, right = 3, top = 3, bottom = 3 }
    })
    tooltip:SetBackdropColor(bgR, bgG, bgB, bgA or 0.95)
    tooltip:SetBackdropBorderColor(borderR, borderG, borderB, borderA or 0.95)
    if tooltip.NineSlice then
        tooltip.NineSlice:Hide()
    end
end

local function anchorPrivateTooltip(tooltip, owner, opts)
    opts = opts or {}
    local x, y = opts.x or 0, opts.y or 0
    tooltip:ClearAllPoints()
    if opts.point then
        tooltip:SetPoint(unpack(opts.point))
        return
    end

    local anchor = opts.anchor or "ANCHOR_RIGHT"
    if anchor == "ANCHOR_TOP" then
        tooltip:SetPoint("BOTTOM", owner, "TOP", x, y)
    elseif anchor == "ANCHOR_TOPLEFT" then
        tooltip:SetPoint("BOTTOMLEFT", owner, "TOPLEFT", x, y)
    else
        tooltip:SetPoint("LEFT", owner, "RIGHT", x, y)
    end
end

function AA.guiWidgets.ShowTextTooltip(owner, text, opts)
    opts = opts or {}
    local title = opts.title
    if not text and not title then
        return
    end

    local tooltip = getPrivateTooltip()
    anchorPrivateTooltip(tooltip, owner, opts)
    stylePrivateTooltip(tooltip, opts.ui, opts)
    local width = opts.minWidth or opts.width or 260
    local bodyText = text or ""

    tooltip.title:SetWidth(width - 16)
    tooltip.body:SetWidth(width - 16)
    tooltip.title:SetText(title or bodyText)
    tooltip.body:SetText(title and bodyText or "")

    if title and bodyText ~= "" then
        tooltip.body:Show()
    else
        tooltip.body:Hide()
    end

    local height = 14 + tooltip.title:GetStringHeight()
    if tooltip.body:IsShown() then
        height = height + 4 + tooltip.body:GetStringHeight()
    end
    tooltip:SetSize(width, height)

    tooltip:Show()
    return tooltip
end

function AA.guiWidgets.ShowSpellTooltip(owner, spellId, opts)
    opts = opts or {}
    return AA.guiWidgets.ShowTextTooltip(owner, AA.dep.GetSpellInfo(spellId) or ("Spell " .. tostring(spellId)), opts)
end

function AA.guiWidgets.ShowItemTooltip(owner, itemId, opts)
    opts = opts or {}
    return AA.guiWidgets.ShowTextTooltip(owner, GetItemInfo(itemId) or ("Item " .. tostring(itemId)), opts)
end

function AA.guiWidgets.HideTooltip()
    if privateTooltip then
        privateTooltip:Hide()
    end
end

local function getButtonVariantPalette(variant)
    -- Shared palette (success/danger/info/warning) used across UI buttons.
    local bgR, bgG, bgB, bgA = 0.2, 0.2, 0.2, 1
    local textR, textG, textB = 0.7, 0.7, 0.7
    local hoverBgR, hoverBgG, hoverBgB = 0.25, 0.25, 0.25

    if variant == "success" then
        bgR, bgG, bgB = 0.15, 0.35, 0.15
        textR, textG, textB = 0.7, 1, 0.7
        hoverBgR, hoverBgG, hoverBgB = 0.2, 0.45, 0.2
    elseif variant == "danger" then
        bgR, bgG, bgB = 0.35, 0.15, 0.15
        textR, textG, textB = 1, 0.7, 0.7
        hoverBgR, hoverBgG, hoverBgB = 0.45, 0.2, 0.2
    elseif variant == "info" then
        bgR, bgG, bgB = 0.15, 0.15, 0.35
        textR, textG, textB = 0.7, 0.7, 1
        hoverBgR, hoverBgG, hoverBgB = 0.2, 0.2, 0.45
    elseif variant == "warning" then
        bgR, bgG, bgB = 0.35, 0.25, 0.15
        textR, textG, textB = 1, 0.85, 0.7
        hoverBgR, hoverBgG, hoverBgB = 0.45, 0.35, 0.2
    end

    return { bgR, bgG, bgB, bgA }, { hoverBgR, hoverBgG, hoverBgB, 1 }, { textR, textG, textB }
end

function AA.guiWidgets.WireHoverFocusBackdrop(source, target, opts)
    if not source then
        error("WireHoverFocusBackdrop: source is nil")
    end

    target = target or source
    opts = opts or {}

    local normal = opts.normal
    local hover = opts.hover
    if type(normal) ~= "table" or type(hover) ~= "table" then
        error("WireHoverFocusBackdrop: opts.normal/opts.hover must be tables")
    end

    local function setColor(color)
        target:SetBackdropColor(color[1], color[2], color[3], color[4] or 1)
    end

    local function setNormal()
        setColor(normal)
    end

    local function setHover()
        setColor(hover)
    end

    source._aaHoverFocusWired = source._aaHoverFocusWired or {}
    if source._aaHoverFocusWired[target] then
        if opts.applyNow ~= false then
            setNormal()
        end
        return
    end
    source._aaHoverFocusWired[target] = true

    local function shouldKeepHover()
        if opts.keepHoverWhenFocus ~= false and source:HasFocus() then
            return true
        end
        if opts.keepHoverWhenMouseOver ~= false and target:IsMouseOver() then
            return true
        end
        return false
    end

    hookScript(source, "OnEnter", setHover)
    hookScript(source, "OnLeave", function()
        if shouldKeepHover() then
            return
        end
        setNormal()
    end)
    hookScript(source, "OnEditFocusGained", setHover)
    hookScript(source, "OnEditFocusLost", function()
        if opts.keepHoverWhenMouseOver ~= false and target:IsMouseOver() then
            return
        end
        setNormal()
    end)

    if opts.includeTargetHover ~= false and target ~= source then
        hookScript(target, "OnEnter", setHover)
        hookScript(target, "OnLeave", function()
            if opts.keepHoverWhenFocus ~= false and source:HasFocus() then
                return
            end
            setNormal()
        end)
    end

    if opts.applyNow ~= false then
        setNormal()
    end
end

function AA.guiWidgets.CreateBackgroundLogo(parent, size, alpha)
    local logoTexture = parent:CreateTexture(nil, "BACKGROUND", nil, -8)
    logoTexture:SetTexture(AA.logoTexturePath)
    logoTexture:SetSize(size, size)
    logoTexture:SetPoint("CENTER", parent, "CENTER", 0, 0)
    logoTexture:SetBlendMode("ADD")
    logoTexture:SetAlpha(alpha)
    parent.backgroundLogo = logoTexture

    local usernameAlpha = alpha * 0.9
    local usernameText = parent:CreateFontString(nil, "BACKGROUND")
    usernameText:SetFont(font, 10, "")
    usernameText:SetPoint("TOP", logoTexture, "BOTTOM", 0, -4)
    usernameText:SetTextColor(0.8, 0.8, 0.8, usernameAlpha)
    parent.backgroundUsername = usernameText

    local function refreshUsername()
        usernameText:SetText(AA.__username or "")
    end

    refreshUsername()
    hookScript(parent, "OnShow", refreshUsername)

    return logoTexture, usernameText
end

function AA.guiWidgets.StyleEditBox(ui, editBox, opts)
    opts = opts or {}
    if editBox._aaStyledEditBox then
        return editBox
    end
    editBox._aaStyledEditBox = true

    if BackdropTemplateMixin then
        Mixin(editBox, BackdropTemplateMixin)
    end

    editBox:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        tile = false,
        tileEdge = true,
        edgeSize = 1,
        insets = { left = 1, right = 1, top = 1, bottom = 1 }
    })
    editBox:SetBackdropBorderColor(0, 0, 0, type(opts.borderAlpha) == "number" and opts.borderAlpha or 0.5)

    local bgR, bgG, bgB = unpack(ui.colors.control)
    local hoverR, hoverG, hoverB = unpack(ui.colors.controlHover or ui.colors.control)
    local bgAlpha = type(opts.bgAlpha) == "number" and opts.bgAlpha or 1
    local hoverAlpha = type(opts.hoverAlpha) == "number" and opts.hoverAlpha or bgAlpha

    AA.guiWidgets.WireHoverFocusBackdrop(editBox, editBox, {
        normal = { bgR or 0.08, bgG or 0.08, bgB or 0.08, bgAlpha },
        hover = { hoverR or 0.18, hoverG or 0.18, hoverB or 0.18, hoverAlpha },
        keepHoverWhenFocus = opts.keepHoverWhenFocus,
        keepHoverWhenMouseOver = opts.keepHoverWhenMouseOver,
        applyNow = true,
    })

    return editBox
end

function AA.guiWidgets.CreateInput(ui, parent, opts)
    opts = opts or {}
    local height = opts.height or 26
    local padding = opts.padding or 8

    local editBox = CreateFrame("EditBox", nil, parent)
    editBox:SetAutoFocus(false)
    editBox:SetFont(font, 10, "")
    editBox:SetTextInsets(padding, padding, 5, 5)
    editBox:SetHeight(height)
    editBox:SetMaxLetters(opts.maxLetters or 200)
    editBox:SetText(opts.text or "")
    AA.guiWidgets.StyleEditBox(ui, editBox, { bgAlpha = 1, hoverAlpha = 1, borderAlpha = 0.5 })

    if opts.placeholder then
        local ph = editBox:CreateFontString(nil, "OVERLAY")
        ph:SetFont(font, 10, "")
        ph:SetPoint("LEFT", editBox, "LEFT", padding, 0)
        ph:SetText(opts.placeholder)
        ph:SetTextColor(0.5, 0.5, 0.5, 0.8)
        editBox._placeholder = ph

        local function updatePlaceholder()
            if editBox:GetText() == "" and not editBox:HasFocus() then
                ph:Show()
            else
                ph:Hide()
            end
        end

        hookScript(editBox, "OnTextChanged", updatePlaceholder)
        hookScript(editBox, "OnEditFocusGained", updatePlaceholder)
        hookScript(editBox, "OnEditFocusLost", updatePlaceholder)
        updatePlaceholder()
    end

    editBox:SetScript("OnEscapePressed", opts.onEscape or function(self) self:ClearFocus() end)
    editBox:SetScript("OnEnterPressed", opts.onEnter or function(self) self:ClearFocus() end)

    if opts.onBlur then
        hookScript(editBox, "OnEditFocusLost", function(self)
            opts.onBlur(self:GetText())
        end)
    end

    if opts.onChange then
        hookScript(editBox, "OnTextChanged", function(self)
            opts.onChange(self:GetText())
        end)
    end

    return editBox
end

function AA.guiWidgets.CreateWindowCloseButton(parent, onClick)
    -- Match gui.lua exit button: white "X", turns black on hover.
    local btn = CreateFrame("Button", nil, parent)
    btn:SetSize(18, 18)
    btn:RegisterForClicks("AnyUp")

    btn.text = btn:CreateFontString(nil, "OVERLAY")
    btn.text:SetFont(font, 14, "")
    btn.text:SetText("X")
    btn.text:SetPoint("CENTER", btn, "CENTER", 0, 0)
    btn.text:SetTextColor(1, 1, 1, 1)

    btn:SetScript("OnClick", onClick)
    btn:SetScript("OnEnter", function(self)
        self.text:SetTextColor(0, 0, 0, 1)
    end)
    btn:SetScript("OnLeave", function(self)
        self.text:SetTextColor(1, 1, 1, 1)
    end)

    return btn
end

function AA.guiWidgets.CreateTextButton(ui, parent, label, width, height, textColor)
    local btn = CreateFrame("Button", nil, parent)
    btn:SetSize(width or 40, height or 18)
    btn:RegisterForClicks("AnyUp")

    if BackdropTemplateMixin then
        Mixin(btn, BackdropTemplateMixin)
    end
    btn:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        tile = false,
        tileEdge = true,
        edgeSize = 1,
        insets = { left = 1, right = 1, top = 1, bottom = 1 }
    })

    local variant = type(textColor) == "string" and textColor or nil
    local explicitTextColor = type(textColor) == "table" and textColor or nil

    local bg, hoverBg, variantText = nil, nil, nil
    if variant then
        bg, hoverBg, variantText = getButtonVariantPalette(variant)
    else
        local btnBgR, btnBgG, btnBgB, btnBgA = unpack(ui.colors.button or { 0.15, 0.15, 0.35, 1 })
        local hoverBgR, hoverBgG, hoverBgB = unpack(ui.colors.buttonHover or ui.colors.button or { 0.2, 0.2, 0.45, 1 })
        bg = { btnBgR, btnBgG, btnBgB, btnBgA or 1 }
        hoverBg = { hoverBgR, hoverBgG, hoverBgB, 1 }
    end

    btn._bg = bg
    btn._hoverBg = hoverBg

    btn:SetBackdropColor(btn._bg[1], btn._bg[2], btn._bg[3], btn._bg[4])
    btn:SetBackdropBorderColor(0, 0, 0, 0.5)

    btn.text = btn:CreateFontString(nil, "OVERLAY")

    local fontSize = 10
    local fontFlags = "OUTLINE"
    if type(label) == "string" and #label == 1 and (label == "x" or label == "X") then
        local btnHeight = height or 18
        if btnHeight <= 16 then
            fontSize = 12
            fontFlags = ""
        elseif btnHeight <= 18 then
            fontSize = 13
            fontFlags = ""
        end
    end

    btn.text:SetFont(font, fontSize, fontFlags)
    btn.text:SetText(label)
    btn.text:ClearAllPoints()
    btn.text:SetPoint("TOPLEFT", btn, "TOPLEFT", 0, 0)
    btn.text:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", 0, 0)
    btn.text:SetJustifyH("CENTER")
    if btn.text.SetJustifyV then
        btn.text:SetJustifyV("MIDDLE")
    end
    btn.text:SetWordWrap(false)

    local resolvedText = explicitTextColor or variantText or ui.colors.buttonText or { 1, 1, 1, 1 }
    local textR, textG, textB = unpack(resolvedText)
    btn._text = { textR, textG, textB }
    btn.text:SetTextColor(textR, textG, textB, 1)

    btn:SetScript("OnEnter", function(self)
        self:SetBackdropColor(self._hoverBg[1], self._hoverBg[2], self._hoverBg[3], self._hoverBg[4])
        self.text:SetTextColor(1, 1, 1, 1)
    end)
    btn:SetScript("OnLeave", function(self)
        self:SetBackdropColor(self._bg[1], self._bg[2], self._bg[3], self._bg[4])
        self.text:SetTextColor(self._text[1], self._text[2], self._text[3], 1)
    end)

    return btn
end

function AA.guiWidgets.CreateCheckbox(ui, parent, onToggle)
    local checkbox = CreateFrame("CheckButton", nil, parent)
    checkbox:SetSize(12, 12)
    checkbox:RegisterForClicks("AnyUp")
    checkbox:EnableMouse(true)

    if BackdropTemplateMixin then
        Mixin(checkbox, BackdropTemplateMixin)
    end

    checkbox:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        tile = false,
        tileEdge = true,
        edgeSize = 1,
        insets = { left = 1, right = 1, top = 1, bottom = 1 }
    })

    local ctrlR, ctrlG, ctrlB = unpack(ui.colors.control or { 0.08, 0.08, 0.08, 1 })
    local hoverR, hoverG, hoverB = unpack(ui.colors.controlHover or ui.colors.control or { 0.18, 0.18, 0.18, 1 })
    checkbox._ctrlBg = { ctrlR, ctrlG, ctrlB }
    checkbox._hoverBg = { hoverR, hoverG, hoverB }

    checkbox:SetBackdropColor(ctrlR, ctrlG, ctrlB, 1)
    checkbox:SetBackdropBorderColor(0, 0, 0, 0.5)
    checkbox:SetHighlightTexture("Interface\\Buttons\\WHITE8X8", "ADD")
    checkbox:GetHighlightTexture():SetVertexColor(0.2, 0.2, 0.2, 0.25)

    local checkmark = checkbox:CreateTexture(nil, "ARTWORK")
    checkmark:SetTexture("Interface\\Buttons\\WHITE8X8")
    checkmark:SetColorTexture(1, 1, 1, 1)
    checkmark:SetPoint("TOPLEFT", checkbox, "TOPLEFT", 1, -1)
    checkmark:SetPoint("BOTTOMRIGHT", checkbox, "BOTTOMRIGHT", -1, 1)
    checkmark:Hide()
    checkbox.checkmark = checkmark
    checkbox.isChecked = false

    checkbox.SetChecked = function(self, checked)
        self.isChecked = checked
        if checked then
            self.checkmark:Show()
        else
            self.checkmark:Hide()
        end
    end

    checkbox.GetChecked = function(self)
        return self.isChecked
    end

    checkbox:SetScript("OnEnter", function(self)
        self:SetBackdropColor(self._hoverBg[1], self._hoverBg[2], self._hoverBg[3], 1)
    end)
    checkbox:SetScript("OnLeave", function(self)
        self:SetBackdropColor(self._ctrlBg[1], self._ctrlBg[2], self._ctrlBg[3], 1)
    end)

    checkbox:SetScript("OnClick", function(self)
        self:SetChecked(not self.isChecked)
        onToggle(self.isChecked)
    end)

    return checkbox
end

function AA.guiWidgets.StyleControlFrame(ui, frame, opts)
    opts = opts or {}
    local bgAlpha = type(opts.bgAlpha) == "number" and opts.bgAlpha or 0.35
    local hoverAlpha = type(opts.hoverAlpha) == "number" and opts.hoverAlpha or 0.45
    local borderAlpha = type(opts.borderAlpha) == "number" and opts.borderAlpha or 0.35

    if BackdropTemplateMixin then
        Mixin(frame, BackdropTemplateMixin)
    end
    frame:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        tile = false,
        tileEdge = true,
        edgeSize = 1,
        insets = { left = 1, right = 1, top = 1, bottom = 1 }
    })

    local ctrlR, ctrlG, ctrlB = unpack(ui.colors.control or { 0.08, 0.08, 0.08, 1 })
    local hoverR, hoverG, hoverB = unpack(ui.colors.controlHover or ui.colors.control or { 0.18, 0.18, 0.18, 1 })
    frame._bg = { ctrlR, ctrlG, ctrlB, bgAlpha }
    frame._hoverBg = { hoverR, hoverG, hoverB, hoverAlpha }

    frame:SetBackdropColor(frame._bg[1], frame._bg[2], frame._bg[3], frame._bg[4])
    frame:SetBackdropBorderColor(0, 0, 0, borderAlpha)

    if opts.hover ~= false then
        frame:SetScript("OnEnter", function(self)
            self:SetBackdropColor(self._hoverBg[1], self._hoverBg[2], self._hoverBg[3], self._hoverBg[4])
        end)
        frame:SetScript("OnLeave", function(self)
            self:SetBackdropColor(self._bg[1], self._bg[2], self._bg[3], self._bg[4])
        end)
    end
end

function AA.guiWidgets.StyleRowFrame(ui, frame, opts)
    opts = opts or {}
    opts.bgAlpha = type(opts.bgAlpha) == "number" and opts.bgAlpha or 0.62
    opts.hoverAlpha = type(opts.hoverAlpha) == "number" and opts.hoverAlpha or opts.bgAlpha
    opts.borderAlpha = type(opts.borderAlpha) == "number" and opts.borderAlpha or 0
    if opts.hover == nil then
        opts.hover = false
    end
    return AA.guiWidgets.StyleControlFrame(ui, frame, opts)
end

function AA.guiWidgets.StyleScrollbar(ui, scrollbar, opts)
    opts = opts or {}
    local thumbWidth = type(opts.thumbWidth) == "number" and opts.thumbWidth or 2
    local scrollbarWidth = type(opts.scrollbarWidth) == "number" and opts.scrollbarWidth or 3
    local borderAlpha = type(opts.borderAlpha) == "number" and opts.borderAlpha or 0.6

    local accentR, accentG, accentB = unpack(ui.colors.accent or ui.colors.primary or { 1, 1, 1, 1 })

    if BackdropTemplateMixin then
        Mixin(scrollbar, BackdropTemplateMixin)
    end

    if scrollbar.SetBackdrop then
        scrollbar:SetBackdrop(nil)
        scrollbar:SetBackdropColor(0, 0, 0, 0)
        scrollbar:SetBackdropBorderColor(1, 1, 1, borderAlpha)
    end
    if scrollbar.NineSlice then
        scrollbar.NineSlice:Hide()
    end

    scrollbar:SetThumbTexture("Interface\\Buttons\\WHITE8X8")
    scrollbar:SetWidth(scrollbarWidth)

    if scrollbar.Thumb then
        scrollbar.Thumb:SetWidth(thumbWidth)
        scrollbar.Thumb:SetVertexColor(accentR, accentG, accentB, 1)
    end

    local thumb = scrollbar:GetThumbTexture()
    if thumb then
        thumb:SetTexture("Interface\\Buttons\\WHITE8X8")
        thumb:SetVertexColor(accentR, accentG, accentB, 1)
        thumb:SetWidth(thumbWidth)
    end
end
