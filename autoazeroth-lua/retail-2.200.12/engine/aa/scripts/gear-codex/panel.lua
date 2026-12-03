-- aa/scripts/gear-codex/panel.lua -- auto-detected class/spec plus the scrolling body.
--
-- THE PLAYER'S OWN CLASS AND SPEC ARE AUTO-DETECTED, NOT PICKED. There used to
-- be a class dropdown and a spec dropdown built from AA.RotationFilter; the
-- owner asked to drop both and just show what the character is playing right
-- now. Content (m+, 2v2, 3v3, rbg, blitz, solo, raid) stays a real dropdown --
-- it cannot be derived from the character.
--
-- THE PANEL LIVES IN THE DOCK. script.lua calls Create(GC.Dock.frame); there is
-- no AA.MainWindow tab. Panel is a SINGLETON (one self.frame, one self._content)
-- and a WoW frame has exactly one parent, so it can have exactly one home, and
-- the owner asked for the character window. A main-window tab would either
-- render an empty box or steal the dock's content.
local Host, AA = ...

AA.GearCodex = AA.GearCodex or {}
local GC = AA.GearCodex
local Panel = { name = "Gear Advisor" }
GC.Panel = Panel

local LOG = "Gear Advisor"
local Theme = AA.Theme

-- murlok's slugs verbatim on the wire, friendly labels on screen.
local CONTENTS = {
    { key = "m+", text = "Mythic+" }, { key = "3v3", text = "3v3 Arena" },
    { key = "2v2", text = "2v2 Arena" }, { key = "solo", text = "Solo Shuffle" },
    { key = "rbg", text = "Rated BG" }, { key = "blitz", text = "BG Blitz" },
    -- RAID REMOVED (owner, 2026-09-20). murlok publishes no raid data at all
    -- (/spec/raid is a hard 404), and an option that can only ever say "no
    -- data" is worse than not offering it. Do not re-add it without checking
    -- that endpoint first.
}

-- `player` is the PLAYER DROPDOWN selection, ALWAYS a 1..5 index into
-- build.players. Owner (2026-09-09): "what is the list of head items showing
-- anyway? ... i just want the TOP users items, then the ability to change to
-- the second best users items, stats etc" -- the murlok-aggregate view (a
-- ranked-alternatives-with-a-count list) that used to be the default is
-- GONE, not just de-defaulted. There is no player = 0 any more: nil means
-- "no player to show" (the build carries no `players` field yet), and that
-- is a DEGRADED-DATA message, never a fallback render. Reset to 1 on every
-- content/spec change (Refresh), since a player index from a DIFFERENT
-- selection may not even exist in the new one.
local sel = { cls = nil, spec = nil, content = "m+", heroTree = "all", player = 1 }

-- The player's own localised class/spec names, for the label. Populated by
-- resolveAndApply alongside sel.cls/sel.spec, which carry the murlok SLUGS.
local lastClassName, lastSpecName

-- SELECTION GENERATION. Every Refresh bumps it and captures the value; an
-- in-flight Fetch that answers after the selection has moved on -- content
-- changed, or the player's spec changed -- carries a stale generation and must
-- NOT draw over the newer request.
local generation = 0

function Panel:CurrentSelection()
    if not sel.cls or not sel.spec then return nil end
    return { cls = sel.cls, spec = sel.spec, content = sel.content, heroTree = sel.heroTree }
end

local function inCombat()
    local c = false
    pcall(function() c = InCombatLockdown and InCombatLockdown() and true or false end)
    return c
end

-- murlok slugs are lowercase and hyphenated: DEATHKNIGHT -> death-knight.
local CLASS_SLUG = {
    DEATHKNIGHT = "death-knight", DEMONHUNTER = "demon-hunter", DRUID = "druid",
    EVOKER = "evoker", HUNTER = "hunter", MAGE = "mage", MONK = "monk",
    PALADIN = "paladin", PRIEST = "priest", ROGUE = "rogue", SHAMAN = "shaman",
    WARLOCK = "warlock", WARRIOR = "warrior",
}

local function specSlug(name)
    return (tostring(name or ""):lower():gsub("%s+", "-"))
end

