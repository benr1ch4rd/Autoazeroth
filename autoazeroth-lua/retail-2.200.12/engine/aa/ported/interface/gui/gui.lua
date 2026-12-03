-- PORTED TO AA -- aa/ported/interface/gui/gui.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/interface/gui/gui.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.
--
-- Updated for 12.1 (Season 2).
--
-- NOT cosmetic. Element.List now clears its own var out of the element group's
-- saved table at registration:
--     if rawget(elementGroup.saved, config.var) ~= nil then
--         rawset(elementGroup.saved, config.var, nil)
--     end
-- List contents live in AA.settings.global_lists. A stale copy under the
-- workspace `saved` table shadowed that, so a list could read back whatever was
-- persisted into the workspace instead of the real global list. raw* is used
-- deliberately: `saved` is metatable-backed, and a plain read/write would run
-- the accessors and could re-create the very key being removed.
--
-- To verify a version change, compare the original module bodies first.
--
-- Comparing only the reconstructed source can give false positives:
-- different tools can expand the same arithmetic differently. That comparison
-- can report changes even when the module body is identical.

local defaultWorkspaceName = "engine"
local defaultWorkspaceKey = "workspace_" .. defaultWorkspaceName

local unlocker, AA = ...;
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


-- A template frame's children (Low / High / Text). The frame is anonymous, so there is no
-- <name>Low global to look up; the template's parentKey is the only way in. A frame without
-- the key gets a no-op stand-in, so a missing label never throws.
local NO_CHILD = setmetatable({}, { __index = function() return function() end end })
local function templateChild(frame, suffix)
    local r = frame[suffix]
    if r ~= nil then return r end
    return NO_CHILD
end

local bin, lerp, cubicBezier = AA['bin'], AA['lerp'], AA['cubicBezier'];

local function createHexColor(rgb)
    local hexString = "|cFF";
    if #rgb > 3 then
        rgb[4] = nil; -- Remove alpha if present
    end

    for _, value in pairs(rgb) do
        if type(value) == "number" then
            value = value * 255;
            local hex = "";

            while value > 0 do
                local digit = math.fmod(value, 16) + 1;
                hex = strsub("0123456789ABCDEF", digit, digit) .. hex;
                value = floor(value / 16);
            end

            if strlen(hex) == 0 then
                hex = "00";
            elseif strlen(hex) == 1 then
                hex = "0" .. hex;
            end

            hexString = hexString .. hex;
        end
    end

    return hexString;
end

local function clamp(value)
    return min(max(value, 0), 1);
end

local HEADER_CONTENT_GAP = 12

local GUI = {
    backdrops = {
        main = {
            bgFile = "Interface\\Buttons\\WHITE8X8",
            edgeFile = "Interface\\Buttons\\WHITE8X8",
            tile = true,
            tileEdge = true,
            tileSize = 16,
            edgeSize = 3,
            insets = { left = 3, right = 3, top = 3, bottom = 3 }
        },
        tooltip = {
            bgFile = "Interface\\Buttons\\WHITE8X8",
            edgeFile = "Interface\\Buttons\\WHITE8X8",
            tile = true,
            tileEdge = true,
            tileSize = 16,
            edgeSize = 16,
            insets = { left = 3, right = 3, top = 3, bottom = 3 }
        },
        white = {
            bgFile = "Interface\\Buttons\\WHITE8X8",
            tile = true,
            tileEdge = true,
            tileSize = 16,
            edgeSize = 16,
            insets = { left = 3, right = 3, top = 3, bottom = 3 }
        },
        thumb = {
            tile = true,
            tileEdge = true,
            tileSize = 16,
            edgeSize = 4,
            insets = { top = 6, left = 0, right = 0, bottom = 6 }
        },
        workspaceBar = {
            bgFile = "Interface\\Buttons\\WHITE8X8",
            edgeFile = "Interface\\Buttons\\WHITE8X8",
            tile = false,
            tileEdge = false,
            edgeSize = 1,
            insets = { left = 1, right = 1, top = 1, bottom = 1 }
        },
        workspaceButton = {
            bgFile = "Interface\\Buttons\\WHITE8X8",
            edgeFile = "Interface\\Buttons\\WHITE8X8",
            tile = false,
            tileEdge = false,
            edgeSize = 1,
            insets = { left = 1, right = 1, top = 1, bottom = 1 }
        },
        dropdownLabel = {
            bgFile = "Interface\\Buttons\\WHITE8X8",
            tile = false,
            tileEdge = false,
            insets = { left = 0, right = 0, top = 0, bottom = 0 }
        }
    },
    width = 345,
    height = 215,
    sidebarWidth = 150,
    sidebarTopOffset = 40
};
GUI['__index'] = GUI;

local Element = {};
Element['__index'] = Element;

local SPACING_SMALL = 8;
local SPACING_LARGE = 60;
local DEFAULT_COLOR = { 255, 140, 15 };

local font = AA._font

-- Centralized font sizing/flags for the main /AA UI.
-- Tweak these constants instead of sprinkling numbers everywhere.
local UI_FONT_FLAGS_OUTLINE = "OUTLINE"
local UI_FONT_FLAGS_NONE = ""

local UI_FONT_SIZE_BASE = 11
local UI_FONT_SIZE_SMALL = 10
local UI_FONT_SIZE_MICRO = 9
local UI_FONT_SIZE_HEADER = 12
local UI_FONT_SIZE_TITLE = 14
local UI_FONT_SIZE_TAB = 13
local UI_FONT_SIZE_STATUS = 12
local UI_FONT_SIZE_STATUS_BUTTON = 11
local UI_FONT_LINE_HEIGHT = UI_FONT_SIZE_BASE + 2

local DEFAULT_FONT_SIZE = UI_FONT_SIZE_BASE
local DEFAULT_FONT_FLAGS = UI_FONT_FLAGS_OUTLINE

local function positiveNumber(value)
    local number = tonumber(value)
    if number and number > 0 then
        return number
    end
end

local function nonNegativeNumber(value)
    local number = tonumber(value)
    if number and number >= 0 then
        return number
    end
end

local function truncateTextToWidth(fontString, originalText, maxWidth)
    if not fontString or not originalText then
        return false
    end

    if not maxWidth or maxWidth <= 0 then
        fontString:SetText(originalText)
        return false
    end

    fontString:SetText(originalText)
    local function currentWidth()
        if fontString.GetUnboundedStringWidth then
            return fontString:GetUnboundedStringWidth()
        end
        return fontString:GetStringWidth()
    end

    local initialWidth = currentWidth()
    if initialWidth <= maxWidth then
        return false
    end

    local truncated = originalText
    local length = #truncated
    while length > 1 do
        length = length - 1
        truncated = string.sub(originalText, 1, length) .. "\226\128\166"
        fontString:SetText(truncated)
        if currentWidth() <= maxWidth then
            return true
        end
    end

    fontString:SetText(truncated)
    return true
end

local function normalizeColors(tbl)
    if type(tbl) ~= "table" then
        return tbl
    end

    if tbl.adjusted then
        return tbl
    end

    for key, value in pairs(tbl) do
        if type(value) == "table" then
            if not value.adjusted then
                for subKey, subValue in pairs(value) do
                    if subKey ~= 4 and type(subValue) == "number" then
                        value[subKey] = subValue / 255
                    end
                end
                value.adjusted = true
            end
        elseif key ~= 4 and type(value) == "number" then
            tbl[key] = value / 255
        end
    end

    tbl.adjusted = true
    return tbl
end

local function ensurePadding(padding)
    padding = padding or {}
    padding.top = padding.top or 0
    padding.bottom = padding.bottom or 0
    padding.left = padding.left or 0
    padding.right = padding.right or 0
    return padding
end

local function trimString(value)
    if type(value) ~= "string" then
        return value
    end

    return value:match("^%s*(.-)%s*$")
end

local RowLayout = {}

function RowLayout.normalizeOptions(options)
    options = options or {}
    local normalized = {
        gap = type(options.gap) == "number" and options.gap or 12,
        align = options.align or options.justify or "left",
        vAlign = options.vAlign or options.valign or options.alignY or "center",
        width = type(options.width) == "number" and options.width or nil,
        padding = {
            top = type(options.padding) == "table" and options.padding.top or options.paddingTop,
            bottom = type(options.padding) == "table" and options.padding.bottom or options.paddingBottom,
            left = type(options.padding) == "table" and options.padding.left or options.paddingLeft,
            right = type(options.padding) == "table" and options.padding.right or options.paddingRight,
        }
    }

    return normalized
end

local function computeAvailableRowWidth(section, options)
    local baseWidth = section:GetWidth() - section.ui.el_padding_right
    if options.width and options.width < baseWidth then
        baseWidth = options.width
    end

    local padLeft = options.padding.left or 0
    local padRight = options.padding.right or 0
    local available = baseWidth - padLeft - padRight
    if available < 0 then
        available = 0
    end

    return available
end

function RowLayout.getRuntime(rowMeta, section)
    local runtime = rowMeta.runtime

    if runtime and runtime.section ~= section then
        runtime = nil
    end

    if not runtime or not runtime.inProgress then
        runtime = runtime or {}
        runtime.section = section
        runtime.options = rowMeta.options
        runtime.frames = {}
        runtime.widths = {}
        runtime.naturalWidths = {}
        runtime.positions = {}
        runtime.totalWidth = 0
        runtime.maxElementHeight = 0
        runtime.anchorPoint = nil
        runtime.anchorParent = nil
        runtime.anchorRelPoint = nil
        runtime.baseX = 0
        runtime.baseY = 0
        runtime.availableWidth = computeAvailableRowWidth(section, rowMeta.options)
        runtime.inProgress = true
        runtime.deferredScheduled = nil
        rowMeta.runtime = runtime
    else
        runtime.options = rowMeta.options
        runtime.availableWidth = computeAvailableRowWidth(section, rowMeta.options)
    end

    return runtime
end

local function computeElementRowWidth(element)
    if element.rowWidth then
        return element.rowWidth
    end

    if element.type == "checkbox" then
        local textWidth = element.txt and element.txt:GetStringWidth() or 0
        return element:GetWidth() + textWidth + (element.textGap or 0)
    end

    return element:GetWidth() or 0
end

function RowLayout.prepareElement(runtime, element)
    local index = element.rowIndex or (#runtime.frames + 1)

    if index == 1 then
        runtime.frames = {}
        runtime.widths = {}
        runtime.naturalWidths = {}
        runtime.positions = {}
        runtime.totalWidth = 0
        runtime.maxElementHeight = 0
        runtime.anchorPoint = nil
        runtime.anchorParent = nil
        runtime.anchorRelPoint = nil
        runtime.baseX = 0
        runtime.baseY = 0
        runtime.inProgress = true
    end

    runtime.frames[index] = element
    runtime.naturalWidths[index] = computeElementRowWidth(element)

    if element.height and element.height > runtime.maxElementHeight then
        runtime.maxElementHeight = element.height
    end
end

function RowLayout.positionFirst(section, runtime, element, previousElement)
    local options = runtime.options

    if options.padding.left ~= nil then
        element.padding.left = options.padding.left
    end
    if options.padding.top ~= nil then
        element.padding.top = options.padding.top
    end
    if options.padding.bottom ~= nil then
        element.padding.bottom = options.padding.bottom
    end

    if previousElement and previousElement['rowMeta'] then
        local elements = section['elements']
        if elements then
            local rowMeta = previousElement['rowMeta']
            for i = #elements, 1, -1 do
                local candidate = elements[i]
                if candidate ~= element and candidate['rowMeta'] == rowMeta and candidate['rowIndex'] == 1 then
                    previousElement = candidate
                    break
                end
            end

        end
    end

    local paddingLeft = element.padding.left or 0

    if previousElement then
        local anchor, parent, relPoint, _, anchorY = previousElement:GetPoint()
        local prevHeight = previousElement.height or previousElement:GetHeight() or 0
        local prevBottom = (previousElement.padding and previousElement.padding.bottom) or 0
        local yOffset = prevHeight + prevBottom + (element.padding.top or 0)
        runtime.anchorPoint = anchor
        runtime.anchorParent = parent
        runtime.anchorRelPoint = relPoint
        runtime.baseY = anchorY - yOffset
    else
        runtime.anchorPoint = "TOPLEFT"
        runtime.anchorParent = section
        runtime.anchorRelPoint = "TOPLEFT"
        runtime.baseY = -(element.padding.top or 0)
    end

    runtime.baseX = paddingLeft
end

function RowLayout.positionNext(runtime, element)
    element.padding.left = 0
    element.padding.right = 0
    element.padding.top = 0
    element.padding.bottom = 0
end

local function parsePercentValue(value)
    if type(value) == "string" then
        local numeric = tonumber(value:gsub("%%", ""))
        if numeric then
            return max(numeric, 0) / 100
        end
    elseif type(value) == "number" then
        if value > 0 and value <= 1 then
            return value
        end
    end
    return nil
end

local function parseAbsoluteValue(value)
    if type(value) == "number" then
        if value > 1 then
            return value
        end
    elseif type(value) == "string" then
        if not value:find("%%") then
            local numeric = tonumber(value)
            if numeric then
                return numeric
            end
        end
    end
    return nil
end

local function applyRowAlignment(runtime, count, gap)
    local options = runtime.options
    local available = runtime.availableWidth or 0
    local usedWidth = runtime.totalWidth or 0

    if count <= 1 then
        local width = runtime.widths[1] or 0
        if options.align == "center" and width < available then
            return (available - width) / 2, gap
        elseif options.align == "right" and width < available then
            return available - width, gap
        end
        return 0, gap
    end

    if options.align == "center" and usedWidth < available then
        return (available - usedWidth) / 2, gap
    elseif options.align == "right" and usedWidth < available then
        return available - usedWidth, gap
    elseif options.align == "space-between" then
        local innerWidth = 0
        for i = 1, count do
            innerWidth = innerWidth + (runtime.widths[i] or 0)
        end
        local gapCount = count - 1
        if gapCount > 0 and available > innerWidth then
            local newGap = (available - innerWidth) / gapCount
            return 0, max(newGap, 0)
        end
    end

    return 0, gap
end

function RowLayout.applyElementWidth(element, width)
    if not element or not width or width <= 0 then
        return width or 0
    end

    if element.type == "dropdown" or element.type == "multiDropdown" then
        element:SetWidth(width)
        if element.label then
            element.label:SetWidth(max(0, width - 28))
        end
        if element.text then
            element.text:SetWidth(max(0, width - 28))
        end
        if element.scroll and element.scroll.frame then
            element.scroll.frame:SetWidth(width)
            if element.scroll.child then
                element.scroll.child:SetWidth(width)
            end
        end
        if element.RerenderDropdownMenu then
            element:RerenderDropdownMenu()
        end
    elseif element.type == "slider" or element.type == "doubleSlider" then
        element:SetWidth(width)
        local halfPad = (element.rowMeta and element.padding and element.padding.left or 0)
        if element.TEXT then
            element.TEXT:SetWidth(width)
        end
        if element.lowText then
            element.lowText:ClearAllPoints()
            element.lowText:SetPoint("TOPLEFT", element, "BOTTOMLEFT", halfPad + 7, -3)
        end
        if element.highText then
            element.highText:ClearAllPoints()
            element.highText:SetPoint("TOPRIGHT", element, "BOTTOMRIGHT", -7, -3)
        end
    elseif element.type == "list" then
        element:SetWidth(width)
    elseif element.type == "text" then
        element:SetWidth(width)
        local fontString = element.fontString or element['fontString']
        if fontString then
            fontString:SetWidth(width)
        end
    elseif element.type == "checkbox" then
        if element.rowMeta then
            local baseWidth = element:GetWidth() or 0
            local textGap = element.textGap or 0
            local textWidth = max(1, width - baseWidth - textGap)
            if element.txt then
                element.txt:SetWidth(textWidth)
                if element.txt.SetWordWrap then
                    element.txt:SetWordWrap(false)
                end
                if element.txt.SetMaxLines then
                    element.txt:SetMaxLines(1)
                end
                if element.txt.SetNonSpaceWrap then
                    element.txt:SetNonSpaceWrap(false)
                end
            end
        else
            element:SetWidth(width)
        end
    else
        element:SetWidth(width)
    end

    element.rowWidth = width

    return width
end

function RowLayout.finalize(section, rowMeta)
    local runtime = rowMeta.runtime
    if not runtime then
        return
    end

    local frames = runtime.frames
    local count = rowMeta.count or #frames
    if count == 0 then
        rowMeta.runtime = nil
        return
    end

    local options = runtime.options
    local gap = options.gap or 0
    local gapTotal = gap * max(count - 1, 0)
    local available = runtime.availableWidth or 0
    local capacity = max(available - gapTotal, 0)

    if capacity <= 0 then
        if not runtime.deferredScheduled then
            runtime.deferredScheduled = true
            if not section._rowDeferredInProgress and not section._rowDeferredPass then
                section._rowDeferredInProgress = true
                C_Timer.After(0, function()
                    if not section then
                        return
                    end
                    section._rowDeferredInProgress = nil
                    local visible = section:IsVisible()
                    local availableWidth = section:GetWidth() - (section.ui and section.ui.el_padding_right or 0)
                    if not visible or availableWidth <= 1 then
                        section._rowDeferredPending = true
                        return
                    end
                    section._rowDeferredPass = true
                    section._rowDeferredPending = nil
                    section:RepositionElements(true)
                    section._rowDeferredPass = nil
                end)
            end
        end
        runtime.inProgress = false
        rowMeta.runtime = nil
        return
    end

    local widths = runtime.widths
    local remaining = capacity
    local percentEntries = {}
    local percentTotal = 0
    local naturalEntries = {}
    local explicitWidthMap = {}

    for idx = 1, count do
        local element = frames[idx]
        if element then
            local rowOptions = element.rowOptions or element.rowMetaOptions
            local widthOverride
            local percentOverride

            if rowOptions then
                if rowOptions.width ~= nil then
                    percentOverride = parsePercentValue(rowOptions.width)
                    if not percentOverride then
                        widthOverride = parseAbsoluteValue(rowOptions.width)
                    end
                end
            end

            if widthOverride then
                local clamped = max(widthOverride, 0)
                widths[idx] = clamped
                remaining = max(0, remaining - clamped)
                explicitWidthMap[idx] = true
            elseif percentOverride then
                table.insert(percentEntries, { idx = idx, percent = percentOverride })
                percentTotal = percentTotal + percentOverride
                explicitWidthMap[idx] = true
            else
                table.insert(naturalEntries, idx)
            end
        end
    end

    if percentTotal > 0 then
        local percentBudget = remaining
        local assigned = 0
        for _, entry in ipairs(percentEntries) do
            local width = 0
            if percentBudget > 0 then
                width = percentBudget * (entry.percent / percentTotal)
            end
            width = max(width, 0)
            widths[entry.idx] = width
            assigned = assigned + width
        end

        remaining = max(0, remaining - assigned)
    end

    if #naturalEntries > 0 then
        local naturalShare = 0
        if remaining > 0 then
            naturalShare = remaining / #naturalEntries
        end

        for _, idx in ipairs(naturalEntries) do
            widths[idx] = max(naturalShare, 0)
        end

        remaining = max(0, remaining - (naturalShare * #naturalEntries))
    end

    for idx = 1, count do
        if not widths[idx] then
            widths[idx] = runtime.naturalWidths[idx] or (frames[idx] and frames[idx]:GetWidth()) or 0
        end
        if widths[idx] < 0 then
            widths[idx] = 0
        end
    end

    local minWidths = {}
    for idx = 1, count do
        if explicitWidthMap[idx] then
            minWidths[idx] = 0
        else
            local natural = runtime.naturalWidths[idx] or 0
            local width = widths[idx] or natural
            minWidths[idx] = min(natural, width)
        end
    end

    local sumWidths = 0
    for idx = 1, count do
        sumWidths = sumWidths + (widths[idx] or 0)
    end

    local capacityWithGaps = max(available - gapTotal, 0)
    if sumWidths > 0 and capacityWithGaps > 0 and sumWidths > capacityWithGaps then
        local adjustableTotal = 0
        for idx = 1, count do
            local width = widths[idx] or 0
            local minWidth = minWidths[idx] or 0
            local extra = width - minWidth
            if extra > 0 then
                adjustableTotal = adjustableTotal + extra
            end
        end

        local overflow = sumWidths - capacityWithGaps

        if adjustableTotal > 0 then
            local scale = max(adjustableTotal - overflow, 0) / adjustableTotal
            sumWidths = 0
            for idx = 1, count do
                local minWidth = minWidths[idx] or 0
                local width = widths[idx] or 0
                local extra = width - minWidth
                if extra > 0 then
                    extra = extra * scale
                else
                    extra = 0
                end
                widths[idx] = minWidth + extra
                sumWidths = sumWidths + widths[idx]
            end
        else
            local scale = capacityWithGaps / sumWidths
            sumWidths = 0
            for idx = 1, count do
                widths[idx] = (widths[idx] or 0) * scale
                sumWidths = sumWidths + widths[idx]
            end
        end
    end

    runtime.totalWidth = sumWidths + gapTotal

    local offset, gapSpacing = applyRowAlignment(runtime, count, gap)
    local cursor = runtime.baseX + offset
    local baseY = runtime.baseY
    local maxHeight = runtime.maxElementHeight

    for idx = 1, count do
        local element = frames[idx]
        local width = widths[idx] or 0
        if element then
            width = RowLayout.applyElementWidth(element, width)
            local y = baseY
            -- Prefer the actual frame height for visual alignment; fallback to declared height
            local alignHeight = (element.GetHeight and element:GetHeight()) or element.height or 0
            if options.vAlign == "center" then
                y = baseY - ((maxHeight - alignHeight) / 2)
            elseif options.vAlign == "bottom" then
                y = baseY - (maxHeight - alignHeight)
            end

            element:ClearAllPoints()
            element:SetPoint(runtime.anchorPoint, runtime.anchorParent, runtime.anchorRelPoint, cursor, y)
            element.originalPos = { element:GetPoint() }
        end

        cursor = cursor + width + ((idx < count and gapSpacing) or 0)
    end

    local first = frames[1]
    if first then
        first.height = maxHeight

        if options.padding.top ~= nil then
            first.padding.top = options.padding.top
        end
        if options.padding.bottom ~= nil then
            first.padding.bottom = options.padding.bottom
        end
        if options.padding.left ~= nil then
            first.padding.left = options.padding.left
        end
        if options.padding.right ~= nil then
            first.padding.right = options.padding.right
        end

        for idx = 2, count do
            local element = frames[idx]
            if element then
                if options.padding.top ~= nil then
                    element.padding.top = 0
                end
                if options.padding.bottom ~= nil then
                    element.padding.bottom = 0
                end
            end
        end

        local rowHeight = maxHeight + (first.padding.top or 0) + (first.padding.bottom or 0)
        section.uh = section.uh + rowHeight
        if section.uh >= section.vh then
            section.sh = section.uh
        end
    end

    if runtime then
        runtime.inProgress = false
    end
    rowMeta.runtime = nil

    if not section._rowDeferredInProgress and not section._rowDeferredPass then
        section._rowDeferredInProgress = true
        C_Timer.After(0, function()
            if not section then
                return
            end
            section._rowDeferredInProgress = nil
            local visible = section:IsVisible()
            local availableWidth = section:GetWidth() - (section.ui and section.ui.el_padding_right or 0)
            if not visible or availableWidth <= 1 then
                section._rowDeferredPending = true
                return
            end
            section._rowDeferredPass = true
            section._rowDeferredPending = nil
            section:RepositionElements(true)
            section._rowDeferredPass = nil
        end)
    end
end

GUI.New = function(self, workspaceName, options)
    if not workspaceName or type(workspaceName) ~= "string" or workspaceName == "" then
        AA.printDev("[GUI] Workspace name is required when creating a new workspace instance.")
        return nil
    end

    -- Parse options
    options = options or {}
    local isFullFrame = options.full == true

    local layoutConfig = type(options.layout) == "table" and options.layout or {}
    local widthOverride = positiveNumber(layoutConfig.width)
    local heightOverride = positiveNumber(layoutConfig.height)
    local sidebarOverride = nonNegativeNumber(layoutConfig.sidebarWidth)

    local topWidth = positiveNumber(options.width)
    if topWidth then
        widthOverride = topWidth
    end

    local topHeight = positiveNumber(options.height)
    if topHeight then
        heightOverride = topHeight
    end

    local topSidebar = nonNegativeNumber(options.sidebarWidth)
    if topSidebar ~= nil then
        sidebarOverride = topSidebar
    end

    local layoutOverrides = {}
    if widthOverride then
        layoutOverrides.width = widthOverride
    end
    if heightOverride then
        layoutOverrides.height = heightOverride
    end
    if sidebarOverride ~= nil then
        layoutOverrides.sidebarWidth = sidebarOverride
    end

    -- Initialize workspaces if this is the first call
    if not AA.gui.workspaces then
        AA.gui.workspaces = {}
        AA.gui.currentWorkspace = nil
    end

    -- Create new workspace with incremental ID
    local workspace = {
        name = workspaceName,
        uid = #AA.gui.workspaces + 1, -- Simple incremental ID
        tabs = {},
        sections = {},
        isFullFrame = isFullFrame
    }

    if next(layoutOverrides) then
        workspace.layout = layoutOverrides
        if layoutOverrides.width then
            workspace.width = layoutOverrides.width
        end
        if layoutOverrides.height then
            workspace.height = layoutOverrides.height
        end
        if layoutOverrides.sidebarWidth ~= nil then
            workspace.sidebarWidth = layoutOverrides.sidebarWidth
        end
    end

    -- Make sure AA.settings has a namespace for this workspace
    local workspaceKey = "workspace_" .. workspaceName
    if not AA.settings[workspaceKey] then
        AA.settings[workspaceKey] = {}
    end

    -- Link workspace.saved to the appropriate namespace in AA.settings
    workspace.saved = AA.settings[workspaceKey]

    table.insert(AA.gui.workspaces, workspace)

    -- Set as current if it's the first tab
    if not AA.gui.currentWorkspace then
        AA.gui.currentWorkspace = workspace
    end

    if AA.gui.currentWorkspace == workspace then
        AA.gui:ApplyWorkspaceLayout(workspace)
    end

    local disableAutoOpen = AA.settings[defaultWorkspaceKey] and AA.settings[defaultWorkspaceKey].misc_disable_ui_auto_open
    if AA.gui.frame and (AA.gui.frame:IsShown() or not disableAutoOpen) then
        AA.gui.frame:Show()
        AA.gui:RenderWorkspaceBar()
    end

    -- Return a wrapper that operates within this workspace context
    local wrapper = {
        workspace = workspace,
        Group = function(self_2, options_2)
            if type(options_2) == "string" then
                options_2 = { name = options_2 }
            elseif not options_2 then
                AA.printDev("[GUI] Group options are required")
                return nil
            end

            options_2.workspace = workspace
            return AA.gui:Group(options_2)
        end,
        Tab = function(self_2, name, savedKey)
            -- Create a tab directly under the workspace (no intermediate group)
            local tab = {}
            local ui = AA.gui

            tab['__index'] = ui['tab']
            tab['parent'] = ui['frame'] and ui['frame']['tabs']
            tab['uid'] = math.random(0, 999999)
            tab['name'] = name
            tab['elements'] = {}
            tab['scrollPos'] = {}
            tab['workspace'] = workspace
            tab['ui'] = ui

            -- Handle saved data
            if type(savedKey) == "string" then
                if not workspace.saved[savedKey] then
                    workspace.saved[savedKey] = {}
                end
                tab['saved'] = workspace.saved[savedKey]
            else
                -- If no savedKey provided, use the workspace's saved data
                tab['saved'] = workspace.saved
            end

            -- Add metatable for tab functionality
            setmetatable(tab, ui.tab)

            -- Add to workspace's tabs array
            table.insert(workspace.tabs, tab)

            -- Trigger re-render
            ui:Rerender()

            return tab
        end,
        StatusFrame = function(self_2, options_2)
            -- Create StatusFrame that uses workspace's saved data
            local statusFrame = AA.gui:StatusFrame(options_2)

            -- Override the saved reference to point to workspace.saved
            if statusFrame then
                statusFrame.saved = workspace.saved
            end

            return statusFrame
        end
    }

    -- If in full frame mode, add element methods directly to the wrapper
    if isFullFrame then
        -- Create a virtual tab that represents the full frame content
        local virtualTab = {}
        local ui = AA.gui

        virtualTab['__index'] = ui['tab']
        virtualTab['parent'] = ui['frame'] and ui['frame']['tabs']
        virtualTab['uid'] = math.random(0, 999999)
        virtualTab['name'] = "fullframe"
        virtualTab['elements'] = {}
        virtualTab['scrollPos'] = {}
        virtualTab['workspace'] = workspace
        virtualTab['ui'] = ui
        virtualTab['saved'] = workspace.saved
        virtualTab['isFullFrame'] = true

        -- Add metatable for tab functionality
        setmetatable(virtualTab, ui.tab)

        -- Add to workspace's tabs array
        table.insert(workspace.tabs, virtualTab)

        -- Add element methods to the wrapper, delegating to the virtual tab
        wrapper.Checkbox = function(self_2, labelOrOptions, varName, tooltip)
            return virtualTab:Checkbox(labelOrOptions, varName, tooltip)
        end

        wrapper.Slider = function(self_2, options_2)
            return virtualTab:Slider(options_2)
        end

        wrapper.DoubleSlider = function(self_2, options_2)
            return virtualTab:DoubleSlider(options_2)
        end

        wrapper.Dropdown = function(self_2, options_2)
            return virtualTab:Dropdown(options_2)
        end

        wrapper.Text = function(self_2, textOrOptions)
            return virtualTab:Text(textOrOptions)
        end

        wrapper.Separator = function(self_2, options_2)
            return virtualTab:Separator(options_2)
        end

        wrapper.Spacer = function(self_2, options_2)
            return virtualTab:Spacer(options_2)
        end

        wrapper.Element = function(self_2, options_2)
            return virtualTab:Element(options_2)
        end

        wrapper.Sep = function(self_2)
            return virtualTab:Sep()
        end

        wrapper.Button = function(self_2, options_2)
            return virtualTab:Button(options_2)
        end

        wrapper.StatusFrame = function(self_2, options_2)
            local statusFrame = AA.gui:StatusFrame(options_2)
            if statusFrame then
                statusFrame.saved = workspace.saved
            end
            return statusFrame
        end

        wrapper.Input = function(self_2, options_2)
            return virtualTab:Input(options_2)
        end

        wrapper.List = function(self_2, options_2)
            return virtualTab:List(options_2)
        end

        -- Store reference to virtual tab for potential future use
        wrapper._virtualTab = virtualTab

        -- Set the virtual tab as the current tab for full frame mode
        ui.currentTab = virtualTab
        workspace.currentTab = virtualTab

        -- Trigger re-render
        ui:Rerender()
    end

    return wrapper, workspace.saved, AA.cmd
end

local Group = {};
Group['__index'] = Group;
GUI.Group = function(self, options)
    local group = options;

    if options['colors'] then
        for key, color in pairs(options.colors) do
            group['colors'][key] = normalizeColors(color);
        end
    end

    group['tabs'] = {};
    group['group'] = group;
    group['ui'] = self;
    group['uid'] = math.random(0, 999999);
    group['open'] = true;

    setmetatable(group, Group);

    -- Store in the appropriate workspace if specified
    local targetTab = self
    if options.workspace then
        group.workspace = options.workspace  -- Store workspace reference in the group
        targetTab = options.workspace
    elseif self.currentWorkspace then
        targetTab = self.currentWorkspace
    end

    -- Store the group in the workspace's tabs array
    if targetTab and targetTab ~= self then
        targetTab['tabs'] = targetTab['tabs'] or {}
        tinsert(targetTab.tabs, group)
    else
        self['tabs'] = self['tabs'] or self:CreateTabList();
        tinsert(self.tabs, group);
    end

    self:Rerender();

    return group;
end;
Group.Tab = function(self, name, savedKey)
    local tab = {};
    local ui = self['ui'];

    tab['__index'] = ui['tab'];
    tab['parent'] = ui['frame']['tabs'];
    tab['uid'] = math.random(0, 999999);
    tab['name'] = name;
    tab['elements'] = {};
    tab['scrollPos'] = {};
    tab['inGroup'] = self;

    -- Check if this group belongs to a workspace
    local savedRoot = ui['saved']
    if self.workspace and self.workspace.saved then
        savedRoot = self.workspace.saved
    end

    if type(savedKey) == "string" then
        if not savedRoot[savedKey] then
            savedRoot[savedKey] = {}
        end
        tab['saved'] = savedRoot[savedKey];
    else
        -- Use the workspace's saved data if available, otherwise use ui saved
        tab['saved'] = savedRoot
    end

    setmetatable(tab, ui.tab);
    tinsert(self.tabs, tab);
    self['ui']:Rerender();

    return tab;
end;
Group.ContainsTab = function(self, uid)
    for _, tab in ipairs(self.tabs) do
        if tab['uid'] == uid then
            return tab;
        end
    end
end;

Group.Expand = function(self)
    if self['open'] then
        return false;
    end
    self['group']['open'] = true;
    self['ui']:Rerender(true);
end;

Group.Collapse = function(self)
    if not self['open'] then
        return false;
    end
    self['group']['open'] = false;
    self['ui']:Rerender(true);
end;

Group.Toggle = function(self)
    if not self['open'] then
        self:Expand();
    else
        self:Collapse();
    end
end;

function GUI:Tab(tabName, configID)
    -- Step 1: Create a new table to represent the tab.
    local tabData = {}
    -- (Later, we'll set tabData's metatable to self.tab so it inherits tab behavior)
    tabData.__index = self.tab
    tabData.parent = self.frame.tabs
    tabData.name = tabName

    -- Step 2: Initialize tab properties.
    tabData.uid = math.random(0, 999999)  -- generate a unique id between 0 and 999999
    tabData.elements = {}                 -- container for tab elements
    tabData.scrollPos = {}                -- container for scroll position data

    -- If a valid config key is provided, load or retrieve saved configuration.
    if type(configID) == "string" then
        -- If there is no saved config for this key yet, load it.
        if not self.saved[configID] then
            local config = AA.getConfig(self.name .. "_" .. configID)
            rawset(self.saved, configID, config)
        end
        tabData.saved = self.saved[configID]
    end

    -- Step 3: Finalize the tab object.
    setmetatable(tabData, self.tab)

    -- Ensure the tabs list exists.
    self.tabs = self.tabs or self:CreateTabList()

    -- Check for duplicate tab names.
    for _, existingTab in ipairs(self.tabs) do
        if existingTab.name == tabName then
            AA.printDev("Tab with that name [" .. tabName .. "] already exists! Please choose another name...", true)
            return false
        end
    end

    -- Add the new tab to the tabs list.
    table.insert(self.tabs, tabData)

    -- Step 4: Re-render the UI and return the new tab.
    self:Rerender()
    return tabData
end

Element.Checkbox = function(elementGroup, labelOrOptions, varName, tooltip)
    -- 1) Figure out where the Checkbox's value is actually stored
    local config = elementGroup.saved or elementGroup.ui.saved

    -- 2) Create a base checkbox table
    local checkbox = {
        type = "checkbox",
        saved = config
    }

    -- 3) Generate a unique ID for the checkbox
    checkbox.uid = math.random(0, 999999)  -- was 2243318 - 1243319

    -- 4) Determine if the first argument is a table or a string
    if type(labelOrOptions) == "table" then
        -- We expect fields: .var, .tooltip, .text (or .name), .default
        checkbox.var = labelOrOptions.var
        checkbox.tooltip = labelOrOptions.tooltip
        checkbox.name = labelOrOptions.text or labelOrOptions.name
        checkbox.default = labelOrOptions.default

        if labelOrOptions.row ~= nil then
            checkbox.row = labelOrOptions.row
        end

        if labelOrOptions.rowOptions ~= nil then
            checkbox.rowOptions = labelOrOptions.rowOptions
        end

        if labelOrOptions.rowWidth ~= nil then
            checkbox.rowWidth = labelOrOptions.rowWidth
        end

        if labelOrOptions.rowPercent ~= nil then
            checkbox.rowPercent = labelOrOptions.rowPercent
        end

        if labelOrOptions.padding ~= nil then
            checkbox.padding = labelOrOptions.padding
        elseif labelOrOptions.pad ~= nil then
            checkbox.padding = labelOrOptions.pad
        end

        if labelOrOptions.height ~= nil then
            checkbox.height = labelOrOptions.height
        end

        if labelOrOptions.disabled ~= nil then
            checkbox.disabled = labelOrOptions.disabled
        end

        if labelOrOptions.condition ~= nil then
            checkbox.condition = labelOrOptions.condition
        end

        for key, value in pairs(labelOrOptions) do
            if checkbox[key] == nil then
                checkbox[key] = value
            end
        end
    else
        -- Otherwise, treat it as a direct label; the next args are varName & tooltip
        checkbox.name = labelOrOptions
        checkbox.var = varName
        checkbox.tooltip = tooltip
    end

    -- 5) Validate required fields
    if (type(checkbox.name) ~= "string") then
        return AA.printDev("required field [text] {string} missing in Checkbox creation")
    end
    if (type(checkbox.var) ~= "string") then
        return AA.printDev("required field [var] {string} missing in Checkbox creation")
    end

    -- 6) If there's no saved value yet, set it to default or false
    if config[checkbox.var] == nil then
        config[checkbox.var] = checkbox.default or false
    end

    -- 7) Add the checkbox to the element list
    tinsert(elementGroup.elements, checkbox)

    -- 8) If the current tab is the same as this element group, re-render the UI
    if (elementGroup.ui.currentTab and
            elementGroup.ui.currentTab.name == elementGroup.name)
    then
        elementGroup.ui:Rerender()
    end

    -- 9) Return the newly created checkbox table
    return checkbox
