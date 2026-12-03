-- aa/ui/panels/developer.lua
-- The Developer tab: the engine's diagnostic tools, driven from our own UI.
--
-- OWNER DIRECTIVE 2026-08-05: these used to be reachable only by typing a
-- vendored slash command. That command is now removed (aa/systems/dev_console.lua
-- takes the binding back off after load) and this panel is the only way in.
-- Nothing here shows a vendor name.
--
-- DEV-ONLY, same gate and same reasoning as aa/ui/panels/lists.lua: the tab is
-- not merely hidden for non-admins, it is NEVER REGISTERED, so it has no entry
-- in MainWindow's registry, renders no nav button, and cannot be reached by
-- selecting a tab index. The gate lives in aa/core/admins.lua and fails closed.
--
-- EVENT-DRIVEN for the reason lists.lua documents: bootstrap loads panels before
-- auth runs, so at load time the admin check answers "no" for everyone. It is
-- re-evaluated on login, and revoked again on session loss.
local Host, AA = ...

local Theme = AA.Theme
local c = Theme.c

local DevPanel = { name = "Developer" }

local ROW_H = 30

function DevPanel:Create(parent)
    local scroll, content, setHeight = Theme:CreateScrollFrame(parent)
    self.frame = scroll
    self.content = content

    -- Straight into Diagnostics (owner, 2026-08-05): the dev banner, the
    -- "these are toggles" paragraph and the developer-mode readout are all gone.
    -- The button colour now carries the state those notes described.
    local y = -6
    y = self:_buildCommands(content, y)
    y = self:_buildEngineToggles(content, y)
    y = self:_buildFreeform(content, y)

    setHeight(-y + 12)

    -- The engine flips these flags itself, so poll rather than assume our click
    -- is the only thing that changes them. Throttled to twice a second and only
    -- while the tab is actually on screen.
    local ticker = CreateFrame("Frame", nil, scroll)
    local elapsed = 0
    ticker:SetScript("OnUpdate", function(_, dt)
        if not scroll:IsVisible() then return end
        elapsed = elapsed + (dt or 0)
        if elapsed < 0.5 then return end
        elapsed = 0
        DevPanel:Refresh()
    end)

    self:Refresh()
    return scroll
end

