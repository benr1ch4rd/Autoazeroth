-- aa/scripts/task-manager/window.lua -- the Task Manager window.
--
-- Queue editor + runner controls. State lives in model.lua (AA.TaskManager);
-- game reads live in env.lua. Builders are small functions (PUC-Lua 5.1: 60
-- upvalues / 200 locals per function) and both lists are VIRTUAL (pooled rows).
local Host, AA = ...

local TM = AA.TaskManager
local Theme = AA.Theme
local UI = AA.UI

local W = { offset = 0, condOffset = 0 }
TM.Window = W

local WHITE = "Interface\\Buttons\\WHITE8x8"
local WIN_W, WIN_H = 700, 672
local STEP_ROWS, ROW_H = 9, 22
local COND_ROWS = 5
local CFG_POS = "taskmanager.window_pos"

local function say(text, color)
    if not W.msg then return end
    W.msg:SetText(text or "")
    local r, g, b = 0.75, 0.75, 0.75
    if color == "red" then r, g, b = 1, 0.35, 0.35
    elseif color == "green" then r, g, b = 0.35, 1, 0.45
    elseif color == "gold" then r, g, b = 1, 0.82, 0 end
    W.msg:SetTextColor(r, g, b)
end
W.Say = say

local function btn(parent, label, w, onClick, color)
    return UI.Button(parent, { label = label, width = w, height = 20, fontSize = 10,
        color = color, onClick = onClick })
end

local function panelBox(parent, x, y, w, h)
    local b = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    b:SetPoint("TOPLEFT", parent, "TOPLEFT", x, y)
    b:SetSize(w, h)
    b:SetBackdrop({ bgFile = WHITE, edgeFile = WHITE, edgeSize = 1 })
    b:SetBackdropColor(0, 0, 0, 0.3)
    b:SetBackdropBorderColor(1, 1, 1, 0.08)
    return b
end

-- One-line summary of a step for the queue list.
function W.StepSummary(step)
    if step.kind == "action" then
        local def = TM.ACTION_BY_KEY[step.action]
        local arg = (step.arg ~= nil and step.arg ~= "") and (" " .. tostring(step.arg)) or ""
        return (def and def.label or tostring(step.action)) .. arg
    end
    local parts = {}
    for _, c in ipairs(step.conditions or {}) do parts[#parts + 1] = W.CondSummary(c) end
    if #parts == 0 then return "|cffff5555no stop condition|r" end
    return "until " .. table.concat(parts, (step.mode == "all") and " AND " or " OR ")
end

function W.CondSummary(c)
    local def = TM.CONDITION_BY_KEY[c.type]
    local label = def and def.label or tostring(c.type)
    if c.type == "script_stopped" then return label end
    local item = c.item and (" x " .. tostring(c.itemName or c.item)) or ""
    return string.format("%s %s%s", label, tostring(c.value), item)
end

-- ============================================================ frame

function W:Build()
    if self.frame then return self.frame end
    local f = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    f:SetSize(WIN_W, WIN_H)
    f:SetFrameStrata("DIALOG")
    f:SetToplevel(true)
    f:SetClampedToScreen(true)
    f:EnableMouse(true)
    f:SetMovable(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(s) s:StartMoving() end)
    f:SetScript("OnDragStop", function(s)
        s:StopMovingOrSizing()
        local x, y = s:GetLeft(), s:GetTop()
        if x and y and AA.Config then AA.Config:Set(CFG_POS, { x = x, y = y }) end
    end)
    f:SetBackdrop({ bgFile = WHITE, edgeFile = WHITE, edgeSize = 1 })
    f:SetBackdropColor(0.04, 0.055, 0.09, 0.97)
    f:SetBackdropBorderColor(1, 0.82, 0, 0.6)
    local pos = AA.Config and AA.Config:Get(CFG_POS)
    if type(pos) == "table" and pos.x and pos.y then
        f:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", pos.x, pos.y)
    else
        f:SetPoint("CENTER", UIParent, "CENTER", 0, 40)
    end
    f:Hide()
    f:SetScript("OnShow", function() W:RefreshAll() end)
    self.frame = f

    UI.Heading(f, { label = "Task Manager", size = 13 }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, -10)
    local close = Theme:CreateCloseButton(f)
    close:SetPoint("TOPRIGHT", f, "TOPRIGHT", -4, -4)
    close:SetScript("OnClick", function() f:Hide() end)

    local y = self:_buildRunBar(f, -34)
    y = self:_buildStepList(f, y)
    y = self:_buildAddBar(f, y)
    self:_buildEditor(f, y)

    self.msg = UI.Label(f, { size = 10, color = "text_secondary", width = WIN_W - 24, wrap = false })
    self.msg:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 10)

    TM:OnChange(function(why) W:Refresh(why) end)
    return f