end

Element.Slider = function(elementGroup, options)
    if not options['var'] then
        return AA.printDev("You must provide variable for the slider value to be saved under", true)
    end

    local saved = elementGroup['saved'] or elementGroup['ui']['saved']
    local opts = options

    opts['type'] = "slider"
    opts['saved'] = saved
    opts['uid'] = math.random(0, 999999)

    opts['text'] = opts['text'] or opts['label']
    opts['name'] = options['name'] or options['text'] or options['label']

    if type(opts.var) ~= "string" then
        return AA.printDev("required field [var] {string} missing in Slider creation")
    end

    opts['min'] = opts['min'] or 0
    opts['max'] = opts['max'] or 100
    opts['step'] = opts['step'] or 1

    if type(opts.min) ~= "number" then
        return AA.printDev("required field [min] {number} missing in Slider creation")
    end
    if type(opts.max) ~= "number" then
        return AA.printDev("required field [max] {number} missing in Slider creation")
    end
    if opts['default'] and type(opts.default) ~= "number" then
        return AA.printDev("invalid value type for field [default] {number} in Slider creation")
    end

    if saved[opts['var']] == nil then
        saved[opts['var']] = opts['default'] or opts['value'] or opts['min']
    end

    table.insert(elementGroup.elements, opts)
    if elementGroup['ui']['currentTab'] and elementGroup['ui']['currentTab']['name'] == elementGroup['name'] then
        elementGroup['ui']:Rerender()
    end

    return opts
end

Element.Dropdown = function(elementGroup, options)
    -- Validate required 'var' option
    if not options['var'] then
        return AA.printDev("You must provide variable for the dropdown value to be saved under", true)
    end

    -- Get saved data reference
    local savedData = elementGroup['saved'] or elementGroup['ui']['saved']

    -- Set up dropdown configuration
    local dropdownConfig = options
    dropdownConfig['type'] = (dropdownConfig['multi'] and "multiDropdown") or "dropdown"
    dropdownConfig['saved'] = savedData
    dropdownConfig['uid'] = math.random(0, 999999)
    dropdownConfig['name'] = options['name'] or options['header'] or options['text']

    -- Validate 'var' is a string
    if type(dropdownConfig.var) ~= "string" then
        return AA.printDev("required field [var] {string} missing in Dropdown creation")
    end

    -- Initialize saved value if it doesn't exist
    if savedData[dropdownConfig['var']] == nil then
        if dropdownConfig['default'] then
            if dropdownConfig['multi'] then
                -- Multi-dropdown default handling
                if type(dropdownConfig.default) ~= "table" then
                    return AA.printDev("invalid value type for field [default] {table} missing in Multi-Dropdown creation")
                end

                savedData[dropdownConfig['var']] = {}

                -- Process each default value
                for index, defaultValue in ipairs(dropdownConfig.default) do
                    local matchedOption = nil

                    -- Find matching option if options are provided
                    if dropdownConfig['options'] then
                        for i = 1, #dropdownConfig['options'] do
                            if dropdownConfig['options'][i]['value'] == defaultValue then
                                matchedOption = dropdownConfig['options'][i]
                                break
                            end
                        end
                    end

                    -- Set the value (use tvalue if option is a table, otherwise true)
                    savedData[dropdownConfig['var']][defaultValue] = (type(matchedOption) == "table" and matchedOption['tvalue']) or true
                end
            else
                -- Single dropdown default
                savedData[dropdownConfig['var']] = dropdownConfig['default']
            end
        elseif dropdownConfig['multi'] then
            -- Initialize empty table for multi-dropdown without default
            savedData[dropdownConfig['var']] = {}
        end
    end

    -- Add to element group
    table.insert(elementGroup.elements, dropdownConfig)

    -- Re-render if this is the current tab
    if elementGroup['ui']['currentTab'] and (elementGroup['ui']['currentTab']['name'] == elementGroup['name']) then
        elementGroup['ui']:Rerender()
    end

    return dropdownConfig
end;

Element.Input = function(elementGroup, options)
    if type(options) ~= "table" then
        return AA.printDev("Input element requires a configuration table", true)
    end

    if type(options.var) ~= "string" then
        return AA.printDev("required field [var] {string} missing in Input creation")
    end

    local saved = elementGroup.saved or elementGroup.ui.saved
    local input = options

    input.type = "input"
    input.saved = saved
    input.uid = math.random(0, 999999)
    input.name = options.name or options.text or options.label

    if saved[input.var] == nil and input.default ~= nil then
        saved[input.var] = input.default
    end

    table.insert(elementGroup.elements, input)

    if elementGroup.ui.currentTab and elementGroup.ui.currentTab.name == elementGroup.name then
        elementGroup.ui:Rerender()
    end

    return input
end

Element.Text = function(elementGroup, textOrOptions)
    -- Set up text element configuration
    local textConfig = textOrOptions
    textConfig['type'] = "text"

    -- Generate unique ID and set name
    textConfig['uid'] = math.random(0, 999999)
    textConfig['name'] = textConfig['name'] or textConfig['text']

    -- Add to element group
    table.insert(elementGroup.elements, textConfig)

    -- Re-render if this is the current tab
    if elementGroup['ui']['currentTab'] and (elementGroup['ui']['currentTab']['name'] == elementGroup['name']) then
        elementGroup['ui']:Rerender()
    end

    return textConfig
end;

Element.Separator = function(container, options)
    options = options or {}
    options.type = "separator"  -- Use a dedicated separator type
    options.uid = math.random(0, 999999)
    options.height = options.height or 1  -- Height of the line
    options.color = options.color or { 1, 1, 1, 1 }  -- Pure white with full opacity by default
    options.paddingTop = options.paddingTop or 8
    options.paddingBottom = options.paddingBottom or 8
    options.marginLeft = options.marginLeft or 10
    options.marginRight = options.marginRight or 10

    table.insert(container.elements, options)

    if container.ui.currentTab and container.ui.currentTab.name == container.name then
        container.ui:Rerender()
    end
end

Element.Spacer = function(container, options)
    options = options or {}
    options.type = "spacer"  -- Use a dedicated spacer type
    options.uid = math.random(0, 999999)
    options.height = options.height or 20  -- Default height of the spacer

    table.insert(container.elements, options)

    if container.ui.currentTab and container.ui.currentTab.name == container.name then
        container.ui:Rerender()
    end
end
Element['Sep'] = Element['Separator'];

Element.Button = function(elementGroup, options)
    if type(options) ~= "table" then
        return AA.printDev("Button element requires a configuration table", true)
    end

    if type(options.onClick) ~= "function" then
        return AA.printDev("Button element requires an onClick callback", true)
    end

    local button = options
    button.type = "button"
    button.uid = math.random(0, 999999)
    button.name = options.name or options.text or options.label or "button"

    table.insert(elementGroup.elements, button)

    if elementGroup.ui.currentTab and elementGroup.ui.currentTab.name == elementGroup.name then
        elementGroup.ui:Rerender()
    end

    return button
end

Element.Element = function(elementGroup, options)
    -- Validate required options
    if type(options.factory) ~= "function" then
        return AA.printDev("You must provide .factory function that builds and returns an instance of your custom element")
    end
    if type(options.category) ~= "string" then
        return AA.printDev("You must supply .category for UI to identify the type of element")
    end

    -- Create custom element configuration
    local customElement = {}
    customElement['type'] = "custom_element"

    -- Note: 'frame' appears to be undefined in original code, likely should be 'options'
    customElement['category'] = options['category']
    customElement['frame'] = options['factory'] and options['factory']() or options['frame']

    -- Generate unique ID and add to elements
    customElement['uid'] = math.random(0, 999999)
    table.insert(elementGroup.elements, customElement)

    -- Re-render if this is the current tab
    if elementGroup['ui']['currentTab'] and (elementGroup['ui']['currentTab']['name'] == elementGroup['name']) then
        elementGroup['ui']:Rerender()
    end
end;

-- DoubleSlider: range selector with two thumbs writing to two saved vars
Element.DoubleSlider = function(elementGroup, options)
    options = options or {}
    local saved = elementGroup.saved or elementGroup.ui.saved

    if type(options.varMin) ~= "string" then
        return AA.printDev("required field [varMin] {string} missing in DoubleSlider creation")
    end
    if type(options.varMax) ~= "string" then
        return AA.printDev("required field [varMax] {string} missing in DoubleSlider creation")
    end

    options.type = "doubleSlider"
    options.saved = saved
    options.uid = math.random(0, 999999)
    options.text = options.text or options.label or options.name or "Range"
    options.min = type(options.min) == "number" and options.min or 0
    options.max = type(options.max) == "number" and options.max or 100
    options.step = type(options.step) == "number" and options.step or 1

    if saved[options.varMin] == nil then
        saved[options.varMin] = options.defaultMin or options.min
    end
    if saved[options.varMax] == nil then
        saved[options.varMax] = options.defaultMax or options.max
    end

    table.insert(elementGroup.elements, options)

    if elementGroup.ui.currentTab and (elementGroup.ui.currentTab.name == elementGroup.name) then
        elementGroup.ui:Rerender()
    end

    return options
end

Element.List = function(elementGroup, config)
    -- Validate required fields
    if type(config) ~= "table" then
        return AA.printDev("List element requires a configuration table")
    end
    if not config.text then
        return AA.printDev("List element requires .text field")
    end
    if not config.var then
        return AA.printDev("List element requires .var field")
    end

    -- List values are owned by global_lists, never by the workspace settings table.
    if rawget(elementGroup.saved, config.var) ~= nil then
        rawset(elementGroup.saved, config.var, nil)
    end

    -- Initialize the list data immediately when registered (so GetList works before GUI opens)
    if not AA.settings then
        AA.settings = {}
        AA.settings.global_lists = AA.getConfig("global_lists")
    elseif not AA.settings.global_lists then
        AA.settings.global_lists = AA.getConfig("global_lists")
    end

    -- Find which fields need indexing (just the field names, not the whole config)
    local indexFields = {}
    if config.fields then
        for _, field in ipairs(config.fields) do
            if field.index then
                table.insert(indexFields, field.key)
            end
        end
    end

    if not AA.settings.global_lists[config.var] then
        -- Initialize list settings (Master profile is never saved, always uses default)
        AA.settings.global_lists[config.var] = {
            activeProfile = "Master",
            profiles = {}, -- Don't store Master here
            indexFields = indexFields -- Just store the field names that need indexing
        }
    else
        -- Ensure existing lists have proper structure
        local listData = AA.settings.global_lists[config.var]
        if not listData.profiles then
            listData.profiles = {}
        end
        -- Remove Master if it was accidentally saved
        if listData.profiles.Master then
            listData.profiles.Master = nil
        end
        -- Update index fields
        listData.indexFields = indexFields
    end

    -- Store the default list in a runtime table (not saved)
    if not AA.listDefaults then
        AA.listDefaults = {}
    end
    AA.listDefaults[config.var] = config.defaultList

    -- Create list element
    local listElement = {
        type = "list",
        text = config.text,
        var = config.var,
        fields = config.fields or {},
        defaultList = config.defaultList or {},
        listType = config.listType,
        lastUpdated = config.lastUpdated,
        uid = math.random(0, 999999)
    }

    -- Optional per-component button palette override
    -- Usage:
    -- lists:List({
    --   text = "Manage List",
    --   var = "my_list",
    --   button = { bg = {38,38,89,1}, hover = {51,51,115,1}, text = {179,179,255,1} }
    -- })
    if type(config.button) == "table" then
        listElement.button = normalizeColors({
            bg = config.button.bg or config.button[1],
            hover = config.button.hover or config.button[2],
            text = config.button.text or config.button[3]
        })
    end

    -- Add to elements
    table.insert(elementGroup.elements, listElement)

    -- Re-render if this is the current tab
    if elementGroup.ui and elementGroup.ui.currentTab and elementGroup.ui.currentTab.name == elementGroup.name then
        elementGroup.ui:Rerender()
    end

    return listElement
end

Element.Row = function(elementGroup, options, builder)
    if type(options) == "function" then
        builder = options
        options = {}
    elseif options == nil then
        options = {}
    end

    if type(builder) ~= "function" then
        return AA.printDev("Row requires a builder function", true)
    end

    local normalizedOptions = RowLayout.normalizeOptions(options)
    local startIndex = #elementGroup.elements

    local ok, err = pcall(builder, elementGroup)
    if not ok then
        AA.printDev("[GUI] Row builder error: " .. tostring(err), true)
        return nil
    end

    local endIndex = #elementGroup.elements
    if endIndex <= startIndex then
        AA.printDev("[GUI] Row builder did not add elements", true)
        return nil
    end

    local rowMeta = {
        id = math.random(0, 999999),
        count = endIndex - startIndex,
        options = normalizedOptions
    }

    local function extractRowOptions(def)
        local options_2 = def.row or def.rowOptions
        if options_2 ~= nil and type(options_2) ~= "table" then
            options_2 = { width = options_2 }
        elseif type(options_2) == "table" then
            options_2 = {
                width = options_2.width or options_2[1]
            }
        end

        if def.rowWidth ~= nil then
            options_2 = options_2 or {}
            options_2.width = def.rowWidth
        end

        return options_2
    end

    for idx = startIndex + 1, endIndex do
        local elementDef = elementGroup.elements[idx]
        if type(elementDef) == "table" then
            elementDef._row = rowMeta
            elementDef._rowIndex = idx - startIndex
            elementDef._rowOptions = extractRowOptions(elementDef)
            elementDef.row = nil
            elementDef.rowOptions = nil
            elementDef.rowWidth = nil
            elementDef.rowPercent = nil
        end
    end

    return rowMeta
end

local framePool = {
    tab = {}, checkbox = {}, slider = {}, doubleSlider = {}, dropdown = {}, multiDropdown = {}, button = {},
    dropdownMenu = {}, dropdownMenuScrollFrame = {}, dropdownScrollChild = {},
    dropdownButton = {}, dropdownLabel = {}, text = {}, input = {}, secondarySliderThumb = {},
    separator = {}, spacer = {}, list = {}
};

local function createFrameByType(frameType)
    if frameType == "tab" then
        return CreateFrame("Button", nil, nil, nil, "UIPanelButtonTemplate")
    elseif frameType == "checkbox" then
        return CreateFrame("CheckButton")
    elseif frameType == "slider" or frameType == "doubleSlider" then
        return plainSlider(nil)
    elseif frameType == "dropdown" or frameType == "multiDropdown" then
        return CreateFrame("Button")
    elseif frameType == "button" then
        return CreateFrame("Button")
    elseif frameType == "input" then
        return CreateFrame("Frame")
    elseif frameType == "dropdownMenu" then
        return CreateFrame("Frame")
    elseif frameType == "dropdownMenuScrollFrame" then
        return CreateFrame("ScrollFrame", nil, nil, "UIPanelScrollFrameTemplate")
    elseif frameType == "dropdownScrollChild" or frameType == "dropdownButton" or frameType == "dropdownLabel" or frameType == "text" then
        return CreateFrame(frameType == "dropdownScrollChild" and "Frame" or "Button")
    elseif frameType == "secondarySliderThumb" then
        return CreateFrame("Frame")
    elseif frameType == "separator" then
        return CreateFrame("Frame")  -- Back to simple frame
    elseif frameType == "spacer" then
        return CreateFrame("Frame")  -- Spacer is just an invisible frame
    elseif frameType == "list" then
        return CreateFrame("Button")  -- List uses a button frame
    end
end

local function getOrCreateFrame(parent, frameType)
    local frame = tremove(framePool[frameType]) or createFrameByType(frameType);
    frame:Show();
    if parent then
        frame:SetParent(parent);
    end
    return frame;
end
GUI.CreateTabList = function(self)
    return setmetatable({}, {
        __index = function(tabList, tabName)
            return self:FindTabObject(tabName)
        end
    })