-- Resolves the PLAYER's own class+spec and writes sel.cls/sel.spec (murlok
-- slugs). Returns true if either actually changed.
--
-- GetSpecialization() CAN RETURN NIL early in the login sequence, before
-- talent data is available -- this is pcall'd exactly like bench_meter.lua's
-- M.SpecID (bench_meter.lua:72-79), and a nil spec here must resolve to
-- sel.spec = nil, never to a fetch with spec = nil in the body. Panel:Refresh
-- shows a "detecting" message rather than an error in that case, and
-- OnSpecEvent (PLAYER_SPECIALIZATION_CHANGED / PLAYER_ENTERING_WORLD) is what
-- re-resolves once the data is ready.
local function resolveAndApply()
    local classFile, className, specName
    pcall(function()
        local nm, cf = UnitClass("player")
        className, classFile = nm, cf
    end)
    pcall(function()
        local i = GetSpecialization and GetSpecialization()
        if i then
            local _, nm = GetSpecializationInfo(i)
            specName = nm
        end
    end)

    -- "Beast Mastery" -> "beast-mastery", which is murlok's own slug.
    local newCls = classFile and (CLASS_SLUG[classFile] or tostring(classFile):lower()) or nil
    local newSpec = specName and specSlug(specName) or nil
    local changed = (newCls ~= sel.cls) or (newSpec ~= sel.spec)

    sel.cls, sel.spec = newCls, newSpec
    lastClassName, lastSpecName = className, specName
    return changed
end

local function updateLabel(self)
    local t = self and self._specLabel
    if not t then return end
    local label
    if lastClassName and lastSpecName then
        label = lastSpecName .. " " .. lastClassName
    else
        label = "Detecting your spec..."
    end
    t:SetText("")   -- the window title carries it now; this label is retired
    if GC.TreePanel and GC.TreePanel.SetTitle then
        pcall(function() GC.TreePanel:SetTitle(label) end)
    end
end

local function dockLabel()
    if GC.Dock and GC.Dock.IsFloating and GC.Dock:IsFloating() then return "Dock" end
    return "Undock"
end

function Panel:Create(parent)
    -- One frame, one parent. A second Create would orphan the first body.
    if self.frame then return self.frame end

    local f = CreateFrame("Frame", nil, parent)
    -- SetAllPoints against the dock frame is correct and deliberate: the DOCK
    -- owns the geometry (SetWidth(PANEL_W), height taken from the Blizzard
    -- host) and this frame simply fills it, so re-anchoring the dock re-sizes
    -- the panel for free.
    f:SetAllPoints(parent)
    self.frame = f   -- Create's return value is discarded; this assignment IS the contract.

    -- Row 1: what is being shown (auto-detected), and the dock/undock button.
    local specLabel = f:CreateFontString(nil, "OVERLAY")
    if Theme and Theme.SetFont then Theme:SetFont(specLabel, 13, "gold") end
    specLabel:SetPoint("TOPLEFT", f, "TOPLEFT", 10, -2)
    self._specLabel = specLabel

    -- How stale the data is. Owner, 2026-09-19: without it an hour-old build
    -- and a two-day-old one look the same, and that decides whether the
    -- numbers are worth acting on.
    local stamp = f:CreateFontString(nil, "OVERLAY")
    if Theme and Theme.SetFont then Theme:SetFont(stamp, 10, "text_dim") end
    stamp:SetPoint("TOPLEFT", specLabel, "BOTTOMLEFT", 0, -2)
    self._stamp = stamp

    -- The label states what the click will DO, so it has to follow the state
    -- rather than be hardcoded: a floating panel offers "Dock", not "Undock".
    local dockBtn = Theme and Theme.CreateButton and Theme:CreateButton(f, dockLabel(), 70, 22)
    if dockBtn then
        -- Top-right of the WINDOW (f is the header frame), which is where Apply
        -- used to sit -- the owner asked for the swap.
        dockBtn:SetPoint("TOPRIGHT", f:GetParent() or f, "TOPRIGHT", -34, -7)
        dockBtn:SetScript("OnClick", function()
            if not GC.Dock then return end
            GC.Dock:Toggle()
            if dockBtn.SetLabel then pcall(function() dockBtn:SetLabel(dockLabel()) end) end
        end)
        self._dockBtn = dockBtn
    end

    -- The old "Details" button is gone: this IS the Details window now.

    -- Row 2: content is a real choice (it cannot be derived from the
    -- character), so it keeps its own dropdown.
    local contentDD = Theme and Theme.CreateDropdown and Theme:CreateDropdown(f, 130, 22)
    if contentDD then
        contentDD:SetPoint("TOPLEFT", f, "TOPLEFT", 10, -28)
        contentDD:SetOptions(CONTENTS)
    end

    -- PLAYER DROPDOWN (owner, 2026-09-09): "state #1 player, #2, etc" --
    -- the ONLY way to view gear now, no aggregate option at all. Beside the
    -- content dropdown, same row. Starts hidden -- syncPlayerDropdown (below)
    -- is the ONLY place that shows and populates it, and it hides it again
    -- whenever the current build carries no `players` field. Until the
    -- server ships that field for a given spec/content, this stays hidden
    -- and Refresh shows the "not available yet" message instead.
    local playerDD = Theme and Theme.CreateDropdown and Theme:CreateDropdown(f, 150, 22)
    if playerDD then
        if contentDD then
            playerDD:SetPoint("TOPLEFT", contentDD, "TOPRIGHT", 8, 0)
        else
            playerDD:SetPoint("TOPLEFT", f, "TOPLEFT", 148, -28)
        end
        playerDD:Hide()
    end
    self._playerDD = playerDD

    -- NO BODY HERE ANY MORE. This panel is the CONTROLS and the controller;
    -- everything is rendered by the Details window (tree_panel.lua), which the
    -- owner judged strictly better than the old 340px summary list. `_host` is
    -- what the rest of this file checks instead of the retired `_content`.
    self._host = f

    if contentDD then contentDD:SetOnChange(function(key) sel.content = key; self:Refresh() end) end
    if playerDD then
        -- A player switch is a REDRAW of the build already on screen, not a
        -- refetch -- the data is already there, embedded in the same build.
        -- See _RepaintFromLastBuild below for why it still bumps `generation`.
        playerDD:SetOnChange(function(key)
            sel.player = tonumber(key) or 1
            self:_RepaintFromLastBuild()
        end)
    end

    -- Resolve the player's own class+spec so the panel is useful on open. This
    -- unconditionally refreshes (unlike OnSpecEvent below) so a resolve that
    -- comes back empty still shows the "detecting" message rather than a blank
    -- panel.
    resolveAndApply()
    updateLabel(self)
    self:Refresh()
    return f