end

-- ============================================================ run bar

function W:_buildRunBar(f, y)
    local start = Theme:CreateButton(f, "Start queue", 110, 26)
    start:SetColor("green")
    start:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    start:SetScript("OnClick", function()
        if TM:IsRunning() then
            TM:Stop("user")
            say("Queue stopped.")
        else
            local from = (W.selected and W.selected > 0) and W.startFromSelected and W.selected or 1
            local ok, err = TM:Start(from)
            if ok then say("Queue started.", "green") else say("Cannot start: " .. tostring(err), "red") end
        end
    end)
    self.startBtn = start

    self.fromSelCB = UI.Checkbox(f, { label = "Start from selected step", value = false,
        onChange = function(v) W.startFromSelected = v and true or false end })
    self.fromSelCB:SetPoint("LEFT", start, "RIGHT", 12, 0)

    self.loopCB = UI.Checkbox(f, { label = "Loop the queue", value = TM:Queue().loop,
        onChange = function(v) TM:Queue().loop = v and true or false; TM:_changed("edit") end })
    self.loopCB:SetPoint("LEFT", start, "RIGHT", 200, 0)

    y = y - 32
    self.runText = UI.Label(f, { size = 10, color = "text_secondary", width = WIN_W - 24, wrap = false })
    self.runText:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    self.progressText = UI.Label(f, { size = 10, color = "text_dim", width = WIN_W - 24, wrap = false })
    self.progressText:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y - 14)
    return y - 34
end

-- ============================================================ step list

function W:_stepRow(parent, r)
    local row = CreateFrame("Button", nil, parent)
    row:SetHeight(ROW_H)
    row:SetPoint("TOPLEFT", parent, "TOPLEFT", 2, -2 - (r - 1) * ROW_H)
    row:SetPoint("RIGHT", parent, "RIGHT", -2, 0)
    local bg = row:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    row.bg = bg
    row:SetScript("OnClick", function() W:Select(row.index) end)
    row:EnableMouseWheel(true)
    row:SetScript("OnMouseWheel", function(_, d) W:ScrollSteps(-d) end)
    local txt = row:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(txt, 10, "text_primary")
    txt:SetPoint("LEFT", row, "LEFT", 6, 0)
    txt:SetPoint("RIGHT", row, "RIGHT", -118, 0)
    txt:SetJustifyH("LEFT")
    txt:SetWordWrap(false)
    row.txt = txt
    btn(row, "Up", 30, function() if TM:MoveStep(row.index, -1) then W:Select(row.index - 1) end end)
        :SetPoint("RIGHT", row, "RIGHT", -84, 0)
    btn(row, "Dn", 30, function() if TM:MoveStep(row.index, 1) then W:Select(row.index + 1) end end)
        :SetPoint("RIGHT", row, "RIGHT", -50, 0)
    btn(row, "X", 22, function()
        if TM:IsRunning() then say("Stop the queue before removing steps.", "red"); return end
        TM:RemoveStep(row.index); W:Select(nil)
    end, "red"):SetPoint("RIGHT", row, "RIGHT", -24, 0)
    row:Hide()
    return row
end

