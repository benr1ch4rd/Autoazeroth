-- PORTED TO AA -- aa/ported/interface/gui/macro.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/interface/gui/macro.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...

-- Hot globals: bind once to avoid repeated global table lookups in the refresh path.
local type = type
local tonumber = tonumber
local tostring = tostring
local ipairs = ipairs
local pairs = pairs
local next = next
local unpack = unpack
local setmetatable = setmetatable

local math = math
local string = string
local table = table
local bit = bit

local tinsert = table.insert
local tremove = table.remove
local tsort = table.sort

local CreateFrame = CreateFrame
local UIParent = UIParent
local BackdropTemplateMixin = BackdropTemplateMixin
local Mixin = Mixin
local WorldFrame = WorldFrame

local After = AA.After
local t = AA.t
local enginePrint = AA.print
local SaveConfig = AA.SaveConfig

local font = AA._font
local guiWidgets = AA.guiWidgets

local bor = bit.bor
local band = bit.band

local MOD_CTRL = 1
local MOD_SHIFT = 2
local MOD_ALT = 4
local MOD_CMD = 8

local MacroFrame = {}
MacroFrame.__index = MacroFrame

local worldHooked = false
local macroFrameInstance = nil

local function trim(s)
    return s:match("^%s*(.-)%s*$")
end

local function splitModMask(modMask)
    local mods = {}
    if band(modMask, MOD_CTRL) ~= 0 then
        tinsert(mods, MOD_CTRL)
    end
    if band(modMask, MOD_SHIFT) ~= 0 then
        tinsert(mods, MOD_SHIFT)
    end
    if band(modMask, MOD_ALT) ~= 0 then
        tinsert(mods, MOD_ALT)
    end
    if band(modMask, MOD_CMD) ~= 0 then
        tinsert(mods, MOD_CMD)
    end

    return mods[1] or 0, mods[2] or 0
end

local function findOptionByValue(options, value)
    for _, option in ipairs(options) do
        if option.value == value then
            return option
        end
    end
    return options[1]
end

local function buildOptions(raw, valueKey)
    local options = {}
    for _, entry in ipairs(raw) do
        tinsert(options, { label = entry.label, value = entry[valueKey] })
    end
    return options
end

local modifierOptions = buildOptions(AA.keycodes.modifiers, "bit")
local keyOptions = buildOptions(AA.keycodes.keys, "code")

local function createCheckbox(ui, parent, onToggle)
    return guiWidgets.CreateCheckbox(ui, parent, onToggle)
end

local function createTextButton(ui, parent, label, width, height, textColor)
    return guiWidgets.CreateTextButton(ui, parent, label, width, height, textColor)
end

local function styleControlFrame(ui, frame, opts)
    return guiWidgets.StyleControlFrame(ui, frame, opts)
end

local function styleRowFrame(ui, frame, opts)
    return guiWidgets.StyleRowFrame(ui, frame, opts)
end

local function styleScrollbar(ui, scrollbar, opts)
    return guiWidgets.StyleScrollbar(ui, scrollbar, opts)
end

local function positionFloatingMenu(menu, dropdown)
    menu:ClearAllPoints()

    local uiTop = UIParent:GetTop() or UIParent:GetHeight()
    local uiBottom = UIParent:GetBottom() or 0
    local dropdownTop = dropdown:GetTop()
    local dropdownBottom = dropdown:GetBottom()
    local menuHeight = menu:GetHeight()

    local spaceAbove = uiTop - dropdownTop
    local spaceBelow = dropdownBottom - uiBottom

    if spaceBelow < menuHeight and spaceAbove > spaceBelow then
        menu:SetPoint("BOTTOMLEFT", dropdown, "TOPLEFT", 0, 0)
    else
        menu:SetPoint("TOPLEFT", dropdown, "BOTTOMLEFT", 0, 0)
    end
end

