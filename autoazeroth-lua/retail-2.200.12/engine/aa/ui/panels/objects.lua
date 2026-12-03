-- aa/ui/panels/objects.lua
-- Flat scrollable table of ALL nearby objects with fuzzy filter + sortable
-- columns. Ported from V1 gui/panels/objects.lua.
--
-- === WHAT CHANGED IN THE PORT, AND WHY ====================================
--
-- The LAYOUT is V1's, near enough line for line -- same columns, same sort
-- behaviour, same fuzzy filter, same pop-out button. V2's theme happens to
-- carry the same widget names (CreateInput / CreateDivider /
-- AttachListScrollbar), so almost none of the chrome needed rewriting.
--
-- GatherAll is the part that is genuinely different, and it had to be:
--
--   V1 called SetFocus(e.object) on EVERY object on EVERY refresh, then read
--   UnitLevel("focus"), UnitClassification("focus"), UnitCreatureType("focus")
--   ... at 2Hz. That is the SetFocus taint path the engine charter warns about,
--   running continuously for as long as the panel is open, and it also means
--   the panel silently steals the player's focus target.
--
--   the engine's objects expose .name .level .hp .distance .id .dead .player .enemy
--   directly off the object metatable, so V2 reads them straight. No SetFocus,
--   no focus theft, no taint surface, and it is far cheaper.
--
-- The type list also grew. V1 had Enemy / Player / Friendly / Object / Loot.
-- The object manager now surfaces the engine's PvP-shaped buckets, so Totem,
-- AreaTrigger and Missile are first-class rows -- those are the ones that
-- matter in arena and V1 could not see them at all.
local Host, AA = ...

local Theme = AA.Theme
local c = Theme.c

local ROW_HEIGHT = 15
local SCROLLBAR_WIDTH = 6

local TYPE_COLORS = {
    Enemy       = { 1.0, 0.27, 0.27 },
    Player      = { 0.0, 0.83, 1.0 },
    Friendly    = { 0.29, 0.87, 0.50 },
    Object      = { 0.98, 0.75, 0.14 },
    Loot        = { 0.8, 0.5, 1.0 },
    Totem       = { 1.0, 0.55, 0.0 },
    AreaTrigger = { 1.0, 0.3, 0.8 },
    Missile     = { 0.6, 0.9, 1.0 },
    NPC         = { 0.85, 0.85, 0.85 },
}

local TYPE_ORDER = {
    Enemy = 1, Player = 2, Friendly = 3, Totem = 4,
    AreaTrigger = 5, Missile = 6, NPC = 7, Object = 8, Loot = 9,
}

-- Which object-manager bucket feeds which row type. Order matters only for
-- ties; the sort decides what the user actually sees.
local SOURCES = {
    { bucket = "enemies",     type = "Enemy" },
    { bucket = "players",     type = "Player" },
    { bucket = "friendlies",  type = "Friendly" },
    { bucket = "totems",      type = "Totem" },
    { bucket = "areaTriggers",type = "AreaTrigger" },
    { bucket = "missiles",    type = "Missile" },
    -- `units` LAST of the unit buckets, and it must be here at all.
    --
    -- MEASURED 2026-07-30: standing next to a Silvermoon Guard, units=55 held
    -- "Silvermoon Guard@20" while enemies / allEnemies / friendlies were ALL
    -- zero, and the panel showed no NPC rows whatsoever -- because this list
    -- omitted the one bucket ordinary NPCs live in.
    --
    -- A friendly or neutral NPC is in NEITHER `enemies` (not hostile) NOR
    -- `friends` (that bucket is group members, not friendly NPCs). `units` is
    -- the catch-all, so without it the panel can only ever show hostiles,
    -- players and gameobjects.
    --
    -- Ordering matters: add() dedupes on pointer first-wins, so listing units
    -- after enemies/players/friendlies keeps a hostile mob typed "Enemy" and a
    -- player typed "Player", with everything left over falling through to NPC.
    { bucket = "units",       type = "NPC" },
    { bucket = "gameobjects", type = "Object" },
}

local ObjectsPanel = {
    frame = nil,
    _rows = {},
    _filter = "",
    _scrollOffset = 0,
    _lastData = {},
    _sortKey = "dist",
    _sortAsc = true,
    _maxVisibleRows = 0,
}