end;
GUI.CreateSection = function(self, name, width, xOffset, yOffset, bgAlpha)
    -- Initialize default parameters
    yOffset = yOffset or 12
    xOffset = xOffset or 12
    bgAlpha = bgAlpha or 0

    -- Local variables
    local parentFrame = self['frame']
    local section = CreateFrame("Frame", nil, parentFrame, BackdropTemplate)
    parentFrame[name] = section

    local scrollbar
    local accentR, accentG, accentB
    local gui = self

    -- Section initialization
    section:SetParent(parentFrame)
    section['elements'] = {}
    section['tabs'] = GUI:CreateTabList()
    section['ui'] = self
    section['name'] = name
    section:SetHeight(parentFrame:GetHeight() - yOffset)
    section:SetWidth(width - bgAlpha)
    section:ClearAllPoints()
    section:SetPoint("TOPLEFT", parentFrame, "TOPLEFT", xOffset + bgAlpha, -yOffset)
    section._layoutMeta = {
        xOffset = xOffset,
        yOffset = yOffset,
        width = width,
        bgAlpha = bgAlpha
    }

    -- Scroll system initialization
    section['scroll'] = {
        pos = 1,
        history = {},
        momentum = {},
        frame = plainSlider(section)
    }

    -- Reset function
    section.reset = function(self_2, keepScroll)
        self_2['vh'] = self_2:GetHeight()
        self_2['sh'] = self_2:GetHeight()
        self_2['uh'] = 0
        self_2['overflow'] = 1
        self_2['tabs'] = GUI:CreateTabList()
        self_2['elements'] = {}
        self_2['scroll']['pos'] = (keepScroll and self_2['scroll']['pos']) or 1
    end

    section:reset()
    scrollbar = section['scroll']['frame']

    -- Configure scrollbar
    Mixin(scrollbar, BackdropTemplateMixin)
    scrollbar:ClearAllPoints()
    scrollbar:SetPoint("RIGHT", section, "RIGHT", -2, 5)
    scrollbar:SetFrameStrata("HIGH")
    scrollbar:SetOrientation("VERTICAL")
    scrollbar:SetThumbTexture("Interface\\Buttons\\WHITE8X8")
    scrollbar:SetBackdrop(nil)
    scrollbar:SetBackdropColor(0, 0, 0, 0)
    scrollbar:SetBackdropBorderColor(1, 1, 1, 0.6)

    if scrollbar['NineSlice'] then
        scrollbar['NineSlice']:Hide()
    end

    if scrollbar['Thumb'] then
        scrollbar['Thumb']:SetHeight(((section['vh'] / section['sh']) * section:GetHeight()) - 20)
        scrollbar['Thumb']:SetWidth(2)
    end

    -- Set accent colors
    if (self['currentTabAccentColors'] or self['colors']['accent']) then
        accentR, accentG, accentB = unpack(self['currentTabAccentColors'] or self['colors']['accent'])
    else
        accentR, accentG, accentB = unpack(DEFAULT_COLOR)
    end

    if scrollbar['Thumb'] then
        scrollbar['Thumb']:SetVertexColor(accentR, accentG, accentB, 1)
        scrollbar['ThumbPos'] = { scrollbar['Thumb']:GetPoint() }
        Mixin(scrollbar.Thumb, BackdropTemplateMixin)
        scrollbar['Thumb']:SetBackdrop(slider_thumb_bd)
    end

    scrollbar:SetValue(section['scroll'].pos)
    scrollbar:SetScript("OnValueChanged", function(self_2)
        section['scroll']['pos'] = self_2:GetValue()
    end)
    scrollbar:SetValueStep(1)
    templateChild(scrollbar, "Low"):SetText("")
    templateChild(scrollbar, "High"):SetText("")

    -- Set scrollbar dimensions
    scrollbar:SetWidth(3)
    scrollbar:SetHeight(section['vh'] - 10)
    scrollbar:SetMinMaxValues(1, (section['overflow'] * SPACING_SMALL) + SPACING_LARGE)

    -- Continue with OnUpdate and other scripts
    -- OnUpdate script for scroll handling
    section:SetScript("OnUpdate", function(frame)
        -- Calculate overflow and scrollbar visibility
        local scrollOffset = ((section['sh'] > section['vh']) and SPACING_LARGE) or -7
        section['overflow'] = (section['sh'] - section['vh']) + 1

        if scrollbar['Thumb'] then
            scrollbar['Thumb']:SetHeight(((section['vh'] / section['sh']) * section:GetHeight()) - 20)
        end

        scrollbar:SetMinMaxValues(1, (section['overflow'] * SPACING_SMALL) + scrollOffset)
        section['hovering'] = frame:IsMouseOver()

        -- Momentum scrolling variables
        local scrollVelocity = 0
        local lastDirection = nil
        local dampening = 0.475
        local currentTime = GetTime()

        -- Process momentum scrolling
        for i = #section['scroll']['momentum'], 1, -1 do
            local momentum = section['scroll']['momentum'][i]
            local direction = momentum['direction']
            local endTime = momentum['ends']
            local remainingTime = (endTime - currentTime) / 0.6

            if remainingTime < 0 then
                tremove(section['scroll'].momentum, i)
            else
                lastDirection = direction
                if i == 1 then
                    if direction == "DOWN" then
                        if lastDirection ~= "DOWN" then
                            scrollVelocity = 0
                            dampening = 0
                            scrollVelocity = scrollVelocity + remainingTime
                        else
                            scrollVelocity = scrollVelocity + remainingTime
                            dampening = dampening + 0.2
                        end
                    elseif lastDirection ~= "UP" then
                        scrollVelocity = 0
                        dampening = 0
                        scrollVelocity = scrollVelocity - remainingTime
                    else
                        scrollVelocity = scrollVelocity - remainingTime
                        dampening = dampening + 0.2
                    end
                elseif direction == "DOWN" then
                    scrollVelocity = scrollVelocity + remainingTime
                    dampening = dampening + 1
                else
                    scrollVelocity = scrollVelocity - remainingTime
                    dampening = dampening + 1
                end
            end
        end

        -- Apply scroll velocity
        scrollVelocity = scrollVelocity * dampening
        if abs(scrollVelocity) > 0 then
            scrollbar:SetValue(scrollbar:GetValue() + scrollVelocity)
        end

        -- Show/hide scrollbar thumb based on content
        if scrollbar['Thumb'] then
            if (section['vh'] / section['sh']) >= 0.98 then
                scrollbar['Thumb']:Hide()
            else
                scrollbar['Thumb']:Show()
            end
        end

        -- Save scroll position for current tab
        local currentTab = gui['currentTab']
        if currentTab and currentTab['scrollPos'] then
            currentTab['scrollPos'][name] = section['scroll']['pos']
        end
    end)

    -- Mouse wheel handler for momentum scrolling
    -- Ensure the section actually receives mouse wheel events
    if section.EnableMouseWheel then
        section:EnableMouseWheel(true)
    end

    section:SetScript("OnMouseWheel", function(self_2, delta)
        if delta == -1 then
            table.insert(section['scroll'].momentum, { direction = "DOWN", ends = GetTime() + 0.6 })
        elseif delta == 1 then
            table.insert(section['scroll'].momentum, { direction = "UP", ends = GetTime() + 0.6 })
        end
    end)

    section:HookScript("OnShow", function(self_2)
        if self_2._rowDeferredPending and not self_2._rowDeferredInProgress then
            self_2._rowDeferredPass = true
            self_2._rowDeferredPending = nil
            self_2:RepositionElements(true)
            self_2._rowDeferredPass = nil
        end
    end)

    section:HookScript("OnSizeChanged", function(self_2)
        if self_2._rowSizePending then
            return
        end
        self_2._rowSizePending = true
        C_Timer.After(0, function()
            if not self_2 then
                return
            end
            self_2._rowSizePending = nil
            local visible = self_2:IsVisible()
            local availableWidth = self_2:GetWidth() - (self_2.ui and self_2.ui.el_padding_right or 0)
            if not visible or availableWidth <= 1 then
                self_2._rowDeferredPending = true
                return
            end
            self_2._rowDeferredPass = true
            self_2._rowDeferredPending = nil
            self_2:RepositionElements(true)
            self_2._rowDeferredPass = nil
        end)
    end)

    -- Clear method - cleans up tabs and elements
    section.Clear = function(self_2, keepScroll)
        -- Clean up tabs
        if section['tabs'] then
            for _, tab in ipairs(section.tabs) do
                tab:SetAlpha(0)
                tab:Hide()
                table.insert(framePool['tab'], tab)
            end
        end

        -- Clean up elements
        if section['elements'] then
            for _, element in ipairs(section.elements) do
                if element['SetOpen'] then
                    element:SetOpen(false)
                end
                if element['CleanUp'] then
                    element:CleanUp()
                end
                element:Hide()
                table.insert(framePool[element['type']], element)
            end
        end

        section:reset(keepScroll)
    end

    -- RepositionElements method - handles element layout
    section.RepositionElements = function(self_2, unused)
        local elements = self_2['elements']
        self_2['uh'] = 0

        for index, element in ipairs(elements) do
            local skipHeight = false

            if element['rowMeta'] then
                local rowMeta = element['rowMeta']
                local runtime = RowLayout.getRuntime(rowMeta, self_2)

                RowLayout.prepareElement(runtime, element)

                if element['rowIndex'] == 1 then
                    local previousElement = elements[index - 1]
                    RowLayout.positionFirst(self_2, runtime, element, previousElement)
                else
                    RowLayout.positionNext(runtime, element)
                end

                if element['rowIndex'] == rowMeta.count then
                    RowLayout.finalize(self_2, rowMeta)
                end

                skipHeight = true
            else
                local previousElement = elements[index - 1]

                if previousElement then
                    local anchorElement = previousElement
                    if previousElement['rowMeta'] then
                        local rowMeta = previousElement['rowMeta']
                        for i = index - 1, 1, -1 do
                            local candidate = elements[i]
                            if candidate['rowMeta'] == rowMeta and candidate['rowIndex'] == 1 then
                                anchorElement = candidate
                                break
                            end
                        end
                    end

                    local anchor, _, __2, __3, anchorY = anchorElement:GetPoint()
                    local prevHeight = anchorElement['height']
                    local prevPaddingBottom = anchorElement['padding']['bottom']
                    local yOffset_2 = prevHeight + prevPaddingBottom + element['padding']['top']
                    element:SetPoint(anchor, element['padding']['left'], anchorY - yOffset_2)
                    element['originalPos'] = { element:GetPoint() }
                else
                    element:SetPoint("TOPLEFT", self_2, "TOPLEFT", element['padding']['left'], -element['padding']['top'])
                    element['originalPos'] = { element:GetPoint() }
                end
            end

            if not skipHeight then
                local elementHeight = element['height'] + element['padding']['top'] + element['padding']['bottom']
                self_2['uh'] = self_2['uh'] + elementHeight
                if self_2['uh'] >= self_2['vh'] then
                    self_2['sh'] = self_2['uh']
                end
            end
        end
    end

    -- AddElement method - adds a new element to the section
    section.AddElement = function(self_2, newElement)
        local elements = self_2['elements']

        if newElement['rowMeta'] then
            local rowMeta = newElement['rowMeta']
            local runtime = RowLayout.getRuntime(rowMeta, self_2)

            RowLayout.prepareElement(runtime, newElement)

            if newElement['rowIndex'] == 1 then
                local previousElement = elements[#elements]
                RowLayout.positionFirst(self_2, runtime, newElement, previousElement)
            else
                RowLayout.positionNext(runtime, newElement)
            end

            table.insert(elements, newElement)

            if newElement['rowIndex'] == rowMeta.count then
                RowLayout.finalize(self_2, rowMeta)
            end

            return
        end

        if #elements > 0 then
            local lastElement = elements[#elements]
            local anchorElement = lastElement
            if lastElement['rowMeta'] then
                local rowMeta = lastElement['rowMeta']
                for i = #elements, 1, -1 do
                    local candidate = elements[i]
                    if candidate['rowMeta'] == rowMeta and candidate['rowIndex'] == 1 then
                        anchorElement = candidate
                        break
                    end
                end
            end

            local anchor, _, __2, __3, anchorY = anchorElement:GetPoint()
            local lastHeight = anchorElement['height']
            local lastPaddingBottom = anchorElement['padding']['bottom']
            local yOffset_2 = lastHeight + lastPaddingBottom + newElement['padding']['top']
            newElement:SetPoint(anchor, newElement['padding']['left'], anchorY - yOffset_2)
            newElement['originalPos'] = { newElement:GetPoint() }
        else
            newElement:SetPoint("TOPLEFT", self_2, "TOPLEFT", newElement['padding']['left'], -newElement['padding']['top'])
            newElement['originalPos'] = { newElement:GetPoint() }
        end

        local elementHeight = newElement['height'] + newElement['padding']['top'] + newElement['padding']['bottom']
        self_2['uh'] = self_2['uh'] + elementHeight
        if self_2['uh'] >= self_2['vh'] then
            self_2['sh'] = self_2['uh']
        end

        table.insert(elements, newElement)
    end

    return section
end;

GUI.RenderWorkspaceBar = function(self)
    if not self.frame then
        return
    end

    -- Create workspace bar if it doesn't exist (attached to main frame)
    if not self.workspaceBar then
        local tabBar = CreateFrame("Frame", nil, self.frame)
        self.workspaceBar = tabBar

        -- Apply BackdropTemplate mixin if needed
        if BackdropTemplateMixin then
            Mixin(tabBar, BackdropTemplateMixin)
        end

        -- Style the tab bar with transparent background
        tabBar:SetBackdrop({
            bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
            edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
            edgeSize = 1,
            insets = { left = 1, right = 1, top = 1, bottom = 1 }
        })
        tabBar:SetBackdropColor(0, 0, 0, 0)  -- Fully transparent background
        tabBar:SetBackdropBorderColor(0, 0, 0, 0)  -- No border

        -- Position seamlessly attached to main frame
        tabBar:SetHeight(30)  -- Good height for tabs
        tabBar:SetPoint("TOPLEFT", self.frame, "BOTTOMLEFT", 0, 1)  -- Seamlessly attached
        tabBar:SetPoint("TOPRIGHT", self.frame, "BOTTOMRIGHT", 0, 1)
        tabBar:SetFrameStrata(self.frame:GetFrameStrata())
        tabBar:SetFrameLevel(self.frame:GetFrameLevel() + 1)
        tabBar:Hide()  -- Initially hidden until tabs are added

        -- Add a highlight bar at the top to show connection to main UI
        local topLine = tabBar:CreateTexture(nil, "OVERLAY")
        topLine:SetColorTexture(0.4, 0.4, 0.4, 0.3)
        topLine:SetHeight(1)
        topLine:SetPoint("TOPLEFT", tabBar, "TOPLEFT", 1, -1)
        topLine:SetPoint("TOPRIGHT", tabBar, "TOPRIGHT", -1, -1)

        tabBar.tabs = {}
    end

    -- Clear existing tab buttons
    for _, tabButton in ipairs(self.workspaceBar.tabs) do
        tabButton:Hide()
        tabButton:SetParent(nil)
    end
    self.workspaceBar.tabs = {}

    -- Keep bar aligned to current frame width
    self.workspaceBar:ClearAllPoints()
    self.workspaceBar:SetPoint("TOPLEFT", self.frame, "BOTTOMLEFT", 0, 1)
    self.workspaceBar:SetPoint("TOPRIGHT", self.frame, "BOTTOMRIGHT", 0, 1)

    -- Calculate button layout with max 3 per row
    local layoutWidth, __2, layoutSidebar = self:GetWorkspaceLayout(self.currentWorkspace)
    local activeSidebar = layoutSidebar or self._activeSidebarWidth or self.sidebarWidth or 150
    local sidebarOffset = max(0, (activeSidebar or 0) - 110)

    local frameWidth = self.frame:GetWidth() or 0
    local expandedWidth = (layoutWidth or frameWidth) + sidebarOffset
    if expandedWidth > frameWidth then
        frameWidth = expandedWidth
    end

    self.workspaceBar:SetWidth(frameWidth)
    local spacing = 5   -- Space between buttons (not at edges)
    local maxButtonsPerRow = 3  -- Maximum 3 buttons per row

    -- Group workspaces into rows
    local rows = {}
    local currentRowIndex = 1
    for i, hTab in ipairs(self.workspaces) do
        if not rows[currentRowIndex] then
            rows[currentRowIndex] = {}
        end

        table.insert(rows[currentRowIndex], hTab)

        if #rows[currentRowIndex] >= maxButtonsPerRow then
            currentRowIndex = currentRowIndex + 1
        end
    end

    -- Start positioning
    local yOffset = -4   -- Start at top with small padding
    local rowHeight = 35  -- Height of each row (30 button + 5 spacing)
    local rowCount = #rows

    for rowIndex, rowWorkspaces in ipairs(rows) do
        local buttonsInRow = #rowWorkspaces
        local totalSpacing = spacing * max(buttonsInRow - 1, 0)
        local usableWidth = max(frameWidth - totalSpacing, 0)
        local baseButtonWidth = 0
        if buttonsInRow > 0 then
            baseButtonWidth = math.floor(usableWidth / buttonsInRow)
        end
        local remainder = usableWidth - (baseButtonWidth * buttonsInRow)

        local xOffset = 0  -- Start at frame edge

        for i, hTab in ipairs(rowWorkspaces) do
            -- Create custom button frame
            local tabButton = CreateFrame("Button", nil, self.workspaceBar)

            -- Set size
            local widthForButton = baseButtonWidth
            if remainder > 0 then
                widthForButton = widthForButton + 1
                remainder = remainder - 1
            end

            tabButton:SetSize(widthForButton, 30)  -- Match list button height

            -- Position with proper spacing
            tabButton:SetPoint("TOPLEFT", self.workspaceBar, "TOPLEFT", xOffset, yOffset)

            -- Add spacing for next button (except for last button in row)
            if i < buttonsInRow then
                xOffset = xOffset + widthForButton + spacing
            end

            -- Store reference
            tabButton.workspace = hTab

            -- Apply BackdropTemplate mixin if needed
            if BackdropTemplateMixin then
                Mixin(tabButton, BackdropTemplateMixin)
            end

            -- Style the button matching list frame buttons
            tabButton:SetBackdrop({
                bgFile = "Interface\\Buttons\\WHITE8X8",
                edgeFile = "Interface\\Buttons\\WHITE8X8",
                tile = false,
                tileEdge = true,
                edgeSize = 1,
                insets = { left = 1, right = 1, top = 1, bottom = 1 }
            })

            -- Create text label using the UI font
            local text = tabButton:CreateFontString(nil, "OVERLAY")
            text:SetFont(font, UI_FONT_SIZE_SMALL, UI_FONT_FLAGS_OUTLINE)
            text:SetPoint("LEFT", tabButton, "LEFT", 8, 0)
            text:SetPoint("RIGHT", tabButton, "RIGHT", -8, 0)
            text:SetJustifyH("CENTER")
            text:SetWordWrap(false)

            -- Truncate text if too long
            local maxTextWidth = max(widthForButton - 16, 0)  -- Leave padding
            local displayName = hTab.name == defaultWorkspaceName and "Engine" or hTab.name
            text:SetText(displayName)
            if text:GetStringWidth() > maxTextWidth then
                local truncated = displayName
                while text:GetStringWidth() > maxTextWidth and #truncated > 3 do
                    truncated = string.sub(truncated, 1, -2)
                    text:SetText(truncated .. "...")
                end
            end

            tabButton.text = text
            tabButton.fullName = displayName  -- Store full name for tooltip

            -- Set colors based on active state with modern design
            if hTab == self.currentWorkspace then
                -- Active tab - bright with accent
                tabButton:SetBackdropColor(0.15, 0.15, 0.15, 1)  -- Slightly lighter than bar
                tabButton:SetBackdropBorderColor(0, 0, 0, 0.5)  -- Subtle black border
                text:SetTextColor(1, 1, 1, 1)  -- Pure white text

                -- Add active indicator bar at bottom
                if not tabButton.activeBar then
                    tabButton.activeBar = tabButton:CreateTexture(nil, "OVERLAY")
                    tabButton.activeBar:SetColorTexture(0.8, 0.8, 0.8, 1)  -- White accent
                    tabButton.activeBar:SetHeight(2)
                    tabButton.activeBar:SetPoint("BOTTOMLEFT", tabButton, "BOTTOMLEFT", 1, 1)
                    tabButton.activeBar:SetPoint("BOTTOMRIGHT", tabButton, "BOTTOMRIGHT", -1, 1)
                end
                tabButton.activeBar:Show()
            else
                -- Inactive tab - subtle and blended
                tabButton:SetBackdropColor(0.05, 0.05, 0.05, 0.6)  -- Very subtle
                tabButton:SetBackdropBorderColor(0, 0, 0, 0.5)  -- Subtle black border
                text:SetTextColor(0.6, 0.6, 0.6, 1)  -- Muted gray

                if tabButton.activeBar then
                    tabButton.activeBar:Hide()
                end
            end

            -- Enhanced hover effects with tooltip
            tabButton:SetScript("OnEnter", function(btn)
                -- Show tooltip if name was truncated
                if btn.fullName and string.find(btn.text:GetText(), "%.%.%.$") then
                    AA.guiWidgets.ShowTextTooltip(btn, btn.fullName, { ui = self, anchor = "ANCHOR_TOP" })
                end

                if btn.workspace ~= self.currentWorkspace then
                    btn:SetBackdropColor(0.1, 0.1, 0.1, 0.8)  -- More visible on hover
                    btn:SetBackdropBorderColor(0, 0, 0, 0.5)  -- Keep subtle black border
                    btn.text:SetTextColor(0.9, 0.9, 0.9, 1)  -- Almost white
                else
                    -- Active tab hover - subtle glow effect
                    btn:SetBackdropColor(0.18, 0.18, 0.18, 1)
                    btn:SetBackdropBorderColor(0, 0, 0, 0.5)  -- Keep subtle black border
                end
            end)

            tabButton:SetScript("OnLeave", function(btn)
                AA.guiWidgets.HideTooltip()

                if btn.workspace ~= self.currentWorkspace then
                    btn:SetBackdropColor(0.05, 0.05, 0.05, 0.6)  -- Return to subtle
                    btn:SetBackdropBorderColor(0, 0, 0, 0.5)  -- Subtle black border
                    btn.text:SetTextColor(0.6, 0.6, 0.6, 1)
                else
                    btn:SetBackdropColor(0.15, 0.15, 0.15, 1)  -- Return to active state
                    btn:SetBackdropBorderColor(0, 0, 0, 0.5)  -- Subtle black border
                end
            end)

            -- Click handler
            tabButton:SetScript("OnClick", function(btn)
                self:SetWorkspace(btn.workspace)
            end)

            table.insert(self.workspaceBar.tabs, tabButton)
        end  -- End of inner loop (buttons in row)

        -- Move to next row
        yOffset = yOffset - rowHeight
    end  -- End of outer loop (rows)

    -- Adjust workspace bar height based on number of rows
    local barHeight = 8 + (rowCount * rowHeight)  -- 8px padding + rows
    self.workspaceBar:SetHeight(barHeight)

    if #self.workspaces > 0 and self.frame and self.frame:IsShown() then
        self.workspaceBar:Show()
    else
        self.workspaceBar:Hide()
    end

    -- Synchronize with main frame visibility
    self.workspaceBar:SetScript("OnUpdate", function(bar)
        if self.frame then
            if self.frame:IsShown() then
                if #self.workspaces > 0 then
                    bar:Show()
                end
            else
                bar:Hide()
            end
        end
    end)
end

function GUI:GetWorkspaceLayout(workspace)
    workspace = workspace or self.currentWorkspace

    local width = positiveNumber(self.width) or 325
    local height = positiveNumber(self.height) or 195
    local sidebarWidth = nonNegativeNumber(self.sidebarWidth)
    if sidebarWidth == nil then
        sidebarWidth = 150
    end

    if workspace then
        local layout = workspace.layout
        if layout then
            local layoutWidth = positiveNumber(layout.width)
            if layoutWidth then
                width = layoutWidth
            end

            local layoutHeight = positiveNumber(layout.height)
            if layoutHeight then
                height = layoutHeight
            end

            local layoutSidebar = nonNegativeNumber(layout.sidebarWidth)
            if layoutSidebar ~= nil then
                sidebarWidth = layoutSidebar
            end
        end

        local workspaceWidth = positiveNumber(workspace.width)
        if workspaceWidth then
            width = workspaceWidth
        end

        local workspaceHeight = positiveNumber(workspace.height)
        if workspaceHeight then
            height = workspaceHeight
        end

        local workspaceSidebar = nonNegativeNumber(workspace.sidebarWidth)
        if workspaceSidebar ~= nil then
            sidebarWidth = workspaceSidebar
        end
    end

    return width, height, sidebarWidth
end

function GUI:ApplyWorkspaceLayout(workspace)
    local width, height, sidebarWidth = self:GetWorkspaceLayout(workspace)

    self._activeSidebarWidth = sidebarWidth
    local baseOffset = self.sidebarTopOffset or 40
    self.viewTopOffset = baseOffset + HEADER_CONTENT_GAP

    if self.frame then
        self.frame:SetHeight(height)
        self.frame:SetWidth(width)
        if self.frame.tertiaryAccent then
            local sidebarTopOffset = self.sidebarTopOffset or 40
            self.frame.tertiaryAccent:ClearAllPoints()
            self.frame.tertiaryAccent:SetPoint("TOPLEFT", self.frame, "TOPLEFT", 0, -sidebarTopOffset)
            self.frame.tertiaryAccent:SetPoint("BOTTOMLEFT", self.frame, "BOTTOMLEFT", 0, 0)
            self.frame.tertiaryAccent:SetWidth((sidebarWidth or 0) + 1)
        end
        if self.frame.tabSeparator then
            local titleHeight = self.sidebarTopOffset or 40
            self.frame.tabSeparator:SetHeight(max(0, height - titleHeight))
            self.frame.tabSeparator:ClearAllPoints()
            self.frame.tabSeparator:SetPoint("TOPLEFT", self.frame, "TOPLEFT", sidebarWidth or 0, -titleHeight)
        end
        if self.workspaceBar then
            self.workspaceBar:ClearAllPoints()
            self.workspaceBar:SetPoint("TOPLEFT", self.frame, "BOTTOMLEFT", 0, 1)
            self.workspaceBar:SetPoint("TOPRIGHT", self.frame, "BOTTOMRIGHT", 0, 1)
            self.workspaceBar:SetWidth(self.frame:GetWidth())
        end
    end
end

GUI.SetWorkspace = function(self, workspace)
    if self.currentWorkspace == workspace then
        return
    end


    -- Hide current tab's content
    if self.currentWorkspace then
        -- Hide all groups/tabs from current workspace
        if self.frame and self.frame.tabs then
            self.frame.tabs:Hide()
        end
        if self.frame and self.frame.view then
            self.frame.view:Hide()
        end
    end

    -- Set new current tab
    self.currentWorkspace = workspace

    self:ApplyWorkspaceLayout(workspace)

    -- Show new tab's content
    if self.frame and self.frame.tabs then
        self.frame.tabs:Show()
    end
    if self.frame and self.frame.view then
        self.frame.view:Show()
    end

    -- Update workspace bar highlighting
    self:RenderWorkspaceBar()

    -- Re-render the content for the new workspace
    self:Rerender()
end

GUI.Render = function(uiData)
    -- If already rendered, exit
    if uiData.frame then
        return
    end

    -- Create main frame
    local frame = CreateFrame("Button", nil, UIParent, BackdropTemplate)
    uiData.frame = frame
    frame.ui = uiData

    frame:SetScale(uiData.scale or 1.2)

    -- Mixin + backdrop
    Mixin(frame, BackdropTemplateMixin)
    frame:SetBackdrop(uiData.backdrops.main)

    -- Color setup
    local bgR, bgG, bgB, bgA = unpack(uiData.colors.background)
    frame:SetBackdropColor(bgR, bgG, bgB, bgA)
    frame:SetBackdropBorderColor(bgR, bgG, bgB, bgA)

    AA.guiWidgets.CreateBackgroundLogo(frame, 200, 0.15)

    frame.userIdMarker = frame:CreateFontString(nil, "OVERLAY")
    frame.userIdMarker:SetFont(font, UI_FONT_SIZE_MICRO, UI_FONT_FLAGS_NONE)
    frame.userIdMarker:SetPoint("TOPLEFT", frame, "TOPLEFT", 5, -5)
    frame.userIdMarker:SetTextColor(0.65, 0.65, 0.65, 0.22)
    frame.userIdMarker:SetText(string.sub(tostring(AA.__user_id), 1, 6))

    -- Frame size
    local layoutWidth, layoutHeight = uiData:GetWorkspaceLayout()
    frame:SetHeight(layoutHeight)
    frame:SetWidth(layoutWidth)

    -- Saved position data
    local saved = uiData.saved
    local p1 = saved.ui_p1
    local p2 = saved.ui_p2
    local xVal = saved.ui_x
    local yVal = saved.ui_y

    -- Position the frame
    frame:SetPoint(
            p1 or "CENTER",
            UIParent,
            p2 or "CENTER",
            xVal or math.random(-300, 300),
            yVal or math.random(-100, 100)
    )

    frame:SetFrameStrata("HIGH")
    frame:SetMovable(true)

    -- Mouse handlers for dragging
    frame:SetScript("OnMouseUp", function(self)
        self:StopMovingOrSizing()
        local p1_2, _, p2_2, uiX, uiY = self:GetPoint()
        saved.ui_p1 = p1_2
        saved.ui_p2 = p2_2
        saved.ui_x = uiX
        saved.ui_y = uiY
        -- Update workspace bar position if it exists
        if uiData.workspaceBar then
            uiData.workspaceBar:ClearAllPoints()
            uiData.workspaceBar:SetPoint("TOPLEFT", self, "BOTTOMLEFT", 0, 1)
        end
    end)

    frame:SetScript("OnMouseDown", function(self)
        self:StartMoving()
        local p1_2, _, p2_2, uiX, uiY = self:GetPoint()
        saved.ui_p1 = p1_2
        saved.ui_p2 = p2_2
        saved.ui_x = uiX
        saved.ui_y = uiY
    end)

    -- Animation settings
    local openCloseSettings = {
        duration = 0.25, -- 0.25
        y_offset = 30        -- 30
    }

    -- SetOpen: show/hide animation
    frame.SetOpen = function(frm, shouldOpen)
        local delay = 0

        -- If we\226\128\153re currently animating, handle second animation logic
        if frm.animating then
            if not frm.secondAnimation then
                -- Flip the open state
                shouldOpen = not shouldOpen

                -- Extend the current animation by the leftover time plus a small frame-based buffer
                delay = (frm.animating.ends - GetTime()) + ((3) / GetFramerate())

                -- Extend the end time and mark second animation
                frm.animating.ends = frm.animating.ends + delay
                frm.secondAnimation = true
            else
                -- If we already had the second animation, just return
                return
            end
        else
            -- No animation in progress
            frm.secondAnimation = false
        end

        -- Make sure delay is not negative
        if delay < 0 then
            delay = 0
        end

        C_Timer.After(delay, function()
            -- Start a fresh animation block
            local startTime = GetTime()

            if shouldOpen and not frame:IsShown() then
                frame:Show()
                -- Show workspaces when opening
                if uiData.workspaceBar and #uiData.workspaces > 0 then
                    uiData.workspaceBar:Show()
                end
            end

            local animData = {
                open = shouldOpen,
                point = { frame:GetPoint() },
                started = startTime,
                ends = startTime + openCloseSettings.duration,
            }
            frame.animating = animData

            -- Animation ticker
            C_Timer.NewTicker(0, function(tickerObj)
                local now = GetTime()
                -- If the animation is complete
                if now >= animData.ends then
                    tickerObj:Cancel()
                    frame.animating = nil
                    if not shouldOpen then
                        frame:Hide()
                        -- Hide workspaces when closing
                        if uiData.workspaceBar then
                            uiData.workspaceBar:Hide()
                        end
                    end
                    return true
                end

                -- Progress goes from 0 to 1
                local progress = 1 - ((animData.ends - now) / openCloseSettings.duration)

                -- Up or down offset
                local endY = animData.point[5] + (shouldOpen and openCloseSettings.y_offset or -openCloseSettings.y_offset)

                -- Fade in or out
                local startAlpha = (shouldOpen and 0) or 1
                local endAlpha = (shouldOpen and 1) or 0.01
                local alpha = clamp(lerp(startAlpha, endAlpha, cubicBezier(progress, 0.13, 1.1, 1.2, 1.3))) -- same obfuscated \226\128\156ease\226\128\157 chain

                -- Slide
                local yPos = lerp(animData.point[5], endY, cubicBezier(progress, 0.13, 1.1, 1.2, 1.3))

                frame:SetAlpha(alpha)
                frame:ClearAllPoints()
                frame:SetPoint(animData.point[1], UIParent, animData.point[3], animData.point[4], yPos)
            end)
        end)
    end

    local function resetUIPosition()
        saved.ui_p1 = "CENTER"
        saved.ui_p2 = "CENTER"
        saved.ui_x = 0
        saved.ui_y = 0

        frame:StopMovingOrSizing()
        frame:ClearAllPoints()
        frame:SetPoint(saved.ui_p1, UIParent, saved.ui_p2, saved.ui_x, saved.ui_y)

        if uiData.workspaceBar then
            uiData.workspaceBar:ClearAllPoints()
            uiData.workspaceBar:SetPoint("TOPLEFT", frame, "BOTTOMLEFT", 0, 1)
        end

        if AA.SaveConfig then
            AA.SaveConfig()
        end

        AA.print(AA.colors.white .. "UI position reset to center.")
    end

    AA.ResetUIPosition = resetUIPosition
    local resetUIPositionCommands = {
        resetui = true,
        resetuiposition = true,
    }

    -- Slash command: toggle show/hide
    AA.AddSlashCallback(function(msg)
        if msg ~= "ui" then
            return
        end

        if not AA._routine_loaded then
            return
        end

        if not AA._session_valid then
            return
        end

        if frame:IsShown() then
            frame:SetOpen(false)
        else
            frame:SetOpen(true)
            -- Re-render workspaces when showing the frame
            if uiData.workspaces and #uiData.workspaces > 0 then
                uiData:RenderWorkspaceBar()
            end
        end
    end)

    -- Slash command: reset saved UI coordinates
    AA.AddSlashCallback(function(msg)
        msg = msg:lower():match("^%s*(.-)%s*$")
        if not resetUIPositionCommands[msg] then
            return
        end

        resetUIPosition()
    end)

    uiData.UpdateTitle = function(self, newColors)
        local colors = newColors or self.colors

        for i = 1, 30 do
            if frame["title" .. i] then
                frame["title" .. i]:Hide()
            end
        end

        if frame.title then
            frame.title:Hide()
        end

        local r, g, b = nil, nil, nil
        if colors.title then
            r, g, b = unpack(colors.title)
        elseif colors.primary then
            r, g, b = unpack(colors.primary)
        else
            r, g, b = 1, 1, 1
        end

        if AA.TextureExists(AA.logoTexturePath) then
            local topMargin = -18

            if not frame.titleLogo then
                frame.titleLogo = frame:CreateTexture(nil, "OVERLAY")
            end
            frame.titleLogo:SetTexture(AA.logoTexturePath)
            frame.titleLogo:SetSize(20, 20)
            frame.titleLogo:SetPoint("CENTER", frame, "TOP", -30, topMargin)
            frame.titleLogo:SetBlendMode("BLEND")
            frame.titleLogo:Show()

            if not frame.title then
                frame.title = frame:CreateFontString(nil, "OVERLAY")
            end

            local fontSize = self.titleSize or UI_FONT_SIZE_TITLE
            frame.title:SetFont(font, fontSize, UI_FONT_FLAGS_NONE)
            frame.title:SetText("engine")
            frame.title:SetPoint("LEFT", frame.titleLogo, "RIGHT", 5, 0)
            frame.title:SetTextColor(r, g, b)
            frame.title:SetShadowOffset(0, 0)
            frame.title:Show()
        else
            if not frame.title then
                frame.title = frame:CreateFontString(nil, "OVERLAY")
            end

            local fontSize = self.titleSize or UI_FONT_SIZE_TITLE
            frame.title:SetFont(font, fontSize, UI_FONT_FLAGS_NONE)
            frame.title:SetText(AA.ENGINE_LABEL)
            frame.title:SetPoint("CENTER", frame, "TOP", 0, -14)  -- Center on entire frame
            frame.title:SetTextColor(r, g, b)
            frame.title:Show()

            if frame.titleLogo then
                frame.titleLogo:Hide()
            end
        end

        local accentR, accentG, accentB = unpack(colors.accent or self.colors.accent)
        for _, section in pairs(self.sections) do
            if section.scroll and section.scroll.frame then
                if section.scroll.frame.Thumb then
                    section.scroll.frame.Thumb:SetVertexColor(accentR, accentG, accentB, 1)
                end
                if section.scroll.frame.NineSlice then
                    section.scroll.frame.NineSlice:Hide()
                end
            end
        end
    end
    uiData:UpdateTitle()

    -- Create an exit button on the frame
    frame.exit = CreateFrame("Button", nil, frame)
    frame.exit:SetSize(18, 18)
    frame.exit:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -4, -4)
    frame.exit:RegisterForClicks("AnyUp")

    -- Create a font string for the "X" label
    frame.exit.text = frame.exit:CreateFontString(nil, "OVERLAY")
    frame.exit.text:SetFont(font, UI_FONT_SIZE_TITLE, UI_FONT_FLAGS_NONE)
    frame.exit.text:SetText("X")
    frame.exit.text:SetPoint("CENTER", frame.exit, "CENTER", 0, 0)
    frame.exit.text:SetTextColor(1, 1, 1, 1)  -- White by default

    -- Set up the button scripts
    frame.exit:SetScript("OnClick", function()
        frame:SetOpen(false)
    end)
    frame.exit:SetScript("OnEnter", function(self)
        self.text:SetTextColor(0, 0, 0, 1)  -- Change to black on mouseover
    end)
    frame.exit:SetScript("OnLeave", function(self)
        self.text:SetTextColor(1, 1, 1, 1)  -- Revert to white when the mouse leaves
    end)


    -- Adjust overall width if needed based on titles
    local totalTitleWidth = 0
    if frame.title then
        totalTitleWidth = totalTitleWidth + frame.title:GetWidth()
    end
    for i = 1, 30 do
        -- which is 30 iterations
        if frame["title" .. i] then
            totalTitleWidth = totalTitleWidth + frame["title" .. i]:GetWidth()
        end
    end

    -- Check if current workspace is in full frame mode
    local isCurrentWorkspaceFullFrame = uiData.currentWorkspace and uiData.currentWorkspace.isFullFrame

    -- Tabs width or fallback
    local layoutWidth_2, __2, layoutSidebarWidth = uiData:GetWorkspaceLayout(uiData.currentWorkspace)
    local tabsWidth = layoutSidebarWidth or 150
    if tabsWidth < 0 then
        tabsWidth = 0
    end
    local currentFrameWidth = frame:GetWidth()
    local sidebarOffset = tabsWidth - 110

    -- Always expand frame width to accommodate sidebar space (even if we don't show it)
    if sidebarOffset > 0 then
        frame:SetWidth(currentFrameWidth + sidebarOffset)
        currentFrameWidth = currentFrameWidth + sidebarOffset
    end

    local posX = 0
    local posY = 28
    uiData.sidebarTopOffset = posY
    uiData.viewTopOffset = posY + HEADER_CONTENT_GAP
    local sectionPaddingY = 10

    -- Optional sidebar (skip if in full frame mode)
    if uiData.sidebar ~= false and not isCurrentWorkspaceFullFrame then
        frame.tertiaryAccent = CreateFrame("Frame", nil, frame, BackdropTemplate)
        frame.tertiaryAccent:SetParent(frame)
        frame.tertiaryAccent:SetFrameStrata("LOW")
        Mixin(frame.tertiaryAccent, BackdropTemplateMixin)

        local terR, terG, terB, terA = unpack(uiData.colors.tertiary)
        frame.tertiaryAccent:SetBackdrop(uiData.backdrops.white)
        frame.tertiaryAccent:SetBackdropColor(terR, terG, terB, terA)

        frame.tertiaryAccent:ClearAllPoints()
        frame.tertiaryAccent:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, -posY)
        frame.tertiaryAccent:SetPoint("BOTTOMLEFT", frame, "BOTTOMLEFT", 0, 0)
        frame.tertiaryAccent:SetWidth(tabsWidth + 1)
        local _, __3, __4, __5, accentOffsetY = frame.tertiaryAccent:GetPoint()
    else
        -- Hide tertiary accent if it exists from previous render
        if frame.tertiaryAccent then
            frame.tertiaryAccent:Hide()
        end
    end

    -- Create "tabs" section (sidebar groups) - skip if in full frame mode
    local tabsSection
    if not isCurrentWorkspaceFullFrame then
        tabsSection = uiData:CreateSection("tabs", tabsWidth, posX, posY)
        posX = posX + tabsSection:GetWidth()

        -- Add vertical separator between tabs and content
        local separator = frame:CreateTexture(nil, "OVERLAY")
        separator:SetColorTexture(1, 1, 1, 1)  -- White line with full opacity
        separator:SetWidth(1)  -- 1 pixel wide vertical line
        local titleHeight = posY  -- Align with content top
        separator:SetHeight(max(0, frame:GetHeight() - titleHeight))  -- Height from below title to bottom
        separator:SetPoint("TOPLEFT", frame, "TOPLEFT", tabsWidth, -titleHeight)  -- Start below title area
        frame.tabSeparator = separator
    else
        -- Hide separator if it exists from previous render
        if frame.tabSeparator then
            frame.tabSeparator:Hide()
        end
    end

    -- Create "view" section (main content)
    -- In full frame mode, use entire width minus padding. In regular mode, account for tabs.
    local viewWidth = isCurrentWorkspaceFullFrame and (currentFrameWidth - 24) or (currentFrameWidth - tabsWidth)
    if viewWidth < 0 then
        viewWidth = 0
    end
    local viewPosX = isCurrentWorkspaceFullFrame and 12 or posX
    local viewPosY = uiData.viewTopOffset  -- Slight offset for content to avoid header overlap
    local viewSection = uiData:CreateSection("view", viewWidth, viewPosX, viewPosY, sectionPaddingY)
    tinsert(uiData.sections, viewSection)

    -- Close open sub-windows on main frame click
    frame:SetScript("OnClick", function(selfFrame)
        for _, section in ipairs(selfFrame.ui.sections) do
            for __3, element in ipairs(section.elements) do
                if element.SetOpen then
                    element:SetOpen(false)
                end
            end
        end
    end)

    if not uiData.show then
        frame:Hide()
    end
end

GUI.RenderGroup = function(self, group, parent)
    -- Render the group tab itself
    self:RenderTab(group, parent)

    -- If the group is open, render all its child tabs
    if group['open'] then
        for _, childTab in ipairs(group.tabs) do
            -- Create a copy of the parent padding
            local parentCopy = {}
            for key, value in pairs(parent) do
                parentCopy[key] = value
            end

            -- Render the child tab with the parent padding
            self:RenderTab(childTab, parentCopy)
        end
    end
end;
local function cleanupObject(obj)
    obj['name'] = nil;
    obj['group'] = nil;
    obj['elements'] = nil;
    obj['tabs'] = nil;
    obj['group'] = nil;
    obj['Collapse'] = nil;
    obj['Expand'] = nil;
    obj['init'] = nil;
    obj['uid'] = nil;
    obj['tooltip'] = nil;
end
GUI.RenderTab = function(self, tab, paddingOverride)
    local parent = self['frame']['tabs']
    parent['tabs'] = parent['tabs'] or self:CreateTabList()
    local tabFrame = getOrCreateFrame(parent, "tab")
    tabFrame:SetFrameStrata("HIGH")
    local tabName = tab['name']
    tabFrame['UI'] = self
    cleanupObject(tabFrame)
    tabFrame['uid'] = tab['uid']
    tabFrame['group'] = tab['group']
    tabFrame['name'] = tabName
    tabFrame['elements'] = tab['elements']
    tabFrame['inGroup'] = tab['inGroup']
    tabFrame._layoutInfo = tabFrame._layoutInfo or {}

    -- Tab height constant
    local tabHeight = UI_FONT_SIZE_TAB
    tabFrame['height'] = tabHeight

    -- Create a copy of padding to avoid modifying the original
    local paddingCopy = {}
    local sourcePadding = ensurePadding(paddingOverride)
    for k, v in pairs(sourcePadding) do
        paddingCopy[k] = v
    end
    tabFrame['padding'] = paddingCopy
    tabFrame['padding']['left'] = tabFrame['padding']['left'] + (bin(tabFrame.inGroup) * 4)

    -- Set up click handler
    local gui = self
    local function handleTabClick()
        gui:SetTab(tabFrame)
    end

    tabFrame._originalName = tabName
    tabFrame:SetText(tabName)
    if not tabFrame['group'] then
        tabFrame:SetScript("OnClick", handleTabClick)
    else
        tabFrame:SetScript("OnClick", function(self_2, button)
            tab:Toggle()
        end)
    end

    -- Configure font and colors
    tabFrame:GetFontString():SetFont(font, tabHeight, UI_FONT_FLAGS_OUTLINE)
    local primaryR, primaryG, primaryB, primaryA = unpack(self['colors'].primary)
    tabFrame:GetFontString():SetTextColor(primaryR, primaryG, primaryB, primaryA or 1)

    local sidebarWidth = self._activeSidebarWidth or (self.currentWorkspace and self.currentWorkspace.sidebarWidth) or self.sidebarWidth or parent:GetWidth() or 150
    sidebarWidth = max(32, sidebarWidth)
    local paddingRight = self['el_padding_right'] or 0
    local desiredTabWidth = max(sidebarWidth - paddingRight, 32)

    tabFrame:SetWidth(desiredTabWidth)
    tabFrame:SetHeight(tabHeight)
    tabFrame:GetFontString():SetSize(desiredTabWidth - 6, tabHeight)
    tabFrame:GetFontString():SetPoint("LEFT", tabFrame, "LEFT", 3, 0)
    tabFrame:GetFontString():SetPoint("RIGHT", tabFrame, "RIGHT", -3, 0)
    tabFrame:GetFontString():SetJustifyV("MIDDLE")
    tabFrame:GetFontString():SetJustifyH("LEFT")
    if tabFrame:GetFontString().SetWordWrap then
        tabFrame:GetFontString():SetWordWrap(false)
    end

    local availableWidth = desiredTabWidth - 6
    local truncated = truncateTextToWidth(tabFrame:GetFontString(), tabName, availableWidth)
    tabFrame._isTruncated = truncated
    if truncated then
        tabFrame._fullName = tabName
    else
        tabFrame._fullName = nil
    end

    if tabFrame:GetFontString().SetMaxLines then
        tabFrame:GetFontString():SetMaxLines(1)
    end
    if tabFrame:GetFontString().SetNonSpaceWrap then
        tabFrame:GetFontString():SetNonSpaceWrap(false)
    end

    -- Position the tab frame
    if #parent['tabs'] > 0 then
        local lastTab = parent['tabs'][#parent['tabs']]
        local anchor, _, __2, anchorX, anchorY = lastTab:GetPoint()
        local lastTabHeight = lastTab:GetHeight()
        local lastTabPaddingBottom = lastTab['padding']['bottom']
        local yOffset = lastTabHeight + lastTabPaddingBottom

        tabFrame:SetPoint(anchor, tabFrame['padding'].left, anchorY - yOffset)
        tabFrame['originalPos'] = { tabFrame:GetPoint() }
    else
        tabFrame:SetPoint("TOPLEFT", parent, "TOPLEFT",
                0 + tabFrame['padding']['left'] - tabFrame['padding']['right'],
                0 + tabFrame['padding']['top'])
        tabFrame['originalPos'] = { tabFrame:GetPoint() }
    end

    tabFrame:SetScript("OnSizeChanged", function(self_2, width)
        local fontString = self_2:GetFontString()
        if not fontString then
            return
        end

        local fullName = self_2._originalName or ""
        local targetWidth = max((width or self_2:GetWidth() or 0) - 6, 0)
        fontString:SetWidth(targetWidth)

        local wasTruncated = truncateTextToWidth(fontString, fullName, targetWidth)
        self_2._isTruncated = wasTruncated
        if wasTruncated then
            self_2._fullName = fullName
        else
            self_2._fullName = nil
        end
    end)
    local onSizeChanged = tabFrame:GetScript("OnSizeChanged")
    if onSizeChanged then
        onSizeChanged(tabFrame, tabFrame:GetWidth())
    end

    local ownerGui = self
    tabFrame:SetScript("OnEnter", function(self_2)
        if self_2._isTruncated and self_2._fullName then
            AA.guiWidgets.ShowTextTooltip(self_2, self_2._fullName, { ui = ownerGui, anchor = "ANCHOR_RIGHT" })
        end
    end)
    tabFrame:SetScript("OnLeave", function(self_2)
        AA.guiWidgets.HideTooltip()
    end)

    -- SetInteractive helper function
    tabFrame.SetInteractive = function(self_2, interactive)
        self_2:SetEnabled(interactive)
        self_2:EnableMouse(interactive)
    end

    -- OnUpdate script for scroll handling and alpha adjustment
    tabFrame:SetScript("OnUpdate", function()
        -- Initialize on first update
        if not tabFrame['init'] then
            tabFrame['init'] = true
            return
        end

        -- Get original position and calculate scroll offset
        local anchor, parentRef, relPoint, xPos, yPos = unpack(tabFrame.originalPos)
        local scrolledY = yPos + (parentRef['scroll']['pos'] / SPACING_SMALL)

        -- Handle tab coloring based on selection state
        local currentTabUid = gui['currentTab'] and gui['currentTab']['uid']

        if (currentTabUid == tabFrame['uid']) or (tabFrame['group'] and tabFrame['group']:ContainsTab(currentTabUid)) then
            -- Tab is selected - use accent color
            local accentR, accentG, accentB
            local groupOrInGroup = tabFrame['group'] or tabFrame['inGroup']

            if groupOrInGroup and groupOrInGroup['colors'] and groupOrInGroup['colors']['accent'] then
                accentR, accentG, accentB = unpack(groupOrInGroup['colors'].accent)
            elseif gui['colors'] and gui['colors']['accent'] then
                accentR, accentG, accentB = unpack(gui['colors'].accent)
            else
                accentR, accentG, accentB = unpack(DEFAULT_COLOR)
            end

            tabFrame:GetFontString():SetTextColor(accentR, accentG, accentB, 1)
        elseif not tabFrame:IsMouseOver() then
            -- Tab is not selected and not hovered - use primary color
            tabFrame:GetFontString():SetTextColor(primaryR, primaryG, primaryB, primaryA or 1)
        end

        -- Update position with scroll
        tabFrame:SetPoint(anchor, parentRef, relPoint, xPos, scrolledY)

        -- Calculate visibility and alpha based on scroll position
        local absScrolledY = abs(scrolledY)
        local distanceFromBottom = (parentRef['vh'] - absScrolledY) - tabFrame['height']

        -- Constants for fade calculations
        local fadeBuffer = 6
        local fadeRate = 14
        local fadeOffset = 105

        -- Adjust alpha based on scroll position
        if scrolledY > 0 then
            -- Tab is scrolled above viewport
            local fadeAlpha = clamp(0.95 - ((scrolledY - (tabFrame['height'] / 2)) / fadeRate))
            tabFrame:SetAlpha(fadeAlpha)
        elseif distanceFromBottom < (tabFrame['height'] + fadeBuffer) then
            -- Tab is near bottom of viewport
            local maxScroll = ((parentRef['overflow'] * SPACING_SMALL) + SPACING_LARGE) - parentRef['scroll']['pos']
            tabFrame:SetAlpha(clamp((distanceFromBottom / (tabFrame['height'] + fadeBuffer)) + clamp((-maxScroll + fadeOffset) / 100)))
        else
            -- Tab is fully visible
            tabFrame:SetAlpha(1)
        end

        -- Enable/disable interaction based on visibility
        if tabFrame:GetAlpha() <= 0.25 then
            tabFrame:SetInteractive(false)
        else
            tabFrame:SetInteractive(true)
        end
    end)

    -- Set hover color
    local hoverR, hoverG, hoverB
    local groupOrInGroup_2 = tabFrame['group'] or tabFrame['inGroup']
    if groupOrInGroup_2 and groupOrInGroup_2['colors'] and groupOrInGroup_2['colors']['accent'] then
        hoverR, hoverG, hoverB = unpack(groupOrInGroup_2['colors'].accent)
    elseif self['colors'] and self['colors']['accent'] then
        hoverR, hoverG, hoverB = unpack(self['colors'].accent)
    else
        hoverR, hoverG, hoverB = unpack(DEFAULT_COLOR)
    end

    tabFrame:SetScript("OnEnter", function(self_2)
        self_2:GetFontString():SetTextColor(hoverR * 1.2, hoverG * 1.2, hoverB * 1.2, 0.95)
    end)

    -- Add tab to parent's tabs list
    table.insert(parent.tabs, tabFrame)

    -- Update parent height
    local totalHeight = tabHeight + tabFrame['padding']['top'] + tabFrame['padding']['bottom']
    parent['uh'] = parent['uh'] + totalHeight
    if parent['uh'] >= parent['vh'] then
        parent['sh'] = parent['uh']
    end

    return tabFrame
end;
GUI.ShowTooltip = function(self, tooltipText)
    -- Validate input
    if not tooltipText then
        return
    end

    -- Don't show tooltip if frame is animating closed
    if self['frame']['animating'] and not self['frame']['animating']['open'] then
        return
    end

    local hexColor = createHexColor(self['colors'].primary)
    AA.guiWidgets.ShowTextTooltip(self.frame, hexColor .. tooltipText, {
        ui = self,
        anchor = "ANCHOR_TOPLEFT",
        y = 2,
        minWidth = self['frame']:GetWidth() + 30,
    })
end;
GUI.HideTooltip = function(self)
    AA.guiWidgets.HideTooltip()
end;
local function updateElementPosition(element)
    -- Get original position and calculate scroll offset
    local anchor, parentRef, relPoint, xPos, yPos = unpack(element.originalPos)
    local scrolledY = yPos + (element['parent']['scroll']['pos'] / SPACING_SMALL)

    -- Update element position with scroll
    element:SetPoint(anchor, parentRef, relPoint, xPos, scrolledY)

    -- Calculate visibility metrics
    local absScrolledY = abs(scrolledY)
    local distanceFromBottom = (element['parent']['vh'] - absScrolledY) - element['height']

    -- Constants for fade calculations
    local fadeThreshold = 12
    local fadeTopBuffer = 6
    local fadeBottomOffset = 105

    -- Update alpha based on scroll position
    if not element['pauseAlpha'] or ((GetTime() - element['pauseAlpha']) > (2 / GetFramerate())) then
        if scrolledY > 0 then
            -- Element is scrolled above viewport - fade out
            element:SetAlpha(clamp(1 - (scrolledY / max(fadeTopBuffer, (fadeTopBuffer + 24) - (element['height'] / 2)))))
        elseif distanceFromBottom < fadeThreshold then
            -- Element is near bottom of viewport - fade out
            local maxScroll = ((element['parent']['overflow'] * SPACING_SMALL) + SPACING_LARGE) - element['parent']['scroll']['pos']
            element:SetAlpha(clamp((distanceFromBottom / fadeThreshold) + max(0, (-maxScroll + fadeBottomOffset) / 100)))
        else
            -- Element is fully visible
            element:SetAlpha(1)
        end
    end

    -- Enable/disable interaction based on visibility
    if element:GetAlpha() <= 0.25 then
        element:SetInteractive(false)
    else
        element:SetInteractive(true)
    end
end
local function floorToMultiple(value, multiple)
    return floor(value / multiple) * multiple;
end
local eventHandlers = {
    OnEnter = function(self)
        if self['tooltip'] then
            self['ui']:ShowTooltip(self.tooltip);
        end
    end,
    OnLeave = function(self)
        if self['tooltip'] then
            self['ui']:HideTooltip(self.tooltip);
        end
    end,
    checkbox = {
        OnClick = function(self)
            local checked = self:GetChecked() and true or false
            self['saved'][self['var']] = checked

            local onChange = self.onChange or self.OnChange
            if onChange then
                onChange(checked, self)
            end
        end,
        OnUpdate = function(self)
            -- Sync checkbox state with saved value
            local savedValue = self['saved'][self['var']]
            if (savedValue ~= nil) and (savedValue ~= self:GetChecked()) then
                self:SetChecked(savedValue)
            end

            updateElementPosition(self)
        end
    },
    slider = {
        OnUpdate = function(self)
            -- Sync slider value with saved value
            local savedValue = self['saved'][self['var']]
            if (savedValue ~= nil) and (savedValue ~= floorToMultiple(self:GetValue(), self.step)) then
                self:SetValue(savedValue)
            end

            updateElementPosition(self)
        end,
        OnValueChanged = function(self, value)
            -- Update saved value and display text
            local roundedValue = floorToMultiple(self:GetValue(), self.step)
            self['saved'][self['var']] = roundedValue

            -- Update display text with value
            self['TEXT']:SetText(self['text'] .. ": " .. self['valueColor'] .. roundedValue ..
                    ((self['valueType'] and self['valueType']) or (self['percentage'] and "%") or ""))

            local onChange = self.onChange or self.OnChange
            if onChange then
                onChange(roundedValue, self)
            end
        end
    },
    doubleSlider = {
        OnUpdate = function(self)
            local minVal = self.saved[self.varMin]
            local maxVal = self.saved[self.varMax]
            if type(minVal) ~= "number" then
                minVal = self.min
            end
            if type(maxVal) ~= "number" then
                maxVal = self.max
            end

            -- Ensure min is always less than max
            if minVal > maxVal then
                self.saved[self.varMin] = maxVal
                self.saved[self.varMax] = minVal
                minVal, maxVal = maxVal, minVal
            end

            -- When dragging, update the value based on cursor position
            if self.dragging and IsMouseButtonDown("LeftButton") then
                local cx = GetCursorPosition()
                local scale = self:GetEffectiveScale() or 1
                cx = cx / scale
                local left = self:GetLeft() or 0
                local width = max(1, self:GetWidth() or 1)
                local px = min(max(0, cx - left), width)
                local pct = px / width
                local newVal = self.min + pct * (self.max - self.min)

                -- Round to step
                newVal = floorToMultiple(newVal, self.step)

                -- Apply constraints
                if self.dragging == "min" then
                    newVal = min(newVal, maxVal)
                    newVal = max(newVal, self.min)
                    if self.saved[self.varMin] ~= newVal then
                        self.saved[self.varMin] = newVal
                        minVal = newVal
                        -- Update text
                        local vt = (self.valueType and self.valueType) or (self.percentage and "%") or ""
                        self.TEXT:SetText(self.text .. ": " .. self.valueColor .. tostring(minVal) .. " - " .. tostring(maxVal) .. vt)
                    end
                else
                    -- dragging max
                    newVal = max(newVal, minVal)
                    newVal = min(newVal, self.max)
                    if self.saved[self.varMax] ~= newVal then
                        self.saved[self.varMax] = newVal
                        maxVal = newVal
                        -- Update text
                        local vt = (self.valueType and self.valueType) or (self.percentage and "%") or ""
                        self.TEXT:SetText(self.text .. ": " .. self.valueColor .. tostring(minVal) .. " - " .. tostring(maxVal) .. vt)
                    end
                end
            elseif not IsMouseButtonDown("LeftButton") and self.dragging then
                -- Mouse was released
                self.dragging = nil
            end

            -- Calculate positions
            local range = (self.max - self.min)
            if range <= 0 then
                range = 1
            end
            local width_2 = self:GetWidth()
            local minPos = ((minVal - self.min) / range) * width_2
            local maxPos = ((maxVal - self.min) / range) * width_2

            -- Update thumb positions
            if self.thumbMin then
                self.thumbMin:ClearAllPoints()
                self.thumbMin:SetPoint("CENTER", self, "LEFT", minPos, 0)
            end

            if self.thumbMax then
                self.thumbMax:ClearAllPoints()
                self.thumbMax:SetPoint("CENTER", self, "LEFT", maxPos, 0)
            end

            -- Update range fill
            if self.rangeFill then
                local left = min(minPos, maxPos)
                local right = max(minPos, maxPos)
                self.rangeFill:ClearAllPoints()
                self.rangeFill:SetPoint("LEFT", self, "LEFT", left, 0)
                self.rangeFill:SetSize(max(1, right - left), 6)
            end

            updateElementPosition(self)
        end,
        OnValueChanged = function(self, value)
            -- We don't use this anymore, all logic is in OnUpdate
        end
    },
    dropdown = {
        OnClick = function(self, button)
            if (button == "LeftButton") then
                self:SetOpen();
            elseif (button == "RightButton") then
                if not self['multi'] then
                    if not self['default'] then
                        self:SetSelected(nil);
                    else
                        self:SetSelected(self.default);
                    end
                else
                    self:SetSelected(nil);
                end
            end
        end,
        OnUpdate = function(self)
            -- Sync dropdown with saved value
            local savedValue = self['saved'][self['var']]
            local scrollBar = self['scroll']['frame']['ScrollBar']

            if not self['multi'] then
                -- Single-select dropdown
                if (savedValue ~= nil) and (savedValue ~= self['value']) then
                    local option = self:FindOptionByValue(savedValue)
                    if option then
                        self:SetSelected(option)
                    end
                elseif (self['value'] ~= nil) and (savedValue == nil) then
                    self:SetSelected(nil)
                end
            elseif self['placeholder'] then
                -- Multi-select with placeholder
                if #self['labels'] == 0 then
                    self['label']:Show()
                else
                    self['label']:Hide()
                end
            end

            -- Handle scrollbar visibility
            if scrollBar['ScrollUpButton']:IsShown() or scrollBar['ScrollDownButton']:IsShown() then
                scrollBar['ScrollUpButton']:Hide()
                scrollBar['ScrollDownButton']:Hide()
            end

            -- Update label colors
            if not self['multi'] then
                if self['labelType'] ~= self['colorType'] then
                    self['colorType'] = self['labelType']
                    local primaryR, primaryG, primaryB, primaryA = unpack(self['ui']['colors'].primary)

                    if self['labelType'] == "value" then
                        self['label']:SetTextColor(primaryR, primaryG, primaryB, primaryA or 1)
                    elseif self['labelType'] == "placeholder" then
                        self['label']:SetTextColor(primaryR * 0.8, primaryG * 0.8, primaryB * 0.8, 1)
                    end
                end
            end

            -- Hide scrollbar if content fits
            if self['scroll']['child']:GetHeight() <= self['scroll']['frame']:GetHeight() then
                scrollBar:Hide()
            end

            updateElementPosition(self)
        end
    },
    input = {
        OnUpdate = function(self)
            if self.editBox and not self.editBox:HasFocus() then
                local savedValue = self.saved[self.var]
                if type(savedValue) ~= "string" then
                    savedValue = savedValue ~= nil and tostring(savedValue) or ""
                end
                savedValue = trimString(savedValue or "")

                local current = self.editBox._lastRendered or self.editBox:GetText() or ""
                if savedValue ~= current then
                    self.editBox._suppress = true
                    self.editBox:SetText(savedValue)
                    self.editBox:SetCursorPosition(savedValue:len())
                    self.editBox._suppress = false
                    self.editBox._lastRendered = savedValue
                end
            end

            updateElementPosition(self)
        end
    },
    text = {
        OnUpdate = function(self)
            updateElementPosition(self)
        end
    }
};

local dropdownMethods = {
    CleanUp = function(dropdown)
        if dropdown['label'] then
            dropdown['label']:Hide();
        end
        for i, label in ipairs(dropdown.labels) do
            label['text']:Hide();
            label:Hide();
            tinsert(framePool.dropdownLabel, label);
        end
    end,
    ClearMenuButtons = function(dropdown)
        if not dropdown['buttons'] then
            return ;
        end
        for i, button in ipairs(dropdown.buttons) do
            if button['txt'] then
                button['txt']:Hide();
            end
            button:Hide();
            tinsert(framePool.dropdownButton, button);
        end
    end,
    RerenderDropdownMenu = function(dropdown)
        dropdown:ClearMenuButtons();
        dropdown['buttons'] = {};
        local self = dropdown;
        local menuPadding = dropdown['menu_padding'];
        local buttonHeight = dropdown['button_height'];
        local currentY = menuPadding;
        local ui = dropdown['ui'];
        local accentR, accentG, accentB = unpack(ui['currentTabAccentColors'] or ui['colors']['accent']);
        local primaryR, primaryG, primaryB, primaryA = unpack(ui['colors'].primary);
        local tertiaryR, tertiaryG, tertiaryB, tertiaryA = unpack(ui['colors'].tertiary);
        local bgR, bgG, bgB, bgA = unpack(ui['colors'].background);
        local shadowR, shadowG, shadowB, shadowA, shadowX, shadowY = unpack(ui['shadows'].primary);

        for i, option in ipairs(dropdown.options) do
            if ((type(dropdown.selected) ~= "table") or not dropdown['selected'][option['value']]) then
                local button = getOrCreateFrame(dropdown['scroll'].child, "dropdownButton");
                button['ui'] = dropdown['ui'];

                if option['tooltip'] then
                    button['tooltip'] = option['tooltip'];
                    button:SetScript("OnEnter", eventHandlers.OnEnter);
                    button:SetScript("OnLeave", eventHandlers.OnLeave);
                else
                    button:SetScript("OnEnter", function()
                    end);
                    button:SetScript("OnLeave", function()
                    end);
                end

                button:SetPoint("TOP", dropdown['scroll'].child, "TOP", 0, -currentY);
                button:SetHighlightTexture("Interface\\Buttons\\WHITE8X8", "ADD");
                button:GetHighlightTexture():SetVertexColor(accentR / 1.4, accentG / 1.4, accentB / 1.4, 0.2);
                button:GetHighlightTexture():ClearAllPoints();
                button:GetHighlightTexture():SetPoint("LEFT", -6, 0);
                button:GetHighlightTexture():SetPoint("RIGHT", 2, 0);
                button:GetHighlightTexture():SetPoint("TOP", 0, 0);
                button:GetHighlightTexture():SetPoint("BOTTOM", 0, 0);
                button:SetWidth(dropdown['scroll']['child']:GetWidth() - ui['el_padding_right']);
                button:SetHeight(buttonHeight);

                button:SetScript("OnClick", function(btn, mouseButton)
                    self:SetSelected(btn.option);
                end);
                button['option'] = option;

                button['txt'] = button:CreateFontString("", "OVERLAY", nil);
                button['txt']:ClearAllPoints();
                button['txt']._fullText = option.label;
                button['txt']:SetFont(font, DEFAULT_FONT_SIZE, DEFAULT_FONT_FLAGS);
                button['txt']:SetText(button['txt']._fullText);
                button['txt']:SetJustifyH("LEFT");
                button['txt']:SetPoint("LEFT", 4, 0);
                button['txt']:SetPoint("RIGHT", -20, 0);
                button['txt']:SetHeight(button:GetHeight());
                if button['txt'].SetWordWrap then
                    button['txt']:SetWordWrap(false)
                end
                if button['txt'].SetMaxLines then
                    button['txt']:SetMaxLines(1)
                end
                if button['txt'].SetNonSpaceWrap then
                    button['txt']:SetNonSpaceWrap(false)
                end
                local avail = max((button:GetWidth() or 0) - 24, 0)
                button['txt']:SetWidth(avail)
                truncateTextToWidth(button['txt'], button['txt']._fullText, avail)

                local textR, textG, textB, textA = primaryR, primaryG, primaryB, primaryA;
                button['txt']:SetTextColor(accentR, accentG, accentB, clamp(textA or 1));
                button['txt']:SetShadowColor(shadowR, shadowG, shadowB, shadowA / 4);
                button['txt']:SetShadowOffset(shadowX, shadowY);

                tinsert(dropdown.buttons, button);
                currentY = currentY + buttonHeight;
            end
        end

        dropdown['scroll']['child']:SetHeight(currentY + menuPadding);
        dropdown['scroll']['frame']:SetHeight(min((buttonHeight * 5) + (menuPadding * 2), currentY + menuPadding));

        local scrollBar = dropdown['scroll']['frame']['ScrollBar'];
        scrollBar['ThumbTexture']:SetTexture("Interface\\Buttons\\WHITE8X8");
        scrollBar['ThumbTexture']:SetVertexColor(accentR, accentG, accentB, 1);
        scrollBar['ThumbTexture']:SetWidth(3);
        scrollBar['ThumbTexture']:SetHeight(32);
        scrollBar:ClearAllPoints();
        scrollBar:SetHeight(dropdown['scroll']['frame']:GetHeight() - 8);
        scrollBar:SetWidth(2);
        scrollBar:SetPoint("RIGHT", -1, 0);
    end,
    SetOpen = function(dropdown, ...)
        local args = { ... };
        local openState = args[#args];

        if (openState ~= nil) then
            dropdown['open'] = openState;
        else
            dropdown['open'] = not dropdown['open'];
        end

        if dropdown['open'] then
            -- Close other dropdowns in the same parent
            for i, element in ipairs(dropdown['parent'].elements) do
                if (element['SetOpen'] and (element['uid'] ~= dropdown['uid'])) then
                    element:SetOpen(false);
                end
            end
            dropdown['menu']:Show();
            dropdown['arrow']:SetRotation(rad(0));
            dropdown['arrow']:SetPoint("RIGHT", dropdown, "RIGHT", dropdown.initArrowX, dropdown.initArrowY);
        else
            dropdown['menu']:Hide();
            dropdown['arrow']:SetRotation(rad(90));
            dropdown['arrow']:SetPoint("RIGHT", dropdown, "RIGHT", dropdown.initArrowX, dropdown.initArrowY);
        end
    end,
    RemoveLabel = function(dropdown, option, skipRearrange)
        if not option then
            return ;
        end
        for i, label in ipairs(dropdown.labels) do
            if (label['option'] and (label['option']['value'] == option['value'])) then
                label:Hide();
                tinsert(framePool.dropdownLabel, dropdown);
                tremove(dropdown.labels, i);
                if not skipRearrange then
                    dropdown:RearrangeLabels();
                end
            end
        end
    end,
    RearrangeLabels = function(dropdown)
        local previousLinesAdded = dropdown['lines_added'];
        dropdown['lines_added'] = 0;
        dropdown:SetHeight(dropdown.original_height);
        dropdown['height'] = dropdown['original_height'];

        local dropdownWidth = dropdown:GetWidth();
        local currentX = dropdown['label_padding'];
        local currentY = -dropdown['label_padding'] * 2;
        local lastY = -dropdown['label_padding'] * 2;

        for i, label in ipairs(dropdown.labels) do
            local needNewLine = nil;
            if (((dropdownWidth - currentX) - label:GetWidth()) - dropdown['label_padding']) <= dropdown['label_container_padding_right'] then
                currentX = dropdown['label_padding'];
                currentY = currentY - dropdown['label_line_height'];
                needNewLine = true;
            end

            label:SetPoint("TOPLEFT", currentX + dropdown['label_padding'], currentY);
            currentX = currentX + label:GetWidth() + dropdown['label_padding'];
            lastY = currentY;

            if needNewLine then
                local currentHeight = dropdown:GetHeight();
                dropdown:SetHeight(currentHeight + dropdown['label_line_height']);
                dropdown['height'] = dropdown['height'] + dropdown['label_line_height'];
                dropdown['lines_added'] = dropdown['lines_added'] + 1;
                if dropdown['scroll'] then
                    dropdown['scroll']['frame']:SetPoint("TOP", 0, -dropdown:GetHeight());
                end
            end
        end

        if (dropdown['lines_added'] ~= previousLinesAdded) then
            dropdown:SetHeight(dropdown['original_height'] + (dropdown['lines_added'] * dropdown['label_line_height']));
            if dropdown['scroll'] then
                dropdown['scroll']['frame']:SetPoint("TOP", 0, -dropdown:GetHeight());
            end
            dropdown['parent']:RepositionElements();
        end
    end,
    AppendLabel = function(dropdown, option)
        if not option then
            return ;
        end

        local accentR, accentG, accentB, accentA = unpack(dropdown['ui']['currentTabAccentColors'] or dropdown['ui']['colors']['accent']);
        local shadowR, shadowG, shadowB, shadowA, shadowX, shadowY = unpack(dropdown['ui']['shadows'].primary);

        local labelButton = CreateFrame("Button");
        labelButton:ClearAllPoints();
        labelButton:SetParent(dropdown);
        Mixin(labelButton, BackdropTemplateMixin);
        labelButton:SetBackdrop(dropdown['ui']['backdrops'].dropdownLabel);
        labelButton:SetBackdropBorderColor(0, 0, 0, 1);  -- Black 1px border
        labelButton:SetBackdropColor(accentR * 0.4, accentG * 0.4, accentB * 0.4, 0.8);  -- Darker matching background

        labelButton['option'] = option;
        labelButton['parent'] = dropdown;
        labelButton:RegisterForClicks("AnyUp");
        labelButton:SetScript("OnClick", function(btn, mouseButton)
            btn['parent']:Deselect(btn.option);
        end);
        labelButton:SetScript("OnEnter", function()
            eventHandlers.OnEnter(dropdown);
        end);
        labelButton:SetScript("OnLeave", function()
            eventHandlers.OnLeave(dropdown);
        end);

        -- Calculate position based on existing labels
        local currentX = dropdown['label_padding'];
        local currentY = -dropdown['label_padding'] * 2;
        local lastLabelY = nil;

        for i = #dropdown['labels'], 1, -1 do
            local existingLabel = dropdown['labels'][i];
            local _, yPos = select(4, existingLabel:GetPoint());
            local labelWidth = existingLabel:GetWidth();
            currentY = yPos;
            if (not lastLabelY or (abs(lastLabelY - yPos) < 2)) then
                currentX = currentX + labelWidth + dropdown['label_padding'];
                lastLabelY = yPos;
            else
                currentY = lastLabelY;
                break ;
            end
        end

        local labelText = labelButton:CreateFontString();
        labelButton['text'] = labelText;
        labelButton._fullText = option.label;
        labelText:SetFont(font, floor(dropdown['label_height'] * 0.75), UI_FONT_FLAGS_OUTLINE);
        labelText:SetText(labelButton._fullText);
        labelText:SetShadowColor(shadowR, shadowG, shadowB, shadowA / 1.5);
        labelText:SetShadowOffset(shadowX, shadowY);
        labelText:SetHeight(dropdown.label_height);
        if labelText.SetWordWrap then
            labelText:SetWordWrap(false)
        end
        if labelText.SetMaxLines then
            labelText:SetMaxLines(1)
        end
        if labelText.SetNonSpaceWrap then
            labelText:SetNonSpaceWrap(false)
        end
        labelButton:SetWidth(1000);
        labelButton:SetHeight(dropdown.label_height);

        local dropdownWidth = dropdown:GetWidth();
        local labelWidth_2 = min((dropdownWidth / 2) - 10, labelText:GetWidth() + (dropdown['label_padding'] * 2));
        local needNewLine = nil;

        if (((dropdownWidth - currentX) - labelWidth_2) - dropdown['label_padding']) <= dropdown['label_container_padding_right'] then
            currentX = dropdown['label_padding'];
            currentY = currentY - dropdown['label_line_height'];
            needNewLine = true;
        end

        labelButton:SetWidth(labelWidth_2);
        labelText:SetPoint("LEFT", 4, 0);
        labelText:SetPoint("RIGHT", -4, 0);
        local available = max(labelWidth_2 - 8, 0)
        labelText:SetWidth(available)
        truncateTextToWidth(labelText, labelButton._fullText or option.label, available)
        labelButton:SetPoint("TOPLEFT", currentX + dropdown['label_padding'], currentY);
        tinsert(dropdown.labels, labelButton);

        if needNewLine then
            local currentHeight = dropdown:GetHeight();
            dropdown:SetHeight(currentHeight + dropdown['label_line_height']);
            dropdown['height'] = dropdown['height'] + dropdown['label_line_height'];
            dropdown['lines_added'] = dropdown['lines_added'] + 1;
            if dropdown['scroll'] then
                dropdown['scroll']['frame']:SetPoint("TOP", 0, -dropdown:GetHeight());
            end
            dropdown['parent']:RepositionElements();
        end
    end,
    SetSelected = function(dropdown, option)
        if ((type(option) == "string") or (type(option) == "number") or ((type(option) == "table") and not option['value'])) then
            option = dropdown:FindOptionByValue(option);
        end

        if dropdown['multi'] then
            dropdown['selected'] = dropdown['selected'] or {};
            local alreadySelected = nil;

            if option then
                if dropdown['selected'][option['value']] then
                    alreadySelected = true;
                end
                if option['tvalue'] then
                    dropdown['selected'][option['value']] = option['tvalue'];
                else
                    dropdown['selected'][option['value']] = true;
                end
            end

            dropdown['saved'][dropdown['var']] = dropdown['selected'];

            if not alreadySelected then
                dropdown:AppendLabel(option);
                dropdown:RerenderDropdownMenu();
            end

            local unselectedCount = 0;
            for i, opt in ipairs(dropdown.options) do
                if not dropdown['selected'][opt['value']] then
                    unselectedCount = unselectedCount + 1;
                end
            end

            if (unselectedCount == 0) then
                dropdown:SetOpen(false);
            end
        else
            dropdown['selected'] = option;
            if dropdown['label'] then
                dropdown['label']:SetText((option and option['label']) or dropdown['placeholder'] or "");
                dropdown['labelType'] = (option and "value") or "placeholder";
                dropdown['value'] = (option and option['value']) or nil;
                dropdown['saved'][dropdown['var']] = (option and option['value']) or nil;
            end
            dropdown:SetOpen(false);
        end
    end,
    Deselect = function(dropdown, option)
        if ((type(option) == "string") or (type(option) == "number") or ((type(option) == "table") and not option['value'])) then
            option = dropdown:FindOptionByValue(option);
        end

        if dropdown['multi'] then
            if option then
                local newSelected = {};
                for key, value in pairs(dropdown.selected) do
                    newSelected[key] = value;
                end
                newSelected[option['value']] = nil;
                dropdown['saved'][dropdown['var']] = newSelected;
                dropdown['selected'][option['value']] = nil;
                dropdown:RemoveLabel(option);
                dropdown:RerenderDropdownMenu();
            end
        end
    end,
    FindOptionByValue = function(dropdown, value)
        for i, option in ipairs(dropdown.options) do
            if (option['value'] == value) then
                return option;
            end
        end
    end
};

local function getActionButtonVariantPalette(variant)
    if variant == "success" then
        return {
            bg = { 0.15, 0.35, 0.15, 1 },
            hover = { 0.2, 0.45, 0.2, 1 },
            text = { 0.7, 1, 0.7, 1 }
        }
    elseif variant == "danger" then
        return {
            bg = { 0.35, 0.15, 0.15, 1 },
            hover = { 0.45, 0.2, 0.2, 1 },
            text = { 1, 0.7, 0.7, 1 }
        }
    elseif variant == "info" then
        return {
            bg = { 0.15, 0.15, 0.35, 1 },
            hover = { 0.2, 0.2, 0.45, 1 },
            text = { 0.7, 0.7, 1, 1 }
        }
    elseif variant == "warning" then
        return {
            bg = { 0.35, 0.25, 0.15, 1 },
            hover = { 0.45, 0.35, 0.2, 1 },
            text = { 1, 0.85, 0.7, 1 }
        }
    end
end

local function resolveActionButtonPalette(uiData, elementData)
    local variantPalette = getActionButtonVariantPalette(elementData['variant'])
    local buttonPalette = elementData.button or variantPalette

    local bgR, bgG, bgB, bgA = unpack((buttonPalette and buttonPalette.bg) or uiData['colors'].button or { 0.15, 0.15, 0.35, 1 })
    local hoverR, hoverG, hoverB, hoverA = unpack((buttonPalette and buttonPalette.hover) or uiData['colors'].buttonHover or uiData['colors'].button or { 0.2, 0.2, 0.45, 1 })
    local textR, textG, textB, textA = unpack((buttonPalette and buttonPalette.text) or uiData['colors'].buttonText or { 1, 1, 1, 1 })

    return
            { bgR or 0.15, bgG or 0.15, bgB or 0.35, bgA or 1 },
            { hoverR or 0.2, hoverG or 0.2, hoverB or 0.45, hoverA or 1 },
            { textR or 0.7, textG or 0.7, textB or 1, textA or 1 }
end

local function styleActionButton(button, uiData, elementData, text, width, height, shadowR, shadowG, shadowB, shadowA, shadowX, shadowY)
    local normalBg, hoverBg, normalText = resolveActionButtonPalette(uiData, elementData)

    if BackdropTemplateMixin then
        Mixin(button, BackdropTemplateMixin)
    end

    button:SetBackdrop({
        bgFile = "Interface\\Buttons\\WHITE8X8",
        edgeFile = "Interface\\Buttons\\WHITE8X8",
        tile = false,
        tileEdge = true,
        edgeSize = 1,
        insets = { left = 1, right = 1, top = 1, bottom = 1 }
    })

    button:SetSize(width, height)
    button:SetBackdropColor(normalBg[1], normalBg[2], normalBg[3], normalBg[4])
    button:SetBackdropBorderColor(0, 0, 0, 0.5)

    if not button.fontString then
        button.fontString = button:CreateFontString(nil, "OVERLAY")
    end

    button._fullText = text or "Button"
    button.fontString:SetFont(font, UI_FONT_SIZE_BASE, UI_FONT_FLAGS_OUTLINE)
    button.fontString:SetText(button._fullText)
    button.fontString:SetTextColor(normalText[1], normalText[2], normalText[3], normalText[4] or 1)
    button.fontString:ClearAllPoints()
    button.fontString:SetPoint("LEFT", button, "LEFT", 10, 0)
    button.fontString:SetPoint("RIGHT", button, "RIGHT", -10, 0)
    button.fontString:SetShadowColor(shadowR, shadowG, shadowB, shadowA / 2)
    button.fontString:SetShadowOffset(shadowX, shadowY)
    if button.fontString.SetWordWrap then
        button.fontString:SetWordWrap(false)
    end
    if button.fontString.SetMaxLines then
        button.fontString:SetMaxLines(1)
    end
    if button.fontString.SetNonSpaceWrap then
        button.fontString:SetNonSpaceWrap(false)
    end

    local maxTextWidth = max((button:GetWidth() or 0) - 20, 0)
    button.fontString:SetWidth(maxTextWidth)
    truncateTextToWidth(button.fontString, button._fullText, maxTextWidth)
    button:SetScript("OnSizeChanged", function(self, newWidth)
        local label = self.fontString
        if not label then
            return
        end

        local availableWidth = max((newWidth or self:GetWidth() or 0) - 20, 0)
        label:SetWidth(availableWidth)
        truncateTextToWidth(label, self._fullText or label:GetText(), availableWidth)
    end)

    button.normalBg = normalBg
    button.hoverBg = hoverBg
    button.normalText = normalText

    button:SetScript("OnEnter", function(self)
        self:SetBackdropColor(self.hoverBg[1], self.hoverBg[2], self.hoverBg[3], self.hoverBg[4] or 1)
        self.fontString:SetTextColor(1, 1, 1, 1)
        if self['tooltip'] then
            eventHandlers.OnEnter(self)
        end
    end)

    button:SetScript("OnLeave", function(self)
        self:SetBackdropColor(self.normalBg[1], self.normalBg[2], self.normalBg[3], self.normalBg[4] or 1)
        self.fontString:SetTextColor(self.normalText[1], self.normalText[2], self.normalText[3], self.normalText[4] or 1)
        if self['tooltip'] then
            eventHandlers.OnLeave(self)
        end
    end)
end

Element.RenderElement = function(self, elementData)
    -- Initialize UI references and element properties
    local uiData = self['ui'];
    local frame = uiData['frame'];
    local section = frame['view'];
    local elementText = elementData['text'] or elementData['name'];

    local varName = elementData['var'];
    local savedData = elementData['saved'];
    local paddingConfig = elementData['padding'];
    local tooltipText = elementData['tooltip'];
    local defaultValue = elementData['default'];

    -- Extract UI colors
    local accentR, accentG, accentB = unpack(uiData['currentTabAccentColors'] or uiData['colors']['accent']);
    local primaryR, primaryG, primaryB, primaryA = unpack(uiData['colors'].primary);
    local tertiaryR, tertiaryG, tertiaryB, tertiaryA = unpack(uiData['colors'].tertiary);
    local bgR, bgG, bgB, bgA = unpack(uiData['colors'].background);

    -- Extract shadow properties  
    local shadowR, shadowG, shadowB, shadowA, shadowX, shadowY = unpack(uiData['shadows'].primary);

    -- Get or create frame for this element type
    local element = getOrCreateFrame(section, elementData.type);
    element['tooltip'] = nil;

    -- Setup element properties
    element['name'] = nil;
    for key, value in pairs(elementData) do
        element[key] = value;
    end
    element['parent'] = section;
    element['saved'] = savedData;
    element['var'] = varName;
    element['ui'] = uiData;
    element['padding'] = ensurePadding(paddingConfig);

    if elementData['_row'] then
        element['rowMeta'] = elementData['_row'];
        element['rowIndex'] = elementData['_rowIndex'];
        element['rowCount'] = element['rowMeta'] and element['rowMeta']['count'];
        element['rowMetaOptions'] = element['rowMeta'] and element['rowMeta']['options'];
        element['rowOptions'] = elementData['_rowOptions'];
        elementData['_rowOptions'] = nil;
    else
        element['rowMeta'] = nil;
        element['rowIndex'] = nil;
        element['rowCount'] = nil;
        element['rowMetaOptions'] = nil;
        element['rowOptions'] = nil;
    end

    -- Add SetInteractive method
    element.SetInteractive = function(self_2, enabled)
        if self_2['SetEnabled'] then
            self_2:SetEnabled(enabled);
        end
        self_2:EnableMouse(enabled);
    end;

    -- Render based on element type
    if (elementData['type'] == "button") then
        local button = element;
        local width = elementData['width'] or (section:GetWidth() - uiData['el_padding_right']);
        local height = elementData['height'] or 30;
        button:SetFrameStrata("HIGH");
        button:RegisterForClicks("AnyUp");
        button['height'] = height;
        button['padding']['top'] = elementData['paddingTop'] or 5;
        button['padding']['bottom'] = elementData['paddingBottom'] or 5;
        button['padding']['left'] = elementData['paddingLeft'] or 0;
        button['padding']['right'] = elementData['paddingRight'] or 0;

        styleActionButton(button, uiData, elementData, elementText or "Button", width, height, shadowR, shadowG, shadowB, shadowA, shadowX, shadowY);

        button:SetScript("OnClick", function(self_2)
            elementData.onClick(self_2, elementData);
        end);
        button:SetScript("OnUpdate", function(self_2)
            updateElementPosition(self_2);
        end);

        button['rowWidth'] = button:GetWidth();
        section:AddElement(button);
    elseif (elementData['type'] == "checkbox") then
        local checkbox = element;
        local checkboxSize = 12;  -- crisper, matches 1px outline grid

        -- Setup checkbox dimensions and padding
        checkbox['height'] = checkboxSize;
        checkbox['textGap'] = 5;
        checkbox['padding']['top'] = 5;
        checkbox['padding']['bottom'] = 5;

        -- Create checkbox visual elements (match button style: black/white + 1px black outline)
        checkbox:SetSize(checkboxSize, checkboxSize);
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
        local btnBgR, btnBgG, btnBgB, _ = unpack(uiData['colors'].control)
        local btnHoverR, btnHoverG, btnHoverB, __2 = unpack(uiData['colors'].controlHover or uiData['colors'].control)
        checkbox:SetBackdropColor(btnBgR or 0.08, btnBgG or 0.08, btnBgB or 0.08, 1)
        checkbox:SetBackdropBorderColor(0, 0, 0, 0.5)
        -- Keep a subtle highlight overlay for feedback
        checkbox:SetHighlightTexture("Interface\\Buttons\\WHITE8X8", "ADD")
        checkbox:GetHighlightTexture():SetVertexColor(0.2, 0.2, 0.2, 0.25)

        -- Create checked texture (white fill)
        checkbox['checkedTexture'] = checkbox:CreateTexture(nil, "ARTWORK");
        checkbox['checkedTexture']:SetTexture("Interface\\Buttons\\WHITE8X8");
        checkbox['checkedTexture']:SetColorTexture(1, 1, 1, 1);
        checkbox['checkedTexture']:ClearAllPoints();
        -- Fill to the inner edge of the 1px border
        checkbox['checkedTexture']:SetPoint("TOPLEFT", checkbox, "TOPLEFT", 1, -1);
        checkbox['checkedTexture']:SetPoint("BOTTOMRIGHT", checkbox, "BOTTOMRIGHT", -1, 1);
        checkbox['checkedTexture']:Hide();

        -- Create mask for checked texture
        checkbox['mask'] = checkbox:CreateMaskTexture();
        checkbox['mask']:SetAllPoints(checkbox.checkedTexture);
        checkbox['mask']:SetTexture("Interface\\Buttons\\WHITE8X8", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE");
        checkbox['checkedTexture']:AddMaskTexture(checkbox.mask);

        -- Setup checked texture
        checkbox:SetCheckedTexture(checkbox.checkedTexture);
        -- Hide default normal texture (we render bg via backdrop)
        if checkbox:GetNormalTexture() then
            checkbox:GetNormalTexture():SetVertexColor(0, 0, 0, 0)
        end

        -- Setup text
        checkbox:SetScript("OnUpdate", eventHandlers['checkbox'].OnUpdate);
        checkbox:SetText(elementText);
        checkbox:GetFontString():SetFont(font, DEFAULT_FONT_SIZE, DEFAULT_FONT_FLAGS);
        checkbox:GetFontString():SetShadowColor(shadowR, shadowG, shadowB, shadowA);
        checkbox:GetFontString():SetShadowOffset(shadowX, shadowY);

        -- Configure text positioning
        local charWidth = 8;
        local fontString = checkbox:GetFontString();
        fontString:SetTextColor(primaryR, primaryG, primaryB, primaryA or 1);
        fontString:SetHeight(20);
        fontString:ClearAllPoints();
        -- Align label vertically to the middle of the row
        fontString:SetPoint("LEFT", checkbox, "RIGHT", checkbox.textGap, 0);
        fontString:SetJustifyV("MIDDLE");
        fontString:SetJustifyH("LEFT");
        if fontString.SetWordWrap then
            fontString:SetWordWrap(false);
        end
        if fontString.SetMaxLines then
            fontString:SetMaxLines(1);
        end
        if fontString.SetNonSpaceWrap then
            fontString:SetNonSpaceWrap(false);
        end
        if checkbox['rowMeta'] then
            -- Width will be managed during row layout
            fontString:SetWidth(0)
        else
            local availableWidth = section:GetWidth() - (checkbox['padding']['left'] or 0) - (checkbox['padding']['right'] or 0) - (checkbox.ui and checkbox.ui.el_padding_right or 0) - (checkbox:GetWidth() + checkbox.textGap)
            fontString:SetWidth(max(1, availableWidth))
        end
        checkbox['txt'] = fontString;
        -- Make the checkbox element height reflect the label height for proper row centering
        checkbox['height'] = max(checkbox['height'] or checkboxSize, fontString:GetHeight() or 20);

        -- Setup frame properties
        checkbox:SetFrameStrata("HIGH");
        checkbox:SetChecked(savedData[varName]);

        -- Set default value if needed
        if (defaultValue == true) then
            if (savedData[varName] == nil) then
                checkbox:SetChecked(defaultValue);
                savedData[varName] = defaultValue;
            end
        end

        -- Setup event handlers (click + hover color like buttons)
        checkbox:SetScript("OnClick", eventHandlers['checkbox'].OnClick);
        checkbox:SetScript("OnEnter", function(self_2)
            self_2:SetBackdropColor(btnHoverR or 0.18, btnHoverG or 0.18, btnHoverB or 0.18, 1)
            if self_2['tooltip'] then
                eventHandlers.OnEnter(self_2)
            end
        end)
        checkbox:SetScript("OnLeave", function(self_2)
            self_2:SetBackdropColor(btnBgR or 0.08, btnBgG or 0.08, btnBgB or 0.08, 1)
            if self_2['tooltip'] then
                eventHandlers.OnLeave(self_2)
            end
        end)

        -- Set initial alpha for fade-in
        checkbox:SetAlpha(0);
        checkbox['pauseAlpha'] = GetTime();
        checkbox['rowWidth'] = checkbox:GetWidth() + (checkbox['txt'] and checkbox['txt']:GetStringWidth() or 0) + (checkbox['textGap'] or 0);
        section:AddElement(checkbox);
    elseif (elementData['type'] == "slider") then
        local slider = element;

        -- Initialize slider
        Mixin(slider, BackdropTemplateMixin);
        slider:ClearAllPoints();
        slider['min'] = elementData['min'];
        slider['max'] = elementData['max'];
        slider['value'] = savedData[varName] or elementData['value'] or elementData['default'] or elementData['min'];
        slider['step'] = elementData['step'] or 1;
        slider['percentage'] = elementData['percentage'];
        slider['valueType'] = elementData['valueType'];
        slider['low'] = (elementData['low'] or elementData['min']) .. ((slider['valueType'] and slider['valueType']) or (slider['percentage'] and "%") or "");
        slider['high'] = (elementData['high'] or elementData['max']) .. ((slider['valueType'] and slider['valueType']) or (slider['percentage'] and "%") or "");
        slider['text'] = elementData['text'];

        -- Setup slider padding and dimensions
        local leftPadding = -2;
        if slider['rowMeta'] then
            leftPadding = 0;
        end
        if type(paddingConfig) == "table" and paddingConfig.left ~= nil then
            leftPadding = paddingConfig.left;
        elseif type(elementData.paddingLeft) == "number" then
            leftPadding = elementData.paddingLeft;
        end
        slider['height'] = 24;
        slider['padding']['top'] = 24;
        local prevElement = section['elements'][#section['elements']];
        if (prevElement and ((prevElement['type'] == "slider") or (prevElement['type'] == "dropdown"))) then
            slider['padding']['top'] = slider['padding']['top'] - 6;
        end
        slider['padding']['bottom'] = 6;
        slider['padding']['left'] = leftPadding;

        -- Configure slider appearance
        slider:ClearAllPoints();
        slider:SetBackdrop(uiData['backdrops'].white);
        slider:SetBackdropColor(bgR * uiData['colors']['elMod'], bgG * uiData['colors']['elMod'], bgB * uiData['colors']['elMod'], uiData['colors'].elAlpha)

        -- Create thumb texture
        local thumbSize = 10;
        slider['thumbSize'] = thumbSize;
        if slider['NineSlice'] then
            slider['NineSlice']:Hide();
        end
        slider['thumbTexture'] = slider:CreateTexture(nil, "ARTWORK");
        slider['thumbTexture']:SetTexture("Interface\\Buttons\\WHITE8X8");
        slider['thumbTexture']:SetWidth(thumbSize);
        slider['thumbTexture']:SetHeight(thumbSize);
        slider['thumbTexture']:SetColorTexture(accentR, accentG, accentB, 1);
        slider['thumbTexture']:ClearAllPoints();
        slider['thumbTexture']:SetPoint("CENTER", slider:GetThumbTexture() or slider, "CENTER", 0, 0);
        slider:SetThumbTexture(slider.thumbTexture);

        -- Setup mouse event handlers for thumb feedback
        slider:SetScript("OnMouseDown", function(self_2)
            self_2['thumbTexture']:SetWidth(thumbSize + 1);
            self_2['thumbTexture']:SetHeight(thumbSize + 1);
            self_2['thumbTexture']:SetColorTexture(accentR * 1.05, accentG * 1.05, accentB * 1.05, 1);
        end);

        slider:SetScript("OnMouseUp", function(self_2)
            self_2['thumbTexture']:SetWidth(thumbSize);
            self_2['thumbTexture']:SetHeight(thumbSize);
            self_2['thumbTexture']:SetColorTexture(accentR, accentG, accentB, 1);
        end);

        -- Configure slider dimensions
        slider:SetWidth((section:GetWidth() - uiData['el_padding_right']) - leftPadding);
        slider:SetHeight(8);
        slider:SetMinMaxValues(slider.min, slider.max);
        slider:SetValueStep(slider.step);
        slider:SetValue(slider.value);

        -- Get text labels
        local lowText = templateChild(slider, "Low");
        local highText = templateChild(slider, "High");
        local sliderText = templateChild(slider, "Text");
        slider['TEXT'] = sliderText;
        slider.lowText = lowText;
        slider.highText = highText;
        local valueColor = createHexColor({ accentR, accentG, accentB });
        slider['valueColor'] = valueColor;

        -- Setup text labels
        lowText:SetText(slider.low);
        lowText:SetFont(font, UI_FONT_SIZE_MICRO, UI_FONT_FLAGS_NONE);
        highText:SetText(slider.high);
        highText:SetFont(font, UI_FONT_SIZE_MICRO, UI_FONT_FLAGS_NONE);
        sliderText:SetText(slider['text'] .. ": " .. valueColor .. slider['value'] .. ((slider['valueType'] and slider['valueType']) or (slider['percentage'] and "%") or ""));
        sliderText:SetFont(font, UI_FONT_SIZE_BASE, UI_FONT_FLAGS_OUTLINE);
        sliderText:SetSize(slider:GetWidth(), UI_FONT_LINE_HEIGHT);
        sliderText:SetJustifyV("MIDDLE");
        sliderText:SetJustifyH("LEFT");

        -- Position and style the main text label
        if not sliderText['moved'] then
            local point, _, __2, xOff, yOff = sliderText:GetPoint();
            sliderText:SetPoint(point, xOff + 2, yOff + 14);
            sliderText:SetTextColor(primaryR, primaryG, primaryB, 1);
            sliderText:SetShadowColor(shadowR, shadowG, shadowB, shadowA);
            sliderText:SetShadowOffset(shadowX, shadowY);
            sliderText['moved'] = true;
        end

        -- Position and style the low text label  
        if not lowText['moved'] then
            local point, _, __2, xOff, yOff = lowText:GetPoint();
            lowText:SetPoint(point, xOff + 7, yOff - 15);
            lowText:SetTextColor(accentR, accentG, accentB, 1);
            lowText:SetShadowColor(shadowR, shadowG, shadowB, shadowA / 3);
            lowText:SetShadowOffset(shadowX, shadowY);
            lowText['moved'] = true;
        end

        -- Position and style the high text label
        if not highText['moved'] then
            local point, _, __2, xOff, yOff = highText:GetPoint();
            highText:SetPoint(point, xOff - 7, yOff - 15);
            highText:SetTextColor(accentR, accentG, accentB, 1);
            highText:SetShadowColor(shadowR, shadowG, shadowB, shadowA / 3);
            highText:SetShadowOffset(shadowX, shadowY);
            highText['moved'] = true;
        end

        -- Setup event handlers
        slider:SetScript("OnUpdate", eventHandlers['slider'].OnUpdate);
        slider:SetScript("OnValueChanged", eventHandlers['slider'].OnValueChanged);
        if slider['tooltip'] then
            slider:SetScript("OnEnter", eventHandlers.OnEnter);
            slider:SetScript("OnLeave", eventHandlers.OnLeave);
        end

        -- Set initial alpha for fade-in
        slider:SetAlpha(0);
        slider['pauseAlpha'] = GetTime();
        slider['rowWidth'] = slider:GetWidth();
        section:AddElement(slider);
    elseif (elementData['type'] == "doubleSlider") then
        local slider = element

        local accentR_2, accentG_2, accentB_2 = unpack(uiData['currentTabAccentColors'] or uiData['colors']['accent'])
        local primaryR_2, primaryG_2, primaryB_2 = unpack(uiData['colors'].primary)
        local bgR_2, bgG_2, bgB_2, bgA_2 = unpack(uiData['colors'].background)
        local shadowR_2, shadowG_2, shadowB_2, shadowA_2, shadowX_2, shadowY_2 = unpack(uiData['shadows'].primary)

        local leftPadding = 2
        local thumbSize = 10

        Mixin(slider, BackdropTemplateMixin)
        slider:ClearAllPoints()
        slider.min = elementData.min
        slider.max = elementData.max
        slider.step = elementData.step or 1
        slider.valueType = elementData.valueType
        slider.percentage = elementData.percentage
        slider.text = elementText
        slider.height = 24
        slider.padding.top = 24
        slider.padding.bottom = 6
        slider.padding.left = leftPadding

        local prevElement = section.elements[#section.elements]
        if (prevElement and ((prevElement.type == "slider") or (prevElement.type == "doubleSlider") or (prevElement.type == "dropdown"))) then
            slider.padding.top = slider.padding.top - 6
        end

        slider:SetBackdrop(uiData['backdrops'].white)
        slider:SetBackdropColor(bgR_2 * uiData['colors']['elMod'], bgG_2 * uiData['colors']['elMod'], bgB_2 * uiData['colors']['elMod'], uiData['colors'].elAlpha)

        if slider.NineSlice then
            slider.NineSlice:Hide()
        end

        -- Hide the default thumb completely
        local defaultThumb = slider:GetThumbTexture()
        if defaultThumb then
            defaultThumb:SetAlpha(0)
            defaultThumb:Hide()
        end
        slider:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal") -- Set but hide
        if slider:GetThumbTexture() then
            slider:GetThumbTexture():SetAlpha(0)
        end

        -- Create min thumb
        local thumbMin = slider.thumbMin or CreateFrame("Frame", nil, slider)
        thumbMin:SetSize(thumbSize, thumbSize)
        thumbMin:SetFrameLevel(slider:GetFrameLevel() + 2)
        local minTex = thumbMin.texture or thumbMin:CreateTexture(nil, "OVERLAY")
        minTex:SetAllPoints(thumbMin)
        minTex:SetTexture("Interface\\Buttons\\WHITE8X8")
        minTex:SetColorTexture(accentR_2, accentG_2, accentB_2, 1)
        thumbMin.texture = minTex
        slider.thumbMin = thumbMin

        -- Create max thumb
        local thumbMax = slider.thumbMax or CreateFrame("Frame", nil, slider)
        thumbMax:SetSize(thumbSize, thumbSize)
        thumbMax:SetFrameLevel(slider:GetFrameLevel() + 2)
        local maxTex = thumbMax.texture or thumbMax:CreateTexture(nil, "OVERLAY")
        maxTex:SetAllPoints(thumbMax)
        maxTex:SetTexture("Interface\\Buttons\\WHITE8X8")
        maxTex:SetColorTexture(accentR_2, accentG_2, accentB_2, 1)
        thumbMax.texture = maxTex
        slider.thumbMax = thumbMax

        -- range fill
        local rangeFill = slider.rangeFill or slider:CreateTexture(nil, "BACKGROUND")
        rangeFill:SetColorTexture(accentR_2, accentG_2, accentB_2, 0.25)
        rangeFill:SetHeight(6)
        slider.rangeFill = rangeFill

        -- dimensions
        slider:SetWidth((section:GetWidth() - uiData['el_padding_right']) - leftPadding)
        slider:SetHeight(8)
        slider:SetMinMaxValues(slider.min, slider.max)
        slider:SetValueStep(slider.step)
        slider:SetValue(slider.min) -- Set to min to keep default thumb out of the way

        local minVal = savedData[elementData.varMin] or elementData.defaultMin or elementData.min
        local maxVal = savedData[elementData.varMax] or elementData.defaultMax or elementData.max
        if minVal > maxVal then
            minVal, maxVal = maxVal, minVal
        end

        -- texts
        local lowText = templateChild(slider, "Low")
        local highText = templateChild(slider, "High")
        local sliderText = templateChild(slider, "Text")
        slider.TEXT = sliderText
        local valueColor = createHexColor({ accentR_2, accentG_2, accentB_2 })
        slider.valueColor = valueColor
        local vt = (slider.valueType and slider.valueType) or (slider.percentage and "%") or ""

        lowText:SetText((elementData.low or elementData.min) .. vt)
        lowText:SetFont(font, UI_FONT_SIZE_MICRO, UI_FONT_FLAGS_NONE)
        highText:SetText((elementData.high or elementData.max) .. vt)
        highText:SetFont(font, UI_FONT_SIZE_MICRO, UI_FONT_FLAGS_NONE)
        sliderText:SetText(slider.text .. ": " .. valueColor .. tostring(minVal) .. " - " .. tostring(maxVal) .. vt)
        sliderText:SetFont(font, UI_FONT_SIZE_BASE, UI_FONT_FLAGS_OUTLINE)
        sliderText:SetSize(slider:GetWidth(), UI_FONT_LINE_HEIGHT)
        sliderText:SetJustifyV("MIDDLE")
        sliderText:SetJustifyH("LEFT")
        if not sliderText.moved then
            local point, _, __2, xOff, yOff = sliderText:GetPoint()
            sliderText:SetPoint(point, xOff + 2, yOff + 14)
            sliderText:SetTextColor(primaryR_2, primaryG_2, primaryB_2, 1)
            sliderText:SetShadowColor(shadowR_2, shadowG_2, shadowB_2, shadowA_2)
            sliderText:SetShadowOffset(shadowX_2, shadowY_2)
            sliderText.moved = true
        end
        if not lowText.moved then
            local point, _, __2, xOff, yOff = lowText:GetPoint()
            lowText:SetPoint(point, xOff + 7, yOff - 15)
            lowText:SetTextColor(accentR_2, accentG_2, accentB_2, 1)
            lowText:SetShadowColor(shadowR_2, shadowG_2, shadowB_2, shadowA_2 / 3)
            lowText:SetShadowOffset(shadowX_2, shadowY_2)
            lowText.moved = true
        end
        if not highText.moved then
            local point, _, __2, xOff, yOff = highText:GetPoint()
            highText:SetPoint(point, xOff - 7, yOff - 15)
            highText:SetTextColor(accentR_2, accentG_2, accentB_2, 1)
            highText:SetShadowColor(shadowR_2, shadowG_2, shadowB_2, shadowA_2 / 3)
            highText:SetShadowOffset(shadowX_2, shadowY_2)
            highText.moved = true
        end

        slider:SetScript("OnMouseDown", function(self_2, button)
            if button ~= "LeftButton" then
                return
            end

            local minV = self_2.saved[self_2.varMin] or self_2.min
            local maxV = self_2.saved[self_2.varMax] or self_2.max
            if minV > maxV then
                minV, maxV = maxV, minV
            end

            -- Map cursor position to determine which thumb to drag
            local cx = GetCursorPosition()
            local scale = self_2:GetEffectiveScale() or 1
            cx = cx / scale
            local left = self_2:GetLeft() or 0
            local width = max(1, self_2:GetWidth() or 1)
            local px = min(max(0, cx - left), width)
            local pct = px / width
            local clickVal = self_2.min + pct * (self_2.max - self_2.min)

            -- Determine which thumb is closer
            local distToMin = abs(clickVal - minV)
            local distToMax = abs(clickVal - maxV)

            if distToMin <= distToMax then
                self_2.dragging = "min"
                -- Visual feedback
                self_2.thumbMin.texture:SetColorTexture(accentR_2 * 1.15, accentG_2 * 1.15, accentB_2 * 1.15, 1)
                self_2.thumbMin:SetSize(thumbSize + 1, thumbSize + 1)
            else
                self_2.dragging = "max"
                -- Visual feedback
                self_2.thumbMax.texture:SetColorTexture(accentR_2 * 1.15, accentG_2 * 1.15, accentB_2 * 1.15, 1)
                self_2.thumbMax:SetSize(thumbSize + 1, thumbSize + 1)
            end
        end)
        slider:SetScript("OnMouseUp", function(self_2, button)
            if button ~= "LeftButton" then
                return
            end

            self_2.dragging = nil
            -- Reset visual feedback
            if self_2.thumbMin then
                self_2.thumbMin.texture:SetColorTexture(accentR_2, accentG_2, accentB_2, 1)
                self_2.thumbMin:SetSize(thumbSize, thumbSize)
            end
            if self_2.thumbMax then
                self_2.thumbMax.texture:SetColorTexture(accentR_2, accentG_2, accentB_2, 1)
                self_2.thumbMax:SetSize(thumbSize, thumbSize)
            end
        end)

        slider:SetScript("OnUpdate", eventHandlers.doubleSlider.OnUpdate)
        slider:SetScript("OnValueChanged", eventHandlers.doubleSlider.OnValueChanged)
        if slider.tooltip then
            slider:SetScript("OnEnter", eventHandlers.OnEnter)
            slider:SetScript("OnLeave", eventHandlers.OnLeave)
        end

        slider.varMin = elementData.varMin
        slider.varMax = elementData.varMax

        slider:SetAlpha(0)
        slider.pauseAlpha = GetTime()
        slider.rowWidth = slider:GetWidth()
        section:AddElement(slider)
    elseif ((elementData['type'] == "dropdown") or (elementData['type'] == "multiDropdown")) then
        local dropdown = element;

        -- Setup dropdown frame
        dropdown:SetFrameStrata("HIGH");
        Mixin(dropdown, BackdropTemplateMixin);
        dropdown:SetBackdrop({
            bgFile = "Interface\\Buttons\\WHITE8X8",
            edgeFile = "Interface\\Buttons\\WHITE8X8",
            tile = false,
            tileEdge = true,
            edgeSize = 1,
            insets = { left = 1, right = 1, top = 1, bottom = 1 }
        })
        do
            local cR, cG, cB = unpack(uiData['colors'].control)
            dropdown:SetBackdropColor(cR or 0.08, cG or 0.08, cB or 0.08, 1)
            dropdown:SetBackdropBorderColor(0, 0, 0, 0.5)
        end
        dropdown:SetWidth(section:GetWidth() - uiData['el_padding_right']);

        -- Configure dropdown properties
        dropdown['multi'] = elementData['multi'];
        dropdown['labels'] = {};
        dropdown['label_height'] = 12;
        dropdown['label_padding'] = 5;
        dropdown['label_container_padding_right'] = 25;
        dropdown['label_line_height'] = 16;
        dropdown['lines_added'] = 0;
        dropdown['header'] = elementData['header'] or elementData['text'] or elementData['name'];
        dropdown['original_height'] = 30;
        dropdown['height'] = dropdown['original_height'];
        dropdown['max_height'] = dropdown['height'] + (dropdown['label_line_height'] * 2);
        dropdown:SetHeight(dropdown.height);

        -- Setup padding
        dropdown['padding']['bottom'] = 8;
        dropdown['padding']['top'] = 6 + (bin(dropdown.header) * 16);
        local prevElement = section['elements'][#section['elements']];
        if (prevElement and ((prevElement['type'] == "slider") or (prevElement['type'] == "dropdown"))) then
            dropdown['padding']['top'] = dropdown['padding']['top'] - 8;
        end

        -- Configure dropdown data
        dropdown['placeholder'] = elementData['placeholder'];
        dropdown['options'] = elementData['options'];
        dropdown['default'] = elementData['default'];
        dropdown['valid_options'] = {};

        -- Add dropdown methods
        for methodName, method in pairs(dropdownMethods) do
            dropdown[methodName] = method;
        end

        -- Setup event handlers
        dropdown:RegisterForClicks("AnyUp");
        dropdown:SetScript("OnClick", eventHandlers['dropdown'].OnClick);
        if dropdown['tooltip'] then
            dropdown:SetScript("OnEnter", eventHandlers.OnEnter);
            dropdown:SetScript("OnLeave", eventHandlers.OnLeave);
        end

        -- Arrow position offsets
        dropdown['initArrowX'] = -12;
        dropdown['initArrowY'] = 0;

        -- Setup header text if present
        if dropdown['header'] then
            local headerText = dropdown['text'];
            if not headerText then
                -- Create header text
                headerText = dropdown:CreateFontString();
                headerText:SetFont(font, UI_FONT_SIZE_SMALL, UI_FONT_FLAGS_OUTLINE);
                headerText:ClearAllPoints();
                headerText:SetHeight(UI_FONT_LINE_HEIGHT);
                headerText:SetPoint("LEFT", 0, 0);
                headerText:SetPoint("RIGHT", -28, 0);
                headerText:SetPoint("TOP", 0, 14);
                headerText:SetJustifyH("LEFT");
                dropdown['text'] = headerText;
            else
                headerText:Show();
            end

            -- Style header text
            headerText:SetText(dropdown.header);
            headerText:SetShadowColor(shadowR, shadowG, shadowB, shadowA);
            headerText:SetShadowOffset(shadowX, shadowY);
            headerText:SetTextColor(primaryR, primaryG, primaryB, primaryA or 1);
        else
            -- Hide header text if no header
            local headerText = dropdown['text'];
            if headerText then
                headerText:Hide();
            end
        end

        -- Setup multi-dropdown or single dropdown
        if dropdown['multi'] then
            -- Multi-dropdown setup
            if not savedData[varName] then
                dropdown['selected'] = {};
                if dropdown['default'] then
                    for _, value in pairs(dropdown.default) do
                        dropdown['selected'][value] = true;
                    end
                end
                savedData[varName] = dropdown['selected'];
            else
                dropdown['selected'] = savedData[varName];
            end

            -- Populate initial labels for selected values
            for value in pairs(dropdown.selected) do
                local option = dropdown:FindOptionByValue(value);
                if option then
                    dropdown:AppendLabel(option);
                end
            end

            -- Create placeholder label if needed
            if dropdown['placeholder'] then
                dropdown['label'] = dropdown:CreateFontString();
                dropdown['label']:SetFont(font, UI_FONT_SIZE_BASE, UI_FONT_FLAGS_NONE);
                dropdown['label']:ClearAllPoints();
                dropdown['label']:SetHeight(UI_FONT_LINE_HEIGHT);
                dropdown['label']:SetPoint("LEFT", 10, 0);
                dropdown['label']:SetPoint("RIGHT", -28, 0);
                dropdown['label']:SetJustifyH("LEFT");
                dropdown['label']:SetShadowColor(shadowR, shadowG, shadowB, shadowA / 3);
                dropdown['label']:SetShadowOffset(shadowX, shadowY);
                dropdown['label']:SetTextColor(primaryR * 0.8, primaryG * 0.8, primaryB * 0.8, 1);
                dropdown['label']:SetText(dropdown.placeholder);
                dropdown['label']:Hide();
            end
        else
            -- Single dropdown setup
            local label = dropdown['label'];
            if not label then
                -- Create label
                label = dropdown:CreateFontString();
                label:SetFont(font, UI_FONT_SIZE_BASE, UI_FONT_FLAGS_NONE);
                label:ClearAllPoints();
                label:SetHeight(UI_FONT_LINE_HEIGHT);
                label:SetPoint("LEFT", 10, 0);
                label:SetPoint("RIGHT", -28, 0);
                label:SetJustifyH("LEFT");
                label:SetShadowColor(shadowR, shadowG, shadowB, shadowA / 3);
                label:SetShadowOffset(shadowX, shadowY);
                dropdown['label'] = label;
            end

            label:Show();

            -- Determine label type
            if dropdown['value'] then
                dropdown['labelType'] = "value";
            else
                dropdown['labelType'] = "placeholder";
            end

            dropdown['colorType'] = dropdown['labelType'];

            -- Set label color based on type
            if (dropdown['labelType'] == "value") then
                label:SetTextColor(primaryR, primaryG, primaryB, 1);
            else
                label:SetTextColor(primaryR * 0.8, primaryG * 0.8, primaryB * 0.8, 1);
            end

            -- Set label text
            label:SetText(dropdown['value'] or dropdown['placeholder']);
        end

        -- Create or show arrow
        if not dropdown['arrow'] then
            dropdown['arrow'] = dropdown:CreateTexture(nil, "ARTWORK");
            dropdown['arrow']:SetTexture("Interface\\Buttons\\WHITE8X8");
            dropdown['arrow']:SetWidth(3);
            dropdown['arrow']:SetHeight(7);
            dropdown['arrow']:SetRotation(rad(90));
            dropdown['arrow']:SetVertexColor(accentR * 1.02, accentG * 1.02, accentB * 1.02, 1);
            dropdown['arrow']:SetPoint("RIGHT", dropdown, "RIGHT", dropdown.initArrowX, dropdown.initArrowY);
        else
            dropdown['arrow']:Show();
        end

        -- Create dropdown menu
        dropdown['menu'] = getOrCreateFrame(dropdown, "dropdownMenu");
        dropdown['menu']:ClearAllPoints();
        dropdown['menu']:SetAllPoints(dropdown);
        dropdown['menu']:SetFrameStrata("TOOLTIP");

        -- Create scroll frame
        local scroll = {};
        dropdown['scroll'] = scroll;
        scroll['frame'] = getOrCreateFrame(dropdown.menu, "dropdownMenuScrollFrame");
        scroll['frame']:ClearAllPoints();
        scroll['frame']:SetPoint("TOP", 0, -dropdown:GetHeight());
        scroll['frame']:SetWidth(dropdown:GetWidth());
        Mixin(scroll.frame, BackdropTemplateMixin);
        scroll['frame']:SetBackdrop({
            bgFile = "Interface\\Buttons\\WHITE8X8",
            edgeFile = "Interface\\Buttons\\WHITE8X8",
            tile = false,
            tileEdge = true,
            edgeSize = 1,
            insets = { left = 1, right = 1, top = 1, bottom = 1 }
        })
        do
            local cR, cG, cB = unpack(uiData['colors'].control)
            scroll['frame']:SetBackdropColor(cR or 0.08, cG or 0.08, cB or 0.08, 0.92)
            scroll['frame']:SetBackdropBorderColor(0, 0, 0, 0.5)
        end

        -- Menu configuration
        local menuPadding = 6;
        local buttonHeight = 24;
        dropdown['menu_padding'] = menuPadding;
        dropdown['button_height'] = buttonHeight;

        -- Setup scroll wheel handler
        scroll['frame']:SetScript("OnMousewheel", function(frame_2, delta)
            local scrollStep = buttonHeight;
            local currentScroll = scroll['frame']:GetVerticalScroll();
            local maxScroll = ceil(scroll['frame']:GetVerticalScrollRange());
            local newScroll = max(0, min(maxScroll, currentScroll + (scrollStep * -delta)));

            -- Handle reset at bottom
            if (frame_2['resetNextUp'] and (delta == 1)) then
                newScroll = newScroll - 3;
                frame_2['resetNextUp'] = nil;
            end

            -- Check if at bottom
            if (((maxScroll - newScroll) <= menuPadding) and frame_2['ScrollBar']:IsShown()) then
                newScroll = maxScroll + 3;
                frame_2['resetNextUp'] = true;
                scroll['frame']:SetVerticalScroll(newScroll);
            end

            scroll['frame']:SetVerticalScroll(newScroll);
        end);

        -- Create scroll child
        scroll['child'] = getOrCreateFrame(nil, "dropdownScrollChild");
        scroll['child']:ClearAllPoints();
        scroll['child']:SetWidth(dropdown:GetWidth());
        scroll['frame']:SetScrollChild(scroll.child);

        -- Initialize dropdown
        dropdown:RerenderDropdownMenu();
        dropdown:SetAlpha(0);
        dropdown['pauseAlpha'] = GetTime();
        dropdown['menu']:Hide();

        -- Set initial value for single dropdown
        if not dropdown['multi'] then
            if savedData[varName] then
                local option = dropdown:FindOptionByValue(savedData[varName]);
                if option then
                    dropdown:SetSelected(option);
                end
            end
            if (dropdown['default'] and not dropdown['selected']) then
                local option = dropdown:FindOptionByValue(dropdown.default);
                if option then
                    dropdown:SetSelected(option);
                end
            end
        end

        dropdown['init'] = true;
        dropdown:SetScript("OnUpdate", eventHandlers['dropdown'].OnUpdate);
        dropdown['rowWidth'] = dropdown:GetWidth();
        section:AddElement(dropdown);
    elseif (elementData['type'] == "input") then
        local input = element
        input:SetFrameStrata("HIGH")

        if BackdropTemplateMixin then
            Mixin(input, BackdropTemplateMixin)
        end

        local availableWidth = section:GetWidth() - uiData['el_padding_right']
        input:SetWidth(availableWidth)
        input:SetHeight(44)
        input['height'] = 44

        input['padding']['top'] = elementData['paddingTop'] or 8
        input['padding']['bottom'] = elementData['paddingBottom'] or 8
        input['padding']['left'] = elementData['paddingLeft'] or 0
        input['padding']['right'] = elementData['paddingRight'] or 0

        local label = input.label
        if not label then
            label = input:CreateFontString(nil, "ARTWORK")
            input.label = label
        end

        label:ClearAllPoints()
        label:SetPoint("TOPLEFT", input, "TOPLEFT", 0, -4)
        label:SetPoint("RIGHT", input, "RIGHT", 0, 0)
        label:SetJustifyH("LEFT")
        label:SetFont(font, UI_FONT_SIZE_BASE, UI_FONT_FLAGS_OUTLINE)
        label:SetText(elementText or "")
        label:SetTextColor(primaryR, primaryG, primaryB, primaryA or 1)
        label:SetShadowColor(shadowR, shadowG, shadowB, shadowA / 2)
        label:SetShadowOffset(shadowX, shadowY)

        local editBox = input.editBox
        if not editBox then
            editBox = CreateFrame("EditBox", nil, input)
            input.editBox = editBox
            editBox:SetAutoFocus(false)
            editBox:SetFont(font, UI_FONT_SIZE_BASE, UI_FONT_FLAGS_NONE)
            editBox:SetJustifyH("LEFT")
            editBox:SetTextInsets(6, 6, 0, 0)
            editBox:SetHeight(22)
            if BackdropTemplateMixin then
                Mixin(editBox, BackdropTemplateMixin)
            end
        end

        editBox:ClearAllPoints()
        editBox:SetPoint("TOPLEFT", input, "TOPLEFT", 0, -20)
        editBox:SetPoint("RIGHT", input, "RIGHT", 0, 0)
        editBox:SetHeight(22)

        AA.guiWidgets.StyleEditBox(uiData, editBox, { bgAlpha = 1, hoverAlpha = 1, borderAlpha = 0.5 });

        local maxLetters = tonumber(elementData['maxLength']) or 64
        editBox:SetMaxLetters(maxLetters)

        local initialValue = savedData[varName]
        if type(initialValue) ~= "string" then
            initialValue = initialValue ~= nil and tostring(initialValue) or ""
        end
        initialValue = trimString(initialValue or "")

        editBox._suppress = true
        editBox:SetText(initialValue)
        editBox:SetCursorPosition(initialValue:len())
        editBox._suppress = false
        editBox._lastRendered = initialValue

        local function commitValue(text)
            if type(text) ~= "string" then
                text = text ~= nil and tostring(text) or ""
            end
            text = trimString(text or "")

            if elementData['transform'] then
                local ok, transformed = pcall(elementData.transform, text, elementData)
                if ok and type(transformed) == "string" then
                    text = transformed
                end
            end

            if text:len() > maxLetters then
                text = text:sub(1, maxLetters)
            end

            return text
        end

        editBox:SetScript("OnTextChanged", function(self_2)
            if self_2._suppress then
                return
            end

            local value = commitValue(self_2:GetText())
            if value ~= self_2:GetText() then
                self_2._suppress = true
                self_2:SetText(value)
                self_2:SetCursorPosition(value:len())
                self_2._suppress = false
            end

            savedData[varName] = value
            self_2._lastRendered = value

            if type(elementData['onChange']) == "function" then
                local ok, err = pcall(elementData.onChange, value, elementData)
                if not ok then
                    AA.printDev("Input onChange error: " .. tostring(err), true)
                end
            end
        end)

        editBox:SetScript("OnEnterPressed", function(self_2)
            self_2:ClearFocus()
        end)

        editBox:SetScript("OnEscapePressed", function(self_2)
            local value = savedData[varName]
            if type(value) ~= "string" then
                value = value ~= nil and tostring(value) or ""
            end
            value = trimString(value or "")

            self_2._suppress = true
            self_2:SetText(value)
            self_2:SetCursorPosition(value:len())
            self_2._suppress = false
            self_2._lastRendered = value
            self_2:ClearFocus()
        end)

        input:SetScript("OnEnter", function(self_2)
            if self_2['tooltip'] then
                eventHandlers.OnEnter(self_2)
            end
        end)
        input:SetScript("OnLeave", function(self_2)
            if self_2['tooltip'] then
                eventHandlers.OnLeave(self_2)
            end
        end)

        editBox:SetScript("OnEnter", function(self_2)
            if input['tooltip'] then
                eventHandlers.OnEnter(input)
            end
        end)
        editBox:SetScript("OnLeave", function(self_2)
            if input['tooltip'] then
                eventHandlers.OnLeave(input)
            end
        end)

        input:SetScript("OnUpdate", eventHandlers.input.OnUpdate)
        input['rowWidth'] = input:GetWidth()
        section:AddElement(input)
    elseif (elementData['type'] == "separator") then
        -- Render separator as a simple frame but with slider-like backdrop
        local separatorFrame = element

        -- Apply backdrop mixin exactly like slider does
        Mixin(separatorFrame, BackdropTemplateMixin)
        separatorFrame:ClearAllPoints()

        -- Set dimensions
        separatorFrame:SetWidth(section:GetWidth() - uiData['el_padding_right'])
        separatorFrame:SetHeight(11)  -- Full height to contain the centered line

        -- Set frame properties for proper layout
        -- Adjust padding to visually center between checkboxes (which have 5px padding each)
        separatorFrame['height'] = 11  -- Total height with padding
        separatorFrame['padding']['top'] = 5  -- Match checkbox padding
        separatorFrame['padding']['bottom'] = 5  -- Match checkbox padding
        separatorFrame['padding']['left'] = -2  -- Same as slider alignment
        separatorFrame['padding']['right'] = 0

        -- Use backdrop with insets to center the line within the frame
        separatorFrame:SetBackdrop({
            bgFile = "Interface\\Buttons\\WHITE8X8",
            tile = false,
            tileSize = 1,
            edgeSize = 0,
            insets = { left = 0, right = 0, top = 5, bottom = 5 }  -- Center 1px line in 11px frame
        })

        -- Use the same color as slider background
        separatorFrame:SetBackdropColor(
                bgR * uiData['colors']['elMod'],
                bgG * uiData['colors']['elMod'],
                bgB * uiData['colors']['elMod'],
                uiData['colors'].elAlpha
        )

        -- Set parent reference for scroll updates
        separatorFrame['parent'] = section
        separatorFrame['type'] = "separator"

        -- Use simple position update like other elements
        separatorFrame:SetScript("OnUpdate", function(self_2)
            updateElementPosition(self_2)
        end)

        separatorFrame['rowWidth'] = separatorFrame:GetWidth()
        section:AddElement(separatorFrame)
    elseif (elementData['type'] == "spacer") then
        -- Render spacer as an invisible frame that just adds vertical space
        local spacerFrame = element

        -- Set dimensions
        spacerFrame:SetWidth(section:GetWidth() - uiData['el_padding_right'])
        spacerFrame:SetHeight(1)  -- Minimal height, the actual space comes from the height property

        -- Set frame properties for proper layout
        spacerFrame['height'] = elementData.height or 20  -- Default 20 pixels of space
        spacerFrame['padding']['top'] = 0
        spacerFrame['padding']['bottom'] = 0
        spacerFrame['padding']['left'] = 0
        spacerFrame['padding']['right'] = 0

        -- Make it invisible
        spacerFrame:SetAlpha(0)

        -- Set parent reference for scroll updates
        spacerFrame['parent'] = section
        spacerFrame['type'] = "spacer"

        -- Add OnUpdate handler for scroll position updates
        spacerFrame:SetScript("OnUpdate", function(self_2)
            updateElementPosition(self_2)
        end)

        spacerFrame['rowWidth'] = spacerFrame:GetWidth()
        section:AddElement(spacerFrame)
    elseif (elementData['type'] == "text") then
        local textElement = element;
        local fontSize = elementData['size'] or (elementData['header'] and UI_FONT_SIZE_HEADER) or DEFAULT_FONT_SIZE;

        -- Setup text element dimensions
        textElement:SetWidth(section:GetWidth() - uiData['el_padding_right']);
        textElement:SetHeight(fontSize);

        -- Create font string if needed
        if not textElement['fontString'] then
            textElement['fontString'] = textElement:CreateFontString(nil, "ARTWORK");
        end

        -- Configure font string
        local fontFlags = elementData['fontFlags'] or elementData['flags'] or DEFAULT_FONT_FLAGS
        textElement['fontString']:SetFont(font, fontSize, fontFlags);
        textElement['fontString']:SetText(textElement.text);
        textElement['fontString']:SetTextColor(primaryR, primaryG, primaryB, primaryA);
        textElement['fontString']:SetPoint("LEFT", 0, 0);
        textElement['fontString']:SetPoint("RIGHT", 0, 0);
        textElement['fontString']:SetJustifyH("LEFT");

        -- Enable word wrap for proper multi-line text
        if textElement['fontString'].SetWordWrap then
            textElement['fontString']:SetWordWrap(true)
        end

        -- Calculate actual height including wrapped lines
        local stringHeight = textElement['fontString']:GetStringHeight()
        textElement:SetHeight(stringHeight > 0 and stringHeight or fontSize);
        textElement['height'] = textElement:GetHeight();

        -- Setup padding
        textElement['padding']['top'] = elementData['paddingTop'] or (5 + (bin(elementData.header) * 5));
        textElement['padding']['bottom'] = elementData['paddingBottom'] or (5 + (bin(elementData.header) * 2));
        textElement['padding']['left'] = elementData['paddingLeft'] or 0;
        textElement['padding']['right'] = elementData['paddingRight'] or 0;

        -- Setup event handlers
        textElement:SetScript("OnUpdate", eventHandlers['text'].OnUpdate);
        if elementData['OnClick'] then
            textElement:SetScript("OnClick", elementData['OnClick']);
        else
            textElement:SetScript("OnClick", function()
            end);
        end

        textElement['rowWidth'] = (textElement['fontString'] and textElement['fontString']:GetStringWidth()) or textElement:GetWidth()
        section:AddElement(textElement);
    elseif (elementData['type'] == "list") then
        -- Create button element for list (matching Import button style)
        local listButton = element;
        styleActionButton(
                listButton,
                uiData,
                elementData,
                elementData.text or "Manage List",
                section:GetWidth() - uiData['el_padding_right'],
                30,
                shadowR,
                shadowG,
                shadowB,
                shadowA,
                shadowX,
                shadowY
        );

        -- Set height and padding (used by layout + scroll)
        listButton.height = 30;
        listButton.padding = {
            top = 5,
            bottom = 5,
            left = 0,
            right = 0
        };

        -- Move with section scroll like other elements
        listButton:SetScript("OnUpdate", eventHandlers['text'].OnUpdate);

        -- Setup click handler to open list frame
        listButton:SetScript("OnClick", function()
            if AA.__trial then
                AA.alert(AA.t("alert_trial_no_lists"), 1)
                return
            end

            -- If there's an active list frame and it's different, close it
            if AA.activeListFrame and AA.activeListFrame.var ~= elementData.var then
                AA.activeListFrame:Hide()
                AA.activeListFrame = nil
            end

            -- Check if this list is already active
            if AA.activeListFrame and AA.activeListFrame.var == elementData.var then
                -- Toggle it off
                AA.activeListFrame:Hide()
                AA.activeListFrame = nil
            else
                -- Create new list frame and set it as active
                local saved = elementData.saved or (uiData and uiData.saved)
                local listFrame = AA.ListFrame:New(elementData, elementData, saved)
                listFrame:Show()
                AA.activeListFrame = listFrame
            end
        end);

        -- Forward mouse wheel to the parent section so the tab can scroll
        if listButton.EnableMouseWheel then
            listButton:EnableMouseWheel(true)
        end
        if listButton.SetPropagateMouseWheel then
            -- Prefer native propagation when available
            listButton:SetPropagateMouseWheel(true)
        else
            -- Fallback: manually forward to parent handler
            listButton:SetScript("OnMouseWheel", function(self_2, delta)
                local parent = self_2:GetParent()
                if parent and parent.GetScript and parent:GetScript("OnMouseWheel") then
                    parent:GetScript("OnMouseWheel")(parent, delta)
                end
            end)
        end

        listButton['rowWidth'] = listButton:GetWidth()
        section:AddElement(listButton);
    end

    if not element['rowWidth'] then
        element['rowWidth'] = element:GetWidth()
    end
end;
GUI.FindTabObject = function(self, uid)
    if not uid then
        return ;
    end

    -- Determine which tabs to search based on current workspace
    local tabsToSearch = self.tabs or {}
    if self.currentWorkspace then
        tabsToSearch = self.currentWorkspace.tabs or {}
    end

    -- Search through all tabs
    for _, tab in ipairs(tabsToSearch) do
        -- Check if this is a group tab with nested tabs
        if (tab and tab['group']) then
            for __2, nestedTab in ipairs(tab.tabs) do
                if (nestedTab and ((nestedTab['uid'] == uid) or (nestedTab['name'] == uid))) then
                    return nestedTab;
                end
            end
        end

        -- Check if this tab matches
        if (tab and ((tab['uid'] == uid) or (tab['name'] == uid))) then
            return tab;
        end
    end
end;
GUI.SetTab = function(self, tab)
    -- Handle group tabs (expand/collapse)
    if tab['group'] then
        if tab['open'] then
            tab:Collapse();
        else
            tab:Expand();
        end
        return ;
    end

    -- Ensure we have the actual tab object
    if not tab['RenderElement'] then
        tab = self:FindTabObject(tab.uid);
    end

    -- Set as current tab
    self['currentTab'] = tab;
    self['currentTabAccentColors'] = nil;

    -- Update title based on current tab's group
    local currentTab = self['currentTab'];
    if (currentTab and currentTab['inGroup']) then
        if (currentTab['inGroup']['colors'] and currentTab['inGroup']['colors']['accent']) then
            self['currentTabAccentColors'] = currentTab['inGroup']['colors']['accent'];
        end
        self:UpdateTitle(currentTab['inGroup'].colors, currentTab['inGroup'].title);
    else
        self:UpdateTitle();
    end

    -- Clear all sections
    for _, section in ipairs(self.sections) do
        section:Clear();
    end

    -- Render tab elements
    if tab['elements'] then
        for _, element in ipairs(tab.elements) do
            tab:RenderElement(element);
        end
    end

    -- Handle re-rendering for grouped tabs (only if not already rendered)
    if (tab['inGroup'] and not tab['rerendered']) then
        -- Clear sections again before re-rendering
        for _, section in ipairs(self.sections) do
            section:Clear();
        end
        -- Re-render elements
        if tab['elements'] then
            for _, element in ipairs(tab.elements) do
                tab:RenderElement(element);
            end
        end
        tab['rerendered'] = true;
    end

    -- Restore scroll positions
    for _, section in ipairs(self.sections) do
        if tab['scrollPos'] then
            local scrollPosition = tab['scrollPos'][section['name']];
            if scrollPosition then
                section['scroll']['pos'] = scrollPosition;
                C_Timer.After(0, function()
                    section['scroll']['frame']:SetValue(scrollPosition);
                    tab['scrollPos'][section['name']] = scrollPosition;
                end);
            end
        end
    end
end;

GUI.Rerender = function(self, skipSetTab)
    -- Update frame and sections based on current workspace mode
    if self.frame and self.currentWorkspace then
        local isFullFrame = self.currentWorkspace.isFullFrame
        local baseWidth, baseHeight, sidebarWidth = self:GetWorkspaceLayout(self.currentWorkspace)
        local tabsWidth = sidebarWidth or 150
        if tabsWidth < 0 then
            tabsWidth = 0
        end
        local sidebarOffset = tabsWidth - 110
        if sidebarOffset < 0 then
            sidebarOffset = 0
        end
        local expandedWidth = baseWidth + sidebarOffset

        -- Frame is always expanded width for consistency
        self.frame:SetWidth(expandedWidth)
        self.frame:SetHeight(baseHeight)

        local sidebarTopOffset = self.sidebarTopOffset or 40
        local viewTopOffset = self.viewTopOffset or (sidebarTopOffset + HEADER_CONTENT_GAP)

        local function updateSectionHeight(section, yOffset)
            yOffset = yOffset or 0
            local newHeight = max(0, baseHeight - yOffset)
            section:SetHeight(newHeight)
            section['vh'] = newHeight
            section['sh'] = max(section['sh'] or 0, newHeight)
            if section.scroll and section.scroll.frame then
                section.scroll.frame:SetHeight(max(0, newHeight - 10))
            end
        end

        if self.frame.tertiaryAccent then
            self.frame.tertiaryAccent:ClearAllPoints()
            self.frame.tertiaryAccent:SetPoint("TOPLEFT", self.frame, "TOPLEFT", 0, -sidebarTopOffset)
            self.frame.tertiaryAccent:SetPoint("BOTTOMLEFT", self.frame, "BOTTOMLEFT", 0, 0)
            self.frame.tertiaryAccent:SetWidth(tabsWidth + 1)
        end

        local titleHeight = sidebarTopOffset
        if self.frame.tabSeparator then
            self.frame.tabSeparator:SetHeight(max(0, baseHeight - titleHeight))
            self.frame.tabSeparator:ClearAllPoints()
            self.frame.tabSeparator:SetPoint("TOPLEFT", self.frame, "TOPLEFT", tabsWidth, -titleHeight)
        end

        if isFullFrame then
            -- Hide sidebar elements for full frame mode
            if self.frame.tertiaryAccent then
                self.frame.tertiaryAccent:Hide()
            end
            if self.frame.tabSeparator then
                self.frame.tabSeparator:Hide()
            end

            -- Hide and disable tabs section directly (it's stored in frame.tabs, not in sections array)
            if self.frame.tabs then
                self.frame.tabs:Hide()
                self.frame.tabs:EnableMouseWheel(false)
                self.frame.tabs:EnableMouse(false)
                local yOffset = sidebarTopOffset
                updateSectionHeight(self.frame.tabs, yOffset)
            end

            -- Update view section
            if self.frame.view then
                self.frame.view:SetWidth(max(0, expandedWidth - 24))
                self.frame.view:ClearAllPoints()
                self.frame.view:SetPoint("TOPLEFT", self.frame, "TOPLEFT", 12, -viewTopOffset)
                local yOffset = viewTopOffset
                updateSectionHeight(self.frame.view, yOffset)
            end
        else
            -- Show sidebar elements for regular mode
            if self.frame.tertiaryAccent then
                self.frame.tertiaryAccent:Show()
            end
            if self.frame.tabSeparator then
                self.frame.tabSeparator:Show()
            end

            -- Show and re-enable tabs section
            if self.frame.tabs then
                self.frame.tabs:Show()
                self.frame.tabs:EnableMouseWheel(true)
                self.frame.tabs:EnableMouse(true)
                self.frame.tabs:SetWidth(tabsWidth)
                local yOffset = sidebarTopOffset
                updateSectionHeight(self.frame.tabs, yOffset)
            end

            -- Update view section
            if self.frame.view then
                self.frame.view:SetWidth(max(0, expandedWidth - tabsWidth - 12))
                self.frame.view:ClearAllPoints()
                self.frame.view:SetPoint("TOPLEFT", self.frame, "TOPLEFT", tabsWidth + 12, -viewTopOffset)
                local yOffset = viewTopOffset
                updateSectionHeight(self.frame.view, yOffset)
            end
        end
    end

    -- First, clear the tabs in the frame.
    if self.frame and self.frame.tabs then
        self.frame.tabs:Clear(skipSetTab)
    end

    -- If we're not skipping tab resets, reset the current tab.
    if not skipSetTab then
        self.currentTab = nil
    end

    -- Determine which tabs to render based on current workspace
    local tabsToRender = self.tabs or {}
    if self.currentWorkspace then
        tabsToRender = self.currentWorkspace.tabs or {}
    end

    -- Loop through all tabs and render each one (skip if workspace is in full frame mode)
    if not (self.currentWorkspace and self.currentWorkspace.isFullFrame) then
        for _, tab in ipairs(tabsToRender) do
            if tab.group then
                self:RenderGroup(tab, { bottom = 3, left = 12 })
            else
                self:RenderTab(tab, { bottom = 3, left = 12 })
            end
        end
    end

    -- If not skipping the set-tab process, set the default tab.
    if not skipSetTab then
        local defaultTab
        if self.currentWorkspace and self.currentWorkspace.isFullFrame then
            -- For full frame workspaces, use the virtual tab
            defaultTab = tabsToRender[1]  -- The virtual tab is the only tab
        elseif #tabsToRender > 0 then
            defaultTab = self:FindTabObject(self.defaultTab) or tabsToRender[1]
        end
        if defaultTab then
            self:SetTab(defaultTab)
        end
    end
end

local StatusFrame = {};
StatusFrame['__index'] = StatusFrame;
GUI.StatusFrame = function(self, opts)
    -- Initialize status frame list if needed
    if not self['StatusFramesList'] then
        self['StatusFramesList'] = {};
    end

    local statusFramesList = self['StatusFramesList'];
    local frameVarPrefix

    if opts and opts['id'] then
        frameVarPrefix = "sf_" .. opts['id']
    else
        local debugInfo = debugstack(2, 1, 0)
        if debugInfo and debugInfo ~= "" then
            local filePath = debugInfo:match("([^/\\]+/[^/\\]+%.lua):%d+")
            if not filePath then
                filePath = debugInfo:match("([^/\\]+%.lua):%d+")
            end
            if not filePath then
                filePath = debugInfo:match("@([%w%._%-%/]+)")
            end
            if filePath then
                local sanitizedPath = filePath:gsub("%.lua$", ""):gsub("[^%w]", "_")
                self._statusFrameCounters = self._statusFrameCounters or {}
                local counters = self._statusFrameCounters
                local counter = (counters[sanitizedPath] or 0) + 1
                counters[sanitizedPath] = counter
                frameVarPrefix = "sf_" .. sanitizedPath .. "_" .. counter
            end
        end

        if not frameVarPrefix then
            local frameIndex = #statusFramesList
            frameVarPrefix = "sf" .. frameIndex
        end
    end

    local savedData = nil;

    -- Handle saved data configuration
    if opts['use'] then
        local savedKey = opts['use'];
        if (type(savedKey) == "string") then
            if not self['saved'][savedKey] then
                local configData = AA.getConfig(self['name'] .. "_" .. savedKey);
                rawset(self.saved, savedKey, configData);
                savedData = configData;
            else
                savedData = self['saved'][savedKey];
            end
        end
    else
        savedData = self['saved'];
    end

    -- Create status frame data structure
    local statusFrame = opts or {};
    statusFrame['sf_var'] = frameVarPrefix;
    statusFrame['maxWidth'] = statusFrame['maxWidth'] or 250;
    statusFrame['__index'] = v69;
    statusFrame['ui'] = self;
    statusFrame['fontSize'] = statusFrame['fontSize'] or UI_FONT_SIZE_STATUS;
    statusFrame['colors'] = statusFrame['colors'] or {};
    statusFrame['saved'] = savedData;

    -- Initialize colors
    statusFrame['colors']['value'] = normalizeColors(statusFrame['colors']['value'] or { 100, 245, 100, 1 });
    statusFrame['colors']['enabled'] = normalizeColors(statusFrame['colors']['enabled'] or statusFrame['colors']['value']);
    statusFrame['colors']['disabled'] = normalizeColors(statusFrame['colors']['disabled'] or { 245, 100, 100, 1 });
    statusFrame['colors']['primary'] = normalizeColors(statusFrame['colors']['primary'] or { 255, 255, 255, 1 });
    statusFrame['colors']['background'] = normalizeColors(statusFrame['colors']['background'] or { 0, 0, 0, 1 });

    statusFrame['uid'] = math.random(0, 999999);
    statusFrame['elements'] = {};
    statusFrame['padding'] = opts['padding'] or 8;
    setmetatable(statusFrame, StatusFrame);

    -- Create the actual frame
    local frame = CreateFrame("Frame");
    Mixin(frame, BackdropTemplateMixin);
    frame:SetMovable(true);

    -- Mouse handlers for moving
    frame:SetScript("OnMouseUp", function(self_2)
        self_2:StopMovingOrSizing();
        local p1, _, p2, x, y = self_2:GetPoint();
        savedData[frameVarPrefix .. "p1"] = p1;
        savedData[frameVarPrefix .. "p2"] = p2;
        savedData[frameVarPrefix .. "x"] = x;
        savedData[frameVarPrefix .. "y"] = y;
    end);

    frame:SetScript("OnMouseDown", function(self_2)
        if savedData['sf_locked'] then
            return ;
        end
        self_2:StartMoving();
    end);

    frame:SetBackdrop(self['backdrops'].main);
    local bgR, bgG, bgB, bgA = unpack(statusFrame['colors'].background);
    frame:SetBackdropColor(bgR, bgG, bgB, bgA);
    frame:SetBackdropBorderColor(bgR, bgG, bgB, bgA);

    -- Frame visibility methods
    statusFrame.IsShown = function(sf)
        return frame:IsShown();
    end;
    statusFrame.Hide = function(sf)
        return frame:Hide();
    end;
    statusFrame.Show = function(sf)
        return frame:Show();
    end;

    -- Hover effects
    frame:SetScript("OnEnter", function(self_2)
        self_2['lock']:SetAlpha(0.75);
        local alpha = max(0, min(1, 0.2 + (bgA * 2.5))) or 1;
        self_2:SetBackdropColor(bgR, bgG, bgB, alpha, alpha);
        self_2:SetBackdropBorderColor(bgR, bgG, bgB, alpha, alpha);
    end);

    frame:SetScript("OnLeave", function(self_2)
        self_2['lock']:SetAlpha(0);
        self_2:SetBackdropColor(bgR, bgG, bgB, bgA or 0);
        self_2:SetBackdropBorderColor(bgR, bgG, bgB, bgA or 0);
    end);

    frame:SetWidth(100);
    frame:SetHeight(100);

    -- Position the frame
    local point1 = savedData[frameVarPrefix .. "p1"];
    local point2 = savedData[frameVarPrefix .. "p2"];
    local xPos = savedData[frameVarPrefix .. "x"];
    local yPos = savedData[frameVarPrefix .. "y"];
    frame:SetPoint(point1 or "CENTER", UIParent, point2 or "CENTER", xPos or 0, yPos or -100);

    -- Create lock button
    local lockButton = CreateFrame("Button", nil, frame);
    lockButton:SetParent(frame);
    lockButton:SetWidth(12);
    lockButton:SetHeight(12);
    lockButton:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0);
    lockButton:SetFrameStrata("TOOLTIP");

    lockButton.SetIconColor = function(self_2, isLocked)
        local r, g, b, a = nil;
        if isLocked then
            r, g, b, a = 1, 0.4, 0.1, 1;
        else
            r, g, b, a = 0.4, 1, 0.2, 1;
        end
        self_2['icon']:SetVertexColor(r, g, b, a);
    end;

    -- Lock button hover effects
    lockButton:SetScript("OnEnter", function(self_2)
        self_2:SetAlpha(1);
    end);

    lockButton:SetScript("OnLeave", function(self_2)
        self_2:SetAlpha(0);
    end);

    -- Lock button click handler
    lockButton:SetScript("OnClick", function(self_2)
        savedData['sf_locked'] = not savedData['sf_locked'];
        if savedData['sf_locked'] then
            frame:EnableMouse(false);
        else
            frame:EnableMouse(true);
        end
        self_2:SetIconColor(savedData.sf_locked);
    end);

    lockButton:SetAlpha(0);
    lockButton['icon'] = lockButton:CreateTexture(nil, "ARTWORK");
    lockButton['icon']:SetAllPoints(lockButton);
    lockButton['icon']:SetTexture("Interface\\PetBattles\\PetBattle-LockIcon");
    lockButton:SetIconColor(savedData.sf_locked);

    frame['lock'] = lockButton;
    frame:EnableMouse(not savedData['sf_locked']);
    frame['updateCallbacks'] = {};

    -- Update handler
    frame:SetScript("OnUpdate", function(self_2)
        statusFrame:Update();
        for i = 1, #self_2['updateCallbacks'] do
            self_2['updateCallbacks'][i](self_2);
        end
    end);

    -- Add to list and return
    tinsert(self.StatusFramesList, statusFrame);
    statusFrame['frame'] = frame;
    return statusFrame;
end;
StatusFrame.String = function(self, opts)
    -- Validate input
    if (type(opts) ~= "table") then
        return false;
    end
    if (type(opts.var) ~= "string") then
        return false;
    end

    -- Get saved data and create font string
    local saved = self['saved'];
    local currentText = ((type(saved[opts['var']]) == "string") and saved[opts['var']]) or "";
    local frame = self['frame'];
    local fontString = frame:CreateFontString();

    -- Configure font string
    fontString['type'] = "string";
    fontString['var'] = opts['var'];
    fontString['align'] = opts['align'] or "center";  -- Store alignment preference
    fontString:SetFont(font, self['fontSize'], UI_FONT_FLAGS_NONE);
    fontString:SetText(currentText);

    -- Set text color
    local r, g, b, a = unpack(self['colors'].primary);
    fontString:SetTextColor(r, g, b, a);

    -- Add element and return
    self:AddElement(fontString);
    return fontString;
end;
StatusFrame.Toggle = function(self, opts)
    -- Validate input
    if (type(opts) ~= "table") then
        return false;
    end
    if (type(opts.var) ~= "string") then
        return false;
    end

    local statusFrame = self;
    local saved = self['saved'];
    local frame = self['frame'];
    local element;

    -- Create button or font string based on onClick
    if opts['onClick'] then
        element = CreateFrame("Button", frame);
        element:SetParent(frame);
        element['onClick'] = true;
        element['txt'] = element:CreateFontString();
        element:SetFrameStrata("HIGH");
        element['txt']:SetPoint("CENTER", element, "CENTER", 0, 0);
        element:SetWidth(1000);
        element:SetHeight(20);
    else
        element = frame:CreateFontString();
    end

    -- Set element properties
    element['type'] = "toggle";
    element['var'] = opts['var'];
    element['label'] = opts['label'];
    element['valueText'] = opts['valueText'];
    element['align'] = opts['align'] or "center";  -- Store alignment preference

    -- Update function for the toggle element
    element.Update = function(self_2)
        local text = self_2['label'] .. " ";
        local valueText = self_2['valueText'];
        local value = saved[self_2['var']];

        if (type(valueText) == "function") then
            local result = valueText(value);
            if (result and tostring(result)) then
                local hexColor = createHexColor(statusFrame['colors'].value);
                text = text .. hexColor .. tostring(result);
            else
                text = "";
            end
        elseif ((type(value) == "string") or (type(value) == "number")) then
            local hexColor = createHexColor(statusFrame['colors'].value);
            text = text .. hexColor .. value .. "|r";
        elseif value then
            local hexColor = createHexColor(statusFrame['colors'].enabled);
            text = text .. hexColor .. "Enabled" .. "|r";
        else
            local hexColor = createHexColor(statusFrame['colors'].disabled);
            text = text .. hexColor .. "Disabled" .. "|r";
        end

        local target = (self_2['onClick'] and self_2['txt']) or self_2;
        target:SetText(text);
    end;

    -- Set up click handlers if this is a button
    if opts['onClick'] then
        element:RegisterForClicks("LeftButtonUp");
        element.UpdateWidth = function(self_2)
            self_2:SetWidth(self_2['txt']:GetWidth());
            self_2:SetHeight(self_2['txt']:GetHeight());
        end;

        element:SetScript("OnClick", function(self_2)
            opts.onClick(self_2);
            self_2:Update();
            self_2:UpdateWidth();
        end);

        element:SetScript("OnUpdate", function(self_2)
            self_2:UpdateWidth();
        end);
    end

    -- Configure font and colors
    local target_2 = (element['onClick'] and element['txt']) or element;
    target_2:SetFont(font, self['fontSize'], UI_FONT_FLAGS_NONE);
    target_2:SetText(initText);
    local r, g, b, a = unpack(self['colors'].primary);
    target_2:SetTextColor(r, g, b, a);

    -- If it's a button, update its size based on text immediately
    if element['onClick'] and element.UpdateWidth then
        element:UpdateWidth();
    end

    -- Add element and return
    self:AddElement(element);
    return element;
end;
StatusFrame.Button = function(self, opts)
    -- Validate input parameters
    if (type(opts) ~= "table") then
        AA.printDev("Please pass options as table to StatusFrame:Button");
        return false;
    end
    if (type(opts.var) ~= "string") then
        AA.printDev("Please pass var as string in StatusFrame:Button options");
        return false;
    end
    -- spellId is optional; default to 0 (no icon). If provided, must be number or function.
    if (opts['spellId'] ~= nil or opts['spellID'] ~= nil) then
        local _sid = opts['spellId'] or opts['spellID'];
        if (type(_sid) ~= "number" and type(_sid) ~= "function") then
            AA.printDev("StatusFrame:Button spellId must be a number or function");
            return false;
        end
    end
    -- Setup frame components
    local parentFrame = self['frame'];
    local shouldShow = opts['shouldShow'];
    local buttonContainer = CreateFrame("Button", nil, parentFrame);
    local actualButton = CreateFrame("Button", nil, buttonContainer);
    buttonContainer['btn'] = actualButton;
    local overlayFrame = CreateFrame("Frame", nil, actualButton);

    -- Extract configuration
    local spellId = opts['spellId'] or opts['spellID'] or 0;
    local isDynamicSpell = type(spellId) == "function";
    local texture = opts['texture'];
    local isDynamicTexture = type(texture) == "function";
    local displayText = opts['text'];
    local textSize = opts['textSize'] or UI_FONT_SIZE_STATUS_BUTTON;
    local buttonSize = opts['size'] or 30;
    local function resolveTexture()
        return isDynamicTexture and texture() or texture or AA['dep'].GetSpellIcon((isDynamicSpell and spellId()) or spellId);
    end

    -- Configure button container
    buttonContainer:SetSize(buttonSize, buttonSize);
    buttonContainer:SetParent(parentFrame);
    buttonContainer['type'] = "button";  -- Add type identifier
    buttonContainer['align'] = opts['align'] or "center";  -- Store alignment preference

    -- Configure actual button
    actualButton:SetSize(buttonSize, buttonSize);
    actualButton:SetParent(buttonContainer);
    actualButton:SetPoint("CENTER", 0, 0);
    actualButton['sf'] = self;
    actualButton:EnableMouse(true);
    actualButton:SetClampedToScreen(true);
    actualButton:SetNormalTexture(resolveTexture());
    actualButton['saved'] = self['saved'];
    buttonContainer['saved'] = self['saved'];

    local varName = opts['var'];
    local currentValue = self['saved'][varName];
    buttonContainer.Update = function(button)
        local savedValue = button['saved'][varName];

        -- Update spell icon if dynamic
        if isDynamicSpell or isDynamicTexture then
            actualButton:SetNormalTexture(resolveTexture());
        end

        -- Handle visibility
        if shouldShow then
            if shouldShow(savedValue) then
                button:Show();
            else
                button:Hide();
            end
        end

        -- Update display text
        if (type(displayText) == "string") then
            if (overlayFrame['text']:GetText() ~= displayText) then
                overlayFrame['text']:SetText(displayText);
            end
        elseif (type(displayText) == "table") then
            if button['saved'][varName] then
                if (overlayFrame['text']:GetText() ~= displayText['enabled']) then
                    overlayFrame['text']:SetText(displayText.enabled);
                end
            elseif (overlayFrame['text']:GetText() ~= displayText['disabled']) then
                overlayFrame['text']:SetText(displayText.disabled);
            end
        elseif (type(displayText) == "function") then
            local dynamicText = displayText(button['saved'][varName]);
            if (overlayFrame['text']:GetText() ~= dynamicText) then
                overlayFrame['text']:SetText(dynamicText);
            end
        end

        -- Adjust width and height based on text
        if (overlayFrame['text']:GetText() ~= "") then
            buttonContainer:SetWidth(max(overlayFrame['text']:GetStringWidth() + 10, buttonSize));
            -- Add text height to container height
            buttonContainer:SetHeight(buttonSize + overlayFrame['text']:GetStringHeight() + 5);
        else
            buttonContainer:SetHeight(buttonSize);
        end

        -- Update texture based on state
        if not savedValue then
            overlayFrame['texture']:SetTexture([[Interface\GLUES\CREDITS\Arakkoa1]]);
        else
            overlayFrame['texture']:SetTexture([[Interface/BUTTONS/CheckButtonHilight-Blue]]);
        end
    end;
    actualButton:SetScript("OnMouseDown", function(button)
        if IsShiftKeyDown() then
            local statusFrame = button['sf'];
            local frame = statusFrame['frame'];

            -- Start moving the frame
            frame:StartMoving();

            -- Set up ticker to monitor when drag ends
            C_Timer.NewTicker(0, function(ticker)
                button['ignoreClicks'] = GetTime();
                if not IsMouseButtonDown("LeftButton") then
                    -- Stop moving and save position
                    frame:StopMovingOrSizing();
                    local varPrefix = statusFrame['sf_var'];
                    local saved = statusFrame['saved'];
                    local p1, _, p2, x, y = frame:GetPoint();
                    saved[varPrefix .. "p1"] = p1;
                    saved[varPrefix .. "p2"] = p2;
                    saved[varPrefix .. "x"] = x;
                    saved[varPrefix .. "y"] = y;
                    ticker:Cancel();
                end
            end);
            return ;
        end
    end);
    actualButton:SetScript("OnClick", function(button)
        -- Ignore clicks if recently dragged
        if (button['ignoreClicks'] and ((GetTime() - button['ignoreClicks']) < 0.1)) then
            return ;
        end

        -- Toggle the value if not disabled
        if not opts['disableValueToggle'] then
            if not button['saved'][varName] then
                button['saved'][varName] = true;
                overlayFrame['texture']:SetTexture([[Interface/BUTTONS/CheckButtonHilight-Blue]]);
            else
                button['saved'][varName] = false;
                overlayFrame['texture']:SetTexture([[Interface\GLUES\CREDITS\Arakkoa1]]);
            end
        end

        -- Update display text based on new state
        if (type(displayText) == "string") then
            overlayFrame['text']:SetText(displayText);
        elseif (type(displayText) == "table") then
            if button['saved'][varName] then
                overlayFrame['text']:SetText(displayText.enabled);
            else
                overlayFrame['text']:SetText(displayText.disabled);
            end
        elseif (type(displayText) == "function") then
            overlayFrame['text']:SetText(displayText(button['saved'][varName]));
        end

        -- Adjust width and height if text exists
        if (overlayFrame['text']:GetText() ~= "") then
            buttonContainer:SetWidth(max(overlayFrame['text']:GetStringWidth() + 10, buttonSize));
            -- Add text height to container height
            buttonContainer:SetHeight(buttonSize + overlayFrame['text']:GetStringHeight() + 5);
        else
            buttonContainer:SetHeight(buttonSize);
        end

        -- Call custom onClick handler if provided
        if opts['onClick'] then
            opts.onClick();
        end
    end);
    -- Configure overlay frame (for the highlight texture)
    buttonSize = buttonSize + 5;
    overlayFrame:SetWidth(buttonSize * 1.8);
    overlayFrame:SetHeight(buttonSize * 1.8);
    overlayFrame:SetPoint("CENTER");

    -- Create and configure highlight texture
    overlayFrame['texture'] = overlayFrame:CreateTexture(nil, "OVERLAY");
    overlayFrame['texture']:SetAllPoints();
    overlayFrame['texture']:SetWidth(buttonSize * 1.8);
    overlayFrame['texture']:SetHeight(buttonSize * 1.8);
    overlayFrame['texture']:SetAlpha(1);

    -- Create and configure text
    overlayFrame['text'] = overlayFrame:CreateFontString(nil, "OVERLAY");
    overlayFrame['text']:SetFont(font, textSize, UI_FONT_FLAGS_NONE);
    overlayFrame['text']:SetPoint("BOTTOM", 0, -1);
    overlayFrame['text']:SetTextColor(1, 1, 1, 1);

    -- Set initial text based on type
    if (type(displayText) == "string") then
        overlayFrame['text']:SetText(displayText);
    elseif (type(displayText) == "table") then
        if self['saved'][varName] then
            overlayFrame['text']:SetText(displayText.enabled);
        else
            overlayFrame['text']:SetText(displayText.disabled);
        end
    elseif (type(displayText) == "function") then
        overlayFrame['text']:SetText(displayText(self['saved'][varName]));
    end

    -- Adjust width and height based on text
    if (overlayFrame['text']:GetText() ~= "") then
        buttonContainer:SetWidth(max(overlayFrame['text']:GetStringWidth() + 10, buttonSize));
        -- Add text height to container height
        buttonContainer:SetHeight(buttonSize + overlayFrame['text']:GetStringHeight() + 5);
    else
        buttonContainer:SetHeight(buttonSize);
    end

    -- Set initial texture based on state
    if not currentValue then
        overlayFrame['texture']:SetTexture([[Interface\GLUES\CREDITS\Arakkoa1]]);
    else
        overlayFrame['texture']:SetTexture([[Interface/BUTTONS/CheckButtonHilight-Blue]]);
    end

    self:AddElement(buttonContainer);
    return buttonContainer;
end;
StatusFrame.AddElement = function(self, element)
    local frame = self['frame'];
    local lastElement = self['elements'][#self['elements']];

    -- Find the last visible element
    while lastElement and not lastElement:IsShown() do
        lastElement = self['elements'][#self['elements'] - 1];
    end

    -- Set default position
    local point, relativeFrame, relativePoint, xOffset, yOffset = "TOPLEFT", frame, "TOPLEFT", self['padding'], -self['padding'];

    -- Position relative to last element if exists
    if lastElement then
        point, relativeFrame, relativePoint, xOffset, yOffset = lastElement:GetPoint();
        xOffset = xOffset + lastElement:GetWidth() + self['padding'];
    end

    -- Set element position and add to list
    element:SetPoint(point, relativeFrame, relativePoint, xOffset, yOffset);
    tinsert(self.elements, element);
end;
StatusFrame.WrapElements = function(self)
    local frame = self['frame'];
    local maxWidth = self['maxWidth'];
    local currentRowWidth, totalHeight = self['padding'], self['padding'] * 2;
    local maxRowWidth = 0;
    local lastY, currentX, offsetX = 0, 0, 0;
    local rowHeight, remainingWidth = 0, maxWidth;
    local hiddenCount = 0;
    local rowElements = {};
    local currentRow = {};

    -- First pass: organize elements into rows
    for index, element in ipairs(self.elements) do
        if element:IsShown() then
            local elementHeight = element:GetHeight();
            local elementWidth = element:GetWidth();

            -- Check if we need to wrap to new row
            if (#currentRow > 0) then
                if (self['column'] or (((remainingWidth - elementWidth) - self['padding']) < self['padding'])) then
                    -- Save current row and start new one
                    table.insert(rowElements, currentRow);
                    currentRow = {};
                    remainingWidth = maxWidth;
                    currentRowWidth = self['padding'];
                end
            end

            -- Add element to current row
            table.insert(currentRow, {
                element = element,
                width = elementWidth,
                height = elementHeight
            });

            remainingWidth = (remainingWidth - elementWidth) - self['padding'];
            currentRowWidth = currentRowWidth + elementWidth + self['padding'];
        end
    end

    -- Add the last row if it has elements
    if #currentRow > 0 then
        table.insert(rowElements, currentRow);
    end

    -- Second pass: position elements with centering
    local yOffset = -self['padding'];
    for rowIndex, row in ipairs(rowElements) do
        local rowWidth = 0;
        local rowMaxHeight = 0;

        -- Calculate total row width and max height
        for _, elementData in ipairs(row) do
            rowWidth = rowWidth + elementData.width;
            if #row > 1 then
                rowWidth = rowWidth + self['padding'];
            end
            rowMaxHeight = max(rowMaxHeight, elementData.height);
        end

        -- Calculate starting X position based on alignment
        local xOffset;
        local firstElementAlign = row[1] and row[1].element['align'] or "center";

        if firstElementAlign == "left" then
            xOffset = self['padding'];
        elseif firstElementAlign == "right" then
            xOffset = maxWidth - rowWidth + self['padding'];
        else
            -- center (default)
            xOffset = (maxWidth - rowWidth) / 2;
            if xOffset < self['padding'] then
                xOffset = self['padding'];
            end
        end

        -- Position each element in the row with vertical centering
        for _, elementData in ipairs(row) do
            -- Calculate vertical offset to center this element within the row
            local elementYOffset = yOffset - ((rowMaxHeight - elementData.height) / 2);
            elementData.element:SetPoint("TOPLEFT", frame, "TOPLEFT", xOffset, elementYOffset);
            xOffset = xOffset + elementData.width + self['padding'];
        end

        -- Update max row width
        maxRowWidth = max(maxRowWidth, rowWidth + (self['padding'] * 2));

        -- Move to next row
        yOffset = yOffset - rowMaxHeight - self['padding'];
        totalHeight = totalHeight + rowMaxHeight + self['padding'];
    end

    return max(maxRowWidth, maxWidth), totalHeight;
end;
StatusFrame.Update = function(self)
    local frame = self['frame'];
    local saved = self['saved'] or self['ui']['saved'];

    -- Update all elements
    for _, element in ipairs(self.elements) do
        if (element['type'] == "string") then
            local raw = saved[element['var']]
            local text = ""
            if type(raw) == "string" then
                text = raw
            elseif raw ~= nil then
                text = tostring(raw)
            end
            -- Truncate text if it would exceed maxWidth
            local availableWidth = self['maxWidth'] and (self['maxWidth'] - (self['padding'] * 2)) or nil
            local charWidth = availableWidth and math.max(1.5, self['fontSize'] * 0.4) or nil
            if availableWidth and ((type(text) == "string") and (string.len(text) > 0)) then
                -- Check if text contains newlines and handle multi-line truncation
                if string.find(text, "\n") then
                    local lines = {};
                    for line in string.gmatch(text .. "\n", "(.-)\n") do
                        -- Process each line individually
                        local maxChars = math.floor(availableWidth / charWidth);

                        -- Strip color codes for length calculation
                        local cleanLine = string.gsub(line, "|c%x%x%x%x%x%x%x%x", "");
                        cleanLine = string.gsub(cleanLine, "|r", "");

                        if string.len(cleanLine) > maxChars then
                            -- Truncate this line
                            local truncated = "";
                            local cleanCount = 0;
                            local i = 1;
                            while i <= string.len(line) and cleanCount < maxChars - 3 do
                                if string.sub(line, i, i + 1) == "|c" then
                                    truncated = truncated .. string.sub(line, i, i + 9);
                                    i = i + 10;
                                elseif string.sub(line, i, i + 1) == "|r" then
                                    truncated = truncated .. "|r";
                                    i = i + 2;
                                else
                                    truncated = truncated .. string.sub(line, i, i);
                                    cleanCount = cleanCount + 1;
                                    i = i + 1;
                                end
                            end
                            line = truncated .. "...";
                        end
                        table.insert(lines, line);
                    end
                    text = table.concat(lines, "\n");
                else
                    -- Single line - original truncation logic
                    local maxChars = math.floor(availableWidth / charWidth);

                    -- Strip color codes for length calculation
                    local cleanText = string.gsub(text, "|c%x%x%x%x%x%x%x%x", "");
                    cleanText = string.gsub(cleanText, "|r", "");

                    if string.len(cleanText) > maxChars then
                        -- Find where to truncate in the original text (with colors)
                        local truncated = "";
                        local cleanCount = 0;
                        local i = 1;
                        while i <= string.len(text) and cleanCount < maxChars - 3 do
                            if string.sub(text, i, i + 1) == "|c" then
                                -- Color code start, include it
                                truncated = truncated .. string.sub(text, i, i + 9);
                                i = i + 10;
                            elseif string.sub(text, i, i + 1) == "|r" then
                                -- Color reset, include it
                                truncated = truncated .. "|r";
                                i = i + 2;
                            else
                                -- Regular character
                                truncated = truncated .. string.sub(text, i, i);
                                cleanCount = cleanCount + 1;
                                i = i + 1;
                            end
                        end
                        text = truncated .. "...";
                    end
                end
            end
            element:SetText(text);
        end
        if element['Update'] then
            element:Update();
        end
    end

    -- Wrap elements and update frame size
    local width, height = self:WrapElements();
    frame:SetHeight(height);
    frame:SetWidth(min(width, self['maxWidth']));
end;
AA['UI'] = GUI;

local function init()
    local white = { 255, 255, 255, 1 }
    local tertiary = { 5, 5, 5, 0 }
    local bg = { 21, 21, 21, 0.80 }
    -- Unified control color used for buttons, checkboxes (unticked), dropdowns, sliders
    -- Control tones
    local control = { 34, 34, 34, 1 }
    local controlHover = { 68, 68, 68, 1 }

    local gui = {
        name = defaultWorkspaceName,
        title = AA.ENGINE_LABEL,
        defaultTab = "Info",
        colors = {
            title = white,
            primary = white,
            accent = white,
            tertiary = tertiary,
            background = bg,
            control = control,
            controlHover = controlHover,
            -- Configurable button palette (defaults to legacy purple/blue scheme)
            button = { 38, 38, 89, 1 }, -- ~0.15, 0.15, 0.35
            buttonHover = { 51, 51, 115, 1 }, -- ~0.20, 0.20, 0.45
            buttonText = { 179, 179, 255, 1 }, -- ~0.70, 0.70, 1.00
            elMod = 0.6,
            elAlpha = 0.9,
        },
        el_padding_right = 20,
        scale = 1.2,
        width = 400,
        height = 300,
        shadows = {
            primary = { 0, 0, 0, 0.25, 1.25, -1.25 },
        },
        sections = {},
    }

    local guiConfig = AA.getConfig("gui")
    gui.saved = guiConfig

    if gui.colors and not gui.colors_adjusted then
        for key, colorVal in pairs(gui.colors) do
            gui.colors[key] = normalizeColors(colorVal)
        end
        gui.colors_adjusted = true
    end

    gui.cmd = AA.Command()
    setmetatable(gui, GUI)

    gui.tab = { ui = gui }
    gui.tab.__index = gui.tab
    setmetatable(gui.tab, Element)

    AA.gui = gui
    AA.UI = gui
    AA.settings = gui.saved  -- Full saved data is now in settings
    AA.cmd = gui.cmd

    -- global_lists lives at top-level config, redirect access through AA.settings
    local globalListsConfig = AA.getConfig("global_lists")

    local settingsMetatable = getmetatable(AA.settings) or {}
    local originalIndex = settingsMetatable.__index

    settingsMetatable.__index = function(t, key)
        if key == "global_lists" then
            return globalListsConfig
        elseif type(originalIndex) == "function" then
            return originalIndex(t, key)
        elseif type(originalIndex) == "table" then
            return originalIndex[key]
        end
    end

    settingsMetatable.__newindex = function(t, key, value)
        if key == "global_lists" then
            return
        end
        rawset(t, key, value)
    end

    setmetatable(AA.settings, settingsMetatable)

    AA.gui:Render()
    AA.workspace = AA.UI:New(defaultWorkspaceName)
    AA.saved = AA.settings[defaultWorkspaceKey]  -- AA.saved now points to AA workspace

    AA.UpdateSlashAliases()
    AA.ScanMacros()

    if AA.gui.workspaces and #AA.gui.workspaces > 0 then
        AA.gui:RenderWorkspaceBar()
    end
end

init()
