-- PORTED TO AA -- aa/ported/cmds/inspector.lua
-- Engine port, 2026-08-05 (owner directive: port the whole engine into AA).
--
-- Was the vendor's cmds_inspector.lua.
--
-- The second vararg is the engine table.
--
-- NOT part of the original engine port (2026-08-04) -- these three were the only
-- DEV modules left behind. Loaded at the position the vendor's own manifest puts them
-- in: inspector after cmds/help, profiler and project-profiler before
-- cmds/skill-capped. Order is load bearing; the id_* port broke 42 modules by
-- moving files within the sequence.
--
-- DEV-GATED AT RUNTIME by `AA.__dev`, exactly as in the engine. With that false
-- the slash commands refuse and nothing here has any effect.


local unlocker, AA = ...

-- Hot globals: bind once to avoid repeated global table lookups in the refresh loop.
local type = type
local tonumber = tonumber
local tostring = tostring
local select = select
local pcall = pcall
local ipairs = ipairs
local pairs = pairs
local unpack = unpack
local setmetatable = setmetatable
local loadstring = loadstring
local getfenv = getfenv
local setfenv = setfenv

local math = math
local string = string
local table = table

local CreateFrame = CreateFrame
local GetTime = GetTime
local GetCurrentKeyBoardFocus = GetCurrentKeyBoardFocus
local IsShiftKeyDown = IsShiftKeyDown
local UIParent = UIParent
local WorldFrame = WorldFrame
local BackdropTemplateMixin = BackdropTemplateMixin
local Mixin = Mixin
local After = AA.After

local InspectorFrame = {}
InspectorFrame.__index = InspectorFrame

local font = AA._font
local guiWidgets = AA.guiWidgets

local entryRuntime = setmetatable({}, { __mode = "k" })
local spellCache = {}
local moduleEnv = getfenv(1)
local worldHooked = false
local inspectorFrameInstance

local function truncateString(value, maxLen)
    if #value <= maxLen then
        return value
    end

    if maxLen <= 3 then
        return value:sub(1, maxLen)
    end

    return value:sub(1, maxLen - 3) .. "..."
end

local function escapeString(s)
    s = s:gsub("\\", "\\\\")
    s = s:gsub("\n", "\\n")
    s = s:gsub("\r", "\\r")
    s = s:gsub("\t", "\\t")
    s = s:gsub("\"", "\\\"")
    return s
end

local function formatScalarForDump(value, maxLen)
    maxLen = maxLen or 200
    local valueType = type(value)
    if valueType == "string" then
        return "\"" .. truncateString(escapeString(value), maxLen) .. "\""
    end

    if valueType == "number" or valueType == "boolean" or valueType == "nil" then
        return tostring(value)
    end

    return truncateString(tostring(value), maxLen)
end

local function formatKeyForDump(key)
    if type(key) == "string" and key:match("^[%a_][%w_]*$") then
        return key
    end

    return "[" .. formatScalarForDump(key, 60) .. "]"
end

local function dumpValueToLines(value, opts)
    opts = opts or {}
    local maxDepth = type(opts.maxDepth) == "number" and opts.maxDepth or 4
    local maxItems = type(opts.maxItems) == "number" and opts.maxItems or 50
    local maxLines = type(opts.maxLines) == "number" and opts.maxLines or 80
    local maxChars = type(opts.maxChars) == "number" and opts.maxChars or 6000

    local lines = {}
    local chars = 0
    local truncated = false
    local visited = {}

    local function addLine(line)
        if #lines >= maxLines then
            truncated = true
            return false
        end

        chars = chars + #line + 1
        if chars > maxChars then
            truncated = true
            return false
        end

        table.insert(lines, line)
        return true
    end

    local function walk(v, depth, prefix)
        local vType = type(v)
        if vType ~= "table" then
            return addLine(prefix .. formatScalarForDump(v))
        end

        if visited[v] then
            return addLine(prefix .. "<cycle>")
        end

        if depth >= maxDepth then
            return addLine(prefix .. "{...}")
        end

        visited[v] = true
        if not addLine(prefix .. "{") then
            visited[v] = nil
            return false
        end

        local count = 0
        local indent = string.rep("  ", depth + 1)
        for k, child in pairs(v) do
            count = count + 1
            if count > maxItems then
                addLine(indent .. "... (truncated)")
                break
            end

            local keyText = formatKeyForDump(k)
            local childPrefix = indent .. keyText .. " = "
            if not walk(child, depth + 1, childPrefix) then
                break
            end
        end

        visited[v] = nil
        return addLine(string.rep("  ", depth) .. "}")
    end

    walk(value, 0, "")
    if truncated then
        if #lines < maxLines then
            table.insert(lines, "...")
        end
    end

    return lines
end

local function trim(s)
    return s:match("^%s*(.-)%s*$")
end

local function normalizeExpression(expr)
    if type(expr) ~= "string" then
        return ""
    end

    expr = trim(expr)
    if expr == "" then
        return ""
    end

    local lower = expr:lower()
    if lower:match("^return%s") then
        expr = trim(expr:sub(7))
    end

    if expr:find("[\r\n]") then
        local lines = {}
        for line in string.gmatch(expr, "[^\r\n]+") do
            local trimmed = trim(line)
            if trimmed ~= "" and not trimmed:match("^%-%-") then
                table.insert(lines, trimmed)
            end
        end
        return table.concat(lines, "\n")
    end

    return expr
end

local function getInspectorConfig()
    local config = AA.getConfig("inspector")
    if type(config.entries) ~= "table" then
        if type(config.expressions) == "table" then
            local entries = {}
            for _, expr in ipairs(config.expressions) do
                if type(expr) == "string" and expr ~= "" then
                    table.insert(entries, { expr = expr, enabled = true })
                end
            end
            config.entries = entries
            config.expressions = nil
        else
            config.entries = {}
        end
    end

    return config
end

local function spellHelper(id)
    local numeric = tonumber(id)
    if not numeric then
        return nil
    end

    local cached = spellCache[numeric]
    if cached then
        return cached
    end

    local spellObj = AA.Spell(numeric, { cache = true })
    spellCache[numeric] = spellObj
    return spellObj
end

local function buildEnv()
    local env = {
        -- THE ONE BEHAVIOURAL DEVIATION IN aa/ported/, and it is here.
        --
        -- This is a table KEY, not the local: it is the name a developer types
        -- into the inspector's expression box. Renaming the local alone would
        -- have left the box answering to the vendor's name while every other
        -- file in the tree said AA, so the key moved with it. Measured: with
        -- this key put back, the file's stripped bytecode is byte-identical to
        -- the pre-rename original -- so this line is the whole of the change.
        AA = AA,
        player = AA.player,
        target = AA.target,
        focus = AA.focus,
        mouseover = AA.mouseover,
        pet = AA.pet,
        spell = spellHelper,
    }

    if AA.bestHealingTarget then
        env.bestHealingTarget = AA.bestHealingTarget
    end

    if AA.enemyHealer then
        env.enemyHealer = AA.enemyHealer
    end

    return setmetatable(env, {
        __index = function(_, key)
            local value = moduleEnv[key]
            if value ~= nil then
                return value
            end
            return AA[key]
        end
    })
end