-- Shared gather function (also used by the pop-out).
function ObjectsPanel.GatherAll()
    local om = AA.ObjectManager
    if not om then return {} end

    local results = {}
    local seen = {}

    -- Category filters, from the docked filter pane. Checked ONCE per bucket
    -- rather than per object -- an unchecked category should cost nothing, not
    -- cost a predicate call per row.
    local F = AA.ObjectsFilter
    local allow = {}
    if F then
        for _, ct in ipairs(F.CATEGORIES) do allow[ct.key] = F:CategoryEnabled(ct.key) end
    end
    local function enabled(typeName)
        if not F then return true end
        return allow[typeName] ~= false
    end

    -- Liveness gate. V1's panel filtered every row through ObjectExists and the
    -- rewrite dropped it; a despawned object can linger in a cached list and
    -- render as a live row.
    --
    -- HONEST LIMIT, measured: ObjectExists returned TRUE for an areatrigger
    -- that had visibly dissipated and persisted across 10/10 samples, so this
    -- catches dead POINTERS but is not a cure for stale areatriggers. It is
    -- still correct to have -- it just is not the fix for that.
    local objExists = AA.Host.ObjectExists

    local function add(o, typeName)
        if not o then return end
        if not enabled(typeName) then return end
        if type(objExists) == "function" then
            local ptr = rawget(o, "truePointer") or rawget(o, "pointer")
            if ptr then
                local ok, alive = pcall(objExists, ptr)
                if ok and alive == false then return end
            end
        end
        -- The same unit legitimately appears in more than one bucket (an enemy
        -- player is in BOTH enemies and players). Dedupe on the pointer so it
        -- shows once, under the first/most specific type.
        local ptr = rawget(o, "truePointer") or rawget(o, "pointer")
        if ptr and seen[ptr] then return end
        if ptr then seen[ptr] = true end

        local d = om:Describe(o)
        if not d then return end

        -- Age out stale areatriggers. Describe() has just recorded first-seen
        -- for this guid, so the check has to come after it. See
        -- ObjectManager:TriggerStale for why this is ours and not the engine's.
        if typeName == "AreaTrigger" and d.guid and om:TriggerStale(d.guid) then
            return
        end

        -- Extra columns the pop-out shows. Read straight off the engine's object
        -- metatable and guarded individually: if a build has no handler for one
        -- of these the cell just goes blank rather than the panel throwing.
        -- Deliberately NOT via SetFocus -- see the file header.
        local function attr(field)
            local ok, v = pcall(function() return o[field] end)
            if not ok or v == nil or v == false then return nil end
            if AA.Unwrap then
                local okU, u = pcall(AA.Unwrap, v)
                if okU then v = u end
            end
            return v
        end
        local tgt = attr("target")
        local tgtName
        if type(tgt) == "table" then
            local okT, n = pcall(function() return tgt.name end)
            tgtName = okT and type(n) == "string" and n or nil
        elseif type(tgt) == "string" then
            tgtName = tgt
        end

        results[#results + 1] = {
            obj      = o,
            type     = typeName,
            name     = (type(d.name) == "string" and d.name ~= "") and d.name or "?",
            level    = tonumber(d.level) or 0,
            hp       = tonumber(d.hp) or -1,
            dist     = tonumber(d.distance) or 0,
            dead     = d.dead and true or false,
            x = d.x or 0, y = d.y or 0, z = d.z or 0,
            npcId    = tonumber(d.id) or 0,
            goType   = d.gameObjectType,
            dynFlags = d.dynFlags,
            -- pop-out only
            -- d.class is the LAUNDERED read from Describe (see the note there:
            -- the engine's own class handler returns "UNKNOWN" for anything whose
            -- secret-boolean `exists` degraded to false, which was every
            -- player). Only fall back to the handler when that came up empty.
            creatureType = (d.class ~= "" and d.class)
                or tostring(attr("creatureType") or ""),
            classification = tostring(attr("classification") or ""),
            targetName = tgtName or "",
            inCombat = attr("combat") and true or false,
        }
    end

    for _, src in ipairs(SOURCES) do
        -- Skip the whole bucket read when its category is off: reading an engine
        -- list is what BUILDS it (loadUnits), so an unchecked category should
        -- not pay for a sweep it will throw away.
        if enabled(src.type) then
            local list = om[src.bucket]
            if type(list) == "table" then
                for i = 1, #list do add(list[i], src.type) end
            end
        end
    end

    -- Loot last: a lootable corpse is also in `dead`, and Loot is the more
    -- useful label, but it must not displace an Enemy row for a live mob.
    if enabled("Loot") then
        local ok, loot = pcall(function() return om:Lootable() end)
        if ok and type(loot) == "table" then
            for i = 1, #loot do add(loot[i], "Loot") end
        end
    end

    return results