local function createDropdown(ui, parent, width, options, onSelect, closeOthers, searchable)
    local dropdown = CreateFrame("Button", nil, parent)
    dropdown:SetSize(width, 22)
    dropdown:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    dropdown:EnableMouse(true)
    dropdown.options = options
    styleControlFrame(ui, dropdown, { bgAlpha = 1, hoverAlpha = 1, borderAlpha = 0.5 })

    local label = dropdown:CreateFontString(nil, "OVERLAY")
    label:SetFont(font, 10, "")
    label:SetPoint("LEFT", dropdown, "LEFT", 8, 0)
    label:SetPoint("RIGHT", dropdown, "RIGHT", -20, 0)
    label:SetJustifyH("LEFT")
    local primaryR, primaryG, primaryB = unpack(ui.colors.primary or { 1, 1, 1, 1 })
    label:SetTextColor(primaryR, primaryG, primaryB, 1)
    label:SetWordWrap(false)
    label:SetNonSpaceWrap(false)
    dropdown.label = label

    local arrow = dropdown:CreateTexture(nil, "ARTWORK")
    arrow:SetTexture("Interface\\Buttons\\WHITE8X8")
    arrow:SetSize(3, 7)
    arrow:SetRotation(math.rad(90))
    local accentR, accentG, accentB = unpack(ui.colors.accent or ui.colors.primary or { 1, 1, 1, 1 })
    arrow:SetVertexColor(accentR, accentG, accentB, 1)
    arrow:SetPoint("RIGHT", dropdown, "RIGHT", -8, 0)
    dropdown.arrow = arrow

    dropdown:SetHighlightTexture("Interface\\Buttons\\WHITE8X8", "ADD")
    dropdown:GetHighlightTexture():SetVertexColor(0.3, 0.3, 0.3, 0.3)

    local menu = CreateFrame("Frame", nil, UIParent)
    menu:SetToplevel(true)
    menu:SetClampedToScreen(true)
    menu:SetFrameStrata("TOOLTIP")
    menu:SetFrameLevel(dropdown:GetFrameLevel() + 10)
    menu:SetWidth(width)
    menu:EnableMouse(true)
    menu:Hide()
    dropdown.menu = menu

    styleControlFrame(ui, menu, { bgAlpha = 0.95, hover = false, borderAlpha = 0.5 })

    local searchHeight = searchable and 24 or 0
    local searchBox
    if searchable then
        searchBox = CreateFrame("EditBox", nil, menu)
        searchBox:SetAutoFocus(false)
        searchBox:SetFont(font, 10, "")
        searchBox:SetTextInsets(6, 6, 4, 4)
        searchBox:SetHeight(searchHeight)
        searchBox:SetPoint("TOPLEFT", menu, "TOPLEFT", 4, -4)
        searchBox:SetPoint("TOPRIGHT", menu, "TOPRIGHT", -4, -4)
        searchBox:SetMaxLetters(30)
        searchBox:SetFrameLevel(menu:GetFrameLevel() + 5)
        guiWidgets.StyleEditBox(ui, searchBox, { bgAlpha = 1, hoverAlpha = 1, borderAlpha = 0.3 })
        searchBox:SetTextColor(primaryR, primaryG, primaryB, 1)

        local placeholder = searchBox:CreateFontString(nil, "OVERLAY")
        placeholder:SetFont(font, 10, "")
        placeholder:SetPoint("LEFT", searchBox, "LEFT", 6, 0)
        placeholder:SetText("Search...")
        placeholder:SetTextColor(0.5, 0.5, 0.5, 0.6)
        searchBox._placeholder = placeholder

        searchBox:SetScript("OnEscapePressed", function(self)
            self:SetText("")
            self:ClearFocus()
        end)
        menu.searchBox = searchBox
    end

    local searchPad = searchable and (searchHeight + 6) or 0

    menu.buttons = {}

    local scrollFrame = CreateFrame("ScrollFrame", nil, menu)
    scrollFrame:SetPoint("TOPLEFT", menu, "TOPLEFT", 1, -(1 + searchPad))
    scrollFrame:SetPoint("BOTTOMRIGHT", menu, "BOTTOMRIGHT", -1, 1)
    menu.scrollFrame = scrollFrame

    local content = CreateFrame("Frame", nil, scrollFrame)
    content:SetPoint("TOPLEFT", scrollFrame, "TOPLEFT", 0, 0)
    content:SetPoint("TOPRIGHT", scrollFrame, "TOPRIGHT", 0, 0)
    content:SetHeight(1)
    content:SetFrameLevel(menu:GetFrameLevel() + 1)
    scrollFrame:SetScrollChild(content)
    menu.content = content

    local scrollbar = CreateFrame("Slider", nil, menu)
    menu.scrollbar = scrollbar
    if BackdropTemplateMixin then
        Mixin(scrollbar, BackdropTemplateMixin)
    end
    scrollbar:SetOrientation("VERTICAL")
    scrollbar:ClearAllPoints()
    scrollbar:SetPoint("TOP", menu, "TOP", 0, -(5 + searchPad))
    scrollbar:SetPoint("BOTTOM", menu, "BOTTOM", 0, 5)
    scrollbar:SetPoint("RIGHT", menu, "RIGHT", -5, 0)
    scrollbar:SetFrameStrata("TOOLTIP")
    scrollbar:SetFrameLevel(menu:GetFrameLevel() + 20)
    styleScrollbar(ui, scrollbar, { thumbWidth = 2, scrollbarWidth = 3, borderAlpha = 0.6 })
    local thumb = scrollbar:GetThumbTexture()
    scrollbar:SetMinMaxValues(0, 0)
    scrollbar:SetValue(0)
    scrollbar:SetValueStep(20)
    scrollbar:EnableMouse(true)
    scrollbar:Hide()

    scrollFrame:EnableMouseWheel(true)
    scrollFrame:SetScript("OnMouseWheel", function(_, delta)
        if not scrollbar:IsShown() then
            return
        end
        local current = scrollbar:GetValue()
        local min, max = scrollbar:GetMinMaxValues()
        local new = math.max(min, math.min(max, current - delta * 30))
        scrollbar:SetValue(new)
    end)

    scrollbar:SetScript("OnValueChanged", function(_, value)
        scrollFrame:SetVerticalScroll(value)
    end)

    dropdown.SetSelected = function(self, option)
        self.selected = option
        self.label:SetText(option.label)
    end

    local buttonHeight = 20
    local maxMenuHeight = 240
    local scrollbarPadding = 16

    local function layoutButtons(filter)
        local query = filter and filter:lower() or ""
        local buttonWidth = menu:GetWidth() - scrollbarPadding
        local yOffset = -6

        for _, btn in ipairs(menu.buttons) do
            local match = query == "" or btn._optionLabel:lower():find(query, 1, true)
            if match then
                btn:ClearAllPoints()
                btn:SetPoint("TOPLEFT", menu.content, "TOPLEFT", 3, yOffset)
                btn:SetWidth(buttonWidth - 6)
                btn:Show()
                yOffset = yOffset - buttonHeight - 2
            else
                btn:Hide()
            end
        end

        local totalHeight = math.abs(yOffset) + 6
        menu.content:SetWidth(buttonWidth)
        menu.content:SetHeight(totalHeight)
        local listHeight = math.min(totalHeight, maxMenuHeight - searchPad)
        menu:SetHeight(listHeight + searchPad)

        local maxScroll = totalHeight - listHeight
        if maxScroll > 2 then
            scrollbar:Show()
            scrollbar:SetMinMaxValues(0, maxScroll)
            local visibleRatio = listHeight / totalHeight
            local thumbH = math.max(20, listHeight * visibleRatio)
            if thumb then
                thumb:SetHeight(thumbH)
            end
        else
            scrollbar:Hide()
            scrollbar:SetValue(0)
            scrollFrame:SetVerticalScroll(0)
        end
    end

    if searchBox then
        searchBox:SetScript("OnTextChanged", function(self)
            local text = self:GetText()
            self._placeholder:SetShown(text == "" and not self:HasFocus())
            layoutButtons(text)
        end)
        searchBox:SetScript("OnEditFocusGained", function(self)
            self._placeholder:Hide()
        end)
        searchBox:SetScript("OnEditFocusLost", function(self)
            self._placeholder:SetShown(self:GetText() == "")
        end)
    end

    dropdown:SetScript("OnClick", function(self)
        if menu:IsShown() then
            menu:Hide()
            scrollbar:SetValue(0)
            scrollFrame:SetVerticalScroll(0)
            arrow:SetRotation(math.rad(90))
            if searchBox then
                searchBox:SetText("")
                searchBox:ClearFocus()
            end
            return
        end

        if closeOthers then
            closeOthers(self)
        end

        menu:SetWidth(self:GetWidth())

        for _, btn in ipairs(menu.buttons) do
            btn:Hide()
        end
        menu.buttons = {}

        local buttonWidth = menu:GetWidth() - scrollbarPadding
        local yOffset = -6
        local opts = self.options or {}
        for _, option in ipairs(opts) do
            local button = CreateFrame("Button", nil, menu.content)
            button:SetSize(buttonWidth - 6, buttonHeight)
            button:SetPoint("TOPLEFT", menu.content, "TOPLEFT", 3, yOffset)
            button:RegisterForClicks("AnyUp")
            button:EnableMouse(true)
            button._optionLabel = option.label

            styleControlFrame(ui, button, { bgAlpha = 0.6, hoverAlpha = 0.8, borderAlpha = 0 })

            local btnText = button:CreateFontString(nil, "OVERLAY")
            btnText:SetFont(font, 10, "OUTLINE")
            btnText:SetPoint("LEFT", button, "LEFT", 8, 0)
            btnText:SetPoint("RIGHT", button, "RIGHT", -8, 0)
            btnText:SetJustifyH("LEFT")
            btnText:SetWordWrap(false)
            btnText:SetNonSpaceWrap(false)
            btnText:SetText(option.label)
            btnText:SetTextColor(primaryR, primaryG, primaryB, 1)
            button.text = btnText

            button:SetScript("OnClick", function()
                dropdown:SetSelected(option)
                menu:Hide()
                scrollbar:SetValue(0)
                scrollFrame:SetVerticalScroll(0)
                arrow:SetRotation(math.rad(90))
                if searchBox then
                    searchBox:SetText("")
                    searchBox:ClearFocus()
                end
                if onSelect then
                    onSelect(option)
                end
            end)

            tinsert(menu.buttons, button)
            yOffset = yOffset - buttonHeight - 2
        end

        local totalHeight = math.abs(yOffset) + 6
        menu.content:SetWidth(buttonWidth)
        menu.content:SetHeight(totalHeight)
        local listHeight = math.min(totalHeight, maxMenuHeight - searchPad)
        menu:SetHeight(listHeight + searchPad)
        local maxScroll = totalHeight - listHeight
        if maxScroll > 2 then
            scrollbar:Show()
            scrollbar:SetMinMaxValues(0, maxScroll)
            local visibleRatio = listHeight / totalHeight
            local thumbHeight = math.max(20, listHeight * visibleRatio)
            if thumb then
                thumb:SetHeight(thumbHeight)
            end
        else
            scrollbar:Hide()
            scrollbar:SetValue(0)
            scrollFrame:SetVerticalScroll(0)
        end

        positionFloatingMenu(menu, dropdown)
        menu:Show()
        menu:Raise()
        arrow:SetRotation(0)

        if searchBox then
            searchBox:SetText("")
            searchBox:SetFocus()
        end
    end)
    dropdown:SetScript("OnHide", function()
        menu:Hide()
    end)

    return dropdown