local function compileExpression(expr)
    -- Multiline: each non-empty line is treated as an expression, and we return one value per line.
    -- This keeps the behavior simple and REPL-like:
    --   `a\nb` => `return (a), (b)`
    if expr:find("[\r\n]") then
        local parts = {}
        local lineNo = 0
        for line in string.gmatch(expr, "[^\r\n]+") do
            lineNo = lineNo + 1
            local trimmed = trim(line)
            if trimmed ~= "" and not trimmed:match("^%-%-") then
                local ok, lineErr = loadstring("return " .. trimmed)
                if not ok then
                    return nil, ("line %d: %s"):format(lineNo, tostring(lineErr))
                end
                table.insert(parts, "(" .. trimmed .. ")")
            end
        end

        if #parts == 0 then
            return loadstring("return nil")
        end

        return loadstring("return " .. table.concat(parts, ", "))
    end

    local chunk, err = loadstring("return " .. expr)
    if chunk then
        return chunk
    end

    local chunk2, err2 = loadstring(expr)
    if chunk2 then
        return chunk2
    end

    return nil, err2 or err
end

local function getRuntime(entry)
    local runtime = entryRuntime[entry]
    if runtime and runtime.expr == entry.expr then
        return runtime
    end

    runtime = { expr = entry.expr }
    local chunk, err = compileExpression(entry.expr)
    runtime.chunk = chunk
    runtime.compileError = err
    entryRuntime[entry] = runtime
    return runtime
end

local function formatValue(value)
    local valueType = type(value)
    if valueType == "nil" then
        return "nil", 0.85, 0.35, 0.35
    end

    if valueType == "boolean" then
        if value then
            return "true", 0.2, 0.8, 0.2
        end
        return "false", 0.9, 0.3, 0.3
    end

    if valueType == "number" then
        if value == math.huge or value == -math.huge or value ~= value then
            return tostring(value), 0.9, 0.6, 0.2
        end

        if math.floor(value) == value then
            return tostring(value), 0.9, 0.9, 0.9
        end

        return string.format("%.2f", value), 0.9, 0.9, 0.9
    end

    if valueType == "string" then
        return truncateString(value, 80), 0.7, 0.9, 1
    end

    if valueType == "table" then
        return "table", 0.75, 0.75, 0.75
    end

    return truncateString(tostring(value), 80), 0.8, 0.8, 0.8
end

local function formatValuesInline(values)
    local count = values.n or #values
    if count == 0 then
        return "nil", 0.85, 0.35, 0.35
    end

    if count == 1 then
        return formatValue(values[1])
    end

    local parts = {}
    for i = 1, count do
        parts[i] = (select(1, formatValue(values[i])))
    end

    return truncateString(table.concat(parts, ", "), 120), 0.9, 0.9, 0.9
end

local function formatValuesForRow(values)
    local count = values.n or #values
    if count == 0 then
        return "nil", 0.85, 0.35, 0.35
    end

    if count == 1 then
        return formatValue(values[1])
    end

    local parts = {}
    local maxLines = 6
    local limit = math.min(count, maxLines)
    for i = 1, limit do
        parts[i] = (select(1, formatValue(values[i])))
    end
    if count > maxLines then
        table.insert(parts, "...")
    end

    return table.concat(parts, "\n"), 0.9, 0.9, 0.9
end

