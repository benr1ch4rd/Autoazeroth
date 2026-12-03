-- aa/scripts/petbattle/panel.lua
-- The "Pet Battles" tab -- battle-master picker, live status and the three
-- heal-source toggles.
--
-- SESSION COUNTERS ARE NOT HERE. They are registered by script.lua through
-- AA.StatsAdd and appear under "Pet Battles" on the STATS tab (owner,
-- 2026-08-19). This panel shows only what it is doing right now.
--
-- The encounter PICKER landed 2026-08-19 (owner: "a dropdown of all pet battle
-- masters, with a Team loaded for that master"). Still deliberately absent: any
-- strategy-authoring or ability-editing UI. Masters are DATA
-- (aa/data/petbattle.lua) -- adding one is npc id, map, measured position,
-- gossip id, team and script -- so this panel only ever SELECTS, never authors.
-- See the plan this was built from (docs/superpowers/plans/2026-08-18-
-- petbattle-bakhushek-powerlevel.md, Task 8).
--
-- Built on AA.UI, per docs/script-authoring.md sections 10-11 (a script author's
-- panel must stay inside AA.UI; AA.Theme is an engine internal). THE EXCEPTION
-- THIS HEADER USED TO DOCUMENT IS GONE (2026-08-21): the team preview needed a
-- texture primitive AA.UI did not have, so it drew its pet icons and ability
-- strip with raw CreateFrame/CreateTexture and this note said "if AA.UI ever
-- grows an icon widget, that block should move onto it". AA.UI.Icon now exists
-- -- this panel's rows were the case that motivated it -- and the block has
-- moved onto it. There is no AA.Theme reach left in this file.
-- Every AA.Config:Get below carries an explicit default -- V2 has
-- no RegisterDefaults, so a bare Get returns nil and the control renders
-- empty (docs/script-authoring.md, and aa/scripts/fishing/panel.lua's own
-- header note).
--
-- Registered by the SCRIPT, not here -- see script.lua's footer note on why
-- a panel that registered itself would leave a dead tab behind after unload.
local Host, AA = ...

local Panel = { frame = nil }

-- ---------------------------------------------------------------------------
-- Formatters. Local to the panel: these are presentation, and putting them in
-- the FSM would make GetStats return strings, which the offline tests compare
-- numerically.
-- ---------------------------------------------------------------------------

-- "1h 23m" / "4m 05s" / "12s". Seconds are dropped past an hour -- at that
-- scale they are noise and they make the line jitter every refresh.
local function fmtDuration(sec)
    sec = tonumber(sec) or 0
    if sec < 0 then sec = 0 end
    local h = math.floor(sec / 3600)
    local m = math.floor((sec % 3600) / 60)
    local s = math.floor(sec % 60)
    if h > 0 then return string.format("%dh %02dm", h, m) end
    if m > 0 then return string.format("%dm %02ds", m, s) end
    return string.format("%ds", s)
end

-- Height of one team row: a 28px pet icon with a 16px ability strip tucked
-- under the name beside it.
local TEAM_ROW_H = 32

-- Name tints for the two states a team slot can be in. Red is reserved for
-- MISSING because that is the one the owner has to act on -- everything else on
-- this panel stays in the neutral text colours.
local QUALITY_OWNED   = { 0.88, 0.88, 0.88 }
local QUALITY_MISSING = { 1.00, 0.38, 0.38 }

function Panel:_buildHeader(f, y)
    local header = AA.UI.Heading(f, { label = "Pet Battles" })
    header:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    y = y - 20
    local div = AA.UI.Divider(f)
    div:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    div:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, y)
    y = y - 12
    return y
end

function Panel:_buildStatus(f, y)
    local sub = AA.UI.Heading(f, { label = "Live Status", size = 12 })
    sub:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    y = y - 20

    local state = AA.UI.Label(f, { label = "State: --", size = 11, color = "text_secondary", wrap = false })
    state:SetPoint("TOPLEFT", f, "TOPLEFT", 14, y)
    self.stateText = state
    y = y - 16

    -- COUNTERS LIVE ON THE STATS TAB, NOT HERE (owner 2026-08-19: "they should
    -- be in the STATS menu under scripts"). script.lua registers them through
    -- AA.StatsAdd. This panel keeps only what is operational -- what it is doing
    -- right now -- so the two never show the same number in two places and
    -- disagree.
    local stats = AA.UI.Label(f, { label = "Battles: 0  |  Time: 0s", size = 11,
        color = "text_secondary", wrap = false })
    stats:SetPoint("TOPLEFT", f, "TOPLEFT", 14, y)
    self.statsText = stats
    y = y - 24

    local div = AA.UI.Divider(f)
    div:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    div:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, y)
    y = y - 12
    return y
