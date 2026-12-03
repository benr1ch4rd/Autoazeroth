-- aa/ui/panels/lists.lua
-- The Lists tab: an index of every spell/id list, each opening its own editor
-- window (aa/ui/lists_widget.lua).
--
-- DEV-ONLY. The tab is not merely hidden for non-admins -- it is NEVER
-- REGISTERED, so it does not exist in MainWindow's panel registry, does not
-- render a nav button, and cannot be reached by selecting a tab index. The gate
-- lives in aa/core/admins.lua and fails closed; see the bottom of this file for
-- the register/unregister wiring and why it is event-driven.
--
-- WHY EVENT-DRIVEN: bootstrap loads panels (section 3) BEFORE it starts auth
-- (section 4), so at load time AA.Auth:GetDiscordUsername() is nil for
-- everybody, admin included. Deciding once here would mean the tab never
-- appears. Re-evaluating on LOGIN_SUCCESS is what makes it appear for an admin
-- and, just as importantly, re-evaluating on SESSION_EXPIRED is what takes it
-- away again.
local Host, AA = ...

local Theme = AA.Theme
local c = Theme.c

local ListsPanel = { name = "Lists" }

local ROW_H = 26

function ListsPanel:Create(parent)
    local scroll, content, setHeight = Theme:CreateScrollFrame(parent)
    self.frame = scroll
    self.content = content
    self._rows = {}

    local y = -6

    local who = AA.Admins and AA.Admins:CurrentUser() or "unknown"
    local banner = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(banner, 10, "yellow")
    banner:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y)
    banner:SetPoint("RIGHT", content, "RIGHT", -6, 0)
    banner:SetJustifyH("LEFT")
    banner:SetWordWrap(true)
    banner:SetText("DEV PANEL -- visible to " .. tostring(who)
        .. " only. Lists are stored per character in this profile's config.")
    y = y - 30

    local intro = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(intro, 10, "text_dim")
    intro:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y)
    intro:SetPoint("RIGHT", content, "RIGHT", -6, 0)
    intro:SetJustifyH("LEFT")
    intro:SetWordWrap(true)
    intro:SetText("Every list starts on the read-only Master profile, which is the "
        .. "shipped defaults. Press New inside a list to make an editable copy.")
    y = y - 30

    for _, section in ipairs(AA.ListCatalog or {}) do
        y = self:_buildSection(content, section, y)
    end

    setHeight(-y + 12)
    self:Refresh()
    return scroll
end

-- One section header plus a row per list. Split out of Create so neither
-- function goes anywhere near the PUC-Lua local ceiling as lists are added.
function ListsPanel:_buildSection(content, section, y)
    local h = Theme:SectionHeader(content, section.section, "gold")
    h:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y)
    y = y - 18

    local div = Theme:CreateDivider(content)
    div:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y + 2)
    div:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y + 2)
    y = y - 8

    for _, def in ipairs(section.lists) do
        local btn = Theme:CreateButton(content, def.text, 180, 22)
        btn:SetPoint("TOPLEFT", content, "TOPLEFT", 12, y)
        btn:SetScript("OnClick", function()
            -- Guarded so a missing widget module reports itself instead of
            -- throwing an anonymous error out of a button handler.
            if not AA.ListWindow then
                AA.Log:Error("Lists", "The list widget module is not loaded.")
                return
            end
            AA.ListWindow:Open(def)
        end)

        local info = content:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(info, 10, "text_secondary")
        info:SetPoint("LEFT", btn, "RIGHT", 12, 0)
        info:SetPoint("RIGHT", content, "RIGHT", -8, 0)
        info:SetJustifyH("LEFT")

        self._rows[#self._rows + 1] = { def = def, info = info }
        y = y - ROW_H
    end

    return y - 10
end

-- "Master (read-only)  --  142 entries". Recomputed on the panel refresh tick
-- so closing a list window shows the new counts without a tab switch.
function ListsPanel:Refresh()
    if not self.frame or not self._rows then return end
    for _, row in ipairs(self._rows) do
        local var = row.def.var
        local profile = AA.Lists:ActiveProfile(var)
        local count = AA.Lists:EntryCount(var)
        local isMaster = (profile == AA.Lists.MASTER)

        -- "0 entries" would be a LIE for these two. A lazy list has no rows
        -- until an instance is picked inside the window, and a dataOptional list
        -- is empty when its generated data file is not in this bundle at all.
        -- Both must read as "not loaded", because an entry count is a statement
        -- about the data and neither of these has any data to count.
        if row.def.lazy == "profession" then
            -- The recipe count is already on the button; the file is read on open.
            row.info:SetText("read-only -- open to browse recipes")
            row.info:SetTextColor(c("text_dim"))
        elseif row.def.lazy then
            row.info:SetText("browse -- open to pick an instance")
            row.info:SetTextColor(c("text_dim"))
        elseif isMaster and row.def.dataOptional
            and type(AA.ListDefaults and AA.ListDefaults[row.def.defaults]) ~= "table" then
            row.info:SetText("not loaded -- no '" .. tostring(row.def.defaults)
                .. "' data file in this bundle")
            row.info:SetTextColor(c("yellow"))
        else
            row.info:SetText(string.format("%s%s  --  %d %s",
                tostring(profile),
                isMaster and " (read-only)" or "",
                count,
                count == 1 and "entry" or "entries"))
            row.info:SetTextColor(c(isMaster and "text_dim" or "text_secondary"))
        end
    end
end

-- ===================== the gate =====================
--
-- Registration is idempotent in BOTH directions. MainWindow:RegisterPanel
-- already refuses a duplicate name, but the local flag is what stops an
-- unregister/re-register churn on every event fire.
local registered = false

local function evaluate()
    if not AA.MainWindow then return end
    local allowed = (AA.Admins and AA.Admins:IsAdmin()) or false
    if allowed and not registered then
        AA.MainWindow:RegisterPanel("Lists", ListsPanel, true)
        registered = true
        AA.Log:Debug("Lists", "Dev panel registered for %s.",
            tostring(AA.Admins:CurrentUser()))
    elseif not allowed and registered then
        AA.MainWindow:UnregisterPanel("Lists")
        registered = false
        AA.Log:Debug("Lists", "Dev panel removed (not an admin session).")
    end
end

AA.Panels = AA.Panels or {}
AA.Panels.Lists = ListsPanel

-- At load this is essentially always "no" -- see the file header. It runs
-- anyway so that a /reload with an already-resumed session is not left waiting
-- on an event that has already fired.
evaluate()

if AA.Events then
    AA.Events:On("LOGIN_SUCCESS", evaluate)
    AA.Events:On("SESSION_EXPIRED", evaluate)
    AA.Events:On("SESSION_DISCONNECTED", evaluate)
end

return ListsPanel