local function valuesHaveTable(values)
    local count = values and (values.n or #values) or 0
    for i = 1, count do
        if type(values[i]) == "table" then
            return true
        end
    end
    return false
end

local function packReturns(...)
    return { n = select("#", ...), ... }
end

local function invokePacked(chunk)
    return packReturns(chunk())
end

local function evaluateChunk(chunk)
    local env = buildEnv()
    setfenv(chunk, env)
    local ok, packedOrErr = pcall(invokePacked, chunk)
    if not ok then
        return false, packedOrErr
    end

    return true, packedOrErr
end

local function createCheckbox(ui, parent, onToggle)
    return guiWidgets.CreateCheckbox(ui, parent, onToggle)
end

local function createTextButton(ui, parent, label, width, height, textColor)
    return guiWidgets.CreateTextButton(ui, parent, label, width, height, textColor)
end

local function updatePlaceholder(editBox, placeholder)
    local text = editBox:GetText() or ""
    if text == "" and not editBox:HasFocus() then
        placeholder:Show()
    else
        placeholder:Hide()
    end
end

function InspectorFrame:ClearInputFocus()
    if GetCurrentKeyBoardFocus then
        local focus = GetCurrentKeyBoardFocus()
        if focus and focus.ClearFocus then
            focus:ClearFocus()
            return
        end
    end

    if self.editBox then
        self.editBox:ClearFocus()
    end
end

local function buildViewerText(entry, runtime)
    local lines = { entry.expr, "" }

    local values = runtime.lastValues
    if not values then
        table.insert(lines, runtime.lastText or "nil")
        return table.concat(lines, "\n")
    end

    local count = values.n or #values
    if count == 0 then
        table.insert(lines, "nil")
        return table.concat(lines, "\n")
    end

    for i = 1, count do
        local value = values[i]
        if type(value) == "table" then
            table.insert(lines, "[" .. tostring(i) .. "] table")
            local dumpLines = dumpValueToLines(value, { maxDepth = 6, maxItems = 200, maxLines = 250, maxChars = 20000 })
            for _, line in ipairs(dumpLines) do
                table.insert(lines, "  " .. line)
            end
        else
            table.insert(lines, "[" .. tostring(i) .. "] " .. formatScalarForDump(value, 1000))
        end

        if i < count then
            table.insert(lines, "")
        end
    end

    return table.concat(lines, "\n")
end

function InspectorFrame:AcquireViewer()
    self.viewerPool = self.viewerPool or {}
    local viewer = table.remove(self.viewerPool)
    if viewer then
        viewer.entry = nil
        viewer.nextUpdate = nil
        viewer._relayoutPending = false
        return viewer, false
    end

    return self:CreateViewer(), true
end

function InspectorFrame:ReleaseViewer(viewer)
    if not viewer then
        return
    end

    local entry = viewer.entry
    if entry and self.viewerByEntry and self.viewerByEntry[entry] == viewer then
        self.viewerByEntry[entry] = nil
    end

    viewer.entry = nil
    viewer.nextUpdate = nil

    if viewer.frame then
        viewer.frame:Hide()
    end

    if self.activeViewers then
        for i = #self.activeViewers, 1, -1 do
            if self.activeViewers[i] == viewer then
                table.remove(self.activeViewers, i)
                break
            end
        end
    end

    self.viewerPool = self.viewerPool or {}
    table.insert(self.viewerPool, viewer)

    self:UpdateTickerState()
end

function InspectorFrame:CreateViewer()
    self.viewerSeq = (self.viewerSeq or 0) + 1
    local frameId = self.viewerSeq

    local ui = self.ui
    local frame = CreateFrame("Frame", nil, UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    frame:SetSize(320, 210)
    frame:SetPoint("CENTER")
    frame:SetFrameStrata("HIGH")
    frame:SetFrameLevel((self.frame and self.frame:GetFrameLevel() or 900) + 80)
    frame:SetMovable(true)
    frame:SetResizable(true)
    if frame.SetResizeBounds then
        frame:SetResizeBounds(120, 80, 1600, 1400)
    elseif frame.SetMinResize then
        frame:SetMinResize(120, 80)
    end
    frame:EnableMouse(true)
    frame:Hide()

    if BackdropTemplateMixin then
        Mixin(frame, BackdropTemplateMixin)
    end
    frame:SetBackdrop(ui.backdrops.main)
    local bgR, bgG, bgB, bgA = unpack(ui.colors.background)
    frame:SetBackdropColor(bgR, bgG, bgB, bgA)
    frame:SetBackdropBorderColor(bgR, bgG, bgB, bgA)

    local title = frame:CreateFontString(nil, "OVERLAY")
    title:SetFont(font, 12, "")
    title:SetPoint("CENTER", frame, "TOP", 0, -14)
    title:SetText("Value")
    title:SetTextColor(1, 1, 1, 1)

    local viewer
    local closeBtn = guiWidgets.CreateWindowCloseButton(frame, function()
        self:ReleaseViewer(viewer)
    end)
    closeBtn:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -4, -4)

    local function stopMoving()
        frame:StopMovingOrSizing()
        self:SaveViewerLayout(frame)
        AA.SaveConfig()
    end

    local dragHandle = CreateFrame("Frame", nil, frame)
    dragHandle:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    dragHandle:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -26, 0)
    dragHandle:SetHeight(32)
    dragHandle:EnableMouse(true)
    dragHandle:SetFrameLevel(frame:GetFrameLevel() + 20)
    dragHandle:RegisterForDrag("LeftButton")
    dragHandle:SetScript("OnDragStart", function()
        self:ClearInputFocus()
        frame:StartMoving()
    end)
    dragHandle:SetScript("OnDragStop", stopMoving)

    local resizeGrip = CreateFrame("Button", nil, frame)
    resizeGrip:SetSize(16, 16)
    resizeGrip:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -2, 2)
    resizeGrip:EnableMouse(true)
    resizeGrip:SetFrameLevel(frame:GetFrameLevel() + 40)
    resizeGrip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    resizeGrip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    resizeGrip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
    resizeGrip:SetScript("OnMouseDown", function()
        self:ClearInputFocus()
        frame:StartSizing("BOTTOMRIGHT")
    end)
    resizeGrip:SetScript("OnMouseUp", function()
        stopMoving()
    end)

    self:ApplySavedViewerLayout(frame)

    local container = CreateFrame("Frame", nil, frame)
    container:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, -32)
    container:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -10, 10)
    container:EnableMouse(true)
    container:SetScript("OnMouseDown", function()
        self:ClearInputFocus()
    end)

    local scrollFrame = CreateFrame("ScrollFrame", nil, container)
    scrollFrame:SetPoint("TOPLEFT")
    scrollFrame:SetPoint("BOTTOMRIGHT")
    scrollFrame:EnableMouseWheel(true)

    local scrollContent = CreateFrame("Frame", nil, scrollFrame)
    scrollContent:SetHeight(1)
    scrollFrame:SetScrollChild(scrollContent)

    local text = scrollContent:CreateFontString(nil, "OVERLAY")
    text:SetFont(font, 10, "")
    text:SetJustifyH("LEFT")
    text:SetTextColor(0.85, 0.85, 0.85, 1)
    text:SetPoint("TOPLEFT", scrollContent, "TOPLEFT", 0, 0)
    text:SetPoint("TOPRIGHT", scrollContent, "TOPRIGHT", 0, 0)
    text:SetWordWrap(true)
    text:SetText("")

    local scrollbar = CreateFrame("Slider", nil, container)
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
    guiWidgets.StyleScrollbar(ui, scrollbar, { thumbWidth = 2, scrollbarWidth = 3, borderAlpha = 0.6 })
    local thumb = scrollbar:GetThumbTexture()
    scrollbar:SetMinMaxValues(0, 0)
    scrollbar:SetValue(0)
    scrollbar:SetValueStep(20)
    scrollbar:EnableMouse(true)
    scrollbar:Enable()
    scrollbar:Hide()

    viewer = {
        id = frameId,
        frame = frame,
        title = title,
        container = container,
        scrollFrame = scrollFrame,
        scrollContent = scrollContent,
        scrollbar = scrollbar,
        thumb = thumb,
        text = text,
        entry = nil,
    }

    function viewer:Relayout()
        local containerWidth = viewer.container:GetWidth()
        if not containerWidth or containerWidth <= 0 then
            containerWidth = viewer.frame:GetWidth() - 20
            if not containerWidth or containerWidth <= 0 then
                containerWidth = 300
            end
        end

        local width = containerWidth - 10
        viewer.scrollContent:SetWidth(width)
        viewer.text:SetWidth(width)

        if viewer._relayoutPending then
            return
        end
        viewer._relayoutPending = true

        After(0.01, function()
            viewer._relayoutPending = false
            if not viewer.frame:IsShown() then
                return
            end
            local height = viewer.text:GetStringHeight()
            viewer.scrollContent:SetHeight(math.max(1, height + 4))
            viewer:UpdateScroll()
        end)
    end

    function viewer:UpdateScroll()
        local contentHeight = viewer.scrollContent:GetHeight()
        local containerHeight = viewer.container:GetHeight()
        if contentHeight > containerHeight then
            viewer.scrollbar:Show()
            local maxScroll = contentHeight - containerHeight
            viewer.scrollbar:SetMinMaxValues(0, maxScroll)
            local thumbHeight = math.max(20, (containerHeight / contentHeight) * containerHeight)
            if viewer.scrollbar.Thumb then
                viewer.scrollbar.Thumb:SetHeight(thumbHeight)
            elseif viewer.thumb then
                viewer.thumb:SetHeight(thumbHeight)
            end
        else
            viewer.scrollbar:Hide()
            viewer.scrollbar:SetValue(0)
            viewer.scrollFrame:SetVerticalScroll(0)
        end
    end

    scrollFrame:SetScript("OnMouseWheel", function(_, delta)
        local sb = viewer.scrollbar
        if sb:IsShown() then
            local current = sb:GetValue()
            local min, max = sb:GetMinMaxValues()
            local new = math.min(math.max(min, current - (delta * 30)), max)
            sb:SetValue(new)
        end
    end)
    scrollbar:SetScript("OnValueChanged", function(_, value)
        viewer.scrollFrame:SetVerticalScroll(value)
    end)

    frame:SetScript("OnShow", function()
        After(0.05, function()
            if frame:IsShown() then
                viewer:Relayout()
            end
        end)
    end)

    frame:SetScript("OnSizeChanged", function()
        if viewer.frame:IsShown() then
            viewer:Relayout()
        end
    end)

    return viewer
end

function InspectorFrame:OpenViewer(entry)
    local runtime = getRuntime(entry)
    if runtime.chunk then
        local ok, valuesOrErr = evaluateChunk(runtime.chunk)
        if ok then
            runtime.lastValues = valuesOrErr
            runtime.lastText = (select(1, formatValuesInline(valuesOrErr)))
            runtime.hasTable = valuesHaveTable(valuesOrErr)
        else
            runtime.lastValues = nil
            runtime.lastText = "error: " .. tostring(valuesOrErr)
            runtime.hasTable = false
        end
    else
        runtime.lastValues = nil
        runtime.lastText = "compile: " .. tostring(runtime.compileError)
        runtime.hasTable = false
    end

    if not runtime.hasTable then
        local viewer = self.viewerByEntry and self.viewerByEntry[entry]
        if viewer then
            self:ReleaseViewer(viewer)
        end
        return
    end

    self.viewerByEntry = self.viewerByEntry or {}
    self.activeViewers = self.activeViewers or {}

    local viewer_2 = self.viewerByEntry[entry]
    local created = false
    if not viewer_2 then
        local isNew
        viewer_2, isNew = self:AcquireViewer()
        self.viewerByEntry[entry] = viewer_2
        table.insert(self.activeViewers, viewer_2)
        created = isNew
    end

    if created and #self.activeViewers > 1 then
        local offsetIndex = #self.activeViewers - 1
        local point, relativeTo, relativePoint, xOffset, yOffset = viewer_2.frame:GetPoint()
        viewer_2.frame:ClearAllPoints()
        viewer_2.frame:SetPoint(point, relativeTo or UIParent, relativePoint or point, (xOffset or 0) + offsetIndex * 18, (yOffset or 0) - offsetIndex * 18)
    end

    viewer_2.entry = entry
    viewer_2.nextUpdate = nil
    viewer_2.title:SetText(truncateString(entry.expr, 70))
    viewer_2.text:SetText(buildViewerText(entry, runtime))
    viewer_2.frame:Show()
    viewer_2.frame:Raise()
    viewer_2:Relayout()

    self:UpdateTickerState()
