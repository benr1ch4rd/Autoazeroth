-- aa/ui/panels/settings.lua
-- Sub-tabs: General (Anti-AFK + toasts), Combat, Inventory, Draws, Logging,
-- Travel (mounts, stuck recovery, and the path overlay toggle), Profiles.
--
-- Window density and Reset Position were removed on owner instruction
-- (2026-07-29): the window is Dashboard-sized, full stop. Logging out lives on
-- the main window's own Logout button, so it is not duplicated here.
--
-- LOAD ENGINE was removed on owner instruction (2026-07-29): clicking Load on an
-- ADVANCED rotation is what brings the engine up now, so a separate manual
-- button was a second way to do the same thing. See aa/core/engine_bridge.lua.
--
-- The Profiles section is a VERBATIM port of V1's gui/panels/settings.lua
-- addCharacterSection (its General > Profiles sub-page) -- same strings, same
-- sizes, same offsets, same scroll-list behaviour. Only two things differ, both
-- forced: V1's unicode ellipsis and em-dash become "..." and "--" (V2 enforces
-- ASCII source, see
-- tools/check_ascii.py), and V1's SettingsPanel:RebuildAll() becomes
-- Settings:Refresh(), which is V2's equivalent -- it re-syncs every control on
-- the page from the config that was just copied in.
local Host, AA = ...

local Theme = AA.Theme
local c = Theme.c

-- The search box at the top of the panel (aa/ui/settings_search.lua). Loaded
-- here rather than from load_engine.lua so the panel owns its one helper; a
-- failed load only costs the search row, never the panel.
if not AA.SettingsSearch and AA.ROOT and Host and Host.Require then
    pcall(function() Host:Require(AA.ROOT .. "aa/ui/settings_search.lua", AA) end)
end

local Settings = { name = "Settings" }

-- === WHICH GAME ARE WE ON? ==============================================
--
-- The one question the pages below ask before drawing a retail-only control.
--
-- SAME MECHANISM AS THE PLUGIN LIST, not a new one: aa/systems/script_manager
-- .lua's flavourAllows (the @flavours tag that hid Bloodlust Caller, Gear
-- Advisor and the two Mythic+ plugins on Classic) and aa/ui/panels/rotations
-- .lua's matchesFlavour both read AA.Flavour:Get() and compare it against a
-- declared set. This is the same read with the same answer shape.
--
-- UNKNOWN COUNTS AS RETAIL, deliberately, and for the reason both of those
-- files give: on a build we cannot classify, the full page is the only layout
-- that has ever worked, and guessing "classic" there would leave an
-- unrecognised client with half a settings page and no way to get the rest of
-- it back.
--
-- AA.Flavour rather than AA.IsClassicFlavour(): that helper lives on the HOST
-- table and is defined part-way down aa/systems/fishing.lua, so it is absent
-- until that file has loaded -- the exact trap
-- aa/ported/dep/dependencies.lua:1728 records. AA.Flavour is in LOADER_SET and
-- is up long before any panel is built.
--
-- THE FLAVOUR TABLES ARE NOT COPIED HERE ANY MORE (review, 2026-09-26). This
-- file used to carry its own CLASSIC_FLAVOURS = { era, beta, anniversary,
-- classic }, and aa/ui/panels/notifications.lua carried a verbatim second copy.
-- Three copies of "which flavours are Classic" is how one of them misses the
-- next flavour that is added, and aa/core/flavour.lua is the one place that
-- already has to know. Both predicates below are thin readers of it.
--
-- `== true` on both: aa/core/flavour.lua answers NIL for a client it cannot
-- classify, deliberately, so that a caller can tell "this is retail" from "I
-- could not tell". Unknown must therefore land on the RETAIL layout -- the full
-- page is the only one that has ever worked, and guessing "Classic" would leave
-- an unrecognised client with half a settings page and no way to get the rest
-- of it back. pcall because a panel must never fail to build over a predicate.
local function isClassicFlavour()
    local ok, v = pcall(function()
        local F = AA.Flavour
        return F and F.IsClassic and F:IsClassic()
    end)
    return ok and v == true
end

-- === "HAS NO FLYING" IS NOT "IS CLASSIC" =================================
--
-- REVIEW FINDING, 2026-09-26. The flying CONTROLS were first gated on
-- isClassicFlavour(), which is the wrong question: that set contains
-- anniversary (TBC 2.5, flying in Outland) and classic (MoP 5.5, flying
-- broadly). aa/systems/navigation.lua gates the ENGINE on
-- AA.Flavour:HasNoFlying(), so on those two clients the bot really does fly --
-- and hiding the controls there would have left a flying client unable to turn
-- flight off, unable to set the walk-if-close distance, and with no way to pick
-- the flying mount that navigation.lua:_ensureMounted("flying") summons. That
-- is a capability removed, not a control tidied.
--
-- So: HasNoFlying for anything that describes FLIGHT, isClassicFlavour for
-- anything that describes a retail-only FEATURE SET (world quests, rated
-- arena). Named for the question it answers, per the house rule.
local function hasNoFlying()
    local ok, v = pcall(function()
        local F = AA.Flavour
        return F and F.HasNoFlying and F:HasNoFlying()
    end)
    return ok and v == true
end

-- The raw flavour token, lowercased, or nil when the client cannot be
-- classified. The two questions below need the token itself rather than a
-- yes/no, and both treat nil as "assume the retail answer".
local function flavourToken()
    local ok, f = pcall(function()
        local F = AA.Flavour
        return F and F.Get and F:Get()
    end)
    if not ok or type(f) ~= "string" or f == "" then return nil end
    return f:lower()
end

-- === WHAT CAN THIS CLIENT ACTUALLY REACH? ================================
--
-- REVIEW FINDING, 2026-09-26, on the Safety page: "Stop at character level"
-- ranged to 90 on every flavour, which is retail's own shipped ceiling handed
-- unchanged to a client that stops at 60. An auto-stop set above the cap is a
-- condition evaluated every tick that can never be true -- on the page whose
-- entire purpose is stopping an unattended run. Same defect as a control with
-- no reader, arrived at from the other direction.
--
-- Retail and UNKNOWN keep 90, which is what the slider has always shipped:
-- clipping the range on a client we could not classify would silently lower a
-- threshold a user had already set.
--
-- These two tables are NOT the Classic set and must not be folded into it --
-- they answer "how high does this client go" and "does it have rated arena",
-- which are different questions with different memberships. They are local
-- because this page is the only asker today; if a second caller appears they
-- belong in aa/core/flavour.lua beside IsClassic and HasNoFlying.
local LEVEL_CAP = {
    classic_era  = 60,   -- 1.15 vanilla
    classic_beta = 60,   -- 1.60 Forever
    anniversary  = 70,   -- 2.5 TBC, Outland
    classic      = 90,   -- 5.5 MoP
}
local function levelCap()
    return LEVEL_CAP[flavourToken() or ""] or 90
end

-- Rated arena, and therefore GetPersonalRatedInfo, does not exist on the 1.x
-- clients at all: there is no arena in vanilla. TBC and MoP both have rated
-- arena, so they keep the control -- whether their build answers
-- GetPersonalRatedInfo is unmeasured, and an unmeasured read is a question, not
-- a reason to remove a control.
local NO_RATED_ARENA = { classic_era = true, classic_beta = true }
local function hasNoRatedArena()
    return NO_RATED_ARENA[flavourToken() or ""] == true
end