function DevPanel:_buildCommands(content, y)
    local hdr = Theme:SectionHeader(content, "Diagnostics", "gold")
    hdr:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y)
    y = y - 18

    local div = Theme:CreateDivider(content)
    div:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y + 2)
    div:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y + 2)
    y = y - 10

    local DC = AA.DevConsole
    self._rows = {}
    for _, entry in ipairs((DC and DC.COMMANDS) or {}) do
        local btn = Theme:CreateButton(content, entry.label, 150, 22)
        btn:SetPoint("TOPLEFT", content, "TOPLEFT", 12, y)
        btn:SetScript("OnClick", function()
            local ok, err = AA.DevConsole:Run(entry.cmd)
            if not ok then
                AA.Log:Warn("Developer", "%s: %s.", entry.label, tostring(err))
            end
            -- Immediate, so the colour flips on the click rather than up to a
            -- second later when the refresh tick comes round.
            DevPanel:Refresh()
        end)

        local note = content:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(note, 10, "text_dim")
        note:SetPoint("LEFT", btn, "RIGHT", 12, 0)
        note:SetPoint("RIGHT", content, "RIGHT", -8, 0)
        note:SetJustifyH("LEFT")
        note:SetText(entry.note or "")

        self._rows[#self._rows + 1] = { entry = entry, btn = btn }
        y = y - ROW_H
    end

    return y - 8
end

-- Engine debug toggles, moved here from the engine's Admin tab (owner, 2026-08-10).
-- Each is an engine `saved` var registered in aa/systems/engine_settings.lua, so
-- the checkbox reads/writes through the same dual-write bridge everything on the
-- Combat page uses: LS:Get reads live engine state, LS:Set applies it on the next
-- tick AND persists it. The dropdowns from admin.lua (debug categories, profiler
-- sort) are NOT toggles and are left for a later pass.
local ENGINE_TOGGLES = {
    { var = "debug_drawings",        label = "Debug drawings (circles under players)" },
    { var = "debug_alerts",          label = "Debug alerts" },
    { var = "debug_prints",          label = "Debug prints" },
    { var = "debug_stack",           label = "Show debug stack" },
    { var = "arena_auto_mana_track", label = "Arena auto mana track" },
}

function DevPanel:_buildEngineToggles(content, y)
    local hdr = Theme:SectionHeader(content, "Engine debug", "gold")
    hdr:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y)
    y = y - 18

    local div = Theme:CreateDivider(content)
    div:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y + 2)
    div:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y + 2)
    y = y - 10

    local LS = AA.EngineSettings
    self._toggles = {}
    for _, t in ipairs(ENGINE_TOGGLES) do
        local box = Theme:CreateCheckbox(content, t.label)
        box:SetPoint("TOPLEFT", content, "TOPLEFT", 12, y)
        box:SetChecked(LS and LS:Get(t.var) and true or false)
        box:OnChanged(function(on)
            if LS then LS:Set(t.var, on and true or false) end
        end)
        -- The engine (and any future control) can flip these, so Refresh
        -- re-reads live state -- the panel's OnUpdate polls it twice a second.
        self._toggles[#self._toggles + 1] = { box = box, var = t.var }
        y = y - ROW_H
    end

    return y - 8
end

-- Anything the catalogue does not list. The dispatcher takes the raw argument
-- string, so this reaches every registered command, not just the diagnostics.
function DevPanel:_buildFreeform(content, y)
    local hdr = Theme:SectionHeader(content, "Run a command", "gold")
    hdr:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y)
    y = y - 18

    local div = Theme:CreateDivider(content)
    div:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y + 2)
    div:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y + 2)
    y = y - 12

    local box = Theme:CreateInput(content, 220, 24)
    box:SetPoint("TOPLEFT", content, "TOPLEFT", 12, y)

    local run = Theme:CreateButton(content, "Run", 70, 22)
    run:SetPoint("LEFT", box, "RIGHT", 8, 0)

    local result = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(result, 10, "text_dim")
    result:SetPoint("TOPLEFT", content, "TOPLEFT", 12, y - 28)
    result:SetPoint("RIGHT", content, "RIGHT", -8, 0)
    result:SetJustifyH("LEFT")
    result:SetWordWrap(true)

    local function fire()
        local text = box:GetText() or ""
        text = text:gsub("^%s+", ""):gsub("%s+$", "")
        if text == "" then return end
        local ok, err = AA.DevConsole:Run(text)
        if ok then
            result:SetText("Ran: " .. text)
            result:SetTextColor(c("green"))
        else
            result:SetText("Failed: " .. tostring(err))
            result:SetTextColor(c("red"))
        end
        box:ClearFocus()
    end

    run:SetScript("OnClick", fire)
    box:SetScript("OnEnterPressed", fire)
    box:SetScript("OnEscapePressed", function(self_) self_:ClearFocus() end)

    return y - 52
end

-- RED while running, GREEN while idle (owner, 2026-08-05). Read live rather
-- than tracked: the command modules own these flags and flip them themselves --
-- profiler stacks, for one, turns the plain profiler on too -- so anything we
-- cached here would drift out of step with the engine.
function DevPanel:Refresh()
    -- Engine can flip these itself, so re-read live state each poll. Independent
    -- of the command rows below, which need AA.DevConsole.
    local LS = AA.EngineSettings
    if LS and self._toggles then
        for _, t in ipairs(self._toggles) do
            t.box:SetChecked(LS:Get(t.var) and true or false)
        end
    end

    local DC = AA.DevConsole
    if not DC or not self._rows then return end
    for _, row in ipairs(self._rows) do
        row.btn:SetColor(DC:IsRunning(row.entry) and "red" or "green")
    end
end

-- ===================== the gate =====================
--
-- Idempotent in both directions, matching lists.lua: RegisterPanel already
-- refuses a duplicate, and the flag is what stops churn on every event fire.
local registered = false

local function evaluate()
    if not AA.MainWindow then return end
    local allowed = (AA.Admins and AA.Admins:IsAdmin()) or false
    if allowed and not registered then
        AA.MainWindow:RegisterPanel("Developer", DevPanel, true)
        registered = true
        AA.Log:Debug("Developer", "Dev panel registered for %s.",
            tostring(AA.Admins:CurrentUser()))
    elseif not allowed and registered then
        AA.MainWindow:UnregisterPanel("Developer")
        registered = false
        AA.Log:Debug("Developer", "Dev panel removed (not an admin session).")
    end
end

AA.Panels = AA.Panels or {}
AA.Panels.Developer = DevPanel

evaluate()

if AA.Events then
    AA.Events:On("LOGIN_SUCCESS", evaluate)
    AA.Events:On("SESSION_EXPIRED", evaluate)
    AA.Events:On("SESSION_DISCONNECTED", evaluate)
end

return DevPanel