end

function InspectorFrame:UpdateViewerInstance(viewer)
    if GetTime then
        local now = GetTime()
        if viewer.nextUpdate and now < viewer.nextUpdate then
            return
        end
        viewer.nextUpdate = now + 0.10
    end

    local entry = viewer.entry
    if not entry then
        self:ReleaseViewer(viewer)
        return
    end

    local runtime = getRuntime(entry)

    -- Keep the viewer live even for disabled rows, and when the inspector window is closed.
    if entry.enabled == false or not (self.frame and self.frame:IsShown()) then
        if runtime.chunk then
            local ok, valuesOrErr = evaluateChunk(runtime.chunk)
            if ok then
                runtime.lastValues = valuesOrErr
                runtime.lastText = (select(1, formatValuesInline(valuesOrErr)))
                runtime.hasTable = valuesHaveTable(valuesOrErr)
            else
                runtime.lastValues = nil
                runtime.lastText = "error: " .. tostring(valuesOrErr)
                runtime.hasTable = false
            end
        else
            runtime.lastValues = nil
            runtime.lastText = "compile: " .. tostring(runtime.compileError)
            runtime.hasTable = false
        end
    end

    if not runtime.hasTable then
        self:ReleaseViewer(viewer)
        return
    end

    viewer.title:SetText(truncateString(entry.expr, 70))
    viewer.text:SetText(buildViewerText(entry, runtime))
    viewer:Relayout()
end

function InspectorFrame:UpdateViewers()
    local viewers = self.activeViewers
    if not viewers or #viewers == 0 then
        return
    end

    for i = #viewers, 1, -1 do
        local viewer = viewers[i]
        if not viewer or not viewer.entry or not viewer.frame or not viewer.frame:IsShown() then
            self:ReleaseViewer(viewer)
        else
            self:UpdateViewerInstance(viewer)
        end
    end
end

function InspectorFrame:SavePosition()
    local config = getInspectorConfig()
    local point, relativeTo, relativePoint, xOffset, yOffset = self.frame:GetPoint()
    local relativeName = relativeTo and relativeTo:GetName() or "UIParent"
    config.position = { point, relativeName, relativePoint, xOffset, yOffset }
end

function InspectorFrame:SaveSize()
    local config = getInspectorConfig()
    config.size = { self.frame:GetWidth(), self.frame:GetHeight() }
end

function InspectorFrame:StopMovingAndSave()
    self.frame:StopMovingOrSizing()
    self:SavePosition()
    self:SaveSize()
    AA.SaveConfig()
end

function InspectorFrame:ApplySavedPosition()
    local config = getInspectorConfig()
    local position = config.position
    if type(position) ~= "table" then
        return
    end

    local relativeFrame = UIParent
    if type(position[2]) == "string" then
        relativeFrame = getfenv(1)[position[2]] or UIParent
    end

    self.frame:ClearAllPoints()
    self.frame:SetPoint(position[1], relativeFrame, position[3], position[4], position[5])
end

function InspectorFrame:ApplySavedSize()
    local config = getInspectorConfig()
    local size = config.size
    if type(size) ~= "table" then
        return
    end

    local w = tonumber(size[1])
    local h = tonumber(size[2])
    if not w or not h or w <= 0 or h <= 0 then
        return
    end

    local minW, minH = 280, 200
    self.frame:SetSize(math.max(minW, w), math.max(minH, h))
end

function InspectorFrame:SaveViewerLayout(frame)
    local config = getInspectorConfig()
    local point, relativeTo, relativePoint, xOffset, yOffset = frame:GetPoint()
    local relativeName = relativeTo and relativeTo:GetName() or "UIParent"
    config.viewerPosition = { point, relativeName, relativePoint, xOffset, yOffset }
    config.viewerSize = { frame:GetWidth(), frame:GetHeight() }
end

function InspectorFrame:ApplySavedViewerLayout(frame)
    local config = getInspectorConfig()
    local position = config.viewerPosition
    if type(position) == "table" then
        local relativeFrame = UIParent
        if type(position[2]) == "string" then
            relativeFrame = getfenv(1)[position[2]] or UIParent
        end

        frame:ClearAllPoints()
        frame:SetPoint(position[1], relativeFrame, position[3], position[4], position[5])
    end

    local size = config.viewerSize
    if type(size) == "table" then
        local w = tonumber(size[1])
        local h = tonumber(size[2])
        if w and h and w > 0 and h > 0 then
            local minW, minH = 120, 80
            frame:SetSize(math.max(minW, w), math.max(minH, h))
        end
    end
end

function InspectorFrame:HasExpression(expr)
    local config = getInspectorConfig()
    for _, entry in ipairs(config.entries) do
        if entry.expr == expr then
            return true
        end
    end
    return false
end

function InspectorFrame:AddEntry(expr)
    local normalized = normalizeExpression(expr)
    if normalized == "" then
        return false, "Expression is empty"
    end

    if self:HasExpression(normalized) then
        return false, "Expression already added"
    end

    local chunk, compileErr = compileExpression(normalized)
    if not chunk then
        return false, compileErr
    end

    local config = getInspectorConfig()
    local entry = { expr = normalized, enabled = false }
    table.insert(config.entries, entry)
    entryRuntime[entry] = { expr = normalized, chunk = chunk }
    return true
end

function InspectorFrame:RemoveEntry(entry)
    local config = getInspectorConfig()
    for i, existing in ipairs(config.entries) do
        if existing == entry then
            table.remove(config.entries, i)
            break
        end
    end

    entryRuntime[entry] = nil

    local viewer = self.viewerByEntry and self.viewerByEntry[entry]
    if viewer then
        self:ReleaseViewer(viewer)
    end
end

function InspectorFrame:EditEntry(entry)
    local expr = entry.expr
    self:RemoveEntry(entry)
    self:RefreshRows()
    AA.SaveConfig()
    self.editBox:SetText(expr)
    self.editBox:SetFocus()
    self.setStatus("editing", 0.7, 0.8, 1)
end

function InspectorFrame:UpdateRowAction(row, runtime)
    if not row or not row.actionBtn then
        return
    end

    local entry = row.entry
    local hasTable = runtime and runtime.hasTable
    local show = (entry and entry.enabled == false) or hasTable
    if show then
        row.actionBtn:Show()
    else
        row.actionBtn:Hide()
    end

    if hasTable then
        row.actionBtn.text:SetText("view")
    else
        row.actionBtn.text:SetText("run")
    end
end

