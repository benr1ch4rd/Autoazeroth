-- PORTED TO AA -- aa/ported/interface/gui/list.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/interface/gui/list.lua.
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
-- A horizontal slider with the three labels OptionsSliderTemplate would give it (.Low / .High /
-- .Text), built by hand: that template names its children from the parent, which writes
-- TopLow / TopHigh / UIParentLow... into _G even when the slider itself is anonymous.
local function plainSlider(parent)
    local s = CreateFrame("Slider", nil, parent)
    s:SetOrientation("HORIZONTAL")
    s:SetThumbTexture("Interface\Buttons\UI-SliderBar-Button-Horizontal")
    s.Low = s:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    s.High = s:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
    s.Text = s:CreateFontString(nil, "ARTWORK", "GameFontNormal")
    s.Low:SetPoint("TOPLEFT", s, "BOTTOMLEFT", 0, 3)
    s.High:SetPoint("TOPRIGHT", s, "BOTTOMRIGHT", 0, 3)
    s.Text:SetPoint("BOTTOM", s, "TOP", 0, 0)
    return s
end


local ListFrame = {}
ListFrame.__index = ListFrame

local font = AA._font
local guiWidgets = AA.guiWidgets

local function createTextButton(ui, parent, label, width, height, textColor)
    return guiWidgets.CreateTextButton(ui, parent, label, width, height, textColor)
end

local function createCheckbox(ui, parent, onToggle)
    return guiWidgets.CreateCheckbox(ui, parent, onToggle)
end

local function styleControlFrame(ui, frame, opts)
    return guiWidgets.StyleControlFrame(ui, frame, opts)
end

local function styleRowFrame(ui, frame, opts)
    return guiWidgets.StyleRowFrame(ui, frame, opts)
end

local function styleDropdownFrame(ui, frame)
    styleControlFrame(ui, frame, { bgAlpha = 1, hoverAlpha = 1, borderAlpha = 0.5 })
end

local function styleMenuFrame(ui, frame)
    styleControlFrame(ui, frame, { bgAlpha = 0.95, hover = false, borderAlpha = 0.5 })
end

local function styleMenuButton(ui, frame)
    styleControlFrame(ui, frame, { bgAlpha = 1, hoverAlpha = 1, borderAlpha = 0 })
end

-- Helper functions
local function trim(s)
    return s:match("^%s*(.-)%s*$")
end

-- Helper to get spell name and icon
local function GetSpellInfo(spellId)
    local name = AA.dep.GetSpellInfo(spellId)
    local icon = AA.dep.GetSpellIcon(spellId)
    return name or "Unknown Spell", icon
end

-- Function to build cached/indexed version of a list
local function buildCachedList(profileData, indexFields)
    local cached = {}
    
    -- indexFields is now just an array of field names that need indexing
    indexFields = indexFields or {}

    -- Process all entries
    for spellId, data in pairs(profileData) do
        local numericId = tonumber(spellId) or spellId

        -- Store with both numeric and string keys for fast access
        cached[numericId] = data
        if tostring(numericId) ~= tostring(spellId) then
            cached[spellId] = data
        end
    end

    -- Build indexes for fields marked with index = true
    for i, fieldKey in ipairs(indexFields) do
        local indexName = "by" .. fieldKey:sub(1, 1):upper() .. fieldKey:sub(2) -- e.g., "class" -> "byClass"
        local index = {}

        for spellId, data in pairs(profileData) do
            -- Handle true as empty config
            local fieldValue = nil
            if type(data) == "table" then
                fieldValue = data[fieldKey]
            end
            if fieldValue then
                if not index[fieldValue] then
                    index[fieldValue] = {}
                end
                local numericId = tonumber(spellId) or spellId
                index[fieldValue][numericId] = data
                
                -- Create nested indexes for remaining fields
                for j = i + 1, #indexFields do
                    local nestedFieldKey = indexFields[j]
                    -- Handle true as empty config
                    local nestedValue = nil
                    if type(data) == "table" then
                        nestedValue = data[nestedFieldKey]
                    end
                    if nestedValue then
                        local nestedIndexName = "by" .. nestedFieldKey:sub(1, 1):upper() .. nestedFieldKey:sub(2)
                        if not index[fieldValue][nestedIndexName] then
                            index[fieldValue][nestedIndexName] = {}
                        end
                        if not index[fieldValue][nestedIndexName][nestedValue] then
                            index[fieldValue][nestedIndexName][nestedValue] = {}
                        end
                        index[fieldValue][nestedIndexName][nestedValue][numericId] = data
                    end
                end
            end
        end

        cached[indexName] = index
    end

    return cached
end

-- Runtime cache storage (not saved to disk)
local listCaches = {}

-- Function to update the cached version when list changes
local function updateListCache(varName)
    if not AA.settings.global_lists or not AA.settings.global_lists[varName] then
        return
    end

    local listData = AA.settings.global_lists[varName]
    local activeProfile = listData.activeProfile or "Master"
    
    -- Get profile data - Master uses runtime default, others use saved data
    local profileData
    if activeProfile == "Master" then
        profileData = AA.listDefaults and AA.listDefaults[varName] or {}
    else
        profileData = listData.profiles and listData.profiles[activeProfile] or {}
    end

    -- Get index fields from stored data
    local indexFields = listData.indexFields

    -- Build and store cached version in runtime cache (not in settings!)
    if not listCaches[varName] then
        listCaches[varName] = {}
    end
    listCaches[varName][activeProfile] = buildCachedList(profileData, indexFields)
end

-- Export for use in gui.lua when lists are registered
AA.updateListCache = updateListCache

-- Create a new ListFrame instance
function ListFrame:New(config, elementData, saved)
    local self_2 = setmetatable({}, ListFrame)
    local ui = AA.gui
    if not ui then
        error("List: GUI is not loaded yet")
    end

    self_2.config = config
    self_2.elementData = elementData
    self_2.fields = config.fields or {}
    self_2.var = config.var
    self_2.saved = saved
    self_2.listType = config.listType or "text"  -- Default to text for maximum compatibility
    self_2.entries = {}
    self_2.entryFrames = {}
    self_2.activeDialog = nil  -- Track currently active dialog to prevent multiple dialogs
    self_2.scale = config.scale or 1  -- Default scale like gui.lua
    self_2.ui = ui

    -- List data was already initialized by Element.List in gui.lua when lists:List() was called
    self_2.listData = AA.settings.global_lists[self_2.var]

    self_2:CreateFrame()
    return self_2
end

function ListFrame:CreateFrame()
    local ui = self.ui
    -- Main frame
    local frame = CreateFrame("Frame", nil, UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    self.frame = frame
    frame:SetSize(450, 500)
    frame:SetPoint("CENTER")
    frame:SetFrameStrata("DIALOG")
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
    frame:Hide()

    -- Apply scale like gui.lua
    frame:SetScale(self.scale)

    if BackdropTemplateMixin then
        Mixin(frame, BackdropTemplateMixin)
    end
    frame:SetBackdrop(ui.backdrops.main)
    local bgR, bgG, bgB, bgA = unpack(ui.colors.background)
    frame:SetBackdropColor(bgR, bgG, bgB, bgA)
    frame:SetBackdropBorderColor(bgR, bgG, bgB, bgA)

    guiWidgets.CreateBackgroundLogo(frame, 200, 0.15)

    -- Title text without a title bar.
    local title = frame:CreateFontString(nil, "OVERLAY")
    title:SetFont(font, 14, "")  -- Same size as main frame title
    title:SetPoint("CENTER", frame, "TOP", 0, -14)  -- Centered like main frame
    title:SetText(self.config.text or AA.t("list_manager"))
    title:SetTextColor(1, 1, 1, 1)  -- White like main UI
    self.title = title

    -- Last updated text (if provided)
    if self.config.lastUpdated then
        local lastUpdated = frame:CreateFontString(nil, "OVERLAY")
        lastUpdated:SetFont(font, 10, "OUTLINE")  -- Smaller than title with outline for visibility
        lastUpdated:SetPoint("TOP", title, "BOTTOM", 0, -2)  -- Just below title
        lastUpdated:SetText(AA.t("list_last_updated") .. " " .. self.config.lastUpdated)
        lastUpdated:SetTextColor(0.6, 0.6, 0.6, 1)  -- Muted grey color
        self.lastUpdated = lastUpdated
    end

    -- Close button (shared with inspector/macros)
    local closeBtn = guiWidgets.CreateWindowCloseButton(frame, function()
        frame:Hide()
    end)
    closeBtn:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -4, -4)

    -- Control panel
    local controlPanel = CreateFrame("Frame", nil, frame)
    controlPanel:SetHeight(40)
    local topOffset = self.config.lastUpdated and -40 or -30  -- More space if lastUpdated exists
    controlPanel:SetPoint("TOPLEFT", frame, "TOPLEFT", 5, topOffset)
    controlPanel:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -5, topOffset)
    controlPanel:EnableMouse(false)  -- Don't block clicks to children

    -- Profile dropdown
    self:CreateProfileDropdown(controlPanel)

    -- Action buttons
    self:CreateActionButtons(controlPanel)

    -- List container with scroll
    self:CreateListContainer(frame, controlPanel)

    -- Add/Edit modal (hidden by default)
    self:CreateEditModal()

    -- Import modal (hidden by default)
    self:CreateImportModal()

    -- Now create filter dropdowns after we have all UI elements
    self:CreateFilterDropdowns()

    -- Refresh the list
    self:RefreshList()

    -- Save config when the list frame closes (similar to main GUI)
    frame:HookScript("OnHide", function()
        AA.SaveConfig()
    end)
end