end

local function createMultiSelectDropdown(ui, parent, width, getOptions, isSelected, onToggle, getLabel, closeOthers)
    local dropdown = CreateFrame("Button", nil, parent)
    dropdown:SetSize(width, 22)
    dropdown:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    dropdown:EnableMouse(true)
    styleControlFrame(ui, dropdown, { bgAlpha = 1, hoverAlpha = 1, borderAlpha = 0.5 })

    local label = dropdown:CreateFontString(nil, "OVERLAY")
    label:SetFont(font, 10, "")
    label:SetPoint("LEFT", dropdown, "LEFT", 8, 0)
    label:SetPoint("RIGHT", dropdown, "RIGHT", -20, 0)
    label:SetJustifyH("LEFT")
    local primaryR, primaryG, primaryB = unpack(ui.colors.primary or { 1, 1, 1, 1 })
    label:SetTextColor(primaryR, primaryG, primaryB, 1)
    label:SetWordWrap(false)
    label:SetNonSpaceWrap(false)
    dropdown.label = label

    local arrow = dropdown:CreateTexture(nil, "ARTWORK")
    arrow:SetTexture("Interface\\Buttons\\WHITE8X8")
    arrow:SetSize(3, 7)
    arrow:SetRotation(math.rad(90))
    local accentR, accentG, accentB = unpack(ui.colors.accent or ui.colors.primary or { 1, 1, 1, 1 })
    arrow:SetVertexColor(accentR, accentG, accentB, 1)
    arrow:SetPoint("RIGHT", dropdown, "RIGHT", -8, 0)
    dropdown.arrow = arrow

    dropdown:SetHighlightTexture("Interface\\Buttons\\WHITE8X8", "ADD")
    dropdown:GetHighlightTexture():SetVertexColor(0.3, 0.3, 0.3, 0.3)

    local menu = CreateFrame("Frame", nil, UIParent)
    menu:SetToplevel(true)
    menu:SetClampedToScreen(true)
    menu:SetFrameStrata("TOOLTIP")
    menu:SetFrameLevel(dropdown:GetFrameLevel() + 10)
    menu:SetWidth(width)
    menu:EnableMouse(true)
    menu:Hide()
    dropdown.menu = menu

    styleControlFrame(ui, menu, { bgAlpha = 0.95, hover = false, borderAlpha = 0.5 })

    local scrollFrame = CreateFrame("ScrollFrame", nil, menu)
    scrollFrame:SetPoint("TOPLEFT", menu, "TOPLEFT", 1, -1)
    scrollFrame:SetPoint("BOTTOMRIGHT", menu, "BOTTOMRIGHT", -1, 1)
    menu.scrollFrame = scrollFrame

    local content = CreateFrame("Frame", nil, scrollFrame)
    content:SetPoint("TOPLEFT", scrollFrame, "TOPLEFT", 0, 0)
    content:SetPoint("TOPRIGHT", scrollFrame, "TOPRIGHT", 0, 0)
    content:SetHeight(1)
    content:SetFrameLevel(menu:GetFrameLevel() + 1)
    scrollFrame:SetScrollChild(content)
    menu.content = content

    local scrollbar = CreateFrame("Slider", nil, menu)
    menu.scrollbar = scrollbar
    if BackdropTemplateMixin then
        Mixin(scrollbar, BackdropTemplateMixin)
    end
    scrollbar:SetOrientation("VERTICAL")
    scrollbar:ClearAllPoints()
    scrollbar:SetPoint("TOP", menu, "TOP", 0, -5)
    scrollbar:SetPoint("BOTTOM", menu, "BOTTOM", 0, 5)
    scrollbar:SetPoint("RIGHT", menu, "RIGHT", -5, 0)
    scrollbar:SetFrameStrata("TOOLTIP")
    scrollbar:SetFrameLevel(menu:GetFrameLevel() + 20)
    styleScrollbar(ui, scrollbar, { thumbWidth = 2, scrollbarWidth = 3, borderAlpha = 0.6 })
    local thumb = scrollbar:GetThumbTexture()
    scrollbar:SetMinMaxValues(0, 0)
    scrollbar:SetValue(0)
    scrollbar:SetValueStep(20)
    scrollbar:EnableMouse(true)
    scrollbar:Hide()

    scrollFrame:EnableMouseWheel(true)
    scrollFrame:SetScript("OnMouseWheel", function(_, delta)
        if not scrollbar:IsShown() then
            return
        end
        local current = scrollbar:GetValue()
        local min, max = scrollbar:GetMinMaxValues()
        local new = math.max(min, math.min(max, current - delta * 30))
        scrollbar:SetValue(new)
    end)
    scrollbar:SetScript("OnValueChanged", function(_, value)
        scrollFrame:SetVerticalScroll(value)
    end)

    dropdown.UpdateLabel = function(self)
        if getLabel then
            self.label:SetText(getLabel() or "")
        end
    end

    dropdown:UpdateLabel()

    dropdown:SetScript("OnClick", function(self)
        if menu:IsShown() then
            menu:Hide()
            scrollbar:SetValue(0)
            scrollFrame:SetVerticalScroll(0)
            arrow:SetRotation(math.rad(90))
            return
        end

        if closeOthers then
            closeOthers(self)
        end

        menu:SetWidth(self:GetWidth())

        for _, btn in ipairs(menu.buttons or {}) do
            btn:Hide()
        end
        menu.buttons = {}

        local options = getOptions and getOptions() or {}
        local yOffset = -6
        local buttonHeight = 20
        local maxMenuHeight = 240
        local scrollbarPadding = 16
        local buttonWidth = menu:GetWidth() - scrollbarPadding
        local checkWidth = 14

        for _, option in ipairs(options) do
            local button = CreateFrame("Button", nil, menu.content)
            button:SetSize(buttonWidth - 6, buttonHeight)
            button:SetPoint("TOPLEFT", menu.content, "TOPLEFT", 3, yOffset)
            button:RegisterForClicks("AnyUp")
            button:EnableMouse(true)

            styleControlFrame(ui, button, { bgAlpha = 0.6, hoverAlpha = 0.8, borderAlpha = 0 })

            local checkbox = createCheckbox(ui, button, function(checked)
                if onToggle then
                    onToggle(option.value, checked)
                end
                dropdown:UpdateLabel()
            end)
            checkbox:SetPoint("LEFT", button, "LEFT", 6, 0)
            checkbox:SetChecked(isSelected and isSelected(option.value) or false)
            button.checkbox = checkbox

            local btnText = button:CreateFontString(nil, "OVERLAY")
            btnText:SetFont(font, 10, "OUTLINE")
            btnText:SetPoint("LEFT", button, "LEFT", 6 + checkWidth + 8, 0)
            btnText:SetPoint("RIGHT", button, "RIGHT", -8, 0)
            btnText:SetJustifyH("LEFT")
            btnText:SetWordWrap(false)
            btnText:SetNonSpaceWrap(false)
            btnText:SetText(option.label)
            btnText:SetTextColor(primaryR, primaryG, primaryB, 1)
            button.text = btnText

            button:SetScript("OnClick", function()
                checkbox:Click()
            end)

        tinsert(menu.buttons, button)
        yOffset = yOffset - buttonHeight - 2
    end

        local totalHeight = math.abs(yOffset) + 6
        menu.content:SetWidth(buttonWidth)
        menu.content:SetHeight(totalHeight)
        menu:SetHeight(math.min(totalHeight, maxMenuHeight))
        local maxScroll = totalHeight - menu:GetHeight()
        if maxScroll > 2 then
            scrollbar:Show()
            scrollbar:SetMinMaxValues(0, maxScroll)
            local visibleRatio = menu:GetHeight() / totalHeight
            local thumbHeight = math.max(20, menu:GetHeight() * visibleRatio)
            if thumb then
                thumb:SetHeight(thumbHeight)
            end
        else
            scrollbar:Hide()
            scrollbar:SetValue(0)
            scrollFrame:SetVerticalScroll(0)
        end

        dropdown:UpdateLabel()
        positionFloatingMenu(menu, dropdown)
        menu:Show()
        menu:Raise()
        arrow:SetRotation(0)
    end)
    dropdown:SetScript("OnHide", function()
        menu:Hide()
    end)

    return dropdown
