-- aa/ui/panels/stats.lua
-- The Stats tab: a COLLAPSIBLE TREE of session counters plus whatever scripts
-- have registered.
--
-- Owner, 2026-08-06: "can we start building a stats menu similar to V1 with
-- some basic stats and then the scripts can add stats using
-- AA.StatsAdd(label,function)?"
-- Owner, 2026-08-08: "Port V1's collapsible Session Stats tree to V2's stats
-- panel."
--
-- Ported from V1's AA/engine/gui/panels/stats.lua, which had already solved
-- this shape. What came across, and why each part is worth having:
--
--   * THREE CATEGORIES, each independently collapsible, state PERSISTED in
--     AA.Config. A user who only cares about their script's numbers collapses
--     General once and it stays collapsed.
--   * A LAYOUT/VALUES SPLIT. _rebuildLayout() creates frames; _updateValues()
--     only calls :SetText on ones that already exist. The previous V2 panel
--     destroyed and recreated every custom FontString twice a second, which is
--     both wasteful and why rows could flicker.
--   * A SIGNATURE over the registered label set, recomputed each tick. When it
--     changes, new stats have been registered and the tree rebuilds itself --
--     so a script registering a stat at runtime appears without reopening the
--     panel or reloading.
--
-- Reads AA.Stats and draws it. It owns no counters of its own -- if a number
-- here is wrong, the bug is in aa/systems/stats.lua or in the system that
-- feeds it, which is the same split aa/systems/state.lua uses for the status
-- bar and for the same reason.
--
-- NAMING NOTE. V1's two custom buckets were "Scripts" (flat) and "Plugins"
-- (nested per plugin). V2 has no plugins, so the nested bucket -- one group per
-- script that registered stats -- takes the name "Scripts", and V1's flat
-- bucket becomes "Other". Since 2.145.2 fixed owner attribution, "Other" holds
-- only registrations made outside any script load and is normally EMPTY, which
-- is why it is hidden entirely when it has nothing in it: an always-visible
-- empty category reads as "something failed to appear".
local Host, AA = ...

local Theme = AA.Theme
local c = Theme.c

local StatsPanel = { name = "Stats" }

local ROW_H    = 18   -- a value row
local HEADER_H = 20   -- a category expander

-- One indent step per tree level, so siblings at the same depth align no matter
-- which category they sit under. Taken from V1 (BASE 12 / STEP 16).
local BASE_INDENT   = 12
local INDENT_STEP   = 16
local LEVEL1_INDENT = BASE_INDENT + INDENT_STEP        -- 28: rows under a category
local LEVEL2_INDENT = BASE_INDENT + INDENT_STEP * 2    -- 44: rows under a script

-- === FORMATTERS =========================================================
--
-- Money is COPPER everywhere in this file, because that is what GetMoney
-- returns; converting early and carrying gold as a float is how rounding
-- errors get into a total the user is watching accumulate.
--
-- === COIN ICONS, NOT LETTERS (owner, 2026-08-20) ========================
--
-- "for all stats involving money... can we show gold, silver and copper
-- separate pls? use the correct textures too.. auctionhouse-icon-coin-
-- copper/-silver/-gold". Every money row in this panel (Gold earned, Total
-- gold, Gold / hour -- see the three money() call sites below) goes through
-- this one formatter, so changing it here covers all of them.
--
-- The icon is an inline WoW texture ESCAPE (|A:atlasName:height:width|a)
-- baked directly into the string -- the same mechanism Blizzard's own money
-- frames and tooltips use to put a small icon inside a plain FontString.
-- No extra texture objects, no extra frames: it is just characters, so it
-- costs nothing beyond what SetText already did.
local COIN_SIZE = 12
local function coinIcon(atlasName)
    return ("|A:%s:%d:%d|a"):format(atlasName, COIN_SIZE, COIN_SIZE)
end
local ICON_GOLD   = coinIcon("auctionhouse-icon-coin-gold")
local ICON_SILVER = coinIcon("auctionhouse-icon-coin-silver")
local ICON_COPPER = coinIcon("auctionhouse-icon-coin-copper")