end

local function fuzzyMatch(str, query)
    if not query or query == "" then return true end
    str = str:lower()
    query = query:lower()
    local qi = 1
    for si = 1, #str do
        if str:sub(si, si) == query:sub(qi, qi) then
            qi = qi + 1
            if qi > #query then return true end
        end
    end
    return false
end

local function makeSorter(key, asc)
    return function(a, b)
        local result = false
        pcall(function()
            local va, vb
            if key == "type" then
                va = TYPE_ORDER[a.type] or 99
                vb = TYPE_ORDER[b.type] or 99
            elseif key == "name" then
                va = (a.name or ""):lower()
                vb = (b.name or ""):lower()
            elseif key == "level" then
                va = tonumber(a.level) or 0
                vb = tonumber(b.level) or 0
            elseif key == "hp" then
                va = a.hp or 0
                vb = b.hp or 0
            else
                va = a.dist or 0
                vb = b.dist or 0
            end
            if asc then result = va < vb else result = va > vb end
        end)
        return result
    end
end

ObjectsPanel.fuzzyMatch = fuzzyMatch
ObjectsPanel.makeSorter = makeSorter
ObjectsPanel.TYPE_COLORS = TYPE_COLORS
ObjectsPanel.TYPE_ORDER = TYPE_ORDER

-- Target helper. Native SetTargetUnit(obj) avoids the PROTECTED WoW TargetUnit,
-- which from our tainted click handler risks ADDON_ACTION_BLOCKED. V1's note,
-- still true.
-- NEVER Unlock("TargetUnit", ...) -- IT RECURSES UNTIL THE STACK BLOWS.
--
-- Measured: clicking a row produced "47x C stack overflow", an endless
-- Unlock -> Unlock -> Unlock trace out of this function.
--
-- The cause is a trap worth remembering: the adapter PROMOTES NilName's native
-- `TargetUnit` into _G, and Unlock(name, ...) resolves its name through _G. So
-- Unlock("TargetUnit") finds the promoted native, which is itself reached by
-- unlocking that same name, and the two call each other forever. Any promoted
-- native sharing a name with a Blizzard protected function has this hazard --
-- the engine's own AA.protected.TargetUnit (lock/n.lua) is `Unlock('TargetUnit')`
-- and inherits it for the same reason.
--
-- Calling the promoted native DIRECTLY is both correct and simpler: it is
-- already the unlocked path, so there is nothing left to unlock. SetTargetUnit
-- is tried first purely because it is the clearer name; it is absent on
-- NilName (measured nil), so TargetUnit is what actually runs.
-- MEASURED: Unlock("TargetUnit", ptr) returns ok and does NOTHING. With the
-- promotion removed, that name now resolves to Blizzard's protected TargetUnit,
-- which wants a unit TOKEN -- handing it a raw pointer is a silent no-op, which
-- is exactly what the Target button was doing.
--
-- The working call is the one the engine itself makes everywhere
-- (dep/control.lua:15+54, utils/objects.lua:100+4709): AA.protected
-- .TargetUnit, resolved ONCE at load via Unlock('TargetUnit') and then called
-- with a pointer. Objects also carry setTarget(), which wraps that and
-- short-circuits when the unit is already your target, so it is tried first.
local function targetObject(obj)
    if not obj then return end
    local ptr = rawget(obj, "truePointer") or rawget(obj, "pointer") or obj

    -- The adapter's private alias for NilName's native. Everything that
    -- resolves the name "TargetUnit" -- Unlock("TargetUnit", ptr),
    -- AA.Engine.protected.TargetUnit, obj.setTarget which wraps it -- reaches
    -- Blizzard's token-taking version instead and silently does nothing.
    -- (Measured 2026-07-30. Likely superseded for AA.Engine.protected and setTarget
    -- by the LNENV chain: docs/api-review/units.md Q3, inferred, not re-measured.)
    local H = AA.Host
    if not (H and type(H.Unlock) == "function" and type(H.TargetUnit) == "function") then
        AA.Log:Debug("Objects", "Targeting refused: no Host.Unlock / Host.TargetUnit")
        return
    end
    do
        local ok, err = pcall(H.Unlock, H.TargetUnit, ptr)
        if not ok then AA.Log:Warn("Objects", "Targeting failed: %s", tostring(err)) end
        return ok
    end