function InspectorFrame:EvaluateEntry(entry, row, force)
    local runtime = getRuntime(entry)

    if entry.enabled == false and not force then
        if runtime.lastText then
            row.resultText:SetText(runtime.lastText)
            row.resultText:SetTextColor(0.6, 0.6, 0.6, 1)
        else
            row.resultText:SetText("disabled")
            row.resultText:SetTextColor(0.6, 0.6, 0.6, 1)
        end

        self:UpdateRowAction(row, runtime)
        return self:UpdateRowHeight(row)
    end

    if not runtime.chunk then
        local text = "compile: " .. tostring(runtime.compileError)
        runtime.lastText = text
        runtime.lastValues = nil
        runtime.hasTable = false
        row.resultText:SetText(text)
        row.resultText:SetTextColor(0.9, 0.3, 0.3, 1)
        self:UpdateRowAction(row, runtime)
        return self:UpdateRowHeight(row)
    end

    local ok, valuesOrErr = evaluateChunk(runtime.chunk)
    if not ok then
        local text = "error: " .. tostring(valuesOrErr)
        runtime.lastText = text
        runtime.lastValues = nil
        runtime.hasTable = false
        row.resultText:SetText(text)
        row.resultText:SetTextColor(0.9, 0.3, 0.3, 1)
        self:UpdateRowAction(row, runtime)
        return self:UpdateRowHeight(row)
    end

    runtime.lastValues = valuesOrErr
    runtime.hasTable = valuesHaveTable(valuesOrErr)
    local text_2, r, g, b = formatValuesForRow(valuesOrErr)
    runtime.lastText = text_2
    row.resultText:SetText(text_2)
    row.resultText:SetTextColor(r, g, b, 1)
    self:UpdateRowAction(row, runtime)
    return self:UpdateRowHeight(row)
end

function InspectorFrame:RefreshValues(forceAll)
    local needsLayout = false
    for _, row in ipairs(self.rows) do
        if self:EvaluateEntry(row.entry, row, forceAll) then
            needsLayout = true
        end
    end

    if needsLayout then
        self:UpdateRowPositions()
    end
end

function InspectorFrame:LayoutRow(row, width)
    local spacing = 6
    local padding = 6
    local textPaddingY = 4
    local checkboxWidth = 12
    local actionWidth = 34
    local editWidth = 28
    local deleteWidth = 16

    local fixedCols = checkboxWidth + actionWidth + editWidth + deleteWidth
    local exprMin = 80
    local resultMin = 60

    local usableWithResult = width - (padding * 2) - fixedCols - (spacing * 5)
    local showResult = usableWithResult >= (exprMin + resultMin)

    local exprWidth, resultWidth
    if showResult then
        local usable = math.max(0, usableWithResult)
        exprWidth = math.floor(usable * 0.55)
        resultWidth = usable - exprWidth

        if exprWidth < exprMin then
            exprWidth = exprMin
            resultWidth = usable - exprWidth
        end
        if resultWidth < resultMin then
            resultWidth = resultMin
            exprWidth = usable - resultWidth
        end
    else
        local usable = width - (padding * 2) - fixedCols - (spacing * 4)
        exprWidth = math.max(0, usable)
        resultWidth = 0
    end

    local x = padding
    row.checkbox:ClearAllPoints()
    row.checkbox:SetPoint("LEFT", row.frame, "LEFT", x, 0)
    x = x + checkboxWidth + spacing

    row.exprText:ClearAllPoints()
    row.exprText:SetPoint("TOPLEFT", row.frame, "TOPLEFT", x, -textPaddingY)
    row.exprText:SetPoint("BOTTOMLEFT", row.frame, "BOTTOMLEFT", x, textPaddingY)
    row.exprText:SetWidth(exprWidth)
    if row.exprText.SetJustifyV then
        local text = row.exprText:GetText()
        if type(text) == "string" and text:find("\n", 1, true) then
            row.exprText:SetJustifyV("TOP")
        else
            local _, fontSize = row.exprText:GetFont()
            local stringH = row.exprText:GetStringHeight() or 0
            if fontSize and stringH > (fontSize * 1.35) then
                row.exprText:SetJustifyV("TOP")
            else
                row.exprText:SetJustifyV("MIDDLE")
            end
        end
    end
    x = x + exprWidth + spacing

    if showResult then
        row.resultText:Show()
        row.resultText:ClearAllPoints()
        row.resultText:SetPoint("TOPLEFT", row.frame, "TOPLEFT", x, -textPaddingY)
        row.resultText:SetPoint("BOTTOMLEFT", row.frame, "BOTTOMLEFT", x, textPaddingY)
        row.resultText:SetWidth(resultWidth)
        if row.resultText.SetJustifyV then
            local text = row.resultText:GetText()
            if type(text) == "string" and text:find("\n", 1, true) then
                row.resultText:SetJustifyV("TOP")
            else
                local _, fontSize = row.resultText:GetFont()
                local stringH = row.resultText:GetStringHeight() or 0
                if fontSize and stringH > (fontSize * 1.35) then
                    row.resultText:SetJustifyV("TOP")
                else
                    row.resultText:SetJustifyV("MIDDLE")
                end
            end
        end
        x = x + resultWidth + spacing
    else
        row.resultText:Hide()
    end

    row.actionBtn:ClearAllPoints()
    row.actionBtn:SetPoint("LEFT", row.frame, "LEFT", x, 0)
    x = x + actionWidth + spacing

    row.editBtn:ClearAllPoints()
    row.editBtn:SetPoint("LEFT", row.frame, "LEFT", x, 0)
    x = x + editWidth + spacing

    row.deleteBtn:ClearAllPoints()
    row.deleteBtn:SetPoint("LEFT", row.frame, "LEFT", x, 0)
end

function InspectorFrame:ComputeRowHeight(row)
    local minHeight = 22
    local paddingY = 4

    local exprH = row.exprText and row.exprText:GetStringHeight() or 0
    local resultH = (row.resultText and row.resultText:IsShown() and row.resultText:GetStringHeight()) or 0
    local textH = math.max(exprH or 0, resultH or 0)

    local controlH = 0
    if row.checkbox and row.checkbox.GetHeight then
        controlH = math.max(controlH, row.checkbox:GetHeight() or 0)
    end
    if row.actionBtn and row.actionBtn.GetHeight and row.actionBtn:IsShown() then
        controlH = math.max(controlH, row.actionBtn:GetHeight() or 0)
    end
    if row.deleteBtn and row.deleteBtn.GetHeight then
        controlH = math.max(controlH, row.deleteBtn:GetHeight() or 0)
    end

    return math.max(minHeight, math.ceil(math.max(textH, controlH) + (paddingY * 2)))
end

function InspectorFrame:UpdateRowHeight(row)
    local height = self:ComputeRowHeight(row)
    if row._height == height then
        return false
    end

    row._height = height
    row.frame:SetHeight(height)
    return true
end

function InspectorFrame:UpdateRowPositions()
    if not self.rows or not self.scrollContent then
        return
    end

    local yOffset = 0
    local rowSpacing = 4
    for _, row in ipairs(self.rows) do
        row.frame:ClearAllPoints()
        row.frame:SetPoint("TOPLEFT", self.scrollContent, "TOPLEFT", 0, -yOffset)
        row.frame:SetPoint("TOPRIGHT", self.scrollContent, "TOPRIGHT", 0, -yOffset)
        yOffset = yOffset + (row._height or row.frame:GetHeight() or 22) + rowSpacing
    end

    self.scrollContent:SetHeight(math.max(1, yOffset))
    if self.UpdateScroll then
        self:UpdateScroll()
    end
end