end

function Panel:_buildHealing(f, y)
    local sub = AA.UI.Heading(f, { label = "Healing", size = 12 })
    sub:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    y = y - 20

    -- PER-MASTER, so the label is filled in at refresh with whichever stable
    -- master the SELECTED encounter actually has -- Tirren belongs to Bakhushek,
    -- not to the script (owner, 2026-08-19). A master with none says so, and the
    -- farm falls through to bandages / Revive, which work anywhere.
    local stableCb = AA.UI.Checkbox(f, {
        label = "Heal at Stable Master",
        value = AA.Config:Get("petbattle.use_stable_master", true),
        onChange = function(v) AA.Config:Set("petbattle.use_stable_master", v) end,
    })
    stableCb:SetPoint("TOPLEFT", f, "TOPLEFT", 14, y)
    self.stableCb = stableCb
    y = y - 20

    local stableNote = AA.UI.Label(f, { label = "", size = 10, color = "text_dim" })
    stableNote:SetPoint("TOPLEFT", f, "TOPLEFT", 30, y)
    stableNote:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    self.stableNote = stableNote
    y = y - 20

    local bandageCb = AA.UI.Checkbox(f, {
        label = "Use Battle Pet Bandages",
        value = AA.Config:Get("petbattle.use_bandages", true),
        onChange = function(v) AA.Config:Set("petbattle.use_bandages", v) end,
    })
    bandageCb:SetPoint("TOPLEFT", f, "TOPLEFT", 14, y)
    y = y - 24

    local reviveCb = AA.UI.Checkbox(f, {
        label = "Use Revive Battle Pets",
        value = AA.Config:Get("petbattle.use_revive_spell", true),
        onChange = function(v) AA.Config:Set("petbattle.use_revive_spell", v) end,
    })
    reviveCb:SetPoint("TOPLEFT", f, "TOPLEFT", 14, y)
    y = y - 26

    -- WHEN to heal, as opposed to the three checkboxes above, which are WHICH
    -- source. The farm used to heal only on a DEATH; this pre-empts it.
    local hpInput = AA.UI.Input(f, {
        label = "Heal when a carry drops below (%)",
        value = AA.Config:Get("petbattle.heal_below_pct", 50),
        numeric = true,
        maxLength = 3,
        min = 0,
        max = 100,
        width = 80,
        onChange = function(v) AA.Config:Set("petbattle.heal_below_pct", v) end,
    })
    hpInput:SetPoint("TOPLEFT", f, "TOPLEFT", 14, y)
    y = y - 26

    local hpNote = AA.UI.Label(f, {
        label = "0 = only heal once a pet has died. Healing early costs seconds;"
            .. " a lost battle costs a full cycle.",
        size = 10, color = "text_dim" })
    hpNote:SetPoint("TOPLEFT", f, "TOPLEFT", 14, y)
    hpNote:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    y = y - 32

    -- Exposed 2026-08-19: this used to be a hidden constant of 20, which an
    -- overnight farm blew through in an hour and then quietly stopped using the
    -- stable master. A spending limit the user cannot see or change is a trap,
    -- not a safeguard -- so it is a control, and it can be turned off.
    local capInput = AA.UI.Input(f, {
        label = "Max stable-master revives per session",
        value = AA.Config:Get("petbattle.max_heal_purchases", 0),
        numeric = true,
        maxLength = 5,
        min = 0,
        max = 99999,
        width = 80,
        onChange = function(v) AA.Config:Set("petbattle.max_heal_purchases", v) end,
    })
    capInput:SetPoint("TOPLEFT", f, "TOPLEFT", 14, y)
    y = y - 26

    local capNote = AA.UI.Label(f, {
        label = "0 = unlimited (default). The farm stops at the level above, not on gold spent -- see the Stats tab for what it cost.",
        size = 10, color = "text_dim" })
    capNote:SetPoint("TOPLEFT", f, "TOPLEFT", 14, y)
    capNote:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    y = y - 26

    local div = AA.UI.Divider(f)
    div:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    div:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, y)
    y = y - 12
    return y