end
ObjectsPanel.targetObject = targetObject

local function createHeaderBtn(parent, text, anchorPoint, xOff, yOff, sortKey, width, panel)
    local btn = CreateFrame("Button", nil, parent)
    btn:SetHeight(14)

    local label = btn:CreateFontString(nil, "OVERLAY")
    label:SetFont(Theme.FONT, 9, "")
    label:SetTextColor(c("text_dim"))
    label:SetText(text)

    if anchorPoint == "TOPLEFT" then
        btn:SetPoint("TOPLEFT", parent, "TOPLEFT", xOff, yOff)
        btn:SetWidth(width or 50)
        label:SetPoint("LEFT", 0, 0)
        label:SetJustifyH("LEFT")
    else
        btn:SetPoint("TOPRIGHT", parent, "TOPRIGHT", xOff, yOff)
        btn:SetWidth(width or 40)
        label:SetPoint("RIGHT", 0, 0)
        label:SetJustifyH("RIGHT")
    end

    btn:SetScript("OnClick", function()
        if panel._sortKey == sortKey then
            panel._sortAsc = not panel._sortAsc
        else
            panel._sortKey = sortKey
            panel._sortAsc = true
        end
        panel._scrollOffset = 0
    end)
    btn:SetScript("OnEnter", function() label:SetTextColor(c("cyan")) end)
    btn:SetScript("OnLeave", function()
        if panel._sortKey == sortKey then
            label:SetTextColor(c("text_primary"))
        else
            label:SetTextColor(c("text_dim"))
        end
    end)

    return { btn = btn, label = label, key = sortKey }
end

local HEADER_TEXT = {
    type = "TYPE", name = "NAME", level = "LV", hp = "HP", dist = "DIST",
}

-- THE TAB IS A PURE BUTTON (owner, 2026-07-30).
--
-- isAction tells MainWindow:SelectTab to run Activate() and leave the visible
-- panel alone -- no inline content pane is created at all, so Create below is
-- never called. The pop-out has 11 columns to the inline table's 5 and is
-- movable, so a cramped second copy inside the bot window earned nothing.
--
-- Everything else in this file is still live: GatherAll, fuzzyMatch,
-- makeSorter, targetObject, TYPE_COLORS and TYPE_ORDER are all consumed BY the
-- pop-out. Only the inline rendering is retired, along with its 0.5s ticker --
-- the table now builds once per open window instead of twice.
ObjectsPanel.isAction = true

function ObjectsPanel:Activate()
    if AA.ObjectsPopout then AA.ObjectsPopout:Show() end
end