function ListFrame:CreateProfileDropdown(parent)
    -- Create EXACTLY like gui.lua does - simple Button frame, no template
    local dropdown = CreateFrame("Button", nil, parent)
    self.profileDropdown = dropdown
    dropdown:SetPoint("LEFT", parent, "LEFT", 5, 0)
    dropdown:SetSize(190, 30)  -- Moderate width for profile names
    dropdown:SetFrameStrata("DIALOG")  -- Match parent frame strata
    dropdown:SetFrameLevel(parent:GetFrameLevel() + 1)  -- Ensure dropdown is above parent
    dropdown:RegisterForClicks("AnyUp")  -- This is critical - matches gui.lua line 2865

    styleDropdownFrame(self.ui, dropdown)

    -- Create label like gui.lua does (line 2936)
    local label = dropdown:CreateFontString(nil, "OVERLAY")
    label:SetFont(font, 9, "")
    label:SetPoint("LEFT", dropdown, "LEFT", 10, 0)
    label:SetPoint("RIGHT", dropdown, "RIGHT", -28, 0)
    label:SetJustifyH("LEFT")
    local primaryR, primaryG, primaryB = unpack(self.ui.colors.primary or { 1, 1, 1, 1 })
    label:SetTextColor(primaryR, primaryG, primaryB, 1)
    label:SetWordWrap(false)  -- Prevent wrapping
    label:SetNonSpaceWrap(false)  -- Prevent wrapping on non-space characters
    local currentProfile = self.listData.activeProfile or "Master"
    label:SetText(currentProfile == "Master" and AA.t("list_master") or currentProfile)
    dropdown.label = label

    -- Arrow indicator matching main GUI style
    local arrow = dropdown:CreateTexture(nil, "ARTWORK")
    arrow:SetTexture("Interface\\Buttons\\WHITE8X8")
    arrow:SetSize(3, 7)
    arrow:SetRotation(math.rad(90))
    local accentR, accentG, accentB = unpack(self.ui.colors.accent or self.ui.colors.primary or { 1, 1, 1, 1 })
    arrow:SetVertexColor(accentR, accentG, accentB, 1)
    arrow:SetPoint("RIGHT", dropdown, "RIGHT", -12, 0)  -- Position like main GUI
    dropdown.arrow = arrow

    -- Menu frame matching main GUI dropdown menu style
    local menu = CreateFrame("Frame", nil, dropdown, BackdropTemplateMixin and "BackdropTemplate")
    menu:SetFrameStrata("TOOLTIP")
    menu:SetFrameLevel(dropdown:GetFrameLevel() + 10)
    menu:SetPoint("TOP", dropdown, "BOTTOM", 0, 0)  -- No gap like main GUI
    menu:SetWidth(dropdown:GetWidth())
    menu:EnableMouse(true)
    menu:Hide()
    dropdown.menu = menu

    styleMenuFrame(self.ui, menu)

    -- Store menu buttons
    menu.buttons = {}

    -- Function to populate menu
    local function UpdateMenu()
        -- Clear existing buttons
        for _, btn in ipairs(menu.buttons) do
            btn:Hide()
        end
        menu.buttons = {}

        local yOffset = -6
        local buttonHeight = 20
        local index = 0
        
        -- Add Master profile first (it's not in profiles table anymore)
        local button = CreateFrame("Button", nil, menu)
        button:SetSize(menu:GetWidth() - 6, 24)
        button:SetPoint("TOP", menu, "TOP", 0, yOffset)
        button:RegisterForClicks("AnyUp")
        button:EnableMouse(true)
        
        styleMenuButton(self.ui, button)
        
        local btnText = button:CreateFontString(nil, "OVERLAY")
        btnText:SetFont(font, 10, "")
        btnText:SetPoint("LEFT", button, "LEFT", 10, 0)
        btnText:SetPoint("RIGHT", button, "RIGHT", -10, 0)
        btnText:SetJustifyH("LEFT")
        btnText:SetWordWrap(false)
        btnText:SetNonSpaceWrap(false)
        btnText:SetText(AA.colors.orange .. AA.t("list_master") .. "|r (" .. AA.t("list_read_only") .. ")")

        button:SetScript("OnClick", function()
            self.listData.activeProfile = "Master"
            self.profileDropdown.label:SetText(AA.t("list_master"))
            AA.alert(AA.t("list_switched_to_master"), 1)
            self:RefreshList()
            menu:Hide()
        end)
        
        yOffset = yOffset - 26
        index = 1

        for profileName in pairs(self.listData.profiles) do
            index = index + 1

            -- Create button matching main GUI dropdown menu items
            local button_2 = CreateFrame("Button", nil, menu)
            button_2:SetSize(menu:GetWidth() - 6, 24)  -- Match main GUI height
            button_2:SetPoint("TOP", menu, "TOP", 0, yOffset)
            button_2:RegisterForClicks("AnyUp")
            button_2:EnableMouse(true)

            styleMenuButton(self.ui, button_2)

            -- Button text matching main GUI style
            local btnText_2 = button_2:CreateFontString(nil, "OVERLAY")
            btnText_2:SetFont(font, 10, "")
            btnText_2:SetPoint("LEFT", button_2, "LEFT", 10, 0)  -- Match main GUI indent
            btnText_2:SetPoint("RIGHT", button_2, "RIGHT", -10, 0)  -- Set right boundary to prevent overflow
            btnText_2:SetJustifyH("LEFT")
            btnText_2:SetWordWrap(false)  -- Prevent wrapping
            btnText_2:SetNonSpaceWrap(false)  -- Prevent wrapping on non-space characters
            button_2.text = btnText_2

            -- Set text and color based on selection
            -- Mark Master profile specially
            if profileName == "Master" then
                btnText_2:SetText(AA.t("list_master") .. " (" .. AA.t("list_read_only") .. ")")
                btnText_2:SetTextColor(0.7, 0.7, 1, 1)  -- Light blue for Master
            else
                btnText_2:SetText(profileName)
                btnText_2:SetTextColor(1, 1, 1, 1)  -- White for regular profiles
            end

            -- Click handler
            button_2:SetScript("OnClick", function()
                self.listData.activeProfile = profileName
                dropdown.label:SetText(profileName)  -- Update label text
                menu:Hide()

                -- Update cache when switching profiles
                updateListCache(self.var)

                -- Close add/edit modal if open
                if self.editModal and self.editModal:IsShown() then
                    self.editModal:Hide()
                end

                self:RefreshList()
            end)

            table.insert(menu.buttons, button_2)
            yOffset = yOffset - buttonHeight
        end

        -- Set menu height
        menu:SetHeight(math.abs(yOffset) + 6)
    end

    -- Simple click handler - using OnClick which works with UIPanelButtonTemplate
    dropdown:SetScript("OnClick", function(self_2)
        if menu:IsShown() then
            menu:Hide()
            arrow:SetRotation(math.rad(90))
        else
            UpdateMenu()
            menu:Show()
            arrow:SetRotation(0)  -- Point down when open (vertical)
        end
    end)

    -- Hover effects are set above in OnEnter/OnLeave handlers

    -- Hide menu when clicking outside (simplified)
    menu:SetScript("OnShow", function()
        local function HideMenu()
            if not dropdown:IsMouseOver() and not menu:IsMouseOver() then
                menu:Hide()
            end
        end
        -- Use a simple timer to check if we should hide
        C_Timer.NewTicker(0.1, function(ticker)
            if not menu:IsShown() then
                ticker:Cancel()
            else
                HideMenu()
            end
        end)
    end)

    menu:SetScript("OnHide", function()
        arrow:SetRotation(math.rad(90))
    end)
end

function ListFrame:CreateStyledButton(parent, text, width, colorType)
    return createTextButton(self.ui, parent, text, width or 60, 30, colorType)
end

function ListFrame:CreateActionButtons(parent)
    -- First row: Profile management buttons alongside profile selector
    -- New button (green - creates new profile)
    local newBtn = self:CreateStyledButton(parent, AA.t("list_new"), 45, "success")
    newBtn:SetPoint("LEFT", self.profileDropdown, "RIGHT", 10, 0)
    newBtn:SetScript("OnClick", function()
        self:CreateNewProfile()
    end)

    -- Delete button (red - destructive)
    local deleteBtn = self:CreateStyledButton(parent, AA.t("list_delete"), 55, "danger")
    deleteBtn:SetPoint("LEFT", newBtn, "RIGHT", 5, 0)
    deleteBtn:SetScript("OnClick", function()
        self:DeleteCurrentProfile()
    end)

    -- Import button (blue - data transfer)
    local importBtn = self:CreateStyledButton(parent, AA.t("list_import"), 55, "info")
    importBtn:SetPoint("LEFT", deleteBtn, "RIGHT", 5, 0)
    importBtn:SetScript("OnClick", function()
        self:ShowImportModal()
    end)

    -- Export button (blue - data transfer)
    local exportBtn = self:CreateStyledButton(parent, AA.t("list_export"), 55, "info")
    exportBtn:SetPoint("LEFT", importBtn, "RIGHT", 5, 0)
    exportBtn:SetScript("OnClick", function()
        self:ExportList()
    end)

    -- Second row panel for Search input, Default and Add Entry
    local secondRow = CreateFrame("Frame", nil, parent:GetParent())
    secondRow:SetHeight(30)
    secondRow:SetPoint("TOPLEFT", parent, "BOTTOMLEFT", 0, -5)
    secondRow:SetPoint("TOPRIGHT", parent, "BOTTOMRIGHT", 0, -5)
    self.secondControlRow = secondRow

    -- Create search input container (matching inspector/macros controls)
    local searchContainer = CreateFrame("Frame", nil, secondRow)
    searchContainer:SetPoint("LEFT", secondRow, "LEFT", 5, 0)
    searchContainer:SetSize(280, 30)  -- Wider search input
    searchContainer:EnableMouse(true)
    styleDropdownFrame(self.ui, searchContainer)

    -- Create EditBox for search input
    local searchInput = CreateFrame("EditBox", nil, searchContainer)
    searchInput:SetPoint("LEFT", searchContainer, "LEFT", 10, 0)  -- Same indent as dropdown label
    searchInput:SetPoint("RIGHT", searchContainer, "RIGHT", -10, 0)
    searchInput:SetHeight(20)
    searchInput:SetFont(font, 10, "")
    searchInput:SetTextColor(1, 1, 1, 1)
    searchInput:SetAutoFocus(false)
    searchInput:SetScript("OnEscapePressed", function(self_2)
        self_2:ClearFocus()
    end)
    searchInput:SetScript("OnEnterPressed", function(self_2)
        self_2:ClearFocus()
        self_2:GetParent():GetParent():GetParent():GetParent().listFrame:FilterList(self_2:GetText())
    end)
    searchInput:SetScript("OnTextChanged", function(self_2)
        -- Live filtering as user types (only if container exists)
        local listFrame = self_2:GetParent():GetParent():GetParent():GetParent().listFrame
        if listFrame and listFrame.container then
            listFrame:FilterList(self_2:GetText())
        end
    end)
    searchInput:SetScript("OnEditFocusGained", function(self_2)
        if self_2:GetText() == AA.t("list_search") then
            self_2:SetText("")
            self_2:SetTextColor(1, 1, 1, 1)
        end
    end)
    searchInput:SetScript("OnEditFocusLost", function(self_2)
        if self_2:GetText() == "" then
            self_2:SetText(AA.t("list_search"))
            self_2:SetTextColor(1, 1, 1, 1)  -- White text
        end
    end)
    searchInput:SetText(AA.t("list_search"))
    searchInput:SetTextColor(1, 1, 1, 1)  -- White text
    self.searchInput = searchInput

    local ctrlR, ctrlG, ctrlB = unpack(self.ui.colors.control or { 0.08, 0.08, 0.08, 1 })
    local hoverR, hoverG, hoverB = unpack(self.ui.colors.controlHover or self.ui.colors.control or { 0.18, 0.18, 0.18, 1 })
    guiWidgets.WireHoverFocusBackdrop(searchInput, searchContainer, {
        normal = { ctrlR, ctrlG, ctrlB, 1 },
        hover = { hoverR, hoverG, hoverB, 1 },
    })

    -- Store reference to ListFrame in the parent frame
    searchContainer:GetParent():GetParent():GetParent().listFrame = self

    -- Default button (reset to default profile values)
    local defaultBtn = self:CreateStyledButton(secondRow, AA.t("list_default"), 55, "warning")
    defaultBtn:SetPoint("LEFT", searchContainer, "RIGHT", 10, 0)
    defaultBtn:SetScript("OnClick", function()
        self:ResetToDefault()
    end)

    -- Add Entry button (green - creates new)
    local addBtn = self:CreateStyledButton(secondRow, AA.t("list_add_entry"), 75, "success")
    addBtn:SetPoint("LEFT", defaultBtn, "RIGHT", 5, 0)
    addBtn:SetScript("OnClick", function()
        -- Prevent adding entries in Master profile
        if self.listData.activeProfile == "Master" then
            AA.alert(AA.colors.warlock .. AA.t("list_cannot_add_master"), 1)
            return
        end
        self:ShowEditModal()
    end)

    -- Store reference to search container for later filter creation
    self.searchContainer = searchContainer
    self.secondRow = secondRow

    -- Entry counter will be created after filters
end

function ListFrame:CloseAllFilterMenus(exceptDropdown)
    -- Close all filter dropdown menus except the specified one
    for _, dropdown in pairs(self.filterDropdowns or {}) do
        if dropdown ~= exceptDropdown and dropdown.menu and dropdown.menu:IsShown() then
            dropdown.menu:Hide()
            if dropdown.arrow then
                dropdown.arrow:SetRotation(math.rad(90))
            end
        end
    end
end

function ListFrame:CloseAllFieldDropdowns(exceptDropdown)
    -- Close all field dropdown menus in add/edit modal except the specified one
    if self.fieldInputs then
        for _, input in pairs(self.fieldInputs) do
            -- Check if this is a dropdown (has menu property)
            if input.menu and input ~= exceptDropdown and input.menu:IsShown() then
                input.menu:Hide()
                if input.arrow then
                    input.arrow:SetRotation(math.rad(90))
                end
            end
        end
    end
end

function ListFrame:CreateFilterDropdowns()
    -- Only create if we have fields and search container
    if not self.fields or not self.searchContainer then
        return
    end

    -- Container for filter dropdowns
    self.filterDropdowns = self.filterDropdowns or {}
    self.filterValues = self.filterValues or {}

    -- Clear existing filter dropdowns
    for _, dropdown in pairs(self.filterDropdowns) do
        if dropdown and dropdown.Hide then
            dropdown:Hide()
        end
    end
    self.filterDropdowns = {}

    -- Create filter dropdowns for fields with filter = true
    local filterYOffset = -5  -- Start below search bar with small gap
    local hasFilters = false
    local lastFilterDropdown = nil

    -- Prepare profile data to build dynamic filter options for input fields
    local profileData
    if self.listData and self.listData.activeProfile == "Master" then
        profileData = AA.listDefaults and AA.listDefaults[self.var] or {}
    else
        profileData = (self.listData and self.listData.profiles and self.listData.profiles[self.listData.activeProfile]) or {}
    end

    for _, field in ipairs(self.fields) do
        if field.filter then
            local filterField = field
            if field.type == "input" then
                -- Build dynamic dropdown options from unique input values in current profile
                local unique = {}
                for __2, cfg in pairs(profileData) do
                    if type(cfg) == "table" then
                        local v = cfg[field.key]
                        if v ~= nil and v ~= "" then
                            unique[v] = true
                        end
                    end
                end
                local options = {}
                for v, __2 in pairs(unique) do
                    table.insert(options, { value = v, label = tostring(v) })
                end
                table.sort(options, function(a, b)
                    return tostring(a.label) < tostring(b.label)
                end)

                -- Only create a dropdown if there are values to filter by
                if #options > 0 then
                    filterField = {
                        key = field.key,
                        label = field.label,
                        type = "dropdown",
                        options = options
                    }
                else
                    filterField = nil
                end
            elseif field.type ~= "dropdown" then
                -- Unsupported filter type; skip
                filterField = nil
            end

            if filterField then
                hasFilters = true
                local filterDropdown = self:CreateFilterDropdown(self.secondRow:GetParent(), filterField)
                filterDropdown:SetPoint("TOPLEFT", self.searchContainer, "BOTTOMLEFT", 0, filterYOffset)
                -- Calculate full width: search (280) + gap (10) + default (55) + gap (5) + add entry (75) = 425
                filterDropdown:SetWidth(425)
                filterDropdown:SetHeight(30)
                self.filterDropdowns[filterField.key] = filterDropdown
                lastFilterDropdown = filterDropdown
                filterYOffset = filterYOffset - 35  -- Space for next filter
            end
        end
    end

    -- Create entry counter after filters
    local font_2 = AA._font
    local entryCounter = self.secondRow:GetParent():CreateFontString(nil, "OVERLAY")
    entryCounter:SetFont(font_2, 10, "")
    if lastFilterDropdown then
        -- Position below last filter dropdown
        entryCounter:SetPoint("TOPLEFT", lastFilterDropdown, "BOTTOMLEFT", 5, -5)
    else
        -- Position below search if no filters
        entryCounter:SetPoint("TOPLEFT", self.searchContainer, "BOTTOMLEFT", 5, -5)
    end
    entryCounter:SetTextColor(1, 1, 1, 1)  -- White text
    entryCounter:SetText("0 " .. AA.t("entry_plural"))
    self.entryCounter = entryCounter

    -- Adjust container padding to account for filter dropdowns and entry counter
    if hasFilters then
        self.filterPaddingBottom = math.abs(filterYOffset) + 20  -- Add space for entry counter
        -- Update container position if it exists
        if self.container then
            local topPadding = 40 + (self.filterPaddingBottom or 0)  -- Reduced from 65 since we moved counter
            self.container:ClearAllPoints()
            self.container:SetPoint("TOPLEFT", self.controlPanel, "BOTTOMLEFT", 5, -topPadding)
            self.container:SetPoint("BOTTOMRIGHT", self.container:GetParent(), "BOTTOMRIGHT", -10, 5)
        end
    else
        self.filterPaddingBottom = 25  -- Just space for entry counter
        if self.container then
            local topPadding = 65  -- Default padding when no filters
            self.container:ClearAllPoints()
            self.container:SetPoint("TOPLEFT", self.controlPanel, "BOTTOMLEFT", 5, -topPadding)
            self.container:SetPoint("BOTTOMRIGHT", self.container:GetParent(), "BOTTOMRIGHT", -10, 5)
        end
    end
end

function ListFrame:CreateFilterDropdown(parent, field)
    local font_2 = AA._font

    -- Create filter dropdown that matches search input style
    local dropdown = CreateFrame("Button", nil, parent)
    dropdown.field = field
    dropdown.selectedValue = "__NO_FILTER__"  -- Start with no filter
    dropdown:SetFrameLevel(parent:GetFrameLevel() + 2)
    dropdown:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    dropdown:EnableMouse(true)

    -- Helper function to get label for a value
    local function getLabelForValue(value)
        if value == "__NO_FILTER__" then
            return AA.t("list_filter_by") .. " " .. field.label .. ": " .. AA.t("none")
        elseif value == nil then
            -- Check if there's a custom label for nil value in options
            for _, option in ipairs(field.options or {}) do
                if type(option) == "table" and option.value == nil then
                    return AA.t("list_filter_by") .. " " .. field.label .. ": " .. (option.label or AA.t("none"))
                end
            end
            return AA.t("list_filter_by") .. " " .. field.label .. ": " .. AA.t("none")
        end
        for _, option in ipairs(field.options or {}) do
            if type(option) == "table" then
                if option.value == value then
                    return AA.t("list_filter_by") .. " " .. field.label .. ": " .. (option.label or option.value)
                end
            else
                if option == value then
                    return AA.t("list_filter_by") .. " " .. field.label .. ": " .. option
                end
            end
        end
        return AA.t("list_filter_by") .. " " .. field.label .. ": " .. tostring(value)
    end

    styleDropdownFrame(self.ui, dropdown)

    -- Create label
    local label = dropdown:CreateFontString(nil, "OVERLAY")
    label:SetFont(font_2, 10, "")
    label:SetPoint("LEFT", dropdown, "LEFT", 10, 0)
    label:SetPoint("RIGHT", dropdown, "RIGHT", -28, 0)
    label:SetJustifyH("LEFT")
    local primaryR, primaryG, primaryB = unpack(self.ui.colors.primary or { 1, 1, 1, 1 })
    label:SetTextColor(primaryR, primaryG, primaryB, 1)
    label:SetWordWrap(false)
    label:SetNonSpaceWrap(false)
    label:SetText(getLabelForValue("__NO_FILTER__"))  -- Start with no filter
    dropdown.label = label

    -- Arrow indicator
    local arrow = dropdown:CreateTexture(nil, "ARTWORK")
    arrow:SetTexture("Interface\\Buttons\\WHITE8X8")
    arrow:SetSize(3, 7)
    arrow:SetRotation(math.rad(90))
    local accentR, accentG, accentB = unpack(self.ui.colors.accent or self.ui.colors.primary or { 1, 1, 1, 1 })
    arrow:SetVertexColor(accentR, accentG, accentB, 1)
    arrow:SetPoint("RIGHT", dropdown, "RIGHT", -12, 0)
    dropdown.arrow = arrow

    -- Create menu
    local menu = CreateFrame("Frame", nil, dropdown, BackdropTemplateMixin and "BackdropTemplate")
    menu:SetFrameStrata("TOOLTIP")
    menu:SetFrameLevel(dropdown:GetFrameLevel() + 10)
    menu:SetPoint("TOP", dropdown, "BOTTOM", 0, 0)
    menu:SetWidth(280)  -- Match search input width
    menu:EnableMouse(true)
    menu:Hide()
    dropdown.menu = menu

    styleMenuFrame(self.ui, menu)

    -- Store menu buttons and scrolling content
    menu.buttons = {}

    -- Add scroll frame to handle many options
    -- Use a plain ScrollFrame (no template) to avoid Blizzard's default scrollbar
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

    -- Custom thin scrollbar to match list entry design
    local scrollbar = CreateFrame("Slider", nil, menu)
    menu.scrollbar = scrollbar
    scrollbar:SetOrientation("VERTICAL")
    scrollbar:SetThumbTexture("Interface\\Buttons\\WHITE8X8")
    scrollbar:ClearAllPoints()
    scrollbar:SetPoint("TOP", menu, "TOP", 0, -5)
    scrollbar:SetPoint("BOTTOM", menu, "BOTTOM", 0, 5)
    scrollbar:SetPoint("RIGHT", menu, "RIGHT", -5, 0)
    scrollbar:SetFrameStrata("TOOLTIP")
    scrollbar:SetFrameLevel(menu:GetFrameLevel() + 20)
    guiWidgets.StyleScrollbar(self.ui, scrollbar, { thumbWidth = 2, scrollbarWidth = 3, borderAlpha = 0.6 })
    scrollbar:SetWidth(3)
    scrollbar:SetMinMaxValues(0, 0)
    scrollbar:SetValue(0)
    scrollbar:SetValueStep(20)
    scrollbar:EnableMouse(true)
    scrollbar:Hide()
    
    -- Mouse wheel support
    scrollFrame:EnableMouseWheel(true)
    scrollFrame:SetScript("OnMouseWheel", function(_, delta)
        if not scrollbar:IsShown() then return end
        local current = scrollbar:GetValue()
        local min, max = scrollbar:GetMinMaxValues()
        local new = math.max(min, math.min(max, current - delta * 30))
        scrollbar:SetValue(new)
    end)

    -- Store reference to self (ListFrame)
    dropdown.listFrame = self

    -- Click handler
    dropdown:SetScript("OnClick", function(self_2, button)
        if menu:IsShown() then
            menu:Hide()
            arrow:SetRotation(math.rad(90))
        else
            -- Close other filter menus first
            dropdown.listFrame:CloseAllFilterMenus(dropdown)

            -- Rotate arrow to point down
            arrow:SetRotation(math.rad(-90))

            -- Update menu width to match dropdown
            menu:SetWidth(dropdown:GetWidth())

            -- Clear and create buttons
            for _, btn in ipairs(menu.buttons) do
                btn:Hide()
            end
            menu.buttons = {}
            
            local yOffset = -6
            local buttonHeight = 24
            local scrollbarPadding = 22  -- Reserve space for scrollbar
            local buttonWidth = menu:GetWidth() - scrollbarPadding

            -- Add "None" option first (for no filter)
            local noneButton = CreateFrame("Button", nil, menu.content)
            noneButton:SetSize(buttonWidth - 6, buttonHeight)
            noneButton:SetPoint("TOPLEFT", menu.content, "TOPLEFT", 3, yOffset)
            noneButton:RegisterForClicks("AnyUp")
            noneButton:EnableMouse(true)

            styleMenuButton(dropdown.listFrame.ui, noneButton)

            local noneText = noneButton:CreateFontString(nil, "OVERLAY")
            noneText:SetFont(font_2, 10, "")
            noneText:SetPoint("LEFT", noneButton, "LEFT", 10, 0)
            noneText:SetTextColor(1, 1, 1, 1)
            noneText:SetText(AA.t("none"))

            noneButton:SetScript("OnClick", function()
                dropdown.selectedValue = "__NO_FILTER__"
                dropdown.label:SetText(AA.t("list_filter_by") .. " " .. field.label .. ": " .. AA.t("none"))
                menu:Hide()
                arrow:SetRotation(math.rad(90))
                -- Update filter and refresh list
                dropdown.listFrame.filterValues[field.key] = "__NO_FILTER__"
                dropdown.listFrame:RefreshList()
            end)

            table.insert(menu.buttons, noneButton)
            yOffset = yOffset - buttonHeight - 2

            -- Add field options
            for _, option in ipairs(field.options or {}) do
                local optionValue, optionLabel
                if type(option) == "table" then
                    optionValue = option.value
                    optionLabel = option.label or option.value
                else
                    optionValue = option
                    optionLabel = option
                end

                -- Include all options, even nil (for "Never" option)
                -- The None button above handles "no filter"
                local button_2 = CreateFrame("Button", nil, menu.content)
                button_2:SetSize(buttonWidth - 6, buttonHeight)
                button_2:SetPoint("TOPLEFT", menu.content, "TOPLEFT", 3, yOffset)
                button_2:RegisterForClicks("AnyUp")
                button_2:EnableMouse(true)

                styleMenuButton(dropdown.listFrame.ui, button_2)

                local text = button_2:CreateFontString(nil, "OVERLAY")
                text:SetFont(font_2, 10, "")
                text:SetPoint("LEFT", button_2, "LEFT", 10, 0)
                text:SetTextColor(1, 1, 1, 1)
                text:SetText(tostring(optionLabel))

                button_2:SetScript("OnClick", function()
                    dropdown.selectedValue = optionValue
                    dropdown.label:SetText(getLabelForValue(optionValue))
                    menu:Hide()
                    arrow:SetRotation(math.rad(90))
                    -- Update filter and refresh list
                    -- Use a sentinel value for nil to avoid removing the key from the table
                    if optionValue == nil then
                        dropdown.listFrame.filterValues[field.key] = "__FILTER_NIL__"
                    else
                        dropdown.listFrame.filterValues[field.key] = optionValue
                    end
                    dropdown.listFrame:RefreshList()
                end)

                table.insert(menu.buttons, button_2)
                yOffset = yOffset - buttonHeight - 2
            end

            -- Set content width/height and menu height; limit menu height to enable scrolling
            local totalHeight = math.abs(yOffset) + 6
            menu.content:SetWidth(buttonWidth)
            menu.content:SetHeight(totalHeight)
            local maxMenuHeight = 240  -- pixels
            menu:SetHeight(math.min(totalHeight, maxMenuHeight))

            -- Configure custom scrollbar visibility and range
            local maxScroll = (totalHeight - menu:GetHeight())
            local epsilon = 2  -- avoid showing scrollbar for tiny rounding differences
            if maxScroll > epsilon then
                menu.scrollbar:Show()
                menu.scrollbar:SetMinMaxValues(0, maxScroll)
                -- Thumb height proportional to visible area
                local visibleRatio = menu:GetHeight() / totalHeight
                local thumbHeight = math.max(20, menu:GetHeight() * visibleRatio)
                local thumb = menu.scrollbar:GetThumbTexture()
                thumb:SetHeight(thumbHeight)
                thumb:SetWidth(3)
            else
                menu.scrollbar:Hide()
                menu.scrollbar:SetValue(0)
                scrollFrame:SetVerticalScroll(0)
            end

            -- Sync scrollbar with scroll frame
            menu.scrollbar:SetScript("OnValueChanged", function(_, value)
                scrollFrame:SetVerticalScroll(value)
            end)

            -- Show menu
            menu:Show()
        end
    end)

    return dropdown
end

function ListFrame:CreateFieldDropdown(parent, field)
    -- Create simple button without template, matching profile dropdown
    local dropdown = CreateFrame("Button", nil, parent)
    dropdown.field = field
    dropdown.selectedValue = field.default
    dropdown:SetFrameLevel(parent:GetFrameLevel() + 5)  -- Higher frame level in modal
    dropdown:RegisterForClicks("LeftButtonUp", "RightButtonUp")  -- Explicitly register both clicks
    dropdown:EnableMouse(true)  -- Ensure mouse is enabled

    -- Helper function to get label for a value
    local function getLabelForValue(value)
        if value == nil then
            for _, option in ipairs(field.options or {}) do
                if type(option) == "table" and option.value == nil then
                    return option.label or "None"
                end
            end
            return "None"
        end
        for _, option in ipairs(field.options or {}) do
            if type(option) == "table" then
                if option.value == value then
                    return option.label or option.value
                end
            else
                if option == value then
                    return option
                end
            end
        end
        return value -- fallback to value if not found
    end
    dropdown.getLabelForValue = getLabelForValue  -- Store function for later use

    styleDropdownFrame(self.ui, dropdown)

    -- Create label
    local label = dropdown:CreateFontString(nil, "OVERLAY")
    label:SetFont(font, 10, "")
    label:SetPoint("LEFT", dropdown, "LEFT", 10, 0)
    label:SetPoint("RIGHT", dropdown, "RIGHT", -28, 0)
    label:SetJustifyH("LEFT")
    local primaryR, primaryG, primaryB = unpack(self.ui.colors.primary or { 1, 1, 1, 1 })
    label:SetTextColor(primaryR, primaryG, primaryB, 1)
    label:SetWordWrap(false)  -- Prevent wrapping
    label:SetNonSpaceWrap(false)  -- Prevent wrapping on non-space characters
    label:SetText(getLabelForValue(field.default))
    dropdown.label = label

    -- Arrow indicator
    local arrow = dropdown:CreateTexture(nil, "ARTWORK")
    arrow:SetTexture("Interface\\Buttons\\WHITE8X8")
    arrow:SetSize(3, 7)
    arrow:SetRotation(math.rad(90))
    local accentR, accentG, accentB = unpack(self.ui.colors.accent or self.ui.colors.primary or { 1, 1, 1, 1 })
    arrow:SetVertexColor(accentR, accentG, accentB, 1)
    arrow:SetPoint("RIGHT", dropdown, "RIGHT", -12, 0)
    dropdown.arrow = arrow

    -- Create menu as child of dropdown, matching profile dropdown that works
    local menu = CreateFrame("Frame", nil, dropdown, BackdropTemplateMixin and "BackdropTemplate")
    menu:SetFrameStrata("TOOLTIP")  -- Use TOOLTIP strata like profile dropdown
    menu:SetFrameLevel(dropdown:GetFrameLevel() + 10)  -- Match profile dropdown frame level
    menu:SetPoint("TOP", dropdown, "BOTTOM", 0, 0)
    menu:SetWidth(150)  -- Set a fixed width, will be updated when dropdown is sized
    menu:EnableMouse(true)
    menu:Hide()
    dropdown.menu = menu

    styleMenuFrame(self.ui, menu)

    -- Store menu buttons
    menu.buttons = {}

    -- Store reference to ListFrame (self is ListFrame since CreateFieldDropdown is a method)
    dropdown.listFrame = self

    -- Click handler
    dropdown:SetScript("OnClick", function(self_2, button)
        if menu:IsShown() then
            menu:Hide()
            arrow:SetRotation(math.rad(90))
        else
            -- Close other field dropdowns first
            if dropdown.listFrame and dropdown.listFrame.CloseAllFieldDropdowns then
                dropdown.listFrame:CloseAllFieldDropdowns(dropdown)
            end

            -- Update menu width to match dropdown
            menu:SetWidth(dropdown:GetWidth())

            -- Clear and create buttons
            for _, btn in ipairs(menu.buttons) do
                btn:Hide()
            end
            menu.buttons = {}

            local yOffset = -6
            local buttonHeight = 20

            for _, option in ipairs(field.options or {}) do
                -- Support both simple strings and {value = "x", label = "y"} tables
                local optionValue, optionLabel
                if type(option) == "table" then
                    optionValue = option.value
                    optionLabel = option.label or option.value
                else
                    optionValue = option
                    optionLabel = option
                end

                local button_2 = CreateFrame("Button", nil, menu)
                button_2:SetSize(menu:GetWidth() - 6, 24)
                button_2:SetPoint("TOP", menu, "TOP", 0, yOffset)
                button_2:RegisterForClicks("AnyUp")  -- Ensure clicks are registered
                button_2:EnableMouse(true)
                styleMenuButton(dropdown.listFrame.ui, button_2)

                local btnText = button_2:CreateFontString(nil, "OVERLAY")
                btnText:SetFont(font, 10, "")
                btnText:SetPoint("LEFT", button_2, "LEFT", 10, 0)
                btnText:SetPoint("RIGHT", button_2, "RIGHT", -10, 0)  -- Limit text width
                btnText:SetJustifyH("LEFT")
                btnText:SetWordWrap(false)  -- Prevent wrapping
                btnText:SetNonSpaceWrap(false)  -- Prevent wrapping on non-space characters
                btnText:SetText(optionLabel)
                button_2.text = btnText

                -- Always use white text for better visibility
                btnText:SetTextColor(1, 1, 1, 1)

                button_2:SetScript("OnClick", function()
                    dropdown.selectedValue = optionValue
                    dropdown.label:SetText(optionLabel)
                    menu:Hide()
                    arrow:SetRotation(math.rad(90))
                    -- Update field visibility if the function is available
                    if dropdown.updateVisibility then
                        dropdown.updateVisibility()
                    end
                end)

                table.insert(menu.buttons, button_2)
                yOffset = yOffset - buttonHeight
            end

            local menuHeight = math.abs(yOffset) + 6
            menu:SetHeight(menuHeight)
            menu:Show()
            menu:Raise()  -- Ensure menu is on top
            arrow:SetRotation(0)  -- Point down when open (vertical)
        end
    end)

    return dropdown
end

function ListFrame:CreateListContainer(parent, controlPanel)
    -- Container frame for clipping (adjusted for two rows + entry counter)
    local container = CreateFrame("Frame", nil, parent)
    container:SetPoint("TOPLEFT", controlPanel, "BOTTOMLEFT", 5, -65)  -- Start with default, will adjust after filters created
    container:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -10, 5)
    self.container = container
    self.controlPanel = controlPanel  -- Store reference for filter adjustments

    -- ScrollFrame for clipping content
    local scrollFrame = CreateFrame("ScrollFrame", nil, container)
    scrollFrame:SetPoint("TOPLEFT")
    scrollFrame:SetPoint("BOTTOMRIGHT")
    scrollFrame:EnableMouseWheel(true)
    self.scrollFrame = scrollFrame

    -- Content frame that holds entries
    local content = CreateFrame("Frame", nil, scrollFrame)
    content:SetHeight(1)
    self.content = content
    scrollFrame:SetScrollChild(content)

    -- Set content width after scroll child is set
    C_Timer.After(0.1, function()
        if container:GetWidth() > 0 then
            content:SetWidth(container:GetWidth() - 10)
        else
            content:SetWidth(430)  -- Fallback width
        end
    end)

    -- Custom scrollbar without template for better control
    local scrollbar = CreateFrame("Slider", nil, container)
    self.scrollbar = scrollbar

    scrollbar:ClearAllPoints()
    scrollbar:SetPoint("TOP", container, "TOP", 0, -5)  -- Constrain to container top
    scrollbar:SetPoint("BOTTOM", container, "BOTTOM", 0, 5)  -- Constrain to container bottom
    scrollbar:SetPoint("RIGHT", container, "RIGHT", -5, 0)  -- Move more inward from edge
    scrollbar:SetFrameStrata("TOOLTIP")  -- Use highest strata
    scrollbar:SetFrameLevel(999)  -- Very high frame level to ensure it's on top
    scrollbar:SetOrientation("VERTICAL")
    scrollbar:SetThumbTexture("Interface\\Buttons\\WHITE8X8")
    guiWidgets.StyleScrollbar(self.ui, scrollbar, { thumbWidth = 2, scrollbarWidth = 3, borderAlpha = 0.6 })
    local thumb = scrollbar:GetThumbTexture()

    -- No template elements to remove since we're not using OptionsSliderTemplate

    -- Set initial values
    scrollbar:SetWidth(3)
    scrollbar:SetHeight(container:GetHeight() - 10)
    scrollbar:SetMinMaxValues(0, 0)
    scrollbar:SetValue(0)
    scrollbar:SetValueStep(20)
    scrollbar:EnableMouse(true)  -- Ensure mouse interaction is enabled
    scrollbar:Enable()  -- Ensure scrollbar is enabled for dragging
    scrollbar:Hide() -- Hidden by default

    -- Scrollbar mouse interaction is now working properly

    -- Scroll handling
    local function UpdateScroll()
        local contentHeight = self.content:GetHeight()
        local containerHeight = container:GetHeight()

        if contentHeight > containerHeight then
            scrollbar:Show()
            local maxScroll = contentHeight - containerHeight
            scrollbar:SetMinMaxValues(0, maxScroll)

            -- Update thumb size (matching main GUI logic)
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

    -- Scroll wheel support
    scrollFrame:SetScript("OnMouseWheel", function(_, delta)
        if scrollbar:IsShown() then
            local current = scrollbar:GetValue()
            local min, max = scrollbar:GetMinMaxValues()
            local new = math.min(math.max(min, current - (delta * 30)), max)
            scrollbar:SetValue(new)
        end
    end)

    -- Update scroll position when scrollbar changes
    scrollbar:SetScript("OnValueChanged", function(_, value)
        scrollFrame:SetVerticalScroll(value)
    end)

    -- Store update function
    self.UpdateScroll = UpdateScroll