function W:_buildStepList(f, y)
    UI.Label(f, { label = "Queue", size = 11, color = "gold" }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    y = y - 16
    local box = panelBox(f, 12, y, WIN_W - 24, STEP_ROWS * ROW_H + 4)
    box:EnableMouseWheel(true)
    box:SetScript("OnMouseWheel", function(_, d) W:ScrollSteps(-d) end)
    self.stepRows = {}
    for r = 1, STEP_ROWS do self.stepRows[r] = self:_stepRow(box, r) end
    self.stepEmpty = UI.Label(box, { label = "Empty -- add a script step or an action below.", size = 10, color = "text_dim" })
    self.stepEmpty:SetPoint("CENTER", box, "CENTER", 0, 0)
    return y - (STEP_ROWS * ROW_H + 12)
end

function W:ScrollSteps(delta)
    local n = #TM:Queue().steps
    self.offset = math.max(0, math.min(math.max(0, n - STEP_ROWS), self.offset + delta))
    self:_paintSteps()
end

function W:_paintSteps()
    local steps = TM:Queue().steps
    local cur = TM.current and TM:IsRunning() and TM.current.index
    for r = 1, STEP_ROWS do
        local row, i = self.stepRows[r], self.offset + r
        local s = steps[i]
        if s then
            row.index = i
            local kind = (s.kind == "script") and ("|cff66ccffSCRIPT|r " .. tostring(s.label)) or "|cffffd100ACTION|r"
            row.txt:SetText(string.format("%s%d. %s  %s", (i == cur) and "|cff55ff55>|r " or "", i, kind, W.StepSummary(s)))
            if i == self.selected then row.bg:SetColorTexture(1, 0.82, 0, 0.16)
            else row.bg:SetColorTexture(1, 1, 1, (r % 2 == 0) and 0.03 or 0) end
            row:Show()
        else
            row.index = nil
            row:Hide()
        end
    end
    self.stepEmpty:SetShown(#steps == 0)
end

function W:Select(i)
    local steps = TM:Queue().steps
    self.selected = (i and steps[i]) and i or nil
    self.condOffset = 0
    if self.selected then
        if self.selected <= self.offset then self.offset = self.selected - 1
        elseif self.selected > self.offset + STEP_ROWS then self.offset = self.selected - STEP_ROWS end
    end
    self:RefreshAll()
end

-- ============================================================ add bar

function W:_scriptOptions()
    local out = {}
    local env = TM.env
    for _, s in ipairs(env and env.ListScripts and env.ListScripts() or {}) do
        out[#out + 1] = { key = s.slug, label = s.name }
    end
    return out
end

function W:_buildAddBar(f, y)
    UI.Label(f, { label = "Add script", size = 10 }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y - 4)
    self.scriptDD = UI.Dropdown(f, { width = 190, options = self:_scriptOptions(), placeholder = "Pick a script" })
    self.scriptDD:SetPoint("TOPLEFT", f, "TOPLEFT", 80, y)
    btn(f, "Add", 44, function()
        local slug = W.scriptDD:GetValue()
        if not slug then say("Pick a script first.", "red"); return end
        local opt = W.scriptDD:SelectedOption()
        W:Select(TM:AddScriptStep(slug, opt and opt.text or slug))
        say("Script step added -- now give it a stop condition.", "gold")
    end, "green"):SetPoint("LEFT", self.scriptDD, "RIGHT", 4, 0)
    btn(f, "Refresh", 58, function() W.scriptDD:SetOptions(W:_scriptOptions()) end)
        :SetPoint("LEFT", self.scriptDD, "RIGHT", 52, 0)

    local actions = {}
    for _, a in ipairs(TM.ACTIONS) do actions[#actions + 1] = { key = a.key, label = a.label } end
    UI.Label(f, { label = "Add action", size = 10 }):SetPoint("TOPLEFT", f, "TOPLEFT", 390, y - 4)
    self.actionDD = UI.Dropdown(f, { width = 170, options = actions, placeholder = "Pick an action" })
    self.actionDD:SetPoint("TOPLEFT", f, "TOPLEFT", 456, y)
    self.actionArg = UI.Input(f, { width = 50, maxLength = 8, value = "" })
    self.actionArg:SetPoint("LEFT", self.actionDD, "RIGHT", 4, 0)
    btn(f, "Add", 44, function()
        local key = W.actionDD:GetValue()
        if not key then say("Pick an action first.", "red"); return end
        local def = TM.ACTION_BY_KEY[key]
        local arg = W.actionArg:GetText()
        if def and def.unit == "minutes" then arg = tonumber(arg) end
        if def and def.unit == "character" then
            arg = W.charDD:GetValue() or arg
            if type(arg) == "string" then arg = arg:gsub("^%s+", ""):gsub("%s+$", "") end
        end
        if def and def.unit and (arg == nil or arg == "") then
            say(def.label .. " needs a value (" .. def.unit .. ") in the box.", "red"); return
        end
        W:Select(TM:AddActionStep(key, def and def.unit and arg or nil))
    end, "green"):SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, y)
    y = y - 28

    -- SWAP TO CHARACTER: the roster the glue enumerator wrote on the character
    -- select screen, and the glue that performs the swap.
    UI.Label(f, { label = "Character", size = 10 }):SetPoint("TOPLEFT", f, "TOPLEFT", 390, y - 4)
    self.charDD = UI.Dropdown(f, { width = 170, options = self:_charOptions(), placeholder = "(for Swap to character)" })
    self.charDD:SetPoint("TOPLEFT", f, "TOPLEFT", 456, y)
    btn(f, "Refresh", 58, function() W.charDD:SetOptions(W:_charOptions()) end)
        :SetPoint("LEFT", self.charDD, "RIGHT", 4, 0)
    btn(f, "Swap now", 70, function()
        local key = W.charDD:GetValue()
        if not key then say("Pick a character first.", "red"); return end
        local ok, err = TM.env.SwapNow(key)
        if ok then say("Logging out to swap to " .. tostring(key) .. ".", "green")
        else say("Swap refused: " .. tostring(err), "red") end
    end, "green"):SetPoint("TOPLEFT", f, "TOPLEFT", 316, y)
    self.glueBtn = btn(f, "Install swap glue", 118, function()
        local ok, err = TM.env and TM.env.InstallGlue and TM.env.InstallGlue()
        if ok then say("Swap glue installed in load_glue/ -- it takes effect from the next character select screen.", "green")
        else say("Glue install failed: " .. tostring(err), "red") end
        W:_paintGlue()
    end)
    self.glueBtn:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    self.glueText = UI.Label(f, { size = 10, color = "text_dim", width = 176, wrap = false })
    self.glueText:SetPoint("LEFT", self.glueBtn, "RIGHT", 8, 0)
    return y - 30
end

function W:_charOptions()
    local out = {}
    local me = AA.TaskHandoff and AA.TaskHandoff.MyName()
    for _, c in ipairs(TM.env and TM.env.ListCharacters and TM.env.ListCharacters() or {}) do
        if c.name ~= me or AA.TaskHandoff.SameNameElsewhere(c) then
            out[#out + 1] = { key = AA.TaskHandoff.CharKey(c),
                              label = c.realm and string.format("%s (%s)", c.name, c.realm) or c.name }
        end
    end
    return out
end

function W:_paintGlue()
    if not self.glueText then return end
    local ok = TM.env and TM.env.GlueInstalled and TM.env.GlueInstalled()
    local n = #(TM.env and TM.env.ListCharacters and TM.env.ListCharacters() or {})
    self.glueText:SetText(string.format("%s   %d characters",
        ok and "|cff55ff55glue installed|r" or "|cffff5555glue not installed|r", n))
    local failed = TM.env and TM.env.TakeSwapFailure and TM.env.TakeSwapFailure()
    if failed then say(failed, "red") end
end

-- ============================================================ selected-step editor

function W:_condRow(parent, r)
    local row = CreateFrame("Frame", nil, parent)
    row:SetHeight(ROW_H)
    row:SetPoint("TOPLEFT", parent, "TOPLEFT", 2, -2 - (r - 1) * ROW_H)
    row:SetPoint("RIGHT", parent, "RIGHT", -2, 0)
    local txt = row:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(txt, 10, "text_primary")
    txt:SetPoint("LEFT", row, "LEFT", 6, 0)
    txt:SetPoint("RIGHT", row, "RIGHT", -34, 0)
    txt:SetJustifyH("LEFT")
    txt:SetWordWrap(false)
    row.txt = txt
    btn(row, "X", 22, function() TM:RemoveCondition(W.selected, row.index) end, "red")
        :SetPoint("RIGHT", row, "RIGHT", -6, 0)
    row:Hide()
    return row
end

function W:_buildEditor(f, y)
    local div = UI.Divider(f)
    div:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y + 4)
    div:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, y + 4)
    self.editTitle = UI.Label(f, { size = 11, color = "gold", width = 420, wrap = false, label = "Select a step to edit it." })
    self.editTitle:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y - 4)
    self.modeCycle = UI.Cycle(f, { width = 190, value = "any",
        options = { { key = "any", label = "Stop when ANY condition is met" }, { key = "all", label = "Stop when ALL conditions are met" } },
        onChange = function(v)
            local s = W.selected and TM:Queue().steps[W.selected]
            if s and s.kind == "script" then s.mode = v; TM:_changed("edit") end
        end })
    self.modeCycle:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, y - 2)
    y = y - 26

    local box = panelBox(f, 12, y, WIN_W - 24, COND_ROWS * ROW_H + 4)
    self.condBox = box
    self.condRows = {}
    for r = 1, COND_ROWS do self.condRows[r] = self:_condRow(box, r) end
    box:EnableMouseWheel(true)
    box:SetScript("OnMouseWheel", function(_, d)
        local s = W.selected and TM:Queue().steps[W.selected]
        local n = s and s.conditions and #s.conditions or 0
        W.condOffset = math.max(0, math.min(math.max(0, n - COND_ROWS), W.condOffset - d))
        W:_paintConds()
    end)
    y = y - (COND_ROWS * ROW_H + 10)

    local conds = {}
    for _, c in ipairs(TM.CONDITIONS) do conds[#conds + 1] = { key = c.key, label = c.label } end
    self.condDD = UI.Dropdown(f, { width = 200, options = conds, placeholder = "Condition",
        onChange = function() W:_paintCondHint() end })
    self.condDD:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    self.condValue = UI.Input(f, { width = 70, maxLength = 10, value = "" })
    self.condValue:SetPoint("LEFT", self.condDD, "RIGHT", 6, 0)
    self.condItem = UI.Input(f, { width = 220, maxLength = 200, value = "" })
    self.condItem:SetPoint("LEFT", self.condValue, "RIGHT", 6, 0)
    -- Shift-click an item into the box: an item LINK carries the id exactly.
    pcall(function()
        hooksecurefunc("ChatEdit_InsertLink", function(link)
            if W.condItem and W.condItem:HasFocus() and type(link) == "string" then
                W.condItem:SetText(link)
            end
        end)
    end)
    btn(f, "Add condition", 100, function() W:_addCondition() end, "green")
        :SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, y)
    y = y - 24
    self.condHint = UI.Label(f, { size = 9, color = "text_dim", width = WIN_W - 24, wrap = false })
    self.condHint:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