-- Retained but UNREACHABLE while isAction is set. Kept rather than deleted so
-- the inline view can be restored by flipping one flag.
function ObjectsPanel:Create(parent)
    local f = CreateFrame("Frame", nil, parent)
    f:SetAllPoints()

    -- (legacy inline launcher, superseded by isAction above)
    --
    -- Selecting Objects opens the detached window and this inline panel stays
    -- empty. The pop-out has 11 columns against the main window's 5 and is
    -- resizable/movable, so maintaining a cramped second copy of the same table
    -- inside the bot window earned nothing.
    --
    -- Everything below this early return is kept and still used: GatherAll,
    -- fuzzyMatch, makeSorter, targetObject, TYPE_COLORS and TYPE_ORDER are all
    -- consumed BY the pop-out. Only the inline rendering is retired -- and with
    -- it the inline 0.5s ticker, so the table is now built once per open window
    -- rather than twice.
    local hint = f:CreateFontString(nil, "OVERLAY")
    hint:SetFont(Theme.FONT, 11, "")
    hint:SetPoint("CENTER", f, "CENTER", 0, 10)
    hint:SetTextColor(c("text_dim"))
    hint:SetText("Object Manager opens in its own window.")

    local btn = Theme:CreateButton(f, "Open Object Manager", 190, 24)
    btn:SetPoint("TOP", hint, "BOTTOM", 0, -12)
    btn:SetScript("OnClick", function()
        if AA.ObjectsPopout then AA.ObjectsPopout:Show() end
    end)

    -- Opening on tab-select is the actual request; the button is the way back
    -- if the window is closed while the tab is still active.
    f:SetScript("OnShow", function()
        if AA.ObjectsPopout then pcall(function() AA.ObjectsPopout:Show() end) end
    end)

    self.frame = f
    if f:IsVisible() and AA.ObjectsPopout then
        pcall(function() AA.ObjectsPopout:Show() end)
    end
    do return end

    local yOff = -4

    -- Pop Out button first (far right, same row as the filter).
    local popBtn = CreateFrame("Button", nil, f)
    popBtn:SetSize(54, 20)
    popBtn:SetPoint("TOPRIGHT", f, "TOPRIGHT", -6, yOff)
    popBtn:SetFrameLevel(f:GetFrameLevel() + 10)
    popBtn:EnableMouse(true)
    popBtn:RegisterForClicks("AnyUp")

    local popBg = popBtn:CreateTexture(nil, "BACKGROUND")
    popBg:SetAllPoints()
    popBg:SetColorTexture(c("cyan_bg"))

    local popLabel = popBtn:CreateFontString(nil, "OVERLAY")
    popLabel:SetFont(Theme.FONT, 9, "")
    popLabel:SetPoint("CENTER", 0, 0)
    popLabel:SetText("Pop Out")
    popLabel:SetTextColor(c("cyan"))
    popLabel:SetShadowOffset(0, 0)

    popBtn:SetScript("OnEnter", function()
        popBg:SetColorTexture(c("cyan"))
        popLabel:SetTextColor(0, 0, 0, 1)
    end)
    popBtn:SetScript("OnLeave", function()
        popBg:SetColorTexture(c("cyan_bg"))
        popLabel:SetTextColor(c("cyan"))
    end)
    popBtn:SetScript("OnClick", function()
        if AA.ObjectsPopout then AA.ObjectsPopout:Toggle() end
    end)

    -- Filter box -- right edge snaps to the left of the pop-out button.
    local filterBox = Theme:CreateInput(f, 100, 20)
    filterBox:ClearAllPoints()
    filterBox:SetPoint("TOPLEFT", f, "TOPLEFT", 6, yOff)
    filterBox:SetPoint("RIGHT", popBtn, "LEFT", -6, 0)
    filterBox:SetHeight(20)
    filterBox:SetFont(Theme.FONT, 10, "")
    filterBox:SetMaxLetters(30)

    local placeholder = filterBox:CreateFontString(nil, "OVERLAY")
    placeholder:SetFont(Theme.FONT, 10, "")
    placeholder:SetPoint("LEFT", 8, 0)
    placeholder:SetTextColor(c("text_dim"))
    placeholder:SetText("Filter...")

    filterBox:SetScript("OnTextChanged", function(box)
        local text = box:GetText()
        ObjectsPanel._filter = text
        ObjectsPanel._scrollOffset = 0
        if text and text ~= "" then placeholder:Hide() else placeholder:Show() end
    end)
    filterBox:SetScript("OnEscapePressed", function(box) box:ClearFocus() end)
    self._filterBox = filterBox

    yOff = yOff - 26

    local countStr = f:CreateFontString(nil, "OVERLAY")
    countStr:SetFont(Theme.FONT, 9, "")
    countStr:SetPoint("TOPRIGHT", f, "TOPRIGHT", -6, yOff)
    countStr:SetTextColor(c("text_dim"))
    self._countStr = countStr

    -- Sortable column headers. Right-anchored offsets are relative to `f`'s
    -- right edge, but row value cells are relative to rowBtn's, which sits
    -- SCROLLBAR_WIDTH+4 further left -- header offsets match each column's
    -- value-cell offset minus that gutter so headers line up with their data.
    self._headers = {}
    table.insert(self._headers, createHeaderBtn(f, "TYPE", "TOPLEFT", 10, yOff, "type", 62, self))
    table.insert(self._headers, createHeaderBtn(f, "NAME", "TOPLEFT", 74, yOff, "name", 100, self))
    table.insert(self._headers, createHeaderBtn(f, "LV", "TOPRIGHT", -88, yOff, "level", 30, self))
    table.insert(self._headers, createHeaderBtn(f, "HP", "TOPRIGHT", -52, yOff, "hp", 34, self))
    table.insert(self._headers, createHeaderBtn(f, "DIST", "TOPRIGHT", -10, yOff, "dist", 40, self))

    yOff = yOff - 14

    local div = Theme:CreateDivider(f)
    div:SetPoint("TOPLEFT", f, "TOPLEFT", 6, yOff)
    div:SetPoint("TOPRIGHT", f, "TOPRIGHT", -6, yOff)
    yOff = yOff - 3

    local clip = CreateFrame("Frame", nil, f)
    clip:SetPoint("TOPLEFT", f, "TOPLEFT", 0, yOff)
    clip:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -(SCROLLBAR_WIDTH + 4), 0)
    self._clipFrame = clip
    self._rowAreaTop = yOff

    self._scrollbar = Theme:AttachListScrollbar(f, clip, {
        getTotal   = function() return #ObjectsPanel._lastData end,
        getVisible = function() return ObjectsPanel._maxVisibleRows end,
        getOffset  = function() return ObjectsPanel._scrollOffset end,
        onScroll   = function(v) ObjectsPanel._scrollOffset = v end,
        insetBottom = 2,
    })

    self._rowsCreated = false
    self._rows = {}

    C_Timer.NewTicker(0.5, function()
        if f:IsVisible() then ObjectsPanel:_update() end
    end)

    self.frame = f