local function money(copper)
    copper = tonumber(copper) or 0
    local neg = copper < 0
    if neg then copper = -copper end
    local g = math.floor(copper / 10000)
    local s = math.floor((copper % 10000) / 100)
    local cp = copper % 100
    local out
    if g > 0 then
        out = ("%d%s %d%s %d%s"):format(g, ICON_GOLD, s, ICON_SILVER, cp, ICON_COPPER)
    elseif s > 0 then
        out = ("%d%s %d%s"):format(s, ICON_SILVER, cp, ICON_COPPER)
    else
        out = ("%d%s"):format(cp, ICON_COPPER)
    end
    return (neg and "-" or "") .. out
end

local function duration(sec)
    sec = math.floor(tonumber(sec) or 0)
    local h = math.floor(sec / 3600)
    local m = math.floor((sec % 3600) / 60)
    local s = sec % 60
    if h > 0 then return ("%dh %dm %ds"):format(h, m, s) end
    if m > 0 then return ("%dm %ds"):format(m, s) end
    return ("%ds"):format(s)
end

-- Thousands separators. A raw 1284370 XP is a number you have to count the
-- digits of; 1,284,370 is one you can read at a glance.
local function commas(n)
    n = math.floor(tonumber(n) or 0)
    local s = tostring(n)
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    out = out:gsub("^,", "")
    return out
end

-- === COLLAPSE STATE =====================================================
--
-- Persisted per category, and per SCRIPT for the nested groups, so the tree
-- looks the same next session. Keys mirror V1's shape.
local function collapsedKey(kind, id)
    if kind == "script" then return "gui.stats_tree.script_collapsed." .. tostring(id) end
    return "gui.stats_tree." .. kind .. "_collapsed"
end

function StatsPanel:_isCollapsed(kind, id, default)
    local v
    pcall(function() v = AA.Config and AA.Config:Get(collapsedKey(kind, id)) end)
    if v == nil then return default end
    return v and true or false
end

function StatsPanel:_setCollapsed(kind, id, value)
    pcall(function()
        if AA.Config then AA.Config:Set(collapsedKey(kind, id), value and true or false) end
    end)
end

-- === ROW BUILDERS =======================================================