end

local ensureMacroConfig = AA.macros.ensureConfig

local function trimName(s)
    if type(s) ~= "string" then
        return ""
    end
    return trim(s)
end

local function sortedProfileNames(profiles)
    local names = {}
    for name in pairs(profiles or {}) do
        tinsert(names, name)
    end
    tsort(names)
    return names
end

function MacroFrame:CloseAllDropdowns(except)
    for _, dropdown in ipairs(self.dropdowns) do
        if dropdown ~= except and dropdown.menu and dropdown.menu:IsShown() then
            dropdown.menu:Hide()
            dropdown.menu.scrollbar:SetValue(0)
            dropdown.menu.scrollFrame:SetVerticalScroll(0)
            if dropdown.menu.searchBox then
                dropdown.menu.searchBox:SetText("")
                dropdown.menu.searchBox:ClearFocus()
            end
            if dropdown.arrow then
                dropdown.arrow:SetRotation(math.rad(90))
            end
        end
    end
end

function MacroFrame:RegisterDropdown(dropdown)
    tinsert(self.dropdowns, dropdown)
end

function MacroFrame:GetSelectedProfileName()
    local macros = ensureMacroConfig()
    return macros.ui and macros.ui.selectedProfile or "Default"
end

function MacroFrame:SetSelectedProfileName(name)
    local macros = ensureMacroConfig()
    macros.ui = macros.ui or {}
    macros.ui.selectedProfile = name
end

function MacroFrame:GetSelectedProfile()
    local macros = ensureMacroConfig()
    local name = self:GetSelectedProfileName()
    local profile = macros.profiles and macros.profiles[name]
    if not profile then
        local names = sortedProfileNames(macros.profiles)
        name = names[1] or "Default"
        self:SetSelectedProfileName(name)
        profile = macros.profiles[name]
    end
    profile.bindings = profile.bindings or {}
    return macros, name, profile
end

function MacroFrame:BuildProfileOptions()
    local macros = ensureMacroConfig()
    local opts = {}
    local names = sortedProfileNames(macros.profiles)
    for _, name in ipairs(names) do
        tinsert(opts, { label = name, value = name })
    end
    if #opts == 0 then
        tinsert(opts, { label = "Default", value = "Default" })
    end
    return opts
end

function MacroFrame:IsProfileActive(profileName)
    local macros = ensureMacroConfig()
    for _, name in ipairs(macros.activeProfiles or {}) do
        if name == profileName then
            return true
        end
    end
    return false
end

function MacroFrame:SetProfileActive(profileName, active)
    local macros = ensureMacroConfig()
    macros.activeProfiles = macros.activeProfiles or {}
    if active then
        for _, name in ipairs(macros.activeProfiles) do
            if name == profileName then
                AA.macros.refreshBindings()
                return
            end
        end
        tinsert(macros.activeProfiles, profileName)
    else
        for i = #macros.activeProfiles, 1, -1 do
            if macros.activeProfiles[i] == profileName then
                tremove(macros.activeProfiles, i)
            end
        end
    end
    AA.macros.refreshBindings()
end