end

function ObjectsPanel:_ensureRows()
    if self._rowsCreated then return end

    local clip = self._clipFrame
    local availHeight = clip:GetHeight()
    if not availHeight or availHeight < 10 then return end

    self._maxVisibleRows = math.floor(availHeight / ROW_HEIGHT)
    if self._maxVisibleRows < 1 then self._maxVisibleRows = 1 end

    local yOff = 0
    for i = 1, self._maxVisibleRows do
        local row = {}

        local rowBtn = CreateFrame("Button", nil, clip)
        rowBtn:SetPoint("TOPLEFT", clip, "TOPLEFT", 6, yOff)
        rowBtn:SetPoint("TOPRIGHT", clip, "TOPRIGHT", 0, yOff)
        rowBtn:SetHeight(ROW_HEIGHT)
        rowBtn:EnableMouse(true)
        rowBtn:RegisterForClicks("AnyUp")

        local highlight = rowBtn:CreateTexture(nil, "BACKGROUND")
        highlight:SetAllPoints()
        highlight:SetColorTexture(1, 1, 1, 0.04)
        highlight:Hide()
        row.highlight = highlight

        rowBtn:SetScript("OnEnter", function() highlight:Show() end)
        rowBtn:SetScript("OnLeave", function() highlight:Hide() end)
        -- LEFT click inspects (the expensive full harvest, once, on demand);
        -- RIGHT click targets. Inspect is the primary action because reading
        -- an object is what this panel is for, and targeting an arbitrary
        -- world object by accident is the more disruptive of the two.
        rowBtn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
        rowBtn:SetScript("OnClick", function(_, button)
            local entry = row._entry
            if not (entry and entry.obj) then return end
            if button == "RightButton" then
                targetObject(entry.obj)
            elseif AA.ObjectInspector then
                AA.ObjectInspector:Show(entry.obj)
            end
        end)
        row.rowBtn = rowBtn

        local typeStr = rowBtn:CreateFontString(nil, "OVERLAY")
        typeStr:SetFont(Theme.FONT, 9, "")
        typeStr:SetPoint("LEFT", rowBtn, "LEFT", 4, 0)
        typeStr:SetWidth(60)
        typeStr:SetJustifyH("LEFT")
        typeStr:SetWordWrap(false)
        row.typeStr = typeStr

        local nameStr = rowBtn:CreateFontString(nil, "OVERLAY")
        nameStr:SetFont(Theme.FONT, 10, "")
        nameStr:SetPoint("LEFT", rowBtn, "LEFT", 68, 0)
        -- -142 rather than -120: the ESP button below claims 18px plus a
        -- gap at the right of the name column. Names are truncated (no word
        -- wrap) so the cost is a few characters on the longest ones, not a
        -- broken layout.
        nameStr:SetPoint("RIGHT", rowBtn, "RIGHT", -142, 0)
        nameStr:SetTextColor(c("text_primary"))
        nameStr:SetJustifyH("LEFT")
        nameStr:SetWordWrap(false)
        row.nameStr = nameStr

        -- === ADD TO ESP =================================================
        --
        -- Owner, 2026-09-25: "in object manager ... can we add a button in the
        -- table of objects 'Add too ESP'".
        --
        -- A CHILD BUTTON, so it captures its own click and the row's
        -- inspect-on-left / target-on-right is untouched. 18x13 in a 15px row
        -- is the largest that fits without pushing the row taller -- the sort
        -- headers above use the same 14px trick.
        --
        -- BY ID WHEN THERE IS ONE, name otherwise. A creature id is exact and
        -- survives localisation; players and area triggers have no id here
        -- (measured: ObjectID nil on the players bucket), so those fall back to
        -- the name, which is the only handle they have.
        local espBtn = CreateFrame("Button", nil, rowBtn)
        espBtn:SetSize(18, 13)
        espBtn:SetPoint("RIGHT", rowBtn, "RIGHT", -120, 0)
        local espLbl = espBtn:CreateFontString(nil, "OVERLAY")
        espLbl:SetFont(Theme.FONT, 10, "")
        espLbl:SetPoint("CENTER")
        espLbl:SetText("+")
        espLbl:SetTextColor(c("text_dim"))
        espBtn:SetScript("OnEnter", function()
            espLbl:SetTextColor(c("cyan"))
            GameTooltip:SetOwner(espBtn, "ANCHOR_RIGHT")
            GameTooltip:AddLine("Add to ESP")
            local e = row._entry
            if e then
                GameTooltip:AddLine((e.npcId and e.npcId > 0)
                    and ("id " .. e.npcId) or tostring(e.name), 0.7, 0.7, 0.7)
            end
            GameTooltip:Show()
        end)
        espBtn:SetScript("OnLeave", function()
            espLbl:SetTextColor(c("text_dim"))
            GameTooltip:Hide()
        end)
        espBtn:SetScript("OnClick", function()
            local e = row._entry
            if not e then return end
            local L = AA.ESP and AA.ESP.List
            if not L then
                AA.Log:Warn("Objects", "The ESP plugin is not loaded, so there is nothing to add to.")
                return
            end
            local spec = (e.npcId and e.npcId > 0)
                and { id = e.npcId, label = e.name }
                or { match = e.name }
            local ok, why = L:Add(spec)
            -- SAID OUT LOUD EITHER WAY. A button that silently does nothing on
            -- a duplicate is a button the user presses four more times.
            if ok then
                AA.Log:Info("Objects", "Added %s to the ESP list.", tostring(e.name))
            else
                AA.Log:Info("Objects", "%s: %s.", tostring(e.name), tostring(why))
            end
        end)
        row.espBtn = espBtn

        local lvStr = rowBtn:CreateFontString(nil, "OVERLAY")
        lvStr:SetFont(Theme.FONT, 9, "")
        lvStr:SetPoint("RIGHT", rowBtn, "RIGHT", -78, 0)
        lvStr:SetWidth(30)
        lvStr:SetTextColor(c("text_secondary"))
        lvStr:SetJustifyH("RIGHT")
        row.lvStr = lvStr

        local hpStr = rowBtn:CreateFontString(nil, "OVERLAY")
        hpStr:SetFont(Theme.FONT, 9, "")
        hpStr:SetPoint("RIGHT", rowBtn, "RIGHT", -42, 0)
        hpStr:SetWidth(34)
        hpStr:SetJustifyH("RIGHT")
        row.hpStr = hpStr

        local distStr = rowBtn:CreateFontString(nil, "OVERLAY")
        distStr:SetFont(Theme.FONT, 9, "")
        distStr:SetPoint("RIGHT", rowBtn, "RIGHT", 0, 0)
        distStr:SetWidth(40)
        distStr:SetTextColor(c("text_secondary"))
        distStr:SetJustifyH("RIGHT")
        row.distStr = distStr

        row._entry = nil
        self._rows[i] = row
        yOff = yOff - ROW_HEIGHT
    end

    self._rowsCreated = true