function InspectorFrame:LayoutHeader(width)
    local spacing = 6
    local padding = 6
    local checkboxWidth = 12
    local actionWidth = 34
    local editWidth = 28
    local deleteWidth = 16

    local fixedCols = checkboxWidth + actionWidth + editWidth + deleteWidth
    local exprMin = 80
    local resultMin = 60

    local usableWithResult = width - (padding * 2) - fixedCols - (spacing * 5)
    local showResult = usableWithResult >= (exprMin + resultMin)

    local exprWidth, resultWidth
    if showResult then
        local usable = math.max(0, usableWithResult)
        exprWidth = math.floor(usable * 0.55)
        resultWidth = usable - exprWidth

        if exprWidth < exprMin then
            exprWidth = exprMin
            resultWidth = usable - exprWidth
        end
        if resultWidth < resultMin then
            resultWidth = resultMin
            exprWidth = usable - resultWidth
        end
    else
        local usable = width - (padding * 2) - fixedCols - (spacing * 4)
        exprWidth = math.max(0, usable)
        resultWidth = 0
    end

    local x = padding
    self.headerOn:ClearAllPoints()
    self.headerOn:SetPoint("LEFT", self.header, "LEFT", x, 0)
    x = x + checkboxWidth + spacing

    self.headerExpr:ClearAllPoints()
    self.headerExpr:SetPoint("LEFT", self.header, "LEFT", x, 0)
    self.headerExpr:SetWidth(exprWidth)
    x = x + exprWidth + spacing

    if showResult then
        self.headerResult:Show()
        self.headerResult:ClearAllPoints()
        self.headerResult:SetPoint("LEFT", self.header, "LEFT", x, 0)
        self.headerResult:SetWidth(resultWidth)
        x = x + resultWidth + spacing
    else
        self.headerResult:Hide()
    end

    self.headerRun:ClearAllPoints()
    self.headerRun:SetPoint("LEFT", self.header, "LEFT", x, 0)
    x = x + actionWidth + spacing

    self.headerEdit:ClearAllPoints()
    self.headerEdit:SetPoint("LEFT", self.header, "LEFT", x, 0)
    x = x + editWidth + spacing

    self.headerDel:ClearAllPoints()
    self.headerDel:SetPoint("LEFT", self.header, "LEFT", x, 0)
end

function InspectorFrame:Relayout()
    local containerWidth = self.scrollContainer and self.scrollContainer:GetWidth() or 0
    if not containerWidth or containerWidth <= 0 then
        containerWidth = 560
    end

    local width = containerWidth - 10
    if self.scrollContent then
        self.scrollContent:SetWidth(width)
    end

    if self.header then
        self:LayoutHeader(width)
    end

    if self.rows then
        local needsLayout = false
        for _, row in ipairs(self.rows) do
            self:LayoutRow(row, width)
            if self:UpdateRowHeight(row) then
                needsLayout = true
            end
        end
        if needsLayout then
            self:UpdateRowPositions()
        end
    end
end

function InspectorFrame:CreateRow(parent, entry)
    local row = {}
    row.entry = entry

    local frame = CreateFrame("Frame", nil, parent)
    row.frame = frame
    frame:EnableMouse(true)

    guiWidgets.StyleRowFrame(self.ui, frame)

    local checkbox = createCheckbox(self.ui, frame, function(checked)
        self:ClearInputFocus()
        row.entry.enabled = checked
        self:EvaluateEntry(row.entry, row)
    end)
    checkbox:SetChecked(entry.enabled ~= false)
    row.checkbox = checkbox

    local exprText = frame:CreateFontString(nil, "OVERLAY")
    exprText:SetFont(font, 10, "")
    exprText:SetJustifyH("LEFT")
    exprText:SetText(entry.expr)
    exprText:SetTextColor(0.9, 0.9, 0.9, 1)
    exprText:SetWordWrap(true)
    if exprText.SetNonSpaceWrap then
        exprText:SetNonSpaceWrap(true)
    end
    if exprText.SetJustifyV then
        exprText:SetJustifyV("TOP")
    end
    row.exprText = exprText

    local resultText = frame:CreateFontString(nil, "OVERLAY")
    resultText:SetFont(font, 10, "")
    resultText:SetJustifyH("LEFT")
    resultText:SetText("")
    resultText:SetTextColor(0.9, 0.9, 0.9, 1)
    resultText:SetWordWrap(true)
    if resultText.SetNonSpaceWrap then
        resultText:SetNonSpaceWrap(true)
    end
    if resultText.SetJustifyV then
        resultText:SetJustifyV("TOP")
    end
    row.resultText = resultText

    local actionBtn = createTextButton(self.ui, frame, "run", 34, 16, "info")
    actionBtn:SetScript("OnClick", function()
        self:ClearInputFocus()
        local runtime = getRuntime(row.entry)
        if runtime.hasTable then
            self:OpenViewer(row.entry)
        else
            self:EvaluateEntry(row.entry, row, true)
        end
    end)
    row.actionBtn = actionBtn

    local editBtn = createTextButton(self.ui, frame, "edit", 28, 16, "info")
    editBtn:SetScript("OnClick", function()
        self:ClearInputFocus()
        self:EditEntry(row.entry)
    end)
    row.editBtn = editBtn

    local deleteBtn = createTextButton(self.ui, frame, "X", 16, 16, "danger")

    deleteBtn:SetScript("OnClick", function()
        self:ClearInputFocus()
        self:RemoveEntry(row.entry)
        self:RefreshRows()
        AA.SaveConfig()
    end)
    row.deleteBtn = deleteBtn

    frame:SetScript("OnMouseDown", function()
        self:ClearInputFocus()
    end)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", function()
        self:ClearInputFocus()
        self.frame:StartMoving()
    end)
    frame:SetScript("OnDragStop", function()
        self:StopMovingAndSave()
    end)

    self:UpdateRowAction(row, getRuntime(entry))
    return row
end

function InspectorFrame:BindRow(row, entry)
    row.entry = entry
    row.checkbox:SetChecked(entry.enabled ~= false)
    row.exprText:SetText(entry.expr)
    row.resultText:SetText("")
    row.resultText:SetTextColor(0.9, 0.9, 0.9, 1)
    self:UpdateRowAction(row, getRuntime(entry))
end

function InspectorFrame:RefreshRows()
    if not self.rowPool then
        self.rowPool = {}
    end

    local config = getInspectorConfig()
    local entries = config.entries

    local yOffset = 0
    local rowSpacing = 4

    local containerWidth = self.scrollContainer and self.scrollContainer:GetWidth() or self.scrollFrame:GetWidth()
    if not containerWidth or containerWidth <= 0 then
        containerWidth = 560
    end
    self.scrollContent:SetWidth(containerWidth - 10)
    self:LayoutHeader(containerWidth - 10)

    self.rows = {}
    self.entryRows = {}

    for _, entry in ipairs(entries) do
        local index = #self.rows + 1
        local row = self.rowPool[index]
        if not row then
            row = self:CreateRow(self.scrollContent, entry)
            self.rowPool[index] = row
        end

        self:BindRow(row, entry)
        row.frame:Show()
        self:LayoutRow(row, containerWidth - 10)
        self:EvaluateEntry(entry, row, false)
        row.frame:ClearAllPoints()
        row.frame:SetPoint("TOPLEFT", self.scrollContent, "TOPLEFT", 0, -yOffset)
        row.frame:SetPoint("TOPRIGHT", self.scrollContent, "TOPRIGHT", 0, -yOffset)
        table.insert(self.rows, row)
        self.entryRows[entry] = row
        yOffset = yOffset + (row._height or row.frame:GetHeight() or 22) + rowSpacing
    end

    for i = #entries + 1, #self.rowPool do
        local row = self.rowPool[i]
        row.entry = nil
        row.frame:Hide()
    end

    self.scrollContent:SetHeight(math.max(1, yOffset))
    if self.UpdateScroll then
        self:UpdateScroll()
    end

    self:RefreshValues(false)
end

function InspectorFrame:StartTicker()
    if self.refreshHandle then
        return
    end

    self.refreshHandle = AA.onTick(function()
        if self.frame and self.frame:IsShown() then
            self:RefreshValues(false)
        end
        self:UpdateViewers()
    end, { interval = 0.10 })
end

function InspectorFrame:StopTicker()
    if not self.refreshHandle then
        return
    end

    self.refreshHandle.cancel()
    self.refreshHandle = nil