end

-- PLAYER_SPECIALIZATION_CHANGED (talent swap, dual-spec toggle) and
-- PLAYER_ENTERING_WORLD (the first resolve, if the spec was not ready at load)
-- both land here via data.lua's single event frame (ensureEventFrame). Only a
-- REAL change updates the label and refetches; Refresh() is what bumps the
-- selection generation, so an in-flight fetch for the old spec cannot paint
-- over the new one.
function Panel:OnSpecEvent()
    if resolveAndApply() then
        updateLabel(self)
        self:Refresh()
    end
end

-- Builds the "#1 Name (score)" options for the player dropdown from
-- build.players (REAL players only, up to 5, no aggregate entry at all), or
-- hides the dropdown and clears sel.player when that field is absent or
-- empty -- the server has not shipped it yet, or this spec/content/bracket
-- has none. Returns the (capped-to-5) player list on success, or nil, so
-- _draw can decide between painting one player and showing the
-- "not available yet" message -- there is no aggregate to fall back to.
local function syncPlayerDropdown(dd, build)
    local players = build and build.players
    if type(players) ~= "table" or #players == 0 then
        sel.player = nil
        if dd then pcall(function() dd:Hide() end) end
        return nil
    end

    local capped = {}
    local opts = {}
    for i = 1, #players do
        if i > 5 then break end
        local p = players[i]
        if type(p) == "table" then
            capped[#capped + 1] = p
            local idx = #capped
            local label = "#" .. tostring(p.rank or idx) .. " " .. tostring(p.name or "?")
            -- Score is what "top" MEANS here, per the owner's own framing --
            -- shown whenever the build carries it.
            if p.score ~= nil then label = label .. " (" .. tostring(p.score) .. ")" end
            opts[#opts + 1] = { key = idx, text = label }
        end
    end
    if #capped == 0 then
        sel.player = nil
        if dd then pcall(function() dd:Hide() end) end
        return nil
    end

    -- A selection from a DIFFERENT build (a smaller roster than the one that
    -- was showing) may point past the end of this one; fall back to #1
    -- rather than at nothing.
    local valid = false
    for i = 1, #capped do if sel.player == i then valid = true end end
    if not valid then sel.player = 1 end

    if dd then
        pcall(function()
            dd:SetOptions(opts)
            dd:SetValue(sel.player)
            dd:Show()
        end)
    end
    return capped
end

-- Same accumulator as _draw: a message REPLACES the body, it does not paint
-- over it.
local function message(self, text)
    -- The body that used to hold this is gone; the Details window owns the
    -- screen now, so a degraded-data message goes to its status line.
    if GC.TreePanel and GC.TreePanel.SetStatus then
        pcall(function() GC.TreePanel:SetStatus(text) end)
    end
end

-- WoW frames cannot be destroyed, only hidden. Hiding and dropping the
-- reference IS the teardown -- do not go looking for a Destroy().
function Panel:_clear()
    -- Kept as a no-op: the rows it used to hide belonged to the retired body,
    -- and Refresh/_draw still call it.
    self._rows = {}
end

function Panel:Refresh()
    if not self._host then return end
    -- A content or spec change starts over at #1: a player index from the
    -- OLD selection may not even exist in the new one.
    sel.player = 1
    if self._playerDD then pcall(function() self._playerDD:Hide() end) end
    generation = generation + 1
    local myGen = generation
    local s = self:CurrentSelection()
    if not s then return message(self, "Detecting your spec...") end
    if s.content == "raid" then
        return message(self, "murlok.io publishes no raid data. Mythic+ and the five PvP brackets are covered.")
    end
    local cached = GC.Data and GC.Data:Cached(GC.Data:Key(s.cls, s.spec, s.content, s.heroTree))
    if cached then
        self:_draw(cached)
    else
        message(self, "Loading " .. tostring(s.cls) .. " / " .. tostring(s.spec) .. " ...")
    end
    if GC.Data then
        GC.Data:Fetch(s.cls, s.spec, s.content, s.heroTree, function(build, err)
            -- The user moved on while this was in flight: whatever it carries
            -- is about a selection nobody is looking at any more.
            if myGen ~= generation then return end
            if build then
                -- `unchanged` hands back the very table we already drew from
                -- cache. Redrawing it is pure churn, and this is where the
                -- double-paint-per-Refresh came from.
                if build ~= cached then self:_draw(build) end
            elseif not cached then
                message(self, "Could not load: " .. tostring(err or "no data"))
            end
        end)
    end
end

-- Shown verbatim when build.players is absent or empty. Kept as a named
-- constant, not just an inline literal, because the harness asserts this
-- exact text -- and the assertion IS the "never fall back to the aggregate"
-- guarantee: the aggregate render path no longer exists at all, so the only
-- way to fail that check is to accidentally paint SOMETHING instead of this.
local NO_PLAYERS_MSG = "Player data is not available yet."

-- `players` is the CAPPED player list syncPlayerDropdown just built (never
-- the raw build.players, and never nil -- _draw only calls paint when it got
-- a non-nil list back). Roster and rosterCount deliberately stay on the
-- AGGREGATE `build` below: a player entry carries no roster of its own, and
-- the sample-size honesty signal is about the full sample, not about
-- whichever one player is shown.
local function paint(self, build, players)
    -- ALL RENDERING IS THE DETAILS WINDOW'S NOW. This used to draw eight
    -- sections into a 340px scroll list; that panel is retired and this is the
    -- one line that survived it -- telling the window what to show.
    local player = players[sel.player]
    if type(player) ~= "table" then
        message(self, NO_PLAYERS_MSG)
        return
    end
    if GC.TreePanel and GC.TreePanel.OnSelection then
        pcall(function() GC.TreePanel:OnSelection(build, player) end)
    end
    if GC.TreePanel and GC.TreePanel.SetStatus then
        pcall(function() GC.TreePanel:SetStatus(nil) end)
    end
end

-- _draw runs inside HTTP and C_Timer callbacks. A throw from here would escape
-- into the engine's callback and disturb the active script, the rotation or the
-- bot -- which this plugin is not allowed to do -- so the whole render path is
-- pcall'd and the renderers defend their own field reads.
function Panel:_draw(build)
    if not self._host or type(build) ~= "table" then return end
    if inCombat() then
        -- Relaying out the panel during a pull is a distraction, and unlike
        -- the old code this does not DROP the work: data.lua's
        -- PLAYER_REGEN_ENABLED frame calls FlushDeferred when combat ends.
        self._pending = build
        return
    end
    self._pending = nil
    self._lastBuild = build
    local players = syncPlayerDropdown(self._playerDD, build)
    self:_clear()
    if not players then
        -- No aggregate to fall back to any more: absent/empty `players` is a
        -- DEGRADED-DATA state, shown plainly, never rendered as if it were a
        -- real (if thin) build.
        return message(self, NO_PLAYERS_MSG)
    end
    local ok, err = pcall(paint, self, build, players)
    if not ok then
        AA.Log:Error(LOG, "Render failed: %s", tostring(err))
        pcall(function() message(self, "Could not render this build.") end)
    end
end

-- Switching player is a REDRAW of the build already on screen, never a
-- refetch: the data (build.players) is already there. This still bumps
-- `generation`, exactly like a content or spec change, so a fetch that was
-- already in flight when the player was switched cannot land afterwards and
-- paint back over the newer choice.
function Panel:_RepaintFromLastBuild()
    generation = generation + 1
    if self._lastBuild then self:_draw(self._lastBuild) end
end

function Panel:FlushDeferred()
    local b = self._pending
    if not b then return end
    self._pending = nil
    self:_draw(b)
end

function Panel:OnDataChanged() self:Refresh() end