end

function W:_paintCondHint()
    local key = self.condDD and self.condDD:GetValue()
    local def = key and TM.CONDITION_BY_KEY[key]
    if not def then
        self.condHint:SetText("Pick a condition, type its value, and for item conditions an item NAME, id or shift-clicked link.")
        return
    end
    local text = "Value: " .. (def.unit ~= "" and def.unit or "none")
    if def.needsItem then text = text .. "   Item: name, id or shift-click the item into the box" end
    self.condHint:SetText(text)
end

function W:_addCondition()
    local s = self.selected and TM:Queue().steps[self.selected]
    if not (s and s.kind == "script") then say("Select a SCRIPT step first.", "red"); return end
    local key = self.condDD:GetValue()
    local def = key and TM.CONDITION_BY_KEY[key]
    if not def then say("Pick a condition.", "red"); return end
    local value = self.condValue:GetText()
    if key ~= "clock_time" and key ~= "script_stopped" then
        value = tonumber(value)
        if not value then say(def.label .. " needs a number.", "red"); return end
    elseif key == "clock_time" and not TM.ParseClock(value) then
        say("Clock time must be HH:MM (24h).", "red"); return
    end
    local item, itemName
    if def.needsItem then
        local env = TM.env
        item, itemName = env and env.ResolveItem and env.ResolveItem(self.condItem:GetText())
        if not item then
            say("Could not find that item. Type its exact name, its id, or shift-click it into the box.", "red")
            return
        end
    end
    TM:AddCondition(self.selected, key, value, item, itemName)
    self.condValue:SetText("")
    say("Condition added" .. (itemName and (": " .. itemName .. " (id " .. item .. ")") or "") .. ".", "green")