-- Clickable expander. Returns the new y. Everything it creates goes into
-- self._rows so the next rebuild can tear it down.
function StatsPanel:_addHeader(f, label, indentX, collapsed, y, onToggle, fontSize)
    -- The look (ASCII ">" / "v" glyph, gold label, cyan hover) is the shared
    -- Theme:ExpanderHeader, which Settings' section headers use too.
    local btn = Theme:ExpanderHeader(f, label, collapsed, fontSize)
    btn:SetPoint("TOPLEFT", f, "TOPLEFT", indentX, y)
    btn:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, y)
    btn:SetHeight(HEADER_H)

    btn:SetScript("OnClick", function() if onToggle then onToggle(not collapsed) end end)

    self._rows[#self._rows + 1] = btn
    return y - HEADER_H
end

function StatsPanel:_addNote(f, text, indentX, y)
    local n = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(n, 10, "text_dim")
    n:SetPoint("TOPLEFT", f, "TOPLEFT", indentX, y)
    n:SetText(text)
    self._rows[#self._rows + 1] = n
    return y - ROW_H
end

-- A label/value row. Value is right-aligned to the panel edge, which is V2's
-- existing look and reads better than V1's fixed-width label column when the
-- values are money strings of varying length. Returns the VALUE FontString.
function StatsPanel:_row(f, y, label, indent)
    local l = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(l, 11, "text_dim")
    l:SetPoint("TOPLEFT", f, "TOPLEFT", indent or BASE_INDENT, y)
    l:SetJustifyH("LEFT")
    l:SetText(label)

    local v = f:CreateFontString(nil, "OVERLAY")
    -- "text_primary", NOT "text". There is no `text` key in the palette
    -- (theme.lua:60-80 has text_primary / text_secondary / text_dim), and
    -- Theme.c does a bare `unpack(Theme.colors[name])` -- so a wrong name is not
    -- a wrong colour, it is a hard throw. The panel this replaces used "text"
    -- here and in its runtime-colour line, which means the Stats tab threw on
    -- creation from the day it was written; every other panel in aa/ui/panels
    -- uses text_primary. Found by the port reproducing it faithfully.
    Theme:SetFont(v, 11, "text_primary")
    v:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, y)
    v:SetJustifyH("RIGHT")
    v:SetText("-")

    self._rows[#self._rows + 1] = l
    self._rows[#self._rows + 1] = v
    return v
end

-- A custom stat row, whose value comes from a registered function. Registered
-- into _customVals so _updateValues can refresh it without a rebuild.
function StatsPanel:_addStatRow(f, label, fn, indentX, y)
    local v = self:_row(f, y, tostring(label), indentX)
    self._customVals[#self._customVals + 1] = { fs = v, fn = fn }
    return y - ROW_H
end

-- "x, y, z" to one decimal; "?" when any is not a plain number.
function StatsPanel.FormatCoords(x, y, z)
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number"
       or x ~= x or y ~= y or z ~= z then
        return "?"
    end
    return ("%.1f, %.1f, %.1f"):format(x, y, z)
end

-- === SIGNATURE ==========================================================
--
-- Covers every registered label and owner name, plus whether the XP-to-level
-- row applies. When it changes, the set of rows that SHOULD exist has changed
-- and the tree is rebuilt. Values changing does not touch it -- that is
-- _updateValues' job, and rebuilding for a number would defeat the split.
function StatsPanel:_signature(custom, maxLevel)
    local parts = { maxLevel and "max" or "lvl" }
    for _, s in ipairs(custom.scripts or {}) do
        parts[#parts + 1] = "o:" .. tostring(s.label)
    end
    for _, g in ipairs(custom.owners or {}) do
        parts[#parts + 1] = "g:" .. tostring(g.name)
        for _, s in ipairs(g.stats or {}) do
            parts[#parts + 1] = "g:" .. tostring(g.name) .. ":" .. tostring(s.label)
        end
    end
    return table.concat(parts, "|")
end

-- === LAYOUT =============================================================

function StatsPanel:_rebuildLayout()
    for _, obj in ipairs(self._rows or {}) do
        if obj.Hide then pcall(function() obj:Hide() end) end
        if obj.SetParent then pcall(function() obj:SetParent(nil) end) end
    end
    self._rows = {}
    self._vals = {}
    self._customVals = {}

    local f = self.content
    local y = -6

    local sum
    local okS, s = pcall(function() return AA.Stats and AA.Stats:GetSummary() end)
    if okS then sum = s end
    local maxLevel = not (sum and sum.xpToLevel)

    -- ===== General Stats =====
    local genCollapsed = self:_isCollapsed("general", nil, false)
    y = self:_addHeader(f, "General Stats", BASE_INDENT, genCollapsed, y, function(newState)
        self:_setCollapsed("general", nil, newState)
        self:_rebuildLayout()
    end)

    if not genCollapsed then
        local V = self._vals
        V.runtime = self:_row(f, y, "Session time", LEVEL1_INDENT);   y = y - ROW_H
        V.xp      = self:_row(f, y, "XP earned", LEVEL1_INDENT);      y = y - ROW_H
        -- Built only when it applies. The owner asked for it hidden at max
        -- level ("only if the player is not level 90 already"); the signature
        -- carries maxLevel so dinging mid-session rebuilds rather than leaving
        -- a stale row or a gap where one used to be.
        if not maxLevel then
            V.xpNext = self:_row(f, y, "XP to next level", LEVEL1_INDENT); y = y - ROW_H
        end
        V.gold    = self:_row(f, y, "Gold earned", LEVEL1_INDENT);    y = y - ROW_H
        V.goldTot = self:_row(f, y, "Total gold", LEVEL1_INDENT);     y = y - ROW_H
        V.looted  = self:_row(f, y, "Items looted", LEVEL1_INDENT);   y = y - ROW_H
        V.sold    = self:_row(f, y, "Items sold", LEVEL1_INDENT);     y = y - ROW_H
        V.coords  = self:_row(f, y, "Position (x, y, z)", LEVEL1_INDENT); y = y - ROW_H

        y = y - 4
        local ph = f:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(ph, 10, "text_dim")
        ph:SetPoint("TOPLEFT", f, "TOPLEFT", LEVEL1_INDENT, y)
        ph:SetText("Per hour")
        self._rows[#self._rows + 1] = ph
        y = y - ROW_H

        V.xpHr    = self:_row(f, y, "XP / hour", LEVEL1_INDENT);      y = y - ROW_H
        V.goldHr  = self:_row(f, y, "Gold / hour", LEVEL1_INDENT);    y = y - ROW_H
        V.itemsHr = self:_row(f, y, "Items / hour", LEVEL1_INDENT);   y = y - ROW_H
    end
    y = y - 4

    local custom = { scripts = {}, owners = {} }
    local okC, cst = pcall(function() return AA.Stats and AA.Stats:GetCustomStats() end)
    if okC and type(cst) == "table" then custom = cst end

    -- ===== Scripts (nested: Scripts > [Script Name] > rows) =====
    local scriptsCollapsed = self:_isCollapsed("scripts", nil, true)
    y = self:_addHeader(f, ("Scripts (%d)"):format(#custom.owners), BASE_INDENT,
        scriptsCollapsed, y, function(newState)
            self:_setCollapsed("scripts", nil, newState)
            self:_rebuildLayout()
        end)

    if not scriptsCollapsed then
        if #custom.owners == 0 then
            y = self:_addNote(f, "(none)", LEVEL1_INDENT, y)
        else
            for _, grp in ipairs(custom.owners) do
                local grpCollapsed = self:_isCollapsed("script", grp.name, true)
                y = self:_addHeader(f, tostring(grp.name), LEVEL1_INDENT, grpCollapsed, y,
                    function(newState)
                        self:_setCollapsed("script", grp.name, newState)
                        self:_rebuildLayout()
                    end, 11)
                if not grpCollapsed then
                    if #(grp.stats or {}) == 0 then
                        y = self:_addNote(f, "(none)", LEVEL2_INDENT, y)
                    else
                        for _, stat in ipairs(grp.stats) do
                            y = self:_addStatRow(f, stat.label, stat.fn, LEVEL2_INDENT, y)
                        end
                    end
                end
            end
        end
    end

    -- ===== Other (flat, unowned) =====
    -- Hidden entirely when empty -- see the naming note at the top of the file.
    if #custom.scripts > 0 then
        y = y - 4
        local otherCollapsed = self:_isCollapsed("other", nil, true)
        y = self:_addHeader(f, ("Other (%d)"):format(#custom.scripts), BASE_INDENT,
            otherCollapsed, y, function(newState)
                self:_setCollapsed("other", nil, newState)
                self:_rebuildLayout()
            end)
        if not otherCollapsed then
            for _, stat in ipairs(custom.scripts) do
                y = self:_addStatRow(f, stat.label, stat.fn, LEVEL1_INDENT, y)
            end
        end
    end

    self._setHeight(-y + 20)
    self._lastSignature = self:_signature(custom, maxLevel)
    self:_updateValues()
end

-- === VALUES (no layout work) ============================================

function StatsPanel:_updateValues()
    local S = AA.Stats
    if not S then return end
    local V = self._vals or {}

    if next(V) then
        local ok, sum = pcall(function() return S:GetSummary() end)
        if ok and type(sum) == "table" then
            if V.runtime then
                V.runtime:SetText(duration(sum.runtime))
                -- Dim the clock while stopped, so a frozen number reads as "not
                -- running" rather than as a stat that has stopped updating.
                --
                -- BRANCHED, NOT INLINED, and this is a real trap rather than a
                -- style choice: Theme.c returns FOUR values (r,g,b,a) via
                -- unpack, and a multi-return inside an `and`/`or` expression is
                -- TRUNCATED TO ONE. `cond and c("a") or c("b")` therefore hands
                -- SetTextColor a single number, which it reads as a colour
                -- OBJECT and rejects. The panel this replaces had the same
                -- pattern on this line and on the gold line below; neither ever
                -- ran, because the "text" key threw first.
                if sum.running then
                    V.runtime:SetTextColor(c("text_primary"))
                else
                    V.runtime:SetTextColor(c("text_dim"))
                end
            end
            if V.xp      then V.xp:SetText(commas(sum.xpGained)) end
            if V.xpNext  then V.xpNext:SetText(commas(sum.xpToLevel)) end
            if V.gold    then
                V.gold:SetText(money(sum.goldEarned))
                -- Branched for the same multi-return reason as the clock above.
                if (sum.goldEarned or 0) >= 0 then
                    V.gold:SetTextColor(c("green"))
                else
                    V.gold:SetTextColor(c("red"))
                end
            end
            if V.goldTot then V.goldTot:SetText(money(sum.goldTotal)) end
            if V.looted  then V.looted:SetText(commas(sum.itemsLooted)) end
            if V.sold    then V.sold:SetText(commas(sum.itemsSold)) end
            if V.xpHr    then V.xpHr:SetText(commas(sum.xpPerHour)) end
            if V.goldHr  then V.goldHr:SetText(money(sum.goldPerHour)) end
            if V.itemsHr then V.itemsHr:SetText(("%.1f"):format(sum.itemsPerHour or 0)) end
        end
    end

    -- Live player position. Its own block, outside the summary pcall, so a failed
    -- summary does not freeze it. An unreadable position shows "?" (a nil is a
    -- question, not a zero).
    if V.coords then
        local x, y, z
        pcall(function()
            local op = AA.Host.ObjectPosition
            if type(op) ~= "function" then
                local E = AA.EngineHost and AA.EngineHost.ENV
                op = E and E.ObjectPosition
            end
            if type(op) == "function" then x, y, z = op("player") end
        end)
        V.coords:SetText(StatsPanel.FormatCoords(x, y, z))
    end

    -- Per entry, not per pass: a script's stat function is third-party code
    -- called twice a second, and one that throws must show as an error in its
    -- own row rather than taking every row below it down with it. S:Eval
    -- already pcalls and returns "error"; this guards the SetText too.
    for _, e in ipairs(self._customVals or {}) do
        pcall(function() e.fs:SetText(tostring(S:Eval(e.fn))) end)
    end
end

-- === CREATE =============================================================

function StatsPanel:Create(parent)
    local scroll, content, setHeight = Theme:CreateScrollFrame(parent)
    self.frame      = scroll
    self.content    = content
    self._setHeight = setHeight
    self._rows       = {}
    self._vals       = {}
    self._customVals = {}

    self:_rebuildLayout()

    local ticker = CreateFrame("Frame", nil, scroll)
    local elapsed = 0
    ticker:SetScript("OnUpdate", function(_, dt)
        if not scroll:IsVisible() then return end
        elapsed = elapsed + (dt or 0)
        if elapsed < 0.5 then return end
        elapsed = 0
        StatsPanel:Refresh()
    end)

    return scroll
end

-- Cheap path by default: refresh values only. Rebuild the tree just when the
-- set of rows that should exist has actually changed.
function StatsPanel:Refresh()
    if not self.content then return end
    local S = AA.Stats
    if not S then return end

    local custom = { scripts = {}, owners = {} }
    local okC, cst = pcall(function() return S:GetCustomStats() end)
    if okC and type(cst) == "table" then custom = cst end

    local maxLevel = true
    local okS, sum = pcall(function() return S:GetSummary() end)
    if okS and type(sum) == "table" then maxLevel = not sum.xpToLevel end

    if self:_signature(custom, maxLevel) ~= self._lastSignature then
        self:_rebuildLayout()
        return
    end

    self:_updateValues()
end

AA.StatsPanel = StatsPanel

-- Self-registration at the foot of the file, the same convention travel.lua
-- and notifications.lua use. Not an "extra" tab: this is a built-in, so it
-- takes the default (isExtra = nil) rather than the true that scripts pass
-- for tabs that come and go with them.
if AA.MainWindow then AA.MainWindow:RegisterPanel("Stats", StatsPanel) end

return StatsPanel