end

function Panel:_buildStopLevel(f, y)
    local sub = AA.UI.Heading(f, { label = "Stop Condition", size = 12 })
    sub:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    y = y - 20

    local input = AA.UI.Input(f, {
        label = "Stop at character level",
        value = AA.Config:Get("petbattle.stop_at_level", 90),
        numeric = true,
        maxLength = 3,
        min = 0,
        max = 999,
        width = 80,
        onChange = function(v) AA.Config:Set("petbattle.stop_at_level", v) end,
    })
    input:SetPoint("TOPLEFT", f, "TOPLEFT", 14, y)
    y = y - 26

    local note = AA.UI.Label(f, { label = "Stop at character level (0 = never stop).",
        size = 10, color = "text_dim" })
    note:SetPoint("TOPLEFT", f, "TOPLEFT", 14, y)
    note:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    y = y - 26

    local div = AA.UI.Divider(f)
    div:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    div:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, y)
    y = y - 12
    return y
end

-- Battle-master picker (owner 2026-08-19). Was a read-only line naming
-- Encounters[1]; the registry has always been a LIST, so the single line was
-- the only thing making a second master invisible.
--
-- A master with no battle script is LISTED BUT NOT SELECTABLE, labelled with
-- the reason. Hiding it entirely would make a half-added master look like a
-- typo in the data file; showing it greyed says "known, not ready yet". The
-- team lives beside the script in the same record, so "no script" and "no team"
-- are one condition -- see PetBattle.IsRunnable, which this shares rather than
-- re-deriving.
function Panel:_buildEncounter(f, y)
    local sub = AA.UI.Heading(f, { label = "Battle Master", size = 12 })
    sub:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    y = y - 22

    local list = (AA.PetBattleData and AA.PetBattleData.Encounters) or {}
    local runnable = AA.PetBattle and AA.PetBattle.IsRunnable
    local options, hasRunnable = {}, false
    for i = 1, #list do
        local e = list[i]
        local ok = runnable and runnable(e)
        if ok then hasRunnable = true end
        options[#options + 1] = {
            key = e.key,
            -- The reason travels IN THE LABEL. AA.UI.Dropdown gained a real
            -- `disabled` row state on 2026-09-07 (it is Theme-backed now), but
            -- this stays label-based ON PURPOSE: a greyed row says "not now"
            -- without saying WHY, and "no script yet" is the whole answer. The
            -- onChange rejection + snap-back below is still what enforces it.
            label = ok and tostring(e.name)
                or (tostring(e.name) .. "  (no script yet)"),
        }
    end

    if #options == 0 then
        local none = AA.UI.Label(f, { label = "No battle masters configured.",
            size = 11, color = "text_dim" })
        none:SetPoint("TOPLEFT", f, "TOPLEFT", 14, y)
        return y - 22
    end

    local current = AA.Config:Get("petbattle.encounter", "bakhushek")
    -- FORWARD-DECLARED. `local dd = AA.UI.Dropdown(... onChange = function() dd
    -- ... end)` does NOT work: the local is not in scope until the statement
    -- finishes, so `dd` inside the closure would resolve to a nil global and the
    -- snap-back below would silently do nothing.
    local dd
    dd = AA.UI.Dropdown(f, {
        options = options,
        value = current,
        width = 220,
        tooltip = "Which battle master to farm. Entries marked \"no script yet\""
            .. " have no battle script, so they have no team and cannot be run.",
        onChange = function(v)
            local pick
            for i = 1, #list do if list[i].key == v then pick = list[i] end end
            if not (runnable and runnable(pick)) then
                AA.Log:Warn("PetBattle",
                    "%s has no battle script, so it cannot be selected.", tostring(v))
                -- Snap the control back, or it would keep displaying a master
                -- the FSM will never run.
                if dd and dd.SetValue then pcall(function() dd:SetValue(current) end) end
                return
            end
            current = v
            AA.Config:Set("petbattle.encounter", v)
            AA.Config:Save()
            -- Changing target mid-run would leave the FSM walking to the old
            -- master with the new one's team half-loaded, so stop cleanly and
            -- let the user start again.
            if AA.PetBattle and AA.PetBattle._running then
                AA.PetBattle:Stop("battle master changed")
            end
            Panel:Refresh()
        end,
    })
    dd:SetPoint("TOPLEFT", f, "TOPLEFT", 14, y)
    y = y - 30

    -- TEAM PREVIEW (owner 2026-08-19): "icons of the team pets, as well as what
    -- spells each pet has, and the pets that are MISSING from that team".
    --
    -- A POOL of three rows built once and repopulated, never rebuilt. Refresh
    -- runs about once a second while the tab is open, and creating frames there
    -- leaks them -- rotations.lua carries the same warning about its row rebuild.
    -- Three because a pet battle team is at most three; unused rows hide.
    self.teamRows = {}
    for i = 1, 3 do
        local row = CreateFrame("Frame", nil, f)
        row:SetPoint("TOPLEFT", f, "TOPLEFT", 14, y)
        row:SetPoint("RIGHT", f, "RIGHT", -12, 0)
        row:SetHeight(TEAM_ROW_H)

        -- AA.UI.Icon, not a hand-rolled CreateTexture: it already draws the
        -- trimmed square (the default border cropped off, same treatment as
        -- RowControls' badges) and it owns the SetIcon/SetDesaturated/
        -- SetVertexColor/SetTooltip surface this preview repaints through.
        local icon = AA.UI.Icon(row, { size = 28 })
        icon:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
        row.icon = icon

        local name = AA.UI.Label(row, { size = 11 })
        name:SetPoint("TOPLEFT", icon, "TOPRIGHT", 6, -1)
        name:SetPoint("RIGHT", row, "RIGHT", 0, 0)
        row.nameText = name

        -- Ability strip under the name. Six is the journal's maximum kit.
        row.abilities = {}
        for a = 1, 6 do
            local btn = AA.UI.Icon(row, { size = 16 })
            btn:SetPoint("TOPLEFT", icon, "TOPRIGHT", 6 + (a - 1) * 19, -15)
            btn:Hide()
            row.abilities[a] = btn
        end

        row:Hide()
        self.teamRows[i] = row
        y = y - TEAM_ROW_H - 2
    end

    -- SET TEAM (owner 2026-08-19): "a button next to the pets which then sorts
    -- the team out and the abilities".
    --
    -- Calls AA.PBTeam.Load, which is the SAME code the FSM runs at the start of
    -- every farm -- pets into slots, then the ability loadout derived from the
    -- master's own script. Doing it by hand is useful before starting: you see
    -- the team you are about to fight with, and any conflict warning, without
    -- committing to a run.
    local setBtn = AA.UI.Button(f, {
        label = "Set Team",
        width = 90,
        height = 20,
        tooltip = "Load this master's pets into your battle slots and set each"
            .. " pet's abilities to the ones its strategy uses.",
        onClick = function() Panel:_setTeam() end,
    })
    setBtn:SetPoint("TOPLEFT", f, "TOPLEFT", 14, y)
    self.setTeamBtn = setBtn
    y = y - 24

    -- One line for anything the preview could not fit -- a team of more than
    -- three, or a resolution failure with no species to draw -- and the result
    -- of the last Set Team.
    local teamNote = AA.UI.Label(f, { label = "", size = 10, color = "text_dim" })
    teamNote:SetPoint("TOPLEFT", f, "TOPLEFT", 14, y)
    teamNote:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    self.teamNote = teamNote
    y = y - 18

    if not hasRunnable then
        local warn = AA.UI.Label(f, {
            label = "None of the configured masters has a battle script yet.",
            size = 10, color = "text_dim" })
        warn:SetPoint("TOPLEFT", f, "TOPLEFT", 14, y)
        y = y - 18
    end
    return y
end

function Panel:Create(parent)
    local scroll, f, setHeight = AA.UI.ScrollFrame(parent)

    local y = -8
    y = self:_buildHeader(f, y)
    -- Target first: which master is selected changes what every figure below it
    -- means, so it reads top-down as "who -> how it is going -> settings".
    y = self:_buildEncounter(f, y)
    y = self:_buildStatus(f, y)
    y = self:_buildHealing(f, y)
    y = self:_buildStopLevel(f, y)

    setHeight(-y + 12)
    self.frame = scroll
    self:Refresh()
    return scroll
end

-- Called about once a second while this tab is the visible one --
-- aa/core/load_engine.lua's panel ticker, already pcall-guarded there, per
-- docs/script-authoring.md section 10. Hidden panels cost nothing. Also
-- called once directly from Create above, so the very first paint is live
-- rather than showing the placeholder text until the first tick.
function Panel:Refresh()
    if not (self.frame and AA.PetBattle) then return end

    local state = AA.PetBattle:GetState()
    if self.stateText then
        self.stateText:SetText("State: " .. tostring(state or "--"))
    end

    local stats = AA.PetBattle:GetStats()

    -- Progress at a glance only. Everything else is on the Stats tab.
    if self.statsText then
        self.statsText:SetText(string.format("Battles: %d  |  Time: %s",
            stats.battles or 0, fmtDuration(stats.elapsed)))
    end

    self:_refreshTeam()

    -- Name the stable master this MASTER has, or say it has none.
    if self.stableNote then
        local enc = AA.PetBattle.SelectedEncounter and AA.PetBattle:SelectedEncounter()
        local h = enc and enc.healer
        if h then
            self.stableNote:SetText(tostring(h.name or "a stable master")
                .. " stands beside this master.")
        else
            self.stableNote:SetText("This master has no stable master nearby --"
                .. " bandages and Revive Battle Pets will be used instead.")
        end
    end
end

-- Apply the selected master's team + abilities on demand (the Set Team button).
--
-- REFUSES DURING A BATTLE. C_PetJournal's loadout writes are rejected mid-fight,
-- and the failure is silent -- the call returns, nothing changes, and the panel
-- would cheerfully report success. Better to say why and let the user press it
-- again in a moment.
--
-- The result is reported IN THE PANEL, not just the log: this is a button the
-- user pressed, so the answer belongs where they are looking. Warnings are
-- surfaced too -- an ability conflict means the strategy will not press what you
-- expect, and that is exactly the sort of thing that otherwise goes unnoticed
-- until a farm underperforms for an hour.
function Panel:_setTeam()
    local PB = AA.PetBattle
    local enc = PB and PB.SelectedEncounter and PB:SelectedEncounter()
    if not enc then
        if self.teamNote then self.teamNote:SetText("|cffff6161No master selected.|r") end
        return
    end

    local api = AA.PBApi
    if api and api.IsInBattle and api.IsInBattle() then
        if self.teamNote then
            self.teamNote:SetText("|cffff6161Cannot change pets during a battle -- try again after this fight.|r")
        end
        return
    end

    if not (AA.PBTeam and AA.PBTeam.Load) then
        if self.teamNote then self.teamNote:SetText("|cffff6161AA.PBTeam is not loaded.|r") end
        return
    end

    local ok, res = pcall(AA.PBTeam.Load, enc)
    if not ok then
        AA.Log:Error("PetBattle", "Set Team raised an error: %s", tostring(res))
        if self.teamNote then self.teamNote:SetText("|cffff6161Set Team failed -- see the log.|r") end
        return
    end

    self:_refreshTeam()   -- repaint first, so the rows agree with the message

    if res and res.ok then
        local msg = string.format("|cff4ade80Team set for %s.|r", tostring(enc.name))
        if res.warnings and #res.warnings > 0 then
            msg = msg .. string.format(" |cffe0b83a%d warning%s -- see the log.|r",
                #res.warnings, #res.warnings == 1 and "" or "s")
            for _, w in ipairs(res.warnings) do AA.Log:Warn("PetBattle", "Team: %s", tostring(w)) end
        end
        if self.teamNote then self.teamNote:SetText(msg) end
        AA.Log:Info("PetBattle", "Team set for %s.", tostring(enc.name))
    else
        local why = (res and res.reason) or "unknown"
        if self.teamNote then
            self.teamNote:SetText("|cffff6161Could not set team: " .. tostring(why) .. "|r")
        end
        AA.Log:Warn("PetBattle", "Set Team failed: %s.", tostring(why))
    end
    -- The button's own message must survive the next tick, or a once-a-second
    -- refresh would wipe it before it is read.
    self._noteHoldUntil = ((GetTime and GetTime()) or 0) + 8
end

-- Repaint the team preview from AA.PBTeam.Inspect. Pooled rows, so this only
-- ever sets textures and text -- see the pool note in _buildEncounter.
--
-- Rebuilt on every refresh rather than only on a master change: pet levels rise
-- while the farm runs, and a pet the player buys or cages mid-session flips a
-- row between owned and missing with no event this panel listens for.
function Panel:_refreshTeam()
    if not self.teamRows then return end
    local enc = AA.PetBattle.SelectedEncounter and AA.PetBattle:SelectedEncounter()
    local rows = (AA.PBTeam and AA.PBTeam.Inspect and enc) and AA.PBTeam.Inspect(enc) or {}

    local missing = 0
    for i = 1, #self.teamRows do
        local row, data = self.teamRows[i], rows[i]
        if not data then
            row:Hide()
        else
            row:Show()
            row.icon:SetIcon(data.icon or 134400)   -- ? mark when unknown
            -- MISSING PETS ARE DESATURATED AND RED, not hidden: the owner asked
            -- to SEE what is missing, and an absent row would look like a team
            -- of two rather than a team with a hole in it.
            local owned = data.owned and true or false
            row.icon:SetDesaturated(not owned)   -- pcall'd inside AA.UI.Icon
            local c = owned and QUALITY_OWNED or QUALITY_MISSING
            row.nameText:SetTextColor(c[1], c[2], c[3])

            local label = tostring(data.name or "?")
            if owned then
                if data.level then label = label .. "  |cff888888L" .. tostring(data.level) .. "|r" end
            else
                missing = missing + 1
                label = label .. "  |cffff6161(missing"
                    .. (data.reason and (": " .. tostring(data.reason)) or "") .. ")|r"
            end
            row.nameText:SetText(label)

            for a = 1, #row.abilities do
                local btn, ab = row.abilities[a], data.abilities and data.abilities[a]
                if not ab then
                    btn:Hide()
                else
                    btn:Show()
                    btn:SetIcon(ab.icon or 134400)
                    -- The script's OWN abilities stay bright; the rest of the
                    -- kit dims. That distinction is the useful one -- it shows
                    -- at a glance which spells this strategy actually presses.
                    if ab.wanted then
                        btn:SetVertexColor(1, 1, 1, 1)
                        btn:SetDesaturated(false)
                    else
                        btn:SetVertexColor(0.55, 0.55, 0.55, 1)
                        btn:SetDesaturated(true)
                    end
                    -- SetTooltip, not a hand-wired GameTooltip: these six frames
                    -- are a POOL re-filled on every refresh, so the hover text
                    -- has to be re-settable rather than captured once. AA.UI.Icon
                    -- reads the current value at hover time for exactly this
                    -- case, and the tooltip lands in AA's own style instead of
                    -- Blizzard's.
                    btn:SetTooltip(ab.wanted and "Used by this strategy"
                        or "Not used by this strategy", tostring(ab.name))
                end
            end
        end
    end

    -- A Set Team result OWNS this line for a few seconds. Without the hold, the
    -- ~1s refresh would overwrite the answer to a button press before it could
    -- be read -- the press would look like it did nothing, which is precisely
    -- the complaint this panel already had once.
    local held = self._noteHoldUntil and ((GetTime and GetTime()) or 0) < self._noteHoldUntil
    if self.teamNote and not held then
        if missing > 0 then
            self.teamNote:SetText(string.format(
                "%d pet%s missing -- this master cannot run until you own %s.",
                missing, missing == 1 and "" or "s", missing == 1 and "it" or "them"))
        elseif #rows == 0 then
            self.teamNote:SetText("No team configured for this master.")
        else
            self.teamNote:SetText("")
        end
    end

    -- Nothing to set when a pet is missing -- Load would fail on resolution and
    -- the button would only ever produce an error the row already shows.
    if self.setTeamBtn then
        local usable = (#rows > 0 and missing == 0)
        if usable then self.setTeamBtn:Enable() else self.setTeamBtn:Disable() end
    end
end

-- DELIBERATELY DOES NOT REGISTER ITSELF. Pet Battles is a SCRIPT, so its tab
-- appears when the script is loaded and disappears when it is unloaded --
-- the same contract Fishing and World Quests use. script.lua owns the
-- Register/Unregister pair; a panel that registered itself here would leave
-- a dead tab behind after an unload.
AA.PetBattlePanel = Panel
return Panel