end

function W:_paintConds()
    local s = self.selected and TM:Queue().steps[self.selected]
    local conds = (s and s.kind == "script") and s.conditions or {}
    for r = 1, COND_ROWS do
        local row, i = self.condRows[r], self.condOffset + r
        local c = conds[i]
        if c then
            row.index = i
            local prog = TM:IsRunning() and TM.current and TM.current.index == self.selected
                and TM.current.progress and TM.current.progress[i]
            row.txt:SetText(W.CondSummary(c) .. (prog and ("   |cff9d9d9d[" .. prog .. "]|r") or ""))
            row:Show()
        else
            row.index = nil
            row:Hide()
        end
    end
end

-- ============================================================ refresh

function W:Refresh(why)
    if not (self.frame and self.frame:IsShown()) then return end
    if why == "tick" then
        self:_paintRun()
        self:_paintConds()
        return
    end
    self:RefreshAll()
end

function W:_paintRun()
    local running = TM:IsRunning()
    self.startBtn:SetLabel(running and "Stop queue" or "Start queue")
    self.startBtn:SetColor(running and "red" or "green")
    local cur = TM.current
    if running and cur then
        local n = #TM:Queue().steps
        self.runText:SetText(string.format("|cff55ff55RUNNING|r  step %d/%d%s: %s  (%.0f min in)",
            cur.index, n, (TM:Queue().loop and ("  lap " .. tostring(TM.lap)) or ""),
            tostring(cur.step.label), ((TM.env and TM.env.Now() or 0) - (cur.startedAt or 0)) / 60))
        self.progressText:SetText(table.concat(cur.progress or {}, "   |   "))
    else
        self.runText:SetText("Stopped. Build a queue, then Start queue. Real clock: " .. (date and date("%H:%M") or "?"))
        self.progressText:SetText("")
    end
end

function W:RefreshAll()
    if not (self.frame and self.frame:IsShown()) then return end
    self.loopCB:SetChecked(TM:Queue().loop and true or false)
    self:_paintGlue()
    self:_paintSteps()
    self:_paintRun()
    local s = self.selected and TM:Queue().steps[self.selected]
    if not s then
        self.editTitle:SetText("Select a step to edit it.")
        self.modeCycle:Hide()
    elseif s.kind == "script" then
        self.editTitle:SetText(string.format("Step %d: %s -- stop conditions", self.selected, tostring(s.label)))
        self.modeCycle:SetValue(s.mode or "any")
        self.modeCycle:Show()
    else
        self.editTitle:SetText(string.format("Step %d: %s (action -- no conditions)", self.selected, W.StepSummary(s)))
        self.modeCycle:Hide()
    end
    self:_paintConds()
    self:_paintCondHint()
end

function W:Show() self:Build():Show() end
function W:Hide() if self.frame then self.frame:Hide() end end
function W:Toggle()
    local f = self:Build()
    if f:IsShown() then f:Hide() else f:Show() end
end

return W