end

function ListFrame:CreateEditModal()
    local ui = self.ui
    local modal = CreateFrame("Frame", nil, self.frame, BackdropTemplateMixin and "BackdropTemplate" or nil)
    self.editModal = modal
    modal:SetSize(350, 300 + (#self.fields * 35))
    modal:SetPoint("LEFT", self.frame, "RIGHT", 10, 0)  -- Position to the right with 10px gap
    modal:SetFrameStrata("FULLSCREEN")
    modal:EnableMouse(true)  -- Block mouse clicks from going through
    modal:SetToplevel(true)  -- Ensure it stays on top
    modal:Hide()

    -- Apply scale like gui.lua
    modal:SetScale(self.scale)

    -- Clear active dialog when hidden and close any open dropdowns
    modal:SetScript("OnHide", function()
        if self.activeDialog == modal then
            self.activeDialog = nil
        end
        -- Hide any open dropdown menus
        for key, input in pairs(self.fieldInputs or {}) do
            if input.menu and input.menu:IsShown() then
                input.menu:Hide()
                if input.arrow then
                    input.arrow:SetRotation(math.rad(90))
                end
            end
        end
    end)

    if BackdropTemplateMixin then
        Mixin(modal, BackdropTemplateMixin)
    end
    modal:SetBackdrop(ui.backdrops.main)
    local bgR, bgG, bgB, bgA = unpack(ui.colors.background)
    modal:SetBackdropColor(bgR, bgG, bgB, bgA)
    modal:SetBackdropBorderColor(bgR, bgG, bgB, bgA)

    guiWidgets.CreateBackgroundLogo(modal, 200, 0.12)

    -- Title
    local title = modal:CreateFontString(nil, "OVERLAY")
    title:SetFont(font, 14, "")
    title:SetPoint("TOP", modal, "TOP", 0, -14)
    title:SetText(AA.t("list_add_entry"))  -- Default to "Add Entry"
    title:SetTextColor(1, 1, 1, 1)
    self.editModalTitle = title  -- Store reference to update later

    local closeBtn = guiWidgets.CreateWindowCloseButton(modal, function()
        modal:Hide()
    end)
    closeBtn:SetPoint("TOPRIGHT", modal, "TOPRIGHT", -4, -4)

    -- Entry ID input
    local spellIdLabel = modal:CreateFontString(nil, "OVERLAY")
    spellIdLabel:SetFont(font, 10, "")
    spellIdLabel:SetPoint("TOPLEFT", modal, "TOPLEFT", 20, -40)

    -- Set label based on list type
    local labelText = AA.t("list_id_label")
    if self.listType == "spell" then
        labelText = AA.t("list_spell_id_label")
    elseif self.listType == "item" then
        labelText = AA.t("list_item_id_label")
    elseif self.listType == "number" then
        labelText = AA.t("list_number_label")
    elseif self.listType == "text" then
        labelText = AA.t("list_text_label")
    end
    spellIdLabel:SetText(labelText)
    spellIdLabel:SetTextColor(1, 1, 1, 1)  -- White text

    -- Create spell ID input container matching search input style
    local spellIdContainer = CreateFrame("Frame", nil, modal, BackdropTemplateMixin and "BackdropTemplate")
    spellIdContainer:SetSize(200, 25)
    spellIdContainer:SetPoint("RIGHT", modal, "RIGHT", -20, 0)  -- Right-aligned
    spellIdContainer:SetPoint("TOP", modal, "TOP", 0, -37)  -- Position at specific Y offset

    -- Reposition label to be vertically centered with input
    spellIdLabel:ClearAllPoints()
    spellIdLabel:SetPoint("LEFT", modal, "LEFT", 20, 0)
    spellIdLabel:SetPoint("TOP", spellIdContainer, "TOP", 0, -5)  -- Center with input field
    styleDropdownFrame(self.ui, spellIdContainer)

    local spellIdInput = CreateFrame("EditBox", nil, spellIdContainer)
    self.spellIdInput = spellIdInput
    spellIdInput:SetPoint("LEFT", spellIdContainer, "LEFT", 8, 0)
    spellIdInput:SetPoint("RIGHT", spellIdContainer, "RIGHT", -8, 0)
    spellIdInput:SetHeight(20)
    spellIdInput:SetFont(font, 10, "")
    spellIdInput:SetTextColor(1, 1, 1, 1)
    spellIdInput:SetAutoFocus(false)
    spellIdInput:SetNumeric(true)
    spellIdInput:SetScript("OnEscapePressed", function(self_2)
        self_2:ClearFocus()
    end)

    local ctrlR, ctrlG, ctrlB = unpack(self.ui.colors.control or { 0.08, 0.08, 0.08, 1 })
    local hoverR, hoverG, hoverB = unpack(self.ui.colors.controlHover or self.ui.colors.control or { 0.18, 0.18, 0.18, 1 })
    guiWidgets.WireHoverFocusBackdrop(spellIdInput, spellIdContainer, {
        normal = { ctrlR, ctrlG, ctrlB, 1 },
        hover = { hoverR, hoverG, hoverB, 1 },
    })

    -- Add separator line after Spell ID field
    local separator = modal:CreateTexture(nil, "ARTWORK")
    separator:SetTexture("Interface\\Buttons\\WHITE8X8")
    separator:SetHeight(1)
    separator:SetPoint("LEFT", modal, "LEFT", 5, 0)  -- Small margin on left
    separator:SetPoint("RIGHT", modal, "RIGHT", -5, 0)  -- Small margin on right
    separator:SetPoint("TOP", spellIdLabel, "BOTTOM", 0, -15)  -- Position below spell ID field
    separator:SetVertexColor(0, 0, 0, 1)  -- Black

    -- Field inputs
    local yOffset = -90  -- Adjusted to account for separator
    self.fieldInputs = {}
    self.fieldContainers = {}  -- Store containers for visibility control

    for i, field in ipairs(self.fields) do
        -- Create a container for the entire field (label + input)
        local fieldContainer = CreateFrame("Frame", nil, modal)
        fieldContainer:SetPoint("TOPLEFT", modal, "TOPLEFT", 0, yOffset)
        fieldContainer:SetSize(modal:GetWidth(), 30)
        fieldContainer.field = field
        fieldContainer.visible = true
        self.fieldContainers[field.key] = fieldContainer

        -- Create a frame to hold the label for tooltip support
        local labelFrame = CreateFrame("Frame", nil, fieldContainer)
        labelFrame:SetPoint("TOPLEFT", fieldContainer, "TOPLEFT", 20, 0)
        labelFrame:SetSize(200, 20)  -- Width and height for hit area

        local fieldLabel = labelFrame:CreateFontString(nil, "OVERLAY")
        fieldLabel:SetFont(font, 10, "")
        fieldLabel:SetPoint("LEFT", labelFrame, "LEFT", 0, 0)
        fieldLabel:SetJustifyH("LEFT")
        fieldLabel:SetWordWrap(false)  -- Prevent wrapping

        -- Truncate label if too long
        local displayLabel = field.label
        local maxChars = 25  -- Maximum characters before truncation
        local wasTruncated = false
        if string.len(displayLabel) > maxChars then
            displayLabel = string.sub(displayLabel, 1, maxChars - 3) .. "..."
            wasTruncated = true
        end
        fieldLabel:SetText(displayLabel)
        fieldLabel:SetTextColor(1, 1, 1, 1)  -- White text

        -- Add tooltip if description is provided OR if label was truncated
        if field.description or wasTruncated then
            -- Add a subtle indicator that there's a tooltip
            local helpIndicator = labelFrame:CreateFontString(nil, "OVERLAY")
            helpIndicator:SetFont(font, 8, "")
            -- Position based on actual text width, not constrained width
            local textWidth = fieldLabel:GetStringWidth()
            helpIndicator:SetPoint("LEFT", labelFrame, "LEFT", textWidth + 3, 0)
            helpIndicator:SetText("(?)")
            helpIndicator:SetTextColor(0.6, 0.6, 0.6, 1)  -- Gray color

            labelFrame:EnableMouse(true)
            labelFrame:SetScript("OnEnter", function(labelSelf)
                guiWidgets.ShowTextTooltip(modal, field.description, {
                    ui = self.ui,
                    title = field.label,
                    anchor = "ANCHOR_NONE",
                    point = { "BOTTOM", modal, "TOP", 0, 5 },
                    minWidth = 330,
                })
                helpIndicator:SetTextColor(1, 1, 1, 1)  -- Highlight on hover
            end)
            labelFrame:SetScript("OnLeave", function(labelSelf)
                guiWidgets.HideTooltip()
                helpIndicator:SetTextColor(0.6, 0.6, 0.6, 1)  -- Return to gray
            end)
        end

        if field.type == "checkbox" then
            local checkbox = createCheckbox(self.ui, fieldContainer, function()
            end)
            checkbox:SetPoint("RIGHT", fieldContainer, "RIGHT", -20, 0)  -- Right-aligned
            checkbox:SetPoint("TOP", labelFrame, "TOP", 0, 0)  -- Same Y position as label
            checkbox:SetSize(12, 12)

            self.fieldInputs[field.key] = checkbox
        elseif field.type == "dropdown" then
            -- Create custom dropdown matching profile dropdown style
            local dropdown = self:CreateFieldDropdown(fieldContainer, field)
            dropdown:SetPoint("RIGHT", fieldContainer, "RIGHT", -20, 0)  -- Right-aligned
            dropdown:SetPoint("TOP", labelFrame, "TOP", 0, 3)  -- Same Y position as label, adjusted for dropdown height
            dropdown:SetSize(150, 25)
            self.fieldInputs[field.key] = dropdown
        elseif field.type == "input" then
            -- Create custom input field with text/number mode
            local inputContainer = CreateFrame("Frame", nil, fieldContainer, BackdropTemplateMixin and "BackdropTemplate")
            inputContainer:SetSize(150, 25)
            inputContainer:SetPoint("RIGHT", fieldContainer, "RIGHT", -20, 0)  -- Right-aligned
            inputContainer:SetPoint("TOP", labelFrame, "TOP", 0, 0)  -- Same Y position as label
            styleDropdownFrame(self.ui, inputContainer)

            local input = CreateFrame("EditBox", nil, inputContainer)
            input:SetPoint("LEFT", inputContainer, "LEFT", 8, 0)
            input:SetPoint("RIGHT", inputContainer, "RIGHT", -8, 0)
            input:SetHeight(20)
            input:SetFont(font, 10, "")
            input:SetTextColor(1, 1, 1, 1)
            input:SetAutoFocus(false)

            -- Set input mode based on field configuration
            local inputMode = field.inputMode or "text"  -- Default to text
            if inputMode == "number" then
                input:SetNumeric(false)  -- We'll handle validation manually for decimals
            end

            input:SetScript("OnEscapePressed", function(self_2)
                self_2:ClearFocus()
            end)

            -- For number mode, validate input
            if inputMode == "number" then
                input:SetScript("OnTextChanged", function(self_2)
                    local text = self_2:GetText()
                    -- Allow negative numbers, decimals, and empty string
                    if text ~= "" and text ~= "-" and text ~= "." and text ~= "-." then
                        local num = tonumber(text)
                        if not num then
                            -- Remove last character if invalid
                            self_2:SetText(string.sub(text, 1, -2))
                        end
                    end
                end)
            end

            local ctrlR_2, ctrlG_2, ctrlB_2 = unpack(self.ui.colors.control or { 0.08, 0.08, 0.08, 1 })
            local hoverR_2, hoverG_2, hoverB_2 = unpack(self.ui.colors.controlHover or self.ui.colors.control or { 0.18, 0.18, 0.18, 1 })
            guiWidgets.WireHoverFocusBackdrop(input, inputContainer, {
                normal = { ctrlR_2, ctrlG_2, ctrlB_2, 1 },
                hover = { hoverR_2, hoverG_2, hoverB_2, 1 },
            })

            input.inputMode = inputMode
            input.container = inputContainer
            self.fieldInputs[field.key] = input
        elseif field.type == "slider" then
            -- Check if slider is optional (needs checkbox to enable)
            local enableCheckbox
            if field.optional then
                enableCheckbox = createCheckbox(self.ui, fieldContainer, function()
                end)
                enableCheckbox:SetPoint("RIGHT", fieldContainer, "RIGHT", -20, 0)
                enableCheckbox:SetPoint("TOP", labelFrame, "TOP", 0, 0)
                enableCheckbox:SetSize(12, 12)

                -- Adjust the main row height for optional sliders
                yOffset = yOffset - 25  -- Add extra space for slider below checkbox
            end

            -- Create slider matching gui.lua style
            local sliderContainer = CreateFrame("Frame", nil, fieldContainer)
            sliderContainer:SetSize(150, 25)  -- Same height as other inputs

            if field.optional then
                -- Position slider below the checkbox
                sliderContainer:SetPoint("RIGHT", fieldContainer, "RIGHT", -20, 0)
                sliderContainer:SetPoint("TOP", labelFrame, "BOTTOM", 0, -5)
                sliderContainer:Hide()  -- Start hidden
            else
                -- Normal positioning for required sliders
                sliderContainer:SetPoint("RIGHT", fieldContainer, "RIGHT", -20, 0)
                sliderContainer:SetPoint("TOP", labelFrame, "TOP", 0, 0)  -- Align with label like other fields
            end

            local slider = plainSlider(sliderContainer)
            slider:SetSize(140, 8)
            slider:SetPoint("CENTER", sliderContainer, "CENTER", 0, 0)  -- Center in container

            -- Apply backdrop matching gui.lua
            if BackdropTemplateMixin then
                Mixin(slider, BackdropTemplateMixin)
            end
            slider:SetBackdrop({
                bgFile = "Interface\\Buttons\\WHITE8X8",
                tile = true,
                tileEdge = true,
                tileSize = 16,
                edgeSize = 16,
                insets = { left = 3, right = 3, top = 3, bottom = 3 }
            })
            -- Set slider line to gray matching min/max labels
            slider:SetBackdropColor(0.6, 0.6, 0.6, 1)  -- Gray line

            -- Hide NineSlice if present (like gui.lua)
            if slider.NineSlice then
                slider.NineSlice:Hide()
            end

            -- Configure slider values
            local min = field.min or 0
            local max = field.max or 100
            local step = field.step or 1
            local defaultValue = field.default or min

            slider:SetMinMaxValues(min, max)
            slider:SetValueStep(step)
            slider:SetValue(defaultValue)
            slider:SetObeyStepOnDrag(true)

            local accentR, accentG, accentB = unpack(self.ui.colors.accent or self.ui.colors.primary or { 1, 1, 1, 1 })
            local thumbSize = 10
            slider.thumbSize = thumbSize

            slider.thumbTexture = slider:CreateTexture(nil, "ARTWORK")
            slider.thumbTexture:SetTexture("Interface\\Buttons\\WHITE8X8")
            slider.thumbTexture:SetSize(thumbSize, thumbSize)
            slider.thumbTexture:SetColorTexture(accentR, accentG, accentB, 1)
            slider.thumbTexture:ClearAllPoints()
            slider.thumbTexture:SetPoint("CENTER", slider:GetThumbTexture() or slider, "CENTER", 0, 0)
            slider:SetThumbTexture(slider.thumbTexture)

            slider:SetScript("OnMouseDown", function(self_2)
                self_2.thumbTexture:SetSize(thumbSize + 1, thumbSize + 1)
                self_2.thumbTexture:SetColorTexture(accentR * 1.05, accentG * 1.05, accentB * 1.05, 1)
            end)

            slider:SetScript("OnMouseUp", function(self_2)
                self_2.thumbTexture:SetSize(thumbSize, thumbSize)
                self_2.thumbTexture:SetColorTexture(accentR, accentG, accentB, 1)
            end)

            -- The template labels, by the template's parentKey: the slider is anonymous, so there
            -- is no <name>Low global to look up.
            local lowText, highText, valueText = slider.Low, slider.High, slider.Text

            -- Configure min/max labels - position on left and right, vertically centered
            if lowText then
                lowText:ClearAllPoints()
                lowText:SetPoint("RIGHT", slider, "LEFT", -5, 0)  -- To the left of slider
                lowText:SetFont(font, 8, "")
                lowText:SetText(tostring(min))
                lowText:SetTextColor(0.6, 0.6, 0.6, 1)
            end
            if highText then
                highText:ClearAllPoints()
                highText:SetPoint("LEFT", slider, "RIGHT", 5, 0)  -- To the right of slider
                highText:SetFont(font, 8, "")
                highText:SetText(tostring(max))
                highText:SetTextColor(0.6, 0.6, 0.6, 1)
            end

            -- Configure value label
            if valueText then
                valueText:SetFont(font, 9, "")
                valueText:SetPoint("BOTTOM", slider, "TOP", 0, 3)
                valueText:SetTextColor(1, 1, 1, 1)

                local function UpdateValueText()
                    local value = slider:GetValue()
                    local suffix = field.valueType or ""  -- Use valueType directly (e.g., "%", "ms", "sec", etc.)
                    valueText:SetText(string.format("%.1f%s", value, suffix))
                end

                UpdateValueText()

                slider:SetScript("OnValueChanged", function(self_2, value)
                    UpdateValueText()
                end)
            end

            -- If optional, add checkbox handler and store references
            if field.optional then
                -- Store references
                enableCheckbox.slider = slider
                enableCheckbox.sliderContainer = sliderContainer
                slider.enableCheckbox = enableCheckbox

                -- Store reference to update function (will be set later)
                enableCheckbox.updateFieldVisibility = nil
                local rawSetChecked = enableCheckbox.SetChecked
                enableCheckbox.SetChecked = function(self_2, checked)
                    rawSetChecked(self_2, checked)
                    if checked then
                        self_2.sliderContainer:Show()
                    else
                        self_2.sliderContainer:Hide()
                    end
                end

                -- Store the checkbox as the main input (it controls whether the field is used)
                self.fieldInputs[field.key .. "_enabled"] = enableCheckbox
            end

            -- Store field info
            slider.field = field
            self.fieldInputs[field.key] = slider
        end

        -- Store original yOffset for this field
        fieldContainer.yOffset = yOffset

        yOffset = yOffset - 35
    end

    -- Function to update field visibility based on conditions
    local function UpdateFieldVisibility()
        local currentValues = {}

        -- Get current values from all inputs
        for key, input in pairs(self.fieldInputs) do
            if type(input.GetChecked) == "function" then
                currentValues[key] = input:GetChecked()
            elseif type(input.GetValue) == "function" then
                currentValues[key] = input:GetValue()
            elseif input.selectedValue ~= nil then
                currentValues[key] = input.selectedValue
            elseif input.GetText then
                local text = input:GetText()
                if input.inputMode == "number" then
                    currentValues[key] = tonumber(text)
                else
                    currentValues[key] = text
                end
            end
        end

        -- Check each field's condition and update visibility
        local visibleYOffset = -90  -- Start position
        for _, field in ipairs(self.fields) do
            local container = self.fieldContainers[field.key]
            if container then
                local shouldShow = true

                -- Check condition if it exists
                if field.condition and type(field.condition) == "function" then
                    shouldShow = field.condition(currentValues)
                end

                if shouldShow then
                    container:Show()
                    container:SetPoint("TOPLEFT", modal, "TOPLEFT", 0, visibleYOffset)
                    container.visible = true
                    
                    -- Check if this field is an optional slider that's enabled
                    local extraSpace = 0
                    if field.type == "slider" and field.optional then
                        local enabledCheckbox = self.fieldInputs[field.key .. "_enabled"]
                        if enabledCheckbox and enabledCheckbox:GetChecked() then
                            extraSpace = 25  -- Add extra space for the expanded slider
                        end
                    end
                    
                    visibleYOffset = visibleYOffset - 35 - extraSpace
                else
                    container:Hide()
                    container.visible = false
                end
            end
        end
    end

    -- Hook into field changes to update visibility
    for key, input in pairs(self.fieldInputs) do
        if type(input.SetScript) == "function" then
            if input:GetObjectType() == "CheckButton" then
                local oldOnClick = input:GetScript("OnClick")
                input:SetScript("OnClick", function(self_2)
                    if oldOnClick then
                        oldOnClick(self_2)
                    end
                    UpdateFieldVisibility()
                end)
            elseif input:GetObjectType() == "Slider" then
                local oldOnValueChanged = input:GetScript("OnValueChanged")
                input:SetScript("OnValueChanged", function(self_2, value)
                    if oldOnValueChanged then
                        oldOnValueChanged(self_2, value)
                    end
                    UpdateFieldVisibility()
                end)
            elseif input.menu then
                -- Dropdown
                -- Store reference to update function
                input.updateVisibility = UpdateFieldVisibility
            elseif input:GetObjectType() == "EditBox" then
                local oldOnTextChanged = input:GetScript("OnTextChanged")
                input:SetScript("OnTextChanged", function(self_2)
                    if oldOnTextChanged then
                        oldOnTextChanged(self_2)
                    end
                    UpdateFieldVisibility()
                end)
            end
        end
    end

    -- Set the UpdateFieldVisibility reference for optional slider checkboxes
    for key, input in pairs(self.fieldInputs) do
        if string.sub(key, -8) == "_enabled" then  -- Check if it's an optional slider checkbox
            input.updateFieldVisibility = UpdateFieldVisibility
        end
    end
    
    -- Initial visibility update
    UpdateFieldVisibility()

    -- Expose visibility updater for other methods
    self.UpdateFieldVisibility = UpdateFieldVisibility

    -- Save button (green - on the right)
    local saveBtn = self:CreateStyledButton(modal, AA.t("list_save"), 70, "success")
    saveBtn:SetPoint("BOTTOMRIGHT", modal, "BOTTOMRIGHT", -15, 15)
    saveBtn:SetScript("OnClick", function()
        self:SaveEntry()
    end)
    self.editModalSaveBtn = saveBtn  -- Store reference for enabling/disabling

    -- Cancel button (red - to the left of save)
    local cancelBtn = self:CreateStyledButton(modal, AA.t("list_cancel"), 70, "danger")
    cancelBtn:SetPoint("RIGHT", saveBtn, "LEFT", -10, 0)
    cancelBtn:SetScript("OnClick", function()
        modal:Hide()
    end)
end

function ListFrame:CreateImportModal()
    local ui = self.ui
    local modal = CreateFrame("Frame", nil, self.frame, BackdropTemplateMixin and "BackdropTemplate" or nil)
    self.importModal = modal
    modal:SetSize(350, 200)  -- Smaller, simpler modal
    modal:SetPoint("CENTER", self.frame, "CENTER")
    modal:SetFrameStrata("FULLSCREEN")
    modal:EnableMouse(true)  -- Block mouse clicks from going through
    modal:SetToplevel(true)  -- Ensure it stays on top
    modal:Hide()

    -- Clear active dialog when hidden
    modal:SetScript("OnHide", function()
        if self.activeDialog == modal then
            self.activeDialog = nil
        end
    end)

    if BackdropTemplateMixin then
        Mixin(modal, BackdropTemplateMixin)
    end
    modal:SetBackdrop(ui.backdrops.main)
    local bgR, bgG, bgB, bgA = unpack(ui.colors.background)
    modal:SetBackdropColor(bgR, bgG, bgB, bgA)
    modal:SetBackdropBorderColor(bgR, bgG, bgB, bgA)

    guiWidgets.CreateBackgroundLogo(modal, 200, 0.10)

    -- Title
    local title = modal:CreateFontString(nil, "OVERLAY")
    title:SetFont(font, 14, "")
    title:SetPoint("TOP", modal, "TOP", 0, -14)
    title:SetText(AA.t("list_import_profile"))
    title:SetTextColor(1, 1, 1, 1)

    local closeBtn = guiWidgets.CreateWindowCloseButton(modal, function()
        modal:Hide()
        self.importEditBox:SetText("")
        self.profileNameInput:SetText("")
    end)
    closeBtn:SetPoint("TOPRIGHT", modal, "TOPRIGHT", -4, -4)

    -- Profile name label
    local profileLabel = modal:CreateFontString(nil, "OVERLAY")
    profileLabel:SetFont(font, 10, "")
    profileLabel:SetPoint("TOPLEFT", modal, "TOPLEFT", 20, -40)
    profileLabel:SetText(AA.t("list_profile_name"))  -- Removed ":"
    profileLabel:SetTextColor(1, 1, 1, 1)  -- White text

    -- Profile name input container (matching search input design)
    local profileContainer = CreateFrame("Frame", nil, modal)
    profileContainer:SetPoint("LEFT", profileLabel, "RIGHT", 10, 0)
    profileContainer:SetSize(190, 30)  -- Same size as dropdown/search
    profileContainer:EnableMouse(true)
    styleDropdownFrame(self.ui, profileContainer)

    -- Create EditBox for profile name
    local profileInput = CreateFrame("EditBox", nil, profileContainer)
    self.profileNameInput = profileInput
    profileInput:SetPoint("LEFT", profileContainer, "LEFT", 10, 0)
    profileInput:SetPoint("RIGHT", profileContainer, "RIGHT", -10, 0)
    profileInput:SetHeight(20)
    profileInput:SetFont(font, 10, "")
    profileInput:SetTextColor(1, 1, 1, 1)
    profileInput:SetAutoFocus(false)
    profileInput:SetScript("OnEscapePressed", function(self_2)
        self_2:ClearFocus()
    end)
    profileInput:SetScript("OnEnterPressed", function(self_2)
        self_2:ClearFocus()
    end)

    local ctrlR, ctrlG, ctrlB = unpack(self.ui.colors.control or { 0.08, 0.08, 0.08, 1 })
    local hoverR, hoverG, hoverB = unpack(self.ui.colors.controlHover or self.ui.colors.control or { 0.18, 0.18, 0.18, 1 })
    guiWidgets.WireHoverFocusBackdrop(profileInput, profileContainer, {
        normal = { ctrlR, ctrlG, ctrlB, 1 },
        hover = { hoverR, hoverG, hoverB, 1 },
    })

    -- Import data label
    local dataLabel = modal:CreateFontString(nil, "OVERLAY")
    dataLabel:SetFont(font, 10, "")
    dataLabel:SetPoint("TOPLEFT", modal, "TOPLEFT", 20, -80)
    dataLabel:SetText(AA.t("list_import_data"))
    dataLabel:SetTextColor(1, 1, 1, 1)  -- White text

    -- Import data container with scroll frame to prevent overflow (matching profile input design)
    local dataContainer = CreateFrame("Frame", nil, modal, BackdropTemplateMixin and "BackdropTemplate")
    dataContainer:SetSize(310, 50)  -- Smaller, simpler
    dataContainer:SetPoint("TOPLEFT", dataLabel, "BOTTOMLEFT", 0, -5)
    styleDropdownFrame(self.ui, dataContainer)

    -- Create ScrollFrame to contain the text
    local scrollFrame = CreateFrame("ScrollFrame", nil, dataContainer)
    scrollFrame:SetPoint("TOPLEFT", dataContainer, "TOPLEFT", 5, -5)
    scrollFrame:SetPoint("BOTTOMRIGHT", dataContainer, "BOTTOMRIGHT", -5, 5)

    local editBox = CreateFrame("EditBox", nil, scrollFrame)
    self.importEditBox = editBox
    editBox:SetMultiLine(true)
    editBox:SetWidth(290)  -- Fixed width to prevent horizontal overflow
    editBox:SetHeight(40)  -- Set height for the edit box
    editBox:SetFont(font, 10, "")
    editBox:SetAutoFocus(false)
    editBox:SetTextColor(0.8, 0.2, 0.2, 1)  -- Red text color
    editBox:SetMaxLetters(0)  -- No limit (0 means unlimited in WoW)
    editBox:SetTextInsets(2, 2, 2, 2)  -- Add some padding
    if editBox.SetAltArrowKeyMode then
        editBox:SetAltArrowKeyMode(false)
    end
    if editBox.SetCountInvisibleLetters then
        editBox:SetCountInvisibleLetters(true)
    end
    editBox:SetScript("OnEscapePressed", function()
        editBox:ClearFocus()
    end)
    editBox:SetScript("OnTextChanged", function(self_2)
        self_2:SetTextColor(0.8, 0.2, 0.2, 1)
    end)

    guiWidgets.WireHoverFocusBackdrop(editBox, dataContainer, {
        normal = { ctrlR, ctrlG, ctrlB, 1 },
        hover = { hoverR, hoverG, hoverB, 1 },
    })

    -- Set the scroll child
    scrollFrame:SetScrollChild(editBox)

    -- Enable vertical scrolling only
    scrollFrame:SetScript("OnMouseWheel", function(self_2, delta)
        local current = self_2:GetVerticalScroll()
        local max = editBox:GetHeight() - self_2:GetHeight()
        if max > 0 then
            self_2:SetVerticalScroll(math.max(0, math.min(max, current - (delta * 20))))
        end
    end)

    -- Import button (green - on the right)
    local importBtn = self:CreateStyledButton(modal, AA.t("list_import"), 70, "success")
    importBtn:SetPoint("BOTTOMRIGHT", modal, "BOTTOMRIGHT", -15, 15)
    importBtn:SetScript("OnClick", function()
        self:ImportList()
    end)

    -- Cancel button (red - to the left of import)
    local cancelBtn = self:CreateStyledButton(modal, AA.t("list_cancel"), 70, "danger")
    cancelBtn:SetPoint("RIGHT", importBtn, "LEFT", -10, 0)
    cancelBtn:SetScript("OnClick", function()
        modal:Hide()
        editBox:SetText("")
        profileInput:SetText("")
    end)
end

function ListFrame:RecalculateEntryPositions()
    -- Recalculate positions based on actual frame heights
    local yOffset = 0
    for i, entryFrame in ipairs(self.entryFrames) do
        if entryFrame and entryFrame:GetHeight() then
            entryFrame:ClearAllPoints()
            entryFrame:SetPoint("TOPLEFT", self.content, "TOPLEFT", 5, -yOffset)
            yOffset = yOffset + entryFrame:GetHeight() + 5  -- Add 5px spacing between entries
        end
    end

    -- Update content height for scrolling
    self.content:SetHeight(math.max(1, yOffset))

    -- Update scrollbar
    if self.UpdateScroll then
        self:UpdateScroll()
    end
end

function ListFrame:RefreshList()
    -- Store current scroll position
    local currentScroll = 0
    if self.scrollFrame then
        currentScroll = self.scrollFrame:GetVerticalScroll()
    end

    -- Clear existing entries
    for _, frame in ipairs(self.entryFrames) do
        frame:Hide()
    end
    self.entryFrames = {}

    -- Get current profile data
    local profileData
    if self.listData.activeProfile == "Master" then
        -- Master profile uses runtime default from AA.listDefaults
        profileData = AA.listDefaults and AA.listDefaults[self.var] or {}
    else
        profileData = self.listData.profiles[self.listData.activeProfile] or {}
    end

    -- Apply search filter if active
    local searchText = nil
    if self.searchInput and self.searchInput:GetText() ~= AA.t("list_search") then
        searchText = self.searchInput:GetText():lower()
    end

    -- Apply filter dropdown filters
    local activeFilters = {}
    for key, value in pairs(self.filterValues or {}) do
        -- Special sentinel value "__NO_FILTER__" means don't filter
        if value ~= "__NO_FILTER__" then
            -- Keep "__FILTER_NIL__" as-is, we'll handle it in the comparison
            activeFilters[key] = value
        end
    end

    -- Create entry frames and count total entries
    local yOffset = 0
    local index = 0
    local totalEntries = 0

    -- First, count total entries in profile
    for _ in pairs(profileData) do
        totalEntries = totalEntries + 1
    end

    for spellId, config in pairs(profileData) do
        -- Convert to number for display/processing (handles both string and numeric keys)
        local numericSpellId = tonumber(spellId) or spellId
        -- Check if entry matches search filter
        local matchesSearch = not searchText or self:MatchesSearch(numericSpellId, config, searchText)

        -- Check if entry matches all active filter dropdowns
        local matchesFilters = true
        for filterKey, filterValue in pairs(activeFilters) do
            -- Handle true as empty config for filtering
            local configValue
            if type(config) == "table" then
                configValue = config[filterKey]
            elseif config == true then
                -- config is true (empty), so all fields are nil
                configValue = nil
            else
                -- Shouldn't happen, but treat as nil
                configValue = nil
            end
            
            -- Check if we're filtering for nil values
            if filterValue == "__FILTER_NIL__" then
                -- We want only entries where the field is nil
                if configValue ~= nil then
                    matchesFilters = false
                    break
                end
            elseif configValue ~= filterValue then
                -- Normal comparison for non-nil filters
                matchesFilters = false
                break
            end
        end

        if matchesSearch and matchesFilters then
            index = index + 1
            local entryFrame = self:CreateEntryFrame(numericSpellId, config, index)
            entryFrame:SetPoint("TOPLEFT", self.content, "TOPLEFT", 5, -yOffset)  -- Negative offset
            table.insert(self.entryFrames, entryFrame)

            -- Get actual frame height and update offset
            local frameHeight = entryFrame:GetHeight()
            yOffset = yOffset + frameHeight + 5  -- Add 5px spacing between entries
        end
    end

    -- Update entry counter
    local displayedCount = index
    if self.entryCounter then
        -- Check if any filters are active (search or dropdown filters)
        local hasActiveFilters = (searchText and searchText ~= "") or next(activeFilters) ~= nil

        if hasActiveFilters then
            -- Show filtered results count
            local text = string.format("%d of %d entries", displayedCount, totalEntries)
            if displayedCount == 0 then
                self.entryCounter:SetText(text)
                self.entryCounter:SetTextColor(1, 0.5, 0.5, 1)  -- Red tint when no results
            else
                self.entryCounter:SetText(text)
                self.entryCounter:SetTextColor(1, 1, 1, 1)  -- White text
            end
        else
            -- Show total count
            local entryText = totalEntries == 1 and AA.t("entry_singular") or AA.t("entry_plural")
            self.entryCounter:SetText(string.format("%d %s", totalEntries, entryText))
            self.entryCounter:SetTextColor(1, 1, 1, 1)  -- White text
        end
    end

    -- Update content height for scrolling
    self.content:SetHeight(math.max(1, yOffset + 5))

    -- Ensure content width is set
    if self.container and self.container:GetWidth() > 0 then
        self.content:SetWidth(self.container:GetWidth() - 10)
    end

    -- Update scrollbar
    if self.UpdateScroll then
        self:UpdateScroll()
    end

    -- Restore scroll position (with a small delay to ensure content is rendered)
    C_Timer.After(0.01, function()
        if self.scrollFrame and currentScroll > 0 then
            local maxScroll = 0
            if self.scrollbar and self.scrollbar:IsShown() then
                local min, max = self.scrollbar:GetMinMaxValues()
                maxScroll = max
            end
            -- Ensure we don't scroll past the new max
            local scrollTo = math.min(currentScroll, maxScroll)
            self.scrollFrame:SetVerticalScroll(scrollTo)
            if self.scrollbar then
                self.scrollbar:SetValue(scrollTo)
            end
        end
    end)

    -- Update profile dropdown
    if self.profileDropdown and self.profileDropdown.text then
        self.profileDropdown.text:SetText(self.listData.activeProfile)
    end
end

function ListFrame:CreateEntryFrame(entryId, config, index)
    local frame = CreateFrame("Button", nil, self.content, BackdropTemplateMixin and "BackdropTemplate" or nil)
    local baseHeight = 35
    local containerWidth = (self.container and self.container:GetWidth()) or 430
    frame:SetSize(containerWidth - 20, baseHeight)  -- Will be adjusted if badges wrap

    styleRowFrame(self.ui, frame)

    -- Get name and icon based on list type
    local name, icon
    local showIcon = false

    if self.listType == "spell" then
        -- For spells, try to get spell info from the entry ID itself
        local spellId = tonumber(entryId)
        if spellId then
            name, icon = GetSpellInfo(spellId)
            showIcon = true
        else
            name = tostring(entryId)
        end
    elseif self.listType == "item" then
        -- For items, try to get item info
        local itemId = tonumber(entryId)
        if itemId then
            name = GetItemInfo(itemId)
            icon = select(10, GetItemInfo(itemId))  -- Icon is the 10th return value
            showIcon = true
        end
        if not name then
            name = "Item " .. tostring(entryId)
        end
    elseif self.listType == "number" then
        -- For numbers, check if there's an associated spell field for name/icon
        if type(config) == "table" and config.spell then
            local spellId = tonumber(config.spell)
            if spellId then
                local spellName, spellIcon = GetSpellInfo(spellId)
                if spellName then
                    -- Use spell name and icon, but append the totem ID
                    name = spellName .. " (" .. tostring(entryId) .. ")"
                    icon = spellIcon
                    showIcon = true
                else
                    -- Fallback to just the number
                    name = tostring(entryId)
                    showIcon = false
                end
            else
                name = tostring(entryId)
                showIcon = false
            end
        else
            -- Just show the number
            name = tostring(entryId)
            showIcon = false
        end
    else
        -- text or default - just show the text (no spell field support for text lists)
        name = tostring(entryId)
        showIcon = false
    end

    -- Icon frame (only create if showing icon)
    local iconFrame
    if showIcon then
        iconFrame = CreateFrame("Frame", nil, frame, BackdropTemplateMixin and "BackdropTemplate")
        iconFrame:SetSize(25, 25)  -- Reduced from 30 to add more padding

        -- Add clear black border to icon with simple WHITE8X8 texture
        iconFrame:SetBackdrop({
            edgeFile = "Interface\\Buttons\\WHITE8X8",
            edgeSize = 1, -- 1 pixel border
            insets = { left = 0, right = 0, top = 0, bottom = 0 }
        })
        local accentR, accentG, accentB = unpack(self.ui.colors.accent or self.ui.colors.primary or { 1, 1, 1, 1 })
        iconFrame:SetBackdropBorderColor(accentR, accentG, accentB, 1)

        local iconTexture = iconFrame:CreateTexture(nil, "ARTWORK")
        -- Inset the texture by 1 pixel on each side to show the border
        iconTexture:SetPoint("TOPLEFT", iconFrame, "TOPLEFT", 1, -1)
        iconTexture:SetPoint("BOTTOMRIGHT", iconFrame, "BOTTOMRIGHT", -1, 1)
        iconTexture:SetTexture(icon or "Interface\\Icons\\INV_Misc_QuestionMark")
        -- Crop out the default icon border by adjusting texture coordinates
        iconTexture:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        
        -- Add tooltip functionality for spell/item icons
        local listFrame = self  -- Capture self reference for use in OnEnter/OnLeave
        if (self.listType == "spell" or self.listType == "item") and type(entryId) == "number" then
            iconFrame:EnableMouse(true)
            iconFrame:SetScript("OnEnter", function(iconSelf)
                if listFrame.listType == "spell" then
                    guiWidgets.ShowSpellTooltip(iconSelf, entryId, { ui = listFrame.ui, anchor = "ANCHOR_RIGHT" })
                elseif listFrame.listType == "item" then
                    guiWidgets.ShowItemTooltip(iconSelf, entryId, { ui = listFrame.ui, anchor = "ANCHOR_RIGHT" })
                end
            end)
            iconFrame:SetScript("OnLeave", function(iconSelf)
                guiWidgets.HideTooltip()
            end)
        end
    end

    -- Entry ID and name (position will be set after calculating content height)
    local entryText = frame:CreateFontString(nil, "OVERLAY")
    entryText:SetFont(font, 10, "")

    -- Format text based on type
    if self.listType == "spell" or self.listType == "item" then
        -- Show ID and name for spells/items
        entryText:SetText(string.format("|cFFFFFFFF%s|r - |cFFFFFFFF%s|r", tostring(entryId), name))
    else
        -- Just show the text/number
        entryText:SetText(string.format("|cFFFFFFFF%s|r", name))
    end

    -- Variables to track content dimensions
    local numBadgeRows = 0
    local hasBadges = false

    -- Handle boolean true as empty config
    if type(config) ~= "table" then
        config = {}
    end
    
    -- Config badges - create individual text elements for proper line breaking
    local badges = {}
    for _, field in ipairs(self.fields) do
        -- Skip fields marked as hidden
        if field.hide then
            -- Don't create badge for hidden fields
        else
            local value = config[field.key]
            -- Show badges for all non-nil values (including defaults)
            if value ~= nil then
                local badgeText = ""
                if field.type == "checkbox" then
                    if value then
                        -- Truncate long checkbox labels too
                        local displayLabel = field.label
                        local maxBadgeChars = 20
                        if string.len(displayLabel) > maxBadgeChars then
                            displayLabel = string.sub(displayLabel, 1, maxBadgeChars - 3) .. "..."
                        end
                        badgeText = "|cFF7FFF7F" .. displayLabel .. "|r"
                    end
                else
                    -- For dropdowns/other fields, just show the value/label
                    local displayValue = value
                    -- Try to get the label for dropdown values
                    if field.type == "dropdown" and field.options then
                        for __2, option in ipairs(field.options) do
                            if type(option) == "table" then
                                if option.value == value then
                                    displayValue = option.label or option.value
                                    break
                                end
                            end
                        end
                    elseif field.type == "slider" then
                        -- Format slider value with valueType if provided
                        local suffix = field.valueType or ""  -- Use valueType (e.g., "%", "ms", "sec", etc.)
                        displayValue = string.format("%.1f%s", value, suffix)
                    elseif field.type == "input" then
                        -- For input fields, just show the value
                        displayValue = tostring(value)
                    end

                    -- Truncate long values to prevent overflow
                    local maxBadgeChars = 20
                    if string.len(tostring(displayValue)) > maxBadgeChars then
                        displayValue = string.sub(tostring(displayValue), 1, maxBadgeChars - 3) .. "..."
                    end

                    -- Just show the value without field label prefix
                    badgeText = "|cFFAAAAFF" .. tostring(displayValue) .. "|r"
                end
                if badgeText ~= "" then
                    table.insert(badges, badgeText)
                end
            end
        end
    end

    -- Display badges below the spell name, positioned dynamically
    if #badges > 0 then
        hasBadges = true
        local currentX = 5  -- Start position relative to icon
        local currentY = 0  -- Will be adjusted after positioning text
        local containerWidth_2 = (self.container and self.container:GetWidth()) or 430
        local maxWidth = (containerWidth_2 - 20) - 85 - 40  -- Available width (minus buttons and icon)
        local rowHeight = 12  -- Height between rows
        numBadgeRows = 1  -- Track number of badge rows

        frame.badgeTexts = {}  -- Store all badge texts for cleanup

        for i, badge in ipairs(badges) do
            local badgeText = frame:CreateFontString(nil, "OVERLAY")
            badgeText:SetFont(font, 9, "")
            badgeText:SetText(badge)
            badgeText:SetJustifyH("LEFT")

            -- Calculate badge width (approximate)
            local badgeWidth = badgeText:GetStringWidth()
            local separatorText = "  /  "  -- Equal spacing before and after /
            local separator = nil

            -- Add separator first if not first badge
            if i > 1 then
                separator = frame:CreateFontString(nil, "OVERLAY")
                separator:SetFont(font, 9, "")
                separator:SetText(separatorText)
                separator:SetTextColor(1, 1, 1, 0.5)  -- White text with some transparency
            end

            local separatorWidth = separator and separator:GetStringWidth() or 0

            -- Check if badge fits on current line (including separator if needed)
            local totalWidth = badgeWidth + (separator and separatorWidth or 0)
            if currentX > 5 and (currentX + totalWidth) > maxWidth then
                -- Move to next line
                currentX = 5
                currentY = currentY - rowHeight
                numBadgeRows = numBadgeRows + 1
                -- Don't show separator at start of new line
                if separator then
                    separator:Hide()
                    separator = nil
                    separatorWidth = 0
                end
            end

            -- Position separator if it exists
            if separator then
                separator.relX = currentX
                separator.relY = currentY
                table.insert(frame.badgeTexts, separator)
                currentX = currentX + separatorWidth
            end

            -- Store badge position
            badgeText.relX = currentX
            badgeText.relY = currentY

            -- Update position for next badge
            currentX = currentX + badgeWidth

            table.insert(frame.badgeTexts, badgeText)
        end

    end

    -- Calculate total content height and position everything centered
    local spellTextHeight = 10  -- Approximate height of entry text
    local totalContentHeight = spellTextHeight
    if hasBadges then
        totalContentHeight = totalContentHeight + (numBadgeRows * 12) + 8  -- Badge rows + larger gap
    end

    -- Adjust frame height if needed
    if totalContentHeight > 25 then
        -- If content is taller than default
        local newHeight = baseHeight + (totalContentHeight - 25)
        frame:SetHeight(newHeight)
    end

    -- Position icon and text based on whether we're showing an icon
    local textAnchor
    local textAnchorPoint
    local textXOffset

    if showIcon and iconFrame then
        -- Position icon centered vertically with padding
        iconFrame:SetPoint("LEFT", frame, "LEFT", 7, 0)  -- Increased padding from 5 to 7
        textAnchor = iconFrame
        textAnchorPoint = "RIGHT"
        textXOffset = 5
    else
        -- No icon, position text directly on the frame
        textAnchor = frame
        textAnchorPoint = "LEFT"
        textXOffset = 10  -- Padding from left edge
    end

    -- Calculate vertical position for text content to be centered
    -- For single line: text should be at y=0 (same as icon)
    -- For multiple lines: top of text block should be offset up by half the total content height
    local textY = 0
    if hasBadges then
        -- Position entry text at top of centered content block
        -- Adjusted down by 2 pixels for better visual centering
        textY = (totalContentHeight / 2) - (spellTextHeight / 2) - 2
    else
        -- Just entry text, center it vertically
        textY = 0
    end
    entryText:SetPoint("LEFT", textAnchor, textAnchorPoint, textXOffset, textY)

    -- Position all badges relative to entry text
    if hasBadges then
        local badgeStartY = -12  -- Start 12 pixels below entry text baseline (more spacing)
        for _, badgeText in ipairs(frame.badgeTexts) do
            if badgeText.relX and badgeText.relY then
                -- Position relative to entry text position
                if showIcon and iconFrame then
                    badgeText:SetPoint("LEFT", iconFrame, "RIGHT", badgeText.relX, textY + badgeStartY + badgeText.relY)
                else
                    badgeText:SetPoint("LEFT", frame, "LEFT", textXOffset + badgeText.relX - 5, textY + badgeStartY + badgeText.relY)
                end
            end
        end
    end


    -- Delete button
    local deleteBtn = createTextButton(self.ui, frame, "X", 16, 16, "danger")
    deleteBtn:SetPoint("RIGHT", frame, "RIGHT", -8, 0)

    deleteBtn:SetScript("OnClick", function()
        -- Use the entry's identifier captured by CreateEntryFrame
        self:DeleteEntry(entryId)
    end)

    -- Make the entire frame clickable for editing
    frame:EnableMouse(true)
    frame:RegisterForClicks("LeftButtonUp")

    -- Add click handler for editing
    frame:SetScript("OnClick", function(clickedFrame, button)
        -- Only open edit if not clicking on delete button
        local mouseX, mouseY = GetCursorPosition()
        local scale = clickedFrame:GetEffectiveScale()
        mouseX = mouseX / scale
        mouseY = mouseY / scale

        local delLeft = deleteBtn:GetLeft()
        local delRight = deleteBtn:GetRight()
        local delTop = deleteBtn:GetTop()
        local delBottom = deleteBtn:GetBottom()

        -- Check if click is NOT on delete button
        if not (mouseX >= delLeft and mouseX <= delRight and mouseY >= delBottom and mouseY <= delTop) then
            self:ShowEditModal(entryId, config)
        end
    end)

    return frame
end

function ListFrame:CloseActiveDialog()
    -- Close any currently active dialog
    if self.activeDialog and self.activeDialog.Hide then
        self.activeDialog:Hide()
        self.activeDialog = nil
    end
end

function ListFrame:ShowEditModal(spellId, config)
    local isMasterProfile = self.listData.activeProfile == "Master"

    -- Close any other open dialog first
    self:CloseActiveDialog()

    self.editingSpellId = spellId
    self.editModal:Show()
    self.activeDialog = self.editModal

    -- Update title based on context
    if self.editModalTitle then
        if isMasterProfile then
            self.editModalTitle:SetText(AA.t("list_view_entry"))
        elseif spellId then
            self.editModalTitle:SetText(AA.t("list_edit_entry"))
        else
            self.editModalTitle:SetText(AA.t("list_add_entry"))
        end
    end

    -- Disable Save button in Master profile
    if self.editModalSaveBtn then
        if isMasterProfile then
            self.editModalSaveBtn:SetEnabled(false)
            self.editModalSaveBtn:SetAlpha(0.5)
        else
            self.editModalSaveBtn:SetEnabled(true)
            self.editModalSaveBtn:SetAlpha(1)
        end
    end

    if spellId then
        self.spellIdInput:SetText(tostring(spellId))
        self.spellIdInput:SetEnabled(false)

        -- Set field values
        for _, field in ipairs(self.fields) do
            local input = self.fieldInputs[field.key]
            -- Handle true as empty config
            local value = nil
            if type(config) == "table" then
                value = config[field.key]
            end

            if field.key == "capped" then
                local hasCap = value
                if not hasCap and type(config) == "table" then
                    hasCap = config.damageReductionCap ~= nil or config.damageReductionCapType ~= nil
                end
                input:SetChecked(not not hasCap)
            elseif field.key == "damageReductionCapType" then
                local selected = value
                if selected == nil and type(config) == "table" then
                    selected = config.damageReductionCapType
                    if selected == nil and config.damageReductionCap ~= nil then
                        if config.damageReductionCap <= 1 then
                            selected = "health_percentage"
                        else
                            selected = "raw_amount"
                        end
                    end
                end
                if selected == nil then
                    selected = field.default
                end

                input.selectedValue = selected
                local labelText = input.getLabelForValue and input.getLabelForValue(selected) or (selected or "None")
                input.label:SetText(labelText)
            elseif field.key == "damageReductionCapPercent" then
                local percentValue = value
                if percentValue == nil and type(config) == "table" then
                    local capType = config.damageReductionCapType
                    local capValue = config.damageReductionCap
                    if capType == nil and capValue ~= nil and capValue <= 1 then
                        capType = "health_percentage"
                    end
                    if capType == "health_percentage" and capValue then
                        percentValue = capValue * 100
                    end
                end

                local targetValue = percentValue or field.default or field.min or 0
                input:SetValue(targetValue)
            elseif field.key == "damageReductionCapRaw" then
                local rawValue = value
                if rawValue == nil and type(config) == "table" then
                    local capType = config.damageReductionCapType
                    local capValue = config.damageReductionCap
                    if capType == nil and capValue ~= nil and capValue > 1 then
                        capType = "raw_amount"
                    end
                    if capType == "raw_amount" and capValue then
                        rawValue = capValue
                    end
                end

                if rawValue then
                    input:SetText(tostring(rawValue))
                else
                    input:SetText("")
                end
            elseif field.type == "checkbox" then
                input:SetChecked(value or false)
            elseif field.type == "dropdown" then
                -- If we're editing an existing entry, use the saved value
                -- If the field doesn't exist in config, check if None is an option
                local hasNoneOption = false
                for __2, option in ipairs(field.options or {}) do
                    if type(option) == "table" and option.value == nil then
                        hasNoneOption = true
                        break
                    end
                end

                -- If field not in config and None is an option, use nil
                -- Otherwise use the default
                if value == nil and hasNoneOption then
                    input.selectedValue = nil
                else
                    input.selectedValue = value or field.default
                end

                -- Use the getLabelForValue function to show proper label
                local labelText = input.getLabelForValue and input.getLabelForValue(input.selectedValue) or (input.selectedValue or "None")
                input.label:SetText(labelText)
            elseif field.type == "input" then
                local displayValue = value or field.default or ""
                input:SetText(tostring(displayValue))
            elseif field.type == "slider" then
                if field.optional then
                    local enabledCheckbox = self.fieldInputs[field.key .. "_enabled"]
                    if value ~= nil then
                        -- Value exists, enable checkbox and set slider
                        enabledCheckbox:SetChecked(true)
                        input:SetValue(value)
                    else
                        -- No value, disable checkbox and use default
                        enabledCheckbox:SetChecked(false)
                        input:SetValue(field.default or field.min or 0)
                    end
                else
                    -- Required slider
                    local sliderValue = value or field.default or field.min or 0
                    input:SetValue(sliderValue)
                end
            end
        end

        if self.UpdateFieldVisibility then
            self.UpdateFieldVisibility()
        end
    else
        self.spellIdInput:SetText("")
        self.spellIdInput:SetEnabled(true)

        -- Reset to defaults
        for _, field in ipairs(self.fields) do
            local input = self.fieldInputs[field.key]

            if field.type == "checkbox" then
                input:SetChecked(field.default or false)
            elseif field.type == "dropdown" then
                input.selectedValue = field.default
                -- Use the getLabelForValue function to show proper label
                local labelText = input.getLabelForValue and input.getLabelForValue(field.default) or (field.default or "None")
                input.label:SetText(labelText)
            elseif field.type == "input" then
                local defaultValue = field.default or ""
                input:SetText(tostring(defaultValue))
            elseif field.type == "slider" then
                if field.optional then
                    -- For optional sliders, uncheck by default
                    local enabledCheckbox = self.fieldInputs[field.key .. "_enabled"]
                    enabledCheckbox:SetChecked(false)
                    input:SetValue(field.default or field.min or 0)
                else
                    local defaultValue = field.default or field.min or 0
                    input:SetValue(defaultValue)
                end
            end
        end

        if self.UpdateFieldVisibility then
            self.UpdateFieldVisibility()
        end
    end
end

function ListFrame:SaveEntry()
    local spellId = tonumber(self.spellIdInput:GetText())
    if not spellId or spellId <= 0 then
        AA.alert(AA.colors.warlock .. AA.t("alert_invalid_spell_id"), 1)
        return
    end

    -- Check if we're adding a new entry (not editing) and the spell ID already exists
    if not self.editingSpellId then
        local profile = self.listData.profiles[self.listData.activeProfile]
        if profile and profile[tostring(spellId)] then
            -- Get spell name for better error message
            local spellName = GetSpellInfo(spellId) or (AA.t("list_spell_id_label") .. ": " .. tostring(spellId))
            AA.alert(AA.colors.warlock .. AA.t("list_entry_already_exists") .. " " .. spellName .. " (" .. spellId .. ")", 1)
            return
        end
    end

    -- Build config from inputs
    local config = {}
    for _, field in ipairs(self.fields) do
        local input = self.fieldInputs[field.key]
        
        -- Check if field condition is met (if it has one)
        local conditionMet = true
        if field.condition and type(field.condition) == "function" then
            conditionMet = field.condition(config)  -- Pass current config to check conditions
        end
        
        -- Only save the field if its condition is met
        if conditionMet then
            if field.type == "checkbox" then
                local value = input:GetChecked()
                -- Only save if checked (true), never save false values
                if value then
                    config[field.key] = value
                end
            elseif field.type == "dropdown" then
                local value = input.selectedValue
                -- Only save non-nil values
                -- nil values (None) won't appear in the saved data
                if value ~= nil then
                    config[field.key] = value
                end
                -- If nil, the field simply won't exist in config
            elseif field.type == "input" then
                local value = input:GetText()
                -- Never save empty input fields
                if value and value ~= "" then
                    if input.inputMode == "number" then
                        value = tonumber(value)
                    end
                    -- Only save if there's actual content
                    if value then
                        config[field.key] = value
                    end
                end
            elseif field.type == "slider" then
                -- Check if slider is optional and enabled
                if field.optional then
                    local enabledCheckbox = self.fieldInputs[field.key .. "_enabled"]
                    if enabledCheckbox and enabledCheckbox:GetChecked() then
                        local value = input:GetValue()
                        config[field.key] = value
                    end
                    -- If not checked, don't save the field (it will be nil)
                else
                    -- Required slider, always save the value
                    local value = input:GetValue()
                    config[field.key] = value
                end
            end
        end
    end

    -- Normalize damage cap fields
    if config.capped then
        local capType = config.damageReductionCapType
        if capType == "health_percentage" then
            local percent = config.damageReductionCapPercent
            if percent then
                config.damageReductionCap = percent / 100
            end
        elseif capType == "raw_amount" then
            local rawAmount = config.damageReductionCapRaw
            if rawAmount then
                config.damageReductionCap = rawAmount
            end
        end

        config.damageReductionCapPercent = nil
        config.damageReductionCapRaw = nil

        if not config.damageReductionCap or not capType then
            config.damageReductionCap = nil
            config.damageReductionCapType = nil
            config.capped = nil
        end
    else
        config.damageReductionCapPercent = nil
        config.damageReductionCapRaw = nil
        config.damageReductionCapType = nil
        config.damageReductionCap = nil
        config.capped = nil
    end

    -- Save to current profile
    local profile_2 = self.listData.profiles[self.listData.activeProfile]
    if not profile_2 then
        profile_2 = {}
        self.listData.profiles[self.listData.activeProfile] = profile_2
    end

    -- Store spell ID as string to prevent array conversion during serialization
    -- If config is empty, store as true to preserve the entry
    if next(config) == nil then
        profile_2[tostring(spellId)] = true
    else
        profile_2[tostring(spellId)] = config
    end

    -- Update cache after modification
    updateListCache(self.var)

    -- Hide modal and refresh
    self.editModal:Hide()
    self:RefreshList()

    AA.alert(AA.colors.warlock .. AA.t("list_entry_saved"), 0.5)
end

function ListFrame:DeleteEntry(spellId)
    -- Prevent deleting in Master profile
    if self.listData.activeProfile == "Master" then
        AA.alert(AA.colors.warlock .. AA.t("list_cannot_delete_entries_master"), 1)
        return
    end

    local profile = self.listData.profiles[self.listData.activeProfile]
    if not profile then
        return
    end

    -- Get spell name if possible
    local spellName = GetSpellInfo(tonumber(spellId)) or (AA.t("list_spell_id_label") .. ": " .. tostring(spellId))

    -- Show confirmation dialog
    self:ShowConfirmDialog(
            AA.t("list_delete_entry"),
            AA.t("list_confirm_delete") .. ":\n\n" .. spellName .. " (" .. tostring(spellId) .. ")?",
            function()
                -- Use string key for deletion
                profile[tostring(spellId)] = nil
                -- Update cache after deletion
                updateListCache(self.var)
                self:RefreshList()
                AA.alert(AA.colors.warlock .. AA.t("alert_entry_deleted"), 0.5)
            end
    )
end

function ListFrame:ShowImportModal()
    -- Close any other open dialog first
    self:CloseActiveDialog()

    self.importModal:Show()
    self.activeDialog = self.importModal
    self.importEditBox:SetText("")
    self.profileNameInput:SetText("")
    self.profileNameInput:SetFocus()
end

function ListFrame:ImportList()
    local profileName = self.profileNameInput:GetText()
    if not profileName or profileName == "" then
        AA.alert(AA.colors.warlock .. AA.t("list_please_enter_profile_name"), 1)
        return
    end

    -- Check if profile already exists
    if self.listData.profiles[profileName] then
        AA.alert(AA.colors.warlock .. AA.t("list_profile_exists"), 1)
        return
    end

    local success, importData = pcall(function() return self.importEditBox:GetText() end)
    if not success then
        AA.printDev("Failed to get import text: " .. tostring(importData))
        AA.alert(AA.colors.warlock .. AA.t("alert_import_failed"), 1)
        return
    end

    if not importData or importData == "" then
        AA.alert(AA.colors.warlock .. AA.t("list_please_paste_import_data"), 1)
        return
    end
    self.importModal:Hide()

    local success_2, dec, err = pcall(AA.decrypt2, importData)
    if not success_2 or not dec then
        success_2, dec, err = pcall(AA.decrypt, importData)
    end
    if not success_2 or not dec then
        AA.printDev("Import decryption error: " .. tostring(err or dec))
        AA.alert(AA.colors.warlock .. AA.t("alert_import_failed"), 1)
        return
    end

    if type(dec) ~= "string" or dec == "" then
        AA.printDev("Decrypted data is not a valid string")
        AA.alert(AA.colors.warlock .. AA.t("alert_import_failed"), 1)
        return
    end

    if not dec:match("^%s*{") and not dec:match("^%s*%[") then
        AA.printDev("Decrypted data doesn't look like JSON (doesn't start with { or [)")
        AA.alert(AA.colors.warlock .. AA.t("alert_import_parse_failed"), 1)
        return
    end

    local success2, listData = pcall(AA.decode, dec)
    if not success2 then
        AA.printDev("Import JSON parse error: " .. tostring(listData))
        AA.alert(AA.colors.warlock .. AA.t("alert_import_parse_failed"), 1)
        return
    end

    if not listData or type(listData) ~= "table" then
        AA.printDev("Import JSON parse returned non-table: " .. tostring(type(listData)))
        AA.alert(AA.colors.warlock .. AA.t("alert_import_parse_failed"), 1)
        return
    end

    -- Validate and count entries
    local entryCount = 0
    local validatedData = {}

    -- Get default values from fields configuration
    local defaults = {}
    for _, field in ipairs(self.fields) do
        if field.default ~= nil then
            defaults[field.key] = field.default
        end
    end

    -- Validate each entry and ensure required fields
    for spellId, config in pairs(listData) do
        entryCount = entryCount + 1

        -- Handle boolean true values (used for empty configs) and apply defaults
        local validConfig = {}
        
        if config == true then
            -- Start with empty config, will add defaults below
        elseif type(config) == "table" then
            -- Copy existing values
            for key, value in pairs(config) do
                validConfig[key] = value
            end
        else
            -- Fallback: treat any other value as empty config
        end
        
        -- Always add missing fields with defaults
        for key, defaultValue in pairs(defaults) do
            if validConfig[key] == nil then
                validConfig[key] = defaultValue
            end
        end
        
        -- If after adding defaults it's still empty, store as true
        if next(validConfig) == nil then
            validConfig = true
        end

        validatedData[spellId] = validConfig
    end

    -- Save as new profile with validated data
    self.listData.profiles[profileName] = validatedData
    self.listData.activeProfile = profileName

    -- Update the profile dropdown to show the new active profile
    if self.profileDropdown and self.profileDropdown.label then
        self.profileDropdown.label:SetText(profileName)
    end

    -- Defer only the UI refresh
    C_Timer.After(0.1, function()
        -- Refresh list
        self:RefreshList()
        AA.alert(AA.colors.warlock .. AA.t("list_profile_imported") .. " (" .. entryCount .. " " .. AA.t("list_entries") .. ")", 0.5)
    end)
end

function ListFrame:ResetToDefault()
    -- Reset current profile to default values
    local currentProfile = self.listData.activeProfile
    if not currentProfile then
        AA.alert(AA.colors.warlock .. AA.t("list_no_profile_selected"), 1)
        return
    end

    -- Truncate profile name if too long for display
    local displayName = currentProfile
    if string.len(displayName) > 20 then
        displayName = string.sub(displayName, 1, 17) .. "..."
    end

    -- Show confirmation dialog
    self:ShowConfirmDialog(
            AA.t("list_reset_profile"),
            AA.t("list_confirm_reset") .. " '" .. displayName .. "' " .. AA.t("list_to_default_values") .. "\n\n" .. AA.t("list_entries_will_be_lost"),
            function()
                -- Reset the profile
                self.listData.profiles[currentProfile] = {}
                -- Copy default list if provided (convert keys to strings)
                if self.elementData.defaultList then
                    for spellId, data in pairs(self.elementData.defaultList) do
                        -- Store as string key to prevent array conversion
                        self.listData.profiles[currentProfile][tostring(spellId)] = data
                    end
                end

                AA.alert(AA.colors.warlock .. "Profile '" .. displayName .. "' " .. AA.t("list_profile_reset"), 1)
                self:RefreshList()
            end
    )
end

function ListFrame:CreateNewProfile()
    local ui = self.ui
    -- Close any other open dialog first
    self:CloseActiveDialog()

    -- Create a simple input modal for profile name
    local modal = CreateFrame("Frame", nil, self.frame, BackdropTemplateMixin and "BackdropTemplate")
    self.activeDialog = modal  -- Track this as the active dialog
    modal:SetFrameStrata("FULLSCREEN")  -- Use FULLSCREEN instead of TOOLTIP for better layering
    modal:SetFrameLevel(self.frame:GetFrameLevel() + 100)  -- Ensure it's above everything
    modal:EnableMouse(true)  -- Block mouse clicks from going through
    modal:SetToplevel(true)  -- Ensure it stays on top
    modal:SetSize(250, 145)  -- Increased height for checkbox with spacing
    modal:SetPoint("CENTER", self.frame, "CENTER", 0, 0)

    -- Clear active dialog when hidden
    modal:SetScript("OnHide", function()
        if self.activeDialog == modal then
            self.activeDialog = nil
        end
    end)
    if BackdropTemplateMixin then
        Mixin(modal, BackdropTemplateMixin)
    end
    modal:SetBackdrop(ui.backdrops.main)
    local bgR, bgG, bgB, bgA = unpack(ui.colors.background)
    modal:SetBackdropColor(bgR, bgG, bgB, bgA)
    modal:SetBackdropBorderColor(bgR, bgG, bgB, bgA)
    modal:EnableMouse(true)

    guiWidgets.CreateBackgroundLogo(modal, 120, 0.10)

    -- Title
    local title = modal:CreateFontString(nil, "OVERLAY")
    title:SetFont(font, 12, "")
    title:SetPoint("TOP", modal, "TOP", 0, -14)
    title:SetText(AA.t("list_new_profile_name"))
    title:SetTextColor(1, 1, 1, 1)

    -- Create input container matching other input fields
    local inputContainer = CreateFrame("Frame", nil, modal, BackdropTemplateMixin and "BackdropTemplate")
    inputContainer:SetSize(200, 25)
    inputContainer:SetPoint("TOP", modal, "TOP", 0, -35)  -- Below title
    styleDropdownFrame(self.ui, inputContainer)

    -- Input box
    local input = CreateFrame("EditBox", nil, inputContainer)
    input:SetPoint("LEFT", inputContainer, "LEFT", 8, 0)
    input:SetPoint("RIGHT", inputContainer, "RIGHT", -8, 0)
    input:SetHeight(20)
    input:SetFont(font, 10, "")
    input:SetTextColor(1, 1, 1, 1)
    input:SetAutoFocus(true)
    input:SetMaxLetters(30)
    input:SetScript("OnEscapePressed", function()
        modal:Hide()
    end)

    local ctrlR, ctrlG, ctrlB = unpack(self.ui.colors.control or { 0.08, 0.08, 0.08, 1 })
    local hoverR, hoverG, hoverB = unpack(self.ui.colors.controlHover or self.ui.colors.control or { 0.18, 0.18, 0.18, 1 })
    guiWidgets.WireHoverFocusBackdrop(input, inputContainer, {
        normal = { ctrlR, ctrlG, ctrlB, 1 },
        hover = { hoverR, hoverG, hoverB, 1 },
    })

    local emptyCheckbox = createCheckbox(self.ui, modal, function()
    end)
    emptyCheckbox:SetSize(12, 12)
    emptyCheckbox:SetPoint("TOPLEFT", inputContainer, "BOTTOMLEFT", 0, -12)  -- Add spacing

    -- Checkbox label
    local checkboxLabel = emptyCheckbox:CreateFontString(nil, "OVERLAY")
    checkboxLabel:SetFont(font, 10, "")
    checkboxLabel:SetPoint("LEFT", emptyCheckbox, "RIGHT", 5, 0)
    checkboxLabel:SetText(AA.t("list_start_empty"))
    checkboxLabel:SetTextColor(1, 1, 1, 1)

    -- Create button (green - on the right)
    local createBtn = self:CreateStyledButton(modal, AA.t("list_create"), 60, "success")
    createBtn:SetPoint("BOTTOMRIGHT", modal, "BOTTOMRIGHT", -15, 10)
    createBtn:SetScript("OnClick", function()
        local profileName = trim(input:GetText())
        if profileName and profileName ~= "" then
            if self.listData.profiles[profileName] then
                AA.alert(AA.colors.warlock .. AA.t("list_profile_exists"), 1)
            else
                -- Create new profile - either empty or with default data
                self.listData.profiles[profileName] = {}
                if not emptyCheckbox:GetChecked() and self.elementData.defaultList then
                    -- Only copy default data if checkbox is NOT checked
                    for spellId, data in pairs(self.elementData.defaultList) do
                        -- Store as string key to prevent array conversion
                        self.listData.profiles[profileName][tostring(spellId)] = data
                    end
                end
                self.listData.activeProfile = profileName
                self.profileDropdown.label:SetText(profileName)
                local message = emptyCheckbox:GetChecked() and
                        (AA.t("list_empty_profile") .. " '" .. profileName .. "' " .. AA.t("list_profile_created")) or
                        ("Profile '" .. profileName .. "' " .. AA.t("list_profile_created_default"))
                AA.alert(message, 1)
                self:RefreshList()
                modal:Hide()
            end
        end
    end)

    -- Cancel button (red - to the left of create)
    local cancelBtn = self:CreateStyledButton(modal, "Cancel", 60, "danger")
    cancelBtn:SetPoint("RIGHT", createBtn, "LEFT", -10, 0)
    cancelBtn:SetScript("OnClick", function()
        modal:Hide()
    end)

    -- Handle enter key
    input:SetScript("OnEnterPressed", function()
        createBtn:Click()
    end)

    local closeBtn = guiWidgets.CreateWindowCloseButton(modal, function()
        modal:Hide()
    end)
    closeBtn:SetPoint("TOPRIGHT", modal, "TOPRIGHT", -4, -4)
end

function ListFrame:ShowConfirmDialog(title, message, onConfirm)
    local ui = self.ui
    -- Close any other open dialog first (including any previous confirmation)
    self:CloseActiveDialog()

    -- Create confirmation modal
    local modal = CreateFrame("Frame", nil, self.frame, BackdropTemplateMixin and "BackdropTemplate")
    self.activeDialog = modal  -- Track this as the active dialog
    modal:SetFrameStrata("FULLSCREEN")
    modal:SetSize(300, 150)
    modal:SetPoint("CENTER", self.frame, "CENTER", 0, 0)

    -- Clear active dialog when hidden
    modal:SetScript("OnHide", function()
        if self.activeDialog == modal then
            self.activeDialog = nil
        end
    end)
    if BackdropTemplateMixin then
        Mixin(modal, BackdropTemplateMixin)
    end
    modal:SetBackdrop(ui.backdrops.main)
    local bgR, bgG, bgB, bgA = unpack(ui.colors.background)
    modal:SetBackdropColor(bgR, bgG, bgB, bgA)
    modal:SetBackdropBorderColor(bgR, bgG, bgB, bgA)
    modal:EnableMouse(true)

    -- Title
    local titleText = modal:CreateFontString(nil, "OVERLAY")
    titleText:SetFont(font, 12, "")
    titleText:SetPoint("TOP", modal, "TOP", 0, -15)
    titleText:SetText(title)
    titleText:SetTextColor(1, 1, 1, 1)

    -- Message
    local messageText = modal:CreateFontString(nil, "OVERLAY")
    messageText:SetFont(font, 10, "")
    messageText:SetPoint("CENTER", modal, "CENTER", 0, 5)
    messageText:SetWidth(260)
    messageText:SetText(message)
    messageText:SetTextColor(1, 1, 1, 1)  -- White text

    -- Confirm button (green - on the right)
    local confirmBtn = self:CreateStyledButton(modal, AA.t("list_confirm"), 70, "success")
    confirmBtn:SetPoint("BOTTOMRIGHT", modal, "BOTTOMRIGHT", -15, 15)
    confirmBtn:SetScript("OnClick", function()
        modal:Hide()
        if onConfirm then
            onConfirm()
        end
    end)

    -- Cancel button (red - to the left of confirm)
    local cancelBtn = self:CreateStyledButton(modal, AA.t("list_cancel"), 70, "danger")
    cancelBtn:SetPoint("RIGHT", confirmBtn, "LEFT", -10, 0)
    cancelBtn:SetScript("OnClick", function()
        modal:Hide()
    end)

    local closeBtn = guiWidgets.CreateWindowCloseButton(modal, function()
        modal:Hide()
    end)
    closeBtn:SetPoint("TOPRIGHT", modal, "TOPRIGHT", -4, -4)
end

function ListFrame:FilterList(searchText)
    -- Just refresh the list, which will apply the filter
    self:RefreshList()
end

function ListFrame:MatchesSearch(spellId, config, searchText)
    if not searchText or searchText == "" then
        return true
    end

    -- Check spell ID
    if tostring(spellId):find(searchText, 1, true) then
        return true
    end

    -- Check spell name based on list type
    if self.listType == "spell" then
        -- For spell lists, get name from the spell ID itself
        local name = GetSpellInfo(spellId)
        if name and name:lower():find(searchText, 1, true) then
            return true
        end
    elseif self.listType == "number" then
        -- For number lists, check if there's a spell field for name lookup
        if type(config) == "table" and config.spell then
            local associatedSpellId = tonumber(config.spell)
            if associatedSpellId then
                local name = GetSpellInfo(associatedSpellId)
                if name and name:lower():find(searchText, 1, true) then
                    return true
                end
            end
        end
    end
    -- For text lists, no spell name checking

    -- Check config values
    -- Handle true as empty config
    if type(config) ~= "table" then
        return false -- Empty config won't match field searches
    end
    
    for _, field in ipairs(self.fields) do
        local value = config[field.key]
        if value ~= nil then
            -- Check field labels and values
            if field.label:lower():find(searchText, 1, true) then
                return true
            end
            if tostring(value):lower():find(searchText, 1, true) then
                return true
            end
        end
    end

    return false
end

function ListFrame:DeleteCurrentProfile()
    local currentProfile = self.listData.activeProfile
    if not currentProfile then
        AA.alert(AA.colors.warlock .. AA.t("list_no_profile_selected"), 1)
        return
    end

    -- Prevent deleting Master profile
    if currentProfile == "Master" then
        AA.alert(AA.colors.warlock .. AA.t("list_cannot_delete_master"), 1)
        return
    end

    -- No need to check profile count since Master profile always exists as fallback
    -- Users can delete all custom profiles and still have Master available

    -- Truncate profile name if too long for display
    local displayName = currentProfile
    if string.len(displayName) > 20 then
        displayName = string.sub(displayName, 1, 17) .. "..."
    end

    -- Show confirmation dialog
    self:ShowConfirmDialog(
            AA.t("list_delete_profile"),
            AA.t("list_confirm_delete") .. " the profile '" .. displayName .. "'?\n\n" .. AA.t("list_cannot_undo"),
            function()
                -- Delete the profile
                self.listData.profiles[currentProfile] = nil

                -- Switch to the first available profile, or Master if no profiles remain
                local newProfile = nil
                for profileName in pairs(self.listData.profiles) do
                    newProfile = profileName
                    break
                end

                if newProfile then
                    self.listData.activeProfile = newProfile
                    self.profileDropdown.label:SetText(newProfile)
                else
                    -- No custom profiles left, switch to Master
                    self.listData.activeProfile = "Master"
                    self.profileDropdown.label:SetText(AA.t("list_master"))
                end

                AA.alert(AA.colors.warlock .. "Profile '" .. displayName .. "' " .. AA.t("list_profile_deleted"), 1)
                self:RefreshList()
            end
    )
end

function ListFrame:ExportList()
    local currentProfile = self.listData.activeProfile
    local profile

    -- For Master profile, export the default list instead of the empty profile
    if currentProfile == "Master" and self.elementData.defaultList then
        profile = {}
        for spellId, data in pairs(self.elementData.defaultList) do
            -- Convert empty tables to true for proper serialization
            if type(data) == "table" and next(data) == nil then
                profile[tostring(spellId)] = true
            else
                profile[tostring(spellId)] = data
            end
        end
    else
        -- Also handle regular profiles
        profile = {}
        for spellId, data in pairs(self.listData.profiles[currentProfile] or {}) do
            -- Convert empty tables to true for proper serialization
            if type(data) == "table" and next(data) == nil then
                profile[tostring(spellId)] = true
            else
                profile[tostring(spellId)] = data
            end
        end
    end

    if not profile or not next(profile) then
        AA.alert(AA.colors.warlock .. AA.t("alert_no_data_export"), 1)
        return
    end

    local encoded = AA.encode(profile)
    local exportData = AA.encrypt2(encoded)

    AA.protected.CopyToClipboard(exportData)

    -- Truncate profile name if too long for display
    local displayName = currentProfile
    if string.len(displayName) > 20 then
        displayName = string.sub(displayName, 1, 17) .. "..."
    end
    AA.alert(AA.colors.warlock .. "Profile '" .. displayName .. "' " .. AA.t("list_profile_exported"), 1)
end

function ListFrame:Show()
    self.frame:Show()
end

function ListFrame:Hide()
    self.frame:Hide()
end

-- Export ListFrame
AA.ListFrame = ListFrame

-- Function to get list data by variable name (now just returns the cached version)
function AA.GetList(varName)
    if not AA.settings.global_lists or not AA.settings.global_lists[varName] then
        return nil
    end

    local listData = AA.settings.global_lists[varName]
    local activeProfile = listData.activeProfile or "Master"  -- Changed default from "default" to "Master"

    -- Return cached version if it exists (from runtime cache, not settings!)
    if listCaches[varName] and listCaches[varName][activeProfile] then
        return listCaches[varName][activeProfile]
    end

    -- If no cache exists, build it
    updateListCache(varName)

    -- Return the newly built cache
    if listCaches[varName] and listCaches[varName][activeProfile] then
        return listCaches[varName][activeProfile]
    end

    -- Fallback to empty table
    return {}
end