end

function InspectorFrame:ShouldTickerRun()
    if self.frame and self.frame:IsShown() then
        return true
    end
    if self.activeViewers and #self.activeViewers > 0 then
        return true
    end
    return false
end

function InspectorFrame:UpdateTickerState()
    if self:ShouldTickerRun() then
        self:StartTicker()
    else
        self:StopTicker()
    end
end

function InspectorFrame:CreateFrame()
    local ui = AA.gui
    if not ui then
        error("Inspector: GUI is not loaded yet")
    end
    self.ui = ui

    local frame = CreateFrame("Frame", nil, UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    self.frame = frame
    frame:SetSize(620, 380)
    frame:SetPoint("CENTER")
    frame:SetFrameStrata("HIGH")
    frame:SetMovable(true)
    frame:SetResizable(true)
    if frame.SetResizeBounds then
        frame:SetResizeBounds(280, 200, 1600, 1400)
    elseif frame.SetMinResize then
        frame:SetMinResize(280, 200)
    end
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
    title:SetText("Inspector")
    title:SetTextColor(1, 1, 1, 1)
    self.title = title

    local closeBtn = guiWidgets.CreateWindowCloseButton(frame, function()
        frame:Hide()
    end)
    closeBtn:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -4, -4)

    local minInputHeight = 44
    local minInputLines = 2
    local maxInputLines = 6
    local inputLineStep = 14
    local currentInputLines = minInputLines
    local inputContainer = CreateFrame("Frame", nil, frame)
    inputContainer:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, -36)
    inputContainer:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -10, -36)
    inputContainer:SetHeight(minInputHeight)
    inputContainer:EnableMouse(true)

    local actionBtnWidth = 44
    local actionBtnHeight = 22
    local actionBtnSpacing = 6
    local actionBtnContainer = CreateFrame("Frame", nil, inputContainer)
    actionBtnContainer:SetPoint("TOPRIGHT", inputContainer, "TOPRIGHT", 0, 0)
    actionBtnContainer:SetPoint("BOTTOMRIGHT", inputContainer, "BOTTOMRIGHT", 0, 0)
    actionBtnContainer:SetWidth((actionBtnWidth * 2) + actionBtnSpacing)

    local addBtn = createTextButton(ui, actionBtnContainer, "Add", actionBtnWidth, actionBtnHeight, "success")
    addBtn:SetPoint("RIGHT", actionBtnContainer, "RIGHT", 0, 0)

    local runBtn = createTextButton(ui, actionBtnContainer, "Run", actionBtnWidth, actionBtnHeight, "info")
    runBtn:SetPoint("RIGHT", addBtn, "LEFT", -actionBtnSpacing, 0)

    local editBox = CreateFrame("EditBox", nil, inputContainer)
    editBox:SetAutoFocus(false)
    editBox:SetMultiLine(true)
    editBox:SetFont(font, 11, "")
    editBox:SetTextInsets(6, 6, 6, 6)
    editBox:SetPoint("TOPLEFT", inputContainer, "TOPLEFT", 0, 0)
    editBox:SetPoint("BOTTOMRIGHT", actionBtnContainer, "BOTTOMLEFT", -actionBtnSpacing, 0)
    editBox:SetMaxLetters(1000)

    local placeholder = editBox:CreateFontString(nil, "OVERLAY")
    placeholder:SetFont(font, 10, "")
    placeholder:SetPoint("TOPLEFT", editBox, "TOPLEFT", 6, -6)
    placeholder:SetText("Enter expression")
    placeholder:SetTextColor(0.8, 0.8, 0.8, 0.6)

    local function clampInt(value, minValue, maxValue)
        if value < minValue then
            return minValue
        end
        if value > maxValue then
            return maxValue
        end
        return value
    end

    local function countLines(text)
        local lines = 1
        for _ in string.gmatch(text, "\n") do
            lines = lines + 1
        end
        return lines
    end

    local function updateInputHeight()
        local lines = clampInt(countLines(editBox:GetText() or ""), minInputLines, maxInputLines)
        if lines == currentInputLines then
            return
        end

        currentInputLines = lines
        inputContainer:SetHeight(minInputHeight + ((lines - minInputLines) * inputLineStep))
    end

    local statusText = frame:CreateFontString(nil, "OVERLAY")
    statusText:SetFont(font, 10, "OUTLINE")
    statusText:SetPoint("TOPLEFT", inputContainer, "BOTTOMLEFT", 4, -4)
    statusText:SetText("")
    statusText:SetTextColor(0.7, 0.7, 0.7, 1)
    self.statusText = statusText

    local function setStatus(text, r, g, b)
        statusText:SetText(text or "")
        if r then
            statusText:SetTextColor(r, g, b, 1)
        else
            statusText:SetTextColor(0.7, 0.7, 0.7, 1)
        end
    end
    self.setStatus = setStatus

    local function runExpression()
        local expr = normalizeExpression(editBox:GetText())
        if expr == "" then
            setStatus("Expression is empty", 0.9, 0.3, 0.3)
            return
        end

        local chunk, compileErr = compileExpression(expr)
        if not chunk then
            setStatus("compile: " .. tostring(compileErr), 0.9, 0.3, 0.3)
            return
        end

        local ok, valuesOrErr = evaluateChunk(chunk)
        if not ok then
            setStatus("error: " .. tostring(valuesOrErr), 0.9, 0.3, 0.3)
            return
        end

        local text, r, g, b = formatValuesInline(valuesOrErr)
        setStatus(text, r, g, b)
    end

    local function addExpression()
        local ok, err = self:AddEntry(editBox:GetText())
        if not ok then
            setStatus(tostring(err), 0.9, 0.3, 0.3)
            return
        end

        editBox:SetText("")
        updateInputHeight()
        updatePlaceholder(editBox, placeholder)
        setStatus("added", 0.2, 0.8, 0.2)
        self:RefreshRows()
        AA.SaveConfig()
    end

    runBtn:SetScript("OnClick", function()
        self:ClearInputFocus()
        runExpression()
    end)
    addBtn:SetScript("OnClick", function()
        self:ClearInputFocus()
        addExpression()
    end)

    editBox:SetScript("OnEnterPressed", function(self_2)
        if IsShiftKeyDown and IsShiftKeyDown() then
            self_2:Insert("\n")
            return
        end
        runExpression()
        self_2:ClearFocus()
    end)
    editBox:SetScript("OnEscapePressed", function(self_2)
        self_2:ClearFocus()
        updatePlaceholder(self_2, placeholder)
    end)
    editBox:SetScript("OnEditFocusGained", function(self_2)
        updatePlaceholder(self_2, placeholder)
    end)
    editBox:SetScript("OnEditFocusLost", function(self_2)
        updatePlaceholder(self_2, placeholder)
    end)
    editBox:SetScript("OnTextChanged", function(self_2)
        updatePlaceholder(self_2, placeholder)
        updateInputHeight()
    end)

    guiWidgets.StyleEditBox(ui, editBox, { bgAlpha = 1, hoverAlpha = 1, borderAlpha = 0.5 })

    self.editBox = editBox
    self:ClearInputFocus()

    local function clearFocusIfNeeded()
        self:ClearInputFocus()
    end

    local function stopMoving()
        self:StopMovingAndSave()
    end

    local resizeGrip = CreateFrame("Button", nil, frame)
    resizeGrip:SetSize(16, 16)
    resizeGrip:SetPoint("BOTTOMRIGHT", frame, "BOTTOMRIGHT", -2, 2)
    resizeGrip:EnableMouse(true)
    resizeGrip:SetFrameLevel(frame:GetFrameLevel() + 40)
    resizeGrip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    resizeGrip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    resizeGrip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
    resizeGrip:SetScript("OnMouseDown", function()
        clearFocusIfNeeded()
        frame:StartSizing("BOTTOMRIGHT")
    end)
    resizeGrip:SetScript("OnMouseUp", function()
        stopMoving()
    end)

    -- Most of the window is covered by mouse-enabled child frames; provide a dedicated drag handle.
    local dragHandle = CreateFrame("Frame", nil, frame)
    dragHandle:SetPoint("TOPLEFT", frame, "TOPLEFT", 0, 0)
    dragHandle:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -26, 0)
    dragHandle:SetHeight(32)
    dragHandle:EnableMouse(true)
    dragHandle:SetFrameLevel(frame:GetFrameLevel() + 20)
    dragHandle:RegisterForDrag("LeftButton")
    dragHandle:SetScript("OnMouseDown", clearFocusIfNeeded)
    dragHandle:SetScript("OnDragStart", function()
        clearFocusIfNeeded()
        frame:StartMoving()
    end)
    dragHandle:SetScript("OnDragStop", stopMoving)

    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnMouseDown", clearFocusIfNeeded)
    frame:SetScript("OnDragStart", function()
        clearFocusIfNeeded()
        frame:StartMoving()
    end)
    frame:SetScript("OnDragStop", stopMoving)
    inputContainer:SetScript("OnMouseDown", clearFocusIfNeeded)
    inputContainer:RegisterForDrag("LeftButton")
    inputContainer:SetScript("OnDragStart", function()
        clearFocusIfNeeded()
        frame:StartMoving()
    end)
    inputContainer:SetScript("OnDragStop", stopMoving)

    if not worldHooked then
        worldHooked = true
        WorldFrame:HookScript("OnMouseDown", function()
            if frame:IsShown() then
                self:ClearInputFocus()
            end
        end)
    end

    local header = CreateFrame("Frame", nil, frame)
    header:SetPoint("TOPLEFT", inputContainer, "BOTTOMLEFT", 0, -18)
    header:SetPoint("TOPRIGHT", inputContainer, "BOTTOMRIGHT", -20, -18)
    header:SetHeight(16)
    self.header = header
    header:SetClipsChildren(true)
    header:EnableMouse(true)
    header:SetFrameLevel(frame:GetFrameLevel() + 10)
    header:RegisterForDrag("LeftButton")
    header:SetScript("OnMouseDown", clearFocusIfNeeded)
    header:SetScript("OnDragStart", function()
        clearFocusIfNeeded()
        frame:StartMoving()
    end)
    header:SetScript("OnDragStop", stopMoving)

    local headerOn = header:CreateFontString(nil, "OVERLAY")
    headerOn:SetFont(font, 9, "OUTLINE")
    headerOn:SetText("On")
    headerOn:SetTextColor(0.6, 0.6, 0.6, 1)
    self.headerOn = headerOn

    local headerExpr = header:CreateFontString(nil, "OVERLAY")
    headerExpr:SetFont(font, 9, "OUTLINE")
    headerExpr:SetText("Expression")
    headerExpr:SetTextColor(0.6, 0.6, 0.6, 1)
    headerExpr:SetJustifyH("LEFT")
    self.headerExpr = headerExpr

    local headerResult = header:CreateFontString(nil, "OVERLAY")
    headerResult:SetFont(font, 9, "OUTLINE")
    headerResult:SetText("Result")
    headerResult:SetTextColor(0.6, 0.6, 0.6, 1)
    headerResult:SetJustifyH("LEFT")
    self.headerResult = headerResult

    local headerRun = header:CreateFontString(nil, "OVERLAY")
    headerRun:SetFont(font, 9, "OUTLINE")
    headerRun:SetText("Action")
    headerRun:SetTextColor(0.6, 0.6, 0.6, 1)
    self.headerRun = headerRun

    local headerEdit = header:CreateFontString(nil, "OVERLAY")
    headerEdit:SetFont(font, 9, "OUTLINE")
    headerEdit:SetText("")
    headerEdit:SetTextColor(0.6, 0.6, 0.6, 1)
    self.headerEdit = headerEdit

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
    container:SetScript("OnMouseDown", clearFocusIfNeeded)
    container:RegisterForDrag("LeftButton")
    container:SetScript("OnDragStart", function()
        clearFocusIfNeeded()
        frame:StartMoving()
    end)
    container:SetScript("OnDragStop", stopMoving)

    local scrollFrame = CreateFrame("ScrollFrame", nil, container)
    scrollFrame:SetPoint("TOPLEFT")
    scrollFrame:SetPoint("BOTTOMRIGHT")
    scrollFrame:EnableMouseWheel(true)
    self.scrollFrame = scrollFrame
    scrollFrame:EnableMouse(true)
    scrollFrame:SetScript("OnMouseDown", clearFocusIfNeeded)
    scrollFrame:RegisterForDrag("LeftButton")
    scrollFrame:SetScript("OnDragStart", function()
        clearFocusIfNeeded()
        frame:StartMoving()
    end)
    scrollFrame:SetScript("OnDragStop", stopMoving)

    local scrollContent = CreateFrame("Frame", nil, scrollFrame)
    scrollContent:EnableMouse(true)
    scrollContent:SetScript("OnMouseDown", clearFocusIfNeeded)
    scrollContent:RegisterForDrag("LeftButton")
    scrollContent:SetScript("OnDragStart", function()
        clearFocusIfNeeded()
        frame:StartMoving()
    end)
    scrollContent:SetScript("OnDragStop", stopMoving)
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

    guiWidgets.StyleScrollbar(ui, scrollbar, { thumbWidth = 2, scrollbarWidth = 3, borderAlpha = 0.6 })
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
        clearFocusIfNeeded()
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

    self.rows = {}
    self.entryRows = {}

    frame:SetScript("OnShow", function()
        local config = getInspectorConfig()
        config.open = true
        self:ClearInputFocus()
        self:ApplySavedSize()
        self:ApplySavedPosition()
        self:RefreshRows()
        self:UpdateTickerState()
        AA.SaveConfig()
        After(0.05, function()
            if frame:IsShown() then
                self:Relayout()
            end
        end)
    end)

    frame:SetScript("OnHide", function()
        local config = getInspectorConfig()
        config.open = false
        self:ClearInputFocus()
        self:SavePosition()
        self:SaveSize()
        self:UpdateTickerState()
        AA.SaveConfig()
    end)

    frame:SetScript("OnSizeChanged", function()
        if frame:IsShown() then
            self:Relayout()
        end
    end)

    updatePlaceholder(editBox, placeholder)
end

function InspectorFrame:Toggle()
    if not self.frame then
        self:CreateFrame()
    end

    if self.frame:IsShown() then
        self.frame:Hide()
    else
        self.frame:Show()
    end
end

local function getInspectorFrame()
    if inspectorFrameInstance then
        return inspectorFrameInstance
    end

    local instance = setmetatable({}, InspectorFrame)
    instance:CreateFrame()
    inspectorFrameInstance = instance
    return instance
end

local function toggleInspector()
    local frame = getInspectorFrame()
    frame:Toggle()
end

AA.AddSlashCallback(function(arg)
    if not AA.__dev then
        return
    end

    if arg:lower() ~= "inspector" then
        return
    end

    toggleInspector()
end)

local inspectorConfig = getInspectorConfig()
if AA.__dev and inspectorConfig.open then
    After(0.2, function()
        local frame = getInspectorFrame()
        if not frame.frame:IsShown() then
            frame.frame:Show()
        end
    end)
end