end

function ObjectsPanel:_update()
    self:_ensureRows()
    if not self._rowsCreated then return end

    for _, hdr in ipairs(self._headers) do
        local base = HEADER_TEXT[hdr.key] or "?"
        if hdr.key == self._sortKey then
            hdr.label:SetText(base .. (self._sortAsc and " ^" or " v"))
            hdr.label:SetTextColor(c("text_primary"))
        else
            hdr.label:SetText(base)
            hdr.label:SetTextColor(c("text_dim"))
        end
    end

    local allObjects = ObjectsPanel.GatherAll()
    table.sort(allObjects, makeSorter(self._sortKey, self._sortAsc))

    local filtered = {}
    local query = self._filter
    for _, entry in ipairs(allObjects) do
        if fuzzyMatch(entry.type .. " " .. entry.name, query) then
            table.insert(filtered, entry)
        end
    end

    self._lastData = filtered

    -- SAY SO when there is nothing to show because the engine is not up.
    --
    -- The vendored engine loads ON DEMAND (bootstrap defers it deliberately),
    -- so after every /reload it is unloaded, every bucket returns {}, and this
    -- panel rendered a completely blank window with no explanation. Reported as
    -- "the OM windows are now fully blank" and it looked like a regression when
    -- it was simply an unloaded engine -- exactly the kind of silence that
    -- costs an hour. A blank panel must always say WHY it is blank.
    if self._countStr then
        local host = AA.EngineHost
        if host and host.IsLoaded and not host:IsLoaded() then
            self._countStr:SetText("|cffff9944engine not loaded|r")
        else
            self._countStr:SetText(tostring(#filtered) .. "/" .. tostring(#allObjects))
        end
    end

    local maxOffset = math.max(0, #filtered - self._maxVisibleRows)
    if self._scrollOffset > maxOffset then self._scrollOffset = maxOffset end
    if self._scrollbar then self._scrollbar:Update() end

    local offset = self._scrollOffset
    for i = 1, self._maxVisibleRows do
        local row = self._rows[i]
        if not row then break end
        local entry = filtered[offset + i]

        if entry then
            row._entry = entry

            local tc = TYPE_COLORS[entry.type] or { 0.6, 0.6, 0.6 }
            row.typeStr:SetText(entry.type)
            row.typeStr:SetTextColor(tc[1], tc[2], tc[3])

            if entry.dead then
                row.nameStr:SetText("|cff555555" .. entry.name .. "|r")
            else
                row.nameStr:SetText(entry.name)
                row.nameStr:SetTextColor(c("text_primary"))
            end

            row.lvStr:SetText((entry.level and entry.level ~= 0) and tostring(entry.level) or "-")

            if entry.hp >= 0 then
                local hpColor = entry.hp > 50 and "4ade80" or (entry.hp > 25 and "facc15" or "ff4444")
                row.hpStr:SetText(("|cff%s%d%%|r"):format(hpColor, entry.hp))
            else
                row.hpStr:SetText("-")
                row.hpStr:SetTextColor(c("text_dim"))
            end

            row.distStr:SetText(("%.1f"):format(entry.dist))
            row.rowBtn:Show()
        else
            row._entry = nil
            row.rowBtn:Hide()
        end
    end
end

AA.ObjectsPanel = ObjectsPanel
AA.MainWindow:RegisterPanel("Objects", ObjectsPanel)
return ObjectsPanel