-- === RE-READING A CONTROL AFTER THE CONFIG UNDER IT CHANGES ==============
--
-- Profiles > Copy calls AA.Config:CopyProfileFrom(id) and then Settings:Refresh().
-- The pages are built ONCE, in Create, and are never rebuilt -- so anything
-- Refresh does not explicitly re-read keeps showing the PREVIOUS character's
-- value. That is not merely cosmetic: a slider's OnChanged writes the value it
-- reads off the WIDGET, so one nudge of a stale Waypoint spacing wrote
-- stale+1 straight over the value that had just been copied in (review,
-- 2026-09-26).
--
-- Refresh used to name each widget by hand (_flyDistSlider, _visualsBox, ...),
-- which is why the four Navigation sliders it STORES a handle for were never
-- re-read: storing the handle and re-reading it are two separate edits and only
-- one of them got made. A control registers its own re-read closure instead, so
-- the two cannot drift apart -- the same shape as self._aaSync, which the engine
-- pages already use for exactly this reason.
--
-- pcall'd at drain time, not here: one control whose frame has gone away must
-- not abort the rest of the re-sync.
function Settings:_onRefresh(fn)
    if type(fn) ~= "function" then return end
    self._cfgSync = self._cfgSync or {}
    self._cfgSync[#self._cfgSync + 1] = fn
    -- Which sub-tab was being built (Create sets _cfgTab): the "Reset this tab
    -- to defaults" button learns what a page owns from the closures its own
    -- controls registered, so there is no second list to drift.
    self._cfgTabs = self._cfgTabs or {}
    self._cfgTabs[#self._cfgSync] = self._cfgTab
end

-- A refresh handler registered ONLY on WoW: Forever: the General tab's toast and
-- dock controls had none, and the per-tab reset needs them. The file is shared
-- with retail, whose page must not change, so retail registers nothing here.
function Settings:_onRefreshForever(fn)
    if isClassicFlavour() then self:_onRefresh(fn) end
end

-- ---- Reset this tab to defaults (WoW: Forever only) --------------------------
-- Tabs that get the button. Profiles lists profiles, Bugs has no settings, and
-- Logging is a plain viewer frame, not a settings page.
Settings.RESET_TABS = { General = true, Combat = true, Inventory = true, Draws = true, Safety = true, Travel = true }
Settings.SENSITIVE = { "key", "token", "secret", "licen", "session", "entitle", "auth", "hwid", "finger", "password" }

function Settings.IsSensitiveKey(k)
    if type(k) ~= "string" or k == "" then return true end
    local l = k:lower()
    for i = 1, #Settings.SENSITIVE do if l:find(Settings.SENSITIVE[i], 1, true) then return true end end
    return false
end

-- The AA.Config paths a tab's controls read, found by running that tab's own
-- refresh closures with Config:Get watched. Sorted, deduplicated, sensitive
-- paths dropped. A control that registers no refresh closure is not listed, so
-- the failure mode is "left alone", never "reset by mistake".
function Settings:OwnedKeys(tab)
    local Cfg = AA.Config
    local seen, out = {}, {}
    if not (Cfg and Cfg.Get and self._cfgSync) then return out end
    local orig = Cfg.Get
    Cfg.Get = function(this, k, d)
        if type(k) == "string" and not seen[k] and not Settings.IsSensitiveKey(k) then
            seen[k] = true; out[#out + 1] = k
        end
        return orig(this, k, d)
    end
    for i = 1, #self._cfgSync do
        if self._cfgTabs and self._cfgTabs[i] == tab then pcall(self._cfgSync[i]) end
    end
    Cfg.Get = orig
    table.sort(out)
    return out
end

-- Remove every saved value the tab owns (so the shipped default applies and
-- later default changes still flow), refresh the tab's controls, then remove
-- again: a slider's refresh writes back the value it just read.
function Settings:ResetTab(tab)
    if not Settings.RESET_TABS[tab] then return 0 end
    local Cfg = AA.Config
    if not Cfg then return 0 end
    local keys = self:OwnedKeys(tab)
    local ABSENT = {}
    local function clear()
        local n = 0
        for i = 1, #keys do
            if Cfg:Get(keys[i], ABSENT) ~= ABSENT then Cfg:Set(keys[i], nil); n = n + 1 end
        end
        return n
    end
    local n = clear()
    for i = 1, #(self._cfgSync or {}) do
        if self._cfgTabs and self._cfgTabs[i] == tab then pcall(self._cfgSync[i]) end
    end
    clear()
    if AA.Log then AA.Log:Info("Settings", "Reset " .. tab .. " to defaults (" .. n .. " saved value(s) removed)") end
    return n
end

-- One button at the foot of a settings page; the second click within
-- CONFIRM_SECS does the reset. Forever only.
function Settings:_addResetButton(tab, content, setHeight)
    if not (isClassicFlavour() and Settings.RESET_TABS[tab]) then return nil end
    local CONFIRM_SECS = 4
    local idle = "Reset this tab to defaults"
    local btn = Theme:CreateButton(content, idle, 180, 22)
    local armedAt, token = nil, 0
    local function disarm() armedAt = nil; btn:SetText(idle) end
    btn:SetScript("OnClick", function()
        local now = GetTime and GetTime() or 0
        if armedAt and now - armedAt <= CONFIRM_SECS then
            disarm()
            Settings:ResetTab(tab)
            return
        end
        armedAt = now; token = token + 1
        btn:SetText("Click again to reset " .. tab)
        local mine = token
        if C_Timer and C_Timer.After then
            C_Timer.After(CONFIRM_SECS, function() if mine == token and armedAt then disarm() end end)
        end
    end)
    local function place(h)
        btn:ClearAllPoints()
        btn:SetPoint("TOPLEFT", content, "TOPLEFT", 16, -(h + 10))
        return h + 40
    end
    content._aaSetHeight = function(h) setHeight(place(h)) end
    content._aaResetButton = btn
    return btn
end

-- Character settings: per-character/realm profiles (saved to profiles/<id>.json)
-- with one-click copy from another character. Builds onto `f` from `yOff` and
-- returns the new yOff -- same contract as V1's.
function Settings:_addCharacterSection(f, yOff)
    local curId = (AA.Config and AA.Config:CharacterId()) or "Unknown"

    local curLbl = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(curLbl, 11, "text_secondary")
    curLbl:SetPoint("TOPLEFT", f, "TOPLEFT", 16, yOff)
    curLbl:SetText("Current character")
    curLbl:SetWidth(110); curLbl:SetJustifyH("LEFT")
    local curVal = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(curVal, 11, "gold")
    curVal:SetPoint("LEFT", curLbl, "RIGHT", 8, 0)
    curVal:SetText(curId)
    self._curVal = curVal
    yOff = yOff - 24

    local note = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(note, 10, "text_dim")
    note:SetPoint("TOPLEFT", f, "TOPLEFT", 16, yOff)
    note:SetWidth(400); note:SetJustifyH("LEFT")
    note:SetText("Settings save automatically to this character's own file (profiles/" .. curId .. ".json). Each character + realm keeps its own settings; switching characters loads theirs.")
    yOff = yOff - 34

    local saveBtn = Theme:CreateButton(f, "Save Now", 90, 22)
    saveBtn:SetColor("green")
    saveBtn:SetPoint("TOPLEFT", f, "TOPLEFT", 16, yOff)
    saveBtn:SetScript("OnClick", function()
        if AA.Config then
            -- Force the per-character binding before saving (the host injects
            -- this script after PLAYER_ENTERING_WORLD, so the auto-bind may not
            -- have run -- without this, Save would write the default profile).
            AA.Config:BindCharacter()
            AA.Config:Save()
            AA.Log:Debug("Config", "Saved settings for %s",
                AA.Config:BoundCharacter() or curId)
            if AA.Events then
                AA.Events:Fire("CONFIG_PROFILE_CHANGED", AA.Config:BoundCharacter())
            end
        end
    end)

    -- Refresh re-reads the saved config back into every on-screen control
    -- (used after a Copy so you don't need /reload).
    local refreshBtn = Theme:CreateButton(f, "Refresh", 80, 22)
    refreshBtn:SetPoint("LEFT", saveBtn, "RIGHT", 8, 0)
    refreshBtn:SetScript("OnClick", function()
        Settings:Refresh()
    end)
    yOff = yOff - 34

    -- Copy from another character (inner label, like V1's "Info Density")
    local cpHeader = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(cpHeader, 11, "text_secondary")
    cpHeader:SetPoint("TOPLEFT", f, "TOPLEFT", 16, yOff)
    cpHeader:SetText("Copy settings from another character")
    yOff = yOff - 20

    local cpNote = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(cpNote, 10, "text_dim")
    cpNote:SetPoint("TOPLEFT", f, "TOPLEFT", 16, yOff)
    cpNote:SetWidth(400); cpNote:SetJustifyH("LEFT")
    cpNote:SetText("Copies that character's full settings onto " .. curId .. " and saves. The controls refresh automatically.")
    yOff = yOff - 28

    -- Fuzzy filter: case-insensitive subsequence match (chars appear in order).
    local function fuzzyMatch(q, s)
        if not q or q == "" then return true end
        q, s = q:lower(), s:lower()
        local i = 1
        for ci = 1, #q do
            i = s:find(q:sub(ci, ci), i, true)
            if not i then return false end
            i = i + 1
        end
        return true
    end

    local searchText = ""
    local searchBox = Theme:CreateInput(f, 200, 22)
    searchBox:SetPoint("TOPLEFT", f, "TOPLEFT", 16, yOff)
    local searchHint = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(searchHint, 10, "text_dim")
    searchHint:SetPoint("LEFT", searchBox, "RIGHT", 8, 0)
    searchHint:SetText("search characters...")
    yOff = yOff - 28

    -- Fixed-height scrollable list of other character profiles, each with Copy.
    --
    -- It had a mouse-wheel handler and no scroll bar, so a long list gave no sign
    -- that there was more of it (owner, 2026-11-07). It is now the same Theme
    -- scroll frame every other panel uses (Theme:CreateScrollFrame: wheel, a
    -- draggable thumb on a track, hidden while the list fits), inside a holder
    -- frame that owns the position, the height and the background.
    local LIST_H = 120
    local listHolder = CreateFrame("Frame", nil, f)
    listHolder:SetPoint("TOPLEFT", f, "TOPLEFT", 16, yOff)
    listHolder:SetPoint("RIGHT", f, "RIGHT", -16, 0)
    listHolder:SetHeight(LIST_H)
    local listBg = listHolder:CreateTexture(nil, "BACKGROUND")
    listBg:SetAllPoints()
    listBg:SetColorTexture(0, 0, 0, 0.2)
    local listFrame, listChild, setListHeight = Theme:CreateScrollFrame(listHolder)

    -- ROWS ARE POOLED, NEVER RE-CREATED (owner, 2026-11-16: "mad frame rate
    -- issues" moving the AA window). This used to CreateFrame a row -- a frame,
    -- a FontString and a Copy button -- for every saved profile on EVERY refresh
    -- and only Hide() the old ones. Frames are never garbage-collected, and the
    -- refresh runs on every keystroke in the search box and on every
    -- CONFIG_PROFILE_CHANGED: probed live at 184,152 leaked row frames (409k
    -- frames in the whole client, a 1.3 GB Lua heap, 240-500 ms to lay the window
    -- out). One row per visible profile is made once and then reused.
    local pool = {}
    local emptyNote
    local function refreshList()
        for _, r in ipairs(pool) do r:Hide() end
        if emptyNote then emptyNote:Hide() end
        -- Show ALL saved profiles (so the current one is visible after Save Now).
        -- The current character is tagged and has no Copy button (can't copy self).
        local all = (AA.Config and AA.Config:ListCharacterProfiles()) or {}
        local cur = (AA.Config and (AA.Config:BoundCharacter() or AA.Config:CharacterId())) or curId
        local y = -2
        local shown = 0
        for _, id in ipairs(all) do
            if fuzzyMatch(searchText, id) then
                shown = shown + 1
                local isCur = (id == cur)
                local row = pool[shown]
                if not row then
                    row = CreateFrame("Frame", nil, listChild)
                    row.txt = row:CreateFontString(nil, "OVERLAY")
                    row.txt:SetPoint("LEFT", row, "LEFT", 4, 0)
                    row.txt:SetWidth(230); row.txt:SetJustifyH("LEFT")
                    row.cp = Theme:CreateButton(row, "Copy", 56, 18)
                    row.cp:SetPoint("RIGHT", row, "RIGHT", -8, 0)
                    -- Reads the row's CURRENT profile, not the one it was made for.
                    row.cp:SetScript("OnClick", function()
                        local pid, pcur = row._id, row._cur
                        if pid and AA.Config and AA.Config:CopyProfileFrom(pid) then
                            AA.Log:Info("Config", "Copied %s -> %s.", pid, tostring(pcur))
                            Settings:Refresh()
                        end
                    end)
                    pool[shown] = row
                end
                row._id, row._cur = id, cur
                row:SetSize(math.max(listChild:GetWidth(), 100), 22)
                row:ClearAllPoints()
                row:SetPoint("TOPLEFT", listChild, "TOPLEFT", 0, y)
                Theme:SetFont(row.txt, 11, isCur and "gold" or "text_primary")
                row.txt:SetText(isCur and (id .. "   |cff888888(current)|r") or id)
                row.cp:SetShown(not isCur)
                row:Show()
                y = y - 24
            end
        end
        setListHeight(math.max(10, -y + 4))
        if shown == 0 then
            if not emptyNote then
                emptyNote = listChild:CreateFontString(nil, "OVERLAY")
                Theme:SetFont(emptyNote, 11, "text_dim")
                emptyNote:SetPoint("TOPLEFT", listChild, "TOPLEFT", 4, -2)
            end
            emptyNote:SetText((searchText ~= "" and "No matches for \"" .. searchText .. "\".")
                or "No saved character profiles yet -- click Save Now.")
            emptyNote:Show()
        end
    end
    self._refreshProfileList = refreshList
    refreshList()

    searchBox:SetScript("OnTextChanged", function(box)
        searchText = box:GetText() or ""
        listFrame:SetVerticalScroll(0)
        refreshList()
    end)
    searchBox:SetScript("OnEscapePressed", function(box) box:SetText(""); box:ClearFocus() end)

    if AA.Events then
        AA.Events:On("CONFIG_PROFILE_CHANGED", function() refreshList() end)
    end

    yOff = yOff - (LIST_H + 8)
    return yOff
end

-- Travel Form has no mount-journal entry, so C_MountJournal has no icon for it
-- and its row rendered with an empty icon slot next to every real mount.
--
-- Its sentinel id IS the negated spell id -- aa/systems/navigation.lua:100 sets
-- Nav.TRAVEL_FORM_MOUNT_ID = -783, and 783 is Travel Form -- so the SPELL's own
-- texture is the honest icon for it, derived rather than hardcoded.
--
-- Cached because it never changes within a session. The string fallback is a
-- value to draw if the texture lookup is not visible from this environment; it
-- is NOT a claim that the API is missing.
local travelFormIcon
local function TravelFormIcon()
    if travelFormIcon ~= nil then return travelFormIcon end
    local sentinel = (AA.Navigation and AA.Navigation.TRAVEL_FORM_MOUNT_ID) or -783
    local spellId = math.abs(sentinel)
    -- BOTH are tried on VALUE, not on existence, and C_Spell goes first.
    -- Probed on this build (2026-08-01): _G.GetSpellTexture EXISTS but returns
    -- nil, while C_Spell.GetSpellTexture(783) returns 132144. An
    -- `if _G.GetSpellTexture then ... elseif C_Spell ...` chain therefore picks
    -- the branch that does not work and never reaches the one that does --
    -- which is why this asks "did I get a texture?" rather than "does the
    -- function exist?".
    local tex
    local function try(fn)
        if type(tex) == "number" or (type(tex) == "string" and tex ~= "") then return end
        if type(fn) ~= "function" then return end
        local t
        pcall(function()
            t = fn(spellId)
            if AA.Unwrap then t = AA.Unwrap(t) end
        end)
        if type(t) == "number" or (type(t) == "string" and t ~= "") then tex = t end
    end
    try(C_Spell and C_Spell.GetSpellTexture)
    try(GetSpellTexture)
    if type(tex) ~= "number" and type(tex) ~= "string" then
        tex = "Interface\\Icons\\Ability_Druid_TravelForm"
    end
    travelFormIcon = tex
    return tex
end

-- The icon for an id already stored in config. Travel Form first (it is not in
-- the journal at all), then the journal itself. `stored` is the icon that was
-- saved alongside the name at pick time and is what makes the icon appear on
-- the next login BEFORE the journal has been scanned -- the same reason V1
-- stored the name and not just the id.
local function MountIconFor(id, listKey, stored)
    id = tonumber(id)
    if not id or id == 0 then return nil end
    if id == ((AA.Navigation and AA.Navigation.TRAVEL_FORM_MOUNT_ID) or -783) then
        return TravelFormIcon()
    end
    local all = (AA.Actions and AA.Actions.Mounts) and AA.Actions:Mounts() or nil
    if all then
        local keys = { listKey, "flying", "ground" }
        for k = 1, #keys do
            local list = all[keys[k]]
            for i = 1, (list and #list or 0) do
                if list[i].mountID == id then return list[i].icon end
            end
        end
    end
    if type(stored) == "number" or (type(stored) == "string" and stored ~= "") then
        return stored
    end
    return nil
end

-- Mount picker. PORTED FROM V1 gui/panels/navigation.lua:1314 (_createMountPicker),
-- rebuilt on V2's Theme widgets and the same scroll-list construction the
-- Profiles section above already uses, so the two lists behave identically.
--
-- WHY THIS EXISTS AT ALL: aa/systems/navigation.lua's mount summon reads
-- nav.flying_mount_id / nav.ground_mount_id and refuses to summon anything
-- when they are unset -- V1's policy, kept, because a surprise random mount is
-- worse than walking. Without a picker those keys could never be set, so the
-- summon would be present and permanently inert. The summon and this control
-- are two halves of one feature.
--
-- Stores BOTH the id (what navigation summons) and the name (what this shows
-- on the next login, before the journal is even scanned), exactly as V1 does.
--
--   listKey    "flying" | "ground"   -- which half of AA.Actions:Mounts()
--   cfgIdKey   "nav.flying_mount_id" | "nav.ground_mount_id"
--   cfgNameKey the matching *_name key
function Settings:_addMountPicker(f, yOff, labelText, listKey, cfgNameKey, cfgIdKey)
    local ROW_H, LIST_H = 20, 96

    -- The "nothing selected" wording differs per list on owner instruction
    -- (2026-08-01): the flying list keeps "(none -- walk)" because unsetting it
    -- really does mean the bot walks the leg, while the ground list just reads
    -- "No Mount". Used for BOTH the list row and the "currently chosen" line,
    -- so the two cannot disagree with each other.
    local noneLabel = (listKey == "ground") and "No Mount" or "(none -- walk)"

    -- Set false by the "Enable Mounts" master toggle. The picker greys out IN
    -- PLACE rather than hiding, so the page never jumps around under the
    -- cursor -- and, importantly, the row OnClick below actually CHECKS this
    -- flag. Dimming the text without refusing the click would be a control
    -- that looks disabled and is not.
    local enabled = true

    local lbl = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(lbl, 11, "text_secondary")
    lbl:SetPoint("TOPLEFT", f, "TOPLEFT", 16, yOff)
    lbl:SetText(labelText)

    -- The chosen mount shows its icon too, not just its name (owner,
    -- 2026-08-01), so the picker's "what am I currently on" line matches the
    -- rows in the list below it.
    local cfgIconKey = cfgNameKey:gsub("_name$", "_icon")

    local selIcon = f:CreateTexture(nil, "ARTWORK")
    selIcon:SetSize(16, 16)
    selIcon:SetPoint("TOPLEFT", f, "TOPLEFT", 130, yOff - 1)
    selIcon:Hide()

    local selected = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(selected, 11, "gold")
    selected:SetPoint("TOPLEFT", f, "TOPLEFT", 150, yOff)
    selected:SetPoint("RIGHT", f, "RIGHT", -16, 0)
    selected:SetJustifyH("LEFT")
    selected:SetWordWrap(false)
    local function syncSelected()
        local name = AA.Config:Get(cfgNameKey)
        local id = tonumber(AA.Config:Get(cfgIdKey))
        if type(name) == "string" and name ~= "" and id and id ~= 0 then
            selected:SetText(name)
            local ic = MountIconFor(id, listKey, AA.Config:Get(cfgIconKey))
            if ic then selIcon:SetTexture(ic); selIcon:Show() else selIcon:Hide() end
        else
            selected:SetText(noneLabel)
            selIcon:Hide()
        end
    end
    syncSelected()
    yOff = yOff - 22

    local filter = Theme:CreateInput(f, 200, 20)
    filter:SetPoint("TOPLEFT", f, "TOPLEFT", 16, yOff)
    filter:SetFont(Theme.FONT, 10, "")
    filter:SetMaxLetters(50)
    yOff = yOff - 24

    -- Same Theme scroll frame as the Profiles list (wheel + draggable thumb,
    -- hidden while the list fits), in a holder that owns position and height.
    local listHolder = CreateFrame("Frame", nil, f)
    listHolder:SetPoint("TOPLEFT", f, "TOPLEFT", 16, yOff)
    listHolder:SetPoint("RIGHT", f, "RIGHT", -16, 0)
    listHolder:SetHeight(LIST_H)
    local listBg = listHolder:CreateTexture(nil, "BACKGROUND")
    listBg:SetAllPoints()
    listBg:SetColorTexture(0, 0, 0, 0.2)
    local listFrame, listChild, setListHeight = Theme:CreateScrollFrame(listHolder)

    local rows = {}
    local function refreshList()
        for _, r in ipairs(rows) do r:Hide(); r:SetParent(nil) end
        rows = {}

        local list = {}
        -- "(none)" first, always: an unset picker must be reachable again
        -- after one has been chosen, or the only way back is editing the
        -- profile by hand.
        list[1] = { name = noneLabel, mountID = 0 }

        -- Travel Form, flying picker only, Druid only. Selecting it stores the
        -- sentinel (aa/systems/navigation.lua's Nav.TRAVEL_FORM_MOUNT_ID)
        -- through the same click path as a real mount -- see _ensureMounted for
        -- how the sentinel is consumed.
        if listKey == "flying" then
            local isDruid = false
            pcall(function()
                local _, token = UnitClass("player")
                token = AA.Unwrap and AA.Unwrap(token) or token
                isDruid = (token == "DRUID")
            end)
            if isDruid and AA.Navigation then
                list[#list + 1] = { name = "Travel Form",
                                    mountID = AA.Navigation.TRAVEL_FORM_MOUNT_ID,
                                    icon = TravelFormIcon() }
            end
        end

        local all = (AA.Actions and AA.Actions.Mounts) and AA.Actions:Mounts() or nil
        local mounts = all and all[listKey] or {}
        for i = 1, #mounts do list[#list + 1] = mounts[i] end

        local q = (filter:GetText() or ""):lower()
        local y, shown = -2, 0
        for i = 1, #list do
            local e = list[i]
            if q == "" or e.name:lower():find(q, 1, true) then
                shown = shown + 1
                local row = CreateFrame("Button", nil, listChild)
                row:SetSize(math.max(listChild:GetWidth(), 100), ROW_H)
                row:SetPoint("TOPLEFT", listChild, "TOPLEFT", 0, y)

                local rowBg = row:CreateTexture(nil, "BACKGROUND")
                rowBg:SetAllPoints()
                rowBg:SetColorTexture(0, 0, 0, 0)

                local ic = row:CreateTexture(nil, "ARTWORK")
                ic:SetSize(16, 16)
                ic:SetPoint("LEFT", row, "LEFT", 4, 0)
                if e.icon then ic:SetTexture(e.icon) end

                local txt = row:CreateFontString(nil, "OVERLAY")
                Theme:SetFont(txt, 10, enabled and "text_primary" or "text_dim")
                txt:SetPoint("LEFT", ic, "RIGHT", 6, 0)
                txt:SetJustifyH("LEFT")
                txt:SetText(e.name)
                if ic.SetDesaturated then ic:SetDesaturated(not enabled) end

                row:SetScript("OnEnter", function()
                    if not enabled then return end
                    rowBg:SetColorTexture(c("cyan")); rowBg:SetAlpha(0.15)
                end)
                row:SetScript("OnLeave", function()
                    rowBg:SetColorTexture(0, 0, 0, 0); rowBg:SetAlpha(1)
                end)
                row:SetScript("OnClick", function()
                    if not enabled then return end
                    AA.Config:Set(cfgNameKey, e.mountID == 0 and "" or e.name)
                    AA.Config:Set(cfgIdKey, e.mountID)
                    -- Stored for the same reason the NAME is: so the picker can
                    -- draw the icon on the next login before the mount journal
                    -- has been scanned.
                    AA.Config:Set(cfgIconKey, (e.mountID ~= 0 and e.icon) or "")
                    syncSelected()
                    AA.Log:Info("Settings", "%s: %s (id=%d)", labelText, e.name, e.mountID)
                end)
                rows[#rows + 1] = row
                y = y - ROW_H
            end
        end
        setListHeight(math.max(10, -y + 4))
        if shown == 0 then
            local empty = listChild:CreateFontString(nil, "OVERLAY")
            Theme:SetFont(empty, 10, "text_dim")
            empty:SetPoint("TOPLEFT", listChild, "TOPLEFT", 4, -2)
            empty:SetText("No collected mounts match.")
        end
    end
    refreshList()

    filter:SetScript("OnTextChanged", function()
        listFrame:SetVerticalScroll(0)
        refreshList()
    end)
    filter:SetScript("OnEscapePressed", function(box) box:SetText(""); box:ClearFocus() end)

    self._mountRefreshers = self._mountRefreshers or {}
    self._mountRefreshers[#self._mountRefreshers + 1] = function()
        syncSelected(); refreshList()
    end

    -- Called by the "Enable Mounts" master toggle. Everything the user can
    -- touch is actually made inert, not merely repainted.
    self._mountEnablers = self._mountEnablers or {}
    self._mountEnablers[#self._mountEnablers + 1] = function(on)
        enabled = on and true or false
        lbl:SetTextColor(c(enabled and "text_secondary" or "text_dim"))
        selected:SetTextColor(c(enabled and "gold" or "text_dim"))
        if selIcon.SetDesaturated then selIcon:SetDesaturated(not enabled) end
        filter:EnableMouse(enabled)
        filter:SetTextColor(c(enabled and "text_primary" or "text_dim"))
        if not enabled then filter:ClearFocus() end
        refreshList()
    end

    return yOff - (LIST_H + 10)
end

-- ===== Sub-tab pages =====
--
-- Settings was ONE long scroll frame until 2026-07-31, when the owner asked for
-- it split back into header buttons (General / Logging / Navigation / Profiles,
-- plus an Interface page, since removed). Each page is built by its own function rather than all
-- of it living in Create(): PUC-Lua 5.1 caps a function at 200 locals and 60
-- upvalues (tools/check_lua51.py), and a settings screen with every control in
-- one builder is precisely where that ceiling gets hit.
--
-- Every builder takes the page's scroll `content` frame, lays out downward from
-- y = -6 exactly as the single-page version did, and returns the total content
-- height for setHeight().

-- General: Anti-AFK. It briefly shared the Logging page; the owner asked for it
-- on its own sub-button named "General" (2026-07-31), which is also where any
-- future session-level toggle belongs.
--
-- STRIPPED ON OWNER INSTRUCTION (2026-07-31): "just Anti-AFK with a toggle box
-- under it, no extra name, no description", then "can the label anti afk not be
-- in a header font / size and colour? just next to the check box". So there is
-- NO section header on this page at all -- "Anti-AFK" is the checkbox's own
-- label, in Theme:CreateCheckbox's ordinary 11pt text_primary, sitting to the
-- right of the box. The old "Prevent inactivity logout" label and the paragraph
-- explaining the 20-40s ping / AFK kill switch are both gone.
--
-- The BEHAVIOUR is untouched: same AA.AntiAFK:Enable()/Disable() call, same
-- _syncAfk() re-read, and the kill switch that stops the bot when the client
-- flags you AFK still lives in aa/systems/anti_afk.lua whether or not this
-- panel describes it.
-- === HOVER HELP, DECLARED BEFORE THE FIRST PAGE THAT USES IT ============
--
-- MOVED HERE from just above _buildCombat (review, 2026-09-26). Lua 5.1 makes
-- a file-local an upvalue only for functions declared BELOW it, so while this
-- sat at ~1560 the seven builders above it -- Toasts, MicroDock, General,
-- Logging, Navigation, Profiles, Draws -- could not carry a tooltip at all,
-- and no other tooltip helper exists in this file. The controls that lost out
-- were the ones the source itself flags as hazardous: Waypoint spacing ("1 yd
-- on a 1200 yd route is ~1200 waypoints"), Edge caution, Path smoothing.
-- Declared here, above every builder, so the next page added cannot silently
-- inherit the same hole.
--
-- (An opening sentence here said "GameTooltip on hover, carrying the engine's own
-- locale text across verbatim" and was contradicted four lines below by its own
-- correction. It was already stale where this block used to live, and the move
-- promoted it to the first helper a reader of the builders meets, so the final
-- review on 2026-09-26 deleted it. The two paragraphs that follow are true.)
--
-- HookScript, not SetScript: Theme:CreateCheckbox already owns OnEnter/OnLeave
-- for its border highlight, and replacing them would kill the hover state.
-- Sliders hook their inner Slider -- the returned container is a plain Frame
-- with no mouse, so OnEnter would never fire on it.
local function attachTip(widget, text)
    if not widget or type(text) ~= "string" or text == "" then return end
    -- The tooltip is searchable too (aa/ui/settings_search.lua).
    if AA.SettingsSearch then pcall(AA.SettingsSearch.NoteTip, AA.SettingsSearch, widget, text) end
    local target = widget._slider or widget
    if not target.HookScript then return end
    -- AA-THEMED, NOT GameTooltip. These used to render in Blizzard's tooltip
    -- while the rest of the GUI's hover help used AA's own styled one, so the
    -- same window showed two different tooltip looks depending on which
    -- control you were over. Widgets.ShowTooltip carries the AA styling (gold
    -- header, white body, the gold-edged panel) AND the right-edge docking, so
    -- this needs no separate docking call and no manual line splitting -- the body
    -- FontString has a width and wraps embedded newlines itself.
    target:HookScript("OnEnter", function(self_)
        local W_ = AA.Widgets
        if W_ and W_.ShowTooltip then W_.ShowTooltip(self_, text) end
    end)
    target:HookScript("OnLeave", function()
        local W_ = AA.Widgets
        if W_ and W_.HideTooltip then W_.HideTooltip() end
    end)
end

-- ===== Toasts =============================================================
--
-- REHOMED FROM THE ENGINE (2026-08-04). These four controls were the engine's own
-- Alerts tab (enable_alerts, alerts_x, alerts_y, alerts_scale). That tab and the
-- 532-line alerts.lua behind it are deleted; AA.Toasts replaces both, so the
-- settings had to land somewhere AA owns. General is where the owner already
-- asked Interface to go, and this is the same kind of thing: session-level
-- presentation, not behaviour.
--
-- Dwell and max-on-screen are NEW -- the engine had neither (its duration was
-- hardcoded per call site and it had no cap at all, which is how a busy fight
-- could paper the screen).
--
-- The layout sliders go through AA.Toasts:SetLayoutValue rather than
-- AA.Config:Set. That applies the change to what is already on screen
-- immediately and coalesces the profile write behind it -- AA.Config:Set writes
-- to disk on every call, so one drag would otherwise be ~20 file writes (the
-- window-opacity slider above hit the same wall). See the LIVE LAYOUT block in
-- aa/systems/toasts.lua.
function Settings:_buildToasts(content, startY)
    local y = startY or -6
    local T = AA.Toasts

    -- Collapsible (Theme:SectionFlow): the controls below are built on this
    -- section's own body frame, at the same y they always had.
    local hdr
    hdr, content = Theme:FlowOf(content):Begin("toasts", "Toasts", "gold", y)
    y = y - 24

    local note = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(note, 10, "text_dim")
    note:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    note:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y)
    note:SetJustifyH("LEFT")
    note:SetWordWrap(true)
    note:SetSpacing(2)
    note:SetText("Short icon-and-text messages near the centre of the screen -- "
        .. "what the rotation is doing, what the gatherer found, what a script "
        .. "wants you to know. Position and size are yours; drag the sliders and "
        .. "hit Test to see where they land.")
    y = y - 48

    local enable = Theme:CreateCheckbox(content, "Show toasts")
    enable:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    enable:SetChecked(AA.Config:Get("toast.enabled", true) and true or false)
    enable:OnChanged(function(on) AA.Config:Set("toast.enabled", on and true or false) end)
    self:_onRefreshForever(function() enable:SetChecked(AA.Config:Get("toast.enabled", true) and true or false) end)
    y = y - 28

    -- One slider bound to one toast.* key. The slider always works in WHOLE
    -- NUMBERS -- scale is shown and dragged as a percentage -- so `pct` is what
    -- converts between the slider's position and the stored 0.5-2.0 multiplier.
    local function slider(label, minV, maxV, step, key, default, suffix, pct)
        local s = Theme:CreateSlider(content, label, minV, maxV, step)
        s:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        s:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)

        local stored = T and T:LayoutValue(key, default) or default
        if type(stored) ~= "number" then stored = default end
        local shown = math.floor((pct and (stored * 100) or stored) + 0.5)

        -- Position BEFORE wiring OnChanged: Theme's slider fires OnValueChanged
        -- from SetValue, so a handler attached first would queue a profile write
        -- just for drawing the panel.
        s:SetValue(shown)
        s:SetValueText(shown .. suffix)
        s:OnChanged(function(v)
            local n = math.floor(v + 0.5)
            s:SetValueText(n .. suffix)
            if T then T:SetLayoutValue(key, pct and (n / 100) or n) end
        end)
        y = y - 46
        return s
    end

    slider("Position X",      -900, 900, 5, "offset_x",    0,   " px")
    slider("Position Y",      -600, 600, 5, "offset_y",    200, " px")
    slider("Size",              50, 200, 5, "scale",       1.0, "%", true)
    slider("Time on screen",     1,  10, 1, "duration",    3,   "s")
    slider("Most at once",       1,   8, 1, "max_visible", 4,   "")

    local test = Theme:CreateButton(content, "Test", 80, 22)
    test:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    test:SetScript("OnClick", function() if T then T:Preview() end end)

    local reset = Theme:CreateButton(content, "Reset layout", 110, 22)
    reset:SetPoint("TOPLEFT", test, "TOPRIGHT", 8, 0)
    reset:SetScript("OnClick", function()
        if not T then return end
        T:SetLayoutValue("offset_x", 0)
        T:SetLayoutValue("offset_y", 200)
        T:SetLayoutValue("scale", 1.0)
        -- Rebuild so the sliders show the values they were just reset to.
        Settings:SelectSubTab(Settings:ActiveSubTab())
    end)
    y = y - 32

    -- Per-category gates. Built from the LIVE registry rather than a hardcoded
    -- list, so a script that calls AA.ToastCategory gets its own row here for
    -- free -- which is the whole reason categories exist.
    local cats = T and T:Categories() or {}
    if #cats > 0 then
        local catHdr = content:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(catHdr, 11, "text_secondary")
        catHdr:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        catHdr:SetText("Show toasts for:")
        y = y - 22

        for i = 1, #cats do
            local cat = cats[i]
            local box = Theme:CreateCheckbox(content, cat.label or cat.key)
            box:SetPoint("TOPLEFT", content, "TOPLEFT", 16, y)
            box:SetChecked(AA.Config:Get("toast.cat_" .. cat.key, cat.default ~= false) and true or false)
            box:OnChanged(function(on)
                AA.Config:Set("toast.cat_" .. cat.key, on and true or false)
            end)
            self:_onRefreshForever(function()
                box:SetChecked(AA.Config:Get("toast.cat_" .. cat.key, cat.default ~= false) and true or false)
            end)
            y = y - 24

            -- Categories that ship OFF get a line saying what turning them on
            -- lets in. "Rotation debug" is the one that needs it: it is every
            -- engine AA.alert, which is an author's trace and not a
            -- notification, and a bare label does not tell you that.
            if cat.note then
                local hint = content:CreateFontString(nil, "OVERLAY")
                Theme:SetFont(hint, 10, "text_dim")
                hint:SetPoint("TOPLEFT", content, "TOPLEFT", 36, y + 4)
                hint:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y + 4)
                hint:SetJustifyH("LEFT")
                hint:SetWordWrap(true)
                hint:SetText(cat.note)
                y = y - 16
            end
        end
    end

    y = y - 8
    Theme:FlowOf(content):End(y)
    return -y + 12
end

-- === MICRO DOCK ==========================================================
--
-- Lives under General (owner, 2026-09-01: "Settings -> General -> Micro Dock").
-- Takes General's running y and returns a TOTAL height measured from the page
-- origin -- the same contract _buildToasts uses, so General can take the LARGER
-- of the two rather than summing them.
--
-- Every control writes microdock.* and then calls AA.MicroDock:ApplySettings(),
-- which re-runs the layout immediately. These stay in the CHARACTER PROFILE,
-- not a scoped store: they are core UI settings, not a script's, so the
-- settings-store split leaves them where they are.
function Settings:_buildMicroDock(content, startY)
    local y = startY

    local hdr
    hdr, content = Theme:FlowOf(content):Begin("microdock", "Micro Dock", "gold", y)
    y = y - 22

    local hint = content:CreateFontString(nil, "OVERLAY")
    hint:SetFont(Theme.FONT, 10, "")
    hint:SetTextColor(c("text_dim"))
    hint:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    hint:SetJustifyH("LEFT")
    hint:SetText("Floating quick-action bar. Drag it anywhere; right-click it to come back here. /aa dock toggles it.\nRight-click a checkbox in a rotation's settings to pin it here for that spec.")
    y = y - 34

    local function apply()
        if AA.MicroDock and AA.MicroDock.ApplySettings then
            pcall(function() AA.MicroDock:ApplySettings() end)
        end
    end

    local show = Theme:CreateCheckbox(content, "Show micro dock")
    show:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    show:SetChecked(AA.Config:Get("microdock.shown", true) and true or false)
    show:OnChanged(function(on)
        AA.Config:Set("microdock.shown", on and true or false)
        if AA.MicroDock and AA.MicroDock.frame then
            if on then AA.MicroDock.frame:Show(); apply()
            else AA.MicroDock.frame:Hide() end
        end
    end)
    self:_onRefreshForever(function() show:SetChecked(AA.Config:Get("microdock.shown", true) and true or false) end)
    y = y - 28

    local orientLabel = content:CreateFontString(nil, "OVERLAY")
    orientLabel:SetFont(Theme.FONT, 11, "")
    orientLabel:SetTextColor(c("text_secondary"))
    orientLabel:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    orientLabel:SetText("Orientation")
    local dd = Theme:CreateDropdown(content, 150, 20)
    dd:SetPoint("TOPLEFT", content, "TOPLEFT", 130, y + 3)
    dd:SetOptions({
        { key = "horizontal", label = "Horizontal" },
        { key = "vertical",   label = "Vertical" },
    })
    dd:SetValue(AA.Config:Get("microdock.orient", "horizontal"))
    dd:SetOnChange(function(key)
        AA.Config:Set("microdock.orient", key)
        apply()
    end)
    self:_onRefreshForever(function() dd:SetValue(AA.Config:Get("microdock.orient", "horizontal")) end)
    y = y - 30

    -- One slider per numeric key. Position BEFORE wiring OnChanged: Theme's
    -- slider fires OnValueChanged from SetValue, so a handler attached first
    -- queues a profile write just for drawing the panel.
    local function slider(label, minV, maxV, step, key, default, suffix)
        local sl = Theme:CreateSlider(content, label, minV, maxV, step)
        sl:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        sl:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
        local stored = AA.Config:Get(key, default)
        if type(stored) ~= "number" then stored = default end
        sl:SetValue(stored)
        sl:SetValueText(stored .. (suffix or ""))
        sl:OnChanged(function(v)
            local n = math.floor(v + 0.5)
            sl:SetValueText(n .. (suffix or ""))
            AA.Config:Set(key, n)
            apply()
        end)
        self:_onRefreshForever(function()
            local v = AA.Config:Get(key, default)
            sl:SetValue(type(v) == "number" and v or default)
        end)
        y = y - 46
        return sl
    end

    slider("Buttons per row before wrapping", 1, 8, 1, "microdock.per_line", 8, "")
    slider("Button size", 18, 40, 1, "microdock.size", 26, "px")

    Theme:FlowOf(content):End(y)
    return -y + 12
end

function Settings:_buildGeneral(content)
    local y = -6

    -- ANTI-AFK TOGGLE REMOVED (owner, 2026-08-10) and BROUGHT BACK (2026-11-21):
    -- see the "Anti-AFK" checkbox just above Toasts below. _syncAfk() is still a
    -- no-op -- self._afkCheck is never set; the checkbox refreshes itself.

    -- INTERFACE REMOVED (owner, 2026-08-05: "can we just remove settings ->
    -- general -> interface slider, dont want this anymore"). It was a window
    -- background opacity slider plus its reset button; both are gone, along with
    -- Settings:_buildInterface.
    --
    -- Theme still HONOURS gui.window_opacity if a profile carries one -- the key
    -- simply has no UI now. Checked live before removing: this character's stored
    -- value was 0.90, which is Theme.OPACITY_DEFAULT, so nothing is stranded at a
    -- setting there is no longer a control to undo.
    -- (The rule that used to sit here, above Toasts, is gone: each collapsible
    -- header draws its own rule above itself except on the first.)

    -- _buildToasts returns a TOTAL height measured from the page origin (it is
    -- handed General's running y), so the page height is the LARGER of the two
    -- -- not their sum. Adding them is the bug this shape avoids.
    -- ANTI-AFK TOGGLE BACK (owner, 2026-11-21: "we need to allow users to disable
    -- antiafk"). Default on. It writes anti_afk.allowed through SetAllowed, never
    -- Enable/Disable directly -- see AntiAFK:Allowed for why that key is separate.
    local afk = Theme:CreateCheckbox(content, "Anti-AFK")
    afk:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    local function afkOn() return AA.AntiAFK and AA.AntiAFK:Allowed() and true or false end
    afk:SetChecked(afkOn())
    afk:OnChanged(function(on) if AA.AntiAFK then AA.AntiAFK:SetAllowed(on) end end)
    attachTip(afk, "Keeps your character from being flagged AFK or logged out for inactivity. "
        .. "Untick it to let the game mark you AFK as normal.")
    self:_onRefreshForever(function() afk:SetChecked(afkOn()) end)
    y = y - 28

    local toastH = self:_buildToasts(content, y)

    -- Micro Dock sits BELOW Toasts on the same page. _buildToasts returns a
    -- total measured from the page origin, so that total is where this section
    -- starts -- and the page height is the largest of the three, never a sum.
    local dockH = self:_buildMicroDock(content, -(toastH + 10))

    -- Create re-lays the page out through its section flow (Theme:SectionFlow)
    -- and uses that height; this number is the fallback for a flow-less caller.
    return math.max(-y + 12, toastH, dockH)
end

function Settings:_buildLogging(content)
    -- The page lives in aa/ui/panels/settings_logging.lua (AA.LoggingPage).
    if AA.LoggingPage and AA.LoggingPage.Build then
        return AA.LoggingPage.Build(content, Theme, self)
    end
    if AA.LogView and AA.LogView.Attach then AA.LogView:Attach(content) end
    return 20
end

-- === PATH-SHAPING READOUTS ================================================
--
-- The four AANav tuning sliders, keyed by config key. One table rather than
-- per-slider locals because _buildNavigation is already large and the client
-- loader DROPS a function over 60 upvalues whole, silently (check_lua51.py).
-- Methods on Settings cost no upvalues at all, so the logic lives there.
--
-- `step` is the slider's own step, used to round both what we store and what
-- the server echoes, so "5.0 yd" and an echoed 5.0000001 compare equal.
-- `dflt` is a FALLBACK only: the real shown-when-unset value comes from
-- Nav:TuningDisplayDefault, which is kept in step with the server.
local NAV_KNOBS = {
    ["nav.smooth"] = { wire = "smooth", step = 1, dflt = 0,
        fmt = function(v) return v == 0 and "off" or (math.floor(v + 0.5) .. "%") end },
    ["nav.spacing"] = { wire = "spacing", step = 1, dflt = 2,
        fmt = function(v) return math.floor(v + 0.5) .. " yd" end },
    -- 0 is NOT off: the server substitutes a 1.5 yd floor for it
    -- (session_cache.cpp, `caution = ... > 0 ? ... : 1.5f`), so say so.
    ["nav.edge_caution"] = { wire = "edge_caution", step = 0.5, dflt = 3,
        fmt = function(v) return v == 0 and "min (1.5 yd)" or string.format("%.1f yd", v) end },
    ["nav.road_weight"] = { wire = "road_weight", step = 0.1, dflt = 2.0,
        fmt = function(v) return v == 0 and "off" or string.format("%.1f", v) end },
}

function Settings:_navRound(key, v)
    local k = NAV_KNOBS[key]
    return math.floor(v / k.step + 0.5) * k.step
end

-- What the user is ASKING for: their setting, or -- unset -- the number the
-- server uses when the knob is omitted. Unset knobs are never sent
-- ([NAV-11.13]); this is display only.
function Settings:_navAsked(key)
    local k = NAV_KNOBS[key]
    local d = AA.Nav and AA.Nav.TuningDisplayDefault
        and AA.Nav:TuningDisplayDefault(k.wire) or k.dflt
    return self:_navRound(key, tonumber(AA.Config:Get(key, d)) or d)
end

-- Why a slider is inert on this server/flavour, or nil when it is live.
-- ONLY an explicit false disables: nil means "this server did not say" (no
-- /health yet, or a build that predates the field) and is a question, not a
-- no -- greying out retail's road slider because an old server is silent
-- about roads would hide a control that works.
function Settings:_navInert(key)
    local Nav = AA.Nav
    if not Nav then return nil end
    if key == "nav.road_weight" and Nav._roadOverlay == false then
        return "no road data"
    end
    if key == "nav.smooth" and Nav._supportsSmoothing == false then
        return "server too old"
    end
    return nil
end

-- Paint one slider's readout: asked vs USED. The suffix appears only when the
-- server's echo exists and differs, so a nil EffectiveTuning (no route since
-- login, or a server that does not echo this knob) shows the plain request --
-- absence must never render as zero.
function Settings:_navShow(key, asked)
    local s = self._navSliders and self._navSliders[key]
    if not s then return end
    local k = NAV_KNOBS[key]
    local inert = self:_navInert(key)
    if s.SetEnabled then s:SetEnabled(inert == nil) end
    if inert then s:SetValueText(inert) return end
    asked = asked or self:_navAsked(key)
    local text = k.fmt(asked)
    local eff = AA.Nav and AA.Nav.EffectiveTuning and AA.Nav:EffectiveTuning()
    local used = type(eff) == "table" and tonumber(eff[k.wire]) or nil
    if used ~= nil then
        used = self:_navRound(key, used)
        if math.abs(used - asked) > k.step / 4 then
            -- Owner, 2026-10-05, confused by "(used x)": it is the value the
            -- route being walked was planned with; a change applies from the
            -- NEXT route, so say "this route", not "used".
            text = text .. " (this route: " .. k.fmt(used) .. ")"
        end
    end
    s:SetValueText(text)
end

function Settings:_navShowAll()
    for key in pairs(NAV_KNOBS) do self:_navShow(key) end
end

-- Re-read one knob onto its slider (Refresh / profile switch) WITHOUT writing
-- it back -- see _navSyncing in the builder. The flag is lowered even if
-- SetValue throws: left raised, every later drag would silently stop saving.
function Settings:_navResync(key)
    local s = self._navSliders and self._navSliders[key]
    if not s then return end
    self._navSyncing = true
    local ok, err = pcall(s.SetValue, s, self:_navAsked(key))
    self._navSyncing = false
    self:_navShow(key)
    if not ok then error(err, 0) end
end

-- === THE SLOPE LIMIT (2026-10-09) =========================================
--
-- nav.slope_max is NOT one of the NAV_KNOBS above: those are sent to the nav
-- server and painted against its echo, and the server takes no slope limit
-- (its climb limit is a constant, 44 degrees on classic). This one is read by
-- aa/systems/steering.lua alone, through Steering:SlopeMax(), which is also
-- what the slider shows -- so the number on the page is the number in use,
-- clamp and all. The literal 38 / 25 / 50 below are fallbacks for a panel
-- built without Steering; the real ones are Steering's own.
function Settings:_slopeAsked()
    local St = AA.Steering
    if St and St.SlopeMax then
        local ok, v = pcall(St.SlopeMax, St)
        v = ok and tonumber(v) or nil
        if v then return math.floor(v + 0.5) end
    end
    local v = tonumber(AA.Config:Get("nav.slope_max", 38)) or 38
    if v < 25 then v = 25 elseif v > 50 then v = 50 end
    return math.floor(v + 0.5)
end

-- Degrees, with the percent grade (rise over run) beside it: the request that
-- asked for this slider wrote its numbers with a "%".
function Settings:_slopeText(deg)
    return string.format("%d deg (%d%% grade)", deg,
        math.floor(math.tan(math.rad(deg)) * 100 + 0.5))
end

-- Refresh / profile switch: show the value in use WITHOUT storing it (an
-- unset limit stays unset, so a later change of the shipped default reaches
-- everyone who never moved the slider). Flag lowered even if SetValue throws.
function Settings:_slopeResync(key)
    local s = self._navSliders and self._navSliders[key]
    if not s then return end
    local deg = self:_slopeAsked()
    self._navSyncing = true
    local ok, err = pcall(s.SetValue, s, deg)
    self._navSyncing = false
    s:SetValueText(self:_slopeText(deg))
    if not ok then error(err, 0) end
end

-- nav.wall_clearance: yards, 0 = off, default 1.0, 0..3 in quarter steps.
-- Nav._wallClearance is the number actually sent, so the slider shows it.
function Settings:_wallAsked()
    local v
    if AA.Nav and AA.Nav._wallClearance then
        local ok, got = pcall(AA.Nav._wallClearance)
        v = ok and tonumber(got) or nil
    end
    v = v or tonumber(AA.Config:Get("nav.wall_clearance", 1.0)) or 1.0
    if v < 0 then v = 0 elseif v > 3 then v = 3 end
    return math.floor(v * 4 + 0.5) / 4
end

function Settings:_wallText(v)
    return v <= 0 and "off" or string.format("%.2f yd", v)
end

-- Refresh / profile switch: show the value in use without storing it.
function Settings:_wallResync(key)
    local s = self._navSliders and self._navSliders[key]
    if not s then return end
    local v = self:_wallAsked()
    self._navSyncing = true
    local ok, err = pcall(s.SetValue, s, v)
    self._navSyncing = false
    s:SetValueText(self:_wallText(v))
    if not ok then error(err, 0) end
end

-- nav.road_clearance (0..3, quarter steps, default 2.0) and nav.centre_width
-- (0..12, whole yards, default 8): the number actually sent, so the slider
-- shows it. `fn` is the Nav reader, `step` the slider step.
function Settings:_yardsAsked(fn, key, default, max, step)
    local v
    if AA.Nav and AA.Nav[fn] then
        local ok, got = pcall(AA.Nav[fn])
        v = ok and tonumber(got) or nil
    end
    v = v or tonumber(AA.Config:Get(key, default)) or default
    if v < 0 then v = 0 elseif v > max then v = max end
    return math.floor(v / step + 0.5) * step
end

function Settings:_roadAsked()
    return self:_yardsAsked("_roadClearance", "nav.road_clearance", 2.0, 3, 0.25)
end

function Settings:_centreAsked()
    return self:_yardsAsked("_centreWidth", "nav.centre_width", 8, 12, 1)
end

function Settings:_yardsText(v)
    return v <= 0 and "off" or string.format("%.2f yd", v)
end

-- Refresh / profile switch: show the value in use without storing it.
function Settings:_yardsResync(key, asked)
    local s = self._navSliders and self._navSliders[key]
    if not s then return end
    local v = asked(self)
    self._navSyncing = true
    local ok, err = pcall(s.SetValue, s, v)
    self._navSyncing = false
    s:SetValueText(self:_yardsText(v))
    if not ok then error(err, 0) end
end

function Settings:_buildNavigation(content)
    local y = -6

    -- === THE PAGE IS CALLED WHAT ITS TAB IS CALLED ========================
    --
    -- REVIEW FINDING, 2026-09-26. The sub-tab says "Travel", this header said
    -- "Navigation", and a SECOND, unrelated top-level panel is also called
    -- "Travel" (aa/ui/panels/travel.lua -- service picker, cities, saved
    -- locations). The owner's own report reads "draws are toggle off in settings
    -- -> travel so why do i see draws on my screen": two surfaces share a name,
    -- and the one they meant was labelled Travel but titled Navigation.
    --
    -- The TAB's name wins, because it is the name the owner uses. The line below
    -- then says which of the two Travels this is, so the answer is on the page
    -- instead of requiring the reader to already know.
    -- Collapsible sections on this page (Theme:SectionFlow), in this order.
    -- Mounts is built in two pieces (the Nav server block sits between them in
    -- the source); the second piece is ATTACHED to the first.
    Theme:FlowOf(content):Order({ "travel", "navserver", "mounts", "shape", "crosscont", "stuck" })
    local navHeader
    navHeader, content = Theme:FlowOf(content):Begin("travel", "Travel", "gold", y)
    y = y - 22

    local pageNote = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(pageNote, 10, "text_dim")
    pageNote:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    pageNote:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y)
    pageNote:SetJustifyH("LEFT")
    pageNote:SetWordWrap(true)
    pageNote:SetSpacing(2)
    pageNote:SetText("How the bot gets anywhere: mounts, path shaping, route "
        .. "drawing and stuck recovery. The |cffffd100Travel|r panel in the "
        .. "left-hand list is a different thing -- that one sends you to a named "
        .. "place now.")
    y = y - 36
    content = Theme:FlowOf(content):End(y)

    -- MASTER TOGGLE. nav.use_mounts is NOT a new key invented for this panel:
    -- aa/systems/navigation.lua:762 already reads it (default true) and gates
    -- the whole mount path on it. Same for nav.fly_enabled (line 763) and
    -- nav.fly_min_distance (line 764). They have been live and UI-less this
    -- whole time; this exposes them rather than inventing them.
    local mountsHdr
    mountsHdr, content = Theme:FlowOf(content):Begin("mounts", "Mounts", "gold", y)
    y = y - 24
    local mountsBox = Theme:CreateCheckbox(content, "Enable Mounts")
    mountsBox:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    mountsBox:SetChecked(AA.Config:Get("nav.use_mounts", true) and true or false)
    mountsBox:OnChanged(function(on)
        AA.Config:Set("nav.use_mounts", on and true or false)
        Settings:_syncMountGate()
    end)
    self._mountsBox = mountsBox
    y = y - 24

    local navNote = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(navNote, 10, "text_dim")
    navNote:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
    navNote:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y)
    navNote:SetJustifyH("LEFT")
    navNote:SetWordWrap(true)
    navNote:SetSpacing(2)
    navNote:SetText("Off means the bot walks every leg. On, it summons what you "
        .. "pick below -- with nothing picked it still walks, because it will "
        .. "never choose a mount for you. Druids may pick Travel Form.")
    y = y - 42
    content = Theme:FlowOf(content):End(y)

    -- Where the nav server is, and the boxes to change it.
    -- Its own method: this function is near PUC-Lua's cap on locals.
    y = self:_buildNavConn(content, y)

    -- The rest of the mount controls (flying, the two pickers): attached to
    -- Mounts above, so they fold with it.
    local _m2
    _m2, content = Theme:FlowOf(content):Begin("mounts2", nil, nil, y, { attach = "mounts" })

    -- === NO FLYING ON THE 1.x CLIENTS (owner, 2026-09-26: "remove settings
    -- that we dont need like flying mount.. none in this build") ==========
    --
    -- hasNoFlying(), NOT isClassicFlavour() -- review, 2026-09-26. The first cut
    -- used the Classic set, which also contains anniversary (TBC, flying in
    -- Outland) and classic (MoP, flying broadly). navigation.lua gates the
    -- engine on HasNoFlying, so those two clients DO fly: hiding these controls
    -- there would leave a flying client with no off switch, no walk-if-close
    -- distance and no way to choose the mount _ensureMounted("flying") summons.
    -- See the predicate's own header for the full reasoning.
    --
    -- HIDDEN, NOT DELETED, exactly as the Flight Draws block below is: retail
    -- reads nav.fly_enabled / nav.fly_min_distance / nav.flying_mount_id on
    -- every MoveTo. Only the CONTROLS are gated.
    --
    -- The picker specifically MISLED rather than merely idled: it is fed from
    -- Actions:Mounts and aa/systems/actions.lua:389 is
    -- `if #flying == 0 then flying = ground end`, so on 1.60 a box labelled
    -- "Flying mount" could only ever list GROUND mounts -- and a gather leg
    -- does reach _ensureMounted("flying") (navigation.lua MoveTo takes
    -- SafeBool(true, IsFlyableArea) for gather-like legs), so picking one
    -- summoned a ground mount and tried to fly it.
    --
    -- The `y` advances are INSIDE the gate, like the Flight Draws block below,
    -- so on a flightless client the Ground mount picker starts where Enable
    -- Mounts ended rather than 120px lower with nothing in between.
    if not hasNoFlying() then
        -- Nested under Enable Mounts, indented to say so.
        local flyBox = Theme:CreateCheckbox(content, "Enable Flying")
        flyBox:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
        flyBox:SetChecked(AA.Config:Get("nav.fly_enabled", true) and true or false)
        flyBox:OnChanged(function(on)
            AA.Config:Set("nav.fly_enabled", on and true or false)
        end)
        self._flyBox = flyBox
        y = y - 28

        -- The bot ALWAYS flies unless it is ALREADY ON THE GROUND and the
        -- destination is inside this range (owner, 2026-08-06). Airborne, the
        -- takeoff this would save has already been paid, so it never lands early
        -- to walk -- which is why the label says "walk" rather than "fly".
        local distSlider = Theme:CreateSlider(content, "Walk if landed and closer than", 0, 500, 10)
        distSlider:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
        distSlider:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
        local curDist = tonumber(AA.Config:Get("nav.fly_min_distance", 50)) or 50
        -- Value first, handler second -- Theme's slider fires OnValueChanged from
        -- SetValue, so wiring the handler first would write config on page build.
        distSlider:SetValue(curDist)
        distSlider:SetValueText(math.floor(curDist) .. " yd")
        distSlider:OnChanged(function(v)
            local yd = math.floor(v + 0.5)
            distSlider:SetValueText(yd .. " yd")
            AA.Config:Set("nav.fly_min_distance", yd)
        end)
        self._flyDistSlider = distSlider
        y = y - 46

        y = self:_addMountPicker(content, y, "Flying mount", "flying",
            "nav.flying_mount_name", "nav.flying_mount_id")
    end

    y = self:_addMountPicker(content, y, "Ground mount", "ground",
        "nav.ground_mount_name", "nav.ground_mount_id")
    content = Theme:FlowOf(content):End(y)

    -- === PATH SHAPING =====================================================
    --
    -- These two ARE read -- aa/systems/nav.lua:_tuning() puts them in the
    -- `config` object on every /session/start -- which is the bar set by the
    -- Cross-Continent block below for whether a control may ship enabled.
    --
    -- They were worth adding because the knobs above them were NOT read for
    -- months: the client sent roadWeight / edgeCaution at the TOP LEVEL where
    -- the server wanted config.road_weight / config.edge_caution, so they did
    -- nothing at all. Measured on the live server, identical start/target:
    -- roadWeight=500 gave a byte-identical path, config.road_weight=500 moved
    -- it from 5 waypoints / 146.60 yd to 6 / 151.33 yd.
    --
    -- Values are applied PER ROUTE, not mid-path: the server fixes them for
    -- the life of a session and we open one session per re-path, so moving a
    -- slider takes effect on the next route rather than the current one.
    -- Nothing needs invalidating, but the label says so rather than leaving
    -- the user wondering why the line on screen did not bend.
    y = y - 10
    local shapeHeader
    shapeHeader, content = Theme:FlowOf(content):Begin("shape", "Path Shaping", "gold", y)
    y = y - 22

    local shapeNote = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(shapeNote, 10, "yellow")
    shapeNote:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    shapeNote:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y)
    shapeNote:SetJustifyH("LEFT")
    shapeNote:SetWordWrap(true)
    shapeNote:SetSpacing(2)
    shapeNote:SetText("Applies from the NEXT route, not the one being walked. "
        .. "Needs AANav 2.6.22 or newer; older servers ignore these and path "
        .. "exactly as before.")
    y = y - 32

    -- PERCENT, not on/off. 0 keeps waypoints exactly on the navmesh corridor
    -- (safest, most angular); 100 is a full curve. The server's safety gates
    -- -- doorways, narrow corridors, short paths, line-of-sight -- apply at
    -- ANY non-zero value and are not scaled by it, so 100 cannot curve the
    -- character into a door frame.
    local smoothSlider = Theme:CreateSlider(content, "Path smoothing", 0, 100, 5)
    smoothSlider:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
    smoothSlider:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
    -- Readouts (asked vs used, and the greyed-out reasons) are painted by
    -- Settings:_navShow, above this builder -- see PATH-SHAPING READOUTS.
    self._navSliders = {}
    -- NOT WRITTEN BACK DURING A RE-SYNC. Theme's slider fires OnValueChanged
    -- from SetValue, so a Refresh that pushes the shown-when-unset value onto
    -- a slider would otherwise STORE it -- and a stored knob is sent, where an
    -- unset one is omitted ([NAV-11.13]). Settings:_navResync raises this
    -- flag around its SetValue.
    self._navSyncing = false
    -- Value first, handler second -- Theme's slider fires OnValueChanged from
    -- SetValue, so wiring the handler first would write config on page build.
    smoothSlider:SetValue(self:_navAsked("nav.smooth"))
    smoothSlider:OnChanged(function(v)
        local pct = math.floor(v + 0.5)
        if not self._navSyncing then AA.Config:Set("nav.smooth", pct) end
        self:_navShow("nav.smooth", pct)
    end)
    self._navSmoothSlider = smoothSlider
    self._navSliders["nav.smooth"] = smoothSlider
    attachTip(smoothSlider, "How much the server is allowed to curve the corner "
        .. "off a corridor, as a percentage. 0 keeps every waypoint exactly on "
        .. "the navmesh (safest, most angular); 100 is a full curve.\n\n"
        .. "The server's safety gates -- doorways, narrow corridors, short "
        .. "paths, line of sight -- apply at ANY non-zero value and are not "
        .. "scaled by it, so 100 cannot curve you into a door frame.\n\n"
        .. "Greyed out, reading 'server too old', when the nav server says it "
        .. "cannot smooth at all -- a live slider there would do nothing.\n\n"
        .. "Applies from the NEXT route, not the one being walked.")
    self:_onRefresh(function() self:_navResync("nav.smooth") end)
    y = y - 46

    -- Max gap between waypoints. LOWER IS BIGGER: 1 yd on a 1200 yd route is
    -- ~1200 waypoints, so the floor is 1 rather than 0.
    local spacingSlider = Theme:CreateSlider(content, "Waypoint spacing", 1, 50, 1)
    spacingSlider:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
    spacingSlider:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
    -- Shown-when-unset is the SERVER'S default (2 yd), via _navAsked. This
    -- used to read 5 -- a number the server was not using.
    spacingSlider:SetValue(self:_navAsked("nav.spacing"))
    spacingSlider:OnChanged(function(v)
        local yd = math.floor(v + 0.5)
        if not self._navSyncing then AA.Config:Set("nav.spacing", yd) end
        self:_navShow("nav.spacing", yd)
    end)
    self._navSpacingSlider = spacingSlider
    self._navSliders["nav.spacing"] = spacingSlider
    attachTip(spacingSlider, "The largest gap the server may leave between two "
        .. "waypoints, in yards.\n\n"
        .. "LOWER IS BIGGER: 1 yd on a 1200 yd route is about 1200 waypoints, "
        .. "which is why the floor is 1 and not 0. Raise it for fewer, longer "
        .. "legs; lower it when the corridor needs to hug detailed geometry.\n\n"
        .. "Applies from the NEXT route, not the one being walked.")
    self:_onRefresh(function() self:_navResync("nav.spacing") end)
    y = y - 46

    -- === PERIODIC JUMPS ===================================================
    --
    -- Owner, 2026-09-29: "can we add periodic jumps when moving in a straight
    -- line? not when we need to turn or anything though pls... also need a
    -- setting for this in settings -> travel, 2 thumb slider for periodic jumps,
    -- % change 30 - 100 or whatever you think will work better".
    --
    -- SECONDS, NOT A PERCENT CHANCE, and the offer to pick was taken up. A
    -- randomised probability is not a real control: drawing P from [30,100] and
    -- rolling against it is arithmetically the same as rolling against a fixed
    -- 65, so the second thumb would have moved nothing. An interval RANGE is a
    -- genuine two-thumb control, and the irregularity is the entire point -- the
    -- anti-AFK ping learned the same lesson, where a fixed 35 s cadence was the
    -- tell rather than the idle time.
    --
    -- Steering reads these (aa/systems/steering.lua, _periodicJump) and jumps
    -- only while forward is held and the facing error is inside a cone much
    -- tighter than the one that keeps it running -- never mid-turn, never
    -- swimming, never flying.
    local jumpBox = Theme:CreateCheckbox(content, "Jump occasionally while running")
    jumpBox:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    jumpBox:SetChecked(AA.Config:Get("nav.jump_enabled", true) and true or false)
    jumpBox:OnChanged(function(on) AA.Config:Set("nav.jump_enabled", on and true or false) end)
    attachTip(jumpBox, "Hop every so often on a straight run.\n\nOnly in a "
        .. "straight line: never while turning, recovering from a stuck, "
        .. "swimming or flying. A jump mid-turn also costs distance, because the "
        .. "character keeps its air velocity and cannot steer off the ground.")
    self._navJumpBox = jumpBox
    y = y - 26

    local JLO, JHI = 30, 100
    local curLo = tonumber(AA.Config:Get("nav.jump_min", JLO)) or JLO
    local curHi = tonumber(AA.Config:Get("nav.jump_max", JHI)) or JHI
    local jumpTip = "How long to wait between jumps, as a RANGE -- each gap is "
        .. "picked fresh inside it, with the odd quick follow-up hop and the odd "
        .. "long lull on top.\n\nThe range is the point. A fixed interval is a "
        .. "rhythm, and a rhythm is what stands out; the defaults aim for roughly "
        .. "one hop every 30 to 100 seconds, unevenly.\n\nSet both thumbs together "
        .. "for a fixed cadence if you would rather."
    -- OLD-LOADER FALLBACK, NOT DEAD CODE. theme.lua ships in the LOADER
    -- (tools/pack_engine.py LOADER_SET) while this panel ships in the engine
    -- bundle, so a customer whose loader predates CreateRangeSlider would get
    -- "attempt to call a nil value" and lose the whole Travel page. Two plain
    -- sliders, same two keys -- until their loader self-updates. Same trade as
    -- aa/ui/rotation_settings.lua:862.
    if type(Theme.CreateRangeSlider) == "function" then
        local jumpRange = Theme:CreateRangeSlider(content, "Jump every", 3, 180, 1)
        jumpRange:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        jumpRange:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y)
        jumpRange:SetFormatter(function(a, b)
            return ("%ds \226\128\147 %ds"):format(math.floor(a + 0.5), math.floor(b + 0.5))
        end)
        jumpRange:SetValues(curLo, curHi)
        jumpRange:OnChanged(function(a, b)
            local lo2, hi2 = math.floor(a + 0.5), math.floor(b + 0.5)
            if hi2 < lo2 then lo2, hi2 = hi2, lo2 end
            AA.Config:Set("nav.jump_min", lo2)
            AA.Config:Set("nav.jump_max", hi2)
        end)
        attachTip(jumpRange, jumpTip)
        self._navJumpRange = jumpRange
        self:_onRefresh(function() jumpRange:SetValues(
            tonumber(AA.Config:Get("nav.jump_min", JLO)) or JLO,
            tonumber(AA.Config:Get("nav.jump_max", JHI)) or JHI) end)
        y = y - 46
    else
        local loS = Theme:CreateSlider(content, "Jump no sooner than", 3, 180, 1)
        loS:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        loS:SetValue(curLo)
        loS:SetValueText(curLo .. " s")
        loS:OnChanged(function(v)
            local s = math.floor(v + 0.5)
            loS:SetValueText(s .. " s")
            AA.Config:Set("nav.jump_min", s)
        end)
        attachTip(loS, jumpTip)
        y = y - 46
        local hiS = Theme:CreateSlider(content, "Jump no later than", 3, 180, 1)
        hiS:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        hiS:SetValue(curHi)
        hiS:SetValueText(curHi .. " s")
        hiS:OnChanged(function(v)
            local s = math.floor(v + 0.5)
            hiS:SetValueText(s .. " s")
            AA.Config:Set("nav.jump_max", s)
        end)
        attachTip(hiS, jumpTip)
        y = y - 46
    end

    -- === EDGE CAUTION =====================================================
    --
    -- Owner, 2026-09-24: "a slider ... where we can advise on a tollerance for
    -- how close to run to edges / objects".
    --
    -- The knob already existed and was already being SENT -- nav.lua's TUNING
    -- table has ("nav.edge_caution" -> config.edge_caution, default 3.0) and
    -- _tuning() puts it in the `config` object on every /session/start. It had
    -- simply never been surfaced, so the only way to change it was to edit the
    -- config file by hand.
    --
    -- SHIPPED DEFAULT STAYS 3, deliberately, even though the request said "like
    -- 5". Changing it here would silently re-shape pathing for every existing
    -- user on every flavour, including retail, on the strength of one offhand
    -- number -- and the slider is right there to move. An UNSET knob is also
    -- omitted rather than sent at a client-side default ([NAV-11.13]), so 3 is
    -- what the server is already using today.
    --
    -- Capped at 20 rather than the wire's 1000: this is yards of clearance, and
    -- a value large enough to push a corridor off every ledge in the zone turns
    -- "cautious" into "no route at all".
    local edgeSlider = Theme:CreateSlider(content, "Edge caution", 0, 20, 0.5)
    edgeSlider:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
    edgeSlider:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
    -- Value first, handler second -- see the smoothing slider above.
    edgeSlider:SetValue(self:_navAsked("nav.edge_caution"))
    edgeSlider:OnChanged(function(v)
        local yd = math.floor(v * 2 + 0.5) / 2
        if not self._navSyncing then AA.Config:Set("nav.edge_caution", yd) end
        self:_navShow("nav.edge_caution", yd)
    end)
    self._navEdgeSlider = edgeSlider
    self._navSliders["nav.edge_caution"] = edgeSlider
    -- WHAT IT ACTUALLY DOES, 2026-09-29. Measured live on two routes: no
    -- positional change at all from 0 through 6, first movement at 7. The
    -- server only pushes a corner when the wall is CLOSER than this value, so
    -- below the corridor's natural clearance it is a no-op. That threshold is
    -- a property of the corridor, not of the knob -- deliberately NOT
    -- hardcoded here.
    attachTip(edgeSlider, "How much clearance the route keeps from ledges, walls "
        .. "and objects, in yards. Shipped default 3.\n\n"
        .. "It only pushes where the path is TIGHTER than this. On open ground "
        .. "the corridor is already wider than a small value, so small values "
        .. "change nothing there -- raise it until the route moves, and how far "
        .. "that is depends on the terrain, not on the slider.\n\n"
        .. "0 is not off: the server keeps a 1.5 yd minimum.\n\n"
        .. "Capped at 20 on purpose: a value large enough to push the corridor "
        .. "off every ledge in the zone turns 'cautious' into 'no route at "
        .. "all'.\n\n"
        .. "Applies from the NEXT route, not the one being walked.")
    self:_onRefresh(function() self:_navResync("nav.edge_caution") end)
    y = y - 46

    -- === ROAD CENTRING ====================================================
    --
    -- Owner, 2026-09-29: "i want it to also walk in the middle of roads".
    --
    -- nav.road_weight was in nav.lua's TUNING table, sent by _tuning() and
    -- honoured by the server -- with no widget anywhere, so it could not be
    -- asked for. The only centring that ever happened was the server default.
    --
    -- It is a cost multiplier on OFF-ROAD ground (road_bias.cpp), so higher
    -- sticks to roads harder, AND `> 0` is the gate for road-band centring
    -- (session_cache.cpp). 0 therefore genuinely means off: roads ignored and
    -- the edge of the road is as good as its middle. Not a percentage.
    --
    -- 0..10 is the SERVER'S clamp (kRoadWeightMin/Max). Step 0.1 because the
    -- bottom of the range is where the action is -- measured, 0 vs 5 took a
    -- route from 510 waypoints / 2829 yd to 318 / 1683 yd.
    --
    -- Greyed out with "no road data" when /health says this flavour has no
    -- road overlay (classic_beta, today). Disabled-and-explained, not hidden:
    -- a missing control reads as a bug.
    local roadSlider = Theme:CreateSlider(content, "Road centring", 0, 10, 0.1)
    roadSlider:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
    roadSlider:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
    -- Value first, handler second -- see the smoothing slider above.
    roadSlider:SetValue(self:_navAsked("nav.road_weight"))
    roadSlider:OnChanged(function(v)
        local w = math.floor(v * 10 + 0.5) / 10
        if not self._navSyncing then AA.Config:Set("nav.road_weight", w) end
        self:_navShow("nav.road_weight", w)
    end)
    self._navRoadSlider = roadSlider
    self._navSliders["nav.road_weight"] = roadSlider
    attachTip(roadSlider, "How hard the route sticks to roads, and whether it "
        .. "walks down the MIDDLE of them.\n\n"
        .. "Higher makes off-road ground more expensive, so routes take the road "
        .. "even when cutting across would be shorter. Any value above 0 also "
        .. "centres the path on the road instead of hugging its edge. 0 is off: "
        .. "roads are ignored entirely. Shipped default 2.0.\n\n"
        .. "Strong: small moves matter. 5 can reshape a long route completely.\n\n"
        .. "Greyed out, reading 'no road data', on a game version the nav "
        .. "server has no road map for -- there is nothing for it to centre "
        .. "on there.\n\n"
        .. "Applies from the NEXT route, not the one being walked.")
    self:_onRefresh(function() self:_navResync("nav.road_weight") end)
    y = y - 46

    -- === STEEPEST SLOPE ===================================================
    --
    -- Tester, 2026-10-09: "Pathing, add a slider for terrain slope tolerance
    -- as 44% is still an issue, add a slider and reduce to 38%".
    --
    -- DEGREES. The 44 is the nav server's uphill limit on classic and is
    -- degrees; the bot's own limit was a fixed 40 degrees and is now this
    -- setting, default 38. See THE SLOPE LIMIT above and steering.lua.
    local St = AA.Steering
    local slopeSlider = Theme:CreateSlider(content, "Steepest slope to walk (degrees)", 25, 50, 1)
    slopeSlider:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
    slopeSlider:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
    -- Value first, handler second -- see the smoothing slider above.
    slopeSlider:SetValue(self:_slopeAsked())
    slopeSlider:SetValueText(self:_slopeText(self:_slopeAsked()))
    slopeSlider:OnChanged(function(v)
        local deg = math.floor(v + 0.5)
        if not self._navSyncing then AA.Config:Set("nav.slope_max", deg) end
        slopeSlider:SetValueText(self:_slopeText(deg))
    end)
    self._navSliders["nav.slope_max"] = slopeSlider
    attachTip(slopeSlider, "The steepest ground the bot will treat as walkable. "
        .. "Shipped default " .. ((St and St.SLOPE_DEFAULT) or 38) .. ".\n\n"
        .. "Degrees of incline, not percent grade. The readout shows both: "
        .. "38 degrees is a 78% grade (rise over run), 44 degrees is 97%, "
        .. "45 degrees is 100%.\n\n"
        .. "LOWER: gives up on a hill it is failing to climb sooner and asks "
        .. "for a way round it, and will not cut a corner across ground that "
        .. "steep.\n"
        .. "HIGHER: keeps pushing at steeper ground, and is more likely to get "
        .. "stuck sliding on it.\n\n"
        .. "What it does NOT do: the nav server plans routes with its own fixed "
        .. "limit (44 degrees on Classic) and does not take this setting, so a "
        .. "route can still be drawn over ground steeper than the number here. "
        .. "The bot then refuses it where it meets it.\n\n"
        .. "Takes effect straight away.")
    self:_onRefresh(function() self:_slopeResync("nav.slope_max") end)
    y = y - 46

    -- === KEEP AWAY FROM WALLS AND OBJECTS =================================
    --
    -- AANav v2.6.46+ takes `config.wall_clearance`. Sent on every route when
    -- above 0, on every flavour; an older server ignores it (and the log says
    -- so once). Unlike the NAV_KNOBS above, the server echoes it only as
    -- present/absent, so there is no asked-vs-used readout.
    local wallSlider = Theme:CreateSlider(content, "Keep away from walls and objects (yd)", 0, 3, 0.25)
    wallSlider:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
    wallSlider:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
    wallSlider:SetValue(self:_wallAsked())
    wallSlider:SetValueText(self:_wallText(self:_wallAsked()))
    wallSlider:OnChanged(function(v)
        local yd = math.floor(v * 4 + 0.5) / 4
        if not self._navSyncing then AA.Config:Set("nav.wall_clearance", yd) end
        wallSlider:SetValueText(self:_wallText(yd))
    end)
    self._navSliders["nav.wall_clearance"] = wallSlider
    attachTip(wallSlider, "How far routes stay from walls, posts, signs and other "
        .. "obstacles. 0 turns it off. Needs AANav v2.6.46 or newer.")
    self:_onRefresh(function() self:_wallResync("nav.wall_clearance") end)
    y = y - 46

    -- Road-edge clearance and narrow-way centring: the same request knobs,
    -- echoed by the server only when in force (one combined log line if not).
    local roadSlider = Theme:CreateSlider(content, "Keep away from road edges (yd)", 0, 3, 0.25)
    roadSlider:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
    roadSlider:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
    roadSlider:SetValue(self:_roadAsked())
    roadSlider:SetValueText(self:_yardsText(self:_roadAsked()))
    roadSlider:OnChanged(function(v)
        local yd = math.floor(v * 4 + 0.5) / 4
        if not self._navSyncing then AA.Config:Set("nav.road_clearance", yd) end
        roadSlider:SetValueText(self:_yardsText(yd))
    end)
    self._navSliders["nav.road_clearance"] = roadSlider
    attachTip(roadSlider, "How far inside a road's edge routes stay, and keeps routes "
        .. "on the road round bends. 0 turns it off. Needs AANav v2.6.46 or newer.")
    self:_onRefresh(function() self:_yardsResync("nav.road_clearance", self._roadAsked) end)
    y = y - 46

    local centreSlider = Theme:CreateSlider(content, "Walk the middle of anything narrower than (yd)", 0, 12, 1)
    centreSlider:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
    centreSlider:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
    centreSlider:SetValue(self:_centreAsked())
    centreSlider:SetValueText(self:_yardsText(self:_centreAsked()))
    centreSlider:OnChanged(function(v)
        local yd = math.floor(v + 0.5)
        if not self._navSyncing then AA.Config:Set("nav.centre_width", yd) end
        centreSlider:SetValueText(self:_yardsText(yd))
    end)
    self._navSliders["nav.centre_width"] = centreSlider
    attachTip(centreSlider, "Bridges, ramps, stairs and corridors narrower than this are "
        .. "walked down the middle. 0 turns it off. Needs wall clearance on, and "
        .. "AANav v2.6.46 or newer.")
    self:_onRefresh(function() self:_yardsResync("nav.centre_width", self._centreAsked) end)
    y = y - 46

    -- nav.snap_z (default ON): the server returns true ground heights. Sent as
    -- config.snap_z on every route; an older server ignores it (same log line).
    local snapBox = Theme:CreateCheckbox(content, "Put route points on the ground")
    snapBox:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
    snapBox:SetChecked(AA.Config:Get("nav.snap_z", true) ~= false)
    snapBox:OnChanged(function(on) AA.Config:Set("nav.snap_z", on and true or false) end)
    attachTip(snapBox, "The nav server gives every route point its real ground height, "
        .. "so points no longer float above dips or sink into hills. "
        .. "Needs AANav v2.6.47 or newer.")
    self:_onRefresh(function()
        snapBox:SetChecked(AA.Config:Get("nav.snap_z", true) ~= false)
    end)
    y = y - 26

    -- nav.avoid_objects (default ON, aa/systems/obstacles.lua): spawned game
    -- objects -- carts, crates, fires -- go on every route as keep-out circles
    -- and Steering walks round them. Independent of the aggro-ring mode.
    local objBox = Theme:CreateCheckbox(content, "Route round game objects")
    objBox:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
    objBox:SetChecked(AA.Config:Get("nav.avoid_objects", true) ~= false)
    objBox:OnChanged(function(on) AA.Config:Set("nav.avoid_objects", on and true or false) end)
    attachTip(objBox, "Carts, crates, gear piles and fires the server spawns are not in the "
        .. "navmesh. With this on, routes keep clear of them and the bot walks round one "
        .. "a route still crosses. Objects it got stuck on are always avoided. "
        .. "Needs AANav v2.6.54 or newer for the route half.")
    self:_onRefresh(function()
        objBox:SetChecked(AA.Config:Get("nav.avoid_objects", true) ~= false)
    end)
    y = y - 26

    -- nav.grid_route (default OFF, developer toggle, classic_beta only): ask the
    -- server to route on the grid tiles. Sent as config.grid_route = true only
    -- when this is on AND the client is classic_beta (aa/systems/nav.lua
    -- Nav._gridRouteOn). Not a combat switch, so it lives here with the rest of
    -- the navigation knobs; the control is not built on any other flavour.
    local isForever = false
    if AA.Flavour and AA.Flavour.Get then
        local okF, fl = pcall(AA.Flavour.Get, AA.Flavour)
        isForever = okF and fl == "classic_beta"
    end
    if isForever then
        local gridBox = Theme:CreateCheckbox(content, "Route on grid tiles (dev)")
        gridBox:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
        gridBox:SetChecked(AA.Config:Get("nav.grid_route", false) == true)
        gridBox:OnChanged(function(on) AA.Config:Set("nav.grid_route", on and true or false) end)
        attachTip(gridBox, "Developer option. Asks the nav server to plan routes on "
            .. "the grid tiles instead of the navmesh. Off by default; the server "
            .. "falls back to the navmesh when it cannot, and says why in the log. "
            .. "WoW: Forever only. Needs a nav server with grid routing.")
        self:_onRefresh(function()
            gridBox:SetChecked(AA.Config:Get("nav.grid_route", false) == true)
        end)
        y = y - 26
    end

    -- Paint every readout now, and again whenever the server tells us more:
    -- the first route after login is what fills EffectiveTuning, and /health
    -- is what says whether roads or smoothing exist on this flavour -- both
    -- usually land after this page is built.
    self:_navShowAll()
    if AA.Nav and AA.Nav.OnTuningInfo then
        AA.Nav:OnTuningInfo("settings", function() self:_navShowAll() end)
    end

    content = Theme:FlowOf(content):End(y)

    -- ROUTE DRAWING moved to Settings > Draws (owner, 2026-11-07); see
    -- Settings:_buildRouteDrawing. Same keys, same controls.

    -- === CROSS-CONTINENT: SHOWN, BUT DISABLED ON PURPOSE ==================
    --
    -- The owner asked for "Enable Cross Continent" with Boats / Flight Masters
    -- / Portals under it. NONE of that exists in V2: aa/systems/navigation.lua
    -- :812-823 is an explicit NOT PORTED block -- Nav:WorldMoveTo refuses and
    -- returns false, because V1's hearthstone / class-teleport / portal /
    -- taxi-boarding machinery (each with its own confirm and transit wait) was
    -- never brought across, and a version that just flew at a destination on
    -- another continent would fly into the ocean.
    --
    -- So these render in the shape that was asked for, and are DISABLED with
    -- the reason on screen. Shipping them live would be five controls that
    -- write config keys nothing reads -- the exact failure this project keeps
    -- getting bitten by. They become real the moment WorldMoveTo is ported;
    -- the wiring is then one line each.
    y = y - 10
    local ccHeader
    ccHeader, content = Theme:FlowOf(content):Begin("crosscont", "Cross-Continent Travel", "gold", y)
    y = y - 22

    local ccNote = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(ccNote, 10, "yellow")
    ccNote:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    ccNote:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y)
    ccNote:SetJustifyH("LEFT")
    ccNote:SetWordWrap(true)
    ccNote:SetSpacing(2)
    ccNote:SetText("Routes between continents and zones: walking legs plus the "
        .. "boats, zeppelins, flight masters and portals the nav server knows. "
        .. "Untick a kind to keep routes off it.")
    y = y - 38

    -- LIVE since world routing landed: aa/systems/navigation.lua reads every
    -- one of these through worldCfg (panel key, then V1's key, then default).
    -- The initial tick mirrors that exact lookup, defaults included, so the box
    -- shows what the router will actually do.
    self._ccBoxes = {}
    local CC = {
        { "Enable Cross Continent", "nav.cc_enabled",        "nav.use_portals",       true },
        { "Boats and Zeppelins",    "nav.cc_boats",          nil,                     true },
        { "Flight Masters",         "nav.cc_flightmasters",  "nav.use_flightmaster",  true },
        { "Portals",                "nav.cc_portals",        nil,                     true },
        { "Hearthstone",            "nav.cc_hearthstone",    "nav.use_mage_portals",  false },
    }
    local function ccValue(row)
        local v = AA.Config:Get(row[2])
        if v == nil and row[3] then v = AA.Config:Get(row[3]) end
        if v == nil then v = row[4] end
        return v == true
    end
    for i = 1, #CC do
        local row = CC[i]
        local box = Theme:CreateCheckbox(content, row[1])
        box:SetPoint("TOPLEFT", content, "TOPLEFT", (i == 1) and 8 or 24, y)
        box:SetChecked(ccValue(row))
        box:OnChanged(function(on) AA.Config:Set(row[2], on and true or false) end)
        self._ccBoxes[#self._ccBoxes + 1] = box
        y = y - 22
    end
    y = y - 6

    -- "CORRIDOR DRAWING" IS GONE (2026-10-10). Owner: "we have 2 path draws (for
    -- some reason)". The corridor was the second one -- AA.Travel's own circles,
    -- labels and lines over the same route -- and it steps aside whenever the
    -- route is drawn as a ribbon (aa/systems/travel.lua, _drawPath), so a switch
    -- for it here would be a switch that does nothing.
    y = y - 4

    content = Theme:FlowOf(content):End(y)

    -- FLIGHT OVERLAY moved to Settings > Draws with Route Drawing (owner,
    -- 2026-11-07); see Settings:_buildFlightDraws. Same keys, same gate.

    -- === STUCK RECOVERY ==================================================
    --
    -- MOVED here from Settings -> Inventory (owner, 2026-08-05). It is a
    -- movement setting and belongs beside the rest of them.
    --
    -- "we must try to resolve the stuck first, this must be a HARD stuck". It
    -- is: the last resort runs only after THREE moves in a row have failed on
    -- one spot, each of them with Steering's whole recovery ladder behind it.
    --
    -- THE CHECKBOX THAT WAS HERE DID NOTHING. "Hearthstone if hard stuck" set
    -- nav.hearthstone_if_stuck, and the only reader published an intent on the
    -- state line that no system acted on. AA.StuckReport
    -- (aa/systems/stuck_report.lua) is the system: it decides when being stuck
    -- is terminal and does what is chosen here. A box that was ticked reads as
    -- "Hearthstone" -- the report folds the old key into the new one.
    local hsHdr
    hsHdr, content = Theme:FlowOf(content):Begin("stuck", "Stuck Recovery", "gold", y)
    y = y - 24

    local lrLabel = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(lrLabel, 11, "text_secondary")
    lrLabel:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    lrLabel:SetText("When hard stuck")
    local lrDD = Theme:CreateDropdown(content, 150, 20)
    lrDD:SetPoint("TOPLEFT", content, "TOPLEFT", 130, y + 3)
    lrDD:SetOptions({
        { key = "none",   text = "Do nothing" },
        { key = "stop",   text = "Stop the bot" },
        { key = "hearth", text = "Hearthstone" },
    })
    lrDD:SetOnChange(function(key)
        AA.Config:Set("nav.stuck_last_resort", key)
        AA.Config:Save()
    end)
    y = y - 28

    -- "Stucks this session: N (last: <reason> at x, y)". Read when the page is
    -- opened (Refresh), never on a timer: it is a count, not a gauge.
    local stuckLine = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(stuckLine, 10, "text_secondary")
    stuckLine:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    stuckLine:SetPoint("RIGHT", content, "RIGHT", -8, 0)
    stuckLine:SetJustifyH("LEFT")
    y = y - 18

    local function syncStuck()
        local m = AA.Config:Get("nav.stuck_last_resort", nil)
        if m == nil and AA.Config:Get("nav.hearthstone_if_stuck", false) == true then m = "hearth" end
        local SR, line = AA.StuckReport, nil
        if SR then
            pcall(function() m = SR:Mode() end)
            pcall(function() line = SR:Summary() end)
        end
        if m ~= "stop" and m ~= "hearth" then m = "none" end
        lrDD:SetValue(m)
        stuckLine:SetText(line or "Stucks this session: 0")
    end
    syncStuck()
    self:_onRefresh(function()
        -- Re-reads "nav.stuck_last_resort" (and the retired
        -- "nav.hearthstone_if_stuck" it replaced) and the session's count.
        syncStuck()
    end)

    local hsNote = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(hsNote, 10, "text_dim")
    hsNote:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
    hsNote:SetPoint("RIGHT", content, "RIGHT", -8, 0)
    hsNote:SetJustifyH("LEFT")
    hsNote:SetWordWrap(true)
    hsNote:SetText("Hard stuck is three failed moves in a row on one spot, each after "
        .. "every jump and jiggle was tried. It is always logged and sent to Discord "
        .. "(Notifications > stuck). The hearthstone is used once, out of combat, at most "
        .. "every 15 minutes; if it cannot be used within 30 seconds the bot stops instead.")
    y = y - 54
    content = Theme:FlowOf(content):End(y)

    -- Must run AFTER both mount pickers, since _addMountPicker is what
    -- registers the enablers this drives.
    self:_syncMountGate()
    self:_syncFlightDraw()

    return -y + 12
end

function Settings:_buildProfiles(content)
    local y = -6

    local profHeader = Theme:SectionHeader(content, "Profiles", "gold")
    profHeader:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y)
    y = y - 24

    y = self:_addCharacterSection(content, y)

    return -y + 12
end

-- === DRAWS ===============================================================
--
-- The combat overlay toggles. Until 2.64.0 these existed ONLY inside the engine's own
-- window -- the drawings bundle builds its tab with AA.UI:New("Drawings"),
-- and that window is now hidden (de-merge stage 3), so without this page the
-- overlays would be on with no way to configure them.
--
-- BUILT FROM THE LIVE TABLE, not a hardcoded list. The bundle's gui creates its
-- options BY SPEC AND ROLE -- draw_melee_range only for melee/tank/monk,
-- draw_circle_best_friend_target only for healers, draw_port only for
-- warlock/monk (drawings_gui.lua:23,34,81). A fixed list of 25 would show a
-- Balance druid six toggles that do nothing, and would miss any the engine adds.
-- Enumerating the table means this page is always exactly the current
-- character's options.
--
-- WRITES GO STRAIGHT INTO ns.drawing_settings, which is what the twelve drawing
-- files read every frame. No copy, no sync, nothing to fall out of step.

-- draw_bg_enemy_flag_carriers -> "BG enemy flag carriers"
local function prettyDrawKey(key)
    local t = tostring(key):gsub("^draw_", ""):gsub("_", " ")
    t = t:gsub("^%l", string.upper)
    t = t:gsub("%f[%a]bg%f[%A]", "BG"):gsub("%f[%a]aoe%f[%A]", "AoE")
    t = t:gsub("%f[%a]cc%f[%A]", "CC"):gsub("%f[%a]los%f[%A]", "LoS")
    return t
end

-- === TAKEN OFF THIS PAGE ==================================================
--
-- Owner, 2026-10-10: "remove bg related draw toggles, remove circle best enemy,
-- collapsing void, bg name size slider".
--
-- THE CONTROL IS REMOVED, NOT THE SETTING. Each of these keys still exists in
-- the drawing suite and keeps whatever value it has -- three of them default
-- ON (the two best-enemy circles and Collapsing Void). Nothing here forces
-- them off: that is a behaviour change nobody asked for, and on retail the
-- battleground ones still have their own home on the Battlegrounds panel. What
-- changes is only that Settings > Draws no longer lists them, on any client.
local DRAWS_REMOVED = {
    draw_circle_best_enemy_melee_target = true,
    draw_circle_best_enemy_target       = true,
    draw_collapsing_void                = true,
}
local function drawsKeyRemoved(key)
    if type(key) ~= "string" then return false end
    if DRAWS_REMOVED[key] then return true end
    return key:find("^draw_bg_") ~= nil         -- every battleground toggle, and the name size slider
end
Settings._drawsKeyRemoved = drawsKeyRemoved

-- === 3D SHAPES (AA.MeshDraw) =============================================
--
-- Owner, 2026-10-10, of the mesh library's switches: "all these draws should be
-- settings in settings -> draws". They were config keys and a slash command.
--
-- FIRST ON THE PAGE, above the combat overlays: the rest of _buildDraws returns
-- early when the drawing suite has not loaded, and these do not depend on it --
-- the library draws with the bot stopped.
--
-- Every key is one aa/ui/mesh_draw.lua reads (MeshDraw.SETTINGS); the default
-- shown is the library's own field, so the page cannot disagree with it.
-- Returns the new y.
function Settings:_buildMeshDraws(content, y)
    local MD = AA.MeshDraw
    if not MD then return y end

    local hdr
    hdr, content = Theme:FlowOf(content):Begin("shapes3d", "3D Shapes", "gold", y)
    y = y - 22

    local note = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(note, 10, "text_dim")
    note:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    note:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y)
    note:SetJustifyH("LEFT")
    note:SetWordWrap(true)
    note:SetText("Spinning markers and orbits drawn in the world. They draw whether or not "
        .. "the bot is running. |cff8fd3ff/aamesh|r shows every shape, "
        .. "|cff8fd3ff/aamesh orbit|r the orbits, |cff8fd3ff/aamesh off|r clears them.")
    y = y - 34

    local function changed() if MD.SettingsChanged then MD:SettingsChanged() end end

    local function box(label, key, field, tip)
        local b = Theme:CreateCheckbox(content, label)
        b:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
        local function read() return AA.Config:Get(key, MD[field]) and true or false end
        b:SetChecked(read())
        b:OnChanged(function(on)
            AA.Config:Set(key, on and true or false)
            changed()
        end)
        attachTip(b, tip)
        self:_onRefresh(function() b:SetChecked(read()) end)
        y = y - 26
        return b
    end

    box("Draw 3D shapes", "draw.mesh_enabled", "ENABLED",
        "The master switch. Off hides every shape and orbit and stops all the work "
        .. "behind them; whatever placed them keeps them, so switching back on "
        .. "brings them back.")
    -- "Hide shapes my character cannot see" (draw.mesh_los) was removed on
    -- 2026-11-01: it is always on now, on every flavour (aa/ui/mesh_draw.lua).
    box("Half rate while the camera is still", "draw.mesh_calm_half", "CALM_HALF",
        "While the camera is not moving, spinning shapes are redrawn every other "
        .. "frame, which roughly halves their cost. While the camera moves they "
        .. "are always redrawn every frame. Turn this off if a spin looks less "
        .. "smooth to you than it should.")
    box("Less detail at a distance", "draw.mesh_lod", "LOD",
        "Shapes that carry lighter versions of themselves switch to them as they "
        .. "get further away. Turn this off to keep full detail at any distance, "
        .. "at a cost.")
    y = y - 4

    local function slider(label, key, field, lo, hi, step, fmt, tip)
        local s = Theme:CreateSlider(content, label, lo, hi, step)
        s:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
        s:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
        local function read() return tonumber(AA.Config:Get(key, MD[field])) or MD[field] end
        local function round(v) return math.floor(v / step + 0.5) * step end
        s:SetValue(read())
        s:SetValueText(string.format(fmt, read()))
        s:OnChanged(function(v)
            v = round(v)
            s:SetValueText(string.format(fmt, v))
            AA.Config:Set(key, v)
            changed()
        end)
        attachTip(s, tip)
        self:_onRefresh(function()
            s:SetValue(read())
            s:SetValueText(string.format(fmt, read()))
        end)
        y = y - 46
        return s
    end

    slider("Time allowed per frame", "draw.mesh_budget_ms", "BUDGET_MS", 0.5, 6, 0.5, "%.1f ms",
        "How much of each frame may be spent redrawing shapes. When there is more "
        .. "to draw than fits, the further shapes are redrawn less often -- your "
        .. "frame rate is not what pays. A 60 fps frame is 16.7 ms. Shapes within "
        .. "20 yards are always redrawn, so a crowd at your feet can exceed this.")
    slider("Draw distance", "draw.mesh_max_distance", "MAX_DISTANCE", 20, 200, 10, "%.0f yd",
        "Shapes further away than this are not drawn at all. Something that "
        .. "placed a shape with its own distance keeps its own.")
    content = Theme:FlowOf(content):End(y)

    -- === EACH SHAPE, ON AND OFF ==========================================
    --
    -- Owner: "can we have toggles for each drawn item and the 3 orbits ...
    -- ensure it spawns infront of us wherever we are". A tick puts that shape
    -- up in front of the character where it is standing NOW; clearing it takes
    -- it down. These are not saved -- see PREVIEWS in aa/ui/mesh_draw.lua --
    -- so the boxes show what is actually up, re-read whenever the page is.
    if MD.Preview and MD.Shapes then
        local shapesHdr
        shapesHdr, content = Theme:FlowOf(content):Begin("shapes", "Shapes", "gold", y)
        y = y - 22
        local names = MD:Shapes()
        local COL_W = 170
        for i, name in ipairs(names) do
            local col, row = (i - 1) % 2, math.floor((i - 1) / 2)
            local b = Theme:CreateCheckbox(content, name:sub(1, 1):upper() .. name:sub(2))
            b:SetPoint("TOPLEFT", content, "TOPLEFT", 24 + col * COL_W, y - row * 24)
            b:SetChecked(MD:Previewing(name))
            b:OnChanged(function(on) MD:Preview(name, on and true or false) end)
            attachTip(b, "Place the " .. name .. " in front of your character, where you are "
                .. "standing now. Untick to remove it.")
            self:_onRefresh(function() b:SetChecked(MD:Previewing(name)) end)
        end
        y = y - math.ceil(#names / 2) * 24 - 8
        content = Theme:FlowOf(content):End(y)
    end

    -- A SAMPLE PATH: the ribbon the library would draw a route with, laid out
    -- in front of the character to look at. It changes nothing about how any
    -- real route is drawn today.
    if MD.PreviewPath then
        local pathHdr
        pathHdr, content = Theme:FlowOf(content):Begin("path", "Path", "gold", y)
        y = y - 22
        local b = Theme:CreateCheckbox(content, "Show a sample path")
        b:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
        b:SetChecked(MD:PreviewingPath())
        b:OnChanged(function(on) MD:PreviewPath(on and true or false) end)
        attachTip(b, "Lay a sample route in front of your character, drawn the way the bot's "
            .. "own route is: a glowing ribbon, orbs flowing toward the end, sparks, and dots at "
            .. "the corners. Walk along it and the part behind you goes. The settings below "
            .. "apply to it at once, so this is the way to see a change.")
        self:_onRefresh(function() b:SetChecked(MD:PreviewingPath()) end)
        y = y - 28

        -- HOW PATHS LOOK. Owner: "can we add settings for the paths pelase...
        -- show orbs, show sparks, width settings". Built from the library's own
        -- list (MeshDraw.PATH_KNOBS), saved, and applied at once to any path
        -- that is up -- so the sample above is the way to see a change.
        for _, knob in ipairs(MD.PATH_KNOBS or {}) do
            local key = knob.key
            if knob.kind == "toggle" then
                local t = Theme:CreateCheckbox(content, knob.label)
                t:SetPoint("TOPLEFT", content, "TOPLEFT", 44, y)
                t:SetChecked(MD:PathValue(key) and true or false)
                t:OnChanged(function(on) MD:SetPathValue(key, on and true or false) end)
                attachTip(t, knob.tip)
                self:_onRefresh(function() t:SetChecked(MD:PathValue(key) and true or false) end)
                y = y - 24
            else
                local s = Theme:CreateSlider(content, knob.label, knob.min, knob.max, knob.step)
                s:SetPoint("TOPLEFT", content, "TOPLEFT", 44, y - 4)
                s:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y - 4)
                local function read() return tonumber(MD:PathValue(key)) or knob.min end
                local function round(v) return math.floor(v / knob.step + 0.5) * knob.step end
                s:SetValue(read())
                s:SetValueText(string.format(knob.fmt, read()))
                s:OnChanged(function(v)
                    v = round(v)
                    s:SetValueText(string.format(knob.fmt, v))
                    MD:SetPathValue(key, v)
                end)
                self:_onRefresh(function()
                    s:SetValue(read())
                    s:SetValueText(string.format(knob.fmt, read()))
                end)
                y = y - 46
            end
        end
        y = y - 6
        content = Theme:FlowOf(content):End(y)
    end

    -- === THE THREE ORBITS, AND HOW EACH IS SET UP ========================
    --
    -- A switch per orbit and, under it, its knobs (MeshDraw.ORBIT_KNOBS:
    -- comets 1-5, radius, speed, trail length, sparks). The knobs ARE saved,
    -- and a change shows at once on an orbit that is up.
    if MD.PreviewOrbit and MD.ORBITS and MD.ORBIT_KNOBS then
        local orbitsHdr
        orbitsHdr, content = Theme:FlowOf(content):Begin("orbits", "Orbits", "gold", y)
        y = y - 22
        for _, orbit in ipairs(MD.ORBITS) do
            local id = orbit.id
            local b = Theme:CreateCheckbox(content, orbit.label)
            b:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
            b:SetChecked(MD:PreviewingOrbit(id))
            b:OnChanged(function(on) MD:PreviewOrbit(id, on and true or false) end)
            attachTip(b, "Put this orbit up round your character. It follows you. "
                .. "Untick to remove it.")
            self:_onRefresh(function() b:SetChecked(MD:PreviewingOrbit(id)) end)
            y = y - 28
            for _, knob in ipairs(MD.ORBIT_KNOBS) do
                local key = knob.key
                local s = Theme:CreateSlider(content, knob.label, knob.min, knob.max, knob.step)
                s:SetPoint("TOPLEFT", content, "TOPLEFT", 44, y)
                s:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
                local function read() return tonumber(MD:OrbitValue(id, key)) or knob.min end
                local function round(v) return math.floor(v / knob.step + 0.5) * knob.step end
                s:SetValue(read())
                s:SetValueText(string.format(knob.fmt, read()))
                s:OnChanged(function(v)
                    v = round(v)
                    s:SetValueText(string.format(knob.fmt, v))
                    MD:SetOrbitValue(id, key, v)
                end)
                self:_onRefresh(function()
                    s:SetValue(read())
                    s:SetValueText(string.format(knob.fmt, read()))
                end)
                y = y - 44
            end
            y = y - 6
        end
        content = Theme:FlowOf(content):End(y)
    end
    return y - 6
end

-- === ROUTE DRAWING (moved from Settings > Travel, owner 2026-11-07) =====
--
-- The AANav route overlay's controls: the draw-occlusion dropdown and "Show the
-- route being walked". Built here, on the Draws page, exactly as they were on
-- the Travel page -- same keys (nav.draw_path, draw.occlusion), same tips, same
-- refresh re-reads. Returns the new y.
function Settings:_buildRouteDrawing(content, y)
    -- === PATH DRAWING =====================================================
    --
    -- Owner, 2026-09-25: "draws are toggle off in settings -> travel so why do
    -- i see draws on my screen when questing and looting? also they are not
    -- the standard drwas that settings -> travel use".
    --
    -- Both halves were true. The only draw toggle on this page was "Flight
    -- Draws" (nav.draw), which gates flight.lua's overlay ONLY and is hidden
    -- entirely on Classic -- so on a classic client there was no draw control
    -- at all. The path overlay the user was actually seeing is
    -- navigation.lua's drawActivePath, gated by `nav.draw_path`, a key that
    -- defaulted ON and had no UI anywhere. Toggling the visible control could
    -- never have affected it.
    -- "Route Drawing", not "Path Drawing": the corridor block 90 lines below
    -- used to carry the IDENTICAL header and colour while gating something
    -- else entirely (AA.Travel:SetVisuals and its blue/orange/green legend).
    -- A user who found this one and its four route controls had no reason to
    -- scroll on, so the toggle for the circles still on their screen sat
    -- under a heading they had already read. Each header now names what it
    -- gates: this one is the AANav route being walked.
    local drawHeader
    drawHeader, content = Theme:FlowOf(content):Begin("routedraw", "Route Drawing", "gold", y)
    y = y - 22

    -- Its own method: this function is near PUC-Lua's cap on locals.
    y = self:_buildDrawOcclusion(content, y)

    local pathBox = Theme:CreateCheckbox(content, "Show the route being walked")
    pathBox:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
    pathBox:SetChecked(AA.Config:Get("nav.draw_path", true) and true or false)
    pathBox:OnChanged(function(on) AA.Config:Set("nav.draw_path", on and true or false) end)
    attachTip(pathBox, "Draw the route the bot is currently walking, as a ribbon on "
        .. "the ground. This is the overlay you see during questing, looting and "
        .. "gathering. How it looks -- width, orbs, sparks, glow -- is on "
        .. "Settings > Draws, under Path.")
    self:_onRefresh(function()
        pathBox:SetChecked(AA.Config:Get("nav.draw_path", true) and true or false)
    end)
    y = y - 26

    -- CIRCLES, LINE AND CIRCLE SIZE ARE GONE FROM HERE (2026-10-10). The route is
    -- an AA.MeshDraw ribbon now and how it looks is Settings > Draws > Path. The
    -- three keys still exist for the one case that reads them -- the old drawing
    -- on a client the library cannot draw on -- and stay at their defaults.
    y = y - 4
    content = Theme:FlowOf(content):End(y)
    return y
end

-- === FLIGHT OVERLAY (moved from Settings > Travel, owner 2026-11-07) ======
--
-- Moved with Route Drawing: it is a drawing switch, and sat on the Travel page
-- under Cross-Continent Travel for no reason but build order. Same gate, same
-- keys (nav.draw, nav.fly_show_scan). Returns the new y.
function Settings:_buildFlightDraws(content, y)
    -- FLIGHT OVERLAY. nav.draw is a real, already-consulted key:
    -- aa/systems/flight.lua:5352 returns out of _drawFlight unless it is set.
    -- Same for nav.fly_show_scan (5411/5449/5459), which gates the fan-scan
    -- dots, the scan bubble and the lidar cloud specifically.
    --
    -- HIDDEN WHERE THERE IS NO FLYING (owner, 2026-09-23: "settings travel path
    -- drawing (flight draws) can be removed..."). There is no flying in 1.60, so
    -- every control in this block -- the overlay toggle, its colour legend, the
    -- scan/lidar debug view and the flight-state list -- describes something that
    -- can never happen there. Hidden, not deleted.
    --
    -- hasNoFlying(), NOT isClassicFlavour() -- review, 2026-09-26, same
    -- correction as the flying controls above. aa/systems/flight.lua is not
    -- retail-only machinery despite its Dragonriding header: Nav:_launchFlight
    -- hands EVERY flight leg to AA.Flight:StartFlight, and navigation.lua gates
    -- that on HasNoFlying -- so on anniversary (TBC) and classic (MoP) this
    -- overlay is the only view of a flight the bot really does perform. Gating
    -- it on the whole Classic set removed the debugging view from two clients
    -- that fly.
    --
    -- The `y` advances are INSIDE the gate with the widgets, so on a flightless
    -- client the Stuck Recovery header below simply starts where the nav-path
    -- legend ended rather than 200px lower with nothing in between.
    if not hasNoFlying() then
        local _fh
        _fh, content = Theme:FlowOf(content):Begin("flightdraw", "Flight Overlay", "gold", y)
        y = y - 24
        local flightBox = Theme:CreateCheckbox(content, "Flight Draws")
        flightBox:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        flightBox:SetChecked(AA.Config:Get("nav.draw") and true or false)
        flightBox:OnChanged(function(on)
            AA.Config:Set("nav.draw", on and true or false)
            Settings:_syncFlightDraw()
        end)
        self._flightDrawBox = flightBox
        y = y - 26

        -- THIS LEGEND DESCRIBES WHAT IS ACTUALLY DRAWN, which is keyed by ELEMENT,
        -- not by state -- read off aa/systems/flight.lua:_drawFlight rather than
        -- invented. The state is rendered as TEXT in the white HUD line; it is not
        -- currently colour-coded per state, so this does not claim that it is.
        -- Colouring the state readout per state is a flight.lua change and that
        -- file is owned by concurrent work right now.
        local flightLegend = content:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(flightLegend, 10, "text_dim")
        flightLegend:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
        flightLegend:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y)
        flightLegend:SetJustifyH("LEFT")
        flightLegend:SetWordWrap(true)
        flightLegend:SetSpacing(2)
        flightLegend:SetText(
            "|cffff7f00Orange|r  destination marker and distance readout\n"
            .. "|cff33ff73Green|r  landing spot when it is offset (walk from here)\n"
            .. "|cff00ffffCyan|r  route line to the current target, approach arrow\n"
            .. "|cffffff00Yellow|r  target-altitude ring, turns "
            .. "|cffff4444Red|r while more than 10 yd below it\n"
            .. "|cffff00ffMagenta|r  scan bubble\n"
            .. "|cffffffffWhite|r  HUD line: state, altitude, clearance, target, "
            .. "speed, steering")
        y = y - 84

        local scanBox = Theme:CreateCheckbox(content, "Show flight scan and lidar")
        scanBox:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
        scanBox:SetChecked(AA.Config:Get("nav.fly_show_scan") and true or false)
        scanBox:OnChanged(function(on)
            AA.Config:Set("nav.fly_show_scan", on and true or false)
        end)
        self._flightScanBox = scanBox
        y = y - 24

        local scanNote = content:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(scanNote, 10, "text_dim")
        scanNote:SetPoint("TOPLEFT", content, "TOPLEFT", 40, y)
        scanNote:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y)
        scanNote:SetJustifyH("LEFT")
        scanNote:SetWordWrap(true)
        scanNote:SetSpacing(2)
        scanNote:SetText("Fan rays and the lidar cloud around the destination: "
            .. "|cffff4444red|r ceiling, |cff33ff73green|r floor, "
            .. "|cffffff00yellow|r walls. Noisy -- it is a debugging view.")
        y = y - 40

        local statesNote = content:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(statesNote, 10, "text_dim")
        statesNote:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
        statesNote:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y)
        statesNote:SetJustifyH("LEFT")
        statesNote:SetWordWrap(true)
        statesNote:SetSpacing(2)
        statesNote:SetText("Flight states shown in the HUD line: TAKEOFF, CLIMBING, "
            .. "CRUISING, APPROACHING, DESCENDING, GATHER_OVERHEAD, CEILING_EGRESS, "
            .. "GROUNDED.")
        y = y - 44
    content = Theme:FlowOf(content):End(y)
    end
    self:_syncFlightDraw()
    return y
end

function Settings:_buildDraws(content)
    local y = -6

    -- The page used to open with a plain "Draws" title; every group on it is a
    -- collapsible section now (3D Shapes, Shapes, Path, Orbits, Combat Overlays,
    -- Route Drawing, Flight Overlay), and the tab already says "Draws".
    y = self:_buildMeshDraws(content, y)

    -- === WHERE THE PVP DRAWS LIVE DEPENDS ON THE CLIENT ===================
    --
    -- REVIEW FINDING, 2026-09-26. The fifteen PvP keys (aa/core/overlays.lua's
    -- PVP_SHARED + ARENA_ONLY + BG_ONLY) are skipped here because they have a
    -- home on the Arena and Battlegrounds panels. Those panels are
    -- aa/scripts/arena-pvp.lua and battlegrounds-pvp.lua, both declared
    -- `-- @flavours retail`, and script_manager.lua's flavourAllows drops a
    -- retail-only script from Discover() entirely on a Classic client.
    --
    -- So on Classic the skip pointed at nothing: fifteen live keys, three of them
    -- defaulting ON (drawings_gui.lua declares them unconditionally), with no
    -- control on any page and the master switch -- which silences EVERY overlay
    -- -- as the only way to reach them. A home that does not exist is not a home.
    --
    -- The condition is "is the PvP home reachable", which is the question the
    -- skip actually depends on. An unclassified client answers false to
    -- isClassicFlavour and therefore keeps retail's layout, same rule as the rest
    -- of this file.
    local pvpHomeReachable = not isClassicFlavour()

    -- THE PARAGRAPH THAT STOOD HERE IS GONE. Owner, 2026-10-10: "can we remove
    -- the block of text below draw distance". It explained which overlays were
    -- where; a heading does the one part of that job the page still needs.
    local overlayHdr
    overlayHdr, content = Theme:FlowOf(content):Begin("overlays", "Combat Overlays", "gold", y)
    y = y - 22

    -- The SCHEMA carries the author's own labels and slider ranges
    -- ("Range Circle Size", 1..100). Built by AA.UI when the bundle declared its
    -- options, so this page no longer has to guess them from variable names.
    local schema = AA.UI and AA.UI.Schema and AA.UI:Schema("Drawings") or nil
    local meta = {}
    for _, e in ipairs(schema or {}) do
        if e.var then meta[e.var] = e end
    end

    local S = AA.Overlays and AA.Overlays:Settings()
    if not S then
        local warn = content:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(warn, 11, "text_secondary")
        warn:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        warn:SetText("The drawing suite has not loaded -- load the engine first.")
        content = Theme:FlowOf(content):End(y - 20)
        -- The route and flight switches do not depend on the suite.
        y = self:_buildRouteDrawing(content, y - 30)
        y = self:_buildFlightDraws(content, y)
        return -y + 40
    end

    -- Sorted so the page does not reshuffle between openings: pairs() order is
    -- arbitrary and a settings list that moves is unusable.
    -- This page is the PvE / always-available home. Anything with a PvP home
    -- is skipped -- the allocation itself lives in aa/core/overlays.lua, so
    -- there is one list, not two. A key nobody claimed answers false and stays
    -- here, which is why a future engine option cannot vanish from the UI.
    local bools, numbers = {}, {}
    for k, v in pairs(S) do
        -- Skipped only while the PvP home it would be skipped TO exists -- see
        -- the pvpHomeReachable note at the top of this builder.
        local hidden = false
        if pvpHomeReachable and AA.Overlays and AA.Overlays:IsPvPDraw(k) then
            hidden = true
        end
        if drawsKeyRemoved(k) then hidden = true end
        if type(k) == "string" and not hidden then
            if type(v) == "boolean" then bools[#bools + 1] = k
            elseif type(v) == "number" then numbers[#numbers + 1] = k end
        end
    end
    table.sort(bools)
    table.sort(numbers)

    -- draw_enabled is the master switch; it goes first whatever it sorts as.
    for i, k in ipairs(bools) do
        if k == "draw_enabled" then
            table.remove(bools, i)
            table.insert(bools, 1, k)
            break
        end
    end

    for i = 1, #bools do
        local key = bools[i]
        local m = meta[key]
        local cb = Theme:CreateCheckbox(content,
            (key == "draw_enabled") and "Drawings (master switch)"
            or (m and m.text) or prettyDrawKey(key))
        cb:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        cb:SetChecked(S[key] and true or false)
        -- :OnChanged, NOT SetScript("OnClick"). Theme:CreateCheckbox installs its
        -- own OnClick (theme.lua:573) and that handler is what flips the visual
        -- state. Overwriting it left the box unable to toggle at all, so
        -- GetChecked() kept returning the value it was built with and every
        -- write stored back what was already there -- the toggle looked dead
        -- because it WAS dead. Fixed 2.97.0.
        cb:OnChanged(function(on)
            S[key] = on and true or false
            -- Mirrored into AA.Config so the choice survives a reload -- the
            -- bundle rebuilds its table from scratch on every engine load and
            -- would otherwise revert to the engine's defaults.
            AA.Config:Set("draws." .. key, S[key])
            AA.Config:Save()
        end)
        -- THE SCHEMA ALREADY CARRIES THE EXPLANATION. Twenty-two of these
        -- options declare a tooltip in aa/ported/utility/drawings/drawings_gui.lua
        -- ("Green in LoS, purple out of LoS", and so on) and
        -- aa/core/ui_declarative.lua stores it on every element -- this page read
        -- m.text, m.min, m.max and m.step and dropped the one field that says
        -- what the colours mean (review, 2026-09-26). The author's own words
        -- were one field away from the widget being built.
        --
        -- The master switch gets a written scope instead of the bundle's text:
        -- it gates the thirteen drawing files in that bundle and NOTHING else --
        -- unticking it leaves the AANav route overlay, the largest thing on
        -- screen, still rendering from its own keys (Route Drawing, further down
        -- this same page since 2026-11-07; it used to be on Settings > Travel).
        if key == "draw_enabled" then
            attachTip(cb, "Silences every COMBAT overlay on this page at once: "
                .. "all thirteen drawing files early-return on it.\n\n"
                .. "It does NOT touch the navigation route. The path and waypoint "
                .. "circles you see while questing, looting or gathering are drawn "
                .. "by aa/systems/navigation.lua from their own keys -- Settings > "
                .. "Draws, under Route Drawing.")
        else
            attachTip(cb, m and m.tooltip)
        end
        y = y - 24
    end

    for i = 1, #numbers do
        local key = numbers[i]
        local cur = tonumber(S[key]) or 0
        -- No declared ranges exist for these, so bound generously around the
        -- current value rather than inventing limits that clip a working setup.
        local m = meta[key]
        -- Declared range when the author gave one; the generous guess only when
        -- they did not, since inventing limits can clip a working setup.
        local lo = (m and tonumber(m.min)) or 0
        local hi = (m and tonumber(m.max)) or math.max(100, math.floor(cur * 4))
        local st = (m and tonumber(m.step)) or 1
        local sl = Theme:CreateSlider(content, (m and m.text) or prettyDrawKey(key), lo, hi, st)
        sl:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        sl:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
        if sl.SetValue then pcall(function() sl:SetValue(cur) end) end
        -- CALL :OnChanged, do not ASSIGN it. `sl.OnChanged = fn` replaced the
        -- method on the instance instead of registering a callback, so
        -- container._onChanged stayed nil and OnValueChanged fired into nothing.
        -- Same root cause as the checkbox above. Fixed 2.97.0.
        sl:OnChanged(function(v)
            S[key] = v
            AA.Config:Set("draws." .. key, v)
            AA.Config:Save()
        end)
        attachTip(sl, m and m.tooltip)
        y = y - 40
    end

    content = Theme:FlowOf(content):End(y)

    -- Route Drawing and Flight Overlay: moved here from Settings > Travel.
    y = self:_buildRouteDrawing(content, y - 18)
    y = self:_buildFlightDraws(content, y)

    return -y + 12
end

-- ===== Engine pages (Combat, Inventory) ===================================
--
-- These two pages are AA's takeover of the engine's own Targeting tab and of the
-- Auto Face / Auto Repair blocks on its Misc tab. The vendored tabs
-- (aa/interface/gui/tabs/targeting.lua, .../misc.lua) are deliberately still
-- there -- deleting them is a later step, and one of them is load-bearing for
-- more than looks: AA.Engine.Setting only answers for a var that some GUI element
-- declared (aa/utils/config.lua:121 buildVarRegistry), so removing targeting.lua
-- today would make trust_teammate_targeting unreadable by the engine no matter
-- what we write.
--
-- EVERY control below goes through AA.EngineSettings (aa/systems/engine_settings.lua),
-- which writes AA.Engine.saved AND AA.Config. Writing only AA.Config would make
-- these decorative; see that file's header for the engine line that reads each
-- var.

-- === GETTING AN ITEM INTO A TEXT BOX =====================================
--
-- Owner, 2026-08-05: "a itemID being put into a text entry box, or they can alt
-- left click the item into the text entry box".
--
-- THREE ROUTES, because no single one of them is reliable on its own:
--
--   1. type the ID          always works, needs the user to know the number
--   2. modified-click       hooksecurefunc on HandleModifiedItemClick, which is
--                           what the client calls when a bag item is clicked
--                           with a modifier held (probed live: the function and
--                           hooksecurefunc both exist on this build)
--   3. drag the item on     GetCursorInfo while the item is on the cursor,
--                           caught on OnReceiveDrag and on OnMouseDown
--
-- WHICH MODIFIER reaches route 2 is a client keybinding question, not ours:
-- HandleModifiedItemClick fires for the modified-click actions the client
-- routes through it. Shift is the one that is bound to a link action out of the
-- box. Route 3 needs no modifier at all and is the guaranteed path.
--
-- hooksecurefunc, NOT a raw overwrite: HandleModifiedItemClick is Blizzard's
-- and replacing it would taint every caller, which in this build's terms means
-- breaking bag clicks entirely.
local itemBoxes = {}          -- every input that accepts an item, in build order
local itemHookInstalled = false

local function itemIDFrom(text)
    if type(text) ~= "string" then return nil end
    local id = text:match("item:(%d+)")
    return tonumber(id)
end

-- The visible, focused box wins. Focus is the whole disambiguation: with two
-- lists on the page, the click has to land in the one the user just clicked
-- into, and nothing else identifies that.
local function focusedItemBox()
    for i = 1, #itemBoxes do
        local b = itemBoxes[i]
        local ok, focused = pcall(function() return b:IsVisible() and b:HasFocus() end)
        if ok and focused then return b end
    end
    return nil
end

local function installItemHook()
    if itemHookInstalled then return end
    if type(hooksecurefunc) ~= "function" then return end
    if type(HandleModifiedItemClick) ~= "function" then return end
    itemHookInstalled = true
    hooksecurefunc("HandleModifiedItemClick", function(link)
        local box = focusedItemBox()
        if not box then return end
        local id = itemIDFrom(link)
        if id then box:SetText(tostring(id)) end
    end)
end

-- Register an input as an item drop target. HookScript throughout: the returned
-- box is Theme:CreateInput's, and it owns its own focus handlers.
local function makeItemBox(box)
    itemBoxes[#itemBoxes + 1] = box
    installItemHook()

    local function takeCursorItem(self_)
        if type(GetCursorInfo) ~= "function" then return end
        local kind, id, link
        local ok = pcall(function()
            local k, a, b = GetCursorInfo()
            kind = AA.Unwrap(k)
            -- GetCursorInfo's shape is (type, itemID, itemLink) for items, but
            -- the second return has been the equipment-slot index on some
            -- builds, so the LINK is parsed in preference to trusting it.
            id, link = AA.UnwrapNum(a), AA.Unwrap(b)
        end)
        if not ok or kind ~= "item" then return end
        local final = itemIDFrom(link) or id
        if not final then return end
        self_:SetText(tostring(final))
        pcall(function() if ClearCursor then ClearCursor() end end)
    end

    box:HookScript("OnReceiveDrag", takeCursorItem)
    box:HookScript("OnMouseDown", takeCursorItem)
    return box
end

-- === ONE ITEM-ID LIST EDITOR =============================================
--
-- Built twice, for Never Sell and Always Sell. Header, an input with Add and
-- Import beside it, then a fixed-height scrolling box of rows, each with its
-- own Delete.
--
-- THE BOX IS A FIXED HEIGHT AND SCROLLS INTERNALLY, which is not decoration.
-- Settings pages are built ONCE at Create and their height is handed to
-- setHeight then (see Settings:Create) -- there is no re-layout path. A list
-- that grew the page would therefore silently overflow the scroll region the
-- moment a row was added. Fixing the block's height means adds and deletes
-- never touch the page's geometry at all.
--
-- Rows are POOLED rather than recreated: rebuild runs on every add and every
-- delete, and CreateFrame has no counterpart -- frames created here would
-- accumulate for the session.
local LIST_BOX_H = 96
local ROW_H = 18

local function sellListBlock(panel, content, y, which, title, bare)
    local S = function() return AA.Selling end

    -- `bare`: the caller already opened a section (its own header and, above
    -- the list, its own controls) and `content` is that section's body, so
    -- this block adds no header of its own. Otherwise, on a page with a section
    -- flow the list is a collapsible section of its own; on a page without one
    -- (the Notifs tab's Notable Loot list) it draws the plain header it always did.
    local fl = (not bare) and Theme.FlowOf and Theme:FlowOf(content) or nil
    if bare then
        -- no header
    elseif fl then
        local _h
        _h, content = fl:Begin("sell_" .. tostring(which), title, "gold", y)
        y = y - 24
    else
        local hdr = Theme:SectionHeader(content, title, "gold")
        hdr:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y)
        y = y - 24
    end

    local input = Theme:CreateInput(content, 150, 22)
    input:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    input:SetMaxLetters(200)   -- long enough for a pasted list, not just one id
    makeItemBox(input)

    local addBtn = Theme:CreateButton(content, "Add", 52, 22)
    addBtn:SetPoint("LEFT", input, "RIGHT", 6, 0)

    -- IMPORT BUTTON REMOVED (owner, 2026-08-05). Add still takes a whole pasted
    -- list -- Selling:ParseIDs pulls every id out of the text and ListAdd is
    -- applied to all of them, so the capability survived; only the second button
    -- did not.
    local status = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(status, 10, "text_dim")
    status:SetPoint("LEFT", addBtn, "RIGHT", 8, 0)
    y = y - 28

    -- The rows live in their own scroll frame so the block's height is fixed.
    local holder = CreateFrame("Frame", nil, content)
    holder:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    holder:SetPoint("RIGHT", content, "RIGHT", -8, 0)
    holder:SetHeight(LIST_BOX_H)
    local bg = holder:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(1, 1, 1, 0.03)

    local scroll, rowParent = Theme:CreateScrollFrame(holder)

    local pool = {}
    local empty = rowParent:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(empty, 10, "text_dim")
    empty:SetPoint("TOPLEFT", rowParent, "TOPLEFT", 4, -4)
    empty:SetText("Empty.")

    local rebuild
    rebuild = function()
        local sel = S()
        local ids = (sel and sel:List(which)) or {}
        for i = 1, #pool do pool[i]:Hide() end

        for i = 1, #ids do
            local row = pool[i]
            if not row then
                row = CreateFrame("Frame", nil, rowParent)
                row:SetHeight(ROW_H)
                row.text = row:CreateFontString(nil, "OVERLAY")
                Theme:SetFont(row.text, 10, "text_primary")
                row.text:SetPoint("LEFT", row, "LEFT", 4, 0)
                row.text:SetJustifyH("LEFT")
                row.del = Theme:CreateButton(row, "Delete", 52, 16)
                row.del:SetPoint("RIGHT", row, "RIGHT", -2, 0)
                row.del:SetScript("OnClick", function()
                    local s2 = S()
                    if s2 and row._id then s2:ListRemove(which, row._id) end
                    status:SetText("")
                    rebuild()
                end)
                pool[i] = row
            end
            row:ClearAllPoints()
            row:SetPoint("TOPLEFT", rowParent, "TOPLEFT", 0, -((i - 1) * ROW_H))
            row:SetPoint("RIGHT", scroll, "RIGHT", -2, 0)
            row._id = tonumber(ids[i])
            row.text:SetText(sel and sel:ItemLabel(row._id) or tostring(row._id))
            row:Show()
        end

        if #ids == 0 then empty:Show() else empty:Hide() end
        rowParent:SetHeight(math.max(1, #ids * ROW_H))
    end

    -- ONE path now that Import is gone. Add takes EVERY id in the box, not just
    -- the first: a typed number and an alt-clicked item both yield exactly one,
    -- so the single-item case is unchanged, while a pasted list still works
    -- without needing a second button to do it.
    local function commit()
        local sel = S()
        if not sel then return end
        local ids = sel:ParseIDs(input:GetText() or "")
        if #ids == 0 then
            status:SetText("no item id found")
        else
            local added, skipped = sel:ListImport(which, input:GetText() or "")
            if added == 1 and skipped == 0 then
                status:SetText("added " .. ids[1])
            elseif added == 0 then
                status:SetText("already on the list")
            else
                status:SetText(("added %d, skipped %d"):format(added, skipped))
            end
        end
        input:SetText("")
        input:ClearFocus()
        rebuild()
    end

    addBtn:SetScript("OnClick", commit)
    -- Enter in the box is Add: the button is there to be found, not to be the
    -- only way through.
    input:HookScript("OnEnterPressed", commit)

    rebuild()
    -- Re-read on page show. Item names arrive asynchronously from the server,
    -- so a row added the instant a fresh item was seen renders "(loading...)"
    -- and would keep saying so forever without this.
    panel._aaSync[#panel._aaSync + 1] = rebuild

    y = y - LIST_BOX_H - 10
    if fl then fl:End(y) end
    return y
end
-- Shared with the Notifs tab's Notable Loot list (aa/ui/panels/notifications
-- .lua), which loads after this file. `panel` needs only an `_aaSync` array.
AA.SettingsItemListBlock = sellListBlock

-- One checkbox bound to one engine var. Returns the box and the next y.
local function engineCheck(panel, content, y, indent, var, label, tipText)
    local LS = AA.EngineSettings
    local box = Theme:CreateCheckbox(content, label)
    box:SetPoint("TOPLEFT", content, "TOPLEFT", indent, y)
    box:SetChecked(LS and LS:Get(var) and true or false)
    box:OnChanged(function(on)
        if not LS then return end
        LS:Set(var, on and true or false)
        -- Applying may have failed (engine down). Repaint the banner so the
        -- page says "stored, not live" the moment that becomes true.
        panel:_syncEngine()
    end)
    attachTip(box, tipText)
    panel._aaSync[#panel._aaSync + 1] = function()
        box:SetChecked(LS and LS:Get(var) and true or false)
    end
    return box, y - 24
end

-- The honesty line at the top of both pages. The engine loads on demand
-- (aa/core/engine_bridge.lua), so for most of a session there is nothing behind
-- these controls -- and a toggle that looks live and is not is the exact
-- failure mode this whole page is meant to fix.
local function engineBanner(panel, content, y)
    local fs = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(fs, 10, "text_dim")
    fs:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    fs:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y)
    fs:SetJustifyH("LEFT")
    fs:SetWordWrap(true)
    fs:SetSpacing(2)
    panel._aaBanners[#panel._aaBanners + 1] = fs
    -- Sized for the LONGER of the two strings (the "not loaded" one, ~3-4
    -- wrapped lines at 10pt across the ~480px content width) plus headroom.
    -- The banner swaps text in place, so the page cannot re-flow around it.
    return fs, y - 52
end

-- Repaint the banners, re-read every control, and take the chance to push AA's
-- stored values into an engine that came up since we last looked.
--
-- Called from SelectSubTab (so it runs every time one of these pages comes to
-- the front) and from Refresh. That is the backstop for the primary hook, which
-- is AA.EngineSettings wrapping AA.EngineHost:Load -- see that file.
function Settings:_syncEngine()
    local LS = AA.EngineSettings
    if not LS then return false end
    LS:EnsurePushed("settings page shown")
    local live = LS:EngineReady()
    for i = 1, #(self._aaBanners or {}) do
        local fs = self._aaBanners[i]
        if live then
            fs:SetTextColor(c("green"))
            fs:SetText("The engine is loaded -- these take effect immediately "
                .. "and are saved to this character's profile.")
        else
            fs:SetTextColor(c("yellow"))
            fs:SetText("The engine is NOT loaded, so nothing is acting on these "
                .. "yet. Your choices are saved and pushed into the engine the "
                .. "moment it comes up (loading an ADVANCED rotation is what "
                .. "brings it up).")
        end
    end
    for i = 1, #(self._aaSync or {}) do pcall(self._aaSync[i]) end
    return live
end

-- Combat: the engine's Targeting tab plus its Auto Face toggles, rebuilt on Theme
-- widgets. Same vars, same defaults, same tooltips (aa/interface/locale.lua).
-- === RESTING (2026-09-30) ================================================
-- Owner: "rest / eat and drink need to be configurable though in combat settins
-- pls". Drives aa/systems/rest.lua. Its own function because _buildCombat is
-- already large and the client loader drops a function over 60 upvalues whole.
-- Replaces the old "Auto-drink out of combat" block: one thing drinks, not two;
-- the old keys seed the defaults (modes.drink -> rest.drink, modes.drinkMana ->
-- rest.mana_below) so nobody loses a setting.
function Settings:_buildResting(content, y)
    local hdr
    hdr, content = Theme:FlowOf(content):Begin("resting", "Resting", "gold", y)
    y = y - 24

    local function box(key, label, default, tip)
        local b = Theme:CreateCheckbox(content, label)
        b:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        b:SetChecked(AA.Config:Get(key, default) and true or false)
        b:OnChanged(function(on) AA.Config:Set(key, on and true or false) end)
        attachTip(b, tip)
        self:_onRefresh(function() b:SetChecked(AA.Config:Get(key, default) and true or false) end)
        y = y - 26
        return b
    end
    local function slider(key, label, lo, hi, step, default, fmt, tip)
        local s = Theme:CreateSlider(content, label, lo, hi, step)
        s:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        s:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
        local cur = tonumber(AA.Config:Get(key, default)) or default
        s:SetValue(cur)                                  -- value BEFORE the handler
        s:SetValueText(fmt(cur))
        s:OnChanged(function(v)
            local n = math.floor(v / step + 0.5) * step
            s:SetValueText(fmt(n))
            AA.Config:Set(key, n)
        end)
        attachTip(s, tip)
        self:_onRefresh(function() s:SetValue(tonumber(AA.Config:Get(key, default)) or default) end)
        y = y - 46
        return s
    end
    local pct = function(n) return math.floor(n + 0.5) .. "%" end
    local secs = function(n) return math.floor(n + 0.5) .. " s" end
    -- AA.Rest's OWN defaults (seeded by the old questing keys and the retired
    -- auto-drink keys), so the page never shows a number the bot is not using.
    local D = (AA.Rest and AA.Rest._defaults and AA.Rest._defaults())
        or { drink = true, hp_below = 50, mana_below = 40, ["until"] = 90, max_secs = 45 }

    box("rest.enabled", "Rest out of combat when low", true,
        "Stop and regenerate when out of combat below the health or mana thresholds "
        .. "below. Stops the moment anything attacks you or your pet.")
    box("rest.after_res", "Rest after resurrecting", true,
        "After a corpse run and resurrect, regenerate before carrying on.")
    -- Read by aa/systems/quest_engine.lua (_sickHold, _sickQuestHold). An unset
    -- key is ON. The three sub-switches are greyed while the master is off.
    local sickMaster = box("quest.sick_chores", "Complete chores whilst Resurrection Sickness is active", true,
        "While Resurrection Sickness is on you, the bot does NOT carry on questing: no route "
        .. "steps, no travelling, no hand-ins, no kills. It still defends itself, flees, loots "
        .. "and rests. It does the chores ticked below once each, then waits outside aggro "
        .. "range until the debuff ends.\n\nOff = the old behaviour: only starting a fight is "
        .. "held, nothing else changes and no chores are done. Only matters while \"Wait out "
        .. "Resurrection Sickness\" (Combat > Avoidance) is on.")
    local sickSubs = {}
    do
        local function sub(key, label, tip)
            local b = Theme:CreateCheckbox(content, label)
            b:SetPoint("TOPLEFT", content, "TOPLEFT", 28, y)
            b:SetChecked(AA.Config:Get(key, true) ~= false)
            b:OnChanged(function(on) AA.Config:Set(key, on and true or false) end)
            attachTip(b, tip)
            self:_onRefresh(function() b:SetChecked(AA.Config:Get(key, true) ~= false) end)
            y = y - 26
            sickSubs[#sickSubs + 1] = b
        end
        sub("quest.sick_chore_vendor", "Do a vendor run (repair, sell junk, restock)",
            "Repair any damage, sell junk if Auto Sell is on, and restock food and ammo if "
            .. "buying is on. The same vendor run the bot always uses; it only goes if there "
            .. "is something to do. Needs the setting above.")
        sub("quest.sick_chore_mail", "Do a mail run",
            "Walk to the nearest known mailbox (within about 600 yards) and send the items on "
            .. "your Mail Items list, plus gold above your keep amount, to the recipient set in "
            .. "Settings > Inventory. Needs Enable Mail Items ON, a valid recipient and at least "
            .. "one listed item (or spare gold) in your bags; otherwise it is skipped. If the "
            .. "mailbox cannot be reached or the mail fails, it gives up and carries on. "
            .. "Needs the setting above.")
        sub("quest.sick_chore_craft", "Do crafts (bandages, cooking, etc.)",
            "Makes bandages from cloth in your bags (First Aid, only if you have none), then "
            .. "cooks raw food at a campfire or cooking fire already within about 10 yards. "
            .. "Only when you know the recipe and have the materials; cloth and food a quest "
            .. "wants is left alone. Does not need the Exploration tab's switches. Needs the "
            .. "setting above.")
        local function grey()
            local on = AA.Config:Get("quest.sick_chores", true) ~= false
            for _, b in ipairs(sickSubs) do
                if on then if b.Enable then b:Enable() end else if b.Disable then b:Disable() end end
            end
        end
        if sickMaster and sickMaster.OnChanged then
            local prev = sickMaster._onChanged
            sickMaster:OnChanged(function(on)
                if prev then prev(on) end
                grey()
            end)
        end
        self:_onRefresh(grey)
        grey()
    end
    box("rest.eat", "Eat food", true, "Eat the best food in your bags while resting.")
    box("rest.drink", "Drink (mana classes)", D.drink,
        "Drink while resting. Classes without a mana bar never rest for mana.")
    box("rest.potions", "Use potions while resting", true,
        "When health (or mana) is under the Rest below threshold, drink the smallest "
        .. "healing (or mana) potion that covers what is missing, before bandaging or "
        .. "eating. Only when the potion cooldown is ready. Healthstones and mana gems "
        .. "are kept for fights.")
    -- WoW: Forever, 2026-11-23 (aa/systems/rest.lua, Rest:_wellFedWant): XP food.
    if isClassicFlavour() then
        box("rest.well_fed", "Keep XP food buff (Well Fed) up", false,
            "Out of combat, when no Well Fed buff from Nutritious Food is up, sit and eat the "
            .. "cheapest such food in your bags (cooked food, fish) for about 10 seconds until Well "
            .. "Fed appears. That Well Fed also raises experience from kills. Needs 'Rest out of "
            .. "combat when low' on. "
            .. "Nothing is eaten when the buff cannot be read.")
    end
    box("rest.bandage", "Use bandages (before food)", false,
        "Bandage first when health is well short of the Rest until target, then eat. "
        .. "Never on top of a meal; respects Recently Bandaged.")
    -- Owner, 2026-11-10 (aa/systems/rest_heal.lua): "burn mana to heal up to the 'rest until HP%'
    -- value, THEN drink -- it saves gold on food". Bot-wide, so it lives here, not in a rotation.
    box("rest.heal_spells", "Heal with spells before eating or drinking", false,
        "Classic only. When health is under Rest until, cast your best known self-heal (paladin, "
        .. "druid, shaman, priest) instead of eating, while your mana stays at or above the floor "
        .. "below. Then the usual rest runs: drink for the mana, and eat only if health is still "
        .. "short. Spends mana, so it is off by default. Never in combat or on a mount.")
    slider("rest.heal_floor", "Keep at least this much mana for it", 10, 90, 5, 40, pct,
        "Spell healing stops when mana falls under this. Needs 'Heal with spells' above.")
    do   -- Troll only (UnitRace token "Troll"); every other race never sees the box.
        local race
        pcall(function() local _, t = UnitRace("player"); race = AA.Unwrap and AA.Unwrap(t) or t end)
        if race == "Troll" then
            box("rest.racial", "Use racial regeneration", true,
                "Troll: cast Rapid Regeneration first when health is 25 points or more under Rest "
                .. "until, then stand still for its 6 seconds. It is free health, so it saves food "
                .. "and mana. Any movement or damage cancels it.")
        end
        if race == "Scourge" then
            box("rest.cannibalize", "Use Cannibalize instead of resting", false,
                "Undead: when health or mana is under the Rest below thresholds and a humanoid or "
                .. "undead corpse is within 5 yards, cast Cannibalize and stand still for its 10 "
                .. "seconds instead of sitting, eating or drinking. The corpse must be fresh (about "
                .. "2 minutes); if the cast is refused the normal rest runs straight away. Off by default.")
        end
    end
    slider("rest.hp_below", "Rest below health", 10, 90, 5, D.hp_below, pct,
        "Start resting out of combat below this much health.")
    slider("rest.mana_below", "Rest below mana", 10, 90, 5, D.mana_below, pct,
        "Start resting out of combat below this much mana (mana classes only).")
    slider("rest.until", "Rest until", 50, 100, 5, D["until"], pct,
        "Keep resting until health (and mana, where you have it) reach this.")
    slider("rest.max_secs", "Max rest time", 10, 120, 5, D.max_secs, secs,
        "Never rest longer than this, whatever the bars say.")

    -- Potions IN a fight (aa/systems/combat_potions.lua, owner 2026-10-15).
    -- Here, beside the out-of-combat potion switch, so one page holds both.
    local phdr = Theme:SectionHeader(content, "Potions in combat", "gold")
    phdr:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y)
    y = y - 24
    box("combat_potions.enabled", "Use potions in combat", true,
        "In a fight: a Healthstone or healing potion at low health, a mana gem or mana "
        .. "potion at low mana, a rage potion (rage users) or Thistle Tea (energy users) "
        .. "when the power runs dry and the target will live long enough to use it. "
        .. "Never while casting, stunned, mounted or eating.")
    slider("combat_potions.hp_pct", "Healing potion at health", 10, 60, 5, 35, pct,
        "Drink a Healthstone, else a healing potion, at or below this much health in combat.")
    slider("combat_potions.mana_pct", "Mana potion at mana", 5, 60, 5, 20, pct,
        "Use a mana gem, else a mana potion, at or below this much mana in combat.")
    Theme:FlowOf(content):End(y)
    return y
end

-- === CONSUMABLES (Forever) ================================================
--
-- Drives aa/systems/consumable_upkeep.lua (AA.ConsumableUpkeep). Its own small
-- builder because _buildCombat is near the upvalue cap. Forever only, and
-- skipped without error when the system is not loaded. The tick-list widget
-- treats a MISSING key as ticked, so the values handed to it and written back
-- always carry all seven trigger keys. The trigger tables live at the FLAT keys
-- consumables.<cat>_triggers: a child path under consumables.<cat> (a boolean)
-- would make Config:Set replace that boolean with a table.
function Settings:_buildConsumables(content, y)
    local CU = AA.ConsumableUpkeep
    -- Same gate as CU:Init (M6, final review 2026-12-01): WoW: Forever only, not
    -- every Classic flavour -- elsewhere no ticker runs, so no controls either.
    local okF, fl = pcall(function() return AA.Flavour and AA.Flavour:Get() end)
    if not CU or not (okF and fl == "classic_beta") then return y end
    local hdr
    hdr, content = Theme:FlowOf(content):Begin("consumables", "Consumables", "gold", y)
    y = y - 24

    local function box(key, label, default, tip)
        local b = Theme:CreateCheckbox(content, label)
        b:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        b:SetChecked(AA.Config:Get(key, default) and true or false)
        b:OnChanged(function(on) AA.Config:Set(key, on and true or false) end)
        attachTip(b, tip)
        self:_onRefresh(function() b:SetChecked(AA.Config:Get(key, default) and true or false) end)
        y = y - 26
        return b
    end
    local function slider(key, label, lo, hi, step, default, fmt, tip)
        local s = Theme:CreateSlider(content, label, lo, hi, step)
        s:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        s:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
        local cur = tonumber(AA.Config:Get(key, default)) or default
        s:SetValue(cur)
        s:SetValueText(fmt(cur))
        s:OnChanged(function(v)
            local n = math.floor(v / step + 0.5) * step
            s:SetValueText(fmt(n))
            AA.Config:Set(key, n)
        end)
        attachTip(s, tip)
        self:_onRefresh(function() s:SetValue(tonumber(AA.Config:Get(key, default)) or default) end)
        y = y - 46
        return s
    end
    local pct = function(n) return math.floor(n + 0.5) .. "%" end
    local num = function(n) return tostring(math.floor(n + 0.5)) end

    local function triggerValues(cat)
        local stored = AA.Config:Get("consumables." .. cat .. "_triggers", nil)
        -- Stored table wins outright (a missing key is false, as the runtime reads it);
        -- the defaults only apply when nothing is stored.
        local src = type(stored) == "table" and stored or (CU.DEFAULT_TRIGGERS and CU.DEFAULT_TRIGGERS[cat]) or {}
        local out = {}
        for _, k in ipairs(CU.TRIGGERS) do out[k] = src[k] and true or false end
        return out
    end
    local options = {}
    for _, k in ipairs(CU.TRIGGERS) do
        options[#options + 1] = { key = k, text = CU.TRIGGER_LABEL[k] or k }
    end
    -- The closed label names what is ticked ("Use when: Elites, Bosses") instead of
    -- the widget's "1 of 7". Theme:CreateCheckDropdown (shared) has no summary hook,
    -- so its label FontString is re-written here after every paint: on build, after
    -- each click (onChange runs after the widget's paint) and after each refresh.
    local function relabel(dd)
        local fs = dd and dd._label
        if not (fs and fs.SetText and CU.TriggerSummary) then return end
        local fits = function(text)
            local ok, w, room = pcall(function()
                fs:SetText(text)
                return fs:GetStringWidth(), fs:GetWidth()
            end)
            if not ok or type(w) ~= "number" or type(room) ~= "number" or room <= 0 then return true end
            return w <= room
        end
        pcall(function() fs:SetText(CU.TriggerSummary(dd:GetValues(), fits)) end)
    end
    local function catRow(cat, label, tip)
        local b = box("consumables." .. cat, label, false, tip)
        y = y + 26                                   -- same row as the checkbox
        local dd
        dd = Theme:CreateCheckDropdown(content, 180, 20, {
            options = options, values = triggerValues(cat), label = "Use when",
            onChange = function(_, _, values)
                local full = {}
                for _, k in ipairs(CU.TRIGGERS) do full[k] = values[k] and true or false end
                AA.Config:Set("consumables." .. cat .. "_triggers", full)
                relabel(dd)
            end,
        })
        relabel(dd)
        dd:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
        attachTip(dd, tip)
        self:_onRefresh(function() dd:SetValues(triggerValues(cat)); relabel(dd) end)
        y = y - 26
        return b
    end

    -- Master switch on the header row, right side (spec sketch). Parented to the
    -- header button so it stays visible when the section is collapsed.
    do
        local key = "consumables.enabled"
        local m = Theme:CreateCheckbox(hdr, "Use consumables")
        -- CreateCheckbox draws its label to the RIGHT of the 16 px box (6 px gap), so
        -- the box sits label-width + 14 in from the header's right edge: box + label
        -- end up flush right, 8 px inside.
        local lw = 110
        pcall(function() lw = m._label:GetStringWidth() or lw end)
        if lw <= 0 then lw = 110 end
        m:SetPoint("RIGHT", hdr, "RIGHT", -(lw + 14), 0)
        m:SetChecked(AA.Config:Get(key, false) and true or false)
        m:OnChanged(function(on) AA.Config:Set(key, on and true or false) end)
        attachTip(m, "Keep weapon stones on and use scrolls, elixirs/flasks and buff potions when the "
            .. "triggers below say so. Healing potions always come first. Off by default.")
        self:_onRefresh(function() m:SetChecked(AA.Config:Get(key, false) and true or false) end)
    end
    do   -- weapon stones + craft on ONE row (spec sketch)
        local function half(key, label, default, x, tip)   -- returns the x where its label ends
            local b = Theme:CreateCheckbox(content, label)
            b:SetPoint("TOPLEFT", content, "TOPLEFT", x, y)
            b:SetChecked(AA.Config:Get(key, default) and true or false)
            b:OnChanged(function(on) AA.Config:Set(key, on and true or false) end)
            attachTip(b, tip)
            self:_onRefresh(function() b:SetChecked(AA.Config:Get(key, default) and true or false) end)
            local lw = 150
            pcall(function() lw = b._label:GetStringWidth() or lw end)
            if lw <= 0 then lw = 150 end
            return x + 16 + 6 + lw
        end
        local weaponEnd = half("consumables.weapon", "Weapon stones & oils", true, 8,
            "Out of combat, put a sharpening/weighted stone on any weapon with no enchant, with a "
            .. "short (about 3 s) pause while it is applied. It never covers a weapon enchant it "
            .. "did not put on itself.")
        half("consumables.craft_stones", "Craft stones when none in bags", true, weaponEnd + 20,
            "When no suitable stone is in the bags, craft one first (if you have the profession and materials).")
        y = y - 26
    end
    local trigTip = "Tick the situations in which this category is used. "
        .. "Healing potions come first: a buff potion is skipped while 'Use potions in "
        .. "combat' is on and a healing or mana potion is in the bags."
    catRow("elixir", "Elixirs/Flasks", trigTip)
    catRow("scroll", "Scrolls", trigTip)
    catRow("buff_potion", "Buff potions", trigTip)

    local LO, HI = 20, 60
    local rangeTip = "The Health trigger fires while your health is between these two values "
        .. "(a hard fight, but not so low that a healing potion should come first)."
    if type(Theme.CreateRangeSlider) == "function" then
        local rs = Theme:CreateRangeSlider(content, "Health trigger range", 0, 100, 5)
        rs:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        rs:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y)
        rs:SetFormatter(function(a, b)
            return ("%d%% \226\128\147 %d%%"):format(math.floor(a + 0.5), math.floor(b + 0.5))
        end)
        local function cur()
            return tonumber(AA.Config:Get("consumables.health_lo", LO)) or LO,
                   tonumber(AA.Config:Get("consumables.health_hi", HI)) or HI
        end
        rs:SetValues(cur())
        rs:OnChanged(function(a, b)
            local lo2, hi2 = math.floor(a / 5 + 0.5) * 5, math.floor(b / 5 + 0.5) * 5
            if hi2 < lo2 then lo2, hi2 = hi2, lo2 end
            AA.Config:Set("consumables.health_lo", lo2)
            AA.Config:Set("consumables.health_hi", hi2)
        end)
        attachTip(rs, rangeTip)
        self:_onRefresh(function() rs:SetValues(cur()) end)
        y = y - 26
    else
        -- Old-loader fallback (theme.lua ships in the loader): two plain sliders.
        slider("consumables.health_lo", "Health trigger from", 0, 100, 5, LO, pct, rangeTip)
        slider("consumables.health_hi", "Health trigger up to", 0, 100, 5, HI, pct, rangeTip)
    end
    slider("consumables.adds_n", "Adds trigger at", 2, 6, 1, 3, num,
        "The 'Adds' trigger fires when this many enemies are fighting you.")
    slider("consumables.level_n", "Level trigger above", 1, 5, 1, 2, num,
        "The 'Level' trigger fires against a target at least this many levels above you.")
    slider("consumables.keep_last", "Keep this many unused", 0, 10, 1, 0, num,
        "Never use the last few of an item; keep them for yourself. 0 uses them all.")

    Theme:FlowOf(content):End(y)
    return y
end

-- === NAV SERVER CONNECTION ================================================
--
-- Owner: "Show Nav host IP for easy _config.lua updating". Shows the host and
-- port the bot is using (Nav:Resolve), the LAST KNOWN /health result (no polling
-- here: Nav:CheckHealth runs on its own schedule and this only repaints when it
-- reports, via OnTuningInfo), one on-demand Test connection, and the two lines
-- host and port boxes (saved to config). Text is built by aa/systems/nav_conn.lua. No licence key is
-- read or shown. Returns the new y.
function Settings:_buildNavConn(content, y)
    local NC = AA.NavConn
    if not NC then return y end
    local hdr
    hdr, content = Theme:FlowOf(content):Begin("navserver", "Nav server", "gold", y)
    y = y - 22

    local status = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(status, 11, "text_secondary")
    status:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    status:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y)
    status:SetJustifyH("LEFT")
    status:SetWordWrap(true)
    status:SetSpacing(2)

    local function snapshot()
        return NC.Snapshot(AA.Nav, AA.Host and AA.Host.caps)
    end
    local function paint()
        local lines, colour = NC.StatusLines(snapshot())
        status:SetText(table.concat(lines, string.char(10)))
        Theme:SetFont(status, 11, colour == "text_dim" and "text_secondary" or colour)
    end
    local function safePaint() pcall(paint) end
    safePaint()
    y = y - 52

    local testBtn = Theme:CreateButton(content, "Test connection", 120, 22)
    testBtn:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    local testing = false
    testBtn:SetScript("OnClick", function()
        local N = AA.Nav
        if testing or not (N and N.CheckHealth) then return end
        testing = true
        if testBtn.Disable then testBtn:Disable() end
        Theme:SetFont(status, 11, "text_secondary")
        status:SetText("Testing...")
        local function finish()
            safePaint()
            -- ~3 s cooldown so it cannot be spammed at the server.
            C_Timer.After(3, function()
                testing = false
                if testBtn.Enable then testBtn:Enable() end
            end)
        end
        if not pcall(function() N:CheckHealth(finish) end) then finish() end
    end)
    attachTip(testBtn, "Asks the nav server once whether it is up. Nothing else "
        .. "is sent. The result above is the last answer the bot got.")
    y = y - 30

    -- The address is typed here and saved account-wide (Nav:SetAddress, config/nav.aa).
    -- It is not a global, so _config.lua is not involved.
    local hostLbl = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(hostLbl, 11, "text_secondary")
    hostLbl:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y - 5)
    hostLbl:SetText("Host")
    local hostBox = Theme:CreateInput(content, 170, 22)
    hostBox:SetPoint("TOPLEFT", content, "TOPLEFT", 44, y)
    local portLbl = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(portLbl, 11, "text_secondary")
    portLbl:SetPoint("LEFT", hostBox, "RIGHT", 10, 0)
    portLbl:SetText("Port")
    local portBox = Theme:CreateInput(content, 60, 22)
    portBox:SetPoint("LEFT", portLbl, "RIGHT", 6, 0)
    local function fillBoxes()
        local h, p = nil, nil
        if AA.Nav and AA.Nav.GetAddress then h, p = AA.Nav:GetAddress() end
        hostBox:SetText(tostring(h or ""))
        portBox:SetText(tostring(p or ""))
    end
    -- Resolve first so a legacy _config.lua value is imported before we show it.
    pcall(function() if AA.Nav and AA.Nav.Resolve then AA.Nav:Resolve() end end)
    fillBoxes()
    local saveBtn = Theme:CreateButton(content, "Save", 60, 22)
    saveBtn:SetPoint("LEFT", portBox, "RIGHT", 10, 0)
    saveBtn:SetScript("OnClick", function()
        if not (AA.Nav and AA.Nav.SetAddress) then return end
        local host = (hostBox:GetText() or ""):gsub("^%s+", ""):gsub("%s+$", "")
        local port = (portBox:GetText() or ""):gsub("^%s+", ""):gsub("%s+$", "")
        -- A pasted "ip:port" belongs in two boxes, not one.
        local h, p = host:match("^([^:]+):(%d+)$")
        if h then host, port = h, (port ~= "" and port or p) end
        AA.Nav:SetAddress(host, port)
        fillBoxes()
        safePaint()
    end)
    attachTip(saveBtn, "Saves the nav server address for every character. Leave both "
        .. "empty to use the default (127.0.0.1, port 9920). Press Test connection "
        .. "afterwards.")
    y = y - 28

    local hint = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(hint, 10, "text_dim")
    hint:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    hint:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y)
    hint:SetJustifyH("LEFT")
    hint:SetWordWrap(true)
    hint:SetSpacing(2)
    local daemonic = AA.Host and AA.Host.caps and AA.Host.caps.httpsOnly
    hint:SetText(NC.HintFor and NC.HintFor(AA.Host and AA.Host.caps) or NC.HINT)
    y = y - (daemonic and 70 or 44)

    if AA.Nav and AA.Nav.OnTuningInfo then
        AA.Nav:OnTuningInfo("navconn", safePaint)
    end
    Theme:FlowOf(content):End(y)
    return y
end

-- === AVOIDANCE ==========================================================
-- Spec docs/superpowers/specs/2026-10-05-aggro-rings-design.md. Owner,
-- 2026-10-05: "settings -> combat -> avoidance (on/off toggle) ... show a ring
-- around the enemies near us with their agro radius". Its own builder because
-- === DRAW BEHIND THE CHARACTER AND THE WORLD (draw.occlusion) =============
--
-- Owner, 2026-10-13: "can you ensure that 3d draws sit underneath the player?
-- so i can see my player over the draws?". The drawings are UI textures and
-- cannot be put under a model, so the part a model would cover is left out
-- instead (aa/ui/draw_occlusion.lua, AA.DrawOcclusion). Three settings because
-- the two halves cost differently: cutting round characters is arithmetic,
-- hiding behind walls and hills is a ray per drawn point.
--
-- On Settings > Draws under Route Drawing (it was on Travel until 2026-11-07,
-- where the owner first looked for draw switches), but it
-- is bot-wide: aggro rings, markers and labels obey it too. Returns the new y.
function Settings:_buildDrawOcclusion(content, y)
    local label = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(label, 11, "text_secondary")
    label:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
    label:SetText("Draw behind the character and the world")
    y = y - 20

    local dd = Theme:CreateDropdown(content, 250, 20)
    dd:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
    dd:SetOptions({
        { key = "off",    text = "Off (draw over everything)" },
        { key = "player", text = "Behind my character and units" },
        { key = "full",   text = "Behind everything (uses more CPU)" },
    })
    local function read()
        local v = AA.Config:Get("draw.occlusion", "player")
        if v == "off" or v == false then return "off" end
        if v == "full" then return "full" end
        return "player"
    end
    dd:SetValue(read())
    dd:SetOnChange(function(key)
        AA.Config:Set("draw.occlusion", key)
        AA.Config:Save()
    end)
    attachTip(dd, "The route, aggro rings, markers and labels are painted on top of the "
        .. "game picture, so by default they cover your character.\n\n"
        .. "Behind my character and units: the part your character, your target or a "
        .. "nearby unit would cover is not drawn. Costs almost nothing.\n\n"
        .. "Behind everything: also hides what is behind walls, hills and buildings. "
        .. "It checks line of sight from the camera, a few dozen rays a frame, so "
        .. "something coming into view can take a moment to appear.\n\n"
        .. "It is an estimate of your character's outline, not the real one: a "
        .. "weapon, a cloak or a mount's head can still be drawn over.")
    self:_onRefresh(function() dd:SetValue(read()) end)
    return y - 30
end

-- _buildCombat is near Lua's upvalue cap (see _buildResting). The second and
-- third controls belong to parts 2 (route around rings) and 3 (pull control);
-- both are live since 2026-10-07.
function Settings:_buildAvoidance(content, y)
    -- NOT hidden on retail as a whole (owner, 2026-11-01: "retail questing and
    -- forever questing will be the same, parse RXP and act on it"). Pull
    -- control, flee, rest, guide training and abandon/destroy and the survival
    -- numbers are read by the shared quest engine, so they stay on every
    -- flavour. Only the controls with their own isClassicFlavour() gate below
    -- (route-around, kiting, face-move, stop-fleeing) are Forever only.
    local hdr
    hdr, content = Theme:FlowOf(content):Begin("avoidance", "Avoidance", "gold", y)
    y = y - 24

    local rings = Theme:CreateCheckbox(content, "Show aggro rings")
    rings:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    rings:SetChecked(AA.Config:Get("combat.aggro_rings", true) and true or false)
    rings:OnChanged(function(on) AA.Config:Set("combat.aggro_rings", on and true or false) end)
    attachTip(rings, "Draw a red ring round every hostile mob near you, sized to the distance "
        .. "it will notice you from. A mob's ring shrinks the higher your level is above it and "
        .. "grows when it is above you. Elites are darker. Grey and neutral mobs get no ring.")
    self:_onRefresh(function() rings:SetChecked(AA.Config:Get("combat.aggro_rings", true) and true or false) end)
    y = y - 26

    -- ROUTE AROUND AGGRO RINGS: WHICH ONES (2026-10-20). Was the checkbox
    -- "Route around aggro rings" (combat.avoid_rings, live since 2026-10-07).
    -- Owner: "avoid all, avoid elites, avoid some (allow intersection of 1-2
    -- rings ...), avoid no aggro rings = avoidance off". Read at use time by
    -- aa/systems/navigation.lua (Nav._avoidMode); combat.avoid_rings is kept
    -- in step (false exactly when Off) for anything still reading it. In a
    -- do-block: this page is near PUC-Lua's local cap.
    --
    -- CLASSIC ONLY ON SCREEN (owner, 2026-10-29: "loads of stuff on the retail
    -- UI is for forever"). This block and the fine-tuning block below are read
    -- only when Nav:_avoidAllowed / Nav:_avoidWatch pass their
    -- `AA.Flavour:IsClassic() == true` gate (aa/systems/navigation.lua), so on
    -- retail they did nothing. "Show aggro rings" above stays on every flavour:
    -- aa/systems/aggro.lua draws the rings with no flavour gate.
    if isClassicFlavour() then
        local modeLabel = content:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(modeLabel, 11, "text_secondary")
        modeLabel:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        modeLabel:SetText("Route around aggro rings")
        y = y - 20

        local function modeCur()
            local m = AA.Config:Get("combat.avoid_mode", nil)
            if m == "all" or m == "elites" or m == "some" or m == "off" then return m end
            return AA.Config:Get("combat.avoid_rings", true) == false and "off" or "all"
        end
        local mode = Theme:CreateDropdown(content, 250, 20)
        mode:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        mode:SetOptions({
            { key = "all",    text = "All mobs" },
            { key = "elites", text = "Elites only" },
            { key = "some",   text = "Some (may cross a weak mob)" },
            { key = "off",    text = "Off (walk straight through)" },
        })
        mode:SetValue(modeCur())
        mode:SetOnChange(function(key)
            AA.Config:Set("combat.avoid_mode", key)
            AA.Config:Set("combat.avoid_rings", key ~= "off")
        end)
        attachTip(mode, "When travelling, ask for a route that goes round the aggro rings of the "
            .. "mobs near you, and re-plan when a mob walks onto the path ahead.\n\n"
            .. "All mobs: go round every ring.\n"
            .. "Elites only: go round elite, rare elite and boss mobs only; walk past the rest.\n"
            .. "Some: go round every ring, but each trip may walk through up to the number of "
            .. "rings set below -- the weakest single mobs on the way (never an elite, never a "
            .. "mob with others close by, lowest level first).\n"
            .. "Off: no avoidance at all.\n\n"
            .. "Never applies in combat or to the mob you are walking to kill. When RETREATING "
            .. "the bot always goes round every ring, whatever this says -- Off included. "
            .. "Classic only for now.")
        self:_onRefresh(function() mode:SetValue(modeCur()) end)
        y = y - 30

        local function crossCur() return math.floor((tonumber(AA.Config:Get("combat.avoid_cross", 1)) or 1) + 0.5) end
        local cross = Theme:CreateSlider(content, "Some: rings a trip may cross", 1, 2, 1)
        cross:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        cross:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
        cross:SetValue(crossCur())
        cross:SetValueText(tostring(crossCur()))
        cross:OnChanged(function(v)
            local n = math.floor(v + 0.5)
            cross:SetValueText(tostring(n))
            AA.Config:Set("combat.avoid_cross", n)
        end)
        attachTip(cross, "Only for Some: how many weak single mobs one trip may walk through "
            .. "instead of going round. Chosen once per destination, so the route does not change "
            .. "its mind on the way.")
        self:_onRefresh(function() cross:SetValue(crossCur()) end)
        y = y - 46
    end

    -- AVOIDANCE STRENGTH (2026-11-08). Owner: rings can be so strict the bot
    -- cannot reach what it needs. One slider, 1..5 (combat.avoid_strength,
    -- default 3 = the behaviour before it), scaling the ring size and the
    -- detour allowance below ON TOP of their own values. Read at use time by
    -- Nav._avoidSettings via Nav._avoidStrengthMods (aa/systems/navigation.lua).
    -- Classic only on screen, same gate as the mode dropdown above.
    if isClassicFlavour() then
        local STR_NAMES = { "Smoothed (shortest path)", "Relaxed", "Balanced (default)", "Strong",
            "Aggressive (longer paths)" }
        local function strCur()
            local n = math.floor((tonumber(AA.Config:Get("combat.avoid_strength", 3)) or 3) + 0.5)
            if n < 1 or n > 5 then n = 3 end
            return n
        end
        local strength = Theme:CreateSlider(content, "Avoidance strength", 1, 5, 1)
        strength:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        strength:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
        strength:SetValue(strCur())
        strength:SetValueText(STR_NAMES[strCur()])
        strength:OnChanged(function(v)
            local n = math.floor(v + 0.5)
            if n < 1 or n > 5 then n = 3 end
            strength:SetValueText(STR_NAMES[n])
            AA.Config:Set("combat.avoid_strength", n)
        end)
        attachTip(strength, "How strictly the route goes round aggro rings.\n\n"
            .. "Aggressive: a wide berth round every ring, however long the way -- the route never "
            .. "crosses a ring (no detour limit, and \"Some\" crosses none). Only the mob it is walking "
            .. "to and the current step's mobs are walked into, and if there is truly no other way it "
            .. "walks through. \"Elites only\" and \"Off\" modes still mean what they say.\n"
            .. "Smoothed: still avoids, but takes the shortest path -- tighter rings, and when the "
            .. "way round is more than a few yards longer than straight through, it walks through.\n\n"
            .. "Balanced is the normal setting. Works on top of the ring size and detour settings "
            .. "below. Never changes a retreat, which always goes round every ring.")
        self:_onRefresh(function()
            strength:SetValue(strCur())
            strength:SetValueText(STR_NAMES[strCur()])
        end)
        y = y - 46
    end

    -- FINE-TUNING THE ROUTE ROUND THE RINGS (2026-10-15). Tester: "avoid agro
    -- rings is taking REALLY long paths to avoid mobs"; owner wishlist: avoid
    -- only mobs of certain levels (typed, 1-2 digits) and a toggle for elites
    -- regardless of level. Read at use time by aa/systems/navigation.lua
    -- (Nav._avoidSettings); a retreat ignores all five. In a do-block: this
    -- page is near PUC-Lua's local cap. Classic only on screen, same gate and
    -- reason as the mode dropdown above.
    if isClassicFlavour() then
        local lvlLabel = content:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(lvlLabel, 11, "text_secondary")
        lvlLabel:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        lvlLabel:SetText("Only avoid mobs from this many levels below mine and up (blank = all)")
        y = y - 20

        local function lvlCur()
            local n = tonumber(AA.Config:Get("combat.avoid_level_below", nil))
            return n and tostring(math.floor(n)) or ""
        end
        local lvl = Theme:CreateInput(content, 50, 24)
        lvl:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        lvl:SetNumeric(true)
        lvl:SetMaxLetters(2)
        lvl:SetText(lvlCur())
        -- Committed on Enter or focus-loss, never per keystroke. Blank clears
        -- the key: every hostile mob is avoided, as before.
        local function commitLvl(box)
            local text = box:GetText()
            local n = tonumber(text)
            if text == nil or text == "" or not n then
                AA.Config:Set("combat.avoid_level_below", nil)
            else
                n = math.floor(n)
                if n < 0 then n = 0 elseif n > 99 then n = 99 end
                AA.Config:Set("combat.avoid_level_below", n)
            end
            box:SetText(lvlCur())
            box:ClearFocus()
        end
        lvl:HookScript("OnEnterPressed", commitLvl)
        lvl:HookScript("OnEditFocusLost", commitLvl)
        lvl:HookScript("OnEscapePressed", function(box)
            box:SetText(lvlCur())
            box:ClearFocus()
        end)
        attachTip(lvl, "Route round a mob only when it is at most this many levels below you, or "
            .. "higher. 0 = only mobs of your level and above; 5 = also mobs up to 5 levels below "
            .. "you.\n\nLeave it blank to route round every hostile mob, as before. A mob whose "
            .. "level cannot be read is always avoided. Does not change who the bot fights.")
        self:_onRefresh(function() lvl:SetText(lvlCur()) end)
        y = y - 30

        local elites = Theme:CreateCheckbox(content, "Always avoid elites")
        elites:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        elites:SetChecked(AA.Config:Get("combat.avoid_elites", true) ~= false)
        elites:OnChanged(function(on) AA.Config:Set("combat.avoid_elites", on and true or false) end)
        attachTip(elites, "Route round elite mobs whatever their level, even when the level setting "
            .. "above would leave them out.\n\nOff = elites follow the level setting like any other mob.")
        self:_onRefresh(function() elites:SetChecked(AA.Config:Get("combat.avoid_elites", true) ~= false) end)
        y = y - 26

        local function pctCur(key, def) return math.floor((tonumber(AA.Config:Get(key, def)) or def) + 0.5) end

        local size = Theme:CreateSlider(content, "Ring size for routing (%)", 50, 150, 5)
        size:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        size:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
        size:SetValue(pctCur("combat.avoid_ring_pct", 100))
        size:SetValueText(pctCur("combat.avoid_ring_pct", 100) .. "%")
        size:OnChanged(function(v)
            local n = math.floor(v + 0.5)
            size:SetValueText(n .. "%")
            AA.Config:Set("combat.avoid_ring_pct", n)
        end)
        attachTip(size, "How big a mob's ring counts when the route goes round it. 100% = the ring "
            .. "as drawn. Lower keeps the route closer to the mobs and shorter; higher gives them "
            .. "more room.\n\nThe drawn rings stay their real size.")
        self:_onRefresh(function() size:SetValue(pctCur("combat.avoid_ring_pct", 100)) end)
        y = y - 46

        local range = Theme:CreateSlider(content, "Look for rings within (yards)", 40, 150, 10)
        range:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        range:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
        range:SetValue(pctCur("combat.avoid_range", 100))
        range:SetValueText(pctCur("combat.avoid_range", 100) .. " yd")
        range:OnChanged(function(v)
            local n = math.floor(v + 0.5)
            range:SetValueText(n .. " yd")
            AA.Config:Set("combat.avoid_range", n)
        end)
        attachTip(range, "How far from you mobs are looked for when a route is planned. Lower = "
            .. "only the mobs close to you shape the route, so it bends less; mobs further on are "
            .. "still caught when they come close to the path ahead.")
        self:_onRefresh(function() range:SetValue(pctCur("combat.avoid_range", 100)) end)
        y = y - 46

        local function detourText(n) return n <= 0 and "Never" or (n .. "%") end
        local detour = Theme:CreateSlider(content, "Give up avoiding when the detour is longer by", 0, 300, 10)
        detour:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        detour:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
        detour:SetValue(pctCur("combat.avoid_detour_pct", 100))
        detour:SetValueText(detourText(pctCur("combat.avoid_detour_pct", 100)))
        detour:OnChanged(function(v)
            local n = math.floor(v + 0.5)
            detour:SetValueText(detourText(n))
            AA.Config:Set("combat.avoid_detour_pct", n)
        end)
        attachTip(detour, "When the way round the rings is this much longer than the way straight "
            .. "through, walk straight through for that trip instead. 100% = give up when going "
            .. "round is more than twice as long. A way round that adds less than 30 yards is "
            .. "always kept (less at the Smoothed end of Avoidance strength, which also scales "
            .. "this).\n\nNever = always go round, however long it is.")
        self:_onRefresh(function() detour:SetValue(pctCur("combat.avoid_detour_pct", 100)) end)
        y = y - 46
    end

    -- LIVE since 2026-10-07 (pull control, spec 2026-10-07-pull-control-design.md):
    -- aa/systems/pull_control.lua reads combat.max_pull. It was a disabled
    -- slider with "Coming in the next update." under it.
    local pull = Theme:CreateSlider(content, "Max mobs to pull", 1, 5, 1)
    pull:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    pull:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
    -- Value first, handler second: SetValue fires OnValueChanged.
    pull:SetValue(tonumber(AA.Config:Get("combat.max_pull", 2)) or 2)
    pull:SetValueText(tostring(tonumber(AA.Config:Get("combat.max_pull", 2)) or 2))
    pull:OnChanged(function(v)
        local n = math.floor(v + 0.5)
        pull:SetValueText(tostring(n))
        AA.Config:Set("combat.max_pull", n)
    end)
    attachTip(pull, "While questing, how many mobs one pull may bring. The bot counts a target's "
        .. "company -- anything within 10 yards of it, or whose aggro ring covers the spot it would "
        .. "fight on -- and opens on the smallest group first.\n\nIf every group in a camp is "
        .. "bigger than this, it waits up to 20 seconds for a smaller pull to open, then takes the "
        .. "smallest only at full rest health and with no elite in it; otherwise it leaves that "
        .. "area alone for two minutes.\n\nElites are never pulled unless the quest names them, "
        .. "and then only alone.")
    self:_onRefresh(function() pull:SetValue(tonumber(AA.Config:Get("combat.max_pull", 2)) or 2) end)
    y = y - 46

    -- LOOK AHEAD (2026-11-22), read by quest_engine.lua _dangerAhead (combat.look_ahead_cap):
    -- 0 = by class, 1-5 = that many, 6 = off. Both controls are WoW: Forever only (the engine
    -- reads them only there), so classic only on screen. In a block: this page is near the cap.
    if isClassicFlavour() then
        local function lookText(n)
            if n <= 0 then return "By class" end
            if n >= 6 then return "Off" end
            return tostring(n)
        end
        local function lookCur() return tonumber(AA.Config:Get("combat.look_ahead_cap", 0)) or 0 end
        local look = Theme:CreateSlider(content, "Look ahead: most mobs to walk into", 0, 6, 1)
        look:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        look:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
        look:SetValue(lookCur())
        look:SetValueText(lookText(lookCur()))
        look:OnChanged(function(v)
            local n = math.floor(v + 0.5)
            look:SetValueText(lookText(n))
            AA.Config:Set("combat.look_ahead_cap", n)
        end)
        attachTip(look, "WoW: Forever. Before going for a quest object in a camp (a Junk Pile among "
            .. "murlocs), the bot counts the mobs whose aggro rings cover the object or the last 30 "
            .. "yards of the walk in -- a mob above your level counts more, one well below counts "
            .. "less, an elite three times -- and if that is more than it can take on, it does not "
            .. "go in: it moves on to the quest's next spawn spot instead.\n\nBy class = a warrior "
            .. "or other melee 2, a hunter 2 with its pet and 1 without, a warlock 2 with its pet, "
            .. "a mage or priest 1.5. Under 70% health the limit is lower.\n\nOff = go in as before.")
        self:_onRefresh(function()
            look:SetValue(lookCur())
            look:SetValueText(lookText(lookCur()))
        end)
        y = y - 46

        -- quest_engine.lua _shootAhead reads combat.shoot_ahead (default on).
        local shoot = Theme:CreateCheckbox(content, "Hunter: shoot what we are about to walk into")
        shoot:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        shoot:SetChecked(AA.Config:Get("combat.shoot_ahead", true) ~= false)
        shoot:OnChanged(function(on) AA.Config:Set("combat.shoot_ahead", on and true or false) end)
        attachTip(shoot, "WoW: Forever, hunters. While walking, a mob whose aggro range the "
            .. "walk is about to enter is opened on from where we stand (up to 30 yards), so it "
            .. "is shot on its way in rather than noticed in melee.\n\nOff = walk on as before.")
        self:_onRefresh(function() shoot:SetChecked(AA.Config:Get("combat.shoot_ahead", true) ~= false) end)
        y = y - 26
    end

    local pullBack = Theme:CreateCheckbox(content, "Pull mobs back to a clear spot")
    pullBack:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    pullBack:SetChecked(AA.Config:Get("combat.pull_back", true) and true or false)
    pullBack:OnChanged(function(on) AA.Config:Set("combat.pull_back", on and true or false) end)
    attachTip(pullBack, "When a quest mob has company, do not fight it where it stands. The bot "
        .. "steps to the edge of that mob's own aggro range, lets it come, and walks it back to "
        .. "clear ground (up to 35 yards, the way it came) before fighting. No spells are cast "
        .. "during the walk, which lasts 8 seconds at most (a melee character facing the mob as it "
        .. "backs out still swings at it).\n\nOff = walk up to the mob and fight "
        .. "it where it is, as before.")
    self:_onRefresh(function() pullBack:SetChecked(AA.Config:Get("combat.pull_back", true) and true or false) end)
    y = y - 26

    -- KITING (2026-10-15), read by aa/systems/kiting.lua. The box shows the
    -- CLASS default until it is clicked (on for hunter, mage, warlock; off for
    -- priest; never for the rest). In a do-block: this page is near the cap.
    -- Classic only on screen (2026-10-29): Kiting:Tick returns false unless
    -- AA.Flavour:IsClassic(), so on retail both controls did nothing.
    if isClassicFlavour() then
        local function kiteOn() return AA.Kiting and AA.Kiting.Enabled and AA.Kiting:Enabled() or false end
        local kite = Theme:CreateCheckbox(content, "Kite melee mobs (ranged classes)")
        kite:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        kite:SetChecked(kiteOn())
        -- Per class (combat.kite_melee.<CLASS>): only this character's class is written.
        kite:OnChanged(function(on) if AA.Kiting and AA.Kiting.SetEnabled then AA.Kiting:SetEnabled(on) end end)
        attachTip(kite, "Hunters, mages and warlocks (priests if you tick it) step back from a melee "
            .. "mob that is slowed or rooted, so its swings miss while the next spell is cast. It "
            .. "stands still to cast whenever the mob cannot reach it before the cast finishes, or "
            .. "when one step back would not get it far enough, and "
            .. "a hunter also steps out of the 8-yard dead zone when the pet has the mob.\n\n"
            .. "Only against one mob that is attacking you, never mid-cast, never into another "
            .. "mob's aggro ring, off a drop or into water. A mob as fast as you is not kited. "
            .. "Retreating always comes first. Classic only; other classes are not affected.")
        self:_onRefresh(function() kite:SetChecked(kiteOn()) end)
        y = y - 26

        local function maxCur() return math.floor((tonumber(AA.Config:Get("combat.kite_max_yd", 20)) or 20) + 0.5) end
        local kmax = Theme:CreateSlider(content, "Kite at most this far from where the fight began (yards)", 8, 40, 2)
        kmax:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        kmax:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
        kmax:SetValue(maxCur())
        kmax:SetValueText(maxCur() .. " yd")
        kmax:OnChanged(function(v)
            local n = math.floor(v + 0.5)
            kmax:SetValueText(n .. " yd")
            AA.Config:Set("combat.kite_max_yd", n)
        end)
        attachTip(kmax, "How far kiting may take you from the spot of the first step back. Past "
            .. "it the character stands and fights where it is.")
        self:_onRefresh(function() kmax:SetValue(maxCur()) end)
        y = y - 46
    end

    -- DO NOT RUN FROM WHAT CANNOT BE OUTRUN (2026-11-08), read by
    -- aa/systems/fleeing.lua (Fleeing._futile). `~= false`: an unset key is ON.
    if isClassicFlavour() then
        local fg = Theme:CreateCheckbox(content, "Fight on when running away cannot work")
        fg:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        fg:SetChecked(AA.Config:Get("combat.flee_guard", true) ~= false)
        fg:OnChanged(function(on) AA.Config:Set("combat.flee_guard", on and true or false) end)
        attachTip(fg, "Mobs run as fast as you do and hit your back all the way, so a run on foot "
            .. "only helps if a safe place (an inn, a town) is closer than you would last, or "
            .. "everything on you is slowed or held. When it is not, the character stays and "
            .. "fights instead of fleeing, and a mob that is about to die is finished first. "
            .. "WoW: Forever only.\n\nOff = flee whenever the health rules say so, as before.")
        self:_onRefresh(function() fg:SetChecked(AA.Config:Get("combat.flee_guard", true) ~= false) end)
        y = y - 26
    end

    -- FACE THE ENEMY WHILE MOVING (2026-10-15), read by aa/systems/face_move.lua.
    -- `~= false`: an unset key is ON. In a do-block: this page is near the cap.
    -- Classic only on screen (2026-10-29): FaceMove:Active returns nil unless
    -- FM.IsClassic(), so on retail both controls did nothing.
    if isClassicFlavour() then
        local fm = Theme:CreateCheckbox(content, "Face the enemy while moving in a fight")
        fm:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        fm:SetChecked(AA.Config:Get("combat.facemove", true) ~= false)
        fm:OnChanged(function(on) AA.Config:Set("combat.facemove", on and true or false) end)
        attachTip(fm, "When the bot walks away from a mob it is fighting -- pulling it out of a "
            .. "pack, a kiting step, a rogue stepping behind its target -- it keeps looking at the "
            .. "mob and walks backwards or sideways instead of turning its back. A melee "
            .. "character swings at the mob while it backs out of a pull (no spells). Classic "
            .. "only.\n\nWalking "
            .. "backwards is slower than running, so a long walk straight away from a mob is still "
            .. "a run unless the mob is slowed or rooted (see the distance below). Never while "
            .. "running away at low health.\n\nOff = turn and run, as before.")
        self:_onRefresh(function() fm:SetChecked(AA.Config:Get("combat.facemove", true) ~= false) end)
        y = y - 26

        local function fmCur()
            local v = tonumber(AA.Config:Get("combat.facemove_max_yd", 12)) or 12
            if v < 4 then v = 4 elseif v > 30 then v = 30 end
            return math.floor(v + 0.5)
        end
        local fmax = Theme:CreateSlider(content, "Walk backwards at most this far (yards)", 4, 30, 1)
        fmax:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        fmax:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
        fmax:SetValue(fmCur())
        fmax:SetValueText(fmCur() .. " yd")
        fmax:OnChanged(function(v)
            local n = math.floor(v + 0.5)
            fmax:SetValueText(n .. " yd")
            AA.Config:Set("combat.facemove_max_yd", n)
        end)
        attachTip(fmax, "Facing the mob, the bot walks backwards or sideways only for the last "
            .. "this-many yards of a walk (or the whole way if the mob is slowed or rooted). Further "
            .. "than that it runs, and turns to face the mob for the end of it.")
        self:_onRefresh(function() fmax:SetValue(fmCur()) end)
        y = y - 46
    end

    -- Owner, 2026-10-15: "Review CC/Snare/Root when enemies are fleeing". Read by
    -- aa/systems/flee_stop.lua (combat.flee_stop) and the quest engine's
    -- _runnerHold (combat.flee_no_chase). `~= false`: an unset key is ON. In a
    -- do-block -- this page is near PUC-Lua's local cap.
    do
      -- The Stop-fleeing box is Classic only on screen (2026-10-29): its one
      -- reader, FleeStop.Act, is called only by the aa-classic levelling
      -- bundles, which never load on retail. "Don't chase" below stays: the
      -- shared quest engine reads combat.flee_no_chase on every flavour.
      if isClassicFlavour() then
        local fleeStop = Theme:CreateCheckbox(content, "Stop fleeing enemies")
        fleeStop:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        fleeStop:SetChecked(AA.Config:Get("combat.flee_stop", true) ~= false)
        fleeStop:OnChanged(function(on) AA.Config:Set("combat.flee_stop", on and true or false) end)
        attachTip(fleeStop, "When the mob you are fighting runs away at low health (it says it "
            .. "\"attempts to run away in fear\", or it turns and runs), stop it before it brings "
            .. "its friends: a stun, root or slow your class knows -- Hamstring, Kidney Shot or "
            .. "Gouge, Concussive Shot or Wing Clip, Frost Nova, Cone of Cold or Frostbolt, Curse "
            .. "of Exhaustion, Mind Flay, Entangling Roots, Frost Shock, Hammer of Justice. With "
            .. "none ready it shoots, throws or wands it instead.\n\nNever fears it, and leaves "
            .. "alone a mob that is running because it was feared. Area spells are not used next "
            .. "to a mob that is not in the fight. A spell you switched off in the rotation's own "
            .. "panel stays off here. Classic levelling rotations only.\n\nOff = the rotation "
            .. "carries on as if it had not run.")
        self:_onRefresh(function() fleeStop:SetChecked(AA.Config:Get("combat.flee_stop", true) ~= false) end)
        y = y - 26
      end

        local noChase = Theme:CreateCheckbox(content, "Don't chase into other mobs")
        noChase:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        noChase:SetChecked(AA.Config:Get("combat.flee_no_chase", true) ~= false)
        noChase:OnChanged(function(on) AA.Config:Set("combat.flee_no_chase", on and true or false) end)
        attachTip(noChase, "When a mob runs away and following it would take you into another "
            .. "mob's aggro range, stop and keep it targeted instead -- your rotation can still slow "
            .. "or shoot it. If it stays out of reach for 8 seconds it is let go.\n\nOff = always "
            .. "follow a runner, wherever it goes.")
        self:_onRefresh(function() noChase:SetChecked(AA.Config:Get("combat.flee_no_chase", true) ~= false) end)
        y = y - 26
    end

    -- Tester via owner, 2026-10-08: spend Resurrection Sickness on chores, not
    -- fights -- "(toggleable)". Read by aa/systems/quest_engine.lua (_sickPoll).
    -- `~= false`, as the engine reads it: an unset key is ON.
    local resSick = Theme:CreateCheckbox(content, "Wait out Resurrection Sickness (do chores, don't fight)")
    resSick:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    resSick:SetChecked(AA.Config:Get("quest.wait_res_sickness", true) ~= false)
    resSick:OnChanged(function(on) AA.Config:Set("quest.wait_res_sickness", on and true or false) end)
    attachTip(resSick, "After a Spirit Healer resurrection (a guide's death skip, or any other), do "
        .. "not START a fight while Resurrection Sickness is on the character. When the next thing "
        .. "to do is a kill, the bot makes one vendor trip instead -- repairs any damage, sells junk "
        .. "if Auto Sell is on, restocks food and ammo if buying is on -- then waits outside aggro "
        .. "range until the debuff ends.\n\nIt still defends itself, flees, loots, hands quests in "
        .. "and follows guide steps that need no fighting. Not used when 30 seconds or less are "
        .. "left, and never waits more than 11 minutes.\n\nOff = fight through the sickness, as before.")
    self:_onRefresh(function() resSick:SetChecked(AA.Config:Get("quest.wait_res_sickness", true) ~= false) end)
    y = y - 26

    -- Owner, 2026-10-13: "RXP guides ask us to train professions". The two
    -- switches for what a guide's "train" step may buy; read by
    -- aa/systems/trainer.lua. `~= false`: an unset key is ON. In a do-block --
    -- this page is near PUC-Lua's local cap.
    do
        local trainProf = Theme:CreateCheckbox(content, "Train professions when the guide says to")
        trainProf:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        trainProf:SetChecked(AA.Config:Get("quest.train_professions", true) ~= false)
        trainProf:OnChanged(function(on) AA.Config:Set("quest.train_professions", on and true or false) end)
        attachTip(trainProf, "When a RestedXP step says to learn a profession, a profession rank "
            .. "or a recipe, walk to the trainer the step names and buy exactly that -- one "
            .. "purchase at a time, each checked before the next.\n\nIt never buys a recipe the "
            .. "step did not ask for, never learns a third primary profession (nothing is ever "
            .. "unlearned), never trains in combat and never spends below the buy reserve. When "
            .. "it cannot pay, the step is left for later with one line saying what it needs."
            .. "\n\nOff = profession steps are passed over.")
        self:_onRefresh(function() trainProf:SetChecked(AA.Config:Get("quest.train_professions", true) ~= false) end)
        y = y - 26

        local trainClass = Theme:CreateCheckbox(content, "Train class skills when the guide says to")
        trainClass:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        trainClass:SetChecked(AA.Config:Get("quest.train_class_skills", true) ~= false)
        trainClass:OnChanged(function(on) AA.Config:Set("quest.train_class_skills", on and true or false) end)
        attachTip(trainClass, "When a RestedXP step says to train at a class, weapon or pet "
            .. "trainer: a step that names a spell learns that spell; \"Train your class "
            .. "spells\" learns everything on the list the character can pay for.\n\nOff = "
            .. "nothing is bought at a trainer that is not a profession trainer.")
        self:_onRefresh(function() trainClass:SetChecked(AA.Config:Get("quest.train_class_skills", true) ~= false) end)
        y = y - 26

        -- CLASS QUESTS FIRST (owner, 2026-11-08), read by aa/systems/quest_engine.lua
        -- (_classPriorityPick). `~= false`: an unset key is ON. WoW: Forever only.
        if isClassicFlavour() then
            local classFirst = Theme:CreateCheckbox(content, "Do class quests as soon as they open")
            classFirst:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
            classFirst:SetChecked(AA.Config:Get("quest.class_priority", true) ~= false)
            classFirst:OnChanged(function(on) AA.Config:Set("quest.class_priority", on and true or false) end)
            attachTip(classFirst, "Your class's own quests (the hunter's Tame Beast pet chain, the "
                .. "warlock's Voidwalker, the shaman's totems, the warrior's stance and weapons...) give "
                .. "real advantages, so once the level is reached and the chain's earlier quest is "
                .. "handed in, the guide's step for it is done next -- accept, objectives, hand-in -- "
                .. "even across town, and then the guide carries on at the step it was on. Nothing is "
                .. "skipped; a class quest that cannot be done right now is put off for a while. "
                .. "WoW: Forever only.\n\nOff = class quests are done where the guide lists them.")
            self:_onRefresh(function() classFirst:SetChecked(AA.Config:Get("quest.class_priority", true) ~= false) end)
            y = y - 26

            -- HEARTH WHEN IT IS CLEARLY FASTER (owner, 2026-11-08), read by
            -- aa/systems/travel_hearth.lua through QuestEngine:_travelHearth.
            -- `~= false`: an unset key is ON. Minimum saving: travel.hearth_min_saved_secs (120).
            local hearthFast = Theme:CreateCheckbox(content, "Use the Hearthstone when it is clearly faster")
            hearthFast:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
            hearthFast:SetChecked(AA.Config:Get("travel.hearth_saves_time", true) ~= false)
            hearthFast:OnChanged(function(on) AA.Config:Set("travel.hearth_saves_time", on and true or false) end)
            attachTip(hearthFast, "Before a long walk to a quest point, the bot uses the Hearthstone when it is "
                .. "ready and the walk from where it is bound to the same point is at least two minutes "
                .. "shorter (the cast takes about 15 seconds). It only changes how the bot travels: the "
                .. "quest step carries on from where the hearth lands. If anything cannot be read "
                .. "(the cooldown, the bags, the bind point) it walks. A guide step that hearths "
                .. "itself is left alone. WoW: Forever only.\n\nOff = always walk.")
            self:_onRefresh(function() hearthFast:SetChecked(AA.Config:Get("travel.hearth_saves_time", true) ~= false) end)
            y = y - 26
        end
    end

    -- RXP fix backlog Wave 3 (2026-10-22): the owner switches in front of the
    -- RestedXP guide actions that destroy something (backlog section 5, O-1,
    -- O-2). Bot-wide, so here and not in a script panel. Read by
    -- aa/systems/quest_arms.lua (QA.SWITCHES, same keys and defaults). Both
    -- default ON (owner, 2026-10-22): off only for a literal false. Travel
    -- casts, stable steps, pet-ability learning and mount buying are no longer
    -- switches -- they always run, behind their own safety gates. A table and
    -- a loop: this page is near PUC-Lua's local cap.
    do
        local GUIDE_SWITCHES = {
            { "quest.guide_abandon", true, "Abandon quests when the guide says to",
              "When a RestedXP step says to abandon a quest (\".abandon\" -- usually so that a "
              .. "later quest can be accepted, or at the end of a guide), drop it from the quest "
              .. "log. A quest that is ready to hand in is never dropped.\n\nOff = the "
              .. "step is passed with a line saying the guide wants it abandoned; you decide." },
            { "quest.guide_destroy", true, "Destroy quest items when the guide says to",
              "When a RestedXP step says to destroy an item (\".destroy\"), delete it from the "
              .. "bags -- only an item the client calls a Quest item, and never the Hearthstone, "
              .. "whatever the guide says.\n\nOff = the step is passed with a line "
              .. "naming the item; you decide." },
        }
        for i = 1, #GUIDE_SWITCHES do
            local row = GUIDE_SWITCHES[i]
            local key, def = row[1], row[2]
            local function read()
                local v = AA.Config:Get(key, def)
                if def then return v ~= false end
                return v == true
            end
            local cb = Theme:CreateCheckbox(content, row[3])
            cb:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
            cb:SetChecked(read())
            cb:OnChanged(function(on) AA.Config:Set(key, on and true or false) end)
            attachTip(cb, row[4])
            self:_onRefresh(function() cb:SetChecked(read()) end)
            y = y - 26
        end
    end

    -- === THE FOUR SURVIVAL NUMBERS ======================================
    --
    -- Owner, 2026-10-06, after five deaths in one camp: rest before the next
    -- pull, and retreat when losing. Both shipped as config keys with no
    -- control anywhere. They are bot-wide -- the quest engine and the retreat
    -- read them, no rotation does -- so they live here, not in a rotation's
    -- panel. LIVE, unlike the two above.
    --
    -- A table, not four blocks: _buildCombat's page is near PUC-Lua's local
    -- cap and this function is called from it.
    --        key, label, min, max, step, default, suffix, tooltip
    local SURVIVAL = {
        { "quest.flee_hp", "Flee below (health %)", 0, 60, 5, 30, "%",
          "While questing, run from a fight when health is below this AND at least the number "
          .. "of attackers below are on you -- or below 15% with anything on you. It runs back "
          .. "the way it came, to a spot outside every aggro ring, then rests.\n\nIf it is still "
          .. "in combat after 20 seconds it turns and fights.\n\n0 = never flee." },
        { "quest.flee_attackers", "Flee when attackers are at least", 1, 5, 1, 2, "",
          "How many mobs must be on you before low health means run rather than finish the "
          .. "fight. One mob at a third health is usually a fight you win." },
    }
    for i = 1, #SURVIVAL do
        local row = SURVIVAL[i]
        local key, def, suffix = row[1], row[6], row[7]
        local sl = Theme:CreateSlider(content, row[2], row[3], row[4], row[5])
        sl:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        sl:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
        -- tonumber: a profile can hand back a string, and a slider given one throws.
        local function read() return tonumber(AA.Config:Get(key, def)) or def end
        -- Value first, handler second: Theme's slider fires OnValueChanged from
        -- SetValue, so wiring the handler first would write config on page build.
        sl:SetValue(read())
        sl:SetValueText(read() .. suffix)
        sl:OnChanged(function(v)
            local n = math.floor(v + 0.5)
            sl:SetValueText(n .. suffix)
            AA.Config:Set(key, n)
        end)
        attachTip(sl, row[8])
        self:_onRefresh(function()
            sl:SetValue(read())
            sl:SetValueText(read() .. suffix)
        end)
        y = y - 46
    end
    Theme:FlowOf(content):End(y)
    return y
end

-- === PVP-FLAGGED ENEMY PLAYERS (2026-11-10) ==============================
-- docs/superpowers/specs/2026-11-10-flagged-player-response-design.md; owner's
-- answer 1: Settings > Combat. Replaces Safety's "Another player nearby" (any
-- player); the old keys are not read, so every install comes up OFF. Read by
-- AA.FlaggedResponse (aa/systems/flagged_response.lua) every couple of seconds
-- while Grinding runs. WoW: Forever only (the caller gates it).
function Settings:_buildFlaggedPlayers(content, y)
    local FR = AA.FlaggedResponse
    local K = (FR and FR.KEYS) or {}
    local D = (FR and FR.DEFAULTS) or { yd = 50, secs = 10, response = "stealth", escalate = "hearth", cooldown = 5 }
    local OFF = "\n\nOff by default: nothing happens unless 'React to PvP-flagged enemy players' is ticked."
    local hdr
    hdr, content = Theme:FlowOf(content):Begin("flagged", "PvP-flagged enemy players", "gold", y)
    y = y - 24
    local function box(key, label, tip)
        local b = Theme:CreateCheckbox(content, label)
        b:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        b:SetChecked(AA.Config:Get(key, false) == true)
        b:OnChanged(function(v) AA.Config:Set(key, v and true or false) AA.Config:Save() end)
        attachTip(b, tip)
        self:_onRefresh(function() b:SetChecked(AA.Config:Get(key, false) == true) end)
        y = y - 26
    end
    local function slider(key, label, lo, hi, step, def, suffix, tip)
        local s = Theme:CreateSlider(content, label, lo, hi, step)
        s:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        s:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
        local function cur() return tonumber(AA.Config:Get(key, def)) or def end
        s:SetValue(cur())
        s:SetValueText(math.floor(cur()) .. suffix)
        s:OnChanged(function(v)
            local n = math.floor(v / step + 0.5) * step
            s:SetValueText(n .. suffix)
            AA.Config:Set(key, n)
        end)
        attachTip(s, tip)
        self:_onRefresh(function() s:SetValue(cur()) end)
        y = y - 46
    end
    local function drop(key, label, def, opts, tip)
        local lbl = content:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(lbl, 11, "text_secondary")
        lbl:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        lbl:SetText(label)
        y = y - 20
        local function cur()
            local v = AA.Config:Get(key, def)
            for i = 1, #opts do if opts[i].key == v then return v end end
            return def
        end
        local dd = Theme:CreateDropdown(content, 300, 20)
        dd:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        dd:SetOptions(opts)
        dd:SetValue(cur())
        dd:SetOnChange(function(k) AA.Config:Set(key, k) AA.Config:Save() end)
        attachTip(dd, tip)
        self:_onRefresh(function() dd:SetValue(cur()) end)
        y = y - 30
    end

    box(K.enabled or "safety.flagged.enabled", "React to PvP-flagged enemy players",
        "While Grinding: react to another player who is flagged for PvP AND an enemy (the other "
        .. "faction, or free-for-all flagged). Friendly flagged players and unflagged players are "
        .. "ignored, and a player whose flag cannot be read never sets it off.\n\n"
        .. "What it does is set by the two lists below. It replaces the old 'Another player nearby', "
        .. "whose saved values are not carried over.\n\nOff by default.")
    slider(K.yd or "safety.flagged.yd", "Counts as near within", 20, 100, 5, D.yd, " yd",
        "How close a flagged enemy player has to be to count. They count as gone only once "
        .. "they are 10 yd further out than this." .. OFF)
    slider(K.secs or "safety.flagged.secs", "React after they stay near for", 0, 300, 5, D.secs, " s",
        "How long a flagged enemy player has to stay near before Pause, Move on or the second "
        .. "response starts. 0 = as soon as one is seen. Stealth does not wait for this: it is "
        .. "entered on sight. A player who targets you or hits you is answered at once. There "
        .. "is always a short random delay first." .. OFF)
    drop(K.response or "safety.flagged.response", "First response", D.response, {
        { key = "stealth",  text = "Stealth / Prowl (rogue, druid)" },
        { key = "pause",    text = "Pause until they have gone" },
        { key = "move",     text = "Move on along the route" },
        { key = "escalate", text = "Go straight to the second response" },
    }, "Stealth / Prowl: a rogue enters Stealth, a druid Cat Form and Prowl, as soon as a flagged "
        .. "enemy is near or targets you, and holds still until they have been gone a while, "
        .. "then leaves stealth and grinds on. Any other class, or when stealth cannot be used "
        .. "right now (in combat, on cooldown, not trained), uses the second response.\n\n"
        .. "Pause: holds still until they have gone. Move on: skips ahead along the route, or "
        .. "to the next zone of a radius farm (one centre pauses instead).\n\n"
        .. "Never during a fight: the current fight and its loot come first." .. OFF)
    drop(K.escalate or "safety.flagged.escalate", "Second response (they follow, target or hit you)", D.escalate, {
        { key = "hearth", text = "Hearthstone, else nearest town, else stop" },
        { key = "town",   text = "Walk to the nearest town, else stop" },
        { key = "stop",   text = "Stop the bot" },
        { key = "pause",  text = "Pause until they have gone" },
    }, "Used when the same player comes back, targets you or comes close while you hide or "
        .. "pause, hits you, and as the first response for a class with no stealth.\n\n"
        .. "Hearthstone: uses it (when it is in your bags and ready), then waits in town 3-10 "
        .. "minutes and walks back to grind. Nearest town: walks to the inn of the nearest "
        .. "friendly town on this continent and waits there the same way. Either one that cannot "
        .. "be done falls to the next, and the last is stopping the bot." .. OFF)
    slider(K.cooldown or "safety.flagged.cooldown", "Do not react again for", 1, 30, 1, D.cooldown, " min",
        "After a response is over, a new Pause, Move on or second response waits this long, so "
        .. "one player wandering in and out of range does not cause a string of them. A player "
        .. "who hits you is always answered, and stealth is still used." .. OFF)
    box(K.notify or "safety.flagged.notify", "Send a Discord notification",
        "Posts one message to your Discord webhook each time a response starts. Needs "
        .. "notifications switched on and a webhook set in the Notifications settings; without "
        .. "them nothing is sent.\n\nOff by default.")
    Theme:FlowOf(content):End(y)
    return y - 18
end

function Settings:_buildCombat(content)
    local LS = AA.EngineSettings
    self._aaSync = self._aaSync or {}
    self._aaBanners = self._aaBanners or {}
    local y = -6

    local _
    _, y = engineBanner(self, content, y)

    -- Collapsible sections on this page (Theme:SectionFlow), shown in this order.
    -- Auto Face is built at the END of this function but ATTACHED to Targeting:
    -- it sits under Targeting and folds with it (owner, 2026-11-07).
    Theme:FlowOf(content):Order({ "targeting", "combat", "resting", "pvp", "pve", "avoidance" })
    local hdr
    hdr, content = Theme:FlowOf(content):Begin("targeting", "Targeting", "gold", y)
    y = y - 24

    -- Data-driven on purpose: eleven separate checkbox blocks would be eleven
    -- times three locals, and PUC-Lua 5.1 caps a function at 200 (see the
    -- sub-tab page comment above).
    local GENERAL = {
        { "misc_auto_target", "Auto Target",
          "Automatically sets the best enemy target." },
        { "misc_auto_focus", "Auto Focus",
          "Automatically focuses enemies." },
        { "misc_auto_target_pause_friendly", "Pause Auto Target on Friendly Switch",
          "Pauses auto-targeting for 3 seconds when you manually target a friendly unit." },
    }
    for i = 1, #GENERAL do
        _, y = engineCheck(self, content, y, 8, GENERAL[i][1], GENERAL[i][2], GENERAL[i][3])
    end

    -- AA-OWNED, not an engine var -- hence AA.Config rather than engineCheck.
    -- Bot-wide policy, so it sits here instead of being re-ticked in every
    -- rotation (owner, 2026-09-22: "the grey mobs toggle should be settings ->
    -- combat rather than rotation"). aa/classic/framework.lua reads it at CALL
    -- time through Classic.MayTarget, so this takes effect immediately rather
    -- than at next load.
    local greyBox = Theme:CreateCheckbox(content, "Never target grey (tapped) mobs")
    greyBox:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    greyBox:SetChecked(AA.Config:Get("combat.never_target_tapped", true) and true or false)
    greyBox:OnChanged(function(on)
        AA.Config:Set("combat.never_target_tapped", on and true or false)
        AA.Config:Save()
    end)
    attachTip(greyBox, "A grey mob has already been tagged by someone else: it "
        .. "owes you no loot, no experience and no kill credit, so attacking it "
        .. "is wasted mana -- and it parks the rotation on a target it will keep "
        .. "feeding while whatever is actually hitting you goes unanswered.\n\n"
        .. "If the tap state cannot be read, the mob is treated as fair game "
        .. "rather than skipped, so a failed read can never leave the bot "
        .. "standing still with nothing in the log to explain it.")
    Settings:_onRefresh(function()
        greyBox:SetChecked(AA.Config:Get("combat.never_target_tapped", true) and true or false)
    end)
    y = y - 26

    -- "Target enemy players" (default OFF). Bot-wide, so it lives here and not in a rotation
    -- panel. Read at call time by aa/systems/target_players.lua (Classic.MayTarget, the quest
    -- engine's mayAttack, Defend's foe scans). Classic flavours only. In a do-block: this page
    -- is near PUC-Lua's local cap.
    if isClassicFlavour() then
        local plBox = Theme:CreateCheckbox(content, "Target enemy players")
        plBox:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        plBox:SetChecked(AA.Config:Get("combat.target_players", false) == true)
        plBox:OnChanged(function(on)
            AA.Config:Set("combat.target_players", on and true or false)
            AA.Config:Save()
        end)
        attachTip(plBox, "OFF (default): the bot never attacks or auto-targets another "
            .. "player - quest kills, grinding, hunting and the engage scans all skip them, which "
            .. "is what you want on an RP-PvP realm.\n\n"
            .. "A player who HITS YOU first is still fought back, so you are never left "
            .. "defenceless. Being targeted is not an attack, and a PvP flag alone is never a "
            .. "reason to attack.\n\nON: players are treated like any other hostile target.\n\n"
            .. "Either way, another player's pet is never attacked unless it has hit you.\n\n"
            .. "If the bot cannot tell whether a unit is a player, it is NOT skipped.")
        Settings:_onRefresh(function()
            plBox:SetChecked(AA.Config:Get("combat.target_players", false) == true)
        end)
        y = y - 26
    end

    -- WoW: Forever only (AA.IsEnemyPet is false everywhere else, so the switch
    -- would do nothing). Owner, 2026-11-07: an enemy player's pet or guardian is
    -- never auto-targeted; an enemy totem is, while this is ON (default).
    if isClassicFlavour() then
        local totemBox = Theme:CreateCheckbox(content, "Attack PvP Totems")
        totemBox:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        totemBox:SetChecked(AA.Config:Get("combat.attack_pvp_totems", true) ~= false)
        totemBox:OnChanged(function(on)
            AA.Config:Set("combat.attack_pvp_totems", on and true or false)
            AA.Config:Save()
        end)
        attachTip(totemBox, "An enemy player's pets and guardians are never targeted "
            .. "automatically. Totems are: with this ON the bot attacks an enemy totem "
            .. "like any other target; with it OFF a totem is skipped like a pet.\n\n"
            .. "If the bot cannot tell whether a unit is a totem, it is treated as a "
            .. "pet and left alone.")
        Settings:_onRefresh(function()
            totemBox:SetChecked(AA.Config:Get("combat.attack_pvp_totems", true) ~= false)
        end)
        y = y - 26
    end

    -- ROTATION DEBUG. Owner, 2026-10-02, after a tester "enabled debugging and
    -- sees nothing": "rotation stuff like this should go through debugging
    -- prints in chat so we can identify issues... what auras we have, what we
    -- are trying to cast, when. why" -- and, when the first cut put the switch
    -- in the paladin's own panel: "the debug setting should be in settings ->
    -- combat". One switch for every Classic rotation, read at CALL time by
    -- Classic.Trace (aa/classic/framework.lua), so it takes effect immediately.
    --
    -- ON EVERY FLAVOUR (2026-10-30). It was classic-only while Classic.DebugOn
    -- was the only reader; AA.RotationTrace reads it on retail too.
    do
        local dbgBox = Theme:CreateCheckbox(content, "Rotation debug (explain casts in chat)")
        dbgBox:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        dbgBox:SetChecked(AA.Config:Get("combat.rotation_debug", false) and true or false)
        dbgBox:OnChanged(function(on)
            AA.Config:Set("combat.rotation_debug", on and true or false)
            AA.Config:Save()
        end)
        attachTip(dbgBox, "Prints what the rotation is doing to chat: every cast it "
            .. "issues, what it was aimed at and what you had selected at the time, "
            .. "and -- where a rotation explains itself -- why it did or did not cast.\n\n"
            .. "For reporting a problem: turn it on, reproduce it, and send a "
            .. "screenshot of chat. Leave it off otherwise; it is noisy.\n\n"
            .. "With it off the same lines still go to the log file.")
        Settings:_onRefresh(function()
            dbgBox:SetChecked(AA.Config:Get("combat.rotation_debug", false) and true or false)
        end)
        y = y - 26
    end

    -- COMBAT TRACE (2026-11-10). Owner: "log everything about combat in debug so
    -- we can see why its casting, how much it cost". Read at call time by
    -- aa/classic/combat_trace.lua; default ON because its lines go only to the
    -- log ring and file, never to chat.
    do
        local trBox = Theme:CreateCheckbox(content, "Combat trace (why / cost of every cast, in the log)")
        trBox:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        trBox:SetChecked(AA.Config:Get("combat.cast_trace", true) ~= false)
        trBox:OnChanged(function(on)
            AA.Config:Set("combat.cast_trace", on and true or false)
            AA.Config:Save()
        end)
        attachTip(trBox, "Writes one log line per cast the rotation issues (the rule that "
            .. "chose it, the target, your rage / mana / energy, combo points and pet "
            .. "health before), one after it lands with what it cost, and a line when a "
            .. "spell is skipped for resource, cooldown, range or facing.\n\n"
            .. "Log file and in-game log viewer only; it never prints to chat.")
        Settings:_onRefresh(function()
            trBox:SetChecked(AA.Config:Get("combat.cast_trace", true) ~= false)
        end)
        y = y - 26
    end

    -- REACTIONS. Read each tick by AA.Reactions (aa/systems/reactions.lua), so
    -- it takes effect at once. Rules are switched with /aa reactions on|off <id>.
    do
        local reactBox = Theme:CreateCheckbox(content, "Reactions (declared answers to enemy spells)")
        reactBox:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        reactBox:SetChecked(AA.Config:Get("combat.reactions", false) and true or false)
        reactBox:OnChanged(function(on)
            AA.Config:Set("combat.reactions", on and true or false)
            AA.Config:Save()
        end)
        attachTip(reactBox, "Casts a defensive or utility spell when a rule's enemy spell "
            .. "is about to land, read from the encounter timeline, boss-mod bars and "
            .. "enemy casts.\n\nOnly enabled rules run. /aa reactions list shows them, "
            .. "/aa reactions log shows what fired and whether it landed. "
            .. "Rotation debug puts the same lines in chat. Off by default.")
        Settings:_onRefresh(function()
            reactBox:SetChecked(AA.Config:Get("combat.reactions", false) and true or false)
        end)
        y = y - 26
    end

    -- LOOT DEBUG. Owner, 2026-10-15: "debug for looting in the chat... what its
    -- looting, where, and if it doesnt loot, why?" Read at call time by
    -- AA.Looting.DebugOn (aa/systems/looting.lua), so it takes effect at once.
    local lootDbgBox = Theme:CreateCheckbox(content, "Loot debug (explain looting in chat)")
    lootDbgBox:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    lootDbgBox:SetChecked(AA.Config:Get("combat.loot_debug", false) and true or false)
    lootDbgBox:OnChanged(function(on)
        AA.Config:Set("combat.loot_debug", on and true or false)
        AA.Config:Save()
    end)
    attachTip(lootDbgBox, "Prints looting to chat: which corpse it is going to "
        .. "loot and where, what it picked up, and -- when it does NOT loot "
        .. "something -- why (out of range, in combat, bags full, not your kill, "
        .. "blacklisted, timed out...). One line per corpse and reason, at most "
        .. "a few per second.\n\nFor reporting a problem: turn it on, reproduce "
        .. "it, and send a screenshot of chat. Off by default.")
    Settings:_onRefresh(function()
        lootDbgBox:SetChecked(AA.Config:Get("combat.loot_debug", false) and true or false)
    end)
    y = y - 26

    -- ROTATION ENGINE SWITCHES (2026-10-31), all off by default. Read about once a
    -- second by AA.SyncCombatSettings (aa/ported/utils/tick.lua).
    do
        local engineBoxes = {
            { key = "combat.manual_pause", label = "Pause rotation when I press an action-bar key",
              tip = "Holds the rotation for about a third of a second when you press a "
                .. "key bound to an action button, so your own press lands first.\n\n"
                .. "Keyboard only: clicking a button with the mouse is not seen. "
                .. "Switching this on during combat takes effect when combat ends." },
            -- ttd_weighted / combat_confidence / target_cast_unit lost their
            -- checkboxes 2026-11-07: permanently ON (aa/ported/utils/tick.lua).
        }
        for i = 1, #engineBoxes do
            local spec = engineBoxes[i]
            local box = Theme:CreateCheckbox(content, spec.label)
            box:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
            box:SetChecked(AA.Config:Get(spec.key, false) and true or false) -- (manual_pause)
            box:OnChanged(function(on)
                AA.Config:Set(spec.key, on and true or false)
                AA.Config:Save()
            end)
            attachTip(box, spec.tip)
            Settings:_onRefresh(function()
                box:SetChecked(AA.Config:Get(spec.key, false) and true or false)
            end)
            y = y - 26
        end
    end


    -- ARENA SCORECARD. Read every tick by aa/systems/arena_scorecard.lua; off
    -- means it reads nothing and writes nothing. Default ON (dev measurement:
    -- every positioning change is judged by tools/score_arena_positioning.py). Retail only: arenas.
    if AA.Flavour and AA.Flavour:IsRetail() then
        local scBox = Theme:CreateCheckbox(content, "Arena scorecard (log healer positioning to file)")
        scBox:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        scBox:SetChecked(AA.Config:Get("combat.arena_scorecard", true) and true or false)
        scBox:OnChanged(function(on)
            AA.Config:Set("combat.arena_scorecard", on and true or false)
            AA.Config:Save()
        end)
        attachTip(scBox, "In arena, samples twice a second where you stand, where "
            .. "every teammate and visible enemy is, who can see you, whether you "
            .. "are controlled or casting, and why the bot is (or is not) moving, "
            .. "to logs/arena_positioning.log in the bot folder.\n\n"
            .. "Observes only: it never changes what the bot does. Writes every "
            .. "few seconds, not per sample, and only inside an arena.")
        Settings:_onRefresh(function()
            scBox:SetChecked(AA.Config:Get("combat.arena_scorecard", true) and true or false)
        end)
        y = y - 26
    end
    -- (The rule that separated Targeting from Combat is each header's own now.)
    content = Theme:FlowOf(content):End(y)
    y = y - 18

    -- === COMBAT: THE GENERAL BEHAVIOURS =================================
    --
    -- Owner 2026-09-23: "combat wiggle can stay for general combat, not just pvp
    -- or pve, burst, flee and auto drink, again general combat toggles".
    --
    -- Everything under this header used to sit under PvP, and none of it is
    -- PvP-only: retreating from melee, walking out of a silence field, refusing to
    -- stand in an AoE, ducking a cast, melee glue, strafing while engaged, and the
    -- burst / bloom / flee / drink mode flags are all things a solo leveller wants
    -- as much as an arena team. aa/systems/bot_move.lua and aa/systems/
    -- combat_modes.lua never gated any of them on being in a PvP instance.
    --
    -- NOTHING ABOUT THE CONTROLS CHANGED -- same widgets, same tooltips, same
    -- AA.Config keys (the movement ones keep their historical `pvp.*` key names on
    -- purpose; a key describes the FEATURE, and renaming them would silently reset
    -- every existing profile). Only the header they sit under, and their position
    -- on the page, moved.
    --
    -- SUPERSEDED FOR THE MOVEMENT HALF, 2026-10-29: bot_move.lua does gate them
    -- in practice -- it only runs while the Arena script has switched it on in
    -- an arena -- so those controls now live on that script's panel (note
    -- below). The mode flags stay here: combat_modes.lua runs everywhere.
    local cmbHdr
    cmbHdr, content = Theme:FlowOf(content):Begin("combat", "Combat", "gold", y)
    y = y - 24

    -- Read by aa/ported/helpers/kick-timing.lua through the engine's interrupt
    -- lists, which no Classic rotation reads.
    if not isClassicFlavour() then
        _, y = engineCheck(self, content, y, 8, "kick_timing_reroll",
            "Vary kick timing on every cast",
            "Picks a new moment to interrupt for each enemy cast, between 40% and "
            .. "70% of the way through it, instead of the same early moment every "
            .. "time. Channels wait up to half a second longer.\n\n"
            .. "Applies to rotations that use the engine's interrupt lists. "
            .. "Off by default.")
    end

    -- THE ARENA MOVEMENT CONTROLS LEFT THIS PAGE (owner, 2026-10-29: "all pvp
    -- settings for movement / arena should be within the arena script").
    -- Retreat From Melee On You, Move Out Of Interrupts, Avoid Enemy AoE + AoE
    -- clearance, Break LoS On Incoming Casts + its team health floor, Melee
    -- glue distance and Combat wiggle are now on the Arena PvP script's own
    -- panel (aa/scripts/arena-pvp.lua). Their only reader is
    -- aa/systems/bot_move.lua, which is inert until AA.BotMove:SetActive(true)
    -- -- and the arena script, in an arena instance, is the only caller that
    -- ever passes true. SAME AA.Config KEYS (pvp.* and arenapvp.*), so every
    -- saved value carries over unchanged.

    -- === BURST / BLOOM / FLEE / DRINK =====================================
    --
    -- Expose Burst, Bloom, Flee and Drink as toggles in Settings.
    --
    -- The engine ships these as four momentary slash callbacks; aa/systems/
    -- combat_modes.lua turns them into persistent state and owns the flags. The
    -- controls sit HERE rather than in a rotation's own settings because the
    -- flags are read by 13 different specs -- putting them per rotation would
    -- mean thirteen copies inside aa/rotations/**, which tools/vendor_rotation.py
    -- regenerates wholesale and would silently delete on the next capture.
    --
    -- SUPPORT IS NOT UNIVERSAL and the panel says so out loud. The engine's own help
    -- text says only "if rotation supports it", which leaves the user to work out
    -- why a ticked box does nothing. AA.CombatModes:Supports() was measured by
    -- grepping the rotations, and fails OPEN -- an unrecognised spec is treated
    -- as supported, so nobody is ever wrongly told a working toggle is dead.
    local function modeIcon(fileID)
        return "|T" .. tostring(fileID) .. ":16:16:0:0|t "
    end
    local function supportNote(flag)
        local s
        pcall(function()
            s = AA.CombatModes and AA.CombatModes:Supports(flag)
        end)
        if s == false then
            return "\n\n|cffff6060Your current spec does not read this flag, so "
                .. "this toggle will do nothing until you switch to a spec that "
                .. "does.|r"
        elseif s == "pve" then
            return "\n\n|cffffcc00Read only by the engine's PvE party-healing "
                .. "path -- it has no effect in arena or battlegrounds.|r"
        end
        return ""
    end

    local burstBox = Theme:CreateCheckbox(content,
        modeIcon(448934) .. "- Burst mode (hold cooldowns open)")
    burstBox:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    burstBox:SetChecked(AA.Config and AA.Config:Get("modes.burst", false) and true or false)
    burstBox:OnChanged(function(checked)
        if AA.Config then AA.Config:Set("modes.burst", checked and true or false) end
    end)
    attachTip(burstBox, "Tells the rotation to spend its major damage cooldowns. "
        .. "In the engine this is a 7-second pulse meant for a human pressing a "
        .. "key before a kill attempt, so while this box is ticked it is re-armed "
        .. "continuously -- but only while you are IN COMBAT, because holding it "
        .. "open otherwise would dump cooldowns on the first thing you saw. Read "
        .. "by 13 damage specs (both DK, Havoc, Balance, Devastation, Marksman, "
        .. "Fire, Retribution, Elemental, Enhancement, Arms, Fury)."
        .. supportNote("burst"))
    y = y - 26

    local bloomBox = Theme:CreateCheckbox(content,
        modeIcon(423717) .. "- Bloom mode (force group healing)")
    bloomBox:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    bloomBox:SetChecked(AA.Config and AA.Config:Get("modes.bloom", false) and true or false)
    bloomBox:OnChanged(function(checked)
        if AA.Config then AA.Config:Set("modes.bloom", checked and true or false) end
    end)
    attachTip(bloomBox, "Forces the group-healing branch that normally waits for "
        .. "party average health to fall below 70%, so cooldowns land before the "
        .. "damage rather than after it. Like Burst this is a short pulse in the "
        .. "engine and is re-armed while ticked and in combat."
        .. supportNote("bloom"))
    y = y - 26

    local fleeBox = Theme:CreateCheckbox(content,
        modeIcon(102417) .. "- Flee mode (disengage and run)")
    fleeBox:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    fleeBox:SetChecked(AA.Config and AA.Config:Get("modes.flee", false) and true or false)
    fleeBox:OnChanged(function(checked)
        if AA.Config then AA.Config:Set("modes.flee", checked and true or false) end
    end)
    attachTip(fleeBox, "Switches the rotation to escape behaviour -- travel form "
        .. "and movement cooldowns like Dash, Stampeding Roar, Wild Charge and "
        .. "Fel Rush are freed up, and the offensive lines that would keep you "
        .. "planted are suppressed. Read by Havoc, Balance and Restoration Druid."
        .. supportNote("flee"))
    y = y - 26

    content = Theme:FlowOf(content):End(y)
    y = y - 18

    y = self:_buildResting(content, y)
    y = self:_buildConsumables(content, y)

    -- === PVP AND PVE: HIDDEN ON CLASSIC =================================
    --
    -- Owner 2026-09-23: "settings - combat, pvp can all be removed from classic,
    -- not needed! ... pve TTD can be removed".
    --
    -- HIDDEN, NOT DELETED. Retail draws precisely what it drew before -- the same
    -- controls, in the same order, writing the same keys -- and Classic never
    -- builds the frames at all. Every `y` advance is inside the gate with the
    -- widget it belongs to, so a hidden section leaves NO HOLE: on Classic the
    -- Auto Face divider below picks up from wherever the Combat section finished.
    --
    -- ONE GATE FOR BOTH because they hide together and for the same reason, and
    -- the divider between them is only wanted when both are drawn.
    --
    -- WHAT IS IN HERE AND WHY IT CANNOT APPLY TO 1.60 (since 2026-10-29 only
    -- Trust Teammates and the PvE block are still built here; the rest of this
    -- list moved to the Arena / Battlegrounds script panels -- see the note
    -- inside the gate):
    --   Trust Teammates / Arena Target Priority / Follow Team Callouts -- rated
    --     arena. There are no arenas in 1.60 and no arena1..arena5 unit tokens to
    --     prioritise.
    --   Healer: Move For Enemy LoS, Priest: Move For Psychic Scream, Healer: Play
    --     It From The Back, Healer: simple team-follow -- the arena healer
    --     positioning brain in aa/systems/bot_move.lua.
    --   Trinket on CC / Trinket at HP -- aa/systems/trinket_assist.lua is arena
    --     and battleground only, and the item it is drawn from (255616, Galactic
    --     Gladiator's Medallion) does not exist on a Classic client.
    --   PvE TTD Threshold and Priority Enemies -- both are vendored-engine
    --     targeting state. Classic rotations target through Classic.MayTarget in
    --     aa/classic/framework.lua and never read either one.
    if not isClassicFlavour() then
        y = y - 18

        local pvpHdr
        pvpHdr, content = Theme:FlowOf(content):Begin("pvp", "PvP", "gold", y)
        y = y - 24

        _, y = engineCheck(self, content, y, 8, "trust_teammate_targeting", "Trust Teammates",
            "Trust your teammates targeting and try to sync with them.")

        -- MOVED TO THE ARENA PvP SCRIPT PANEL (owner, 2026-10-29: "all pvp
        -- settings for movement / arena should be within the arena script").
        -- Arena Target Priority, Follow Team Callouts, Healer: Move For Enemy
        -- LoS, Priest: Move For Psychic Scream, Healer: Play It From The Back
        -- and Healer: simple team-follow are read only by arena code
        -- (ported/utils/score.lua's `if AA.arena` branch, arena_callout.lua,
        -- and aa/systems/bot_move.lua, which only aa/scripts/arena-pvp.lua ever
        -- switches on). The two trinket controls (trinket.enabled, trinket.hp)
        -- went to BOTH the Arena and the Battlegrounds panels, because
        -- trinket_assist.lua arms in both. SAME KEYS AND STORES as here, so
        -- saved values carry over.
        --
        -- Trust Teammates STAYS: score.lua reads it in the PvP branch of the
        -- enemy score, and the engine's scenario is "pvp" in a battleground and
        -- in the open world whenever an enemy player is about -- not only in
        -- arena.

        content = Theme:FlowOf(content):End(y)
        y = y - 18

        local pveHdr
        pveHdr, content = Theme:FlowOf(content):Begin("pve", "PvE", "gold", y)
        y = y - 24

        local ttd = Theme:CreateSlider(content, "PvE TTD Threshold", 1, 30, 1)
        ttd:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        ttd:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
        -- Value BEFORE handler: Theme's slider fires OnValueChanged from SetValue,
        -- so wiring the handler first would write config just to draw the page.
        local ttdCur = tonumber(LS and LS:Get("pve_ttd_threshold")) or 8
        ttd:SetValue(ttdCur)
        ttd:SetValueText(math.floor(ttdCur) .. " s")
        ttd:OnChanged(function(v)
            local s = math.floor(v + 0.5)
            ttd:SetValueText(s .. " s")
            -- Apply is free (a table write); the config write is coalesced because
            -- AA.Config:Set rewrites the whole profile file on every call.
            if LS then LS:Apply("pve_ttd_threshold", s) end
            Settings._ttdPending = s
            if not Settings._ttdSaveQueued then
                Settings._ttdSaveQueued = true
                C_Timer.After(0.5, function()
                    Settings._ttdSaveQueued = nil
                    if AA.EngineSettings and Settings._ttdPending then
                        AA.EngineSettings:Store("pve_ttd_threshold", Settings._ttdPending)
                    end
                end)
            end
        end)
        attachTip(ttd, "Switch to higher TTD targets when current target TTD is below this value.")
        -- Only write when it actually differs: Theme's slider fires OnValueChanged
        -- from SetValue, so an unconditional re-sync would queue a profile write
        -- every time the page is shown.
        self._aaSync[#self._aaSync + 1] = function()
            local want = tonumber(LS and LS:Get("pve_ttd_threshold")) or 8
            if math.floor(ttd:GetValue() + 0.5) ~= math.floor(want + 0.5) then
                ttd:SetValue(want)
            end
        end
        y = y - 46

        -- === PRIORITY ENEMIES: DEFERRED, AND SAID SO =========================
        --
        -- priority_enemies is a LIST, not a scalar. aa/helpers/auto-target.lua:56
        -- reads it with AA.GetList("priority_enemies"), which goes through
        -- AA.settings.global_lists and its own profile/cache layer
        -- (aa/interface/gui/list.lua:3324) -- nothing like the flat AA.saved
        -- write the rest of this page does. A list editor is being ported
        -- separately, so this is READ-ONLY here rather than a half-built one.
        local peLbl = content:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(peLbl, 11, "text_secondary")
        peLbl:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        peLbl:SetText("Priority Enemies")
        y = y - 18

        local peNote = content:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(peNote, 10, "text_dim")
        peNote:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        peNote:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y)
        peNote:SetJustifyH("LEFT")
        peNote:SetWordWrap(true)
        peNote:SetSpacing(2)
        self._aaSync[#self._aaSync + 1] = function()
            local n
            if AA.Engine and type(AA.Engine.GetList) == "function" then
                pcall(function()
                    local t = AA.Engine.GetList("priority_enemies")
                    if type(t) == "table" then
                        n = 0
                        for _k in pairs(t) do n = n + 1 end
                    end
                end)
            end
            peNote:SetText("Read-only here. This one is a LIST, not a toggle, and the "
                .. "list editor is not ported yet -- edit it in the engine's own Targeting "
                .. "tab for now. "
                .. (n and ("Currently " .. n .. " entries.")
                      or "Count unavailable until the engine is loaded."))
        end
        y = y - 58
        content = Theme:FlowOf(content):End(y)
    end

    y = y - 18

    y = self:_buildAvoidance(content, y)

    -- PvP-flagged enemy players (WoW: Forever only; its own function: this one is
    -- near PUC-Lua's local cap).
    if isClassicFlavour() then y = self:_buildFlaggedPlayers(content, y) end

    -- AUTO FACE STAYS ON CLASSIC. Owner 2026-09-23 asked "auto face is the same
    -- as targetting ?" -- it is not, and it is not inert here either.
    --
    -- MEASURED on the owner's classic_beta client (1.60.1.69913, 2026-09-23,
    -- read-only probe): AA.Flavour:Get()=="classic_beta", AA.Facing is a live
    -- table, AA.EngineSettings:EngineReady()==true, :Saved() is a table and
    -- :Get("auto_face_enabled")==true.
    --
    -- auto_face_enabled is the MASTER for aa/systems/facing.lua -- see
    -- masterAutoFace() there, which reads it out of AA.EngineSettings:Saved() at
    -- call time. facing.lua is loaded unconditionally (aa/core/load_engine.lua
    -- :1162) and turns you toward whatever is attacking you in PvE on every
    -- flavour, so switching the master off on Classic really does switch that off.
    -- That is exactly the linkage the "Auto Face - Attackers (PvE)" box below
    -- documents, and hiding this group would take the only control over it away.
    --
    -- The other two (auto_face_end_enabled, auto_face_back_enabled) are read only
    -- by the vendored engine's aa/ported/utils/Spell.lua, which Classic rotations
    -- do not cast through -- they face via Classic.Face / Classic.ShouldFace in
    -- aa/classic/framework.lua. They are kept anyway rather than split off: they
    -- are three switches answering one question, and I have not MEASURED them
    -- doing nothing on this client, only reasoned about it from the call sites.
    --
    -- UNDER TARGETING (owner, 2026-11-07): this block is ATTACHED to the
    -- Targeting section (headless; it folds with it and is shown right below
    -- it). Its "Auto Face" label is a plain sub-heading now, not a collapsible
    -- header, so it is drawn in the primary text colour rather than gold.
    _, content = Theme:FlowOf(content):Begin("autoface", nil, nil, y, { attach = "targeting" })
    local afHdr = Theme:SectionHeader(content, "Auto Face", "text_primary")
    afHdr:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y)
    y = y - 22

    -- CARRIED ACROSS VERBATIM from locale.lua's auto_face_note. This caveat is
    -- the whole meaning of the three toggles below -- they do not MAKE the bot
    -- face anything, they only let you switch off facing a rotation author
    -- already asked for. Dropping it would leave three switches that look like
    -- they turn auto-facing on.
    local afNote = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(afNote, 10, "text_dim")
    afNote:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    afNote:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y)
    afNote:SetJustifyH("LEFT")
    afNote:SetWordWrap(true)
    afNote:SetSpacing(2)
    afNote:SetText("This only works when the author has enabled auto-facing for "
        .. "certain abilities. These toggles can disable author-driven facing "
        .. "behavior.")
    y = y - 34

    local FACE = {
        { "auto_face_enabled", "Auto Face",
          "Automatically face targets when casting spells." },
        { "auto_face_end_enabled", "Auto Face - End of Cast",
          "Automatically keep facing the target at the end of spell casts." },
        { "auto_face_back_enabled", "Face Back After Cast",
          "Face back to your original facing after a forced face cast.\n"
          .. "Use with caution: repeated turn-back behavior can create detectable movement patterns." },
    }
    for i = 1, #FACE do
        _, y = engineCheck(self, content, y, 8, FACE[i][1], FACE[i][2], FACE[i][3])
    end

    -- === AA'S OWN FACING, WHICH HAD NO CONTROL AT ALL =====================
    --
    -- aa/systems/facing.lua turns us toward whatever is attacking us in PvE. It
    -- shipped enabled-by-default and, until 2026-08-28, was reachable from
    -- nowhere in this UI -- a grep of aa/ui/ for "facing." returned nothing.
    -- A customer reported their rotation's auto-face toggle being ignored; the
    -- engine path above was innocent (Spell.lua ANDs the master with the
    -- rotation's own option) and THIS was the system still turning them, with
    -- no way to see it or switch it off.
    --
    -- It is an AA.Config value, not an engine var, so it uses the plain
    -- checkbox idiom rather than engineCheck -- and it therefore works with no
    -- engine loaded, unlike the three above.
    --
    -- Placed in this group deliberately: to a user there is one question here,
    -- "does the bot turn my character", and splitting its answer across two
    -- pages is how it stayed invisible for so long.
    local faceBox = Theme:CreateCheckbox(content, "Auto Face - Attackers (PvE)")
    faceBox:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    faceBox:SetChecked(AA.Config:Get("facing.enabled", true) and true or false)
    faceBox:OnChanged(function(on)
        AA.Config:Set("facing.enabled", on and true or false)
    end)
    self._faceBox = faceBox
    y = y - 24

    local faceNote = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(faceNote, 10, "text_dim")
    faceNote:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
    faceNote:SetPoint("TOPRIGHT", content, "TOPRIGHT", -6, y)
    faceNote:SetJustifyH("LEFT")
    faceNote:SetWordWrap(true)
    faceNote:SetSpacing(2)
    faceNote:SetText("Turns you toward whatever is attacking you in PvE, "
        .. "separately from casting. Auto Face above is the master: with it "
        .. "off, this does nothing either. Neither one disarms movement -- the "
        .. "bot still turns to travel and to hold position in arena.")
    y = y - 46

    -- One facing owner (aa/systems/face_owner.lua, owner 2026-10-15: "enemy
    -- facing & movement fighting over camera angle"). Plain AA.Config values.
    --
    -- CLASSIC ONLY ON SCREEN (owner, 2026-10-29: "loads of stuff on the retail
    -- UI is for forever"). face_owner.lua:readPlayerSteering returns false
    -- unless AA.IsClassicFlavour() says classic, so on retail this box moved
    -- nothing. Hidden, not deleted: same key, same default.
    -- The "Let me steer with the right mouse button" box was retired 2026-11-07:
    -- facing.yield_to_mouse is permanently ON (face_owner.lua falls back to true).

    local keysBox = Theme:CreateCheckbox(content, "Turn with keys (A/D) instead of setting facing")
    keysBox:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    keysBox:SetChecked(AA.Config:Get("facing.turn_keys", false) == true)
    keysBox:OnChanged(function(on) AA.Config:Set("facing.turn_keys", on and true or false) end)
    attachTip(keysBox, "When the bot turns you toward an attacker, hold the turn keys "
        .. "instead of turning the character directly. Key turns swing the camera with "
        .. "the character. Off is smoother.")
    self:_onRefresh(function()
        keysBox:SetChecked(AA.Config:Get("facing.turn_keys", false) == true)
    end)
    y = y - 26

    content = Theme:FlowOf(content):End(y)
    self:_syncEngine()
    return -y + 12
end

-- === TOWN STOP (owner, 2026-10-15: "As soon as entering a town / city, check
-- if we require a resupply of food, ammo, or repair") =======================
-- Part of Vendoring: aa/systems/town_stop.lua uses the Vendoring thresholds
-- above it (AA.VendorCfg, buy.*) and has only these two keys of its own.
-- Its own builder: _buildInventory is long. Returns the new y.
function Settings:_buildTownStop(content, y)
    local en = Theme:CreateCheckbox(content, "Resupply when entering a town")
    en:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    en:SetChecked(AA.Config:Get("town.enabled", true) ~= false)
    en:OnChanged(function(on) AA.Config:Set("town.enabled", on and true or false) end)
    attachTip(en, "While questing, on reaching a town or city (out of combat), check "
        .. "gear, bags, food, drink and ammo against the settings above. If anything "
        .. "is needed, walk to a merchant in that town to repair, sell and buy, then "
        .. "carry on with the quest. It never leaves the town to do it.")
    self:_onRefresh(function() en:SetChecked(AA.Config:Get("town.enabled", true) ~= false) end)
    y = y - 26

    -- WoW: Forever only (aa/systems/class_trainer_stop.lua).
    local ct = Theme:CreateCheckbox(content, "Learn new class spells at the class trainer")
    ct:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    ct:SetChecked(AA.Config:Get("trainer.auto_trip", true) ~= false)
    ct:OnChanged(function(on) AA.Config:Set("trainer.auto_trip", on and true or false) end)
    attachTip(ct, "While questing, when your level allows class spells you have not learned "
        .. "and you can pay for one, walk to the nearest class trainer, learn what you can "
        .. "afford (never below the vendor reserve), and carry on. WoW: Forever only.")
    self:_onRefresh(function() ct:SetChecked(AA.Config:Get("trainer.auto_trip", true) ~= false) end)
    y = y - 26

    local s = Theme:CreateSlider(content, "Town stop: walk at most", 50, 300, 10)
    s:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
    s:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
    local function yd(n) return math.floor(n + 0.5) .. " yd" end
    local cur = tonumber(AA.Config:Get("town.reach", 150)) or 150
    s:SetValue(cur)
    s:SetValueText(yd(cur))
    s:OnChanged(function(v)
        local n = math.floor(v / 10 + 0.5) * 10
        s:SetValueText(yd(n))
        AA.Config:Set("town.reach", n)
    end)
    attachTip(s, "Only merchants this close are used for a town stop.")
    self:_onRefresh(function() s:SetValue(tonumber(AA.Config:Get("town.reach", 150)) or 150) end)
    y = y - 46
    return y
end

-- Inventory: looting, Vendoring (sell, repair, restock -- the one home for all of
-- it), destroying and bags. Its own page rather than part of Combat.
function Settings:_buildInventory(content)
    self._aaSync = self._aaSync or {}
    self._aaBanners = self._aaBanners or {}
    local y = -6

    local _
    _, y = engineBanner(self, content, y)

    -- === LOOTING =========================================================
    --
    -- Owner request, 2026-08-10; reworked 2026-11-30. OUR switch only
    -- (inventory.auto_loot): OFF = the bot never walks to or opens a corpse,
    -- whatever script runs. Blizzard's own Auto Loot (autoLootDefault) is the
    -- player's and the bot never writes it. See AA.Looting:AutoLootEnabled.
    local lootHdr
    lootHdr, content = Theme:FlowOf(content):Begin("looting", "Looting", "gold", y)
    y = y - 24

    local autoLootBox = Theme:CreateCheckbox(content, "Auto loot")
    autoLootBox:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    autoLootBox:SetChecked(AA.Looting and AA.Looting:AutoLootEnabled() or false)
    autoLootBox:OnChanged(function(on)
        if AA.Looting then AA.Looting:SetAutoLoot(on) end
    end)
    y = y - 26

    local autoLootNote = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(autoLootNote, 10, "text_dim")
    autoLootNote:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
    autoLootNote:SetPoint("RIGHT", content, "RIGHT", -8, 0)
    autoLootNote:SetJustifyH("LEFT")
    autoLootNote:SetText("When off, the bot never goes to a corpse to loot it. WoW's own Auto Loot setting is left alone.")
    y = y - 40
    content = Theme:FlowOf(content):End(y)

    -- === VENDORING =======================================================
    --
    -- Owner, 2026-10-15: "Consolidate vendoring settings (Settings -> Inventory
    -- & Questing -> Settings do not match, nor does it make sense.)" Everything
    -- about a trip to a merchant is HERE and nowhere else: when to go, what to
    -- sell, when to repair, what to restock. The Questing page used to carry its
    -- own copies under quest.engine.*; they are one set now, read by every
    -- consumer through AA.VendorCfg (aa/systems/vendor_cfg.lua), which also
    -- carries the user's old values across. Questing points here.
    local vHdr
    vHdr, content = Theme:FlowOf(content):Begin("vendoring", "Vendoring", "gold", y)
    y = y - 24
    if AA.VendorCfg then pcall(function() AA.VendorCfg:Migrate() end) end
    local function vget(name, dflt)
        if AA.VendorCfg then return AA.VendorCfg:Get(name) end
        return dflt
    end
    local function vset(name, v)
        if AA.VendorCfg then AA.VendorCfg:Set(name, v) end
    end

    -- A checkbox on a vendoring key: kind "vc" is an AA.VendorCfg name, "cfg" a
    -- plain AA.Config path.
    local function vendCheck(kind, name, dflt, label, tipText, indent)
        local function read()
            if kind == "vc" then return vget(name, dflt) and true or false end
            return AA.Config:Get(name, dflt) and true or false
        end
        local cb = Theme:CreateCheckbox(content, label)
        cb:SetPoint("TOPLEFT", content, "TOPLEFT", indent or 8, y)
        cb:SetChecked(read())
        cb:OnChanged(function(on)
            if kind == "vc" then vset(name, on and true or false)
            else AA.Config:Set(name, on and true or false); AA.Config:Save() end
        end)
        attachTip(cb, tipText)
        self:_onRefresh(function() cb:SetChecked(read()) end)
        y = y - 26
        return cb
    end

    -- A typed number, committed on Enter or focus loss (never per keystroke:
    -- clamping mid-type rewrites "12" to "1"). HookScript, NOT SetScript --
    -- Theme:CreateInput owns the focus handlers for its border highlight.
    local function vendNumber(label, read, write, lo, hi, tipText)
        local lbl = content:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(lbl, 11, "text_secondary")
        lbl:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
        lbl:SetText(label)
        y = y - 20
        local box = Theme:CreateInput(content, 70, 24)
        box:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
        box:SetNumeric(true)
        box:SetMaxLetters(4)
        box:SetText(tostring(read()))
        local function commit(b)
            local n = tonumber(b:GetText())
            if not n then n = read() end
            n = math.floor(n + 0.5)
            if n < lo then n = lo end
            if n > hi then n = hi end
            b:SetText(tostring(n))
            write(n)
            b:ClearFocus()
        end
        box:HookScript("OnEnterPressed", commit)
        box:HookScript("OnEditFocusLost", commit)
        box:HookScript("OnEscapePressed", function(b)
            b:SetText(tostring(read()))
            b:ClearFocus()
        end)
        attachTip(box, tipText)
        self._aaSync[#self._aaSync + 1] = function()
            if box:HasFocus() then return end
            local want = tostring(read())
            if box:GetText() ~= want then box:SetText(want) end
        end
        self:_onRefresh(function()
            if not box:HasFocus() then box:SetText(tostring(read())) end
        end)
        y = y - 30
        return box
    end

    -- The number of bag slots is the character's ACTUAL total, read live (a
    -- fresh character has ~20, this one measured 105). 40 is the fallback ONLY
    -- when the count is unreadable; a too-low ceiling merely limits the box, a
    -- too-high one would let the user set a threshold their bags can never meet.
    local maxSlots = (AA.Looting and AA.Looting:TotalBagSlots()) or 40

    -- HEARTH TO THE VENDOR (owner, 2026-11-08: "near the top"), read by
    -- aa/systems/vendor_hearth.lua through QuestEngine:_vendorHearth. Off by
    -- default; WoW: Forever only. In a do-block: this file is near the local cap.
    if isClassicFlavour() then
        do
            vendCheck("cfg", "inventory.vendor_hearth", false, "Use Hearthstone for vendor trips",
                "When the bot is about to walk to a vendor to sell, repair or restock and the "
                .. "walk is long, it uses the Hearthstone first and shops near where it is bound "
                .. "instead -- but only when a vendor there is clearly closer, the stone is ready, "
                .. "and the bind point is on this continent. If anything cannot be read, it walks. "
                .. "A cast that is interrupted is tried at most twice more, then it walks. "
                .. "WoW: Forever only.\n\nOff = always walk, as before.")
            vendNumber("Only when the walk is longer than this many yards  (100 - 3000)",
                function()
                    local VH = AA.VendorHearth
                    local v = AA.Config:Get("inventory.vendor_hearth_min_yd", 400)
                    return VH and VH.MinYd(v) or (tonumber(v) or 400)
                end,
                function(n) AA.Config:Set("inventory.vendor_hearth_min_yd", n); AA.Config:Save() end,
                100, 3000,
                "A walk to the nearest vendor at or under this distance is always walked, so a "
                .. "Hearthstone is never spent on a short trip.")
            y = y - 6
        end
    end

    vendCheck("vc", "sell_trip", true, "Go to a vendor when bags are nearly full",
        "When the bags are down to the number of free slots below, the bot stops "
        .. "what it is doing, walks to the nearest vendor and sells there, then goes "
        .. "back to it.\n\nSelling itself needs Enable Auto Sell, below. With that "
        .. "off the trip is skipped, because nothing would be sold.")
    vendNumber(("Bags count as full at this many free slots  (1 - %d)"):format(maxSlots),
        function() return math.floor(tonumber(vget("free_slots", 2)) or 2) end,
        function(n) vset("free_slots", n) end, 1, maxSlots,
        "Free bag slots at or below which the bags count as full. 2 is a good "
        .. "number: at 0 the corpse that filled the last slot can no longer be "
        .. "looted, and a quest item it carried is lost until the mob respawns.")

    y = y - 6

    -- === AUTO SELL =======================================================
    --
    -- Owner, 2026-08-05: "'Auto Sell' toggle on off ... id also like to have a
    -- filter for rarity? Grey, Green, Blue, Purple etc etc".
    --
    -- The decision itself is AA.Selling's (aa/systems/selling.lua), which is
    -- Baneto's blacklist predicate -- these boxes only write the config keys it
    -- reads. Nothing here decides what is sellable.
    local autoSell = Theme:CreateCheckbox(content, "Enable Auto Sell")
    autoSell:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    autoSell:SetChecked(AA.Config:Get("inventory.auto_sell", (AA.Selling and AA.Selling.AutoSellDefault and AA.Selling.AutoSellDefault() or false)) and true or false)
    attachTip(autoSell, "Sells items from the qualities ticked below whenever the bot is at a "
        .. "vendor. Off by default, because selling cannot be undone.")
    y = y - 26

    y = y - 8

    local qualLabel = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(qualLabel, 11, "text_secondary")
    qualLabel:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    qualLabel:SetText("Sell these qualities")
    y = y - 22

    -- Colours are the client's own quality colours, so the row reads at a
    -- glance as the thing it filters rather than as five identical checkboxes.
    -- The key order is the quality order, 0 to 4.
    local QUALITIES = {
        { "sell_poor",     "Poor (grey)",       true,  0.62, 0.62, 0.62 },
        { "sell_common",   "Common (white)",    false, 1.00, 1.00, 1.00 },
        { "sell_uncommon", "Uncommon (green)",  false, 0.12, 1.00, 0.00 },
        { "sell_rare",     "Rare (blue)",       false, 0.00, 0.44, 0.87 },
        { "sell_epic",     "Epic (purple)",     false, 0.64, 0.21, 0.93 },
    }

    local qualBoxes = {}
    for i = 1, #QUALITIES do
        local key, label, default, r, g, b = QUALITIES[i][1], QUALITIES[i][2],
            QUALITIES[i][3], QUALITIES[i][4], QUALITIES[i][5], QUALITIES[i][6]
        local box = Theme:CreateCheckbox(content, label)
        box:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
        box:SetChecked(AA.Config:Get("inventory." .. key, default) and true or false)
        box:OnChanged(function(on)
            AA.Config:Set("inventory." .. key, on and true or false)
            AA.Config:Save()
        end)
        -- _label is the factory's own FontString (theme.lua:558). Recolouring it
        -- here means Disable() will overwrite it with text_dim and Enable() will
        -- restore text_primary, not this colour -- so the gate below re-applies
        -- it rather than relying on Enable().
        box._aaColor = { r, g, b }
        qualBoxes[#qualBoxes + 1] = box
        y = y - 22
    end

    -- WHITE VENDOR TRASH (owner, 2026-10-20: sell whites too "but NOT quest
    -- items!"). The rule is AA.Selling:_whiteTrash; these only write its keys.
    -- Gated with the quality boxes (no _aaColor: Enable() restores them).
    y = y - 4
    qualBoxes[#qualBoxes + 1] = vendCheck("cfg", "inventory.sell_white_trash", true,
        "Sell white vendor trash",
        "Sells white items that are plain vendor trash: weapons and armour your class "
        .. "cannot use or that are no better than what you wear, and white meat and "
        .. "leather.\n\nNever sold: quest items (or anything a quest in your log names), "
        .. "the Hearthstone, profession tools, totems, food, drink, potions, bandages, "
        .. "ammo, bags, reagents, recipes, soulbound gear, upgrades, and anything on the "
        .. "Never Sell, Mail Items or Notable Loot lists. If something cannot be read, "
        .. "it is kept.\n\n'Common (white)' above sells EVERY white instead.", 24)
    qualBoxes[#qualBoxes + 1] = vendCheck("cfg", "inventory.sell_white_trade", false,
        "Sell white trade goods (cloth, meat, leather)",
        "Off: white cloth is kept (First Aid uses it); meat and leather still go with "
        .. "the vendor trash.\nOn: cloth sells too.\n\nOre, herbs and other profession "
        .. "materials are never sold by this.", 40)

    -- Greyed out when Auto Sell is off: the filter has no meaning then, and a
    -- live-looking control that changes nothing is the same defect as the inert
    -- Draws page in 2.96.0, just arrived from the other direction.
    local function syncQualityGate()
        local on = autoSell:GetChecked() and true or false
        for i = 1, #qualBoxes do
            local box = qualBoxes[i]
            if on then
                box:Enable()
                local col = box._aaColor
                if col and box._label then
                    box._label:SetTextColor(col[1], col[2], col[3])
                end
            else
                box:Disable()
            end
        end
    end

    autoSell:OnChanged(function(on)
        AA.Config:Set("inventory.auto_sell", on and true or false)
        AA.Config:Save()
        syncQualityGate()
    end)
    syncQualityGate()

    -- NOTES REMOVED (owner, 2026-08-05: "we dont need notes"). The rules the
    -- note used to state are unchanged and still enforced in
    -- aa/systems/selling.lua:_keep -- legendary and above, quest items, locked
    -- items and anything with no vendor value are all refused there. Nothing
    -- about the behaviour moved; only the text describing it is gone.
    --
    -- AA.Selling:Report() still previews what would be sold without selling it.
    y = y - 14

    -- === REGEN PROTECTION (owner, 2026-09-30) ============================
    -- "never sell health regen (unless item added to always sell), never sell
    -- mana regen (unless item added to always sell)". Enforced in
    -- aa/systems/selling.lua:_keep, BELOW the Always Sell check. Defaults ON,
    -- matching selling.lua's DEFAULTS.
    local hpRegen = Theme:CreateCheckbox(content, "Never sell health regen (food, bandages, potions)")
    hpRegen:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    hpRegen:SetChecked(AA.Config:Get("inventory.never_sell_health_regen", true) and true or false)
    hpRegen:OnChanged(function(on) AA.Config:Set("inventory.never_sell_health_regen", on and true or false) end)
    attachTip(hpRegen, "Keeps food, bandages, healing potions and healthstones out of "
        .. "auto-sell. Anything you add to Always Sell below still sells.")
    self:_onRefresh(function() hpRegen:SetChecked(
        AA.Config:Get("inventory.never_sell_health_regen", true) and true or false) end)
    y = y - 26
    local mpRegen = Theme:CreateCheckbox(content, "Never sell mana regen (drink, mana potions)")
    mpRegen:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    mpRegen:SetChecked(AA.Config:Get("inventory.never_sell_mana_regen", true) and true or false)
    mpRegen:OnChanged(function(on) AA.Config:Set("inventory.never_sell_mana_regen", on and true or false) end)
    attachTip(mpRegen, "Keeps drinks and mana potions out of auto-sell. Anything you "
        .. "add to Always Sell below still sells.")
    self:_onRefresh(function() mpRegen:SetChecked(
        AA.Config:Get("inventory.never_sell_mana_regen", true) and true or false) end)
    y = y - 30

    -- === REPAIR ==========================================================
    --
    -- ONE switch and ONE percentage for the whole bot: the quest engine's trip
    -- to a repairer, the repair done at any merchant it opens, and the engine
    -- engine's own mount-repair (AA.VendorCfg:Set hands the pair to it). They
    -- used to be two switches with two defaults (off / 50 here, on / 35 on the
    -- Questing page). Stored 0-100: the engine divides by 100 itself.
    vendCheck("vc", "repair", true, "Repair gear at vendors",
        "Repairs your gear at a vendor that can, and lets the bot make a trip to "
        .. "a repairer when your most-worn item is below the percentage below (or "
        .. "any item is broken). The same switch covers every script that visits "
        .. "vendors.\n\nIf the durability cannot be read at all, no trip is made.")
    vendNumber("Repair when any worn item is at or below this %  (1 - 99)",
        function() return math.floor((tonumber(vget("repair_pct", 35)) or 35) + 0.5) end,
        function(n) vset("repair_pct", n) end, 1, 99,
        "Repair when the LOWEST durability of any worn item drops below this "
        .. "percentage -- one badly worn item is enough. An item that is completely "
        .. "broken (0%) always sends the bot to repair before it fights on. 35 suits "
        .. "levelling: the trip costs real minutes. Raise it if you would rather keep "
        .. "gear topped up.")

    -- === RESTOCK =========================================================
    --
    -- buy.* keys, read by aa/systems/buying.lua (which decides what to buy and
    -- whether a trip is worth it). Counts are ITEMS, not stacks. They moved here
    -- from the Questing page; the keys did not change, so nothing to migrate.
    -- An amount you never set is the suggestion for your class
    -- (AA.VendorCfg:Keep): a rogue is not sent for drink or arrows.
    -- Classic-only (owner, 2026-10-18): the whole restock block, and the town
    -- stop below, are absent on retail. aa/systems/buying.lua and town_stop.lua
    -- gate the behaviour the same way, so a stale saved value does nothing.
    if isClassicFlavour() then
    vendCheck("cfg", "buy.enabled", true, "Restock food, drink and ammo at vendors",
        "Buys food, drink and ammo at a vendor, up to the amounts below, and "
        .. "makes a trip to one when you run short. Off buys nothing.")
    local function classWord()
        local VC = AA.VendorCfg
        local nm = VC and VC.ClassName and VC:ClassName()
        return nm or "your class"
    end
    local function suggestion(key)
        local VC = AA.VendorCfg
        return VC and VC.SuggestedKeep and VC:SuggestedKeep(key)
    end
    local function keepOf(key, dflt)
        local VC = AA.VendorCfg
        local v = VC and VC.Keep and VC:Keep(key)
        return math.floor(tonumber(v) or dflt)
    end
    local function buyNum(label, key, dflt, hi, tipText)
        local sug = suggestion(key)
        local tail = sug and ("\n\nSuggested for " .. classWord() .. ": " .. sug
            .. ". An amount you have not set yourself uses the suggestion.") or ""
        vendNumber(label,
            function() return keepOf(key, dflt) end,
            function(n)
                -- Only a real change is stored, so leaving the box does not turn
                -- the suggestion into a saved choice.
                if n == keepOf(key, dflt) then return end
                AA.Config:Set("buy." .. key, n); AA.Config:Save()
            end, 0, hi, tipText .. tail)
    end
    buyNum("Food to keep  (0 - 80)", "foodKeep", 20, 80,
        "How many pieces of food to keep in the bags (items, not stacks). Below "
        .. "this the bot restocks at a vendor that sells it. 0 never buys food.")
    buyNum("Drink to keep  (0 - 80)", "drinkKeep", 20, 80,
        "How many drinks to keep in the bags (items, not stacks). Counted apart "
        .. "from food on Classic Beta; on other clients food and drink are counted "
        .. "together against Food and this does nothing. Classes without mana "
        .. "(Warrior, Rogue) have no use for drink.")
    -- Which food and drink to buy, and how much of the purse it may take
    -- (2026-11-09, aa/systems/buying.lua Buying._bestFood). buy.foodQuality
    -- "best" (default) | "cheapest"; buy.budgetPct 5-100, default 30.
    do
        local qLbl = content:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(qLbl, 11, "text_secondary")
        qLbl:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
        qLbl:SetText("Food and drink to buy")
        y = y - 20
        local qDD = Theme:CreateDropdown(content, 200, 20)
        qDD:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
        qDD:SetOptions({
            { key = "best",     text = "Best I can use and afford" },
            { key = "cheapest", text = "Cheapest" },
        })
        local function qRead()
            return AA.Config:Get("buy.foodQuality", "best") == "cheapest" and "cheapest" or "best"
        end
        qDD:SetValue(qRead())
        qDD:SetOnChange(function(key)
            AA.Config:Set("buy.foodQuality", key == "cheapest" and "cheapest" or "best")
            AA.Config:Save()
        end)
        attachTip(qDD, "Best: the food and drink that restore the most and that your level "
            .. "can use, within the budget below; it steps down a tier when that would cost "
            .. "too much. Cheapest: always the cheapest, as before.")
        self:_onRefresh(function() qDD:SetValue(qRead()) end)
        y = y - 30

        local function pRead()
            local n = tonumber(AA.Config:Get("buy.budgetPct", 30)) or 30
            n = math.floor(n / 5 + 0.5) * 5
            if n < 5 then n = 5 elseif n > 100 then n = 100 end
            return n
        end
        local pSl = Theme:CreateSlider(content, "Food and drink budget (% of money above the reserve)", 5, 100, 5)
        pSl:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
        pSl:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
        -- Value first, handler second: the slider fires OnValueChanged from
        -- SetValue, and drawing the page must not write the profile.
        pSl:SetValue(pRead())
        pSl:SetValueText(pRead() .. "%")
        pSl:OnChanged(function(val)
            local n = math.floor(val / 5 + 0.5) * 5
            pSl:SetValueText(n .. "%")
            if n == pRead() then return end
            AA.Config:Set("buy.budgetPct", n); AA.Config:Save()
        end)
        attachTip(pSl, "At most this share of your money (above the reserve) goes on one food "
            .. "and drink restock. If even the cheapest food is over budget, the cheapest is "
            .. "still bought.")
        self:_onRefresh(function() pSl:SetValue(pRead()) end)
        y = y - 46
    end
    buyNum("Ammo to keep  (0 - 2000)", "ammoKeep", 500, 2000,
        "How many arrows or bullets to keep, matched to the ammo you have "
        .. "equipped, so a bow user is never sent to a bullet vendor. With no "
        .. "ranged weapon equipped this does nothing. Only Hunters use ammo.")
    vendNumber("Ammo trip at  (% of keep, 0 - 100)",
        function() return math.floor(tonumber(AA.Config:Get("buy.ammoLowPct", 10)) or 10) end,
        function(n)
            if n == math.floor(tonumber(AA.Config:Get("buy.ammoLowPct", 10)) or 10) then return end
            AA.Config:Set("buy.ammoLowPct", n); AA.Config:Save()
        end, 0, 100,
        "The bot only makes a dedicated trip to a vendor for ammo once it is down "
        .. "to this share of the amount above (default 10, so 50 of 500). Once at "
        .. "a vendor anyway it still tops up to the full amount. 100 sends it as "
        .. "soon as it is one short.")
    -- A visible line whenever an amount differs from the class suggestion, so a
    -- profile with an old saved value is told, not left to find a tooltip.
    local diffLine = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(diffLine, 11, "text_secondary")
    diffLine:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
    diffLine:SetWidth(430)
    diffLine:SetJustifyH("LEFT")
    local function diffText()
        local out = {}
        for _, e in ipairs({ { "Food", "foodKeep", 20 }, { "Drink", "drinkKeep", 20 },
                             { "Ammo", "ammoKeep", 500 } }) do
            local sug = suggestion(e[2])
            local have = keepOf(e[2], e[3])
            if sug and have ~= sug then
                out[#out + 1] = ("%s %d -- suggested for %s: %d"):format(e[1], have, classWord(), sug)
            end
        end
        return table.concat(out, "   ")
    end
    diffLine:SetText(diffText())
    self._aaSync[#self._aaSync + 1] = function()
        local want = diffText()
        if diffLine:GetText() ~= want then diffLine:SetText(want) end
    end
    self:_onRefresh(function() diffLine:SetText(diffText()) end)
    y = y - 18
    local sugBtn = Theme:CreateButton(content, "Set Food / Drink / Ammo to my class suggestion", 300, 22)
    sugBtn:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
    local sugMsg = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(sugMsg, 11, "text_secondary")
    sugMsg:SetPoint("LEFT", sugBtn, "RIGHT", 10, 0)
    sugBtn:SetScript("OnClick", function()
        if not (AA.VendorCfg and AA.VendorCfg.UseSuggested) then return end
        local okU, tok = pcall(function() return AA.VendorCfg:UseSuggested() end)
        if okU and tok then
            sugMsg:SetText("Set for " .. classWord())
            if AA.Log then AA.Log:Info("Settings", "vendoring: food/drink/ammo set to the %s suggestion", tostring(tok)) end
        else
            sugMsg:SetText("Class not readable yet - try again in a moment")
        end
    end)
    attachTip(sugBtn, "Sets Food, Drink and Ammo to keep to what suits your class "
        .. "(no drink for a Warrior or Rogue, ammo only for a Hunter), replacing "
        .. "any amount you set. The boxes above update at once.")
    y = y - 32

    y = self:_buildTownStop(content, y)
    end
    content = Theme:FlowOf(content):End(y)

    y = y - 8

    -- === THE TWO OVERRIDE LISTS ==========================================
    --
    -- Owner, 2026-08-05: "so they can never auto sell purples, but we can say a
    -- specific purple should always sell". Never Sell first, because it is the
    -- one that wins -- the page reads in the same order the predicate does
    -- (aa/systems/selling.lua:_keep).
    y = sellListBlock(self, content, y, "never", "Never Sell")
    y = sellListBlock(self, content, y, "always", "Always Sell")

    y = y - 14

    -- === AUTO DESTROY ====================================================
    --
    -- Owner, 2026-09-20: "can we add a destroy list, similar to always sell,
    -- never sell, and then we have enable auto sell, and enable auto destroy,
    -- destroy will again be based on free bag slots".
    --
    -- The decision is AA.Destroying's (aa/systems/destroying.lua); these
    -- controls only write the config keys it reads.
    --
    -- THE LIST IS THE WHOLE PREDICATE. Asked directly what else should block a
    -- destroy, the owner said "we should only destroy what is in the destroy
    -- list..." -- so unlike the sell side there is no quality filter here, and
    -- none is missing. The list below is the entire safety model.
    --
    -- Placed AFTER the sell lists so the page reads in order of consequence:
    -- the reversible thing first, the irreversible one last.
    --
    -- ONE SECTION (owner, 2026-11-07): "Destroy" is a collapsible section that
    -- holds Enable Auto Destroy, its slot threshold AND the Destroy list (which
    -- no longer draws a header of its own -- sellListBlock's `bare` argument).
    local _dh
    _dh, content = Theme:FlowOf(content):Begin("destroy", "Destroy", "gold", y)
    y = y - 24
    local autoDestroy = Theme:CreateCheckbox(content, "Enable Auto Destroy")
    autoDestroy:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    autoDestroy:SetChecked(AA.Config:Get("inventory.auto_destroy", false) and true or false)
    y = y - 26

    local destroyLabel = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(destroyLabel, 11, "text_secondary")
    destroyLabel:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    destroyLabel:SetText(("Destroy when this many bag slots are free  (1 - %d)"):format(maxSlots))
    y = y - 20

    -- Same typed-number widget as the sell threshold above, same commit rules:
    -- ENTER or focus loss, never per keystroke (clamping mid-type rewrites
    -- "12" to "1" the moment the 1 is typed).
    local destroyBox = Theme:CreateInput(content, 70, 24)
    destroyBox:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    destroyBox:SetNumeric(true)
    destroyBox:SetMaxLetters(4)
    destroyBox:SetText(tostring(tonumber(AA.Config:Get("inventory.destroy_free_slots", 2)) or 2))

    local function commitDestroy(box)
        local n = tonumber(box:GetText())
        if not n then
            n = tonumber(AA.Config:Get("inventory.destroy_free_slots", 2)) or 2
        end
        n = math.floor(n)
        if n < 1 then n = 1 end
        if n > maxSlots then n = maxSlots end
        box:SetText(tostring(n))
        AA.Config:Set("inventory.destroy_free_slots", n)
        AA.Config:Save()
        box:ClearFocus()
    end
    -- HookScript, NOT SetScript -- Theme:CreateInput owns the focus handlers for
    -- its border highlight; replacing them leaves the box stuck focused. Same
    -- reasoning as commitSell above.
    destroyBox:HookScript("OnEnterPressed", commitDestroy)
    destroyBox:HookScript("OnEditFocusLost", commitDestroy)
    destroyBox:HookScript("OnEscapePressed", function(box)
        box:SetText(tostring(tonumber(AA.Config:Get("inventory.destroy_free_slots", 2)) or 2))
        box:ClearFocus()
    end)
    y = y - 30

    -- The threshold box is meaningless with the feature off, and a live control
    -- that does nothing reads as a bug. Mirrors syncQualityGate above.
    local function syncDestroyGate()
        local on = AA.Config:Get("inventory.auto_destroy", false) and true or false
        if on then destroyBox:Enable() else destroyBox:Disable() end
    end
    autoDestroy:OnChanged(function(on)
        AA.Config:Set("inventory.auto_destroy", on and true or false)
        AA.Config:Save()
        syncDestroyGate()
    end)
    syncDestroyGate()

    y = y - 8

    y = sellListBlock(self, content, y, "destroy", "Destroy", true)
    content = Theme:FlowOf(content):End(y)

    -- === MAIL ITEMS (2026-10-18, retail only) ============================
    --
    -- docs/superpowers/specs/2026-10-18-fishing-rare-drops-design.md. The
    -- whitelist rare-drop fishing mails (aa/systems/fishing_rare.lua, with
    -- the running script's own @itemid added at run time). It is the FOURTH
    -- Selling list ("mail" -> inventory.mail_list), so it reuses the list
    -- block. Being on it VETOES selling and destroying (Selling:MailVeto) --
    -- keeping is the safe direction, so the veto holds even with the toggle off.
    --
    -- === SHOWN ON CLASSIC TOO, WITH A RECIPIENT AND GOLD (2026-10-21) ======
    --
    -- Owner ruling for Grinding v1: "Grinding does NOT have its own mail rules.
    -- What gets mailed (and to whom, gold keep) comes from the EXISTING
    -- Settings > Inventory configuration." This section already said WHAT; it
    -- had no TO WHOM and no gold, because rare-drop fishing keeps its own
    -- per-script recipient. So the two are added here, bot-wide:
    --   inventory.mail_recipient   Name-Realm (FishingRareLogic.ValidRecipient)
    --   inventory.mail_gold_above  gold kept back; above it is mailed, 0 = none
    -- Grinding reads all four keys and mails at the route's Mailbox slot
    -- (aa/systems/grind_errands.lua). Rare-drop fishing is unchanged: it still
    -- uses its script's recipient, and sends no gold.
    do
        y = y - 8
        local classic = isClassicFlavour()
        -- One section: Enable Mail Items, recipient, gold and the list.
        local _mh
        _mh, content = Theme:FlowOf(content):Begin("mail", "Mail Items", "gold", y)
        y = y - 24
        local mailItems = Theme:CreateCheckbox(content, "Enable Mail Items")
        mailItems:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        mailItems:SetChecked(AA.Config:Get("inventory.mail_items", false) and true or false)
        mailItems:OnChanged(function(on)
            AA.Config:Set("inventory.mail_items", on and true or false)
            AA.Config:Save()
        end)
        attachTip(mailItems, classic
            and ("Grinding mails the items on this list to the recipient below when its route has a "
                .. "Mailbox set. Only listed items are ever mailed, and listed items are never sold "
                .. "or destroyed.")
            or ("Rare-drop fishing also mails the items on this list to the script's recipient. "
                .. "Grinding mails them to the recipient below. Only listed items are ever mailed, "
                .. "and listed items are never sold or destroyed."))
        y = y - 26

        local rcpLabel = content:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(rcpLabel, 11, "text_secondary")
        rcpLabel:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        rcpLabel:SetText("Mail recipient (Name-Realm)")
        local goldLabel = content:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(goldLabel, 11, "text_secondary")
        goldLabel:SetPoint("TOPLEFT", content, "TOPLEFT", 236, y)
        goldLabel:SetText("Also mail gold above (g, 0 = none)")
        y = y - 20

        local rcpBox = Theme:CreateInput(content, 210, 24)
        rcpBox:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        rcpBox:SetMaxLetters(64)
        rcpBox:SetText(tostring(AA.Config:Get("inventory.mail_recipient", "") or ""))
        local function commitRcp(box)
            local v = tostring(box:GetText() or ""):gsub("^%s+", ""):gsub("%s+$", "")
            box:SetText(v)
            AA.Config:Set("inventory.mail_recipient", v)
            AA.Config:Save()
            box:ClearFocus()
        end
        -- HookScript, not SetScript: Theme:CreateInput owns the focus handlers.
        rcpBox:HookScript("OnEnterPressed", commitRcp)
        rcpBox:HookScript("OnEditFocusLost", commitRcp)
        attachTip(rcpBox, "The character Grinding mails to, as Name-Realm. Never this character.")

        local goldBox = Theme:CreateInput(content, 70, 24)
        goldBox:SetPoint("TOPLEFT", content, "TOPLEFT", 236, y)
        goldBox:SetNumeric(true)
        goldBox:SetMaxLetters(6)
        goldBox:SetText(tostring(tonumber(AA.Config:Get("inventory.mail_gold_above", 0)) or 0))
        local function commitGold(box)
            local n = tonumber(box:GetText())
            if not n then n = tonumber(AA.Config:Get("inventory.mail_gold_above", 0)) or 0 end
            n = math.max(0, math.floor(n))
            box:SetText(tostring(n))
            AA.Config:Set("inventory.mail_gold_above", n)
            AA.Config:Save()
            box:ClearFocus()
        end
        goldBox:HookScript("OnEnterPressed", commitGold)
        goldBox:HookScript("OnEditFocusLost", commitGold)
        attachTip(goldBox, "Gold kept on this character. Anything above it goes with the mail. "
            .. "0 sends no gold at all.")
        y = y - 32

        y = sellListBlock(self, content, y, "mail", "Mail Items", true)
        content = Theme:FlowOf(content):End(y)
    end

    -- === BAG KEEPING =====================================================
    --
    -- Owner wishlist, 2026-10-12/13. The decisions are AA.BagKeeper's
    -- (aa/systems/bag_keeper.lua); these boxes only write the keys it reads.
    -- Both default ON: bags only ever go in over a strictly smaller general bag
    -- (or an empty slot), and only unlocked, non-quest openables are opened.
    --
    -- AUTO EQUIP (owner, 2026-11-07): the Bags and Gear groups are one
    -- collapsible section now. "Bags" and "Gear" stay as plain sub-headings
    -- (primary text colour, not collapsible) so each box is still under the word
    -- it was under; every key and behaviour is unchanged.
    local _aeh
    _aeh, content = Theme:FlowOf(content):Begin("autoequip", "Auto Equip", "gold", y)
    y = y - 24
    local bagHdr = Theme:SectionHeader(content, "Bags", "text_primary")
    bagHdr:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y)
    y = y - 22

    local equipBags = Theme:CreateCheckbox(content, "Auto equip new / bigger bags")
    equipBags:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    equipBags:SetChecked(AA.Config:Get("inventory.auto_equip_bags", true) and true or false)
    equipBags:OnChanged(function(on)
        AA.Config:Set("inventory.auto_equip_bags", on and true or false)
        AA.Config:Save()
    end)
    y = y - 26

    local openBox = Theme:CreateCheckbox(content, "Auto open clams, crates and pouches")
    openBox:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
    openBox:SetChecked(AA.Config:Get("inventory.auto_open_containers", true) and true or false)
    openBox:OnChanged(function(on)
        AA.Config:Set("inventory.auto_open_containers", on and true or false)
        AA.Config:Save()
    end)
    y = y - 26

    local bagNote = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(bagNote, 10, "text_dim")
    bagNote:SetPoint("TOPLEFT", content, "TOPLEFT", 24, y)
    bagNote:SetPoint("RIGHT", content, "RIGHT", -8, 0)
    bagNote:SetJustifyH("LEFT")
    bagNote:SetText("Only while the bot is running and out of combat. Locked and quest items are never opened.")
    y = y - 30

    -- === GEAR (AA.AutoGear, aa/systems/auto_gear.lua) ==================
    -- These boxes only write the inventory.* keys that file reads.
    local gearHdr = Theme:SectionHeader(content, "Gear", "text_primary")
    gearHdr:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y)
    y = y - 22
    for _, g in ipairs({
        { "auto_equip_upgrades", "Auto equip upgrades",
          "Wears a better item from your bags when its stats are better for your class. "
          .. "When two items are about equal, the higher item level wins. "
          .. "Only while the bot is running and out of combat.", true },
        { "equip_boe", "Equip bind-on-equip items",
          "Lets the upgrade above use items that bind when equipped, and answers the "
          .. "bind prompt for you. Epic items are never bound. Off: those items are left "
          .. "in the bags.", false },
        { "quest_reward_by_stats", "Choose quest rewards by stats",
          "Takes the quest reward that is the biggest upgrade for your class. "
          .. "If none is an upgrade, takes the one that sells for the most.", true },
    }) do
        local key, def = g[1], g[4]
        -- This flavour's own default (equip_boe is ON on WoW: Forever, AutoGear.Default).
        if AA.AutoGear and AA.AutoGear.Default then
            local okD, d = pcall(AA.AutoGear.Default, key)
            if okD and d ~= nil then def = d end
        end
        local box = Theme:CreateCheckbox(content, g[2])
        box:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        box:SetChecked(AA.Config:Get("inventory." .. key, def) and true or false)
        box:OnChanged(function(on)
            AA.Config:Set("inventory." .. key, on and true or false)
            AA.Config:Save()
        end)
        attachTip(box, g[3])
        y = y - 26
    end
    y = y - 4

    content = Theme:FlowOf(content):End(y)
    self:_syncEngine()
    return -y + 12
end

-- ===== Sub-tab bar =====
--
-- The row deliberately mirrors main_window.lua's _refreshTabs so it reads as
-- the same UI: a bare Button, a 10pt text_secondary label that turns gold when
-- active, and a 2px gold indicator on the active edge. Same vocabulary,
-- rotated -- the main window's tabs are a vertical column with the indicator on
-- the LEFT edge, these are a horizontal row with it on the BOTTOM edge.
-- Combat and Inventory sit right after General, at the FRONT: they are what the
-- bot does to things, which is what a user opens Settings looking for, whereas
-- Logging / Profiles / Interface are housekeeping. Everything that was already
-- here keeps its previous relative order, so only the two new entries moved
-- anything. _activeSub is session-only (never persisted), so the renumbering
-- cannot strand anyone on the wrong page after a reload.
-- CHANGED 2026-08-04 (owner): "Navigation" is now "Travel" -- it is the same
-- page, renamed to match what the user calls it and the Travel nav tab beside
-- it. "Interface" is gone entirely -- first folded into the bottom of General
-- (2026-08-04), then removed outright on owner instruction (2026-08-05). "Draws" is new -- the combat overlay toggles, which used to be
-- reachable only through the engine's own window.
-- === SAFETY: auto-stop conditions =========================================
--
-- Owner 2026-08-16: "stop at arena rating X, Stop at level X, Stop after
-- Item(s) X, that kind of shit" -- plus runtime and death limits, and the
-- humaniser knobs that were hardcoded until now.
--
-- Backed by aa/systems/safety.lua, which follows anti_afk's stop discipline
-- (clear AA.running AND stop the script AND halt the movers -- doing only the
-- first leaves a script driving the character while the bot believes it stopped).
--
-- EVERY control here is 0 = OFF, so a fresh install behaves exactly as before.
-- Sliders rather than typed input because the Theme has no numeric entry widget,
-- and a slider cannot produce a nonsense value.
function Settings:_buildSafety(content)
    local y = -6

    -- Each header opens a collapsible section (Theme:SectionFlow) and closes
    -- the one before it; `content` is rebound to the new section's body, which
    -- the slider() helper below picks up as an upvalue.
    local function header(text, key)
        local fl = Theme:FlowOf(content)
        content = fl:End(y)
        local _h
        _h, content = fl:Begin(key, text, "gold", y)
        y = y - 24
    end

    -- key: AA.Config key under "safety."; suffix shown after the value.
    -- Every slider on THIS tab is an auto-stop threshold where the minimum means
    -- OFF, so that is the default rendering.
    --
    -- `noOff` and `dflt` exist for a slider where neither holds: one whose
    -- minimum is a real value, or whose unset default is not its minimum. Both
    -- were added for the trinket HP threshold before it moved to Combat, and are
    -- currently UNUSED. Kept rather than removed because the two failure modes
    -- they prevent are easy to reintroduce: showing a live minimum as "off"
    -- (which reads as the opposite of what it does), and defaulting the display
    -- to minV when the consuming system defaults to something else -- which makes
    -- the panel show one number while the bot acts on another.
    local function slider(label, key, minV, maxV, step, suffix, tip, noOff, dflt)
        local s = Theme:CreateSlider(content, label, minV, maxV, step)
        s:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        s:SetPoint("TOPRIGHT", content, "TOPRIGHT", -10, y)
        local function label_for(n)
            if not noOff and n <= minV then return "off" end
            return math.floor(n) .. suffix
        end
        -- Value BEFORE the handler: Theme's slider fires OnValueChanged from
        -- SetValue, so wiring the handler first writes config just to draw.
        local base = dflt or minV
        local cur = tonumber(AA.Config and AA.Config:Get("safety." .. key, base)) or base
        s:SetValue(cur)
        s:SetValueText(label_for(cur))
        s:OnChanged(function(v)
            local n = math.floor(v + 0.5)
            s:SetValueText(label_for(n))
            if AA.Config then AA.Config:Set("safety." .. key, n) end
        end)
        attachTip(s, tip)
        -- Re-read after a profile Copy. Registered HERE rather than per slider
        -- so a new threshold cannot be added without it (see _onRefresh).
        --
        -- ONE VISIBLE CONSEQUENCE, stated rather than left to be discovered: a
        -- copied value ABOVE this slider's range is clamped by Theme and the
        -- re-fired handler then writes the clamped number back. The only slider
        -- here whose range varies by client is Stop at character level, and a
        -- stop of 85 on a level-60 client is a condition that can never fire --
        -- so clamping it to a reachable 60 is the better of the two answers.
        Settings:_onRefresh(function()
            local v = tonumber(AA.Config and AA.Config:Get("safety." .. key, base)) or base
            s:SetValue(v)
        end)
        y = y - 46
    end

    header("Stop when a LIMIT is hit", "limit")
    slider("Max session runtime", "max_runtime_min", 0, 480, 15, " min",
        "Stop the bot and close WoW after this many minutes of running. A long "
        .. "unbroken session is one of the clearer botting signals. If 'When a stop "
        .. "fires' below is set to log out, it logs out instead of closing WoW. 0 = off.")
    slider("Stop after deaths", "max_deaths", 0, 25, 1, "",
        "Stop after this many deaths since the client loaded. Catches a death "
        .. "loop, which is both wasteful and very visible to other players. "
        .. "Deliberately NOT reset when you restart the bot -- otherwise a loop "
        .. "could restart forever. 0 = off.")

    y = y - 18

    header("Stop when a GOAL is reached", "goal")
    -- NO RATED ARENA ON THE 1.x CLIENTS, so this stop could never fire there.
    -- aa/systems/safety.lua:_checkRating loops RATED_BRACKETS calling
    -- GetPersonalRatedInfo inside a pcall, so on vanilla the call errors, the
    -- pcall swallows it, `hit` stays false and the check answers "not yet" on
    -- every tick, forever. An operator who sets an unattended-run stop and never
    -- gets stopped is the worst possible outcome for this page, so the control is
    -- hidden where it cannot work. Hidden, not deleted: TBC, MoP and retail all
    -- have rated arena and build it exactly as before (review, 2026-09-26).
    if not hasNoRatedArena() then
        slider("Stop at arena rating", "stop_rating", 0, 3000, 50, "",
            "Stop once ANY rated bracket reaches this rating. Checked against the "
            .. "client's own GetPersonalRatedInfo. 0 = off.")
    end
    -- MAX FROM THE FLAVOUR, not the constant 90 -- see levelCap(). 90 was
    -- retail's ceiling shipped unchanged to a client that stops at 60, so every
    -- value above the cap was a stop that could never fire.
    local cap = levelCap()
    slider("Stop at character level", "stop_level", 0, cap, 1, "",
        "Stop when the character reaches this level. This client caps at "
        .. cap .. ", which is where the slider ends -- a threshold above the cap "
        .. "would be a stop that can never fire. 0 = off.")
    slider("Stop after items looted", "stop_items", 0, 500, 10, "",
        "Stop after this many items are looted this session, counted by "
        .. "AA.Stats from the loot log. 0 = off.")

    y = y - 18

    -- WHAT A STOP DOES NEXT (2026-11-23): aa/systems/safety.lua BeginExit.
    -- "stop" is the default and changes nothing.
    header("When a stop fires", "on_stop")
    do
        local function modeCur()
            local m = AA.Config and AA.Config:Get("safety.on_stop", "stop")
            if m == "logout" or m == "relog" then return m end
            return "stop"
        end
        local dd = Theme:CreateDropdown(content, 300, 20)
        dd:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        dd:SetOptions({
            { key = "stop",   text = "Stop only" },
            { key = "logout", text = "Hearth, then log out" },
            { key = "relog",  text = "Hearth, log out, log back in later" },
        })
        dd:SetValue(modeCur())
        dd:SetOnChange(function(key)
            if AA.Config then AA.Config:Set("safety.on_stop", key); AA.Config:Save() end
        end)
        attachTip(dd, "What the bot does after any stop above fires.\n\n"
            .. "Stop only: the bot stops where it is (the runtime limit still closes WoW).\n"
            .. "Hearth, then log out: waits out any fight, dismounts, uses the Hearthstone, "
            .. "then logs out and stays logged out. No Hearthstone, or it is on cooldown: "
            .. "logs out where it stands.\n"
            .. "Log back in later: the same, then logs back in to this character after the "
            .. "time below and starts the bot again with the same script. Needs the swap "
            .. "glue (Task Manager: 'Install swap glue'); without it, it logs out and stays "
            .. "out. A reached GOAL (level, rating, items) never logs back in.")
        self:_onRefresh(function() dd:SetValue(modeCur()) end)
        y = y - 30
    end
    slider("Log back in after", "relog_after_min", 5, 120, 5, " min",
        "With 'log back in later': how long to stay logged out before the character "
        .. "logs back in and the bot starts again (plus up to 90 s at random).",
        true, 30)

    y = y - 18

    header("Humaniser", "humaniser")
    -- Per-character walking style (aa/systems/humanise.lua). Classic Beta only; the
    -- engine treats an unset value as ON.
    do
        local cb = Theme:CreateCheckbox(content, "Human walking style")
        cb:SetPoint("TOPLEFT", content, "TOPLEFT", 8, y)
        local function cur() return AA.Config and AA.Config:Get("nav.humanise", true) ~= false end
        cb:SetChecked(cur())
        cb:OnChanged(function(on) if AA.Config then AA.Config:Set("nav.humanise", on and true or false) end end)
        attachTip(cb, "Walk with this character's own steady style (a little wobble, pauses, look-arounds) instead of machine-straight lines. Classic Beta only. Off restores the plain steering.")
        Settings:_onRefresh(function() cb:SetChecked(cur()) end)
        y = y - 28
    end
    -- These were hardcoded in aa/systems/steering.lua until now. Exposed so the
    -- feel can be tuned without a redeploy. Defaults match the shipped values,
    -- so leaving them alone changes nothing.
    slider("Turn rate", "turn_rate", 120, 480, 20, " deg/s",
        "How fast the character turns on a long sweep. Lower is calmer and more "
        .. "human; higher tracks a moving target more tightly. Shipped default 240.")
    slider("Close-range facing tolerance", "near_deadzone", 8, 60, 2, " deg",
        "How far off-target the character is allowed to be when an enemy is "
        .. "within 10 yards before it corrects. Higher means fewer micro-turns "
        .. "against someone circling you -- the obvious bot tell. WoW's ability "
        .. "facing cone is about +/- 90 deg, so even 30 lands everything. "
        .. "Shipped default 30.")

    -- (ANOTHER PLAYER NEARBY left this page 2026-11-10: it became "PvP-flagged
    -- enemy players" under Settings > Combat -- Settings:_buildFlaggedPlayers,
    -- owner's answer 1. Its old safety.player_nearby.* values are not read.)

    Theme:FlowOf(content):End(y)
    return -y + 20
end

-- The Bugs page lives in aa/ui/panels/bugs_tab.lua (AA.BugsTab); a missing
-- module costs the page's contents, never the panel.
function Settings:_buildBugs(content)
    if AA.BugsTab and AA.BugsTab.Build then return AA.BugsTab.Build(content, Theme) end
    return 20
end

Settings.SUB_TABS = { "General", "Combat", "Inventory", "Draws", "Safety", "Logging", "Travel", "Profiles", "Bugs" }
local SUBTAB_H = 22
local SUBTAB_PAD = 16

-- Pages that get a PLAIN frame instead of Theme:CreateScrollFrame.
-- Logging hosts the log viewer, which scrolls itself by row index; nesting that
-- inside a pixel-scrolled frame gives you two scrollbars fighting over one
-- mouse wheel. Its builder fills the page instead of returning a height.
local NO_SCROLL = { Logging = true }

function Settings:Create(parent)
    local root = CreateFrame("Frame", nil, parent)
    root:SetAllPoints(parent)
    self.frame = root

    -- Search row above the sub-tab bar (aa/ui/settings_search.lua). 0 tall
    -- when the helper is missing, so the bar sits where it always did.
    local Search = AA.SettingsSearch
    local searchH = 0
    if Search then
        local okS, h = pcall(Search.BuildBox, Search, self, root)
        searchH = okS and tonumber(h) or 0
    end

    local bar = CreateFrame("Frame", nil, root)
    bar:SetPoint("TOPLEFT", root, "TOPLEFT", 0, -searchH)
    bar:SetPoint("TOPRIGHT", root, "TOPRIGHT", 0, -searchH)
    bar:SetHeight(SUBTAB_H)
    self._subBar = bar

    local barDiv = Theme:CreateDivider(root)
    barDiv:SetPoint("TOPLEFT", bar, "BOTTOMLEFT", 4, -1)
    barDiv:SetPoint("TOPRIGHT", bar, "BOTTOMRIGHT", -4, -1)

    -- Pages live below the bar. Each is its own Theme scroll frame, so each
    -- keeps its own scroll position and its own scrollbar (the track hides
    -- itself with the page -- Theme:CreateScrollFrame hooks OnShow/OnHide).
    local body = CreateFrame("Frame", nil, root)
    body:SetPoint("TOPLEFT", bar, "BOTTOMLEFT", 0, -6)
    body:SetPoint("BOTTOMRIGHT", root, "BOTTOMRIGHT", 0, 0)
    self._subBody = body

    local builders = {
        General    = self._buildGeneral,
        Combat     = self._buildCombat,
        Inventory  = self._buildInventory,
        Draws      = self._buildDraws,
        Safety     = self._buildSafety,
        Logging    = self._buildLogging,
        -- Same builder as before; only the tab's label changed.
        Travel     = self._buildNavigation,
        Profiles   = self._buildProfiles,
        Bugs       = self._buildBugs,
    }

    -- Both engine pages register their re-read closures into these, and both
    -- are rebuilt from scratch if Create ever runs twice. Reset here rather
    -- than in the builders so the two pages can share one list.
    self._aaSync = {}
    self._aaBanners = {}
    -- AA.Config-backed controls register their re-read closures here (see
    -- Settings:_onRefresh). Reset alongside _aaSync so a second Create cannot
    -- leave closures pointing at widgets from the discarded frame.
    self._cfgSync = {}
    self._cfgTabs = {}
    local resetPending = {}

    self._subTabs = {}
    self._subPages = {}

    -- Every control the builders make is indexed for search while this is on
    -- (Theme constructors wrapped for the duration, restored right after).
    if Search then pcall(Search.BeginCapture, Search, Theme) end
    -- A builder that throws ends the capture (Theme restored) before the error
    -- propagates -- see SettingsSearch:Guarded.
    local function runBuilder(name, host)
        if Search and Search.Guarded then return Search:Guarded(builders[name], self, host) end
        return builders[name](self, host)
    end

    local x = 6
    for i = 1, #Settings.SUB_TABS do
        local name = Settings.SUB_TABS[i]
        if Search then pcall(Search.BeginPage, Search, i, name) end
        self._cfgTab = name

        local page
        if NO_SCROLL[name] then
            page = CreateFrame("Frame", nil, body)
            page:SetAllPoints(body)
            runBuilder(name, page)
        else
            local scroll, content, setHeight = Theme:CreateScrollFrame(body)
            -- Collapsible sections (Theme:SectionFlow). Builders put each
            -- headed group on a flow body; a toggle re-stacks the page and
            -- calls _aaSetHeight so the scroll range and thumb follow.
            local flow = Theme:SectionFlow(content, "settings." .. string.lower(name))
            content._aaSetHeight = setHeight
            local built = runBuilder(name, content)
            if #flow.secs > 0 then built = flow:Layout() end
            setHeight(built)
            resetPending[#resetPending + 1] = { name, content, setHeight, built }
            page = scroll
        end
        page:Hide()
        self._subPages[i] = page

        local btn = CreateFrame("Button", nil, bar)
        btn:SetHeight(SUBTAB_H)
        btn:SetPoint("TOPLEFT", bar, "TOPLEFT", x, 0)

        local label = btn:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(label, 10, "text_secondary")
        label:SetPoint("CENTER", btn, "CENTER", 0, 0)
        label:SetText(name)
        local w = math.max(56, (label:GetStringWidth() or 44) + SUBTAB_PAD)
        btn:SetWidth(w)

        local indicator = btn:CreateTexture(nil, "ARTWORK")
        indicator:SetHeight(2)
        indicator:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 2, 0)
        indicator:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -2, 0)
        indicator:SetColorTexture(c("gold"))
        indicator:Hide()

        btn:SetScript("OnClick", function() Settings:SelectSubTab(i) end)
        btn:SetScript("OnEnter", function()
            if Settings._activeSub ~= i then label:SetTextColor(c("text_primary")) end
        end)
        btn:SetScript("OnLeave", function()
            if Settings._activeSub ~= i then label:SetTextColor(c("text_secondary")) end
        end)

        self._subTabs[i] = { btn = btn, label = label, indicator = indicator, name = name }
        x = x + w + 4
    end
    self._cfgTab = nil
    if Search then
        pcall(Search.EndCapture, Search)
        pcall(Search.BuildResults, Search, self, body)
    end
    -- After the search capture ends, so the buttons are not indexed as settings.
    for i = 1, #resetPending do
        local r = resetPending[i]
        if self:_addResetButton(r[1], r[2], r[3]) then r[2]._aaSetHeight(r[4]) end
    end

    -- Session memory falls out for free: _activeSub lives on the Settings
    -- table and the pages are built once, so re-opening Settings lands on the
    -- page you left. Nothing is written to config for it.
    self:SelectSubTab(self._activeSub or 1)
    self:_syncAfk()
    return root
end

function Settings:SelectSubTab(index)
    if not self._subPages then return end
    if not self._subPages[index] then index = 1 end
    for i = 1, #self._subPages do
        if i == index then self._subPages[i]:Show() else self._subPages[i]:Hide() end
    end
    for i = 1, #(self._subTabs or {}) do
        local t = self._subTabs[i]
        if i == index then
            t.label:SetTextColor(c("gold"))
            t.indicator:Show()
        else
            t.label:SetTextColor(c("text_secondary"))
            t.indicator:Hide()
        end
    end
    self._activeSub = index
    -- The Combat and Inventory pages mirror LIVE engine state, and the engine
    -- can come up (or go away) between visits. Re-syncing on every sub-tab
    -- switch is the cheap, non-polling way to keep them honest -- and it is the
    -- backstop for AA.EngineSettings' hook on AA.EngineHost:Load.
    if self._aaBanners then pcall(function() Settings:_syncEngine() end) end
    return index
end

-- Which sub-tab is open, by name. Exists so the panel's state is queryable
-- without reaching into frame internals.
function Settings:ActiveSubTab()
    return Settings.SUB_TABS[self._activeSub or 1], self._activeSub or 1
end

-- Settings:_syncLog is GONE (2026-09-05). It painted the selected state of the
-- chat-verbosity radio row that _buildLogging no longer builds -- with the row
-- removed it iterated an empty table twice per panel open. The state it mirrored
-- (log.level) has no control left; see the note in _buildLogging.

function Settings:_syncAfk()
    if not self._afkCheck then return end
    local on = AA.AntiAFK and AA.AntiAFK:IsEnabled() or false
    -- Set the visual without firing OnChanged, which would re-enter the toggle.
    self._afkCheck:SetChecked(on)
end

-- Apply the "Enable Mounts" master toggle to everything nested under it.
-- Every nested control is made INERT, not just repainted: the checkbox gets
-- Disable(), the slider gets SetEnabled(false) which drops EnableMouse, and
-- each mount picker's enabler flips a flag its row OnClick actually checks.
function Settings:_syncMountGate()
    local on = AA.Config:Get("nav.use_mounts", true) and true or false
    if self._mountsBox then self._mountsBox:SetChecked(on) end
    if self._flyBox then
        self._flyBox:SetChecked(AA.Config:Get("nav.fly_enabled", true) and true or false)
        if on then self._flyBox:Enable() else self._flyBox:Disable() end
    end
    if self._flyDistSlider then self._flyDistSlider:SetEnabled(on) end
    for i = 1, #(self._mountEnablers or {}) do
        self._mountEnablers[i](on)
    end
    return on
end

-- The scan/lidar overlay is drawn INSIDE _drawFlight, so it cannot show with
-- Flight Draws off. The checkbox says so by going inert rather than sitting
-- there tickable and doing nothing.
function Settings:_syncFlightDraw()
    local on = AA.Config:Get("nav.draw") and true or false
    if self._flightDrawBox then self._flightDrawBox:SetChecked(on) end
    if self._flightScanBox then
        self._flightScanBox:SetChecked(AA.Config:Get("nav.fly_show_scan") and true or false)
        if on then self._flightScanBox:Enable() else self._flightScanBox:Disable() end
    end
    return on
end

function Settings:Refresh()
    if not self.frame then return end
    self:_syncAfk()
    if self._curVal and AA.Config then
        self._curVal:SetText(AA.Config:BoundCharacter() or AA.Config:CharacterId())
    end
    if self._mountsBox then self:_syncMountGate() end
    if self._flightDrawBox then self:_syncFlightDraw() end
    if self._flyDistSlider then
        local d = tonumber(AA.Config:Get("nav.fly_min_distance", 50)) or 50
        self._flyDistSlider:SetValue(d)
    end
    -- Every AA.Config-backed control that registered itself (see
    -- Settings:_onRefresh).
    --
    -- A SLIDER needs no SetValueText here: Theme's slider fires OnValueChanged
    -- from SetValue, so the control's own handler repaints the text and writes
    -- back the value just read -- a no-op write. A CHECKBOX is the opposite and
    -- that is what makes this safe: SetChecked paints the visual WITHOUT firing
    -- OnChanged (see _syncAfk), so re-reading one cannot re-enter its toggle.
    --
    -- THE COST OF THAT NO-OP WRITE, stated because it is not free: AA.Config:Set
    -- calls Save() on every call, so a drain costs one file write per slider. It
    -- is paid only on the two things that call Refresh -- the Profiles page's
    -- Refresh button and a profile Copy -- both deliberate, one-off user actions.
    -- Refresh is NOT wired to panel open (main_window.lua's per-panel refresh
    -- hook is commented out), which is why the same trick is not used from
    -- SelectSubTab: that runs on every sub-tab click, and the LoS floor slider
    -- above records exactly this reasoning for staying out of _aaSync. Set also
    -- fires CONFIG_CHANGED, which has no listeners anywhere in the repo today.
    for i = 1, #(self._cfgSync or {}) do pcall(self._cfgSync[i]) end
    -- Moved here from travel.lua's Refresh along with the checkbox itself.
    if self._visualsBox and AA.Travel then
        self._visualsBox:SetChecked(AA.Travel:VisualsEnabled())
    end
    -- The opacity slider re-sync lived here. Gone with the Interface section
    -- (owner, 2026-08-05). A profile Copy no longer re-tints the window on
    -- Refresh -- Theme reads gui.window_opacity once at load, which is the same
    -- behaviour every other themed value already had.
    -- After a profile Copy this is what pulls the copied character's engine
    -- settings back onto the Combat/Inventory controls. The re-PUSH into
    -- AA.Engine.saved is not done here: AA.EngineSettings does it off
    -- CONFIG_PROFILE_CHANGED, which config.lua fires before this runs. Pushing
    -- from every Refresh instead would fight a user who just changed something
    -- in the engine's own GUI.
    if self._aaBanners then pcall(function() Settings:_syncEngine() end) end
    if self._refreshProfileList then pcall(self._refreshProfileList) end
    for _, fn in ipairs(self._mountRefreshers or {}) do pcall(fn) end
end

AA.Panels = AA.Panels or {}
AA.Panels.Settings = Settings
if AA.MainWindow then AA.MainWindow:RegisterPanel("Settings", Settings) end
return Settings