function MacroFrame:GetActiveProfilesLabel()
    local macros = ensureMacroConfig()
    local active = macros.activeProfiles or {}
    if #active == 0 then
        return t("none")
    end
    if #active == 1 then
        return active[1]
    end
    return active[1] .. " +" .. tostring(#active - 1)
end

function MacroFrame:RefreshProfileDropdown()
    if not self.profileDropdown then
        return
    end
    local macros, selectedName = self:GetSelectedProfile()
    local opts = self:BuildProfileOptions()
    self.profileDropdown.options = opts

    local selectedOpt = findOptionByValue(opts, selectedName) or opts[1]
    self.profileDropdown:SetSelected(selectedOpt)
end

function MacroFrame:RefreshActiveProfiles()
    if not self.activeProfilesDropdown then
        return
    end
    self.activeProfilesDropdown:UpdateLabel()
end

function MacroFrame:ShowNameModal(titleText, initialValue, onConfirm)
    if not self.nameModal then
        return
    end
    self.nameModalTitle:SetText(titleText)
    self.nameModalEdit:SetText(initialValue or "")
    self.nameModalEdit:SetCursorPosition((initialValue or ""):len())
    self.nameModal.onConfirm = onConfirm
    self.nameModal:Show()
    self.nameModalEdit:SetFocus()
end

function MacroFrame:ShowConfirmModal(messageText, onConfirm)
    if not self.confirmModal then
        return
    end
    self.confirmModalText:SetText(messageText)
    self.confirmModal.onConfirm = onConfirm
    self.confirmModal:Show()
end

function MacroFrame:CreateNewProfile()
    local title = t("macro_profile_name_prompt")
    self:ShowNameModal(title, "", function(name)
        name = trimName(name)
        if name == "" then
            enginePrint(t("macro_profile_empty_name"))
            return
        end

        local macros = ensureMacroConfig()
        if macros.profiles[name] then
            enginePrint(t("macro_profile_exists"))
            return
        end

        macros.profiles[name] = { bindings = {} }
        self:SetSelectedProfileName(name)
        self:SetProfileActive(name, true)
        self:RefreshProfileDropdown()
        self:RefreshActiveProfiles()
        self:RefreshRows()
    end)
end

function MacroFrame:RenameSelectedProfile()
    local macros, oldName = self:GetSelectedProfile()
    local title = t("macro_profile_name_prompt")
    self:ShowNameModal(title, oldName, function(newName)
        newName = trimName(newName)
        if newName == "" then
            enginePrint(t("macro_profile_empty_name"))
            return
        end
        if newName == oldName then
            return
        end
        if macros.profiles[newName] then
            enginePrint(t("macro_profile_exists"))
            return
        end

        macros.profiles[newName] = macros.profiles[oldName]
        macros.profiles[oldName] = nil

        for i, activeName in ipairs(macros.activeProfiles or {}) do
            if activeName == oldName then
                macros.activeProfiles[i] = newName
            end
        end

        self:SetSelectedProfileName(newName)
        self:RefreshProfileDropdown()
        self:RefreshActiveProfiles()
        self:RefreshRows()
        AA.macros.refreshBindings()
    end)
end

function MacroFrame:DeleteSelectedProfile()
    local macros, name = self:GetSelectedProfile()
    local msg = t("macro_confirm_delete_profile") .. " '" .. name .. "'?"
    self:ShowConfirmModal(msg, function()
        macros.profiles[name] = nil
        for i = #macros.activeProfiles, 1, -1 do
            if macros.activeProfiles[i] == name then
                tremove(macros.activeProfiles, i)
            end
        end

        if next(macros.profiles) == nil then
            macros.profiles.Default = { bindings = {} }
        end

        local names = sortedProfileNames(macros.profiles)
        local newSelected = names[1] or "Default"
        self:SetSelectedProfileName(newSelected)

        self:RefreshProfileDropdown()
        self:RefreshActiveProfiles()
        self:RefreshRows()
        AA.macros.refreshBindings()
    end)
end

function MacroFrame:AddBinding()
    local _, __2, profile = self:GetSelectedProfile()
    local defaultKey = keyOptions[1].value
    tinsert(profile.bindings, {
        enabled = true,
        modMask = 0,
        key = defaultKey,
        command = ""
    })

    AA.macros.refreshBindings()
    self:RefreshRows()
end

function MacroFrame:RemoveBinding(binding)
    local _, __2, profile = self:GetSelectedProfile()
    for i, existing in ipairs(profile.bindings or {}) do
        if existing == binding then
            tremove(profile.bindings, i)
            break
        end
    end

    AA.macros.refreshBindings()
    self:RefreshRows()
end

function MacroFrame:LayoutRow(row, width)
    local spacing = 6
    local checkboxWidth = 18
    local modWidth = 80
    local keyWidth = 90
    local deleteWidth = 16

    local usable = width - (checkboxWidth + modWidth + modWidth + keyWidth + deleteWidth + (spacing * 5))
    local commandWidth = math.max(120, usable)

    local x = 0
    row.checkbox:ClearAllPoints()
    row.checkbox:SetPoint("LEFT", row.frame, "LEFT", x, 0)
    x = x + checkboxWidth + spacing

    row.mod1Dropdown:ClearAllPoints()
    row.mod1Dropdown:SetPoint("LEFT", row.frame, "LEFT", x, 0)
    row.mod1Dropdown:SetWidth(modWidth)
    x = x + modWidth + spacing

    row.mod2Dropdown:ClearAllPoints()
    row.mod2Dropdown:SetPoint("LEFT", row.frame, "LEFT", x, 0)
    row.mod2Dropdown:SetWidth(modWidth)
    x = x + modWidth + spacing

    row.keyDropdown:ClearAllPoints()
    row.keyDropdown:SetPoint("LEFT", row.frame, "LEFT", x, 0)
    row.keyDropdown:SetWidth(keyWidth)
    x = x + keyWidth + spacing

    row.commandBox:ClearAllPoints()
    row.commandBox:SetPoint("LEFT", row.frame, "LEFT", x, 0)
    row.commandBox:SetWidth(commandWidth)
    x = x + commandWidth + spacing

    row.deleteBtn:ClearAllPoints()
    row.deleteBtn:SetPoint("LEFT", row.frame, "LEFT", x, 0)
end

function MacroFrame:LayoutHeader(width)
    local spacing = 6
    local checkboxWidth = 18
    local modWidth = 80
    local keyWidth = 90
    local deleteWidth = 16

    local usable = width - (checkboxWidth + modWidth + modWidth + keyWidth + deleteWidth + (spacing * 5))
    local commandWidth = math.max(120, usable)

    local x = 0
    self.headerOn:ClearAllPoints()
    self.headerOn:SetPoint("LEFT", self.header, "LEFT", x, 0)
    x = x + checkboxWidth + spacing

    self.headerMod1:ClearAllPoints()
    self.headerMod1:SetPoint("LEFT", self.header, "LEFT", x, 0)
    self.headerMod1:SetWidth(modWidth)
    x = x + modWidth + spacing

    self.headerMod2:ClearAllPoints()
    self.headerMod2:SetPoint("LEFT", self.header, "LEFT", x, 0)
    self.headerMod2:SetWidth(modWidth)
    x = x + modWidth + spacing

    self.headerKey:ClearAllPoints()
    self.headerKey:SetPoint("LEFT", self.header, "LEFT", x, 0)
    self.headerKey:SetWidth(keyWidth)
    x = x + keyWidth + spacing

    self.headerCmd:ClearAllPoints()
    self.headerCmd:SetPoint("LEFT", self.header, "LEFT", x, 0)
    self.headerCmd:SetWidth(commandWidth)
    x = x + commandWidth + spacing

    self.headerDel:ClearAllPoints()
    self.headerDel:SetPoint("LEFT", self.header, "LEFT", x, 0)
end

function MacroFrame:Relayout()
    local containerWidth = self.scrollContainer and self.scrollContainer:GetWidth() or 0
    if not containerWidth or containerWidth <= 0 then
        containerWidth = 520
    end

    local width = containerWidth - 10
    self.scrollContent:SetWidth(width)
    self:LayoutHeader(width)

    for _, row in ipairs(self.rows) do
        self:LayoutRow(row, width)
    end
end

function MacroFrame:CreateRow(parent)
    local row = {}

    local frame = CreateFrame("Frame", nil, parent)
    row.frame = frame
    frame:EnableMouse(true)
    styleRowFrame(self.ui, frame, { bgAlpha = 0 })

    local checkbox = createCheckbox(self.ui, frame, function(checked)
        row.binding.enabled = checked
        AA.macros.refreshBindings()
    end)
    row.checkbox = checkbox

    local closeOthers = function(dropdown)
        self:CloseAllDropdowns(dropdown)
    end

    local function applyCombo()
        local mod1 = row.mod1Dropdown.selected.value
        local mod2 = row.mod2Dropdown.selected.value
        if mod1 ~= 0 and mod1 == mod2 then
            mod2 = 0
            row.mod2Dropdown:SetSelected(findOptionByValue(modifierOptions, 0))
        end
        local modMask = bor(mod1, mod2)
        local key = row.keyDropdown.selected.value

        row.binding.modMask = modMask
        row.binding.key = key
        row.lastModMask = modMask
        row.lastKey = key
        AA.macros.refreshBindings()
    end
    row.applyCombo = applyCombo

    local mod1Dropdown = createDropdown(self.ui, frame, 80, modifierOptions, function()
        applyCombo()
    end, closeOthers)
    row.mod1Dropdown = mod1Dropdown
    self:RegisterDropdown(mod1Dropdown)

    local mod2Dropdown = createDropdown(self.ui, frame, 80, modifierOptions, function()
        applyCombo()
    end, closeOthers)
    row.mod2Dropdown = mod2Dropdown
    self:RegisterDropdown(mod2Dropdown)

    local keyDropdown = createDropdown(self.ui, frame, 90, keyOptions, function()
        applyCombo()
    end, closeOthers, true)
    row.keyDropdown = keyDropdown
    self:RegisterDropdown(keyDropdown)

    local editBox = guiWidgets.CreateInput(self.ui, frame, {
        height = 22,
        padding = 6,
        maxLetters = 120,
        placeholder = "e.g. toggle",
        onBlur = function(text) row.binding.command = trim(text) end,
        onEnter = function(self_2)
            row.binding.command = trim(self_2:GetText())
            self_2:ClearFocus()
        end,
    })
    row.commandBox = editBox

    local deleteBtn = createTextButton(self.ui, frame, "X", 16, 16, "danger")
    deleteBtn:SetScript("OnClick", function()
        self:RemoveBinding(row.binding)
    end)
    row.deleteBtn = deleteBtn

    frame:SetScript("OnMouseDown", function()
        self:CloseAllDropdowns()
    end)

    return row
end

function MacroFrame:BindRow(row, binding)
    row.binding = binding
    row.lastModMask = tonumber(binding.modMask) or 0
    row.lastKey = tonumber(binding.key) or keyOptions[1].value

    row.checkbox:SetChecked(binding.enabled ~= false)

    local mod1Value, mod2Value = splitModMask(row.lastModMask)
    row.mod1Dropdown:SetSelected(findOptionByValue(modifierOptions, mod1Value))
    row.mod2Dropdown:SetSelected(findOptionByValue(modifierOptions, mod2Value))
    row.keyDropdown:SetSelected(findOptionByValue(keyOptions, row.lastKey))

    local initialCommand = type(binding.command) == "string" and binding.command or ""
    row.commandBox:SetText(initialCommand)
    row.commandBox:SetCursorPosition(initialCommand:len())
end

function MacroFrame:RefreshRows()
    if not self.rowPool then
        self.rowPool = {}
    end

    for _, row in ipairs(self.rowPool) do
        row.commandBox:ClearFocus()
    end

    self:CloseAllDropdowns()

    local __2, __3, profile = self:GetSelectedProfile()
    profile.bindings = profile.bindings or {}

    local yOffset = 0
    local rowHeight = 24
    local rowSpacing = 6

    local containerWidth = self.scrollContainer and self.scrollContainer:GetWidth() or self.scrollFrame:GetWidth()
    if not containerWidth or containerWidth <= 0 then
        containerWidth = 520
    end
    self.scrollContent:SetWidth(containerWidth - 10)
    self:LayoutHeader(containerWidth - 10)

    self.rows = {}

    for i, binding in ipairs(profile.bindings) do
        local row = self.rowPool[i]
        if not row then
            row = self:CreateRow(self.scrollContent)
            self.rowPool[i] = row
        end

        self:BindRow(row, binding)
        row.frame:Show()
        row.frame:ClearAllPoints()
        row.frame:SetPoint("TOPLEFT", self.scrollContent, "TOPLEFT", 0, -yOffset)
        row.frame:SetPoint("TOPRIGHT", self.scrollContent, "TOPRIGHT", 0, -yOffset)
        row.frame:SetHeight(rowHeight)
        self:LayoutRow(row, containerWidth - 10)
        tinsert(self.rows, row)
        yOffset = yOffset + rowHeight + rowSpacing
    end

    for i = #profile.bindings + 1, #self.rowPool do
        local row = self.rowPool[i]
        row.binding = nil
        row.frame:Hide()
    end

    self.scrollContent:SetHeight(math.max(1, yOffset))
    if self.UpdateScroll then
        self:UpdateScroll()
    end
end

function MacroFrame:CreateFrame()
    local ui = AA.gui
    self.ui = ui
    self.rows = {}
    self.rowPool = {}
    self.dropdowns = {}

    local frame = CreateFrame("Frame", nil, UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    self.frame = frame
    frame:SetSize(560, 420)
    frame:SetPoint("CENTER")
    frame:SetFrameStrata("HIGH")
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:Hide()

    if BackdropTemplateMixin then
        Mixin(frame, BackdropTemplateMixin)
    end
    frame:SetBackdrop(ui.backdrops.main)
    local bgR, bgG, bgB, bgA = unpack(ui.colors.background)
    frame:SetBackdropColor(bgR, bgG, bgB, bgA)
    frame:SetBackdropBorderColor(bgR, bgG, bgB, bgA)

    guiWidgets.CreateBackgroundLogo(frame, 200, 0.15)

    local title = frame:CreateFontString(nil, "OVERLAY")
    title:SetFont(font, 14, "")
    title:SetPoint("CENTER", frame, "TOP", 0, -14)
    title:SetText(t("macro_title"))
    title:SetTextColor(1, 1, 1, 1)
    self.title = title

    local hintText = frame:CreateFontString(nil, "OVERLAY")
    hintText:SetFont(font, 9, "OUTLINE")
    hintText:SetPoint("TOP", title, "BOTTOM", 0, -4)
    hintText:SetTextColor(0.5, 0.5, 0.5, 0.8)
    self.hintText = hintText

    local closeBtn = guiWidgets.CreateWindowCloseButton(frame, function()
        frame:Hide()
    end)
    closeBtn:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -4, -4)

    local profilePanel = CreateFrame("Frame", nil, frame)
    profilePanel:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, -62)
    profilePanel:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -30, -50)
    profilePanel:SetHeight(96)
    profilePanel:EnableMouse(true)
    styleControlFrame(ui, profilePanel, { bgAlpha = 0.2, hover = false, borderAlpha = 0.35 })
    self.profilePanel = profilePanel

    local editProfileLabel = profilePanel:CreateFontString(nil, "OVERLAY")
    editProfileLabel:SetFont(font, 9, "OUTLINE")
    editProfileLabel:SetPoint("TOPLEFT", profilePanel, "TOPLEFT", 6, -22)
    editProfileLabel:SetText(t("macro_edit_profile"))
    editProfileLabel:SetTextColor(0.6, 0.6, 0.6, 1)

    local closeOthers = function(dropdown)
        self:CloseAllDropdowns(dropdown)
    end

    local profileDropdown = createDropdown(ui, profilePanel, 170, self:BuildProfileOptions(), function(option)
        self:SetSelectedProfileName(option.value)
        self:SetProfileActive(option.value, true)
        self:RefreshActiveProfiles()
        self:RefreshRows()
    end, closeOthers)
    profileDropdown:ClearAllPoints()
    profileDropdown:SetPoint("TOPLEFT", profilePanel, "TOPLEFT", 90, -18)
    self.profileDropdown = profileDropdown
    self:RegisterDropdown(profileDropdown)

    local newProfileBtn = createTextButton(ui, profilePanel, t("macro_profile_new"), 55, 18, "success")
    local renameProfileBtn = createTextButton(ui, profilePanel, t("macro_profile_rename"), 65, 18, "info")
    local deleteProfileBtn = createTextButton(ui, profilePanel, t("macro_profile_delete"), 60, 18, "danger")

    -- Right-align the buttons and stretch the dropdown to fill the remaining space.
    deleteProfileBtn:SetPoint("TOPRIGHT", profilePanel, "TOPRIGHT", -6, -18)
    renameProfileBtn:SetPoint("RIGHT", deleteProfileBtn, "LEFT", -6, 0)
    newProfileBtn:SetPoint("RIGHT", renameProfileBtn, "LEFT", -6, 0)
    newProfileBtn:SetPoint("TOP", deleteProfileBtn, "TOP", 0, 0)
    renameProfileBtn:SetPoint("TOP", deleteProfileBtn, "TOP", 0, 0)

    profileDropdown:SetPoint("RIGHT", newProfileBtn, "LEFT", -6, 0)

    newProfileBtn:SetScript("OnClick", function()
        self:CreateNewProfile()
    end)
    renameProfileBtn:SetScript("OnClick", function()
        self:RenameSelectedProfile()
    end)
    deleteProfileBtn:SetScript("OnClick", function()
        self:DeleteSelectedProfile()
    end)

    local activeProfilesLabel = profilePanel:CreateFontString(nil, "OVERLAY")
    activeProfilesLabel:SetFont(font, 9, "OUTLINE")
    activeProfilesLabel:SetPoint("TOPLEFT", profilePanel, "TOPLEFT", 6, -66)
    activeProfilesLabel:SetText(t("macro_active_profiles"))
    activeProfilesLabel:SetTextColor(0.6, 0.6, 0.6, 1)

    local activeProfilesDropdown = createMultiSelectDropdown(
        ui,
        profilePanel,
        360,
        function()
            return self:BuildProfileOptions()
        end,
        function(value)
            return self:IsProfileActive(value)
        end,
        function(value, checked)
            self:SetProfileActive(value, checked)
        end,
        function()
            return self:GetActiveProfilesLabel()
        end,
        closeOthers
    )
    activeProfilesDropdown:SetPoint("TOPLEFT", profilePanel, "TOPLEFT", 90, -62)
    activeProfilesDropdown:SetPoint("TOPRIGHT", profilePanel, "TOPRIGHT", -6, -62)
    self.activeProfilesDropdown = activeProfilesDropdown
    self:RegisterDropdown(activeProfilesDropdown)

    local addBtn = createTextButton(ui, frame, t("macro_add_macro"), 90, 18, "success")
    addBtn:SetPoint("TOPLEFT", profilePanel, "BOTTOMLEFT", 0, -10)
    addBtn:SetScript("OnClick", function()
        self:AddBinding()
    end)

    local alertCheckbox = createCheckbox(ui, frame, function(checked)
        AA.saved.macro_alert_on_press = checked
    end)
    alertCheckbox:SetPoint("LEFT", addBtn, "RIGHT", 16, 0)
    alertCheckbox:SetChecked(AA.saved.macro_alert_on_press == true)

    local alertLabel = frame:CreateFontString(nil, "OVERLAY")
    alertLabel:SetFont(font, 9, "OUTLINE")
    alertLabel:SetPoint("LEFT", alertCheckbox, "RIGHT", 6, 0)
    alertLabel:SetText("Alert on press")
    alertLabel:SetTextColor(0.6, 0.6, 0.6, 1)

    -- Profile name modal (new/rename).
    local nameModal = CreateFrame("Frame", nil, frame, BackdropTemplateMixin and "BackdropTemplate" or nil)
    self.nameModal = nameModal
    nameModal:SetSize(320, 140)
    nameModal:SetPoint("CENTER", frame, "CENTER", 0, 0)
    nameModal:SetFrameStrata("FULLSCREEN")
    nameModal:SetToplevel(true)
    nameModal:EnableMouse(true)
    nameModal:Hide()
    nameModal:SetBackdrop(ui.backdrops.main)
    nameModal:SetBackdropColor(bgR, bgG, bgB, math.min(1, bgA + 0.2))
    nameModal:SetBackdropBorderColor(bgR, bgG, bgB, 1)

    local nameTitle = nameModal:CreateFontString(nil, "OVERLAY")
    nameTitle:SetFont(font, 12, "")
    nameTitle:SetPoint("TOP", nameModal, "TOP", 0, -12)
    nameTitle:SetTextColor(1, 1, 1, 1)
    self.nameModalTitle = nameTitle

    local nameEdit = guiWidgets.CreateInput(ui, nameModal, {
        height = 24,
        maxLetters = 64,
    })
    nameEdit:SetPoint("TOPLEFT", nameModal, "TOPLEFT", 20, -44)
    nameEdit:SetPoint("TOPRIGHT", nameModal, "TOPRIGHT", -20, -44)
    self.nameModalEdit = nameEdit

    local okBtn = createTextButton(ui, nameModal, t("macro_ok"), 70, 20, "success")
    okBtn:SetPoint("BOTTOMRIGHT", nameModal, "BOTTOMRIGHT", -18, 16)
    okBtn:SetScript("OnClick", function()
        local cb = nameModal.onConfirm
        nameModal:Hide()
        nameEdit:ClearFocus()
        if cb then
            cb(nameEdit:GetText() or "")
        end
    end)

    local cancelBtn = createTextButton(ui, nameModal, t("macro_cancel"), 70, 20, "danger")
    cancelBtn:SetPoint("RIGHT", okBtn, "LEFT", -8, 0)
    cancelBtn:SetScript("OnClick", function()
        nameModal.onConfirm = nil
        nameModal:Hide()
        nameEdit:ClearFocus()
    end)

    nameEdit:SetScript("OnEnterPressed", function() okBtn:Click() end)
    nameEdit:SetScript("OnEscapePressed", function() cancelBtn:Click() end)

    -- Confirm modal (delete).
    local confirmModal = CreateFrame("Frame", nil, frame, BackdropTemplateMixin and "BackdropTemplate" or nil)
    self.confirmModal = confirmModal
    confirmModal:SetSize(340, 140)
    confirmModal:SetPoint("CENTER", frame, "CENTER", 0, 0)
    confirmModal:SetFrameStrata("FULLSCREEN")
    confirmModal:SetToplevel(true)
    confirmModal:EnableMouse(true)
    confirmModal:Hide()
    confirmModal:SetBackdrop(ui.backdrops.main)
    confirmModal:SetBackdropColor(bgR, bgG, bgB, math.min(1, bgA + 0.2))
    confirmModal:SetBackdropBorderColor(bgR, bgG, bgB, 1)

    local confirmText = confirmModal:CreateFontString(nil, "OVERLAY")
    confirmText:SetFont(font, 11, "")
    confirmText:SetPoint("TOPLEFT", confirmModal, "TOPLEFT", 18, -18)
    confirmText:SetPoint("TOPRIGHT", confirmModal, "TOPRIGHT", -18, -18)
    confirmText:SetJustifyH("LEFT")
    confirmText:SetJustifyV("TOP")
    confirmText:SetTextColor(1, 1, 1, 1)
    confirmText:SetWordWrap(true)
    self.confirmModalText = confirmText

    local yesBtn = createTextButton(ui, confirmModal, t("macro_yes"), 70, 20, "danger")
    yesBtn:SetPoint("BOTTOMRIGHT", confirmModal, "BOTTOMRIGHT", -18, 16)
    yesBtn:SetScript("OnClick", function()
        local cb = confirmModal.onConfirm
        confirmModal.onConfirm = nil
        confirmModal:Hide()
        if cb then
            cb()
        end
    end)

    local noBtn = createTextButton(ui, confirmModal, t("macro_no"), 70, 20, "info")
    noBtn:SetPoint("RIGHT", yesBtn, "LEFT", -8, 0)
    noBtn:SetScript("OnClick", function()
        confirmModal.onConfirm = nil
        confirmModal:Hide()
    end)

    local function stopMoving()
        frame:StopMovingOrSizing()
    end

    local dragHandle = CreateFrame("Frame", nil, frame)
    dragHandle:SetPoint("TOPLEFT", frame, "TOPLEFT", 30, 0)
    dragHandle:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -26, 0)
    dragHandle:SetHeight(32)
    dragHandle:EnableMouse(true)
    dragHandle:SetFrameLevel(frame:GetFrameLevel() + 20)
    dragHandle:RegisterForDrag("LeftButton")
    dragHandle:SetScript("OnDragStart", function()
        frame:StartMoving()
    end)
    dragHandle:SetScript("OnDragStop", stopMoving)

    local header = CreateFrame("Frame", nil, frame)
    header:SetPoint("TOPLEFT", profilePanel, "BOTTOMLEFT", 0, -34)
    header:SetPoint("TOPRIGHT", profilePanel, "BOTTOMRIGHT", 0, -34)
    header:SetHeight(16)
    self.header = header

    local headerOn = header:CreateFontString(nil, "OVERLAY")
    headerOn:SetFont(font, 9, "OUTLINE")
    headerOn:SetText(t("macro_header_on"))
    headerOn:SetTextColor(0.6, 0.6, 0.6, 1)
    self.headerOn = headerOn

    local headerMod1 = header:CreateFontString(nil, "OVERLAY")
    headerMod1:SetFont(font, 9, "OUTLINE")
    headerMod1:SetText(t("macro_header_mod1"))
    headerMod1:SetTextColor(0.6, 0.6, 0.6, 1)
    self.headerMod1 = headerMod1

    local headerMod2 = header:CreateFontString(nil, "OVERLAY")
    headerMod2:SetFont(font, 9, "OUTLINE")
    headerMod2:SetText(t("macro_header_mod2"))
    headerMod2:SetTextColor(0.6, 0.6, 0.6, 1)
    self.headerMod2 = headerMod2

    local headerKey = header:CreateFontString(nil, "OVERLAY")
    headerKey:SetFont(font, 9, "OUTLINE")
    headerKey:SetText(t("macro_header_key"))
    headerKey:SetTextColor(0.6, 0.6, 0.6, 1)
    self.headerKey = headerKey

    local headerCmd = header:CreateFontString(nil, "OVERLAY")
    headerCmd:SetFont(font, 9, "OUTLINE")
    headerCmd:SetText(t("macro_header_command"))
    headerCmd:SetTextColor(0.6, 0.6, 0.6, 1)
    self.headerCmd = headerCmd

    local headerDel = header:CreateFontString(nil, "OVERLAY")
    headerDel:SetFont(font, 9, "OUTLINE")
    headerDel:SetText("")
    headerDel:SetTextColor(0.6, 0.6, 0.6, 1)
    self.headerDel = headerDel

    local container = CreateFrame("Frame", nil, frame)
    container:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 0, -6)
    container:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -10, 10)
    self.scrollContainer = container
    container:EnableMouse(true)
    container:SetScript("OnMouseDown", function()
        self:CloseAllDropdowns()
    end)

    local scrollFrame = CreateFrame("ScrollFrame", nil, container)
    scrollFrame:SetPoint("TOPLEFT")
    scrollFrame:SetPoint("BOTTOMRIGHT")
    scrollFrame:EnableMouseWheel(true)
    self.scrollFrame = scrollFrame

    local scrollContent = CreateFrame("Frame", nil, scrollFrame)
    scrollContent:SetHeight(1)
    scrollFrame:SetScrollChild(scrollContent)
    self.scrollContent = scrollContent

    After(0.1, function()
        if frame:IsShown() then
            self:Relayout()
        end
    end)

    local scrollbar = CreateFrame("Slider", nil, container)
    self.scrollbar = scrollbar
    if BackdropTemplateMixin then
        Mixin(scrollbar, BackdropTemplateMixin)
    end

    scrollbar:ClearAllPoints()
    scrollbar:SetPoint("TOP", container, "TOP", 0, -5)
    scrollbar:SetPoint("BOTTOM", container, "BOTTOM", 0, 5)
    scrollbar:SetPoint("RIGHT", container, "RIGHT", -5, 0)
    scrollbar:SetFrameStrata("HIGH")
    scrollbar:SetFrameLevel(frame:GetFrameLevel() + 30)
    scrollbar:SetOrientation("VERTICAL")
    scrollbar:SetThumbTexture("Interface\\Buttons\\WHITE8X8")
    styleScrollbar(ui, scrollbar, { thumbWidth = 2, scrollbarWidth = 3, borderAlpha = 0.6 })
    local thumb = scrollbar:GetThumbTexture()

    scrollbar:SetHeight(container:GetHeight() - 10)
    scrollbar:SetMinMaxValues(0, 0)
    scrollbar:SetValue(0)
    scrollbar:SetValueStep(20)
    scrollbar:EnableMouse(true)
    scrollbar:Enable()
    scrollbar:Hide()

    local function UpdateScroll()
        local contentHeight = self.scrollContent:GetHeight()
        local containerHeight = container:GetHeight()
        if contentHeight > containerHeight then
            scrollbar:Show()
            local maxScroll = contentHeight - containerHeight
            scrollbar:SetMinMaxValues(0, maxScroll)
            local thumbHeight = math.max(20, (containerHeight / contentHeight) * containerHeight)
            if scrollbar.Thumb then
                scrollbar.Thumb:SetHeight(thumbHeight)
            elseif thumb then
                thumb:SetHeight(thumbHeight)
            end
        else
            scrollbar:Hide()
            scrollbar:SetValue(0)
            scrollFrame:SetVerticalScroll(0)
        end
    end
    self.UpdateScroll = UpdateScroll

    scrollFrame:SetScript("OnMouseWheel", function(_, delta)
        self:CloseAllDropdowns()
        if scrollbar:IsShown() then
            local current = scrollbar:GetValue()
            local min, max = scrollbar:GetMinMaxValues()
            local new = math.min(math.max(min, current - (delta * 30)), max)
            scrollbar:SetValue(new)
        end
    end)

    scrollbar:SetScript("OnValueChanged", function(_, value)
        scrollFrame:SetVerticalScroll(value)
    end)

    -- Keep any dropdowns registered earlier (profile dropdown). The row pools can be refreshed.
    self.rows = self.rows or {}
    self.rowPool = self.rowPool or {}
    self.dropdowns = self.dropdowns or {}

    if not worldHooked then
        worldHooked = true
        WorldFrame:HookScript("OnMouseDown", function()
            if frame:IsShown() then
                self:CloseAllDropdowns()
            end
        end)
    end

    frame:SetScript("OnShow", function()
        ensureMacroConfig()
        self.hintText:SetText(t("macro_command_hint"))
        self:RefreshProfileDropdown()
        self:RefreshActiveProfiles()
        self:RefreshRows()
        After(0.05, function()
            if frame:IsShown() then
                self:Relayout()
            end
        end)
    end)

    frame:SetScript("OnHide", function()
        for _, row in ipairs(self.rows) do
            row.binding.command = trim(row.commandBox:GetText() or "")
        end
        self:CloseAllDropdowns()
        SaveConfig()
    end)
end

function MacroFrame:Toggle()
    if not self.frame then
        self:CreateFrame()
    end

    if self.frame:IsShown() then
        self.frame:Hide()
    else
        self.frame:Show()
    end
end

local function getMacroFrame()
    if macroFrameInstance then
        return macroFrameInstance
    end

    local instance = setmetatable({}, MacroFrame)
    instance:CreateFrame()
    macroFrameInstance = instance
    return instance
end

AA.AddSlashCallback(function(arg)
    if arg:lower() ~= "macros" then
        return
    end

    local frame = getMacroFrame()
    frame:Toggle()
end)
